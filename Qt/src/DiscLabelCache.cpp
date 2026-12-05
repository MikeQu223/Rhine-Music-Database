#include "DiscLabelCache.h"
#include "Glyphs.h"

#include <QSet>
#include <utility>

DiscLabelCache::DiscLabelCache(const Glyphs &rendererGlyphs)
    : worker([this, fonts = rendererGlyphs.registeredFonts()] {
          // QRawFont is thread-local. Reuse the registered family names, and load the fonts on this thread.
          Glyphs glyphs(fonts);
          run(glyphs);
      }) {
}

DiscLabelCache::~DiscLabelCache() {
    {
        std::lock_guard lock(mutex);
        stopping = true;
    }
    changed.notify_one();
    worker.join();
}

QStringList DiscLabelCache::revision(const QJsonObject &item) {
    return Glyphs::labelLines(item);
}

QList<QImage> DiscLabelCache::buildMips(Glyphs &glyphs, const QJsonObject &item) {
    auto level = glyphs.label(item)
                     .scaled(512, 220, Qt::IgnoreAspectRatio, Qt::SmoothTransformation)
                     .convertToFormat(QImage::Format_RGBA8888_Premultiplied);
    QList<QImage> levels;
    while (!level.isNull()) {
        levels.append(level);
        if (level.width() == 1 && level.height() == 1) {
            return levels;
        }
        level = level.scaled(qMax(1, level.width() / 2), qMax(1, level.height() / 2), Qt::IgnoreAspectRatio,
                             Qt::SmoothTransformation);
    }
    return {};
}

void DiscLabelCache::prefetch(const QList<QJsonObject> &items) {
    constexpr int maxRevisions = 12;
    QSet<QStringList> wanted;
    QList<Request> requests;
    {
        std::lock_guard lock(mutex);
        for (const auto &item : items) {
            auto key = revision(item);
            if (wanted.contains(key)) {
                continue;
            }
            wanted.insert(key);
            if (key != activeRevision && !ready.contains(key)) {
                requests.append({std::move(key), item});
            }
            if (wanted.size() == maxRevisions) {
                break;
            }
        }
        activeWanted = wanted.contains(activeRevision);
        pending = std::move(requests);
        if (pending.isEmpty()) {
            return;
        }
    }
    changed.notify_one();
}

QList<QImage> DiscLabelCache::lookup(const QStringList &revision) {
    std::lock_guard lock(mutex);
    if (const auto *levels = ready.object(revision)) {
        return *levels;
    }
    return {};
}

void DiscLabelCache::run(Glyphs &glyphs) {
    std::unique_lock lock(mutex);
    for (;;) {
        changed.wait(lock, [this] { return stopping || !pending.isEmpty(); });
        if (stopping) {
            return;
        }
        const auto request = pending.takeFirst();
        activeRevision = request.revision;
        activeWanted = true;
        lock.unlock();
        auto levels = buildMips(glyphs, request.item);
        lock.lock();
        if (activeWanted && !stopping && !levels.isEmpty()) {
            ready.insert(request.revision, new QList<QImage>(std::move(levels)));
        }
        activeRevision.clear();
    }
}
