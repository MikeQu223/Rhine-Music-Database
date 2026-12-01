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


}

namespace DesktopLyrics {

std::optional<Content> contentAt(const QJsonObject &document, int index, const QJsonValue &annotation,
                                 bool showTranslation) {
    if (document.value("timing").toString() == QLatin1String("none")) {
        return std::nullopt;
    }
    const auto lines = document.value("lines").toArray();
    if (index < 0 || index >= lines.size()) {
        return std::nullopt;
    }
    const auto line = lines.at(index).toObject();
    const auto text = line["text"].toString();
    const auto trimmed = text.trimmed();
    const auto translation = showTranslation ? line["translation"].toString().trimmed() : QString();
    if (trimmed.isEmpty()) {
        return Content{QStringLiteral("•••"), translation, {}};
    }
    // 假名的跨度按原文 UTF-16 位置给出，留着原文中的首尾空格。
    return Content{annotation.isArray() ? text : trimmed, translation, annotation};
}

Frame buildFrame(const Content &content, const TextMetrics &metrics, double availableWidth,
                 const Style &style) {
    using LyricPronunciation::Role;
    const double width = std::max(1.0, std::min(style.maximumWidth, availableWidth - style.horizontalMargin));
    const double horizontalPadding = std::max(style.horizontalPadding, MinimumHorizontalPadding);
    const double textWidth = std::max(1.0, width - horizontalPadding * 2);

    Frame frame;
    frame.style = style;
    double y = style.verticalPadding;
    const auto appendText = [&](const QString &text, double size, double step, const QString &weight,
                                int maximumRows, Role role) {
        const auto rows = fitRows(metrics.wrap(text, textWidth, size, weight), maximumRows, metrics,
                                  textWidth, size, weight);
        for (const auto &row : rows) {
            const double x = (width - metrics.width(row, size, weight)) / 2;
            frame.runs.append({row, x, y, size, role});
            y += step;
        }
    };

    const double rubySize = std::round(style.lineSize * .48);
    const auto rubyRows = LyricPronunciation::layoutRubyRows(
        content.text, content.annotation.toArray(), textWidth,
        {style.lineSize, style.lineHeight, rubySize, std::round(rubySize * 1.3), style.lineWeight},
        metrics.width, style.maximumLineRows);
    if (rubyRows.isEmpty()) {
        appendText(content.text, style.lineSize, style.lineHeight, style.lineWeight, style.maximumLineRows,
                   Role::Original);
    } else {
        for (const auto &row : rubyRows) {
            const double x = (width - row.width) / 2;
            for (auto run : row.runs) {
                run.x += x;
                run.y += y;
                frame.runs.append(std::move(run));
            }
            y += row.height;
        }
    }

    const auto romaji = content.annotation.toString().trimmed();
    if (!romaji.isEmpty()) {
        y += style.translationGap;
        const double size = std::round(style.lineSize * .60);
        appendText(romaji, size, std::round(size * 1.3), "regular", style.maximumTranslationRows,
                   Role::Romaji);
    }
    if (!content.translation.isEmpty()) {
        y += style.translationGap;
        appendText(content.translation, style.translationSize, style.translationHeight,
                   style.translationWeight, style.maximumTranslationRows, Role::Translation);
    }

    const double height = std::max(y + style.verticalPadding, LockButtonMargin * 2 + LockButtonSize);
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
