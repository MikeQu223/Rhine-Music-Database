// R1537：离线场景 fixture 导出的纯数据用例。
//
// 不创建 NativeScene / QGuiApplication，不读真实快照，也不执行 Qt 渲染。用合成
// drawBuffers 验证：按 draw.id 取原生缓冲、column-major 顺序、长度/有限性/主题
// 整数性/ids 语义，以及 QSaveFile 的原子写失败路径。

#include "SceneFixtureExport.h"

#include <QByteArray>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QString>
#include <QTemporaryDir>
#include <QtGlobal>

#include <cmath>
#include <cstdio>
#include <cstring>
#include <initializer_list>
#include <limits>

namespace {

int failures = 0;
int checks = 0;

bool check(bool condition, const QString &what, const QString &expected, const QString &actual)
{
    ++checks;
    if (!condition) {
        std::fprintf(stderr, "[FAIL] %s\n       期望: %s\n       实际: %s\n", qPrintable(what),
                     qPrintable(expected), qPrintable(actual));
        ++failures;
    }
    return condition;
}

QString boolText(bool value)
{
    return value ? QStringLiteral("true") : QStringLiteral("false");
}

QString number(double value)
{
    return QString::number(value, 'g', 10);
}

void appendFloat(QByteArray &bytes, float value)
{
    bytes.append(reinterpret_cast<const char *>(&value), sizeof(float));
}

QByteArray floatBytes(std::initializer_list<float> values)
{
    QByteArray bytes;
    for (const float value : values) {
        appendFloat(bytes, value);
    }
    return bytes;
}

QByteArray sequentialMatrices(int count)
{
    QByteArray bytes;
    for (int instance = 0; instance < count; ++instance) {
        for (int element = 0; element < 16; ++element) {
            appendFloat(bytes, float(instance * 16 + element));
        }
    }
    return bytes;
}

void setFloat(QByteArray &bytes, int index, float value)
{
    const qsizetype offset = qsizetype(index) * qsizetype(sizeof(float));
    if (index < 0 || offset + qsizetype(sizeof(float)) > bytes.size()) {
        return;
    }
    std::memcpy(bytes.data() + offset, &value, sizeof(float));
}

struct Fixture {
    QJsonObject frame;
    SceneDrawBuffers buffers;
};

Fixture validFixture()
{
    Fixture fixture;
    fixture.frame = QJsonObject{
        {"time", 12.5},
        {"mode", "archive"},
        {"camera", QJsonObject{{"eye", QJsonArray{1.0, 2.0, 3.0}}, {"fov", 6.15}}},
        {"draws",
         QJsonArray{
             QJsonObject{{"id", 1},
                         {"count", 1},
                         {"theme", 0},
                         {"label", "floor"},
                         {"matrixBuffer", -1},
                         {"themeBuffer", -1},
                         {"matrices", QJsonArray{}},
                         {"themes", QJsonArray{}}},
             QJsonObject{{"id", 10},
                         {"count", 2},
                         {"theme", 1},
                         {"label", "cells"},
                         {"instanced", true},
                         {"matrixBuffer", -1},
                         {"themeBuffer", -1},
                         {"matrices", QJsonArray{}},
                         {"themes", QJsonArray{}}},
         }},
    };
    fixture.buffers.insert(1, {sequentialMatrices(1), {}, {}});
    fixture.buffers.insert(10, {sequentialMatrices(2), floatBytes({0.0f, 1.0f}), {7, 9}});
    return fixture;
}

QJsonArray frameDraws(const QJsonObject &document)
{
    return document.value("frame").toObject().value("draws").toArray();
}

void replaceDrawCount(QJsonObject &frame, int drawIndex, int count)
{
    QJsonArray draws = frame.value("draws").toArray();
    QJsonObject draw = draws.at(drawIndex).toObject();
    draw.insert("count", count);
    draws.replace(drawIndex, draw);
    frame.insert("draws", draws);
}

void removeDrawField(QJsonObject &frame, int drawIndex, const QString &field)
{
    QJsonArray draws = frame.value("draws").toArray();
    QJsonObject draw = draws.at(drawIndex).toObject();
    draw.remove(field);
    draws.replace(drawIndex, draw);
    frame.insert("draws", draws);
}

void setDrawNumber(QJsonObject &frame, int drawIndex, const QString &field, double value)
{
    QJsonArray draws = frame.value("draws").toArray();
    QJsonObject draw = draws.at(drawIndex).toObject();
    draw.insert(field, value);
    draws.replace(drawIndex, draw);
    frame.insert("draws", draws);
}

void expectFailure(const QString &what, const QJsonObject &frame, const SceneDrawBuffers &buffers,
                   const QString &needle)
{
    const auto result = SceneFixtureExport::build(frame, buffers);
    check(!result.ok, what + QStringLiteral(" 被拒绝"), QStringLiteral("false"), boolText(result.ok));
    check(result.error.contains(needle), what + QStringLiteral(" 的诊断包含关键原因"), needle,
          result.error);
    check(result.document.isEmpty(), what + QStringLiteral(" 不返回半成品 document"),
          QStringLiteral("true"), boolText(result.document.isEmpty()));
}

} // namespace

int main()
{
    const Fixture valid = validFixture();
    const auto built = SceneFixtureExport::build(valid.frame, valid.buffers);
    if (!check(built.ok, QStringLiteral("完整原生缓冲可以构建"), QStringLiteral("true"),
               built.ok ? QStringLiteral("true") : built.error)) {
        std::fprintf(stderr, "scene fixture export: %d checks, %d failures\n", checks, failures);
        return 1;
    }

    const QJsonObject document = built.document;
    check(document.value("schema").toString() == QStringLiteral("rhine.qt-scene-fixture/1"),
          QStringLiteral("顶层 schema"), QStringLiteral("rhine.qt-scene-fixture/1"),
          document.value("schema").toString());
    check(document.contains("source"), QStringLiteral("顶层 source 存在"), QStringLiteral("true"),
          boolText(document.contains("source")));
    check(document.contains("frame"), QStringLiteral("顶层 frame 存在"), QStringLiteral("true"),
          boolText(document.contains("frame")));
    check(document.contains("export"), QStringLiteral("顶层 export 存在"), QStringLiteral("true"),
          boolText(document.contains("export")));
    check(!document.contains("rays"), QStringLiteral("独立 artifact 不伪造 rays"),
          QStringLiteral("false"), boolText(document.contains("rays")));
    check(document.value("source").toObject().value("frameTime").toDouble() == 12.5,
          QStringLiteral("source.frameTime 保留帧时间"), QStringLiteral("12.5"),
          number(document.value("source").toObject().value("frameTime").toDouble()));
    check(document.value("source").toObject().value("frameMode").toString() == QStringLiteral("archive"),
          QStringLiteral("source.frameMode 保留模式"), QStringLiteral("archive"),
          document.value("source").toObject().value("frameMode").toString());

    const QJsonArray draws = frameDraws(document);
    if (!check(draws.size() == 2, QStringLiteral("draw 数量保持 2"), QStringLiteral("2"),
               QString::number(draws.size()))) {
        std::fprintf(stderr, "scene fixture export: %d checks, %d failures\n", checks, failures);
        return 1;
    }

    const QJsonObject floorDraw = draws.at(0).toObject();
    const QJsonObject cellDraw = draws.at(1).toObject();
    const QJsonArray floorMatrices = floorDraw.value("matrices").toArray();
    const QJsonArray cellMatrices = cellDraw.value("matrices").toArray();
    check(floorMatrices.size() == 1, QStringLiteral("floor 写出 1 个矩阵"), QStringLiteral("1"),
          QString::number(floorMatrices.size()));
    check(cellMatrices.size() == 2, QStringLiteral("cells 写出 2 个矩阵"), QStringLiteral("2"),
          QString::number(cellMatrices.size()));

    const QJsonArray firstFloor = floorMatrices.at(0).toArray();
    check(firstFloor.size() == 16, QStringLiteral("每个矩阵 16 个元素"), QStringLiteral("16"),
          QString::number(firstFloor.size()));
    check(firstFloor.at(0).toDouble() == 0.0, QStringLiteral("floor matrix[0] 顺序保持"),
          QStringLiteral("0"), number(firstFloor.at(0).toDouble()));
    check(firstFloor.at(12).toDouble() == 12.0, QStringLiteral("floor matrix[12] 顺序保持"),
          QStringLiteral("12"), number(firstFloor.at(12).toDouble()));
    const QJsonArray secondCell = cellMatrices.at(1).toArray();
    check(secondCell.at(0).toDouble() == 16.0, QStringLiteral("第二实例首元素为 16"),
          QStringLiteral("16"), number(secondCell.at(0).toDouble()));
    check(secondCell.at(15).toDouble() == 31.0, QStringLiteral("第二实例末元素为 31"),
          QStringLiteral("31"), number(secondCell.at(15).toDouble()));

    const QJsonArray themes = cellDraw.value("themes").toArray();
    check(themes.size() == 2, QStringLiteral("themes 逐实例 2 项"), QStringLiteral("2"),
          QString::number(themes.size()));
    check(themes.at(0).toInt(-1) == 0 && themes.at(1).toInt(-1) == 1,
          QStringLiteral("themes 保留 0/1 整数"), QStringLiteral("[0, 1]"),
          QStringLiteral("[%1, %2]").arg(themes.at(0).toInt(-1)).arg(themes.at(1).toInt(-1)));
    check(floorDraw.value("themes").toArray().isEmpty(),
          QStringLiteral("floor 无 per-instance themes"), QStringLiteral("true"),
          boolText(floorDraw.value("themes").toArray().isEmpty()));

    const QJsonArray ids = cellDraw.value("instanceIds").toArray();
    check(ids.size() == 2 && ids.at(0).toInt() == 7 && ids.at(1).toInt() == 9,
          QStringLiteral("instanceIds 按源顺序"), QStringLiteral("[7, 9]"),
          QStringLiteral("[%1, %2]").arg(ids.at(0).toInt()).arg(ids.at(1).toInt()));
    check(cellDraw.value("instanceIdsComplete").toBool(),
          QStringLiteral("cells instanceIdsComplete"), QStringLiteral("true"),
          boolText(cellDraw.value("instanceIdsComplete").toBool()));
    check(!floorDraw.value("instanceIdsComplete").toBool(),
          QStringLiteral("floor 无身份时 instanceIdsComplete=false"), QStringLiteral("false"),
          boolText(floorDraw.value("instanceIdsComplete").toBool()));

    check(floorDraw.value("label").toString() == QStringLiteral("floor"),
          QStringLiteral("原始 label 保留"), QStringLiteral("floor"),
          floorDraw.value("label").toString());
    check(floorDraw.value("matrixBuffer").toInt() == -1,
          QStringLiteral("matrixBuffer 原字段保留"), QStringLiteral("-1"),
          QString::number(floorDraw.value("matrixBuffer").toInt()));
    check(document.value("frame").toObject().value("camera").toObject() ==
              valid.frame.value("camera").toObject(),
          QStringLiteral("camera 原样保留"), QStringLiteral("equal"),
          document.value("frame").toObject().value("camera").toObject() ==
                  valid.frame.value("camera").toObject()
              ? QStringLiteral("equal")
              : QStringLiteral("different"));
    check(valid.frame.value("draws").toArray().at(1).toObject().value("matrices").toArray().isEmpty(),
          QStringLiteral("build 不修改输入 frame"), QStringLiteral("true"),
          boolText(valid.frame.value("draws").toArray().at(1).toObject().value("matrices").toArray().isEmpty()));

    const QJsonObject exportInfo = document.value("export").toObject();
    check(exportInfo.value("drawCount").toInt() == 2, QStringLiteral("export.drawCount"),
          QStringLiteral("2"), QString::number(exportInfo.value("drawCount").toInt()));
    check(exportInfo.value("instanceCount").toInt() == 3, QStringLiteral("export.instanceCount"),
          QStringLiteral("3"), QString::number(exportInfo.value("instanceCount").toInt()));
    check(exportInfo.value("nativeThemeDrawCount").toInt() == 1,
          QStringLiteral("export.nativeThemeDrawCount"), QStringLiteral("1"),
          QString::number(exportInfo.value("nativeThemeDrawCount").toInt()));
    check(exportInfo.value("drawThemeFallbackCount").toInt() == 1,
          QStringLiteral("export.drawThemeFallbackCount"), QStringLiteral("1"),
          QString::number(exportInfo.value("drawThemeFallbackCount").toInt()));
    check(!exportInfo.value("geometry").toObject().value("captured").toBool(),
          QStringLiteral("export 明确 geometry 未捕获"), QStringLiteral("false"),
          boolText(exportInfo.value("geometry").toObject().value("captured").toBool()));
    check(!exportInfo.value("materials").toObject().value("captured").toBool(),
          QStringLiteral("export 明确 materials 未捕获"), QStringLiteral("false"),
          boolText(exportInfo.value("materials").toObject().value("captured").toBool()));
    check(!exportInfo.value("animation").toObject().value("captured").toBool(),
          QStringLiteral("export 明确 animation 未捕获"), QStringLiteral("false"),
          boolText(exportInfo.value("animation").toObject().value("captured").toBool()));

    {
        Fixture missing = validFixture();
        missing.buffers.remove(10);
        expectFailure(QStringLiteral("缺少原生缓冲"), missing.frame, missing.buffers,
                      QStringLiteral("no native SceneDrawData"));
    }
    {
        Fixture broken = validFixture();
        broken.buffers[10].matrices.chop(1);
        expectFailure(QStringLiteral("矩阵长度错误"), broken.frame, broken.buffers,
                      QStringLiteral("matrix bytes"));
    }
    {
        Fixture broken = validFixture();
        setFloat(broken.buffers[10].matrices, 3, std::numeric_limits<float>::quiet_NaN());
        expectFailure(QStringLiteral("矩阵含 NaN"), broken.frame, broken.buffers,
                      QStringLiteral("not finite"));
    }
    {
        Fixture broken = validFixture();
        setFloat(broken.buffers[10].matrices, 3, std::numeric_limits<float>::infinity());
        expectFailure(QStringLiteral("矩阵含 Inf"), broken.frame, broken.buffers,
                      QStringLiteral("not finite"));
    }
    {
        Fixture broken = validFixture();
        setFloat(broken.buffers[10].themes, 1, 0.5f);
        expectFailure(QStringLiteral("主题非整数"), broken.frame, broken.buffers,
                      QStringLiteral("not an exact 0/1 integer"));
    }
    {
        Fixture broken = validFixture();
        setFloat(broken.buffers[10].themes, 1, 2.0f);
        expectFailure(QStringLiteral("主题超出 0/1"), broken.frame, broken.buffers,
                      QStringLiteral("not an exact 0/1 integer"));
    }
    {
        Fixture broken = validFixture();
        broken.buffers[10].themes.clear();
        expectFailure(QStringLiteral("多实例缺少 per-instance themes"), broken.frame, broken.buffers,
                      QStringLiteral("no per-instance theme bytes"));
    }
    {
        Fixture broken = validFixture();
        broken.buffers[10].ids = {7};
        expectFailure(QStringLiteral("ids 条数不足"), broken.frame, broken.buffers,
                      QStringLiteral("instance ids"));
    }
    {
        Fixture broken = validFixture();
        replaceDrawCount(broken.frame, 1, 3);
        expectFailure(QStringLiteral("count 与矩阵条数不符"), broken.frame, broken.buffers,
                      QStringLiteral("matrix bytes"));
    }
    {
        Fixture broken = validFixture();
        setDrawNumber(broken.frame, 1, QStringLiteral("theme"), 0.5);
        expectFailure(QStringLiteral("draw.theme 非整数"), broken.frame, broken.buffers,
                      QStringLiteral("draw.theme"));
    }
    {
        Fixture broken = validFixture();
        removeDrawField(broken.frame, 1, QStringLiteral("theme"));
        expectFailure(QStringLiteral("draw.theme 缺失"), broken.frame, broken.buffers,
                      QStringLiteral("draw.theme"));
    }
    {
        Fixture broken = validFixture();
        replaceDrawCount(broken.frame, 1, 0);
        expectFailure(QStringLiteral("count 非正"), broken.frame, broken.buffers,
                      QStringLiteral("only positive instance counts"));
    }
    {
        Fixture broken = validFixture();
        broken.frame.remove(QStringLiteral("draws"));
        expectFailure(QStringLiteral("frame.draws 缺失"), broken.frame, broken.buffers,
                      QStringLiteral("missing or is not an array"));
    }
    {
        Fixture broken = validFixture();
        broken.frame.insert(QStringLiteral("draws"), QJsonArray{});
        expectFailure(QStringLiteral("frame.draws 为空"), broken.frame, broken.buffers,
                      QStringLiteral("frame.draws is empty"));
    }

    {
        QTemporaryDir directory;
        check(directory.isValid(), QStringLiteral("临时目录可用"), QStringLiteral("true"),
              boolText(directory.isValid()));
        const QString path = directory.filePath(QStringLiteral("qt-scene-fixture.json"));
        QString error = QStringLiteral("stale");
        const bool wrote = SceneFixtureExport::write(path, document, &error);
        check(wrote, QStringLiteral("QSaveFile 写入成功"), QStringLiteral("true"), boolText(wrote));
        check(error.isEmpty(), QStringLiteral("成功写入后 error 为空"), QStringLiteral("empty"), error);
        QFile file(path);
        const bool opened = file.open(QIODevice::ReadOnly);
        check(opened, QStringLiteral("写入文件可读"), QStringLiteral("true"),
              opened ? QStringLiteral("true") : file.errorString());
        const QJsonDocument parsed = QJsonDocument::fromJson(file.readAll());
        check(!parsed.isNull() && parsed.object().value("schema").toString() ==
                                      QStringLiteral("rhine.qt-scene-fixture/1"),
              QStringLiteral("写入文件可解析且 schema 一致"), QStringLiteral("schema"),
              parsed.object().value("schema").toString());
    }
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("missing/fixture.json"));
        QString error;
        const bool written = SceneFixtureExport::write(path, document, &error);
        check(!written, QStringLiteral("不存在的目录写入失败"), QStringLiteral("false"),
              boolText(written));
        check(!error.isEmpty(), QStringLiteral("写入失败有诊断"), QStringLiteral("non-empty"), error);
        check(!QFile::exists(path), QStringLiteral("失败不留下目标文件"), QStringLiteral("false"),
              boolText(QFile::exists(path)));
    }

    std::fprintf(stderr, "scene fixture export: %d checks, %d failures\n", checks, failures);
    return failures == 0 ? 0 : 1;
}
