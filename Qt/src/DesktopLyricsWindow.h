#pragma once
#include "DesktopLyricsLayout.h"
#include <QObject>
#include <QPoint>
#include <QRectF>
#include <QSizeF>
#include <functional>
#include <memory>

class DesktopLyricsView;
class Glyphs;
class QEvent;
class QQuickWindow;
class QWindow;

// 平台窗口属性与点击穿透控制
class DesktopLyricsPlatform {
  public:
    using HoverCallback = std::function<void(bool hoveredWindow, bool hoveredLock)>;

    virtual ~DesktopLyricsPlatform() = default;
    virtual void attach(QWindow *window) = 0;
    virtual void setHoverCallback(HoverCallback callback) = 0;
    virtual void setInteractionState(QWindow *window, bool locked, const QRectF &lockButtonRect) = 0;
};

std::unique_ptr<DesktopLyricsPlatform> createDesktopLyricsPlatform();

// 管理 QQuickWindow 的生命周期、几何、拖拽交互和视图
class DesktopLyricsWindow : public QObject {
    Q_OBJECT

  public:
    DesktopLyricsWindow(Glyphs *glyphs, std::unique_ptr<DesktopLyricsPlatform> platform,
                        QObject *parent = nullptr);
    ~DesktopLyricsWindow() override;
    void show();
    void hide();
    void present(const DesktopLyrics::Frame &frame, const QPoint &topLeft);
    void setLocked(bool locked);
    bool isDragging() const;

  signals:
    void visibleChanged(bool visible);
    void lockToggleRequested();
    void positionCommitted(const QPoint &anchorBottomCenter);

  protected:
    bool eventFilter(QObject *watched, QEvent *event) override;

  private:
    void ensureCreated();
    void syncInteractionState();
    void updateHoverState(bool hoveredWindow, bool hoveredLock);
    void updateCursor(const QPointF &localPos);
    QRect dragClampBoundsFor(const QPoint &cursorPos, const QPoint &candidateTopLeft) const;

    Glyphs *m_glyphs;
    std::unique_ptr<DesktopLyricsPlatform> m_platform;
    std::unique_ptr<QQuickWindow> m_window;
    DesktopLyricsView *m_view = nullptr;
    QSizeF m_frameSize{1, 1};
    QRectF m_lockButtonRect;
    bool m_locked = true;
    bool m_hoveredWindow = false;
    bool m_hoveredLock = false;
    bool m_pressedLock = false;
    bool m_dragging = false;
    QPoint m_dragOffset;
};
