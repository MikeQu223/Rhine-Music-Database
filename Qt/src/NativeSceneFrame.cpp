#include "NativeScene.h"
#include "NativeViewer.h"
#include <QJsonArray>
#include <QElapsedTimer>
#include <QSet>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <numeric>

bool NativeScene::detailSettled() const {
    return m_mode == "detail" && m_detail >= .999 && std::abs(m_actor.lift.value - DetailLift) < .01 &&
           (m_reduced || m_decryption.settled()) && themeSettled();
}

QJsonObject NativeScene::sample(double time, bool advance, bool songDetail) {
    if (!ready()) {
        return {};
    }
    QElapsedTimer clock;
    if (m_profileFrames) {
        clock.start();
    }
    advance = advance && !m_captureOnly;
    m_clock = time;
    const auto elapsed = m_freeze.value_or(time - m_bootStart);
    if (bootFinishedAt(time)) {
        setMode(m_archiveEnabled ? "archive" : "detail");
    }
    if (m_mode == "detail" && songDetail) {
        // 切到另一架位会清除上张唱片的解密状态，即使当前页仍是 detail 也要重新启动。
        m_decryption.enter();
    }
    std::optional<Cinema> cinema;
    if (m_mode == "boot") {
        cinema = Cinema{elapsed, SceneMotion::ease((elapsed - 22) / 0.4),
                        0.55 * SceneMotion::ease((elapsed - 27.3) / 1.65) +
                            0.45 * SceneMotion::ease((elapsed - 29) / 5)};
    }
    if (advance && !m_sceneFreeze && (!cinema || elapsed >= 21.9)) {
        update(time, cinema, songDetail);
    }
    if (advance) {
        m_viewer->update(time, m_theme.background(time));
    }
    const auto simulation = m_profileFrames ? clock.nsecsElapsed() : 0;
    emitFrame(elapsed, songDetail);
    if (m_viewer->isOpen()) {
        frame.remove("archiveSpines");
        frame.remove("archiveSpineFocus");
        frame.remove("archiveSpineFocusedOnly");
        frame.remove("archiveSpineReducedMotion");
        frame.remove("archiveHudLabels");
        frame.remove("archiveIndexItems");
        drawBuffers.remove(ArchiveHudDrawId);
        drawBuffers.remove(ArchiveIndexDrawId);
        frame.remove("archiveOverview");
        frame.remove("lightEmitter");
        frame.remove("selectedEmission");
        drawBuffers.remove(ArchiveSpineDrawId);
        m_archiveIndexHits.clear();
        frame = m_viewer->frame(frame, m_appearance, drawBuffers);
    }
    if (m_profileFrames) {
        timings.simulateMs = simulation / 1000000.0;
        timings.metadataMs = (clock.nsecsElapsed() - simulation) / 1000000.0;
    }
    // 详情 HUD 的整块内容被 alpha(frame["detail"]) 包着，而 frame["detail"] 由
    // m_detail 推出，只在 update() 里按帧收敛。这里若无条件清掉 changed，引擎会在
    // 淡入完成前判定「场景稳定」并休眠，m_detail 冻结在 0 —— 详情整页透明，
    // 但 hits 已经注册，于是「按钮能点、画面空白、点一下（wake）才显示」。
    // 开唱片旋转能绕过，正是因为 m_discRotating 让 workPending 恒真、引擎不休眠。
    // 把「详情淡入未收敛」也算作场景有变化，让所有依赖 scene.changed() 的判据
    // （reuse / workPending / m_sceneSleeping）自动保持工作，不另设定时器。
    const bool detailFading = m_mode == "detail" &&
                              (frame.value("detail").toDouble() < 0.99 || !detailSettled());
    const double targetColumnX = cellPosition(m_actor.cell).x + m_archiveLaneOffset * 5.2;
    const double targetRailZ =
        -2.17 - cellPosition(m_actor.cell).z - m_archiveRowOffset * 0.62 -
        ArchiveOverviewRailShiftZ * m_archiveOverview;
    const bool archiveColumnMoving =
        std::abs(m_columnCamera.value - targetColumnX) > 0.002 || std::abs(m_columnCamera.velocity) > 0.002 ||
        std::abs(m_rail.value - targetRailZ) > 0.002 || std::abs(m_rail.velocity) > 0.002;
    const bool archiveMoving =
        archiveLayout() && m_mode == "archive" && !m_sceneFreeze &&
        (m_archiveOverviewTarget || std::max(m_archiveOverview, m_archiveOverviewCamera) > 0.002 ||
         m_archiveRacksDropping || !m_archivePreviewLifts.isEmpty() || archiveColumnMoving ||
         std::abs(m_actor.lift.velocity) > 0.002 || time - m_lastInteraction < 1.0);
    const bool landscapeDiscReturning = m_mode == "archive" && !m_sceneFreeze &&
                                        frame.value("songDetailOpacity").toDouble() > 0.;
    m_changed = detailFading || archiveMoving || landscapeDiscReturning;
    return frame;
}

/** 直接交付原生缓冲区；场景 JSON 只保存小型材质与相机参数，没有跨引擎数值转换。 */
void NativeScene::emitFrame(double time, bool songDetail) {
    QSet<int> retained{1};
    const auto theme = m_theme.background(m_clock);
    QJsonArray draws;
    auto floor = m_appearance.floor(theme);
    if (archiveLayout() && m_archiveOverview > 0.002) {
        floor["archiveOverview"] = m_archiveOverview;
    }
    // 地板矩阵与其他模型一样使用原生字节，诊断 JSON 不参与正式提交。
    drawBuffers[1] = {Matrix::compose({0, -4.63, 0}, {-3.14159265358979323846 / 2, 0, 0}).bytes(), {}};
    floor["matrices"] = QJsonArray{};
    draws.append(floor);
    // Freeze the near-to-far source before assigning any per-material draw buffers.
    const auto instanceBytes = drawBuffers.value(10);
    SceneDrawData glassInstances;
    if (m_glassCase) {
        // 镜头从 -X、+Z 一侧看向架子。按稳定架位排序，矩阵变化不改变玻璃的混合顺序。
        if (instanceBytes.ids != m_glassSourceIds) {
            m_glassSourceIds = instanceBytes.ids;
            if (m_glassInstanceOrder.size() != instanceBytes.ids.size()) {
                m_glassInstanceOrder.resize(instanceBytes.ids.size());
                std::iota(m_glassInstanceOrder.begin(), m_glassInstanceOrder.end(), qsizetype{0});
            }
            const auto backToFront = [this](qsizetype left, qsizetype right) {
                const auto first = m_drawnCells.at(left);
                const auto second = m_drawnCells.at(right);
                if (first.lane != second.lane) {
                    return first.lane > second.lane;
                }
                return first.row < second.row;
            };
            if (!std::is_sorted(m_glassInstanceOrder.cbegin(), m_glassInstanceOrder.cend(), backToFront)) {
                std::sort(m_glassInstanceOrder.begin(), m_glassInstanceOrder.end(), backToFront);
            }
            m_glassSortedIds.resizeForOverwrite(instanceBytes.ids.size());
            for (qsizetype i = 0; i < m_glassInstanceOrder.size(); ++i) {
                m_glassSortedIds[i] = instanceBytes.ids.at(m_glassInstanceOrder.at(i));
            }
        }
        glassInstances.matrices.resizeForOverwrite(instanceBytes.matrices.size());
        glassInstances.themes.resizeForOverwrite(instanceBytes.themes.size());
        glassInstances.ids = m_glassSortedIds;
        auto *matrices = glassInstances.matrices.data();
        auto *themes = glassInstances.themes.data();
        for (qsizetype i = 0; i < m_glassInstanceOrder.size(); ++i) {
            const qsizetype source = m_glassInstanceOrder.at(i);
            std::memcpy(matrices + i * 64, instanceBytes.matrices.constData() + source * 64, 64);
            std::memcpy(themes + i * sizeof(float), instanceBytes.themes.constData() + source * sizeof(float),
                        sizeof(float));
        }
    }
    for (const auto &entry : m_appearance.instances) {
        auto draw = entry.toObject();
        const auto id = draw["id"].toInt();
        retained.insert(id);
        draw["count"] = m_drawnCells.size();
        draw["matrices"] = QJsonArray{};
        draw["themes"] = QJsonArray{};
        draw["matrixBuffer"] = -1;
        draw["themeBuffer"] = -1;
        draw["theme"] = theme;
        // All transparent rack materials share the same sorted instance buffers.
        drawBuffers[id] = m_glassCase && draw["transparent"].toBool() ? glassInstances : instanceBytes;
        draws.append(draw);
    }
    QJsonArray returningKeys;
    double returningAgeMax = 0;
    for (const auto &actor : m_returning) {
        if (!actor.musicKey.isEmpty()) {
            returningKeys.append(actor.musicKey);
        }
        returningAgeMax = std::max(returningAgeMax, actor.age);
    }
    const double detail = archiveLayout() && songDetail && m_mode == "detail" && !m_reduced
                              ? std::min(m_detail, SceneMotion::smooth((m_actor.lift.value - 0.8) / 2.4))
                              : m_detail;
    constexpr double detailFadeEndLift = DetailLift - .25;
    const double previewLift = archiveLayout() ? ArchivePreviewLift : LegacyPreviewLift;
    const auto discFade = [previewLift](double lift) {
        return SceneMotion::smooth((lift - previewLift) / (detailFadeEndLift - previewLift));
    };
    const auto lightBackground = SceneAppearance::color("#eae5e1");
    const auto fogColor = SceneAppearance::blend(
        lightBackground, SceneAppearance::color(m_glassCase ? "#182132" : "#263136"), theme);
    // 竖屏取出唱片后，正视镜头上方会从远景地板变为清屏区域，两者沿用同一底色。
    const bool portraitArchive = m_width < m_height && m_mode != "boot" && !m_viewer->isOpen();
    const auto background = portraitArchive
                                ? fogColor
                                : SceneAppearance::blend(
                                      lightBackground,
                                      SceneAppearance::color(m_glassCase ? "#0e1420" : "#11181b"), theme);
    frame = {{"pendingAnimations", m_viewer->pending()},
             {"pointerCursor", m_cursor},
             {"aoProjection", m_aoProjection.json()},
             {"reference", m_sceneFreeze.has_value()},
             {"near", 5},
             {"far", 300},
             {"viewer", false},
             {"viewerReady", false},
             {"viewerState", QJsonObject{}},
             {"mode", m_mode},
             {"selected", m_selected},
             {"culledCards", 0},
             {"shadowCards", 0},
             {"returningCards", m_returning.size()},
             {"returningPartNodes", 0},
             {"globalSubdued", 0},
             {"returningMusicKeys", returningKeys},
             {"returningAgeMax", returningAgeMax},
             {"time", time},
             {"draws", draws},
             {"view", m_view.json()},
             {"projection", m_projection.json()},
             {"eye", m_eye.json()},
             {"background", background},
             {"fogColor", fogColor},
             {"fogNear", m_fogNear},
             {"fogFar", m_fogFar},
             {"detail", SceneMotion::smooth((detail - 0.25) / 0.55)},
             {"boot", m_boot.sample(time)},
             {"focus", m_focus},
             {"aperture", m_aperture}};
    if (m_width >= m_height && !m_reduced && m_mode != "boot") {
        const double opacity = discFade(m_actor.lift.value);
        frame["songDetailOpacity"] = opacity < .001 ? 0. : opacity;
    }

    QJsonArray actors;
    QByteArray actorBytes;
    const bool showSpines = m_glassCase || m_width >= m_height;
    const bool drawRackSpines = showSpines && (m_glassCase || archiveLayout() || decorativeArchive());
    const bool drawDetailSpine = showSpines && m_mode == "detail" && songDetail;
    QList<const Actor *> spineActors;
    const SceneMath::Frustum cameraFrustum(m_projection * m_view);
    const auto lightView = Matrix::camera({-6, 14, -5}, {}).inverse();
    int culled = 0;
    int shadowOnly = 0;
    const auto add = [&](const Actor &actor, bool selected) {
        if (!m_archiveRackOffsets.isEmpty() && !m_archiveRackOffsets.contains(actor.cell.lane)) {
            return;
        }
        const auto matrix = Matrix::compose(actor.position, actor.rotation);
        bool shadow = false;
        if (!selected && m_drawCulling) {
            const auto center = matrix.point(m_appearance.boundsCenter);
            const auto radius = m_appearance.boundsRadius + 0.1;
            if (!cameraFrustum.intersectsSphere(center, radius)) {
                const auto light = lightView.point(center);
                if (std::abs(light.x) > 16.1 + radius || std::abs(light.y) > 15.1 + radius) {
                    ++culled;
                    return;
                }
                shadow = true;
                ++shadowOnly;
            }
        }
        std::array<double, 20> state;
        std::copy(matrix.values.begin(), matrix.values.end(), state.begin());
        state[16] = actor.quality;
        state[17] = actor.clarity;
        state[18] = actor.theme;
        state[19] = 0;
        actorBytes.append(reinterpret_cast<const char *>(state.data()), sizeof(state));
        QJsonObject actorEntry{{"id", actor.id},
                               {"musicKey", actor.musicKey.isEmpty() ? QJsonValue(QJsonValue::Null)
                                                                     : QJsonValue(actor.musicKey)},
                               {"selected", selected},
                               {"shadowOnly", shadow}};
        if (m_glassCase) {
            // 透明主题的封侧明灭与光盘封面淡入淡出共用放入/放出进度。
            actorEntry["glassFade"] = SceneMotion::smooth(actor.lift.value / previewLift);
        } else if (m_mode != "boot") {
            // 归位时仍用该唱片自己的抬升高度，避免焦点转移时提前切回架上材质。
            // 在弹簧尾段前收束至原材质，避免稳定画面继续采样两套材质。
            const double fade = discFade(actor.lift.value);
            const double rackOpacity = 1. - .38 * SceneMotion::smooth(actor.lift.value / previewLift);
            actorEntry["rhineDetailFade"] = fade;
            actorEntry["rhineShellOpacity"] = std::lerp(rackOpacity, .20, fade);
        }
        actors.append(actorEntry);
        if ((drawRackSpines || (selected && drawDetailSpine)) && !shadow) {
            spineActors.append(&actor);
        }
        for (const auto &part : m_appearance.actorTemplate) {
            retained.insert(-(actor.id * 256 + part.toObject()["partIndex"].toInt() + 1));
        }
    };
    if (activeActorVisible(songDetail)) {
        add(m_actor, true);
    }
    for (const auto &actor : m_returning) {
        if (archiveActorInSlot(actor.cell.lane)) { add(actor, false); }
    }
    frame["culledCards"] = culled;
    frame["shadowCards"] = shadowOnly;
    frame["actorTemplate"] = m_appearance.actorTemplate;
    if (m_glassCase) {
        frame["glassCase"] = true;
    }
    frame["appearanceRevision"] = double(m_appearance.revision);
    frame["actors"] = actors;
    failure = m_cards.expand(frame, actorBytes, drawBuffers);
    for (auto entry = drawBuffers.begin(); entry != drawBuffers.end();) {
        if (!retained.contains(entry.key())) {
            entry = drawBuffers.erase(entry);
        } else {
            ++entry;
        }
    }
    auto decryption = m_decryption.frame;
    decryption["clarity"] = m_decryption.clarity;
    decryption["modelClarity"] = m_actor.clarity;
    const auto round = [](Vector value) {
        const auto rounded = [](double value) { return std::floor(value * 10000 + 0.5) / 10000; };
        return QJsonArray{rounded(value.x), rounded(value.y), rounded(value.z)};
    };
    if (archiveLayout()) {
        // 以连续弹簧相机当前所在列为中心维护 7 排文字与编号窗口，配合边缘距离淡出消除切行时的突兀消失。
        QVector<int> labelLanes;
        if (m_archiveOverviewTarget || m_archiveOverview > .01) {
            const int cameraCenterLane = nearestArchiveLane(m_columnCamera.value / 5.2 + 2.0);
            labelLanes = archiveOverviewLanes(3, cameraCenterLane);
        }
        emitArchiveMetadata(labelLanes, spineActors, drawRackSpines);
    } else if (drawRackSpines || drawDetailSpine) {
        emitArchiveMetadata({}, spineActors, drawRackSpines);
    } else {
        m_archiveIndexHits.clear();
    }
    const auto cell = [](Cell value) { return QJsonObject{{"lane", value.lane}, {"row", value.row}}; };
    QJsonArray pulses;
    for (const auto &pulse : m_pulses) {
        auto value = cell(pulse.cell);
        value["time"] = pulse.time;
        pulses.append(value);
    }
    const auto projection = m_projection * m_view * Matrix::compose(m_actor.position, m_actor.rotation);
    const auto project = [&](Vector point) {
        const auto value = projection.point(point);
        return QJsonArray{std::floor((value.x + 1) * m_width / 2 + 0.5),
                          std::floor((1 - value.y) * m_height / 2 + 0.5)};
    };
    frame["stats"] =
        QJsonObject{{"loaded", true},
                    {"fieldOfView", m_fov},
                    {"decryption", decryption},
                    {"topLeft", project({-2.5, 3.7, 0})},
                    {"topRight", project({2.5, 3.7, 0})},
                    {"labelTopLeft", project({-1.855, 3.27, 0.255})},
                    {"labelBottomLeft", project({-1.855, 2.81, 0.255})},
                    {"modelPosition", round(m_actor.position)},
                    {"cameraPosition", round(m_eye)},
                    {"selectedCell", cell(archiveStableCell(m_actor.cell))},
                    {"selectedSlot", fileLocation(m_selected).lane * 32 + fileLocation(m_selected).row},
                    {"archiveCount", m_drawnCells.size()},
                    {"archiveCandidates", m_cells.size()},
                    {"returningFiles", m_returning.size()},
                    {"pulses", pulses},
                    {"clearance", m_clearance},
                    {"coordinateOrigin", cell(m_origin)},
                    {"holdingArchive", m_holding}};
    static const bool traceCameraTail = qEnvironmentVariableIntValue("RHINE_CAMERA_TAIL_TRACE") == 1;
    if (traceCameraTail || m_profileFrames) {
        auto stats = frame["stats"].toObject();
        stats["cameraTail"] = QJsonArray{m_columnCamera.value + 5.2 * m_origin.lane, m_fov,
                                         m_rail.value - .62 * m_origin.row, m_archiveOverview, m_clock,
                                         std::abs(m_columnCamera.velocity) > .002 ||
                                         std::abs(m_rail.velocity) > .002 ||
                                         std::abs(m_archiveOverview - double(m_archiveOverviewTarget)) > .002 ||
                                         std::abs(m_archiveOverviewCamera - double(m_archiveOverviewTarget)) > .002,
                                         m_archiveRackOffsets.size(), m_drawnCells.size()};
        frame["stats"] = stats;
    }
}
void NativeScene::emitArchiveMetadata(const QVector<int> &overviewLanes,
                                      const QList<const Actor *> &visibleActors, bool drawRackSpines) {
    SceneDrawData spineBuffer;
    const auto count = (drawRackSpines ? m_drawnCells.size() : 0) + visibleActors.size();
    spineBuffer.matrices.reserve(count * 64);
    if (m_glassCase) {
        spineBuffer.themes.reserve(count * qsizetype(sizeof(float)));
    }
    spineBuffer.ids.reserve(count);
    QHash<int, Matrix> rackTransforms;
    const bool hasTracks = archiveLayout();
    const bool showTitles = showsArchiveSpineTitles();
    const bool useSlotSpines = !m_archiveEnabled && !showTitles && m_mode != "boot";
    const double glassLiftScale = hasTracks ? ArchivePreviewLift : LegacyPreviewLift;
    int priorityLane = m_archiveOverviewTarget ? m_archivePreviewCell.lane : m_archiveCell.lane;
    if (useSlotSpines) {
        priorityLane = m_actor.cell.lane;
    }
    const auto spineMetadata = [&](Cell cell, const Actor *actor) -> QJsonValue {
        QJsonObject item;
        if (hasTracks) {
            item = archiveSong(cell);
        } else if (useSlotSpines) {
            item = actor && !actor->spineItem.isEmpty() ? actor->spineItem
                                                       : m_archiveSlotSpines.value(fileAt(cell));
        }
        const auto title = item.value("title").toString();
        const auto cover = item.value("cover");
        const bool hasContent = !title.isEmpty() || (!showTitles && !cover.toString().isEmpty());
        // 竖屏透明主题仍按封面取色。冷歌单的占位唱片也提交底条，保留模型和封条的一一对应。
        if (!hasContent || (actor && !actor->musicKey.isEmpty() && item.value("key").toString() != actor->musicKey)) {
            return QJsonValue::Null;
        }
        QJsonObject spine{{"key", item.value("key")},
                          {"title", showTitles ? title : QString()},
                          {"cover", cover},
                          {"priority", std::abs(cell.lane - priorityLane) <= 1}};
        if (useSlotSpines && actor == &m_actor) {
            spine["focused"] = true;
        }
        return spine;
    };
    const auto spineIndex = [&](qsizetype slot) { return m_glassCase ? m_glassInstanceOrder.at(slot) : slot; };
    const bool cacheRackSpines = drawRackSpines && hasTracks;
    QJsonArray spines;
    if (cacheRackSpines) {
        // Camera movement changes matrices each frame. Reuse the track metadata while the visible rack cells agree.
        if (!m_rackSpineMetadata || m_rackSpineMetadata->priorityLane != priorityLane ||
            m_rackSpineMetadata->showTitles != showTitles || m_rackSpineMetadata->glass != m_glassCase ||
            m_rackSpineMetadata->cells != m_drawnCells) {
            QJsonArray rackSpines;
            for (qsizetype slot = 0; slot < m_drawnCells.size(); ++slot) {
                rackSpines.append(spineMetadata(m_drawnCells.at(spineIndex(slot)), nullptr));
            }
            m_rackSpineMetadata = RackSpineMetadata{m_drawnCells, std::move(rackSpines),
                                                   priorityLane, showTitles, m_glassCase};
        }
        spines = m_rackSpineMetadata->spines;
    }
    const auto append = [&](Cell cell, const Matrix &matrix, const Actor *actor, bool drawSpine, float glow) {
        // 未预取的歌单也有实体架位，其标识不依赖曲目或封面是否已经载入。
        if (cell.row == m_archivePreviewCell.row && overviewLanes.contains(cell.lane)) {
            rackTransforms.insert(cell.lane, matrix);
        }
        if (!drawSpine) {
            return;
        }
        if (!cacheRackSpines || actor) {
            spines.append(spineMetadata(cell, actor));
        }
        spineBuffer.matrices.append(matrix.bytes());
        if (m_glassCase) {
            spineBuffer.themes.append(reinterpret_cast<const char *>(&glow), sizeof(glow));
        }
        const auto stableCell = archiveStableCell(cell);
        spineBuffer.ids.append(quint32(quint16(stableCell.lane)) << 16 | quint16(stableCell.row));
    };
    // 资料库栏目标识仍需要架位变换，即使竖屏莱茵主题不绘制封条。
    for (qsizetype slot = 0; (drawRackSpines || hasTracks) && slot < m_drawnCells.size(); ++slot) {
        // 封条的图集槽位和邻接索引沿用玻璃架位顺序，呼吸时不用按距离反复重排。
        const auto i = spineIndex(slot);
        const float glow =
            m_glassCase ? float(SceneMotion::smooth(hoverLift(m_drawnCells[i]) / glassLiftScale)) : 0.f;
        append(m_drawnCells[i], m_drawnMatrices[i], nullptr, drawRackSpines, glow);
    }
    const auto appendActor = [&](const Actor &actor) {
        const bool focused = &actor == &m_actor && m_mode == "detail";
        if ((focused || archiveActorInSlot(actor.cell.lane)) &&
            (m_archiveRackOffsets.isEmpty() || m_archiveRackOffsets.contains(actor.cell.lane))) {
            const float glow =
                m_glassCase ? float(SceneMotion::smooth(actor.lift.value / glassLiftScale)) : 0.f;
            const bool visible = visibleActors.contains(&actor);
            if (visible && focused) {
                // 详情页主体沿用该实例的几何，由 Engine 填入当前歌曲的标题和封面。
                frame["archiveSpineFocus"] = int(spines.size());
            }
            append(actor.cell, Matrix::compose(actor.position, actor.rotation), &actor, visible, glow);
        }
    };
    for (const auto &actor : m_returning) {
        appendActor(actor);
    }
    appendActor(m_actor);
    if (!spines.isEmpty()) {
        auto draws = frame["draws"].toArray();
        draws.append(archiveSpineDraw(int(spines.size()), m_glassCase));
        frame["draws"] = draws;
        frame["archiveSpines"] = spines;
        if (!drawRackSpines) {
            frame["archiveSpineFocusedOnly"] = true;
        }
        frame["archiveSpineReducedMotion"] = m_reduced;
        drawBuffers.insert(ArchiveSpineDrawId, std::move(spineBuffer));
    }
    if (!hasTracks) {
        m_archiveIndexHits.clear();
        return;
    }
    // 标识沿唱片顶面展开，贴近架位下沿（-X 唱片脊一侧）对齐，并沿 +Z 留足全名展开空间。
    // 3D 架位整体沿 -Z 左移后，文字层按等量反向补偿，使文字屏幕位置不变、取出的唱片位于文字左方。
    constexpr double height = 2.9;
    constexpr double width = height * (2048. / 192.);
    constexpr double bottomAlignX = -1.85;
    const double anchorLeftZ = -5.8 + ArchiveOverviewRailShiftZ * m_archiveOverview;
    const auto top = m_appearance.boundsTopCenter;
    const Matrix local{{0, 0, width, 0, height, 0, 0, 0, 0, 1, 0, 0,
                        top.x + bottomAlignX, top.y + .92, top.z + anchorLeftZ + width / 2., 1}};
    // 三维索引标尺位于取出唱片左侧（-Z），始终沿统一水平基准面保持笔直，并向两端延伸到视口范围之外。
    constexpr double indexWidth = 3.6;
    constexpr double indexHeight = 2.2;
    constexpr double indexLocalCenterZ = -3.27;
    constexpr double indexRailU = 0.14 - 0.5;
    const double overviewBaseline = SceneMotion::cinematicField(12, 2, 26.56);
    const double railY = -4.6 + overviewBaseline + 0.28 + top.y + 0.92;
    const double rackBaseZ = rackTransforms.isEmpty() ? (-2.17 - ArchiveOverviewRailShiftZ * m_archiveOverview)
                                                      : rackTransforms.constBegin()->values[14];
    const double badgeCenterZ = rackBaseZ + top.z + indexLocalCenterZ;
    const double railZ = badgeCenterZ + indexRailU * indexWidth;
    const double trackX = m_columnCamera.value;
    const double cameraLane = trackX / 5.2 + 2.0;
    const auto edgeFade = [&](int lane) {
        const double dist = std::abs(double(lane) - cameraLane);
        // 视野主体（±2.35 排）保持完全清晰，向外（2.35 -> 3.50 排）按平滑曲线淡出至 0，
        // 跨过 7 排窗口边界时严格连续归零，3D 歌单文字与编号同步淡入淡出。
        const double t = std::clamp((dist - 2.35) / (3.50 - 2.35), 0., 1.);
        return float(1. - t * t * (3. - 2. * t));
    };
    const double overviewFade = SceneMotion::smooth((m_archiveOverview - 0.06) / 0.84);
    const SceneMath::Frustum frustum(m_projection * m_view);
    const double radius = std::hypot(width, height) / 2.;
    const int focusLane = m_archivePreviewCell.lane;
    QJsonArray labels;
    SceneDrawData labelBuffer;
    struct IndexBadge {
        int lane = 0;
        int stableLane = 0;
        int position = 0;
        Matrix model;
        float fade = 1.f;
        float selection = 0.f;
    };
    QVector<IndexBadge> badges;
    m_archiveIndexHits.clear();
    for (const int lane : overviewLanes) {
        const int logicalLane = displayArchiveLane(lane);
        const auto rack = rackTransforms.constFind(lane);
        const auto column = m_archiveColumns.constFind(logicalLane);
        if (rack == rackTransforms.cend() || column == m_archiveColumns.cend()) {
            continue;
        }
        const auto model = *rack * local;
        if (!frustum.intersectsSphere(model.point({}), radius)) {
            continue;
        }
        const int stableLane = archiveStableCell({lane, m_archivePreviewCell.row}).lane;
        const int position = 2 - logicalLane;
        const float fade = edgeFade(lane);
        auto label = column->metadata;
        label["position"] = position;
        label["selected"] = lane == focusLane;
        labels.append(label);
        labelBuffer.matrices.append(model.bytes());
        labelBuffer.themes.append(reinterpret_cast<const char *>(&fade), sizeof(fade));
        labelBuffer.ids.append(quint32(stableLane));

        const double badgeX = (lane - 2) * 5.2 - trackX + top.x + bottomAlignX;
        const Matrix indexModel{{0., 0., indexWidth, 0., indexHeight, 0., 0., 0., 0., 1., 0., 0.,
                                 badgeX, railY, badgeCenterZ, 1.}};
        const bool selected = lane == focusLane;
        const bool hovered = !selected && m_archiveIndexHover && *m_archiveIndexHover == lane;
        const float selWeight = selected ? 1.f : (hovered ? 0.45f : 0.f);
        badges.append({lane, stableLane, position, indexModel, fade, selWeight});
        if (fade > 0.05f) {
            m_archiveIndexHits.append({indexModel, indexModel.inverse(), lane, position, -0.54, 0.54, -0.58, 0.58});
            // 同步注册 3D 歌单文字本身的三维射线命中区，支持直接点击歌单名切换或确认。
            const QString titleText = column->metadata["title"].toString().simplified();
            double logicalAdvance = 64.;
            for (const QChar ch : titleText) {
                logicalAdvance += ch.unicode() > 0x7f ? 92. : 54.;
            }
            constexpr double labelLogicalWidth = 256. * (2048. / 192.);
            const double spanFraction = std::clamp(std::max(440., logicalAdvance) / labelLogicalWidth, 0.16, 1.0);
            m_archiveIndexHits.append(
                {model, model.inverse(), lane, position, -0.52, -0.5 + spanFraction, -0.52, 0.52});
        }
    }
    if (!badges.isEmpty()) {
        std::sort(badges.begin(), badges.end(),
                  [](const IndexBadge &a, const IndexBadge &b) { return a.lane < b.lane; });
        QJsonArray indexItems;
        SceneDrawData indexBuffer;
        const auto appendTheme = [&](float value) {
            indexBuffer.themes.append(reinterpret_cast<const char *>(&value), sizeof(value));
        };
        // 先提交贯穿整个显示范围且延伸到视口外的笔直粗轨道段，再提交各行标牌，保证节点与准星精确压在直线上。
        constexpr double ribbonWidth = 0.90;
        constexpr int railHalfSpanLanes = 12;
        for (int segLane = focusLane - railHalfSpanLanes; segLane < focusLane + railHalfSpanLanes; ++segLane) {
            const double fromX = (segLane - 2) * 5.2 - trackX + top.x + bottomAlignX;
            const double toX = (segLane + 1 - 2) * 5.2 - trackX + top.x + bottomAlignX;
            const double centerX = (fromX + toX) * 0.5;
            const Matrix segment{{0., 0., ribbonWidth, 0., toX - fromX, 0., 0., 0.,
                                  0., 1., 0., 0., centerX, railY, railZ, 1.}};
            const int segStableLane = archiveStableCell({segLane, m_archivePreviewCell.row}).lane;
            indexBuffer.matrices.append(segment.bytes());
            appendTheme(1.f);
            indexBuffer.ids.append((quint32(quint16(segStableLane)) << 1) | 1u);
            indexItems.append(QJsonObject{{"code", -2.}, {"dist", 1.}});
        }
        for (const auto &badge : badges) {
            indexBuffer.matrices.append(badge.model.bytes());
            appendTheme(badge.selection);
            indexBuffer.ids.append((quint32(quint16(badge.stableLane)) << 1) | 0u);
            indexItems.append(QJsonObject{{"code", double(badge.position + 1)},
                                          {"dist", double(badge.fade)},
                                          {"position", badge.position},
                                          {"selected", badge.selection > 0.5f}});
        }
        // 最后提交固定在中心焦点槽位的黄色定位指示器，滚动切行时编号沿笔直轨道平滑滑入其中。
        const Matrix fixedReticle{{0., 0., indexWidth, 0., indexHeight, 0., 0., 0., 0., 1., 0., 0.,
                                   top.x + bottomAlignX, railY, badgeCenterZ, 1.}};
        indexBuffer.matrices.append(fixedReticle.bytes());
        appendTheme(1.f);
        indexBuffer.ids.append(0xFFFFFFFFu);
        indexItems.append(QJsonObject{{"code", -3.}, {"dist", 1.}});
        auto draws = frame["draws"].toArray();
        draws.append(QJsonObject{{"id", ArchiveIndexDrawId},
                                 {"mesh", ArchiveIndexMesh},
                                 {"name", "Archive_Index"},
                                 {"count", indexItems.size()},
                                 {"instanced", true},
                                 {"transparent", true},
                                 {"depthTest", false},
                                 {"depthWrite", false},
                                 {"side", 0},
                                 {"opacity", overviewFade},
                                 {"order", 99}});
        frame["draws"] = draws;
        frame["archiveIndexItems"] = indexItems;
        drawBuffers.insert(ArchiveIndexDrawId, std::move(indexBuffer));
    }
    if (!labels.isEmpty()) {
        auto draws = frame["draws"].toArray();
        draws.append(QJsonObject{{"id", ArchiveHudDrawId},
                                 {"mesh", ArchiveHudMesh},
                                 {"name", "Archive_HUD"},
                                 {"count", labels.size()},
                                 {"instanced", true},
                                 {"transparent", true},
                                 {"depthTest", false},
                                 {"depthWrite", false},
                                 {"side", 0},
                                 {"opacity", overviewFade},
                                 {"order", 100}});
        frame["draws"] = draws;
        frame["archiveHudLabels"] = labels;
        drawBuffers.insert(ArchiveHudDrawId, std::move(labelBuffer));
    }
    frame["archiveOverview"] = m_archiveOverview;
    if (m_archiveOverview > 0.001) {
        frame["lightEmitter"] = Matrix::compose(m_overviewLightPosition, {0, 0, 0}).json();
        frame["selectedEmission"] = m_overviewSelectedEmission;
    }
}
