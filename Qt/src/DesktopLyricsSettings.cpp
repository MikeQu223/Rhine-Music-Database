#include "DesktopLyricsSettings.h"
#include "DesktopLyricsAppearance.h"
#include "Host.h"

DesktopLyricsSettings::DesktopLyricsSettings(Host *host, QObject *parent) : QObject(parent), m_host(host) {
    if (!m_host) {
        return;
    }
    m_enabled = m_host->preference(QLatin1String(DesktopLyrics::EnabledKey)) == QLatin1String("on");
    m_locked = m_host->preference(QLatin1String(DesktopLyrics::LockedKey)) != QLatin1String("off");
    m_position = DesktopLyrics::parsePosition(m_host->preference(QLatin1String(DesktopLyrics::PositionKey)));
    m_appearance = DesktopLyrics::readAppearance(m_host);
    connect(m_host, &Host::preferenceChanged, this, &DesktopLyricsSettings::applyPreference);
}

bool DesktopLyricsSettings::enabled() const {
    return m_enabled;
}

bool DesktopLyricsSettings::locked() const {
    return m_locked;
}

std::optional<QPoint> DesktopLyricsSettings::position() const {
    return m_position;
}

DesktopLyrics::Style DesktopLyricsSettings::style() const {
    return DesktopLyrics::styleFor(m_appearance);
}

void DesktopLyricsSettings::setEnabled(bool enabled) {
    if (enabled == m_enabled) {
        return;
    }
    m_enabled = enabled;
    emit enabledChanged(m_enabled);
    if (m_host) {
        m_host->setPreference(QLatin1String(DesktopLyrics::EnabledKey),
                              QLatin1String(enabled ? "on" : "off"));
        // 托盘与设置页共享同一个偏好；唤醒 HUD 让已打开的设置行立即重绘。
        m_host->invalidate();
    }
}

void DesktopLyricsSettings::setLocked(bool locked) {
    if (locked == m_locked) {
        return;
    }
    m_locked = locked;
    emit lockedChanged(m_locked);
    if (m_host) {
        m_host->setPreference(QLatin1String(DesktopLyrics::LockedKey), QLatin1String(locked ? "on" : "off"));
        m_host->invalidate();
    }
}

void DesktopLyricsSettings::setPosition(const std::optional<QPoint> &anchorBottomCenter) {
    if (anchorBottomCenter == m_position) {
        return;
    }
    m_position = anchorBottomCenter;
    emit positionChanged();
    if (m_host) {
        const QString serialized =
            anchorBottomCenter ? DesktopLyrics::formatPosition(*anchorBottomCenter) : QString();
        m_host->setPreference(QLatin1String(DesktopLyrics::PositionKey), serialized);
        m_host->invalidate();
    }
}

void DesktopLyricsSettings::resetPosition() {
    setPosition(std::nullopt);
}

void DesktopLyricsSettings::applyPreference(const QString &key, const QString &value) {
    if (key == QLatin1String(DesktopLyrics::EnabledKey)) {
        const bool enabled = value == QLatin1String("on");
        if (enabled == m_enabled) {
            return;
        }
        m_enabled = enabled;
        emit enabledChanged(m_enabled);
        return;
    }
    if (key == QLatin1String(DesktopLyrics::LockedKey)) {
        const bool locked = value != QLatin1String("off");
        if (locked == m_locked) {
            return;
        }
        m_locked = locked;
        emit lockedChanged(m_locked);
        return;
    }
    if (key == QLatin1String(DesktopLyrics::PositionKey)) {
        const auto position = DesktopLyrics::parsePosition(value);
        if (position == m_position) {
            return;
        }
        m_position = position;
        emit positionChanged();
        return;
    }
    if (!DesktopLyrics::isAppearanceKey(key)) {
        return;
    }
    const auto appearance = DesktopLyrics::readAppearance(m_host);
    if (appearance != m_appearance) {
        m_appearance = appearance;
        emit appearanceChanged();
    }
}
