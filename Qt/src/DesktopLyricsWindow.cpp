#include "DesktopLyricsWindow.h"
#include "DesktopLyricsView.h"
#include <QCursor>
#include <QEvent>
#include <QGuiApplication>
#include <QHoverEvent>
#include <QMouseEvent>
#include <QPointF>
#include <QQuickWindow>
#include <QScreen>
#include <QtGlobal>
#include <utility>

DesktopLyricsWindow::DesktopLyricsWindow(Glyphs *glyphs, std::unique_ptr<DesktopLyricsPlatform> platform,
                                         QObject *parent)
    : QObject(parent), m_glyphs(glyphs), m_platform(std::move(platform)) {
}

DesktopLyricsWindow::~DesktopLyricsWindow() = default;

void DesktopLyricsWindow::ensureCreated() {
    if (m_window) {
        return;
    }
    m_window = std::make_unique<QQuickWindow>();
    connect(m_window.get(), &QWindow::visibleChanged, this, &DesktopLyricsWindow::visibleChanged);
    // 不设置 Qt::WindowTransparentForInput，改由平台层按锁定状态和锁按钮区域控制穿透。
    m_window->setFlags(Qt::Tool | Qt::FramelessWindowHint | Qt::WindowStaysOnTopHint |
                       Qt::WindowDoesNotAcceptFocus | Qt::NoDropShadowWindowHint);
    // 透明必须在 show() 前设置；Qt 会据此把 surface format 的 alpha buffer 设为 8。
    m_window->setColor(Qt::transparent);
    m_window->resize(1, 1);
    m_window->installEventFilter(this);
    m_view = new DesktopLyricsView(m_glyphs, m_window->contentItem());
    m_view->setPosition(QPointF(0, 0));
    m_view->setSize(QSizeF(1, 1));
    m_view->setInteractionState(m_locked, m_hoveredLock, m_dragging);
}

void DesktopLyricsWindow::show() {
    ensureCreated();
    if (m_window->isVisible()) {
        syncInteractionState();
        return;
    }
    m_window->show();
    // Qt 会按 Qt::Tool 恢复失焦隐藏，必须在 show() 之后重新应用平台属性。
    if (m_platform) {
        m_platform->attach(m_window.get());
    }
    syncInteractionState();
}

void DesktopLyricsWindow::hide() {
    m_dragging = false;
    m_pressedLock = false;
    m_hoveredLock = false;
    if (m_window) {
        m_window->unsetCursor();
        m_window->hide();
    }
    if (m_view) {
        m_view->setInteractionState(m_locked, false, false);
    }
}

void DesktopLyricsWindow::present(const DesktopLyrics::Frame &frame, const QPoint &topLeft) {
    ensureCreated();
    const int width = qMax(1, qRound(frame.size.width()));
    const int height = qMax(1, qRound(frame.size.height()));
    m_frameSize = frame.size;
    m_lockButtonRect = DesktopLyrics::lockButtonRect(frame.size);
    // 拖拽过程中歌词切行只更新尺寸与内容，不把窗口拉回旧坐标。
    const QPoint targetTopLeft = m_dragging ? m_window->position() : topLeft;
    m_window->setGeometry(targetTopLeft.x(), targetTopLeft.y(), width, height);
    m_view->setSize(frame.size);
    m_view->setFrame(frame);
    syncInteractionState();
}

void DesktopLyricsWindow::setLocked(bool locked) {
    if (locked == m_locked) {
        return;
    }
    m_locked = locked;
    if (m_locked) {
        m_dragging = false;
        m_pressedLock = false;
    }
    syncInteractionState();
    if (m_window) {
        if (m_hoveredLock) {
            m_window->setCursor(Qt::PointingHandCursor);
        } else if (!m_locked) {
            m_window->setCursor(Qt::OpenHandCursor);
        } else {
            m_window->unsetCursor();
        }
    }
}

bool DesktopLyricsWindow::isDragging() const {
    return m_dragging;
}

void DesktopLyricsWindow::syncInteractionState() {
    if (m_view) {
        m_view->setInteractionState(m_locked, m_hoveredLock, m_dragging);
    }
    if (m_platform && m_window) {
        m_platform->setInteractionState(m_window.get(), m_locked, m_lockButtonRect);
    }
}

void DesktopLyricsWindow::updateCursor(const QPointF &localPos) {
    if (!m_window) {
        return;
    }
    if (m_lockButtonRect.contains(localPos)) {
        m_window->setCursor(Qt::PointingHandCursor);
        return;
    }
    if (!m_locked) {
        m_window->setCursor(m_dragging ? Qt::ClosedHandCursor : Qt::OpenHandCursor);
        return;
    }
    m_window->unsetCursor();
}

QRect DesktopLyricsWindow::dragClampBounds() const {
    QRect bounds;
    const auto screens = QGuiApplication::screens();
    for (QScreen *screen : screens) {
        if (screen) {
            bounds =
                bounds.isValid() ? bounds.united(screen->availableGeometry()) : screen->availableGeometry();
        }
    }
    if (!bounds.isValid()) {
        if (auto *primary = QGuiApplication::primaryScreen()) {
            bounds = primary->availableGeometry();
        }
    }
    return bounds;
}

bool DesktopLyricsWindow::eventFilter(QObject *watched, QEvent *event) {
    if (!m_window || watched != m_window.get()) {
        return QObject::eventFilter(watched, event);
    }

    switch (event->type()) {
    case QEvent::HoverMove: {
        const auto *hover = static_cast<QHoverEvent *>(event);
        const QPointF localPos = hover->position();
        m_hoveredLock = m_lockButtonRect.contains(localPos);
        if (m_view) {
            m_view->setInteractionState(m_locked, m_hoveredLock, m_dragging);
        }
        updateCursor(localPos);
        break;
    }
    case QEvent::HoverLeave:
    case QEvent::Leave: {
        if (!m_dragging) {
            m_hoveredLock = false;
            if (m_view) {
                m_view->setInteractionState(m_locked, false, false);
            }
            m_window->unsetCursor();
        }
        break;
    }
    case QEvent::MouseButtonPress: {
        const auto *mouse = static_cast<QMouseEvent *>(event);
        if (mouse->button() != Qt::LeftButton) {
            break;
        }
        const QPointF localPos = mouse->position();
        if (m_lockButtonRect.contains(localPos)) {
            m_pressedLock = true;
            m_hoveredLock = true;
            if (m_view) {
                m_view->setInteractionState(m_locked, true, false);
            }
            return true;
        }
        if (!m_locked) {
            m_dragging = true;
            m_dragOffset = mouse->globalPosition().toPoint() - m_window->position();
            if (m_view) {
                m_view->setInteractionState(m_locked, false, true);
            }
            updateCursor(localPos);
            return true;
        }
        break;
    }
    case QEvent::MouseMove: {
        const auto *mouse = static_cast<QMouseEvent *>(event);
        const QPointF localPos = mouse->position();
        if (m_dragging) {
            QPoint nextTopLeft = mouse->globalPosition().toPoint() - m_dragOffset;
            const QRect bounds = dragClampBounds();
            if (bounds.isValid()) {
                nextTopLeft = DesktopLyrics::clampTopLeft(nextTopLeft, m_frameSize, bounds);
            }
            m_window->setPosition(nextTopLeft);
            return true;
        }
        m_hoveredLock = m_lockButtonRect.contains(localPos);
        if (m_view) {
            m_view->setInteractionState(m_locked, m_hoveredLock, false);
        }
        updateCursor(localPos);
        break;
    }
    case QEvent::MouseButtonRelease: {
        const auto *mouse = static_cast<QMouseEvent *>(event);
        if (mouse->button() != Qt::LeftButton) {
            break;
        }
        const QPointF localPos = mouse->position();
        if (m_pressedLock) {
            m_pressedLock = false;
            m_hoveredLock = m_lockButtonRect.contains(localPos);
            if (m_view) {
                m_view->setInteractionState(m_locked, m_hoveredLock, false);
            }
            if (m_hoveredLock) {
                emit lockToggleRequested();
            }
            return true;
        }
        if (m_dragging) {
            m_dragging = false;
            m_hoveredLock = m_lockButtonRect.contains(localPos);
            if (m_view) {
                m_view->setInteractionState(m_locked, m_hoveredLock, false);
            }
            updateCursor(localPos);
            emit positionCommitted(DesktopLyrics::anchorFromTopLeft(m_window->position(), m_frameSize));
            return true;
        }
        break;
    }
    default:
        break;
    }

    return QObject::eventFilter(watched, event);
}
