#include "NativeApplication.h"
#include "AppStorage.h"
#include "MusicData.h"
#include "MusicDiscover.h"
#include <QDateTime>
#include <QDir>
#include <QJsonDocument>
#include <QSaveFile>
#include <algorithm>
#include <cmath>

namespace {
// 会话保留元数据与逻辑索引；播放时重新获取有时效的在线音源。
QJsonObject directoryState(const MusicDirectory &folder) {
    return {{"item", folder.item},
            {"songs", folder.songs},
            {"sortField", folder.sortField},
            {"sortDescending", folder.sortDescending},
            {"ids", folder.ids},
            {"albums", folder.albums},
            {"cursor", folder.cursor},
            {"index", folder.index},
            {"anchor", folder.anchor},
            {"page", folder.page},
            {"parentPhysical", folder.parentPhysical},
            {"parentLane", folder.parentLane},
            {"parentItem", folder.parentItem},
            {"albumCursor", folder.albumCursor},
            {"artistSongCursor", folder.artistSongCursor},
            {"artistSongsPaged", folder.artistSongsPaged},
            {"artistSongsMore", folder.artistSongsMore},
            {"albumsMore", folder.albumsMore}};
}
int nonnegative(const QJsonValue &value) {
    return std::max(0, value.toInt());
}
}

QJsonObject MusicLibrary::sessionState() const {
    QJsonArray sources;
    for (int lane = 0; lane < 5; ++lane) {
        sources.append(QJsonObject{{"items", lists[lane]},
                                   {"total", totals[lane]},
                                   {"offset", offsets[lane]},
                                   {"more", hasMore[lane]},
                                   {"row", rowMemory[lane]}});
    }
    QJsonArray folders;
    for (auto folder = desktopArchiveEnabled() ? nullptr : directory;
         folder && folders.size() < 64; folder = folder->parent) {
        folders.prepend(directoryState(*folder));
    }
    QJsonObject archiveCollections;
    const auto now = QDateTime::currentMSecsSinceEpoch();
    if (desktopArchiveEnabled() && m_archiveAccount == accountKey() + ':' + uid &&
        m_archiveAccountGeneration == m_accountGeneration) {
        auto order = m_archiveOrder;
        order.removeAll(m_archiveKey);
        order.prepend(m_archiveKey);
        qsizetype byteBudget = 8 * 1024 * 1024;
        for (const auto &key : order) {
            const auto entry = m_archiveEntries.constFind(key);
            if (entry == m_archiveEntries.cend() ||
                (entry->item["kind"] != "playlist" && entry->item["kind"] != "album") ||
                !entry->loaded || !entry->folder || entry->fetchedMs == 0 || entry->fetchedMs > now ||
                entry->folder->ids.size() > ArchiveCollectionCachedIds) {
                continue;
            }
            if (!isOnlineArchivePlaylist(entry->item) && now - entry->fetchedMs >= ArchiveCollectionFreshnessMs) {
                continue;
            }
            const auto &folder = *entry->folder;
            // 本地专辑从索引直接读取，截断的快照无法走在线分页补齐。
            if (isLocal() && (folder.songs.size() > ArchiveCollectionCachedSongs ||
                              folder.songs.size() < folder.ids.size())) {
                continue;
            }
            const auto songs = MusicData::slice(folder.songs, 0, ArchiveCollectionCachedSongs);
            if (songs.size() < folder.songs.size() && MusicData::cursor(songs, folder.ids) >= folder.ids.size()) {
                continue;
            }
            QJsonObject snapshot{{"fetchedMs", entry->fetchedMs},
                                 {"trackCount", entry->item["trackCount"]},
                                 {"songs", songs},
                                 {"ids", folder.ids}};
            if (!entry->needsDetails) {
                snapshot.insert("detail", folder.item);
            }
            if (entry->needsRevalidation) {
                snapshot.insert("needsRevalidation", true);
            }
            const auto bytes = QJsonDocument(snapshot).toJson(QJsonDocument::Compact).size();
            if (bytes > byteBudget) {
                continue;
            }
            byteBudget -= bytes;
            archiveCollections.insert(key, snapshot);
            if (archiveCollections.size() == ArchiveCollectionCacheLimit) {
                break;
            }
        }
    }
    QJsonArray indices;
    for (auto index : groupIndices) {
        indices.append(index);
    }
    return {{"provider", provider},
            {"variant", providerVariant},
            {"uid", uid},
            {"sources", sources},
            {"directories", folders},
            {"archiveCollections", archiveCollections},
            {"current", desktopArchiveEnabled() ? QJsonObject{} : current},
            {"selectedPhysical", selectedPhysical},
            {"selectedLane", selectedLane},
            {"keyword", keyword},
            {"searchKind", searchKind},
            {"status", status},
            {"searchLoading", searchLoading},
            {"directoryLoading", !desktopArchiveEnabled() && directoryLoading},
            {"detailLoading", !desktopArchiveEnabled() && detailLoading},
            {"privateSelection", privateSelection},
            {"searchCursor", searchCursor},
            {"playlistCursor", playlistCursor},
            {"albumCursor", albumCursor},
            {"likedCursor", likedCursor},
            {"likedIDs", likedIDs ? QJsonValue(*likedIDs) : QJsonValue()},
            {"groupName", groupName},
            {"groupIndices", indices},
            {"groupLane", groupLane},
            {"tracks", desktopArchiveEnabled() ? QJsonArray{} : tracks},
            {"trackIDs", desktopArchiveEnabled() ? QJsonArray{} : trackIDs},
            {"trackCursor", trackCursor},
            {"albumLoaded", albumLoaded},
            {"playContext", desktopArchiveEnabled() ? QJsonArray{} : playContext},
            {"directoryInfo", directoryInfo},
            {"wantsSongDetails", wantsSongDetails},
            {"discover", QJsonObject{{"tab", discover->tab},
                                     {"items", discover->items},
                                     {"offset", discover->offset},
                                     {"more", discover->more},
                                     {"category", discover->category},
                                     {"newSongArea", discover->newSongArea}}}};
}

bool MusicLibrary::restoreSessionState(const QJsonObject &saved) {
    const auto savedVariant = saved["variant"].toString(saved["edition"].toString());
    if (saved["provider"] != provider || savedVariant != providerVariant ||
        saved["uid"].toString() != uid) {
        return false;
    }
    const auto sources = saved["sources"].toArray();
    const int lane = saved["selectedLane"].toInt(-1);
    const int physical = saved["selectedPhysical"].toInt(-1);
    if (sources.size() != 5 || lane < 0 || lane >= 5 || physical < -1 || physical >= 40 ||
        (physical >= 0 && !physicalSlots[lane].contains(physical))) {
        return false;
    }
    const auto folders = saved["directories"].toArray();
    if (folders.size() > 64) {
        return false;
    }
    ++m_selectionGeneration;
    ++m_directoryGeneration;
    ++m_wikiGeneration;
    m_restoredArchiveCollections = saved.value("archiveCollections").toObject(
        saved.value("archivePlaylists").toObject());
    if (m_restoredArchiveCollections.size() > ArchiveCollectionCacheLimit) {
        m_restoredArchiveCollections = {};
    }
    for (int i = 0; i < 5; ++i) {
        const auto source = sources[i].toObject();
        lists[i] = source["items"].toArray();
        totals[i] = std::max(int(lists[i].size()), nonnegative(source["total"]));
        offsets[i] = std::clamp(source["offset"].toInt(), 0, std::max(0, int(lists[i].size()) - 1));
        rowMemory[i] = std::clamp(source["row"].toInt(), 0, 7);
        hasMore[i] = source["more"].toBool();
    }
    directory.reset();
    for (const auto &entry : folders) {
        const auto value = entry.toObject();
        auto folder = std::make_shared<MusicDirectory>();
        folder->parent = directory;
        folder->item = value["item"].toObject();
        folder->songs = value["songs"].toArray();
        const auto sortField = value["sortField"].toString("none");
        if (MusicData::trackSortFields().contains(sortField)) {
            folder->sortField = sortField;
        }
        folder->sortDescending = sortField == "reverse" || value["sortDescending"].toBool();
        folder->ids = value["ids"].toArray();
        folder->albums = value["albums"].toArray();
        folder->cursor = std::clamp(value["cursor"].toInt(), 0, int(folder->ids.size()));
        folder->index = std::clamp(value["index"].toInt(), 0, std::max(0, int(folder->songs.size()) - 1));
        folder->anchor = std::clamp(value["anchor"].toInt(), 0, 39);
        folder->page = folder->index / 40 * 40;
        folder->parentPhysical = std::clamp(value["parentPhysical"].toInt(), 0, 39);
        folder->parentLane = std::clamp(value["parentLane"].toInt(), 0, 4);
        folder->parentItem = value["parentItem"].toObject();
        folder->albumCursor = nonnegative(value["albumCursor"]);
        folder->artistSongCursor = nonnegative(value["artistSongCursor"]);
        folder->artistSongsPaged = value["artistSongsPaged"].toBool();
        folder->artistSongsMore = value["artistSongsMore"].toBool();
        folder->albumsMore = value["albumsMore"].toBool();
        directory = folder;
    }
    selectedLane = lane;
    selectedPhysical = physical;
    keyword = saved["keyword"].toString();
    searchKind = saved["searchKind"].toString("song");
    status = saved["status"].toString();
    searchCursor = nonnegative(saved["searchCursor"]);
    playlistCursor = nonnegative(saved["playlistCursor"]);
    albumCursor = nonnegative(saved["albumCursor"]);
    likedCursor = nonnegative(saved["likedCursor"]);
    if (saved["likedIDs"].isArray()) {
        replaceLikedIDs(saved["likedIDs"].toArray());
    } else {
        clearLikedIDs();
    }
    groupName = saved["groupName"].toString();
    groupLane = std::clamp(saved["groupLane"].toInt(-1), -1, 4);
    groupIndices.clear();
    for (const auto &value : saved["groupIndices"].toArray()) {
        groupIndices.append(nonnegative(value));
    }
    current = saved["current"].toObject();
    tracks = saved["tracks"].toArray();
    trackIDs = saved["trackIDs"].toArray();
    trackCursor = nonnegative(saved["trackCursor"]);
    albumLoaded = saved["albumLoaded"].toBool();
    playContext = saved["playContext"].toArray();
    privateSelection = saved["privateSelection"].toBool();
    directoryInfo = saved["directoryInfo"].toBool();
    wantsSongDetails = saved["wantsSongDetails"].toBool();
    detailLoading = directoryLoading = trackLoad = false;
    const auto discovery = saved["discover"].toObject();
    discover->tab = discovery["tab"].toString("playlists");
    discover->items = discovery["items"].toArray();
    discover->offset = nonnegative(discovery["offset"]);
    discover->more = discovery["more"].toBool();
    discover->category = discovery["category"].toString("全部");
    discover->newSongArea = discovery["newSongArea"].toString("5");
    coverImage.clear();
    coverKey.clear();
    emit musicIdentityRequested(current["key"].toString());
    loadCover(current);
    changed();
    if (saved["searchLoading"].toBool() && !keyword.isEmpty()) {
        search(keyword, searchKind, !lists[0].isEmpty());
    }
    if (saved["directoryLoading"].toBool() && directory && directory->songs.isEmpty()) {
        const auto item = directory->item;
        directory = directory->parent;
        enterDirectory(item);
    } else if (saved["detailLoading"].toBool() && !current.isEmpty()) {
        choose(current, directoryInfo, wantsSongDetails);
    }
    if (isSiren()) {
        if (!collections) {
            collections = std::make_unique<LocalCollections>(provider, QString(), this);
        }
        // 必须在恢复 likedCursor 之后重建：本地列表从磁盘重建，旧游标不能沿用。
        reloadSirenCollections();
        if (!sirenSongs.isEmpty()) {
            lists[3] = sirenSongs;
            lists[4] = sirenAlbums;
            totals[3] = int(lists[3].size());
            totals[4] = int(lists[4].size());
            hasMore[3] = false;
            hasMore[4] = false;
        }
        for (int lane = 3; lane <= 4; ++lane) {
            sirenOffsets[lane] = int(lists[lane].size());
        }
    }
    if (!directory && selectedLane > 0 && lists[selectedLane].isEmpty()) {
        if (isSiren()) {
            loadMoreSource(selectedLane);
        } else {
            m_pendingLane = selectedLane;
        }
    }
    return true;
}

QJsonObject NativeApplication::sessionState() const {
    return {{"version", 1},
            {"library", music.sessionState()},
            {"player", music.player.sessionState()},
            {"view", QJsonObject{{"mode", m_scene->mode()},
                                 {"selected", m_scene->selection()},
                                 {"tab", hud.tab},
                                 {"modal", hud.closing ? QString() : hud.modal},
                                 {"queueOffset", hud.queueOffset},
                                 {"settingsScroll", hud.settingsScroll},
                                 {"query", hud.query},
                                 {"groupBy", hud.groupBy},
                                 {"activeGroup", hud.activeGroup},
                                 {"artistTab", hud.artistTab},
                                 {"listOffset", hud.listOffset},
                                 {"trackOffset", hud.trackOffset},
                                 {"bodyOffset", hud.bodyOffset},
                                 {"musicCollection", hud.musicCollection},
                                 {"trackListMode", hud.trackListMode},
                                 {"lyricsMode", hud.lyricsMode}}}};
}

bool NativeApplication::restoreSessionState(const QJsonObject &saved) {
    if (saved["version"] != 1 || !music.restoreSessionState(saved["library"].toObject())) {
        return false;
    }
    const auto view = saved["view"].toObject();
    const auto modal = view["modal"].toString();
    if (QStringList{"saved", "search", "discover", "queue", "settings", "player", "local"}.contains(modal)) {
        hud.openModal(modal);
    }
    hud.queueOffset = nonnegative(view["queueOffset"]);
    hud.settingsScroll = std::clamp(view["settingsScroll"].toDouble(), 0., hud.settingsScrollMaximum());
    const auto tab = view["tab"].toString();
    hud.tab = QStringList{"overview", "notes", "history"}.contains(tab) ? tab : "overview";
    hud.query = view["query"].toString();
    hud.groupBy = view["groupBy"].toString("none");
    hud.activeGroup = view["activeGroup"].toString();
    hud.artistTab = view["artistTab"].toString("songs");
    hud.listOffset = nonnegative(view["listOffset"]);
    hud.trackOffset = nonnegative(view["trackOffset"]);
    hud.bodyOffset = nonnegative(view["bodyOffset"]);
    hud.musicCollection = std::clamp(view["musicCollection"].toInt(1), 1, 4);
    hud.trackListMode = view["trackListMode"].toBool();
    hud.lyricsMode = view["lyricsMode"].toBool();
    const auto selected = std::clamp(view["selected"].toInt(), 0, 39);
    m_scene->select(selected);
    m_scene->setMode(view["mode"] == "detail" && !music.current.isEmpty() ? "detail" : "archive");
    if (!m_host->playbackConnection()) {
        music.player.restoreSessionState(saved["player"].toObject());
    }
    return true;
}

void NativeApplication::saveSession() {
    if (m_host->offline) {
        return;
    }
    const auto directory = AppStorage::dataDirectory();
    QSaveFile file(directory + "/session.json");
    const auto bytes = QJsonDocument(sessionState()).toJson(QJsonDocument::Compact);
    if (bytes.size() > 64 * 1024 * 1024) {
        qWarning("会话过大，已保留原有存档");
        return;
    }
    if (!QDir().mkpath(directory) || !file.open(QIODevice::WriteOnly) || file.write(bytes) != bytes.size() ||
        !file.commit()) {
        qWarning("无法保存上次会话");
    }
}
