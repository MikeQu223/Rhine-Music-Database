#include "NativeScene.h"
#include "SceneLifetimePolicy.h"
#include "NativeViewer.h"
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <algorithm>
#include <cmath>
#include <limits>

namespace {
int wrap(int value, int count) {
    return count > 0 ? (value % count + count) % count : 0;
}
int nearest(int value, int center, int period) {
    return value + int(std::floor(double(center - value + period / 2.0) / period)) * period;
}
int nearestCopy(int value, double center, int period) {
    return value + int(std::round((center - value) / period)) * period;
}
}

QJsonObject NativeScene::read(QString path) {
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly)) {
        return {};
    }
    return QJsonDocument::fromJson(file.readAll()).object();
}

/** 原生场景只读取模型元数据与测量关键帧；几何由 QRhi 和拾取器按需加载。 */
NativeScene::NativeScene(QString root)
    : m_root(root), m_appearance(read(root + "/archive-cassette.json")),
      m_boot(read(":/animation/boot-tracks.json")), m_picking(root) {
    const auto content = read(root + "/slots.json");
    const auto columns = content["columns"].toArray();
    const auto records = content["records"].toArray();
    for (int lane = 0; lane < std::min(5, int(columns.size())); ++lane) {
        for (int index = 0; index < records.size(); ++index) {
            if (records.at(index).toObject()["category"] == columns.at(lane)) {
                m_columns[lane].append(index);
            }
        }
        if (!m_columns[lane].isEmpty()) {
            m_memories[lane] = m_columns[lane].first();
        }
    }
    if (m_appearance.actorTemplate.isEmpty() || m_columns[0].isEmpty()) {
        failure = "Missing native scene assets";
        return;
    }
    m_viewer = std::make_unique<NativeViewer>(root);
    m_actor.position = cellPosition(m_actor.cell);
    m_view = Matrix::camera(m_eye, m_aim).inverse();
    m_projection = Matrix::perspective(m_fov, m_width / m_height, 5, 300);
    m_aoProjection = Matrix::perspective(34, m_width / m_height, 5, 300);
    select(0);
    setMode("boot");
}
NativeScene::~NativeScene() = default;
bool NativeScene::ready() const {
    return failure.isEmpty();
}
int NativeScene::selection() const {
    return m_selected;
}

NativeScene::Cell NativeScene::fileLocation(int index) const {
    for (int lane = 0; lane < 5; ++lane) {
        const auto row = m_columns[lane].indexOf(index);
        if (row >= 0) {
            return {lane, 12 + int(row)};
        }
    }
    return {2, 12};
}
int NativeScene::fileAt(Cell cell) const {
    const auto &files = m_columns[wrap(cell.lane, 5)];
    return files.value(wrap(cell.row - 12, files.size()));
}
NativeScene::Vector NativeScene::cellPosition(Cell cell) const {
    return {(cell.lane - 2) * 5.2, -4.6, (cell.row - 15.5) * 0.62};
}
void NativeScene::pulse(Cell cell) {
    m_pulses.append({cell, m_clock});
    if (m_pulses.size() > 6) {
        m_pulses.remove(0, m_pulses.size() - 6);
    }
}

/** 切换只复制活动卡片根状态；反向选中尚在归位的卡片时继续其真实速度与角度。 */
void NativeScene::select(int index, QJsonObject navigation) {
    m_changed = true;
    if (archiveLayout() || decorativeArchive() || index < 0 || index >= 40) {
        return;
    }
    if (!m_navigating) {
        resetPointer();
    }
    m_hover.reset();
    m_lastInteraction = m_clock;
    const auto canonical = fileLocation(index);
    auto cell = canonical;
    if (m_looping) {
        const auto explicitCell = navigation["cell"].toObject();
        if (!explicitCell.isEmpty()) {
            cell = {explicitCell["lane"].toInt(), explicitCell["row"].toInt()};
        } else {
            const auto &files = m_columns[canonical.lane];
            cell.row = nearest(canonical.row, m_actor.cell.row, files.size());
            const auto axis = navigation["axis"].toString();
            if (axis == "row") {
                cell.lane = m_actor.cell.lane;
                cell.row = m_actor.cell.row + navigation["direction"].toInt();
            } else {
                cell.lane = axis == "lane" ? m_actor.cell.lane + navigation["direction"].toInt()
                                           : nearest(canonical.lane, m_actor.cell.lane, 5);
            }
        }
    }
    m_selected = index;
    m_memories[canonical.lane] = index;
    selectCell(cell);
}

void NativeScene::selectCell(Cell cell) {
    const bool changed = cell != m_actor.cell;
    if (m_looping && changed && m_actor.lift.value > 0.0001) {
        auto old = m_actor;
        if (!m_archiveEnabled && !showsArchiveSpineTitles()) {
            old.spineItem = m_archiveSlotSpines.value(fileAt(old.cell));
        }
        old.id = m_nextActor++;
        old.returningFromDetail = archiveLayout() && old.lift.value > 0.70 && !old.musicKey.isEmpty();
        old.returnY = old.rotation.y != 0 ? std::optional<double>(old.position.y) : std::nullopt;
        old.quality = SceneMotion::smooth(old.lift.value / 0.4);
        old.clarity = m_reduced ? m_targetDetail : m_decryption.clarity;
        old.theme = m_theme.sample(archiveStableCell(old.cell), m_clock);
        old.age = 0;
        // E04：同一格只留一份归位。快速来回时同一张卡会被复制多次，它们位置完全重合，
        // 却各自建标签/封面、各自展开部件——这是"活跃资源"被放大的直接来源。
        for (int index = m_returning.size() - 1; index >= 0; --index) {
            if (m_returning[index].cell == old.cell) {
                m_returning.removeAt(index);
            }
        }
        m_returning.append(old);
        m_actor.lift = {};
    }
    m_actor.cell = cell;
    if (changed) {
        m_decryption.select();
        m_rotation = 0;
        m_actor.returnY.reset();
    }
    const auto returning = std::find_if(m_returning.begin(), m_returning.end(),
                                        [cell](const Actor &actor) { return actor.cell == cell; });
    if (returning != m_returning.end()) {
        m_actor.lift = returning->lift;
        m_rotation = returning->rotation.y;
        m_actor.returnY = returning->returnY;
        m_decryption.select(returning->clarity);
        m_returning.erase(returning);
    } else if (archiveLayout()) {
        // 俯瞰确认切到已抬升的预览唱片时接管其弹簧状态，避免先归零再弹起。
        const auto lift = m_archivePreviewLifts.find(archiveStableCell(cell));
        if (lift != m_archivePreviewLifts.end()) {
            m_actor.lift = lift.value();
            m_archivePreviewLifts.erase(lift);
        }
    }
    pulse(cell);
    m_targetRotation = 0;
}
void NativeScene::navigate(QString axis, int direction) {
    if (archiveLayout() || decorativeArchive()) {
        return;
    }
    const auto location = fileLocation(m_selected);
    if (axis == "lane") {
        select(m_memories[wrap(location.lane + direction, 5)], {{"axis", axis}, {"direction", direction}});
    } else {
        const auto &files = m_columns[location.lane];
        const auto index = wrap(files.indexOf(m_selected) + direction, files.size());
        select(files.at(index), {{"axis", "row"}, {"direction", direction}});
    }
}
void NativeScene::setMode(QString mode) {
    m_changed = true;
    m_sceneFreeze.reset();
    const bool fromBoot = m_mode == "boot";
    m_mode = mode;
    resetPointer();
    if (mode != "archive") {
        setArchiveGesture(false);
        m_archiveIndexHover.reset();
        m_archiveIndexHits.clear();
    }
    if (archiveLayout() && (m_mode != "detail" || m_actor.cell != m_archiveCell)) {
        if (fromBoot && mode == "detail") {
            // Rebase the rails to the real rack without moving the extracted disc on screen.
            const auto shift = cellPosition(m_archiveCell) - cellPosition(m_actor.cell);
            m_columnCamera.value += shift.x;
            m_rail.value -= shift.z;
            m_laneFocus.value += m_archiveCell.lane - m_actor.cell.lane;
            m_shoulder.value += m_archiveCell.row - m_actor.cell.row;
        }
        m_actor.cell = m_archiveCell;
        m_actor.musicKey = archiveSong(m_archiveCell, true)["key"].toString();
    }
    m_hover.reset();
    if (mode == "detail") {
        m_decryption.enter(m_scanBlend > 0.9 && m_decryption.clarity > 0.999);
    } else {
        m_decryption.leave();
    }
    if (mode == "boot") {
        m_decryption.select();
        m_bootStart = m_clock - 1.76;
    }
    m_looping = mode != "boot";
    if (!m_looping) {
        if (m_archiveEnabled) {
            m_rackSpineMetadata.reset();
            m_archiveCell.lane = canonicalArchiveLane(m_archiveCell.lane);
            m_archiveLift.clear();
            m_archivePreviewLifts.clear();
            m_overviewLightInitialized = false;
            m_archiveCommitOffset.reset();
        }
        m_actor.cell = fileLocation(m_selected);
        m_origin = {};
        m_returning.clear();
    }
    m_lastInteraction = m_clock;
    m_targetReveal = mode == "boot" ? 0 : 1;
    m_targetDetail = mode == "detail" ? 1 : 0;
    m_dragging = false;
    if (mode != "detail") {
        m_targetRotation = 0;
        if (m_rotation != 0) {
            m_actor.returnY = m_actor.position.y;
        }
    } else {
        m_actor.returnY.reset();
    }
}
void NativeScene::setGlassCase(bool requested) {
    m_glassCaseRequested = requested;
    const bool enabled = requested && m_theme.target == 1;
    if (enabled == m_glassCase || !ready()) {
        return;
    }
    const QString modelRoot = enabled ? m_root + "/glass" : m_root;
    SceneAppearance appearance(read(modelRoot + "/archive-cassette.json"));
    if (appearance.actorTemplate.isEmpty()) {
        qWarning() << "Missing record case at" << modelRoot;
        return;
    }
    m_appearance = std::move(appearance);
    m_picking.setRoot(modelRoot);
    m_viewer->setRoot(modelRoot, enabled);
    m_glassCase = enabled;
    if (enabled) {
        // 切换网格时直接落在深色端，避免新盒体出现在主题过渡的浅色帧里。
        m_theme.set(true, m_clock, archiveStableCell(m_actor.cell), true);
    }
    m_changed = true;
}
void NativeScene::theme(bool dark) {
    m_changed = true;
    m_theme.set(dark, m_clock, archiveStableCell(m_actor.cell));
    setGlassCase(m_glassCaseRequested);
}
void NativeScene::reduced(bool value) {
    m_changed = true;
    if (value && !m_reduced) {
        resetPointer();
        m_pointer = {};
        m_pulses.clear();
        m_idleGain = 0;
        for (auto &actor : m_returning) {
            actor.clarity = 0;
        }
    }
    m_reduced = value;
    m_viewer->reduced(value);
}
void NativeScene::resize(double width, double height) {
    m_changed = true;
    m_width = std::max(1.0, width);
    m_height = std::max(1.0, height);
    m_aoProjection = m_projection;
    m_projection = Matrix::perspective(m_fov, m_width / m_height, 5, 300);
    m_viewer->resize(m_width, m_height);
}
void NativeScene::energyIdle(bool value) {
    m_energyIdle = value;
}
void NativeScene::musicIdentity(QString key) {
    m_changed = true;
    m_lastMusicIdentity = key;
    if (!archiveLayout()) {
        m_actor.musicKey = key;
    }
}
void NativeScene::musicClear() {
    m_changed = true;
    m_lastMusicIdentity.clear();
    m_actor.musicKey.clear();
    for (auto &actor : m_returning) {
        actor.musicKey.clear();
        actor.spineItem = {};
    }
}
void NativeScene::setArchiveSlotSpines(QHash<int, QJsonObject> spines) {
    if (m_archiveSlotSpines != spines) {
        m_archiveSlotSpines = std::move(spines);
        m_changed = true;
    }
}
void NativeScene::setArchiveColumns(QJsonArray columns, int position, int track) {
    const bool wasArchiveLayout = archiveLayout();
    if (!m_archiveInitialized) {
        m_origin = {};
    }
    // 歌单编号按从上到下递增排列（001 在上方 +X，后续编号沿 -X 向下延伸）。
    const int active = 2 - position;
    const int oldCanonical = canonicalArchiveLane(m_archiveCell.lane);
    const auto offset = m_archiveCommitOffset.value_or(QPointF{});
    const bool committedGesture = m_archiveCommitOffset.has_value();
    m_archiveCommitOffset.reset();
    const auto oldRow = m_archiveInitialized ? m_archiveCell.row : 12;
    QHash<int, ArchiveColumn> next;
    int firstLane = active;
    int lastLane = active;
    for (const auto &value : columns) {
        auto metadata = value.toObject();
        const auto column = 2 - metadata.take("position").toInt();
        firstLane = std::min(firstLane, column);
        lastLane = std::max(lastLane, column);
        auto songs = metadata.take("songs").toArray();
        const int selected =
            std::clamp(metadata.take("selected").toInt(), 0, std::max(0, int(songs.size()) - 1));
        next.insert(column, {std::move(metadata), std::move(songs), selected, oldRow - selected});
    }
    // 常驻收藏与临时架之间的留白计入循环周期。
    const int period = lastLane - firstLane + 1;
    const auto activeColumn = next.constFind(active);
    const bool remote = activeColumn != next.cend() &&
                        (activeColumn->metadata["key"] == "archive:discover" ||
                         activeColumn->metadata["key"] == "archive:search" ||
                         activeColumn->metadata["key"] == "archive:album");
    const auto formerRemote = m_archiveColumns.constFind(active);
    const bool newRemote = remote && (formerRemote == m_archiveColumns.cend() ||
                                      formerRemote->metadata["title"] != activeColumn->metadata["title"] ||
                                      formerRemote->songs != activeColumn->songs);
    const auto oldRepeat = (m_archiveCell.lane + m_origin.lane - oldCanonical) / m_archiveLanePeriod;
    const bool jump = m_mode != "detail" && !committedGesture && newRemote && active != oldCanonical;
    int previousLane = m_archiveCell.lane;
    if (m_archiveInitialized && m_mode == "detail" && period != m_archiveLanePeriod) {
        // 新增临时架会改变循环周期。先把旧唱片对齐到原收藏的有效副本，再定位新架。
        const auto mapLane = [&](int lane) {
            const int canonical = canonicalArchiveLane(lane);
            const auto before = m_archiveColumns.constFind(canonical);
            const auto after = next.constFind(canonical);
            if (before != m_archiveColumns.cend() && after != next.cend() &&
                before->metadata["key"] == after->metadata["key"]) {
                return nearestCopy(canonical - m_origin.lane, lane, period);
            }
            return lane;
        };
        previousLane = mapLane(previousLane);
        const int mappedActorLane = mapLane(m_actor.cell.lane);
        const int shift = mappedActorLane - m_actor.cell.lane;
        m_actor.cell.lane = mappedActorLane;
        m_columnCamera.value += shift * 5.2;
        m_laneFocus.value += shift;
        for (auto &actor : m_returning) {
            actor.cell.lane = mapLane(actor.cell.lane);
        }
    }
    int lane = active - m_origin.lane;
    if (m_archiveInitialized) {
        lane = jump ? lane + oldRepeat * period : nearestCopy(lane, previousLane + offset.x(), period);
    }
    const auto current = next.find(active);
    int row = oldRow;
    if (current != next.end()) {
        track = std::clamp(track, 0, std::max(0, int(current->songs.size()) - 1));
        const auto former = m_archiveColumns.constFind(active);
        const bool sameColumn = m_archiveInitialized && former != m_archiveColumns.cend() &&
                                former->metadata["key"] == current->metadata["key"];
        current->selected = track;
        const int size = int(current->songs.size());
        if (sameColumn && size && !former->songs.isEmpty() && (active == oldCanonical || m_mode == "detail")) {
            const int oldSize = int(former->songs.size());
            // Extending a page changes the period. Keep the old focused copy in place.
            current->firstRow = former->firstRow;
            if (active == oldCanonical && oldSize != size) {
                current->firstRow = oldRow - wrap(oldRow - former->firstRow, oldSize);
            }
            row = nearestCopy(current->firstRow + track, oldRow + offset.y(), size);
        } else {
            current->firstRow = oldRow - track;
        }
    }
    // Each neighbouring rack shows its remembered song near the same depth as the focus.
    for (auto it = next.begin(); it != next.end(); ++it) {
        if (it.key() != active) {
            it->firstRow = row - it->selected;
            const auto former = m_archiveColumns.constFind(it.key());
            if (m_mode == "detail" && former != m_archiveColumns.cend() &&
                former->metadata["key"] == it->metadata["key"] && former->songs == it->songs) {
                // 镜头切去另一列时保留已抽出唱片在原列的落位。
                it->firstRow = former->firstRow;
            }
        }
    }
    if (m_archiveEnabled && m_archiveCell == Cell{lane, row} && m_archiveColumns == next) {
        return;
    }
    const auto priorKey = archiveSong(m_archiveCell, true)["key"].toString();
    m_archiveColumns = std::move(next);
    rebuildArchiveLaneOrder();
    m_archiveFirstLane = firstLane;
    m_archiveLanePeriod = period;
    m_archiveEnabled = true;
    m_archiveHasTracks = std::any_of(m_archiveColumns.cbegin(), m_archiveColumns.cend(),
                                     [](const ArchiveColumn &column) { return !column.songs.isEmpty(); });
    m_archiveCell = {lane, row};
    if (archiveLayout()) {
        if (!m_archiveInitialized) {
            resetPointer();
            m_origin = {};
            m_returning.clear();
            m_actor.cell = m_archiveCell;
            m_rail = {-2.17 - cellPosition(m_archiveCell).z, 0};
            m_columnCamera = {cellPosition(m_archiveCell).x, 0};
            m_laneFocus = {double(lane), 0};
            m_shoulder = {double(row), 0};
        } else if (m_actor.cell != m_archiveCell) {
            selectCell(m_archiveCell);
            if (jump) {
                m_columnCamera = {cellPosition(m_archiveCell).x, 0};
            }
        }
        syncArchiveActorSong(priorKey);
    } else if (decorativeArchive() && wasArchiveLayout) {
        // 退出真实曲库后重新以旧陈列的中心为基准，避免留下跳转过的列和悬停位置。
        resetPointer();
        m_pointer = {};
        m_origin = {};
        m_actor = {};
        m_actor.cell = fileLocation(m_selected);
        const auto center = cellPosition(m_actor.cell);
        m_actor.position = center;
        m_columnCamera = {center.x, 0};
        m_rail = {-2.17 - center.z, 0};
        m_laneFocus = {double(m_actor.cell.lane), 0};
        m_shoulder = {double(m_actor.cell.row), 0};
        m_returning.clear();
        m_pulses.clear();
        m_hoverLifts.clear();
        m_archiveLift.clear();
        m_archivePreviewLifts.clear();
        m_archiveIndexHover.reset();
        m_archiveIndexHits.clear();
        m_overviewLightInitialized = false;
        m_archiveOverview = 0;
        m_archiveOverviewCamera = 0;
        setArchiveGesture(false);
    }
    m_archiveInitialized = m_archiveHasTracks;
    m_changed = true;
}

bool NativeScene::trySelectArchiveCell(int position, int track) {
    const int active = 2 - position;
    const bool switchingRack = active != canonicalArchiveLane(m_archiveCell.lane);
    const auto offset = m_archiveCommitOffset.value_or(QPointF{});
    if (m_mode != "archive" || !archiveLayout() || !m_archiveInitialized ||
        m_archiveOverviewTarget || m_archiveOverviewPositions ||
        (switchingRack ? offset.x() == 0 || offset.y() != 0 : offset.x() != 0)) {
        return false;
    }
    auto current = m_archiveColumns.find(active);
    if (current == m_archiveColumns.end() || track < 0 || track >= current->songs.size()) {
        return false;
    }
    m_archiveCommitOffset.reset();
    const auto priorKey = archiveSong(m_archiveCell, true)["key"].toString();
    Cell next = m_archiveCell;
    if (switchingRack) {
        next.lane = nearestCopy(active - m_origin.lane, m_archiveCell.lane + offset.x(), m_archiveLanePeriod);
        current->firstRow = next.row - track;
    } else {
        next.row = nearestCopy(current->firstRow + track, m_archiveCell.row + offset.y(),
                               int(current->songs.size()));
    }
    bool changed = next != m_archiveCell || track != current->selected;
    current->selected = track;
    // Keep each neighbouring rack's remembered record aligned with the focused row.
    for (auto it = m_archiveColumns.begin(); it != m_archiveColumns.end(); ++it) {
        const int firstRow = next.row - it->selected;
        if (it.key() != active && it->firstRow != firstRow) {
            it->firstRow = firstRow;
            changed = true;
        }
    }
    if (!changed) {
        return true;
    }
    m_archiveCell = next;
    invalidateArchiveSelectionMetadata();
    if (m_actor.cell != m_archiveCell) {
        selectCell(m_archiveCell);
    }
    syncArchiveActorSong(priorKey);
    m_changed = true;
    return true;
}

void NativeScene::syncArchiveActorSong(const QString &priorKey) {
    const auto songKey = archiveSong(m_archiveCell, true)["key"].toString();
    if (priorKey != songKey) {
        m_decryption.select();
    }
    m_actor.musicKey = songKey;
    m_returning.removeIf([this](const Actor &actor) {
        const auto key = archiveSong(actor.cell, true)["key"].toString();
        return key.isEmpty() || key != actor.musicKey;
    });
}

void NativeScene::clearArchiveColumns() {
    if (!m_archiveEnabled) {
        return;
    }
    m_archiveEnabled = m_archiveInitialized = m_archiveHasTracks = false;
    m_archiveColumns.clear();
    invalidateArchiveSelectionMetadata();
    m_archiveLaneOrder.clear();
    m_archiveLift.clear();
    m_archivePreviewLifts.clear();
    m_archiveIndexHover.reset();
    m_archiveIndexHits.clear();
    m_overviewLightInitialized = false;
    m_archiveCommitOffset.reset();
    m_archiveFirstLane = 2;
    m_archiveLanePeriod = 1;
    m_archiveOverview = 0;
    m_archiveOverviewCamera = 0;
    setArchiveGesture(false);
    m_origin = {};
    m_actor.cell = fileLocation(m_selected);
    m_actor.musicKey = m_lastMusicIdentity;
    m_returning.clear();
    m_changed = true;
}

void NativeScene::setArchiveGesture(bool overview, double laneOffset, double rowOffset, bool directLane) {
    if (!archiveLayout() && (overview || laneOffset != 0 || rowOffset != 0)) {
        return;
    }
    directLane = overview && directLane;
    if (m_archiveOverviewTarget == overview && m_archiveLaneOffset == laneOffset &&
        m_archiveRowOffset == rowOffset && m_archiveLaneDirect == directLane) {
        return;
    }
    m_archiveOverviewTarget = overview;
    m_archiveLaneOffset = laneOffset;
    m_archiveRowOffset = rowOffset;
    m_archiveLaneDirect = directLane;
    if (!overview) {
        m_archiveIndexHover.reset();
    }
    m_lastInteraction = m_clock;
    m_hover.reset();
    m_changed = true;
}

void NativeScene::setArchiveCommitOffset(double laneOffset, double rowOffset) {
    m_archiveCommitOffset = QPointF(laneOffset, rowOffset);
}

double NativeScene::archiveLaneCameraOffset() const {
    return (m_columnCamera.value - cellPosition(m_actor.cell).x) / 5.2;
}

int NativeScene::canonicalArchiveLane(int lane) const {
    return m_archiveFirstLane + wrap(lane + m_origin.lane - m_archiveFirstLane, m_archiveLanePeriod);
}

int NativeScene::displayArchiveLane(int lane) const {
    if (!m_archiveOverviewPositions || m_archiveLaneOrder.isEmpty()) {
        return canonicalArchiveLane(lane);
    }
    // Slot zero belongs to the first surviving collection. Source keys run in reverse lane order.
    const int index = wrap(m_archiveCell.lane + m_archiveFilterAnchor - lane, int(m_archiveLaneOrder.size()));
    return m_archiveLaneOrder.at(m_archiveLaneOrder.size() - 1 - index);
}

bool NativeScene::archiveActorInSlot(int lane) const {
    return !m_archiveOverviewPositions ||
           (!m_archiveLaneOrder.isEmpty() && displayArchiveLane(lane) == canonicalArchiveLane(lane));
}

void NativeScene::invalidateArchiveSelectionMetadata() {
    m_rackSpineMetadata.reset();
    m_archiveLabelCenter.reset();
    m_archiveLabelNeighbors.clear();
}

void NativeScene::rebuildArchiveLaneOrder() {
    invalidateArchiveSelectionMetadata();
    m_archiveLaneOrder = m_archiveColumns.keys();
    if (m_archiveOverviewPositions) {
        m_archiveLaneOrder.removeIf([this](int key) { return !m_archiveOverviewPositions->contains(2 - key); });
    }
    std::sort(m_archiveLaneOrder.begin(), m_archiveLaneOrder.end());
}

void NativeScene::setArchiveOverviewPositions(std::optional<QSet<int>> positions, int anchorIndex) {
    if (m_archiveOverviewPositions == positions && m_archiveFilterAnchor == anchorIndex) { return; }
    m_archiveFilterAnchor = anchorIndex;
    m_archiveRackDropStarts.clear();
    m_archivePreviewLifts.clear();
    m_archiveOverviewPositions = std::move(positions);
    rebuildArchiveLaneOrder();
    m_archiveIndexHits.clear();
    m_archiveIndexHover.reset();
    m_changed = true;
}

int NativeScene::nearestArchiveLane(double lane) const {
    if (m_archiveOverviewPositions) { return qRound(lane); }
    int result = m_archiveCell.lane;
    double nearest = std::numeric_limits<double>::infinity();
    for (int key : m_archiveLaneOrder) {
        const int copy = nearestCopy(key - m_origin.lane, lane, m_archiveLanePeriod);
        const double distance = std::abs(lane - copy);
        if (distance < nearest ||
            (distance == nearest && (lane > m_archiveCell.lane ? copy > result : copy < result))) {
            nearest = distance;
            result = copy;
        }
    }
    return result;
}

QVector<int> NativeScene::archiveOverviewLanes(int racksPerSide, std::optional<int> centerLane) const {
    // Follow the displayed camera. Its additional smoothing outlives the raw overview weight.
    if (!archiveLayout() || m_mode != "archive" ||
        (!m_archiveOverviewTarget && std::max(m_archiveOverview, m_archiveOverviewCamera) <= 0.01)) {
        return {};
    }
    const int preview = centerLane.value_or(m_archivePreviewCell.lane);
    if (m_archiveOverviewPositions && m_archiveLaneOrder.isEmpty()) { return {}; }
    const int canonical = displayArchiveLane(preview);
    const int count = int(m_archiveLaneOrder.size());
    const auto focused = std::lower_bound(m_archiveLaneOrder.cbegin(), m_archiveLaneOrder.cend(), canonical);
    if (focused == m_archiveLaneOrder.cend() || *focused != canonical) {
        return {};
    }
    const int center = int(focused - m_archiveLaneOrder.cbegin());
    const auto physicalLane = [&](int index) {
        if (m_archiveOverviewPositions) { return preview + index - center; }
        const int wrapped = wrap(index, count);
        return preview + m_archiveLaneOrder.at(wrapped) - canonical + (index - wrapped) / count * m_archiveLanePeriod;
    };
    QVector<int> lanes{preview};
    lanes.reserve(2 * racksPerSide + 1);
    for (int distance = 1; distance <= racksPerSide; ++distance) {
        lanes.append(physicalLane(center - distance));
        lanes.append(physicalLane(center + distance));
    }
    return lanes;
}

int NativeScene::archiveTrackIndex(Cell cell) const {
    if (m_archiveLaneOrder.isEmpty()) { return -1; }
    const auto column = m_archiveColumns.constFind(displayArchiveLane(cell.lane));
    return column == m_archiveColumns.cend() || column->songs.isEmpty()
               ? -1
               : wrap(cell.row - column->firstRow, int(column->songs.size()));
}

QJsonObject NativeScene::archiveSong(Cell cell, bool sourceLane) const {
    if (!sourceLane && m_archiveLaneOrder.isEmpty()) { return {}; }
    const auto column = m_archiveColumns.constFind(sourceLane ? canonicalArchiveLane(cell.lane) : displayArchiveLane(cell.lane));
    if (column == m_archiveColumns.cend() || column->songs.isEmpty()) {
        return {};
    }
    return column->songs.at(wrap(cell.row - column->firstRow, int(column->songs.size()))).toObject();
}

void NativeScene::updateArchiveLabelNeighbors(bool archive) {
    const auto center = archive && !m_glassCase
                            ? std::optional{Cell{displayArchiveLane(m_archivePreviewCell.lane), m_archivePreviewCell.row}}
                            : std::nullopt;
    const bool includeAdjacent = center && m_mode == "archive" && !m_archiveOverviewPositions &&
                                 !m_archiveOverviewTarget && m_archiveOverview <= 0.01;
    if (m_archiveLabelCenter == center && m_archiveLabelIncludesAdjacent == includeAdjacent) {
        return;
    }
    m_archiveLabelCenter = center;
    m_archiveLabelIncludesAdjacent = includeAdjacent;
    m_archiveLabelNeighbors.clear();
    if (!center) {
        return;
    }
    const auto column = m_archiveColumns.constFind(center->lane);
    if (column == m_archiveColumns.cend() || m_archiveLaneOrder.isEmpty()) {
        return;
    }
    // Follow the preview during a drag, before the new track is committed on release.
    const int count = int(column->songs.size());
    for (const int offset : {0, 1, -1, 2, -2}) {
        if (m_archiveLabelNeighbors.size() == count) {
            break;
        }
        const auto index = wrap(center->row - column->firstRow + offset, count);
        m_archiveLabelNeighbors.append(column->songs.at(index).toObject());
    }
    if (!includeAdjacent || m_archiveLaneOrder.size() < 2) {
        return;
    }
    const auto lane = std::lower_bound(m_archiveLaneOrder.cbegin(), m_archiveLaneOrder.cend(), center->lane);
    if (lane == m_archiveLaneOrder.cend() || *lane != center->lane) {
        return;
    }
    const int rackCount = int(m_archiveLaneOrder.size());
    const int rackIndex = int(lane - m_archiveLaneOrder.cbegin());
    // Horizontal navigation remembers the selected song of each rack.
    for (int side = 0; side < std::min(2, rackCount - 1); ++side) {
        const int neighborLane = m_archiveLaneOrder.at(wrap(rackIndex + (side == 0 ? -1 : 1), rackCount));
        const auto &neighbor = m_archiveColumns.constFind(neighborLane).value();
        if (!neighbor.songs.isEmpty()) {
            const auto item = neighbor.songs.at(neighbor.selected).toObject();
            if (!m_archiveLabelNeighbors.contains(item)) {
                m_archiveLabelNeighbors.append(item);
            }
        }
    }
}

NativeScene::Cell NativeScene::archiveStableCell(Cell cell) const {
    return archiveLayout() ? Cell{cell.lane + m_origin.lane, cell.row + m_origin.row} : cell;
}

void NativeScene::rebaseArchive() {
    const Cell shift{std::abs(m_archiveCell.lane) >= 2048 ? m_archiveCell.lane - 2 : 0,
                     std::abs(m_archiveCell.row) >= 2048 ? m_archiveCell.row - 12 : 0};
    if (shift == Cell{}) {
        return;
    }
    m_rackSpineMetadata.reset();
    const auto move = [&](Cell &cell) {
        cell.lane -= shift.lane;
        cell.row -= shift.row;
    };
    move(m_archiveCell);
    move(m_actor.cell);
    move(m_archivePreviewCell);
    if (m_hover) {
        move(*m_hover);
    }
    if (m_archiveIndexHover) {
        *m_archiveIndexHover -= shift.lane;
    }
    m_origin.lane += shift.lane;
    m_origin.row += shift.row;
    m_laneFocus.value -= shift.lane;
    m_overviewLightLane.value -= shift.lane;
    m_shoulder.value -= shift.row;
    m_columnCamera.value -= shift.lane * 5.2;
    m_rail.value += shift.row * 0.62;
    for (auto &column : m_archiveColumns) {
        column.firstRow -= shift.row;
    }
    for (auto &actor : m_returning) {
        move(actor.cell);
    }
    for (auto &pulse : m_pulses) {
        move(pulse.cell);
    }
}

std::optional<QPoint> NativeScene::archivePick(double x, double y) {
    if (!archiveLayout()) {
        return std::nullopt;
    }
    const auto cell = pick(x, y);
    const int track = cell ? archiveTrackIndex(*cell) : -1;
    if (track < 0) {
        return std::nullopt;
    }
    return QPoint(2 - displayArchiveLane(cell->lane), track);
}

void NativeScene::freeze(std::optional<double> time) {
    m_changed = true;
    m_freeze = time;
}
void NativeScene::trimMemory() {
    m_rackSpineMetadata.reset();
    m_fieldCache.squeeze();
    m_hoverLifts.squeeze();
    m_glassInstanceOrder.squeeze();
    m_archivePreviewLifts.squeeze();
    m_returning.squeeze();
    m_viewer->trimMemory();
    m_picking.trimMemory();
}
bool NativeScene::review(QString mode) {
    m_last = -1.;
    m_clock = 0;
    m_archiveOverviewCamera = 0;
    m_actor = {};
    m_actor.position = cellPosition(m_actor.cell);
    m_returning.clear();
    m_pulses.clear();
    m_rail = {};
    m_shoulder = {12, 0};
    m_laneFocus = {2, 0};
    m_columnCamera = {};
    m_reveal = 0;
    m_detail = 0;
    m_rotation = 0;
    m_eye = {-62.26, 35.98, 43.28};
    m_aim = {-0.5, 1.1, 0.4};
    m_fov = 6.15;
    m_aoProjection = Matrix::perspective(34, m_width / m_height, 5, 300);
    m_decryption = {};
    m_theme = {};
    if (m_glassCase) {
        m_theme.set(true, m_clock, archiveStableCell(m_actor.cell), true);
    }
    m_scanTime = 29.1;
    m_scanBlend = 0;
    m_looping = false;
    select(0);
    if (mode == "viewer" || mode == "viewer-back") {
        // 查看封面页叠在详情页之上：先进详情，再打开装配视图，离线验收才能截到封面。
        setMode("detail");
        m_viewer->open(m_clock);
        if (mode == "viewer-back") {
            // 展开并把装配体转到背面，用来验收封面纸背的渲染结果。
            m_viewer->action("explode", m_clock);
            m_viewer->pointer("pointerdown", 0, 0, 0);
            m_viewer->pointer("pointermove", -m_height / 1.3, 0, 0);
            m_viewer->pointer("pointerup", 0, 0, 0);
        }
    } else {
        setMode(mode);
    }
    for (int index = 1; index <= 120; ++index) {
        update(index / 60.0, std::nullopt);
    }
    update(2.1, std::nullopt);
    update(2.101, std::nullopt);
    m_sceneFreeze = 2.101;
    return ready();
}
