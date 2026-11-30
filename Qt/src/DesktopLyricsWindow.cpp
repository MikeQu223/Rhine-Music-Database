#include "DesktopLyricsWindow.h"
#include "DesktopLyricsView.h"
#include <QCursor>
#include <QEvent>
#include <QGuiApplication>
#include <QHoverEvent>
#include <QMouseEvent>
#include <QPointF>
#include <QScreen>
#include <QtGlobal>
#include <utility>

#ifdef Q_OS_WIN
#include <QPainter>
#include <QRasterWindow>
#include <QSurfaceFormat>
#else
#include <QQuickWindow>
#endif

#ifdef Q_OS_WIN
// Windows 的 Qt Quick 交换链不保证桌面逐像素透明，光栅窗口交由系统合成 ARGB。
class DesktopLyricsRasterWindow final : public QRasterWindow {
  public:
    explicit DesktopLyricsRasterWindow(Glyphs *glyphs) : m_glyphs(glyphs) {
        auto surfaceFormat = requestedFormat();
        surfaceFormat.setAlphaBufferSize(8);
        setFormat(surfaceFormat);
    }

    void setFrame(const DesktopLyrics::Frame &frame) {
        m_frame = frame;
        update();
    }

    void setInteractionState(bool locked, bool hoveredWindow, bool hoveredLock, bool dragging) {
        if (m_locked == locked && m_hoveredWindow == hoveredWindow && m_hoveredLock == hoveredLock &&
            m_dragging == dragging) {
            return;
        }
        m_locked = locked;
        m_hoveredWindow = hoveredWindow;
        m_hoveredLock = hoveredLock;
        m_dragging = dragging;
        update();
    }

  protected:
    void paintEvent(QPaintEvent *) override {
        QPainter painter(this);
        painter.setCompositionMode(QPainter::CompositionMode_Source);
        painter.fillRect(QRect(QPoint(), size()), Qt::transparent);
        painter.setCompositionMode(QPainter::CompositionMode_SourceOver);
        DesktopLyrics::paintFrame(painter, m_glyphs, m_frame, m_locked, m_hoveredWindow, m_hoveredLock,
                                  m_dragging);
    }

  private:
    Glyphs *m_glyphs;
    DesktopLyrics::Frame m_frame;
    bool m_locked = true;
    bool m_hoveredWindow = false;
    bool m_hoveredLock = false;
    bool m_dragging = false;
};
#endif

DesktopLyricsWindow::DesktopLyricsWindow(Glyphs *glyphs, std::unique_ptr<DesktopLyricsPlatform> platform,
                                         QObject *parent)
    : QObject(parent), m_glyphs(glyphs), m_platform(std::move(platform)) {
    if (m_platform) {
        m_platform->setHoverCallback(
            [this](bool hoveredWindow, bool hoveredLock) { updateHoverState(hoveredWindow, hoveredLock); });
    }
}

DesktopLyricsWindow::~DesktopLyricsWindow() = default;

void DesktopLyricsWindow::ensureCreated() {
    if (m_window) {
        return;
    }
#ifdef Q_OS_WIN
    m_window = std::make_unique<DesktopLyricsRasterWindow>(m_glyphs);
#else
    m_window = std::make_unique<QQuickWindow>();
#endif
    connect(m_window.get(), &QWindow::visibleChanged, this, &DesktopLyricsWindow::visibleChanged);
    // 不设置 Qt::WindowTransparentForInput，改由平台层按锁定状态和锁按钮区域控制穿透。
    m_window->setFlags(Qt::Tool | Qt::FramelessWindowHint | Qt::WindowStaysOnTopHint |
                       Qt::WindowDoesNotAcceptFocus | Qt::NoDropShadowWindowHint);
#ifndef Q_OS_WIN
    // 透明必须在 show() 前设置；Qt 会据此把 surface format 的 alpha buffer 设为 8。
    m_window->setColor(Qt::transparent);
#endif
    m_window->resize(1, 1);
    m_window->installEventFilter(this);
#ifndef Q_OS_WIN
    m_view = new DesktopLyricsView(m_glyphs, m_window->contentItem());
    m_view->setPosition(QPointF(0, 0));
    m_view->setSize(QSizeF(1, 1));
#endif
    updateInteractionVisuals(m_hoveredWindow, m_hoveredLock, m_dragging);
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
    m_hoveredWindow = false;
    m_hoveredLock = false;
    if (m_window) {
        m_window->unsetCursor();
        m_window->hide();
    }
    updateInteractionVisuals(false, false, false);
    if (m_platform && m_window) {
        m_platform->setInteractionState(m_window.get(), m_locked, QRectF{});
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
#ifdef Q_OS_WIN
    m_window->setFrame(frame);
#else
    m_view->setSize(frame.size);
    m_view->setFrame(frame);
#endif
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
    updateInteractionVisuals(m_hoveredWindow, m_hoveredLock, m_dragging);
    if (m_platform && m_window) {
        m_platform->setInteractionState(m_window.get(), m_locked, m_lockButtonRect);
    }
}

void DesktopLyricsWindow::updateHoverState(bool hoveredWindow, bool hoveredLock) {
    if (m_dragging) {
        return;
    }
    if (m_hoveredWindow == hoveredWindow && m_hoveredLock == hoveredLock) {
        return;
    }
    m_hoveredWindow = hoveredWindow;
    m_hoveredLock = hoveredLock;
    updateInteractionVisuals(m_hoveredWindow, m_hoveredLock, m_dragging);
    if (m_window) {
        if (m_hoveredLock) {
            m_window->setCursor(Qt::PointingHandCursor);
        } else if (!m_locked && m_hoveredWindow) {
            m_window->setCursor(Qt::OpenHandCursor);
        } else {
            m_window->unsetCursor();
        }
    }
}

void DesktopLyricsWindow::updateInteractionVisuals(bool hoveredWindow, bool hoveredLock, bool dragging) {
#ifdef Q_OS_WIN
    if (m_window) {
        m_window->setInteractionState(m_locked, hoveredWindow, hoveredLock, dragging);
    }
#else
    if (m_view) {
        m_view->setInteractionState(m_locked, hoveredWindow, hoveredLock, dragging);
    }
#endif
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

QRect DesktopLyricsWindow::dragClampBoundsFor(const QPoint &cursorPos, const QPoint &candidateTopLeft) const {
    const auto screens = QGuiApplication::screens();
    QVector<QRect> geometries;
    QVector<QRect> availables;
    geometries.reserve(screens.size());
    availables.reserve(screens.size());
    for (QScreen *screen : screens) {
        if (screen) {
            geometries.append(screen->geometry());
            availables.append(screen->availableGeometry());
        }
    }
    const QRect candidateRect(
        candidateTopLeft, QSize(qMax(1, qRound(m_frameSize.width())), qMax(1, qRound(m_frameSize.height()))));
    const QRect targetBounds =
        DesktopLyrics::targetBoundsForDrag(cursorPos, candidateRect, geometries, availables);
    if (targetBounds.isValid()) {
        return targetBounds;
    }
    if (auto *primary = QGuiApplication::primaryScreen()) {
        return primary->availableGeometry();
    }
    return {};
}

bool DesktopLyricsWindow::eventFilter(QObject *watched, QEvent *event) {
    if (!m_window || watched != m_window.get()) {
        return QObject::eventFilter(watched, event);
    }

    switch (event->type()) {
    case QEvent::HoverMove: {
        const auto *hover = static_cast<QHoverEvent *>(event);
        const QPointF localPos = hover->position();
        m_hoveredWindow = true;
        m_hoveredLock = m_lockButtonRect.contains(localPos);
        updateInteractionVisuals(m_hoveredWindow, m_hoveredLock, m_dragging);
        updateCursor(localPos);
        break;
    }
    case QEvent::HoverLeave:
    case QEvent::Leave: {
        if (!m_dragging) {
            m_hoveredWindow = false;
            m_hoveredLock = false;
            updateInteractionVisuals(false, false, false);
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
            m_hoveredWindow = true;
            m_hoveredLock = true;
            updateInteractionVisuals(true, true, false);
            return true;
        }
        if (!m_locked) {
            m_dragging = true;
            m_hoveredWindow = true;
            m_dragOffset = mouse->globalPosition().toPoint() - m_window->position();
            updateInteractionVisuals(true, false, true);
            updateCursor(localPos);
            return true;
        }
        break;
    }
    case QEvent::MouseMove: {
        const auto *mouse = static_cast<QMouseEvent *>(event);
        const QPointF localPos = mouse->position();
        if (m_dragging) {
            const QPoint cursorPos = mouse->globalPosition().toPoint();
            QPoint nextTopLeft = cursorPos - m_dragOffset;
            const QRect bounds = dragClampBoundsFor(cursorPos, nextTopLeft);
            if (bounds.isValid()) {
                nextTopLeft = DesktopLyrics::clampTopLeft(nextTopLeft, m_frameSize, bounds);
            }
            m_window->setPosition(nextTopLeft);
            return true;
        }
        m_hoveredWindow = true;
        m_hoveredLock = m_lockButtonRect.contains(localPos);
        updateInteractionVisuals(m_hoveredWindow, m_hoveredLock, false);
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
            m_hoveredWindow = QRectF(QPointF(0, 0), m_frameSize).contains(localPos);
            m_hoveredLock = m_lockButtonRect.contains(localPos);
            updateInteractionVisuals(m_hoveredWindow, m_hoveredLock, false);
            if (m_hoveredLock) {
                emit lockToggleRequested();
            }
            return true;
        }
        if (m_dragging) {
            m_dragging = false;
            m_hoveredWindow = QRectF(QPointF(0, 0), m_frameSize).contains(localPos);
            m_hoveredLock = m_lockButtonRect.contains(localPos);
            updateInteractionVisuals(m_hoveredWindow, m_hoveredLock, false);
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
