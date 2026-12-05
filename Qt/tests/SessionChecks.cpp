#include "NativeApplication.h"
#include "AppStorage.h"
#include "MusicData.h"
#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QGuiApplication>
#include <QMediaDevices>
#include <QElapsedTimer>
#include <QFile>
#include <QJsonDocument>
#include <QTemporaryDir>
#include <QThread>
#include <algorithm>
#include <cstdio>

namespace {
bool waitFor(const std::function<bool()> &ready) {
    QElapsedTimer timer;
    timer.start();
    while (!ready() && timer.elapsed() < 5000) {
        QCoreApplication::processEvents();
        QThread::msleep(1);
    }
    return ready();
}
bool check(bool value, const char *message) {
    if (!value) {
        std::fprintf(stderr, "Session regression: %s\n", message);
    }
    return value;
}

bool checkSpineColorCache(Host &host) {
    const auto path = AppStorage::dataDirectory() + "/spine-fixture.png";
    QImage blue(16, 16, QImage::Format_RGBA8888);
    blue.fill(Qt::blue);
    if (!blue.save(path)) {
        return false;
    }
    const auto url = QUrl::fromLocalFile(path).toString();
    const auto loadColor = [&host, &url](bool cacheOnly = false) {
        auto result = std::make_shared<std::optional<QColor>>();
        const auto accept = [result](QColor color) { *result = color; };
        if (cacheOnly) {
            host.lookupArchiveSpineColor(url, accept);
        } else {
            host.loadArchiveSpineColor(url, accept);
        }
        waitFor([&] { return result->has_value(); });
        return result->value_or(QColor{});
    };
    const auto initial = loadColor();
    if (!initial.isValid() || initial.blue() <= initial.red()) {
        return false;
    }
    const QDir thumbnails(AppStorage::cacheDirectory() + "/covers/thumbnails/128");
    const auto entries = thumbnails.entryList(QDir::Files);
    if (entries.size() != 1) {
        return false;
    }
    const auto cachedPath = thumbnails.filePath(entries.first());
    QFile record(cachedPath);
    if (!record.open(QIODevice::ReadWrite)) {
        return false;
    }
    const QByteArray header("RHINE-THUMB-1:");
    const QColor stored("#a06042");
    if (record.read(header.size() + 7) != header + initial.name().toLatin1() ||
        !record.seek(header.size()) || record.write(stored.name().toLatin1()) != 7 ||
        record.write("!", 1) != 1 || !record.resize(header.size() + 8)) {
        return false;
    }
    record.close();
    host.trimMemory({});
    // 图片载荷不能解码，纯色号查询仍应读取缓存头。
    if (loadColor(true) != stored || !blue.save(cachedPath, "PNG")) {
        return false;
    }
    // 模拟旧版本单独缓存的图片，验证它可读且只补写一次色号。
    host.trimMemory({});
    const auto migrated = loadColor(true);
    if (migrated != initial || !record.open(QIODevice::ReadOnly) ||
        record.read(header.size() + 7) != header + initial.name().toLatin1()) {
        return false;
    }
    record.close();
    host.clearNetworkImages();
    return !QFile::exists(cachedPath);
}

bool checkLargeLocalAlbum(const QString &root, const QJsonObject &content) {
    if (!PlatformFeatures::LocalMusic) {
        return true;
    }
    Host host(root, true);
    MusicLibrary music(&host, content);
    music.provider = "local";
    const auto storage = AppStorage::dataDirectory() + "/large-local-album";
    QJsonArray songs;
    QJsonArray partialSongs;
    QJsonArray ids;
    for (int index = 1; index <= 602; ++index) {
        const auto id = QString::number(index);
        auto song = MusicData::item("song", id, id, {}, "local");
        song["albumID"] = "large-album";
        song["album"] = "Large album";
        songs.append(song);
        ids.append(id);
        if (index <= 600) {
            partialSongs.append(song);
        }
    }
    QFile file(storage + "/index.json");
    if (!QDir().mkpath(storage) || !file.open(QIODevice::WriteOnly)) {
        return false;
    }
    const auto index = QJsonDocument(QJsonObject{{"version", 1}, {"songs", songs}}).toJson();
    if (file.write(index) != index.size()) {
        return false;
    }
    file.close();
    music.local = std::make_unique<LocalMusicLibrary>(storage, false);
    const auto album = music.local->collections("album").first().toObject();
    auto session = music.sessionState();
    session["selectedLane"] = 0;
    session["selectedPhysical"] = -1;
    auto sources = session["sources"].toArray();
    sources[3] = QJsonObject{{"items", QJsonArray{album}}};
    session["sources"] = sources;
    session["archiveCollections"] = QJsonObject{
        {"local:album:large-album", QJsonObject{{"fetchedMs", QDateTime::currentMSecsSinceEpoch()},
                                               {"trackCount", 602}, {"songs", partialSongs}, {"ids", ids}}}};
    if (!music.restoreSessionState(session)) {
        qCritical() << "Large local album fixture rejected its session state";
        return false;
    }
    music.setDesktopArchiveEnabled(true);
    for (const auto &column : music.archiveColumns()) {
        if (column.key == "local:album:large-album") {
            music.archiveSelectColumnAtPosition(column.position);
            break;
        }
    }
    const auto loadedCount = music.directory ? music.directory->songs.size() : 0;
    const bool selected = music.archiveSelectTrack(600, false);
    const auto selectedId = music.current["id"].toString();
    const bool truncatedAlbumSaved =
        music.sessionState()["archiveCollections"].toObject().contains("local:album:large-album");
    const bool complete = loadedCount == 602 && selected && selectedId == "601" && !truncatedAlbumSaved;
    if (!complete) {
        qCritical() << "Large local album fixture state" << loadedCount << selected << selectedId
                    << truncatedAlbumSaved;
    }
    return complete;
}
}

bool runNativeSessionChecks(const QString &root, const QString &audioURL) {
    QTemporaryDir storage;
    bool ok = check(AppStorage::initializePortable(storage.path()).isEmpty(), "isolated storage");
    Host host(root, true);
    ok &= check(checkSpineColorCache(host), "spine color follows thumbnail storage, migration and eviction");
    Glyphs glyphs(root);
    NativeScene scene(root);
    const auto content = QJsonDocument::fromJson(host.read("slots.json").toUtf8()).object();
    // 实际写入配置和 session.json，再重建应用对象，覆盖开关关闭 -> 开启 -> 重启的路径。
    {
        Host startupHost(root, true);
        startupHost.offline = false;
        startupHost.fixture = [](QString, QJsonObject) {
            return QJsonObject{{"body", QJsonObject{{"code", 200}}}};
        };
        {
            // 桌面播放服务会在首个界面建立之前保存默认音量。
            startupHost.setPreference("volume", "0.7");
            NativeScene firstScene(root);
            NativeApplication first(&startupHost, &glyphs, &firstScene, content);
            first.initialize();
            ok &= check(firstScene.mode() == "boot" && startupHost.preference("startup-animation") == "off",
                        "first launch shows initialization once by default");
            first.hud.action("skip");
            first.music.keyword = "startup-session";
            first.hud.openModal("settings");
            first.hud.action("startup-animation");
            first.saveSession();
        }
        for (const bool enabled : {true, false, true}) {
            NativeScene restartedScene(root);
            NativeApplication restarted(&startupHost, &glyphs, &restartedScene, content);
            restarted.initialize();
            ok &= check(restarted.hud.startupAnimation == enabled &&
                            restartedScene.mode() == (enabled ? "boot" : "archive") &&
                            restarted.music.keyword == "startup-session",
                        "startup preference wins over restored view while preserving browsing state");
            ok &= check(enabled ? restarted.hud.modal.isEmpty() : restarted.hud.modal == "settings",
                        "restored settings never cover initialization");
            restarted.hud.action("skip");
            restarted.hud.openModal("settings");
            restarted.hud.action("startup-animation");
            restarted.saveSession();
        }
        QFile::remove(AppStorage::dataDirectory() + "/session.json");
        AppStorage::settings().clear();
    }
    if (PlatformFeatures::LocalMusic) {
        Host startupHost(root, true);
        startupHost.offline = false;
        startupHost.setPreference("provider", "local");
        NativeScene savedScene(root);
        NativeApplication savedApp(&startupHost, &glyphs, &savedScene, content);
        const auto first = MusicData::item("song", "archive-first", "首张唱片", {}, "local");
        auto playing = MusicData::item("song", "archive-playing", "上次播放", {}, "local");
        playing["url"] = audioURL;
        const QJsonArray queue{first, playing};
        savedApp.music.current = first;
        savedApp.music.player.current = playing;
        savedApp.music.player.queue.restore(queue, 1, false);
        for (const bool inLibrary : {true, false}) {
            // 同一首曲目先从已载入的歌单恢复，再覆盖仅在播放队列中的情况。
            savedApp.music.lists[1] = inLibrary ? queue : QJsonArray{first};
            savedApp.saveSession();
            startupHost.setPreference("startup-animation", inLibrary ? "off" : "on");
            NativeScene restartedScene(root);
            NativeApplication restarted(&startupHost, &glyphs, &restartedScene, content);
            restarted.initialize();
            if (!inLibrary) {
                ok &= check(restartedScene.mode() == "boot", "playback selection preserves startup animation");
                restarted.hud.action("skip");
            }
            const auto columns = restarted.music.archiveColumns();
            const auto active = std::find_if(columns.cbegin(), columns.cend(), [&restarted](const auto &column) {
                return column.position == restarted.music.archiveColumnPosition();
            });
            ok &= check(restarted.music.current["id"] == playing["id"] &&
                            restarted.music.player.current["id"] == playing["id"] &&
                            restarted.music.player.queue.items() == queue &&
                            restarted.music.archiveTrackIndex() == 1 &&
                            active != columns.cend() &&
                            active->key == (inLibrary ? "archive:source:1" : "playback:queue") &&
                            !startupHost.mediaState()["requested"].toBool(),
                        "desktop startup selects the paused track at its archive or queue position");
            restarted.music.player.stop();
        }
        QFile::remove(AppStorage::dataDirectory() + "/session.json");
        AppStorage::settings().clear();
    }
    NativeApplication original(&host, &glyphs, &scene, content);
    auto &music = original.music;
    // 搜索列走会话恢复，收藏列可能由当前平台从独立存储重建。
    music.selectedLane = 0;
    music.selectedPhysical = music.physicalSlots[0].value(3);
    scene.select(music.selectedPhysical);
    scene.setMode("detail");
    scene.sample(1);
    music.keyword = "恢复检索";
    music.searchCursor = 235;
    music.groupName = "测试分组";
    music.groupLane = 0;
    music.groupIndices = {3, 140, 234};
    music.offsets[0] = 136;
    music.rowMemory[0] = 3;
    for (int i = 0; i < 235; ++i) {
        auto song = MusicData::item("song", QString::number(i), "歌曲 " + QString::number(i));
        music.lists[0].append(song);
    }
    music.totals[0] = 500;
    music.hasMore[0] = true;
    music.directory = std::make_shared<MusicDirectory>();
    music.directory->item = MusicData::item("playlist", "parent", "父目录");
    auto folder = std::make_shared<MusicDirectory>();
    folder->parent = music.directory;
    folder->item = MusicData::item("album", "child", "子目录");
    folder->songs = music.lists[0];
    for (int i = 0; i < 500; ++i) {
        folder->ids.append(QString::number(i));
    }
    folder->cursor = 235;
    folder->index = 234;
    folder->anchor = 3;
    folder->parentPhysical = music.selectedPhysical;
    folder->parentLane = 0;
    music.directory = folder;
    music.current = folder->songs[234].toObject();
    music.playContext = folder->songs;
    music.wantsSongDetails = true;
    original.hud.openModal("saved");
    original.hud.query = "过滤";
    original.hud.listOffset = 100;
    original.hud.trackOffset = 220;
    original.hud.tab = "history";
    original.hud.trackListMode = true;
    original.hud.lyricsMode = true;
    // 离线运行不能覆盖保存的会话；正式保存走同一个原子写入入口。
    original.saveSession();
    ok &= check(!QFile::exists(AppStorage::dataDirectory() + "/session.json"), "offline isolation");
    host.offline = false;
    original.saveSession();
    host.offline = true;
    QFile file(AppStorage::dataDirectory() + "/session.json");
    ok &= check(file.open(QIODevice::ReadOnly), "session file saved");
    const auto saved = QJsonDocument::fromJson(file.readAll()).object();
    file.close();
    Host restoredHost(root, true);
    NativeScene restoredScene(root);
    NativeApplication restored(&restoredHost, &glyphs, &restoredScene, content);
    ok &= check(restored.restoreSessionState(saved), "disk round trip");
    ok &= check(restored.music.keyword == music.keyword && restored.music.offsets[0] == 136 &&
                    restored.music.rowMemory[0] == 3 && restored.music.lists[0].size() == 235 &&
                    restored.music.totals[0] == 500 && restored.music.hasMore[0] &&
                    restored.music.groupIndices == music.groupIndices && restored.music.searchCursor == 235,
                "library columns, grouping and pagination restored");
    ok &= check(restored.music.directory && restored.music.directory->parent &&
                    restored.music.directory->index == 234 && restored.music.directory->cursor == 235 &&
                    restored.music.directory->ids.size() == 500 && restored.music.current == music.current,
                "nested directory and logical selection beyond 100 restored");
    ok &= check(restored.hud.lyricsMode, "lyrics view restored before selection validation");
    restored.step(2, 1920);
    ok &= check(restored.music.current == music.current && restored.music.directory->index == 234 &&
                    restoredScene.selection() == music.selectedPhysical,
                "first UI frame keeps restored selection");
    const bool libraryViewRestored = restored.hud.modal == "saved" && restored.hud.query == "过滤" &&
                                     restored.hud.tab == "history" && restored.hud.trackListMode &&
                                     restored.hud.lyricsMode;
    if (!libraryViewRestored) {
        const auto modal = restored.hud.modal.toUtf8();
        const auto query = restored.hud.query.toUtf8();
        const auto tab = restored.hud.tab.toUtf8();
        std::fprintf(stderr, "Session regression state: modal=%s query=%s tab=%s trackList=%d lyrics=%d\n",
                     modal.constData(), query.constData(), tab.constData(), int(restored.hud.trackListMode),
                     int(restored.hud.lyricsMode));
    }
    ok &= check(libraryViewRestored,
                "library panel restored while lyrics mode remains available behind modal");
    auto invalid = saved;
    auto invalidLibrary = invalid["library"].toObject();
    invalidLibrary["provider"] = "beta";
    invalid["library"] = invalidLibrary;
    ok &= check(!restored.restoreSessionState(invalid), "provider isolation");

    // 用同一账号会话恢复歌单列表和已缓存的曲目页，且保留待分页的原始 ID。
    NativeScene archiveScene(root);
    NativeApplication archived(&restoredHost, &glyphs, &archiveScene, content);
    auto libraryState = archived.music.sessionState();
    auto sources = libraryState["sources"].toArray();
    const auto provider = archived.music.provider;
    auto playlist = MusicData::item("playlist", "spine-cache", "封条缓存歌单", {}, provider);
    const auto song = MusicData::item("song", "cached-track", "已缓存", {}, provider);
    if (archived.music.isSiren() && archived.music.collections) {
        // 塞壬恢复时从本地收藏文件重建歌单列表，夹具也走同一入口。
        auto &collections = *archived.music.collections;
        const auto created = collections.createPlaylist(playlist["title"].toString());
        const auto id = created["id"].toString();
        ok &= check(collections.addTrack(id, "uncached-track") && collections.addTrack(id, "cached-track"),
                    "local playlist fixture created");
        playlist = collections.playlist(id);
    }
    playlist["trackCount"] = 2;
    const auto lane = archived.music.sourceOrder().contains(2) && archived.music.laneVisible(2) ? 2 : 1;
    sources[lane] = QJsonObject{{"items", QJsonArray{playlist}}, {"total", 1}};
    auto album = MusicData::item("album", "album-cache", "封条缓存专辑", {}, provider);
    album["trackCount"] = 2;
    auto legacyAlbum = album;
    legacyAlbum["id"] = "album-legacy";
    legacyAlbum["key"] = provider + ":album:album-legacy";
    auto pendingAlbum = album;
    pendingAlbum["id"] = "album-pending";
    pendingAlbum["key"] = provider + ":album:album-pending";
    sources[4] = QJsonObject{{"items", QJsonArray{album, legacyAlbum, pendingAlbum}}, {"total", 3}};
    libraryState["sources"] = sources;
    const auto playlistKey = playlist["key"].toString();
    const auto albumKey = album["key"].toString();
    const auto legacyKey = legacyAlbum["key"].toString();
    const QJsonObject snapshot{{"fetchedMs", QDateTime::currentMSecsSinceEpoch()},
                               {"trackCount", 2},
                               {"songs", QJsonArray{song}},
                               {"ids", QJsonArray{song["id"], "uncached-track"}}};
    auto albumDetail = album;
    albumDetail["description"] = "Cached album description";
    albumDetail["date"] = "2020-01-02";
    auto albumSnapshot = snapshot;
    albumSnapshot["detail"] = albumDetail;
    libraryState.remove("archiveCollections");
    libraryState["archivePlaylists"] = QJsonObject{{playlistKey, snapshot}, {albumKey, albumSnapshot},
                                                    {legacyKey, snapshot}};
    ok &= check(archived.music.restoreSessionState(libraryState), "same-account archive session restored");
    archived.music.setDesktopArchiveEnabled(true);
    const auto cachedCollections = archived.music.sessionState()["archiveCollections"].toObject();
    const auto cachedPlaylist = cachedCollections.value(playlistKey).toObject();
    ok &= check(cachedPlaylist["songs"].toArray() == QJsonArray{song} &&
                    cachedPlaylist["ids"].toArray().size() == 2,
                "archive session reuses cached songs and preserves continuation IDs");
    ok &= check(cachedCollections.value(albumKey).toObject() == albumSnapshot,
                "album details, songs and pagination restore directly from session cache");
    if (!archived.music.isLocal()) {
        auto legacyDetail = legacyAlbum;
        legacyDetail["description"] = "Recovered legacy album description";
        const auto selectColumn = [&archived](const QString &key) {
            for (const auto &column : archived.music.archiveColumns()) {
                if (column.key == key) {
                    return archived.music.archiveSelectColumnAtPosition(column.position);
                }
            }
            return false;
        };
        restoredHost.fixture = [legacyDetail, pendingAlbum, song](QString route, QJsonObject params) {
            const auto id = params["args"].toArray().at(0).toObject()["id"].toString();
            if (route.endsWith("/detail") && id == legacyDetail["id"].toString()) {
                return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", QJsonArray{legacyDetail}}}}};
            }
            if (route.endsWith("/detail") && id == pendingAlbum["id"].toString()) {
                return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", QJsonArray{
                    pendingAlbum, QJsonArray{song}, QJsonArray{song["id"]}}}}}};
            }
            return QJsonObject{{"body", QJsonObject{{"code", 404}}}};
        };
        ok &= check(selectColumn(legacyKey), "legacy album selected");
        archived.music.showDirectoryInfo();
        ok &= check(waitFor([&] { return archived.music.current["description"] == legacyDetail["description"]; }) &&
                        archived.music.tracks == QJsonArray{song} && archived.music.trackIDs.size() == 2,
                    "legacy details refill without replacing cached tracks or pagination");
        archived.music.returnToDirectory();
        ok &= check(selectColumn(pendingAlbum["key"].toString()), "pending album requested");
        archived.music.clearCaches([](QJsonArray) {});
        ok &= check(waitFor([&] { return archived.music.directory && archived.music.directory->songs.size() == 1; }) &&
                        archived.music.sessionState()["archiveCollections"].toObject().isEmpty(),
                    "a pre-clear response can update the screen but cannot restore the session cache");
        restoredHost.fixture = {};
    }
    ok &= check(checkLargeLocalAlbum(root, content), "partial local album restores all tracks from index");

    // 核对暂停会话的定位、队列和独立浏览状态。
    Host playbackHost(root, true);
    playbackHost.setProvider("local");
    MusicApi playbackApi(&playbackHost);
    playbackApi.provider = "local";
    MusicPlayer player(&playbackHost, &playbackApi);
    player.volume(0);
    auto track = MusicData::item("song", "resume", "恢复播放", {}, "local");
    track["url"] = audioURL;
    auto nextTrack = MusicData::item("song", "next", "下一首", {}, "local");
    nextTrack["url"] = audioURL;
    QJsonObject playback{{"current", track}, {"queue", QJsonArray{track, nextTrack}},
                         {"index", 99},      {"mode", "shuffle"},
                         {"position", 2500}, {"requested", false}};
    QJsonObject pausedLoading;
    const auto observePaused = QObject::connect(&player, &MusicPlayer::loadingChanged, &playbackHost, [&] {
        if (player.loading) {
            pausedLoading = player.playbackSnapshot();
        }
    });
    player.restoreSessionState(playback);
    QObject::disconnect(observePaused);
    ok &= check(pausedLoading["loading"].toBool() && pausedLoading["preparingPlayback"].isBool() &&
                    !pausedLoading["preparingPlayback"].toBool(),
                "loading a paused session does not imply playback intent");
    // 设备可用性不能只采样一次：macOS runner 上 CoreAudio 会在恢复播放的瞬间短暂报
    // "无默认输出"，随后又回来。判定时重新采样，避免把设备抖动误报成播放回归。
    const auto audioOutputPresent = [] {
        return QGuiApplication::platformName() != QLatin1String("offscreen") &&
               !QMediaDevices::defaultAudioOutput().isNull();
    };
    ok &= check(waitFor([&] {
                    if (!audioOutputPresent()) {
                        return !player.loading;
                    }
                    return !player.loading && playbackHost.mediaState()["seekable"].toBool() &&
                           playbackHost.mediaState()["position"].toLongLong() >= 2400;
                }),
                "paused audio loads and seeks");
    ok &= check(!playbackHost.mediaState()["requested"].toBool() &&
                    !playbackHost.mediaState()["playing"].toBool() && !player.failed &&
                    player.queue.index() == 0 && player.queue.size() == 2 && player.mode == "shuffle" &&
                    restored.music.current == music.current,
                "paused intent, queue and browsing independent of playing song");
    // 在播放请求交给后端前检查恢复状态，输出设备与时钟由音频回归单独覆盖。
    playback["requested"] = true;
    QJsonObject pendingResume;
    bool preparingPlayback = false;
    const auto observeResume = QObject::connect(&player, &MusicPlayer::changed, &playbackHost, [&] {
        if (player.loading && pendingResume.isEmpty()) {
            pendingResume = player.sessionState();
            preparingPlayback = player.playbackSnapshot()["preparingPlayback"].toBool();
        }
    });
    player.restoreSessionState(playback);
    QObject::disconnect(observeResume);
    ok &= check(preparingPlayback && pendingResume["requested"].toBool() &&
                    pendingResume["position"].toInteger() == playback["position"].toInteger(),
                "playing session retains saved position and playback intent");
    if (!audioOutputPresent()) {
        std::fprintf(stderr, "SKIP: no audio output; retained session position and intent were verified\n");
    }
    player.stop();
    std::fprintf(stderr, "Session regression: %s\n", ok ? "passed" : "FAILED");
    return ok;
}
