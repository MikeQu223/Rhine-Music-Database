#include <QtGlobal>
#ifdef Q_OS_DARWIN
#include "render/RenderConfiguration.h"
#endif
// 渲染策略里可以离线判定的那一半（GPU 计时四态、时间戳登记、AA 模式是否需要运动矢量）
// 集中在 header-only 的 Qt/src/render/RenderPolicy.h，渲染器与用例共用同一份实现。
// 这些判断写错不会崩溃，只会让面板/CSV 把"没请求"说成"没样本"、把配置缺口算成驱动延迟，
// 所以只能靠用例拦。本文件只依赖 Qt6::Core：不建 QGuiApplication、不碰 QRhi，三平台 CI
// 都能离线跑。
#include "render/MaterialSlotKey.h"
#include "render/RenderModePolicy.h"
#include "render/RenderPolicy.h"
#include "render/SceneSyncCache.h"
#include "render/FrameGenerationHistory.h"

#include <QString>
#include <cstdio>

namespace {

int g_checks = 0;
int g_failures = 0;

/**
 * 断言：失败时把「断言名 / 期望 / 实际」三样一起写到 stderr。
 *
 * 只打一句"真值表不对"，CI 日志里分不出是四态里的哪一格错了；期望与实际并排才看得懂。
 */
bool check(bool result, const QString &what, const QString &expected, const QString &actual)
{
    ++g_checks;
    if (!result) {
        ++g_failures;
        std::fprintf(stderr, "[FAIL] %s\n       期望: %s\n       实际: %s\n", what.toUtf8().constData(),
                     expected.toUtf8().constData(), actual.toUtf8().constData());
    }
    return result;
}

QString boolText(bool value)
{
    return value ? QStringLiteral("true") : QStringLiteral("false");
}

/// 状态名走真实实现，失败信息里显示的就是面板/CSV 会看到的那个键。
QString statusText(RhineRender::GpuTimingStatus status)
{
    return QString::fromLatin1(RhineRender::gpuTimingStatusName(status));
}

QString quoted(const QString &value)
{
    return QStringLiteral("\"%1\"").arg(value);
}

/** 超采样时保留画质请求，降回原生或更低倍率时恢复。 */
bool renderModePolicy() {
    const auto requestedAa = QStringLiteral("fsr");
    const auto mode = RhineRender::resolveRenderMode(200, 1, requestedAa, true);
    bool ok = check(mode.renderPercent == 200 && mode.supersampling && mode.aaMode == "off" &&
                        !mode.frameGeneration,
                    QStringLiteral("200% 停用 AA 和帧生成"), QStringLiteral("200% off/false"),
                    QStringLiteral("%1% %2/%3").arg(mode.renderPercent).arg(mode.aaMode, boolText(mode.frameGeneration)));
    for (const int percent : {90, 100}) {
        const auto restored = RhineRender::resolveRenderMode(percent, mode.supersample, mode.requestedAaMode,
                                                             mode.requestedFrameGeneration);
        ok &= check(!restored.supersampling && restored.aaMode == requestedAa && restored.frameGeneration,
                    QStringLiteral("降回 %1% 恢复 AA 和帧生成").arg(percent), QStringLiteral("fsr/true"),
                    restored.aaMode + QLatin1Char('/') + boolText(restored.frameGeneration));
    }
    const QSize requestedSize(7680, 4320);
    const auto boundedSize = RhineRender::fitRenderTextureSize(requestedSize, 4096);
    ok &= check(boundedSize == QSize(4096, 2304), QStringLiteral("超出纹理上限时等比缩小"),
                QStringLiteral("4096×2304"),
                QStringLiteral("%1×%2").arg(boundedSize.width()).arg(boundedSize.height()));
    return ok;
}

/**
 * 离屏目标倍率：Android 在设置值之上打 0.9 折扣，其它平台保持原值。
 *
 * 这组数值是"用户看得见的像素"，写错的后果不是崩溃而是画面突然变软/变锐，只有用例拦得住。
 * 注意断言的粒度是像素尺寸而不是倍率：round 之后 100% 在 1920×1080 上就是 1728×972，
 * 单独比 double 会放过取整差异。
 */
bool renderTargetDiscount() {
    const QSize display(1920, 1080);
    const auto native = RhineRender::resolveRenderMode(100, 1, QStringLiteral("off"), false);
    const auto androidNative =
        RhineRender::renderTargetSize(display, native, 1., 1., true, false);
    bool ok = check(androidNative == QSize(1728, 972),
                    QStringLiteral("Android 设定 100% 时离屏目标为 0.9 倍"),
                    QStringLiteral("1728×972"),
                    QStringLiteral("%1×%2").arg(androidNative.width()).arg(androidNative.height()));
    const auto desktopNative = RhineRender::renderTargetSize(display, native, 1., 1., false, false);
    ok &= check(desktopNative == display, QStringLiteral("桌面设定 100% 时离屏目标仍是原生像素"),
                QStringLiteral("1920×1080"),
                QStringLiteral("%1×%2").arg(desktopNative.width()).arg(desktopNative.height()));
    // 折扣是叠加在"设定值"上的常量，不是新的默认值：75% 档在 Android 上应得 67.5% → 1296×729。
    const auto low = RhineRender::resolveRenderMode(75, 1, QStringLiteral("off"), false);
    const auto androidLow = RhineRender::renderTargetSize(display, low, 1., 1., true, false);
    ok &= check(androidLow == QSize(1296, 729),
                QStringLiteral("Android 设定 75% 时再乘 0.9"),
                QStringLiteral("1296×729"),
                QStringLiteral("%1×%2").arg(androidLow.width()).arg(androidLow.height()));
    // 封顶先于折扣：200% 封顶 2× 再乘 0.9 = 1.8×，不能变成 2×（否则折扣被吃掉了）。
    const auto high = RhineRender::resolveRenderMode(200, 1, QStringLiteral("off"), false);
    const auto androidHigh = RhineRender::renderTargetSize(display, high, 1., 1., true, false);
    ok &= check(androidHigh == QSize(3456, 1944),
                QStringLiteral("Android 200% 封顶 2× 之后再打 0.9（1.8 倍）"),
                QStringLiteral("3456×1944"),
                QStringLiteral("%1×%2").arg(androidHigh.width()).arg(androidHigh.height()));
    const auto desktopHigh = RhineRender::renderTargetSize(display, high, 1., 1., false, false);
    ok &= check(desktopHigh == QSize(3840, 2160), QStringLiteral("桌面 200% 保持 2× 封顶"),
                QStringLiteral("3840×2160"),
                QStringLiteral("%1×%2").arg(desktopHigh.width()).arg(desktopHigh.height()));
    // FSR 的除数是"先缩后放大"，与折扣互相独立：performance(2×) 在 Android = 0.5×0.9 = 0.45 倍。
    const auto fsr = RhineRender::resolveRenderMode(100, 1, QStringLiteral("fsr"), false);
    const auto androidFsr = RhineRender::renderTargetSize(display, fsr, 1., 2., true, false);
    ok &= check(androidFsr == QSize(864, 486),
                QStringLiteral("Android FSR performance(除数 2×) 同样吃 0.9 折扣"),
                QStringLiteral("864×486"),
                QStringLiteral("%1×%2").arg(androidFsr.width()).arg(androidFsr.height()));
    ok &= check(RhineRender::renderTargetDiscount(false, false) == 1.0 &&
                    RhineRender::renderTargetDiscount(true, false) == 0.9 &&
                    RhineRender::renderTargetDiscount(true, true) == 0.9 * 0.8 &&
                    RhineRender::renderTargetDiscount(false, true) == 1.0,
                QStringLiteral("折扣函数：桌面 1.0 / Android 横屏 0.9 / Android 竖屏 0.72 / 桌面竖屏 1.0"),
                QStringLiteral("1.0/0.9/0.72/1.0"),
                QStringLiteral("%1/%2/%3/%4")
                    .arg(RhineRender::renderTargetDiscount(false, false))
                    .arg(RhineRender::renderTargetDiscount(true, false))
                    .arg(RhineRender::renderTargetDiscount(true, true))
                    .arg(RhineRender::renderTargetDiscount(false, true)));
    // 竖屏：0.9 与 0.8 叠加而不是二选一。1920×1080 上是 0.72 倍 → 1382×778
    // （1382.4 与 777.6 都按四舍五入）。竖屏窗口本身是 1080×1920，所以再核对一组。
    const auto androidPortrait = RhineRender::renderTargetSize(display, native, 1., 1., true, true);
    ok &= check(androidPortrait == QSize(1382, 778),
                QStringLiteral("Android 竖屏 100% 为 0.72 倍"),
                QStringLiteral("1382×778"),
                QStringLiteral("%1×%2").arg(androidPortrait.width()).arg(androidPortrait.height()));
    const QSize portraitDisplay(1080, 1920);
    const auto portraitWindow = RhineRender::renderTargetSize(portraitDisplay, low, 1., 1., true, true);
    ok &= check(portraitWindow == QSize(583, 1037),
                QStringLiteral("Android 竖屏窗口 75% 档：0.75×0.9×0.8 = 0.54 倍"),
                QStringLiteral("583×1037"),
                QStringLiteral("%1×%2").arg(portraitWindow.width()).arg(portraitWindow.height()));
    // 桌面竖窗口不该被这条折扣碰到：它的窗口比例不是手机竖屏。
    const auto desktopPortrait = RhineRender::renderTargetSize(portraitDisplay, native, 1., 1., false, true);
    ok &= check(desktopPortrait == portraitDisplay,
                QStringLiteral("桌面竖窗口不叠竖屏折扣"),
                QStringLiteral("1080×1920"),
                QStringLiteral("%1×%2").arg(desktopPortrait.width()).arg(desktopPortrait.height()));
    return ok;
}

/**
 * 四态真值表：(能力, 是否请求, 是否有 >0 样本) → 状态。
 *
 * 面板上的 "0.000 ms" 有三种互不相同的含义，混成一种就回答不了"GPU 到底占多少"。
 */
bool timingTruthTable()
{
    using RhineRender::GpuTimingStatus;
    struct Case {
        bool supported;
        bool requested;
        bool hasSample;
        GpuTimingStatus expected;
        const char *why;
    };
    const Case cases[]{
        // 无能力时 hasSample 一概不可信：后端连查询接口都没有，样本只可能是 0 或陈旧值。
        // 判成 NoSample 会让面板显示"等待样本"，而用户永远等不到。
        {false, false, false, GpuTimingStatus::Unsupported, "无能力、没请求、没样本"},
        {false, false, true, GpuTimingStatus::Unsupported, "无能力却收到样本：不可信，仍判 Unsupported"},
        {false, true, false, GpuTimingStatus::Unsupported, "无能力但已请求：仍然 Unsupported"},
        {false, true, true, GpuTimingStatus::Unsupported, "无能力、已请求、有样本：能力优先"},
        // 支持但没请求是配置问题，不是延迟问题：把 Disabled 误判成 NoSample 会让性能报告
        // 把配置缺口写成驱动延迟，排查方向整个跑偏。
        {true, false, false, GpuTimingStatus::Disabled, "支持但没请求：Disabled"},
        {true, false, true, GpuTimingStatus::Disabled, "支持、没请求却有样本：按配置口径仍算 Disabled"},
        {true, true, false, GpuTimingStatus::NoSample, "已请求但这一帧还没有已完成样本"},
        {true, true, true, GpuTimingStatus::Ok, "已请求且有真实样本：数值可以直接引用"},
    };
    bool ok = true;
    for (const auto &item : cases) {
        const auto actual = RhineRender::classifyGpuTiming(item.supported, item.requested, item.hasSample);
        const QString label = QStringLiteral("classifyGpuTiming(supported=%1, requested=%2, "
                                            "hasSample=%3)：%4")
                                  .arg(boolText(item.supported))
                                  .arg(boolText(item.requested))
                                  .arg(boolText(item.hasSample))
                                  .arg(QString::fromUtf8(item.why));
        ok &= check(actual == item.expected, label, statusText(item.expected), statusText(actual));
    }
    // 面板读的是 name(classify(...)) 这条链，两半对不上只会显示成 unknown。
    const auto composed = RhineRender::classifyGpuTiming(true, true, false);
    ok &= check(QString::fromLatin1(RhineRender::gpuTimingStatusName(composed)) == QStringLiteral("noSample"),
                QStringLiteral("name(classify(true, true, false)) 组合链路"), quoted(QStringLiteral("noSample")),
                quoted(statusText(composed)));
    return ok;
}

/// 面板（QML）与 CSV 都按这几个短名逐字匹配，改名或改大小写等于把消费方全打断。
bool timingStatusNames()
{
    using RhineRender::GpuTimingStatus;
    struct Case {
        GpuTimingStatus status;
        const char *expected;
        const char *why;
    };
    const Case cases[]{
        {GpuTimingStatus::Unsupported, "unsupported", "能力不支持"},
        {GpuTimingStatus::Disabled, "disabled", "支持但没请求"},
        {GpuTimingStatus::NoSample, "noSample", "已请求没样本（驼峰，不是 nosample/NoSample）"},
        {GpuTimingStatus::Ok, "ok", "有真实样本"},
    };
    bool ok = true;
    for (const auto &item : cases) {
        const char *actual = RhineRender::gpuTimingStatusName(item.status);
        const QString label = QStringLiteral("gpuTimingStatusName(%1) [%2]")
                                  .arg(QString::fromLatin1(item.expected))
                                  .arg(QString::fromUtf8(item.why));
        ok &= check(actual != nullptr, label + QStringLiteral(" 不能返回 nullptr"),
                    QStringLiteral("非空 C 字符串"), QStringLiteral("nullptr"));
        if (!actual) {
            continue;
        }
        ok &= check(QString::fromLatin1(actual) == QString::fromLatin1(item.expected), label,
                    quoted(QString::fromLatin1(item.expected)), quoted(QString::fromLatin1(actual)));
    }
    return ok;
}

/**
 * AA 模式 → 是否需要运动矢量 MRT（只看配置，不看运行时能力）。
 *
 * 口径写错有两种后果：漏掉 taa/fsr3 会让时域 pass 读到空运动矢量（画面拖影/抖动），
 * 多给 fsr1/fxaa 分配则白占一份全屏附件。
 */
bool motionModeTable()
{
    struct Case {
        const char *mode;
        bool expected;
        const char *why;
    };
    const Case cases[]{
        {"taa", true, "TAA 重投影必须读运动矢量与历史帧"},
        {"fsr", true, "FSR 的时域升采样要运动矢量"},
        {"fsr3", true, "FSR3 同属时域，目标分配必须预留 MRT"},
        {"fsr1", false, "FSR1 是纯空间滤波，要运动矢量只会白分一份附件"},
        {"fxaa", false, "FXAA 单帧处理，不读历史"},
        {"msaa", false, "MSAA 走硬件采样，不需要运动矢量"},
        {"off", false, "关掉 AA 时不该多分配目标"},
        {"", false, "空模式（没配 RHINE_AA_MODE）必须按不需要处理"},
        {"TAA", false, "大小写敏感：真实配置来自小写环境变量，大写不是合法模式"},
        {"FSR3", false, "第二个大小写用例，防止有人顺手给比较加 ignoringCase"},
    };
    bool ok = true;
    for (const auto &item : cases) {
        const QString mode = QString::fromLatin1(item.mode);
        const bool actual = RhineRender::modeNeedsMotion(mode);
        const QString label = QStringLiteral("modeNeedsMotion(%1) [%2]")
                                  .arg(quoted(mode))
                                  .arg(QString::fromUtf8(item.why));
        ok &= check(actual == item.expected, label, boolText(item.expected), boolText(actual));
    }
    return ok;
}

/*
 * 关于 A05 的 ScenePostProcess::motionConfigured()：这里不直接断言，原因写清楚免得被当成漏测。
 *
 * 它已经落地在 Qt/src/render/ScenePostProcess.h，但签名是 non-static const 成员函数；
 * ScenePostProcess 继承 SceneResources、构造必须传 QRhi*，因此离线构造不出来。要为它写用例
 * 就得起 QRhi/QGuiApplication，违背"纯 Qt6::Core、三平台离线可跑"的约束，也会把契约测试
 * 退化成 GPU 环境测试。
 *
 * 它的口径是 modeNeedsMotion(qEnvironmentVariable("RHINE_AA_MODE")) || RhineFg::isEnabled()：
 * 前半段正是上面按真值表覆盖的 modeNeedsMotion()（含 "TAA" 为 false，钉住小写环境变量约定），
 * 后半段 isEnabled() 的开关语义由 qt_fg_capability_regression 覆盖。
 * 若将来把它改成 static 或抽进 RenderPolicy.h 变成纯函数，在这里补一行断言即可。
 */

/**
 * 启动期时间戳登记是进程级单向开关：main.cpp 与呈现层两条路径谁先登记都行，
 * 一旦登记为 true 就不能再被读成 false——否则"已请求"会被面板说成"没请求"。
 *
 * 本条会永久翻转标志，所以放在 main 的最后跑。断言只要求「调用后必须为 true，再次调用
 * 仍为 true」：同进程若已有别处登记，调用前就可能是 true，那不是失败。
 */
bool timestampRegistration()
{
    const bool before = RhineRender::timestampsRequested();
    RhineRender::requestTimestamps();
    bool ok = true;
    ok &= check(RhineRender::timestampsRequested(),
                QStringLiteral("requestTimestamps() 之后 timestampsRequested()（调用前=%1）")
                    .arg(boolText(before)),
                QStringLiteral("true"), boolText(RhineRender::timestampsRequested()));
    // 两条启动路径都会登记，重复登记必须保持 true，不能翻转或清空。
    RhineRender::requestTimestamps();
    ok &= check(RhineRender::timestampsRequested(), QStringLiteral("重复 requestTimestamps() 之后仍为 true"),
                QStringLiteral("true"), boolText(RhineRender::timestampsRequested()));
    return ok;
}

// C02：材质槽的键。键算错不会崩，只会让两条 draw 共用同一份 uniform 与纹理绑定槽，
// 表现成装配体某一部分突然换上了别处的材质 —— 截图里很难认出来，只能靠用例拦。
bool materialSlotKeys()
{
    bool ok = true;
    const RhineRender::MaterialSlotKey base{17, 3, QStringLiteral("Ivory_Edges")};
    const RhineRender::MaterialSlotKey same{17, 3, QStringLiteral("Ivory_Edges")};
    ok &= check(base == same, QStringLiteral("id/mesh/名字 相同 → 键相等"), QStringLiteral("true"),
                boolText(base == same));
    ok &= check(qHash(base) == qHash(same), QStringLiteral("相等键的哈希相同"), QStringLiteral("true"),
                boolText(qHash(base) == qHash(same)));
    ok &= check(base != RhineRender::MaterialSlotKey{18, 3, QStringLiteral("Ivory_Edges")},
                QStringLiteral("id 不同 → 键不等"), QStringLiteral("true"),
                boolText(base != RhineRender::MaterialSlotKey{18, 3, QStringLiteral("Ivory_Edges")}));
    ok &= check(base != RhineRender::MaterialSlotKey{17, 4, QStringLiteral("Ivory_Edges")},
                QStringLiteral("mesh 不同 → 键不等"), QStringLiteral("true"),
                boolText(base != RhineRender::MaterialSlotKey{17, 4, QStringLiteral("Ivory_Edges")}));
    // 同一个装配 draw 换材质时 id/mesh 可能不变，名字必须参与比较。
    ok &= check(base != RhineRender::MaterialSlotKey{17, 3, QStringLiteral("Frosted_Polymer")},
                QStringLiteral("名字不同 → 键不等"), QStringLiteral("true"),
                boolText(base != RhineRender::MaterialSlotKey{17, 3, QStringLiteral("Frosted_Polymer")}));
    ok &= check(base != RhineRender::MaterialSlotKey{17, 3, QString()},
                QStringLiteral("空名字与具名 → 键不等"), QStringLiteral("true"),
                boolText(base != RhineRender::MaterialSlotKey{17, 3, QString()}));
    return ok;
}

// C03：同步阶段要不要重新取场景快照。少判一项就会在某一帧画出上一帧的内容（开灯后仍是
// 关灯的烘焙、装配体重算后仍是旧几何），而这类画面滞后又只在特定操作顺序下出现。
bool sceneSyncCache()
{
    bool ok = true;
    const RhineRender::SceneSyncSignature base{42, 7, false};
    ok &= check(RhineRender::sceneSyncReusable(base, base), QStringLiteral("签名完全相同 → 复用"),
                QStringLiteral("true"), boolText(RhineRender::sceneSyncReusable(base, base)));
    ok &= check(!RhineRender::sceneSyncReusable(base, RhineRender::SceneSyncSignature{43, 7, false}),
                QStringLiteral("场景版本前进 → 不复用"), QStringLiteral("false"),
                boolText(RhineRender::sceneSyncReusable(base, RhineRender::SceneSyncSignature{43, 7, false})));
    ok &= check(!RhineRender::sceneSyncReusable(base, RhineRender::SceneSyncSignature{42, 8, false}),
                QStringLiteral("几何版本前进 → 不复用"), QStringLiteral("false"),
                boolText(RhineRender::sceneSyncReusable(base, RhineRender::SceneSyncSignature{42, 8, false})));
    // 开灯/关灯会改装配体的烘焙结果，但场景版本可能没前进：光照必须单独参与判断。
    ok &= check(!RhineRender::sceneSyncReusable(base, RhineRender::SceneSyncSignature{42, 7, true}),
                QStringLiteral("光照开关翻转 → 不复用"), QStringLiteral("false"),
                boolText(RhineRender::sceneSyncReusable(base, RhineRender::SceneSyncSignature{42, 7, true})));
    ok &= check(RhineRender::SceneSyncSignature{1, 2, true} == RhineRender::SceneSyncSignature{1, 2, true},
                QStringLiteral("相同签名相等"), QStringLiteral("true"),
                boolText(RhineRender::SceneSyncSignature{1, 2, true} == RhineRender::SceneSyncSignature{1, 2, true}));
    return ok;
}

/** 插帧只跨连续场景配对；坐标原点是对象，不能按数字读取而漏掉重置。 */
bool frameGenerationHistory() {
    RhineRender::FrameGenerationHistory history;
    QJsonObject frame{{"mode", "archive"},
                      {"mobileHud", true},
                      {"stats", QJsonObject{{"coordinateOrigin", QJsonObject{{"lane", 0}, {"row", 0}}}}}};
    QJsonObject item{{"key", "track:1"}, {"id", "1"}};
    qint64 coverRevision = 1;
    const auto expectReset = [&](bool expected, const QString &description) {
        const bool actual = history.update(frame, item, coverRevision);
        return check(actual == expected, description, boolText(expected), boolText(actual));
    };
    bool ok = expectReset(true, QStringLiteral("首帧重置插帧历史"));
    ok &= expectReset(false, QStringLiteral("连续帧保留历史"));
    frame["time"] = 2;
    frame["discAngle"] = .1;
    ok &= expectReset(false, QStringLiteral("动画推进不重置历史"));
    frame["mode"] = "detail";
    ok &= expectReset(true, QStringLiteral("进入详情丢弃资料库历史"));
    frame["stats"] = QJsonObject{{"coordinateOrigin", QJsonObject{{"lane", 0}, {"row", 32}}}};
    ok &= expectReset(true, QStringLiteral("对象形式的坐标原点改变"));
    item["key"] = "track:2";
    ok &= expectReset(true, QStringLiteral("换曲丢弃旧唱片历史"));
    coverRevision = 2;
    ok &= expectReset(true, QStringLiteral("封面到齐后丢弃旧纹理历史"));
    frame["mobileHud"] = false;
    frame.remove("songPanelTop");
    ok &= expectReset(true, QStringLiteral("横竖屏布局隔离历史"));
    ok &= expectReset(false, QStringLiteral("桌面不增加插帧重置"));
    item["key"] = "track:3";
    coverRevision = 3;
    ok &= expectReset(false, QStringLiteral("桌面换曲仍走原有重置逻辑"));
    return ok;
}

#ifdef Q_OS_DARWIN
/** 验证补帧与时域 AA 独立，并守住原生输入分辨率和设备能力边界。 */
bool metalFrameGenerationSettings() {
    RhineRender::Settings settings;
    settings.interpolation = true;
    bool ok = check(!settings.frameGeneration(), QStringLiteral("无设备能力不能开启补帧"),
                    QStringLiteral("false"), boolText(settings.frameGeneration()));
    settings.nativeInterpolationAvailable = true;
    ok &= check(settings.frameGeneration() && !settings.temporal(),
                QStringLiteral("关闭 AA 仍可独立补帧并消费运动历史"), QStringLiteral("true"),
                boolText(settings.frameGeneration() && !settings.temporal()));
    settings.supersample = 2;
    settings.renderPercent = 50;
    ok &= check(settings.frameGeneration(), QStringLiteral("有效输入倍率 100% 可补帧"),
                QStringLiteral("true"), boolText(settings.frameGeneration()));
    settings.renderPercent = 51;
    ok &= check(!settings.frameGeneration(), QStringLiteral("超过显示分辨率保留原超采样而旁路补帧"),
                QStringLiteral("false"), boolText(settings.frameGeneration()));
    settings.supersample = 1;
    settings.modeName = "metalfx";
    settings.nativeTemporalAvailable = true;
    settings.interpolation = false;
    ok &= check(settings.temporal() && !settings.frameGeneration(),
                QStringLiteral("关闭补帧不关闭原生时域超分"), QStringLiteral("true"),
                boolText(settings.temporal() && !settings.frameGeneration()));
    settings.renderPercent = 200;
    ok &= check(!settings.temporal(), QStringLiteral("200% 超采样关闭 MetalFX Temporal"),
                QStringLiteral("false"), boolText(settings.temporal()));
    settings.renderPercent = 100;
    ok &= check(settings.temporal(), QStringLiteral("降回 100% 后恢复 MetalFX Temporal"),
                QStringLiteral("true"), boolText(settings.temporal()));
    // macOS 启动和运行期都直接读偏好；环境变量只作为排障覆盖。
    const QByteArray savedFg = qgetenv("RHINE_FG");
    qunsetenv("RHINE_FG");
    RhineRender::RenderConfiguration configuration;
    configuration.initialize([&](const QString &key) {
        return key == QStringLiteral("fg") ? QStringLiteral("on") : QString();
    });
    ok &= check(configuration.snapshot().interpolation, QStringLiteral("启动时读取补帧偏好"),
                QStringLiteral("true"), boolText(configuration.snapshot().interpolation));
    configuration.applyPreference(QStringLiteral("fg"), QStringLiteral("off"));
    ok &= check(!configuration.snapshot().interpolation, QStringLiteral("运行期可关闭补帧"),
                QStringLiteral("false"), boolText(configuration.snapshot().interpolation));
    if (!savedFg.isEmpty()) {
        qputenv("RHINE_FG", savedFg);
    }
    return ok;
}
#endif

} // namespace

int main()
{
    bool ok = true;
    ok &= renderModePolicy();
    ok &= renderTargetDiscount();
    ok &= timingTruthTable();
    ok &= timingStatusNames();
    ok &= motionModeTable();
    ok &= materialSlotKeys();
    ok &= sceneSyncCache();
    ok &= frameGenerationHistory();
#ifdef Q_OS_DARWIN
    ok &= metalFrameGenerationSettings();
#endif
    // 放在最后：它会永久翻转进程级的时间戳登记标志。
    ok &= timestampRegistration();
    if (!ok) {
        std::fprintf(stderr, "[qt_render_policy_regression] 失败：%d/%d 项断言未通过\n", g_failures,
                     g_checks);
        return 1;
    }
    std::printf("[qt_render_policy_regression] 全部通过：%d 项断言（RenderPolicy 契约）\n", g_checks);
    return 0;
}
