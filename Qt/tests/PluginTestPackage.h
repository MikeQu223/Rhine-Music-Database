#pragma once

#include <QCryptographicHash>
#include <QDataStream>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>

namespace PluginTestPackage {
inline quint32 zipCrc(const QByteArray &bytes) {
    quint32 crc = 0xffffffff;
    for (const auto byte : bytes) {
        crc ^= quint8(byte);
        for (int index = 0; index < 8; ++index) {
            crc = (crc >> 1) ^ ((crc & 1) ? 0xedb88320 : 0);
        }
    }
    return ~crc;
}

inline QByteArray storedPluginZip(const QByteArray &manifest, const QByteArray &javascript) {
    const QList<QPair<QByteArray, QByteArray>> files{{"manifest.json", manifest}, {"plugin.cjs", javascript}};
    QByteArray contents;
    QByteArray central;
    QDataStream local(&contents, QIODevice::WriteOnly);
    QDataStream directory(&central, QIODevice::WriteOnly);
    local.setByteOrder(QDataStream::LittleEndian);
    directory.setByteOrder(QDataStream::LittleEndian);
    for (const auto &[name, data] : files) {
        const auto offset = quint32(contents.size());
        const auto size = quint32(data.size());
        const auto crc = zipCrc(data);
        local << quint32(0x04034b50) << quint16(20) << quint16(0) << quint16(0) << quint16(0)
              << quint16(0) << crc << size << size << quint16(name.size()) << quint16(0);
        local.writeRawData(name.constData(), name.size());
        local.writeRawData(data.constData(), data.size());
        directory << quint32(0x02014b50) << quint16(20) << quint16(20) << quint16(0) << quint16(0)
                  << quint16(0) << quint16(0) << crc << size << size << quint16(name.size())
                  << quint16(0) << quint16(0) << quint16(0) << quint16(0) << quint32(0) << offset;
        directory.writeRawData(name.constData(), name.size());
    }
    const auto start = quint32(contents.size());
    local.writeRawData(central.constData(), central.size());
    local << quint32(0x06054b50) << quint16(0) << quint16(0) << quint16(files.size())
          << quint16(files.size()) << quint32(central.size()) << start << quint16(0);
    return contents;
}

inline QByteArray encode(QJsonObject manifest, const QByteArray &javascript) {
    // 旧目录测试夹具迁移到 ZIP，补齐正式插件包的显示与入口元数据。
    if (!manifest.contains("requiresClient")) {
        manifest["requiresClient"] = ">=0.0.0";
    }
    auto display = manifest["display"].toObject();
    display["label"] = QStringLiteral("FIXTURE");
    display["detail"] = QStringLiteral("测试插件");
    manifest["display"] = display;
    manifest["entry"] = QJsonObject{
        {"file", "plugin.cjs"},
        {"size", javascript.size()},
        {"sha256", QString::fromLatin1(QCryptographicHash::hash(javascript, QCryptographicHash::Sha256).toHex())},
    };
    return storedPluginZip(QJsonDocument(manifest).toJson(QJsonDocument::Compact), javascript);
}

inline bool write(const QString &path, const QByteArray &bytes) {
    QFile file(path);
    return file.open(QIODevice::WriteOnly | QIODevice::Truncate) && file.write(bytes) == bytes.size();
}
}
