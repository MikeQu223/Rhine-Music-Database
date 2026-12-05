#pragma once
#include "MusicPlayer.h"
#include "CommentsController.h"
#include "LocalMusicLibrary.h"
#include "LocalCollections.h"
#include <QHash>
#include <QSet>
#include <array>
#include <memory>
#include <optional>

class MusicDiscover;
class QTimer;
class RenderCacheStorage;

struct MusicDirectory {
    std::shared_ptr<MusicDirectory> parent;
    QJsonObject item;
    QJsonArray songs;
    QString sortField = "none";
    bool sortDescending = false;
    QJsonArray orderedSongs() const;
    int movementToSlot(int lane, int row) const;
    void updateSongs(QJsonArray values, QString field, std::optional<bool> descending = std::nullopt);
    mutable QJsonArray cachedSongs;
    mutable QJsonArray sortedSongs;
    mutable QString cachedSortField;
    mutable bool cachedSortDescending = false;
    QJsonArray ids;
    QJsonArray albums;
    int cursor = 0;
    int prefetchedCursor = -1;
    int index = 0;
    int anchor = 0;
    int page = 0;
    int parentPhysical = 0;
    int parentLane = 0;
    QJsonObject parentItem;
    int albumCursor = 0;
    int artistSongCursor = 0;
    bool artistSongsPaged = false;
    bool artistSongsMore = false;
    bool playArtistWhenLoaded = false;
    bool albumsMore = false;
    bool albumsLoading = false;
};

class MusicLibrary : public QObject {
    Q_OBJECT
  public:
    using Completion = std::function<void(bool)>;
    struct ArchiveColumn {
        QString key;
        QString title;
        QString kind;
        QString subtitle;
        int position = 0;
        int selected = 0;
        QJsonArray songs;
        bool loading = false;
        int total = -1;
    };
    void setDesktopArchiveEnabled(bool enabled);
    void restoreArchivePlaybackSelection();
    bool desktopArchiveEnabled() const { return m_desktopArchiveEnabled; }
    bool desktopArchiveViewing() const;
    quint64 archiveContentRevision() const { return m_archiveContentRevision; }
    QVector<ArchiveColumn> archiveColumns() const;
    QHash<int, QJsonObject> archiveSlotSpines() const;
    int archiveColumnPosition() const;
    int archiveColumnStepOffset(bool forward) const;
    QString archivePlaybackKey() const;
    bool archiveSelectionIsPlaybackSource() const;
    bool archiveCanReturnToPlaybackSource() const;
    bool archiveReturnToPlaybackSource();
    enum class TrackAction { Preview, Play, Details };
    bool archiveMoveDetailTrack(int step, TrackAction action);
    int archiveTrackIndex() const;
    int archiveSourceLane() const;
    void prefetchArchiveOverview(std::optional<int> position);
    enum class PluginArchivePreload { Catalog, Tracks, Ready, Deferred };
    void preloadPluginArchive();
    PluginArchivePreload pluginArchivePreloadStage() const;
    void finishPluginArchivePreload();
    bool archiveMoveColumn(int step, bool fromDetail = false, bool play = false);
    bool archiveSelectColumnAtPosition(int position);
    bool archiveMoveTrack(int step, bool play);
    bool archiveCommitTrackTarget(qint64 index, bool play);
    bool archivePlayPendingTrack();
    bool archiveTrackHasMore() const;
    bool archiveSelectTrack(int index, bool play);
    bool playSelectedArchiveTrack();
    bool appendSelectedArchiveTrack();
    bool queueSelectedArchiveTrackNext();
    bool selectArchiveTrack(qint64 index, TrackAction action, bool cyclic);
    bool archiveHasReturn() const;
    bool archiveBack();
    bool openArchiveCollection(QJsonObject item, bool play = false, bool fromDiscovery = false);
    bool openArchiveSnapshot(QString title, QJsonArray songs, QJsonObject selected, bool play,
                             bool fromDiscovery = false);
    bool openDiscoveredSong(QString title, const QJsonArray &songs, const QJsonObject &song);
    MusicLibrary(Host *host, const QJsonObject &content, QObject *parent = nullptr);
    ~MusicLibrary() override;
    QJsonObject sessionState() const;
    bool restoreSessionState(const QJsonObject &saved);
    void changed();
    bool isLocal() const {
        return provider == "local";
    }
    bool isSiren() const {
        return provider == "siren";
    }
    void refreshLocal();
    void loadSirenSource(int lane);
    void loadSirenCatalog();
    void refreshSirenPlaylists();
    void searchSirenLocal(QString query, QString kind, int start, bool more);
    bool openSirenAllSongs();
    void clearCaches(StorageCoordinator::Completion done);
    void storageStats(StorageCoordinator::Completion done);
    void loadAudioCache(std::function<void(QJsonObject)> done);
    void deleteAudioCache(const QStringList &keys, std::function<void(QJsonObject)> done);
    void clearAudioCache(std::function<void(QJsonObject)> done);
    void setAudioCacheLimit(qint64 limitMiB, std::function<void(QJsonObject)> done);
    void registerRenderCache(RenderCacheStorage &cache);
    void clearHistory(StorageCoordinator::Completion done);
    void searchLocal(QString text, QString kind = {});
    void importLocal(const QStringList &paths);
    std::unique_ptr<LocalMusicLibrary> local;
    std::unique_ptr<LocalCollections> collections;
    void reloadSirenCollections();
    void observe(int selected);
    void choose(QJsonObject value, bool containerDetails = false,
                std::optional<bool> showDetails = std::nullopt);
    void search(QString text, QString kind = {}, bool more = false);
    void suggest(QString text);
    void showSource(int lane);
    void selectResult(int index, int lane, bool open = true);
    void selectLibraryIndex(int index);
    void next(int direction);
    void loadMoreSource(int lane);
    void refreshPersonal(int lane);
    void schedulePersonalRefresh(int lane);
    void cancelPersonalRefresh();
    int personalRefreshDelayMs = 2000;
    void loadTrackPage(int start);
    void sameAlbum();
    void openSongAlbum();
    void loadSongWiki();
    void play(bool byUser = true);
    void playDirectory(bool includeAllSongSources = false);
    bool playDirectoryIndex(int index, bool byUser = true);
    bool playSourceIndex(int lane, int index, bool byUser = true);
    void playCollection(QJsonObject value);
    void playArchive(QJsonObject value);
    void playOfficial(QJsonObject value = {});
    struct QueueSource {
        QJsonArray ids;
        QJsonArray items;
    };
    QueueSource directorySource() const;
    QueueSource currentSource() const;
    QString sourceURL(QJsonObject value = {}) const;
    void setGroupView(QString name, QVector<int> indices = {}, int lane = 0);
    QJsonArray sourceItems(int lane) const;
    QJsonArray libraryItems() const;
    QString libraryName() const;
    QVector<int> sourceOrder() const;
    bool laneVisible(int lane) const;
    int libraryTotal() const;
    int libraryIndex() const;
    QString providerName() const;
    QString accountKey() const;
    QString identityName() const;
    bool editable() const;
    bool sourceLoading() const {
        return restoringAccount || searchLoading || personalLoading || sirenCatalogLoading;
    }
    QString sourceMessage(int lane) const;
    bool restoringAccount = false;
    bool accountExpired = false;
    quint64 accountGeneration() const {
        return m_accountGeneration;
    }
    void switchProvider(QString provider, QString edition = {}, Completion done = {});
    void reloadPluginState();
    void restoreAccount(Completion done = {}, bool bypassCache = false);
    void restoreIdentityName();
    void startLogin();
    void cancelLogin(Completion done = {});
    void sendLoginCode(QString phone);
    void captchaLogin(QString phone, QString captcha);
    int smsRetrySeconds() const;
    void logout();
    int loginRetrySeconds() const;
    bool canRegenerateLogin() const;
    void mutate(QString route, QJsonObject values, std::function<void(QJsonObject)> success,
                Completion done = {});
    void like(QJsonObject value = {});
    void subscribe(QJsonObject value = {});
    void playlistForm(QString kind, QString name, QString id = {}, Completion done = {});
    void playlistTrack(QString id, QJsonObject value = {}, bool remove = false, Completion done = {});
    void enterDirectory(QJsonObject value, bool playWhenLoaded = false);
    bool openDaily();
    void loadArtistAlbums();
    void openSongArtist(int index = 0);
    void observeDirectory(int physical);
    void selectDirectory(int index, QString mode = "archive", QString axis = "row", int direction = 1);
    void navigateDirectory(int step, QString axis = {});
    void loadDirectoryPage(std::optional<int> selectAfter = std::nullopt);
    void setDirectorySort(QString field, bool descending);
    void showDirectoryInfo();
    void returnToDirectory();
    void leaveDirectory(bool restore = true);
    void followPlayback(QJsonObject track, bool showDetails = true);
    bool archiveOverviewActive = false;
    bool followPlaybackDetails = true;
    bool followPlaybackForLyrics = false;
    // 开启“切歌不打开详情”后，跟随播放只同步列表选择，不迁入详情场景。
    bool skipDetailOnSwitch = false;
    Host *host;
    MusicApi api;
    MusicPlayer player;
    CommentsController comments;
    std::unique_ptr<MusicDiscover> discover;
    std::array<QJsonArray, 5> lists;
    std::array<int, 5> totals{};
    std::array<int, 5> offsets{};
    std::array<int, 5> sirenOffsets{};
    QJsonArray sirenSongs;
    QJsonArray sirenAlbums;
    bool sirenCatalogLoading = false;
    bool m_pendingSirenSearch = false;
    std::array<bool, 5> hasMore{true, true, true, true, true};
    std::array<int, 5> rowMemory{};
    std::array<QVector<int>, 5> physicalSlots;
    QStringList columns{"搜索结果", "喜欢的歌曲", "我的歌单", "收藏歌单", "收藏专辑"};
    QJsonObject current;
    QJsonArray tracks;
    QJsonArray trackIDs;
    // 记录当前单曲被选中时所在的歌曲列表
    QJsonArray playContext;
    QHash<QString, QJsonObject> details;
    QString searchKind = "song";
    QString keyword;
    QString status = "输入关键词检索音乐";
    QString provider;
    QString providerVariant;
    QString uid;
    QString nickname = "未登录";
    QHash<QString, QString> identityNames;
    int selectedPhysical = -1;
    int selectedLane = 0;
    bool detailLoading = false;
    QString coverImage;
    QString coverKey;
    QString qr;
    QString qrKey;
    QString loginStatus;
    QString loginPhase = "idle";
    QString loginMethod = "qr";
    QJsonObject loginDiagnostics;
    bool accountLoading = false;
    bool wantsSongDetails = false;
    std::shared_ptr<MusicDirectory> directory;
    bool directoryLoading = false;
    bool directoryInfo = false;
    bool searchLoading = false;
    bool personalLoading = false;
    bool trackLoad = false;
    bool albumLoaded = false;
    bool writeLoading = false;
    bool privateSelection = false;
    int searchCursor = 0;
    int playlistCursor = 0;
    int albumCursor = 0;
    int likedCursor = 0;
    int trackCursor = 0;
    std::optional<QJsonArray> likedIDs;
    void replaceLikedIDs(QJsonArray values);
    void clearLikedIDs();
    void insertLikedID(QString id);
    void removeLikedID(const QString &id);
    bool hasLikedID(const QString &id) const;
    // 播放与选中曲目会交替查询喜欢状态；保留少量曲目结果，避免缓存互相覆盖。
    mutable QHash<QString, std::optional<bool>> m_songLikedCache;
    mutable QStringList m_songLikedCacheOrder;
    QSet<QString> m_likedIDIndex;
    QSet<QString> subscriptions;
    QHash<QString, QString> subscriptionStates;
    void loadSubscriptionStatus(const QJsonObject &value);
    bool isSubscribed(const QJsonObject &value) const;
    std::optional<bool> songLiked(const QJsonObject &value) const;
    QJsonObject capabilities;
    QString vipLevel = "unknown";
    void refreshAccountFeatures();
    bool canEditPlaylist(const QJsonObject &value) const;
    bool canMutate(const QString &route) const;
    bool supportsOperation(const QString &operation) const;
    bool commentsAvailable() const;
    QStringList searchHistory;
    QStringList suggestions;
    QString groupName;
    QVector<int> groupIndices;
    int groupLane = -1;
    QJsonObject frame;
    quint64 revision = 0;

  signals:
    void invalidated();
    void playbackInvalidated();
    void selectionRequested(int index, QJsonObject navigation);
    void modeRequested(QString mode);
    void navigationRequested(QString axis, int direction);
    void musicIdentityRequested(QString key);
    void musicClearRequested();
    void archiveCollectionCacheCleared();
    void pluginLoginSucceeded();

  private:
    enum class Change { General, ArchiveSelection };
    void changed(Change change);
    void publishChange(Change change);
    void choose(QJsonObject value, bool containerDetails, std::optional<bool> showDetails, Change change);
    static constexpr int ArchiveCollectionCacheLimit = 16;
    static constexpr int ArchiveCollectionCachedSongs = 600;
    static constexpr int ArchiveCollectionCachedIds = 20000;
    static constexpr qint64 ArchiveCollectionFreshnessMs = 15 * 60 * 1000;
    static constexpr qint64 ArchiveCollectionUnknownFetchMs = -1;
    struct ArchiveEntry {
        QJsonObject item;
        std::shared_ptr<MusicDirectory> folder;
        int lane = 0;
        bool loaded = false;
        bool loading = false;
        quint64 request = 0;
        qint64 fetchedMs = 0;
        quint64 cacheGeneration = 0;
        bool needsDetails = false;
        int sourceLane = 0;
        bool needsRevalidation = false;
    };
    bool m_desktopArchiveEnabled = false;
    bool m_archiveRefreshScheduled = false;
    quint64 m_archiveContentRevision = 0;
    quint64 m_archiveAccountGeneration = 0;
    std::optional<quint64> m_startupArchiveAccount;
    std::optional<bool> m_loginPlaylistCatalogReady;
    std::optional<bool> m_startupArchiveTracksReady;
    QString m_startupArchiveKey;
    quint64 m_archiveRequest = 0;
    quint64 m_archiveDetailRequest = 0;
    quint64 m_archiveCacheGeneration = 0;
    QString m_archiveAccount;
    QStringList m_archiveOrder;
    std::array<QJsonArray, 4> m_archiveSourceItems;
    QHash<QString, ArchiveEntry> m_archiveEntries;
    QJsonObject m_restoredArchiveCollections;
    QSet<int> m_archiveRequestedLanes;
    QHash<int, int> m_archiveRequestedCursors;
    QString m_archiveKey;
    QString m_archiveOverviewKey;
    QString m_archiveRevalidationKey;
    QTimer *m_archiveOverviewTimer = nullptr;
    QString m_archiveReturnKey;
    QString m_archiveReturnDestination;
    int m_archiveReturnTrack = 0;
    QString m_archiveLastRegularKey;
    struct ArchiveTrackRequest {
        QString key;
        qint64 index = 0; // 循环导航时保存相对于当前曲目的步数。
        TrackAction action = TrackAction::Preview;
        int attemptedCursor = -1;
        bool playAll = false;
        bool cyclic = false;
    };
    std::optional<ArchiveTrackRequest> m_archivePendingTrack;
    QString m_archivePlaybackKey;
    std::shared_ptr<MusicDirectory> m_archivePlaybackFolder;
    bool isArchivePlaybackFolder(const std::shared_ptr<MusicDirectory> &folder) const;
    void rememberArchivePlaybackSource(const std::shared_ptr<MusicDirectory> &folder);
    void scheduleArchiveRefresh();
    void refreshDesktopArchive();
    QString archiveItemKey(const QJsonObject &item) const;
    void playDirectoryTrack(const QJsonObject &song, const QueueSource &source, bool restart = false);
    QString archiveKeyAtPosition(int position) const;
    QStringList archiveColumnOrder() const;
    bool isOnlineArchivePlaylist(const QJsonObject &item) const;
    bool archivePlaylistNeedsRevalidation(const ArchiveEntry &entry) const;
    void startArchiveDwell();
    void scheduleArchiveRevalidation();
    void advanceArchiveLoads();
    void archivePlaylistEdited(const QString &id, bool tracksChanged);
    void activateArchiveColumn(const QString &key, bool play = false, bool preserveDetail = false,
                               Change change = Change::General);
    bool openArchiveCollectionColumn(QJsonObject item, bool play, const QString &temporaryKey);
    bool selectArchiveSongForDetail(const QJsonObject &song);
    void loadArchiveColumn(const QString &key, bool refresh = false);
    void finishArchiveLoad(const QString &key, quint64 request, MusicReply reply);
    void loadRestoredArchiveDetails();
    void advanceArchiveTrackPage();
    StorageCoordinator m_storage;
    void searchInternal(QString text, QString kind, bool more);
    void setSearchStatus(QString message);
    QString m_searchStatus;
    void invalidateSongLikedCache();
    struct Cooldown {
        qint64 deadline = 0;
        QString message;
        quint64 token = 0;
    };
    struct Cancellation {
        QVector<Completion> waiters;
    };
    QHash<QString, std::shared_ptr<Cancellation>> m_cancellations;
    QHash<QString, Cooldown> m_cooldowns;
    quint64 m_generation = 0;
    quint64 m_selectionGeneration = 0;
    quint64 m_collectionPlayGeneration = 0;
    quint64 m_accountGeneration = 0;
    quint64 m_directoryGeneration = 0;
    quint64 m_wikiGeneration = 0;
    quint64 m_suggestGeneration = 0;
    quint64 m_subscriptionGeneration = 0;
    quint64 m_playbackLikeGeneration = 0;
    QString m_playbackLikeContext;
    void refreshPlaybackLike();
    void resetLikeState();
    quint64 m_loginGeneration = 0;
    quint64 m_cooldownGeneration = 0;
    qint64 m_smsRetryAtMs = 0;
    MusicApi m_identityApi;
    MusicApi::Valid valid(quint64 token, const quint64 *counter);
    void loadCover(const QJsonObject &value);
    void loadLikedIDs(int lane, quint64 token, QString user);
    void replaceSourceList(int lane, QJsonArray nextItems);
    void refreshPersonalInPlace(int lane);
    void completePersonal(int lane, QString error = {});
    QTimer *m_stayRefreshTimer = nullptr;
    int m_stayRefreshLane = -1;
    quint64 m_stayRefreshGeneration = 0;
    int m_pendingLane = -1;
    bool m_playLiked = false;
    struct SourcePlayback {
        int lane = 0;
        quint64 account = 0;
        quint64 search = 0;
        quint64 selection = 0;
        int cursor = 0;
        bool awaitingPage = false;
    };
    std::optional<SourcePlayback> m_sourcePlayback;
    bool m_sourcePlaybackScheduled = false;
    void continueSourcePlayback();
    QString m_accountError;
    std::array<QString, 5> m_sourceErrors;
    void restoreCachedAccount();
    void rememberIdentityName(QString provider, QString name);
    void reportLoginFailure(const QJsonObject &details, QString message = {});
    void updateLoginCooldown(QString source, Cooldown cooldown);
    void prepareQR(quint64 token);
    void pollQR(quint64 token, int count);
    void confirmLogin(quint64 token, bool captcha = false);
    void updateSmsCooldown();
    void failLogin(const MusicReply &result);
};
