#include "Glyphs.h"
#include "UiMotion.h"
#include "render/HudDirtyRect.h"
#include "render/HudPaintStats.h"
#include <QGuiApplication>
#include <QFile>
#include <QFileInfo>
#include <QDir>
#include <QJsonDocument>
#include <QJsonObject>
#include <QTextBoundaryFinder>
#include <QDebug>
#include <cmath>

/** 直接验证实际绘制、度量和换行，不以业务状态存在代替字符可见。 */
int main(int argc, char **argv) {
    // 开启视口预筛以便在桌面回归里直接验证 iOS 裁剪预筛与像素一致性。
    qputenv("RHINE_HUD_CULL", "1");
    QGuiApplication application(argc, argv);
    const auto root = application.arguments().value(1);
    Glyphs glyphs(root);
    bool passed = true;
    const auto check = [&](bool valid, const QString &name) {
        qInfo() << "Glyph check:" << name << valid;
        passed &= valid;
    };
    QFile source(root + "/misans-glyphs.json");
    check(source.open(QIODevice::ReadOnly), "load baseline glyph metrics");
    const auto regular =
        QJsonDocument::fromJson(source.readAll()).object()["regular"].toObject()["glyphs"].toObject();
    const QString baseline = QStringLiteral("RHINE MUSIC / 2026");
    double expected = 0;
    for (QChar character : baseline) {
        expected += regular[QString(character)].toObject()["advance"].toDouble() * 24;
    }
    check(std::abs(glyphs.width(baseline, 24) - expected) < 0.000001, "existing Latin metrics remain exact");

    const QString korean = QStringLiteral("밤하늘의 별빛을 따라");
    const QStringList samples{QStringLiteral("中文与 English"),
                              QStringLiteral("君の声が聞こえる 髙﨑"),
                              korean,
                              korean.normalized(QString::NormalizationForm_D),
                              QStringLiteral("Cafe\u0301 か\u3099 𠮷野家"),
                              QStringLiteral("مرحبا بالعالم")};
    // 会话切换时，新批次替换尚未开始的预取任务，随后立即销毁场景字形缓存。
    const auto fonts = glyphs.registeredFonts();
    for (int batch = 0; batch < 4; ++batch) {
        Glyphs prefetchGlyphs(fonts);
        QVector<QPair<QString, QString>> pending;
        for (int row = 0; row < 16; ++row) {
            pending.append({samples[row % samples.size()] + QString::number(row), "regular"});
        }
        prefetchGlyphs.prefetch(pending);
        prefetchGlyphs.prefetch({{baseline, "bold"}, {samples.back(), "demibold"}});
    }
    check(std::isfinite(glyphs.width(samples.back(), 32)),
          "destroying a cache with pending prefetch leaves registered fonts usable");

    QImage preview(1100, 440, QImage::Format_ARGB32_Premultiplied);
    preview.fill(Qt::white);
    QPainter painter(&preview);
    painter.setRenderHint(QPainter::Antialiasing);
    for (int row = 0; row < samples.size(); ++row) {
        const auto &text = samples[row];
        const auto bounds = glyphs.bounds(text, 32);
        check(bounds["width"].toDouble() > 0 && bounds["height"].toDouble() > 0,
              QStringLiteral("multilingual text has visible outlines: %1").arg(text));
        const double advance = glyphs.width(text, 32);
        check(std::isfinite(advance) && advance > 0 && advance < 1000,
              "multilingual advance is finite and bounded");
        glyphs.text(painter, text, 30, 20 + row * 65, 32, "regular", 0, Qt::black);
    }
    painter.end();
    QImage blurred(500, 90, QImage::Format_ARGB32_Premultiplied);
    blurred.fill(Qt::transparent);
    QPainter blurredPainter(&blurred);
    glyphs.blurredText(blurredPainter, QStringLiteral("未来歌词"), 20, 20, 32, "bold", 0,
                       QColor(28, 43, 34, 180), 1.8);
    blurredPainter.end();
    int koreanInk = 0;
    for (int y = 150; y < 210; ++y) {
        for (int x = 30; x < 800; ++x) {
            koreanInk += preview.pixelColor(x, y).lightness() < 128;
        }
    }
    check(koreanInk > 100, "Korean lyrics paint visible pixels");
    int blurredInk = 0;
    for (int y = 0; y < blurred.height(); ++y) {
        for (int x = 0; x < blurred.width(); ++x) {
            blurredInk += blurred.pixelColor(x, y).alpha() > 0;
        }
    }
    check(blurredInk > 100, "blurred lyrics paint visible pixels");
    check(std::abs(glyphs.width(korean, 32) -
                   glyphs.width(korean.normalized(QString::NormalizationForm_D), 32)) < 0.001,
          "composed and decomposed Hangul use consistent metrics");
    const QString clusters = QStringLiteral("e\u0301か\u3099𠮷가");
    const auto lines = glyphs.wrap(clusters, 25, 32);
    check(lines.join(QString()) == clusters, "wrapping preserves all Unicode content");
    const auto whitespaceLines =
        glyphs.wrap(QStringLiteral("A  B\tC\u00a0D\r\nE"), 1000, 32, "regular");
    check(whitespaceLines == QStringList{QStringLiteral("A  B\tC\u00a0D"), QStringLiteral("E")},
          "wrapping preserves whitespace and normalizes CRLF");
    for (const auto &line : lines) {
        check(!line.isEmpty() && !line.front().isLowSurrogate() && !line.back().isHighSurrogate() &&
                  !line.front().isMark(),
              "wrapping never splits surrogate pairs or combining sequences");
    }

    const auto measure = [&glyphs](const QString &text, double size, const QString &weight, double tracking) {
        return glyphs.widthAtSize(text, size, weight, tracking);
    };
    UiMotion::RollingLabel rolling;
    const QJsonArray rollingInk{.12, .18, .33, .88};
    rolling.render(samples[0], 16.25, 28.75, 24., QStringLiteral("bold"), .12, 1., true, false,
                   rollingInk, measure);
    rolling.render(samples[4] + samples[5], 16.25, 28.75, 24., QStringLiteral("bold"), .12, 1.1, true, false,
                   rollingInk, measure);
    const auto rollingCommands = rolling.render(samples[4] + samples[5], 16.25, 28.75, 24., QStringLiteral("bold"),
                                                .12, 1.26, true, false, rollingInk, measure);
    QJsonArray expandedRolling;
    bool hasRollingCell = false;
    for (const auto &value : rollingCommands) {
        const auto command = value.toArray();
        if (command.at(0) != "rolling-text") {
            expandedRolling.append(command);
            continue;
        }
        hasRollingCell = true;
        expandedRolling.append(QJsonArray{"save"});
        expandedRolling.append(QJsonArray{"alpha", command.at(1)});
        expandedRolling.append(QJsonArray{"clip", command.at(2), command.at(3), command.at(4), command.at(5)});
        const auto rows = command.at(11).toArray();
        for (const auto &value : rows) {
            const auto row = value.toArray();
            expandedRolling.append(QJsonArray{"text", row.at(0), command.at(6), row.at(1), command.at(7),
                                               command.at(8), command.at(9), command.at(10)});
        }
        expandedRolling.append(QJsonArray{"restore"});
    }
    check(hasRollingCell, "animated labels emit bounded drawing commands");
    for (const auto dpr : {1., 1.25, 1.5}) {
        const auto render = [&](const QJsonArray &commands) {
            QImage image(QSize(int(740 * dpr), int(128 * dpr)), QImage::Format_ARGB32_Premultiplied);
            image.setDevicePixelRatio(dpr);
            image.fill(QColor(208, 188, 172));
            QPainter canvas(&image);
            canvas.setClipRect(QRectF(7., 14., 575., 81.));
            canvas.translate(1.25, 2.75);
            canvas.setOpacity(.83);
            glyphs.commands(canvas, commands, {});
            canvas.end();
            return image;
        };
        check(render(rollingCommands) == render(expandedRolling),
              "rolling label pixels match expanded clip and opacity commands");
    }
#ifdef Q_OS_DARWIN
    // 只验证缓存是否命中、何时失效；两条栅格路径的像素结果存在环境差异，不做逐像素比较。
    // 用例只覆盖会进缓存的路径：整数 DPR、不透明度和裁剪都取默认值。
    const QJsonArray cacheCommands{
        QJsonArray{"save"},
        QJsonArray{"translate", 8.125, 3.375},
        QJsonArray{"scale", .87, .87},
        QJsonArray{"alpha", 1.},
        QJsonArray{"right-mask", QJsonArray{.9, .89, .86, .5}, 60.25, 85., 460., 135.},
        QJsonArray{"text", baseline, 12.25, 6.875, 22., "regular", .125, QJsonArray{.12, .2, .32, 1.}},
        QJsonArray{"text", samples[0], 16.5, 43.25, 24., "demibold", 0., QJsonArray{.8, .2, .11, .77}},
        QJsonArray{"text", samples[5], 14.75, 78.125, 24., "regular", 0., QJsonArray{.2, .4, .6, 1.}},
        QJsonArray{"restore"}};
    for (const auto format : {QImage::Format_ARGB32_Premultiplied, QImage::Format_RGBA8888_Premultiplied}) {
        for (double dpr : {1., 2.}) {
            for (const QColor background : {QColor(Qt::transparent), QColor(51, 69, 87, 103)}) {
                const auto render = [&](bool cached) {
                    QImage image(QSize(int(480 * dpr), int(140 * dpr)), format);
                    image.setDevicePixelRatio(dpr);
                    image.fill(background);
                    QPainter painter(&image);
                    glyphs.commands(painter, cacheCommands, [](QString) { return QImage(); }, cached);
                    painter.end();
                    return image;
                };
                glyphs.clearRasterCache();
                // 第一次只登记候选，第二次才栅格化并真正命中缓存。
                render(true);
                render(true);
                check(glyphs.rasterCacheHits() > 0,
                      QStringLiteral("repeated text enters raster cache: DPR %1 background %2")
                          .arg(dpr)
                          .arg(background.name(QColor::HexArgb)));
            }
        }
    }
    const QJsonArray maskedText{QJsonArray{"right-mask", QJsonArray{.9, .89, .86, .5}, 831, 300, 1920, 984},
                                QJsonArray{"text", "POWERED BY RHINE LAB", 1736.68, 967, 10, "demibold", 0,
                                           QJsonArray{.08, .085, .075, 1., "calibratedRGB"}},
                                QJsonArray{"text", "metal-baseline-s…", 60, 845, 37, "regular", 0,
                                           QJsonArray{.08, .085, .075, 1., "calibratedRGB"}},
                                QJsonArray{"text", "Rendering Reference", 1075.2, 332, 15, "regular", 0,
                                           QJsonArray{.08, .085, .075, 1., "calibratedRGB"}}};
    const auto renderMaskedText = [&](bool cached, QColor background = Qt::transparent) {
        QImage image(2560, 1440, QImage::Format_RGBA8888_Premultiplied);
        image.fill(background);
        QPainter painter(&image);
        painter.scale(1440. / 1080, 1440. / 1080);
        glyphs.commands(painter, maskedText, [](QString) { return QImage(); }, cached);
        painter.end();
        return image;
    };
    glyphs.clearRasterCache();
    renderMaskedText(true);
    renderMaskedText(true);
    check(glyphs.rasterCacheHits() > 0, "translucent mask enters raster cache");
    const auto hitsBeforeBackgroundChange = glyphs.rasterCacheHits();
    const QColor changedBackground(30, 60, 80, 91);
    renderMaskedText(true, changedBackground);
    check(glyphs.rasterCacheHits() == hitsBeforeBackgroundChange,
          "changed background never reuses stale pixels");
    glyphs.clearRasterCache();
    check(glyphs.rasterCacheBytes() == 0, "hidden-window trim releases raster cache");
    {
        // 背景与结果刚好占满像素预算时，键仍需要空间；应在分配临时画布前回退。
        const QJsonArray largeMask{
            QJsonArray{"right-mask", QJsonArray{.9, .89, .86, .5}, 0, 4096, 4096, 1024}};
        QImage image(4096, 1024, QImage::Format_RGBA8888_Premultiplied);
        for (int frame = 0; frame < 3; ++frame) {
            image.fill(Qt::transparent);
            QPainter painter(&image);
            glyphs.commands(painter, largeMask, {}, true);
        }
        check(glyphs.rasterCacheBytes() == 0, "oversized masks avoid repeated scratch allocations");
        glyphs.clearRasterCache();
    }

#endif
    {
        // 验证带根节点 scale(unit, unit) 的竖屏资料库命令流脏区归因、1Hz 进度条、
        // 播放键形变、文字降部覆盖与跨后缀变换兜底。
        const double unit = 1080.0 / 852.0;
        const QSizeF stage(393.0 * unit, 1080.0);
        auto makePortraitArchive = [&](const QString &indexText, const QString &row0, const QString &row1,
                                       double progress, const QString &playPath) {
            QJsonArray cmds;
            cmds.append(QJsonArray{"save"});
            cmds.append(QJsonArray{"scale", unit, unit});
            // 顶部标题栏
            cmds.append(
                QJsonArray{"text", "RHINE LAB", 20., 58., 15., "bold", 0., QJsonArray{.1, .1, .1, 1.}});
            // 资料库索引与四行槽位
            cmds.append(
                QJsonArray{"text", indexText, 300., 512., 9., "regular", 0., QJsonArray{.4, .4, .4, 1.}});
            cmds.append(QJsonArray{"save"});
            cmds.append(QJsonArray{"clip", 0., 530., 393., 184.});
            cmds.append(QJsonArray{"fill", QJsonArray{.8, .6, .2, .14}, 20., 578., 353., 42.});
            cmds.append(QJsonArray{"text", row0, 56., 544., 14., "regular", 0., QJsonArray{.4, .4, .4, 1.}});
            cmds.append(QJsonArray{"text", row1, 56., 590., 18., "demibold", 0., QJsonArray{.1, .1, .1, 1.}});
            cmds.append(QJsonArray{"save"});
            cmds.append(QJsonArray{"translate", 359., 592.});
            cmds.append(QJsonArray{"scale", 16. / 24., 16. / 24.});
            cmds.append(QJsonArray{"path", "M 9 6 L 15 12 L 9 18", 1.8, QJsonArray{.1, .1, .1, 1.},
                                   QJsonArray{}, 0.});
            cmds.append(QJsonArray{"restore"});
            cmds.append(QJsonArray{"restore"});
            // 底部迷你播放器与导航
            cmds.append(QJsonArray{"fill", QJsonArray{.93, .93, .89, 1.}, 0., 718., 393., 134.});
            cmds.append(QJsonArray{"fill", QJsonArray{.78, .61, .22, 1.}, 0., 718., 393. * progress, 2.});
            cmds.append(QJsonArray{"image", "cover://mini", 20., 733., 34., 34.});
            cmds.append(QJsonArray{"save"});
            cmds.append(QJsonArray{"translate", 295., 752.});
            cmds.append(QJsonArray{"scale", 40. / 46., 40. / 46.});
            cmds.append(QJsonArray{"fill-path", playPath, QJsonArray{.1, .1, .1, 1.}});
            cmds.append(QJsonArray{"restore"});
            cmds.append(
                QJsonArray{"text", "资料库", 40., 800., 13., "demibold", 0., QJsonArray{.1, .1, .1, 1.}});
            cmds.append(QJsonArray{"restore"});
            return cmds;
        };
        const QString playTri = QStringLiteral("M -5 -10 L 9 0 L -5 10 Z");
        const QString pauseBars =
            QStringLiteral("M -6 -9 L -3 -9 L -3 9 L -6 9 Z M 3 -9 L 6 -9 L 6 9 L 3 9 Z");
        const auto frameA = makePortraitArchive("001 / 042", "Track A", "Track B", 0.25, playTri);
        const auto frameScroll = makePortraitArchive("002 / 042", "Track B", "Track C", 0.25, playTri);
        const auto scrollDirty = RhineRender::hudDirtyRect(frameA, frameScroll, stage);
        const double scrollAreaRatio =
            (scrollDirty.rect.width() * scrollDirty.rect.height()) / (stage.width() * stage.height());
        check(!scrollDirty.full && !scrollDirty.equal && scrollAreaRatio > 0.05 && scrollAreaRatio < 0.35 &&
                  scrollDirty.rect.top() > 480. * unit && scrollDirty.rect.bottom() <= 716. * unit,
              "portrait archive scroll dirty rect isolates list band and skips header/player");

        const auto frameProgress = makePortraitArchive("001 / 042", "Track A", "Track B", 0.26, playTri);
        const auto progressDirty = RhineRender::hudDirtyRect(frameA, frameProgress, stage);
        const double progressAreaRatio =
            (progressDirty.rect.width() * progressDirty.rect.height()) / (stage.width() * stage.height());
        check(!progressDirty.full && !progressDirty.equal && progressAreaRatio > 0.0 &&
                  progressAreaRatio < 0.02,
              "1Hz playback progress tick dirties < 2% of portrait canvas");

        const auto frameMorph = makePortraitArchive("001 / 042", "Track A", "Track B", 0.25, pauseBars);
        const auto morphDirty = RhineRender::hudDirtyRect(frameA, frameMorph, stage);
        const double morphAreaRatio =
            (morphDirty.rect.width() * morphDirty.rect.height()) / (stage.width() * stage.height());
        check(!morphDirty.full && !morphDirty.equal && morphAreaRatio > 0.0 && morphAreaRatio < 0.02,
              "play button SVG path morph dirties tight button rect under translate+scale");

        // 文字降部覆盖校验：y=100、size=20 时基线在 120.88，降部约到 130，必须落入脏区。
        QJsonArray textBefore;
        textBefore.append(QJsonArray{"text", "gyjpq", 20., 100., 20., "regular", 0., QJsonArray{.1, .1, .1, 1.}});
        QJsonArray textAfter;
        textAfter.append(QJsonArray{"text", "GYJPQ", 20., 100., 20., "regular", 0., QJsonArray{.1, .1, .1, 1.}});
        const auto textDirty = RhineRender::hudDirtyRect(textBefore, textAfter, QSizeF(1920., 1080.));
        check(!textDirty.full && textDirty.rect.top() <= 100. && textDirty.rect.bottom() >= 130.,
              "text dirty rect covers full ascender and descender below y");

        // ellipse-stroke / rounded-image / blur-text 均可定位而不退回整屏重画。
        const QJsonArray miscBefore{
            QJsonArray{"ellipse-stroke", QJsonArray{.1, .1, .1, 1.}, 10., 20., 30., 30., 2.},
            QJsonArray{"rounded-image", "cover://a", 60., 20., 56., 56., 6.},
            QJsonArray{"blur-text", "future", 20., 120., 24., "bold", 0., QJsonArray{.1, .1, .1, 1.}, 2.}};
        const QJsonArray miscAfter{
            QJsonArray{"ellipse-stroke", QJsonArray{.2, .2, .2, 1.}, 10., 20., 30., 30., 2.},
            QJsonArray{"rounded-image", "cover://b", 60., 20., 56., 56., 6.},
            QJsonArray{"blur-text", "next", 20., 120., 24., "bold", 0., QJsonArray{.1, .1, .1, 1.}, 2.}};
        const auto miscDirty = RhineRender::hudDirtyRect(miscBefore, miscAfter, QSizeF(1920., 1080.));
        check(!miscDirty.full && !miscDirty.rect.isEmpty() && miscDirty.rect.bottom() < 220.,
              "ellipse-stroke, rounded-image, and blur-text compute bounded dirty rects");

        // 中间段修改了后续公共后缀继承的 translate 时，必须安全退回整屏重画。
        const QJsonArray shiftBefore{QJsonArray{"save"}, QJsonArray{"translate", 10., 0.},
                                     QJsonArray{"fill", QJsonArray{1., 0., 0., 1.}, 0., 0., 20., 20.},
                                     QJsonArray{"restore"}};
        const QJsonArray shiftAfter{QJsonArray{"save"}, QJsonArray{"translate", 40., 0.},
                                    QJsonArray{"fill", QJsonArray{1., 0., 0., 1.}, 0., 0., 20., 20.},
                                    QJsonArray{"restore"}};
        check(RhineRender::hudDirtyRect(shiftBefore, shiftAfter, QSizeF(1920., 1080.)).full,
              "translate leak into common suffix safely falls back to full repaint");

        const QJsonArray fadeBefore{QJsonArray{"save"}, QJsonArray{"alpha", 0.4},
                                    QJsonArray{"fill", QJsonArray{1., 0., 0., 1.}, 40., 30., 80., 20.},
                                    QJsonArray{"restore"},
                                    QJsonArray{"fill", QJsonArray{0., 0., 0., 1.}, 0., 200., 1920., 880.}};
        auto fadeAfter = fadeBefore;
        fadeAfter.replace(1, QJsonArray{"alpha", 0.6});
        const auto fadeDirty = RhineRender::hudDirtyRect(fadeBefore, fadeAfter, QSizeF(1920., 1080.));
        check(!fadeDirty.full && fadeDirty.rect == QRectF(40., 30., 80., 20.),
              "HUD opacity animates only the draws inside its saved scope");

        const QJsonArray clipBefore{QJsonArray{"save"}, QJsonArray{"clip", 20., 30., 60., 20.},
                                    QJsonArray{"fill", QJsonArray{1., 0., 0., 1.}, 0., 0., 320., 100.},
                                    QJsonArray{"restore"},
                                    QJsonArray{"fill", QJsonArray{0., 0., 0., 1.}, 0., 720., 1920., 60.}};
        auto clipAfter = clipBefore;
        clipAfter.replace(1, QJsonArray{"clip", 60., 35., 60., 20.});
        const QSize clipCanvasSize(1920, 1080);
        const auto clipDirty = RhineRender::hudDirtyRect(clipBefore, clipAfter, clipCanvasSize);
        check(!clipDirty.full && clipDirty.rect == QRectF(20., 30., 100., 25.),
              "moving a rolling-label clip redraws both positions without dirtying the player");
        if (!clipDirty.full) {
            QImage partial(clipCanvasSize, QImage::Format_ARGB32_Premultiplied);
            QImage expected(clipCanvasSize, QImage::Format_ARGB32_Premultiplied);
            partial.fill(Qt::transparent);
            expected.fill(Qt::transparent);
            {
                QPainter painter(&partial);
                glyphs.commands(painter, clipBefore, {});
                painter.setCompositionMode(QPainter::CompositionMode_Source);
                painter.fillRect(clipDirty.rect, Qt::transparent);
                painter.setCompositionMode(QPainter::CompositionMode_SourceOver);
                painter.setClipRect(clipDirty.rect);
                glyphs.commands(painter, clipAfter, {});
            }
            {
                QPainter painter(&expected);
                glyphs.commands(painter, clipAfter, {});
            }
            check(partial == expected, "moving a rolling-label clip matches a full repaint pixel for pixel");
        }

        // 视口预筛（含根节点 scale 与图标 translate+scale）与未裁剪渲染像素一致，且不触发裁剪外图片加载。
        QImage cover1024(1024, 1024, QImage::Format_RGBA8888_Premultiplied);
        cover1024.fill(QColor(200, 120, 60, 255));
        {
            QPainter cp(&cover1024);
            cp.fillRect(128, 128, 768, 768, QColor(40, 90, 180, 255));
        }
        const QSize canvasPx(393, 852);
        QImage fullRef(canvasPx, QImage::Format_RGBA8888_Premultiplied);
        fullRef.fill(Qt::transparent);
        {
            QPainter p(&fullRef);
            p.scale(852. / 1080., 852. / 1080.);
            glyphs.commands(p, frameScroll,
                            [&](QString key) { return key == "cover://mini" ? cover1024 : QImage(); });
        }
        const QRect clipBand(0, 500, 393, 216);
        int offClipImageLookups = 0;
        auto &stats = RhineRender::hudPaintStats();
        stats.cullConsidered.store(0, std::memory_order_relaxed);
        stats.cullSkipped.store(0, std::memory_order_relaxed);
        QImage culledImg(canvasPx, QImage::Format_RGBA8888_Premultiplied);
        culledImg.fill(Qt::transparent);
        {
            QPainter p(&culledImg);
            p.setClipRect(clipBand);
            p.scale(852. / 1080., 852. / 1080.);
            glyphs.commands(p, frameScroll, [&](QString key) {
                ++offClipImageLookups;
                return key == "cover://mini" ? cover1024 : QImage();
            });
        }
        check(offClipImageLookups == 0 && stats.cullSkipped.load(std::memory_order_relaxed) > 0,
              "portrait viewport culling skips off-clip commands and mini-player cover lookup");
        check(culledImg.copy(clipBand) == fullRef.copy(clipBand),
              "portrait viewport culling matches unclipped reference pixels bit-for-bit");

        // 用上一帧的画布局部重画，验证被移走的内容会清除，且其他区域完全保留。
        QImage retained(canvasPx, QImage::Format_RGBA8888_Premultiplied);
        retained.fill(Qt::transparent);
        const qreal scale = 852. / 1080.;
        const auto coverLookup = [&](QString key) { return key == "cover://mini" ? cover1024 : QImage(); };
        {
            QPainter painter(&retained);
            painter.scale(scale, scale);
            glyphs.commands(painter, frameA, coverLookup);
        }
        const QRect repaint = QTransform::fromScale(scale, scale)
                                  .mapRect(scrollDirty.rect).adjusted(-2, -2, 2, 2).toAlignedRect();
        {
            QPainter painter(&retained);
            painter.setClipRect(repaint);
            painter.setCompositionMode(QPainter::CompositionMode_Source);
            painter.fillRect(repaint, Qt::transparent);
            painter.setCompositionMode(QPainter::CompositionMode_SourceOver);
            painter.scale(scale, scale);
            glyphs.commands(painter, frameScroll, coverLookup);
        }
        check(retained == fullRef, "HUD partial repaint matches a full redraw, including removed pixels");

        // 预缩放 HUD 封面缓存：1024×1024 封面画进 34pt@3x（102px）和 rounded-image 56pt@3x 命中缓存且可清理。
        glyphs.clearBlurCache();
        const QJsonArray coverCmds{QJsonArray{"save"}, QJsonArray{"scale", 3., 3.},
                                   QJsonArray{"image", "cover://mini", 20., 20., 34., 34.},
                                   QJsonArray{"rounded-image", "cover://mini", 80., 20., 56., 56., 6.},
                                   QJsonArray{"restore"}};
        QImage coverCanvas(480, 260, QImage::Format_RGBA8888_Premultiplied);
        const auto paintCovers = [&] {
            coverCanvas.fill(Qt::transparent);
            QPainter p(&coverCanvas);
            glyphs.commands(p, coverCmds, [&](QString) { return cover1024; });
        };
        const quint64 hitsBefore = glyphs.scaledImageCacheHits();
        paintCovers();
        const int bytesAfterFirst = glyphs.scaledImageCacheBytes();
        paintCovers();
        const quint64 hitsAfterSecond = glyphs.scaledImageCacheHits();
        check(bytesAfterFirst > 0 && hitsAfterSecond >= hitsBefore + 2,
              "oversized HUD covers populate and hit prescaled image cache");
        glyphs.clearBlurCache();
        check(glyphs.scaledImageCacheBytes() == 0, "clearBlurCache releases prescaled HUD cover cache");
    }
    const auto previewPath = application.arguments().value(2);
    if (!previewPath.isEmpty()) {
        QDir().mkpath(QFileInfo(previewPath).absolutePath());
        check(preview.save(previewPath), "save multilingual rendering preview");
    }
    return passed ? 0 : 1;
}
