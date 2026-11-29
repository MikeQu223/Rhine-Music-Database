#include "MusicLibrary.h"
#include "MusicData.h"
#include "MusicDiscover.h"
#include "ProviderRegistry.h"
#include <QCoreApplication>
#include <QDataStream>
#include <QElapsedTimer>
#include <QFile>
#include <QGuiApplication>
#include <QJsonDocument>
#include <QMediaDevices>
#include <QThread>
#include <QTemporaryDir>
#include <QUrl>
#include <QDebug>

/**
 * 音乐库核心功能测试
 *
 * 验证关键音乐功能：播放、切换、状态管理、登录/登出。
 * 移除了冗余的边缘案例和复杂的异步状态测试。
 */

namespace {
bool waitFor(const std::function<bool()> &ready, int timeout = 3000) {
    QElapsedTimer elapsed;
    elapsed.start();
    while (!ready() && elapsed.elapsed() < timeout) {
        QCoreApplication::processEvents();
        QThread::msleep(1);
    }
    return ready();
}

bool audioPlaybackAvailable() {
    return QGuiApplication::platformName() != QLatin1String("offscreen") &&
           !QMediaDevices::defaultAudioOutput().isNull();
}

QString testProvider = "alpha";

QJsonObject song(QString id, QString title = "测试歌曲") {
    auto value = MusicData::item("song", id, title, "测试歌手");
    value["provider"] = testProvider;
    value["albumID"] = "7";
    value["album"] = "测试专辑";
    value["duration"] = 180000;
    value["cover"] = "https://music.126.net/fixture.jpg";
    return value;
}

QJsonObject lyrics() {
    return {{"version", 1},
            {"timing", "line"},
            {"offsetMs", 0},
            {"plainText", "第一句\n第二句"},
            {"lines", QJsonArray{QJsonObject{{"startMs", 1000}, {"text", "第一句"}},
                                 QJsonObject{{"startMs", 3000}, {"text", "第二句"}}}}};
}

// 创建测试用的静音音频文件
QString createTestAudio(QTemporaryDir &dir) {
    QFile audio(dir.filePath("test-silent.wav"));
    if (!audio.open(QIODevice::WriteOnly)) {
        return QString();
    }
    QDataStream wav(&audio);
    wav.setByteOrder(QDataStream::LittleEndian);
    // 自动过渡只在当前曲目长于 8 秒时准备；测试夹具必须覆盖这条门槛。
    constexpr quint32 bytes = 8000 * 2 * 12;
    wav.writeRawData("RIFF", 4);
    wav << quint32(36 + bytes);
    wav.writeRawData("WAVEfmt ", 8);
    wav << quint32(16) << quint16(1) << quint16(1) << quint32(8000) << quint32(16000) << quint16(2)
        << quint16(16);
    wav.writeRawData("data", 4);
    wav << bytes;
    wav.writeRawData(QByteArray(bytes, '\0').constData(), bytes);
    audio.close();
    return QUrl::fromLocalFile(audio.fileName()).toString();
}

/** 验证歌手分页按原始数量推进，并在恢复会话后继续读取。 */
bool checkArtistSongPages(const QString &root) {
    Host host(root, true);
    MusicLibrary music(&host, {});
    music.provider = "siren";
    music.api.provider = "siren";
    host.setProvider("siren");
    music.directory = std::make_shared<MusicDirectory>();
    music.directory->item = MusicData::item("artist", "artist-1", "测试歌手", {}, "siren");
    music.directory->artistSongsPaged = true;
    music.directory->artistSongsMore = true;
    music.directoryInfo = true;
    QList<int> offsets;
    host.fixture = [&](QString route, QJsonObject parameters) {
        if (!route.endsWith("/trackPage")) {
            return QJsonObject{{"body", QJsonObject{{"code", 200}}}};
        }
        const auto offset = parameters["args"].toArray().at(1).toInt();
        offsets.append(offset);
        const auto items = offset == 0 ? QJsonArray{song("1"), song("1")} : QJsonArray{song("2")};
        const auto page = QJsonObject{{"items", items},
                                      {"rawCount", offset == 0 ? 2 : 1},
                                      {"more", offset == 0},
                                      {"total", 3}};
        return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", page}}}};
    };
    music.loadDirectoryPage();
    if (!waitFor([&] { return !music.directoryLoading; }) || music.directory->songs.size() != 1 ||
        music.directory->artistSongCursor != 2 || !music.directory->artistSongsMore) {
        qCritical() << "Artist first page did not preserve raw pagination";
        return false;
    }
    const auto saved = music.sessionState();
    if (!music.restoreSessionState(saved) || !music.directory->artistSongsMore ||
        music.directory->artistSongCursor != 2) {
        qCritical() << "Artist pagination did not survive session restore";
        return false;
    }
    music.loadDirectoryPage();
    if (!waitFor([&] { return !music.directoryLoading; }) || offsets != QList<int>{0, 2} ||
        music.directory->songs.size() != 2 || music.directory->artistSongsMore) {
        qCritical() << "Artist second page did not complete";
        return false;
    }
    return true;
}

/** 固定响应覆盖首次读取、切歌、写入失败、重复点击及退出账号的过期回包。 */
bool checkPlaybackLikes(const QString &root, const QString &provider) {
    Host host(root, true);
    MusicLibrary music(&host, {});
    music.provider = provider;
    music.api.provider = provider;
    host.setProvider(provider);
    music.uid = "42";
    int reads = 0;
    int writes = 0;
    bool fail = false;
    host.fixture = [&](QString route, QJsonObject) {
        if (route.endsWith("/likedIDs")) {
            ++reads;
            return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", QJsonArray{"1"}}}}};
        }
        if (route.endsWith("/mutate")) {
            ++writes;
            return QJsonObject{{"body", QJsonObject{{"code", fail ? 500 : 200}}}};
        }
        return QJsonObject{{"body", QJsonObject{{"code", 200}}}};
    };
    music.player.current = song("1");
    music.player.changed();
    music.player.current = song("2");
    music.player.changed();
    if (!waitFor([&] { return music.songLiked(song("2")).has_value(); }) || reads != 1 ||
        !music.songLiked(song("1")).value_or(false) || music.songLiked(song("2")).value_or(true)) {
        qCritical() << "Playback likes failed initial lookup or track switch";
        return false;
    }
    music.like(music.player.current);
    music.like(music.player.current);
    music.player.current = song("1");
    music.player.changed();
    if (!waitFor([&] { return !music.writeLoading; }) || writes != 1 ||
        !music.songLiked(song("2")).value_or(false)) {
        qCritical() << "Playback like write changed the wrong track or accepted duplicate click";
        return false;
    }
    fail = true;
    music.like(song("2"));
    if (!waitFor([&] { return !music.writeLoading; }) || !music.songLiked(song("2")).value_or(false)) {
        qCritical() << "Failed unlike changed the confirmed heart";
        return false;
    }
    fail = false;
    music.like(song("1"));
    music.logout();
    if (!waitFor([&] { return writes == 3; }) || !music.lists[1].isEmpty() ||
        music.songLiked(song("1")).has_value()) {
        qCritical() << "Old account like response contaminated logged-out state";
        return false;
    }
    return true;
}

/** 收藏状态按当前播放曲目隔离，写入结果优先于写入前的状态读取。 */
bool checkSubscriptionPlaybackLikes(const QString &root, const QString &provider) {
    Host host(root, true);
    MusicLibrary music(&host, {});
    music.provider = provider;
    music.api.provider = provider;
    host.setProvider(provider);
    music.uid = "42";
    const auto first = MusicData::item("song", "1", "歌曲一", "歌手", provider);
    const auto second = MusicData::item("song", "2", "歌曲二", "歌手", provider);
    host.fixture = [&](QString route, QJsonObject parameters) {
        QJsonValue value;
        if (route.endsWith("/likedState")) {
            const auto id = parameters["args"].toArray().at(0).toArray().at(0).toString();
            value = QJsonObject{{id, id == "1" ? "subscribed" : "not-subscribed"}};
        } else if (route.endsWith("/subscriptionStatus")) {
            value = parameters["args"].toArray().at(1) == "1" ? "subscribed" : "not-subscribed";
        } else if (route.endsWith("/mutate")) {
            value = QJsonObject{{"liked", true}};
        }
        return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", value}}}};
    };
    music.player.current = first;
    music.player.changed();
    music.player.current = second;
    music.player.changed();
    if (!waitFor([&] { return music.songLiked(second).has_value(); }) ||
        music.songLiked(second).value_or(true)) {
        qCritical() << "Stale track response replaced current heart";
        return false;
    }
    music.subscriptionStates.clear();
    music.player.current = first;
    music.player.changed();
    music.player.current = second;
    music.player.changed();
    music.like(second);
    if (!waitFor([&] { return !music.writeLoading; }) || !music.songLiked(second).value_or(false)) {
        qCritical() << "Stale status read replaced successful like";
        return false;
    }
    return true;
}

/** 验证第三方平台打开歌单时绕过缓存刷新，以及资源库首页个人列表停留 2 秒后再刷新的逻辑。 */
bool checkThirdPartyRefreshLogic(const QString &root, const QString &providerId) {
    QFile file(root + "/slots.json");
    if (!file.open(QIODevice::ReadOnly)) {
        return false;
    }
    const auto slotsContent = QJsonDocument::fromJson(file.readAll()).object();
    Host host(root, true);
    MusicLibrary library(&host, slotsContent);
    library.switchProvider(providerId);
    library.uid = "42";

    if (library.personalRefreshDelayMs != 2000) {
        qCritical() << "Default personal dwell refresh delay should be 2000ms";
        return false;
    }
    library.personalRefreshDelayMs = 80;

    int detailHits = 0;
    int likedHits = 0;
    int playlistHits = 0;
    int albumHits = 0;
    bool leakedBypassFlag = false;
    int detailVersion = 1;
    int likedVersion = 1;
    int playlistVersion = 1;
    int albumVersion = 1;
    const bool supportsLikedAlbums =
        ProviderRegistry::instance().capability(providerId, "likedAlbums", false);

    host.fixture = [&](QString route, QJsonObject parameters) {
        if (parameters.contains("_bypassCache")) {
            leakedBypassFlag = true;
        }
        const auto args = parameters.value("args").toArray();
        QJsonValue value;
        if (route.endsWith("/detail")) {
            ++detailHits;
            auto playlist = MusicData::item("playlist", "liked-pl", "我喜欢的音乐", "本地账号", providerId);
            playlist["special"] = true;
            const QJsonArray songs =
                detailVersion == 1 ? QJsonArray{song("1", "旧歌曲")}
                                   : QJsonArray{song("1", "旧歌曲"), song("2", "新加入歌曲")};
            const QJsonArray ids = detailVersion == 1 ? QJsonArray{"1"} : QJsonArray{"1", "2"};
            playlist["trackCount"] = int(ids.size());
            value = QJsonArray{playlist, songs, ids};
        } else if (route.endsWith("/likedIDs")) {
            ++likedHits;
            if (likedVersion == 1) {
                value = QJsonArray{"1"};
            } else if (likedVersion == 2) {
                // 在顶部插入新歌，验证选中槽位与 current 按稳定 key 同步重映射。
                value = QJsonArray{"0", "1"};
            } else {
                value = QJsonArray{"00", "0", "1"};
            }
        } else if (route.endsWith("/likedSongs")) {
            ++likedHits;
            QJsonArray items;
            if (likedVersion == 1) {
                items = QJsonArray{song("1", "旧喜欢")};
            } else if (likedVersion == 2) {
                items = QJsonArray{song("0", "顶部新喜欢"), song("1", "旧喜欢")};
            } else {
                items = QJsonArray{song("00", "最新喜欢"), song("0", "顶部新喜欢"), song("1", "旧喜欢")};
            }
            value = QJsonObject{{"items", items},
                                {"rawCount", int(items.size())},
                                {"total", int(items.size())},
                                {"more", false}};
        } else if (route.endsWith("/songs")) {
            QJsonArray songs;
            for (const auto &id : args.at(0).toArray()) {
                songs.append(song(id.toString(), id == "2" ? "新歌曲" : "歌曲 " + id.toString()));
            }
            value = songs;
        } else if (route.endsWith("/userPlaylists")) {
            ++playlistHits;
            auto owned0 = MusicData::item("playlist", "pl-0", "顶部新歌单", "本地账号", providerId);
            owned0["creatorID"] = "42";
            auto owned1 = MusicData::item("playlist", "pl-1", "我的歌单 1", "本地账号", providerId);
            owned1["creatorID"] = "42";
            QJsonArray items;
            if (playlistVersion == 1) {
                items = QJsonArray{owned1};
            } else if (playlistVersion == 2) {
                items = QJsonArray{owned0, owned1};
            } else {
                items = QJsonArray{owned0};
            }
            value = QJsonObject{{"items", items}, {"rawCount", int(items.size())}, {"more", false}};
        } else if (route.endsWith("/likedAlbums")) {
            ++albumHits;
            auto album1 = MusicData::item("album", "al-1", "收藏专辑 1", "歌手", providerId);
            auto album2 = MusicData::item("album", "al-2", "收藏专辑 2", "歌手", providerId);
            const QJsonArray items = albumVersion == 1 ? QJsonArray{album1} : QJsonArray{album1, album2};
            value = QJsonObject{{"items", items},
                                {"rawCount", int(items.size())},
                                {"total", int(items.size())},
                                {"more", false}};
        }
        return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", value}}}};
    };

    // 1. 每次打开歌单都绕过缓存更新数据。
    auto playlist = MusicData::item("playlist", "liked-pl", "我喜欢的音乐", "本地账号", providerId);
    playlist["special"] = true;
    library.enterDirectory(playlist);
    if (!waitFor([&] { return !library.directoryLoading; }) || !library.directory ||
        library.directory->songs.size() != 1 || detailHits != 1) {
        qCritical() << "Initial playlist open failed";
        return false;
    }
    library.leaveDirectory(true);
    detailVersion = 2;
    library.enterDirectory(playlist);
    if (!waitFor([&] { return !library.directoryLoading; }) || !library.directory ||
        library.directory->songs.size() != 2 || detailHits != 2) {
        qCritical() << "Reopening playlist did not bypass cache to refresh tracks";
        return false;
    }
    library.leaveDirectory(false);

    // 2. 首次进入各个人列表立即加载，随后快速切换不触发刷新，停留 2 秒（测试缩为 80ms）后才刷新。
    library.showSource(1);
    if (!waitFor([&] { return !library.personalLoading; }) || library.lists[1].size() != 1 ||
        likedHits != 1) {
        qCritical() << "Initial liked songs load failed";
        return false;
    }
    library.showSource(2);
    if (!waitFor([&] { return !library.personalLoading; }) || library.lists[2].size() != 1 ||
        playlistHits != 1) {
        qCritical() << "Initial playlists load failed";
        return false;
    }
    if (supportsLikedAlbums) {
        library.showSource(4);
        if (!waitFor([&] { return !library.personalLoading; }) || library.lists[4].size() != 1 ||
            albumHits != 1) {
            qCritical() << "Initial liked albums load failed";
            return false;
        }
    }

    likedVersion = 2;
    playlistVersion = 2;
    albumVersion = 2;

    // 快速切换 lane 1 -> lane 2（每次停留远短于 80ms），不应立即刷新 lane 1。
    library.showSource(1);
    QElapsedTimer brief;
    brief.start();
    while (brief.elapsed() < 25) {
        QCoreApplication::processEvents();
        QThread::msleep(1);
    }
    if (likedHits != 1) {
        qCritical() << "Liked list refreshed immediately instead of waiting for dwell delay";
        return false;
    }
    library.showSource(2);
    if (!waitFor([&] { return playlistHits == 2 && !library.personalLoading; }, 1000)) {
        qCritical() << "Playlist list did not refresh after staying on the list";
        return false;
    }
    if (likedHits != 1 || library.lists[2].size() != 2 || library.current.value("id") != "pl-1" ||
        library.libraryIndex() != 1 || library.rowMemory[2] != 1 ||
        library.selectedPhysical != library.physicalSlots[2].value(1)) {
        qCritical() << "Playlist top-insertion refresh did not remap selection to existing playlist";
        return false;
    }

    // 当当前选中的歌单在远端被移除时，应回退到有效条目而非保留旧 current。
    playlistVersion = 3;
    library.showSource(0);
    library.showSource(2);
    if (!waitFor([&] { return playlistHits == 3 && !library.personalLoading; }, 1000) ||
        library.lists[2].size() != 1 || library.current.value("id") != "pl-0" ||
        library.libraryIndex() != 0 || library.selectedPhysical != library.physicalSlots[2].value(0)) {
        qCritical() << "Playlist removal refresh did not re-select remaining item";
        return false;
    }

    // 切回我喜欢并停留，顶部插入新歌后应保持选中旧歌且槽位同步移到索引 1。
    library.showSource(1);
    if (!waitFor([&] { return likedHits == 2 && !library.personalLoading; }, 1000) ||
        library.lists[1].size() != 2 || library.current.value("id") != "1" ||
        library.libraryIndex() != 1 || library.rowMemory[1] != 1 ||
        library.selectedPhysical != library.physicalSlots[1].value(1)) {
        qCritical() << "Liked list top-insertion refresh did not remap selection to existing song";
        return false;
    }

    // 分组视图下顶部插入新歌时，应按稳定 key 重建 groupIndices 并保持当前分组条目选中。
    library.setGroupView(QStringLiteral("测试分组"), {1}, 1);
    likedVersion = 3;
    if (!waitFor([&] { return likedHits == 3 && !library.personalLoading; }, 1000) ||
        library.groupLane != 1 || library.groupIndices != QVector<int>{2} ||
        library.sourceItems(1).size() != 1 || library.current.value("id") != "1" ||
        library.libraryIndex() != 0) {
        qCritical() << "Grouped liked list refresh did not rebuild groupIndices consistently";
        return false;
    }
    library.setGroupView({}, {}, 1);

    if (supportsLikedAlbums) {
        library.showSource(4);
        if (!waitFor([&] { return albumHits == 2 && !library.personalLoading; }, 1000) ||
            library.lists[4].size() != 2) {
            qCritical() << "Album list did not refresh after staying on the list";
            return false;
        }
    }

    // 在停留计时期间切到搜索结果，应取消刷新。
    const int likedHitsBeforeCancel = likedHits;
    library.showSource(1);
    library.showSource(0);
    brief.restart();
    while (brief.elapsed() < 130) {
        QCoreApplication::processEvents();
        QThread::msleep(1);
    }
    if (likedHits != likedHitsBeforeCancel) {
        qCritical() << "Dwell refresh was not cancelled when switching to search lane";
        return false;
    }

    if (leakedBypassFlag) {
        qCritical() << "_bypassCache internal flag leaked to downstream request parameters";
        return false;
    }
    host.shutdown();
    return true;
}

}

bool runNativeSessionChecks(const QString &root, const QString &audioURL);

bool runNativeMusicChecks(const QString &root) {
    if (!checkArtistSongPages(root)) {
        return false;
    }
    QStringList remoteProviders;
    for (const auto &id : ProviderRegistry::instance().ids()) {
        if (id != "local" && id != "siren") {
            remoteProviders.append(id);
        }
    }
    if (remoteProviders.isEmpty()) {
        qInfo() << "Native online music checks skipped: no music source plugin installed";
        return true;
    }
    testProvider = remoteProviders.first();
    QFile file(root + "/slots.json");
    if (!file.open(QIODevice::ReadOnly)) {
        return false;
    }

    Host host(root, true);
    MusicLibrary library(&host, QJsonDocument::fromJson(file.readAll()).object());
    QTemporaryDir audioFixture;
    const auto audioURL = createTestAudio(audioFixture);
    if (audioURL.isEmpty()) {
        return false;
    }
    host.mediaControl("volume", 0);
    int smsRequests = 0;
    int captchaLogins = 0;
    bool loginParametersValid = true;
    int playbackRouteCount = 0;
    int trialPlaybackFrom = -1;
    // 只保留核心业务所需的最小离线响应，不模拟未覆盖的边缘路由。
    host.fixture = [&](QString route, QJsonObject parameters) {
        const auto args = parameters.value("args").toArray();
        QJsonValue value;
        if (route.endsWith("/search")) {
            value = QJsonObject{{"items", QJsonArray{song("1", args.at(0).toString())}},
                                {"total", 1},
                                {"rawCount", 1},
                                {"more", false}};
        } else if (route.endsWith("/lyrics")) {
            value = lyrics();
        } else if (route.endsWith("/songs")) {
            QJsonArray songs;
            for (const auto &id : args.at(0).toArray()) {
                if (id != "missing") {
                    songs.append(song(id.toString()));
                }
            }
            value = songs;
        } else if (route.endsWith("/playback") || route.endsWith("/preview")) {
            const bool isPlaybackRoute = route.endsWith("/playback");
            bool trial = !isPlaybackRoute;
            if (isPlaybackRoute) {
                trial = trialPlaybackFrom >= 0 && playbackRouteCount >= trialPlaybackFrom;
                ++playbackRouteCount;
            }
            value = QJsonObject{{"url", audioURL}, {"level", "exhigh"}, {"preview", trial}};
        } else if (route.endsWith("/account")) {
            value = QJsonObject{{"uid", "42"}, {"nickname", "本地账号"}};
        } else if (route.endsWith("/likedState")) {
            QJsonObject states;
            for (const auto &id : args.at(0).toArray()) {
                states[id.toString()] = "subscribed";
            }
            value = states;
        } else if (route.endsWith("/likedIDs")) {
            value = QJsonArray{"1", "missing", "2"};
        } else if (route.endsWith("/userPlaylists")) {
            auto owned = MusicData::item("playlist", "8", "本人歌单");
            owned["creatorID"] = "42";
            value = QJsonObject{{"items", QJsonArray{owned}}, {"rawCount", 1}, {"more", false}};
        } else if (route.endsWith("/loginSms")) {
            ++smsRequests;
            loginParametersValid &= args == QJsonArray{"13800000000"};
            return QJsonObject{{"body", QJsonObject{{"code", 200}, {"data", true}}}};
        } else if (route.endsWith("/loginSubmit")) {
            ++captchaLogins;
            loginParametersValid &= args == QJsonArray{"13800000000", "123456"};
            return QJsonObject{{"body", QJsonObject{{"code", 200}}},
                               {"cookies", QJsonArray{"MUSIC_U=fixture-native"}}};
        } else if (route.endsWith("/discover")) {
            value = QJsonObject{
                {"items", QJsonArray{MusicData::item("playlist", "8", "原生推荐")}},
                {"rawCount", 1},
                {"more", false},
            };
        } else if (route.endsWith("/suggest")) {
            value = QJsonArray{"原生建议"};
        } else if (route == "/personalized") {
            return QJsonObject{
                {"body", QJsonObject{{"code", 200},
                                     {"result", QJsonArray{QJsonObject{{"id", 8}, {"name", "原生推荐"}}}}}}};
        } else if (route == "/like" || route.endsWith("/mutate")) {
            value = QJsonObject{{"liked", true}, {"subscribed", true}};
        }
        return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", value}}}};
    };

    bool ok = true;
    int testCount = 0;
    const auto check = [&](bool value, const char *name) {
        testCount++;
        if (!value) {
            qCritical() << "Native music test failed:" << name;
            ok = false;
        }
    };

    // === 测试 1: 基础选择 ===
    check(MusicPlayer::sourceQuality(testProvider, QJsonObject{{"url", "https://x/a.mp3"}, {"tier", "hires"}}) ==
              "hires",
          "plugin tier wins over legacy fields");
    check(MusicPlayer::sourceQuality(testProvider, QJsonObject{{"url", "https://x/a.flac"}, {"level", "lossless"}}) ==
              "lossless",
          "legacy level fallback still resolves");
    library.choose({});
    check(library.current.isEmpty() && !library.detailLoading, "empty selection does not load metadata");

    auto testSong = song("1");
    library.choose(testSong);
    check(library.current["id"] == "1", "song selection");

    // === 测试 2: 播放控制 ===
    library.player.play(testSong);
    check(waitFor([&] { return !library.player.loading; }), "playback starts");
    check(!library.player.current.isEmpty(), "player has current song");

    library.player.stop();
    check(library.player.current.isEmpty(), "stop clears current song");

    // === 测试 3: 播放队列 ===
    QJsonArray queue;
    for (int i = 1; i <= 5; ++i) {
        queue.append(song(QString::number(i)));
    }
    library.player.queue.replace(queue);
    check(library.player.queue.size() == 5, "queue initialization");

    library.player.play(queue.first().toObject());
    check(waitFor([&] { return !library.player.loading; }), "queue playback starts");

    library.player.next(1);
    check(waitFor([&] { return !library.player.loading; }), "next track loads");
    check(library.player.current["id"] == "2", "next track");

    library.player.next(-1);
    check(waitFor([&] { return !library.player.loading; }), "previous track loads");
    check(library.player.current["id"] == "1", "previous track");

    library.player.stop();

#if defined(Q_OS_MACOS) || defined(Q_OS_IOS) || defined(Q_OS_WIN)
    // 当前曲目正常播放、下一首返回试听时，不得建立过渡。
    host.setAppleTransitionPreparation(AppleTransitionPreparation::WaitingForPlayback);
    playbackRouteCount = 0;
    trialPlaybackFrom = 1;
    library.player.play(queue.first().toObject(), queue);
    check(waitFor([&] { return !library.player.loading; }), "full playback starts");
    if (audioPlaybackAvailable()) {
        const auto playbackStarted = waitFor([&] {
            library.player.tick(0, true);
            return library.player.state["playing"].toBool() && !library.player.state["buffering"].toBool();
        });
        check(playbackStarted, "full playback reaches playing state");
        check(waitFor([&] {
                  library.player.tick(0, true);
                  return playbackRouteCount >= 2;
              }),
              "next source is resolved");
        waitFor([&] { return false; }, 150);
        const auto audio = host.playbackSnapshot();
        check(playbackStarted &&
                  audio["transitionPreparation"].toInt() == int(AppleTransitionPreparation::Natural) &&
                  !audio.contains("transitionKind"),
              "trial next track must not create a transition");
    } else {
        qInfo() << "SKIP: offscreen/no audio output; playback source resolution is covered without an "
                   "audio device";
    }
    trialPlaybackFrom = -1;
    library.player.stop();
#endif

    // === 测试 4: 搜索功能 ===
    library.search("测试");
    check(waitFor([&] { return !library.searchLoading; }), "search completes");
    check(library.totals[0] == 1, "search results counted");
    check(!library.lists[0].isEmpty(), "search returns tracks");

    // 删除全部关键词后必须清空旧结果，不能继续显示上一次搜索内容。
    library.search(QString());
    check(library.lists[0].isEmpty(), "clearing query clears search results");
    check(library.totals[0] == 0, "clearing query resets result count");

    // === 测试 5: 歌词加载 ===
    library.player.play(song("2"));
    check(waitFor([&] { return !library.player.loading; }), "song with lyrics loads");
    check(waitFor([&] { return library.player.lyrics.status == "ready"; }), "lyrics finish");
    library.player.stop();

    // === 测试 6: 账号登录/登出 ===
    library.sendLoginCode("invalid-phone");
    check(smsRequests == 0, "invalid phone does not send SMS");
    library.sendLoginCode("13800000000");
    check(waitFor([&] { return !library.accountLoading; }), "SMS send completes");
    check(smsRequests == 1 && library.smsRetrySeconds() > 0, "SMS send starts resend cooldown");
    library.sendLoginCode("13800000000");
    check(smsRequests == 1, "SMS cooldown prevents duplicate sends");
    library.captchaLogin("13800000000", "invalid-code");
    check(captchaLogins == 0, "invalid captcha does not attempt login");
    library.captchaLogin("13800000000", "123456");
    const auto cancelEpoch = host.epoch;
    library.cancelLogin();
    check(host.epoch > cancelEpoch, "login reset bumps credential epoch");
    library.loginStatus = "cancelled-login";
    check(waitFor([&] { return captchaLogins == 1; }), "cancelled captcha request returns");
    check(library.uid.isEmpty() && library.loginStatus == "cancelled-login" && !host.authenticated(),
          "cancelled captcha response cannot log in or accept cookies");
    const auto loginEpoch = host.epoch;
    library.captchaLogin("13800000000", "123456");
    check(waitFor([&] { return !library.accountLoading; }), "login completes");
    check(host.epoch > loginEpoch, "login success bumps credential epoch");
    check(captchaLogins == 2 && loginParametersValid, "SMS login uses upstream parameters without password");
    check(library.uid == "42", "login sets uid");

    // === 测试 7: 喜欢功能 ===
    library.like(song("3"));
    // 首次喜欢要先读取 likedIDs 再写入，等待集合真正更新。
    check(waitFor([&] { return MusicData::indexOfId(library.lists[1], "3") >= 0; }),
          "liked song enters collection");
    check(!library.writeLoading, "like operation completes");

    library.logout();
    check(library.uid.isEmpty(), "logout clears uid");
    check(library.lists[1].isEmpty() && library.lists[2].isEmpty(), "logout clears private collections");

    // === 测试 8: 平台切换 ===
    const QString initialProvider = library.provider;
    for (const auto &id : remoteProviders) {
        if (id == initialProvider) {
            continue;
        }
        library.switchProvider(id);
        check(library.provider == id, "provider switches to installed source");
        check(library.player.queue.isEmpty(), "provider switch clears queue");
    }

    library.switchProvider(initialProvider);
    check(library.provider == initialProvider, "provider restores");

    // === 测试 9: 发现功能 ===
    library.discover->load("playlists");
    check(waitFor([&] { return !library.discover->loading; }), "discovery loads");
    check(library.discover->items.size() == 1, "discovery normalizes results");
    library.uid = "42";
    library.discover->loadSections();
    check(waitFor([&] {
              for (const auto &section : library.discover->sections) {
                  if (section.loading) {
                      return false;
                  }
              }
              return !library.discover->sections.isEmpty();
          }),
          "discovery sections load independently");
    check(library.discover->sections["playlists"].items.size() == 1 &&
              library.discover->sections["daily"].items.size() == 1 &&
              library.discover->sections["charts"].items.size() == 1,
          "discovery section items remain isolated");
    library.player.history = QJsonArray{song("11")};
    library.discover->ensureSection("history", true);
    check(library.discover->sections["history"].items.size() == 1, "discovery history initially refreshes");
    library.player.history = QJsonArray{song("12"), song("13")};
    library.discover->ensureSection("history", true);
    check(library.discover->sections["history"].items.size() == 2, "discovery history refreshes on re-entry");

    // === 测试 10: 收藏加载 ===
    library.uid = "42";
    library.showSource(1);
    check(waitFor([&] { return !library.personalLoading; }), "collection loads");
    check(library.lists[1].size() == 2, "collection filters missing songs");

    // === 测试 11: 主动播放与自动播放的队列行为 ===
    library.playContext = library.lists[1];
    library.choose(library.lists[1].at(1).toObject());
    const auto queuedSong = song("9");
    library.player.queue.replace(QJsonArray{queuedSong});
    library.player.queue.select(0);
    library.play();
    check(library.player.queue.size() == 2, "active play replaces queue with the current song list");
    check(library.player.queue.indexOfId("2") >= 0, "active play keeps selected song");
    library.player.queue.replace(QJsonArray{queuedSong});
    library.player.queue.select(0);
    library.play(false);
    check(library.player.queue.size() == 2 && library.player.queue.at(0)["id"] == "9",
          "automatic play keeps existing queue");

    // === 测试 12: 音乐数据规范化 ===
    auto normalizedSong = MusicData::item("song", "test-id", "测试标题", "测试歌手");
    check(normalizedSong.contains("id") && normalizedSong.contains("title"), "music data structure");

    library.player.stop();
    ok &= checkPlaybackLikes(root, testProvider);
    ok &= checkThirdPartyRefreshLogic(root, testProvider);
    for (const auto &id : remoteProviders) {
        if (ProviderRegistry::instance()
                .descriptor(id)["operations"]
                .toObject()["subscriptionStatus"]
                .toBool()) {
            ok &= checkSubscriptionPlaybackLikes(root, id);
            break;
        }
    }
    ok &= runNativeSessionChecks(root, audioURL);
    host.shutdown();
    qInfo() << "Native music core tests:" << testCount << (ok ? "passed" : "FAILED");
    return ok;
}
