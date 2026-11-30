#include "DesktopLyricsView.h"
#include "Glyphs.h"
#include <QColor>
#include <QPainter>
#include <QPainterPath>
#include <QPen>
#include <QPointF>
#include <algorithm>
#include <array>
#include <cmath>

namespace {

const QColor FallbackColor(0xF5, 0xF6, 0xF2);
const QColor FallbackOutline(0, 0, 0);
constexpr double OutlineOpacity = 0.72;
constexpr int OutlineDirections = 16;

const std::array<QPointF, OutlineDirections> &outlineDirections() {
    static const auto directions = [] {
        std::array<QPointF, OutlineDirections> values;
        for (int index = 0; index < OutlineDirections; ++index) {
            const double angle = 2.0 * std::acos(-1.0) * index / OutlineDirections;
            values[index] = QPointF(std::cos(angle), std::sin(angle));
        }
        return values;
    }();
    return directions;
}

QColor colorOr(const QString &value, const QColor &fallback) {
    const QColor color(value);
    return color.isValid() ? color : fallback;
}

void paintRow(QPainter &painter, Glyphs *glyphs, const QString &text, double x, double y, double size,
              const QString &weight, const QColor &color, double outline, const QColor &outlineColor) {
    if (!glyphs) {
        return;
    }
    if (outline > 0.01) {
        QColor stroke = outlineColor;
        stroke.setAlphaF(OutlineOpacity);
        for (const auto &direction : outlineDirections()) {
            glyphs->text(painter, text, x + direction.x() * outline, y + direction.y() * outline, size,
                           weight, 0, stroke);
        }
    }
    glyphs->text(painter, text, x, y, size, weight, 0, color);
}

void paintLockButton(QPainter &painter, const QRectF &rect, bool locked, bool hovered) {
    painter.save();

    QColor fillColor;
    QColor borderColor;
    QColor iconColor;
    if (!locked) {
        fillColor = hovered ? QColor(0xD5, 0xA3, 0x48, 72) : QColor(24, 26, 30, 175);
        borderColor = QColor(0xD5, 0xA3, 0x48, hovered ? 245 : 190);
        iconColor = QColor(0xE8, 0xBC, 0x67, 250);
    } else if (hovered) {
        fillColor = QColor(16, 18, 22, 205);
        borderColor = QColor(0xF5, 0xF6, 0xF2, 185);
        iconColor = QColor(0xF5, 0xF6, 0xF2, 250);
    } else {
        fillColor = QColor(16, 18, 22, 148);
        borderColor = QColor(0xF5, 0xF6, 0xF2, 108);
        iconColor = QColor(0xF5, 0xF6, 0xF2, 210);
    }

    painter.setBrush(fillColor);
    painter.setPen(QPen(borderColor, 1.0));
    painter.drawRoundedRect(rect.adjusted(0.5, 0.5, -0.5, -0.5), 7.0, 7.0);

    const double cx = rect.center().x();
    const double cy = rect.center().y();

    // 绘制锁环：锁定时闭合在锁体上方，解锁时右侧抬起表示可拖拽。
    QPen shacklePen(iconColor, 1.6, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin);
    painter.setPen(shacklePen);
    painter.setBrush(Qt::NoBrush);
    QPainterPath shackle;
    if (locked) {
        shackle.moveTo(cx - 3.2, cy - 0.5);
        shackle.lineTo(cx - 3.2, cy - 3.2);
        shackle.arcTo(QRectF(cx - 3.2, cy - 6.4, 6.4, 6.4), 180.0, -180.0);
        shackle.lineTo(cx + 3.2, cy - 0.5);
    } else {
        shackle.moveTo(cx - 3.2, cy - 0.5);
        shackle.lineTo(cx - 3.2, cy - 3.8);
        shackle.arcTo(QRectF(cx - 3.2, cy - 7.0, 6.4, 6.4), 180.0, -150.0);
    }
    painter.drawPath(shackle);

    // 绘制锁体与中心锁孔。
    const QRectF body(cx - 5.2, cy - 0.8, 10.4, 7.6);
    painter.setPen(Qt::NoPen);
    painter.setBrush(iconColor);
    painter.drawRoundedRect(body, 2.0, 2.0);

    painter.setBrush(fillColor.alpha() > 140 ? QColor(16, 18, 22, 230) : QColor(16, 18, 22, 180));
    painter.drawEllipse(QPointF(cx, body.center().y()), 1.2, 1.2);

    painter.restore();
}

}

DesktopLyricsView::DesktopLyricsView(Glyphs *glyphs, QQuickItem *parent)
    : QQuickPaintedItem(parent), m_glyphs(glyphs) {
    setOpaquePainting(false);
    setAntialiasing(true);
}

void DesktopLyricsView::setFrame(const DesktopLyrics::Frame &frame) {
    {
        const QMutexLocker locker(&m_mutex);
        m_frame = frame;
    }
    update();
}

void DesktopLyricsView::setInteractionState(bool locked, bool hoveredWindow, bool hoveredLock,
                                            bool dragging) {
    bool changed = false;
    {
        const QMutexLocker locker(&m_mutex);
        if (m_locked != locked || m_hoveredWindow != hoveredWindow || m_hoveredLock != hoveredLock ||
            m_dragging != dragging) {
            m_locked = locked;
            m_hoveredWindow = hoveredWindow;
            m_hoveredLock = hoveredLock;
            m_dragging = dragging;
            changed = true;
        }
    }
    if (changed) {
        update();
    }
}

void DesktopLyricsView::paint(QPainter *painter) {
    DesktopLyrics::Frame frame;
    bool locked = true;
    bool hoveredWindow = false;
    bool hoveredLock = false;
    bool dragging = false;
    {
        const QMutexLocker locker(&m_mutex);
        frame = m_frame;
        locked = m_locked;
        hoveredWindow = m_hoveredWindow;
        hoveredLock = m_hoveredLock;
        dragging = m_dragging;
    }
    DesktopLyrics::paintFrame(*painter, m_glyphs, frame, locked, hoveredWindow, hoveredLock, dragging);
}

void DesktopLyrics::paintFrame(QPainter &painter, Glyphs *glyphs, const Frame &frame, bool locked,
                              bool hoveredWindow, bool hoveredLock, bool dragging) {
    if (frame.lineRows.isEmpty()) {
        return;
    }

    const QColor lineColor = colorOr(frame.style.lineColor, FallbackColor);
    const QColor translationColor = colorOr(frame.style.translationColor, FallbackColor);
    const QColor lineOutline = colorOr(frame.style.lineOutlineColor, FallbackOutline);
    const QColor translationOutline = colorOr(frame.style.translationOutlineColor, FallbackOutline);

    painter.setRenderHint(QPainter::Antialiasing);
    painter.setRenderHint(QPainter::TextAntialiasing);

    // 解锁后绘制半透明容器与边框，提示当前区域可直接拖动调整位置。
    if (!locked) {
        painter.save();
        const QRectF container(0.5, 0.5, std::max(0.0, frame.size.width() - 1.0),
                               std::max(0.0, frame.size.height() - 1.0));
        painter.setBrush(QColor(16, 18, 22, dragging ? 168 : 132));
        const QColor borderColor = dragging ? QColor(0xD5, 0xA3, 0x48, 225) : QColor(0xF5, 0xF6, 0xF2, 72);
        painter.setPen(QPen(borderColor, 1.0));
        painter.drawRoundedRect(container, 12.0, 12.0);
        painter.restore();
    }

    painter.save();
    const double baseOpacity = std::clamp(frame.style.opacity, 0.0, 1.0);
    painter.setOpacity(frame.isPlaceholder ? baseOpacity * 0.72 : baseOpacity);
    double y = frame.style.verticalPadding;
    for (const auto &row : frame.lineRows) {
        const double x = (frame.size.width() - row.width) / 2;
        paintRow(painter, glyphs, row.text, x, y, frame.style.lineSize, frame.style.lineWeight, lineColor,
                 frame.style.lineOutline, lineOutline);
        y += frame.style.lineHeight;
    }
    if (!frame.translationRows.isEmpty()) {
        y += frame.style.translationGap;
        for (const auto &row : frame.translationRows) {
            const double x = (frame.size.width() - row.width) / 2;
            paintRow(painter, glyphs, row.text, x, y, frame.style.translationSize, frame.style.translationWeight,
                     translationColor, frame.style.translationOutline, translationOutline);
            y += frame.style.translationHeight;
        }
    }
    painter.restore();

    // 锁定状态下仅鼠标移到歌词区域上时显示锁图标，其余时间隐藏；解锁态常驻显示便于重新锁定。
    const bool showLockButton = !locked || hoveredWindow || hoveredLock;
    const QRectF lockRect = DesktopLyrics::lockButtonRect(frame.size);
    if (showLockButton && !lockRect.isEmpty()) {
        paintLockButton(painter, lockRect, locked, hoveredLock);
    }
}
