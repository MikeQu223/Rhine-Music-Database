#pragma once
#include <QJsonArray>
#include <QJsonObject>
#include <QRectF>
#include <algorithm>
#include <cmath>
#include <optional>

/** 各面板共用的连续像素滚动与轨道计算 */
namespace HudScroll {
constexpr double DefaultWheelStep = 60.;

// 偏移与速度使用设计像素，以解析曲线保持不同刷新率下的滑动距离一致。
struct Flick {
    double offset;
    double velocity;
    double start;
    double duration;

    static std::optional<Flick> begin(double offset, double maximum, double velocity, double time) {
        constexpr double MaximumSpeed = 2300.;
        constexpr double Deceleration = 3100.;
        if (!std::isfinite(velocity)) {
            return std::nullopt;
        }
        velocity = std::clamp(velocity, -MaximumSpeed, MaximumSpeed);
        const double speed = std::abs(velocity);
        if (speed < 90. || maximum <= 0. || (velocity < 0. && offset <= 0.) ||
            (velocity > 0. && offset >= maximum)) {
            return std::nullopt;
        }
        return Flick{offset, velocity, time, speed / Deceleration};
    }

    double sample(double time) const {
        const double elapsed = std::clamp(time - start, 0., duration);
        return offset + velocity * elapsed * (1. - elapsed / (2. * duration));
    }

    bool finished(double time, double next, double maximum) const {
        return time - start >= duration || (velocity < 0. && next <= 0.) ||
               (velocity > 0. && next >= maximum);
    }
};

inline double maximum(double contentHeight, double viewportHeight) {
    return std::max(0., contentHeight - viewportHeight);
}

inline double clampOffset(double offset, double contentHeight, double viewportHeight) {
    return std::clamp(offset, 0., maximum(contentHeight, viewportHeight));
}

/** 平滑帧只补距离时原样累加；只有角度步进时才退回到面板给定的行高。 */
inline double applyWheel(double offset, double contentHeight, double viewportHeight,
                         std::optional<double> distance, int steps, double stepPixels) {
    const auto movement = distance.has_value() && *distance != 0. ? *distance : steps * stepPixels;
    return clampOffset(offset + movement, contentHeight, viewportHeight);
}

struct VisibleRange {
    int first = 0;
    int last = -1;
};

inline VisibleRange visibleRange(double offset, double viewportHeight, double rowHeight, int count,
                                 int overscan = 1) {
    if (rowHeight <= 0. || count <= 0) {
        return {};
    }
    const auto first = std::max(0, int(std::floor(offset / rowHeight)) - overscan);
    const auto last = std::min(count - 1, int(std::ceil((offset + viewportHeight) / rowHeight)) + overscan);
    return {first, last};
}

struct Rail {
    bool visible = false;
    QRectF track;
    QRectF thumb;
};

/** track 是固定轨道矩形；没有可滚动内容时不返回 thumb。 */
inline Rail rail(const QRectF &track, double contentHeight, double viewportHeight, double offset,
                 double minThumbHeight = 30.) {
    Rail result;
    result.track = track;
    const auto range = maximum(contentHeight, viewportHeight);
    if (range <= 0. || track.height() <= 0.) {
        return result;
    }
    result.visible = true;
    const auto thumbHeight = std::clamp(track.height() * viewportHeight / contentHeight,
                                        std::min(minThumbHeight, track.height()), track.height());
    const auto thumbY = track.top() + std::clamp(offset / range, 0., 1.) * (track.height() - thumbHeight);
    result.thumb = QRectF(track.x(), thumbY, track.width(), thumbHeight);
    return result;
}

/** 列表绘制与命中必须使用同一裁剪区，半行不能遮挡表头/页脚。 */
inline void clipHits(QJsonArray &hits, int first, const QRectF &area) {
    QJsonArray clipped;
    for (qsizetype index = 0; index < hits.size(); ++index) {
        auto entry = hits.at(index).toObject();
        if (index >= first) {
            const QRectF rectangle(entry["x"].toDouble(), entry["y"].toDouble(), entry["width"].toDouble(),
                                   entry["height"].toDouble());
            const auto visible = rectangle.intersected(area);
            if (visible.isEmpty()) {
                continue;
            }
            entry["x"] = visible.x();
            entry["y"] = visible.y();
            entry["width"] = visible.width();
            entry["height"] = visible.height();
        }
        clipped.append(entry);
    }
    hits = clipped;
}
}
