#include <QtGlobal>
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
#include <ctime>
#endif
#include "Engine.h"
#include "AppStorage.h"
#include "PlatformFeatures.h"
#include "DiscGeometry.h"
#include "MusicData.h"
#include "MusicDiscover.h"
#include "RhiScene.h"
#include "fg/FgCapability.h"
#include "fg/FgStats.h"
#include "render/MemoryProbe.h"
#include "render/RenderModePolicy.h"
#ifdef Q_OS_DARWIN
#include "AppleHudGlass.h"
#endif
#if !RHINE_MOBILE
#include "../tests/TransitionTestTrack.h"
#endif
#if defined(Q_OS_IOS) || defined(Q_OS_MACOS) || defined(Q_OS_WIN)
#include "render/HudDirtyRect.h"
#include "render/HudLayers.h"
#endif
#include <QAccessible>
#include <QCoreApplication>
#include <QDir>
#include <QDragEnterEvent>
#include <QDropEvent>
#include <QEvent>
#include <QEventLoop>
#include <QFile>
#include <QGuiApplication>
#include <QJsonDocument>
#include <QMimeData>
#include <QPainter>
#include <QQuickWindow>
#include <QScreen>
#include <QTemporaryDir>
#include <QThread>
#include <QWheelEvent>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <numbers>
namespace {
constexpr qint64 ArchiveHoldMs = 800;
constexpr qint64 ArchiveHoldHintDelayMs = 95;
constexpr qint64 ArchiveColumnKeyIntervalMs = 240;
constexpr int ArchiveSwipePlaybackDelayMs = 160;
constexpr double ArchiveTrackDragPitch = 52.;

#ifdef Q_OS_WIN
bool waitingForBootGeometry(const QJsonObject &frame) {
    // The scene item starts drawing geometry when the boot camera begins.
    return frame.value("mode") == "boot" && frame.value("time").toDouble() < 21.9;
}
#endif

// Halton(2,3) 低差异序列：8 个相位平移到 [-0.5, 0.5) 像素，覆盖 ±0.5 像素抖动范围。
QPointF haltonJitter(int phase) {
    const auto halton = [](int index, int base) {
        double fraction = 1.0;
        double result = 0.0;
        while (index > 0) {
            fraction /= base;
            result += fraction * (index % base);
            index /= base;
        }
        return result;
    };
    const int index = (phase % 8) + 1;
    return {halton(index, 2) - .5, halton(index, 3) - .5};
}
} // namespace
bool runNativeHostChecks(const QString &root);
bool runNativeMusicChecks(const QString &root);

/** 建立纯原生音乐、HUD 和场景状态；Qt 定时器只在输入或动画尚未收束时运行。 */
Engine::Engine(QString path, bool offline, QObject *parent, PlaybackConnection *connection,
               RenderCacheStorage *renderCache)
    : QObject(parent), host(path, offline, nullptr, false, connection), scene(path), m_glyphs(path) {
    // FSR3 抖动默认关闭；环境变量在进程启动时读取一次，运行期不再变化。
    m_jitterEnabled = qEnvironmentVariableIntValue("RHINE_JITTER") == 1;
    const auto content = QJsonDocument::fromJson(host.read("slots.json").toUtf8()).object();
    app = std::make_unique<NativeApplication>(&host, &m_glyphs, &scene, content);
    if (renderCache) {
        app->music.registerRenderCache(*renderCache);
    }
    connect(&app->shortcuts, &GlobalShortcuts::activated, this, [this](const QString &action) {
        if (action != "window" || !m_window) {
            return;
        }
        if (m_window->isVisible() && m_window->isActive()) {
            m_window->hide();
        } else {
            m_window->setWindowStates(m_window->windowStates() & ~Qt::WindowMinimized);
            m_window->show();
            m_window->raise();
            m_window->requestActivate();
        }
    });
    connect(&app->music, &MusicLibrary::playbackInvalidated, this, &Engine::refreshPlayback);
    connect(&app->music, &MusicLibrary::invalidated, this, [this] { m_archiveDirty = true; });
    m_archiveSpineTimer.setSingleShot(true);
    connect(&m_archiveSpineTimer, &QTimer::timeout, this, &Engine::loadArchiveSpineCovers);
    const auto resetSpineCovers = [this] {
        m_archiveSpineEpoch = -1;
        updateArchiveSpineCovers(sceneLayerVisible() ? m_frame.value("archiveSpines").toArray()
                                                    : QJsonArray());
    };
    connect(&host, &Host::coverCacheCleared, this, resetSpineCovers);
    connect(&host, &Host::pluginsReloaded, this, resetSpineCovers);
    connect(&app->hud, &NativeHud::localImportRequested, this, &Engine::localImportRequested);
    connect(&app->hud, &NativeHud::downloadDirectoryRequested, this, &Engine::downloadDirectoryRequested);
    connect(&app->hud, &NativeHud::pluginPackageRequested, this, &Engine::pluginPackageRequested);
#if QT_CONFIG(accessibility)
    connect(&app->hud, &NativeHud::queueFeedbackShown, this, [this](const QString &message) {
        if (m_window && QAccessible::isActive()) {
            QAccessibleAnnouncementEvent announcement(m_window.data(), message);
            QAccessible::updateAccessibility(&announcement);
        }
    });
#endif
    connect(&host, &Host::pluginInstallFinished, this, [this] {
        QTimer::singleShot(0, this, &Engine::startNextPluginImport);
    });
    connect(&app->hud, &NativeHud::mvRequested, this, &Engine::mvRequested);
#ifdef Q_OS_DARWIN
    renderConfiguration.initialize([this](const QString &key) { return host.preference(key); });
    connect(&host, &Host::preferenceChanged, this, [this](const QString &key, const QString &value) {
        if (renderConfiguration.applyPreference(key, value)) {
            m_temporalFramesRemaining = 0;
            resetTemporalState();
            emit stateChanged();
        }
    });
#endif
    const auto caseOverride = qEnvironmentVariable("RHINE_CASE_APPEARANCE").trimmed();
    const QString initialCase =
        caseOverride.isEmpty() ? host.preference("case-appearance") : caseOverride;
    scene.setGlassCase(initialCase == "glass");
    connect(&host, &Host::preferenceChanged, this, [this](const QString &key, const QString &value) {
        if (key == "case-appearance") {
            scene.setGlassCase(value == "glass");
            m_archiveDirty = true;
            ++m_geometryRevision;
            // 竖屏详情的冻结画面包含旧盒体，外观切换后须重新采样。
            m_hasFrozenScene = false;
            m_hiddenSceneDirty = true;
            resetTemporalState();
        }
    });
    app->initialize();
    connect(QCoreApplication::instance(), &QCoreApplication::aboutToQuit, this,
            [this] { app->saveSession(); });
    connect(&host, &Host::invalidated, this, [this] { wake(WakeSource::Host); });
    connect(&host, &Host::mediaChanged, this, &Engine::pollMedia, Qt::QueuedConnection);
    connect(&host, &Host::mediaAction, this, [this](QString value) {
        app->mediaAction(value);
        wake();
    });
    clock.start();
    // B01：一次性定时器到点后只做一件事——核对焦点是否还稳定、到时，然后主动通知
    // 呈现层出一帧。不能靠"继续出帧等到期"：引擎静止时根本没有下一帧。
    m_admissionScheduler.setHandler([this](const QString &key, quint64 generation) {
        if (m_admission.expire(key, generation, clock.elapsed())) {
#ifdef Q_OS_WIN
            // Windows can present the cached scene in either layout without another engine step.
            // At capacity, refresh every retained entry in case this admission evicted an older key.
            const bool refreshAll = m_admission.admittedCount() == RhineRender::MusicTextureAdmission::MaxAdmitted;
            if (!refreshAll) {
                if (auto it = m_musicTextureSnapshot.find(key); it != m_musicTextureSnapshot.end()) {
                    it->admitted = true;
                }
            }
#else
            const bool refreshAll = compactLayout();
#endif
            if (refreshAll) {
                // 静止时不再靠额外更新推进准入，直接同步保留曲目的状态。
                for (auto it = m_musicTextureSnapshot.begin(); it != m_musicTextureSnapshot.end(); ++it) {
                    it->admitted = m_admission.isAdmitted(it.key());
                }
            }
            requestSceneContent();
        }
    });
    timer.setTimerType(Qt::PreciseTimer);
    connect(&timer, &QTimer::timeout, this, &Engine::tick);
    m_archiveSwipeTimer.setSingleShot(true);
    m_archiveSwipeTimer.setTimerType(Qt::PreciseTimer);
    m_archiveSwipeTimer.setInterval(ArchiveSwipePlaybackDelayMs);
    connect(&m_archiveSwipeTimer, &QTimer::timeout, this, &Engine::submitArchiveSwipePlayback);
    mediaTimer.setInterval(1000);
    connect(&mediaTimer, &QTimer::timeout, this, &Engine::pollMedia);
#ifdef Q_OS_IOS
    // 恢复前台时先同步媒体状态，画面休眠期间也可能已经起播或换曲。
    connect(qGuiApp, &QGuiApplication::applicationStateChanged, this, [this](Qt::ApplicationState state) {
        if (state == Qt::ApplicationActive && QGuiApplication::applicationState() == Qt::ApplicationActive) {
            pollMedia();
        }
    }, Qt::QueuedConnection);
    QTimer::singleShot(0, this, &Engine::pollMedia);
#endif
    connect(&m_gamepad, &Gamepad::pressed, this, &Engine::gamepadPressed);
    // 节拍诊断（RHINE_PACE_DIAG=1）：每秒打印一次「引擎 tick 数 vs 实际渲染数」，
    // 用来判定帧率是被引擎定时器限住、还是被呈现侧限住。
    if (qEnvironmentVariableIsSet("RHINE_PACE_DIAG")) {
        auto *diag = new QTimer(this);
        diag->setInterval(1000);
        connect(diag, &QTimer::timeout, this, [this] {
            // C01：同一个窗口里同时给三种"帧"计数，均值一律用总量除以对应次数：
            //   tick   —— 引擎定时器回调次数（含被合并掉的空转）
            //   step   —— 真正跑完的完整 step 次数
            //   render —— 渲染线程上报的实际呈现/绘制次数
            static quint64 lastSteps = 0, lastSkipped = 0, lastScene = 0, lastHud = 0, lastRender = 0,
                           lastWakes = 0, lastRequests = 0, lastChanged = 0, lastResetInput = 0,
                           lastResetScene = 0, lastGpuSamples = 0;
            const quint64 render = m_renderFrames.load(std::memory_order_relaxed);
            const quint64 gpuMicros = m_gpuTimeMicros.load(std::memory_order_relaxed);
            const double avgGap = m_paceTicks > 1 ? double(m_paceGapSum) / (m_paceTicks - 1) / 1e6 : 0;
            const double avgStep = m_paceTicks > 0 ? double(m_paceStepSum) / m_paceTicks / 1e6 : 0;
            const quint64 published = m_pacing.published();
            const quint64 consumed = m_pacing.consumed();
            qInfo("节拍诊断: tick/s=%llu step/s=%llu skip/s=%llu sceneUpd/s=%llu hudUpd/s=%llu "
                  "render/s=%llu changed/s=%llu "
                  "wake/s=%llu(输入 %llu/Host %llu/媒体 %llu/其他 %llu) req/s=%llu "
                  "gpu=%.2fms(最近已完成帧,%s,n=%llu) sync场=%.2fms(n=%llu) "
                  "published=%llu consumed=%llu 未消费差=%llu "
                  "interval=%dms timerActive=%d sleeping=%d sceneSleeping=%d rotating=%d "
                  "hudAnimating=%d pendingAnim=%d stableFrames=%d "
                  "stableReset/s=%llu(输入 %llu/场景 %llu) | "
                  "间隔均=%.2fms 最大=%.2fms step均=%.2fms 最大=%.2fms",
                  // 格式串有 36 个转换符，实参也必须 36 个：这里少给过 tick/s 一项，
                  // 导致从第 2 项起整串错位（req/s 打印成被当 %llu 读的 double，
                  // gpu=%.2f 收到的是 const char*），读数全部作废。
                  qulonglong(m_paceTicks), qulonglong(m_steps) - lastSteps,
                  qulonglong(m_pacing.skipped()) - lastSkipped, qulonglong(m_sceneUpdates) - lastScene,
                  qulonglong(m_hudUpdates) - lastHud, qulonglong(render) - lastRender,
                  qulonglong(m_changedSteps) - lastChanged, qulonglong(m_wakes) - lastWakes,
                  qulonglong(m_wakesInput), qulonglong(m_wakesHost), qulonglong(m_wakesMedia),
                  qulonglong(m_wakesOther), qulonglong(m_sceneRequests) - lastRequests, gpuMicros / 1000.0,
                  RhineRender::gpuTimingStatusName(
                      RhineRender::GpuTimingStatus(m_gpuTiming.load(std::memory_order_relaxed))),
                  qulonglong(m_gpuSamples) - lastGpuSamples,
                  m_syncMicros.load(std::memory_order_relaxed) / 1000.0,
                  qulonglong(m_syncSamples.load(std::memory_order_relaxed)), qulonglong(published),
                  qulonglong(consumed), qulonglong(published > consumed ? published - consumed : 0),
                  timer.interval(), int(timer.isActive()), int(m_sleeping), int(m_sceneSleeping),
                  int(m_discRotating), int(app->hud.animating(m_animationTime)),
                  int(m_frame.value("pendingAnimations").toBool()), m_stableFrames,
                  qulonglong(m_stableResetInput) + qulonglong(m_stableResetScene) - lastResetInput -
                      lastResetScene,
                  qulonglong(m_stableResetInput) - lastResetInput,
                  qulonglong(m_stableResetScene) - lastResetScene, avgGap, double(m_paceGapMax) / 1e6,
                  avgStep, double(m_paceStepMax) / 1e6);
            lastSteps = qulonglong(m_steps);
            lastSkipped = qulonglong(m_pacing.skipped());
            lastWakes = m_wakes;
            lastChanged = m_changedSteps;
            lastRequests = m_sceneRequests;
            lastGpuSamples = m_gpuSamples;
            lastResetInput = m_stableResetInput;
            lastResetScene = m_stableResetScene;
            lastScene = qulonglong(m_sceneUpdates);
            lastHud = qulonglong(m_hudUpdates);
            lastRender = render;
            m_paceGapSum = m_paceGapMax = 0;
            m_paceStepSum = m_paceStepMax = 0;
            m_paceTicks = 0;
        });
        diag->start();
    }
    if (!offline) {
        start();
    }
}
Engine::~Engine() {
    timer.stop();
    mediaTimer.stop();
    m_archiveSpineTimer.stop();
    m_gamepad.setEnabled(false);
    app.reset();
    host.shutdown();
}
bool Engine::ready() const {
    return scene.ready();
}
namespace {
// 连续像素累积多少舞台像素算一步（一行 / 一首歌）。
constexpr double WHEEL_STEP_PIXELS = 15.;
// 鼠标滚轮一格的距离按设置页与歌词的行高换算，约一行内容；触控板保留系统给出的连续像素距离。
constexpr double WHEEL_DISTANCE_PER_NOTCH = 80;
// 鼠标滚轮的离散事件按帧衰减送出，约 0.1 秒内收束，避免整格内容瞬间跳变。
constexpr double WHEEL_SMOOTHING = 0.5;
// 尾段直接送出，避免浮点衰减无限拖延最后一次画面更新。
constexpr double WHEEL_DISTANCE_TAIL = 6;
// 只有低于实际显示精度的浮点尾差才可视为收束，时间和诊断计数不参与画面失效。
bool equivalent(const QJsonValue &a, const QJsonValue &b) {
    if (a.type() != b.type()) {
        return false;
    }
    if (a.isDouble()) {
        return qAbs(a.toDouble() - b.toDouble()) <= 0.00001;
    }
    if (a.isArray()) {
        auto x = a.toArray();
        auto y = b.toArray();
        if (x.size() != y.size()) {
            return false;
        }
        for (int i = 0; i < x.size(); ++i) {
            if (!equivalent(x[i], y[i])) {
                return false;
            }
        }
        return true;
    }
    if (a.isObject()) {
        auto x = a.toObject();
        auto y = b.toObject();
        if (x.keys() != y.keys()) {
            return false;
        }
        for (auto it = x.begin(); it != x.end(); ++it) {
            if (!equivalent(it.value(), y[it.key()])) {
                return false;
            }
        }
        return true;
    }
    return a == b;
}
bool equivalent(const QByteArray &a, const QByteArray &b) {
    if (a == b) {
        return true;
    }
    if (a.size() != b.size()) {
        return false;
    }
    for (qsizetype i = 0; i + 4 <= a.size(); i += 4) {
        float x;
        float y;
        memcpy(&x, a.constData() + i, 4);
        memcpy(&y, b.constData() + i, 4);
        if (qAbs(x - y) > 0.00001f) {
            return false;
        }
    }
    return true;
}
}
bool Engine::eventFilter(QObject *watched, QEvent *event) {
#if !RHINE_MOBILE
    if (event->type() == QEvent::DragEnter || event->type() == QEvent::DragMove ||
        event->type() == QEvent::Drop) {
        auto *drop = static_cast<QDropEvent *>(event);
        const auto urls = drop->mimeData()->urls();
        const auto isPackage = [](const QUrl &url) {
            return url.isLocalFile() && url.fileName().endsWith(".rhineplugin", Qt::CaseInsensitive);
        };
        if (drop->possibleActions().testFlag(Qt::CopyAction) &&
            std::any_of(urls.begin(), urls.end(), isPackage)) {
            drop->setDropAction(Qt::CopyAction);
            drop->accept();
            if (event->type() == QEvent::Drop) {
                for (const auto &url : urls) {
                    if (isPackage(url)) {
                        importPluginPackage(url);
                    }
                }
            }
            return true;
        }
    }
#endif
    if (watched == m_window && event->type() == QEvent::Wheel && m_window->height() > 0) {
        auto *wheelEvent = static_cast<QWheelEvent *>(event);
        const auto stagePosition = wheelEvent->position() * (1080. / m_window->height());
        if (routeArchiveWheel(stagePosition, wheelEvent->pixelDelta(), wheelEvent->angleDelta(),
                              wheelEvent->phase())) {
            return true;
        }
    }
    if (watched == m_window && event->type() == QEvent::WindowDeactivate) {
        m_pointerPending = false;
        m_pressed = false;
        releaseArchiveGesture();
    }
    // 原生文本框和滑块也属于用户输入，不能只依赖资料库 MouseArea 的事件。
#ifdef Q_OS_WIN
    // Raw window events also reach HUD controls. The scene input handlers wake the camera when needed.
    constexpr auto windowInput = WakeSource::HudInput;
#else
    constexpr auto windowInput = WakeSource::Input;
#endif
    switch (event->type()) {
    case QEvent::MouseButtonPress:
        m_pressed = true;
        wake(windowInput);
        break;
    case QEvent::MouseButtonRelease:
        m_pressed = false;
        wake(windowInput);
        break;
    case QEvent::MouseMove:
    case QEvent::TouchUpdate:
        if (!coalescingTrackDrag()) {
            wake(windowInput);
        }
        break;
    case QEvent::Wheel:
    case QEvent::KeyPress:
    case QEvent::TouchBegin:
        wake(windowInput);
        break;
    case QEvent::TouchEnd:
        if (compactLayout()) {
            m_pressed = false;
        }
        wake(windowInput);
        break;
    case QEvent::TouchCancel:
        if (compactLayout()) {
            m_pressed = false;
            wake(windowInput);
        }
        break;
    default:
        break;
    }
    return QObject::eventFilter(watched, event);
}
void Engine::start() {
    m_started = true;
    wake(false);
}
QVariantMap Engine::performance() const {
    QVariantMap result = {
        {"idle", m_sleeping},
        {"sceneSleeping", m_sceneSleeping},
        {"visible", m_visible},
        {"steps", qulonglong(m_steps)},
        {"sceneUpdates", qulonglong(m_sceneUpdates)},
        {"hudUpdates", qulonglong(m_hudUpdates)},
        {"renderFrames", qulonglong(m_renderFrames.load(std::memory_order_relaxed))},
        {"gpuResources", qulonglong(m_gpuResources.load(std::memory_order_relaxed))},
        {"bindingCreations", qulonglong(m_bindingCreations.load(std::memory_order_relaxed))},
        {"gpuMusicTextureBytes", qulonglong(m_musicTextureBytes.load(std::memory_order_relaxed))},
        {"coverUploads", qulonglong(m_coverUploads.load(std::memory_order_relaxed))},
        {"gpuDrawCalls", qulonglong(m_lastDrawCalls.load(std::memory_order_relaxed))},
        {"timerActive", timer.isActive()}};
    const quint64 gpuMicros = m_gpuTimeMicros.load(std::memory_order_relaxed);
    // 0 表示后端没有可用的时间戳；保留空值，避免把“未测量”显示成 0 ms。
    if (gpuMicros) {
        result.insert("gpuTimeMs", gpuMicros / 1000.0);
    }
    // 状态无条件发布：没有样本时它正是唯一能说明"为什么没有"的信息，而 gpuTimeMs 的
    // 缺省只表示"这次没测到"。两者语义不同，不能让前者被后者吞掉。
    result.insert("gpuTimingStatus",
                  QString::fromLatin1(RhineRender::gpuTimingStatusName(
                      RhineRender::GpuTimingStatus(m_gpuTiming.load(std::memory_order_relaxed)))));

    // 整帧资源账本
    // 下面这些键和上面的"当前快照"不是同一口径，命名与 CSV 列都带 ledger/peak 前缀，
    // 避免分析脚本把"窗口峰值"当成"本帧值"。峰值窗口 = 最近 kLedgerWindow 个渲染帧。
    const quint64 renderFrames = m_renderFrames.load(std::memory_order_relaxed);
    const quint64 coverUploads = m_coverUploads.load(std::memory_order_relaxed);
    result.insert("gpuResourcesPeak", qulonglong(m_resourcesPeak.load(std::memory_order_relaxed)));
    result.insert("gpuResourcesPeakFrame", qulonglong(m_resourcesPeakFrame.load(std::memory_order_relaxed)));
    result.insert("gpuTextureBytesPeak", qulonglong(m_textureBytesPeak.load(std::memory_order_relaxed)));
    result.insert("gpuTextureBytesPeakFrame",
                  qulonglong(m_textureBytesPeakFrame.load(std::memory_order_relaxed)));
    result.insert("frameBindings", qulonglong(m_frameBindings.load(std::memory_order_relaxed)));
    result.insert("frameCoverUploads", qulonglong(m_frameCoverUploads.load(std::memory_order_relaxed)));
    result.insert("coverUploadsPerFrame",
                  m_coverUploadsPerFrameMilli.load(std::memory_order_relaxed) / 1000.0);
    // 重传率：累计封面上传次数按"每千个渲染帧"归一。用千帧而不是比值，是因为正常情况
    // 下每帧上传次数远小于 1，比值会长期贴在 0.0x 这种没有分辨率的刻度上。
    result.insert("coverRetransmitPerKFrame",
                  renderFrames ? coverUploads * 1000.0 / double(renderFrames) : 0.0);
    const quint64 budgetBytes = resourceBudgetBytes();
    result.insert("resourceBudgetMb", qulonglong(budgetBytes / (1024ull * 1024ull)));
    return result;
}

quint64 Engine::resourceBudgetBytes() {
    // 默认 0 = 关闭。只接受正数；写错（负数/非数字）按关闭处理，避免把预算误当 1 字节。
    static const quint64 bytes = [] {
        bool ok = false;
        const qlonglong mb = qEnvironmentVariable("RHINE_RESOURCE_BUDGET_MB").toLongLong(&ok);
        return ok && mb > 0 ? quint64(mb) * 1024ull * 1024ull : quint64(0);
    }();
    return bytes;
}

/** 渲染线程每帧调用一次，维护滚动窗口峰值、本帧增量与封面上传速率。 */
void Engine::noteFrameLedger(quint64 resources, quint64 bindings, quint64 textureBytes,
                             quint64 coverUploads) {
    // frame 已经是 ++ 之后的值：对外的帧号口径与 renderFrames 一致（1 基）。
    const quint64 frame = m_renderFrames.load(std::memory_order_relaxed);
    m_frameBindings.store(bindings, std::memory_order_relaxed);
    m_frameCoverUploads.store(coverUploads, std::memory_order_relaxed);

    // 封面上传速率用 EMA（alpha=0.05，约 20 帧窗口）：单帧样本抖动大，而"是不是每帧
    // 都在重传"恰恰要看持续水平。不用呈现层那套 0.15，是为了压住偶发的一两次上传。
    m_coverUploadsEma = m_coverUploadsEma <= 0.0 ? double(coverUploads)
                                                 : m_coverUploadsEma * 0.95 + double(coverUploads) * 0.05;
    m_coverUploadsPerFrameMilli.store(quint64(m_coverUploadsEma * 1000.0 + 0.5), std::memory_order_relaxed);

    const bool full = m_ledgerFilled >= kLedgerWindow;
    const LedgerSlot expired = m_ledgerWindow[m_ledgerCursor];
    m_ledgerWindow[m_ledgerCursor] = LedgerSlot{frame, resources, textureBytes};
    m_ledgerCursor = (m_ledgerCursor + 1) % kLedgerWindow;
    if (!full) {
        ++m_ledgerFilled;
    }

    // 三种情况必须重算：窗口还没填满（峰值帧号可能变）、出现更大的样本、或者刚被
    // 覆盖掉的旧样本正好是当前峰值的持有者（最大值离开了窗口）。其余情况沿用旧峰值，
    // 不用每帧扫 240 个槽——这是渲染线程上的热路径。
    const quint64 resourcesPeak = m_resourcesPeak.load(std::memory_order_relaxed);
    const quint64 texturePeak = m_textureBytesPeak.load(std::memory_order_relaxed);
    if (!full || resources >= resourcesPeak || textureBytes >= texturePeak ||
        expired.resources == resourcesPeak || expired.textureBytes == texturePeak) {
        recomputeLedgerPeaks();
    }

    // 预算告警：只打印一次，不改渲染行为。让预算触发降级会把"诊断"变成隐藏的
    // 质量开关，之后所有对比数据都失去可比性。
    const quint64 budgetBytes = resourceBudgetBytes();
    if (budgetBytes > 0 && textureBytes > budgetBytes &&
        !m_budgetWarned.exchange(true, std::memory_order_relaxed)) {
        const double currentMiB = double(textureBytes) / (1024.0 * 1024.0);
        const double budgetMiB = double(budgetBytes) / (1024.0 * 1024.0);
        qWarning().noquote() << QStringLiteral("资源预算超限：整帧驻留纹理 %1 MiB 超过上限 %2 MiB"
                                               "（RHINE_RESOURCE_BUDGET_MB，第 %3 个渲染帧）。"
                                               "建议：减少同时驻留的封面数或降低封面尺寸，"
                                               "也可以把上限调到 %4 MiB 以上。本告警只打印一次，"
                                               "不改变渲染行为。")
                                    .arg(currentMiB, 0, 'f', 1)
                                    .arg(budgetMiB, 0, 'f', 1)
                                    .arg(frame)
                                    .arg(currentMiB, 0, 'f', 0);
    }
}

/** 按时间顺序扫一遍环形窗口，取资源个数/纹理字节的滚动峰值及其持有帧号。 */
void Engine::recomputeLedgerPeaks() {
    quint64 bestResources = 0, bestResourcesFrame = 0;
    quint64 bestTextureBytes = 0, bestTextureBytesFrame = 0;
    // 从最老的槽开始按时间顺序遍历，`>=` 让相同峰值取更新的那一帧（复查时更有意义）。
    for (int i = 0; i < m_ledgerFilled; ++i) {
        const LedgerSlot &slot = m_ledgerWindow[(m_ledgerCursor + i) % kLedgerWindow];
        if (slot.resources >= bestResources) {
            bestResources = slot.resources;
            bestResourcesFrame = slot.frame;
        }
        if (slot.textureBytes >= bestTextureBytes) {
            bestTextureBytes = slot.textureBytes;
            bestTextureBytesFrame = slot.frame;
        }
    }
    m_resourcesPeak.store(bestResources, std::memory_order_relaxed);
    m_resourcesPeakFrame.store(bestResourcesFrame, std::memory_order_relaxed);
    m_textureBytesPeak.store(bestTextureBytes, std::memory_order_relaxed);
    m_textureBytesPeakFrame.store(bestTextureBytesFrame, std::memory_order_relaxed);
}
/** 仅在画面变化时通知唯一场景，静止时保留按需休眠。 */
void Engine::notifySceneRenderers(bool visualChanged, bool publishedSnapshot) {
    if (visualChanged) {
        if (!sceneLayerVisible()) {
            m_hiddenSceneDirty = true;
            return;
        }
        // 版本只在真的推进内容时自增。呈现层拿它当"这一帧有没有新内容"的唯一判据，
        // 重复推同一个值不会造成重复重渲；而信号是没法这么用的——同一个内容变化会被
        // 场景帧、HUD、异步资源到达各触发一次。
        m_sceneRevision.fetch_add(1, std::memory_order_relaxed);
        if (publishedSnapshot) {
            m_pacing.publish(sceneRevision(), clock.elapsed());
        }
        emit sceneUpdated();
    }
}

/** 渲染线程上报"新资源已就位"。语义与一次真实的视觉变化相同，只是触发者不是帧字段。 */
void Engine::requestSceneContent() {
    if (!sceneLayerVisible()) {
        m_hiddenSceneDirty = true;
        return;
    }
    ++m_sceneRequests;
    // Uploads and label fades can request several renders of a single simulation snapshot.
    notifySceneRenderers(true, false);
}

void Engine::startupScenePrepared() {
    app->setStartupScenePrepared();
}
/**
 * C04：渲染线程在 synchronize() 里调用。只写原子序号，再排一次队列回调；不在渲染线程
 * 等 GUI，也不做任何可能阻塞的分配。
 */
void Engine::noteSceneConsumed(quint64 revision) {
    if (revision == 0) {
        return;
    }
    const quint64 previous = m_sceneConsumed.load(std::memory_order_relaxed);
    if (revision <= previous) {
        return;
    }
    m_sceneConsumed.store(revision, std::memory_order_relaxed);
    // 同一个序号只排一次唤醒：渲染线程可能连续同步很多帧。
    quint64 notified = m_consumeNotified.load(std::memory_order_relaxed);
    if (revision > notified && m_consumeNotified.compare_exchange_strong(notified, revision)) {
        QMetaObject::invokeMethod(this, "sceneConsumed", Qt::QueuedConnection);
    }
}
void Engine::sceneConsumed() {
    // A rendered resource revision may be newer than the last simulation snapshot.
    m_pacing.consume(std::min(m_sceneConsumed.load(std::memory_order_relaxed), m_pacing.published()));
    if (compactLayout()) {
        // 消费确认只恢复正在等待的动画，不唤醒已经休眠的竖屏页面。
        if (m_waitingForScene && !m_pacing.awaitingConsumption()) {
            m_waitingForScene = false;
            if (timer.isActive()) {
                timer.start(0);
            }
        }
        return;
    }
    // 渲染线程已经取走上一份，待办动画／输入需要下一拍；不该靠 1ms 轮询自己撞上。
    if (m_started && m_visible && !timer.isActive()) {
        m_lastTickNs = clock.nsecsElapsed();
        timer.start(0);
    }
}
void Engine::wake(bool input) {
    wake(input ? WakeSource::Input : WakeSource::Other);
}

void Engine::wake(WakeSource source) {
    switch (source) {
    case WakeSource::Input:
    case WakeSource::HudInput:
    case WakeSource::ArchiveMotion:
        ++m_wakesInput;
        if (source != WakeSource::ArchiveMotion) {
            m_inputPending = true;
        }
        break;
    case WakeSource::Host:
        ++m_wakesHost;
        break;
    case WakeSource::Media:
        ++m_wakesMedia;
        break;
    case WakeSource::Other:
        ++m_wakesOther;
        break;
    }
    ++m_wakes;
    const bool wasSleeping = m_sleeping;
    const auto now = clock.elapsed();
    if (source == WakeSource::Input || source == WakeSource::HudInput || source == WakeSource::ArchiveMotion) {
        m_lastInput = now;
    }
    if (source == WakeSource::Input) {
        // 竖屏详情的输入只操作 HUD，不能反复重置镜头收束计数。
        if (!compactLayout() || scene.mode() != "detail" || scene.viewerOpen()) {
            m_sceneSleeping = false;
            if (m_stableFrames != 0) {
                ++m_stableResetInput;
            }
            m_stableFrames = 0;
        }
        scene.energyIdle(false);
    } else if (scene.changed()) {
        m_sceneSleeping = false;
        if (m_stableFrames != 0) {
            ++m_stableResetScene;
        }
        m_stableFrames = 0;
    }
    m_sleeping = !m_visible;
    if (wasSleeping && !m_sleeping) {
        emit stateChanged();
    }
    if (m_started && m_visible && !timer.isActive()) {
        // 恢复时接续视觉时钟，不能把整段待机时间推进到弹簧和拖动惯性中。
        m_lastTickNs = clock.nsecsElapsed();
        const int resumeMs = frameIntervalMs();
        timer.start(resumeMs > 0 ? resumeMs : 0);
    }
    if (source != WakeSource::ArchiveMotion && m_waitingForScene && timer.isActive()) {
        m_waitingForScene = false;
        timer.start(0);
    }
}
void Engine::resetTemporalState() {
    // FSR 重置：抖动立即归零并回到第 0 相位；下一帧带 temporalReset 键，
    // 渲染器据此清空上一帧模型矩阵，速度目标输出 0，避免时间累积残影。
    m_jitterPhase = 0;
    m_jitterOffset = {};
    m_temporalResetPending = true;
    m_frame["temporalReset"] = true;
    m_frame.remove("jitter");
    // 重置必须立即产生一帧：否则场景休眠时渲染器收不到 temporalReset，历史会留到下次唤醒。
    m_sceneSleeping = false;
    m_stableFrames = 0;
    wake(false);
    notifySceneRenderers(true);
}
#ifdef Q_OS_DARWIN
void Engine::publishFrameGenerationCapability(bool available, const QString &reason) {
    // Apple 不再接管呈现层，但默认窗口内的补帧能力对设置页而言等价于“已接管”。
    RhineFg::publishCapability(true, true, available, reason);
    if (qEnvironmentVariableIsSet("RHINE_METAL_FG_DIAG")) {
        qInfo().noquote() << "MetalFX FG capability:" << (available ? "可用" : "不可用") << reason;
    }
    emit stateChanged();
}
void Engine::publishFrameGenerationStats(quint64 presented, quint64 interpolated, quint64 rendered,
                                         bool available, bool wanted, bool active, bool depthReady,
                                         bool motionReady, QSize renderSize, QSize displaySize) {
    auto stats = RhineFg::stats();
    const bool running = active && sceneLayer() == SceneLayer::Live;
    stats.layerActive = running;
    stats.defaultWindow = true;
    stats.interpolationAvailable = available;
    stats.interpolationWanted = wanted;
    stats.interpolationActive = running;
    stats.depthReady = depthReady;
    stats.motionVectorsReady = motionReady;
    stats.presented = presented;
    stats.interpolated = interpolated;
    stats.rendered = rendered;
    stats.renderSize = renderSize;
    stats.displaySize = displaySize;
    stats.presentMode = QStringLiteral("Qt Quick 默认窗口");
    RhineFg::publish(stats);
}
#endif
/**
 * B01：把当前列表焦点交给准入状态机。每帧调用，但只有焦点 key 真的换了才会重新计时；
 * 同 key 重复帧、封面晚到、revision 变化都不重计时（见 MusicTextureAdmission::focus）。
 */
void Engine::submitTextureAdmission(const QString &musicKey) {
    const auto status = m_admission.focus(musicKey, clock.elapsed());
    if (status.pending) {
        if (status.generation != m_admissionArmed) {
            // 代号变了才 arm：同一焦点若每帧 arm 一次，到期时间会被无限推后。
            m_admissionArmed = status.generation;
            m_admissionScheduler.arm(m_admission.delayMs(), m_admission.pendingKey(), status.generation);
        }
        return;
    }
    m_admissionArmed = status.generation;
    m_admissionScheduler.stop();
}

void Engine::setVisible(bool value) {
#ifdef Q_OS_IOS
    value = value && QGuiApplication::applicationState() == Qt::ApplicationActive;
#endif
    if (m_visible == value) {
        return;
    }
    m_visible = value;
    m_gamepad.setEnabled(value);
    if (!value) {
#ifdef Q_OS_DARWIN
        if (m_appleHudGlass) {
            m_appleHudGlass->clear();
        }
#endif
        m_pointerPending = false;
        cancelArchiveInput();
        app->pointer("pointercancel", 0, 0);
        m_pressed = m_wheelPending = false;
        m_wheelDelta = m_wheelSteps = 0;
        m_wheelDistance = 0;
        m_wheelRemainingDistance = 0;
        timer.stop();
        m_waitingForScene = false;
        m_sleeping = true;
        // 隐藏期间不创建 GPU 资源：作废"等到一半"的等待，恢复后重新计时。
        m_admission.setVisible(false, clock.elapsed());
        m_admissionScheduler.stop();
    } else {
        m_admission.setVisible(true, clock.elapsed());
        host.restoreMemoryBudget();
#ifdef Q_OS_DARWIN
        if (renderConfiguration.snapshot().temporal()) {
            resetTemporalState();
        }
#endif
        wake(false);
        notifySceneRenderers(sceneLayerVisible());
        m_hudRevision.fetch_add(1, std::memory_order_relaxed);
        // 重新显示时纹理可能已经被丢弃，命令流没有差异也必须整块重画。
        m_hudDirtyFull = true;
#if defined(Q_OS_IOS) || defined(Q_OS_MACOS) || defined(Q_OS_WIN)
        m_hudStaticChanged = true;
        m_hudDynamicChanged = true;
        m_hudStaticDirtyFull = true;
#endif
        publishHudFrame();
    }
    emit stateChanged();
}
/**
 * 隐藏窗口持续一段时间后释放可重建缓存，不改变音乐、账号或尚未完成的动画。
 */
void Engine::trimMemory() {
    if (m_visible) {
        return;
    }
    QStringList retainedImages{m_cover};
    const auto retainHudImages = [&](const QJsonArray &commands) {
        for (const auto &value : commands) {
            const auto command = value.toArray();
            if (command[0].toString() == "image" || command[0].toString() == "rounded-image") {
                retainedImages << command[1].toString();
            }
        }
    };
    retainHudImages(m_commands);
#ifdef Q_OS_DARWIN
    retainHudImages(app->hud.glassPageSurface.commands);
    retainHudImages(app->hud.glassPlayerSurface.commands);
#endif
    host.trimMemory(retainedImages);
    scene.trimMemory();
    m_glyphs.clearBlurCache();
#ifdef Q_OS_DARWIN
    m_glyphs.clearRasterCache();
#endif
}
/** 播放栏按需重绘时保持资源库休眠；只有可见的旋转或歌词动画需要连续调度。 */
void Engine::refreshPlayback() {
    if (!m_visible) {
        return;
    }
    if (!m_sleeping || (!compactScenePaused() && (!m_sceneSleeping || scene.changed()))) {
        wake(false);
        return;
    }
    step(m_animationTime);
    if (m_discRotating || app->hud.animating(m_animationTime)) {
        wake(false);
    }
}

bool Engine::compactLayout() const {
    // 与 ResponsiveHudLayout 的 1080 舞台宽阈值一致。
    return m_width > 0 && m_height > 0 && m_width < m_height;
}
bool Engine::compactSceneObscured() const {
    if (scene.mode() == "boot" || scene.viewerOpen()) {
        return false;
    }
    const auto &hud = app->hud;
    return !hud.modal.isEmpty() || hud.lyricsMode || hud.commentsMode ||
           (scene.mode() == "detail" && app->music.current.value("kind") != "song");
}
/** 隐藏与已停稳页面继续推进 HUD，场景只在路由、选中曲目或可见视口变化时恢复。 */
bool Engine::compactScenePaused() const {
    const auto layer = sceneLayer();
    if (!compactLayout() || layer == SceneLayer::Live || scene.viewerOpen() ||
        scene.mode() != m_frame.value("mode") || scene.selection() != m_frame.value("selected").toInt()) {
        return false;
    }
    return canReuseFrozenScene() || (layer == SceneLayer::Hidden && compactSceneObscured());
}
bool Engine::canReuseFrozenScene() const {
    return m_hasFrozenScene && scene.mode() == "detail" && !scene.viewerOpen() &&
           scene.selection() == m_frame.value("selected").toInt() && !m_sceneViewportDirty &&
           scene.themeSettled() && app->hud.dark == m_sceneDark &&
           app->music.current.value("key") == m_current.value("key");
}
void Engine::setSceneLayer(SceneLayer layer) {
    const auto previous = m_sceneLayer.exchange(layer, std::memory_order_relaxed);
    if (previous == layer) {
        return;
    }
    if (layer == SceneLayer::Live) {
        // 隐藏层可能没有收到渲染回调；恢复后的首帧仍必须丢弃旧补帧历史。
        m_frame["temporalReset"] = true;
    }
#ifdef Q_OS_MACOS
    if (layer != SceneLayer::Live) {
        auto stats = RhineFg::stats();
        if (stats.defaultWindow) {
            stats.layerActive = false;
            stats.interpolationActive = false;
            RhineFg::publish(stats);
        }
    }
#endif
    if ((previous == SceneLayer::Hidden) != (layer == SceneLayer::Hidden)) {
        emit sceneLayerVisibilityChanged();
    }
}

void Engine::pollMedia() {
    // 后台排障心跳：mediaTimer 由事件循环驱动，这条日志能证明（或证伪）后台事件循环
    // 是否仍在运转——「后台不切歌、控件失灵」的定位全靠它划界。
    if (QGuiApplication::applicationState() != Qt::ApplicationActive) {
        static qint64 lastHeartbeat = -100000;
        if (clock.elapsed() - lastHeartbeat >= 10000) {
            lastHeartbeat = clock.elapsed();
            qInfo("background media poll alive");
        }
    }
    app->poll(clock.elapsed() / 1000.0, true);
    const auto &player = app->music.player;
    const bool waitingOrPlaying = player.state["requested"].toBool() || player.state["playing"].toBool() ||
                                  player.state["buffering"].toBool();
    const bool active = player.loading || (waitingOrPlaying && player.state["error"].toString().isEmpty());
    if (active && !mediaTimer.isActive()) {
        mediaTimer.start();
    }
    if (!active) {
        mediaTimer.stop();
    }
}
void Engine::flushPointer() {
    if (!m_pointerPending) {
        return;
    }
    m_pointerPending = false;
    if (!routeArchivePointer("pointermove", {m_pointerX, m_pointerY})) {
        app->pointer("pointermove", m_pointerX, m_pointerY);
    }
}
/**
 * 推进本帧动画并决定是否继续调度。
 * 状态收束后允许待机，输入和后台数据失效会重新唤醒。
 */
void Engine::updateDetailGrace(qint64 nowMs) {
    const bool inDetail = m_frame.value("mode").toString() == "detail";
    if (inDetail && m_detailEnterWallMs < 0) {
        m_detailEnterWallMs = nowMs;
    } else if (!inDetail) {
        m_detailEnterWallMs = -1;
    }
    // 覆盖完整淡入 + 余量；墙钟不受休眠/pacing 影响，稳态零开销。
    m_detailGrace = m_detailEnterWallMs >= 0 && nowMs - m_detailEnterWallMs < 1200;
}
void Engine::publishHudFrame() {
    emit hudUpdated();
}
void Engine::tick() {
    const qint64 enterNs = clock.nsecsElapsed();
    if (m_paceEnterNs != 0) {
        const qint64 gap = enterNs - m_paceEnterNs;
        m_paceGapSum += gap;
        m_paceGapMax = qMax(m_paceGapMax, gap);
    }
    m_paceEnterNs = enterNs;
    const auto now = clock.elapsed();
    // 详情淡入宽限期：用真实墙钟（clock.elapsed）判定，必须在 tick() 层。
    // 死锁成因：scene.changed() 只在 sample() 末尾更新，sample() 只在 reuse==false 时
    // 被调用，reuse 却又依赖 scene.changed()；一旦引擎休眠就再也出不来。而 m_detail
    // 挂在 m_animationTime 这个「每帧最多 +50ms、休眠即停」的伪时钟上，于是
    // frame["detail"] 永远停在淡入中间值，HUD 的 alpha() 就一直是半透明。
    // 前三轮把判据写在 step() 里全部无效——step() 被 pacing Skip / 休眠跳过时，
    // m_hudTransitionUntilMs 连初始值都不会被设置，所有保护都不触发。
    // 判据放在 tick() 层，并在 step() 更新 m_frame 后再重算一次（见 updateDetailGrace）。
    advanceArchiveInput(now);
    updateDetailGrace(now);
    // C04：完整 step 只在"这一份快照还有机会被看到"时跑。渲染线程还没取走上一份，
    // 现在算出来的中间状态会被直接覆盖——这部分 CPU 在任何一帧上都看不到。
    const bool compact = compactLayout();
    m_waitingForScene = false;
#ifdef Q_OS_WIN
    const bool limitHudTicks = true;
#else
    const bool limitHudTicks = compact;
#endif
    qint64 displayPeriodNs = 0;
    if (limitHudTicks) {
        const auto screen = m_window ? m_window->screen() : QGuiApplication::primaryScreen();
        const double refreshRate = screen ? screen->refreshRate() : 60.0;
        const bool validRefreshRate = std::isfinite(refreshRate) && refreshRate >= 1.0;
        displayPeriodNs = qint64(1e9 / (validRefreshRate ? refreshRate : 60.0));
    }
    const quint64 previousSceneRevision = sceneRevision();
    const bool pointerMustRun = !coalescingTrackDrag() && (m_pointerPending || (!compact && m_pressed));
    const bool inputPending = m_inputPending || m_wheelPending || pointerMustRun;
    // 页面过渡期视为「有工作」：否则 pacing 会因为上一份快照还没被消费而 Skip 掉整帧，
    // 引擎也可能直接休眠，HUD 的命令流就停在这一帧。
    const bool scenePaused = compactScenePaused();
    const bool hudTransition = !scenePaused && (now < m_hudTransitionUntilMs || m_detailGrace);
#ifdef Q_OS_WIN
    // The boot timeline advances at display cadence even when the scene has an outstanding revision.
    const bool bootPlaying = scene.mode() == "boot";
#else
    const bool bootPlaying = false;
#endif
    const bool sceneWork =
        !scenePaused && (scene.changed() || !m_sceneSleeping || m_frame.value("pendingAnimations").toBool());
    const bool workPending = inputPending || m_pressed || m_archivePress || m_archiveOverview ||
                             m_archiveWheelEnd >= 0 || sceneWork || m_discRotating ||
                             app->hud.animating(m_animationTime) || hudTransition ||
                             m_temporalFramesRemaining > 0 || m_frame.value("mode") == "boot";
    if (!inputPending && !hudTransition && !scenePaused && !bootPlaying) {
        const auto decision = m_pacing.decide(workPending, false, now);
        if (decision.action == RhineRender::FramePacingPolicy::Action::Skip) {
            m_pacing.noteStep(true);
            ++m_stepsSkipped;
            ++m_paceTicks;
            if (compact) {
                const int overrideMs = frameIntervalMs();
                m_waitingForScene = overrideMs <= 0;
                timer.setInterval(overrideMs > 0 ? overrideMs : int(qMax<qint64>(1, displayPeriodNs / 1000000)));
            } else {
                timer.setInterval(1);
            }
            return;
        }
    }
#ifdef Q_OS_MACOS
    // 毫秒时钟尚未前进时不重算同一动画状态；输入与时域收敛帧仍立即处理。
    if (!inputPending && now == m_lastTickNs / 1'000'000 && !scene.changed() && m_temporalFramesRemaining == 0) {
        m_pacing.noteStep(true);
        ++m_stepsSkipped;
        ++m_paceTicks;
        timer.setInterval(1);
        return;
    }
#endif
    const qint64 simulationNowNs = clock.nsecsElapsed();
    const qint64 elapsedNs = qMax<qint64>(0, simulationNowNs - m_lastTickNs);
    m_animationTime += (bootPlaying ? elapsedNs : qMin<qint64>(elapsedNs, 50'000'000)) / 1e9;
    m_lastTickNs = simulationNowNs;
    flushPointer();
    // 鼠标滚轮一格的连续距离按帧衰减送出；列表行数仍按格立即推进。
    if (m_wheelRemainingDistance != 0) {
        const auto portion = std::abs(m_wheelRemainingDistance) < WHEEL_DISTANCE_TAIL
                                 ? m_wheelRemainingDistance
                                 : m_wheelRemainingDistance * WHEEL_SMOOTHING;
        m_wheelDistance += portion;
        m_wheelRemainingDistance -= portion;
        m_wheelPending = true;
    }
    if (m_wheelPending) {
        const int steps = int(m_wheelSteps);
        app->hud.wheel(m_wheelX, m_wheelY, m_wheelDelta, steps, m_wheelDistance);
        m_wheelSteps -= steps;
        m_wheelPending = false;
        m_wheelDelta = 0;
        m_wheelDistance = 0;
    }
    // 俯瞰模式持续播放唱片呼吸波浪，不进入空闲节能与自动休眠。
    if (m_archiveOverview) {
        scene.energyIdle(false);
    } else if (now - m_lastInput >= 750 && !m_pressed) {
        scene.energyIdle(true);
    }
    const qint64 stepStartNs = clock.nsecsElapsed();
    step(m_animationTime);
    const qint64 stepNs = clock.nsecsElapsed() - stepStartNs;
    m_paceStepSum += stepNs;
    m_paceStepMax = qMax(m_paceStepMax, stepNs);
    ++m_paceTicks;
    m_pacing.noteStep(false);
    m_inputPending = false;
    // 动态帧间隔：不设固定周期常数，帧率上限完全交给呈现侧（垂直同步/缓冲回收）。
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
    // 注意 blockedNs 的口径：它只覆盖 tick() 内部、step() 之外的微秒级开销（指针 flush、
    // 滚轮衰减、energyIdle），**测不到呈现阻塞**——呈现工作在 PresentationShell 的另一个
    // 定时器回调里，根本不在 tick() 的调用栈内。所以这里恒走 interval=1：渲染期间 GUI
    // 线程被占，定时器本来就投递不进来；渲染结束后的 1ms 是留给事件处理的余量，不是限速。
    // 若以后真要让引擎节拍感知呈现成本，必须由呈现层回传实测帧时长，不能靠这里算。
#else
    // 用本帧实测的「呈现阻塞时长」决定要不要让出时间：
    //   · 阻塞 > 2ms：呈现自己就在限速，连轴转（0ms），不额外加延迟；
    //   · 阻塞 ≤ 2ms：说明呈现不阻塞，继续连轴转只会空转烧 CPU，让出 1ms。
#endif
    // RHINE_TICK_MS 仍可作为排障时人为压帧的覆盖值（>0 时生效）。
    const int fixedMs = frameIntervalMs();
    const bool rotationOnly = m_discRotating && m_sceneSleeping && !app->hud.animating(m_animationTime) &&
                              now - m_lastInput >= 750 && !m_pressed;
    // C04：节奏只由"上一份快照有没有被消费"决定。tick() 内部量到的 frameNs-stepNs
    // 测不到呈现阻塞（呈现工作在别的回调里），原来用它推断节流只会恒定落到 1ms。
    int intervalMs = m_pacing.awaitingConsumption() ? 1 : 0;
    if ((compact && hudTransition) || (limitHudTicks && (bootPlaying || sceneRevision() == previousSceneRevision))) {
        // HUD 动画没有场景消费回调。按显示周期扣除本次工作耗时，避免无变化时连轴转。
        const qint64 remainingNs = displayPeriodNs - (clock.nsecsElapsed() - enterNs);
        intervalMs = int(qMax<qint64>(1, remainingNs / 1000000));
    }
    if (rotationOnly) {
        intervalMs = 33;
    }
    timer.setInterval(fixedMs > 0 ? fixedMs : intervalMs);
    // 排障专用：RHINE_DIAG_ANIMATE=1 时永不休眠。静止场景下引擎会主动休眠、
    // presented 不再增长，那时测出来的"帧率"是没有负载的数字，A/B 对比没有意义。
    static const bool forceAnimate = qEnvironmentVariableIsSet("RHINE_DIAG_ANIMATE");
    const bool nowPaused = compactScenePaused();
    const bool canStopTimer =
        compact || (now - m_lastInput >= 750 && !m_archiveOverview && !m_pacing.awaitingConsumption());
    // 用实时成员而非 tick 开头的局部快照：step() 里可能刚把 m_detailGrace 置真。
    const bool settled = nowPaused || (m_sceneSleeping && !scene.changed() && !m_detailGrace);
    if (!forceAnimate && canStopTimer && !m_pressed && settled &&
        !app->hud.animating(m_animationTime) && !m_discRotating && (!hudTransition || nowPaused) &&
        m_frame["mode"] != "boot" && m_temporalFramesRemaining == 0) {
        timer.stop();
        m_sleeping = true;
        emit stateChanged();
    }
}
void Engine::resize(double width, double height) {
    if (height <= 0 || (m_width == width && m_height == height)) {
        return;
    }
    m_width = width;
    m_height = height;
#ifdef Q_OS_DARWIN
    // 先移除原生视图，避免竖屏首帧仍被上一布局的玻璃覆盖。
    if (width <= height && app->hud.glassBackend == NativeHud::GlassBackend::Apple && m_appleHudGlass) {
        m_appleHudGlass->clear();
        app->hud.glassBackend = NativeHud::GlassBackend::None;
    }
#endif
    m_sceneViewportDirty = true;
    m_archiveDirty = true;
    scene.resize(width / (height / 1080), 1080);
    wake();
}
void Engine::action(QString value) {
    if (m_archiveSwipePlayback) {
        cancelArchiveSwipePlayback();
    }
    if (value.startsWith("archive:overview:")) {
        if (m_archiveOverview && archiveInputAvailable()) {
            if (value == "archive:overview:playlists" || value == "archive:overview:albums") {
                auto &overview = *m_archiveOverview;
                bool &checked = value.endsWith(":albums") ? overview.albums : overview.playlists;
                if (!checked || (overview.albums && overview.playlists)) {
                    releaseArchiveGesture();
                    checked = !checked;
                    syncArchiveOverview(app->music.archiveColumns());
                }
            } else if (value == "archive:overview:confirm") {
                confirmArchiveOverview();
            } else if (value == "archive:overview:cancel") {
                cancelArchiveInput();
            } else if (value.startsWith("archive:overview:select:")) {
                bool ok = false;
                const int position = value.mid(24).toInt(&ok);
                if (ok) {
                    selectArchiveOverviewPosition(position);
                }
            }
            wake();
        }
        return;
    }
    if (value == "performance:toggle") {
        emit performanceRequested();
        return;
    }
    // 窗口模式由 Qt 原生窗口处理，不进入音乐状态或场景动画。
    if (value == "window:fullscreen") {
        toggleFullscreen();
        return;
    }
    app->hud.action(value);
    // 连续拖动只更新页面位置，不反复同步查询后台播放服务。
    const bool scrollGesture =
        value.startsWith("mobile:lyrics-") || value == "mobile:archive-begin" ||
        value == "mobile:archive-release" || value.startsWith("mobile:comments-drag:") ||
        value == "mobile:comments-release" || value.startsWith("mobile:discover-scroll");
    if (!app->hud.compactLayout() || !scrollGesture) {
        pollMedia();
    }
#ifdef Q_OS_WIN
    wake(WakeSource::HudInput);
#else
    wake();
#endif
}

void Engine::playSurfaceSound(bool opened) {
    if (!compactLayout()) {
        app->hud.playSurfaceSound(opened);
    }
}
/**
 * 将输入控件的原始数据转换为原生业务操作
 */
void Engine::submitForm(QString account, QString captcha) {
    QJsonObject values;
    if (app->hud.modal == "login") {
        values = {{"account", account}, {"captcha", captcha}};
    } else {
        values = {{"name", account}};
    }
    app->hud.form(values);
    wake();
}
void Engine::setWindow(QWindow *window, QQuickWindow *renderWindow) {
#ifdef Q_OS_DARWIN
    if (m_window != window || !m_appleHudGlass) {
        m_appleHudGlass = window ? std::make_unique<AppleHudGlass>() : nullptr;
    }
#endif
    m_window = window;
    m_renderWindow = renderWindow ? renderWindow : qobject_cast<QQuickWindow *>(window);
}
int Engine::frameIntervalMs() const {
    // 返回 >0 表示「人为覆盖帧间隔」；返回 -1 表示交给 tick() 里的动态自适应。
    // 刻意不设固定周期：任何常数都会把帧周期变成「工作量 + 常数」，机器再快也上不去。
    // 也不从屏幕刷新率推导：上限应该由呈现侧决定，而不是先给自己设一道墙。
    // RHINE_TICK_MS 仅保留为排障旋钮：想人为压低帧率时设 4..100。
    static const int overrideMs = qEnvironmentVariableIntValue("RHINE_TICK_MS");
    if (overrideMs >= 4 && overrideMs <= 100) {
        return overrideMs;
    }
    return -1;
}

void Engine::sendLoginCode(QString phone) {
    if (app->hud.modal == "login" && app->music.loginMethod == "phone") {
        app->music.sendLoginCode(phone);
        wake();
    }
}
/**
 * 最小化时保留最大化或全屏标记
 */
void Engine::minimizeWindow() {
    if (!m_window) {
        return;
    }
    m_window->setWindowStates(m_window->windowStates() | Qt::WindowMinimized);
    m_window->setVisible(true);
}
void Engine::toggleFullscreen() {
    if (!m_window) {
        return;
    }
    if (m_window->visibility() == QWindow::FullScreen) {
        m_window->setVisibility(m_windowedVisibility);
    } else {
        m_windowedVisibility =
            m_window->visibility() == QWindow::Maximized ? QWindow::Maximized : QWindow::Windowed;
        m_window->showFullScreen();
    }
}
void Engine::gamepadPressed(const QString &button) {
    if (button == "up") {
        key("ArrowUp", false);
    } else if (button == "down") {
        key("ArrowDown", false);
    } else if (button == "left") {
        key("ArrowLeft", false);
    } else if (button == "right") {
        key("ArrowRight", false);
    } else if (button == "a") {
        key("Enter", false);
    } else if (button == "b") {
        key("Escape", false);
    } else if (button == "select") {
        action("menu");
    } else if (button == "start") {
        action("home");
    } else if (button == "lb") {
        action("column-prev");
    } else if (button == "rb") {
        action("column-next");
    } else if (button == "lt") {
        action("player:prev");
    } else if (button == "rt") {
        action("player:next");
    } else if (button == "ls") {
        action("player:toggle");
    } else if (button == "rs") {
        action("player:open");
    }
}

bool Engine::keyEvent(int keyCode, int modifiers, QString text, bool autoRepeat) {
    const bool accepted = keyEventImpl(keyCode, modifiers, text, autoRepeat);
    // 探针：确认按键真的走进了 QML 输入层，以及有没有被消费掉（RHINE_KEY_PROBE=1）。
    if (qEnvironmentVariableIntValue("RHINE_KEY_PROBE") == 1) {
        qInfo().noquote() << "按键到达输入层: 键" << keyCode << "接受" << accepted;
    }
    return accepted;
}

bool Engine::keyEventImpl(int keyCode, int modifiers, QString text, bool autoRepeat) {
    const auto combination = QKeyCombination(Qt::KeyboardModifiers::fromInt(modifiers), Qt::Key(keyCode));
    if (handleArchiveShortcut(combination, autoRepeat)) {
        return true;
    }
    switch (keyCode) {
    case Qt::Key_MediaTogglePlayPause:
    case Qt::Key_MediaPlay:
    case Qt::Key_MediaPause:
        action("player:toggle");
        return true;
    case Qt::Key_MediaNext:
        action("player:next");
        return true;
    case Qt::Key_MediaPrevious:
        action("player:prev");
        return true;
    case Qt::Key_Left:
        text = "ArrowLeft";
        break;
    case Qt::Key_Right:
        text = "ArrowRight";
        break;
    case Qt::Key_Up:
    case Qt::Key_Down: {
        const bool up = keyCode == Qt::Key_Up;
#ifdef Q_OS_MACOS
        if (archiveInputAvailable() && (modifiers & Qt::AltModifier)) {
            text = up ? "PageUp" : "PageDown";
            break;
        }
#endif
        if (autoRepeat && modifiers == Qt::NoModifier && archiveInputAvailable() &&
            scene.hasArchiveTracks() && !app->music.isLocal()) {
            // Let the visible window settle before fetching cold thumbnails for passing rows.
            m_archiveSpineDownloadAfter = clock.elapsed() + 120;
        }
        text = up ? "ArrowUp" : "ArrowDown";
        break;
    }
    case Qt::Key_PageUp:
    case Qt::Key_PageDown:
        if (!archiveInputAvailable()) {
            return false;
        }
        text = keyCode == Qt::Key_PageUp ? "PageUp" : "PageDown";
        break;
    case Qt::Key_Return:
    case Qt::Key_Enter:
        text = "Enter";
        break;
    case Qt::Key_Escape:
        text = "Escape";
        break;
    case Qt::Key_Tab:
        text = modifiers & Qt::ShiftModifier ? "Backtab" : "Tab";
        break;
    case Qt::Key_Backtab:
        text = "Backtab";
        break;
    default:
        break;
    }
    if (text.isEmpty()) {
        return false;
    }
    // Qt 在 macOS 将 ControlModifier 映射到命令键。
    key(text, modifiers & Qt::ControlModifier);
    return true;
}
bool Engine::handleArchiveShortcut(QKeyCombination combination, bool autoRepeat) {
    auto &music = app->music;
    if (!music.desktopArchiveEnabled() || (compactLayout() && !PlatformFeatures::isIPad()) ||
        scene.mode() != "archive" || scene.viewerOpen() ||
        m_archiveOverview || !app->hud.modal.isEmpty() || app->hud.lyricsMode || app->hud.commentsMode ||
        music.current["kind"] != "song") {
        return false;
    }
    const auto shortcut = app->shortcuts.localAction(combination);
    const bool enter = combination.key() == Qt::Key_Return || combination.key() == Qt::Key_Enter;
    if (shortcut.isEmpty()) {
        // 清除或改绑后，Enter 不应落入旧的播放或详情操作。
        return enter;
    }
    if (autoRepeat) {
        return true;
    }
    cancelArchiveInput();
    if (shortcut == "archive-play") {
        if (app->hud.archiveEnterOpensDetails()) {
            action("open");
            return true;
        }
        music.playSelectedArchiveTrack();
    } else if (shortcut == "archive-append") {
        app->hud.showQueueFeedback(false, music.appendSelectedArchiveTrack());
    } else if (shortcut == "archive-next") {
        app->hud.showQueueFeedback(true, music.queueSelectedArchiveTrackNext());
    }
    wake();
    return true;
}
void Engine::searchAccepted(QString text, int modifiers) {
    if (modifiers & Qt::ControlModifier) {
        key("Enter", true);
    } else {
        app->hud.setQuery(text, true);
        wake();
    }
}
void Engine::wheelInput(double x, double y, double pixelDelta, double angleDelta) {
    if (!routeArchiveWheel({x, y}, {0, qRound(pixelDelta)}, {0, qRound(angleDelta)}, Qt::NoScrollPhase)) {
        wheel(x, y, pixelDelta != 0 ? pixelDelta : angleDelta / 8, pixelDelta != 0);
    }
}
void Engine::adjustPlayer(QString control, double x, double width) {
    if (width <= 0 || (control != "seek" && control != "volume")) {
        return;
    }
    action("player:" + control + "-fraction:" + QString::number(std::clamp(x / width, 0., 1.), 'g', 16));
}
void Engine::setGlassSeekExpanded(bool expanded) {
    if (app->hud.setGlassSeekExpanded(expanded)) {
        wake(false);
    }
}
void Engine::query(QString value) {
    app->hud.setQuery(value);
    wake();
}
void Engine::key(QString value, bool command) {
    const bool archiveInput = archiveInputAvailable();
    const bool columnKey = value == "ArrowLeft" || value == "ArrowRight";
    if (!command && columnKey && archiveInput) {
        const qint64 now = clock.elapsed();
        // Accept the first key immediately. Ignore events inside the interval so
        // releasing the key never leaves a backlog of rack changes.
        if (m_archiveColumnKeyAt >= 0 && now - m_archiveColumnKeyAt < ArchiveColumnKeyIntervalMs) {
            return;
        }
        m_archiveColumnKeyAt = now;
    }
    if (m_archiveOverview && archiveInput) {
        if (!command) {
            if (value == "Enter") {
                confirmArchiveOverview();
            } else if (value == "Escape") {
                cancelArchiveInput();
            } else if (value == "ArrowUp" || value == "ArrowDown" || columnKey) {
                releaseArchiveGesture();
                const int direction = value == "ArrowUp" || value == "ArrowRight" ? -1 : 1;
                previewArchiveOverview(m_archiveOverview->selected + direction);
            }
        }
        wake();
        return;
    }
    cancelArchiveInput();
    if (archiveInput && scene.hasArchiveTracks() && !command) {
        auto &music = app->music;
        int step = 0;
        if (value == "ArrowUp" || value == "ArrowDown") {
            step = value == "ArrowUp" ? -1 : 1;
        } else if (value == "PageUp" || value == "PageDown") {
            step = value == "PageUp" ? -8 : 8;
        }
        if (step != 0) {
            const auto count = music.libraryItems().size();
            if (count > 1 && (!music.archiveTrackHasMore() || music.archiveTrackIndex() + step < count)) {
                scene.setArchiveCommitOffset(0, step);
                m_archiveDirty = true;
            }
        } else if (columnKey) {
            // Left follows the next rack in archive order, even across sparse positions.
            const int offset = music.archiveColumnStepOffset(value == "ArrowLeft");
            if (offset != 0) {
                scene.setArchiveCommitOffset(offset, 0);
                m_archiveDirty = true;
            }
        }
    }
    app->hud.key(value, command);
    wake();
}
void Engine::settingsSearch(QString text) {
    app->hud.setSettingsSearch(text);
    wake();
}

bool Engine::stopSettingsFlick() {
    return app->hud.stopSettingsFlick();
}

void Engine::dragSettings(double stageDistance) {
    app->hud.dragSettings(stageDistance);
    wake();
}

void Engine::flickSettings(double stageVelocity) {
    if (app->hud.flickSettings(stageVelocity)) {
        wake();
    }
}

bool Engine::stopCompactFlick() {
    return app->hud.stopCompactFlick();
}

void Engine::dragCompactScroll(double stageDistance, QString discoverRail) {
    app->hud.dragCompactScroll(stageDistance, discoverRail);
    wake();
}

void Engine::flickCompactScroll(double stageVelocity, QString discoverRail) {
    if (app->hud.flickCompactScroll(stageVelocity, discoverRail)) {
        wake();
    }
}

void Engine::pointer(QString type, double x, double y) {
    if (type == "pointerdown") {
        stopCompactFlick();
    }
    if (type == "pointermove" && m_archivePress) {
        if (!coalescingTrackDrag()) {
            // Resolve the threshold and axis before coalescing later drag coordinates.
            routeArchivePointer(type, {x, y});
            wake();
            return;
        }
        m_pointerX = x;
        m_pointerY = y;
        if (!std::exchange(m_pointerPending, true)) {
            wake(WakeSource::ArchiveMotion);
        }
        return;
    }
    if (type == "pointermove") {
        if (m_pointerX == x && m_pointerY == y && !m_pointerPending) {
            return;
        }
        m_pointerX = x;
        m_pointerY = y;
        m_pointerPending = true;
    } else {
        flushPointer();
        if (!routeArchivePointer(type, {x, y})) {
            app->pointer(type, x, y);
        }
        if (type == "pointerdown") {
            m_pressed = true;
        }
        if (type == "pointerup" || type == "pointercancel" || type == "pointerleave") {
            m_pressed = false;
        }
    }
    wake();
}
bool Engine::coalescingTrackDrag() const {
#ifdef Q_OS_WIN
    return m_archivePress && m_archivePress->moving && !m_archiveOverview;
#else
    return false;
#endif
}

bool Engine::archiveInputAvailable(bool allowCompact) const {
    return app && app->music.desktopArchiveViewing() && (allowCompact || !compactLayout()) && scene.mode() == "archive" &&
           !scene.viewerOpen() && app->hud.modal.isEmpty() && !app->hud.lyricsMode && !app->hud.commentsMode;
}

bool Engine::archiveInputHit(QPointF point) const {
    if (compactLayout()) {
        const double listTop = app->hud.state()["archiveListY"].toDouble();
        if (listTop > 0 && point.y() >= listTop) {
            return true;
        }
    }
    if (app->hud.playerBounds && app->hud.playerBounds->contains(point)) {
        return true;
    }
    const bool list = app->hud.trackListMode;
    for (const auto &value : app->hud.hits) {
        const auto hit = value.toObject();
        const auto action = hit["action"].toString();
        if (list && (action.startsWith("archive:track:") || action.startsWith("archive:track-play:"))) {
            continue;
        }
        if (QRectF(hit["x"].toDouble(), hit["y"].toDouble(), hit["width"].toDouble(),
                   hit["height"].toDouble())
                .contains(point)) {
            return true;
        }
    }
    return false;
}

void Engine::syncArchiveScene() {
    const auto &music = app->music;
    const bool active = music.desktopArchiveViewing();
    if (!active) {
        if (m_archiveScene) {
            cancelArchiveInput();
            scene.clearArchiveColumns();
            m_archiveDirty = true;
        }
        m_archiveScene = false;
        if (m_archiveDirty && !scene.showsArchiveSpineTitles()) {
            scene.setArchiveSlotSpines(music.archiveSlotSpines());
        }
        m_archiveDirty = false;
        return;
    }
    const QString playingKey = music.player.state["playing"].toBool() && !music.player.current.isEmpty()
                                   ? music.archivePlaybackKey()
                                   : QString{};
    if (m_archiveScene && !m_archiveDirty && m_archivePlayingKey == playingKey) {
        return;
    }
    const auto contentRevision = music.archiveContentRevision();
    const int position = music.archiveColumnPosition();
    const int track = music.archiveTrackIndex();
    if (m_archiveScene && !m_archiveOverview && m_archiveContentRevision == contentRevision &&
        m_archivePlayingKey == playingKey && scene.trySelectArchiveCell(position, track)) {
        m_archiveDirty = false;
        return;
    }
    m_archiveContentRevision = contentRevision;
    m_archivePlayingKey = playingKey;
    static const bool traceArchive = qEnvironmentVariableIntValue("RHINE_ARCHIVE_LOAD_TRACE") == 1;
    QElapsedTimer archiveClock;
    if (traceArchive) {
        archiveClock.start();
    }
    const auto archiveColumns = music.archiveColumns();
    QJsonArray columns;
    for (const auto &column : archiveColumns) {
        columns.append(QJsonObject{{"key", column.key},
                                   {"title", column.title},
                                   {"kind", column.kind},
                                   {"position", column.position},
                                   {"selected", column.selected},
                                   {"playing", column.key == playingKey},
                                   {"artist", column.subtitle},
                                   {"total", column.total},
                                   {"songs", column.songs}});
    }
    scene.setArchiveColumns(std::move(columns), position, track);
    if (traceArchive) {
        qInfo("archive_playlist_probe event=scene epoch=%lld request=0 songs=%lld current=1 elapsed_us=%lld",
              QDateTime::currentMSecsSinceEpoch(), static_cast<long long>(music.libraryItems().size()),
              archiveClock.nsecsElapsed() / 1000);
    }
    if (!scene.hasArchiveTracks()) {
        cancelArchiveInput();
    } else if (m_archiveOverview) {
        syncArchiveOverview(archiveColumns);
    }
    m_archiveScene = true;
    m_archiveDirty = false;
}

int Engine::ArchiveOverview::wrapped(int index) const {
    const int count = int(columns.size());
    return (index % count + count) % count;
}

int Engine::ArchiveOverview::lane(int index) const {
    return -compactOrigin - index;
}

double Engine::ArchiveOverview::indexForLane(double targetLane) const {
    if (columns.size() <= 1) {
        return double(selected);
    }
    return -compactOrigin - targetLane;
}

void Engine::releaseArchiveGesture() {
    if (m_archivePress && m_archiveSwipePlayback) {
        m_archiveSwipeTimer.start();
    }
    if (m_archivePress || m_archiveWheelEnd >= 0) {
        if (m_archiveOverview) {
            previewArchiveOverview(m_archiveOverview->selected);
        } else {
            scene.setArchiveGesture(false);
        }
    }
    if (coalescingTrackDrag()) {
        m_pointerPending = false;
    }
    m_archivePress.reset();
    m_archivePointerSequence = false;
    m_archiveWheelEnd = -1;
    m_archiveWheelDistance = 0;
}

void Engine::cancelArchiveInput() {
    cancelArchiveSwipePlayback();
    if (m_archiveOverview) {
        m_archiveColumnKeyAt = -1;
        scene.setArchiveOverviewPositions(std::nullopt);
        app->music.archiveOverviewActive = false;
        m_archiveOverview.reset();
        scene.setArchiveGesture(false);
        app->music.prefetchArchiveOverview(std::nullopt);
    }
    releaseArchiveGesture();
}

void Engine::cancelArchiveSwipePlayback() {
    m_archiveSwipeTimer.stop();
    m_archiveSwipePlayback.reset();
}

void Engine::queueArchiveSwipePlayback(int origin, qint64 target) {
    auto &music = app->music;
    if (!music.directory) {
        return;
    }
    const auto songs = music.libraryItems();
    const auto count = songs.size();
    if (!count) {
        return;
    }
    const bool waitForPage = target >= count && music.archiveTrackHasMore();
    if (!waitForPage) {
        target = (target % count + count) % count;
    }
    const bool sameFolder = m_archiveSwipePlayback && m_archiveSwipePlayback->folder.lock() == music.directory;
    const auto previousOrigin = sameFolder ? m_archiveSwipePlayback->origin : origin;
    if (!music.archiveCommitTrackTarget(target, false)) {
        return;
    }
    if (target == previousOrigin) {
        cancelArchiveSwipePlayback();
        return;
    }
    const auto originSong = sameFolder ? m_archiveSwipePlayback->originSong
                                : PlaybackQueue::identity(songs.at(origin).toObject());
    m_archiveSwipePlayback = ArchiveSwipePlayback{
        music.directory, previousOrigin, originSong,
        waitForPage ? QString{} : PlaybackQueue::identity(songs.at(target).toObject())};
    m_archiveSwipeTimer.start();
}

void Engine::submitArchiveSwipePlayback() {
    auto pending = std::exchange(m_archiveSwipePlayback, std::nullopt);
    m_archiveSwipeTimer.stop();
    auto &music = app->music;
    if (!pending || m_archiveOverview || !archiveInputAvailable(true) || !music.directory ||
        pending->folder.lock() != music.directory) {
        return;
    }
    const auto songs = music.libraryItems();
    if (songs.isEmpty()) {
        return;
    }
    if (!pending->song.isEmpty()) {
        const auto track = std::find_if(songs.cbegin(), songs.cend(), [&pending](const auto &song) {
            return PlaybackQueue::identity(song.toObject()) == pending->song;
        });
        if (track != songs.cend()) {
            music.archiveSelectTrack(int(track - songs.cbegin()), true);
        }
    } else if (!music.archivePlayPendingTrack()) {
        const int track = music.archiveTrackIndex();
        const auto selected = PlaybackQueue::identity(songs.at(track).toObject());
        if (!selected.isEmpty() && selected != pending->originSong) {
            music.archiveSelectTrack(track, true);
        }
    }
    wake();
}

void Engine::syncArchiveOverview(const QVector<MusicLibrary::ArchiveColumn> &columns) {
    auto &overview = *m_archiveOverview;
    QVector<ArchiveOverview::Column> positions;
    QSet<int> allowed;
    for (const auto &column : columns) {
        if (column.kind == "album" ? overview.albums : overview.playlists) {
            positions.append({column.key, column.position});
            allowed.insert(column.position);
        }
    }
    const int base = app->music.archiveColumnPosition();
    const auto anchor = std::lower_bound(positions.cbegin(), positions.cend(), base,
        [](const auto &column, int pos) { return column.position < pos; });
    const int anchorIndex = std::clamp(int(anchor - positions.cbegin()), 0, std::max(0, int(positions.size()) - 1));
    const int compactOrigin = base - anchorIndex;
    scene.setArchiveOverviewPositions(std::move(allowed), anchorIndex);
    const int period = columns.isEmpty() ? 1 : columns.back().position - columns.front().position + 1;
    if (overview.columns == positions && overview.period == period && overview.basePosition == base &&
        overview.compactOrigin == compactOrigin) {
        return;
    }
    const int previous = overview.position();
    const QString previousKey = previous < 0 ? QString{} : overview.columns.at(overview.wrapped(overview.selected)).key;
    const int desired = previous < 0 ? base : previous;
    const double oldLane = previous < 0 ? -base : overview.lane(overview.selected);
    overview.columns = std::move(positions);
    overview.basePosition = base;
    overview.period = period;
    overview.compactOrigin = compactOrigin;
    if (overview.columns.isEmpty()) {
        overview.selected = 0;
        scene.setArchiveGesture(true);
        app->music.prefetchArchiveOverview(std::nullopt);
        return;
    }
    auto nearest = std::find_if(overview.columns.cbegin(), overview.columns.cend(),
        [&](const auto &column) { return column.key == previousKey; });
    if (nearest == overview.columns.cend()) {
        nearest = std::min_element(overview.columns.cbegin(), overview.columns.cend(),
            [desired](const auto &a, const auto &b) { return std::abs(a.position - desired) < std::abs(b.position - desired); });
    }
    const int index = int(nearest - overview.columns.cbegin());
    const int displayPeriod = int(overview.columns.size());
    const int repeat = qRound((overview.lane(index) - oldLane) / displayPeriod);
    overview.selected = index + repeat * int(overview.columns.size());
    previewArchiveOverview(overview.selected);
    app->music.prefetchArchiveOverview(overview.position());
    if (m_archivePress) {
        m_archivePress->overviewLane = overview.lane(overview.selected);
    }
}

void Engine::previewArchiveOverview(double index, bool direct) {
    auto &overview = *m_archiveOverview;
    const int previous = overview.position();
    if (overview.columns.isEmpty()) {
        return;
    }
    if (overview.columns.size() == 1) {
        const double pull = direct ? .16 * std::tanh((index - overview.selected) / .16) : 0.;
        scene.setArchiveGesture(true, overview.lane(overview.selected) + overview.basePosition - pull, 0, direct);
        return;
    }
    overview.selected = qRound(index);
    const int lower = int(std::floor(index));
    double lane = std::lerp(double(overview.lane(lower)), double(overview.lane(lower + 1)), index - lower);
    // A shallow detent only around a visible rack, even when filters leave a gap.
    const double offset = lane - overview.lane(overview.selected);
    if (direct && std::abs(offset) < .5) {
        lane -= .045 * std::sin(2. * std::numbers::pi * offset);
    }
    scene.setArchiveGesture(true, lane + overview.basePosition, 0, direct);
    if (overview.position() != previous) {
        app->music.prefetchArchiveOverview(overview.position());
    }
}

void Engine::selectArchiveOverviewPosition(int position) {
    auto &overview = *m_archiveOverview;
    releaseArchiveGesture();
    const auto target = std::find_if(overview.columns.cbegin(), overview.columns.cend(), [position](const auto &column) {
        return column.position == position;
    });
    if (target != overview.columns.cend()) {
        const int index = int(target - overview.columns.cbegin());
        const int count = int(overview.columns.size());
        // 跳到列表附近的同一排，避免跨过首尾时镜头绕完整一圈。
        const int repeat = qRound(double(overview.selected - index) / count);
        previewArchiveOverview(index + repeat * count);
    }
}

void Engine::confirmArchiveOverview() {
    const auto &overview = *m_archiveOverview;
    const int position = overview.position();
    if (position < 0) { return; }
    const int displayOffset = overview.lane(overview.selected) + overview.basePosition;
    const int sourceOffset = overview.basePosition - position;
    const int offset = sourceOffset + qRound(double(displayOffset - sourceOffset) / overview.period) * overview.period;
    cancelArchiveInput();
    if (offset != 0) {
        scene.setArchiveCommitOffset(offset, 0);
        m_archiveDirty = true;
        app->music.archiveSelectColumnAtPosition(position);
    }
}

void Engine::updateArchiveGestureHint(qint64 now) {
    app->hud.setArchiveOverviewSelection(
        m_archiveOverview ? std::optional{m_archiveOverview->position()} : std::nullopt,
        !m_archiveOverview || m_archiveOverview->playlists, !m_archiveOverview || m_archiveOverview->albums);
    if (m_archiveOverview) {
        app->hud.setArchiveGestureHint({}, 0.);
        return;
    }
    if (const auto &press = m_archivePress) {
        if (press->moving) {
            app->hud.setArchiveGestureHint(QStringLiteral("正在选歌中"), 1.);
            return;
        }
        if (const auto elapsed = now - press->started; !compactLayout() && elapsed >= ArchiveHoldHintDelayMs) {
            app->hud.setArchiveGestureHint(QStringLiteral("继续长按切换专辑"),
                                           std::clamp(double(elapsed) / ArchiveHoldMs, 0., 1.));
            return;
        }
    }
    app->hud.setArchiveGestureHint({}, 0.);
}

void Engine::advanceArchiveInput(qint64 now) {
    if (!m_archivePress && !m_archiveOverview && m_archiveWheelEnd < 0) {
        return;
    }
    if (!archiveInputAvailable(true) || (m_archiveOverview && (compactLayout() || !scene.hasArchiveTracks()))) {
        cancelArchiveInput();
        return;
    }
    if (m_archiveOverview) {
        // 正常播放和加载会同步同列曲目，远景只跟随列的选择。
        return;
    }
    const auto &music = app->music;
    if ((m_archivePress && (m_archivePress->position != music.archiveColumnPosition() ||
                            m_archivePress->track != music.archiveTrackIndex())) ||
        (m_archiveWheelEnd >= 0 && (m_archiveWheelColumn != music.archiveColumnPosition() ||
                                    m_archiveWheelTrack != music.archiveTrackIndex()))) {
        releaseArchiveGesture();
        return;
    }
    if (!compactLayout() && m_archivePress && !m_archivePress->moving && now - m_archivePress->started >= ArchiveHoldMs) {
        cancelArchiveSwipePlayback();
        m_archiveColumnKeyAt = -1;
        m_archiveOverview.emplace();
        app->music.archiveOverviewActive = true;
        syncArchiveOverview(music.archiveColumns());
        return;
    }
    if (m_archiveWheelEnd >= 0 && now >= m_archiveWheelEnd) {
        const auto offset = qRound(m_archiveWheelDistance / ArchiveTrackDragPitch);
        const auto track = m_archiveWheelTrack;
        cancelArchiveInput();
        const int count = int(music.libraryItems().size());
        if (count > 0 && offset != 0) {
            if (!music.archiveTrackHasMore() || track + offset < count) {
                scene.setArchiveCommitOffset(0, offset);
                m_archiveDirty = true;
            }
            app->hud.scrollArchiveTracks(offset);
        }
    }
}

bool Engine::routeArchivePointer(const QString &type, QPointF point) {
    if (app->music.desktopArchiveEnabled()) {
        if (type == "pointermove") {
            app->hud.setArchiveHover(point);
        } else if (type == "pointerleave" || type == "pointercancel") {
            app->hud.setArchiveHover(std::nullopt);
        }
    }
    if (type == "pointercancel" || type == "lostpointercapture") {
        const bool handled = m_archivePointerSequence;
        releaseArchiveGesture();
        return handled;
    }
    if (!archiveInputAvailable(true)) {
        cancelArchiveInput();
        return false;
    }
    if (!scene.hasArchiveTracks() || app->hud.trackListMode) {
        cancelArchiveInput();
        return true;
    }
    if (type == "pointerdown") {
        releaseArchiveGesture();
        m_archivePointerSequence = true;
        if (!archiveInputHit(point)) {
            const auto &music = app->music;
            const int track = music.archiveTrackIndex();
            m_archivePress = ArchivePress{point, clock.elapsed(), music.archiveColumnPosition(), track, track};
            m_archiveSwipeTimer.stop();
            if (m_archiveOverview) {
                const auto &overview = *m_archiveOverview;
                m_archivePress->enteredInOverview = true;
                m_archivePress->overviewLane = -overview.basePosition + scene.archiveLaneCameraOffset();
                scene.setArchiveIndexHover(std::nullopt);
            }
        }
        return true;
    }
    if (type == "pointerleave") {
        scene.setArchiveIndexHover(std::nullopt);
        if (!m_archivePress) {
            scene.pointer(type, 0, 0);
        }
        return true;
    }
    if (!m_archivePress) {
        if (type == "pointermove" && !m_archivePointerSequence) {
            if (m_archiveOverview) {
                scene.setArchiveIndexHover(archiveInputHit(point) ? std::nullopt : std::optional{point});
            } else if (!archiveInputHit(point)) {
                scene.pointer(type, point.x(), point.y());
            }
        }
        if (type == "pointerup") {
            m_archivePointerSequence = false;
        }
        return true;
    }
    if (type != "pointermove" && type != "pointerup") {
        return true;
    }
    advanceArchiveInput(clock.elapsed());
    if (!m_archivePress) {
        return true;
    }
    auto &press = *m_archivePress;
    const auto displacement = point - press.origin;
    const bool moved = std::hypot(displacement.x(), displacement.y()) * (m_height / 1080.) > 8.;
    if (moved || press.moving) {
        auto &music = app->music;
        if (!press.moving) {
            press.moving = true;
            press.horizontal = std::abs(displacement.x()) > std::abs(displacement.y());
        }
        if (m_archiveOverview) {
            if (!m_archiveOverview->columns.isEmpty()) {
                const auto delta = QPointF::dotProduct(point - press.lastDragPoint, scene.archiveColumnAxis());
                auto &overview = *m_archiveOverview;
                press.overviewLane -= delta / scene.archiveColumnPitch();
                press.lastDragPoint = point;
                const double index = overview.columns.size() == 1
                    ? overview.selected + overview.lane(overview.selected) - press.overviewLane
                    : overview.indexForLane(press.overviewLane);
                previewArchiveOverview(index, true);
            }
        } else if (const auto trackCount = music.libraryItems().size(); trackCount > 0) {
            const double distance = press.horizontal ? displacement.x() : displacement.y();
            const double position = press.track - distance / ArchiveTrackDragPitch;
            press.target = qRound(position);
            const auto last = double(trackCount - 1);
            const auto preview = music.archiveTrackHasMore() ? std::min(position, last) : position;
            scene.setArchiveGesture(false, 0, preview - press.track);
        }
    }
    if (type == "pointerup") {
        const auto done = press;
        releaseArchiveGesture();
        if (m_archiveOverview) {
            if (done.enteredInOverview && !done.moving && !archiveInputHit(point)) {
                if (const auto picked = scene.archiveIndexPick(point.x(), point.y())) {
                    const auto &overview = *m_archiveOverview;
                    const int copy = qRound(overview.indexForLane(-overview.basePosition + picked->laneOffset));
                    if (copy == overview.selected) {
                        confirmArchiveOverview();
                    } else {
                        previewArchiveOverview(copy);
                    }
                }
            }
            return true;
        }
        auto &music = app->music;
        if (done.moving) {
            if (done.target != done.track && !music.libraryItems().isEmpty()) {
                const int count = int(music.libraryItems().size());
                if (!music.archiveTrackHasMore() || done.target < count) {
                    scene.setArchiveCommitOffset(0, done.target - done.track);
                    m_archiveDirty = true;
                }
                const bool useCompactPlay = compactLayout() && !PlatformFeatures::isIPad();
                const auto dragAction = useCompactPlay ? MusicLibrary::TrackAction::Play : app->hud.archiveDragAction();
                if (dragAction == MusicLibrary::TrackAction::Play) {
                    queueArchiveSwipePlayback(done.track, done.target);
                } else {
                    cancelArchiveSwipePlayback();
                    music.selectArchiveTrack(done.target, dragAction, true);
                }
            }
        } else if (!archiveInputHit(point)) {
            if (const auto picked = scene.archivePick(point.x(), point.y());
                picked && picked->x() == done.position) {
                cancelArchiveSwipePlayback();
                app->hud.clickArchiveDisc(picked->y());
            }
        }
    }
    return true;
}

bool Engine::routeArchiveWheel(QPointF point, QPoint pixel, QPoint angle, Qt::ScrollPhase phase) {
    if (m_archiveOverview && archiveInputAvailable()) {
        return true;
    }
    if (!archiveInputAvailable(PlatformFeatures::desktopHudAvailable()) ||
        (!m_archivePress && archiveInputHit(point) && m_archiveWheelEnd < 0)) {
        return false;
    }
    if (m_archivePress) {
        return true;
    }
    cancelArchiveSwipePlayback();
    auto &music = app->music;
    const int count = int(music.libraryItems().size());
    if (!count) {
        return true;
    }
    if (pixel.isNull() && phase == Qt::NoScrollPhase) {
        if (angle.y() != 0) {
            app->hud.scrollArchiveTracks(angle.y() < 0 ? 1 : -1);
            wake();
        }
        return true;
    }
    const bool starting = phase == Qt::ScrollBegin || m_archiveWheelEnd < 0;
    if (starting) {
        m_archiveWheelTrack = music.archiveTrackIndex();
        m_archiveWheelColumn = music.archiveColumnPosition();
        m_archiveWheelDistance = 0;
    }
    if (std::abs(pixel.y()) >= std::abs(pixel.x())) {
        const auto delta = pixel.isNull() ? angle.y() / 2.4 : pixel.y();
        m_archiveWheelDistance -= delta;
    }
    const auto now = clock.elapsed();
    m_archiveWheelEnd = phase == Qt::ScrollEnd ? now : now + 150;
    if (!app->hud.trackListMode) {
        const double offset = m_archiveWheelDistance / ArchiveTrackDragPitch;
        const auto preview = music.archiveTrackHasMore()
                                 ? std::min(offset, double(count - 1 - m_archiveWheelTrack))
                                 : offset;
        scene.setArchiveGesture(false, 0, preview);
    }
    advanceArchiveInput(now);
#ifdef Q_OS_WIN
    if (!starting && m_archiveWheelEnd >= 0) {
        // Only the first packet and the final selection need to bypass the frame-consumption gate.
        wake(WakeSource::ArchiveMotion);
        return true;
    }
#endif
    wake();
    return true;
}

void Engine::wheel(double x, double y, double delta, bool pixels) {
    if (!std::isfinite(delta) || delta == 0) {
        return;
    }
    m_wheelX = x;
    m_wheelY = y;
    m_wheelDelta += delta;
    if (pixels) {
        m_wheelSteps += -delta / WHEEL_STEP_PIXELS;
        // 单独保留连续舞台位移，避免触控板不足一行的输入被整数行索引吞掉。
        m_wheelDistance += -delta / (m_height / 1080.);
    } else {
        // 列表按格立即推进一行，只有设置页和歌词需要平滑的连续距离。
        m_wheelSteps += delta < 0 ? 1 : -1;
        // 这里的 15 是「一格滚轮 = 15 个步进单位」的距离换算，和上面的舞台像素除数无关。
        const auto distance = -delta / 15. * WHEEL_DISTANCE_PER_NOTCH;
        if (app->hud.reduced) {
            m_wheelDistance += distance;
        } else {
            m_wheelRemainingDistance += distance;
        }
    }
    m_wheelPending = true;
    wake();
}
/**
 * 按顺序同步场景、音乐和 HUD 帧数据，保持绘制与命中区域一致。
 */
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
// RHINE_STEP_PROBE=1：拆开引擎每拍成本，并区分"干活"与"等待"。
// 墙钟远大于线程 CPU 时间 => 这一拍是在阻塞（锁、GPU、内存回读），不是算得多。
static double stepWallSum = 0, stepCpuSum = 0, stepAppSum = 0, stepRestSum = 0;
static int stepProbeFrames = 0;

static double threadCpuMs() {
    timespec ts{};
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts);
    return double(ts.tv_sec) * 1e3 + double(ts.tv_nsec) / 1e6;
}

#endif
void Engine::updateArchiveSpineCovers(const QJsonArray &tracks) {
    const bool scopeChanged = m_archiveSpineEpoch != host.epoch;
    if (!scopeChanged && tracks == m_archiveSpineTracks) {
        return;
    }
    if (scopeChanged) {
        m_archiveSpineEpoch = host.epoch;
        ++m_archiveSpineGeneration;
        m_archiveSpineCacheLoads.clear();
        m_archiveSpineCacheMisses.clear();
        m_archiveSpineLoads.clear();
        m_archiveSpineColors.clear();
        m_archiveSpineColorCache.clear();
        m_archiveSpineChanged = true;
    }
    m_archiveSpineTracks = tracks;
    m_archiveSpineCovers.clear();
    QSet<QString> visible;
    QStringList otherCovers;
    QSet<QString> priorityCovers;
    for (const auto &entry : tracks) {
        const auto track = entry.toObject();
        const auto url = track.value("cover").toString();
        if (!url.isEmpty() && track.value("focused").toBool()) {
            m_archiveSpineCovers.removeOne(url);
            m_archiveSpineCovers.prepend(url);
            priorityCovers.insert(url);
        } else if (!url.isEmpty() && track.value("priority").toBool() && !priorityCovers.contains(url)) {
            priorityCovers.insert(url);
            m_archiveSpineCovers.append(url);
        }
        if (!url.isEmpty() && !visible.contains(url)) {
            visible.insert(url);
            otherCovers.append(url);
            if (!m_archiveSpineColors.contains(url)) {
                if (const auto *color = m_archiveSpineColorCache.object(url)) {
                    m_archiveSpineColors.insert(url, *color);
                }
            }
        }
    }
    for (const auto &url : otherCovers) {
        if (!priorityCovers.contains(url)) {
            m_archiveSpineCovers.append(url);
        }
    }
    m_archiveSpineColors.removeIf([&visible](auto it) { return !visible.contains(it.key()); });
    m_archiveSpineCacheMisses.intersect(visible);
    if (!m_archiveSpineTimer.isActive()) {
        m_archiveSpineTimer.start(0);
    }
}

/** 本地命中无需等待下载名额，两个队列分别限制在途请求。 */
void Engine::loadArchiveSpineCovers() {
    constexpr int maxCacheReads = 4;
    constexpr int maxDownloads = 4;
    const auto generation = m_archiveSpineGeneration;
    const auto downloadDelay = m_archiveSpineDownloadAfter - clock.elapsed();
    bool deferredDownload = false;
    for (const auto &url : std::as_const(m_archiveSpineCovers)) {
        if (m_archiveSpineColors.contains(url) || m_archiveSpineLoads.contains(url)) {
            continue;
        }
        if (!m_archiveSpineCacheMisses.contains(url)) {
            if (m_archiveSpineCacheLoads.size() < maxCacheReads && !m_archiveSpineCacheLoads.contains(url)) {
                m_archiveSpineCacheLoads.insert(url);
                host.lookupArchiveSpineColor(url, [this, url, generation](QColor color) {
                    if (generation != m_archiveSpineGeneration || m_archiveSpineEpoch != host.epoch) {
                        return;
                    }
                    m_archiveSpineCacheLoads.remove(url);
                    if (color.isValid()) {
                        acceptArchiveSpineColor(url, color);
                    } else if (m_archiveSpineCovers.contains(url)) {
                        m_archiveSpineCacheMisses.insert(url);
                    }
                    m_archiveSpineTimer.start(0);
                });
            }
            continue;
        }
        if (downloadDelay > 0) {
            deferredDownload = true;
            continue;
        }
        if (m_archiveSpineLoads.size() >= maxDownloads) {
            continue;
        }
        m_archiveSpineLoads.insert(url);
        host.loadArchiveSpineColor(url, [this, url, generation](QColor color) {
            if (generation != m_archiveSpineGeneration || m_archiveSpineEpoch != host.epoch) {
                return;
            }
            m_archiveSpineLoads.remove(url);
            m_archiveSpineCacheMisses.remove(url);
            acceptArchiveSpineColor(url, color);
            m_archiveSpineTimer.start(0);
        });
    }
    if (deferredDownload && !m_archiveSpineTimer.isActive()) {
        m_archiveSpineTimer.start(int(downloadDelay));
    }
    if (std::exchange(m_archiveSpineChanged, false)) {
        requestSceneContent();
    }
}

void Engine::acceptArchiveSpineColor(const QString &url, QColor color) {
    if (color.isValid()) {
        m_archiveSpineColorCache.insert(url, new QColor(color));
    }
    if (m_archiveSpineCovers.contains(url)) {
        // 失败只完成本次显示，下一次入镜仍可重试。
        m_archiveSpineColors.insert(url, color);
        m_archiveSpineChanged = true;
    }
}

void Engine::step(double time) {
    if (!ready()) {
        return;
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
    }
    const bool stepProbe = qEnvironmentVariableIntValue("RHINE_STEP_PROBE") == 1;
    const double stepT0 = stepProbe ? threadCpuMs() : 0.0;
    const qint64 stepWall0 = stepProbe ? clock.nsecsElapsed() : 0;
    QElapsedTimer stepAppTimer;
    if (stepProbe) {
        stepAppTimer.start();
#endif
    }
    QElapsedTimer frameTimer;
    if (scene.isProfiling()) {
        frameTimer.start();
        // 复用睡眠场景的帧不能沿用上次模拟耗时，否则现场日志会误报瓶颈。
        scene.timings = {};
    }
    ++m_steps;
    if (scene.changed()) {
        ++m_changedSteps;
    }
    // 页面过渡期间不能复用上一份 scene.frame：detail 过渡值逐帧变化，复用会让
    // NativeHud::draw 拿到旧 frame、命令流冻结，hudUpdated 自然也不发。
    const bool hudTransition = clock.elapsed() < m_hudTransitionUntilMs || m_detailGrace;
    // 详情淡入期间绝不复用旧 scene.frame：复用会让 sample() 不被调用，
    // m_detail / m_changed 都停住，正是那个自锁环的入口。
    const bool compact = compactLayout();
    const bool scenePaused = compactScenePaused();
    const bool keepFrozen = compact && canReuseFrozenScene();
    const bool mustRefreshLayer = sceneLayer() != SceneLayer::Live && !scenePaused;
    QElapsedTimer applicationTimer;
    if (frameTimer.isValid()) {
        applicationTimer.start();
    }
    syncArchiveScene();
    if (applicationTimer.isValid()) {
        scene.timings.archiveSyncMs = applicationTimer.nsecsElapsed() / 1e6;
    }
    const bool archiveChanged = m_archiveScene && scene.changed();
    const bool reuse =
        scenePaused || (!mustRefreshLayer && m_sceneSleeping && !scene.changed() && !hudTransition);
    if (!reuse) {
        m_sceneViewportDirty = false;
        m_sceneDark = app->hud.dark;
    }
    updateArchiveGestureHint(clock.elapsed());
    auto glassBackend = NativeHud::GlassBackend::None;
    if (m_width > m_height && scene.glassCase() && m_renderWindow) {
        const auto api = m_renderWindow->rendererInterface()->graphicsApi();
        if (api != QSGRendererInterface::Metal && api != QSGRendererInterface::Unknown &&
            api != QSGRendererInterface::Null) {
            glassBackend = NativeHud::GlassBackend::Frosted;
        }
#ifdef Q_OS_DARWIN
        if (api == QSGRendererInterface::Metal && m_appleHudGlass && m_renderWindow.data() == m_window.data() &&
            m_appleHudGlass->prepare(m_window)) {
            glassBackend = NativeHud::GlassBackend::Apple;
        }
#endif
    }
#ifdef Q_OS_DARWIN
    if (app->hud.glassBackend == NativeHud::GlassBackend::Apple &&
        glassBackend != NativeHud::GlassBackend::Apple && m_appleHudGlass) {
        m_appleHudGlass->clear();
    }
#endif
    app->hud.glassBackend = glassBackend;
    if (applicationTimer.isValid()) {
        applicationTimer.restart();
    }
    const auto object = app->step(time, m_width / (m_height / 1080), reuse && !archiveChanged, m_width);
    if (applicationTimer.isValid()) {
        scene.timings.applicationMs = applicationTimer.nsecsElapsed() / 1e6;
    }
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
    const double stepAppMs = stepProbe ? double(stepAppTimer.nsecsElapsed()) / 1e6 : 0.0;
#endif
    if (object.isEmpty()) {
        return;
    }
#ifdef Q_OS_DARWIN
    if (app->hud.glassBackend == NativeHud::GlassBackend::Apple) {
        m_appleHudGlass->update(app->hud.glassPageSurface, app->hud.glassPlayerSurface,
                                app->hud.glassQueueFeedbackSurface, object["state"].toObject(), m_glyphs,
                                host);
    }
#endif
    const auto previousDiscAngle = m_frame.value("discAngle").toDouble();
#ifdef Q_OS_DARWIN
    const auto previousOrigin = m_frame.value("stats").toObject().value("coordinateOrigin");
#endif
    const auto previousPanelTop = m_frame.value("songPanelTop");
    const auto previousPanelTransition = m_frame.value("songPanelTransition");
#ifdef Q_OS_WIN
    const bool bootGeometryChanged = waitingForBootGeometry(m_frame) != waitingForBootGeometry(scene.frame);
#endif
    m_frame = scene.frame;
    const auto current = object["current"].toObject();
    const int focusedSpine = m_frame.value("archiveSpineFocus").toInt(-1);
    if (focusedSpine >= 0 && (current["kind"] == "song" || m_frame.value("viewer").toBool())) {
        auto spines = m_frame.value("archiveSpines").toArray();
        const auto title = scene.showsArchiveSpineTitles() ? current["title"].toString() : QString();
        const auto slot = spines.at(focusedSpine).toObject();
        auto cover = current["cover"];
        if (!m_archiveScene && !scene.showsArchiveSpineTitles() && slot["key"] == current["key"] &&
            !slot["cover"].toString().isEmpty()) {
            cover = slot["cover"];
        }
        spines.replace(focusedSpine, QJsonObject{{"key", current["key"]},
                                                {"title", title},
                                                {"cover", cover},
                                                {"priority", true},
                                                {"focused", true}});
        m_frame["archiveSpines"] = spines;
    }
    const auto hudState = object["state"].toObject();
    if (hudState["compactLayout"].toBool()) {
        m_frame["mobileHud"] = true;
        const bool retainPanelMask = keepFrozen && !hudState.value("songPanelTop").isDouble();
        m_frame["songPanelTop"] = retainPanelMask ? previousPanelTop : hudState.value("songPanelTop");
        m_frame["songPanelTransition"] = retainPanelMask ? previousPanelTransition
                                                        : hudState.value("songPanelTransition");
    }
    // 本帧刚切进 detail 时，tick() 开头看到的还是上一帧的 archive；不在这里重算，
    // 帧末的休眠判定就会用 false 把 timer 停掉，再也没有下一帧。
    updateDetailGrace(clock.elapsed());
    // HUD 换页 / 详情过渡的判据：mode、viewer 或 detail 过渡值任一变化，就把接下来
    // 一段窗口标成「HUD 连续刷新期」。detail 是 SceneMotion::smooth 的输出，逐帧在变；
    // 少了这段标记，pacing Skip、引擎休眠和上面的 reuse 会把整段动画吃掉。
    const auto pageMode = m_frame.value("mode").toString();
    const bool pageViewer = m_frame.value("viewer").toBool();
    const double pageDetail = m_frame.value("detail").toDouble();
    const bool pageSwitch = pageMode != m_hudPageMode || pageViewer != m_hudPageViewer;
    const bool detailMoving = std::abs(pageDetail - m_hudPageDetail) > 1e-4;
    // 只看「值有没有变」是不够的：引擎休眠时 detail 会冻结在 0，永远不产生变化，
    // 过渡窗口 600 ms 一过就又睡回去。改成「没收敛就一直续期」——
    // frame["detail"] 是详情 HUD 的 alpha，<0.99 时整页还是透明的，必须继续出帧。
    const bool detailPending = pageMode == "detail" && pageDetail < 0.99;
    if (pageSwitch || detailMoving || detailPending) {
        m_hudPageMode = pageMode;
        m_hudPageViewer = pageViewer;
        m_hudPageDetail = pageDetail;
        // 动画本身约半秒；留一点余量让最后一帧稳定值也能被整窗画出来。
        m_hudTransitionUntilMs = clock.elapsed() + 600;
    }
    auto signature = m_frame;
    for (const auto &key : {"time", "stats", "labels", "boot", "pointerCursor", "jitter", "temporalReset"}) {
        signature.remove(key);
    }
    // FSR3 亚像素抖动：默认关闭；关闭时 frame 里没有 jitter 键，渲染路径与之前完全一致。
    // 相位只在真正产生帧的 step 里推进，按 8 帧循环。
    // 但时间性抗锯齿（FSR3/TAA）本身就是靠相位差累积历史，没有抖动它们只会反复混合
    // 同一张图、等于白做，所以这两者开启时无条件打开。AA 模式每帧读环境变量，切换免重启。
#ifdef Q_OS_DARWIN
    const auto renderSettings = renderConfiguration.snapshot();
    const bool metalFxTemporal = m_frame.value("mode") != "boot" && renderSettings.temporal();
    if (!metalFxTemporal) {
        m_temporalFramesRemaining = 0;
    }
    const bool temporal = metalFxTemporal && !scenePaused;
    // 仅开 FG 插值时渲染器同样消费实例运动历史，原点变化必须一并重置。
    const bool usesMotionHistory = temporal || renderSettings.frameGeneration();
    if (usesMotionHistory && previousOrigin != m_frame.value("stats").toObject().value("coordinateOrigin")) {
        // 原点平移会重新编码实例 ID；历史不能跨坐标系继续配对，MetalFX 也须一起重置。
        m_jitterPhase = 0;
        m_temporalResetPending = true;
    }
#else
    const auto aaMode = RhineRender::currentRenderMode(qEnvironmentVariable("RHINE_AA_MODE"), false).aaMode;
    // 空间 FSR 回退不累积历史，不能继续投影抖动，否则静止画面会逐帧闪动。
    const bool computeFsr =
        (aaMode == "fsr" || aaMode == "fsr3") && qEnvironmentVariable("RHINE_FSR_ENGINE") == "fsr3";
    const bool temporal = !scenePaused && (aaMode == "taa" || computeFsr);
#endif
    if (m_jitterEnabled || temporal) {
        m_jitterOffset = haltonJitter(m_jitterPhase);
        m_jitterPhase = (m_jitterPhase + 1) % 8;
        m_frame["jitter"] = QJsonArray{m_jitterOffset.x(), m_jitterOffset.y()};
    } else {
        m_jitterOffset = {};
    }
    if (m_temporalResetPending) {
        m_frame["temporalReset"] = true;
        m_temporalResetPending = false;
    }
    bool stable =
        equivalent(signature, m_sceneSignature) && m_previousBuffers.size() == scene.drawBuffers.size();
    for (auto it = scene.drawBuffers.begin(); stable && it != scene.drawBuffers.end(); ++it) {
        const auto old = m_previousBuffers.value(it.key());
        stable = equivalent(it->matrices, old.matrices) && equivalent(it->themes, old.themes);
    }
    m_stableFrames = stable ? m_stableFrames + 1 : 0;
    if (!stable) {
        ++m_geometryRevision;
    }
    if (!stable || scene.changed()) {
        m_sceneSleeping = false;
    }
    m_sceneSignature = signature;
    m_previousBuffers = scene.drawBuffers;
    if (m_stableFrames >= 4 && !scene.changed() && m_frame.value("mode") != "boot" &&
        !m_frame.value("pendingAnimations").toBool()) {
        m_sceneSleeping = true;
    }
    const bool compactSong = compact && hudState.value("songPanelTop").isDouble();
    const bool dedicatedScene = m_frame.value("viewer").toBool() || m_frame.value("mode") == "boot";
    const bool compactHome = compact && m_frame.value("mode") == "archive" && !compactSceneObscured();
    const auto cover = object["cover"].toString();
    const auto coverRevision = host.image(cover).cacheKey();
    const auto &player = app->music.player;
    const auto identity = PlaybackQueue::identity(player.current);
    if (identity != m_discIdentity) {
        m_discIdentity = identity;
        m_discAngle = 0;
    }
    const bool wasRotating = m_discRotating;
    const bool playing = !player.loading && !player.failed && player.state["playing"].toBool();
    m_discRotating = m_visible && app->hud.discRotation && PlatformFeatures::discRotationAvailable() &&
                     !app->hud.reduced && app->hud.modal.isEmpty() &&
                     (!compact || (compactSong && !app->hud.lyricsMode)) &&
                     m_frame.value("mode") == "detail" && !m_frame.value("viewer").toBool() &&
                     current["kind"] == "song" && PlaybackQueue::identity(current) == identity && playing;
    SceneLayer layer = SceneLayer::Live;
    if (compact && !dedicatedScene) {
        if (compactSong) {
            // 等原有镜头、唱片解密与归位收束，停稳后把最后一张场景纹理留在详情顶部。
            const bool settled = (keepFrozen && scene.themeSettled()) || scene.detailSettled();
            if (settled && !m_discRotating) {
                layer = SceneLayer::Frozen;
            } else if (!settled) {
                m_sceneSleeping = false;
            }
        } else if (!compactHome) {
            layer = SceneLayer::Hidden;
        }
    }
    const bool layerNeedsDraw = m_hiddenSceneDirty ||
                                (sceneLayer() != layer && !(layer == SceneLayer::Frozen && keepFrozen));
    setSceneLayer(layer);
    updateArchiveSpineCovers(sceneLayerVisible() ? m_frame.value("archiveSpines").toArray() : QJsonArray());
    m_hasFrozenScene = layer == SceneLayer::Frozen || (layer == SceneLayer::Hidden && keepFrozen);
    if (sceneLayerVisible()) {
        m_hiddenSceneDirty = false;
    }
    if (wasRotating && m_discRotating) {
        // 20 秒一圈；接续可见视觉时钟，暂停或隐藏期间不补转。
        m_discAngle = std::fmod(m_discAngle + std::clamp(time - m_discTime, 0., .05) *
                                                  (2 * 3.14159265358979323846 / 20),
                                2 * 3.14159265358979323846);
    }
    m_discTime = time;
    const bool showDiscAngle = current["kind"] == "song" && PlaybackQueue::identity(current) == identity;
    m_frame["discAngle"] = showDiscAngle ? m_discAngle : 0;
    const bool discChanged = m_discRotating || previousDiscAngle != m_frame.value("discAngle").toDouble();
    // 封面解码完成时命令流是逐字相同的（image 命令只带 key），单靠命令流比对
    // 会以为"什么都没变"，HUD 上那张图就永远不刷新。这里单独记一笔。
    [[maybe_unused]] const bool coverArrived = coverRevision != m_coverRevision;
    bool visualChanged = discChanged || !stable || current != m_current || cover != m_cover ||
                         coverRevision != m_coverRevision;
#ifdef Q_OS_WIN
    visualChanged |= bootGeometryChanged;
#endif
    if (!temporal) {
        m_temporalFramesRemaining = 0;
    }
    if (temporal && (visualChanged || m_frame["temporalReset"].toBool())) {
        m_temporalFramesRemaining = 8;
    }
    if (temporal && m_temporalFramesRemaining > 0) {
        --m_temporalFramesRemaining;
        visualChanged = true;
    }
    m_coverRevision = coverRevision;
    m_current = current;
    m_cover = object["cover"].toString();
    // 图片缓存只在 GUI 线程读取，渲染线程通过 cover() 拿这份副本。
    m_coverImage = host.image(m_cover);
    // 图形设备在后台可销毁；仅保存当前与可见归位卡片的图片，供恢复时重建纹理。
    const auto musicKey = current["key"].toString("empty");
    submitTextureAdmission(musicKey);
    m_musicTextures[musicKey] = {current, m_coverImage};
    QSet<QString> retainedKeys{musicKey};
    for (const auto &key : m_frame.value("returningMusicKeys").toArray()) {
        retainedKeys.insert(key.toString());
    }
    for (const auto &value : m_frame.value("draws").toArray()) {
        const auto key = value.toObject()["musicKey"].toString();
        if (!key.isEmpty()) {
            retainedKeys.insert(key);
        }
    }
    for (auto it = m_musicTextures.begin(); it != m_musicTextures.end();) {
        if (!retainedKeys.contains(it.key())) {
            it = m_musicTextures.erase(it);
        } else {
            ++it;
        }
    }
    // 诊断：把「按曲目保留的 MusicTexture 数与其封面字节」交给渲染线程的内存探针打印。
    {
        auto &counters = RhineRender::engineMemoryCounters();
        qint64 coverBytes = 0;
        for (const auto &entry : m_musicTextures) {
            coverBytes += entry.cover.sizeInBytes();
        }
        counters.musicTextures.store(int(m_musicTextures.size()), std::memory_order_relaxed);
        counters.coverBytes.store(coverBytes, std::memory_order_relaxed);
    }
    // C03：每次 step 更新准入快照，静止时由准入计时器更新。synchronize() 拿到的就是这份快照，不再对每个条目
    // 重新赋值 admitted——那会让整块 QHash 每帧 detach 一遍。
    m_musicTextureSnapshot.clear();
    for (auto it = m_musicTextures.cbegin(); it != m_musicTextures.cend(); ++it) {
        auto entry = it.value();
        entry.admitted = m_admission.isAdmitted(it.key());
        m_musicTextureSnapshot.insert(it.key(), entry);
    }
    auto commands = object["commands"].toArray();
    bool hudChanged = true;
#if defined(Q_OS_IOS) || defined(Q_OS_MACOS) || defined(Q_OS_WIN)
    // 只比对一次：hudDirtyRect 内部的「公共前缀 + 公共后缀」顺带就能判出「逐条相同」，
    // 不必再跑一遍 `commands != m_commands` 的深比较——那是同一条命令流的第二遍遍历。
    const double stageWidth = m_height > 0 ? m_width / (m_height / 1080) : 1920;
    const QSizeF stageSize(stageWidth, 1080);
#ifdef Q_OS_IOS
    const bool forceFullDuringTransition = clock.elapsed() < m_hudTransitionUntilMs || m_detailGrace;
#else
    // 桌面按命令的作用域计算淡入的脏区。
    constexpr bool forceFullDuringTransition = false;
#endif
    // 分层（见 render/HudLayers.h）：静态前缀（遮罩 / 品牌 / 导航 / footer）一条都没变时，
    // 两张纹理只有动态层要重画。滑列表时静态遮罩是一条覆盖整个播放列表条带的渐变，
    // 它和滚动内容相交，于是单层的脏区每次都退化成整屏——分层就是为这条遮罩做的。
    // RHINE_HUD_LAYERED=0 退回单层，方便 A/B（默认开）。
    static const bool layeredEnabled = [] {
        const auto value = qEnvironmentVariable("RHINE_HUD_LAYERED");
        return value.isEmpty() || value != QLatin1String("0");
    }();
    const auto layers = layeredEnabled
                            ? RhineRender::hudSplitLayers(commands, app->hud.staticCommandCount())
                            : RhineRender::HudLayerSplit();
    if (layers.layered) {
        const auto staticDirty =
            RhineRender::hudDirtyRect(m_hudStaticCommands, layers.staticCommands, stageSize);
        const auto dirty =
            RhineRender::hudDirtyRect(m_hudDynamicCommands, layers.dynamicCommands, stageSize);
        m_hudStaticChanged = !staticDirty.equal;
        m_hudDynamicChanged = !dirty.equal;
        hudChanged = m_hudStaticChanged || m_hudDynamicChanged;
        if (m_hudStaticChanged) {
            m_hudStaticDirtyStage = staticDirty.rect;
            m_hudStaticDirtyFull = staticDirty.full || forceFullDuringTransition;
            m_hudStaticCommands = layers.staticCommands;
        }
        if (m_hudDynamicChanged) {
            m_hudDirtyStage = dirty.rect;
            m_hudDirtyFull = dirty.full || forceFullDuringTransition;
            m_hudDynamicCommands = layers.dynamicCommands;
        }
        if (!m_hudLayered) {
            // 单层 → 分层：两张纹理都是新建的，各自整块画一次。
            m_hudLayered = true;
            m_hudStaticDirtyFull = true;
            m_hudDirtyFull = true;
            m_hudStaticChanged = true;
            m_hudDynamicChanged = true;
            hudChanged = true;
        }
    } else {
        const auto dirty = RhineRender::hudDirtyRect(m_commands, commands, stageSize);
        hudChanged = !dirty.equal;
        m_hudStaticChanged = false;
        m_hudDynamicChanged = hudChanged;
        if (hudChanged) {
            m_hudDirtyStage = dirty.rect;
            m_hudDirtyFull = dirty.full || forceFullDuringTransition;
        }
        if (m_hudLayered) {
            // 分层 → 单层（启动动画 / 全屏播放页 / 前缀不自成作用域）：节点形态变了，
            // 必须整块重建，两张纹理都作废。
            m_hudLayered = false;
            m_hudStaticCommands = {};
            m_hudDynamicCommands = {};
            m_hudStaticDirtyFull = true;
            m_hudDirtyFull = true;
            m_hudStaticChanged = false;
            m_hudDynamicChanged = true;
            hudChanged = true;
        }
    }
#else
    hudChanged = commands != m_commands;
    if (hudChanged) {
        m_hudDirtyFull = true;
    }
#endif
    if (pageSwitch) {
        // 整页换内容：局部重绘会留下上一页的残影，强制整窗且必须发一次更新。
        hudChanged = true;
        m_hudDirtyFull = true;
#if defined(Q_OS_IOS) || defined(Q_OS_MACOS) || defined(Q_OS_WIN)
        // 换页时静态前缀也变了（主题色、导航选中态、footer 文案），两层都整块重画。
        m_hudStaticChanged = true;
        m_hudDynamicChanged = true;
        m_hudStaticDirtyFull = true;
#endif
    }
    if (hudChanged) {
        m_commands = commands;
        ++m_hudUpdates;
        m_hudRevision.fetch_add(1, std::memory_order_relaxed);
    }
#if defined(Q_OS_WIN) || defined(Q_OS_DARWIN)
    const bool hudArtworkChanged = coverArrived;
#else
    const bool hudArtworkChanged = compact && coverArrived;
#endif
    if (hudArtworkChanged) {
        m_hudDirtyFull = true;
#if defined(Q_OS_IOS) || defined(Q_OS_MACOS) || defined(Q_OS_WIN)
        // 封面像素可以在命令不变时到达。封面只出现在动态层。
        m_hudDynamicChanged = true;
#endif
    }
    // 自管呈现的横屏过渡仍沿用连续提交；竖屏 HUD 只提交命令或图片发生变化的帧。
    if (hudChanged || hudArtworkChanged || (!compact && (clock.elapsed() < m_hudTransitionUntilMs || m_detailGrace))) {
        publishHudFrame();
    }
    if (visualChanged && sceneLayerVisible()) {
        ++m_sceneUpdates;
    }
#ifdef Q_OS_WIN
    // Both presentation paths receive HUD changes independently via hudUpdated.
    const bool refreshScene = visualChanged || layerNeedsDraw;
#else
    const bool refreshScene = visualChanged || layerNeedsDraw || (!compact && (hudChanged || m_detailGrace));
#endif
    notifySceneRenderers(sceneLayerVisible() && refreshScene);
    if constexpr (PlatformFeatures::InterfaceSounds) {
        // 自然结束、跳过和关闭动画均从第一个已提交的内容帧触发。
        if (m_startupSoundPending && m_started && m_visible && (pageMode == "archive" || pageMode == "detail")) {
            m_startupSoundPending = false;
            app->hud.playStartupSound();
        }
    }
    auto state = object["state"].toObject().toVariantMap();
    if (state != m_state) {
        m_state = state;
        const auto loginMethod = m_state.value("loginMethod").toString();
        if (loginMethod != m_loginMethod) {
            m_loginMethod = loginMethod;
            emit clearCredentials();
        }
        emit stateChanged();
    }
    auto hits = object["hits"].toArray().toVariantList();
    if (hits != m_hits) {
        m_hits = hits;
        emit hitsChanged();
    }
    if (scene.isProfiling()) {
        scene.timings.engineMs = frameTimer.nsecsElapsed() / 1000000.;
    }
    emit updated();
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
    if (stepProbe) {
        const double wall = double(clock.nsecsElapsed() - stepWall0) / 1e6;
        const double cpu = threadCpuMs() - stepT0;
        stepWallSum += wall;
        stepCpuSum += cpu;
        stepAppSum += stepAppMs;
        stepRestSum += wall - stepAppMs;
        if (++stepProbeFrames >= 60) {
            const double n = stepProbeFrames;
            qInfo().noquote()
                << QStringLiteral("拍成本: 合计 %1 ms = app->step %2 + 其余 %3 | 线程CPU %4 ms | 等待 %5 ms")
                       .arg(stepWallSum / n, 0, 'f', 2)
                       .arg(stepAppSum / n, 0, 'f', 2)
                       .arg(stepRestSum / n, 0, 'f', 2)
                       .arg(stepCpuSum / n, 0, 'f', 2)
                       .arg((stepWallSum - stepCpuSum) / n, 0, 'f', 2);
            stepWallSum = stepCpuSum = stepAppSum = stepRestSum = 0;
            stepProbeFrames = 0;
        }
    }
#endif
}
void Engine::snapshot(QString path) {
    if (m_frame.isEmpty()) {
        return;
    }
    QDir().mkpath(path);
    const QSize size(1920, 1080);
#ifdef Q_OS_DARWIN
    const auto settings = renderConfiguration.snapshot();
    auto metal = renderReference(root(), m_frame, m_current, cover(), size, scene.drawBuffers, nullptr,
                                 &settings, m_archiveSpineColors);
#else
    auto metal = renderReference(root(), m_frame, m_current, cover(), size, scene.drawBuffers, nullptr,
                                 nullptr, m_archiveSpineColors);
#endif
    saveImageNative(metal, path + "/qt-metal.png");
    QImage hud(size, QImage::Format_RGBA8888_Premultiplied);
    hud.fill(Qt::transparent);
    QPainter hudPainter(&hud);
    m_glyphs.commands(hudPainter, m_commands, [this](QString key) { return host.image(key); });
    hudPainter.end();
    saveImageNative(hud, path + "/qt-panel.png");
    QPainter painter(&metal);
    painter.drawImage(0, 0, hud);
    painter.end();
    metal.save(path + "/qt-composite.png");
    QFile file(path + "/qt-state.json");
    if (file.open(QIODevice::WriteOnly)) {
        file.write(QJsonDocument(m_frame).toJson());
    }
}
/** 独立包离线验收直接检查原生状态、原始模型与实际 QRhi 输出，不创建脚本引擎。 */
int Engine::selfTest() {
#if !RHINE_MOBILE
    // 其他离线回归会替换 TMPDIR，先为封条缓存回归保留独立目录。
    QTemporaryDir spineCacheStorage;
#endif
    const auto waitForSpineColor = [](const auto &ready) {
        QElapsedTimer elapsed;
        elapsed.start();
        while (!ready() && elapsed.elapsed() < 2000) {
            QCoreApplication::processEvents();
            QThread::msleep(1);
        }
        return ready();
    };
    const auto portraitSpineThemes = [&] {
        QTemporaryDir covers;
        Engine probe(root(), true);
        probe.resize(393, 852);
        probe.scene.setMode("archive");
        probe.scene.theme(true);
        probe.scene.setGlassCase(true);
        auto &music = probe.app->music;
        music.setDesktopArchiveEnabled(false);
        const auto makeTrack = [&](const QString &id, QColor color) {
            const auto path = covers.filePath(id + ".png");
            QImage image(16, 16, QImage::Format_RGBA8888);
            image.fill(color);
            if (!covers.isValid() || !image.save(path)) {
                return QJsonObject{};
            }
            auto track = MusicData::item("song", id, id, {}, music.provider);
            track["cover"] = QUrl::fromLocalFile(path).toString();
            return track;
        };
        const auto first = makeTrack("portrait-spine-first", Qt::red);
        const auto second = makeTrack("portrait-spine-second", Qt::blue);
        music.discover->items = {first, second};
        if (first.isEmpty() || second.isEmpty() || !music.openDaily()) {
            qCritical() << "Cannot prepare the portrait spine cover fixtures";
            return false;
        }
        int tick = 0;
        const auto advance = [&](int end) {
            while (tick < end) {
                ++tick;
                probe.step(2.0 + tick / 60.0);
            }
        };
        const auto hasSpine = [&](const QJsonObject &track, bool focused) {
            const auto spines = probe.m_frame.value("archiveSpines").toArray();
            return std::any_of(spines.begin(), spines.end(), [&](const auto &entry) {
                const auto spine = entry.toObject();
                return spine["key"] == track["key"] && spine["cover"] == track["cover"] &&
                       spine["title"].toString().isEmpty() && spine["focused"].toBool() == focused;
            });
        };
        bool sawRhineFade = false;
        const auto hidesRhineSpines = [&](int end) {
            while (tick < end) {
                advance(tick + 1);
                if (probe.scene.drawBuffers.contains(ArchiveSpineDrawId) ||
                    probe.m_frame.contains("archiveSpineFocus") ||
                    !probe.m_frame.value("archiveSpines").toArray().isEmpty()) {
                    qCritical() << "Portrait Rhine drew a spine in" << probe.scene.mode() << "at tick" << tick;
                    return false;
                }
                for (const auto &entry : probe.m_frame.value("draws").toArray()) {
                    const auto draw = entry.toObject();
                    if (draw["name"] == "Frosted_Polymer" && draw["musicKey"] == first["key"]) {
                        const auto fade = draw.value("rhineDetailFade").toDouble();
                        sawRhineFade |= fade > .05 && fade < .95;
                    }
                }
            }
            return true;
        };
        const auto firstCover = first["cover"].toString();
        const auto secondCover = second["cover"].toString();
        const auto captureRoot = qEnvironmentVariable("RHINE_HUD_CAPTURE_DIR");
        const auto capture = [&](const QString &phase) {
            if (captureRoot.isEmpty()) {
                return true;
            }
            QDir().mkpath(captureRoot);
            const auto image = renderReference(root(), probe.frame(), probe.current(), probe.cover(), {393, 852},
                                               probe.drawBuffers(), nullptr, nullptr, probe.archiveSpineColors());
            return image.save(captureRoot + "/portrait-spine-" + phase + ".png");
        };
        advance(100);
        if (!hasSpine(first, true) || !hasSpine(second, false) || !waitForSpineColor([&] {
                return probe.archiveSpineColors().value(firstCover).isValid() &&
                       probe.archiveSpineColors().value(secondCover).isValid();
            })) {
            qCritical() << "Portrait shelf: selected and neighbouring tracks must get colors before opening";
            return false;
        }
        if (!capture("archive")) {
            return false;
        }
        const auto color = probe.archiveSpineColors().value(firstCover);
        probe.action("open");
        advance(230);
        if (probe.scene.mode() != "detail" || !hasSpine(first, true) ||
            probe.archiveSpineColors().value(firstCover) != color) {
            qCritical() << "Portrait extraction: use the same artwork as the shelf";
            return false;
        }
        if (!capture("detail")) {
            return false;
        }
        emit probe.host.preferenceChanged("case-appearance", "classic");
        if (!hidesRhineSpines(231)) {
            return false;
        }
        emit probe.host.preferenceChanged("case-appearance", "glass");
        probe.action("back");
        advance(250);
        if (probe.scene.mode() != "archive" || !hasSpine(first, true)) {
            qCritical() << "Portrait return: keep artwork as the disc lowers";
            return false;
        }
        advance(430);
        if (!hasSpine(first, true) || !hasSpine(second, false) ||
            probe.archiveSpineColors().value(firstCover) != color) {
            qCritical() << "Portrait shelf: the disc lost its color after settling";
            return false;
        }
        if (!capture("returned")) {
            return false;
        }

        emit probe.host.preferenceChanged("case-appearance", "classic");
        music.setDesktopArchiveEnabled(true);
        if (!music.openArchiveSnapshot("Portrait Rhine", QJsonArray{first, second}, first, false)) {
            qCritical() << "Cannot open the portrait Rhine archive fixture";
            return false;
        }
        probe.scene.setMode("archive");
        if (!hidesRhineSpines(490)) {
            return false;
        }
        if (!music.selectArchiveTrack(0, MusicLibrary::TrackAction::Details, false)) {
            qCritical() << "Cannot select a song in the portrait Rhine archive fixture";
            return false;
        }
        sawRhineFade = false;
        if (!hidesRhineSpines(650)) {
            return false;
        }
        const auto draws = probe.m_frame.value("draws").toArray();
        const bool discVisible = std::any_of(draws.cbegin(), draws.cend(), [&](const auto &entry) {
            const auto draw = entry.toObject();
            return draw["musicSelected"].toBool() && draw["musicKey"] == first["key"];
        });
        const bool detailMaterialSettled = std::any_of(draws.cbegin(), draws.cend(), [&](const auto &entry) {
            const auto draw = entry.toObject();
            return draw["name"] == "Frosted_Polymer" && draw["musicKey"] == first["key"] &&
                   draw["rhineDetailFade"].toDouble() == 1. && draw["rhineShellOpacity"].toDouble() == .20;
        });
        if (!detailMaterialSettled) {
            qCritical() << "Portrait Rhine did not settle at the original detail material";
            return false;
        }
        if (probe.scene.mode() != "detail" || !discVisible || !sawRhineFade) {
            qCritical() << "Portrait Rhine did not fade into the open disc appearance";
            return false;
        }
        probe.action("back");
        if (probe.scene.mode() != "archive") {
            qCritical() << "Portrait Rhine did not return to the archive";
            return false;
        }
        sawRhineFade = false;
        const bool returned = hidesRhineSpines(810) && sawRhineFade;
        if (!returned) {
            qCritical() << "Portrait Rhine did not fade back into the rack appearance";
        }
        return returned;
    };
    const bool portraitSpines = portraitSpineThemes();
    qInfo() << "Portrait glass spine artwork and hidden Rhine spines during extraction:"
            << (portraitSpines ? "passed" : "FAILED");

    bool ok =
        ready() && DiscGeometry::validate() && runNativeHostChecks(root()) && runNativeMusicChecks(root());
    ok &= portraitSpines;
    // 首帧尚未生成时，渲染通知不能通过非 const JSON 读取插入空字段。
    const auto savedFrame = m_frame;
    m_frame = {};
    notifySceneRenderers(true);
    ok &= m_frame.isEmpty();
    m_frame = savedFrame;
    notifySceneRenderers(true);
    // 旧场景基准继续验证非桌面导航的镜头和拾取坐标。
    app->music.setDesktopArchiveEnabled(false);
    scene.review("archive");
    step(2.101);
    ok &= !m_frame.value("draws").toArray().isEmpty() &&
          m_frame.value("stats").toObject()["archiveCount"].toInt() > 0;
    QFile fixture(root() + "/scene-fixture.json");
    if (!fixture.open(QIODevice::ReadOnly)) {
        qCritical() << "Missing offline scene fixture";
        return 1;
    }
    const auto expected = QJsonDocument::fromJson(fixture.readAll()).object();
    const auto legacy = expected["frame"].toObject();
    ok &= equivalent(m_frame.value("view"), legacy["view"]) &&
          equivalent(m_frame.value("projection"), legacy["projection"]);
    for (const auto &entry : expected["rays"].toArray()) {
        const auto ray = entry.toObject();
        const auto hit = scene.pick(ray["x"].toDouble(), ray["y"].toDouble());
        const auto cell = ray["hit"].toObject();
        if (cell.isEmpty()) {
            ok &= !hit;
        } else {
            ok &= hit && hit->lane == cell["lane"].toInt() && hit->row == cell["row"].toInt();
        }
    }
#if !RHINE_MOBILE
    app->music.setDesktopArchiveEnabled(true);
    const QJsonObject song{{"kind", "song"}, {"id", "archive-hold"}, {"title", "Archive hold"},
                           {"key", "archive-hold"}, {"provider", app->music.provider}};
    auto nextSong = song;
    nextSong["id"] = QStringLiteral("archive-drag");
    nextSong["key"] = QStringLiteral("archive-drag");
    bool held = app->music.openArchiveSnapshot("Archive hold", QJsonArray{song, nextSong}, song, false) &&
                app->music.openArchiveSnapshot("Keyboard overview", QJsonArray{song, nextSong}, song, false, true);
    if (held) {
        scene.review("archive");
        scene.setMode("archive");
        app->hud.modal.clear();
        syncArchiveScene();
        scene.sample(2.2);
        const int position = app->music.archiveColumnPosition();
        const int track = app->music.archiveTrackIndex();
        const auto now = clock.elapsed();
        m_archivePress = ArchivePress{{}, now, position, track, track};
        advanceArchiveInput(now + 799);
        held = m_archivePress && !m_archiveOverview;
        advanceArchiveInput(now + 800);
        routeArchivePointer("pointerup", {});
        held = held && !m_archivePress && m_archiveOverview && m_archiveOverview->position() == position;

        key("ArrowDown", false);
        held = held && m_archiveOverview && m_archiveOverview->position() != position &&
               app->music.archiveColumnPosition() == position;
        const auto keySelection = m_archiveOverview ? m_archiveOverview->position() : position;
        // Playback notifications may arrive before the HUD has cleared its previous lyrics state.
        auto &music = app->music;
        const bool previousSkip = music.skipDetailOnSwitch;
        const bool previousLyrics = music.followPlaybackForLyrics;
        music.followPlaybackForLyrics = true;
        const auto previousQueue = music.player.queue.items();
        const int previousRow = music.player.queue.index();
        const auto previousTrack = music.player.current;
        music.player.queue.syncSnapshot({song, nextSong}, 1);
        for (bool skip : {false, true}) {
            music.skipDetailOnSwitch = skip;
            music.player.current = nextSong;
            music.player.changed();
            music.player.trackSelected(nextSong);
            held = held && scene.mode() == "archive" && m_archiveOverview &&
                   m_archiveOverview->position() == keySelection;
        }
        music.followPlaybackForLyrics = previousLyrics;
        music.skipDetailOnSwitch = previousSkip;
        music.player.current = previousTrack;
        music.player.queue.syncSnapshot(previousQueue, previousRow);
        key("ArrowLeft", false);
        const auto overviewLeft = m_archiveOverview ? m_archiveOverview->position() : keySelection;
        key("ArrowRight", false);
        held = held && m_archiveOverview && overviewLeft != keySelection &&
               m_archiveOverview->position() == overviewLeft;
        m_archiveColumnKeyAt = clock.elapsed() - ArchiveColumnKeyIntervalMs;
        key("ArrowRight", false);
        held = held && m_archiveOverview && m_archiveOverview->position() == keySelection;
        // Up and down remain available for stepping through the overview.
        key("ArrowDown", false);
        held = held && m_archiveOverview && m_archiveOverview->position() != keySelection;
        key("ArrowUp", false);
        const double targetOffset =
            m_archiveOverview ? double(m_archiveOverview->lane(m_archiveOverview->selected) +
                                       m_archiveOverview->basePosition)
                              : 0.;
        scene.sample(2.25);
        const double midOffset = scene.archiveLaneCameraOffset();
        held = held && midOffset * targetOffset > 0. && std::abs(midOffset) < std::abs(targetOffset);
        for (int i = 1; i <= 90; ++i) {
            scene.sample(2.25 + i / 30.);
        }
        held = held && std::abs(scene.archiveLaneCameraOffset() - targetOffset) < 0.01;
        routeArchivePointer("pointerdown", {});
        routeArchivePointer("pointermove", scene.archiveColumnAxis() * -scene.archiveColumnPitch());
        routeArchivePointer("pointerup", scene.archiveColumnAxis() * -scene.archiveColumnPitch());
        held = held && !m_archivePress && m_archiveOverview && m_archiveOverview->position() != keySelection &&
               app->music.archiveColumnPosition() == position;

        action("archive:overview:playlists");
        held = held && m_archiveOverview && !m_archiveOverview->playlists && m_archiveOverview->albums;
        action("archive:overview:albums");
        held = held && m_archiveOverview && !m_archiveOverview->playlists && m_archiveOverview->albums;
        action("archive:overview:playlists");
        action(QStringLiteral("archive:overview:select:%1").arg(keySelection));
        held = held && m_archiveOverview && m_archiveOverview->position() == keySelection;
        action("archive:overview:confirm");
        held = held && !m_archiveOverview && app->music.archiveColumnPosition() == keySelection &&
               app->music.archiveTrackIndex() == track;
        syncArchiveScene();
        key("ArrowLeft", false);
        const int archiveLeft = music.archiveColumnPosition();
        key("ArrowRight", false);
        held = held && archiveLeft != keySelection && music.archiveColumnPosition() == archiveLeft;
        m_archiveColumnKeyAt = clock.elapsed() - ArchiveColumnKeyIntervalMs;
        key("ArrowRight", false);
        held = held && music.archiveColumnPosition() == keySelection;
        syncArchiveScene();
        m_archivePress = ArchivePress{{}, clock.elapsed() - ArchiveHoldMs, keySelection, track, track};
        advanceArchiveInput(clock.elapsed());
        key("ArrowUp", false);
        action("archive:overview:cancel");
        held = held && !m_archiveOverview && app->music.archiveColumnPosition() == keySelection;

        m_archivePress = ArchivePress{{}, clock.elapsed(), keySelection, track, track};
        pointer("pointermove", -ArchiveTrackDragPitch, 0);
        held = held && m_archivePress && m_archivePress->horizontal && !m_archiveOverview &&
               m_archivePress->target == track + 1;
#ifdef Q_OS_WIN
        m_inputPending = false;
        pointer("pointermove", -ArchiveTrackDragPitch * 2, 0);
        pointer("pointermove", -ArchiveTrackDragPitch * 3, 0);
        held = held && m_archivePress && m_archivePress->target == track + 1 &&
               m_pointerPending && !m_inputPending;
        flushPointer();
        held = held && m_archivePress && m_archivePress->target == track + 3 && !m_pointerPending;
        pointer("pointermove", -ArchiveTrackDragPitch * 2, 0);
#endif
        const auto playing = PlaybackQueue::identity(app->music.player.current);
        pointer("pointerup", -ArchiveTrackDragPitch, 0);
        held = held && !m_pointerPending && !m_archivePress &&
               m_archiveSwipePlayback && m_archiveSwipeTimer.isActive() &&
               app->music.archiveTrackIndex() == track + 1 &&
               PlaybackQueue::identity(app->music.player.current) == playing;
        queueArchiveSwipePlayback(track + 1, track);
        held = held && !m_archiveSwipePlayback && !m_archiveSwipeTimer.isActive() &&
               app->music.archiveTrackIndex() == track &&
               PlaybackQueue::identity(app->music.player.current) == playing;
        queueArchiveSwipePlayback(track, track + 1);
        submitArchiveSwipePlayback();
        held = held && !m_archiveSwipePlayback && app->music.player.current["id"] == nextSong["id"];

        const auto drag = [&](int from, int step) {
            m_archivePress = ArchivePress{{}, clock.elapsed(), keySelection, from, from};
            routeArchivePointer("pointerup", {-ArchiveTrackDragPitch * step, 0});
        };
        host.preferenceChanged("archive-drag-action", "preview");
        drag(track + 1, -1);
        held = held && music.archiveTrackIndex() == track && music.current["id"] == song["id"] &&
               music.player.current["id"] == nextSong["id"] && !m_archiveSwipePlayback &&
               !m_archiveSwipeTimer.isActive() && scene.mode() == "archive";
#ifdef Q_OS_WIN
        host.preferenceChanged("archive-wheel-action", "preview");
        m_inputPending = false;
        held = routeArchiveWheel({}, {0, -26}, {}, Qt::ScrollBegin) && held;
        held = held && m_inputPending && music.archiveTrackIndex() == track;
        m_inputPending = false;
        held = routeArchiveWheel({}, {0, -26}, {}, Qt::ScrollUpdate) && held;
        held = held && !m_inputPending && music.archiveTrackIndex() == track;
        held = routeArchiveWheel({}, {}, {}, Qt::ScrollEnd) && held;
        held = held && m_inputPending && m_archiveWheelEnd < 0 && music.archiveTrackIndex() == track + 1;
        held = routeArchiveWheel({}, {}, {0, 120}, Qt::NoScrollPhase) && held;
        held = held && music.archiveTrackIndex() == track && music.player.current["id"] == nextSong["id"];
#endif
        host.preferenceChanged("archive-drag-action", "details");
        drag(track, 1);
        held = held && music.archiveTrackIndex() == track + 1 && music.frame["mode"] == "detail" &&
               !m_archiveSwipePlayback;
        host.preferenceChanged("archive-drag-action", "play");
        cancelArchiveInput();
    }
    if (!held) {
        qCritical() << "Desktop archive hold, overview navigation, or short drag failed";
    }
    ok &= held;

    const auto checkArchiveShortcuts = [&] {
        auto &music = app->music;
        auto &queue = music.player.queue;
        auto tail = nextSong;
        tail["id"] = QStringLiteral("archive-queue-tail");
        tail["key"] = tail["id"];
        if (!music.openArchiveSnapshot("Archive keyboard shortcuts", {song, nextSong}, nextSong, false)) {
            return false;
        }
        scene.setMode("archive");
        const auto queueId = [&queue](int index) { return queue.at(index).value("id"); };
        queue.syncSnapshot({song, tail}, 0);
        music.player.current = song;
        app->hud.modal = "settings";
        keyEventImpl(Qt::Key_Return, Qt::ShiftModifier, {});
        app->hud.modal.clear();
        if (queue.items().size() != 2 || music.player.current["id"] != song["id"] ||
            !keyEventImpl(Qt::Key_Return, Qt::ShiftModifier, {}) || queueId(2) != nextSong["id"] ||
            !keyEventImpl(Qt::Key_Enter, Qt::AltModifier | Qt::KeypadModifier, {}) ||
            queueId(1) != nextSong["id"] || queueId(2) != tail["id"] ||
            music.player.current["id"] != song["id"]) {
            return false;
        }
        host.preferenceChanged("archive-enter-action", "details");
        const bool opened = keyEventImpl(Qt::Key_Return, Qt::NoModifier, {}, true) &&
                            scene.mode() == "archive" &&
                            keyEventImpl(Qt::Key_Enter, Qt::KeypadModifier, {}) &&
                            scene.mode() == "detail" && music.current["id"] == nextSong["id"] &&
                            music.player.current["id"] == song["id"];
        scene.setMode("archive");
        if (!app->shortcuts.setBinding("archive-play", "P")) {
            host.preferenceChanged("archive-enter-action", "play");
            return false;
        }
        const bool played = keyEventImpl(Qt::Key_Return, Qt::NoModifier, {}) &&
                            music.player.current["id"] == song["id"] &&
                            keyEventImpl(Qt::Key_P, Qt::NoModifier, {}, true) &&
                            music.player.current["id"] == song["id"] &&
                            keyEventImpl(Qt::Key_P, Qt::NoModifier, {}) &&
                            music.player.current["id"] == nextSong["id"] && scene.mode() == "archive";
        app->shortcuts.restoreDefaults(true);
        host.preferenceChanged("archive-enter-action", "play");
        music.player.current = song;
        return opened && played && keyEventImpl(Qt::Key_Return, Qt::NoModifier, {}) &&
               music.player.current["id"] == nextSong["id"] && scene.mode() == "archive";
    };
    const bool archiveShortcuts = checkArchiveShortcuts();
    if (!archiveShortcuts) {
        qCritical() << "Desktop archive Enter shortcuts or custom binding failed";
    }
    ok &= archiveShortcuts;

    const auto hotSpineCache = [&] {
        if (!spineCacheStorage.isValid() || !AppStorage::initializePortable(spineCacheStorage.path()).isEmpty()) {
            return false;
        }
        Engine probe(root(), true);
        const auto path = spineCacheStorage.filePath("spine.png");
        QImage image(16, 16, QImage::Format_RGBA8888);
        image.fill(Qt::blue);
        if (!image.save(path)) {
            return false;
        }
        const auto url = QUrl::fromLocalFile(path).toString();
        auto stored = std::make_shared<QColor>();
        probe.host.loadArchiveSpineColor(url, [stored](QColor color) { *stored = color; });
        if (!waitForSpineColor([&] { return stored->isValid(); })) {
            return false;
        }
        probe.host.trimMemory({});
        probe.updateArchiveSpineCovers({});
        const QSet<QString> busy{"old1", "old2", "old3", "old4"};
        probe.m_archiveSpineLoads = busy;
        const QJsonArray tracks{QJsonObject{{"cover", url}}};
        probe.updateArchiveSpineCovers(tracks);
        if (!waitForSpineColor([&] { return probe.archiveSpineColors().value(url) == *stored; }) ||
            probe.m_archiveSpineLoads != busy) {
            return false;
        }
        probe.updateArchiveSpineCovers({});
        probe.updateArchiveSpineCovers(tracks);
        if (probe.archiveSpineColors().value(url) != *stored || probe.m_archiveSpineLoads != busy) {
            return false;
        }
        probe.m_frame["archiveSpines"] = tracks;
        probe.m_archiveSpineCacheLoads = busy;
        probe.host.reloadPlugins();
        return probe.m_archiveSpineLoads.isEmpty() && probe.m_archiveSpineCacheLoads.isEmpty() &&
               waitForSpineColor([&] { return probe.archiveSpineColors().value(url) == *stored; });
    };
    const bool cachedCoverBypassesDownloads = hotSpineCache();
    if (!cachedCoverBypassesDownloads) {
        qCritical() << "Archive spine cache must bypass busy downloads and recover after plugin reload";
    }
    ok &= cachedCoverBypassesDownloads;

    const auto detailSpinesFollowSelection = [&] {
        Engine probe(root(), true);
        auto &music = probe.app->music;
        music.setDesktopArchiveEnabled(true);
        probe.scene.setMode("archive");
        const auto audioPath = spineCacheStorage.filePath("spine-test.wav");
        if (!TransitionTestTrack::writePulseTrack(audioPath, 120, -1, false, 0., 0.)) {
            qCritical() << "Cannot write the spine playback fixture";
            return false;
        }
        const auto audioUrl = QUrl::fromLocalFile(audioPath).toString();
        const auto makeSong = [&](const QString &id, const QString &title, QColor color) {
            const auto path = spineCacheStorage.filePath(id + ".png");
            QImage image(16, 16, QImage::Format_RGBA8888);
            image.fill(color);
            if (!image.save(path)) {
                return QJsonObject{};
            }
            auto track = MusicData::item("song", id, title, {}, music.provider);
            track["cover"] = QUrl::fromLocalFile(path).toString();
            track["url"] = audioUrl;
            return track;
        };
        const auto searchSong = makeSong("spine-search", "Search title", Qt::blue);
        const auto playingSong = makeSong("spine-playing", "Playing title", Qt::red);
        const auto nextSong = makeSong("spine-next", "Next title", Qt::green);
        const auto discoveredSong = makeSong("spine-discovery", "Discovered title", Qt::yellow);
        if (searchSong.isEmpty() || playingSong.isEmpty() || nextSong.isEmpty() || discoveredSong.isEmpty()) {
            qCritical() << "Cannot write the spine cover fixtures";
            return false;
        }

        double time = 2.1;
        const auto checkSpine = [&](const QJsonObject &track, bool waitForColor = false) {
            time += .05;
            probe.step(time);
            const auto spines = probe.m_frame.value("archiveSpines").toArray();
            const int focus = probe.m_frame.value("archiveSpineFocus").toInt(-1);
            if (probe.m_frame.value("mode") != "detail" || focus < 0 || focus >= spines.size()) {
                qCritical() << "Missing focused spine for" << track["id"] << probe.m_frame.value("mode");
                return false;
            }
            const auto spine = spines.at(focus).toObject();
            const bool hideTitle = probe.m_frame["glassCase"].toBool() && probe.m_frame["mobileHud"].toBool();
            const auto expectedTitle = hideTitle ? QString() : track["title"].toString();
            if (!spine["focused"].toBool() || spine["key"] != track["key"] ||
                spine["title"].toString() != expectedTitle ||
                spine["cover"] != track["cover"] ||
                spines.size() != probe.scene.drawBuffers.value(ArchiveSpineDrawId).ids.size()) {
                qCritical() << "Incorrect focused spine for" << track["id"] << spine["key"] << spine["title"];
                return false;
            }
            const auto url = track["cover"].toString();
            if (probe.m_archiveSpineCovers.value(0) != url) {
                qCritical() << "Focused cover did not lead the color queue for" << track["id"];
                return false;
            }
            if (waitForColor && !waitForSpineColor([&] { return probe.archiveSpineColors().value(url).isValid(); })) {
                qCritical() << "Missing focused cover color for" << track["id"];
                return false;
            }
            return true;
        };

        music.lists[0] = {searchSong};
        probe.action("music:result:0:0");
        probe.step(time);
        if (!music.desktopArchiveViewing() || music.current["key"] != searchSong["key"]) {
            qCritical() << "Search result did not become the selected archive disc";
            return false;
        }
        music.player.mode = "all";
        music.player.queue.syncSnapshot({playingSong, nextSong}, 0);
        music.player.current = playingSong;
        probe.action("player:detail");
        if (!checkSpine(playingSong, true) || !music.directory || music.directory->item["key"] != "playback:queue") {
            return false;
        }
        const auto playingColor = probe.archiveSpineColors().value(playingSong["cover"].toString());
        const auto selectedCell = [&] {
            return probe.m_frame.value("stats").toObject().value("selectedCell").toObject();
        };
        const auto playingCell = selectedCell();
        const auto modelHeight = [&] {
            return probe.m_frame.value("stats").toObject().value("modelPosition").toArray().at(1).toDouble();
        };
        for (int i = 0; i < 150; ++i) {
            time += 1. / 30.;
            probe.step(time);
        }
        const double extractedHeight = modelHeight();

        probe.action("player:next");
        if (!checkSpine(nextSong, true) ||
            probe.archiveSpineColors().value(nextSong["cover"].toString()) == playingColor ||
            modelHeight() > extractedHeight - 2. || selectedCell() == playingCell ||
            !probe.m_frame.value("returningMusicKeys").toArray().contains(playingSong["key"])) {
            qCritical() << "Next track did not return the old disc and select a different slot";
            return false;
        }
        const double seatedHeight = modelHeight();
        for (int i = 0; i < 8; ++i) {
            time += 1. / 30.;
            probe.step(time);
        }
        if (modelHeight() > seatedHeight + .25) {
            qCritical() << "The new disc started extracting before the old disc returned";
            return false;
        }
        for (int i = 0; i < 150; ++i) {
            time += 1. / 30.;
            probe.step(time);
        }
        if (modelHeight() < seatedHeight + 3. ||
            probe.m_frame.value("returningMusicKeys").toArray().contains(playingSong["key"])) {
            qCritical() << "Return and extraction did not settle";
            return false;
        }
        const auto queueCell = selectedCell();
        music.discover->items = {discoveredSong};
        probe.action("discover:item:0");
        if (!checkSpine(discoveredSong) || selectedCell()["lane"] == queueCell["lane"] ||
            !probe.m_frame.value("returningMusicKeys").toArray().contains(nextSong["key"])) {
            qCritical() << "Discovery did not move to its own rack while returning the queued disc";
            return false;
        }
        const auto discoveryFolder = music.directory;
        const int discoveryLane = selectedCell().value("lane").toInt();
        probe.action("music:result:0:0");
        probe.step(time += .05);
        probe.action("player:detail");
        if (!checkSpine(discoveredSong) || music.directory != discoveryFolder ||
            selectedCell().value("lane").toInt() != discoveryLane) {
            qCritical() << "Opening the playing song did not locate its original source rack";
            return false;
        }
        music.player.current = searchSong;
        probe.action("player:detail");
        if (!checkSpine(searchSong)) {
            return false;
        }

        probe.scene.theme(true);
        probe.scene.setGlassCase(true);
        if (!probe.scene.glassCase() || !checkSpine(searchSong, true)) {
            qCritical() << "Transparent detail did not draw the focused spine";
            return false;
        }
        probe.scene.openViewer();
        if (!checkSpine(searchSong, true) || !probe.m_frame.value("viewer").toBool()) {
            qCritical() << "Transparent cover viewer did not draw the focused spine";
            return false;
        }
        probe.resize(393, 852);
        if (!checkSpine(searchSong, true) || !probe.m_frame["mobileHud"].toBool()) {
            qCritical() << "Portrait transparent spine must keep cover color without its title";
            return false;
        }

        Engine switchProbe(root(), true);
        auto &switchMusic = switchProbe.app->music;
        switchMusic.setDesktopArchiveEnabled(true);
        switchProbe.scene.setMode("archive");
        switchMusic.lists[0] = {searchSong, nextSong};
        switchProbe.action("music:result:0:0");
        switchProbe.step(2.1);
        const auto switchCell = [&] {
            return switchProbe.m_frame.value("stats").toObject().value("selectedCell").toObject();
        };
        const auto firstCell = switchCell();
        switchMusic.player.mode = "all";
        switchMusic.player.queue.syncSnapshot({searchSong, nextSong}, 0);
        switchMusic.player.current = searchSong;
        switchProbe.action("setting:skip-detail-on-switch:on");
        switchProbe.action("player:next");
        switchProbe.step(2.15);
        const auto nextCell = switchCell();
        if (!switchMusic.skipDetailOnSwitch || switchProbe.scene.mode() != "archive" ||
            switchMusic.current["key"] != nextSong["key"] || nextCell == firstCell) {
            qCritical() << "Skip detail did not keep the archive open and move to the next disc";
            return false;
        }
        // 离线 Host 不持久化偏好，直接恢复两个内存开关来验证关闭设置后的行为。
        switchProbe.app->hud.skipDetailOnSwitch = false;
        switchMusic.skipDetailOnSwitch = false;
        switchProbe.action("player:prev");
        switchProbe.step(2.2);
        if (switchProbe.scene.mode() != "detail" || switchMusic.current["key"] != searchSong["key"] ||
            switchCell() == nextCell) {
            qCritical() << "Automatic detail did not extract the previous disc" << switchProbe.scene.mode()
                        << switchMusic.current["key"] << nextCell << switchCell();
            return false;
        }

        NativeScene wrappedScene(root());
        wrappedScene.setMode("archive");
        QJsonArray columns{QJsonObject{{"key", "archive:source:1"}, {"position", 0},
                                       {"songs", QJsonArray{playingSong}}},
                           QJsonObject{{"key", "archive:search"}, {"position", 4},
                                       {"songs", QJsonArray{searchSong}}}};
        wrappedScene.setArchiveColumns(columns, 4, 0);
        wrappedScene.setArchiveCommitOffset(5, 0);
        wrappedScene.setArchiveColumns(columns, 4, 0);
        wrappedScene.setMode("detail");
        for (int i = 1; i <= 150; ++i) {
            wrappedScene.sample(i / 30., true, true);
        }
        columns.append(QJsonObject{{"key", "playback:queue"}, {"position", 5},
                                    {"songs", QJsonArray{nextSong}}});
        wrappedScene.setArchiveColumns(columns, 5, 0);
        const auto wrappedFrame = wrappedScene.sample(5.05, true, true);
        if (!wrappedFrame["returningMusicKeys"].toArray().contains(searchSong["key"])) {
            qCritical() << "Adding a queue rack lost the old disc from a wrapped archive rack";
            return false;
        }
        return true;
    };
    if (!detailSpinesFollowSelection()) {
        qCritical() << "Focused spine must follow the song detail, queue, search and discovery";
        ok = false;
    }
#endif
    qInfo() << "Qt native scene, Host, music, playback and offline package checks:"
            << (ok ? "passed" : "FAILED");
    return ok ? 0 : 1;
}

void Engine::importLocal(QList<QUrl> urls) {
    QStringList paths;
    for (const auto &url : urls) {
        if (url.isLocalFile()) {
            paths.append(url.toLocalFile());
        }
    }
    app->music.importLocal(paths);
    wake();
}

void Engine::setDownloadDirectory(QUrl url) {
    if (url.isLocalFile()) {
        app->hud.setDownloadDirectory(url.toLocalFile());
        wake();
    }
}

void Engine::importPluginPackage(QUrl url) {
    if (!m_pluginImports.contains(url) && m_pluginImports.size() < 16) {
        m_pluginImports.enqueue(std::move(url));
        startNextPluginImport();
    }
}

void Engine::startNextPluginImport() {
    if (host.pluginInstallPending() || m_pluginImports.isEmpty()) {
        return;
    }
    const auto url = m_pluginImports.dequeue();
    // 从系统打开文件时进入本地确认流程，无需刷新网络市场。
    app->hud.openModal("plugins");
    app->hud.pluginManagerMessage = host.importPluginPackage(url);
    if (!app->hud.pluginManagerMessage.isEmpty()) {
        QTimer::singleShot(0, this, &Engine::startNextPluginImport);
    }
    wake();
}
