#include "ArchiveTextureWorker.h"
#include "DiscLabelCache.h"
#include "Glyphs.h"
#include "NativeScene.h"
#include "render/ArchiveTextReveal.h"
#include <QDebug>
#include <QDir>
#include <QElapsedTimer>
#include <QGuiApplication>
#include <QJsonObject>
#include <QThread>

namespace {
bool checkArchiveTextReveal() {
    using RhineRender::ArchiveTextReveal;
    ArchiveTextReveal reveal;
    const QString title = QStringLiteral("Same title");
    const QString different = QStringLiteral("Different title");
    const auto blank = ArchiveTextReveal::SpineBlankMs;
    const auto fade = ArchiveTextReveal::FadeMs;
    int budget = 1;
    const bool startsBlank = reveal.update(7, title, 1, 0, blank, true, budget) == 0.f &&
                             reveal.update(8, title, 1, 0, blank, false, budget) == 0.f && budget == 1;
    reveal.finishFrame(1);
    const bool warmWaits = reveal.update(7, title, 2, blank - 1, blank, true, budget) == 0.f && budget == 1;
    const bool warmStarts = reveal.update(7, title, 2, blank, blank, true, budget) == 0.f && budget == 0;
    const bool nextWaits = reveal.update(8, title, 2, blank, blank, true, budget) == 0.f;
    reveal.finishFrame(2);
    budget = 1;
    const auto midpoint = blank + fade / 2;
    const bool independent = reveal.update(7, title, 3, midpoint, blank, true, budget) == .5f &&
                             reveal.update(8, title, 3, midpoint, blank, true, budget) == 0.f && budget == 0 &&
                             reveal.update(7, different, 3, midpoint, blank, true, budget) == 0.f;
    reveal.finishFrame(3);
    reveal.finishFrame(4);
    budget = 1;
    const bool reentryStartsBlank = reveal.update(7, title, 5, midpoint + fade, blank, true, budget) == 0.f &&
                                    budget == 1;
    if (!(startsBlank && warmWaits && warmStarts && nextWaits && independent && reentryStartsBlank)) {
        qCritical() << "Archive text did not wait and fade independently of the cached atlas tile";
        return false;
    }
    return true;
}

bool checkArchiveCameraTail(const QString &root) {
    NativeScene scene(root);
    if (!scene.ready()) {
        return false;
    }
    scene.resize(1920, 1080);
    scene.setMode("archive");
    scene.profileFrames(true);
    const QJsonArray songs{QJsonObject{{"kind", "song"}, {"key", "song:track"}, {"title", "Track"}}};
    QJsonArray columns;
    for (int position = 0; position < 16; ++position) {
        columns.append(QJsonObject{{"position", position}, {"key", QString::number(position)}, {"songs", songs}});
    }
    scene.setArchiveColumns(columns, 7, 0);
    const auto initial = scene.sample(1.);
    scene.setArchiveGesture(true);
    const auto repeated = scene.sample(1.);
    if (initial["view"] != repeated["view"] || initial["projection"] != repeated["projection"] ||
        repeated["archiveOverview"].toDouble() != 0.) {
        qCritical() << "A repeated camera timestamp advanced the overview";
        return false;
    }
    const auto advanced = scene.sample(1.006);
    if (advanced["archiveOverview"].toDouble() <= 0. || advanced["projection"] == repeated["projection"]) {
        qCritical() << "The overview did not move after a positive elapsed interval";
        return false;
    }
    for (int frame = 1; frame <= 150; ++frame) {
        scene.sample(1.006 + frame * .01);
    }
    scene.setArchiveGesture(false);
    QJsonObject closing;
    for (int frame = 1; frame <= 48; ++frame) {
        closing = scene.sample(2.506 + frame * .01);
    }
    const auto racks = [](const QJsonObject &value) {
        return value["stats"].toObject()["cameraTail"].toArray().at(6).toInt();
    };
    if (closing["archiveOverview"].toDouble() >= .01 || racks(closing) == 0) {
        qCritical() << "The rack window closed before the displayed overview camera settled";
        return false;
    }
    for (int frame = 49; frame <= 180; ++frame) {
        closing = scene.sample(2.506 + frame * .01);
    }
    if (racks(closing) != 0) {
        qCritical() << "The settled camera did not restore the normal rack window";
        return false;
    }
    return true;
}

bool checkColdRackLift(const QString &root) {
    NativeScene scene(root);
    if (!scene.ready()) {
        qCritical() << scene.failure;
        return false;
    }
    scene.resize(1280, 720);
    scene.setMode("archive");
    const QJsonArray songs{QJsonObject{{"kind", "song"}, {"key", "song:loaded"}, {"title", "Track"}}};
    const QJsonObject neighbor{{"position", 0}, {"key", "ready-rack"}, {"songs", songs}};
    QJsonObject selected{{"position", 1}, {"key", "cold-rack"}, {"songs", QJsonArray{}}};
    scene.setArchiveColumns({neighbor, selected}, 1, 0);
    const auto height = [](const QJsonObject &frame) {
        return frame["stats"].toObject()["modelPosition"].toArray().at(1).toDouble();
    };
    double time = 1.0;
    QJsonObject waiting;
    for (int frame = 0; frame < 180; ++frame, time += .016) {
        waiting = scene.sample(time);
    }
    auto loadedSong = songs.at(0).toObject();
    loadedSong["key"] = "song:new";
    selected["songs"] = QJsonArray{loadedSong};
    scene.setArchiveColumns({neighbor, selected}, 1, 0);
    const auto first = scene.sample(time);
    const auto hasSelected = [](const QJsonObject &frame) {
        const auto draws = frame["draws"].toArray();
        return std::any_of(draws.cbegin(), draws.cend(),
                           [](const QJsonValue &draw) { return draw.toObject()["musicSelected"].toBool(); });
    };
    if (hasSelected(waiting) || !hasSelected(first) || !scene.changed() ||
        std::abs(height(first) - height(waiting)) > .08) {
        qCritical() << "A cold rack did not reveal its card at the placeholder height"
                    << hasSelected(waiting) << hasSelected(first) << scene.changed()
                    << height(waiting) << height(first);
        return false;
    }
    QJsonObject settled;
    for (int frame = 0; frame < 180; ++frame) {
        time += .016;
        settled = scene.sample(time);
    }
    if (height(settled) - height(first) < .40) {
        qCritical() << "The newly loaded track did not animate to its normal browsing lift";
        return false;
    }
    return true;
}

bool checkArchiveTextureWorker(Glyphs &glyphs) {
    using Spine = ArchiveTextureWorker::SpineRequest;
    const Spine oldSpine{QStringLiteral("塞壬 / Archive 01"), QColor("#72604f")};
    const Spine recolored{oldSpine.title, QColor("#315574")};
    const ArchiveHudLabel::Content hud{QStringLiteral("视相博物馆：演化"), 14, 5, "album", true};
    const auto expectedHud = ArchiveTextureWorker::paintHud(hud);
    if (expectedHud.size() != ArchiveHudLabel::MaxMipLevel + 1) {
        return false;
    }
    for (bool glass : {false, true}) {
        ArchiveTextureWorker worker(glyphs, glass);
        worker.prefetchSpines({oldSpine});
        worker.prefetchSpines({recolored, oldSpine});
        worker.prefetchHud({hud});
        QElapsedTimer deadline;
        deadline.start();
        QImage spine, old;
        QList<QImage> levels;
        while (deadline.elapsed() < 10000) {
            spine = worker.spine(recolored);
            old = worker.spine(oldSpine);
            levels = worker.hud(hud);
            if (!spine.isNull() && !old.isNull() && !levels.isEmpty()) {
                break;
            }
            QCoreApplication::processEvents();
            QThread::msleep(2);
        }
        if (levels != expectedHud || spine.isNull() || old.isNull() ||
            spine != ArchiveTextureWorker::paintSpine(glyphs, glass, recolored) ||
            old != ArchiveTextureWorker::paintSpine(glyphs, glass, oldSpine) || old == spine) {
            qCritical() << "Archive worker returned missing or different texture pixels";
            return false;
        }
    }
    // A tile whose pixels haven't arrived must not be bound or recorded as uploaded.
    std::array<ArchiveHudLabel::Tile, ArchiveHudLabel::TileCount> tiles;
    auto pending = hud;
    pending.title = QStringLiteral("下一张专辑");
    QBitArray prepared(2);
    prepared.setBit(1);
    const auto assignments = ArchiveHudLabel::assignTiles(tiles, {pending, hud}, 1, 1, prepared);
    if (assignments.at(0).slot != -1 || !assignments.at(1).upload ||
        tiles.at(assignments.at(1).slot).content != hud) {
        qCritical() << "Unprepared archive label occupied an atlas slot";
        return false;
    }
    return true;
}

bool checkArchiveLabelNeighbors(const QString &root) {
    NativeScene scene(root);
    if (!scene.ready()) {
        qCritical() << scene.failure;
        return false;
    }
    scene.resize(1280, 720);
    scene.setMode("archive");
    QJsonArray songs;
    for (int i = 0; i < 9; ++i) {
        const auto id = QString::number(i);
        songs.append(QJsonObject{{"kind", "song"}, {"id", id}, {"key", "song:" + id}, {"title", id}});
    }
    const auto setTracks = [&](const QJsonArray &tracks) {
        scene.setArchiveColumns({QJsonObject{{"position", 0}, {"key", "test-rack"}, {"songs", tracks}}}, 0, 0);
    };
    const auto expect = [&](std::initializer_list<int> indices, const char *stage) {
        QList<QJsonObject> expected;
        for (const int index : indices) {
            expected.append(songs.at(index).toObject());
        }
        if (scene.archiveLabelNeighbors() == expected) {
            return true;
        }
        qCritical() << stage << "expected" << expected << "got" << scene.archiveLabelNeighbors();
        return false;
    };
    setTracks(songs);
    scene.sample(1.);
    if (!expect({0, 1, 8, 2, 7}, "initial wrapped neighborhood")) {
        return false;
    }
    scene.setArchiveGesture(false, 0, 4);
    scene.sample(1.02);
    if (!expect({4, 5, 3, 6, 2}, "four-track drag before release")) {
        return false;
    }
    auto corrected = songs.at(4).toObject();
    corrected["title"] = "Updated in place";
    songs.replace(4, corrected);
    setTracks(songs);
    scene.sample(1.04);
    if (!expect({4, 5, 3, 6, 2}, "same preview with revised song metadata")) {
        return false;
    }
    scene.clearArchiveColumns();
    if (!expect({}, "cleared rack")) {
        return false;
    }
    setTracks({songs.at(7), songs.at(8)});
    scene.sample(1.06);
    return expect({7, 8}, "rebuilt two-track rack without duplicates");
}

bool checkAdjacentArchiveRacks(const QString &root) {
    NativeScene scene(root);
    if (!scene.ready()) {
        qCritical() << scene.failure;
        return false;
    }
    scene.resize(1280, 720);
    scene.setMode("archive");
    const auto rack = [](int position, int firstId, int count, int selected) {
        QJsonArray songs;
        for (int i = 0; i < count; ++i) {
            const auto id = QString::number(firstId + i);
            songs.append(QJsonObject{{"kind", "song"}, {"key", "song:" + id}, {"title", id}});
        }
        return QJsonObject{{"position", position}, {"selected", selected}, {"songs", songs}};
    };
    const auto titles = [](const QList<QJsonObject> &items) {
        QStringList result;
        for (const auto &item : items) {
            result.append(item["title"].toString());
        }
        return result;
    };
    scene.setArchiveColumns({rack(2, 1, 2, 0), rack(9, 10, 7, 2), rack(12, 20, 2, 1)}, 2, 0);
    scene.sample(1.);
    if (titles(scene.archiveLabelNeighbors()) != QStringList{"1", "2", "12", "21"}) {
        qCritical() << "Adjacent archive candidates must follow remembered selection across sparse racks and wrap";
        return false;
    }
    scene.setArchiveColumns({rack(2, 1, 2, 0), rack(9, 10, 7, 3)}, 2, 0);
    const auto before = scene.sample(1.02);
    if (titles(scene.archiveLabelNeighbors()) != QStringList{"1", "2", "13"}) {
        qCritical() << "Changing the remembered selection must refresh the pair without duplicating the sole neighbor";
        return false;
    }
    scene.setArchiveCommitOffset(0, -1);
    if (!scene.trySelectArchiveCell(2, 1)) {
        qCritical() << "A vertical selection in an initialized rack should reuse the scene columns";
        return false;
    }
    const auto after = scene.sample(1.04);
    const auto row = [](const QJsonObject &frame) {
        return frame["stats"].toObject()["selectedCell"].toObject()["row"].toInt();
    };
    if (row(after) != row(before) - 1 || titles(scene.archiveLabelNeighbors()) != QStringList{"2", "1", "13"}) {
        qCritical() << "Vertical wrap lost the previous physical copy or the remembered neighboring track";
        return false;
    }
    scene.setArchiveGesture(true);
    if (scene.trySelectArchiveCell(2, 0)) {
        qCritical() << "Archive overview should use the full scene update";
        return false;
    }
    scene.sample(1.06);
    if (titles(scene.archiveLabelNeighbors()).contains("13")) {
        qCritical() << "Archive overview must release regular rack candidates";
        return false;
    }

    NativeScene reused(root);
    NativeScene rebuilt(root);
    if (!reused.ready() || !rebuilt.ready()) {
        qCritical() << "Could not load both archive scenes";
        return false;
    }
    const QJsonArray racks{rack(2, 1, 2, 0), rack(9, 10, 7, 3), rack(12, 20, 2, 1)};
    for (auto *engine : {&reused, &rebuilt}) {
        engine->resize(1280, 720);
        engine->setMode("archive");
        engine->setArchiveColumns(racks, 2, 0);
        engine->sample(1.);
    }
    struct Move { int position; int track; int offset; };
    double time = 1.;
    const auto compareRackSwitch = [&](Move move) {
        reused.setArchiveCommitOffset(move.offset, 0);
        rebuilt.setArchiveCommitOffset(move.offset, 0);
        if (!reused.trySelectArchiveCell(move.position, move.track)) {
            qCritical() << "A loaded rack switch should reuse the archive columns" << move.position;
            return false;
        }
        rebuilt.setArchiveColumns(racks, move.position, move.track);
        time += .04;
        const auto actual = reused.sample(time);
        const auto reference = rebuilt.sample(time);
        if (actual["view"] != reference["view"] || actual["actors"] != reference["actors"] ||
            actual["archiveOverview"] != reference["archiveOverview"] ||
            actual["stats"].toObject()["selectedCell"] != reference["stats"].toObject()["selectedCell"] ||
            reused.archiveLabelNeighbors() != rebuilt.archiveLabelNeighbors()) {
            qCritical() << "Reused archive rack lost the physical copy or selected track" << move.position;
            return false;
        }
        return true;
    };
    for (const Move move : {Move{9, 3, -7}, Move{12, 1, -3}, Move{2, 0, -1}, Move{12, 1, 1}}) {
        if (!compareRackSwitch(move)) {
            return false;
        }
    }
    for (auto *engine : {&reused, &rebuilt}) {
        engine->setArchiveOverviewPositions(QSet<int>{2, 9, 12}, 2);
        engine->setArchiveGesture(true);
    }
    for (int i = 0; i < 8; ++i) {
        time += .04;
        reused.sample(time);
        rebuilt.sample(time);
    }
    for (auto *engine : {&reused, &rebuilt}) {
        engine->setArchiveOverviewPositions(std::nullopt);
        engine->setArchiveGesture(false);
    }
    time += .04;
    const auto fading = reused.sample(time);
    rebuilt.sample(time);
    if (fading["archiveOverview"].toDouble() <= .01) {
        qCritical() << "Rack switch fixture did not run during the overview fade";
        return false;
    }
    return compareRackSwitch({2, 0, -1});
}

// Reproduce the original label() -> updateMusic() -> uploadMipped() pixel path independently.
QList<QImage> originalMips(Glyphs &glyphs, const QJsonObject &item) {
    auto image = glyphs.label(item).scaled(512, 220, Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
    image = image.convertToFormat(QImage::Format_RGBA8888_Premultiplied);
    QList<QImage> result{image};
    while (image.width() > 1 || image.height() > 1) {
        image = image.scaled(qMax(1, image.width() / 2), qMax(1, image.height() / 2),
                             Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
        result.append(image);
    }
    return result;
}

QList<QImage> awaitLabel(DiscLabelCache &cache, const QStringList &revision) {
    QElapsedTimer deadline;
    deadline.start();
    do {
        const auto levels = cache.lookup(revision);
        if (!levels.isEmpty()) {
            return levels;
        }
        QCoreApplication::processEvents();
        QThread::msleep(2);
    } while (deadline.elapsed() < 15000);
    return {};
}

bool samePixels(const QList<QImage> &actual, const QList<QImage> &expected, const char *stage,
                const QJsonObject &item) {
    if (actual.size() != expected.size()) {
        qCritical() << stage << item << "expected mip count" << expected.size() << "got" << actual.size();
        return false;
    }
    for (qsizetype i = 0; i < actual.size(); ++i) {
        if (actual.at(i) != expected.at(i)) {
            qCritical() << stage << item << "pixel mismatch at mip" << i << expected.at(i).size();
            return false;
        }
    }
    return true;
}
}

int main(int argc, char **argv) {
    QGuiApplication app(argc, argv);
    const QDir root(app.arguments().value(1));
    for (const auto *file : {"misans-glyphs.json", "RhineMiSans-bold.otf", "RhineMiSans-demibold.otf",
                             "RhineMiSans-regular.otf"}) {
        if (!root.exists(file)) {
            qCritical() << "Missing label test resource" << root.filePath(file);
            return 1;
        }
    }
    if (!checkArchiveTextReveal() || !checkArchiveCameraTail(root.absolutePath()) ||
        !checkColdRackLift(root.absolutePath()) || !checkArchiveLabelNeighbors(root.absolutePath()) ||
        !checkAdjacentArchiveRacks(root.absolutePath())) {
        return 1;
    }
    Glyphs glyphs(root.absolutePath());
    if (!checkArchiveTextureWorker(glyphs)) {
        return 1;
    }
    DiscLabelCache cache(glyphs);
    const QJsonObject latin{{"key", "song:42"}, {"id", "42"}, {"kind", "song"},
                            {"title", "A | B"}, {"artist", "C"}};
    auto chinese = latin;
    chinese["title"] = QStringLiteral("流浪地球");
    chinese["artist"] = QStringLiteral("交响乐团");
    auto longTitle = chinese;
    longTitle["title"] = QStringLiteral("唱片与乐队 / LIVE ").repeated(10);
    auto empty = latin;
    empty["title"] = "";
    empty["artist"] = "";
    auto missingTitle = empty;
    missingTitle.remove("title");
    auto splitA = latin;
    splitA["title"] = "A|B";
    auto splitB = latin;
    splitB["title"] = "A";
    splitB["artist"] = "B|C";
    if (DiscLabelCache::revision(splitA) == DiscLabelCache::revision(splitB)) {
        qCritical() << "Distinct printed fields collapsed into one revision";
        return 1;
    }
    for (const auto &item : {latin, chinese, longTitle, empty, missingTitle, splitA, splitB}) {
        const auto expected = originalMips(glyphs, item);
        if (!samePixels(DiscLabelCache::buildMips(glyphs, item), expected, "synchronous", item)) {
            return 1;
        }
        cache.prefetch({item});
        if (!samePixels(awaitLabel(cache, DiscLabelCache::revision(item)), expected, "prefetch", item)) {
            return 1;
        }
    }

    // Issue two previously unseen revisions of the same track without waiting between them.
    auto stale = longTitle;
    stale["id"] = "73";
    auto latest = chinese;
    latest["id"] = "73";
    cache.prefetch({stale});
    cache.prefetch({latest});
    if (!samePixels(awaitLabel(cache, DiscLabelCache::revision(latest)), originalMips(glyphs, latest),
                    "replaced demand", latest)) {
        return 1;
    }
    // Revisit the old revision. A retained entry or a new build must yield its own pixels.
    cache.prefetch({stale});
    if (!samePixels(awaitLabel(cache, DiscLabelCache::revision(stale)), originalMips(glyphs, stale),
                    "revisited demand", stale)) {
        return 1;
    }

    // The font owner and cache may both disappear immediately after starting a cold request.
    {
        Glyphs sessionGlyphs(root.absolutePath());
        DiscLabelCache sessionCache(sessionGlyphs);
        sessionCache.prefetch({longTitle, chinese, latin});
    }
    return 0;
}
