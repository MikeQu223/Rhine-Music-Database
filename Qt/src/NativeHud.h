#pragma once
#include "ResponsiveHudTransition.h"
#include "DesktopLyricsLayout.h"
#include "GlobalShortcuts.h"
#include "Glyphs.h"
#include "HudScroll.h"
#include "HudGlassSurface.h"
#include "ResponsiveHudLayout.h"
#include "MusicLibrary.h"
#include "SettingsSchema.h"
#include "UiMotion.h"
#include "fg/FgConfig.h"
#include <QCache>
#include <QPointF>
#include <QRectF>
#include <QTimer>
#include <QtGlobal>
#include <map>
#include <optional>

// 场景边界只传递值和原生回调；界面控制器不持有脚本对象。
struct HudSceneActions {
    std::function<void(QString)> mode;
    std::function<void(bool)> theme;
    std::function<void(bool)> reduced;
    std::function<void(QString, double, double, double)> pointer;
    std::function<void(QString)> viewer;
    std::function<void(QString)> viewerKey;
    std::function<void()> openViewer;
    std::function<void(bool)> coverFront;
};

class DiscoverArtwork;
class UiSoundFeedback;

class NativeHud : public QObject {
    Q_OBJECT
  public:
    enum class GlassBackend { None, Apple, Frosted };

    struct Row {
        int index = -1;
        QJsonObject value;
        QVector<int> indices;
    };
    struct Layout {
        double left = 40;
        double sidebar = 250;
        double x = 326;
        double width = 0;
        double top = 260;
        double rowsY = 434;
        double rowHeight = 54;
        int rowCount = 9;
        double bottom = 956;
    };
    NativeHud(Host *host, Glyphs *glyphs, MusicLibrary *music, HudSceneActions scene,
              QObject *parent = nullptr);
    LyricPronunciation::Display &lyricDisplay() {
        return m_lyricDisplay;
    }
    void draw(QJsonObject frame, double width, double time, double windowWidth = 393.);
    bool setGlassSeekExpanded(bool expanded);
    GlassBackend glassBackend = GlassBackend::None;
    HudGlassSurface glassPlayerSurface;
    HudGlassSurface glassPageSurface;
    HudGlassSurface glassQueueFeedbackSurface;
    QJsonObject state() const;
    bool compactLayout() const {
        return m_responsive.compact();
    }
    void action(QString action);
    void showQueueFeedback(bool next, bool queued);
    bool archiveEnterOpensDetails() const;
    GlobalShortcuts *shortcuts = nullptr;
    void shortcutsPanel(double x, double y, double width);
    void applyShortcutAction(const QString &value);
    void key(QString key, bool command);
    void wheel(double x, double y, double delta, std::optional<int> steps = std::nullopt,
               std::optional<double> distance = std::nullopt);
    void form(QJsonObject fields);
    void openModal(QString kind, bool returning = false);
    void closeModal();
    void confirmPluginInitialization(const QString &providerName, std::function<void()> confirmed);
    void setStartupProgress(double progress, QString status);
    void playSurfaceSound(bool opened);
    void playStartupSound();
    void setQuery(QString value, bool submit = false);
    void setDownloadDirectory(QString path);
    // ！？ 325 ？！
    void openHiddenVideo();
    void pageResults(int direction);
    // 重新测量设置页内容高度；会话恢复和展开下拉前必须调用。
    void refreshSettingsLayout();
    void setSettingsSearch(const QString &text);
    bool stopSettingsFlick();
    void dragSettings(double stageDistance);
    bool flickSettings(double stageVelocity);
    bool stopCompactFlick();
    void dragCompactScroll(double stageDistance, const QString &discoverRail);
    bool flickCompactScroll(double stageVelocity, const QString &discoverRail);
    bool animating(double time) const;
    bool supportsTrackList() const;
    bool marqueeActive() const {
        return m_archiveMarqueeActive || m_playerAlbumMarqueeActive;
    }
    void setArchiveHover(std::optional<QPointF> point) {
        m_archiveHover = point;
    }
    void setArchiveGestureHint(QString hint, double progress) {
        m_archiveGestureHint = std::move(hint);
        m_archiveGestureProgress = progress;
    }
    void setArchiveOverviewSelection(std::optional<int> position, bool playlists = true, bool albums = true) {
        m_filterPlaylists = playlists;
        m_filterAlbums = albums;
        m_archiveOverviewSelection = position;
    }
    // 资料库中的 ENTER 是否直接播放当前曲目（由“切歌不打开详情”控制）。
    bool enterPlaysSelection() const;
    void clickArchiveDisc(int index);
    void scrollArchiveTracks(int step);
    MusicLibrary::TrackAction archiveDragAction() const {
        return m_dragAction;
    }
    QVector<Row> rows(int lane);
    QRectF modalBounds(double width) const;
    double modalOffset() const {
        return desktopSettingsOpen() ? 0. : motion.offset;
    }
    QRectF detailBounds(double width) const;
    Layout containerLayout(double width) const;
    QJsonArray commands;
#if defined(Q_OS_IOS) || defined(Q_OS_MACOS) || defined(Q_OS_WIN)
    /// 分层切分点：commands 里 [0, staticCommandCount()) 是静态前缀（遮罩 / 品牌 /
    /// 导航 / footer），其余是每帧可能变化的动态条带。0 表示这帧不分层
    /// （boot 启动动画、viewer 全屏播放页、竖屏紧凑页）。
    int staticCommandCount() const {
        return m_staticCommands;
    }
#endif
    QJsonArray hits;
    QJsonObject frame;
    QString tab = "overview";
    QString modal;
    QString pluginManagerMessage;
    QString lyricsSourceNotice;
    QString pluginDetailId;
    QJsonObject pluginInstall;
    QString query;
    QString formKind;
    QString formPID;
    QString confirmTitle;
    QString confirmMessage;
    QString confirmLabel;
    QString detailSort = "none";
    bool detailSortDescending = false;
    QString detailQuery;
    QString groupBy = "none";
    QString activeGroup;
    QString artistTab = "songs";
    bool playlistSearchActive = false;
    bool categoryPicker = false;
    int categoryPage = 0;
    static constexpr int CategoryPageSize = 40;
    double discoverScroll = 0;
    double discoverScrollMaximum = 0;
    QString themeMode;
    int listOffset = 0;
    int musicCollection = 1;
    // 检索与个人库共用同一结果视口和行高。
    static constexpr double ResultListTop = 328;
    static constexpr double ResultListBottom = 758;
    static constexpr double ResultRowHeight = 72;
    static constexpr double LibraryCoverSize = 48;
    static constexpr double LibraryCoverColumn = LibraryCoverSize + 12;
    double searchScroll = 0;
    int searchRowCount = 0;
    double savedScroll = 0;
    int savedRowCount = 0;
    // 插件管理器左右列表各自维护滚动位置与固定行高。
    static constexpr double PluginListTop = 282;
    static constexpr double PluginListBottom = 786;
    static constexpr double PluginMarketRowHeight = 82;
    static constexpr double PluginInstalledRowHeight = 74;
    static constexpr double PluginColumnGap = 34;
    double pluginMarketScroll = 0;
    double pluginInstalledScroll = 0;
    static constexpr int AlbumTrackRowCount = 5;
    int trackOffset = 0;
    int bodyOffset = 0;
    int queueOffset = 0;
    int audioCacheOffset = 0;
    // 设置沿用原舞台坐标与行高，只在固定标题下滚动内容。
    static constexpr double SettingsViewportTop = 176;
    static constexpr double SettingsViewportBottom = 836;
    double settingsContentBottom = 1600;
    double settingsScroll = 0;
    // 设置页下拉块：非空时该偏好行展开成选项列表。
    QString expandedPreference;
    int settingsOptionOffset = 0;
    void setExpandedPreference(const QString &id);
    // 清除缓存后的结果提示；重新打开设置页时清空。
    QString cacheMessage;
    QString storageUsage;
    QString audioCacheUsage;
    QJsonArray audioCacheEntries;
    QSet<QString> audioCacheSelected;
    qint64 audioCacheTotalBytes = 0;
    qint64 audioCacheLimitMiB = 2048;
    bool audioCacheLoading = false;
    bool audioCacheAvailable = true;
    QString audioCacheMessage;
    QString sentryDiagnosticMessage;
    bool sentryDiagnosticBusy = false;
    void refreshStorageUsage();
    void refreshAudioCache();
    void audioCachePanel(double x, double y, double width);
    void applyAudioCacheAction(const QString &value);
    void runSentryDiagnostic();
    // 从主设置页进入桌面歌词页时保留原滚动位置。
    double settingsReturnScroll = 0;
    // 桌面歌词样式页使用独立滚动区。
    static constexpr double DesktopLyricsViewportTop = 200;
    static constexpr double DesktopLyricsViewportBottom = 820;
    double desktopLyricsContentBottom = 1600;
    double desktopLyricsScroll = 0;
    DesktopLyrics::Appearance desktopLyricsAppearance;
    bool desktopLyricsAppearanceLoaded = false;
    double settingsScrollMaximum() const {
        if (compactSettingsOpen()) {
            return m_responsive.settingsScrollMaximum();
        }
        return HudScroll::maximum(settingsContentBottom - SettingsViewportTop,
                                  SettingsViewportBottom - SettingsViewportTop);
    }
    double desktopLyricsScrollMaximum() const {
        return HudScroll::maximum(desktopLyricsContentBottom - DesktopLyricsViewportTop,
                                  DesktopLyricsViewportBottom - DesktopLyricsViewportTop);
    }
    bool dark = false;
    bool reduced = false;
    bool startupAnimation = false;
    bool discRotation = false;
    bool skipDetailOnSwitch = false;
    bool vsync = RhineFg::DefaultVSyncEnabled;
    int archiveMaskStrength = 0;
    bool closing = false;
    bool lyricsMode = false;
    bool lyricsControlsVisible = true;
    static constexpr int LyricsControlsHideMs = 3400;
    bool commentsMode = false;
    QString commentsReturnTab = "overview";
    QString commentsTrackKey;
    double commentsScroll = 0;
    double commentsContentBottom = 0;
    bool trackListMode = false;
    double width = 1920;
    double lastTime = 0;
    /// 播放键变形动画（HUD 时钟，秒）：起点形态、起始时刻（< 0 表示静止）、目标是否为暂停形态。
    static constexpr double PlayMorphDuration = 0.18;
    double m_playMorphFrom = 0;
    double m_playMorphStart = -1;
    bool m_playMorphTarget = false;
    bool m_playMorphReady = false;
    bool m_boxedPlayButton = false;
    double m_interfaceScale = 1.;
    double m_appliedInterfaceScale = 1.;
    double textScale() const {
        return m_appliedInterfaceScale;
    }
    double playMorph(double time) const;
    QString m_detailIdRaw;
    QStringList m_detailIdCharacters;
    double m_detailIdStart = 0;
    static constexpr double DetailIdStep = .07;
    bool m_detailIdDrawn = false;
    UiMotion::SurfaceMotion motion;
    UiMotion::SurfaceMotion m_playerModeMotion;
    UiMotion::SurfaceMotion m_lyricsControlsMotion;
    bool m_playerModeTarget = false;
    std::optional<QRectF> playerBounds;
    std::optional<QRectF> playerSeekRect;
    std::optional<QRectF> playerVolumeRect;

  signals:
    void localImportRequested(bool folder);
    void pluginPackageRequested();
    void downloadDirectoryRequested();
    void mvRequested();
    void queueFeedbackShown(const QString &message);

  private:
    struct TrackRulerRow {
        double centerY = 0;
        double textRight = 0;
        double emphasis = 0;
        double opacity = 1;
    };
    struct SortRequest {
        QString provider;
        quint64 account;
        quint64 generation;
        QString key;
        std::shared_ptr<MusicDirectory> directory;
        int progress = -1;
    };
    void beginSort();
    void continueSort();
    std::optional<SortRequest> m_sortRequest;
    struct Page {
        QString modal;
        int lane;
        quint64 generation;
        int desired;
    };
    Host *m_host;
    GlassBackend m_glassBackend = GlassBackend::None;
    bool m_frostedPagePainted = false;
    bool m_glassPlayerActive = false;
    bool m_glassSeekExpanded = false;
    UiMotion::SurfaceMotion m_glassSeekMotion;
    Glyphs *m_glyphs;
    MusicLibrary *m_music;
#if defined(Q_OS_IOS) || defined(Q_OS_MACOS) || defined(Q_OS_WIN)
    /// commands 的静态前缀长度，见 public 区 staticCommandCount()。
    int m_staticCommands = 0;
#endif
    HudSceneActions m_scene;
    UiSoundFeedback *m_uiSounds = nullptr;
    quint64 m_searchGeneration = 0;
    // ！？ 325 ？！
    QString m_secretKeys;
    // 首屏不足一屏时自动补页，记录上次自动补页后的条数，避免空页循环请求。
    int m_searchAutoFillSize = -1;
    int m_savedAutoFillSize = -1;
    std::optional<Page> m_page;
    QString m_trackListScope;
    int m_trackListTarget = -1;
    std::optional<UiMotion::ReelCurve> m_trackListCurve;
    std::function<void()> m_confirm;
    QString m_startupStatus;
    double m_startupProgress = 0.;
    QCache<QString, QString> m_fitCache{512};
    std::map<QString, UiMotion::RollingLabel> m_rolling;
    QString m_archiveAlbumTitle, m_playerAlbumTitle;
    double m_archiveAlbumChanged = 0, m_playerAlbumChanged = 0;
    bool m_archiveMarqueeActive = false, m_playerAlbumMarqueeActive = false;
    std::optional<QPointF> m_archiveHover;
    QString m_archiveGestureHint;
    bool m_filterPlaylists = true;
    bool m_filterAlbums = true;
    double m_archiveGestureProgress = 0.;
    std::optional<int> m_archiveOverviewSelection;
    QString m_sortNotice;
    // QObject 子对象拥有生命周期，封面回调不跨越 HUD 销毁。
    DiscoverArtwork *m_discoverArtwork = nullptr;
    DiscoverArtwork *m_libraryArtwork = nullptr;
    DiscoverArtwork *m_libraryGalleryArtwork = nullptr;
    DiscoverArtwork *m_detailArtwork = nullptr;
    DiscoverArtwork *m_collectionArtwork = nullptr;
    QJsonArray m_collectionCoverTracks;
    QString m_collectionTrackCover;
    DiscoverArtwork *m_queueArtwork = nullptr;
    DiscoverArtwork *m_audioCacheArtwork = nullptr;
    QString m_discoverScrollScope;
    std::optional<bool> m_discoverCompactLayout;
    QString m_pendingDiscoverSection;
    QString m_queueFeedback;
    QTimer m_queueFeedbackTimer;
    void drawQueueFeedback(double stageWidth);
    struct PlaylistContext {
        QString id;
        bool contained = false;
    };
    // 只有从可编辑歌单打开的歌曲才返回上下文；搜索结果不参与歌单增删。
    std::optional<PlaylistContext> openedPlaylistContext() const;
    void showPlaylistFeedback(const QString &action, const QString &text, int holdMs);
    QString m_playlistFeedbackKey;
    QHash<QString, QString> m_playlistFeedback;
    QHash<QString, QTimer *> m_playlistFeedbackTimers;
    QJsonArray m_downloadTracks;
    QString m_downloadDirectory;
    QString m_downloadQuality = "auto";
    QString m_downloadFormat = "source";
    bool m_downloadIncludeLyrics = true;
    QString m_downloadNotice;
    int m_downloadQueueOffset = 0;
    QStringList downloadQualityChoices() const;
    QStringList downloadFormatChoices() const;
    QTimer m_lyricsControlsTimer;
    QString m_sortContainerKey;
    QJsonArray m_sortTracks;
    QString m_sortField;
    bool m_sortDescending = false;
    QString m_trackFilter;
    int m_detailSearchCursor = -1;
    QVector<int> m_trackOrder;
    struct PlaylistSearchScope {
        QString key;
        QString id;
        QString title;
        std::shared_ptr<MusicDirectory> directory;
        int lane = -1;
        QString provider;
        quint64 account = 0;
    };
    std::optional<PlaylistSearchScope> m_playlistSearchScope;
    QVector<int> m_playlistSearchOrder;
    QString m_playlistSearchQuery;
    QString m_playlistSearchStatus;
    int m_playlistSearchRequestedCursor = -1;
    int m_playlistSearchLoaded = 0;
    int m_playlistSearchTotal = 0;
    bool m_playlistSearchPagePending = false;
    bool m_playlistSearchLoadDispatched = false;
    bool m_playlistSearchLoadFailed = false;
    bool m_playlistSearchLoading = false;
    bool m_playlistSearchComplete = false;
    QString m_likedArchiveSort = "none";
    QJsonArray m_likedArchiveRows;
    QJsonArray m_likedArchiveRawIndices;
    bool m_likedArchiveCacheDirty = true;
    bool m_likedSortLoading = false;
    int m_likedSortRequestedCount = -1;
    bool isLikedArchive() const;
    void continueLikedSort();
    bool isPlaylistSearchScoped() const;
    void openPlaylistSearch();
    void clearPlaylistSearchScope();
    void refreshPlaylistSearchResults();
    void ensurePlaylistSearchLoaded();
    QString m_rowsKey;
    QJsonArray m_rowsSource;
    QVector<Row> m_rows;
    QString m_resultSignature;
    double m_resultStart = 0;
    ResponsiveHudLayout m_responsive;
    ResponsiveHudTransition m_mobileTransition;
    enum class LandscapePage { None, Archive, TrackList, Song, Comments, Lyrics, Collection, Viewer };
    struct LandscapePageFrame {
        LandscapePage page = LandscapePage::None;
        QString collectionKey;
        qsizetype first = 0;
        qsizetype end = 0;
        double opacity = 1.;
    };
    LandscapePageFrame m_landscapePage;
    LandscapePageFrame m_outgoingLandscapePage;
    QJsonArray m_outgoingLandscapeCommands;
    HudGlassSurface m_outgoingLandscapeGlass;
    HudGlassSurface m_landscapePageGlass;
    static constexpr double LandscapeFadeDuration = .24;
    double m_landscapeFadeStart = -1.;
    bool m_landscapeReturningDisc = false;
    LandscapePage landscapePage() const;
    void prepareLandscapePage(LandscapePage page, double time);
    void drawLandscapePage(double width);
    QJsonObject sourceState() const;
    void drawMobile(double time, const QString &scope, double stageWidth);
    ResponsiveHudContent::Model *m_contentSink = nullptr;
    QVector<ResponsiveHudContent::Item> auxiliaryContent();
    void modalBody(double x, double y, double usable);
    bool m_modalControls = false;
    LyricPronunciation::Display m_lyricDisplay;
    QJsonObject m_lyricsDocument;
    QJsonObject m_lyricsColors;
    QJsonObject m_lyricsColorFrom;
    QJsonObject m_lyricsColorTarget;
    QString m_lyricsColorCoverKey;
    double m_lyricsColorStart = -1;
    double m_lyricsWidth = 0;
    double m_lyricsFontScale = 1.;
    double lyricsFontScale() const;
    QVector<LyricPronunciation::Row> m_lyricsLayout;
    double m_lyricsScroll = 0;
    double m_lyricsBrowseMaximum = 0;
    std::optional<double> m_lyricsBrowse;
    int m_lyricsLastIndex = -1;
    int m_lyricsPrefetchIndex = -1;
    int m_lyricsLineUpdates = 0;
    std::optional<double> m_lyricsTarget;
    std::optional<UiMotion::ReelCurve> m_lyricsCurve;
    int m_lyricsPlainOffset = 0;
    void finishPage();
    void updateLyricsColors(double time);
    void revealLyricsControls();
    void suspendLyricsControls();
    void musicAction(const QStringList &parts, const QString &action);
    void playerAction(const QStringList &parts);
    QJsonArray ink() const;
    void op(QJsonArray command);
    void save();
    void restore();
    void alpha(double value);
    void translate(double x, double y);
    void scale(double x, double y);
    void clip(double x, double y, double width, double height);
    void fill(double x, double y, double width, double height, QJsonArray color = {});
    void text(QString value, double x, double y, double size, QString weight = "regular", double tracking = 0,
              QJsonArray color = {});
    void blurText(QString value, double x, double y, double size, QString weight = "regular",
                  double tracking = 0, QJsonArray color = {}, double radius = 1.6);
    void aligned(QString value, double x, double y, double size, QString weight = "regular",
                 double tracking = 0);
    QString fit(QString value, double size, double width, QString weight = "regular");
    void limited(QString value, double x, double y, double size, double width, QString weight = "regular");
    void centeredText(QString value, double x, double cy, double size, QString weight = "regular",
                      bool horizontal = false);
    void rollingText(QString key, QString value, double x, double y, double size, QString weight = "regular",
                     double tracking = 0, bool numeric = false);
    void roll(QString key, QString value, double x, double y, double size, double width,
              QString weight = "regular", bool numeric = false);
    void hit(double x, double y, double width, double height, QString action, QString label = {});
    void button(QString label, double x, double y, double width, double height, QString action, double size,
                QString weight = "regular");
    void pluginButton(const QString &label, double x, double y, double width, double height,
                      const QString &action, double size, bool primary = false, QJsonArray color = {});
    void control(QString label, double x, double y, double width, QString action, bool outlined = false);
    void rule(double x, double y, double width, double opacity = 0.4);
    void image(QString key, double x, double y, double width, double height);
    void art(QString key, double x, double y, double size, int count = -1, double tracking = 0,
             QJsonArray color = {});
    void brand();
    static double navigationLeft(double width);
    void archiveMask(double width);
    void brandLine(int index);
    void navigation(double width);
    void footer(double width);
    void empty(double width);
    void archive(double width);
    void archiveShortcutGuide(bool canReturnToPlaying);
    void archiveTouchGuide();
    void archiveTutorialClose(double x, double centerY);
    double shortcutGuideRow(double cy, double keyX, const QString &label, const QStringList &keys,
                            bool longPress = false, const QString &gestureIcon = {});
    void cornerChoice(double x, double y, const QString &label, const QString &action, bool checked);
    QString detailIdLabel(const QString &raw);
    void archiveTabButton(double width);
    void archiveOverviewHeader(double width);
    void archiveGestureHint(double width);
    void archiveChrome(double dx, double dy, const std::function<void()> &draw);
    void archiveTrackList(double x, double width);
    double archiveTrackPosition(int selected);
    void archiveTrackRuler(double x, double centerY, const QVector<TrackRulerRow> &rows);
    void actionButton(QString label, double x, double y, double width, QString action, bool primary = false);
    void detail(double width, double opacity);
    void movePageToGlass(const QRectF &bounds, QJsonArray underlay);
    void paintFrostedPanel(const QRectF &bounds, double radius, double opacity);
    void paintFrostedPage(const QRectF &bounds);
    QColor glassInsetColor() const;
    QJsonArray glassInsetFill() const;
    void albumTrackList(double x, double width);
    void lyricsPanel(double x, double width);
    void commentsPanel(double x, double width);
    QString body() const;
    void container(double width, double opacity);
    void viewer(double width);
    std::array<double, 2> rowMotion(const QString &signature, int index);
    void modalDraw(double width);
    void paintModalScrim(double width);
    void paintModal(double width, bool glass);
    void loginPanel(double x, double y, double width);
    void libraryPanel(double x, double y, double width);
    void savedPanel(double x, double y, double width);
    // 个人库沿用检索页的工具条、结果列表和页脚结构，外框几何仍由弹窗宿主决定。
    void libraryToolbar(double x, double y, double width);
    void libraryResultList(double x, double y, double width);
    DiscoverArtwork &prepareLibraryArtwork(const QVector<Row> &rows, int lane, int first, int last,
                                            bool gallery = false);
    void libraryFooter(double x, double y, double width);
    void libraryOutlineButton(const QRectF &rect, const QString &label, const QString &action, double size,
                              bool plus = false);
    double libraryToolbarActionWidth() const;
    double savedScrollMaximum() const;
    void ensureSavedFilled();
    // 检索面板按工具条、结果列表和页脚拆分，外框几何仍由弹窗宿主决定。
    void searchPanel(double x, double y, double width);
    void searchToolbar(double x, double y, double width);
    void searchResultList(double x, double y, double width);
    void resultListRow(const Row &entry, double x, double y, double width, const QString &query, int lane,
                       const QString &coverKey = {});
    void searchTitle(const QString &title, const QString &query, double x, double y, double size,
                     double width);
    void searchFooter(double x, double y, double width);
    double searchScrollMaximum() const;
    void resetResultViews();
    void ensureSearchFilled();
    void discoverPanel(double x, double y, double width, bool glass = false);
    void localPanel(double x, double y, double width);
    void playerBar(double x, double y, double width);
    void playerPanel(double x, double y, double width);
    void downloadPanel(double x, double y, double width);
    QStringList providerPlaylistEditors() const;
    QRectF pluginMarketViewport(double width) const;
    QRectF pluginInstalledViewport(double width) const;
    double pluginMarketScrollMaximum() const;
    double pluginInstalledScrollMaximum() const;
    double paintProviderCards(double x, double y, double width);
    void pluginsPanel(double x, double y, double width);
    void pluginInstallPanel(double x, double y, double width);
    QStringList pluginInstallLines() const;
    void pluginDetailPanel(double x, double y, double width);
    void settingsPanel(double x, double y, double width);
    bool desktopSettingsOpen() const;
    bool compactSettingsOpen() const;
    bool categorizedSettingsOpen() const;
    MusicLibrary::TrackAction m_discClickAction = MusicLibrary::TrackAction::Play;
    MusicLibrary::TrackAction m_enterAction = MusicLibrary::TrackAction::Play;
    MusicLibrary::TrackAction m_wheelAction = MusicLibrary::TrackAction::Play;
    MusicLibrary::TrackAction m_dragAction = MusicLibrary::TrackAction::Play;
    MusicLibrary::TrackAction m_trackKeyAction = MusicLibrary::TrackAction::Preview;
    bool m_columnKeyPlays = false;
    bool m_showArchiveTutorial = true;
    bool desktopSettingsWide() const;
    QRectF desktopSettingsViewport() const;
    QRectF desktopSettingsSearchRect() const;
    void desktopSettingsPanel(bool glass);
    SettingsCard::Model categorizedSettingsModel();
    void prepareCompactSettings();
    void advanceSettingsFlick(double time);
    void continueCompactScroll(double movement, bool archive);
    void findSettingsMatches(const SettingsCard::Model &model, const QString &query);
    bool categorizedSettingsAction(const QString &value);
    bool categorizedSettingsKey(const QString &value, bool command);
    void rememberSettingsPage();
    QHash<QString, double> &settingsOffsets();
    void paintSettingsCards(const SettingsCard::Model &model, const SettingsCard::Layout &layout);
    QVector<ResponsiveHudContent::Item> settingsCustomContent(const QString &renderer, double width);
    void paintNarrowSettingsCustomSection(const QString &renderer, const QRectF &body);
    QString m_settingsCategory = "playback";
    QString m_settingsSearch;
    QString m_settingsFocus;
    QHash<QString, double> m_settingsOffsets;
    QHash<QString, double> m_compactSettingsOffsets;
    QHash<QString, QString> m_settingsFocusByCategory;
    double m_settingsStageWidth = 1920;
    bool m_settingsShowCategories = true;
    bool m_archiveShortcutSettings = false;
    QList<ResponsiveHudLayout::SettingsMatch> m_settingsMatches;
    QString m_settingsTarget;
    QString m_settingsTargetRenderer;
    QString m_settingsTargetAction;
    std::optional<HudScroll::Flick> m_settingsFlick;
    void paintSettingsCustomSection(const QString &renderer, const QRectF &body, double scroll);
    SettingsSchema::SettingsContext settingsContext() const;
    void applySettingValue(const QString &id, const QString &value);
    void restoreSettingsDefaults();
    void refreshDesktopLyricsLayout();
    void refreshDesktopLyricsAppearance();
    void desktopLyricsPanel(double x, double y, double width);
    void applyDesktopLyricsAction(const QString &value);
#ifdef Q_OS_MACOS
    void menuBarLyricsPanel(double x, double y, double width);
    void applyMenuBarLyricsAction(const QString &value);
#endif
    void qualityPanel(double x, double y, double width);
    void qualityChoice(const QString &id, int number, double x, double y, double width, bool featured);
    void logo(double x, double y, double width);
    void boot(double width);
    void drawStartupProgress(double stageWidth);
    void scan(const QJsonObject &boot);
    static QString clock(double ms);
};
