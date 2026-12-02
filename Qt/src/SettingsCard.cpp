#include "SettingsCard.h"
#include "HudScroll.h"
#include <QtGlobal>
#include <algorithm>
#include <cmath>

namespace SettingsCard {
namespace {
constexpr double HeaderHeight = 46.;
constexpr double SectionGap = 24.;
constexpr double RowHeight = 66.;
constexpr double RowHeightWithHint = 82.;
constexpr double RowGap = 10.;
constexpr double RowTitleTextSize = 17.;
constexpr double RowHintTextSize = RowTitleTextSize;
constexpr double OptionHeight = 50.;
constexpr double BottomPad = 28.;
constexpr double ContentInset = 14.;
constexpr double ControlWidth = 300.;
constexpr double LinkGap = 16.;
constexpr double LinkRowHeight = 50.;
constexpr double LinkRowStep = 60.;

double scaled(double value, double textScale) {
    return value * textScale;
}

QJsonArray fade(const QJsonArray &color, double alpha) {
    auto value = color;
    value[3] = alpha;
    return value;
}

QString actionFor(const RowModel &row) {
    return row.descriptor->binding.actionPrefix.isEmpty() ? row.descriptor->binding.action
                                                          : row.descriptor->binding.actionPrefix;
}

QString rowIndex(int index) {
    return QString::number(index + 1).rightJustified(2, '0');
}

void drawSectionHeader(const SectionLayout &section, const Colors &colors, const Canvas &canvas) {
    const auto header = section.header;
    const auto left = header.left() + ContentInset;
    const auto width = header.width() - ContentInset * 2;
    if (section.desktop) {
        canvas.text(section.section->meta->titleZh, left, header.top() + scaled(8, section.textScale), 18,
                    "demibold", 0, colors.ink);
        canvas.fill(left, header.bottom() - 1, width, 1, colors.line);
        return;
    }
    canvas.text(QString::number(section.section->meta->number).rightJustified(2, '0'), left,
                header.top() + scaled(12, section.textScale), 11, "regular", 0.05, colors.muted);
    canvas.text(section.section->meta->titleEn + " / " + section.section->meta->titleZh,
                left + scaled(26, section.textScale),
                header.top() + scaled(9, section.textScale), 14, "demibold", 0.06, colors.ink);
    canvas.fill(left, header.bottom() - 1, width, 1, colors.line);
}

void drawOptions(const RowLayout &layout, const RowModel &row, const Colors &colors, const Canvas &canvas) {
    const auto options = layout.options;
    canvas.fill(options.left(), options.top(), options.width(), options.height(), colors.soft);
    canvas.stroke(options, colors.line);
    const auto scale = layout.textScale;
    const auto optionHeight = scaled(OptionHeight, scale);
    for (int index = 0; index < row.choices.size(); ++index) {
        const auto &choice = row.choices.at(index);
        const auto rect = QRectF(options.left() + scaled(2, scale),
                                 options.top() + scaled(2, scale) + index * optionHeight,
                                 options.width() - scaled(4, scale), optionHeight - scaled(4, scale));
        const bool active = choice.value == row.value.canonical;
        if (active) {
            canvas.fill(rect.left(), rect.top(), 3, rect.height(), colors.gold);
        }
        canvas.text(canvas.fit(choice.label, 15, rect.width() - 32, "regular"), rect.left() + 14,
                    rect.top() + scaled(15, scale), 15, active ? "demibold" : "regular", 0, colors.ink);
        canvas.hit(rect.left(), rect.top(), rect.width(), rect.height(), actionFor(row) + choice.value,
                   choice.label);
    }
}

void drawChoice(const RowLayout &layout, const RowModel &row, const Colors &colors, const Canvas &canvas) {
    const auto control = layout.control;
    const auto scale = layout.textScale;
    canvas.fill(control.left(), control.top(), control.width(), control.height(), colors.soft);
    canvas.stroke(control, colors.line);
    canvas.text(canvas.fit(row.label, 15, control.width() - 48, "regular"), control.left() + 14,
                control.center().y() - scaled(7, scale), 15, "regular", 0,
                row.enabled ? colors.ink : fade(colors.ink, 0.35));
    canvas.text(row.expanded ? "▴" : "▾", control.right() - 24, control.center().y() - scaled(7, scale), 14, "regular", 0,
                row.enabled ? colors.muted : fade(colors.muted, 0.3));
    if (row.enabled) {
        canvas.hit(control.left(), control.top(), control.width(), control.height(),
                   "expand:" + row.descriptor->id, row.descriptor->titleZh);
        // 保留旧版值循环动作的可达性：点标题区仍可切换，右侧控件负责下拉。
        if (!row.descriptor->binding.action.isEmpty()) {
            const bool stacked = layout.desktop && control.top() > layout.bounds.top() + scaled(50, scale);
            const auto labelLeft = layout.bounds.left() + (layout.desktop ? 0. : 30.);
            const auto labelWidth = stacked ? layout.bounds.width() : control.left() - labelLeft - 8.;
            const auto labelHeight = stacked ? control.top() - layout.bounds.top() : layout.bounds.height();
            if (labelWidth > 0) {
                canvas.hit(labelLeft, layout.bounds.top() + 4, labelWidth, labelHeight - 8,
                           row.descriptor->binding.action, row.descriptor->titleZh);
            }
        }
    }
}

void drawStepper(const RowLayout &layout, const RowModel &row, const Colors &colors, const Canvas &canvas) {
    const auto control = layout.control;
    const auto scale = layout.textScale;
    canvas.fill(control.left(), control.top(), control.width(), control.height(), colors.soft);
    canvas.stroke(control, colors.line);

    // 数值在减号左侧；进度条垂直居中并位于加减按钮之间。
    canvas.text(canvas.fit(row.label, 15, 96, "demibold"), control.left() + 2,
                control.center().y() - scaled(7, scale), 15,
                "demibold", 0, row.enabled ? colors.ink : fade(colors.ink, 0.35));
    const auto buttonSize = scaled(32, scale);
    const auto minus = QRectF(control.left() + 100, control.center().y() - buttonSize / 2,
                              buttonSize, buttonSize);
    const auto plus = QRectF(control.right() - 8 - buttonSize, control.center().y() - buttonSize / 2,
                             buttonSize, buttonSize);
    canvas.stroke(minus, colors.line);
    canvas.stroke(plus, colors.line);
    canvas.centered("−", minus.center().x(), minus.center().y(), 19, "regular", true);
    canvas.centered("＋", plus.center().x(), plus.center().y(), 16, "regular", true);

    if (row.numericValues.size() > 1 && plus.left() - minus.right() > scaled(32, scale)) {
        const auto track =
            QRectF(minus.right() + scaled(12, scale), control.center().y() - scaled(2, scale),
                   plus.left() - minus.right() - scaled(24, scale), scaled(4, scale));
        canvas.fill(track.left(), track.top(), track.width(), track.height(), colors.faint);
        const int count = int(row.numericValues.size());
        double selected = count - 1;
        for (int index = 1; index < count; ++index) {
            const int upper = row.numericValues.at(index);
            if (row.value.integer <= upper) {
                const int lower = row.numericValues.at(index - 1);
                const double progress = double(std::clamp(row.value.integer, lower, upper) - lower);
                selected = index - 1 + progress / (upper - lower);
                break;
            }
        }
        const double fraction = selected / (count - 1);
        canvas.fill(track.left(), track.top(), track.width() * fraction, track.height(), colors.gold);
        const auto knobSize = scaled(8, scale);
        const auto knobX = track.left() + track.width() * fraction - knobSize / 2;
        canvas.fill(knobX, track.top() - scaled(5, scale), knobSize, scaled(14, scale), colors.ink);
        if (row.enabled) {
            const auto segment = track.width() / std::max(1, count);
            for (int index = 0; index < count; ++index) {
                canvas.hit(track.left() + index * segment, track.top() - scaled(10, scale), segment,
                           scaled(24, scale),
                           actionFor(row) + QString::number(row.numericValues.at(index)),
                           row.descriptor->titleZh);
            }
        }
    }
    if (row.enabled) {
        if (!row.decrementValue.isEmpty()) {
            canvas.hit(minus.left(), minus.top(), minus.width(), minus.height(),
                       actionFor(row) + row.decrementValue, row.descriptor->titleZh);
        }
        if (!row.incrementValue.isEmpty()) {
            canvas.hit(plus.left(), plus.top(), plus.width(), plus.height(),
                       actionFor(row) + row.incrementValue, row.descriptor->titleZh);
        }
    }
}

void drawAction(const RowLayout &layout, const RowModel &row, const Colors &colors, const Canvas &canvas) {
    const auto control = layout.control;
    const auto scale = layout.textScale;
    canvas.fill(control.left(), control.top(), control.width(), control.height(), colors.soft);
    canvas.stroke(control, colors.line);
    canvas.text(canvas.fit(row.descriptor->actionLabel, 15, control.width() - 48, "regular"),
                control.left() + 14, control.center().y() - scaled(7, scale), 15, "regular", 0,
                row.enabled ? colors.ink : fade(colors.ink, 0.35));
    canvas.text("→", control.right() - 24, control.center().y() - scaled(7, scale), 14, "regular", 0,
                row.enabled ? colors.muted : fade(colors.muted, 0.3));
    if (row.enabled) {
        canvas.hit(control.left(), control.top(), control.width(), control.height(),
                   row.descriptor->binding.action, row.descriptor->titleZh);
    }
}

void drawTextInput(const RowLayout &layout, const RowModel &row, const Colors &colors, const Canvas &canvas) {
    const auto control = layout.control;
    const auto scale = layout.textScale;
    canvas.fill(control.left(), control.top(), control.width(), control.height(), colors.soft);
    canvas.stroke(control, colors.line);
    canvas.text(canvas.fit(row.label, 15, control.width() - 48, "regular"), control.left() + 14,
                control.center().y() - scaled(7, scale), 15, "regular", 0,
                row.enabled ? colors.ink : fade(colors.ink, 0.35));
    canvas.text("✎", control.right() - 24, control.center().y() - scaled(7, scale), 14, "regular", 0,
                row.enabled ? colors.muted : fade(colors.muted, 0.3));
    if (row.enabled) {
        canvas.hit(control.left(), control.top(), control.width(), control.height(),
                   "setting-edit:" + row.descriptor->id, row.descriptor->titleZh);
    }
}

void drawLink(const RowLayout &layout, const RowModel &row, const Colors &colors, const Canvas &canvas) {
    const auto rect = layout.bounds;
    const auto scale = layout.textScale;
    canvas.fill(rect.left(), rect.top(), rect.width(), rect.height(), colors.soft);
    canvas.stroke(rect, colors.line);
    canvas.text(canvas.fit(row.descriptor->actionLabel, 14, rect.width() - 40, "regular"), rect.left() + 12,
                rect.center().y() - scaled(7, scale), 14, "regular", 0, colors.ink);
    canvas.text("↗", rect.right() - 22, rect.center().y() - scaled(6, scale), 13, "regular", 0, colors.muted);
    canvas.hit(rect.left(), rect.top(), rect.width(), rect.height(), row.descriptor->binding.action,
               row.descriptor->actionLabel);
}

void drawRow(const RowLayout &layout, const RowModel &row, int index, const Colors &colors,
             const Canvas &canvas, const QRectF &viewport) {
    if (row.descriptor->kind == SettingsSchema::SettingKind::Link) {
        drawLink(layout, row, colors, canvas);
        return;
    }
    const auto rect = layout.bounds;
    const auto scale = layout.textScale;
    const auto ink = row.enabled ? colors.ink : fade(colors.ink, 0.35);
    const auto muted = row.enabled ? colors.muted : fade(colors.muted, 0.28);
    canvas.fill(rect.left(), rect.bottom() - 1, rect.width(), 1, colors.line);
    if (layout.desktop) {
        const bool stacked = layout.control.top() > rect.top() + scaled(50, scale);
        const auto titleWidth = stacked ? rect.width() : layout.control.left() - rect.left() - 20;
        canvas.text(canvas.fit(row.descriptor->titleZh, 18, titleWidth, "demibold"), rect.left(),
                    rect.top() + scaled(10, scale), 18, "demibold", 0, ink);
        if (!row.descriptor->description.isEmpty()) {
            canvas.text(canvas.fit(row.descriptor->description, 13, titleWidth, "regular"), rect.left(),
                        rect.top() + scaled(36, scale), 13, "regular", 0, muted);
        }
        auto timing = row.descriptor->restartHint;
        if (timing.isEmpty() && row.descriptor->kind != SettingsSchema::SettingKind::Action) {
            timing = QStringLiteral("立即生效");
        }
        if (!timing.isEmpty()) {
            const auto top = row.descriptor->description.isEmpty() ? 36. : 56.;
            canvas.text(canvas.fit(timing, 12, titleWidth, "regular"), rect.left(),
                        rect.top() + scaled(top, scale), 12, "regular", 0,
                        row.enabled ? colors.timingHint : fade(colors.timingHint, 0.55));
        }
    } else {
        canvas.text(rowIndex(index), rect.left(), rect.top() + scaled(25, scale), 11, "regular", 0.04, muted);
        const auto titleLeft = rect.left() + scaled(30, scale);
        canvas.text(row.descriptor->titleEn, titleLeft, rect.top() + scaled(10, scale), 11, "regular", 0.08,
                    muted);
        canvas.text(row.descriptor->titleZh, titleLeft, rect.top() + scaled(25, scale), RowTitleTextSize,
                    "demibold", -0.01, ink);
        const auto &hint =
            row.descriptor->showDescription ? row.descriptor->description : row.descriptor->restartHint;
        if (!hint.isEmpty()) {
            canvas.text(hint, titleLeft, rect.top() + scaled(47, scale), RowHintTextSize, "regular", 0.03,
                        muted);
        }
    }

    switch (row.descriptor->kind) {
    case SettingsSchema::SettingKind::Switch:
        drawChoice(layout, row, colors, canvas);
        break;
    case SettingsSchema::SettingKind::Choice:
        drawChoice(layout, row, colors, canvas);
        break;
    case SettingsSchema::SettingKind::Stepper:
    case SettingsSchema::SettingKind::Slider:
        drawStepper(layout, row, colors, canvas);
        break;
    case SettingsSchema::SettingKind::Action:
        drawAction(layout, row, colors, canvas);
        break;
    case SettingsSchema::SettingKind::Link:
        drawLink(layout, row, colors, canvas);
        break;
    case SettingsSchema::SettingKind::TextInput:
        drawTextInput(layout, row, colors, canvas);
        break;
    case SettingsSchema::SettingKind::Custom:
        break;
    }

    if (row.expanded && row.enabled) {
        const auto options = layout.options;
        if (options.intersects(viewport)) {
            drawOptions(layout, row, colors, canvas);
        }
    }
}
}

Layout layout(const Model &model) {
    Layout result;
    result.viewport = model.viewport;
    const auto scale = std::max(1., model.textScale);
    const auto left = model.viewport.left() + ContentInset;
    const auto width = model.viewport.width() - ContentInset * 2;
    double cursor = model.viewport.top();
    for (const auto &section : model.sections) {
        SectionLayout sectionLayout;
        sectionLayout.section = &section;
        sectionLayout.textScale = scale;
        sectionLayout.desktop = model.desktop;
        const auto headerHeight = scaled(HeaderHeight, scale);
        sectionLayout.header = QRectF(model.viewport.left(), cursor, model.viewport.width(), headerHeight);
        cursor += headerHeight;
        if (!section.meta->customRenderer.isEmpty()) {
            const auto bodyHeight = scaled(
                section.customHeight >= 0 ? section.customHeight : std::max(0., section.meta->customHeight),
                scale);
            sectionLayout.body = QRectF(left, cursor, width, bodyHeight);
            sectionLayout.height = headerHeight + bodyHeight;
            cursor += bodyHeight + scaled(SectionGap, scale);
        } else if (section.meta->id == SettingsSchema::SectionId::Project) {
            const auto linkWidth = (width - LinkGap) / 2;
            for (int index = 0; index < section.rows.size(); ++index) {
                RowLayout rowLayout;
                rowLayout.row = &section.rows.at(index);
                rowLayout.textScale = scale;
                rowLayout.bounds = QRectF(left + (index % 2) * (linkWidth + LinkGap),
                                          cursor + (index / 2) * scaled(LinkRowStep, scale), linkWidth,
                                          scaled(LinkRowHeight, scale));
                sectionLayout.rows.append(rowLayout);
            }
            const auto bodyHeight = ((section.rows.size() + 1) / 2) * scaled(LinkRowStep, scale);
            sectionLayout.body = QRectF(left, cursor, width, bodyHeight);
            sectionLayout.height = headerHeight + bodyHeight;
            cursor += bodyHeight + scaled(SectionGap, scale);
        } else {
            const auto bodyTop = cursor;
            for (auto &row : section.rows) {
                const auto hasHint = model.desktop || (row.descriptor->showDescription
                                                           ? !row.descriptor->description.isEmpty()
                                                           : !row.descriptor->restartHint.isEmpty());
                const bool stacked = model.desktop && width < scaled(630, scale);
                const auto rowHeight =
                    scaled((hasHint ? RowHeightWithHint : RowHeight) + (stacked ? 50. : 0.), scale);
                const auto controlWidth = std::min(ControlWidth, width - scaled(20, scale));
                RowLayout rowLayout;
                rowLayout.row = &row;
                rowLayout.textScale = scale;
                rowLayout.desktop = model.desktop;
                rowLayout.bounds = QRectF(left, cursor, width, rowHeight);
                rowLayout.control = QRectF(left + width - controlWidth,
                                           cursor + scaled(stacked ? (hasHint ? 77. : 61.) : 9., scale),
                                           controlWidth, scaled(48, scale));
                if (row.expanded && row.enabled) {
                    rowLayout.optionsHeight = row.choices.size() * scaled(OptionHeight, scale) + scaled(4, scale);
                    rowLayout.options =
                        QRectF(rowLayout.control.left(), cursor + rowHeight + scaled(2, scale), controlWidth,
                               rowLayout.optionsHeight);
                }
                sectionLayout.rows.append(rowLayout);
                cursor += rowHeight + scaled(RowGap, scale) + rowLayout.optionsHeight;
            }
            sectionLayout.body = QRectF(left, bodyTop, width, cursor - bodyTop);
            sectionLayout.height = headerHeight + (cursor - bodyTop);
            cursor += scaled(SectionGap, scale);
        }
        result.sections.append(sectionLayout);
    }
    result.contentHeight = cursor - model.viewport.top() + BottomPad;
    result.maximumScroll = HudScroll::maximum(result.contentHeight, model.viewport.height());
    return result;
}

void paint(const Model &model, const Layout &layout, const Colors &colors, const Canvas &canvas) {
    for (const auto &section : layout.sections) {
        SectionLayout scrolled = section;
        scrolled.header.translate(0, -model.scroll);
        scrolled.body.translate(0, -model.scroll);
        for (auto &row : scrolled.rows) {
            row.bounds.translate(0, -model.scroll);
            row.control.translate(0, -model.scroll);
            row.options.translate(0, -model.scroll);
        }
        if (scrolled.header.intersects(model.viewport)) {
            drawSectionHeader(scrolled, colors, canvas);
        }
        if (!scrolled.section->meta->customRenderer.isEmpty()) {
            if (scrolled.body.intersects(model.viewport)) {
                canvas.custom(scrolled.section->meta->customRenderer, scrolled.body, model.scroll);
            }
            continue;
        }
        int index = 0;
        for (const auto &rowLayout : scrolled.rows) {
            const bool rowVisible = rowLayout.bounds.intersects(model.viewport);
            const bool optionsVisible =
                rowLayout.row->expanded && rowLayout.options.intersects(model.viewport);
            if (rowVisible) {
                drawRow(rowLayout, *rowLayout.row, index, colors, canvas, model.viewport);
            }
            if (optionsVisible && !rowVisible) {
                drawOptions(rowLayout, *rowLayout.row, colors, canvas);
            }
            ++index;
        }
    }
}
}
