#pragma once

#include <QJsonArray>
#include <QJsonObject>
#include <QRectF>
#include <QSet>
#include <QString>
#include <functional>

namespace AudioCacheCard {
constexpr int VisibleRows = 7;

int maximumOffset(int entryCount);
QString formatBytes(qint64 bytes);
QString formatLimit(qint64 limitMiB);

struct Model {
    QRectF bounds;
    QJsonArray entries;
    QSet<QString> selectedKeys;
    qint64 totalBytes = 0;
    qint64 limitMiB = 2048;
    int offset = 0;
    bool loading = false;
    bool available = true;
    bool dark = false;
    QString status;
    std::function<QString(QString)> image;
    std::function<QString(QString, QString)> qualityLabel;
    std::function<QString(QString)> providerLabel;
};

struct Canvas {
    std::function<void(double, double, double, double, QJsonArray)> fill;
    std::function<void(QString, double, double, double, QString, QJsonArray)> text;
    std::function<QString(QString, double, double, QString)> fit;
    std::function<void(double, double, double, double, QString, QString)> hit;
    std::function<void(QString, double, double, double, double)> image;
};

void paint(const Model &model, const Canvas &canvas);
}
