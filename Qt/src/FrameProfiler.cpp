#include <QtGlobal>
#include "FrameProfiler.h"
#include "AppleTransitionPlan.h"
#include "AudioOutputFormat.h"
#include "DiagnosticsDirectory.h"
#ifdef Q_OS_IOS
#include "IOSWindow.h"
#endif

#include "fg/FgCapability.h"
#include "fg/FgConfig.h"
#include "Engine.h"
#include "ProcessMetrics.h"
#include "render/RenderModePolicy.h"
#ifdef Q_OS_DARWIN
#include "render/MetalRenderDiagnostics.h"
#endif
#if defined(Q_OS_ANDROID) || defined(Q_OS_IOS)
#include "render/HudPaintStats.h"
#endif
#include <QCoreApplication>
#include <QDesktopServices>
#include <QDir>
#include <QFileInfo>
#include <QJsonDocument>
#include <QSaveFile>
#include <QScreen>
#include <QStandardPaths>
#include <QSysInfo>
#include <QThread>
#include <QTimeZone>
#include <QUrl>
#include <QUuid>
#include <algorithm>
#include <cmath>
#include <rhi/qrhi.h>
#include <QDateTime>
#include <QJsonArray>
#include <QQuickWindow>

namespace {
#ifdef Q_OS_IOS
/** 与崩溃报告共用目录，只枚举性能面板生成的文件。 */
QFileInfoList performanceReports(const QDir &directory) {
    return directory.entryInfoList({QStringLiteral("rhine-performance-*.json")},
                                   QDir::Files | QDir::NoSymLinks, QDir::Time);
}
#endif

QString transitionTime(qint64 ms) {
    return QStringLiteral("%1:%2.%3")
        .arg(ms / 60000, 2, 10, QLatin1Char('0'))
        .arg(ms / 1000 % 60, 2, 10, QLatin1Char('0'))
        .arg(ms % 1000, 3, 10, QLatin1Char('0'));
}

QString playbackRateLine(const QJsonObject &audio) {
    const auto rate = audio["nativeRenderedTempo"].toDouble(audio["nativePlayingRate"].toDouble());
    QString status;
    if (audio["playing"].toBool()) {
        if (audio["nativeRateRestoring"].toBool()) {
            return QStringLiteral("当前曲目  %1× → 1.000× · 回速中").arg(rate, 0, 'f', 3);
        }
        if (audio["nativeRateRestored"].toBool()) {
            status = QStringLiteral("已恢复原速");
        } else if (std::abs(rate - 1.0) <= 0.001) {
            status = QStringLiteral("原速播放");
        } else {
            status = QStringLiteral("变速播放");
        }
    } else if (audio["latchedError"].toBool()) {
        status = QStringLiteral("播放失败");
    } else if (audio["requested"].toBool()) {
        status = QStringLiteral("等待播放");
    } else if (audio["mediaStatus"].toInt() == QMediaPlayer::EndOfMedia) {
        status = QStringLiteral("已播完");
    } else {
        status = QStringLiteral("暂停");
    }
    const double playingRate = audio["playing"].toBool() ? rate : 0.0;
    return QStringLiteral("当前曲目  %1 · %2×").arg(status).arg(playingRate, 0, 'f', 3);
}

QString nextTransitionLines(const QJsonObject &audio) {
    using Phase = AppleTransitionPlan::Phase;
    using Kind = AppleTransitionPlan::Kind;
    if (!audio.contains("transitionPhase")) {
        using Preparation = AppleTransitionPreparation;
        switch (Preparation(audio["transitionPreparation"].toInt())) {
        case Preparation::WaitingForPlayback:
            return QStringLiteral("等待当前曲目开始播放");
        case Preparation::ResolvingSource:
            return QStringLiteral("正在获取下一首音源");
        case Preparation::Accepted:
            return QStringLiteral("转场未就绪 · 自然切换");
        case Preparation::SourceUnavailable:
            return QStringLiteral("下一首音源获取失败 · 自然切换");
        case Preparation::PlaybackUnavailable:
            return QStringLiteral("当前音源或输出无法预载 · 自然切换");
        case Preparation::Natural:
            return QStringLiteral("自然切换");
        }
        return {};
    }
    if (!audio.contains("transitionKind")) {
        return QStringLiteral("正在预载音源并分析");
    }

    const auto kind = Kind(audio["transitionKind"].toInt());
    QString text;
    switch (kind) {
    case Kind::Original:
        text = QStringLiteral("自然切换");
        break;
    case Kind::Trim:
        text = QStringLiteral("跳过首尾静音");
        break;
    case Kind::Fade:
        text = QStringLiteral("原速淡化");
        break;
    case Kind::BeatMatch:
        text = audio["transitionAlignment"].toInt() == int(AppleTransitionPlan::Alignment::Bar)
                   ? QStringLiteral("保音高对拍 · 小节首拍对齐")
                   : QStringLiteral("保音高对拍 · 拍点对齐");
        break;
    }
    const auto phase = Phase(audio["transitionPhase"].toInt());
    if (phase == Phase::Unavailable) {
        text = QStringLiteral("已分析 · 本次自然切换");
    } else if (phase == Phase::Recovering) {
        text = QStringLiteral("转场中断 · 正在恢复当前曲目音量");
    } else if (phase == Phase::Armed) {
        text += audio["transitionIncomingPlaying"].toBool() ? QStringLiteral(" · 切入中")
                                                            : QStringLiteral(" · 已调度");
    } else if (phase == Phase::Ready) {
        text += QStringLiteral(" · 已预卷");
    } else if (phase == Phase::Waiting && kind != Kind::Original) {
        text += QStringLiteral(" · 已分析，等待切入");
    } else if (phase == Phase::Loading || phase == Phase::Seeking || phase == Phase::Prerolling) {
        text += QStringLiteral(" · 预卷中");
    }
    if (kind != Kind::Original && phase != Phase::Unavailable && phase != Phase::Recovering) {
        text += QStringLiteral("\n当前出点 %1 · 下一首入点 %2\n切入速度 %3× · 叠播 %4 ms")
                    .arg(transitionTime(audio["transitionAtMs"].toInteger()),
                         transitionTime(audio["transitionIncomingMs"].toInteger()))
                    .arg(audio["transitionRate"].toDouble(), 0, 'f', 3)
                    .arg(audio["transitionOverlapMs"].toInteger());
    }
    static const QStringList notes{"C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"};
    const auto tonic = audio["transitionIncomingTonic"].toInt(-1);
    const auto outgoingBpm = audio["transitionOutgoingBpm"].toDouble();
    const auto bpm = audio["transitionIncomingBpm"].toDouble();
    const auto barMs = audio["transitionIncomingBarMs"].toInteger(-1);
    const auto key = tonic >= 0 && tonic < notes.size()
                         ? notes[tonic] + (audio["transitionIncomingMinor"].toBool() ? " 小调" : " 大调")
                         : QStringLiteral("未识别");
    auto tempo = bpm > 0 ? QStringLiteral("%1 BPM").arg(bpm, 0, 'f', 1) : QStringLiteral("未识别");
    if (bpm > 0 && outgoingBpm > 0) {
        tempo.prepend(QStringLiteral("%1 → ").arg(outgoingBpm, 0, 'f', 1));
    }
    const auto bar = barMs >= 0 ? QStringLiteral("%1 · %2 拍/小节")
                                      .arg(transitionTime(barMs))
                                      .arg(audio["transitionIncomingBeatsPerBar"].toInt())
                                : QStringLiteral("未识别");
    return text + QStringLiteral("\n调性 %1 · 拍速 %2\n小节首拍 %3").arg(key, tempo, bar);
}

/** 当前场景图使用的图形 API 名；性能面板、设置页与环境诊断共用同一份显示文本。 */
QString graphicsApiName(QQuickWindow *window) {
    if (!window || !window->rendererInterface()) {
        return {};
    }
    switch (window->rendererInterface()->graphicsApi()) {
    case QSGRendererInterface::Metal:
        return QStringLiteral("Metal");
    case QSGRendererInterface::Direct3D12:
        return QStringLiteral("Direct3D12");
    case QSGRendererInterface::Vulkan:
        return QStringLiteral("Vulkan");
    case QSGRendererInterface::OpenGL:
        return QStringLiteral("OpenGL");
    case QSGRendererInterface::Software:
        return QStringLiteral("Software");
    default:
        return {};
    }
}
} // namespace

/**
 * 复用原生计时与 Qt 渲染信号；关闭面板且没有录制时不运行采样定时器。
 * 命令行 CSV 保留原格式，用户诊断只记录白名单性能数值，不采集业务内容。
 */
FrameProfiler::FrameProfiler(Engine *engine, const QString &path, QObject *parent)
    : QObject(parent), m_engine(engine), file(path), stream(&file) {
    clock.start();
    epochMs = QDateTime::currentMSecsSinceEpoch();
    setReportDirectory(diagnosticsDirectory());
    m_sampleTimer.setInterval(500);
    // 详情默认 1 s 重建一次：headline（一行）保持 500 ms，长文本的布局次数减半。
    // 设成 0 表示每次采样都重建，用于排查"数字跳得太慢"。
    {
        bool ok = false;
        const int configured = qEnvironmentVariableIntValue("RHINE_PROFILER_DETAILS_MS", &ok);
        if (ok && configured >= 0) {
            m_detailsIntervalMs = configured;
        }
    }
    connect(&m_sampleTimer, &QTimer::timeout, this, &FrameProfiler::sample);
    connect(engine, &Engine::updated, this, &FrameProfiler::collectStep);
    connect(qApp, &QCoreApplication::aboutToQuit, this, [this] {
        if (m_recording) {
            saveRecording();
        }
    });
    if (!path.isEmpty()) {
        if (file.open(QIODevice::WriteOnly | QIODevice::Truncate | QIODevice::Text)) {
            // 新列一律追加在末尾：旧分析脚本按列号读前 14 列，插在中间会让历史数据整体错位。
            // 新增列口径：fg_* 取呈现层最近一次 publish 的值，ledger_* 来自
            // Engine::performance() 的异步快照——两者都不保证与同一行的 render_frames 属于
            // 同一帧；ledger_*_peak 是最近 240 个渲染帧的**滚动**峰值（不是 lifetime 峰值）。
            stream << "timestamp_ms,step_cpu_ms,scene_native_ms,scene_metadata_ms,scene_buffers_ms,"
                      "latest_present_gap_ms,latest_sync_cpu_ms,latest_submit_cpu_ms,presents,draws,"
                      "returning_cards,culled_cards,shadow_only_cards,latest_gpu_draw_calls,"
                      "gpu_timing_status,render_frames,fg_frame_id,fg_frame_ms,fg_swapchain_recreates,"
                      "fg_device_idle_waits,fg_resize_skips,"
                      "fg_submits_per_frame,fg_slot_wait_ms,fg_begin_p95_ms,fg_begin_p99_ms,"
                      "fg_end_p95_ms,fg_end_p99_ms,"
                      "ledger_resources_peak,ledger_resources_peak_frame,ledger_texture_bytes_peak,"
                      "ledger_texture_bytes_peak_frame,ledger_frame_bindings,ledger_frame_cover_uploads,"
                      "ledger_cover_uploads_per_frame,ledger_cover_retransmit_per_kframe,gpu_time_ms,"
                      "fg_presented,fg_interpolated,fg_rendered\n";
        } else {
            qWarning() << "Cannot open frame profile:" << file.errorString();
        }
    }
    updateSampling();
}

/** 渲染线程只写原子计数与有界帧间隔队列，文件和业务状态始终由 GUI 线程访问。 */
void FrameProfiler::attach(QQuickWindow *window) {
    if (m_window) {
        if (m_window == window) {
            return; // 同一个窗口重复 attach：不建第二组连接
        }
        // 宿主销毁窗口后又重建（Flutter 侧 PlatformView 重建/旋转即如此）会带着新窗口回来。
        // 旧窗口的 QPointer 可能还没被清空（deleteLater 尚未执行），这里先断开旧连接再挂新窗口。
        disconnect(m_window, nullptr, this, nullptr);
    }
    m_window = window;
    connect(
        window, &QQuickWindow::beforeSynchronizing, this,
        [this] {
            syncTimer.invalidate();
            if (m_enabled.load(std::memory_order_relaxed)) {
                syncTimer.start();
            }
        },
        Qt::DirectConnection);
    connect(
        window, &QQuickWindow::afterSynchronizing, this,
        [this] {
            if (m_enabled.load(std::memory_order_relaxed) && syncTimer.isValid()) {
                syncNs.store(syncTimer.nsecsElapsed(), std::memory_order_relaxed);
            }
        },
        Qt::DirectConnection);
    connect(
        window, &QQuickWindow::beforeRendering, this,
        [this] {
            renderTimer.invalidate();
            if (m_enabled.load(std::memory_order_relaxed)) {
                renderTimer.start();
                QMutexLocker lock(&m_gapMutex);
                if (m_adapterName.isEmpty() && m_window) {
                    auto *renderer = m_window->rendererInterface();
                    auto *rhi = static_cast<QRhi *>(
                        renderer->getResource(m_window, QSGRendererInterface::RhiResource));
                    if (rhi) {
                        m_adapterName = QString::fromUtf8(rhi->driverInfo().deviceName);
                    }
                    m_backendName = graphicsApiName(m_window);
                }
            }
        },
        Qt::DirectConnection);
    connect(
        window, &QQuickWindow::afterRendering, this,
        [this, window] {
            if (m_enabled.load(std::memory_order_relaxed) && renderTimer.isValid()) {
                submitNs.store(renderTimer.nsecsElapsed(), std::memory_order_relaxed);
#ifdef Q_OS_DARWIN
                RhineRender::observeMetalWindow(window);
#else
                Q_UNUSED(window);
#endif
            }
        },
        Qt::DirectConnection);
    connect(
        window, &QQuickWindow::frameSwapped, this,
        [this] {
            if (!m_enabled.load(std::memory_order_relaxed)) {
                return;
            }
            const auto now = clock.nsecsElapsed();
            const auto previous = presentNs.exchange(now, std::memory_order_relaxed);
            presentGapNs.store(previous ? now - previous : 0, std::memory_order_relaxed);
            presents.fetch_add(1, std::memory_order_relaxed);
            QMutexLocker lock(&m_gapMutex);
            if (previous && m_gapsMs.size() < 4096) {
                m_gapsMs.append((now - previous) / 1000000.);
            }
            if (m_capture.load(std::memory_order_relaxed)) {
                if (m_trace.size() < 36000) {
                    m_trace.append({now, previous ? now - previous : 0,
                                    syncNs.load(std::memory_order_relaxed),
                                    submitNs.load(std::memory_order_relaxed)});
                } else {
                    ++m_omittedTraceFrames;
                }
            }
        },
        Qt::DirectConnection);
    // 隐藏窗口暂停实时面板刷新；录制仍每秒两次采样，保留后台资源释放证据。
    connect(window, &QWindow::visibilityChanged, this, [this] { updateSampling(); });
    updateSampling();
}

void FrameProfiler::collectStep() {
    if (!m_enabled.load(std::memory_order_relaxed)) {
        return;
    }
    const auto &timings = m_engine->scene.timings;
    ++m_stepCount;
    m_stepTotalMs += timings.engineMs;
    m_stepMaxMs = qMax(m_stepMaxMs, timings.engineMs);
    if (!file.isOpen()) {
        return;
    }
    // GUI 和渲染线程采样不同步，最近一次呈现间隔不是 GPU 耗时。
    const auto frame = m_engine->frame();
    // performance() 只取一次：同一行里要读多个键，分开调用会跨帧、互相矛盾。
    const QVariantMap performance = m_engine->performance();
    // 帧号与整帧耗时只有呈现层知道（Engine 只记渲染帧数），所以单独取一份。
    const RhineFg::Stats fg = RhineFg::stats();
    stream << epochMs + clock.elapsed() << ',' << timings.engineMs << ',' << timings.simulateMs << ','
           << timings.metadataMs << ',' << timings.buffersMs << ','
           << presentGapNs.load(std::memory_order_relaxed) / 1000000. << ','
           << syncNs.load(std::memory_order_relaxed) / 1000000. << ','
           << submitNs.load(std::memory_order_relaxed) / 1000000. << ','
           << presents.load(std::memory_order_relaxed) << ',' << frame["draws"].toArray().size() << ','
           << frame["returningCards"].toInt() << ',' << frame["culledCards"].toInt() << ','
           << frame["shadowCards"].toInt() << ',' << performance.value("gpuDrawCalls").toULongLong()
           << ','
           // "没测到"和"没请求"必须能分开：只写一个空的 gpu 时间，事后没法判断
           // 是驱动不给样本还是我们没开时间戳（"没测到"是否成立就靠这一列）。
           << performance.value("gpuTimingStatus").toString() << ','
           << performance.value("renderFrames").toULongLong() << ',' << fg.frameId << ',' << fg.frameMs << ','
           << fg.swapchainRecreates << ',' << fg.deviceIdleWaits << ',' << fg.resizeSkips
           << ','
           // 提交次数与两个离屏边界的等待（begin=帧槽等待，end=离屏收尾）。
           << fg.submitsPerFrame << ',' << fg.slotWaitMs << ',' << fg.beginP95Ms << ',' << fg.beginP99Ms
           << ',' << fg.endP95Ms << ',' << fg.endP99Ms
           << ','
           // 整帧资源账本（峰值是滚动 240 帧，帧号对得上 render_frames）。
           << performance.value("gpuResourcesPeak").toULongLong() << ','
           << performance.value("gpuResourcesPeakFrame").toULongLong() << ','
           << performance.value("gpuTextureBytesPeak").toULongLong() << ','
           << performance.value("gpuTextureBytesPeakFrame").toULongLong() << ','
           << performance.value("frameBindings").toULongLong() << ','
           << performance.value("frameCoverUploads").toULongLong() << ','
           << performance.value("coverUploadsPerFrame").toDouble() << ','
           << performance.value("coverRetransmitPerKFrame").toDouble()
           << ','
           // 最近一次完成的整帧 GPU 时间；FG 开关的 A/B 成本靠它与 render_frames 一起折算。
           << performance.value("gpuTimeMs").toDouble() << ',' << fg.presented << ',' << fg.interpolated
           << ',' << fg.rendered << '\n';
}

FrameProfiler::~FrameProfiler() {
    m_enabled.store(false, std::memory_order_relaxed);
#ifdef Q_OS_DARWIN
    RhineRender::setMetalDiagnosticsEnabled(false);
    if (m_recording) {
        RhineRender::markMetalDiagnosticsRecording(false);
    }
#endif
    m_capture.store(false, std::memory_order_relaxed);
    if (file.isOpen()) {
        stream.flush();
    }
}

void FrameProfiler::toggleVisible() {
    m_visible = !m_visible;
    updateSampling();
    emit visibleChanged();
    emit changed();
}

void FrameProfiler::toggleRecording() {
    if (m_recording) {
        saveRecording();
    } else if (!m_samples.isEmpty()) {
        saveRecording();
    } else {
        startRecording();
    }
}

void FrameProfiler::setReportDirectory(const QString &directory) {
    if (m_recording) {
        return;
    }
    m_directory = directory;
#ifdef Q_OS_IOS
    const auto reports = performanceReports(QDir(m_directory));
    m_reportPath = reports.isEmpty() ? QString() : reports.first().absoluteFilePath();
    emit recordingChanged();
#endif
}

bool FrameProfiler::sharesReports() const {
#ifdef Q_OS_IOS
    return true;
#else
    return false;
#endif
}

bool FrameProfiler::reportShareEnabled() const {
#ifdef Q_OS_IOS
    return !m_recording && !m_saving && !m_sharingReport && !m_reportPath.isEmpty();
#else
    return false;
#endif
}

void FrameProfiler::openReportFolder() {
#ifndef Q_OS_IOS
    if (QDir().mkpath(m_directory)) {
        QDesktopServices::openUrl(QUrl::fromLocalFile(m_directory));
    }
#endif
}

void FrameProfiler::shareReport() {
#ifdef Q_OS_IOS
    if (!reportShareEnabled()) {
        return;
    }
    if (!QFileInfo(m_reportPath).isFile()) {
        m_reportPath.clear();
        m_status = QStringLiteral("诊断报告已不存在，请重新收集。");
    } else {
        // 分享扩展可能延后读取文件；系统回调结束之前保留本次报告。
        m_sharingReport = shareIOSFile(m_reportPath, [profiler = QPointer(this)] {
            if (profiler) {
                profiler->m_sharingReport = false;
                emit profiler->recordingChanged();
            }
        });
        m_status = m_sharingReport ? QStringLiteral("诊断收集已完成，可以分享报告。")
                                   : QStringLiteral("无法打开系统分享面板，请重试。");
    }
    emit recordingChanged();
    emit statusChanged();
    emit changed();
#endif
}

/** 只在需要时开启原生计时，重置统计基线，避免把暂停期间的时间当成卡顿。 */
bool FrameProfiler::windowShown() const {
    if (m_window) {
        return m_window->isVisible() && m_window->visibility() != QWindow::Minimized;
    }
    // FG 呈现层接管窗口时 attach() 从未被调用，这里没有 QQuickWindow 可问。
    // 退回看呈现层的统计，否则 shown 恒为 false、采样器永远不启动，
    // 面板就停在"等待采样"——帧生成模式下监视器全空就是这个原因。
    return RhineFg::stats().layerActive;
}

void FrameProfiler::updateSampling() {
    const bool shown = windowShown();
    const bool enabled = (m_visible && shown) || m_recording || file.isOpen();
#ifdef Q_OS_DARWIN
    RhineRender::setMetalDiagnosticsEnabled((m_visible && shown) || m_recording);
#endif
    m_engine->host.enablePlaybackDiagnostics((m_visible && shown) || m_recording);
    const bool previous = m_enabled.exchange(enabled, std::memory_order_relaxed);
    if (enabled != previous) {
        if (enabled) {
            m_detailsBuiltMs = 0; // 刚打开就补一次详情，别让用户先看 1 秒空白。
            m_previousProfiling = m_engine->scene.isProfiling();
            m_engine->scene.profileFrames(true);
            m_previousSampleNs = clock.nsecsElapsed();
            m_previousCpuNs = readProcessMetrics().cpuNanoseconds;
            m_previousPresents = presents.load(std::memory_order_relaxed);
            m_previousSceneFrames = m_engine->performance().value("renderFrames").toULongLong();
        } else {
            m_engine->scene.profileFrames(m_previousProfiling);
        }
        presentNs.store(0, std::memory_order_relaxed);
        QMutexLocker lock(&m_gapMutex);
        m_gapsMs.clear();
        m_stepCount = 0;
        m_stepTotalMs = m_stepMaxMs = 0;
    }
    // 纯命令行 CSV 沿用事件驱动写入，不额外唤醒窗口。
    if ((m_visible && shown) || m_recording) {
        m_sampleTimer.start();
    } else {
        m_sampleTimer.stop();
    }
}

/** 聚合半秒内的实际呈现事件，保留帧间隔尾部和峰值；采样本身不请求场景绘制。 */
void FrameProfiler::sample() {
    const auto now = clock.nsecsElapsed();
    const auto elapsedNs = qMax<qint64>(1, now - m_previousSampleNs);
    const auto process = readProcessMetrics();
    const auto count = presents.load(std::memory_order_relaxed);
    const auto resources = m_engine->performance();
    const auto sceneFrames = resources.value("renderFrames").toULongLong();
    QList<double> gaps;
    {
        QMutexLocker lock(&m_gapMutex);
        gaps.swap(m_gapsMs);
    }
    std::sort(gaps.begin(), gaps.end());
    const auto percentile = [&gaps](double fraction) {
        if (gaps.isEmpty()) {
            return 0.;
        }
        return gaps[qBound<qsizetype>(0, qsizetype(std::ceil(gaps.size() * fraction)) - 1, gaps.size() - 1)];
    };
    const auto over = [&gaps](double milliseconds) {
        return int(std::count_if(gaps.begin(), gaps.end(),
                                 [milliseconds](double gap) { return gap > milliseconds; }));
    };
    const double cpu = process.cpuNanoseconds >= 0 && m_previousCpuNs >= 0
                           ? qMax(0., (process.cpuNanoseconds - m_previousCpuNs) * 100. / elapsedNs)
                           : -1.;
    m_metrics.clear();
    for (const auto *key : {"idle", "sceneSleeping", "visible", "steps", "sceneUpdates", "hudUpdates",
                            "renderFrames", "gpuResources", "bindingCreations", "gpuMusicTextureBytes",
                            "coverUploads", "gpuDrawCalls", "timerActive",
                            // 整帧资源账本：峰值是最近 240 个渲染帧的滚动峰值，
                            // *_peak_frame 是持有该峰值的渲染帧号（与 renderFrames 同口径）。
                            "gpuResourcesPeak", "gpuResourcesPeakFrame", "gpuTextureBytesPeak",
                            "gpuTextureBytesPeakFrame", "frameBindings", "frameCoverUploads",
                            "coverUploadsPerFrame", "coverRetransmitPerKFrame", "resourceBudgetMb"}) {
        m_metrics.insert(QString::fromLatin1(key), resources.value(QString::fromLatin1(key)));
    }
    m_metrics.insert("elapsedMs", clock.elapsed() - m_recordStartedMs);
    m_metrics.insert("sampleDurationMs", elapsedNs / 1000000.);
    m_metrics.insert("qtFps", (count - m_previousPresents) * 1000000000. / elapsedNs);
    m_metrics.insert("sceneFps", (sceneFrames - m_previousSceneFrames) * 1000000000. / elapsedNs);
    m_metrics.insert("presentCount", qulonglong(count));
    m_metrics.insert("gapSamples", gaps.size());
    m_metrics.insert("gapP50Ms", percentile(.5));
    m_metrics.insert("gapP95Ms", percentile(.95));
    m_metrics.insert("gapP99Ms", percentile(.99));
    m_metrics.insert("gapMaxMs", gaps.isEmpty() ? 0. : gaps.last());
    m_metrics.insert("over33ms", over(33.333));
    m_metrics.insert("over50ms", over(50));
    m_metrics.insert("over100ms", over(100));
    m_metrics.insert("mainProcessResidentBytes", process.residentBytes);
    m_metrics.insert("mainProcessCpuOneCorePercent", cpu);
    m_metrics.insert("stepSamples", qulonglong(m_stepCount));
    const auto hud = m_engine->state();
    m_metrics.insert("compactLayout", hud.value("compactLayout").toBool());
    m_metrics.insert("sceneMode", hud.value("mode"));
    m_metrics.insert("hudModal", hud.value("modal"));
    m_metrics.insert("lyricsMode", hud.value("lyricsMode"));
    m_metrics.insert("commentsMode", hud.value("commentsMode"));
    m_metrics.insert("sceneLayerVisible", m_engine->sceneLayerVisible());
    m_metrics.insert("sceneLayerFrozen", m_engine->sceneLayerFrozen());
    m_metrics.insert("stepMeanCpuMs", m_stepCount ? m_stepTotalMs / m_stepCount : 0.);
    m_metrics.insert("stepMaxCpuMs", m_stepMaxMs);
    m_metrics.insert("latestSyncCpuMs", syncNs.load(std::memory_order_relaxed) / 1000000.);
    m_metrics.insert("latestSubmitCpuMs", submitNs.load(std::memory_order_relaxed) / 1000000.);
    // HUD 局部重绘账本：本窗口内实际重画了多少像素。`hudDirtyPercent` 接近 100
    // 就说明命令流整屏都在变（局部重绘无效），远小于 100 才是这条优化在起作用。
#if defined(Q_OS_ANDROID) || defined(Q_OS_IOS)
    {
        auto &hud = RhineRender::hudPaintStats();
        const quint64 hudPaints = hud.paints.exchange(0, std::memory_order_relaxed);
        const quint64 hudDirty = hud.dirtyPixels.exchange(0, std::memory_order_relaxed);
        const quint64 hudCanvas = hud.canvasPixels.exchange(0, std::memory_order_relaxed);
        const quint64 cullSeen = hud.cullConsidered.exchange(0, std::memory_order_relaxed);
        const quint64 cullSkip = hud.cullSkipped.exchange(0, std::memory_order_relaxed);
        m_metrics.insert("hudPaints", qulonglong(hudPaints));
        m_metrics.insert("hudDirtyPercent", hudCanvas > 0 ? 100. * double(hudDirty) / double(hudCanvas) : 0.);
        // 相交预筛命中率：滑列表时静态画面一条都没动，这个数应该很高。
        m_metrics.insert("hudCullPercent", cullSeen > 0 ? 100. * double(cullSkip) / double(cullSeen) : 0.);
    }
#endif
#if defined(Q_OS_ANDROID)
    // step 分段账：sceneSample（场景采样）/ observe（曲目观察）/ hudDraw（命令流重建）之和
    // 加上返回对象组装，约等于 stepMeanCpuMs。切歌动画卡在哪一段，看这三个数。
    {
        auto &phase = RhineRender::stepPhaseStats();
        const quint64 steps = phase.count.exchange(0, std::memory_order_relaxed);
        const quint64 sampleNs = phase.sceneSampleNs.exchange(0, std::memory_order_relaxed);
        const quint64 observeNs = phase.observeNs.exchange(0, std::memory_order_relaxed);
        const quint64 drawNs = phase.hudDrawNs.exchange(0, std::memory_order_relaxed);
        const double perStep = steps > 0 ? 1. / double(steps) : 0.;
        m_metrics.insert("stepSceneSampleMs", double(sampleNs) * perStep / 1e6);
        m_metrics.insert("stepObserveMs", double(observeNs) * perStep / 1e6);
        m_metrics.insert("stepHudDrawMs", double(drawNs) * perStep / 1e6);
    }
#endif
    m_metrics.insert("gpuTimeMs", resources.value("gpuTimeMs"));
    // 状态与数值分开透传：面板要在"没有样本"时说明是没样本、没请求还是设备不支持。
    m_metrics.insert("gpuTimingStatus", resources.value("gpuTimingStatus"));
#ifdef Q_OS_DARWIN
    m_metrics.insert("metalDiagnostics", RhineRender::takeMetalDiagnostics());
#endif
    {
        QMutexLocker lock(&m_gapMutex);
        m_metrics.insert("gpuAdapter", m_adapterName);
        m_metrics.insert("gpuBackend", m_backendName);
    }
    const RhineFg::Stats fg = RhineFg::stats();
    // 实际渲染尺寸必须是数值字段；QSize 直接放进 QVariantMap 会被 QJsonValue 转成 null。
    const auto renderer = m_engine->renderTelemetry.snapshot();
    const int renderWidth = renderer.value("renderWidth").toInt();
    const int renderHeight = renderer.value("renderHeight").toInt();
    const int displayWidth = renderer.value("displayWidth").toInt();
    const int displayHeight = renderer.value("displayHeight").toInt();
    m_metrics.insert("renderWidth", renderWidth);
    m_metrics.insert("renderHeight", renderHeight);
    m_metrics.insert("displayWidth", displayWidth);
    m_metrics.insert("displayHeight", displayHeight);
    m_metrics.insert("effectiveRenderScale", displayWidth > 0 ? double(renderWidth) / displayWidth : 0.);
#ifdef Q_OS_DARWIN
    const auto renderSettings = m_engine->renderConfiguration.snapshot();
    const auto renderMode = RhineRender::resolveRenderMode(
        renderSettings.renderPercent, renderSettings.supersample, renderSettings.modeName,
        renderSettings.interpolation && renderSettings.nativeInterpolationAvailable);
    const bool frameGenerationRequested = renderSettings.interpolation;
    const bool frameGenerationEffective =
        renderMode.frameGeneration && m_engine->sceneLayer() == Engine::SceneLayer::Live;
#else
    const auto renderMode = RhineRender::currentRenderMode(qEnvironmentVariable("RHINE_AA_MODE"),
                                                           RhineFg::parseBool(qgetenv("RHINE_FG"), false));
    const bool frameGenerationRequested = renderMode.requestedFrameGeneration;
    const bool frameGenerationEffective = renderMode.frameGeneration &&
                                          fg.layerActive && fg.interpolationAvailable;
#endif
    m_metrics.insert("renderScalePercent", renderMode.renderPercent);
    m_metrics.insert("supersample", renderMode.supersample);
    m_metrics.insert("supersampling", renderMode.supersampling);
    m_metrics.insert("aaModeRequested", renderMode.requestedAaMode);
    m_metrics.insert("aaModeEffective", renderMode.aaMode);
    m_metrics.insert("frameGenerationRequested", frameGenerationRequested);
    m_metrics.insert("frameGenerationEffective", frameGenerationEffective);
    m_metrics.insert("frameGenerationBlockedReason",
                     renderMode.supersampling ? QStringLiteral("supersampling") : QString());
    // —— 帧生成呈现层 ——
    // FG 路径把 present 收归呈现层自己，Qt 的 frameSwapped 永远不会触发：上面的
    // qtFps / 帧间隔在那种模式下恒定是 0。所以这里改成读呈现层自己的统计，
    // 并在它接管时用它的数字覆盖同一批字段，保持下面 formatMetrics 的写法不变。
    const double fgPresentedFps = (fg.presented - m_previousFgPresented) * 1000000000. / elapsedNs;
    const double fgInterpolatedFps = (fg.interpolated - m_previousFgInterpolated) * 1000000000. / elapsedNs;
    const double fgRenderFps = (fg.rendered - m_previousFgRendered) * 1000000000. / elapsedNs;
    m_previousFgPresented = fg.presented;
    m_previousFgInterpolated = fg.interpolated;
    m_previousFgRendered = fg.rendered;
    m_metrics.insert("fgLayerActive", fg.layerActive);
    m_metrics.insert("fgDefaultWindow", fg.defaultWindow);
    m_metrics.insert("fgPresentedFps", fgPresentedFps);
    m_metrics.insert("fgInterpolatedFps", fgInterpolatedFps);
    m_metrics.insert("fgRenderFps", fgRenderFps);
    m_metrics.insert("fgInterpolationWanted", fg.interpolationWanted);
    m_metrics.insert("fgInterpolationAvailable", fg.interpolationAvailable);
    m_metrics.insert("fgInterpolationActive", fg.interpolationActive);
    m_metrics.insert("fgAcquireMs", fg.acquireMs);
    m_metrics.insert("fgSceneMs", fg.sceneMs);
    m_metrics.insert("fgPrepareMs", fg.prepareMs);
    m_metrics.insert("fgDispatchMs", fg.dispatchMs);
    m_metrics.insert("fgCompositeMs", fg.compositeMs);
    // 整帧耗时取代原来的"上屏"耗时：后者在 endFrame 之后重新起表，只量到记账语句，
    // 恒≈0 却占着一列指标，会让人误以为上屏不要钱。
    m_metrics.insert("fgFrameMs", fg.frameMs);
    m_metrics.insert("fgFrameId", fg.frameId);
    m_metrics.insert("fgSwapchainRecreates", fg.swapchainRecreates);
    m_metrics.insert("fgDeviceIdleWaits", fg.deviceIdleWaits);
    m_metrics.insert("fgResizeSkips", fg.resizeSkips);
    // 帧槽等待 / 离屏收尾的 EMA 与原始分位分开暴露。面板要能回答"每帧提交几次、
    // begin 等槽多久、end 收尾多久"，而不是只有一个含混的"起始/收尾"。
    m_metrics.insert("fgSubmitsPerFrame", fg.submitsPerFrame);
    m_metrics.insert("fgSlotWaitMs", fg.slotWaitMs);
    m_metrics.insert("fgBeginMs", fg.beginMs);
    m_metrics.insert("fgEndMs", fg.endMs);
    m_metrics.insert("fgBeginP95Ms", fg.beginP95Ms);
    m_metrics.insert("fgBeginP99Ms", fg.beginP99Ms);
    m_metrics.insert("fgEndP95Ms", fg.endP95Ms);
    m_metrics.insert("fgEndP99Ms", fg.endP99Ms);
    m_metrics.insert("fgSwapchainImages", fg.swapchainImages);
    m_metrics.insert("fgSwapchainFormat", fg.swapchainFormat);
    // 呈现模式决定帧率上限：FG 层自己建的交换链知道确切值；走默认路径时交换链归 Qt，
    // 拿不到真实值，这里如实写"自管"而不是猜一个（实测默认路径是 FIFO ≈ 半刷新率）。
    m_metrics.insert("fgPresentMode", fg.layerActive && !fg.presentMode.isEmpty()
                                          ? fg.presentMode
                                          : QStringLiteral("Qt 自管"));
    m_metrics.insert("fgAdapter", fg.adapterName);
    m_metrics.insert("fgBackend", fg.backendName);
    m_metrics.insert("fgDepthReady", fg.depthReady);
    m_metrics.insert("fgMotionVectorsReady", fg.motionVectorsReady);
    m_metrics.insert("fgRenderWidth", fg.renderSize.width());
    m_metrics.insert("fgRenderHeight", fg.renderSize.height());
    m_metrics.insert("fgDisplayWidth", fg.displaySize.width());
    m_metrics.insert("fgDisplayHeight", fg.displaySize.height());
    if (fg.layerActive && !fg.defaultWindow) {
        // 呈现层接管时，屏幕上真正发生的事只有它知道：用它的间隔与计数覆盖。
#ifdef Q_OS_LINUX
        // qtFps 在这里只是"场景渲染帧"：呈现计数含插值帧与重复帧，直接当帧率会让人
        // 误判 Vulkan 比 OpenGL 快，而动画推进其实更慢。标题上的数字另由下面的
        // headlineFps 决定，呈现/渲染/插值三个数在帧生成详情块里都能看到。
        m_metrics.insert("qtFps", m_metrics.value("sceneFps"));
#else
        m_metrics.insert("qtFps", fgPresentedFps);
#endif
        m_metrics.insert("presentCount", qulonglong(fg.presented));
        m_metrics.insert("gapSamples", fg.sampleCount);
        m_metrics.insert("gapP50Ms", fg.gapP50Ms);
        m_metrics.insert("gapP95Ms", fg.gapP95Ms);
        m_metrics.insert("gapP99Ms", fg.gapP99Ms);
        m_metrics.insert("gapMaxMs", fg.gapMaxMs);
        m_metrics.insert("over33ms", fg.over33);
        m_metrics.insert("over50ms", fg.over50);
        m_metrics.insert("over100ms", fg.over100);
        if (!fg.adapterName.isEmpty()) {
            m_metrics.insert("gpuAdapter", fg.adapterName);
        }
        if (!fg.backendName.isEmpty()) {
            m_metrics.insert("gpuBackend", fg.backendName);
        }
    }
#ifdef Q_OS_LINUX
    // 标题帧率的口径在这里定：插帧真的在出帧时，屏幕上每秒多出来的那些画面就是插值帧，
    // 只报渲染帧会明显低于肉眼所见。取渲染+插值而不是呈现计数——呈现还含强制重渲的
    // 重复帧，用它当帧率会虚高。其余情况沿用原口径（未接管即 Qt 帧率，接管即场景渲染帧）。
    const bool interpolating = fg.layerActive && fg.interpolationAvailable && fg.interpolationWanted;
    m_metrics.insert("headlineFps",
                     interpolating ? fgRenderFps + fgInterpolatedFps : m_metrics.value("qtFps").toDouble());
#endif
    m_previousSampleNs = now;
    m_previousCpuNs = process.cpuNanoseconds;
    m_previousPresents = count;
    m_previousSceneFrames = sceneFrames;
    m_stepCount = 0;
    m_stepTotalMs = m_stepMaxMs = 0;
    auto audio = m_engine->host.playbackSnapshot();
    if (m_engine->app) {
        const auto &player = m_engine->app->music.player;
        audio["controllerFailed"] = player.failed;
        audio["controllerLoading"] = player.loading;
        audio["controllerPlaying"] = player.state["playing"].toBool();
    }
    m_metrics.insert("audio", audio.toVariantMap());
    if (m_visible && m_detailsEnabled) {
        updateTransitionDetails(audio);
    }
    // 详情按自己的节奏重建：面板收起时完全不建，展开时默认 1 s 一次。
    // headline 仍然每次采样都刷——它只有一行，重排成本可以忽略。
    const bool wantDetails = m_detailsEnabled && (m_detailsIntervalMs <= 0 ||
                                                  clock.elapsed() - m_detailsBuiltMs >= m_detailsIntervalMs);
    formatMetrics(wantDetails);
    if (wantDetails) {
        m_detailsBuiltMs = clock.elapsed();
    }
    if (m_recording) {
        m_samples.append(QJsonObject::fromVariantMap(m_metrics));
        const auto previousStatus = m_status;
        m_status =
            QStringLiteral("正在收集 %1 秒 · 最长 10 分钟").arg((clock.elapsed() - m_recordStartedMs) / 1000);
        if (m_status != previousStatus) {
            emit statusChanged();
        }
        if (!m_saving && (m_samples.size() >= 1200 || clock.elapsed() - m_recordStartedMs >= 600000)) {
            saveRecording();
        }
    }
    // 只发指标本身：QML 的 headline / details 各自绑更细的信号，不再被这条拖着重估。
    emit metricsChanged();
    emit changed();
}

void FrameProfiler::setDetailsEnabled(bool enabled) {
    if (m_detailsEnabled == enabled) {
        return;
    }
    m_detailsEnabled = enabled;
    if (enabled) {
        // 展开时立刻补一次，不等下一个刷新间隔。
        m_detailsBuiltMs = 0;
    }
    emit detailsEnabledChanged();
}

/** 单独刷新短文本，避免播放速率变化触发整个性能详情重排。 */
void FrameProfiler::updateTransitionDetails(const QJsonObject &audio) {
    QString text;
    const auto transition = m_engine->host.preference("apple-smart-transition");
    const bool transitionEnabled = transition.isEmpty() || transition == "on";
    if ((audio["outputBackend"].toInt() == 2 || audio["outputBackend"].toInt() == 3) &&
        transitionEnabled) {
        text = playbackRateLine(audio);
        if (m_engine->app) {
            const auto &player = m_engine->app->music.player;
            const auto next = player.queue.at(player.queue.nextIndex(player.mode));
            if (next.isEmpty() || PlaybackQueue::identity(next) == PlaybackQueue::identity(player.current)) {
                text += QStringLiteral("\n下一首  无");
            } else {
                text += QStringLiteral("\n下一首  %1\n%2")
                            .arg(next["title"].toString(), nextTransitionLines(audio));
            }
        }
    }
    if (text != m_transitionDetails) {
        m_transitionDetails = text;
        emit transitionDetailsChanged();
    }
}

void FrameProfiler::formatMetrics(bool withDetails) {
    const auto number = [this](const char *key, int precision = 1) {
        return QString::number(m_metrics.value(key).toDouble(), 'f', precision);
    };
    const bool shown = m_metrics.value("visible").toBool();
    const bool idle = m_metrics.value("idle").toBool();
    const auto residentBytes = m_metrics.value("mainProcessResidentBytes").toLongLong();
    const auto cpu = m_metrics.value("mainProcessCpuOneCorePercent").toDouble();
    const bool fgActive = m_metrics.value("fgLayerActive").toBool();
#ifdef Q_OS_LINUX
    // 帧率口径由 sample() 的 headlineFps 决定：插帧真的在出帧时是"渲染+插值"，其余情况
    // 是场景渲染帧。这里只负责让"%2"的状态说明和那个数字对得上，别再自己挑数字。
    const bool fgAvailable = fgActive && m_metrics.value("fgInterpolationAvailable").toBool();
    const bool interpolating = fgAvailable && m_metrics.value("fgInterpolationWanted").toBool();
#else
    // 呈现层接管后 qtFps 已经被替换成它的实测呈现帧率（见 sample()），所以 headline
    // 的结构不用变，变的只是"%2"那段状态说明要讲清楚现在是不是在插值。
#endif
    QString stateLabel;
    if (!fgActive) {
        stateLabel =
            shown ? (idle ? QStringLiteral("按需休眠") : QStringLiteral("活动")) : QStringLiteral("后台");
#ifdef Q_OS_LINUX
    } else if (!fgAvailable) {
#else
    } else if (!m_metrics.value("fgInterpolationAvailable").toBool()) {
#endif
        stateLabel = QStringLiteral("帧生成 · 仅合成");
#ifdef Q_OS_LINUX
    } else if (!interpolating) {
#else
    } else if (!m_metrics.value("fgInterpolationWanted").toBool()) {
#endif
        stateLabel = QStringLiteral("帧生成 · 插值关");
    } else if (!shown) {
        stateLabel = QStringLiteral("后台");
    } else if (idle) {
        stateLabel = QStringLiteral("帧生成 · 按需休眠");
    } else {
#ifdef Q_OS_LINUX
        // 插值帧已经算进前面的数字里了，标签必须写清楚，否则会看成纯渲染帧率。
        stateLabel = QStringLiteral("渲染+插值");
#else
        stateLabel = QStringLiteral("帧生成 · 插值中");
#endif
    }
    const auto headline = QStringLiteral("%1 FPS · %2 · %3")
#ifdef Q_OS_LINUX
                              .arg(number("headlineFps"), stateLabel,
#else
                              .arg(number("qtFps"), stateLabel,
#endif
                                   m_metrics.value("fgPresentMode").toString());
    // 只在真的变了才通知：QML 那边重新求值一次属性、再比一次字符串，都是白付的。
    if (headline != m_headline) {
        m_headline = headline;
        emit headlineChanged();
    }
    if (!withDetails) {
        // 面板收起，或还没到详情刷新间隔：后面几百行拼接一个字符都不必做。
        return;
    }
    // 隐式共享拷贝，只是把旧缓冲的引用计数 +1；后面 `m_details = ...` 会把引用还回去，
    // 不会多复制一次正文。用来在末尾判断"这段文本到底变没变"。
    const auto previousDetails = m_details;
    const auto memory = residentBytes < 0 ? QStringLiteral("不可用")
                                          : QString::number(residentBytes / 1048576., 'f', 1) + " MiB";
    // 帧生成块排在最前：接管呈现后，屏幕上真正发生的是什么只有这几行说得清。
    const bool fgDefault = m_metrics.value("fgDefaultWindow").toBool();
    QString fgDetails;
    if (!fgActive && RhineFg::capability().compiledIn) {
        // 没接管时也给一行：否则用户看不出"这台机器本可以插帧，只是这次走了默认路径"。
        const auto &capability = RhineFg::capability();
        const auto note =
            !capability.presentLayerActive
                ? (capability.reason.isEmpty() ? QStringLiteral("默认呈现路径") : capability.reason)
                : (capability.interpolationAvailable
                       ? QStringLiteral("未开启")
                       : (capability.reason.isEmpty() ? QStringLiteral("暂不可用") : capability.reason));
        fgDetails = QStringLiteral("帧生成        未接管 · %1\n\n").arg(note);
    } else if (fgActive) {
        const auto ready = [this](const char *key) {
            return m_metrics.value(key).toBool() ? QStringLiteral("就绪") : QStringLiteral("等待");
        };
        const auto sizeText = [this](const char *widthKey, const char *heightKey) {
            return QStringLiteral("%1×%2")
                .arg(m_metrics.value(widthKey).toInt())
                .arg(m_metrics.value(heightKey).toInt());
        };
        const auto millis = [&number](const char *key) { return number(key, 2); };
        const auto interpolationState =
            !m_metrics.value("fgInterpolationAvailable").toBool()
                ? QStringLiteral("插值 不可用")
                : (m_metrics.value("fgInterpolationWanted").toBool() ? QStringLiteral("插值 开")
                                                                     : QStringLiteral("插值 关"));
        if (fgDefault) {
            // 默认 QQuickWindow 内补帧：只保留与它相关的数，交换链和离屏耗时归 Qt。
            fgDetails =
                QStringLiteral("帧生成        默认窗口 · %1\n呈现 / 渲染    %2 / %3 FPS · 插值 %4 FPS\n")
                    .arg(interpolationState, number("fgPresentedFps"), number("fgRenderFps"),
                         number("fgInterpolatedFps")) +
                QStringLiteral("输入 / 显示    %1 → %2\n深度 / 运动矢量  %3 / %4\n\n")
                    .arg(sizeText("fgRenderWidth", "fgRenderHeight"),
                         sizeText("fgDisplayWidth", "fgDisplayHeight"), ready("fgDepthReady"),
                         ready("fgMotionVectorsReady"));
        }
        if (!fgDefault) {
            fgDetails =
                QStringLiteral("帧生成        %1 · %2\n呈现 / 渲染    %3 / %4 FPS · 插值 %5 FPS\n")
                    .arg(QStringLiteral("已接管"), interpolationState, number("fgPresentedFps"),
                         number("fgRenderFps"), number("fgInterpolatedFps")) +
                QStringLiteral("每帧耗时      取图 %1 · 场景 %2 · 光流+重建 %3 · 插值 %4 ms\n")
                    .arg(millis("fgAcquireMs"), millis("fgSceneMs"), millis("fgPrepareMs"),
                         millis("fgDispatchMs")) +
                QStringLiteral("              合成 %1 ms · 整帧 %2 ms\n")
                    .arg(millis("fgCompositeMs"), millis("fgFrameMs")) +
                QStringLiteral("交换链        %1 张 · %2 · %3 → %4 · 呈现 %5\n")
                    .arg(number("fgSwapchainImages", 0), m_metrics.value("fgSwapchainFormat").toString(),
                         sizeText("fgRenderWidth", "fgRenderHeight"),
                         sizeText("fgDisplayWidth", "fgDisplayHeight"),
                         m_metrics.value("fgPresentMode").toString())
                // 重建/等待/去重三个数要一起看才算证据：跳过数随帧数增长、等待数不增长，
                // 才说明同尺寸的尺寸同步没有再去等 GPU 空闲。
                + QStringLiteral("重建 / 设备等待 / 尺寸去重  %1 / %2 / %3 次\n")
                      .arg(number("fgSwapchainRecreates", 0), number("fgDeviceIdleWaits", 0),
                           number("fgResizeSkips", 0)) +
                QStringLiteral("深度 / 运动矢量  %1 / %2\n\n")
                    .arg(ready("fgDepthReady"), ready("fgMotionVectorsReady"));
        }
    }
    m_details =
        fgDetails +
        QStringLiteral("场景提交      %1 FPS\nQt 帧间隔 P50 / P95  %2 / %3 ms\n"
                       "P99 / 峰值    %4 / %5 ms\n>33 / 50 / 100 ms   %6 / %7 / %8\n"
                       "逻辑 CPU 均值 / 峰值  %9 / %10 ms\n同步 / 提交 CPU  %11 / %12 ms\n"
                       "主进程 CPU    %13%\n主进程常驻内存  %14\n"
                       "Draw calls / GPU 资源  %15 / %16\n封面 GPU 纹理  %17 MiB")
            .arg(number("sceneFps"), number("gapP50Ms"), number("gapP95Ms"), number("gapP99Ms"))
            .arg(number("gapMaxMs"), number("over33ms", 0), number("over50ms", 0), number("over100ms", 0))
            .arg(number("stepMeanCpuMs", 2), number("stepMaxCpuMs", 2), number("latestSyncCpuMs", 2),
                 number("latestSubmitCpuMs", 2))
            .arg(cpu < 0 ? QStringLiteral("不可用") : number("mainProcessCpuOneCorePercent"), memory,
                 number("gpuDrawCalls", 0), number("gpuResources", 0))
            .arg(QString::number(m_metrics.value("gpuMusicTextureBytes").toDouble() / 1048576., 'f', 1));
    // 提交/等待放在始终显示的详情区，而不是只在 FG 接管时才出现的 fgDetails——
    // 默认呈现路径同样有 begin 等槽与 end 收尾，少一次提交也要能看见。
    m_details += QStringLiteral("\n提交 / 等待    每帧提交 %1 次 · 帧槽等待 %2 ms（P95/P99 %3/%4）\n"
                                "              离屏收尾 %5 ms（P95/P99 %6/%7）")
                     .arg(number("fgSubmitsPerFrame", 0), number("fgSlotWaitMs", 2),
                          number("fgBeginP95Ms", 2), number("fgBeginP99Ms", 2))
                     .arg(number("fgEndMs", 2), number("fgEndP95Ms", 2), number("fgEndP99Ms", 2));
    // 整帧资源账本（本帧 + 滚动峰值 + 重传率 + 预算）。峰值带帧号，便于回查 CSV 的
    // render_frames；预算开关只告警不降级，所以这里显示"上限"而不是"是否已降级"。
    const quint64 budgetMb = m_metrics.value("resourceBudgetMb").toULongLong();
    m_details +=
        QStringLiteral("\n整帧资源      本帧 资源 %1 个 · 纹理 %2 MiB\n"
                       "              峰值（滚动 240 帧） 资源 %3 个 @帧 %4 · "
                       "纹理 %5 MiB @帧 %6\n"
                       "              SRB 新建 %7 个/帧 · 封面纹理上传 %8 次/帧 · "
                       "封面重传率 %9 次/千帧\n"
                       "              预算 %10")
            .arg(number("gpuResources", 0),
                 QString::number(m_metrics.value("gpuMusicTextureBytes").toDouble() / 1048576., 'f', 1),
                 number("gpuResourcesPeak", 0), number("gpuResourcesPeakFrame", 0))
            .arg(QString::number(m_metrics.value("gpuTextureBytesPeak").toDouble() / 1048576., 'f', 1),
                 number("gpuTextureBytesPeakFrame", 0), number("frameBindings", 0),
                 number("frameCoverUploads", 0))
            .arg(number("coverRetransmitPerKFrame", 2),
                 budgetMb ? QStringLiteral("%1 MiB").arg(budgetMb)
                          : QStringLiteral("关（RHINE_RESOURCE_BUDGET_MB）"));
    // GPU 计时状态必须显式写出来：状态不是 ok 时数值列是空的（或上一个可信样本），
    // 只显示数字会让读者把"没测到"当成"GPU 不花时间"——这就是要修的坑。
    const QString gpuTiming = m_metrics.value("gpuTimingStatus").toString();
    QString gpuTimingText;
    if (gpuTiming == QLatin1String("ok")) {
        gpuTimingText = QStringLiteral("%1 ms").arg(number("gpuTimeMs", 2));
    } else if (gpuTiming == QLatin1String("disabled")) {
        gpuTimingText = QStringLiteral("未启用 · 后端支持时间戳，但创建 QRhi / 图形配置时没请求");
    } else if (gpuTiming == QLatin1String("noSample")) {
        gpuTimingText = QStringLiteral("无样本 · 已请求时间戳，这一帧还没有已完成的查询结果");
    } else if (gpuTiming == QLatin1String("unsupported")) {
        gpuTimingText = QStringLiteral("不支持 · 当前图形后端没有时间戳查询能力");
    } else {
        gpuTimingText = QStringLiteral("未知（%1）")
                            .arg(gpuTiming.isEmpty() ? QStringLiteral("没有状态字段") : gpuTiming);
    }
    m_details += QStringLiteral("\n\nGPU 时间  %1").arg(gpuTimingText);
#ifdef Q_OS_DARWIN
    const auto metal = m_metrics.value("metalDiagnostics").toMap();
    const auto describeMetal = [](const QVariantMap &samples) {
        const int count = samples.value("samples").toInt();
        const int missing = samples.value("missing").toInt();
        if (!count) {
            return missing ? QStringLiteral("无有效时间戳（%1 次缺样）").arg(missing)
                           : QStringLiteral("无样本");
        }
        return QStringLiteral("中位数 %1 ms · P95 %2 ms · %3 个样本 · %4 次缺样")
            .arg(samples.value("medianMs").toDouble(), 0, 'f', 2)
            .arg(samples.value("p95Ms").toDouble(), 0, 'f', 2)
            .arg(count)
            .arg(missing);
    };
    const QStringList thermalLevels{
        QStringLiteral("正常"), QStringLiteral("偏高"), QStringLiteral("严重"), QStringLiteral("危急"),
    };
    m_details += QStringLiteral("\nMetal 渲染命令  %1\nMetal 异步插帧命令  %2"
                                "\n系统热状态  %3 · 低电量模式 %4"
                                "\n应用 GPU 功率（W）  Apple 未开放应用级读数")
                     .arg(describeMetal(metal.value("rendering").toMap()),
                          describeMetal(metal.value("asyncInterpolation").toMap()),
                          thermalLevels.value(metal.value("thermalState", -1).toInt(), QStringLiteral("未知")),
                          metal.value("lowPowerMode").toBool() ? QStringLiteral("开") : QStringLiteral("关"));
#endif
    const auto audio = m_metrics.value("audio").toMap();
    const int outputBackend = audio.value("outputBackend").toInt();
    if (outputBackend == 2) {
        const auto codec = quint32(audio.value("sourceCodecFourCC").toDouble());
        const auto rate = audio.value("sourceSampleRateHz").toInt();
        const auto channels = audio.value("sourceChannels").toInt();
        QString trackFormat = QStringLiteral("未提供");
        if (rate > 0 && channels > 0) {
            trackFormat = QStringLiteral("%1 Hz / %2 声道").arg(rate).arg(channels);
        }
        if (codec != 0) {
            QByteArray name;
            for (int shift = 24; shift >= 0; shift -= 8) {
                name.append(char((codec >> shift) & 0xff));
            }
            trackFormat += QStringLiteral(" · %1").arg(QString::fromLatin1(name).trimmed());
        }
        m_details += QStringLiteral("\n\n音频输出链路 · AVPlayer\n源音轨  %1\n进度 / 时长  %2 / %3 ms"
                                    "\n前向缓冲  %4 ms · AVPlayer 错误码  %5")
                         .arg(trackFormat)
                         .arg(audio.value("positionMs").toLongLong())
                         .arg(audio.value("durationMs").toLongLong())
                         .arg(audio.value("nativeBufferedMs").toLongLong())
                         .arg(audio.value("nativeErrorCode").toLongLong());
        if (audio.value("routeSampleRateHz").toDouble() > 0) {
            m_details += QStringLiteral("\n系统路由  %1 Hz / %2 声道")
                             .arg(audio.value("routeSampleRateHz").toInt())
                             .arg(audio.value("routeChannels").toInt());
        } else if (audio.value("outputSystemFormatStatus").toInt() == 1) {
            m_details +=
                QStringLiteral("\n系统流格式  %1")
                    .arg(AudioOutputFormat::describe(audio.value("outputSystemSampleRateHz").toInt(),
                                                     audio.value("outputSystemChannels").toInt(),
                                                     audio.value("outputSystemSampleFormat").toInt()));
        }
        if (audio.contains("routeSpatialAudioEnabled")) {
            m_details += audio.value("routeSpatialAudioEnabled").toBool()
                             ? QStringLiteral("\n系统路由空间音频  已启用")
                             : QStringLiteral("\n系统路由空间音频  未启用");
        }
    } else {
        m_details += QStringLiteral("\n\n音频状态 / 错误码  %1 / %2\n进度 / 时长  %3 / %4 ms\n"
                                    "缓冲  %5% · 解码缓冲  %6\n解码格式  %7 Hz / %8 声道\n"
                                    "输出设备数  %9 · 系统网络状态  %10")
                         .arg(audio.value("mediaStatus").toInt())
                         .arg(audio.value("errorCode").toInt())
                         .arg(audio.value("positionMs").toLongLong())
                         .arg(audio.value("durationMs").toLongLong())
                         .arg(audio.value("bufferProgress").toDouble() * 100, 0, 'f', 0)
                         .arg(audio.value("decodedBuffers").toLongLong())
                         .arg(audio.value("sampleRateHz").toInt())
                         .arg(audio.value("channels").toInt())
                         .arg(audio.value("outputCount").toInt())
                         .arg(audio.contains("networkReachability")
                                  ? QString::number(audio.value("networkReachability").toInt())
                                  : QStringLiteral("未采集"));
        const auto audioFormat = [&](const char *rate, const char *channels, const char *format) {
            return AudioOutputFormat::describe(audio.value(rate).toInt(), audio.value(channels).toInt(),
                                               audio.value(format).toInt());
        };
        const bool outputKnown = audio.value("outputClientFormatStatus").toInt() == 1;
        const bool wasapi = outputBackend == 3;
        QString outputPath =
            outputBackend == 1 ? QStringLiteral("QAudioSink / 系统音频路径") : QStringLiteral("未获取");
        if (wasapi) {
            switch (audio.value("outputShareMode").toInt()) {
            case 1:
                outputPath = QStringLiteral("WASAPI · 共享");
                break;
            case 2:
                outputPath = QStringLiteral("WASAPI · 独占");
                break;
            default:
                outputPath =
                    outputKnown ? QStringLiteral("WASAPI · 模式未获取") : QStringLiteral("WASAPI · 未打开");
                break;
            }
        }
        QString submittedFormat = audioFormat("outputSampleRateHz", "outputChannels", "outputSampleFormat");
        const int validBits = audio.value("outputValidBits").toInt();
        const int containerBits = audio.value("outputContainerBits").toInt();
        if (wasapi && outputKnown && validBits > 0 && containerBits >= validBits &&
            audio.value("outputSampleFormat").toInt() != QAudioFormat::Float) {
            const auto bits =
                validBits == containerBits
                    ? QStringLiteral("PCM %1 位").arg(validBits)
                    : QStringLiteral("PCM %1 位有效 / %2 位容器").arg(validBits).arg(containerBits);
            submittedFormat = QStringLiteral("%1 Hz / %2 / %3 声道")
                                  .arg(audio.value("outputSampleRateHz").toInt())
                                  .arg(bits)
                                  .arg(audio.value("outputChannels").toInt());
        }
        QStringList conversions;
        if (audio.value("outputSampleRateConverted").toBool()) {
            conversions << QStringLiteral("采样率");
        }
        if (audio.value("outputSampleFormatConverted").toBool()) {
            conversions << QStringLiteral("采样格式");
        }
        if (audio.value("outputChannelLayoutConverted").toBool()) {
            conversions << QStringLiteral("声道布局");
        }
        const int resampler = audio.value("outputResampler", -1).toInt();
        const bool preferSource = audio.value("outputPolicy").toInt() == 1;
        m_details +=
            QStringLiteral("\n\n音频输出链路 · %1\n输出  %2\n解码 PCM  %3\n应用提交  %4\n%5  %6\n"
                           "设备首选  %7\n硬件格式  未获取\n")
                .arg(preferSource ? QStringLiteral("保留源格式") : QStringLiteral("跟随系统"), outputPath,
                     audioFormat("sampleRateHz", "channels", "sampleFormat"), submittedFormat,
                     wasapi ? QStringLiteral("系统混音格式") : QStringLiteral("系统当前"),
                     audioFormat("outputSystemSampleRateHz", "outputSystemChannels",
                                 "outputSystemSampleFormat"),
                     audioFormat("outputPreferredSampleRateHz", "outputPreferredChannels",
                                 "outputPreferredSampleFormat"));
        if (audio.value("outputSystemFormatStatus").toInt() == 2) {
            m_details += QStringLiteral("系统路由采样率  %1 Hz / %2 声道（采样格式未知）\n")
                             .arg(audio.value("outputSystemSampleRateHz").toInt())
                             .arg(audio.value("outputSystemChannels").toInt());
        }
        m_details +=
            QStringLiteral("转换  %1 · %2%3\n重采样  %4 · 抖动 %5\n转换均值 / 峰值  %6 / %7 ms\n"
                           "输出缓冲  %8 ms · 欠载 %9\n输出错误 / 重建  %10 / %11\n系统内部转换  未测量")
                .arg(outputKnown
                         ? (conversions.isEmpty() ? QStringLiteral("PCM 格式保持") : conversions.join(" / "))
                         : QStringLiteral("未打开"))
                .arg(preferSource ? QStringLiteral("优先保留音源格式")
                                  : QStringLiteral("匹配系统或设备首选格式"))
                .arg(audio.value("outputFallback").toBool() ? QStringLiteral("（源格式不支持，已回退）")
                                                            : QString())
                .arg(resampler < 0    ? QStringLiteral("未运行")
                     : resampler == 0 ? QStringLiteral("旁路")
                                      : QStringLiteral("SWR / filter_size=64"))
                .arg(audio.value("outputDither").toBool() ? QStringLiteral("TPDF") : QStringLiteral("关"))
                .arg(audio.value("outputResampleMeanMs").toDouble(), 0, 'f', 3)
                .arg(audio.value("outputResampleMaxMs").toDouble(), 0, 'f', 3)
                .arg(audio.value("outputBufferMs").toDouble(), 0, 'f', 1)
                .arg(audio.value("outputUnderruns").toInt())
                .arg(audio.value("outputError").toInt())
                .arg(audio.value("outputRebuilds").toInt());
        const auto wasapiError = quint32(audio.value("outputWasapiError").toInt());
        if (wasapiError != 0) {
            m_details += QStringLiteral("\nWASAPI 错误  0x%1").arg(wasapiError, 8, 16, QLatin1Char('0'));
        }
    }
    // 当前渲染配置：后端取自窗口实际使用的图形 API（不是启动时的选择，回退后也能看出来），
    // 其余取自运行时环境变量——RhiScene 读的是同一份值，所以这里显示的就是真正生效的配置。
    const auto adapter = m_metrics.value("gpuAdapter").toString();
    auto backend = m_metrics.value("gpuBackend").toString();
    if (backend.isEmpty()) {
        backend = graphicsApiName(m_window);
    }
    if (backend.isEmpty()) {
        backend = QStringLiteral("未知");
    }
    const auto aaMode = m_metrics.value("aaModeEffective").toString().toLower();
    const bool supersampling = m_metrics.value("supersampling").toBool();
    const auto aaName = [&aaMode]() -> QString {
        if (aaMode.isEmpty() || aaMode == "off") {
            return QStringLiteral("关闭");
        }
        if (aaMode == "fxaa") {
            return QStringLiteral("FXAA");
        }
        if (aaMode == "ssaa") {
            return QStringLiteral("SSAA 超采样");
        }
        if (aaMode == "msaa") {
            return QStringLiteral("MSAA 多重采样");
        }
        if (aaMode == "taa") {
            return QStringLiteral("TAA 时间抗锯齿");
        }
        // 设置页只有一个 FSR 选项；实际跑的是 FSR3 计算后端还是 EASU/RCAS 片元实现，
        // 由下面附加的引擎标记区分，用户仍然能一眼看出走的是哪一代。
        if (aaMode == "fsr" || aaMode == "fsr1" || aaMode == "fsr3") {
            return QStringLiteral("FSR");
        }
        return aaMode;
    }();
    QString aaLine = supersampling ? QStringLiteral("关闭（超采样模式）") : aaName;
    if (!supersampling && aaMode == "msaa") {
        // 与 RhiScene::msaaSampleCount() 保持同一套默认值：未设置时目标 4x，
        // 实际采样数由设备能力下取（这里只显示目标值，实际值要看画面）。
        const int configured = qEnvironmentVariableIntValue("RHINE_MSAA");
        const int wanted = configured > 1 ? qBound(2, configured, 8) : 4;
        aaLine += QStringLiteral(" %1x").arg(wanted);
        if (configured <= 1) {
            aaLine += QStringLiteral("（自动）");
        }
    } else if (!supersampling && aaMode == "ssaa") {
        aaLine += QStringLiteral(" · 倍率 %1%").arg(qEnvironmentVariableIntValue("RHINE_AA_SCALE"));
    } else if (!supersampling && (aaMode == "fsr" || aaMode == "fsr1" || aaMode == "fsr3")) {
        // 引擎由渲染器写入：fsr3 = FFX 计算后端，shader = EASU/RCAS 片元实现。
        const auto engine = qEnvironmentVariable("RHINE_FSR_ENGINE");
        aaLine += engine == "fsr3" ? QStringLiteral("（FSR3）") : QStringLiteral("（FSR1 EASU/RCAS）");
        // 档位和锐化都直接改变画面，放进监视窗方便和眼睛看到的对照。
        const auto quality = qEnvironmentVariable("RHINE_FSR_QUALITY");
        QString qualityName = QStringLiteral("原生 AA");
        double divisor = 1.;
        if (quality == "super") {
            qualityName = QStringLiteral("超级性能");
            divisor = 3.;
        } else if (quality == "performance") {
            qualityName = QStringLiteral("性能");
            divisor = 2.;
        } else if (quality == "balanced") {
            qualityName = QStringLiteral("平衡");
            divisor = 1.7;
        } else if (quality == "quality") {
            qualityName = QStringLiteral("高质量");
            divisor = 1.5;
        }
        aaLine += QStringLiteral(" · %1 %2x").arg(qualityName).arg(divisor, 0, 'g', 3);
        const int sharpness = qEnvironmentVariableIsEmpty("RHINE_FSR_SHARPNESS")
                                  ? 50
                                  : qEnvironmentVariableIntValue("RHINE_FSR_SHARPNESS");
        aaLine += QStringLiteral(" · 锐化 %1%").arg(sharpness);
    }
#ifdef Q_OS_DARWIN
    if (!supersampling && aaMode == "metalfx") {
        const auto actual = m_engine->renderTelemetry.snapshot().value("implementation").toString();
        aaLine = actual == "metalfx-temporal" ? QStringLiteral("MetalFX 时域抗锯齿 / 超分")
                                              : QStringLiteral("MetalFX 未运行（系统或设备不支持）");
    }
#endif
    const int renderScale = m_metrics.value("renderScalePercent").toInt();
    const int supersample = m_metrics.value("supersample").toInt();
    QString renderLine = QStringLiteral("渲染 %1%").arg(renderScale);
    if (supersample > 1) {
        renderLine += QStringLiteral(" · 超采样 %1x").arg(supersample);
    }
    if (supersampling) {
        renderLine += QStringLiteral(" · AA/帧生成关闭");
    }
    // 这一行既有抗锯齿也有 FSR 超分，所以叫"画质模式"；与上面"渲染后端"等宽以便对齐。
    m_details.prepend(
        QStringLiteral("渲染后端  %1 · GPU 设备  %2\n画质模式  %3 · %4\n")
            .arg(backend, adapter.isEmpty() ? QStringLiteral("未知") : adapter, aaLine, renderLine));
    // 文本真正变了才通知 QML。一次 memcmp 远比一次整段 Text 重排便宜。
    if (m_details != previousDetails) {
        emit detailsChanged();
    }
}

QJsonObject FrameProfiler::environment() const {
    auto backend = graphicsApiName(m_window);
    if (backend.isEmpty()) {
        backend = QStringLiteral("unknown");
    }
    return {{"os", QSysInfo::prettyProductName()},
            {"architecture", QSysInfo::currentCpuArchitecture()},
            {"qt", qVersion()},
            {"logicalCpuCount", QThread::idealThreadCount()},
            {"graphicsApi", backend},
            {"gpuAdapter", m_metrics.value("gpuAdapter").toString()},
            {"windowWidth", m_window ? m_window->width() : 0},
            {"windowHeight", m_window ? m_window->height() : 0},
            {"devicePixelRatio", m_window ? m_window->devicePixelRatio() : 0},
            {"screenRefreshHz", m_window && m_window->screen() ? m_window->screen()->refreshRate() : 0}};
}

/** 手动开启有界采集；与界面可见性解耦，便于记录最小化后的内存释放。 */
bool FrameProfiler::startRecording() {
    if (m_recording || !m_samples.isEmpty()) {
        return false;
    }
#ifdef Q_OS_IOS
    if (m_sharingReport) {
        return false;
    }
#endif
    if (!QDir().mkpath(m_directory)) {
        m_status = QStringLiteral("无法创建诊断目录，请检查文稿目录权限。");
        emit statusChanged();
        emit changed();
        return false;
    }
    // 丢弃打开面板时已有的半个采样区间，让录制从用户按下按钮时开始。
    sample();
#ifdef Q_OS_DARWIN
    RhineRender::setMetalDiagnosticsEnabled(false);
    RhineRender::markMetalDiagnosticsRecording(true);
#endif
    m_recordStartedMs = clock.elapsed();
    m_recordStoppedMs = 0;
    presentNs.store(0, std::memory_order_relaxed);
    {
        QMutexLocker lock(&m_gapMutex);
        m_trace.clear();
        m_omittedTraceFrames = 0;
        m_capture.store(true, std::memory_order_relaxed);
    }
    m_engine->host.playbackDiagnostics.start();
    m_audioReport = {};
    m_recording = true;
    m_status = QStringLiteral("正在收集性能与音频诊断，请复现问题后停止并导出。");
    updateSampling();
    m_engine->host.playbackDiagnostics.record("snapshot", m_engine->host.playbackSnapshot());
    emit recordingChanged();
    emit statusChanged();
    emit changed();
    return true;
}

/** 原子保存有界数值采样；失败时保留内存中的记录，允许用户再次导出。 */
bool FrameProfiler::saveRecording() {
    if (!m_recording && m_samples.isEmpty()) {
        return false;
    }
    if (m_saving) {
        return false;
    }
#ifdef Q_OS_IOS
    // 导出失败后仍可分享上一份报告。分享扩展尚在读取时，不能重试导出并清理旧报告。
    if (m_sharingReport) {
        return false;
    }
#endif
    m_saving = true;
    if (m_recording) {
        sample();
#ifdef Q_OS_DARWIN
        RhineRender::markMetalDiagnosticsRecording(false);
#endif
        m_recordStoppedMs = clock.elapsed();
        m_engine->host.playbackDiagnostics.record("snapshot", m_engine->host.playbackSnapshot());
        m_engine->host.playbackDiagnostics.stop();
        m_audioReport = m_engine->host.playbackDiagnostics.report();
    }
    m_recording = false;
    QJsonArray trace;
    quint64 omitted = 0;
    {
        QMutexLocker lock(&m_gapMutex);
        m_capture.store(false, std::memory_order_relaxed);
        omitted = m_omittedTraceFrames;
        for (const auto &frame : m_trace) {
            trace.append(QJsonArray{(frame.timestampNs / 1000000.) - m_recordStartedMs,
                                    frame.gapNs / 1000000., frame.syncCpuNs / 1000000.,
                                    frame.submitCpuNs / 1000000.});
        }
    }
    const auto name = "rhine-performance-" + QDateTime::currentDateTimeUtc().toString("yyyyMMdd-HHmmss-zzz") +
                      "-" + QUuid::createUuid().toString(QUuid::WithoutBraces) + ".json";
    QSaveFile report(QDir(m_directory).filePath(name));
    const QJsonObject document{
        {"schema", 2},
        {"startedUtc", QDateTime::fromMSecsSinceEpoch(epochMs + m_recordStartedMs, QTimeZone::UTC)
                           .toString(Qt::ISODateWithMs)},
        {"durationMs", m_recordStoppedMs - m_recordStartedMs},
        {"environment", environment()},
        {"notes", "Qt FPS includes overlay repaints. Gaps include idle intervals. CPU is main-process "
                  "single-core percent; RSS excludes Node. Sync/submit are CPU wall time, not GPU time. No "
                  "account, request payload, track, screenshot, URL, IP, raw error, device identity or "
                  "environment-variable content is collected. Audio fields use numeric allowlists."},
        {"samples", m_samples},
        {"audioPlayback", m_audioReport},
        {"frameColumns", QJsonArray{"elapsedMs", "presentGapMs", "syncCpuMs", "submitCpuMs"}},
        {"frames", trace},
        {"omittedTraceFrames", qint64(omitted)}};
    const auto bytes = QJsonDocument(document).toJson(QJsonDocument::Compact);
    if (!report.open(QIODevice::WriteOnly) || report.write(bytes) != bytes.size() || !report.commit()) {
        m_status = QStringLiteral("导出失败，记录已保留；请检查目录权限后点击“重试导出”。");
        m_saving = false;
        updateSampling();
        emit statusChanged();
        emit recordingChanged();
        emit changed();
        return false;
    }
    m_samples = {};
    m_audioReport = {};
    m_engine->host.playbackDiagnostics.clear();
    {
        QMutexLocker lock(&m_gapMutex);
        QList<FrameEvent>().swap(m_trace);
    }
#ifdef Q_OS_IOS
    m_reportPath = report.fileName();
    // 新报告已原子写入。旧报告清理失败只保留其文件，不影响新报告的分享。
    const auto reports = performanceReports(QDir(m_directory));
    for (const auto &previous : reports) {
        if (previous.fileName() != name && !QFile::remove(previous.absoluteFilePath())) {
            qWarning("无法清理旧的性能诊断报告，已保留该文件。");
        }
    }
    m_status = QStringLiteral("诊断收集已完成，可以分享报告。");
#else
    m_status = QStringLiteral("已保存：%1").arg(QFileInfo(report.fileName()).fileName());
#endif
    m_saving = false;
    updateSampling();
    emit statusChanged();
    emit recordingChanged();
    emit changed();
    return true;
}
