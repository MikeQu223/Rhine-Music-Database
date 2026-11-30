#pragma once
#include "DesktopLyricsLayout.h"
#include <QMutex>
#include <QQuickPaintedItem>

class Glyphs;
class QPainter;

namespace DesktopLyrics {
void paintFrame(QPainter &painter, Glyphs *glyphs, const Frame &frame, bool locked,
                bool hoveredWindow, bool hoveredLock, bool dragging);
}

// 绘制
class DesktopLyricsView final : public QQuickPaintedItem {
  public:
    explicit DesktopLyricsView(Glyphs *glyphs, QQuickItem *parent = nullptr);
    void setFrame(const DesktopLyrics::Frame &frame);
    void setInteractionState(bool locked, bool hoveredWindow, bool hoveredLock, bool dragging);
    void paint(QPainter *painter) override;

  private:
    Glyphs *m_glyphs;
    mutable QMutex m_mutex;
    DesktopLyrics::Frame m_frame;
    bool m_locked = true;
    bool m_hoveredWindow = false;
    bool m_hoveredLock = false;
    bool m_dragging = false;
};
