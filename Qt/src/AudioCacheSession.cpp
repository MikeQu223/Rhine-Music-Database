#include "AudioCacheSession.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QMap>
#include <QMutex>
#include <QMutexLocker>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QPair>
#include <QPointer>
#include <QRegularExpression>
#include <QTimer>
#include <QUuid>
#include <QWaitCondition>
#include <algorithm>
#include <utility>

namespace {
constexpr qint64 MaxStreamBytes = AudioCacheStore::MaxSingleEntryBytes;
constexpr qint64 SeekAheadBytes = 4LL * 1024 * 1024;
constexpr qint64 AuxProbeMaxBytes = 256LL * 1024;
constexpr int MaxReadRetries = 5;
constexpr int NetworkReadTimeoutMs = 15000;
constexpr qint64 NetworkBufferBytes = 4LL * 1024 * 1024;
constexpr qint64 CacheWriteBytes = 256LL * 1024;
}

struct AudioCacheSession::State {
    mutable QMutex mutex;
    QWaitCondition arrived;
    QMap<qint64, qint64> ranges;
    qint64 total = -1;
    qint64 received = 0;
    qint64 activeStart = 0;
    qint64 activeEnd = 0;
    qint64 wanted = -1;
    qint64 auxStart = -1;
    qint64 auxEnd = -1;
    qint64 auxInFlightStart = -1;
    qint64 auxInFlightEnd = -1;
    quint64 fileGeneration = 0;
    bool cancelled = false;
    bool broken = false;
    bool transferring = false;
    bool announced = false;
    bool complete = false;
    bool committed = false;
    bool contentTypeFromMagic = false;
    int httpStatus = 0;
    int networkError = 0;
    int reconnects = 0;
    QString contentType;
    QString detectedExtension;
    QString activeFilePath;
    AudioCachePin committedPin;

    qint64 available(qint64 offset) const {
        auto entry = ranges.upperBound(offset);
        if (entry == ranges.begin()) {
            return 0;
        }
        --entry;
        return std::max<qint64>(0, entry.value() - offset);
    }

    void remember(qint64 start, qint64 end) {
        if (end <= start) {
            return;
        }
        auto entry = ranges.lowerBound(start);
        if (entry != ranges.begin()) {
            const auto previous = std::prev(entry);
            if (previous.value() >= start) {
                entry = previous;
            }
        }
        while (entry != ranges.end() && entry.key() <= end) {
            start = std::min(start, entry.key());
            end = std::max(end, entry.value());
            entry = ranges.erase(entry);
        }
        ranges.insert(start, end);
    }

    /** 查找区间 [0, total) 内的首个缺口 [gapStart, gapEnd)；全部连续覆盖时返回 nullopt。 */
    std::optional<QPair<qint64, qint64>> firstMissingRange() const {
        if (total <= 0) {
            return std::nullopt;
        }
        qint64 cursor = 0;
        for (auto it = ranges.cbegin(); it != ranges.cend(); ++it) {
            if (it.key() > cursor) {
                return QPair<qint64, qint64>{cursor, std::min(total, it.key())};
            }
            cursor = std::max(cursor, it.value());
            if (cursor >= total) {
                return std::nullopt;
            }
        }
        if (cursor < total) {
            return QPair<qint64, qint64>{cursor, total};
        }
        return std::nullopt;
    }

    bool coversAllLocked() const {
        if (total <= 0 || ranges.size() != 1) {
            return false;
        }
        const auto first = ranges.cbegin();
        return first.key() == 0 && first.value() >= total;
    }
};

class AudioCacheSession::Worker : public QObject {
  public:
    Worker(AudioCacheSession *owner, QString stagingPath)
        : m_owner(owner), m_shared(*owner->m_state), m_stagingPath(std::move(stagingPath)),
          m_writer(m_stagingPath, this) {
    }

    void begin() {
        if (!m_writer.open(QIODevice::ReadWrite | QIODevice::Unbuffered)) {
            fail(Failure::BypassCache);
            return;
        }
        m_network = new QNetworkAccessManager(this);
        request(0, -1);
    }

    void reposition() {
        qint64 offset = -1;
        {
            QMutexLocker lock(&m_shared.mutex);
            offset = m_shared.wanted;
            m_shared.wanted = -1;
            if (m_shared.cancelled || m_shared.broken || m_shared.complete || offset < 0 ||
                m_shared.available(offset) > 0) {
                return;
            }
            if (m_shared.transferring && offset >= m_shared.activeStart &&
                offset <= m_shared.activeEnd + SeekAheadBytes) {
                return;
            }
        }
        m_retries = 0;
        request(offset, -1);
    }

    void serveAuxRange() {
        qint64 start = -1;
        qint64 end = -1;
        {
            QMutexLocker lock(&m_shared.mutex);
            start = m_shared.auxStart;
            end = m_shared.auxEnd;
            m_shared.auxStart = -1;
            m_shared.auxEnd = -1;
            if (m_shared.cancelled || m_shared.broken || m_shared.complete || start < 0 || end < start ||
                m_shared.available(start) > 0) {
                return;
            }
            if (m_shared.total > 0) {
                end = std::min(end, m_shared.total - 1);
            }
            if (end < start) {
                return;
            }
        }
        if (m_auxReply && start >= m_auxRequested && (end + 1) <= m_auxExpectedEnd) {
            return;
        }
        startAuxRequest(start, end);
    }

    void stop() {
        ++m_generation;
        ++m_auxGeneration;
        {
            QMutexLocker lock(&m_shared.mutex);
            m_shared.auxInFlightStart = -1;
            m_shared.auxInFlightEnd = -1;
        }
        if (m_reply) {
            QObject::disconnect(m_reply, nullptr, this, nullptr);
            m_reply->abort();
            m_reply->deleteLater();
            m_reply = nullptr;
        }
        if (m_auxReply) {
            QObject::disconnect(m_auxReply, nullptr, this, nullptr);
            m_auxReply->abort();
            m_auxReply->deleteLater();
            m_auxReply = nullptr;
        }
        if (m_writer.isOpen()) {
            m_writer.close();
        }
    }

  private:
    AudioCacheSession *m_owner = nullptr;
    State &m_shared;
    QString m_stagingPath;
    QFile m_writer;
    QNetworkAccessManager *m_network = nullptr;
    QPointer<QNetworkReply> m_reply;
    QPointer<QNetworkReply> m_auxReply;
    qint64 m_requested = 0;
    qint64 m_expectedEnd = -1;
    qint64 m_writeOffset = 0;
    qint64 m_responseEnd = -1;
    bool m_headersAccepted = false;
    int m_retries = 0;
    quint64 m_generation = 0;

    qint64 m_auxRequested = 0;
    qint64 m_auxExpectedEnd = -1;
    qint64 m_auxWriteOffset = 0;
    qint64 m_auxResponseEnd = -1;
    bool m_auxHeadersAccepted = false;
    quint64 m_auxGeneration = 0;

    QByteArray m_validator;

    enum class Failure { Stream, BypassCache, Playlist };

    void fail(Failure failure = Failure::Stream) {
        {
            QMutexLocker lock(&m_shared.mutex);
            m_shared.broken = true;
            m_shared.transferring = false;
            m_shared.arrived.wakeAll();
        }
        stop();
        if (failure != Failure::Stream) {
            m_owner->notifyCacheBypass(failure == Failure::Playlist);
        }
        m_owner->notifyData();
        m_owner->notifyTransport();
        if (failure == Failure::Stream) {
            m_owner->notifyFailed();
        }
    }

    void request(qint64 offset, qint64 endExclusive) {
        ++m_generation;
        if (m_reply) {
            QObject::disconnect(m_reply, nullptr, this, nullptr);
            m_reply->abort();
            m_reply->deleteLater();
            m_reply = nullptr;
        }
        {
            QMutexLocker lock(&m_shared.mutex);
            if (m_shared.cancelled || m_shared.complete) {
                return;
            }
            m_shared.activeStart = offset;
            m_shared.activeEnd = offset;
            m_shared.transferring = true;
        }
        if (m_owner->m_options.allowsUrl && !m_owner->m_options.allowsUrl(m_owner->m_options.sourceUrl)) {
            fail();
            return;
        }
        m_requested = offset;
        m_expectedEnd = endExclusive;
        m_writeOffset = offset;
        m_responseEnd = -1;
        m_headersAccepted = false;

        QNetworkRequest networkRequest(m_owner->m_options.sourceUrl);
        // 部分平台 CDN 会拒绝 Qt 默认的 Mozilla/5.0，必须发送插件声明的 User-Agent。
        if (!m_owner->m_options.userAgent.isEmpty()) {
            networkRequest.setRawHeader("User-Agent", m_owner->m_options.userAgent.toUtf8());
        }
        if (endExclusive > offset) {
            networkRequest.setRawHeader("Range", "bytes=" + QByteArray::number(offset) + '-' +
                                                     QByteArray::number(endExclusive - 1));
        } else {
            networkRequest.setRawHeader("Range", "bytes=" + QByteArray::number(offset) + '-');
        }
        networkRequest.setRawHeader("Accept-Encoding", "identity");
        if (!m_validator.isEmpty() && offset > 0) {
            networkRequest.setRawHeader("If-Range", m_validator);
        }
        networkRequest.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                                    QNetworkRequest::UserVerifiedRedirectPolicy);
        networkRequest.setTransferTimeout(NetworkReadTimeoutMs);

        m_reply = m_network->get(networkRequest);
        m_reply->setReadBufferSize(NetworkBufferBytes);
        const auto token = m_generation;
        QObject::connect(m_reply, &QNetworkReply::redirected, this, [this, token](const QUrl &target) {
            if (m_generation != token || !m_reply) {
                return;
            }
            const bool downgrade = m_reply->url().scheme() == QLatin1String("https") &&
                                   target.scheme() != QLatin1String("https");
            const bool allowed = !m_owner->m_options.allowsUrl || m_owner->m_options.allowsUrl(target);
            if (!downgrade && allowed) {
                emit m_reply->redirectAllowed();
            } else {
                fail();
            }
        });
        QObject::connect(m_reply, &QNetworkReply::metaDataChanged, this, [this, token] {
            if (m_generation == token) {
                acceptHeaders();
            }
        });
        QObject::connect(m_reply, &QNetworkReply::readyRead, this, [this, token] {
            if (m_generation == token) {
                consume();
            }
        });
        QObject::connect(m_reply, &QNetworkReply::finished, this, [this, token] {
            if (m_generation == token) {
                finish();
            }
        });
    }

    void startAuxRequest(qint64 start, qint64 endInclusive) {
        ++m_auxGeneration;
        if (m_auxReply) {
            QObject::disconnect(m_auxReply, nullptr, this, nullptr);
            m_auxReply->abort();
            m_auxReply->deleteLater();
            m_auxReply = nullptr;
        }
        if (m_owner->m_options.allowsUrl && !m_owner->m_options.allowsUrl(m_owner->m_options.sourceUrl)) {
            return;
        }
        m_auxRequested = start;
        m_auxExpectedEnd = endInclusive + 1;
        m_auxWriteOffset = start;
        m_auxResponseEnd = -1;
        m_auxHeadersAccepted = false;
        {
            QMutexLocker lock(&m_shared.mutex);
            m_shared.auxInFlightStart = start;
            m_shared.auxInFlightEnd = endInclusive;
        }

        QNetworkRequest networkRequest(m_owner->m_options.sourceUrl);
        // 带外探测与主下载共用同一份插件声明的 User-Agent。
        if (!m_owner->m_options.userAgent.isEmpty()) {
            networkRequest.setRawHeader("User-Agent", m_owner->m_options.userAgent.toUtf8());
        }
        networkRequest.setRawHeader("Range", "bytes=" + QByteArray::number(start) + '-' +
                                                 QByteArray::number(endInclusive));
        networkRequest.setRawHeader("Accept-Encoding", "identity");
        if (!m_validator.isEmpty() && start > 0) {
            networkRequest.setRawHeader("If-Range", m_validator);
        }
        networkRequest.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                                    QNetworkRequest::UserVerifiedRedirectPolicy);
        networkRequest.setTransferTimeout(NetworkReadTimeoutMs);

        m_auxReply = m_network->get(networkRequest);
        m_auxReply->setReadBufferSize(AuxProbeMaxBytes);
        const auto token = m_auxGeneration;
        QObject::connect(m_auxReply, &QNetworkReply::redirected, this, [this, token](const QUrl &target) {
            if (m_auxGeneration != token || !m_auxReply) {
                return;
            }
            const bool downgrade = m_auxReply->url().scheme() == QLatin1String("https") &&
                                   target.scheme() != QLatin1String("https");
            const bool allowed = !m_owner->m_options.allowsUrl || m_owner->m_options.allowsUrl(target);
            if (!downgrade && allowed) {
                emit m_auxReply->redirectAllowed();
            } else {
                abortAux();
            }
        });
        QObject::connect(m_auxReply, &QNetworkReply::metaDataChanged, this, [this, token] {
            if (m_auxGeneration == token) {
                acceptAuxHeaders();
            }
        });
        QObject::connect(m_auxReply, &QNetworkReply::readyRead, this, [this, token] {
            if (m_auxGeneration == token) {
                consumeAux();
            }
        });
        QObject::connect(m_auxReply, &QNetworkReply::finished, this, [this, token] {
            if (m_auxGeneration == token) {
                finishAux();
            }
        });
    }

    void abortAux(bool fallbackToMain = false) {
        ++m_auxGeneration;
        qint64 pendingStart = -1;
        bool shouldFallback = false;
        {
            QMutexLocker lock(&m_shared.mutex);
            pendingStart = m_shared.auxInFlightStart;
            m_shared.auxInFlightStart = -1;
            m_shared.auxInFlightEnd = -1;
            if (fallbackToMain && pendingStart >= 0 && !m_shared.cancelled && !m_shared.broken &&
                !m_shared.complete && m_shared.available(pendingStart) == 0) {
                m_shared.wanted = pendingStart;
                shouldFallback = true;
            }
        }
        if (m_auxReply) {
            QObject::disconnect(m_auxReply, nullptr, this, nullptr);
            m_auxReply->abort();
            m_auxReply->deleteLater();
            m_auxReply = nullptr;
        }
        if (shouldFallback) {
            reposition();
        }
    }

    void acceptAuxHeaders() {
        if (m_auxHeadersAccepted || !m_auxReply) {
            return;
        }
        const int status = m_auxReply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        if (status >= 300 && status < 400) {
            return;
        }
        if (status != 206) {
            abortAux(true);
            return;
        }
        bool hasLength = false;
        const auto length = m_auxReply->header(QNetworkRequest::ContentLengthHeader).toLongLong(&hasLength);
        const auto contentType = m_auxReply->header(QNetworkRequest::ContentTypeHeader).toString().toLower();
        const auto etag = m_auxReply->rawHeader("ETag");
        if (contentType.startsWith(QLatin1String("text/")) || contentType.contains(QLatin1String("json")) ||
            (!m_validator.isEmpty() && !etag.isEmpty() && etag != m_validator)) {
            abortAux();
            return;
        }
        static const QRegularExpression expression(QStringLiteral("^bytes ([0-9]+)-([0-9]+)/([0-9]+)$"));
        const auto match = expression.match(QString::fromLatin1(m_auxReply->rawHeader("Content-Range")));
        const auto start = match.captured(1).toLongLong();
        m_auxResponseEnd = match.captured(2).toLongLong() + 1;
        const auto total = match.captured(3).toLongLong();
        if (!match.hasMatch() || start != m_auxRequested || m_auxResponseEnd <= start ||
            total < m_auxResponseEnd || m_auxResponseEnd > m_auxExpectedEnd ||
            (hasLength && length != m_auxResponseEnd - start)) {
            abortAux();
            return;
        }
        if (total > MaxStreamBytes) {
            fail(Failure::BypassCache);
            return;
        }
        bool invalid = false;
        {
            QMutexLocker lock(&m_shared.mutex);
            invalid =
                total >= 0 && m_shared.total >= 0 && total != m_shared.total;
            if (!invalid && m_shared.total < 0 && total >= 0) {
                m_shared.total = total;
            }
        }
        if (invalid) {
            abortAux();
            return;
        }
        m_auxHeadersAccepted = true;
    }

    void consumeAux() {
        if (!m_auxHeadersAccepted || !m_auxReply || !m_writer.isOpen()) {
            return;
        }
        bool wokeReaders = false;
        while (m_auxReply && m_auxReply->bytesAvailable() > 0) {
            const auto bytes = m_auxReply->read(CacheWriteBytes);
            if (bytes.isEmpty()) {
                break;
            }
            const auto start = m_auxWriteOffset;
            if (start + bytes.size() > MaxStreamBytes) {
                fail(Failure::BypassCache);
                return;
            }
            if (m_auxResponseEnd >= 0 && start + bytes.size() > m_auxResponseEnd) {
                abortAux();
                return;
            }
            if (!m_writer.seek(start) || m_writer.write(bytes) != bytes.size()) {
                abortAux();
                fail(Failure::BypassCache);
                return;
            }
            m_auxWriteOffset += bytes.size();
            {
                QMutexLocker lock(&m_shared.mutex);
                m_shared.remember(start, m_auxWriteOffset);
                m_shared.received += bytes.size();
                m_shared.arrived.wakeAll();
            }
            wokeReaders = true;
        }
        if (wokeReaders) {
            m_owner->notifyData();
        }
    }

    void finishAux() {
        consumeAux();
        const bool failedProbe =
            m_auxReply && (m_auxReply->error() != QNetworkReply::NoError || !m_auxHeadersAccepted);
        qint64 pendingStart = -1;
        bool shouldFallback = false;
        {
            QMutexLocker lock(&m_shared.mutex);
            pendingStart = m_shared.auxInFlightStart;
            m_shared.auxInFlightStart = -1;
            m_shared.auxInFlightEnd = -1;
            if (failedProbe && pendingStart >= 0 && !m_shared.cancelled && !m_shared.broken &&
                !m_shared.complete && m_shared.available(pendingStart) == 0) {
                m_shared.wanted = pendingStart;
                shouldFallback = true;
            }
        }
        if (!m_auxReply) {
            return;
        }
        m_auxReply->deleteLater();
        m_auxReply = nullptr;
        tryCommitIfComplete();
        if (shouldFallback) {
            reposition();
        }
    }

    void acceptHeaders() {
        if (m_headersAccepted || !m_reply) {
            return;
        }
        const int status = m_reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        {
            QMutexLocker lock(&m_shared.mutex);
            m_shared.httpStatus = status;
        }
        if (status >= 300 && status < 400) {
            return;
        }
        if (status != 200 && status != 206) {
            if (status >= 400 && status < 500) {
                fail();
            }
            return;
        }
        qint64 total = -1;
        bool hasLength = false;
        const auto length = m_reply->header(QNetworkRequest::ContentLengthHeader).toLongLong(&hasLength);
        const auto contentType = m_reply->header(QNetworkRequest::ContentTypeHeader).toString().toLower();
        const auto mime = contentType.section(QLatin1Char(';'), 0, 0).trimmed();
        if (mime.contains(QLatin1String("mpegurl")) ||
            m_reply->url().path().endsWith(QLatin1String(".m3u8"), Qt::CaseInsensitive)) {
            fail(Failure::Playlist);
            return;
        }
        const auto etag = m_reply->rawHeader("ETag");
        if (contentType.startsWith(QLatin1String("text/")) || contentType.contains(QLatin1String("json")) ||
            (!m_validator.isEmpty() && !etag.isEmpty() && etag != m_validator)) {
            fail();
            return;
        }
        if (status == 206) {
            static const QRegularExpression expression(QStringLiteral("^bytes ([0-9]+)-([0-9]+)/([0-9]+)$"));
            const auto match = expression.match(QString::fromLatin1(m_reply->rawHeader("Content-Range")));
            const auto start = match.captured(1).toLongLong();
            m_responseEnd = match.captured(2).toLongLong() + 1;
            total = match.captured(3).toLongLong();
            if (!match.hasMatch() || start != m_requested || m_responseEnd <= start ||
                total < m_responseEnd || (hasLength && length != m_responseEnd - start)) {
                fail();
                return;
            }
        } else {
            m_writeOffset = 0;
            total = hasLength ? length : -1;
            m_responseEnd = total;
        }
        if (total > MaxStreamBytes) {
            fail(Failure::BypassCache);
            return;
        }
        bool invalid = false;
        {
            QMutexLocker lock(&m_shared.mutex);
            invalid =
                total >= 0 && m_shared.total >= 0 && total != m_shared.total;
            if (!invalid) {
                if (total >= 0) {
                    m_shared.total = total;
                }
                const auto headerMime = contentType.section(QLatin1Char(';'), 0, 0).trimmed();
                if (!headerMime.isEmpty() && headerMime != QLatin1String("application/octet-stream") &&
                    !m_shared.contentTypeFromMagic) {
                    m_shared.contentType = headerMime;
                    const auto headerExt = AudioCacheStore::sniffExtension(
                        {}, m_shared.contentType, m_owner->m_options.sourceUrl.path());
                    if (!headerExt.isEmpty()) {
                        m_shared.detectedExtension = headerExt;
                    }
                }
                if (m_shared.detectedExtension.isEmpty()) {
                    m_shared.detectedExtension = AudioCacheStore::sniffExtension(
                        {}, m_shared.contentType, m_owner->m_options.sourceUrl.path());
                }
                m_shared.activeStart = m_writeOffset;
                m_shared.activeEnd = m_writeOffset;
            }
        }
        if (invalid) {
            fail();
            return;
        }
        if (m_validator.isEmpty() && !etag.startsWith("W/")) {
            m_validator = etag;
        }
        m_headersAccepted = true;
        m_owner->notifyTransport();
    }

    void consume() {
        if (!m_headersAccepted || !m_reply || !m_writer.isOpen()) {
            return;
        }
        bool wokeReaders = false;
        bool announcedFirst = false;
        bool coversAllNow = false;
        while (m_reply && m_reply->bytesAvailable() > 0) {
            const auto bytes = m_reply->read(CacheWriteBytes);
            if (bytes.isEmpty()) {
                break;
            }
            const auto start = m_writeOffset;
            if (start + bytes.size() > MaxStreamBytes) {
                fail(Failure::BypassCache);
                return;
            }
            if (m_responseEnd >= 0 && start + bytes.size() > m_responseEnd) {
                fail();
                return;
            }
            if (!m_writer.seek(start) || m_writer.write(bytes) != bytes.size()) {
                fail(Failure::BypassCache);
                return;
            }
            m_writeOffset += bytes.size();
            {
                QMutexLocker lock(&m_shared.mutex);
                if (start == 0) {
                    const auto magicExt = AudioCacheStore::sniffMagicExtension(bytes.left(32));
                    if (!magicExt.isEmpty()) {
                        m_shared.detectedExtension = magicExt;
                        m_shared.contentType = AudioCacheStore::mimeTypeForExtension(magicExt);
                        m_shared.contentTypeFromMagic = true;
                    } else {
                        const auto ext = AudioCacheStore::sniffExtension(bytes.left(32), m_shared.contentType,
                                                                         m_owner->m_options.sourceUrl.path());
                        m_shared.detectedExtension = ext;
                        if (m_shared.contentType.isEmpty() ||
                            m_shared.contentType == QLatin1String("application/octet-stream")) {
                            m_shared.contentType = AudioCacheStore::mimeTypeForExtension(ext);
                        }
                    }
                }
                m_shared.remember(start, m_writeOffset);
                m_shared.received += bytes.size();
                m_shared.activeEnd = m_writeOffset;
                if (!m_shared.announced) {
                    m_shared.announced = true;
                    announcedFirst = true;
                }
                coversAllNow = m_shared.coversAllLocked();
                m_shared.arrived.wakeAll();
            }
            wokeReaders = true;
        }
        if (wokeReaders) {
            m_owner->notifyData();
        }
        if (announcedFirst) {
            m_owner->notifyTransport();
            m_owner->notifyReady();
        }
        if (coversAllNow) {
            ++m_generation;
            if (m_reply) {
                QObject::disconnect(m_reply, nullptr, this, nullptr);
                m_reply->abort();
                m_reply->deleteLater();
                m_reply = nullptr;
            }
            tryCommitIfComplete();
        }
    }

    void tryCommitIfComplete() {
        std::shared_ptr<AudioCacheStore> store;
        AudioCacheMeta meta;
        QString extension;
        bool shouldPersist = false;
        {
            QMutexLocker lock(&m_shared.mutex);
            if (!m_shared.coversAllLocked()) {
                return;
            }
            m_shared.complete = true;
            m_shared.transferring = false;
            shouldPersist = m_owner->m_options.persistToCache && m_owner->m_options.store &&
                            m_owner->m_options.store->isEnabled() && !m_shared.committed;
            store = m_owner->m_options.store;
            meta = m_owner->m_options.meta;
            extension = m_shared.detectedExtension;
        }
        if (m_reply) {
            ++m_generation;
            QObject::disconnect(m_reply, nullptr, this, nullptr);
            m_reply->abort();
            m_reply->deleteLater();
            m_reply = nullptr;
        }
        if (m_auxReply) {
            abortAux();
        }
        if (m_writer.isOpen()) {
            m_writer.flush();
        }
        if (!shouldPersist) {
            m_shared.arrived.wakeAll();
            m_owner->notifyData();
            m_owner->notifyTransport();
            return;
        }
        // 严格锁序：先持 m_readerMutex 关闭读/写句柄，再原子重命名提交，最后短锁更新 m_shared。
        std::optional<AudioCacheEntry> committedEntry;
        {
            QMutexLocker readerLock(&m_owner->m_readerMutex);
            if (m_owner->m_reader.isOpen()) {
                m_owner->m_reader.close();
            }
            if (m_writer.isOpen()) {
                m_writer.close();
            }
            AudioCachePin atomicPin;
            committedEntry = store->commitStaging(m_stagingPath, extension, meta, &atomicPin);
            if (committedEntry) {
                QMutexLocker lock(&m_shared.mutex);
                m_shared.committed = true;
                m_shared.activeFilePath = committedEntry->blobPath;
                ++m_shared.fileGeneration;
                m_shared.committedPin = std::move(atomicPin);
                m_shared.arrived.wakeAll();
            } else {
                // 提交失败时重新打开原暂存文件以保证后续读取不受影响。
                if (!m_writer.open(QIODevice::ReadWrite | QIODevice::Unbuffered)) {
                    QMutexLocker lock(&m_shared.mutex);
                    m_shared.broken = true;
                    m_shared.arrived.wakeAll();
                    return;
                }
                QMutexLocker lock(&m_shared.mutex);
                m_shared.arrived.wakeAll();
            }
        }
        m_owner->notifyData();
        m_owner->notifyTransport();
        if (committedEntry) {
            m_owner->notifyCommitted(*committedEntry);
        }
    }

    void finish() {
        consume();
        if (!m_reply) {
            return;
        }
        const auto error = m_reply->error();
        const auto status = m_reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        m_reply->deleteLater();
        m_reply = nullptr;
        qint64 total = -1;
        bool cancelled = false;
        {
            QMutexLocker lock(&m_shared.mutex);
            m_shared.networkError = int(error);
            m_shared.transferring = false;
            total = m_shared.total;
            cancelled = m_shared.cancelled;
            if (error == QNetworkReply::NoError && m_headersAccepted && m_responseEnd < 0) {
                m_shared.total = m_writeOffset;
                total = m_writeOffset;
            }
            m_shared.arrived.wakeAll();
        }
        if (cancelled) {
            return;
        }
        if (total == 0) {
            fail();
            return;
        }
        const bool segmentDone = m_headersAccepted && error == QNetworkReply::NoError &&
                                 (m_responseEnd < 0 || m_writeOffset == m_responseEnd);
        if (segmentDone) {
            qint64 nextStart = -1;
            qint64 nextEndExclusive = -1;
            {
                QMutexLocker lock(&m_shared.mutex);
                if (m_shared.wanted >= 0 && m_shared.available(m_shared.wanted) == 0) {
                    nextStart = m_shared.wanted;
                    m_shared.wanted = -1;
                    // 查找 wanted 之后下一个已缓存区间的起点，避免重复下载后续已完成块。
                    auto it = m_shared.ranges.upperBound(nextStart);
                    if (it != m_shared.ranges.end()) {
                        nextEndExclusive = it.key();
                    }
                } else if (const auto gap = m_shared.firstMissingRange()) {
                    nextStart = gap->first;
                    nextEndExclusive = gap->second;
                }
            }
            if (nextStart >= 0) {
                // 有界补齐区间缺口，确保落盘缓存字节 100% 完整且不重复下载已缓存尾部。
                m_retries = 0;
                request(nextStart, nextEndExclusive);
                return;
            }
            tryCommitIfComplete();
            return;
        }
        const bool retryable = status == 0 || status == 200 || status == 206 || status >= 500;
        if (!retryable || m_retries >= MaxReadRetries) {
            fail();
            return;
        }
        ++m_retries;
        {
            QMutexLocker lock(&m_shared.mutex);
            ++m_shared.reconnects;
        }
        m_owner->notifyTransport();
        const auto resumeOffset = m_headersAccepted ? m_writeOffset : m_requested;
        const auto resumeEnd = m_expectedEnd;
        const auto token = ++m_generation;
        QTimer::singleShot(250 * m_retries, this, [this, token, resumeOffset, resumeEnd] {
            if (m_generation == token) {
                request(resumeOffset, resumeEnd);
            }
        });
    }
};

AudioCacheSession::AudioCacheSession(Options options, QObject *parent)
    : QObject(parent), m_options(std::move(options)), m_state(std::make_unique<State>()) {
    const auto sessionId = QUuid::createUuid().toString(QUuid::Id128);
    if (m_options.store && m_options.store->isAvailable()) {
        m_stagingPath = m_options.store->allocateStagingPath(sessionId);
    } else {
        m_stagingPath =
            QDir::tempPath() + QStringLiteral("/rhine-stream-") + sessionId + QStringLiteral(".part");
    }
    m_state->activeFilePath = m_stagingPath;
    if (!m_options.meta.format.isEmpty()) {
        m_state->detectedExtension = AudioCacheStore::sanitizeExtension(m_options.meta.format);
    } else {
        const auto pathExt = QFileInfo(m_options.sourceUrl.path()).suffix().trimmed().toLower();
        if (QStringList{"flac", "mp3", "m4a", "mp4", "aac", "ogg", "opus", "wav"}.contains(pathExt)) {
            m_state->detectedExtension = pathExt;
        }
    }
    if (!m_state->detectedExtension.isEmpty()) {
        m_state->contentType = AudioCacheStore::mimeTypeForExtension(m_state->detectedExtension);
    }
}

AudioCacheSession::~AudioCacheSession() {
    cancel();
    if (m_networkThread.isRunning()) {
        m_networkThread.quit();
        m_networkThread.wait();
    }
    {
        QMutexLocker readerLock(&m_readerMutex);
        if (m_reader.isOpen()) {
            m_reader.close();
        }
    }
    bool committed = false;
    {
        QMutexLocker lock(&m_state->mutex);
        committed = m_state->committed;
        m_state->committedPin.release();
    }
    if (!committed && !m_stagingPath.isEmpty()) {
        QFile::remove(m_stagingPath);
    }
}

bool AudioCacheSession::start() {
    if (m_started) {
        return true;
    }
    if (m_stagingPath.isEmpty()) {
        return false;
    }
    if (!QDir().mkpath(QFileInfo(m_stagingPath).absolutePath())) {
        return false;
    }
    // 启动前同步验证暂存文件可写，若目录只读或磁盘满则立即返回 false 供播放器回退无缓存流式。
    QFile probe(m_stagingPath);
    if (!probe.open(QIODevice::ReadWrite | QIODevice::Unbuffered)) {
        return false;
    }
    probe.close();
    m_started = true;
    m_worker = new Worker(this, m_stagingPath);
    m_worker->moveToThread(&m_networkThread);
    connect(&m_networkThread, &QThread::started, m_worker, [worker = m_worker] { worker->begin(); });
    connect(&m_networkThread, &QThread::finished, m_worker, &QObject::deleteLater);
    m_networkThread.start();
    return true;
}

void AudioCacheSession::cancel() {
    {
        QMutexLocker lock(&m_state->mutex);
        if (m_state->cancelled) {
            return;
        }
        m_state->cancelled = true;
        m_state->arrived.wakeAll();
    }
    if (m_worker && m_networkThread.isRunning()) {
        QMetaObject::invokeMethod(m_worker, [worker = m_worker] { worker->stop(); }, Qt::QueuedConnection);
    }
    notifyCancelled();
}

bool AudioCacheSession::isReady() const {
    QMutexLocker lock(&m_state->mutex);
    return m_state->announced;
}

bool AudioCacheSession::isBroken() const {
    QMutexLocker lock(&m_state->mutex);
    return m_state->broken;
}

bool AudioCacheSession::isCancelled() const {
    QMutexLocker lock(&m_state->mutex);
    return m_state->cancelled;
}

bool AudioCacheSession::isComplete() const {
    QMutexLocker lock(&m_state->mutex);
    return m_state->complete;
}

qint64 AudioCacheSession::totalSize() const {
    QMutexLocker lock(&m_state->mutex);
    return m_state->total;
}

QString AudioCacheSession::contentType() const {
    QMutexLocker lock(&m_state->mutex);
    if (!m_state->contentType.isEmpty()) {
        return m_state->contentType;
    }
    if (!m_state->detectedExtension.isEmpty()) {
        return AudioCacheStore::mimeTypeForExtension(m_state->detectedExtension);
    }
    return QStringLiteral("application/octet-stream");
}

QString AudioCacheSession::detectedExtension() const {
    QMutexLocker lock(&m_state->mutex);
    return m_state->detectedExtension;
}

QString AudioCacheSession::committedBlobPath() const {
    QMutexLocker lock(&m_state->mutex);
    return m_state->committed ? m_state->activeFilePath : QString();
}

QJsonObject AudioCacheSession::diagnosticState() const {
    QMutexLocker lock(&m_state->mutex);
    return {
        {"mediaHttpStatus", m_state->httpStatus},          {"mediaNetworkError", m_state->networkError},
        {"mediaTransferBytes", double(m_state->received)}, {"mediaExpectedBytes", double(m_state->total)},
        {"mediaReconnects", m_state->reconnects},          {"mediaTransferActive", m_state->transferring},
        {"mediaTransferFailed", m_state->broken},
    };
}

void AudioCacheSession::requestOffset(qint64 offset) {
    requestRange(offset, -1);
}

void AudioCacheSession::scheduleFetchLocked(qint64 start, qint64 end, bool &needsAux, bool &needsReposition) {
    if (m_state->transferring && start >= m_state->activeStart &&
        start <= m_state->activeEnd + SeekAheadBytes) {
        return;
    }
    const bool smallBoundedProbe = end >= start && (end - start + 1) <= AuxProbeMaxBytes;
    if (smallBoundedProbe && m_state->transferring) {
        const bool alreadyInFlight = m_state->auxInFlightStart >= 0 && start >= m_state->auxInFlightStart &&
                                     end <= m_state->auxInFlightEnd;
        if (!alreadyInFlight) {
            m_state->auxStart = start;
            m_state->auxEnd = end;
            needsAux = true;
        }
    } else {
        m_state->wanted = start;
        needsReposition = true;
    }
}

void AudioCacheSession::requestRange(qint64 start, qint64 end) {
    if (start < 0) {
        return;
    }
    bool needsReposition = false;
    bool needsAux = false;
    {
        QMutexLocker lock(&m_state->mutex);
        if (m_state->cancelled || m_state->broken || m_state->complete) {
            return;
        }
#ifdef Q_OS_LINUX
        // 已知道总长度时，越过末尾的读取就是 EOF，不要向源站发 bytes=<total>-。
        if (m_state->total >= 0 && start >= m_state->total) {
            return;
        }
#endif
        if (m_state->available(start) > 0) {
            return;
        }
        scheduleFetchLocked(start, end, needsAux, needsReposition);
    }
    if (needsAux && m_worker && m_networkThread.isRunning()) {
        QMetaObject::invokeMethod(
            m_worker, [worker = m_worker] { worker->serveAuxRange(); }, Qt::QueuedConnection);
    }
    if (needsReposition && m_worker && m_networkThread.isRunning()) {
        QMetaObject::invokeMethod(
            m_worker, [worker = m_worker] { worker->reposition(); }, Qt::QueuedConnection);
    }
}

qint64 AudioCacheSession::readFromActiveFile(qint64 offset, char *buffer, qint64 maximum, const QString &path,
                                             quint64 generation) const {
    QMutexLocker readerLock(&m_readerMutex);
    if (m_readerGeneration != generation || !m_reader.isOpen()) {
        if (m_reader.isOpen()) {
            m_reader.close();
        }
        m_reader.setFileName(path);
        if (!m_reader.open(QIODevice::ReadOnly | QIODevice::Unbuffered)) {
            return -1;
        }
        m_readerGeneration = generation;
    }
    if (!m_reader.seek(offset)) {
        return -1;
    }
    return m_reader.read(buffer, maximum);
}

qint64 AudioCacheSession::readBlocking(qint64 offset, char *buffer, qint64 maximum,
                                       const std::atomic_bool *abortFlag) {
    if (maximum <= 0 || offset < 0) {
        return 0;
    }
    while (true) {
        qint64 toRead = 0;
        QString filePath;
        quint64 fileGen = 0;
        bool needReposition = false;
        {
            QMutexLocker lock(&m_state->mutex);
            if (m_state->cancelled || (abortFlag && abortFlag->load())) {
                return -1;
            }
            const auto readyBytes = m_state->available(offset);
            if (readyBytes > 0) {
                toRead = std::min(maximum, readyBytes);
                filePath = m_state->activeFilePath;
                fileGen = m_state->fileGeneration;
            } else if (m_state->total >= 0 && offset >= m_state->total) {
                return 0;
            } else if (m_state->broken) {
                return -1;
            } else {
                if (!m_state->transferring || offset < m_state->activeStart ||
                    offset > m_state->activeEnd + SeekAheadBytes) {
                    m_state->wanted = offset;
                    needReposition = true;
                }
                if (!needReposition) {
                    m_state->arrived.wait(&m_state->mutex, 100);
                    continue;
                }
            }
        }
        if (needReposition) {
            if (m_worker && m_networkThread.isRunning()) {
                QMetaObject::invokeMethod(
                    m_worker, [worker = m_worker] { worker->reposition(); }, Qt::QueuedConnection);
            }
            QMutexLocker lock(&m_state->mutex);
            if (!m_state->cancelled && !m_state->broken && m_state->available(offset) == 0) {
                m_state->arrived.wait(&m_state->mutex, 100);
            }
            continue;
        }
        const auto readCount = readFromActiveFile(offset, buffer, toRead, filePath, fileGen);
        if (readCount > 0) {
            return readCount;
        }
        // 若恰巧撞上 commitStaging 改名，重取最新 activeFilePath 再试一次。
        QString latestPath;
        quint64 latestGen = 0;
        {
            QMutexLocker lock(&m_state->mutex);
            latestPath = m_state->activeFilePath;
            latestGen = m_state->fileGeneration;
        }
        if (latestGen != fileGen || latestPath != filePath) {
            return readFromActiveFile(offset, buffer, toRead, latestPath, latestGen);
        }
        return readCount;
    }
}

qint64 AudioCacheSession::tryRead(qint64 offset, char *buffer, qint64 maximum, qint64 rangeEnd) {
    if (maximum <= 0 || offset < 0) {
        return 0;
    }
    bool needsReposition = false;
    bool needsAux = false;
    qint64 toRead = 0;
    QString filePath;
    quint64 fileGen = 0;
    {
        QMutexLocker lock(&m_state->mutex);
        if (m_state->cancelled || m_state->broken) {
            return -1;
        }
        const auto readyBytes = m_state->available(offset);
        if (readyBytes > 0) {
            toRead = std::min(maximum, readyBytes);
            filePath = m_state->activeFilePath;
            fileGen = m_state->fileGeneration;
        } else if (m_state->total >= 0 && offset >= m_state->total) {
            return 0;
        } else {
            scheduleFetchLocked(offset, rangeEnd, needsAux, needsReposition);
        }
    }
    if (toRead > 0) {
        const auto readCount = readFromActiveFile(offset, buffer, toRead, filePath, fileGen);
        if (readCount >= 0) {
            return readCount;
        }
        QString latestPath;
        quint64 latestGen = 0;
        {
            QMutexLocker lock(&m_state->mutex);
            latestPath = m_state->activeFilePath;
            latestGen = m_state->fileGeneration;
        }
        if (latestGen != fileGen || latestPath != filePath) {
            return readFromActiveFile(offset, buffer, toRead, latestPath, latestGen);
        }
        return -1;
    }
    if (needsAux && m_worker && m_networkThread.isRunning()) {
        QMetaObject::invokeMethod(
            m_worker, [worker = m_worker] { worker->serveAuxRange(); }, Qt::QueuedConnection);
    }
    if (needsReposition && m_worker && m_networkThread.isRunning()) {
        QMetaObject::invokeMethod(
            m_worker, [worker = m_worker] { worker->reposition(); }, Qt::QueuedConnection);
    }
    return -2;
}

void AudioCacheSession::notifyReady() {
    QMetaObject::invokeMethod(
        this,
        [guard = QPointer(this)] {
            if (guard && !guard->isCancelled()) {
                emit guard->ready();
            }
        },
        Qt::QueuedConnection);
}

void AudioCacheSession::notifyData() {
    if (m_dataNotifyPending.exchange(true)) {
        return;
    }
    QMetaObject::invokeMethod(
        this,
        [guard = QPointer(this)] {
            if (guard) {
                guard->m_dataNotifyPending.store(false);
                if (!guard->isCancelled()) {
                    emit guard->dataAvailable();
                }
            }
        },
        Qt::QueuedConnection);
}

void AudioCacheSession::notifyTransport() {
    QMetaObject::invokeMethod(
        this,
        [guard = QPointer(this)] {
            if (guard && !guard->isCancelled()) {
                emit guard->transportChanged();
            }
        },
        Qt::QueuedConnection);
}

void AudioCacheSession::notifyFailed() {
    QMetaObject::invokeMethod(
        this,
        [guard = QPointer(this)] {
            if (guard && !guard->isCancelled()) {
                emit guard->failed();
            }
        },
        Qt::QueuedConnection);
}

void AudioCacheSession::notifyCancelled() {
    QMetaObject::invokeMethod(
        this,
        [guard = QPointer(this)] {
            if (guard) {
                emit guard->cancelled();
            }
        },
        Qt::QueuedConnection);
}

void AudioCacheSession::notifyCacheBypass(bool playlist) {
    QMetaObject::invokeMethod(
        this,
        [guard = QPointer(this), playlist] {
            if (guard && !guard->isCancelled()) {
                emit guard->cacheBypassRequested(playlist);
            }
        },
        Qt::QueuedConnection);
}

void AudioCacheSession::notifyCommitted(AudioCacheEntry entry) {
    QMetaObject::invokeMethod(
        this,
        [guard = QPointer(this), entry = std::move(entry)]() mutable {
            if (guard) {
                emit guard->committed(std::move(entry));
            }
        },
        Qt::QueuedConnection);
}
