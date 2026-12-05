#include "NativeScene.h"
#include "SceneLifetimePolicy.h"
#include <QSet>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <vector>

namespace {
constexpr int ArchiveCoreRackCount = 5;
constexpr double ArchiveRackDropSeconds = 0.30;
constexpr double ArchiveRackDropStaggerSeconds = 0.14;
constexpr double ArchiveRackDropHeight = 4.2;

double lerp(double from, double to, double amount) {
    return (1 - amount) * from + amount * to;
}

// 实例身份取网格坐标而不是列表下标：按距离重排、可见集合增删都不会改变"这块卡片是谁"。
// lane 与 row 各自落在 int16 内（只有超过 2048 才会 rebase 平移坐标系），
// 因此 16+16 位编码在同一帧内不碰撞，跨帧也只跟格子本身绑定。
quint32 cellInstanceId(SceneMotion::Cell cell) {
    return quint32(quint16(cell.lane)) << 16 | quint16(cell.row);
}
}

double NativeScene::field(double row, double lane) const {
    const auto key = qint64(quint64(quint32(qint32(lane))) << 32 | quint32(qint32(row * 2)));
    const auto found = m_fieldCache.constFind(key);
    if (found != m_fieldCache.cend()) {
        return *found;
    }
    auto value = m_field.sample(row, lane, m_reduced ? double(m_archiveOverviewTarget) : m_archiveOverview) +
                 (archiveLayout() && !m_cinema ? m_archiveLift.value(int(lane) + m_origin.lane) : 0);
    if (m_cinema) {
        const auto cinematic =
            SceneMotion::cinematicField(row, lane, m_cinema->time, m_shoulder.value, m_laneFocus.value);
        // 抽取完成后连同周围档案一起收束到常态场景，避免高度基准在模式切换时变化。
        value = lerp(cinematic, value, SceneMotion::smooth((m_cinema->time - 29) / 5));
    }
    m_fieldCache.insert(key, value);
    return value;
}
double NativeScene::hoverLift(Cell cell) const {
    return m_hoverLifts.value(archiveStableCell(cell));
}
double NativeScene::archivePreviewLift(Cell cell) const {
    return m_archivePreviewLifts.value(archiveStableCell(cell)).value;
}

void NativeScene::updateArchiveRackDrops(const QVector<int> &lanes, double time) {
    m_archiveRackOffsets.clear();
    m_archiveRacksDropping = false;
    if (lanes.isEmpty()) {
        m_archiveRackDropStarts.clear();
        m_archiveNextRackDrop = time;
        return;
    }
    // 以世界坐标记录已进场的物理列，拖动和远距离坐标归中时继续同一段下落。
    m_archiveRackDropStarts.removeIf([&](const auto &entry) {
        return !lanes.contains(entry.key() - m_origin.lane);
    });
    QSet<int> candidates;
    for (const auto cell : m_cells) {
        candidates.insert(cell.lane);
    }
    bool addedOuterRack = false;
    for (int index = 0; index < lanes.size(); ++index) {
        const int lane = lanes.at(index);
        const int stableLane = lane + m_origin.lane;
        auto drop = m_archiveRackDropStarts.constFind(stableLane);
        if (drop == m_archiveRackDropStarts.cend()) {
            double start = time - ArchiveRackDropSeconds;
            if (index >= ArchiveCoreRackCount) {
                if (!candidates.contains(lane)) {
                    continue;
                }
                if (!m_archiveOverviewTarget) {
                    // Restore browsing racks one at a time without replaying the entrance drop.
                    if (addedOuterRack) {
                        continue;
                    }
                    addedOuterRack = true;
                } else if (!m_reduced) {
                    m_archiveRacksDropping = true;
                    if (m_archiveOverview < .58 || time < m_archiveNextRackDrop) {
                        continue;
                    }
                    start = time;
                    m_archiveNextRackDrop = time + ArchiveRackDropStaggerSeconds;
                }
            }
            drop = m_archiveRackDropStarts.insert(stableLane, start);
        }
        const double height = m_reduced ? 0. : ArchiveRackDropHeight *
                                                   (1 - SceneMotion::smooth((time - *drop) / ArchiveRackDropSeconds));
        // +X projects toward the top of the overview. The central rack stays at its normal
        // height while the rows behind it step up, including across the looping seam.
        const double cameraLane = m_columnCamera.value / 5.2 + 2.;
        const double reach = ArchiveOverviewRacksPerSide;
        const double step = std::clamp(lane - cameraLane, -reach, reach) * ArchiveOverviewRackStep * m_archiveOverview;
        m_archiveRackOffsets.insert(lane, height + step);
        m_archiveRacksDropping |= height > 0.;
    }
}

bool NativeScene::activeActorVisible(bool songDetail) const {
    return !archiveLayout() || (m_mode == "detail" && songDetail) ||
           (archiveActorInSlot(m_actor.cell.lane) && !archiveSong(m_actor.cell).isEmpty());
}

/** 一次推进原生根状态、相机与可见实例；归位卡片保留物理状态，不分配几何或材质树。 */
void NativeScene::update(double time, std::optional<Cinema> cinema, bool songDetail) {
    // A repeated sample may refresh content, but only real elapsed time can advance the camera.
    const double elapsed = m_last < 0. && time == 0. ? 0.016 : time - std::max(0., m_last);
    const auto seconds = std::clamp(elapsed, 0., 0.05);
    m_last = time;
    m_clock = time;
    m_cinema = cinema;
    if (m_pendingHover) {
        if (canBrowse() && !m_momentum) {
            const auto point = *m_pendingHover;
            m_pointer = {point.x() / m_width - 0.5, point.y() / m_height - 0.5};
            m_hover = pick(point.x(), point.y());
            m_cursor = m_hover ? "pointer" : "grab";
        }
        m_pendingHover.reset();
    }
    m_theme.beginFrame();
    const auto blend = 1 - std::exp(-seconds * (m_reduced ? 35 : 2.8));
    m_reveal = cinema ? cinema->reveal : lerp(m_reveal, m_targetReveal, blend);
    m_rotation = m_targetDetail != 0 ? lerp(m_rotation, m_targetRotation, blend)
                                     : SceneMotion::returnStep(m_rotation, seconds, m_reduced);
    const auto shot = cinema ? cinema->time : 29.1;
    if (cinema) {
        m_scanTime = shot;
        m_scanBlend = 1;
    } else {
        m_scanTime += seconds;
        m_scanBlend *= std::exp(-seconds * 3);
    }
    if (!canBrowse()) {
        m_hover.reset();
        if (m_holding || m_momentum) {
            resetPointer();
        }
    }
    const bool archive = archiveLayout() && !cinema;
    if (archive) {
        rebaseArchive();
    } else if (m_looping && !cinema && !m_holding && !m_momentum) {
        rebase();
    }
    if (!cinema && m_momentum) {
        m_momentum->step(std::clamp(time - m_momentumTime, 0.0, 0.25));
        m_momentumTime = time;
        navigatePlane(m_momentum->value());
        m_lastInteraction = time;
    }
    const auto hoverCell = !cinema && m_hover ? std::optional{archiveStableCell(*m_hover)} : std::nullopt;
    if (hoverCell) {
        m_hoverLifts.try_emplace(*hoverCell, 0.);
    }
    for (auto entry = m_hoverLifts.begin(); entry != m_hoverLifts.end();) {
        const auto target = hoverCell == entry.key() ? (archive ? 0.38 : 0.28) : 0;
        auto next = cinema ? 0 : lerp(entry.value(), target, 1 - std::exp(-seconds * 14));
        if (!cinema && m_reduced) {
            next = target;
        }
        if (target == 0 && next < 0.0001) {
            entry = m_hoverLifts.erase(entry);
        } else {
            entry.value() = next;
            ++entry;
        }
    }
    const auto chosen = cellPosition(m_actor.cell);
    const auto selectedRow = m_actor.cell.row;
    const auto selectedLane = m_actor.cell.lane;
    // 先跟随旧唱片落回原架位，再把轨道滑向新唱片。减弱动态效果时沿用快速切换。
    constexpr double returnedLift = 0.05;
    int returningFocusId = -1;
    auto cameraCell = m_actor.cell;
    if (archive && songDetail && !m_reduced && m_mode == "detail") {
        const auto returning = std::find_if(m_returning.crbegin(), m_returning.crend(), [](const Actor &actor) {
            return actor.returningFromDetail && (actor.returnY || actor.lift.value > returnedLift);
        });
        if (returning != m_returning.crend()) {
            returningFocusId = returning->id;
            cameraCell = returning->cell;
        }
    }
    const double previewLane = cameraCell.lane + (archive ? m_archiveLaneOffset : 0);
    const double previewRow = cameraCell.row + (archive ? m_archiveRowOffset : 0);
    const int previousPreviewLane = m_archivePreviewCell.lane;
    m_archivePreviewCell = cameraCell;
    if (archive) {
        if (m_archiveLaneOffset != 0) {
            m_archivePreviewCell.lane = nearestArchiveLane(previewLane);
        }
        m_archivePreviewCell.row = int(std::round(previewRow));
        if (m_archiveOverviewTarget && !m_archiveLaneDirect &&
            m_archivePreviewCell.lane != previousPreviewLane) {
            pulse(m_archivePreviewCell);
        }
        const int liftedLane = archiveStableCell(m_archivePreviewCell).lane;
        m_archiveLift.try_emplace(liftedLane, 0.);
        const auto liftBlend = m_reduced ? 1. : 1 - std::exp(-seconds * 12);
        for (auto it = m_archiveLift.begin(); it != m_archiveLift.end();) {
            const auto target = it.key() == liftedLane ? 0.28 : 0.;
            it.value() = lerp(it.value(), target, liftBlend);
            if (target == 0. && it.value() < 0.0001) {
                it = m_archiveLift.erase(it);
            } else {
                ++it;
            }
        }
        // 俯瞰切换行时，新旧预览唱片的取出与放回均使用与主唱片一致的弹簧曲线，避免瞬移。
        const bool liftPreviewCell = returningFocusId < 0 &&
            (m_archivePreviewCell != m_actor.cell || !archiveActorInSlot(m_actor.cell.lane)) &&
            archiveTrackIndex(m_archivePreviewCell) >= 0;
        const auto previewCell = liftPreviewCell ? std::optional{archiveStableCell(m_archivePreviewCell)}
                                                 : std::nullopt;
        if (previewCell) {
            m_archivePreviewLifts.try_emplace(*previewCell);
        }
        for (auto it = m_archivePreviewLifts.begin(); it != m_archivePreviewLifts.end();) {
            const double target = previewCell == it.key() ? ArchivePreviewLift : 0.;
            if (m_reduced) {
                it.value() = {target, 0.};
            } else {
                it.value().damp(target, 4.2, seconds);
            }
            if (target == 0. && std::abs(it.value().value) < 0.0005 &&
                std::abs(it.value().velocity) < 0.0005) {
                it = m_archivePreviewLifts.erase(it);
            } else {
                ++it;
            }
        }
    } else {
        m_archivePreviewLifts.clear();
    }
    updateArchiveLabelNeighbors(archive);
    m_shoulder.damp(previewRow, m_reduced ? 35 : 5, seconds);
    m_laneFocus.damp(previewLane, m_reduced ? 35 : 4, seconds);
    const double detailColumnX = chosen.x;
    const double detailRailZ = -2.17 - chosen.z;
    if (!m_holding && !m_momentum) {
        const double targetX = chosen.x + (previewLane - selectedLane) * 5.2;
        const double overviewShiftZ = archive ? -ArchiveOverviewRailShiftZ * m_archiveOverview : 0.;
        const double targetZ =
            cinema ? 0 : -2.17 - chosen.z - (previewRow - selectedRow) * 0.62 + overviewShiftZ;
        if (archive && (m_reduced || m_archiveLaneDirect)) {
            m_columnCamera = {targetX, 0};
        } else if (archive && m_archiveOverviewTarget) {
            // Underdamped snap to the selected rack, integrated analytically for variable frame times.
            constexpr double decay = 17.;
            constexpr double frequency = 20.;
            const double offset = m_columnCamera.value - targetX;
            const double velocity = m_columnCamera.velocity;
            const double envelope = std::exp(-decay * seconds);
            const double sine = std::sin(frequency * seconds);
            const double cosine = std::cos(frequency * seconds);
            const double b = (velocity + decay * offset) / frequency;
            m_columnCamera.value = targetX + envelope * (offset * cosine + b * sine);
            m_columnCamera.velocity = envelope * (velocity * cosine - (frequency * offset + decay * b) * sine);
        } else {
            m_columnCamera.damp(targetX, m_reduced ? 35 : 3.7, seconds);
        }
        if (archive && (m_reduced || m_archiveRowOffset != 0)) {
            m_rail = {targetZ, 0};
        } else {
            m_rail.damp(targetZ, m_reduced ? 35 : 3.7, seconds);
        }
    }
    if (!cinema && m_momentum) {
        const auto value = m_momentum->value();
        const auto velocity = m_momentum->velocity();
        m_columnCamera.value = (value.lane - 2) * 5.2;
        m_rail.value = -2.17 - (value.row - 15.5) * 0.62;
        m_columnCamera.velocity = velocity.lane * 5.2;
        m_rail.velocity = -velocity.row * 0.62;
        if (m_momentum->phase() == SceneMotion::ArchiveMomentum::Phase::Idle) {
            m_momentum.reset();
        }
    }
    if (m_dragTrack && !cinema) {
        m_columnCamera = {m_dragTrack->lane, 0};
        m_rail = {m_dragTrack->row, 0};
    }
    if (cinema) {
        // 在仍由镜头跟随主体时完成世界坐标归中，切换后不再横向滑入或沿轨道跳动。
        const auto archiveHandoff = SceneMotion::smooth((shot - 29) / 5);
        m_rail = {(-2.17 - chosen.z) * archiveHandoff, 0};
        m_actor.lift = {SceneMotion::extraction(shot), 0};
        m_shoulder.value = selectedRow;
        m_laneFocus = {double(selectedLane), 0};
        m_columnCamera = {chosen.x * archiveHandoff, 0};
    }
    const auto trackX = m_columnCamera.value;
    m_pulses.removeIf([time](const Pulse &pulse) { return time - pulse.time >= 3.2; });
    const bool aligningCopy = std::any_of(m_returning.cbegin(), m_returning.cend(),
                                          [](const Actor &actor) { return actor.returnY.has_value(); });
    // 普通模式保留休眠前的唱片呼吸，俯瞰模式持续呼吸并放大振幅与节奏，由引擎跳过自动休眠。
    const bool overviewBreathing = archive && m_archiveOverviewTarget;
    const bool idle = !cinema && !m_reduced && m_targetReveal > 0 && m_targetDetail == 0 &&
                      m_detail < 0.01 && !m_actor.returnY && !aligningCopy &&
                      (overviewBreathing || (!m_energyIdle && time - m_lastInteraction > 2.5));
    const double idleRate = idle ? (overviewBreathing ? 2.2 : 0.8) : 4.0;
    m_idleGain = cinema ? 0 : lerp(m_idleGain, idle ? 1 : 0, 1 - std::exp(-seconds * idleRate));
    if (archive && !m_reduced) {
        m_breathingPhase += seconds * lerp(1.0, 1.85, m_archiveOverview);
    }
    m_pulseGain = lerp(m_pulseGain, m_targetDetail != 0 || m_actor.returnY || aligningCopy ? 0 : 1,
                       1 - std::exp(-seconds * 8));
    m_field.origin = m_origin;
    m_field.scanTime = m_scanTime;
    m_field.scanBlend = m_scanBlend;
    m_field.shoulder = m_shoulder.value;
    m_field.laneFocus = m_laneFocus.value;
    m_field.idleGain = m_idleGain;
    m_field.breathingScale = archive ? lerp(1.0, 4.2, m_archiveOverview) : 1.0;
    m_field.breathingTime = archive ? m_breathingPhase : -1.0;
    m_field.time = time;
    m_field.pulseGain = m_pulseGain;
    m_field.selectionWave = !m_reduced;
    m_field.pulses = m_pulses;
    m_fieldCache.clear();
    const auto selectedBase = chosen.y + field(selectedRow, selectedLane);
    const bool waitingToExtract = archive && songDetail && !m_reduced &&
        (returningFocusId >= 0 || std::abs(m_columnCamera.value - detailColumnX) > 0.9 ||
         std::abs(m_rail.value - detailRailZ) > 0.45);
    const bool activeCard = activeActorVisible(songDetail);
    if (!cinema) {
        if (archive && m_mode == "archive" && !activeCard) {
            // An unloaded rack still displays a flat placeholder at the focus.
            // Keep the hidden actor at that height until the track arrives.
            m_actor.lift = {};
            m_actor.returnY.reset();
        } else if (m_actor.returnY && m_rotation != 0) {
            m_actor.lift = {*m_actor.returnY - selectedBase, 0};
        } else {
            m_actor.returnY.reset();
            const double browseLift = archive ? (m_archivePreviewCell == m_actor.cell ? ArchivePreviewLift : 0.)
                                              : LegacyPreviewLift;
            double target = browseLift * m_targetReveal;
            if (m_targetDetail != 0) {
                target = waitingToExtract ? 0. : DetailLift;
            } else if (std::any_of(m_returning.cbegin(), m_returning.cend(),
                                   [selectedLane, selectedRow](const Actor &actor) {
                                       return actor.returnY && actor.cell.lane == selectedLane &&
                                              std::abs(actor.cell.row - selectedRow) < 5;
                                   })) {
                target = 0;
            }
            if (archive && m_reduced && m_targetDetail == 0) {
                m_actor.lift = {target, 0};
            } else {
                m_actor.lift.damp(target, m_reduced ? 35 : 4.2, seconds);
            }
        }
    }
    double cameraTarget;
    if (m_targetDetail != 0) {
        cameraTarget = waitingToExtract ? 0. : SceneMotion::smooth((m_actor.lift.value - 0.8) / 2.4);
    } else if (m_actor.returnY) {
        cameraTarget = m_detail;
    } else {
        const double browseLift = archive ? ArchivePreviewLift : LegacyPreviewLift;
        cameraTarget = SceneMotion::smooth((m_actor.lift.value - browseLift) / (DetailLift - browseLift));
    }
    m_detail = cinema ? cinema->zoom : lerp(m_detail, cameraTarget, blend);
    m_decryption.update(seconds, m_detail > 0.78 && m_actor.lift.value > 3.3, false,
                        cinema ? std::optional<double>(shot + 5) : std::nullopt);
    m_actor.quality = SceneMotion::smooth(m_actor.lift.value / 0.4);
    m_actor.clarity = m_reduced && !cinema ? m_targetDetail : m_decryption.clarity;
    const auto entry = cinema ? SceneMotion::smooth((shot - 21.9) / 0.86) : m_reveal;
    const auto entranceTime = std::clamp((shot - 21.92) / 0.75, 0.0, 1.0);
    const auto entryZ = cinema ? -23 * std::pow(1 - entranceTime, 2) : -28 * (1 - entry);
    for (int index = m_returning.size() - 1; index >= 0; --index) {
        auto &actor = m_returning[index];
        actor.age += seconds;
        const auto position = cellPosition(actor.cell);
        const auto baseY = position.y + field(actor.cell.row, actor.cell.lane);
        actor.rotation.y = SceneMotion::returnStep(actor.rotation.y, seconds, m_reduced);
        if (actor.returnY) {
            actor.lift = {*actor.returnY - baseY, 0};
            if (actor.rotation.y == 0) {
                actor.returnY.reset();
            }
        } else {
            // E04：改用与帧率无关的指数衰减；`Spring::damp` 的每步乘子会让 60 fps 下
            // 的实际时间常数落到约 6 秒，归位卡片因此滞留近一分钟。
            actor.lift.value = SceneLifetime::returningLiftStep(actor.lift.value, seconds, m_reduced);
            actor.lift.velocity = 0;
        }
        actor.position = {position.x - trackX, baseY + actor.lift.value + hoverLift(actor.cell),
                          position.z + entryZ + m_rail.value};
        actor.quality = SceneMotion::smooth(actor.lift.value / 0.4);
        actor.clarity = m_reduced ? 0 : actor.clarity * std::exp(-seconds * 9);
        actor.theme = m_theme.sample(archiveStableCell(actor.cell), time);
        actor.rotation.x =
            (field(actor.cell.row + 0.5, actor.cell.lane) - field(actor.cell.row - 0.5, actor.cell.lane)) *
            0.024 * (1 - m_detail) * (1 - actor.quality);
        // A browsing card within 1 cm of its slot can rejoin the rack's instanced draw.
        // Keep the tighter endpoint for a card returning from the detail view.
        const double settledLift = archive && m_mode == "archive" && !actor.returningFromDetail
                                       ? 0.01 : SceneLifetime::ConvergedLift;
        if (!actor.returnY && std::abs(actor.lift.value) < settledLift &&
            std::abs(actor.rotation.y) < SceneLifetime::ConvergedRotation) {
            m_returning.removeAt(index);
        }
    }
    m_actor.theme = m_theme.sample(archiveStableCell(m_actor.cell), time);
    m_actor.position = {chosen.x - trackX,
                        selectedBase + m_actor.lift.value + (archive ? 0. : hoverLift(m_actor.cell)),
                        chosen.z + entryZ + m_rail.value};
    m_actor.rotation = {(field(selectedRow + 0.5, selectedLane) - field(selectedRow - 0.5, selectedLane)) *
                            0.024 * (1 - m_detail) * (1 - m_actor.quality),
                        cinema ? 0 : m_rotation, 0};
    const auto focusActor = std::find_if(m_returning.cbegin(), m_returning.cend(),
                                        [returningFocusId](const Actor &actor) { return actor.id == returningFocusId; });
    updateCamera(seconds, cinema, focusActor == m_returning.cend() ? m_actor : *focusActor);
    const bool fixed = cinema.has_value() || !m_looping;
    // Keep visible racks under their labels throughout the camera's return from a distant column.
    const auto overviewVisible = std::max(m_archiveOverview, m_archiveOverviewCamera);
    const bool overviewReturning = !m_archiveOverviewTarget && overviewVisible > .01;
    const int rackCenter = overviewReturning ? nearestArchiveLane(m_columnCamera.value / 5.2 + 2.)
                                             : m_archivePreviewCell.lane;
    const int browsingRacks = overviewReturning ? int((1. - overviewVisible) * 8) : 0;
    const auto overviewLanes = archiveOverviewLanes(ArchiveOverviewRacksPerSide + browsingRacks, rackCenter);
    if (fixed) {
        m_cells.clear();
        for (int index = 0; index < 160; ++index) {
            m_cells.append({index / 32, index % 32});
        }
    } else {
        m_cells = visibleCells(trackX, entryZ + m_rail.value, overviewLanes);
    }
    updateArchiveRackDrops(overviewLanes, time);
    m_actor.position.y += m_archiveRackOffsets.value(m_actor.cell.lane);
    for (auto &actor : m_returning) {
        actor.position.y += m_archiveRackOffsets.value(actor.cell.lane);
    }
    if (archive && (m_archiveOverviewTarget || m_archiveOverview > 0.001)) {
        if (!m_overviewLightInitialized) {
            m_overviewLightLane = {double(m_actor.cell.lane), 0.};
            m_overviewLightY = {m_actor.position.y, 0.};
            m_overviewLightInitialized = true;
        }
        const double targetLightLane =
            m_archiveOverviewTarget ? (m_archiveLaneDirect ? previewLane : double(m_archivePreviewCell.lane))
                                    : double(m_actor.cell.lane);
        const double targetLightY =
            m_archivePreviewCell == m_actor.cell
                ? m_actor.position.y
                : (-4.6 + field(m_archivePreviewCell.row, m_archivePreviewCell.lane) +
                   m_archiveRackOffsets.value(m_archivePreviewCell.lane) +
                   archivePreviewLift(m_archivePreviewCell));
        if (m_reduced) {
            m_overviewLightLane = {targetLightLane, 0.};
            m_overviewLightY = {targetLightY, 0.};
        } else {
            // 俯瞰切行时光学光源沿架位平滑过渡，不瞬移也不滞留在原歌单。
            m_overviewLightLane.damp(targetLightLane, 3.7, seconds);
            m_overviewLightY.damp(targetLightY, 4.2, seconds);
        }
        const Vector smoothLight{(m_overviewLightLane.value - 2) * 5.2 - trackX, m_overviewLightY.value,
                                 (m_archivePreviewCell.row - 15.5) * 0.62 + entryZ + m_rail.value};
        m_overviewLightPosition = m_actor.position.lerp(smoothLight, m_archiveOverview);
        const double laneDistance = std::abs(m_overviewLightLane.value - double(m_actor.cell.lane));
        m_overviewSelectedEmission = lerp(1.0, std::clamp(1.0 - laneDistance, 0.0, 1.0), m_archiveOverview);
    } else {
        m_overviewLightLane = {double(m_actor.cell.lane), 0.};
        m_overviewLightY = {m_actor.position.y, 0.};
        m_overviewLightPosition = m_actor.position;
        m_overviewSelectedEmission = 1.0;
        m_overviewLightInitialized = false;
    }
    const SceneMath::Frustum coverage(m_projection * m_view);
    QByteArray visibleMatrices;
    QByteArray themes;
    // 与 visibleMatrices 同步增长的逐实例 id，条数必须严格对齐，运动矢量才敢按下标配对。
    QVector<quint32> instanceIds;
    m_drawnCells.clear();
    m_drawnMatrices.clear();
    auto candidateProjection =
        Matrix::perspective(m_fov, m_width / m_height, 5, std::min(300.0, std::max(6.0, m_fogFar + 8)));
    candidateProjection.values[0] /= 1.18;
    candidateProjection.values[5] /= 1.18;
    const SceneMath::Frustum candidates(candidateProjection * m_view);
    struct VisibleCell {
        Cell cell;
        Vector position;
        double distanceSquared;
    };
    std::vector<VisibleCell> visible;
    visible.reserve(size_t(m_cells.size()));
    for (const auto cell : m_cells) {
        if ((!m_archiveRackOffsets.isEmpty() && !m_archiveRackOffsets.contains(cell.lane)) ||
            (archive && (m_archiveLaneOrder.isEmpty() || !m_archiveColumns.contains(displayArchiveLane(cell.lane)))) ||
            (activeCard && cell == m_actor.cell) || std::any_of(m_returning.cbegin(), m_returning.cend(),
                        [this, cell](const Actor &actor) { return actor.cell == cell && archiveActorInSlot(cell.lane); })) {
            continue;
        }
        const Vector position{(cell.lane - 2) * 5.2 - trackX,
                              -4.6 + field(cell.row, cell.lane) + hoverLift(cell) +
                                  m_archiveRackOffsets.value(cell.lane) + archivePreviewLift(cell),
                              (cell.row - 15.5) * 0.62 + entryZ + m_rail.value};
        if ((!fixed && !intersectsCard(candidates, position)) || !intersectsCard(coverage, position)) {
            continue;
        }
        const auto offset = position - m_eye;
        visible.push_back({cell, position, offset.x * offset.x + offset.y * offset.y + offset.z * offset.z});
    }
    // 先裁剪并按近到远排序，再一次性生成矩阵与一一对应的实例数据。
    std::stable_sort(visible.begin(), visible.end(), [](const VisibleCell &left, const VisibleCell &right) {
        return left.distanceSquared < right.distanceSquared;
    });
    visibleMatrices.reserve(qsizetype(visible.size()) * 64);
    themes.reserve(qsizetype(visible.size()) * qsizetype(sizeof(float)));
    instanceIds.reserve(qsizetype(visible.size()));
    for (const auto &entry : visible) {
        const auto cell = entry.cell;
        const auto slope = field(cell.row + 0.5, cell.lane) - field(cell.row - 0.5, cell.lane);
        const auto matrix = Matrix::compose(entry.position, {slope * 0.024 * (1 - m_detail), 0, 0});
        m_drawnCells.append(cell);
        m_drawnMatrices.append(matrix);
        visibleMatrices.append(matrix.bytes());
        const auto stableCell = archiveStableCell(cell);
        instanceIds.append(cellInstanceId(stableCell));
        const auto theme = float(m_theme.sample(stableCell, time));
        themes.append(reinterpret_cast<const char *>(&theme), sizeof(theme));
    }
    drawBuffers[10] = {visibleMatrices, themes, instanceIds};
    double neighborTop = -1e100;
    for (int row = selectedRow - 5; row <= selectedRow + 5; ++row) {
        if (row != selectedRow && (!archive || !archiveSong({selectedLane, row}).isEmpty())) {
            neighborTop = std::max(neighborTop, -4.6 + field(row, selectedLane) + 3.76);
        }
    }
    for (const auto &actor : m_returning) {
        if (actor.cell.lane == selectedLane && std::abs(actor.cell.row - selectedRow) <= 5) {
            neighborTop = std::max(neighborTop, actor.position.y + 3.76);
        }
    }
    m_clearance = m_actor.position.y - neighborTop;
    m_canInspect =
        !cinema && m_targetDetail != 0 && m_detail > 0.9 && m_pulseGain < 0.01 && m_clearance > 0.3;
    const auto focal = m_view.point(m_actor.position + Vector{0, 2, 0});
    m_focus = -focal.z;
    m_aperture = lerp(0.0003, 0.0008, m_detail);
}
