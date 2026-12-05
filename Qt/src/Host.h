#pragma once
#include "AudioPlayer.h"
#include "PlatformFeatures.h"
#include "PlaybackDiagnostics.h"
#include "AppUpdater.h"
#include <QCache>
#include <QDeadlineTimer>
#include <QImage>
#include <QJsonObject>
#include <QJsonArray>
#include <QNetworkAccessManager>
#include <QObject>
#include "BridgeProcess.h"
#include "PlaybackConnection.h"
#include "storage/StorageCoordinator.h"
#include "storage/CacheManager.h"
#include <QQueue>
#include <QLockFile>
#include <QTemporaryDir>
#include <QTimer>
#include <functional>
#if defined(Q_OS_MACOS) || defined(Q_OS_IOS) || defined(Q_OS_WIN)
#include "AppleTransitionPlan.h"
#endif

inline constexpr int CoverThumbnailDimension = 128;

// 系统边界：只通过管道调用锁定的上游；凭据不进入参数、环境或日志。
class Host : public QObject {
    Q_OBJECT
  public:
    using JsonReply = std::function<void(QJsonObject, QString)>;
    using TextReply = std::function<void(QString)>;
    explicit Host(QString root, bool offline = false, QObject *parent = nullptr, bool playbackOnly = false,
                  PlaybackConnection *connection = nullptr, QString isolatedCachePath = {});
    ~Host() override;
    void requestJson(QString route, QJsonObject params, JsonReply callback);
    void schedule(int ms, std::function<void()> callback);
    void loadCover(QString url, TextReply callback, int maximumDimension = 1024,
                   bool allowPlaybackOnly = false);
    void loadArchiveSpineColor(const QString &url, std::function<void(QColor)> callback);
    void lookupArchiveSpineColor(const QString &url, std::function<void(QColor)> callback);
    void playOfficial(QString id, TextReply callback);
    Q_INVOKABLE void invalidate() {
        emit invalidated();
    }
    Q_INVOKABLE bool authenticated() const;
    Q_INVOKABLE bool hasCredential(QString value) const;
    Q_INVOKABLE QString saveCredential();
    Q_INVOKABLE void logout();
    Q_INVOKABLE void bumpEpoch();
    Q_INVOKABLE void setProvider(QString provider);
    Q_INVOKABLE void setProviderVariant(QString variant);
    Q_INVOKABLE void acceptCookies(QString json, int responseEpoch, QString credentialKey = {},
                                   QString provider = {});
    Q_INVOKABLE QJsonArray pluginManagerState() const;
    Q_INVOKABLE QJsonObject pluginDetail(QString id) const;
    Q_INVOKABLE QJsonObject pluginMarketplaceState() const;
    Q_INVOKABLE void checkPluginUpdates();
    Q_INVOKABLE void refreshPluginMarketplace();
    Q_INVOKABLE QString installMarketplacePlugin(QString id);
    Q_INVOKABLE bool pluginEnabled(QString id) const;
    bool pluginSupportsLogin(const QString &id) const;
    Q_INVOKABLE bool pluginUpdateAvailable(QString id) const;
    Q_INVOKABLE QString setPluginEnabled(QString id, bool enabled);
    Q_INVOKABLE QString rollbackPlugin(QString id);
    Q_INVOKABLE QString uninstallPlugin(QString id);
    QString importPluginPackage(const QUrl &url);
    void confirmPluginInstall();
    void cancelPluginInstall();
    bool pluginInstallPending() const {
        return bool(m_pluginStaging);
    }
    QJsonObject pluginCatalog() const;
    void reloadPlugins();
    // v2 凭据封装：按 provider 隔离 cookie 与 secretState；旧扁平 jar 在加载时迁移。
    static QJsonObject migrateCredential(const QJsonObject &legacy);
    static QJsonObject credentialCookies(const QJsonObject &credentials, const QString &provider,
                                         const QString &edition = {});
    // v2 凭据按原样序列化；旧扁平投影降级兼容已移除。
    static QJsonObject storageCredential(const QJsonObject &credentials);
    Q_INVOKABLE QString qr(QString key);
    Q_INVOKABLE QString qrImage(QString data);
    Q_INVOKABLE void mediaMetadata(QString title, QString artist, QString album,
                                   const QString &coverUrl = {});
    Q_INVOKABLE bool mediaLoad(QString url, bool alternative = false, double position = 0,
                               bool paused = false);
    bool mediaLoadWithCache(QString url, bool alternative, double position, bool paused,
                            AudioPlayer::CacheOptions cacheOptions);
    bool isStreamingAudioCacheActive() const;
    Q_INVOKABLE void mediaControl(QString action, double value = 0);
    Q_INVOKABLE QVariantMap mediaState() const;
    /** 播放服务同步当前模式、曲目身份与队列边界，供系统媒体控件展示循环/随机与能力状态。 */
    void setMediaContext(QString mode, QString trackId, bool canNext, bool canPrev);
    bool isMusicPlaybackRequested() const;
#if defined(Q_OS_MACOS) || defined(Q_OS_IOS) || defined(Q_OS_WIN)
    void setAppleTransitionPreparation(AppleTransitionPreparation preparation);
    bool prepareAppleTransition(const QUrl &next, bool alternative,
                                AudioPlayer::CacheOptions nextCacheOptions = {});
    void cancelAppleTransition();
#endif
    Q_INVOKABLE void copy(QString text);
    Q_INVOKABLE void open(QString url);
    Q_INVOKABLE QString modifierKey() const {
#ifdef Q_OS_DARWIN
        return QStringLiteral("⌘");
#else
        return QStringLiteral("Ctrl");
#endif
    }
    Q_INVOKABLE bool systemDark() const;
    Q_INVOKABLE void invalidateMetadata();
    Q_INVOKABLE void clearCache();
    QJsonObject clearNetworkImages();
    void clearMetadata(StorageCoordinator::Completion done);
    Q_INVOKABLE QString preference(QString key) const;
    void readPreferenceAsync(const QString &key, TextReply callback);
    Q_INVOKABLE void setPreference(QString key, QString value);
    QString writeStoragePreference(const QString &key, const QString &value);
    void forgetPreference(const QString &key);
    CacheManager *cacheManager() const;
    std::shared_ptr<AudioCacheStore> audioCacheStore() const;
    QJsonObject audioCacheList() const;
    QJsonObject audioCacheDelete(const QStringList &keys);
    QJsonObject audioCacheClear();
    QJsonObject audioCacheSetLimit(qint64 limitMiB);
    QString cacheAccountScope(const QString &service) const;
    QString cacheVariant(const QString &service) const;
    QByteArray cacheScopeIdentity(const QString &service) const;
    // 设置 Schema 与回归测试共用同一份偏好键白名单。
    static bool isPreferenceKey(const QString &key);
    Q_INVOKABLE bool activates() const;
    Q_INVOKABLE void setActivates(bool value);
    Q_INVOKABLE QString asset(QString name) const;
    Q_INVOKABLE QString read(QString name) const;
    QImage image(const QString &key) const;
    void fixtureImage(const QString &key, const QImage &image);
    PlaybackDiagnostics playbackDiagnostics;
    void enablePlaybackDiagnostics(bool enabled);
    QJsonObject playbackSnapshot() const;
    AppUpdater updater;
    QString root;
    bool offline;
    std::function<QJsonObject(QString, QJsonObject)> fixture;
    QJsonObject credentials;
    int epoch = 0;
    int interval = 1200;
    static int lifetime(const QString &route);
    static QString cacheKey(QString scope, QString route, QJsonObject params);
    void shutdown();
    PlaybackConnection *playbackConnection() const {
        return remote;
    }
    void trimMemory(const QStringList &retainedImages);
    void restoreMemoryBudget() {
        images.setMaxCost(32 * 1024);
    }

  signals:
    void preferenceChanged(QString key, QString value);
    void mediaAction(QString action);
    /** 系统媒体控件请求的绝对跳转，单位毫秒；单独成信号，避免改动既有 mediaAction 的签名。 */
    void mediaSeek(qlonglong positionMs);
    /** 系统媒体控件写入的音量与播放模式；MPRIS 这类双向接口需要，macOS/Windows 不会发出。 */
    void mediaVolume(double volume);
    void mediaMode(QString mode);
    void mediaChanged();
#if defined(Q_OS_MACOS) || defined(Q_OS_IOS) || defined(Q_OS_WIN)
    void appleTransitionCommitted();
#endif
    void audioSpectrumChanged(QJsonArray levels);
    void playbackDiagnostic(QString event, QJsonObject values);
    void invalidated();
    void coverCacheCleared();
    void pluginsReloaded();
    void pluginInstallConfirmation(QJsonObject details);
    void pluginInstallFinished(QString error);
    void pluginRuntimeFailed(QString id, QString reason);

  private:
    bool canLoadLocalCover() const;
    friend class AudioPlayerRegression;
    struct Waiter {
        JsonReply callback;
        int epoch;
    };
    struct CoverWaiter {
        TextReply callback;
        int epoch;
    };
    struct Work {
        QString id, route, key;
        QJsonObject params, cookies;
        QList<Waiter> waiters;
        std::optional<CacheKey> diskKey;
        quint64 diskGeneration = 0;
        int cacheRevision = 0;
        bool bypassCache = false;
#ifdef Q_OS_IOS
        bool retriedAfterDisconnect = false;
#endif
    };
    struct Entry {
        qint64 expiry;
        QJsonObject body;
    };
    QHash<QString, QList<CoverWaiter>> coverFlights;
    QHash<QString, Entry> cache;
    QHash<QString, Work> flights;
    QHash<QString, QString> pending;
    QQueue<QString> queue;
    BridgeProcess child;
#ifdef Q_OS_WIN
    quint64 m_bridgeGeneration = 0;
    void resolveBridgeProxy(const QJsonObject &message);
#endif
    std::unique_ptr<AudioPlayer> audio;
    std::unique_ptr<QTemporaryDir> temporary;
    QByteArray buffer;
    QString mediaTitle, mediaArtist, mediaAlbum;
    /** 系统媒体控件需要的播放模式与队列身份；只随媒体快照上报，不进入界面状态。 */
    QString mediaPlaybackMode = QStringLiteral("all"), mediaPlaybackTrackId;
    bool mediaPlaybackCanNext = false, mediaPlaybackCanPrev = false;
    /** 系统媒体控件的封面：URL 是 QML 上报的原始地址，Path 是下载到私有缓存的落盘结果。 */
    QString mediaCoverUrl, mediaCoverPath;
    void refreshMediaCover();
    int metadataRevision = 0;
    std::unique_ptr<CacheManager> m_cacheManager;
    std::shared_ptr<AudioCacheStore> m_audioCacheStore;
    std::unique_ptr<LocalAudioCacheProxy> m_audioCacheProxy;
    quint64 imageCacheGeneration = 0;
    mutable qint64 lastMediaUpdate = 0;
    QNetworkAccessManager network;
    QJsonObject m_pluginCatalog;
    QJsonObject m_pluginRuntimeProblems;
    QJsonObject m_marketComparisons;
    QJsonObject m_preparedPlugin;
    std::unique_ptr<QTemporaryDir> m_pluginStaging;
    std::unique_ptr<QLockFile> m_pluginStageLease;
    QJsonArray marketplacePlugins;
    QString marketplaceStatus;
    QString marketplaceCompatibilityNotice;
    bool marketplaceLoading = false;
    bool marketplaceInstalling = false;
    QString marketplaceInstallId;
    QString marketplaceInstallFile;
    int marketplaceInstallFilesDone = 0;
    int marketplaceInstallFilesTotal = 0;
    qint64 marketplaceInstallBytes = 0;
    qint64 marketplaceInstallFileBytes = 0;
    qint64 marketplaceInstallFileTotal = 0;
    qint64 marketplaceInstallStartedAt = 0;
    qint64 marketplaceInstallLastEmit = 0;
    double marketplaceInstallSpeed = 0;
    double marketplaceInstallProgress = 0;
    void updateMarketplaceInstallProgress(bool force = false);
    QString pluginRoot() const;
    QJsonObject pluginControlRequest(const QString &control) const;
    void refreshPluginCatalog(bool reloadService = false);
    void updateMarketplaceComparisons();
    QString beginPluginInstall(const QString &id = {});
    void preparePlugin(QString source, QString kind, QString origin, const QJsonObject &expected = {});
    void finishPluginInstall(const QString &error);
    QString pluginDirectory(const QString &id) const;
    QString pluginProblem(const QString &id) const;
    void markPluginRuntimeFailure(const QString &id, const QString &reason);
    QJsonArray installedPluginManifests() const;
    QStringList disabledPlugins() const;
    bool writeDisabledPlugins(const QStringList &disabled);
    QString marketplaceUrl() const;
    void readMarketplaceJson(const QUrl &url,
                             std::function<void(const QJsonDocument &, const QString &)> done,
                             std::function<bool(const QJsonDocument &)> prefersHistory = {});
    void downloadPluginPackage(const QList<QUrl> &urls, const QString &path, qint64 size,
                               const QByteArray &sha256, bool useMirrors, QDeadlineTimer deadline, TextReply done);
    mutable QCache<QString, QImage> images{32 * 1024};
    mutable QCache<QString, QImage> thumbnailImages{8 * 1024};
    qint64 lastStart = 0;
    QHash<QString, qint64> blockedUntil;
    QJsonObject cookiesFor(const QString &provider) const;
    QString variantFor(const QString &provider) const;
    void setCookiesFor(const QString &provider, const QJsonObject &cookies);
    QJsonObject secretsFor(const QString &provider) const;
    void setSecretsFor(const QString &provider, const QJsonObject &secrets);
    QJsonObject cookieSlice(const QString &provider) const;
    QString provider;
    QString providerVariant = "standard";
    QString active;
    bool stopped = false;
    bool audioDiagnosticsEnabled = false;
#if defined(Q_OS_MACOS) || defined(Q_OS_IOS) || defined(Q_OS_WIN)
    AppleTransitionPreparation appleTransitionPreparation = AppleTransitionPreparation::WaitingForPlayback;
#endif
    bool audioSpectrumEnabled = false;
    PlaybackConnection *remote = nullptr;
    mutable QHash<QString, QString> remotePreferences;
    bool playbackOnly = false;
    int diagnosticRequestSerial = 0;
    void pump();
    void dispatchRequest(const QString &key);
    void clearLegacyMetadata(StorageCoordinator::Completion done);
    void ensureAudioPlayer();
    void recordPlaybackDiagnostic(const QString &event, const QJsonObject &values);
    void send(QString key);
    void finish(QString key, QJsonObject response, QString error = {});
    void respond(const Waiter &waiter, QJsonObject response, QString error);
};
QByteArray platformCredential();
QString platformSaveCredential(const QByteArray &data);
void platformDeleteCredential();
QImage platformQR(const QString &text);
void platformPlay(const QString &id, const QJsonObject &config, bool activate,
                  std::function<void(QString)> done);
bool platformActivates();
void platformSetActivates(bool value);

void platformMediaCommands(std::function<void(QString, double)> callback);
void platformMediaInfo(QString title, QString artist, QString album, QVariantMap state,
                       const QString &coverPath = {});
#ifdef Q_OS_WIN
void platformSetApplicationIdentity();
void platformRegisterMediaApplication(const QString &guiExecutable);
#endif
#ifdef Q_OS_IOS
std::unique_ptr<QObject> beginIOSPlaybackBackgroundTask();
#endif
#ifdef Q_OS_MACOS
void platformInterfaceMediaCommands(std::function<void(QString)> callback);
void platformInterfaceMediaInfo(bool hasTrack);
#endif
