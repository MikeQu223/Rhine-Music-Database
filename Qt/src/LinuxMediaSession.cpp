#include "LinuxMediaSession.h"

#include <cmath>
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

// mpris:trackid 必须唯一标识当前曲目。Host 上报的 trackId 是播放队列的 "provider:id" 身份，
// 比标题/歌手/专辑三元组可靠（同专辑同名曲目也不会撞），这里只把它编码成合法的对象路径；
// 缺失 id 的曲目（极少数本地条目）才退回元数据摘要。
QString trackPath(const QString &trackId, const QString &title, const QString &artist,
                  const QString &album) {
    const auto separator = trackId.indexOf(QLatin1Char(':'));
    const auto id = separator >= 0 ? trackId.mid(separator + 1) : trackId;
    const auto identity = id.isEmpty()
                              ? QString::fromLatin1(QCryptographicHash::hash(
                                                        (title + QChar(0x1f) + artist + QChar(0x1f) + album)
                                                            .toUtf8(),
                                                        QCryptographicHash::Sha1)
                                                        .toHex())
                              : QString::fromLatin1(trackId.toUtf8().toHex());
    return QStringLiteral("/org/rhine/music/track/t") + identity;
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
    // 播放队列由界面维护，后台服务不接收外部 URI；OpenUri 也随之失效。
    return {};
}

QStringList MprisRootAdaptor::supportedMimeTypes() const {
    // 与 SupportedUriSchemes 保持配套：既然不接受 URI，就不要声明可处理的 MIME 类型。
    return {};
}

void MprisRootAdaptor::Raise() {
}

void MprisRootAdaptor::Quit() {
}

MprisPlayerAdaptor::MprisPlayerAdaptor(LinuxMediaSession *session) : QDBusAbstractAdaptor(session) {}

void MprisPlayerAdaptor::setRegistered(bool registered) {
    m_registered = registered;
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
    return qlonglong(qMax(0.0, milliseconds) * 1000.0);
}

void MprisPlayerAdaptor::update(const QString &title, const QString &artist, const QString &album,
                                const QVariantMap &state, const QString &coverPath) {
    const auto duration = state.value("duration").toDouble();
    // 切歌瞬间服务先停旧音频、再解析新地址，这一拍时长还是 0；只要标题还在就仍算有曲目，
    // 否则面板会闪一下“已停止”，playerctl 也会短暂拒绝 pause 之类的命令。
    const bool hasTrack = !title.isEmpty();
    const bool playing = hasTrack && state.value("playing").toBool();
    // Stop 之后播放核心只是暂停在开头，快照仍是 Paused；这里保留本地停止态，
    // 直到真正开始播放，MPRIS 面板才看到 Playing。
    if (playing || !hasTrack) {
        m_stopped = false;
    }
    const auto status = !hasTrack                  ? QStringLiteral("Stopped")
                        : playing                  ? QStringLiteral("Playing")
                        : m_stopped                ? QStringLiteral("Stopped")
                                                   : QStringLiteral("Paused");
    if (m_status != status) {
        m_status = status;
        announce({{QStringLiteral("PlaybackStatus"), m_status}});
    }

    QString mode = state.value("mode").toString();
    if (m_pendingMode.has_value()) {
        // 刚通过 MPRIS 写入的模式会先于快照生效；快照追上或超过两秒就交回真实状态。
        if (!m_pendingSince.isValid() || mode == *m_pendingMode || m_pendingSince.elapsed() > 2000) {
            m_pendingMode.reset();
        } else {
            mode = *m_pendingMode;
        }
    }
    if (!mode.isEmpty()) {
        // MPRIS 只有 None/Track/Playlist 三种循环；随机由 Shuffle 单独表达。
        const auto loop = mode == QLatin1String("one")       ? QStringLiteral("Track")
                          : mode == QLatin1String("all")     ? QStringLiteral("Playlist")
                                                             : QStringLiteral("None");
        if (m_loopStatus != loop) {
            m_loopStatus = loop;
            announce({{QStringLiteral("LoopStatus"), m_loopStatus}});
        }
        const bool shuffle = mode == QLatin1String("shuffle");
        if (m_shuffle != shuffle) {
            m_shuffle = shuffle;
            announce({{QStringLiteral("Shuffle"), m_shuffle}});
        }
    }

    QVariantMap metadata;
    auto path = QString();
    if (hasTrack) {
        path = trackPath(state.value("trackId").toString(), title, artist, album);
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
    const bool trackChanged = hasTrack && path != m_trackPath;
    if (m_metadata != metadata) {
        m_metadata = metadata;
        m_trackPath = path;
        announce({{QStringLiteral("Metadata"), m_metadata}});
    }
    // 能力值会随“有没有曲目”变化；客户端（面板、DMS 一类）通常只在 PropertiesChanged 时
    // 重读并解锁按钮，所以状态翻转时必须一并公告，否则按钮会一直保持初始化时的禁用态。
    const bool wasCanControl = canControl();
    const bool wasCanPlay = canPlay();
    const bool wasCanPause = canPause();
    const bool wasCanNext = canGoNext();
    const bool wasCanPrev = canGoPrevious();
    m_hasTrack = hasTrack;
    // 队列边界由播放核心随快照上报：顺序播放到队尾时 Next 不该再被认为是可用的。
    m_canNext = hasTrack && state.value("canNext").toBool();
    m_canPrev = hasTrack && state.value("canPrev").toBool();
    if (wasCanControl != canControl() || wasCanPlay != canPlay() ||
        wasCanPause != canPause() || wasCanNext != canGoNext() ||
        wasCanPrev != canGoPrevious()) {
        announce({{QStringLiteral("CanControl"), canControl()},
                  {QStringLiteral("CanPlay"), canPlay()},
                  {QStringLiteral("CanPause"), canPause()},
                  {QStringLiteral("CanGoNext"), canGoNext()},
                  {QStringLiteral("CanGoPrevious"), canGoPrevious()}});
    }

    const double positionMs = state.value("position").toDouble();
    if (!trackChanged && hasTrack && m_playing && playing && m_anchor.isValid() &&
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
    // Position 不在 PropertiesChanged 里周期广播：规范把它当作可轮询属性，位置跳变已由 Seeked
    // 通知，状态切换时客户端会主动重读快照。
    const auto rawVolume = state.value("volume");
    const double volume = qBound(0.0, rawVolume.isValid() ? rawVolume.toDouble() : 1.0, 1.0);
    if (qAbs(volume - m_volume) > 0.001) {
        m_volume = volume;
        announce({{QStringLiteral("Volume"), m_volume}});
    }
}

void MprisPlayerAdaptor::setLoopStatus(const QString &status) {
    if (!m_commands) {
        return;
    }
    // 规范只定义了这三个值；不认识的值保持原状，避免把播放核心切到意外模式。
    const auto normalized = status == QLatin1String("Track")      ? QStringLiteral("Track")
                            : status == QLatin1String("Playlist") ? QStringLiteral("Playlist")
                            : status == QLatin1String("None")     ? QStringLiteral("None")
                                                                  : QString();
    if (normalized.isEmpty()) {
        return;
    }
    const auto mode = normalized == QLatin1String("Track")      ? QStringLiteral("one")
                      : normalized == QLatin1String("Playlist") ? QStringLiteral("all")
                                                                : QStringLiteral("off");
    m_pendingMode = mode;
    m_pendingSince.restart();
    m_loopStatus = normalized;
    m_shuffle = false;
    announce({{QStringLiteral("LoopStatus"), m_loopStatus},
              {QStringLiteral("Shuffle"), m_shuffle}});
    m_commands(QStringLiteral("mode:") + mode, 0.0);
}

void MprisPlayerAdaptor::setRate(double rate) {
    Q_UNUSED(rate)
    // 没有变速能力：规范要求 Rate 恒为 1.0，写入请求直接忽略，不回发属性变更。
}

void MprisPlayerAdaptor::setShuffle(bool shuffle) {
    if (!m_commands || shuffle == m_shuffle) {
        return;
    }
    m_shuffle = shuffle;
    // 打开随机时循环回到 None；关闭随机回到顺序播放，与界面的模式切换保持一致。
    const auto mode = shuffle ? QStringLiteral("shuffle") : QStringLiteral("all");
    m_pendingMode = mode;
    m_pendingSince.restart();
    // 关闭随机回到顺序播放（mode=all），LoopStatus 必须同步公布为 Playlist，
    // 否则面板先看到 None、下一拍快照才变成 Playlist，会闪一下。
    m_loopStatus = shuffle ? QStringLiteral("None") : QStringLiteral("Playlist");
    announce({{QStringLiteral("Shuffle"), m_shuffle},
              {QStringLiteral("LoopStatus"), m_loopStatus}});
    m_commands(QStringLiteral("mode:") + mode, 0.0);
}

void MprisPlayerAdaptor::setVolume(double volume) {
    if (!m_commands) {
        return;
    }
    // Volume 的有效范围是 0..1，负值按 0 处理，超过 1 的请求夹到 1；NaN/Inf 直接忽略，
    // 因为 qBound 遇到 NaN 会原样返回，会先被广播出去。
    if (!std::isfinite(volume)) {
        return;
    }
    const double next = qBound(0.0, volume, 1.0);
    if (qAbs(next - m_volume) < 0.001) {
        return;
    }
    m_volume = next;
    announce({{QStringLiteral("Volume"), m_volume}});
    m_commands(QStringLiteral("volume"), m_volume);
}

void MprisPlayerAdaptor::Next() {
    m_stopped = false;
    command(QStringLiteral("next"));
}

void MprisPlayerAdaptor::Previous() {
    m_stopped = false;
    command(QStringLiteral("prev"));
}

void MprisPlayerAdaptor::Pause() {
    command(QStringLiteral("pause"));
}

void MprisPlayerAdaptor::PlayPause() {
    m_stopped = false;
    command(QStringLiteral("toggle"));
}

void MprisPlayerAdaptor::Stop() {
    if (!m_commands || !m_hasTrack || m_status == QLatin1String("Stopped")) {
        return;
    }
    // 播放核心没有独立的 stop 语义（会清空队列），这里用“暂停 + 回到开头”实现规范要求的
    // “停止后 Play 从头开始”，同时保留队列与当前曲目，面板也能继续显示曲名。
    m_stopped = true;
    m_commands(QStringLiteral("pause"), 0.0);
    seekTo(0.0);
    m_status = QStringLiteral("Stopped");
    announce({{QStringLiteral("PlaybackStatus"), m_status}});
}

void MprisPlayerAdaptor::Play() {
    m_stopped = false;
    command(QStringLiteral("resume"));
}

void MprisPlayerAdaptor::Seek(qlonglong offset) {
    if (!m_commands || !m_canSeek) {
        return;
    }
    // Seek 是相对当前 Position 的偏移（微秒）：回退越过开头就停在 0；越过结尾等同 Next，
    // 这是产品选择（规范没有定义越界行为），改成忽略或夹取前先确认播放核心的预期。
    const qlonglong target = position() + offset;
    if (target < 0) {
        seekTo(0.0);
        return;
    }
    const double targetMs = double(target) / 1000.0;
    if (m_durationMs > 0 && targetMs > m_durationMs) {
        Next();
        return;
    }
    seekTo(targetMs);
}

void MprisPlayerAdaptor::SetPosition(const QDBusObjectPath &track, qlonglong position) {
    if (!m_commands || !m_canSeek || track.path() != m_trackPath) {
        return;
    }
    // 规范要求：负数或超过曲长的位置都什么都不做，而不是夹到边界。
    if (position < 0 || m_durationMs <= 0 ||
        position > qlonglong(qRound64(m_durationMs * 1000.0))) {
        return;
    }
    seekTo(double(position) / 1000.0);
}

void MprisPlayerAdaptor::OpenUri(const QString &uri) {
    // SupportedUriSchemes 为空，本播放器不接收外部 URI。
    Q_UNUSED(uri)
}

void MprisPlayerAdaptor::command(const QString &action) {
    if (m_commands) {
        m_commands(action, 0.0);
    }
}

void MprisPlayerAdaptor::seekTo(double positionMs) {
    // 调用方已经按规范校验过范围；这里只做防御性夹取，避免本地锚点漂到曲目之外。
    positionMs = m_durationMs > 0 ? qBound(0.0, positionMs, m_durationMs) : qMax(0.0, positionMs);
    m_positionMs = positionMs;
    m_anchor.restart();
    // 先让面板立刻停在目标位置；播放核心成功后下一拍快照会再对齐一次。
    emit Seeked(qlonglong(positionMs * 1000.0));
    m_commands(QStringLiteral("seek"), positionMs);
}

void MprisPlayerAdaptor::announce(const QVariantMap &changed) {
    if (!m_registered) {
        return;
    }
    // QDBusAbstractAdaptor 不会替属性发 PropertiesChanged，必须自己按规范发；
    // 只带变化的那几项，避免每秒把整个 Metadata 重发一遍。
    QDBusMessage signal = QDBusMessage::createSignal(QString::fromLatin1(playerPath),
                                                     QString::fromLatin1(propertiesInterface),
                                                     QStringLiteral("PropertiesChanged"));
    signal << QString::fromLatin1(playerInterface) << changed << QStringList();
    QDBusConnection::sessionBus().send(signal);
}

LinuxMediaSession *LinuxMediaSession::instance() {
    static auto *session = new LinuxMediaSession();
    return session;
}

LinuxMediaSession::LinuxMediaSession() : QObject(nullptr) {
    // 根接口只提供身份信息，生命周期跟本对象走，不需要单独保存指针。
    new MprisRootAdaptor(this);
    m_player = new MprisPlayerAdaptor(this);
    if (auto *application = QCoreApplication::instance()) {
        connect(application, &QCoreApplication::aboutToQuit, this, &LinuxMediaSession::release);
    }
    // 启动时总线可能尚未就绪；注册失败不终止，后续每次 update() 都会重试。
    ensureRegistered();
}

bool LinuxMediaSession::ensureRegistered() {
    if (m_registered) {
        return true;
    }
    if (!sessionBusReachable()) {
        if (!m_reportedUnavailable) {
            m_reportedUnavailable = true;
            qInfo().noquote() << "MPRIS: 未发现会话总线，媒体控制接口将在总线出现后启用";
        }
        return false;
    }
    auto bus = QDBusConnection::sessionBus();
    if (!bus.isConnected()) {
        return false;
    }
    if (!bus.registerObject(QString::fromLatin1(playerPath), this, QDBusConnection::ExportAdaptors)) {
        return false;
    }
    auto service = QString::fromLatin1(serviceName);
    if (!bus.registerService(service)) {
        // 允许同一台机器同时跑多个实例：规范建议用 .instance<pid> 后缀区分。
        const auto fallback =
            service + QStringLiteral(".instance%1").arg(QCoreApplication::applicationPid());
        if (!bus.registerService(fallback)) {
            bus.unregisterObject(QString::fromLatin1(playerPath));
            return false;
        }
        service = fallback;
    }
    m_service = service;
    m_registered = true;
    m_player->setRegistered(true);
    qInfo().noquote() << "MPRIS: 已导出媒体控制接口" << m_service;
    return true;
}

void LinuxMediaSession::setCommands(std::function<void(QString, double)> commands) {
    m_player->setCommands(std::move(commands));
}

void LinuxMediaSession::update(const QString &title, const QString &artist, const QString &album,
                               const QVariantMap &state, const QString &coverPath) {
    if (!ensureRegistered()) {
        return;
    }
    m_player->update(title, artist, album, state, coverPath);
}

void LinuxMediaSession::release() {
    if (!m_registered) {
        return;
    }
    m_player->setRegistered(false);
    auto bus = QDBusConnection::sessionBus();
    bus.unregisterService(m_service);
    bus.unregisterObject(QString::fromLatin1(playerPath));
    m_registered = false;
    m_service.clear();
}
