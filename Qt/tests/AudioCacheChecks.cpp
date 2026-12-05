#include "AudioCacheDevice.h"
#include "AudioCacheSession.h"
#include "LocalAudioCacheProxy.h"
#include "storage/AudioCacheStore.h"

#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDir>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QFile>
#include <QHostAddress>
#include <QRegularExpression>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QThread>
#include <atomic>
#include <iostream>

namespace {
int failures = 0;

void expect(bool condition, const char *message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        ++failures;
    }
}

bool waitUntil(const std::function<bool()> &predicate, int timeoutMs = 5000) {
    QElapsedTimer clock;
    clock.start();
    while (!predicate() && clock.elapsed() < timeoutMs) {
        QCoreApplication::processEvents(QEventLoop::AllEvents, 20);
        QThread::msleep(5);
    }
    return predicate();
}

QByteArray makeFakeFlacPayload(int sizeBytes) {
    QByteArray data(sizeBytes, Qt::Uninitialized);
    data[0] = 'f';
    data[1] = 'L';
    data[2] = 'a';
    data[3] = 'C';
    for (int index = 4; index < sizeBytes; ++index) {
        data[index] = char((index * 31 + 17) & 0xFF);
    }
    return data;
}

class MockRangeServer : public QObject {
  public:
    explicit MockRangeServer(QByteArray payload, QByteArray contentType = "audio/flac", qint64 reportedTotal = -1)
        : m_payload(std::move(payload)), m_contentType(std::move(contentType)),
          m_reportedTotal(reportedTotal < 0 ? m_payload.size() : reportedTotal) {
        connect(&m_server, &QTcpServer::newConnection, this, [this] { accept(); });
    }

    bool start() {
        return m_server.listen(QHostAddress::LocalHost, 0);
    }

    QUrl url(const QString &path = QStringLiteral("/track.flac")) const {
        return QUrl(QStringLiteral("http://127.0.0.1:%1%2").arg(m_server.serverPort()).arg(path));
    }

    /** 最近一次完整请求头，用于校验插件声明的 User-Agent。 */
    QByteArray lastRequest() const {
        return m_lastRequest;
    }

  private:
    void accept() {
        while (auto *socket = m_server.nextPendingConnection()) {
            auto buffer = std::make_shared<QByteArray>();
            connect(socket, &QTcpSocket::readyRead, this, [this, socket, buffer] {
                *buffer += socket->readAll();
                if (!buffer->contains("\r\n\r\n")) {
                    return;
                }
                const auto req = *buffer;
                buffer->clear();
                m_lastRequest = req;
                qint64 start = 0;
                qint64 end = m_payload.size() - 1;
                bool ranged = false;
                static const QRegularExpression rx(QStringLiteral("Range:\\s*bytes=(\\d+)-(\\d*)"),
                                                   QRegularExpression::CaseInsensitiveOption);
                const auto match = rx.match(QString::fromLatin1(req));
                if (match.hasMatch()) {
                    ranged = true;
                    start = match.captured(1).toLongLong();
                    if (!match.captured(2).isEmpty()) {
                        end = std::min<qint64>(m_payload.size() - 1, match.captured(2).toLongLong());
                    }
                }
                const auto slice = m_payload.mid(int(start), int(end - start + 1));
                QByteArray header;
                if (ranged) {
                    header += "HTTP/1.1 206 Partial Content\r\n";
                    header += "Content-Range: bytes " + QByteArray::number(start) + "-" +
                              QByteArray::number(end) + "/" + QByteArray::number(m_reportedTotal) + "\r\n";
                } else {
                    header += "HTTP/1.1 200 OK\r\n";
                }
                header += "Content-Type: " + m_contentType + "\r\n";
                header += "ETag: \"rhine-test-etag\"\r\n";
                header += "Accept-Ranges: bytes\r\n";
                header += "Content-Length: " + QByteArray::number(slice.size()) + "\r\n";
                header += "Connection: close\r\n\r\n";
                socket->write(header);
                socket->write(slice);
                socket->disconnectFromHost();
            });
            connect(socket, &QTcpSocket::disconnected, socket, &QObject::deleteLater);
        }
    }

    QTcpServer m_server;
    QByteArray m_payload;
    QByteArray m_contentType;
    qint64 m_reportedTotal;
    QByteArray m_lastRequest;
};

QByteArray httpExchange(quint16 port, const QByteArray &rawRequest) {
    QTcpSocket client;
    client.connectToHost(QHostAddress::LocalHost, port);
    if (!client.waitForConnected(2000)) {
        return {};
    }
    client.write(rawRequest);
    client.flush();
    QByteArray response;
    QElapsedTimer clock;
    clock.start();
    while (clock.elapsed() < 4000) {
        QCoreApplication::processEvents(QEventLoop::AllEvents, 10);
        if (client.waitForReadyRead(20)) {
            response += client.readAll();
        }
        if (client.state() == QAbstractSocket::UnconnectedState) {
            response += client.readAll();
            break;
        }
    }
    return response;
}

void testStoreLruAndPin() {
    QTemporaryDir temp;
    expect(temp.isValid(), "temp dir valid for store test");
    const auto root = temp.path() + QStringLiteral("/audio");

    auto store = std::make_shared<AudioCacheStore>(root, 2); // 2 MiB 上限
    expect(store->open(), "AudioCacheStore opens cleanly");

    const auto commitTrack = [&](const std::shared_ptr<AudioCacheStore> &targetStore, const QString &id,
                                 const QString &quality, int bytes, AudioCachePin *outPin = nullptr) {
        const auto staging = targetStore->allocateStagingPath(id + quality);
        QFile file(staging);
        expect(file.open(QIODevice::WriteOnly), "staging file opens");
        file.write(makeFakeFlacPayload(bytes));
        file.close();
        AudioCacheMeta meta;
        meta.provider = QStringLiteral("netease");
        meta.trackId = id;
        meta.title = QStringLiteral("Track ") + id;
        meta.artist = QStringLiteral("Artist");
        meta.quality = quality;
        meta.format = QStringLiteral("flac");
        meta.bitrate = 900000;
        return targetStore->commitStaging(staging, QStringLiteral("flac"), meta, outPin);
    };

    AudioCachePin firstPin;
    const auto first =
        commitTrack(store, QStringLiteral("1001"), QStringLiteral("lossless"), 900 * 1024, &firstPin);
    expect(first.has_value() && firstPin.valid(), "first track commits with atomic pin");
    QThread::msleep(15);
    const auto second = commitTrack(store, QStringLiteral("1002"), QStringLiteral("lossless"), 900 * 1024);
    expect(second.has_value(), "second track commits");

    // 钉住第一首后写入第三首超配额：应淘汰未钉住的第二首，保留钉住的第一首。
    QThread::msleep(15);
    const auto third = commitTrack(store, QStringLiteral("1003"), QStringLiteral("lossless"), 900 * 1024);
    expect(third.has_value(), "third track commits");
    expect(store->lookup(QStringLiteral("netease"), QStringLiteral("1001"), QStringLiteral("lossless"), false)
               .has_value(),
           "pinned first track survives LRU eviction");
    expect(
        !store->lookup(QStringLiteral("netease"), QStringLiteral("1002"), QStringLiteral("lossless"), false)
             .has_value(),
        "unpinned second track evicted by LRU");

    // 删除被钉住的条目：索引立即移除，物理文件延后到 pin 释放时删除。
    const auto removal = store->removeKeys({first->cacheKey});
    expect(removal.removedCount == 1, "pinned entry removed from index");
    expect(removal.deferredCount == 1, "pinned file deletion deferred");
    expect(QFile::exists(first->blobPath), "pinned physical file remains until unpin");
    firstPin.release();
    expect(!QFile::exists(first->blobPath), "deferred physical file removed after unpin");

    // 写入孤儿文件后重开仓库，验证孤儿清理与已提交数据保留。
    QFile orphanBlob(root + QStringLiteral("/blobs/orphan.flac"));
    expect(orphanBlob.open(QIODevice::WriteOnly), "create orphan blob");
    orphanBlob.write("fLaC0000");
    orphanBlob.close();
    store.reset();

    auto reopened = std::make_shared<AudioCacheStore>(root, 2);
    expect(reopened->open(), "reopened AudioCacheStore succeeds");
    expect(!QFile::exists(root + QStringLiteral("/blobs/orphan.flac")), "orphan blob cleaned on open");
    expect(
        reopened->lookup(QStringLiteral("netease"), QStringLiteral("1003"), QStringLiteral("lossless"), false)
            .has_value(),
        "committed track persists across reopen");

    // 批量删除 >= 2 条记录后重开仓库，验证 SQLite 批量 DELETE 绑定正常且无幽灵记录残留。
    const auto fourth = commitTrack(reopened, QStringLiteral("1004"), QStringLiteral("lossless"), 500 * 1024);
    expect(fourth.has_value(), "fourth track commits");
    const auto thirdEntry = reopened->lookup(QStringLiteral("netease"), QStringLiteral("1003"),
                                             QStringLiteral("lossless"), false);
    expect(thirdEntry.has_value(), "third track present before batch delete");
    const auto batchRemoval = reopened->removeKeys({thirdEntry->cacheKey, fourth->cacheKey});
    expect(batchRemoval.removedCount == 2, "batch removeKeys removes both entries");
    reopened.reset();

    auto reopenedAfterBatchDelete = std::make_shared<AudioCacheStore>(root, 2);
    expect(reopenedAfterBatchDelete->open(), "reopen after batch delete succeeds");
    expect(reopenedAfterBatchDelete->listEntries().isEmpty(),
           "no ghost SQLite entries remain after multi-key delete");
}

void testFailedReplacementPreservesOldAudio() {
    QTemporaryDir temp;
    const auto root = temp.path();
    // 让测试通过 JSON 后备索引注入写入失败，无需依赖 SQLite 的文件权限。
    expect(QDir(root).mkdir("index.sqlite"), "force JSON index for rollback test");
    auto store = std::make_shared<AudioCacheStore>(root, 2);
    expect(store->open(), "store opens for rollback test");
    AudioCacheMeta meta;
    meta.provider = "siren";
    meta.trackId = "rollback";
    meta.quality = "original";
    const auto staging = store->allocateStagingPath("replace");
    const auto write = [&](const QByteArray &payload) {
        QFile file(staging);
        return file.open(QIODevice::WriteOnly) && file.write(payload) == payload.size();
    };
    const auto oldPayload = makeFakeFlacPayload(64);
    expect(write(oldPayload), "write original audio");
    const auto old = store->commitStaging(staging, "flac", meta);
    expect(old.has_value(), "commit original audio");
    if (!old) {
        return;
    }
    const auto index = root + "/index.json";
    expect(QFile::rename(index, index + ".saved") && QDir().mkdir(index), "block index replacement");
    expect(write(makeFakeFlacPayload(128)) && !store->commitStaging(staging, "flac", meta),
           "failed index write rolls back replacement");
    QFile previous(old->blobPath);
    expect(previous.open(QIODevice::ReadOnly) && previous.readAll() == oldPayload &&
               QFile::exists(staging), "failed replacement preserves both the old audio and the staging file");
}

void checkCacheBypass(MockRangeServer &server, bool playlist) {
    QTemporaryDir temp;
    auto store = std::make_shared<AudioCacheStore>(temp.path(), 2048);
    expect(store->open(), "store opens for bypass test");
    expect(server.start(), "bypass source listens");
    AudioCacheSession::Options options;
    options.sourceUrl = server.url("/stream");
    options.store = store;
    AudioCacheSession session(std::move(options));
    std::optional<bool> detectedPlaylist;
    QObject::connect(&session, &AudioCacheSession::cacheBypassRequested,
                     [&](bool isPlaylist) { detectedPlaylist = isPlaylist; });
    expect(session.start() && waitUntil([&] { return detectedPlaylist.has_value(); }) &&
               detectedPlaylist == playlist && !session.isReady(),
           "uncacheable source bypasses cache before handing bytes to the decoder");
}

void testCacheBypass() {
    MockRangeServer oversized(makeFakeFlacPayload(32), "audio/flac",
                              AudioCacheStore::MaxSingleEntryBytes + 1);
    checkCacheBypass(oversized, false);
    MockRangeServer playlist("#EXTM3U\n#EXTINF:5,\naudio.ts\n", "application/vnd.apple.mpegurl");
    checkCacheBypass(playlist, true);
}

void testSessionDeviceSeekAndGapFill() {
    QTemporaryDir temp;
    expect(temp.isValid(), "temp dir valid for session test");
    auto store = std::make_shared<AudioCacheStore>(temp.path() + QStringLiteral("/audio"), 64);
    expect(store->open(), "store opens for session test");

    const auto payload = makeFakeFlacPayload(512 * 1024);
    MockRangeServer server(payload);
    expect(server.start(), "mock range server starts");

    AudioCacheSession::Options options;
    options.sourceUrl = server.url();
    options.store = store;
    options.persistToCache = true;
    options.meta.provider = QStringLiteral("netease");
    options.meta.trackId = QStringLiteral("3458373098");
    options.meta.title = QStringLiteral("Ex Nihilo");
    options.meta.artist = QStringLiteral("HOYO-MiX");
    options.meta.quality = QStringLiteral("lossless");
    options.meta.format = QStringLiteral("flac");

    auto session = std::make_shared<AudioCacheSession>(options);
    std::optional<AudioCacheEntry> committed;
    QObject::connect(session.get(), &AudioCacheSession::committed,
                     [&committed](AudioCacheEntry entry) { committed = std::move(entry); });
    expect(session->start(), "session starts");

    AudioCacheDevice device(session);
    expect(waitUntil([&] { return session->isReady(); }), "session becomes ready");

    // 模拟 FFmpeg 独立解码线程先跳转至尾部 384 KiB 读取，主线程继续驱动 MockRangeServer 事件循环。
    const qint64 seekPos = 384 * 1024;
    QByteArray tailRead;
    bool seekOk = false;
    std::atomic_bool readerDone{false};
    auto *readerThread = QThread::create([&] {
        seekOk = device.seek(seekPos);
        if (seekOk) {
            while (tailRead.size() < 16 * 1024) {
                const auto chunk = device.read(16 * 1024 - tailRead.size());
                if (chunk.isEmpty()) {
                    break;
                }
                tailRead += chunk;
            }
        }
        readerDone.store(true);
    });
    readerThread->start();
    expect(waitUntil([&] { return readerDone.load(); }), "reader thread completes seek and read");
    readerThread->wait();
    delete readerThread;

    expect(seekOk, "AudioCacheDevice seek succeeds");
    expect(tailRead == payload.mid(int(seekPos), 16 * 1024), "tail bytes match after seek");

    expect(waitUntil([&] { return committed.has_value(); }), "session fills gaps and commits");
    if (committed.has_value()) {
        expect(committed->meta.format == QStringLiteral("flac"), "sniffed format is flac");
        QFile cachedFile(committed->blobPath);
        expect(cachedFile.open(QIODevice::ReadOnly), "committed blob readable");
        const auto diskBytes = cachedFile.readAll();
        expect(QCryptographicHash::hash(diskBytes, QCryptographicHash::Sha256) ==
                   QCryptographicHash::hash(payload, QCryptographicHash::Sha256),
               "committed blob SHA-256 matches original payload");
    }
}

void testLocalProxyRangeAndToken() {
    QTemporaryDir temp;
    auto store = std::make_shared<AudioCacheStore>(temp.path() + QStringLiteral("/audio"), 64);
    expect(store->open(), "store opens for proxy test");

    const auto payload = makeFakeFlacPayload(256 * 1024);
    MockRangeServer server(payload);
    expect(server.start(), "mock server starts for proxy test");

    AudioCacheSession::Options options;
    options.sourceUrl = server.url();
    options.store = store;
    options.persistToCache = true;
    options.meta.provider = QStringLiteral("netease");
    options.meta.trackId = QStringLiteral("proxy-1");
    options.meta.title = QStringLiteral("Proxy Track");
    options.meta.quality = QStringLiteral("lossless");

    auto session = std::make_shared<AudioCacheSession>(options);
    std::optional<AudioCacheEntry> committed;
    QObject::connect(session.get(), &AudioCacheSession::committed,
                     [&committed](AudioCacheEntry entry) { committed = std::move(entry); });
    expect(session->start(), "proxy session starts");

    LocalAudioCacheProxy proxy;
    QString token;
    const auto proxyUrl = proxy.registerSession(session, QStringLiteral("flac"), &token);
    expect(proxyUrl.isValid() && proxy.isAuthorizedUrl(proxyUrl), "proxy URL valid and authorized");

    // 1. 伪造 Token 必须被 403 拒绝。
    const auto forbidden =
        httpExchange(proxy.port(), "GET /invalid-token/stream.flac HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n");
    expect(forbidden.startsWith("HTTP/1.1 403"), "invalid token rejected with 403");

    // 2. 模拟 AVPlayer 首次探测 bytes=0-1 并断开连接。
    const auto probe =
        httpExchange(proxy.port(), "GET " + proxyUrl.path().toLatin1() +
                                       " HTTP/1.1\r\nHost: 127.0.0.1\r\nRange: bytes=0-1\r\n\r\n");
    expect(probe.startsWith("HTTP/1.1 206 Partial Content"), "probe returns 206");
    expect(probe.contains("Content-Range: bytes 0-1/262144"), "probe Content-Range matches");
    expect(probe.endsWith("\r\n\r\nfL"), "probe body returns exact first 2 bytes");

    // 3. 常规 Range 读取并验证后台最终落盘。
    const auto fullResp =
        httpExchange(proxy.port(), "GET " + proxyUrl.path().toLatin1() +
                                       " HTTP/1.1\r\nHost: 127.0.0.1\r\nRange: bytes=1024-2047\r\n\r\n");
    const auto bodyPos = fullResp.indexOf("\r\n\r\n");
    expect(bodyPos > 0 && fullResp.mid(bodyPos + 4) == payload.mid(1024, 1024),
           "proxy ranged body matches source slice");
    expect(waitUntil([&] { return committed.has_value(); }), "proxy download completes and commits");
}

/** 校验缓存会话按插件声明发送 User-Agent，避免回落到 Qt 默认值。 */
void testUserAgentHeader() {
    QTemporaryDir temp;
    auto store = std::make_shared<AudioCacheStore>(temp.path() + QStringLiteral("/audio"), 64);
    expect(store->open(), "store opens for user agent test");
    MockRangeServer server(makeFakeFlacPayload(64 * 1024));
    expect(server.start(), "mock server starts for user agent test");

    AudioCacheSession::Options options;
    options.sourceUrl = server.url();
    options.store = store;
    options.persistToCache = false;
    options.userAgent = QStringLiteral("RhineTestAgent/1.0");
    auto session = std::make_shared<AudioCacheSession>(options);
    expect(session->start(), "session starts for user agent test");
    expect(waitUntil([&] { return server.lastRequest().contains("RhineTestAgent/1.0"); }),
           "declared user agent reaches the cache session request");
    session->cancel();
}
} // namespace

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    testStoreLruAndPin();
    testFailedReplacementPreservesOldAudio();
    testCacheBypass();
    testSessionDeviceSeekAndGapFill();
    testLocalProxyRangeAndToken();
    testUserAgentHeader();
    if (failures > 0) {
        std::cerr << failures << " audio cache check(s) failed\n";
        return 1;
    }
    return 0;
}
