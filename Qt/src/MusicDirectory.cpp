#include "MusicLibrary.h"
#include "MusicData.h"
#include "MusicDiscover.h"
#include "ProviderRegistry.h"
#include <QRegularExpression>
#include <algorithm>
#include <cmath>

/** 详情与唱片资料库共享同一显示顺序，原始曲目和分页 ID 保持来源原序。 */
QJsonArray MusicDirectory::orderedSongs() const {
    if (sortField == "none" && !sortDescending) {
        return songs;
    }
    if (cachedSongs != songs || cachedSortField != sortField || cachedSortDescending != sortDescending) {
        cachedSongs = songs;
        cachedSortField = sortField;
        cachedSortDescending = sortDescending;
        sortedSongs = {};
        for (const auto position : MusicData::sortOrder(songs, sortField, sortDescending)) {
            sortedSongs.append(songs.at(position));
        }
    }
    return sortedSongs;
}

int MusicDirectory::movementToSlot(int lane, int row) const {
    const int cell = (index + anchor) % 40;
    if (lane == cell / 8) {
        return (row - cell % 8 + 12) % 8 - 4;
    }
    return (lane * 8 + row - cell + 60) % 40 - 20;
}

/** 变更排序或补页时保留选中歌曲及物理槽位，避免索引变化选中另一首歌。 */
void MusicDirectory::updateSongs(QJsonArray values, QString field, std::optional<bool> descending) {
    const auto selected = orderedSongs().at(index).toObject()["id"].toString();
    const auto cell = (index + anchor) % 40;
    songs = values;
    sortField = field;
    sortDescending = descending.value_or(sortDescending);
    const auto position = MusicData::indexOfId(orderedSongs(), selected);
    index = position >= 0 ? position : std::clamp(index, 0, std::max(0, int(songs.size()) - 1));
    page = index / 40 * 40;
    anchor = (cell - index % 40 + 40) % 40;
}

void MusicLibrary::setDirectorySort(QString field, bool descending) {
    if (!directory || (directory->item["kind"] != "playlist" && directory->item["kind"] != "album") ||
        !MusicData::trackSortFields().contains(field)) {
        return;
    }
    directory->updateSongs(directory->songs, field, descending);
    if (directoryInfo) {
        tracks = directory->orderedSongs();
    }
    changed();
}

void MusicLibrary::playDirectoryTrack(const QJsonObject &song, const QueueSource &source, bool restart) {
    rememberArchivePlaybackSource(directory);
    auto key = archiveItemKey(directory->item);
    if (!key.isEmpty() && directory->item["virtual"].toBool()) {
        key += ":" + directory->item["title"].toString();
    }
    player.play(song, source.items, std::nullopt, false, std::nullopt,
                MusicPlayer::CollectionSource{key, source.ids, restart});
}

/** 从当前歌单显示顺序播放指定曲目，沿用“单曲播放”对队列的替换或保留规则。 */
bool MusicLibrary::playDirectoryIndex(int index, bool byUser) {
    if (!directory) {
        return false;
    }
    const auto songs = directory->orderedSongs();
    if (index < 0 || index >= songs.size()) {
        return false;
    }
    const auto item = songs.at(index).toObject();
    const auto song = PlaybackQueue::identity(current) == PlaybackQueue::identity(item) ? current : item;
    if (byUser && host->preference("single-play-mode") != "append") {
        playDirectoryTrack(song, directorySource());
    } else {
        player.play(song);
    }
    return true;
}

/** 从个人来源的当前数据顺序播放曲目；喜欢列表沿用完整的 likedIDs 队列。 */
bool MusicLibrary::playSourceIndex(int lane, int index, bool byUser) {
    if (lane < 1 || lane >= 5) {
        return false;
    }
    const auto songs = lane == 1 ? lists[1] : sourceItems(lane);
    if (index < 0 || index >= songs.size()) {
        return false;
    }
    QueueSource source;
    source.items = songs;
    if (lane == 1 && likedIDs) {
        source.ids = *likedIDs;
    } else {
        for (const auto &value : songs) {
            source.ids.append(value.toObject()["id"]);
        }
    }
    const auto song = songs.at(index).toObject();
    if (byUser && host->preference("single-play-mode") != "append") {
        const auto key = QStringLiteral("archive:source:%1").arg(lane);
        const auto entry = m_archiveEntries.constFind(key);
        rememberArchivePlaybackSource(entry != m_archiveEntries.cend() ? entry->folder : nullptr);
        player.play(song, source.items, std::nullopt, false, std::nullopt,
                    MusicPlayer::CollectionSource{key, source.ids});
    } else {
        player.play(song);
    }
    return true;
}

/** 先建立可返回的目录状态，再加载内容；目录关闭或被替换后丢弃旧响应。 */
void MusicLibrary::enterDirectory(QJsonObject value, bool playWhenLoaded) {
    if (value.isEmpty()) {
        return;
    }
    if (value["kind"] == "song") {
        choose(value);
        return;
    }
    if (openArchiveCollection(value, playWhenLoaded)) {
        return;
    }
    cancelPersonalRefresh();
    if (directory) {
        directory->playArtistWhenLoaded = false;
    }
    const auto token = ++m_directoryGeneration;
    ++m_selectionGeneration;
    ++m_wikiGeneration;
    const auto physical = selectedPhysical >= 0
                              ? selectedPhysical
                              : frame["selected"].toInt(physicalSlots[selectedLane].value(0, -1));
    auto next = std::make_shared<MusicDirectory>();
    next->parent = directory;
    next->item = value;
    next->albumsMore = value["kind"] == "artist";
    next->parentPhysical = physical;
    next->parentLane = selectedLane;
    next->parentItem = value;
    next->playArtistWhenLoaded = playWhenLoaded && value["kind"] == "artist";
    directory = next;
    directoryInfo = false;
    directoryLoading = true;
    wantsSongDetails = false;
    current = {};
    tracks = {};
    trackIDs = {};
    coverImage.clear();
    coverKey.clear();
    detailLoading = false;
    if (desktopArchiveEnabled()) {
        showDirectoryInfo();
    } else {
        emit modeRequested("archive");
        emit navigationRequested("lane", 1);
    }
    const auto destination = (selectedLane + 1) % 5;
    next->anchor = destination * 8 + rowMemory[destination];
    selectedPhysical = -1;
    status = QStringLiteral("正在打开：") + value["title"].toString();
    changed();
    if (isLocal()) {
        next->songs = local->tracks(value);
        next->item["trackCount"] = next->songs.size();
        for (const auto &song : next->songs) {
            next->ids.append(song.toObject()["id"]);
        }
        next->cursor = next->ids.size();
        next->albumsMore = false;
        directoryLoading = false;
        if (directoryInfo) {
            showDirectoryInfo();
        } else if (!next->songs.isEmpty()) {
            choose(next->songs.first().toObject());
        }
        changed();
        return;
    }
    if (isSiren() && value["kind"] == "playlist" && value["localCollection"].toBool()) {
        next->ids = QJsonArray::fromStringList(collections ? collections->tracks(value["id"].toString())
                                                           : QStringList{});
        next->songs = {};
        next->cursor = 0;
        next->albumsMore = false;
        next->item["trackCount"] = int(next->ids.size());
        directoryLoading = false;
        if (next->ids.isEmpty()) {
            status = QStringLiteral("歌单暂无可读取曲目");
            changed();
        } else {
            loadDirectoryPage(directoryInfo ? std::nullopt : std::optional<int>(0));
        }
        return;
    }
    // 第三方音乐平台每次打开歌单都绕过缓存拉取最新曲目数据。
    const bool bypassCache = !isLocal() && !isSiren() && value["kind"] == "playlist";
    api.call(
        "detail", {value},
        [this, next, value](MusicReply result) {
            if (!result.ok()) {
                directoryLoading = false;
                status = QStringLiteral("读取失败：") + result.error;
                changed();
                return;
            }
            const auto values = result.value.toArray();
            next->item = values.at(0).toObject();
            next->songs = values.at(1).toArray();
            next->ids = values.at(2).toArray();
            next->cursor = MusicData::cursor(next->songs, next->ids);
            details[next->item["key"].toString()] = next->item;
            directoryLoading = false;
            status = QStringLiteral("已打开：") + next->item["title"].toString();
            if (value["kind"] == "artist") {
                if (supportsOperation("trackPage")) {
                    next->artistSongsPaged = true;
                    next->artistSongsMore = true;
                }
                showDirectoryInfo();
                if (next->artistSongsPaged) {
                    loadDirectoryPage();
                } else if (next->playArtistWhenLoaded) {
                    playDirectory();
                }
            } else if (directoryInfo) {
                showDirectoryInfo();
            } else if (!next->songs.isEmpty()) {
                next->index = 0;
                choose(next->songs.first().toObject());
            } else {
                changed();
            }
        },
        valid(token, &m_directoryGeneration), bypassCache);
}

/**
 * 在资料库发现页的每日推荐
 */
bool MusicLibrary::openDaily() {
    if (!discover) {
        return false;
    }
    cancelPersonalRefresh();
    m_sourcePlayback.reset();
    m_playLiked = false;
    QJsonArray songs;
    for (const auto &value : discover->items) {
        if (value.toObject()["kind"] == "song") {
            songs.append(value);
        }
    }
    if (songs.isEmpty()) {
        status = QStringLiteral("每日推荐暂无可打开的歌曲");
        changed();
        return false;
    }
    const auto dailyTitle = ProviderRegistry::instance().text(provider, "dailyTitle");
    if (openArchiveSnapshot(dailyTitle.isEmpty() ? QStringLiteral("每日推荐") : dailyTitle,
                            songs, songs.first().toObject(), false, true)) {
        return true;
    }
    ++m_directoryGeneration;
    ++m_selectionGeneration;
    ++m_wikiGeneration;
    const auto physical = selectedPhysical >= 0
                              ? selectedPhysical
                              : frame["selected"].toInt(physicalSlots[selectedLane].value(0, -1));
    auto next = std::make_shared<MusicDirectory>();
    next->parent = directory;
    next->item = QJsonObject{
        {"provider", provider},
        {"kind", "playlist"},
        {"virtual", true},
        {"id", "daily"},
        {"key", provider + ":playlist:daily"},
        {"title", ProviderRegistry::instance().text(provider, "dailyTitle").isEmpty()
                      ? QStringLiteral("每日推荐")
                      : ProviderRegistry::instance().text(provider, "dailyTitle")},
        {"artist", providerName()},
        {"cover", songs.first().toObject()["cover"].toString()},
        {"description", QStringLiteral("来自发现音乐的每日推荐，打开后不会同步到账号歌单。")},
        {"trackCount", int(songs.size())},
    };
    next->songs = songs;
    for (const auto &value : songs) {
        next->ids.append(value.toObject()["id"]);
    }
    next->cursor = next->ids.size();
    next->parentPhysical = physical;
    next->parentLane = selectedLane;
    next->parentItem = current;
    directory = next;
    directoryInfo = false;
    directoryLoading = false;
    wantsSongDetails = false;
    current = {};
    tracks = {};
    trackIDs = {};
    coverImage.clear();
    coverKey.clear();
    detailLoading = false;
    emit modeRequested("archive");
    emit navigationRequested("lane", 1);
    const auto destination = (selectedLane + 1) % 5;
    next->anchor = destination * 8 + rowMemory[destination];
    selectedPhysical = -1;
    status = QStringLiteral("已打开：") + next->item["title"].toString();
    next->index = 0;
    choose(next->songs.first().toObject());
    return true;
}

void MusicLibrary::loadArtistAlbums() {
    const auto folder = directory;
    if (isLocal() || !folder || folder->item["kind"] != "artist" || folder->albumsLoading ||
        !folder->albumsMore) {
        return;
    }
    folder->albumsLoading = true;
    changed();
    api.call(
        "artistAlbums", {folder->item["id"], folder->albumCursor},
        [this, folder](MusicReply result) {
            if (result.ok()) {
                const auto page = result.value.toObject();
                folder->albums = MusicData::unique(folder->albums, page["items"].toArray());
                folder->albumCursor += page["rawCount"].toInt();
                folder->albumsMore = page["more"].toBool();
            } else {
                status = QStringLiteral("专辑读取失败：") + result.error;
            }
            folder->albumsLoading = false;
            changed();
        },
        valid(m_directoryGeneration, &m_directoryGeneration));
}

void MusicLibrary::openSongArtist(int index) {
    if (isLocal()) {
        const auto artist = current.value("artists").toArray().at(index).toObject();
        enterDirectory({{"provider", "local"},
                        {"kind", "artist"},
                        {"id", artist["id"]},
                        {"key", "local:artist:" + artist["id"].toString()},
                        {"title", artist["name"]}});
        return;
    }
    const auto artists = current.value("artists").toArray();
    const auto artist = artists.at(index).toObject();
    static const QRegularExpression identifier(QStringLiteral("^[a-zA-Z0-9_-]{1,80}$"));
    if (!artist.isEmpty() && identifier.match(artist["id"].toString()).hasMatch()) {
        enterDirectory(
            MusicData::item("artist", artist["id"].toString(), artist["name"].toString(), {}, provider));
    }
}

void MusicLibrary::observeDirectory(int physical) {
    const auto folder = directory;
    if (!folder || directoryInfo || selectedPhysical == physical) {
        return;
    }
    int lane = -1;
    for (int i = 0; i < 5; ++i) {
        if (physicalSlots[i].contains(physical)) {
            lane = i;
            break;
        }
    }
    if (lane < 0) {
        return;
    }
    const auto row = int(physicalSlots[lane].indexOf(physical));
    if (folder->songs.isEmpty()) {
        selectedPhysical = physical;
        selectedLane = lane;
        folder->anchor = lane * 8 + row;
        return;
    }
    // 拖动跨越槽位边界时继续逻辑索引，并复用分页入口。
    const int movement = folder->movementToSlot(lane, row);
    if (movement != 0) {
        const auto target = folder->index + movement;
        const auto count = int(folder->songs.size());
        const auto index = target >= count && (folder->artistSongsMore || folder->cursor < folder->ids.size())
                               ? target
                               : (target % count + count) % count;
        // 行拖动重新对齐锚点
        folder->anchor = (lane * 8 + row - index % 40 + 40) % 40;
        selectedPhysical = physical;
        selectedLane = lane;
        if (target >= count && (folder->artistSongsMore || folder->cursor < folder->ids.size())) {
            loadDirectoryPage(target);
        } else {
            // 选中槽位后不再通知
            folder->index = index;
            folder->page = index / 40 * 40;
            choose(folder->orderedSongs().at(index).toObject());
        }
    }
}

void MusicLibrary::selectDirectory(int index, QString mode, QString axis, int direction) {
    if (!directory || index < 0 || index >= directory->songs.size()) {
        return;
    }
    if (desktopArchiveViewing() && mode == "archive") {
        archiveSelectTrack(index, false);
        emit modeRequested("archive");
        return;
    }
    directoryInfo = false;
    directory->index = index;
    directory->page = index / 40 * 40;
    const auto cell = (index + directory->anchor) % 40;
    selectedLane = cell / 8;
    const auto physical = physicalSlots[selectedLane].value(cell % 8, -1);
    const auto navigation =
        axis.isEmpty() ? QJsonObject{} : QJsonObject{{"axis", axis}, {"direction", direction}};
    emit selectionRequested(physical, navigation);
    selectedPhysical = physical;
    choose(directory->orderedSongs().at(index).toObject(), false, mode == "detail");
    emit modeRequested(mode);
    changed();
}

void MusicLibrary::navigateDirectory(int step, QString axis) {
    const auto folder = directory;
    if (!folder || folder->songs.isEmpty()) {
        return;
    }
    const auto target = folder->index + step;
    if (target >= folder->songs.size() && (folder->artistSongsMore || folder->cursor < folder->ids.size())) {
        loadDirectoryPage(target);
        return;
    }
    int direction = step > 0 ? 1 : -1;
    if (axis == "row") {
        direction = step;
    }
    if (axis.isEmpty()) {
        axis = std::abs(step) > 1 ? "lane" : "row";
    }
    const auto count = int(folder->songs.size());
    selectDirectory(((target % count) + count) % count, "archive", axis, direction);
}

/** 按完整 ID 分页补齐曲目，游标按已消费 ID 数推进，无法播放的条目不会重复请求。 */
void MusicLibrary::loadDirectoryPage(std::optional<int> selectAfter) {
    const auto folder = directory;
    if (!folder || directoryLoading) {
        return;
    }
    if (folder->artistSongsPaged) {
        if (!folder->artistSongsMore) {
            return;
        }
        directoryLoading = true;
        changed();
        api.call(
            "trackPage", {folder->item, folder->artistSongCursor},
            [this, folder, selectAfter](MusicReply result) {
                directoryLoading = false;
                if (!result.ok()) {
                    folder->playArtistWhenLoaded = false;
                    status = QStringLiteral("歌曲读取失败：") + result.error;
                    changed();
                    return;
                }
                const auto page = result.value.toObject();
                const auto rawCount = page["rawCount"].toInt();
                if (page["incomplete"].toBool() || (page["more"].toBool() && rawCount <= 0)) {
                    folder->playArtistWhenLoaded = false;
                    status = QStringLiteral("歌曲分页未完成，请重试");
                    changed();
                    return;
                }
                const auto previousSongs = folder->artistSongCursor == 0 ? QJsonArray{} : folder->songs;
                folder->updateSongs(MusicData::unique(previousSongs, page["items"].toArray()), folder->sortField);
                if (folder->artistSongCursor == 0) {
                    folder->ids = {};
                    folder->cursor = 0;
                }
                folder->artistSongCursor += rawCount;
                folder->artistSongsMore = page["more"].toBool() && rawCount > 0;
                if (page.contains("total")) {
                    folder->item["trackCount"] = page["total"];
                }
                if (directoryInfo) {
                    tracks = folder->orderedSongs();
                    current = folder->item;
                }
                if (folder->playArtistWhenLoaded && folder->artistSongsMore) {
                    loadDirectoryPage();
                } else if (folder->playArtistWhenLoaded) {
                    folder->playArtistWhenLoaded = false;
                    playDirectory();
                } else if (selectAfter && *selectAfter >= 0 && *selectAfter < folder->songs.size()) {
                    selectDirectory(*selectAfter);
                } else if (selectAfter && folder->artistSongsMore) {
                    loadDirectoryPage(selectAfter);
                } else if (selectAfter && !folder->songs.isEmpty()) {
                    selectDirectory(*selectAfter % folder->songs.size());
                } else {
                    changed();
                }
            },
            valid(m_directoryGeneration, &m_directoryGeneration));
        return;
    }
    if (folder->cursor >= folder->ids.size()) {
        return;
    }
    directoryLoading = true;
    const int start = folder->cursor;
    const auto ids = MusicData::slice(folder->ids, start, 100);
    changed();
    api.call(
        "songs", {QJsonValue(ids)},
        [this, folder, ids, start, selectAfter](MusicReply result) {
            directoryLoading = false;
            if (!result.ok()) {
                status = result.error;
                changed();
                return;
            }
            folder->updateSongs(
                MusicData::unique(folder->songs, MusicData::ordered(ids, result.value.toArray())),
                folder->sortField);
            // 校验可能在补页期间载入了更多曲目，按请求覆盖的区间推进。
            folder->cursor = std::max(folder->cursor, start + int(ids.size()));
            if (selectAfter && *selectAfter >= 0 && *selectAfter < folder->songs.size()) {
                selectDirectory(*selectAfter);
            } else if (selectAfter && *selectAfter >= folder->songs.size() &&
                       folder->cursor < folder->ids.size()) {
                // 大步滚动可能跨过多页，不能只补一页就丢弃待选目标。
                loadDirectoryPage(selectAfter);
            } else if (selectAfter && *selectAfter >= 0 && !folder->songs.isEmpty()) {
                selectDirectory(*selectAfter % folder->songs.size());
            } else {
                changed();
            }
        },
        valid(m_directoryGeneration, &m_directoryGeneration));
}

void MusicLibrary::showDirectoryInfo() {
    if (!directory) {
        return;
    }
    m_archivePendingTrack.reset();
    ++m_selectionGeneration;
    directoryInfo = true;
    current = directory->item;
    if (!isLocal()) {
        loadSubscriptionStatus(current);
    }
    detailLoading = false;
    tracks = directory->orderedSongs();
    trackIDs = directory->ids;
    coverImage.clear();
    coverKey.clear();
    emit musicIdentityRequested(directory->item["key"].toString());
    loadCover(directory->item);
    emit modeRequested("detail");
    changed();
    loadRestoredArchiveDetails();
}

/** 歌曲详情归位保留当前身份和物理槽位，只有目录资料页需要恢复歌曲选择。 */
void MusicLibrary::returnToDirectory() {
    if (directory) {
        if (desktopArchiveEnabled() && !desktopArchiveViewing() && directory->item["key"] != "playback:queue") {
            if (!directoryInfo) {
                showDirectoryInfo();
            } else {
                leaveDirectory();
                if (!directory) {
                    archiveBack();
                } else if (!desktopArchiveViewing()) {
                    showDirectoryInfo();
                }
            }
            return;
        }
        if (directory->songs.isEmpty()) {
            if (desktopArchiveViewing()) {
                directoryInfo = false;
                choose({}, false, false);
                emit modeRequested("archive");
            } else {
                leaveDirectory();
            }
            return;
        }
        if (directoryInfo) {
            selectDirectory(directory->index);
        } else {
            wantsSongDetails = false;
            emit modeRequested("archive");
        }
    }
    changed();
}

void MusicLibrary::leaveDirectory(bool restore) {
    const auto folder = directory;
    if (!folder) {
        return;
    }
    folder->playArtistWhenLoaded = false;
    ++m_directoryGeneration;
    directory = restore ? folder->parent : nullptr;
    directoryLoading = false;
    directoryInfo = false;
    ++m_selectionGeneration;
    ++m_wikiGeneration;
    tracks = {};
    trackIDs = {};
    coverImage.clear();
    coverKey.clear();
    detailLoading = false;
    if (restore) {
        selectedLane = folder->parentLane;
        selectedPhysical = folder->parentPhysical;
        current = details.value(folder->item["key"].toString(), folder->parentItem);
        emit selectionRequested(folder->parentPhysical, {{"axis", "lane"}, {"direction", -1}});
        emit modeRequested("archive");
        if (directory) {
            selectDirectory(directory->index);
            status = QStringLiteral("已返回：") + directory->item["title"].toString();
            changed();
            return;
        }
        if (!current.isEmpty()) {
            emit musicIdentityRequested(current.value("key").toString());
            loadCover(current);
        }
        // 返回资源库首页后，按当前个人栏目重新启动停留刷新计时。
        if (selectedLane >= 1 && selectedLane < 5) {
            schedulePersonalRefresh(selectedLane);
        } else {
            cancelPersonalRefresh();
        }
    } else {
        cancelPersonalRefresh();
    }
    status = QStringLiteral("已返回：") + columns.value(selectedLane);
    changed();
}

/** 切歌沿用原物理选中与取出顺序，队列外曲目建立可返回的播放队列目录。 */
void MusicLibrary::followPlayback(QJsonObject value, bool showDetails) {
    if (!(desktopArchiveEnabled() && showDetails) &&
        current.value("key") == value["key"] && current.value("id") == value["id"]) {
        return;
    }
    if (desktopArchiveEnabled()) {
        const bool playingFolder = isArchivePlaybackFolder(directory);
        if (!showDetails && (directoryInfo || (frame["mode"] == "detail" && current["kind"] != "song"))) {
            return;
        }
        if (showDetails) {
            directoryInfo = false;
        }
#ifdef Q_OS_LINUX
        const bool allowDetails = !archiveOverviewActive || (showDetails && followPlaybackForLyrics);
        const bool detail = allowDetails && value["kind"] == "song" &&
                            (showDetails || (frame["mode"] == "detail" && (!skipDetailOnSwitch || playingFolder)));
#else
        const bool detail = !archiveOverviewActive && value["kind"] == "song" &&
                            (showDetails || (frame["mode"] == "detail" && (!skipDetailOnSwitch || playingFolder)));
#endif
        if (detail) {
            if (selectArchiveSongForDetail(value)) {
                if (frame["mode"] != "detail") {
                    frame["mode"] = "detail";
                    emit modeRequested("detail");
                }
                if (!wantsSongDetails) {
                    loadSongWiki();
                }
            }
            return;
        }
        if (directory && desktopArchiveViewing() && (playingFolder || !archiveOverviewActive)) {
            const auto songs = directory->orderedSongs();
            const auto target = PlaybackQueue::identity(value);
            const auto track = std::find_if(songs.cbegin(), songs.cend(), [&target](const auto &entry) {
                return PlaybackQueue::identity(entry.toObject()) == target;
            });
            if (track != songs.cend()) {
                archiveSelectTrack(int(track - songs.cbegin()), false);
            }
        }
        return;
    }
    const auto previous = current;
    const auto physical = selectedPhysical >= 0
                              ? selectedPhysical
                              : frame["selected"].toInt(physicalSlots[selectedLane].value(0, -1));
    auto folder = directory;
    auto index = folder ? MusicData::indexOfId(folder->orderedSongs(), value["id"].toString()) : -1;
    // 开启“切歌不打开详情”后，只有播放队列或已打开的曲目列表包含该曲目时才继续定位；
    // 其他视图保持用户当前选择，不跳转，也不建立播放队列目录。显式打开详情仍会定位。
    if (skipDetailOnSwitch && !showDetails && index < 0) {
        return;
    }
    if (index < 0) {
        ++m_directoryGeneration;
        directoryLoading = false;
        folder = std::make_shared<MusicDirectory>();
        folder->parent = directory;
        folder->item = {{"kind", "playlist"},
                        {"key", "playback:queue"},
                        {"id", ""},
                        {"title", "播放队列"},
                        {"trackCount", player.queue.size()}};
        folder->songs = player.queue.items();
        for (const auto &song : player.queue.items()) {
            folder->ids.append(song.toObject()["id"]);
        }
        folder->cursor = int(player.queue.size());
        index = player.queue.indexOfId(value["id"].toString());
#ifdef Q_OS_LINUX
        if (index < 0 && value["kind"] == "song") {
            // 播放队列还没恢复/补齐时，当前歌曲可能不在队列里。
            // 歌词入口必须仍然能定位到它，否则页面会停在原来的歌单。
            folder->songs.append(value);
            folder->ids.append(value["id"]);
            folder->item["trackCount"] = int(folder->songs.size());
            index = int(folder->songs.size()) - 1;
            folder->cursor = std::max(folder->cursor, int(folder->songs.size()));
        }
#endif
        folder->index = index;
        const auto row = std::max(0, int(physicalSlots[selectedLane].indexOf(physical)));
        folder->anchor = selectedLane * 8 + row;
        folder->parentPhysical = physical;
        folder->parentLane = selectedLane;
        folder->parentItem = previous;
        directory = folder;
    }
    if (index < 0 || index >= folder->songs.size()) {
        return;
    }
    auto songs = folder->songs;
    const auto rawIndex = MusicData::indexOfId(songs, value["id"].toString());
    songs.replace(rawIndex, value);
    folder->updateSongs(songs, folder->sortField);
    index = MusicData::indexOfId(folder->orderedSongs(), value["id"].toString());
    const auto cell = (index + folder->anchor) % 40;
    const auto target = physicalSlots[cell / 8].value(cell % 8, -1);
    const QString mode = showDetails ? QStringLiteral("detail") : frame["mode"].toString("archive");
    selectDirectory(index, mode, target == physical ? "row" : "", target == physical ? 8 : 1);
    if (showDetails && !frame.isEmpty()) {
        frame["mode"] = "detail";
    }
}
