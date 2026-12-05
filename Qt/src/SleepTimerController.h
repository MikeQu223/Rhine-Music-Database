#pragma once
#include <QElapsedTimer>
#include <QObject>
#include <QString>
#include <QTimer>
#include <functional>

/**
 * 定时停止播放控制器：支持固定分钟倒计时，以及可选的到点后播完当前歌曲再停止。
 */
class SleepTimerController : public QObject {
    Q_OBJECT
  public:
    enum class Mode { Off, Countdown, AfterTrack };

    static constexpr int MinMinutes = 1;
    static constexpr int MaxMinutes = 999;

    explicit SleepTimerController(QObject *parent = nullptr);

    void setPauseCallback(std::function<void()> pausePlayback);

    Mode mode() const {
        return m_mode;
    }
    bool active() const {
        return m_mode != Mode::Off;
    }
    bool finishCurrentTrack() const {
        return m_finishCurrentTrack;
    }
    void setFinishCurrentTrack(bool enabled);

    int remainingSeconds() const;
    QString badgeText() const;
    QString statusMessage() const {
        return m_statusMessage;
    }
    void clearStatusMessage();

    void startMinutes(int minutes);
    void cancel();

    /// 在曲目播放状态、进度或结束序号变化时调用；用于到点延至曲终及检测曲目自然结束。
    void observePlayback(bool hasTrack, bool playing, qint64 endSerial, double remainingTrackMs);
    /// 推进内部倒计时（毫秒）；供定时器与单元测试共用。
    void advanceMs(qint64 elapsedMs);

    static QString formatCountdown(int totalSeconds);

  signals:
    void changed();

  private:
    void onTick();
    void triggerStop();
    void syncTimer();

    Mode m_mode = Mode::Off;
    bool m_finishCurrentTrack = false;
    qint64 m_remainingMs = 0;
    qint64 m_anchorEndSerial = 0;
    bool m_trackActive = false;
    bool m_trackPlaying = false;
    double m_trackRemainingMs = -1;
    int m_lastNotifiedSecond = -1;
    QString m_statusMessage;

    QTimer m_timer;
    QElapsedTimer m_clock;
    std::function<void()> m_pausePlayback;
};
