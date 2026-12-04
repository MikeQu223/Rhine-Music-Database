#include "NativeHud.h"
#include "CollectionDetailCard.h"
#include "DiscoverArtwork.h"
#include "MusicData.h"
#include "ProviderRegistry.h"
#include "SongDetailCard.h"
#include <QTextBoundaryFinder>
#include <QTimer>
#include <algorithm>
#include <cmath>

QString NativeHud::body() const {
    const auto item = m_music->current;
    if (m_music->isLocal()) {
        return item["path"].toString() + "\n" + item["format"].toString() + " / " +
               QString::number(item["sampleRate"].toInt()) + " Hz / " +
               QString::number(item["bitrate"].toInt()) + " kbps";
    }
    if (item.isEmpty()) {
        return {};
    }
    if (item["kind"] == "song") {
        if (tab == "overview") {
            const auto wiki = item["wiki"].toString();
            if (!wiki.isEmpty()) {
                return wiki;
            }
            return m_music->detailLoading ? "正在读取歌曲百科…" : "暂无歌曲百科";
        }
        auto date = item["date"].toString();
        auto description = item["description"].toString();
        if (date.isEmpty()) {
            date = "暂无";
        }
        if (description.isEmpty()) {
            description = "暂无专辑介绍";
        }
        return "专辑：" + item["album"].toString() + "\n歌手：" + item["artist"].toString() + "\n发行日期：" +
               date + "\n" + description;
    }
    if (tab == "overview") {
        const auto description = item["description"].toString();
        return description.isEmpty() ? "暂无简介" : description;
    }
    return "编号：" + item["id"].toString() + "\n名称：" + item["title"].toString() + "\n" +
           item["artist"].toString() + "\n已载入 " + QString::number(m_music->tracks.size()) + " 首";
}

QString NativeHud::detailIdLabel(const QString &raw) {
    if (raw.isEmpty()) {
        return {};
    }
    if (raw != m_detailIdRaw) {
        m_detailIdRaw = raw;
        m_detailIdStart = lastTime;
        const QStringView digits = QStringView(raw).sliced(raw.startsWith("0x", Qt::CaseInsensitive) ? 2 : 0);
        const bool hex = !digits.isEmpty() && std::all_of(digits.begin(), digits.end(), [](QChar c) {
            return (c >= u'0' && c <= u'9') || (c >= u'A' && c <= u'F') || (c >= u'a' && c <= u'f');
        });
        m_detailIdCharacters.clear();
        QTextBoundaryFinder boundaries(QTextBoundaryFinder::Grapheme, raw);
        qsizetype start = 0;
        while (m_detailIdCharacters.size() < 10) {
            const auto end = boundaries.toNextBoundary();
            if (end < 0) {
                break;
            }
            const auto character = raw.mid(start, end - start);
            m_detailIdCharacters.append(hex ? character.toUpper() : character);
            start = end;
        }
    }
    m_detailIdDrawn = true;
    const double elapsed = std::max(0., lastTime - m_detailIdStart);
    if (reduced || elapsed >= DetailIdStep * m_detailIdCharacters.size()) {
        return m_detailIdCharacters.join(QString());
    }
    constexpr QLatin1StringView noise("7@A4#B9%2D5&3F8?");
    const int settled = int(elapsed / DetailIdStep);
    const int tick = int(elapsed / .035);
    QString label;
    for (int i = 0; i < m_detailIdCharacters.size(); ++i) {
        if (i < settled) {
            label += m_detailIdCharacters[i];
        } else {
            label += noise[(tick * 3 + i * 7) % noise.size()];
        }
    }
    return label;
}

void NativeHud::detail(double width, double opacity) {
    auto &music = *m_music;
    const auto item = music.current;
    if (item.isEmpty()) {
        archive(width);
        return;
    }
    if (item["kind"] != "song") {
        container(width, opacity);
        return;
    }
    if (commentsMode && (!music.commentsAvailable())) {
        commentsMode = false;
        if (tab == "comments") {
            tab = "overview";
        }
    }
    if (commentsMode && CommentsController::trackKey(item) != commentsTrackKey) {
        commentsMode = false;
        if (tab == "comments") {
            tab = "overview";
        }
    }
    const auto x = width * 0.56;
    const auto usable = width - x - 59;
    constexpr double gap = 12;
    const auto buttonWidth = (usable - gap * 2) / 3;
    const auto bounds = detailBounds(width);
    const bool useGlass = !lyricsMode && modal.isEmpty() && !bounds.isEmpty();
    const bool appleGlass = useGlass && m_glassBackend == GlassBackend::Apple;
    const bool frosted = useGlass && m_glassBackend == GlassBackend::Frosted;
    QJsonArray underlay;
    const auto finishCard = [&] {
        restore();
        if (appleGlass) {
            movePageToGlass(bounds, std::move(underlay));
        }
    };
    if (!m_responsive.compact()) {
        save();
        alpha(opacity);
        if (frosted) {
            paintFrostedPage(bounds);
        } else if (!lyricsMode && !appleGlass) {
            fill(bounds.x(), bounds.y(), bounds.width(), bounds.height(),
                 dark ? QJsonArray{0.08, 0.095, 0.09, 0.96} : QJsonArray{0.973, 0.969, 0.933, 0.96});
        }
        if (music.archiveCanReturnToPlaybackSource()) {
            control("← 返回正在播放的列表", 59, 211, 310, "archive:return-playing");
        }
        text(detailIdLabel(item["id"].toString()), 60, 845, 37);
        text("MUSIC DATABASE", 60, 893, 10);
        text("DRAG TO INSPECT", 60, 917, 10);
        button("查看封面 ↗", 60, 944, 260, 35, "viewer", 14);
        if (lyricsMode) {
            lyricsPanel(x, usable);
            restore();
            return;
        }
        if (appleGlass) {
            restore();
            underlay.swap(commands);
            save();
            alpha(opacity);
        }
        if (commentsMode) {
            commentsPanel(x, usable);
            finishCard();
            return;
        }
    }
    // 控制器只整理真实数据与可用动作，独立卡片组件只负责绘制。
    SongDetailCard::Model card;
    card.x = x;
    card.width = usable;
    card.dark = dark;
    card.local = music.isLocal();
    card.id = item["id"].toString();
    card.title = item["title"].toString();
    card.textScale = textScale();
    const auto titleLines =
        m_responsive.compact() ? QStringList{} : m_glyphs->wrap(card.title, usable, 32, "bold");
    card.titleLines = titleLines.mid(0, 2);
    if (titleLines.size() > 2) {
        card.titleLines[1] += "…";
    }
    card.artist = item["artist"].toString();
    card.album = item["album"].toString();
    card.duration = MusicData::time(item);
    card.tab = tab;
    card.trackCount = std::max(music.tracks.size(), music.trackIDs.size());
    card.comments = item["kind"] == "song" && music.commentsAvailable();
    card.playback = "面板内播放";
    if (PlatformFeatures::OfficialPlayback) {
        card.playback = music.isLocal() ? "本地文件 / 面板内播放" : "面板内播放 / 官方入口";
    }
    const auto &player = music.player;
    const bool isCurrent = PlaybackQueue::identity(item) == PlaybackQueue::identity(player.current) &&
                           !player.loading && !player.failed;
    auto quality = isCurrent ? player.actualQuality : QString();
    if (music.isLocal()) {
        quality = MusicPlayer::localQuality(item);
    }
    const auto qualityInfo = ProviderRegistry::instance().qualityDescription(music.provider, quality);
    auto badgeId = qualityInfo["badge"].toString();
    if (badgeId.isEmpty() && (quality == "sq" || quality == "hq" || quality == "hires")) {
        badgeId = quality;
    }
    card.badgeKey = badgeId.isEmpty() ? QString() : "quality:" + music.provider + ":" + badgeId;
    const auto badge = quality.isEmpty() || card.badgeKey.isEmpty() ? QImage() : m_host->image(card.badgeKey);
    if (!badge.isNull()) {
        card.badgeWidth = std::min(22.0 * badge.width() / badge.height(), (usable - gap) / 2 - 12);
    }
    if (!quality.isEmpty()) {
        auto title = qualityInfo["title"].toString();
        if (title.isEmpty()) {
            title = ProviderRegistry::instance().qualityLabel(
                music.provider, quality,
                quality == "standard" ? QStringLiteral("标准") : QStringLiteral("高品质"));
        }
        card.quality = title;
        card.qualityTextWidth = m_glyphs->widthAtSize(title, 15 * textScale(), QStringLiteral("regular"));
    }
    card.cached = isCurrent && !music.isLocal() && player.cachedPlayback;
    card.primaryActions = {{"▶ 播放歌曲", "music:play"}, {}, {}};
    const auto playlist = openedPlaylistContext();
    const bool hasPlaylistFeedback = m_playlistFeedbackKey == music.uid + ":" + PlaybackQueue::identity(item);
    if (music.canMutate("/like") && (!music.isSiren() || item["kind"] == "song")) {
        bool liked = (music.likedIDs && MusicData::indexOf(*music.likedIDs, item["id"]) >= 0) ||
                     MusicData::indexOfId(music.lists[1], item["id"].toString()) >= 0;
        QString label = liked ? "♥ 已喜欢" : "♡ 喜欢";
        if (!music.uid.isEmpty() && music.supportsOperation("subscriptionStatus")) {
            const auto state = music.subscriptionStates.value(item["key"].toString(), "unknown");
            if (state == "subscribed") {
                liked = true;
                label = "♥ 已喜欢";
            } else if (state == "not-subscribed") {
                liked = false;
                label = "♡ 喜欢";
            }
        }
        card.primaryActions[1] = {label, "music:like"};
        QString addLabel = playlist && playlist->contained ? "＋ 加入其他歌单" : "＋ 加入歌单";
        if (hasPlaylistFeedback) {
            addLabel = m_playlistFeedback.value("add", addLabel);
        }
        card.primaryActions[2] = {addLabel, "music:add-to-playlist"};
    }
    const bool hasPlaybackFeedback = m_songQueueFeedbackKey == music.uid + ":" + PlaybackQueue::identity(item);
    card.secondaryActions = {{}, {}, {}, {}};
    const auto enqueueLabel = hasPlaybackFeedback ? m_songQueueFeedback.value("enqueue", "＋ 加入队列")
                                                : QStringLiteral("＋ 加入队列");
    card.secondaryActions[0] = {enqueueLabel, "music:enqueue"};
    const auto nextLabel = hasPlaybackFeedback ? m_songQueueFeedback.value("play-next", "▷ 下一首播放")
                                               : QStringLiteral("▷ 下一首播放");
    card.secondaryActions[1] = {nextLabel, "music:play-next"};
    const bool hasArtist = !item["artists"].toArray().isEmpty();
    const bool hasAlbum = !item["albumID"].toString().isEmpty();
    if (hasArtist) {
        card.secondaryActions[2] = {hasAlbum ? "歌手作品" : "↗ 歌手作品", "music:artist:0"};
    }
    if (hasAlbum) {
        card.secondaryActions[hasArtist ? 3 : 2] = {"打开专辑", "music:open-album"};
    }
    const SongDetailCard::Canvas canvas{
        [this](double x, double y, double width, double height, QJsonArray color) {
            fill(x, y, width, height, color);
        },
        [this](QString value, double x, double y, double size, QString weight, QJsonArray color) {
            text(value, x, y, size, weight, 0, color);
        },
        [this](QString value, double x, double y, double size, double width, QString weight) {
            limited(value, x, y, size, width, weight);
        },
        [this](QString value, double size, double width, QString weight) {
            return fit(value, size, width, weight);
        },
        [this](double x, double y, double width, double height, QString action, QString label) {
            hit(x, y, width, height, action, label);
        },
        [this](QString key, double x, double y, double width, double height) {
            image(key, x, y, width, height);
        }};
    if (m_responsive.compact()) {
        m_responsive.setSong(card);
        return;
    }
    SongDetailCard::paint(card, canvas);
    if (tab == "history") {
        albumTrackList(x, usable);
    } else {
        const auto lines = m_glyphs->wrap(body(), usable, 16);
        bodyOffset = std::min(bodyOffset, std::max(0, int(lines.size()) - 3));
        for (int index = 0; index < std::min(3, int(lines.size()) - bodyOffset); ++index) {
            text(lines.at(bodyOffset + index), x, 790 + index * 31, 16);
        }
        hit(x, 786, usable, std::min(3, int(lines.size()) - bodyOffset) * 31, "detail:copy",
            "点击复制完整内容");
    }
    rule(x, 898, usable, 0.18);
    if (PlatformFeatures::OfficialPlayback && !music.isLocal()) {
        const auto official = ProviderRegistry::instance().text(music.provider, "officialEntry");
        button(official.isEmpty() ? music.providerName() + " ↗" : official, x, 910, buttonWidth, 44,
               "music:official", 13);
    }
    if (ProviderRegistry::instance().capability(music.provider, "preview", false)) {
        button("试听片段", x + buttonWidth + gap, 910, buttonWidth, 44, "music:preview", 13);
    }
    if (playlist && playlist->contained) {
        auto label = QStringLiteral("从歌单移除");
        if (hasPlaylistFeedback) {
            label = m_playlistFeedback.value("remove", label);
        }
        button(fit(label, 13, buttonWidth - 12), x + (buttonWidth + gap) * 2, 910, buttonWidth, 44,
               "music:remove-track", 13);
    }
    finishCard();
}

void NativeHud::albumTrackList(double x, double width) {
    constexpr double top = 632;
    constexpr double rowHeight = 52;
    const auto &music = *m_music;
    if (music.tracks.isEmpty()) {
        text(music.detailLoading || music.trackLoad ? "正在载入曲目…" : "暂无曲目信息", x, top + 10, 15);
        return;
    }

    const int maxOffset = std::max(0, int(music.tracks.size()) - AlbumTrackRowCount);
    trackOffset = std::clamp(trackOffset, 0, maxOffset);
    const auto songs = MusicData::slice(music.tracks, trackOffset, AlbumTrackRowCount);
    const auto current = PlaybackQueue::identity(music.current);
    const auto scale = textScale();
    const auto titleSize = std::min(15., 21. / scale);
    const auto artistSize = std::min(11., 15. / scale);
    const auto numberSize = std::min(12., 17. / scale);
    const auto arrowSize = std::min(18., 22. / scale);
    const auto foreground = ink();
    const QJsonArray muted = dark ? QJsonArray{0.64, 0.67, 0.66, 1} : QJsonArray{0.32, 0.34, 0.33, 1};
    const QJsonArray indexBg = dark ? QJsonArray{0.095, 0.108, 0.115, 1}
                                   : QJsonArray{0.92, 0.91, 0.87, 1};
    const QJsonArray selectedBg = dark ? QJsonArray{0.15, 0.162, 0.167, 1}
                                      : QJsonArray{0.88, 0.875, 0.825, 1};
    const QJsonArray accent = dark ? QJsonArray{0.949, 0.675, 0.161, 1}
                                  : QJsonArray{0.769, 0.357, 0., 1};
    const double titleX = x + 62;
    const double durationRight = x + width - 43;
    const double titleWidth = durationRight - titleX - 68;
    fill(x, top, 46, songs.size() * rowHeight, indexBg);
    for (int index = 0; index < songs.size(); ++index) {
        const int position = trackOffset + index;
        const auto song = songs.at(index).toObject();
        const double y = top + index * rowHeight;
        const bool selected = !current.isEmpty() && PlaybackQueue::identity(song) == current;
        if (selected) {
            fill(x, y, width, rowHeight, selectedBg);
            fill(x, y + 10, 3, rowHeight - 20, accent);
        }
        const auto number = MusicData::pad(position + 1);
        text(number, x + (46 - m_glyphs->width(number, numberSize)) / 2,
             y + 25 - numberSize * scale / 2, numberSize, "regular", 0, selected ? foreground : muted);
        const auto title = song["title"].toString(QStringLiteral("—"));
        const auto artist = song["artist"].toString();
        const auto duration = song["duration"].toDouble() > 0 ? MusicData::time(song) : QStringLiteral("—");
        const auto titleY = artist.isEmpty() ? y + 24 - titleSize * scale / 2 : y + 16 - titleSize * scale / 2;
        limited(title, titleX, titleY, titleSize, titleWidth, "demibold");
        if (!artist.isEmpty()) {
            text(fit(artist, artistSize, titleWidth), titleX, y + 35 - artistSize * scale / 2,
                 artistSize, "regular", 0, muted);
        }
        text(duration, durationRight - m_glyphs->width(duration, numberSize),
             y + 25 - numberSize * scale / 2, numberSize, "regular", 0, muted);
        text("›", x + width - 23, y + 23 - arrowSize * scale / 2, arrowSize, "regular", 0, muted);
        rule(titleX, y + rowHeight - 1, width - (titleX - x), 0.12);
        hit(x, y, width, rowHeight, "music:album-track:" + QString::number(position), title);
    }
    if (maxOffset > 0) {
        constexpr double height = AlbumTrackRowCount * rowHeight;
        const auto thumb = std::max(24., height * AlbumTrackRowCount / music.tracks.size());
        auto rail = foreground;
        rail[3] = 0.14;
        fill(x + width + 8, top, 2, height, rail);
        fill(x + width + 8, top + double(trackOffset) / maxOffset * (height - thumb), 2, thumb, muted);
    }
}

/** 歌词内容、注音或宽度变化时排版；播放进度只更新可见行和滚动。 */
void NativeHud::lyricsPanel(double x, double width) {
    const auto fontScale = lyricsFontScale();
    auto &player = m_music->player;
    auto &lyrics = player.lyrics;
    auto muted = ink();
    muted[3] = 0.45;
    limited(player.current.value("title").toString(), x, 278, 20, width - 85, "demibold");
    limited(player.current.value("artist").toString(), x, 310, 13, width - 85);
    button("关闭", x + width - 60, 278, 60, 40, "player:lyrics-close", 14);
    const auto currentProvider = player.current.value("provider").toString();
    if (currentProvider == "local" || currentProvider == "siren") {
        button("歌词来源 ⌃", x + 156, 914, 120, 32, "player:lyrics-sources", 13);
    }
    constexpr double top = 360;
    constexpr double bottom = 889;
    const auto document = lyrics.document();
    const auto timedLines = document["lines"].toArray();
    const bool timed = !timedLines.isEmpty();
    const auto lines = timed ? timedLines : m_lyricDisplay.cantonesePlainLines();
    if (lines.isEmpty()) {
        save();
        clip(x, top, width, bottom - top);
        const auto plain = document["plainText"].toString();
        auto message = plain.isEmpty() ? lyrics.message : plain;
        if (message.isEmpty()) {
            message = "播放歌曲后显示歌词";
        }
        const auto size = (plain.isEmpty() ? 24 : 27) * fontScale;
        const auto rows = m_glyphs->wrap(message, width - 24, size);
        const auto lineStep = 48 * textScale() * fontScale;
        const auto visibleRows = std::min(9, std::max(1, int((bottom - top - 55) / lineStep) + 1));
        m_lyricsPlainOffset = std::min(m_lyricsPlainOffset, std::max(0, int(rows.size()) - visibleRows));
        for (int index = 0; index < std::min(visibleRows, int(rows.size()) - m_lyricsPlainOffset); ++index) {
            text(rows.at(m_lyricsPlainOffset + index), x, top + 55 + index * lineStep, size, "bold", 0,
                 muted);
        }
        restore();
        if (lyrics.status == "error" || lyrics.status == "empty") {
            button("重新查找歌词 ↗", x, 909, 170, 36, "player:lyrics-retry", 14);
        } else if (m_lyricDisplay.canSetCantonese()) {
            button("歌词选项 ⌃", x, 914, 144, 32, "player:lyrics-offset", 13);
        }
        return;
    }
    const auto controls = m_lyricDisplay.controls();
    const double contentWidth = controls.isEmpty() ? width : width - 64;
    if (m_lyricsDocument != document || m_lyricsWidth != contentWidth || m_lyricsFontScale != fontScale) {
        m_lyricsDocument = document;
        m_lyricsWidth = contentWidth;
        m_lyricsFontScale = fontScale;
        m_lyricsLayout.clear();
        double height = 0;
        const auto annotations = m_lyricDisplay.annotations();
        for (qsizetype index = 0; index < lines.size(); ++index) {
            auto row = LyricPronunciation::layoutRow(*m_glyphs, lines.at(index).toObject(),
                                                     annotations.at(index), contentWidth - 24, false,
                                                     m_lyricDisplay.showTranslation(), fontScale);
            row.top = height;
            height += row.height + row.gap;
            m_lyricsLayout.append(std::move(row));
        }
        const auto &last = m_lyricsLayout.constLast();
        m_lyricsBrowseMaximum = timed ? last.top : std::max(0., last.top + last.height + 64 - (bottom - top));
        m_lyricsBrowse.reset();
        m_lyricsLastIndex = timed ? lyrics.index : -1;
        m_lyricsLineUpdates = 0;
        m_lyricsPlainOffset = 0;
        m_lyricsTarget.reset();
        m_lyricsCurve.reset();
        m_lyricsScroll =
            m_lyricsLayout.at(std::clamp(m_lyricsLastIndex, 0, int(m_lyricsLayout.size()) - 1)).top;
    }
    // 每更新两行歌词重置歌词位置
    if (timed && lyrics.index != m_lyricsLastIndex) {
        m_lyricsLastIndex = lyrics.index;
        if (m_lyricsBrowse && lyrics.index >= 0 && ++m_lyricsLineUpdates >= 2) {
            m_lyricsLineUpdates = 0;
            m_lyricsBrowse.reset();
        }
    }
    const auto active = std::clamp(m_lyricsLastIndex, 0, int(m_lyricsLayout.size()) - 1);
    const bool browsing = m_lyricsBrowse.has_value();
    const auto target = m_lyricsBrowse.value_or(m_lyricsLayout.at(active).top);
    const auto sample =
        m_lyricsCurve ? m_lyricsCurve->sample(lastTime) : std::array<double, 2>{m_lyricsScroll, 0};
    m_lyricsScroll = sample[0];
    if (!m_lyricsTarget || target != *m_lyricsTarget) {
        m_lyricsTarget = target;
        if (reduced) {
            m_lyricsScroll = target;
            m_lyricsCurve.reset();
        } else {
            m_lyricsCurve.emplace(sample[0], target, sample[1], lastTime, browsing ? 0.18 : 0.42);
        }
    }
    const double focusY = top + (timed ? 155 : 32);
    const auto activeTime =
        timed && lyrics.index >= 0 ? lines.at(active).toObject()["startMs"] : QJsonValue();
    const bool blurFollowing = m_host->preference("lyrics-blur") != "off";
    save();
    clip(x - 4, top, contentWidth + 8, bottom - top);
    for (int index = 0; index < lines.size(); ++index) {
        const auto line = lines.at(index).toObject();
        const auto &row = m_lyricsLayout.at(index);
        const auto y = focusY + row.top - m_lyricsScroll;
        const double height = row.height;
        if (y + height < top || y > bottom) {
            continue;
        }
        auto color = ink();
        const bool isActive = timed && lyrics.index >= 0 && line["startMs"] == activeTime;
        const bool blurred = timed && blurFollowing && !browsing && lyrics.index >= 0 && index > lyrics.index;
        const auto edge = std::clamp(std::min((y + height - top) / 55, (bottom - y) / 55), 0.0, 1.0);
        const double inactiveOpacity = !timed || browsing ? 0.78 : 0.28;
        color[3] = (isActive ? 1 : inactiveOpacity) * edge;
        for (const auto &run : row.runs) {
            using LyricPronunciation::Role;
            const bool original = run.role == Role::Original;
            const auto weight = original || run.role == Role::Translation ? "bold" : "regular";
            auto runColor = color;
            if (!original) {
                runColor[3] = color.at(3).toDouble() * (run.role == Role::Translation ? 0.65 : 0.82);
            }
            if (blurred) {
                blurText(run.text, x + run.x, y + run.y, run.size, weight, 0, runColor, original ? 2.0 : 1.4);
            } else {
                text(run.text, x + run.x, y + run.y, run.size, weight, 0, runColor);
            }
        }
        if (timed && player.state["seekable"].toBool()) {
            const auto hitY = std::max(top, y);
            const auto label = line["text"].toString();
            hit(x, hitY, contentWidth, std::max(0.0, std::min(bottom, y + height + 20) - hitY),
                "player:lyric-line:" + QString::number(index), label.isEmpty() ? "间奏" : label);
        }
    }
    restore();
    constexpr double diameter = 44;
    constexpr double buttonStep = 54;
    const double controlX = x + width - diameter - 4;
    double controlY = bottom - 6 - controls.size() * buttonStep + (buttonStep - diameter);
    for (const auto &value : controls) {
        const auto toggle = value.toObject();
        const bool selected = toggle["selected"].toBool();
        auto color = ink();
        color[3] = selected ? 1. : .55;
        auto border = color;
        border[3] = selected ? .56 : .24;
        op({"ellipse-stroke", border, controlX, controlY, diameter, diameter, 1.4});
        const auto glyph = toggle["glyph"].toString();
        const auto size = std::min(21., 30. / textScale());
        const auto bounds = m_glyphs->bounds(glyph, size, "regular");
        text(glyph, controlX + (diameter - bounds["width"].toDouble()) / 2 - bounds["x"].toDouble(),
             controlY + (diameter - bounds["height"].toDouble()) / 2 - bounds["y"].toDouble(), size,
             "regular", 0, color);
        hit(controlX, controlY, diameter, diameter, toggle["action"].toString(), toggle["label"].toString());
        controlY += buttonStep;
    }
    if (timed || m_lyricDisplay.canSetCantonese()) {
        button(m_lyricDisplay.canSetCantonese() ? "歌词选项 ⌃" : "歌词偏移 ⌃", x, 914, 144, 32,
               "player:lyrics-offset", 13);
    }
    if (timed && browsing && lyrics.index >= 0 && lyrics.index < lines.size()) {
        control("回到当前句", x + width - 140, 906, 130, "player:lyrics-follow", true);
    }
}

void NativeHud::container(double width, double opacity) {
    auto &music = *m_music;
    const auto item = music.current;
    const auto layout = containerLayout(width);
    const auto sideWidth = layout.sidebar - 44;
    const auto coverSize = std::min(250.0, sideWidth - 16);
    const bool albums = item["kind"] == "artist" && artistTab == "albums";
    QJsonArray songs = music.tracks;
    if (albums) {
        songs = music.directory ? music.directory->albums : QJsonArray();
    } else if (music.directory) {
        songs = music.directory->orderedSongs();
    }
    const auto containerKey = item["key"].toString();
    if (containerKey != m_sortContainerKey) {
        m_sortContainerKey = containerKey;
        detailSort = "none";
        detailSortDescending = false;
        detailQuery.clear();
        playlistSearchActive = false;
        m_detailSearchCursor = -1;
        m_sortNotice.clear();
    }
    if (music.directory) {
        detailSort = music.directory->sortField;
        detailSortDescending = music.directory->sortDescending;
    }
    if (!m_detailArtwork) {
        m_detailArtwork = new DiscoverArtwork(m_host, this, CoverThumbnailDimension);
    }
    m_detailArtwork->show(music.provider + ":" + QString::number(music.accountGeneration()) + ":" +
                              containerKey + ":" + artistTab,
                          {});
    const bool sortable = item["kind"] == "playlist" || item["kind"] == "album";
    const auto sortField = !music.directory && sortable ? detailSort : QString("none");
    const bool descending = !music.directory && sortable && detailSortDescending;
    const auto filter = item["kind"] == "playlist" ? detailQuery.trimmed() : QString();
    if (songs != m_sortTracks || sortField != m_sortField || descending != m_sortDescending ||
        filter != m_trackFilter) {
        m_sortTracks = songs;
        m_sortField = sortField;
        m_sortDescending = descending;
        m_trackFilter = filter;
        m_trackOrder = MusicData::searchOrder(songs, filter, sortField, true);
        if (descending) {
            std::reverse(m_trackOrder.begin(), m_trackOrder.end());
        }
    }
    const bool searching = item["kind"] == "playlist" && !filter.isEmpty();
    const int resultCount = m_trackOrder.size();
    trackOffset = std::min(trackOffset, std::max(0, resultCount - layout.rowCount));
    const auto hasMoreTracks = music.directory ? music.directory->cursor < music.directory->ids.size()
                                               : music.trackCursor < music.trackIDs.size();
    const auto searchCursor = music.directory ? music.directory->cursor : music.trackCursor;
    const bool searchLoadStalled = searching && hasMoreTracks && searchCursor == m_detailSearchCursor;
    if (searching && hasMoreTracks && !searchLoadStalled && !music.directoryLoading && !music.trackLoad) {
        m_detailSearchCursor = searchCursor;
        const auto folder = music.directory;
        QTimer::singleShot(0, this, [this, folder] {
            auto &library = *m_music;
            if (library.directory != folder || library.directoryLoading || library.trackLoad ||
                library.current["kind"] != "playlist" || detailQuery.trimmed().isEmpty()) {
                return;
            }
            if (library.directory) {
                library.loadDirectoryPage();
            } else {
                library.loadTrackPage(library.tracks.size());
            }
        });
    }
    // 控制器只整理真实数据与可用动作，独立卡片组件负责内部排版与绘制。
    CollectionDetailCard::Model card;
    card.bounds = detailBounds(width);
    card.searchFill = glassInsetFill();
    card.left = layout.left;
    card.sidebar = layout.sidebar;
    card.x = layout.x;
    card.width = layout.width;
    card.rowsY = layout.rowsY;
    card.rowHeight = layout.rowHeight;
    card.rowCount = layout.rowCount;
    card.dark = dark;
    card.kind = item["kind"].toString();
    card.provider = music.providerName();
    card.title = item["title"].toString();
    card.artist = item["artist"].toString();
    card.coverKey = music.coverImage;
    if (card.coverKey.isEmpty() && item["cover"].toString().isEmpty() &&
        (card.kind == "album" || card.kind == "playlist" || card.kind == "folder")) {
        // 虚拟歌单通常没有独立封面。按来源顺序选图，搜索、排序和翻页不会改变已有头图。
        const auto &sourceTracks = music.directory ? music.directory->songs : music.tracks;
        if (m_collectionCoverTracks != sourceTracks) {
            m_collectionCoverTracks = sourceTracks;
            m_collectionTrackCover.clear();
            for (const auto &track : sourceTracks) {
                m_collectionTrackCover = track.toObject()["cover"].toString();
                if (!m_collectionTrackCover.isEmpty()) {
                    break;
                }
            }
        }
        if (!m_collectionTrackCover.isEmpty()) {
            if (!m_collectionArtwork) {
                m_collectionArtwork = new DiscoverArtwork(m_host, this, 1024);
            }
            m_collectionArtwork->show(music.provider + ":" + QString::number(music.accountGeneration()),
                                      {m_collectionTrackCover});
            card.coverKey = m_collectionArtwork->image(m_collectionTrackCover);
        }
    }
    card.coverSize = coverSize;
    const auto prefix = ProviderRegistry::instance().archivePrefix(music.provider);
    if (item["virtual"].toBool()) {
        card.archiveId = music.providerName() + " / " + item["title"].toString();
    } else {
        card.archiveId =
            (prefix.isEmpty() ? music.provider.toUpper() + " ID / " : prefix) + item["id"].toString();
    }
    const auto ids = music.directory ? music.directory->ids.size() : 0;
    card.totalCount = std::max({item["trackCount"].toInt(), int(ids), int(songs.size())});
    card.loadedCount = resultCount;
    const auto date = item["date"].toString();
    card.facts = {{"RELEASE / 发行日期", date.isEmpty() ? QString("暂无") : date},
                  {"FORMAT / 收录", QString::number(card.totalCount) + " TRACKS / 曲目"}};
    const auto description = item["description"].toString();
    card.quote = description.isEmpty() ? "暂无简介" : description;
    if (!albums && (!music.desktopArchiveEnabled() || !music.archiveSelectionIsPlaybackSource())) {
        card.playAll = {"▶  播放全部", "music:play-loaded"};
    }
    if (music.archiveCanReturnToPlaybackSource()) {
        card.returnToPlayback = {"← 返回正在播放的列表", "archive:return-playing"};
    }
    if (sortable && !m_responsive.compact()) {
        card.sort = {"排序方式 ▾", "music:sort-menu"};
        card.reverseSort = {"倒序排列", "music:sort:detail:toggle-reverse", detailSortDescending};
    }
    if (item["kind"] == "playlist" && !m_responsive.compact()) {
        card.search = {detailQuery.isEmpty() ? QStringLiteral("搜索歌单曲目") : detailQuery,
                       "music:playlist-search"};
        card.searchEditing = playlistSearchActive;
        if (!detailQuery.isEmpty()) {
            card.clearSearch = {"清空歌单搜索", "music:playlist-search-clear"};
        }
    }
    if (item["kind"] == "artist") {
        card.tabs = {{"歌曲", "music:artist-tab:songs", artistTab == "songs"},
                     {"发行专辑", "music:artist-tab:albums", artistTab == "albums"}};
    }
    if (music.canEditPlaylist(item)) {
        card.rename = {"修改名称", "music:rename-playlist"};
        card.remove = {"删除歌单", "music:delete-playlist"};
    }
    const auto subscribeRoute =
        item["kind"] == "playlist" ? "/playlist/subscribe" : "/" + item["kind"].toString() + "/sub";
    if (!item["virtual"].toBool() && !item["special"].toBool() && music.canMutate(subscribeRoute)) {
        const auto subject = item["kind"] == "artist"     ? QString("歌手")
                             : item["kind"] == "playlist" ? QString("歌单")
                                                          : QString("专辑");
        QString label = "＋ 收藏" + subject;
        bool subscribed = false;
        if (!music.uid.isEmpty() && music.supportsOperation("subscriptionStatus")) {
            const auto state = music.subscriptionStates.value(item["key"].toString(), "unknown");
            if (state == "subscribed") {
                label = "✓ 已收藏" + subject;
                subscribed = true;
            } else if (state == "not-subscribed") {
                label = "＋ 收藏" + subject;
            }
        } else {
            // 网络来源的收藏状态与写入按钮共用同一判断，避免显示和实际动作相反。
            subscribed = music.isSubscribed(item);
            if (subscribed) {
                label = "✓ 已收藏" + subject;
            }
        }
        card.subscribe = {label, "music:subscribe", subscribed};
    }
    if (!music.isLocal() && !item["virtual"].toBool() && !item["localCollection"].toBool()) {
        card.source = {music.providerName() + " ↗", "music:source"};
    }
    if (albums && music.directory && music.directory->albumsMore) {
        card.more = {music.directory->albumsLoading ? "载入中…" : "更多专辑 ↓", "music:artist-more"};
    } else if (!albums && music.directory && music.directory->artistSongsPaged &&
               music.directory->artistSongsMore) {
        card.more = {music.directoryLoading ? "载入中…" : "加载更多 ↓", "music:directory-more"};
    } else if (!searching && !albums && (!music.directory || !music.directory->artistSongsPaged) &&
               songs.size() < card.totalCount) {
        card.more = {music.directoryLoading ? "载入中…" : "加载更多 ↓", "music:directory-more"};
    }
    if (resultCount == 0) {
        if (music.directoryLoading || music.detailLoading) {
            card.emptyMessage = "正在载入曲目…";
        } else if (searching && hasMoreTracks && !searchLoadStalled) {
            card.emptyMessage = "正在检索全部曲目…";
        } else if (searching && hasMoreTracks) {
            card.emptyMessage = "检索未完成，可稍后重试";
        } else if (searching) {
            card.emptyMessage = "没有匹配的歌曲";
        } else {
            card.emptyMessage = "暂无可读取曲目";
        }
    }
    card.hint = "滚轮浏览曲目 · 点击查看歌曲";
    if (searching && hasMoreTracks && !searchLoadStalled) {
        card.hint = "正在补齐全部曲目以检索…";
    } else if (searching && hasMoreTracks) {
        card.hint = "未能补齐全部曲目，当前仅检索已载入内容";
    } else if (searching) {
        card.hint = "歌单内找到 " + QString::number(resultCount) + " 首 · 回车结束搜索";
    } else if (m_sortRequest) {
        card.hint = "正在补齐曲目以排序…";
    } else if (!m_sortNotice.isEmpty()) {
        card.hint = m_sortNotice;
    }
    const int directoryIndex = music.directory ? music.directory->index : -1;
    const auto playingIdentity =
        music.player.current.isEmpty() ? QString() : PlaybackQueue::identity(music.player.current);
    const auto rowAt = [this, songs, order = m_trackOrder, albums, directoryIndex,
                        playingIdentity](int index) {
        const int rawIndex = order.at(index);
        const auto song = songs.at(rawIndex).toObject();
        CollectionDetailCard::Row entry;
        entry.number = MusicData::pad(index + 1);
        entry.title = song["title"].toString();
        entry.artist = song["artist"].toString();
        entry.stamp = MusicData::time(song);
        // 只把行内封面解析为缩略图；详情主封面仍直接交给 Host 按原图尺寸加载。
        const auto imageKey = song["cover"].toString();
        entry.image = m_detailArtwork ? m_detailArtwork->image(imageKey) : imageKey;
        if (albums) {
            entry.stamp = song["date"].toString("专辑");
            if (entry.stamp.isEmpty()) {
                entry.stamp = "专辑";
            }
        }
        entry.current = directoryIndex == rawIndex ||
                        (!playingIdentity.isEmpty() && PlaybackQueue::identity(song) == playingIdentity);
        entry.action = (albums ? "music:artist-album:" : "music:track:") + QString::number(rawIndex);
        entry.label = entry.title;
        return entry;
    };
    if (m_responsive.compact()) {
        card.rowAt = rowAt;
    } else {
        for (int row = 0; row < layout.rowCount && trackOffset + row < resultCount; ++row) {
            card.rows.append(rowAt(trackOffset + row));
        }
    }
    if (resultCount > layout.rowCount) {
        card.scrollFraction = double(trackOffset) / std::max(1, resultCount - layout.rowCount);
        card.scrollThumb = double(layout.rowCount) / resultCount;
    }
    const CollectionDetailCard::Canvas canvas{
        [this](double x, double y, double width, double height, QJsonArray color) {
            fill(x, y, width, height, color);
        },
        [this](QString value, double x, double y, double size, QString weight, double tracking,
               QJsonArray color) { text(value, x, y, size, weight, tracking, color); },
        [this](QString value, double size, double width, QString weight) {
            return fit(value, size, width, weight);
        },
        [this](QString value, double width, double size, QString weight) {
            return m_glyphs->wrap(value, width, size, weight);
        },
        [this](QString value, double size, QString weight) { return m_glyphs->width(value, size, weight); },
        [this](double x, double y, double width, double height, QString action, QString label) {
            hit(x, y, width, height, action, label);
        },
        [this](QString key, double x, double y, double width, double height) {
            image(key, x, y, width, height);
        }};
    if (m_responsive.compact()) {
        m_responsive.setCollection(card);
        return;
    }
    save();
    alpha(opacity);
    button("← 返回曲目资料库   ESC", layout.left + 19, 211, sideWidth, 54, "music:directory", 20, "demibold");
    if (!card.returnToPlayback.action.isEmpty()) {
        button(card.returnToPlayback.label, layout.x, 211, 252, 54, card.returnToPlayback.action, 16);
    }
    const bool useGlass = !card.bounds.isEmpty() && modal.isEmpty();
    const bool appleGlass = useGlass && m_glassBackend == GlassBackend::Apple;
    const bool frosted = useGlass && m_glassBackend == GlassBackend::Frosted;
    card.drawBackground = !appleGlass && !frosted;
    QJsonArray underlay;
    if (appleGlass) {
        restore();
        underlay.swap(commands);
        save();
        alpha(opacity);
    } else if (frosted) {
        paintFrostedPage(card.bounds);
    }
    CollectionDetailCard::paint(card, canvas);
    restore();
    if (appleGlass) {
        movePageToGlass(card.bounds, std::move(underlay));
    }
}

void NativeHud::viewer(double width) {
    const auto item = m_music->current;
    if (item.isEmpty()) {
        return;
    }
    button("← 返回音乐   ESC", 59, 69, 300, 54, "viewer:close", 20, "demibold");
    text("RHINE LAB / MUSIC DATABASE / COVER", width / 2 - 145, 70, 11, "regular", 1.5);
    limited(item["title"].toString() + " / 封面", width / 2 - 145, 95, 28, width / 2 - 250, "demibold");
    text("360°", width - 185, 72, 55, "light");
    const bool frosted = frame["viewerState"].toObject()["surface"] == "frosted";
    cornerChoice(width - 287, 189, "清晰", "viewer:clear", !frosted);
    cornerChoice(width - 167, 189, "磨砂", "viewer:frosted", frosted);
    const double keyX = 78. + m_glyphs->width("拖动旋转", 15., "demibold");
    const double rowHeight = 32. * textScale();
    shortcutGuideRow(960. - 2 * rowHeight, keyX, "拖动旋转", {});
    shortcutGuideRow(960. - rowHeight, keyX, "平移", {"↑", "↓", "←", "→"});
    shortcutGuideRow(960., keyX, "缩放", {"滚轮"});
    button("原始视角", width / 2 - 165, 914, 154, 46, "viewer:reset", 15);
    button("封面正面", width / 2 + 18, 914, 154, 46, "music:cover-front", 15);
    button("复位视角 ↗", width - 194, 914, 135, 46, "viewer:reset", 14);
}
