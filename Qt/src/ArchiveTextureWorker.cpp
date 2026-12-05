#include "ArchiveTextureWorker.h"
#include "Glyphs.h"
#include <QSet>
#include <QTextBoundaryFinder>
#include <utility>

namespace {
template <typename Key, typename Value>
QList<Key> pendingRequests(const QList<Key> &requests, const Key *active, const QCache<Key, Value> &ready,
                           qsizetype limit) {
    QList<Key> result;
    QSet<Key> seen;
    for (const auto &request : requests) {
        if (seen.contains(request) || (active && *active == request) || ready.contains(request)) {
            continue;
        }
        seen.insert(request);
        result.append(request);
        if (result.size() == limit) {
            break;
        }
    }
    return result;
}
}

ArchiveTextureWorker::ArchiveTextureWorker(const Glyphs &fontOwner, bool glass)
    : worker([this, fonts = fontOwner.registeredFonts(), glass] {
          // QRawFont objects stay on the thread that creates them.
          Glyphs glyphs(fonts);
          run(glyphs, glass);
      }) {
}

ArchiveTextureWorker::~ArchiveTextureWorker() {
    {
        std::lock_guard lock(mutex);
        stopping = true;
    }
    changed.notify_one();
    worker.join();
}

void ArchiveTextureWorker::prefetchSpines(const QList<SpineRequest> &requests) {
    constexpr qsizetype maxPendingSpines = 48;
    {
        std::lock_guard lock(mutex);
        const auto *working = active ? std::get_if<SpineRequest>(&*active) : nullptr;
        pendingSpines = pendingRequests(requests, working, readySpines, maxPendingSpines);
        if (pendingSpines.isEmpty()) {
            return;
        }
    }
    changed.notify_one();
}

void ArchiveTextureWorker::prefetchHud(const QList<ArchiveHudLabel::Content> &requests) {
    QList<HudRequest> labels;
    labels.reserve(requests.size());
    for (const auto &content : requests) {
        labels.append(HudRequest{content});
    }
    {
        std::lock_guard lock(mutex);
        const auto *working = active ? std::get_if<HudRequest>(&*active) : nullptr;
        pendingHud = pendingRequests(labels, working, readyHud, ArchiveHudLabel::TileCount);
        if (pendingHud.isEmpty()) {
            return;
        }
    }
    changed.notify_one();
}

QImage ArchiveTextureWorker::spine(const SpineRequest &request) {
    std::lock_guard lock(mutex);
    const auto *pixels = readySpines.object(request);
    return pixels ? *pixels : QImage{};
}

QList<QImage> ArchiveTextureWorker::hud(const ArchiveHudLabel::Content &request) {
    std::lock_guard lock(mutex);
    const auto *levels = readyHud.object(HudRequest{request});
    return levels ? *levels : QList<QImage>{};
}

void ArchiveTextureWorker::run(Glyphs &glyphs, bool glass) {
    std::unique_lock lock(mutex);
    for (;;) {
        changed.wait(lock, [this] { return stopping || !pendingHud.isEmpty() || !pendingSpines.isEmpty(); });
        if (stopping) {
            return;
        }
        if (!pendingHud.isEmpty()) {
            const auto request = pendingHud.takeFirst();
            active = request;
            lock.unlock();
            auto levels = paintHud(request.content);
            lock.lock();
            if (!stopping && !levels.isEmpty()) {
                readyHud.insert(request, new QList<QImage>(std::move(levels)));
            }
        } else {
            const auto request = pendingSpines.takeFirst();
            active = request;
            lock.unlock();
            auto pixels = paintSpine(glyphs, glass, request);
            lock.lock();
            if (!stopping && !pixels.isNull()) {
                readySpines.insert(request, new QImage(std::move(pixels)));
            }
        }
        active.reset();
    }
}

QList<QImage> ArchiveTextureWorker::paintHud(const ArchiveHudLabel::Content &request) {
    auto coverage = ArchiveHudLabel::rasterize(request.title, request.count, request.position, request.kind,
                                               request.playing);
    QList<QImage> levels;
    levels.reserve(ArchiveHudLabel::MaxMipLevel + 1);
    for (int level = 0; level <= ArchiveHudLabel::MaxMipLevel && !coverage.isNull(); ++level) {
        levels.append(coverage);
        if (level < ArchiveHudLabel::MaxMipLevel) {
            coverage = ArchiveHudLabel::nextMip(coverage);
        }
    }
    if (levels.size() != ArchiveHudLabel::MaxMipLevel + 1) {
        return {};
    }
    return levels;
}


QImage ArchiveTextureWorker::paintSpine(Glyphs &glyphs, bool glass, const SpineRequest &request) {
    const auto paperColor = request.color;
    QImage image(SpineWidth, SpineHeight, QImage::Format_RGBA8888);
    if (image.isNull()) {
        return {};
    }
    image.fill(paperColor);
    QPainter painter(&image);
    painter.setRenderHint(QPainter::Antialiasing);
    // 原版盒脊两侧有透明轨反光边；透明主题封条底端保留莱茵建筑橙(#DF7106)/太阳金(#F2AC29)刻度标。
    if (!glass) {
        painter.fillRect(0, 0, 2, SpineHeight, paperColor.lighter(155));
        painter.fillRect(2, 0, 1, SpineHeight, paperColor.darker(140));
        painter.fillRect(SpineWidth - 3, 0, 1, SpineHeight, paperColor.lighter(135));
        painter.fillRect(SpineWidth - 2, 0, 2, SpineHeight, paperColor.darker(115));
        painter.fillRect(3, 3, SpineWidth - 6, 1, paperColor.lighter(140));
        painter.fillRect(3, SpineHeight - 4, SpineWidth - 6, 1, paperColor.darker(135));
    } else {
        const bool lightPaper = qGray(paperColor.rgb()) > 145;
        painter.fillRect(5, SpineHeight - 10, SpineWidth - 10, 2,
                         lightPaper ? QColor(0xDF, 0x71, 0x06) : QColor(0xF2, 0xAC, 0x29));
    }

    constexpr int inset = 11;
    constexpr int gap = 4;
    constexpr int size = 15;
    constexpr auto weight = "bold";
    const QColor ink = !glass
                           ? QColor("#eae3d0")
                           : (qGray(paperColor.rgb()) > 145 ? QColor("#121314") : QColor("#f2f1ec"));
    QString roman;
    int offset = inset;
    const auto drawRun = [&](QString run, bool upright, bool last = false) {
        if (run.isEmpty() || offset + size > SpineHeight - inset) {
            return;
        }
        const auto available = SpineHeight - inset - offset - (last ? 0 : size);
        bool truncated = false;
        double advance = upright ? size : glyphs.widthAtSize(run, size, weight);
        if (advance > available) {
            if (upright) {
                offset = SpineHeight - inset - size;
                run = QStringLiteral("…");
            } else {
                QString prefix;
                QTextBoundaryFinder boundaries(QTextBoundaryFinder::Grapheme, run);
                for (auto end = boundaries.toNextBoundary(); end > 0; end = boundaries.toNextBoundary()) {
                    const auto candidate = run.left(end) + QStringLiteral("…");
                    if (glyphs.widthAtSize(candidate, size, weight) > available) {
                        break;
                    }
                    prefix = run.left(end);
                }
                run = prefix + QStringLiteral("…");
            }
            truncated = true;
            advance = glyphs.widthAtSize(run, size, weight);
        }
        const auto draw = [&](double x, double y) {
            if (!glass) {
                glyphs.text(painter, run, x + 0.5, y + 0.8, size, weight, 0, QColor(32, 23, 18, 240));
            }
            glyphs.text(painter, run, x, y, size, weight, 0, ink);
        };
        // Center the ink, including the glyph renderer's baseline offset, inside the spine.
        const auto bounds = glyphs.boundsAtSize(run, size, weight);
        const auto centerX = bounds.value(QStringLiteral("x")).toDouble() +
                             bounds.value(QStringLiteral("width")).toDouble() / 2;
        const auto centerY = bounds.value(QStringLiteral("y")).toDouble() +
                             bounds.value(QStringLiteral("height")).toDouble() / 2;
        if (upright) {
            draw(SpineWidth / 2. - centerX, offset + size / 2. - centerY);
        } else {
            painter.save();
            painter.translate(SpineWidth / 2., offset);
            painter.rotate(90);
            draw(0, -centerY);
            painter.restore();
        }
        offset = truncated ? SpineHeight : offset + int(std::ceil(advance)) + gap;
    };
    const auto text = request.title.simplified();
    QTextBoundaryFinder graphemes(QTextBoundaryFinder::Grapheme, text);
    qsizetype start = 0;
    for (auto end = graphemes.toNextBoundary(); end > 0 && offset < SpineHeight;
         end = graphemes.toNextBoundary()) {
        const auto grapheme = text.mid(start, end - start);
        start = end;
        const auto script = QChar::script(grapheme.at(0).isHighSurrogate() && grapheme.size() > 1
                                              ? QChar::surrogateToUcs4(grapheme.at(0), grapheme.at(1))
                                              : grapheme.at(0).unicode());
        const bool upright = script == QChar::Script_Han || script == QChar::Script_Hiragana ||
                             script == QChar::Script_Katakana || script == QChar::Script_Hangul;
        if (upright) {
            drawRun(roman, false);
            roman.clear();
            drawRun(grapheme, true, end == text.size());
        } else {
            roman += grapheme;
        }
    }
    drawRun(roman, false, true);
    painter.end();
    return image;
}
