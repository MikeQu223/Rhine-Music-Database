#include "ResponsiveHudLayout.h"
#include "MusicData.h"
#include <algorithm>
#include <cmath>

void ResponsiveHudLayout::resize(double stageWidth, double windowWidth) {
    m_fields = {};
    m_song.reset();
    m_collection.reset();
    m_discover.reset();
    m_settings.reset();
    m_auxiliary.clear();
    if (!std::isfinite(stageWidth) || stageWidth <= 0) {
        return;
    }
    const bool next = stageWidth < 1080;
    if (next != m_compact) {
        stopFlick();
        m_scroll = 0;
        m_scope.clear();
        m_discoverHorizontal.clear();
        m_discoverHorizontalMaximum.clear();
        m_discoverSwipeZones = {};
        m_discoverTabKey.clear();
    }
    m_compact = next;
    m_unit = stageWidth / 393;
    m_height = 1080 / m_unit;
    if (m_compact && std::isfinite(windowWidth) && windowWidth > 0) {
        // 设置行按设计坐标排版，热区下限按窗口逻辑像素计算。
        m_settingsTouchSize = 44. * std::max(1., 393. / windowWidth);
    }
}
/** 先复位页面滚动，再构建可见模型，避免新页按上一页的偏移取错窗口。 */
void ResponsiveHudLayout::prepare(const QString &scope, bool home) {
    if (scope == m_scope) {
        return;
    }
    // 首页列表滑过选中槽时会更新当前曲目，列表本身仍是同一个滚动目标。
    if (!home || !m_archiveActive) {
        stopFlick();
    }
    m_scope = scope;
    m_scopeChanged = true;
    m_discoverHorizontal.clear();
    m_discoverHorizontalMaximum.clear();
    m_discoverSwipeZones = {};
    m_discoverTabKey.clear();
    if (!home) {
        m_scroll = 0;
    }
    m_queueModesExpanded = false;
    m_songOptionsExpanded = false;
}

void ResponsiveHudLayout::arrange(QJsonArray &commands, QJsonArray &hits, const QJsonObject &source,
                                  const QString &scope, Glyphs &glyphs, QRectF *glassBounds) {
    if (!m_compact) {
        return;
    }
    const auto modal = source["modal"].toString();
    if (modal != "discover") {
        m_discoverSwipeZones = {};
    }
    const bool lyric = source["lyricsMode"].toBool() && modal.isEmpty();
    const double playerModeProgress = std::clamp(source["playerModeProgress"].toDouble(0.), 0., 1.);
    const bool lyricVisual = lyric || playerModeProgress > .001;
    const bool comments = source["commentsMode"].toBool() && modal.isEmpty();
    const bool home = modal.isEmpty() && source["mode"] == "archive" && !lyric && !comments;
    prepare(scope, home);
    const bool newScope = m_scopeChanged;
    m_scopeChanged = false;
    ResponsiveHudCanvas c(glyphs, m_unit, m_height, source["dark"].toBool());
    const QColor inset(source["glassInsetColor"].toString());
    if (inset.isValid()) {
        c.searchFill = {inset.redF(), inset.greenF(), inset.blueF(), 1.};
    }
    if (lyricVisual) {
        c.setForeground(source["lyricsColors"].toObject().value("top").toObject());
    }
    if (source["viewer"].toBool()) {
        c.header("封面查看", true);
        for (int index = 0; index < c.hits.size(); ++index) {
            auto hit = c.hits[index].toObject();
            if (hit["action"] == "close-modal") {
                hit["action"] = "viewer:close";
                c.hits[index] = hit;
            }
        }
        auto wash = c.paper;
        wash[3] = .85;
        c.fill({0, m_height - 150, 393, 150}, wash);
        const bool frosted = source["viewerFrosted"].toBool();
        const auto surfaceOption = [&](double x, const QString &label, const QString &action, bool checked) {
            const QRectF rect(x, m_height - 132, 172, 44);
            c.border(rect, c.ink);
            c.text(label, x + 14, rect.top() + 13, 15, 125, "demibold");
            if (checked) {
                c.checkedCorner(c.commands, rect.right(), rect.top(), c.ink, c.paper);
            }
            c.hit(rect, action, label + (checked ? QStringLiteral("，已选中") : QStringLiteral("，未选中")));
        };
        surfaceOption(20, "清晰", "viewer:clear", !frosted);
        surfaceOption(201, "磨砂", "viewer:frosted", frosted);
        c.button({20, m_height - 76, 172, 44}, "原始视角", "viewer:reset");
        c.button({201, m_height - 76, 172, 44}, "封面正面", "music:cover-front");
        c.field("playerBounds", {0, m_height - 150, 393, 150});
        c.finish();
        m_fields = c.fields;
        commands = c.commands;
        hits = c.hits;
        return;
    }
    m_lyricsPage = lyric;
    m_archiveActive = home;
    if (!home) {
        m_archiveListY = 0;
    }
    if (newScope) {
        m_followLyrics = true;
        m_lyricLastIndex = -1;
        m_lyricLineUpdates = 0;
        m_lyricTarget.reset();
        m_lyricCurve.reset();
        m_lyricScroll = 0;
    }
    const bool songPage = m_song.has_value() && modal.isEmpty() && !comments;
    const bool immersive = modal == "player" || lyric;
    double bottomInset = MiniPlayerNavigationHeight;
    if (immersive) {
        bottomInset = 172;
    }
    c.contentBottom = songPage ? m_height : m_height - BottomGestureInset - bottomInset;
    c.glassPage = glassBounds && !home && !songPage && !lyricVisual;
    if (c.glassPage) {
        *glassBounds = {0, 0, 393 * m_unit, c.contentBottom * m_unit};
    }
    const bool terminalPage = modal == "discover" || modal == "search";

    // 歌词页由独立的 LyricsBackdrop 提供纸色底和色彩流动，HUD 不再整页盖住它。
    if (!home && !songPage && !lyric && !m_settings) {
        if ((modal == "discover" || modal == "audio-cache") && !source["dark"].toBool()) {
            // 发现页浅色主题使用规范中的精确语义色，深色主题保留现有可读性配色。
            c.paper = {241. / 255., 240. / 255., 231. / 255., 1.};
            c.surface = {248. / 255., 247. / 255., 238. / 255., 1.};
            c.raised = {229. / 255., 231. / 255., 218. / 255., 1.};
            c.ink = {34. / 255., 42. / 255., 37. / 255., 1.};
            c.muted = {98. / 255., 107. / 255., 96. / 255., 1.};
            c.line = {204. / 255., 206. / 255., 192. / 255., 1.};
            c.amber = {213. / 255., 163. / 255., 72. / 255., 1.};
        }
        if (!c.glassPage) {
            c.fill({0, 0, 393, m_height}, c.paper);
        }
    }
    QString title = modal == "player"           ? "播放队列"
                    : modal == "audio-cache"    ? "本地缓存"
                    : modal == "search"         ? "音乐检索"
                    : modal == "saved"          ? "我的音乐"
                    : modal == "discover"       ? "发现音乐"
                    : modal == "provider"       ? "音乐来源"
                    : modal == "plugins"        ? "插件管理"
                    : modal == "plugin-detail"  ? "插件详情"
                    : modal == "plugin-install" ? "确认安装"
                    : lyric                     ? "歌词"
                    : comments                  ? "歌曲评论"
                    : m_song                    ? "歌曲档案"
                    : m_collection              ? (m_collection->kind == "album"    ? "专辑详情"
                                                   : m_collection->kind == "artist" ? "歌手档案"
                                                                                    : "歌单详情")
                                                : "音乐档案";
    if (modal == "saved" && !m_savedOverview) {
        title = source["collectionTitle"].toString("我的音乐");
    }
    const bool scopedPlaylistSearch = modal == "search" && source["playlistSearchScoped"].toBool();
    if (scopedPlaylistSearch) {
        title = "歌单内搜索";
    }
    if (songPage) {
        m_songLayout = songLayout(glyphs);
    }
    const double infoTop = m_song ? m_songLayout.infoTop : TopSafeInset + 56.;
    const double lyricsTop = m_song ? m_songLayout.lyricsTop : infoTop + 56.;
    if (songPage) {
        auto navigationMeta = c.ink;
        navigationMeta[3] = .82;
        c.icon("down", 18, TopSafeInset + 6, 26, c.ink);
        c.hit({10, TopSafeInset, NavigationHitHeight, NavigationHitHeight}, "back", "收起播放页面");
        c.centered("TRACK RECORD / 唱片档案", 196.5, TopSafeInset + 20, 10, "demibold", navigationMeta);
        c.rightText(MusicData::pad(source["archiveIndex"].toInt() + 1) + " / " +
                        QString::number(source["archiveTotal"].toInt()),
                    376, TopSafeInset + 16, 10, "regular", navigationMeta);
    } else if (lyric) {
        c.fill({176, 64, 41, 4}, c.line);
        c.hit({160, 60, 73, 20}, "player:lyrics-close", "关闭歌词");
        const QRectF cover{20, infoTop, 56, 56};
        if (!m_player.cover.isEmpty()) {
            c.roundedImage(m_player.cover, cover, 10);
        } else {
            c.fill(cover, c.raised);
            c.border(cover, c.line);
        }
        c.text(m_player.title, 88, infoTop + 4., 17, 260, "demibold");
        c.text(m_player.artist, 88, infoTop + 28., 11, 260, "regular", c.muted);
        c.icon("more", 352, infoTop + 12., 20);
        c.hit({340, infoTop, 44, 44}, "mobile:song-options", "歌曲更多操作");
    } else if (terminalPage) {
        if (scopedPlaylistSearch) {
            c.icon("back", 20, 66, 20);
            c.hit({10, 55, 44, 44}, "close-modal", "返回歌单");
        }
        if (modal == "discover") {
            c.terminalHeader(title, "01", "DISCOVER / 音乐观察");
        } else {
            const auto identifier = scopedPlaylistSearch
                                        ? "PLAYLIST SEARCH / " + source["playlistSearchTitle"].toString()
                                        : "SEARCH / 档案检索";
            c.terminalHeader(title, "02", identifier, scopedPlaylistSearch ? 56. : 20.);
        }
    } else if (!home && !m_settings) {
        c.header(title, modal != "saved" || !m_savedOverview, m_collection.has_value(), !comments);
        if (comments) {
            c.text("COMMENT ARCHIVE / 评论档案", 20, 126, 8, 353, "regular", c.muted);
        }
    }
    if (modal == "saved" && !m_savedOverview) {
        for (int index = 0; index < c.hits.size(); ++index) {
            auto hit = c.hits[index].toObject();
            if (hit["action"] == "close-modal") {
                hit["action"] = "mobile:mine";
                c.hits[index] = hit;
            }
        }
    }
    if (modal == "audio-cache") {
        for (int index = 0; index < c.hits.size(); ++index) {
            auto hit = c.hits[index].toObject();
            if (hit["action"] == "close-modal") {
                hit["action"] = "audio-cache:back";
                c.hits[index] = hit;
            }
        }
    }
    if (!home && modal.isEmpty()) {
        // 详情返回现有资料库路由，不使用弹窗关闭动作。
        for (int i = 0; i < c.hits.size(); ++i) {
            auto h = c.hits[i].toObject();
            if (h["action"] == "close-modal") {
                h["action"] = lyric ? "player:lyrics-close" : comments ? "music:comments-close" : "back";
                c.hits[i] = h;
            }
        }
    }
    double end = c.contentBottom;
    if (home) {
        end = archive(c, source);
        m_maximum = std::max(0., end - c.contentBottom);
        m_scroll = std::clamp(m_scroll, 0., m_maximum);
    } else if (m_settings) {
        settings(c, source);
    } else {
        const double contentTop = terminalPage ? 130
                                  : songPage   ? (lyricVisual ? 60. : m_songLayout.panelTop - 12.)
                                  : lyric      ? lyricsTop
                                               : 158;
        c.beginContent(contentTop);
        if (modal == "player") {
            end = queue(c, newScope, source);
        } else if (modal == "audio-cache") {
            end = audioCachePage(c);
        } else if (modal == "provider") {
            end = providerPage(c, source);
        } else if (modal == "plugins") {
            end = pluginsPage(c, source);
        } else if (modal == "plugin-detail") {
            end = pluginDetailPage(c, source);
        } else if (modal == "plugin-install") {
            end = pluginInstallPage(c, source);
        } else if (modal == "search" || modal == "saved") {
            end = library(c, source);
        } else if (comments) {
            end = commentsPage(c, source);
        } else if (m_discover && modal == "discover") {
            end = discover(c);
        } else if (m_song && modal.isEmpty()) {
            end = song(c, glyphs, source);
        } else if (m_collection && modal.isEmpty()) {
            end = collection(c);
        } else {
            // 登录、确认、音质等辅助弹层沿用其现有动作；主页面均有明确的设计版式。
            double y = 158 - m_scroll;
            for (const auto &entry : m_auxiliary) {
                if (!entry.field.isEmpty()) {
                    c.fill({20, y, 353, 50}, c.surface);
                    c.border({20, y, 353, 50}, c.line);
                    c.field(entry.field, {20, y, 353, 50});
                    y += 62;
                } else if (!entry.action.isEmpty()) {
                    c.button({20, y, 353, 44}, entry.title, entry.action, entry.primary);
                    y += 54;
                } else if (!entry.image.isEmpty()) {
                    c.image(entry.image, {20, y, 180, 180});
                    y += 194;
                } else {
                    y = c.paragraph(entry.title, 20, y, 13, 353, c.muted) + 14;
                }
            }
            end = y + m_scroll + 20;
        }
        c.endContent();
        m_maximum = std::max(0., end - c.contentBottom);
        m_scroll = std::clamp(m_scroll, 0., m_maximum);
        if (!songPage) {
            c.field("compactScrollRect", {0, contentTop, 393, std::max(0., c.contentBottom - contentTop)});
        } else if (lyric && !m_songOptionsExpanded && playerModeProgress > .001) {
            const double bottom = c.fields.value("playerBounds").toObject().value("y").toDouble() / m_unit;
            c.field("compactScrollRect", {0, lyricsTop, 393, std::max(0., bottom - lyricsTop)});
        }
    }
    if (songPage) {
        if (!lyricVisual) {
            const double visibleTop = m_songLayout.panelTop;
            c.field("playerBounds", {0, visibleTop, 393, m_height - visibleTop});
        }
    } else {
        const bool settingsTab = modal == "settings" || source["providerFromCompactSettings"].toBool();
        player(c, immersive,
               home                  ? "home"
               : modal == "discover" ? "discover"
               : modal == "search"   ? "search"
               : modal == "saved"    ? "saved"
               : settingsTab         ? "settings"
                                     : "");
    }
    if (m_songOptionsExpanded && (m_song || m_lyricsPage)) {
        optionsSheet(c, source);
    }
    c.finish();
    m_fields = c.fields;
    commands = c.commands;
    hits = c.hits;
}
void ResponsiveHudLayout::player(ResponsiveHudCanvas &c, bool immersive, const QString &active) {
    const double top = c.contentBottom;
    c.fill({0, top, 393, m_height - top}, c.paper);
    c.fill({0, top, 393, .6}, c.line);
    const double fraction =
        m_player.durationMs > 0 ? std::clamp(m_player.positionMs / m_player.durationMs, 0., 1.) : 0;
    if (immersive) {
        c.fill({26, top + 19, 341, 2}, c.line);
        c.fill({26, top + 19, 341 * fraction, 2}, c.amber);
        if (m_player.seekable) {
            c.field("seek", {26, top + 9, 341, 24});
        }
        bool showPlaybackError = false;
#ifdef Q_OS_WIN
        showPlaybackError = m_player.failed && !m_player.status.isEmpty();
#endif
        if (showPlaybackError) {
            c.text(m_player.status, 26, top + 32, 10, 341, "demibold");
        } else {
            c.text(MusicData::time(QJsonObject{{"duration", m_player.positionMs}}), 26, top + 32, 10, 100,
                   "regular", c.muted);
            c.text(MusicData::time(QJsonObject{{"duration", m_player.durationMs}}), 337, top + 32, 10, 40,
                   "regular", c.muted);
        }
        const QStringList icons{m_player.liked ? "heart-filled" : "heart", "prev", {}, "next", "queue"};
        const QStringList routes{"music:like-current", "player:prev", "player:toggle", "player:next",
                                 "player:open"};
        const int controlCount = routes.size();
        for (int index = 0; index < controlCount; ++index) {
            const double x = 26 + index * (292. / (controlCount - 1));
            if (index == 2) {
                PlayerBar::appendPlayButton(c.commands, m_player, {x + 22, top + 90}, 52, c.ink, c.paper);
            } else {
                c.icon(icons[index], x + 10, top + 79, 23, c.ink);
            }
            if (index != 0 || m_player.canLike) {
                c.hit({x, top + 65, 44, 52}, routes[index],
                      QStringList{"喜欢", "上一首", m_player.playing ? "暂停" : "播放", "下一首",
                                  "队列"}[index]);
            }
        }
    } else {
        // 普通页只保留当前歌曲摘要、播放/暂停和下一首；完整控制集中到歌曲页。
        c.fill({0, top, 393 * fraction, 2}, c.amber);
        if (!m_player.cover.isEmpty()) {
            c.image(m_player.cover, {20, top + 15, 34, 34});
        } else {
            c.border({20, top + 15, 34, 34}, c.line);
        }
        c.text(m_player.title.isEmpty() ? "等待音轨" : m_player.title, 65, top + 13, 13, 202, "demibold");
        c.text(m_player.loading || m_player.failed ? m_player.status : m_player.artist, 65, top + 35, 10, 202,
               "regular", c.muted);
        c.hit({60, top + 8, 207, 48}, "player:detail", "打开当前歌曲播放页面");
        PlayerBar::appendPlayButton(c.commands, m_player, {295, top + 34}, 40, c.ink, c.paper);
        c.hit({273, top + 12, 44, 44}, "player:toggle", m_player.playing ? "暂停" : "播放");
        c.icon("next", 341, top + 24, 20);
        c.hit({329, top + 12, 44, 44}, "player:next", "下一首");
        const double nav = top + 67, cellWidth = 393. / 4;
        const double navHeight = std::max(0., m_height - BottomGestureInset - nav);
        c.fill({0, nav, 393, .7}, c.line);
        const QStringList routesNav{"home", "discover", "search", "settings"};
        const QStringList titles{"资料库", "发现", "搜索", "设置"};
        const QStringList captions{"ARCHIVE", "DISCOVER", "SEARCH", "SETTINGS"};
        const int activeIndex = routesNav.indexOf(active);
        if (activeIndex >= 0) {
            c.fill({tabIndicator("navigation", activeIndex * cellWidth + 12), nav, cellWidth - 24, 2},
                   c.amber);
        }
        for (int index = 0; index < 4; ++index) {
            const QRectF cell(index * cellWidth, nav, cellWidth, navHeight);
            const bool selected = active == routesNav[index];
            if (index > 0) {
                c.fill({cell.x(), nav + 10, .6, 23}, c.line);
            }
            c.centered(titles[index], cell.center().x(), nav + 15, 13, selected ? "demibold" : "regular",
                       selected ? c.ink : c.muted);
            c.centered(captions[index], cell.center().x(), nav + 31, 7, "regular", c.muted);
            c.hit(cell, routesNav[index], titles[index]);
        }
    }
    c.field("playerBounds", {0, top, 393, m_height - top});
}
QJsonObject ResponsiveHudLayout::state(QJsonObject s) const {
    if (!m_compact) {
        return s;
    }
    s["compactLayout"] = true;
    s["compactUnit"] = m_unit;
    s["lyricsControlsTop"] =
        (m_song ? m_songLayout.progressTop : m_height - BottomGestureInset - 250.) * m_unit;
    s["lyricsContentTop"] = (m_song ? m_songLayout.lyricsTop : TopSafeInset + 112.) * m_unit;
    s["archiveListY"] = m_archiveListY;
    s["compactScrollRect"] = m_fields.value("compactScrollRect");
    s["discoverSwipeZones"] = m_discoverSwipeZones;
    QJsonObject discoverOffsets;
    for (auto it = m_discoverHorizontal.cbegin(); it != m_discoverHorizontal.cend(); ++it) {
        discoverOffsets[it.key()] = it.value();
    }
    s["discoverHorizontalOffsets"] = discoverOffsets;
    s["songPanelTop"] = m_fields.value("songPanelTop");
    s["songPanelTransition"] = m_fields.value("songPanelTransition");
    s["modalOffset"] = 0;
    for (const auto &name : {"playerBounds", "seek", "volume"}) {
        s[name] = m_fields.contains(name) ? m_fields.value(name) : QJsonValue(QJsonValue::Null);
    }
    s["searchListWidth"] = 0;
    s["searchListHeight"] = 0;
    s["settingsSearchRect"] = s["modal"] == "settings" && m_fields.contains("settingsSearch")
                                  ? m_fields.value("settingsSearch")
                                  : QJsonValue(QJsonValue::Null);
    s["settingsScrollRect"] = s["modal"] == "settings" && m_fields.contains("settingsScroll")
                                   ? m_fields.value("settingsScroll")
                                   : QJsonValue(QJsonValue::Null);
    auto input = m_fields.value("input").toObject();
    if (input.isEmpty()) {
        for (const auto &name : {"account", "captcha", "submit"}) {
            if (m_fields.contains(name)) {
                input = m_fields[name].toObject();
                break;
            }
        }
    }
    s["inputX"] = input["x"];
    s["inputY"] = input["y"];
    s["inputWidth"] = input["width"];
    s["inputHeight"] = input["height"];
    s["compactInputVisible"] = !input.isEmpty();
    for (const auto &name : {QString("account"), QString("captcha"), QString("submit")}) {
        s["compact" + name] = m_fields.value(name);
    }
    return s;
}
/** 接近移动内容末尾时交回原控制器续载，不把分页状态复制到布局层。 */
bool ResponsiveHudLayout::nearEnd() const {
    if (m_archiveActive) {
        return m_archiveOffset >= std::max(0., (m_archiveCount - 3) * ArchiveRowHeight);
    }
    return m_scroll >= std::max(0., m_maximum - 160);
}

double ResponsiveHudLayout::archiveScrollMaximum() const {
    return std::max(0., (m_archiveCount - 1) * ArchiveRowHeight);
}

double ResponsiveHudLayout::scrollMaximum(const QString &discoverRail) const {
    if (!discoverRail.isEmpty()) {
        return m_discoverHorizontalMaximum.value(discoverRail);
    }
    return m_archiveActive ? archiveScrollMaximum() : m_maximum;
}

double ResponsiveHudLayout::scrollOffset(const QString &discoverRail) const {
    if (!discoverRail.isEmpty()) {
        return m_discoverHorizontal.value(discoverRail);
    }
    if (m_archiveActive) {
        return m_archiveOffset;
    }
    return m_lyricsPage && m_followLyrics ? m_lyricScroll : m_scroll;
}

bool ResponsiveHudLayout::scroll(double distance, const QString &discoverRail) {
    if (!m_compact || !std::isfinite(distance)) {
        return false;
    }
    if (!discoverRail.isEmpty()) {
        scrollDiscoverRail(discoverRail, distance / m_unit);
        return true;
    }
    // 主界面列表保留连续位移；拖动结束后由绘制阶段吸附到最近一行。
    if (m_archiveActive) {
        m_archiveCurve.reset();
        m_archiveLastScroll = m_time;
        m_archiveOffset = std::clamp(m_archiveOffset + distance / m_unit, 0., archiveScrollMaximum());
        const int selected = int(std::lround(m_archiveOffset / ArchiveRowHeight));
        if (selected != m_archiveSelected) {
            m_archiveSelected = selected;
            m_archiveSelection = selected;
        }
        return true;
    }
    // 跟随播放时先接管当前动画位置，拖动不会跳回旧偏移。
    if (m_lyricsPage) {
        m_lyricLineUpdates = 0;
        if (m_followLyrics) {
            m_scroll = m_lyricScroll;
            m_followLyrics = false;
        }
    }
    const double next = std::clamp(m_scroll + distance / m_unit, 0., m_maximum);
    m_scroll = next;
    return true;
}

void ResponsiveHudLayout::scrollDiscoverRail(const QString &group, double designDistance) {
    auto offset = m_discoverHorizontal.find(group);
    if (offset != m_discoverHorizontal.end() && std::isfinite(designDistance)) {
        const double maximum = m_discoverHorizontalMaximum.value(group);
        offset.value() = std::clamp(offset.value() + designDistance, 0., maximum);
    }
}

bool ResponsiveHudLayout::stopFlick() {
    if (!m_scrollFlick) {
        return false;
    }
    m_scrollFlick.reset();
    if (m_archiveActive) {
        m_archiveReleaseRequested = !m_reduced;
    }
    return true;
}

bool ResponsiveHudLayout::startFlick(double stageVelocity, const QString &discoverRail) {
    if (!m_compact || m_reduced || (!m_archiveActive && !m_fields.contains("compactScrollRect"))) {
        return false;
    }
    const double offset = scrollOffset(discoverRail);
    const double maximum = scrollMaximum(discoverRail);
    if (const auto curve = HudScroll::Flick::begin(offset, maximum, stageVelocity / m_unit, m_time)) {
        m_scrollFlick = ScrollFlick{*curve, discoverRail};
        return true;
    }
    return false;
}

double ResponsiveHudLayout::advanceFlick() {
    if (!m_scrollFlick || m_reduced) {
        stopFlick();
        return 0.;
    }
    const auto &flick = *m_scrollFlick;
    const bool vertical = flick.discoverRail.isEmpty();
    const double offset = scrollOffset(flick.discoverRail);
    const double maximum = scrollMaximum(flick.discoverRail);
    const double next = flick.curve.sample(m_time);
    const double distance = std::clamp(next, 0., maximum) - offset;
    if (distance != 0.) {
        scroll(distance * m_unit, flick.discoverRail);
    }
    if (flick.curve.finished(m_time, next, maximum)) {
        stopFlick();
    }
    return vertical ? distance : 0.;
}

bool ResponsiveHudLayout::handleAction(const QString &action) {
    if (!m_compact) {
        return false;
    }
    if (action == "mobile:archive-begin") {
        m_archiveDragging = true;
        m_archiveCurve.reset();
        m_archiveReleaseRequested = false;
        return true;
    }
    if (action == "mobile:archive-release") {
        m_archiveDragging = false;
        m_archiveReleaseRequested = !m_reduced;
        if (m_reduced) {
            m_archiveOffset = std::round(m_archiveOffset / ArchiveRowHeight) * ArchiveRowHeight;
            m_archiveCurve.reset();
        }
        return true;
    }
    // 分类或筛选切换会重建内容，先复位纵向与各横向轨道，再由原控制器加载。
    if (action.startsWith("discover:tab:") || action.startsWith("discover:area:") ||
        action.startsWith("discover:category:") || action == "discover:categories" ||
        action == "discover:categories-retry" || action.startsWith("discover:category-page:")) {
        m_scroll = 0;
        m_discoverHorizontal.clear();
        m_discoverHorizontalMaximum.clear();
        m_discoverSwipeZones = {};
        m_discoverTabKey.clear();
    }
    if (action.startsWith("mobile:discover-scroll:")) {
        const auto parts = action.split(':');
        bool valid = false;
        const double delta = parts.value(3).toDouble(&valid);
        if (valid) {
            // 手指向左拖动（负位移）时轨道向右推进。
            scrollDiscoverRail(parts.value(2), -delta);
        }
        return true;
    }
    // 主界面列表点选：直接对齐到固定槽位，再由 takeArchiveSelection 交给音乐层。
    if (m_archiveActive && action.startsWith("mobile:archive:")) {
        const int index = action.mid(15).toInt();
        m_archiveOffset = std::clamp(index * ArchiveRowHeight, 0., archiveScrollMaximum());
        m_archiveCurve.reset();
        m_archiveSelection = index;
        m_archiveSelected = index;
        return true;
    }
    if (action == "mobile:mine") {
        m_savedOverview = true;
        m_scroll = 0;
        return true;
    }
    if (action == "saved") {
        m_savedOverview = true;
    }
    if (action.startsWith("music:collection:")) {
        m_savedOverview = false;
        m_scroll = 0;
    }
    if (action == "mobile:song-options") {
        m_songOptionsExpanded = !m_songOptionsExpanded;
        return true;
    }
    if (action.startsWith("music:") || action.startsWith("tab:")) {
        m_songOptionsExpanded = false;
    }
    if (action == "mobile:queue-modes") {
        m_queueModesExpanded = !m_queueModesExpanded;
        return true;
    }
    if (action.startsWith("player:mode:")) {
        m_queueModesExpanded = false;
    }
    if (action == "player:lyrics-follow" && !m_followLyrics) {
        m_followLyrics = true;
        m_lyricLineUpdates = 0;
        m_lyricScroll = m_scroll;
        m_lyricTarget.reset();
        m_lyricCurve.reset();
    }
    return false;
}

QPair<int, int> ResponsiveHudLayout::resultWindow(int count, bool search, bool gallery, bool liked) const {
    const double top = search ? 266 : liked ? 413 : gallery ? 211 : 294;
    const int columns = gallery ? 2 : 1;
    const double stride = gallery ? 224 : 68;
    const int rows = (count + columns - 1) / columns;
    const int first = std::clamp(int(std::floor((m_scroll + (search ? 130 : 158) - top) / stride)), 0, rows);
    const int last = std::clamp(
        int(std::ceil((m_scroll + m_height - BottomGestureInset - 110 - top) / stride)), first, rows);
    return {first * columns, std::min(count, last * columns)};
}

/** 指示条共享位置插值；再次点击时从当前画面位置接续，不会跳回上一格。 */
double ResponsiveHudLayout::tabIndicator(const QString &group, double target) {
    if (!m_indicators.contains(group)) {
        m_indicators[group] = {target, target, m_time - .24};
    }
    auto &indicator = m_indicators[group];
    const auto sample = [&] {
        const double progress = std::clamp((m_time - indicator.start) / .24, 0., 1.);
        return indicator.from + (indicator.target - indicator.from) * (1 - std::pow(1 - progress, 3));
    };
    if (target != indicator.target) {
        indicator.from = sample();
        indicator.target = target;
        indicator.start = m_time;
    }
    return m_reduced ? target : sample();
}

/** 单页发现只预取纵向可见栏目中横向接近视口的封面，避免整页封面同时加载造成缓存抖动。 */
QVector<QPair<int, int>>
ResponsiveHudLayout::discoverVisibleEntries(const DiscoverMusicCard::Model &model) const {
    QVector<QPair<int, int>> result;
    if (!m_compact || !model.onePage) {
        return result;
    }
    constexpr double contentTop = 130.;
    constexpr double discoverBottomInset = 34. + 110.;
    const double viewportTop = m_scroll;
    const double viewportBottom = m_scroll + std::max(0., m_height - discoverBottomInset - contentTop);
    double cursor = 0;
    for (int index = 0; index < model.sections.size(); ++index) {
        const auto &section = model.sections.at(index);
        const double cardHeight = section.entries.isEmpty() ? 70. : (section.featured ? 306. : 210.) + 18.;
        const double sectionHeight = 38. + cardHeight;
        if (cursor + sectionHeight >= viewportTop && cursor <= viewportBottom) {
            const double cardWidth = section.featured ? DiscoverFeatureWidth : DiscoverCardWidth;
            const double stride = cardWidth + (section.featured ? DiscoverFeatureGap : DiscoverCardGap);
            const double offset = m_discoverHorizontal.value(section.id);
            const int first = std::max(0, int(std::floor(offset / stride)) - 1);
            for (int position = first; position < section.entries.size(); ++position) {
                const double left = position * stride - offset;
                if (left >= 353.) {
                    break;
                }
                if (left + cardWidth > 0.) {
                    result.append({index, position});
                }
            }
        }
        cursor += sectionHeight;
    }
    return result;
}

void ResponsiveHudLayout::focusDiscoverSection(const QString &id) {
    if (!m_discover) {
        return;
    }
    double cursor = 0;
    for (const auto &section : m_discover->sections) {
        if (section.id == id) {
            m_scroll = std::max(0., cursor - 8.);
            return;
        }
        const double cardHeight = section.entries.isEmpty() ? 70. : (section.featured ? 306. : 210.) + 18.;
        cursor += 38. + cardHeight;
    }
}

bool ResponsiveHudLayout::animating(double time) const {
    if (m_reduced || !m_compact) {
        return false;
    }
    if (m_scrollFlick) {
        return true;
    }
    for (const auto &indicator : m_indicators) {
        if (time < indicator.start + .24) {
            return true;
        }
    }
    if (m_lyricsPage && m_followLyrics && m_lyricCurve &&
        time < m_lyricCurve->start + m_lyricCurve->duration) {
        return true;
    }
    const bool unsettled =
        std::abs(m_archiveOffset - std::round(m_archiveOffset / ArchiveRowHeight) * ArchiveRowHeight) > .01;
    return m_archiveActive &&
           (m_archiveReleaseRequested || m_archiveCurve.has_value() || (!m_archiveDragging && unsettled));
}
