#pragma once

#include "Glyphs.h"
#include <QJsonArray>
#include <QRectF>
#include <optional>

namespace PlayerBar {
// 展示快照不持有播放器、账号或页面控制器，便于主窗口和浮窗共享。
struct State {
    QString title;
    QString artist;
    QString album;
    QString cover;
    QString status;
    QString mode;
    double albumScrollTime = -1;
    double positionMs = 0;
    double durationMs = 0;
    double volume = 1;
    bool playing = false;
    /// 播放键形态：0 = 播放三角，1 = 暂停双竖杠，中间值为变形过渡；小于 0 时按 playing 直接取端点。
    double playMorph = -1;
    bool boxedPlayButton = false;
    bool loading = false;
    bool failed = false;
    bool hasTrack = false;
    bool seekable = false;
    bool applicationVolume = true;
    bool liked = false;
    bool likeKnown = false;
    bool canLike = false;
    bool musicVideo = false;
    bool sleepTimerActive = false;
    QString sleepTimerLabel;
};

enum class Surface { Embedded, Floating };

struct Drawing {
    QJsonArray commands;
    QJsonArray hits;
    QRectF inputBounds;
    bool albumScrolling = false;
    std::optional<QRectF> seek;
    std::optional<QRectF> volume;
};

// 高度以 HUD 舞台坐标为单位；浮窗额外组合独立的品牌头与状态尾。
constexpr double RowHeight = 96;
constexpr double HeaderHeight = 44;
constexpr double FooterHeight = 28;
void appendPlayButton(QJsonArray &commands, const State &state, QPointF center, double size,
                      const QJsonArray &ink, const QJsonArray &paper);
Drawing renderControls(const State &state, const QRectF &row, bool dark, Glyphs &glyphs, double cornerRadius,
                       const QJsonArray &muted = {}, const QJsonArray &line = {});
Drawing render(const State &state, const QRectF &bounds, bool dark, Glyphs &glyphs,
               Surface surface = Surface::Embedded);
}
