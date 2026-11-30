#include "DesktopLyricsWindow.h"
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#include <QCoreApplication>
#include <QCursor>
#include <QDebug>
#include <QEvent>
#include <QPointer>
#include <QWindow>
#include <memory>

namespace {

class MacDesktopLyricsPlatform final : public DesktopLyricsPlatform {
  public:
    ~MacDesktopLyricsPlatform() override {
        *m_alive = false;
        removeMonitors();
    }

    void attach(QWindow *window) override {
        if (!window) {
            return;
        }
        m_window = window;
        NSView *view = (__bridge NSView *)(reinterpret_cast<void *>(window->winId()));
        NSWindow *panel = view.window;
        if (!panel) {
            qWarning() << "Desktop lyrics: native window is not available";
            return;
        }

        // 透明 shaped 窗口由 AppKit 自己合成，不能依赖 Qt 的默认不透明层。
        panel.opaque = NO;
        panel.backgroundColor = NSColor.clearColor;
        panel.hasShadow = NO;
        panel.level = NSFloatingWindowLevel;
        // 跨 Space 与全屏应用显示；Stationary 避免 Mission Control 把歌词窗口带走。
        panel.collectionBehavior =
            NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary |
            NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
        panel.hidesOnDeactivate = NO;
        panel.releasedWhenClosed = NO;
        panel.excludedFromWindowsMenu = YES;
        panel.movableByWindowBackground = NO;
        if ([panel isKindOfClass:[NSPanel class]]) {
            NSPanel *lyricsPanel = (NSPanel *)panel;
            // 非激活面板允许点击锁图标或拖拽窗口时不抢占前台应用焦点。
            lyricsPanel.styleMask |= NSWindowStyleMaskNonactivatingPanel;
            lyricsPanel.becomesKeyOnlyIfNeeded = YES;
        }
        view.wantsLayer = YES;
        view.layer.opaque = NO;

        installMonitors();
        updateMousePassthrough();
    }

    void setHoverCallback(HoverCallback callback) override {
        m_hoverCallback = std::move(callback);
    }

    void setInteractionState(QWindow *window, bool locked, const QRectF &lockButtonRect) override {
        m_window = window;
        m_locked = locked;
        m_lockButtonRect = lockButtonRect;
        updateMousePassthrough();
    }

  private:
    void installMonitors() {
        if (m_globalMonitor || m_localMonitor) {
            return;
        }
        std::weak_ptr<bool> alive = m_alive;
        // 监听指针移动，在锁定状态下仅当光标移入锁图标区域时短暂关闭穿透以允许点击解锁。
        m_globalMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskMouseMoved
                                                                 handler:^(NSEvent *) {
                                                                   if (!alive.expired()) {
                                                                       updateMousePassthrough();
                                                                   }
                                                                 }];
        m_localMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMouseMoved
                                                               handler:^NSEvent *(NSEvent *event) {
                                                                 if (!alive.expired()) {
                                                                     updateMousePassthrough();
                                                                 }
                                                                 return event;
                                                               }];
    }

    void removeMonitors() {
        if (m_globalMonitor) {
            [NSEvent removeMonitor:m_globalMonitor];
            m_globalMonitor = nil;
        }
        if (m_localMonitor) {
            [NSEvent removeMonitor:m_localMonitor];
            m_localMonitor = nil;
        }
    }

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

    void updateMousePassthrough() {
        if (!m_window || !m_window->isVisible()) {
            notifyHover(false, false);
            return;
        }
        NSView *view = (__bridge NSView *)(reinterpret_cast<void *>(m_window->winId()));
        NSWindow *panel = view ? view.window : nil;
        if (!panel) {
            return;
        }

        const QPointF cursorPos(QCursor::pos());
        const QRectF windowRect(m_window->position(), m_window->size());
        const bool overWindow = !m_lockButtonRect.isEmpty() && windowRect.contains(cursorPos);
        const QRectF globalLockRect = m_lockButtonRect.translated(m_window->position());
        const bool overLock = overWindow && globalLockRect.contains(cursorPos);

        BOOL shouldIgnore = NO;
        if (m_locked) {
            shouldIgnore = overLock ? NO : YES;
        }

        const BOOL wasIgnoring = panel.ignoresMouseEvents;
        if (wasIgnoring != shouldIgnore) {
            panel.ignoresMouseEvents = shouldIgnore;
        }
        notifyHover(overWindow, overLock);
    }

    QPointer<QWindow> m_window;
    HoverCallback m_hoverCallback;
    bool m_locked = true;
    bool m_lastOverWindow = false;
    bool m_lastOverLock = false;
    QRectF m_lockButtonRect;
    id m_globalMonitor = nil;
    id m_localMonitor = nil;
    std::shared_ptr<bool> m_alive = std::make_shared<bool>(true);
};

}

std::unique_ptr<DesktopLyricsPlatform> createDesktopLyricsPlatform() {
    return std::make_unique<MacDesktopLyricsPlatform>();
}
