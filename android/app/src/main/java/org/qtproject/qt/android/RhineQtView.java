package org.qtproject.qt.android;

import android.content.Context;

/**
 * Flutter 内嵌路径上的 Qt 场景视图（PARITY QT-OVERLAY-128）。
 *
 * 为什么必须是这个包里的类：Qt 的 `QtView` 与它的 `addQtWindow(QtWindow, long, long)`
 * 都是包内可见（third_party/qt/qtbase/src/android/jar/src/org/qtproject/qt/android/QtView.java）。
 * 只有同包子类才能复用 Qt 自己的内嵌机制——父窗口由 Qt 的 `createRootWindow` 送进来，
 * `addQtWindow` 把 QQuickView 的 Java 对端（QtWindow）挂进这个 ViewGroup。换包就只能
 * 自己拼一套 SurfaceView，那等于绕开 Qt 的平台适配，本卡不做。
 *
 * 与 Qt 自带 `QtQuickView` 的差异只有一处：`createWindow` 不调用 Qt 的
 * `createQuickView`（它硬编码 qmlUri 且 QAndroidQuickView 没有导出符号），而是回调本库
 * 自己导出的 JNI：`Qt/src/EmbeddedSceneHost.cpp` 在 Qt 主线程上创建 QQuickView、注入
 * rhine/profiler 上下文属性，再调用同一个 `addQtWindow`。场景内容因此仍然是 Qt 原实现
 * （RhiScene 材质/相机/归档布局/触摸都在 Qt 侧），Flutter 只是提供了一个宿主父窗口。
 *
 * 生命周期：视图摘下时先销毁 QQuickView（destroyEmbeddedScene），再由 QtView
 * 的 onDetachedFromWindow 删除父窗口，顺序与 Qt 自己的实现一致。
 */
public class RhineQtView extends QtView {
    /**
     * @param context 宿主 Activity（FlutterActivity）。Qt 的 QtEmbeddedLoader 要求
     *                Context.getBaseContext() 是 Activity 或 Service，否则拒绝启动。
     */
    public RhineQtView(Context context) {
        // 主库名与 Qt/CMakeLists.txt 的 qt_add_executable(RhineMusicDatabase ...) 一致；
        // QtLoader 会按 ABI 拼成 libRhineMusicDatabase_arm64-v8a.so 再加载并进入 main()。
        super(context, "RhineMusicDatabase");
    }

    /** createWindow 已经进来过一次：同一次布局里 Qt 会连发多个根窗口请求，只认第一个。 */
    private boolean sceneRequested = false;

    /**
     * 本次 create 请求的场景世代号（0 = 还没有活着的场景请求）。
     *
     * 为什么需要：一个进程里只有一个嵌入场景，而"旧宿主的 destroy 晚到"会把新宿主刚建好
     * 的场景拆掉（Flutter 侧 Activity 重建时 PlatformView 的 dispose 与新 create 没有
     * 跨端顺序保证）。原生侧按这个号比对，晚到的旧 destroy 会整段跳过。号由
     * {@link RhineQtViews#nextSceneGeneration()} 在**每次 create 请求时**分配（不是在构造
     * 时），保证"建的顺序 = 号的顺序"，也与本视图自己的 destroy 用的是同一个号。
     */
    private long sceneGeneration = 0;

    @Override
    protected void createWindow(final long parentWindowRef) {
        final long attachmentToken = attachmentGeneration();
        if (!trackParentWindowForAttachment(parentWindowRef, attachmentToken)) {
            deleteWindow(parentWindowRef);
            return;
        }
        createWindow(parentWindowRef, attachmentToken);
    }

    @Override
    protected void createWindow(final long parentWindowRef, final long attachmentToken) {
        runOnMainThread(() -> createWindowOnMainThread(parentWindowRef, attachmentToken));
    }

    private void createWindowOnMainThread(final long parentWindowRef, final long attachmentToken) {
        if (!isCurrentAttachment(attachmentToken)) {
            return;
        }
        if (sceneRequested) {
            return;
        }
        sceneRequested = true;
        final long generation = sceneGeneration = RhineQtViews.nextSceneGeneration();
        final int width = getWidth();
        final int height = getHeight();
        if (width <= 0 || height <= 0) {
            post(() -> {
                if (!sceneRequested || sceneGeneration != generation
                        || !isCurrentAttachment(attachmentToken)) {
                    return;
                }
                final int laidOutWidth = getWidth();
                final int laidOutHeight = getHeight();
                if (laidOutWidth <= 0 || laidOutHeight <= 0) {
                    sceneRequested = false;
                    sceneGeneration = 0;
                    return;
                }
                createEmbeddedScene(parentWindowRef, laidOutWidth, laidOutHeight,
                                    attachmentToken, generation);
            });
            return;
        }
        createEmbeddedScene(parentWindowRef, width, height, attachmentToken, generation);
    }

    /**
     * 宿主 Activity 销毁时由 {@link RhineQtViews} 显式调用。
     *
     * 为什么不能只等 onDetachedFromWindow：Activity 销毁时 Flutter 的 PlatformView 不一定
     * 立刻 dispose（引擎缓存在进程里），RhineQtView 会继续留在已死的 View 树上，里面的
     * QtWindow / QtTextureView 也继续向 WindowManager 注册输入窗口。下一个 Activity 起来后
     * `dumpsys window` 里 `mCurrentFocus=null`，输入派发超时 → 系统按 ANR 杀掉整个进程
     * （真机 evidence：`Input dispatching timed out (Application does not have a focused window)`）。
     *
     * 这里只摘"场景窗口"，不拆 Qt 运行时（运行时要跨 Activity 存活，见 RhineQtViews 注释）。
     * destroyEmbeddedScene 在原生侧是**排队**执行（QueuedConnection，不是 Blocking——在 UI
     * 线程上阻塞等 Qt 线程会和 Qt 的 Android QPA 形成双向等待）：本方法返回时窗口还没析构，
     * 但 Qt 线程一拍之内就会 window->setVisible(false) 并 destroySceneView()，之后 QtWindow
     * 从窗口管理器摘除，这个 Activity 不再持有输入窗口。
     */
    public void releaseSceneForHostDestroy() {
        sceneRequested = false;
        retireScene();
    }

    @Override
    protected void onDetachedFromWindow() {
        sceneRequested = false;
        retireScene();
        super.onDetachedFromWindow();
    }

    /**
     * 只拆"自己这一代"场景。
     *
     * sceneGeneration == 0 表示本视图没有活着的场景请求（从没创建成功，或已经拆过），
     * 这时**不发** destroy：原生侧把 0 当成"内部无条件拆"，发出去就会拆掉另一个宿主刚
     * 建好的场景——旧宿主的 onDetachedFromWindow 晚到正是这条路径（进程里只有一个场景）。
     */
    private void retireScene() {
        final long generation = sceneGeneration;
        if (generation == 0) {
            return;
        }
        sceneGeneration = 0;
        destroyEmbeddedScene(generation);
    }

    private native void createEmbeddedScene(long parentWindowRef, int width, int height,
                                            long attachmentGeneration, long sceneGeneration);

    private native void destroyEmbeddedScene(long sceneGeneration);
}
