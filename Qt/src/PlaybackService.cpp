#include <QtGlobal>
#include "PlaybackService.h"
#if RHINE_SENTRY
#include "SentryTelemetry.h"
#endif
#include "PluginOpenRequest.h"
#include "ProviderRegistry.h"
#include "AppStorage.h"
#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QSaveFile>
#include <QFileInfo>
#include <condition_variable>
#include <memory>
#include <mutex>
#include <thread>
#include <utility>

namespace {
#ifdef Q_OS_LINUX
constexpr int InterfaceReadyGraceMs = 3000;
#endif

InterfaceLaunch interfaceLaunch(const QString &root, const QString &executable, bool offline) {
    InterfaceLaunch launch;
    launch.executable = executable;
    launch.environment = QProcessEnvironment::systemEnvironment();
    launch.environment.insert("RHINE_RESOURCES", root);
    if (offline) {
        launch.arguments = {"--playback-gui-test", QFileInfo(AppStorage::dataDirectory()).absolutePath()};
        if (launch.environment.value("QT_QPA_PLATFORM") == "offscreen") {
            launch.environment.insert("QT_QUICK_BACKEND", "software");
        }
    }
    return launch;
}
}

/**
 * 会话快照的后台写入器。
 * 主线程只交出共享的 JSON 值；序列化与磁盘 I/O 全部在当前线程之外完成，
 * 避免 QSaveFile 的建文件/写入/改名阻塞音频泵和解码回调。
 * 只保留最新一份快照，落盘跟不上时丢弃过期状态而不是堆积任务。
 * 析构会等待线程把已提交的快照写完，最后一次播放进度不会丢。
 */
class PlaybackService::SessionWriter {
  public:
    explicit SessionWriter(QString path) : m_path(std::move(path)) {
        m_thread = std::thread([this] { run(); });
    }

    ~SessionWriter() {
        {
            std::lock_guard<std::mutex> lock(m_mutex);
            m_stopping = true;
        }
        m_ready.notify_all();
        if (m_thread.joinable()) {
            m_thread.join();
        }
    }

    void submit(QJsonObject state) {
        {
            std::lock_guard<std::mutex> lock(m_mutex);
            m_pending = std::move(state);
            m_hasPending = true;
        }
        m_ready.notify_one();
    }

    /** 等到已提交的快照确实写完；退出前调用，保证最后一次状态落盘。 */
    void flush() {
        std::unique_lock<std::mutex> lock(m_mutex);
        m_idle.wait(lock, [this] { return !m_hasPending && !m_writing; });
    }

  private:
    void run() {
        for (;;) {
            QJsonObject state;
            {
                std::unique_lock<std::mutex> lock(m_mutex);
                m_ready.wait(lock, [this] { return m_hasPending || m_stopping; });
                if (m_stopping && !m_hasPending) {
                    return;
                }
                state = std::move(m_pending);
                m_pending = {};
                m_hasPending = false;
                m_writing = true;
            }
            write(state);
            {
                std::lock_guard<std::mutex> lock(m_mutex);
                m_writing = false;
            }
            m_idle.notify_all();
        }
    }

    void write(const QJsonObject &state) {
        const auto bytes = QJsonDocument(state).toJson(QJsonDocument::Compact);
        if (bytes.size() > 64 * 1024 * 1024) {
            return;
        }
        QSaveFile file(m_path);
        if (file.open(QIODevice::WriteOnly) && file.write(bytes) == bytes.size()) {
            file.commit();
        }
    }

    QString m_path;
    std::thread m_thread;
    std::mutex m_mutex;
    std::condition_variable m_ready;
    std::condition_variable m_idle;
    QJsonObject m_pending;
    bool m_hasPending = false;
    bool m_writing = false;
    bool m_stopping = false;
};

/**
 * 建立没有渲染依赖的播放循环；
 * 自动切歌、恢复和系统媒体键始终由服务驱动。
 */
PlaybackService::PlaybackService(QString root, QString guiExecutable, bool offline, QObject *parent)
    : QObject(parent), m_host(root, offline, nullptr, true), m_api(&m_host), m_player(&m_host, &m_api),
      m_downloads(&m_host),
      m_interfaceSession(interfaceLaunch(root, guiExecutable, offline)) {
#if RHINE_SENTRY
    connect(&m_host, &Host::preferenceChanged, this, [](const QString &key, const QString &value) {
        if (key == QLatin1String(RhineSentry::ConsentKey) &&
            value == QLatin1String(RhineSentry::DisabledPreference)) {
            RhineSentry::revoke();
        }
    });
#endif
    m_player.registerStorageOperations(m_storage);
    connect(&m_interfaceSession, &InterfaceSession::activationRequested, this,
            [this] { send(m_gui, {{"event", "activate"}}); });
    connect(&m_interfaceSession, &InterfaceSession::stateChanged, this, &PlaybackService::publish);
    connect(&m_downloads, &DownloadManager::changed, this, &PlaybackService::publish);
#ifdef Q_OS_LINUX
    m_interfaceReadyDeadline.setSingleShot(true);
    m_interfaceReadyDeadline.setInterval(InterfaceReadyGraceMs);
    connect(&m_interfaceReadyDeadline, &QTimer::timeout, this, [this] {
        if (m_gui && !m_stopping && !m_interfaceSession.state().ready) {
            qInfo().noquote() << "界面就绪超时：重建界面进程";
            restartInterface();
        }
    });
#endif
    auto provider = m_host.preference("provider");
    if (!ProviderRegistry::instance().contains(provider)) {
        provider = ProviderRegistry::instance().defaultId();
    }
    if (provider.isEmpty()) {
        provider = ProviderRegistry::instance().fallbackId();
    }
    if (provider.isEmpty()) {
        provider = "siren";
    }
    m_api.provider = provider;
    m_host.setProvider(provider);
    m_player.refreshQualityPreference();
    connect(&m_host, &Host::playbackDiagnostic, this, [this](QString event, QJsonObject values) {
        for (auto socket : m_clients.keys()) {
            send(socket, {{"event", "diagnostic"}, {"name", event}, {"values", values}});
        }
    });
    connect(&m_host, &Host::audioSpectrumChanged, this, [this](QJsonArray levels) {
        if (m_gui) {
            send(m_gui, {{"event", "spectrum"}, {"levels", levels}});
        }
    });
    connect(&m_player, &MusicPlayer::trackSelected, this, [this](QJsonObject track) {
        ++m_selectionSerial;
        m_selectedTrack = track;
    });
    connect(&m_host, &Host::pluginRuntimeFailed, this, [this](QString provider, QString reason) {
        if (m_gui) {
            send(m_gui, {{"event", "plugin-runtime-failed"}, {"provider", provider}, {"reason", reason}});
        }
    });
    connect(&m_host, &Host::mediaAction, this, [this](QString action) {
        if (action == "resume" || action == "pause") {
            m_player.setPaused(action == "pause");
        } else if (action == "toggle") {
            m_player.toggle();
        } else if (action == "prev" || action == "previous" || action == "next") {
            m_player.next(action == "next" ? 1 : -1);
        }
#ifdef Q_OS_WIN
        saveSession();
#endif
        publish();
    });
    connect(&m_server, &QLocalServer::newConnection, this, [this] {
        while (m_server.hasPendingConnections()) {
            auto socket = m_server.nextPendingConnection();
            m_clients.insert(socket, {});
            connect(socket, &QLocalSocket::readyRead, this, [this, socket] { read(socket); });
            connect(socket, &QLocalSocket::disconnected, this, [this, socket] {
                const bool guiDisconnected = m_gui == socket;
#ifdef Q_OS_LINUX
                // 等待就绪期间旧界面若直接断开，也要接续另一个启动请求。
                const bool restarting =
                    guiDisconnected && (m_restartingInterface || m_interfaceReadyDeadline.isActive());
#endif
                if (guiDisconnected) {
                    m_gui.clear();
#ifdef Q_OS_LINUX
                    m_guiBackend.clear();
                    m_interfaceReadyDeadline.stop();
#endif
                    m_interfaceSession.detach();
                }
#ifdef Q_OS_LINUX
                if (restarting) {
                    // 旧界面可能由服务拉起，等它真正退出后才能复用进程对象。
                    m_interfaceSession.restart();
                }
#endif
                m_clients.remove(socket);
                socket->deleteLater();
#ifdef Q_OS_LINUX
                if (guiDisconnected && !restarting) {
#else
                if (guiDisconnected) {
#endif
                    // 服务生命周期与界面绑定：界面正常退出或崩溃都立即停止播放并结束服务。
                    QTimer::singleShot(0, this, &PlaybackService::shutdown);
                    return;
                }
                // 其他客户端断开后清理浏览缓存；播放地址、队列和账号继续有效。
                if (m_clients.isEmpty()) {
                    m_host.trimMemory({});
                    m_host.enablePlaybackDiagnostics(false);
                }
            });
        }
    });
    m_clock.start();
    m_poll.setInterval(250);
    connect(&m_poll, &QTimer::timeout, this, [this] {
        m_player.tick(m_clock.elapsed() / 1000.0, true);
        publish();
    });
    m_poll.start();
    m_sessionWriter = std::make_unique<SessionWriter>(AppStorage::dataDirectory() + "/playback-session.json");
    m_save.setInterval(5000);
    connect(&m_save, &QTimer::timeout, this, &PlaybackService::saveSession);
    m_save.start();
#ifdef Q_OS_WIN
    m_seekSave.setSingleShot(true);
    m_seekSave.setInterval(250);
    connect(&m_seekSave, &QTimer::timeout, this, &PlaybackService::saveSession);
#endif
    bool valid = false;
    const auto volume = m_host.preference("volume").toDouble(&valid);
    m_player.volume(valid ? volume : 0.7);
    restoreSession();
}

/** 套接字先于客户端表断开信号，防止成员析构期间回调访问已经释放的状态。 */
PlaybackService::~PlaybackService() {
    m_interfaceSession.stop();
    m_interfaceSession.disconnect(this);
    m_server.disconnect(this);
    m_host.disconnect(this);
    for (auto socket : m_clients.keys()) {
        socket->disconnect(this);
        socket->abort();
    }
    m_clients.clear();
    m_server.close();
}

bool PlaybackService::listen(const QString &endpoint) {
    m_server.setSocketOptions(QLocalServer::UserAccessOption);
    // 调用者先取得用户数据目录的进程锁，才允许清除崩溃留下的套接字。
    QLocalServer::removeServer(endpoint);
    return m_server.listen(endpoint);
}

#ifdef Q_OS_WIN
void PlaybackService::expectInterface() {
    m_interfaceDeadline.setSingleShot(true);
    connect(&m_interfaceDeadline, &QTimer::timeout, this, &PlaybackService::shutdown);
    m_interfaceDeadline.start(12000);
}
#endif

void PlaybackService::send(QLocalSocket *socket, const QJsonObject &message) {
    if (!socket || socket->state() != QLocalSocket::ConnectedState) {
        return;
    }
    if (socket->bytesToWrite() > 64 * 1024 * 1024) {
        socket->abort();
        return;
    }
    socket->write(QJsonDocument(message).toJson(QJsonDocument::Compact) + '\n');
    socket->flush();
}

bool PlaybackService::queuePluginPackages(const QJsonValue &value, QString &error) {
    if (value.isUndefined()) {
        return true;
    }
    const auto paths = value.toArray();
    if (!value.isArray() || paths.size() > PluginOpenRequest::MaxPendingFiles) {
        error = QStringLiteral("插件包打开请求无效或数量过多");
        return false;
    }
    auto pending = m_pendingPluginPackages;
    for (const auto &entry : paths) {
        const auto path = entry.toString();
        if (!PluginOpenRequest::isPackagePath(path)) {
            error = QStringLiteral("插件包路径无效");
            return false;
        }
        if (!pending.contains(path)) {
            pending.append(path);
        }
    }
    if (pending.size() > PluginOpenRequest::MaxPendingFiles) {
        error = QStringLiteral("待打开的插件包过多，请稍后重试");
        return false;
    }
    m_pendingPluginPackages = pending;
    return true;
}

/** 保留等待窗口就绪的请求，Linux 重建界面时继续由服务持有。 */
void PlaybackService::deliverPluginPackages() {
    if (!m_gui || !m_interfaceSession.state().ready) {
        return;
    }
#ifdef Q_OS_LINUX
    if (m_restartingInterface) {
        return;
    }
#endif
    for (const auto &path : std::exchange(m_pendingPluginPackages, {})) {
        send(m_gui, {{"event", "interface.openPluginPackage"}, {"path", path}});
    }
}

#ifdef Q_OS_LINUX
void PlaybackService::restartInterface() {
    m_interfaceReadyDeadline.stop();
    m_restartingInterface = true;
    send(m_gui, {{"event", "restart"}});
}
#endif

void PlaybackService::read(QLocalSocket *socket) {
    m_clients[socket].buffer += socket->readAll();
    if (m_clients[socket].buffer.size() > 64 * 1024 * 1024) {
        socket->abort();
        return;
    }
    // 分发可能同步断开客户端，不能跨分发保存哈希表内元素的引用。
    while (m_clients.contains(socket)) {
        auto &buffer = m_clients[socket].buffer;
        const auto end = buffer.indexOf('\n');
        if (end < 0) {
            break;
        }
        const auto request = QJsonDocument::fromJson(buffer.left(end)).object();
        buffer.remove(0, end + 1);
        dispatch(socket, request);
    }
}

/** 每个客户端只收到变化字段；无人连接时不组装队列、歌词或诊断快照。 */
void PlaybackService::publish() {
    if (m_clients.isEmpty()) {
        return;
    }
    auto snapshot = m_player.playbackSnapshot();
    snapshot["provider"] = m_api.provider;
    snapshot["accountEpoch"] = m_host.epoch;
    snapshot["selectionSerial"] = m_selectionSerial;
    snapshot["selectedTrack"] = m_selectedTrack;
    snapshot["downloads"] = m_downloads.snapshot();
    snapshot["servicePid"] = double(QCoreApplication::applicationPid());
    const auto &interface = m_interfaceSession.state();
    snapshot["interfaceConnected"] = interface.connected;
    snapshot["interfaceWanted"] = interface.wanted;
    snapshot["interfacePid"] = double(interface.processId);
    snapshot["interfaceReady"] = interface.ready;
    QJsonObject credentialState;
    for (const auto &id : ProviderRegistry::instance().ids()) {
        credentialState.insert(id, m_host.hasCredential(id));
    }
    snapshot["credentials"] = credentialState;
    snapshot["diagnostics"] = m_host.playbackSnapshot();
    const auto clients = m_clients.keys();
    for (auto socket : clients) {
        if (!m_clients.contains(socket)) {
            continue;
        }
        const auto previous = m_clients.value(socket).previous;
        if (previous.isEmpty()) {
            send(socket, {{"snapshot", snapshot}});
        } else {
            QJsonObject patch;
            for (auto field = snapshot.begin(); field != snapshot.end(); ++field) {
                if (previous[field.key()] != field.value()) {
                    patch[field.key()] = field.value();
                }
            }
            if (!patch.isEmpty()) {
                send(socket, {{"patch", patch}});
            }
        }
        if (m_clients.contains(socket)) {
            m_clients[socket].previous = snapshot;
        }
    }
}

/**
 * 分发本地命令；网络响应只交付仍连接的客户端，
 * 后台播放不依赖客户端回调。
 */
void PlaybackService::dispatch(QLocalSocket *socket, const QJsonObject &request) {
    const auto id = request["id"].toString();
    const auto method = request["method"].toString();
    const auto arguments = request["arguments"].toObject();
    QJsonObject result;
    QString error;
    if (method == "hello") {
        result = {{"protocol", PlaybackConnection::ProtocolVersion},
                  {"version", QCoreApplication::applicationVersion()},
                  {"offlineTest", m_host.offline}};
    } else if (method == "attach") {
        if (!queuePluginPackages(arguments["pluginPackages"], error)) {
            send(socket, {{"id", id}, {"result", result}, {"error", error}});
            return;
        }
#ifdef Q_OS_LINUX
        // 图形后端只在进程启动时生效，所以"切换后端后重新打开应用"必须换掉界面进程：
        // 只激活旧窗口等于让设置静默失效，用户看到的后端会永远停在第一次启动的那个。
        const auto backend = arguments["backend"].toString();
#endif
        if (m_gui && m_gui != socket) {
#ifdef Q_OS_LINUX
            result["existing"] = true;
            if (m_restartingInterface) {
                result["restarted"] = true;
            } else if (!m_host.offline && !backend.isEmpty() && !m_guiBackend.isEmpty() &&
                       backend != m_guiBackend) {
                qInfo().noquote() << "图形后端" << m_guiBackend << "->" << backend << "：重建界面进程";
                m_interfaceSession.overrideBackend(backend);
                restartInterface();
                result["restarted"] = true;
            } else {
                if (!m_interfaceSession.state().ready && !m_interfaceReadyDeadline.isActive()) {
                    m_interfaceReadyDeadline.start();
                }
                // 旧界面及时就绪时正常激活，并把待处理的插件包交给它。
                m_interfaceSession.show();
            }
#else
            m_interfaceSession.show();
            result["existing"] = true;
#endif
        } else {
            m_gui = socket;
#ifdef Q_OS_WIN
            m_interfaceDeadline.stop();
#endif
#ifdef Q_OS_LINUX
            m_guiBackend = backend;
            m_interfaceReadyDeadline.stop();
            m_restartingInterface = false;
#endif
            m_interfaceSession.attach(arguments["pid"].toInteger());
            result["existing"] = false;
        }
        deliverPluginPackages();
    } else if (method == "interface.ready" && m_gui == socket) {
#ifdef Q_OS_LINUX
        m_interfaceReadyDeadline.stop();
        // restart 一旦发出，旧进程已经安排退出，不能再把它标为可用。
        if (!m_restartingInterface) {
#endif
            m_interfaceSession.ready();
            deliverPluginPackages();
#ifdef Q_OS_LINUX
        }
#endif
    } else if (method == "quit") {
        QTimer::singleShot(0, this, &PlaybackService::shutdown);
    } else if (method == "show") {
        showInterface();
    } else if (method == "storage.clearCaches" || method == "storage.stats") {
        QPointer<QLocalSocket> target(socket);
        const auto complete = [this, target, id](QJsonArray items) {
            if (target) {
                send(target, {{"id", id}, {"result", QJsonObject{{"items", items}}}});
            }
        };
        if (method == "storage.stats") {
            m_storage.stats(complete);
        } else {
            for (auto client : m_clients.keys()) {
                if (client != socket) {
                    send(client, {{"event", "storage.invalidated"}});
                }
            }
            m_storage.clearCaches(complete);
        }
        return;
    } else if (method == "storage.clearHistory") {
        const auto failure = m_host.writeStoragePreference("search-history", "[]");
        result["items"] = QJsonArray{
            StorageCoordinator::result("search-history", failure.isEmpty() ? "cleared" : "failed", failure),
            m_player.clearPlayHistory()};
    } else if (method == "audioCache.list") {
        result = m_host.audioCacheList();
    } else if (method == "audioCache.delete") {
        QStringList keys;
        for (const auto &value : arguments["keys"].toArray()) {
            const auto key = value.toString();
            if (!key.isEmpty()) {
                keys.append(key);
            }
        }
        result = m_host.audioCacheDelete(keys);
    } else if (method == "audioCache.clear") {
        result = m_host.audioCacheClear();
    } else if (method == "audioCache.setLimit") {
        result = m_host.audioCacheSetLimit(arguments["limitMiB"].toInteger(AudioCacheStore::DefaultLimitMiB));
    } else if (method == "download.start") {
        const auto batch = m_downloads.start(arguments["tracks"].toArray(),
                                             arguments["outputDirectory"].toString(),
                                             arguments["quality"].toString("auto"),
                                             arguments["format"].toString("source"),
                                             arguments["includeLyrics"].toBool(true));
        result["batch"] = batch;
    } else if (method == "download.cancel") {
        m_downloads.cancel(arguments["id"].toString());
    } else if (method == "host.request") {
        QPointer<QLocalSocket> target(socket);
        m_host.requestJson(arguments["route"].toString(), arguments["values"].toObject(),
                           [this, target, id](QJsonObject response, QString error) {
                               if (target) {
                                   send(target, {{"id", id}, {"result", response}, {"error", error}});
                               }
                           });
        return;
    } else if (method.startsWith("host.")) {
        bool known = true;
        result = hostCommand(method.mid(5), arguments, known);
        if (!known) {
            error = QStringLiteral("未知后台服务命令");
        }
    } else if (method.startsWith("player.")) {
        if (!playerCommand(method.mid(7), arguments)) {
            error = QStringLiteral("未知播放命令");
        }
#ifdef Q_OS_WIN
        else if (method == "player.seek") {
            m_seekSave.start();
        } else if (method != "player.volume") {
            saveSession();
        }
#endif
    } else if (method.startsWith("lyrics.")) {
        if (!lyricsCommand(method.mid(7), arguments)) {
            error = QStringLiteral("未知歌词命令");
        }
    } else {
        error = QStringLiteral("未知后台服务命令");
    }
    m_player.tick(m_clock.elapsed() / 1000.0, true);
    publish();
    send(socket, {{"id", id}, {"result", result}, {"error", error}});
}

QJsonObject PlaybackService::hostCommand(const QString &method, const QJsonObject &arguments, bool &known) {
    QJsonObject result;
    if (method == "preference") {
        const auto key = arguments["key"].toString();
        result["value"] = m_host.offline && key == "provider" ? m_api.provider : m_host.preference(key);
    } else if (method == "setPreference") {
        m_host.setPreference(arguments["key"].toString(), arguments["value"].toString());
#if RHINE_SENTRY
    } else if (method == "stopSentry") {
        RhineSentry::revoke();
#endif
    } else if (method == "hasCredential") {
        result["value"] = m_host.hasCredential(arguments["provider"].toString());
    } else if (method == "saveCredential") {
        result["value"] = m_host.saveCredential();
    } else if (method == "acceptCookies") {
        m_host.acceptCookies(arguments["json"].toString(), arguments["epoch"].toInt(),
                             arguments["credentialKey"].toString(), arguments["provider"].toString());
    } else if (method == "bumpEpoch") {
        m_host.bumpEpoch();
    } else if (method == "pluginCatalog") {
        result = m_host.pluginCatalog();
    } else if (method == "reloadPlugins") {
        m_host.reloadPlugins();
        result = m_host.pluginCatalog();
    } else if (method == "logout") {
        m_player.stop();
        m_player.clearHistory();
        m_host.logout();
    } else if (method == "setProvider") {
        const auto provider = arguments["provider"].toString();
        if (ProviderRegistry::instance().contains(provider) && m_api.provider != provider) {
            m_player.stop();
            m_host.setProvider(provider);
            m_api.provider = provider;
            m_player.refreshQualityPreference();
        }
    } else if (method == "setProviderVariant" || method == "setEdition") {
        m_host.setProviderVariant(arguments["variant"].toString(arguments["edition"].toString()));
    } else if (method == "mediaControl") {
        m_host.mediaControl(arguments["action"].toString(), arguments["value"].toDouble());
    } else if (method == "mediaLoad") {
        result["value"] = m_host.mediaLoad(arguments["url"].toString(), arguments["alternative"].toBool(),
                                           arguments["position"].toDouble(), arguments["paused"].toBool());
    } else if (method == "invalidateMetadata") {
        m_host.invalidateMetadata();
    } else if (method == "clearCache") {
        m_host.clearCache();
    } else if (method == "diagnostics") {
        m_host.enablePlaybackDiagnostics(arguments["enabled"].toBool());
    } else {
        known = false;
    }
    return result;
}

bool PlaybackService::playerCommand(const QString &method, const QJsonObject &arguments) {
    if (method == "play") {
        const auto collection = arguments["collection"].toObject();
        m_player.play(
            arguments["track"].toObject(),
            arguments.contains("source") ? std::optional(arguments["source"].toArray()) : std::nullopt,
            arguments.contains("index") ? std::optional(arguments["index"].toInt()) : std::nullopt,
            arguments["preview"].toBool(),
            arguments.contains("resume") ? std::optional(arguments["resume"].toObject()) : std::nullopt,
            collection.isEmpty()
                ? std::nullopt
                : std::optional(MusicPlayer::CollectionSource{collection["key"].toString(),
                                                               collection["ids"].toArray(),
                                                               collection["restart"].toBool()}));
    } else if (method == "enqueue") {
        m_player.enqueue(arguments["track"].toObject(), arguments["next"].toBool());
    } else if (method == "loadQueue") {
        m_player.loadQueue(arguments["ids"].toArray(), arguments["known"].toArray());
    } else if (method == "toggle") {
        m_player.toggle();
    } else if (method == "pause") {
        m_player.setPaused(arguments["paused"].toBool());
    } else if (method == "seek") {
        m_player.seek(arguments["value"].toDouble());
    } else if (method == "volume") {
        m_player.volume(arguments["value"].toDouble());
    } else if (method == "next") {
        m_player.next(arguments["direction"].toInt(1), arguments["ended"].toBool());
    } else if (method == "remove") {
        m_player.remove(arguments["index"].toInt(-1));
    } else if (method == "clear") {
        m_player.clearUpcoming();
    } else if (method == "stop") {
        m_player.stop();
    } else if (method == "quality") {
        m_player.setQuality(arguments["value"].toString());
    } else if (method == "mode") {
        m_player.setMode(arguments["value"].toString());
    } else if (method == "alternative") {
        m_player.setAlternative(arguments["enabled"].toBool());
    } else if (method == "clearHistory") {
        m_player.clearHistory();
    } else {
        return false;
    }
    return true;
}

bool PlaybackService::lyricsCommand(const QString &method, const QJsonObject &arguments) {
    auto &lyrics = m_player.lyrics;
    if (method == "load") {
        lyrics.load(arguments["track"].toObject(), arguments["retry"].toBool());
    } else if (method == "source") {
        lyrics.selectLocalSource(arguments["track"].toObject(), arguments["source"].toString());
    } else if (method == "offset") {
        lyrics.adjustOffset(arguments["value"].toDouble());
    } else if (method == "reset") {
        lyrics.resetOffset();
    } else if (method == "global") {
        lyrics.applyGlobalOffset();
    } else if (method == "clear") {
        lyrics.clear();
    } else {
        return false;
    }
    return true;
}

void PlaybackService::showInterface() {
    m_interfaceSession.show();
}

void PlaybackService::restoreSession() {
    if (m_host.offline) {
        return;
    }
    QFile file(AppStorage::dataDirectory() + "/playback-session.json");
    bool legacy = false;
    if (!file.exists()) {
        file.setFileName(AppStorage::dataDirectory() + "/session.json");
        legacy = true;
    }
    if (file.open(QIODevice::ReadOnly) && file.size() <= 64 * 1024 * 1024) {
        auto saved = QJsonDocument::fromJson(file.readAll()).object();
        if (legacy) {
            saved = saved["player"].toObject();
        }
        m_player.restoreSessionState(saved);
    }
}

void PlaybackService::saveSession() {
#ifdef Q_OS_WIN
    m_seekSave.stop();
#endif
    if (m_host.offline) {
        return;
    }
    // 主线程只读取播放状态并交出快照；序列化与写盘由 SessionWriter 完成。
    m_sessionWriter->submit(m_player.sessionState());
}

/** 显式退出才停止播放；普通窗口关闭或 IPC 断开不会进入此路径。 */
void PlaybackService::shutdown() {
    if (m_stopping) {
        return;
    }
    m_stopping = true;
    m_poll.stop();
    m_save.stop();
    m_interfaceSession.stop();
    // 先提交最终状态再等后台写完，退出时不会丢掉最后一次进度。
    saveSession();
    m_sessionWriter->flush();
    for (auto socket : m_clients.keys()) {
        send(socket, {{"event", "quit"}});
        if (socket->state() == QLocalSocket::ConnectedState && socket->bytesToWrite() > 0) {
            socket->waitForBytesWritten(100);
        }
    }
    m_host.shutdown();
    QCoreApplication::quit();
}
