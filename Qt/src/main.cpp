#include <QtGlobal>

#include "AppIdentity.h"
#include "MobileTarget.h"
#include "AppStorage.h"
#include "storage/RenderCacheStorage.h"
#include <optional>
#include "CrashDiagnostics.h"
#if RHINE_SENTRY
#include "SentryTelemetry.h"
#include <QElapsedTimer>
#include <QScopeGuard>
#endif
#include "Engine.h"
#include "MvController.h"
#include <QQmlComponent>
#include "fg/FgCapability.h"
#include "fg/FgConfig.h"
#include "render/PresentationShell.h"
#include "render/RenderPolicy.h"
#include "FrameProfiler.h"
#include "GraphicsBackend.h"
#include "Hud.h"
#include "LyricsBackdrop.h"
#include "PluginInstaller.h"
#ifdef Q_OS_LINUX
#include "LinuxGraphics.h"
#include "LinuxX11.h"
#endif
#include "RhiScene.h"
#if !RHINE_MOBILE
#include "PlaybackConnection.h"
#endif
#include "PluginOpenRequest.h"
#include <QPointer>
#include <utility>
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN)
#include "DesktopLyricsController.h"
#include "DesktopLyricsSettings.h"
#endif
#ifdef Q_OS_MACOS
#include "InterfaceWindowMac.h"
#endif
#ifdef Q_OS_IOS
#include "IOSDisplayLink.h"
#include "IOSWindow.h"
#endif
#include <QDir>
#include <QFileInfo>
#if defined(Q_OS_MACOS) || defined(Q_OS_IOS)
#include <QFileOpenEvent>
#endif
#include <QFontDatabase>
#include <QGuiApplication>
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN) || defined(Q_OS_LINUX)
#include "DesktopTray.h"
#include <QApplication>
#endif
#include <QIcon>
#include <QLoggingCategory>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickGraphicsConfiguration>
#include <QQuickWindow>
#include <QSurfaceFormat>
#include <QSettings>
#include <QSGRendererInterface>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QThread>
#include <QTimer>
#include <QUuid>
#include <csignal>
#include <cstdio>
#include <cstring>
#include <memory>
/* Qt 的 Vulkan 类型只在「Qt 带 Vulkan 特性」且「应用侧能看到 vulkan.h」时声明，
 * 只判 QT_CONFIG(vulkan) 会在系统没有 vulkan.h 的机器上编译出使用未声明类型的代码。
 * 守卫必须同时覆盖 QT_CONFIG 与 __has_include 两半。 */
#if QT_CONFIG(vulkan) && __has_include(<vulkan/vulkan.h>) && !defined(Q_OS_DARWIN)
#include <QVulkanFunctions>
#include <QVulkanInstance>
#define RHINE_HAVE_VULKAN_TYPES 1
#else
#define RHINE_HAVE_VULKAN_TYPES 0
#endif
int makeIcon(const QString &directory);
#if !RHINE_MOBILE
bool runPlaybackServiceChecks(const QString &resources, const QString &executable, const QString &gui);
bool runWindowTransitionChecks();
#endif
#ifdef Q_OS_WIN
#include "WindowsRoundedCorners.h"
#include "WindowsTaskbar.h"
#include "WindowsWindowSize.h"
bool runWindowsTaskbarChecks(Engine &engine);
void initializeWindowsGraphics();
#endif
#if !defined(Q_OS_DARWIN)
/**
 * 探测是否存在可用的 Vulkan 物理设备。
 * Qt 的 QSG_RHI_BACKEND 没有后端回退列表，强制指定失败会直接终止，因此必须先探测。
 */
static bool vulkanDeviceAvailable() {
#if RHINE_HAVE_VULKAN_TYPES
    QVulkanInstance probe;
    probe.setApiVersion(QVersionNumber(1, 0));
    if (!probe.create()) {
#ifdef Q_OS_LINUX
        qWarning() << "Vulkan: 无法创建探测实例（loader 缺失或驱动不可用）";
#endif
        return false;
    }
    // QVulkanInstance 不公开设备列表，直接按 Vulkan API 枚举，避免依赖 QVulkanWindow。
    quint32 devices = 0;
    const auto result = probe.functions()->vkEnumeratePhysicalDevices(probe.vkInstance(), &devices, nullptr);
    if (result != VK_SUCCESS) {
#ifdef Q_OS_LINUX
        // 只报"Vulkan 不可用"会把排障推回用户：这里必须区分驱动/loader 报错与根本没有设备。
        qWarning() << "Vulkan: vkEnumeratePhysicalDevices 失败，VkResult" << int(result);
#endif
        return false;
    }
    if (devices == 0) {
#ifdef Q_OS_LINUX
        qWarning() << "Vulkan: 物理设备数为 0（缺 /dev/dri、ICD 未安装或驱动被禁用）";
#endif
        return false;
    }
    return true;
#else
    return false;
#endif
}
#endif
/**
 * 选择场景图后端：显式 RHINE_GRAPHICS 优先，否则可用时使用 Vulkan。
 * 3D 场景与全屏后处理链在 Vulkan 上可省去驱动侧的隐式状态验证，Windows 与 Linux 均适用。
 */
/** 图形设置的持久化位置：与 Host::preference 相同（Windows 便携 data，其余平台为应用配置）。
 *  设置页经 Host::preference 写入 panel/graphics-backend，这里必须读同一个文件，
 *  否则设置页的切换在下次启动时读不到——上一轮正是败在这里。 */
static QSettings graphicsSettings() {
    return AppStorage::settings();
}
#ifdef Q_OS_LINUX
/**
 * 当前显示服务器上 Vulkan 能不能呈现。设备枚举判不出这件事：Mesa 在创建交换链时才查 DRI3，
 * 缺了就 abort 而不是返回错误（详见 LinuxX11.h）。结果只探一次，日志同样只打一次。
 */
static bool vulkanPresentationAvailable() {
    static const bool verdict = [] {
        const auto platform = QGuiApplication::platformName();
        const bool overrideRequested = qEnvironmentVariableIntValue("RHINE_X11_ALLOW_VULKAN") > 0;
        const auto dri3 =
            platform == QLatin1String("xcb") ? RhineLinux::probeDri3() : RhineLinux::Dri3::Unknown;
        const bool allowed = RhineLinux::vulkanAllowedOn(platform, dri3, overrideRequested);
        if (!allowed) {
            qWarning().noquote() << "Vulkan:" << RhineLinux::describeVulkanBlock(platform, dri3);
        }
        return allowed;
    }();
    return verdict;
}
#endif
/** 应用命名后端；Vulkan 先探测物理设备，不可用时返回 false 由调用方回退。
 *  仅在非 macOS 下编译：macOS 只提供 Metal，本函数的两个调用点都在 #else 分支里，
 *  而 vulkanDeviceAvailable() 同样只在非 macOS 下定义。 */
#if !defined(Q_OS_DARWIN)
/** Vulkan 既要有设备、也要能呈现到当前显示服务器。
 *  Linux 桌面要额外过 DRI3 探测；Windows 只要设备存在即可。 */
static bool vulkanUsable() {
#ifdef Q_OS_LINUX
    return vulkanDeviceAvailable() && vulkanPresentationAvailable();
#else
    return vulkanDeviceAvailable();
#endif
}
static bool applyNamedBackend(const QString &requested) {
#if defined(Q_OS_WIN) && RHINE_ENABLE_D3D12_BACKEND
    if (requested == "d3d12") {
        QQuickWindow::setGraphicsApi(QSGRendererInterface::Direct3D12);
        RhineGraphics::setActiveBackend(QStringLiteral("d3d12"));
        return true;
    }
#endif
    if (requested == "opengl") {
        QQuickWindow::setGraphicsApi(QSGRendererInterface::OpenGL);
        RhineGraphics::setActiveBackend(QStringLiteral("opengl"));
        return true;
    }
    if (requested == "vulkan") {
        if (!vulkanUsable()) {
            qWarning() << "Vulkan is unavailable; falling back to the default backend.";
            return false;
        }
        QQuickWindow::setGraphicsApi(QSGRendererInterface::Vulkan);
        RhineGraphics::setActiveBackend(QStringLiteral("vulkan"));
        return true;
    }
    return false;
}
#endif
static void selectGraphicsBackend() {
    // 停用的 D3D 后端
    if (!qEnvironmentVariableIsEmpty("QSG_RHI_BACKEND")) {
        const auto overrideBackend = qEnvironmentVariable("QSG_RHI_BACKEND").trimmed().toLower();
#ifdef Q_OS_DARWIN
        RhineGraphics::setActiveBackend(overrideBackend);
        return;
#else
        if (applyNamedBackend(overrideBackend)) {
            return;
        }
        qWarning() << "QSG_RHI_BACKEND" << overrideBackend << "is unavailable; selecting Vulkan/OpenGL.";
        qunsetenv("QSG_RHI_BACKEND");
#endif
    }
#if defined(Q_OS_DARWIN)
    RhineGraphics::setActiveBackend(QStringLiteral("metal"));
    // Qt 在 macOS 只提供 Metal，Vulkan 需经 MoltenVK 转换层，性能低于原生 Metal。
    const auto requested = qEnvironmentVariable("RHINE_GRAPHICS").toLower();
    if (!requested.isEmpty() && requested != "auto" && requested != "metal") {
        qWarning() << "RHINE_GRAPHICS" << requested << "is unavailable on macOS; using Metal.";
    }
#else
    auto settings = graphicsSettings();
    const auto requested = qEnvironmentVariable("RHINE_GRAPHICS").toLower();
    // 显式设置的环境变量只对本次启动生效：写回配置会把一次诊断运行变成用户偏好，
    // 设置页随后就会显示成后端"自己改回去了"。
    if (!requested.isEmpty() && requested != "auto") {
        if (applyNamedBackend(requested)) {
            qInfo() << "RHINE_GRAPHICS" << requested << "applied for this launch only.";
            return;
        }
        // 已移除的 d3d11 或探测失败的 Vulkan 不能就此返回：Qt 在 Windows 的平台默认
        // 后端是 D3D11，返回等于把它又请回来，所以继续走下面的默认选择。
        qWarning() << "RHINE_GRAPHICS" << requested << "is unavailable; using the default backend.";
    }
    // 其次是设置页/上次启动保存的选择（与 Host::preference 的 "panel/" 前缀一致）。
    const auto saved = settings.value("panel/graphics-backend").toString().toLower();
    if (!saved.isEmpty()) {
        if (applyNamedBackend(saved)) {
            qInfo() << "Using saved graphics backend:" << saved;
            return;
        }
        // 旧配置里可能还留着已移除的 d3d11；同样不能直接返回，否则会落回 D3D11。
        qWarning() << "Saved graphics backend" << saved << "is unavailable; using the default backend.";
    }
    // Windows 与 Linux 共用 Vulkan 优先、OpenGL 回退；不能交给 Qt 的平台默认选择。
    if (vulkanUsable()) {
        QQuickWindow::setGraphicsApi(QSGRendererInterface::Vulkan);
        RhineGraphics::setActiveBackend(QStringLiteral("vulkan"));
        qInfo() << "No backend configured; Vulkan detected and selected as default.";
    } else {
#if defined(Q_OS_WIN) && RHINE_ENABLE_D3D12_BACKEND
        // 不能交给平台默认：Qt 在 Windows 的默认后端是 D3D11，本项目已彻底移除该后端，
        // 必须显式指定 D3D12，否则会把 D3D11 请回来。
        QQuickWindow::setGraphicsApi(QSGRendererInterface::Direct3D12);
        RhineGraphics::setActiveBackend(QStringLiteral("d3d12"));
        qInfo() << "No backend configured; Vulkan unavailable, using Direct3D 12 on Windows.";
#else
        QQuickWindow::setGraphicsApi(QSGRendererInterface::OpenGL);
        RhineGraphics::setActiveBackend(QStringLiteral("opengl"));
        qInfo() << "Vulkan unavailable; using OpenGL.";
#endif
    }
#endif
}
/**
 * 垂直同步：关闭时把交换链的 swapInterval 设为 0，允许帧率超过屏幕刷新率。
 * 必须在创建任何 QQuickWindow 之前写入默认格式，Qt 的 RHI 交换链会据此选择呈现模式。
 * macOS 的 CAMetalLayer 确实受该设置影响；默认同步，诊断环境可显式关闭。
 * 普通窗口与自建呈现层使用相同的环境优先级，避免切换宿主后同步状态变化。
 */
static void applyVSyncSetting() {
#ifdef Q_OS_DARWIN
    const bool synchronized = RhineFg::metalVSyncEnabled();
    auto format = QSurfaceFormat::defaultFormat();
    format.setSwapInterval(synchronized ? 1 : 0);
    QSurfaceFormat::setDefaultFormat(format);
#else
    if (!qEnvironmentVariableIsEmpty("RHINE_VSYNC")) {
        return;
    }
    if (RhineFg::windowVSyncEnabled(graphicsSettings().value("panel/vsync").toString())) {
        return;
    }
    auto format = QSurfaceFormat::defaultFormat();
    format.setSwapInterval(0);
    QSurfaceFormat::setDefaultFormat(format);
#endif
}
/** 超采样倍率持久化：配置里设 graphics/supersample=2 即渲染 2 倍分辨率再缩回窗口。 */
static void applySupersampleSetting() {
    if (!qEnvironmentVariableIsEmpty("RHINE_SUPERSAMPLE")) {
        return;
    }
    const auto sample = graphicsSettings().value("panel/supersample", 1).toInt();
    if (sample > 1) {
        qputenv("RHINE_SUPERSAMPLE", QByteArray::number(qMin(sample, 2)));
    }
}
/**
 * 抗锯齿模式：panel/aa-mode = off/fxaa/ssaa，默认关闭且互斥单选。
 * 倍率 panel/aa-scale 只对 SSAA 生效，与渲染分辨率相乘（75% × 125% = 93.75%）。
 */
static void applyAntialiasingSetting() {
    if (qEnvironmentVariableIsEmpty("RHINE_AA_MODE")) {
        qputenv("RHINE_AA_MODE", graphicsSettings().value("panel/aa-mode", "off").toString().toUtf8());
    }
    if (qEnvironmentVariableIsEmpty("RHINE_AA_SCALE")) {
        qputenv("RHINE_AA_SCALE",
                QByteArray::number(graphicsSettings().value("panel/aa-scale", 125).toInt()));
    }
    // FSR 专属的两档设置：超分档位决定内部渲染分辨率，锐化强度决定 RCAS 强度。
    // 两者都只在 FSR 模式下被渲染器读取，非 FSR 模式留着也不影响。
    if (qEnvironmentVariableIsEmpty("RHINE_FSR_QUALITY")) {
        qputenv("RHINE_FSR_QUALITY",
                graphicsSettings().value("panel/fsr-quality", "native").toString().toUtf8());
    }
    if (qEnvironmentVariableIsEmpty("RHINE_FSR_SHARPNESS")) {
        qputenv("RHINE_FSR_SHARPNESS",
                QByteArray::number(graphicsSettings().value("panel/fsr-sharpness", 50).toInt()));
    }
    // MSAA 采样数：只在设置里选过才写入，未选过则保持空，让渲染器走"目标 4x + 设备能力下取"。
    if (qEnvironmentVariableIsEmpty("RHINE_MSAA")) {
        const auto samples = graphicsSettings().value("panel/msaa", 0).toInt();
        if (samples > 1) {
            qputenv("RHINE_MSAA", QByteArray::number(samples));
        }
    }
}
/**
 * 帧生成：panel/fg = on 时开启。渲染器每帧读 RHINE_FG，与抗锯齿模式互相独立，
 * 所以单独持久化、单独下发，切换时不需要重启。
 */
static void applyFrameGenerationSetting() {
#ifndef Q_OS_DARWIN
    // 插帧（帧生成）已从 Windows/Linux 设置界面下线：启动时恒按"关"下发，
    // 显式 RHINE_FG=on 仍保留为排障对照（呈现层据此决定要不要接管窗口并插帧）。
    if (qEnvironmentVariableIsEmpty("RHINE_FG")) {
        qputenv("RHINE_FG", "off");
    }
#endif
#ifdef Q_OS_DARWIN
    // Apple 的 MetalFX 帧生成由设置页的 panel/fg 驱动，RenderConfiguration 启动时直接读偏好；
    // 显式 RHINE_FG 仍然优先。这里只规范化呈现后端读取的垂直同步。
    qputenv("RHINE_FG_VSYNC", RhineFg::metalVSyncEnabled() ? "on" : "off");
#else
    // 呈现层的垂直同步也来自设置页：只有关掉 vsync，呈现层才会去选 MAILBOX。
    // 实测这台机器上 FIFO 只给到约半个刷新率（47.4fps），MAILBOX 能到 125fps。
    if (qEnvironmentVariableIsEmpty("RHINE_FG_VSYNC")) {
        const auto defaultVSync = RhineFg::DefaultVSyncEnabled ? "on" : "off";
        const auto vsync = graphicsSettings().value("panel/vsync", defaultVSync).toString();
        qputenv("RHINE_FG_VSYNC", vsync.compare("off", Qt::CaseInsensitive) == 0 ? "off" : "on");
    }
#endif
}
/**
 * 渲染分辨率百分比：panel/render-scale=75 表示按窗口的 75% 渲染，再由最终合成通道放大。
 * 集成显卡上这是最直接的一档性能/画质交换，50 大致相当于像素数降到 1/4。
 * 大于 100（最高 200）为超采样：按更高分辨率渲染再缩回窗口，换取更细的边缘。
 */
static void applyRenderScaleSetting() {
    if (!qEnvironmentVariableIsEmpty("RHINE_RENDER_SCALE")) {
        return;
    }
    const auto percent = graphicsSettings().value("panel/render-scale", 100).toInt();
    if (percent > 0 && percent != 100) {
        qputenv("RHINE_RENDER_SCALE", QByteArray::number(qBound(50, percent, 200)));
    }
}

/** 服务请求打开界面：恢复最小化状态并请求激活，不改变窗口归属。 */
static void activateWindow(QWindow *window) {
    if (!window) {
        return;
    }
    const auto states = window->windowStates() & ~Qt::WindowMinimized;
    window->setWindowStates(states);
    window->setVisible(true);
    window->setWindowStates(states);
    window->raise();
    window->requestActivate();
}

/** 在首个窗口就绪前保存系统交付的 URL，保留 iOS 文件提供者分配的访问权限。 */
class PluginFileOpenRequests final : public QObject {
  public:
    void enqueue(const QUrl &url) {
        if (!PluginOpenRequest::isPackageUrl(url)) {
            return;
        }
        if (m_backend) {
#if !RHINE_MOBILE
            if (m_window && (!m_window->isVisible() || m_window->visibility() == QWindow::Minimized)) {
                activateWindow(m_window);
            }
#endif
            m_backend->importPluginPackage(url);
        } else if (m_pending.size() < PluginOpenRequest::MaxPendingFiles && !m_pending.contains(url)) {
            m_pending.append(url);
        }
    }

    void setReceiver(Engine *backend, QWindow *window) {
        m_backend = backend;
        m_window = window;
        for (const auto &url : std::exchange(m_pending, {})) {
            enqueue(url);
        }
    }

#if defined(Q_OS_MACOS) || defined(Q_OS_IOS)
  protected:
    bool eventFilter(QObject *watched, QEvent *event) override {
        if (watched == QCoreApplication::instance() && event->type() == QEvent::FileOpen) {
            const auto *request = static_cast<QFileOpenEvent *>(event);
            const auto url = request->url();
            if (PluginOpenRequest::isPackageUrl(url)) {
                enqueue(url);
                return true;
            }
        }
        return QObject::eventFilter(watched, event);
    }
#endif

  private:
    QList<QUrl> m_pending;
    QPointer<Engine> m_backend;
    QPointer<QWindow> m_window;
};

#if !RHINE_MOBILE
static QJsonArray pluginPackageArguments(const QStringList &arguments) {
    QJsonArray paths;
    bool readingPaths = false;
    for (const auto &argument : arguments) {
        if (argument.startsWith("--")) {
            readingPaths = argument == "--import-plugin";
        } else if (readingPaths && paths.size() < PluginOpenRequest::MaxPendingFiles) {
            const auto absolutePath = QFileInfo(argument).absoluteFilePath();
            if (PluginOpenRequest::isPackagePath(absolutePath)) {
                paths.append(absolutePath);
            }
        }
    }
    return paths;
}

#if RHINE_SENTRY
static void triggerSentryRenderCrashTest(RhineSentry::RenderTelemetryState state) {
    state.phase = QStringLiteral("command_submit");
    state.targetState = QStringLiteral("out_of_date");
    RhineSentry::renderContext(state);
    RhineSentry::renderEvent(u"command-submit");
    std::raise(SIGSEGV);
    std::abort();
}
#endif
#endif

/**
 * 建立应用身份、Qt 引擎和原生窗口。
 * 离线测试与正式播放沿用同一入口，资源只从独立应用读取。
 */
int main(int argc, char **argv) {
#if RHINE_SENTRY
    QElapsedTimer sentryStartup;
    sentryStartup.start();
#endif
    // 诊断对象必须比应用实例更晚析构，保留窗口与 GPU 资源销毁阶段的崩溃采集。
    CrashDiagnostics crashDiagnostics;
#ifdef Q_OS_WIN
    const auto storageError = AppStorage::initializePortable(AppStorage::executableDirectory());
    if (!storageError.isEmpty()) {
        std::fprintf(stderr, "%s\n", storageError.toUtf8().constData());
        return 1;
    }
#endif
    // 两个平台都明确使用 FFmpeg，设备切换和重连由播放器独立处理。
    // 必须在 Qt 初始化多媒体前选择后端，显式环境变量仍可用于兼容性对照。
    if (qEnvironmentVariableIsEmpty("QT_MEDIA_BACKEND")) {
        qputenv("QT_MEDIA_BACKEND", "ffmpeg");
    }
    // 平台插件必须在 QGuiApplication 构造时定下，晚一步就只能重启进程。
    // RHINE_QPA_PLATFORM 是给用户与打包脚本的稳定入口（等价于 QT_QPA_PLATFORM，但不受
    // 用户原有环境变量冲突影响）；纯 Xorg / XWayland 上写 xcb，Wayland 上写 wayland。
    if (!qEnvironmentVariableIsEmpty("RHINE_QPA_PLATFORM")) {
        qputenv("QT_QPA_PLATFORM", qgetenv("RHINE_QPA_PLATFORM"));
    }
    // Windows GUI 子系统默认可能将 Qt 日志送到调试器；测试必须写入 CTest 的标准错误管道。
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--self-test") == 0 || std::strcmp(argv[i], "--playback-gui-test") == 0 ||
            std::strcmp(argv[i], "--taskbar-self-test") == 0) {
            qInstallMessageHandler(
                [](QtMsgType type, const QMessageLogContext &context, const QString &message) {
                    const auto text = qFormatLogMessage(type, context, message).toUtf8();
                    std::fprintf(stderr, "%s\n", text.constData());
                    std::fflush(stderr);
                });
            break;
        }
    }
    QLoggingCategory::setFilterRules("qt.qml.usedbeforedeclared=false");
#ifdef Q_OS_MACOS
    // Qt 需在创建 QGuiApplication 前找到包内平台插件；某些 kit 会忽略资源目录里的 qt.conf。
    const QDir bundledPlugins(QFileInfo(QString::fromLocal8Bit(argv[0])).absolutePath() + "/../PlugIns");
    if (bundledPlugins.exists("platforms/libqcocoa.dylib")) {
        qputenv("QT_PLUGIN_PATH", bundledPlugins.absolutePath().toUtf8());
    }
#endif
    // 组织名与程序名决定 QSettings 的落点。Linux 选显卡要在创建应用实例之前读
    // panel/gpu-index，因此这三个静态设置必须提前落位（它们不依赖 QCoreApplication 实例）。
    QCoreApplication::setOrganizationName(AppIdentity::Organization);
    QCoreApplication::setOrganizationDomain(AppIdentity::Id);
    QCoreApplication::setApplicationName(AppIdentity::Id);
#ifdef Q_OS_WIN
    platformSetApplicationIdentity();
    initializeWindowsGraphics();
#endif
#ifdef Q_OS_LINUX
    // Linux 没有 QT_D3D_ADAPTER_INDEX 那样的单一入口，选择只能落成厂商环境变量，
    // 所以同样要早于任何 QQuickWindow——RHI 在创建窗口时就定下了用哪块卡。
    initializeLinuxGraphics();
#endif
#ifdef Q_OS_IOS
    // ProMotion 的 plist 只放开上限；Qt 的 DisplayLink 还要显式请求 80–120Hz。
    configureIOSDisplayLinkFrameRate();
#endif
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN) || defined(Q_OS_LINUX)
    // 托盘实现依赖 QtWidgets（QSystemTrayIcon/QMenu），因此 Linux 也使用 QApplication。
    QApplication application(argc, argv);
#else
    QGuiApplication application(argc, argv);
#endif
    PluginFileOpenRequests pluginFileOpenRequests;
#if defined(Q_OS_MACOS) || defined(Q_OS_IOS)
    application.installEventFilter(&pluginFileOpenRequests);
#endif
    QCoreApplication::setApplicationVersion(AppUpdater::currentVersion());
    application.setWindowIcon(QIcon(":/icons/icon-256.png"));
    QGuiApplication::setApplicationDisplayName(AppIdentity::DisplayName);
    const auto args = application.arguments();
#if !RHINE_MOBILE
    const auto startupPackages = pluginPackageArguments(args);
    // 界面回归使用隔离的用户目录；必须在读取任何偏好之前建立。
    const bool playbackGuiTest = args.contains("--playback-gui-test");
    if (playbackGuiTest) {
        const auto directory = args.value(args.indexOf("--playback-gui-test") + 1);
        if (directory.isEmpty() || !AppStorage::initializePortable(directory).isEmpty()) {
            return 1;
        }
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN) || defined(Q_OS_LINUX)
        // 关窗用例验证“界面进程退出后服务随之回收”，
        // 因此在隔离目录内显式选择退出播放器，而不是产品默认的驻留托盘。
        if (args.contains("--playback-test-close")) {
            auto settings = AppStorage::settings();
            settings.setValue("panel/close-behavior", QStringLiteral("quit"));
            settings.sync();
        }
#endif
    }
    const bool sentryCrashTest = args.contains("--sentry-crash-test");
    const bool sentryPlaybackFailureTest = args.contains("--sentry-playback-failure-test");
    const bool sentryRenderCrashTest = args.contains("--sentry-render-crash-test");
    const bool sentryPluginInstallFailureTest = args.contains("--sentry-plugin-install-failure-test");
    const int verificationModeCount = int(sentryCrashTest) + int(sentryPlaybackFailureTest) +
                                      int(sentryRenderCrashTest) + int(sentryPluginInstallFailureTest);
    if (verificationModeCount > 1) {
        std::fprintf(stderr, "Sentry verification modes are mutually exclusive\n");
        return 1;
    }
    if (verificationModeCount == 1) {
#if RHINE_RELEASE_BUILD
        std::fprintf(stderr, "Sentry verification modes are disabled in release builds\n");
        return 1;
#else
        QString verificationFlag;
        if (sentryCrashTest) {
            verificationFlag = QStringLiteral("--sentry-crash-test");
        } else if (sentryPlaybackFailureTest) {
            verificationFlag = QStringLiteral("--sentry-playback-failure-test");
        } else if (sentryPluginInstallFailureTest) {
            verificationFlag = QStringLiteral("--sentry-plugin-install-failure-test");
        } else {
            verificationFlag = QStringLiteral("--sentry-render-crash-test");
        }
        const auto directory = args.value(args.indexOf(verificationFlag) + 1);
        if (directory.isEmpty() || !AppStorage::initializePortable(directory).isEmpty()) {
            std::fprintf(stderr, "Sentry verification requires an isolated writable directory\n");
            return 1;
        }
#endif
    }
#endif
    // 调试模式默认关闭；关闭时不注册 Crashpad，也不保留上次会话的诊断数据。
#if RHINE_SENTRY
    const auto sentryClose = qScopeGuard([] { RhineSentry::stop(); });
    const bool sentryNormalStartup = !args.contains("--self-test") && !args.contains("--offline") &&
                                     !args.contains("--playback-gui-test") && !args.contains("--taskbar-self-test") &&
                                     !args.contains("--make-icon") && !args.contains("--capture") &&
                                     qEnvironmentVariableIntValue("RHINE_OFFLINE") != 1;
    const bool sentryEnabled = RhineSentry::enabled();
    const bool forceSentryOverDebug = sentryNormalStartup && sentryEnabled;
    // 仅在正常启动且遥测启用时迁移旧的本地调试偏好；离线诊断模式不得改写配置。
    if (forceSentryOverDebug) {
        auto settings = AppStorage::settings();
        if (settings.value("panel/debug-mode").toString() != QLatin1String("off")) {
            settings.setValue("panel/debug-mode", QStringLiteral("off"));
            settings.sync();
        }
    }
    if (sentryNormalStartup &&
        (forceSentryOverDebug || AppStorage::settings().value("panel/debug-mode").toString() != "on")) {
#if !RHINE_MOBILE
        RhineSentry::start(false, verificationModeCount == 1);
#else
        RhineSentry::start();
#endif
        QObject::connect(&application, &QGuiApplication::applicationStateChanged, &application,
                         [](Qt::ApplicationState state) {
                             if (state == Qt::ApplicationActive) {
                                 RhineSentry::foreground();
                             }
                         });
    }
#endif
    bool debugMode = AppStorage::settings().value("panel/debug-mode").toString() == QLatin1String("on");
#if RHINE_SENTRY
    if (forceSentryOverDebug) {
        debugMode = false;
    }
#endif
    if (debugMode && CrashDiagnostics::supported()) {
        crashDiagnostics.start(application);
    } else if (!debugMode) {
        CrashDiagnostics::clearHistory();
    }
    // 必须在创建任何 QQuickWindow 之前确定后端；组织名先落位，配置路径才能落到应用数据目录。
    selectGraphicsBackend();
    CrashDiagnostics::setGraphicsBackend(RhineGraphics::activeBackend());
    qInfo().noquote() << "Display:" << QGuiApplication::platformName()
                      << "backend:" << RhineGraphics::activeBackend();
    applyVSyncSetting();
    applySupersampleSetting();
    applyRenderScaleSetting();
    applyAntialiasingSetting();
    applyFrameGenerationSetting();
#if RHINE_SENTRY
    RhineSentry::renderSettings(RhineGraphics::activeBackend());
#if !RHINE_MOBILE
    if (sentryPluginInstallFailureTest) {
        if (!RhineSentry::active()) {
            std::fprintf(stderr, "Sentry SDK is not active; refusing plugin install failure test\n");
            return 2;
        }
        RhineSentry::startup(0);
        QTemporaryDir pluginFixture(AppStorage::cacheDirectory() + "/plugin-install-test-XXXXXX");
        QDir pluginRoot(pluginFixture.path());
        const auto existing = pluginRoot.filePath("telemetry-plugin");
        const auto candidate = pluginRoot.filePath(".staging-telemetry/candidate");
        if (!pluginFixture.isValid() || !pluginRoot.mkpath("telemetry-plugin") ||
            !pluginRoot.mkpath(".staging-telemetry/candidate")) {
            std::fprintf(stderr, "Unable to create isolated plugin install fixture\n");
            return 3;
        }
        const auto installError = PluginInstaller::commit(
            pluginRoot.path(), "telemetry-plugin", candidate,
            [] { return QStringLiteral("provider route conflict"); });
        if (installError.isEmpty() || !QDir(existing).exists()) {
            std::fprintf(stderr, "Plugin install failure fixture did not fail transactionally\n");
            return 4;
        }
        RhineSentry::PluginInstallFailure failure;
        failure.phase = QStringLiteral("activation");
        failure.code = QStringLiteral("provider_route_conflict");
        failure.format = QStringLiteral("package");
        failure.sourceKind = QStringLiteral("local_file");
        failure.conflictKind = QStringLiteral("provider_route");
        failure.rollbackResult = QStringLiteral("not_needed");
        failure.candidateVersion = QStringLiteral("2.1.0");
        failure.existingVersion = QStringLiteral("2.0.0");
        failure.schemaVersion = 2;
        failure.apiVersion = 2;
        failure.fileCount = 14;
        failure.packageBytes = 734003;
        failure.compatibilityPassed = true;
        failure.existingPluginPreserved = true;
        failure.upgrade = true;
        RhineSentry::pluginInstallContext(failure);
        for (const auto event : {u"package-received", u"validation-started", u"compatibility-passed",
                                 u"staging-completed", u"activation-started",
                                 u"provider-route-conflict"}) {
            RhineSentry::pluginInstallEvent(event);
        }
        RhineSentry::pluginInstallFailure(failure);
        QThread::msleep(250);
        return 0;
    }
    if (sentryPlaybackFailureTest) {
        if (!RhineSentry::active()) {
            std::fprintf(stderr, "Sentry SDK is not active; refusing playback failure test\n");
            return 2;
        }
        RhineSentry::startup(0);
        RhineSentry::action(u"sentry:playback-failure-test");
        RhineSentry::PlaybackFailure failure;
        failure.stage = RhineSentry::PlaybackFailureStage::MissingSource;
        failure.code = QStringLiteral("provider_source_missing");
        failure.attemptElapsedMs = 160;
        failure.details = QJsonObject{
            {QStringLiteral("failureStage"), QStringLiteral("provider")},
            {QStringLiteral("failureReason"), QStringLiteral("empty_audio_url")},
            {QStringLiteral("sourceKind"), QStringLiteral("unknown")},
            {QStringLiteral("attemptId"),
             QUuid::createUuid().toString(QUuid::WithoutBraces)},
        };
        RhineSentry::playbackFailure(failure);
        QThread::msleep(250);
        return 0;
    }
    if (sentryRenderCrashTest) {
        if (!RhineSentry::active()) {
            std::fprintf(stderr, "Sentry SDK is not active; refusing render crash test\n");
            return 2;
        }
        // 让外部崩溃处理器完成启动并载入刚写入的授权文件。
        QThread::msleep(2000);
        RhineSentry::startup(0);
        const auto backend = RhineGraphics::activeBackend().toLower();
        RhineSentry::renderDevice(backend, 0, 0, -1, QString());
        RhineSentry::RenderTelemetryState render;
        render.backend = backend;
        render.phase = QStringLiteral("frame_begin");
        render.targetState = QStringLiteral("valid");
        render.renderWidth = 2560;
        render.renderHeight = 1440;
        render.displayWidth = 2560;
        render.displayHeight = 1440;
        render.resourceGeneration = 7;
        render.boundGeneration = 7;
        render.resizeSerial = 6;
        render.framesInFlight = 2;
        RhineSentry::renderContext(render);
        RhineSentry::renderEvent(u"frame-begin");

        render.phase = QStringLiteral("resize");
        render.targetState = QStringLiteral("out_of_date");
        render.renderWidth = 1920;
        render.renderHeight = 1080;
        render.displayWidth = 1920;
        render.displayHeight = 1080;
        render.resourceGeneration = 8;
        render.boundGeneration = 7;
        render.resizeSerial = 7;
        RhineSentry::renderContext(render);
        RhineSentry::renderEvent(u"resize");
        render.phase = QStringLiteral("pipeline_bind");
        RhineSentry::renderContext(render);
        RhineSentry::renderEvent(u"pipeline-bind");
        triggerSentryRenderCrashTest(render);
    }
    if (sentryCrashTest) {
        if (!RhineSentry::active()) {
            std::fprintf(stderr, "Sentry SDK is not active; refusing crash test\n");
            return 2;
        }
        // 让外部崩溃处理器完成启动并载入刚写入的授权文件。
        QThread::msleep(2000);
        RhineSentry::startup(0);
        RhineSentry::action(u"sentry:crash-test");
        std::raise(SIGSEGV);
        std::abort();
    }
#endif
#endif
    // 写给设置界面的能力快照：先按"没编进来"落盘，下面的 FG 分支真正接管后再改写。
    // 设置界面在 RhineCore 里，不能反向 include 依赖 vulkan.h 的实现，只能读这份结论。
#if defined(Q_OS_IOS)
    RhineFg::publishCapability(false, false, false, QStringLiteral("iOS 已禁用帧生成"));
#elif (defined(RHINE_FSR3_VULKAN) && RHINE_FSR3_VULKAN) || defined(Q_OS_DARWIN)
    // macOS 的 MetalFX 补帧不依赖 Vulkan 构建开关；真正可用性稍后由渲染线程/呈现层刷新。
    RhineFg::publishCapability(true, false, false);
#else
    RhineFg::publishCapability(false, false, false, QStringLiteral("此构建未编入 Vulkan 帧生成"));
#endif
    if (args.contains("--make-icon")) {
        return makeIcon(args.value(args.indexOf("--make-icon") + 1));
    }
    QString root = qEnvironmentVariable("RHINE_RESOURCES");
    if (root.isEmpty()) {
        // iOS 使用专用资源目录
        const auto base = QCoreApplication::applicationDirPath();
#ifdef Q_OS_MACOS
        const QStringList candidates{base + "/../Resources"};
#elif defined(Q_OS_IOS)
        const QStringList candidates{base + "/RhineAssets"};
#else
        const QStringList candidates{base + "/resources", base + "/../resources"};
#endif
        for (const auto &candidate : candidates) {
            if (QFileInfo(candidate + "/slots.json").exists()) {
                root = QDir(candidate).absolutePath();
                break;
            }
        }
        if (root.isEmpty()) {
            qWarning().noquote() << "找不到随包资源，回退到" << QDir::currentPath() + "/output/resources";
            root = QDir::currentPath() + "/output/resources";
        }
    }
    const bool test = args.contains("--self-test");
    const bool offline =
        test || args.contains("--offline") || qEnvironmentVariableIntValue("RHINE_OFFLINE") == 1;
#ifdef Q_OS_WIN
    if (args.contains("--taskbar-self-test")) {
        Engine direct(root, true);
        return runWindowsTaskbarChecks(direct) ? 0 : 1;
    }
#endif
    if (test) {
#if !RHINE_MOBILE
#ifdef Q_OS_MACOS
        if (QGuiApplication::platformName() == "cocoa") {
            // 无窗口的测试控制器不能占据第二个 Dock 身份或参与被测的调度组。
            qputenv("QT_MAC_DISABLE_FOREGROUND_APPLICATION_TRANSFORM", "1");
            configureTestControllerAsAccessory();
        }
#endif
        const auto service = PlaybackConnection::serviceExecutable();
        // 进程生命周期回归先于会话回归，使用原始隔离环境。
        if (!runWindowTransitionChecks() ||
            !runPlaybackServiceChecks(root, service, application.applicationFilePath())) {
            return 1;
        }
#endif
        Engine direct(root, offline);
        return direct.selfTest();
    }
    QString profilePath;
    if (args.contains("--frame-profile")) {
        profilePath = args.value(args.indexOf("--frame-profile") + 1);
        if (profilePath.isEmpty() || profilePath.startsWith("--")) {
            qWarning() << "--frame-profile requires an output CSV path";
            return 1;
        }
    }
    // 桌面版：音频、账号与播放队列由独立后台服务持有，界面进程只负责渲染。
    // 服务随界面启动并与其生命周期绑定：界面退出或崩溃都会停止播放并结束服务。
    std::unique_ptr<PlaybackConnection> playback;
#if !RHINE_MOBILE
    if (!offline) {
        playback = std::make_unique<PlaybackConnection>();
        QString error;
        if (!connectPlaybackService(*playback, root, error)) {
            qCritical().noquote() << error;
            return 1;
        }
        if (playbackGuiTest && !playback->call("hello")["offlineTest"].toBool()) {
            qCritical("GUI 回归只允许连接隔离的离线服务");
            return 1;
        }
        QJsonObject attachArguments{{"pid", double(application.applicationPid())}};
        if (!startupPackages.isEmpty()) {
            attachArguments["pluginPackages"] = startupPackages;
        }
#ifdef Q_OS_LINUX
        // 带上本次已经解析出的后端：后台服务据此判断在跑的界面进程是否还符合当前配置。
        attachArguments["backend"] = RhineGraphics::activeBackend();
#endif
        const auto attached = playback->call("attach", attachArguments);
        if (!playback->error().isEmpty()) {
            qCritical().noquote() << playback->error();
            return 1;
        }
        if (attached["existing"].toBool()) {
#ifdef Q_OS_LINUX
            // 这两条分支都只让本进程退出；不打日志的话，"点了没有窗口"与启动失败无法区分。
            if (attached["restarted"].toBool()) {
                qInfo().noquote() << "图形后端已变更，后台服务正在按新配置重建界面进程。";
            } else {
                qInfo().noquote() << "已有界面进程在运行，本次启动只激活该窗口（后端"
                                  << RhineGraphics::activeBackend() << "）。";
            }
#endif
            return 0;
        }
#ifdef Q_OS_WIN
        playback->enableRecovery(root, attachArguments,
                                 playbackGuiTest ? args.value(args.indexOf("--playback-gui-test") + 1)
                                                 : QString());
#endif
        QObject::connect(
            playback.get(), &PlaybackConnection::pluginPackageOpened, &pluginFileOpenRequests,
            [&pluginFileOpenRequests](const QString &path) {
                pluginFileOpenRequests.enqueue(QUrl::fromLocalFile(path));
            }, Qt::QueuedConnection);
        // 服务在界面连接断开时自行停止，退出流程里不再发送可能阻塞的同步命令。
        QObject::connect(playback.get(), &PlaybackConnection::quitRequested, &application,
                         &QCoreApplication::quit, Qt::QueuedConnection);
#ifdef Q_OS_LINUX
        // 图形后端切换后由服务要求重建界面。挂在 application 上而不是某个窗口对象上：
        // 呈现层路径和直接 QML 路径都要能退出，只挂 PlaybackSessionWindow 会漏掉后者。
        QObject::connect(
            playback.get(), &PlaybackConnection::restartRequested, &application,
            [] { QCoreApplication::quit(); }, Qt::QueuedConnection);
#endif
    } else {
        for (const auto &path : startupPackages) {
            pluginFileOpenRequests.enqueue(QUrl::fromLocalFile(path.toString()));
        }
    }
#endif
    std::optional<RenderCacheStorage> renderCache;
    if (!offline) {
        renderCache.emplace();
    }
    auto backend = std::make_unique<Engine>(root, offline, nullptr, playback.get(),
                                            renderCache ? &*renderCache : nullptr);
#if RHINE_SENTRY
    if (playback) {
        RhineSentry::audioBackend(RhineSentry::AudioBackend::SeparateProcess);
    }
#endif
    const auto acceptPluginFileOpens = [&](QWindow *window) {
        pluginFileOpenRequests.setReceiver(backend.get(), window);
#if !RHINE_MOBILE
        if (playback) {
#ifdef Q_OS_WIN
            QTimer::singleShot(0, playback.get(), &PlaybackConnection::markInterfaceReady);
#else
            QTimer::singleShot(0, playback.get(), [raw = playback.get()] { raw->call("interface.ready"); });
#endif
        }
#endif
    };
    auto profiler = std::make_unique<FrameProfiler>(backend.get(), profilePath);
    QObject::connect(backend.get(), &Engine::performanceRequested, profiler.get(),
                     &FrameProfiler::toggleVisible);
    QObject::connect(profiler.get(), &FrameProfiler::visibleChanged, backend.get(),
                     [engineBackend = backend.get(), panel = profiler.get()] {
        engineBackend->playSurfaceSound(panel->visible());
    });
    backend->start();
    // 内部 debug-mode 偏好驱动采集生命周期；关闭会同时清空已有诊断数据。
    QObject::connect(
        &backend->host, &Host::preferenceChanged, &application,
        [&crashDiagnostics, &application, host = &backend->host](const QString &key, const QString &value) {
#if RHINE_SENTRY
            if (key == QLatin1String(RhineSentry::ConsentKey) &&
                value == QLatin1String(RhineSentry::DisabledPreference)) {
                RhineSentry::revoke();
                return;
            }
            if (key == "vsync" || key == "supersample" || key == "render-scale" || key == "aa-mode" ||
                key == "msaa" || key == "fg") {
                // HUD 在偏好通知后还可能写入生效的配置，等本次动作结束再取值。
                QMetaObject::invokeMethod(&application, [] {
                    RhineSentry::renderSettings(RhineGraphics::activeBackend());
                }, Qt::QueuedConnection);
            }
#endif
            if (key != QLatin1String("debug-mode")) {
                return;
            }
            if (value == QLatin1String("on")) {
#if RHINE_SENTRY
                if (RhineSentry::ownsCrashHandler()) {
                    return;
                }
#endif
                // 启动失败时回写关闭，避免界面显示已开启但实际没有采集。
                if (!crashDiagnostics.start(application)) {
                    host->setPreference(QStringLiteral("debug-mode"), QStringLiteral("off"));
                }
            } else {
                crashDiagnostics.stop();
            }
        });
    // 声明顺序决定析构顺序：QML 引擎必须晚于业务引擎，才能先销毁 QML 对象。
    QQmlApplicationEngine engine;
    qmlRegisterType<RhiScene>("Rhine.Native", 1, 0, "RhiScene");
    qmlRegisterType<Hud>("Rhine.Native", 1, 0, "Hud");
    qmlRegisterType<LyricsBackdrop>("Rhine.Native", 1, 0, "LyricsBackdrop");
    qmlRegisterUncreatableType<Engine>("Rhine.Native", 1, 0, "Engine", "Provided by application");
    // 无边框
    if (qEnvironmentVariableIntValue("RHINE_FRAMELESS_PREVIEW") == 1) {
        engine.setInitialProperties({{"windowsFrameless", true}});
    }
#ifdef Q_OS_WIN
    // 创建窗口时先保持隐藏，配置管线缓存后再显示，避免首次渲染写到系统缓存。
    engine.setInitialProperties({{"visible", false}, {"windowsFrameless", true}});
#endif
    const auto fontId = QFontDatabase::addApplicationFont(root + "/RhineMiSans-regular.otf");
    const auto families = QFontDatabase::applicationFontFamilies(fontId);
    engine.rootContext()->setContextProperty("rhineFontFamily",
                                             families.isEmpty() ? QString("sans-serif") : families.first());
    engine.rootContext()->setContextProperty("rhine", backend.get());
    engine.rootContext()->setContextProperty("profiler", profiler.get());
#if !RHINE_MOBILE
    MvController mv(&backend->host, &backend->app->music.player);
    engine.rootContext()->setContextProperty("rhineMv", &mv);
    QObject::connect(backend.get(), &Engine::mvRequested, &mv, &MvController::openWindow);
    std::unique_ptr<QObject> mvWindow;
    std::unique_ptr<QObject> mvWallpaper;
    const auto initializeMvWindows = [&] {
        if (offline) {
            return;
        }
        QQmlComponent component(&engine, QUrl(QStringLiteral("qrc:/qt/qml/RhineMusic/MvWindow.qml")));
        mvWindow.reset(component.create());
        if (auto window = qobject_cast<QWindow *>(mvWindow.get())) {
            QQmlEngine::setObjectOwnership(window, QQmlEngine::CppOwnership);
            mv.setWindow(window);
            QObject::connect(window, &QWindow::visibleChanged, backend.get(), &Engine::playSurfaceSound);
        } else {
            qWarning() << "MV window:" << component.errors();
        }
        if (mv.wallpaperSupported()) {
            QQmlComponent wallpaperComponent(&engine,
                                             QUrl(QStringLiteral("qrc:/qt/qml/RhineMusic/MvWallpaper.qml")));
            mvWallpaper.reset(wallpaperComponent.create());
            if (auto window = qobject_cast<QWindow *>(mvWallpaper.get())) {
                QQmlEngine::setObjectOwnership(window, QQmlEngine::CppOwnership);
                mv.setWallpaperWindow(window);
            } else {
                qWarning() << "MV wallpaper:" << wallpaperComponent.errors();
                mv.setWallpaper(false);
            }
        }
    };
#endif
    if (!offline && RHINE_RELEASE_BUILD) {
        QTimer::singleShot(8000, backend.get(), [raw = backend.get()] {
            if (raw->host.preference("auto-update") != "off") {
                raw->host.updater.check();
            }
        });
    }

    QObject::connect(
        &engine, &QQmlApplicationEngine::objectCreationFailed, &application,
        [] { QCoreApplication::exit(1); }, Qt::QueuedConnection);
    // Apple Metal 使用默认 QQuickWindow；桌面 Vulkan 复用受控呈现。插值能力独立于呈现路径。
    // RHINE_FG_LAYER=off 可强制使用 Qt Quick 默认窗口；启动失败同样回退。
    const bool fgLayerDisabled =
        qEnvironmentVariable("RHINE_FG_LAYER").compare("off", Qt::CaseInsensitive) == 0;
    // 离屏与最小平台没有原生窗口系统，呈现层无法创建交换链；必须直接走 Qt Quick 默认路径。
    // 否则无显示环境（CI、--playback-gui-test）会在接管 Metal 窗口时崩溃。
#ifndef Q_OS_IOS
    const auto platformName = QGuiApplication::platformName();
    const bool hasNativeWindowSystem =
        platformName != QStringLiteral("offscreen") && platformName != QStringLiteral("minimal");
#endif
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN)
    // 悬浮歌词只在有原生窗口系统的桌面路径创建；窗口本身延迟到首次开启。
    std::unique_ptr<DesktopLyricsSettings> desktopLyricsSettings;
    std::unique_ptr<DesktopLyricsController> desktopLyricsController;
    if (!test && !playbackGuiTest && !args.contains("--capture") && hasNativeWindowSystem) {
        desktopLyricsSettings = std::make_unique<DesktopLyricsSettings>(&backend->host);
        desktopLyricsController =
            std::make_unique<DesktopLyricsController>(backend.get(), desktopLyricsSettings.get());
    }
#endif
#ifdef Q_OS_LINUX
    // 插帧关闭时不接管呈现层（RHINE_FG_LAYER=on 可强制接管做对照）。
    // 依据：呈现层在 fg=off 时只是每帧重渲重上屏，把两层离屏录制、合成与 present
    // 全压在 GUI 线程上，反而挤掉引擎节拍（实测内容帧低约 35%）。
    // 代价：切换插帧从此需要重启才生效。
    const bool fgForced = qEnvironmentVariable("RHINE_FG_LAYER").compare("on", Qt::CaseInsensitive) == 0;
    // 即使启动时超采样暂时屏蔽插帧，仍按请求准备呈现层，降回原生倍率时才能热恢复。
    const bool interpolationWanted = fgForced || RhineFg::parseBool(qgetenv("RHINE_FG"), false);
#endif
    const bool fgCandidate =
#if defined(Q_OS_DARWIN)
        // macOS 的 MetalFX 补帧在普通 QQuickWindow 内完成。
        false;
#else
        !test && !args.contains("--capture") && !fgLayerDisabled && hasNativeWindowSystem &&
#ifdef Q_OS_LINUX
        interpolationWanted &&
#endif
        PresentationShell::supportsBackend(RhineGraphics::activeBackend());
#endif
#ifdef Q_OS_WIN
    // 呈现层启动会显示窗口并处理原生消息，必须提前接收 Explorer 的任务栏就绪通知。
    WindowsTaskbar taskbar(backend.get());
    const bool rememberWindowSize = !test && !playbackGuiTest && !args.contains("--capture") &&
                                    hasNativeWindowSystem;
#endif
    QSize startupWindowSize(1280, 720);
    std::optional<QPoint> startupPosition;
#ifdef Q_OS_WIN
    if (rememberWindowSize) {
        const auto placement = WindowsWindowSize::restore(startupWindowSize);
        startupWindowSize = placement.size;
        startupPosition = placement.position;
    }
#endif
    // 排障：接管与否只看这一行。之前出现过"设了 RHINE_FG_LAYER=on 才接管"的怪现象，
    // 把每个输入的实测值打出来，比逐条读代码猜快得多。
    qWarning().noquote() << "FG gate: candidate" << fgCandidate << "layerDisabled" << fgLayerDisabled
                         << "test" << test << "backend" << RhineGraphics::activeBackend() << "compiledIn"
                         << PresentationShell::compiledIn();
    if (fgCandidate) {
        // FG 路径从不调用 QQmlApplicationEngine::load()（Main.qml 不加载，两个离屏层
        // 都是手工用 QQuickRenderControl 建的），而"QML 里的 Qt.quit() 真能退出进程"
        // 正是 load() 内部接的那根线。少了它，Overlay.qml 的 Ctrl+Q 会打出
        // "Signal QQmlEngine::quit() emitted, but no receivers connected to handle it."
        // 然后什么都不发生——快捷键看着触发了，进程却不退。
        auto shell = std::make_unique<PresentationShell>(engine, *backend, RhineGraphics::activeBackend());
        // 退出顺序有讲究：先拆呈现层（VkSwapchainKHR / VkSurfaceKHR），再让事件循环退出。
        // 反过来的话窗口先被关闭，驱动 WSI 会对已销毁的 wl_surface 做 roundtrip，
        // 退出时 SIGABRT/SIGSEGV（实测两条都复现过）。Win32 的 HWND、X11 的 Window
        // 是同一类问题，所以这条顺序修在公共路径，不进平台分支。
        QObject::connect(&engine, &QQmlEngine::quit, shell.get(), &PresentationShell::requestQuit);
        if (shell->start(startupWindowSize, startupPosition) && shell->run() == 0) {
#ifdef Q_OS_IOS
            configureIOSWindow(shell->window(), backend.get());
            // 自检在 UIKit 完成启动后运行；排队回退，确保退出呈现回调后才释放 GPU 资源。
            QObject::connect(
                shell.get(), &PresentationShell::startupFailed, &application,
                [&, raw = shell.get()] {
                    const auto error = raw->lastError();
                    qWarning().noquote() << "FG: 呈现层启动失败，回退默认路径：" << error;
                    raw->shutdown();
                    raw->window()->hide();
                    RhineFg::publishInactive(error);
                    engine.loadFromModule("RhineMusic", "Main");
                    if (engine.rootObjects().isEmpty()) {
                        application.exit(1);
                        return;
                    }
                    auto *fallbackWindow = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
                    backend->setWindow(fallbackWindow);
                    fallbackWindow->installEventFilter(backend.get());
                    configureIOSWindow(fallbackWindow, backend.get());
                    profiler->attach(fallbackWindow);
                    QObject::connect(
                        fallbackWindow, &QQuickWindow::sceneGraphInvalidated, backend.get(),
                        [raw = backend.get()] { raw->recordResourceRelease(); }, Qt::DirectConnection);
                },
                Qt::QueuedConnection);
#endif
#if !RHINE_MOBILE
            if (playbackGuiTest) {
                qInfo("PLAYBACK_GUI_READY");
                if (args.contains("--playback-test-quit")) {
                    QTimer::singleShot(700, &application, &QCoreApplication::quit);
                } else if (args.contains("--playback-test-close")) {
                    // 真实窗口关闭路径：验证关窗即退出，并由服务断连检测回收音频进程。
                    auto *target = shell->window();
                    QTimer::singleShot(700, target, [target] {
                        qInfo("PLAYBACK_GUI_CLOSE_REQUESTED");
                        target->close();
                    });
                }
            }
            if (playback) {
                QObject::connect(
                    playback.get(), &PlaybackConnection::activateRequested, shell->window(),
                    [window = shell->window()] { activateWindow(window); }, Qt::QueuedConnection);
            }
#endif
            // FG 使用独立的 QWindow，也必须保留任务栏控制和关闭后驻留托盘的行为。
#ifdef Q_OS_WIN
            taskbar.bindWindow(shell->window());
            if (rememberWindowSize) {
                WindowsWindowSize::track(shell->window());
            }
#endif
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN) || defined(Q_OS_LINUX)
            std::unique_ptr<DesktopTray> tray;
            tray = std::make_unique<DesktopTray>(shell->window(), backend.get(), &application);
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN)
            if (tray && desktopLyricsSettings) {
                tray->attachDesktopLyrics(desktopLyricsSettings.get());
            }
#endif
#endif
            QObject::connect(&application, &QCoreApplication::aboutToQuit, shell.get(),
                             [raw = shell.get()] { raw->shutdown(); });
#if !RHINE_MOBILE
            // Establish the primary presentation window before an enabled MV can show.
            QTimer::singleShot(0, &engine, initializeMvWindows);
#endif
            acceptPluginFileOpens(shell->window());
#if RHINE_SENTRY
            RhineSentry::startup(sentryStartup.elapsed());
#endif
            return application.exec();
        }
        qWarning().noquote() << "FG: 呈现层启动失败，回退默认路径：" << shell->lastError();
        RhineFg::publishInactive(shell->lastError());
    }
    engine.loadFromModule("RhineMusic", "Main");
    if (engine.rootObjects().isEmpty()) {
        return 1;
    }
    auto window = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
    CrashDiagnostics::attach(window);
    QQuickGraphicsConfiguration graphics;
#ifdef Q_OS_WIN
    graphics.setAutomaticPipelineCache(false);
    const auto pipelineCache = AppStorage::cacheDirectory() + "/shaders/pipeline.cache";
    if (QFileInfo::exists(pipelineCache)) {
        graphics.setPipelineCacheLoadFile(pipelineCache);
    }
    graphics.setPipelineCacheSaveFile(pipelineCache);
#endif
    // 让 Qt Quick 的 RHI 开启时间戳查询；渲染器在每帧结束时读取
    // lastCompletedGpuTime() 并发布到性能面板。后端不支持时该值保持为空。
    graphics.setTimestamps(true);
    // 登记"已经请求过时间戳"：渲染器据此把"支持但没请求"和"请求了但没样本"分开报。
    // 这里和 VulkanPresentationBackend 各登记一次，因为存在只走其中一条路径的启动方式。
    RhineRender::requestTimestamps();
    window->setGraphicsConfiguration(graphics);
#if !RHINE_MOBILE
    // A saved MV preference must not make the auxiliary window the first rendered window.
    // frameSwapped comes from the render thread; create QML windows on the GUI thread afterwards.
    QObject::connect(window, &QQuickWindow::frameSwapped, &engine, initializeMvWindows,
                     Qt::ConnectionType(Qt::QueuedConnection | Qt::SingleShotConnection));
#endif
#ifdef Q_OS_WIN
    taskbar.bindWindow(window);
    if (rememberWindowSize) {
        if (startupPosition) {
            window->setPosition(*startupPosition);
        }
        window->resize(startupWindowSize);
    }
    window->show();
    if (rememberWindowSize) {
        WindowsWindowSize::track(window);
    }
    // 无边框主窗口创建后补一次 DWM 圆角请求
    applyWindowsRoundedCorners(window);
#endif
    backend->setWindow(window);
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN) || defined(Q_OS_LINUX)
    std::unique_ptr<DesktopTray> tray;
    tray = std::make_unique<DesktopTray>(window, backend.get(), &application);
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN)
    if (tray && desktopLyricsSettings) {
        tray->attachDesktopLyrics(desktopLyricsSettings.get());
    }
#endif
#endif
#ifdef Q_OS_IOS
    configureIOSWindow(window, backend.get());
#endif
    window->installEventFilter(backend.get());
    profiler->attach(window);
#if !RHINE_MOBILE
    if (playbackGuiTest) {
        qInfo("PLAYBACK_GUI_READY");
        if (args.contains("--playback-test-quit")) {
            QTimer::singleShot(700, &application, &QCoreApplication::quit);
        } else if (args.contains("--playback-test-close")) {
            QTimer::singleShot(700, window, [window] {
                qInfo("PLAYBACK_GUI_CLOSE_REQUESTED");
                window->close();
            });
        }
    }
    if (playback) {
        QObject::connect(
            playback.get(), &PlaybackConnection::activateRequested, window,
            [window] { activateWindow(window); }, Qt::QueuedConnection);
    }
#endif
#ifndef Q_OS_IOS
    // 短暂切换窗口继续复用 GPU；隐藏或最小化超过两秒才释放图形设备和可重建缓存。
    auto backgroundRelease = new QTimer(window);
    backgroundRelease->setSingleShot(true);
    backgroundRelease->setInterval(2000);
    QObject::connect(backgroundRelease, &QTimer::timeout, window, [raw = backend.get(), window] {
        if (window->isVisible() && window->visibility() != QWindow::Minimized) {
            return;
        }
        raw->trimMemory();
        window->setPersistentSceneGraph(false);
        window->setPersistentGraphics(false);
        window->releaseResources();
    });
    QObject::connect(window, &QWindow::visibilityChanged, window,
                     [window, backgroundRelease](QWindow::Visibility visibility) {
                         if (visibility == QWindow::Hidden || visibility == QWindow::Minimized) {
                             backgroundRelease->start();
                         } else {
                             backgroundRelease->stop();
                             window->setPersistentSceneGraph(true);
                             window->setPersistentGraphics(true);
                         }
                     });
#endif
    QObject::connect(
        window, &QQuickWindow::sceneGraphInvalidated, backend.get(),
        [raw = backend.get()] { raw->recordResourceRelease(); }, Qt::DirectConnection);
    if (args.contains("--capture")) {
        const auto index = args.indexOf("--capture");
        const auto path = args.value(index + 1);
        // 第三个参数可选场景模式（archive / detail），便于直接验证某个状态的渲染输出。
        const auto captureMode = args.value(index + 2);
        if (path.isEmpty()) {
            return 1;
        }
        auto poll = new QTimer(backend.get());
        poll->setInterval(200);
#ifdef Q_OS_LINUX
        auto reviewed = std::make_shared<bool>(false);
#else
        bool *reviewed = new bool(false);
#endif
        QObject::connect(poll, &QTimer::timeout, backend.get(), [&, path, captureMode, poll, reviewed] {
            if (!backend->ready()) {
                return;
            }
            if (!*reviewed) {
                *reviewed = true;
                backend->scene.review(captureMode.isEmpty() || captureMode.startsWith("--")
                                          ? QStringLiteral("archive")
                                          : captureMode);
                return;
            }
            backend->step(50);
            if (backend->frame().isEmpty()) {
                return;
            }
            poll->stop();
#ifndef Q_OS_LINUX
            delete reviewed;
#endif
            backend->snapshot(path);
            auto window = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
            if (window) {
                window->grabWindow().save(path + "/qt-window.png");
            }
            application.quit();
        });
        poll->start();
    }
    acceptPluginFileOpens(window);
#if RHINE_SENTRY
    RhineSentry::startup(sentryStartup.elapsed());
#endif
    return application.exec();
}
