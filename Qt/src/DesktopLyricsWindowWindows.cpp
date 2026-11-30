#include "DesktopLyricsWindow.h"
#include <QAbstractNativeEventFilter>
#include <QByteArray>
#include <QCoreApplication>
#include <QDebug>
#include <QPointer>
#include <QWindow>
#include <algorithm>
#include <memory>
#include <qt_windows.h>
#include <windowsx.h>

namespace {

class WindowsDesktopLyricsPlatform final : public DesktopLyricsPlatform, public QAbstractNativeEventFilter {
  public:
    ~WindowsDesktopLyricsPlatform() override {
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

    void setInteractionState(QWindow *window, bool locked, const QRectF &lockButtonRect) override {
        m_window = window;
        if (m_window) {
            m_hwnd = reinterpret_cast<HWND>(m_window->winId());
        }
        m_locked = locked;
        m_lockButtonRect = lockButtonRect;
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
            if (result) {
                *result = m_lockButtonRect.contains(logicalPos) ? HTCLIENT : HTTRANSPARENT;
            }
            return true;
        }
        return false;
    }

  private:
    QPointer<QWindow> m_window;
    HWND m_hwnd = nullptr;
    bool m_locked = true;
    QRectF m_lockButtonRect;
    bool m_filterInstalled = false;
};

}

std::unique_ptr<DesktopLyricsPlatform> createDesktopLyricsPlatform() {
    return std::make_unique<WindowsDesktopLyricsPlatform>();
}
