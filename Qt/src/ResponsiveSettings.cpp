#include "ResponsiveHudLayout.h"
#include <algorithm>

namespace {
constexpr double Left = 20.;
constexpr double Right = 373.;
constexpr double Width = Right - Left;
constexpr double SearchTop = 130.;
constexpr double SearchHeight = 47.;
constexpr double SearchGap = 7.;
constexpr double ControlHeight = 34.;
constexpr double SectionHeaderHeight = 36.;
constexpr double NotePitch = 18.;
constexpr double AudioFaceHeight = 94.;
constexpr double CategoryPairHeight = 62.;
constexpr double IndexGap = 12.;
constexpr double SourceCardGap = 10.;
constexpr double SourceCardWidth = (Width - SourceCardGap) / 2.;
constexpr double SourceCardHeight = 146.;
constexpr double PluginCardHeight = 66.;

using SettingKind = SettingsSchema::SettingKind;

struct SettingsSectionLayout {
    const SettingsCard::SectionModel *section;
    double top;
    double rowsTop;
    QVector<QRectF> customBounds;
    QVector<double> heights;
};

bool isChoice(SettingKind kind) {
    return kind == SettingKind::Choice || kind == SettingKind::Switch;
}

bool isNumeric(SettingKind kind) {
    return kind == SettingKind::Slider || kind == SettingKind::Stepper;
}

QString settingNote(const SettingsSchema::SettingDescriptor &descriptor) {
    return descriptor.showDescription ? descriptor.description : descriptor.restartHint;
}

// 声学孔径的投影、外缘和凹槽共用同一中心轴；曲面只占主入口右侧。
void acousticAperture(ResponsiveHudCanvas &c, const QRectF &face) {
    const double x = face.right() - 80.;
    const double y = face.center().y() - 3.;
    const auto oval = [&](double w, double h, double dy, const QJsonArray &color) {
        c.commands.append(QJsonArray{"ellipse", color, x - w / 2., y + dy - h / 2., w, h});
    };
    c.save();
    c.clip(face);
    c.fill({face.left() + 194., y, face.width() - 194., .8}, {.67, .73, .69, .37});
    oval(110., 66., 8., {.04, .05, .05, .55});
    oval(110., 66., 4., {.19, .23, .22, 1.});
    oval(110., 66., 0., {.30, .35, .32, 1});
    c.ellipseOutline({x - 55., y - 33., 110., 66.}, {.73, .77, .71, .66}, 1.);
    oval(96., 54., 0., {.10, .13, .12, 1});
    oval(84., 43., -1., {.42, .45, .40, 1});
    oval(75., 37., 1., {.085, .10, .10, 1});
    c.fill({x - 50., y, 100., .8}, {.80, .82, .76, .49});
    c.fill({x - .4, y - 37., .8, 72.}, {.80, .82, .76, .34});
    c.fill({x - 3., y - 2.5, 6., 6.}, {0.949, 0.675, 0.161, 1.});
    c.restore();
}

void categoryIndex(ResponsiveHudCanvas &c, const QVector<ResponsiveHudLayout::SettingsCategory> &categories,
                   double top, double rowHeight, const QString &provider, const QString &focus) {
    const auto draw = [&](const char *id, const QRectF &rect, bool featured = false, bool paired = false) {
        const auto category = std::find_if(categories.cbegin(), categories.cend(),
                                           [id](const auto &item) { return item.id == QLatin1String(id); });
        if (category == categories.cend() || !rect.intersects({Left, 0., Width, c.contentBottom})) {
            return;
        }
        const auto route = "settings:category:" + category->id;
        if (featured) {
            const QJsonArray face{.105, .135, .123, 1.};
            const QJsonArray label{.965, .96, .935, 1.};
            c.fill(rect, face);
            acousticAperture(c, rect);
            c.fill({rect.left() + 14., rect.top() + 15., 16., 2.}, {.949, .675, .161, 1.});
            c.text(category->name, rect.left() + 15., rect.top() + 25., 22., 170., "demibold", label);
            c.text("音质 · 输出设备", rect.left() + 15., rect.top() + 58., 12., 164., "regular",
                   {.76, .80, .74, 1.});
            c.icon("right", rect.right() - 20., rect.center().y() - 6., 12., label);
        } else {
            const double y = rect.center().y();
            if (paired) {
                c.fill(rect, c.surface);
            }
            c.fill({rect.left(), rect.bottom() - .8, rect.width(), .8}, c.line);
            c.icon(category->icon, rect.left() + 12., y - 9., 18., c.ink);
            c.text(category->name, rect.left() + 41., y - 9., 15., rect.width() - 64., "demibold");
            if (category->id == "sources") {
                constexpr double ProviderWidth = 146.;
                const double left = rect.right() - 38. - std::min(ProviderWidth, c.measure(provider, 12.));
                c.text(provider, left, y - 8., 12., ProviderWidth, "regular", c.muted);
            }
            c.icon("right", rect.right() - 23., y - 6., 12., c.muted);
        }
        if (focus == route) {
            c.fill({rect.left(), rect.top() + 9., 2., rect.height() - 18.}, c.amber);
        }
        c.hit(rect, route, category->name);
    };

    const double split = Width * .41;
    const double pairTop = top + AudioFaceHeight + 6.;
    const double listTop = pairTop + CategoryPairHeight + IndexGap;
    draw("playback", {Left, top, Width, AudioFaceHeight}, true);
    const bool hasLyrics = std::any_of(categories.cbegin(), categories.cend(), [](const auto &category) {
        return category.id == "lyrics";
    });
    if (hasLyrics) {
        draw("lyrics", {Left, pairTop, split - 3., CategoryPairHeight}, false, true);
        draw("interface", {Left + split + 3., pairTop, Width - split - 3., CategoryPairHeight}, false, true);
    } else {
        draw("interface", {Left, pairTop, Width, CategoryPairHeight}, false, true);
    }
    draw("sources", {Left, listTop, Width, rowHeight});
    draw("graphics", {Left, listTop + rowHeight, Width, rowHeight});
    draw("storage", {Left, listTop + 2 * rowHeight, Width, rowHeight});
}

void settingsLink(ResponsiveHudCanvas &c, const QRectF &rect, const QString &title, const QString &route,
                  const QString &detail, bool focused) {
    c.fill({rect.left(), rect.bottom() - 1, rect.width(), .7}, c.line);
    if (focused) {
        c.fill({rect.left(), rect.top() + 7., 2, rect.height() - 14.}, c.amber);
    }
    const double middle = rect.center().y();
    const double textLeft = rect.left() + 10.;
    c.text(title, textLeft, detail.isEmpty() ? middle - 8. : rect.top() + 8., 15.,
           rect.right() - textLeft - 34., "demibold");
    c.text(detail, textLeft, rect.top() + 27., 12., rect.right() - textLeft - 34., "regular", c.muted);
    c.text("›", rect.right() - 20., middle - 11., 18., 16., "regular", c.muted);
    c.hit(rect, route, title);
}

void sourceCard(ResponsiveHudCanvas &c, const QRectF &rect, const ResponsiveHudContent::Item &item,
                bool focused) {
    const auto &card = *item.card;
    const double left = rect.left() + 13.;
    const double top = rect.top();
    c.fill(rect, card.selected ? c.raised : c.surface);
    c.fill({rect.left(), rect.bottom() - 1., rect.width(), 1.}, c.line);
    if (focused) {
        c.border(rect, c.amber);
    }

    if (card.fullWidth) {
        const QRectF mark{left, rect.center().y() - 19., 38., 38.};
        c.fill(mark, c.raised);
        const auto center = mark.center();
        c.fill({center.x() - 7., center.y() - 1., 14., 2.}, c.ink);
        c.fill({center.x() - 1., center.y() - 7., 2., 14.}, c.ink);
        c.text(item.title, mark.right() + 12., top + 13., 17., rect.width() - 94., "demibold");
        c.text(card.detail, mark.right() + 12., top + 38., 12., rect.width() - 94., "regular", c.muted);
        c.icon("right", rect.right() - 27., rect.center().y() - 7., 14., c.ink);
    } else {
        const double innerWidth = rect.width() - 26.;
        if (card.selected) {
            c.fill({rect.left(), top, 2., rect.height()}, c.amber);
            c.rightText("当前平台", rect.right() - 13., top + 12., 10., "demibold", c.ink);
        }
        c.text(card.eyebrow, left, top + 13., 10., innerWidth - (card.selected ? 46. : 0.),
               "regular", c.muted);
        const auto detailTop = c.paragraph(item.title, left, top + 33., 19., innerWidth, c.ink,
                                           "demibold", 2, 1.12) + 5.;
        c.paragraph(card.detail, left, detailTop, 12., innerWidth, c.ink, "regular", 2, 1.4);
        c.fill({left, rect.bottom() - 32., innerWidth, 1.}, c.line);
        c.text(card.status, left, rect.bottom() - 24., 11., innerWidth, "regular", c.muted);
    }
    c.hit(rect, item.action, item.title + (card.selected ? " / 当前平台" : ""));
}

void settingsControl(ResponsiveHudCanvas &c, const SettingsCard::RowModel &row, const QRectF &control,
                     const QString &focus) {
    const auto &descriptor = *row.descriptor;
    const auto kind = descriptor.kind;
    const auto color = row.enabled ? c.ink : c.muted;
    const auto cy = control.center().y();
    const double touchSize = control.height();
    const double inset = (touchSize - ControlHeight) / 2.;
    const auto chip = control.adjusted(0., inset, 0., -inset);
    if (descriptor.storage == SettingsSchema::StorageType::OnOff) {
        const auto route = "settings:toggle:" + descriptor.id;
        const bool on = row.value.boolean;
        const QRectF track{control.right() - 36., cy - 9., 36., 18.};
        c.fill(track, on && row.enabled ? c.amber : c.raised);
        if (!on || !row.enabled) {
            c.border(track, c.muted);
        }
        c.fill({on ? track.right() - 14. : track.left() + 4., cy - 5., 10., 10.},
               on && row.enabled ? QJsonArray{.074, .075, .078, 1.} : c.muted);
        c.text(row.label, track.left() - 38., cy - 8., 12., 32., "regular", color);
        if (row.enabled) {
            if (focus == route) {
                c.fill({track.left(), track.bottom() + 4., track.width(), 1.}, c.amber);
            }
            c.hit({Left, control.top(), Width, touchSize}, route, descriptor.titleZh + "，" + row.label);
        }
        return;
    }
    if (isNumeric(kind)) {
        c.text(row.label, control.left() + 5., cy - 8., 13., control.width() - 2 * touchSize - 10.,
               "demibold", color);
        const auto step = [&](double x, const QString &sign, const QString &value, const QString &label) {
            const QRectF target{x, control.top(), touchSize, touchSize};
            const QRectF button{x + (touchSize - 28.) / 2., cy - 14., 28., 28.};
            const auto action = descriptor.binding.actionPrefix + value;
            c.border(button, focus == action ? c.amber : c.line);
            c.centered(sign, target.center().x(), cy, 17., "regular",
                       row.enabled && !value.isEmpty() ? c.ink : c.muted);
            if (row.enabled && !value.isEmpty()) {
                c.hit(target, action, label + descriptor.titleZh);
            }
        };
        step(control.right() - 2 * touchSize, "−", row.decrementValue, "减小");
        step(control.right() - touchSize, "+", row.incrementValue, "增大");
        return;
    }
    const bool choice = isChoice(kind);
    const auto route = choice ? "expand:" + descriptor.id : descriptor.binding.action;
    const auto title = descriptor.actionLabel.isEmpty() ? row.label : descriptor.actionLabel;
    if (row.enabled && !route.isEmpty()) {
        if (row.expanded || focus == route) {
            c.fill(chip, c.raised);
            c.fill({chip.left() + 5., chip.bottom() - 1., chip.width() - 10., 1.}, c.amber);
        }
        c.text(choice ? (row.expanded ? "▴" : "▾") : "›", chip.right() - 17., cy - 8., 13., 14.,
               "regular", color);
        c.hit({Left, control.top(), Width, control.height()}, route, descriptor.titleZh);
    }
    const double valueWidth = chip.width() - 29.;
    const double textLeft = chip.right() - 20. - std::min(valueWidth, c.measure(title, 13.));
    c.text(title, textLeft, cy - 8., 13., valueWidth, "regular", row.expanded ? c.ink : color);
}

void settingsOptions(ResponsiveHudCanvas &c, const SettingsCard::RowModel &row, double y, double touchSize,
                     const QRectF &viewport, const QString &focus) {
    const auto &binding = row.descriptor->binding;
    const auto &prefix = binding.actionPrefix.isEmpty() ? binding.action : binding.actionPrefix;
    for (const auto &option : row.choices) {
        const QRectF rect{Left + 15., y, Width - 15., touchSize};
        if (rect.intersects(viewport)) {
            const auto action = prefix + option.value;
            c.fill({rect.left(), rect.bottom() - .7, rect.width(), .7}, c.line);
            c.hit(rect, action, option.label, {{"radio", true},
                                               {"checked", option.value == row.value.canonical},
                                               {"focused", focus == action},
                                               {"fullTop", rect.top() * c.unit},
                                               {"fullHeight", rect.height() * c.unit}});
        }
        y += touchSize;
    }
}
}

double ResponsiveHudLayout::settingsContentTop() const {
    return SearchTop + std::max(SearchHeight, m_settingsTouchSize) + SearchGap;
}

QRectF ResponsiveHudLayout::settingsViewport() const {
    const double top = settingsContentTop();
    return {0., top * m_unit, 393. * m_unit,
            std::max(0., m_height - BottomGestureInset - MiniPlayerNavigationHeight - top) * m_unit};
}

void ResponsiveHudLayout::settings(ResponsiveHudCanvas &c, const QJsonObject &source) {
    auto &page = *m_settings;
    const double touchSize = m_settingsTouchSize;
    const double categoryHeight = std::max(52., touchSize);
    const double resultHeight = std::max(54., touchSize);
    const double contentTop = settingsContentTop();
    if (!source["dark"].toBool()) {
        c.paper = {239 / 255., 237 / 255., 233 / 255., 1};
        c.ink = {18 / 255., 19 / 255., 20 / 255., 1};
        c.muted = {82 / 255., 86 / 255., 84 / 255., 1};
        c.surface = {250 / 255., 251 / 255., 249 / 255., 1};
        c.raised = {228 / 255., 226 / 255., 220 / 255., 1};
        c.line = c.ink;
        c.line[3] = .22;
        c.amber = {196 / 255., 91 / 255., 0, 1};
    }
    c.fill({0., 0., 393., c.height}, c.paper);
    const auto title = page.searching ? QStringLiteral("搜索结果") :
                       page.showCategories ? QStringLiteral("设置") : page.title;
    double titleLeft = Left;
    if (!page.showCategories) {
        const QRectF back{10., 55., touchSize, touchSize};
        const auto route = page.searching ? QStringLiteral("settings:clear-search")
                                         : QStringLiteral("settings:index");
        const auto label = page.searching ? QStringLiteral("退出搜索") : QStringLiteral("返回设置");
        if (page.focus == route) {
            c.border({14., 60., 32., 32.}, c.amber);
        }
        c.icon("back", 20., 66., 20., c.ink);
        c.hit(back, route, label);
        titleLeft = back.right() + 2.;
    }
    c.terminalHeader(title, "03", "SETTINGS / 终端配置", titleLeft);

    const QRectF search{Left, SearchTop, Width, std::max(SearchHeight, touchSize)};
    const bool canSubmit = page.searching && !page.matches.isEmpty();
    c.terminalSearchField(search, page.focus == "settings:search", canSubmit);
    c.field("settingsSearch", search.adjusted(0., 0., -touchSize, 0.));
    if (canSubmit) {
        const QRectF submit{Right - touchSize, search.top(), touchSize, search.height()};
        if (page.focus == "settings:search-submit") {
            c.border(submit, c.amber);
        }
        c.hit(submit, "settings:search-submit", "打开第一项设置");
    }

    const double viewportHeight = std::max(0., c.contentBottom - contentTop);
    const QRectF viewport{Left, contentTop, Width, viewportHeight};
    c.field("settingsScroll", {0., contentTop, 393., viewportHeight});
    const double indexHeight = AudioFaceHeight + 6. + CategoryPairHeight + IndexGap + 3 * categoryHeight;
    const double indexInset = std::clamp((viewportHeight - indexHeight) * .16, 0., 34.);
    QVector<SettingsSectionLayout> sections;
    double end = contentTop;
    double offset = page.model.scroll;
    if (page.showCategories) {
        end += indexInset + indexHeight;
    } else if (page.searching) {
        end += resultHeight * page.matches.size();
    } else {
        for (const auto &section : page.model.sections) {
            SettingsSectionLayout layout{&section, end, end + SectionHeaderHeight, {}, {}};
            end += SectionHeaderHeight;
            const auto &renderer = section.meta->customRenderer;
            if (!renderer.isEmpty() && renderer == page.targetRenderer) {
                offset = layout.top - contentTop;
            }
            bool needsSecondCard = false;
            for (const auto &item : page.custom.value(renderer)) {
                QRectF bounds;
                if (item.card && !item.card->fullWidth) {
                    const double height = std::max(SourceCardHeight, touchSize);
                    if (needsSecondCard) {
                        bounds = {Right - SourceCardWidth, end - height - SourceCardGap, SourceCardWidth, height};
                    } else {
                        bounds = {Left, end, SourceCardWidth, height};
                        end += height + SourceCardGap;
                    }
                    needsSecondCard = !needsSecondCard;
                } else {
                    double height = touchSize;
                    if (item.card) {
                        height = std::max(PluginCardHeight, touchSize);
                    } else if (item.action.isEmpty()) {
                        height = c.wrap(item.title, Width - 20., 12.).size() * NotePitch + 12.;
                    }
                    bounds = {Left, end, Width, height};
                    end += height + (item.card ? SourceCardGap : 0.);
                    needsSecondCard = false;
                }
                if (!page.targetAction.isEmpty() && renderer == page.targetRenderer &&
                    item.action == page.targetAction) {
                    offset = bounds.top() - contentTop;
                }
                layout.customBounds.append(bounds);
            }
            layout.rowsTop = end;
            for (const auto &row : section.rows) {
                const auto note = settingNote(*row.descriptor);
                const double noteHeight = note.isEmpty()
                                              ? 0.
                                              : c.wrap(note, Width - 12., 12.).size() * NotePitch + 3.;
                const double height = touchSize + noteHeight;
                const double expandedHeight = row.expanded ? row.choices.size() * touchSize : 0.;
                if (row.descriptor->id == page.target) {
                    if (row.expanded) {
                        // 展开时只移动必要的距离，长列表仍由同一个正文视口连续滚动。
                        const double visibleHeight = std::min(height + expandedHeight, viewport.height());
                        offset = std::clamp(offset, end + visibleHeight - viewport.bottom(), end - contentTop);
                    } else {
                        const bool firstItem = layout.heights.isEmpty() && layout.customBounds.isEmpty();
                        const double targetTop = firstItem ? layout.top : end;
                        offset = targetTop - contentTop;
                    }
                }
                layout.heights.append(height);
                end += height + expandedHeight;
            }
            end += 12.;
            sections.append(std::move(layout));
        }
    }
    m_settingsMaximum = std::max(0., end - viewport.bottom());
    offset = std::clamp(offset, 0., m_settingsMaximum);
    page.model.scroll = offset;

    c.beginContent(contentTop);
    if (page.showCategories) {
        categoryIndex(c, page.categories, contentTop + indexInset - offset, categoryHeight,
                      source["providerName"].toString(), page.focus);
    } else if (page.searching) {
        if (page.matches.isEmpty()) {
            c.text("没有符合的设置项", Left, contentTop + 16., 16., Width, "regular", c.muted);
        }
        const auto [first, last] = c.visibleRows(contentTop - offset, resultHeight, page.matches.size());
        for (int index = first; index < last; ++index) {
            const auto &match = page.matches.at(index);
            const auto group = std::find_if(page.categories.cbegin(), page.categories.cend(),
                                            [&](const auto &item) { return item.id == match.category; });
            const auto route = "settings:found:" + QString::number(index);
            const double y = contentTop + index * resultHeight - offset;
            auto detail = group == page.categories.cend() ? QString() : group->name;
            if (!match.note.isEmpty()) {
                detail += QStringLiteral(" · ") + match.note;
            }
            settingsLink(c, {Left, y, Width, resultHeight}, match.title, route, detail,
                         page.focus == route);
        }
    }

    for (const auto &layout : sections) {
        const auto &section = *layout.section;
        const double top = layout.top - offset;
        double y = layout.rowsTop - offset;
        c.fill({Left, top + 2., Width, SectionHeaderHeight - 5.}, c.raised);
        c.fill({Left + 9., top + 14., 4., 4.}, c.amber);
        c.text(section.meta->titleZh, Left + 21., top + 7., 15., Width - 29., "demibold");
        qsizetype customIndex = 0;
        for (const auto &item : page.custom.value(section.meta->customRenderer)) {
            const auto bounds = layout.customBounds.at(customIndex++).translated(0., -offset);
            if (bounds.intersects(viewport)) {
                if (item.card) {
                    sourceCard(c, bounds, item, page.focus == item.action);
                } else if (item.action.isEmpty()) {
                    c.paragraph(item.title, Left + 10., bounds.top() + 5., 12., Width - 20., c.muted,
                                "regular", 0, NotePitch / 12.);
                } else {
                    settingsLink(c, bounds, item.title, item.action, {}, page.focus == item.action);
                }
            }
        }
        qsizetype index = 0;
        for (const auto &row : section.rows) {
            const double height = layout.heights.at(index++);
            if (y + height > contentTop && y < viewport.bottom()) {
                const auto &descriptor = *row.descriptor;
                const auto title = descriptor.actionLabel.isEmpty() ? row.label : descriptor.actionLabel;
                double controlWidth = std::clamp(c.measure(title, 13.) + 30., std::max(70., touchSize), 154.);
                if (isNumeric(descriptor.kind)) {
                    controlWidth = std::min(c.measure(row.label, 13., "demibold") + 12. + 2 * touchSize, 208.);
                }
                const QRectF control{Right - controlWidth, y, controlWidth, touchSize};
                const double titleWidth = control.left() - Left - 16.;
                const auto titleLines = c.wrap(descriptor.titleZh, titleWidth, 14., "demibold");
                const auto lineCount = std::min<qsizetype>(2, titleLines.size());
                const double labelTop = y + (touchSize - lineCount * 17.) / 2.;
                c.paragraph(descriptor.titleZh, Left + 6., labelTop, 14., titleWidth,
                            row.enabled ? c.ink : c.muted, "demibold", 2, 17. / 14.);
                c.paragraph(settingNote(descriptor), Left + 6., y + touchSize, 12., Width - 12., c.muted,
                            "regular", 0, NotePitch / 12.);
                c.fill({Left + 6., y + height - .7, Width - 6., .7}, c.line);
                settingsControl(c, row, control, page.focus);
            }
            y += height;
            if (row.expanded) {
                settingsOptions(c, row, y, touchSize, viewport, page.focus);
                y += touchSize * row.choices.size();
            }
        }
    }
    c.endContent();
}
