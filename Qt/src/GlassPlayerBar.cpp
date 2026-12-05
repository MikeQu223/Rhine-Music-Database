#include "GlassPlayerBar.h"
#include <QJsonObject>
#include <algorithm>
#include <cmath>

namespace {
QString clock(double milliseconds) {
    const auto seconds = qint64(std::max(0., milliseconds) / 1000);
    return QStringLiteral("%1:%2").arg(seconds / 60).arg(seconds % 60, 2, 10, QLatin1Char('0'));
}

QString roundedRect(const QRectF &rect, double radius) {
    return QStringLiteral("M %1 %2 H %3 Q %4 %2 %4 %5 V %6 Q %4 %7 %3 %7 "
                          "H %1 Q %8 %7 %8 %6 V %5 Q %8 %2 %1 %2 Z")
        .arg(rect.left() + radius)
        .arg(rect.top())
        .arg(rect.right() - radius)
        .arg(rect.right())
        .arg(rect.top() + radius)
        .arg(rect.bottom() - radius)
        .arg(rect.bottom())
        .arg(rect.left());
}
}

/** 玻璃播放栏共用已定位的控件，进度条的外观和命中区独立于经典播放栏。 */
PlayerBar::Drawing GlassPlayerBar::render(const PlayerBar::State &state, const QRectF &row, bool dark,
                                          Glyphs &glyphs, HudGlassSurface *nativeSurface, double focus,
                                          bool frosted) {
    const auto muted = dark ? QJsonArray{.83, .86, .80, 1} : QJsonArray{.23, .26, .24, 1};
    const auto line = dark ? QJsonArray{.60, .63, .57, 1} : QJsonArray{.31, .35, .31, 1};
    const bool glass = nativeSurface || frosted;
    auto drawing = glass
                       ? PlayerBar::renderControls(state, row, dark, glyphs, CornerRadius, muted, line)
                       : PlayerBar::renderControls(state, row, dark, glyphs, CornerRadius);
    if (!glass) {
        const auto paper = dark ? QJsonArray{.133, .161, .137, 1} : QJsonArray{.933, .937, .894, 1};
        drawing.commands.prepend(QJsonArray{"fill-path", roundedRect(row, CornerRadius), paper});
    }

    const auto span = std::clamp(row.width() * .21, 188., 352.);
    const auto center = row.center().x();
    const auto seekTop = row.center().y() + 24.;
    const QRectF seek(center - span / 2., seekTop, span, row.bottom() - seekTop);
    const bool canSeek = state.seekable && state.durationMs > 0;
    const double expansion = canSeek ? std::clamp(focus, 0., 1.) : 0.;
    constexpr double expandedThickness = 11.;
    const double thickness = std::lerp(3., expandedThickness, expansion);
    const QRectF track(seek.left(), seek.center().y() - thickness / 2., seek.width(), thickness);
    const auto path = roundedRect(track, thickness / 2.);
    const auto rail = dark ? QJsonArray{.42, .45, .38, 1} : QJsonArray{.62, .64, .55, 1};
    const QJsonArray played{1., 1., 1., 1.};
    QJsonArray progress;
    auto &commands = nativeSurface ? progress : drawing.commands;
    commands.append(QJsonArray{"fill-path", path, rail});
    const double fraction =
        state.durationMs > 0 ? std::clamp(state.positionMs / state.durationMs, 0., 1.) : 0.;
    if (fraction > 0.) {
        // 裁切同一条轨道，进度的实际终点与拖动比例保持一致。
        commands.append(QJsonArray{"save"});
        commands.append(
            QJsonArray{"clip", track.left(), track.top(), track.width() * fraction, track.height()});
        commands.append(QJsonArray{"fill-path", path, played});
        commands.append(QJsonArray{"restore"});
    }
    if (canSeek) {
        drawing.seek = seek;
        drawing.hits.append(QJsonObject{{"x", seek.x()},
                                        {"y", seek.y()},
                                        {"width", seek.width()},
                                        {"height", seek.height()},
                                        {"action", "player:seek-fraction:0"},
                                        {"label", "播放进度"},
                                        {"fixed", true}});
    }
    if (expansion > 0.) {
        const auto elapsed = clock(state.positionMs);
        const auto remaining = QStringLiteral("−") + clock(state.durationMs - state.positionMs);
        const auto size = 15. * glyphs.textScale();
        const auto weight = QStringLiteral("demibold");
        const auto elapsedBounds = glyphs.boundsAtSize(elapsed, size, weight);
        const auto remainingBounds = glyphs.boundsAtSize(remaining, size, weight);
        const auto glyphBottom = [](const QVariantMap &bounds) {
            return bounds.value("y").toDouble() + bounds.value("height").toDouble();
        };
        // 按字形实际下缘留白，始终以最粗轨道的上缘为基准。
        const auto labelBottom = seek.center().y() - expandedThickness / 2. - 5.;
        const auto top = labelBottom - std::max(glyphBottom(elapsedBounds), glyphBottom(remainingBounds));
        const auto left = track.left() - elapsedBounds.value("x").toDouble();
        const auto right = track.right() - remainingBounds.value("x").toDouble() -
                           remainingBounds.value("width").toDouble();
        auto ink = dark ? QJsonArray{.94, .95, .89, 1} : QJsonArray{.14, .16, .14, 1};
        ink[3] = expansion;
        commands.append(QJsonArray{"text", elapsed, left, top, size, weight, 0, ink});
        commands.append(QJsonArray{"text", remaining, right, top, size, weight, 0, ink});
    }
    if (nativeSurface) {
        // 进度条和时间文字单独栅格化，音量、封面和播放控件仍使用原前景层。
        nativeSurface->bounds = row;
        nativeSurface->cornerRadius = CornerRadius;
        nativeSurface->commands = drawing.commands;
        nativeSurface->progressBounds = QRectF(track.left() - 2., row.top(), track.width() + 4., row.height());
        nativeSurface->progressCommands = std::move(progress);
    }
    return drawing;
}
