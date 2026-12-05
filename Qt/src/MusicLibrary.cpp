#include "MusicLibrary.h"
#include "storage/RenderCacheStorage.h"
#include "ProviderRegistry.h"
#include "MusicData.h"
#include "MusicDiscover.h"
#include "PlaybackQueue.h"
#include <QJsonDocument>
#include <QPointer>
#include <QTimer>
#include <QUrl>
#include <algorithm>

namespace {
int wrap(int value, int count) {
    return ((value % count) + count) % count;
}
}

/** 建立原生资料库和各类请求的独立代数，物理槽位保持原有五列八行映射。 */
MusicLibrary::MusicLibrary(Host *host, const QJsonObject &content, QObject *parent)
    : QObject(parent), host(host), api(host), player(host, &api), comments(host),
      m_storage(host->playbackConnection()), m_identityApi(host) {
    if (host->playbackConnection()) {
        m_storage.addCacheOperation([host](StorageCoordinator::Completion done) {
            auto result = host->clearNetworkImages();
            result["category"] = "gui-network-images";
            done({result});
        });
    } else {
        player.registerStorageOperations(m_storage);
    }
    const auto &registry = ProviderRegistry::instance();
    provider = host->preference("provider");
    if (!registry.contains(provider) || (provider == "local" && !PlatformFeatures::LocalMusic)) {
        provider = registry.defaultId();
        if (provider.isEmpty() || (provider == "local" && !PlatformFeatures::LocalMusic)) {
            provider = registry.fallbackId("local");
        }
        if (provider.isEmpty()) {
            provider = "siren";
        }
    }
    const auto descriptorColumns = registry.columns(provider);
    if (!descriptorColumns.isEmpty()) {
        columns = descriptorColumns;
        selectedLane = qBound(0, selectedLane, int(columns.size()) - 1);
    }
    groupLane = -1;
    groupName.clear();
    groupIndices.clear();
    if (provider == "siren") {
        columns = {"搜索结果", "喜欢的歌曲", "我的歌单", "全部歌曲", "全部专辑"};
        collections = std::make_unique<LocalCollections>(provider, QString(), this);
        reloadSirenCollections();
    }
    api.provider = provider;
    host->setProvider(provider);
    player.refreshQualityPreference();
    const auto variants = registry.variants(provider);
    if (!variants.isEmpty()) {
        const auto preference = registry.variantPreference(provider);
        auto selected = preference.isEmpty() ? QString() : host->preference(preference);
        bool valid = false;
        for (const auto &value : variants) {
            if (value.toObject()["id"].toString() == selected) {
                valid = true;
                break;
            }
        }
        if (!valid) {
            selected = variants.first().toObject()["id"].toString();
        }
        providerVariant = selected;
        host->setProviderVariant(selected);
    }
    if (isSiren()) {
        loadSirenCatalog();
    }
    for (const auto &id : registry.ids()) {
        identityNames[id] = host->preference("welcome-name-" + id);
        for (const auto &value : registry.variants(id)) {
            const auto variant = value.toObject()["id"].toString();
            if (!variant.isEmpty()) {
                identityNames[id + "-" + variant] = host->preference("welcome-name-" + id + "-" + variant);
            }
        }
    }
    restoreCachedAccount();
    local = std::make_unique<LocalMusicLibrary>(QString(), host->offline || !PlatformFeatures::LocalMusic);
    connect(local.get(), &LocalMusicLibrary::changed, this, [this] {
        if (isLocal()) {
            refreshLocal();
        }
    });
    if (isLocal()) {
        refreshLocal();
    }
    const auto categories = content["columns"].toArray();
    const auto records = content["records"].toArray();
    for (int lane = 0; lane < 5 && lane < categories.size(); ++lane) {
        for (qsizetype i = 0; i < records.size(); ++i) {
            if (records.at(i).toObject()["category"] == categories.at(lane)) {
                physicalSlots[lane].append(int(i));
            }
        }
    }
    const auto saved = QJsonDocument::fromJson(host->preference("search-history").toUtf8()).array();
    for (const auto &value : saved) {
        if (value.isString() && searchHistory.size() < 12) {
            searchHistory.append(value.toString());
        }
    }
    discover = std::make_unique<MusicDiscover>(this);
    // 播放进度与歌词通知只刷新可见播放界面，不作废资源库场景。
    connect(&player, &MusicPlayer::changed, this, [this] {
        if (!archiveOverviewActive && followPlaybackForLyrics && current.value("kind") == "song" && !player.current.isEmpty() &&
            PlaybackQueue::identity(current) != PlaybackQueue::identity(player.current) &&
            player.queue.indexOfId(player.current["id"].toString()) >= 0) {
            followPlayback(player.current, true);
        }
        if (isLocal() && current.value("key") == player.current.value("key") &&
            current.value("fingerprint") == player.current.value("fingerprint") &&
            !player.coverImage.isEmpty() && coverImage != player.coverImage) {
            coverImage = player.coverImage;
            coverKey = current.value("key").toString();
            current["cover"] = player.current.value("cover");
            details[coverKey] = current;
            changed();
        }
        refreshPlaybackLike();
        ++revision;
        emit playbackInvalidated();
    });
    connect(&player, &MusicPlayer::trackSelected, this, [this](QJsonObject track) {
        if (desktopArchiveEnabled() && frame["mode"] == "detail" &&
            (directoryInfo || current["kind"] != "song") && !followPlaybackForLyrics) {
            return;
        }
        // 资料库主动播放已选中的唱片时，沿用点击或导航动作指定的页面。
        const bool selectedArchiveDisc = desktopArchiveViewing() && frame["mode"] == "archive" &&
                                         PlaybackQueue::identity(current) == PlaybackQueue::identity(track);
        const bool openDetails = !archiveOverviewActive &&
            (followPlaybackForLyrics || (followPlaybackDetails && !skipDetailOnSwitch && !selectedArchiveDisc));
        followPlayback(track, openDetails);
    });
    connect(this, &MusicLibrary::invalidated, this, [this] {
        if (!m_sourcePlayback || m_sourcePlaybackScheduled) {
            return;
        }
        m_sourcePlaybackScheduled = true;
        QTimer::singleShot(0, this, [this] {
            m_sourcePlaybackScheduled = false;
            continueSourcePlayback();
        });
    });
    connect(host, &Host::pluginsReloaded, this, &MusicLibrary::reloadPluginState);
}

MusicLibrary::~MusicLibrary() = default;

MusicApi::Valid MusicLibrary::valid(quint64 token, const quint64 *counter) {
    return [owner = QPointer(this), token, counter] { return owner && *counter == token; };
}

void MusicLibrary::changed() {
    changed(Change::General);
}

void MusicLibrary::changed(Change change) {
    if (change == Change::General) {
        invalidateSongLikedCache();
        refreshPlaybackLike();
    }
    scheduleArchiveRefresh();
    publishChange(change);
}

void MusicLibrary::publishChange(Change change) {
    if (change == Change::General) {
        ++m_archiveContentRevision;
    }
    ++revision;
    emit invalidated();
}

/** 插件安装、更新或启停后重建当前来源的 descriptor 派生状态，无需用户手动切源。 */
void MusicLibrary::reloadPluginState() {
    const auto &registry = ProviderRegistry::instance();
    if (!registry.contains(provider)) {
        auto fallback = registry.defaultId();
        if (fallback.isEmpty() || (fallback == "local" && !PlatformFeatures::LocalMusic)) {
            fallback = registry.fallbackId("local");
        }
        if (fallback.isEmpty()) {
            fallback = registry.fallbackId();
        }
        switchProvider(fallback.isEmpty() ? QStringLiteral("siren") : fallback);
        return;
    }
    if (isLocal() || isSiren()) {
        player.refreshQualityPreference();
        return;
    }

    // 旧插件的响应不能继续写入新 descriptor；播放队列与当前播放保持不动。
    cancelPersonalRefresh();
    cancelLogin();
    ++m_generation;
    ++m_accountGeneration;
    ++m_selectionGeneration;
    ++m_directoryGeneration;
    ++m_wikiGeneration;
    ++m_suggestGeneration;
    discover->cancel();
    m_sourcePlayback.reset();
    m_pendingLane = -1;
    restoringAccount = false;
    searchLoading = false;
    m_searchStatus.clear();
    personalLoading = false;
    detailLoading = false;
    directoryLoading = false;
    trackLoad = false;
    writeLoading = false;

    const auto variants = registry.variants(provider);
    if (!variants.isEmpty()) {
        bool validVariant = false;
        for (const auto &value : variants) {
            if (value.toObject()["id"].toString() == providerVariant) {
                validVariant = true;
                break;
            }
        }
        if (!validVariant) {
            providerVariant = variants.first().toObject()["id"].toString("standard");
        }
        host->setProviderVariant(providerVariant);
    }
    host->setProvider(provider);
    api.provider = provider;
    const auto descriptorColumns = registry.columns(provider);
    if (!descriptorColumns.isEmpty()) {
        columns = descriptorColumns;
    }
    loginMethod.clear();
    const auto methods = registry.loginMethods(provider);
    if (!methods.isEmpty()) {
        loginMethod = methods.first().toObject()["id"].toString("qr");
    }
    capabilities = {};
    vipLevel = "unknown";
    restoreCachedAccount();
    player.refreshQualityPreference();
    refreshAccountFeatures();
    status = QStringLiteral("插件已重新载入");
    changed();
}

/** 清除可重建的缓存；历史、登录状态、账号设置和本地音乐库保持不变。 */
void MusicLibrary::clearCaches(StorageCoordinator::Completion done) {
    ++m_archiveCacheGeneration;
    m_restoredArchiveCollections = {};
    if (!m_archiveRevalidationKey.isEmpty()) {
        m_archiveRevalidationKey.clear();
        m_archiveOverviewTimer->stop();
    }
    for (auto &entry : m_archiveEntries) {
        entry.fetchedMs = 0;
    }
    emit archiveCollectionCacheCleared();
    m_storage.clearCaches(std::move(done));
}

void MusicLibrary::storageStats(StorageCoordinator::Completion done) {
    m_storage.stats(std::move(done));
}

void MusicLibrary::loadAudioCache(std::function<void(QJsonObject)> done) {
    if (auto *connection = host->playbackConnection()) {
        connection->request(QStringLiteral("audioCache.list"), {},
                            [done = std::move(done)](QJsonObject response, QString error) {
                                if (!error.isEmpty()) {
                                    done({{"available", false}, {"error", error}, {"entries", QJsonArray{}}});
                                    return;
                                }
                                done(response);
                            });
        return;
    }
    done(host->audioCacheList());
}

void MusicLibrary::deleteAudioCache(const QStringList &keys, std::function<void(QJsonObject)> done) {
    if (auto *connection = host->playbackConnection()) {
        QJsonArray array;
        for (const auto &key : keys) {
            array.append(key);
        }
        connection->request(QStringLiteral("audioCache.delete"), {{"keys", array}},
                            [done = std::move(done)](QJsonObject response, QString error) {
                                if (!error.isEmpty()) {
                                    done({{"available", false}, {"error", error}});
                                    return;
                                }
                                done(response);
                            });
        return;
    }
    done(host->audioCacheDelete(keys));
}

void MusicLibrary::clearAudioCache(std::function<void(QJsonObject)> done) {
    if (auto *connection = host->playbackConnection()) {
        connection->request(QStringLiteral("audioCache.clear"), {},
                            [done = std::move(done)](QJsonObject response, QString error) {
                                if (!error.isEmpty()) {
                                    done({{"available", false}, {"error", error}});
                                    return;
                                }
                                done(response);
                            });
        return;
    }
    done(host->audioCacheClear());
}

void MusicLibrary::setAudioCacheLimit(qint64 limitMiB, std::function<void(QJsonObject)> done) {
    if (auto *connection = host->playbackConnection()) {
        connection->request(QStringLiteral("audioCache.setLimit"), {{"limitMiB", double(limitMiB)}},
                            [done = std::move(done)](QJsonObject response, QString error) {
                                if (!error.isEmpty()) {
                                    done({{"available", false}, {"error", error}});
                                    return;
                                }
                                done(response);
                            });
        return;
    }
    done(host->audioCacheSetLimit(limitMiB));
}

void MusicLibrary::registerRenderCache(RenderCacheStorage &cache) {
    m_storage.addCacheOperation(
        [&cache](StorageCoordinator::Completion done) { done(cache.scheduleClear()); });
    m_storage.addStatsOperation([&cache](StorageCoordinator::Completion done) { done(cache.stats()); });
}

void MusicLibrary::clearHistory(StorageCoordinator::Completion done) {
    const auto complete = [owner = QPointer(this), done](QJsonArray results) {
        if (!owner) {
            return;
        }
        for (const auto &item : results) {
            const auto result = item.toObject();
            if (result["category"] == "search-history" && result["status"] == "cleared") {
                owner->searchHistory.clear();
                owner->host->forgetPreference("search-history");
                owner->changed();
            }
        }
        done(results);
    };
    if (auto connection = host->playbackConnection()) {
        connection->request("storage.clearHistory", {}, [complete](QJsonObject result, QString error) {
            if (!error.isEmpty()) {
                complete({StorageCoordinator::result("history", "failed", error)});
                return;
            }
            complete(result["items"].toArray());
        });
        return;
    }
    const auto error = host->writeStoragePreference("search-history", "[]");
    complete({StorageCoordinator::result("search-history", error.isEmpty() ? "cleared" : "failed", error),
              player.clearPlayHistory()});
}

bool MusicLibrary::editable() const {
    const auto methods = ProviderRegistry::instance()
                             .descriptor(provider)["capabilities"]
                             .toObject()["playlistManagement"]
                             .toObject();
    for (auto it = methods.begin(); it != methods.end(); ++it) {
        if (it.value().toBool()) {
            return true;
        }
    }
    return false;
}

QString MusicLibrary::providerName() const {
    if (!providerVariant.isEmpty()) {
        const auto name = ProviderRegistry::instance().nameForVariant(provider, providerVariant);
        if (!name.isEmpty()) {
            return name;
        }
    }
    const auto name = ProviderRegistry::instance().name(provider);
    return name.isEmpty() ? MusicApi::providerName(provider) : name;
}

/** 统一各渠道的账号恢复、栏目等待、失败和空库文案，供场景与列表共用。 */
QString MusicLibrary::sourceMessage(int lane) const {
    if (lane < 0 || lane >= 5) {
        return {};
    }
    if (lane == 0) {
        if (searchLoading) {
            return QStringLiteral("正在检索音乐，请稍候…");
        }
        if (keyword.isEmpty()) {
            if (isLocal() && local->songs().isEmpty()) {
                return QStringLiteral("暂无本地音乐，请在文件夹管理中导入");
            }
            return QStringLiteral("输入关键词开始检索");
        }
        if (!m_searchStatus.isEmpty()) {
            return m_searchStatus;
        }
        return lists[0].isEmpty() ? QStringLiteral("没有匹配的音乐")
                                  : QStringLiteral("找到 %1 条结果").arg(totals[0]);
    }
    if (isLocal()) {
        if (local->busy) {
            return local->status;
        }
        if (local->songs().isEmpty()) {
            return QStringLiteral("暂无本地音乐，请在文件夹管理中导入");
        }
        return QStringLiteral("暂无此类本地音乐");
    }
    if (!ProviderRegistry::instance().capability(provider, "likedAlbums", false) && lane == 4) {
        return QStringLiteral("此渠道暂不支持收藏专辑");
    }
    if (isSiren()) {
        if (sirenCatalogLoading) {
            return QStringLiteral("正在读取塞壬唱片曲库…");
        }
        if (personalLoading) {
            return QStringLiteral("正在读取") + columns[lane] + QStringLiteral("，请稍候…");
        }
        if (!m_sourceErrors[lane].isEmpty()) {
            return m_sourceErrors[lane] + QStringLiteral("，可点击加载更多重试");
        }
        if (lane == 1) {
            return QStringLiteral("暂无喜欢的歌曲，在歌曲详情或播放栏点击红心即可加入");
        }
        if (lane == 2) {
            return QStringLiteral("暂无本地歌单，点击上方“创建歌单”开始整理");
        }
        return QStringLiteral("暂无") + columns[lane];
    }
    if (restoringAccount) {
        return QStringLiteral("正在恢复") + providerName() + QStringLiteral("登录，请稍候…");
    }
    if (!m_accountError.isEmpty()) {
        return m_accountError;
    }
    if (uid.isEmpty()) {
        return QStringLiteral("登录后查看个人音乐");
    }
    if (personalLoading) {
        return QStringLiteral("正在读取") + columns[lane] + QStringLiteral("，请稍候…");
    }
    if (!m_sourceErrors[lane].isEmpty()) {
        return m_sourceErrors[lane] + QStringLiteral("，可点击加载更多重试");
    }
    return QStringLiteral("暂无") + columns[lane];
}

QString MusicLibrary::accountKey() const {
    return providerVariant.isEmpty() ? provider : provider + "-" + providerVariant;
}

QString MusicLibrary::identityName() const {
    if (isSiren()) {
        return {};
    }
    const auto active = identityNames.value(accountKey());
    if (!active.isEmpty()) {
        return active;
    }
    return identityNames.value(provider);
}

QVector<int> MusicLibrary::sourceOrder() const {
    const auto values = ProviderRegistry::instance().sourceOrder(provider);
    return values.isEmpty() ? QVector<int>{1, 2, 3, 4, 0} : values;
}

bool MusicLibrary::laneVisible(int lane) const {
    const auto values = ProviderRegistry::instance().visibleLanes(provider);
    return values.isEmpty() || values.contains(lane);
}

QString MusicLibrary::libraryName() const {
    if (directory) {
        return directory->item["title"].toString();
    }
    if (desktopArchiveViewing()) {
        return QStringLiteral("音乐资料库");
    }
    return groupLane == selectedLane ? groupName : columns.value(selectedLane);
}

QJsonArray MusicLibrary::sourceItems(int lane) const {
    if (lane < 0 || lane >= 5) {
        return {};
    }
    if (groupLane != lane) {
        return lists[lane];
    }
    QJsonArray result;
    for (const auto index : groupIndices) {
        if (index >= 0 && index < lists[lane].size()) {
            result.append(lists[lane].at(index));
        }
    }
    return result;
}

QJsonArray MusicLibrary::libraryItems() const {
    if (directory) {
        return directory->orderedSongs();
    }
    return desktopArchiveViewing() ? QJsonArray{} : sourceItems(selectedLane);
}

/** 按移动端导航的物理槽位映射封面，保持排序、分页及详情归位时的唱片身份一致。 */
QHash<int, QJsonObject> MusicLibrary::archiveSlotSpines() const {
    QHash<int, QJsonObject> spines;
    const auto directorySongs = directory ? directory->orderedSongs() : QJsonArray();
    const bool hasNextPage = directory &&
                             (directory->artistSongsMore || directory->cursor < directory->ids.size());
    for (int lane = 0; lane < int(physicalSlots.size()); ++lane) {
        const auto songs = directory ? directorySongs : sourceItems(lane);
        if (songs.isEmpty() || (!directory && !laneVisible(lane))) {
            continue;
        }
        const auto &files = physicalSlots[lane];
        for (int row = 0; row < files.size(); ++row) {
            const int index = directory ? directory->index + directory->movementToSlot(lane, row)
                                        : offsets[lane] + row;
            if (directory && hasNextPage && index >= songs.size()) {
                continue;
            }
            const auto track = songs.at(wrap(index, int(songs.size()))).toObject();
            const auto key = track["key"].toString();
            auto cover = track["cover"].toString();
            if (cover.isEmpty() && !key.isEmpty()) {
                cover = details.value(key)["cover"].toString();
                if (cover.isEmpty() && current["key"] == key) {
                    cover = current["cover"].toString();
                }
            }
            if (!cover.isEmpty()) {
                spines.insert(files[row], QJsonObject{{"key", key}, {"cover", cover}});
            }
        }
    }
    return spines;
}

int MusicLibrary::libraryTotal() const {
    if (directory) {
        return std::max({int(directory->ids.size()), directory->item["trackCount"].toInt(),
                         int(directory->songs.size())});
    }
    if (desktopArchiveViewing()) {
        return 0;
    }
    return groupLane == selectedLane ? int(sourceItems(selectedLane).size()) : totals[selectedLane];
}

int MusicLibrary::libraryIndex() const {
    if (directory) {
        return directory->index;
    }
    if (desktopArchiveViewing()) {
        return 0;
    }
    const auto row = std::max(0, int(physicalSlots[selectedLane].indexOf(selectedPhysical)));
    return wrap(offsets[selectedLane] + row, std::max(1, int(sourceItems(selectedLane).size())));
}

void MusicLibrary::setGroupView(QString name, QVector<int> indices, int lane) {
    if (lane < 0 || lane >= 5) {
        return;
    }
    groupName = name;
    groupIndices = indices;
    groupLane = name.isEmpty() ? -1 : lane;
    offsets[lane] = 0;
    rowMemory[lane] = 0;
    if (desktopArchiveEnabled() && lane == 0) {
        changed();
    } else {
        showSource(lane);
    }
}

void MusicLibrary::observe(int selected) {
    if (directory) {
        observeDirectory(selected);
        return;
    }
    if (selectedPhysical == selected) {
        return;
    }
    int lane = -1;
    for (int i = 0; i < 5; ++i) {
        if (physicalSlots[i].contains(selected)) {
            lane = i;
            break;
        }
    }
    if (lane < 0) {
        return;
    }
    if (!laneVisible(lane)) {
        if (!physicalSlots[selectedLane].isEmpty()) {
            emit selectionRequested(physicalSlots[selectedLane].value(rowMemory[selectedLane]), {});
        }
        return;
    }
    const int previousLane = selectedLane;
    selectedPhysical = selected;
    const auto row = int(physicalSlots[lane].indexOf(selected));
    selectedLane = lane;
    rowMemory[lane] = row;
    const auto values = sourceItems(lane);
    // 当前栏目选中单曲，替换队列。
    playContext = values;
    choose(values.isEmpty() ? QJsonObject{} : values.at(wrap(offsets[lane] + row, values.size())).toObject());
    if (lane > 0 && values.isEmpty() && hasMore[lane]) {
        if (lane != previousLane) {
            cancelPersonalRefresh();
        }
        loadMoreSource(lane);
    } else if (lane != previousLane) {
        if (lane > 0) {
            schedulePersonalRefresh(lane);
        } else {
            cancelPersonalRefresh();
        }
    }
}

/** 先发布当前选择，再延迟补齐详情；任何旧详情、封面或百科都由选择代数隔离。 */
void MusicLibrary::choose(QJsonObject input, bool containerDetails, std::optional<bool> showDetails) {
    choose(std::move(input), containerDetails, showDetails, Change::General);
}

void MusicLibrary::choose(QJsonObject input, bool containerDetails, std::optional<bool> showDetails, Change change) {
    const auto token = ++m_selectionGeneration;
    ++m_wikiGeneration;
    wantsSongDetails = showDetails.value_or(frame["mode"] == "detail");
    albumLoaded = false;
    trackCursor = 0;
    trackLoad = false;
    current = input;
    emit musicIdentityRequested(input.value("key").toString());
    tracks = {};
    trackIDs = {};
    if (coverKey != input.value("key").toString()) {
        coverImage.clear();
        coverKey.clear();
    }
    detailLoading = !input.isEmpty();
    changed(change);
    if (input.isEmpty()) {
        return;
    }
    current = details.value(input.value("key").toString(), input);
    loadCover(current);
    if (isLocal()) {
        detailLoading = false;
        details[input.value("key").toString()] = current;
        changed(change);
        return;
    }
    loadSubscriptionStatus(current);
    detailLoading = true;
    if (input.value("kind") != "song" && !containerDetails) {
        detailLoading = false;
        changed(change);
        return;
    }
    if (input.value("kind") == "song" && current.value("duration").toDouble() > 0 &&
        !current.value("albumID").toString().isEmpty() &&
        (!current.value("cover").toString().isEmpty() || details.contains(input.value("key").toString()))) {
        details[input.value("key").toString()] = current;
        detailLoading = false;
        if (wantsSongDetails) {
            loadSongWiki();
        }
        changed(change);
        return;
    }
    const auto alive = valid(token, &m_selectionGeneration);
    host->schedule(300, [this, input, alive] {
        if (!alive()) {
            return;
        }
        api.call(
            "detail", {input},
            [this, input, alive](MusicReply result) {
                const auto values = result.value.toArray();
                if (!result.ok() || values.isEmpty()) {
                    detailLoading = false;
                    status = QStringLiteral("读取失败：") +
                             (result.ok() ? QStringLiteral("元数据格式无效") : result.error);
                    changed();
                    return;
                }
                auto value = values.at(0).toObject();
                if (value["kind"] == "song") {
                    value["description"] = current.value("description").isUndefined()
                                               ? value["description"]
                                               : current.value("description");
                    value["wiki"] = current.value("wiki").toString();
                }
                if (!current.value("date").toString().isEmpty()) {
                    value["date"] = current.value("date");
                }
                // 详情接口可能不重复返回特殊歌单标记，沿用入口条目的判定结果。
                if (input.value("special").toBool()) {
                    value["special"] = true;
                }
                details[input.value("key").toString()] = value;
                for (qsizetype i = 0; i < lists[0].size(); ++i) {
                    if (lists[0].at(i).toObject()["key"] == input.value("key")) {
                        lists[0].replace(i, value);
                        break;
                    }
                }
                current = value;
                const auto songs = values.at(1).toArray();
                if (value["kind"] != "song" || !albumLoaded) {
                    tracks = songs;
                }
                trackIDs = values.at(2).toArray();
                trackCursor = MusicData::cursor(songs, trackIDs);
                detailLoading = false;
                if (status == "正在读取链接…") {
                    status = QStringLiteral("已读取：") + value["title"].toString();
                }
                loadCover(value);
                changed();
                if (value["kind"] == "song" && value["wiki"].toString().isEmpty() && wantsSongDetails) {
                    api.call(
                        "wiki", {value["id"]},
                        [this, input](MusicReply wiki) {
                            current["wiki"] = wiki.ok() ? wiki.value.toString()
                                                        : QStringLiteral("百科暂时无法读取：") + wiki.error;
                            if (wiki.ok()) {
                                details[input.value("key").toString()] = current;
                            }
                            changed();
                        },
                        alive);
                }
            },
            alive);
    });
}

void MusicLibrary::loadCover(const QJsonObject &value) {
    const auto alive = valid(m_selectionGeneration, &m_selectionGeneration);
    host->schedule(200, [this, value, alive] {
        if (alive()) {
            host->loadCover(value["cover"].toString(), [this, value, alive](QString key) {
                if (alive() && !key.isEmpty()) {
                    coverImage = key;
                    coverKey = value["key"].toString();
                    changed();
                }
            });
        }
    });
}

void MusicLibrary::setSearchStatus(QString message) {
    m_searchStatus = message;
    status = std::move(message);
}

void MusicLibrary::search(QString text, QString kind, bool more) {
    if (isLocal()) {
        searchLocal(text, kind);
        return;
    }
    const bool maybeLink = !more && text.contains("://") &&
                           ProviderRegistry::instance().capability(provider, "resolveLink", false);
    if (maybeLink) {
        const auto token = ++m_generation;
        api.call(
            "resolveLink", {text},
            [this, text, kind, more](MusicReply result) {
                const auto resolved = result.ok() ? result.value.toObject() : QJsonObject{};
                const auto type = resolved["kind"].toString();
                const auto id = resolved["id"].toString();
                if (!id.isEmpty() && QStringList{"song", "album", "playlist", "artist"}.contains(type)) {
                    const auto value = MusicData::item(type, id, "正在读取…", "", provider);
                    const auto detailToken = ++m_generation;
                    searchLoading = false;
                    keyword = text;
                    searchKind = type;
                    lists[0] = {value};
                    totals[0] = 1;
                    offsets[0] = 0;
                    hasMore[0] = false;
                    rowMemory[0] = 0;
                    setSearchStatus(QStringLiteral("找到 1 条结果"));
                    status = QStringLiteral("正在读取链接…");
                    if (!desktopArchiveEnabled()) {
                        showSource(0);
                        wantsSongDetails = type == "song";
                        emit modeRequested(type == "song" ? "detail" : "archive");
                    } else {
                        // 桌面检索独立于唱片架，直接补全结果，不借用当前选曲的详情请求。
                        lists[0] = {};
                        totals[0] = 0;
                        searchLoading = true;
                        setSearchStatus(QStringLiteral("正在读取链接…"));
                        api.call("detail", {value}, [this](MusicReply reply) {
                            searchLoading = false;
                            const auto item = reply.value.toArray().at(0).toObject();
                            if (reply.ok() && !item["id"].toString().isEmpty()) {
                                lists[0] = {item};
                                totals[0] = 1;
                                setSearchStatus(QStringLiteral("找到 1 条结果"));
                            } else {
                                setSearchStatus(QStringLiteral("读取链接失败：") +
                                    (reply.ok() ? QStringLiteral("元数据格式无效") : reply.error));
                            }
                            changed();
                        }, valid(detailToken, &m_generation));
                    }
                    changed();
                    return;
                }
                searchInternal(text, kind, more);
            },
            [this, token] { return token == m_generation; });
        return;
    }
    searchInternal(text, kind, more);
}

void MusicLibrary::searchInternal(QString text, QString kind, bool more) {
    const auto query = text.trimmed();
    if (!more && query == keyword && (kind.isEmpty() || kind == searchKind) &&
        (!lists[0].isEmpty() || searchLoading)) {
        return;
    }
    const auto maximum = ProviderRegistry::instance().maxQueryLength(provider);
    if (query.isEmpty() || query.toUcs4().size() > maximum) {
        // 输入被清空或越界后，旧结果已与当前关键词无关，必须一并清除。
        ++m_generation;
        searchLoading = false;
        keyword = query;
        groupLane = -1;
        groupName.clear();
        groupIndices.clear();
        lists[0] = {};
        totals[0] = 0;
        offsets[0] = 0;
        hasMore[0] = false;
        rowMemory[0] = 0;
        searchCursor = 0;
        setSearchStatus(query.isEmpty() ? QString() : QStringLiteral("请输入 1–%1 字关键词").arg(maximum));
        changed();
        return;
    }
    if (more && (searchLoading || !hasMore[0])) {
        return;
    }
    if (!kind.isEmpty()) {
        searchKind = kind;
    }
    keyword = query;
    const auto token = ++m_generation;
    const auto start = more ? searchCursor : 0;
    if (!more) {
        groupLane = -1;
        groupName.clear();
        groupIndices.clear();
        lists[0] = {};
        totals[0] = 0;
        offsets[0] = 0;
        searchCursor = 0;
        hasMore[0] = false;
        searchHistory.removeAll(query);
        searchHistory.prepend(query);
        while (searchHistory.size() > 12) {
            searchHistory.removeLast();
        }
        host->setPreference(
            "search-history",
            QString::fromUtf8(
                QJsonDocument(QJsonArray::fromStringList(searchHistory)).toJson(QJsonDocument::Compact)));
    }
    if (isSiren()) {
        searchSirenLocal(query, searchKind, start, more);
        return;
    }
    searchLoading = true;
    setSearchStatus(QStringLiteral("正在检索…"));
    changed();
    api.call(
        "search", {query, searchKind, start},
        [this, start, more](MusicReply result) {
            searchLoading = false;
            if (!result.ok()) {
                setSearchStatus(QStringLiteral("检索失败：") + result.error);
                changed();
                return;
            }
            const auto page = result.value.toObject();
            const auto items = page["items"].toArray();
            lists[0] = more ? MusicData::unique(lists[0], items) : items;
            if (!more) {
                offsets[0] = 0;
            }
            searchCursor = start + page["rawCount"].toInt();
            hasMore[0] = page["more"].toBool();
            totals[0] = std::max(page["total"].toInt(), int(lists[0].size()));
            const auto notice = page["notice"].toString();
            setSearchStatus(!notice.isEmpty() ? notice
                            : lists[0].isEmpty() ? QStringLiteral("没有匹配的音乐")
                                                : QStringLiteral("找到 %1 条结果").arg(totals[0]));
            if (!more && !desktopArchiveEnabled()) {
                showSource(0);
                emit modeRequested("archive");
                frame["mode"] = "archive";
            }
            changed();
        },
        valid(token, &m_generation));
}

void MusicLibrary::suggest(QString text) {
    const auto token = ++m_suggestGeneration;
    suggestions.clear();
    if (text.trimmed().isEmpty() || !ProviderRegistry::instance().capability(provider, "suggest", false) ||
        isLocal()) {
        return;
    }
    api.call(
        "suggest", {text},
        [this](MusicReply result) {
            if (!result.ok()) {
                return;
            }
            for (const auto &value : result.value.toArray()) {
                if (value.isString() && suggestions.size() < 4) {
                    suggestions.append(value.toString());
                }
            }
        },
        valid(token, &m_suggestGeneration));
}

void MusicLibrary::showSource(int lane) {
    if (lane < 0 || lane >= 5) {
        return;
    }
    if (!laneVisible(lane)) {
        status = ProviderRegistry::instance().text(provider, "laneUnavailable");
        if (status.isEmpty()) {
            status = QStringLiteral("此栏目暂不可用");
        }
        changed();
        return;
    }
    privateSelection = lane > 0 && !isLocal() && !isSiren();
    const auto archiveSource = QStringLiteral("archive:source:%1").arg(lane);
    if (m_desktopArchiveEnabled && groupLane != lane && m_archiveEntries.contains(archiveSource)) {
        activateArchiveColumn(archiveSource);
        return;
    }
    if (directory) {
        leaveDirectory(false);
    }
    selectedLane = lane;
    selectedPhysical = -1;
    const auto physical = physicalSlots[lane].value(rowMemory[lane], -1);
    emit selectionRequested(physical, {});
    observe(physical);
    if (isSiren()) {
        cancelPersonalRefresh();
        if (lane > 0 && lists[lane].isEmpty()) {
            loadMoreSource(lane);
        }
    } else if (lane > 0 && !isLocal()) {
        if (restoringAccount) {
            cancelPersonalRefresh();
            loadMoreSource(lane);
        } else if (uid.isEmpty()) {
            cancelPersonalRefresh();
            status = QStringLiteral("登录后查看") + columns[lane];
        } else if (lists[lane].isEmpty() && hasMore[lane]) {
            cancelPersonalRefresh();
            loadMoreSource(lane);
        } else {
            schedulePersonalRefresh(lane);
        }
    } else {
        cancelPersonalRefresh();
    }
    changed();
}

void MusicLibrary::cancelPersonalRefresh() {
    ++m_stayRefreshGeneration;
    m_stayRefreshLane = -1;
    if (m_stayRefreshTimer) {
        m_stayRefreshTimer->stop();
    }
}

/**
 * 切换到第三方平台的个人资料库列表后，延迟 2 秒刷新服务器数据。
 */
void MusicLibrary::schedulePersonalRefresh(int lane) {
    if (isLocal() || isSiren() || uid.isEmpty() || restoringAccount || accountLoading ||
        lane < 1 || lane >= 5 || !laneVisible(lane)) {
        cancelPersonalRefresh();
        return;
    }
    if (lane == 4 && !ProviderRegistry::instance().capability(provider, "likedAlbums", false)) {
        cancelPersonalRefresh();
        return;
    }
    // 首次空列表会立即走 loadMoreSource 拉取，无需在 2 秒后重复刷新。
    if (lists[lane].isEmpty() && hasMore[lane]) {
        cancelPersonalRefresh();
        return;
    }
    if (m_stayRefreshTimer && m_stayRefreshTimer->isActive() && m_stayRefreshLane == lane) {
        return;
    }
    if (!m_stayRefreshTimer) {
        m_stayRefreshTimer = new QTimer(this);
        m_stayRefreshTimer->setSingleShot(true);
    }
    m_stayRefreshTimer->stop();
    m_stayRefreshTimer->disconnect(this);
    m_stayRefreshLane = lane;
    const auto refreshToken = ++m_stayRefreshGeneration;
    const auto accountToken = m_accountGeneration;
    connect(m_stayRefreshTimer, &QTimer::timeout, this, [this, lane, refreshToken, accountToken] {
        if (refreshToken != m_stayRefreshGeneration || accountToken != m_accountGeneration) {
            return;
        }
        m_stayRefreshLane = -1;
        refreshPersonalInPlace(lane);
    });
    m_stayRefreshTimer->start(personalRefreshDelayMs);
}

/**
 * 用刷新后的列表替换指定栏目，并按稳定 key 重建分组索引、槽位映射与当前选中条目。
 * 当列表头部插入或删除条目时，保证 selectedPhysical、offsets、rowMemory 与 current 指向同一对象。
 */
void MusicLibrary::replaceSourceList(int lane, QJsonArray nextItems) {
    if (lane < 0 || lane >= 5) {
        return;
    }

    // 先记录刷新前的分组键与选中项键，避免替换 lists 后丢失稳定映射依据。
    QSet<QString> oldGroupKeys;
    if (groupLane == lane) {
        for (const int index : groupIndices) {
            if (index >= 0 && index < lists[lane].size()) {
                const auto key = lists[lane].at(index).toObject()["key"].toString();
                if (!key.isEmpty()) {
                    oldGroupKeys.insert(key);
                }
            }
        }
    }

    const bool activeLane = !directory && selectedLane == lane;
    const auto oldView = sourceItems(lane);
    int oldRow = rowMemory[lane];
    if (activeLane && selectedPhysical >= 0) {
        const int slotRow = int(physicalSlots[lane].indexOf(selectedPhysical));
        if (slotRow >= 0) {
            oldRow = slotRow;
        }
    }
    const int oldViewIndex = oldView.isEmpty() ? -1 : wrap(offsets[lane] + oldRow, int(oldView.size()));
    QString oldKey;
    if (activeLane && !current.isEmpty()) {
        oldKey = current.value("key").toString();
    }
    if (oldKey.isEmpty() && oldViewIndex >= 0) {
        oldKey = oldView.at(oldViewIndex).toObject()["key"].toString();
    }

    lists[lane] = std::move(nextItems);
    if (groupLane == lane) {
        QVector<int> rebuilt;
        for (int index = 0; index < lists[lane].size(); ++index) {
            const auto key = lists[lane].at(index).toObject()["key"].toString();
            if (!key.isEmpty() && oldGroupKeys.contains(key)) {
                rebuilt.append(index);
            }
        }
        groupIndices = rebuilt;
        if (groupIndices.isEmpty()) {
            groupLane = -1;
            groupName.clear();
        }
    }

    const auto newView = sourceItems(lane);
    if (newView.isEmpty()) {
        offsets[lane] = 0;
        rowMemory[lane] = 0;
        if (activeLane) {
            playContext = {};
            const int physical = physicalSlots[lane].value(0, -1);
            selectedPhysical = physical;
            if (physical >= 0) {
                if (!frame.isEmpty()) {
                    frame["selected"] = physical;
                }
                emit selectionRequested(physical, {});
            }
            if (!current.isEmpty()) {
                choose({});
            }
        }
        return;
    }

    int targetIndex = -1;
    if (!oldKey.isEmpty()) {
        for (int index = 0; index < newView.size(); ++index) {
            if (newView.at(index).toObject()["key"].toString() == oldKey) {
                targetIndex = index;
                break;
            }
        }
    }
    if (targetIndex < 0) {
        targetIndex = oldViewIndex >= 0 ? std::clamp(oldViewIndex, 0, int(newView.size()) - 1) : 0;
    }

    const int targetRow = targetIndex % 8;
    offsets[lane] = (targetIndex / 8) * 8;
    rowMemory[lane] = targetRow;
    if (!activeLane) {
        return;
    }

    playContext = newView;
    const int physical = physicalSlots[lane].value(targetRow, -1);
    selectedPhysical = physical;
    if (physical >= 0) {
        if (!frame.isEmpty()) {
            frame["selected"] = physical;
        }
        emit selectionRequested(physical, {});
    }

    const auto targetItem = newView.at(targetIndex).toObject();
    const auto targetKey = targetItem.value("key").toString();
    if (current.isEmpty() || targetKey != current.value("key").toString()) {
        choose(targetItem);
        return;
    }

    // 同一条目仍在当前视图中：原地刷新元数据，避免重置封面、百科或详情加载状态。
    auto updated = targetItem;
    if (current.value("kind") == "song") {
        if (updated.value("wiki").toString().isEmpty() && !current.value("wiki").toString().isEmpty()) {
            updated["wiki"] = current.value("wiki");
        }
        if (updated.value("description").toString().isEmpty() &&
            !current.value("description").toString().isEmpty()) {
            updated["description"] = current.value("description");
        }
    }
    if (updated.value("date").toString().isEmpty() && !current.value("date").toString().isEmpty()) {
        updated["date"] = current.value("date");
    }
    if (current.value("special").toBool()) {
        updated["special"] = true;
    }
    current = updated;
    if (details.contains(targetKey)) {
        details[targetKey] = updated;
    }
}

/** 停留刷新：绕过元数据缓存拉取最新个人列表，在成功返回后再替换现有内容。 */
void MusicLibrary::refreshPersonalInPlace(int lane) {
    if (isLocal() || isSiren() || uid.isEmpty() || lane < 1 || lane >= 5 || personalLoading || writeLoading ||
        accountLoading || restoringAccount) {
        return;
    }
    if (lane == 4 && !ProviderRegistry::instance().capability(provider, "likedAlbums", false)) {
        return;
    }
    personalLoading = true;
    m_sourceErrors[lane].clear();
    const auto token = m_accountGeneration;
    const auto user = uid;
    const auto alive = valid(token, &m_accountGeneration);
    changed();
    if (lane == 1 &&
        ProviderRegistry::instance().descriptor(provider)["library"].toObject()["likedModel"].toString() ==
            "likedIDs") {
        api.call(
            "likedIDs", {user},
            [this, lane, user, alive](MusicReply result) {
                if (uid != user) {
                    return;
                }
                if (!result.ok()) {
                    completePersonal(lane, result.error);
                    return;
                }
                const auto ids = result.value.toArray();
                const auto chunk = MusicData::slice(ids, 0, 100);
                if (chunk.isEmpty()) {
                    replaceLikedIDs(ids);
                    likedCursor = 0;
                    totals[1] = 0;
                    hasMore[1] = false;
                    replaceSourceList(1, {});
                    completePersonal(lane);
                    return;
                }
                api.call(
                    "songs", {QJsonValue(chunk)},
                    [this, lane, user, ids, chunk](MusicReply songsResult) {
                        if (uid != user) {
                            return;
                        }
                        if (!songsResult.ok()) {
                            completePersonal(lane, songsResult.error);
                            return;
                        }
                        replaceLikedIDs(ids);
                        likedCursor = int(chunk.size());
                        totals[1] = int(ids.size());
                        hasMore[1] = likedCursor < ids.size();
                        replaceSourceList(
                            1, MusicData::unique({}, MusicData::ordered(chunk, songsResult.value.toArray())));
                        completePersonal(lane);
                    },
                    alive);
            },
            alive, true);
        return;
    }
    QString operation;
    QJsonArray arguments;
    if (lane == 1) {
        operation = "likedSongs";
        arguments = {0};
    } else if (lane == 4) {
        operation = "likedAlbums";
        arguments = {0};
    } else {
        operation = "userPlaylists";
        arguments = {user};
    }
    api.call(
        operation, arguments,
        [this, lane, user](MusicReply result) {
            if (uid != user) {
                return;
            }
            if (!result.ok()) {
                completePersonal(lane, result.error);
                return;
            }
            const auto page = result.value.toObject();
            const auto items = page["items"].toArray();
            if (lane == 1) {
                likedCursor = page["rawCount"].toInt();
                const auto nextList = MusicData::unique({}, items);
                QJsonArray ids;
                for (const auto &value : nextList) {
                    ids.append(value.toObject()["id"]);
                }
                replaceLikedIDs(ids);
                totals[1] = page["total"].toInt();
                hasMore[1] = page["more"].toBool();
                replaceSourceList(1, nextList);
            } else if (lane == 4) {
                albumCursor = page["rawCount"].toInt();
                const auto nextList = MusicData::unique({}, items);
                totals[4] = std::max(page["total"].toInt(), int(nextList.size()));
                hasMore[4] = page["more"].toBool();
                replaceSourceList(4, nextList);
            } else {
                playlistCursor = page["rawCount"].toInt();
                QJsonArray owned;
                QJsonArray collected;
                for (const auto &value : items) {
                    if (value.toObject()["creatorID"] == user) {
                        owned.append(value);
                    } else {
                        collected.append(value);
                    }
                }
                const auto nextOwned = MusicData::unique({}, owned);
                const auto nextCollected = MusicData::unique({}, collected);
                totals[2] = int(nextOwned.size());
                totals[3] = int(nextCollected.size());
                hasMore[2] = page["more"].toBool();
                hasMore[3] = page["more"].toBool();
                replaceSourceList(2, nextOwned);
                replaceSourceList(3, nextCollected);
            }
            completePersonal(lane);
            if (page["incomplete"].toBool()) {
                status = QStringLiteral("已读取部分歌单，上游未提供可靠的后续页，请稍后刷新");
                changed();
            }
        },
        alive, true);
}

/** 串行读回当前远程个人库，清理旧缓存与分页游标。 */
void MusicLibrary::refreshPersonal(int lane) {
    cancelPersonalRefresh();
    if (isLocal() || isSiren() || uid.isEmpty() || lane < 1 || lane >= 5 || personalLoading || writeLoading ||
        accountLoading) {
        return;
    }
    host->invalidateMetadata();
    const auto reset = [this](int source) {
        lists[source] = {};
        totals[source] = 0;
        hasMore[source] = true;
    };
    reset(lane);
    if (lane == 1) {
        likedCursor = 0;
        clearLikedIDs();
    } else if (lane == 4) {
        albumCursor = 0;
    } else {
        reset(2);
        reset(3);
        playlistCursor = 0;
    }
    loadMoreSource(lane);
}

void MusicLibrary::selectResult(int index, int lane, bool open) {
    if (lane < 0 || lane >= 5 || index < 0 || index >= lists[lane].size()) {
        return;
    }
    if (open && openArchiveCollection(lists[lane].at(index).toObject())) {
        return;
    }
    if (directory) {
        leaveDirectory(false);
    }
    auto viewIndex = index;
    if (groupLane == lane) {
        viewIndex = groupIndices.indexOf(index);
        if (viewIndex < 0) {
            groupLane = -1;
            viewIndex = index;
        }
    }
    offsets[lane] = viewIndex / 8 * 8;
    selectedPhysical = -1;
    // 点击结果列表时同步播放上下文
    playContext = sourceItems(lane);
    const auto physical = physicalSlots[lane].value(viewIndex % 8, -1);
    emit selectionRequested(physical, {});
    const auto mode = open && lists[lane].at(index).toObject()["kind"] == "song" ? "detail" : "archive";
    emit modeRequested(mode);
    frame["mode"] = mode;
    observe(physical);
    if (open && current.value("kind") != "song") {
        enterDirectory(current);
    }
}

/** 选中资料库中的指定序号，并把该序号所在槽位移入场景窗口。 */
void MusicLibrary::selectLibraryIndex(int index) {
    if (directory) {
        // 任意距离的列表跳转使用目标槽位的就近映射，不伪造单行导航增量。
        selectDirectory(index, "archive", {});
        return;
    }
    const int lane = selectedLane;
    const auto items = sourceItems(lane);
    if (index < 0 || index >= items.size()) {
        return;
    }
    // 分组视图的序号先翻译为原列表序号，再复用结果选择的物理窗口映射。
    const int rawIndex = groupLane == lane ? groupIndices.value(index, -1) : index;
    selectResult(rawIndex, lane, false);
}

void MusicLibrary::next(int direction) {
    if (directory) {
        navigateDirectory(direction, "row");
        return;
    }
    const auto row = int(physicalSlots[selectedLane].indexOf(selectedPhysical));
    const auto count = int(sourceItems(selectedLane).size());
    if (row < 0 || count == 0) {
        return;
    }
    const auto absolute = wrap(offsets[selectedLane] + row, count);
    const auto raw = absolute + direction;
    if (raw >= count && hasMore[selectedLane] && groupLane != selectedLane) {
        loadMoreSource(selectedLane);
        return;
    }
    const auto next = wrap(raw, count);
    const auto target = wrap(row + direction, 8);
    offsets[selectedLane] = next - target;
    emit navigationRequested("row", direction);
    selectedPhysical = -1;
    changed();
}

/** 收束串行个人库请求，并接续等待期间用户最后选择的栏目，失败不自动重试。 */
void MusicLibrary::completePersonal(int lane, QString error) {
    personalLoading = false;
    m_sourceErrors[lane] = error;
    if (lane == 2 || lane == 3) {
        m_loginPlaylistCatalogReady = error.isEmpty();
        m_sourceErrors[2] = error;
        m_sourceErrors[3] = error;
    }
    status = error.isEmpty() ? QStringLiteral("已读取个人音乐") : error;
    const auto selectedPlaylists = (lane == 2 || lane == 3) && (selectedLane == 2 || selectedLane == 3);
    if (error.isEmpty() && (selectedLane == lane || selectedPlaylists) && current.isEmpty()) {
        selectedPhysical = -1;
        observe(frame["selected"].toInt(physicalSlots[selectedLane].value(0, -1)));
    }
    const auto pending = m_pendingLane;
    m_pendingLane = -1;
    const auto samePlaylists = (lane == 2 || lane == 3) && (pending == 2 || pending == 3);
    if (pending > 0 && pending != lane && !samePlaylists && lists[pending].isEmpty()) {
        loadMoreSource(pending);
    }
    if (lane == 1 && m_playLiked) {
        m_playLiked = false;
        if (error.isEmpty() && selectedLane == 1 && !directory) {
            playDirectory();
        }
    }
    changed();
}

void MusicLibrary::loadLikedIDs(int lane, quint64 token, QString user) {
    const auto alive = valid(token, &m_accountGeneration);
    const auto fetch = [this, lane, user, alive](QJsonArray ids) {
        const auto chunk = MusicData::slice(ids, likedCursor, 100);
        api.call(
            "songs", {QJsonValue(chunk)},
            [this, lane, user, ids, chunk](MusicReply result) {
                if (uid != user) {
                    return;
                }
                if (!result.ok()) {
                    completePersonal(lane, result.error);
                    return;
                }
                replaceLikedIDs(ids);
                likedCursor += chunk.size();
                lists[1] = MusicData::unique(lists[1], MusicData::ordered(chunk, result.value.toArray()));
                totals[1] = int(ids.size());
                hasMore[1] = likedCursor < ids.size();
                completePersonal(lane);
            },
            alive);
    };
    if (likedIDs) {
        fetch(*likedIDs);
    } else {
        api.call(
            "likedIDs", {user},
            [this, lane, fetch](MusicReply result) {
                if (!result.ok()) {
                    completePersonal(lane, result.error);
                    return;
                }
                fetch(result.value.toArray());
            },
            alive);
    }
}

void MusicLibrary::loadMoreSource(int lane) {
    if (isLocal()) {
        return;
    }
    if (lane < 0 || lane >= 5) {
        return;
    }
    if (isSiren()) {
        if (lane == 0) {
            search(keyword, {}, true);
        } else {
            loadSirenSource(lane);
        }
        return;
    }
    if (lane == 4 && !ProviderRegistry::instance().capability(provider, "likedAlbums", false)) {
        hasMore[4] = false;
        status = QStringLiteral("此来源未提供收藏专辑，此栏目已禁用");
        changed();
        return;
    }
    if (lane > 0 && (restoringAccount || personalLoading)) {
        m_pendingLane = lane;
        changed();
        return;
    }
    if (!hasMore[lane]) {
        return;
    }
    if (lane == 0) {
        search(keyword, {}, true);
        return;
    }
    if (!m_accountError.isEmpty() && host->authenticated()) {
        m_pendingLane = lane;
        restoreAccount();
        return;
    }
    if (uid.isEmpty()) {
        status = QStringLiteral("请登录") + providerName();
        changed();
        return;
    }
    personalLoading = true;
    m_sourceErrors[lane].clear();
    const auto token = m_accountGeneration;
    const auto user = uid;
    changed();
    if (lane == 1 &&
        ProviderRegistry::instance().descriptor(provider)["library"].toObject()["likedModel"].toString() ==
            "likedIDs") {
        loadLikedIDs(lane, token, user);
        return;
    }
    QString operation;
    QJsonArray arguments;
    if (lane == 1) {
        operation = "likedSongs";
        arguments = {likedCursor};
    } else if (lane == 4) {
        operation = "likedAlbums";
        arguments = {albumCursor};
    } else {
        operation = "userPlaylists";
        arguments = {user};
    }
    api.call(
        operation, arguments,
        [this, lane, user](MusicReply result) {
            if (uid != user) {
                return;
            }
            if (!result.ok()) {
                completePersonal(lane, result.error);
                return;
            }
            const auto page = result.value.toObject();
            const auto items = page["items"].toArray();
            if (lane == 1) {
                likedCursor += page["rawCount"].toInt();
                lists[1] = MusicData::unique(lists[1], items);
                QJsonArray ids;
                for (const auto &value : lists[1]) {
                    ids.append(value.toObject()["id"]);
                }
                replaceLikedIDs(ids);
                totals[1] = page["total"].toInt();
                hasMore[1] = page["more"].toBool();
            } else if (lane == 4) {
                albumCursor += page["rawCount"].toInt();
                lists[4] = MusicData::unique(lists[4], items);
                totals[4] = std::max(page["total"].toInt(), int(lists[4].size()));
                hasMore[4] = page["more"].toBool();
            } else {
                playlistCursor += page["rawCount"].toInt();
                QJsonArray owned;
                QJsonArray collected;
                for (const auto &value : items) {
                    if (value.toObject()["creatorID"] == user) {
                        owned.append(value);
                    } else {
                        collected.append(value);
                    }
                }
                lists[2] = MusicData::unique(lists[2], owned);
                lists[3] = MusicData::unique(lists[3], collected);
                for (const auto index : {2, 3}) {
                    totals[index] = int(lists[index].size());
                    hasMore[index] = page["more"].toBool();
                }
            }
            completePersonal(lane);
            if (page["incomplete"].toBool()) {
                status = QStringLiteral("已读取部分歌单，上游未提供可靠的后续页，请稍后刷新");
                changed();
            }
        },
        valid(token, &m_accountGeneration));
}

void MusicLibrary::loadTrackPage(int start) {
    if (isLocal()) {
        return;
    }
    if (current.isEmpty() || trackLoad || start + 3 < tracks.size() || trackCursor >= trackIDs.size()) {
        return;
    }
    trackLoad = true;
    const auto ids = MusicData::slice(trackIDs, trackCursor, 100);
    api.call(
        "songs", {QJsonValue(ids)},
        [this, ids](MusicReply result) {
            if (result.ok()) {
                trackCursor += ids.size();
                tracks = MusicData::unique(tracks, MusicData::ordered(ids, result.value.toArray()));
            } else {
                status = result.error;
            }
            trackLoad = false;
            changed();
        },
        valid(m_selectionGeneration, &m_selectionGeneration));
}

void MusicLibrary::sameAlbum() {
    if (isLocal()) {
        tracks = local->tracks({{"kind", "album"}, {"id", current.value("albumID")}});
        albumLoaded = true;
        changed();
        return;
    }
    const auto song = current;
    if (song["kind"] != "song" || detailLoading || song["albumID"].toString().isEmpty() || albumLoaded) {
        return;
    }
    albumLoaded = true;
    trackLoad = true;
    api.call(
        "detail",
        {MusicData::item("album", song["albumID"].toString(), song["album"].toString(),
                         song["artist"].toString(), provider)},
        [this](MusicReply result) {
            trackLoad = false;
            if (result.ok()) {
                const auto values = result.value.toArray();
                const auto album = values.at(0).toObject();
                current["description"] = album["description"];
                current["date"] = album["date"];
                tracks = values.at(1).toArray();
                trackIDs = values.at(2).toArray();
                trackCursor = MusicData::cursor(tracks, trackIDs);
            } else {
                albumLoaded = false;
                status = result.error;
            }
            changed();
        },
        valid(m_selectionGeneration, &m_selectionGeneration));
}

void MusicLibrary::loadSongWiki() {
    if (isLocal()) {
        return;
    }
    wantsSongDetails = true;
    const auto value = current;
    if (value["kind"] != "song" || detailLoading || !value["wiki"].toString().isEmpty()) {
        return;
    }
    const auto token = m_selectionGeneration;
    const auto wikiToken = ++m_wikiGeneration;
    const auto selected = valid(token, &m_selectionGeneration);
    const auto wiki = valid(wikiToken, &m_wikiGeneration);
    api.call(
        "wiki", {value["id"]},
        [this, value](MusicReply result) {
            if (result.ok()) {
                current["wiki"] = result.value;
                details[value["key"].toString()] = current;
            } else {
                status = QStringLiteral("百科暂不可读取：") + result.error;
            }
            changed();
        },
        [selected, wiki] { return selected() && wiki(); });
}

/**
 * 播放当前单曲。
 * 用当前单曲所在的歌曲列表替换播放队列；未加载的 ID 由队列模块补全，不会生成占位曲目。
 */
void MusicLibrary::play(bool byUser) {
    if (byUser) {
        m_sourcePlayback.reset();
        if (desktopArchiveViewing() && directory && !directoryInfo) {
            if (frame["mode"] == "archive") {
                archiveSelectTrack(directory->index, true);
                return;
            }
        }
    }
    if (current.value("kind") != "song") {
        status = QStringLiteral("请先选择一首歌曲");
        changed();
        return;
    }
    const bool replaceQueue = byUser && host->preference("single-play-mode") != "append";
    if (!replaceQueue) {
        player.play(current);
        return;
    }
    if (directory) {
        const auto songs = directory->orderedSongs();
        const auto selected = PlaybackQueue::identity(current);
        const auto position = std::find_if(songs.cbegin(), songs.cend(), [&selected](const auto &value) {
            return PlaybackQueue::identity(value.toObject()) == selected;
        });
        if (position != songs.cend()) {
            playDirectoryIndex(int(position - songs.cbegin()));
            return;
        }
    }
    const auto source = currentSource();
    rememberArchivePlaybackSource(nullptr);
    player.play(current, source.items);
    player.loadQueue(source.ids, source.items);
}

/** 从歌单标题直接播放；异步响应受选择代数隔离，队列仍按来源 ID 完整补齐。 */
void MusicLibrary::playCollection(QJsonObject value) {
    m_sourcePlayback.reset();
    if (value["kind"] != "playlist" && value["kind"] != "album") {
        return;
    }
    const auto start = [this, value](QJsonArray songs, QJsonArray ids) {
        if (songs.isEmpty()) {
            status = "歌单暂无可播放曲目";
            changed();
            return;
        }
        if (desktopArchiveEnabled()) {
            auto folder = std::make_shared<MusicDirectory>();
            folder->item = value;
            folder->songs = songs;
            folder->ids = ids;
            folder->cursor = MusicData::cursor(songs, ids);
            rememberArchivePlaybackSource(folder);
        }
        player.play(songs.first().toObject(), songs);
        player.loadQueue(ids, songs);
    };
    // 标题播放不能作废当前详情请求，否则其 loading 状态可能无法收束。
    const auto token = ++m_collectionPlayGeneration;
    const auto latest = valid(token, &m_collectionPlayGeneration);
    const auto selected = valid(m_selectionGeneration, &m_selectionGeneration);
    const auto alive = [latest, selected] { return latest() && selected(); };
    if (isLocal()) {
        start(local->tracks(value), {});
        return;
    }
    if (isSiren() && value["localCollection"].toBool() && collections) {
        const auto ids = QJsonArray::fromStringList(collections->tracks(value["id"].toString()));
        api.call(
            "songs", {QJsonValue(MusicData::slice(ids, 0, 1))},
            [this, start, ids](MusicReply reply) {
                if (reply.ok()) {
                    start(reply.value.toArray(), ids);
                } else {
                    status = "读取歌单失败：" + reply.error;
                    changed();
                }
            },
            alive);
        return;
    }
    api.call(
        "detail", {value},
        [this, start](MusicReply reply) {
            if (!reply.ok()) {
                status = "读取歌单失败：" + reply.error;
                changed();
                return;
            }
            const auto result = reply.value.toArray();
            start(result.at(1).toArray(), result.at(2).toArray());
        },
        alive);
}

/** 从发现页档案卡片播放全部 */
void MusicLibrary::playArchive(QJsonObject value) {
    m_sourcePlayback.reset();
    m_playLiked = false;
    if (value["kind"] == "artist") {
        enterDirectory(value, true);
        return;
    }
    // 新的集合播放入口显式作废仍在分页的旧歌手请求，避免迟到结果覆盖当前队列。
    if (directoryLoading) {
        ++m_directoryGeneration;
        if (directory) {
            directory->playArtistWhenLoaded = false;
        }
        directoryLoading = false;
    }
    playCollection(value);
}

/** 当前单曲所在的歌曲列表；目录外优先使用选中上下文。 */
MusicLibrary::QueueSource MusicLibrary::currentSource() const {
    auto source = directorySource();
    const auto id = current.value("id").toString();
    const bool loaded = MusicData::indexOfId(source.items, id) >= 0;
    const bool listed = !source.ids.isEmpty() && source.ids.contains(QJsonValue(id));
    if (loaded || listed) {
        return source;
    }
    if (!playContext.isEmpty() && MusicData::indexOfId(playContext, id) >= 0) {
        return {QJsonArray{}, playContext};
    }
    return {QJsonArray{}, libraryItems()};
}

/** 目录或喜欢列表的完整 ID 顺序与已加载曲目。 */
MusicLibrary::QueueSource MusicLibrary::directorySource() const {
    QueueSource source;
    if (directory) {
        source.items = directory->orderedSongs();
        if (directory->sortField == "none") {
            if (directory->sortDescending) {
                for (auto index = directory->ids.size(); index > 0; --index) {
                    source.ids.append(directory->ids.at(index - 1));
                }
            } else {
                source.ids = directory->ids;
            }
            return source;
        }
        QSet<QString> loaded;
        for (const auto &song : source.items) {
            const auto id = song.toObject()["id"].toString();
            source.ids.append(id);
            loaded.insert(id);
        }
        for (const auto &id : directory->ids) {
            if (!loaded.contains(id.toString())) {
                source.ids.append(id);
            }
        }
        return source;
    }
    if (isSiren() && selectedLane == 3) {
        source.items = lists[3];
        for (const auto &value : lists[3]) {
            source.ids.append(value.toObject()["id"]);
        }
        return source;
    }
    if (selectedLane == 1) {
        source.items = lists[1];
        if (likedIDs) {
            source.ids = *likedIDs;
        }
    }
    return source;
}

/** 一键播放 */
void MusicLibrary::playDirectory(bool includeAllSongSources) {
    m_sourcePlayback.reset();
    if (directory && directory->artistSongsPaged && directory->artistSongsMore) {
        directory->playArtistWhenLoaded = true;
        loadDirectoryPage();
        return;
    }
    // 原桌面入口保留来源限制；手机标题按钮可以播放任意纯歌曲来源。
    if (!directory && !includeAllSongSources && selectedLane != 1 && !(isSiren() && selectedLane == 3)) {
        return;
    }
    const auto items = includeAllSongSources ? libraryItems() : QJsonArray();
    if (!directory && !items.isEmpty() && items.first().toObject()["kind"] != "song") {
        return;
    }
    // 补全喜欢的歌曲后再播放
    if (!directory && selectedLane == 1 && !isLocal() && hasMore[1]) {
        m_playLiked = true;
        loadMoreSource(1);
        return;
    }
    auto source = directorySource();
    if (source.items.isEmpty() && !directory && includeAllSongSources) {
        if (selectedLane == 0 && groupLane != 0 && hasMore[0]) {
            // 搜索来源没有完整 ID 清单，先沿原分页接口补齐，不能把当前页冒充全部。
            m_sourcePlayback = SourcePlayback{
                0, m_accountGeneration, m_generation, m_selectionGeneration, searchCursor, false};
            continueSourcePlayback();
            return;
        }
        source.items = items;
    }
    if (source.items.isEmpty()) {
        return;
    }
    const auto first = source.items.first().toObject();
    if (directory) {
        if (desktopArchiveViewing() && frame["mode"] == "archive") {
            archiveSelectTrack(0, false);
        }
        playDirectoryTrack(first, source, true);
        return;
    }
    rememberArchivePlaybackSource(nullptr);
    player.play(first, source.items);
    player.loadQueue(source.ids, source.items);
}

/** 补齐没有完整 ID 清单的搜索来源；换查询、账号或选择后放弃旧的播放意图。 */
void MusicLibrary::continueSourcePlayback() {
    if (!m_sourcePlayback) {
        return;
    }
    auto &pending = *m_sourcePlayback;
    if (pending.account != m_accountGeneration || pending.search != m_generation ||
        pending.selection != m_selectionGeneration || directory || selectedLane != pending.lane ||
        groupLane == pending.lane) {
        m_sourcePlayback.reset();
        return;
    }
    if (sourceLoading()) {
        return;
    }
    if (pending.awaitingPage && searchCursor <= pending.cursor && hasMore[pending.lane]) {
        // 错误或空页不能反复请求同一页，也不能把不完整结果作为播放全部交付。
        m_sourcePlayback.reset();
        status = "无法补齐全部曲目，请稍后重试";
        changed();
        return;
    }
    if (hasMore[pending.lane]) {
        pending.cursor = searchCursor;
        pending.awaitingPage = true;
        loadMoreSource(pending.lane);
        if (m_sourcePlayback) {
            m_sourcePlayback->search = m_generation;
        }
        return;
    }
    const auto songs = sourceItems(pending.lane);
    m_sourcePlayback.reset();
    if (songs.isEmpty()) {
        return;
    }
    QJsonArray ids;
    for (const auto &song : songs) {
        ids.append(song.toObject()["id"]);
    }
    player.play(songs.first().toObject(), songs);
    player.loadQueue(ids, songs);
}

void MusicLibrary::playOfficial(QJsonObject value) {
    if (!PlatformFeatures::OfficialPlayback) {
        return;
    }
    if (isLocal()) {
        return;
    }
    if (value.isEmpty()) {
        value = current;
    }
    if (value["kind"] != "song") {
        return;
    }
    if (value["provider"].toString(provider) != provider) {
        host->open(sourceURL(value));
        return;
    }
    const auto playback = ProviderRegistry::instance().externalPlayback(provider);
    if (playback["type"].toString() != "url-scheme" || playback["scheme"].toString().isEmpty()) {
        host->open(sourceURL(value));
        return;
    }
    host->playOfficial(value["id"].toString(), [owner = QPointer(this)](QString message) {
        if (owner) {
            owner->status = message;
            owner->changed();
        }
    });
}

QString MusicLibrary::sourceURL(QJsonObject value) const {
    if (isLocal()) {
        return {};
    }
    if (value.isEmpty()) {
        value = current;
    }
    if (value.isEmpty()) {
        return {};
    }
    const auto source = value["provider"].toString(provider);
    const auto links = ProviderRegistry::instance().descriptor(source)["links"].toObject();
    const auto templates = links["webTemplates"].toObject();
    auto kind = value["kind"].toString();
    if (kind == "playlist" && value["chart"].toBool() && templates.contains("chart")) {
        kind = "chart";
    }
    auto target = templates[kind].toString(templates["home"].toString());
    if (target.isEmpty()) {
        return {};
    }
    return target.replace("{id}",
                          QString::fromLatin1(QUrl::toPercentEncoding(value["id"].toString(), "!'()*")));
}
