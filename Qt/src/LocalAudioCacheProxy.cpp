#include "LocalAudioCacheProxy.h"

#include <QHostAddress>
#include <QPointer>
#include <QRandomGenerator>
#include <QRegularExpression>
#include <QTcpSocket>
#include <algorithm>
#include <utility>

namespace {
constexpr qint64 MaxHeaderBytes = 16 * 1024;
constexpr qint64 ProxyChunkBytes = 256 * 1024;
constexpr qint64 SocketBackpressureBytes = 1024 * 1024;

QString generateSessionToken() {
    QByteArray raw(16, Qt::Uninitialized);
    for (int index = 0; index < 4; ++index) {
        const quint32 value = QRandomGenerator::system()->generate();
        raw[index * 4] = char((value >> 24) & 0xFF);
        raw[index * 4 + 1] = char((value >> 16) & 0xFF);
        raw[index * 4 + 2] = char((value >> 8) & 0xFF);
        raw[index * 4 + 3] = char(value & 0xFF);
    }
    return QString::fromLatin1(raw.toHex());
}
}

class LocalAudioCacheProxy::ClientConnection : public QObject {
  public:
    ClientConnection(LocalAudioCacheProxy *proxy, QTcpSocket *socket)
        : QObject(proxy), m_proxy(proxy), m_socket(socket) {
        m_socket->setParent(this);
        connect(m_socket, &QTcpSocket::readyRead, this, [this] { readRequest(); });
        connect(m_socket, &QTcpSocket::bytesWritten, this, [this] { pump(); });
        connect(m_socket, &QTcpSocket::disconnected, this, [this] { deleteLater(); });
        connect(m_socket, &QTcpSocket::errorOccurred, this, [this] { deleteLater(); });
    }

  private:
    void sendSimpleError(int code, const char *reason, const QByteArray &extraHeaders = {}) {
        if (!m_socket) {
            return;
        }
        QByteArray response = "HTTP/1.1 " + QByteArray::number(code) + " " + reason + "\r\n";
        response += "Content-Length: 0\r\n";
        if (!extraHeaders.isEmpty()) {
            response += extraHeaders;
        }
        response += "Connection: close\r\n\r\n";
        m_socket->write(response);
        m_socket->disconnectFromHost();
        m_finished = true;
    }

    void readRequest() {
        if (m_requestParsed || !m_socket) {
            return;
        }
        m_requestBuffer += m_socket->readAll();
        if (m_requestBuffer.size() > MaxHeaderBytes) {
            sendSimpleError(431, "Request Header Fields Too Large");
            return;
        }
        const auto headerEnd = m_requestBuffer.indexOf("\r\n\r\n");
        if (headerEnd < 0) {
            return;
        }
        m_requestParsed = true;
        const auto headerBlock = QString::fromLatin1(m_requestBuffer.left(headerEnd));
        const auto lines = headerBlock.split(QStringLiteral("\r\n"), Qt::SkipEmptyParts);
        if (lines.isEmpty()) {
            sendSimpleError(400, "Bad Request");
            return;
        }
        const auto parts = lines.first().split(QLatin1Char(' '));
        if (parts.size() < 2) {
            sendSimpleError(400, "Bad Request");
            return;
        }
        const auto method = parts[0].toUpper();
        if (method != QLatin1String("GET") && method != QLatin1String("HEAD")) {
            sendSimpleError(405, "Method Not Allowed");
            return;
        }
        m_headOnly = method == QLatin1String("HEAD");
        const auto path = QUrl(parts[1]).path();
        const auto segments = path.split(QLatin1Char('/'), Qt::SkipEmptyParts);
        if (segments.isEmpty()) {
            sendSimpleError(403, "Forbidden");
            return;
        }
        m_session = m_proxy->m_sessions.value(segments.first());
        if (!m_session) {
            sendSimpleError(403, "Forbidden");
            return;
        }
        for (int index = 1; index < lines.size(); ++index) {
            const auto colon = lines[index].indexOf(QLatin1Char(':'));
            if (colon <= 0) {
                continue;
            }
            const auto name = lines[index].left(colon).trimmed().toLower();
            const auto value = lines[index].mid(colon + 1).trimmed();
            if (name == QLatin1String("range")) {
                m_rangeHeader = value;
            }
        }
        connect(m_session.get(), &AudioCacheSession::ready, this, [this] { trySendHeadersAndPump(); });
        connect(m_session.get(), &AudioCacheSession::dataAvailable, this,
                [this] { trySendHeadersAndPump(); });
        connect(m_session.get(), &AudioCacheSession::failed, this, [this] { trySendHeadersAndPump(); });
        connect(m_session.get(), &AudioCacheSession::cancelled, this, [this] { trySendHeadersAndPump(); });
        trySendHeadersAndPump();
    }

    bool parseRange(qint64 total) {
        if (m_rangeHeader.isEmpty()) {
            m_hasRange = false;
            m_cursor = 0;
            m_end = total > 0 ? total - 1 : -1;
            return true;
        }
        static const QRegularExpression pattern(QStringLiteral("^bytes=(\\d*)-(\\d*)$"),
                                                QRegularExpression::CaseInsensitiveOption);
        const auto match = pattern.match(m_rangeHeader);
        if (!match.hasMatch()) {
            return false;
        }
        const auto startText = match.captured(1);
        const auto endText = match.captured(2);
        if (startText.isEmpty() && endText.isEmpty()) {
            return false;
        }
        if (total <= 0) {
            m_hasRange = false;
            m_cursor = 0;
            m_end = -1;
            return true;
        }
        qint64 start = 0;
        qint64 end = total - 1;
        if (startText.isEmpty()) {
            const auto suffix = endText.toLongLong();
            if (suffix <= 0) {
                return false;
            }
            start = std::max<qint64>(0, total - suffix);
        } else {
            start = startText.toLongLong();
            if (!endText.isEmpty()) {
                end = std::min<qint64>(total - 1, endText.toLongLong());
            }
        }
        if (start < 0 || start >= total || end < start) {
            return false;
        }
        m_hasRange = true;
        m_cursor = start;
        m_end = end;
        return true;
    }

    void trySendHeadersAndPump() {
        if (m_finished || !m_socket || !m_session) {
            return;
        }
        if (!m_headersSent) {
            if (m_session->isBroken() || m_session->isCancelled()) {
                sendSimpleError(502, "Bad Gateway");
                return;
            }
            if (!m_session->isReady()) {
                return;
            }
            const auto total = m_session->totalSize();
            if (!parseRange(total)) {
                QByteArray extra;
                if (total > 0) {
                    extra = "Content-Range: bytes */" + QByteArray::number(total) + "\r\n";
                }
                sendSimpleError(416, "Range Not Satisfiable", extra);
                return;
            }
            QByteArray header;
            if (m_hasRange && total > 0) {
                header += "HTTP/1.1 206 Partial Content\r\n";
                header += "Content-Range: bytes " + QByteArray::number(m_cursor) + "-" +
                          QByteArray::number(m_end) + "/" + QByteArray::number(total) + "\r\n";
                header += "Content-Length: " + QByteArray::number(m_end - m_cursor + 1) + "\r\n";
            } else {
                header += "HTTP/1.1 200 OK\r\n";
                if (total > 0) {
                    header += "Content-Length: " + QByteArray::number(total) + "\r\n";
                }
            }
            header += "Content-Type: " + m_session->contentType().toLatin1() + "\r\n";
            if (total > 0) {
                header += "Accept-Ranges: bytes\r\n";
            }
            header += "Cache-Control: no-store\r\n";
            header += "Connection: close\r\n\r\n";
            m_socket->write(header);
            m_headersSent = true;
            if (m_headOnly) {
                m_finished = true;
                m_socket->disconnectFromHost();
                return;
            }
            if (m_hasRange) {
                m_session->requestRange(m_cursor, m_end);
            }
        }
        pump();
    }

    void pump() {
        if (m_finished || !m_headersSent || !m_socket || !m_session) {
            return;
        }
        QByteArray chunk(ProxyChunkBytes, Qt::Uninitialized);
        while (!m_finished && m_socket->bytesToWrite() < SocketBackpressureBytes) {
            qint64 want = ProxyChunkBytes;
            if (m_end >= 0) {
                const auto remaining = m_end - m_cursor + 1;
                if (remaining <= 0) {
                    m_finished = true;
                    m_socket->disconnectFromHost();
                    return;
                }
                want = std::min(want, remaining);
            }
            const auto readCount = m_session->tryRead(m_cursor, chunk.data(), want, m_end);
            if (readCount > 0) {
                m_socket->write(chunk.constData(), readCount);
                m_cursor += readCount;
                continue;
            }
            if (readCount == 0) {
                m_finished = true;
                m_socket->disconnectFromHost();
                return;
            }
            if (readCount == -2) {
                // 数据尚未下载到达，等待 AudioCacheSession::dataAvailable 再次唤醒。
                return;
            }
            m_finished = true;
            m_socket->abort();
            return;
        }
    }

    LocalAudioCacheProxy *m_proxy = nullptr;
    QPointer<QTcpSocket> m_socket;
    std::shared_ptr<AudioCacheSession> m_session;
    QByteArray m_requestBuffer;
    QString m_rangeHeader;
    bool m_requestParsed = false;
    bool m_headersSent = false;
    bool m_headOnly = false;
    bool m_hasRange = false;
    bool m_finished = false;
    qint64 m_cursor = 0;
    qint64 m_end = -1;
};

LocalAudioCacheProxy::LocalAudioCacheProxy(QObject *parent) : QObject(parent) {
    connect(&m_server, &QTcpServer::newConnection, this, [this] { acceptConnections(); });
}

LocalAudioCacheProxy::~LocalAudioCacheProxy() {
    m_sessions.clear();
    m_server.close();
}

bool LocalAudioCacheProxy::ensureStarted() {
    if (m_server.isListening()) {
        return true;
    }
    return m_server.listen(QHostAddress::LocalHost, 0);
}

quint16 LocalAudioCacheProxy::port() const {
    return m_server.serverPort();
}

QUrl LocalAudioCacheProxy::registerSession(std::shared_ptr<AudioCacheSession> session,
                                           const QString &extension, QString *outToken) {
    if (!session || !ensureStarted()) {
        return {};
    }
    const auto token = generateSessionToken();
    m_sessions.insert(token, std::move(session));
    if (outToken) {
        *outToken = token;
    }
    const auto safeExt = AudioCacheStore::sanitizeExtension(extension);
    QUrl url;
    url.setScheme(QStringLiteral("http"));
    url.setHost(QStringLiteral("127.0.0.1"));
    url.setPort(m_server.serverPort());
    url.setPath(QStringLiteral("/") + token + QStringLiteral("/stream.") + safeExt);
    return url;
}

void LocalAudioCacheProxy::unregisterSession(const QString &token) {
    if (!token.isEmpty()) {
        m_sessions.remove(token);
    }
}

bool LocalAudioCacheProxy::isAuthorizedUrl(const QUrl &url) const {
    if (!m_server.isListening() || url.scheme() != QLatin1String("http") ||
        url.host() != QLatin1String("127.0.0.1") || url.port() != m_server.serverPort()) {
        return false;
    }
    const auto segments = url.path().split(QLatin1Char('/'), Qt::SkipEmptyParts);
    return !segments.isEmpty() && m_sessions.contains(segments.first());
}

void LocalAudioCacheProxy::acceptConnections() {
    while (auto *socket = m_server.nextPendingConnection()) {
        new ClientConnection(this, socket);
    }
}
