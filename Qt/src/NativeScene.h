#pragma once
#include "NativeCards.h"
#include "NativePicking.h"
#include "SceneAppearance.h"
#include "SceneDrag.h"
#include "SceneMath.h"
#include "SceneMotion.h"
#include "SceneTypes.h"
#include <QHash>
#include <QJsonArray>
#include <QPoint>
#include <QJsonObject>
#include <QPointF>
#include <array>
#include <cmath>
#include <functional>
#include <memory>
#include <optional>

class NativeViewer;

class NativeScene {
  public:
    explicit NativeScene(QString root);
    ~NativeScene();
    bool ready() const;
    QJsonObject sample(double time, bool advance = true, bool songDetail = false);
    bool bootFinishedAt(double time) const {
        return m_mode == "boot" && m_freeze.value_or(time - m_bootStart) >= 35.;
    }
    void syncBootClock(double time) { m_bootStart = time - BootStartOffset; }
    void setMode(QString mode);
    void select(int index, QJsonObject navigation = {});
    void navigate(QString axis, int direction);
    int selection() const;
    QString mode() const {
        return m_mode;
    }
    bool viewerOpen() const;
    bool viewerTargetVisible() const;
    bool detailSettled() const;
    bool themeSettled() const {
        return m_theme.settled(m_clock);
    }
    bool isSelectedCell(SceneMotion::Cell cell) const {
        return cell == m_actor.cell;
    }
    void resize(double width, double height);
    void theme(bool dark);
    void setGlassCase(bool requested);
    bool glassCaseRequested() const {
        return m_glassCaseRequested;
    }
    bool glassCase() const {
        return m_glassCase;
    }
    bool showsArchiveSpineTitles() const {
        return !m_glassCase || m_width >= m_height;
    }
    void reduced(bool value);
    void energyIdle(bool value);
    void musicIdentity(QString key);
    void musicClear();
    void setArchiveColumns(QJsonArray columns, int position, int track);
    bool trySelectArchiveCell(int position, int track);
    void setArchiveSlotSpines(QHash<int, QJsonObject> spines);
    void clearArchiveColumns();
    void setArchiveOverviewPositions(std::optional<QSet<int>> positions, int anchorIndex = 0);
    void setArchiveGesture(bool overview, double laneOffset = 0, double rowOffset = 0,
                           bool directLane = false);
    void setArchiveCommitOffset(double laneOffset, double rowOffset);
    double archiveLaneCameraOffset() const;
    bool hasArchiveColumns() const {
        return m_archiveEnabled;
    }
    bool hasArchiveTracks() const { return m_archiveHasTracks; }
    const QList<QJsonObject> &archiveLabelNeighbors() const {
        return m_archiveLabelNeighbors;
    }
    QPointF archiveColumnAxis() const;
    double archiveColumnPitch() const;
    std::optional<QPoint> archivePick(double x, double y);
    struct ArchiveIndexTarget { int position; int laneOffset; };
    std::optional<ArchiveIndexTarget> archiveIndexPick(double x, double y) const;
    void setArchiveIndexHover(std::optional<QPointF> point);
    void pointer(QString type, double x, double y, double delta = 0);
    std::optional<SceneMotion::Cell> pick(double x, double y);
    void openViewer();
    void coverFront(bool front = true);
    void viewerAction(QString action);
    void viewerKey(QString key);
    void trimMemory();
    void freeze(std::optional<double> time);
    bool review(QString mode);
    struct FrameTimings {
        double simulateMs = 0;
        double metadataMs = 0;
        double buffersMs = 0;
        double engineMs = 0;
        double archiveSyncMs = 0;
        double applicationMs = 0;
        double hudDrawMs = 0;
    };
    FrameTimings timings;
    void profileFrames(bool enabled) {
        m_profileFrames = enabled;
    }
    bool isProfiling() const {
        return m_profileFrames;
    }
    bool changed() const {
        return m_changed;
    }
    void diagnostics(bool enabled) {
        m_diagnostics = enabled;
    }
    void captureOnly(bool enabled) {
        m_captureOnly = enabled;
    }
    void drawCulling(bool enabled) {
        m_drawCulling = enabled;
        m_changed = true;
    }
    QJsonObject frame;
    SceneDrawBuffers drawBuffers;
    QString failure;

  private:
    using Vector = SceneMath::Vector;
    using Matrix = SceneMath::Matrix;
    using Cell = SceneMotion::Cell;
    struct Actor {
        int id = 2;
        Cell cell{2, 12};
        Vector position;
        Vector rotation;
        SceneMotion::Spring lift;
        std::optional<double> returnY;
        double quality = 0;
        double clarity = 0;
        double theme = 0;
        QString musicKey;
        QJsonObject spineItem;
        bool returningFromDetail = false;
        /// E04：归位已存在多久（秒）。用来丢弃"最老的一份"，也用来观察积压年龄。
        double age = 0;
    };
    struct Cinema {
        double time;
        double reveal;
        double zoom;
    };
    using Pulse = SceneMotion::FieldPulse;
    QString m_root;
    bool m_glassCaseRequested = false;
    bool m_glassCase = false;
    SceneAppearance m_appearance;
    SceneMotion::BootTimeline m_boot;
    NativeCards m_cards;
    NativePicking m_picking;
    std::unique_ptr<NativeViewer> m_viewer;
    struct ArchiveColumn {
        QJsonObject metadata;
        QJsonArray songs;
        int selected = 0;
        int firstRow = 12;
        bool operator==(const ArchiveColumn &other) const = default;
    };
    QHash<int, ArchiveColumn> m_archiveColumns;
    QHash<int, QJsonObject> m_archiveSlotSpines;
    struct RackSpineMetadata {
        QVector<Cell> cells;
        QJsonArray spines;
        int priorityLane;
        bool showTitles;
        bool glass;
    };
    std::optional<RackSpineMetadata> m_rackSpineMetadata;
    QVector<int> m_archiveLaneOrder;
    std::optional<QSet<int>> m_archiveOverviewPositions;
    int m_archiveFilterAnchor = 0;
    int displayArchiveLane(int lane) const;
    bool archiveActorInSlot(int lane) const;
    void rebuildArchiveLaneOrder();
    void invalidateArchiveSelectionMetadata();
    void syncArchiveActorSong(const QString &priorKey);
    QHash<int, double> m_archiveRackDropStarts;
    QHash<int, double> m_archiveRackOffsets;
    double m_archiveNextRackDrop = 0;
    bool m_archiveRacksDropping = false;
    QHash<int, double> m_archiveLift;
    QHash<Cell, SceneMotion::Spring> m_archivePreviewLifts;
    SceneMotion::Spring m_overviewLightLane{2, 0};
    SceneMotion::Spring m_overviewLightY{0, 0};
    Vector m_overviewLightPosition;
    double m_overviewSelectedEmission = 1.;
    double m_breathingPhase = 0.;
    bool m_overviewLightInitialized = false;
    Cell m_archiveCell{2, 12};
    Cell m_archivePreviewCell{2, 12};
    std::optional<Cell> m_archiveLabelCenter;
    QList<QJsonObject> m_archiveLabelNeighbors;
    bool m_archiveLabelIncludesAdjacent = false;
    void updateArchiveLabelNeighbors(bool archive);
    int m_archiveFirstLane = 2;
    int m_archiveLanePeriod = 1;
    struct ArchiveIndexHit {
        Matrix model;
        Matrix inverseModel;
        int lane = 0;
        int position = 0;
        double minU = -0.54;
        double maxU = 0.54;
        double minV = -0.58;
        double maxV = 0.58;
    };
    QVector<ArchiveIndexHit> m_archiveIndexHits;
    std::optional<int> m_archiveIndexHover;
    std::optional<QPointF> m_archiveCommitOffset;
    static constexpr int ArchiveOverviewRacksPerSide = 4;
    static constexpr double ArchiveOverviewRackStep = 0.8;
    static constexpr double ArchiveOverviewRailShiftZ = 7.4;
    static constexpr double ArchivePreviewLift = 0.70;
    static constexpr double LegacyPreviewLift = 0.4;
    static constexpr double DetailLift = 4.05;
    double m_archiveLaneOffset = 0;
    double m_archiveRowOffset = 0;
    double m_archiveOverview = 0;
    double m_archiveOverviewCamera = 0;
    bool m_archiveLaneDirect = false;
    bool m_archiveEnabled = false;
    bool m_archiveHasTracks = false;
    bool m_archiveOverviewTarget = false;
    bool m_archiveInitialized = false;
    QString m_lastMusicIdentity;
    bool archiveLayout() const {
        return m_archiveEnabled && m_archiveHasTracks && m_mode != "boot";
    }
    bool decorativeArchive() const {
        return m_archiveEnabled && !m_archiveHasTracks && m_mode == "archive";
    }
    int canonicalArchiveLane(int lane) const;
    int nearestArchiveLane(double lane) const;
    QVector<int> archiveOverviewLanes(int racksPerSide, std::optional<int> centerLane = std::nullopt) const;
    void updateArchiveRackDrops(const QVector<int> &lanes, double time);
    int archiveTrackIndex(Cell cell) const;
    Cell archiveStableCell(Cell cell) const;
    void rebaseArchive();
    QJsonObject archiveSong(Cell cell, bool sourceLane = false) const;
    void selectCell(Cell cell);
    void emitArchiveMetadata(const QVector<int> &overviewLanes, const QList<const Actor *> &visibleActors,
                             bool drawRackSpines);
    std::array<QVector<int>, 5> m_columns;
    std::array<int, 5> m_memories{};
    Actor m_actor;
    QVector<Actor> m_returning;
    QVector<Cell> m_cells;
    QVector<Cell> m_drawnCells;
    QList<qsizetype> m_glassInstanceOrder;
    QVector<quint32> m_glassSourceIds;
    QVector<quint32> m_glassSortedIds;
    QVector<Matrix> m_drawnMatrices;
    SceneMotion::ThemeWave m_theme;
    SceneMotion::Decryption m_decryption;
    SceneMotion::Spring m_rail;
    SceneMotion::Spring m_shoulder{12, 0};
    SceneMotion::Spring m_laneFocus{2, 0};
    SceneMotion::Spring m_columnCamera;
    Cell m_origin;
    Vector m_eye{-62.26, 35.98, 43.28};
    Vector m_aim{-0.5, 1.1, 0.4};
    Matrix m_view;
    Matrix m_projection;
    Matrix m_aoProjection;
    double m_fov = 6.15;
    double m_width = 1920;
    double m_height = 1080;
    double m_fogNear = 22;
    double m_fogFar = 47;
    double m_focus = 1;
    double m_aperture = 0;
    double m_clock = 0;
    double m_last = -1.;
    static constexpr double BootStartOffset = 1.76;
    double m_bootStart = -BootStartOffset;
    double m_reveal = 0;
    double m_targetReveal = 0;
    double m_detail = 0;
    double m_targetDetail = 0;
    double m_rotation = 0;
    double m_targetRotation = 0;
    double m_scanTime = 29.1;
    double m_scanBlend = 0;
    double m_lastInteraction = 0;
    double m_idleGain = 0;
    double m_pulseGain = 1;
    double m_clearance = 0;
    bool m_canInspect = false;
    bool m_looping = false;
    bool m_profileFrames = false;
    bool m_diagnostics = false;
    bool m_captureOnly = false;
    bool m_drawCulling = true;
    bool m_changed = true;
    bool m_reduced = false;
    bool m_energyIdle = false;
    int m_selected = 0;
    int m_nextActor = 3;
    QString m_mode = "boot";
    QString m_cursor = "default";
    QVector<Pulse> m_pulses;
    SceneMotion::ArchiveField m_field;
    std::optional<Cinema> m_cinema;
    mutable QHash<qint64, double> m_fieldCache;
    std::optional<double> m_freeze;
    std::optional<double> m_sceneFreeze;
    std::optional<Cell> m_hover;
    QHash<Cell, double> m_hoverLifts;
    std::optional<QPointF> m_pendingHover;
    QPointF m_pointer;
    QPointF m_down;
    QPointF m_previous;
    bool m_captured = false;
    bool m_moved = false;
    bool m_browsing = false;
    bool m_dragging = false;
    bool m_holding = false;
    bool m_navigating = false;
    SceneMotion::ArchiveDrag m_drag;
    std::optional<SceneMotion::DragPosition> m_dragTrack;
    SceneMotion::DragPosition m_startTrack;
    std::optional<SceneMotion::ArchivePlaneMomentum> m_momentum;
    double m_momentumTime = 0;
    bool activeActorVisible(bool songDetail) const;
    void update(double time, std::optional<Cinema> cinema, bool songDetail = false);
    void updateCamera(double seconds, std::optional<Cinema> cinema, const Actor &focusActor);
    void emitFrame(double time, bool songDetail);
    void rebase();
    void resetPointer(bool stopMomentum = true);
    void moveArchive(double x, double y);
    void navigatePlane(SceneMotion::DragPosition coordinate);
    SceneMotion::DragProjection dragProjection() const;
    bool canBrowse() const;
    int fileAt(Cell cell) const;
    Cell fileLocation(int index) const;
    Vector cellPosition(Cell cell) const;
    void pulse(Cell cell);
    double field(double row, double lane) const;
    double hoverLift(Cell cell) const;
    double archivePreviewLift(Cell cell) const;
    QVector<Cell> visibleCells(double trackX, double trackZ, const QVector<int> &lanes) const;
    bool intersectsCard(const SceneMath::Frustum &frustum, Vector position) const;
    static QJsonObject read(QString path);
};
