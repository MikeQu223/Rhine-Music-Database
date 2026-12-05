#pragma once

#include <QJsonArray>
#include <QRectF>

struct HudGlassSurface {
    QRectF bounds;
    double cornerRadius = 0;
    QJsonArray commands;
    QRectF progressBounds;
    QJsonArray progressCommands;
    double opacity = 1.;
};
