// 自建 Qt for Android kit 的源码补丁：构建期按**内容锚点**应用，不依赖行号。
//
// 为什么不用 .patch 文件：git diff 的 hunk 头带绝对行号，上游文件一改就飘；
// 这里每个补丁是「精确文本 → 精确文本」的替换，文件里上下挪几十行也不影响。
// 命中次数必须严格等于 expect（默认 1）；已应用（替换结果已存在）则跳过，
// 反复构建幂等；锚点消失直接构建失败并指出补丁名，绝不静默略过。
//
// 背景：Qt 6.12 的 Android Vulkan 窗口在系统销毁/更换 Surface 时，可能与渲染
// 线程在途的 vkQueuePresentKHR 撞上。真机上见过两类观测：
//   FORTIFY "pthread_mutex_lock called on a destroyed mutex"
//   （Surface::hook_queueBuffer ← vulkan::driver::QueuePresentKHR ← QRhi::endFrame）
// 以及错开时序后只有 exit-info SIGNALED/11、没有 tombstone 的静默 SIGSEGV。
// 这两类观测说明「销毁平台 surface 时渲染线程可能还有帧在途」，但**不足以**断定
// 原始代码顺序就是根因：真机上的因果链至今未确认。
//
// 两条互相独立的失效路径；本文件只调整 (1) 的**顺序**，不新增任何屏障 API，
// (2) 保持真实上游实现（见下面第 (2) 条的说明）。
//
// (1) 应用隐藏/挂起（applicationStateChanged <= Hidden）—— 本补丁**只**把这一条
//     路径的顺序从「先 destroyAndClearSurface()，再调基类槽」改成
//     「基类槽 → 同步 sendEvent(SurfaceAboutToBeDestroyed) → destroyAndClearSurface()」。
//     析构等其它路径不在本补丁覆盖范围内。
//       a. 基类槽 QAndroidPlatformWindow::applicationStateChanged()：状态已先落成
//          Hidden/Suspended（QGuiApplicationPrivate::setApplicationState 先赋值再
//          emit），基类内部调用的 isExposed() 解析到 QAndroidPlatformWindow::
//          isExposed() —— qApp->applicationState() > Hidden && window()->isVisible()
//          && !geometry.empty()（qandroidplatformwindow.cpp），注意这**不是**
//          QWindow::isExposed() —— 此时为假，于是发**空** region 的 expose 并同步
//          flushWindowSystemEvents()。空 expose 经 QQuickWindow::exposeEvent →
//          windowManager->exposureChanged → QSGThreadedRenderLoop::handleObscurity：
//          postEvent(WM_Obscure) 之后 waitCondition 等渲染线程在帧边界落到 obscure。
//          这是一个真实的同步点，但只表示「GUI 走到这里时渲染线程恰好停在帧边界」，
//          既不唯一，也不阻止之后再有帧进来。
//       b. QCoreApplication::sendEvent(window(), SurfaceAboutToBeDestroyed)：事件先
//          过已装好的 eventFilter —— Qt Quick 的平台窗口 eventFilter
//          （QSGThreadedRenderLoop::eventFilter 在渲染线程 postEvent(WM_ReleaseSwapchain)
//          并等 ACK；QSGGuiThreadRenderLoop::eventFilter 在本线程直接
//          releaseSwapchain()）—— 渲染侧的 ACK 在 filter 内同步等回来之后，事件才
//          继续正常分发给 QQuickWindow 的 platformSurfaceEvent → hide() /
//          releaseResources()。Quick 默认走持久化（scene graph persistent）路径，
//          这一层主要释放 swapchain 侧资源、QRhi 对象保留；更深一层的释放才会连
//          RHI 一起拆掉，之后要靠新的 expose 重建。vkQueueWaitIdle + fence 等待
//          发生在 QRhiVulkan::releaseSwapChainResources()（换 swapchain 的那条路径
//          会走到）。
//       c. 最后才 destroyAndClearSurface() 销毁平台层资源（VkSurfaceKHR +
//          ANativeWindow_release）。Vulkan 要求 swapchain 先于 surface 销毁，b 之后
//          这个前提才成立。
//     原始代码是「c 先于 a」：平台资源在停帧与 swapchain 释放之前就被销毁，与在途
//     present 的重叠窗口因此更大。这是否就是真机 tombstone 的根因，未确认。
//
// (2) 系统侧 Surface 就地失效（Android onSurfaceChanged(invalid)，前台换面也会
//     出现，不经过任何应用状态切换）—— 这条路径应用可能仍在 Active，没有可用的
//     停帧屏障，也不能在这里等渲染线程（会把它卡在帧中）。本 recipe **不修**
//     这条路径：clearSurface() / destroyAndClearSurface() / vkSurface() 一律保持
//     真实上游实现（clearSurface 当场销毁 VkSurfaceKHR + ANativeWindow）。
//     Active 状态下的 surface 失效竞态因此仍然 open，属于上游风险。
//     严禁在本文件里重新引入「标记失效 + 延迟到 vkSurface() 消费」那套延
//     迟销毁方案（已整体删除，已证会破坏上游行为）。
const fs = require('node:fs');
const path = require('node:path');

const patches = [
    {
        name: 'android-window-attachment-generation-header',
        file: 'qtbase/src/plugins/platforms/android/androidwindowembedding.h',
        edits: [
            {
                find: `    Q_DECLARE_JNI_NATIVE_METHOD_IN_CURRENT_SCOPE(createRootWindow)
`,
                replace: `    Q_DECLARE_JNI_NATIVE_METHOD_IN_CURRENT_SCOPE(createRootWindow)
    void createRootWindowForAttachment(JNIEnv *, jclass, QtJniTypes::View rootView,
                                       jint x, jint y, jint width, jint height,
                                       jlong attachmentGeneration);
    Q_DECLARE_JNI_NATIVE_METHOD_IN_CURRENT_SCOPE(createRootWindowForAttachment)
`,
            },
        ],
    },
    {
        name: 'android-window-attachment-generation-native',
        file: 'qtbase/src/plugins/platforms/android/androidwindowembedding.cpp',
        edits: [
            {
                // deleteWindow 新实现需要的头：QPointer（弱目标）与
                // qCInfo 分类（release 默认可见）。QCoreApplication/QEvent
                // 已由 <QtCore/qcoreapplication.h> 链入。
                find: `#include <QtCore/qcoreapplication.h>
#include <QtCore/qjnienvironment.h>`,
                replace: `#include "androidjnimain.h"

#include <QtCore/qcoreapplication.h>
#include <QtCore/qjnienvironment.h>
#include <QtCore/qloggingcategory.h>
#include <QtCore/qpointer.h>
#include <QtGui/qguiapplication.h>`,
            },
            {
                find: `Q_DECLARE_JNI_CLASS(QtView, "org/qtproject/qt/android/QtView");
`,
                replace: `Q_DECLARE_JNI_CLASS(QtView, "org/qtproject/qt/android/QtView");

Q_LOGGING_CATEGORY(lcQtAndroidWindowEmbedding, "qt.qpa.androidwindowembedding")
`,
            },
            {
                find: `    bool registerNatives(QJniEnvironment& env) {`,
                replace: `    void createRootWindowForAttachment(JNIEnv *, jclass, QtJniTypes::View rootView,
                                       jint x, jint y, jint width, jint height,
                                       jlong attachmentGeneration)
    {
        QMetaObject::invokeMethod(qApp, [rootView, x, y, width, height, attachmentGeneration] {
            QWindow *parentWindow = QWindow::fromWinId(reinterpret_cast<WId>(rootView.object()));
            if (!parentWindow)
                return;
            parentWindow->setGeometry(x, y, width, height);
            const jboolean accepted = rootView.callMethod<jboolean>(
                    "createWindowForAttachment", reinterpret_cast<jlong>(parentWindow),
                    attachmentGeneration);
            if (!accepted)
                parentWindow->deleteLater();
        });
    }

    bool registerNatives(QJniEnvironment& env) {`,
            },
            {
                find: `                { Q_JNI_NATIVE_SCOPED_METHOD(createRootWindow, QtAndroidWindowEmbedding),`,
                replace: `                { Q_JNI_NATIVE_SCOPED_METHOD(createRootWindow, QtAndroidWindowEmbedding),
                  Q_JNI_NATIVE_SCOPED_METHOD(createRootWindowForAttachment, QtAndroidWindowEmbedding),`,
            },
            {
                // deleteWindow 的释放路径：stock 实现只有 window->deleteLater()。
                // 真机上最后一个 destroyed Activity 的 JNI View/Window 仍被
                // qApp 队列里创建的那个 root QWindow 持有（root 在 qApp 队列里
                // 由 createRootWindow* 构造，Java 侧 detach 已清 attachment 代次
                // 并先排 scene 销毁再请求 parent 释放）。这里只增加「把释放投递
                // 给 qApp 并在 owner 回调里对该特定 window 定点冲刷
                // DeferredDelete」这一步；不做全局 flush、不在 UI 线程直接
                // delete、不用 BlockingQueuedConnection、不每帧等待，也不碰
                // Java 字段。是待实机验证的候选，不宣根因。
                find: `    void deleteWindow(JNIEnv *, jclass, jlong windowRef)
    {
        QWindow *window = reinterpret_cast<QWindow*>(windowRef);
        if (window)
            window->deleteLater();
    }`,
                replace: `    void deleteWindow(JNIEnv *, jclass, jlong windowRef)
    {
        // 请求端只做粗检（目标还活着、qApp 还在），不做任何释放动作：
        // 释放一律投递给 qApp 的事件循环，回到 GUI 线程再执行。
        const QPointer<QWindow> requested = reinterpret_cast<QWindow*>(windowRef);
        if (!requested || !qApp) {
            qCInfo(lcQtAndroidWindowEmbedding) << "deleteWindow request-skip" << windowRef;
            return;
        }
        qCInfo(lcQtAndroidWindowEmbedding) << "deleteWindow request" << windowRef;
        // 捕获请求端的弱 QPointer 副本（不延长 QObject/Java 寿命）：queued
        // 期间目标被删时它自动置空，windowRef 整数只留给日志。绝不从旧地址
        // 重建 QPointer —— owner 回调执行时那个地址可能已经失效。
        QMetaObject::invokeMethod(qApp, [requested, windowRef] {
            // 第一行就记账：这条输出只能由 owner 线程真正执行这个 queued 回调
            // 才会出现，且位置在弱判空之前，所以「执行到了但目标已空」
            // （owner-skip）与「压根没执行到」在日志里可区分。同时带上实际
            // 生效的 QT_BLOCK_EVENT_LOOPS_WHEN_SUSPENDED 取值（1 = 挂起时冻结
            // GUI 事件循环）和此刻的应用状态，用于判断是否被 stopper 停住。
            qCInfo(lcQtAndroidWindowEmbedding)
                    << "deleteWindow owner-enter" << windowRef
                    << "alive" << !requested.isNull()
                    << "blockenv" << QtAndroid::blockEventLoopsWhenSuspended()
                    << "appstate" << int(QGuiApplication::applicationState());
            // owner 回调：直接复用捕获的弱 QPointer 再判空。
            const QPointer<QWindow> target = requested;
            if (!target || !qApp) {
                qCInfo(lcQtAndroidWindowEmbedding) << "deleteWindow owner-skip" << windowRef;
                return;
            }
            qCInfo(lcQtAndroidWindowEmbedding) << "deleteWindow owner-callback" << windowRef;
            // 只捕获地址整数；不持有 QJniObject/QWindow 强引用。
            QObject::connect(target.data(), &QObject::destroyed, qApp, [windowRef] {
                qCInfo(lcQtAndroidWindowEmbedding) << "deleteWindow destroyed" << windowRef;
            });
            target->deleteLater();
            // 只冲刷这个 target 的 DeferredDelete（定点，不全局 flush）。
            // 返回后 target 可能已被析构、QPointer 已置空，不得再解引用。
            QCoreApplication::sendPostedEvents(target.data(), QEvent::DeferredDelete);
            qCInfo(lcQtAndroidWindowEmbedding) << "deleteWindow owner-done" << windowRef;
        }, Qt::QueuedConnection);
    }`,
            },
        ],
    },
    {
        name: 'android-embedding-container-latch-header',
        file: 'qtbase/src/plugins/platforms/android/qandroidplatformwindow.h',
        edits: [
            {
                find: `    bool m_isRaster;

    int m_nativeViewId = -1;
`,
                replace: `    bool m_isRaster;

    // 嵌入容器判定一旦为真就锁定：宿主 Activity 销毁后 QtAndroid::isQtApplication()
    // 会退回默认 true，令该判定在析构期翻转成 false。
    mutable bool m_isEmbeddingContainer = false;

    int m_nativeViewId = -1;
`,
            },
        ],
    },
    {
        name: 'android-embedding-container-latch-native',
        file: 'qtbase/src/plugins/platforms/android/qandroidplatformwindow.cpp',
        edits: [
            {
                // 宿主 Activity 已经销毁、QtAndroid::isQtApplication() 退回默认 true 之后，
                // 这个判定会从 true 翻成 false，于是 QAndroidPlatformForeignWindow::setVisible(false)
                // 走进 native 分支，去调用嵌入容器从未构造过的 m_nativeQtWindow，
                // CheckJNI 直接 abort（GetMethodID received NULL jclass）。
                // 只做单向锁定：一旦为真就保持为真；为假时仍按上游每次重新判定，
                // 因此非嵌入（真 Qt 应用）路径行为完全不变。
                find: `bool QAndroidPlatformWindow::isEmbeddingContainer() const
{
    // Returns true if the window is a wrapper for a foreign window solely to allow embedding Qt
    // into a native Android app, in which case we should not try to control it more than we "need" to
    return !QtAndroid::isQtApplication() && window()->isTopLevel();
}
`,
                replace: `bool QAndroidPlatformWindow::isEmbeddingContainer() const
{
    // Returns true if the window is a wrapper for a foreign window solely to allow embedding Qt
    // into a native Android app, in which case we should not try to control it more than we "need" to
    if (!m_isEmbeddingContainer)
        m_isEmbeddingContainer = !QtAndroid::isQtApplication() && window()->isTopLevel();
    return m_isEmbeddingContainer;
}
`,
            },
        ],
    },
    {
        name: 'android-vulkan-surface-race',
        file: 'qtbase/src/plugins/platforms/android/qandroidplatformvulkanwindow.cpp',
        edits: [
            {
                // 需要 QPlatformSurfaceEvent（QtGui/qevent.h，public）与
                // QCoreApplication::sendEvent（QtCore/qcoreapplication.h）。
                find: `#include <QSurfaceFormat>
#include <qpa/qplatformscreen.h>
#include <qpa/qwindowsysteminterface.h>`,
                replace: `#include <QSurfaceFormat>
#include <QtCore/qcoreapplication.h>
#include <QtGui/qevent.h>
#include <qpa/qplatformscreen.h>
#include <qpa/qwindowsysteminterface.h>`,
            },
            {
                // 顺序调整：原始实现先 destroyAndClearSurface()（销毁 VkSurface +
                // ANativeWindow）再调基类槽，销毁落在那次同步之前。改成
                // 基类槽（同步停帧点）→ sendEvent 释放 swapchain → 销毁平台资源。
                find: `void QAndroidPlatformVulkanWindow::applicationStateChanged(Qt::ApplicationState state)
{
    if (state <= Qt::ApplicationHidden) {
        destroyAndClearSurface();
    }
    QAndroidPlatformWindow::applicationStateChanged(state);
}`,
                replace: `void QAndroidPlatformVulkanWindow::applicationStateChanged(Qt::ApplicationState state)
{
    if (state <= Qt::ApplicationHidden) {
        // 三段顺序是本补丁的选择（原始代码是第 3 段在前，见文件头）：
        //
        // 1) 基类槽：状态已落成 Hidden/Suspended（QGuiApplicationPrivate::
        //    setApplicationState 先赋值再 emit），所以 isExposed()——解析到
        //    QAndroidPlatformWindow::isExposed()，不是 QWindow::isExposed()——为假，
        //    基类发**空** region 的 expose 并同步 flushWindowSystemEvents()。空
        //    expose 经 QQuickWindow::exposeEvent → windowManager->exposureChanged →
        //    QSGThreadedRenderLoop::handleObscurity，postEvent(WM_Obscure) 后
        //    waitCondition 等待：渲染线程在帧边界清掉 window 指针并唤醒，GUI 才
        //    继续。这是一个真实的同步点，但既不唯一，也不排除之后再来新帧。
        QAndroidPlatformWindow::applicationStateChanged(state);

        // 2) 停帧 ≠ 释放：QRhiSwapChain 及其 VkSwapchainKHR / 图像视图可能还在。
        //    Vulkan 要求 swapchain 先于 surface 销毁，直接进第 3 段会留下指向
        //    已销毁 surface 的 swapchain。这里同步投递 SurfaceAboutToBeDestroyed
        //    （QPlatformSurfaceEvent 是 public API，qevent.h）：sendEvent 先过 Qt
        //    Quick 已装好的平台窗口 eventFilter，再正常分发到 QQuickWindow。
        //      - QSGThreadedRenderLoop::eventFilter：postEvent(WM_ReleaseSwapchain)
        //        + waitCondition 等待 ACK → 渲染线程 wm->releaseSwapchain()，
        //        其中 delete wd->swapchain 会走到 QRhiVulkan::
        //        releaseSwapChainResources()（vkQueueWaitIdle(gfxQueue) +
        //        vkWaitForFences + 销毁 semaphore/fence/framebuffer/imageView）。
        //      - QSGGuiThreadRenderLoop::eventFilter：本线程 releaseSwapchain()。
        //    事件随后继续分发到 QQuickWindow::platformSurfaceEvent → hide() /
        //    releaseResources()：默认走持久化（scene graph persistent）路径，
        //    主要释放 swapchain 侧资源并保留 QRhi；更深一层的释放才会连 RHI 一起
        //    拆掉，那种情况下要靠新的 expose 重建。
        //    两者都对 wd->swapchain == nullptr 幂等。渲染线程从未起来时
        //    threaded 侧跳过（w->thread->isRunning() 为假）。
        if (m_nativeWindow || m_vkSurface) {
            QPlatformSurfaceEvent surfaceEvent(QPlatformSurfaceEvent::SurfaceAboutToBeDestroyed);
            QCoreApplication::sendEvent(window(), &surfaceEvent);

            // 3) 平台资源最后销毁：把销毁挪到那次同步之后。这缩小了与在途帧的
            //    重叠窗口，真机上是否因此消除 tombstone 未验证。
            destroyAndClearSurface();
        }
        return;
    }

    // 恢复（Inactive/Active）：基类发满 region 的 expose 并同步 flush。Qt Quick
    // 的 swapchain 是惰性重建的（在上面 releaseSwapchain 之后 wd->swapchain 为
    // nullptr，hasActiveSwapchain 为 false），下一帧 createOrResize 之前先经
    // vkSurface() 拿 surface，因此这里不需要伪造 SurfaceCreated，也不需要保持
    // Active 或额外唤醒。vkSurface() 保持真实上游实现：本文件不再有「失效标记」
    // 需要消费（Active 路径的 surface 失效风险仍是 open，见文件头 (2)）。
    QAndroidPlatformWindow::applicationStateChanged(state);
}`,
            },
        ],
    },
];

/**
 * 按锚点走一遍补丁。write=false 时只校验不写盘（--check 用）。
 * 返回需要改动（或已改动）的文件列表；锚点失配会在任何一个补丁上直接抛错。
 */
function walkQtAndroidPatches(root, write) {
    const staged = [];
    for (const patch of patches) {
        const file = path.join(root, 'third_party/qt', patch.file);
        const original = fs.readFileSync(file, 'utf8');
        let text = original;
        for (const edit of patch.edits) {
            const expect = edit.expect ?? 1;
            const pending = text.split(edit.find).length - 1;
            const settled = text.split(edit.replace).length - 1;
            const findInReplacement = edit.replace.split(edit.find).length - 1;
            if (settled === expect && pending === expect * findInReplacement) {
                continue;
            }
            if (pending !== expect || settled !== 0) {
                throw new Error(
                    `qt-android patch "${patch.name}" anchor mismatch in ${patch.file}: ` +
                        `expected ${expect} pending occurrence(s), found ${pending}; ` +
                        `expected 0 settled occurrence(s), found ${settled}. ` +
                        '上游文件结构变了，请更新 scripts/qt-android-patches.cjs 的锚点。',
                );
            }
            text = text.split(edit.find).join(edit.replace);
        }
        if (text !== original) staged.push({ file, patch, text });
    }

    if (write) {
        for (const item of staged) fs.writeFileSync(item.file, item.text);
    }
    return staged.map(({ patch }) => patch.file);
}

/** 把补丁应用到 third_party/qt 工作树，返回实际改动的文件列表（已应用则为空）。 */
function applyQtAndroidPatches(root = path.resolve(__dirname, '..')) {
    return walkQtAndroidPatches(root, true);
}

/** 干跑：只校验锚点是否齐全，返回尚未应用的文件列表。 */
function pendingQtAndroidPatches(root = path.resolve(__dirname, '..')) {
    return walkQtAndroidPatches(root, false);
}

module.exports = { applyQtAndroidPatches, pendingQtAndroidPatches, patches };

if (require.main === module) {
    const applied = applyQtAndroidPatches();
    if (applied.length === 0) {
        console.log('qt-android patches: already applied');
    } else {
        console.log('qt-android patches applied:', applied.join(', '));
    }
}
