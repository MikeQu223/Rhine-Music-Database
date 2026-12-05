#include <QtGlobal>
#include "Glyphs.h"
#include <QFile>
#include <QCoreApplication>
#include <QThread>
#include <QFontDatabase>
#include <QGlyphRun>
#include <QTextLayout>
#include <QTextBoundaryFinder>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLinearGradient>
#include <QElapsedTimer>
#include <QStringList>
#include <QSet>
#include <algorithm>
#include <QRadialGradient>
#include <QRegularExpression>
#include <cmath>
#include "render/HudPaintStats.h"
#ifdef Q_OS_DARWIN
#include <QDataStream>
#include <QColorSpace>
#include <QPaintEngine>
#include <cstring>
#endif
static QJsonObject load(const QString &name) {
    QFile f(name);
    if (!f.open(QIODevice::ReadOnly)) {
        qFatal("Missing glyph resource: %s", qPrintable(name));
    }
    return QJsonDocument::fromJson(f.readAll()).object();
}
static QColor color(const QJsonValue &value) {
    const auto a = value.toArray();
    // 普通 RGBA 只有四项；色彩空间标记是可选的第五项，不能通过可写代理越界读取。
    const bool calibrated = a.size() > 4 && a.at(4).toString().startsWith("calibrated");
    auto channel = [&](int i) {
        double value = a.at(i).toDouble();
        // 原 calibrated 颜色使用 Gamma 1.8；显式转到 sRGB，避免平台默认色彩空间差异。
        if (calibrated) {
            auto linear = std::pow(value, 1.8);
            value = linear <= .0031308 ? 12.92 * linear : 1.055 * std::pow(linear, 1 / 2.4) - .055;
        }
        return value;
    };
    return QColor::fromRgbF(channel(0), channel(1), channel(2), a.size() > 3 ? a[3].toDouble() : 1);
}

/** 对带 alpha 的像素做三次盒式模糊，得到接近高斯的平滑边缘。 */
static void blurPremultiplied(QImage &image, int radius) {
    if (image.isNull() || image.width() < 2 || image.height() < 2) {
        return;
    }
    constexpr int PassCount = 3;
    QImage buffer(image.size(), image.format());
    const auto blurLine = [&](const QImage &source, QImage &target, bool horizontal) {
        const int count = horizontal ? source.width() : source.height();
        const int lineCount = horizontal ? source.height() : source.width();
        for (int line = 0; line < lineCount; ++line) {
            const auto *sourceLine = horizontal ? source.constScanLine(line) : source.scanLine(0) + line * 4;
            auto *targetLine = horizontal ? target.scanLine(line) : target.scanLine(0) + line * 4;
            const int sourceStride = horizontal ? 4 : source.bytesPerLine();
            const int targetStride = horizontal ? 4 : target.bytesPerLine();
            int sum[4]{};
            for (int offset = -radius; offset <= radius; ++offset) {
                const int index = std::clamp(offset, 0, count - 1);
                const auto *pixel = sourceLine + index * sourceStride;
                for (int channel = 0; channel < 4; ++channel) {
                    sum[channel] += pixel[channel];
                }
            }
            const int window = radius * 2 + 1;
            for (int index = 0; index < count; ++index) {
                auto *pixel = targetLine + index * targetStride;
                for (int channel = 0; channel < 4; ++channel) {
                    pixel[channel] = uchar(sum[channel] / window);
                }
                const int remove = index - radius;
                const int add = index + radius + 1;
                if (remove >= 0) {
                    const auto *oldPixel = sourceLine + remove * sourceStride;
                    for (int channel = 0; channel < 4; ++channel) {
                        sum[channel] -= oldPixel[channel];
                    }
                }
                if (add < count) {
                    const auto *newPixel = sourceLine + add * sourceStride;
                    for (int channel = 0; channel < 4; ++channel) {
                        sum[channel] += newPixel[channel];
                    }
                }
            }
        }
    };
    for (int pass = 0; pass < PassCount; ++pass) {
        blurLine(image, buffer, true);
        blurLine(buffer, image, false);
    }
}
/** 直接映射字体源，避免每次重建字体时把四份大型字体文件复制到堆中。 */
QRawFont Glyphs::loadFont(const QString &filename) {
    auto file = std::make_unique<QFile>(filename);
    if (file->open(QIODevice::ReadOnly)) {
        const auto size = file->size();
        if (const auto address = file->map(0, size)) {
            const auto bytes = QByteArray::fromRawData(reinterpret_cast<const char *>(address), size);
            const QRawFont font(bytes, 1000, QFont::PreferNoHinting);
            mappedFonts.push_back(std::move(file));
            return font;
        }
    }
    return QRawFont(filename, 1000, QFont::PreferNoHinting);
}

Glyphs::RegisteredFonts Glyphs::registeredFonts() const {
    return {resourceRoot, layoutFamilies};
}

Glyphs::Glyphs(const QString &root) : Glyphs(root, nullptr) {
}

Glyphs::Glyphs(const RegisteredFonts &registered) : Glyphs(registered.root, &registered.families) {
}

Glyphs::Glyphs(const QString &root, const QHash<QString, QString> *registeredFamilies) : resourceRoot(root) {
    m_prefetchPool.setMaxThreadCount(1);
    if (registeredFamilies) {
        layoutFamilies = *registeredFamilies;
    }
    for (auto weight : {"light", "regular", "demibold", "bold"}) {
        const auto file = root + "/RhineMiSans-" + weight + ".otf";
        fonts[weight] = QRawFont(file, 1000, QFont::PreferNoHinting);
        if (!registeredFamilies) {
            const int id = QFontDatabase::addApplicationFont(file);
            applicationFonts.append(id);
            layoutFamilies[weight] = QFontDatabase::applicationFontFamilies(id).value(0);
        }
    }
    fonts["symbols"] = loadFont(root + "/NotoSansSymbols2-Regular.ttf");
    const auto data = load(root + "/misans-glyphs.json");
    for (auto font = data.begin(); font != data.end(); ++font) {
        auto entries = font.value().toObject()["glyphs"].toObject();
        for (auto it = entries.begin(); it != entries.end(); ++it) {
            auto o = it.value().toObject();
            glyphs[font.key() + ":" + it.key()] = {o["advance"].toDouble(), path(o["path"].toString())};
        }
    }
    const auto art = load(root + "/boot-lettering-art.json");
    for (auto it = art.begin(); it != art.end(); ++it) {
        for (auto letter : it.value().toObject()["letters"].toArray()) {
            auto o = letter.toObject();
            lettering[it.key()].append({o["width"].toDouble(), path(o["path"].toString())});
        }
    }
}
Glyphs::~Glyphs() {
    // 先丢弃排队任务，并等运行中的任务归还缓存。此时不持有 mutex。
    m_stoppingPrefetch.store(true);
    m_prefetchPool.clear();
    m_prefetchPool.waitForDone();
    if (applicationFonts.isEmpty()) {
        return;
    }
    const auto removeFonts = [ids = applicationFonts] {
        for (int id : ids) {
            if (id >= 0) {
                QFontDatabase::removeApplicationFont(id);
            }
        }
    };
    const auto application = QCoreApplication::instance();
    if (application && QThread::currentThread() != application->thread()) {
        // 部分平台移除字体会同步刷新窗口事件；渲染线程不能在主线程等待其退出时做这一步。
        QMetaObject::invokeMethod(application, removeFonts, Qt::QueuedConnection);
    } else {
        removeFonts();
    }
}

/** 保留已有轮廓和度量；缺字、组合字符和复杂文字才交给 Qt 排版与系统字体回退。 */
bool Glyphs::needsLayout(const QString &text, const QString &weight) {
    const auto key = weight + ':' + text;
    if (const auto cached = layoutRequired.object(key)) {
        return *cached;
    }
    const auto font = fonts.value(weight, fonts["regular"]);
    const auto symbols = fonts["symbols"];
    bool required = false;
    for (char32_t point : text.toUcs4()) {
        const auto category = QChar::category(point);
        const auto direction = QChar::direction(point);
        const auto script = QChar::script(point);
        const bool combining = category == QChar::Mark_NonSpacing ||
                               category == QChar::Mark_SpacingCombining || category == QChar::Mark_Enclosing;
        const bool hangulJamo = script == QChar::Script_Hangul && (point < 0xac00 || point > 0xd7a3);
        const bool contextual = script != QChar::Script_Common && script != QChar::Script_Inherited &&
                                script != QChar::Script_Latin && script != QChar::Script_Han &&
                                script != QChar::Script_Hiragana && script != QChar::Script_Katakana &&
                                script != QChar::Script_Hangul;
        if (point > 0xffff || combining || hangulJamo || contextual || point == 0x200d ||
            direction == QChar::DirR || direction == QChar::DirAL ||
            (!font.supportsCharacter(point) && !symbols.supportsCharacter(point))) {
            required = true;
            break;
        }
    }
    if (text.size() <= 4096) {
        layoutRequired.insert(key, new bool(required));
    }
    return required;
}

/** 缓存不依赖线程的轮廓，不跨线程保存 QGlyphRun 或其回退 QRawFont。 */
Glyphs::Glyph Glyphs::layoutText(const QString &text, const QString &weight, double spacing,
                                const QHash<QString, QRawFont> &rawFonts) {
    const auto key = weight + ':' + QString::number(spacing, 'g', 17) + ':' + text;
    if (const auto cached = shapedText.object(key)) {
        return *cached;
    }
    const auto raw = rawFonts.value(weight, rawFonts.value(QStringLiteral("regular")));
    // 部分平台能直接读取裁剪字库，却不能注册为应用字体，此时使用有效的系统字体族。
    QFont font = QFontDatabase::systemFont(QFontDatabase::GeneralFont);
    const auto family = layoutFamilies.value(weight, layoutFamilies["regular"]);
    if (!family.isEmpty()) {
        font.setFamily(family);
        font.setStyleName(raw.styleName());
    }
    font.setWeight(static_cast<QFont::Weight>(raw.weight()));
    font.setPixelSize(1000);
    font.setHintingPreference(QFont::PreferNoHinting);
    font.setLetterSpacing(QFont::AbsoluteSpacing, spacing);
    QTextLayout layout(text.normalized(QString::NormalizationForm_C), font);
    QTextOption option;
    option.setAlignment(Qt::AlignLeft);
    layout.setTextOption(option);
    layout.beginLayout();
    auto line = layout.createLine();
    if (line.isValid()) {
        line.setLineWidth(1000000);
    }
    layout.endLayout();
    Glyph result;
    result.advance = line.isValid() ? qMax(0., line.horizontalAdvance() - spacing) / 1000 : 0;
    QPainterPath outline;
    outline.setFillRule(Qt::WindingFill);
    for (const auto &run : layout.glyphRuns()) {
        const auto indexes = run.glyphIndexes();
        const auto positions = run.positions();
        const auto fallback = run.rawFont();
        for (qsizetype i = 0; i < indexes.size(); ++i) {
            auto path = fallback.pathForGlyph(indexes[i]);
            path.translate(positions[i].x(), positions[i].y() - line.ascent());
            outline.addPath(path);
        }
    }
    result.path = QTransform::fromScale(1, -1).map(outline);
    if (text.size() <= 4096) {
        shapedText.insert(key, new Glyph(result), qMax(1, text.size()));
    }
    return result;
}

QPainterPath Glyphs::path(const QString &svg) {
    QMutexLocker lock(&mutex);
    if (paths.contains(svg)) {
        return *paths.object(svg);
    }
    static const QRegularExpression re(
        "[a-zA-Z]|[-+]?(?:[0-9]*\\.[0-9]+|[0-9]+\\.?[0-9]*)(?:[eE][-+]?[0-9]+)?");
    QStringList tokens;
    auto matches = re.globalMatch(svg);
    while (matches.hasNext()) {
        tokens << matches.next().captured();
    }
    QPainterPath path;
    path.setFillRule(Qt::WindingFill);
    int i = 0;
    QChar command = 'M';
    QPointF point{}, start{};
    auto number = [&]() { return i < tokens.size() ? tokens[i++].toDouble() : 0.; };
    while (i < tokens.size()) {
        if (tokens[i][0].isLetter()) {
            command = tokens[i++][0];
            if (command.toUpper() == 'Z') {
                path.closeSubpath();
                point = start;
                continue;
            }
        }
        const bool relative = command.isLower();
        const auto origin = relative ? point : QPointF{};
        auto pair = [&]() {
            double x = number() + origin.x();
            double y = number() + origin.y();
            return QPointF(x, y);
        };
        switch (command.toUpper().unicode()) {
        case 'M':
            point = pair();
            path.moveTo(point);
            start = point;
            command = relative ? 'l' : 'L';
            break;
        case 'L':
            point = pair();
            path.lineTo(point);
            break;
        case 'H':
            point.setX(number() + (relative ? point.x() : 0));
            path.lineTo(point);
            break;
        case 'V':
            point.setY(number() + (relative ? point.y() : 0));
            path.lineTo(point);
            break;
        case 'C': {
            auto a = pair();
            auto b = pair();
            auto p = pair();
            path.cubicTo(a, b, p);
            point = p;
            break;
        }
        case 'Q': {
            auto a = pair();
            auto p = pair();
            path.quadTo(a, p);
            point = p;
            break;
        }
        default:
            i = tokens.size();
            break;
        }
    }
    paths.insert(svg, new QPainterPath(path));
    return path;
}
Glyphs::Glyph Glyphs::glyph(const QString &ch, const QString &weight,
                           const QHash<QString, QRawFont> &rawFonts) {
    QMutexLocker lock(&mutex);
    const auto key = weight + ":" + ch;
    if (glyphs.contains(key)) {
        return glyphs[key];
    }
    auto font = rawFonts.value(weight, rawFonts.value(QStringLiteral("regular")));
    auto ids = font.glyphIndexesForString(ch);
    if (ids.isEmpty() || !ids.first()) {
        font = rawFonts.value(QStringLiteral("symbols"));
        ids = font.glyphIndexesForString(ch);
    }
    if (ids.isEmpty() || !ids.first()) {
        return {};
    }
    auto advances = font.advancesForGlyphIndexes(ids);
    // Qt 字形坐标朝下；资源轮廓保持原始字体朝上的坐标。
    auto outline = QTransform::fromScale(1, -1).map(font.pathForGlyph(ids.first()));
    return glyphs[key] = {advances.first().x() / 1000, outline};
}
double Glyphs::textScale() const {
    return m_textScale;
}

void Glyphs::setTextScale(double scale) {
    m_textScale = scale;
}

double Glyphs::width(QString text, double size, QString weight, double tracking) {
    return widthAtSize(text, size * m_textScale, weight, tracking * m_textScale);
}

double Glyphs::widthAtSize(const QString &text, double size, const QString &weight, double tracking) {
    QMutexLocker lock(&mutex);
    // 缓存键原来是「把四个参数序列化成一份 JSON」。width() 在每帧的 fit / inset / 裁剪判断里
    // 被调很多次，JSON 序列化 + UTF-8 往返比查缓存本身还贵。改成定界符拼接：'g',17 保证
    // double 往返精确，文本放最后且数字字段不含 U+001F，因此与原来逐项等价、不会碰撞。
    const auto key = QString::number(size, 'g', 17) + QChar(0x1f) + weight + QChar(0x1f) +
                     QString::number(tracking, 'g', 17) + QChar(0x1f) + text;
    if (const auto cached = widths.object(key)) {
        return *cached;
    }
    if (needsLayout(text, weight)) {
        const auto result = layoutText(text, weight, size > 0 ? tracking * 1000 / size : 0, fonts).advance * size;
        widths.insert(key, new double(result));
        return result;
    }
    double result = 0;
    for (auto ch : text) {
        auto g = glyph(QString(ch), weight, fonts);
        result += g.advance * size + tracking;
    }
    result = qMax(0., result - tracking);
    if (text.size() <= 4096) {
        widths.insert(key, new double(result));
    }
    return result;
}
void Glyphs::prefetch(const QVector<QPair<QString, QString>> &items) {
    struct Item {
        QString text;
        QString weight;
        bool needsLayout;
    };
    QVector<Item> pending;
    {
        QMutexLocker lock(&mutex);
        QSet<QString> seen;
        pending.reserve(items.size());
        for (const auto &item : items) {
            if (item.first.isEmpty() || item.first.size() > 4096) {
                continue;
            }
            const bool layout = needsLayout(item.first, item.second);
            const auto key = item.second + ':' + QString::number(0., 'g', 17) + ':' + item.first;
            if (layout && shapedText.contains(key)) {
                continue;
            }
            const auto dedupe = item.second + QChar(0x1f) + item.first;
            if (seen.contains(dedupe)) {
                continue;
            }
            seen.insert(dedupe);
            pending.append({item.first, item.second, layout});
        }
    }
    if (pending.isEmpty()) {
        return;
    }
    // 跳词或切歌时只保留最新的待处理批次，避免预取落在播放进度之后。
    m_prefetchPool.clear();
    m_prefetchPool.start([this, pending = std::move(pending)] {
        // QRawFont 只能在创建它的线程中使用，后台仅与绘制线程共享缓存的轮廓。
        thread_local QHash<QString, QRawFont> workerFonts;
        if (workerFonts.isEmpty() && !m_stoppingPrefetch.load()) {
            for (auto weight : {"light", "regular", "demibold", "bold"}) {
                const auto file = resourceRoot + "/RhineMiSans-" + weight + ".otf";
                workerFonts.insert(weight, QRawFont(file, 1000, QFont::PreferNoHinting));
            }
            const auto symbols = resourceRoot + "/NotoSansSymbols2-Regular.ttf";
            workerFonts.insert("symbols", QRawFont(symbols, 1000, QFont::PreferNoHinting));
        }
        for (const auto &item : pending) {
            if (m_stoppingPrefetch.load()) {
                return;
            }
            QMutexLocker lock(&mutex);
            if (item.needsLayout) {
                layoutText(item.text, item.weight, 0, workerFonts);
            } else {
                for (const auto ch : item.text) {
                    glyph(QString(ch), item.weight, workerFonts);
                }
            }
        }
    });
}

QVariantMap Glyphs::bounds(QString value, double size, QString weight) {
    return boundsAtSize(value, size * m_textScale, weight);
}

QVariantMap Glyphs::boundsAtSize(const QString &value, double size, const QString &weight) {
    QMutexLocker lock(&mutex);
    if (needsLayout(value, weight)) {
        QTransform transform;
        transform.translate(0, size * 1.044);
        transform.scale(size / 1000, -size / 1000);
        const auto bounds = transform.map(layoutText(value, weight, 0, fonts).path).boundingRect();
        return {{"x", bounds.x()}, {"y", bounds.y()}, {"width", bounds.width()}, {"height", bounds.height()}};
    }
    QRectF bounds;
    bool visible = false;
    double x = 0;
    // 使用和实际绘制完全相同的轮廓变换，避免中英文字体基线造成视觉错位。
    for (auto ch : value) {
        const auto g = glyph(QString(ch), weight, fonts);
        if (!g.path.isEmpty()) {
            QTransform transform;
            transform.translate(x, size * 1.044);
            transform.scale(size / 1000, -size / 1000);
            const auto rect = transform.map(g.path).boundingRect();
            bounds = visible ? bounds.united(rect) : rect;
            visible = true;
        }
        x += g.advance * size;
    }
    return {{"x", bounds.x()}, {"y", bounds.y()}, {"width", bounds.width()}, {"height", bounds.height()}};
}
double Glyphs::inset(QString text, double size, QString weight) {
    QMutexLocker lock(&mutex);
    size *= m_textScale;
    if (text.isEmpty()) {
        return 0;
    }
    if (needsLayout(text, weight)) {
        return layoutText(text, weight, 0, fonts).path.boundingRect().x() * size / 1000;
    }
    auto g = glyph(text.first(1), weight, fonts);
    return !g.path.isEmpty() ? g.path.boundingRect().x() * size / 1000 : 0;
}
QStringList Glyphs::wrap(QString value, double limit, double size, QString weight) {
    return wrapAtSize(value, limit, size * m_textScale, weight);
}

QStringList Glyphs::wrapAtSize(const QString &value, double limit, double size, const QString &weight) {
    QMutexLocker lock(&mutex);
    // 同 width()：别再用「序列化成 JSON」当键。歌词整段文本做键时，序列化本身
    // 就比查缓存贵，而 wrap 在换行布局里是热路径。
    const auto key = QString::number(limit, 'g', 17) + QChar(0x1f) + QString::number(size, 'g', 17) +
                     QChar(0x1f) + weight + QChar(0x1f) + value;
    if (const auto cached = wrapped.object(key)) {
        return *cached;
    }
    const auto clusters = [](const QString &text) {
        QStringList result;
        QTextBoundaryFinder finder(QTextBoundaryFinder::Grapheme, text);
        int start = 0;
        for (int end = finder.toNextBoundary(); end >= 0; end = finder.toNextBoundary()) {
            result.append(text.mid(start, end - start));
            start = end;
        }
        return result;
    };
    const auto isBreakableSpace = [](const QString &cluster) {
        return cluster.size() == 1 && cluster.front() != QChar(0x00a0) && cluster.front().isSpace();
    };

    // 换行只规范 CRLF，不动段落内部的空白字符，避免破坏评论、标题和歌词原文。
    QString text = value;
    text.replace(QStringLiteral("\r\n"), QStringLiteral("\n"));
    text.replace(QChar('\r'), QChar('\n'));
    QStringList lines;
    const auto paragraphs = text.split('\n');
    for (const auto &paragraph : paragraphs) {
        QString line;
        qsizetype lastBreak = -1;
        for (const auto &cluster : clusters(paragraph)) {
            if (!line.isEmpty() && widthAtSize(line + cluster, size, weight) > limit) {
                // 普通空白之后优先断词，否则退回到按字素断开超长单词。
                if (lastBreak > 0 && lastBreak < line.size()) {
                    lines.append(line.left(lastBreak));
                    line = line.mid(lastBreak);
                } else {
                    lines.append(line);
                    line.clear();
                }
                lastBreak = -1;
            }
            line += cluster;
            if (isBreakableSpace(cluster)) {
                lastBreak = line.size();
            }
        }
        lines.append(line);
    }
    // 有界缓存包含完整布局参数；窗口缩放和内容变化使用不同 key。
    wrapped.insert(key, new QStringList(lines), qMax(1, value.size()));
    return lines;
}
double Glyphs::artWidth(QString key, double size, double tracking, int count) {
    QMutexLocker lock(&mutex);
    double result = 0;
    const auto letters = lettering.value(key);
    const auto visible = letters.mid(0, count < 0 ? letters.size() : count);
    for (auto g : visible) {
        result += g.advance * size + tracking;
    }
    return visible.isEmpty() ? 0 : result - tracking;
}
void Glyphs::text(QPainter &c, QString value, double x, double y, double size, QString weight,
                  double tracking, QColor ink) {
    QMutexLocker lock(&mutex);
    if (needsLayout(value, weight)) {
        const auto shaped = layoutText(value, weight, size > 0 ? tracking * 1000 / size : 0, fonts);
        c.save();
        c.translate(x, y + size * 1.044);
        c.scale(size / 1000, -size / 1000);
        c.fillPath(shaped.path, ink);
        c.restore();
        return;
    }
    for (auto ch : value) {
        auto g = glyph(QString(ch), weight, fonts);
        c.save();
        c.translate(x, y + size * 1.044);
        c.scale(size / 1000, -size / 1000);
        c.fillPath(g.path, ink);
        c.restore();
        x += g.advance * size + tracking;
    }
}

/** 把文字先栅格化再做平滑模糊，供歌词未来行使用；缓存按文字和颜色分离。 */
void Glyphs::blurredText(QPainter &c, QString value, double x, double y, double size, QString weight,
                         double tracking, QColor ink, double radius) {
    QMutexLocker lock(&mutex);
    if (value.isEmpty() || size <= 0 || ink.alphaF() <= .001) {
        return;
    }
    const double blurRadius = std::max(.25, radius);
    const QTransform transform = c.deviceTransform();
    const double scaleX = std::hypot(transform.m11(), transform.m12());
    const double scaleY = std::hypot(transform.m21(), transform.m22());
    const double requestedScale = std::max(scaleX, scaleY);
    // 按四分之一像素量化，窗口缩放过程中不会为每一帧生成一份新缓存。
    const double sourceScale = std::isfinite(requestedScale) && requestedScale > 0
                                   ? std::clamp(std::round(requestedScale * 4.) / 4., 1., 3.)
                                   : 2.;
    const auto colorKey = QString::number(qRgb(ink.red(), ink.green(), ink.blue()), 16);
    const auto key = QStringLiteral("blur-v2") + QChar(0x1f) + colorKey + QChar(0x1f) +
                     QString::number(size, 'g', 17) + QChar(0x1f) + weight + QChar(0x1f) +
                     QString::number(tracking, 'g', 17) + QChar(0x1f) + QString::number(blurRadius, 'g', 17) +
                     QChar(0x1f) + QString::number(sourceScale, 'g', 17) + QChar(0x1f) + value;
    if (const auto *cached = blurredTexts.object(key)) {
        c.save();
        c.setRenderHint(QPainter::SmoothPixmapTransform, true);
        c.setOpacity(c.opacity() * ink.alphaF());
        c.drawImage(QRectF(x + cached->localRect.x(), y + cached->localRect.y(), cached->localRect.width(),
                           cached->localRect.height()),
                    cached->image);
        c.restore();
        return;
    }

    const auto bounds = boundsAtSize(value, size, weight);
    const int blurPixels = std::clamp(int(std::lround(blurRadius * sourceScale * .75)), 1, 8);
    const double padding = (3. * blurPixels + 2.) / sourceScale;
    const QRectF local(bounds["x"].toDouble() - padding, bounds["y"].toDouble() - padding,
                       bounds["width"].toDouble() + padding * 2, bounds["height"].toDouble() + padding * 2);
    if (local.width() <= 0 || local.height() <= 0) {
        return;
    }

    QImage image(qMax(1, int(std::ceil(local.width() * sourceScale))),
                 qMax(1, int(std::ceil(local.height() * sourceScale))), QImage::Format_ARGB32_Premultiplied);
    image.fill(Qt::transparent);
    QPainter painter(&image);
    painter.setRenderHint(QPainter::Antialiasing, true);
    painter.scale(sourceScale, sourceScale);
    painter.translate(-local.left(), -local.top());
    auto tint = ink;
    tint.setAlpha(255);
    text(painter, value, 0, 0, size, weight, tracking, tint);
    painter.end();
    blurPremultiplied(image, blurPixels);

    // 局部矩形随缓存图保存，避免把字形边界或屏幕位置误当成绘制原点。
    auto rendered = std::make_unique<BlurredText>();
    rendered->image = std::move(image);
    rendered->localRect = local;
    const auto draw = [&](const BlurredText &entry) {
        c.save();
        c.setRenderHint(QPainter::SmoothPixmapTransform, true);
        c.setOpacity(c.opacity() * ink.alphaF());
        c.drawImage(QRectF(x + entry.localRect.x(), y + entry.localRect.y(), entry.localRect.width(),
                           entry.localRect.height()),
                    entry.image);
        c.restore();
    };
    const int cost = qMax(1, int(rendered->image.sizeInBytes() + key.size()));
    if (cost < blurredTexts.maxCost()) {
        blurredTexts.insert(key, rendered.release(), cost);
        if (const auto *cached = blurredTexts.object(key)) {
            draw(*cached);
            return;
        }
    }
    draw(*rendered);
}
void Glyphs::art(QPainter &c, QString key, double x, double y, double size, int count, double tracking) {
    QMutexLocker lock(&mutex);
    for (auto g : lettering[key].mid(0, count < 0 ? lettering[key].size() : count)) {
        c.save();
        c.translate(x, y);
        c.scale(size / 1000, size / 1000);
        c.fillPath(g.path, c.brush());
        c.restore();
        x += g.advance * size + tracking;
    }
}
void Glyphs::commands(QPainter &c, const QJsonArray &commands, std::function<QImage(QString)> image) {
    renderCommands(c, commands, std::move(image), false);
}
void Glyphs::renderCommands(QPainter &c, const QJsonArray &commands, std::function<QImage(QString)> image,
                            bool cacheText) {
    QMutexLocker lock(&mutex);
    c.setRenderHints(QPainter::Antialiasing | QPainter::SmoothPixmapTransform);
    // 分段探针（RHINE_HUD_PROBE=1）：按操作类型累计 QPainter 耗时，判断该缓存哪一类。
    static const bool opTiming = qEnvironmentVariableIntValue("RHINE_HUD_PROBE") == 1;
    static QHash<QString, double> opMs;
    static int opFrames = 0;
    QElapsedTimer opClock;
    static const bool cullEnabled = [] {
        const auto value = qEnvironmentVariable("RHINE_HUD_CULL");
#ifdef Q_OS_IOS
        return value.isEmpty() || value != QLatin1String("0");
#elif defined(Q_OS_MACOS) || defined(Q_OS_WIN)
        return value.isEmpty() ? qEnvironmentVariable("RHINE_HUD_DIRTY_RECT") != QLatin1String("0")
                               : value == QLatin1String("1");
#else
        return value == QLatin1String("1");
#endif
    }();
    // 相交预筛：脏区重画时整条命令流仍会被逐条执行一遍。QPainter 会把裁剪区外的像素丢掉，
    // 但「文字排版、字形查找、路径构造、封面查找」这些跟像素无关的开销一样照付；静态画面
    // （brand / 导航 / footer / 播放栏）在滑列表时一条都没变，却每帧重算一遍。
    // 这里跟踪与 QPainter 同步的平移/缩放变换栈，把命令包围盒映回初始裁剪空间后判相交，
    // 整体落在裁剪区外的直接跳过。只处理包围盒能精确或保守算出的类型；`gradient` 与未知 op 一律照画。
    struct CullState {
        QRectF clipBox;
        QTransform transform;
        bool active = false;
    };
    CullState cullState;
    if (cullEnabled && c.hasClipping()) {
        cullState.clipBox = c.clipBoundingRect();
        // 空裁剪盒会让每一条命令都被判成"在外面"，等于整屏不画。宁可不优化。
        cullState.active = !cullState.clipBox.isEmpty();
    }
    QList<CullState> cullStack;
    quint64 culled = 0;
    // 包围盒只做「整体在裁剪区之外」的判定；拿不准就返回 false（照画），宁可多画不漏画。
    auto outside = [&](const QRectF &localBox) {
        if (!cullState.active || localBox.isEmpty()) {
            return false;
        }
        const QRectF stageBox =
            cullState.transform.isIdentity() ? localBox : cullState.transform.mapRect(localBox);
        return !cullState.clipBox.intersects(stageBox);
    };
    // 文本宽度按「每字符 1.15 em + 字距」估：中文是全宽 1 em，拉丁约 0.55 em，
    // 足够覆盖粗体与回退字体。Glyphs::text 的基线在 y + 1.044*size，纵向取 [-0.45, +1.65] em
    // 保守包住重音与降部；Glyphs::art 单独给更宽的纵向余量。
    auto textBox = [&](int length, double x, double y, double size, double tracking) {
        const double wide = length * (size * 1.15 + qMax(0.0, tracking));
        return QRectF(x - size * 0.25, y - size * 0.45, wide + size * 0.5, size * 2.10);
    };
    auto artBox = [&](int length, double x, double y, double size, double tracking) {
        const double wide = length * (size * 1.15 + qMax(0.0, tracking));
        return QRectF(x - size * 0.25, y - size * 1.35, wide + size * 0.5, size * 3.0);
    };
    for (const auto &v : commands) {
        const auto a = v.toArray();
        auto op = a[0].toString();
        auto n = [&](int i) { return a[i].toDouble(); };
        if (opTiming) {
            opClock.start();
        }
        if (op == "save") {
            c.save();
            if (cullEnabled) {
                cullStack.append(cullState);
            }
        } else if (op == "restore") {
            c.restore();
            if (cullEnabled && !cullStack.isEmpty()) {
                cullState = cullStack.takeLast();
            }
        } else if (op == "alpha") {
            c.setOpacity(c.opacity() * n(1));
        } else if (op == "translate") {
            const double dx = n(1);
            const double dy = n(2);
            c.translate(dx, dy);
            if (cullState.active) {
                if (std::isfinite(dx) && std::isfinite(dy)) {
                    cullState.transform.translate(dx, dy);
                } else {
                    cullState.active = false;
                }
            }
        } else if (op == "scale") {
            const double sx = n(1);
            const double sy = n(2);
            c.scale(sx, sy);
            if (cullState.active) {
                if (std::isfinite(sx) && std::isfinite(sy) && sx != 0.0 && sy != 0.0) {
                    cullState.transform.scale(sx, sy);
                } else {
                    cullState.active = false;
                }
            }
        } else if (op == "rotate") {
            c.rotate(n(1) * 180 / 3.14159265358979323846);
            // 旋转作用域内不做预筛，待配对 restore 后自动恢复外层预筛状态。
            cullState.active = false;
        } else if (op == "clip") {
            const QRectF next(n(1), n(2), n(3), n(4));
            c.setClipRect(next, Qt::IntersectClip);
            if (cullState.active) {
                const QRectF stageNext =
                    cullState.transform.isIdentity() ? next : cullState.transform.mapRect(next);
                cullState.clipBox = cullState.clipBox.intersected(stageNext);
            }
        } else if (op == "fill") {
            if (outside(QRectF(n(2), n(3), n(4), n(5)))) {
                ++culled;
                continue;
            }
            c.fillRect(QRectF(n(2), n(3), n(4), n(5)), color(a[1]));
        } else if (op == "ellipse") {
            if (outside(QRectF(n(2), n(3), n(4), n(5)))) {
                ++culled;
                continue;
            }
            c.setPen(Qt::NoPen);
            c.setBrush(color(a[1]));
            c.drawEllipse(QRectF(n(2), n(3), n(4), n(5)));
        } else if (op == "ellipse-stroke") {
            if (outside(QRectF(n(2), n(3), n(4), n(5)))) {
                ++culled;
                continue;
            }
            QPen pen(color(a[1]));
            pen.setWidthF(std::max(.5, n(6)));
            const auto rect =
                QRectF(n(2), n(3), n(4), n(5))
                    .adjusted(pen.widthF() * .5, pen.widthF() * .5, -pen.widthF() * .5, -pen.widthF() * .5);
            c.setPen(pen);
            c.setBrush(Qt::NoBrush);
            c.drawEllipse(rect);
        } else if (op == "text") {
            // 越界参数交给原路径处理：这里只判相交，不改语义。
            if (n(4) > 0 && outside(textBox(int(a[1].toString().size()), n(2), n(3), n(4), n(6)))) {
                ++culled;
                continue;
            }
            bool rasterized = false;
#ifdef Q_OS_DARWIN
            rasterized = cacheText && drawRasterCommand(c, a);
#endif
            if (!rasterized) {
                text(c, a[1].toString(), n(2), n(3), n(4), a[5].toString(), n(6), color(a[7]));
            }
        } else if (op == "rolling-text") {
            const QRectF clip(n(2), n(3), n(4), n(5));
            if (outside(clip)) {
                ++culled;
                continue;
            }
            const double left = n(6);
            const double size = n(7);
            const auto weight = a[8].toString();
            const double tracking = n(9);
            const auto ink = color(a[10]);
            c.save();
            c.setOpacity(c.opacity() * n(1));
            c.setClipRect(clip, Qt::IntersectClip);
            const auto rows = a[11].toArray();
            for (const auto &entry : rows) {
                const auto row = entry.toArray();
                const auto label = row.at(0).toString();
                const double top = row.at(1).toDouble();
#ifdef Q_OS_DARWIN
                if (cacheText && drawRasterCommand(c, {"text", label, left, top, size, weight, tracking, a[10]})) {
                    continue;
                }
#endif
                text(c, label, left, top, size, weight, tracking, ink);
            }
            c.restore();
        } else if (op == "blur-text") {
            const double radius = a.size() > 8 ? n(8) : 1.6;
            const double cullMargin = radius * 3. + 2.;
            if (n(4) > 0 && outside(textBox(int(a[1].toString().size()), n(2), n(3), n(4), n(6))
                                        .adjusted(-cullMargin, -cullMargin, cullMargin, cullMargin))) {
                ++culled;
                continue;
            }
            blurredText(c, a[1].toString(), n(2), n(3), n(4), a[5].toString(), n(6), color(a[7]), radius);
        } else if (op == "art") {
            const int letters = a[5].toInt(-1);
            // count < 0 表示整串，长度未知，不筛。
            if (letters >= 0 && outside(artBox(letters, n(2), n(3), n(4), n(6)))) {
                ++culled;
                continue;
            }
            c.setBrush(color(a[7]));
            art(c, a[1].toString(), n(2), n(3), n(4), letters, n(6));
        } else if (op == "fill-path") {
            // 实心几何图标不受字体字形边距影响。
            const auto shape = path(a[1].toString());
            if (outside(shape.boundingRect().adjusted(-1., -1., 1., 1.))) {
                ++culled;
                continue;
            }
            c.fillPath(shape, color(a[2]));
        } else if (op == "path") {
            const auto shape = path(a[1].toString());
            const double penWidth = n(2);
            // 描边会以笔宽向两侧扩张，包围盒要按笔宽外扩。
            if (outside(shape.boundingRect().adjusted(-penWidth - 1., -penWidth - 1., penWidth + 1.,
                                                      penWidth + 1.))) {
                ++culled;
                continue;
            }
            QPen pen(color(a[3]), penWidth, Qt::SolidLine, Qt::FlatCap, Qt::MiterJoin);
            auto dash = a[4].toArray();
            QList<qreal> d;
            for (auto x : dash) {
                d << x.toDouble() / qMax(penWidth, .0001);
            }
            if (!d.isEmpty()) {
                pen.setDashPattern(d);
                pen.setDashOffset(n(5) / qMax(penWidth, .0001));
            }
            c.setPen(pen);
            c.setBrush(Qt::NoBrush);
            c.drawPath(shape);
        } else if (op == "arc") {
            QPainterPath p;
            QRectF r(n(1) - n(3), n(2) - n(3), n(3) * 2, n(3) * 2);
            if (outside(r.adjusted(-n(6) - 1., -n(6) - 1., n(6) + 1., n(6) + 1.))) {
                ++culled;
                continue;
            }
            p.arcMoveTo(r, -n(4) * 180 / 3.14159265358979323846);
            p.arcTo(r, -n(4) * 180 / 3.14159265358979323846, -n(5) * 180 / 3.14159265358979323846);
            c.setPen(QPen(color(a[7]), n(6), Qt::SolidLine, Qt::RoundCap));
            c.setBrush(Qt::NoBrush);
            c.drawPath(p);
        } else if (op == "frosted-panel") {
            const QRectF rect(n(2), n(3), n(4), n(5));
            if (outside(rect)) {
                ++culled;
                continue;
            }
            // 在现有 HUD 内柔化背景反差，沿上缘保留轻微的受光变化。
            const auto tint = color(a[1]);
            QLinearGradient face(rect.topLeft(), rect.bottomLeft());
            face.setColorAt(0., tint.lighter(116));
            face.setColorAt(1., tint.darker(106));
            auto edge = qGray(tint.rgb()) < 128 ? tint.lighter(158) : tint.darker(123);
            edge.setAlphaF(tint.alphaF() * .58);
            constexpr double edgeWidth = 1.;
            c.save();
            c.setPen(QPen(edge, edgeWidth));
            c.setBrush(face);
            const double radius = std::max(0., n(6) - edgeWidth / 2.);
            c.drawRoundedRect(rect.adjusted(.5, .5, -.5, -.5), radius, radius);
            c.restore();
        } else if (op == "vertical-mask") {
            const QRectF rect(n(2), n(3), n(4), n(5));
            if (outside(rect)) {
                ++culled;
                continue;
            }
            const auto baseColor = color(a[1]);
            auto transparentColor = baseColor;
            transparentColor.setAlpha(0);
            QLinearGradient gradient(rect.topLeft(), rect.topLeft() + QPointF(0, n(6)));
            gradient.setColorAt(0., transparentColor);
            gradient.setColorAt(1., baseColor);
            c.fillRect(rect, gradient);
        } else if (op == "right-mask") {
            if (outside(QRectF(n(2), 0, n(4) - n(2), n(5)))) {
                ++culled;
                continue;
            }
#ifdef Q_OS_DARWIN
            if (cacheText && drawRasterCommand(c, a)) {
                continue;
            }
#endif
            // 强度沿平滑曲线提升
            const auto baseColor = color(a[1]);
            const auto start = n(2);
            const auto span = n(3);
            QLinearGradient gradient(QPointF(start, 0), QPointF(start + span, 0));
            constexpr int MaskSteps = 16;
            for (int step = 0; step <= MaskSteps; ++step) {
                const auto progress = double(step) / MaskSteps;
                const auto eased = progress * progress * (3 - 2 * progress);
                auto stopColor = baseColor;
                stopColor.setAlphaF(baseColor.alphaF() * eased);
                gradient.setColorAt(progress, stopColor);
            }
            c.fillRect(QRectF(start, 0, n(4) - start, n(5)), gradient);
        } else if (op == "gradient") {
            QRadialGradient gradient(QPointF(979.2, 518.4), 1100);
            const bool dark = a.size() > 1 && a[1].toBool();
            gradient.setColorAt(0, dark ? QColor(32, 42, 47) : QColor(231, 231, 225));
            gradient.setColorAt(.76, dark ? QColor(23, 33, 37) : QColor(227, 225, 220));
            gradient.setColorAt(1, dark ? QColor(17, 24, 27) : QColor(228, 223, 219));
            c.fillRect(QRectF(-4096, -4096, 8192, 8192), gradient);
        } else if (op == "image") {
            const QRectF rect(n(2), n(3), n(4), n(5));
            // 顺带省掉一次封面查找：整块落在裁剪区外时连 image() 都不用调。
            if (outside(rect)) {
                ++culled;
                continue;
            }
            auto img = image(a[1].toString());
            if (!img.isNull()) {
                c.drawImage(rect, scaledImageForDraw(img, rect, c.deviceTransform()));
            }
        } else if (op == "rounded-image") {
            const QRectF rect(n(2), n(3), n(4), n(5));
            const double radius = n(6);
            if (outside(rect.adjusted(-8, -8, 8, 8))) {
                ++culled;
                continue;
            }
            const auto img = image(a[1].toString());
            if (img.isNull()) {
                continue;
            }
            const auto drawImg = scaledImageForDraw(img, rect, c.deviceTransform());
            QPainterPath shape;
            shape.addRoundedRect(rect, radius, radius);
            c.save();
            c.setPen(Qt::NoPen);
            auto shadow = rect.translated(0, 2);
            QPainterPath shadowPath;
            shadowPath.addRoundedRect(shadow, radius, radius);
            c.fillPath(shadowPath, QColor(0, 0, 0, 28));
            c.restore();
            c.save();
            c.setClipPath(shape);
            c.drawImage(rect, drawImg);
            c.restore();
        }
        if (opTiming) {
            opMs[op] += double(opClock.nsecsElapsed()) / 1e6;
        }
    }
    // 记进性能 JSON，下一份 RHINE Diagnostics 就能看到「这一帧筛掉了多少条命令」。
    if (cullEnabled && c.hasClipping()) {
        auto &stats = RhineRender::hudPaintStats();
        stats.cullConsidered.fetch_add(quint64(commands.size()), std::memory_order_relaxed);
        stats.cullSkipped.fetch_add(culled, std::memory_order_relaxed);
    }
    if (opTiming && ++opFrames % 30 == 0) {
        QStringList parts;
        QList<QPair<double, QString>> sorted;
        for (auto it = opMs.cbegin(); it != opMs.cend(); ++it) {
            sorted.append({it.value(), it.key()});
        }
        std::sort(sorted.begin(), sorted.end(),
                  [](const auto &l, const auto &r) { return l.first > r.first; });
        double total = 0.0;
        for (const auto &row : sorted) {
            total += row.first;
        }
        for (int i = 0; i < sorted.size() && i < 6; ++i) {
            parts << QStringLiteral("%1 %2ms(%3%)")
                         .arg(sorted[i].second)
                         .arg(sorted[i].first / 30.0, 0, 'f', 1)
                         .arg(total > 0 ? sorted[i].first * 100 / total : 0, 0, 'f', 0);
        }
        qWarning().noquote() << "HUD 分项: 每帧共" << QString::number(total / 30.0, 'f', 2) << "ms |" << parts.join(" ");
        opMs.clear();
    }
}
QStringList Glyphs::labelLines(const QJsonObject &value) {
    const auto artist = value["artist"].toString();
    return {value["title"].toString("音乐资料库"), artist.isEmpty() ? QStringLiteral("暂无歌手") : artist,
            value["kind"].toString("MUSIC").toUpper() + " ID " + value["id"].toString("—")};
}

QImage Glyphs::label(const QJsonObject &value) {
    QMutexLocker lock(&mutex);
    QImage img(1024, 440, QImage::Format_RGBA8888_Premultiplied);
    img.fill(QColor::fromRgbF(.902, .886, .851));
    QPainter c(&img);
    c.setRenderHint(QPainter::Antialiasing);
    QColor ink = QColor::fromRgbF(.09, .09, .075);
    c.fillRect(QRectF(12, 12, 1000, 6), ink);
    auto fit = [&](QString s, double y, double maximum, QString weight) {
        double size = maximum;
        while (widthAtSize(s, size, weight) > 954 && size > 34) {
            size -= 2;
        }
        QString shown = s;
        while (widthAtSize(shown, size, weight) > 954 && shown.size() > 1) {
            shown.chop(1);
        }
        if (shown != s) {
            shown.chop(1);
            shown += "…";
        }
        text(c, shown, 30, y, size, weight, 0, ink);
    };
    const auto lines = labelLines(value);
    fit(lines.at(0), 40, 125, "bold");
    fit(lines.at(1), 210, 78, "demibold");
    fit(lines.at(2), 340, 40, "regular");
    return img;
}
void saveImageNative(const QImage &image, const QString &path) {
    image.save(path);
}

#ifdef Q_OS_DARWIN
/** 用原轮廓和 tracking 求设备像素范围，不猜测字体上升部或侧边距。 */
QRect Glyphs::rasterCommandBounds(const QJsonArray &command, const QTransform &transform) {
    if (command[0].toString() == "right-mask") {
        const QRectF area(command[2].toDouble(), 0, command[4].toDouble() - command[2].toDouble(),
                          command[5].toDouble());
        return transform.mapRect(area).adjusted(-2, -2, 2, 2).toAlignedRect();
    }
    const auto value = command[1].toString();
    const double size = command[4].toDouble();
    const auto weight = command[5].toString();
    const double tracking = command[6].toDouble();
    double x = command[2].toDouble();
    const double y = command[3].toDouble();
    QRectF bounds;
    const auto addBounds = [&](const Glyph &glyph, double origin) {
        QTransform glyphTransform = transform;
        glyphTransform.translate(origin, y + size * 1.044);
        glyphTransform.scale(size / 1000, -size / 1000);
        bounds = bounds.united(glyphTransform.mapRect(glyph.path.controlPointRect()));
    };
    if (needsLayout(value, weight)) {
        addBounds(layoutText(value, weight, size > 0 ? tracking * 1000 / size : 0, fonts), x);
    } else {
        for (auto character : value) {
            const auto outline = glyph(QString(character), weight, fonts);
            addBounds(outline, x);
            x += outline.advance * size + tracking;
        }
    }
    if (bounds.isEmpty() || !std::isfinite(bounds.width()) || !std::isfinite(bounds.height()) ||
        !std::isfinite(bounds.left()) || !std::isfinite(bounds.top())) {
        return {};
    }
    // 抗锯齿覆盖可能越过轮廓的取整边界；边缘留两个物理像素。
    const auto pixels = bounds.adjusted(-2, -2, 2, 2).toAlignedRect();
    if (pixels.width() > 4096 || pixels.height() > 4096 ||
        qint64(pixels.width()) * pixels.height() > 1024 * 1024) {
        return {};
    }
    return pixels;
}

/** 在原设备坐标栅格化后裁出缓存；保留背景和所有舍入步骤。 */
std::unique_ptr<Glyphs::RasterText> Glyphs::rasterizeCommand(QPainter &ctx, const QJsonArray &command,
                                                             const QImage &image, int pixelBudget) {
    const auto transform = ctx.deviceTransform();
    const bool mask = command[0].toString() == "right-mask";
    auto pixels = rasterCommandBounds(command, transform);
    if (mask) {
        pixels = pixels.intersected(image.rect());
        if (ctx.hasClipping()) {
            pixels = pixels.intersected(transform.map(ctx.clipPath()).boundingRect().toAlignedRect());
        }
    }
    if (pixels.isEmpty() ||
        (!mask && ctx.hasClipping() && !transform.map(ctx.clipPath()).contains(QRectF(pixels)))) {
        return {};
    }
    // 先验证背景与结果的总预算，避免大遮罩每帧栅格化后又被 QCache 拒绝。
    const qint64 pixelBytes = qint64(pixels.width()) * pixels.height() * 8;
    if (pixelBytes > pixelBudget) {
        return {};
    }
    auto entry = std::make_unique<RasterText>();
    entry->origin = pixels.topLeft();
    // 保留原背景一起栅格化，避免半透明遮罩上二次预乘和合成的舍入误差。
    entry->background = image.copy(pixels);
    entry->background.setDevicePixelRatio(1);
    if (rasterScratch.size() != image.size() || rasterScratch.format() != image.format()) {
        rasterScratch = QImage(image.size(), image.format());
        rasterScratch.setColorSpace(image.colorSpace());
        rasterScratch.fill(Qt::transparent);
    }
    QPainter painter(&rasterScratch);
    painter.setCompositionMode(QPainter::CompositionMode_Source);
    painter.drawImage(pixels.topLeft(), entry->background);
    painter.setCompositionMode(QPainter::CompositionMode_SourceOver);
    painter.setRenderHints(ctx.renderHints());
    // 保持完整设备坐标，避免移到小图原点后浮点取整改变边缘覆盖率。
    painter.setWorldTransform(transform);
    if (mask) {
        if (ctx.hasClipping()) {
            painter.setClipPath(ctx.clipPath());
        }
        commands(painter, QJsonArray{command}, {}, false);
    } else {
        text(painter, command[1].toString(), command[2].toDouble(), command[3].toDouble(),
             command[4].toDouble(), command[5].toString(), command[6].toDouble(), color(command[7]));
    }
    painter.end();
    entry->image = rasterScratch.copy(pixels);
    return entry;
}

/** 缓存重复文字与遮罩的完整像素；动态透明度、特殊合成和投影沿用原绘制。 */
bool Glyphs::drawRasterCommand(QPainter &ctx, const QJsonArray &command) {
    const auto transform = ctx.deviceTransform();
    const auto deviceImage = dynamic_cast<QImage *>(ctx.device());
    const bool supportedImage =
        deviceImage && (deviceImage->format() == QImage::Format_ARGB32_Premultiplied ||
                        deviceImage->format() == QImage::Format_RGBA8888_Premultiplied);
    if (!supportedImage || ctx.paintEngine()->type() != QPaintEngine::Raster || !transform.isAffine() ||
        command[1].toString().size() > 4096 || deviceImage->sizeInBytes() > 32 * 1024 * 1024 ||
        ctx.opacity() != 1 || ctx.compositionMode() != QPainter::CompositionMode_SourceOver) {
        return false;
    }
    QByteArray key;
    QDataStream stream(&key, QIODevice::WriteOnly);
    const bool mask = command[0].toString() == "right-mask";
    if (mask && ctx.hasClipping()) {
        const auto clip = transform.map(ctx.clipPath());
        const auto bounds = clip.boundingRect();
        if (clip.elementCount() != 5) {
            return false;
        }
        for (int i = 0; i < clip.elementCount(); ++i) {
            const auto point = clip.elementAt(i);
            const bool corner =
                (std::abs(point.x - bounds.left()) < 1e-6 || std::abs(point.x - bounds.right()) < 1e-6) &&
                (std::abs(point.y - bounds.top()) < 1e-6 || std::abs(point.y - bounds.bottom()) < 1e-6);
            if (!corner || std::abs(point.x - std::round(point.x)) > 1e-6 ||
                std::abs(point.y - std::round(point.y)) > 1e-6) {
                // 分数像素或曲线裁剪重建会再次取整，保留原画笔的覆盖率计算。
                return false;
            }
        }
    }
    stream << command << transform << quint32(ctx.renderHints()) << quint32(deviceImage->format());
    if (mask) {
        stream << deviceImage->size() << ctx.hasClipping() << ctx.clipPath();
    }
    const RasterText *cached = rasterText.object(key);
    if (!cached) {
        if (!rasterCandidates.contains(key)) {
            rasterCandidates.insert(key, new bool(true), qMax(1, int(key.size())));
            return false;
        }
        auto entry = rasterizeCommand(ctx, command, *deviceImage, rasterText.maxCost() - int(key.size()));
        if (!entry) {
            return false;
        }
        const int bytes = int(entry->image.sizeInBytes() + entry->background.sizeInBytes() + key.size());
        rasterText.insert(key, entry.release(), bytes);
        cached = rasterText.object(key);
    }
    if (!cached) {
        return false;
    }
    if (!mask && ctx.hasClipping() &&
        !transform.map(ctx.clipPath()).contains(QRectF(cached->origin, cached->image.size()))) {
        return false;
    }
    const QRect area(cached->origin, cached->image.size());
    bool sameBackground = true;
    if (deviceImage->rect().contains(area)) {
        for (int y = 0; y < area.height(); ++y) {
            const auto pixels = deviceImage->constScanLine(area.top() + y) + area.left() * 4;
            if (std::memcmp(pixels, cached->background.constScanLine(y), size_t(area.width()) * 4) != 0) {
                sameBackground = false;
                break;
            }
        }
    } else {
        auto background = deviceImage->copy(area);
        background.setDevicePixelRatio(1);
        sameBackground = background == cached->background;
    }
    if (!sameBackground) {
        // 背景或前序指令变化时回退原绘制，绝不把旧背景盖回画面。
        return false;
    }
    ctx.save();
    if (mask) {
        // 缓存已包含裁剪边缘覆盖率；整块连同原背景拷贝，不能再次乘裁剪抗锯齿。
        ctx.setClipping(false);
    }
    ctx.setWorldTransform(QTransform());
    bool invertible = false;
    const auto inverse = ctx.deviceTransform().inverted(&invertible);
    if (invertible) {
        // 以物理像素原位拷贝；现有裁剪区域仍由原画笔保留。
        ctx.setWorldTransform(inverse);
        ctx.setRenderHint(QPainter::SmoothPixmapTransform, false);
        ctx.setCompositionMode(QPainter::CompositionMode_Source);
        ctx.drawImage(cached->origin, cached->image);
        ++rasterHits;
    }
    ctx.restore();
    return invertible;
}

void Glyphs::clearRasterCache() {
    QMutexLocker lock(&mutex);
    rasterText.clear();
    rasterCandidates.clear();
    rasterScratch = QImage();
    rasterHits = 0;
}

int Glyphs::rasterCacheBytes() {
    QMutexLocker lock(&mutex);
    return rasterText.totalCost() + int(rasterScratch.sizeInBytes());
}

quint64 Glyphs::rasterCacheHits() {
    QMutexLocker lock(&mutex);
    return rasterHits;
}

void Glyphs::commands(QPainter &c, const QJsonArray &commands, std::function<QImage(QString)> image,
                      bool cacheText) {
    renderCommands(c, commands, std::move(image), cacheText);
}
#endif

QImage Glyphs::scaledImageForDraw(const QImage &source, const QRectF &targetRect,
                                  const QTransform &deviceTransform) {
    if (source.isNull() || targetRect.isEmpty() || deviceTransform.type() > QTransform::TxScale) {
        return source;
    }
    const QRectF deviceRect = deviceTransform.mapRect(targetRect);
    const int targetW = int(std::ceil(deviceRect.width()));
    const int targetH = int(std::ceil(deviceRect.height()));
    if (targetW <= 0 || targetH <= 0 || targetW > 512 || targetH > 512) {
        return source;
    }
    // 只有源图明显大于目标物理尺寸（≥ 2 倍宽或高）时才预缩放，避免对接近 1:1 的小图做无意义拷贝。
    if (source.width() < targetW * 2 && source.height() < targetH * 2) {
        return source;
    }
    const QString key = QStringLiteral("%1:%2x%3").arg(source.cacheKey()).arg(targetW).arg(targetH);
    if (const auto *cached = scaledImages.object(key)) {
        ++scaledImageHits;
        return *cached;
    }
    QImage scaled = source.scaled(targetW, targetH, Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
    if (scaled.isNull()) {
        return source;
    }
    if (scaled.format() != QImage::Format_RGBA8888_Premultiplied &&
        scaled.format() != QImage::Format_ARGB32_Premultiplied) {
        scaled = scaled.convertToFormat(QImage::Format_RGBA8888_Premultiplied);
    }
    const int cost = qMax(1, int(scaled.sizeInBytes()));
    scaledImages.insert(key, new QImage(scaled), cost);
    return scaled;
}

int Glyphs::scaledImageCacheBytes() {
    QMutexLocker lock(&mutex);
    return scaledImages.totalCost();
}

quint64 Glyphs::scaledImageCacheHits() {
    QMutexLocker lock(&mutex);
    return scaledImageHits;
}

void Glyphs::clearBlurCache() {
    QMutexLocker lock(&mutex);
    blurredTexts.clear();
    scaledImages.clear();
}
