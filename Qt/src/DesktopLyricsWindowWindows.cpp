#include "DesktopLyricsWindow.h"
#include <QAbstractNativeEventFilter>
#include <QByteArray>
#include <QCoreApplication>
#include <QCursor>
#include <QDebug>
#include <QPointer>
#include <QTimer>
#include <QWindow>
#include <algorithm>
#include <memory>
#include <qt_windows.h>
#include <windowsx.h>

namespace {

class WindowsDesktopLyricsPlatform final : public DesktopLyricsPlatform, public QAbstractNativeEventFilter {
  public:
    WindowsDesktopLyricsPlatform() {
        m_leaveTimer.setInterval(60);
        QObject::connect(&m_leaveTimer, &QTimer::timeout, &m_leaveTimer, [this] { pollHoverLeave(); });
    }

    ~WindowsDesktopLyricsPlatform() override {
        m_leaveTimer.stop();
        if (m_filterInstalled && QCoreApplication::instance()) {
            QCoreApplication::instance()->removeNativeEventFilter(this);
        }
    }

    void attach(QWindow *window) override {
        if (!window) {
            return;
        }
        m_window = window;
        m_hwnd = reinterpret_cast<HWND>(window->winId());
        const LONG_PTR currentStyle = GetWindowLongPtrW(m_hwnd, GWL_EXSTYLE);
        // 不设 WS_EX_TRANSPARENT，改由 WM_NCHITTEST 按锁定状态与锁图标矩形精确控制穿透。
        const LONG_PTR style = (currentStyle | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED) &
                               ~(WS_EX_APPWINDOW | WS_EX_TRANSPARENT);
        SetLastError(ERROR_SUCCESS);
        if (!SetWindowLongPtrW(m_hwnd, GWL_EXSTYLE, style) && GetLastError() != ERROR_SUCCESS) {
            qWarning() << "Desktop lyrics: cannot apply native window styles" << GetLastError();
        }

        // 不传原生像素坐标，避免在高 DPI 或跨屏时重复缩放 Qt 的逻辑几何。
        if (!SetWindowPos(m_hwnd, HWND_TOPMOST, 0, 0, 0, 0,
                          SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_FRAMECHANGED)) {
            qWarning() << "Desktop lyrics: cannot keep native window on top" << GetLastError();
        }

        if (!m_filterInstalled && QCoreApplication::instance()) {
            QCoreApplication::instance()->installNativeEventFilter(this);
            m_filterInstalled = true;
        }
    }

    void setHoverCallback(HoverCallback callback) override {
        m_hoverCallback = std::move(callback);
    }

    void setInteractionState(QWindow *window, bool locked, const QRectF &lockButtonRect) override {
        m_window = window;
        if (m_window) {
            m_hwnd = reinterpret_cast<HWND>(m_window->winId());
        }
        m_locked = locked;
        m_lockButtonRect = lockButtonRect;
        if (!m_window || !m_window->isVisible() || m_lockButtonRect.isEmpty()) {
            m_leaveTimer.stop();
            notifyHover(false, false);
        } else if (!m_locked) {
            m_leaveTimer.stop();
        }
    }

    bool nativeEventFilter(const QByteArray &eventType, void *message, qintptr *result) override {
        if (eventType != "windows_generic_MSG" && eventType != "windows_dispatcher_MSG") {
            return false;
        }
        const auto *msg = static_cast<MSG *>(message);
        if (!msg || !m_window || !m_hwnd || msg->hwnd != m_hwnd) {
            return false;
        }
        if (msg->message == WM_MOUSEACTIVATE) {
            // 点击锁图标或拖拽歌词窗口时不抢占前台窗口焦点。
            if (result) {
                *result = MA_NOACTIVATE;
            }
            return true;
        }
        if (msg->message == WM_NCHITTEST) {
            if (!m_locked) {
                return false;
            }
            if (m_lockButtonRect.isEmpty()) {
                if (result) {
                    *result = HTTRANSPARENT;
                }
                return true;
            }
            POINT point{GET_X_LPARAM(msg->lParam), GET_Y_LPARAM(msg->lParam)};
            if (!ScreenToClient(m_hwnd, &point)) {
                return false;
            }
            const qreal dpr = std::max<qreal>(1.0, m_window->devicePixelRatio());
            const QPointF logicalPos(point.x / dpr, point.y / dpr);
            const bool overWindow = QRectF(QPointF(0, 0), QSizeF(m_window->size())).contains(logicalPos);
            const bool overLock = overWindow && m_lockButtonRect.contains(logicalPos);
            notifyHover(overWindow, overLock);
            if (overWindow && !m_leaveTimer.isActive()) {
                // HTTRANSPARENT 不会触发 WM_MOUSELEAVE，悬停期间短周期检查移出以隐藏锁图标。
                m_leaveTimer.start();
            }
            if (result) {
                *result = overLock ? HTCLIENT : HTTRANSPARENT;
            }
            return true;
        }
        return false;
    }

  private:
    void notifyHover(bool overWindow, bool overLock) {
        if (m_lastOverWindow == overWindow && m_lastOverLock == overLock) {
            return;
        }
        m_lastOverWindow = overWindow;
        m_lastOverLock = overLock;
        if (m_hoverCallback) {
            m_hoverCallback(overWindow, overLock);
        }
    }

    void pollHoverLeave() {
        if (!m_window || !m_window->isVisible() || !m_locked || m_lockButtonRect.isEmpty()) {
            m_leaveTimer.stop();
            if (!m_window || !m_window->isVisible() || m_lockButtonRect.isEmpty()) {
                notifyHover(false, false);
            }
            return;
        }
        const QPointF cursorPos(QCursor::pos());
        const QRectF windowRect(m_window->position(), m_window->size());
        if (!windowRect.contains(cursorPos)) {
            m_leaveTimer.stop();
            notifyHover(false, false);
            return;
        }
        const bool overLock = m_lockButtonRect.translated(m_window->position()).contains(cursorPos);
        notifyHover(true, overLock);
    }

    QPointer<QWindow> m_window;
    HoverCallback m_hoverCallback;
    HWND m_hwnd = nullptr;
    bool m_locked = true;
    bool m_lastOverWindow = false;
    bool m_lastOverLock = false;
    QRectF m_lockButtonRect;
    bool m_filterInstalled = false;
    QTimer m_leaveTimer;
};

}

std::unique_ptr<DesktopLyricsPlatform> createDesktopLyricsPlatform() {
    return std::make_unique<WindowsDesktopLyricsPlatform>();
}
