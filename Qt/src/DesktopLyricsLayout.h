#pragma once
#include "LyricPronunciation.h"
#include <QJsonObject>
#include <QPoint>
#include <QRect>
#include <QRectF>
#include <QSizeF>
#include <QString>
#include <QStringList>
#include <QVector>
#include <functional>
#include <optional>

namespace DesktopLyrics {

// 字号、透明度与描边范围；设置页、偏好模型和排版共用。
inline constexpr int MinimumLineSize = 20;
inline constexpr int MaximumLineSize = 60;
inline constexpr int DefaultLineSize = 32;
inline constexpr int MinimumTranslationSize = 16;
inline constexpr int MaximumTranslationSize = 48;
inline constexpr int DefaultTranslationSize = 24;
inline constexpr int MinimumOpacity = 20;
inline constexpr int MaximumOpacity = 100;
inline constexpr int DefaultOpacity = 100;
inline constexpr double MaximumOutline = 4;
inline constexpr double OutlineStep = 0.5;
inline constexpr double DefaultLineOutline = 1.5;
inline constexpr double DefaultTranslationOutline = 1;
inline constexpr auto DefaultLineColor = "#f5f6f2";
inline constexpr auto DefaultTranslationColor = "#f5f6f2";
inline constexpr auto DefaultOutlineColor = "#000000";
inline constexpr auto DefaultLineWeight = "bold";
inline constexpr auto DefaultTranslationWeight = "regular";

// 偏好键由设置页、渲染模型和 Host 白名单共用。
inline constexpr auto EnabledKey = "desktop-lyrics";
inline constexpr auto LineSizeKey = "desktop-lyrics-size";
inline constexpr auto TranslationSizeKey = "desktop-lyrics-translation-size";
inline constexpr auto OpacityKey = "desktop-lyrics-opacity";
inline constexpr auto LineColorKey = "desktop-lyrics-line-color";
inline constexpr auto TranslationColorKey = "desktop-lyrics-translation-color";
inline constexpr auto LineWeightKey = "desktop-lyrics-line-weight";
inline constexpr auto TranslationWeightKey = "desktop-lyrics-translation-weight";
inline constexpr auto LineOutlineKey = "desktop-lyrics-line-outline";
inline constexpr auto TranslationOutlineKey = "desktop-lyrics-translation-outline";
inline constexpr auto LineOutlineColorKey = "desktop-lyrics-line-outline-color";
inline constexpr auto TranslationOutlineColorKey = "desktop-lyrics-translation-outline-color";
inline constexpr auto LockedKey = "desktop-lyrics-locked";
inline constexpr auto PositionKey = "desktop-lyrics-position";

// 角落锁按钮与水平预留边距，避免歌词正文与右上角按钮重叠。
inline constexpr double LockButtonSize = 28.0;
inline constexpr double LockButtonMargin = 8.0;
inline constexpr double MinimumHorizontalPadding = 40.0;

// 悬浮歌词显示内容
struct Content {
    QString text;
    QString translation;
    QJsonValue annotation;
    bool operator==(const Content &) const = default;
};

// 可在设置页调整的外观参数
struct Appearance {
    int lineSize = DefaultLineSize;
    int translationSize = DefaultTranslationSize;
    int opacity = DefaultOpacity;
    QString lineColor = QString::fromLatin1(DefaultLineColor);
    QString translationColor = QString::fromLatin1(DefaultTranslationColor);
    QString lineWeight = QString::fromLatin1(DefaultLineWeight);
    QString translationWeight = QString::fromLatin1(DefaultTranslationWeight);
    double lineOutline = DefaultLineOutline;
    double translationOutline = DefaultTranslationOutline;
    QString lineOutlineColor = QString::fromLatin1(DefaultOutlineColor);
    QString translationOutlineColor = QString::fromLatin1(DefaultOutlineColor);
    bool operator==(const Appearance &) const = default;
};

// 从统一歌词文档中取当前行。空文本行沿用窗口内歌词页的「•••」占位符。
std::optional<Content> contentAt(const QJsonObject &document, int index, const QJsonValue &annotation = {},
                                 bool showTranslation = true);

// 排版
struct TextMetrics {
    std::function<QStringList(const QString &text, double width, double size, const QString &weight)> wrap;
    std::function<double(const QString &text, double size, const QString &weight)> width;
};

// 视觉参数
struct Style {
    double lineSize = DefaultLineSize;
    double translationSize = DefaultTranslationSize;
    double lineHeight = 44;
    double translationHeight = 35;
    double horizontalPadding = 28;
    double verticalPadding = 20;
    double translationGap = 6;
    double maximumWidth = 720;
    double horizontalMargin = 80;
    double bottomMargin = 64;
    int maximumLineRows = 4;
    int maximumTranslationRows = 2;
    QString lineColor = QString::fromLatin1(DefaultLineColor);
    QString translationColor = QString::fromLatin1(DefaultTranslationColor);
    QString lineWeight = QString::fromLatin1(DefaultLineWeight);
    QString translationWeight = QString::fromLatin1(DefaultTranslationWeight);
    double lineOutline = DefaultLineOutline;
    double translationOutline = DefaultTranslationOutline;
    QString lineOutlineColor = QString::fromLatin1(DefaultOutlineColor);
    QString translationOutlineColor = QString::fromLatin1(DefaultOutlineColor);
    double opacity = 1.0;
    bool operator==(const Style &) const = default;
};

// 一帧完整的绘制输入；绘制层不重新计算文字、折行或尺寸。
struct Frame {
    Style style;
    QVector<LyricPronunciation::Run> runs;
    QSizeF size;
    bool isPlaceholder = false;
};

Frame buildFrame(const Content &content, const TextMetrics &metrics, double availableWidth,
                 const Style &style = {});
// 按正文和译文字号分别计算行高、内边距与译文间距。
Style styleFor(const Appearance &appearance);
QPoint placeBottomCenter(const QSizeF &size, const QRect &available, const Style &style = {});
// 按底部中心锚点定位窗口，并限制在目标屏幕可用区域内。
QPoint placeAtAnchor(const QSizeF &size, const QPoint &anchorBottomCenter, const QRect &available);
// 将窗口左上角限制在给定区域内，供拖拽过程和屏幕变更时复用。
QPoint clampTopLeft(const QPoint &topLeft, const QSizeF &size, const QRect &bounds);
// 从当前窗口左上角和尺寸推导底部中心锚点，保证多行歌词向上生长时底边稳定。
QPoint anchorFromTopLeft(const QPoint &topLeft, const QSizeF &size);
// 按底部中心锚点匹配所属屏幕索引；先用底边内侧一像素探测，避免贴底时落到 QRect 排他边界外。
int screenIndexForAnchor(const QPoint &anchorBottomCenter, const QVector<QRect> &screenGeometries);
// 按指针或最大重叠面积选择拖拽目标屏幕的可用区域，避免多屏并集产生空白死区。
QRect targetBoundsForDrag(const QPoint &cursorPos, const QRect &candidateRect,
                          const QVector<QRect> &screenGeometries, const QVector<QRect> &availableGeometries);
// 解析与序列化持久化位置（"x,y"）。
std::optional<QPoint> parsePosition(const QString &value);
QString formatPosition(const QPoint &anchorBottomCenter);
// 计算最右侧居中的锁图标按钮逻辑矩形；空帧返回空矩形。
QRectF lockButtonRect(const QSizeF &frameSize);
Frame emptyFrame(const Style &style = {});

}
