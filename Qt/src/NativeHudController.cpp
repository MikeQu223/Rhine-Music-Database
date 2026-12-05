#include <QtGlobal>
#include "fg/FgConfig.h"
#include "GraphicsBackend.h"
#include "NativeHud.h"
#include "AudioCacheCard.h"
#include "UiSoundFeedback.h"
#if RHINE_SENTRY
#include "SentryTelemetry.h"
#endif
#include "PlatformFeatures.h"
#include "MusicData.h"
#include "MusicDiscover.h"
#include "ProviderRegistry.h"
#include "render/RenderModePolicy.h"
#include <QGuiApplication>
#include <QDir>
#include <QJsonDocument>
#include <QPointer>
#include <QStandardPaths>
#include <QStyleHints>
#include <QUrl>
#include <QTimer>
#include <algorithm>
#include <cmath>
#include <utility>

namespace {
int wrap(int value, int count) {
    return count > 0 ? (value % count + count) % count : 0;
}

QString cycle(const QStringList &values, const QString &value) {
    return values.at(wrap(values.indexOf(value) + 1, values.size()));
}

QString decode(const QString &value) {
    return QUrl::fromPercentEncoding(value.toUtf8());
}
}

QStringList NativeHud::downloadQualityChoices() const {
    if (m_downloadTracks.isEmpty()) return {QStringLiteral("auto")};
    QString provider;
    for (const auto &value : m_downloadTracks) {
        const auto id = value.toObject()["provider"].toString();
        if (provider.isEmpty()) provider = id;
        if (provider != id) return {QStringLiteral("auto")};
    }
    QStringList values{QStringLiteral("auto")};
    for (const auto &entry : ProviderRegistry::instance().qualityOptions(provider)) {
        values.append(entry.first);
    }
    return values;
}

QStringList NativeHud::downloadFormatChoices() const {
    QStringList values{QStringLiteral("source")};
    if (!QStandardPaths::findExecutable(QStringLiteral("ffmpeg")).isEmpty()) {
        values << QStringLiteral("mp3") << QStringLiteral("flac") << QStringLiteral("m4a");
    }
    return values;
}

namespace {
QString downloadStatusLabel(const QString &status) {
    static const QHash<QString, QString> labels{{"queued", "等待下载"},
                                                 {"downloading", "下载中"},
                                                 {"encoding", "转换中"},
                                                 {"completed", "已完成"},
                                                 {"failed", "失败"},
                                                 {"cancelled", "已取消"}};
    return labels.value(status, status);
}
}

void NativeHud::downloadPanel(double x, double y, double width) {
    const auto left = x + 53;
    const auto usable = width - 106;
    const auto settingsWidth = std::max(560., usable * 0.57);
    const auto queueLeft = left + settingsWidth + 36;
    const auto queueWidth = std::max(260., usable - settingsWidth - 36);
    constexpr int visibleQueueRows = 8;
    const auto qualities = downloadQualityChoices();
    const auto formats = downloadFormatChoices();
    if (!formats.contains(m_downloadFormat)) m_downloadFormat = QStringLiteral("source");
    if (m_downloadDirectory.isEmpty()) {
        auto downloads = QStandardPaths::writableLocation(QStandardPaths::DownloadLocation);
        if (downloads.isEmpty()) downloads = QDir::homePath() + QStringLiteral("/Downloads");
        m_downloadDirectory = downloads + QStringLiteral("/Rhine Music");
    }
    auto qualityLabel = m_downloadQuality;
    if (qualities.size() > 1) {
        const auto provider = m_downloadTracks.first().toObject()["provider"].toString();
        qualityLabel = m_downloadQuality == "auto" ? QStringLiteral("自动音质")
                                                     : ProviderRegistry::instance().qualityLabel(provider, m_downloadQuality,
                                                                                                 m_downloadQuality);
    } else {
        qualityLabel = QStringLiteral("自动音质（混合音源）");
    }
    const auto formatLabel = m_downloadFormat == "source" ? QStringLiteral("原格式") : m_downloadFormat.toUpper();
    text(QStringLiteral("下载队列：%1 首").arg(m_downloadTracks.size()), left, y + 230, 18, "demibold");
    text(QStringLiteral("输出目录"), left, y + 292, 14, "regular");
    button(fit(m_downloadDirectory, 14, settingsWidth - 190), left, y + 310, settingsWidth - 190, 48,
           "download:directory", 14);
    button(QStringLiteral("选择"), left + settingsWidth - 170, y + 310, 170, 48, "download:directory", 14);
    text(QStringLiteral("音质"), left, y + 392, 14, "regular");
    button(qualityLabel + QStringLiteral("  ↻"), left, y + 410, settingsWidth, 48, "download:quality", 14);
    text(QStringLiteral("输出格式"), left, y + 492, 14, "regular");
    button(formatLabel + QStringLiteral("  ↻"), left, y + 510, settingsWidth, 48, "download:format", 14);
    button(QStringLiteral("%1 包含歌词  ↻").arg(m_downloadIncludeLyrics ? QStringLiteral("☑") : QStringLiteral("☐")),
           left, y + 580, settingsWidth, 48, "download:lyrics", 14);
    text(QStringLiteral("勾选后统一导出同名 .lrc，便于 IINA 等播放器加载。封面只尝试内嵌。"), left,
         y + 632, 13, "regular", 0, ink());
    if (!m_downloadNotice.isEmpty()) text(m_downloadNotice, left, y + 660, 13, "regular", 0, ink());
    button(QStringLiteral("开始下载"), left, y + 700, 180, 48, "download:start", 16, "demibold");
    button(QStringLiteral("取消"), left + 200, y + 700, 140, 48, "download:cancel", 16);

    // 下载队列独立显示在选项右侧。开始下载前展示待处理曲目，开始后切换为任务状态。
    const auto allJobs = m_host->downloadJobs();
    const bool showingJobs = !m_downloadNotice.isEmpty() && allJobs.size() >= m_downloadTracks.size();
    const int queueCount = int(m_downloadTracks.size());
    const auto maximumOffset = std::max(0, queueCount - visibleQueueRows);
    m_downloadQueueOffset = std::clamp(m_downloadQueueOffset, 0, maximumOffset);
    fill(queueLeft, y + 210, queueWidth, 566,
         dark ? QJsonArray{0.22, 0.24, 0.21, 0.45} : QJsonArray{0.86, 0.86, 0.80, 0.72});
    text(QStringLiteral("任务列表"), queueLeft + 18, y + 238, 18, "demibold");
    text(QStringLiteral("%1–%2 / %3")
             .arg(queueCount == 0 ? 0 : m_downloadQueueOffset + 1)
             .arg(std::min(m_downloadQueueOffset + visibleQueueRows, queueCount))
             .arg(queueCount),
         queueLeft + 18, y + 264, 12, "regular", 0, ink());
    button(QStringLiteral("↑"), queueLeft + queueWidth - 96, y + 220, 40, 36, "download:queue-up", 16);
    button(QStringLiteral("↓"), queueLeft + queueWidth - 48, y + 220, 40, 36, "download:queue-down", 16);
    if (queueCount == 0) {
        text(QStringLiteral("没有待下载歌曲"), queueLeft + 18, y + 330, 14, "regular", 0, ink());
    } else {
        for (int row = 0; row < visibleQueueRows && m_downloadQueueOffset + row < queueCount; ++row) {
            const auto index = m_downloadQueueOffset + row;
            const auto track = m_downloadTracks.at(index).toObject();
            const auto top = y + 282 + row * 58;
            const auto job = showingJobs ? allJobs.at(allJobs.size() - queueCount + index).toObject() : QJsonObject{};
            const auto status = showingJobs ? downloadStatusLabel(job["status"].toString()) : QStringLiteral("待开始");
            const auto progress = showingJobs ? std::clamp(job["progress"].toDouble() * 100., 0., 100.) : 0.;
            if (row % 2 == 0) {
                fill(queueLeft + 10, top - 8, queueWidth - 20, 52,
                     dark ? QJsonArray{0.28, 0.30, 0.27, 0.35} : QJsonArray{0.92, 0.92, 0.88, 0.58});
            }
            text(QStringLiteral("%1").arg(index + 1), queueLeft + 18, top + 10, 11, "regular", 0, ink());
            text(fit(track["title"].toString(), 13, queueWidth - 160), queueLeft + 48, top + 8, 13, "regular", 0, ink());
            text(fit(track["artist"].toString(), 10, queueWidth - 160), queueLeft + 48, top + 29, 10, "regular", 0,
                 ink());
            text(QStringLiteral("%1 %2%%").arg(status).arg(progress, 0, 'f', 0), queueLeft + queueWidth - 118, top + 18,
                 10, "regular", 0, ink());
            fill(queueLeft + 48, top + 42, queueWidth - 166, 2,
                 dark ? QJsonArray{0.38, 0.41, 0.35, 1} : QJsonArray{0.73, 0.74, 0.68, 1});
            if (progress > 0.) {
                fill(queueLeft + 48, top + 42, (queueWidth - 166) * progress / 100., 2,
                     dark ? QJsonArray{0.85, 0.68, 0.31, 1} : QJsonArray{0.55, 0.45, 0.22, 1});
            }
        }
    }
    text(QStringLiteral("滚轮或 ↑ ↓ 查看完整队列"), queueLeft + 18, y + 750, 11, "regular", 0, ink());
}

/** 建立原生界面状态与音乐通知；所有延迟动作都绑定控制器生命周期和查询代数。 */
NativeHud::NativeHud(Host *host, Glyphs *glyphs, MusicLibrary *music, HudSceneActions scene, QObject *parent)
    : QObject(parent), m_host(host), m_glyphs(glyphs), m_music(music), m_scene(std::move(scene)),
      m_lyricDisplay(host) {
    m_queueFeedbackTimer.setSingleShot(true);
    connect(&m_queueFeedbackTimer, &QTimer::timeout, this, [this] {
        m_queueFeedback.clear();
        m_host->invalidate();
    });
    connect(&m_lyricDisplay, &LyricPronunciation::Display::changed, this, [this] {
        m_lyricsWidth = 0;
        m_host->invalidate();
    });
    if constexpr (PlatformFeatures::InterfaceSounds) {
        if (!host->offline) {
            m_uiSounds = new UiSoundFeedback(host, &music->player, this);
            connect(music, &MusicLibrary::musicIdentityRequested, m_uiSounds, [this](const QString &key) {
                // 场景和移动列表都在原有选择流程发布唱片身份，重绘和指针位移无需查询音效。
                const auto &selectionFrame = m_music->frame;
                const bool inArchive = modal.isEmpty() && !lyricsMode && !commentsMode &&
                                       !m_music->directoryInfo && selectionFrame.value("mode") == "archive" &&
                                       !selectionFrame.value("viewer").toBool() && !m_music->wantsSongDetails;
                m_uiSounds->observeSelection(key, inArchive);
            });
        }
    }
    connect(host, &Host::pluginInstallConfirmation, this, [this](QJsonObject details) {
        pluginInstall = std::move(details);
        openModal("plugin-install");
    });
    connect(host, &Host::pluginInstallFinished, this, [this](const QString &error) {
        pluginInstall = {};
        pluginManagerMessage = error;
        if (modal == "plugin-install" || !error.isEmpty()) {
            openModal("plugins", modal == "plugin-install");
        }
    });
    connect(host, &Host::downloadsChanged, this, [this] {
        if (modal == "download") m_host->invalidate();
    });
    themeMode = host->preference("theme");
    if (themeMode.isEmpty()) {
        themeMode = "system";
    }
    // 透明主题强制锁定深色界面，启动时同步修正残留的浅色或跟随系统偏好。
    if (host->preference("case-appearance") == "glass") {
        themeMode = "dark";
        if (host->preference("theme") != "dark") {
            host->setPreference("theme", "dark");
        }
    }
    dark = themeMode == "dark" || (themeMode == "system" && host->systemDark());
    // Host 已在系统配色变化时唤醒引擎；在下一帧前更新 HUD 和场景，避免复用旧主题的冻结帧。
    connect(QGuiApplication::styleHints(), &QStyleHints::colorSchemeChanged, this,
            [this](Qt::ColorScheme scheme) {
                const bool systemDark = scheme == Qt::ColorScheme::Dark;
                if (themeMode != "system" || dark == systemDark) {
                    return;
                }
                dark = systemDark;
                if (m_scene.theme) {
                    m_scene.theme(dark);
                }
            });
    reduced = host->preference("motion") == "reduced";
    startupAnimation = host->preference("startup-animation") == "on";
#ifdef Q_OS_DARWIN
    // 设置页仍隐藏同步开关；状态与实际呈现及诊断覆盖保持一致。
    vsync = RhineFg::metalVSyncEnabled();
    // macOS 只有 Metal 后端
    if (host->preference("graphics-backend") != "metal") {
        host->setPreference("graphics-backend", "metal");
    }
#else
    vsync = RhineFg::windowVSyncEnabled(host->preference("vsync"));
#endif
    discRotation = PlatformFeatures::discRotationAvailable() && host->preference("disc-rotation") == "on";
    m_boxedPlayButton = host->preference("play-button-style") == "boxed";
    const auto *textScaleSetting = SettingsSchema::find("text-scale");
    m_interfaceScale =
        PlatformFeatures::textScaleAvailable()
            ? SettingsSchema::read(*textScaleSetting, settingsContext()).canonical.toInt() / 100.
            : 1.;
    if (PlatformFeatures::desktopHudAvailable()) {
        const auto bindTrackAction = [this, host](const QString &key, MusicLibrary::TrackAction &target) {
            const auto *setting = SettingsSchema::find(key);
            const auto apply = [this, setting, &target](const QString &value) {
                const auto mode = SettingsSchema::normalize(*setting, settingsContext(), value);
                target = mode == "details" ? MusicLibrary::TrackAction::Details
                       : mode == "play"    ? MusicLibrary::TrackAction::Play
                                           : MusicLibrary::TrackAction::Preview;
            };
            apply(host->preference(key));
            connect(host, &Host::preferenceChanged, this, [key, apply](const QString &changed, const QString &value) {
                if (changed == key) {
                    apply(value);
                }
            });
        };
        bindTrackAction("archive-disc-action", m_discClickAction);
        bindTrackAction("archive-enter-action", m_enterAction);
        bindTrackAction("archive-track-key-action", m_trackKeyAction);
        bindTrackAction("archive-wheel-action", m_wheelAction);
        bindTrackAction("archive-drag-action", m_dragAction);
        m_columnKeyPlays = host->preference("archive-column-key-action") == "play";
        m_showArchiveTutorial = host->preference("archive-tutorial") != "off";
        connect(host, &Host::preferenceChanged, this, [this](const QString &key, const QString &value) {
            if (key == "archive-column-key-action") {
                m_columnKeyPlays = value == "play";
            } else if (key == "archive-tutorial") {
                m_showArchiveTutorial = value != "off";
                m_host->invalidate();
            }
        });
    }
    connect(host, &Host::preferenceChanged, this,
            [this, textScaleSetting](const QString &key, const QString &value) {
                if (key == "play-button-style") {
                    m_boxedPlayButton = value == "boxed";
                } else if (key == textScaleSetting->binding.preferenceKey &&
                           PlatformFeatures::textScaleAvailable()) {
                    const auto percent =
                        SettingsSchema::normalize(*textScaleSetting, settingsContext(), value).toInt();
                    m_interfaceScale = percent / 100.;
                    m_host->invalidate();
                }
            });
    skipDetailOnSwitch = host->preference("skip-detail-on-switch") == "on";
    music->skipDetailOnSwitch = skipDetailOnSwitch;
    if (PlatformFeatures::desktopHudAvailable() && !PlatformFeatures::isIPad() &&
        host->preference("archive-track-key-action").isEmpty()) {
        host->setPreference("archive-track-key-action", skipDetailOnSwitch ? "play" : "preview");
    }
    bool hasMaskStrength = false;
    const auto savedMaskStrength = host->preference("archive-mask-strength").toInt(&hasMaskStrength);
    if (hasMaskStrength) {
        archiveMaskStrength = std::clamp(savedMaskStrength, 0, 100);
    }
    connect(&host->updater, &AppUpdater::updateAvailable, this, [this] {
        m_music->status = "发现新版本 " + m_host->updater.latestVersion() + "，可在设置中前往发布页面更新";
    });
    connect(music, &MusicLibrary::invalidated, this, &NativeHud::finishPage);
    connect(music, &MusicLibrary::invalidated, this, &NativeHud::ensureSearchFilled);
    connect(music, &MusicLibrary::invalidated, this, &NativeHud::ensureSavedFilled);
    connect(music, &MusicLibrary::invalidated, this, [this] {
        m_likedArchiveCacheDirty = true;
        refreshPlaylistSearchResults();
        QTimer::singleShot(0, this, &NativeHud::ensurePlaylistSearchLoaded);
        QTimer::singleShot(0, this, &NativeHud::continueLikedSort);
    });
    connect(music, &MusicLibrary::invalidated, this,
            [this] { QTimer::singleShot(0, this, &NativeHud::continueSort); });
    m_lyricsControlsTimer.setSingleShot(true);
    m_lyricsControlsTimer.setTimerType(Qt::CoarseTimer);
    connect(&m_lyricsControlsTimer, &QTimer::timeout, this, [this] {
        if (!lyricsMode || !m_responsive.compact() || !modal.isEmpty() || !lyricsControlsVisible) {
            return;
        }
        lyricsControlsVisible = false;
        m_lyricsControlsMotion.set(false, lastTime, reduced);
        m_host->invalidate();
    });
}

/** 歌词模式复用共享播放控制；滚动或操作后重新显示，并重新开始无操作计时。 */
void NativeHud::revealLyricsControls() {
    if (!m_responsive.compact() || !lyricsMode) {
        return;
    }
    const bool wasHidden = !lyricsControlsVisible;
    lyricsControlsVisible = true;
    if (wasHidden) {
        m_lyricsControlsMotion.set(true, lastTime, reduced);
    }
    m_lyricsControlsTimer.start(LyricsControlsHideMs);
    if (wasHidden) {
        m_host->invalidate();
    }
}

/** 页面离开歌词、打开 modal 或窗口隐藏时停止迟到回调。 */
void NativeHud::suspendLyricsControls() {
    m_lyricsControlsTimer.stop();
    lyricsControlsVisible = false;
    m_lyricsControlsMotion.set(false, lastTime, true);
}

void NativeHud::playSurfaceSound(bool opened) {
    if (m_uiSounds && !frame.isEmpty() && !m_responsive.compact()) {
        m_uiSounds->playSurface(opened);
    }
}

void NativeHud::playStartupSound() {
    if (m_uiSounds) {
        m_uiSounds->playStartup();
    }
}

void NativeHud::confirmPluginInitialization(const QString &providerName, std::function<void()> confirmed) {
    confirmTitle = QStringLiteral("已登录 %1").arg(providerName);
    confirmMessage = QStringLiteral("确认后重新初始化并预载资料库信息。");
    confirmLabel = QStringLiteral("开始初始化");
    m_confirm = std::move(confirmed);
    openModal("confirm");
    m_host->invalidate();
}

void NativeHud::openModal(QString kind, bool returning) {
    if (modal == "plugin-install" && kind != modal && !pluginInstall.isEmpty()) {
        pluginInstall = {};
        m_host->cancelPluginInstall();
    }
    m_sortRequest.reset();
    lyricsSourceNotice.clear();
    playlistSearchActive = false;
    if (m_music->isLocal() &&
        QStringList{"login", "quality", "playlist-picker", "playlist-form"}.contains(kind)) {
        return;
    }
    if (m_music->isSiren() && kind == "login") {
        return;
    }
    if (kind == "discover" && m_music->isLocal()) {
        kind = "local";
    }
    if (kind == "discover" && m_music->isSiren()) {
        return;
    }
    if (modal == "confirm" && kind != modal) {
        m_confirm = {};
    }
    if (kind == "search") {
        clearPlaylistSearchScope();
    }
    ++m_searchGeneration;
    if (m_scene.pointer) {
        m_scene.pointer("pointercancel", 0, 0, 0);
        m_scene.pointer("pointerleave", 0, 0, 0);
    }
    rememberSettingsPage();
    stopSettingsFlick();
    stopCompactFlick();
    const bool opening = modal != kind || closing;
    modal = kind;
    if (lyricsMode) {
        suspendLyricsControls();
    }
    if (kind == "player") {
        // 仅唤起时定位当前音轨；后续绘制不抢回用户手动滚动的位置。
        queueOffset = std::max(0, m_music->player.queue.indexOf(m_music->player.current));
    }
    closing = false;
    lyricsSourceNotice.clear();
    // 换页时收起所有下拉块，避免展开状态跨页面残留。
    expandedPreference.clear();
    cacheMessage.clear();
    if (!sentryDiagnosticBusy) {
        sentryDiagnosticMessage.clear();
    }
    motion.set(true, lastTime, reduced);
    if (opening) {
        playSurfaceSound(!returning);
    }
    query.clear();
    listOffset = 0;
    resetResultViews();
    settingsScroll = 0;
    discoverScroll = 0;
    pluginMarketScroll = 0;
    pluginInstalledScroll = 0;
    activeGroup.clear();
    artistTab = "songs";
    categoryPicker = false;
    categoryPage = 0;
    if (kind == "discover" && m_responsive.compact()) {
        m_music->discover->loadSections();
    }
    if (kind == "saved") {
        musicCollection = std::max(1, m_music->selectedLane);
        if (!m_music->laneVisible(musicCollection)) {
            musicCollection = 1;
            for (int lane = 1; lane < m_music->columns.size(); ++lane) {
                if (m_music->laneVisible(lane)) {
                    musicCollection = lane;
                    break;
                }
            }
        }
        if (m_music->lists[musicCollection].isEmpty() && m_music->hasMore[musicCollection]) {
            m_music->cancelPersonalRefresh();
            m_music->loadMoreSource(musicCollection);
        } else if (!m_responsive.compact() || !m_responsive.savedOverview()) {
            m_music->schedulePersonalRefresh(musicCollection);
        } else {
            m_music->cancelPersonalRefresh();
        }
        // 首屏不足一屏时继续补页，滚动列表不再依赖翻页按钮。
        ensureSavedFilled();
    } else {
        m_music->cancelPersonalRefresh();
    }
    if (kind == "search") {
        query = m_music->keyword;
    }
    if (kind == "settings") {
        if (categorizedSettingsOpen()) {
            m_settingsSearch.clear();
            m_settingsMatches.clear();
            settingsScroll = settingsOffsets().value(m_settingsCategory);
            m_settingsFocus = m_settingsFocusByCategory.value(m_settingsCategory);
        }
        // 首次绘制前也先测量内容高度，会话恢复才能按真实上限钳制滚动位置。
        refreshSettingsLayout();
        refreshStorageUsage();
    }
    if (kind == "desktop-lyrics") {
        // 进入页面时重新读取偏好，页面内的修改随后走独立动作。
        desktopLyricsAppearanceLoaded = false;
        desktopLyricsScroll = 0;
        refreshDesktopLyricsLayout();
    }
}

void NativeHud::closeModal() {
    rememberSettingsPage();
    stopSettingsFlick();
    stopCompactFlick();
    if (modal == "plugin-install") {
        m_host->cancelPluginInstall();
        return;
    }
    const bool wasOpen = !modal.isEmpty() && !closing;
    if (shortcuts && modal == "shortcuts") {
        shortcuts->cancelRecording();
    }
    m_sortRequest.reset();
    ++m_searchGeneration;
    if (modal == "login") {
        m_music->cancelLogin();
    }
    if (modal == "confirm") {
        m_confirm = {};
    }
    if (modal == "saved") {
        m_music->cancelPersonalRefresh();
    }
    lyricsSourceNotice.clear();
    closing = true;
    if (lyricsMode && m_responsive.compact()) {
        revealLyricsControls();
    }
    const bool directNavigation =
        m_responsive.compact() && !desktopSettingsOpen() &&
        QStringList{"search", "discover", "settings", "saved"}.contains(modal);
    motion.set(false, lastTime, reduced || directNavigation);
    if (wasOpen) {
        playSurfaceSound(false);
    }
}

void NativeHud::setQuery(QString value, bool submit) {
    stopCompactFlick();
    if (isPlaylistSearchScoped()) {
        m_playlistSearchQuery = value;
        listOffset = 0;
        resetResultViews();
        refreshPlaylistSearchResults();
        ensurePlaylistSearchLoaded();
        m_host->invalidate();
        return;
    }
    if (playlistSearchActive && frame["mode"] == "detail" && m_music->current["kind"] == "playlist") {
        detailQuery = value;
        m_detailSearchCursor = -1;
        trackOffset = 0;
        m_host->invalidate();
        return;
    }
    // ！？ 325 ？！
    if (!m_responsive.compact() && value == QStringLiteral("325")) {
        m_secretKeys.clear();
        ++m_searchGeneration;
        query.clear();
        openHiddenVideo();
        return;
    }
    query = value;
    listOffset = 0;
    resetResultViews();
    activeGroup.clear();
    const auto token = ++m_searchGeneration;
    if (modal == "search") {
        const QPointer<NativeHud> owner(this);
        const auto search = [owner, token, value]() {
            if (!owner || token != owner->m_searchGeneration) {
                return;
            }
            owner->m_music->search(value);
            if (ProviderRegistry::instance().capability(owner->m_music->provider, "resolveLink", false) &&
                value.contains("://")) {
                owner->closeModal();
            }
        };
        if (submit) {
            search();
        } else {
            m_host->schedule(700, search);
        }
    }
}

void NativeHud::setDownloadDirectory(QString path) {
    if (!path.isEmpty()) {
        m_downloadDirectory = QDir::cleanPath(std::move(path));
        m_downloadNotice.clear();
        m_host->invalidate();
    }
}

bool NativeHud::isLikedArchive() const {
    const bool supportsLikedSongs =
        ProviderRegistry::instance().capability(m_music->provider, "likedSongs", false);
    return modal.isEmpty() && !closing && supportsLikedSongs && !m_music->directory &&
           m_music->selectedLane == 1 && m_music->groupLane != 1 && frame["mode"] == "archive";
}

/** 喜欢列表排序前顺序补齐个人分页；失败后停止，不把当前页冒充完整列表。 */
void NativeHud::continueLikedSort() {
    if (!m_likedSortLoading) {
        return;
    }
    if (!isLikedArchive() || m_likedArchiveSort == "none") {
        m_likedSortLoading = false;
        m_likedSortRequestedCount = -1;
        return;
    }
    if (m_music->sourceLoading()) {
        return;
    }
    if (!m_music->hasMore[1]) {
        m_likedSortLoading = false;
        m_likedSortRequestedCount = -1;
        m_host->invalidate();
        return;
    }
    const auto cursor = m_music->likedCursor;
    if (cursor == m_likedSortRequestedCount) {
        m_likedSortLoading = false;
        m_likedSortRequestedCount = -1;
        m_host->invalidate();
        return;
    }
    m_likedSortRequestedCount = cursor;
    m_music->loadMoreSource(1);
    m_host->invalidate();
}

bool NativeHud::isPlaylistSearchScoped() const {
    return modal == "search" && m_playlistSearchScope.has_value();
}

/** 进入共享搜索页，但只把当前歌单目录作为数据边界。 */
void NativeHud::openPlaylistSearch() {
    const auto &music = *m_music;
    const bool likedArchive = isLikedArchive();
    if ((!music.directory || music.directory->item["kind"] != "playlist") && !likedArchive) {
        return;
    }
    const auto directory = likedArchive ? nullptr : music.directory;
    const auto item = likedArchive
                          ? MusicData::item("playlist", "liked", music.columns.value(1), {}, music.provider)
                          : directory->item;
    const auto globalQuery = query;
    openModal("search");
    query = globalQuery;
    m_playlistSearchScope = PlaylistSearchScope{item["key"].toString(item["id"].toString()),
                                                item["id"].toString(),
                                                item["title"].toString(),
                                                directory,
                                                likedArchive ? 1 : -1,
                                                music.provider,
                                                music.accountGeneration()};
    m_playlistSearchQuery.clear();
    m_playlistSearchRequestedCursor = -1;
    m_playlistSearchPagePending = false;
    m_playlistSearchLoadDispatched = false;
    m_playlistSearchLoadFailed = false;
    refreshPlaylistSearchResults();
    ensurePlaylistSearchLoaded();
    m_host->invalidate();
}

void NativeHud::clearPlaylistSearchScope() {
    m_playlistSearchScope.reset();
    m_playlistSearchOrder.clear();
    m_playlistSearchQuery.clear();
    m_playlistSearchStatus.clear();
    m_playlistSearchRequestedCursor = -1;
    m_playlistSearchLoaded = 0;
    m_playlistSearchTotal = 0;
    m_playlistSearchPagePending = false;
    m_playlistSearchLoadDispatched = false;
    m_playlistSearchLoadFailed = false;
    m_playlistSearchLoading = false;
    m_playlistSearchComplete = false;
}

/** 仅在歌单作用域内过滤，不写入全局搜索关键词、结果和历史。 */
void NativeHud::refreshPlaylistSearchResults() {
    if (!m_playlistSearchScope) {
        return;
    }
    const auto directory = m_playlistSearchScope->directory;
    const bool likedArchive = m_playlistSearchScope->lane == 1;
    const bool valid = m_music->provider == m_playlistSearchScope->provider &&
                       m_music->accountGeneration() == m_playlistSearchScope->account &&
                       (likedArchive ? !m_music->directory && m_music->selectedLane == 1
                                     : directory && m_music->directory == directory);
    if (!valid) {
        m_playlistSearchOrder.clear();
        m_playlistSearchStatus = QStringLiteral("歌单上下文已变更，请返回后重试");
        m_playlistSearchLoading = false;
        m_playlistSearchComplete = false;
        m_playlistSearchLoadFailed = true;
        return;
    }
    const auto songs = likedArchive ? m_music->lists[1] : directory->orderedSongs();
    const auto sortField = likedArchive ? m_likedArchiveSort : QStringLiteral("none");
    m_playlistSearchOrder = MusicData::searchOrder(songs, m_playlistSearchQuery, sortField);
    m_playlistSearchLoaded = int(songs.size());
    if (likedArchive) {
        const int likedIdCount = m_music->likedIDs ? int(m_music->likedIDs->size()) : 0;
        m_playlistSearchTotal = std::max({m_music->totals[1], likedIdCount, m_playlistSearchLoaded});
    } else {
        m_playlistSearchTotal = std::max(
            {directory->item["trackCount"].toInt(), int(directory->ids.size()), m_playlistSearchLoaded});
    }
    const bool hasMore = likedArchive ? m_music->hasMore[1] : directory->cursor < directory->ids.size();
    bool metadataMissing = false;
    if (likedArchive) {
        const int likedIdCount = m_music->likedIDs ? int(m_music->likedIDs->size()) : 0;
        const int expected = std::max({m_music->totals[1], likedIdCount, m_playlistSearchLoaded});
        metadataMissing = !hasMore && m_playlistSearchLoaded < expected;
    } else {
        metadataMissing = !hasMore && m_playlistSearchLoaded < directory->ids.size();
    }
    m_playlistSearchComplete = !hasMore && !metadataMissing && !m_playlistSearchLoadFailed;
    m_playlistSearchLoading = hasMore && !m_playlistSearchLoadFailed;
    if (m_playlistSearchLoadFailed) {
        m_playlistSearchStatus = QStringLiteral("已载入 ") + QString::number(m_playlistSearchLoaded) + " / " +
                                 QString::number(m_playlistSearchTotal) +
                                 QStringLiteral(" 首，未能补齐完整歌单");
    } else if (hasMore) {
        m_playlistSearchStatus =
            (likedArchive ? QStringLiteral("正在读取喜欢的歌曲 ") : QStringLiteral("正在读取完整歌单 ")) +
            QString::number(m_playlistSearchLoaded) + " / " + QString::number(m_playlistSearchTotal);
    } else if (metadataMissing) {
        m_playlistSearchStatus = QStringLiteral("已读取 ") + QString::number(m_playlistSearchLoaded) + " / " +
                                 QString::number(m_playlistSearchTotal) +
                                 QStringLiteral(" 首，部分曲目元数据不可用");
    } else if (m_playlistSearchQuery.trimmed().isEmpty()) {
        m_playlistSearchStatus = QStringLiteral("输入歌曲、歌手或专辑名称");
    } else if (m_playlistSearchOrder.isEmpty()) {
        m_playlistSearchStatus = QStringLiteral("没有匹配的歌曲");
    } else {
        m_playlistSearchStatus = QStringLiteral("找到 ") + QString::number(m_playlistSearchOrder.size()) +
                                 QStringLiteral(" 首 · 共 ") + QString::number(m_playlistSearchLoaded) +
                                 QStringLiteral(" 首");
    }
}

/** 顺序补齐歌单 ID；同一游标失败后停止，避免空页或错误造成持续请求。 */
void NativeHud::ensurePlaylistSearchLoaded() {
    if (!isPlaylistSearchScoped() || !m_playlistSearchScope) {
        return;
    }
    const auto directory = m_playlistSearchScope->directory;
    const bool likedArchive = m_playlistSearchScope->lane == 1;
    const bool valid = m_music->provider == m_playlistSearchScope->provider &&
                       m_music->accountGeneration() == m_playlistSearchScope->account &&
                       (likedArchive ? !m_music->directory && m_music->selectedLane == 1
                                     : directory && m_music->directory == directory);
    if (!valid || m_playlistSearchLoadFailed) {
        return;
    }
    const bool hasMore = likedArchive ? m_music->hasMore[1] : directory->cursor < directory->ids.size();
    if (!hasMore) {
        m_playlistSearchPagePending = false;
        m_playlistSearchLoadDispatched = false;
        m_playlistSearchRequestedCursor = -1;
        refreshPlaylistSearchResults();
        return;
    }
    if (likedArchive ? m_music->sourceLoading() : m_music->directoryLoading) {
        m_playlistSearchPagePending = true;
        refreshPlaylistSearchResults();
        return;
    }
    if (m_playlistSearchPagePending && !m_playlistSearchLoadDispatched) {
        return;
    }
    const int progress = likedArchive ? m_music->likedCursor : directory->cursor;
    if (m_playlistSearchPagePending && progress == m_playlistSearchRequestedCursor) {
        m_playlistSearchLoadFailed = true;
        m_playlistSearchPagePending = false;
        m_playlistSearchLoadDispatched = false;
        refreshPlaylistSearchResults();
        m_host->invalidate();
        return;
    }
    m_playlistSearchRequestedCursor = progress;
    m_playlistSearchPagePending = true;
    m_playlistSearchLoadDispatched = false;
    const auto key = m_playlistSearchScope->key;
    const auto provider = m_playlistSearchScope->provider;
    const auto account = m_playlistSearchScope->account;
    const QPointer<NativeHud> owner(this);
    QTimer::singleShot(0, this, [owner, directory, key, provider, account, likedArchive] {
        if (!owner || !owner->isPlaylistSearchScoped() || !owner->m_playlistSearchScope ||
            owner->m_playlistSearchScope->key != key || owner->m_music->provider != provider ||
            owner->m_music->accountGeneration() != account ||
            (likedArchive ? owner->m_music->directory || owner->m_music->selectedLane != 1
                          : owner->m_music->directory != directory || owner->m_music->directoryLoading)) {
            return;
        }
        owner->m_playlistSearchLoadDispatched = true;
        if (likedArchive) {
            owner->m_music->loadMoreSource(1);
        } else {
            owner->m_music->loadDirectoryPage();
        }
    });
    refreshPlaylistSearchResults();
}

// ！？ 325 ？！
void NativeHud::openHiddenVideo() {
    m_host->open(QStringLiteral("https://www.bilibili.com/video/BV1GkosY6EGp/"));
}

void NativeHud::form(QJsonObject fields) {
    if (modal == "login" && m_music->loginMethod == "phone" && fields["account"].isString() &&
        fields["captcha"].isString() && fields["account"].toString().size() <= 100 &&
        fields["captcha"].toString().size() <= 8) {
        m_music->captchaLogin(fields["account"].toString(), fields["captcha"].toString());
    }
    if (modal == "playlist-form" && fields["name"].isString()) {
        const QPointer<NativeHud> owner(this);
        const auto token = m_searchGeneration;
        m_music->playlistForm(formKind, fields["name"].toString(), formPID, [owner, token](bool ok) {
            if (ok && owner && owner->m_searchGeneration == token && owner->modal == "playlist-form") {
                owner->closeModal();
            }
        });
    }
}

/** 查询分组只缓存当前修订；原始索引保留给资料库选择，合唱曲目可进入多个组。 */
QVector<NativeHud::Row> NativeHud::rows(int lane) {
    if (lane < 0 || lane >= 5) {
        return {};
    }
    const auto filter = modal == "saved" ? query.toLower() : QString();
    const auto key = QString::fromUtf8(
        QJsonDocument(QJsonArray{lane, m_music->provider, double(m_music->accountGeneration()),
                                 m_music->lists[lane].size(), filter, groupBy, activeGroup})
            .toJson(QJsonDocument::Compact));
    if (key == m_rowsKey && m_rowsSource == m_music->lists[lane]) {
        return m_rows;
    }
    QVector<Row> values;
    for (int index = 0; index < m_music->lists[lane].size(); ++index) {
        const auto value = m_music->lists[lane].at(index).toObject();
        const auto title = value["title"].toString() + value["artist"].toString() + value["id"].toString();
        if (filter.isEmpty() || title.toLower().contains(filter)) {
            values.append({index, value, {}});
        }
    }
    const bool songs = std::any_of(values.cbegin(), values.cend(),
                                   [](const Row &row) { return row.value["kind"] == "song"; });
    if (groupBy != "none" && songs) {
        QVector<Row> groups;
        QVector<QVector<Row>> entries;
        QHash<QString, int> indices;
        for (const auto &row : values) {
            const auto value = row.value;
            if (value["kind"] != "song") {
                continue;
            }
            QVector<QPair<QString, QString>> labels;
            if (groupBy == "artist") {
                for (const auto &entry : value["artists"].toArray()) {
                    const auto artist = entry.toObject();
                    const auto id = artist["id"].toString();
                    const auto name = artist["name"].toString();
                    labels.append({id.isEmpty() ? "name:" + name : "artist:" + id, name});
                }
                if (labels.isEmpty()) {
                    auto name = value["artist"].toString();
                    labels.append({"name:" + name, name.isEmpty() ? "未知歌手" : name});
                }
            } else {
                const auto id = value["albumID"].toString();
                const auto album = value["album"].toString();
                labels.append({id.isEmpty() ? "album-name:" + album : "album:" + id,
                               album.isEmpty() ? "未知专辑" : album});
            }
            QSet<QString> seen;
            for (const auto &[label, title] : labels) {
                if (seen.contains(label)) {
                    continue;
                }
                seen.insert(label);
                if (!indices.contains(label)) {
                    indices.insert(label, groups.size());
                    groups.append(
                        {-1,
                         {{"kind", "group"}, {"key", label}, {"title", title}, {"album", "点击展开分组"}},
                         {}});
                    entries.append(QVector<Row>{});
                }
                const auto index = indices[label];
                entries[index].append(row);
                groups[index].indices.append(row.index);
            }
        }
        for (auto &group : groups) {
            group.value["id"] = QString::number(group.indices.size());
            group.value["artist"] = QString::number(group.indices.size()) + " 首已载入";
        }
        if (activeGroup.isEmpty()) {
            values = groups;
        } else {
            values = entries.value(indices.value(activeGroup, -1));
            if (m_music->groupLane == lane) {
                m_music->groupIndices.clear();
                for (const auto &row : values) {
                    m_music->groupIndices.append(row.index);
                }
            }
        }
    }
    m_rowsKey = key;
    m_rowsSource = m_music->lists[lane];
    m_rows = values;
    return values;
}

/** 分页等待音乐状态通知；弹窗、来源或查询变化后丢弃原来的翻页目标。 */
void NativeHud::pageResults(int direction) {
    if (closing || !QStringList{"search", "saved"}.contains(modal)) {
        return;
    }
    const auto lane = modal == "saved" ? musicCollection : 0;
    const auto desired = std::max(0, listOffset + direction * 5);
    m_page = Page{modal, lane, m_searchGeneration, desired};
    const bool loading = lane == 0 ? m_music->searchLoading : m_music->sourceLoading();
    if (direction > 0 && desired > std::max(0, int(rows(lane).size()) - 5) && m_music->hasMore[lane] &&
        !loading) {
        m_music->loadMoreSource(lane);
    }
    finishPage();
}

void NativeHud::finishPage() {
    if (!m_page) {
        return;
    }
    const auto page = *m_page;
    if (modal != page.modal || closing || m_searchGeneration != page.generation ||
        (modal == "saved" && page.lane != musicCollection)) {
        m_page.reset();
        return;
    }
    const bool loading = page.lane == 0 ? m_music->searchLoading : m_music->sourceLoading();
    if (loading) {
        return;
    }
    m_page.reset();
    listOffset = std::min(page.desired, std::max(0, int(rows(page.lane).size()) - 5));
}

void NativeHud::playerAction(const QStringList &parts) {
    auto &music = *m_music;
    auto &player = music.player;
    const auto name = parts.value(1);
    const auto value = parts.value(2).toDouble();
    const auto index = int(value);
    if (name == "mv" && PlatformFeatures::MusicVideo) {
        emit mvRequested();
    } else if (name == "lyrics" || name == "detail") {
        if (!player.current.isEmpty()) {
            const bool surfaceWasOpen = !modal.isEmpty() && !closing;
            const bool previousLyrics = lyricsMode;
            const bool previousComments = commentsMode;
            modal.clear();
            closing = false;
            commentsMode = false;
            lyricsMode = name == "lyrics" ? !lyricsMode : false;
            if (lyricsMode) {
                lyricsControlsVisible = true;
                m_lyricsControlsMotion.set(true, lastTime, reduced);
            } else {
                suspendLyricsControls();
            }
            m_lyricsBrowse.reset();
#ifdef Q_OS_LINUX
            // 歌词与详情入口都应打开当前播放歌曲；歌词额外标记跟随，
            // 让 followPlayback 在唱片架总览下也愿意落到歌曲详情。
            music.followPlaybackForLyrics = lyricsMode;
#endif
            music.followPlayback(player.current);
            m_scene.mode("detail");
            if (lyricsMode != previousLyrics) {
                playSurfaceSound(lyricsMode);
            } else if ((surfaceWasOpen || previousComments) && frame["mode"] == "detail") {
                playSurfaceSound(false);
            }
            frame["mode"] = "detail";
        }
    } else if (name == "lyrics-close") {
        if (lyricsMode) {
            playSurfaceSound(false);
        }
        lyricsMode = false;
        suspendLyricsControls();
    } else if (name == "lyrics-cantonese") {
        m_lyricDisplay.toggleCantoneseOverride();
    } else if (name == "lyrics-pronunciation") {
        m_lyricDisplay.cyclePronunciation();
    } else if (name == "lyrics-translation") {
        m_lyricDisplay.toggleTranslation();
    } else if (name == "lyrics-follow") {
        m_lyricsBrowse.reset();
    } else if (name == "lyrics-offset") {
        if (modal == "lyrics-offset" && !closing) {
            closeModal();
        } else {
            openModal("lyrics-offset");
        }
    } else if (name == "lyrics-earlier" || name == "lyrics-later") {
        player.lyrics.adjustOffset(name == "lyrics-earlier" ? 200 : -200);
    } else if (name == "lyrics-reset") {
        player.lyrics.resetOffset();
    } else if (name == "lyrics-apply-global") {
        player.lyrics.applyGlobalOffset();
    } else if (name == "lyrics-sources" &&
               (player.current.value("provider") == "local" || player.current.value("provider") == "siren")) {
        if (modal == "lyrics-source" && !closing) {
            closeModal();
        } else {
            openModal("lyrics-source");
        }
    } else if (name == "lyrics-source" &&
               (player.current.value("provider") == "local" || player.current.value("provider") == "siren")) {
        const auto targetSource = parts.value(2);
        if (player.current.value("provider") == "siren" && targetSource == "netease" &&
            !player.lyrics.hasNeteaseLyrics()) {
            // 未安装网易云插件时停留在来源弹窗并给出安装提示，同时保持塞壬官方歌词源。
            lyricsSourceNotice = QStringLiteral("需要安装网易云音乐插件");
        } else {
            lyricsSourceNotice.clear();
            player.lyrics.selectLocalSource(player.current, targetSource);
            m_lyricsBrowse.reset();
            closeModal();
        }
    } else if (name == "lyrics-retry") {
        if (!player.current.isEmpty()) {
            player.lyrics.load(player.current, true);
        }
    } else if (name == "lyric-line") {
        const auto document = player.lyrics.document();
        const auto lines = document["lines"].toArray();
        if (index >= 0 && index < lines.size() && player.state["seekable"].toBool()) {
            const auto position = lines.at(index).toObject()["startMs"].toDouble() -
                                  document["offsetMs"].toDouble() - player.lyrics.offsetMs;
            m_host->mediaControl("seek", std::clamp(position, 0.0, player.state["duration"].toDouble()));
            m_lyricsBrowse.reset();
        }
    } else if (name == "open") {
        if (modal == "player" && !closing) {
            closeModal();
        } else {
            openModal("player");
        }
    } else if (name == "toggle") {
        player.toggle();
    } else if (name == "prev" || name == "next") {
        player.next(name == "prev" ? -1 : 1);
    } else if (name == "seek" || name == "seek-fraction") {
        player.seek(name == "seek" ? value / 20 : value);
    } else if (name == "volume" || name == "volume-fraction") {
        player.volume(name == "volume" ? value / 10 : value);
    } else if (name == "mode") {
        const auto requested = parts.value(2);
        const QStringList modes{"off", "all", "one", "shuffle"};
        if (requested.isEmpty()) {
            player.setMode(cycle(modes, player.mode));
        } else if (modes.contains(requested)) {
            player.setMode(requested);
        }
    } else if (name == "queue") {
        if (index >= 0 && index < player.queue.size()) {
            player.play(player.queue.at(index), std::nullopt, index);
        }
    } else if (name == "remove") {
        player.remove(index);
    } else if (name == "clear") {
        player.clearUpcoming();
    } else if (name == "official") {
        music.playOfficial(player.current);
    } else if (name == "download") {
        if (PlatformFeatures::DesktopWindowControls && !player.current.isEmpty()) {
            m_downloadTracks = QJsonArray{player.current};
            m_downloadDirectory.clear();
            m_downloadQuality = QStringLiteral("auto");
            m_downloadFormat = QStringLiteral("source");
            m_downloadIncludeLyrics = true;
            m_downloadNotice.clear();
            m_downloadQueueOffset = 0;
            openModal("download");
        }
    } else if (name == "download-queue") {
        const auto tracks = player.queue.items();
        if (PlatformFeatures::DesktopWindowControls && !tracks.isEmpty()) {
            m_downloadTracks = tracks;
            m_downloadDirectory.clear();
            m_downloadQuality = QStringLiteral("auto");
            m_downloadFormat = QStringLiteral("source");
            m_downloadIncludeLyrics = true;
            m_downloadNotice.clear();
            m_downloadQueueOffset = 0;
            openModal("download");
        }
    } else if (name == "download-track") {
        const auto row = parts.value(2).toInt();
        const auto track = player.queue.at(row);
        if (PlatformFeatures::DesktopWindowControls && !track.isEmpty()) {
            m_downloadTracks = QJsonArray{track};
            m_downloadDirectory.clear();
            m_downloadQuality = QStringLiteral("auto");
            m_downloadFormat = QStringLiteral("source");
            m_downloadIncludeLyrics = true;
            m_downloadNotice.clear();
            m_downloadQueueOffset = 0;
            openModal("download");
        }
    }
}

/** 动作字符串保持原有输入协议，控制器直接更新原生音乐状态和场景。 */
void NativeHud::action(QString value) {
    stopSettingsFlick();
    stopCompactFlick();
    if (value == "settings" && compactSettingsOpen() && !closing &&
        (!m_settingsShowCategories || !m_settingsSearch.isEmpty())) {
        value = "settings:index";
    }
    if (modal == "settings" && !closing) {
        if (value.startsWith("expand:")) {
            const auto id = value.mid(7);
            m_settingsFocus = value;
            const bool expanding = expandedPreference != id;
            setExpandedPreference(expanding ? id : QString());
            if (compactSettingsOpen() && expanding) {
                m_settingsTarget = id;
            }
            return;
        }
        if (value.startsWith("settings:options-from:")) {
            settingsOptionOffset = std::max(0, value.sliced(QStringLiteral("settings:options-from:").size()).toInt());
            return;
        }
        const bool inlineOption = compactSettingsOpen() && !expandedPreference.isEmpty() &&
            std::any_of(hits.cbegin(), hits.cend(), [&value](const auto &entry) {
                const auto hit = entry.toObject();
                return hit["radio"].toBool() && hit["action"].toString() == value;
            });
        if (!inlineOption) {
            setExpandedPreference({});
        }
        if (value == "settings:dismiss-options") {
            return;
        }
    }
#if RHINE_SENTRY
    if (value == "sentry:diagnose") {
        RhineSentry::action(value);
        runSentryDiagnostic();
        return;
    }
    if (value == QLatin1String(RhineSentry::ConsentKey)) {
        if (RhineSentry::preferenceEnabled(m_host->preference(value))) {
            m_host->setPreference(value, QString::fromLatin1(RhineSentry::DisabledPreference));
        } else {
            const auto consent = RhineSentry::newConsent();
            if (!consent.isEmpty()) {
                m_host->setPreference(value, consent);
                // 远端遥测与本地 Crashpad 互斥，开启遥测时强制关闭调试模式。
                m_host->setPreference("debug-mode", QStringLiteral("off"));
            }
        }
        m_host->invalidate();
        return;
    }
    RhineSentry::action(value);
#endif
    if ((value == "disc-rotation" || value.startsWith("disc-rotation:")) &&
        !PlatformFeatures::discRotationAvailable()) {
        return;
    }
    if (m_responsive.compact() && lyricsMode && modal.isEmpty() &&
        (value.startsWith("player:") || value.startsWith("mobile:lyrics"))) {
        revealLyricsControls();
    }
    if (m_responsive.compact() && value == "mobile:playlist-search") {
        openPlaylistSearch();
        return;
    }
    if (m_responsive.compact() && value == "mobile:playlist-sort") {
        const QStringList fields{"none", "title", "artist", "album", "reverse"};
        if (m_music->directory && m_music->directory->item["kind"] == "playlist") {
            const auto &folder = *m_music->directory;
            const auto field = folder.sortField == "none" && folder.sortDescending
                                   ? QStringLiteral("reverse") : folder.sortField;
            const auto current = fields.indexOf(field);
            action("music:sort:detail:" + fields.value((current + 1) % fields.size()) + ":forward");
        } else if (isLikedArchive()) {
            const auto current = fields.indexOf(m_likedArchiveSort);
            m_likedArchiveSort = fields.value((current + 1) % fields.size());
            m_likedArchiveCacheDirty = true;
            m_likedSortLoading = m_likedArchiveSort != "none";
            m_likedSortRequestedCount = -1;
            continueLikedSort();
            m_host->invalidate();
        }
        return;
    }
    if (m_responsive.compact() && isPlaylistSearchScoped() && value.startsWith("music:result:")) {
        const auto parts = value.split(':');
        bool indexValid = false;
        bool laneValid = false;
        const auto lane = parts.value(2).toInt(&laneValid);
        const auto index = parts.value(3).toInt(&indexValid);
        const bool played = laneValid && indexValid &&
                            (lane == 0 ? m_music->playDirectoryIndex(index)
                                       : lane == 1 && m_music->playSourceIndex(1, index));
        if (played) {
            closeModal();
        }
        return;
    }
    if (m_responsive.compact() && value.startsWith("mobile:play-collection:")) {
        const auto json =
            QUrl::fromPercentEncoding(value.mid(QString("mobile:play-collection:").size()).toUtf8());
        m_music->playCollection(QJsonDocument::fromJson(json.toUtf8()).object());
        return;
    }
    if (m_responsive.compact() && value.startsWith("mobile:play-discover:")) {
        const auto target = value.mid(QString("mobile:play-discover:").size()).split(':');
        if (target.size() >= 2) {
            const auto displaySection = target.value(0);
            const auto source = displaySection == "featured" || displaySection == "recommended"
                                    ? QStringLiteral("playlists")
                                    : displaySection;
            m_music->discover->playSection(source, target.value(1).toInt());
        }
        return;
    }
    if (m_responsive.compact() && value.startsWith("mobile:lyrics-drag:")) {
        m_mobileTransition.drag(value.mid(19).toDouble());
        return;
    }
    if (m_responsive.compact() && value == "mobile:lyrics-release") {
        if (m_mobileTransition.release()) {
            playerAction({"player", "lyrics-close"});
        }
        return;
    }
    if (m_responsive.compact() && value.startsWith("mobile:comments-drag:")) {
        m_mobileTransition.drag(value.mid(21).toDouble());
        return;
    }
    if (m_responsive.compact() && value == "mobile:comments-release") {
        if (m_mobileTransition.release()) {
            commentsMode = false;
        }
        return;
    }
    if (value == "music:comments") {
        if (!m_music->commentsAvailable()) {
            return;
        }
        m_responsive.handleAction(value);
        commentsTrackKey = CommentsController::trackKey(m_music->current);
        commentsScroll = 0;
        commentsContentBottom = 0;
        lyricsMode = false;
        m_lyricsControlsTimer.stop();
        lyricsControlsVisible = false;
        if (!m_responsive.compact() && tab != "comments") {
            commentsReturnTab = tab;
            tab = "comments";
        }
        if (!commentsMode) {
            playSurfaceSound(true);
        }
        commentsMode = true;
        m_music->comments.load(m_music->current);
        return;
    }
    if (value == "music:comments-close") {
        if (commentsMode) {
            playSurfaceSound(false);
        }
        commentsMode = false;
        if (!m_responsive.compact()) {
            tab = commentsReturnTab.isEmpty() || commentsReturnTab == "comments" ? "overview"
                                                                                 : commentsReturnTab;
        }
        commentsScroll = 0;
        return;
    }
    if (m_responsive.compact() && value == "mobile:play-archive") {
        m_music->playDirectory(true);
        return;
    }

    if (m_responsive.compact() && value.startsWith("mobile:source:")) {
        bool valid = false;
        const int lane = value.mid(14).toInt(&valid);
        if (valid && m_music->sourceOrder().contains(lane)) {
            m_music->showSource(lane);
        }
        return;
    }
    if (m_responsive.handleAction(value)) {
        if (value == "mobile:mine") {
            m_music->cancelPersonalRefresh();
        }
        return;
    }
    if (m_responsive.compact() && (value == "mobile:history" || value == "mobile:artists")) {
        m_pendingDiscoverSection =
            value == "mobile:history" ? QStringLiteral("history") : QStringLiteral("artists");
        openModal("discover");
        return;
    }
    if (m_responsive.compact() && value == "mobile:play-liked") {
        m_music->showSource(1);
        m_music->playDirectory(true);
        return;
    }
    if (m_responsive.compact() && value == "mobile:search-submit") {
        setQuery(query, true);
        return;
    }
    if (value == "menu") {
        if (closing) {
            return;
        }
        if (modal.isEmpty()) {
            openModal("settings");
        } else {
            closeModal();
        }
        return;
    }
    if (value == "home") {
        lyricsMode = false;
        suspendLyricsControls();
        commentsMode = false;
        playlistSearchActive = false;
        detailQuery.clear();
        if (!modal.isEmpty()) {
            closeModal();
        }
        if (m_scene.viewer) {
            m_scene.viewer("close");
        }
        auto &music = *m_music;
        while (music.directory) {
            const auto current = music.directory;
            music.leaveDirectory();
            if (music.directory == current) {
                break;
            }
        }
        m_scene.mode("archive");
        return;
    }
    if ((!PlatformFeatures::LocalMusic && (value.startsWith("local:") || value == "provider:local")) ||
        (!PlatformFeatures::OfficialPlayback &&
         (value == "music:official" || value == "player:official" || value == "music:activate")) ||
        (!PlatformFeatures::ApplicationVolume && value.startsWith("player:volume"))) {
        return;
    }
    if (categorizedSettingsOpen() && !closing && categorizedSettingsAction(value)) {
        return;
    }
    if (modal == "settings" && !closing &&
        (value == "settings:scroll-up" || value == "settings:scroll-down")) {
        const auto movement = value == "settings:scroll-down" ? 120. : -120.;
        settingsScroll =
            HudScroll::clampOffset(settingsScroll + movement, settingsContentBottom - SettingsViewportTop,
                                   SettingsViewportBottom - SettingsViewportTop);
        return;
    }
    if (value == "settings:restore-defaults") {
        restoreSettingsDefaults();
        return;
    }
    if (value.startsWith("desktop-lyrics:")) {
        if constexpr (PlatformFeatures::DesktopLyrics) {
            applyDesktopLyricsAction(value);
        }
        return;
    }
#ifdef Q_OS_MACOS
    if (value.startsWith("menu-bar-lyrics:")) {
        applyMenuBarLyricsAction(value);
        return;
    }
#endif
    if (value.startsWith("shortcuts:")) {
        applyShortcutAction(value);
        return;
    }
    if (value.startsWith("audio-cache:")) {
        applyAudioCacheAction(value);
        return;
    }
    if (value.startsWith("download:")) {
        const auto name = value.mid(QStringLiteral("download:").size());
        if (name == "directory") {
            emit downloadDirectoryRequested();
        } else if (name == "quality") {
            const auto choices = downloadQualityChoices();
            if (!choices.isEmpty()) m_downloadQuality = cycle(choices, m_downloadQuality);
            m_host->invalidate();
        } else if (name == "format") {
            const auto choices = downloadFormatChoices();
            if (!choices.isEmpty()) m_downloadFormat = cycle(choices, m_downloadFormat);
            m_host->invalidate();
        } else if (name == "lyrics") {
            m_downloadIncludeLyrics = !m_downloadIncludeLyrics;
            m_host->invalidate();
        } else if (name == "start") {
            if (!m_downloadTracks.isEmpty()) {
                m_host->startDownloads(m_downloadTracks, m_downloadDirectory, m_downloadQuality, m_downloadFormat,
                                        m_downloadIncludeLyrics);
                m_downloadNotice = QStringLiteral("已加入下载队列，可在此查看进度。");
                m_host->invalidate();
            }
        } else if (name == "cancel") {
            m_host->cancelDownloads();
            m_downloadNotice = QStringLiteral("已请求取消当前下载。");
            m_host->invalidate();
        } else if (name == "queue-up" || name == "queue-down") {
            const auto maximum = std::max(0, int(m_downloadTracks.size()) - 8);
            m_downloadQueueOffset = std::clamp(m_downloadQueueOffset + (name == "queue-down" ? 1 : -1), 0, maximum);
            m_host->invalidate();
        }
        return;
    }
    if (value.startsWith("setting:")) {
        // Schema 控件使用 setting:<id>:<value> 写入；旧版动作字符串仍由各自分支处理。
        const auto rest = value.mid(8);
        const auto colon = rest.indexOf(':');
        if (colon > 0) {
            applySettingValue(rest.left(colon), rest.mid(colon + 1));
        }
        return;
    }

    if (value.startsWith("update:")) {
        auto &updater = m_host->updater;
        if (value == "update:check") {
            updater.check();
        } else if (value == "update:cancel") {
            updater.cancel();
        } else if (value == "update:release") {
            updater.openRelease();
        } else if (value == "update:auto") {
            const bool enabled = m_host->preference("auto-update") != "off";
            m_host->setPreference("auto-update", enabled ? "off" : "on");
        }
        return;
    }
    if (value == "history:clear") {
        m_music->clearHistory([owner = QPointer(this)](QJsonArray items) {
            if (!owner) {
                return;
            }
            bool success = items.size() == 2;
            for (const auto &item : items) {
                success &= item.toObject()["status"] == "cleared";
            }
            owner->cacheMessage = success ? QStringLiteral("历史已清除") : QStringLiteral("历史清理未完成");
            owner->m_host->invalidate();
        });
        return;
    }
    if (value == "cache:clear") {
        cacheMessage = QStringLiteral("正在清理…");
        m_music->clearCaches([owner = QPointer(this)](QJsonArray items) {
            if (!owner) {
                return;
            }
            QStringList errors;
            bool deferred = false;
            qint64 releasedBytes = 0;
            for (const auto &item : items) {
                const auto result = item.toObject();
                deferred |= result["status"] == "deferred";
                releasedBytes +=
                    result["removedFileBytes"].toInteger() + result["releasedFileBytes"].toInteger();
                if (result["status"] == "failed" || result["status"] == "unavailable") {
                    errors.append(result["error"].toString(result["category"].toString()));
                }
            }
            if (!errors.isEmpty()) {
                owner->cacheMessage = QStringLiteral("清理未完成：") + errors.join(QStringLiteral("、"));
            } else if (deferred) {
                owner->cacheMessage = QStringLiteral("已清理，重启后清渲染缓存");
            } else if (releasedBytes > 0) {
                owner->cacheMessage =
                    QStringLiteral("已释放 %1 MiB").arg(releasedBytes / 1048576., 0, 'f', 1);
            } else {
                owner->cacheMessage = QStringLiteral("已清除");
            }
            owner->m_host->invalidate();
            owner->refreshStorageUsage();
        });
        return;
    }
    auto &music = *m_music;
    const auto parts = value.split(':');
    if (value == "detail:copy") {
        if (music.current.value("kind") == "song" && (tab == "overview" || tab == "notes")) {
            // 复制详情
            m_host->copy(body());
        }
        return;
    }
    if (value == "archive:return-playing") {
        if (modal.isEmpty() && !frame["viewer"].toBool() && m_music->archiveReturnToPlaybackSource()) {
            lyricsMode = false;
            suspendLyricsControls();
            commentsMode = false;
            playlistSearchActive = false;
            detailQuery.clear();
        }
        return;
    }
    if (value == "archive:play-selection") {
        if (modal.isEmpty() && frame["mode"] == "archive" && !frame["viewer"].toBool() &&
            !m_archiveOverviewSelection && music.desktopArchiveEnabled()) {
            music.playSelectedArchiveTrack();
        }
        return;
    }
    if (value.startsWith("archive:track-play:")) {
        if (trackListMode && supportsTrackList() && !m_responsive.compact() && !m_archiveOverviewSelection &&
            music.desktopArchiveViewing()) {
            bool ok = false;
            const auto index = parts.value(2).toInt(&ok);
            if (ok && index >= 0 && index < music.libraryItems().size()) {
                music.archiveSelectTrack(index, true);
            }
        }
        return;
    }
    if (value.startsWith("archive:track:") && modal.isEmpty() && m_music->desktopArchiveViewing()) {
        bool ok = false;
        const auto index = value.mid(14).toInt(&ok);
        if (ok) {
            clickArchiveDisc(index);
        }
        return;
    }
    if (value == "archive:tab-mode") {
        if (modal.isEmpty() && supportsTrackList()) {
            trackListMode = !trackListMode;
        }
        return;
    }
    if (value.startsWith("tab:")) {
        const auto next = value.mid(4);
        if (next == "comments") {
            if (!music.commentsAvailable()) {
                return;
            }
            if (tab != "comments") {
                commentsReturnTab = tab;
            }
            trackOffset = 0;
            bodyOffset = 0;
            tab = "comments";
            commentsTrackKey = CommentsController::trackKey(music.current);
            commentsScroll = 0;
            commentsContentBottom = 0;
            if (!commentsMode) {
                playSurfaceSound(true);
            }
            commentsMode = true;
            music.comments.load(music.current);
            return;
        }
        if (commentsMode) {
            playSurfaceSound(false);
        }
        commentsMode = false;
        trackOffset = 0;
        bodyOffset = 0;
        tab = next;
        if (music.current.value("kind") == "song" && tab != "overview") {
            music.sameAlbum();
        }
        return;
    }
    if (value == "comments:close") {
        if (commentsMode) {
            playSurfaceSound(false);
        }
        commentsMode = false;
        tab = commentsReturnTab.isEmpty() || commentsReturnTab == "comments" ? "overview" : commentsReturnTab;
        commentsScroll = 0;
        return;
    }
    if (value.startsWith("comments:sort:")) {
        music.comments.setSort(value.mid(14));
        commentsScroll = 0;
        return;
    }
    if (value == "comments:refresh" || value == "comments:retry") {
        music.comments.refresh();
        commentsScroll = 0;
        return;
    }
    if (value == "comments:load-more") {
        music.comments.loadMore();
        return;
    }
    if (value.startsWith("comments:replies-more:")) {
        music.comments.loadMoreReplies(value.mid(22));
        return;
    }
    if (value.startsWith("comments:replies:")) {
        music.comments.toggleReplies(value.mid(17));
        return;
    }
    if (value.startsWith("comments:expand:")) {
        music.comments.toggleExpanded(value.mid(16));
        return;
    }
    if (value == "plugins") {
        pluginManagerMessage.clear();
        openModal("plugins", modal == "plugin-detail");
        // 市场索引可能在应用运行期间更新，进入面板时总是重新读取，避免显示过期版本。
        m_host->refreshPluginMarketplace();
        return;
    }
    if (value == "plugin:refresh") {
        m_host->refreshPluginMarketplace();
        return;
    }
    if (value == "plugin:import-package") {
        emit pluginPackageRequested();
        return;
    }
    if (value == "plugin:confirm-install" && modal == "plugin-install") {
        pluginInstall = {};
        openModal("plugins");
        m_host->confirmPluginInstall();
        return;
    }
    if (value.startsWith("plugin:market:")) {
        const auto error = m_host->installMarketplacePlugin(value.mid(QString("plugin:market:").size()));
        pluginManagerMessage = error;
        if (error.isEmpty()) {
            openModal("plugins");
        }
        m_host->invalidate();
        return;
    }
    if (value.startsWith("plugin:toggle:")) {
        const auto id = value.mid(QString("plugin:toggle:").size());
        const auto enabled = m_host->pluginEnabled(id);
        if (enabled && m_music && id == m_music->provider) {
            pluginManagerMessage = QStringLiteral("请先切换到其他来源后再禁用插件");
            m_host->invalidate();
            return;
        }
        const auto error = m_host->setPluginEnabled(id, !enabled);
        pluginManagerMessage = !error.isEmpty() ? error
                               : enabled        ? QStringLiteral("已禁用插件")
                                                : QStringLiteral("已启用插件");
        m_host->invalidate();
        return;
    }
    if (value.startsWith("plugin:detail:")) {
        pluginDetailId = value.mid(QString("plugin:detail:").size());
        pluginManagerMessage.clear();
        openModal("plugin-detail");
        return;
    }
    if (value.startsWith("plugin:rollback:")) {
        const auto error = m_host->rollbackPlugin(value.mid(QString("plugin:rollback:").size()));
        pluginManagerMessage = error;
        m_host->invalidate();
        return;
    }
    if (value.startsWith("plugin:uninstall:")) {
        const auto id = value.mid(QString("plugin:uninstall:").size());
        if (m_music && id == m_music->provider) {
            pluginManagerMessage = QStringLiteral("请先切换到其他来源后再卸载插件");
            m_host->invalidate();
            return;
        }
        const auto detail = m_host->pluginDetail(id);
        if (!detail["userInstalled"].toBool()) {
            pluginManagerMessage = QStringLiteral("内置插件不能卸载");
            m_host->invalidate();
            return;
        }
        confirmTitle = QStringLiteral("卸载插件：") + detail["display"].toObject()["name"].toString(id);
        confirmMessage = QStringLiteral("只删除应用数据目录中的插件文件，不删除账号数据。");
        confirmLabel = QStringLiteral("确认卸载");
        const QPointer<Host> host(m_host);
        const QPointer<NativeHud> owner(this);
        m_confirm = [host, owner, id] {
            if (!host || !owner) {
                return;
            }
            const auto error = host->uninstallPlugin(id);
            owner->pluginManagerMessage = error.isEmpty() ? QStringLiteral("插件已卸载") : error;
            host->invalidate();
            owner->openModal("plugins");
        };
        openModal("confirm");
        return;
    }
    if (value.startsWith("provider:")) {
        const auto provider = value.mid(9);
        if (music.provider != provider) {
            commentsMode = false;
            music.comments.clear();
            ++m_searchGeneration;
            activeGroup.clear();
            query.clear();
            listOffset = 0;
            resetResultViews();
            trackOffset = 0;
            music.switchProvider(provider);
        }
        return;
    }
    if (value == "confirm:yes") {
        if (modal != "confirm" || closing) {
            return;
        }
        const auto run = std::exchange(m_confirm, {});
        closeModal();
        if (run) {
            run();
        }
        return;
    }
    if (value.startsWith("local:") && music.isLocal()) {
        const auto name = parts.value(1);
        const auto roots = music.local->roots();
        if ((name == "folder" || name == "files") && !music.local->busy) {
            emit localImportRequested(name == "folder");
        } else if (name == "rescan") {
            music.local->rescan();
        } else if (name == "cancel") {
            music.local->cancel();
        } else if (name == "remove") {
            const auto index = parts.value(2).toInt();
            if (index >= 0 && index < roots.size()) {
                confirmTitle = "移除索引：" + roots.at(index).toObject()["name"].toString();
                const QPointer<MusicLibrary> owner(&music);
                // 回调跨越确认面板的生命周期，必须复制字符串，不能捕获临时 JSON 字段引用。
                const auto path = roots.at(index).toObject()["path"].toString();
                m_confirm = [owner, path] {
                    if (!owner || !owner->isLocal()) {
                        return;
                    }
                    const auto current = owner->local->roots();
                    for (int index = 0; index < current.size(); ++index) {
                        if (current.at(index).toObject()["path"] == path) {
                            owner->local->removeRoot(index);
                            break;
                        }
                    }
                };
                confirmMessage.clear();
                confirmLabel.clear();
                openModal("confirm");
            }
        } else if (name == "browse") {
            music.showSource(1);
            closeModal();
        } else if (name == "prev" || name == "next") {
            listOffset =
                std::clamp(listOffset + (name == "prev" ? -4 : 4), 0, std::max(0, int(roots.size()) - 4));
        }
        return;
    }
    if (music.isLocal() &&
        (value.startsWith("discover:") || value.startsWith("quality") || value == "alternative")) {
        return;
    }
    if (value.startsWith("discover:")) {
        auto &discover = *music.discover;
        const auto name = parts.value(1);
        if (name == "tab") {
            discoverScroll = 0;
            categoryPicker = false;
            categoryPage = 0;
            discover.load(parts.value(2));
            if (parts.value(2) == "categories" && discover.categories.isEmpty()) {
                discover.loadCategories();
            }
        } else if (name == "item") {
            if (parts.size() >= 4) {
                const auto displaySection = parts.value(2);
                const auto source = displaySection == "featured" || displaySection == "recommended"
                                        ? QStringLiteral("playlists")
                                        : displaySection;
                discover.openSection(source, parts.value(3).toInt());
            } else {
                discover.open(parts.value(2).toInt());
            }
            closeModal();
        } else if (name == "section-retry") {
            discover.ensureSection(parts.value(2));
        } else if (name == "open") {
            if (music.openDaily()) {
                closeModal();
            }
        } else if (name == "play-daily") {
            if (music.openDaily()) {
                music.playDirectory();
                closeModal();
            }
        } else if (name == "play") {
            bool indexValid = false;
            const auto index = parts.value(2).toInt(&indexValid);
            if (indexValid && index >= 0 && index < discover.items.size()) {
                const auto item = discover.items.at(index).toObject();
                if (music.openArchiveCollection(item, true, true)) {
                    closeModal();
                } else {
                    music.playArchive(item);
                    if (item["kind"] == "artist") {
                        closeModal();
                    }
                }
            }
        } else if (name == "area") {
            discoverScroll = 0;
            discover.newSongArea = parts.value(2);
            discover.load("new-songs");
        } else if (name == "categories") {
            categoryPicker = !categoryPicker;
            categoryPage = 0;
            if (categoryPicker && discover.categories.size() <= 1) {
                discover.loadCategories();
            }
        } else if (name == "categories-retry") {
            discover.loadCategories();
        } else if (name == "category-page") {
            const bool hasAllCategory = std::any_of(
                discover.categories.begin(), discover.categories.end(), [](const QJsonValue &value) {
                    const auto category = value.toObject();
                    return category["id"].toString() == "全部" || category["name"].toString() == "全部";
                });
            const int allCategory = discover.categories.isEmpty() || hasAllCategory ? 1 : 0;
            const auto pages = std::max(
                1, (int(discover.categories.size()) + allCategory + CategoryPageSize - 1) / CategoryPageSize);
            const auto step = parts.value(2) == "prev" ? -1 : 1;
            categoryPage = std::clamp(categoryPage + step, 0, pages - 1);
        } else if (name == "category") {
            discoverScroll = 0;
            categoryPicker = false;
            discover.category = decode(parts.value(2));
            discover.load("categories");
        } else if (name == "more") {
            discover.load(discover.tab, true);
        }
        return;
    }
    if (value.startsWith("player:")) {
        playerAction(parts);
        return;
    }
    if (value == "open") {
        if (music.current.isEmpty() && !music.directory && music.selectedLane == 0) {
            openModal("search");
        } else if (!music.current.isEmpty()) {
            if (music.current.value("kind") != "song") {
                music.enterDirectory(music.current);
            } else {
                m_scene.mode("detail");
                music.loadSongWiki();
                if (m_host->preference("detail-autoplay") == "on") {
                    // 自动播放不触发“替换播放列表”
                    music.play(false);
                }
            }
        }
        return;
    }
    if (value == "back") {
        lyricsMode = false;
        suspendLyricsControls();
        commentsMode = false;
        playlistSearchActive = false;
        detailQuery.clear();
        if (frame["mode"] == "archive" && music.desktopArchiveViewing()) {
            music.archiveBack();
            return;
        }
        if (!music.directory && music.archiveBack()) {
            return;
        }
        if (music.directory) {
            if (frame["mode"] == "detail") {
                music.returnToDirectory();
            } else {
                music.leaveDirectory();
            }
            return;
        }
    }
    if (frame["mode"] == "archive" && music.desktopArchiveViewing()) {
        if (value == "column-prev" || value == "column-next") {
            music.archiveMoveColumn(value == "column-next" ? 1 : -1);
            return;
        }
        if (value == "prev" || value == "next") {
            music.archiveMoveTrack(value == "next" ? 1 : -1, skipDetailOnSwitch);
            return;
        }
    }
    if ((value == "column-prev" || value == "column-next") && music.directory) {
        music.navigateDirectory(value == "column-next" ? 8 : -8);
        return;
    }
    if (value == "prev" || value == "next") {
        music.next(value == "next" ? 1 : -1);
        return;
    }
    if (value == "column-prev" || value == "column-next") {
        const auto sources = music.sourceOrder();
        const auto index = sources.indexOf(music.selectedLane);
        music.showSource(sources.at(wrap(index + (value == "column-next" ? 1 : -1), sources.size())));
        return;
    }
    if (value.startsWith("music:")) {
        musicAction(parts, value);
        return;
    }
    if (value.startsWith("viewer:")) {
        m_scene.viewer(value.mid(7));
        return;
    }
    if (value == "discover") {
        if (music.isSiren()) {
            return;
        }
        m_pendingDiscoverSection.clear();
        openModal("discover");
        if (!music.isLocal() && !m_responsive.compact()) {
            music.discover->load();
        }
    } else if (value == "skip" || value == "back") {
        m_scene.mode("archive");
    } else if (QStringList{"search", "saved", "settings"}.contains(value)) {
        openModal(value);
    } else if (value == "close-modal") {
        closeModal();
    } else if (value == "viewer") {
        m_scene.openViewer();
    } else if (value == "replay") {
        if (!modal.isEmpty()) {
            closeModal();
            // 初始化页立即接管界面，不能让恢复的设置面板或输入框盖住动画。
            motion.set(false, lastTime, true);
            modal.clear();
            closing = false;
        }
        m_scene.mode("boot");
    } else if (value == "alternative") {
        music.player.setAlternative(!music.player.alternative);
    } else if (value == "quality") {
        QStringList qualities;
        for (const auto &option : MusicPlayer::qualityOptions(music.provider)) {
            qualities.append(option.first);
        }
        music.player.setQuality(cycle(qualities, music.player.quality));
    } else if (value == "quality:open") {
        openModal("quality");
    } else if (value.startsWith("quality:set:")) {
        music.player.setQuality(value.mid(12));
    } else if (value == "disc-rotation") {
        if (discRotation) {
            discRotation = false;
            m_host->setPreference("disc-rotation", "off");
        } else {
            openModal("disc-rotation-warning");
        }
    } else if (value == "disc-rotation:enable") {
        discRotation = true;
        m_host->setPreference("disc-rotation", "on");
        openModal("settings", true);
    } else if (value == "disc-rotation:cancel") {
        openModal("settings", true);
    } else if (value == "theme") {
        const auto *themeSetting = SettingsSchema::find("theme");
        if (themeSetting && !SettingsSchema::enabled(*themeSetting, settingsContext())) {
            return;
        }
        themeMode = cycle({"light", "dark", "system"}, themeMode);
        dark = themeMode == "dark" || (themeMode == "system" && m_host->systemDark());
        m_scene.theme(dark);
        m_host->setPreference("theme", themeMode);
    } else if (value.startsWith("archive-mask:")) {
        bool valid = false;
        const auto strength = value.mid(13).toInt(&valid);
        if (valid) {
            archiveMaskStrength = std::clamp(strength, 0, 100);
            m_host->setPreference("archive-mask-strength", QString::number(archiveMaskStrength));
        }
    } else if (value == "detail-autoplay") {
        const bool enabled = m_host->preference("detail-autoplay") == "on";
        m_host->setPreference("detail-autoplay", enabled ? "off" : "on");
    } else if (value == "skip-detail-on-switch") {
        const bool enabled = m_host->preference("skip-detail-on-switch") == "on";
        applySettingValue("skip-detail-on-switch", enabled ? "off" : "on");
    } else if (value == "close-behavior") {
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN) || defined(Q_OS_LINUX)
        // 桌面未保存关闭行为时默认驻留托盘。
        const auto current = m_host->preference("close-behavior");
        const bool toTray = current.isEmpty() || current == "tray";
#else
        const bool toTray = m_host->preference("close-behavior") == "tray";
#endif
        m_host->setPreference("close-behavior", toTray ? "quit" : "tray");
    } else if (value == "debug-mode") {
#if RHINE_SENTRY
        const auto *debugSetting = SettingsSchema::find("debug-mode");
        if (!debugSetting || !SettingsSchema::enabled(*debugSetting, settingsContext())) {
            m_host->setPreference("debug-mode", QStringLiteral("off"));
            m_host->invalidate();
            return;
        }
#endif
        const bool enabled = m_host->preference("debug-mode") == "on";
        m_host->setPreference("debug-mode", enabled ? "off" : "on");
    } else if (value == "graphics-backend") {
        // 后端切换需要重启生效：仅写入配置，由下次启动的 selectGraphicsBackend 应用。
        // 顺序：默认（自动探测）→ Vulkan → D3D12 → OpenGL → 默认。
        const auto current = m_host->preference("graphics-backend");
        QString next;
        if (current.isEmpty()) {
            next = QStringLiteral("vulkan");
        } else if (current == "vulkan") {
#if defined(Q_OS_WIN) && RHINE_ENABLE_D3D12_BACKEND
            next = QStringLiteral("d3d12");
#else
            next = QStringLiteral("opengl");
#endif
#if defined(Q_OS_WIN) && RHINE_ENABLE_D3D12_BACKEND
        } else if (current == "d3d12") {
            next = QStringLiteral("opengl");
#endif
        }
        m_host->setPreference("graphics-backend", next);
    } else if (value.startsWith("gpu-index:")) {
#if defined(Q_OS_LINUX)
        // Linux 显卡选择：只写配置，下次启动由 initializeLinuxGraphics 校验序号并注入
        // 驱动变量。"default" 表示清回默认——清空后启动不再注入任何厂商变量。
        // 序号越界就丢弃：界面上本来不会出现这种项，防的是配置被外部改坏后传到启动侧。
        const auto chosen = value.mid(10).trimmed();
        bool numeric = false;
        const int index = chosen.toInt(&numeric);
        const int gpuCount = RhineGraphics::gpuDeviceCount();
        if (chosen == QLatin1String("default")) {
            m_host->setPreference("gpu-index", QString());
        } else if (numeric && index >= 0 && index < gpuCount) {
            m_host->setPreference("gpu-index", QString::number(index));
        }
        expandedPreference.clear();
#endif
    } else if (value.startsWith("fsr-quality:")) {
        // FSR 超分档位：渲染器每帧读取，下一帧生效（内部尺寸变化会触发渲染目标重建）。
        if (RhineRender::currentRenderMode(qEnvironmentVariable("RHINE_AA_MODE"), false).supersampling) {
            return;
        }
        const auto quality = value.mid(12);
        if (quality == "super" || quality == "performance" || quality == "balanced" || quality == "quality" ||
            quality == "native") {
            m_host->setPreference("fsr-quality", quality);
            qputenv("RHINE_FSR_QUALITY", quality.toUtf8());
            expandedPreference.clear();
        }
    } else if (value.startsWith("fsr-sharpness:")) {
        // 锐化强度 0–100，逐帧生效：FSR1 换算成 RCAS 的档，FSR3 直接取 0–1。
        if (RhineRender::currentRenderMode(qEnvironmentVariable("RHINE_AA_MODE"), false).supersampling) {
            return;
        }
        bool valid = false;
        const auto percent = value.mid(14).toInt(&valid);
        if (valid) {
            const auto clamped = std::clamp(percent, 0, 100);
            m_host->setPreference("fsr-sharpness", QString::number(clamped));
            qputenv("RHINE_FSR_SHARPNESS", QByteArray::number(clamped));
        }
    } else if (value.startsWith("aa-mode:")) {
        // 抗锯齿互斥单选，渲染器每帧读取该环境变量，切换后下一帧生效。
        if (!RhineRender::SupportsRenderUpscaling ||
            RhineRender::currentRenderMode(qEnvironmentVariable("RHINE_AA_MODE"), false).supersampling) {
            return;
        }
        const auto mode = value.mid(8);
        // fsr 是合并后的唯一超分选项；fsr1 / fsr3 仍接受，兼容旧偏好。
        if (mode == "off" || mode == "fxaa" || mode == "ssaa" || mode == "msaa" || mode == "taa" ||
            mode == "fsr" || mode == "fsr1" || mode == "fsr3"
#ifdef Q_OS_DARWIN
            || mode == "metalfx"
#endif
        ) {
            m_host->setPreference("aa-mode", mode);
            qputenv("RHINE_AA_MODE", mode.toUtf8());
            // 选中即收起，与原生下拉菜单的行为一致。
            expandedPreference.clear();
        }
    } else if (value.startsWith("msaa:")) {
        // MSAA 采样数：渲染器每帧读取，改变会触发渲染目标重建，不需要重启。
        if (RhineRender::currentRenderMode(qEnvironmentVariable("RHINE_AA_MODE"), false).supersampling) {
            return;
        }
        bool valid = false;
        const auto samples = value.mid(5).toInt(&valid);
        if (valid && (samples == 2 || samples == 4 || samples == 8)) {
            m_host->setPreference("msaa", QString::number(samples));
            qputenv("RHINE_MSAA", QByteArray::number(samples));
        }
    } else if (value.startsWith("aa-scale:")) {
        if (RhineRender::currentRenderMode(qEnvironmentVariable("RHINE_AA_MODE"), false).supersampling) {
            return;
        }
        bool valid = false;
        const auto percent = value.mid(9).toInt(&valid);
        if (valid) {
            const auto clamped = std::clamp(percent, 100, 200);
            m_host->setPreference("aa-scale", QString::number(clamped));
            qputenv("RHINE_AA_SCALE", QByteArray::number(clamped));
        }
    } else if (value.startsWith("render-scale:")) {
        // 渲染分辨率重启生效：内部目标按百分比创建，最终合成通道再缩放回窗口。
        // 小于 100 换帧率，大于 100 是超采样换抗锯齿。
        bool valid = false;
        const auto percent = value.mid(13).toInt(&valid);
        if (valid) {
            const auto clamped = std::clamp(percent, 50, 200);
            m_host->setPreference("render-scale", QString::number(clamped));
            // 渲染器每帧读取该环境变量，改完下一帧即生效，不需要重启。
            qputenv("RHINE_RENDER_SCALE", QByteArray::number(clamped));
        }
    } else if (value == "fg") {
        if (RhineRender::currentRenderMode(qEnvironmentVariable("RHINE_AA_MODE"), false).supersampling) {
            return;
        }
        // #ifdef Q_OS_LINUX
        // 帧生成与抗锯齿模式互不影响。**需要重启才生效**：呈现层是否接管窗口在启动时
        // 按 RHINE_FG 决定（fg=off 走 Qt 默认路径，内容帧实测高 35%）。这里仍然写入
        // 环境变量，保证设置页显示与持久化偏好一致。转换规则与 Host::setPreference
        // 共用同一个函数，免得两处对"什么才算 on"产生分歧。
        // #else
        // 帧生成与抗锯齿模式互不影响；呈现层每帧读取 RHINE_FG，切换后下一帧生效，
        // 所以这个开关是设置页里唯一不需要重启的偏好。转换规则与 Host::setPreference
        // 共用同一个函数，免得两处对"什么才算 on"产生分歧。
        // #endif
        // FSR 插帧开关已从设置界面下线：设置页不再产生 "fg" 动作，旧版本残留的点击或
        // 外部动作一律忽略（不写偏好、不改 RHINE_FG），避免"界面里没有开关、进程里却开着插帧"。
        // 恢复开关时把下面四行取消注释即可。
        // const auto enabled = m_host->preference("fg") == "on";
        // const auto next = enabled ? QStringLiteral("off") : QStringLiteral("on");
        // m_host->setPreference("fg", next);
        // RhineFg::applyInterpolationPreference(next);
#ifdef Q_OS_MACOS
        // Apple 的 MetalFX 补帧与抗锯齿模式互不影响；写偏好后 Host 同步 RHINE_FG，
        // 渲染线程下一次快照生效。显式环境变量排障时按真正生效的状态取反。
        const QByteArray environment = qgetenv("RHINE_FG");
        const bool enabled =
            environment.isEmpty() ? m_host->preference("fg") == "on" : RhineFg::parseBool(environment, false);
        m_host->setPreference("fg", enabled ? "off" : "on");
#endif
    } else if (value == "single-play-mode") {
        const bool append = m_host->preference("single-play-mode") == "append";
        m_host->setPreference("single-play-mode", append ? "replace" : "append");
    } else if (value == "startup-animation") {
        startupAnimation = !startupAnimation;
        m_host->setPreference("startup-animation", startupAnimation ? "on" : "off");
    } else if (value == "vsync") {
#ifdef Q_OS_DARWIN
        // Apple 平台沿用启动同步配置，设置页不显示该行；外部动作也不改变任何状态。
#else
        vsync = !vsync;
        m_host->setPreference("vsync", vsync ? "on" : "off");
#endif
    } else if (value == "motion") {
        reduced = !reduced;
        m_scene.reduced(reduced);
        m_host->setPreference("motion", reduced ? "reduced" : "full");
    }
}

#if RHINE_SENTRY
/** 诊断当前 DSN 的授权与 HTTP 链路，并在调试模式关闭时尝试即时恢复采集。 */
void NativeHud::runSentryDiagnostic() {
    if (sentryDiagnosticBusy) {
        return;
    }
    if (!RhineSentry::configured()) {
        sentryDiagnosticMessage = QStringLiteral("当前构建未配置有效的遥测端点");
        m_host->invalidate();
        return;
    }
    if (m_host->preference(QLatin1String(RhineSentry::ConsentKey)) ==
        QLatin1String(RhineSentry::DisabledPreference)) {
        sentryDiagnosticMessage = QStringLiteral("遥测已关闭，请先开启遥测");
        m_host->invalidate();
        return;
    }

    sentryDiagnosticBusy = true;
    sentryDiagnosticMessage = QStringLiteral("正在测试连接并重新绑定当前端点…");
    m_host->invalidate();
    const bool debugMode = m_host->preference("debug-mode") == "on";
    RhineSentry::diagnose(
        !debugMode, [owner = QPointer(this), debugMode](RhineSentry::DiagnosticResult result) {
            if (!owner) {
                return;
            }
            owner->sentryDiagnosticBusy = false;
            if (result.connected) {
                const auto eventNote =
                    result.eventId.isEmpty() ? QString() : QStringLiteral(" · event_id: ") + result.eventId;
                if (!result.activationError.isEmpty()) {
                    owner->sentryDiagnosticMessage = QStringLiteral("连接正常（HTTP %1），但激活失败：%2%3")
                                                         .arg(result.statusCode)
                                                         .arg(result.activationError, eventNote);
                } else if (result.captureStarted) {
                    owner->sentryDiagnosticMessage = QStringLiteral("连接正常（HTTP %1），界面采集已恢复%2")
                                                         .arg(result.statusCode)
                                                         .arg(eventNote);
                } else if (result.captureActive) {
                    owner->sentryDiagnosticMessage = QStringLiteral("连接正常（HTTP %1），界面采集已激活%2")
                                                         .arg(result.statusCode)
                                                         .arg(eventNote);
                } else if (debugMode) {
                    owner->sentryDiagnosticMessage =
                        QStringLiteral("连接正常（HTTP %1），端点已绑定；"
                                       "当前由本地调试诊断接管，结束该状态并重启后启用%2")
                            .arg(result.statusCode)
                            .arg(eventNote);
                } else {
                    owner->sentryDiagnosticMessage = QStringLiteral("连接正常（HTTP %1），端点已绑定；"
                                                                    "请重启应用后启用采集%2")
                                                         .arg(result.statusCode)
                                                         .arg(eventNote);
                }
            } else {
                auto detail = result.error;
                if (result.statusCode > 0) {
                    detail = QStringLiteral("HTTP %1 / %2").arg(result.statusCode).arg(detail);
                }
                owner->sentryDiagnosticMessage = QStringLiteral("诊断失败：") + detail;
            }
            owner->m_host->invalidate();
        });
}
#endif

void NativeHud::key(QString value, bool command) {
    stopSettingsFlick();
    stopCompactFlick();
    const bool settingsScrollKey = value == "ArrowDown" || value == "ArrowUp";
    if (modal == "settings" && !expandedPreference.isEmpty() && !command &&
        (value == "Escape" || (!compactSettingsOpen() && settingsScrollKey))) {
        if (compactSettingsOpen()) {
            m_settingsFocus = "expand:" + expandedPreference;
        }
        setExpandedPreference({});
        if (value == "Escape") {
            return;
        }
    }
    if (categorizedSettingsOpen() && !closing && categorizedSettingsKey(value, command)) {
        return;
    }
    if (!command && value == "Enter" && frame["mode"] == "boot") {
        action("skip");
        return;
    }
    // ！？ 325 ？！
    if (!m_responsive.compact() && !command && value.size() == 1 && value.at(0).isDigit()) {
        m_secretKeys.append(value);
        if (m_secretKeys.size() > 3) {
            m_secretKeys.remove(0, m_secretKeys.size() - 3);
        }
        if (m_secretKeys == QStringLiteral("325")) {
            m_secretKeys.clear();
            openHiddenVideo();
            return;
        }
    } else {
        m_secretKeys.clear();
    }
    if (frame.isEmpty()) {
        return;
    }
    if (modal == "settings" && !closing && (value == "ArrowDown" || value == "ArrowUp")) {
        const auto movement = value == "ArrowDown" ? 66. : -66.;
        settingsScroll = std::clamp(settingsScroll + movement, 0., settingsScrollMaximum());
        return;
    }
    if (modal == "desktop-lyrics" && !closing && (value == "ArrowDown" || value == "ArrowUp")) {
        const auto movement = value == "ArrowDown" ? 66. : -66.;
        desktopLyricsScroll = HudScroll::clampOffset(desktopLyricsScroll + movement,
                                                     desktopLyricsContentBottom - DesktopLyricsViewportTop,
                                                     DesktopLyricsViewportBottom - DesktopLyricsViewportTop);
        return;
    }
    if (modal == "audio-cache" && !closing && (value == "ArrowDown" || value == "ArrowUp")) {
        const int step = value == "ArrowDown" ? 1 : -1;
        audioCacheOffset = std::clamp(audioCacheOffset + step, 0,
                                      AudioCacheCard::maximumOffset(int(audioCacheEntries.size())));
        return;
    }
    if (value == "Enter" && command) {
        m_music->play();
        return;
    }
    if (frame["viewer"].toBool()) {
        m_scene.viewerKey(value);
        return;
    }
    if (value == "Escape") {
        if (modal == "shortcuts") {
            action("shortcuts:back");
        } else if (modal == "desktop-lyrics") {
            action("desktop-lyrics:back");
        } else if (modal == "audio-cache") {
            action("audio-cache:back");
#ifdef Q_OS_MACOS
        } else if (modal == "menu-bar-lyrics") {
            action("menu-bar-lyrics:back");
#endif
        } else if (modal.isEmpty()) {
            const bool returnToPlaying = frame["mode"] == "archive" && !lyricsMode && !commentsMode &&
                                         m_music->archiveCanReturnToPlaybackSource();
            action(returnToPlaying ? "archive:return-playing" : "back");
        } else {
            action("close-modal");
        }
        return;
    }
    if (!modal.isEmpty()) {
        return;
    }
    const bool detail = frame["mode"] == "detail";
    if (!command && m_music->desktopArchiveEnabled() &&
        (detail || (frame["mode"] == "archive" && m_music->desktopArchiveViewing()))) {
        if (value == "ArrowUp" || value == "ArrowDown") {
            const auto action = m_trackKeyAction;
            const int step = value == "ArrowUp" ? -1 : 1;
            if (action != MusicLibrary::TrackAction::Play) {
                lyricsMode = false;
                m_music->followPlaybackForLyrics = false;
                suspendLyricsControls();
                commentsMode = false;
            }
            if (detail) {
                m_music->archiveMoveDetailTrack(step, action);
                m_lyricsBrowse.reset();
                commentsMode = false;
            } else {
                m_music->selectArchiveTrack(qint64(m_music->archiveTrackIndex()) + step, action, true);
            }
            return;
        }
        if (value == "ArrowLeft" || value == "ArrowRight") {
            lyricsMode = false;
            m_music->followPlaybackForLyrics = false;
            suspendLyricsControls();
            commentsMode = false;
            playlistSearchActive = false;
            detailQuery.clear();
            m_music->archiveMoveColumn(value == "ArrowLeft" ? 1 : -1, detail, m_columnKeyPlays);
            return;
        }
    }
    if (value == "Tab" && !command) {
        action("archive:tab-mode");
        return;
    }
    if (value == " ") {
        m_music->player.toggle();
        return;
    }
    // “切歌不打开详情”开启后，资料库回车直接播放当前曲目。
    if (frame["mode"] == "archive" && m_music->desktopArchiveViewing() &&
        (value == "PageUp" || value == "PageDown")) {
        m_music->archiveMoveTrack(value == "PageUp" ? -8 : 8, skipDetailOnSwitch);
        return;
    }
    if (value == "Enter" && enterPlaysSelection()) {
        action("music:play");
        return;
    }
    static const QHash<QString, QString> actions{{"ArrowLeft", "column-prev"},
                                                 {"ArrowRight", "column-next"},
                                                 {"ArrowUp", "prev"},
                                                 {"ArrowDown", "next"},
                                                 {"Enter", "open"},
                                                 {"/", "search"}};
    if (actions.contains(value)) {
        action(actions[value]);
    }
}

bool NativeHud::supportsTrackList() const {
    return modal.isEmpty() && frame["mode"] == "archive" && !frame["viewer"].toBool() && !lyricsMode &&
           m_music->current.value("kind") == "song";
}

void NativeHud::clickArchiveDisc(int index) {
    m_music->selectArchiveTrack(index, m_discClickAction, false);
}

void NativeHud::scrollArchiveTracks(int step) {
    if (step != 0) {
        const auto action = !PlatformFeatures::desktopHudAvailable() && trackListMode
                                ? MusicLibrary::TrackAction::Preview : m_wheelAction;
        m_music->selectArchiveTrack(qint64(m_music->archiveTrackIndex()) + step, action, true);
    }
}

bool NativeHud::archiveEnterOpensDetails() const {
    return m_enterAction == MusicLibrary::TrackAction::Details && shortcuts && shortcuts->archivePlayUsesEnter();
}

bool NativeHud::enterPlaysSelection() const {
    return skipDetailOnSwitch && frame["mode"] == "archive" && m_music->current.value("kind") == "song";
}

bool NativeHud::animating(double time) const {
    if (reduced) {
        return !motion.finished() || closing;
    }
    if (m_settingsFlick) {
        return true;
    }
    if (m_responsive.compact() && (m_mobileTransition.active(time) || m_responsive.animating(time))) {
        return true;
    }
    if (m_landscapeFadeStart >= 0.) {
        return true;
    }
    const bool lyrics = lyricsMode && modal.isEmpty() && m_lyricsCurve &&
                        time - m_lyricsCurve->start < m_lyricsCurve->duration;
    const bool trackList = trackListMode && frame["mode"] == "archive" && modal.isEmpty() &&
                           m_trackListCurve && time - m_trackListCurve->start < m_trackListCurve->duration;
    const bool adaptiveColors = m_lyricsColorStart >= 0 && time - m_lyricsColorStart < .34;
    // 播放键变形期间保持出帧，否则引擎休眠会让图标停在半变形状态。
    const bool playMorphing = m_playMorphStart >= 0 && time - m_playMorphStart < PlayMorphDuration;
    const bool revealingId = m_detailIdDrawn && time < m_detailIdStart + DetailIdStep * m_detailIdCharacters.size();
    if (revealingId || marqueeActive() || !motion.finished() || !m_playerModeMotion.finished() ||
        !m_lyricsControlsMotion.finished() || lyrics || adaptiveColors || trackList || playMorphing ||
        (m_glassPlayerActive && !m_glassSeekMotion.finished()) ||
        closing || time - m_resultStart < 0.5) {
        return true;
    }
    return std::any_of(m_rolling.cbegin(), m_rolling.cend(),
                       [time](const auto &entry) { return entry.second.active(time); });
}

/** 排序只使用显示索引，分页仍使用上游游标；关闭页面或切换账号后停止补页。 */
void NativeHud::beginSort() {
    m_sortRequest.reset();
    m_sortNotice.clear();
    if (detailSort == "none" && !detailSortDescending) {
        return;
    }
    const auto &music = *m_music;
    m_sortRequest = SortRequest{music.provider, music.accountGeneration(), m_searchGeneration,
                                music.current["key"].toString(), music.directory};
    QTimer::singleShot(0, this, &NativeHud::continueSort);
}

void NativeHud::continueSort() {
    if (!m_sortRequest) {
        return;
    }
    auto &music = *m_music;
    auto &request = *m_sortRequest;
    const bool samePage = modal.isEmpty() && (frame["mode"] == "detail" || frame["mode"] == "archive") &&
                          music.directory == request.directory &&
                          (music.directory || music.current["key"] == request.key);
    if (closing || !samePage || music.provider != request.provider ||
        music.accountGeneration() != request.account || m_searchGeneration != request.generation) {
        m_sortRequest.reset();
        return;
    }
    if (music.sourceLoading() || music.directoryLoading || music.detailLoading || music.trackLoad) {
        return;
    }
    const auto progress = music.directory ? music.directory->cursor : music.trackCursor;
    const bool more = progress < (music.directory ? music.directory->ids.size() : music.trackIDs.size());
    if (!more || progress == request.progress) {
        if (more) {
            m_sortNotice = QStringLiteral("未能补齐曲目，当前仅排序已载入内容，可加载更多后重试");
            music.status += " · " + m_sortNotice;
        }
        m_sortRequest.reset();
        music.changed();
        return;
    }
    request.progress = progress;
    if (music.directory) {
        music.loadDirectoryPage();
    } else {
        music.loadTrackPage(music.tracks.size());
    }
}
