#pragma once

#include <QFontDatabase>
#include <QFontMetricsF>
#include <QImage>
#include <QPainter>
#include <algorithm>
#include <cmath>

namespace ArchiveHudLabel {

inline constexpr int Width = 2048;
inline constexpr int Height = 192;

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
    return label;
}

}
