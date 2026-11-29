#pragma once

#include <QHash>
#include <QJsonArray>
#include <QJsonObject>
#include <QMutex>
#include <QObject>
#include <QSet>
#include <QString>
#include <QStringList>
#include <memory>
#include <optional>

struct AudioCacheMeta {
    QString provider;
    QString trackId;
    QString title;
    QString artist;
    QString album;
    QString cover;
    qint64 durationMs = 0;
    QString quality;
    QString format;
    qint64 bitrate = 0;
    bool alternative = false;
};

struct AudioCacheEntry {
    QString cacheKey;
    QString blobName;
    QString blobPath;
    qint64 sizeBytes = 0;
    qint64 createdAt = 0;
    qint64 accessedAt = 0;
    AudioCacheMeta meta;

    QJsonObject toJson() const;
};

struct AudioCacheStats {
    qint64 entryCount = 0;
    qint64 totalBytes = 0;
    qint64 limitMiB = 2048;
    bool available = false;

    QJsonObject toJson() const;
};

struct AudioCacheRemoval {
    qint64 removedCount = 0;
    qint64 freedBytes = 0;
    qint64 deferredCount = 0;
    qint64 remainingCount = 0;
    qint64 remainingBytes = 0;

    QJsonObject toJson() const;
};

class AudioCacheStore;

/** 活跃音频缓存文件的 RAII 钉住守卫，防止播放或分析期间被淘汰或误删物理文件。 */
class AudioCachePin {
  public:
    AudioCachePin() = default;
    AudioCachePin(std::weak_ptr<AudioCacheStore> store, QString cacheKey, QString filePath);
    ~AudioCachePin();
    AudioCachePin(const AudioCachePin &) = delete;
    AudioCachePin &operator=(const AudioCachePin &) = delete;
    AudioCachePin(AudioCachePin &&other) noexcept;
    AudioCachePin &operator=(AudioCachePin &&other) noexcept;
    void release();
    bool valid() const {
        return !m_cacheKey.isEmpty() && !m_filePath.isEmpty();
    }
    const QString &cacheKey() const {
        return m_cacheKey;
    }
    const QString &filePath() const {
        return m_filePath;
    }

  private:
    std::weak_ptr<AudioCacheStore> m_store;
    QString m_cacheKey;
    QString m_filePath;
};

/**
 * 远程音频流本地持久化缓存仓库（单写入者）。
 * 管理 SQLite/JSON 索引、blobs 音频文件、staging 临时区、LRU 配额淘汰与跨平台延迟删盘。
 */
class AudioCacheStore : public std::enable_shared_from_this<AudioCacheStore> {
  public:
    static constexpr qint64 DefaultLimitMiB = 2048;
    static constexpr qint64 MaxSingleEntryBytes = 512LL * 1024 * 1024;
    static constexpr qint64 AccessTouchIntervalMs = 60LL * 1000;

    explicit AudioCacheStore(QString rootDirectory, qint64 limitMiB = DefaultLimitMiB);
    ~AudioCacheStore();

    /** 初始化目录、独占锁与索引，并清理残留的孤儿临时文件和无索引音频文件。 */
    bool open();
    bool isAvailable() const;
    bool isEnabled() const;
    qint64 limitMiB() const;
    QString rootDirectory() const;

    static QString makeKey(const QString &provider, const QString &trackId, const QString &quality,
                           bool alternative);
    static QString sanitizeExtension(const QString &extension);
    static QString sniffMagicExtension(const QByteArray &header);
    static QString sniffExtension(const QByteArray &header, const QString &contentType,
                                  const QString &urlPath);
    static QString mimeTypeForExtension(const QString &extension);

    /** 为新的边下边播会话生成 staging 临时文件路径。 */
    QString allocateStagingPath(const QString &sessionId) const;

    /** 按精确音质与来源查找完整缓存。 */
    std::optional<AudioCacheEntry> lookup(const QString &provider, const QString &trackId,
                                          const QString &quality, bool alternative);

    /** 查找同一曲目已缓存的最高优先级条目（按音质体积/最近访问优先，用于离线回退）。 */
    std::optional<AudioCacheEntry> lookupBest(const QString &provider, const QString &trackId,
                                              bool alternative);

    /** 判断某曲目是否至少存在一条可用本地缓存。 */
    bool hasAnyEntry(const QString &provider, const QString &trackId) const;

    /** 钉住缓存文件，防止播放/代理/过渡分析期间物理文件被提前删除。 */
    AudioCachePin pin(const QString &cacheKey, const QString &filePath);

    /** 完整下载校验通过后，将 staging 文件原子提交到 blobs/ 并写入索引与触发 LRU 淘汰；可原子返回 Pin
     * 防止立即被淘汰。 */
    std::optional<AudioCacheEntry> commitStaging(const QString &stagingPath, const QString &extension,
                                                 const AudioCacheMeta &meta, AudioCachePin *outPin = nullptr);

    /** 返回按最近播放/缓存时间倒序排列的全部缓存条目。 */
    QVector<AudioCacheEntry> listEntries() const;
    AudioCacheStats stats() const;

    /** 按 cacheKey 批量删除条目；正在播放占用的文件会立即移出索引并延后删盘。 */
    AudioCacheRemoval removeKeys(const QStringList &keys);
    AudioCacheRemoval clearAll();
    AudioCacheStats setLimitMiB(qint64 limitMiB);

  private:
    friend class AudioCachePin;
    struct DatabaseState;

    void unpin(const QString &cacheKey, const QString &filePath);
    bool openDatabaseLocked();
    void loadIndexLocked();
    void cleanupOrphansLocked();
    bool persistUpsertLocked(const AudioCacheEntry &entry);
    bool persistDeleteLocked(const QStringList &keys);
    bool persistTouchLocked(const QString &cacheKey, qint64 accessedAt);
    bool persistJsonFallbackLocked();
    void evictIfNeededLocked();
    bool removeOrDeferFileLocked(const QString &filePath, bool &deferred);
    void flushDeferredDeletesLocked();
    QString blobsDirectory() const;
    QString stagingDirectory() const;

    QString m_rootDirectory;
    mutable QMutex m_mutex;
    qint64 m_limitMiB = DefaultLimitMiB;
    bool m_available = false;
    std::unique_ptr<DatabaseState> m_db;
    QHash<QString, AudioCacheEntry> m_entries;
    QHash<QString, int> m_pinnedKeys;
    QHash<QString, int> m_pinnedPaths;
    QSet<QString> m_deferredDeletes;
};
