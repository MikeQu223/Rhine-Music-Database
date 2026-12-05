#include "DiscLabelCache.h"
#include "Glyphs.h"
#include "NativeScene.h"
#include <QDebug>
#include <QDir>
#include <QElapsedTimer>
#include <QGuiApplication>
#include <QJsonObject>
#include <QThread>

namespace {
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
    if (!checkArchiveLabelNeighbors(root.absolutePath())) {
        return 1;
    }
    Glyphs glyphs(root.absolutePath());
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
