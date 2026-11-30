#pragma once
#include "DesktopLyricsLayout.h"
#include <QObject>
#include <QPoint>
#include <QString>
#include <optional>

class Host;

// 桌面歌词开关、锁定、位置与外观
class DesktopLyricsSettings : public QObject {
    Q_OBJECT
  public:
    explicit DesktopLyricsSettings(Host *host, QObject *parent = nullptr);
    bool enabled() const;
    bool locked() const;
    std::optional<QPoint> position() const;
    DesktopLyrics::Style style() const;
    void setEnabled(bool enabled);
    void setLocked(bool locked);
    void setPosition(const std::optional<QPoint> &anchorBottomCenter);
    void resetPosition();

  signals:
    void enabledChanged(bool enabled);
    void lockedChanged(bool locked);
    void positionChanged();
    void appearanceChanged();

  private:
    void applyPreference(const QString &key, const QString &value);

    Host *m_host;
    bool m_enabled = false;
    bool m_locked = true;
    std::optional<QPoint> m_position;
    DesktopLyrics::Appearance m_appearance;
};
