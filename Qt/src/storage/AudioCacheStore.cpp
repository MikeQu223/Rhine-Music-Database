#include "AudioCacheStore.h"

#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QLockFile>
#include <QRegularExpression>
#include <QSaveFile>
#include <QThread>
#include <QUuid>
#include <algorithm>
#include <utility>

#if RHINE_SQL_CACHE
#include <QSqlDatabase>
#include <QSqlError>
#include <QSqlQuery>
#endif

namespace {
constexpr qint64 BytesPerMiB = 1024LL * 1024;

QString nonNullText(const QString &value) {
    return value.isNull() ? QStringLiteral("") : value;
}

bool looksLikeRejectedTextPayload(const QByteArray &header) {
    const auto trimmed = header.trimmed().toLower();
    if (trimmed.isEmpty()) {
        return false;
    }
    return trimmed.startsWith("<!doctype") || trimmed.startsWith("<html") || trimmed.startsWith("<?xml") ||
           trimmed.startsWith("{\"") || trimmed.startsWith("[{\"");
}

bool moveFileAtomicOrReplace(const QString &sourcePath, const QString &targetPath) {
    if (QFile::rename(sourcePath, targetPath)) {
        return true;
    }
    if (QFile::exists(targetPath) && QFile::remove(targetPath) && QFile::rename(sourcePath, targetPath)) {
        return true;
    }
    return false;
}
}

QJsonObject AudioCacheEntry::toJson() const {
    return {
        {"cacheKey", cacheKey},
        {"provider", meta.provider},
        {"trackId", meta.trackId},
        {"title", meta.title},
        {"artist", meta.artist},
        {"album", meta.album},
        {"cover", meta.cover},
        {"durationMs", double(meta.durationMs)},
        {"quality", meta.quality},
        {"format", meta.format},
        {"bitrate", double(meta.bitrate)},
        {"alternative", meta.alternative},
        {"sizeBytes", double(sizeBytes)},
        {"createdAt", double(createdAt)},
        {"accessedAt", double(accessedAt)},
    };
}

QJsonObject AudioCacheStats::toJson() const {
    return {
        {"category", QStringLiteral("audio.cache")},
        {"status", available ? QStringLiteral("available") : QStringLiteral("unavailable")},
        {"entryCount", double(entryCount)},
        {"totalBytes", double(totalBytes)},
        {"fileBytes", double(totalBytes)},
        {"limitMiB", double(limitMiB)},
    };
}

QJsonObject AudioCacheRemoval::toJson() const {
    return {
        {"removedCount", double(removedCount)},     {"freedBytes", double(freedBytes)},
        {"deferredCount", double(deferredCount)},   {"remainingCount", double(remainingCount)},
        {"remainingBytes", double(remainingBytes)},
    };
}

AudioCachePin::AudioCachePin(std::weak_ptr<AudioCacheStore> store, QString cacheKey, QString filePath)
    : m_store(std::move(store)), m_cacheKey(std::move(cacheKey)), m_filePath(std::move(filePath)) {
}

AudioCachePin::~AudioCachePin() {
    release();
}

AudioCachePin::AudioCachePin(AudioCachePin &&other) noexcept
    : m_store(std::move(other.m_store)), m_cacheKey(std::move(other.m_cacheKey)),
      m_filePath(std::move(other.m_filePath)) {
    other.m_cacheKey.clear();
    other.m_filePath.clear();
}

AudioCachePin &AudioCachePin::operator=(AudioCachePin &&other) noexcept {
    if (this != &other) {
        release();
        m_store = std::move(other.m_store);
        m_cacheKey = std::move(other.m_cacheKey);
        m_filePath = std::move(other.m_filePath);
        other.m_cacheKey.clear();
        other.m_filePath.clear();
    }
    return *this;
}

void AudioCachePin::release() {
    if (m_cacheKey.isEmpty() && m_filePath.isEmpty()) {
        return;
    }
    const auto store = m_store.lock();
    const auto key = std::exchange(m_cacheKey, {});
    const auto path = std::exchange(m_filePath, {});
    m_store.reset();
    if (store) {
        store->unpin(key, path);
    }
}

struct AudioCacheStore::DatabaseState {
    std::unique_ptr<QLockFile> lock;
    bool usingSql = false;
#if RHINE_SQL_CACHE
    QSqlDatabase db;
    QThread *ownerThread = nullptr;
    QString dbPath;

    template <typename Fn> bool withDb(Fn &&fn) {
        if (!usingSql) {
            return false;
        }
        if (QThread::currentThread() == ownerThread && db.isOpen()) {
            return fn(db);
        }
        // Qt SQL 连接绑定创建线程；跨线程提交（如流下载线程）使用短生命周期连接，且受外层 m_mutex 串行保护。
        const auto connName = QStringLiteral("rhine-audio-tx-") + QUuid::createUuid().toString();
        bool ok = false;
        {
            auto tempDb = QSqlDatabase::addDatabase(QStringLiteral("QSQLITE"), connName);
            tempDb.setDatabaseName(dbPath);
            tempDb.setConnectOptions(QStringLiteral("QSQLITE_BUSY_TIMEOUT=250"));
            if (tempDb.open()) {
                ok = fn(tempDb);
                tempDb.close();
            }
        }
        QSqlDatabase::removeDatabase(connName);
        return ok;
    }

    void close() {
        if (!db.isValid()) {
            return;
        }
        const auto name = db.connectionName();
        db.close();
        db = {};
        ownerThread = nullptr;
        dbPath.clear();
        QSqlDatabase::removeDatabase(name);
    }

    ~DatabaseState() {
        close();
    }
#endif
};

AudioCacheStore::AudioCacheStore(QString rootDirectory, qint64 limitMiB)
    : m_rootDirectory(std::move(rootDirectory)), m_limitMiB(limitMiB),
      m_db(std::make_unique<DatabaseState>()) {
}

AudioCacheStore::~AudioCacheStore() {
    QMutexLocker locker(&m_mutex);
    flushDeferredDeletesLocked();
    m_db.reset();
}

QString AudioCacheStore::blobsDirectory() const {
    return m_rootDirectory + QStringLiteral("/blobs");
}

QString AudioCacheStore::stagingDirectory() const {
    return m_rootDirectory + QStringLiteral("/staging");
}

QString AudioCacheStore::rootDirectory() const {
    return m_rootDirectory;
}

bool AudioCacheStore::isAvailable() const {
    QMutexLocker locker(&m_mutex);
    return m_available;
}

bool AudioCacheStore::isEnabled() const {
    QMutexLocker locker(&m_mutex);
    return m_available && m_limitMiB != 0;
}

qint64 AudioCacheStore::limitMiB() const {
    QMutexLocker locker(&m_mutex);
    return m_limitMiB;
}

QString AudioCacheStore::makeKey(const QString &provider, const QString &trackId, const QString &quality,
                                 bool alternative) {
    const QString normalized = provider.trimmed().toLower() + QLatin1Char('\n') + trackId.trimmed() +
                               QLatin1Char('\n') + quality.trimmed().toLower() + QLatin1Char('\n') +
                               (alternative ? QLatin1Char('1') : QLatin1Char('0'));
    return QString::fromLatin1(
        QCryptographicHash::hash(normalized.toUtf8(), QCryptographicHash::Sha256).toHex());
}

QString AudioCacheStore::sanitizeExtension(const QString &extension) {
    const auto lower = extension.trimmed().toLower();
    static const QRegularExpression valid(QStringLiteral("^[a-z0-9]{1,6}$"));
    if (valid.match(lower).hasMatch()) {
        return lower;
    }
    return QStringLiteral("audio");
}

QString AudioCacheStore::sniffMagicExtension(const QByteArray &header) {
    if (header.size() >= 4) {
        if (header.startsWith("fLaC")) {
            return QStringLiteral("flac");
        }
        if (header.startsWith("OggS")) {
            return QStringLiteral("ogg");
        }
        if (header.startsWith("RIFF") && header.size() >= 12 && header.mid(8, 4) == "WAVE") {
            return QStringLiteral("wav");
        }
        if (header.startsWith("ID3")) {
            return QStringLiteral("mp3");
        }
        if (header.size() >= 8 && header.mid(4, 4) == "ftyp") {
            return QStringLiteral("m4a");
        }
        const auto byte0 = static_cast<unsigned char>(header[0]);
        const auto byte1 = static_cast<unsigned char>(header[1]);
        if (byte0 == 0xFF && (byte1 & 0xE0) == 0xE0) {
            // 区分 ADTS AAC 与 MPEG Audio 帧同步头。
            const bool isAac = (byte1 & 0x06) == 0x00;
            return isAac ? QStringLiteral("aac") : QStringLiteral("mp3");
        }
    }
    return {};
}

QString AudioCacheStore::sniffExtension(const QByteArray &header, const QString &contentType,
                                        const QString &urlPath) {
    const auto magic = sniffMagicExtension(header);
    if (!magic.isEmpty()) {
        return magic;
    }
    const auto mime = contentType.section(QLatin1Char(';'), 0, 0).trimmed().toLower();
    if (mime == QLatin1String("audio/flac") || mime == QLatin1String("audio/x-flac")) {
        return QStringLiteral("flac");
    }
    if (mime == QLatin1String("audio/mpeg") || mime == QLatin1String("audio/mp3")) {
        return QStringLiteral("mp3");
    }
    if (mime == QLatin1String("audio/mp4") || mime == QLatin1String("audio/x-m4a") ||
        mime == QLatin1String("audio/aac")) {
        return QStringLiteral("m4a");
    }
    if (mime == QLatin1String("audio/ogg") || mime == QLatin1String("application/ogg")) {
        return QStringLiteral("ogg");
    }
    if (mime == QLatin1String("audio/wav") || mime == QLatin1String("audio/x-wav")) {
        return QStringLiteral("wav");
    }
    const auto suffix = QFileInfo(urlPath).suffix().toLower();
    if (!suffix.isEmpty()) {
        return sanitizeExtension(suffix);
    }
    return QStringLiteral("mp3");
}

QString AudioCacheStore::mimeTypeForExtension(const QString &extension) {
    const auto lower = extension.trimmed().toLower();
    if (lower == QLatin1String("flac")) {
        return QStringLiteral("audio/flac");
    }
    if (lower == QLatin1String("mp3")) {
        return QStringLiteral("audio/mpeg");
    }
    if (lower == QLatin1String("m4a") || lower == QLatin1String("mp4")) {
        return QStringLiteral("audio/mp4");
    }
    if (lower == QLatin1String("aac")) {
        return QStringLiteral("audio/aac");
    }
    if (lower == QLatin1String("ogg") || lower == QLatin1String("opus")) {
        return QStringLiteral("audio/ogg");
    }
    if (lower == QLatin1String("wav")) {
        return QStringLiteral("audio/wav");
    }
    return QStringLiteral("application/octet-stream");
}

bool AudioCacheStore::open() {
    QMutexLocker locker(&m_mutex);
    if (m_available) {
        return true;
    }
    if (m_rootDirectory.isEmpty()) {
        return false;
    }
    if (!QDir().mkpath(blobsDirectory()) || !QDir().mkpath(stagingDirectory())) {
        return false;
    }
    m_db->lock = std::make_unique<QLockFile>(m_rootDirectory + QStringLiteral("/audio.lock"));
    m_db->lock->setStaleLockTime(0);
    if (!m_db->lock->tryLock(0)) {
        m_db->lock.reset();
        return false;
    }
    openDatabaseLocked();
    loadIndexLocked();
    cleanupOrphansLocked();
    m_available = true;
    evictIfNeededLocked();
    return true;
}

bool AudioCacheStore::openDatabaseLocked() {
    m_db->usingSql = false;
#if RHINE_SQL_CACHE
    const auto path = m_rootDirectory + QStringLiteral("/index.sqlite");
    if (QFileInfo(path).isSymLink() || QFileInfo(path + QStringLiteral("-wal")).isSymLink() ||
        QFileInfo(path + QStringLiteral("-shm")).isSymLink()) {
        return false;
    }
    if (!QSqlDatabase::isDriverAvailable(QStringLiteral("QSQLITE"))) {
        return false;
    }
    m_db->db = QSqlDatabase::addDatabase(QStringLiteral("QSQLITE"),
                                         QStringLiteral("rhine-audio-") + QUuid::createUuid().toString());
    m_db->db.setDatabaseName(path);
    m_db->db.setConnectOptions(QStringLiteral("QSQLITE_BUSY_TIMEOUT=250"));
    if (!m_db->db.open()) {
        m_db->close();
        return false;
    }
    QSqlQuery query(m_db->db);
    if (!query.exec(QStringLiteral("PRAGMA journal_mode=WAL"))) {
        m_db->close();
        return false;
    }
    query.finish();
    const bool created =
        query.exec(QStringLiteral("CREATE TABLE IF NOT EXISTS audio_cache_entry ("
                                  "cache_key TEXT PRIMARY KEY,"
                                  "provider TEXT NOT NULL,"
                                  "track_id TEXT NOT NULL,"
                                  "title TEXT NOT NULL,"
                                  "artist TEXT NOT NULL,"
                                  "album TEXT NOT NULL DEFAULT '',"
                                  "cover TEXT NOT NULL DEFAULT '',"
                                  "duration_ms INTEGER NOT NULL DEFAULT 0,"
                                  "quality TEXT NOT NULL,"
                                  "format TEXT NOT NULL DEFAULT '',"
                                  "bitrate INTEGER NOT NULL DEFAULT 0,"
                                  "alternative INTEGER NOT NULL DEFAULT 0,"
                                  "blob_name TEXT NOT NULL,"
                                  "size_bytes INTEGER NOT NULL,"
                                  "created_at INTEGER NOT NULL,"
                                  "accessed_at INTEGER NOT NULL)")) &&
        query.exec(QStringLiteral("CREATE INDEX IF NOT EXISTS idx_audio_cache_lookup "
                                  "ON audio_cache_entry(provider, track_id, quality, alternative)")) &&
        query.exec(QStringLiteral("CREATE INDEX IF NOT EXISTS idx_audio_cache_lru "
                                  "ON audio_cache_entry(accessed_at ASC)")) &&
        query.exec(QStringLiteral("PRAGMA user_version=1"));
    if (!created) {
        m_db->close();
        return false;
    }
    m_db->ownerThread = QThread::currentThread();
    m_db->dbPath = path;
    m_db->usingSql = true;
    return true;
#else
    return false;
#endif
}

void AudioCacheStore::loadIndexLocked() {
    m_entries.clear();
    QStringList missingKeys;
#if RHINE_SQL_CACHE
    if (m_db->usingSql) {
        QSqlQuery query(m_db->db);
        if (query.exec(QStringLiteral(
                "SELECT cache_key,provider,track_id,title,artist,album,cover,duration_ms,"
                "quality,format,bitrate,alternative,blob_name,size_bytes,created_at,accessed_at "
                "FROM audio_cache_entry"))) {
            while (query.next()) {
                AudioCacheEntry entry;
                entry.cacheKey = query.value(0).toString();
                entry.meta.provider = query.value(1).toString();
                entry.meta.trackId = query.value(2).toString();
                entry.meta.title = query.value(3).toString();
                entry.meta.artist = query.value(4).toString();
                entry.meta.album = query.value(5).toString();
                entry.meta.cover = query.value(6).toString();
                entry.meta.durationMs = query.value(7).toLongLong();
                entry.meta.quality = query.value(8).toString();
                entry.meta.format = query.value(9).toString();
                entry.meta.bitrate = query.value(10).toLongLong();
                entry.meta.alternative = query.value(11).toInt() != 0;
                entry.blobName = query.value(12).toString();
                entry.blobPath = blobsDirectory() + QLatin1Char('/') + entry.blobName;
                entry.sizeBytes = query.value(13).toLongLong();
                entry.createdAt = query.value(14).toLongLong();
                entry.accessedAt = query.value(15).toLongLong();
                const QFileInfo info(entry.blobPath);
                if (!entry.cacheKey.isEmpty() && !entry.blobName.isEmpty() && info.exists() &&
                    info.isFile() && !info.isSymLink() && info.size() > 0) {
                    entry.sizeBytes = info.size();
                    m_entries.insert(entry.cacheKey, entry);
                } else {
                    missingKeys.append(entry.cacheKey);
                }
            }
        }
        if (!missingKeys.isEmpty()) {
            persistDeleteLocked(missingKeys);
        }
        return;
    }
#endif
    QFile file(m_rootDirectory + QStringLiteral("/index.json"));
    if (!file.open(QIODevice::ReadOnly)) {
        return;
    }
    const auto array = QJsonDocument::fromJson(file.readAll()).array();
    bool changed = false;
    for (const auto &value : array) {
        const auto obj = value.toObject();
        AudioCacheEntry entry;
        entry.cacheKey = obj[QStringLiteral("cacheKey")].toString();
        entry.blobName = obj[QStringLiteral("blobName")].toString();
        entry.blobPath = blobsDirectory() + QLatin1Char('/') + entry.blobName;
        entry.sizeBytes = obj[QStringLiteral("sizeBytes")].toInteger();
        entry.createdAt = obj[QStringLiteral("createdAt")].toInteger();
        entry.accessedAt = obj[QStringLiteral("accessedAt")].toInteger();
        entry.meta.provider = obj[QStringLiteral("provider")].toString();
        entry.meta.trackId = obj[QStringLiteral("trackId")].toString();
        entry.meta.title = obj[QStringLiteral("title")].toString();
        entry.meta.artist = obj[QStringLiteral("artist")].toString();
        entry.meta.album = obj[QStringLiteral("album")].toString();
        entry.meta.cover = obj[QStringLiteral("cover")].toString();
        entry.meta.durationMs = obj[QStringLiteral("durationMs")].toInteger();
        entry.meta.quality = obj[QStringLiteral("quality")].toString();
        entry.meta.format = obj[QStringLiteral("format")].toString();
        entry.meta.bitrate = obj[QStringLiteral("bitrate")].toInteger();
        entry.meta.alternative = obj[QStringLiteral("alternative")].toBool();
        const QFileInfo info(entry.blobPath);
        if (!entry.cacheKey.isEmpty() && !entry.blobName.isEmpty() && info.exists() && info.isFile() &&
            !info.isSymLink() && info.size() > 0) {
            entry.sizeBytes = info.size();
            m_entries.insert(entry.cacheKey, entry);
        } else {
            changed = true;
        }
    }
    if (changed) {
        persistJsonFallbackLocked();
    }
}

void AudioCacheStore::cleanupOrphansLocked() {
    QDir staging(stagingDirectory());
    for (const auto &info : staging.entryInfoList(QDir::Files | QDir::NoDotAndDotDot)) {
        if (!info.isSymLink()) {
            QFile::remove(info.absoluteFilePath());
        }
    }
    QSet<QString> referenced;
    for (auto it = m_entries.cbegin(); it != m_entries.cend(); ++it) {
        referenced.insert(it->blobName);
    }
    QDir blobs(blobsDirectory());
    for (const auto &info : blobs.entryInfoList(QDir::Files | QDir::NoDotAndDotDot)) {
        if (!info.isSymLink() && !referenced.contains(info.fileName())) {
            QFile::remove(info.absoluteFilePath());
        }
    }
}

QString AudioCacheStore::allocateStagingPath(const QString &sessionId) const {
    const auto safeId = sessionId.isEmpty() ? QUuid::createUuid().toString(QUuid::Id128) : sessionId;
    return stagingDirectory() + QLatin1Char('/') + safeId + QStringLiteral(".part");
}

std::optional<AudioCacheEntry> AudioCacheStore::lookup(const QString &provider, const QString &trackId,
                                                       const QString &quality, bool alternative) {
    QMutexLocker locker(&m_mutex);
    if (!m_available || m_limitMiB == 0 || provider.isEmpty() || trackId.isEmpty() || quality.isEmpty()) {
        return std::nullopt;
    }
    const auto key = makeKey(provider, trackId, quality, alternative);
    auto it = m_entries.find(key);
    if (it == m_entries.end()) {
        return std::nullopt;
    }
    const QFileInfo info(it->blobPath);
    if (!info.exists() || !info.isFile() || info.isSymLink() || info.size() <= 0) {
        m_entries.erase(it);
        persistDeleteLocked({key});
        return std::nullopt;
    }
    const auto now = QDateTime::currentMSecsSinceEpoch();
    if (now - it->accessedAt >= AccessTouchIntervalMs) {
        it->accessedAt = now;
        persistTouchLocked(key, now);
    }
    return *it;
}

std::optional<AudioCacheEntry> AudioCacheStore::lookupBest(const QString &provider, const QString &trackId,
                                                           bool alternative) {
    QMutexLocker locker(&m_mutex);
    if (!m_available || m_limitMiB == 0 || provider.isEmpty() || trackId.isEmpty()) {
        return std::nullopt;
    }
    const auto normalizedProvider = provider.trimmed().toLower();
    const auto normalizedTrackId = trackId.trimmed();
    QString bestKey;
    qint64 bestScore = -1;
    for (auto it = m_entries.cbegin(); it != m_entries.cend(); ++it) {
        if (it->meta.provider.trimmed().toLower() != normalizedProvider ||
            it->meta.trackId.trimmed() != normalizedTrackId || it->meta.alternative != alternative) {
            continue;
        }
        const QFileInfo info(it->blobPath);
        if (!info.exists() || !info.isFile() || info.isSymLink() || info.size() <= 0) {
            continue;
        }
        // 以码率为主、文件体积为辅，优先选音质更高的本地缓存。
        const qint64 score = (it->meta.bitrate > 0 ? it->meta.bitrate * 1000 : 0) + it->sizeBytes;
        if (score > bestScore) {
            bestScore = score;
            bestKey = it.key();
        }
    }
    if (bestKey.isEmpty()) {
        return std::nullopt;
    }
    auto it = m_entries.find(bestKey);
    const auto now = QDateTime::currentMSecsSinceEpoch();
    if (now - it->accessedAt >= AccessTouchIntervalMs) {
        it->accessedAt = now;
        persistTouchLocked(bestKey, now);
    }
    return *it;
}

bool AudioCacheStore::hasAnyEntry(const QString &provider, const QString &trackId) const {
    QMutexLocker locker(&m_mutex);
    if (!m_available || provider.isEmpty() || trackId.isEmpty()) {
        return false;
    }
    const auto normalizedProvider = provider.trimmed().toLower();
    const auto normalizedTrackId = trackId.trimmed();
    for (auto it = m_entries.cbegin(); it != m_entries.cend(); ++it) {
        if (it->meta.provider.trimmed().toLower() == normalizedProvider &&
            it->meta.trackId.trimmed() == normalizedTrackId) {
            return true;
        }
    }
    return false;
}

AudioCachePin AudioCacheStore::pin(const QString &cacheKey, const QString &filePath) {
    if (cacheKey.isEmpty() || filePath.isEmpty()) {
        return {};
    }
    QMutexLocker locker(&m_mutex);
    ++m_pinnedKeys[cacheKey];
    ++m_pinnedPaths[filePath];
    return AudioCachePin(weak_from_this(), cacheKey, filePath);
}

void AudioCacheStore::unpin(const QString &cacheKey, const QString &filePath) {
    QMutexLocker locker(&m_mutex);
    if (auto it = m_pinnedKeys.find(cacheKey); it != m_pinnedKeys.end()) {
        if (--it.value() <= 0) {
            m_pinnedKeys.erase(it);
        }
    }
    if (auto it = m_pinnedPaths.find(filePath); it != m_pinnedPaths.end()) {
        if (--it.value() <= 0) {
            m_pinnedPaths.erase(it);
        }
    }
    flushDeferredDeletesLocked();
}

std::optional<AudioCacheEntry> AudioCacheStore::commitStaging(const QString &stagingPath,
                                                              const QString &extension,
                                                              const AudioCacheMeta &meta,
                                                              AudioCachePin *outPin) {
    if (outPin) {
        outPin->release();
    }
    QMutexLocker locker(&m_mutex);
    if (!m_available || m_limitMiB == 0 || meta.provider.isEmpty() || meta.trackId.isEmpty() ||
        meta.quality.isEmpty()) {
        return std::nullopt;
    }
    const QFileInfo stagingInfo(stagingPath);
    if (!stagingInfo.exists() || !stagingInfo.isFile() || stagingInfo.isSymLink() ||
        stagingInfo.size() <= 0 || stagingInfo.size() > MaxSingleEntryBytes) {
        return std::nullopt;
    }
    QFile inspect(stagingPath);
    if (!inspect.open(QIODevice::ReadOnly)) {
        return std::nullopt;
    }
    const auto header = inspect.read(64);
    inspect.close();
    if (looksLikeRejectedTextPayload(header)) {
        return std::nullopt;
    }

    const auto key = makeKey(meta.provider, meta.trackId, meta.quality, meta.alternative);
    const auto safeExt = sanitizeExtension(extension.isEmpty() ? meta.format : extension);
    QString blobName = key + QLatin1Char('.') + safeExt;
    QString targetPath = blobsDirectory() + QLatin1Char('/') + blobName;
    const auto now = QDateTime::currentMSecsSinceEpoch();

    // 若同名旧文件正被播放器句柄占用（Windows 不能覆盖），换用带时间戳的新文件名并将旧文件延后删除。
    std::optional<AudioCacheEntry> previousEntry;
    QString replacedOldPath;
    if (auto existing = m_entries.find(key); existing != m_entries.end()) {
        previousEntry = *existing;
        replacedOldPath = existing->blobPath;
    }
    if (m_pinnedPaths.value(targetPath, 0) > 0) {
        blobName = key + QLatin1Char('-') + QString::number(now) + QLatin1Char('.') + safeExt;
        targetPath = blobsDirectory() + QLatin1Char('/') + blobName;
    }
    if (!moveFileAtomicOrReplace(stagingPath, targetPath)) {
        return std::nullopt;
    }

    AudioCacheEntry entry;
    entry.cacheKey = key;
    entry.blobName = blobName;
    entry.blobPath = targetPath;
    entry.sizeBytes = stagingInfo.size();
    entry.createdAt = now;
    entry.accessedAt = now;
    entry.meta = meta;
    if (entry.meta.format.isEmpty()) {
        entry.meta.format = safeExt;
    }

    // 先更新内存索引再持久化，确保 JSON 后备路径能将本次提交的条目一并序列化。
    m_entries.insert(key, entry);
    if (!persistUpsertLocked(entry)) {
        if (previousEntry) {
            m_entries.insert(key, *previousEntry);
        } else {
            m_entries.remove(key);
        }
        // 索引写入失败时将文件移回暂存路径，确保正在进行的会话播放不会因文件消失而中断。
        moveFileAtomicOrReplace(targetPath, stagingPath);
        return std::nullopt;
    }
    if (!replacedOldPath.isEmpty() && replacedOldPath != targetPath) {
        bool deferred = false;
        removeOrDeferFileLocked(replacedOldPath, deferred);
    }
    if (outPin) {
        ++m_pinnedKeys[key];
        ++m_pinnedPaths[targetPath];
        *outPin = AudioCachePin(weak_from_this(), key, targetPath);
    }
    evictIfNeededLocked();
    if (!outPin && !m_entries.contains(key)) {
        return std::nullopt;
    }
    return entry;
}

QVector<AudioCacheEntry> AudioCacheStore::listEntries() const {
    QMutexLocker locker(&m_mutex);
    QVector<AudioCacheEntry> items;
    items.reserve(m_entries.size());
    for (auto it = m_entries.cbegin(); it != m_entries.cend(); ++it) {
        items.append(*it);
    }
    std::sort(items.begin(), items.end(), [](const AudioCacheEntry &left, const AudioCacheEntry &right) {
        if (left.accessedAt != right.accessedAt) {
            return left.accessedAt > right.accessedAt;
        }
        return left.createdAt > right.createdAt;
    });
    return items;
}

AudioCacheStats AudioCacheStore::stats() const {
    QMutexLocker locker(&m_mutex);
    AudioCacheStats summary;
    summary.available = m_available;
    summary.limitMiB = m_limitMiB;
    summary.entryCount = m_entries.size();
    for (auto it = m_entries.cbegin(); it != m_entries.cend(); ++it) {
        summary.totalBytes += it->sizeBytes;
    }
    return summary;
}

AudioCacheRemoval AudioCacheStore::removeKeys(const QStringList &keys) {
    QMutexLocker locker(&m_mutex);
    AudioCacheRemoval result;
    if (!m_available || keys.isEmpty()) {
        result.remainingCount = m_entries.size();
        for (auto it = m_entries.cbegin(); it != m_entries.cend(); ++it) {
            result.remainingBytes += it->sizeBytes;
        }
        return result;
    }
    QStringList matched;
    QStringList paths;
    for (const auto &key : keys) {
        auto it = m_entries.find(key);
        if (it == m_entries.end()) {
            continue;
        }
        matched.append(key);
        paths.append(it->blobPath);
        result.removedCount += 1;
        result.freedBytes += it->sizeBytes;
        m_entries.erase(it);
    }
    if (!matched.isEmpty()) {
        persistDeleteLocked(matched);
    }
    for (const auto &path : paths) {
        bool deferred = false;
        removeOrDeferFileLocked(path, deferred);
        if (deferred) {
            result.deferredCount += 1;
        }
    }
    result.remainingCount = m_entries.size();
    for (auto it = m_entries.cbegin(); it != m_entries.cend(); ++it) {
        result.remainingBytes += it->sizeBytes;
    }
    return result;
}

AudioCacheRemoval AudioCacheStore::clearAll() {
    QStringList allKeys;
    {
        QMutexLocker locker(&m_mutex);
        allKeys = m_entries.keys();
    }
    return removeKeys(allKeys);
}

AudioCacheStats AudioCacheStore::setLimitMiB(qint64 limitMiB) {
    QMutexLocker locker(&m_mutex);
    m_limitMiB = limitMiB;
    if (m_available) {
        evictIfNeededLocked();
    }
    AudioCacheStats summary;
    summary.available = m_available;
    summary.limitMiB = m_limitMiB;
    summary.entryCount = m_entries.size();
    for (auto it = m_entries.cbegin(); it != m_entries.cend(); ++it) {
        summary.totalBytes += it->sizeBytes;
    }
    return summary;
}

bool AudioCacheStore::persistUpsertLocked(const AudioCacheEntry &entry) {
#if RHINE_SQL_CACHE
    if (m_db->usingSql) {
        return m_db->withDb([&entry](QSqlDatabase &db) {
            QSqlQuery query(db);
            query.prepare(QStringLiteral(
                "INSERT OR REPLACE INTO audio_cache_entry ("
                "cache_key,provider,track_id,title,artist,album,cover,duration_ms,"
                "quality,format,bitrate,alternative,blob_name,size_bytes,created_at,accessed_at"
                ") VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)"));
            query.addBindValue(nonNullText(entry.cacheKey));
            query.addBindValue(nonNullText(entry.meta.provider));
            query.addBindValue(nonNullText(entry.meta.trackId));
            query.addBindValue(nonNullText(entry.meta.title));
            query.addBindValue(nonNullText(entry.meta.artist));
            query.addBindValue(nonNullText(entry.meta.album));
            query.addBindValue(nonNullText(entry.meta.cover));
            query.addBindValue(entry.meta.durationMs);
            query.addBindValue(nonNullText(entry.meta.quality));
            query.addBindValue(nonNullText(entry.meta.format));
            query.addBindValue(entry.meta.bitrate);
            query.addBindValue(entry.meta.alternative ? 1 : 0);
            query.addBindValue(nonNullText(entry.blobName));
            query.addBindValue(entry.sizeBytes);
            query.addBindValue(entry.createdAt);
            query.addBindValue(entry.accessedAt);
            return query.exec();
        });
    }
#endif
    return persistJsonFallbackLocked();
}

bool AudioCacheStore::persistDeleteLocked(const QStringList &keys) {
    if (keys.isEmpty()) {
        return true;
    }
#if RHINE_SQL_CACHE
    if (m_db->usingSql) {
        return m_db->withDb([&keys](QSqlDatabase &db) {
            if (!db.transaction()) {
                return false;
            }
            QSqlQuery query(db);
            query.prepare(QStringLiteral("DELETE FROM audio_cache_entry WHERE cache_key=?"));
            bool ok = true;
            for (const auto &key : keys) {
                query.addBindValue(nonNullText(key));
                if (!query.exec()) {
                    ok = false;
                    break;
                }
            }
            if (ok && db.commit()) {
                return true;
            }
            db.rollback();
            return false;
        });
    }
#endif
    return persistJsonFallbackLocked();
}

bool AudioCacheStore::persistTouchLocked(const QString &cacheKey, qint64 accessedAt) {
#if RHINE_SQL_CACHE
    if (m_db->usingSql) {
        return m_db->withDb([&cacheKey, accessedAt](QSqlDatabase &db) {
            QSqlQuery query(db);
            query.prepare(QStringLiteral("UPDATE audio_cache_entry SET accessed_at=? WHERE cache_key=?"));
            query.addBindValue(accessedAt);
            query.addBindValue(nonNullText(cacheKey));
            return query.exec();
        });
    }
#endif
    return persistJsonFallbackLocked();
}

bool AudioCacheStore::persistJsonFallbackLocked() {
    QJsonArray array;
    for (auto it = m_entries.cbegin(); it != m_entries.cend(); ++it) {
        auto obj = it->toJson();
        obj.insert(QStringLiteral("blobName"), it->blobName);
        array.append(obj);
    }
    QSaveFile file(m_rootDirectory + QStringLiteral("/index.json"));
    if (!file.open(QIODevice::WriteOnly)) {
        return false;
    }
    const auto encoded = QJsonDocument(array).toJson(QJsonDocument::Compact);
    return file.write(encoded) == encoded.size() && file.commit();
}

void AudioCacheStore::evictIfNeededLocked() {
    if (m_limitMiB <= 0) {
        return;
    }
    const qint64 quotaBytes = m_limitMiB * BytesPerMiB;
    qint64 totalBytes = 0;
    for (auto it = m_entries.cbegin(); it != m_entries.cend(); ++it) {
        totalBytes += it->sizeBytes;
    }
    if (totalBytes <= quotaBytes) {
        return;
    }
    QVector<AudioCacheEntry> candidates;
    candidates.reserve(m_entries.size());
    for (auto it = m_entries.cbegin(); it != m_entries.cend(); ++it) {
        if (m_pinnedKeys.value(it.key(), 0) == 0 && m_pinnedPaths.value(it->blobPath, 0) == 0) {
            candidates.append(*it);
        }
    }
    std::sort(candidates.begin(), candidates.end(),
              [](const AudioCacheEntry &left, const AudioCacheEntry &right) {
                  if (left.accessedAt != right.accessedAt) {
                      return left.accessedAt < right.accessedAt;
                  }
                  return left.createdAt < right.createdAt;
              });
    QStringList evictedKeys;
    for (const auto &item : candidates) {
        if (totalBytes <= quotaBytes) {
            break;
        }
        evictedKeys.append(item.cacheKey);
        totalBytes -= item.sizeBytes;
        m_entries.remove(item.cacheKey);
        bool deferred = false;
        removeOrDeferFileLocked(item.blobPath, deferred);
    }
    if (!evictedKeys.isEmpty()) {
        persistDeleteLocked(evictedKeys);
    }
}

bool AudioCacheStore::removeOrDeferFileLocked(const QString &filePath, bool &deferred) {
    deferred = false;
    if (filePath.isEmpty()) {
        return true;
    }
    if (m_pinnedPaths.value(filePath, 0) > 0) {
        m_deferredDeletes.insert(filePath);
        deferred = true;
        return false;
    }
    if (!QFile::exists(filePath) || QFile::remove(filePath)) {
        m_deferredDeletes.remove(filePath);
        return true;
    }
    // Windows 若句柄尚未完全关闭，加入延迟队列等待下次释放再清理。
    m_deferredDeletes.insert(filePath);
    deferred = true;
    return false;
}

void AudioCacheStore::flushDeferredDeletesLocked() {
    QStringList removed;
    for (const auto &path : std::as_const(m_deferredDeletes)) {
        if (m_pinnedPaths.value(path, 0) > 0) {
            continue;
        }
        if (!QFile::exists(path) || QFile::remove(path)) {
            removed.append(path);
        }
    }
    for (const auto &path : removed) {
        m_deferredDeletes.remove(path);
    }
}
