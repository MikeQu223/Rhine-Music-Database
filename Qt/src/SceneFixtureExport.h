#pragma once
// R1537：把 Qt 引擎当前帧里已经存在的原生场景缓冲导出为离线 fixture。
//
// 这里不重算矩阵、不猜单位矩阵、不把 Qt 渲染器搬进 Flutter。唯一的数值来源是
// SceneDrawData.matrices / themes / ids（由 NativeScene 与 NativeCards 在每帧提交
// GPU 之前写入）。导出器只做三件事：
//   1. 按 draw.id 从 Scene::drawBuffers 取对应缓冲，绝不回退到 draw.matrixBuffer；
//   2. 把 float32 字节按原顺序展开成 JSON 数字（column-major，不转置）；
//   3. 长度、有限性、主题整数性、字节序任何一项不成立就整体失败。
//
// 当前 Flutter 候选的 SceneDrawRecord.themes 是 int[]；Qt 的主题字节是连续的
// float32 0..1。导出器不做量化：只有恰好等于 0 或 1 的 float32 才写出整数，
// 否则整个导出失败并把 draw id / 实例下标 / 实际值报出来。这样不会静默产生
// 一个“看起来能加载、实际主题被抹平”的半成功 fixture。

#include "SceneTypes.h"

#include <QByteArray>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonValue>
#include <QSaveFile>
#include <QString>
#include <QtGlobal>

#include <cmath>
#include <cstring>
#include <limits>

namespace SceneFixtureExport {

static_assert(sizeof(float) == 4, "SceneFixtureExport requires 32-bit float buffers");

inline constexpr char kSchema[] = "rhine.qt-scene-fixture/1";
inline constexpr qint64 kMatrixBytes = qint64(16 * sizeof(float));
inline constexpr qint64 kThemeBytes = qint64(sizeof(float));

struct Result {
    bool ok = false;
    QString error;
    QJsonObject document;
};

namespace detail {

inline Result fail(const QString &message)
{
    return {false, message, {}};
}

inline bool jsonInt32(const QJsonValue &value, int *out, QString *why)
{
    if (!value.isDouble()) {
        *why = QStringLiteral("is not a JSON number");
        return false;
    }
    const double number = value.toDouble();
    if (!std::isfinite(number)) {
        *why = QStringLiteral("is not finite");
        return false;
    }
    if (std::floor(number) != number) {
        *why = QStringLiteral("is not an integer");
        return false;
    }
    if (number < double(std::numeric_limits<int>::min()) ||
        number > double(std::numeric_limits<int>::max())) {
        *why = QStringLiteral("is outside the 32-bit integer range");
        return false;
    }
    *out = static_cast<int>(number);
    return true;
}

// 源字节可能来自未对齐的 QByteArray 中间位置；先 memcpy 到对齐的本地 float，
// 不跨平台 reinterpret_cast 未对齐指针。
inline bool readFloat32(const QByteArray &bytes, qint64 offset, float *out)
{
    if (offset < 0 || offset + kThemeBytes > qint64(bytes.size())) {
        return false;
    }
    std::memcpy(out, bytes.constData() + offset, sizeof(float));
    return true;
}

inline bool materializeMatrices(const QByteArray &bytes, int count, int drawId,
                                QJsonArray *matrices, QString *error)
{
    const qint64 expected = qint64(count) * kMatrixBytes;
    if (qint64(bytes.size()) != expected) {
        *error = QStringLiteral(
                     "draw %1 has %2 matrix bytes but count %3 requires %4 bytes (16 float32 per instance)")
                     .arg(drawId)
                     .arg(bytes.size())
                     .arg(count)
                     .arg(expected);
        return false;
    }
    for (int instance = 0; instance < count; ++instance) {
        QJsonArray matrix;
        for (int element = 0; element < 16; ++element) {
            float value = 0;
            const qint64 offset = qint64(instance) * kMatrixBytes + qint64(element) * kThemeBytes;
            if (!readFloat32(bytes, offset, &value)) {
                *error = QStringLiteral("draw %1 matrix[%2] element %3 is truncated")
                             .arg(drawId)
                             .arg(instance)
                             .arg(element);
                return false;
            }
            if (!std::isfinite(value)) {
                *error = QStringLiteral("draw %1 matrix[%2] element %3 is not finite (source float32)")
                             .arg(drawId)
                             .arg(instance)
                             .arg(element);
                return false;
            }
            // float32 -> double 是精确提升；按源字节顺序写出，不转置、不补单位矩阵。
            matrix.append(double(value));
        }
        matrices->append(matrix);
    }
    return true;
}

inline bool materializeThemes(const QByteArray &bytes, int count, int drawId,
                              QJsonArray *themes, QString *error)
{
    *themes = QJsonArray();
    if (bytes.isEmpty()) {
        // 只有单实例 draw（floor / NativeCards part）可以合法地没有 per-instance
        // themes，此时渲染器使用 draw.theme。count>1 的空 themes 会被误当成
        // “全部实例同一主题”，因此必须显式失败，不能静默扁平化。
        if (count != 1) {
            *error = QStringLiteral(
                         "draw %1 has count %2 but no per-instance theme bytes; empty themes are "
                         "only valid for a single-instance draw")
                         .arg(drawId)
                         .arg(count);
            return false;
        }
        // NativeCards / floor 的真实状态：由 draw.theme 决定，export.drawThemeFallbackCount 记录。
        return true;
    }
    const qint64 expected = qint64(count) * kThemeBytes;
    if (qint64(bytes.size()) != expected) {
        *error = QStringLiteral(
                     "draw %1 has %2 theme bytes but count %3 requires %4 bytes (one float32 per instance)")
                     .arg(drawId)
                     .arg(bytes.size())
                     .arg(count)
                     .arg(expected);
        return false;
    }
    for (int instance = 0; instance < count; ++instance) {
        float value = 0;
        if (!readFloat32(bytes, qint64(instance) * kThemeBytes, &value)) {
            *error = QStringLiteral("draw %1 theme[%2] is truncated").arg(drawId).arg(instance);
            return false;
        }
        if (!std::isfinite(value)) {
            *error = QStringLiteral("draw %1 theme[%2] is not finite (source float32)")
                         .arg(drawId)
                         .arg(instance);
            return false;
        }
        const double number = double(value);
        const double rounded = std::floor(number);
        if (number != rounded || (rounded != 0.0 && rounded != 1.0)) {
            *error = QStringLiteral(
                         "draw %1 theme[%2] is %3, not an exact 0/1 integer; Qt stores continuous "
                         "float32 themes and Flutter SceneDrawRecord.themes is int[]; refusing to quantize")
                         .arg(drawId)
                         .arg(instance)
                         .arg(QString::number(number, 'g', 9));
            return false;
        }
        themes->append(int(rounded));
    }
    return true;
}

inline bool materializeIds(const QVector<quint32> &ids, int count, int drawId,
                           QJsonArray *out, QString *error)
{
    *out = QJsonArray();
    if (ids.isEmpty()) {
        return true;
    }
    if (ids.size() != count) {
        *error = QStringLiteral("draw %1 has %2 instance ids but count is %3")
                     .arg(drawId)
                     .arg(ids.size())
                     .arg(count);
        return false;
    }
    for (const quint32 id : ids) {
        out->append(QJsonValue(qint64(id)));
    }
    return true;
}

} // namespace detail

// 纯数据构建：不读文件、不写文件、不改 frame。任何 draw 缺缓冲或数据不完整都会
// 让整个 build 失败，调用方不得写 half fixture。
inline Result build(const QJsonObject &frame, const SceneDrawBuffers &buffers)
{
#if Q_BYTE_ORDER != Q_LITTLE_ENDIAN
    return detail::fail(QStringLiteral(
        "scene fixture export requires a little-endian host; this build stores float32/uint32 "
        "buffers in host byte order and cannot reinterpret them on a big-endian host"));
#endif
    if (frame.isEmpty()) {
        return detail::fail(QStringLiteral("frame is empty"));
    }
    const QJsonValue drawsValue = frame.value(QStringLiteral("draws"));
    if (!drawsValue.isArray()) {
        return detail::fail(QStringLiteral("frame.draws is missing or is not an array"));
    }
    const QJsonArray inputDraws = drawsValue.toArray();
    if (inputDraws.isEmpty()) {
        return detail::fail(QStringLiteral("frame.draws is empty; refusing to write an empty scene"));
    }

    QJsonArray outputDraws;
    qint64 instanceCount = 0;
    qint64 nativeThemeDraws = 0;
    qint64 drawThemeFallbackDraws = 0;
    qint64 drawsWithoutInstanceIds = 0;

    for (qsizetype index = 0; index < inputDraws.size(); ++index) {
        if (!inputDraws.at(index).isObject()) {
            return detail::fail(QStringLiteral("frame.draws[%1] is not an object").arg(index));
        }
        QJsonObject draw = inputDraws.at(index).toObject();

        int drawId = 0;
        QString why;
        if (!detail::jsonInt32(draw.value(QStringLiteral("id")), &drawId, &why)) {
            return detail::fail(QStringLiteral("frame.draws[%1].id %2").arg(index).arg(why));
        }
        int count = 0;
        if (!detail::jsonInt32(draw.value(QStringLiteral("count")), &count, &why)) {
            return detail::fail(
                QStringLiteral("draw %1 frame.draws[%2].count %3").arg(drawId).arg(index).arg(why));
        }
        if (count <= 0) {
            return detail::fail(
                QStringLiteral("draw %1 has count %2; only positive instance counts can be captured")
                    .arg(drawId)
                    .arg(count));
        }
        int drawTheme = 0;
        if (!detail::jsonInt32(draw.value(QStringLiteral("theme")), &drawTheme, &why)) {
            return detail::fail(
                QStringLiteral("draw %1 draw.theme %2").arg(drawId).arg(why));
        }
        if (drawTheme != 0 && drawTheme != 1) {
            return detail::fail(
                QStringLiteral("draw %1 draw.theme is %2; expected the settled integer 0 or 1")
                    .arg(drawId)
                    .arg(drawTheme));
        }

        const auto found = buffers.constFind(drawId);
        if (found == buffers.constEnd()) {
            return detail::fail(QStringLiteral(
                                    "draw %1 has count %2 but no native SceneDrawData buffer; "
                                    "refusing to synthesize identity matrices")
                                    .arg(drawId)
                                    .arg(count));
        }
        const SceneDrawData &native = found.value();

        QJsonArray matrices;
        QString error;
        if (!detail::materializeMatrices(native.matrices, count, drawId, &matrices, &error)) {
            return detail::fail(error);
        }
        QJsonArray themes;
        if (!detail::materializeThemes(native.themes, count, drawId, &themes, &error)) {
            return detail::fail(error);
        }
        QJsonArray instanceIds;
        if (!detail::materializeIds(native.ids, count, drawId, &instanceIds, &error)) {
            return detail::fail(error);
        }

        // 只覆盖由原生缓冲决定的三组字段；camera/material/asset/mesh/order/matrixBuffer/
        // themeBuffer 等原始字段全部原样保留。
        draw.insert(QStringLiteral("matrices"), matrices);
        draw.insert(QStringLiteral("themes"), themes);
        draw.insert(QStringLiteral("instanceIds"), instanceIds);
        draw.insert(QStringLiteral("instanceIdsComplete"), !native.ids.isEmpty());
        outputDraws.append(draw);

        instanceCount += count;
        if (native.themes.isEmpty()) {
            ++drawThemeFallbackDraws;
        } else {
            ++nativeThemeDraws;
        }
        if (native.ids.isEmpty()) {
            ++drawsWithoutInstanceIds;
        }
    }

    QJsonObject outputFrame = frame;
    outputFrame.insert(QStringLiteral("draws"), outputDraws);

    QJsonObject source;
    source.insert(QStringLiteral("frame"), QStringLiteral("Engine::m_frame"));
    source.insert(QStringLiteral("drawBuffers"), QStringLiteral("Scene::drawBuffers"));
    if (frame.contains(QStringLiteral("time"))) {
        source.insert(QStringLiteral("frameTime"), frame.value(QStringLiteral("time")));
    }
    if (frame.contains(QStringLiteral("mode"))) {
        source.insert(QStringLiteral("frameMode"), frame.value(QStringLiteral("mode")));
    }

    QJsonObject geometry;
    geometry.insert(QStringLiteral("captured"), false);
    geometry.insert(QStringLiteral("reason"),
                    QStringLiteral("draw.asset/mesh refer to existing GLB assets and slots; this "
                                   "artifact does not read or embed geometry"));
    QJsonObject materials;
    materials.insert(QStringLiteral("captured"), false);
    materials.insert(QStringLiteral("reason"),
                     QStringLiteral("material parameters are copied from the frame; texture and "
                                    "material payloads are not embedded"));
    QJsonObject animation;
    animation.insert(QStringLiteral("captured"), false);
    animation.insert(QStringLiteral("reason"),
                     QStringLiteral("single frame only; no keyframes, timeline, or motion history"));

    QJsonObject exportInfo;
    exportInfo.insert(QStringLiteral("drawCount"), int(outputDraws.size()));
    exportInfo.insert(QStringLiteral("instanceCount"), QJsonValue(instanceCount));
    exportInfo.insert(QStringLiteral("nativeThemeDrawCount"), QJsonValue(nativeThemeDraws));
    exportInfo.insert(QStringLiteral("drawThemeFallbackCount"), QJsonValue(drawThemeFallbackDraws));
    exportInfo.insert(QStringLiteral("drawsWithoutInstanceIds"), QJsonValue(drawsWithoutInstanceIds));
    exportInfo.insert(QStringLiteral("matrixEncoding"),
                      QStringLiteral("float32[16] column-major per instance, emitted as JSON "
                                     "number[16] in source byte order; no transpose"));
    exportInfo.insert(QStringLiteral("themeEncoding"),
                      QStringLiteral("float32 per instance; only exact 0/1 values are emitted as "
                                     "int[]; any other value aborts the export instead of quantizing"));
    exportInfo.insert(QStringLiteral("instanceIdEncoding"),
                      QStringLiteral("uint32 per instance, emitted as JSON integer[]; empty means "
                                     "the producer supplied no stable identities"));
    exportInfo.insert(QStringLiteral("byteOrder"), QStringLiteral("little-endian"));
    exportInfo.insert(QStringLiteral("geometry"), geometry);
    exportInfo.insert(QStringLiteral("materials"), materials);
    exportInfo.insert(QStringLiteral("animation"), animation);
    exportInfo.insert(QStringLiteral("qtState"), QStringLiteral("qt-state.json"));

    QJsonObject document;
    document.insert(QStringLiteral("schema"), QString::fromLatin1(kSchema));
    document.insert(QStringLiteral("source"), source);
    document.insert(QStringLiteral("frame"), outputFrame);
    document.insert(QStringLiteral("export"), exportInfo);
    return {true, {}, document};
}

// 原子替换：QSaveFile 先写同目录临时文件，commit 成功才替换目标；写入/commit
// 失败会 cancelWriting，打开失败不会创建目标文件，不留下半截 qt-scene-fixture.json。
inline bool write(const QString &path, const QJsonObject &document, QString *error)
{
    if (error) {
        error->clear();
    }
    if (path.isEmpty()) {
        if (error) {
            *error = QStringLiteral("output path is empty");
        }
        return false;
    }
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly)) {
        if (error) {
            *error = QStringLiteral("cannot open %1 for writing: %2").arg(path, file.errorString());
        }
        return false;
    }
    const QByteArray payload = QJsonDocument(document).toJson(QJsonDocument::Indented);
    const qint64 written = file.write(payload);
    if (written != qint64(payload.size())) {
        file.cancelWriting();
        if (error) {
            *error = QStringLiteral("cannot write %1: wrote %2 of %3 bytes").arg(path).arg(written).arg(payload.size());
        }
        return false;
    }
    if (!file.commit()) {
        const QString commitError = file.errorString();
        file.cancelWriting();
        if (error) {
            *error = QStringLiteral("cannot commit %1: %2").arg(path, commitError);
        }
        return false;
    }
    return true;
}

} // namespace SceneFixtureExport
