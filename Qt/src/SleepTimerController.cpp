#include "SleepTimerController.h"
#include <algorithm>
#include <cmath>

SleepTimerController::SleepTimerController(QObject *parent) : QObject(parent) {
    m_timer.setInterval(250);
    connect(&m_timer, &QTimer::timeout, this, &SleepTimerController::onTick);
}

void SleepTimerController::setPauseCallback(std::function<void()> pausePlayback) {
    m_pausePlayback = std::move(pausePlayback);
}

void SleepTimerController::setFinishCurrentTrack(bool enabled) {
    if (m_finishCurrentTrack == enabled) {
        return;
    }
    m_finishCurrentTrack = enabled;
    emit changed();
}

void SleepTimerController::clearStatusMessage() {
    if (m_statusMessage.isEmpty()) {
        return;
    }
    m_statusMessage.clear();
    emit changed();
}

int SleepTimerController::remainingSeconds() const {
    if (m_mode == Mode::Countdown) {
        return m_remainingMs > 0 ? int((m_remainingMs + 999) / 1000) : 0;
    }
    if (m_mode == Mode::AfterTrack) {
        if (m_trackActive && m_trackRemainingMs >= 0.) {
            return int(std::ceil(m_trackRemainingMs / 1000.));
        }
        return -1;
    }
    return -1;
}

QString SleepTimerController::formatCountdown(int totalSeconds) {
    const int clamped = std::max(0, totalSeconds);
    const int minutes = clamped / 60;
    const int seconds = clamped % 60;
    return QStringLiteral("%1:%2")
        .arg(minutes, 2, 10, QLatin1Char('0'))
        .arg(seconds, 2, 10, QLatin1Char('0'));
}

QString SleepTimerController::badgeText() const {
    if (m_mode == Mode::Off) {
        return {};
    }
    const int seconds = remainingSeconds();
    if (seconds >= 0) {
        return formatCountdown(seconds);
    }
    return QStringLiteral("曲终");
}

void SleepTimerController::startMinutes(int minutes) {
    const int clamped = std::clamp(minutes, MinMinutes, MaxMinutes);
    m_mode = Mode::Countdown;
    m_remainingMs = qint64(clamped) * 60 * 1000;
    m_lastNotifiedSecond = remainingSeconds();
    m_statusMessage.clear();
    syncTimer();
    emit changed();
}

void SleepTimerController::cancel() {
    if (m_mode == Mode::Off) {
        return;
    }
    m_mode = Mode::Off;
    m_remainingMs = 0;
    m_lastNotifiedSecond = -1;
    m_statusMessage.clear();
    syncTimer();
    emit changed();
}

void SleepTimerController::observePlayback(bool hasTrack, bool playing, qint64 endSerial,
                                           double remainingTrackMs) {
    if (m_mode == Mode::AfterTrack) {
        if (endSerial != m_anchorEndSerial) {
            m_anchorEndSerial = endSerial;
            m_trackActive = hasTrack;
            m_trackPlaying = playing;
            m_trackRemainingMs = hasTrack && remainingTrackMs >= 0. ? remainingTrackMs : -1.;
            triggerStop();
            return;
        }
        m_trackActive = hasTrack;
        m_trackPlaying = playing;
        m_trackRemainingMs = hasTrack && remainingTrackMs >= 0. ? remainingTrackMs : -1.;
        const int currentSecond = remainingSeconds();
        if (currentSecond != m_lastNotifiedSecond) {
            m_lastNotifiedSecond = currentSecond;
            emit changed();
        }
        return;
    }
    m_trackActive = hasTrack;
    m_trackPlaying = playing;
    m_anchorEndSerial = endSerial;
    m_trackRemainingMs = hasTrack && remainingTrackMs >= 0. ? remainingTrackMs : -1.;
}

void SleepTimerController::onTick() {
    if (!m_clock.isValid()) {
        m_clock.start();
        return;
    }
    const qint64 elapsed = m_clock.restart();
    advanceMs(elapsed);
}

void SleepTimerController::advanceMs(qint64 elapsedMs) {
    if (elapsedMs <= 0 || m_mode != Mode::Countdown) {
        return;
    }
    m_remainingMs = std::max<qint64>(0, m_remainingMs - elapsedMs);
    if (m_remainingMs == 0) {
        if (m_finishCurrentTrack && m_trackActive && m_trackPlaying) {
            m_mode = Mode::AfterTrack;
            m_lastNotifiedSecond = remainingSeconds();
            m_statusMessage = QStringLiteral("定时已到，当前歌曲播完后停止");
            syncTimer();
            emit changed();
            return;
        }
        triggerStop();
        return;
    }
    const int currentSecond = remainingSeconds();
    if (currentSecond != m_lastNotifiedSecond) {
        m_lastNotifiedSecond = currentSecond;
        emit changed();
    }
}

void SleepTimerController::triggerStop() {
    if (m_pausePlayback) {
        m_pausePlayback();
    }
    m_mode = Mode::Off;
    m_remainingMs = 0;
    m_lastNotifiedSecond = -1;
    m_statusMessage = QStringLiteral("定时已到，播放已暂停");
    syncTimer();
    emit changed();
}

void SleepTimerController::syncTimer() {
    if (m_mode == Mode::Countdown) {
        m_clock.restart();
        if (!m_timer.isActive()) {
            m_timer.start();
        }
    } else {
        m_timer.stop();
        m_clock.invalidate();
    }
}
