#include <QtGlobal>
#include "PlaybackConnection.h"
#include "PluginOpenRequest.h"
#include "MobileTarget.h"
#include "AppStorage.h"
#include <QCoreApplication>
#include <QDir>
#include <QCryptographicHash>
#include <QDateTime>
#include <QElapsedTimer>
#include <QFileInfo>
#include <QJsonDocument>
#if !RHINE_MOBILE
#include <QProcess>
#endif
#include <QThread>
#include <QTimer>
#include <memory>
#include <utility>

#if !RHINE_MOBILE
namespace {
constexpr int ServiceStartupTimeoutMs = 10000;

bool compatibleService(const QJsonObject &hello) {
    return hello["protocol"] == PlaybackConnection::ProtocolVersion &&
           hello["version"].toString() == QCoreApplication::applicationVersion();
}
}

/** 桌面端连接同一用户的唯一服务；移动端不允许拉起独立音频服务进程。 */
bool connectPlaybackService(PlaybackConnection &connection, const QString &root, QString &error) {
    const auto endpoint = PlaybackConnection::endpoint();
    if (!connection.connectToService(endpoint, 100)) {
        const auto executable = PlaybackConnection::serviceExecutable();
        if (!QFileInfo::exists(executable) ||
            !QProcess::startDetached(
                executable, {"--resources", root, "--gui", QCoreApplication::applicationFilePath()})) {
            error = QStringLiteral("无法启动后台播放服务，请重新构建或安装完整应用");
            return false;
        }
        QElapsedTimer elapsed;
        elapsed.start();
        while (!connection.connectToService(endpoint, 100)) {
            if (elapsed.elapsed() >= ServiceStartupTimeoutMs) {
                error = QStringLiteral("后台播放服务启动超时：") + connection.error();
                return false;
            }
            QThread::msleep(50);
        }
    }
    const auto hello = connection.call("hello");
    if (!compatibleService(hello)) {
        error = QStringLiteral("后台播放服务版本不一致，请从托盘退出旧版后重新启动");
        return false;
    }
    return true;
}
#endif

PlaybackConnection::PlaybackConnection(QObject *parent) : QObject(parent) {
#ifdef Q_OS_WIN
    m_reconnectTimer.setSingleShot(true);
    connect(&m_reconnectTimer, &QTimer::timeout, this, &PlaybackConnection::reconnect);
    connect(qApp, &QCoreApplication::aboutToQuit, this, &PlaybackConnection::stopRecovery);
#endif
    connect(&m_socket, &QLocalSocket::readyRead, this, &PlaybackConnection::readMessages);
    connect(&m_socket, &QLocalSocket::disconnected, this, [this] {
        m_error = QStringLiteral("后台播放服务已断开，请重新打开应用");
#ifdef Q_OS_WIN
        if (!m_serviceArguments.isEmpty()) {
            if (!m_recovering && m_connectedTime.hasExpired(30000)) {
                m_restartCount = 0;
            }
            m_recovering = true;
            m_launchWait.invalidate();
            m_reconnectTimer.start(250);
            m_error = QStringLiteral("后台播放服务已断开，正在重新连接…");
        }
#endif
        failPending(m_error);
        emit disconnected();
    });
}

PlaybackConnection::~PlaybackConnection() {
    m_socket.disconnect(this);
    m_socket.abort();
}

QString PlaybackConnection::endpoint() {
    const auto scope = AppStorage::dataDirectory().toUtf8();
    const auto name =
        "rhine-playback-" +
        QString::fromLatin1(QCryptographicHash::hash(scope, QCryptographicHash::Sha256).toHex().left(24));
#ifdef Q_OS_WIN
    return name;
#else
    // 使用短的绝对套接字路径，避免各进程 TMPDIR 不同或超过 Unix 路径长度限制。
    return "/tmp/" + name;
#endif
}

QString PlaybackConnection::serviceExecutable() {
    const auto directory = QCoreApplication::applicationDirPath();
#ifdef Q_OS_MACOS
    return QDir(directory).absoluteFilePath(
        "../Helpers/RhinePlaybackService.app/Contents/MacOS/RhinePlaybackService");
#elif defined(Q_OS_WIN)
    return directory + "/RhinePlaybackService.exe";
#else
    return directory + "/RhinePlaybackService";
#endif
}

bool PlaybackConnection::connectToService(const QString &endpoint, int timeoutMs) {
    m_socket.abort();
    m_buffer.clear();
    m_socket.connectToServer(endpoint);
    if (!m_socket.waitForConnected(timeoutMs)) {
        m_error = m_socket.errorString();
        return false;
    }
    m_error.clear();
    return true;
}

#ifdef Q_OS_WIN
bool PlaybackConnection::isConnected() const {
    if (m_recovering) {
        return false;
    }
    return m_socket.state() == QLocalSocket::ConnectedState;
}

void PlaybackConnection::enableRecovery(const QString &root, QJsonObject attachArguments,
                                        const QString &offlineDirectory) {
    attachArguments.remove("pluginPackages");
    m_attachArguments = std::move(attachArguments);
    m_serviceArguments = {"--resources", root, "--gui", QCoreApplication::applicationFilePath(),
                          "--recover-interface"};
    if (!offlineDirectory.isEmpty()) {
        m_serviceArguments << "--offline-test" << offlineDirectory;
    }
    m_connectedTime.start();
}

void PlaybackConnection::markInterfaceReady() {
    m_interfaceReady = true;
    if (isConnected()) {
        request("interface.ready", {}, [](QJsonObject, QString) {});
    }
}

void PlaybackConnection::stopRecovery() {
    m_serviceArguments.clear();
    m_reconnectTimer.stop();
    m_recovering = false;
}

void PlaybackConnection::reconnect() {
    if (!connectToService(endpoint(), 40)) {
        if (m_launchWait.isValid() && !m_launchWait.hasExpired(ServiceStartupTimeoutMs)) {
            m_reconnectTimer.start(150);
            return;
        }
        // 快速反复崩溃时停止重启。长期稳定工作后再断开可重新尝试。
        if (m_restartCount >= 3) {
            stopRecovery();
            m_error = QStringLiteral("后台播放服务恢复失败，请重新打开应用");
            emit disconnected();
            return;
        }
        ++m_restartCount;
        if (QProcess::startDetached(serviceExecutable(), m_serviceArguments)) {
            m_launchWait.start();
            m_reconnectTimer.start(150);
        } else {
            m_launchWait.invalidate();
            m_reconnectTimer.start(500 * m_restartCount);
        }
        return;
    }
    request("hello", {}, [this](QJsonObject hello, QString error) {
        if (m_socket.state() != QLocalSocket::ConnectedState || !m_recovering) {
            return;
        }
        if (!error.isEmpty() || !compatibleService(hello) ||
            hello["offlineTest"].toBool() != m_serviceArguments.contains("--offline-test")) {
            stopRecovery();
            m_socket.abort();
            return;
        }
        request("attach", m_attachArguments, [this](QJsonObject attached, QString error) {
            if (m_socket.state() != QLocalSocket::ConnectedState || !m_recovering) {
                return;
            }
            if (!error.isEmpty()) {
                stopRecovery();
                m_socket.abort();
                return;
            }
            if (attached["existing"].toBool()) {
                stopRecovery();
                emit quitRequested();
                return;
            }
            m_connectedTime.restart();
            m_recovering = false;
            if (m_interfaceReady) {
                markInterfaceReady();
            }
            emit snapshotChanged();
        });
    });
}
#endif

void PlaybackConnection::request(const QString &method, QJsonObject arguments, Reply reply) {
    if (m_socket.state() != QLocalSocket::ConnectedState) {
        reply({}, QStringLiteral("后台播放服务未连接"));
        return;
    }
    const auto id = QString::number(++m_serial);
    m_pending.insert(id, std::move(reply));
    const QJsonObject message{{"id", id}, {"method", method}, {"arguments", arguments}};
    m_socket.write(QJsonDocument(message).toJson(QJsonDocument::Compact) + '\n');
    m_socket.flush();
    // 在线请求的排队、限流和超时继续由 Host 负责，IPC 不能把排队时间算入网络期限。
    if (method != "host.request") {
        QTimer::singleShot(30000, this, [this, id] {
            if (m_pending.contains(id)) {
                m_pending.take(id)({}, QStringLiteral("后台播放服务请求超时"));
            }
        });
    }
}

/** 同步操作仅用于本地状态与命令确认；在线请求使用异步通道，不阻塞 GUI 等待网络。 */
QJsonObject PlaybackConnection::call(const QString &method, QJsonObject arguments, int timeoutMs) {
    struct Result {
        bool done = false;
        QJsonObject value;
        QString error;
    };
    auto result = std::make_shared<Result>();
    request(method, arguments, [result](QJsonObject value, QString error) {
        result->done = true;
        result->value = value;
        result->error = error;
    });
    QElapsedTimer elapsed;
    elapsed.start();
    while (!result->done && elapsed.elapsed() < timeoutMs &&
           m_socket.state() == QLocalSocket::ConnectedState) {
        if (m_socket.bytesAvailable() > 0 || m_socket.waitForReadyRead(timeoutMs - int(elapsed.elapsed()))) {
            readMessages();
        }
    }
    if (!result->done) {
        m_error = QStringLiteral("后台播放服务响应超时");
    } else {
        m_error = result->error;
    }
    return result->value;
}

/** 合并有序快照；通知排队交给 GUI，避免同步命令等待期间重入正在构造的业务对象。 */
void PlaybackConnection::readMessages() {
    m_buffer += m_socket.readAll();
    if (m_buffer.size() > 64 * 1024 * 1024) {
        m_socket.abort();
        return;
    }
    static const bool traceArchive = qEnvironmentVariableIntValue("RHINE_ARCHIVE_LOAD_TRACE") == 1;
    qsizetype end;
    while ((end = m_buffer.indexOf('\n')) >= 0) {
        QElapsedTimer parseClock;
        if (traceArchive && end >= 32 * 1024) {
            parseClock.start();
        }
        const auto message = QJsonDocument::fromJson(m_buffer.left(end)).object();
        m_buffer.remove(0, end + 1);
        if (parseClock.isValid()) {
            qInfo("archive_playlist_probe event=ipc epoch=%lld request=0 bytes=%lld elapsed_us=%lld",
                  QDateTime::currentMSecsSinceEpoch(), static_cast<long long>(end), parseClock.nsecsElapsed() / 1000);
        }
        if (message.contains("snapshot")) {
            m_snapshot = message["snapshot"].toObject();
            emit snapshotChanged();
        }
        if (message.contains("patch")) {
            const auto patch = message["patch"].toObject();
            for (auto it = patch.begin(); it != patch.end(); ++it) {
                m_snapshot[it.key()] = it.value();
            }
            emit snapshotChanged();
        }
        if (message["event"] == "activate") {
            emit activateRequested();
        } else if (message["event"] == "interface.openPluginPackage") {
            const auto path = message["path"].toString();
            if (PluginOpenRequest::isPackagePath(path)) {
                emit pluginPackageOpened(path);
            }
        } else if (message["event"] == "quit") {
#ifdef Q_OS_WIN
            stopRecovery();
#endif
            emit quitRequested();
        } else if (message["event"] == "storage.invalidated") {
            emit storageInvalidated();
#ifdef Q_OS_LINUX
        } else if (message["event"] == "restart") {
            emit restartRequested();
#endif
        } else if (message["event"] == "plugin-runtime-failed") {
            emit pluginRuntimeFailed(message["provider"].toString(), message["reason"].toString());
        } else if (message["event"] == "diagnostic") {
            emit diagnosticEvent(message["name"].toString(), message["values"].toObject());
        } else if (message["event"] == "spectrum" && message["levels"].isArray() &&
                   message["levels"].toArray().size() == 40) {
            emit spectrumChanged(message["levels"].toArray());
        }
        const auto id = message["id"].toString();
        if (m_pending.contains(id)) {
            m_pending.take(id)(message["result"].toObject(), message["error"].toString());
        }
    }
}

void PlaybackConnection::failPending(const QString &message) {
    const auto pending = std::exchange(m_pending, {});
    for (const auto &reply : pending) {
        reply({}, message);
    }
}

const QJsonObject &PlaybackConnection::snapshot() const {
    return m_snapshot;
}

QString PlaybackConnection::error() const {
    return m_error;
}
