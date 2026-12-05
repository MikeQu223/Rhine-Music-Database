#include "MusicData.h"
#include <QScopedValueRollback>
#include <QtGlobal>
#include "NativeHud.h"
#include "PlatformFeatures.h"
#include "ProviderRegistry.h"
#include <algorithm>

namespace {
QString modalTitle(const QString &modal, const MusicLibrary &music) {
    static const QHash<QString, QString> titles{{"provider", "MUSIC PLATFORM"},
                                                {"settings", "SYSTEM SETTINGS"},
                                                {"desktop-lyrics", "DESKTOP LYRICS"},
                                                {"menu-bar-lyrics", "MENU BAR LYRICS"},
                                                {"shortcuts", "GLOBAL SHORTCUTS"},
                                                {"quality", "AUDIO QUALITY"},
                                                {"disc-rotation-warning", "DISC ROTATION"},
                                                {"saved", "MY MUSIC"},
                                                {"player", "NOW PLAYING"},
                                                {"discover", "DISCOVER MUSIC"},
                                                {"playlist-form", "PLAYLIST EDITOR"},
                                                {"playlist-picker", "PLAYLIST DIRECTORY"},
                                                {"plugins", "PLUGIN MANAGER"},
                                                {"plugin-install", "PLUGIN INSTALLATION"},
                                                {"plugin-detail", "PLUGIN DETAIL"},
                                                {"confirm", "CONFIRM DELETE"},
                                                {"download", "DOWNLOAD / EXPORT"}};
    if (modal == "local") {
        return "LOCAL MUSIC LIBRARY";
    }
    if (modal == "login") {
        const auto &registry = ProviderRegistry::instance();
        return registry.label(music.provider) + " LOGIN";
    }
    return titles.value(modal, "MUSIC INDEX");
}
QString modalSubtitle(const QString &modal, const MusicLibrary &music) {
    static const QHash<QString, QString> subtitles{{"provider", "直接选择音乐平台 / 各平台账号独立保存"},
                                                   {"settings", "终端偏好设置"},
                                                   {"desktop-lyrics", "桌面歌词 / 样式与同步"},
                                                   {"menu-bar-lyrics", "菜单栏歌词 / 显示与布局"},
                                                   {"shortcuts", "全局快捷键 / 后台播放控制"},
                                                   {"quality", "声音档案 / 播放音质"},
                                                   {"disc-rotation-warning", "开启前请确认资源与功耗风险"},
                                                   {"player", "播放队列 / QUEUE"},
                                                   {"discover", "推荐 / 排行榜 / 新专辑"},
                                                   {"playlist-form", "编辑我的歌单"},
                                                   {"playlist-picker", "添加到我的歌单"},
                                                   {"plugins", "插件市场 / 下载与启用"},
                                                   {"plugin-install", "确认安装插件"},
                                                   {"plugin-detail", "插件详情 / 版本与能力"},
                                                   {"confirm", "删除确认"},
                                                   {"download", "左侧选择导出方式，右侧查看下载队列"}};
    if (modal == "local") {
        return "文件夹管理 / 导入与索引";
    }
    if (modal == "search" && music.isLocal()) {
        return "本地音乐检索 / 仅搜索已导入的索引";
    }
    if (modal == "saved") {
        return "我的音乐 / " + music.nickname;
    }
    if (modal == "login") {
        const auto hint = ProviderRegistry::instance().text(music.provider, "loginHint");
        return hint.isEmpty() ? QStringLiteral("可选登录，公开搜索不需要账号") : hint;
    }
    return subtitles.value(modal, "音乐检索");
}
}

/** 弹窗共用一次绘制栈与命中表，关闭曲线结束后才释放当前面板。 */
void NativeHud::modalDraw(double width) {
    const auto bounds = modalBounds(width).translated(0, modalOffset());
    if (m_glassBackend == GlassBackend::None || bounds.isEmpty()) {
        paintModal(width, false);
        return;
    }
    const bool floatingMenu = modal == "lyrics-offset" || modal == "detail-sort" || modal == "lyrics-source";
    const bool frosted = m_glassBackend == GlassBackend::Frosted;
    if (!floatingMenu || frosted) {
        // 磨砂底板与遮罩和前景共用原有入场曲线。
        save();
        alpha(motion.opacity);
        if (!floatingMenu) {
            paintModalScrim(width);
        }
        if (frosted) {
            paintFrostedPage(bounds);
        }
        restore();
    }
    if (frosted) {
        paintModal(width, true);
        return;
    }
    QJsonArray underlay;
    underlay.swap(commands);
    paintModal(width, true);
    movePageToGlass(bounds, std::move(underlay));
}

void NativeHud::paintModalScrim(double width) {
    const bool search = modal == "search";
    fill(0, 0, width, 1080,
         dark ? QJsonArray{17.0 / 255, 24.0 / 255, 27.0 / 255, search ? 0.15 : 0.6}
              : QJsonArray{227.0 / 255, 224.0 / 255, 215.0 / 255, search ? 0.12 : 0.45});
}

void NativeHud::paintModal(double width, bool glass) {
    auto &music = *m_music;
    save();
    alpha(motion.opacity);
    if (desktopSettingsOpen()) {
        hits = {};
        desktopSettingsPanel(glass);
        restore();
        return;
    }
    if (modal == "lyrics-offset") {
        const auto bounds = modalBounds(width);
        const auto x = bounds.x() + 16;
        const auto y = bounds.y();
        const auto &lyrics = music.player.lyrics;
        translate(0, motion.offset);
        if (!glass) {
            fill(bounds.x(), y, bounds.width(), bounds.height(),
                 dark ? QJsonArray{0.15, 0.15, 0.15, 1, "calibratedWhite"} : QJsonArray{0.929, 0.922, 0.894, 1});
        }
        hits = {};
        m_modalControls = true;
        text(m_lyricDisplay.canSetCantonese() ? "歌词选项" : "歌词偏移", x, y + 18, 17, "demibold");
        button("关闭", x + 232, y + 8, 56, 36, "close-modal", 13);
        const bool timed = !lyrics.document()["lines"].toArray().isEmpty();
        if (timed) {
            QString offsetLabel = "未校准";
            if (lyrics.offsetMs != 0) {
                const auto direction = lyrics.offsetMs > 0 ? "已提前 " : "已延后 ";
                offsetLabel =
                    QString(direction) + QString::number(std::abs(lyrics.offsetMs) / 1000, 'f', 1) + "s";
            }
            text(offsetLabel, x, y + 58, 15);
            button("歌词提前 0.2s", x, y + 92, 138, 40, "player:lyrics-earlier", 13);
            button("歌词延后 0.2s", x + 150, y + 92, 138, 40, "player:lyrics-later", 13);
            auto muted = ink();
            muted[3] = 0.45;
            if (lyrics.offsetMs != 0) {
                button("重置", x, y + 152, 138, 40, "player:lyrics-reset", 13);
            } else {
                text("重置", x, y + 161, 13, "regular", 0, muted);
            }
            if (lyrics.offsetMs != lyrics.globalOffsetMs()) {
                button("全局应用", x + 150, y + 152, 138, 40, "player:lyrics-apply-global", 13);
            } else {
                text("全局应用", x + 150, y + 161, 13, "regular", 0, muted);
            }
        }
        if (m_lyricDisplay.canSetCantonese()) {
            button(m_lyricDisplay.cantoneseOverride() ? "恢复本曲语言自动识别" : "本曲按粤语注音", x,
                   y + (timed ? 208 : 56), 288, 40, "player:lyrics-cantonese", 13);
        }
        m_modalControls = false;
        restore();
        return;
    }
    if (modal == "detail-sort") {
        const auto bounds = modalBounds(width);
        translate(0, motion.offset);
        hits = {};
        m_modalControls = true;
        // 菜单之外的点击只负责收起，避免穿透到下方曲目。
        hit(0, -motion.offset, width, 1080, "close-modal", "关闭排序菜单");
        if (!glass) {
            fill(bounds.x(), bounds.y(), bounds.width(), bounds.height(),
                 dark ? QJsonArray{0.15, 0.15, 0.15, 1} : QJsonArray{0.929, 0.922, 0.894, 1});
        }
        const auto &fields = MusicData::trackSortFields();
        const QStringList labels{"默认排序", "按歌曲名排序", "按专辑名排序", "按歌手名排序"};
        for (int index = 0; index < fields.size(); ++index) {
            const auto label = (detailSort == fields[index] ? QString("✓ ") : QString()) + labels[index];
            button(label, bounds.x() + 8, bounds.y() + 8 + index * 42, bounds.width() - 16, 42,
                   "music:sort:detail:" + fields[index], 14);
        }
        m_modalControls = false;
        restore();
        return;
    }
    if (modal == "lyrics-source") {
        const auto bounds = modalBounds(width);
        translate(0, motion.offset);
        if (!glass) {
            fill(bounds.x(), bounds.y(), bounds.width(), bounds.height(),
                 dark ? QJsonArray{0.15, 0.15, 0.15, 1, "calibratedWhite"} : QJsonArray{0.929, 0.922, 0.894, 1});
        }
        hits = {};
        m_modalControls = true;
        const bool isSirenTrack = music.player.current.value("provider") == "siren";
        const QStringList sources = [&] {
            if (isSirenTrack) {
                return QStringList{"siren", "netease"};
            }
            QStringList values{"auto", "local"};
            const auto &registry = ProviderRegistry::instance();
            for (const auto &id : registry.ids()) {
                if (id != "local" && registry.capability(id, "lyrics", false)) {
                    values.append(id);
                }
            }
            return values;
        }();
        const QStringList labels = [&] {
            if (isSirenTrack) {
                return QStringList{QStringLiteral("塞壬唱片"), QStringLiteral("网易云音乐")};
            }
            QStringList values{"自动（本地优先）", "本地歌词"};
            const auto &registry = ProviderRegistry::instance();
            for (const auto &id : registry.ids()) {
                if (id != "local" && registry.capability(id, "lyrics", false)) {
                    values.append(registry.name(id));
                }
            }
            return values;
        }();
        const auto activeSource =
            isSirenTrack ? music.player.lyrics.sirenSource : music.player.lyrics.localSource;
        for (int index = 0; index < sources.size(); ++index) {
            const auto label =
                (activeSource == sources[index] ? QStringLiteral("✓ ") : QString()) + labels[index];
            button(label, bounds.x() + 10, bounds.y() + 11 + index * 42, bounds.width() - 20, 42,
                   "player:lyrics-source:" + sources[index], 15);
        }
        if (isSirenTrack && !lyricsSourceNotice.isEmpty()) {
            limited(lyricsSourceNotice, bounds.x() + 14, bounds.y() + 110, 13, bounds.width() - 28);
            button(QStringLiteral("打开插件市场"), bounds.x() + 10, bounds.y() + 150, bounds.width() - 20,
                   40, "plugins", 14);
        }
        m_modalControls = false;
        restore();
        return;
    }
    if (!glass) {
        paintModalScrim(width);
    }
    translate(0, motion.offset);
    const auto bounds = modalBounds(width);
    const auto x = bounds.x();
    const auto y = bounds.y();
    const auto usable = bounds.width();
    if (!glass) {
        fill(x, y, usable, 836,
             dark ? QJsonArray{0.15, 0.15, 0.15, 1, "calibratedWhite"} : QJsonArray{0.929, 0.922, 0.894, 1});
    }
    hits = {};
    m_modalControls = true;
    if (modal == "player") {
        playerPanel(x, y, usable);
        m_modalControls = false;
        restore();
        return;
    }
    if (modal == "audio-cache") {
        audioCachePanel(x, y, usable);
        m_modalControls = false;
        restore();
        return;
    }
    if (modal == "discover") {
        // 发现页独立绘制内部外观；弹层边界、遮罩、位移动画与关闭流程仍由宿主管理。
        discoverPanel(x, y, usable, glass);
        m_modalControls = false;
        restore();
        return;
    }
    QString category = "MUSIC DIRECTORY";
    if (modal == "settings") {
        category = "SYSTEM PREFERENCES";
    } else if (modal == "desktop-lyrics") {
        category = "DESKTOP LYRICS";
    } else if (modal == "menu-bar-lyrics") {
        category = "MENU BAR LYRICS";
    } else if (modal == "shortcuts") {
        category = m_archiveShortcutSettings ? "ARCHIVE SHORTCUTS" : "GLOBAL SHORTCUTS";
    } else if (modal == "player") {
        category = "AUDIO TERMINAL";
    } else if (modal == "quality") {
        category = "AUDIO SPECIFICATION";
    } else if (modal == "download") {
        category = "DOWNLOAD / EXPORT";
    } else if (modal == "plugins" || modal == "plugin-detail" || modal == "plugin-install") {
        category = "PLUGIN MANAGEMENT";
    }
    const bool pluginPage = modal == "plugins" || modal == "plugin-detail";
    text("RHINE LAB / MUSIC DATABASE / " + category, x + 53, y + 37,
         pluginPage ? 12 : (modal == "settings" ? 14 : 11));
    button("← 返回", x + usable - 220, y + 18, 167, 54,
           modal == "desktop-lyrics"    ? "desktop-lyrics:back"
           : modal == "menu-bar-lyrics" ? "menu-bar-lyrics:back"
           : modal == "shortcuts"       ? "shortcuts:back"
                                        : "close-modal",
           20, "demibold");
    const auto extra = textScale() - 1;
    const double titleSize = pluginPage ? 44. : 38.;
    const double subtitleSize = pluginPage ? 17. : (modal == "settings" ? 18. : 15.);
    const bool archiveShortcuts = modal == "shortcuts" && m_archiveShortcutSettings;
    const auto title = archiveShortcuts ? QStringLiteral("资料库快捷键") : modalTitle(modal, music);
    const auto subtitle = archiveShortcuts ? QStringLiteral("仅在歌曲资料库中响应") : modalSubtitle(modal, music);
    if (extra > 0) {
        limited(title, x + 53, y + 91 - titleSize * extra, titleSize, usable - 106,
                "demibold");
        limited(subtitle, x + 53, y + 147 - subtitleSize * extra, subtitleSize,
                usable - 106);
    } else {
        text(title, x + 53, y + 91, titleSize, "demibold");
        text(subtitle, x + 53, y + 147, subtitleSize);
    }
    modalBody(x, y, usable);
    m_modalControls = false;
    restore();
}

/** 主副布局复用相同业务文案和动作，移动端通过语义端口接收，不依赖桌面坐标。 */
void NativeHud::modalBody(double x, double y, double usable) {
    auto &music = *m_music;
    if (modal == "disc-rotation-warning") {
        text("唱片旋转需要持续刷新画面。", x + 53, y + 250, 22, "demibold");
        text("开启后会增加 CPU / GPU 占用、耗电和发热，可能缩短电池续航。", x + 53, y + 310, 16);
        text("仅当前歌曲的详情页和歌词页旋转；资源库、暂停和后台均不旋转。", x + 53, y + 352, 16);
        text("该功能默认关闭，减少动态效果开启时也不会旋转。", x + 53, y + 394, 16);
        button("了解风险，仍然开启", x + 53, y + 480, 260, 48, "disc-rotation:enable", 16);
        button("保持关闭", x + 340, y + 480, 180, 48, "disc-rotation:cancel", 16);
    } else if (modal == "quality") {
        qualityPanel(x, y, usable);
    } else if (modal == "download") {
        downloadPanel(x, y, usable);
    } else if (modal == "provider") {
        platformPanel(x, y, usable);
    } else if (modal == "plugins") {
        pluginsPanel(x, y, usable);
    } else if (modal == "plugin-detail") {
        pluginDetailPanel(x, y, usable);
    } else if (modal == "plugin-install") {
        pluginInstallPanel(x, y, usable);
    } else if (modal == "confirm") {
        limited(confirmTitle, x + 53, y + 260, 24, usable - 106, "demibold");
        const auto message =
            confirmMessage.isEmpty()
                ? (music.isLocal() ? QStringLiteral("只移除本地索引，磁盘音乐文件保持原样。")
                                   : (music.isSiren() ? QStringLiteral("只删除本机歌单，不会同步到塞壬唱片。")
                                                      : QStringLiteral("此操作将同步至") +
                                                            music.providerName() + QStringLiteral("。")))
                : confirmMessage;
        text(message, x + 53, y + 330, 16);
        button(confirmLabel.isEmpty() ? QStringLiteral("确认删除") : confirmLabel, x + 53, y + 450, 180, 45,
               "confirm:yes", 16);
        button("取消", x + 270, y + 450, 150, 45, "close-modal", 16);
    } else if (modal == "playlist-picker") {
        text("选择我的歌单", x + 53, y + 240, 18);
        if (std::none_of(music.lists[2].begin(), music.lists[2].end(),
                         [&music](QJsonValue value) { return music.canEditPlaylist(value.toObject()); })) {
            text("暂无可编辑的自建普通歌单，请先创建歌单。", x + 53, y + 320, 16);
        }
        for (int index = 0; index < 7 && listOffset + index < music.lists[2].size(); ++index) {
            const auto value = music.lists[2].at(listOffset + index).toObject();
            if (!music.canEditPlaylist(value)) {
                continue;
            }
            button(fit(value["title"].toString(), 18, usable - 106), x + 53, y + 290 + index * 60,
                   usable - 106, 52, "music:playlist-pick:" + value["id"].toString(), 18);
        }
        button("↑ 上一页", x + usable - 330, y + 758, 120, 32, "music:picker-prev", 12);
        button("下一页 ↓", x + usable - 190, y + 758, 120, 32, "music:picker-next", 12);
        limited(music.status, x + 53, y + 775, 12, usable - 420);
    } else if (modal == "playlist-form") {
        if (m_contentSink) {
            m_contentSink->field("account", formKind == "create" ? "歌单名称" : "新歌单名称");
            m_contentSink->field("submit", "提交歌单");
        }
        text(formKind == "create" ? "歌单名称" : "新歌单名称", x + 53, y + 240, 15);
        const auto maximum = ProviderRegistry::instance()
                                 .descriptor(music.provider)["library"]
                                 .toObject()["playlistNameMaxLength"]
                                 .toInt(100);
        text(QStringLiteral("1–%1 字 / 按 ENTER 提交").arg(maximum), x + 53, y + 420, 12);
        limited(music.status, x + 53, y + 775, 12, usable - 106);
    } else if (modal == "local") {
        localPanel(x, y, usable);
    } else if (modal == "settings") {
        settingsPanel(x, y, usable);
    } else if (modal == "desktop-lyrics") {
        desktopLyricsPanel(x, y, usable);
#ifdef Q_OS_MACOS
    } else if (modal == "menu-bar-lyrics") {
        menuBarLyricsPanel(x, y, usable);
#endif
    } else if (modal == "shortcuts") {
        shortcutsPanel(x, y, usable);
    } else if (modal == "login") {
        loginPanel(x, y, usable);
    } else {
        libraryPanel(x, y, usable);
    }
}

QVector<ResponsiveHudContent::Item> NativeHud::auxiliaryContent() {
    ResponsiveHudContent::Model content;
    QScopedValueRollback<ResponsiveHudContent::Model *> sink(m_contentSink, &content);
    if (QStringList{"lyrics-offset", "lyrics-source", "detail-sort"}.contains(modal)) {
        modalDraw(width);
    } else {
        modalBody(0, 0, width);
    }
    return content.items;
}

QJsonArray NativeHud::providerCardsState() const {
    QJsonArray values;
    const auto &registry = ProviderRegistry::instance();
    for (const auto &id : registry.ids()) {
        if (id == "local" && !PlatformFeatures::LocalMusic) {
            continue;
        }
        values.append(QJsonObject{{"id", id},
                                  {"name", registry.name(id)},
                                  {"label", registry.label(id)},
                                  {"detail", registry.detail(id)},
                                  {"selected", m_music->provider == id},
                                  {"authenticated", m_host->hasCredential(id)}});
    }
    return values;
}

QJsonArray NativeHud::providerPlaylistEditors() const {
    QJsonArray names;
    const auto &registry = ProviderRegistry::instance();
    for (const auto &id : registry.ids()) {
        if (id == "local" || id == "siren") {
            continue;
        }
        const auto methods =
            registry.descriptor(id)["capabilities"].toObject()["playlistManagement"].toObject();
        for (auto it = methods.begin(); it != methods.end(); ++it) {
            if (it.value().toBool()) {
                names.append(registry.name(id));
                break;
            }
        }
    }
    return names;
}

void NativeHud::platformChoices(double x, double y, double width, bool expanded) {
    constexpr double gap = 12;
    const auto items = providerCardsState();
    const auto cardCount = items.size() + 1;
    const auto cardWidth = (width - gap * (cardCount - 1)) / cardCount;
    for (int index = 0; index < items.size(); ++index) {
        const auto provider = items.at(index).toObject();
        const auto id = provider["id"].toString();
        const auto name = provider["name"].toString();
        const auto left = x + index * (cardWidth + gap);
        const bool selected = provider["selected"].toBool();
        if (m_contentSink) {
            m_contentSink->action(name + (selected ? " / 当前平台" : ""), "provider:" + id);
            m_contentSink->text(provider["detail"].toString());
            continue;
        }
        const auto height = expanded ? 190 : 66;
        const auto tint = dark ? QJsonArray{0.55, 0.59, 0.46, selected ? 0.3 : 0.12}
                               : QJsonArray{0.44, 0.49, 0.36, selected ? 0.23 : 0.09};
        fill(left, y, cardWidth, height, tint);
        hit(left, y, cardWidth, height, "provider:" + id, name);
        if (selected) {
            fill(left, y, 3, height, dark ? QJsonArray{0.7, 0.75, 0.53, 1} : QJsonArray{0.44, 0.49, 0.36, 1});
        }
        text(provider["label"].toString() + (selected ? " / ACTIVE" : ""), left + 16, y + 10, 10);
        text(name, left + 16, y + 29, expanded ? 22 : 17, "demibold");
        if (expanded) {
            const auto lines = m_glyphs->wrap(provider["detail"].toString(), cardWidth - 32, 14);
            for (int row = 0; row < std::min(3, int(lines.size())); ++row) {
                text(lines.at(row), left + 16, y + 75 + row * 21, 14);
            }
            const bool authenticated = provider["authenticated"].toBool();
            const auto note =
                id == "local" ? QStringLiteral("独立本地库 / 无需登录")
                              : (id == "siren" ? QStringLiteral("官网曲库 / 无需登录")
                                               : (authenticated ? QStringLiteral("本机已保存登录")
                                                                : QStringLiteral("未登录 / 可选择后扫码")));
            limited(note, left + 16, y + 150, 12, cardWidth - 32);
        }
    }
    const auto left = x + items.size() * (cardWidth + gap);
    if (m_contentSink) {
        m_contentSink->action("第三方平台插件", "plugins");
        m_contentSink->text("插件市场 / 安装与管理第三方平台插件");
        return;
    }
    const auto height = expanded ? 190 : 66;
    const auto tint = dark ? QJsonArray{0.55, 0.59, 0.46, 0.12} : QJsonArray{0.44, 0.49, 0.36, 0.09};
    fill(left, y, cardWidth, height, tint);
    hit(left, y, cardWidth, height, "plugins", "第三方平台插件");
    text("THIRD-PARTY / PLUGINS", left + 16, y + 10, 10);
    if (expanded) {
        centeredText("+", left + cardWidth / 2, y + 84, 54, "light", true);
        text(fit("第三方平台插件", 22, cardWidth - 32, "demibold"), left + 16, y + 118, 22, "demibold");
        limited("插件市场 / 安装与启用", left + 16, y + 154, 12, cardWidth - 32);
    } else {
        text(fit("第三方平台插件", 17, cardWidth - 32, "demibold"), left + 16, y + 29, 17, "demibold");
    }
}
void NativeHud::platformPanel(double x, double y, double width) {
    text("PROVIDER ACCESS / 音乐平台", x + 53, y + 222, 13, "demibold");
    platformChoices(x + 53, y + 258, width - 106, true);
    rule(x + 53, y + 490, width - 106, 0.2);
    text("切换平台会停止当前播放，各平台账号与个人音乐独立保存。", x + 53, y + 520, 15);
    const auto editors = providerPlaylistEditors();
    QStringList editable;
    for (const auto &value : editors) {
        editable.append(value.toString());
    }
    const auto &registry = ProviderRegistry::instance();
    text(editable.isEmpty() ? QStringLiteral("平台能力由插件声明。")
                            : QStringLiteral("支持歌单编辑：") + editable.join(QStringLiteral("、")),
         x + 53, y + 558, 15);
    text(registry.name("siren"), x + 53, y + 590, 15);
    if (m_music->isLocal()) {
        button("文件夹管理 ＋", x + 53, y + 660, 330, 48, "discover", 16);
    } else if (m_music->isSiren()) {
        text(registry.name("siren") + registry.detail("siren"), x + 53, y + 675, 15);
    } else {
        button("账号登录 / " + m_music->providerName(), x + 53, y + 660, 330, 48, "music:login", 16);
    }
}

QRectF NativeHud::pluginMarketViewport(double width) const {
    const auto bounds = modalBounds(width);
    const auto usable = bounds.width() - 106;
    const auto columnWidth = (usable - PluginColumnGap) / 2;
    return {bounds.x() + 53, bounds.y() + PluginListTop, columnWidth - 18, PluginListBottom - PluginListTop};
}

QRectF NativeHud::pluginInstalledViewport(double width) const {
    const auto bounds = modalBounds(width);
    const auto usable = bounds.width() - 106;
    const auto columnWidth = (usable - PluginColumnGap) / 2;
    return {bounds.x() + 53 + columnWidth + PluginColumnGap, bounds.y() + PluginListTop, columnWidth - 18,
            PluginListBottom - PluginListTop};
}

double NativeHud::pluginMarketScrollMaximum() const {
    const auto count = m_host->pluginMarketplaceState()["plugins"].toArray().size();
    return HudScroll::maximum(double(count) * PluginMarketRowHeight, PluginListBottom - PluginListTop);
}

double NativeHud::pluginInstalledScrollMaximum() const {
    const auto count = m_host->pluginManagerState().size();
    return HudScroll::maximum(double(count) * PluginInstalledRowHeight, PluginListBottom - PluginListTop);
}

/** 插件管理器：市场与已安装列表分栏排列并各自滚动，主操作使用实底按钮。 */
void NativeHud::pluginsPanel(double x, double y, double width) {
    const auto left = x + 53;
    const auto usable = width - 106;
    const auto columnWidth = (usable - PluginColumnGap) / 2;
    const auto marketRight = left + columnWidth;
    const auto installedLeft = marketRight + PluginColumnGap;
    const auto installedRight = left + usable;
    auto muted = ink();
    muted[3] = dark ? 0.7 : 0.62;
    const auto accent = dark ? QJsonArray{0.7, 0.75, 0.53, 1} : QJsonArray{0.835, 0.639, 0.282, 1};
    const auto accentText = dark ? QJsonArray{0.8, 0.73, 0.48, 1} : QJsonArray{0.502, 0.337, 0.0, 1};
    auto structure = ink();
    structure[3] = dark ? 0.55 : 0.42;
    const auto marketplace = m_host->pluginMarketplaceState();
    const auto market = marketplace["plugins"].toArray();
    const auto installed = m_host->pluginManagerState();
    text("插件市场 / MARKETPLACE", left, y + 196, 15, "demibold", 0.6);
#if !RHINE_MOBILE
    pluginButton("导入文件夹", marketRight - 335, y + 188, 116, 38, "plugin:import", 13);
#endif
    pluginButton("导入插件包", marketRight - 211, y + 188, 118, 38, "plugin:import-package", 13);
    pluginButton("刷新", marketRight - 84, y + 188, 84, 38, "plugin:refresh", 13);
    const auto installing = marketplace["installing"].toBool();
    auto status = marketplace["status"].toString("尚未读取插件市场");
    if (installing) {
        status += "  " + QString::number(marketplace["installFilesDone"].toInt()) + "/" +
                  QString::number(marketplace["installFilesTotal"].toInt()) + "  " +
                  QString::number(marketplace["installSpeed"].toDouble() / (1024.0 * 1024.0), 'f', 1) +
                  " MB/s";
    }
    text(fit(status, 13, columnWidth - 20), left, y + 234, 13, "regular", 0, muted);
    if (installing) {
        auto track = ink();
        track[3] = 0.15;
        const auto progress = qBound(0.0, marketplace["installProgress"].toDouble(), 1.0);
        fill(left, y + 254, columnWidth - 18, 4, track);
        fill(left, y + 254, (columnWidth - 18) * progress, 4, accent);
    }
    fill(left, y + 266, columnWidth - 18, 2, structure);
    text("已安装 / INSTALLED", installedLeft, y + 196, 15, "demibold", 0.6);
    aligned(QString::number(installed.size()) + " 个", installedRight, y + 198, 13, "regular");
    fill(installedLeft, y + 266, columnWidth - 18, 2, structure);

    const auto marketViewport =
        QRectF(left, y + PluginListTop, columnWidth - 18, PluginListBottom - PluginListTop);
    pluginMarketScroll = HudScroll::clampOffset(
        pluginMarketScroll, double(market.size()) * PluginMarketRowHeight, marketViewport.height());
    const auto marketRange = HudScroll::visibleRange(pluginMarketScroll, marketViewport.height(),
                                                     PluginMarketRowHeight, int(market.size()));
    const auto firstMarketHit = hits.size();
    if (market.isEmpty()) {
        text("暂无可用插件", left, marketViewport.top(), 19, "demibold");
        text(fit(marketplace["url"].toString().isEmpty() ? "设置 RHINE_PLUGIN_MARKETPLACE_URL 后刷新。"
                                                         : "市场索引为空，或当前网络不可用。",
                 13, marketViewport.width()),
             left, marketViewport.top() + 32, 13, "regular", 0, muted);
    } else {
        save();
        clip(marketViewport.x(), marketViewport.y(), marketViewport.width(), marketViewport.height());
        for (int index = marketRange.first; index <= marketRange.last; ++index) {
            const auto value = market.at(index).toObject();
            const auto id = value["id"].toString();
            const auto version = value["version"].toString();
            const auto current = value["installedVersion"].toString();
            const auto canUpdate = value["updateAvailable"].toBool();
            const auto row = marketViewport.top() + index * PluginMarketRowHeight - pluginMarketScroll;
            constexpr double actionWidth = 126;
            const auto textWidth = marketViewport.width() - actionWidth - 16;
            text(fit(value["name"].toString(id), 20, textWidth, "demibold"), left, row, 20, "demibold");
            auto meta = id;
            if (!version.isEmpty()) {
                meta += " / 市场版本 " + version;
            }
            if (!current.isEmpty()) {
                meta += " / 已安装 " + current;
            }
            text(fit(meta, 13, textWidth), left, row + 30, 13, "regular", 0, canUpdate ? accentText : muted);
            QString label = QStringLiteral("重新安装");
            if (current.isEmpty()) {
                label = QStringLiteral("安装");
            } else if (canUpdate) {
                label = QStringLiteral("更新");
            }
            const bool canLogin = value["canLogin"].toBool();
            pluginButton(label, marketViewport.right() - actionWidth, row + (canLogin ? 0 : 8), actionWidth, canLogin ? 32 : 44,
                         "plugin:market:" + id, 14, true);
            if (canLogin) {
                pluginButton("账号登录", marketViewport.right() - actionWidth, row + 37, actionWidth, 32,
                             "music:login:" + id, 14);
            }
            rule(left, row + 74, marketViewport.width(), 0.14);
        }
        restore();
        HudScroll::clipHits(hits, int(firstMarketHit), marketViewport);
    }

    auto railTrack = ink();
    railTrack[3] = 0.10;
    auto railThumb = ink();
    railThumb[3] = 0.45;
    const auto marketRailTrack =
        QRectF(marketRight - 8, marketViewport.top() + 8, 3, marketViewport.height() - 16);
    const auto marketRail = HudScroll::rail(marketRailTrack, double(market.size()) * PluginMarketRowHeight,
                                            marketViewport.height(), pluginMarketScroll, 30.);
    fill(marketRailTrack.x(), marketRailTrack.y(), marketRailTrack.width(), marketRailTrack.height(),
         railTrack);
    if (marketRail.visible) {
        fill(marketRail.thumb.x(), marketRail.thumb.y(), marketRail.thumb.width(), marketRail.thumb.height(),
             railThumb);
    }

    const auto installedViewport =
        QRectF(installedLeft, y + PluginListTop, columnWidth - 18, PluginListBottom - PluginListTop);
    pluginInstalledScroll =
        HudScroll::clampOffset(pluginInstalledScroll, double(installed.size()) * PluginInstalledRowHeight,
                               installedViewport.height());
    const auto installedRange = HudScroll::visibleRange(pluginInstalledScroll, installedViewport.height(),
                                                        PluginInstalledRowHeight, int(installed.size()));
    const auto firstInstalledHit = hits.size();
    if (installed.isEmpty()) {
        text("尚未安装插件", installedLeft, installedViewport.top(), 19, "demibold");
        text(fit("可从插件市场安装，或导入分享给你的插件包。", 13, installedViewport.width()), installedLeft,
             installedViewport.top() + 32, 13, "regular", 0, muted);
    } else {
        save();
        clip(installedViewport.x(), installedViewport.y(), installedViewport.width(),
             installedViewport.height());
        for (int index = installedRange.first; index <= installedRange.last; ++index) {
            const auto value = installed.at(index).toObject();
            const auto id = value["id"].toString();
            const auto row =
                installedViewport.top() + index * PluginInstalledRowHeight - pluginInstalledScroll;
            const auto enabled = value["enabled"].toBool();
            const auto userInstalled = value["userInstalled"].toBool();
            const auto textWidth = installedViewport.width() - 292;
            text(fit(value["name"].toString(id), 19, textWidth, "demibold"), installedLeft, row, 19,
                 "demibold");
            text(fit(id + " / " + value["version"].toString() + " / " + value["publisher"].toString(), 13,
                     textWidth),
                 installedLeft, row + 27, 13, "regular", 0, muted);
            fill(installedLeft, row + 51, 7, 7, enabled ? accent : muted);
            const auto status = enabled ? QStringLiteral("已启用")
                                : value["compatibilityProblem"].toString().isEmpty()
                                    ? QStringLiteral("已禁用")
                                    : QStringLiteral("暂停加载");
            text(status, installedLeft + 15, row + 44, 13, "regular", 0, enabled ? ink() : muted);
            if (userInstalled) {
                pluginButton("详情", installedViewport.right() - 276, row + 18, 84, 38, "plugin:detail:" + id,
                             13);
                pluginButton("卸载", installedViewport.right() - 184, row + 18, 84, 38,
                             "plugin:uninstall:" + id, 13, false,
                             dark ? QJsonArray{0.82, 0.47, 0.32, 1} : QJsonArray{0.6, 0.263, 0.125, 1});
                pluginButton(enabled ? "禁用" : "启用", installedViewport.right() - 92, row + 18, 92, 38,
                             "plugin:toggle:" + id, 13);
            } else {
                pluginButton("详情", installedViewport.right() - 184, row + 18, 84, 38, "plugin:detail:" + id,
                             13);
                pluginButton(enabled ? "禁用" : "启用", installedViewport.right() - 92, row + 18, 92, 38,
                             "plugin:toggle:" + id, 13);
            }
            rule(installedLeft, row + 70, installedViewport.width(), 0.12);
        }
        restore();
        HudScroll::clipHits(hits, int(firstInstalledHit), installedViewport);
    }

    const auto installedRailTrack =
        QRectF(installedRight - 8, installedViewport.top() + 8, 3, installedViewport.height() - 16);
    const auto installedRail =
        HudScroll::rail(installedRailTrack, double(installed.size()) * PluginInstalledRowHeight,
                        installedViewport.height(), pluginInstalledScroll, 30.);
    fill(installedRailTrack.x(), installedRailTrack.y(), installedRailTrack.width(),
         installedRailTrack.height(), railTrack);
    if (installedRail.visible) {
        fill(installedRail.thumb.x(), installedRail.thumb.y(), installedRail.thumb.width(),
             installedRail.thumb.height(), railThumb);
    }

    QString footer = pluginManagerMessage;
    if (footer.isEmpty()) {
        footer = QStringLiteral("左右列表独立滚动；插件下载到应用数据目录，禁用后不会加载。");
    }
    text(fit(footer, 13, usable), left, y + 802, 13, "regular", 0,
         pluginManagerMessage.isEmpty() ? muted : ink());
}

QStringList NativeHud::pluginInstallLines() const {
    const auto manifest = pluginInstall["manifest"].toObject();
    const auto installed = pluginInstall["installedVersion"].toString();
    const auto version = manifest["version"].toString();
    auto client = QStringLiteral("客户端 %1 · %2")
                      .arg(pluginInstall["clientVersion"].toString(QStringLiteral("开发版")),
                           manifest["requiresClient"].toString(QStringLiteral("旧版 SDK 兼容模式")));
    if (pluginInstall["clientVersion"].toString().isEmpty()) {
        client = QStringLiteral("开发版客户端 · 已跳过客户端版本识别");
    }
    return {
        QStringLiteral("作者 / ") + manifest["publisher"].toString(QStringLiteral("未声明")),
        pluginInstall["action"].toString() + QStringLiteral(" / ") +
            (installed.isEmpty() ? version : installed + QStringLiteral(" → ") + version),
        QStringLiteral("插件 SDK / ") + manifest["apiVersion"].toString(),
        QStringLiteral("兼容性检查通过 · ") + client,
        QStringLiteral("来源 / ") + pluginInstall["origin"].toString(),
        QStringLiteral("发布者身份未验证。仅安装你信任的来源，插件可在客户端运行代码。"),
    };
}

void NativeHud::pluginInstallPanel(double x, double y, double width) {
    const auto left = x + 53;
    const auto usable = width - 106;
    const auto icon = pluginInstall["icon"].toString();
    const auto manifest = pluginInstall["manifest"].toObject();
    const auto id = manifest["id"].toString();
    const auto name = manifest["display"].toObject()["name"].toString(id);
    if (icon.isEmpty()) {
        auto background = ink();
        background[3] = .1;
        fill(left, y + 211, 66, 66, background);
        text(name.left(1), left + 19, y + 224, 25, "demibold");
    } else {
        image(icon, left, y + 211, 66, 66);
    }
    limited(name, left + 84, y + 218, 30, usable - 84, "demibold");
    limited(id, left + 84, y + 257, 13, usable - 84);
    double row = y + 301;
    for (const auto &line : pluginInstallLines()) {
        limited(line, left, row, 16, usable);
        row += 39;
    }
    const auto label =
        pluginInstall["willEnable"].toBool() ? QStringLiteral("确认安装并启用") : QStringLiteral("确认安装");
    pluginButton(label, left, row + 18, 198, 46, "plugin:confirm-install", 15, true);
    pluginButton("取消", left + 216, row + 18, 128, 46, "close-modal", 15);
}

void NativeHud::pluginDetailPanel(double x, double y, double width) {
    const auto left = x + 53;
    const auto usable = width - 106;
    auto muted = ink();
    muted[3] = dark ? 0.7 : 0.62;
    auto structure = ink();
    structure[3] = dark ? 0.55 : 0.42;
    const auto detail = m_host->pluginDetail(pluginDetailId);
    if (detail.isEmpty()) {
        text("插件不可用", left, y + 230, 22, "demibold");
        return;
    }
    const auto id = detail["id"].toString();
    const auto installed = detail["installed"].toBool();
    const auto enabled = detail["enabled"].toBool();
    const auto userInstalled = detail["userInstalled"].toBool();
    const auto name =
        detail["display"].toObject()["name"].toString(detail["name"].toString(detail["id"].toString()));
    text(fit(name, 32, usable, "demibold"), left, y + 196, 32, "demibold");
    text(id + " / " + detail["version"].toString(), left, y + 242, 14, "regular", 0, muted);
    fill(left, y + 274, usable, 2, structure);
    int capabilities = 0;
    const auto values = detail["capabilities"].toObject();
    for (auto it = values.begin(); it != values.end(); ++it) {
        capabilities += it.value().toBool() ? 1 : 0;
    }
    const auto colWidth = (usable - 32) / 2;
    const auto field = [&](const QString &label, const QString &value, double fx, double fy) {
        text(label, fx, fy, 12, "regular", 0.5, muted);
        text(fit(value.isEmpty() ? QStringLiteral("—") : value, 16, colWidth), fx, fy + 22, 16);
    };
    field("PUBLISHER / 发布者", detail["publisher"].toString(), left, y + 304);
    field("LICENSE / 许可证", detail["license"].toString(), left + colWidth + 32, y + 304);
    field("ENTRY / 入口", detail["entry"].toObject()["file"].toString(), left, y + 382);
    field("CAPABILITIES / 能力", QString::number(capabilities) + " 项", left + colWidth + 32, y + 382);
    QString state = QStringLiteral("未安装");
    if (installed) {
        if (detail["updateAvailable"].toBool()) {
            state = QStringLiteral("已安装 / 可更新至 ") + detail["marketVersion"].toString();
        } else {
            state = enabled ? QStringLiteral("已安装 / 已启用") : QStringLiteral("已安装 / 已禁用");
        }
    }
    field("STATE / 状态", state, left, y + 460);
    limited(detail["compatibilityProblem"].toString(), left, y + 532, 13, usable);
    field("SOURCE / 来源", userInstalled ? QStringLiteral("用户安装") : QStringLiteral("内置"),
          left + colWidth + 32, y + 460);
    if (installed) {
        pluginButton(enabled ? "禁用插件" : "启用插件", left, y + 566, 190, 48, "plugin:toggle:" + id, 15);
        pluginButton("回滚上一版本", left + 206, y + 566, 190, 48, "plugin:rollback:" + id, 15);
        if (detail["canLogin"].toBool()) {
            pluginButton("账号登录", left + 206, y + 630, 190, 44, "music:login:" + id, 14);
        }
        if (userInstalled) {
            pluginButton("卸载插件", left, y + 630, 190, 44, "plugin:uninstall:" + id, 14, false,
                         dark ? QJsonArray{0.82, 0.47, 0.32, 1} : QJsonArray{0.6, 0.263, 0.125, 1});
        }
    } else {
        pluginButton("安装插件", left, y + 566, 190, 48, "plugin:market:" + id, 15, true);
    }
    if (!pluginManagerMessage.isEmpty()) {
        text(fit(pluginManagerMessage, 13, usable), left, y + 730, 13, "regular");
    }
}

namespace {
struct QualityDescription {
    QString title;
    QString caption;
    QString detail;
    QString badge;
};
const QHash<QString, QualityDescription> fallbackQualityDescriptions{
    {"auto", {"自动", "AUTO", "由当前来源选择可用的最高音质", ""}},
    {"standard", {"标准", "STANDARD", "日常聆听，兼顾音质与数据流量", ""}},
    {"hq", {"高品质", "HIGH QUALITY", "更充分保留有损编码中的声音细节", "hq"}},
    {"lossless", {"无损", "LOSSLESS", "无损编码，保留更完整的录音细节", "sq"}},
    {"hires", {"高解析无损", "HI-RES AUDIO", "还原高解析录音中的丰富层次", "hires"}},
    {"master", {"母带", "MASTER", "聆听母带版本中的细腻质感与动态", ""}},
    {"original", {"原始文件", "ORIGINAL", "直接播放来源提供的原始文件", ""}}};
QualityDescription qualityDescriptionFor(const QString &provider, const QString &id) {
    const auto value = ProviderRegistry::instance().qualityDescription(provider, id);
    QualityDescription description{value["title"].toString(), value["caption"].toString(),
                                   value["detail"].toString(), value["badge"].toString()};
    if (description.title.isEmpty()) {
        description = fallbackQualityDescriptions.value(id);
    }
    return description;
}
QString qualityLabelFor(const QString &provider, const QString &id) {
    static const QHash<QString, QString> fallback{
        {"auto", "自动"},        {"standard", "标准"}, {"hq", "高品质"},         {"lossless", "无损"},
        {"hires", "高解析无损"}, {"master", "母带"},   {"original", "原始文件"},
    };
    const auto title = ProviderRegistry::instance().qualityDescription(provider, id)["title"].toString();
    if (!title.isEmpty()) {
        return title;
    }
    return ProviderRegistry::instance().qualityLabel(provider, id, fallback.value(id, id));
}
}

/** 音质选项采用统一档案标记；重点档位展开为卡片，普通档位保持紧凑行高。 */
void NativeHud::qualityChoice(const QString &id, int number, double x, double y, double width,
                              bool featured) {
    const auto description = qualityDescriptionFor(m_music->provider, id);
    const auto selected = m_music->player.quality == id ||
                          (m_music->isSiren() && id == ProviderRegistry::instance().defaultQuality("siren"));
    if (m_contentSink) {
        m_contentSink->action(description.title + (selected ? " / 已选择" : ""), "quality:set:" + id);
        m_contentSink->text(description.detail);
        return;
    }
    const auto height = featured ? 174. : 57.;
    const auto accent = dark ? QJsonArray{0.69, 0.74, 0.53, 1} : QJsonArray{0.43, 0.48, 0.34, 1};
    auto tint = accent;
    tint[3] = selected ? 0.18 : 0.055;
    if (featured || selected) {
        fill(x, y, width, height, tint);
    }
    rule(x, y + height, width, selected ? 0.6 : 0.13);
    if (selected) {
        fill(x, y, 3, height, accent);
    }
    hit(x, y, width, height, "quality:set:" + id, description.title);
    const auto index = QString::number(number).rightJustified(2, '0');
    const auto key = "quality:" + m_music->provider + ":" + description.badge;
    const auto pixels = description.badge.isEmpty() ? QImage() : m_host->image(key);
    const auto badgeX = featured ? x + width - 104 : x + 30;
    const auto badgeY = featured ? y + 19 : y + 16;
    if (!pixels.isNull()) {
        const auto badgeWidth = std::min(68., 21. * pixels.width() / pixels.height());
        const auto badgeHeight = badgeWidth * pixels.height() / pixels.width();
        if (ProviderRegistry::instance().qualityBadgeBackground(m_music->provider)) {
            fill(badgeX - 4, badgeY - 4, badgeWidth + 8, badgeHeight + 8, {0.30, 0.33, 0.26, 1});
        }
        image(key, badgeX, badgeY, badgeWidth, badgeHeight);
    } else if (!featured) {
        QString label = "STD";
        if (id == "best") {
            label = "AUTO";
        } else if (description.badge == "hq") {
            label = "HQ";
        }
        text(label, x + 30, y + 18, 11, "demibold");
    }
    if (featured) {
        text(index + " / " + description.caption, x + 22, y + 22, 11, "demibold", 0.8);
        text(description.title, x + 22, y + 62, 26, "demibold");
        limited(description.detail, x + 22, y + 106, 13, width - 44);
        text(selected ? "✓ 已选择" : "选择此档 →", x + 22, y + 143, 12, "demibold");
    } else {
        text(index, x + 10, y + 20, 9);
        text(description.title, x + 112, y + 6, 17, "demibold");
        limited(description.detail, x + 112, y + 32, 12, width - 256);
        text(selected ? "✓ 已选择" : description.caption, x + width - 134, y + 20, 10, "demibold");
    }
}

/** 将播放偏好与实际音源分开呈现；卡片与设置共用播放器的音质切换入口。 */
void NativeHud::qualityPanel(double x, double y, double width) {
    const auto &music = *m_music;
    const auto &player = music.player;
    const auto left = x + 53;
    const auto usable = width - 106;
    QString actual = player.actualQuality.isEmpty() ? QStringLiteral("尚未确认")
                                                    : qualityLabelFor(music.provider, player.actualQuality);
    if (player.failed) {
        actual = "音源不可用";
    } else if (player.loading) {
        actual = "正在获取音源…";
    } else if (player.trial) {
        actual = "试听片段";
    }
    const auto accent = dark ? QJsonArray{0.69, 0.74, 0.53, 1} : QJsonArray{0.43, 0.48, 0.34, 1};
    fill(left, y + 195, 3, 48, accent);
    text("实际音源 / SOURCE", left + 17, y + 199, 10, "demibold", 0.6);
    text(actual, left + 17, y + 219, 18, "demibold");
    const auto preference = qualityDescriptionFor(music.provider, player.quality).title;
    limited("已选偏好：" + preference, left + usable * 0.52, y + 219, 14, usable * 0.48);
    rule(left, y + 257, usable, 0.25);
    const auto featured = ProviderRegistry::instance().qualityFeatured(music.provider);
    const auto cardWidth = (usable - 18) / 2;
    for (int index = 0; index < featured.size(); ++index) {
        qualityChoice(featured.at(index), index + 1, left + index * (cardWidth + 18), y + 278, cardWidth,
                      true);
    }
    const auto options = MusicPlayer::qualityOptions(music.provider);
    int row = 0;
    for (auto option = options.crbegin(); option != options.crend(); ++option) {
        if (!featured.contains(option->first)) {
            qualityChoice(option->first, row + 3, left, y + 474 + row * 58, usable, false);
            ++row;
        }
    }
    // 未开放手动选择的扩展音源仍展示官方图标名称，避免把图标当作额外可选档位。
    const auto extras = ProviderRegistry::instance().qualityExtras(music.provider);
    if (!extras.isEmpty()) {
        text("其他音源标识", left, y + 738, 11, "demibold");
        for (int index = 0; index < extras.size(); ++index) {
            const auto extra = extras.at(index).toObject();
            const auto id = extra["id"].toString();
            if (id.isEmpty()) {
                continue;
            }
            const auto key = "quality:" + music.provider + ":" + id;
            const auto pixels = m_host->image(key);
            const auto badgeX = left + 130 + index * 235;
            if (!pixels.isNull()) {
                const auto badgeWidth = 18. * pixels.width() / pixels.height();
                image(key, badgeX, y + 735, badgeWidth, 18);
                text(extra["label"].toString(id), badgeX + badgeWidth + 12, y + 737, 12);
            }
        }
    }
    rule(left, y + 775, usable, 0.22);
    text("选择与设置同步 · 切换保留播放位置", left, y + 791, 12);
    limited("可用音质由歌曲与平台权益决定，以实际音源为准。", left + usable * 0.47, y + 791, 12,
            usable * 0.53);
}
