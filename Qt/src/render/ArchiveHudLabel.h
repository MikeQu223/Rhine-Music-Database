#pragma once

#include <QBitArray>
#include <QFontDatabase>
#include <QFontMetricsF>
#include <QImage>
#include <QPainter>
#include <algorithm>
#include <array>
#include <cmath>

namespace ArchiveHudLabel {

inline constexpr int Width = 2048;
inline constexpr int Height = 192;
inline constexpr int TileCount = 8;
// 到第 6 层时行高为 3 像素，着色器采样限制在各自的行内。
inline constexpr int MaxMipLevel = 6;

struct Content {
    QString title;
    int count = -1;
    int position = 0;
    QString kind;
    bool playing = false;
    bool operator==(const Content &) const = default;
};

struct Tile {
    Content content;
    quint64 lastUsed = 0;
};

struct Assignment {
    int slot = -1;
    bool upload = false;
};

inline QList<Assignment> assignTiles(std::array<Tile, TileCount> &tiles, const QList<Content> &labels,
                                    quint64 generation, int uploadBudget = TileCount,
                                    const QBitArray &prepared = {}) {
    // 先保护本帧仍可见的图块，优先用空槽，其次淘汰最早离开视野的标签。
    for (auto &tile : tiles) {
        if (tile.lastUsed && labels.contains(tile.content)) {
            tile.lastUsed = generation;
        }
    }
    QList<Assignment> assignments;
    assignments.reserve(labels.size());
    for (const auto &label : labels) {
        auto tile = std::find_if(tiles.begin(), tiles.end(), [&](const Tile &cached) {
            return cached.lastUsed && cached.content == label;
        });
        if (tile != tiles.end()) {
            assignments.append({int(tile - tiles.begin()), false});
            continue;
        }
        tile = std::min_element(tiles.begin(), tiles.end(), [](const Tile &left, const Tile &right) {
            return left.lastUsed < right.lastUsed;
        });
        if (tile->lastUsed == generation || uploadBudget == 0 ||
            (!prepared.isEmpty() && !prepared.testBit(assignments.size()))) {
            assignments.append(Assignment{});
            continue;
        }
        --uploadBudget;
        *tile = {label, generation};
        assignments.append({int(tile - tiles.begin()), true});
    }
    return assignments;
}

// 整行使用固定纹理坐标。编号、标题和状态的变化只替换像素，不改变三维平面的尺寸或原点。
inline QImage rasterize(const QString &title, int count, int rowIndex, const QString &kind, bool playing) {
    QImage label(Width, Height, QImage::Format_RGBA8888_Premultiplied);
    label.fill(Qt::transparent);
    QPainter painter(&label);
    painter.setRenderHints(QPainter::Antialiasing | QPainter::TextAntialiasing);

    // 图块只保存字形覆盖率，昼夜与选中态由场景着色器实时着色。
    constexpr double logicalHeight = 256.;
    constexpr double logicalWidth = logicalHeight * double(Width) / double(Height);
    painter.scale(Width / logicalWidth, Height / logicalHeight);
    painter.setPen(Qt::white);
    constexpr double left = 18.;
    constexpr double right = logicalWidth - left;

    QFont font = QFontDatabase::systemFont(QFontDatabase::GeneralFont);
    if (QFontDatabase::hasFamily(QStringLiteral("Rhine MiSans"))) {
        font.setFamily(QStringLiteral("Rhine MiSans"));
    }
    font.setPixelSize(90);
    font.setWeight(QFont::Bold);
    const QString cleanTitle = title.simplified();
    const QRectF titleBox(left, 71, right - left, 108);
    // 不使用省略号：超长标题按宽度等比缩字号以完整显示全名，并贴近分割线底部对齐。
    const double measured = QFontMetricsF(font).horizontalAdvance(cleanTitle);
    if (measured > titleBox.width() && measured > 0.) {
        font.setPixelSize(std::max(36, int(std::floor(90. * titleBox.width() / measured))));
    }
    painter.setFont(font);
    const int titleFlags = Qt::AlignLeft | Qt::AlignBottom | Qt::TextSingleLine | Qt::AlignAbsolute;
    painter.drawText(titleBox, titleFlags, cleanTitle);

    font.setPixelSize(50);
    font.setWeight(QFont::DemiBold);
    painter.setFont(font);
    const int metaFlags = Qt::AlignLeft | Qt::AlignVCenter | Qt::TextSingleLine | Qt::AlignAbsolute;
    QString type = QStringLiteral("PL");
    if (kind == QStringLiteral("album")) {
        type = QStringLiteral("AL");
    } else if (kind == QStringLiteral("search")) {
        type = QStringLiteral("SR");
    }
    const QString index = QStringLiteral("%1 / %2").arg(type).arg(rowIndex + 1, 3, 10, QLatin1Char('0'));
    painter.fillRect(QRectF(left, 25, 8, 32), Qt::white);
    painter.drawText(QRectF(left + 24, 4, right - left - 24, 70), metaFlags, index);

    painter.fillRect(QRectF(left, 181, 140, 5), Qt::white);
    QStringList detail;
    if (count >= 0) {
        detail.append(QString::number(count) + QStringLiteral(" 首"));
    }
    if (playing) {
        detail.append(QStringLiteral("正在播放"));
    }
    painter.drawText(QRectF(left, 187, right - left, 65), metaFlags, detail.join(QStringLiteral("   /   ")));
    painter.end();
    return label.convertToFormat(QImage::Format_Alpha8);
}

// 在图块内做 2×2 平均，保持采样覆盖率，并允许 RHI 只上传有变化的 mip 区域。
inline QImage nextMip(const QImage &coverage) {
    QImage result(coverage.width() / 2, coverage.height() / 2, QImage::Format_Alpha8);
    for (int y = 0; y < result.height(); ++y) {
        const auto *top = coverage.constScanLine(y * 2);
        const auto *bottom = coverage.constScanLine(y * 2 + 1);
        auto *line = result.scanLine(y);
        for (int x = 0; x < result.width(); ++x) {
            const int sourceX = x * 2;
            line[x] = (top[sourceX] + top[sourceX + 1] + bottom[sourceX] + bottom[sourceX + 1] + 2) / 4;
        }
    }
    return result;
}

}
