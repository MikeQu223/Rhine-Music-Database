#include "WindowsWindowSize.h"

#include "AppStorage.h"

#include <QEvent>
#include <QGuiApplication>
#include <QResizeEvent>
#include <QScreen>
#include <QTimer>
#include <QWindow>

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

namespace {
constexpr auto settingsKey = "window/normal-size";
constexpr auto minimumSize = QSize(320, 540);

class WindowSizeTracker final : public QObject {
public:
    explicit WindowSizeTracker(QWindow *window)
        : QObject(window), m_window(window), m_normalSize(window->size()) {
        m_saveTimer.setSingleShot(true);
        m_saveTimer.setInterval(300);
        connect(&m_saveTimer, &QTimer::timeout, this, &WindowSizeTracker::save);
        connect(qApp, &QCoreApplication::aboutToQuit, this, &WindowSizeTracker::save);
        window->installEventFilter(this);
    }

protected:
    bool eventFilter(QObject *watched, QEvent *event) override {
        switch (event->type()) {
        case QEvent::Resize: {
            const auto size = static_cast<QResizeEvent *>(event)->size();
            if (m_window->isVisible() && isNormalWindow() && !size.isEmpty() && size != m_normalSize) {
                m_normalSize = size;
                m_dirty = true;
                m_saveTimer.start();
            }
            break;
        }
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
        settings.sync();
    }

    QWindow *m_window;
    QSize m_normalSize;
    QTimer m_saveTimer;
    bool m_dirty = false;
};
} // namespace

QSize WindowsWindowSize::restore(QSize defaultSize) {
    const auto remembered = AppStorage::settings().value(QLatin1String(settingsKey)).toSize();
    const auto size = remembered.isEmpty() ? defaultSize : remembered;
    const auto *screen = QGuiApplication::primaryScreen();
    if (!screen) {
        return size.expandedTo(minimumSize);
    }
    const auto available = screen->availableGeometry().size().expandedTo(minimumSize);
    return size.expandedTo(minimumSize).boundedTo(available);
}

void WindowsWindowSize::track(QWindow *window) {
    new WindowSizeTracker(window);
}
