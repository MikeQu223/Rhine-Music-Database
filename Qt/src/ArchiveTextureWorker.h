#pragma once

#include "render/ArchiveHudLabel.h"
#include <QCache>
#include <QColor>
#include <QHashFunctions>
#include <QImage>
#include <QList>
#include <QString>
#include <condition_variable>
#include <mutex>
#include <optional>
#include <thread>
#include <variant>

class Glyphs;

// CPU-side archive texture preparation. The font owner outlives the worker.
class ArchiveTextureWorker {
  public:
    static constexpr int SpineWidth = 24;
    static constexpr int SpineHeight = 256;

    struct SpineRequest {
        QString title;
        QColor color;
        bool operator==(const SpineRequest &) const = default;

        friend size_t qHash(const SpineRequest &request, size_t seed = 0) noexcept {
            return qHash(request.title, seed);
        }
    };

    ArchiveTextureWorker(const Glyphs &fontOwner, bool glass);
    ~ArchiveTextureWorker();

    void prefetchSpines(const QList<SpineRequest> &requests);
    void prefetchHud(const QList<ArchiveHudLabel::Content> &requests);
    QImage spine(const SpineRequest &request);
    QList<QImage> hud(const ArchiveHudLabel::Content &request);

    static QImage paintSpine(Glyphs &glyphs, bool glass, const SpineRequest &request);
    static QList<QImage> paintHud(const ArchiveHudLabel::Content &request);

  private:
    struct HudRequest {
        ArchiveHudLabel::Content content;
        bool operator==(const HudRequest &) const = default;

        friend size_t qHash(const HudRequest &request, size_t seed = 0) noexcept {
            const auto &content = request.content;
            return qHashMulti(seed, content.title, content.count, content.position, content.kind,
                              content.playing);
        }
    };
    using Request = std::variant<SpineRequest, HudRequest>;

    void run(Glyphs &glyphs, bool glass);

    std::mutex mutex;
    std::condition_variable changed;
    QList<SpineRequest> pendingSpines;
    QList<HudRequest> pendingHud;
    std::optional<Request> active;
    bool stopping = false;
    // About 3 MiB of spine tiles and 6 MiB of complete HUD mip chains.
    QCache<SpineRequest, QImage> readySpines{128};
    QCache<HudRequest, QList<QImage>> readyHud{12};
    std::thread worker;
};
