#include <QtGlobal>
#include <QLibraryInfo>
#ifdef Q_OS_MACOS
#include <QScreen>
#endif
#include "RhiScene.h"
#if RHINE_SENTRY
#include "SentryTelemetry.h"
#include <QCoreApplication>
#endif
#include "CrashDiagnostics.h"
#ifdef Q_OS_DARWIN
#include "render/MetalFxBackend.h"
#include "render/MetalFramePresentation.h"
#include "render/FrameGenerationHistory.h"
#include "render/MetalTemporalResolve.h"
#endif
#include "render/ArchiveHudLabel.h"
#include "render/ArchiveTextReveal.h"
#include "render/ArchiveIndexDigits.h"
#include "render/CoverPrepBudget.h"
#include "render/HotPathProbe.h"
#include "render/MaterialSlotKey.h"
#include "render/SceneSyncCache.h"
#include "render/MotionPass.h"
#include "render/RenderModePolicy.h"
#include "render/RenderPolicy.h"
#include "render/ScenePostProcess.h"
#include "render/VulkanResourceProbe.h"
#include "render/VulkanResourcePolicy.h"
#include "render/MemoryProbe.h"
#ifdef Q_OS_LINUX
#include "fg/FgFrameTap.h"
#endif
#include "fg/FgCapability.h"
#include <cstdio>
#include "DiscGeometry.h"
#include "ArchiveTextureWorker.h"
#include "DiscLabelCache.h"
#include "Engine.h"
#include "Glyphs.h"
#include <QDateTime>
#include <QFile>
#include <QJsonDocument>
#include <QMatrix4x4>
#include <QMutex>
#include <QPainter>
#include <QOffscreenSurface>
#include <QQueue>
#include <QRunnable>
#include <QThreadPool>
#include <QtConcurrentRun>
// Qt 6.8+ 的 qrhi.h 已提供各后端初始化参数，无需引用不存在的后端头文件。
#include <rhi/qrhi.h>
#if QT_CONFIG(vulkan) && __has_include(<vulkan/vulkan.h>) && !defined(Q_OS_DARWIN)
#include <QVulkanFunctions>
#include <QVulkanInstance>
#define RHINE_HAVE_VULKAN_TYPES 1
#else
#define RHINE_HAVE_VULKAN_TYPES 0
#endif

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <map>
#include <vector>

// 烘焙场景与最终合成共用唯一渲染入口。
namespace RhineRendering {
// 同一渲染通道和 GLSL 方程经 Qt Shader Tools 编译为 Metal / HLSL / SPIR-V。
struct PackedMatrix {
    float elements[16];
    PackedMatrix(const QMatrix4x4 &value = QMatrix4x4()) {
        std::copy_n(value.constData(), 16, elements);
    }
};
struct Globals {
    PackedMatrix view, projection, shadow, inverseProjection, aoProjection, aoInverseProjection;
    QVector4D eye, fogColor, fog, viewport, clip;
    PackedMatrix correction;
    QVector4D backend;
    PackedMatrix emitterWorld;
    PackedMatrix emitterInverse;
    QVector4D opticalLight;
    QVector4D emissionColor;
    // 法线图集的实际位宽（x=1 表示 RGBA8）。着色器据此决定是否乘回 4.0/0.25，
    // 与 C++ 的纹理格式共用同一个运行时判定，不再依赖编译宏。
    QVector4D normalParams;
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
    PackedMatrix previousViewProjection;
    PackedMatrix currentViewProjection;
#endif
};
struct Surface {
    QVector4D color, physical, optics, attenuation, extra, flags, darkColor, emission;
};
struct Instance {
    PackedMatrix model;
    QVector4D state;
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
    // 上一帧模型矩阵：运动矢量随主渲染同一趟输出，不再需要第二趟几何。
    PackedMatrix previousModel;
#endif
};
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
static_assert(sizeof(Globals) == 848);
#else
static_assert(sizeof(Globals) == 720);
#endif
static_assert(sizeof(Surface) == 128);
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
static_assert(sizeof(Instance) == 144);
#else
static_assert(sizeof(Instance) == 80);
#endif
// 与主渲染路径一致：封面最高 1024²，带 mip 后单张约 5.3 MiB，预算需按此放宽。
static constexpr qint64 MUSIC_TEXTURE_BUDGET_BYTES = 64 * 1024 * 1024;
// 封面合成与 mip 链生成搬到工作线程后的三个上限。
//  · COVER_PREP_MAX_INFLIGHT：同时在算的封面数。切歌很快时若无上限，会瞬间堆出十几份
//    5 MiB 的中间图；超过上限就让这一帧先不算，下一帧再发（不降级成同步）。
//  · COVER_UPLOAD_QUEUE_LIMIT：已经算完、等上传预算的成品条数上限，超出丢最旧的。
//  · COVER_LATENCY_SAMPLES：首次可见延迟只保留最近 N 次，探针报均值/最大值。
static constexpr int COVER_PREP_MAX_INFLIGHT = 4;
static constexpr int COVER_UPLOAD_QUEUE_LIMIT = 16;
static constexpr int COVER_LATENCY_SAMPLES = 8;

static bool isCoverMesh(int mesh) {
    return mesh == -2;
}

static QMatrix4x4 matrix(QJsonArray a, int offset = 0) {
    QMatrix4x4 m;
    for (int i = 0; i < 16; ++i) {
        // 越界必须当 0：QJsonValueConstRef 指向缺失槽位时内部指针为空，
        // toDouble() 直接解引用空指针，SIGSEGV。
        const int k = offset + i;
        m.data()[i] = k >= 0 && k < a.size() ? float(a.at(k).toDouble()) : float(i % 5 == 0 ? 1 : 0);
    }
    return m;
}
static QVector3D vector(QJsonValue a) {
    const auto v = a.toArray();
    auto at = [&v](int i) { return i < v.size() ? float(v.at(i).toDouble()) : 0.f; };
    return {at(0), at(1), at(2)};
}
static float n(const QJsonObject &object, const char *key) {
    return float(object.value(QLatin1StringView(key)).toDouble());
}
static QVector4D v4(QVector3D v, float w = 0) {
    return {v, w};
}
static QByteArray read(QString root, QString name) {
    QFile f(root + "/" + name);
    if (!f.open(QIODevice::ReadOnly)) {
        qFatal("Missing render resource: %s", qPrintable(name));
    }
    return f.readAll();
}
static QByteArray readOptional(QString root, QString name) {
    QFile f(root + "/" + name);
    return f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray();
}
static QShader shader(QString name, bool compact = false, bool glass = false) {
    name[0] = name[0].toUpper();
    const QString prefix =
        glass ? (compact ? QStringLiteral(":/glassCompact/glass") : QStringLiteral(":/glass/glass"))
              : (compact ? QStringLiteral(":/opticalCompact/optical")
                         : QStringLiteral(":/optical/optical"));
    QFile f(prefix + name + ".qsb");
    if (!f.open(QIODevice::ReadOnly)) {
        qFatal("Missing baked shader: %s", qPrintable(name));
    }
    auto s = QShader::fromSerialized(f.readAll());
    if (!s.isValid()) {
        qFatal("Invalid shader");
    }
    return s;
}
struct Mesh {
    QRhiBuffer *vertices = nullptr, *indices = nullptr;
    QJsonArray parts;
};
struct Target {
    QRhiTexture *texture = nullptr;
    QRhiTextureRenderTarget *rt = nullptr;
    QRhiRenderPassDescriptor *rp = nullptr;
};
/**
 * 一张封面的预处理成品：整条 mip 链的像素首尾相接。
 * 交付契约是"要么整条链都在，要么判失败"——分层上传必须一次成型，缺层会被后端判成
 * 纹理不完整并采样为黑，所以渲染线程只认 valid()，不做"先传基层、后面补层"。
 */
struct CoverPrepareResult {
    qint64 revision = 0;      // QImage::cacheKey()，与 coverTextures 同一键空间
    quint64 serial = 0;       // 请求代号：过期判定看它，不看 revision 还在不在
    QString key;              // 发起请求的曲目，仅排障与统计
    int baseSize = 0;         // 基层边长；0 表示预处理失败
    int requestFrame = 0;     // 发起时的帧号，首次可见延迟由它算
    QVector<int> levelBytes;  // 每层字节数，顺序与 mip 层一致
    QByteArray pixels;        // 层内 RGBA8 行优先、不留行尾填充
    qint64 bytes = 0;         // == pixels.size()，上传预算按它计
    bool valid() const { return baseSize > 0 && bytes > 0 && !levelBytes.isEmpty(); }
};
/** 工作线程 → 渲染线程的唯一共享物：互斥保护的成品队列。 */
struct CoverMailbox {
    QMutex mutex;
    QQueue<CoverPrepareResult> queue;
    // Engine 晚于场景销毁；渲染器解绑与工作线程通知共用此锁。
    Engine *completionReceiver = nullptr;
};
/**
 * 单个封面的合成 + mip 链生成。
 * 只碰 QImage / QByteArray：不碰 QRhi、不碰 Renderer 成员、不碰 Glyphs（字形图集是
 * 渲染线程的 GPU 资源），因此可以安全地跑在任意线程上。
 */
class CoverPrepareTask : public QRunnable {
  public:
    CoverPrepareTask(std::shared_ptr<CoverMailbox> box, QImage source, int coverSize, qint64 revision,
                     quint64 serial, QString key, int requestFrame)
        : m_box(std::move(box)), m_source(std::move(source)), m_size(coverSize), m_revision(revision),
          m_serial(serial), m_key(std::move(key)), m_requestFrame(requestFrame) {}
    void run() override {
        auto result = prepare();
        // 无论成败都入队一条：失败也要让渲染线程知道该改走同步路径，不能静默丢封面。
        QMutexLocker lock(&m_box->mutex);
        m_box->queue.enqueue(std::move(result));
        if (m_box->completionReceiver) {
            QMetaObject::invokeMethod(m_box->completionReceiver, "requestSceneContent", Qt::QueuedConnection);
        }
    }

  private:
    CoverPrepareResult prepare() {
        CoverPrepareResult result;
        result.revision = m_revision;
        result.serial = m_serial;
        result.key = m_key;
        result.requestFrame = m_requestFrame;
        if (m_source.isNull() || m_size <= 0) {
            return result;  // 无封面占位图要用 Glyphs，留给渲染线程同步画
        }
        // 合成口径必须与同步路径逐像素一致，否则异步/同步两条路会画出不同的封面。
        QImage pixels(m_size, m_size, QImage::Format_RGBA8888_Premultiplied);
        if (pixels.isNull()) {
            return result;
        }
        pixels.fill(QColor::fromRgbF(.36, .45, .45));
        {
            QPainter painter(&pixels);
            painter.setRenderHints(QPainter::Antialiasing | QPainter::SmoothPixmapTransform);
            const auto dimensions = m_source.size().scaled(m_size, m_size, Qt::KeepAspectRatioByExpanding);
            painter.drawImage(QRectF((m_size - dimensions.width()) / 2.,
                                     (m_size - dimensions.height()) / 2., dimensions.width(),
                                     dimensions.height()),
                              m_source);
        }  // QPainter 必须先析构：它自己 detach，之后才能安全读像素
        // 预留 4/3 容量：整条链约 5.6 MiB，逐层追加不预留会反复重分配。
        result.pixels.reserve(qsizetype(m_size) * m_size * 4 * 4 / 3);
        // 减半规则与 uploadMipped 完全相同（IgnoreAspectRatio + SmoothTransformation），
        // 层数也由同一个循环决定，不另行按位宽推断。
        auto level = pixels;
        for (;;) {
            const int width = level.width();
            const int height = level.height();
            const int stride = int(level.bytesPerLine());
            if (width <= 0 || height <= 0) {
                break;
            }
            result.levelBytes.append(width * height * 4);
            if (stride == width * 4) {
                result.pixels.append(reinterpret_cast<const char *>(level.constBits()),
                                     qsizetype(width) * height * 4);
            } else {
                // 32 位格式下 QImage 的行跨度恒为 width*4；仍按行搬运，免得某个平台的
                // 行对齐把行尾填充当成像素传进纹理。
                for (int y = 0; y < height; ++y) {
                    result.pixels.append(
                        reinterpret_cast<const char *>(level.constBits() + qsizetype(y) * stride),
                        qsizetype(width) * 4);
                }
            }
            if (width == 1 && height == 1) {
                break;
            }
            level = level.scaled(qMax(1, width / 2), qMax(1, height / 2), Qt::IgnoreAspectRatio,
                                 Qt::SmoothTransformation);
            if (level.isNull()) {
                break;
            }
        }
        result.baseSize = m_size;
        result.bytes = result.pixels.size();
        return result;
    }
    std::shared_ptr<CoverMailbox> m_box;
    QImage m_source;
    int m_size = 512;
    qint64 m_revision = 0;
    quint64 m_serial = 0;
    QString m_key;
    int m_requestFrame = 0;
};
class Renderer {
  public:
    QRhi *rhi;
#ifdef Q_OS_DARWIN
    RhineRender::Settings settings;
    QJsonObject temporalFrame;
    RhineFg::FrameInputs *frameInputs = nullptr;
    std::unique_ptr<RhineRender::MetalFxTemporal> metalFx;
    std::unique_ptr<RhineRender::MetalTemporalResolve> lightTemporal;
    QString implementation = QStringLiteral("off");
    QRhiTexture *postColor = nullptr;
#endif
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
    QJsonObject motionSelectedCell;
#endif
#ifndef Q_OS_DARWIN
    std::unique_ptr<RhineRender::ScenePostProcess> postProcess;
    RhineFg::FrameInputs motionInputs;
#endif
    int sampleCount = 1;
    QString sizedAaMode;
    /// D01：资源账本。只在 RHINE_VK_RESOURCE_PROBE=1 时计数与打印，默认零成本。
    RhineRender::VulkanResourceWindow vkWindow;
    bool vkProbe = qEnvironmentVariableIntValue("RHINE_VK_RESOURCE_PROBE") == 1;
    int vkFrames = 0;
    /// 内存探针：只在 RHINE_MEMORY_PROBE=1 时读 /proc 并打印，默认零成本。
    bool memoryProbe = qEnvironmentVariableIntValue("RHINE_MEMORY_PROBE") == 1;
    int memoryFrames = 0;
    quint64 vkCreatesMark = 0;
    // 运动矢量附件当前是否真的分配了。它是目标形状的一部分，必须和尺寸/采样数/
    // AA 模式一起参与 resize() 的早退比较，否则切换 AA 模式后会沿用旧目标。
    bool motionTarget = false;
    QString root;
    std::vector<std::unique_ptr<QRhiResource>> resources, sized, transient;
    QHash<QString, Mesh> meshes;
    QRhiTexture *surfaceAtlas = nullptr;
    QRhiTexture *lightAtlas = nullptr;
    QRhiTexture *normalAtlas = nullptr;
    QRhiTexture *white = nullptr;
    QRhiTexture *depth = nullptr;
    // Destroy the motion target before its borrowed scene depth attachment.
    std::unique_ptr<RhineRender::MotionPass> motion;
    QRhiBuffer *globalBuffer = nullptr, *floor = nullptr, *coverPlane = nullptr, *musicLabelPlane = nullptr,
               *discBody = nullptr, *discHub = nullptr, *caseDecoration = nullptr,
               *caseLetteringFront = nullptr, *caseLetteringSpine = nullptr, *archiveSpinePlane = nullptr;
    int glassSpineMesh = -1;
    QRhiTexture *glassAtlas = nullptr;
    QVector4D glassDiscPlane;
    float glassDiscRadiusSquared = 0.f;
    int discPrintCount = 0;
    int discBodyCount = 0;
    int discHubCount = 0;
    QRhiTexture *decorationTextureHigh = nullptr, *decorationTextureLow = nullptr,
                *placeholderCover = nullptr, *letteringTextureFront = nullptr,
                *letteringTextureSpine = nullptr;
    // Keep the tile size in sync with the atlas lookup in the optical fragment shaders.
    static constexpr int SpineWidth = ArchiveTextureWorker::SpineWidth;
    static constexpr int SpineHeight = ArchiveTextureWorker::SpineHeight;
    static constexpr int SpineColumns = 64;
    static constexpr int SpineRows = 8;
    static constexpr qint64 SpineTileBytes = SpineWidth * SpineHeight * 4;
    static constexpr int SpinePaintLimit = 4;
    static constexpr qint64 SpineUploadLimit = 96 * 1024;
    static constexpr qint64 SpinePaintTimeLimitNs = 1'000'000;
    static constexpr qint64 SpineFadeDurationMs = RhineRender::ArchiveTextReveal::FadeMs;
    static int packSealRgb(const QColor &color) {
        return ((color.red() >> 3) << 11) | ((color.green() >> 2) << 5) | (color.blue() >> 3);
    }
    struct SpineTile {
        QString key;
        QColor paperColor;
        quint64 frame = 0;
        qint64 fadeStart = 0;
        int fadeFrom = 0;
        qint64 holdUntil = 0;
        int sealRgb = 0;
    };
    struct ArchiveSpineEntry {
        QString key;
        QString textKey;
        QString title;
        QString cover;
        QColor palette;
    };
    QRhiBuffer *archiveHudPlane = nullptr;
    QRhiTexture *archiveHudAtlas = nullptr;
    std::array<ArchiveHudLabel::Tile, ArchiveHudLabel::TileCount> archiveHudTiles;
    QVector<float> archiveHudSlots;
    QVector<float> archiveHudOpacity;
    RhineRender::ArchiveTextReveal archiveHudReveal;
    QJsonArray archiveHudContents;
    bool archiveHudPending = false;
    bool archiveHudRevealing = false;
    QRhiTexture *archiveIndexAtlas = nullptr;
    QVector<float> archiveIndexCodes;
    QVector<float> archiveIndexDistances;
    bool archiveIndexPending = false;
    float selectedEmission = 1.f;
    QRhiTexture *archiveSpineAtlas = nullptr;
    QHash<QString, int> archiveSpineIndices;
    QColor defaultSpineColor{0x71, 0x60, 0x4f};
    int defaultSpineRgb = packSealRgb(defaultSpineColor);
    QHash<QString, QColor> archiveSpineColors;
    QHash<QString, QColor> archiveSpinePaletteContents;
    QList<SpineTile> archiveSpineTiles;
    QVector<int> archiveSpineSlots;
    // 与架上实例同序：迎光侧相邻封条的 RGB565 辐射色，以及投影盒沿的世界高度。
    QVector<QVector2D> glassNeighbors;
    QVector<quint32> glassSpineIds;
    QVector<quint32> glassRackIds;
    QVector<int> glassNeighborSpines;
    QHash<quint32, int> glassSpinePositions;
    QVector<quint32> archiveSpineInstanceIds;
    RhineRender::ArchiveTextReveal archiveSpineReveal;
    QVector<float> archiveSpineOpacity;
    QSet<QString> revealingSpineText;
    bool archiveSpineRevealing = false;
    QJsonArray archiveSpineContents;
    QList<ArchiveSpineEntry> archiveSpineEntries;
    QList<qsizetype> archiveSpinePaintOrder;
    QElapsedTimer archiveTextClock;
    qint64 archiveTextTime = 0;
    qint64 archiveSpineFadeUntil = 0;
    bool archiveSpineImmediate = false;
    bool archiveSpinePending = false;
    QRhiSampler *linear = nullptr;
    QRhiSampler *mipSampler = nullptr;
    QRhiSampler *volume = nullptr;
    /// 法线图集按文件字节数判定为 RGBA8；传给着色器决定是否乘回 4.0/0.25。
    bool normalAtlasRgba8 = false;
    Target color, target;
    QRhiResourceUpdateBatch *updates = nullptr;
    QHash<QString, QRhiGraphicsPipeline *> pipelines;
    QHash<QString, QRhiShaderResourceBindings *> pipelineLayouts;
    struct BufferState {
        QRhiBuffer *buffer = nullptr;
        QByteArray bytes;
        quint64 used = 0;
    };
    struct MaterialState {
        BufferState uniform;
        QRhiShaderResourceBindings *bindings = nullptr;
        QRhiTexture *label = nullptr, *cover = nullptr;
        quint64 used = 0;
    };
    QHash<int, BufferState> instances;
#ifdef Q_OS_LINUX
    // 运动矢量 MRT 所需的上一帧状态。
    //  previousInstanceMatrices：主路径，key = drawId<<32 | 实例 id，按稳定 id 精确配对；
    //    实例列表每帧都按相机距离重排，只有 id 能表达"同一条实例"。
    //    值存定长 PackedMatrix 而不是 QByteArray：每帧要写上千条，64 字节的 QByteArray
    //    每条都是一次堆分配，而定长值直接躺在 QHash 的节点里，清空重填能复用节点。
    //  previousInstanceBlocks：旧路径（按平移列配对）要按上一帧的下标取矩阵，只有整块字节
    //    保留得住顺序，所以两张表并存；没有实例 id 的 draw（地台）也只能走这条。
    QHash<quint64, PackedMatrix> previousInstanceMatrices;
    QHash<int, QByteArray> previousInstanceBlocks;
    QMatrix4x4 previousViewProjection;
    QElapsedTimer frameClock;
    bool motionHistoryValid = false;
    // 配对探针（RHINE_MOTION_PROBE=1）：本帧按 id 命中 / 按平移列回退命中 / 完全没配上的实例数。
    quint64 motionByIdHits = 0, motionFallbackHits = 0, motionMisses = 0;
    int motionProbeFrames = 0;
#endif
#ifdef Q_OS_DARWIN
    RhineRender::SceneTransformHistory metalHistory;
    QElapsedTimer frameClock;
#endif
    QRhiTexture *motionVectors = nullptr;
    /// E05a：`RHINE_VK_COMPACT_INSTANCES=1` 且本帧确实没有运动矢量消费者时才用 80 字节实例。
#ifdef Q_OS_DARWIN
    // Metal 的非时域路径沿用 80 字节实例；只有消费者需要时才扩展历史矩阵。
    const bool compactInstanceRequested = true;
#else
    const bool compactInstanceRequested = qEnvironmentVariableIntValue("RHINE_VK_COMPACT_INSTANCES") == 1;
#endif
    /// E05b：布局与 buffer 身份分离。启用后用占位 SRB 建 pipeline，arena 换 buffer 不再清管线。
    const bool layoutOnlyPipelines = qEnvironmentVariableIntValue("RHINE_VK_LAYOUT_ONLY_PIPELINES") == 1;
    /// surface 管线当前持有的布局身份；与 `pipelineLayoutSignature()` 不一致才重建。
    quint64 surfaceLayoutSignature = 0;
    bool surfaceLayoutValid = false;
    bool compactInstances = false;

    /// 与 depthStoreRequired 同一套消费者口径：有 motion／TAA／warp／MetalFX 就不能裁。
    bool compactInstancesAllowed() const {
        static const bool warpProbe = qEnvironmentVariableIsSet("RHINE_WARP_PROBE");
#ifdef Q_OS_DARWIN
        return compactInstanceRequested && !motionTarget && !warpProbe;
#else
        return compactInstanceRequested && motionVectors == nullptr && !warpProbe;
#endif
    }
#ifdef Q_OS_LINUX
    // 重投影插帧探针（RHINE_WARP_PROBE=1）：把当前场景颜色按运动矢量前推到 t 相位。
    // 与 FFX 插值不同，相位 t 可任意取（FFX 硬编码 0.5），且不需要第二趟几何。
    Target warp;
    QRhiShaderResourceBindings *warpBinding = nullptr;
    QRhiTexture *warpSource = nullptr;
    QRhiTexture *warpVectors = nullptr;
#endif
    // C02：键用整数 id/mesh 加短名字，去掉每帧每 draw 的临时字符串分配与长串哈希。
    QHash<RhineRender::MaterialSlotKey, MaterialState> materials;
    /**
     * D02：材质 UBO arena。
     *
     * 每个材质在 arena 里占一个固定槽位（步长 = 对齐后的一个 Surface），draw 用动态偏移
     * 指到自己的槽位，SRB 因此可以按"标签/封面纹理组合"复用：原来每个材质一份 SRB 加一份
     * buffer，一帧几十个；现在只剩真正用到的纹理组合数。
     *
     * 边界：槽位只增不减（材质键 = drawId+mesh+名字，数量由场景决定，不随曲目增长），
     * 分配出去的偏移不会回收给别的材质——一个 draw 的淘汰因此不会让别人悬空。
     */
    struct MaterialArena {
        QRhiBuffer *buffer = nullptr;
        quint32 stride = 0;
        quint32 capacity = 0;
        quint32 used = 0;
        quint64 generation = 0;
        quint64 maxRange = 0;
        QHash<RhineRender::MaterialSlotKey, quint32> offsets;
        QHash<quint32, QByteArray> committed;
    };
    MaterialArena materialArena;
    /// E02：本帧回收出来的槽位。优先复用它们，`used` 只在没有空闲槽时才前进，
    /// 历史键因此不会把 256 个槽位永久吃光。
    QList<quint32> freeSlots;
    /// D02 开关：RHINE_VK_UNIFORM_ARENA=1 才走 arena，任何一步不满足就永久退回逐材质 buffer。
    /// 请求值与生效值分开存，否则回退读不出来。
    const bool uniformArenaRequested = qEnvironmentVariableIntValue("RHINE_VK_UNIFORM_ARENA") == 1;
    bool uniformArena = uniformArenaRequested;
    QString arenaFallback;
    struct MaterialBindingEntry {
        QRhiShaderResourceBindings *bindings = nullptr;
        quint64 arena = 0;
        quint64 used = 0;
    };
    QHash<QRhiTexture *, QHash<QRhiTexture *, MaterialBindingEntry>> materialBindings;
    /**
     * D03：实例 VertexBuffer 池。
     *
     * 逐 draw／逐批次各建一个 Dynamic VertexBuffer 时，一帧几十个小 buffer，每个都要一次
     * updateDynamicBuffer；这里把它们放进同一张大 buffer，draw 只记 arena + 字节偏移。
     * 偏移按 4 字节对齐。Windows Vulkan 直写本次绘制的帧槽，其余路径保留差分上传。
     */
    struct InstancePoolMirror {
        quint64 offset = 0;
        QByteArray bytes;
    };
    struct InstancePool {
        QRhiBuffer *buffer = nullptr;
        quint64 capacity = 0;
        quint64 cursor = 0;
        QHash<RhineRender::PoolKey, InstancePoolMirror> mirror;
    };
    InstancePool instancePool;
    /// D04：主目标的深度在没人读时不 store（RHINE_VK_DISCARD_UNUSED_DEPTH=1 才启用）。
    /// 只改 pass 结束后的 storeOp，不改深度测试与颜色；且 resize() 用保守的
    /// depthStoreRequired() 兜底——motion / TAA / warp / MetalFX 任一存在就照旧 store。
    const bool discardUnusedDepthRequested =
        qEnvironmentVariableIntValue("RHINE_VK_DISCARD_UNUSED_DEPTH") == 1;
    bool discardUnusedDepth = discardUnusedDepthRequested;
    /// 本次 resize 定下的策略；它变了必须重建目标（render pass 的 storeOp 写在描述符里）。
    bool sizedDepthStore = true;
    /// D03 第二步默认开启：非池化路径每帧要为每个 draw 更新实例 buffer，实测每帧上传
    /// 165 KB、glibc 在用堆就同步长 165 KB（RHINE_MEMORY_PROBE 数据，OpenGL 后端稳定），
    /// 池化把上传量压到接近 0 后逐帧增长消失。RHINE_VK_INSTANCE_ARENA=0 可关回逐 draw。
    const bool instancePoolRequested = qEnvironmentVariableIsSet("RHINE_VK_INSTANCE_ARENA")
        ? qEnvironmentVariableIntValue("RHINE_VK_INSTANCE_ARENA") != 0
        : true;
    bool instancePoolEnabled = instancePoolRequested;
    QString poolFallback;
    bool directInstanceWrites = [] {
        if (qEnvironmentVariableIsSet("RHINE_VK_INSTANCE_DIRECT_WRITE")) {
            return qEnvironmentVariableIntValue("RHINE_VK_INSTANCE_DIRECT_WRITE") != 0;
        }
#ifdef Q_OS_WIN
        return true;
#else
        return false;
#endif
    }();
    /// D03 第二步：材质 arena 的整块直写实验（RHINE_VK_DIRECT_WRITE=1）。
    const bool directWriteRequested = qEnvironmentVariableIntValue("RHINE_VK_DIRECT_WRITE") == 1;
    bool directWrite = directWriteRequested;
    QString directWriteFallback;
    uchar *materialArenaMap = nullptr;
    QHash<QString, QRhiShaderResourceBindings *> postBindings;
    QHash<QString, QStringList> labelRevisions;
    QHash<QString, qint64> coverRevisions;
    SceneDrawBuffers nativeBuffers;
    quint64 generation = 0;
    quint64 bindingCreations = 0;
    /// E01：pipeline／布局对象的"活着的"数量。只减真正的退休，不随 map.clear() 减——
    /// 差值本身就是"只清了哈希、对象还挂在 sized 里"的证据。
    quint64 pipelinesLive = 0;
    quint64 layoutsLive = 0;
    quint64 coverUploads = 0;
    quint64 drawCalls = 0;
    quint64 skippedWithoutInstances = 0;
    QHash<QString, QRhiTexture *> labels, covers;
    QHash<qint64, QRhiTexture *> coverTextures;
    QRhiTexture *labelTexture = nullptr, *coverTexture = nullptr;
    QStringList textureOrder;
    QSet<QString> activeTextureKeys;
    // 封面预处理：线程模型见 CoverPrepareTask；这里只有渲染线程可见的状态
    /** 发起预处理的结果。Busy 只是"这一帧不排队"，绝不能因此退回同步路径。 */
    enum class PrepStart { Started, Busy, Unavailable };
    struct CoverPrepRequest {
        quint64 serial = 0;  // 递增请求代号，过期判定的主依据
        QString key;         // 发起请求的曲目
        int frame = 0;       // 发起时的帧号
    };
    // 邮箱用 shared_ptr 持有：切场景销毁 Renderer 时在途任务还在跑，它们写的是这个
    // 邮箱而不是 Renderer 成员，最后一个引用释放前内存一直有效，不会出现悬垂写。
    std::shared_ptr<CoverMailbox> mailbox = std::make_shared<CoverMailbox>();
    bool coverRetryPending = false;
    QHash<qint64, CoverPrepRequest> coverPrep;  // revision → 在途请求（同一 cacheKey 只发一次）
    QHash<QString, qint64> coverWanted;         // key → 该 key 想要的 revision
    QSet<qint64> coverSyncFallback;             // 预处理失败的 revision：改走同步路径
    QQueue<CoverPrepareResult> uploadQueue;     // 已算完、等上传预算的成品
    quint64 coverSerial = 0;
    // B03：在途名额由独立账本管，逻辑取消（撤意图、切歌、淘汰）不归还名额——
    // 工作线程还在跑，名额就还被占着，否则反复取消就能把实际并发顶到上限之上。
    RhineRender::CoverPrepBudget coverBudget{COVER_PREP_MAX_INFLIGHT};
    bool coverAsyncDisabled = false;  // 线程池拒绝过任务：此后一律同步
    // 离屏参考图只渲染一帧，没有后续帧能补齐封面和唱片脊。
    bool referenceRender = false;
    // 每帧封面 mip 上传字节上限；0 表示不限。构造时读一次：运行期改环境变量没意义，
    // 也避免每帧 getenv。默认 8 MiB，一张 1024² 含 mip 约 5.6 MiB，正好放行一张大封面。
    qint64 uploadBudget = readUploadBudget();
    qint64 uploadedThisFrame = 0;
    int frameIndex = 0;
    quint64 prepCompleted = 0;      // 探针：已完成数
    quint64 droppedStale = 0;       // 探针：过期丢弃数
    quint64 droppedQueue = 0;       // 探针：队列溢出丢弃数
    quint64 deferredFrames = 0;     // 探针：本周期内因预算顺延过上传的帧数
    QVector<int> firstVisibleFrames;
    // B01/B04：准入、取消与标签成本的观测。默认只累积；RHINE_TEXTURE_PROBE=1 时随下面
    // 那一行一起打印，不加开关也不改变行为。
    quint64 texturesCreated = 0;     // 新建的封面纹理张数（含同步兜底）
    quint64 uploadedBytes = 0;      // 本周期真实上传的字节数
    quint64 cancelledDemands = 0;   // 逻辑取消的需求数（撤意图/切歌/淘汰）
    quint64 gatedUpdates = 0;       // 因未准入而跳过资源创建的更新次数
    quint64 labelGenerations = 0;   // 标签生成次数
    quint64 labelCacheHits = 0;
    quint64 labelFallbacks = 0;
    quint64 archiveSpineWorkerUploads = 0;
    quint64 archiveHudWorkerUploads = 0;
    qint64 labelNanos = 0;          // 标签在渲染线程上的准备和上传提交耗时
    QHash<QString, qint64> admittedFrame;  // key → 首次以"已准入"出现的帧号（等换绑）
    QVector<int> rebindLatency;     // 准入→封面换绑的帧差样本（上限 COVER_LATENCY_SAMPLES）
    int admittedKeysThisFrame = 0;  // 本帧快照里已准入的 key 数
    int gatedKeysThisFrame = 0;     // 本帧快照里未准入的 key 数
    int probeFrames = 0;
    bool coverProbe = qEnvironmentVariableIntValue("RHINE_TEXTURE_PROBE") == 1;
    QSize size;
    QSize viewSize;
    std::unique_ptr<Glyphs> glyphs;
    std::unique_ptr<ArchiveTextureWorker> archiveTextureWorker;
    const bool archiveTextureWorkerEnabled = qEnvironmentVariable("RHINE_ARCHIVE_TEXTURE_ASYNC") != "0";
    std::unique_ptr<DiscLabelCache> labelCache;
    QJsonObject lastLabelItem;
    QList<QJsonObject> lastLabelNeighbors;
    QList<QJsonObject> labelDemands;
    bool labelUploadedThisFrame = false;
    QJsonObject musicItem;
    QString revision;
    template <class T> T *own(T *value, bool resize = false, bool temporary = false) {
        (temporary ? transient : resize ? sized : resources).emplace_back(value);
        return value;
    }
    template <class T> T *create(T *value) {
        if (!value->create()) {
            qFatal("RHI resource allocation failed");
        }
        return value;
    }
    QRhiBuffer *buffer(const QByteArray &data, QRhiBuffer::UsageFlags usage, bool temporary = false) {
        // uniform 每帧变化，只能走 Dynamic；类型与上传方式必须同时匹配。
        const bool uniform = usage.testFlag(QRhiBuffer::UniformBuffer);
        auto b =
            own(rhi->newBuffer(uniform ? QRhiBuffer::Dynamic : QRhiBuffer::Immutable, usage, data.size()),
                false, temporary);
        if (!b->create()) {
            qFatal("RHI buffer allocation failed: backend=%d uniform=%d size=%lld", int(rhi->backend()),
                   int(uniform), static_cast<long long>(data.size()));
        }
        if (uniform) {
            updates->updateDynamicBuffer(b, 0, data.size(), data.constData());
        } else {
            updates->uploadStaticBuffer(b, data.constData());
        }
        return b;
    }
    QRhiTexture *texture(QSize s, QRhiTexture::Format format, QRhiTexture::Flags flags = {},
                         bool resize = false) {
        return create(own(rhi->newTexture(format, s, 1, flags), resize));
    }
    QRhiTexture *texture3D(QSize s, int depth, QRhiTexture::Format format,
                           QRhiTexture::Flags flags = {}) {
        return create(own(rhi->newTexture(format, s.width(), s.height(), depth, 1, flags)));
    }
    void upload(QRhiTexture *t, QByteArray bytes) {
        QRhiTextureSubresourceUploadDescription data(bytes);
        updates->uploadTexture(t, QRhiTextureUploadDescription({QRhiTextureUploadEntry(0, 0, data)}));
    }
    /** 三维纹理按深度切片逐层上传；每层数据保持连续，避免后端推断错误的行跨度。 */
    void upload3D(QRhiTexture *t, const QByteArray &bytes, int depth) {
        const qsizetype slice = bytes.size() / depth;
        QVector<QRhiTextureUploadEntry> entries;
        entries.reserve(depth);
        for (int index = 0; index < depth; ++index) {
            entries.append(QRhiTextureUploadEntry(
                index, 0, QRhiTextureSubresourceUploadDescription(bytes.mid(index * slice, slice))));
        }
        QRhiTextureUploadDescription description;
        description.setEntries(entries.cbegin(), entries.cend());
        updates->uploadTexture(t, description);
    }
    /**
     * 逐层生成并上传 mip 链，与主渲染路径保持一致。
     * 后端对上传纹理的 generateMips 不一定填满每一层，缺层会让 GL 判为纹理不完整并采样为黑。
     */
    void uploadMipped(QRhiTexture *target, const QImage &image) {
        QVector<QRhiTextureUploadEntry> entries;
        auto level = image.convertToFormat(QImage::Format_RGBA8888_Premultiplied);
        for (int index = 0;; ++index) {
            entries.append(QRhiTextureUploadEntry(0, index, QRhiTextureSubresourceUploadDescription(level)));
            if (level.width() == 1 && level.height() == 1) {
                break;
            }
            level = level.scaled(qMax(1, level.width() / 2), qMax(1, level.height() / 2),
                                 Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
        }
        QRhiTextureUploadDescription description;
        description.setEntries(entries.cbegin(), entries.cend());
        updates->uploadTexture(target, description);
    }
    /**
     * 上传烘焙器生成的完整 mip 链。surface 的 mip 层在离线阶段按线性光平均，
     * 这里只按层切片，避免运行时再做一次 QImage 缩放破坏 sRGB/HDR 编码。
     */
    /// `blockBytes` 是压缩格式一个 4×4 块的字节数：BC7 是 16，ETC2 是 8。
    /// 传错会让每层偏移错位，所以只在调用点显式写出来，不给"猜"的余地。
    void uploadMippedBytes(QRhiTexture *target, const QByteArray &bytes, int size, bool compressed,
                           int blockBytes = 16) {
        QVector<QRhiTextureUploadEntry> entries;
        qsizetype offset = 0;
        int width = size;
        int height = size;
        for (int level = 0;; ++level) {
            const qsizetype byteCount = compressed
                ? qsizetype(((width + 3) / 4) * ((height + 3) / 4) * blockBytes)
                : qsizetype(width) * height * 4;
            if (offset + byteCount > bytes.size()) {
                qFatal("Truncated baked mip chain: level=%d need=%lld have=%lld", level,
                       static_cast<long long>(offset + byteCount), static_cast<long long>(bytes.size()));
            }
            entries.append(QRhiTextureUploadEntry(
                0, level, QRhiTextureSubresourceUploadDescription(bytes.mid(offset, byteCount))));
            offset += byteCount;
            if (width == 1 && height == 1) {
                break;
            }
            width = qMax(1, width / 2);
            height = qMax(1, height / 2);
        }
        if (offset != bytes.size()) {
            qWarning("Baked mip chain has %lld trailing bytes", static_cast<long long>(bytes.size() - offset));
        }
        QRhiTextureUploadDescription description;
        description.setEntries(entries.cbegin(), entries.cend());
        updates->uploadTexture(target, description);
    }
    Renderer(QString path, QRhi *device, bool glassCase) : rhi(device), root(path) {
        archiveTextClock.start();
#if RHINE_SENTRY
        if (RhineSentry::active()) {
            const auto adapter = rhi->driverInfo();
            const auto backendName = QString::fromLatin1(rhi->backendName());
            // 设备创建时采样一次，使用界面线程更新 SDK 作用域。
            QMetaObject::invokeMethod(QCoreApplication::instance(), [adapter, backendName] {
                RhineSentry::renderDevice(backendName, adapter.vendorId, adapter.deviceId,
                                          int(adapter.deviceType), QString::fromUtf8(adapter.deviceName));
            }, Qt::QueuedConnection);
        }
#endif
#ifndef Q_OS_DARWIN
        postProcess = std::make_unique<RhineRender::ScenePostProcess>(rhi);
#endif
        updates = rhi->nextResourceUpdateBatch();
        glyphs = std::make_unique<Glyphs>(root);
        vkCreatesMark = bindingCreations;
        if (vkProbe) {
            // D01：先把"跑的是哪个后端、谁在画、时间戳到底可不可用"写进日志。没有这段，
            // 后面所有计数都可能被读到别的后端或别的 Qt 库上。
            const auto info = rhi->driverInfo();
            // QRhiDriverInfo 只有设备名／id，驱动版本与 Vulkan API 版本它不暴露——那两项
            // 只能在用户手工 capture（vulkaninfo / 验证层）里核对，这里不伪造。
            qInfo().noquote()
                << "资源账本: backend" << rhi->backendName() << "| Qt" << qVersion()
                << "| 库路径" << QLibraryInfo::path(QLibraryInfo::LibrariesPath) << "| 宿主"
                << (qEnvironmentVariableIsSet("RHINE_FG_LAYER") ? "FG 覆盖层(自建 presenter)"
                                                                : "QQuickWindow/QQuickRhiItem")
                << "| GPU" << QString::fromUtf8(info.deviceName) << "| vendor" << info.vendorId
                << "| device" << info.deviceId << "| 类型"
                << (info.deviceType == QRhiDriverInfo::IntegratedDevice   ? "核显"
                    : info.deviceType == QRhiDriverInfo::DiscreteDevice   ? "独显"
                    : info.deviceType == QRhiDriverInfo::VirtualDevice    ? "虚拟"
                    : info.deviceType == QRhiDriverInfo::CpuDevice        ? "CPU"
                                                                          : "未知")
                << "| timestamps" << (rhi->isFeatureSupported(QRhi::Timestamps) ? "可用" : "不可用")
                << "| 请求时间戳"
                << (RhineRender::timestampsRequested() ? "是" : "否") << "| ubufAlignment"
                << rhi->ubufAlignment() << "| maxUbufRange"
                << rhi->resourceLimit(QRhi::MaxUniformBufferRange);
        }
        globalBuffer =
            create(own(rhi->newBuffer(QRhiBuffer::Dynamic, QRhiBuffer::UniformBuffer, sizeof(Globals))));
        const QString modelRoot = glassCase ? root + "/glass" : root;
        for (auto pair :
             {std::pair{"cassette", "archive-cassette"}, std::pair{"assembly", "archive-assembly"}}) {
            meshes[pair.first] = {
                buffer(read(modelRoot, QString(pair.second) + ".bin"), QRhiBuffer::VertexBuffer),
                buffer(read(modelRoot, QString(pair.second) + "-indices.bin"), QRhiBuffer::IndexBuffer),
                QJsonDocument::fromJson(read(modelRoot, QString(pair.second) + ".json"))
                    .object()["meshes"]
                    .toArray()};
        }
        const auto cassetteParts = meshes.value("cassette").parts;
        for (int i = 0; i < cassetteParts.size(); ++i) {
            const auto part = cassetteParts[i].toObject();
            if (part["name"] == "Glass_Spine") {
                glassSpineMesh = i;
                defaultSpineColor = QColor(239, 236, 231);
                defaultSpineRgb = packSealRgb(defaultSpineColor);
            } else if (part["name"] == "Glass_Disc") {
                const auto low = vector(part["minimum"]);
                const auto high = vector(part["maximum"]);
                const auto center = (low + high) * 0.5f;
                const float radius = (high.x() - low.x()) * 0.5f;
                glassDiscPlane = {center.x(), center.y(), low.z(), high.z()};
                glassDiscRadiusSquared = radius * radius;
            }
        }
        auto sampler = [&](QRhiSampler::Filter filter, QRhiSampler::Filter mip,
                           QRhiSampler::AddressMode address) {
            return create(own(rhi->newSampler(filter, filter, mip, address, address)));
        };
        linear = sampler(QRhiSampler::Linear, QRhiSampler::None, QRhiSampler::ClampToEdge);
        // 曲目标签与封面由 CPU 逐层上传 mip 链，采样需要三线性。
        mipSampler = sampler(QRhiSampler::Linear, QRhiSampler::Linear, QRhiSampler::ClampToEdge);
        // 三维光场的 W 轴必须 clamp，否则最顶层/最底层会跨切片重复。
        volume = create(own(rhi->newSampler(QRhiSampler::Linear, QRhiSampler::Linear, QRhiSampler::None,
                                            QRhiSampler::ClampToEdge, QRhiSampler::ClampToEdge,
                                            QRhiSampler::ClampToEdge)));
        if (!rhi->isFeatureSupported(QRhi::ThreeDimensionalTextures)) {
            qFatal("RHI backend does not support 3D textures required by the baked light field");
        }
        white = texture({1, 1}, QRhiTexture::RGBA8);
        upload(white, QByteArray(4, char(255)));
        const auto surfaceFlags = QRhiTexture::MipMapped | QRhiTexture::UsedAsCompressedAtlas;
        // 光场是 24 层、每层 6 个朝向面的三维纹理，硬件三线性插值替代手工两层采样。
        const QByteArray lightBytes = read(root, "archive-baked-light.bin");
        const double lightTexels = double(lightBytes.size()) / (24.0 * 6.0 * 4.0);
        const int fieldSize = int(std::lround(std::sqrt(lightTexels)));
        if (fieldSize < 8 ||
            qint64(fieldSize) * fieldSize * 24 * 6 * 4 != qint64(lightBytes.size())) {
            qFatal("Baked light field is %lld bytes; expected 24 slices of a square 6-face RGBA8 field.",
                   static_cast<long long>(lightBytes.size()));
        }
        lightAtlas = texture3D({fieldSize * 6, fieldSize}, 24, QRhiTexture::RGBA8,
                               QRhiTexture::ThreeDimensional);
        upload3D(lightAtlas, lightBytes, 24);
        floor = plane(-100, -100, 100, 100, 0, 0, 0, 0, 0);
        if (glassSpineMesh >= 0) {
            // 透明（玻璃）主题不读取原版表面图集与法线响应图集，改绑 1×1 占位纹理省下显存与上传开销。
            surfaceAtlas = white;
            normalAtlas = white;
            normalAtlasRgba8 = false;
            const QByteArray glassBc7 = readOptional(modelRoot, "glass-surface-bc7.bin");
            const bool bc7Glass =
                !glassBc7.isEmpty() && rhi->isTextureFormatSupported(QRhiTexture::BC7, surfaceFlags);
            if (qEnvironmentVariableIsSet("RHINE_DEBUG_ATLAS")) {
                std::fprintf(stderr, "Glass atlas: %s, 1024^2, full mip chain\n",
                             bc7Glass ? "BC7" : "RGBA8");
                std::fflush(stderr);
            }
            if (bc7Glass) {
                glassAtlas = texture({1024, 1024}, QRhiTexture::BC7, surfaceFlags);
                uploadMippedBytes(glassAtlas, glassBc7, 1024, true);
            } else {
                const QImage atlas(":/models/glass-surface.png");
                glassAtlas = texture(atlas.size(), QRhiTexture::RGBA8, QRhiTexture::MipMapped);
                uploadMipped(glassAtlas, atlas);
            }
        } else {
            // 表面图集重排为 1024²：正面/背面 448²，侧面 56x448，顶/底 448x56。
            // RGB 以 sRGB8 存储线性辐亮度/4，着色器手工解码后乘回 4；法线响应仍为 RGBA16F。
            // mip 链在烘焙器里按线性光生成；BC7 可用时走压缩路径，否则回退 RGBA8。
            const QByteArray surfaceBc7 = readOptional(root, "archive-baked-surface-bc7.bin");
            const bool bc7Surface = !surfaceBc7.isEmpty() &&
                                    rhi->isTextureFormatSupported(QRhiTexture::BC7, surfaceFlags);
            if (qEnvironmentVariableIsSet("RHINE_DEBUG_ATLAS")) {
                std::fprintf(stderr, "Surface atlas: %s, 1024^2, full mip chain\n",
                             bc7Surface ? "BC7" : "RGBA8");
                std::fflush(stderr);
            }
            if (bc7Surface) {
                surfaceAtlas = texture({1024, 1024}, QRhiTexture::BC7, surfaceFlags);
                uploadMippedBytes(surfaceAtlas, surfaceBc7, 1024, true);
            } else {
                surfaceAtlas = texture({1024, 1024}, QRhiTexture::RGBA8, QRhiTexture::MipMapped);
                uploadMippedBytes(surfaceAtlas, read(root, "archive-baked-surface.bin"), 1024, false);
            }
            // 法线响应的位宽从文件字节数反推，不依赖编译期宏。
            // 文件大小是唯一不会说谎的来源：131072 = RGBA8，262144 = RGBA16F。
            const QByteArray normalBytes = read(root, "archive-baked-normal.bin");
            const auto normalFormat = RhineRender::classifyNormalAtlasBytes(normalBytes.size());
            if (normalFormat == RhineRender::NormalAtlasFormat::Invalid) {
                qFatal("archive-baked-normal.bin is %lld bytes; expected 131072 (RGBA8) or "
                       "262144 (RGBA16F). Re-bake with scripts/bake-archive-lighting.py.",
                       static_cast<long long>(normalBytes.size()));
            }
            // 纹理格式与着色器解码都按文件字节数走：这里建对应格式的纹理，
            // normalParams 把同一判定传给着色器，不再依赖编译宏。
            const bool normalRgba8 = normalFormat == RhineRender::NormalAtlasFormat::Rgba8;
            normalAtlasRgba8 = normalRgba8;
            normalAtlas = texture({128, 256}, normalRgba8 ? QRhiTexture::RGBA8 : QRhiTexture::RGBA16F);
            upload(normalAtlas, normalBytes);
            initializeLegacyCase();
        }
        QImage placeholder(512, 512, QImage::Format_RGBA8888_Premultiplied);
        placeholder.fill(QColor(94, 115, 112));
        QPainter placeholderPainter(&placeholder);
        placeholderPainter.setRenderHint(QPainter::Antialiasing);
        placeholderPainter.setPen(QPen(QColor(185, 196, 178), 2));
        placeholderPainter.drawEllipse(QRectF(52, 52, 408, 408));
        glyphs->text(placeholderPainter, "RHINE LAB", 130, 340, 34, "demibold", 1, QColor(215, 220, 204));
        placeholderPainter.end();
        placeholderCover = texture(placeholder.size(), QRhiTexture::RGBA8, QRhiTexture::MipMapped);
        uploadMipped(placeholderCover, placeholder);
    }
    void initializeLegacyCase() {
        // 盘面、盘边和中心透明环共享外壳中心；原网格及变换保持不变。
        auto print =
            DiscGeometry::annulus(DiscGeometry::HubRadius, DiscGeometry::PrintRadius, .105f, .105f, false);
        auto body = DiscGeometry::annulus(DiscGeometry::HoleRadius, DiscGeometry::Radius, .10f, .055f);
        auto hub = DiscGeometry::annulus(DiscGeometry::HoleRadius, DiscGeometry::HubRadius, .112f, .055f);
        coverPlane = buffer(print.bytes(), QRhiBuffer::VertexBuffer);
        discBody = buffer(body.bytes(), QRhiBuffer::VertexBuffer);
        discHub = buffer(hub.bytes(), QRhiBuffer::VertexBuffer);
        discPrintCount = print.count();
        discBodyCount = body.count();
        discHubCount = hub.count();
        musicLabelPlane = plane(-.83, .07, -.03, .29, 0, -.83, .07, .8, .22);
        caseDecoration = plane(-2.5, 0, 2.5, 3.7, .222, -2.5, 0, 5, 3.7);
        // 与主渲染路径一致：背景按需分两档（低档 1 倍 / 高档 2 倍），文字独立成片 16 倍。
        const QColor ink(65, 70, 62, 170), accent(119, 123, 96, 195);
        const auto paintDecoration = [&](QPainter &painter) {
            painter.setRenderHint(QPainter::Antialiasing);
            painter.setPen(QPen(ink, 1.4));
            for (auto point : {QPointF(75, 60), QPointF(930, 60), QPointF(75, 685), QPointF(930, 685)}) {
                painter.drawLine(point + QPointF(-10, 0), point + QPointF(10, 0));
                painter.drawLine(point + QPointF(0, -10), point + QPointF(0, 10));
            }
            painter.drawEllipse(QRectF(875, 574, 55, 55));
            painter.drawEllipse(QRectF(891, 574, 23, 55));
            painter.drawLine(875, 601, 930, 601);
            painter.fillRect(QRectF(875, 654, 25, 5), accent);
        };
        QImage decorationHigh(2000, 1480, QImage::Format_RGBA8888_Premultiplied);
        decorationHigh.fill(Qt::transparent);
        {
            QPainter painter(&decorationHigh);
            painter.scale(2, 2);
            paintDecoration(painter);
        }
        decorationTextureHigh =
            texture(decorationHigh.size(), QRhiTexture::RGBA8, QRhiTexture::MipMapped);
        uploadMipped(decorationTextureHigh, decorationHigh);
        QImage decorationLow(1000, 740, QImage::Format_RGBA8888_Premultiplied);
        decorationLow.fill(Qt::transparent);
        {
            QPainter painter(&decorationLow);
            paintDecoration(painter);
        }
        decorationTextureLow = texture(decorationLow.size(), QRhiTexture::RGBA8, QRhiTexture::MipMapped);
        uploadMipped(decorationTextureLow, decorationLow);
        // 装饰文字独立成片，按原 1000×740 画布坐标放大 16 倍绘制。
        const auto lettering = [&](QRect source, auto &&draw) {
            QImage image(source.size() * 16, QImage::Format_RGBA8888_Premultiplied);
            image.fill(Qt::transparent);
            QPainter text(&image);
            text.setRenderHint(QPainter::Antialiasing);
            text.scale(16, 16);
            text.translate(-source.x(), -source.y());
            draw(text);
            text.end();
            auto result = texture(image.size(), QRhiTexture::RGBA8, QRhiTexture::MipMapped);
            uploadMipped(result, image);
            return result;
        };
        letteringTextureFront = lettering(QRect(120, 664, 220, 46), [&](QPainter &text) {
            glyphs->text(text, "MUSIC ARCHIVE / 001", 130, 688, 15, "regular", .5, ink);
        });
        letteringTextureSpine = lettering(QRect(62, 348, 46, 128), [&](QPainter &text) {
            text.translate(75, 465);
            text.rotate(-90);
            glyphs->text(text, "RHINE LAB", 0, 0, 21, "demibold", 2, ink);
        });
        // 几何按原画布像素换算：200 px = 1 单位，x 从 -2.5 起、y 从 3.7 向下。
        caseLetteringFront = plane(-1.9, 0.15, -0.8, 0.38, .2225, -1.9, 0.15, 1.1, 0.23);
        caseLetteringSpine = plane(-2.19, 1.32, -1.96, 1.96, .2225, -2.19, 1.32, 0.23, 0.64);
    }
    void ensureArchiveHudPlane() {
        if (archiveHudPlane) {
            return;
        }
        constexpr float l = -.5f, r = .5f;
        const float vertices[] = {
            l,l,0, 0,0,1, 0,0, r,l,0, 0,0,1, 1,0, r,r,0, 0,0,1, 1,1,
            l,l,0, 0,0,1, 0,0, r,r,0, 0,0,1, 1,1, l,r,0, 0,0,1, 0,1
        };
        archiveHudPlane = buffer(QByteArray(reinterpret_cast<const char *>(vertices), sizeof(vertices)),
                                 QRhiBuffer::VertexBuffer);
    }
    void updateGlassLighting(Globals &g, const QJsonObject &frame) {
        const auto &spines = nativeBuffers.value(ArchiveSpineDrawId);
        const auto &rack = nativeBuffers.value(10);
        // 呼吸只更新矩阵与盒沿高度，实例身份不变时直接复用邻接索引。
        const bool spinesChanged = spines.ids != glassSpineIds;
        if (spinesChanged) {
            glassSpineIds = spines.ids;
            if (glassSpinePositions.capacity() < spines.ids.size()) {
                glassSpinePositions.reserve(spines.ids.size());
            }
            for (int i = 0; i < spines.ids.size(); ++i) {
                glassSpinePositions.insert(spines.ids[i], i);
            }
            glassSpinePositions.removeIf([&spines](auto entry) {
                const int index = entry.value();
                return index >= spines.ids.size() || spines.ids.at(index) != entry.key();
            });
        }
        if (spinesChanged || rack.ids != glassRackIds) {
            glassRackIds = rack.ids;
            glassNeighborSpines.resize(rack.ids.size());
            for (qsizetype i = 0; i < rack.ids.size(); ++i) {
                const auto id = rack.ids.at(i);
                const quint32 adjacent = (id & 0xffff0000u) | quint16(id + 1);
                glassNeighborSpines[i] = glassSpinePositions.value(adjacent, -1);
            }
        }
        const auto settled = [&](int slot) {
            return archiveSpineImmediate ||
                   archiveTextTime >= archiveSpineTiles.at(slot).fadeStart + SpineFadeDurationMs;
        };
        const auto paper = [&](int spine) {
            const int slot = archiveSpineSlots.value(spine);
            if (!slot) {
                return defaultSpineColor;
            }
            const auto &tile = archiveSpineTiles.at(slot);
            float t = archiveSpineOpacity.value(spine, 1.f);
            auto previous = defaultSpineColor;
            if (t >= 1.f) {
                if (settled(slot)) {
                    return tile.paperColor;
                }
                if (tile.fadeFrom) {
                    previous = archiveSpineTiles.at(tile.fadeFrom).paperColor;
                }
                t = std::clamp(float(archiveTextTime - tile.fadeStart) / float(SpineFadeDurationMs), 0.f, 1.f);
            }
            t = t * t * (3.f - 2.f * t);
            return QColor::fromRgbF(std::lerp(previous.redF(), tile.paperColor.redF(), t),
                                    std::lerp(previous.greenF(), tile.paperColor.greenF(), t),
                                    std::lerp(previous.blueF(), tile.paperColor.blueF(), t));
        };
        const auto selected = frame["stats"].toObject()["selectedCell"].toObject();
        const quint32 focus = quint32(quint16(selected["lane"].toInt())) << 16 | quint16(selected["row"].toInt());
        const int source = glassSpinePositions.value(focus, -1);
        QColor tint = archiveSpineColors.value(musicItem["cover"].toString(), defaultSpineColor);
        const int focusedSpine = frame.value("archiveSpineFocus").toInt(source);
        if (focusedSpine >= 0) {
            tint = paper(focusedSpine);
        }
        g.emissionColor = {tint.redF(), tint.greenF(), tint.blueF(), 1.f};
        g.normalParams.setZ(1.f);
        glassNeighbors.resize(rack.ids.size());
        for (qsizetype i = 0; i < rack.ids.size(); ++i) {
            const int neighbor = glassNeighborSpines.at(i);
            auto &sample = glassNeighbors[i];
            sample = {0.f, -10000.f};
            if (neighbor >= 0 && (neighbor + 1) * 64 <= spines.matrices.size()) {
                const int slot = archiveSpineSlots.value(neighbor);
                // Static seal colors live on the tile. Blending remains per frame while a tile fades.
                const float reveal = archiveSpineOpacity.value(neighbor, 1.f);
                const int rgb = !slot || reveal <= 0.f ? defaultSpineRgb
                                : reveal >= 1.f && settled(slot) ? archiveSpineTiles.at(slot).sealRgb
                                                                : packSealRgb(paper(neighbor));
                float matrix[16];
                memcpy(matrix, spines.matrices.constData() + neighbor * 64, sizeof(matrix));
                sample = {float(rgb), matrix[13] + 3.69f * matrix[5]};
            }
        }
    }
    float instanceQuality(int drawId, int index, float quality) const {
        if (drawId == ArchiveIndexDrawId) {
            return archiveIndexCodes.value(index, -1.f);
        }
        if (drawId == ArchiveHudDrawId) {
            return archiveHudSlots.value(index, -1.f);
        }
        if (drawId == ArchiveSpineDrawId) {
            return float(archiveSpineSlots.value(index));
        }
        if (glassAtlas && drawId == 10) {
            return glassNeighbors.value(index).x();
        }
        return quality;
    }
    float instanceClarity(int drawId, int index, float clarity) const {
        if (drawId == ArchiveIndexDrawId) {
            return archiveIndexDistances.value(index, 0.f);
        }
        if (drawId == ArchiveSpineDrawId) {
            const auto tile = archiveSpineSlots.value(index);
            if (tile == 0 || archiveSpineImmediate) {
                return 1.f;
            }
            const float reveal = archiveSpineOpacity.value(index, 1.f);
            if (reveal < 1.f) {
                return reveal;
            }
            const auto elapsed = archiveTextTime - archiveSpineTiles.at(tile).fadeStart;
            return std::clamp(float(elapsed) / float(SpineFadeDurationMs), 0.f, 1.f);
        }
        if (glassAtlas && drawId == 10) {
            return glassNeighbors.value(index).y();
        }
        return clarity;
    }
    float instanceTheme(int drawId, int index, float theme) const {
        if (drawId == ArchiveHudDrawId) {
            return theme * archiveHudOpacity.value(index, 1.f);
        }
        if (drawId == ArchiveSpineDrawId) {
            const auto tile = archiveSpineSlots.value(index);
            return tile > 0 && archiveSpineOpacity.value(index, 1.f) >= 1.f
                       ? float(archiveSpineTiles.at(tile).fadeFrom) : 0.f;
        }
        return theme;
    }
    float instanceMode(int drawId, float theme, float detailFade) const {
        if (glassAtlas && drawId == ArchiveSpineDrawId) {
            // 透明主题的封条明灭借用实例 mode 通道传递放入/放出进度，避免切歌时整条瞬变。
            return viewerMode ? 1.f : std::clamp(theme, 0.f, 1.f);
        }
        return detailFade;
    }

    void updateArchiveIndex(const QJsonArray &items, bool archiveScene) {
        archiveIndexCodes.clear();
        archiveIndexDistances.clear();
        archiveIndexPending = false;
        if (!archiveIndexAtlas) {
            if (!archiveScene && items.isEmpty()) {
                return;
            }
            // 普通资料库即可预先栅格化数字。共享像素可跨 RHI 重建复用，渲染线程无需等待字形首次加载。
            static const auto digits = QtConcurrent::run(ArchiveIndexDigits::rasterize);
            archiveIndexPending = !items.isEmpty() && !referenceRender && !digits.isFinished();
            if (!digits.isFinished() && (items.isEmpty() || archiveIndexPending)) {
                return;
            }
            ensureArchiveHudPlane();
            archiveIndexAtlas = texture({ArchiveIndexDigits::Width, ArchiveIndexDigits::Height},
                                        QRhiTexture::RGBA8, QRhiTexture::MipMapped);
            uploadMipped(archiveIndexAtlas, digits.result());
        }
        archiveIndexCodes.reserve(items.size());
        archiveIndexDistances.reserve(items.size());
        for (const auto &value : items) {
            const auto entry = value.toObject();
            archiveIndexCodes.append(float(entry["code"].toDouble(-1.)));
            archiveIndexDistances.append(float(entry["dist"].toDouble(0.)));
        }
    }

    ArchiveTextureWorker *startArchiveTextureWorker() {
        if (referenceRender || !archiveTextureWorkerEnabled) {
            return nullptr;
        }
        if (!archiveTextureWorker) {
            archiveTextureWorker = std::make_unique<ArchiveTextureWorker>(*glyphs, glassSpineMesh >= 0);
        }
        return archiveTextureWorker.get();
    }

    void updateArchiveHud(const QJsonArray &labels) {
        if (labels == archiveHudContents && !archiveHudPending) {
            return;
        }
        archiveHudContents = labels;
        archiveHudPending = false;
        archiveHudSlots.clear();
        if (labels.isEmpty()) {
            if (archiveTextureWorker) {
                archiveTextureWorker->prefetchHud({});
            }
            return;
        }
        ensureArchiveHudPlane();
        if (!archiveHudAtlas) {
            archiveHudAtlas = texture({ArchiveHudLabel::Width, ArchiveHudLabel::Height * ArchiveHudLabel::TileCount},
                                      QRhiTexture::R8, QRhiTexture::MipMapped);
        }
        QList<ArchiveHudLabel::Content> contents;
        contents.reserve(labels.size());
        for (const auto &value : labels) {
            const auto row = value.toObject();
            const auto title = row["title"].toString();
            contents.append({title.isEmpty() ? QStringLiteral("未命名歌单") : title, row["total"].toInt(-1),
                             row["position"].toInt(), row["kind"].toString(), row["playing"].toBool()});
        }
        auto *worker = startArchiveTextureWorker();
        QList<QList<QImage>> preparedImages;
        QBitArray prepared;
        if (worker) {
            preparedImages.resize(contents.size());
            prepared.resize(contents.size());
            QList<ArchiveHudLabel::Content> requests;
            for (qsizetype i = 0; i < contents.size(); ++i) {
                const auto &content = contents.at(i);
                const bool resident = std::any_of(archiveHudTiles.cbegin(), archiveHudTiles.cend(),
                                                  [&](const ArchiveHudLabel::Tile &tile) {
                                                      return tile.lastUsed && tile.content == content;
                                                  });
                if (!resident) {
                    preparedImages[i] = worker->hud(content);
                    if (preparedImages.at(i).isEmpty()) {
                        requests.append(content);
                    } else {
                        prepared.setBit(i);
                    }
                }
            }
            worker->prefetchHud(requests);
        }
        // Spread the first overview's expensive text masks and mip uploads across frames.
        const auto assignments = ArchiveHudLabel::assignTiles(
            archiveHudTiles, contents, generation, referenceRender ? ArchiveHudLabel::TileCount : 1, prepared);
        QList<QRhiTextureUploadEntry> entries;
        for (qsizetype i = 0; i < assignments.size(); ++i) {
            const auto &assignment = assignments.at(i);
            if (assignment.slot < 0) {
                archiveHudSlots.append(-1.f);
                archiveHudPending |= i < ArchiveHudLabel::TileCount && !referenceRender;
                continue;
            }
            const bool selected = labels.at(i).toObject()["selected"].toBool();
            archiveHudSlots.append(float(assignment.slot + (selected ? ArchiveHudLabel::TileCount : 0)));
            if (!assignment.upload) {
                continue;
            }
            const auto levels = worker ? preparedImages.at(i) : ArchiveTextureWorker::paintHud(contents.at(i));
            archiveHudWorkerUploads += worker != nullptr;
            // 只初始化已经分配的图块。着色器读取的 0–6 层在图块可见前全部上传。
            for (int level = 0; level < levels.size(); ++level) {
                const auto &coverage = levels.at(level);
                const QByteArray pixels(reinterpret_cast<const char *>(coverage.constBits()), coverage.sizeInBytes());
                QRhiTextureSubresourceUploadDescription upload(pixels);
                upload.setSourceSize(coverage.size());
                upload.setDestinationTopLeft({0, assignment.slot * coverage.height()});
                entries.append(QRhiTextureUploadEntry(0, level, upload));
            }
        }
        if (!entries.isEmpty()) {
            QRhiTextureUploadDescription upload;
            upload.setEntries(entries.cbegin(), entries.cend());
            updates->uploadTexture(archiveHudAtlas, upload);
        }
    }

    static quint64 textInstanceId(const QVector<quint32> &ids, qsizetype index) {
        return index < ids.size() ? quint64(ids.at(index)) : (quint64(1) << 32) + quint64(index);
    }

    void updateArchiveHudReveal(bool immediate) {
        archiveHudRevealing = false;
        if (immediate || archiveHudContents.isEmpty()) {
            archiveHudReveal.clear();
            archiveHudOpacity.clear();
            return;
        }
        const auto it = nativeBuffers.constFind(ArchiveHudDrawId);
        const auto ids = it == nativeBuffers.cend() ? QVector<quint32>{} : it->ids;
        int starts = 2;
        archiveHudOpacity.resize(archiveHudContents.size());
        for (qsizetype i = 0; i < archiveHudContents.size(); ++i) {
            const auto row = archiveHudContents.at(i).toObject();
            const auto key = row["key"].toString() + QChar(0x1f) + row["title"].toString();
            const bool ready = archiveHudSlots.value(i, -1.f) >= 0.f;
            const float opacity = archiveHudReveal.update(textInstanceId(ids, i), key, generation,
                                                         archiveTextTime, 0, ready, starts);
            archiveHudOpacity[i] = opacity * opacity * (3.f - 2.f * opacity);
            archiveHudRevealing |= ready && opacity < 1.f;
        }
        archiveHudReveal.finishFrame(generation);
    }

    void updateArchiveSpineReveal(const QVector<quint32> &ids) {
        archiveSpineRevealing = false;
        revealingSpineText.clear();
        if (archiveSpineImmediate) {
            archiveSpineReveal.clear();
            archiveSpineOpacity.clear();
            return;
        }
        archiveSpineOpacity.fill(1.f, archiveSpineEntries.size());
        int starts = 6;
        for (const auto i : std::as_const(archiveSpinePaintOrder)) {
            const auto &entry = archiveSpineEntries.at(i);
            if (entry.title.isEmpty()) {
                continue;
            }
            const bool ready = archiveSpineSlots.value(i) > 0;
            const float opacity = archiveSpineReveal.update(textInstanceId(ids, i), entry.textKey, generation,
                                                           archiveTextTime, RhineRender::ArchiveTextReveal::SpineBlankMs,
                                                           ready, starts);
            archiveSpineOpacity[i] = opacity;
            archiveSpineRevealing |= ready && opacity < 1.f;
            if (ready && opacity > 0.f && opacity < 1.f) {
                revealingSpineText.insert(entry.key);
            }
        }
        archiveSpineReveal.finishFrame(generation);
    }

    void initializeArchiveSpines() {
        if (archiveSpineAtlas) {
            return;
        }
        archiveSpineAtlas = texture({SpineWidth * SpineColumns, SpineHeight * SpineRows}, QRhiTexture::RGBA8);
        archiveSpineTiles.resize(SpineColumns * SpineRows);
        const auto paper = ArchiveTextureWorker::paintSpine(*glyphs, glassSpineMesh >= 0, {{}, defaultSpineColor});
        const QRhiTextureSubresourceUploadDescription paperUpload(paper);
        updates->uploadTexture(archiveSpineAtlas, QRhiTextureUploadDescription({0, 0, paperUpload}));
        if (glassSpineMesh >= 0) {
            return;
        }
        const auto y0 = 0.20f;
        const auto y1 = 3.53f;
        const auto z0 = -0.12f;
        const auto z1 = 0.192f;
        const auto x = -2.499f;
        const float vertices[] = {
            x, y0, z0, -1, 0, 0, 0, 0, x, y0, z1, -1, 0, 0, 1, 0, x, y1, z1, -1, 0, 0, 1, 1,
            x, y0, z0, -1, 0, 0, 0, 0, x, y1, z1, -1, 0, 0, 1, 1, x, y1, z0, -1, 0, 0, 0, 1,
        };
        archiveSpinePlane = buffer(QByteArray(reinterpret_cast<const char *>(vertices), sizeof(vertices)),
                                   QRhiBuffer::VertexBuffer);
    }

    void cacheArchiveSpineEntries(const QJsonArray &tracks) {
        archiveSpineContents = tracks;
        archiveSpineEntries.clear();
        archiveSpineEntries.resize(tracks.size());
        archiveSpinePaintOrder.clear();
        archiveSpinePaintOrder.reserve(tracks.size());
        QList<qsizetype> otherSpines;
        for (qsizetype i = 0; i < tracks.size(); ++i) {
            const auto entry = tracks.at(i);
            if (entry.isNull()) {
                continue;
            }
            const auto track = entry.toObject();
            auto &cached = archiveSpineEntries[i];
            cached.title = track["title"].toString();
            cached.cover = track["cover"].toString();
            cached.textKey = track["key"].toString() + QChar(0x1f) + cached.title;
            cached.key = cached.textKey + QChar(0x1f) + cached.cover;
            // 先准备当前列和相邻列，图块仍按模型索引绑定。
            if (track["focused"].toBool()) {
                archiveSpinePaintOrder.prepend(i);
            } else {
                auto &queue = track["priority"].toBool() ? archiveSpinePaintOrder : otherSpines;
                queue.append(i);
            }
        }
        archiveSpinePaintOrder.append(otherSpines);
    }

    void updateArchiveSpines(const QJsonArray &tracks, bool reducedMotion) {
        const bool wasImmediate = archiveSpineImmediate;
        archiveSpineImmediate = referenceRender || reducedMotion;
        if (tracks.isEmpty()) {
            archiveSpineSlots.clear();
            archiveSpineInstanceIds.clear();
            archiveSpineReveal.clear();
            archiveSpineOpacity.clear();
            revealingSpineText.clear();
            archiveSpineRevealing = false;
            archiveSpineContents = {};
            archiveSpineEntries.clear();
            archiveSpinePaintOrder.clear();
            archiveSpinePaletteContents.clear();
            archiveSpineFadeUntil = 0;
            archiveSpinePending = false;
            if (archiveTextureWorker) {
                archiveTextureWorker->prefetchSpines({});
            }
            return;
        }
        initializeArchiveSpines();
        const auto ids = nativeBuffers.value(ArchiveSpineDrawId).ids;
        const bool tracksChanged = tracks != archiveSpineContents;
        const bool paletteChanged = tracksChanged || archiveSpineColors != archiveSpinePaletteContents;
        if (!paletteChanged && ids == archiveSpineInstanceIds && !archiveSpinePending) {
            if (archiveSpineRevealing || wasImmediate != archiveSpineImmediate) {
                updateArchiveSpineReveal(ids);
            }
            return;
        }
        if (tracksChanged) {
            cacheArchiveSpineEntries(tracks);
        }
        if (paletteChanged) {
            archiveSpinePaletteContents = archiveSpineColors;
            for (const auto index : std::as_const(archiveSpinePaintOrder)) {
                auto &entry = archiveSpineEntries[index];
                entry.palette = archiveSpineColors.value(entry.cover);
            }
        }
        archiveSpineInstanceIds = ids;
        archiveSpinePending = false;
        archiveSpineFadeUntil = 0;
        // 相邻列离开视野时仍保留最近使用顺序，回切时可直接复用成品。
        for (const int slot : std::as_const(archiveSpineSlots)) {
            if (slot > 0) {
                archiveSpineTiles[slot].frame = generation - 1;
            }
        }
        bool hasHeldTiles = false;
        for (auto &tile : archiveSpineTiles) {
            if (tile.holdUntil > archiveTextTime) {
                tile.frame = generation;
                hasHeldTiles = true;
            }
        }
        QVector<QColor> colors(archiveSpineEntries.size());
        // Keep tiles used by the current frame alive before choosing upload slots.
        for (const auto i : std::as_const(archiveSpinePaintOrder)) {
            const auto &entry = archiveSpineEntries.at(i);
            const bool hasPalette = entry.palette.isValid();
            auto color = hasPalette ? entry.palette : defaultSpineColor;
            if (const auto cached = archiveSpineIndices.constFind(entry.key); cached != archiveSpineIndices.cend()) {
                auto &tile = archiveSpineTiles[*cached];
                tile.frame = generation;
                if (!hasPalette) {
                    color = tile.paperColor;
                }
            }
            colors[i] = color;
        }
        auto available = std::count_if(std::next(archiveSpineTiles.cbegin()), archiveSpineTiles.cend(),
                                       [this](const SpineTile &tile) { return tile.frame != generation; });
        const qint64 uploadBytes = uploadBudget > 0
                                       ? std::min(SpineUploadLimit, uploadBudget - uploadedThisFrame)
                                       : SpineUploadLimit;
        archiveSpineSlots.fill(0, archiveSpineEntries.size());
        QList<QRhiTextureUploadEntry> uploads;
        auto *worker = startArchiveTextureWorker();
        QList<ArchiveTextureWorker::SpineRequest> requests;
        constexpr qsizetype maxQueuedSpines = 16;
        const auto queueSpine = [&](const ArchiveTextureWorker::SpineRequest &request) {
            if (worker && requests.size() < maxQueuedSpines && !requests.contains(request)) {
                requests.append(request);
            }
        };
        QElapsedTimer preparation;
        for (const auto slot : std::as_const(archiveSpinePaintOrder)) {
            const auto &entry = archiveSpineEntries.at(slot);
            const auto color = colors.at(slot);
            auto index = archiveSpineIndices.value(entry.key, 0);
            if (index > 0 && archiveSpineTiles.at(index).paperColor == color) {
                archiveSpineSlots[slot] = index;
                archiveSpineFadeUntil = std::max(archiveSpineFadeUntil,
                                                archiveSpineTiles.at(index).fadeStart + SpineFadeDurationMs);
                continue;
            }
            const bool recoloring = index > 0 && !archiveSpineImmediate;
            if (recoloring && (archiveSpineTiles.at(index).fadeStart + SpineFadeDurationMs > archiveTextTime ||
                              revealingSpineText.contains(entry.key))) {
                // 先完成标题淡入，再从同一段文字过渡到封面色。
                archiveSpineSlots[slot] = index;
                archiveSpinePending = true;
                continue;
            }
            if ((index == 0 || recoloring) && available == 0) {
                // 图集满时保留已有标题或底条，等过渡图块释放或下一次可见集合更新。
                archiveSpineSlots[slot] = index;
                archiveSpinePending |= hasHeldTiles;
                continue;
            }
            const ArchiveTextureWorker::SpineRequest request{entry.title, color};
            if (!referenceRender &&
                (uploads.size() >= SpinePaintLimit || (uploads.size() + 1) * SpineTileBytes > uploadBytes ||
                 (!uploads.isEmpty() && preparation.nsecsElapsed() >= SpinePaintTimeLimitNs))) {
                // Rendering can prepare the next batch even when this frame cannot upload it.
                queueSpine(request);
                archiveSpinePending = true;
                archiveSpineSlots[slot] = index;
                continue;
            }
            QImage pixels;
            if (worker) {
                if (requests.size() < maxQueuedSpines) {
                    pixels = worker->spine(request);
                    if (pixels.isNull()) {
                        queueSpine(request);
                    }
                }
            } else {
                if (uploads.isEmpty()) {
                    preparation.start();
                }
                pixels = ArchiveTextureWorker::paintSpine(*glyphs, glassSpineMesh >= 0, request);
            }
            if (pixels.isNull()) {
                archiveSpineSlots[slot] = index;
                archiveSpinePending |= worker != nullptr;
                continue;
            }
            if (worker && uploads.isEmpty()) {
                preparation.start();
            }
            archiveSpineWorkerUploads += worker != nullptr;
            const int fadeFrom = recoloring ? index : 0;
            if (index == 0 || recoloring) {
                const auto oldest = std::min_element(
                    std::next(archiveSpineTiles.begin()), archiveSpineTiles.end(),
                    [](const SpineTile &a, const SpineTile &b) { return a.frame < b.frame; });
                index = int(oldest - archiveSpineTiles.begin());
                if (archiveSpineIndices.value(oldest->key, 0) == index) {
                    archiveSpineIndices.remove(oldest->key);
                }
                archiveSpineIndices.insert(entry.key, index);
                --available;
            }
            QRhiTextureSubresourceUploadDescription upload(pixels);
            upload.setDestinationTopLeft(
                {(index % SpineColumns) * SpineWidth, (index / SpineColumns) * SpineHeight});
            uploads.append(QRhiTextureUploadEntry(0, 0, upload));
            const auto fadeStart = fadeFrom > 0 ? archiveTextTime : -SpineFadeDurationMs;
            if (fadeFrom > 0) {
                auto &previousTile = archiveSpineTiles[fadeFrom];
                previousTile.key.clear();
                previousTile.holdUntil = fadeStart + SpineFadeDurationMs;
            }
            archiveSpineTiles[index] = {entry.key, color, generation, fadeStart, fadeFrom, 0, packSealRgb(color)};
            archiveSpineFadeUntil = std::max(archiveSpineFadeUntil, fadeStart + SpineFadeDurationMs);
            archiveSpineSlots[slot] = index;
        }
        if (worker) {
            worker->prefetchSpines(requests);
        }
        if (!uploads.isEmpty()) {
            QRhiTextureUploadDescription upload;
            upload.setEntries(uploads.cbegin(), uploads.cend());
            updates->uploadTexture(archiveSpineAtlas, upload);
        }
        updateArchiveSpineReveal(ids);
    }

    ~Renderer() {
        setCoverCompletionReceiver(nullptr);
        if (updates) {
            updates->release();
        }
    }
    void submitResourceUpdates(QRhiCommandBuffer *cb) {
        if (updates) {
            cb->resourceUpdate(std::exchange(updates, nullptr));
        }
    }
    QRhiBuffer *plane(float x0, float y0, float x1, float y1, float z, float ux, float uy, float uw,
                      float uh) {
        std::vector<float> vertices;
        for (auto v : {QVector2D{x0, y0}, QVector2D{x1, y0}, QVector2D{x1, y1}, QVector2D{x0, y0},
                       QVector2D{x1, y1}, QVector2D{x0, y1}}) {
            // 与主渲染路径一致的八分量顶点：位置、法线、UV。
            float data[] = {v.x(), v.y(), z, 0, 0, 1, uw ? (v.x() - ux) / uw : 0, uh ? (v.y() - uy) / uh : 0};
            vertices.insert(vertices.end(), std::begin(data), std::end(data));
        }
        return buffer(QByteArray(reinterpret_cast<const char *>(vertices.data()), vertices.size() * 4),
                      QRhiBuffer::VertexBuffer);
    }
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
    Target makeTarget(QRhiTexture *texture, QRhiTexture *depth = nullptr, QRhiTexture *resolve = nullptr,
                      QRhiTexture *vectors = nullptr, bool discardDepth = false) {
#else
    Target makeTarget(QRhiTexture *texture, QRhiTexture *depth = nullptr, QRhiTexture *resolve = nullptr,
                      bool discardDepth = false) {
#endif
        QRhiTextureRenderTargetDescription desc;
        if (texture) {
            QRhiColorAttachment attachment(texture);
            if (resolve) {
                attachment.setResolveTexture(resolve);
            }
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
            if (vectors) {
                // 第二颜色附件：运动矢量与颜色同一趟栅格化输出。
                desc.setColorAttachments({attachment, QRhiColorAttachment(vectors)});
            } else {
                desc.setColorAttachments({attachment});
            }
#else
            desc.setColorAttachments({attachment});
#endif
        }
        desc.setDepthTexture(depth);
        auto rt = own(rhi->newTextureRenderTarget(desc), true);
        // D04：storeOp 与 loadOp 写在兼容 render pass 描述符里，所以必须在它创建之前打到目标上。
        // 只影响"pass 结束后深度内容是否落盘"，深度测试与清除照旧。
        if (discardDepth && depth) {
            rt->setFlags(rt->flags() | QRhiTextureRenderTarget::DoNotStoreDepthStencilContents);
        }
        auto rp = own(rt->newCompatibleRenderPassDescriptor(), true);
        rt->setRenderPassDescriptor(rp);
        create(rt);
        return {resolve ? resolve : texture, rt, rp};
    }
    bool ensureInstancePool(quint64 needBytes) {
#ifdef Q_OS_DARWIN
        if (instancePoolEnabled && rhi->backend() != QRhi::Vulkan && rhi->backend() != QRhi::Metal) {
            // Vulkan 与 Metal 的动态缓冲由 QRhi 维护帧槽；其他后端保留逐 draw buffer。
            instancePoolEnabled = false;
            poolFallback = QStringLiteral("当前后端未启用实例池");
            return false;
        }
#else
        if (instancePoolEnabled && rhi->backend() != QRhi::Vulkan) {
            instancePoolEnabled = false;
            poolFallback = QStringLiteral("非 Vulkan 后端");
            return false;
        }
#endif
        const quint64 bytes = RhineRender::instancePoolBytes(needBytes, instancePool.capacity);
        if (!bytes) {
            instancePoolEnabled = false;
            poolFallback = QStringLiteral("单帧实例字节超过 64 MiB 上限");
            qInfo().noquote() << "Vulkan 实例池: 单帧实例字节超过上限，回退逐 draw buffer";
            return false;
        }
        if (instancePool.buffer && bytes == instancePool.capacity) {
            return true;
        }
        retire(instancePool.buffer);
        instancePool.buffer = create(
            own(rhi->newBuffer(QRhiBuffer::Dynamic, QRhiBuffer::VertexBuffer, int(bytes))));
        if (vkProbe) {
            ++vkWindow.dynamicBufferCreates;
        }
        instancePool.capacity = bytes;
        instancePool.mirror.clear();
        return true;
    }
    /// 直写模式：整块映射，本帧所有材质槽位必须写满（不能因为"内容没变"跳过）。
    void beginMaterialArenaWrite() {
        if (!directWrite || !materialArena.buffer || materialArenaMap) {
            return;
        }
        materialArenaMap = reinterpret_cast<uchar *>(
            materialArena.buffer->beginFullDynamicBufferUpdateForCurrentFrame());
        if (!materialArenaMap) {
            directWrite = false;
            directWriteFallback = QStringLiteral("后端不支持 beginFullDynamicBufferUpdate");
            qInfo().noquote() << "Vulkan arena: 后端不支持整块直写，回退 updateDynamicBuffer";
        }
    }
    void endMaterialArenaWrite() {
        if (!materialArenaMap) {
            return;
        }
        materialArena.buffer->endFullDynamicBufferUpdateForCurrentFrame();
        materialArenaMap = nullptr;
    }
    void disableUniformArena(const char *reason) {
        if (!uniformArena) {
            return;
        }
        uniformArena = false;
        arenaFallback = QString::fromUtf8(reason);
        endMaterialArenaWrite();
        for (auto &byCover : materialBindings) {
            for (auto &entry : byCover) {
                retire(entry.bindings);
            }
        }
        materialBindings.clear();
        // 已经按动态偏移建过布局；不整批重建，后续静态 SRB 会和布局不兼容。
        if (!layoutOnlyPipelines) {
            clearPipelines();
        }
        qInfo().noquote() << "Vulkan arena: 关闭（" << reason << "），回退逐材质 uniform buffer";
    }
    /// 把 arena 撑到至少 needSlots 个槽位；返回 false 表示这一档不可用（调用方回退）。
    bool ensureMaterialArena(quint32 needSlots) {
        const quint32 alignment = quint32(qMax(1, rhi->ubufAlignment()));
        const quint32 stride = RhineRender::arenaStride(quint32(sizeof(Surface)), alignment);
        const quint64 maxRange = quint64(rhi->resourceLimit(QRhi::MaxUniformBufferRange));
        if (!stride || !RhineRender::dynamicOffsetFits(0, sizeof(Surface), stride, maxRange, stride)) {
            disableUniformArena("单槽位超出一次绑定上限");
            return false;
        }
        const quint32 slotsNow =
            materialArena.buffer ? quint32(materialArena.capacity / materialArena.stride) : 0;
        if (materialArena.buffer && materialArena.stride == stride && slotsNow >= needSlots) {
            return true;
        }
        quint32 slotCount = slotsNow ? slotsNow : 64;
        while (slotCount < needSlots && slotCount < 256) {
            slotCount *= 2;
        }
        if (slotCount < needSlots) {
            disableUniformArena("材质槽位超过 256");
            return false;
        }
        const quint64 capacity = RhineRender::arenaCapacityFor(stride, slotCount, 1ull << 20);
        if (!capacity) {
            disableUniformArena("arena 容量超过 1 MiB");
            return false;
        }
        // 正在整块直写的 buffer 不能悄悄换掉：先收尾，本帧剩下的写回落到 updateDynamicBuffer。
        endMaterialArenaWrite();
        retire(materialArena.buffer);
        for (auto &byCover : materialBindings) {
            for (auto &entry : byCover) {
                retire(entry.bindings);
            }
        }
        materialBindings.clear();
        materialArena.buffer = create(
            own(rhi->newBuffer(QRhiBuffer::Dynamic, QRhiBuffer::UniformBuffer, int(capacity))));
        if (vkProbe) {
            ++vkWindow.dynamicBufferCreates;
        }
        materialArena.stride = stride;
        materialArena.capacity = quint32(capacity);
        materialArena.maxRange = maxRange;
        materialArena.generation += 1;
        // 新 buffer 内容是未定义的：所有槽位必须重写一遍。
        materialArena.committed.clear();
        // 布局 SRB 里写死了 arena 指针，buffer 一换就得重建；pipeline 绑着布局，一并清掉。
        if (!layoutOnlyPipelines) {
            clearPipelines();
        }
        return true;
    }
    /**
     * E02：按本帧真正要用的材质键规划槽位。
     *
     * 先回收本帧不再出现的键，再只为新增键扩容；`used` 只在空闲槽耗尽时前进。
     * 按 `used + draws.size()` 预留会把水位一路推高，最终撞上 256 槽上限并关掉 arena。
     */
    bool planMaterialArena(const QSet<RhineRender::MaterialSlotKey> &active) {
        if (!uniformArena) {
            return false;
        }
        for (auto it = materialArena.offsets.begin(); it != materialArena.offsets.end();) {
            if (active.contains(it.key())) {
                ++it;
                continue;
            }
            freeSlots.append(it.value());
            // 槽位要给别人用了：旧内容不再代表任何键，直写与差分都必须重写。
            materialArena.committed.remove(it.value());
            it = materialArena.offsets.erase(it);
        }
        if (freeSlots.size() > 1) {
            std::sort(freeSlots.begin(), freeSlots.end());
            freeSlots.erase(std::unique(freeSlots.begin(), freeSlots.end()), freeSlots.end());
        }
        const auto plan = RhineRender::planMaterialSlots(
            quint32(active.size()), quint32(materialArena.offsets.size()), quint32(freeSlots.size()),
            materialArena.used);
        if (!RhineRender::materialSlotPlanFits(plan.needSlots, 256)) {
            freeSlots.clear();
            disableUniformArena("材质槽位超过 256");
            return false;
        }
        return ensureMaterialArena(plan.needSlots);
    }
    /// 材质键 → 槽位：优先复用本帧回收的空闲槽，槽位不再随历史增长。
    quint32 materialSlot(const RhineRender::MaterialSlotKey &key, bool *ok) {
        const auto it = materialArena.offsets.constFind(key);
        if (it != materialArena.offsets.constEnd()) {
            *ok = true;
            return it.value();
        }
        quint32 slot = 0;
        if (!freeSlots.isEmpty()) {
            slot = freeSlots.takeFirst();
        } else {
            if (!materialArena.buffer && !ensureMaterialArena(1)) {
                *ok = false;
                return 0;
            }
            slot = materialArena.used;
            materialArena.used = slot + 1;
        }
        materialArena.offsets.insert(key, slot);
        *ok = true;
        return slot;
    }
    /// 内容变了才写 GPU；但整块直写映射的是本帧的原生副本，内容相同也必须写满。
    void writeMaterial(quint32 slot, const Surface &material) {
        const QByteArray bytes(reinterpret_cast<const char *>(&material), sizeof(material));
        const auto it = materialArena.committed.constFind(slot);
        const bool sameContent = it != materialArena.committed.constEnd() && it.value() == bytes;
        if (!RhineRender::materialWriteRequired(materialArenaMap != nullptr, sameContent)) {
            return;
        }
        if (materialArenaMap) {
            // 直写：不比对内容，整块映射里按槽位写满——跳过会留下上一帧槽位的残值。
            memcpy(materialArenaMap + quint64(slot) * materialArena.stride, bytes.constData(), sizeof(Surface));
        } else {
            updates->updateDynamicBuffer(materialArena.buffer, int(slot * materialArena.stride),
                                         int(sizeof(Surface)), bytes.constData());
        }
        materialArena.committed.insert(slot, bytes);
        if (vkProbe) {
            ++vkWindow.dynamicBufferUpdates;
            vkWindow.dynamicBufferBytes += quint64(sizeof(Surface));
        }
    }
    QRhiShaderResourceBinding labelBinding(QRhiTexture *label) const {
        // 唱片脊图集只上传第 0 层，OpenGL 的 mipmap 过滤要求纹理拥有完整的 mip 链。
        const auto sampler = label->flags().testFlag(QRhiTexture::MipMapped) ? mipSampler : linear;
        return QRhiShaderResourceBinding::sampledTexture(4, QRhiShaderResourceBinding::FragmentStage, label,
                                                         sampler);
    }
    /// 按纹理组合复用 SRB：动态偏移让同一个 SRB 服务任意槽位。
    QRhiShaderResourceBindings *materialBindingsFor(QRhiTexture *label, QRhiTexture *cover) {
        auto &byCover = materialBindings[label];
        auto it = byCover.find(cover);
        if (it != byCover.end()) {
            if (it->arena == materialArena.generation) {
                it->used = generation;
                return it->bindings;
            }
            retire(it->bindings);
            byCover.erase(it);
        }
        const auto stages = QRhiShaderResourceBinding::VertexStage | QRhiShaderResourceBinding::FragmentStage;
        auto *created = bindings(
            {QRhiShaderResourceBinding::uniformBuffer(0, stages, globalBuffer),
             QRhiShaderResourceBinding::uniformBufferWithDynamicOffset(1, stages, materialArena.buffer,
                                                                      int(sizeof(Surface))),
             QRhiShaderResourceBinding::sampledTexture(2, QRhiShaderResourceBinding::FragmentStage,
                                                       surfaceAtlas, mipSampler),
             QRhiShaderResourceBinding::sampledTexture(3, QRhiShaderResourceBinding::FragmentStage,
                                                       lightAtlas, volume),
             labelBinding(label),
             QRhiShaderResourceBinding::sampledTexture(5, QRhiShaderResourceBinding::FragmentStage, cover,
                                                       mipSampler),
             QRhiShaderResourceBinding::sampledTexture(6, QRhiShaderResourceBinding::FragmentStage,
                                                       normalAtlas, linear)},
            false);
        byCover.insert(cover, MaterialBindingEntry{created, materialArena.generation, generation});
        return created;
    }
    struct ArenaBinding {
        QRhiShaderResourceBindings *bindings = nullptr;
        quint32 offset = 0;
    };
    ArenaBinding arenaMaterial(const RhineRender::MaterialSlotKey &key, const Surface &material,
                               QRhiTexture *label, QRhiTexture *cover) {
        bool ok = false;
        const quint32 slot = materialSlot(key, &ok);
        if (!ok) {
            return {};
        }
        writeMaterial(slot, material);
        const quint32 offset = slot * materialArena.stride;
        if (!RhineRender::dynamicOffsetFits(offset, sizeof(Surface), materialArena.capacity,
                                            materialArena.maxRange, materialArena.stride)) {
            return {};
        }
        return ArenaBinding{materialBindingsFor(label, cover), offset};
    }
    /// 一帧结束：这一帧没被任何 draw 用到的 SRB 组合退休（纹理换掉后它们就再也不该活着）。
    void pruneMaterialBindings() {
        for (auto it = materialBindings.begin(); it != materialBindings.end();) {
            for (auto inner = it.value().begin(); inner != it.value().end();) {
                if (inner->used != generation || inner->arena != materialArena.generation) {
                    retire(inner->bindings);
                    inner = it.value().erase(inner);
                } else {
                    ++inner;
                }
            }
            if (it.value().isEmpty()) {
                it = materialBindings.erase(it);
            } else {
                ++it;
            }
        }
    }
    void invalidateBindings(QRhiTexture *texture = nullptr) {
        for (auto &state : materials) {
            // 换曲只影响采样该纹理的材质；窗口尺寸变化才需要整批重新绑定。
            if (texture && state.label != texture && state.cover != texture) {
                continue;
            }
            retire(state.bindings);
            state.bindings = nullptr;
        }
        if (!texture) {
            for (auto &byCover : materialBindings) {
                for (auto &entry : byCover) {
                    retire(entry.bindings);
                }
            }
            materialBindings.clear();
        }
    }
    void clearPostBindings() {
        for (auto binding : std::as_const(postBindings)) {
            retire(binding);
        }
        postBindings.clear();
#ifdef Q_OS_DARWIN
        postColor = nullptr;
#endif
    }
    /** 根据采样率与时域消费者分配两种主题共用的场景目标。 */
    void resize(QSize value, bool needsReadbackTarget) {
        const int maxTextureDimension = rhi->resourceLimit(QRhi::TextureSizeMax);
#ifdef Q_OS_DARWIN
        const auto nextSize = RhineRender::fitRenderTextureSize(settings.renderSize(value), maxTextureDimension);
        const bool wantMotion =
            settings.temporal() || settings.frameGeneration();
        const bool wantDepthStore = wantMotion;
        if (viewSize == value && size == nextSize && motionTarget == wantMotion) {
            return;
        }
        motionTarget = wantMotion;
        sizedDepthStore = wantDepthStore;
#else
        const auto nextSize =
            RhineRender::fitRenderTextureSize(postProcess->renderSize(value), maxTextureDimension);
        const int nextSamples = postProcess->samples();
        const auto nextMode =
            RhineRender::currentRenderMode(qEnvironmentVariable("RHINE_AA_MODE"), false).aaMode;
        // 只有确实有人读时才挂运动矢量附件。
        //   · 多采样目标本来就没有第二个 draw buffer 可写，维持原来的让路策略；
        //   · 单采样时看配置（AA 模式 + FG 开关）而不是 FSR 运行期可用性，否则能力
        //     探测翻一次就重建整帧目标；重投影探针也要读矢量图，不能一并裁掉。
        const bool wantDepthStore = !discardUnusedDepth ||
                                    RhineRender::depthStoreRequired(postProcess->motionConfigured(),
                                                                    postProcess->temporal(),
                                                                    qEnvironmentVariableIsSet("RHINE_WARP_PROBE"),
                                                                    false);  // MetalFX 只在 Darwin 分支存在
        const bool wantMotion = nextSamples <= 1 &&
                                (postProcess->motionConfigured() ||
                                 qEnvironmentVariableIsSet("RHINE_WARP_PROBE"));
        if (viewSize == value && size == nextSize && sampleCount == nextSamples &&
            sizedAaMode == nextMode && motionTarget == wantMotion && sizedDepthStore == wantDepthStore) {
            return;
        }
        if (motionTarget != wantMotion) {
            // 现场核对用：只在真的切换时打一行，不按帧刷屏。
            qInfo().noquote() << "运动矢量目标:" << (wantMotion ? "分配" : "不分配")
                              << "| AA" << nextMode << "| samples" << nextSamples;
        }
        if (sizedDepthStore != wantDepthStore) {
            qInfo().noquote() << "深度 store:" << (wantDepthStore ? "保留" : "不保留（无消费者）");
        }
        sampleCount = nextSamples;
        sizedAaMode = nextMode;
        motionTarget = wantMotion;
        sizedDepthStore = wantDepthStore;
#endif
#ifdef Q_OS_DARWIN
        metalHistory.reset();
#elif defined(Q_OS_LINUX)
        // 走到这里说明颜色目标真的要重建（尺寸/采样数/AA 模式变了）：上一帧的 VP 与实例矩阵
        // 都对应旧目标，继续拿它们算重投影会在新目标的第一帧里得到完全错误的方向。
        // 早退分支在上面，所以静止画面不会每帧清表。
        previousInstanceMatrices.clear();
        previousInstanceBlocks.clear();
        motionHistoryValid = false;
#endif
        motion.reset();
        viewSize = value;
        size = nextSize;
        invalidateBindings();
        clearPostBindings();
        clearPipelines();
        sized.clear();
        const QRhiTexture::Flags rtFlags = QRhiTexture::RenderTarget;
        depth = create(own(rhi->newTexture(QRhiTexture::D32F, size, sampleCount, rtFlags), true));
        auto attachment =
            create(own(rhi->newTexture(QRhiTexture::RGBA16F, size, sampleCount, rtFlags), true));
        auto resolved = sampleCount > 1 ? texture(size, QRhiTexture::RGBA16F, rtFlags, true) : nullptr;
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
        // 运动矢量只在 wantMotion 时分配：off/fxaa/msaa 或 FG 关闭时少一张 RGBA16F，
        // 也少一遍第二附件的写出带宽。是否带第二个颜色附件由 motionVectors 指针表达：
        // 为空时 makeTarget 走单附件，pipeline() 据此选 surfaceNoMrt 变体（GL 只有一个
        // draw buffer，不能在片元着色器里声明 location=1）。
        compactInstances = compactInstancesAllowed();
        motionVectors = motionTarget
                            ? create(own(rhi->newTexture(QRhiTexture::RGBA16F, size, 1, rtFlags), true))
                            : nullptr;
        color = makeTarget(attachment, depth, resolved, motionVectors, !sizedDepthStore);
#else
        color = makeTarget(attachment, depth, resolved, !sizedDepthStore);
#endif
        target = {};
        if (needsReadbackTarget) {
            // 读回目标固定为窗口尺寸：超采样只放大内部目标，合成通道按目标像素尺寸缩回。
            target = makeTarget(
                texture(value, QRhiTexture::RGBA8, rtFlags | QRhiTexture::UsedAsTransferSource, true));
        }
    }
    QPointF rasterJitter(const QJsonObject &frame) const {
        const auto jitter = frame["jitter"].toArray();
#ifdef Q_OS_DARWIN
        const bool temporal = settings.temporal();
#else
        const bool temporal = postProcess->temporal();
#endif
        return temporal && jitter.size() == 2 ? QPointF(jitter[0].toDouble(), jitter[1].toDouble()) : QPointF();
    }
    /** 从选中壳体的原生矩阵定位光源，并将场景参数复制到本分支的独立常量缓冲区。 */
    Globals globals(QJsonObject f, QPointF jitter) {
        auto projection = matrix(f["projection"].toArray());
        RhineRender::applyJitter(projection, jitter, size);
        const auto drawsForTheme = f["draws"].toArray();
        auto theme = drawsForTheme.isEmpty() ? 0.f : n(drawsForTheme.first().toObject(), "theme");
        QMatrix4x4 emitter;
        bool hasEmitter = false;
        float selectedGlow = f["viewer"].toBool() ? 1.f : 0.f;
        selectedEmission = float(f.value("selectedEmission").toDouble(1.0));
        const auto customEmitter = f["lightEmitter"].toArray();
        if (!f["viewer"].toBool() && customEmitter.size() == 16) {
            emitter = matrix(customEmitter);
            hasEmitter = true;
            selectedGlow = 1.f;
        } else {
            for (const auto &entry : f["draws"].toArray()) {
                const auto draw = entry.toObject();
                // 查看封面页的装配体部件不带"选中"标记，但同样是唱片壳，
                // 只认 musicSelected 会让整页 lightPower 归零、光照全丢。
                if ((draw["name"] == "Frosted_Polymer" || draw["name"] == "Glass_Glass") && !draw["shadowOnly"].toBool() &&
                    (draw["musicSelected"].toBool() || f["viewer"].toBool())) {
                    const auto bytes = matrixBytes(draw);
                    if (bytes.size() >= 64) {
                        memcpy(emitter.data(), bytes.constData(), 64);
                        hasEmitter = true;
                        if (!f["viewer"].toBool()) {
                            selectedGlow = std::clamp(
                                float(draw.value("glassFade").toDouble(draw.value("quality").toDouble())),
                                0.f, 1.f);
                        }
                        break;
                    }
                }
            }
        }
        const float lightPower = hasEmitter && f["opticalLightEnabled"].toBool(true) ? 1.f : 0.f;
        return {matrix(f["view"].toArray()),
                projection,
                {},
                {},
                {},
                {},
                v4(vector(f["eye"])),
                v4(vector(f["fogColor"])),
                {n(f, "fogNear"), n(f, "fogFar"), n(f, "focus"), n(f, "aperture")},
                {float(size.width()), float(size.height()), theme, f["viewer"].toBool() ? 1.f : 0.f},
                {n(f, "near"), n(f, "far"), n(f, "detail"), f["reference"].toBool() ? 1.f : 0.f},
                rhi->clipSpaceCorrMatrix(),
                {rhi->isYUpInFramebuffer() ? 1.f : 0.f, n(f, "songPanelTop"), n(f, "songPanelTransition"),
                 f["mobileHud"].toBool() ? 1.f : 0.f},
                emitter,
                emitter.inverted(),
                // 查看封面页不再叠加原版像素，光照强度无需再压低，否则整页偏暗发平。
                {lightPower, 1.f, 0.62f, lightPower * selectedGlow},
                {1.f, 0.72f, 0.38f, 1.f},
                {normalAtlasRgba8 ? 1.f : 0.f, n(f, "archiveOverview"), 0.f, 0.f}};
    }
    QVector3D dark(QString name) {
        static const QHash<QString, uint32_t> colors = {
            {"Frosted_Polymer", 0x626b70},    {"Ivory_Edges", 0x687277},   {"Optical_Diffuser", 0x192226},
            {"Titanium_Fasteners", 0xb1b9bb}, {"Index_Inlay", 0xc6a36b},   {"Printed_Label", 0x303a3e},
            {"Subsurface_Optics", 0x939e9f},  {"Optical_Edges", 0xbbc3bc}, {"Carbon_Ink", 0xb6bdb8}};
        auto hex = colors.value(name, name.contains("Orange") ? 0xbb8850 : 0x969f9f);
        auto channel = [](uint32_t n) {
            float v = n / 255.f;
            return v <= .04045f ? v / 12.92f : float(pow((v + .055f) / 1.055f, 2.4f));
        };
        return {channel((hex >> 16) & 255), channel((hex >> 8) & 255), channel(hex & 255)};
    }
    Surface surface(QJsonObject d) {
        auto name = d["name"].toString();
        // 诊断用：按绘制序号上色，把每个部件染成互不相同的纯色，用于在截图里认出
        // 某个像素究竟由哪个部件画出。仅在 RHINE_DEBUG_TINT 下生效。
        const bool tint = qEnvironmentVariableIsSet("RHINE_DEBUG_TINT");
        if (tint) {
            const int bits = d["debugIndex"].toInt();
            d["color"] =
                QJsonArray{(bits & 1) ? 1.0 : 0.15, (bits & 2) ? 1.0 : 0.15, (bits & 4) ? 1.0 : 0.15, 1.0};
        }
        bool optical = name.startsWith("Optical_Glass") || name == "Optical_Bridge_Glass";
        const int mesh = d["mesh"].toInt();
        float type = d["discArtwork"].toBool()                           ? 16
                     : name == "Glass_Disc"                                ? 14
                     : name == "Glass_Glass" || name == "Glass_Back" ||
                               name == "Glass_RackGlass"                     ? 15
                     : name.startsWith("Glass_")                           ? 13
                     : isCoverMesh(mesh)                                     ? 6
                     : mesh == -3 || mesh == -4                            ? 8
                     : mesh == -6 || mesh == -7                            ? 7
                     : mesh == ArchiveIndexMesh                            ? 12
                     : mesh == ArchiveHudMesh                              ? 11
                     : mesh == ArchiveSpineMesh                            ? 10
                     : d["label"].toBool()                                 ? 1
                     : name == "Frosted_Polymer" || name == "Optical_Film" ? 3
                     : name == "Ivory_Edges"                               ? 4
                     : name == "Optical_Diffuser"                          ? 5
                     : (name.startsWith("Optical_Film") || name.startsWith("Optical_Glass") ||
                        name == "Optical_Bridge_Glass")
                         ? 9
                     : !d["instanced"].toBool() && !d["floor"].toBool() ? 2
                                                                        : 0;
        if (tint) {
            type = 2;
        }
        const auto base = vector(d["color"]);
        const float overviewFloor = d["floor"].toBool() ? n(d, "archiveOverview") : 0.f;
        // The overview exposes much more of the floor. Its already-themed color keeps labels legible.
        const auto darkColor = dark(name) * (1.f - overviewFloor) + base * overviewFloor;
        const bool rotatedDisc = type == 6 || type == 14 || type == 16;
        const float coverWeight = d.contains("sharpCover") ? float(d["sharpCover"].toDouble())
                                  : d.contains("coverFade") ? float(d["coverFade"].toDouble())
                                                            : 0.f;
        Surface material{v4(base, n(d, "opacity")),
                {n(d, "roughness"), n(d, "metalness"), n(d, "transmission"), n(d, "thickness")},
                {n(d, "ior"), n(d, "attenuationDistance"), name == "Index_Inlay" ? 1.f : 0.f,
                 coverWeight},
                v4(vector(d["attenuation"])),
                {mesh == ArchiveSpineMesh ? (glassSpineMesh >= 0 ? 1.f : 0.f) : n(d, "clearcoat"),
                 n(d, "clearcoatRoughness"),
                 rotatedDisc ? float(std::cos(n(d, "discAngle"))) : (optical ? 1.f : 0.f),
                 rotatedDisc ? float(std::sin(n(d, "discAngle"))) : 0.f},
                {type, n(d, "side"), n(d, "subdued"), d["floor"].toBool() ? 1.f : 0.f},
                v4(darkColor, d["instanced"].toBool() ? 1.f : 0.f),
                {d["musicSelected"].toBool() ? selectedEmission : 0.f, 0, 0, 0}};
        if (type == 15.f) {
            // 玻璃材质复用空闲参数，封面露出由同一唱片的局部盘面几何决定。
            material.physical.setX(glassDiscRadiusSquared);
            material.attenuation = glassDiscPlane;
        }
        return material;
    }
    QList<QJsonObject> musicDraws(QJsonObject f) {
        // Optical_Film 是包在唱片外的一层光学薄膜，详情页与查看封面页靠它出玻璃反射；
        // 之前因为没有折射路径被整层丢弃，画面就少了一层。
        // 只丢弃确实会穿帮的部件；Optical_Edges / Subsurface_Optics / Optical_Film_Edge
        // 是最外那层透明光学包裹，丢掉它们外壳会少一层，必须保留。
        static const QStringList removed = {"Internal_Ceramic", "Amber_Optical_Inlay", "Champagne_Index",
                                            "Printed_Label"};
        const auto currentKey = musicItem["key"].toString();
        const bool hasArtwork = !currentKey.isEmpty() && covers.contains(currentKey) &&
                                coverRevisions.value(currentKey) != 0;
        QList<QJsonObject> result;
        for (auto v : f["draws"].toArray()) {
            auto d = v.toObject();
            const auto name = d["name"].toString();
            if (name.startsWith("Glass_")) {
                const bool selected = d["musicSelected"].toBool();
                const auto cardKey = selected ? currentKey : d["musicKey"].toString();
                const bool cardHasArtwork =
                    (selected || cardKey == currentKey)
                        ? hasArtwork
                        : (!cardKey.isEmpty() && covers.contains(cardKey) &&
                           coverRevisions.value(cardKey) != 0);
                const float coverBlend =
                    cardHasArtwork
                        ? (f["viewer"].toBool()
                               ? 1.f
                               : std::clamp(
                                     float(d.value("glassFade").toDouble(d.value("quality").toDouble())),
                                     0.f, 1.f))
                        : 0.f;
                if (name == "Glass_Glass" || name == "Glass_Back") {
                    d["transparent"] = true;
                    d["depthWrite"] = false;
                    d["side"] = 0;
                    d["sharpCover"] = coverBlend;
                } else if (name == "Glass_Disc") {
                    d["discArtwork"] = coverBlend > 0.001f;
                    d["coverFade"] = coverBlend;
                    if (selected) {
                        d["discAngle"] = f["discAngle"];
                    }
                }
                result << d;
                continue;
            }
            if (removed.contains(name) ||
                (name == "Case_Lettering_Spine" && f.contains("archiveSpines") && !f["viewer"].toBool() &&
                 (!f["archiveSpineFocusedOnly"].toBool() || d["musicSelected"].toBool()))) {
                continue;
            }
            const bool shell =
                name == "Frosted_Polymer" || name == "Ivory_Edges" || name == "Optical_Diffuser";
            if (name == "Titanium_Fasteners") {
                // 金属反射的暗底色也固定烘焙，避免取消实时环境光后螺钉变成白色圆点。
                d["color"] = QJsonArray{0.065, 0.075, 0.08};
            }
            if (name.startsWith("Optical_Film") || name.startsWith("Optical_Glass") ||
                name == "Optical_Bridge_Glass") {
                // 薄膜只留高光与厚度色，本体几乎全透，必须走透明队列并关闭深度写入。
                d["transparent"] = true;
                d["depthWrite"] = false;
                d["side"] = 2;
                d["opacity"] = 0.35;
            }
            if (shell) {
                // 架上壳体使用不透明图集；抬升和归位中的磨砂壳按透明度混合。
                const bool frosted = name == "Frosted_Polymer";
                const bool selectedShell = frosted && d["musicSelected"].toBool();
                double opacity = 1.;
                if (selectedShell) {
                    opacity = detailMode ? .20 : .62;
                    if (f["viewer"].toBool()) {
                        opacity = .14;
                    }
                }
                opacity = d.value("rhineShellOpacity").toDouble(opacity);
                d["transmission"] = 0;
                // 背景三只壳体都是闭合实体，背面永远不可见：单面剔除省掉约一半三角形。
                // 选中卡片保留双面，透明 Frosted 壳与装配体部件仍需看到内侧。
                d["side"] = d["instanced"].toBool() ? 0 : 2;
                d["transparent"] = opacity < 1.;
                d["depthWrite"] = opacity >= 1.;
                d["opacity"] = opacity;
            }
            // C02：debugIndex 只有 RHINE_DEBUG_TINT 的诊断着色会读。默认不写，未改动的 draw
            // 就能与输入共享同一份 QJsonObject，不必为了一个诊断字段每帧深拷贝。
            if (qEnvironmentVariableIsSet("RHINE_DEBUG_TINT")) {
                d["debugIndex"] = int(result.size());
            }
            result << d;
            // 密集背景采用透光档案壳，不在每个占位实例中塞入不透明的白色盘体。
            if (name != "Frosted_Polymer" || d["shadowOnly"].toBool() || d["instanced"].toBool()) {
                continue;
            }
            auto part = d;
            part.remove("sharpCover");
            part["color"] = QJsonArray{1, 1, 1};
            part["roughness"] = .36;
            part["metalness"] = 0;
            part["transmission"] = 0;
            part["thickness"] = 0;
            part["opacity"] = 1;
            part["clearcoat"] = .12;
            part["clearcoatRoughness"] = .25;
            part["transparent"] = false;
            part["depthWrite"] = true;
            part["order"] = 0;
            part["side"] = 2;
            part["castShadow"] = false;
            part["discAngle"] = d["musicSelected"].toBool() ? f["discAngle"].toDouble() : 0;
            part["name"] = "Music_Disc_Print";
            part["mesh"] = -2;
            result << part;
            part["name"] = "Music_Disc_Silver";
            part["mesh"] = -3;
            part["color"] = QJsonArray{.68, .72, .74};
            part["metalness"] = .82;
            part["roughness"] = .22;
            result << part;
            part["name"] = "Music_Disc_Hub";
            part["mesh"] = -4;
            part["color"] = QJsonArray{.96, .97, .96};
            part["metalness"] = 0;
            part["transmission"] = .65;
            part["thickness"] = .02;
            part["roughness"] = .13;
            part["depthWrite"] = false;
            result << part;
            part["name"] = "Music_Case_Marks";
            part["mesh"] = -5;
            part["transmission"] = 0;
            part["transparent"] = true;
            part["label"] = true;
            part["order"] = 50;
            result << part;
        }
        return result;
    }
    void retire(QRhiResource *texture) {
        if (!texture) {
            return;
        }
        auto it =
            std::find_if(resources.begin(), resources.end(), [&](auto &v) { return v.get() == texture; });
        if (it != resources.end()) {
            it->release()->deleteLater();
            resources.erase(it);
        }
    }
    /**
     * E02：pipeline／布局是 `own(..., resize=true)` 建出来的，归 sized 持有。
     * 只清哈希等于把对象留在 sized 里，直到下次 resize 才一起销毁——arena 换 buffer
     * 这类"每滚一轮可能发生一次"的路径上，这就是纯增长。这里把它们从 sized 摘出来
     * 交给 Qt 延迟释放（不 deviceWaitIdle，不影响正在提交的帧）。
     */
    void retireSized(QRhiResource *resource) {
        if (!resource) {
            return;
        }
        auto it =
            std::find_if(sized.begin(), sized.end(), [&](auto &v) { return v.get() == resource; });
        if (it != sized.end()) {
            it->release()->deleteLater();
            sized.erase(it);
        }
    }
    /// 布局 SRB 里写死了 arena buffer 指针，pipeline 又绑着布局：两者必须成对回收。
    void clearPipelines() {
        for (auto *pipeline : std::as_const(pipelines)) {
            retireSized(pipeline);
        }
        pipelines.clear();
        for (auto *layout : std::as_const(pipelineLayouts)) {
            retireSized(layout);
        }
        pipelineLayouts.clear();
        if (pipelinesLive > 0) {
            pipelinesLive = 0;
        }
        if (layoutsLive > 0) {
            layoutsLive = 0;
        }
    }
    /**
     * RHINE_TEXTURE_UPLOAD_BUDGET_MB：每帧封面 mip 上传字节上限，默认 8 MiB，0 = 不限。
     * 只认整数兆字节；非数字/未设置都退回默认值，免得一个笔误把上传彻底关死。
     */
    static qint64 readUploadBudget() {
        bool ok = false;
        const int megabytes = qEnvironmentVariableIntValue("RHINE_TEXTURE_UPLOAD_BUDGET_MB", &ok);
        return ok ? qMax(0, megabytes) * qint64(1024 * 1024) : qint64(8) * 1024 * 1024;
    }
    /**
     * 把某个 key 的封面切到 coverTextures 里已经就绪的那张。
     * 旧纹理只在这个 key 是最后一个引用者时才退休：同专辑多曲、以及所有无封面曲目
     * （cacheKey 恒为 0）共享同一张纹理，提前退休会让别人的 SRB 指向已释放对象。
     */
    void bindCoverTexture(const QString &key, qint64 revision) {
        const auto previousRevision = coverRevisions.value(key);
        const auto previous = covers.value(key);
        const auto next = coverTextures.value(revision);
        covers[key] = next;
        coverRevisions[key] = revision;
        coverWanted.remove(key);
        // B04：焦点稳定（准入）到封面真正换绑的帧差。样本窗口很小，只用于探针。
        if (const auto admittedAt = admittedFrame.constFind(key); admittedAt != admittedFrame.constEnd()) {
            rebindLatency.append(frameIndex - *admittedAt);
            while (rebindLatency.size() > COVER_LATENCY_SAMPLES) {
                rebindLatency.removeFirst();
            }
            admittedFrame.erase(admittedAt);
        }
        if (previous && previous != next) {
            retireCoverRevision(key, previousRevision, previous);
        }
    }
    /** 某 key 不再使用这张封面纹理：仍有别的 key 指向它时只解绑引用，不退休对象。 */
    void retireCoverRevision(const QString &key, qint64 revision, QRhiTexture *texture) {
        if (!texture) {
            return;
        }
        for (auto it = covers.cbegin(); it != covers.cend(); ++it) {
            if (it.key() != key && it.value() == texture) {
                return;
            }
        }
        invalidateBindings(texture);
        if (coverTextures.value(revision) == texture) {
            coverTextures.remove(revision);
        }
        retire(texture);
    }
    /** 同步路径（工作线程化之前的原样实现）：合成、逐层生成 mip、上传、换绑，一帧内完成。 */
    void uploadCoverSync(const QString &key, const QImage &image) {
        const qint64 coverRevision = image.cacheKey();
        // 高分辨率封面直接进入贴图
        const auto coverSize = image.isNull() ? 512 : std::clamp(image.width(), 512, 1024);
        QImage pixels(coverSize, coverSize, QImage::Format_RGBA8888_Premultiplied);
        pixels.fill(QColor::fromRgbF(.36, .45, .45));
        QPainter painter(&pixels);
        painter.setRenderHints(QPainter::Antialiasing | QPainter::SmoothPixmapTransform);
        if (!image.isNull()) {
            const auto dimensions =
                image.size().scaled(coverSize, coverSize, Qt::KeepAspectRatioByExpanding);
            painter.drawImage(QRectF((coverSize - dimensions.width()) / 2.,
                                     (coverSize - dimensions.height()) / 2., dimensions.width(),
                                     dimensions.height()),
                              image);
        } else {
            painter.setPen(QPen(QColor::fromRgbF(.7, .72, .64), 2));
            painter.drawEllipse(QRectF(52, 52, 408, 408));
            glyphs->text(painter, "RHINE LAB", 156, 370, 28, "demibold", 1, QColor(215, 220, 204));
        }
        painter.end();
        const auto cover = texture(pixels.size(), QRhiTexture::RGBA8, QRhiTexture::MipMapped);
        uploadMipped(cover, pixels);
        coverTextures[coverRevision] = cover;
        ++coverUploads;
        ++texturesCreated;
        uploadedBytes += qint64(coverSize) * coverSize * 4 * 4 / 3;  // 含 mip 链
        bindCoverTexture(key, coverRevision);
    }
    /**
     * 发起一次封面预处理。同一 cacheKey 由 coverPrep 去重，调用方已保证不会重入。
     * Busy 表示"在算的太多，这一帧先不发"，下一帧还会再试；Unavailable 才是真的没法
     * 异步（线程池拒绝），调用方必须退回同步路径。
     */
    PrepStart startCoverPrep(const QString &key, const QImage &image, int coverSize, qint64 revision) {
        const auto ticket = coverBudget.acquire(coverSerial + 1);
        if (!ticket.acquired) {
            return PrepStart::Busy;
        }
        const CoverPrepRequest request{ticket.serial, key, frameIndex};
        auto task = new CoverPrepareTask(mailbox, image, coverSize, revision, request.serial, key,
                                         request.frame);
        // 用 tryStart 而不是 start：线程池正在析构时必须能看出来，否则封面会静默消失。
        if (!QThreadPool::globalInstance()->tryStart(task)) {
            // 失败时 Qt 对 runnable 的所有权在不同版本里不一致（有的版本会替调用方删），
            // 这里不 delete：最坏是关停瞬间漏一个 QRunnable，换的是绝不重复释放。
            coverBudget.release(ticket.serial);
            coverAsyncDisabled = true;
            qWarning("封面预处理线程池不可用，封面回退同步路径");
            return PrepStart::Unavailable;
        }
        coverSerial = ticket.serial;
        coverPrep.insert(revision, request);
        return PrepStart::Started;
    }
    /** 把整条 mip 链一次性传给 GPU：任何一层缺席都会让后端判纹理不完整、采样成黑。 */
    QRhiTexture *uploadCoverTexture(const CoverPrepareResult &result) {
        auto cover =
            texture(QSize(result.baseSize, result.baseSize), QRhiTexture::RGBA8, QRhiTexture::MipMapped);
        QVector<QRhiTextureUploadEntry> entries;
        entries.reserve(result.levelBytes.size());
        qsizetype offset = 0;
        for (int level = 0; level < result.levelBytes.size(); ++level) {
            const auto byteCount = result.levelBytes.at(level);
            entries.append(QRhiTextureUploadEntry(
                0, level, QRhiTextureSubresourceUploadDescription(result.pixels.mid(offset, byteCount))));
            offset += byteCount;
        }
        QRhiTextureUploadDescription description;
        description.setEntries(entries.cbegin(), entries.cend());
        updates->uploadTexture(cover, description);
        return cover;
    }
    /**
     * 按每帧字节预算上传已就绪的封面。预算 0 表示不限。
     * 队首那条即使单张就超预算也放行（前提是本帧还没传过别的），否则小预算配大封面会
     * 永久饿死：它永远轮不到，又永远排在最前面。
     */
    void uploadPendingCovers() {
        while (!uploadQueue.isEmpty()) {
            const auto &head = uploadQueue.head();
            if (uploadBudget > 0 && uploadedThisFrame > 0 &&
                uploadedThisFrame + head.bytes > uploadBudget) {
                break;  // 剩下的留给后续帧，成品留在队列里不丢
            }
            auto result = uploadQueue.dequeue();
            // 排队期间可能已经切歌/淘汰：成品代表"算完那一刻"的意图，不一定是"现在"的。
            // 没人再要就别建纹理，否则会留下一张 textureOrder 永远选不到、也就永远不淘汰的
            // 孤儿纹理（textureOrder 里根本没有这个 key）。
            if (coverTextures.contains(result.revision) ||
                !RhineRender::coverRevisionWanted(coverWanted, result.revision)) {
                ++droppedStale;
                continue;
            }
            const auto cost = result.bytes;
            const auto cover = uploadCoverTexture(result);
            coverTextures[result.revision] = cover;
            ++coverUploads;
            ++texturesCreated;
            uploadedBytes += result.bytes;
            // 同一个 revision 可能同时被多首同专辑曲目等着，一次全部换绑。
            for (const auto &key : coverWanted.keys()) {
                if (coverWanted.value(key) == result.revision) {
                    bindCoverTexture(key, result.revision);
                }
            }
            // 首次可见延迟：请求帧 → 真正成为该 key 封面的帧。
            firstVisibleFrames.append(frameIndex - result.requestFrame);
            while (firstVisibleFrames.size() > COVER_LATENCY_SAMPLES) {
                firstVisibleFrames.removeFirst();
            }
            uploadedThisFrame += cost;
            if (uploadBudget > 0 && uploadedThisFrame >= uploadBudget) {
                break;
            }
        }
        if (!uploadQueue.isEmpty()) {
            ++deferredFrames;
        }
    }
    /**
     * 每帧一次：工作线程回来的成品先判过期，再入队，最后按预算上传。
     * 只在这里创建 QRhi 纹理，工作线程永远不碰 GPU 对象。
     */
    void drainCoverPrep() {
        // 预算按帧重置：这是"每帧最多传多少"的上限，不是全局总量。
        uploadedThisFrame = 0;
        coverRetryPending = false;
        QQueue<CoverPrepareResult> incoming;
        {
            QMutexLocker lock(&mailbox->mutex);
            incoming.swap(mailbox->queue);
        }
        for (auto &result : incoming) {
            // 账本先结清：每个在途请求恰好收一条结果，取消过的也要结清，否则名额
            // 会因为"逻辑取消"永久泄漏（或反过来被反复归还，把上限顶高）。
            coverBudget.release(result.serial);
            // 过期判定看三件事：请求代号还是不是当前那一个（切歌/淘汰会作废代号）、
            // 是否还有 key 想要这个 revision、以及是不是已经有别的路径把它做出来了。
            const auto request = coverPrep.value(result.revision);
            const bool current = request.serial != 0 && request.serial == result.serial;
            if (current) {
                // 每个在途请求恰好收一条结果，收到就注销。放在判活之前：既不注销会被
                // coverWorkPending() 当成"还在路上"而永久请求新帧，也不给重发留机会。
                coverPrep.remove(result.revision);
            }
            if (!RhineRender::shouldAcceptPreparedCover(current, coverTextures.contains(result.revision),
                                                        coverWanted, result.revision)) {
                ++droppedStale;
                continue;  // 整块 QByteArray 随 result 析构一起释放
            }
            if (!result.valid()) {
                // 工作线程失败（内存不足 / 缩放产出空图）：记下这个 revision 改走同步，
                // 封面不能静默消失，更不能让空纹理顶上去。
                coverSyncFallback.insert(result.revision);
                coverRetryPending = true;
                // 撤掉"想要"登记，下一帧 updateMusic 才会重新进入派发、走到同步兜底。
                // 留着的话它会把这次失败当成"仍在处理中"，封面就永远停在占位图。
                for (auto it = coverWanted.begin(); it != coverWanted.end();) {
                    if (it.value() == result.revision) {
                        it = coverWanted.erase(it);
                    } else {
                        ++it;
                    }
                }
                qWarning("封面预处理失败（revision=%lld），改走同步路径",
                         static_cast<long long>(result.revision));
                continue;
            }
            ++prepCompleted;
            uploadQueue.enqueue(std::move(result));
        }
        while (uploadQueue.size() > COVER_UPLOAD_QUEUE_LIMIT) {
            uploadQueue.dequeue();
            ++droppedQueue;
        }
        uploadPendingCovers();
        reportCoverProbe();
    }
    /** 还有预处理在路上、或成品没传完：需要再要一帧，否则结果会一直躺在队列里。 */
    bool coverWorkPending() const { return !uploadQueue.isEmpty() || coverBudget.inflight() > 0; }
    bool coverUploadPending() const {
        return !uploadQueue.isEmpty() || coverRetryPending;
    }
    void setCoverCompletionReceiver(Engine *engine) {
        QMutexLocker lock(&mailbox->mutex);
        mailbox->completionReceiver = engine;
    }
    /** RHINE_TEXTURE_PROBE=1 时每 120 帧一行；字段名固定，方便直接 grep/喂脚本。 */
    void reportCoverProbe() {
        if (!coverProbe || (++probeFrames % 120) != 0) {
            return;
        }
        int total = 0, worst = 0;
        for (const int value : firstVisibleFrames) {
            total += value;
            worst = qMax(worst, value);
        }
        const auto average =
            firstVisibleFrames.isEmpty() ? 0. : double(total) / firstVisibleFrames.size();
        int rebindTotal = 0, rebindWorst = 0;
        for (const int value : rebindLatency) {
            rebindTotal += value;
            rebindWorst = qMax(rebindWorst, value);
        }
        const auto rebindAverage =
            rebindLatency.isEmpty() ? 0. : double(rebindTotal) / rebindLatency.size();
        qInfo().noquote() << "纹理探针: prepAsync"
                          << QStringLiteral("%1/%2").arg(prepCompleted).arg(coverPrep.size())
                          << "| uploaded" << uploadedThisFrame << "字节 | deferred"
                          << QStringLiteral("%1 条 / 顺延 %2 帧").arg(uploadQueue.size()).arg(deferredFrames)
                          << "| dropped" << (droppedStale + droppedQueue)
                          << QStringLiteral("(过期 %1 / 队列 %2)").arg(droppedStale).arg(droppedQueue)
                          << "| firstVisibleFrames"
                          << QStringLiteral("平均 %1 最大 %2 样本 %3")
                                 .arg(average, 0, 'f', 2)
                                 .arg(worst)
                                 .arg(firstVisibleFrames.size())
                          << "| budget"
                          << (uploadBudget > 0 ? QStringLiteral("%1 字节").arg(uploadBudget)
                                               : QStringLiteral("不限"))
                          << "| 同步兜底" << (coverAsyncDisabled ? "开" : "关")
                          << "| 准入"
                          << QStringLiteral("%1/%2（未准入跳过 %3）")
                                 .arg(admittedKeysThisFrame)
                                 .arg(admittedKeysThisFrame + gatedKeysThisFrame)
                                 .arg(gatedUpdates)
                          << "| 取消" << cancelledDemands << "| 在途峰值" << coverBudget.peak()
                          << "| 纹理" << texturesCreated << QStringLiteral("/ %1 MiB")
                                                    .arg(double(uploadedBytes) / 1048576., 0, 'f', 2)
                          << "| 标签" << labelGenerations
                          << QStringLiteral("(%1 ms)").arg(double(labelNanos) / 1e6, 0, 'f', 2)
                          << "| labelCacheHits" << labelCacheHits << "labelFallbacks" << labelFallbacks
                          << "| archiveSpineWorkerUploads" << archiveSpineWorkerUploads
                          << "archiveHudWorkerUploads" << archiveHudWorkerUploads
                          << "| 换绑"
                          << QStringLiteral("%1 帧/最大 %2 样本 %3")
                                 .arg(rebindAverage, 0, 'f', 2)
                                 .arg(rebindWorst)
                                 .arg(rebindLatency.size());
        deferredFrames = 0;
        // 新字段按窗口清零；prepCompleted/dropped/在途峰值保持累计，便于对照总量。
        texturesCreated = uploadedBytes = cancelledDemands = gatedUpdates = 0;
        labelGenerations = labelCacheHits = labelFallbacks = 0;
        archiveSpineWorkerUploads = archiveHudWorkerUploads = 0;
        labelNanos = 0;
    }
    /**
     * B03：撤掉已经没有任何候选 key 想要（也不在当前场景里）的封面需求。
     * 只清意图、不动已上传纹理：热缓存要继续复用，等 LRU 自然退休。
     */
    void pruneCoverDemands() {
        for (auto it = coverWanted.begin(); it != coverWanted.end();) {
            if (!activeTextureKeys.contains(it.key())) {
                it = coverWanted.erase(it);
                ++cancelledDemands;
            } else {
                ++it;
            }
        }
        for (auto it = admittedFrame.begin(); it != admittedFrame.end();) {
            if (!activeTextureKeys.contains(it.key())) {
                it = admittedFrame.erase(it);
            } else {
                ++it;
            }
        }
    }
    /**
     * 作废某 key 名下的在途预处理：结果回来时判不过请求代号，直接丢弃。
     * 只在"这张图已经没人要"时调用——还被别的 key 要着的 revision 必须留着。
     */
    void discardCoverPrepFor(const QString &key) {
        for (auto it = coverPrep.begin(); it != coverPrep.end();) {
            if (it.value().key == key && !RhineRender::coverRevisionWanted(coverWanted, it.key())) {
                // 逻辑取消：只撤请求记录，不归还并发名额——任务可能还在线程池里跑，
                // 名额要等 drainCoverPrep 收到它的结果才结清。
                coverBudget.cancel(it.value().serial);
                ++cancelledDemands;
                it = coverPrep.erase(it);
            } else {
                ++it;
            }
        }
    }
    void releaseCover(const QString &key) {
        const auto revision = coverRevisions.take(key);
        const auto previous = covers.take(key);
        // 这个 key 不再需要自己的封面了：连带撤掉"想要"登记和在途请求。
        // 否则迟到的结果会新建一张无人引用、又永远不会被淘汰的纹理（textureOrder 里
        // 已经没有这个 key，淘汰循环永远选不到它）。
        coverWanted.remove(key);
        discardCoverPrepFor(key);
        // 同专辑曲目及无封面的曲目共享纹理，最后一个引用退出后才退休 GPU 对象。
        if (!previous) {
            return;
        }
        retireCoverRevision(key, revision, previous);
    }
    void prefetchLabels(const QJsonObject &item, const QList<QJsonObject> &neighbors) {
        if (glassAtlas || (labelDemands.isEmpty() && item == lastLabelItem && neighbors == lastLabelNeighbors)) {
            return;
        }
        lastLabelItem = item;
        lastLabelNeighbors = neighbors;
        QList<QJsonObject> pending;
        const auto request = [&](const QJsonObject &candidate) {
            const auto key = candidate["key"].toString();
            if (!key.isEmpty() && labelRevisions.value(key) != DiscLabelCache::revision(candidate)) {
                pending.append(candidate);
            }
        };
        request(item);
        for (const auto &visible : std::as_const(labelDemands)) {
            request(visible);
        }
        for (const auto &neighbor : neighbors) {
            request(neighbor);
        }
        if (!labelCache && !pending.isEmpty()) {
            labelCache = std::make_unique<DiscLabelCache>(*glyphs);
        }
        if (labelCache) {
            labelCache->prefetch(pending);
        }
    }

    void updateLabel(const QString &key, const QJsonObject &item) {
        const auto revision = DiscLabelCache::revision(item);
        if (labelRevisions.value(key) == revision) {
            return;
        }
        if (!referenceRender && labelUploadedThisFrame) {
            labelDemands.append(item);
            return;
        }
        auto levels = labelCache ? labelCache->lookup(revision) : QList<QImage>{};
        if (levels.isEmpty() && !referenceRender) {
            labelDemands.append(item);
            return;
        }
        QElapsedTimer timer;
        timer.start();
        if (levels.isEmpty()) {
            ++labelFallbacks;
            levels = DiscLabelCache::buildMips(*glyphs, item);
        } else {
            ++labelCacheHits;
        }
        if (const auto previous = labels.take(key)) {
            invalidateBindings(previous);
            retire(previous);
        }
        if (levels.isEmpty()) {
            labelRevisions.remove(key);
            return;
        }
        auto *target = texture(levels.constFirst().size(), QRhiTexture::RGBA8, QRhiTexture::MipMapped);
        QList<QRhiTextureUploadEntry> entries;
        entries.reserve(levels.size());
        for (int i = 0; i < levels.size(); ++i) {
            entries.append(QRhiTextureUploadEntry(0, i, QRhiTextureSubresourceUploadDescription(levels.at(i))));
        }
        QRhiTextureUploadDescription description;
        description.setEntries(entries.cbegin(), entries.cend());
        updates->uploadTexture(target, description);
        labels.insert(key, target);
        labelRevisions.insert(key, revision);
        labelUploadedThisFrame = true;
        ++labelGenerations;
        labelNanos += timer.nsecsElapsed();
    }

    void updateMusic(const QJsonObject &value, QImage image, bool admitted) {
        // 空条目不占纹理槽：启动阶段或选中项清空时，key 为空，如果照旧登记，会白占一条
        // 标签纹理与 LRU 名额（而且永远不会再被用到）。这种情况只更新条目本身。
        const auto key = value["key"].toString();
        const bool hasKey = !key.isEmpty();
        const qint64 coverRevision = image.cacheKey();
        musicItem = value;
        if (hasKey) {
            textureOrder.removeAll(key);
            textureOrder << key;
        }
        // 单帧离屏参考渲染必须当帧出图，是唯一可以绕过准入的门槛例外。
        const bool allowResources = admitted || referenceRender;
        if (!allowResources) {
            ++gatedUpdates;
        }
        if (hasKey && admitted && !referenceRender && !covers.contains(key)
            && !admittedFrame.contains(key)) {
            // 从准入这一刻开始等封面换绑，用于探针统计"焦点稳定→画面到位"的帧数。
            admittedFrame.insert(key, frameIndex);
        }
        // 登记的意图已经不是当前这张图了：撤销意图并作废在途请求，否则迟到的结果会把
        // 已经切走的封面又贴回来。有图才判（默认值取当前 revision，没登记时本分支不触发）；
        // 空图沿用原语义——一旦该 key 有了封面，后续空图不再改写它。
        if (hasKey && !image.isNull() && coverWanted.value(key, coverRevision) != coverRevision) {
            coverWanted.remove(key);
            discardCoverPrepFor(key);
        }
        const bool coverChanging =
            !covers.contains(key) || (!image.isNull() && coverRevisions.value(key) != coverRevision);
        // 已经为这个 revision 登记过意图（在途/排队/等预算）就什么都不做。
        // 若每帧重新发起，上一张结果会被判成过期并被丢掉，封面永远上不了屏。
        if (hasKey && (!glassAtlas || !image.isNull()) && coverChanging && allowResources
            && coverWanted.value(key, qint64(-1)) != coverRevision) {
            // 先登记"这个 key 想要哪个 revision"：异步结果回来时靠它判断还有人要不要，
            // 也是整条链唯一一处声明意图的地方。旧封面此刻不退休——换绑时由
            // bindCoverTexture 一并处理，这样等待期间画面仍是上一张封面而不是占位灰块。
            coverWanted[key] = coverRevision;
            if (coverTextures.contains(coverRevision)) {
                // 同专辑别的曲目（或无封面共享的 revision 0）已经做好了，直接复用，不重算。
                bindCoverTexture(key, coverRevision);
            } else if (!coverPrep.contains(coverRevision)) {
                // 同一 cacheKey 只发起一次预处理：切走又切回来时请求还挂着，等它就是。
                const auto coverSize = image.isNull() ? 512 : std::clamp(image.width(), 512, 1024);
                // 三种情况必须走同步：无封面占位要用 Glyphs（共享的 GPU 字形图集，跨线程会
                // 竞态）；离屏参考渲染只跑一帧，等不到异步结果；线程池已拒绝过任务或这个
                // revision 预处理失败过。同步路径的产出与异步完全一致，只是当帧完成。
                const bool synchronous = image.isNull() || referenceRender || coverAsyncDisabled ||
                                         coverSyncFallback.contains(coverRevision);
                const auto started = synchronous ? PrepStart::Unavailable
                                                 : startCoverPrep(key, image, coverSize, coverRevision);
                if (started == PrepStart::Busy) {
                    // 在算的太多，这一帧先不让它排队：撤销登记，下一帧再试。
                    // 这是软的拥塞信号，绝不能当成"异步不可用"而退回同步路径。
                    coverWanted.remove(key);
                } else if (started == PrepStart::Unavailable) {
                    uploadCoverSync(key, image);  // 同步兜底，当帧完成
                }
                // Started：本帧什么都不做，继续显示上一张可用封面；材质侧若拿不到这个 key
                // 会自动回落 placeholderCover，绝不出现"只有基层、缺 mip"的半成品纹理。
            }
        }
        labelTexture = labels.value(key);
        coverTexture = covers.value(key);
        // 按实际 RGBA8 像素占用限制缓存；仍在动画中的纹理只在归位后参与淘汰。
        while (textureOrder.size() > 32 || musicTextureBytes() > MUSIC_TEXTURE_BUDGET_BYTES) {
            const auto candidate =
                std::find_if(textureOrder.begin(), textureOrder.end(),
                             [&](const auto &key) { return !activeTextureKeys.contains(key); });
            if (candidate == textureOrder.end()) {
                break;
            }
            const auto old = *candidate;
            textureOrder.erase(candidate);
            if (const auto label = labels.value(old)) {
                invalidateBindings(label);
            }
            retire(labels.take(old));
            releaseCover(old);
            labelRevisions.remove(old);
            admittedFrame.remove(old);
        }
    }
    qint64 musicTextureBytes() const {
        // 与主渲染路径一致：mip 链使实际占用为基层的一又三分之一。
        const auto bytes = [](QRhiTexture *texture) {
            const auto dimensions = texture->pixelSize();
            return qint64(dimensions.width()) * dimensions.height() * 4 * 4 / 3;
        };
        qint64 total = 0;
        for (const auto texture : labels) {
            total += bytes(texture);
        }
        for (const auto texture : coverTextures) {
            total += bytes(texture);
        }
        return total;
    }
    /** E01：本轮实验的实际生效配置（请求值 vs 生效值 + 回退原因）。 */
    RhineRender::VulkanResourceConfig vulkanConfig() const {
        RhineRender::VulkanResourceConfig config;
        config.arenaRequested = uniformArenaRequested;
        config.arenaEffective = uniformArena && materialArena.buffer;
        config.directWriteRequested = directWriteRequested;
        config.directWriteEffective = directWrite && materialArenaMap != nullptr;
        config.poolRequested = instancePoolRequested;
        config.poolEffective = instancePoolEnabled && instancePool.buffer;
        config.discardDepthRequested = discardUnusedDepthRequested;
        config.discardDepthEffective = discardUnusedDepth && !sizedDepthStore;
        config.layoutOnlyRequested = layoutOnlyPipelines;
        config.layoutOnlyEffective = layoutOnlyPipelines && surfaceLayoutValid;
        config.compactInstanceRequested = compactInstanceRequested;
        config.compactInstanceEffective = compactInstances;
        config.arenaFallback = arenaFallback;
        config.directWriteFallback = directWriteFallback;
        config.poolFallback = poolFallback;
        config.aaMode = RhineRender::currentRenderMode(qEnvironmentVariable("RHINE_AA_MODE"), false).aaMode;
        config.host = qEnvironmentVariableIsSet("RHINE_FG_LAYER") ? QStringLiteral("FG 覆盖层")
                                                                  : QStringLiteral("QQuickRhiItem");
#ifndef Q_OS_DARWIN
        config.motionConfigured = postProcess ? postProcess->motionConfigured() : false;
#else
        // Metal 路径没有 ScenePostProcess，运动矢量由 MetalFX 自行管理。
        config.motionConfigured = false;
#endif
        config.motionTarget = motionTarget;
        config.samples = sampleCount;
        return config;
    }
    /** D01：稳态存量。遍历现存的 buffer 容器而不是靠"创建减回收"推算——回收路径有好几条，
     *  漏算一条就会把容量永久记高。 */
    /**
     * 诊断用内存快照：只统计「按 key 增长」的容器，配合 RHINE_MEMORY_PROBE 观察哪一项
     * 随翻动持续上涨。纹理字节只算标签与封面，与 musicTextureBytes() 同一口径。
     */
    RhineRender::MemorySample memorySample() const {
        RhineRender::MemorySample sample;
        sample.rssBytes = RhineRender::residentBytes();
        sample.heapBytes = RhineRender::heapInUseBytes();
        sample.labels = int(labels.size());
        sample.covers = int(covers.size());
        sample.coverTextures = int(coverTextures.size());
        sample.textureBytes = musicTextureBytes();
        sample.materials = int(materials.size());
        sample.staticInstances = int(instances.size());
        sample.batchInstances = int(batchInstances.size());
        sample.shaderResourceBindings = int(pipelineLayouts.size()) + int(postBindings.size());
        sample.liveResources = int(resources.size());
        sample.liveSized = int(sized.size());
        sample.liveTransient = int(transient.size());
        const auto &engineCounters = RhineRender::engineMemoryCounters();
        sample.engineMusicTextures = engineCounters.musicTextures.load(std::memory_order_relaxed);
        sample.engineCoverBytes = engineCounters.coverBytes.load(std::memory_order_relaxed);
        for (const auto &state : materials) {
            if (state.bindings) {
                ++sample.shaderResourceBindings;
            }
        }
        return sample;
    }

    RhineRender::VulkanResourceLive vulkanLive() const {
        RhineRender::VulkanResourceLive live;
        auto add = [&](const BufferState &state) {
            if (!state.buffer) {
                return;
            }
            ++live.dynamicBuffers;
            live.capacityBytes += quint64(state.buffer->size());
            live.usedBytes += quint64(state.bytes.size());
        };
        for (const auto &state : materials) {
            add(state.uniform);
        }
        for (const auto &state : instances) {
            add(state);
        }
        for (const auto &state : batchInstances) {
            add(state);
        }
        if (instancePool.buffer) {
            ++live.dynamicBuffers;
            live.capacityBytes += instancePool.capacity;
            live.usedBytes += instancePool.cursor;
        }
        if (globalBuffer) {
            ++live.dynamicBuffers;
            live.capacityBytes += quint64(globalBuffer->size());
            live.usedBytes += sizeof(Globals);
        }
        if (materialArena.buffer) {
            ++live.dynamicBuffers;
            live.capacityBytes += quint64(materialArena.capacity);
            live.usedBytes += quint64(materialArena.used) * quint64(materialArena.stride);
        }
        quint64 srb = pipelineLayouts.size() + postBindings.size();
        for (const auto &byCover : materialBindings) {
            srb += quint64(byCover.size());
        }
        for (const auto &state : materials) {
            if (state.bindings) {
                ++srb;
            }
        }
        live.shaderResourceBindings = srb;
        live.arenaSlots = quint64(materialArena.offsets.size());
        live.arenaHistoricSlots = quint64(materialArena.used);
        live.arenaCapacitySlots =
            materialArena.stride ? quint64(materialArena.capacity / materialArena.stride) : 0;
        live.poolCapacityBytes = instancePool.capacity;
        live.poolMirror = quint64(instancePool.mirror.size());
        live.pipelines = pipelinesLive;
        live.pipelineLayouts = layoutsLive;
        return live;
    }
    QRhiShaderResourceBindings *bindings(std::vector<QRhiShaderResourceBinding> list,
                                         bool temporary = false) {
        ++bindingCreations;
        auto b = own(rhi->newShaderResourceBindings(), false, temporary);
        b->setBindings(list.begin(), list.end());
        return create(b);
    }
    QRhiGraphicsPipeline *pipeline(QString kind, QRhiShaderResourceBindings *srb,
                                   QRhiRenderPassDescriptor *rp, bool back = false, bool doubleSided = false,
                                   bool depthWrite = true, bool blend = false, bool depthTest = true) {
        const bool geo = kind == "surface";
        // E05a：紧凑实例是另一条顶点接口，必须与普通管线分开缓存，否则会拿到旧布局的管线。
        const bool compact = geo && compactInstances;
        auto key = kind + QString("/%1/%2/%3/%4/%5/%6/%7")
                              .arg(quintptr(rp))
                              .arg(back)
                              .arg(doubleSided)
                              .arg(depthWrite)
                              .arg(blend)
                              .arg(compact)
                              .arg(depthTest);
        if (pipelines.contains(key)) {
            return pipelines[key];
        }
        auto p = own(rhi->newGraphicsPipeline(), true);
        ++pipelinesLive;
        const bool glassShader = glassAtlas != nullptr && (geo || kind == "finalFragment");
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
        // OpenGL 后端：场景目标只有一个 draw buffer，片元着色器不能声明 location=1 的第二个输出，
        // 否则驱动会丢弃整块 fragment 结果（实测 3D 层全黑）。Vulkan 走 MRT 单趟。
        const bool surfaceMrt = geo && motionVectors != nullptr &&
                                rhi->backend() != QRhi::OpenGLES2;
        const QString fragmentName =
            (geo && !surfaceMrt) ? QStringLiteral("surfaceNoMrt") : kind;
#endif
        p->setShaderStages({{QRhiShaderStage::Vertex,
                             shader(geo ? "geometry.vert" : "quad.vert", compact, geo && glassShader)},
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
                            {QRhiShaderStage::Fragment, shader(fragmentName + ".frag", compact, glassShader)}});
#else
                            {QRhiShaderStage::Fragment, shader(kind + ".frag", false, glassShader)}});
#endif
        if (geo) {
            QRhiVertexInputLayout layout;
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
            // stride 是 quint32，三目表达式里写 int 会被 Clang 的 -Wc++11-narrowing 当错误（GCC 只警告）。
            layout.setBindings({{32}, {compact ? 80u : 144u, QRhiVertexInputBinding::PerInstance}});
#else
            layout.setBindings({{32}, {80, QRhiVertexInputBinding::PerInstance}});
#endif
            QList<QRhiVertexInputAttribute> attributes{
                {0, 0, QRhiVertexInputAttribute::Float3, 0},
                {0, 1, QRhiVertexInputAttribute::Float3, 12},
                {0, 2, QRhiVertexInputAttribute::Float2, 24},
                {1, 3, QRhiVertexInputAttribute::Float4, 0},
                {1, 4, QRhiVertexInputAttribute::Float4, 16},
                {1, 5, QRhiVertexInputAttribute::Float4, 32},
                {1, 6, QRhiVertexInputAttribute::Float4, 48},
                {1, 7, QRhiVertexInputAttribute::Float4, 64}};
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
            // E05a：紧凑变体只声明到 state（location 7），previousModel 整段没有。
            if (!compact) {
                attributes.append({{1, 8, QRhiVertexInputAttribute::Float4, 80},
                                   {1, 9, QRhiVertexInputAttribute::Float4, 96},
                                   {1, 10, QRhiVertexInputAttribute::Float4, 112},
                                   {1, 11, QRhiVertexInputAttribute::Float4, 128}});
            }
#else
            Q_UNUSED(compact);
#endif
            layout.setAttributes(attributes.begin(), attributes.end());
            p->setVertexInputLayout(layout);
            p->setDepthTest(depthTest);
            p->setDepthWrite(depthWrite);
            p->setDepthOp(QRhiGraphicsPipeline::LessOrEqual);
            p->setCullMode(back          ? QRhiGraphicsPipeline::Front
                           : doubleSided ? QRhiGraphicsPipeline::None
                                         : QRhiGraphicsPipeline::Back);
            p->setFrontFace(QRhiGraphicsPipeline::CCW);
        }
        QRhiGraphicsPipeline::TargetBlend b;
        if (blend) {
            b.enable = true;
            b.srcColor = QRhiGraphicsPipeline::SrcAlpha;
            b.dstColor = QRhiGraphicsPipeline::OneMinusSrcAlpha;
            b.srcAlpha = QRhiGraphicsPipeline::One;
            b.dstAlpha = QRhiGraphicsPipeline::OneMinusSrcAlpha;
        }
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
        // MRT：场景目标除颜色外还挂着运动矢量附件，必须为**每个**颜色附件声明 blend。
        // 只声明一个时 location=1 的写出会被静默丢弃（表现为运动矢量恒为 0）。
#ifdef Q_OS_DARWIN
        if (kind == "clearMotion") {
            QRhiGraphicsPipeline::TargetBlend protectedColor;
            protectedColor.colorWrite = {};
            p->setTargetBlends({protectedColor, QRhiGraphicsPipeline::TargetBlend{}});
        } else
#endif
            if (surfaceMrt) {
            p->setTargetBlends({b, QRhiGraphicsPipeline::TargetBlend{}});
        } else {
            p->setTargetBlends({b});
        }
#else
        p->setTargetBlends({b});
#endif
        if (!pipelineLayouts.contains(kind)) {
            auto layout = own(rhi->newShaderResourceBindings(), true);
            ++layoutsLive;
            const auto stages =
                QRhiShaderResourceBinding::VertexStage | QRhiShaderResourceBinding::FragmentStage;
            std::vector<QRhiShaderResourceBinding> values = {
                QRhiShaderResourceBinding::uniformBuffer(0, stages, globalBuffer)};
            if (geo) {
                // E05b：布局 SRB 只描述布局，不该引用当前 arena 的 buffer——否则 arena 扩容换
                // buffer 就得把管线一起扔掉。启用分离时改用一块常驻的占位 buffer。
                QRhiBuffer *materialBindingBuffer = materialArena.buffer;
                if (layoutOnlyPipelines) {
                    materialBindingBuffer = ensureLayoutBuffer();
                }
                if (uniformArena && materialBindingBuffer) {
                    values.push_back(QRhiShaderResourceBinding::uniformBufferWithDynamicOffset(
                        1, stages, materialBindingBuffer, int(sizeof(Surface))));
                } else {
                    values.push_back(QRhiShaderResourceBinding::uniformBuffer(1, stages, globalBuffer));
                }
                values.push_back(QRhiShaderResourceBinding::sampledTexture(
                    2, QRhiShaderResourceBinding::FragmentStage, surfaceAtlas, mipSampler));
                values.push_back(QRhiShaderResourceBinding::sampledTexture(
                    3, QRhiShaderResourceBinding::FragmentStage, lightAtlas, volume));
                values.push_back(labelBinding(white));
                values.push_back(QRhiShaderResourceBinding::sampledTexture(
                    5, QRhiShaderResourceBinding::FragmentStage, white, linear));
                values.push_back(QRhiShaderResourceBinding::sampledTexture(
                    6, QRhiShaderResourceBinding::FragmentStage, normalAtlas, linear));
            } else if (kind != "clearMotion") {
                values.push_back(QRhiShaderResourceBinding::sampledTexture(
                    2, QRhiShaderResourceBinding::FragmentStage, color.texture, linear));
            }
            layout->setBindings(values.begin(), values.end());
            create(layout);
            pipelineLayouts[kind] = layout;
        }
        p->setSampleCount(geo || kind == "clearMotion" ? sampleCount : 1);
        p->setShaderResourceBindings(pipelineLayouts[kind]);
        p->setRenderPassDescriptor(rp);
        create(p);
        return pipelines[key] = p;
    }
    /// E05b：布局 SRB 的占位 uniform buffer。只描述布局，不参与任何真实材质读取。
    QRhiBuffer *layoutBuffer = nullptr;
    QRhiBuffer *ensureLayoutBuffer() {
        if (!layoutBuffer) {
            layoutBuffer = create(own(rhi->newBuffer(QRhiBuffer::Dynamic, QRhiBuffer::UniformBuffer,
                                                     int(qMax(sizeof(Globals), sizeof(Surface))))));
        }
        return layoutBuffer;
    }
    /** 保留独立的共享字节快照；调用方可传入 state.bytes，扩容清空镜像不能连同输入一起清空。 */
    QRhiBuffer *dynamicBuffer(BufferState &state, const QByteArray bytes, QRhiBuffer::UsageFlags usage) {
        if (!state.buffer || state.buffer->size() < bytes.size()) {
            retire(state.buffer);
            const int capacity = qMax(256, int(bytes.size()) * 2);
            state.buffer = create(own(rhi->newBuffer(QRhiBuffer::Dynamic, usage, capacity)));
            if (vkProbe) {
                ++vkWindow.dynamicBufferCreates;
            }
            state.bytes.clear();
        }
        if (state.bytes != bytes) {
            // 单个连续区间覆盖实际变化；容量增长之外不再创建每帧临时 GPU 对象。
            qsizetype first = 0, last = bytes.size();
            if (state.bytes.size() == bytes.size()) {
                while (first < last && state.bytes[first] == bytes[first]) {
                    ++first;
                }
                while (last > first && state.bytes[last - 1] == bytes[last - 1]) {
                    --last;
                }
            }
            first = (first / 4) * 4;
            last = qMin(bytes.size(), ((last + 3) / 4) * 4);
            if (last > first) {
                updates->updateDynamicBuffer(state.buffer, int(first), int(last - first),
                                             bytes.constData() + first);
                if (vkProbe) {
                    ++vkWindow.dynamicBufferUpdates;
                    vkWindow.dynamicBufferBytes += quint64(last - first);
                }
            }
            state.bytes = bytes;
        }
        state.used = generation;
        return state.buffer;
    }
    bool detailMode = false;
    bool viewerMode = false;
    QByteArray matrixBytes(const QJsonObject &draw) const {
        const auto native = nativeBuffers.constFind(draw["id"].toInt());
        if (native != nativeBuffers.constEnd()) {
            return native->matrices;
        }
        QByteArray result;
        for (const auto &value : draw["matrices"].toArray()) {
            const float number = float(value.toDouble());
            result.append(reinterpret_cast<const char *>(&number), 4);
        }
        return result;
    }
#ifdef Q_OS_DARWIN
    /** Apple 的实例历史按实际步长打包；不改变原有平台的配对与上传。 */
    QRhiBuffer *instanceMetal(QJsonObject draw) {
        RhineRender::HotPathTimer packTimer(RhineRender::hotPathWindow().packNs);
        auto &state = instances[draw["id"].toInt()];
        if (state.used == generation) {
            return state.buffer;
        }
        const int drawId = draw["id"].toInt();
        const int count = draw["count"].toInt();
        const auto matrices = matrixBytes(draw);
        // 取引用而不是 QHash::value()：后者会把整块实例矩阵按值拷一遍，循环里每实例再查一次
        // 就是几百次整块拷贝。none 只用来顶住"本帧没有这个 draw"的空绑定。
        static const SceneDrawData none;
        const auto nativeFound = nativeBuffers.constFind(drawId);
        const SceneDrawData &native = nativeFound != nativeBuffers.constEnd() ? *nativeFound : none;
        const auto themes = draw["themes"].toArray();
        const float baseTheme = n(draw, "theme");
        const float quality = n(draw, "quality");
        const float clarity = n(draw, "clarity");
        const float detailFade = float(draw.value("rhineDetailFade").toDouble(
            isFocusedSceneCard(draw, detailMode, viewerMode) ? 1. : 0.));
        const auto motionIds = motionTarget
                                   ? RhineRender::motionInstanceIds(draw, native.ids, motionSelectedCell)
                                   : QVector<quint32>();
        // 按实际顶点步长直接打包，避免紧凑实例先生成 144 字节数组再逐条复制。
        const qsizetype stride = compactInstances ? 80 : sizeof(Instance);
        QByteArray bytes;
        bytes.resize(qsizetype(count) * stride);
        for (int i = 0; i < count; ++i) {
            Instance value;
            if ((i + 1) * 64 <= matrices.size()) {
                memcpy(value.model.elements, matrices.constData() + i * 64, 64);
            }
            float theme = baseTheme;
            if ((i + 1) * 4 <= native.themes.size()) {
                memcpy(&theme, native.themes.constData() + i * 4, 4);
            } else if (i < themes.size()) {
                theme = float(themes[i].toDouble());
            }
            // state.w 标记"被聚焦的主体"：详情页与查看封面页只有焦点唱片用玻璃壳与主光。
            // 判断依据是 draw 的 id 与当前曲目 key 对应的装配体 id 是否匹配。
            const float level = instanceQuality(drawId, i, quality);
            const float instanceClarityValue = instanceClarity(drawId, i, clarity);
            value.state = {level, instanceClarityValue, instanceTheme(drawId, i, theme),
                           instanceMode(drawId, theme, detailFade)};
            if (motionTarget) {
                const auto previous = metalHistory.previousMatrix(drawId, i, motionIds);
                if (previous) {
                    memcpy(value.previousModel.elements, previous, 64);
                } else {
                    value.previousModel = value.model;
                }

            }
            memcpy(bytes.data() + qsizetype(i) * stride, &value, std::size_t(stride));
        }
        RhineRender::hotPathWindow().packBytes.fetch_add(quint64(bytes.size()));
        if (instancePoolEnabled) {
            // 池化：CPU 侧只留本帧字节，GPU buffer 由 poolInstances() 统一分配与上传。
            state.bytes = bytes;
            state.used = generation;
            return nullptr;
        }
        return dynamicBuffer(state, bytes, QRhiBuffer::VertexBuffer);
    }
#endif

    QRhiBuffer *instance(const QJsonObject &draw) {
#ifdef Q_OS_DARWIN
        return instanceMetal(draw);
#else
        RhineRender::HotPathTimer packTimer(RhineRender::hotPathWindow().packNs);
        auto &state = instances[draw["id"].toInt()];
        if (state.used == generation) {
            return state.buffer;
        }
        const int drawId = draw["id"].toInt();
        const int count = draw["count"].toInt();
        const auto matrices = matrixBytes(draw);
        // 取引用而不是 QHash::value()：后者会把整块实例矩阵按值拷一遍，循环里每实例再查一次
        // 就是几百次整块拷贝。none 只用来顶住"本帧没有这个 draw"的空绑定。
        static const SceneDrawData none;
        const auto nativeFound = nativeBuffers.constFind(drawId);
        const SceneDrawData &native = nativeFound != nativeBuffers.constEnd() ? *nativeFound : none;
#ifdef Q_OS_LINUX
        // 探针开关只读一次环境变量；默认关闭时下面的计数分支整段是死代码（零成本）。
        static const bool motionProbe = qEnvironmentVariableIntValue("RHINE_MOTION_PROBE") == 1;
        const auto ids = compactInstances ? QVector<quint32>{}
                                          : RhineRender::motionInstanceIds(draw, native.ids, motionSelectedCell);
        // 可见架位增删时仍按 ID 配对已有实例，只让新入镜的实例回退到当前矩阵。
        const bool byId = !ids.isEmpty();
        // 旧路径：按平移列配对。列表滚动后顺序会变，按索引直接配对会给出错误速度。
        // 保留给没有实例 id 的 draw（地台）。
        static const QByteArray noBlock;
        const auto blockFound = previousInstanceBlocks.constFind(drawId);
        const QByteArray &previousBytes =
            blockFound != previousInstanceBlocks.constEnd() ? *blockFound : noBlock;
        QHash<QByteArray, int> previousTranslations;
        QHash<int, int> previousMatched;
        if (!compactInstances && !byId) {
            for (int index = 0; (index + 1) * 64 <= previousBytes.size(); ++index) {
                previousTranslations.insert(previousBytes.mid(index * 64 + 48, 16), index);
            }
            for (int index = 0; (index + 1) * 64 <= matrices.size(); ++index) {
                const int match = previousTranslations.value(matrices.mid(index * 64 + 48, 16), -1);
                if (match >= 0) {
                    previousMatched.insert(index, match);
                }
            }
        }
#endif
        const auto themes = draw["themes"].toArray();
        const float baseTheme = n(draw, "theme");
        const float baseQuality = n(draw, "quality");
        const float baseClarity = n(draw, "clarity");
        const float detailFade = float(draw.value("rhineDetailFade").toDouble(
            isFocusedSceneCard(draw, detailMode, viewerMode) ? 1. : 0.));
        std::vector<Instance> values;
        values.reserve(count);
        for (int i = 0; i < count; ++i) {
            Instance value;
            if ((i + 1) * 64 <= matrices.size()) {
                memcpy(value.model.elements, matrices.constData() + i * 64, 64);
            }
            float theme = baseTheme;
            if ((i + 1) * 4 <= native.themes.size()) {
                memcpy(&theme, native.themes.constData() + i * 4, 4);
            } else if (i < themes.size()) {
                theme = float(themes[i].toDouble());
            }
            // state.w 标记"被聚焦的主体"：详情页与查看封面页只有焦点唱片用玻璃壳与主光。
            // 详情页背景卡与焦点卡一样是非实例化 draw，再按 musicSelected 收一次；
            // 查看封面页只有一张卡，viewer 打开时直接放行。
            const float quality = instanceQuality(drawId, i, baseQuality);
            const float clarity = instanceClarity(drawId, i, baseClarity);
            value.state = {quality, clarity, instanceTheme(drawId, i, theme),
                           instanceMode(drawId, theme, detailFade)};
#ifdef Q_OS_LINUX
            value.previousModel = PackedMatrix();
            bool paired = false;
            // E05a：紧凑管线没有任何历史消费者，配对（哈希查找 + 整块拷贝）纯属白做。
            if (!compactInstances) {
            if (byId && i < ids.size()) {
                // key = drawId<<32 | 实例 id：两个维度压成一把哈希，省掉每组再挂一层 QHash。
                const auto exact =
                    previousInstanceMatrices.constFind(quint64(quint32(drawId)) << 32 | quint64(ids[i]));
                if (exact != previousInstanceMatrices.constEnd()) {
                    value.previousModel = *exact;
                    paired = true;
                    if (motionProbe) {
                        ++motionByIdHits;
                    }
                }
            }
            if (!paired) {
                const int previousIndex = previousMatched.value(i, -1);
                if (previousIndex >= 0 && (previousIndex + 1) * 64 <= previousBytes.size()) {
                    memcpy(value.previousModel.elements, previousBytes.constData() + previousIndex * 64, 64);
                    paired = true;
                    if (motionProbe) {
                        ++motionFallbackHits;
                    }
                }
            }
            if (!paired) {
                // 完全没配上就退回当前矩阵（速度 0）：宁可静一帧，也不要拿别的实例的矩阵
                // 算出一片乱流方向的矢量。
                if ((i + 1) * 64 <= matrices.size()) {
                    memcpy(value.previousModel.elements, matrices.constData() + i * 64, 64);
                }
                if (motionProbe) {
                    ++motionMisses;
                }
            }
            }
#endif
            values.push_back(value);
        }
        QByteArray bytes;
        if (compactInstances) {
            // E05a：紧凑管线只读 model+state 这 80 字节，previousModel 不再上传、不再参与复制。
            constexpr qsizetype compactStride = 80;
            bytes.resize(qsizetype(values.size()) * compactStride);
            for (qsizetype index = 0; index < qsizetype(values.size()); ++index) {
                memcpy(bytes.data() + index * compactStride, &values[std::size_t(index)], compactStride);
            }
        } else {
            bytes = QByteArray(reinterpret_cast<const char *>(values.data()),
                               values.size() * sizeof(Instance));
        }
        RhineRender::hotPathWindow().packBytes.fetch_add(quint64(bytes.size()));
        if (instancePoolEnabled) {
            // 池化：CPU 侧只留本帧字节，GPU buffer 由 poolInstances() 统一分配与上传。
            state.bytes = bytes;
            state.used = generation;
            return nullptr;
        }
        return dynamicBuffer(state, bytes, QRhiBuffer::VertexBuffer);
    #endif
    }
    struct Draw {
        QJsonObject data;
        QRhiBuffer *vertices, *indices, *instances;
        QRhiTexture *label;
        QRhiTexture *cover;
        int start;
        int count;
        QRhiShaderResourceBindings *bindings;
        /// C02：prepare() 已经算过一次材质；批处理、几何提交与诊断都复用它，
        /// 避免同一帧对同一个 draw 反复读二十来个 JSON 字段。
        Surface material;
        /// D02：材质 UBO arena 内的槽位字节偏移；dynamicOffset 为真时随 SRB 一起提交。
        quint32 materialOffset = 0;
        bool dynamicOffset = false;
        /// D03：实例池里的身份（"d<drawId>" 或批次的 key），池化写用它做内容比对。
        RhineRender::PoolKey poolKey;
        // arena 内偏移；instances 为 nullptr 时生效（0 也合法，表示 arena 起点）。
        // 池化路径全平台共用
        int instanceOffset = 0;

        bool writesSurfaceDepth() const {
            return data["depthTest"].toBool(true) &&
                   (material.flags.x() == 2 || !data["transparent"].toBool() || data["depthWrite"].toBool());
        }
    };
    QList<Draw> prepare(const QList<QJsonObject> &draws, bool decorationHigh) {
        QList<Draw> result;
        result.reserve(draws.size());
        const auto stages = QRhiShaderResourceBinding::VertexStage | QRhiShaderResourceBinding::FragmentStage;
        // E02：先按"本帧真正要用的键"规划（回收 + 只为新增扩容量），循环里就不会中途重建
        // arena——重建会清掉 pipeline 布局，同帧前后两半就会用上不兼容的绑定形态。
        if (uniformArena) {
            QSet<RhineRender::MaterialSlotKey> active;
            active.reserve(draws.size());
            for (const auto &d : draws) {
                if (d["count"].toInt() <= 0) {
                    continue;
                }
                active.insert(RhineRender::MaterialSlotKey{d["id"].toInt(), d["mesh"].toInt(),
                                                           d["name"].toString()});
            }
            planMaterialArena(active);
        }
        // E03：容量规划必须早于整块映射。arena 在映射中途换 buffer 会让写入落到已退休的对象。
        // 映射失败就整帧改走 updateDynamicBuffer（此时还没有任何写入，不存在半帧两种路径）。
        beginMaterialArenaWrite();
        // 这两项只与当前曲目有关，和具体 draw 无关：循环外算一次。
        const auto selectedKey = musicItem["key"].toString("empty");
        const auto currentCover = covers.value(selectedKey, placeholderCover);
        for (auto d : draws) {
            if (d["count"].toInt() <= 0) {
                continue;
            }
            int start = 0;
            int count = 6;
            int mesh = d["mesh"].toInt();
            QRhiBuffer *vertices = floor, *indices = nullptr;
            if (mesh == -2) {
                vertices = coverPlane;
                count = discPrintCount;
            } else if (mesh == -3) {
                vertices = discBody;
                count = discBodyCount;
            } else if (mesh == -4) {
                vertices = discHub;
                count = discHubCount;
            } else if (mesh == -5) {
                vertices = caseDecoration;
            } else if (mesh == -6) {
                vertices = caseLetteringFront;
            } else if (mesh == -7) {
                vertices = caseLetteringSpine;
            } else if (mesh == ArchiveSpineMesh) {
                if (glassSpineMesh >= 0) {
                    const auto &asset = meshes["cassette"];
                    const auto face = asset.parts[glassSpineMesh].toObject();
                    vertices = asset.vertices;
                    indices = asset.indices;
                    start = face["start"].toInt();
                    count = face["count"].toInt();
                } else {
                    vertices = archiveSpinePlane;
                }
            } else if (mesh == ArchiveHudMesh || mesh == ArchiveIndexMesh) {
                if (mesh == ArchiveIndexMesh && !archiveIndexAtlas) {
                    continue;
                }
                vertices = archiveHudPlane;
            } else if (mesh >= 0 && meshes.contains(d["asset"].toString()) &&
                       mesh < meshes[d["asset"].toString()].parts.size()) {
                auto m = meshes[d["asset"].toString()];
                auto part = m.parts[mesh].toObject();
                start = part["start"].toInt();
                count = part["count"].toInt();
                vertices = m.vertices;
                indices = m.indices;
            } else if (d["label"].toBool()) {
                vertices = musicLabelPlane;
            } else if (!d["floor"].toBool()) {
                continue;
            }
            // C02：键用整数 id/mesh 加短名字，不再拼临时字符串。
            const RhineRender::MaterialSlotKey resourceKey{d["id"].toInt(), mesh, d["name"].toString()};
            auto &state = materials[resourceKey];
            state.used = generation;
            const auto material = surface(d);
            const auto key = d["musicSelected"].toBool() ? selectedKey : d["musicKey"].toString();
            QRhiTexture *label = white;
            if (d["name"].toString().startsWith("Glass_")) {
                label = glassAtlas;
            } else if (mesh == -5) {
                if (decorationHigh && decorationTextureHigh) {
                    label = decorationTextureHigh;
                } else if (decorationTextureLow) {
                    label = decorationTextureLow;
                }
            } else if (mesh == -6) {
                label = letteringTextureFront;
            } else if (mesh == -7) {
                label = letteringTextureSpine;
            } else if (mesh == ArchiveSpineMesh) {
                label = archiveSpineAtlas;
            } else if (mesh == ArchiveHudMesh) {
                label = archiveHudAtlas;
            } else if (mesh == ArchiveIndexMesh) {
                label = archiveIndexAtlas;
            } else if (d["label"].toBool()) {
                // B02：只有当前曲目可以回落到 labelTexture；归位卡片缺标签用白色占位，
                // 不许借别人的文字，否则滚动时上一首的标题会跟着卡片飞。
                // 空 key（静态陈列唱片）没有曲目身份，与封面一致回落当前曲目的 labelTexture。
                if (key.isEmpty()) {
                    label = labelTexture ? labelTexture : white;
                } else if (key == selectedKey) {
                    label = labels.value(key, labelTexture ? labelTexture : white);
                } else {
                    label = labels.value(key, white);
                }
            }
            // 着色器只有盘面读取封面，只有标签读取文字；其他表面绑定稳定的占位纹理。
            // 查看封面页的绘制来自装配体，key 不是曲目 key（空），仍回落当前曲目封面；
            // 归位卡片则不许借：不是当前曲目就绑定占位纹理。
            const auto coverFallback = key.isEmpty() || key == selectedKey ? currentCover : placeholderCover;
            const auto cover = d["discArtwork"].toBool() || isCoverMesh(mesh)
                                   ? covers.value(key, coverFallback)
                                   : placeholderCover;
            QRhiShaderResourceBindings *drawBindings = nullptr;
            quint32 materialOffset = 0;
            bool dynamicOffset = false;
            if (uniformArena) {
                const auto arenaBinding = arenaMaterial(resourceKey, material, label, cover);
                drawBindings = arenaBinding.bindings;
                materialOffset = arenaBinding.offset;
                dynamicOffset = drawBindings != nullptr;
            }
            if (!drawBindings) {
                // 退路：每个材质一份 uniform buffer + 一份 SRB（D02 之前的形态）。
                const auto mb = dynamicBuffer(
                    state.uniform, QByteArray(reinterpret_cast<const char *>(&material), sizeof(material)),
                    QRhiBuffer::UniformBuffer);
                // 缓存命中仍可能换曲，同一个 draw 的绑定必须跟随实际纹理指针。
                if (state.label != label || state.cover != cover) {
                    retire(state.bindings);
                    state.bindings = nullptr;
                    state.label = label;
                    state.cover = cover;
                }
                if (!state.bindings) {
                    state.bindings = bindings(
                        {QRhiShaderResourceBinding::uniformBuffer(0, stages, globalBuffer),
                         QRhiShaderResourceBinding::uniformBuffer(1, stages, mb),
                         QRhiShaderResourceBinding::sampledTexture(2, QRhiShaderResourceBinding::FragmentStage,
                                                                   surfaceAtlas, mipSampler),
                         QRhiShaderResourceBinding::sampledTexture(3, QRhiShaderResourceBinding::FragmentStage,
                                                                   lightAtlas, volume),
                         labelBinding(label),
                         QRhiShaderResourceBinding::sampledTexture(5, QRhiShaderResourceBinding::FragmentStage,
                                                                   cover, mipSampler),
                         QRhiShaderResourceBinding::sampledTexture(6, QRhiShaderResourceBinding::FragmentStage,
                                                                   normalAtlas, linear)},
                        false);
                }
                drawBindings = state.bindings;
            }
            result.append({d, vertices, indices, instance(d), label, cover, start, count, drawBindings, material,
                           materialOffset, dynamicOffset});
            if (instancePoolEnabled) {
                result.last().poolKey.valid = true;
                result.last().poolKey.batch = false;
                result.last().poolKey.drawId = d["id"].toInt();
            }
        }
        endMaterialArenaWrite();
        return result;
    }
    QHash<RhineRender::BatchSlotKey, BufferState> batchInstances;
    /**
     * 把同几何、同材质的烘焙背景壳体合并为实例批次。
     * 透明与透射物体保留原排序；每个实例继续使用原来的矩阵、主题和揭示状态。
     */
    QList<Draw> batchDraws(const QList<Draw> &input) {
        RhineRender::HotPathTimer batchTimer(RhineRender::hotPathWindow().batchNs);
        QList<Draw> result;
        QList<QByteArray> bytes;
        QList<RhineRender::BatchSlotKey> keys;
        QList<bool> batched;
        QHash<RhineRender::BatchKey, int> groups;
        QHash<RhineRender::BatchKey, int> slotCounters;
        for (const auto &draw : input) {
            const auto &data = draw.data;
            const auto &material = draw.material;
            const bool eligible =
                !data["transparent"].toBool() && material.flags.x() != 2 && data["depthWrite"].toBool();
            if (!eligible) {
                result.append(draw);
                bytes.append(QByteArray());
                keys.append(RhineRender::BatchSlotKey{});
                batched.append(false);
                continue;
            }
            // F03：分组键逐字段比较，不再为每个候选 draw 拼一条 QByteArray。
            RhineRender::BatchKey key;
            key.vertices = quintptr(draw.vertices);
            key.indices = quintptr(draw.indices);
            key.start = quint32(draw.start);
            key.count = quint32(draw.count);
            key.side = data["side"].toInt();
            key.order = data["order"].toInt();
            key.label = quintptr(draw.label);
            key.cover = quintptr(draw.cover);
            key.material = QByteArray(reinterpret_cast<const char *>(&material), sizeof(material));
            key.instanceStride = compactInstances ? 80 : 144;
            auto geometryKey = key;
            geometryKey.material.clear();
            auto group = groups.constFind(key);
            int index;
            int slot = 0;
            if (group == groups.constEnd()) {
                index = result.size();
                groups.insert(key, index);
                result.append(draw);
                result.last().data["count"] = 0;
                // 材质插值每帧变化，但批次缓冲区按几何和槽位复用，不能按材质值反复创建。
                slot = slotCounters[geometryKey]++;
                // 三个账本按 **result 下标** 对齐：非新建分组的输入不再往里追加，
                // 否则输入条数与结果条数一错位，池化就会拿到别人的实例字节。
                bytes.append(QByteArray());
                keys.append(RhineRender::BatchSlotKey{key.vertices, key.indices, key.start, key.count, key.side,
                                                      key.order, key.label, key.cover, slot});
                batched.append(true);
            } else {
                index = group.value();
            }
            bytes[index].append(instances.value(data["id"].toInt()).bytes);
            result[index].data["count"] = result[index].data["count"].toInt() + data["count"].toInt();
        }
        auto &hotPath = RhineRender::hotPathWindow();
        hotPath.batchCount.fetch_add(quint64(result.size()));
        for (const auto &chunk : bytes) {
            hotPath.batchBytes.fetch_add(quint64(chunk.size()));
        }
        for (int i = 0; i < result.size(); ++i) {
            if (!batched[i] || bytes[i].isEmpty()) {
                continue;
            }
            if (instancePoolEnabled) {
                auto &state = batchInstances[keys[i]];
                state.bytes = bytes[i];
                state.used = generation;
                result[i].instances = nullptr;
                result[i].poolKey.valid = true;
                result[i].poolKey.batch = true;
                result[i].poolKey.slot = keys[i];
            } else {
                result[i].instances = dynamicBuffer(batchInstances[keys[i]], bytes[i], QRhiBuffer::VertexBuffer);
            }
        }
        return result;
    }
    /**
     * E03：把本帧两个最终列表的实例字节一次性搬进池。
     *
     * 先统一规划（含 4 字节对齐）、一次扩容，再一起分配与上传；只有整池失败才回落
     * 逐 draw buffer（整帧一致，不会半池半单独）。
     */
    void poolInstances(QList<Draw> &opaque, QList<Draw> &transparent) {
        if (!instancePoolEnabled) {
            return;
        }
        struct Slice {
            Draw *draw;
            BufferState *state;
            RhineRender::PoolKey key;
        };
        QList<Slice> slices;
        quint64 planned = 0;
        const auto collect = [&](QList<Draw> &draws) {
            for (auto &draw : draws) {
                if (!draw.poolKey.valid) {
                    continue;
                }
                BufferState *state = nullptr;
                if (draw.poolKey.batch) {
                    const auto it = batchInstances.find(draw.poolKey.slot);
                    if (it != batchInstances.end()) {
                        state = &it.value();
                    }
                } else {
                    const auto it = instances.find(draw.poolKey.drawId);
                    if (it != instances.end()) {
                        state = &it.value();
                    }
                }
                if (!state || state->bytes.isEmpty()) {
                    continue;
                }
                slices.append({&draw, state, draw.poolKey});
                planned = RhineRender::poolSliceEnd(planned, quint64(state->bytes.size()));
            }
        };
        collect(opaque);
        collect(transparent);
        if (slices.isEmpty()) {
            instancePool.cursor = 0;
            return;
        }
        const auto useSeparateBuffers = [&] {
            for (auto &slice : slices) {
                // In pool mode, state.bytes describes the new draw, not the contents of a separate buffer.
                const auto bytes = std::exchange(slice.state->bytes, QByteArray{});
                slice.draw->instances = dynamicBuffer(*slice.state, bytes, QRhiBuffer::VertexBuffer);
                slice.draw->instanceOffset = 0;
            }
            instancePool.cursor = 0;
        };
        if (!ensureInstancePool(planned)) {
            useSeparateBuffers();
            return;
        }
        // 规划与实际分配用同一套对齐公式；万一仍然放不下（容量在中间被拒），整帧回退。
        QList<quint64> offsets;
        offsets.reserve(slices.size());
        quint64 cursor = 0;
        bool fits = true;
        for (const auto &slice : slices) {
            const quint64 offset = (cursor + 3) / 4 * 4;
            fits &= RhineRender::poolSliceFits(offset, quint64(slice.state->bytes.size()),
                                               instancePool.capacity);
            offsets.append(offset);
            cursor = offset + quint64(slice.state->bytes.size());
        }
        if (!fits) {
            useSeparateBuffers();
            return;
        }
        char *mapped = nullptr;
        if (directInstanceWrites && rhi->backend() == QRhi::Vulkan) {
            // The scene can keep using one QRhi slot while the UI is clean. Queuing
            // partial updates would build a history in the other slot until the UI redraws.
            mapped = instancePool.buffer->beginFullDynamicBufferUpdateForCurrentFrame();
            if (!mapped) {
                directInstanceWrites = false;
                // Start the fallback on a fresh buffer so the two update APIs never mix.
                retire(instancePool.buffer);
                instancePool.buffer = nullptr;
                if (!ensureInstancePool(planned)) {
                    useSeparateBuffers();
                    return;
                }
            }
        }
        quint64 compareBytes = 0, uploadBytes = 0, uploads = 0;
        QHash<RhineRender::PoolKey, InstancePoolMirror> next;
        if (!mapped) {
            next.reserve(slices.size());
        }
        for (int i = 0; i < slices.size(); ++i) {
            auto &slice = slices[i];
            const quint64 offset = offsets[i];
            slice.draw->instances = instancePool.buffer;
            slice.draw->instanceOffset = int(offset);
            if (mapped) {
                // Each region referenced by a draw is written before recording the pass.
                std::memcpy(mapped + offset, slice.state->bytes.constData(), slice.state->bytes.size());
                uploadBytes += quint64(slice.state->bytes.size());
                continue;
            }
            const auto previous = instancePool.mirror.constFind(slice.key);
            const bool same = previous != instancePool.mirror.constEnd() && previous->bytes == slice.state->bytes;
            const quint64 previousOffset = previous != instancePool.mirror.constEnd() ? previous->offset : ~quint64(0);
            compareBytes += quint64(slice.state->bytes.size());
            if (RhineRender::poolWriteNeeded(same, offset, previousOffset)) {
                uploadBytes += quint64(slice.state->bytes.size());
                ++uploads;
                updates->updateDynamicBuffer(instancePool.buffer, int(offset), int(slice.state->bytes.size()),
                                             slice.state->bytes.constData());
                if (vkProbe) {
                    ++vkWindow.dynamicBufferUpdates;
                    vkWindow.dynamicBufferBytes += quint64(slice.state->bytes.size());
                }
            }
            next.insert(slice.key, InstancePoolMirror{offset, slice.state->bytes});
        }
        if (mapped) {
            instancePool.buffer->endFullDynamicBufferUpdateForCurrentFrame();
            uploads = 1;
            if (vkProbe) {
                ++vkWindow.dynamicBufferUpdates;
                vkWindow.dynamicBufferBytes += uploadBytes;
            }
        } else {
            instancePool.mirror = std::move(next);
        }
        instancePool.cursor = cursor;
        auto &poolProbe = RhineRender::hotPathWindow();
        poolProbe.poolCompareBytes.fetch_add(compareBytes);
        poolProbe.poolUploadBytes.fetch_add(uploadBytes);
        poolProbe.poolUploads.fetch_add(uploads);
    }
    void geometry(QRhiCommandBuffer *cb, const QList<Draw> &draws, QRhiRenderPassDescriptor *passDescriptor) {
        static const bool traceGeometry = qEnvironmentVariableIntValue("RHINE_SCENE_CPU_TRACE") > 1;
        QElapsedTimer traceClock;
        qint64 traceLast = 0;
        if (traceGeometry) {
            traceClock.start();
        }
        const auto mark = [&] {
            if (!traceGeometry) {
                return 0.;
            }
            const auto now = traceClock.nsecsElapsed();
            return double(now - std::exchange(traceLast, now)) / 1e6;
        };
        // 所有后端共用同一条「先去重再提交」的路径：先把每个 draw 的 pipeline 算出来
        // （纯函数、无副作用），再按状态分组，避免每 draw 重复绑定同一套状态。
        // 原来这条路径只在 Linux 上生效，其余后端仍逐 draw 无条件绑定三样状态。
        struct Item {
            const Draw *draw;
            QRhiGraphicsPipeline *pass;
            bool transparent;
#ifdef Q_OS_DARWIN
            quint8 stateKey;
#endif
        };
        QList<Item> items;
        items.reserve(draws.size());
        for (const auto &draw : draws) {
            const auto &data = draw.data;
            if (data["shadowOnly"].toBool()) {
                continue;
            }
            const bool hashed = draw.material.flags.x() == 2;
            const bool blend = hashed || data["transparent"].toBool();
            const bool depthTest = data["depthTest"].toBool(true);
            const bool depthWrite = draw.writesSurfaceDepth();
#ifdef Q_OS_DARWIN
            const bool doubleSided = data["side"].toInt() == 2;
            auto *pass =
                pipeline("surface", draw.bindings, passDescriptor, false, doubleSided, depthWrite, blend, depthTest);
            const auto stateKey = quint8(int(doubleSided) | (int(depthWrite) << 1) | (int(blend) << 2) |
                                         (int(depthTest) << 3));
            items.append({&draw, pass, data["transparent"].toBool(), stateKey});
#else
            auto *pass = pipeline("surface", draw.bindings, passDescriptor, false,
                                  data["side"].toInt() == 2, depthWrite, blend, depthTest);
            items.append({&draw, pass, data["transparent"].toBool()});
#endif
        }
        // 不透明段按 pipeline 稳定排序（同 pipeline 内保持原顺序）；透明段原样接在后面。
        // 两段分段处理保证透明物体的混合顺序与改动前完全一致。
        std::stable_sort(items.begin(), items.end(), [](const Item &a, const Item &b) {
            if (a.transparent != b.transparent) {
                return !a.transparent;  // 不透明在前
            }
            if (a.transparent) {
                return false;  // 透明段保持原序（stable_sort 下相等即不改顺序）
            }
#ifdef Q_OS_DARWIN
            // 地址受分配顺序影响，会改变等深度表面的覆盖顺序；按真实管线状态确定顺序。
            return a.stateKey < b.stateKey;
#else
            return reinterpret_cast<quintptr>(a.pass) < reinterpret_cast<quintptr>(b.pass);
#endif
        });
        const double orderingMs = mark();
        const QRhiViewport viewport{0, 0, float(size.width()), float(size.height())};
        bool viewportSet = false;
        QRhiGraphicsPipeline *boundPass = nullptr;
        QRhiShaderResourceBindings *boundBindings = nullptr;
        // D02：动态偏移本身也是状态的一部分，只比 SRB 指针会把两个材质混成一个。
        quint32 boundOffset = 0;
        bool boundDynamic = false;
        int pipelineBinds = 0, bindingsBinds = 0, viewportSets = 0;
        double pipelineMs = 0., bindingsMs = 0., inputsMs = 0., drawsMs = 0.;
        for (const auto &item : items) {
            const auto &draw = *item.draw;
            const auto &data = draw.data;
            // 池化与逐 draw buffer 的分工决定了这里必须拿到有效实例缓冲：nullptr 说明
            // 批次账本和池镜像对不上（历史 bug 是账本按输入下标而不是结果下标追加）。
            // 宁可这一帧少画一个批次，也不要把空指针交给 setVertexInput 直接崩掉。
            if (!draw.instances) {
                ++skippedWithoutInstances;
                continue;
            }
            if (item.pass != boundPass) {
                cb->setGraphicsPipeline(item.pass);
                ++pipelineBinds;
                boundPass = item.pass;
                // 视口是动态状态，绑定新 pipeline 后必须重设一次；同一 pipeline 连续绘制时
                // 尺寸不会变，不必每 draw 都调（原来每 draw 一次是纯浪费）。
                cb->setViewport(viewport);
                ++viewportSets;
                viewportSet = true;
            } else if (!viewportSet) {
                cb->setViewport(viewport);
                ++viewportSets;
                viewportSet = true;
            }
            pipelineMs += mark();
            if (draw.bindings != boundBindings || draw.dynamicOffset != boundDynamic ||
                (draw.dynamicOffset && draw.materialOffset != boundOffset)) {
                if (draw.dynamicOffset) {
                    const QRhiCommandBuffer::DynamicOffset offset{1, draw.materialOffset};
                    cb->setShaderResources(draw.bindings, 1, &offset);
                } else {
                    cb->setShaderResources(draw.bindings);
                }
                ++bindingsBinds;
                boundBindings = draw.bindings;
                boundDynamic = draw.dynamicOffset;
                boundOffset = draw.materialOffset;
            }
            bindingsMs += mark();
            // 实例数据来自 arena 时用 offset 寻址；否则回落到 draw 自带的 buffer。
            const QRhiCommandBuffer::VertexInput inputs[] = {{draw.vertices, 0},
                                                             {draw.instances, quint32(draw.instanceOffset)}};
            cb->setVertexInput(0, 2, inputs, draw.indices, 0, QRhiCommandBuffer::IndexUInt32);
            inputsMs += mark();
            if (draw.indices) {
                cb->drawIndexed(draw.count, data["count"].toInt(), draw.start);
            } else {
                cb->draw(draw.count, data["count"].toInt(), draw.start);
            }
            ++drawCalls;
            drawsMs += mark();
        }
        if (traceGeometry && traceLast >= 3'000'000) {
            qInfo("scene_geometry frame=%d order=%.3f pipeline=%.3f bindings=%.3f vertex=%.3f draw=%.3f count=%lld",
                  frameIndex, orderingMs, pipelineMs, bindingsMs, inputsMs, drawsMs,
                  static_cast<long long>(items.size()));
        }
        if (vkProbe) {
            vkWindow.srbBinds += quint64(bindingsBinds);
            vkWindow.srbReuseSkips += quint64(items.size() - bindingsBinds);
            vkWindow.pipelineBinds += quint64(pipelineBinds);
        }
        // 排障：状态重绑次数（RHINE_DRAW_PROBE=1，每 120 帧一次）。去重路径现在全平台生效，
        // 探针也就跟着全平台可用；它只在环境变量打开时才做计数，默认零成本。
        static const bool drawProbe = qEnvironmentVariableIntValue("RHINE_DRAW_PROBE") == 1;
        static int probeCounter = 0;
        if (drawProbe && (++probeCounter % 120) == 0) {
            qInfo().noquote() << "绘制探针: draw" << items.size() << "| pipeline 绑定" << pipelineBinds
                              << "| srb 绑定" << bindingsBinds << "| viewport 设置" << viewportSets
                              << "| 实例buffer" << instances.size() << "| 批次buffer" << batchInstances.size();
        }
    }
    // 重投影探针（warpFrame）依赖 MRT 产出的运动矢量，而 motionVectors / warp 等成员只在
    // Linux 声明，所以这一整段仍归 Linux 分支；geometry() 的闭合 } 已经提到上面，
    // #ifdef 只圈住 warpFrame，别再让它跨进 geometry() 体内（非 Linux 会连带编译不过）。
#ifdef Q_OS_LINUX
    /** 重投影中间帧探针：用主渲染 MRT 产出的运动矢量把当前场景颜色前推到 t 相位，
     *  零额外几何、相位可任意取，用来评估自研 4 倍插帧的成本与画面质量。 */
    /** 重投影中间帧：用主渲染 MRT 产出的运动矢量把当前场景颜色回看到 t 相位，
     *  零额外几何。相位走多份烘焙变体而不是 uniform——本机 Intel ANV 驱动在
     *  同一管线同时绑定两个 std140 uniform block 时会在建管线阶段 SIGFPE。 */
    void warpFrame(QRhiCommandBuffer *cb, QRhiTexture *source) {
        if (!qEnvironmentVariableIsSet("RHINE_WARP_PROBE") || !source || !motionVectors ||
            size.isEmpty()) {
            return;
        }
        // 目标与绑定都按「尺寸 / 输入纹理」变化重建：场景目标在 resize 时会被换掉，
        // 绑定里残留的旧指针会直接崩，所以显式比对三个输入。
        const bool sizeChanged = !warp.texture || warp.texture->pixelSize() != size;
        if (sizeChanged) {
            warp.texture = create(own(rhi->newTexture(QRhiTexture::RGBA16F, size, 1,
                                                      QRhiTexture::RenderTarget)));
            warp.rt = own(rhi->newTextureRenderTarget({QRhiColorAttachment(warp.texture)}));
            auto descriptor = own(warp.rt->newCompatibleRenderPassDescriptor());
            warp.rt->setRenderPassDescriptor(descriptor);
            create(warp.rt);
            warp.rp = warp.rt->renderPassDescriptor();
            qWarning("重投影探针: 目标 %dx%d", size.width(), size.height());
        }
        if (sizeChanged || warpSource != source || warpVectors != motionVectors) {
            const auto stages = QRhiShaderResourceBinding::VertexStage |
                                QRhiShaderResourceBinding::FragmentStage;
            warpBinding = bindings(
                {QRhiShaderResourceBinding::uniformBuffer(0, stages, globalBuffer),
                 QRhiShaderResourceBinding::sampledTexture(
                     2, QRhiShaderResourceBinding::FragmentStage, source, linear),
                 QRhiShaderResourceBinding::sampledTexture(
                     3, QRhiShaderResourceBinding::FragmentStage, motionVectors, linear)});
            warpSource = source;
            warpVectors = motionVectors;
        }
        const auto phase = qEnvironmentVariableIsSet("RHINE_WARP_T")
                               ? QString::fromLocal8Bit(qgetenv("RHINE_WARP_T"))
                               : QStringLiteral("0.5");
        const QString kind = phase == "0.25"   ? QStringLiteral("warpEarly")
                             : phase == "0.75" ? QStringLiteral("warpLate")
                             : phase == "debug" ? QStringLiteral("warpDebug")
                                                : QStringLiteral("warp");
        auto *pass = pipeline(kind, warpBinding, warp.rp);
        cb->beginPass(warp.rt, Qt::black, {1, 0});
        cb->setGraphicsPipeline(pass);
        cb->setShaderResources(warpBinding);
        cb->setViewport({0, 0, float(size.width()), float(size.height())});
        cb->draw(3);
        ++drawCalls;
        cb->endPass();
    }
#endif
    void composite(QRhiCommandBuffer *cb, QRhiRenderTarget *destination) {
#ifndef Q_OS_DARWIN
        auto finalDestination = destination;
        if (postProcess->active()) {
            destination = postProcess->inputTarget();
        }
#endif
#ifdef Q_OS_DARWIN
        QRhiTexture *sceneColor = color.texture;
        implementation = QStringLiteral("off");
        if (settings.temporal()) {
            const auto offset = temporalFrame["jitter"].toArray();
            const QPointF jitter =
                offset.size() == 2 ? QPointF(offset[0].toDouble(), offset[1].toDouble()) : QPointF();
            // 诊断组保留相同的运动输入与抖动，只旁路 MetalFX 本体；不能冒充正常抗锯齿。
            static const bool inputsOnly = qEnvironmentVariableIntValue("RHINE_METALFX_INPUTS_ONLY") == 1;
            static const bool useLightTemporal = qEnvironmentVariable("RHINE_METAL_TEMPORAL") == "light";
            if (inputsOnly) {
                implementation = QStringLiteral("metalfx-inputs-only");
            } else if (useLightTemporal) {
                if (!lightTemporal) {
                    lightTemporal = std::make_unique<RhineRender::MetalTemporalResolve>(rhi);
                }
                sceneColor = lightTemporal->resolve(cb, color.texture, depth, motionVectors, viewSize,
                                                    jitter, matrix(temporalFrame["projection"].toArray()),
                                                    temporalFrame["temporalReset"].toBool());
                implementation = QStringLiteral("metal-tsr-experimental");
            } else {
                if (!metalFx) {
                    metalFx = std::make_unique<RhineRender::MetalFxTemporal>(rhi);
                }
                sceneColor = metalFx->resolve(cb, color.texture, depth, motionVectors, viewSize, jitter,
                                              temporalFrame["temporalReset"].toBool());
                implementation = metalFx->active() ? QStringLiteral("metalfx-temporal")
                                                   : QStringLiteral("metalfx-unavailable");
            }
        } else if (metalFx || lightTemporal) {
            clearPostBindings();
            metalFx.reset();
            lightTemporal.reset();
        }
        if (postColor != sceneColor && !lightTemporal) {
            clearPostBindings();
            postColor = sceneColor;
        }
#endif
#ifdef Q_OS_LINUX
#ifdef Q_OS_DARWIN
        auto &binding = postBindings["final/" + QString::number(quintptr(sceneColor))];
#else
        // RHINE_WARP_SHOW=1 时最终合成改读重投影结果，用于肉眼判断拉丝。
        const bool showWarp = qEnvironmentVariableIsSet("RHINE_WARP_SHOW") && warp.texture &&
                              qEnvironmentVariableIsSet("RHINE_WARP_PROBE");
        auto &binding = postBindings[showWarp
                                         ? "final/warp/" + QString::number(quintptr(warp.texture))
                                         : QStringLiteral("final")];
#endif
#else
#ifdef Q_OS_DARWIN
        auto &binding = postBindings["final/" + QString::number(quintptr(sceneColor))];
#else
        auto &binding = postBindings["final"];
#endif
#endif
        if (!binding) {
            const auto stages =
                QRhiShaderResourceBinding::VertexStage | QRhiShaderResourceBinding::FragmentStage;
            binding = bindings(
                {QRhiShaderResourceBinding::uniformBuffer(0, stages, globalBuffer),
                 QRhiShaderResourceBinding::sampledTexture(2, QRhiShaderResourceBinding::FragmentStage,
#ifdef Q_OS_LINUX
#ifdef Q_OS_DARWIN
                                                           sceneColor,
#else
                                                           showWarp ? warp.texture : color.texture,
#endif
#else
#ifdef Q_OS_DARWIN
                                                           sceneColor,
#else
                                                           color.texture,
#endif
#endif
                                                           linear)});
        }
#ifdef Q_OS_LINUX
#ifndef Q_OS_DARWIN
        // 探针：最终合成前先产出一张重投影中间帧（默认关闭，RHINE_WARP_PROBE=1 才走）。
        warpFrame(cb, color.texture);
#endif
#endif
        cb->beginPass(destination, Qt::black, {1, 0});
        cb->setGraphicsPipeline(pipeline("finalFragment", binding, destination->renderPassDescriptor()));
        cb->setShaderResources(binding);
        const auto dimensions = destination->pixelSize();
        cb->setViewport({0, 0, float(dimensions.width()), float(dimensions.height())});
        cb->draw(3);
        ++drawCalls;
        cb->endPass();
#ifndef Q_OS_DARWIN
        if (postProcess->active()) {
            postProcess->resolve(cb, finalDestination, motionInputs);
        }
#endif
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
    }
    /** 主渲染已经输出运动矢量，这里只把本帧输入交给 FG 宿主（不再有第二趟几何）。 */
    void publishMotionInputs(const QJsonObject &frame) {
        RhineFg::FrameInputs inputs;
        inputs.depth = depth;
        inputs.motionVectors = motionVectors;
        inputs.renderSize = size;
        inputs.displaySize = viewSize;
        const auto jitter = frame["jitter"].toArray();
        inputs.jitter =
            jitter.size() == 2 ? QPointF(jitter[0].toDouble(), jitter[1].toDouble()) : QPointF();
        inputs.reset = frame["temporalReset"].toBool();
        inputs.frameTimeMs = frameClock.isValid() ? float(frameClock.nsecsElapsed()) / 1e6f : 16.6667f;
        frameClock.start();
        const auto projection = matrix(frame["projection"].toArray());
        const float c = projection(2, 2);
        const float translation = projection(2, 3);
        if (std::abs(c - 1.f) > 1e-6f && std::abs(c + 1.f) > 1e-6f) {
            inputs.nearPlane = translation / (c - 1.f);
            inputs.farPlane = translation / (c + 1.f);
        }
        inputs.fovYRadians = 2.f * std::atan(1.f / projection(1, 1));
#ifdef Q_OS_DARWIN
        if (frameInputs) {
            inputs.serial = frameInputs->serial + 1;
            *frameInputs = inputs;
        }
#else
        // Linux 的后处理与插帧宿主共用本次 MRT 的深度和运动矢量。
        motionInputs = inputs;
        RhineFg::publish(motionInputs);
#endif
#endif
    }
    /** 同一份几何生成深度和运动矢量，供时域处理与呈现层使用。 */
    void velocityPass(QRhiCommandBuffer *cb, const QList<Draw> &draws, const QJsonObject &frame, QPointF jitter) {
#ifdef Q_OS_DARWIN
        const bool required =
            settings.temporal() || settings.frameGeneration();
#else
        auto frameInputs = &motionInputs;
        const bool required = postProcess->needsMotion();
#endif
        if (!required) {
            motion.reset();
            if (frameInputs) {
                const auto serial = frameInputs->serial;
                *frameInputs = {};
                frameInputs->serial = serial;
            }
            return;
        }
        if (!motion) {
            motion = std::make_unique<RhineRender::MotionPass>(rhi, sampleCount == 1 && sizedDepthStore ? depth : nullptr);
        }
        QList<RhineRender::MotionDraw> inputs;
        const auto selectedCell = frame["stats"].toObject()["selectedCell"].toObject();
        for (const auto &draw : draws) {
            const auto &data = draw.data;
            if (data["shadowOnly"].toBool() || !draw.writesSurfaceDepth()) {
                continue;
            }
            const int id = data["id"].toInt();
            const auto native = nativeBuffers.constFind(id);
            const auto ids = RhineRender::motionInstanceIds(data,
                native == nativeBuffers.constEnd() ? QVector<quint32>{} : native->ids, selectedCell);
            inputs.append({id, draw.vertices, draw.indices, matrixBytes(data), draw.start,
                           draw.count, data["count"].toInt(), data["side"].toInt() == 2, ids});
        }
        motion->render(cb, size, frame, jitter, inputs, frameInputs, viewSize);
#ifndef Q_OS_DARWIN
        RhineFg::publish(motionInputs);
#endif
    }
    /**
     * 在同一场景通道绘制不透明几何与透明叠加层，再合成。
     * 帧数据和原生矩阵只读；临时绑定与实例缓冲区必须活到本帧命令提交结束。
     */
    void render(QRhiCommandBuffer *cb, QJsonObject frame, QSize dimensions, QJsonObject item, QImage cover,
                QRhiRenderTarget *finalTarget = nullptr, const Engine::MusicTextures &musicTextures = {}) {
        static const bool traceCpu = qEnvironmentVariableIntValue("RHINE_SCENE_CPU_TRACE") > 0;
        QElapsedTimer traceClock;
        qint64 traceLast = 0;
        if (traceCpu) {
            traceClock.start();
        }
        const auto markCpu = [&] {
            if (!traceCpu) {
                return 0.;
            }
            const auto now = traceClock.nsecsElapsed();
            return double(now - std::exchange(traceLast, now)) / 1e6;
        };
        const auto initialPipelines = pipelinesLive;
        const auto initialPool = instancePool.buffer;
        transient.clear();
#ifdef Q_OS_DARWIN
        temporalFrame = frame;
#endif
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
        motionSelectedCell = frame["stats"].toObject()["selectedCell"].toObject();
#endif
        if (qEnvironmentVariableIsSet("RHINE_DEBUG_DRAWS")) {
            qWarning("scene render mode=%s size=%dx%d", qPrintable(frame["mode"].toString()),
                     dimensions.width(), dimensions.height());
        }
        if (!updates) {
            updates = rhi->nextResourceUpdateBatch();
        }
        resize(dimensions, !finalTarget);
#ifdef Q_OS_LINUX
        QElapsedTimer dbgPre;
        dbgPre.start();
#endif
#ifndef Q_OS_DARWIN
        postProcess->prepare(size, viewSize, frame);
#endif
#ifdef Q_OS_LINUX
        const double dbgPostMs = double(dbgPre.nsecsElapsed()) / 1e6;
        dbgPre.restart();
#endif
        const auto jitter = rasterJitter(frame);
        auto g = globals(frame, jitter);
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
        // 速度用未抖动 VP（光栅位置仍带抖动），口径与 motion.vert 一致。
#ifdef Q_OS_DARWIN
        if (frame["temporalReset"].toBool()) {
            metalHistory.reset();
        }
#else
        if (frame["temporalReset"].toBool()) {
            previousInstanceMatrices.clear();
            previousInstanceBlocks.clear();
            motionHistoryValid = false;
        }
#endif
        const auto unjitteredVp = matrix(frame["projection"].toArray()) * matrix(frame["view"].toArray());
        g.currentViewProjection = PackedMatrix(unjitteredVp);
#ifdef Q_OS_DARWIN
        g.previousViewProjection = PackedMatrix(metalHistory.valid() ? metalHistory.viewProjection()
                                                                      : unjitteredVp);
#else
        g.previousViewProjection =
            motionHistoryValid ? PackedMatrix(previousViewProjection) : PackedMatrix(unjitteredVp);
#endif
#endif
        if (!glassAtlas) {
            // 原莱茵主题保持原有全局 UBO 提交时机不变。
            updates->updateDynamicBuffer(globalBuffer, 0, sizeof(g), &g);
        }
        const double setupMs = markCpu();
        ++generation;
        // 帧号先递增：updateMusic 里的"准入→换绑"样本靠它算帧差。成品回收则移到需求
        // 更新之后（见下），否则本帧会先绑一张随即被撤销的封面，下一帧再换回去。
        ++frameIndex;
        // 每帧重置 arena：实例数据按帧重建，偏移从 0 开始。
        activeTextureKeys.clear();
        const auto currentMusicKey = item["key"].toString("empty");
        activeTextureKeys.insert(currentMusicKey);
        for (auto it = musicTextures.begin(); it != musicTextures.end(); ++it) {
            // 透明主题归位唱片在淡出期间仍需保留各自封面纹理，不能提前回收。
            activeTextureKeys.insert(it.key());
        }
        // B02/B03：先更新身份与有效需求，再消费在途结果与上传队列。顺序反了的话，
        // 本帧会先绑上一张即将被撤销的封面，下一帧再换回去——肉眼就是闪一下。
        // 恢复图形设备时只还原"已准入且确实缺纹理"的旧唱片：路过的条目永远不补资源。
        admittedKeysThisFrame = gatedKeysThisFrame = 0;
        labelDemands.clear();
        labelUploadedThisFrame = false;
        const bool currentAdmitted = musicTextures.value(currentMusicKey).admitted;
        if (!glassAtlas && !currentMusicKey.isEmpty() && (currentAdmitted || referenceRender)) {
            updateLabel(currentMusicKey, item);
        }
        for (auto it = musicTextures.begin(); it != musicTextures.end(); ++it) {
            if (it->admitted) {
                ++admittedKeysThisFrame;
            } else {
                ++gatedKeysThisFrame;
            }
            if (it.key() == currentMusicKey || it->item.isEmpty()) {
                continue;
            }
            if (!glassAtlas && it->admitted) {
                if (!labels.contains(it.key())) {
                    updateLabel(it.key(), it->item);
                    updateMusic(it->item, it->cover, true);
                }
            }
        }
        updateMusic(item, cover, currentAdmitted);
        pruneCoverDemands();
        drainCoverPrep();
        const double coversMs = markCpu();
#ifdef Q_OS_LINUX
        const double dbgTexMs = double(dbgPre.nsecsElapsed()) / 1e6;
        dbgPre.restart();
#endif
        // 开场抽出的就是详情主体，跨模式时保持同一套玻璃、主光和实例状态。
        const auto mode = frame["mode"].toString();
        viewerMode = frame["viewer"].toBool();
        detailMode = mode == "detail" || mode == "boot" || viewerMode;
        const bool archiveScene = mode == "archive" && frame.contains("archiveOverview") &&
                                  !frame["mobileHud"].toBool();
        archiveTextTime = archiveTextClock.elapsed();
        const bool reducedMotion = frame["archiveSpineReducedMotion"].toBool();
        updateArchiveIndex(frame["archiveIndexItems"].toArray(), archiveScene);
        updateArchiveHud(frame["archiveHudLabels"].toArray());
        updateArchiveHudReveal(referenceRender || reducedMotion);
        const double archiveLabelsMs = markCpu();
        if (archiveScene) {
            initializeArchiveSpines();
        }
        updateArchiveSpines(frame["archiveSpines"].toArray(), reducedMotion);
        const double archiveSpinesMs = markCpu();
        if (glassAtlas) {
            updateGlassLighting(g, frame);
            updates->updateDynamicBuffer(globalBuffer, 0, sizeof(g), &g);
        }
        auto draws = musicDraws(frame);
#ifdef Q_OS_LINUX
        // C01：把"改写 draw 对象（musicDraws）"和"装配成 Draw（prepare）"分开计时。
        // 混在一起时无法判断返回路径变慢是 draw 数变多，还是单项成本变高。
        const double dbgMusicMs = double(dbgPre.nsecsElapsed()) / 1e6;
        dbgPre.restart();
        const int dbgParts = int(draws.size());
        const int dbgReturning = int(frame["returningMusicKeys"].toArray().size());
        const double dbgReturningAge = frame["returningAgeMax"].toDouble();
#endif
        // E05b：布局身份（是否动态偏移 arena / 是否紧凑实例）变了才需要重做 surface 管线；
        // arena 换 buffer 不再触发重建。
        if (layoutOnlyPipelines) {
            const auto signature = RhineRender::pipelineLayoutSignature(
                uniformArena && materialArena.buffer != nullptr, compactInstances);
            if (!surfaceLayoutValid || RhineRender::pipelineRebuildRequired(surfaceLayoutSignature, signature)) {
                clearPipelines();
                surfaceLayoutSignature = signature;
                surfaceLayoutValid = true;
            }
        }
        // E03：直写映射的生命周期收进 prepare()——容量规划→开始映射→写满→收尾，
        // 不再由调用方在 prepare 外面包一层（那层包在 ensureMaterialArena 之前）。
        auto data = prepare(draws, mode == "detail" || mode == "boot");
        const double prepareMs = markCpu();
#ifdef Q_OS_LINUX
        const double dbgListMs = double(dbgPre.nsecsElapsed()) / 1e6;
        int dbgInstances = 0;
        for (const auto &entry : data) {
            dbgInstances += entry.data["count"].toInt();
        }
        // 排障计时：把"构建 draw 列表"与"命令录制"分开量，只统计不改行为。
        static QElapsedTimer dbgClock;
        static double dbgBuild = 0, dbgRecord = 0;
        static double dbgPostSum = 0, dbgTexSum = 0, dbgListSum = 0, dbgMusicSum = 0;
        static double dbgMusicMax = 0;
        // 峰值比均值更能说明卡顿：20 帧均值会把一次 30 ms 的上传摊成 1.5 ms。
        static double dbgTexMax = 0, dbgListMax = 0, dbgBuildMax = 0, dbgRecordMax = 0;
        static int dbgFrames = 0;
        static int dbgDraws = 0;
        dbgClock.start();
#endif
        if (qEnvironmentVariableIsSet("RHINE_DEBUG_DRAWS")) {
            for (const auto &draw : data) {
                std::fprintf(
                    stderr, "draw #%02d %-26s mesh=%d type=%.0f side=%.0f opacity=%.2f transparent=%d\n",
                    draw.data["debugIndex"].toInt(), qPrintable(draw.data["name"].toString()),
                    draw.data["mesh"].toInt(), draw.material.flags.x(), draw.data["side"].toDouble(),
                    draw.data["opacity"].toDouble(), draw.data["transparent"].toBool() ? 1 : 0);
            }
            std::fflush(stderr);
        }
        for (auto it = materials.begin(); it != materials.end();) {
            if (it->used != generation) {
                retire(it->bindings);
                retire(it->uniform.buffer);
                it = materials.erase(it);
            } else {
                ++it;
            }
        }
        pruneMaterialBindings();
        for (auto it = instances.begin(); it != instances.end();) {
            if (it->used != generation) {
                retire(it->buffer);
                it = instances.erase(it);
            } else {
                ++it;
            }
        }
        QList<Draw> opaque;
        QList<Draw> transparent;
        for (const auto &draw : data) {
            if (draw.data["shadowOnly"].toBool()) {
                continue;
            }
            if (draw.data["transparent"].toBool()) {
                transparent.append(draw);
            } else {
                opaque.append(draw);
            }
        }
        const auto sort = [](auto &draws) {
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
            if (draws.size() < 2) {
                return;
            }
            // order 预取：原实现把 QJsonObject 查找放进比较器，每次比较做两次哈希查找，
            // n log n 次比较就是几千次/帧。这里每个 draw 只查一次，再按索引稳定排序。
            QList<int> keys;
            keys.reserve(draws.size());
            for (const auto &draw : draws) {
                keys.append(draw.data["order"].toInt());
            }
            QList<int> order;
            order.resize(draws.size());
            for (int i = 0; i < order.size(); ++i) {
                order[i] = i;
            }
            std::stable_sort(order.begin(), order.end(), [&keys](int first, int second) {
                return keys[first] < keys[second];
#else
            std::stable_sort(draws.begin(), draws.end(), [](const auto &first, const auto &second) {
                return first.data["order"].toInt() < second.data["order"].toInt();
#endif
            });
#if defined(Q_OS_LINUX) || defined(Q_OS_DARWIN)
            QList<Draw> sorted;
            sorted.reserve(draws.size());
            for (int index : order) {
                sorted.append(draws[index]);
            }
            draws = sorted;
#endif
        };
        sort(opaque);
        sort(transparent);
        if (frame["batchDraws"].toBool(true)) {
            opaque = batchDraws(opaque);
        }
        for (auto it = batchInstances.begin(); it != batchInstances.end();) {
            if (it->used != generation) {
                retire(it->buffer);
                it = batchInstances.erase(it);
            } else {
                ++it;
            }
        }
        // E03：两个列表一起规划、一次扩容、一次提交镜像；游标每帧归零，偏移不与上一帧复用。
        poolInstances(opaque, transparent);
        const double batchMs = markCpu();
#ifdef Q_OS_LINUX
        const QRhiBuffer *arenaBuffer = nullptr;
#endif
        submitResourceUpdates(cb);
        const auto background = vector(frame["background"]);
        if (vkProbe) {
            ++vkWindow.passes;
            // D04：按本次目标实际的 store 策略记账，不再假设"总是保留"。
            if (sizedDepthStore) {
                ++vkWindow.depthStorePasses;
            } else {
                ++vkWindow.depthDiscardPasses;
            }
        }
        cb->beginPass(color.rt, QColor::fromRgbF(background.x(), background.y(), background.z()), {1, 0});
#ifdef Q_OS_DARWIN
        if (motionTarget && frame["mobileHud"].toBool()) {
            // beginPass 的同一清屏色也会落到速度附件；空白背景必须是零位移。
            // 保持主颜色和深度不变，在当前 pass 内只归零第二个颜色附件。
            auto &clearBinding = postBindings["clearMotion"];
            if (!clearBinding) {
                const auto stages =
                    QRhiShaderResourceBinding::VertexStage | QRhiShaderResourceBinding::FragmentStage;
                clearBinding = bindings({QRhiShaderResourceBinding::uniformBuffer(0, stages, globalBuffer)});
            }
            cb->setGraphicsPipeline(pipeline("clearMotion", clearBinding, color.rp));
            cb->setShaderResources(clearBinding);
            cb->setViewport({0, 0, float(size.width()), float(size.height())});
            cb->draw(3);
            ++drawCalls;
        }
#endif

#ifdef Q_OS_LINUX
        const double dbgBuildMs = double(dbgClock.nsecsElapsed()) / 1e6;
        QElapsedTimer dbgRecordClock;
        dbgRecordClock.start();
#endif
        const double beginPassMs = markCpu();
        geometry(cb, opaque, color.rp);
        geometry(cb, transparent, color.rp);
#ifdef Q_OS_LINUX
        dbgPostSum += dbgPostMs;
        dbgTexSum += dbgTexMs;
        dbgListSum += dbgListMs;
        dbgMusicSum += dbgMusicMs;
        dbgMusicMax = std::max(dbgMusicMax, dbgMusicMs);
        dbgBuild += dbgBuildMs;
        dbgRecord += double(dbgRecordClock.nsecsElapsed()) / 1e6;
        dbgTexMax = std::max(dbgTexMax, dbgTexMs);
        dbgListMax = std::max(dbgListMax, dbgListMs);
        dbgBuildMax = std::max(dbgBuildMax, dbgBuildMs);
        dbgRecordMax = std::max(dbgRecordMax, double(dbgRecordClock.nsecsElapsed()) / 1e6);
        if (++dbgFrames >= 20 && qEnvironmentVariableIsSet("RHINE_FG_DIAG")) {
            // C01：同一窗口、总量除以次数；draws/实例/归位卡片一并记账，用来区分
            // "返回滚动 draw 变多"和"每个 draw 变贵"。
            qWarning("3D内部(%d 帧): 后处理 %.1f  纹理 %.1f/峰%.1f  draw改写 %.1f/峰%.1f  "
                     "装配 %.1f/峰%.1f  构建 %.1f/峰%.1f  录制 %.1f/峰%.1f ms | "
                     "draws %d 部件 %d 实例 %d 归位 %d(最老 %.2fs)",
                     dbgFrames, dbgPostSum / dbgFrames, dbgTexSum / dbgFrames, dbgTexMax,
                     dbgMusicSum / dbgFrames, dbgMusicMax, dbgListSum / dbgFrames, dbgListMax,
                     dbgBuild / dbgFrames, dbgBuildMax, dbgRecord / dbgFrames, dbgRecordMax,
                     int(draws.size()), dbgParts, dbgInstances, dbgReturning, dbgReturningAge);
            dbgBuild = dbgRecord = 0;
            dbgPostSum = dbgTexSum = dbgListSum = dbgMusicSum = 0;
            dbgTexMax = dbgListMax = dbgBuildMax = dbgRecordMax = dbgMusicMax = 0;
            dbgFrames = 0;
        }
#endif
        const double geometryMs = markCpu();
        cb->endPass();
        const double endPassMs = markCpu();
        if (memoryProbe && ++memoryFrames >= 20) {
            memoryFrames = 0;
            qInfo().noquote() << RhineRender::formatMemoryLine(memorySample());
        }
        if (vkProbe) {
            vkWindow.srbCreates = bindingCreations - vkCreatesMark;
            vkCreatesMark = bindingCreations;
            if (++vkFrames >= 120) {
                const auto live = vulkanLive();
                qInfo().noquote() << RhineRender::formatVulkanResourceLine(vkWindow, live, vkFrames);
                qInfo().noquote() << RhineRender::formatVulkanConfigLine(vulkanConfig());
                vkWindow.clear();
                vkFrames = 0;
            }
        }
#ifdef Q_OS_DARWIN
        publishMotionInputs(frame);
        if (motionTarget) {
            SceneDrawBuffers currentTransforms;
            currentTransforms.reserve(data.size());
            for (const auto &draw : data) {
                const int drawId = draw.data["id"].toInt();
                SceneDrawData transforms;
                transforms.matrices = matrixBytes(draw.data);
                const auto native = nativeBuffers.constFind(drawId);
                const QVector<quint32> nativeIds = native != nativeBuffers.constEnd()
                                                       ? native->ids
                                                       : QVector<quint32>();
                transforms.ids = RhineRender::motionInstanceIds(draw.data, nativeIds, motionSelectedCell);
                currentTransforms.insert(drawId, std::move(transforms));
            }
            metalHistory.commit(currentTransforms, matrix(frame["view"].toArray()),
                                matrix(frame["projection"].toArray()));
        }
#elif defined(Q_OS_LINUX)
        // 运动矢量已随主渲染输出（MRT），这里只发布输入并保存上一帧状态。
        publishMotionInputs(frame);
        previousViewProjection = unjitteredVp;
        previousInstanceMatrices.clear();
        previousInstanceBlocks.clear();
        // 没有运动矢量附件时（AA 模式让路或 FG 关闭）previousModel 根本没人读，
        // 每帧上千条记录纯属开销，直接跳过。重新分配目标一定会走 resize()，
        // 那里已经清空历史，所以不会跨目标重建复用旧矩阵。
        if (motionTarget) {
            for (const auto &draw : data) {
                const int drawId = draw.data["id"].toInt();
                // 整块字节始终按 draw 记一份：旧路径要按上一帧的下标取矩阵，只有它保得住顺序。
                const auto bytes = matrixBytes(draw.data);
                previousInstanceBlocks.insert(drawId, bytes);
                const auto native = nativeBuffers.constFind(drawId);
                const auto ids = RhineRender::motionInstanceIds(draw.data,
                    native == nativeBuffers.constEnd() ? QVector<quint32>{} : native->ids, motionSelectedCell);
                if (ids.isEmpty()) {
                    continue;  // 没有实例 id 的 draw（地台）下一帧只能走平移列配对。
                }
                PackedMatrix previous;
                for (int index = 0; index < int(ids.size()); ++index) {
                    if ((index + 1) * 64 > bytes.size()) {
                        break;
                    }
                    memcpy(previous.elements, bytes.constData() + index * 64, sizeof(previous.elements));
                    previousInstanceMatrices.insert(quint64(quint32(drawId)) << 32 | quint64(ids[index]),
                                                    previous);
                }
            }
        }
        motionHistoryValid = true;
        // 配对探针：每 120 帧一行，说明这一帧到底有多少实例是按 id 配上的、
        // 退回平移列配上的、以及完全没配上（速度按 0 处理）的。
        // 静止画面下应当全部是"按 id"；滚动时允许回退计数短暂占多数。
        static const bool motionProbe = qEnvironmentVariableIntValue("RHINE_MOTION_PROBE") == 1;
        if (motionProbe && ++motionProbeFrames >= 120) {
            qInfo().noquote() << "运动矢量配对: 按 id" << qint64(motionByIdHits) << "| 平移列回退"
                              << qint64(motionFallbackHits) << "| 未配对" << qint64(motionMisses)
                              << "| MRT" << (motionTarget ? "开" : "关");
            motionProbeFrames = 0;
            motionByIdHits = motionFallbackHits = motionMisses = 0;
        }
#else
        velocityPass(cb, data, frame, jitter);
#endif
        composite(cb, finalTarget ? finalTarget : target.rt);
        const double compositeMs = markCpu();
        if (traceCpu && traceLast >= 7'000'000) {
            qInfo("scene_cpu epoch=%lld frame=%d total=%.3f setup=%.3f covers=%.3f labels=%.3f "
                  "spines=%.3f prepare=%.3f batch=%.3f begin=%.3f geometry=%.3f end=%.3f composite=%.3f "
                  "pipelines=%lld poolChanged=%d draws=%lld overview=%.4f",
                  static_cast<long long>(QDateTime::currentMSecsSinceEpoch()), frameIndex, traceLast / 1e6,
                  setupMs, coversMs, archiveLabelsMs, archiveSpinesMs, prepareMs, batchMs, beginPassMs,
                  geometryMs, endPassMs, compositeMs, static_cast<long long>(pipelinesLive) -
                      static_cast<long long>(initialPipelines),
                  int(initialPool != instancePool.buffer), static_cast<long long>(data.size()),
                  frame["archiveOverview"].toDouble());
        }
    }
};
class ItemRenderer : public QQuickRhiItemRenderer {
    Engine *backend = nullptr;
    QQuickWindow *sceneWindow = nullptr;
    bool startupSceneReported = false;
    bool synchronizedFrozen = false;
    RhineRender::SceneSyncSignature renderedSync;
    QRhiRenderTarget *renderedTarget = nullptr;
#ifdef Q_OS_WIN
    bool bootWarmupDeferred = false;
#endif
    QSize renderedSize;
#ifdef Q_OS_MACOS
    QRhi *capabilityDevice = nullptr;
    Engine *capabilityEngine = nullptr;
    bool hasOrigin = false;
    double lastOrigin = 0;
    RhineRender::FrameGenerationHistory generationHistory;
    std::unique_ptr<RhineRender::MetalFramePresentation> presentation;
    RhineRender::MetalFrameGenerationBudget generationBudget;
    double refreshHz = 0.;
    bool sourceAnimating = false;
    bool capabilityKnown = false;
    bool capabilityAvailable = false;
    QString capabilityReason;
    QElapsedTimer statsClock;
    bool statsPublished = false;
    bool statsActive = false;
#endif
    std::unique_ptr<Renderer> renderer;
    QJsonObject frame, item;
    SceneDrawBuffers buffers;
    Engine::MusicTextures musicTextures;
    QList<QJsonObject> labelNeighbors;
    QHash<QString, QColor> archiveSpineColors;
    QImage cover;
    QString root;
    /// C03：上一次同步用的签名。签名不变就复用上一份快照，免得为了 HUD 变化重画一层时
    /// 把同一份场景快照再拷一遍、再 detach 两次。
    RhineRender::SceneSyncSignature cachedSync;

    void reportStartupSceneAfterSubmission() {
        if (startupSceneReported || !sceneWindow || renderer->updates) {
            return;
        }
        // This signal also fires for the offscreen scene used by the custom present loop.
        startupSceneReported = true;
        QObject::connect(sceneWindow, &QQuickWindow::afterFrameEnd, backend, &Engine::startupScenePrepared,
                         Qt::ConnectionType(Qt::QueuedConnection | Qt::SingleShotConnection));
    }

  public:
    ~ItemRenderer() override {
        if (backend) {
            backend->recordResourceRelease();
        }
    }
    void synchronize(QQuickRhiItem *value) override {
        CrashRenderScope diagnosticScope("scene.synchronize");
        // 同步耗时在所有平台都上报
        QElapsedTimer syncTimer;
        syncTimer.start();
        auto scene = static_cast<RhiScene *>(value);
        auto engine = scene->engine();
#ifdef Q_OS_MACOS
        if (backend != engine) {
            presentation.reset();
            generationBudget = {};
        }
#endif
        const bool engineChanged = backend != engine;
        if (engineChanged || sceneWindow != scene->window()) {
            sceneWindow = scene->window();
            startupSceneReported = false;
        }
#ifdef Q_OS_WIN
        if (engineChanged) {
            renderedTarget = nullptr;
            cachedSync = {};
            if (renderer) {
                renderer->setCoverCompletionReceiver(engine);
            }
        }
#else
        const bool wasFrozen = synchronizedFrozen;
        if (renderer && engineChanged && wasFrozen) {
            renderer->setCoverCompletionReceiver(nullptr);
        }
#endif
        backend = engine;
        if (engine) {
#ifndef Q_OS_WIN
            synchronizedFrozen = engine->sceneLayerFrozen();
            if (renderer && (engineChanged || synchronizedFrozen != wasFrozen)) {
                renderer->setCoverCompletionReceiver(synchronizedFrozen ? engine : nullptr);
            }
#endif
#ifdef Q_OS_MACOS
            const auto *screen = value->window() ? value->window()->screen() : nullptr;
            refreshHz = screen ? screen->refreshRate() : 0.;
            sourceAnimating = !engine->performance().value("idle").toBool();
            // 提前探测 MetalFX 补帧能力：设置页需要知道开关是否可点，不能等到首帧场景渲染。
            if (rhi() && !presentation) {
                presentation = std::make_unique<RhineRender::MetalFramePresentation>(rhi());
            }
            if (presentation) {
                const bool available = presentation->supported();
                const QString reason =
                    available ? QString() : presentation->telemetry().value("fgError").toString();
                if (!capabilityKnown || available != capabilityAvailable || reason != capabilityReason) {
                    capabilityKnown = true;
                    capabilityAvailable = available;
                    capabilityReason = reason;
                    QMetaObject::invokeMethod(
                        backend,
                        [target = backend, available, reason] {
                            target->publishFrameGenerationCapability(available, reason);
                        },
                        Qt::QueuedConnection);
                }
                engine->renderConfiguration.setNativeInterpolationAvailable(available);
            }
            if (rhi() && (capabilityDevice != rhi() || capabilityEngine != engine)) {
                const bool temporalAvailable = RhineRender::MetalFxTemporal::supported(rhi());
                engine->renderConfiguration.setNativeTemporalAvailable(temporalAvailable);
                RhineFg::capabilityMutable().temporalAvailable = temporalAvailable;
                capabilityDevice = rhi();
                capabilityEngine = engine;
            }
#endif
            const RhineRender::SceneSyncSignature signature{engine->sceneRevision(),
                                                            engine->geometryRevision(),
                                                            scene->lightingEnabled()};
            if (!RhineRender::sceneSyncReusable(cachedSync, signature)) {
                frame = engine->frame();
                frame["opticalLightEnabled"] = signature.lighting;
                frame["geometryRevision"] = double(signature.geometryRevision);
                buffers = engine->drawBuffers();
                item = engine->current();
                labelNeighbors = engine->scene.archiveLabelNeighbors();
                cover = engine->cover();
                root = engine->root();
                cachedSync = signature;
#ifdef Q_OS_WIN
                musicTextures = engine->musicTextures();
                archiveSpineColors = engine->archiveSpineColors();
#endif
            }
#ifndef Q_OS_WIN
            musicTextures = engine->musicTextures();
            archiveSpineColors = engine->archiveSpineColors();
#endif
            // C04：这一份快照已经被取走。只写原子序号，队列回调在主线程恢复节拍。
            engine->noteSceneConsumed(engine->sceneRevision());
            // C01：自定义同步耗时（复制帧／缓冲区／纹理快照）单独上报。
            engine->recordSceneSync(double(syncTimer.nsecsElapsed()) / 1e6);
        }
    }
    void initialize(QRhiCommandBuffer *) override {
        CrashRenderScope diagnosticScope("scene.initialize");
        renderedTarget = nullptr;
        if (renderer && renderer->rhi != rhi()) {
            renderer.reset();
#ifdef Q_OS_MACOS
            presentation.reset();
#endif
        }
    }
    void render(QRhiCommandBuffer *cb) override {
        CrashRenderScope diagnosticScope("scene.render");
        if (!backend) {
            return;
        }
        // renderer 的 update() 会在没有 GUI 同步的情况下再次进入这里，包括 item 已隐藏时。
        const auto layer = backend->sceneLayer();
        if (layer == Engine::SceneLayer::Hidden) {
#ifdef Q_OS_MACOS
            if (presentation) {
                presentation->suspend();
            }
#endif
            return;
        }
#ifdef Q_OS_WIN
        // Qt Quick can composite this item's texture while repainting only the HUD.
        // Resource completions and temporal convergence each publish their own scene revision.
        const bool mayReuse = true;
#else
        const bool sceneFrozen = layer == Engine::SceneLayer::Frozen;
        const bool mayReuse = sceneFrozen;
#endif
        if (mayReuse && renderedTarget == renderTarget() && renderedSize == renderTarget()->pixelSize() &&
            RhineRender::sceneSyncReusable(renderedSync, cachedSync)) {
            return;
        }
        if (qEnvironmentVariableIsSet("RHINE_DEBUG_DRAWS")) {
            std::fprintf(stderr, "scene item render empty=%d mode=%s time=%.2f\n", frame.isEmpty() ? 1 : 0,
                         qPrintable(frame["mode"].toString()), frame["time"].toDouble());
            std::fflush(stderr);
        }
        // 系统可能先请求绘制再生成首帧，相机未就绪时只清空目标，禁止读取空矩阵。
        const bool cameraReady = frame.value("projection").toArray().size() == 16 &&
                                 frame.value("aoProjection").toArray().size() == 16 &&
                                 frame.value("view").toArray().size() == 16;
        const bool waitingForBootGeometry =
            frame.value("mode") == "boot" && frame.value("time").toDouble() < 21.9;
        const auto clearTarget = [&] {
            cb->beginPass(renderTarget(), Qt::transparent, {1, 0});
            cb->endPass();
#ifdef Q_OS_WIN
            renderedSync = cachedSync;
            renderedTarget = renderTarget();
            renderedSize = renderedTarget->pixelSize();
#endif
        };
        if (!cameraReady) {
            clearTarget();
            return;
        }
#ifdef Q_OS_WIN
        if (waitingForBootGeometry && !renderer && !bootWarmupDeferred) {
            // Present the initial HUD frame before the render thread loads the static scene assets.
            bootWarmupDeferred = true;
            clearTarget();
            QMetaObject::invokeMethod(backend, "requestSceneContent", Qt::QueuedConnection);
            return;
        }
#else
        if (waitingForBootGeometry) {
            clearTarget();
            return;
        }
#endif
        const bool glassCase = frame["glassCase"].toBool();
        if (renderer && (renderer->glassSpineMesh >= 0) != glassCase) {
#ifdef Q_OS_MACOS
            if (presentation) {
                presentation->suspend();
                presentation->resetHistory(cachedSync.revision);
            }
#endif
#ifdef Q_OS_DARWIN
            backend->metalFxInputs = {};
#else
            RhineFg::publish(RhineFg::FrameInputs{});
#endif
            renderer.reset();
        }
        const bool creatingRenderer = !renderer;
        if (creatingRenderer) {
            CrashRenderScope resourceScope("scene.resources.create");
            renderer = std::make_unique<Renderer>(root, rhi(), glassCase);
#ifdef Q_OS_WIN
            renderer->setCoverCompletionReceiver(backend);
#else
            if (sceneFrozen) {
                renderer->setCoverCompletionReceiver(backend);
            }
#endif
        }
#ifdef Q_OS_WIN
        if (waitingForBootGeometry) {
            // Upload immutable meshes and textures on the same QRhi before the boot camera starts.
            // Keep the boot scene transparent and leave graph and temporal state to the first draw.
            CrashRenderScope uploadScope("scene.boot.upload");
            renderer->submitResourceUpdates(cb);
            if (creatingRenderer && qEnvironmentVariableIntValue("RHINE_STARTUP_TRACE") > 0) {
                qInfo("startup_render event=prepared boot_time=%.3f", frame.value("time").toDouble());
            }
            clearTarget();
            reportStartupSceneAfterSubmission();
            return;
        }
#endif
#ifdef Q_OS_MACOS
        backend->renderConfiguration.setNativeInterpolationAvailable(presentation &&
                                                                     presentation->supported());
#endif
#ifdef Q_OS_DARWIN
        renderer->settings = backend->renderConfiguration.snapshot();
        const bool generationRequested = renderer->settings.interpolation;
#ifdef Q_OS_MACOS
        const bool generationWanted = renderer->settings.frameGeneration();
        generationBudget.configure(renderer->settings.revision, renderTarget()->pixelSize(), refreshHz);
        const bool generationBudgetExceeded = generationWanted && generationBudget.blocked();
        if (generationBudgetExceeded) {
            // 仅改变渲染线程的配置副本，释放只服务于插帧的运动矢量与深度附件。
            renderer->settings.interpolation = false;
        }
#endif
        renderer->frameInputs = &backend->metalFxInputs;
        const auto previousTemporalBindings =
            renderer->lightTemporal ? renderer->lightTemporal->bindingCreations : 0;
        const auto previousTemporalDraws = renderer->lightTemporal ? renderer->lightTemporal->drawCalls : 0;
#endif
        renderer->nativeBuffers = buffers;
        renderer->archiveSpineColors = archiveSpineColors;
        const auto previousBindings = renderer->bindingCreations;
        const auto previousUploads = renderer->coverUploads;
        const auto previousDrawCalls = renderer->drawCalls;
#ifndef Q_OS_DARWIN
        const auto previousPostBindings = renderer->postProcess->bindingCreations;
        const auto previousPostDraws = renderer->postProcess->drawCalls;
#endif
#ifdef Q_OS_MACOS
        // 原点、曲目、布局或封面变化都要隔离补帧历史。
        const auto origin = frame.value("stats").toObject().value("coordinateOrigin");
        bool originReset = false;
        if (origin.isDouble()) {
            originReset = hasOrigin && origin.toDouble() != lastOrigin;
            lastOrigin = origin.toDouble();
            hasOrigin = true;
        }
        const bool contextReset = generationHistory.update(frame, item, cover.cacheKey());
        const bool reset = frame.value("temporalReset").toBool() || originReset || contextReset;
        QJsonObject submitted = frame;
        if (reset) {
            submitted["temporalReset"] = true;
        }
        const bool useGeneration =
            !sceneFrozen && renderer->settings.frameGeneration() && presentation && presentation->supported();
        bool renderedReal = true;
        if (useGeneration && presentation->asynchronous()) {
            if (reset) {
                presentation->resetHistory(cachedSync.revision);
            }
            auto realTarget = presentation->realTarget(renderTarget(), renderer->settings.revision);
            const int slot = presentation->reserveSource(
                renderer->settings.renderSize(renderTarget()->pixelSize()), cachedSync.revision);
            renderedReal = slot >= 0;
            if (renderedReal) {
                renderer->render(cb, submitted, renderTarget()->pixelSize(), item, cover, realTarget,
                                 musicTextures);
                presentation->captureSource(cb, slot, backend->metalFxInputs);
            }
            if (presentation->asyncAvailable()) {
                presentation->presentAsync(cb, renderTarget());
                if ((sourceAnimating || presentation->hasWork()) &&
                    backend->sceneLayer() == Engine::SceneLayer::Live) {
                    update();
                }
            } else {
                renderer->render(cb, submitted, renderTarget()->pixelSize(), item, cover, renderTarget(),
                                 musicTextures);
                renderedReal = true;
            }
        } else if (useGeneration) {
            const bool reuseReal = presentation->takeReal(renderTarget(), renderer->settings.revision, reset);
            renderedReal = !reuseReal;
            if (renderedReal) {
                auto realTarget = presentation->realTarget(renderTarget(), renderer->settings.revision);
                renderer->render(cb, submitted, renderTarget()->pixelSize(), item, cover, realTarget,
                                 musicTextures);
                static const bool linkScaler = qEnvironmentVariable("RHINE_METAL_FG_LINK_SCALER") == "on";
                presentation->generate(cb, backend->metalFxInputs, sourceAnimating,
                                       linkScaler && renderer->metalFx && renderer->metalFx->active()
                                           ? renderer->metalFx->nativeScaler()
                                           : nullptr);
            }
            presentation->present(cb, renderTarget(), !reuseReal && presentation->pendingReal);
            // 插值帧之后还要再出一帧真实帧；动画期间必须每个 vsync 都请求绘制，
            // 否则复用真实帧的那一步结束后循环会断掉，输出就退回引擎的 85–95Hz。
            if ((sourceAnimating || presentation->pendingReal) &&
                backend->sceneLayer() == Engine::SceneLayer::Live) {
                update();
            }
        } else {
            if (presentation) {
                presentation->suspend();
            }
            renderer->render(cb, submitted, renderTarget()->pixelSize(), item, cover, renderTarget(),
                             musicTextures);
        }
        if (renderedReal) {
            backend->recordGeometryFrame(cachedSync.geometryRevision);
        }
#else
        renderer->render(cb, frame, renderTarget()->pixelSize(), item, cover, renderTarget(), musicTextures);
#ifdef Q_OS_IOS
        backend->recordGeometryFrame(cachedSync.geometryRevision);
#endif
#endif
        reportStartupSceneAfterSubmission();
        // Request labels for the next frame after ready textures have been uploaded.
        renderer->prefetchLabels(item, labelNeighbors);
        // 待上传的数字图集和唱片脊需要重新标记 3D 层，确保引擎休眠时也能显示成品。
        const bool spineFading = !renderer->archiveSpineImmediate &&
                                 renderer->archiveTextTime < renderer->archiveSpineFadeUntil;
#ifdef Q_OS_WIN
        // Workers wake the scene upon completion. Only ready uploads need another render now.
        const bool coverPending = renderer->coverUploadPending();
#else
        const bool coverPending = sceneFrozen && renderer->coverUploadPending();
#endif
        if (renderer->archiveIndexPending || renderer->archiveHudPending ||
            renderer->archiveSpinePending || renderer->archiveSpineRevealing ||
            renderer->archiveHudRevealing || !renderer->labelDemands.isEmpty() || spineFading || coverPending) {
            QMetaObject::invokeMethod(backend, "requestSceneContent", Qt::QueuedConnection);
        }
#ifndef Q_OS_WIN
        else if (!sceneFrozen && renderer->coverWorkPending()) {
            update();
        }
#endif
        renderedSync = cachedSync;
        renderedTarget = renderTarget();
        renderedSize = renderedTarget->pixelSize();
#ifdef Q_OS_DARWIN
        QVariantMap presentationDetails;
#ifdef Q_OS_MACOS
        presentationDetails = presentation ? presentation->telemetry() : QVariantMap{};
        presentationDetails.insert("fgGpuBudgetExceeded", generationBudgetExceeded);
#endif
        presentationDetails.insert("fgRequested", generationRequested);
#ifdef Q_OS_MACOS
        presentationDetails.insert("fgWanted", generationWanted);
#else
        presentationDetails.insert("fgWanted", renderer->settings.frameGeneration());
#endif
        presentationDetails.insert("supersampling",
                                   RhineRender::supersamplingEnabled(renderer->settings.renderPercent,
                                                                     renderer->settings.supersample));
        backend->renderTelemetry.publish(renderer->size, renderer->viewSize, 1, renderer->implementation,
                                         true,
                                         {{"motionSource", renderer->motionTarget ? "main-mrt" : "none"},
                                          {"instancePool", renderer->instancePoolEnabled},
                                          {"uniformArena", renderer->uniformArena},
                                          {"layoutOnlyPipelines", renderer->layoutOnlyPipelines},
                                          {"directWrite", renderer->directWrite && renderer->uniformArena},
                                          {"instancePoolFallback", renderer->poolFallback},
                                          {"uniformArenaFallback", renderer->arenaFallback},
                                          {"directWriteFallback", renderer->directWriteFallback},
                                          { "compactInstances",
                                            renderer->compactInstances },
                                          {"presentation", presentationDetails}});
#else
        if (backend) {
            backend->renderTelemetry.publish(renderer->size, renderer->viewSize, renderer->sampleCount,
                                             renderer->postProcess->implementation(),
                                             renderer->postProcess->active());
        }
#endif
        if (backend) {
            quint64 resources =
                renderer->resources.size() + renderer->sized.size() + renderer->transient.size();
            quint64 bindings = renderer->bindingCreations - previousBindings;
            quint64 draws = renderer->drawCalls - previousDrawCalls;
            if (renderer->motion) {
                resources += renderer->motion->resources.size();
            }
#ifdef Q_OS_DARWIN
            if (renderer->lightTemporal) {
                resources += renderer->lightTemporal->resources.size() + renderer->lightTemporal->sized.size();
                bindings += renderer->lightTemporal->bindingCreations - previousTemporalBindings;
                draws += renderer->lightTemporal->drawCalls - previousTemporalDraws;
            }
#endif
#ifndef Q_OS_DARWIN
            resources += renderer->postProcess->resources.size();
            bindings += renderer->postProcess->bindingCreations - previousPostBindings;
            draws += renderer->postProcess->drawCalls - previousPostDraws;
#endif
            // GPU 耗时和"这个耗时可不可信"必须一起上报：只报数值时，0 既可能是设备
            // 不支持、也可能是创建 QRhi 时没请求时间戳、还可能是这一帧查询结果没回来，
            // 三种情况的排查方向完全不同。
            const bool gpuTimingSupported = rhi()->isFeatureSupported(QRhi::Timestamps);
            const double gpuTimeMs =
                gpuTimingSupported ? cb->lastCompletedGpuTime() * 1000.0 : 0.0;
#ifdef Q_OS_MACOS
            if (renderedReal) {
                if (useGeneration && sourceAnimating && !presentation->asynchronous() &&
                    RhineRender::timestampsRequested()) {
                    generationBudget.record(gpuTimeMs);
                }
#endif
            backend->recordRender(resources, bindings, renderer->musicTextureBytes(),
                                  renderer->coverUploads - previousUploads, draws, gpuTimeMs,
                                  RhineRender::classifyGpuTiming(gpuTimingSupported,
                                                                 RhineRender::timestampsRequested(),
                                                                 gpuTimeMs > 0));
#ifdef Q_OS_MACOS
            }
#endif
#ifndef Q_OS_WIN
            // 本帧新建过 SRB，说明有新资源真的落地了（异步封面/模型上传完成，或
            // 渲染目标重建后重新绑定）。这类变化在引擎的帧字段里看不出来，主线程的
            // 帧签名比较永远判不到，只能由发现它的渲染线程回报一次；否则 3D 层要等
            // 兜底间隔（20 帧）才重画，表现就是"封面比歌名慢半拍"。
            // 用 QueuedConnection：Engine 住在主线程，而这里是渲染线程。
            if (bindings > 0 && !sceneFrozen) {
                QMetaObject::invokeMethod(backend, "requestSceneContent", Qt::QueuedConnection);
            }
#endif
            if (gpuTimeMs > 0 && qEnvironmentVariableIsSet("RHINE_DEBUG_GPU")) {
                static bool reported = false;
                if (!reported) {
                    reported = true;
                    std::fprintf(stderr, "GPU frame time: %.3f ms (performance %.3f ms)\n", gpuTimeMs,
                                 backend->performance().value("gpuTimeMs").toDouble());
                    std::fflush(stderr);
                }
            }
        }
#ifdef Q_OS_MACOS
        // 性能面板与 FSR/原 MetalFX 共用同一组 fg 统计：呈现/真实/插值三个累计值。
        // 渲染线程不直接写 RhineFg::Stats，交给 GUI 线程在同一个采样节奏内发布。
        if (backend && presentation) {
            const bool active = useGeneration;
            const bool due = !statsPublished || active != statsActive || statsClock.elapsed() >= 250;
            if (due) {
                statsPublished = true;
                statsActive = active;
                statsClock.restart();
                const auto &inputs = backend->metalFxInputs;
                QMetaObject::invokeMethod(
                    backend,
                    [target = backend, presented = presentation->presented(),
                     interpolated = presentation->interpolated(), rendered = presentation->rendered(),
                     available = presentation->supported(), wanted = generationWanted,
                     active, depthReady = inputs.depth != nullptr,
                     motionVectorsReady = inputs.motionVectors != nullptr, renderSize = renderer->size,
                     displaySize = renderer->viewSize] {
                        target->publishFrameGenerationStats(presented, interpolated, rendered, available,
                                                            wanted, active, depthReady, motionVectorsReady,
                                                            renderSize, displaySize);
                    },
                    Qt::QueuedConnection);
            }
        }
#endif
    }
};
} // namespace RhineRendering

RhiScene::RhiScene(QQuickItem *parent) : QQuickRhiItem(parent) {
    setAlphaBlending(true);
}
void RhiScene::setEngine(Engine *value) {
    if (value == m_engine) {
        return;
    }
    if (m_engine) {
        disconnect(m_engine, nullptr, this, nullptr);
    }
    m_engine = value;
    if (value) {
        connect(value, &Engine::sceneUpdated, this, [this] { update(); });
#ifdef Q_OS_DARWIN
        connect(value, &Engine::stateChanged, this,
                [this, wasIdle = value->performance().value("idle").toBool()]() mutable {
                    const bool idle = m_engine->performance().value("idle").toBool();
                    const bool changed = idle != wasIdle;
                    wasIdle = idle;
                    if (changed && m_engine->sceneLayerVisible() && !m_engine->sceneLayerFrozen()) {
                        update();
                    }
                });
#endif
    }
    emit engineChanged();
    update();
}
QQuickRhiItemRenderer *RhiScene::createRenderer() {
    return new RhineRendering::ItemRenderer;
}
void RhiScene::setLightingEnabled(bool enabled) {
    if (m_lightingEnabled == enabled) {
        return;
    }
    m_lightingEnabled = enabled;
    emit lightingEnabledChanged();
    update();
}

/**
 * 使用同一份场景数据生成参考图，供离线渲染比较使用。
 */
QImage renderReference(const QString &root, const QJsonObject &frame, const QJsonObject &item,
                       const QImage &cover, QSize size, const SceneDrawBuffers &buffers, quint64 *drawCalls,
                       const RhineRender::Settings *settings, const QHash<QString, QColor> &spineColors) {
    // Vulkan 实例与离屏表面都必须比 QRhi 活得久：先声明者后析构。
#if RHINE_HAVE_VULKAN_TYPES
    QVulkanInstance vulkan;
    vulkan.setApiVersion(QVersionNumber(1, 0));
    bool vulkanReady = false;
    if (vulkan.create()) {
        // 与 main.cpp 的探测一致：直接枚举物理设备，不依赖 QVulkanWindow。
        quint32 devices = 0;
        vulkanReady = vulkan.functions()->vkEnumeratePhysicalDevices(vulkan.vkInstance(), &devices,
                                                                     nullptr) == VK_SUCCESS &&
                      devices > 0;
    }
#endif
    // 离屏表面先声明，析构顺序才能晚于 QRhi：GL 后端在析构时会切回上下文。
    std::unique_ptr<QOffscreenSurface> surface;
    std::unique_ptr<QRhi> rhi;
#if RHINE_HAVE_VULKAN_TYPES
    if (vulkanReady) {
        QRhiVulkanInitParams params;
        params.inst = &vulkan;
        rhi.reset(QRhi::create(QRhi::Vulkan, &params,
                               qEnvironmentVariableIntValue("RHINE_SOFTWARE_GPU") == 1
                                   ? QRhi::PreferSoftwareRenderer
                                   : QRhi::Flags{}));
    }
#endif
#ifdef Q_OS_DARWIN
    if (!rhi) {
        QRhiMetalInitParams params;
        rhi.reset(QRhi::create(QRhi::Metal, &params));
    }
#elif defined(Q_OS_WIN) && RHINE_ENABLE_D3D12_BACKEND
    if (!rhi) {
        // Windows 上不再回退 D3D11：项目已彻底移除该后端（FSR3 只支持 DX12/Vulkan，
        // 保留 D3D11 会让同一份着色器与管线在两条完全不同的能力集上各走一遍）。
        QRhiD3D12InitParams params;
        rhi.reset(QRhi::create(QRhi::D3D12, &params,
                               qEnvironmentVariableIntValue("RHINE_SOFTWARE_GPU") == 1
                                   ? QRhi::PreferSoftwareRenderer
                                   : QRhi::Flags{}));
    }
#else
    if (!rhi) {
        // 着色器按 GLSL 150 打包（GL 3.2 核心档）；默认格式会退到 2.1 并找不到可用版本。
        QSurfaceFormat format;
        format.setRenderableType(QSurfaceFormat::OpenGL);
        format.setVersion(3, 3);
        format.setProfile(QSurfaceFormat::CoreProfile);
        format.setDepthBufferSize(24);
        format.setStencilBufferSize(8);
        surface.reset(QRhiGles2InitParams::newFallbackSurface(format));
        QRhiGles2InitParams params;
        params.format = format;
        params.fallbackSurface = surface.get();
        rhi.reset(QRhi::create(QRhi::OpenGLES2, &params));
    }
#endif
    if (!rhi) {
        qFatal("No RHI device for reference render");
    }
    QRhiCommandBuffer *cb = nullptr;
    if (rhi->beginOffscreenFrame(&cb) != QRhi::FrameOpSuccess) {
        qFatal("Offscreen frame failed");
    }
    RhineRendering::Renderer renderer(root, rhi.get(), frame["glassCase"].toBool());
    renderer.nativeBuffers = buffers;
    renderer.archiveSpineColors = spineColors;
    // 参考图只渲一帧就 readback，需要在同一帧生成封面和唱片脊。
    renderer.referenceRender = true;
#ifdef Q_OS_DARWIN
    if (settings) {
        renderer.settings = *settings;
    }
#else
    Q_UNUSED(settings);
#endif
    auto renderFrame = frame;
    renderFrame["opticalLightEnabled"] = true;
    renderer.render(cb, renderFrame, size, item, cover);
    if (drawCalls) {
        *drawCalls = renderer.drawCalls;
    }
    QRhiReadbackResult result;
    bool completed = false;
    result.completed = [&] { completed = true; };
    auto batch = rhi->nextResourceUpdateBatch();
    batch->readBackTexture(QRhiReadbackDescription(renderer.target.texture), &result);
    cb->resourceUpdate(batch);
    rhi->endOffscreenFrame();
    rhi->finish();
    if (!completed) {
        qFatal("RHI readback failed");
    }
    QImage image(reinterpret_cast<const uchar *>(result.data.constData()), result.pixelSize.width(),
                 result.pixelSize.height(), QImage::Format_RGBA8888);
    if (!rhi->isYUpInFramebuffer()) {
        return image.copy();
    }
#if QT_VERSION >= QT_VERSION_CHECK(6, 9, 0)
    return image.flipped(Qt::Vertical);
#else
    return image.mirrored(false, true);
#endif
}
