#include "ResponsiveHudLayout.h"
#include "MusicData.h"
#include <algorithm>
#include <cmath>

/** 歌词阅读：复用桌面歌词面板的字号、行距、强调与滚动曲线，只把宽度换成手机画布。 */
double ResponsiveHudLayout::lyrics(ResponsiveHudCanvas &c, Glyphs &glyphs, const QJsonObject &source,
                                   double viewTop, double viewBottom) {
    const auto controls = source["lyricControls"].toArray();
    const double width = controls.isEmpty() ? 353. : 300.;
    const auto fontScale = source["lyricsFontScale"].toDouble(1.);
    const auto document = source["lyricDocument"].toObject();
    const auto timedLines = document["lines"].toArray();
    const bool timed = !timedLines.isEmpty();
    const auto lines = timed ? timedLines : source["cantonesePlainLines"].toArray();
    if (lines.isEmpty()) {
        const auto plain = document["plainText"].toString();
        auto message = source["lyricMessage"].toString();
        if (message.isEmpty()) {
            message = plain.isEmpty() ? "播放歌曲后显示歌词" : plain;
        }
        const auto rows = c.wrap(message, width, (plain.isEmpty() ? 15 : 16) * fontScale, "regular");
        double y = viewTop - m_scroll + 24;
        for (const auto &row : rows) {
            if (y + 24 >= viewTop && y <= viewBottom) {
                c.text(row, 20, y, 15 * fontScale, width, "regular", c.muted);
            }
            y += 26 * fontScale;
        }
        return y + m_scroll + 40;
    }
    const auto annotations = source["lyricAnnotations"].toArray();
    const bool showTranslation = source["lyricTranslationVisible"].toBool(true);
    if (document != m_lyricDocument || annotations != m_lyricAnnotations ||
        showTranslation != m_lyricTranslationVisible || width != m_lyricTextWidth ||
        fontScale != m_lyricFontScale) {
        m_lyricDocument = document;
        m_lyricAnnotations = annotations;
        m_lyricTranslationVisible = showTranslation;
        m_lyricTextWidth = width;
        m_lyricFontScale = fontScale;
        m_lyricRows.clear();
        double y = 0;
        for (qsizetype index = 0; index < lines.size(); ++index) {
            auto row = LyricPronunciation::layoutRow(glyphs, lines.at(index).toObject(),
                                                     annotations.at(index), width, true, showTranslation,
                                                     fontScale);
            row.top = y;
            y += row.height + row.gap;
            m_lyricRows.append(std::move(row));
        }
        m_lyricContentHeight = y;
        m_lyricLastIndex = timed ? source["lyricIndex"].toInt(-1) : -1;
        m_lyricPrefetchIndex = -1;
        m_lyricLineUpdates = 0;
        m_lyricTarget.reset();
        m_lyricCurve.reset();
        m_lyricScroll = 0;
    }
    const int active = timed ? source["lyricIndex"].toInt(-1) : -1;
    if (timed && active != m_lyricPrefetchIndex) {
        m_lyricPrefetchIndex = active;
        // 手机歌词同样提前 16 行在后台排版，滚动时只做绘制。
        LyricPronunciation::prefetchRows(glyphs, m_lyricRows, active + 1, 16);
    }
    if (active != m_lyricLastIndex) {
        m_lyricLastIndex = active;
        if (!m_followLyrics && active >= 0 && ++m_lyricLineUpdates >= 2) {
            m_lyricLineUpdates = 0;
            m_followLyrics = true;
            m_lyricTarget.reset();
            m_lyricCurve.reset();
        }
    }
    constexpr double focusOffset = 32.;
    const bool hasActive = active >= 0 && active < m_lyricRows.size();
    const double activeTop = hasActive ? m_lyricRows[active].top : 0.;
    const double normalMaximum = std::max(0., m_lyricContentHeight - (viewBottom - viewTop) + 60);
    // 末尾没有后续歌词时仍允许继续滚动，让当前句停在阅读区首行。
    const double maximum = std::max(normalMaximum, activeTop);
    const bool follow = timed && m_followLyrics;
    if (follow) {
        const double target = activeTop;
        if (!m_lyricTarget || target != *m_lyricTarget) {
            m_lyricTarget = target;
            if (m_reduced) {
                m_lyricScroll = target;
                m_lyricCurve.reset();
            } else {
                const auto sample =
                    m_lyricCurve ? m_lyricCurve->sample(m_time) : std::array<double, 2>{m_lyricScroll, 0};
                m_lyricScroll = sample[0];
                m_lyricCurve.emplace(sample[0], target, sample[1], m_time, .42);
            }
        } else if (m_lyricCurve) {
            m_lyricScroll = m_lyricCurve->sample(m_time)[0];
        }
        m_lyricScroll = std::clamp(m_lyricScroll, 0., maximum);
        m_scroll = m_lyricScroll;
    } else {
        m_lyricScroll = m_scroll;
    }
    const double scroll = m_lyricScroll;
    const double inactiveOpacity = follow ? .28 : .78;
    const bool blurFollowing = source["lyricsBlur"].toBool(true);
    for (int index = 0; index < m_lyricRows.size(); ++index) {
        const auto &row = m_lyricRows[index];
        const double y = viewTop + row.top - scroll + focusOffset;
        const double height = row.height;
        if (y + height < viewTop - 12 || y > viewBottom + 12) {
            continue;
        }
        const bool isActive = index == active;
        const double edge =
            std::clamp(std::min((y + height - viewTop) / 36., (viewBottom - y) / 36.), 0., 1.);
        auto color = c.ink;
        color[3] = (isActive ? 1. : inactiveOpacity) * edge;
        const bool blur = blurFollowing && follow && hasActive && index > active;
        for (const auto &run : row.runs) {
            using LyricPronunciation::Role;
            const bool original = run.role == Role::Original;
            const auto weight = original || run.role == Role::Translation ? "bold" : "regular";
            auto runColor = color;
            if (!original) {
                runColor[3] = color.at(3).toDouble() * (run.role == Role::Translation ? 0.65 : 0.82);
            }
            if (blur) {
                c.blurText(run.text, 20 + run.x, y + run.y, run.size, width - run.x, weight, runColor,
                           original ? 1.8 : 1.2);
            } else {
                c.text(run.text, 20 + run.x, y + run.y, run.size, width - run.x, weight, runColor);
            }
        }
        if (timed && m_player.seekable) {
            const double hitTop = std::max(viewTop, y - 7);
            const double hitBottom = std::min(viewBottom, y + height + 14);
            if (hitBottom - hitTop > 8) {
                const auto label = lines.at(index).toObject()["text"].toString();
                c.hit({12, hitTop, width + 16, hitBottom - hitTop},
                      "player:lyric-line:" + QString::number(index), label.isEmpty() ? "间奏" : label);
            }
        }
    }
    const double bottom = std::min(viewBottom, m_height - BottomGestureInset) - 8;
    constexpr double diameter = 40;
    constexpr double buttonStep = 47;
    double controlY = std::max(viewTop + 4, bottom - controls.size() * buttonStep + (buttonStep - diameter));
    for (const auto &value : controls) {
        const auto toggle = value.toObject();
        const QRectF rect{333, controlY, diameter, diameter};
        if (rect.bottom() > bottom) {
            break;
        }
        const bool selected = toggle["selected"].toBool();
        auto color = c.ink;
        color[3] = selected ? 1. : .55;
        auto border = color;
        border[3] = selected ? .56 : .24;
        c.ellipseOutline(rect, border, 1.2);
        c.centered(toggle["glyph"].toString(), rect.center().x(), rect.center().y(), 19, "regular", color);
        c.hit(rect, toggle["action"].toString(), toggle["label"].toString());
        controlY += buttonStep;
    }
    return viewTop + m_lyricContentHeight + 80;
}

/** 右上“更多”面板：歌曲页沿用原歌曲卡片动作，歌词页只保留歌词相关操作。 */
void ResponsiveHudLayout::optionsSheet(ResponsiveHudCanvas &c, const QJsonObject &source) {
    c.fields.remove("seek");
    c.fields.remove("volume");
    c.hit({0, 118, 393, m_height - 118}, "mobile:song-options", "收起操作");
    const double sheetTop = std::max(118., m_height - BottomGestureInset - 416);
    c.fill({0, sheetTop, 393, m_height - sheetTop}, c.surface);
    c.fill({20, sheetTop, 353, 1}, c.line);
    c.text(m_lyricsPage ? "歌词操作" : "歌曲操作", 20, sheetTop + 18, 18, 300, "demibold");
    QVector<SongDetailCard::Action> actions;
    if (m_lyricsPage) {
        if (!source["lyricDocument"].toObject()["lines"].toArray().isEmpty()) {
            actions.append(SongDetailCard::Action{"歌词提前 0.2s", "player:lyrics-earlier"});
            actions.append(SongDetailCard::Action{"歌词延后 0.2s", "player:lyrics-later"});
            actions.append(SongDetailCard::Action{"重置歌词偏移", "player:lyrics-reset"});
        }
        if (source["canSetCantonese"].toBool()) {
            actions.append(SongDetailCard::Action{
                source["cantoneseOverride"].toBool() ? "恢复本曲语言自动识别" : "本曲按粤语注音",
                "player:lyrics-cantonese"});
        }
        const auto playingProvider = source["playingProvider"].toString(source["provider"].toString());
        if (m_player.hasTrack && (playingProvider == "local" || playingProvider == "siren")) {
            actions.append(SongDetailCard::Action{"歌词来源", "player:lyrics-sources"});
        }
    } else if (m_song) {
        const auto &m = *m_song;
        for (const auto &action : m.primaryActions) {
            if (!action.route.isEmpty() && action.route != "music:play" && action.route != "music:like") {
                actions.append(action);
            }
        }
        for (const auto &action : m.secondaryActions) {
            if (!action.route.isEmpty()) {
                actions.append(action);
            }
        }
        if (!m.local && source["officialPlayback"].toBool()) {
            actions.append(SongDetailCard::Action{"官方客户端 ↗", "music:official"});
        }
        if (source["commentsAvailable"].toBool()) {
            actions.append(SongDetailCard::Action{"查看评论", "music:comments"});
        }
    }
    double y = sheetTop + 56;
    for (int index = 0; index < actions.size(); ++index) {
        c.button({20 + (index % 2) * 181., y + (index / 2) * 52., 172, 44}, actions[index].label,
                 actions[index].route);
    }
    y += ((actions.size() + 1) / 2) * 52 + 12;
    if (m_song) {
        c.text(m_song->album + " / " + m_song->duration, 20, y, 12, 353, "regular", c.muted);
        c.paragraph(source["detailBody"].toString(), 20, y + 25, 12, 353, c.muted, "regular", 4);
    }
}
