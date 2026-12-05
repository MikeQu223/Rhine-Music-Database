#include "SettingsSchema.h"
#include "GraphicsBackend.h"
#include "Host.h"
#include "MusicLibrary.h"
#include "MusicPlayer.h"
#include "PlatformFeatures.h"
#include "ProviderRegistry.h"
#if RHINE_SENTRY
#include "SentryTelemetry.h"
#endif
#include "render/RenderModePolicy.h"
#include "fg/FgCapability.h"
#include "fg/FgConfig.h"
#include <QHash>
#include <QSet>
#include <algorithm>
#include <cmath>
#include <iterator>

namespace SettingsSchema {
namespace {
constexpr const char *On = "on";
constexpr const char *Off = "off";

QVector<SettingChoice> onOffChoices() {
    return {{Off, QStringLiteral("关闭")}, {On, QStringLiteral("开启")}};
}

QVector<SettingChoice> themeChoices() {
    return {{"light", QStringLiteral("亮色")},
            {"dark", QStringLiteral("暗色")},
            {"system", QStringLiteral("跟随系统")}};
}

QVector<SettingChoice> motionChoices() {
    return {{"full", QStringLiteral("完整动效")}, {"reduced", QStringLiteral("减少动效")}};
}

QVector<SettingChoice> trayQuitChoices() {
    return {{"quit", QStringLiteral("退出播放器")}, {"tray", QStringLiteral("最小化到托盘")}};
}

QVector<SettingChoice> archiveTrackChoices() {
    return {{"play", QStringLiteral("直接播放")}, {"preview", QStringLiteral("查看下首歌名")},
            {"details", QStringLiteral("展示详情")}};
}

QString archivePreviewDefault(const SettingsContext &) {
    return PlatformFeatures::isIPad() ? QStringLiteral("preview") : QStringLiteral("play");
}

QString archiveEnterDefault(const SettingsContext &) {
    return PlatformFeatures::isIPad() ? QStringLiteral("details") : QStringLiteral("play");
}

QVector<SettingChoice> appendReplaceChoices() {
    return {{"replace", QStringLiteral("替换为所在列表")}, {"append", QStringLiteral("仅添加当前单曲")}};
}

QVector<SettingChoice> alternativeChoices() {
    return {{Off, QStringLiteral("关闭（使用平台默认音质）")},
            {On, QStringLiteral("开启（音质由来源决定）")}};
}

QVector<SettingChoice> fsrChoices() {
    return {{"native", QStringLiteral("原生 AA")},
            {"quality", QStringLiteral("高质量")},
            {"balanced", QStringLiteral("平衡")},
            {"performance", QStringLiteral("性能")},
            {"super", QStringLiteral("超级性能")}};
}

bool alwaysVisible(const SettingsContext &) {
    return true;
}

bool discRotationVisible(const SettingsContext &) {
    return PlatformFeatures::discRotationAvailable();
}

bool textScaleVisible(const SettingsContext &) {
    return PlatformFeatures::textScaleAvailable();
}

bool desktopWindowVisible(const SettingsContext &) {
    return PlatformFeatures::DesktopWindowControls;
}

bool desktopHudVisible(const SettingsContext &) {
    return PlatformFeatures::desktopHudAvailable();
}

bool desktopLyricsVisible(const SettingsContext &) {
    return PlatformFeatures::DesktopLyrics;
}

bool closeVisible(const SettingsContext &) {
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN) || defined(Q_OS_LINUX)
    return true;
#else
    return false;
#endif
}

bool debugModeVisible(const SettingsContext &) {
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN)
    return true;
#else
    return false;
#endif
}

bool debugModeEnabled(const SettingsContext &context) {
#if RHINE_SENTRY
    // 遥测开启时由远端诊断接管，本地调试模式必须保持关闭。
    if (!context.host) {
        return !RhineSentry::enabled();
    }
    const auto consent = context.host->preference(QLatin1String(RhineSentry::ConsentKey));
    return !RhineSentry::preferenceEnabled(consent);
#else
    Q_UNUSED(context)
    return true;
#endif
}

bool qualityVisible(const SettingsContext &context) {
    return context.music && !context.music->isLocal();
}

bool alternativeVisible(const SettingsContext &context) {
    return context.music && !context.music->isLocal() &&
           ProviderRegistry::instance().capability(context.music->provider, "alternativeSource", false);
}

bool officialVisible(const SettingsContext &context) {
    return PlatformFeatures::OfficialPlayback && context.music && !context.music->isLocal();
}

bool vsyncVisible(const SettingsContext &) {
#if defined(Q_OS_DARWIN)
    return false;
#else
    return true;
#endif
}

bool gpuVisible(const SettingsContext &) {
#if defined(Q_OS_LINUX)
    return RhineGraphics::gpuDeviceCount() > 1;
#else
    return false;
#endif
}

bool graphicsEnabled(const SettingsContext &) {
#if defined(Q_OS_DARWIN)
    return false;
#else
    return true;
#endif
}

QString aaMode(const SettingsContext &context) {
    const auto environment = qgetenv("RHINE_AA_MODE");
    return environment.isEmpty() ? (context.host ? context.host->preference("aa-mode") : QString())
                                 : QString::fromUtf8(environment);
}

int renderPercent(const SettingsContext &context) {
    const auto environment = qgetenv("RHINE_RENDER_SCALE");
    const auto raw = environment.isEmpty()
                         ? (context.host ? context.host->preference("render-scale") : QString())
                         : QString::fromUtf8(environment);
    bool valid = false;
    const int value = raw.toInt(&valid);
    return RhineRender::normalizedRenderPercent(valid ? value : 0, 100);
}

int supersample(const SettingsContext &context) {
    const auto environment = qgetenv("RHINE_SUPERSAMPLE");
    const auto raw = environment.isEmpty()
                         ? (context.host ? context.host->preference("supersample") : QString())
                         : QString::fromUtf8(environment);
    bool valid = false;
    const int value = raw.toInt(&valid);
    return RhineRender::normalizedSupersample(valid ? value : 0);
}

bool usesSupersampling(const SettingsContext &context) {
    return RhineRender::supersamplingEnabled(renderPercent(context), supersample(context));
}

QString effectiveAaMode(const SettingsContext &context) {
    return RhineRender::resolveRenderMode(renderPercent(context), supersample(context), aaMode(context),
                                          false)
        .aaMode;
}

bool nonDarwinVisible(const SettingsContext &) {
#if defined(Q_OS_DARWIN)
    return false;
#else
    return true;
#endif
}

bool aaScaleVisible(const SettingsContext &context) {
    return nonDarwinVisible(context) && effectiveAaMode(context) == "ssaa";
}

bool msaaVisible(const SettingsContext &context) {
    return nonDarwinVisible(context) && effectiveAaMode(context) == "msaa";
}

bool fsrVisible(const SettingsContext &context) {
    const auto mode = effectiveAaMode(context);
    return nonDarwinVisible(context) && (mode == "fsr" || mode == "fsr1" || mode == "fsr3");
}

bool aaVisible(const SettingsContext &) {
    return RhineRender::SupportsRenderUpscaling;
}

bool aaEnabled(const SettingsContext &context) {
    if (usesSupersampling(context)) {
        return false;
    }
#if defined(Q_OS_DARWIN)
    return RhineFg::capability().temporalAvailable;
#else
    return true;
#endif
}

bool fgVisible(const SettingsContext &) {
#if defined(Q_OS_DARWIN)
    return RhineRender::SupportsFrameGeneration;
#else
    return false;
#endif
}

bool frameGenerationRequested(const SettingsContext &context) {
#ifdef Q_OS_DARWIN
    const QByteArray environment = qgetenv("RHINE_FG");
    return environment.isEmpty() ? context.host && context.host->preference("fg") == On
                                 : RhineFg::parseBool(environment, false);
#else
    return context.host && context.host->preference("fg") == On;
#endif
}

RhineFg::FrameGenerationUi frameGenerationState(const SettingsContext &context) {
    if (usesSupersampling(context)) {
        return {false, QStringLiteral("超采样模式下关闭")};
    }
    // 排障用的 RHINE_FG 会覆盖偏好；开关标签必须反映真正生效的状态。
    const bool preferenceOn = frameGenerationRequested(context);
    const auto &capability = RhineFg::capability();
    const auto active = RhineGraphics::activeBackend();
    const bool backendCapable = active.isEmpty()
                                    ? context.host && context.host->preference("graphics-backend") != "opengl"
                                    : active == QLatin1String("vulkan")
#ifdef Q_OS_DARWIN
                                          || active == QLatin1String("metal")
#endif
        ;
    return RhineFg::frameGenerationUi(capability.compiledIn, capability.presentLayerActive,
                                      capability.interpolationAvailable, capability.reason, backendCapable,
                                      preferenceOn);
}

bool fgEnabled(const SettingsContext &context) {
    return frameGenerationState(context).clickable;
}

QVector<SettingChoice> qualityChoices(const SettingsContext &context) {
    QVector<SettingChoice> values;
    if (!context.music) {
        return values;
    }
    for (const auto &option : MusicPlayer::qualityOptions(context.music->provider)) {
        values.append({option.first, option.second});
    }
    return values;
}

QString qualityDefault(const SettingsContext &context) {
    const auto values = qualityChoices(context);
    return values.isEmpty() ? QString() : values.last().value;
}

QVector<SettingChoice> graphicsChoices(const SettingsContext &) {
#if defined(Q_OS_DARWIN)
    // macOS 只有 Metal 后端；不再暴露 Vulkan/OpenGL 等无效选项。
    return {{"metal", "Metal"}};
#else
    // Windows 为 Vulkan → Direct3D 12 → OpenGL，Linux 为 Vulkan → OpenGL。
    QVector<SettingChoice> values{{"", QStringLiteral("默认 / 自动探测")}, {"vulkan", "Vulkan"}};
#if defined(Q_OS_WIN) && RHINE_ENABLE_D3D12_BACKEND
    values.append(SettingChoice{"d3d12", "Direct3D 12"});
#endif
    values.append(SettingChoice{"opengl", "OpenGL"});
    return values;
#endif
}

QVector<SettingChoice> gpuChoices(const SettingsContext &) {
    QVector<SettingChoice> values{{"", QStringLiteral("默认")}};
    for (int index = 0; index < RhineGraphics::gpuDeviceCount(); ++index) {
        values.append({QString::number(index), QStringLiteral("显卡 ") + QString::number(index)});
    }
    return values;
}

QVector<SettingChoice> aaChoices(const SettingsContext &) {
#if defined(Q_OS_IOS)
    return {{"off", QStringLiteral("关闭")}};
#elif defined(Q_OS_DARWIN)
    return {{"off", QStringLiteral("关闭")}, {"metalfx", "MetalFX Temporal"}};
#else
    return {{"off", QStringLiteral("关闭")},
            {"fxaa", "FXAA"},
            {"ssaa", "SSAA"},
            {"msaa", "MSAA"},
            {"taa", "TAA"},
            {"fsr", "FSR"}};
#endif
}

bool colorThemeEnabled(const SettingsContext &context) {
    return !context.host || context.host->preference("case-appearance") != "glass";
}

QString themeLabel(const SettingsContext &, const SettingsValue &value) {
    for (const auto &choice : themeChoices()) {
        if (choice.value == value.canonical) {
            return choice.label;
        }
    }
    return value.canonical;
}

QString archiveMaskLabel(const SettingsContext &, const SettingsValue &value) {
    return value.integer == 0 ? QStringLiteral("0 · 关闭") : QString::number(value.integer) + "%";
}

QString renderScaleLabel(const SettingsContext &context, const SettingsValue &value) {
    const int factor = supersample(context);
    if (factor > 1) {
        const auto label = QStringLiteral("%1% · %2×").arg(value.integer).arg(factor);
        return RhineRender::supersamplingEnabled(value.integer, factor) ? label + QStringLiteral(" 超采样")
                                                                        : label;
    }
    if (value.integer == 100) {
        return QStringLiteral("100% · 原生");
    }
    if (value.integer > 100) {
        return QString::number(value.integer) + QStringLiteral("% · 超采样");
    }
    return QString::number(value.integer) + "%";
}

QString percentLabel(const SettingsContext &, const SettingsValue &value) {
    return QString::number(value.integer) + "%";
}

QString msaaLabel(const SettingsContext &, const SettingsValue &value) {
    return QString::number(value.integer) + "x";
}

QString graphicsBackendLabel(const SettingsContext &context) {
#if defined(Q_OS_DARWIN)
    Q_UNUSED(context);
    return QStringLiteral("Metal");
#else
    const auto saved = context.host ? context.host->preference("graphics-backend") : QString();
    static const QHash<QString, QString> names{
        {"vulkan", "Vulkan"}, {"opengl", "OpenGL"}, {"d3d12", "Direct3D 12"}};
    const auto pending = saved.isEmpty() ? QStringLiteral("默认 / 自动探测") : names.value(saved, saved);
    const auto applied = RhineGraphics::activeBackend();
    if (applied.isEmpty()) {
        return pending;
    }
    const auto appliedName = names.value(applied, applied);
    if (saved.isEmpty()) {
        return appliedName + QStringLiteral("（自动）");
    }
    if (applied != saved) {
        return appliedName + QStringLiteral("（下次启动：") + pending + QStringLiteral("）");
    }
    return appliedName;
#endif
}

QString gpuIndexLabel(const SettingsContext &context) {
    const auto saved = context.host ? context.host->preference("gpu-index").trimmed() : QString();
    bool numeric = false;
    const auto index = saved.toInt(&numeric);
    if (numeric && index >= 0 && index < RhineGraphics::gpuDeviceCount()) {
        return QStringLiteral("显卡 ") + QString::number(index);
    }
    if (!saved.isEmpty()) {
        return QStringLiteral("默认（序号 ") + saved + QStringLiteral(" 不存在）");
    }
    if (RhineGraphics::gpuAppliedIndex() >= 0) {
        return QStringLiteral("显卡 ") + QString::number(RhineGraphics::gpuAppliedIndex()) +
               QStringLiteral("（RHINE_GPU_INDEX）");
    }
    return QStringLiteral("默认");
}

QString aaModeLabel(const SettingsContext &context, const SettingsValue &value) {
    if (usesSupersampling(context)) {
        return QStringLiteral("关闭 · 超采样模式");
    }
#if defined(Q_OS_DARWIN)
    if (!aaEnabled(context)) {
        return QStringLiteral("系统或设备不支持");
    }
#endif
    for (const auto &choice : aaChoices(context)) {
        if (choice.value == value.canonical) {
            return choice.label;
        }
    }
    return value.canonical;
}

QString fgLabel(const SettingsContext &context, const SettingsValue &) {
    return frameGenerationState(context).value;
}

QString choiceLabel(const SettingDescriptor &descriptor, const SettingsContext &context,
                    const SettingsValue &value) {
    if (descriptor.label) {
        return descriptor.label(context, value);
    }
    for (const auto &choice : choices(descriptor, context)) {
        if (choice.value == value.canonical) {
            return choice.label;
        }
    }
    return value.canonical;
}

QString descriptorAction(const SettingDescriptor &descriptor) {
    return descriptor.binding.actionPrefix.isEmpty() ? descriptor.binding.action
                                                     : descriptor.binding.actionPrefix;
}

QString defaultFor(const SettingDescriptor &descriptor, const SettingsContext &context,
                   const QString &fallback) {
    if (descriptor.defaultTarget) {
        const auto value = descriptor.defaultTarget(context);
        if (!value.isEmpty()) {
            return value;
        }
    }
    return descriptor.defaultValue.isEmpty() ? fallback : descriptor.defaultValue;
}

QString nearestStep(const QVector<int> &steps, int value) {
    if (steps.isEmpty()) {
        return QString::number(value);
    }
    auto nearest = steps.first();
    for (const auto step : steps) {
        if (std::abs(step - value) < std::abs(nearest - value)) {
            nearest = step;
        }
    }
    return QString::number(nearest);
}
}

const QVector<SettingDescriptor> &descriptors() {
    static const QVector<SettingDescriptor> values = [] {
        QVector<SettingDescriptor> list;
        auto add = [&list](SettingDescriptor descriptor) { list.append(std::move(descriptor)); };

        add({.id = "window",
             .section = SectionId::Preferences,
             .kind = SettingKind::Action,
             .binding = {.kind = BindingKind::Action, .action = "window:fullscreen"},
             .storage = StorageType::None,
             .order = 120,
             .titleEn = "WINDOW",
             .titleZh = "窗口显示",
             .actionLabel = "切换全屏 / F11",
             .visible = desktopWindowVisible});
        add({.id = "archive-tutorial",
             .section = SectionId::Preferences,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "archive-tutorial",
                         .actionPrefix = "setting:archive-tutorial:"},
             .storage = StorageType::OnOff,
             .order = 118,
             .titleEn = "ARCHIVE TUTORIAL",
             .titleZh = "新手教程",
             .defaultValue = On,
             .choices = {{On, "显示"}, {Off, "隐藏"}},
             .visible = desktopHudVisible});
        add({.id = "close-behavior",
             .section = SectionId::Preferences,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "close-behavior",
                         .action = "close-behavior",
                         .actionPrefix = "setting:close-behavior:"},
             .storage = StorageType::TrayQuit,
             .order = 130,
             .titleEn = "CLOSE WINDOW",
             .titleZh = "点击关闭窗口",
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN) || defined(Q_OS_LINUX)
             .defaultValue = "tray",
#else
             .defaultValue = "quit",
#endif
             .choices = trayQuitChoices(),
             .visible = closeVisible});
        add({.id = "theme",
             .section = SectionId::Preferences,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::HudState, .action = "theme", .actionPrefix = "setting:theme:"},
             .storage = StorageType::Theme,
             .order = 100,
             .titleEn = "COLOR THEME",
             .titleZh = "界面配色",
             .defaultValue = "system",
             .choices = themeChoices(),
             .enabled = colorThemeEnabled,
             .label = themeLabel});
        add({.id = "case-appearance",
             .section = SectionId::Preferences,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "case-appearance",
                         .actionPrefix = "setting:case-appearance:"},
             .storage = StorageType::Enum,
             .order = 103,
             .titleEn = "THEME",
             .titleZh = "主题",
             .defaultValue = "classic",
             .choices = {{"classic", "莱茵"}, {"glass", "透明"}}});
        add({.id = "text-scale",
             .section = SectionId::Preferences,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "text-scale",
                         .actionPrefix = "setting:text-scale:"},
             .storage = StorageType::Enum,
             .order = 105,
             .titleEn = "TEXT SCALE",
             .titleZh = "文本缩放",
             .defaultValue = "100",
             .choices = {{"100", "100%"}, {"110", "110%"}, {"120", "120%"}, {"130", "130%"}},
             .visible = textScaleVisible});
        add({.id = "play-button-style",
             .section = SectionId::Preferences,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "play-button-style",
                         .actionPrefix = "setting:play-button-style:"},
             .storage = StorageType::Enum,
             .order = 115,
             .titleEn = "PLAY BUTTON",
             .titleZh = "播放键样式",
             .defaultValue = "plain",
             .choices = {{"boxed", QStringLiteral("方块")}, {"plain", QStringLiteral("无方块")}}});
        if constexpr (PlatformFeatures::InterfaceSounds) {
            add({.id = "ui-sounds",
                 .section = SectionId::Preferences,
                 .kind = SettingKind::Choice,
                 .binding = {.kind = BindingKind::Preference,
                             .preferenceKey = "ui-sounds",
                             .actionPrefix = "setting:ui-sounds:"},
                 .storage = StorageType::OnOff,
                 .order = 117,
                 .titleEn = "INTERFACE SOUNDS",
                 .titleZh = "界面音效",
                 .description = "在音乐未播放时，为资料库唱片切换提供反馈。",
                 .showDescription = true,
                 .defaultValue = On,
                 .choices = onOffChoices()});
        }
        add({.id = "motion",
             .section = SectionId::Rendering,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::HudState,
                         .action = "motion",
                         .actionPrefix = "setting:motion:"},
             .storage = StorageType::ReducedFull,
             .order = 200,
             .titleEn = "REDUCED MOTION",
             .titleZh = "动态效果",
             .defaultValue = "full",
             .choices = motionChoices()});
        add({.id = "startup-animation",
             .section = SectionId::Preferences,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::HudState,
                         .action = "startup-animation",
                         .actionPrefix = "setting:startup-animation:"},
             .storage = StorageType::OnOff,
             .order = 140,
             .titleEn = "STARTUP ANIMATION",
             .titleZh = "初始化动画",
             .defaultValue = Off,
             .choices = onOffChoices()});
        add({.id = "replay",
             .section = SectionId::Preferences,
             .kind = SettingKind::Action,
             .binding = {.kind = BindingKind::Action, .action = "replay"},
             .storage = StorageType::None,
             .order = 150,
             .titleEn = "INITIALIZATION",
             .titleZh = "手动显示初始化页面",
             .actionLabel = "Reinitialize"});
        add({.id = "mv-auto",
             .section = SectionId::Audio,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "mv-auto",
                         .action = "mv-auto",
                         .actionPrefix = "setting:mv-auto:"},
             .storage = StorageType::OnOff,
             .order = 130,
             .titleEn = "MUSIC VIDEO",
             .titleZh = "自动播放关联 MV",
             .description = "静音跟随音乐，支持独立窗口、全屏与透明度；Windows 可设为桌面壁纸。",
             .defaultValue = Off,
             .choices = onOffChoices(),
             .visible = desktopWindowVisible});
#ifdef Q_OS_WIN
        add({.id = "audio-exclusive",
             .section = SectionId::Audio,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "audio-exclusive",
                         .action = "audio-exclusive",
                         .actionPrefix = "setting:audio-exclusive:"},
             .storage = StorageType::OnOff,
             .order = 140,
             .titleEn = "EXCLUSIVE AUDIO",
             .titleZh = "音频独占输出",
             .description = "独占系统默认音频设备，其他应用可能无法发声；设备不允许独占时请关闭此选项。",
             .restartHint = QStringLiteral("下一次播放生效"),
             .defaultValue = Off,
             .choices = onOffChoices()});
#endif
        add({.id = "quality",
             .section = SectionId::Audio,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Player, .action = "quality", .actionPrefix = "quality:set:"},
             .storage = StorageType::PlayerQuality,
             .order = 100,
             .titleEn = "AUDIO QUALITY",
             .titleZh = "音质",
             .defaultTarget = qualityDefault,
             .choicesFor = qualityChoices,
             .visible = qualityVisible});
#if !defined(Q_OS_MACOS) && !defined(Q_OS_IOS)
        add({.id = "audio-output-policy",
             .section = SectionId::Audio,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "audio-output-policy",
                         .action = "audio-output-policy",
                         .actionPrefix = "setting:audio-output-policy:"},
             .storage = StorageType::Enum,
             .order = 120,
             .titleEn = "AUDIO OUTPUT",
             .titleZh = "输出格式",
             .description = "跟随系统按当前输出设备的混音格式提交，通常转换最少、兼容性最好；保留源格式仅在设"
                            "备直接支持时生效，否则自动回退。",
             .defaultValue = "system",
             .choices = {{"system", QStringLiteral("跟随系统（推荐）")},
                         {"source", QStringLiteral("保留源格式")}}});
#endif
        if constexpr (PlatformFeatures::AutomaticTransition) {
            add({.id = "apple-smart-transition",
                 .section = SectionId::Audio,
                 .kind = SettingKind::Choice,
                 .binding = {.kind = BindingKind::Preference,
                             .preferenceKey = "apple-smart-transition",
                             .action = "apple-smart-transition",
                             .actionPrefix = "setting:apple-smart-transition:"},
                 .storage = StorageType::OnOff,
                 .order = 110,
                 .titleEn = "AUTO TRANSITION",
                 .titleZh = "自动过渡",
                 .description = "根据音乐调性和拍速，在合适的时间点衔接相邻歌曲",
                 .showDescription = true,
                 .defaultValue = On,
                 .choices = onOffChoices()});
        }
        add({.id = "alternative",
             .section = SectionId::Audio,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Player,
                         .action = "alternative",
                         .actionPrefix = "setting:alternative:"},
             .storage = StorageType::PlayerAlternative,
             .order = 150,
             .titleEn = "ALTERNATE SOURCE",
             .titleZh = "替代音源",
             .defaultValue = Off,
             .choices = alternativeChoices(),
             .visible = alternativeVisible});
        add({.id = "official-player",
             .section = SectionId::Preferences,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::External,
                         .action = "music:activate",
                         .actionPrefix = "setting:official-player:"},
             .storage = StorageType::ExternalBool,
             .order = 160,
             .titleEn = "OFFICIAL PLAYER",
             .titleZh = "官方窗口",
             .defaultValue = Off,
             .choices = {{Off, QStringLiteral("尽量保持后台")}, {On, QStringLiteral("播放时显示")}},
             .visible = officialVisible});
        add({.id = "detail-autoplay",
             .section = SectionId::Playback,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "detail-autoplay",
                         .action = "detail-autoplay",
                         .actionPrefix = "setting:detail-autoplay:"},
             .storage = StorageType::OnOff,
             .order = 130,
             .titleEn = "ENTER AUTOPLAY",
             .titleZh = "进入详情自动播放",
             .defaultValue = Off,
             .choices = onOffChoices()});
        add({.id = "skip-detail-on-switch",
             .section = SectionId::Playback,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "skip-detail-on-switch",
                         .action = "skip-detail-on-switch",
                         .actionPrefix = "setting:skip-detail-on-switch:"},
             .storage = StorageType::OnOff,
             .order = 140,
             .titleEn = "KEEP LIST ON SWITCH",
             .titleZh = "切歌不打开详情",
             .description = "播放器切歌时保持在当前列表。",
             .defaultValue = Off,
             .choices = onOffChoices()});
        add({.id = "single-play-mode",
             .section = SectionId::Playback,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "single-play-mode",
                         .action = "single-play-mode",
                         .actionPrefix = "setting:single-play-mode:"},
             .storage = StorageType::AppendReplace,
             .order = 120,
             .titleEn = "PLAYLIST ON PLAY",
             .titleZh = "点击播放单曲",
             .defaultValue = "replace",
             .choices = appendReplaceChoices()});
        add({.id = "archive-disc-action",
             .section = SectionId::Playback,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "archive-disc-action",
                         .actionPrefix = "setting:archive-disc-action:"},
             .storage = StorageType::Enum,
             .order = 121,
             .titleEn = "DISC CLICK",
             .titleZh = "点唱片的操作",
             .defaultValue = "play",
             .defaultTarget = archivePreviewDefault,
             .choices = archiveTrackChoices(),
             .visible = desktopHudVisible});
        add({.id = "archive-enter-action",
             .section = SectionId::Playback,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "archive-enter-action",
                         .actionPrefix = "setting:archive-enter-action:"},
             .storage = StorageType::Enum,
             .order = 122,
             .titleEn = "ENTER KEY ACTION",
             .titleZh = "Enter 键操作",
             .defaultValue = "play",
             .defaultTarget = archiveEnterDefault,
             .choices = {{"details", "打开歌曲详情"}, {"play", "播放歌曲"}},
             .visible = desktopHudVisible});
        add({.id = "archive-track-key-action",
             .section = SectionId::Playback,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "archive-track-key-action",
                         .actionPrefix = "setting:archive-track-key-action:"},
             .storage = StorageType::Enum,
             .order = 123,
             .titleEn = "TRACK ARROW KEYS",
             .titleZh = "上下方向键操作",
             .defaultValue = "preview",
             .choices = archiveTrackChoices(),
             .visible = desktopHudVisible});
        add({.id = "archive-column-key-action",
             .section = SectionId::Playback,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "archive-column-key-action",
                         .actionPrefix = "setting:archive-column-key-action:"},
             .storage = StorageType::Enum,
             .order = 124,
             .titleEn = "ALBUM ARROW KEYS",
             .titleZh = "左右方向键操作",
             .defaultValue = "preview",
             .choices = {{"preview", QStringLiteral("预览专辑")}, {"play", QStringLiteral("直接切换播放")}},
             .visible = desktopHudVisible});
        add({.id = "archive-wheel-action",
             .section = SectionId::Playback,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "archive-wheel-action",
                         .actionPrefix = "setting:archive-wheel-action:"},
             .storage = StorageType::Enum,
             .order = 125,
             .titleEn = "MOUSE WHEEL",
             .titleZh = "鼠标滚轮操作",
             .defaultValue = "play",
             .defaultTarget = archivePreviewDefault,
             .choices = archiveTrackChoices(),
             .visible = desktopHudVisible});
        add({.id = "archive-drag-action",
             .section = SectionId::Playback,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "archive-drag-action",
                         .actionPrefix = "setting:archive-drag-action:"},
             .storage = StorageType::Enum,
             .order = 126,
             .titleEn = "DISC DRAG",
             .titleZh = "拖动唱片的操作",
             .defaultValue = "play",
             .defaultTarget = archivePreviewDefault,
             .choices = archiveTrackChoices(),
             .visible = desktopHudVisible});
        add({.id = "lyrics-font-scale",
             .section = SectionId::Playback,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "lyrics-font-scale",
                         .actionPrefix = "setting:lyrics-font-scale:"},
             .storage = StorageType::Enum,
             .order = 89,
             .titleEn = "LYRIC FONT SIZE",
             .titleZh = "主歌词字号",
             .description = "调整主歌词页正文与翻译的文字大小。",
             .defaultValue = "100",
             .choices = {{"85", "85%"}, {"100", "100%"}, {"115", "115%"}, {"130", "130%"}},
             .visible = desktopHudVisible});
        add({.id = "lyrics-blur",
             .section = SectionId::Playback,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "lyrics-blur",
                         .actionPrefix = "setting:lyrics-blur:"},
             .storage = StorageType::OnOff,
             .order = 90,
             .titleEn = "LYRIC BLUR",
             .titleZh = "模糊后续歌词",
             .description = "跟随播放时弱化后续歌词，手动浏览时显示清晰文本。",
             .defaultValue = On,
             .choices = onOffChoices(),
             .visible = desktopHudVisible});
#if defined(Q_OS_WIN) || defined(Q_OS_MACOS)
        add({.id = "cantonese-spelling",
             .section = SectionId::Playback,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "cantoneseSpelling",
                         .actionPrefix = "setting:cantonese-spelling:"},
             .storage = StorageType::Enum,
             .order = 95,
             .titleEn = "CANTONESE ROMANIZATION",
             .titleZh = "粤语注音拼法",
             .description = "用于主歌词和桌面歌词，例如「你好」可显示为 néih hóu 或 nei⁵ hou²。",
             .defaultValue = "yale",
             .choices = {{"yale", "耶鲁拼音"}, {"jyutping", "粤拼"}}});
#endif
        add({.id = "desktop-lyrics",
             .section = SectionId::Playback,
             .kind = SettingKind::Action,
             .binding = {.kind = BindingKind::Action, .action = "desktop-lyrics:open"},
             .order = 100,
             .titleEn = "DESKTOP LYRICS",
             .titleZh = "桌面歌词",
             .actionLabel = "样式与同步",
             .visible = desktopLyricsVisible});
#ifdef Q_OS_MACOS
        add({.id = "menu-bar-lyrics",
             .section = SectionId::Playback,
             .kind = SettingKind::Action,
             .binding = {.kind = BindingKind::Action, .action = "menu-bar-lyrics:open"},
             .order = 105,
             .titleEn = "MENU BAR LYRICS",
             .titleZh = "菜单栏歌词",
             .actionLabel = "显示与布局"});
#endif
        add({.id = "global-shortcuts-settings",
             .section = SectionId::Playback,
             .kind = SettingKind::Action,
             .binding = {.kind = BindingKind::Action, .action = "shortcuts:open"},
             .order = 110,
             .titleEn = "GLOBAL SHORTCUTS",
             .titleZh = "全局快捷键",
             .description = "自定义后台播放、音量、桌面歌词与主窗口快捷键",
             .showDescription = true,
             .actionLabel = "设置快捷键",
             .visible = [](const SettingsContext &) { return PlatformFeatures::GlobalShortcuts; }});
        add({.id = "archive-shortcuts-settings",
             .section = SectionId::Playback,
             .kind = SettingKind::Action,
             .binding = {.kind = BindingKind::Action, .action = "shortcuts:archive"},
             .order = 111,
             .titleEn = "ARCHIVE SHORTCUTS",
             .titleZh = "资料库快捷键",
             .description = "在资料库中播放选中歌曲、追加到播放队列或设为下一首。",
             .showDescription = true,
             .actionLabel = "设置快捷键",
             .visible = desktopHudVisible});
        add({.id = "debug-mode",
             .section = SectionId::Performance,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "debug-mode",
                         .action = "debug-mode",
                         .actionPrefix = "setting:debug-mode:"},
             .storage = StorageType::OnOff,
             .order = 215,
             .titleEn = "DEBUG MODE",
             .titleZh = "调试模式（原生崩溃诊断）",
             .description = "仅用于排查闪退与卡死；关闭后清空已保存的诊断数据。",
             .restartHint = QStringLiteral("关闭后完全停止底层采集需重启应用"),
             .defaultValue = Off,
             .choices = onOffChoices(),
             .visible = debugModeVisible,
             .enabled = debugModeEnabled});
        add({.id = "archive-mask",
             .section = SectionId::Preferences,
             .kind = SettingKind::Stepper,
             .binding = {.kind = BindingKind::HudState, .actionPrefix = "archive-mask:"},
             .storage = StorageType::HudCachedInt,
             .order = 110,
             .titleEn = "RIGHT MASK",
             .titleZh = "右侧画面遮罩",
             // 出厂默认 0（关闭）：曲库页不压暗右侧画面。
             .defaultValue = "0",
             .minimum = 0,
             .maximum = 100,
             .step = 10,
             .label = archiveMaskLabel});
        add({.id = "graphics-backend",
             .section = SectionId::Rendering,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "graphics-backend",
                         .action = "graphics-backend",
                         .actionPrefix = "setting:graphics-backend:"},
             .storage = StorageType::Enum,
             .order = 100,
#if defined(Q_OS_DARWIN)
             .titleEn = "METAL RENDERER",
             .titleZh = "渲染模式",
#else
             .titleEn = "GRAPHICS BACKEND",
             .titleZh = "图形后端",
             .restartHint = QStringLiteral("重启生效"),
#endif
             .choicesFor = graphicsChoices,
             .enabled = graphicsEnabled,
             .label = [](const SettingsContext &context, const SettingsValue &) {
                 return graphicsBackendLabel(context);
             }});
        add({.id = "gpu-index",
             .section = SectionId::Rendering,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "gpu-index",
                         .actionPrefix = "gpu-index:"},
             .storage = StorageType::Enum,
             .order = 110,
             .titleEn = "GPU",
             .titleZh = "显卡",
             .restartHint = QStringLiteral("重启生效"),
             .choicesFor = gpuChoices,
             .visible = gpuVisible,
             .label = [](const SettingsContext &context, const SettingsValue &) {
                 return gpuIndexLabel(context);
             }});
        add({.id = "vsync",
             .section = SectionId::Rendering,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::HudState, .action = "vsync", .actionPrefix = "setting:vsync:"},
             .storage = StorageType::HudCachedBool,
             .order = 120,
             .titleEn = "V-SYNC",
             .titleZh = "垂直同步",
             .restartHint = QStringLiteral("重启生效"),
             .defaultValue = RhineFg::DefaultVSyncEnabled ? On : Off,
             .choices = onOffChoices(),
             .visible = vsyncVisible});
        add({.id = "render-scale",
             .section = SectionId::Rendering,
             .kind = SettingKind::Stepper,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "render-scale",
                         .actionPrefix = "render-scale:"},
             .storage = StorageType::Integer,
             .order = 130,
             .titleEn = "RENDER SCALE",
             .titleZh = "渲染分辨率",
             .defaultValue = "100",
             .steps = {50, 60, 75, 90, 100, 125, 150, 200},
             .label = renderScaleLabel});
        add({.id = "aa-mode",
             .section = SectionId::Rendering,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "aa-mode",
                         .actionPrefix = "aa-mode:"},
             .storage = StorageType::Enum,
             .order = 140,
#if defined(Q_OS_DARWIN)
             .titleEn = "METALFX",
             .titleZh = "时域抗锯齿与超分辨率",
#else
             .titleEn = "AA & UPSCALING",
             .titleZh = "抗锯齿与超分辨率",
#endif
             .defaultValue = "off",
             .choicesFor = aaChoices,
             .visible = aaVisible,
             .enabled = aaEnabled,
             .label = aaModeLabel});
        add({.id = "aa-scale",
             .section = SectionId::Rendering,
             .kind = SettingKind::Stepper,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "aa-scale",
                         .actionPrefix = "aa-scale:"},
             .storage = StorageType::Integer,
             .order = 150,
             .titleEn = "AA SCALE",
             .titleZh = "抗锯齿倍率",
             .defaultValue = "125",
             .minimum = 100,
             .maximum = 200,
             .step = 25,
             .visible = aaScaleVisible,
             .label = percentLabel});
        add({.id = "msaa",
             .section = SectionId::Rendering,
             .kind = SettingKind::Stepper,
             .binding = {.kind = BindingKind::Preference, .preferenceKey = "msaa", .actionPrefix = "msaa:"},
             .storage = StorageType::Integer,
             .order = 160,
             .titleEn = "MSAA SAMPLES",
             .titleZh = "多重采样倍率",
             .defaultValue = "4",
             .steps = {2, 4, 8},
             .wrap = true,
             .visible = msaaVisible,
             .label = msaaLabel});
        add({.id = "fsr-quality",
             .section = SectionId::Rendering,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "fsr-quality",
                         .actionPrefix = "fsr-quality:"},
             .storage = StorageType::Enum,
             .order = 170,
             .titleEn = "FSR QUALITY",
             .titleZh = "FSR 档位",
             .defaultValue = "native",
             .choices = fsrChoices(),
             .visible = fsrVisible});
        add({.id = "fsr-sharpness",
             .section = SectionId::Rendering,
             .kind = SettingKind::Stepper,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "fsr-sharpness",
                         .actionPrefix = "fsr-sharpness:"},
             .storage = StorageType::Integer,
             .order = 180,
             .titleEn = "FSR SHARPNESS",
             .titleZh = "FSR 锐化",
             .defaultValue = "50",
             .minimum = 0,
             .maximum = 100,
             .step = 10,
             .visible = fsrVisible,
             .label = percentLabel});

        add({.id = "fg",
             .section = SectionId::Rendering,
             .kind = SettingKind::Choice,
             .binding = {.kind = BindingKind::Preference,
                         .preferenceKey = "fg",
                         .action = "fg",
                         .actionPrefix = "setting:fg:"},
             .storage = StorageType::OnOff,
             .order = 190,
             .titleEn = "FRAME GENERATION",
             .titleZh = "帧生成",
             .defaultValue = Off,
             .choices = onOffChoices(),
             .visible = fgVisible,
             .enabled = fgEnabled,
             .label = fgLabel});

        const struct {
            const char *id;
            const char *action;
            const char *label;
        } projects[] = {{"project-home", "music:project-home", "本项目 / Rhine Music Database"},
                        {"project-rhine", "music:project-rhine", "界面原项目 / RhineLabUI"},
                        {"project-lyricsx", "music:project-lyricsx", "歌词参考 / LyricsX"},
                        {"project-lyricskit", "music:project-lyricskit", "格式移植 / LyricsKit"},
                        {"project-lyrimuse", "music:project-lyrimuse", "同步与匹配参考 / Lyrimuse"}};
        for (int index = 0; index < int(std::size(projects)); ++index) {
            const auto &project = projects[index];
            add({.id = project.id,
                 .section = SectionId::Project,
                 .kind = SettingKind::Link,
                 .binding = {.kind = BindingKind::Action, .action = project.action},
                 .storage = StorageType::None,
                 .order = 10 + index,
                 .titleEn = project.label,
                 .titleZh = project.label,
                 .actionLabel = project.label});
        }
        return list;
    }();
    return values;
}

const QVector<SettingsSection> &sections() {
    static const QVector<SettingsSection> values{
        {SectionId::Provider, 1, 10, "PROVIDER ACCESS", "音乐平台", "provider-card", 160, alwaysVisible},
        {SectionId::Audio, 2, 20, "AUDIO", "音频", {}, 0, alwaysVisible},
        {SectionId::Playback, 3, 30, "PLAYBACK", "播放", {}, 0, alwaysVisible},
        {SectionId::Preferences, 4, 40, "TERMINAL PREFERENCES", "终端偏好", {}, 0, alwaysVisible},
        {SectionId::Rendering, 5, 50, "RENDERING SETTINGS", "渲染设置", {}, 0, alwaysVisible},
        {SectionId::Experimental, 6, 60, "EXPERIMENTAL FEATURES", "实验性功能", "experimental", 120,
         discRotationVisible},
        {SectionId::Storage, 7, 70, "STORAGE", "存储与缓存", "storage", 274, alwaysVisible},
#if RHINE_SENTRY && (defined(Q_OS_MACOS) || defined(Q_OS_WIN))
        {SectionId::Performance, 8, 80, "PERFORMANCE", "性能与诊断", "performance", 436, alwaysVisible},
#elif RHINE_SENTRY
        {SectionId::Performance, 8, 80, "PERFORMANCE", "性能与诊断", "performance", 328, alwaysVisible},
#elif defined(Q_OS_MACOS) || defined(Q_OS_WIN)
        {SectionId::Performance, 8, 80, "PERFORMANCE", "性能与诊断", "performance", 220, alwaysVisible},
#else
        {SectionId::Performance, 8, 80, "PERFORMANCE", "性能与诊断", "performance", 120, alwaysVisible},
#endif
        {SectionId::Footer, 9, 90, "CONFIG", "配置管理", "defaults", 84, alwaysVisible},
        {SectionId::Update, 10, 100, "SOFTWARE UPDATE", "软件更新", "update", 220, alwaysVisible},
        {SectionId::Project, 11, 110, "PROJECT", "项目与开源参考", {}, 0, alwaysVisible}};
    return values;
}

const SettingDescriptor *find(const QString &id) {
    for (const auto &descriptor : descriptors()) {
        if (descriptor.id == id) {
            return &descriptor;
        }
    }
    return nullptr;
}

QVector<SettingChoice> choices(const SettingDescriptor &descriptor, const SettingsContext &context) {
    return descriptor.choicesFor ? descriptor.choicesFor(context) : descriptor.choices;
}

QString resolvedDefault(const SettingDescriptor &descriptor, const SettingsContext &context) {
    return defaultFor(descriptor, context, {});
}

QString normalize(const SettingDescriptor &descriptor, const SettingsContext &context, const QString &raw) {
    const auto options = choices(descriptor, context);
    const auto fallback = defaultFor(descriptor, context, {});
    const auto firstChoice = options.isEmpty() ? QString() : options.first().value;
    auto hasChoice = [&options](const QString &value) {
        return std::any_of(options.cbegin(), options.cend(),
                           [&value](const SettingChoice &choice) { return choice.value == value; });
    };

    switch (descriptor.storage) {
    case StorageType::OnOff:
        return raw == On || raw == Off ? raw : (fallback.isEmpty() ? QString(Off) : fallback);
    case StorageType::ReducedFull:
        return raw == "reduced" || raw == "full" ? raw : defaultFor(descriptor, context, "full");
    case StorageType::Theme: {
        const bool valid = raw == "light" || raw == "dark" || raw == "system";
        return valid ? raw : defaultFor(descriptor, context, "system");
    }
    case StorageType::TrayQuit:
        return raw == "tray" || raw == "quit" ? raw : defaultFor(descriptor, context, "quit");
    case StorageType::AppendReplace:
        return raw == "append" || raw == "replace" ? raw : defaultFor(descriptor, context, "replace");
    case StorageType::PlayerQuality: {
        if (hasChoice(raw)) {
            return raw;
        }
        return hasChoice(fallback) ? fallback : firstChoice;
    }
    case StorageType::PlayerAlternative:
    case StorageType::ExternalBool:
    case StorageType::HudCachedBool:
    case StorageType::Capability:
    case StorageType::Updater:
        return raw == On || raw == Off ? raw : (fallback.isEmpty() ? QString(Off) : fallback);
    case StorageType::Integer:
    case StorageType::HudCachedInt: {
        bool ok = false;
        auto value = raw.toInt(&ok);
        if (descriptor.id == "render-scale") {
            return QString::number(RhineRender::normalizedRenderPercent(ok ? value : 0, 100));
        }
        if (!ok) {
            value = fallback.toInt(&ok);
        }
        if (!ok) {
            value = descriptor.minimum;
        }
        // 只接受固定档位的设置取最近档位。
        if (!descriptor.steps.isEmpty()) {
            return nearestStep(descriptor.steps, value);
        }
        value = std::clamp(value, descriptor.minimum, descriptor.maximum);
        return QString::number(value);
    }
    case StorageType::Enum: {
        auto value = raw;
        // 旧版放大档位沿用 130%，其中 125% 在相邻两档之间取较高档。
        if (descriptor.id == "text-scale" &&
            (value == "125" || value == "150" || value == "175" || value == "200")) {
            value = "130";
        }
        if (descriptor.id == "aa-mode" && (value == "fsr1" || value == "fsr3")) {
            value = "fsr";
        }
        if (descriptor.id == "graphics-backend" && value == "d3d11") {
            value.clear();
        }
        if (hasChoice(value)) {
            return value;
        }
        if (hasChoice(fallback)) {
            return fallback;
        }
        return firstChoice;
    }
    case StorageType::None:
        return raw.isEmpty() ? descriptor.defaultValue : raw;
    }
    return raw;
}

SettingsValue read(const SettingDescriptor &descriptor, const SettingsContext &context) {
    SettingsValue value;
    value.type = descriptor.storage;
    switch (descriptor.binding.kind) {
    case BindingKind::Preference:
        if (context.host) {
            value.raw = context.host->preference(descriptor.binding.preferenceKey);
        }
        // 排障用环境变量覆盖偏好时，开关的“当前值”也要跟着它，否则选“关闭”会被判成无变化。
        if (descriptor.id == QLatin1String("aa-mode") && !qEnvironmentVariableIsEmpty("RHINE_AA_MODE")) {
            value.raw = qEnvironmentVariable("RHINE_AA_MODE");
        } else if (descriptor.id == QLatin1String("render-scale") &&
                   !qEnvironmentVariableIsEmpty("RHINE_RENDER_SCALE")) {
            value.raw = qEnvironmentVariable("RHINE_RENDER_SCALE");
        } else if (descriptor.id == QLatin1String("supersample") &&
                   !qEnvironmentVariableIsEmpty("RHINE_SUPERSAMPLE")) {
            value.raw = qEnvironmentVariable("RHINE_SUPERSAMPLE");
        }
#ifdef Q_OS_DARWIN
        if (descriptor.id == QLatin1String("fg") && !qEnvironmentVariableIsEmpty("RHINE_FG")) {
            value.raw = RhineFg::parseBool(qgetenv("RHINE_FG"), false) ? On : Off;
        }
#endif
        break;
    case BindingKind::HudState:
        if (descriptor.storage == StorageType::Theme) {
            value.raw = context.themeMode;
        } else if (descriptor.storage == StorageType::ReducedFull) {
            value.raw = context.reduced ? "reduced" : "full";
        } else if (descriptor.id == "startup-animation") {
            value.raw = context.startupAnimation ? On : Off;
        } else if (descriptor.id == "vsync") {
            value.raw = context.vsync ? On : Off;
        } else if (descriptor.storage == StorageType::HudCachedInt) {
            value.raw = QString::number(context.archiveMaskStrength);
        }
        break;
    case BindingKind::Player:
        if (context.music) {
            if (descriptor.storage == StorageType::PlayerQuality) {
                value.raw = context.music->player.quality;
            } else if (descriptor.storage == StorageType::PlayerAlternative) {
                value.raw = context.music->player.alternative ? On : Off;
            }
        }
        break;
    case BindingKind::External:
        if (context.host) {
            value.raw = context.host->activates() ? On : Off;
        }
        break;
    case BindingKind::Capability:
    case BindingKind::Updater:
        if (context.host) {
            value.raw = context.host->preference(descriptor.binding.preferenceKey);
        }
        break;
    case BindingKind::Action:
    case BindingKind::CustomSection:
        return value;
    }
    value.isDefault = value.raw.isEmpty();
    value.canonical = normalize(descriptor, context, value.raw);
    if ((descriptor.id == "aa-mode" && !RhineRender::SupportsRenderUpscaling) ||
        (descriptor.id == "fg" && !RhineRender::SupportsFrameGeneration) ||
        ((descriptor.id == "aa-mode" || descriptor.id == "fg") && usesSupersampling(context))) {
        value.canonical = Off;
    }
    value.boolean = value.canonical == On || value.canonical == "reduced" || value.canonical == "tray" ||
                    value.canonical == "append";
    bool ok = false;
    value.integer = value.canonical.toInt(&ok);
    value.valid = ok || !value.canonical.isEmpty();
    return value;
}

QString displayLabel(const SettingDescriptor &descriptor, const SettingsContext &context) {
    if (descriptor.kind == SettingKind::Action || descriptor.kind == SettingKind::Link) {
        return descriptor.actionLabel;
    }
    return choiceLabel(descriptor, context, read(descriptor, context));
}

bool visible(const SettingDescriptor &descriptor, const SettingsContext &context) {
    return descriptor.visible ? descriptor.visible(context) : true;
}

bool enabled(const SettingDescriptor &descriptor, const SettingsContext &context) {
    return descriptor.enabled ? descriptor.enabled(context) : true;
}

QString switchTarget(const SettingDescriptor &descriptor, const SettingsContext &context) {
    const auto value = read(descriptor, context);
    const auto options = choices(descriptor, context);
    if (options.size() >= 2) {
        int index = 0;
        for (int choice = 0; choice < options.size(); ++choice) {
            if (options.at(choice).value == value.canonical) {
                index = choice;
                break;
            }
        }
        return options.at((index + 1) % options.size()).value;
    }
    switch (descriptor.storage) {
    case StorageType::ReducedFull:
        return value.canonical == "reduced" ? "full" : "reduced";
    case StorageType::TrayQuit:
        return value.canonical == "tray" ? "quit" : "tray";
    case StorageType::AppendReplace:
        return value.canonical == "append" ? "replace" : "append";
    default:
        return value.canonical == On ? Off : On;
    }
}

QString nextValue(const SettingDescriptor &descriptor, const SettingsContext &context, int direction) {
    const auto value = read(descriptor, context);
    if (descriptor.kind == SettingKind::Choice) {
        const auto options = choices(descriptor, context);
        if (options.isEmpty()) {
            return value.canonical;
        }
        int index = 0;
        for (int choice = 0; choice < options.size(); ++choice) {
            if (options.at(choice).value == value.canonical) {
                index = choice;
                break;
            }
        }
        index = std::clamp(index + direction, 0, int(options.size()) - 1);
        return options.at(index).value;
    }
    if (descriptor.kind == SettingKind::Stepper || descriptor.kind == SettingKind::Slider) {
        if (!descriptor.steps.isEmpty()) {
            const auto first = descriptor.steps.cbegin();
            const auto last = descriptor.steps.cend();
            const auto current = std::lower_bound(first, last, value.integer);
            int index = int(current - first);
            // 自定义渲染比例可能落在两档之间，增加时选上档，减少时选下档。
            if (direction > 0 && current != last && *current != value.integer) {
                --index;
            }
            const auto count = int(descriptor.steps.size());
            index = descriptor.wrap ? (index + direction + count) % count
                                    : std::clamp(index + direction, 0, count - 1);
            return QString::number(descriptor.steps.at(index));
        }
        const auto next = value.integer + direction * std::max(1, descriptor.step);
        return QString::number(std::clamp(next, descriptor.minimum, descriptor.maximum));
    }
    return value.canonical;
}

QStringList validateRegistry() {
    QStringList errors;
    QSet<QString> ids;
    QSet<QString> actions;
    QSet<int> sectionIds;
    for (const auto &section : sections()) {
        if (sectionIds.contains(int(section.id))) {
            errors.append("重复的分区 id: " + QString::number(int(section.id)));
        }
        sectionIds.insert(int(section.id));
        if (section.titleEn.isEmpty() || section.number <= 0) {
            errors.append("分区缺少标题或编号: " + section.titleEn);
        }
    }
    for (const auto &descriptor : descriptors()) {
        const auto prefix = descriptor.id + ": ";
        if (descriptor.id.isEmpty() || ids.contains(descriptor.id)) {
            errors.append("空或重复的 descriptor id: " + descriptor.id);
        }
        ids.insert(descriptor.id);
        if (!sectionIds.contains(int(descriptor.section))) {
            errors.append(prefix + "引用了不存在的分区");
        }
        if (descriptor.titleEn.isEmpty() || descriptor.titleZh.isEmpty()) {
            errors.append(prefix + "缺少标题");
        }
        if (descriptor.binding.kind == BindingKind::Preference &&
            !Host::isPreferenceKey(descriptor.binding.preferenceKey)) {
            errors.append(prefix +
                          "偏好 key 不在 Host::preferenceKeys() 中: " + descriptor.binding.preferenceKey);
        }
        if (descriptor.binding.kind == BindingKind::Action && descriptor.binding.action.isEmpty()) {
            errors.append(prefix + "Action 缺少 action");
        }
        if ((descriptor.kind == SettingKind::Choice || descriptor.kind == SettingKind::Stepper ||
             descriptor.kind == SettingKind::Slider) &&
            descriptorAction(descriptor).isEmpty()) {
            errors.append(prefix + "可编辑控件缺少 action/actionPrefix");
        }
        const auto action = descriptorAction(descriptor);
        if (!action.isEmpty()) {
            if (actions.contains(action)) {
                errors.append(prefix + "重复的 action: " + action);
            }
            actions.insert(action);
        }
        QSet<QString> choiceValues;
        for (const auto &choice : descriptor.choices) {
            if (choice.value.isEmpty() || choiceValues.contains(choice.value)) {
                errors.append(prefix + "选项值为空或重复: " + choice.value);
            }
            choiceValues.insert(choice.value);
        }
        if (!descriptor.choices.isEmpty() && !descriptor.defaultValue.isEmpty() &&
            !choiceValues.contains(descriptor.defaultValue)) {
            errors.append(prefix + "默认值不在静态选项中: " + descriptor.defaultValue);
        }
        if (descriptor.minimum > descriptor.maximum) {
            errors.append(prefix + "minimum 大于 maximum");
        }
        if (descriptor.step < 0) {
            errors.append(prefix + "step 为负数");
        }
        if (!descriptor.steps.isEmpty()) {
            auto steps = descriptor.steps;
            if (!std::is_sorted(steps.cbegin(), steps.cend())) {
                errors.append(prefix + "steps 未排序");
            }
            if (!descriptor.defaultValue.isEmpty() &&
                !std::any_of(steps.cbegin(), steps.cend(), [&descriptor](int step) {
                    return QString::number(step) == descriptor.defaultValue;
                })) {
                errors.append(prefix + "默认值不在 steps 中");
            }
        }
    }
    return errors;
}
}
