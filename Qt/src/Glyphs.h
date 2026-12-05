#pragma once
#include <QCache>
#include <QHash>
#include <QPair>
#include <QFile>
#include <memory>
#include <vector>
#include <QImage>
#include <QJsonArray>
#include <QMutex>
#include <QObject>
#include <QPainter>
#include <QPainterPath>
#include <QRawFont>
#include <QStringList>
#include <QThreadPool>
#include <atomic>
#include <QVariantMap>
class Glyphs : public QObject {
    Q_OBJECT
  public:
    explicit Glyphs(const QString &root);
    struct RegisteredFonts {
        QString root;
        QHash<QString, QString> families;
    };
    RegisteredFonts registeredFonts() const;
    explicit Glyphs(const RegisteredFonts &registered);
    ~Glyphs() override;
    struct Glyph {
        double advance = 1;
        QPainterPath path;
    };
    double textScale() const;
    void setTextScale(double scale);
    Q_INVOKABLE double width(QString text, double size, QString weight = "regular", double tracking = 0);
    Q_INVOKABLE QVariantMap bounds(QString text, double size, QString weight = "regular");
    Q_INVOKABLE double inset(QString text, double size, QString weight = "regular");
    Q_INVOKABLE QStringList wrap(QString text, double width, double size, QString weight = "regular");
    /// 在后台提前完成复杂文本的排版/字形轮廓准备，避免歌词滚到该行时才在主线程卡一下。
    void prefetch(const QVector<QPair<QString, QString>> &items);
    double widthAtSize(const QString &text, double size, const QString &weight, double tracking = 0);
    QVariantMap boundsAtSize(const QString &text, double size, const QString &weight);
    QStringList wrapAtSize(const QString &text, double width, double size, const QString &weight);
    Q_INVOKABLE double artWidth(QString key, double size, double tracking = 0, int count = -1);
    void text(QPainter &ctx, QString text, double x, double y, double size, QString weight, double tracking,
              QColor color);
    void blurredText(QPainter &ctx, QString text, double x, double y, double size, QString weight,
                     double tracking, QColor color, double radius);
    void art(QPainter &ctx, QString key, double x, double y, double size, int count, double tracking);
    QPainterPath path(const QString &svg);
    void commands(QPainter &ctx, const QJsonArray &commands, std::function<QImage(QString)> image);
#ifdef Q_OS_DARWIN
    void commands(QPainter &ctx, const QJsonArray &commands, std::function<QImage(QString)> image,
                  bool cacheText);
    void clearRasterCache();
    int rasterCacheBytes();
    quint64 rasterCacheHits();
#endif
    QImage label(const QJsonObject &item);
    static QStringList labelLines(const QJsonObject &item);
    void clearBlurCache();
    int scaledImageCacheBytes();
    quint64 scaledImageCacheHits();

  private:
    Glyphs(const QString &root, const QHash<QString, QString> *registeredFamilies);
    QString resourceRoot;
    // 界面线程测量时读取倍率，绘制线程直接消费命令中的实际字号。
    double m_textScale = 1.;
    QImage scaledImageForDraw(const QImage &source, const QRectF &targetRect,
                              const QTransform &deviceTransform);
    // 字体只读映射必须晚于 QRawFont 析构，避免后端仍引用输入字节。
    std::vector<std::unique_ptr<QFile>> mappedFonts;
    QRawFont loadFont(const QString &filename);
    QRecursiveMutex mutex;
    QHash<QString, Glyph> glyphs;
    QHash<QString, QList<Glyph>> lettering;
    QHash<QString, QRawFont> fonts;
    QCache<QString, QPainterPath> paths{1024};
    QCache<QString, double> widths{1024};
    QCache<QString, QStringList> wrapped{128 * 1024};
    struct BlurredText {
        QImage image;
        QRectF localRect;
    };
    QCache<QString, BlurredText> blurredTexts{8 * 1024 * 1024};
    /// HUD 缩略封面预缩放缓存：避免在绘制热路径里每帧把 1024×1024 封面 CPU 双线性缩到 34pt。
    QCache<QString, QImage> scaledImages{8 * 1024 * 1024};
    quint64 scaledImageHits = 0;
    QList<int> applicationFonts;
    QHash<QString, QString> layoutFamilies;
    QCache<QString, Glyph> shapedText{32 * 1024};
    QCache<QString, bool> layoutRequired{1024};
    /// 命令分发的唯一实现；cacheText 只在 Apple 栅格缓存可用时生效，其他平台恒为 false。
    void renderCommands(QPainter &ctx, const QJsonArray &commands, std::function<QImage(QString)> image,
                        bool cacheText);
#ifdef Q_OS_DARWIN
    struct RasterText {
        QImage image;
        QImage background;
        QPoint origin;
    };
    QCache<QByteArray, RasterText> rasterText{32 * 1024 * 1024};
    QCache<QByteArray, bool> rasterCandidates{512 * 1024};
    QImage rasterScratch;
    quint64 rasterHits = 0;
    QRect rasterCommandBounds(const QJsonArray &command, const QTransform &transform);
    std::unique_ptr<RasterText> rasterizeCommand(QPainter &ctx, const QJsonArray &command,
                                                 const QImage &image, int pixelBudget);
    bool drawRasterCommand(QPainter &ctx, const QJsonArray &command);

#endif
    bool needsLayout(const QString &text, const QString &weight);
    Glyph layoutText(const QString &text, const QString &weight, double spacing,
                     const QHash<QString, QRawFont> &rawFonts);
    Glyph glyph(const QString &ch, const QString &weight, const QHash<QString, QRawFont> &rawFonts);
    QThreadPool m_prefetchPool;
    std::atomic_bool m_stoppingPrefetch{false};
};

void saveImageNative(const QImage &image, const QString &path);
