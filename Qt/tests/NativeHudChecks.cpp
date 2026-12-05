#include "PluginTestPackage.h"
#include <QEventLoop>
#include "NativeHud.h"
#include "DesktopLyricsLayout.h"
#include "AppStorage.h"
#include "ProviderRegistry.h"
#include "PlatformFeatures.h"
#include "fg/FgCapability.h"
#include "fg/FgConfig.h"
#include "render/ArchiveHudLabel.h"
#include "NativeApplication.h"
#include "NativeCards.h"
#ifdef Q_OS_MACOS
#include "MacMenuBarSettings.h"
#endif
#if RHINE_SENTRY
#include "SentryTelemetry.h"
#endif
#include <cstring>
#include "LocalCollections.h"
#include "MusicData.h"
#include "MusicDiscover.h"
#include "PlayerBar.h"
#include "SettingsCard.h"
#include "SettingsSchema.h"
#include "DiscoverArtwork.h"
#include "DiscoverMusicCard.h"
#include <QCoreApplication>
#include <QElapsedTimer>
#include <QFile>
#include <QThread>
#include <QDebug>
#include <QDir>
#include <QGuiApplication>
#include <QJsonDocument>
#include <QPainter>
#include <QScopeGuard>
#include <QSet>
#include <QTemporaryDir>
#include <QUrl>
#include <algorithm>
#include <cmath>
#include <cstdio>

namespace {
QJsonObject song(int index) {
    auto value =
        MusicData::item("song", QString::number(index), "本地曲目 " + QString::number(index), "测试歌手");
    value["album"] = "测试专辑";
    value["albumID"] = "42";
    value["duration"] = 180000;
    value["wiki"] = "第一段百科\n第二段百科\n第三段百科\n第四段百科";
    value["artists"] = QJsonArray{QJsonObject{{"id", "7"}, {"name", "测试歌手"}}};
    return value;
}

// 辅助函数：检查 hits 中是否存在指定 action
bool hasAction(const QJsonArray &hits, const QString &action) {
    for (const auto &value : hits) {
        if (value.toObject()["action"].toString() == action) {
            return true;
        }
    }
    return false;
}

// 辅助函数：获取指定 action 的 hit 对象
QJsonObject getHit(const QJsonArray &hits, const QString &action) {
    for (const auto &value : hits) {
        auto hit = value.toObject();
        if (hit["action"].toString() == action) {
            return hit;
        }
    }
    return QJsonObject();
}

bool hasHudText(const QJsonArray &commands, const QString &label) {
    return std::any_of(commands.cbegin(), commands.cend(), [&](const auto &entry) {
        const auto command = entry.toArray();
        return command.at(0) == "text" && command.at(1) == label;
    });
}

bool hasHudText(const NativeHud &hud, const QString &label) {
    return hasHudText(hud.commands, label);
}

double hudTextOpacity(const QJsonArray &commands, const QString &label) {
    QVector<double> saved;
    double opacity = 1.;
    for (const auto &value : commands) {
        const auto command = value.toArray();
        if (command[0] == "save") {
            saved.append(opacity);
        } else if (command[0] == "restore" && !saved.isEmpty()) {
            opacity = saved.takeLast();
        } else if (command[0] == "alpha") {
            opacity *= command[1].toDouble();
        } else if (command[0] == "text" && command[1] == label) {
            return opacity;
        }
    }
    return -1.;
}

QStringList settingsInSection(SettingsSchema::SectionId id) {
    QVector<const SettingsSchema::SettingDescriptor *> rows;
    for (const auto &descriptor : SettingsSchema::descriptors()) {
        if (descriptor.section == id) {
            rows.append(&descriptor);
        }
    }
    std::sort(rows.begin(), rows.end(),
              [](const auto *left, const auto *right) { return left->order < right->order; });
    QStringList ids;
    for (const auto *row : rows) {
        ids.append(row->id);
    }
    return ids;
}

/** 锁定设置分组顺序、动态默认值和行备注字号，避免后续排序改动回退。 */
bool checkSettingsSchema() {
    struct ExpectedSection {
        SettingsSchema::SectionId id;
        int number;
        const char *titleEn;
        const char *titleZh;
    };
    const QVector<ExpectedSection> expectedSections{
        {SettingsSchema::SectionId::Provider, 1, "PROVIDER ACCESS", "音乐平台"},
        {SettingsSchema::SectionId::Audio, 2, "AUDIO", "音频"},
        {SettingsSchema::SectionId::Playback, 3, "PLAYBACK", "播放"},
        {SettingsSchema::SectionId::Preferences, 4, "TERMINAL PREFERENCES", "终端偏好"},
        {SettingsSchema::SectionId::Rendering, 5, "RENDERING SETTINGS", "渲染设置"},
        {SettingsSchema::SectionId::Experimental, 6, "EXPERIMENTAL FEATURES", "实验性功能"},
        {SettingsSchema::SectionId::Storage, 7, "STORAGE", "存储与缓存"},
        {SettingsSchema::SectionId::Performance, 8, "PERFORMANCE", "性能与诊断"},
        {SettingsSchema::SectionId::Footer, 9, "CONFIG", "配置管理"},
        {SettingsSchema::SectionId::Update, 10, "SOFTWARE UPDATE", "软件更新"},
        {SettingsSchema::SectionId::Project, 11, "PROJECT", "项目与开源参考"},
    };
    const auto &sections = SettingsSchema::sections();
    if (sections.size() != expectedSections.size()) {
        qCritical() << "Settings section count changed" << sections.size();
        return false;
    }
    for (int index = 0; index < expectedSections.size(); ++index) {
        const auto &actual = sections.at(index);
        const auto &expected = expectedSections.at(index);
        if (actual.id != expected.id || actual.number != expected.number ||
            actual.titleEn != expected.titleEn || actual.titleZh != expected.titleZh) {
            qCritical() << "Settings section order or title changed at" << index;
            return false;
        }
    }
    QStringList audio{"quality"};
    if constexpr (PlatformFeatures::AutomaticTransition) {
        audio.append("apple-smart-transition");
    }
#if !defined(Q_OS_MACOS) && !defined(Q_OS_IOS)
    audio.append("audio-output-policy");
#endif
    audio.append("mv-auto");
#ifdef Q_OS_WIN
    audio.append("audio-exclusive");
#endif
    audio.append("alternative");
    QStringList preferences{"theme", "case-appearance", "text-scale", "archive-mask", "play-button-style"};
    if constexpr (PlatformFeatures::InterfaceSounds) {
        preferences.append("ui-sounds");
    }
    preferences.append({"archive-tutorial", "window", "close-behavior", "startup-animation", "replay",
                        "official-player"});
    const QVector<QPair<SettingsSchema::SectionId, QStringList>> expectedRows{
        {SettingsSchema::SectionId::Audio, audio},
        {SettingsSchema::SectionId::Playback,
         {
             "lyrics-font-scale", "lyrics-blur",
#if defined(Q_OS_WIN) || defined(Q_OS_MACOS)
             "cantonese-spelling",
#endif
             "desktop-lyrics",
#ifdef Q_OS_MACOS
             "menu-bar-lyrics",
#endif
             "global-shortcuts-settings", "archive-shortcuts-settings", "single-play-mode",
             "archive-disc-action", "archive-enter-action", "archive-track-key-action", "archive-column-key-action",
             "archive-wheel-action", "archive-drag-action",
             "detail-autoplay", "skip-detail-on-switch"}},
        {SettingsSchema::SectionId::Preferences, preferences},
        {SettingsSchema::SectionId::Rendering,
         {"graphics-backend", "gpu-index", "vsync", "render-scale", "aa-mode", "aa-scale", "msaa",
          "fsr-quality", "fsr-sharpness", "fg", "motion"}},
        {SettingsSchema::SectionId::Project,
         {"project-home", "project-rhine", "project-lyricsx", "project-lyricskit", "project-lyrimuse"}},
    };
    for (const auto &expected : expectedRows) {
        if (settingsInSection(expected.first) != expected.second) {
            qCritical() << "Settings rows changed inside section" << int(expected.first);
            return false;
        }
    }

    SettingsSchema::SettingsContext context;
    const auto *theme = SettingsSchema::find("theme");
    const auto *textScale = SettingsSchema::find("text-scale");
    const auto *transition = SettingsSchema::find("apple-smart-transition");
    if (!theme || SettingsSchema::resolvedDefault(*theme, context) != "system" ||
        SettingsSchema::choices(*theme, context).size() != 3 ||
        SettingsSchema::normalize(*theme, context, "system") != "system" ||
        SettingsSchema::displayLabel(*theme, context) != QStringLiteral("跟随系统") ||
        (transition && SettingsSchema::resolvedDefault(*transition, context) != "on")) {
        qCritical() << "界面配色未恢复系统选项或播放过渡未默认启用";
        return false;
    }
    if (!textScale || textScale->binding.preferenceKey != "text-scale" ||
        SettingsSchema::resolvedDefault(*textScale, context) != "100" ||
        SettingsSchema::choices(*textScale, context).size() != 4 ||
        SettingsSchema::normalize(*textScale, context, "invalid") != "100" ||
        SettingsSchema::normalize(*textScale, context, "200") != "130" ||
        !Host::isPreferenceKey("text-scale")) {
        qCritical() << "Interface scale preference is missing its default, choices, migration, or key";
        return false;
    }
    const auto *caseAppearance = SettingsSchema::find("case-appearance");
    const auto caseChoices = caseAppearance ? SettingsSchema::choices(*caseAppearance, context)
                                            : QVector<SettingsSchema::SettingChoice>{};
    if (!caseAppearance || caseAppearance->binding.preferenceKey != "case-appearance" ||
        caseAppearance->titleZh != QStringLiteral("主题") ||
        SettingsSchema::resolvedDefault(*caseAppearance, context) != "classic" ||
        caseChoices.size() != 2 || caseChoices[0].value != "classic" ||
        caseChoices[0].label != QStringLiteral("莱茵") || caseChoices[1].value != "glass" ||
        caseChoices[1].label != QStringLiteral("透明") ||
        SettingsSchema::normalize(*caseAppearance, context, "glass") != "glass" ||
        SettingsSchema::normalize(*caseAppearance, context, "invalid") != "classic" ||
        !Host::isPreferenceKey("case-appearance")) {
        qCritical() << "主题设置缺少默认值、莱茵/透明候选项、归一化或偏好键";
        return false;
    }
    const auto *mask = SettingsSchema::find("archive-mask");
    const auto *debug = SettingsSchema::find("debug-mode");
    const auto *vsync = SettingsSchema::find("vsync");
    constexpr bool expectedVSync = true;
    if (!vsync || SettingsSchema::resolvedDefault(*vsync, context) != (expectedVSync ? "on" : "off") ||
        SettingsSchema::read(*vsync, context).boolean != expectedVSync ||
        RhineFg::windowVSyncEnabled({}) != expectedVSync ||
        !RhineFg::windowVSyncEnabled(QStringLiteral("on")) ||
        RhineFg::windowVSyncEnabled(QStringLiteral("off"))) {
        qCritical() << "垂直同步默认值或已保存设置不符合平台约定";
        return false;
    }
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN)
    constexpr bool debugModeVisible = true;
#else
    constexpr bool debugModeVisible = false;
#endif
#if RHINE_SENTRY
    const bool debugModeEnabled = !RhineSentry::enabled();
#else
    constexpr bool debugModeEnabled = true;
#endif
    if (!mask || SettingsSchema::resolvedDefault(*mask, context) != "0" || context.archiveMaskStrength != 0 ||
        !debug || SettingsSchema::resolvedDefault(*debug, context) != "off" ||
        SettingsSchema::visible(*debug, context) != debugModeVisible ||
        SettingsSchema::enabled(*debug, context) != debugModeEnabled) {
        qCritical() << "Right mask default or telemetry-gated debug mode settings are invalid";
        return false;
    }
    if constexpr (PlatformFeatures::InterfaceSounds) {
        const auto *sounds = SettingsSchema::find("ui-sounds");
        if (!sounds || SettingsSchema::displayLabel(*sounds, context) != QStringLiteral("开启")) {
            qCritical() << "Interface sounds preference lost its enabled label";
            return false;
        }
        const auto options = SettingsSchema::choices(*sounds, context);
        if (options.size() != 2 || options.at(0).value != "off" ||
            options.at(0).label != QStringLiteral("关闭") || options.at(1).value != "on" ||
            options.at(1).label != QStringLiteral("开启")) {
            qCritical() << "Interface sounds preference has missing or invalid dropdown choices";
            return false;
        }
        if (!SettingsSchema::read(*sounds, context).boolean ||
            SettingsSchema::switchTarget(*sounds, context) != "off" || !Host::isPreferenceKey("ui-sounds")) {
            qCritical() << "Interface sounds preference did not default to on";
            return false;
        }
    }

    SettingsSchema::SettingDescriptor title;
    title.kind = SettingsSchema::SettingKind::Action;
    title.titleEn = "TITLE";
    title.titleZh = "标题";
    title.description = "备注";
    title.showDescription = true;
    title.actionLabel = "操作";
    SettingsSchema::SettingsSection section;
    section.titleEn = "TEST";
    section.titleZh = "测试";
    SettingsCard::RowModel row;
    row.descriptor = &title;
    row.label = title.actionLabel;
    row.enabled = true;
    SettingsCard::SectionModel sectionModel;
    sectionModel.meta = &section;
    sectionModel.rows.append(row);
    SettingsCard::Model model;
    model.viewport = {0, 0, 1000, 300};
    model.sections.append(sectionModel);
    const auto layout = SettingsCard::layout(model);
    row.choices = {{"a", "A"}, {"b", "B"}, {"c", "C"}, {"d", "D"}, {"e", "E"}, {"f", "F"}, {"g", "G"}};
    const QRectF anchor(600, 240, 240, 48);
    const auto menu = SettingsCard::choiceMenu(row, anchor, model.viewport, 50, 0);
    if (menu.size() != 4 || menu.last().action != "settings:options-from:3" ||
        menu.last().bounds.bottom() != anchor.top() || !model.viewport.contains(menu.first().bounds)) {
        qCritical() << "Long dropdown did not open above its anchor with reachable overflow choices";
        return false;
    }
    const auto lastPage = SettingsCard::choiceMenu(row, anchor, model.viewport, 50, 6);
    if (lastPage.size() != 2 || lastPage.first().label != "G" || lastPage.last().action != "settings:options-from:3") {
        return false;
    }
    SettingsCard::Colors colors;
    colors.ink = {0, 0, 0, 1};
    colors.muted = {0.5, 0.5, 0.5, 1};
    colors.faint = {0, 0, 0, 0.1};
    colors.line = {0, 0, 0, 0.2};
    colors.soft = {0, 0, 0, 0.03};
    colors.gold = {0.8, 0.6, 0.2, 1};
    double titleSize = 0;
    double noteSize = 0;
    QJsonArray noteColor;
    SettingsCard::Canvas canvas;
    canvas.fill = [](double, double, double, double, QJsonArray) {};
    canvas.text = [&](QString value, double, double, double size, QString, double, QJsonArray color) {
        if (value == title.titleZh) {
            titleSize = size;
        } else if (value == title.description) {
            noteSize = size;
            noteColor = color;
        }
    };
    canvas.fit = [](QString value, double, double, QString) { return value; };
    canvas.hit = [](double, double, double, double, QString, QString) {};
    canvas.centered = [](QString, double, double, double, QString, bool) {};
    canvas.stroke = [](const QRectF &, QJsonArray) {};
    canvas.custom = [](QString, const QRectF &, double) {};
    SettingsCard::paint(model, layout, colors, canvas);
    if (titleSize <= 0 || titleSize != noteSize || noteColor != colors.muted) {
        qCritical() << "Settings note size or muted color differs from its title";
        return false;
    }
    return true;
}

// 测试使用已安装的第一个远程来源；core-only 时退回内置来源。
QString hudTestProvider() {
    for (const auto &id : ProviderRegistry::instance().ids()) {
        if (id != "local" && id != "siren") {
            return id;
        }
    }
    return "siren";
}

// 创建测试用的 MusicLibrary
MusicLibrary *createTestMusicLibrary(Host *host, const QString &provider, const QJsonObject &content) {
    MusicLibrary *music = new MusicLibrary(host, content);
    music->provider = provider;
    music->api.provider = provider;
    music->uid = "42";
    music->nickname = "测试账号";
    music->status = "离线固定时间校验";
    music->keyword = "本地";
    music->loginStatus = "等待确认";
    music->coverImage.clear();
    music->replaceLikedIDs(QJsonArray{"1"});

    QJsonArray songs;
    for (int index = 1; index <= 20; ++index) {
        songs.append(song(index));
    }
    music->current = songs.first().toObject();
    music->tracks = songs;
    for (int lane = 0; lane < 5; ++lane) {
        music->lists[lane] = songs;
        music->totals[lane] = songs.size();
        music->hasMore[lane] = false;
    }
    music->player.queue.replace(songs);
    music->player.current = music->current;
    music->player.queue.select(2);
    music->player.state = {
        {"playing", true}, {"position", 45678}, {"duration", 180000}, {"volume", 0.7}, {"seekable", true}};
    music->player.status = "原生播放器";
    music->player.quality = "exhigh";
    music->player.alternative = false;
    music->discover->items = songs;
    music->discover->status = "本地发现";
    music->discover->more = true;
    return music;
}
}

/**
 * Native HUD 核心功能回归测试
 *
 * 验证关键交互逻辑和状态管理，不依赖像素对比。
 */
namespace {
bool checkReverseCollectionSort(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    constexpr auto reverse = "music:sort:detail:toggle-reverse";
    MusicLibrary music(&host, content);
    NativeHud hud(&host, &glyphs, &music, {});
    hud.reduced = true;
    const QJsonObject frame{{"mode", "detail"}, {"detail", 1}};
    const QJsonArray original{song(1), song(2), song(3)};
    const QJsonArray reversed{song(3), song(2), song(1)};
    for (const auto &kind : {"playlist", "album"}) {
        music.directory = std::make_shared<MusicDirectory>();
        music.current = music.directory->item = MusicData::item(kind, "123", "倒序测试");
        music.directoryInfo = true;
        music.directory->songs = original;
        music.directory->ids = {"1", "missing", "2", "3"};
        music.directory->cursor = 4;
        hud.draw(frame, 1920, 1.);
        const auto option = getHit(hud.hits, reverse);
        if (option.isEmpty()) {
            return false;
        }
        hud.action(option["action"].toString());
        const auto queue = music.directorySource();
        if (!hud.modal.isEmpty() || music.directory->orderedSongs() != reversed || queue.items != reversed ||
            queue.ids != QJsonArray{"3", "2", "missing", "1"} || music.directory->index != 2 ||
            !music.restoreSessionState(music.sessionState()) || music.directory->orderedSongs() != reversed) {
            return false;
        }
        auto legacy = music.sessionState();
        auto folders = legacy["directories"].toArray();
        auto folder = folders.last().toObject();
        folder["sortField"] = "reverse";
        folder.remove("sortDescending");
        folders.replace(folders.size() - 1, folder);
        legacy["directories"] = folders;
        if (!music.restoreSessionState(legacy) || music.directory->sortField != "none" ||
            music.directory->orderedSongs() != reversed) {
            return false;
        }
        hud.action(reverse);
        if (music.directory->orderedSongs() != original || music.directory->index != 0) {
            return false;
        }
    }
    return true;
}

/** 固定分页输入验证全量排序、恢复原序与点击映射，不访问真实音乐服务。 */
bool checkSorting(const QString &root, Glyphs &glyphs, const QJsonObject &content) {
    constexpr auto reverse = "music:sort:detail:toggle-reverse";
    Host host(root, true);
    MusicLibrary music(&host, content);
    music.provider = hudTestProvider();
    music.api.provider = hudTestProvider();
    music.uid = "42";
    const auto track = [](int id, QString title, QString album, QString artist) {
        auto value = song(id);
        value["title"] = title;
        value["album"] = album;
        value["artist"] = artist;
        return value;
    };
    const QJsonArray original{track(1, "Z", "B", "C"), track(2, "A10", "A", "B"), track(3, "A2", "A", "A"),
                              track(4, "A2", "", "A")};
    if (MusicData::sortOrder(original, "title") != QVector<int>{2, 3, 1, 0} ||
        MusicData::sortOrder(original, "album") != QVector<int>{1, 2, 0, 3} ||
        MusicData::sortOrder(original, "artist") != QVector<int>{2, 3, 1, 0} ||
        MusicData::searchOrder(original, "A2") != QVector<int>{2, 3} ||
        MusicData::searchOrder(original, "", "title") != QVector<int>{2, 3, 1, 0}) {
        qCritical() << "Stable natural sorting or missing-name placement failed";
        return false;
    }
    int pages = 0;
    bool failed = false;
    host.fixture = [&](QString route, QJsonObject parameters) {
        QJsonValue value;
        if (route.endsWith("/songs")) {
            ++pages;
            if (failed) {
                return QJsonObject{{"body", QJsonObject{{"code", 500}, {"message", "测试补页失败"}}}};
            }
            QJsonArray values;
            for (const auto &id : parameters["args"].toArray().at(0).toArray()) {
                const auto index = id.toString().toInt() - 1;
                if (index >= 0 && index < original.size()) {
                    values.append(original.at(index));
                }
            }
            value = values;
        }
        return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", value}}}};
    };
    HudSceneActions scene;
    scene.mode = [](QString) {};
    scene.pointer = [](QString, double, double, double) {};
    NativeHud hud(&host, &glyphs, &music, scene);
    hud.reduced = true;
    QJsonObject frame{{"mode", "detail"}, {"selected", 0}, {"detail", 1}};
    const auto settle = [&] {
        QElapsedTimer elapsed;
        elapsed.start();
        while (hud.state()["sortLoading"].toBool() && elapsed.elapsed() < 3000) {
            QCoreApplication::processEvents();
            QThread::msleep(1);
        }
        return !hud.state()["sortLoading"].toBool();
    };
    music.directory = std::make_shared<MusicDirectory>();
    music.directory->item = MusicData::item("playlist", "8", "排序测试");
    music.directory->songs = QJsonArray{original.first()};
    music.directory->ids = QJsonArray{"1", "missing", "2", "3", "4"};
    music.directory->cursor = 1;
    music.current = music.directory->item;
    music.directoryInfo = true;
    frame["mode"] = "detail";
    hud.draw(frame, 1920, 50);
    const auto playButton = getHit(hud.hits, "music:play-loaded");
    const auto sortButton = getHit(hud.hits, "music:sort-menu");
    const auto reverseButton = getHit(hud.hits, reverse);
    const auto search = getHit(hud.hits, "music:playlist-search");
    if (sortButton.isEmpty() || sortButton["y"] != playButton["y"] ||
        sortButton["height"] != playButton["height"] ||
        sortButton["x"].toDouble() <= playButton["x"].toDouble() + playButton["width"].toDouble() ||
        reverseButton["y"] != sortButton["y"] || reverseButton["height"] != sortButton["height"] ||
        reverseButton["x"].toDouble() <= sortButton["x"].toDouble() + sortButton["width"].toDouble() ||
        search["x"].toDouble() <= reverseButton["x"].toDouble() + reverseButton["width"].toDouble() ||
        hasAction(hud.hits, "music:sort:detail:album")) {
        qCritical() << "Playlist sorting button is not collapsed or aligned with play-all";
        return false;
    }
    hud.action("music:playlist-search");
    if (hud.state()["inputX"] != search["x"] || hud.state()["inputWidth"] != search["width"]) {
        qCritical() << "Playlist search input no longer aligns with the relocated field";
        return false;
    }
    hud.action("music:playlist-search-close");
    hud.action("music:sort-menu");
    hud.draw(frame, 1920, 51);
    if (hasAction(hud.hits, reverse) || hasAction(hud.hits, "music:sort:detail:reverse")) {
        qCritical() << "Reverse order is still offered as a sorting method";
        return false;
    }
    for (const auto &field : {"none", "title", "album", "artist"}) {
        if (!hasAction(hud.hits, "music:sort:detail:" + QString(field))) {
            qCritical() << "Sorting menu is missing an option" << field;
            return false;
        }
    }
    hud.action("music:sort:detail:album");
    if (!hud.modal.isEmpty()) {
        qCritical() << "Sorting selection did not dismiss the menu";
        return false;
    }
    if (!settle() || music.directory->songs != original) {
        qCritical() << "Playlist sorting did not finish pagination";
        return false;
    }
    hud.draw(frame, 1920, 51);
    const auto sorted = QJsonArray{original.at(1), original.at(2), original.at(0), original.at(3)};
    const auto queueSource = music.directorySource();
    if (music.libraryItems() != sorted || MusicData::slice(queueSource.items, 0, 4) != sorted ||
        queueSource.ids.last().toString() != "missing" || music.directory->index != 2 ||
        music.directory->cursor != 5) {
        qCritical() << "Library, selection, queue or pagination did not follow detail sorting";
        return false;
    }
    const auto saved = music.sessionState();
    if (!music.restoreSessionState(saved) || music.libraryItems() != sorted ||
        music.directory->sortField != "album") {
        qCritical() << "Session restore lost playlist sorting";
        return false;
    }
    const auto playingQueue = music.player.queue.items();
    hud.action(reverse);
    const QJsonArray reversed{original.at(3), original.at(0), original.at(2), original.at(1)};
    const auto reversedQueue = music.directorySource();
    if (music.directory->sortField != "album" || !music.directory->sortDescending ||
        music.libraryItems() != reversed || reversedQueue.items != reversed ||
        reversedQueue.ids != QJsonArray{"4", "1", "3", "2", "missing"} || music.directory->index != 1 ||
        music.player.queue.items() != playingQueue || !music.restoreSessionState(music.sessionState()) ||
        music.libraryItems() != reversed) {
        qCritical() << "Reversing album sort lost its field, selected song, playback order or saved direction";
        return false;
    }
    hud.draw(frame, 1920, 51.1);
    if (getHit(hud.hits, "music:track:0")["label"] != "A2" ||
        getHit(hud.hits, "music:track:1")["label"] != "Z") {
        qCritical() << "Reversed display rows are out of sync with their song hits";
        return false;
    }
    hud.action("music:sort:detail:title");
    const QJsonArray reversedTitle{original.at(0), original.at(1), original.at(3), original.at(2)};
    if (!music.directory->sortDescending || music.libraryItems() != reversedTitle) {
        qCritical() << "Changing the sorting method reset the reverse switch";
        return false;
    }
    hud.action("music:sort:detail:album");
    hud.action(reverse);
    hud.draw(frame, 1920, 51.2);
    const auto first = getHit(hud.hits, "music:track:0");
    const auto last = getHit(hud.hits, "music:track:3");
    if (first.isEmpty() || last.isEmpty() || first["y"].toDouble() >= last["y"].toDouble()) {
        qCritical() << "Playlist sorted hits lost their canonical indices";
        return false;
    }
    hud.action("music:track:0");
    if (music.current["id"] != "2") {
        qCritical() << "Sorted playlist selected the wrong song";
        return false;
    }
    music.returnToDirectory();
    frame["mode"] = "archive";
    hud.draw(frame, 1920, 52);
    if (music.libraryItems() != sorted || hasAction(hud.hits, "music:sort-menu")) {
        qCritical() << "Archive did not retain sorted songs or exposed a sorting control";
        return false;
    }
    music.navigateDirectory(1);
    if (music.current["id"] != "3") {
        qCritical() << "Archive navigation did not follow sorted order";
        return false;
    }
    music.showDirectoryInfo();
    frame["mode"] = "detail";
    hud.draw(frame, 1920, 53);
    hud.action("music:sort-menu");
    hud.action("music:sort:detail:none");
    if (music.libraryItems() != original || music.directory->index != 2) {
        qCritical() << "Default order did not preserve the selected song";
        return false;
    }
    // 补页失败须停止重试，关闭页面须取消尚未发出的请求。
    music.directory->ids.append("5");
    failed = true;
    const auto beforeFailure = pages;
    hud.action("music:sort-menu");
    hud.action("music:sort:detail:artist");
    if (!settle() || pages != beforeFailure + 1 || !music.status.contains("未能补齐")) {
        qCritical() << "Sorting pagination did not stop after failure";
        return false;
    }
    const auto beforeClose = pages;
    hud.action("music:sort-menu");
    hud.action("music:sort:detail:album");
    hud.openModal("saved");
    hud.draw(frame, 1920, 54);
    QCoreApplication::processEvents();
    if (hud.state()["sortLoading"].toBool() || pages != beforeClose ||
        hasAction(hud.hits, "music:sort-menu") || hasAction(hud.hits, "music:sort:library:title")) {
        qCritical() << "Library exposed sorting controls or kept loading a closed detail page";
        return false;
    }
    return true;
}

/** 竖屏歌单搜索只限定当前目录，结果播放沿用完整歌单队列并保持排序不改队列。 */
bool checkMobilePlaylistActions(const QString &root, Glyphs &glyphs, const QJsonObject &content) {
    Host host(root, true);
    std::unique_ptr<MusicLibrary> music(createTestMusicLibrary(&host, hudTestProvider(), content));
    const auto track = [](int id, QString title) {
        auto value = song(id);
        value["title"] = title;
        value["album"] = "Archive";
        value["artist"] = "Artist";
        value["provider"] = hudTestProvider();
        return value;
    };
    const QJsonArray songs{track(1, "Alpha"), track(2, "Remote Alpha"), track(3, "Last")};
    QJsonArray ids;
    for (const auto &value : songs) {
        ids.append(value.toObject()["id"]);
    }
    auto directory = std::make_shared<MusicDirectory>();
    directory->item = MusicData::item("playlist", "88", "核心歌单");
    directory->item["trackCount"] = songs.size();
    directory->songs = songs;
    directory->ids = ids;
    directory->cursor = ids.size();
    directory->parentLane = 2;
    music->directory = directory;
    music->current = directory->item;
    music->tracks = songs;
    music->trackIDs = ids;
    music->trackCursor = ids.size();
    music->selectedLane = 2;
    music->player.queue.replace(songs);
    music->player.current = songs.first().toObject();
    music->player.queue.select(0);
    host.fixture = [songs](QString route, QJsonObject) {
        QJsonValue value;
        if (route.endsWith("/songs")) {
            value = songs;
        }
        return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", value}}}};
    };
    HudSceneActions scene;
    scene.mode = [](QString) {};
    scene.pointer = [](QString, double, double, double) {};
    NativeHud hud(&host, &glyphs, music.get(), scene);
    hud.reduced = true;
    const QJsonObject frame{{"mode", "archive"}, {"detail", 1}, {"selected", 0}};
    music->frame = frame;
    constexpr double width = 393. * 1080 / 852;
    hud.draw(frame, width, 1);
    if (hud.state()["archiveKind"].toString() != "playlist" || !hasAction(hud.hits, "mobile:play-archive") ||
        !hasAction(hud.hits, "mobile:playlist-search") || !hasAction(hud.hits, "mobile:playlist-sort")) {
        qCritical() << "Mobile playlist toolbar is incomplete";
        return false;
    }

    const auto queueBeforeSort = music->player.queue.items();
    hud.action("mobile:playlist-sort");
    hud.draw(frame, width, 2);
    if (music->directory->sortField != "title" || music->player.queue.items() != queueBeforeSort) {
        qCritical() << "Playlist sorting changed playback queue";
        return false;
    }

    music->keyword = "global";
    const auto globalResults = music->lists[0];
    hud.action("mobile:playlist-search");
    hud.draw(frame, width, 3);
    hud.setQuery("Remote");
    hud.draw(frame, width, 4);
    if (!hud.state()["playlistSearchScoped"].toBool() || !hud.state()["playlistSearchComplete"].toBool() ||
        !hasAction(hud.hits, "music:result:0:2") || music->keyword != "global" ||
        music->lists[0] != globalResults) {
        qCritical() << "Playlist-scoped search leaked global state or missed its result";
        return false;
    }
    const auto expectedQueue = music->directory->orderedSongs();
    hud.action("music:result:0:2");
    QCoreApplication::processEvents();
    if (music->player.current["id"] != "2" || music->player.queue.items() != expectedQueue ||
        music->player.queue.index() != 2) {
        qCritical() << "Playlist search result did not use the complete playlist queue";
        return false;
    }

    hud.draw(frame, width, 5);
    music->directory.reset();
    music->selectedLane = 1;
    music->columns[1] = "收藏的歌曲";
    music->lists[1] = songs;
    music->totals[1] = songs.size();
    music->hasMore[1] = false;
    music->current = songs.first().toObject();
    music->changed();
    hud.draw(frame, width, 6);
    if (!hasAction(hud.hits, "mobile:play-liked") || !hasAction(hud.hits, "mobile:playlist-search") ||
        !hasAction(hud.hits, "mobile:playlist-sort")) {
        qCritical() << "Liked archive depended on its display label";
        return false;
    }
    return true;
}

/** 专辑/歌单详情卡改版只调整内部；外框、封面、播放/排序与曲目行仍沿用原坐标。 */
bool checkCollectionCard(const QString &root, Glyphs &glyphs, const QJsonObject &content) {
    Host host(root, true);
    MusicLibrary music(&host, content);
    music.provider = hudTestProvider();
    music.api.provider = hudTestProvider();
    music.uid = "42";
    music.current = MusicData::item("album", "165148405", "孤星 OST", "塞壬唱片-MSR");
    music.current["date"] = "2023-05-09";
    music.current["trackCount"] = 20;
    music.current["description"] = "从来没有人质疑日升月落，也没有人质疑万物生长。";
    QJsonArray songs;
    for (int index = 1; index <= 20; ++index) {
        songs.append(song(index));
    }
    music.tracks = songs;
    const QString coverKey = "file:///rhine-offline/collection-cover.png";
    QImage cover(64, 64, QImage::Format_RGB32);
    cover.fill(Qt::green);
    host.fixtureImage(coverKey, cover);
    music.coverImage = coverKey;
    HudSceneActions scene;
    scene.mode = [](QString) {};
    scene.pointer = [](QString, double, double, double) {};
    NativeHud hud(&host, &glyphs, &music, scene);
    hud.reduced = true;
    const QJsonObject frame{{"mode", "detail"}, {"detail", 1}};
    for (const double stageWidth : {1280.0, 1920.0, 2560.0}) {
        const QRectF expected(40, 260, stageWidth - 80, 696);
        if (hud.detailBounds(stageWidth) != expected) {
            qCritical() << "Collection card changed its external geometry" << stageWidth;
            return false;
        }
        const auto layout = hud.containerLayout(stageWidth);
        const auto sideWidth = layout.sidebar - 44;
        const auto coverSize = std::min(250.0, sideWidth - 16);
        const auto artX = layout.left + 22 + (sideWidth - coverSize) / 2;
        hud.draw(frame, stageWidth, 50);
        bool artwork = false;
        bool kicker = false;
        for (const auto &value : hud.commands) {
            const auto command = value.toArray();
            if (command.size() == 6 && command.first() == "image" && command.at(1) == coverKey) {
                artwork = command.at(2).toDouble() == artX && command.at(3).toDouble() == 352 &&
                          command.at(4).toDouble() == coverSize && command.at(5).toDouble() == coverSize;
            }
            if (command.size() > 2 && command.first() == "text" && command.at(1) == "03 / ALBUM RECORD") {
                kicker = true;
            }
        }
        const auto play = getHit(hud.hits, "music:play-loaded");
        const auto firstRow = getHit(hud.hits, "music:track:0");
        const auto secondRow = getHit(hud.hits, "music:track:1");
        if (!artwork || !kicker || play.isEmpty() || firstRow.isEmpty() || secondRow.isEmpty()) {
            qCritical() << "Collection card lost its archive artwork, header or principal actions"
                        << stageWidth << artwork << kicker;
            return false;
        }
        if (play["x"].toDouble() != layout.x || play["y"].toDouble() != 339 ||
            play["width"].toDouble() != 180 || play["height"].toDouble() != 44) {
            qCritical() << "Collection toolbar moved from its fixed layout" << stageWidth;
            return false;
        }
        bool sheetRule = false;
        for (const auto &value : hud.commands) {
            const auto command = value.toArray();
            if (command.size() == 6 && command.first() == "fill" &&
                command.at(3).toDouble() == expected.y() && command.at(5).toDouble() == 3) {
                sheetRule = command.at(2).toDouble() == layout.x - 18 &&
                            command.at(4).toDouble() == layout.width + 18;
            }
        }
        if (!sheetRule) {
            qCritical() << "Collection card top rule no longer reaches the sheet divider" << stageWidth;
            return false;
        }
        if (firstRow["x"].toDouble() != layout.x - 8 || firstRow["y"].toDouble() != layout.rowsY ||
            firstRow["width"].toDouble() != layout.width - 6 ||
            firstRow["height"].toDouble() != layout.rowHeight - 2 ||
            secondRow["y"].toDouble() - firstRow["y"].toDouble() != layout.rowHeight) {
            qCritical() << "Collection track rows changed their fixed geometry" << stageWidth;
            return false;
        }
        for (const auto &value : hud.hits) {
            const auto hit = value.toObject();
            const auto action = hit["action"].toString();
            const bool cardAction = action == "music:play-loaded" || action == "music:sort-menu" ||
                                    action == "music:artist-tab:songs" ||
                                    action == "music:artist-tab:albums" ||
                                    action == "music:rename-playlist" || action == "music:delete-playlist" ||
                                    action == "music:subscribe" || action == "music:source";
            if (!cardAction) {
                continue;
            }
            const QRectF rectangle(hit["x"].toDouble(), hit["y"].toDouble(), hit["width"].toDouble(),
                                   hit["height"].toDouble());
            if (!expected.contains(rectangle)) {
                qCritical() << "Collection action escaped the card bounds" << stageWidth << action;
                return false;
            }
        }
    }
    // 歌单管理入口与收藏/来源按钮保持原有槽位，改版后仍然可点击。
    music.current = MusicData::item("playlist", "8", "测试歌单", "测试账号");
    music.current["creatorID"] = "42";
    music.current["owned"] = true;
    music.current["dirId"] = "8";
    hud.draw(frame, 1920, 50);
    const auto sort = getHit(hud.hits, "music:sort-menu");
    const auto layout = hud.containerLayout(1920);
    if (sort["x"].toDouble() != layout.x + 195 || sort["y"].toDouble() != 339 ||
        sort["width"].toDouble() != 180 || sort["height"].toDouble() != 44) {
        qCritical() << "Playlist sort no longer aligns with the play-all button";
        return false;
    }
    for (const auto &action :
         {"music:rename-playlist", "music:delete-playlist", "music:subscribe", "music:source"}) {
        if (!hasAction(hud.hits, action)) {
            qCritical() << "Collection card lost a management action" << action;
            return false;
        }
    }
    // 收藏按钮需读取真实收藏集合，不能在已收藏时仍显示“＋ 收藏”。
    const auto playlistKey = music.current["key"].toString();
    music.subscriptions.insert(playlistKey);
    music.subscriptionStates.insert(playlistKey, "subscribed");
    hud.draw(frame, 1920, 50);
    bool subscribedLabel = false;
    for (const auto &value : hud.commands) {
        const auto command = value.toArray();
        if (command.size() > 2 && command.first() == "text" && command.at(1) == "✓ 已收藏歌单") {
            subscribedLabel = true;
        }
    }
    if (!subscribedLabel) {
        qCritical() << "Collection card did not reflect an existing subscription";
        return false;
    }
    // “我喜欢的音乐”是账号维护的特殊歌单，不提供改名、删除和收藏入口。
    music.subscriptions.remove(playlistKey);
    music.subscriptionStates.remove(playlistKey);
    music.current["special"] = true;
    hud.draw(frame, 1920, 50);
    for (const auto &action : {"music:rename-playlist", "music:delete-playlist", "music:subscribe"}) {
        if (hasAction(hud.hits, action)) {
            qCritical() << "Liked playlist exposed a management action" << action;
            return false;
        }
    }
    // 歌手页仍保留歌曲/专辑切换，专辑页不再绘制歌曲控件。
    music.current = MusicData::item("artist", "7", "测试歌手", "测试歌手");
    hud.draw(frame, 1920, 50);
    if (!hasAction(hud.hits, "music:artist-tab:songs") || !hasAction(hud.hits, "music:artist-tab:albums")) {
        qCritical() << "Artist card lost its songs/albums switch";
        return false;
    }
    return true;
}

/** 歌曲详情里的同专辑曲目测试 */
bool checkAlbumTrackSelection(const QString &root, Glyphs &glyphs, const QJsonObject &content) {
    Host host(root, true);
    MusicLibrary music(&host, content);
    music.provider = hudTestProvider();
    music.api.provider = hudTestProvider();
    music.uid = "42";
    music.directory = std::make_shared<MusicDirectory>();
    music.directory->item = MusicData::item("playlist", "9", "目录");
    QJsonArray directorySongs;
    for (int index = 1; index <= 4; ++index) {
        directorySongs.append(song(index));
    }
    music.directory->songs = directorySongs;
    music.current = song(5);
    QJsonArray albumTracks;
    for (int index = 5; index <= 11; ++index) {
        albumTracks.append(song(index));
    }
    auto second = albumTracks.at(1).toObject();
    second["title"] = "海风经过的地方 Where the Sea Breeze Passes";
    second["artist"] = "测试歌手 / 合唱团";
    albumTracks.replace(1, second);
    music.tracks = albumTracks;
    HudSceneActions scene;
    scene.mode = [](QString) {};
    scene.pointer = [](QString, double, double, double) {};
    NativeHud hud(&host, &glyphs, &music, scene);
    hud.tab = "history";
    const QJsonObject frame{{"mode", "detail"}, {"detail", 1}};
    hud.dark = true;
    for (const double width : {1280., 1920., 2560.}) {
        hud.draw(frame, width, 50);
        const auto artistTarget = getHit(hud.hits, "music:artist:0");
        const auto albumTarget = getHit(hud.hits, "music:open-album");
        const auto queueTarget = getHit(hud.hits, "music:enqueue");
        if (artistTarget.isEmpty() || albumTarget.isEmpty() || artistTarget["width"] != albumTarget["width"] ||
            artistTarget["y"] != albumTarget["y"] ||
            artistTarget["x"].toDouble() + artistTarget["width"].toDouble() >= albumTarget["x"].toDouble() ||
            std::abs(artistTarget["width"].toDouble() * 2 + 8 - queueTarget["width"].toDouble()) > .01) {
            qCritical() << "Artist and album buttons do not share the last action slot equally";
            return false;
        }
    }
    hud.draw(frame, 1920, 50);
    if (!hasAction(hud.hits, "music:album-track:2") || hasAction(hud.hits, "music:track:2")) {
        qCritical() << "Album track rows do not use their own selection route";
        return false;
    }
    const auto captureRoot = qEnvironmentVariable("RHINE_HUD_CAPTURE_DIR");
    if (!captureRoot.isEmpty()) {
        QDir().mkpath(captureRoot);
        for (const bool dark : {true, false}) {
            hud.dark = dark;
            hud.draw(frame, 1920, 50);
            const auto bounds = hud.detailBounds(1920).toAlignedRect();
            QImage image(bounds.size(), QImage::Format_ARGB32_Premultiplied);
            image.fill(dark ? QColor("#0c1320") : QColor("#efede9"));
            QPainter painter(&image);
            painter.translate(-bounds.topLeft());
            glyphs.commands(painter, hud.commands, [&host](QString key) { return host.image(key); });
            painter.end();
            image.save(captureRoot + (dark ? "/album-tracks-dark.png" : "/album-tracks-light.png"));
        }
    }
    const auto row = getHit(hud.hits, "music:album-track:2");
    const auto lastRow = getHit(hud.hits, "music:album-track:4");
    if (row["height"].toDouble() < 44 || lastRow.isEmpty() ||
        lastRow["y"].toDouble() + lastRow["height"].toDouble() > 898) {
        qCritical() << "Album track row is too short or reaches the footer";
        return false;
    }
    hud.action("music:album-track:2");
    if (music.current["id"] != "7") {
        qCritical() << "Album track row selected the directory song at the same index";
        return false;
    }
    return true;
}

/** 200% 禁用画质选项，恢复默认也要清除被覆盖的 AA 请求。 */
bool checkSupersamplingSettings(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    const QList<QPair<const char *, QByteArray>> environment{
        {"RHINE_RENDER_SCALE", qgetenv("RHINE_RENDER_SCALE")},
        {"RHINE_SUPERSAMPLE", qgetenv("RHINE_SUPERSAMPLE")},
        {"RHINE_AA_MODE", qgetenv("RHINE_AA_MODE")},
        {"RHINE_FG", qgetenv("RHINE_FG")},
    };
    const auto restore = qScopeGuard([&environment] {
        for (const auto &[name, value] : environment) {
            if (value.isNull()) {
                qunsetenv(name);
            } else {
                qputenv(name, value);
            }
        }
    });
    qputenv("RHINE_RENDER_SCALE", "200");
    qputenv("RHINE_SUPERSAMPLE", "1");
#ifdef Q_OS_DARWIN
    qputenv("RHINE_AA_MODE", "metalfx");
#else
    qputenv("RHINE_AA_MODE", "fsr");
#endif
    qputenv("RHINE_FG", "on");

    const SettingsSchema::SettingsContext context;
    const auto *scale = SettingsSchema::find("render-scale");
    const auto *aa = SettingsSchema::find("aa-mode");
    const auto *fg = SettingsSchema::find("fg");
    if (!scale || !aa || !fg || SettingsSchema::read(*scale, context).integer != 200 ||
        SettingsSchema::enabled(*aa, context) || SettingsSchema::enabled(*fg, context)) {
        qCritical() << "200% must disable the AA and frame generation controls";
        return false;
    }

    // 旧配置带有 2× 因子时，恢复默认倍率后依然处于超采样。
    qputenv("RHINE_SUPERSAMPLE", "2");
    MusicLibrary music(&host, content);
    NativeHud hud(&host, &glyphs, &music, {});
    if (hud.archiveMaskStrength != 0) {
        qCritical() << "Right mask must start disabled without a saved preference";
        return false;
    }
    hud.archiveMaskStrength = 50;
    const bool wasOffline = host.offline;
    host.offline = false;
    const auto restoreOffline = qScopeGuard([&host, wasOffline] { host.offline = wasOffline; });
    hud.action("setting:theme:light");
    hud.action("setting:case-appearance:glass");
    const auto *themeSetting = SettingsSchema::find("theme");
    SettingsSchema::SettingsContext transparentThemeContext;
    transparentThemeContext.host = &host;
    if (host.preference("case-appearance") != "glass" || hud.themeMode != "dark" || !hud.dark ||
        host.preference("theme") != "dark" || !themeSetting ||
        SettingsSchema::enabled(*themeSetting, transparentThemeContext)) {
        qCritical() << "切换到透明主题后必须自动切到深色并锁死界面配色";
        return false;
    }
    hud.action("setting:theme:light");
    hud.action("theme");
    if (hud.themeMode != "dark" || !hud.dark || host.preference("theme") != "dark") {
        qCritical() << "透明主题锁死期间不得允许切换界面配色";
        return false;
    }
    host.setPreference("debug-mode", "on");
    hud.action("settings:restore-defaults");
    if (host.preference("case-appearance") != "classic" ||
        !SettingsSchema::enabled(*themeSetting, transparentThemeContext) || hud.themeMode != "system") {
        qCritical() << "恢复默认设置后必须切回莱茵主题并解锁界面配色";
        return false;
    }
    const bool debugModeDisabled = host.preference("debug-mode") == "off";
    if (hud.archiveMaskStrength != 0) {
        qCritical() << "Restoring defaults must disable the right mask";
        return false;
    }
    if (!debugModeDisabled) {
        qCritical() << "Restoring defaults must disable debug mode";
        return false;
    }
#if RHINE_SENTRY
    const auto *debugSetting = SettingsSchema::find("debug-mode");
    SettingsSchema::SettingsContext debugContext;
    debugContext.host = &host;
    const bool debugModeEnabled = debugSetting && SettingsSchema::enabled(*debugSetting, debugContext);
    if (!debugModeEnabled) {
        host.setPreference("debug-mode", "on");
        hud.action("debug-mode");
        if (host.preference("debug-mode") != "off") {
            qCritical() << "Enabled telemetry must force debug mode off";
            return false;
        }
    } else {
        host.setPreference("debug-mode", "off");
        hud.action("debug-mode");
        if (host.preference("debug-mode") != "on") {
            qCritical() << "Disabled telemetry must leave debug mode editable";
            return false;
        }
        host.setPreference("debug-mode", "off");
    }
#endif
    return qEnvironmentVariable("RHINE_RENDER_SCALE") == SettingsSchema::resolvedDefault(*scale, context) &&
           qgetenv("RHINE_AA_MODE") == "off";
}
}

namespace {
bool checkPlayButtonStyles(Glyphs &glyphs) {
    for (const bool boxed : {false, true}) {
        PlayerBar::State state;
        state.boxedPlayButton = boxed;
        const auto draw = [&glyphs, &state](double morph) {
            state.playMorph = morph;
            QJsonArray commands;
            PlayerBar::appendPlayButton(commands, state, {24, 24}, 46, {0, 0, 0, 1}, {1, 1, 1, 1});
            QImage image(48, 48, QImage::Format_ARGB32_Premultiplied);
            image.fill(Qt::transparent);
            QPainter painter(&image);
            glyphs.commands(painter, commands, [](QString) { return QImage(); });
            painter.end();
            return image;
        };
        const auto play = draw(0);
        const auto transition = draw(0.5);
        const auto pause = draw(1);
        if ((play.pixelColor(3, 3).alpha() == 255) != boxed || play == pause || transition == play ||
            transition == pause) {
            qCritical() << "Play button style, endpoints or in-between frame regressed" << boxed;
            return false;
        }
    }
    return true;
}

/** 验证同一展示组件在嵌入与浮窗组合下的交互边界，不复制绘制实现。 */
bool checkPlayerBar(Glyphs &glyphs) {
    PlayerBar::State state;
    state.title = "Control's Wishes / 很长的歌曲标题用于验证文本裁切边界";
    state.artist = "塞壬唱片-MSR";
    state.album = "孤星";
    state.hasTrack = true;
    state.canLike = true;
    state.musicVideo = true;
    state.likeKnown = true;
    state.seekable = true;
    state.durationMs = 195000;
    state.positionMs = 102000;
    for (const auto width : {1280.0, 1920.0, 2560.0}) {
        const QRectF row(0, 984, width, PlayerBar::RowHeight);
        const auto drawing = PlayerBar::render(state, row, false, glyphs);
        if (!drawing.seek || !drawing.volume || !drawing.inputBounds.contains(*drawing.seek) ||
            !row.contains(*drawing.volume) || !hasAction(drawing.hits, "player:lyrics") ||
            !hasAction(drawing.hits, "player:open") || !hasAction(drawing.hits, "player:mv")) {
            qCritical() << "Player bar lost seeking, volume, lyrics or queue";
            return false;
        }
        for (const auto &value : drawing.hits) {
            const auto hit = value.toObject();
            const QRectF bounds(hit["x"].toDouble(), hit["y"].toDouble(), hit["width"].toDouble(),
                                hit["height"].toDouble());
            if (!drawing.inputBounds.contains(bounds) || !hit["fixed"].toBool()) {
                qCritical() << "Player bar hit escaped its row";
                return false;
            }
        }
        const auto lyrics = getHit(drawing.hits, "player:lyrics");
        const auto mv = getHit(drawing.hits, "player:mv");
        if (mv["x"].toDouble() + mv["width"].toDouble() / 2 != row.right() - 435) {
            qCritical() << "MV action is missing or no longer centered beside the player controls"
                        << "row:" << row << "hit:" << mv << "expected center:" << row.right() - 435;
            return false;
        }
        const auto toggle = getHit(drawing.hits, "player:toggle");
        const QRectF toggleRect(toggle["x"].toDouble(), toggle["y"].toDouble(), toggle["width"].toDouble(),
                                toggle["height"].toDouble());
        if (drawing.seek->left() != row.left() || drawing.seek->width() != row.width() ||
            drawing.seek->top() >= row.top() || toggleRect.center() != row.center() ||
            lyrics["y"].toDouble() < drawing.seek->bottom()) {
            qCritical() << "Full-width boundary seek or centered player layout regressed";
            return false;
        }
    }
    // 新增操作不能压住歌曲入口，四种模式的命中中心与主播放键一致。
    for (const auto &mode : {QString("off"), QString("all"), QString("one"), QString("shuffle")}) {
        state.mode = mode;
        const auto drawing = PlayerBar::render(state, {0, 984, 1920, PlayerBar::RowHeight}, false, glyphs);
        for (const auto &action : {QString("music:like-current"), QString("player:mode")}) {
            const auto hit = getHit(drawing.hits, action);
            if (hit.isEmpty() || hit["y"].toDouble() + hit["height"].toDouble() / 2 != 1032) {
                qCritical() << "Player accessory lost its centered action";
                return false;
            }
        }
        int lyricsTargets = 0;
        for (const auto &value : drawing.hits) {
            lyricsTargets += value.toObject()["action"] == "player:lyrics" ? 1 : 0;
        }
        if (lyricsTargets != 2) {
            qCritical() << "Song and lyric button must share the lyrics action";
            return false;
        }
    }
    // 用实际字形绘制器确认进度竖线跨过交界线，而不是只检查命令坐标。
    const auto drawing = PlayerBar::render(state, {0, 984, 1920, PlayerBar::RowHeight}, false, glyphs);
    QImage image(1920, 1080, QImage::Format_ARGB32_Premultiplied);
    image.fill(Qt::transparent);
    QPainter painter(&image);
    glyphs.commands(painter, drawing.commands, [](QString) { return QImage(); });
    painter.end();
    const auto markerX = qRound(1920 * state.positionMs / state.durationMs);
    if (image.pixelColor(markerX, 981).alpha() == 0 || image.pixelColor(markerX, 989).alpha() == 0) {
        qCritical() << "Progress marker must remain visible above and below the boundary";
        return false;
    }
    state.hasTrack = false;
    state.canLike = false;
    state.seekable = false;
    state.applicationVolume = false;
    const auto empty = PlayerBar::render(state, {0, 0, 1920, PlayerBar::RowHeight}, true, glyphs);
    if (empty.seek || empty.volume || hasAction(empty.hits, "player:lyrics")) {
        qCritical() << "Unavailable player operations remained interactive";
        return false;
    }
    return true;
}

bool checkGlassPlayerBar(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    MusicLibrary music(&host, content);
    music.player.current = song(802);
    music.player.coverImage = QStringLiteral("glass-player-cover");
    music.player.state["seekable"] = true;
    music.player.state["duration"] = 180000;
    music.player.state["position"] = 15000;
    NativeHud hud(&host, &glyphs, &music, {});
    hud.reduced = true;
    const QJsonObject classic{{"mode", "archive"}};
    QJsonObject glass = classic;
    glass["glassCase"] = true;
    const auto hasPlayingTitle = [&](const QJsonArray &commands) {
        return std::any_of(commands.cbegin(), commands.cend(), [&](const QJsonValue &value) {
            const auto command = value.toArray();
            return command.at(0) == "text" && command.at(1) == music.player.current["title"];
        });
    };
    hud.draw(glass, 1920, 20.);
    if (!hud.glassPlayerSurface.commands.isEmpty() || !hasPlayingTitle(hud.commands) ||
        !hud.state()["glassPlayer"].toBool()) {
        return false;
    }

    hud.glassBackend = NativeHud::GlassBackend::Apple;
    hud.draw(glass, 1920, 21.);
    if (!hasPlayingTitle(hud.glassPlayerSurface.commands) || hasPlayingTitle(hud.commands) ||
        !hasAction(hud.hits, "player:seek-fraction:0")) {
        return false;
    }
    const auto seek = hud.playerSeekRect;
    const auto toggle = getHit(hud.hits, "player:toggle");
    const auto &panel = hud.glassPlayerSurface;
    const auto artwork = std::find_if(panel.commands.cbegin(), panel.commands.cend(), [](const auto &value) {
        return value.toArray().at(0) == "rounded-image";
    });
    if (panel.bounds.height() >= PlayerBar::RowHeight || panel.bounds.left() != 1080 - panel.bounds.bottom() ||
        panel.bounds.left() != 1920 - panel.bounds.right() ||
        artwork == panel.commands.cend()) {
        return false;
    }
    const auto cover = (*artwork).toArray();
    if (cover.at(4) != 54 || cover.at(5) != 54 ||
        !qFuzzyCompare(cover.at(6).toDouble() / cover.at(4).toDouble(),
                       panel.cornerRadius / panel.bounds.height())) {
        return false;
    }
    if (!seek || seek->center().x() != toggle["x"].toDouble() + toggle["width"].toDouble() / 2. ||
        seek->top() <= toggle["y"].toDouble() + toggle["height"].toDouble()) {
        return false;
    }
    const auto raster = [&]() {
        const auto &panel = hud.glassPlayerSurface;
        QImage pixels(panel.bounds.size().toSize(), QImage::Format_ARGB32_Premultiplied);
        pixels.fill(Qt::transparent);
        QPainter painter(&pixels);
        painter.translate(-panel.bounds.topLeft());
        const auto image = [](QString) {
            QImage cover(64, 64, QImage::Format_ARGB32_Premultiplied);
            cover.fill(QColor(24, 180, 210));
            return cover;
        };
        glyphs.commands(painter, panel.commands, image);
        painter.save();
        painter.setClipRect(panel.progressBounds);
        glyphs.commands(painter, panel.progressCommands, image);
        painter.restore();
        painter.end();
        return pixels;
    };
    const auto thin = raster();
    const auto staticCommands = panel.commands;
    const auto progressCommands = panel.progressCommands;
    music.player.state["position"] = 20000;
    hud.draw(glass, 1920, 21.01);
    if (panel.commands != staticCommands || panel.progressCommands == progressCommands ||
        panel.progressBounds.width() >= panel.bounds.width() / 2.) {
        return false;
    }
    music.player.state["position"] = 15000;
    hud.draw(glass, 1920, 21.02);
    const auto originalHits = hud.hits;
    if (!hud.setGlassSeekExpanded(true)) {
        return false;
    }
    hud.draw(glass, 1920, 21.1);
    const auto thick = raster();
    const auto localCenter = seek->center() - hud.glassPlayerSurface.bounds.topLeft();
    const auto sample = QPoint(qRound(localCenter.x()), qRound(localCenter.y() + 4.));
    const auto playedSample = QPoint(qRound(localCenter.x() - seek->width() / 2. + 12.),
                                     qRound(localCenter.y()));
    const auto coverCorner = QPoint(qRound(cover.at(2).toDouble() - panel.bounds.x()),
                                    int(std::ceil(cover.at(3).toDouble() - panel.bounds.y())));
    if (thin.pixelColor(sample).alpha() != 0 || thick.pixelColor(sample).alpha() == 0 ||
        thin.pixelColor(playedSample) != QColor(Qt::white) ||
        thick.pixelColor(playedSample) != QColor(Qt::white) ||
        thin.pixelColor(coverCorner).alpha() != 0 ||
        hud.playerSeekRect != seek || hud.hits != originalHits) {
        return false;
    }
    for (const auto &label : {QStringLiteral("0:15"), QStringLiteral("−2:45")}) {
        const auto time = std::find_if(panel.progressCommands.cbegin(), panel.progressCommands.cend(), [&](const auto &value) {
            const auto command = value.toArray();
            return command.at(0) == "text" && command.at(1) == label;
        });
        if (time == panel.progressCommands.cend()) {
            return false;
        }
        const auto command = (*time).toArray();
        const auto size = command.at(4).toDouble();
        const auto outline = glyphs.boundsAtSize(label, size, command.at(5).toString());
        const auto glyphBottom = command.at(3).toDouble() + outline["y"].toDouble() +
                                 outline["height"].toDouble();
        if (size < 15. || glyphBottom > seek->center().y() - 10.) {
            return false;
        }
    }
    hud.setGlassSeekExpanded(false);
    hud.draw(glass, 1920, 21.2);
    if (raster() != thin) {
        return false;
    }
    hud.draw(classic, 1920, 22.);
    if (!hud.glassPlayerSurface.commands.isEmpty() || !hasPlayingTitle(hud.commands) ||
        hud.state()["glassPlayer"].toBool()) {
        return false;
    }

    hud.draw(glass, 500, 23.);
    return hud.glassPlayerSurface.commands.isEmpty() && !hud.state()["glassPlayer"].toBool();
}

bool checkQueueFeedbackMaterials(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    MusicLibrary music(&host, content);
    NativeHud hud(&host, &glyphs, &music, {});
    hud.reduced = true;
    music.player.state = {{"duration", 180000}, {"seekable", true}};
    QJsonObject frame{{"mode", "archive"}, {"glassCase", true}};
    const QString label = "已设为下一首";
    for (const bool dark : {false, true}) {
        hud.dark = dark;
        frame["background"] = dark ? QJsonArray{.006, .012, .027} : QJsonArray{.76, .82, .92};
        hud.glassBackend = NativeHud::GlassBackend::Apple;
        hud.showQueueFeedback(true, true);
        hud.draw(frame, 1920, 10.);
        const auto native = hud.glassQueueFeedbackSurface;
        if (native.bounds.isEmpty() || native.cornerRadius <= 0. || !hasHudText(native.commands, label) ||
            hasHudText(hud, label) || !hud.playerSeekRect ||
            native.bounds.bottom() + 8. >= hud.playerSeekRect->top()) {
            return false;
        }

        hud.glassBackend = NativeHud::GlassBackend::Frosted;
        hud.draw(frame, 1920, 11.);
        QList<QJsonArray> panels;
        for (const auto &value : hud.commands) {
            const auto command = value.toArray();
            if (command.at(0) == "frosted-panel") {
                panels.append(command);
            }
        }
        if (panels.size() != 2 || !hud.glassQueueFeedbackSurface.bounds.isEmpty() ||
            !hasHudText(hud, label)) {
            return false;
        }
        const auto &frosted = panels.back();
        const QRectF bounds(frosted.at(2).toDouble(), frosted.at(3).toDouble(), frosted.at(4).toDouble(),
                            frosted.at(5).toDouble());
        if (bounds != native.bounds || frosted.at(1) != panels.front().at(1) ||
            frosted.at(1).toArray().at(3).toDouble() >= 1.) {
            return false;
        }
    }
    hud.glassBackend = NativeHud::GlassBackend::Apple;
    frame["glassCase"] = false;
    hud.draw(frame, 1920, 12.);
    return hud.glassQueueFeedbackSurface.bounds.isEmpty() && hasHudText(hud, label);
}

bool checkGlassPageMotion(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    MusicLibrary music(&host, content);
    music.current = song(802);
    music.player.current = music.current;
    NativeHud hud(&host, &glyphs, &music, {});
    hud.glassBackend = NativeHud::GlassBackend::Apple;
    const QJsonObject archive{{"mode", "archive"}, {"glassCase", true}};
    hud.draw(archive, 1920, 10.);
    if (hud.state()["glassPage"].toBool()) {
        return false;
    }

    for (const QString &page : {QStringLiteral("search"), QStringLiteral("settings"), QStringLiteral("player")}) {
        hud.openModal(page);
        const double start = hud.lastTime;
        for (const auto elapsed : {0., .05, .4}) {
            hud.draw(archive, 1920, start + elapsed);
            const auto bounds = hud.modalBounds(1920).translated(0, hud.modalOffset());
            if (hud.glassPageSurface.bounds != bounds || hud.glassPageSurface.cornerRadius != 0. ||
                hud.glassPageSurface.commands.isEmpty() || hud.glassPageSurface.opacity != hud.motion.opacity) {
                return false;
            }
            const auto hasLegacyBackground = [&](const QJsonValue &value) {
                const auto cmd = value.toArray();
                return cmd[0] == "fill" && cmd[4] == bounds.width() && cmd[5] == bounds.height();
            };
            if (std::any_of(hud.commands.cbegin(), hud.commands.cend(), hasLegacyBackground) ||
                std::any_of(hud.glassPageSurface.commands.cbegin(), hud.glassPageSurface.commands.cend(),
                            hasLegacyBackground)) {
                return false;
            }
        }
        hud.closeModal();
        hud.draw(archive, 1920, start + .45);
        if (!hud.state()["glassPage"].toBool()) {
            return false;
        }
        hud.draw(archive, 1920, start + .8);
        if (hud.state()["glassPage"].toBool()) {
            return false;
        }
    }

    auto detail = archive;
    detail["mode"] = "detail";
    detail["detail"] = 1.;
    detail["songDetailOpacity"] = .25;
    hud.draw(detail, 1920, 15.);
    const QString discMarker = "DRAG TO INSPECT";
    if (hud.glassPageSurface.bounds != hud.detailBounds(1920) || hud.glassPageSurface.opacity != .25 ||
        hudTextOpacity(hud.commands, discMarker) != .25) {
        return false;
    }
    detail["songDetailOpacity"] = 1.;
    hud.draw(detail, 1920, 15.1);
    auto returning = archive;
    returning["songDetailOpacity"] = .65;
    hud.draw(returning, 1920, 15.2);
    if (hud.glassPageSurface.opacity != .65 || hudTextOpacity(hud.commands, discMarker) != .65 ||
        hasAction(hud.hits, "viewer")) {
        return false;
    }
    returning["songDetailOpacity"] = 0.;
    hud.draw(returning, 1920, 15.4);
    if (hud.state()["glassPage"].toBool() || hasHudText(hud, discMarker)) {
        return false;
    }
    hud.draw(detail, 1920, 15.6);
    hud.lyricsMode = true;
    hud.draw(detail, 1920, 16.);
    hud.draw(detail, 1920, 16.12);
    const double lyricsOpacity = hudTextOpacity(hud.commands, "关闭");
    if (lyricsOpacity <= 0. || lyricsOpacity >= 1. ||
        std::abs(hud.glassPageSurface.opacity + lyricsOpacity - 1.) > 1e-6) {
        return false;
    }
    hud.draw(detail, 1920, 16.3);
    if (hud.state()["glassPage"].toBool() || hudTextOpacity(hud.commands, "关闭") != 1.) {
        return false;
    }
    hud.lyricsMode = false;
    music.current = MusicData::item("playlist", "glass-background", "玻璃歌单");
    hud.openModal("detail-sort");
    hud.draw(detail, 1920, 16.4);
    const auto detailBounds = hud.detailBounds(1920);
    if (!std::any_of(hud.commands.cbegin(), hud.commands.cend(), [&](const auto &value) {
            const auto cmd = value.toArray();
            return cmd.at(0) == "fill" && cmd.at(2) == detailBounds.x() && cmd.at(3) == detailBounds.y() &&
                   cmd.at(4) == detailBounds.width() && cmd.at(5) == detailBounds.height();
        })) {
        return false;
    }
    hud.reduced = true;
    hud.openModal("search");
    hud.draw(archive, 1920, 17.);
    if (!hud.state()["glassPage"].toBool() || hud.glassPlayerSurface.commands.isEmpty()) {
        return false;
    }

    const auto noGlass = [&] {
        const auto state = hud.state();
        return hud.glassPageSurface.commands.isEmpty() && hud.glassPlayerSurface.commands.isEmpty() &&
               !state["glassPage"].toBool() && state["glassInsetColor"].toString().isEmpty();
    };
    hud.draw(archive, 500, 18.);
    const auto opaquePage = [](const QJsonValue &value) {
        const auto cmd = value.toArray();
        return cmd[0] == "fill" && cmd[2] == 0 && cmd[3] == 0 && cmd[4] == 393 &&
               cmd[1].toArray()[3] == 1.;
    };
    if (!noGlass() || !hud.state()["compactInputVisible"].toBool() ||
        !std::any_of(hud.commands.cbegin(), hud.commands.cend(), opaquePage)) {
        return false;
    }

    hud.draw(archive, 1080, 19.);
    if (!noGlass()) {
        return false;
    }
    hud.draw(archive, 1920, 20.);
    if (!hud.state()["glassPage"].toBool() || hud.state()["glassInsetColor"].toString().isEmpty() ||
        hud.glassPlayerSurface.commands.isEmpty()) {
        return false;
    }
    hud.glassBackend = NativeHud::GlassBackend::None;
    hud.draw(archive, 1920, 21.);
    return noGlass() && hud.state()["glassPlayer"].toBool();
}

bool checkGlassInsetColors(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    MusicLibrary music(&host, content);
    music.provider = music.api.provider = QStringLiteral("netease");
    NativeHud hud(&host, &glyphs, &music, {});
    hud.dark = true;
    hud.reduced = true;
    hud.glassBackend = NativeHud::GlassBackend::Apple;
    const QJsonObject classic{{"mode", "archive"}};
    auto glass = classic;
    glass["glassCase"] = true;
    glass["background"] = QJsonArray{.006, .012, .027};

    hud.draw(glass, 1920, 20.);
    hud.openModal("discover");
    music.discover->items = {
        MusicData::item("playlist", "first", "Featured playlist"),
        MusicData::item("playlist", "second", "Next discovery"),
    };
    hud.draw(glass, 1920, 21.);
    const auto inset = QColor(hud.state()["glassInsetColor"].toString());
    const auto sameColor = [&](const QJsonArray &rgba) {
        return rgba.size() == 4 &&
               QColor::fromRgbF(rgba[0].toDouble(), rgba[1].toDouble(), rgba[2].toDouble()).name() == inset.name();
    };
    const auto commands = hud.glassPageSurface.commands;
    for (int index : {0, 1}) {
        const auto bounds = DiscoverMusicCard::entryBounds(hud.modalBounds(1920), index);
        const auto paint = std::find_if(commands.cbegin(), commands.cend(), [&](const QJsonValue &value) {
            const auto cmd = value.toArray();
            return cmd[0] == "fill" && cmd[2] == bounds.x() && cmd[3] == bounds.y() &&
                   cmd[4] == bounds.width() && cmd[5] == bounds.height();
        });
        if (paint == commands.cend() || !sameColor((*paint).toArray()[1].toArray()) ||
            (*paint).toArray()[1].toArray()[3].toDouble() >= 1.) {
            return false;
        }
    }

    hud.openModal("search");
    hud.draw(glass, 1920, 22.);
    const auto glassSearch = hud.glassPageSurface.commands;
    const auto hasInset = [&](const QJsonValue &value) {
        const auto cmd = value.toArray();
        return cmd[0] == "fill" && sameColor(cmd[1].toArray()) && cmd[1].toArray()[3] == 1.;
    };
    hud.draw(classic, 1920, 23.);
    return inset.isValid() && inset.blue() > inset.green() && inset.green() > inset.red() &&
           std::any_of(glassSearch.cbegin(), glassSearch.cend(), hasInset) &&
           hud.state()["glassInsetColor"].toString().isEmpty() &&
           std::none_of(hud.commands.cbegin(), hud.commands.cend(), hasInset);
}

bool checkFrostedHud(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    MusicLibrary music(&host, content);
    music.current = song(802);
    music.player.current = music.current;
    NativeHud hud(&host, &glyphs, &music, {});
    hud.reduced = true;
    hud.glassBackend = NativeHud::GlassBackend::Frosted;
    QJsonObject frame{{"mode", "detail"}, {"detail", 1}, {"glassCase", true}};
    const auto panels = [&] {
        QVector<QJsonArray> result;
        for (const auto &value : hud.commands) {
            const auto command = value.toArray();
            if (command.at(0) == "frosted-panel") {
                result.append(command);
            }
        }
        return result;
    };

    for (const bool dark : {false, true}) {
        hud.dark = dark;
        frame["background"] = dark ? QJsonArray{.006, .012, .027} : QJsonArray{.76, .82, .92};
        hud.draw(frame, 1920, 20.);
        const auto surfaces = panels();
        const auto state = hud.state();
        if (surfaces.size() != 2 || !state["glassPage"].toBool() || state["nativeGlassPage"].toBool() ||
            !hud.glassPageSurface.commands.isEmpty() || !hud.glassPlayerSurface.commands.isEmpty()) {
            return false;
        }
        const auto &detail = surfaces.front();
        const auto &player = surfaces.back();
        const auto detailBounds = hud.detailBounds(1920);
        if (detail.at(2) != detailBounds.x() || detail.at(3) != detailBounds.y() ||
            detail.at(4) != detailBounds.width() || detail.at(5) != detailBounds.height() ||
            detail.at(6) != 0. || player.at(6).toDouble() <= 0.) {
            return false;
        }
        const QRectF bounds(player.at(2).toDouble(), player.at(3).toDouble(), player.at(4).toDouble(),
                            player.at(5).toDouble());
        QImage pixels(bounds.size().toSize(), QImage::Format_ARGB32_Premultiplied);
        pixels.fill(Qt::black);
        QPainter painter(&pixels);
        painter.fillRect(0, 0, pixels.width() / 2, pixels.height(), Qt::white);
        painter.translate(-bounds.topLeft());
        glyphs.commands(painter, QJsonArray{player}, [](QString) { return QImage(); });
        painter.end();

        const int middle = pixels.height() / 2;
        const auto overWhite = qGray(pixels.pixel(pixels.width() / 4, middle));
        const auto overBlack = qGray(pixels.pixel(pixels.width() * 3 / 4, middle));
        if (overWhite - overBlack < 25 || overWhite - overBlack > 70 ||
            pixels.pixelColor(0, 0) != QColor(Qt::white) ||
            (dark && overWhite > 112) || (!dark && overBlack < 160)) {
            return false;
        }
    }

    hud.lyricsMode = true;
    hud.draw(frame, 1920, 21.);
    if (panels().size() != 1 || hud.state()["glassPage"].toBool()) {
        return false;
    }

    hud.lyricsMode = false;
    hud.openModal("search");
    frame["mode"] = "archive";
    hud.draw(frame, 1920, 22.);
    if (panels().size() != 2 || hud.state()["glassInsetColor"].toString().isEmpty()) {
        return false;
    }
    hud.draw(frame, 500, 23.);
    if (!panels().isEmpty() || hud.state()["glassPage"].toBool() ||
        !hud.state()["compactInputVisible"].toBool()) {
        return false;
    }
    frame["glassCase"] = false;
    hud.draw(frame, 1920, 24.);
    return panels().isEmpty() && hud.state()["glassInsetColor"].toString().isEmpty();
}

bool checkDetailIdReveal(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    MusicLibrary music(&host, content);
    music.current = song(0);
    NativeHud hud(&host, &glyphs, &music, {});
    const QJsonObject detail{{"mode", "detail"}, {"detail", 1}};
    const auto labelAt = [&](double time) -> QString {
        hud.draw(detail, 1920, time);
        for (const auto &value : hud.commands) {
            const auto cmd = value.toArray();
            if (cmd[0] == "text" && cmd[2] == 60 && cmd[3] == 845) {
                return cmd[1].toString();
            }
        }
        return {};
    };
    music.current["id"] = "0xabcdef012345";
    const auto first = labelAt(10.);
    const auto partial = labelAt(10.15);
    if (first.size() != 10 || first == partial || !partial.startsWith("0X") ||
        partial == "0XABCDEF01" || labelAt(12.) != "0XABCDEF01" || hud.animating(12.)) {
        return false;
    }
    hud.reduced = true;
    music.current["id"] = QStringLiteral("abcde0123🎵-song");
    return labelAt(13.) == QStringLiteral("abcde0123🎵") &&
           music.current["id"] == QStringLiteral("abcde0123🎵-song");
}

bool checkCoverControls(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    MusicLibrary music(&host, content);
    music.current = MusicData::item("song", "cover-test-id", "Cover test");
    NativeHud hud(&host, &glyphs, &music, {});
    for (double width : {1920., 500.}) {
        for (const auto &surface : {QStringLiteral("clear"), QStringLiteral("frosted")}) {
            hud.draw({{"mode", "detail"}, {"viewer", true}, {"viewerState", QJsonObject{{"surface", surface}}}},
                     width, 30.);
            QStringList choices;
            for (const auto &hit : hud.hits) {
                const auto item = hit.toObject();
                if (item["label"].toString().endsWith(QStringLiteral("，已选中"))) {
                    choices.append(item["action"].toString());
                }
            }
            if (choices != QStringList{"viewer:" + surface} ||
                !hasAction(hud.hits, "viewer:clear") || !hasAction(hud.hits, "viewer:frosted")) {
                return false;
            }
            for (const auto &value : hud.commands) {
                const auto cmd = value.toArray();
                if (cmd[0] == "text" && cmd[1] == music.current["id"]) {
                    return false;
                }
            }
        }
    }
    return true;
}

bool checkTitleMarquees(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    const auto longTitle = QStringLiteral("很长的唱片标题 ").repeated(12);
    PlayerBar::State state;
    state.album = longTitle;
    const QRectF row(0, 984, 1920, PlayerBar::RowHeight);
    state.albumScrollTime = .5;
    const auto waiting = PlayerBar::render(state, row, false, glyphs);
    state.albumScrollTime = 1.5;
    const auto moving = PlayerBar::render(state, row, false, glyphs);
    state.albumScrollTime = 1000.;
    const auto settled = PlayerBar::render(state, row, false, glyphs);
    state.albumScrollTime += 1.;
    const auto later = PlayerBar::render(state, row, false, glyphs);
    if (!waiting.albumScrolling || !moving.albumScrolling || waiting.commands == moving.commands ||
        settled.albumScrolling || later.albumScrolling || settled.commands != later.commands) {
        qCritical() << "Player album title did not stop marqueeing after one pass";
        return false;
    }

    MusicLibrary music(&host, content);
    music.setDesktopArchiveEnabled(true);
    const auto track = song(0);
    if (!music.openArchiveSnapshot(longTitle, {track}, track, false)) {
        return false;
    }
    HudSceneActions scene;
    scene.mode = [](QString) {};
    NativeHud hud(&host, &glyphs, &music, scene);
    const QJsonObject frame{{"mode", "archive"}};
    hud.draw(frame, 1920, 10.);
    if (!hud.marqueeActive()) {
        qCritical() << "Archive marquee slept before its initial delay elapsed";
        return false;
    }
    hud.draw(frame, 1920, 1000.);
    if (hud.marqueeActive() || hud.animating(1000.)) {
        qCritical() << "Archive marquee kept a settled HUD awake";
        return false;
    }
    if (!music.openArchiveSnapshot(QStringLiteral("下一张 ") + longTitle, {track}, track, false)) {
        return false;
    }
    hud.draw(frame, 1920, 1001.);
    return hud.marqueeActive();
}

/** 独立 Qt 在减少动效时也应在手势尚未释放的情况下跟随横拖切列。 */
bool checkSceneArchiveDrag(const QString &root) {
    NativeScene scene(root);
    scene.resize(1920, 1080);
    scene.diagnostics(true);
    if (!scene.review("archive")) {
        return false;
    }
    scene.setMode("archive");
    scene.reduced(true);
    const auto before = scene.sample(2.12).value("stats").toObject();
    const auto left = before.value("topLeft").toArray();
    const auto right = before.value("topRight").toArray();
    if (left.size() != 2 || right.size() != 2 || !before.value("selectedCell").isObject()) {
        return false;
    }
    // 按画面里卡片的横轴拖一张卡的宽度，隔离纵向轨道的位移。
    const QPointF delta(right.at(0).toDouble() - left.at(0).toDouble(),
                        right.at(1).toDouble() - left.at(1).toDouble());
    scene.pointer("pointerdown", 960, 540);
    scene.pointer("pointermove", 960 + delta.x() * 1.2, 540 + delta.y() * 1.2);
    const auto during = scene.sample(2.14).value("stats").toObject();
    return during.value("holdingArchive").toBool() &&
           during.value("selectedCell").toObject().value("lane") !=
               before.value("selectedCell").toObject().value("lane");
}

SceneMath::Matrix matrixAt(const QByteArray &bytes, qsizetype index) {
    std::array<float, 16> values;
    std::memcpy(values.data(), bytes.constData() + index * 64, 64);
    SceneMath::Matrix matrix;
    std::copy(values.begin(), values.end(), matrix.values.begin());
    return matrix;
}

SceneMath::Matrix matrixFromJson(const QJsonArray &values) {
    SceneMath::Matrix matrix;
    for (int i = 0; i < 16 && i < values.size(); ++i) {
        matrix.values[i] = values.at(i).toDouble();
    }
    return matrix;
}

bool checkGlassArchiveScene(const QString &root) {
    QFile model(root + "/glass/archive-cassette.json");
    if (!model.open(QIODevice::ReadOnly)) {
        return false;
    }
    const auto meshes = QJsonDocument::fromJson(model.readAll()).object()["meshes"].toArray();
    const auto topOf = [&meshes](const QString &name) {
        for (const auto &mesh : meshes) {
            const auto part = mesh.toObject();
            if (part["name"] == name) {
                return part["maximum"].toArray().at(1).toDouble();
            }
        }
        return 0.;
    };
    // 俯瞰长焦下，两层只有 0.0002 的间距时会出现深度冲突。为封条保留模型空间余量。
    const double spineTop = topOf("Glass_Spine");
    const double shellTop = topOf("Glass_Glass");
    const double rackTop = topOf("Glass_RackGlass");
    if (shellTop <= 0. || rackTop <= 0. || spineTop - std::max(shellTop, rackTop) < 0.004) {
        qCritical() << "透明盒顶部封条必须高于玻璃顶面" << spineTop << shellTop << rackTop;
        return false;
    }
    NativeScene scene(root);
    constexpr int width = 1280;
    constexpr int height = 720;
    scene.resize(width, height);
    scene.theme(true);
    scene.setGlassCase(true);
    scene.setMode("archive");
    QJsonArray tracks;
    for (int i = 1; i <= 32; ++i) {
        tracks.append(song(i));
    }
    QJsonArray columns;
    for (int i = 0; i < 8; ++i) {
        columns.append(QJsonObject{{"position", i}, {"key", QString::number(i)},
                                   {"title", QString("Archive %1").arg(i)}, {"songs", tracks}});
    }
    scene.setArchiveColumns(columns, 3, 12);
    QJsonObject frame;
    for (int tick = 1; tick <= 180; ++tick) {
        frame = scene.sample(tick / 60.);
    }
    int glassId = -1;
    for (const auto &entry : frame["draws"].toArray()) {
        const auto draw = entry.toObject();
        if (draw["name"] == "Glass_RackGlass") {
            glassId = draw["id"].toInt();
            break;
        }
    }
    if (glassId < 0) {
        return false;
    }
    const auto viewProjection =
        matrixFromJson(frame["projection"].toArray()) * matrixFromJson(frame["view"].toArray());
    const auto selected = frame["stats"].toObject()["selectedCell"].toObject();
    const int selectedLane = selected["lane"].toInt();
    const int selectedRow = selected["row"].toInt();
    const auto rack = scene.drawBuffers.value(glassId);
    QPointF hoverPoint;
    quint32 hoverId = 0;
    int tested = 0;
    for (qsizetype i = 0; i < rack.ids.size(); ++i) {
        const auto id = rack.ids.at(i);
        const int lane = qint16(id >> 16);
        const int row = qint16(id);
        // 只采样前景架仍露出的盒脊，避开抽出的唱片以及遮挡的后排。
        if (lane != selectedLane || row < selectedRow + 2 || row > selectedRow + 8) {
            continue;
        }
        const auto local = SceneMath::Vector{-2.501, 3.25, 0.017};
        const auto clip = viewProjection.point(matrixAt(rack.matrices, i).point(local));
        if (std::abs(clip.x) >= 0.96 || std::abs(clip.y) >= 0.96) {
            continue;
        }
        const QPointF point((clip.x + 1) * width / 2., (1 - clip.y) * height / 2.);
        const auto hit = scene.pick(point.x(), point.y());
        if (!hit || hit->lane != lane || hit->row != row) {
            qCritical() << "透明主题盒脊命中错位" << lane << row;
            return false;
        }
        hoverPoint = point;
        hoverId = id;
        ++tested;
    }
    if (tested < 2) {
        return false;
    }
    scene.pointer("pointermove", hoverPoint.x(), hoverPoint.y());
    scene.sample(3.05);
    const auto spines = scene.drawBuffers.value(ArchiveSpineDrawId);
    const auto hovered = spines.ids.indexOf(hoverId);
    float glow = 0.f;
    if (hovered >= 0 && (hovered + 1) * qsizetype(sizeof(glow)) <= spines.themes.size()) {
        std::memcpy(&glow, spines.themes.constData() + hovered * sizeof(glow), sizeof(glow));
    }
    if (glow <= 0.f) {
        qCritical() << "鼠标指向的盒脊未亮起" << hoverId;
        return false;
    }

    scene.setArchiveGesture(true);
    for (int tick = 184; tick <= 540; ++tick) {
        frame = scene.sample(tick / 60.);
        if (frame["archiveOverview"].toDouble() < 0.99) {
            continue;
        }
        const auto glass = scene.drawBuffers.value(glassId);
        const bool ordered = std::is_sorted(glass.ids.cbegin(), glass.ids.cend(), [](quint32 left, quint32 right) {
            const auto leftLane = qint16(left >> 16);
            const auto rightLane = qint16(right >> 16);
            if (leftLane != rightLane) {
                return leftLane > rightLane;
            }
            return qint16(left) < qint16(right);
        });
        if (glass.ids.size() < 2 || !ordered) {
            qCritical() << "俯瞰呼吸期间玻璃混合顺序必须保持由远到近" << tick;
            return false;
        }
    }
    if (frame["archiveOverview"].toDouble() < 0.99) {
        return false;
    }
    const auto glass = scene.drawBuffers.value(glassId);
    const auto solid = scene.drawBuffers.value(10);
    for (qsizetype i = 0; i < glass.ids.size(); ++i) {
        const auto solidIndex = solid.ids.indexOf(glass.ids.at(i));
        if (solidIndex < 0 || glass.matrices.mid(i * 64, 64) != solid.matrices.mid(solidIndex * 64, 64) ||
            glass.themes.mid(i * 4, 4) != solid.themes.mid(solidIndex * 4, 4)) {
            qCritical() << "复用的玻璃实例缓冲没有保留同一架位的矩阵与主题数据";
            return false;
        }
    }
    return true;
}

bool checkDesktopArchiveScene(const QString &root) {
    NativeScene scene(root);
    scene.resize(1920, 1080);
    scene.setMode("archive");
    scene.reduced(true);
    QJsonArray tracks;
    for (int i = 0; i < 18; ++i) {
        tracks.append(song(i + 1));
    }
    QJsonArray columns{
        QJsonObject{{"position", 0},
                    {"key", "rack-a"},
                    {"title", "好き"},
                    {"songs", tracks},
                    {"selected", 9},
                    {"playing", true}},
        QJsonObject{
            {"position", 1}, {"key", "rack-b"}, {"title", "孤星"}, {"songs", tracks}, {"selected", 9}},
    };
    scene.setArchiveColumns(columns, 0, 9);
    auto frame = scene.sample(1);
    const auto spines = frame.value("archiveSpines").toArray();
    const auto data = scene.drawBuffers.value(ArchiveSpineDrawId);
    if (spines.size() < 2 || data.ids.size() != spines.size() ||
        data.matrices.size() != spines.size() * 64 || !frame["archiveHudLabels"].toArray().isEmpty()) {
        return false;
    }
    scene.setArchiveGesture(true);
    frame = scene.sample(1.025);
    const auto labels = frame["archiveHudLabels"].toArray();
    const auto surfaces = scene.drawBuffers.value(ArchiveHudDrawId);
    const auto rackInstances = scene.drawBuffers.value(ArchiveSpineDrawId);
    if (labels.size() <= 2 || surfaces.matrices.size() != labels.size() * 64 ||
        surfaces.ids.size() != labels.size()) {
        return false;
    }
    for (int i = 0; i < labels.size(); ++i) {
        const auto label = labels.at(i).toObject();
        const int rack = rackInstances.ids.indexOf((surfaces.ids.at(i) << 16) | 12);
        if (rack < 0 || label.contains("x") || label.contains("y") ||
            label["selected"].toBool() != (surfaces.ids.at(i) == 2u) ||
            (label["key"] == "rack-a") != (surfaces.ids.at(i) % 2u == 0u)) {
            return false;
        }
        const auto local = matrixAt(rackInstances.matrices, rack).inverse() * matrixAt(surfaces.matrices, i);
        if (local.direction({0, 0, 1}).dot({0, 1, 0}) < .999 || local.point({}).y < 3.7) {
            qCritical() << "Playlist HUD lost its parent top-plane transform";
            return false;
        }
    }
    scene.resize(1152, 900);
    frame = scene.sample(1.03, false);
    if (scene.drawBuffers.value(ArchiveHudDrawId).matrices != surfaces.matrices) {
        qCritical() << "Resizing the viewport moved a playlist label in world space";
        return false;
    }
    scene.setArchiveGesture(true, -1);
    frame = scene.sample(1.05);
    const auto preview = frame["archiveHudLabels"].toArray();
    const bool highlighted = std::any_of(preview.cbegin(), preview.cend(), [](const auto &value) {
        const auto label = value.toObject();
        return label["selected"].toBool() && label["key"] == "rack-b" && !label["playing"].toBool();
    });
    if (!highlighted || frame["archiveOverview"].toDouble() < .9) {
        return false;
    }
    scene.setArchiveOverviewPositions(QSet<int>{1});
    const auto single = scene.sample(1.065)["archiveHudLabels"].toArray();
    if (single.size() < 2 || !std::all_of(single.cbegin(), single.cend(), [](const auto &entry) {
            return entry.toObject()["position"].toInt(-1) == 1;
        })) {
        qCritical() << "Filtered archive should show only its matching rack";
        return false;
    }
    // Three widely separated source rows must occupy adjacent slots, retaining the source IDs on their tags.
    NativeScene compact(root);
    compact.resize(1920, 1080);
    compact.setMode("archive");
    compact.reduced(true);
    QJsonArray sparse;
    for (int position : {0, 4, 8, 12}) {
        sparse.append(QJsonObject{{"position", position}, {"key", QString::number(position)}, {"songs", tracks}});
    }
    compact.setArchiveColumns(sparse, 4, 0);
    compact.setArchiveOverviewPositions(QSet<int>{0, 8, 12}, 1);
    compact.setArchiveGesture(true);
    const auto packed = compact.sample(1.1)["archiveHudLabels"].toArray();
    const auto tags = compact.drawBuffers.value(ArchiveHudDrawId);
    const auto spinesBySlot = compact.drawBuffers.value(ArchiveSpineDrawId);
    double lastHeight = 0.;
    for (int i = -1; i <= 1; ++i) {
        const int slot = (2 - 4) + i;
        const int tag = tags.ids.indexOf(quint32(slot));
        const int spine = spinesBySlot.ids.indexOf((quint32(quint16(slot)) << 16) | 13u);
        const int expectedSource = i == -1 ? 12 : (i == 0 ? 8 : 0);
        if (tag < 0 || spine < 0 || packed.at(tag).toObject()["position"].toInt(-1) != expectedSource) {
            qCritical() << "Filtered racks left an empty slot or lost their source ID" << slot;
            return false;
        }
        const double height = matrixAt(spinesBySlot.matrices, spine).point({}).y;
        if (i > -1 && height <= lastHeight) {
            qCritical() << "Upper rack did not expose its spine above the preceding rack" << slot << lastHeight << height;
            return false;
        }
        lastHeight = height;
    }
    scene.setArchiveOverviewPositions(QSet<int>{});
    const auto empty = scene.sample(1.075);
    if (!empty["archiveHudLabels"].toArray().isEmpty() || !empty["archiveSpines"].toArray().isEmpty() ||
        !empty["archiveIndexItems"].toArray().isEmpty()) {
        qCritical() << "Empty filter retained a rack or index";
        return false;
    }
    scene.setArchiveOverviewPositions(std::nullopt);
    scene.setArchiveGesture(false);
    columns.append(QJsonObject{{"position", 4}, {"key", "archive:search"}, {"title", "Search"},
                               {"songs", tracks}, {"selected", 9}});
    scene.setArchiveColumns(columns, 4, 9);
    frame = scene.sample(1.1);
    if (!frame["archiveHudLabels"].toArray().isEmpty() ||
        frame["stats"].toObject()["selectedCell"].toObject()["lane"].toInt() != -2) {
        return false;
    }
    // One more column continues to the next copy of rack-a instead of rewinding across the gap.
    scene.setArchiveCommitOffset(-1, 0);
    scene.setArchiveColumns(columns, 0, 9);
    frame = scene.sample(1.15);
    const auto wrapped = frame["stats"].toObject()["selectedCell"].toObject();
    if (wrapped["lane"].toInt() != -3) {
        return false;
    }
    // Multiple vertical turns retain the logical song, and the local scene origin is recentred.
    constexpr int turns = 140;
    scene.setArchiveCommitOffset(0, int(tracks.size()) * turns);
    scene.setArchiveColumns(columns, 0, 9);
    frame = scene.sample(1.2);
    const auto stats = frame["stats"].toObject();
    if (stats["selectedCell"].toObject()["row"].toInt() != wrapped["row"].toInt() + tracks.size() * turns ||
        stats["coordinateOrigin"].toObject()["row"].toInt() <= 0 ||
        frame["archiveSpines"].toArray().isEmpty()) {
        return false;
    }
    // 入场动画收敛后，激活歌单的 3D 文字中心应落在可见舞台正中（1920x984 的中心 960, 492）。
    scene.resize(1920, 1080);
    scene.setArchiveGesture(true);
    for (int i = 1; i <= 12; ++i) {
        frame = scene.sample(1.2 + i * 0.05);
    }
    const auto screenMatrix =
        matrixFromJson(frame["projection"].toArray()) * matrixFromJson(frame["view"].toArray());
    const auto settledLabels = frame["archiveHudLabels"].toArray();
    const auto settledSurfaces = scene.drawBuffers.value(ArchiveHudDrawId);
    const auto settledSpines = scene.drawBuffers.value(ArchiveSpineDrawId);
    constexpr double hudWidth = 2.9 * (2048. / 192.);
    constexpr double anchorU = (5.8 - hudWidth / 2.) / hudWidth;
    bool centeredSelected = false;
    bool liftedDiscOnLeft = false;
    const auto draws = frame["draws"].toArray();
    const bool hudOnTop = std::any_of(draws.cbegin(), draws.cend(), [](const QJsonValue &value) {
        const auto draw = value.toObject();
        return draw["id"].toInt() == ArchiveHudDrawId && !draw["depthTest"].toBool(true) &&
               draw["order"].toInt() >= 100;
    });
    for (int i = 0; i < settledLabels.size(); ++i) {
        if (settledLabels.at(i).toObject()["selected"].toBool()) {
            const auto surface = matrixAt(settledSurfaces.matrices, i);
            const auto clip = screenMatrix.point(surface.point({anchorU, 0., 0.}));
            const double screenX = (clip.x + 1.) * 960.;
            const double screenY = (1. - clip.y) * 540.;
            centeredSelected = std::abs(screenX - 960.) < 2. && std::abs(screenY - 492.) < 2.;
            const int selectedRow = frame["stats"].toObject()["selectedCell"].toObject()["row"].toInt();
            const quint32 discId = (settledSurfaces.ids.at(i) << 16) | quint16(selectedRow);
            const int discIndex = settledSpines.ids.indexOf(discId);
            if (discIndex >= 0) {
                const auto discClip = screenMatrix.point(matrixAt(settledSpines.matrices, discIndex).point({}));
                const auto leftClip = screenMatrix.point(surface.point({-0.5, 0., 0.}));
                liftedDiscOnLeft = discClip.x < leftClip.x;
            }
        }
    }
    if (!centeredSelected || !liftedDiscOnLeft || !hudOnTop) {
        qCritical() << "Selected playlist HUD failed centering, left-of-text disc placement, or no-occlusion"
                    << centeredSelected << liftedDiscOnLeft << hudOnTop;
        return false;
    }
    // 校验三维空间歌单索引指示器：位于取出唱片左侧、笔直且延伸至视口外、编号从上到下递增、不受视口尺寸影响且支持三维射线命中。
    const auto indexItems = frame["archiveIndexItems"].toArray();
    const auto indexSurfaces = scene.drawBuffers.value(ArchiveIndexDrawId);
    const bool indexDrawValid = std::any_of(draws.cbegin(), draws.cend(), [](const QJsonValue &value) {
        const auto draw = value.toObject();
        return draw["id"].toInt() == ArchiveIndexDrawId && !draw["depthTest"].toBool(true) &&
               !draw["depthWrite"].toBool(true) && draw["order"].toInt() == 99;
    });
    int railSegmentCount = 0;
    int fixedReticleCount = 0;
    int badgeCount = 0;
    bool indexLeftOfDisc = false;
    bool indexPickMatched = false;
    bool railStraight = true;
    std::optional<double> firstRailY;
    std::optional<double> firstRailZ;
    double railMinClipY = 1e9;
    double railMaxClipY = -1e9;
    double pos0ScreenY = -1.;
    double pos1ScreenY = -1.;
    for (int i = 0; i < indexItems.size(); ++i) {
        const auto item = indexItems.at(i).toObject();
        const double code = item["code"].toDouble();
        if (code < -2.5) {
            ++fixedReticleCount;
            continue;
        }
        if (code < -1.5) {
            ++railSegmentCount;
            const auto seg = matrixAt(indexSurfaces.matrices, i);
            const auto p0 = seg.point({0., -0.5, 0.});
            const auto p1 = seg.point({0., 0.5, 0.});
            if (!firstRailY) {
                firstRailY = p0.y;
                firstRailZ = p0.z;
            }
            if (std::abs(p0.y - *firstRailY) > 1e-4 || std::abs(p1.y - *firstRailY) > 1e-4 ||
                std::abs(p0.z - *firstRailZ) > 1e-4 || std::abs(p1.z - *firstRailZ) > 1e-4) {
                railStraight = false;
            }
            const auto c0 = screenMatrix.point(p0);
            const auto c1 = screenMatrix.point(p1);
            railMinClipY = std::min({railMinClipY, c0.y, c1.y});
            railMaxClipY = std::max({railMaxClipY, c0.y, c1.y});
            continue;
        }
        ++badgeCount;
        const auto badge = matrixAt(indexSurfaces.matrices, i);
        const auto badgeClip = screenMatrix.point(badge.point({}));
        const double badgeScreenY = (1. - badgeClip.y) * 540.;
        if (item["selected"].toBool()) {
            pos0ScreenY = badgeScreenY;
        } else if (item["position"].toInt(-1) == 1 && badgeScreenY >= 0. && badgeScreenY <= 1080.) {
            pos1ScreenY = badgeScreenY;
        }
        if (item["selected"].toBool()) {
            const auto badgeRightClip = screenMatrix.point(badge.point({0.5, 0., 0.}));
            const int selectedRow = frame["stats"].toObject()["selectedCell"].toObject()["row"].toInt();
            const int rackIndex = settledSpines.ids.indexOf(((indexSurfaces.ids.at(i) >> 1) << 16) |
                                                            quint16(selectedRow));
            if (rackIndex >= 0) {
                const auto discClip = screenMatrix.point(matrixAt(settledSpines.matrices, rackIndex).point({}));
                indexLeftOfDisc = badgeRightClip.x < discClip.x;
            }
            const double pickX = (badgeClip.x + 1.) * 960.;
            const auto picked = scene.archiveIndexPick(pickX, badgeScreenY);
            indexPickMatched = picked.has_value() && picked->position == item["position"].toInt(-1);
        }
    }
    const bool railExtendsOffscreen = railMaxClipY > 1.0 && railMinClipY < -1.0;
    const bool topToBottomOrder = pos0ScreenY >= 0. && pos1ScreenY >= 0. && pos0ScreenY < pos1ScreenY;
    // 点击非选中歌单的 3D 歌单文字本身也能精准命中对应歌单编号，支持直接点击切换。
    bool titlePickMatched = false;
    for (int i = 0; i < settledLabels.size(); ++i) {
        const auto obj = settledLabels.at(i).toObject();
        if (!obj["selected"].toBool()) {
            const auto surface = matrixAt(settledSurfaces.matrices, i);
            const auto titleClip = screenMatrix.point(surface.point({-0.44, 0., 0.}));
            const double titleX = (titleClip.x + 1.) * 960.;
            const double titleY = (1. - titleClip.y) * 540.;
            const auto picked = scene.archiveIndexPick(titleX, titleY);
            titlePickMatched = picked.has_value() && picked->position == obj["position"].toInt(-1);
            if (titlePickMatched) {
                break;
            }
        }
    }
    const auto savedIndexMatrices = indexSurfaces.matrices;
    scene.resize(1152, 900);
    scene.sample(1.81, false);
    const bool worldSpaceStable = scene.drawBuffers.value(ArchiveIndexDrawId).matrices == savedIndexMatrices;
    scene.resize(1920, 1080);
    if (!indexDrawValid || badgeCount != settledLabels.size() || railSegmentCount < 16 ||
        fixedReticleCount != 1 || !railStraight ||
        !railExtendsOffscreen || !topToBottomOrder || !titlePickMatched ||
        indexSurfaces.matrices.size() != indexItems.size() * 64 || !indexLeftOfDisc ||
        !indexPickMatched || !worldSpaceStable) {
        qCritical() << "3D world-space archive index rail failed layout, straightness, order, or picking check"
                    << indexDrawValid << badgeCount << settledLabels.size() << railSegmentCount
                    << fixedReticleCount << railStraight << railExtendsOffscreen << topToBottomOrder
                    << titlePickMatched << indexLeftOfDisc << indexPickMatched << worldSpaceStable;
        return false;
    }

    // 镜头先用五排建立远景。更远的排依次入场，仍只对最近三排生成标签。
    NativeScene wide(root);
    wide.resize(2880, 1080);
    wide.setMode("archive");
    QJsonArray racks;
    constexpr int center = 6;
    for (int position = 0; position < 13; ++position) {
        const auto key = QString("rack-%1").arg(position);
        racks.append(QJsonObject{{"position", position}, {"key", key}, {"title", key}, {"songs", tracks}});
    }
    wide.setArchiveColumns(racks, center, 0);
    for (int tick = 1; tick <= 120; ++tick) {
        wide.sample(tick / 60.);
    }
    wide.setArchiveGesture(true);
    wide.sample(2.025);
    const auto firstIds = wide.drawBuffers.value(ArchiveSpineDrawId).ids;
    const auto distance = [](quint32 id) { return std::abs(qint16(id >> 16) - (2 - center)); };
    if (firstIds.isEmpty() ||
        std::any_of(firstIds.cbegin(), firstIds.cend(), [&](quint32 id) { return distance(id) > 2; })) {
        qCritical() << "Archive overview submitted a distant rack before its entrance";
        return false;
    }

    const auto heights = [&] {
        const auto buffer = wide.drawBuffers.value(ArchiveSpineDrawId);
        QHash<quint32, float> result;
        for (qsizetype i = 0; i < buffer.ids.size(); ++i) {
            const auto id = buffer.ids.at(i);
            if (distance(id) > 2) {
                float y = 0;
                std::memcpy(&y, buffer.matrices.constData() + (i * 16 + 13) * sizeof(float), sizeof(y));
                result.insert(id, y);
            }
        }
        return result;
    };
    QHash<quint32, float> raised;
    QJsonObject overview;
    for (int tick = 122; tick <= 260; ++tick) {
        overview = wide.sample(tick / 60.);
        const auto frameHeights = heights();
        for (auto it = frameHeights.cbegin(); it != frameHeights.cend(); ++it) {
            raised[it.key()] = std::max(raised.value(it.key(), it.value()), it.value());
        }
    }
    const auto settled = heights();
    const bool landed = [&] {
        for (auto it = settled.cbegin(); it != settled.cend(); ++it) {
            if (raised.value(it.key(), it.value()) > it.value() + 2.) {
                return true;
            }
        }
        return false;
    }();
    QSet<int> core;
    bool bounded = true;
    for (const auto id : wide.drawBuffers.value(ArchiveSpineDrawId).ids) {
        bounded &= distance(id) <= 4;
        if (distance(id) <= 2) {
            core.insert(qint16(id >> 16));
        }
    }
    const auto anchors = overview["archiveHudLabels"].toArray();
    const bool validTags = !anchors.isEmpty() && anchors.size() <= 7 &&
                           std::all_of(anchors.cbegin(), anchors.cend(), [](const auto &value) {
                               const int position = value.toObject()["position"].toInt(-1);
                               return position >= center - 3 && position <= center + 3;
                           });
    if (!bounded || core.size() != 5 || !landed || !validTags) {
        qCritical() << "Archive overview did not keep five core racks, settle outer racks, or cap callouts"
                    << core.size() << landed << bounded << anchors;
        return false;
    }
    // 俯瞰模式忽略空闲节能休眠，所有唱片保持持续呼吸，且切列沿用弹簧曲线而非瞬移。
    wide.energyIdle(true);
    const auto breathA = wide.sample(5.0);
    const auto spineA = wide.drawBuffers.value(ArchiveSpineDrawId).matrices;
    for (int tick = 1; tick <= 60; ++tick) {
        wide.sample(5.0 + tick / 30.);
    }
    const auto breathB = wide.sample(7.05);
    const auto spineB = wide.drawBuffers.value(ArchiveSpineDrawId).matrices;
    if (!wide.changed() || spineA == spineB || breathA["archiveOverview"].toDouble() < .95 ||
        breathB["archiveOverview"].toDouble() < .95) {
        qCritical() << "Archive overview stopped breathing or entered idle sleep";
        return false;
    }
    const auto reticleX = [&](const QJsonObject &sampleFrame) {
        const auto items = sampleFrame["archiveIndexItems"].toArray();
        const auto buf = wide.drawBuffers.value(ArchiveIndexDrawId);
        for (int i = 0; i < items.size(); ++i) {
            if (items.at(i).toObject()["code"].toDouble() < -2.5) {
                return matrixAt(buf.matrices, i).point({}).x;
            }
        }
        return 1e9;
    };
    const double reticleBefore = reticleX(breathB);
    wide.setArchiveGesture(true, -1, 0, false);
    const auto midSlideFrame = wide.sample(7.10);
    const double midLane = wide.archiveLaneCameraOffset();
    const double reticleMid = reticleX(midSlideFrame);
    QJsonObject movedFrame;
    for (int tick = 1; tick <= 90; ++tick) {
        movedFrame = wide.sample(7.10 + tick / 30.);
    }
    const double reticleAfter = reticleX(movedFrame);
    if (midLane >= 0. || midLane <= -1. || std::abs(wide.archiveLaneCameraOffset() + 1.) > 0.02 ||
        std::abs(reticleBefore - reticleMid) > 1e-4 || std::abs(reticleBefore - reticleAfter) > 1e-4) {
        qCritical() << "Archive overview column switch did not follow the damped spring curve or moved fixed reticle"
                    << midLane << wide.archiveLaneCameraOffset() << reticleBefore << reticleMid << reticleAfter;
        return false;
    }
    const auto emitterAtOne = movedFrame["lightEmitter"].toArray();
    if (emitterAtOne.size() != 16 || std::abs(emitterAtOne.at(12).toDouble()) > 0.25 ||
        movedFrame["selectedEmission"].toDouble(1.) > 0.05) {
        qCritical() << "Archive overview lighting did not follow the newly selected rack"
                    << emitterAtOne << movedFrame["selectedEmission"];
        return false;
    }
    const auto cellY = [&](int lane, int row) {
        const auto buffer = wide.drawBuffers.value(ArchiveSpineDrawId);
        const quint32 targetId = (quint32(quint16(lane)) << 16) | quint16(row);
        const int idx = buffer.ids.indexOf(targetId);
        float y = 0.f;
        if (idx >= 0) {
            std::memcpy(&y, buffer.matrices.constData() + (idx * 16 + 13) * sizeof(float), sizeof(y));
        }
        return double(y);
    };
    const int laneOne = 2 - center - 1;
    const double liftedY = cellY(laneOne, 12);
    const double neighborY = cellY(laneOne, 11);
    wide.setArchiveGesture(true, -2, 0, false);
    QJsonObject midSwitch;
    for (int tick = 1; tick <= 8; ++tick) {
        midSwitch = wide.sample(10.10 + tick * 0.05);
    }
    const double returningY = cellY(laneOne, 12) - cellY(laneOne, 11);
    const double peakDelta = liftedY - neighborY;
    for (int tick = 1; tick <= 90; ++tick) {
        wide.sample(10.50 + tick / 30.);
    }
    const double returnedDelta = cellY(laneOne, 12) - cellY(laneOne, 11);
    if (peakDelta < 0.45 || returningY <= returnedDelta + 0.15 || returningY >= peakDelta - 0.10 ||
        midSwitch["lightEmitter"].toArray().size() != 16) {
        qCritical() << "Archive overview did not smoothly lower the previously lifted disc"
                    << peakDelta << returningY << returnedDelta;
        return false;
    }
    // 校验循环首尾衔接（从最后一首位置 12 跨步到位置 0）：三维索引编号与歌单名称逐帧一一对应，无跳变或错位。
    wide.setArchiveGesture(true, -7, 0, false);
    QJsonObject wrappedFrame;
    for (int tick = 1; tick <= 90; ++tick) {
        wrappedFrame = wide.sample(13.6 + tick / 30.);
    }
    const auto wrappedLabels = wrappedFrame["archiveHudLabels"].toArray();
    const auto wrappedIndex = wrappedFrame["archiveIndexItems"].toArray();
    QSet<int> labelPositions;
    QSet<int> indexPositions;
    int selectedLabelPos = -1;
    int selectedIndexPos = -1;
    for (const auto &v : wrappedLabels) {
        const auto obj = v.toObject();
        labelPositions.insert(obj["position"].toInt(-1));
        if (obj["selected"].toBool()) {
            selectedLabelPos = obj["position"].toInt(-1);
        }
    }
    for (const auto &v : wrappedIndex) {
        const auto obj = v.toObject();
        if (obj["code"].toDouble() < 0.5) {
            continue;
        }
        indexPositions.insert(obj["position"].toInt(-1));
        if (obj["selected"].toBool()) {
            selectedIndexPos = obj["position"].toInt(-1);
        }
    }
    if (selectedLabelPos != 0 || selectedIndexPos != 0 || labelPositions != indexPositions ||
        !indexPositions.contains(12) || !indexPositions.contains(0)) {
        qCritical() << "3D index rail desynced across wrap-around boundary 013 -> 001"
                    << selectedLabelPos << selectedIndexPos << labelPositions << indexPositions;
        return false;
    }
    // 校验边缘淡出：中心排文字与编号不透明度为 1，边缘排（距离 3 排）同步平滑淡出而非突兀消失；退出俯瞰同样平滑淡出。
    const auto hudFadeAt = [&](const QJsonObject &sampleFrame, int targetPos) {
        const auto lbls = sampleFrame["archiveHudLabels"].toArray();
        const auto buf = wide.drawBuffers.value(ArchiveHudDrawId);
        for (int i = 0; i < lbls.size(); ++i) {
            if (lbls.at(i).toObject()["position"].toInt(-1) == targetPos &&
                (i + 1) * int(sizeof(float)) <= buf.themes.size()) {
                float value = -1.f;
                std::memcpy(&value, buf.themes.constData() + i * int(sizeof(float)), sizeof(float));
                return double(value);
            }
        }
        return -1.;
    };
    const auto badgeFadeAt = [&](const QJsonObject &sampleFrame, int targetPos) {
        for (const auto &v : sampleFrame["archiveIndexItems"].toArray()) {
            const auto obj = v.toObject();
            if (obj["code"].toDouble() >= 0.5 && obj["position"].toInt(-1) == targetPos) {
                return obj["dist"].toDouble(-1.);
            }
        }
        return -1.;
    };
    const double centerHudFade = hudFadeAt(wrappedFrame, 0);
    const double edgeHudFade = hudFadeAt(wrappedFrame, 3);
    const double edgeBadgeFade = badgeFadeAt(wrappedFrame, 3);
    // 再向下切 1 行时，刚离开视野的边缘排在首拍不会瞬间消失，而是随距离继续平滑衰减。
    wide.setArchiveGesture(true, -8, 0, false);
    const auto stepStartFrame = wide.sample(16.65);
    const double fadingEdgeHud = hudFadeAt(stepStartFrame, 10);
    wide.setArchiveGesture(false);
    const auto exitMidFrame = wide.sample(16.80);
    double exitHudOpacity = -1.;
    for (const auto &d : exitMidFrame["draws"].toArray()) {
        if (d.toObject()["id"].toInt() == ArchiveHudDrawId) {
            exitHudOpacity = d.toObject()["opacity"].toDouble(-1.);
        }
    }
    if (std::abs(centerHudFade - 1.) > 1e-3 || edgeHudFade <= 0.05 || edgeHudFade >= 0.95 ||
        std::abs(edgeHudFade - edgeBadgeFade) > 1e-3 || fadingEdgeHud <= 0. || fadingEdgeHud >= edgeHudFade ||
        exitHudOpacity <= 0.05 || exitHudOpacity >= 0.95) {
        qCritical() << "3D overview text/index fade-out check failed" << centerHudFade << edgeHudFade
                    << edgeBadgeFade << fadingEdgeHud << exitHudOpacity;
        return false;
    }
    scene.resize(1920, 1080);
    scene.reduced(false);
    scene.setArchiveGesture(false);
    scene.setArchiveOverviewPositions(std::nullopt);
    scene.setMode("detail");
    double opacity = 0.;
    bool extracting = false;
    for (int tick = 120; tick <= 230; ++tick) {
        opacity = scene.sample(tick / 30., true, true)["songDetailOpacity"].toDouble();
        extracting |= opacity > 0. && opacity < 1.;
    }
    if (!extracting || opacity != 1.) {
        qCritical() << "Landscape detail did not fade in along disc extraction" << opacity;
        return false;
    }
    scene.setMode("archive");
    bool returning = false;
    for (int tick = 231; tick <= 290; ++tick) {
        const auto next = scene.sample(tick / 30.)["songDetailOpacity"].toDouble();
        if (next > opacity + 1e-6 || (next > 0. && !scene.changed())) {
            qCritical() << "Landscape detail stopped following the returning disc" << opacity << next;
            return false;
        }
        returning |= next > 0. && next < 1.;
        opacity = next;
    }
    if (!returning || opacity != 0.) {
        qCritical() << "Landscape detail did not finish fading out with disc return" << opacity;
        return false;
    }
    return true;
}

bool checkDesktopArchiveStartup(const QString &root, Host &host, Glyphs &glyphs,
                                const QJsonObject &content) {
    NativeScene original(root);
    NativeScene desktop(root);
    original.resize(1920, 1080);
    desktop.resize(1920, 1080);
    desktop.setArchiveColumns({}, -1, -1);
    const auto cardCount = [](const QJsonObject &frame) {
        return frame["stats"].toObject()["archiveCount"].toInt();
    };
    const auto spinesFollowCards = [&](const QJsonObject &frame) {
        const auto spines = frame["archiveSpines"].toArray();
        const auto &buffers = desktop.drawBuffers;
        QSet<quint32> visibleActors;
        for (const auto &value : frame["draws"].toArray()) {
            const auto draw = value.toObject();
            const auto id = draw["id"].toInt();
            if (id < 0 && !draw["shadowOnly"].toBool()) {
                visibleActors.insert(buffers.value(id).ids.value(0));
            }
        }
        const auto spinesBuffer = buffers.value(ArchiveSpineDrawId);
        const auto cardsBuffer = buffers.value(10);
        return spines.size() == cardCount(frame) + visibleActors.size() &&
               spinesBuffer.ids.size() == spines.size() && spinesBuffer.matrices.size() == spines.size() * 64 &&
               spinesBuffer.matrices.startsWith(cardsBuffer.matrices);
    };
    const auto allDefaultSpines = [&](const QJsonObject &frame) {
        const auto spines = frame["archiveSpines"].toArray();
        return !spines.isEmpty() && spinesFollowCards(frame) &&
               std::all_of(spines.cbegin(), spines.cend(), [](const QJsonValue &spine) { return spine.isNull(); });
    };
    for (const double time : {.5, 4., 10., 23., 28.}) {
        const auto reference = original.sample(time);
        const auto intro = desktop.sample(time);
        if (intro["mode"] != "boot" || intro.contains("archiveSpines") || intro["view"] != reference["view"] ||
            intro["boot"] != reference["boot"] || intro["boot"].toObject().isEmpty() ||
            (time >= 23. && cardCount(reference) <= 0) || cardCount(intro) != cardCount(reference)) {
            qCritical() << "Desktop archive changed the original startup sequence" << time;
            return false;
        }
    }
    const auto opened = desktop.sample(35.);
    if (opened["mode"] != "archive" || cardCount(opened) == 0) {
        qCritical() << "Startup did not finish in the decorative archive";
        return false;
    }
    original.reduced(true);
    desktop.reduced(true);
    if (!original.review("archive") || !desktop.review("archive")) {
        return false;
    }
    const auto reference = original.sample(2.1);
    const auto empty = desktop.sample(2.1);
    if (cardCount(reference) <= 0 || cardCount(empty) != cardCount(reference) ||
        !allDefaultSpines(empty) || !empty["archiveHudLabels"].toArray().isEmpty() ||
        desktop.archivePick(960, 540) || desktop.pick(960, 540)) {
        qCritical() << "Empty desktop archive did not retain the full decorative CD wave";
        return false;
    }
    QJsonObject column{{"position", 0}, {"key", "rack"}, {"title", "Rack"}, {"songs", QJsonArray{}}};
    desktop.setMode("archive");
    desktop.setArchiveColumns({column}, 0, 0);
    desktop.setArchiveGesture(true, 1, 1);
    const auto held = desktop.sample(2.2);
    if (cardCount(held) != cardCount(reference) || held["archiveOverview"].toDouble() > 0 ||
        !allDefaultSpines(held) || !held["archiveHudLabels"].toArray().isEmpty() || desktop.archivePick(960, 540)) {
        qCritical() << "An empty collection removed the decorative wave or accepted a browse gesture";
        return false;
    }
    desktop.setArchiveGesture(false);
    column["songs"] = QJsonArray{song(1), song(2)};
    desktop.setArchiveColumns({column}, 0, 0);
    const auto populated = desktop.sample(2.3);
    const auto populatedSpines = populated["archiveSpines"].toArray();
    if (!spinesFollowCards(populated) || !std::any_of(populatedSpines.cbegin(), populatedSpines.cend(),
                                                    [](const QJsonValue &spine) { return spine.isObject(); })) {
        qCritical() << "Adding songs did not restore the desktop archive layout";
        return false;
    }

    const QJsonObject coldRack{{"position", 1}, {"key", "cold-rack"}, {"title", "Cold rack"},
                               {"songs", QJsonArray{}}};
    for (int i = 0; i < 6; ++i) {
        desktop.setArchiveColumns({column, coldRack}, i % 2, 0);
        const auto switched = desktop.sample(2.31 + i * 0.01);
        const auto spines = switched["archiveSpines"].toArray();
        if (!spinesFollowCards(switched) || (i % 2 == 1 &&
            std::none_of(spines.cbegin(), spines.cend(), [](const QJsonValue &spine) { return spine.isNull(); }))) {
            qCritical() << "Rapid switching to an unloaded playlist left visible cases without a spine" << i;
            return false;
        }
    }

    column["songs"] = QJsonArray{};
    desktop.setArchiveColumns({column}, 0, 0);
    const auto cleared = desktop.sample(2.4);
    if (cardCount(cleared) <= 0 || !allDefaultSpines(cleared) || desktop.pick(960, 540)) {
        qCritical() << "Clearing a populated archive did not restore its non-interactive wave";
        return false;
    }

    NativeScene loading(root);
    NativeApplication app(&host, &glyphs, &loading, content);
    app.music.setDesktopArchiveEnabled(true);
    const auto loadedSong = song(1);
    if (!app.music.openArchiveSnapshot("Startup test", {loadedSong}, loadedSong, false, true) ||
        loading.mode() != "boot") {
        qCritical() << "Data arriving during startup interrupted the animation";
        return false;
    }
    column["songs"] = QJsonArray{loadedSong};
    column["position"] = 7;
    loading.setArchiveColumns({column}, 7, 0);
    app.step(33.23, 1920);
    const auto before = app.music.frame["stats"].toObject()["modelPosition"].toArray();
    app.step(33.25, 1920);
    const auto after = app.music.frame["stats"].toObject()["modelPosition"].toArray();
    if (loading.mode() != "detail" || app.music.current["id"] != loadedSong["id"] ||
        !app.music.player.current.isEmpty() || app.music.frame["detail"].toDouble() < .99 ||
        before.size() != 3 || after.size() != 3 ||
        std::abs(before.at(0).toDouble() - after.at(0).toDouble()) > .1 ||
        std::abs(before.at(2).toDouble() - after.at(2).toDouble()) > .1) {
        qCritical() << "Startup did not hand off the extracted disc in place" << before << after;
        return false;
    }
    app.hud.action("replay");
    app.step(34., 1920);
    app.hud.key("Enter", false);
    if (loading.mode() != "detail") {
        qCritical() << "Skipping the intro did not open the selected song";
        return false;
    }
    app.music.restoringAccount = true;
    app.step(34.1, 1920);
    app.music.accountExpired = true;
    app.music.restoringAccount = false;
    app.step(34.2, 1920, true);
    if (loading.mode() != "archive" || app.music.frame["mode"] != "archive") {
        qCritical() << "Late account expiration left the startup detail on screen";
        return false;
    }
    app.hud.action("replay");
    app.step(70., 1920);
    if (loading.mode() != "archive") {
        qCritical() << "Expired startup session opened cached song details";
        return false;
    }
    app.music.accountExpired = false;
    app.music.current = {};
    app.hud.action("replay");
    app.step(106., 1920);
    if (loading.mode() != "archive") {
        qCritical() << "Startup opened a detail page without a song";
        return false;
    }
    return true;
}

bool checkPluginInitialization(const QString &root, Glyphs &glyphs) {
    Host host(root, true);
    const auto content = QJsonDocument::fromJson(host.read("slots.json").toUtf8()).object();
    NativeScene scene(root);
    scene.resize(1920, 1080);
    NativeApplication app(&host, &glyphs, &scene, content);
    auto &music = app.music;
    music.provider = music.api.provider = QStringLiteral("plugin-startup-fixture");
    music.uid = QStringLiteral("42");
    music.setDesktopArchiveEnabled(true);
    scene.setMode("archive");
    const auto step = [&](double time) { app.step(time, 1920, false, 1920); };
    step(1.);

    emit music.pluginLoginSucceeded();
    step(2.);
    if (app.hud.modal != "confirm" || !hasAction(app.hud.hits, "confirm:yes") || scene.mode() != "archive") {
        qCritical() << "Successful plugin login did not wait for confirmation";
        return false;
    }
    app.hud.action("close-modal");
    app.hud.action("confirm:yes");
    if (scene.mode() != "archive") {
        qCritical() << "Dismissed plugin confirmation started initialization";
        return false;
    }

    emit music.pluginLoginSucceeded();
    music.logout();
    music.uid = QStringLiteral("42");
    app.hud.action("confirm:yes");
    if (scene.mode() != "archive") {
        qCritical() << "Plugin confirmation outlived its login session";
        return false;
    }

    emit music.pluginLoginSucceeded();
    step(4.);
    app.hud.action("confirm:yes");
    step(50.);
    if (scene.mode() != "boot" || !app.hud.modal.isEmpty() || hasAction(app.hud.hits, "skip") ||
        !hasHudText(app.hud, QStringLiteral("准备三维场景…")) || !hasHudText(app.hud, "0%")) {
        qCritical() << "Plugin confirmation did not start with the scene preparation progress";
        return false;
    }
    app.hud.key("Enter", false);
    app.hud.key("Escape", false);
    app.hud.action("skip");
    app.hud.action("back");
    if (scene.mode() != "boot") {
        qCritical() << "Plugin intro could be skipped during preparation";
        return false;
    }
    app.setStartupScenePrepared();
    step(51.);
    if (hasAction(app.hud.hits, "skip") ||
        !hasHudText(app.hud, QStringLiteral("读取插件歌单目录…")) || !hasHudText(app.hud, "40%")) {
        qCritical() << "Scene readiness skipped the pending plugin catalog preparation";
        return false;
    }
    step(63.);
    if (scene.mode() != "boot" || !hasAction(app.hud.hits, "skip") || !hasHudText(app.hud, "100%")) {
        qCritical() << "Finished preparation did not enable early entry";
        return false;
    }
    app.hud.action("skip");
    if (scene.mode() != "archive") {
        qCritical() << "Plugin intro could not be skipped after preparation";
        return false;
    }

    emit music.pluginLoginSucceeded();
    step(64.);
    app.hud.action("confirm:yes");
    step(65.);
    step(68.);
    app.hud.action("replay");
    step(99.);
    if (scene.mode() != "archive") {
        qCritical() << "Plugin intro did not finish on its original timeline";
        return false;
    }

    app.hud.action("replay");
    step(100.);
    if (scene.mode() != "boot" || !hasAction(app.hud.hits, "skip") || hasHudText(app.hud, "100%")) {
        qCritical() << "Ordinary intro replay stayed locked after plugin initialization";
        return false;
    }
    app.hud.key("Enter", false);
    if (scene.mode() != "archive") {
        qCritical() << "Ordinary intro replay could not be skipped";
        return false;
    }
    return true;
}

bool checkLyricsBrowsing(Host &host, Glyphs &glyphs, const QJsonObject &content, double width) {
    MusicLibrary music(&host, content);
    music.current = song(1);
    music.player.current = music.current;
    music.player.state = QJsonObject{{"seekable", true}};
    const QJsonArray lines{QJsonObject{{"text", "当前测试句"}, {"startMs", 0}},
                           QJsonObject{{"text", "后续测试句"}, {"translation", "后续译文"}, {"startMs", 5000}},
                           QJsonObject{{"text", "结束测试句"}, {"startMs", 10000}}};
    music.player.lyrics.applyPlaybackSnapshot(
        {{"document", QJsonObject{{"lines", lines}}}, {"index", 0}, {"status", "ready"}});
    HudSceneActions scene;
    scene.mode = [](QString) {};
    scene.pointer = [](QString, double, double, double) {};
    NativeHud hud(&host, &glyphs, &music, scene);
    hud.reduced = true;
    hud.action("player:lyrics");
    const QJsonObject frame{{"mode", "detail"}, {"detail", 1}};
    hud.draw(frame, width, 50);
    const auto drawsLyrics = [&](const char *operation) {
        int count = 0;
        for (const auto &value : hud.commands) {
            const auto command = value.toArray();
            if (command[0] == QLatin1String(operation) &&
                (command[1] == "后续测试句" || command[1] == "后续译文")) {
                ++count;
            }
        }
        return count == 2;
    };
    if (hasAction(hud.hits, "player:lyrics-follow") || !drawsLyrics("blur-text")) {
        return false;
    }
    const bool compact = width < 1080;
    const double wheelX = compact ? width / 2 : width * .7;
    const double wheelY = compact ? hud.state()["lyricsContentTop"].toDouble() + 40 : 560.;
    hud.wheel(wheelX, wheelY, -120, 1, 35.);
    hud.draw(frame, width, 50.1);
    const auto follow = getHit(hud.hits, "player:lyrics-follow");
    if (!drawsLyrics("text") || drawsLyrics("blur-text")) {
        return false;
    }
    if (compact) {
        if (!follow.isEmpty()) {
            return false;
        }
        music.player.lyrics.index = 1;
        hud.draw(frame, width, 50.2);
        music.player.lyrics.index = 0;
        hud.draw(frame, width, 50.3);
    } else {
        if (follow["label"] != "回到当前句") {
            return false;
        }
        hud.action(follow["action"].toString());
        hud.draw(frame, width, 50.2);
    }
    return !hasAction(hud.hits, "player:lyrics-follow") && drawsLyrics("blur-text");
}

bool checkUntimedCantoneseHud(const QString &root, Glyphs &glyphs, const QJsonObject &content, double width) {
    if (!LyricPronunciation::Available) {
        return true;
    }
    Host host(root, true);
    host.fixture = [](QString route, QJsonObject params) -> QJsonObject {
        if (route != "/local/cantonese") {
            return {};
        }
        QJsonArray readings;
        for (const auto &row : params["lines"].toArray()) {
            readings.append(row.toObject()["text"].toString().isEmpty() ? QString{}
                                                                        : QStringLiteral("néih hóu"));
        }
        return {{"body", QJsonObject{{"code", 200}, {"value", QJsonArray{}}, {"lineReadings", readings}}}};
    };
    MusicLibrary music(&host, content);
    music.current = song(1);
    music.current["provider"] = "local";
    music.player.current = music.current;
    music.player.state = QJsonObject{{"seekable", true}};
    const QString plain =
        QStringLiteral("第一句\n\n") + QStringLiteral("你好\n").repeated(24) + QStringLiteral("末句");
    const QJsonObject document{{"language", "yue"}, {"plainText", plain}};
    music.player.lyrics.applyPlaybackSnapshot({{"document", document}, {"status", "ready"}});
    HudSceneActions scene;
    scene.mode = [](QString) {};
    NativeHud hud(&host, &glyphs, &music, scene);
    hud.reduced = true;
    hud.action("player:lyrics");
    const QJsonObject frame{{"mode", "detail"}, {"detail", 1}};
    hud.draw(frame, width, 50);
    QCoreApplication::processEvents();
    hud.draw(frame, width, 50.1);
    const auto visible = [&](const QString &text) {
        return std::any_of(hud.commands.cbegin(), hud.commands.cend(), [&](const QJsonValue &value) {
            const auto op = value.toArray();
            return op.at(0) == "text" && op.at(1) == text;
        });
    };
    const auto hasTimelineHit = [&] {
        return std::any_of(hud.hits.cbegin(), hud.hits.cend(),
                           [](const QJsonValue &value) {
                               return value.toObject()["action"].toString().startsWith("player:lyric-line:");
                           }) ||
               hasAction(hud.hits, "player:lyrics-follow");
    };
    if (!visible("第一句") || !visible("néih hóu") || visible("•••") || visible("末句") ||
        !hasAction(hud.hits, "player:lyrics-pronunciation") || hasTimelineHit()) {
        return false;
    }
    const bool compact = width < 1080;
    hud.wheel(compact ? width / 2 : width * .7,
              compact ? hud.state()["lyricsContentTop"].toDouble() + 40 : 560., -120, 1, 10000.);
    hud.draw(frame, width, 51.);
    return visible("末句") && !visible("第一句") && !hasTimelineHit() &&
           music.player.lyrics.document() == document;
}

/** 留白输入不能触发详情返回、关闭弹窗或滚动后方队列。 */
bool checkPlayerInput(const QString &root, Glyphs &glyphs, const QJsonObject &content) {
    Host host(root, true);
    NativeScene scene(root);
    scene.review("detail");
    NativeApplication app(&host, &glyphs, &scene, content);
    app.music.current = song(1);
    const QJsonObject frame{{"mode", "detail"}, {"detail", 1}};
    app.hud.draw(frame, 1920, 50);
    for (const auto x : {600.0, 1350.0}) {
        app.pointer("pointermove", x, 1040);
        app.pointer("pointerdown", x, 1040);
        app.pointer("pointerup", x, 1040);
        if (scene.mode() != "detail") {
            qCritical() << "Player whitespace navigated the underlying library";
            return false;
        }
    }
    for (int index = 0; index < 20; ++index) {
        app.music.player.queue.enqueue(song(index));
    }
    app.hud.openModal("player");
    app.hud.draw(frame, 1920, 50);
    app.hud.queueOffset = 2;
    for (const auto x : {600.0, 1350.0}) {
        app.pointer("pointerdown", x, 1040);
        app.pointer("pointerup", x, 1040);
        app.hud.wheel(x, 1040, -120);
    }
    // 按下留白后移出播放栏再释放，同样不能构成弹窗外点击。
    app.pointer("pointerdown", 600, 1040);
    app.pointer("pointerup", 600, 100);
    if (app.hud.closing || app.hud.queueOffset != 2) {
        qCritical() << "Player whitespace closed or scrolled the underlying panel";
        return false;
    }
    app.hud.draw(frame, 393. * 1080 / 852, 50);
    app.pointer("pointerdown", 40, 400);
    app.pointer("pointerup", 40, 400);
    if (app.hud.closing) {
        qCritical() << "Mobile panel whitespace closed the panel";
        return false;
    }
    // 实际场景投影中，竖屏详情的左右上角应等高；横屏仍保留原有斜视角。
    scene.resize(393, 852);
    scene.reduced(true);
    scene.review("detail");
    QJsonObject settled;
    for (int step = 0; step < 240; ++step) {
        settled = scene.sample(100 + step / 60.);
    }
    const auto stats = settled["stats"].toObject();
    const auto left = stats["topLeft"].toArray();
    const auto right = stats["topRight"].toArray();
    if (left.size() != 2 || right.size() != 2 || left[1] != right[1]) {
        qCritical() << "Portrait album did not settle into a front view" << stats;
        return false;
    }
    scene.resize(1920, 1080);
    scene.setMode("detail");
    for (int step = 0; step < 240; ++step) {
        settled = scene.sample(110 + step / 60.);
    }
    const auto landscape = settled["stats"].toObject();
    if (landscape["topLeft"].toArray()[1] == landscape["topRight"].toArray()[1]) {
        qCritical() << "Portrait front view changed the landscape camera";
        return false;
    }
    app.hud.closeModal();
    app.hud.draw({{"mode", "boot"}}, 1920, 100);
    if (app.hud.playerBounds || !app.hud.state()["playerBounds"].isNull()) {
        qCritical() << "Hidden player retained its input shield";
        return false;
    }
    return true;
}
}

#ifdef Q_OS_DARWIN
/** 缓存命中仍须更新矩阵；身份、材质和模板变化不能串用上一代描述。 */
static bool checkCardMaterialCache() {
    NativeCards cached;
    const QJsonObject material{{"color", QJsonArray{.1, .2, .3}},
                               {"attenuation", QJsonArray{.8, .7, .6}},
                               {"transmission", .5},
                               {"thickness", .02}};
    QJsonArray local;
    for (int i = 0; i < 16; ++i) {
        local.append(i % 5 == 0 ? 1. : 0.);
    }
    local[12] = 2.;
    const QJsonObject part{{"base", material},     {"high", material},          {"low", material},
                           {"localMatrix", local}, {"name", "Frosted_Polymer"}, {"partIndex", 1},
                           {"castShadow", true}};
    QJsonObject card{{"id", 2}, {"musicKey", "first"}, {"selected", true}};
    double state[20]{};
    for (int i = 0; i < 16; ++i) {
        state[i] = i % 5 == 0 ? 1. : 0.;
    }
    state[16] = 1;
    state[17] = .7;
    for (int phase = 0; phase < 12; ++phase) {
        state[12] += 3;
        if (phase == 2) {
            state[16] = .25;
        } else if (phase == 3) {
            state[17] = .2;
        } else if (phase == 4) {
            state[18] = 1;
        } else if (phase == 5) {
            state[19] = .8;
        } else if (phase == 6) {
            card["musicKey"] = "second";
            card["selected"] = false;
        } else if (phase == 7) {
            card["shadowOnly"] = true;
        }
        const auto revision = phase < 8 ? 1 : 2;
        QJsonObject nextPart = part;
        if (revision == 2) {
            nextPart["name"] = "Changed";
            nextPart["high"] = QJsonObject();
        }
        const QJsonObject input{{"appearanceRevision", revision},
                                {"actorTemplate", QJsonArray{nextPart}},
                                {"actors", phase == 10 ? QJsonArray() : QJsonArray{card}},
                                {"globalSubdued", phase < 9 ? .1 : .9}};
        const QByteArray bytes =
            phase == 10 ? QByteArray() : QByteArray(reinterpret_cast<const char *>(state), sizeof(state));
        auto result = input;
        auto reference = input;
        NativeCards fresh;
        SceneDrawBuffers buffers;
        SceneDrawBuffers expected;
        if (!cached.expand(result, bytes, buffers).isEmpty() ||
            !fresh.expand(reference, bytes, expected).isEmpty() || result != reference ||
            buffers.keys() != expected.keys()) {
            qCritical() << "Card cache retained stale draw state" << phase;
            return false;
        }
        for (auto it = buffers.cbegin(); it != buffers.cend(); ++it) {
            if (it->matrices != expected[it.key()].matrices || it->ids != expected[it.key()].ids) {
                qCritical() << "Card cache lost current transform or identity" << phase;
                return false;
            }
        }
    }
    return true;
}

#endif
namespace {
/** 同一控制器跨比例回归：桌面快照不变，窄屏命中与输入使用一致坐标。 */
bool checkArchiveOutline(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    MusicLibrary music(&host, content);
    music.current = song(1);
    NativeHud hud(&host, &glyphs, &music, {});
    const QJsonObject frame{{"mode", "archive"}, {"selected", 0}, {"detail", 1}};
    for (const bool dark : {false, true}) {
        hud.dark = dark;
        hud.themeMode = dark ? "dark" : "light";
        hud.draw(frame, 1920, 50);
        QRectF bounds;
        for (const auto &value : hud.hits) {
            const auto hit = value.toObject();
            if (hit["action"] == "open" && hit["label"] == "查看歌曲详情 →") {
                bounds = QRectF(hit["x"].toDouble(), hit["y"].toDouble(), hit["width"].toDouble(),
                                hit["height"].toDouble());
                break;
            }
        }
        if (!bounds.isValid()) {
            return false;
        }
        QVector<QRectF> edges{{bounds.left(), bounds.top(), bounds.width(), 1},
                              {bounds.left(), bounds.bottom() - 1, bounds.width(), 1},
                              {bounds.left(), bounds.top() + 1, 1, bounds.height() - 2},
                              {bounds.right() - 1, bounds.top() + 1, 1, bounds.height() - 2}};
        for (const auto &value : hud.commands) {
            const auto command = value.toArray();
            if (command[0] == "fill") {
                edges.removeOne(QRectF(command[2].toDouble(), command[3].toDouble(), command[4].toDouble(),
                                       command[5].toDouble()));
            } else if (command[0] == "text" && command[1].toString().startsWith("点击打开")) {
                return false;
            }
        }
        if (!edges.isEmpty()) {
            return false;
        }
    }
    return true;
}

bool checkArchiveShortcutGuide(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    MusicLibrary music(&host, content);
    music.setDesktopArchiveEnabled(true);
    auto track = song(1);
    track["provider"] = music.provider;
    if (!music.openArchiveSnapshot("Collection", {track}, track, false)) {
        return false;
    }

    GlobalShortcuts shortcuts(&host);
    NativeHud hud(&host, &glyphs, &music, {});
    hud.shortcuts = &shortcuts;
    hud.reduced = true;
    const QJsonObject archive{{"mode", "archive"}, {"detail", 1}, {"viewer", false}};
    hud.draw(archive, 1920, 10.);

    const auto textY = [&](const QString &label) -> std::optional<double> {
        for (const auto &value : hud.commands) {
            const auto command = value.toArray();
            if (command.at(0) == "text" && command.at(1) == label) {
                return command.at(3).toDouble();
            }
        }
        return std::nullopt;
    };
    if (PlatformFeatures::isIPad()) {
        const auto select = textY("选择歌曲");
        const auto tap = textY("点选唱片");
        const auto hold = textY("长按切换专辑");
        const auto swipeHint = textY("上下左右滑动");
        const auto tapHint = textY("点击");
        const auto holdHint = textY("长按");
        if (!select || !tap || !hold || *select >= *tap || *tap >= *hold ||
            !swipeHint || !tapHint || !holdHint || *swipeHint >= *tapHint || *tapHint >= *holdHint ||
            textY("上下选曲") || textY("立刻播放该乐曲") ||
            !hasAction(hud.hits, "setting:archive-tutorial:off")) {
            return false;
        }
        host.preferenceChanged("archive-tutorial", "off");
        hud.draw(archive, 1920, 10.1);
        return !textY("选择歌曲") && !hasAction(hud.hits, "setting:archive-tutorial:off");
    }
    const auto play = textY("立刻播放该乐曲");
    const auto append = textY("添加到播放队列");
    const auto next = textY("下一首立刻播放");
#ifdef Q_OS_MACOS
    const auto playKey = QStringLiteral("Enter");
    const auto appendKey = QStringLiteral("Shift+Enter");
    const auto nextKey = QStringLiteral("Option+Enter");
    const auto customPlayKey = QStringLiteral("Shift+P");
#else
    const auto playKey = shortcuts.binding("archive-play");
    const auto appendKey = shortcuts.binding("archive-append");
    const auto nextKey = shortcuts.binding("archive-next");
#endif
    if (!play || !append || !next || *play >= *append || *append >= *next ||
        playKey.isEmpty() || !textY(playKey) || appendKey.isEmpty() || !textY(appendKey) ||
        nextKey.isEmpty() || !textY(nextKey)) {
        qCritical() << "Archive playback shortcuts did not appear on separate tutorial rows";
        return false;
    }

    const auto *tutorial = SettingsSchema::find("archive-tutorial");
    if (!tutorial || SettingsSchema::resolvedDefault(*tutorial, {}) != "on" ||
        !hasAction(hud.hits, tutorial->binding.actionPrefix + "off")) {
        qCritical() << "Archive tutorial did not expose its default close action";
        return false;
    }
    // 离线 Host 不写入偏好，直接送达设置变更通知。
    host.preferenceChanged(tutorial->binding.preferenceKey, "off");
    hud.draw(archive, 1920, 10.1);
    if (textY("上下选曲") || hasAction(hud.hits, tutorial->binding.actionPrefix + "off")) {
        qCritical() << "Archive tutorial remained visible after being hidden";
        return false;
    }
    host.preferenceChanged(tutorial->binding.preferenceKey, "on");
    hud.draw(archive, 1920, 10.2);
    if (!textY("上下选曲") || !hasAction(hud.hits, tutorial->binding.actionPrefix + "off")) {
        qCritical() << "Archive tutorial did not return after being enabled";
        return false;
    }

    host.preferenceChanged("archive-enter-action", "details");
    hud.draw(archive, 1920, 10.5);
    if (!textY("打开歌曲详情") || textY("立刻播放该乐曲") || !textY(playKey)) {
        qCritical() << "Archive tutorial did not follow Enter action";
        return false;
    }

    if (!shortcuts.setBinding("archive-play", "Shift+P") ||
        !shortcuts.setBinding("archive-append", {})) {
        return false;
    }
    hud.draw(archive, 1920, 11.);
#ifndef Q_OS_MACOS
    const auto customPlayKey = shortcuts.binding("archive-play");
#endif
    if (!textY("立刻播放该乐曲") || !textY(customPlayKey) || textY(playKey) ||
        textY("添加到播放队列") || textY(appendKey) || !textY("下一首立刻播放") || !textY(nextKey)) {
        qCritical() << "Archive tutorial did not follow changed and cleared shortcuts";
        return false;
    }

    hud.action("shortcuts:archive");
    hud.draw(archive, 1920, 12.);
    if (hud.modal != "shortcuts" || !hasAction(hud.hits, "shortcuts:record:archive-play") ||
        !hasAction(hud.hits, "shortcuts:record:archive-append") ||
        !hasAction(hud.hits, "shortcuts:record:archive-next") ||
        hasAction(hud.hits, "shortcuts:enabled") || hasAction(hud.hits, "shortcuts:record:toggle")) {
        qCritical() << "Archive shortcut settings should expose only local playback bindings";
        return false;
    }
    shortcuts.restoreDefaults(true);
    return true;
}

bool checkDesktopArchivePlaybackActions(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    constexpr auto playSelection = "archive:play-selection";
    constexpr auto returnToPlaying = "archive:return-playing";
    constexpr auto directoryInfo = "music:directory-info";
    MusicLibrary music(&host, content);
    music.setDesktopArchiveEnabled(true);
    auto playing = song(51);
    auto browsing = song(52);
    playing["provider"] = music.provider;
    browsing["provider"] = music.provider;
    auto otherTrack = song(53);
    otherTrack["provider"] = music.provider;
    if (!music.openArchiveSnapshot("Playing collection", {playing, otherTrack}, playing, true, true)) {
        return false;
    }
    music.player.state["playing"] = true;
    NativeHud hud(&host, &glyphs, &music, {});
    hud.reduced = true;
    const QJsonObject frame{{"mode", "archive"}, {"selected", 0}, {"detail", 1}};
    hud.draw(frame, 1920, 10.);
    if (getHit(hud.hits, directoryInfo)["label"] != "查看歌单详情" ||
        hasAction(hud.hits, playSelection) || hasAction(hud.hits, returnToPlaying) ||
        !hasAction(hud.hits, "player:open")) {
        qCritical() << "Unexpected archive actions or missing queue button in the player bar";
        return false;
    }
    hud.action(getHit(hud.hits, "player:open")["action"].toString());
    hud.draw(frame, 1920, 10.1);
    if (hud.modal != "player" || !hasAction(hud.hits, "player:queue:0") || !music.archiveSelectionIsPlaybackSource()) {
        return false;
    }
    hud.key("Escape", false);
    hud.draw(frame, 1920, 10.2);
    if (!hud.modal.isEmpty() ||
        !music.archiveSelectTrack(1, false)) {
        return false;
    }
    hud.draw(frame, 1920, 10.3);
    if (getHit(hud.hits, playSelection)["label"] != "播放歌曲" || music.player.current["id"] != playing["id"] ||
        !music.openArchiveSnapshot("Other collection", {playing, browsing}, playing, false)) {
        qCritical() << "Previewing another track should expose explicit playback without starting it";
        return false;
    }
    hud.draw(frame, 1920, 10.4);
    if (getHit(hud.hits, playSelection)["label"] != "播放该歌单" || !music.archiveSelectTrack(1, false)) {
        qCritical() << "Switching collections must be offered even when both tracks match";
        return false;
    }
    for (const double width : {1920., 760.}) {
        hud.draw(frame, width, 11.);
        const auto play = width >= 1080. ? playSelection : "mobile:play-archive";
        if (width >= 1080.) {
            const auto button = getHit(hud.hits, play);
            const auto header = getHit(hud.hits, directoryInfo);
            const auto title = getHit(hud.hits, "open");
            const auto breadcrumb = std::any_of(hud.hits.cbegin(), hud.hits.cend(), [&](const auto &value) {
                const auto hit = value.toObject();
                return hit["action"] == directoryInfo && hit["label"] == header["label"] &&
                       hit["x"].toDouble() == title["x"].toDouble() - 10 &&
                       hit["y"].toDouble() + hit["height"].toDouble() <= title["y"].toDouble();
            });
            const auto rightOfDetail = std::any_of(hud.hits.cbegin(), hud.hits.cend(), [&](const auto &value) {
                const auto other = value.toObject();
                return other["action"] == "open" && other["y"] == button["y"] &&
                       other["x"].toDouble() + other["width"].toDouble() < button["x"].toDouble();
            });
            if (header["x"] != 59 || header["label"] != "查看歌单详情" || !breadcrumb ||
                !rightOfDetail || button["label"] != "播放该歌单") {
                qCritical() << "Archive lost the collection title link, breadcrumb or Play All";
                return false;
            }
        }
        if (!hasAction(hud.hits, play) || !hasAction(hud.hits, returnToPlaying) ||
            hasAction(hud.hits, "music:parent") ||
            hasAction(hud.hits, "back")) {
            qCritical() << "Browsing another desktop collection lost Play All or Return to Playing" << width;
            return false;
        }
    }
    int playbackStarts = 0;
    QObject::connect(&music.player, &MusicPlayer::playbackStarting, &hud, [&] { ++playbackStarts; });
    const QJsonObject detailFrame{{"mode", "detail"}, {"detail", 1}};
    hud.draw(detailFrame, 1920, 11.5);
    if (!hasAction(hud.hits, returnToPlaying)) {
        return false;
    }
    const auto collection = music.directory;
    const auto size = music.player.queue.size();
    hud.action(getHit(hud.hits, "music:enqueue")["action"].toString());
    hud.draw(detailFrame, 1920, 11.6);
    const auto newRow = "player:queue:" + QString::number(size);
    if (music.player.queue.size() != size + 1 || music.player.queue.at(size)["id"] != browsing["id"] ||
        !hasHudText(hud, "已加入播放队列")) {
        return false;
    }
    hud.action("player:open");
    hud.draw(detailFrame, 1920, 11.7);
    if (!hasAction(hud.hits, newRow) || music.directory != collection ||
        music.player.current["id"] != playing["id"] || playbackStarts != 0) {
        return false;
    }
    hud.action(getHit(hud.hits, "player:remove:" + QString::number(size))["action"].toString());
    hud.draw(detailFrame, 1920, 11.75);
    if (music.player.queue.size() != size || hasAction(hud.hits, newRow) || music.directory != collection) {
        return false;
    }
    hud.key("Escape", false);
    hud.draw(detailFrame, 1920, 11.8);
    hud.action(returnToPlaying);
    hud.draw(frame, 1920, 12.);
    if (playbackStarts != 0 || music.current["id"] != playing["id"] ||
        music.player.current["id"] != playing["id"] || hasAction(hud.hits, playSelection) ||
        hasAction(hud.hits, returnToPlaying)) {
        qCritical() << "Return to Playing restarted the track or failed to restore its collection";
        return false;
    }
    QString mode;
    QObject::connect(&music, &MusicLibrary::modeRequested, &hud, [&](const QString &next) { mode = next; });
    hud.draw(detailFrame, 1920, 13.);
    const auto close = getHit(hud.hits, "back");
    if (close["label"] != "关闭歌曲详情" || close["x"].toDouble() < 1800. || hasAction(hud.hits, returnToPlaying)) {
        return false;
    }
    hud.action(close["action"].toString());
    if (mode != "archive") {
        return false;
    }
    mode.clear();
    hud.key("Escape", false);
    // History points at a different track than playback when we leave this collection.
    if (mode != "archive" || !music.archiveSelectTrack(1, false) ||
        !music.openArchiveSnapshot("Other collection", {browsing}, browsing, false)) {
        return false;
    }
    const auto guideShows = [&](const QString &text) {
        return std::any_of(hud.commands.cbegin(), hud.commands.cend(), [&](const auto &value) {
            const auto cmd = value.toArray();
            return cmd[0] == "text" && cmd[1] == text;
        });
    };
    hud.draw(detailFrame, 1920, 13.5);
    mode.clear();
    hud.key("Escape", false);
    if (mode != "archive" || music.current["id"] != browsing["id"]) {
        qCritical() << "Escape should close song details before returning to the playing collection";
        return false;
    }
    hud.draw(frame, 1920, 14.);
    const bool showKeyboardGuide = !PlatformFeatures::isIPad();
    if (guideShows("返回正在播放的列表") != showKeyboardGuide || guideShows("Esc") != showKeyboardGuide) {
        return false;
    }
    hud.key("Escape", false);
    hud.draw(frame, 1920, 14.5);
    if (!music.archiveSelectionIsPlaybackSource() || music.current["id"] != playing["id"] || playbackStarts ||
        guideShows("返回正在播放的列表") || guideShows("Esc")) {
        qCritical() << "Escape should locate the playing song and clear its return hint";
        return false;
    }
    if (!music.openArchiveSnapshot("Other collection", {playing, browsing, otherTrack}, browsing, false)) {
        return false;
    }
    hud.draw(frame, 1920, 14.8);
    const auto browsingInfo = getHit(hud.hits, directoryInfo);
    hud.action(browsingInfo["action"].toString());
    if (!music.directoryInfo || music.current["title"] != "Other collection" ||
        music.player.current["id"] != playing["id"] || playbackStarts != 0 || mode != "detail") {
        qCritical() << "Opening a browsed playlist changed playback or failed to show its details";
        return false;
    }
    music.returnToDirectory();
    hud.draw(frame, 1920, 14.9);
    hud.action(getHit(hud.hits, playSelection)["action"].toString());
    hud.draw(frame, 1920, 15.);
    const auto info = getHit(hud.hits, directoryInfo);
    if (!music.archiveSelectionIsPlaybackSource() || music.player.current["id"] != browsing["id"] ||
        info != browsingInfo || hasAction(hud.hits, returnToPlaying) || hasAction(hud.hits, playSelection) ||
        music.player.queue.size() != 3 || music.player.queue.index() != 1 || playbackStarts != 1) {
        qCritical() << "Playing a browsed collection should start its selected track and replace the queue";
        return false;
    }
    hud.action(info["action"].toString());
    if (!music.directoryInfo || music.current["title"] != "Other collection" || playbackStarts != 1) {
        return false;
    }
    music.returnToDirectory();
    if (!music.archiveSelectTrack(0, false) || !music.appendSelectedArchiveTrack() ||
        music.player.queue.at(2)["id"] != playing["id"] || !music.queueSelectedArchiveTrackNext() ||
        music.player.queue.index() != 0 || music.player.queue.at(1)["id"] != playing["id"] || playbackStarts != 1) {
        qCritical() << "Queueing a selected track changed current playback or inserted it in the wrong position";
        return false;
    }
    const auto manualQueue = music.player.queue.items();
    hud.draw(frame, 1920, 15.1);
    hud.action(getHit(hud.hits, playSelection)["action"].toString());
    return music.archiveSelectionIsPlaybackSource() && music.player.current["id"] == playing["id"] &&
           music.player.queue.items() == manualQueue && playbackStarts == 2;
}

bool checkArchiveTrackListPlayback(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    MusicLibrary music(&host, content);
    music.setDesktopArchiveEnabled(true);
    QJsonArray tracks;
    for (int index = 0; index < 18; ++index) {
        auto track = song(51 + index);
        track["provider"] = music.provider;
        tracks.append(track);
    }
    constexpr int selectedIndex = 10;
    constexpr int targetIndex = 11;
    const auto target = tracks.at(targetIndex).toObject();
    if (!music.openArchiveSnapshot("Collection", tracks, tracks.at(selectedIndex).toObject(), false)) {
        return false;
    }

    NativeHud hud(&host, &glyphs, &music, {});
    hud.reduced = true;
    hud.skipDetailOnSwitch = false;
    int playbackStarts = 0;
    QObject::connect(&music.player, &MusicPlayer::playbackStarting, &hud, [&] { ++playbackStarts; });
    const QJsonObject archive{{"mode", "archive"}, {"detail", 1}, {"viewer", false}};
    const auto directPlay = "archive:track-play:" + QString::number(targetIndex);
    hud.draw(archive, 1920, 10.);
    if (hasAction(hud.hits, directPlay)) {
        qCritical() << "Archive direct play appeared before entering the song list";
        return false;
    }

    hud.key("Tab", false);
    hud.draw(archive, 1920, 11.);
    const auto row = getHit(hud.hits, "archive:track:" + QString::number(targetIndex));
    const auto play = getHit(hud.hits, directPlay);
    const auto bounds = [](const QJsonObject &hit) {
        return QRectF(hit["x"].toDouble(), hit["y"].toDouble(), hit["width"].toDouble(),
                      hit["height"].toDouble());
    };
    const auto rowBounds = bounds(row);
    const auto playBounds = bounds(play);
    if (!rowBounds.isValid() || !playBounds.isValid() || playBounds.left() < rowBounds.right() ||
        !rowBounds.contains(QPointF(rowBounds.center().x(), playBounds.center().y())) ||
        hasAction(hud.hits, "archive:track-play:0")) {
        qCritical() << "Song list play button did not match its visible row" << row << play;
        return false;
    }
    hud.action(play["action"].toString());
    if (playbackStarts != 1 || music.archiveTrackIndex() != targetIndex ||
        music.player.current["id"] != target["id"] || !music.archiveSelectionIsPlaybackSource() ||
        music.frame["mode"] != "archive") {
        qCritical() << "Song list direct play did not start the absolute track in its collection";
        return false;
    }

    host.preferenceChanged("archive-disc-action", "preview");
    hud.clickArchiveDisc(selectedIndex);
    if (music.archiveTrackIndex() != selectedIndex || playbackStarts != 1 || music.frame["mode"] != "archive") {
        return false;
    }
    host.preferenceChanged("archive-disc-action", "details");
    hud.clickArchiveDisc(targetIndex);
    if (music.archiveTrackIndex() != targetIndex || playbackStarts != 1 || music.frame["mode"] != "detail") {
        return false;
    }
    music.frame["mode"] = "archive";
    hud.key("Tab", false);
    hud.draw(archive, 1920, 12.);
    hud.action(directPlay);
    if (hasAction(hud.hits, directPlay) || playbackStarts != 1) {
        qCritical() << "Song list direct play remained active after leaving the list";
        return false;
    }

    // The offline Host does not persist preferences; deliver the live update as the service would.
    host.preferenceChanged("archive-wheel-action", "preview");
    hud.scrollArchiveTracks(-1);
    if (music.archiveTrackIndex() != selectedIndex || playbackStarts != 1 || music.frame["mode"] != "archive") {
        return false;
    }
    host.preferenceChanged("archive-wheel-action", "details");
    hud.scrollArchiveTracks(1);
    if (music.archiveTrackIndex() != targetIndex || playbackStarts != 1 || music.frame["mode"] != "detail") {
        return false;
    }
    music.frame["mode"] = "archive";
    host.preferenceChanged("archive-wheel-action", "play");
    hud.scrollArchiveTracks(-2);
    return music.archiveTrackIndex() == targetIndex - 2 && playbackStarts == 2 &&
           music.player.current["id"] == tracks.at(targetIndex - 2).toObject()["id"];
}

bool checkPortraitSettings(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    MusicLibrary music(&host, content);
    NativeHud hud(&host, &glyphs, &music, {});
    hud.reduced = true;
    constexpr double width = 375. * 1080. / 667.;
    constexpr double unit = width / 393.;
    const QJsonObject frame{{"mode", "archive"}, {"detail", 1}, {"selected", 0}};
    const auto draw = [&](double time = 50.) { hud.draw(frame, width, time, 375.); };
    draw();
    hud.openModal("settings");
    draw();

    if (!hasAction(hud.hits, "settings:category:sources")) {
        qCritical() << "Portrait settings did not open on the category index";
        return false;
    }
    hud.action("settings:category:sources");
    draw();
    if (hud.modal != "settings" || !hasAction(hud.hits, "provider:siren") ||
        !hasAction(hud.hits, "settings:index") || hasAction(hud.hits, "settings:category:sources")) {
        qCritical() << "Portrait music sources did not open the combined platform page";
        return false;
    }
    const auto siren = getHit(hud.hits, "provider:siren");
    const auto providers = ProviderRegistry::instance().ids();
    for (const auto &id : providers) {
        if (id == "siren" || (id == "local" && !PlatformFeatures::LocalMusic)) {
            continue;
        }
        const auto second = getHit(hud.hits, "provider:" + id);
        if (siren["y"] != second["y"] || siren["x"].toDouble() >= second["x"].toDouble() ||
            siren["height"].toDouble() < 44. * unit || siren["width"] != second["width"]) {
            qCritical() << "Portrait source cards did not form a two-column touch grid";
            return false;
        }
        break;
    }
    hud.dragSettings(-1080.);
    draw();
    const auto plugins = getHit(hud.hits, "plugins");
    if (plugins["width"].toDouble() <= siren["width"].toDouble()) {
        qCritical() << "Portrait music sources lost the full-width plugin card";
        return false;
    }
    hud.action("settings:index");
    draw();
    if (!hasAction(hud.hits, "settings:category:sources")) {
        qCritical() << "The combined source page did not return to the settings index";
        return false;
    }

    const auto originalTheme = hud.themeMode;
    const QString targetTheme = originalTheme == "light" ? "dark" : "light";
    const auto targetLabel = targetTheme == "light" ? QStringLiteral("亮色") : QStringLiteral("暗色");
    hud.setSettingsSearch(targetLabel);
    draw();
    if (!hasAction(hud.hits, "settings:search-submit") ||
        getHit(hud.hits, "settings:found:0").value("label") != "界面配色") {
        qCritical() << "Portrait settings search did not match an unselected theme option";
        return false;
    }
    hud.action("settings:search-submit");
    draw();
    if (!hasAction(hud.hits, "expand:theme")) {
        qCritical() << "Portrait search did not reveal its target";
        return false;
    }
    hud.action("expand:theme");
    draw();
    const auto theme = getHit(hud.hits, "expand:theme");
    const auto optionAction = "setting:theme:" + targetTheme;
    const auto option = getHit(hud.hits, optionAction);
    if (!option["radio"].toBool() ||
        option["y"].toDouble() < theme["y"].toDouble() + theme["height"].toDouble() - .01 ||
        hasAction(hud.hits, "settings:dismiss-options")) {
        qCritical() << "Portrait settings rendered the options outside the inline radio group";
        return false;
    }
    hud.action(optionAction);
    draw();
    const bool selected = hud.themeMode == targetTheme && getHit(hud.hits, optionAction)["checked"].toBool();
    hud.action("setting:theme:" + originalTheme);
    hud.key("Escape", false);
    if (!selected) {
        qCritical() << "Portrait inline setting did not keep the new selection checked";
        return false;
    }

    hud.reduced = false;
    draw(51.);
    hud.settingsScroll = 0.;
    hud.dragSettings(20. * unit);
    const auto beforeFlick = hud.settingsScroll;
    if (beforeFlick <= 0. || !hud.flickSettings(500. * unit)) {
        qCritical() << "Portrait settings did not start scrolling with inertia";
        return false;
    }
    draw(51.07);
    if (hud.settingsScroll <= beforeFlick || !hud.stopSettingsFlick()) {
        qCritical() << "Portrait settings inertia did not advance or stop on a new press";
        return false;
    }
    return true;
}

bool checkResponsiveHud(const QString &root, Glyphs &glyphs, const QJsonObject &content) {
    ResponsiveHudLayout policy;
    for (const double aspect : {.54, .99, 1., 1.01, .999, 1.}) {
        policy.resize(1080 * aspect);
        if (policy.compact() != (aspect < 1)) {
            qCritical() << "Responsive layout must follow width < height" << aspect;
            return false;
        }
    }
    ResponsiveHudLayout onePagePolicy;
    onePagePolicy.resize(393. * 1080. / 852.);
    DiscoverMusicCard::Model onePageModel;
    onePageModel.onePage = true;
    for (const auto &id : {"featured", "daily", "recommended", "artists", "charts"}) {
        DiscoverMusicCard::Section section;
        section.id = id;
        section.featured = QString::fromLatin1(id) == "featured";
        for (int index = 0; index < 8; ++index) {
            DiscoverMusicCard::Entry entry;
            entry.section = id;
            entry.index = index;
            section.entries.append(entry);
        }
        onePageModel.sections.append(section);
    }
    onePagePolicy.setDiscover(onePageModel);
    const auto initialCoverEntries = onePagePolicy.discoverVisibleEntries(onePageModel);
    if (initialCoverEntries.isEmpty() || std::any_of(initialCoverEntries.cbegin(), initialCoverEntries.cend(),
                                                     [](const auto &entry) { return entry.first >= 3; })) {
        qCritical() << "Discovery one-page cover prefetch escaped the visible sections";
        return false;
    }

    Host host(root, true);
    std::unique_ptr<MusicLibrary> music(createTestMusicLibrary(&host, hudTestProvider(), content));
    auto discoverItems = music->discover->items;
    auto firstPlaylist = discoverItems.at(0).toObject();
    firstPlaylist["kind"] = "playlist";
    firstPlaylist["artist"] = "暂无创建者";
    discoverItems[0] = firstPlaylist;
    auto secondPlaylist = discoverItems.at(1).toObject();
    secondPlaylist["kind"] = "playlist";
    discoverItems[1] = secondPlaylist;
    music->discover->items = discoverItems;
    HudSceneActions scene;
    scene.mode = [](QString) {};
    scene.pointer = [](QString, double, double, double) {};
    NativeHud hud(&host, &glyphs, music.get(), scene);
    hud.reduced = true;
    const QJsonObject frame{{"mode", "archive"}, {"detail", 1}, {"selected", 0}};
    hud.draw(frame, 1920, 50);
    const auto desktopCommands = hud.commands;
    const auto desktopHits = hud.hits;
    constexpr double width = 393. * 1080 / 852;
    hud.draw(frame, width, 50);
    if (!hud.state()["compactLayout"].toBool() || !hasAction(hud.hits, "open") ||
        hasAction(hud.hits, "column-prev") || hasAction(hud.hits, "column-next") ||
        !hasAction(hud.hits, "player:next")) {
        return false;
    }
    const auto captureRoot = qEnvironmentVariable("RHINE_HUD_CAPTURE_DIR");
    const auto capture = [&](const QString &name) {
        if (captureRoot.isEmpty()) {
            return;
        }
        QDir().mkpath(captureRoot);
        QImage image(393, 852, QImage::Format_ARGB32_Premultiplied);
        image.fill(QColor("#eeece4"));
        QPainter painter(&image);
        painter.scale(852. / 1080, 852. / 1080);
        glyphs.commands(painter, hud.commands, [&host](QString key) { return host.image(key); });
        painter.end();
        image.save(captureRoot + "/" + name + ".png");
    };
    const auto validHits = [&] {
        for (const auto &value : hud.hits) {
            const auto target = value.toObject();
            const QRectF area(target["x"].toDouble(), target["y"].toDouble(), target["width"].toDouble(),
                              target["height"].toDouble());
            if (!QRectF(0, 0, width + .01, 1080.01).contains(area) || area.width() <= 0 ||
                area.height() <= 0 || !target["fixed"].toBool()) {
                return false;
            }
        }
        return true;
    };
    if (!validHits()) {
        return false;
    }
    // 四条槽位不覆盖底栏，选中行始终位于第二条。
    const double listTop = hud.state()["archiveListY"].toDouble();
    const auto selectedHit = getHit(hud.hits, "open");
    const double unit = width / 393.;
    const double playerTop = hud.state()["playerBounds"].toObject()["y"].toDouble();
    if (std::abs(selectedHit["y"].toDouble() - (listTop + 48 * unit)) > .01 ||
        std::abs(listTop - 516 * unit) > .01 ||
        listTop + 4 * 48 * unit > playerTop + .01 ||
        std::abs(playerTop - (1080 - 144 * unit)) > .01) {
        qCritical() << "Archive slots overlap the scene or player";
        return false;
    }
    // iPhone Duo 适配
    constexpr double shortWidth = 669. * 1080 / 951.;
    hud.draw(frame, shortWidth, 50.25);
    const double shortUnit = shortWidth / 393.;
    const double shortListTop = hud.state()["archiveListY"].toDouble();
    const double shortPlayerTop = hud.state()["playerBounds"].toObject()["y"].toDouble();
    const auto shortTab = getHit(hud.hits, "home");
    double shortMaskBottom = 0;
    int shortMaskCount = 0;
    for (const auto &value : hud.commands) {
        const auto command = value.toArray();
        if (command[0] == "vertical-mask" && command[2] == 0 && command[4] == 393) {
            ++shortMaskCount;
            shortMaskBottom = command[3].toDouble() + command[5].toDouble();
        }
    }
    if (std::abs(shortListTop + 4 * 48 * shortUnit - shortPlayerTop) > .01 ||
        std::abs(shortPlayerTop - (1080 - 144 * shortUnit)) > .01 ||
        shortMaskCount != 1 || std::abs(shortMaskBottom * shortUnit - shortPlayerTop) > .01 ||
        std::abs(shortTab["height"].toDouble() - 43 * shortUnit) > .01) {
        qCritical() << "Short portrait archive compressed the player or bottom navigation";
        return false;
    }
    hud.draw(frame, width, 50.5);
    capture("archive");
    bool brand = false;
    for (const auto &value : hud.commands) {
        const auto op = value.toArray();
        if (op[0] == "text" && op[1] == music->libraryName()) {
            brand = brand || (op[3] == 123 && op[4] == 23 && op[5] == "bold");
        }
    }
    const auto mini = hud.state()["playerBounds"].toObject();
    if (!brand || std::abs(mini["height"].toDouble() - 144 * width / 393) > 0.01) {
        return false;
    }
    // 底部保留 34 pt 手势区，导航命中不得进入系统的小白条区域。
    for (const auto &value : hud.hits) {
        const auto hit = value.toObject();
        if (hit["y"].toDouble() + hit["height"].toDouble() > (852 - 34) * width / 393 + .01) {
            qCritical() << "Mobile control entered the bottom gesture area" << hit;
            return false;
        }
    }
    for (const auto &route : {"player:toggle", "player:next", "player:detail"}) {
        if (!hasAction(hud.hits, route)) {
            return false;
        }
    }
    for (const auto &route :
         {"player:prev", "player:mode", "player:open", "music:like-current", "player:lyrics"}) {
        if (hasAction(hud.hits, route)) {
            qCritical() << "Mini player retained a full-page control" << route;
            return false;
        }
    }
    for (const auto &value : hud.hits) {
        const auto hit = value.toObject();
        const auto action = hit["action"].toString();
        // 页头栏目 tab 是固定控件，其余控件必须在 138 pt 以下。
        const bool headerControl = action == "mobile:play-archive" || action == "column-prev" ||
                                   action == "column-next" || action.startsWith("mobile:source:");
        if (hit["y"].toDouble() < 138 * width / 393 && !headerControl) {
            qCritical() << "Unexpected control above the mobile header" << action;
            return false;
        }
    }
    for (const auto &value : hud.commands) {
        const auto op = value.toArray();
        if (op[0] == "text" && (op[1].toString().startsWith("FILE NUMBER") || op[1] == "REFERENCE AREA")) {
            return false;
        }
        if (op[0] == "text" && op[1] == "资料库" && op[4] == 13) {
            const auto bounds = glyphs.bounds("资料库", 13, op[5].toString());
            const auto target = getHit(hud.hits, "home");
            const double center = op[2].toDouble() + bounds["x"].toDouble() + bounds["width"].toDouble() / 2;
            if (std::abs(center * width / 393 - target["x"].toDouble() - target["width"].toDouble() / 2) >
                .01) {
                return false;
            }
        }
    }
    hud.draw(frame, 1920, 50);
    if (hud.commands != desktopCommands || hud.hits != desktopHits || hud.state()["compactLayout"].toBool()) {
        qCritical() << "Responsive round trip changed desktop HUD";
        return false;
    }
    music->player.state["playing"] = false;
    hud.draw(frame, width, 50);
    if (getHit(hud.hits, "player:toggle")["label"] != "播放") {
        return false;
    }
    music->player.state["playing"] = true;
    // 主界面 tab 列表：滚动应切换固定槽位上的选中项。
    hud.draw(frame, width, 50);
    const int beforeScroll = hud.state()["archiveIndex"].toInt();
    const auto selectedTitle = music->libraryItems()[beforeScroll].toObject()["title"].toString();
    const auto selectedRowY = [&] {
        for (const auto &value : hud.commands) {
            const auto op = value.toArray();
            if (op[0] == "text" && op[1] == selectedTitle && op[4] == 18) {
                return op[3].toDouble();
            }
        }
        return -1.;
    };
    hud.action("mobile:archive-begin");
    const double originalY = selectedRowY();
    hud.wheel(width / 2, 700, -1, 0, 8);
    hud.draw(frame, width, 50.01);
    if (originalY < 0 || std::abs(selectedRowY() - originalY + 8 / (width / 393)) > .01) {
        qCritical() << "Archive drag rounded away sub-row finger movement";
        return false;
    }
    hud.action("mobile:archive-release");
    hud.draw(frame, width, 50.02);
    hud.draw(frame, width, 50.3);

    hud.wheel(width / 2, 700, -120, 1, 128);
    hud.draw(frame, width, 60);
    if (hud.state()["archiveIndex"].toInt() == beforeScroll) {
        qCritical() << "Mobile archive scroll did not move the fixed slot selection";
        return false;
    }
    // 重绘不能重复发出旧选择；慢速小幅拖动也必须能跨行，并保持栏目不变。
    const int movedIndex = music->libraryIndex();
    const int selectedLane = music->selectedLane;
    for (int repaint = 0; repaint < 6; ++repaint) {
        hud.draw(frame, width, 61 + repaint);
        if (music->libraryIndex() != movedIndex || music->selectedLane != selectedLane) {
            qCritical() << "Archive repaint changed the requested selection";
            return false;
        }
    }
    int requestedPhysical = -1;
    const auto request =
        QObject::connect(music.get(), &MusicLibrary::selectionRequested,
                         [&requestedPhysical](int physical, QJsonObject) { requestedPhysical = physical; });
    music->selectLibraryIndex(beforeScroll);
    QObject::disconnect(request);
    if (requestedPhysical != music->selectedPhysical) {
        qCritical() << "List selection was not committed to the scene";
        return false;
    }
    hud.draw(frame, width, 69);
    for (int drag = 0; drag < 20; ++drag) {
        hud.wheel(width / 2, 700, -1, 0, 4);
        hud.draw(frame, width, 70 + drag);
    }
    if (music->libraryIndex() == beforeScroll || music->selectedLane != selectedLane) {
        qCritical() << "Slow list drag stalled or switched columns";
        return false;
    }
    // 后续检查仍以原选中项为基准，滚动验证后恢复。
    music->selectLibraryIndex(beforeScroll);
    hud.draw(frame, width, 70);
    hud.reduced = false;
    hud.draw(frame, width, 90);
    const double flickDirection = beforeScroll < music->libraryItems().size() / 2 ? 1. : -1.;
    hud.action("mobile:archive-begin");
    hud.dragCompactScroll(flickDirection * 12. * unit, {});
    hud.action("mobile:archive-release");
    if (!hud.flickCompactScroll(flickDirection * 750. * unit, {})) {
        qCritical() << "Portrait archive list did not start coasting after release";
        return false;
    }
    hud.draw(frame, width, 90.08);
    const int coastedIndex = music->libraryIndex();
    hud.draw(frame, width, 90.16);
    if (coastedIndex == beforeScroll || music->libraryIndex() == coastedIndex ||
        music->selectedLane != selectedLane) {
        qCritical() << "Portrait archive list stopped coasting at a selection change";
        return false;
    }
    hud.draw(frame, width, 90.4);
    hud.draw(frame, width, 90.7);
    if (std::abs(getHit(hud.hits, "open")["y"].toDouble() - (listTop + 48. * unit)) > .01) {
        qCritical() << "Portrait archive list did not settle into the fixed slot";
        return false;
    }
    music->selectLibraryIndex(beforeScroll);
    hud.reduced = true;
    hud.draw(frame, width, 91);
    const QStringList discoverSectionIds = {"playlists",  "daily",   "charts", "albums",
                                            "categories", "artists", "history"};
    const auto seedDiscoverSections = [&] {
        music->discover->sections.clear();
        music->discover->sectionOrder = discoverSectionIds;
        for (const auto &id : discoverSectionIds) {
            MusicDiscover::SectionState section;
            const int count = id == "categories" ? 2 : discoverItems.size();
            for (int index = 0; index < count; ++index) {
                section.items.append(discoverItems.at(index));
            }
            section.status = QStringLiteral("已载入 %1 条").arg(section.items.size());
            section.attempted = true;
            section.more = id != "history";
            music->discover->sections.insert(id, section);
        }
    };
    for (const QString &page :
         {QString("search"), QString("settings"), QString("discover"), QString("player")}) {
        hud.openModal(page);
        if (page == "discover") {
            seedDiscoverSections();
        }
        hud.draw(frame, width, 50);
        if (!validHits()) {
            qCritical() << "Out-of-bounds mobile target" << page;
            return false;
        }
        capture(page);
        if (page == "search" || page == "settings" || page == "discover") {
            bool opaquePaper = false;
            for (const auto &value : hud.commands) {
                const auto op = value.toArray();
                if (op[0] == "fill" && op[2] == 0 && op[3] == 0 && op[4] == 393 &&
                    std::abs(op[5].toDouble() - 852) < .01 && op[1].toArray()[3].toDouble() == 1) {
                    opaquePaper = true;
                }
            }
            const auto settingsNav = getHit(hud.hits, "settings");
            if (!opaquePaper || settingsNav["label"] != "设置" || hasAction(hud.hits, "saved")) {
                qCritical() << "Terminal page lost its opaque paper or settings navigation" << page;
                return false;
            }
        }
        if (page == "discover") {
            seedDiscoverSections();
            hud.draw(frame, width, 50.1);
            const auto firstCard = getHit(hud.hits, "discover:item:featured:0");
            const auto nextCard = getHit(hud.hits, "discover:item:featured:1");
            const auto firstPlay = getHit(hud.hits, "mobile:play-discover:featured:0");
            const auto hasText = [&](const QString &value, double minimumX) {
                for (const auto &entry : hud.commands) {
                    const auto command = entry.toArray();
                    if (command.first() == "text" && command.at(1) == value &&
                        (minimumX < 0. || command.at(2).toDouble() >= minimumX)) {
                        return true;
                    }
                }
                return false;
            };
            const double featuredTitleY = [&] {
                for (const auto &entry : hud.commands) {
                    const auto command = entry.toArray();
                    if (command.first() == "text" && command.at(1) == QStringLiteral("精选推荐")) {
                        return command.at(3).toDouble();
                    }
                }
                return -1.;
            }();
            const double dailyTitleY = [&] {
                for (const auto &entry : hud.commands) {
                    const auto command = entry.toArray();
                    if (command.first() == "text" && command.at(1) == QStringLiteral("每日推荐")) {
                        return command.at(3).toDouble();
                    }
                }
                return -1.;
            }();
            bool tabOrCategoryControls = false;
            for (const auto &entry : hud.hits) {
                const auto action = entry.toObject()["action"].toString();
                tabOrCategoryControls =
                    tabOrCategoryControls || action.startsWith("discover:tab:") ||
                    action.startsWith("mobile:discover-step:tabs:") || action == "discover:categories" ||
                    action.startsWith("discover:category-page:") || action == "discover:more";
            }
            for (const auto &entry : hud.state()["discoverSwipeZones"].toArray()) {
                tabOrCategoryControls =
                    tabOrCategoryControls || entry.toObject()["group"].toString() == "tabs";
            }
            const double previewLeft = nextCard["x"].toDouble() / unit;
            const double previewWidth = nextCard["width"].toDouble() / unit;
            const double featuredWidth = firstCard["width"].toDouble() / unit;
            const QString firstTitle = music->discover->items[0].toObject()["title"].toString();
            const QString secondTitle = music->discover->items[1].toObject()["title"].toString();
            const QString secondArtist = music->discover->items[1].toObject()["artist"].toString();
            if (firstCard.isEmpty() || nextCard.isEmpty() || firstPlay.isEmpty() || featuredTitleY < 0. ||
                dailyTitleY <= featuredTitleY || tabOrCategoryControls || previewWidth <= 0. ||
                previewWidth >= featuredWidth - .5 || firstCard["label"].toString() != "打开 " + firstTitle ||
                hasText("暂无创建者", -1.) || hasText(secondArtist, previewLeft + 10.) ||
                hasText("打开 ↗", -1.) || !hasText("PLAYLIST / 歌单", previewLeft + 10.) ||
                !hasText(secondTitle, previewLeft + 10.)) {
                qCritical() << "Discovery one-page layout lost its section order or card behavior";
                return false;
            }

            constexpr double metadataHeight = 70.;
            const double cardTop = firstCard["y"].toDouble();
            const double cardHeight = firstCard["height"].toDouble();
            const double metadataTop = cardTop + cardHeight - metadataHeight * unit;
            const double metadataBottom = cardTop + cardHeight;
            const double playCenter = firstPlay["y"].toDouble() + firstPlay["height"].toDouble() / 2.;
            if (std::abs(firstPlay["width"].toDouble() - 44. * unit) >= .01 ||
                std::abs(firstPlay["height"].toDouble() - 44. * unit) >= .01 ||
                firstPlay["y"].toDouble() < metadataTop ||
                firstPlay["y"].toDouble() + firstPlay["height"].toDouble() > metadataBottom ||
                std::abs(playCenter - (metadataTop + metadataBottom) / 2.) > .5 * unit) {
                qCritical() << "Discovery play button left the centered metadata area";
                return false;
            }

            hud.action("mobile:discover-scroll:featured:-137.25");
            hud.action("mobile:discover-scroll:daily:-53.4");
            hud.action("mobile:discover-scroll:charts:-83.4");
            hud.draw(frame, width, 50.2);
            const auto draggedOffsets = hud.state()["discoverHorizontalOffsets"].toObject();
            hud.draw(frame, width, 50.3);
            const auto releasedOffsets = hud.state()["discoverHorizontalOffsets"].toObject();
            if (std::abs(draggedOffsets["featured"].toDouble() - 137.25) > .5 ||
                std::abs(draggedOffsets["daily"].toDouble() - 53.4) > .5 ||
                std::abs(draggedOffsets["charts"].toDouble() - 83.4) > .5 ||
                std::abs(releasedOffsets["featured"].toDouble() - draggedOffsets["featured"].toDouble()) >
                    .01 ||
                std::abs(releasedOffsets["daily"].toDouble() - draggedOffsets["daily"].toDouble()) > .01 ||
                std::abs(releasedOffsets["charts"].toDouble() - draggedOffsets["charts"].toDouble()) > .01) {
                qCritical() << "Discovery horizontal rails did not retain free scroll offsets";
                return false;
            }
            hud.action("mobile:discover-scroll:categories:-200");
            hud.draw(frame, width, 50.4);
            if (std::abs(hud.state()["discoverHorizontalOffsets"].toObject()["categories"].toDouble()) >
                .01) {
                qCritical() << "Discovery short category rail scrolled into empty space";
                return false;
            }

            hud.reduced = false;
            hud.draw(frame, width, 50.5);
            const auto firstCardY = [&] {
                return getHit(hud.hits, "discover:item:featured:0")["y"].toDouble();
            };
            const double beforeVerticalFlick = firstCardY();
            if (hud.flickCompactScroll(500. * unit, "categories") ||
                !hud.flickCompactScroll(-500. * unit, "featured")) {
                qCritical() << "Portrait discovery did not distinguish short and scrollable rails";
                return false;
            }
            hud.draw(frame, width, 50.57);
            const auto coastedOffsets = hud.state()["discoverHorizontalOffsets"].toObject();
            if (coastedOffsets["featured"].toDouble() >= releasedOffsets["featured"].toDouble() ||
                coastedOffsets["daily"] != releasedOffsets["daily"] || firstCardY() != beforeVerticalFlick ||
                !hud.stopCompactFlick()) {
                qCritical() << "Portrait discovery rail inertia affected another scroll target";
                return false;
            }
            hud.dragCompactScroll(20. * unit, {});
            hud.draw(frame, width, 50.6);
            const double afterDrag = firstCardY();
            if (afterDrag >= beforeVerticalFlick || !hud.flickCompactScroll(500. * unit, {})) {
                qCritical() << "Portrait discovery vertical drag did not start inertia";
                return false;
            }
            hud.draw(frame, width, 50.67);
            if (firstCardY() >= afterDrag ||
                hud.state()["discoverHorizontalOffsets"].toObject() != coastedOffsets) {
                qCritical() << "Portrait discovery vertical inertia changed the rail offsets";
                return false;
            }
            hud.reduced = true;
            hud.draw(frame, width, 50.7);
            if (hud.stopCompactFlick() || hud.flickCompactScroll(500. * unit, {})) {
                qCritical() << "Portrait discovery inertia ignored reduced motion";
                return false;
            }

            const QStringList expectedSections = {"featured", "daily",  "recommended", "artists",
                                                  "charts",   "albums", "categories",  "history"};
            QStringList seenSections;
            QJsonObject firstChart;
            QJsonObject secondChart;
            const auto collectSections = [&] {
                for (const auto &entry : hud.hits) {
                    const auto hit = entry.toObject();
                    const auto action = hit["action"].toString();
                    tabOrCategoryControls =
                        tabOrCategoryControls || action.startsWith("discover:tab:") ||
                        action.startsWith("mobile:discover-step:tabs:") || action == "discover:categories" ||
                        action.startsWith("discover:category-page:") || action == "discover:more";
                    if (!action.startsWith("discover:item:")) {
                        continue;
                    }
                    const auto parts = action.split(':');
                    const auto section = parts.value(2);
                    if (!seenSections.contains(section)) {
                        seenSections.append(section);
                    }
                    if (action == "discover:item:charts:0") {
                        firstChart = hit;
                    } else if (action == "discover:item:charts:1") {
                        secondChart = hit;
                    }
                }
            };
            for (int step = 0; step < 14 && !seenSections.contains("history"); ++step) {
                hud.draw(frame, width, 51 + step * .1);
                collectSections();
                hud.wheel(width / 2, 400, 0, 0, 220.);
            }
            if (!seenSections.contains("history")) {
                hud.wheel(width / 2, 400, 0, 0, 10000.);
                hud.draw(frame, width, 52.5);
                collectSections();
            }
            if (seenSections != expectedSections || firstChart.isEmpty() || secondChart.isEmpty() ||
                std::abs(firstChart["y"].toDouble() - secondChart["y"].toDouble()) > .01 ||
                firstChart["x"].toDouble() >= secondChart["x"].toDouble() || tabOrCategoryControls) {
                qCritical() << "Discovery single page missed a section or rendered charts vertically"
                            << seenSections;
                return false;
            }
            for (const auto &section : {QStringLiteral("history"), QStringLiteral("artists")}) {
                hud.action("mobile:" + section);
                seedDiscoverSections();
                hud.draw(frame, width, 52 + (section == "history" ? 0.1 : 0.2));
                if (!hasAction(hud.hits, "discover:item:" + section + ":0")) {
                    qCritical() << "Discovery entry did not focus its target section" << section;
                    return false;
                }
            }
            music->discover->sections.clear();
            hud.draw(frame, 1920, 53);
            hud.draw(frame, width, 53.1);
            if (music->discover->sections.isEmpty()) {
                qCritical() << "Discovery orientation switch did not load the compact sections";
                return false;
            }
            hud.wheel(width / 2, 400, 0, 0, -10000.);
            hud.draw(frame, width, 51.5);
            capture("discover-horizontal");
        }
        if (page == "search" &&
            (!hud.state()["compactInputVisible"].toBool() || hud.state()["inputWidth"].toDouble() <= 0)) {
            return false;
        }
        if (page == "player") {
            if (!hasAction(hud.hits, "mobile:queue-modes")) {
                return false;
            }
            hud.action("mobile:queue-modes");
            hud.draw(frame, width, 50);
            for (const QString &mode : {QString("off"), QString("all"), QString("one"), QString("shuffle")}) {
                if (!hasAction(hud.hits, "player:mode:" + mode)) {
                    return false;
                }
            }
            if (!hasAction(hud.hits, "player:clear") || !hasAction(hud.hits, "player:queue:0") ||
                !hasAction(hud.hits, "player:remove:1") || hasAction(hud.hits, "player:remove:0")) {
                return false;
            }
            const auto seek = hud.state()["seek"].toObject();
            if (seek["width"].toDouble() <= 0) {
                return false;
            }
            const auto before = hud.commands;
            hud.wheel(width / 2, 1040, -120);
            hud.draw(frame, width, 50);
            if (hud.commands != before) {
                return false;
            }
            hud.wheel(width / 2, 650, -120, 1, 128);
            hud.draw(frame, width, 50);
            if (hud.commands == before || !validHits()) {
                return false;
            }
        }
        hud.closeModal();
        hud.draw(frame, 1920, 100);
    }
    hud.draw({{"mode", "detail"}, {"detail", 1}}, width, 100);
    capture("song");
    const auto queueSong = getHit(hud.hits, "player:open");
    hud.action("mobile:song-options");
    hud.draw({{"mode", "detail"}, {"detail", 1}}, width, 100);
    const auto enqueue = getHit(hud.hits, "music:enqueue");
    if (enqueue.isEmpty()) {
        return false;
    }
    const auto queueItems = music->player.queue.items();
    const int queueIndex = music->player.queue.index();
    hud.action(enqueue["action"].toString());
    hud.draw({{"mode", "detail"}, {"detail", 1}}, width, 100);
    if (!hasHudText(hud, "已加入播放队列") || getHit(hud.hits, "player:open") != queueSong ||
        hasAction(hud.hits, "music:enqueue")) {
        qCritical() << "Compact song options did not confirm the queue action at the unchanged queue entry";
        return false;
    }
    capture("queue-feedback-mobile");
    music->player.queue.replace(queueItems);
    music->player.queue.select(queueIndex);
    const auto modeSong = getHit(hud.hits, "player:mode");
    const auto lyricsSong = getHit(hud.hits, "player:lyrics");
    const auto prevSong = getHit(hud.hits, "player:prev");
    const auto toggleSong = getHit(hud.hits, "player:toggle");
    const auto nextSong = getHit(hud.hits, "player:next");
    if (!validHits()) {
        return false;
    }
    for (const auto &route : {"player:prev", "player:toggle", "player:next", "player:mode", "player:open",
                              "player:lyrics", "music:like"}) {
        if (!hasAction(hud.hits, route)) {
            qCritical() << "Full player dropped a control" << route;
            return false;
        }
    }
    if (hud.state()["commentsAvailable"].toBool() && !hasAction(hud.hits, "music:comments")) {
        qCritical() << "Available comments entry was not exposed in the bottom function row";
        return false;
    }
    if (hasAction(hud.hits, "home") || hud.state()["seek"].toObject().isEmpty()) {
        return false;
    }
    if (!hud.state()["volume"].isNull()) {
        qCritical() << "Song HUD retained the removed volume slider";
        return false;
    }
    for (const auto &value : hud.commands) {
        const auto op = value.toArray();
        if (op[0] == "image") {
            return false;
        }
        if (op[0] == "fill" && op[3].toDouble() < 491.99 && op[5].toDouble() > 50) {
            qCritical() << "Full player obscured the live scene";
            return false;
        }
    }
    const auto originalPlaying = music->player.current;
    music->player.current = song(20);
    hud.draw({{"mode", "detail"}, {"detail", 1}}, width, 100);
    if (!hasAction(hud.hits, "music:play") || !hud.state()["seek"].isNull()) {
        return false;
    }
    music->player.current = originalPlaying;
    music->player.lyrics.applyPlaybackSnapshot(
        {{"document", QJsonObject{{"lines", QJsonArray{QJsonObject{{"text", "第一句测试歌词"},
                                                                   {"translation", "第一句译文"},
                                                                   {"startMs", 0}},
                                                       QJsonObject{{"text", "第二句测试歌词"},
                                                                   {"translation", "第二句译文"},
                                                                   {"startMs", 5000}}}}}},
         {"index", 0},
         {"status", "ready"}});
    hud.action("player:lyrics");
    hud.draw({{"mode", "detail"}, {"detail", 1}}, width, 100);
    capture("lyrics");
    bool opaqueLyricsBackground = false;
    for (const auto &value : hud.commands) {
        const auto op = value.toArray();
        if (op[0] == "fill" && op[2] == 0 && op[3] == 0 && op[4] == 393 &&
            std::abs(op[5].toDouble() - 852) < .01 && op[1].toArray()[3] == 1) {
            opaqueLyricsBackground = true;
        }
    }
    for (const auto &value : hud.hits) {
        if (value.toObject()["y"].toDouble() < 60 * width / 393 - .01) {
            qCritical() << "Lyrics control entered the Dynamic Island area";
            return false;
        }
    }
    if (opaqueLyricsBackground || !hasAction(hud.hits, "back") ||
        !hasAction(hud.hits, "mobile:song-options") || hud.state()["playerBounds"].isNull() ||
        hud.state()["playerModeProgress"].toDouble() < .99 || !validHits()) {
        return false;
    }
    if (hud.state()["lyricsControlsTop"].toDouble() <= 0) {
        qCritical() << "Lyrics controls top was not published for the backdrop";
        return false;
    }
    bool firstLyricVisible = false;
    for (const auto &value : hud.commands) {
        const auto op = value.toArray();
        if (op[0] == "text" && op[1].toString() == "第一句测试歌词") {
            firstLyricVisible = true;
        }
    }
    if (!firstLyricVisible) {
        qCritical() << "Lyrics content missing after entering the shared player page";
        return false;
    }
    const auto sameHit = [](const QJsonObject &left, const QJsonObject &right) {
        return left["x"] == right["x"] && left["y"] == right["y"] && left["width"] == right["width"] &&
               left["height"] == right["height"];
    };
    if (!sameHit(prevSong, getHit(hud.hits, "player:prev")) ||
        !sameHit(toggleSong, getHit(hud.hits, "player:toggle")) ||
        !sameHit(nextSong, getHit(hud.hits, "player:next")) ||
        !sameHit(modeSong, getHit(hud.hits, "player:mode")) ||
        !sameHit(queueSong, getHit(hud.hits, "player:open")) ||
        !sameHit(lyricsSong, getHit(hud.hits, "player:lyrics"))) {
        qCritical() << "Shared player controls moved when entering lyrics";
        return false;
    }
    const auto lyricCommand = [&](const char *operation, const QString &line) {
        for (const auto &value : hud.commands) {
            const auto command = value.toArray();
            if (command[0] == QLatin1String(operation) && command[1] == line) {
                return command;
            }
        }
        return QJsonArray();
    };
    const auto followingLine = lyricCommand("blur-text", "第二句测试歌词");
    if (followingLine.isEmpty() || lyricCommand("blur-text", "第二句译文").isEmpty() ||
        hasAction(hud.hits, "player:lyrics-follow")) {
        qCritical() << "Compact lyrics did not blur upcoming lines while following";
        return false;
    }
    const auto lyricViewportTop = hud.state()["lyricsContentTop"].toDouble();
    hud.wheel(200, lyricViewportTop + 32 * unit, -120, 1);
    hud.draw({{"mode", "detail"}, {"detail", 1}}, width, 100.1);
    const auto browsingLine = lyricCommand("text", "第二句测试歌词");
    if (browsingLine.isEmpty() || lyricCommand("text", "第二句译文").isEmpty() ||
        browsingLine[7].toArray()[3].toDouble() <= followingLine[7].toArray()[3].toDouble() ||
        !hasAction(hud.hits, "player:lyric-line:1") || hasAction(hud.hits, "player:lyrics-follow")) {
        qCritical() << "Compact lyrics browsing should show legible, seekable lines without a follow button";
        return false;
    }
    hud.lyricsControlsVisible = false;
    hud.m_lyricsControlsMotion.set(false, 100.2, true);
    hud.draw({{"mode", "detail"}, {"detail", 1}}, width, 100.2);
    if (hud.state()["lyricsControlsOpacity"].toDouble() > .01 ||
        hasAction(hud.hits, "player:lyrics-follow") || !validHits()) {
        qCritical() << "Compact lyrics with controls hidden should not show a follow button";
        return false;
    }
    music->player.lyrics.index = 1;
    hud.draw({{"mode", "detail"}, {"detail", 1}}, width, 100.3);
    music->player.lyrics.index = 0;
    hud.draw({{"mode", "detail"}, {"detail", 1}}, width, 100.4);
    music->player.lyrics.index = 1;
    hud.draw({{"mode", "detail"}, {"detail", 1}}, width, 100.5);
    bool lastLineAtTop = false;
    const double lyricsTop = hud.state()["lyricsContentTop"].toDouble() * 393. / width;
    for (const auto &value : hud.commands) {
        const auto op = value.toArray();
        if (op[0] == "text" && op[1].toString() == "第二句测试歌词" &&
            std::abs(op[3].toDouble() - (lyricsTop + 32.)) < .5) {
            lastLineAtTop = true;
        }
    }
    if (!lastLineAtTop) {
        qCritical() << "Last active lyric did not stay near the lyric viewport top";
        return false;
    }
    hud.wheel(200, 400, -120, 1);
    hud.draw({{"mode", "detail"}, {"detail", 1}}, width, 102);
    if (!hasAction(hud.hits, "player:toggle") || !validHits()) {
        return false;
    }
    hud.action("player:lyrics");
    if (hud.lyricsMode || hud.frame.value("mode").toString() != "detail") {
        qCritical() << "Second lyrics button press did not exit lyrics presentation";
        return false;
    }
    for (const QString &kind : {QString("album"), QString("playlist"), QString("artist")}) {
        music->current =
            MusicData::item(kind, "42", kind == "artist" ? "塞壬唱片-MSR" : "音乐档案", "塞壬唱片-MSR");
        music->tracks = music->player.queue.items();
        hud.draw({{"mode", "detail"}, {"detail", 1}}, width, 100);
        capture(kind);
        if (!validHits()) {
            return false;
        }
        hud.wheel(width / 2, 700, -120, 1, 10000);
        hud.draw({{"mode", "detail"}, {"detail", 1}}, width, 101);
        if (!hasAction(hud.hits, "music:track:19")) {
            qCritical() << "Mobile collection lost tracks beyond the desktop viewport" << kind;
            return false;
        }
    }
    music->current = song(1);
    hud.openModal("saved");
    hud.draw(frame, width, 100);
    capture("mine");
    if (!hasAction(hud.hits, "music:collection:1")) {
        return false;
    }
    hud.action("music:collection:1");
    hud.draw(frame, width, 100);
    capture("liked");
    if (!hasAction(hud.hits, "mobile:play-liked")) {
        return false;
    }
    hud.action("mobile:mine");
    hud.draw(frame, width, 100);
    if (!hasAction(hud.hits, "music:collection:1")) {
        return false;
    }
    hud.openModal("player");
    music->player.current = music->player.queue.items().last().toObject();
    hud.draw(frame, width, 100);
    // 换页后当前尾曲也能作为第一条可见行，移除动作与播放动作保持分离。
    hud.closeModal();
    hud.draw(frame, width, 200);
    hud.openModal("player");
    hud.draw(frame, width, 200);
    if (!hasAction(hud.hits, "player:queue:19") || hasAction(hud.hits, "player:remove:19")) {
        return false;
    }
    hud.modal.clear();
    hud.draw({{"mode", "detail"}, {"viewer", true}, {"detail", 1}}, width, 200);
    if (!hasAction(hud.hits, "viewer:close") || !hasAction(hud.hits, "viewer:reset") || !validHits()) {
        return false;
    }
    hud.draw({{"mode", "boot"}}, width, 200);
    if (!hud.state()["playerBounds"].isNull()) {
        return false;
    }
    // 竖屏播放队列切歌只同步唱片选择，不强制进入详情；显式打开仍保留详情路由。
    music->frame = frame;
    hud.draw(frame, width, 210);
    QString requestedMode;
    const auto modeConnection =
        QObject::connect(music.get(), &MusicLibrary::modeRequested,
                         [&requestedMode](const QString &mode) { requestedMode = mode; });
    const auto nextTrack = music->player.queue.items().first().toObject();
    music->current = song(999);
    music->player.trackSelected(nextTrack);
    QObject::disconnect(modeConnection);
    if (music->current["id"] != nextTrack["id"] || requestedMode == "detail" ||
        music->frame["mode"] != "archive") {
        qCritical() << "Portrait track change unexpectedly opened song details";
        return false;
    }
    // 同一目录跨过八张唱片的物理列边界，页头仍须保持目录所属栏目。
    const int originLane = music->directory->parentLane;
    music->selectDirectory(9, "archive");
    hud.draw(frame, width, 220);
    bool sourceRetained = false;
    for (const auto &value : hud.commands) {
        const auto op = value.toArray();
        if (op[0] == "text" && op[3] == 76 && op[5] == "demibold") {
            sourceRetained = op[1] == music->columns.value(originLane);
        }
    }
    if (!sourceRetained || music->libraryIndex() != 9) {
        qCritical() << "Directory physical lane changed the active source tab";
        return false;
    }
    // 音乐来源属于设置，插件管理使用原有独立面板。
    hud.openModal("settings");
    hud.action("settings:category:sources");
    hud.draw(frame, width, 50);
    if (!validHits() || !hasAction(hud.hits, "provider:" + hudTestProvider()) ||
        !hasAction(hud.hits, "settings:index")) {
        qCritical() << "Portrait music sources lost provider cards or back";
        return false;
    }
    capture("provider");
    hud.openModal("plugins");
    hud.draw(frame, width, 50);
    if (!validHits()) {
        qCritical() << "Out-of-bounds mobile plugin target";
        return false;
    }
    capture("plugins");
    if (!hasAction(hud.hits, "plugin:refresh") || !hasAction(hud.hits, "close-modal")) {
        qCritical() << "Portrait plugin page lost refresh or back";
        return false;
    }
    qInfo()
        << "Responsive HUD design anchors, desktop round trip, mobile input, cards, queue and scroll passed";
    return true;
}
}

/** 验证普通切页保留内容与命中区，评论页拖动保留固定纸色底并按阈值关闭。 */
static bool checkResponsiveTransitions() {
    ResponsiveHudTransition transition;
    // 显式追加命令，避免单个嵌套数组的构造重载歧义。
    QJsonArray commands;
    commands.append(QJsonArray{"text", "archive"});
    QJsonArray hits{QJsonObject{{"action", "open"}}};
    transition.apply(commands, hits, "archive", 10, 1080, false);
    commands = {};
    commands.append(QJsonArray{"text", "detail"});
    const auto expectedCommands = commands;
    const auto expectedHits = hits;
    transition.apply(commands, hits, "detail", 11, 1080, false);
    if (commands != expectedCommands || hits != expectedHits) {
        qCritical() << "Tab switch lost its content or actions";
        return false;
    }
    commands = {};
    commands.append(QJsonArray{"text", "comments"});
    const QJsonArray background{"fill", "paper", 0, 0, 1080, 1080};
    transition.apply(commands, hits, "comments", 12, 1080, false, ResponsiveHudTransition::ScenePage::Other,
                     0, background);
    bool oldDetailVisible = false;
    bool newCommentsVisible = false;
    for (const auto &value : commands) {
        const auto op = value.toArray();
        if (op[0] != "text") {
            continue;
        }
        oldDetailVisible |= op[1].toString() == "detail";
        newCommentsVisible |= op[1].toString() == "comments";
    }
    if (oldDetailVisible || !newCommentsVisible || commands.first().toArray() != background) {
        qCritical() << "Opening comments lost its page content or fixed paper background";
        return false;
    }
    transition.drag(40);
    if (transition.release()) {
        qCritical() << "Short comments drag unexpectedly dismissed the page";
        return false;
    }
    transition.drag(120);
    if (!transition.release()) {
        qCritical() << "Long comments drag did not request dismissal";
        return false;
    }
    return true;
}

namespace {
/** 评论页只读模型：验证两端入口、排序、展开、楼层与续载命中，不访问网络。 */
bool checkSongComments(const QString &root, Glyphs &glyphs, const QJsonObject &content) {
    const auto provider = CommentsController::commentsProvider("siren");
    if (provider.isEmpty()) {
        return true;
    }
    Host host(root, true);
    std::unique_ptr<MusicLibrary> music(createTestMusicLibrary(&host, provider, content));
    auto track = music->current;
    track["provider"] = provider;
    track["id"] = "186016";
    track["kind"] = "song";
    track["title"] = "晴天";
    track["artist"] = "周杰伦";
    music->current = track;
    music->provider = provider;
    music->api.provider = provider;
    auto &comments = music->comments;
    comments.status = "ready";
    comments.sort = "hot";
    comments.total = 42;
    comments.hasMore = true;
    comments.sourceLabel = "生魂灵 / 塞壬唱片-MSR";
    const auto comment = [](QString id, QString nickname, QString text, int likes, int replyCount,
                            QJsonArray inlineReplies = QJsonArray{}) {
        return QJsonObject{{"id", id},
                           {"content", text},
                           {"nickname", nickname},
                           {"avatarUrl", ""},
                           {"time", double(QDateTime::currentMSecsSinceEpoch() - 2 * 86400000)},
                           {"likedCount", likes},
                           {"replyCount", replyCount},
                           {"expanded", false},
                           {"replies", QJsonArray{}},
                           {"repliesExpanded", false},
                           {"repliesHasMore", false},
                           {"repliesLoading", false},
                           {"repliesTime", ""},
                           {"inlineReplies", inlineReplies}};
    };
    QString longText;
    for (int index = 0; index < 18; ++index) {
        longText += QStringLiteral("这是一段用于验证换行与展开的评论内容。");
    }
    const QJsonArray inlineReply{QJsonObject{{"id", "r1"},
                                             {"nickname", "远航"},
                                             {"content", "像是把夜空慢慢点亮。"},
                                             {"time", 0.0}}};
    comments.items = {comment("1", "青空来信", longText, 128, 0),
                      comment("2", "夜航记录", "喜欢层层铺开的弦乐，也喜欢最后留下的那一点点余韵。", 76,
                              3, inlineReply),
                      comment("3", "四月的声音", "把这一首放进了夜晚的播放列表。", 23, 0),
                      comment("4", "远方", "第二段评论。", 8, 0),
                      comment("5", "信号", "第三段评论。", 5, 0),
                      comment("6", "档案", "第四段评论。", 2, 0)};
    HudSceneActions scene;
    scene.mode = [](QString) {};
    scene.pointer = [](QString, double, double, double) {};
    NativeHud hud(&host, &glyphs, music.get(), scene);
    hud.reduced = true;
    hud.tab = "comments";
    hud.commentsReturnTab = "overview";
    hud.commentsMode = true;
    hud.commentsTrackKey = CommentsController::trackKey(track);
    const QJsonObject frame{{"mode", "detail"}, {"detail", 1}, {"selected", 0}};
    hud.draw(frame, 1920, 50);
    bool ok = true;
    const auto require = [&](bool passed, const char *name) {
        if (!passed) {
            qCritical() << "Song comments check failed:" << name;
            ok = false;
        }
    };
    require(hud.commentsMode, "desktop mode");
    require(hasAction(hud.hits, "comments:close"), "close hit");
    require(hasAction(hud.hits, "comments:sort:new"), "sort hit");
    require(hasAction(hud.hits, "comments:expand:1"), "expand hit");
    require(hasAction(hud.hits, "comments:replies:2"), "replies hit");
    require(hasAction(hud.hits, "comments:load-more"), "more hit");
    // 滚动只改变视口位置，不能反过来缩短内容总高度，否则续载时会反复夹回。
    const auto stableContentHeight = hud.commentsContentBottom;
    hud.wheel(1400, 500, 0, 2);
    hud.draw(frame, 1920, 51);
    require(hud.commentsScroll > 0 && hud.commentsContentBottom + 1 >= stableContentHeight,
            "stable scroll range");
    hud.commentsScroll = 0;
    hud.draw(frame, 1920, 52);
    const auto captureRoot = qEnvironmentVariable("RHINE_HUD_CAPTURE_DIR");
    const auto capture = [&](const QString &name, int width, int height, double scale) {
        if (captureRoot.isEmpty()) {
            return;
        }
        QDir().mkpath(captureRoot);
        QImage image(width, height, QImage::Format_ARGB32_Premultiplied);
        image.fill(QColor("#eeece4"));
        QPainter painter(&image);
        if (scale != 1.) {
            painter.scale(scale, scale);
        }
        glyphs.commands(painter, hud.commands, [&host](QString key) { return host.image(key); });
        painter.end();
        image.save(captureRoot + "/" + name + ".png");
    };
    capture("comments-desktop", 1920, 1080, 1.);
    hud.reduced = false;
    const QString discMarker = "DRAG TO INSPECT";
    hud.action("comments:close");
    hud.draw(frame, 1920, 53.);
    hud.draw(frame, 1920, 53.12);
    require(!hasHudText(hud, "青空来信") && !hasAction(hud.hits, "comments:close"),
            "closes comment page without a crossfade");
    require(hudTextOpacity(hud.commands, discMarker) == 1., "keeps song detail visible while closing comments");
    hud.commentsMode = true;
    hud.tab = "comments";
    hud.draw(frame, 1920, 54.);
    hud.draw(frame, 1920, 54.12);
    require(hasHudText(hud, "青空来信") && hasAction(hud.hits, "comments:close"),
            "opens comment page without a crossfade");
    require(hudTextOpacity(hud.commands, discMarker) == 1., "keeps song detail visible while opening comments");
    hud.reduced = true;
    hud.draw(frame, 393. * 1080 / 852, 60);
    require(hud.state()["compactLayout"].toBool(), "mobile layout");
    require(hasAction(hud.hits, "music:comments-close"), "mobile close hit");
    require(hasAction(hud.hits, "comments:sort:new"), "mobile sort hit");
    require(hasAction(hud.hits, "comments:expand:1"), "mobile expand hit");
    require(hasAction(hud.hits, "comments:replies:2"), "mobile replies hit");
    capture("comments-mobile", 393, 852, 852. / 1080.);
    // 续载入口在评论列表末尾，滚到底后才会进入可点击视口。
    hud.wheel(196, 300, 0, std::nullopt, 4000.);
    hud.draw(frame, 393. * 1080 / 852, 61);
    require(hasAction(hud.hits, "comments:load-more"), "mobile more hit");
    capture("comments-mobile-bottom", 393, 852, 852. / 1080.);
    return ok;
}
}

namespace {
/** 固定回包覆盖塞壬匹配、热门/最新分页、楼层展开与去重，不访问网络。 */
bool checkCommentsController(const QString &root) {
    const auto provider = CommentsController::commentsProvider("siren");
    if (provider.isEmpty()) {
        return true;
    }
    Host host(root, true);
    host.interval = 1;
    int pages = 0;
    int floors = 0;
    int sortSeen = 0;
    QString idSeen;
    QString cursorSeen;
    const auto songCandidate = [](QString id, QString artist, QString album, int duration) {
        return QJsonObject{{"id", id},
                           {"title", "生魂灵"},
                           {"artist", artist},
                           {"artists", QJsonArray{QJsonObject{{"id", "1"}, {"name", artist}}}},
                           {"album", album},
                           {"duration", duration}};
    };
    const QJsonArray candidates{songCandidate("3457361994", "小心绪", "生魂灵", 162377),
                                songCandidate("3456704425", "塞壬唱片-MSR/Alec Justice", "时间啊，向前！OST",
                                              110561)};
    const auto comment = [](QString id, QString text) {
        return QJsonObject{{"id", id},
                           {"content", text},
                           {"nickname", "用户甲"},
                           {"time", 1700000000000.0},
                           {"likedCount", 7},
                           {"replyCount", 2},
                           {"inlineReplies", QJsonArray{}}};
    };
    host.fixture = [&](QString route, QJsonObject parameters) {
        const auto args = parameters["args"].toArray();
        if (route == "/native/" + provider + "/search") {
            return QJsonObject{
                {"body", QJsonObject{{"code", 200}, {"value", QJsonObject{{"items", candidates}}}}}};
        }
        if (route == "/native/" + provider + "/comments") {
            ++pages;
            idSeen = args.at(1).toString();
            sortSeen = args.at(2).toString() == "new" ? 3 : 2;
            cursorSeen = args.at(4).toString();
            const auto pageNo = args.at(3).toInt() + 1;
            const QJsonArray comments{pageNo == 1 ? comment("111", "第一页评论")
                                                  : comment("222", "第二页评论")};
            return QJsonObject{
                {"body", QJsonObject{{"code", 200},
                                     {"value", QJsonObject{{"comments", comments},
                                                           {"totalCount", 42},
                                                           {"hasMore", pageNo == 1},
                                                           {"cursor", "1700000000000"}}}}}};
        }
        if (route == "/native/" + provider + "/commentReplies") {
            ++floors;
            const QJsonArray replies{
                QJsonObject{{"id", "901"},
                            {"content", "楼层回复"},
                            {"nickname", "用户乙"},
                            {"time", 1700000000000.0},
                            {"replyTo", "用户甲"}}};
            return QJsonObject{
                {"body", QJsonObject{{"code", 200},
                                     {"value", QJsonObject{{"comments", replies},
                                                           {"hasMore", false},
                                                           {"time", "1700000000000"}}}}}};
        }
        return QJsonObject{{"body", QJsonObject{{"code", 200}}}};
    };
    CommentsController comments(&host);
    const auto wait = [](auto predicate) {
        QElapsedTimer elapsed;
        elapsed.start();
        while (!predicate() && elapsed.elapsed() < 6000) {
            QCoreApplication::processEvents();
            QThread::msleep(1);
        }
        return predicate();
    };
    const QJsonObject track{{"provider", "siren"},
                            {"kind", "song"},
                            {"id", "125025"},
                            {"title", "生魂灵"},
                            {"artist", "塞壬唱片-MSR"},
                            {"album", "时间啊，向前！"},
                            {"duration", 0}};
    comments.load(track);
    if (!wait([&] { return comments.status != "loading"; }) || comments.status != "ready" ||
        idSeen != "3456704425" || sortSeen != 2 || comments.items.size() != 1 || comments.total != 42 ||
        !comments.hasMore || !comments.sourceLabel.contains(QStringLiteral("塞壬"))) {
        qCritical() << "Comment controller failed siren matching or first page";
        return false;
    }
    comments.loadMore();
    if (!wait([&] { return comments.items.size() == 2; }) || comments.hasMore || comments.items.size() != 2) {
        qCritical() << "Comment controller failed hot pagination";
        return false;
    }
    comments.setSort("new");
    if (!wait([&] { return comments.status == "ready" && comments.items.size() == 1; }) || sortSeen != 3 ||
        comments.items.size() != 1) {
        qCritical() << "Comment controller failed newest sort";
        return false;
    }
    comments.loadMore();
    if (!wait([&] { return comments.items.size() == 2; }) || cursorSeen != "1700000000000") {
        qCritical() << "Comment controller failed cursor pagination";
        return false;
    }
    comments.toggleReplies("111");
    if (!wait([&] { return comments.items.at(0)["repliesExpanded"].toBool(); }) ||
        comments.items.at(0)["replies"].toArray().size() != 1 ||
        comments.items.at(0)["replies"].toArray().at(0).toObject()["replyTo"].toString() != "用户甲" ||
        floors != 1) {
        qCritical() << "Comment controller failed floor replies";
        return false;
    }
    comments.toggleReplies("111");
    comments.toggleReplies("111");
    if (comments.items.at(0)["replies"].toArray().size() != 1 || floors != 1 ||
        !comments.items.at(0)["repliesExpanded"].toBool()) {
        qCritical() << "Comment controller refetched an already loaded floor";
        return false;
    }
    comments.clear();
    return comments.status == "idle" && comments.items.isEmpty();
}

/** 桌面常驻列、发现和检索各自使用独立的浏览及播放上下文。 */
bool checkSearchStatusIsolation(const QString &root, Glyphs &glyphs, const QJsonObject &content) {
    Host host(root, true);
    MusicLibrary music(&host, content);
    music.provider = QStringLiteral("search-fixture");
    music.api.provider = music.provider;
    const auto accountNotice = QStringLiteral("账号验证暂不可用，已保留本机登录记录");
    const auto resultNotice = QStringLiteral("检索夹具结果");
    music.status = accountNotice;
    music.restoringAccount = true;

    QList<int> offsets;
    host.fixture = [&](QString route, QJsonObject parameters) {
        if (!route.endsWith("/search")) {
            return QJsonObject{{"body", QJsonObject{{"code", 404}}}};
        }
        const auto args = parameters["args"].toArray();
        const int start = args.at(2).toInt();
        offsets.append(start);
        if (args.at(0) == "fixture-failure") {
            return QJsonObject{{"body", QJsonObject{{"code", 500}, {"message", "fixture search failed"}}}};
        }
        QJsonArray items;
        for (int i = 1; i <= (start == 0 ? 8 : 1); ++i) {
            items.append(MusicData::item("song", QString::number(start + i), "Track", {}, music.provider));
        }
        return QJsonObject{{"body", QJsonObject{{"code", 200},
                         {"value", QJsonObject{{"items", items}, {"rawCount", items.size()}, {"total", 9},
                                               {"more", start == 0}, {"notice", resultNotice}}}}}};
    };
    NativeHud hud(&host, &glyphs, &music, {});
    hud.openModal("search");
    const QJsonObject frame{{"mode", "archive"}, {"selected", 0}, {"viewer", false}};
    const auto containsText = [&](const QString &value) {
        return std::any_of(hud.commands.cbegin(), hud.commands.cend(), [&value](const auto &command) {
            const auto entries = command.toArray();
            return entries.at(0) == "text" && entries.at(1).toString().contains(value);
        });
    };
    for (const double width : {1920., 760.}) {
        hud.draw(frame, width, 10.);
        if (containsText(accountNotice) || hud.state()["searchStatus"] == accountNotice) {
            qCritical() << "Search empty state showed account verification status" << width;
            return false;
        }
    }

    hud.setQuery("fixture-query");
    hud.setQuery("fixture-query", true);
    if (music.keyword != "fixture-query") {
        qCritical() << "Search submit waited for the typing debounce";
        return false;
    }
    const auto waitFor = [](const auto &predicate) {
        QElapsedTimer timer;
        timer.start();
        while (!predicate() && timer.elapsed() < 2500) {
            QCoreApplication::processEvents();
            QThread::msleep(1);
        }
        return predicate();
    };
    if (!waitFor([&] { return offsets == QList<int>{0} && !music.searchLoading; }) ||
        music.lists[0].size() != 8) {
        qCritical() << "Public search did not run while account verification was pending";
        return false;
    }
    hud.pageResults(1);
    if (!waitFor([&] { return offsets == QList<int>{0, 8} && !music.searchLoading; }) ||
        music.lists[0].size() != 9) {
        qCritical() << "Public search pagination was blocked by account verification";
        return false;
    }
    music.status = accountNotice;
    hud.draw(frame, 1920., 11.);
    if (music.sourceMessage(0) != resultNotice || !containsText(resultNotice) || containsText(accountNotice)) {
        qCritical() << "Account status overwrote completed search feedback";
        return false;
    }
    QElapsedTimer settle;
    settle.start();
    waitFor([&] { return settle.elapsed() >= 725; });
    if (offsets != QList<int>{0, 8}) {
        qCritical() << "Explicit search failed to cancel the queued typing submission" << offsets;
        return false;
    }

    hud.setQuery("fixture-failure", true);
    if (!waitFor([&] { return offsets.size() == 3 && !music.searchLoading; })) {
        return false;
    }
    music.status = accountNotice;
    hud.draw(frame, 1920., 12.);
    return containsText(QStringLiteral("检索失败")) && !containsText(accountNotice);
}

bool checkArchiveDetailsAndSortedPagination(const QString &root, const QJsonObject &content) {
    Host host(root, true);
    MusicLibrary music(&host, content);
    music.provider = music.api.provider = hudTestProvider();
    music.hasMore.fill(false);
    music.frame["mode"] = "archive";
    const auto album = MusicData::item("album", "301", "倒序专辑", {}, music.provider);
    const auto track = [&](int id) {
        auto value = song(id);
        value["provider"] = music.provider;
        return value;
    };
    const auto playlist = MusicData::item("playlist", "302", "在线歌单", {}, music.provider);
    music.lists[1] = {track(1)};
    music.lists[2] = {playlist};
    int playlistRequests = 0;
    host.fixture = [&](const QString &route, const QJsonObject &parameters) {
        QJsonArray items;
        if (route.endsWith("/detail") && parameters["args"].toArray().first().toObject()["id"] == "301") {
            items = {album, QJsonArray{track(1), track(2)}, QJsonArray{"1", "2", "3", "4"}};
        } else if (route.endsWith("/detail") &&
                   parameters["args"].toArray().first().toObject()["id"] == "302") {
            ++playlistRequests;
            items = {playlist, QJsonArray{track(5)}, QJsonArray{"5"}};
        } else if (route.endsWith("/songs")) {
            items = {track(3), track(4)};
        }
        return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", items}}}};
    };
    const auto waitFor = [](const auto &predicate) {
        QElapsedTimer timer;
        timer.start();
        while (!predicate() && timer.elapsed() < 3000) {
            QCoreApplication::processEvents();
            QThread::msleep(1);
        }
        return predicate();
    };
    music.setDesktopArchiveEnabled(true);
    if (music.archiveSourceLane() != 1 || !music.openArchiveCollection(playlist, false) ||
        !waitFor([&] { return music.current["id"] == "5"; }) || music.archiveSourceLane() != 2) {
        return false;
    }
    if (!music.openArchiveCollection(album, false, true) || !music.directoryLoading) {
        return false;
    }
    music.showDirectoryInfo();
    if (!waitFor([&] { return !music.directoryLoading; }) || !music.directoryInfo ||
        music.current["kind"] != "album" || music.tracks.size() != 2) {
        return false;
    }
    music.returnToDirectory();
    music.setDirectorySort("none", true);
    if (!music.archiveSelectTrack(1, false) || music.current["id"] != "1" ||
        !music.archiveMoveTrack(1, false) || !waitFor([&] { return music.current["id"] == "4"; })) {
        return false;
    }
    if (!music.openArchiveCollection(playlist, false) ||
        music.current["id"] != "5" || music.directoryLoading || playlistRequests != 1) {
        return false;
    }
    music.setDirectorySort("title", true);
    Glyphs glyphs(root);
    NativeHud hud(&host, &glyphs, &music, {});
    hud.draw(QJsonObject{{"mode", "archive"}}, 500, 1.);
    if (getHit(hud.hits, "mobile:playlist-sort")["label"] != QStringLiteral("歌名↓") ||
        !music.archiveSelectColumnAtPosition(0)) {
        return false;
    }
    return music.openArchiveCollection(playlist, true) &&
           music.player.current["id"] == "5" && playlistRequests == 1;
}

bool checkArchivePlaylistCache(const QString &root, const QJsonObject &content) {
    Host host(root, true);
    MusicLibrary music(&host, content);
    music.provider = music.api.provider = "archive-cache-fixture";
    music.uid = "cache-fixture";
    music.frame["mode"] = "archive";
    music.hasMore.fill(false);
    const auto track = [&](int id) {
        auto item = song(id);
        item["provider"] = music.provider;
        item["cover"] = "file:///rhine-offline/archive-cover.png";
        return item;
    };
    const auto playlist = [&](const QString &id) {
        auto item = MusicData::item("playlist", id, id, {}, music.provider);
        item["trackCount"] = 3;
        return item;
    };
    const auto fresh = playlist("fresh");
    const auto stale = playlist("stale");
    const auto paging = playlist("paging");
    const auto sameOrder = playlist("same-order");
    const auto coldFirst = playlist("cold-first");
    const auto coldSkipped = playlist("cold-skipped");
    const auto coldLast = playlist("cold-last");
    music.lists[1] = {track(1)};
    music.lists[2] = {fresh, stale, paging, sameOrder, coldFirst, coldSkipped, coldLast};
    auto session = music.sessionState();
    const auto now = QDateTime::currentMSecsSinceEpoch();
    const auto yesterday = now - 24 * 60 * 60 * 1000LL;
    session["archiveCollections"] = QJsonObject{
        {fresh["key"].toString(), QJsonObject{{"fetchedMs", now}, {"trackCount", 3}, {"detail", fresh},
                                              {"songs", QJsonArray{track(2)}}, {"ids", QJsonArray{"2"}}}},
        {stale["key"].toString(), QJsonObject{{"fetchedMs", yesterday}, {"trackCount", 1}, {"detail", stale},
                                              {"songs", QJsonArray{track(3)}}, {"ids", QJsonArray{"3"}}}},
        {paging["key"].toString(), QJsonObject{{"fetchedMs", yesterday}, {"trackCount", 3}, {"detail", paging},
                                               {"songs", QJsonArray{track(4), track(5)}},
                                               {"ids", QJsonArray{"4", "5", "6"}}}},
        {sameOrder["key"].toString(), QJsonObject{{"fetchedMs", yesterday}, {"trackCount", 3},
                                                  {"detail", sameOrder}, {"songs", QJsonArray{track(9)}},
                                                  {"ids", QJsonArray{"9", "10", "11"}}}}};
    if (!music.restoreSessionState(session)) {
        return false;
    }

    QStringList detailsRequested;
    QList<QJsonArray> pagesRequested;
    int staleStatus = 503;
    host.fixture = [&](const QString &route, const QJsonObject &params) {
        const auto args = params["args"].toArray();
        QJsonArray result;
        if (route.endsWith("/detail")) {
            auto item = args.at(0).toObject();
            const auto id = item["id"].toString();
            detailsRequested.append(id);
            if (id == "stale") {
                return QJsonObject{{"body", QJsonObject{{"code", staleStatus}, {"message", "夹具读取失败"}}}};
            }
            if (id == "paging") {
                // 校验在途时允许按旧快照补页。新顺序生效后，旧页响应不得覆盖它。
                music.loadDirectoryPage();
                result = {item, QJsonArray{track(5)}, QJsonArray{"5", "7"}};
            } else if (id == "same-order") {
                music.loadDirectoryPage();
                result = {item, QJsonArray{track(9), track(10)}, QJsonArray{"9", "10", "11"}};
            } else {
                result = {item, QJsonArray{track(8)}, QJsonArray{"8"}};
            }
        } else if (route.endsWith("/songs")) {
            const auto ids = args.at(0).toArray();
            pagesRequested.append(ids);
            if (ids == QJsonArray{"6"}) {
                result = {track(6)};
            } else if (ids == QJsonArray{"7"}) {
                result = {track(7)};
            } else if (ids == QJsonArray{"10", "11"}) {
                result = {track(10), track(11)};
            }
        }
        return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", result}}}};
    };
    const auto waitFor = [](const auto &predicate) {
        QElapsedTimer timer;
        timer.start();
        while (!predicate() && timer.elapsed() < 3000) {
            QCoreApplication::processEvents();
            QThread::msleep(1);
        }
        return predicate();
    };
    music.setDesktopArchiveEnabled(true);
    if (!music.sessionState()["archiveCollections"].toObject().contains(stale["key"].toString()) ||
        !music.openArchiveCollection(stale, true) || music.directoryLoading || music.current["id"] != "3" ||
        music.player.current["id"] != "3" ||
        !music.openArchiveCollection(fresh, false) || music.directoryLoading || music.current["id"] != "2" ||
        !music.openArchiveCollection(paging, false) || music.current["id"] != "4" ||
        music.directoryLoading || !detailsRequested.isEmpty() || !music.archiveSelectTrack(1, false)) {
        qCritical() << "Archive snapshots did not restore or play immediately" << detailsRequested;
        return false;
    }
    if (!waitFor([&] { return !pagesRequested.isEmpty(); }) ||
        detailsRequested != QStringList{"paging"} || pagesRequested != QList<QJsonArray>{QJsonArray{"6"}} ||
        music.directoryLoading || music.current["id"] != "5" || music.player.current["id"] != "3" ||
        music.libraryItems() != QJsonArray{track(5)} || music.directory->ids != QJsonArray{"5", "7"} ||
        !music.archiveSelectTrack(1, false) || !waitFor([&] { return music.current["id"] == "7"; })) {
        qCritical() << "Archive playlist refresh did not isolate the old page" << detailsRequested
                    << pagesRequested << music.directoryLoading << music.current["id"];
        return false;
    }

    if (!music.openArchiveCollection(sameOrder, false) ||
        !waitFor([&] { return music.libraryItems().size() == 3; }) ||
        music.directoryLoading || music.directory->cursor != 3) {
        qCritical() << "Archive refresh advanced the pagination cursor twice" << pagesRequested;
        return false;
    }
    if (!music.openArchiveCollection(stale, false) || music.current["id"] != "3" ||
        !waitFor([&] { return music.status.startsWith("读取失败"); }) ||
        music.current["id"] != "3" || music.directoryLoading ||
        detailsRequested != QStringList{"paging", "same-order", "stale"}) {
        qCritical() << "A temporary refresh failure discarded the archive snapshot" << detailsRequested;
        return false;
    }
    staleStatus = 403;
    if (!music.openArchiveCollection(fresh, false) || !music.openArchiveCollection(stale, false) ||
        !waitFor([&] { return music.libraryItems().isEmpty(); }) ||
        music.sessionState()["archiveCollections"].toObject().contains(stale["key"].toString())) {
        qCritical() << "A denied playlist retained its archive snapshot" << detailsRequested;
        return false;
    }
    const bool loadedLatest = music.openArchiveCollection(coldFirst, false) && music.directoryLoading &&
        music.openArchiveCollection(coldSkipped, false) && music.directoryLoading &&
        music.openArchiveCollection(coldLast, false) && music.directoryLoading &&
        waitFor([&] { return music.current["id"] == "8" && !music.directoryLoading; });
    const QStringList expected{"paging", "same-order", "stale", "stale", "cold-first", "cold-last"};
    if (!loadedLatest || detailsRequested != expected) {
        qCritical() << "Archive loaded a superseded selection or missed the final selection"
                    << detailsRequested;
        return false;
    }
    return true;
}

bool checkDesktopArchiveColumns(const QString &root, Glyphs &glyphs, const QJsonObject &content) {
    Host host(root, true);
    MusicLibrary music(&host, content);
    music.provider = hudTestProvider();
    music.api.provider = music.provider;
    music.uid = "archive-fixture";
    music.hasMore.fill(false);
    const auto makeTrack = [&](int id) {
        auto value = song(id);
        value["provider"] = music.provider;
        return value;
    };
    const QJsonArray tracks{makeTrack(1), makeTrack(2), makeTrack(3)};
    const auto saved = MusicData::item("playlist", "10", "常驻歌单", "", music.provider);
    const auto discovered = MusicData::item("playlist", "11", "发现歌单", "", music.provider);
    const auto nextDiscovery = MusicData::item("playlist", "12", "另一个发现歌单", "", music.provider);
    music.lists[0] = tracks;
    music.lists[1] = tracks;
    music.lists[2] = {saved};
    music.lists[3] = {saved};
    music.lists[4] = {};
    music.player.current = tracks.first().toObject();
    music.player.queue.replace(tracks);
    music.frame["mode"] = "archive";
    int pageRequests = 0;
    QStringList overviewRequests;
    host.fixture = [&](QString route, QJsonObject parameters) {
        if (route.endsWith("/detail")) {
            const auto item = parameters["args"].toArray().first().toObject();
            const int id = item["id"].toString().toInt();
            if (item["kind"] == "playlist" && id >= 13 && id <= 17) {
                overviewRequests.append(item["id"].toString());
            }
            QJsonArray ids{"1", "2", "3"};
            if (item["id"] == "12") {
                ids.append("unavailable");
            }
            QJsonValue value = QJsonArray{item, tracks, ids};
            return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", value}}}};
        }
        if (route.endsWith("/songs")) {
            ++pageRequests;
            return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", QJsonArray{}}}}};
        }
        return QJsonObject{{"body", QJsonObject{{"code", 404}, {"message", "fixture"}}}};
    };
    int playRequests = 0;
    QObject::connect(&music.player, &MusicPlayer::playbackStarting, &music,
                     [&] { ++playRequests; });
    music.setDesktopArchiveEnabled(true);
    const auto waitFor = [](const auto &predicate) {
        QElapsedTimer timer;
        timer.start();
        while (!predicate() && timer.elapsed() < 3000) {
            QCoreApplication::processEvents();
            QThread::msleep(1);
        }
        return predicate();
    };
    if (!waitFor([&] { return music.archiveColumns().size() == 2 && music.current["id"] == "1"; }) ||
        !music.archiveSelectTrack(1, false) || !music.archiveMoveColumn(1) ||
        !music.archiveSelectColumnAtPosition(0) || music.current["id"] != "2" || playRequests != 0) {
        qCritical() << "Permanent columns did not flatten or remember their selected tracks";
        return false;
    }
    music.frame["mode"] = "detail";
    music.current = makeTrack(91);
    music.wantsSongDetails = true;
    music.lists[1].append(makeTrack(91));
    music.changed();
    if (!waitFor([&] { return music.libraryItems().size() == 4; }) ||
        music.current["id"] != "91" || !music.wantsSongDetails) {
        qCritical() << "Refreshing favorites replaced the song being inspected";
        return false;
    }
    music.frame["mode"] = "archive";
    music.lists[1] = tracks;
    music.changed();
    if (!waitFor([&] { return music.libraryItems().size() == tracks.size(); })) {
        return false;
    }
    if (!music.openArchiveCollection(discovered, false, true) ||
        !music.openArchiveCollection(nextDiscovery, false, true) ||
        music.archiveColumns().size() != 3 || music.archiveColumnPosition() != 4 ||
        music.libraryName() != nextDiscovery["title"].toString() || !music.archiveHasReturn() ||
        playRequests != 0) {
        qCritical() << "Discovery did not replace its remote column without playing";
        return false;
    }
    const QJsonArray result{tracks.at(2), tracks.at(0), tracks.at(1)};
    if (!music.openArchiveSnapshot("检索 · 曲目", result, result.at(1).toObject(), true) ||
        music.archiveColumns().size() != 4 || music.archiveColumnPosition() != 5 ||
        music.libraryItems() != result || music.archiveTrackIndex() != 1 || playRequests != 1 ||
        music.player.current["id"] != "1" || !music.archiveBack() || music.archiveColumnPosition() != 4 ||
        !music.archiveSelectColumnAtPosition(0) || music.current["id"] != "2" || playRequests != 1 ||
        !music.sessionState()["directories"].toArray().isEmpty()) {
        qCritical() << "Search did not jump and play its ordered snapshot or restore the origin";
        return false;
    }
    HudSceneActions scene;
    scene.mode = [](QString) {};
    scene.theme = [](bool) {};
    NativeHud hud(&host, &glyphs, &music, scene);
    const QJsonObject archive{{"mode", "archive"}, {"selected", 0}, {"detail", 1}, {"viewer", false}};
    const QJsonObject lyricsFrame{{"mode", "detail"}, {"selected", 0}, {"detail", 1}, {"viewer", false}};
    music.keyword = "第二次检索";
    music.lists[0] = result;
    hud.action("player:lyrics");
    hud.openModal("search");
    hud.draw(lyricsFrame, 1920, 52.0);
    hud.action("music:result:0:-1");
    if (!hud.lyricsMode || !music.followPlaybackForLyrics || hud.closing) {
        qCritical() << "An unavailable search result exited the lyrics page";
        return false;
    }
    if (!hasAction(hud.hits, "music:search-play:0:0")) {
        qCritical() << "Desktop search row has no direct playback action";
        return false;
    }
    hud.action("music:search-play:0:0");
    if (hud.lyricsMode || music.followPlaybackForLyrics || !hud.closing ||
        music.archiveColumns().size() != 4 || music.archiveColumnPosition() != 5 ||
        music.current["id"] != "3" || playRequests != 2) {
        qCritical() << "Direct search playback did not exit lyrics and replace the search snapshot";
        return false;
    }
    hud.modal.clear();
    hud.closing = false;
    hud.action("player:lyrics");
    hud.openModal("search");
    hud.draw(lyricsFrame, 1920, 53.0);
    hud.action("music:result:0:2");
    music.player.changed();
    if (hud.lyricsMode || music.followPlaybackForLyrics || !hud.closing ||
        !music.desktopArchiveViewing() || music.archiveColumnPosition() != 5 ||
        music.libraryItems() != result || music.archiveTrackIndex() != 2 || music.current["id"] != "2" ||
        music.directory->item["title"] != QStringLiteral("检索 · 第二次检索") || playRequests != 2) {
        qCritical() << "Selecting a search result did not exit lyrics and keep the selected archive track";
        return false;
    }
    hud.modal.clear();
    hud.closing = false;
    hud.action("music:play");
    if (music.player.current["id"] != "2" || playRequests != 3) {
        qCritical() << "Playing from the search playlist selected the wrong track";
        return false;
    }
    const auto elsewhere = MusicData::item("album", "999", "未收藏的专辑", "", music.provider);
    music.enterDirectory(elsewhere);
    if (music.desktopArchiveViewing() || !music.directoryInfo || music.current["id"] != "999") {
        qCritical() << "An unfavorited album bypassed its detail view";
        return false;
    }
    music.returnToDirectory();
    if (!music.desktopArchiveViewing() || music.archiveColumnPosition() != 5 ||
        music.current["id"] != "2" || playRequests != 3) {
        qCritical() << "Returning from an unfavorited album lost the active search column";
        return false;
    }
    if (!music.archiveMoveColumn(1) || music.archiveColumnPosition() != 0 ||
        !music.archiveMoveColumn(-1) || music.archiveColumnPosition() != 5 || playRequests != 3) {
        qCritical() << "Archive columns did not wrap across the temporary column gap";
        return false;
    }
    if (!music.archiveCommitTrackTarget(3, false) || music.archiveTrackIndex() != 0 ||
        !music.archiveMoveTrack(-1, false) || music.archiveTrackIndex() != 2 ||
        music.archiveCommitTrackTarget(8, true) || playRequests != 3) {
        qCritical() << "Archive tracks did not wrap silently to the selected track";
        return false;
    }
    if (!music.archiveMoveColumn(-1) || music.archiveColumnPosition() != 4 ||
        !waitFor([&] { return music.libraryItems().size() == 3; }) || !music.archiveTrackHasMore() ||
        !music.archiveMoveTrack(-1, false) || music.archiveTrackIndex() != 2 || pageRequests != 0 ||
        !music.archiveMoveTrack(1, true) ||
        !waitFor([&] { return music.archiveTrackIndex() == 0 && playRequests == 4; }) ||
        music.archiveTrackHasMore() || pageRequests != 1) {
        qCritical() << "Archive track looping did not page and wrap exactly once at the forward edge";
        return false;
    }
    hud.draw(archive, 1920, 55.);
    const auto hasText = [&](const QString &name) {
        return std::any_of(hud.commands.cbegin(), hud.commands.cend(), [&](const QJsonValue &value) {
            const auto command = value.toArray();
            return command.at(0) == "text" && command.at(1) == name;
        });
    };
    if (!hasText("孤星模式") || !hasText("Tab") || hasAction(hud.hits, "archive:tab-mode") ||
        hasAction(hud.hits, "column-next")) {
        qCritical() << "Archive keycap must use Tab without a clickable button or legacy controls";
        return false;
    }
    const int started = playRequests;
    hud.key("ArrowDown", false);
    if (music.archiveTrackIndex() != 1 || playRequests != started) {
        qCritical() << "Keyboard browsing started playback with the direct-play preference off";
        return false;
    }
    hud.key("ArrowUp", false);
    hud.key("Enter", false);
    if (music.archiveTrackIndex() != 0 || playRequests != started) {
        qCritical() << "Enter did not respect the detail autoplay preference";
        return false;
    }
    host.preferenceChanged("archive-track-key-action", "play");
    hud.skipDetailOnSwitch = true;
    hud.key("PageDown", false);
    const bool pageDown = music.archiveTrackIndex() == 2;
    hud.key("PageUp", false);
    const bool pageUp = music.archiveTrackIndex() == 0;
    hud.key("ArrowUp", false);
    const bool previous = music.archiveTrackIndex() == 2;
    hud.key("ArrowDown", false);
    if (!pageDown || !pageUp || !previous || music.archiveTrackIndex() != 0 ||
        playRequests != started + 4) {
        qCritical() << "Archive keyboard paging or single-track playback did not wrap";
        return false;
    }
    hud.skipDetailOnSwitch = false;
    auto zoom = archive;
    zoom["archiveOverview"] = .4;
    hud.draw(zoom, 1920, 55.1);
    const bool translated = std::any_of(hud.commands.cbegin(), hud.commands.cend(), [](const QJsonValue &value) {
        const auto command = value.toArray();
        return command.at(0) == "translate" && command.at(1).toDouble() < -1;
    });
    zoom["archiveOverview"] = 1.;
    hud.setArchiveOverviewSelection(music.archiveColumnPosition());
    hud.draw(zoom, 1920, 55.2);
    if (!translated || hasText("Tab") || hasText("选择歌单") || hasAction(hud.hits, "settings") ||
        !hasText("选择专辑") || !hasAction(hud.hits, "archive:overview:albums") ||
        !hasAction(hud.hits, "archive:overview:playlists") || !hasText("← 返回") || !hasAction(hud.hits, "archive:overview:cancel") ||
        !hasAction(hud.hits, "archive:overview:confirm") || hasAction(hud.hits, "archive:overview:panel") ||
        hasAction(hud.hits, "archive:overview:select:" + QString::number(music.archiveColumnPosition()))) {
        qCritical() << "Archive HUD did not remove the 2D right-hand index list or keep overview actions";
        return false;
    }
    hud.setArchiveOverviewSelection(std::nullopt);

    auto collections = music.lists[2];
    for (const auto id : {"13", "14", "15", "16", "17"}) {
        collections.append(MusicData::item("playlist", id, id, "", music.provider));
    }
    music.lists[2] = collections;
    music.changed();
    if (!waitFor([&] { return music.archiveColumns().size() == 9; })) {
        return false;
    }
    const auto coldColumn = [&](int position) {
        const auto column = music.archiveColumns().at(position);
        return !column.loading && column.songs.isEmpty();
    };
    for (int position = 2; position <= 6; ++position) {
        if (!coldColumn(position)) {
            qCritical() << "Idle archive fetched a collection without opening or previewing it";
            return false;
        }
    }
    const auto processFor = [&](int milliseconds) {
        QElapsedTimer timer;
        timer.start();
        waitFor([&] { return timer.elapsed() >= milliseconds; });
    };
    for (const int position : {2, 4, 5}) {
        music.prefetchArchiveOverview(position);
        music.changed();
        processFor(120);
    }
    if (!overviewRequests.isEmpty() || !coldColumn(2) || !coldColumn(3) || !coldColumn(4) ||
        !coldColumn(5) || !coldColumn(6)) {
        qCritical() << "Brief preview positions triggered archive fetches" << overviewRequests;
        return false;
    }
    const int originalPosition = music.archiveColumnPosition();
    if (!music.archiveSelectColumnAtPosition(6) || !music.archiveColumns().at(6).loading ||
        !waitFor([&] { return !music.archiveColumns().at(6).loading; }) ||
        !music.archiveSelectColumnAtPosition(originalPosition)) {
        qCritical() << "Confirming a column did not start its request without the preview dwell";
        return false;
    }
    // Cancel a new, unconfirmed preview as well. Neither old preview may enqueue any neighbours.
    music.prefetchArchiveOverview(5);
    music.prefetchArchiveOverview(std::nullopt);
    processFor(340);
    if (overviewRequests != QStringList{QStringLiteral("17")} || !coldColumn(5)) {
        qCritical() << "An abandoned preview still requested a collection" << overviewRequests;
        return false;
    }
    music.prefetchArchiveOverview(3);
    if (!waitFor([&] { return !coldColumn(2) && !coldColumn(3) && !coldColumn(4) &&
                             !music.archiveColumns().at(4).loading; }) ||
        !coldColumn(5) || overviewRequests != QStringList{"17", "14", "13", "15"}) {
        qCritical() << "Settled preview did not fetch only focus and adjacent columns" << overviewRequests;
        return false;
    }
    music.prefetchArchiveOverview(std::nullopt);

    const QJsonObject detail{{"mode", "detail"}, {"selected", 0}, {"detail", 1}, {"viewer", false}};
    music.frame = detail;
    hud.draw(detail, 1920, 56.);
    const int detailColumn = music.archiveColumnPosition();
    const int detailPlayRequests = playRequests;
    hud.key("ArrowDown", false);
    if (music.current["id"] != "2" || music.player.current["id"] != "2" ||
        music.frame["mode"] != "detail" || playRequests != detailPlayRequests + 1) {
        qCritical() << "Down in song detail did not select, play, and stay in detail";
        return false;
    }
    hud.lyricsMode = true;
    hud.draw(detail, 1920, 56.1);
    hud.key("ArrowUp", false);
    if (!hud.lyricsMode || music.current["id"] != "1" || music.player.current["id"] != "1" ||
        music.frame["mode"] != "detail" || playRequests != detailPlayRequests + 2) {
        qCritical() << "Up in lyrics did not play the previous song while retaining lyrics mode";
        return false;
    }
    const auto playingFolder = music.directory;
    const auto otherSnapshot = makeTrack(97);
    if (!music.openArchiveSnapshot("Replaced discovery", {otherSnapshot}, otherSnapshot, false, true) ||
        !music.archiveCanReturnToPlaybackSource() || music.archiveSelectionIsPlaybackSource() ||
        !music.archiveReturnToPlaybackSource() || music.directory != playingFolder || music.current["id"] != "1") {
        qCritical() << "Returning to playback did not restore a replaced discovery column";
        return false;
    }

    music.frame = detail;
    hud.draw(detail, 1920, 56.2);
    hud.key("ArrowLeft", false);
    if (hud.lyricsMode || music.frame["mode"] != "archive" ||
        music.archiveColumnPosition() != detailColumn + 1 || playRequests != detailPlayRequests + 2) {
        qCritical() << "Left from lyrics did not return to the left collection without changing playback";
        return false;
    }
    hud.draw(archive, 1920, 56.3);
    hud.key("ArrowRight", false);
    if (music.archiveColumnPosition() != detailColumn || playRequests != detailPlayRequests + 2) {
        qCritical() << "Right in archive did not move back to the right collection without changing playback";
        return false;
    }
    music.frame = detail;
    music.current = saved;
    music.directoryInfo = true;
    music.followPlayback(makeTrack(92), false);
    if (music.current != saved || !music.directoryInfo) {
        qCritical() << "Automatic track advance replaced a playlist detail";
        return false;
    }
    music.followPlayback(makeTrack(92), true);
    if (music.current["id"] != "92" || music.directoryInfo || !music.desktopArchiveViewing() ||
        !music.directory || music.directory->item["key"] != "playback:queue") {
        qCritical() << "Explicit song detail outside the archive did not use a playback queue slot";
        return false;
    }

    music.archiveSelectColumnAtPosition(4);
    hud.draw(archive, 1920, 57.);
    host.preferenceChanged("archive-column-key-action", "play");
    const int beforeAlbum = playRequests;
    hud.key("ArrowLeft", false);
    if (!waitFor([&] { return playRequests == beforeAlbum + 1; }) ||
        music.archiveColumnPosition() != 5 || !music.archiveSelectionIsPlaybackSource() ||
        music.archiveTrackIndex() != 0 || music.player.current["id"] != "1") {
        qCritical() << "Album arrow did not start the first track of the newly loaded column";
        return false;
    }
    host.preferenceChanged("archive-track-key-action", "details");
    hud.key("ArrowDown", false);
    if (music.frame["mode"] != "detail" || music.current["id"] != "2" || playRequests != beforeAlbum + 1) {
        qCritical() << "Track details implicitly started playback";
        return false;
    }
    hud.draw(detail, 1920, 58.);
    host.preferenceChanged("archive-track-key-action", "preview");
    hud.key("ArrowDown", false);
    if (music.frame["mode"] != "archive" || music.current["id"] != "3" ||
        music.player.current["id"] != "1" || playRequests != beforeAlbum + 1) {
        qCritical() << "Track preview from details changed playback";
        return false;
    }
    const int originColumn = music.archiveColumnPosition();
    const auto discoveryPosition = int(music.archiveColumns().size()) - 3;
    const auto discovery = music.archiveColumns().at(discoveryPosition);
    const auto queue = music.player.queue.items();
    music.frame = detail;
    hud.draw(detail, 1920, 59.);
    hud.action("music:open-album");
    const auto albumColumn = music.archiveColumns().last();
    if (albumColumn.key != "archive:album" || albumColumn.kind != "album" ||
        albumColumn.position != music.archiveColumnPosition() || music.frame["mode"] != "archive" ||
        !waitFor([&] { return !music.directoryLoading && music.libraryItems() == tracks; }) ||
        music.directory->item["id"] != "42" || music.player.queue.items() != queue ||
        playRequests != beforeAlbum + 1 || music.archiveColumns().at(discoveryPosition).songs != discovery.songs) {
        qCritical() << "Opening a song album did not use a separate archive column with a return path";
        return false;
    }
    hud.draw(archive, 1920, 59.1);
    const auto albumInfo = getHit(hud.hits, "music:directory-info");
    if (albumInfo["x"] != 59 || albumInfo["label"] != "查看专辑详情" ||
        getHit(hud.hits, "archive:play-selection")["label"] != "播放该专辑") {
        return false;
    }
    hud.action(albumInfo["action"].toString());
    if (!music.directoryInfo || music.current["kind"] != "album" || music.current["id"] != "42" ||
        playRequests != beforeAlbum + 1 || music.player.queue.items() != queue) {
        qCritical() << "The archive album link should open its details without starting playback";
        return false;
    }
    music.returnToDirectory();
    if (!music.archiveBack() || music.archiveColumnPosition() != originColumn || music.current["id"] != "3") {
        return false;
    }
    return true;
}

/** 开启“切歌不打开详情”后不定位无关列表、回车直接播放；队列或已打开的列表仍定位。 */
bool checkSkipDetailOnSwitch(const QString &root, Glyphs &glyphs, const QJsonObject &content) {
    Host host(root, true);
    std::unique_ptr<MusicLibrary> music(createTestMusicLibrary(&host, hudTestProvider(), content));
    HudSceneActions scene;
    QString requestedMode;
    scene.mode = [&requestedMode](QString mode) { requestedMode = mode; };
    scene.theme = [](bool) {};
    const auto modeConnection =
        QObject::connect(music.get(), &MusicLibrary::modeRequested,
                         [&requestedMode](const QString &mode) { requestedMode = mode; });
    NativeHud hud(&host, &glyphs, music.get(), scene);
    const QJsonObject frame{{"mode", "archive"}, {"selected", 0}, {"detail", 1}, {"viewer", false}};
    music->frame = frame;
    hud.draw(frame, 1920, 50);
    hud.action("setting:skip-detail-on-switch:on");
    if (!hud.skipDetailOnSwitch || !music->skipDetailOnSwitch || !music->followPlaybackDetails ||
        !hud.enterPlaysSelection()) {
        qCritical() << "Skip-detail setting did not enable ENTER playback";
        return false;
    }

    // 没有打开曲目列表时，切歌不改变资料库选择，也不建立播放队列目录。
    const auto initialKey = music->current["key"].toString();
    music->player.trackSelected(music->player.queue.items().at(1).toObject());
    if (music->current["key"] != initialKey || music->directory || requestedMode == "detail") {
        qCritical() << "Skip-detail setting moved the library selection";
        return false;
    }

    // 关闭设置后恢复原行为：建立播放队列目录、定位并进入详情。
    hud.skipDetailOnSwitch = false;
    music->skipDetailOnSwitch = false;
    music->player.trackSelected(music->player.queue.items().at(2).toObject());
    if (requestedMode != "detail" || music->current["id"] != "3" || !music->directory) {
        qCritical() << "Default track change no longer located and opened song details";
        return false;
    }

    // 在播放队列目录中切歌：重新开启后仍定位，只是不进入详情。
    hud.skipDetailOnSwitch = true;
    music->skipDetailOnSwitch = true;
    music->frame["mode"] = "archive";
    requestedMode.clear();
    const auto queuedKey = music->player.queue.items().at(4).toObject()["key"].toString();
    music->player.trackSelected(music->player.queue.items().at(4).toObject());
    if (requestedMode == "detail" || music->current["key"] != queuedKey) {
        qCritical() << "Skip-detail setting skipped locating inside the playback queue";
        return false;
    }

    const QJsonObject lyricFrame{{"mode", "detail"}, {"detail", 1}};
    music->player.current = music->player.queue.items().at(0).toObject();
    hud.action("player:lyrics");
    hud.draw(lyricFrame, 1920, 60);
    music->directory.reset();
    const auto advanced = music->player.queue.items().at(1).toObject();
    music->player.current = advanced;
    music->player.changed();
    hud.draw(lyricFrame, 1920, 61);
    music->player.trackSelected(advanced);
    hud.draw(lyricFrame, 1920, 62);
    if (!hud.lyricsMode || music->current["id"] != advanced["id"]) {
        qCritical() << "Lyrics page fell back to details when playback advanced with skip-detail enabled";
        return false;
    }
    QObject::disconnect(modeConnection);
    return true;
}

QString importPluginForCheck(Host &host, const QString &directory) {
    QFile manifest(directory + "/manifest.json");
    QFile entry(directory + "/plugin.cjs");
    const auto packagePath = directory + ".rhineplugin";
    if (!manifest.open(QIODevice::ReadOnly) || !entry.open(QIODevice::ReadOnly) ||
        !PluginTestPackage::write(packagePath, PluginTestPackage::encode(
            QJsonDocument::fromJson(manifest.readAll()).object(), entry.readAll()))) {
        return QStringLiteral("无法创建测试插件包");
    }

    QEventLoop wait;
    QString error;
    const auto confirmation = QObject::connect(&host, &Host::pluginInstallConfirmation,
                                               &wait, [&host] { host.confirmPluginInstall(); });
    const auto finished = QObject::connect(&host, &Host::pluginInstallFinished,
                                           &wait, [&](const QString &problem) {
        error = problem;
        wait.quit();
    });
    error = host.importPluginPackage(QUrl::fromLocalFile(packagePath));
    if (error.isEmpty()) {
        QTimer timeout;
        timeout.setSingleShot(true);
        QObject::connect(&timeout, &QTimer::timeout, &wait, [&] {
            error = QStringLiteral("插件安装回归超时");
            wait.quit();
        });
        timeout.start(5000);
        wait.exec();
    }
    QObject::disconnect(confirmation);
    QObject::disconnect(finished);
    return error;
}

/** 更新当前来源后 descriptor 与歌词来源必须立即重建，且无需用户再次切换平台。 */
bool checkPluginReload(const QString &root, const QJsonObject &content) {
    const auto id = QStringLiteral("hud-plugin-reload-fixture");
    QTemporaryDir source;
    if (!source.isValid()) {
        return false;
    }
    const auto directory = source.path() + "/plugin";
    QDir().mkpath(directory);
    const auto writeFixture = [&](const QString &version, const QString &column) {
        const QJsonObject manifest{{"schemaVersion", 2},
                                   {"apiVersion", "2.0"},
                                   {"id", id},
                                   {"version", version},
                                   {"entry", QJsonObject{{"file", "plugin.cjs"}}},
                                   {"display", QJsonObject{{"name", "Plugin Reload Fixture"}}},
                                   {"capabilities", QJsonObject{{"lyrics", true}, {"search", true}}},
                                   {"operations", QJsonObject{{"lyrics", true}, {"search", true}}},
                                   {"library", QJsonObject{{"columns", QJsonArray{column}}, {"lanes", 1}}}};
        QFile manifestFile(directory + "/manifest.json");
        QFile entryFile(directory + "/plugin.cjs");
        return manifestFile.open(QIODevice::WriteOnly | QIODevice::Truncate) &&
               manifestFile.write(QJsonDocument(manifest).toJson()) > 0 &&
               entryFile.open(QIODevice::WriteOnly | QIODevice::Truncate) &&
               entryFile.write("module.exports = { create() { return { dispatchNative() {} }; } };\n") > 0;
    };
    bool ok = writeFixture("1.0.0", "旧列");
    if (!ok) {
        qCritical() << "Cannot prepare plugin reload fixture";
    }
    int lyricsRequests = 0;
    {
        Host host(root, true);
        host.fixture = [&](QString route, QJsonObject) {
            if (route == "/native/" + id + "/search") {
                ++lyricsRequests;
            }
            return QJsonObject{
                {"body", QJsonObject{{"code", 200}, {"value", QJsonObject{{"items", QJsonArray{}}}}}}};
        };
        MusicLibrary music(&host, content);
        const auto firstImport = importPluginForCheck(host, directory);
        if (!firstImport.isEmpty()) {
            qCritical() << "Initial plugin import failed" << firstImport;
            ok = false;
        }
        music.switchProvider(id);
        if (music.provider != id || music.columns != QStringList{"旧列"}) {
            qCritical() << "Initial plugin descriptor not active" << music.provider << music.columns;
            ok = false;
        }

        if (!writeFixture("2.0.0", "新列")) {
            qCritical() << "Cannot prepare plugin update fixture";
            ok = false;
        }
        const auto secondImport = importPluginForCheck(host, directory);
        if (!secondImport.isEmpty()) {
            qCritical() << "Plugin update import failed" << secondImport;
            ok = false;
        }
        const auto version = ProviderRegistry::instance().manifest(id)["version"].toString();
        if (version != "2.0.0") {
            qCritical() << "Plugin registry did not reload version" << version;
            ok = false;
        }
        if (music.columns != QStringList{"新列"} || music.status != QStringLiteral("插件已重新载入")) {
            qCritical() << "Current provider descriptor did not reload" << music.columns << music.status;
            ok = false;
        }

        const auto localTrack = MusicData::item("song", "42", "本地测试", "测试歌手", "local");
        music.player.lyrics.selectLocalSource(localTrack, id);
        QElapsedTimer elapsed;
        elapsed.start();
        while (lyricsRequests == 0 && elapsed.elapsed() < 2000) {
            QCoreApplication::processEvents();
            QThread::msleep(5);
        }
        if (lyricsRequests == 0) {
            qCritical() << "Lyrics controller did not use the updated plugin";
            ok = false;
        }
    }
    const auto pluginRoot = AppStorage::dataDirectory() + "/plugins";
    QDir(pluginRoot + "/.backup-" + id).removeRecursively();
    QDir(pluginRoot + "/" + id).removeRecursively();
    ProviderRegistry::instance().load(root);
    if (!ok) {
        qCritical() << "Plugin reload did not refresh the current provider or lyrics sources";
    }
    return ok;
}

/** 塞壬歌词源选择与评论联动：无网易云插件用官方源并提示安装，装网易云插件后免登录切网易云并启用评论。 */
bool checkSirenLyricsSourceAndComments(const QString &root, Glyphs &glyphs, const QJsonObject &content) {
    Host host(root, true);
    host.interval = 1;
    const auto pluginRoot = AppStorage::dataDirectory() + "/plugins";
    const auto neteaseDir = pluginRoot + "/netease";
    const bool hadNetease = ProviderRegistry::instance().contains("netease");
    const auto makeTimedDoc = [](QString source, QString lineText) {
        return QJsonObject{{"version", 1},
                           {"source", source},
                           {"timing", "line"},
                           {"offsetMs", 0.0},
                           {"plainText", ""},
                           {"lines",
                            QJsonArray{QJsonObject{{"startMs", 1000.0}, {"text", lineText}},
                                       QJsonObject{{"startMs", 3000.0}, {"text", lineText + " 2"}}}}};
    };
    const auto sirenTrack = MusicData::item("song", "953948", "奔赴", "塞壬唱片-MSR", "siren");
    bool ok = true;
    const auto require = [&](bool passed, const char *name) {
        if (!passed) {
            qCritical() << "Siren lyrics source check failed:" << name;
            ok = false;
        }
    };

    if (!hadNetease) {
        int sirenLyricCalls = 0;
        host.fixture = [&](QString route, QJsonObject) {
            if (route == "/native/siren/lyrics") {
                ++sirenLyricCalls;
                return QJsonObject{
                    {"body", QJsonObject{{"code", 200}, {"value", makeTimedDoc("siren", "官方歌词")}}}};
            }
            return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", QJsonObject{}}}}};
        };
        MusicLibrary music(&host, content);
        music.provider = "siren";
        music.api.provider = "siren";
        music.current = sirenTrack;
        music.player.current = sirenTrack;
        require(CommentsController::commentsProvider("siren").isEmpty(), "no netease disables siren comments");
        require(!music.commentsAvailable(), "commentsAvailable false without netease");
        require(music.player.lyrics.sirenSource == "siren", "default sirenSource is siren without netease");

        music.player.lyrics.load(sirenTrack, true);
        QElapsedTimer elapsed;
        elapsed.start();
        while (music.player.lyrics.status != "ready" && elapsed.elapsed() < 2000) {
            QCoreApplication::processEvents();
            QThread::msleep(5);
        }
        require(sirenLyricCalls > 0, "loads official siren lyrics");
        require(music.player.lyrics.document()["source"].toString() == "siren", "official siren source doc");

        HudSceneActions scene;
        scene.mode = [](QString) {};
        scene.pointer = [](QString, double, double, double) {};
        NativeHud hud(&host, &glyphs, &music, scene);
        hud.reduced = true;
        hud.lyricsMode = true;
        const QJsonObject frame{{"mode", "detail"}, {"detail", 1}, {"selected", 0}};
        hud.draw(frame, 1920, 10);
        require(hasAction(hud.hits, "player:lyrics-sources"), "desktop siren lyrics source button");

        hud.action("player:lyrics-sources");
        require(hud.modal == "lyrics-source", "opens lyrics-source modal for siren");
        hud.draw(frame, 1920, 11);
        require(hasAction(hud.hits, "player:lyrics-source:siren"), "siren option in modal");
        require(hasAction(hud.hits, "player:lyrics-source:netease"), "netease option in modal");

        hud.action("player:lyrics-source:netease");
        require(hud.modal == "lyrics-source", "keeps modal open when netease missing");
        require(hud.lyricsSourceNotice == QStringLiteral("需要安装网易云音乐插件"),
                "shows install prompt for netease");
        require(music.player.lyrics.sirenSource == "siren", "keeps sirenSource on siren when netease missing");
        host.fixture = {};
    }

    QTemporaryDir source;
    if (!hadNetease && source.isValid()) {
        const auto directory = source.path() + "/netease-plugin";
        QDir().mkpath(directory);
        const QJsonObject manifest{{"schemaVersion", 2},
                                   {"apiVersion", "2.0"},
                                   {"id", "netease"},
                                   {"version", "2.1.2"},
                                   {"entry", QJsonObject{{"file", "plugin.cjs"}}},
                                   {"display", QJsonObject{{"name", "网易云音乐"}}},
                                   {"login", QJsonObject{{"methods", QJsonArray{QJsonObject{
                                       {"id", "qr"}, {"type", "qr"}, {"label", "扫码登录"}}}}}},
                                   {"capabilities", QJsonObject{{"lyrics", true}, {"search", true}, {"resolveLink", true}}},
                                   {"operations",
                                    QJsonObject{{"lyrics", true}, {"search", true}, {"comments", true},
                                                {"resolveLink", true}, {"detail", true}}},
                                   {"library", QJsonObject{{"columns", QJsonArray{"搜索结果"}}, {"lanes", 1}}}};
        QFile manifestFile(directory + "/manifest.json");
        QFile entryFile(directory + "/plugin.cjs");
        const bool prepared =
            manifestFile.open(QIODevice::WriteOnly | QIODevice::Truncate) &&
            manifestFile.write(QJsonDocument(manifest).toJson()) > 0 &&
            entryFile.open(QIODevice::WriteOnly | QIODevice::Truncate) &&
            entryFile.write("module.exports = { create() { return { dispatchNative() {} }; } };\n") > 0;
        manifestFile.close();
        entryFile.close();
        require(prepared, "prepare netease fixture plugin");
        if (prepared) {
            int sirenLyricCalls = 0;
            int neteaseSearchCalls = 0;
            int neteaseLyricCalls = 0;
            host.fixture = [&](QString route, QJsonObject) {
                if (route == "/native/siren/lyrics") {
                    ++sirenLyricCalls;
                    return QJsonObject{
                        {"body", QJsonObject{{"code", 200}, {"value", makeTimedDoc("siren", "官网歌词")}}}};
                }
                if (route == "/native/netease/search") {
                    ++neteaseSearchCalls;
                    const QJsonObject candidate{{"id", "88001"},
                                                {"title", "奔赴"},
                                                {"artist", "塞壬唱片-MSR"},
                                                {"provider", "netease"},
                                                {"duration", 200000}};
                    return QJsonObject{
                        {"body", QJsonObject{{"code", 200},
                                             {"value", QJsonObject{{"items", QJsonArray{candidate}}}}}}};
                }
                if (route == "/native/netease/lyrics") {
                    ++neteaseLyricCalls;
                    return QJsonObject{
                        {"body", QJsonObject{{"code", 200}, {"value", makeTimedDoc("netease", "网易云歌词")}}}};
                }
                return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", QJsonObject{}}}}};
            };
            const auto importError = importPluginForCheck(host, directory);
            if (!importError.isEmpty()) {
                qCritical() << "Import netease fixture error:" << importError;
            }
            require(importError.isEmpty(), "import netease fixture plugin");

            MusicLibrary music(&host, content);
            music.provider = "siren";
            music.api.provider = "siren";
            music.player.current = sirenTrack;
            require(!host.hasCredential("netease"), "netease not logged in");
            require(CommentsController::commentsProvider("siren") == "netease",
                    "netease enables siren comments without login");
            require(music.commentsAvailable(), "commentsAvailable true with netease without login");
            require(music.player.lyrics.sirenSource == "netease",
                    "default sirenSource switches to netease when installed");

            music.player.lyrics.load(sirenTrack, true);
            QElapsedTimer elapsed;
            elapsed.start();
            while (music.player.lyrics.status != "ready" && elapsed.elapsed() < 2000) {
                QCoreApplication::processEvents();
                QThread::msleep(5);
            }
            require(neteaseSearchCalls > 0 && neteaseLyricCalls > 0, "loads netease lyrics without login");
            require(music.player.lyrics.document()["source"].toString() == "netease", "netease source doc");

            HudSceneActions scene;
            scene.mode = [](QString) {};
            scene.pointer = [](QString, double, double, double) {};
            NativeHud hud(&host, &glyphs, &music, scene);
            hud.reduced = true;
            hud.lyricsMode = true;
            hud.action("player:lyrics-sources");
            hud.action("player:lyrics-source:siren");
            elapsed.restart();
            while (sirenLyricCalls == 0 && elapsed.elapsed() < 2000) {
                QCoreApplication::processEvents();
                QThread::msleep(5);
            }
            require(sirenLyricCalls > 0, "manual switch to official siren lyrics");
            require(music.player.lyrics.sirenSource == "siren", "sirenSource updated to siren");
            hud.action("plugin:detail:netease");
            hud.draw({{"mode", "archive"}}, 1920, 12);
            require(hasAction(hud.hits, "music:login:netease"), "installed plugin offers account login");
            hud.action("music:login:missing");
            require(hud.modal == "plugin-detail" && music.provider == "siren", "unavailable login stays on detail");
            hud.action("music:login:netease");
            require(hud.modal == "login" && music.provider == "netease" && music.loginMethod == "qr",
                    "plugin opens its provider login from siren");
            hud.lyricsMode = false;
            hud.openModal("saved");
            hud.musicCollection = 4;
            music.restoringAccount = false;
            hud.draw({{"mode", "archive"}}, 1920, 13);
            const auto loginAction = getHit(hud.hits, "music:login");
            require(!loginAction.isEmpty() && !hud.state()["resultListHasRows"].toBool(),
                    "logged-out saved albums expose the login button without a list gesture overlay");
            hud.action(loginAction["action"].toString());
            require(hud.modal == "login" && music.provider == "netease", "saved albums open provider login");
            music.setDesktopArchiveEnabled(true);
            const auto linkedSong = MusicData::item("song", "93", "链接歌曲", "作者", "netease");
            host.fixture = [linkedSong](QString route, QJsonObject) {
                QJsonValue value;
                if (route.endsWith("/resolveLink")) {
                    value = QJsonObject{{"kind", "song"}, {"id", "93"}};
                } else if (route.endsWith("/detail")) {
                    value = QJsonArray{linkedSong};
                }
                return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", value}}}};
            };
            music.search("https://example.invalid/song/93", "song");
            elapsed.restart();
            while (music.lists[0] != QJsonArray{linkedSong} && elapsed.elapsed() < 2000) {
                QCoreApplication::processEvents();
                QThread::msleep(1);
            }
            if (music.lists[0] != QJsonArray{linkedSong}) {
                qCritical() << "Resolved link result" << music.provider << music.status << music.lists[0];
            }
            require(music.lists[0] == QJsonArray{linkedSong} && !music.searchLoading,
                    "resolved link populates desktop search results without selecting a track");
            music.uid = "fixture-account";
            music.directory = std::make_shared<MusicDirectory>();
            auto privateList = MusicData::item("playlist", "94", "私人歌单", "", "netease");
            music.directory->item = privateList;
            music.details[privateList["key"].toString()] = privateList;
            music.current = linkedSong;
            music.logout();
            require(!music.directory && music.current.isEmpty() && music.details.isEmpty(),
                    "logout discards the inspected private playlist and its track");
            host.fixture = {};
        }
        QDir(pluginRoot + "/.backup-netease").removeRecursively();
        QDir(neteaseDir).removeRecursively();
        ProviderRegistry::instance().load(root);
    }
    return ok;
}
}

bool checkCantonesePronunciation(const QString &root) {
    if (!LyricPronunciation::Available) {
        return true;
    }
    Host host(root, true);
    LyricPronunciation::Display display(&host);
    const QJsonObject track{{"id", "same-id"}, {"provider", "local"}};
    const QJsonObject otherTrack{{"id", "same-id"}, {"provider", "another-provider"}};
    const QJsonObject original{{"startMs", 0}, {"text", QStringLiteral("你好")}};
    QJsonObject document{{"lines", QJsonArray{original}}, {"offsetMs", 0}};
    int requests = 0;
    host.fixture = [&](QString route, QJsonObject params) -> QJsonObject {
        if (route != "/local/cantonese" || params["lines"].toArray().size() != 1 ||
            params["lines"].toArray().first().toObject()["text"] != original["text"]) {
            return {};
        }
        ++requests;
        const bool yale = params["spelling"] == "yale";
        const auto syllable = yale ? QStringLiteral("néih") : QStringLiteral("nei⁵");
        QJsonArray rows;
        rows.append(QJsonArray{QJsonObject{{"start", 0}, {"length", 1}, {"reading", syllable}}});
        return {{"body", QJsonObject{{"code", 200},
                                     {"value", rows},
                                     {"lineReadings", QJsonArray{yale ? QStringLiteral("néih hóu")
                                                                      : QStringLiteral("nei⁵ hou²")}}}}};
    };
    display.sync(document, track);
    if (!display.canSetCantonese() || !display.controls().isEmpty()) {
        qCritical() << "Untagged Han lyrics were automatically treated as Cantonese";
        return false;
    }
    display.toggleCantoneseOverride();
    display.sync(document, track);
    QCoreApplication::processEvents();
    if (!display.cantoneseOverride() || display.annotations().at(0) != QStringLiteral("néih hóu") ||
        requests != 1) {
        qCritical() << "Manual Cantonese selection did not generate a Yale line";
        return false;
    }
    display.cyclePronunciation();
    display.sync(document, track);
    if (display.annotations().first().toArray().first().toObject()["reading"] != QStringLiteral("néih") ||
        requests != 1) {
        qCritical() << "Cantonese ruby did not reuse the line reading response";
        return false;
    }
    host.preferenceChanged("cantoneseSpelling", "jyutping");
    display.sync(document, track);
    QCoreApplication::processEvents();
    if (requests != 2 ||
        display.annotations().at(0).toArray().at(0).toObject()["reading"] != QStringLiteral("nei⁵")) {
        qCritical() << "Cantonese spelling preference did not refresh active ruby";
        return false;
    }
    display.sync(document, otherTrack);
    if (display.cantoneseOverride() || !display.controls().isEmpty()) {
        qCritical() << "Manual Cantonese language override escaped its track";
        return false;
    }
    display.sync(document, track);
    display.toggleCantoneseOverride();
    if (display.cantoneseOverride() || !display.controls().isEmpty()) {
        return false;
    }
    document["language"] = "yue-Hant-HK";
    display.sync(document, otherTrack);
    QCoreApplication::processEvents();
    if (display.canSetCantonese() || display.annotations().isEmpty()) {
        return false;
    }
    document.remove("language");
    const auto withSource = [&](const QString &source) {
        const QJsonObject cue{{"startMs", 0}, {"text", source}};
        document["romanization"] =
            QJsonObject{{"line", QJsonObject{{"offsetMs", 0}, {"lines", QJsonArray{cue}}}}};
        display.sync(document, otherTrack);
        QCoreApplication::processEvents();
    };
    withSource("nei5 hou2");
    if (display.canSetCantonese() ||
        display.annotations().at(0).toArray().at(0).toObject()["reading"] != QStringLiteral("nei⁵")) {
        qCritical() << "Untagged Jyutping for 你好 did not activate Cantonese spelling";
        return false;
    }
    withSource("ni3 hao3 ma5");
    if (!display.canSetCantonese() || display.annotations().at(0) != QStringLiteral("ni3 hao3 ma5")) {
        return false;
    }
    const QJsonObject plain{{"plainText", QStringLiteral("𠵱\r\nHello")}};
    const QJsonArray plainLines{QJsonObject{{"text", QStringLiteral("𠵱")}}, QJsonObject{{"text", "Hello"}}};
    const QJsonArray expectedReadings{QStringLiteral("ji¹"), QString()};
    host.fixture = [&](QString route, QJsonObject params) -> QJsonObject {
        if (route != "/local/cantonese" || params["lines"].toArray() != plainLines) {
            return {};
        }
        return {{"body",
                 QJsonObject{{"code", 200}, {"value", QJsonArray{}}, {"lineReadings", expectedReadings}}}};
    };
    display.sync(plain, otherTrack);
    if (!display.canSetCantonese() || !display.cantonesePlainLines().isEmpty()) {
        return false;
    }
    display.toggleCantoneseOverride();
    display.sync(plain, otherTrack);
    QCoreApplication::processEvents();
    display.cyclePronunciation(); // ruby -> off -> line
    display.cyclePronunciation();
    if (display.cantonesePlainLines() != plainLines || display.annotations() != expectedReadings) {
        qCritical() << "Untimed Cantonese lost line breaks, supplementary Han, or source positions";
        return false;
    }
    return true;
}

bool checkLyricPronunciation(const QString &root, Glyphs &glyphs, const QJsonObject &content) {
    using LyricPronunciation::Role;
    const auto cue = [](int start, const QString &text) {
        return QJsonObject{{"startMs", start}, {"text", text}};
    };
    auto first = cue(10120, QStringLiteral("今日、何を食べる？"));
    first["translation"] = QStringLiteral("今天吃什么？");
    auto next = cue(14120, QStringLiteral("夏の思い出を取り戻す"));
    next["translation"] = QStringLiteral("找回夏天的回忆");
    const QJsonArray lines{first, next, cue(18120, QStringLiteral("静かな夜に"))};
    const QJsonObject romanization{
        {"line", QJsonObject{{"offsetMs", 310},
                             {"lines", QJsonArray{cue(10310, "Kyō, nani o taberu?"), cue(12310, "Orphan"),
                                                  cue(18230, "ambiguous"), cue(18390, "also ambiguous")}}}},
        {"word", QJsonObject{{"offsetMs", -130}, {"lines", QJsonArray{cue(13890, "Natsu no omoide o torimodosu")}}}}};
    const QJsonObject document{{"offsetMs", 120}, {"lines", lines}, {"romanization", romanization}};
    if (LyricPronunciation::alignRomaji(document) !=
        QJsonArray{"Kyō, nani o taberu?", "Natsu no omoide o torimodosu", ""}) {
        qCritical() << "Romanization lost independent offsets, gap handling or word-track fallback";
        return false;
    }

    const auto ruby = [](int start, int length, const QString &reading) {
        return QJsonObject{{"start", start}, {"length", length}, {"reading", reading}};
    };
    const QJsonArray readings{ruby(0, 2, QStringLiteral("きょう")), ruby(3, 1, QStringLiteral("なに")),
                              ruby(5, 1, QStringLiteral("た"))};
    const auto width = std::max(glyphs.width(QStringLiteral("今日"), 34, "bold"),
                                glyphs.width(QStringLiteral("きょう"), 16)) + 1;
    const auto wrapped = LyricPronunciation::layoutRow(glyphs, cue(0, QStringLiteral("あ今日")),
                                                       QJsonArray{ruby(1, 2, QStringLiteral("きょう"))}, width,
                                                       false);
    if (wrapped.runs.size() != 3 || wrapped.runs.at(1).text != QStringLiteral("今日") ||
        wrapped.runs.at(2).role != Role::Ruby || wrapped.runs.at(2).y >= wrapped.runs.at(1).y) {
        qCritical() << "Ruby and its base split across lines";
        return false;
    }
    if (!LyricPronunciation::Available) {
        return true;
    }

    Host host(root, true);
    int requests = 0;
    host.fixture = [&](QString route, QJsonObject params) {
        if (route != "/local/furigana") {
            return QJsonObject{};
        }
        const auto received = params["lines"].toArray();
        if (received.size() != lines.size() ||
            received.first().toObject()["romaji"] != "Kyō, nani o taberu?") {
            return QJsonObject{};
        }
        ++requests;
        QJsonArray value;
        value.append(readings);
        value.append(QJsonArray{ruby(0, 1, QStringLiteral("なつ")), ruby(2, 1, QStringLiteral("おも")),
                                ruby(4, 1, QStringLiteral("で")), ruby(6, 1, QStringLiteral("と")),
                                ruby(8, 1, QStringLiteral("もど"))});
        value.append(QJsonArray{});
        return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", value}}}};
    };
    std::unique_ptr<MusicLibrary> music(createTestMusicLibrary(&host, "siren", content));
    auto track = song(1);
    track["provider"] = "siren";
    track["title"] = QStringLiteral("日语歌词注音");
    track["artist"] = QStringLiteral("预览示例");
    music->current = track;
    music->player.current = track;
    music->player.lyrics.applyPlaybackSnapshot({{"document", document}, {"index", 0}});
    HudSceneActions scene;
    scene.mode = [](QString) {};
    NativeHud hud(&host, &glyphs, music.get(), scene);
    hud.dark = true;
    hud.reduced = true;
    const QJsonObject frame{{"mode", "detail"}, {"detail", 1}};
    const auto textY = [&](const QString &text) {
        for (const auto &item : hud.commands) {
            const auto command = item.toArray();
            if ((command.at(0) == "text" || command.at(0) == "blur-text") && command.at(1) == text) {
                return command.at(3).toDouble();
            }
        }
        return -1.;
    };
    const auto capture = [&](const QString &name) {
        const auto folder = qEnvironmentVariable("RHINE_HUD_CAPTURE_DIR");
        if (!folder.isEmpty()) {
            QDir().mkpath(folder);
            QImage image(850, 660, QImage::Format_ARGB32_Premultiplied);
            image.fill(QColor("#141d22"));
            QPainter painter(&image);
            painter.translate(-1040, -260);
            glyphs.commands(painter, hud.commands, [&host](QString key) { return host.image(key); });
            painter.end();
            image.save(QDir(folder).filePath(name + ".png"));
        }
    };
    const DesktopLyrics::TextMetrics desktopMetrics{
        [&glyphs](const QString &text, double width, double size, const QString &weight) {
            return glyphs.wrapAtSize(text, width, size, weight);
        },
        [&glyphs](const QString &text, double size, const QString &weight) {
            return glyphs.widthAtSize(text, size, weight);
        },
    };
    const auto desktopFrame = [&] {
        const auto &display = hud.lyricDisplay();
        const auto current =
            DesktopLyrics::contentAt(document, 0, display.annotations().at(0), display.showTranslation());
        return DesktopLyrics::buildFrame(current.value(), desktopMetrics, 1920);
    };
    const auto desktopY = [&](Role role) {
        const auto desktop = desktopFrame();
        for (const auto &run : desktop.runs) {
            if (run.role == role) {
                return run.y;
            }
        }
        return -1.;
    };
    hud.action("player:lyrics");
    hud.draw(frame, 1920, 20);
    const auto originalY = textY(first["text"].toString());
    const auto romajiY = textY(QStringLiteral("Kyō, nani o taberu?"));
    const auto audioButton = getHit(hud.hits, "player:lyrics-pronunciation");
    const auto translationButton = getHit(hud.hits, "player:lyrics-translation");
    if (requests != 0 || audioButton.isEmpty() || translationButton.isEmpty() || originalY < 0 ||
        audioButton["y"].toDouble() <= originalY ||
        translationButton["y"].toDouble() <= audioButton["y"].toDouble() || romajiY <= originalY ||
        textY(first["translation"].toString()) <= romajiY ||
        desktopY(Role::Romaji) <= desktopY(Role::Original) ||
        desktopY(Role::Translation) <= desktopY(Role::Romaji)) {
        qCritical() << "Default desktop lyric layout did not place the Romanization under the lyric";
        return false;
    }
    capture("lyrics-romaji");
    hud.action("player:lyrics-pronunciation");
    hud.draw(frame, 1920, 21);
    QCoreApplication::processEvents();
    hud.draw(frame, 1920, 22);
    const auto readingY = textY(QStringLiteral("きょう"));
    if (requests != 1 || readingY < 0 || textY(QStringLiteral("今日")) <= readingY ||
        textY(QStringLiteral("あ")) < 0 || textY(QStringLiteral("Kyō, nani o taberu?")) >= 0 ||
        desktopY(Role::Ruby) < 0 || desktopY(Role::Ruby) >= desktopY(Role::Original) ||
        desktopY(Role::Romaji) >= 0) {
        qCritical() << "Experimental desktop lyrics did not switch from Romanization to Ruby";
        return false;
    }
    capture("lyrics-furigana");
    hud.draw(frame, 393. * 1080 / 852, 23);
    if (!hasAction(hud.hits, "player:lyrics-pronunciation") ||
        !hasAction(hud.hits, "player:lyrics-translation")) {
        qCritical() << "Compact lyrics lost one of the round display controls";
        return false;
    }
    hud.action("player:lyrics-translation");
    hud.draw(frame, 1920, 24);
    if (textY(first["translation"].toString()) >= 0 || desktopY(Role::Translation) >= 0 ||
        textY(QStringLiteral("きょう")) < 0 || desktopY(Role::Ruby) < 0) {
        qCritical() << "Translation toggle did not update both lyric surfaces independently of Ruby";
        return false;
    }
    hud.action("player:lyrics-pronunciation");
    hud.draw(frame, 1920, 25);
    if (requests != 1 || textY(first["text"].toString()) < 0 || textY(QStringLiteral("きょう")) >= 0 ||
        textY(QStringLiteral("Kyō, nani o taberu?")) >= 0 || desktopY(Role::Ruby) >= 0) {
        return false;
    }

    const QJsonObject korean{
        {"offsetMs", 0},
        {"lines", QJsonArray{cue(1000, QStringLiteral("안녕"))}},
        {"romanization",
         QJsonObject{{"line", QJsonObject{{"offsetMs", 0}, {"lines", QJsonArray{cue(1000, "annyeong")}}}}}}};
    music->player.lyrics.applyPlaybackSnapshot({{"document", korean}, {"index", 0}});
    hud.draw(frame, 1920, 26);
    if (!hasAction(hud.hits, "player:lyrics-pronunciation") ||
        hasAction(hud.hits, "player:lyrics-translation")) {
        return false;
    }
    hud.action("player:lyrics-pronunciation");
    hud.draw(frame, 1920, 27);
    if (textY("annyeong") < 0 || textY(QStringLiteral("あ")) >= 0) {
        return false;
    }
    hud.action("player:lyrics-pronunciation");
    hud.draw(frame, 1920, 28);
    return textY("annyeong") < 0 && requests == 1;
}

bool checkArchiveHudAtlas() {
    using namespace ArchiveHudLabel;
    std::array<Tile, TileCount> tiles;
    QList<Content> rows;
    for (int position = 0; position < TileCount - 1; ++position) {
        rows.append({QStringLiteral("测试专辑"), 20, position, QStringLiteral("album"), false});
    }
    const auto initial = assignTiles(tiles, rows, 1);
    const auto first = rows.takeFirst();
    rows.append({QStringLiteral("远处歌单"), 30, TileCount - 1, QStringLiteral("playlist"), false});
    const auto forward = assignTiles(tiles, rows, 2);
    rows.removeLast();
    rows.prepend(first);
    const auto backward = assignTiles(tiles, rows, 3);
    if (!forward.last().upload || forward.last().slot == initial.first().slot ||
        backward.first().slot != initial.first().slot ||
        std::any_of(backward.cbegin(), backward.cend(), [](const Assignment &tile) { return tile.upload; })) {
        return false;
    }

    rows[0].playing = true;
    const auto changed = assignTiles(tiles, rows, 4);
    if (!changed.first().upload || changed.first().slot != forward.last().slot ||
        changed.last().slot != backward.last().slot) {
        return false;
    }

    QImage coverage(Width, Height, QImage::Format_Alpha8);
    coverage.fill(0);
    coverage.scanLine(0)[0] = 255;
    coverage.scanLine(1)[1] = 127;
    coverage = nextMip(coverage);
    if (coverage.constScanLine(0)[0] != 96 || coverage.constScanLine(0)[1] != 0) {
        return false;
    }
    for (int level = 1; level < MaxMipLevel; ++level) {
        coverage = nextMip(coverage);
    }
    return coverage.size() == QSize(32, 3);
}

#if defined(Q_OS_WIN) || defined(Q_OS_MACOS) || (defined(Q_OS_LINUX) && !defined(Q_OS_ANDROID))
static bool checkSettingsDropdown(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    MusicLibrary music(&host, content);
    NativeHud hud(&host, &glyphs, &music, {});
    const QJsonObject frame{{"mode", "archive"}, {"detail", 1}};
    hud.reduced = true;
    hud.openModal("settings");
    for (const double width : {1920., 1160.}) {
        const auto draw = [&] { hud.draw(frame, width, 1.); };
        draw();
        hud.action("settings:category:interface");
        draw();
        const auto below = getHit(hud.hits, "expand:case-appearance");
        const auto height = hud.settingsContentBottom;
        if (below.isEmpty() || !hasAction(hud.hits, "expand:theme")) {
            return false;
        }
        for (const QString dismiss : {QString("setting:theme:light"), QString("setting:theme:light"),
                                      QString("expand:theme"), QString("settings:dismiss-options"), QString("Escape")}) {
            hud.action("expand:theme");
            draw();
            const auto light = getHit(hud.hits, "setting:theme:light");
            if (light.isEmpty() || hud.settingsContentBottom != height ||
                getHit(hud.hits, "expand:case-appearance") != below) {
                return false;
            }
            const QPointF center(light["x"].toDouble() + light["width"].toDouble() / 2.,
                                 light["y"].toDouble() + light["height"].toDouble() / 2.);
            QString topAction;
            for (const auto &entry : hud.hits) {
                const auto hit = entry.toObject();
                if (QRectF(hit["x"].toDouble(), hit["y"].toDouble(), hit["width"].toDouble(),
                           hit["height"].toDouble()).contains(center)) {
                    topAction = hit["action"].toString();
                }
            }
            if (topAction != "setting:theme:light") {
                return false;
            }
            if (dismiss == "Escape") {
                hud.key(dismiss, false);
            } else {
                hud.action(dismiss);
            }
            draw();
            if (hasAction(hud.hits, topAction) || hud.modal != "settings" || hud.closing) {
                return false;
            }
        }
    }
    return true;
}

static bool checkDesktopSettingsFade(Host &host, Glyphs &glyphs, const QJsonObject &content) {
    MusicLibrary music(&host, content);
    NativeHud hud(&host, &glyphs, &music, {});
    const QJsonObject frame{{"mode", "archive"}, {"selected", 0}, {"detail", 1}, {"viewer", false}};
    const auto fading = [&] {
        const auto state = hud.state();
        const double opacity = state.value("modalOpacity").toDouble();
        return opacity > 0 && opacity < 1 && state.value("settingsSearchRect").isObject() &&
               hud.commands.contains(QJsonArray{"alpha", opacity});
    };
    hud.reduced = false;
    hud.draw(frame, 1920, 0.);
    hud.openModal("settings");
    hud.draw(frame, 1920, .08);
    if (!fading()) {
        return false;
    }
    hud.draw(frame, 1920, 1.);
    hud.closeModal();
    hud.draw(frame, 1920, 1.08);
    if (!fading()) {
        return false;
    }
    hud.draw(frame, 1920, 2.);
    return hud.modal.isEmpty() && hud.state().value("settingsSearchRect").isNull();
}
#endif

static bool checkLibraryCovers(const QString &root, Glyphs &glyphs, const QJsonObject &content) {
    QTemporaryDir directory;
    if (!directory.isValid()) {
        return false;
    }
    const auto coverPath = directory.filePath("cover.png");
    QImage art(24, 24, QImage::Format_RGB32);
    art.fill(Qt::red);
    if (!art.save(coverPath)) {
        return false;
    }
    const auto cover = QUrl::fromLocalFile(coverPath).toString();
    auto track = song(1);
    track["cover"] = cover;
    const auto uncovered = song(2);
    auto album = MusicData::item("album", "42", "测试专辑", {}, "siren");
    album["cover"] = cover;
    Host host(root, true);
    host.fixture = [&](QString route, QJsonObject) {
        QJsonObject value;
        if (route == "/native/siren/catalog") {
            value = {{"songs", QJsonArray{track, uncovered}}, {"albums", QJsonArray{album}}};
        }
        return QJsonObject{{"body", QJsonObject{{"code", 200}, {"value", value}}}};
    };
    MusicLibrary music(&host, content);
    music.provider = music.api.provider = "siren";
    music.columns = ProviderRegistry::instance().columns("siren");
    LocalCollections collections("siren", directory.path());
    const auto playlistId = collections.createPlaylist("测试歌单")["id"].toString();
    if (!collections.addTrack(playlistId, "1") || !collections.addTrack(playlistId, "2")) {
        return false;
    }
    music.collections = std::make_unique<LocalCollections>("siren", directory.path());
    music.reloadSirenCollections();
    music.loadMoreSource(3);
    const auto playlistCover = [&] {
        return music.lists[2].at(0).toObject()["cover"].toString();
    };
    QElapsedTimer wait;
    const auto waitFor = [&](const auto &ready) {
        wait.restart();
        while (!ready() && wait.elapsed() < 3000) {
            QCoreApplication::processEvents();
            QThread::msleep(5);
        }
        return ready();
    };
    if (!waitFor([&] { return playlistCover() == cover; })) {
        return false;
    }
    music.lists[1] = {track};
    const auto checkLists = [&] {
        const QJsonObject frame{{"mode", "archive"}};
        const double portrait = 393. * 1080 / 852;
        for (const auto width : {1920., portrait}) {
            NativeHud hud(&host, &glyphs, &music, {});
            hud.reduced = true;
            hud.draw(frame, width, 1.);
            hud.action("saved");
            for (const auto lane : {1, 2, 3, 4}) {
                hud.action("music:collection:" + QString::number(lane));
                const bool gallery = width == portrait && lane >= 2 &&
                                     music.lists[lane].first().toObject()["kind"] != "song";
                const auto coverWidth = gallery ? 169. : (width == portrait ? 44. : 48.);
                if (!waitFor([&] {
                        hud.draw(frame, width, 2.);
                        return std::any_of(hud.commands.cbegin(), hud.commands.cend(), [&](const auto &value) {
                            const auto op = value.toArray();
                            const auto imageKey = op[1].toString();
                            return op[0] == "image" && op[4].toDouble() == coverWidth &&
                                   (gallery ? imageKey == cover : imageKey.startsWith("cover-thumb:"));
                        });
                    }) ||
                    !hasAction(hud.hits, "music:result:" + QString::number(lane) + ":0")) {
                    qCritical() << "Missing library cover or row action" << music.provider << width << lane;
                    return false;
                }
            }
        }
        return true;
    };
    if (!checkLists()) {
        return false;
    }
    const auto playlist = music.lists[2].first().toObject();
    music.playlistTrack(playlistId, track, true, {});
    if (!playlistCover().isEmpty()) {
        return false;
    }

    // 插件未安装时也可用标准条目验证收藏歌曲、自建歌单、收藏歌单和收藏专辑。
    music.provider = music.api.provider = "netease";
    music.columns = {"搜索结果", "喜欢的歌曲", "我的歌单", "收藏歌单", "收藏专辑"};
    music.lists[2] = music.lists[3] = {playlist};
    return checkLists();
}

static bool checkDesktopHudRouting(Host &host, Glyphs &glyphs, const QString &root,
                                   const QJsonObject &content) {
    const bool desktopHud = PlatformFeatures::desktopHudAvailable();
    const bool iPad = PlatformFeatures::isIPad();
    const QPair<const char *, const char *> defaults[]{
        {"archive-disc-action", iPad ? "preview" : "play"},
        {"archive-enter-action", iPad ? "details" : "play"},
        {"archive-track-key-action", "preview"},
        {"archive-column-key-action", "preview"},
        {"archive-wheel-action", iPad ? "preview" : "play"},
        {"archive-drag-action", iPad ? "preview" : "play"},
    };
    for (const auto &[id, expected] : defaults) {
        const auto *setting = SettingsSchema::find(id);
        if (!setting || SettingsSchema::resolvedDefault(*setting, {}) != expected ||
            SettingsSchema::normalize(*setting, {}, {}) != expected ||
            SettingsSchema::normalize(*setting, {}, "play") != "play") {
            return false;
        }
    }
    for (const auto *id : {"archive-disc-action", "archive-drag-action", "archive-shortcuts-settings",
                           "archive-tutorial", "lyrics-font-scale", "lyrics-blur"}) {
        const auto *setting = SettingsSchema::find(id);
        if (!setting || !setting->visible || setting->visible({}) != desktopHud) {
            return false;
        }
    }

    NativeScene scene(root);
    NativeApplication app(&host, &glyphs, &scene, content);
    app.initialize();
    if (app.music.desktopArchiveEnabled() != desktopHud) {
        return false;
    }

    const QJsonObject frame{{"mode", "archive"}};
    app.hud.reduced = true;
    app.hud.openModal("settings");
    // 4:3 平板的横竖屏共用桌面宽度断点。
    app.hud.draw(frame, 1440., 1.);
    if (app.hud.compactLayout() ||
        app.hud.state()["settingsSearchRect"].isObject() != desktopHud) {
        return false;
    }
    app.hud.draw(frame, 810., 2.);
    return app.hud.compactLayout() && app.hud.state()["settingsScrollRect"].isObject();
}

bool runNativeHudChecks(const QString &root, Glyphs &glyphs) {
    Host host(root, true);
    const bool settingsSchemaOk = checkSettingsSchema();
    const auto content = QJsonDocument::fromJson(host.read("slots.json").toUtf8()).object();
    // 单项检查失败时输出名称，避免回归报告只剩总数而无法定位。
    const auto record = [](const char *name, bool passed) {
        if (!passed) {
            qCritical() << "Native HUD check failed:" << name;
        }
        return passed;
    };
    bool ok = settingsSchemaOk;
    ok &= record("desktop HUD routing", checkDesktopHudRouting(host, glyphs, root, content));
    ok &= record("desktop archive label atlas", checkArchiveHudAtlas());
#if defined(Q_OS_WIN) || defined(Q_OS_MACOS) || (defined(Q_OS_LINUX) && !defined(Q_OS_ANDROID))
    ok &= record("settings floating dropdown", checkSettingsDropdown(host, glyphs, content));
    ok &= record("desktop settings fade", checkDesktopSettingsFade(host, glyphs, content));
#endif
    ok &= record("portrait settings", checkPortraitSettings(host, glyphs, content));
    ok &= record("supersampling settings", checkSupersamplingSettings(host, glyphs, content));
    ok &= record("play button styles", checkPlayButtonStyles(glyphs));
    ok &= record("desktop lyrics browsing", checkLyricsBrowsing(host, glyphs, content, 1920));
    ok &= record("compact lyrics browsing", checkLyricsBrowsing(host, glyphs, content, 393. * 1080 / 852));
    ok &= record("desktop untimed Cantonese lyrics", checkUntimedCantoneseHud(root, glyphs, content, 1920));
    ok &= record("compact untimed Cantonese lyrics",
                 checkUntimedCantoneseHud(root, glyphs, content, 393. * 1080 / 852));
    ok &= record("lyric pronunciation alignment and controls", checkLyricPronunciation(root, glyphs, content));
    ok &= record("Cantonese spelling and track language", checkCantonesePronunciation(root));
    {
        MusicLibrary music(&host, content);
        NativeHud hud(&host, &glyphs, &music, {});
        hud.openModal("plugins");
        hud.draw({}, 1920, 50);
        bool packageRequested = false;
        QObject::connect(&hud, &NativeHud::pluginPackageRequested, &hud,
                         [&] { packageRequested = true; });
        const auto action = getHit(hud.hits, "plugin:import-package")["action"].toString();
        hud.action(action);
        ok &= record("plugin package import action",
                     packageRequested && !hasAction(hud.hits, "plugin:import") &&
                         hasAction(hud.hits, "plugin:refresh"));
    }
    ok &= record("plugin reload", checkPluginReload(root, content));
    ok &= record("siren lyrics source and comments", checkSirenLyricsSourceAndComments(root, glyphs, content));
    ok &= record("saved library covers", checkLibraryCovers(root, glyphs, content));
    ok &= record("mobile playlist actions", checkMobilePlaylistActions(root, glyphs, content));
    {
        // 快速切换可见页时，迟到的封面不能重新写回新页；只保留当前页的键。
        QTemporaryDir directory;
        QImage red(24, 24, QImage::Format_RGB32);
        red.fill(Qt::red);
        QImage green(24, 24, QImage::Format_RGB32);
        green.fill(Qt::green);
        const auto redPath = directory.path() + "/first.png";
        const auto greenPath = directory.path() + "/second.png";
        if (!directory.isValid() || !red.save(redPath) || !green.save(greenPath)) {
            qCritical() << "Cannot prepare discovery artwork fixture";
            return false;
        }
        DiscoverArtwork artwork(&host);
        const auto first = QUrl::fromLocalFile(redPath).toString();
        const auto second = QUrl::fromLocalFile(greenPath).toString();
        MusicLibrary library(&host, content);
        library.directory = std::make_shared<MusicDirectory>();
        auto illustrated = song(2);
        illustrated["cover"] = first;
        auto unillustrated = song(1);
        unillustrated.remove("cover");
        library.directory->songs = {unillustrated, illustrated};
        NativeHud detailHud(&host, &glyphs, &library, {});
        const QJsonObject detailFrame{{"mode", "detail"}, {"detail", 1}};
        const auto paintsHeader = [&](const QString &key) {
            detailHud.draw(detailFrame, 1920, 10.);
            return std::any_of(detailHud.commands.cbegin(), detailHud.commands.cend(), [&](const auto &value) {
                const auto cmd = value.toArray();
                return cmd[0] == "image" && cmd[1] == key && cmd[4].toDouble() > 100;
            });
        };
        for (const auto &kind : {"playlist", "album"}) {
            library.current = library.directory->item = MusicData::item(kind, "cover-test", "封面测试");
            library.coverImage.clear();
            QElapsedTimer wait;
            wait.start();
            while (!paintsHeader(first) && wait.elapsed() < 3000) {
                QCoreApplication::processEvents();
                QThread::msleep(5);
            }
            if (!paintsHeader(first)) {
                qCritical() << "Collection header missed its first illustrated track" << kind;
                ok = false;
            }
            library.coverImage = second;
            if (!paintsHeader(second)) {
                qCritical() << "Collection header lost its own artwork" << kind;
                ok = false;
            }
        }
        artwork.show("old-account", {first});
        artwork.show("new-account", {second});
        QElapsedTimer elapsed;
        elapsed.start();
        while (artwork.image(second).isEmpty() && elapsed.elapsed() < 3000) {
            QCoreApplication::processEvents();
            QThread::msleep(5);
        }
        if (artwork.hasCachedImage(first) || !artwork.hasCachedImage(second) ||
            host.image(artwork.image(second)).isNull()) {
            qCritical() << "Discovery artwork accepted stale data or lost the current image";
            ok = false;
        }
        artwork.show("new-account", {second, first});
        if (!artwork.hasCachedImage(second)) {
            qCritical() << "Discovery artwork discarded an image that remained visible";
            ok = false;
        }
        artwork.show("new-account", {});
        if (artwork.hasCachedImage(second)) {
            qCritical() << "Discovery artwork retained a hidden-page image";
            ok = false;
        }
        // 队列和详情页先传空可见列表，再通过 image() 惰性取图；
        // 成功回调必须能写回。
        DiscoverArtwork lazy(&host);
        lazy.show("lazy-account", {});
        const auto lazyKey = lazy.image(second);
        if (lazyKey.isEmpty() || host.image(lazyKey).isNull()) {
            qCritical() << "Discovery artwork dropped a lazy image result";
            ok = false;
        }
    }
    ok &= record("archive action outline", checkArchiveOutline(host, glyphs, content));
    ok &= record("reverse collection sorting", checkReverseCollectionSort(host, glyphs, content));
    ok &= record("archive playback shortcut guide", checkArchiveShortcutGuide(host, glyphs, content));
    ok &= record("desktop archive playback actions", checkDesktopArchivePlaybackActions(host, glyphs, content));
    ok &= record("desktop archive song list direct play", checkArchiveTrackListPlayback(host, glyphs, content));
    ok &= record("cover controls", checkCoverControls(host, glyphs, content));
    ok &= record("glass player theme, layout and input", checkGlassPlayerBar(host, glyphs, content));
    ok &= record("queue feedback material and progress clearance",
                 checkQueueFeedbackMaterials(host, glyphs, content));
    ok &= record("glass page motion and solid fallback", checkGlassPageMotion(host, glyphs, content));
    ok &= record("Qt frosted panels, contrast and layout scope", checkFrostedHud(host, glyphs, content));
    ok &= record("glass discovery and search inset colors", checkGlassInsetColors(host, glyphs, content));
    ok &= record("detail ID reveal", checkDetailIdReveal(host, glyphs, content));
    ok &= record("one-pass title marquees", checkTitleMarquees(host, glyphs, content));
    ok &= record("search status and immediate submit", checkSearchStatusIsolation(root, glyphs, content));
    ok &= record("archive details and descending pagination", checkArchiveDetailsAndSortedPagination(root, content));
    ok &= record("archive playlist cache and refresh", checkArchivePlaylistCache(root, content));
    ok &= record("desktop archive columns", checkDesktopArchiveColumns(root, glyphs, content));
    ok &= record("album track selection", checkAlbumTrackSelection(root, glyphs, content));
    ok &= record("desktop archive startup and empty wave", checkDesktopArchiveStartup(root, host, glyphs, content));
    ok &= record("desktop archive scene", checkDesktopArchiveScene(root));
    ok &= record("glass archive picking and blend order", checkGlassArchiveScene(root));
    QStringList providers;
    for (const auto &id : ProviderRegistry::instance().ids()) {
        if (id != "local" && id != "siren") {
            providers.append(id);
        }
    }
    if (providers.isEmpty()) {
        qInfo() << "Native HUD checks skipped: no music source plugin installed";
        return ok;
    }
    {
        MusicLibrary qualityMusic(&host, content);
        qualityMusic.provider = providers.first();
        qualityMusic.api.provider = providers.first();
        SettingsSchema::SettingsContext context;
        context.music = &qualityMusic;
        const auto *quality = SettingsSchema::find("quality");
        const auto options = MusicPlayer::qualityOptions(providers.first());
        if (!quality || options.isEmpty() ||
            SettingsSchema::resolvedDefault(*quality, context) != options.last().first) {
            qCritical() << "Quality default is not the provider's highest option";
            ok = false;
        }
    }
    ok &= record("responsive transitions", checkResponsiveTransitions());
    ok &= record("playlist sorting", checkSorting(root, glyphs, content));
    ok &= record("responsive hud", checkResponsiveHud(root, glyphs, content));
    ok &= record("skip detail on switch", checkSkipDetailOnSwitch(root, glyphs, content));
    ok &= record("song comments", checkSongComments(root, glyphs, content));
    ok &= record("comments controller", checkCommentsController(root));
#ifdef Q_OS_DARWIN
    ok &= record("card material cache", checkCardMaterialCache());
#endif
    ok &= record("collection card", checkCollectionCard(root, glyphs, content));
    ok &= record("player bar", checkPlayerBar(glyphs));
    ok &= record("player input", checkPlayerInput(root, glyphs, content));
    ok &= record("scene archive drag", checkSceneArchiveDrag(root));
    int testCount = 0;

    for (const auto &provider : providers) {
        for (const bool dark : {false, true}) {
            testCount++;

            MusicLibrary *music = createTestMusicLibrary(&host, provider, content);
            HudSceneActions scene;
            QString requestedMode;
            scene.mode = [&](QString mode) { requestedMode = mode; };
            scene.theme = [](bool) {};
            NativeHud hud(&host, &glyphs, music, scene);
            hud.dark = dark;
            hud.themeMode = dark ? "dark" : "light";
            hud.motion.set(true, 0, true);
            const auto discoverTabs = ProviderRegistry::instance().discoverTabs(provider);
            const auto hasDiscoverTab = [&](const QString &id) {
                for (const auto &value : discoverTabs) {
                    if (value.toObject()["id"].toString() == id) {
                        return true;
                    }
                }
                return false;
            };

            // === 测试 1: 基础面板渲染 ===
            QJsonObject archiveFrame{{"mode", "archive"}, {"selected", 0}, {"detail", 1}, {"viewer", false}};
            hud.draw(archiveFrame, 1920, 50);

            // 封面与名称共享歌词入口，动作必须沿用现有页面迁移。
            const auto lyricsTarget = getHit(hud.hits, "player:lyrics");
            hud.action(lyricsTarget["action"].toString());
            if (lyricsTarget.isEmpty() || !hud.lyricsMode || requestedMode != "detail") {
                qCritical() << "Player song target failed to open lyrics";
                ok = false;
            }
            hud.lyricsMode = false;
            hud.draw(archiveFrame, 1920, 50);

            if (hud.commands.isEmpty()) {
                qCritical() << "Archive panel commands empty" << provider << (dark ? "dark" : "light");
                ok = false;
            }
            if (hud.hits.isEmpty()) {
                qCritical() << "Archive panel hits empty" << provider << (dark ? "dark" : "light");
                ok = false;
            }

            // 关闭遮罩必须恢复原绘制和命中；开启后只增加一个右侧遮罩。
            hud.action("archive-mask:0");
            hud.draw(archiveFrame, 1920, 50);
            const auto unmaskedCommands = hud.commands;
            const auto unmaskedHits = hud.hits;
            hud.action("archive-mask:100");
            hud.draw(archiveFrame, 1920, 50);
            int maskCount = 0;
            QJsonArray maskCommand;
            for (const auto &command : hud.commands) {
                const auto values = command.toArray();
                if (values.first() == "right-mask") {
                    ++maskCount;
                    maskCommand = values;
                }
            }
            if (maskCount == 1) {
                const auto maskStart = maskCommand.at(2).toDouble();
                const auto maskEnd = maskStart + maskCommand.at(3).toDouble();
                const auto discoverLeft = getHit(hud.hits, "discover")["x"].toDouble() + 10;
                const auto expectedEnd = discoverLeft;
                // 默认回归检查遮罩职责，不冻结渐变宽度、采样像素或渲染器的透明度舍入。
                const auto placed =
                    maskStart >= 0 && maskStart < maskEnd && std::abs(maskEnd - expectedEnd) <= 0.01;
                const auto color = maskCommand.at(1).toArray();
                const auto valid = color.size() >= 4 && color.at(3).toDouble() == 1 &&
                                   maskCommand.at(4).toDouble() >= maskEnd &&
                                   maskCommand.at(5).toDouble() > 0;
                if (!placed || !valid) {
                    qCritical() << "Mask must cover the right side from the discover entry";
                    ok = false;
                }
            }
            hud.action("archive-mask:0");
            hud.draw(archiveFrame, 1920, 50);
            if (maskCount != 1 || hud.commands != unmaskedCommands || hud.hits != unmaskedHits) {
                qCritical() << "Information mask did not restore original HUD";
                ok = false;
            }
            hud.action("archive-mask:150");
            if (hud.archiveMaskStrength != 100) {
                qCritical() << "Mask strength exceeded upper bound";
                ok = false;
            }
            hud.action("archive-mask:-10");
            if (hud.archiveMaskStrength != 0) {
                qCritical() << "Mask strength exceeded lower bound";
                ok = false;
            }
            hud.action("archive-mask:50");
            const auto originalItem = music->current;
            for (const auto &kind : {"song", "playlist", "album", "artist"}) {
                music->current["kind"] = kind;
                hud.draw(archiveFrame, 1920, 50);
                int informationMasks = 0;
                for (const auto &command : hud.commands) {
                    if (command.toArray().first() == "right-mask") {
                        ++informationMasks;
                    }
                }
                if (informationMasks != 1) {
                    qCritical() << "Information mask missing for archive kind" << kind;
                    ok = false;
                }
            }
            music->current = originalItem;

            // === 测试 2: Settings 面板功能 ===
#ifdef Q_OS_DARWIN
            // Apple 的帧生成行只在 MetalFX 能力可用时出现；测试里先落一份可用快照。
            RhineFg::publishCapability(true, true, true);
#endif
            hud.openModal("settings");
            hud.draw(archiveFrame, 1920, 50);
            const auto settingsCloseHit = getHit(hud.hits, "close-modal");
            // 验证 settings 面板渲染
            if (!hasAction(hud.hits, "close-modal")) {
                qCritical() << "Settings panel missing close button" << provider << (dark ? "dark" : "light");
                ok = false;
            }

            if (!hasAction(hud.hits, "expand:quality") || hasAction(hud.hits, "music:project-home")) {
                qCritical() << "Settings section order failed" << provider << dark;
                ok = false;
            }

            // Schema 的 setting:<id>:<value> 路由必须真实更新 HUD 缓存与场景主题。
            const bool settingsInitialDark = hud.dark;
            hud.action("setting:theme:dark");
            if (!hud.dark) {
                qCritical() << "Schema theme setting did not switch to dark";
                ok = false;
            }
            hud.action("setting:theme:light");
            if (hud.dark) {
                qCritical() << "Schema theme setting did not switch to light";
                ok = false;
            }
            hud.action(settingsInitialDark ? "setting:theme:dark" : "setting:theme:light");
            hud.draw(archiveFrame, 1920, 50);

            const QStringList requiredSettings{"theme",
                                               "motion",
                                               "startup-animation",
                                               "detail-autoplay",
                                               "skip-detail-on-switch",
                                               "single-play-mode",
                                               "quality",
                                               "disc-rotation",
                                               "update:check",
                                               "replay",
                                               "settings:restore-defaults"};
            QStringList reachableSettings = requiredSettings;
            reachableSettings.append("performance:toggle");
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN)
            // 关闭行为只在持有托盘入口的桌面平台出现。
            reachableSettings.append("close-behavior");
#endif
#ifdef Q_OS_DARWIN
            // 帧生成开关仅 Apple 可见；能力可用时标题区应能命中切换动作。
            reachableSettings.append("fg");
#endif
#if RHINE_SENTRY
            // 诊断行始终可点击，便于未配置或关闭遥测时在行内显示原因。
            reachableSettings.append("sentry:diagnose");
#endif
            QSet<QString> visibleSettings;
#if RHINE_SENTRY
            bool sentryDiagnosticLabelOk = false;
#endif
            QStringList categories{QString()};
            const bool desktopSettings = hasAction(hud.hits, "settings:category:playback");
            if (desktopSettings) {
                categories = {"playback", "lyrics", "interface", "sources", "graphics", "storage"};
                reachableSettings.append({"expand:lyrics-font-scale", "expand:lyrics-blur", "plugins"});
                if constexpr (LyricPronunciation::Available) {
                    reachableSettings.append("expand:cantonese-spelling");
                }
                const auto targetLabel = hud.themeMode == "light" ? QStringLiteral("暗色") : QStringLiteral("亮色");
                hud.setSettingsSearch(QStringLiteral("界面配色 ") + targetLabel);
                hud.draw(archiveFrame, 1920, 50);
                if (getHit(hud.hits, "settings:found:0").value("label") != "界面配色" ||
                    hasAction(hud.hits, "expand:quality")) {
                    qCritical() << "Settings search did not match the setting title and option" << provider << dark;
                    ok = false;
                }
                hud.action("settings:found:0");
                hud.draw(archiveFrame, 1920, 50);
                if (!hasAction(hud.hits, "expand:theme") ||
                    !hud.state().value("settingsSearchText").toString().isEmpty()) {
                    qCritical() << "Settings search did not jump to the matching control" << provider << dark;
                    ok = false;
                }
                hud.action("settings:search");
                hud.key("Tab", false);
                if (hud.state().value("settingsSearchFocus").toBool()) {
                    qCritical() << "Tab did not leave the settings search" << provider << dark;
                    ok = false;
                }
                constexpr double narrowDesktopWidth = 1200.;
                hud.draw(archiveFrame, narrowDesktopWidth, 50);
                hud.action("settings:index");
                hud.draw(archiveFrame, narrowDesktopWidth, 50);
                if (!hasAction(hud.hits, "settings:category:lyrics") || hasAction(hud.hits, "expand:theme")) {
                    qCritical() << "Narrow desktop settings did not start at the categories" << provider << dark;
                    ok = false;
                }
                hud.action("settings:category:lyrics");
                hud.draw(archiveFrame, narrowDesktopWidth, 50);
                if (!hasAction(hud.hits, "expand:lyrics-blur") ||
                    hasAction(hud.hits, "settings:category:graphics")) {
                    qCritical() << "Narrow desktop settings did not open the category" << provider << dark;
                    ok = false;
                }
            }
            for (const auto &category : categories) {
                if (!category.isEmpty()) {
                    hud.action("settings:category:" + category);
                }
                hud.draw(archiveFrame, 1920, 50);
                for (double offset = 0;; offset += 400) {
                    hud.settingsScroll = std::min(offset, hud.settingsScrollMaximum());
                    hud.draw(archiveFrame, 1920, 50);
                    for (const auto &value : hud.hits) {
                        const auto hit = value.toObject();
                        visibleSettings.insert(hit["action"].toString());
#if RHINE_SENTRY
                        sentryDiagnosticLabelOk |= hit["action"].toString() == "sentry:diagnose" &&
                                                   hit["label"].toString() == "遥测诊断";
#endif
                    }
                    if (hud.settingsScroll == hud.settingsScrollMaximum()) {
                        break;
                    }
                }
            }
            for (const auto &setting : reachableSettings) {
                if (!visibleSettings.contains(setting)) {
                    qCritical() << "Missing reachable setting:" << setting << provider << dark;
                    ok = false;
                }
            }
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN)
            SettingsSchema::SettingsContext debugContext;
            debugContext.host = &host;
            const auto *debugSetting = SettingsSchema::find("debug-mode");
            const bool debugModeReachable =
                debugSetting && SettingsSchema::enabled(*debugSetting, debugContext);
            if (visibleSettings.contains("debug-mode") != debugModeReachable) {
                qCritical() << "Debug mode reachability does not match telemetry state" << provider << dark;
                ok = false;
            }
#endif
#if RHINE_SENTRY
            if (!sentryDiagnosticLabelOk) {
                qCritical() << "Telemetry diagnostic action lost its label" << provider << dark;
                ok = false;
            }
#endif
#ifdef Q_OS_DARWIN
            // Apple 默认同步呈现；设置页仍隐藏该行，诊断覆盖由启动配置负责。
            if (hud.vsync != RhineFg::metalVSyncEnabled() || visibleSettings.contains("vsync")) {
                qCritical() << "Apple platforms should hide the vsync setting" << provider << dark;
                ok = false;
            }
#endif

            const QStringList projectActions{"project-home", "project-rhine", "project-lyricsx",
                                             "project-lyricskit", "project-lyrimuse"};
            // 链接应可滚动到达；列数、按钮高度和间距属于可调整的视觉设计。
            for (const auto &action : projectActions) {
                if (!visibleSettings.contains("music:" + action)) {
                    qCritical() << "Missing reachable project link:" << action << provider << dark;
                    ok = false;
                }
            }

            // 滚动回顶部继续其他测试
            {
                const auto bounds = hud.modalBounds(1920);
                hud.wheel(bounds.center().x(), bounds.top() + 500, 120, -1, -10000.);
                hud.draw(archiveFrame, 1920, 50);
            }

#ifdef Q_OS_MACOS
            {
                const bool wasOffline = host.offline;
                host.offline = false;
                hud.action("menu-bar-lyrics:open");
                hud.draw(archiveFrame, 1920, 50);
                const auto translationOn = getHit(hud.hits, "menu-bar-lyrics:translation:on");
                const auto translationOff = getHit(hud.hits, "menu-bar-lyrics:translation:off");
                if (hud.modal != "menu-bar-lyrics" || translationOn.isEmpty() || translationOff.isEmpty() ||
                    translationOn["label"].toString() != QStringLiteral("歌词显示 翻译") ||
                    translationOff["label"].toString() != QStringLiteral("歌词显示 原文")) {
                    qCritical() << "Menu-bar lyric translation controls are missing or mislabeled";
                    ok = false;
                }

                hud.action("menu-bar-lyrics:translation:on");
                if (!MacMenuBar::usesTranslation(host.preference(MacMenuBar::TranslationPreference))) {
                    qCritical() << "Menu-bar lyric translation option was not persisted";
                    ok = false;
                }
                hud.action("menu-bar-lyrics:translation:off");
                if (MacMenuBar::usesTranslation(host.preference(MacMenuBar::TranslationPreference))) {
                    qCritical() << "Menu-bar lyric original option was not persisted";
                    ok = false;
                }

                host.setPreference(MacMenuBar::TranslationPreference, {});
                hud.action("menu-bar-lyrics:back");
                hud.draw(archiveFrame, 1920, 50);
                const bool translationAfterReset =
                    MacMenuBar::usesTranslation(host.preference(MacMenuBar::TranslationPreference));
                if (hud.modal != "settings" || translationAfterReset) {
                    qCritical() << "Menu-bar lyric settings did not restore the default original lyrics";
                    ok = false;
                }
                host.offline = wasOffline;
            }
#endif

            // === 测试 3: 设置项切换功能 ===
            const bool initialStartupAnim = hud.startupAnimation;
            hud.action("startup-animation");
            const bool toggledStartupAnim = hud.startupAnimation;
            hud.action("startup-animation");
            const bool restoredStartupAnim = hud.startupAnimation;

            if (initialStartupAnim == toggledStartupAnim || restoredStartupAnim != initialStartupAnim) {
                qCritical() << "Startup animation toggle failed" << provider << (dark ? "dark" : "light");
                ok = false;
            }

            const auto startupPreference = host.preference("startup-animation");
            hud.action("replay");
            if (requestedMode != "boot" || !hud.modal.isEmpty() || hud.closing ||
                hud.startupAnimation != initialStartupAnim ||
                host.preference("startup-animation") != startupPreference) {
                qCritical()
                    << "Manual initialization must close settings without changing startup preference";
                ok = false;
            }
            hud.draw({{"mode", "boot"}}, 1920, 50);
            hud.key("Enter", false);
            if (requestedMode != "archive" || !hud.modal.isEmpty()) {
                qCritical() << "Enter must dismiss the startup animation and open the archive";
                ok = false;
            }
            hud.openModal("settings");
            if (desktopSettings) {
                hud.action("settings:category:graphics");
            }
            hud.draw(archiveFrame, 1920, 50);

            // === 测试 4: 设置面板滚动功能 ===
            const auto bounds = hud.modalBounds(1920);

            // 向下滚动到底部
            hud.wheel(bounds.center().x(), bounds.top() + 500, -120, 1, 10000.);
            hud.draw(archiveFrame, 1920, 50);

            // 验证滚动到最大值
            const bool atEnd = hud.settingsScroll == hud.settingsScrollMaximum();
            if (!atEnd) {
                qCritical() << "Settings scroll to bottom failed" << provider << (dark ? "dark" : "light")
                            << "scroll:" << hud.settingsScroll << "max:" << hud.settingsScrollMaximum();
                ok = false;
            }

            // 验证标题固定、内容裁剪
            bool headerFixed = false;
            bool contentClipped = true;
            for (const auto &value : hud.hits) {
                const auto hit = value.toObject();
                const auto action = hit["action"].toString();
                if (action == "close-modal") {
                    headerFixed = hit == settingsCloseHit;
                } else if (!action.startsWith("settings:scroll-") && !hit["fixed"].toBool()) {
                    const double hitTop = hit["y"].toDouble();
                    const double hitBottom = hitTop + hit["height"].toDouble();
                    const double viewportTop = bounds.top() + NativeHud::SettingsViewportTop;
                    const double viewportBottom = bounds.top() + NativeHud::SettingsViewportBottom;
                    contentClipped &= (hitTop >= viewportTop && hitBottom <= viewportBottom);
                }
            }

            if (!headerFixed) {
                qCritical() << "Settings header not fixed" << provider << (dark ? "dark" : "light");
                ok = false;
            }
            if (!contentClipped) {
                qCritical() << "Settings content not clipped" << provider << (dark ? "dark" : "light");
                ok = false;
            }

            // 向上滚动回顶部
            hud.wheel(bounds.center().x(), bounds.top() + 500, 120, -1, -10000.);
            const bool atStart = hud.settingsScroll == 0;
            if (!atStart) {
                qCritical() << "Settings scroll to top failed" << provider << (dark ? "dark" : "light");
                ok = false;
            }

            // 平滑滚轮的后续帧只补送距离，不再带有角度增量，仍需继续滚动。
            hud.wheel(bounds.center().x(), bounds.top() + 500, 0, 0, 75.);
            if (hud.settingsScroll != 75.) {
                qCritical() << "Settings smoothed wheel frame failed" << provider << (dark ? "dark" : "light")
                            << "scroll:" << hud.settingsScroll;
                ok = false;
            }

            // 测试滚动按钮
            hud.action("settings:scroll-down");
            const bool scrolledDown = hud.settingsScroll > 0;
            if (!scrolledDown) {
                qCritical() << "Settings scroll-down action failed" << provider << (dark ? "dark" : "light");
                ok = false;
            }

            // 桌面恢复分类滚动位置，移动端维持原来的进入行为。
            const auto priorSettingsScroll = hud.settingsScroll;
            hud.openModal("settings");
            const bool reset = hud.settingsScroll == (desktopSettings ? priorSettingsScroll : 0.);
            if (!reset) {
                qCritical() << "Settings scroll restoration failed" << provider << (dark ? "dark" : "light");
                ok = false;
            }

            // === 测试 5: Detail 面板 ===
            QJsonObject detailFrame{{"mode", "detail"}, {"selected", 1}, {"detail", 1}, {"viewer", false}};
            hud.modal.clear();
            hud.draw(detailFrame, 1920, 50);

            // 卡片改版只能调整内部；不同宽度与标签页仍沿用原外框和动作路由。
            for (const double stageWidth : {1280.0, 1920.0, 2560.0}) {
                const auto left = stageWidth * 0.56 - 24;
                const QRectF expected(left, 260, stageWidth - left - 35, 696);
                if (hud.detailBounds(stageWidth) != expected) {
                    qCritical() << "Song card changed its external geometry" << stageWidth;
                    ok = false;
                }
                for (const auto &detailTab : {"overview", "notes", "history"}) {
                    hud.tab = detailTab;
                    hud.draw(detailFrame, stageWidth, 50);
                    const QStringList cardActions{"music:play", "music:enqueue", "music:play-next",
                                                  "music:artist:0", "music:open-album", "tab:overview",
                                                  "tab:notes", "tab:history"};
                    for (const auto &action : cardActions) {
                        const auto target = getHit(hud.hits, action);
                        const QRectF rectangle(target["x"].toDouble(), target["y"].toDouble(),
                                               target["width"].toDouble(), target["height"].toDouble());
                        if (target.isEmpty() || !expected.contains(rectangle)) {
                            qCritical() << "Song card lost or moved an action outside its bounds" << action;
                            ok = false;
                        }
                    }
                    if (hud.tab == "history" && !hasAction(hud.hits, "music:album-track:0")) {
                        qCritical() << "Song card lost same-album navigation";
                        ok = false;
                    }
                    const auto playTarget = getHit(hud.hits, "music:play");
                    const auto queueTarget = getHit(hud.hits, "music:enqueue");
                    const auto tabTarget = getHit(hud.hits, "tab:overview");
                    if (playTarget["height"] != queueTarget["height"] ||
                        queueTarget["y"].toDouble() + queueTarget["height"].toDouble() >
                            tabTarget["y"].toDouble()) {
                        qCritical() << "Song button rows differ in height or overlap the album tabs";
                        ok = false;
                    }
                }
            }
            hud.tab = "overview";
            hud.draw(detailFrame, 1920, 50);

            // 入队反馈必须对应真实结果；下一首同时完成入队或移动，且不打断当前播放。
            const auto savedQueue = music->player.queue.items();
            const auto savedPlaying = music->player.current;
            const auto savedIndex = music->player.queue.index();
            const auto savedSelection = music->current;
            music->player.queue.replace(QJsonArray{song(1), song(2), song(3)});
            music->player.current = song(2);
            music->player.queue.select(1);
            music->current = song(4);
            const auto playbackState = music->player.state;
            const auto enqueueHit = getHit(hud.hits, "music:enqueue");
            const auto nextHit = getHit(hud.hits, "music:play-next");
            const auto queueHit = getHit(hud.hits, "player:open");
            hud.action("music:enqueue");
            hud.draw(detailFrame, 1920, 50);
            if (music->player.queue.at(music->player.queue.size() - 1)["id"] != "4" ||
                !hasHudText(hud, "已加入播放队列") || getHit(hud.hits, "music:enqueue") != enqueueHit ||
                getHit(hud.hits, "player:open") != queueHit) {
                qCritical() << "Queue append did not confirm the actual result";
                ok = false;
            }
            hud.action("music:play-next");
            hud.draw(detailFrame, 1920, 50);
            if (music->player.queue.size() != 4 || music->player.queue.at(2)["id"] != "4" ||
                !hasHudText(hud, "已设为下一首") || hasHudText(hud, "已加入播放队列") ||
                getHit(hud.hits, "music:play-next") != nextHit) {
                qCritical() << "Play-next did not move an existing item and confirm it";
                ok = false;
            }
            const auto feedbackCapture = qEnvironmentVariable("RHINE_HUD_CAPTURE_DIR");
            if (provider == providers.first() && !feedbackCapture.isEmpty()) {
                QDir().mkpath(feedbackCapture);
                QImage image(1920, 1080, QImage::Format_ARGB32_Premultiplied);
                image.fill(dark ? QColor("#11181B") : QColor("#EAE5E1"));
                QPainter painter(&image);
                glyphs.commands(painter, hud.commands, [&host](QString key) { return host.image(key); });
                painter.end();
                image.save(feedbackCapture +
                           (dark ? "/queue-feedback-dark.png" : "/queue-feedback-light.png"));
            }
            {
                const auto waitFeedback = [](int milliseconds) {
                    QElapsedTimer elapsed;
                    elapsed.start();
                    while (elapsed.elapsed() < milliseconds) {
                        QCoreApplication::processEvents();
                        QThread::msleep(5);
                    }
                    QCoreApplication::processEvents();
                };
                // 最近一次操作替换上一条确认并重新计时。
                waitFeedback(1200);
                hud.action("music:enqueue");
                waitFeedback(1100);
                hud.draw(detailFrame, 1920, 50);
                if (!hasHudText(hud, "已加入播放队列") || hasHudText(hud, "已设为下一首")) {
                    qCritical() << "Latest queue feedback did not restart its timer";
                    ok = false;
                }
                waitFeedback(1300);
                hud.draw(detailFrame, 1920, 50);
                if (hasHudText(hud, "已加入播放队列")) {
                    qCritical() << "Queue action feedback stayed visible after its timer expired";
                    ok = false;
                }
                // 恢复下一个队列断言的前置顺序。
                hud.action("music:play-next");
            }
            music->current = song(5);
            hud.action("music:play-next");
            music->current = song(1);
            hud.action("music:play-next");
            if (music->player.queue.size() != 5 || music->player.queue.index() != 0 ||
                music->player.queue.at(1)["id"] != "1" || music->player.queue.at(2)["id"] != "5" ||
                music->player.current["id"] != "2" || music->player.state != playbackState) {
                qCritical() << "Play-next failed new insertion or preserved-current semantics";
                ok = false;
            }
            music->current = song(1);
            music->current.remove("id");
            hud.action("music:enqueue");
            hud.draw(detailFrame, 1920, 50);
            if (!hasHudText(hud, "未能加入队列，请重试") || hasHudText(hud, "已设为下一首") ||
                music->player.queue.size() != 5) {
                qCritical() << "Rejected queue action did not replace the previous confirmation";
                ok = false;
            }
            music->player.queue.replace(savedQueue);
            music->player.queue.select(savedIndex);
            music->player.current = savedPlaying;
            music->current = savedSelection;

            if (hud.commands.isEmpty()) {
                qCritical() << "Detail panel commands empty" << provider << (dark ? "dark" : "light");
                ok = false;
            }

            // === 测试 6: 其他关键面板存在性检查 ===
            hud.openModal("settings");
            hud.action("settings:category:sources");
            hud.draw(archiveFrame, 1920, 50);
            if (hud.modal != "settings" || !hasAction(hud.hits, "provider:siren") ||
                !hasAction(hud.hits, "plugins") || hasAction(hud.hits, "provider") ||
                getHit(hud.hits, "provider:" + provider)["label"].toString() !=
                    ProviderRegistry::instance().name(provider)) {
                qCritical() << "Provider cards are not descriptor-driven" << provider
                            << (dark ? "dark" : "light");
                ok = false;
            }
            const auto sirenCard = getHit(hud.hits, "provider:siren");
            const auto pluginsCard = getHit(hud.hits, "plugins");
            if (desktopSettings && sirenCard["y"] != pluginsCard["y"]) {
                qCritical() << "Desktop music sources did not place the bundled cards in one row";
                ok = false;
            }
            if (desktopSettings && !music->isSiren() &&
                !hasAction(hud.hits, music->isLocal() ? "discover"
                                                     : (music->uid.isEmpty() ? "music:login" : "music:logout"))) {
                qCritical() << "Desktop music sources lost the current platform action" << provider;
                ok = false;
            }
            if (desktopSettings) {
                hud.setSettingsSearch(QStringLiteral("插件管理"));
                hud.draw(archiveFrame, 1920, 50);
                hud.action("settings:search-submit");
                hud.draw(archiveFrame, 1920, 50);
                if (!hasAction(hud.hits, "plugins") ||
                    !hud.state().value("settingsSearchText").toString().isEmpty()) {
                    qCritical() << "Plugin search did not reveal the card in music sources";
                    ok = false;
                }
            }
            hud.openModal("plugins");
            hud.draw(archiveFrame, 1920, 50);
            const auto pluginBounds = hud.modalBounds(1920);
            const auto pluginUsable = pluginBounds.width() - 106;
            const auto pluginColumn = (pluginUsable - NativeHud::PluginColumnGap) / 2;
            const QRectF marketViewport(pluginBounds.x() + 53, pluginBounds.y() + NativeHud::PluginListTop,
                                        pluginColumn - 18,
                                        NativeHud::PluginListBottom - NativeHud::PluginListTop);
            const QRectF installedViewport(pluginBounds.x() + 53 + pluginColumn + NativeHud::PluginColumnGap,
                                           pluginBounds.y() + NativeHud::PluginListTop, pluginColumn - 18,
                                           NativeHud::PluginListBottom - NativeHud::PluginListTop);
            if (marketViewport.intersects(installedViewport) ||
                marketViewport.right() >= installedViewport.left() || hud.pluginMarketScroll != 0 ||
                hud.pluginInstalledScroll != 0) {
                qCritical()
                    << "Plugin marketplace and installed lists did not split into independent columns";
                ok = false;
            }
            hud.pluginMarketScroll = 0;
            hud.pluginInstalledScroll = 0;
            hud.wheel(installedViewport.center().x(), installedViewport.center().y() + hud.motion.offset, -1,
                      1, std::nullopt);
            if (hud.pluginMarketScroll != 0) {
                qCritical() << "Installed plugin scrolling moved the marketplace list";
                ok = false;
            }
            hud.pluginMarketScroll = 0;
            hud.pluginInstalledScroll = 0;
            hud.wheel(marketViewport.center().x(), marketViewport.center().y() + hud.motion.offset, -1, 1,
                      std::nullopt);
            if (hud.pluginInstalledScroll != 0) {
                qCritical() << "Marketplace scrolling moved the installed plugin list";
                ok = false;
            }
            const QStringList criticalPanels = {"search", "login", "player", "confirm"};
            for (const auto &panel : criticalPanels) {
                hud.openModal(panel);
                hud.draw(archiveFrame, 1920, 50);

                QJsonObject smsMethod;
                for (const auto &value : ProviderRegistry::instance().loginMethods(provider)) {
                    const auto method = value.toObject();
                    if (method["type"].toString() == "sms") {
                        smsMethod = method;
                        break;
                    }
                }
                if (panel == "login" && !smsMethod.isEmpty()) {
                    const auto method = smsMethod["id"].toString();
                    if (!hasAction(hud.hits, "music:login-method:" + method)) {
                        qCritical() << "Descriptor SMS login method is missing" << provider;
                        ok = false;
                    }
                    hud.action("music:login-method:" + method);
                    if (music->loginMethod != method) {
                        qCritical() << "SMS login action was not accepted" << provider;
                        ok = false;
                    }
                }

                if (hud.commands.isEmpty()) {
                    qCritical() << "Panel commands empty:" << panel << provider << (dark ? "dark" : "light");
                    ok = false;
                }
                if (!hasAction(hud.hits, "close-modal") && panel != "player") {
                    qCritical() << "Panel missing close button:" << panel << provider
                                << (dark ? "dark" : "light");
                    ok = false;
                }
            }

            // === 测试 7: 每日推荐资料库入口 ===
            // 固定外框内连续滚动：首屏两个特殊卡加五列方形档案，底部可访问最后一项。
            music->discover->tab = "playlists";
            const auto originalMore = music->discover->more;
            music->discover->more = false;
            hud.openModal("discover");
            for (const double stageWidth : {1280.0, 1920.0, 2560.0}) {
                hud.discoverScroll = 0;
                hud.draw(archiveFrame, stageWidth, 50);
                const auto modalWidth = std::min(1260.0, stageWidth - 100);
                const QRectF expected((stageWidth - modalWidth) / 2, 122, modalWidth, 836);
                if (hud.modalBounds(stageWidth) != expected) {
                    qCritical() << "Discovery redesign changed its external bounds";
                    ok = false;
                }
                QVector<QRectF> cards;
                for (int index = 0; index < 7; ++index) {
                    const auto target = getHit(hud.hits, "discover:item:" + QString::number(index));
                    const QRectF rectangle(target["x"].toDouble(), target["y"].toDouble(),
                                           target["width"].toDouble(), target["height"].toDouble());
                    if (target.isEmpty() || !expected.contains(rectangle)) {
                        qCritical() << "Discovery card missing or outside panel" << index << stageWidth;
                        ok = false;
                    }
                    for (const auto &previous : cards) {
                        if (previous.intersects(rectangle)) {
                            qCritical() << "Discovery item hit targets overlap";
                            ok = false;
                        }
                    }
                    if (index >= 2 && (!cards.isEmpty() && index > 2) && rectangle.y() != cards.last().y()) {
                        qCritical() << "Discovery archive must have five cards per row";
                        ok = false;
                    }
                    cards.append(rectangle);
                }
                if (hasAction(hud.hits, "discover:next") || hasAction(hud.hits, "discover:prev")) {
                    qCritical() << "Discovery content still uses pagination controls";
                    ok = false;
                }
                const auto viewport =
                    DiscoverMusicCard::layout(expected, music->discover->items.size()).viewport;
                // 标题和面板之外的滚动不应移动档案，触控板的连续距离则应精确累计。
                hud.wheel(expected.center().x(), expected.top() + 150, -120, 1, 75.);
                if (hud.discoverScroll != 0) {
                    qCritical() << "Discovery header intercepted archive scrolling";
                    ok = false;
                }
                hud.wheel(viewport.center().x(), viewport.center().y(), 0, 0, 75.);
                if (hud.discoverScroll != 75) {
                    qCritical() << "Discovery lost continuous trackpad distance";
                    ok = false;
                }
                hud.wheel(viewport.center().x(), viewport.center().y(), -120, 1, 10000.);
                hud.draw(archiveFrame, stageWidth, 50);
                const auto last = music->discover->items.size() - 1;
                if (!hasAction(hud.hits, "discover:item:" + QString::number(last)) ||
                    hasAction(hud.hits, "discover:item:0") ||
                    hud.discoverScroll != hud.discoverScrollMaximum) {
                    qCritical() << "Discovery scrolling lost the last archive or retained special cards";
                    ok = false;
                }
                for (const auto &value : hud.hits) {
                    const auto target = value.toObject();
                    if (!target["action"].toString().startsWith("discover:item:")) {
                        continue;
                    }
                    const QRectF rectangle(target["x"].toDouble(), target["y"].toDouble(),
                                           target["width"].toDouble(), target["height"].toDouble());
                    if (!viewport.contains(rectangle)) {
                        qCritical() << "Scrolled archive hit target escaped its viewport";
                        ok = false;
                    }
                }
                hud.wheel(viewport.center().x(), viewport.center().y(), 120, -1, -10000.);
            }
            music->discover->more = originalMore;
            hud.categoryPicker = true;
            music->discover->tab = "categories";
            music->discover->categories = {};
            music->discover->categoriesLoading = false;
            music->discover->categoryStatus = QStringLiteral("网络不可用");
            hud.draw(archiveFrame, 1920, 51);
            bool desktopCategoryFailure = false;
            for (const auto &value : hud.commands) {
                const auto command = value.toArray();
                desktopCategoryFailure =
                    desktopCategoryFailure || (command.first() == "text" && command.at(1) == "分类读取失败");
            }
            if (!desktopCategoryFailure || !hasAction(hud.hits, "discover:categories-retry")) {
                qCritical() << "Desktop discovery category failure lost its status or retry entry";
                ok = false;
            }
            hud.categoryPicker = false;
            music->discover->categoryStatus.clear();
            music->discover->tab = "playlists";
            hud.draw(archiveFrame, 1920, 51.1);
            const auto originalFirst = music->discover->items.first();
            const auto originalThird = music->discover->items.at(2);
            const QString coverKey = "file:///rhine-offline/discovery-cover.png";
            QImage wideCover(200, 100, QImage::Format_RGB32);
            wideCover.fill(Qt::green);
            host.fixtureImage(coverKey, wideCover);
            auto covered = originalFirst.toObject();
            covered["cover"] = coverKey;
            music->discover->items[0] = covered;
            const QString squareKey = "file:///rhine-offline/discovery-square.png";
            QImage squareCover(100, 100, QImage::Format_RGB32);
            squareCover.fill(Qt::blue);
            host.fixtureImage(squareKey, squareCover);
            auto squareEntry = originalThird.toObject();
            squareEntry["cover"] = squareKey;
            music->discover->items[2] = squareEntry;
            hud.draw(archiveFrame, 1920, 50);
            bool aspectPreserved = false;
            bool squarePreserved = false;
            bool framedCover = false;
            bool centeredTab = false;
            const auto selectedTab = getHit(hud.hits, "discover:tab:playlists");
            const auto tabCenter = selectedTab["x"].toDouble() + selectedTab["width"].toDouble() / 2;
            for (const auto &value : hud.commands) {
                const auto command = value.toArray();
                if (command.first() == "rotate") {
                    framedCover = std::abs(command.at(1).toDouble() - 0.0872664626) < 0.00001;
                }
                if (command.first() == "text" && command.at(1) == "推荐歌单") {
                    const auto center = command.at(2).toDouble() + glyphs.width("推荐歌单", 12) / 2;
                    centeredTab = std::abs(center - tabCenter) < 0.01;
                }
                if (command.size() == 6 && command.first() == "image" && command.at(1) == squareKey) {
                    squarePreserved = std::abs(command.at(4).toDouble() - command.at(5).toDouble()) < 0.01;
                }
                if (command.size() == 6 && command.first() == "image" && command.at(1) == coverKey) {
                    aspectPreserved =
                        std::abs(command.at(4).toDouble() / command.at(5).toDouble() - 2) < 0.001;
                }
            }
            if (!aspectPreserved || !squarePreserved || !framedCover || !centeredTab) {
                qCritical() << "Discovery cover or centered tabs regressed" << aspectPreserved
                            << squarePreserved << framedCover << centeredTab;
                ok = false;
            }
            if (hasDiscoverTab("daily")) {
                music->discover->items[0] = originalFirst;
                music->discover->items[2] = originalThird;
                music->discover->tab = "daily";
                hud.openModal("discover");
                hud.draw(archiveFrame, 1920, 50);
                if (!hasAction(hud.hits, "discover:open")) {
                    qCritical() << provider << "daily discover missing library button"
                                << (dark ? "dark" : "light");
                    ok = false;
                }
                hud.action("discover:open");
                if (!music->directory || music->directory->songs.size() != music->discover->items.size()) {
                    qCritical() << provider << "daily discover did not open as playlist directory"
                                << (dark ? "dark" : "light");
                    ok = false;
                }
                music->leaveDirectory(false);
            }

            // === 测试 8: 分类歌单列表选择 ===
            if (hasDiscoverTab("categories")) {
                music->discover->tab = "categories";
            music->discover->category = "1";
            music->discover->categories = QJsonArray{
                QJsonObject{{"id", "1"}, {"name", "甲"}},
                QJsonObject{{"id", "2"}, {"name", "乙"}},
            };
            hud.openModal("discover");
            hud.draw(archiveFrame, 1920, 50);
            if (!hasAction(hud.hits, "discover:categories")) {
                qCritical() << provider << "category selector missing" << (dark ? "dark" : "light");
                ok = false;
            }
            hud.action("discover:categories");
            hud.draw(archiveFrame, 1920, 50);
            if (!hasAction(hud.hits, "discover:category:1") || !hasAction(hud.hits, "discover:category:2")) {
                qCritical() << provider << "category list missing choices" << (dark ? "dark" : "light");
                ok = false;
            }
            {
                music->discover->categories = {};
                for (int index = 0; index < NativeHud::CategoryPageSize; ++index) {
                    music->discover->categories.append(QJsonObject{{"id", "edge-" + QString::number(index)},
                                                                   {"name", QString::number(index)}});
                }
                hud.categoryPage = 0;
                hud.action("discover:category-page:next");
                hud.draw(archiveFrame, 1920, 50);
                if (!hasAction(hud.hits, "discover:category:edge-39")) {
                    qCritical() << "Discovery category pagination omitted the final entry after All";
                    ok = false;
                }
            }
            }

            // 队列卡片
            ++testCount;
            hud.openModal("player");
            const auto queueBounds = hud.modalBounds(1920);
            hud.draw(archiveFrame, 1920, 50);
            if (queueBounds != QRectF(330, 122, 1260, 836)) {
                qCritical() << "Queue card changed geometry or exposed transport controls";
                ok = false;
            }
            for (const auto &mode : {QString("off"), QString("all"), QString("one"), QString("shuffle")}) {
                const auto action = "player:mode:" + mode;
                if (!hasAction(hud.hits, action)) {
                    qCritical() << "Queue playback mode missing" << mode;
                    ok = false;
                }
                hud.action(action);
                if (music->player.mode != mode) {
                    qCritical() << "Queue mode selection did not reach player" << mode;
                    ok = false;
                }
            }
            for (const auto &value : hud.hits) {
                const auto hit = value.toObject();
                const QRectF rect(hit["x"].toDouble(), hit["y"].toDouble(), hit["width"].toDouble(),
                                  hit["height"].toDouble());
                // 底部全局播放栏仍保留，不能把它误判为卡片内部控件。
                if (rect.top() > queueBounds.bottom()) {
                    continue;
                }
                if (!queueBounds.contains(rect) || hit["action"] == "player:toggle" ||
                    hit["action"] == "player:seek") {
                    qCritical() << "Queue action escaped the original card or exposed transport";
                    ok = false;
                }
            }

            const auto captureDirectory = qEnvironmentVariable("RHINE_QUEUE_CAPTURE_DIR");
            if (!providers.isEmpty() && provider == providers.first() && !captureDirectory.isEmpty()) {
                // 等待原弹窗入场结束，截图不能把透明首帧误当成最终界面。
                hud.draw(archiveFrame, 1920, 1000);
                QImage queueImage(1920, 1080, QImage::Format_ARGB32_Premultiplied);
                queueImage.fill(Qt::transparent);
                QPainter painter(&queueImage);
                glyphs.commands(painter, hud.commands, [](QString) { return QImage(); });
                painter.end();
                queueImage.save(captureDirectory + "/queue-card-" + (dark ? "dark" : "light") + ".png");
            }

            // 尾曲也必须出现在首行，不能为了填满七行把它推回页尾。
            QJsonArray localQueue;
            for (const auto &value : music->player.queue.items()) {
                auto track = value.toObject();
                track["provider"] = "local";
                track["url"] = "file:///rhine-queue-test-missing.wav";
                localQueue.append(track);
            }
            music->provider = "local";
            music->api.provider = "local";
            music->player.queue.replace(localQueue);
            const auto lastIndex = music->player.queue.size() - 1;
            music->player.current = music->player.queue.at(lastIndex);
            music->player.queue.select(lastIndex);
            hud.openModal("player");
            hud.draw(archiveFrame, 1920, 1100);
            const auto tailHit = getHit(hud.hits, "player:queue:" + QString::number(lastIndex));
            if (hud.queueOffset != lastIndex || tailHit["y"].toDouble() != queueBounds.y() + 358) {
                qCritical() << "Opening queue did not put the current final track first";
                ok = false;
            }
            hud.queueOffset = 3;
            hud.draw(archiveFrame, 1920, 1150);
            if (hud.queueOffset != 3) {
                qCritical() << "Queue repaint stole manual scrolling";
                ok = false;
            }
            const auto selectedHit = getHit(hud.hits, "player:queue:4");
            const auto removeHit = getHit(hud.hits, "player:remove:4");
            if (selectedHit.isEmpty() || removeHit.isEmpty() ||
                selectedHit["x"].toDouble() + selectedHit["width"].toDouble() > removeHit["x"].toDouble()) {
                qCritical() << "Queue selection and removal targets overlap or are missing";
                ok = false;
            }
            const auto queueBeforeClick = music->player.queue.items();
            const auto modeBeforeClick = music->player.mode;
            // 无效本地文件只验证播放分发与索引，不发起真实音乐 API 请求。
            hud.action("player:queue:4");
            if (music->player.queue.index() != 4 ||
                music->player.current != queueBeforeClick.at(4).toObject() ||
                music->player.queue.items() != queueBeforeClick || music->player.mode != modeBeforeClick) {
                qCritical() << "Queue click changed order or did not start the selected track";
                ok = false;
            }
            hud.openModal("player");
            if (hud.queueOffset != 4) {
                qCritical() << "Reopening queue did not follow the new current track";
                ok = false;
            }
            music->player.queue.clear();
            music->player.current = {};
            hud.openModal("player");
            hud.draw(archiveFrame, 1920, 1200);
            if (hud.queueOffset != 0 || hasAction(hud.hits, "player:queue:0")) {
                qCritical() << "Empty queue retained a song target or invalid scroll offset";
                ok = false;
            }

            delete music;
        }
    }

    {
        // 插件包导入与卸载走同一套用户插件目录，测试后必须恢复现场。
        QTemporaryDir source;
        const auto id = QStringLiteral("hud-import-fixture");
        const auto directory = source.path() + "/plugin";
        QDir().mkpath(directory);
        QFile manifest(directory + "/manifest.json");
        QFile entry(directory + "/plugin.cjs");
        const auto manifestValue = QJsonObject{{"schemaVersion", 2},
                                               {"apiVersion", "2.0"},
                                               {"id", id},
                                               {"version", "1.0.0"},
                                               {"entry", QJsonObject{{"file", "plugin.cjs"}}},
                                               {"display", QJsonObject{{"name", "HUD Import Fixture"}}},
                                               {"capabilities", QJsonObject{{"search", true}}}};
        if (!source.isValid() || !manifest.open(QIODevice::WriteOnly) || !entry.open(QIODevice::WriteOnly)) {
            qCritical() << "Cannot prepare plugin import fixture";
            ok = false;
        } else {
            manifest.write(QJsonDocument(manifestValue).toJson());
            entry.write("module.exports = { create() { return { dispatchNative() {} }; } };\n");
            manifest.close();
            entry.close();
            const auto importError = importPluginForCheck(host, directory);
            const auto detail = host.pluginDetail(id);
            const auto uninstallError = host.uninstallPlugin(id);
            ok &= record("plugin package import and uninstall",
                         importError.isEmpty() && detail["installed"].toBool() &&
                             detail["userInstalled"].toBool() && uninstallError.isEmpty() &&
                             !QDir(AppStorage::dataDirectory() + "/plugins/" + id).exists());
            QDir(AppStorage::dataDirectory() + "/plugins/.backup-" + id).removeRecursively();
            host.reloadPlugins();
        }
    }

    {
        // 验证桌面歌词锁按钮几何、位置锚点持久化与设置页动作。
        const QRect available(0, 25, 1920, 1055);
        const QSizeF singleLine(720, 84);
        const QSizeF doubleLine(720, 148);
        const QRectF emptyLock = DesktopLyrics::lockButtonRect(QSizeF(1, 1));
        const QRectF normalLock = DesktopLyrics::lockButtonRect(singleLine);
        const bool lockRectOk =
            emptyLock.isEmpty() && !normalLock.isEmpty() &&
            qAbs(normalLock.right() - (singleLine.width() - DesktopLyrics::LockButtonMargin)) < 0.01 &&
            qAbs(normalLock.center().y() - singleLine.height() / 2.0) < 0.01;

        const QVector<QRect> lShapedScreens{QRect(0, 0, 1920, 1080), QRect(1920, 0, 1440, 900)};
        const QVector<QRect> lShapedAvailable{QRect(0, 25, 1920, 1055), QRect(1920, 0, 1440, 900)};
        // 贴住无任务栏副屏底边时 y == 900，仍应命中副屏而非回退主屏。
        const QPoint secondaryBottomAnchor(2500, 900);
        const bool bottomAnchorScreenOk =
            DesktopLyrics::screenIndexForAnchor(secondaryBottomAnchor, lShapedScreens) == 1 &&
            DesktopLyrics::screenIndexForAnchor(QPoint(5000, 500), lShapedScreens) == -1;
        // 拖拽进入 L 形屏幕左下死区时，应约束在副屏可用区域内。
        const QRect deadZoneTarget = DesktopLyrics::targetBoundsForDrag(
            QPoint(2500, 1020), QRect(2140, 960, 720, 84), lShapedScreens, lShapedAvailable);
        const QPoint clampedFromDeadZone =
            DesktopLyrics::clampTopLeft(QPoint(2140, 960), singleLine, deadZoneTarget);
        const bool dragBoundsOk =
            deadZoneTarget == lShapedAvailable.at(1) &&
            (clampedFromDeadZone.y() + qRound(singleLine.height())) == lShapedAvailable.at(1).height();

        const QPoint savedAnchor(520, 600);
        const auto parsedValid = DesktopLyrics::parsePosition(DesktopLyrics::formatPosition(savedAnchor));
        const auto parsedNegative = DesktopLyrics::parsePosition(QStringLiteral("-300,480"));
        const bool parseOk = parsedValid == savedAnchor && parsedNegative == QPoint(-300, 480) &&
                             !DesktopLyrics::parsePosition(QString()).has_value() &&
                             !DesktopLyrics::parsePosition(QStringLiteral("bad")).has_value() &&
                             !DesktopLyrics::parsePosition(QStringLiteral("1,2,3")).has_value();

        const QPoint placedSingle = DesktopLyrics::placeAtAnchor(singleLine, savedAnchor, available);
        const QPoint placedDouble = DesktopLyrics::placeAtAnchor(doubleLine, savedAnchor, available);
        const QPoint clamped = DesktopLyrics::placeAtAnchor(singleLine, QPoint(5000, -100), available);
        const bool anchorOk =
            DesktopLyrics::anchorFromTopLeft(placedSingle, singleLine) == savedAnchor &&
            placedDouble.x() == placedSingle.x() &&
            (placedDouble.y() + qRound(doubleLine.height())) ==
                (placedSingle.y() + qRound(singleLine.height())) &&
            clamped.x() == available.x() + available.width() - qRound(singleLine.width()) &&
            clamped.y() == available.y();

        bool settingsActionsOk = true;
        if constexpr (PlatformFeatures::DesktopLyrics) {
            MusicLibrary desktopLyricsMusic(&host, QJsonObject{});
            NativeHud desktopLyricsHud(&host, &glyphs, &desktopLyricsMusic, {});
            desktopLyricsHud.reduced = true;
            const QJsonObject frame{{"mode", "archive"}};
            desktopLyricsHud.action("desktop-lyrics:open");
            desktopLyricsHud.draw(frame, 1920, 50);
            const bool lockControls = hasAction(desktopLyricsHud.hits, "desktop-lyrics:locked:off") &&
                                      hasAction(desktopLyricsHud.hits, "desktop-lyrics:locked:on");
            for (int i = 0; i < 16; ++i) {
                desktopLyricsHud.action("desktop-lyrics:scroll-down");
            }
            desktopLyricsHud.draw(frame, 1920, 51);
            settingsActionsOk = lockControls && hasAction(desktopLyricsHud.hits, "desktop-lyrics:reset-position");
        }

        ok &= record("desktop lyrics lock button, anchor placement and settings actions",
                     lockRectOk && bottomAnchorScreenOk && dragBoundsOk && parseOk && anchorOk && settingsActionsOk);
    }

    qInfo() << "Native HUD core functionality tests:" << testCount << (ok ? "passed" : "FAILED");
    return ok;
}

#ifdef RHINE_HUD_REGRESSION_TEST_MAIN
int main(int argc, char **argv) {
    // Windows 的 Qt 日志可能只送到调试器，回归失败必须输出到 CTest 标准错误。
    qInstallMessageHandler([](QtMsgType type, const QMessageLogContext &context, const QString &message) {
        const auto text = qFormatLogMessage(type, context, message).toUtf8();
        std::fprintf(stderr, "%s\n", text.constData());
        std::fflush(stderr);
    });
    QGuiApplication application(argc, argv);
    QTemporaryDir storage;
    if (!storage.isValid() || !AppStorage::initializePortable(storage.path()).isEmpty()) {
        return 1;
    }
    const auto root = application.arguments().value(1);
    Glyphs glyphs(root);
    if (application.arguments().contains("--plugin-initialization")) {
        return checkPluginInitialization(root, glyphs) ? 0 : 1;
    }
    return runNativeHudChecks(root, glyphs) ? 0 : 1;
}
#endif
