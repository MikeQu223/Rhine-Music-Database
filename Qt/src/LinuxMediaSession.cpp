#include "LinuxMediaSession.h"
#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QFile>
#include <QUrl>
#include <QtDebug>

namespace {
// MPRIS 规范固定了这个对象路径与接口名，桌面面板、playerctl 都按它们查找播放器。
constexpr auto playerPath = "/org/mpris/MediaPlayer2";
constexpr auto playerInterface = "org.mpris.MediaPlayer2.Player";
constexpr auto propertiesInterface = "org.freedesktop.DBus.Properties";
// 与打包脚本写出的 rhine-music-database.desktop 同名，桌面环境据此关联播放器与窗口。
constexpr auto serviceName = "org.mpris.MediaPlayer2.rhine-music-database";

// 没有会话总线时不要调用 QDBusConnection::sessionBus()：它会尝试 autolaunch 并打印一堆
// 与播放无关的警告。先看环境变量与 XDG 运行时目录，绝大多数桌面环境两者都齐。
bool sessionBusReachable() {
    if (!qEnvironmentVariableIsEmpty("DBUS_SESSION_BUS_ADDRESS")) {
        return true;
    }
    const auto runtime = qgetenv("XDG_RUNTIME_DIR");
    return !runtime.isEmpty() && QFile::exists(QString::fromLocal8Bit(runtime) + QStringLiteral("/bus"));
}

// 曲目 id 只用十六进制，保证拼出的对象路径合法（路径元素不能以数字开头）。
QString trackPath(const QString &title, const QString &artist, const QString &album) {
    auto digest = QCryptographicHash::hash((title + QChar(0x1f) + artist + QChar(0x1f) + album).toUtf8(),
                                           QCryptographicHash::Sha1)
                      .toHex()
                      .left(16);
    return QStringLiteral("/org/rhine/music/track/t") + QString::fromLatin1(digest);
}
}

MprisRootAdaptor::MprisRootAdaptor(LinuxMediaSession *session) : QDBusAbstractAdaptor(session) {
}

QString MprisRootAdaptor::identity() const {
    // 桌面面板显示的是这个名字，和窗口标题保持同一大小写。
    return QStringLiteral("Rhine Music Database");
}

QString MprisRootAdaptor::desktopEntry() const {
    return QStringLiteral("rhine-music-database");
}

QStringList MprisRootAdaptor::supportedUriSchemes() const {
    // 播放队列由界面维护，后台服务不接收外部 URI。
    return {};
}

QStringList MprisRootAdaptor::supportedMimeTypes() const {
    return {QStringLiteral("audio/mpeg"), QStringLiteral("audio/mp4"), QStringLiteral("audio/flac"),
            QStringLiteral("audio/ogg"), QStringLiteral("audio/wav")};
}

void MprisRootAdaptor::Raise() {
}

void MprisRootAdaptor::Quit() {
}

MprisPlayerAdaptor::MprisPlayerAdaptor(LinuxMediaSession *session) : QDBusAbstractAdaptor(session) {
    m_ticker.setInterval(1000);
    connect(&m_ticker, &QTimer::timeout, this, [this] { publishPosition(); });
}

void MprisPlayerAdaptor::setCommands(std::function<void(QString, double)> commands) {
    m_commands = std::move(commands);
}

qlonglong MprisPlayerAdaptor::position() const {
    if (!m_anchor.isValid()) {
        return 0;
    }
    auto milliseconds = m_positionMs + (m_playing ? double(m_anchor.elapsed()) : 0.0);
    if (m_durationMs > 0) {
        milliseconds = qBound(0.0, milliseconds, m_durationMs);
    }
    // MPRIS 的 Position 单位是微秒。
    return qlonglong(milliseconds * 1000.0);
}

void MprisPlayerAdaptor::update(const QString &title, const QString &artist, const QString &album,
                                const QVariantMap &state, const QString &coverPath) {
    const auto duration = state.value("duration").toDouble();
    // 切歌瞬间服务先停旧音频、再解析新地址，这一拍时长还是 0；只要标题还在就仍算有曲目，
    // 否则面板会闪一下“已停止”，playerctl 也会短暂拒绝 pause 之类的命令。
    const bool hasTrack = !title.isEmpty();
    const auto status = !hasTrack               ? QStringLiteral("Stopped")
                        : state.value("playing").toBool() ? QStringLiteral("Playing")
                                                          : QStringLiteral("Paused");
    if (m_status != status) {
        m_status = status;
        announce({{QStringLiteral("PlaybackStatus"), m_status}});
    }

    QVariantMap metadata;
    auto path = QString();
    if (hasTrack) {
        path = trackPath(title, artist, album);
        metadata.insert(QStringLiteral("mpris:trackid"), QVariant::fromValue(QDBusObjectPath(path)));
        if (duration > 0) {
            metadata.insert(QStringLiteral("mpris:length"), qlonglong(qRound64(duration * 1000.0)));
        }
        metadata.insert(QStringLiteral("xesam:title"), title);
        if (!artist.isEmpty()) {
            metadata.insert(QStringLiteral("xesam:artist"), QStringList{artist});
        }
        if (!album.isEmpty()) {
            metadata.insert(QStringLiteral("xesam:album"), album);
        }
        if (!coverPath.isEmpty()) {
            metadata.insert(QStringLiteral("mpris:artUrl"), QUrl::fromLocalFile(coverPath).toString());
        }
    }
    const bool trackChanged = path != m_trackPath;
    if (m_metadata != metadata) {
        m_metadata = metadata;
        m_trackPath = path;
        announce({{QStringLiteral("Metadata"), m_metadata}});
    }

    const double positionMs = state.value("position").toDouble();
    const bool playing = status == QLatin1String("Playing");
    if (!trackChanged && m_playing && playing && m_anchor.isValid() &&
        qAbs(positionMs - (m_positionMs + double(m_anchor.elapsed()))) > 1500.0) {
        // 用户拖动进度或队列跳转：通知客户端位置不连续，而不是让它以为是正常推进。
        emit Seeked(qlonglong(positionMs * 1000.0));
    }
    m_positionMs = positionMs;
    m_durationMs = duration;
    m_anchor.restart();
    m_playing = playing;
    const bool seekable = hasTrack && state.value("seekable").toBool();
    if (m_canSeek != seekable) {
        m_canSeek = seekable;
        announce({{QStringLiteral("CanSeek"), m_canSeek}});
    }
    if (m_playing) {
        if (!m_ticker.isActive()) {
            m_ticker.start();
        }
    } else {
        m_ticker.stop();
        // 暂停或停止时没有 ticker，位置变化（例如拖动后暂停）必须在这里补发。
        announce({{QStringLiteral("Position"), position()}});
    }
    const auto rawVolume = state.value("volume");
    const double volume = qBound(0.0, rawVolume.isValid() ? rawVolume.toDouble() : 1.0, 1.0);
    if (qAbs(volume - m_volume) > 0.001) {
        m_volume = volume;
        announce({{QStringLiteral("Volume"), m_volume}});
    }
}

void MprisPlayerAdaptor::Next() {
    command(QStringLiteral("next"));
}

void MprisPlayerAdaptor::Previous() {
    command(QStringLiteral("prev"));
}

void MprisPlayerAdaptor::Pause() {
    command(QStringLiteral("pause"));
}

void MprisPlayerAdaptor::PlayPause() {
    command(QStringLiteral("toggle"));
}

void MprisPlayerAdaptor::Stop() {
    command(QStringLiteral("pause"));
}

void MprisPlayerAdaptor::Play() {
    command(QStringLiteral("resume"));
}

void MprisPlayerAdaptor::Seek(qlonglong offset) {
    if (!m_commands || !m_canSeek) {
        return;
    }
    // MPRIS 的 Seek 是相对偏移（微秒），Position 是绝对位置。
    seekTo(m_positionMs + double(offset) / 1000.0);
}

void MprisPlayerAdaptor::SetPosition(const QDBusObjectPath &track, qlonglong position) {
    if (!m_commands || !m_canSeek || track.path() != m_trackPath) {
        return;
    }
    seekTo(double(position) / 1000.0);
}

void MprisPlayerAdaptor::OpenUri(const QString &uri) {
    Q_UNUSED(uri)
}

void MprisPlayerAdaptor::command(const QString &action) {
    if (m_commands) {
        m_commands(action, 0.0);
    }
}

void MprisPlayerAdaptor::seekTo(double positionMs) {
    positionMs = m_durationMs > 0 ? qBound(0.0, positionMs, m_durationMs) : qMax(0.0, positionMs);
    m_positionMs = positionMs;
    m_anchor.restart();
    // 先让面板立刻停在目标位置；播放核心成功后下一拍快照会再对齐一次。
    emit Seeked(qlonglong(positionMs * 1000.0));
    m_commands(QStringLiteral("seek"), positionMs);
}

void MprisPlayerAdaptor::announce(const QVariantMap &changed) {
    // QDBusAbstractAdaptor 不会替属性发 PropertiesChanged，必须自己按规范发；
    // 只带变化的那几项，避免每秒把整个 Metadata 重发一遍。
    QDBusMessage signal = QDBusMessage::createSignal(QString::fromLatin1(playerPath),
                                                     QString::fromLatin1(propertiesInterface),
                                                     QStringLiteral("PropertiesChanged"));
    signal << QString::fromLatin1(playerInterface) << changed << QStringList();
    QDBusConnection::sessionBus().send(signal);
}

void MprisPlayerAdaptor::publishPosition() {
    if (m_status == QLatin1String("Stopped")) {
        return;
    }
    announce({{QStringLiteral("Position"), position()}});
}

LinuxMediaSession *LinuxMediaSession::instance() {
    static auto *session = new LinuxMediaSession();
    return session;
}

LinuxMediaSession::LinuxMediaSession() : QObject(nullptr) {
    m_root = new MprisRootAdaptor(this);
    m_player = new MprisPlayerAdaptor(this);
    if (auto *application = QCoreApplication::instance()) {
        connect(application, &QCoreApplication::aboutToQuit, this, &LinuxMediaSession::release);
    }
    if (!sessionBusReachable()) {
        qInfo().noquote() << "MPRIS: 未发现会话总线，跳过媒体控制集成";
        return;
    }
    auto bus = QDBusConnection::sessionBus();
    if (!bus.isConnected()) {
        qInfo().noquote() << "MPRIS: 会话总线连接失败，跳过媒体控制集成";
        return;
    }
    if (!bus.registerObject(QString::fromLatin1(playerPath), this, QDBusConnection::ExportAdaptors)) {
        qInfo().noquote() << "MPRIS: 无法导出媒体播放器对象";
        return;
    }
    if (!bus.registerService(QString::fromLatin1(serviceName))) {
        qInfo().noquote() << "MPRIS: 总线名已被占用，跳过媒体控制集成" << QString::fromLatin1(serviceName);
        bus.unregisterObject(QString::fromLatin1(playerPath));
        return;
    }
    m_registered = true;
}

void LinuxMediaSession::setCommands(std::function<void(QString, double)> commands) {
    m_player->setCommands(std::move(commands));
}

void LinuxMediaSession::update(const QString &title, const QString &artist, const QString &album,
                               const QVariantMap &state, const QString &coverPath) {
    m_player->update(title, artist, album, state, coverPath);
}

void LinuxMediaSession::release() {
    if (!m_registered) {
        return;
    }
    auto bus = QDBusConnection::sessionBus();
    bus.unregisterService(QString::fromLatin1(serviceName));
    bus.unregisterObject(QString::fromLatin1(playerPath));
    m_registered = false;
}
