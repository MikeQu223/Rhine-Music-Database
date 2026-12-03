#include "WindowsWindowSize.h"

#include "AppStorage.h"

#include <QEvent>
#include <QGuiApplication>
#include <QScreen>
#include <QTimer>
#include <QWindow>
#include <algorithm>

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

namespace {
constexpr auto settingsKey = "window/normal-size";
constexpr auto positionKey = "window/normal-offset";
constexpr auto screenKey = "window/normal-screen";
constexpr auto minimumSize = QSize(320, 540);

class WindowSizeTracker final : public QObject {
public:
    explicit WindowSizeTracker(QWindow *window)
        : QObject(window), m_window(window) {
        m_saveTimer.setSingleShot(true);
        m_saveTimer.setInterval(300);
        connect(&m_saveTimer, &QTimer::timeout, this, &WindowSizeTracker::save);
        connect(qApp, &QCoreApplication::aboutToQuit, this, &WindowSizeTracker::save);
        window->installEventFilter(this);
        remember();
    }

protected:
    bool eventFilter(QObject *watched, QEvent *event) override {
        switch (event->type()) {
        case QEvent::Move:
        case QEvent::Resize:
            remember();
            break;
        case QEvent::WindowStateChange:
            if (!isNormalWindow()) {
                save();
            }
            break;
        case QEvent::Hide:
        case QEvent::Close:
            save();
            break;
        default:
            break;
        }
        return QObject::eventFilter(watched, event);
    }

private:
    void remember() {
        const auto *screen = m_window->screen();
        if (!screen || !m_window->isVisible() || !isNormalWindow() || m_window->size().isEmpty()) {
            return;
        }
        m_normalSize = m_window->size();
        m_offset = m_window->position() - screen->availableGeometry().topLeft();
        m_screenName = screen->name();
        m_dirty = true;
        m_saveTimer.start();
    }

    bool isNormalWindow() const {
        if (m_window->windowStates() & (Qt::WindowMinimized | Qt::WindowMaximized | Qt::WindowFullScreen)) {
            return false;
        }
        // Qt may deliver the resize before publishing its new state. The main window
        // has WS_THICKFRAME in windowed mode, which Qt removes before resizing to fullscreen.
        const auto handle = reinterpret_cast<HWND>(m_window->winId());
        const auto style = GetWindowLongPtrW(handle, GWL_STYLE);
        return (style & WS_THICKFRAME) && !(style & (WS_MINIMIZE | WS_MAXIMIZE));
    }

    void save() {
        if (!m_dirty) {
            return;
        }
        m_saveTimer.stop();
        m_dirty = false;
        auto settings = AppStorage::settings();
        settings.setValue(QLatin1String(settingsKey), m_normalSize);
        settings.setValue(QLatin1String(positionKey), m_offset);
        settings.setValue(QLatin1String(screenKey), m_screenName);
        settings.sync();
    }

    QWindow *m_window;
    QSize m_normalSize;
    QPoint m_offset;
    QString m_screenName;
    QTimer m_saveTimer;
    bool m_dirty = false;
};
} // namespace

WindowsWindowSize::Placement WindowsWindowSize::restore(QSize defaultSize) {
    const auto settings = AppStorage::settings();
    const auto remembered = settings.value(QLatin1String(settingsKey)).toSize();
    const auto size = remembered.isEmpty() ? defaultSize : remembered;
    const auto savedScreen = settings.value(QLatin1String(screenKey)).toString();
    auto *screen = QGuiApplication::primaryScreen();
    for (auto *candidate : QGuiApplication::screens()) {
        if (candidate->name() == savedScreen) {
            screen = candidate;
            break;
        }
    }
    if (!screen) {
        return {size.expandedTo(minimumSize), std::nullopt};
    }
    const auto work = screen->availableGeometry();
    const auto restored = size.expandedTo(minimumSize).boundedTo(work.size().expandedTo(minimumSize));
    const auto savedOffset = settings.value(QLatin1String(positionKey));
    if (!savedOffset.canConvert<QPoint>()) {
        return {restored, std::nullopt};
    }
    const int maxX = std::max(0, work.width() - restored.width());
    const int maxY = std::max(0, work.height() - restored.height());
    const auto offset = screen->name() == savedScreen ? savedOffset.toPoint() : QPoint(maxX / 2, maxY / 2);
    return {restored, work.topLeft() + QPoint(std::clamp(offset.x(), 0, maxX), std::clamp(offset.y(), 0, maxY))};
}

void WindowsWindowSize::track(QWindow *window) {
    new WindowSizeTracker(window);
}
