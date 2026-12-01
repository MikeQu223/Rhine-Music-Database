#pragma once

#include <QFontDatabase>
#include <QImage>
#include <QPainter>

namespace ArchiveIndexDigits {

inline constexpr int CellWidth = 96;
inline constexpr int Height = 128;
inline constexpr int Count = 10;
inline constexpr int Width = CellWidth * Count;

/** 一次性栅格化 0-9 等宽工业数字条图集，仅存字形覆盖率，供三维索引标尺复用。 */
inline QImage rasterize() {
    QImage strip(Width, Height, QImage::Format_RGBA8888_Premultiplied);
    strip.fill(Qt::transparent);
    QPainter painter(&strip);
    painter.setRenderHints(QPainter::Antialiasing | QPainter::TextAntialiasing);
    painter.setPen(Qt::white);

    QFont font = QFontDatabase::systemFont(QFontDatabase::GeneralFont);
    if (QFontDatabase::hasFamily(QStringLiteral("Rhine MiSans"))) {
        font.setFamily(QStringLiteral("Rhine MiSans"));
    }
    font.setPixelSize(96);
    font.setWeight(QFont::Bold);
    painter.setFont(font);

    for (int digit = 0; digit < Count; ++digit) {
        const QRectF cell(digit * CellWidth, 0, CellWidth, Height);
        painter.drawText(cell, Qt::AlignCenter | Qt::TextSingleLine, QString::number(digit));
    }
    painter.end();
    return strip;
}

}
