#pragma once

#include <QDBusAbstractAdaptor>
#include <QDBusObjectPath>
#include <QElapsedTimer>
#include <QObject>
#include <QStringList>
#include <QTimer>
#include <QVariantMap>
#include <functional>

class LinuxMediaSession;

/**
 * MPRIS 根接口：只公布播放器身份。播放状态由独立的后台服务持有，它没有可激活的窗口，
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

  public Q_SLOTS:
    void Raise();
    void Quit();
};

/**
 * MPRIS 播放器接口。属性值来自 Host 每秒推送一次的快照，位置在本对象内按经过时间插值；
 * 动作经 platformMediaCommands 注册的回调回到播放核心，和 macOS/Windows 的系统媒体控件共用一条通路。
 */
class MprisPlayerAdaptor : public QDBusAbstractAdaptor {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.mpris.MediaPlayer2.Player")
    Q_PROPERTY(QString PlaybackStatus READ playbackStatus)
    Q_PROPERTY(QString LoopStatus READ loopStatus WRITE setLoopStatus)
    Q_PROPERTY(double Rate READ rate)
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

    void setCommands(std::function<void(QString, double)> commands);
    void update(const QString &title, const QString &artist, const QString &album,
                const QVariantMap &state, const QString &coverPath);

    QString playbackStatus() const {
        return m_status;
    }
    QString loopStatus() const {
        return QStringLiteral("None");
    }
    void setLoopStatus(const QString &status) {
        Q_UNUSED(status)
    }
    double rate() const {
        return 1.0;
    }
    bool shuffle() const {
        return false;
    }
    void setShuffle(bool shuffle) {
        Q_UNUSED(shuffle)
    }
    QVariantMap metadata() const {
        return m_metadata;
    }
    double volume() const {
        return m_volume;
    }
    void setVolume(double volume) {
        Q_UNUSED(volume)
    }
    qlonglong position() const;
    double minimumRate() const {
        return 1.0;
    }
    double maximumRate() const {
        return 1.0;
    }
    bool canGoNext() const {
        return m_commands != nullptr;
    }
    bool canGoPrevious() const {
        return m_commands != nullptr;
    }
    bool canPlay() const {
        return m_commands != nullptr;
    }
    bool canPause() const {
        return m_commands != nullptr;
    }
    bool canSeek() const {
        return m_canSeek;
    }
    bool canControl() const {
        return true;
    }

  public Q_SLOTS:
    void Next();
    void Previous();
    void Pause();
    void PlayPause();
    void Stop();
    void Play();
    void Seek(qlonglong offset);
    void SetPosition(const QDBusObjectPath &track, qlonglong position);
    void OpenUri(const QString &uri);

  Q_SIGNALS:
    void Seeked(qlonglong position);

  private:
    std::function<void(QString, double)> m_commands;
    QString m_status = QStringLiteral("Stopped");
    QString m_trackPath;
    QVariantMap m_metadata;
    bool m_playing = false;
    bool m_canSeek = false;
    double m_positionMs = 0;
    double m_durationMs = 0;
    double m_volume = 1.0;
    QElapsedTimer m_anchor;
    QTimer m_ticker;

    void command(const QString &action);
    /** 面板拖动进度条：先就地更新 Position 并广播 Seeked，再把绝对毫秒交给播放核心。 */
    void seekTo(double positionMs);
    void announce(const QVariantMap &changed);
    void publishPosition();
};

/** 进程内唯一的 MPRIS 连接：负责注册总线名、导出两个接口，并在退出时释放。 */
class LinuxMediaSession : public QObject {
    Q_OBJECT
  public:
    static LinuxMediaSession *instance();

    void setCommands(std::function<void(QString, double)> commands);
    void update(const QString &title, const QString &artist, const QString &album,
                const QVariantMap &state, const QString &coverPath);

  private:
    LinuxMediaSession();
    void release();

    MprisRootAdaptor *m_root = nullptr;
    MprisPlayerAdaptor *m_player = nullptr;
    bool m_registered = false;
};
