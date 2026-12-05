#pragma once

#include <QDBusAbstractAdaptor>
#include <QDBusObjectPath>
#include <QElapsedTimer>
#include <QObject>
#include <QStringList>
#include <QVariantMap>
#include <functional>
#include <optional>

class LinuxMediaSession;

/**
 * MPRIS 根接口：只公布播放器身份。播放状态由后台播放服务持有，它没有可激活的窗口，
 * 也没有自己的生命周期，所以 CanRaise / CanQuit 恒为 false。
 */
class MprisRootAdaptor : public QDBusAbstractAdaptor {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.mpris.MediaPlayer2")
    Q_PROPERTY(bool CanQuit READ canQuit CONSTANT)
    Q_PROPERTY(bool CanRaise READ canRaise CONSTANT)
    Q_PROPERTY(bool HasTrackList READ hasTrackList CONSTANT)
    Q_PROPERTY(QString Identity READ identity CONSTANT)
    Q_PROPERTY(QString DesktopEntry READ desktopEntry CONSTANT)
    Q_PROPERTY(QStringList SupportedUriSchemes READ supportedUriSchemes CONSTANT)
    Q_PROPERTY(QStringList SupportedMimeTypes READ supportedMimeTypes CONSTANT)
  public:
    explicit MprisRootAdaptor(LinuxMediaSession *session);

    bool canQuit() const {
        return false;
    }
    bool canRaise() const {
        return false;
    }
    bool hasTrackList() const {
        return false;
    }
    QString identity() const;
    QString desktopEntry() const;
    QStringList supportedUriSchemes() const;
    QStringList supportedMimeTypes() const;

  public slots:
    void Raise();
    void Quit();
};

/**
 * MPRIS 播放器接口。属性值来自 Host 每秒推送一次的快照，位置在本对象内按经过时间插值；
 * 动作经 platformMediaCommands 注册的回调回到播放核心，和 macOS/Windows 的系统媒体控件共用一条通路。
 *
 * 注意：本应用的循环（off/all/one）与随机（shuffle）是互斥的单选模式，不是 MPRIS 里两个
 * 独立属性；因此写 LoopStatus 会关闭 Shuffle，写 Shuffle 会把 LoopStatus 重置为 None，
 * 与界面上的模式切换保持一致。
 */
class MprisPlayerAdaptor : public QDBusAbstractAdaptor {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.mpris.MediaPlayer2.Player")
    Q_PROPERTY(QString PlaybackStatus READ playbackStatus)
    Q_PROPERTY(QString LoopStatus READ loopStatus WRITE setLoopStatus)
    Q_PROPERTY(double Rate READ rate WRITE setRate)
    Q_PROPERTY(bool Shuffle READ shuffle WRITE setShuffle)
    Q_PROPERTY(QVariantMap Metadata READ metadata)
    Q_PROPERTY(double Volume READ volume WRITE setVolume)
    Q_PROPERTY(qlonglong Position READ position)
    Q_PROPERTY(double MinimumRate READ minimumRate)
    Q_PROPERTY(double MaximumRate READ maximumRate)
    Q_PROPERTY(bool CanGoNext READ canGoNext)
    Q_PROPERTY(bool CanGoPrevious READ canGoPrevious)
    Q_PROPERTY(bool CanPlay READ canPlay)
    Q_PROPERTY(bool CanPause READ canPause)
    Q_PROPERTY(bool CanSeek READ canSeek)
    Q_PROPERTY(bool CanControl READ canControl)
  public:
    explicit MprisPlayerAdaptor(LinuxMediaSession *session);

    /** 总线名注册成功/释放时同步，未注册时不发任何信号，避免在无总线的环境里触发 autolaunch。 */
    void setRegistered(bool registered);
    void setCommands(std::function<void(QString, double)> commands);
    void update(const QString &title, const QString &artist, const QString &album,
                const QVariantMap &state, const QString &coverPath);

    QString playbackStatus() const {
        return m_status;
    }
    QString loopStatus() const {
        return m_loopStatus;
    }
    void setLoopStatus(const QString &status);
    double rate() const {
        return 1.0;
    }
    /** 本播放器没有变速能力：规范要求 Rate 恒为 1.0，写入请求不改变播放速度。 */
    void setRate(double rate);
    bool shuffle() const {
        return m_shuffle;
    }
    void setShuffle(bool shuffle);
    QVariantMap metadata() const {
        return m_metadata;
    }
    double volume() const {
        return m_volume;
    }
    void setVolume(double volume);
    qlonglong position() const;
    double minimumRate() const {
        return 1.0;
    }
    double maximumRate() const {
        return 1.0;
    }
    /** 队列边界由播放核心按当前索引与循环模式上报，队列只剩一首或顺序播放到头时为 false。 */
    bool canGoNext() const {
        return controllable() && m_canNext;
    }
    bool canGoPrevious() const {
        return controllable() && m_canPrev;
    }
    bool canPlay() const {
        return controllable();
    }
    bool canPause() const {
        return controllable();
    }
    bool canSeek() const {
        return m_canSeek;
    }
    bool canControl() const {
        return m_commands != nullptr;
    }

  public slots:
    void Next();
    void Previous();
    void Pause();
    void PlayPause();
    void Stop();
    void Play();
    void Seek(qlonglong offset);
    void SetPosition(const QDBusObjectPath &track, qlonglong position);
    void OpenUri(const QString &uri);

  signals:
    void Seeked(qlonglong position);

  private:
    bool controllable() const {
        return m_commands && m_hasTrack;
    }

    bool m_registered = false;
    std::function<void(QString, double)> m_commands;
    QString m_status = QStringLiteral("Stopped");
    QString m_trackPath;
    QVariantMap m_metadata;
    bool m_hasTrack = false;
    bool m_playing = false;
    bool m_canSeek = false;
    bool m_canNext = false;
    bool m_canPrev = false;
    /** Stop 与 Pause 的区别是“播完后从开始播放”：本地记住停止态，等快照确认后再回到 Paused。 */
    bool m_stopped = false;
    QString m_loopStatus = QStringLiteral("None");
    bool m_shuffle = false;
    /** 刚写入的循环/随机模式在下一拍快照到达前先按新值公布，避免玩家读到旧状态。 */
    std::optional<QString> m_pendingMode;
    QElapsedTimer m_pendingSince;
    double m_positionMs = 0;
    double m_durationMs = 0;
    double m_volume = 1.0;
    QElapsedTimer m_anchor;

    void command(const QString &action);
    /** 面板拖动进度条：先就地更新 Position 并广播 Seeked，再把绝对毫秒交给播放核心。 */
    void seekTo(double positionMs);
    void announce(const QVariantMap &changed);
};

/** 进程内唯一的 MPRIS 连接：负责注册总线名、导出两个接口，并在退出时释放。 */
class LinuxMediaSession : public QObject {
    Q_OBJECT
  public:
    static LinuxMediaSession *instance();

    void setCommands(std::function<void(QString, double)> commands);
    void update(const QString &title, const QString &artist, const QString &album,
                const QVariantMap &state, const QString &coverPath);
    bool registered() const {
        return m_registered;
    }

  private:
    LinuxMediaSession();
    /** 幂等注册：启动时总线可能还没就绪，之后每次推送都会再试一次。 */
    bool ensureRegistered();
    void release();

    MprisPlayerAdaptor *m_player = nullptr;
    QString m_service;
    bool m_registered = false;
    bool m_reportedUnavailable = false;
};
