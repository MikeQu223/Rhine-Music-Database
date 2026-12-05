#include <QScopedValueRollback>
#include "NativeHud.h"
#include "AudioCacheCard.h"
#if RHINE_SENTRY
#include "SentryTelemetry.h"
#endif
#include "AppUpdater.h"
#include "DesktopLyricsAppearance.h"
#include "Host.h"
#ifdef Q_OS_MACOS
#include "MacMenuBarSettings.h"
#endif
#include "MusicLibrary.h"
#include "ProviderRegistry.h"
#include "MusicPlayer.h"
#include "PlatformFeatures.h"
#include "SettingsCard.h"
#include "UiSoundFeedback.h"
#include "SettingsSchema.h"
#include "render/RenderModePolicy.h"
#include <QHash>
#include <QMediaDevices>
#include <QAudioDevice>
#include <QPointer>
#include <algorithm>
#include <cmath>
#include <utility>

namespace {
constexpr double SettingTitleSize = 17.;
constexpr double SettingNoteSize = SettingTitleSize;
constexpr double SettingsSidebarWidth = 250.;
constexpr double SettingsMinWide = 1320.;
constexpr double SettingsResultHeight = 68.;
constexpr double SettingsCompactItemHeight = 36.;
constexpr double ProviderCardHeight = 190.;
constexpr double ProviderCardGap = 12.;

QStringList availableProviderIds() {
    auto ids = ProviderRegistry::instance().ids();
    if (!PlatformFeatures::LocalMusic) {
        ids.removeAll("local");
    }
    return ids;
}

int providerColumns(int count, double width) {
    constexpr double minCardWidth = 168.;
    return std::clamp(int((width + ProviderCardGap) / (minCardWidth + ProviderCardGap)), 1, count);
}

struct SettingsCategory {
    const char *id;
    QString name;
    const char *icon;
};

const SettingsCategory SettingsCategories[]{
    {"playback", QStringLiteral("播放与音频"), "volume"},
    {"lyrics", QStringLiteral("歌词"), "lyrics-lines"},
    {"interface", QStringLiteral("外观与操作"), "settings"},
    {"sources", QStringLiteral("音乐来源"), "queue-note"},
    {"graphics", QStringLiteral("渲染与诊断"), "compass"},
    {"storage", QStringLiteral("存储与更新"), "database"},
};

const SettingsCategory *findCategory(const QString &id) {
    const auto it = std::find_if(std::begin(SettingsCategories), std::end(SettingsCategories),
                                 [&](const auto &category) { return category.id == id; });
    return it == std::end(SettingsCategories) ? nullptr : it;
}

QString settingsCategory(SettingsSchema::SectionId section, const QString &id = {}) {
    using SettingsSchema::SectionId;
    if (id == "desktop-lyrics" || id == "menu-bar-lyrics" || id == "lyrics-blur" ||
        id == "lyrics-font-scale" || id == "cantonese-spelling") {
        return "lyrics";
    }
    if (id == "global-shortcuts-settings" || id == "archive-shortcuts-settings" || id == "motion") {
        return "interface";
    }
    switch (section) {
    case SectionId::Provider:
        return "sources";
    case SectionId::Audio:
    case SectionId::Playback:
        return "playback";
    case SectionId::Preferences:
        return "interface";
    case SectionId::Experimental:
    case SectionId::Rendering:
    case SectionId::Performance:
        return "graphics";
    default:
        return "storage";
    }
}

bool lyricsSettingsAvailable(const SettingsSchema::SettingsContext &context) {
    const auto &descriptors = SettingsSchema::descriptors();
    return std::any_of(descriptors.cbegin(), descriptors.cend(), [&](const auto &descriptor) {
        return settingsCategory(descriptor.section, descriptor.id) == "lyrics" &&
               SettingsSchema::visible(descriptor, context);
    });
}

bool settingsMatch(const QString &text, const QStringList &terms) {
    for (const auto &term : terms) {
        if (!text.contains(term, Qt::CaseInsensitive)) {
            return false;
        }
    }
    return true;
}

// The title cycles the value, but focus belongs to the visible dropdown.
QString settingsControlAction(const QString &action, bool selectedOption = false) {
    for (const auto &descriptor : SettingsSchema::descriptors()) {
        if ((descriptor.kind == SettingsSchema::SettingKind::Choice ||
             descriptor.kind == SettingsSchema::SettingKind::Switch) &&
            !action.isEmpty() && (descriptor.binding.action == action ||
                (selectedOption && !descriptor.binding.actionPrefix.isEmpty() &&
                 action.startsWith(descriptor.binding.actionPrefix)))) {
            return "expand:" + descriptor.id;
        }
    }
    return action;
}

QString settingFocusAction(const SettingsCard::RowModel &row, bool compact = false) {
    using SettingsSchema::SettingKind;
    const auto &descriptor = *row.descriptor;
    if (compact && descriptor.storage == SettingsSchema::StorageType::OnOff) {
        return QStringLiteral("settings:toggle:") + descriptor.id;
    }
    switch (descriptor.kind) {
    case SettingKind::Choice:
    case SettingKind::Switch:
        return QStringLiteral("expand:") + descriptor.id;
    case SettingKind::Stepper:
    case SettingKind::Slider:
        return descriptor.binding.actionPrefix +
               (row.incrementValue.isEmpty() ? row.decrementValue : row.incrementValue);
    default:
        return descriptor.binding.action;
    }
}

QJsonArray fade(const QJsonArray &color, double alpha) {
    auto value = color;
    value[3] = alpha;
    return value;
}

QVector<int> numericValues(const SettingsSchema::SettingDescriptor &descriptor) {
    if (!descriptor.steps.isEmpty()) {
        return descriptor.steps;
    }
    QVector<int> values;
    if (descriptor.step > 0) {
        for (int value = descriptor.minimum; value <= descriptor.maximum; value += descriptor.step) {
            values.append(value);
        }
    }
    return values;
}

SettingsCard::Model buildSettingsModel(const SettingsSchema::SettingsContext &context, const QRectF &viewport,
                                       double scroll, const QString &expandedId, double textScale) {
    SettingsCard::Model model;
    model.viewport = viewport;
    model.scroll = scroll;
    model.textScale = textScale;
    for (const auto &section : SettingsSchema::sections()) {
        if (section.visible && !section.visible(context)) {
            continue;
        }
        SettingsCard::SectionModel sectionModel;
        sectionModel.meta = &section;
        if (section.customRenderer == "provider-card") {
            const auto scale = std::max(1., model.textScale);
            const int count = int(availableProviderIds().size()) + 1;
            const int columns = providerColumns(count, (viewport.width() - 28.) / scale);
            const int rows = (count + columns - 1) / columns;
            sectionModel.customHeight = rows * (ProviderCardHeight + ProviderCardGap) - ProviderCardGap + 154.;
        } else if (section.customRenderer.isEmpty()) {
            for (const auto &descriptor : SettingsSchema::descriptors()) {
                if (descriptor.section != section.id || !SettingsSchema::visible(descriptor, context)) {
                    continue;
                }
                SettingsCard::RowModel row;
                row.descriptor = &descriptor;
                row.value = SettingsSchema::read(descriptor, context);
                row.label = SettingsSchema::displayLabel(descriptor, context);
                row.choices = SettingsSchema::choices(descriptor, context);
                row.targetValue = SettingsSchema::switchTarget(descriptor, context);
                row.decrementValue = SettingsSchema::nextValue(descriptor, context, -1);
                row.incrementValue = SettingsSchema::nextValue(descriptor, context, 1);
                row.numericValues = numericValues(descriptor);
                row.enabled = SettingsSchema::enabled(descriptor, context);
                row.expanded = expandedId == descriptor.id && row.enabled;
                sectionModel.rows.append(row);
            }
            std::sort(sectionModel.rows.begin(), sectionModel.rows.end(),
                      [](const SettingsCard::RowModel &left, const SettingsCard::RowModel &right) {
                          return left.descriptor->order < right.descriptor->order;
                      });
        }
        model.sections.append(sectionModel);
    }
    return model;
}
}

SettingsSchema::SettingsContext NativeHud::settingsContext() const {
    SettingsSchema::SettingsContext context;
    context.host = m_host;
    context.music = m_music;
    context.dark = dark;
    context.themeMode = themeMode;
    context.reduced = reduced;
    context.startupAnimation = startupAnimation;
    context.vsync = vsync;
    context.archiveMaskStrength = archiveMaskStrength;
    context.expandedId = expandedPreference;
    context.cacheMessage = cacheMessage;
    return context;
}

void NativeHud::refreshSettingsLayout() {
    if (modal != "settings" || compactSettingsOpen()) {
        return;
    }
    const auto bounds = modalBounds(width);
    const QRectF viewport(bounds.x() + 40, bounds.y() + SettingsViewportTop, bounds.width() - 80,
                          SettingsViewportBottom - SettingsViewportTop);
    const auto model = desktopSettingsOpen() ? categorizedSettingsModel()
                                             : buildSettingsModel(settingsContext(), viewport, settingsScroll,
                                                                  expandedPreference, textScale());
    const auto layout = SettingsCard::layout(model);
    settingsContentBottom = SettingsViewportTop + layout.contentHeight;
    settingsScroll = HudScroll::clampOffset(settingsScroll, layout.contentHeight, model.viewport.height());
}

void NativeHud::settingsPanel(double x, double y, double width) {
    const QRectF viewport(x + 40, y + SettingsViewportTop, width - 80,
                          SettingsViewportBottom - SettingsViewportTop);
    auto model =
        buildSettingsModel(settingsContext(), viewport, settingsScroll, expandedPreference, textScale());
    model.optionOffset = settingsOptionOffset;
    const auto layout = SettingsCard::layout(model);
    settingsContentBottom = SettingsViewportTop + layout.contentHeight;
    settingsScroll = HudScroll::clampOffset(settingsScroll, layout.contentHeight, viewport.height());
    model.scroll = settingsScroll;

    paintSettingsCards(model, layout);
}

void NativeHud::paintSettingsCards(const SettingsCard::Model &model, const SettingsCard::Layout &layout) {
    const auto viewport = model.viewport;
    SettingsCard::Colors colors;
    colors.ink = ink();
    colors.muted = fade(colors.ink, 0.55);
    colors.timingHint = dark ? QJsonArray{0.74, 0.70, 0.57, 1} : QJsonArray{0.41, 0.37, 0.26, 1};
    colors.faint = fade(colors.ink, 0.12);
    colors.line = fade(colors.ink, 0.25);
    colors.soft = dark ? QJsonArray{1, 1, 1, 0.05} : QJsonArray{0, 0, 0, 0.04};
    colors.gold = {0.835, 0.639, 0.282, 1};
    colors.panel = dark ? QJsonArray{0.15, 0.15, 0.15, 1} : QJsonArray{0.929, 0.922, 0.894, 1};

    SettingsCard::Canvas canvas;
    canvas.fill = [this](double left, double top, double width, double height, QJsonArray color) {
        fill(left, top, width, height, color);
    };
    canvas.text = [this](QString value, double left, double top, double size, QString weight, double tracking,
                         QJsonArray color) { text(value, left, top, size, weight, tracking, color); };
    canvas.fit = [this](QString value, double size, double width, QString weight) {
        return fit(value, size, width, weight);
    };
    canvas.hit = [this](double left, double top, double width, double height, QString action, QString label) {
        hit(left, top, width, height, action, label);
    };
    canvas.centered = [this](QString value, double x, double cy, double size, QString weight,
                             bool horizontal) { centeredText(value, x, cy, size, weight, horizontal); };
    canvas.stroke = [this](const QRectF &rect, QJsonArray color) {
        fill(rect.left(), rect.top(), rect.width(), 1, color);
        fill(rect.left(), rect.bottom() - 1, rect.width(), 1, color);
        fill(rect.left(), rect.top(), 1, rect.height(), color);
        fill(rect.right() - 1, rect.top(), 1, rect.height(), color);
    };
    canvas.custom = [this, desktop = model.desktop](QString renderer, const QRectF &body, double scroll) {
        if (desktop && body.width() < 650. && renderer != "provider-card") {
            paintNarrowSettingsCustomSection(renderer, body);
        } else {
            paintSettingsCustomSection(renderer, body, scroll);
        }
    };

    const auto firstHit = hits.size();
    if (!model.desktop && !expandedPreference.isEmpty()) {
        hit(viewport.x(), viewport.y(), viewport.width(), viewport.height(), "settings:dismiss-options", "收起选项");
    }
    save();
    clip(viewport.x(), viewport.y(), viewport.width(), viewport.height());
    SettingsCard::paint(model, layout, colors, canvas);
    restore();
    HudScroll::clipHits(hits, int(firstHit), viewport);

    const auto railX = viewport.right() + 12;
    const auto railTop = viewport.top() + 30;
    const auto railHeight = viewport.height() - 60;
    const auto track = QRectF(railX, railTop, 3, railHeight);
    const auto rail = HudScroll::rail(track, layout.contentHeight, viewport.height(), settingsScroll);
    fill(track.x(), track.y(), track.width(), track.height(),
         dark ? QJsonArray{1, 1, 1, 0.1} : QJsonArray{0, 0, 0, 0.1});
    if (rail.visible) {
        fill(rail.thumb.x(), rail.thumb.y(), rail.thumb.width(), rail.thumb.height(),
             dark ? QJsonArray{1, 1, 1, 0.45} : QJsonArray{0, 0, 0, 0.4});
    }
    if (rail.visible || !model.desktop) {
        button("↑", railX - 10, viewport.top(), 23, 25, "settings:scroll-up", 14);
        button("↓", railX - 10, viewport.bottom() - 25, 23, 25, "settings:scroll-down", 14);
    }
}

bool NativeHud::desktopSettingsOpen() const {
#if defined(Q_OS_WIN) || defined(Q_OS_MACOS) || (defined(Q_OS_LINUX) && !defined(Q_OS_ANDROID))
    return modal == "settings" && !m_responsive.compact();
#else
    return false;
#endif
}

bool NativeHud::compactSettingsOpen() const {
    return modal == "settings" && m_responsive.compact();
}

bool NativeHud::stopSettingsFlick() {
    return std::exchange(m_settingsFlick, std::nullopt).has_value();
}

void NativeHud::dragSettings(double stageDistance) {
    if (!compactSettingsOpen() || closing || !std::isfinite(stageDistance) || stageDistance == 0.) {
        return;
    }
    stopSettingsFlick();
    if (m_settingsFocus == "settings:search") {
        m_settingsFocus.clear();
    }
    const double unit = m_settingsStageWidth / 393.;
    settingsScroll = std::clamp(settingsScroll + stageDistance / unit, 0., settingsScrollMaximum());
}

bool NativeHud::flickSettings(double stageVelocity) {
    if (!compactSettingsOpen() || closing || reduced) {
        return false;
    }
    const double unit = m_settingsStageWidth / 393.;
    m_settingsFlick = HudScroll::Flick::begin(settingsScroll, settingsScrollMaximum(),
                                            stageVelocity / unit, lastTime);
    return m_settingsFlick.has_value();
}

void NativeHud::advanceSettingsFlick(double time) {
    if (!m_settingsFlick || reduced || closing) {
        stopSettingsFlick();
        return;
    }
    const auto &flick = *m_settingsFlick;
    const double next = flick.sample(time);
    const double maximum = settingsScrollMaximum();
    settingsScroll = std::clamp(next, 0., maximum);
    if (flick.finished(time, next, maximum)) {
        stopSettingsFlick();
    }
}

bool NativeHud::categorizedSettingsOpen() const {
    return compactSettingsOpen() || desktopSettingsOpen();
}

double NativeHud::lyricsFontScale() const {
    bool valid = false;
    const auto percent = m_host->preference("lyrics-font-scale").toDouble(&valid);
    return valid && std::isfinite(percent) ? std::clamp(percent, 85., 130.) / 100. : 1.;
}

bool NativeHud::desktopSettingsWide() const {
    return m_settingsStageWidth >= SettingsMinWide;
}

QRectF NativeHud::desktopSettingsViewport() const {
    const auto bounds = modalBounds(m_settingsStageWidth);
    const double sidebar = desktopSettingsWide() ? SettingsSidebarWidth : 0.;
    return {bounds.x() + 24. + sidebar, bounds.y() + SettingsViewportTop, bounds.width() - 52. - sidebar,
            SettingsViewportBottom - SettingsViewportTop};
}

QRectF NativeHud::desktopSettingsSearchRect() const {
    const auto bounds = modalBounds(m_settingsStageWidth);
    return {bounds.left() + 24., bounds.top() + 93., bounds.width() - 48., 48.};
}

QVector<ResponsiveHudContent::Item> NativeHud::settingsCustomContent(const QString &renderer, double width) {
    ResponsiveHudContent::Model content;
    QScopedValueRollback<ResponsiveHudContent::Model *> sink(m_contentSink, &content);
    paintSettingsCustomSection(renderer, {0., 0., width, 0.}, 0.);
    return content.items;
}

void NativeHud::paintNarrowSettingsCustomSection(const QString &renderer, const QRectF &body) {
    double y = body.top();
    const auto height = SettingsCompactItemHeight * textScale();
    const auto items = settingsCustomContent(renderer, body.width());
    for (const auto &item : items) {
        if (!item.action.isEmpty()) {
            button(item.title, body.left(), y, body.width(), height - 4., item.action, 14);
        } else if (!item.title.isEmpty()) {
            limited(item.title, body.left() + 8, y + 8., 13., body.width() - 16., "regular");
        }
        y += height;
    }
}

SettingsCard::Model NativeHud::categorizedSettingsModel() {
    const bool desktop = desktopSettingsOpen();
    const auto viewport = desktop ? desktopSettingsViewport() : m_responsive.settingsViewport();
    auto model = buildSettingsModel(settingsContext(), viewport, settingsScroll, expandedPreference, textScale());
    model.desktop = desktop;
    model.optionOffset = settingsOptionOffset;
    // 输出状态与插件入口直接复用后端快照和既有动作。
    static const SettingsSchema::SettingsSection output{
        SettingsSchema::SectionId::Audio, 0, 0, QString(), QStringLiteral("音频设备"), "output-status", 82};
    model.sections.prepend(SettingsCard::SectionModel{&output});
    const bool searching = !m_settingsSearch.trimmed().isEmpty();
    for (auto &section : model.sections) {
        if (desktop && !searching && !section.meta->customRenderer.isEmpty() &&
            section.meta->customRenderer != "provider-card" && model.viewport.width() < 678.) {
            section.customHeight =
                settingsCustomContent(section.meta->customRenderer, model.viewport.width() - 28.).size() *
                SettingsCompactItemHeight;
        }
        if (!searching) {
            section.rows.removeIf([&](const auto &row) {
                return settingsCategory(section.meta->id, row.descriptor->id) != m_settingsCategory;
            });
        }
    }
    if (!searching) {
        model.sections.removeIf([&](const auto &section) {
            if (section.meta->customRenderer.isEmpty()) {
                return section.rows.isEmpty();
            }
            return settingsCategory(section.meta->id) != m_settingsCategory;
        });
    }
    return model;
}

QHash<QString, double> &NativeHud::settingsOffsets() {
    return compactSettingsOpen() ? m_compactSettingsOffsets : m_settingsOffsets;
}

void NativeHud::rememberSettingsPage() {
    if (categorizedSettingsOpen() && m_settingsSearch.trimmed().isEmpty() &&
        (desktopSettingsWide() || !m_settingsShowCategories)) {
        settingsOffsets()[m_settingsCategory] = settingsScroll;
        if (m_settingsFocus != "settings:search") {
            m_settingsFocusByCategory[m_settingsCategory] = m_settingsFocus;
        }
    }
}

void NativeHud::setExpandedPreference(const QString &id) {
    if (expandedPreference == id) {
        return;
    }
    expandedPreference = id;
    settingsOptionOffset = 0;
    if (m_uiSounds) {
        m_uiSounds->playSurface(!id.isEmpty());
    }
}

void NativeHud::setSettingsSearch(const QString &text) {
    if (!categorizedSettingsOpen() || closing || m_settingsSearch == text) {
        return;
    }
    stopSettingsFlick();
    rememberSettingsPage();
    m_settingsSearch = text;
    m_settingsMatches.clear();
    m_settingsFocus = "settings:search";
    settingsScroll = text.trimmed().isEmpty() && (desktopSettingsWide() || !m_settingsShowCategories)
                         ? settingsOffsets().value(m_settingsCategory)
                         : 0.;
    setExpandedPreference({});
    m_host->invalidate();
}

bool NativeHud::categorizedSettingsAction(const QString &value) {
    if (value == "settings:search") {
        rememberSettingsPage();
        m_settingsFocus = value;
        return true;
    }
    if (value == "settings:clear-search") {
        setSettingsSearch({});
        return true;
    }
    if (value == "settings:search-submit") {
        return categorizedSettingsAction("settings:found:0");
    }
    const auto togglePrefix = QStringLiteral("settings:toggle:");
    if (compactSettingsOpen() && value.startsWith(togglePrefix)) {
        const auto id = value.sliced(togglePrefix.size());
        const auto *descriptor = SettingsSchema::find(id);
        const auto context = settingsContext();
        if (descriptor && descriptor->storage == SettingsSchema::StorageType::OnOff &&
            SettingsSchema::visible(*descriptor, context) && SettingsSchema::enabled(*descriptor, context)) {
            m_settingsFocus = value;
            applySettingValue(id, SettingsSchema::switchTarget(*descriptor, context));
        }
        return true;
    }
    if (value == "settings:index") {
        rememberSettingsPage();
        m_settingsShowCategories = true;
        m_settingsSearch.clear();
        m_settingsMatches.clear();
        m_settingsFocus = "settings:category:" + m_settingsCategory;
        settingsScroll = 0.;
        expandedPreference.clear();
        return true;
    }
    if (value.startsWith("settings:category:")) {
        const auto id = value.mid(18);
        if (compactSettingsOpen() && id == "lyrics" && !lyricsSettingsAvailable(settingsContext())) {
            return true;
        }
        if (findCategory(id)) {
            rememberSettingsPage();
            m_settingsCategory = id;
            m_settingsShowCategories = false;
            m_settingsSearch.clear();
            m_settingsMatches.clear();
            m_settingsFocus = m_settingsFocusByCategory.value(id, value);
            settingsScroll = settingsOffsets().value(id);
            expandedPreference.clear();
            refreshSettingsLayout();
        }
        return true;
    }
    if (value.startsWith("settings:found:")) {
        bool valid = false;
        const int index = value.mid(15).toInt(&valid);
        if (valid && index >= 0 && index < m_settingsMatches.size()) {
            const auto match = m_settingsMatches.at(index);
            categorizedSettingsAction("settings:category:" + match.category);
            if (modal == "settings") {
                m_settingsTarget = match.settingId;
                m_settingsTargetRenderer = match.renderer;
                m_settingsTargetAction = match.action;
                m_settingsFocus = match.action;
            }
        }
        return true;
    }
    const auto found = std::find_if(hits.cbegin(), hits.cend(), [&](const auto &hit) {
        return hit.toObject().value("action").toString() == value;
    });
    if (found != hits.cend() && !value.startsWith("settings:scroll-") && value != "close-modal") {
        m_settingsFocus = settingsControlAction(value, true);
    }
    return false;
}

bool NativeHud::categorizedSettingsKey(const QString &value, bool command) {
    if (command) {
        return false;
    }
    if (value == "Tab" || value == "Backtab") {
        QStringList actions{QStringLiteral("settings:search")};
        const auto bounds = compactSettingsOpen()
                                ? QRectF(0., 0., m_settingsStageWidth, m_responsive.settingsViewport().bottom())
                                : modalBounds(m_settingsStageWidth);
        for (const auto &entry : hits) {
            const auto hit = entry.toObject();
            const auto route = settingsControlAction(hit.value("action").toString());
            if (route == "settings:dismiss-options") {
                continue;
            }
            if (bounds.contains(hit.value("x").toDouble(), hit.value("y").toDouble()) && !route.isEmpty() &&
                !actions.contains(route)) {
                actions.append(route);
            }
        }
        const auto current = actions.indexOf(m_settingsFocus);
        const auto step = value == "Backtab" ? -1 : 1;
        const auto index = current < 0 ? (step > 0 ? 0 : actions.size() - 1)
                                       : (current + step + actions.size()) % actions.size();
        m_settingsFocus = actions.at(index);
        return true;
    }
    if (value == "Enter" && m_settingsFocus == "settings:search") {
        if (!m_settingsMatches.isEmpty()) {
            action("settings:found:0");
        }
        return true;
    }
    if (value == "Enter" && !m_settingsFocus.isEmpty()) {
        const auto focused = m_settingsFocus;
        if (std::any_of(hits.cbegin(), hits.cend(), [&](const auto &hit) {
                return hit.toObject().value("action").toString() == focused;
            })) {
            action(focused);
            return true;
        }
    }
    if (value == "Escape" && !m_settingsSearch.isEmpty()) {
        setSettingsSearch({});
        if (compactSettingsOpen()) {
            m_settingsFocus.clear();
        }
        return true;
    }
    if (value == "Escape" && compactSettingsOpen() && m_settingsFocus == "settings:search") {
        m_settingsFocus.clear();
        return true;
    }
    if (value == "Escape" && !desktopSettingsWide() && !m_settingsShowCategories) {
        action("settings:index");
        return true;
    }
    return false;
}

void NativeHud::findSettingsMatches(const SettingsCard::Model &model, const QString &search) {
    m_settingsMatches.clear();
    const auto terms = search.split(' ', Qt::SkipEmptyParts);
    if (terms.isEmpty()) {
        return;
    }
    for (const auto &section : model.sections) {
        for (const auto &row : section.rows) {
            const auto &descriptor = *row.descriptor;
            const auto text = descriptor.titleZh + ' ' + descriptor.titleEn + ' ' +
                              descriptor.description + ' ' + descriptor.help;
            auto note = descriptor.description;
            if (!settingsMatch(text, terms)) {
                QStringList matchingOptions;
                for (const auto &choice : row.choices) {
                    if (settingsMatch(text + ' ' + choice.label, terms)) {
                        matchingOptions.append(choice.label);
                    }
                }
                if (matchingOptions.isEmpty()) {
                    continue;
                }
                note = QStringLiteral("选项 · ") + matchingOptions.join(QStringLiteral("、"));
            }
            m_settingsMatches.append({settingsCategory(descriptor.section, descriptor.id),
                                      descriptor.titleZh,
                                      note,
                                      descriptor.id,
                                      {},
                                      settingFocusAction(row, compactSettingsOpen())});
        }
        if (section.meta->customRenderer.isEmpty()) {
            continue;
        }
        const auto items = settingsCustomContent(section.meta->customRenderer, model.viewport.width());
        const auto matchCount = m_settingsMatches.size();
        for (const auto &item : items) {
            auto keywords = section.meta->titleZh + ' ' + section.meta->titleEn + ' ' + item.title;
            if (item.action == "plugins") {
                keywords += QStringLiteral(" 插件管理 插件市场");
            }
            if (!item.action.isEmpty() && settingsMatch(keywords, terms)) {
                m_settingsMatches.append({settingsCategory(section.meta->id),
                                          item.title,
                                          {},
                                          {},
                                          section.meta->customRenderer,
                                          item.action});
            }
        }
        const bool providerSection = section.meta->customRenderer == "provider-card";
        auto resultTitle = section.meta->titleZh;
        auto title = section.meta->titleZh + ' ' + section.meta->titleEn;
        if (providerSection) {
            resultTitle = findCategory("sources")->name;
            title += ' ' + resultTitle;
        }
        if (m_settingsMatches.size() == matchCount && settingsMatch(title, terms)) {
            m_settingsMatches.append({settingsCategory(section.meta->id),
                                      resultTitle,
                                      {},
                                      {},
                                      section.meta->customRenderer,
                                      {}});
        }
    }
}

void NativeHud::prepareCompactSettings() {
    ResponsiveHudLayout::SettingsPage page;
    const auto search = m_settingsSearch.simplified();
    page.searching = !search.isEmpty();
    page.showCategories = m_settingsShowCategories && !page.searching;
    page.focus = m_settingsFocus;
    if (!page.showCategories) {
        page.model = categorizedSettingsModel();
    } else {
        page.model.scroll = settingsScroll;
    }
    if (page.searching) {
        findSettingsMatches(page.model, search);
        page.matches = m_settingsMatches;
    } else if (!page.showCategories) {
        const auto *category = findCategory(m_settingsCategory);
        page.title = category ? category->name : QString();
        page.target = std::exchange(m_settingsTarget, {});
        page.targetRenderer = std::exchange(m_settingsTargetRenderer, {});
        page.targetAction = std::exchange(m_settingsTargetAction, {});
        for (const auto &section : page.model.sections) {
            const auto &renderer = section.meta->customRenderer;
            if (!renderer.isEmpty()) {
                page.custom.insert(renderer, settingsCustomContent(renderer, page.model.viewport.width()));
            }
        }
    }
    if (page.searching || page.showCategories) {
        const bool showLyrics = lyricsSettingsAvailable(settingsContext());
        for (const auto &category : SettingsCategories) {
            if (!showLyrics && QLatin1String(category.id) == "lyrics") {
                continue;
            }
            page.categories.append({QString::fromLatin1(category.id), category.name,
                                    QString::fromLatin1(category.icon)});
        }
    }
    m_responsive.setSettings(std::move(page));
}

void NativeHud::desktopSettingsPanel(bool glass) {
    const auto bounds = modalBounds(m_settingsStageWidth);
    const auto viewport = desktopSettingsViewport();
    const auto accent = QJsonArray{0.835, 0.639, 0.282, 1};
    const auto color = ink();
    const auto soft = fade(color, .065);
    const auto line = fade(color, .23);
    if (!glass) {
        fill(0, 0, m_settingsStageWidth, 1080,
             dark ? QJsonArray{.07, .09, .09, 1} : QJsonArray{.89, .88, .85, 1});
        fill(bounds.x(), bounds.y(), bounds.width(), bounds.height(),
             dark ? QJsonArray{.12, .14, .13, 1} : QJsonArray{.96, .95, .92, 1});
    }
    fill(bounds.left(), bounds.top(), bounds.width(), 2, accent);
    QScopedValueRollback<bool> controls(m_modalControls, true);
    if (!expandedPreference.isEmpty()) {
        hit(0, 0, m_settingsStageWidth, 984, "settings:dismiss-options", "收起选项");
    }
    const auto wide = desktopSettingsWide();
    if (wide) {
        m_settingsShowCategories = false;
    }
    const auto search = m_settingsSearch.simplified();
    const auto *category = findCategory(m_settingsCategory);
    const auto title = !wide && !m_settingsShowCategories && search.isEmpty() && category
                           ? category->name
                           : QStringLiteral("设置");
    const double left = bounds.left() + 24.;
    limited(title, left, bounds.top() + 29., 32., bounds.width() - 172., "demibold");
    const bool categoryBack = !wide && (!m_settingsShowCategories || !search.isEmpty());
    button(categoryBack ? QStringLiteral("← 分类") : QStringLiteral("← 返回"), bounds.right() - 122.,
           bounds.top() + 28., 98., 48.,
           categoryBack ? (search.isEmpty() ? "settings:index" : "settings:clear-search") : "close-modal", 16,
           "demibold");
    fill(left, bounds.top() + 156., bounds.width() - 48., 1., line);

    if (wide || (m_settingsShowCategories && search.isEmpty())) {
        const auto width = wide ? SettingsSidebarWidth - 18. : viewport.width();
        double y = viewport.top();
        for (const auto &item : SettingsCategories) {
            const bool active =
                !m_settingsShowCategories && item.id == m_settingsCategory && search.isEmpty();
            if (active) {
                fill(left, y, width, 56, soft);
                fill(left, y, 3, 56, accent);
            }
            const auto route = "settings:category:" + QString::fromLatin1(item.id);
            hit(left, y, width, 56, route, item.name);
            limited(item.name, left + 17., y + 16., 18., width - 42, active ? "demibold" : "regular");
            text("›", left + width - 24., y + 15., 18., "regular", 0, fade(color, .56));
            y += 66.;
        }
    }

    auto model = categorizedSettingsModel();
    findSettingsMatches(model, search);
    if (!search.isEmpty()) {
        const double height = m_settingsMatches.size() * SettingsResultHeight;
        settingsContentBottom = SettingsViewportTop + height;
        settingsScroll = HudScroll::clampOffset(settingsScroll, height, viewport.height());
        const auto first = hits.size();
        save();
        clip(viewport.left(), viewport.top(), viewport.width(), viewport.height());
        if (m_settingsMatches.isEmpty()) {
            text(QStringLiteral("没有符合的设置项"), viewport.left() + 14., viewport.top() + 18., 17.);
        }
        for (qsizetype i = 0; i < m_settingsMatches.size(); ++i) {
            const auto &match = m_settingsMatches.at(i);
            const double y = viewport.top() + i * SettingsResultHeight - settingsScroll;
            if (y >= viewport.bottom() || y + SettingsResultHeight <= viewport.top()) {
                continue;
            }
            const auto *group = findCategory(match.category);
            limited(match.title, viewport.left() + 14., y + 8., 18., viewport.width() - 28., "demibold");
            const auto detail = (group ? group->name : QString()) +
                                (match.note.isEmpty() ? QString() : QStringLiteral(" · ") + match.note);
            limited(detail, viewport.left() + 14., y + 36., 13., viewport.width() - 28., "regular");
            fill(viewport.left(), y + SettingsResultHeight - 1, viewport.width(), 1., line);
            hit(viewport.left(), y, viewport.width(), SettingsResultHeight,
                "settings:found:" + QString::number(i), match.title);
        }
        restore();
        HudScroll::clipHits(hits, int(first), viewport);
    } else if (wide || !m_settingsShowCategories) {
        const auto layout = SettingsCard::layout(model);
        settingsContentBottom = SettingsViewportTop + layout.contentHeight;
        if (!m_settingsTarget.isEmpty() || !m_settingsTargetRenderer.isEmpty()) {
            for (const auto &section : layout.sections) {
                if (!m_settingsTargetRenderer.isEmpty() &&
                    section.section->meta->customRenderer == m_settingsTargetRenderer) {
                    settingsScroll = section.header.top() - viewport.top();
                    break;
                }
                for (const auto &row : section.rows) {
                    if (row.row->descriptor->id == m_settingsTarget) {
                        settingsScroll = row.bounds.top() - viewport.top() - 16.;
                        m_settingsFocus = settingFocusAction(*row.row);
                        break;
                    }
                }
            }
            m_settingsTarget.clear();
            m_settingsTargetRenderer.clear();
            m_settingsTargetAction.clear();
        }
        model.scroll = settingsScroll =
            HudScroll::clampOffset(settingsScroll, layout.contentHeight, viewport.height());
        paintSettingsCards(model, layout);
    } else {
        settingsContentBottom = SettingsViewportTop;
        settingsScroll = 0.;
    }

    if (!m_settingsFocus.isEmpty() && m_settingsFocus != "settings:search") {
        for (const auto &entry : hits) {
            const auto element = entry.toObject();
            if (element.value("action").toString() != m_settingsFocus) {
                continue;
            }
            const auto x = element.value("x").toDouble();
            const auto y = element.value("y").toDouble();
            const auto w = element.value("width").toDouble();
            const auto h = element.value("height").toDouble();
            fill(x, y, w, 2., accent);
            fill(x, y + h - 2., w, 2., accent);
            fill(x, y, 2., h, accent);
            fill(x + w - 2., y, 2., h, accent);
            break;
        }
    }
}

QStringList NativeHud::providerPlaylistEditors() const {
    QStringList names;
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

double NativeHud::paintProviderCards(double x, double y, double width) {
    const double scale = std::max(1., textScale());
    const double gap = ProviderCardGap * scale;
    const double height = ProviderCardHeight * scale;
    const auto ids = availableProviderIds();
    const auto &registry = ProviderRegistry::instance();
    const int cardCount = int(ids.size()) + 1;
    const int columns = providerColumns(cardCount, width / scale);
    const auto top = [=](int index) { return y + (index / columns) * (height + gap); };
    const auto cardWidth = (width - gap * (columns - 1)) / columns;
    for (int index = 0; index < ids.size(); ++index) {
        const auto &id = ids.at(index);
        const auto name = registry.name(id);
        const auto left = x + (index % columns) * (cardWidth + gap);
        const auto cardTop = top(index);
        const auto detail = registry.detail(id);
        const bool selected = m_music->provider == id;
        auto note = m_host->hasCredential(id) ? QStringLiteral("本机已保存登录")
                                                        : QStringLiteral("未登录 / 可选择后扫码");
        if (id == "local") {
            note = QStringLiteral("独立本地库 / 无需登录");
        } else if (id == "siren") {
            note = QStringLiteral("官网曲库 / 无需登录");
        }
        const auto label = registry.label(id);
        if (m_contentSink) {
            const auto status = selected && !m_music->uid.isEmpty() && id != "siren" && id != "local"
                                    ? QStringLiteral("已登录")
                                    : note;
            m_contentSink->items.append({.title = name,
                                         .action = "provider:" + id,
                                         .card = ResponsiveHudContent::Card{label, detail, status, selected}});
            continue;
        }
        const auto tint = dark ? QJsonArray{0.55, 0.59, 0.46, selected ? 0.3 : 0.12}
                               : QJsonArray{0.44, 0.49, 0.36, selected ? 0.23 : 0.09};
        fill(left, cardTop, cardWidth, height, tint);
        hit(left, cardTop, cardWidth, height, "provider:" + id, name);
        if (selected) {
            const auto accent = dark ? QJsonArray{0.7, 0.75, 0.53, 1} : QJsonArray{0.44, 0.49, 0.36, 1};
            fill(left, cardTop, 3, height, accent);
        }
        limited(label + (selected ? " / ACTIVE" : ""),
                left + 16, cardTop + 10 * scale, 10, cardWidth - 32);
        limited(name, left + 16, cardTop + 29 * scale, 22, cardWidth - 32, "demibold");
        const auto lines = m_glyphs->wrap(detail, cardWidth - 32, 14);
        for (int row = 0; row < std::min(3, int(lines.size())); ++row) {
            limited(lines.at(row), left + 16, cardTop + (75 + row * 21) * scale, 14, cardWidth - 32);
        }
        limited(note, left + 16, cardTop + 150 * scale, 12, cardWidth - 32);
    }
    const int pluginIndex = cardCount - 1;
    const auto cardTop = top(pluginIndex);
    if (m_contentSink) {
        m_contentSink->items.append({.title = "第三方平台插件",
                                     .action = "plugins",
                                     .card = ResponsiveHudContent::Card{
                                         .detail = "插件市场 / 安装与管理", .fullWidth = true}});
    } else {
        const auto left = x + (pluginIndex % columns) * (cardWidth + gap);
        const auto tint = dark ? QJsonArray{0.55, 0.59, 0.46, 0.12} : QJsonArray{0.44, 0.49, 0.36, 0.09};
        fill(left, cardTop, cardWidth, height, tint);
        hit(left, cardTop, cardWidth, height, "plugins", "第三方平台插件");
        limited("THIRD-PARTY / PLUGINS", left + 16, cardTop + 10 * scale, 10, cardWidth - 32);
        centeredText("+", left + cardWidth / 2, cardTop + 84 * scale, 54, "light", true);
        limited("第三方平台插件", left + 16, cardTop + 118 * scale, 22, cardWidth - 32, "demibold");
        limited("插件市场 / 安装与启用", left + 16, cardTop + 154 * scale, 12, cardWidth - 32);
    }
    return cardTop + height;
}

void NativeHud::paintSettingsCustomSection(const QString &renderer, const QRectF &body, double scroll) {
    Q_UNUSED(scroll);
    const auto baseInk = ink();
    const auto vertical = [textScale = textScale()](double value) { return value * textScale; };
    const auto muted = fade(baseInk, 0.55);
    const auto line = fade(baseInk, 0.25);
    const auto soft = dark ? QJsonArray{1, 1, 1, 0.05} : QJsonArray{0, 0, 0, 0.04};
    const bool compactContent = m_contentSink && compactSettingsOpen();

    auto stroke = [this](const QRectF &rect, QJsonArray color) {
        fill(rect.left(), rect.top(), rect.width(), 1, color);
        fill(rect.left(), rect.bottom() - 1, rect.width(), 1, color);
        fill(rect.left(), rect.top(), 1, rect.height(), color);
        fill(rect.right() - 1, rect.top(), 1, rect.height(), color);
    };
    auto actionBlock = [this, &stroke, &soft, &line, &baseInk, &muted, compactContent,
                        &vertical](const QRectF &rect, const QString &label, const QString &action,
                                   const QString &hitLabel, bool centeredLabel = false, bool enabled = true) {
        if (m_contentSink) {
            const auto title = compactContent && label.startsWith(hitLabel) ? label : hitLabel + " / " + label;
            m_contentSink->action(title, enabled ? action : QString());
            return;
        }
        fill(rect.left(), rect.top(), rect.width(), rect.height(), soft);
        stroke(rect, line);
        const auto shown = fit(label, 14, rect.width() - 26, "regular");
        if (centeredLabel) {
            centeredText(shown, rect.center().x(), rect.center().y(), 14, "regular", true);
        } else {
            text(shown, rect.left() + 12, rect.top() + vertical(15), 14, "regular", 0,
                 enabled ? baseInk : muted);
        }
        if (enabled) {
            hit(rect.left(), rect.top(), rect.width(), rect.height(), action, hitLabel);
        }
    };

    if (renderer == "output-status") {
        const auto diagnostics = m_host->playbackSnapshot();
        const auto device = QMediaDevices::defaultAudioOutput();
        const auto deviceText = device.isNull() ? QStringLiteral("无可用的系统输出设备")
                                                : QStringLiteral("系统默认 · %1").arg(device.description());
        limited(deviceText, body.left() + 8, body.top() + vertical(9.), 17, body.width() - 16., "demibold");
        QStringList format;
        switch (diagnostics.value("outputShareMode").toInt()) {
        case 1:
            format.append(QStringLiteral("共享模式"));
            break;
        case 2:
            format.append(QStringLiteral("独占模式"));
            break;
        default:
            if (diagnostics.value("outputClientFormatStatus").toInt() == 1 &&
                diagnostics.value("outputBackend").toInt() == 1) {
                format.append(QStringLiteral("系统音频输出"));
            }
            break;
        }
        const int actualRate = diagnostics.value("outputSampleRateHz").toInt();
        const int routeRate = diagnostics.value("routeSampleRateHz").toInt();
        if (actualRate > 0) {
            format.append(QStringLiteral("%1 Hz").arg(actualRate));
        } else if (routeRate > 0) {
            format.append(QStringLiteral("设备路由 %1 Hz").arg(routeRate));
        }
        if (!format.isEmpty()) {
            limited(format.join(QStringLiteral(" · ")), body.left() + 8, body.top() + vertical(45.), 14,
                    body.width() - 16., "regular");
        }
        return;
    }

    if (renderer == "provider-card") {
        const auto cardsBottom = paintProviderCards(body.left(), body.top() + vertical(4.), body.width());
        rule(body.left(), cardsBottom + vertical(20.), body.width(), .2);
        const auto warning = QStringLiteral("切换平台会停止当前播放，各平台账号与个人音乐独立保存。");
        text(fit(warning, 15, body.width(), "regular"),
             body.left(), cardsBottom + vertical(34.), 15);
        const auto editors = providerPlaylistEditors();
        const auto editing = editors.isEmpty() ? QStringLiteral("平台能力由插件声明。")
                                               : QStringLiteral("支持歌单编辑：") + editors.join("、");
        text(fit(editing, 15, body.width(), "regular"),
             body.left(), cardsBottom + vertical(60.), 15);

        QString accountLabel;
        QString accountAction;
        if (m_music->isLocal()) {
            accountLabel = QStringLiteral("文件夹管理 / 导入与索引");
            accountAction = "discover";
        } else if (m_music->isSiren()) {
            // 塞壬唱片使用官网曲库，没有账号登录入口。
            accountLabel = ProviderRegistry::instance().name("siren");
        } else if (m_music->uid.isEmpty()) {
            accountLabel = QStringLiteral("登录 / ") + m_music->providerName();
            accountAction = "music:login";
        } else {
            accountLabel = QStringLiteral("退出登录 / ") + m_music->nickname;
            accountAction = "music:logout";
        }
        const auto account = QRectF(body.left(), cardsBottom + vertical(92.),
                                    std::min(body.width(), 320.), vertical(46.));
        if (accountAction.isEmpty()) {
            text(accountLabel, account.left() + 2,
                 account.top() + vertical(15), 15, "regular", 0, baseInk);
        } else if (m_contentSink) {
            m_contentSink->action(accountLabel, accountAction);
        } else {
            actionBlock(account, accountLabel, accountAction, accountLabel);
        }
        const auto &registry = ProviderRegistry::instance();
        static const QHash<QString, QString> vipKeys{
            {"free", "vipFree"}, {"green", "vipGreen"}, {"super", "vipSuper"}, {"unknown", "vipUnknown"}};
        const auto vipLabel = registry.text(m_music->provider, vipKeys.value(m_music->vipLevel));
        const auto accountNote = registry.text(m_music->provider, "accountNote");
        const auto note =
            m_music->isSiren()
                ? (accountNote.isEmpty() ? registry.text("siren", "loginHint") : accountNote)
                : (!m_music->uid.isEmpty() && !vipLabel.isEmpty()
                       ? vipLabel
                       : (accountNote.isEmpty() ? QStringLiteral("各平台账号独立保存") : accountNote));
        if (m_contentSink) {
            if (note != QStringLiteral("各平台账号独立保存")) {
                m_contentSink->text(note);
            }
        } else if (body.right() - account.right() > 20.) {
            text(fit(note, 15, body.right() - account.right() - 20., "regular"), account.right() + 16.,
                 account.top() + vertical(14.), 15, "regular", 0, muted);
        }
        return;
    }

    const auto sectionRow = [this, &body, &muted, &baseInk, &line, &actionBlock, compactContent,
                             &vertical](double top, const QString &en, const QString &zh,
                                        const QString &label, const QString &action, const QString &hitLabel,
                                        const QString &note, bool enabled = true) {
        const auto control = QRectF(body.right() - 300, body.top() + vertical(top + 8), 300, vertical(48));
        if (!compactContent) {
            text(en, body.left(), body.top() + vertical(top + 10), 11, "regular", 0.08, muted);
            text(zh, body.left(), body.top() + vertical(top + 25), SettingTitleSize, "demibold", -0.01,
                 enabled ? baseInk : muted);
        }
        actionBlock(control, label, action, hitLabel, false, enabled);
        if (!note.isEmpty()) {
            text(note, body.left(), body.top() + vertical(top + 78), SettingNoteSize, "regular", 0, muted);
        }
        fill(body.left(), body.top() + vertical(top + 100), body.width(), 1, line);
    };

    if (renderer == "experimental") {
        sectionRow(4, "DISC ROTATION", QStringLiteral("唱片旋转"),
                   discRotation ? QStringLiteral("开启 / 点击关闭") : QStringLiteral("关闭 / 点击了解风险"),
                   "disc-rotation", QStringLiteral("唱片旋转"),
                   QStringLiteral("默认关闭；开启会增加持续渲染、耗电和发热。"));
        return;
    }

    if (renderer == "performance") {
        sectionRow(4, "PERFORMANCE", QStringLiteral("性能面板"), QStringLiteral("显示 / 隐藏 · F10"),
                   "performance:toggle", QStringLiteral("性能面板"),
                   QStringLiteral("在性能面板内手动收集、导出诊断文件。"));
        // main 新增：调试模式（原生崩溃诊断），仅桌面平台编译。
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN)
        const auto *debugSetting = SettingsSchema::find("debug-mode");
        const bool debugModeEnabled =
            debugSetting && SettingsSchema::enabled(*debugSetting, settingsContext());
        const bool debugMode = debugModeEnabled && m_host->preference("debug-mode") == "on";
        QString debugLabel;
        if (!debugModeEnabled) {
            debugLabel = QStringLiteral("关闭 · 遥测开启");
        } else if (debugMode) {
            debugLabel = QStringLiteral("开启 / 点击关闭");
        } else {
            debugLabel = QStringLiteral("关闭 / 点击开启");
        }
        QString debugNote = QStringLiteral("遥测开启时强制关闭本地调试。");
        if (debugModeEnabled) {
#if RHINE_SENTRY
            debugNote = QStringLiteral("仅保存本地诊断；从 Sentry 切换到本地调试需重启。");
#else
            debugNote = QStringLiteral("仅用于排查闪退与卡死；关闭后清空诊断数据，完全停止采集需重启。");
#endif
        }
        sectionRow(112, "DEBUG MODE", QStringLiteral("调试模式（原生崩溃诊断）"), debugLabel,
                   debugModeEnabled ? QStringLiteral("debug-mode") : QString(), QStringLiteral("调试模式"),
                   debugNote, debugModeEnabled);
#endif
#if RHINE_SENTRY
        const auto consent = m_host->preference(QLatin1String(RhineSentry::ConsentKey));
        const bool configured = RhineSentry::configured();
        const bool sentryDisabled = consent == QLatin1String(RhineSentry::DisabledPreference);
        auto status = QStringLiteral("未配置服务");
        if (configured) {
            if (sentryDisabled) {
                status = QStringLiteral("关闭 / 点击开启");
            } else if (!RhineSentry::preferenceEnabled(consent)) {
                status = QStringLiteral("端点已变更 / 运行诊断");
            } else {
                status = QStringLiteral("开启 / 点击关闭");
                if (!RhineSentry::active()) {
                    status = QStringLiteral("已开启 / 等待重启");
                }
            }
        }
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN)
        const int sentryTop = 220;
#else
        const int sentryTop = 112;
#endif
        sectionRow(sentryTop, "SENTRY", QStringLiteral("发送使用与诊断数据"), status,
                   configured ? QString::fromLatin1(RhineSentry::ConsentKey) : QString(),
                   QStringLiteral("Sentry 遥测"),
                   QStringLiteral("默认开启，可随时关闭。发送崩溃栈、启动耗时和白名单操作。"));
        auto diagnosticLabel = QStringLiteral("测试连接并激活端点");
        auto diagnosticNote = QStringLiteral("发送最小诊断事件；随后重新绑定当前 DSN，"
                                             "并在可能时立即恢复采集。");
        if (!configured) {
            diagnosticLabel = QStringLiteral("未配置端点");
            diagnosticNote = QStringLiteral("当前构建未配置有效的遥测服务地址。");
        } else if (sentryDisabled) {
            diagnosticLabel = QStringLiteral("请先开启遥测");
            diagnosticNote = QStringLiteral("遥测关闭时不会发送诊断事件。");
        } else if (sentryDiagnosticBusy) {
            diagnosticLabel = QStringLiteral("正在诊断…");
        } else if (!sentryDiagnosticMessage.isEmpty()) {
            diagnosticNote = sentryDiagnosticMessage;
        }
        sectionRow(sentryTop + 108, "TELEMETRY DIAGNOSTICS", QStringLiteral("遥测诊断"), diagnosticLabel,
                   QStringLiteral("sentry:diagnose"), QStringLiteral("遥测诊断"), diagnosticNote);
#endif
        return;
    }

    if (renderer == "storage") {
        const auto localControl = QRectF(body.right() - 300, body.top() + vertical(8), 300, vertical(48));
        if (!compactContent) {
            text("LOCAL AUDIO CACHE", body.left(), body.top() + vertical(10), 11, "regular", 0.08, muted);
            text(QStringLiteral("本地缓存"), body.left(), body.top() + vertical(25), SettingTitleSize, "demibold",
                 -0.01, baseInk);
        }
        actionBlock(localControl, QStringLiteral("管理本地缓存 ↗"), "audio-cache:open",
                    QStringLiteral("本地缓存"));
        text(audioCacheUsage.isEmpty() ? QStringLiteral("远程音频边下边播自动缓存到本地") : audioCacheUsage,
             body.left(), body.top() + vertical(72), SettingNoteSize, "regular", 0, muted);
        fill(body.left(), body.top() + vertical(100), body.width(), 1, line);

        const auto control = QRectF(body.right() - 300, body.top() + vertical(110), 300, vertical(48));
        if (!compactContent) {
            text("STORAGE", body.left(), body.top() + vertical(112), 11, "regular", 0.08, muted);
            text(QStringLiteral("结构化与图片缓存"), body.left(), body.top() + vertical(127), SettingTitleSize,
                 "demibold", -0.01, baseInk);
        }
        actionBlock(control, QStringLiteral("清除缓存"), "cache:clear", QStringLiteral("清除缓存"));
        text(cacheMessage.isEmpty() ? storageUsage : cacheMessage, body.left(), body.top() + vertical(174),
             SettingNoteSize, "regular", 0, muted);
        fill(body.left(), body.top() + vertical(202), body.width(), 1, line);

        const auto historyControl = QRectF(body.right() - 300, body.top() + vertical(212), 300, vertical(48));
        actionBlock(historyControl, QStringLiteral("清除历史"), "history:clear", QStringLiteral("清除历史"));
        text(QStringLiteral("搜索与播放历史"), body.left(), body.top() + vertical(226), SettingTitleSize,
             "regular", 0, baseInk);
        fill(body.left(), body.top() + vertical(264), body.width(), 1, line);
        return;
    }

    if (renderer == "update") {
        const auto buildLabel = RHINE_RELEASE_BUILD ? QString() : QStringLiteral(" · 开发版");
        text(QStringLiteral("当前版本 / ") + AppUpdater::currentVersion() + buildLabel, body.left(),
             body.top() + vertical(4), 18, "demibold", 0, baseInk);
        if (!RHINE_RELEASE_BUILD) {
            text(AppUpdater::commitTitle(), body.left(), body.top() + vertical(32), 12, "regular", 0, muted);
        }
        const auto autoUpdate = QRectF(body.right() - 300, body.top() + vertical(50), 300, vertical(48));
        actionBlock(autoUpdate,
                    m_host->preference("auto-update") == "off" ? QStringLiteral("启动检查 / 关闭")
                                                               : QStringLiteral("启动检查 / 开启"),
                    "update:auto", QStringLiteral("启动检查"));
        const auto status = m_host->updater.status();
        text(compactContent ? status : fit(status, SettingNoteSize, body.width() - 340, "regular"), body.left(),
             body.top() + vertical(68), SettingNoteSize, "regular", 0, muted);
        const auto check = QRectF(body.left(), body.top() + vertical(112), 170, vertical(46));
        actionBlock(check, m_host->updater.busy() ? QStringLiteral("取消") : QStringLiteral("检查更新"),
                    m_host->updater.busy() ? "update:cancel" : "update:check", QStringLiteral("检查更新"));
        if (!m_host->updater.busy() && m_host->updater.available()) {
            actionBlock(QRectF(body.left() + 186, body.top() + vertical(112), 210, vertical(46)),
                        QStringLiteral("前往更新 ↗"), "update:release", QStringLiteral("前往更新"));
        }
        actionBlock(QRectF(body.right() - 210, body.top() + vertical(112), 210, vertical(46)),
                    QStringLiteral("发布说明 ↗"), "update:release", QStringLiteral("发布说明"));
        text(QStringLiteral("更新将打开 GitHub 发布页面，请在浏览器中下载并安装。"), body.left(),
             body.top() + vertical(176), SettingNoteSize, "regular", 0, muted);
        return;
    }

    if (renderer == "defaults") {
        const auto restore = QRectF(body.left(), body.top() + vertical(6), 300, vertical(46));
        actionBlock(restore, QStringLiteral("恢复默认设置"), "settings:restore-defaults",
                    QStringLiteral("恢复默认设置"));
        text(QStringLiteral("仅重置终端偏好，平台、账号与更新状态保持不变。"), body.left() + 316,
             body.top() + vertical(18), 14, "regular", 0, muted);
        return;
    }
}

void NativeHud::applySettingValue(const QString &id, const QString &value) {
    const auto *descriptor = SettingsSchema::find(id);
    if (!descriptor) {
        return;
    }
    const auto context = settingsContext();
    if (!SettingsSchema::visible(*descriptor, context)) {
        return;
    }
    if (id == "debug-mode" && !SettingsSchema::enabled(*descriptor, context)) {
        m_host->setPreference("debug-mode", QStringLiteral("off"));
        return;
    }
    const auto current = SettingsSchema::read(*descriptor, context);
    const auto target = SettingsSchema::normalize(*descriptor, context, value);
    if (target == current.canonical) {
        return;
    }

    // 主题需要同时更新缓存、磁盘与场景波形，不能只写偏好。
    if (id == "theme") {
        if (!SettingsSchema::enabled(*descriptor, context)) {
            return;
        }
        themeMode = target;
        dark = target == "dark" || (target == "system" && m_host->systemDark());
        m_host->setPreference("theme", target);
        if (m_scene.theme) {
            m_scene.theme(dark);
        }
        m_host->invalidate();
        return;
    }
    if (id == "case-appearance") {
        if (target == "glass") {
            // 透明主题仅支持深色界面，先切到深色再切换场景外壳，避免出现浅色过渡帧。
            themeMode = QStringLiteral("dark");
            dark = true;
            if (expandedPreference == QLatin1String("theme")) {
                expandedPreference.clear();
            }
            m_host->setPreference("theme", themeMode);
            if (m_scene.theme) {
                m_scene.theme(true);
            }
        }
        m_host->setPreference(descriptor->binding.preferenceKey, target);
        m_host->invalidate();
        return;
    }
    if (id == "graphics-backend") {
        m_host->setPreference("graphics-backend", target);
        m_host->invalidate();
        return;
    }
    // 二元项复用旧动作，保持托盘、播放器、场景与偏好写入的原顺序。
    if (id == "motion") {
        action("motion");
        return;
    }
    if (id == "startup-animation") {
        action("startup-animation");
        return;
    }
    if (id == "vsync") {
        action("vsync");
        return;
    }
    if (id == "detail-autoplay") {
        action("detail-autoplay");
        return;
    }
    if (id == "single-play-mode") {
        action("single-play-mode");
        return;
    }
    if (id == "close-behavior") {
        action("close-behavior");
        return;
    }
    if (id == "alternative") {
        action("alternative");
        return;
    }
    if (id == "official-player") {
        action("music:activate");
        return;
    }
    if (id == "fg") {
#ifdef Q_OS_MACOS
        if (RhineRender::currentRenderMode(qEnvironmentVariable("RHINE_AA_MODE"), false).supersampling) {
            return;
        }
        m_host->setPreference("fg", target);
#endif
        return;
    }
    if (id == "archive-mask") {
        action("archive-mask:" + target);
        return;
    }
    if (id == "render-scale") {
        action("render-scale:" + target);
        return;
    }
    if (id == "aa-mode") {
        action("aa-mode:" + target);
        return;
    }
    if (id == "aa-scale") {
        action("aa-scale:" + target);
        return;
    }
    if (id == "msaa") {
        action("msaa:" + target);
        return;
    }
    if (id == "fsr-quality") {
        action("fsr-quality:" + target);
        return;
    }
    if (id == "fsr-sharpness") {
        action("fsr-sharpness:" + target);
        return;
    }
    if (id == "gpu-index") {
        action("gpu-index:" + target);
        return;
    }
    if (id == "quality") {
        action("quality:set:" + target);
        return;
    }
    // 新加入的普通偏好只需 descriptor + Host key，通用路径即可持久化。
    if (descriptor->binding.kind == SettingsSchema::BindingKind::Preference) {
        m_host->setPreference(descriptor->binding.preferenceKey, target);
        // 切歌行为即时生效，不依赖下一帧重读偏好。
        if (id == "skip-detail-on-switch") {
            skipDetailOnSwitch = target == "on";
            m_music->skipDetailOnSwitch = skipDetailOnSwitch;
        }
        m_host->invalidate();
    }
}

void NativeHud::restoreSettingsDefaults() {
    expandedPreference.clear();
    // 透明主题会锁死界面配色，恢复默认前先切回莱茵主题以解锁界面配色恢复。
    if (m_host->preference("case-appearance") == "glass") {
        applySettingValue(QStringLiteral("case-appearance"), QStringLiteral("classic"));
    }
    const auto context = settingsContext();
    for (const auto &descriptor : SettingsSchema::descriptors()) {
        if (descriptor.kind == SettingsSchema::SettingKind::Action ||
            descriptor.kind == SettingsSchema::SettingKind::Link ||
            descriptor.kind == SettingsSchema::SettingKind::Custom ||
            descriptor.binding.kind == SettingsSchema::BindingKind::CustomSection ||
            !SettingsSchema::visible(descriptor, context)) {
            continue;
        }
        // GPU 的默认值是清空偏好，不经过数值动作。
        if (descriptor.id == "gpu-index") {
            m_host->setPreference("gpu-index", QString());
            continue;
        }
        const auto defaultValue = SettingsSchema::resolvedDefault(descriptor, context);
        // 超采样只临时屏蔽 AA 和帧生成。恢复默认须同时重置保留的请求值。
        if (descriptor.id == "aa-mode") {
            m_host->setPreference(descriptor.binding.preferenceKey, defaultValue);
            qputenv("RHINE_AA_MODE", defaultValue.toUtf8());
        } else if (descriptor.id == "fg") {
            m_host->setPreference(descriptor.binding.preferenceKey, defaultValue);
        } else if (descriptor.id == "render-scale") {
            action("render-scale:" + defaultValue);
        } else {
            applySettingValue(descriptor.id, defaultValue);
        }
    }
    // 唱片旋转与自动更新由自定义区块绘制，不在 descriptor 表中，单独恢复默认。
    if (discRotation) {
        action("disc-rotation");
    }
    m_host->setPreference("auto-update", QString());
    // 调试模式仍是内部诊断偏好，但设置项已隐藏，恢复默认时必须显式关闭。
    m_host->setPreference("debug-mode", "off");
    if (PlatformFeatures::DesktopWindowControls && shortcuts) {
        if (PlatformFeatures::GlobalShortcuts) {
            shortcuts->setEnabled(false);
        }
        shortcuts->restoreDefaults();
    }
    // 桌面歌词的样式行不在主表中，整组恢复到新的默认值并关闭悬浮层。
    if (PlatformFeatures::DesktopLyrics) {
        m_host->setPreference(QString::fromLatin1(DesktopLyrics::EnabledKey), QStringLiteral("off"));
        DesktopLyrics::resetAppearance(m_host);
        desktopLyricsAppearanceLoaded = false;
    }
#ifdef Q_OS_MACOS
    m_host->setPreference(MacMenuBar::EnabledPreference, {});
    m_host->setPreference(MacMenuBar::ControlsPreference, {});
    m_host->setPreference(MacMenuBar::IconPreference, {});
    m_host->setPreference(MacMenuBar::WidthPreference, {});
    m_host->setPreference(MacMenuBar::TranslationPreference, {});
#endif
    settingsScroll = 0;
    refreshSettingsLayout();
    m_music->status = QStringLiteral("已恢复默认设置");
    m_host->invalidate();
}

void NativeHud::refreshStorageUsage() {
    m_music->storageStats([owner = QPointer(this)](QJsonArray items) {
        if (!owner || owner->modal != "settings") {
            return;
        }
        owner->storageUsage = QStringLiteral("结构化磁盘缓存暂不可用");
        owner->audioCacheUsage = QStringLiteral("本地音频缓存暂不可用");
        for (const auto &item : items) {
            const auto result = item.toObject();
            if (result["category"] == "cache.sqlite" && result["status"] == "available") {
                owner->storageUsage = QStringLiteral("结构化缓存占用 %1 MiB")
                                          .arg(result["fileBytes"].toDouble() / 1048576., 0, 'f', 1);
            } else if (result["category"] == "audio.cache" && result["status"] == "available") {
                const auto count = result["entryCount"].toInteger();
                const auto bytes = result["totalBytes"].toInteger();
                const auto limit = result["limitMiB"].toInteger(AudioCacheStore::DefaultLimitMiB);
                if (limit == 0) {
                    owner->audioCacheUsage = QStringLiteral("已关闭自动缓存 · 现有 %1 首（%2）")
                                                 .arg(count)
                                                 .arg(AudioCacheCard::formatBytes(bytes));
                } else if (count == 0) {
                    owner->audioCacheUsage =
                        QStringLiteral("暂无已缓存曲目 · 上限 ") + AudioCacheCard::formatLimit(limit);
                } else {
                    owner->audioCacheUsage = QStringLiteral("已缓存 %1 首 · 共 %2 / 上限 %3")
                                                 .arg(count)
                                                 .arg(AudioCacheCard::formatBytes(bytes))
                                                 .arg(AudioCacheCard::formatLimit(limit));
                }
            }
        }
        owner->m_host->invalidate();
    });
}
