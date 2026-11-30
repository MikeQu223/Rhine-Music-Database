#include "DesktopLyricsWindow.h"
#include "DesktopLyricsView.h"
#ifdef Q_OS_WIN
#include <QPainter>
#include <QRasterWindow>
#include <QSurfaceFormat>
#else
#include <QPointF>
#include <QQuickWindow>
#endif
#include <QtGlobal>
#include <utility>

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

  protected:
    void paintEvent(QPaintEvent *) override {
        QPainter painter(this);
        painter.setCompositionMode(QPainter::CompositionMode_Source);
        painter.fillRect(QRect(QPoint(), size()), Qt::transparent);
        painter.setCompositionMode(QPainter::CompositionMode_SourceOver);
        DesktopLyrics::paintFrame(painter, m_glyphs, m_frame);
    }

  private:
    Glyphs *m_glyphs;
    DesktopLyrics::Frame m_frame;
};
#endif

DesktopLyricsWindow::DesktopLyricsWindow(Glyphs *glyphs, std::unique_ptr<DesktopLyricsPlatform> platform,
                                         QObject *parent)
    : QObject(parent), m_glyphs(glyphs), m_platform(std::move(platform)) {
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
    m_window->setFlags(Qt::Tool | Qt::FramelessWindowHint | Qt::WindowStaysOnTopHint |
                       Qt::WindowDoesNotAcceptFocus | Qt::WindowTransparentForInput |
                       Qt::NoDropShadowWindowHint);
#ifndef Q_OS_WIN
    // 透明必须在 show() 前设置；Qt 会据此把 surface format 的 alpha buffer 设为 8。
    m_window->setColor(Qt::transparent);
#endif
    m_window->resize(1, 1);
#ifndef Q_OS_WIN
    m_view = new DesktopLyricsView(m_glyphs, m_window->contentItem());
    m_view->setPosition(QPointF(0, 0));
    m_view->setSize(QSizeF(1, 1));
#endif
}

void DesktopLyricsWindow::show() {
    ensureCreated();
    if (m_window->isVisible()) {
        return;
    }
    m_window->show();
    // Qt 会按 Qt::Tool 恢复失焦隐藏，必须在 show() 之后重新应用平台属性。
    if (m_platform) {
        m_platform->attach(m_window.get());
    }
}

void DesktopLyricsWindow::hide() {
    if (m_window) {
        m_window->hide();
    }
}

void DesktopLyricsWindow::present(const DesktopLyrics::Frame &frame, const QPoint &topLeft) {
    ensureCreated();
    const int width = qMax(1, qRound(frame.size.width()));
    const int height = qMax(1, qRound(frame.size.height()));
    m_window->setGeometry(topLeft.x(), topLeft.y(), width, height);
#ifdef Q_OS_WIN
    m_window->setFrame(frame);
#else
    m_view->setSize(frame.size);
    m_view->setFrame(frame);
#endif
}
