#include "DesktopLyricsLayout.h"
#include <QJsonArray>
#include <QtGlobal>
#include <algorithm>
#include <cmath>
#include <limits>

namespace {

QString ellipsisRow(const QString &row, const DesktopLyrics::TextMetrics &metrics, double limit, double size,
                    const QString &weight) {
    const QString suffix = QStringLiteral("…");
    QString visible = row;
    while (!visible.isEmpty() && metrics.width(visible + suffix, size, weight) > limit) {
        visible.chop(1);
    }
    return visible + suffix;
}

QStringList fitRows(QStringList rows, int maximum, const DesktopLyrics::TextMetrics &metrics, double limit,
                    double size, const QString &weight) {
    if (maximum <= 0) {
        return {};
    }
    if (rows.size() <= maximum) {
        return rows;
    }
    rows = rows.mid(0, maximum);
    rows.last() = ellipsisRow(rows.last(), metrics, limit, size, weight);
    return rows;
}

QVector<DesktopLyrics::Row> measureRows(const QStringList &rows, const DesktopLyrics::TextMetrics &metrics,
                                        double size, const QString &weight) {
    QVector<DesktopLyrics::Row> measured;
    measured.reserve(rows.size());
    for (const auto &row : rows) {
        measured.append({row, metrics.width(row, size, weight)});
    }
    return measured;
}

}

namespace DesktopLyrics {

std::optional<Content> contentAt(const QJsonObject &document, int index) {
    if (document.value("timing").toString() == QLatin1String("none")) {
        return std::nullopt;
    }
    const auto lines = document.value("lines").toArray();
    if (index < 0 || index >= lines.size()) {
        return std::nullopt;
    }
    const auto line = lines.at(index).toObject();
    auto text = line.value("text").toString().trimmed();
    if (text.isEmpty()) {
        text = QStringLiteral("•••");
    }
    return Content{text, line.value("translation").toString().trimmed()};
}

Frame buildFrame(const Content &content, const TextMetrics &metrics, double availableWidth,
                 const Style &style) {
    const double width = std::max(1.0, std::min(style.maximumWidth, availableWidth - style.horizontalMargin));
    const double horizontalPadding = std::max(style.horizontalPadding, MinimumHorizontalPadding);
    const double textWidth = std::max(1.0, width - horizontalPadding * 2);
    const auto lineRows =
        fitRows(metrics.wrap(content.text, textWidth, style.lineSize, style.lineWeight),
                style.maximumLineRows, metrics, textWidth, style.lineSize, style.lineWeight);
    QStringList translationRows;
    if (!content.translation.isEmpty()) {
        translationRows = fitRows(
            metrics.wrap(content.translation, textWidth, style.translationSize, style.translationWeight),
            style.maximumTranslationRows, metrics, textWidth, style.translationSize, style.translationWeight);
    }

    Frame frame;
    frame.style = style;
    frame.lineRows = measureRows(lineRows, metrics, style.lineSize, style.lineWeight);
    frame.translationRows =
        measureRows(translationRows, metrics, style.translationSize, style.translationWeight);
    double height = style.verticalPadding * 2 + frame.lineRows.size() * style.lineHeight;
    if (!frame.translationRows.isEmpty()) {
        height += style.translationGap + frame.translationRows.size() * style.translationHeight;
    }
    height = std::max(height, LockButtonMargin * 2 + LockButtonSize);
    frame.size = QSizeF(width, height);
    return frame;
}

Style styleFor(const Appearance &appearance) {
    Style style;
    style.lineSize = std::clamp(appearance.lineSize, MinimumLineSize, MaximumLineSize);
    style.translationSize =
        std::clamp(appearance.translationSize, MinimumTranslationSize, MaximumTranslationSize);
    const double scale = style.lineSize / double(DefaultLineSize);
    style.lineHeight = std::round(style.lineSize * 1.375);
    style.translationHeight = std::round(style.translationSize * 1.45);
    style.horizontalPadding *= scale;
    style.verticalPadding *= scale;
    style.translationGap *= scale;
    style.lineColor = appearance.lineColor;
    style.translationColor = appearance.translationColor;
    style.lineWeight = appearance.lineWeight;
    style.translationWeight = appearance.translationWeight;
    style.lineOutline = std::clamp(appearance.lineOutline, 0.0, MaximumOutline);
    style.translationOutline = std::clamp(appearance.translationOutline, 0.0, MaximumOutline);
    style.lineOutlineColor = appearance.lineOutlineColor;
    style.translationOutlineColor = appearance.translationOutlineColor;
    style.opacity = std::clamp(appearance.opacity, MinimumOpacity, MaximumOpacity) / 100.0;
    return style;
}

QPoint clampTopLeft(const QPoint &topLeft, const QSizeF &size, const QRect &bounds) {
    const int width = std::max(1, qRound(size.width()));
    const int height = std::max(1, qRound(size.height()));
    // 窗口比目标区域大时贴住左上角，顺序保持先取上限再取下限。
    const int x =
        std::clamp(topLeft.x(), bounds.x(), std::max(bounds.x(), bounds.x() + bounds.width() - width));
    const int y =
        std::clamp(topLeft.y(), bounds.y(), std::max(bounds.y(), bounds.y() + bounds.height() - height));
    return {x, y};
}

QPoint placeBottomCenter(const QSizeF &size, const QRect &available, const Style &style) {
    const int width = std::max(1, qRound(size.width()));
    const int height = std::max(1, qRound(size.height()));
    const int x = available.x() + (available.width() - width) / 2;
    const int y = available.y() + available.height() - qRound(style.bottomMargin) - height;
    return clampTopLeft({x, y}, size, available);
}

QPoint placeAtAnchor(const QSizeF &size, const QPoint &anchorBottomCenter, const QRect &available) {
    const int width = std::max(1, qRound(size.width()));
    const int height = std::max(1, qRound(size.height()));
    const int x = anchorBottomCenter.x() - width / 2;
    const int y = anchorBottomCenter.y() - height;
    return clampTopLeft({x, y}, size, available);
}

QPoint anchorFromTopLeft(const QPoint &topLeft, const QSizeF &size) {
    const int width = std::max(1, qRound(size.width()));
    const int height = std::max(1, qRound(size.height()));
    return {topLeft.x() + width / 2, topLeft.y() + height};
}

int screenIndexForAnchor(const QPoint &anchorBottomCenter, const QVector<QRect> &screenGeometries) {
    // 锚点位于窗口底边，先向上偏移 1px 落入窗口内部，避免贴屏幕底边时刚好越过 QRect::bottom()。
    const QPoint interiorProbe(anchorBottomCenter.x(), anchorBottomCenter.y() - 1);
    for (int index = 0; index < screenGeometries.size(); ++index) {
        if (screenGeometries.at(index).contains(interiorProbe)) {
            return index;
        }
    }
    for (int index = 0; index < screenGeometries.size(); ++index) {
        if (screenGeometries.at(index).contains(anchorBottomCenter)) {
            return index;
        }
    }
    return -1;
}

QRect targetBoundsForDrag(const QPoint &cursorPos, const QRect &candidateRect,
                          const QVector<QRect> &screenGeometries, const QVector<QRect> &availableGeometries) {
    const int count = std::min(screenGeometries.size(), availableGeometries.size());
    if (count <= 0) {
        return {};
    }

    for (int index = 0; index < count; ++index) {
        if (screenGeometries.at(index).contains(cursorPos)) {
            return availableGeometries.at(index);
        }
    }

    int bestOverlapIndex = -1;
    qint64 bestOverlapArea = 0;
    for (int index = 0; index < count; ++index) {
        const QRect overlap = screenGeometries.at(index).intersected(candidateRect);
        if (!overlap.isEmpty()) {
            const qint64 area = qint64(overlap.width()) * qint64(overlap.height());
            if (area > bestOverlapArea) {
                bestOverlapArea = area;
                bestOverlapIndex = index;
            }
        }
    }
    if (bestOverlapIndex >= 0) {
        return availableGeometries.at(bestOverlapIndex);
    }

    const auto axisDistance = [](int value, int low, int high) {
        if (value < low) {
            return low - value;
        }
        if (value > high) {
            return value - high;
        }
        return 0;
    };

    int nearestIndex = 0;
    qint64 nearestDistance = std::numeric_limits<qint64>::max();
    for (int index = 0; index < count; ++index) {
        const QRect &rect = screenGeometries.at(index);
        const int dx = axisDistance(cursorPos.x(), rect.left(), rect.right());
        const int dy = axisDistance(cursorPos.y(), rect.top(), rect.bottom());
        const qint64 distance = qint64(dx) * dx + qint64(dy) * dy;
        if (distance < nearestDistance) {
            nearestDistance = distance;
            nearestIndex = index;
        }
    }
    return availableGeometries.at(nearestIndex);
}

std::optional<QPoint> parsePosition(const QString &value) {
    const auto trimmed = value.trimmed();
    if (trimmed.isEmpty()) {
        return std::nullopt;
    }
    const auto parts = trimmed.split(',');
    if (parts.size() != 2) {
        return std::nullopt;
    }
    bool xOk = false;
    bool yOk = false;
    const int x = parts.at(0).trimmed().toInt(&xOk);
    const int y = parts.at(1).trimmed().toInt(&yOk);
    if (!xOk || !yOk) {
        return std::nullopt;
    }
    return QPoint{x, y};
}

QString formatPosition(const QPoint &anchorBottomCenter) {
    return QString::number(anchorBottomCenter.x()) + QLatin1Char(',') +
           QString::number(anchorBottomCenter.y());
}

QRectF lockButtonRect(const QSizeF &frameSize) {
    const double minimumExtent = LockButtonSize + LockButtonMargin * 2;
    if (frameSize.width() < minimumExtent || frameSize.height() < minimumExtent) {
        return {};
    }
    const double left = frameSize.width() - LockButtonMargin - LockButtonSize;
    const double top = (frameSize.height() - LockButtonSize) / 2.0;
    return QRectF(left, top, LockButtonSize, LockButtonSize);
}

Frame emptyFrame(const Style &style) {
    Frame frame;
    frame.style = style;
    frame.size = QSizeF(1, 1);
    return frame;
}

}
