#include "LyricPronunciation.h"
#include "Glyphs.h"

#include <QTextBoundaryFinder>
#include <algorithm>
#include <cmath>
#include <limits>

namespace LyricPronunciation {
namespace {
struct Cue {
    double time;
    qsizetype line;
    QString text;
};

QVector<Cue> cues(const QJsonArray &lines, double offset) {
    QVector<Cue> result;
    result.reserve(lines.size());
    for (qsizetype i = 0; i < lines.size(); ++i) {
        const auto line = lines.at(i).toObject();
        const auto time = line["startMs"].toDouble(std::numeric_limits<double>::quiet_NaN()) - offset;
        auto text = line["text"].toString().trimmed();
        if (!text.isEmpty() && text.size() <= 2000 && std::isfinite(time)) {
            result.append({time, i, std::move(text)});
        }
    }
    std::stable_sort(result.begin(), result.end(),
                     [](const Cue &a, const Cue &b) { return a.time < b.time; });
    return result;
}

qsizetype uniqueNearest(const QVector<Cue> &entries, double time) {
    const auto first = std::lower_bound(entries.cbegin(), entries.cend(), time,
                                        [](const Cue &cue, double value) { return cue.time < value; });
    const qsizetype split = first - entries.cbegin();
    double bestDistance = std::numeric_limits<double>::infinity();
    double nextDistance = bestDistance;
    qsizetype best = -1;
    for (qsizetype i = std::max(qsizetype(0), split - 2); i < std::min(entries.size(), split + 2); ++i) {
        const auto distance = std::abs(entries.at(i).time - time);
        if (distance < bestDistance) {
            nextDistance = bestDistance;
            bestDistance = distance;
            best = i;
        } else {
            nextDistance = std::min(nextDistance, distance);
        }
    }
    constexpr double MaximumDriftMs = 300;
    constexpr double AmbiguityMs = 45;
    const auto margin = bestDistance == 0 ? 0 : AmbiguityMs;
    return bestDistance <= MaximumDriftMs && nextDistance > bestDistance + margin ? best : -1;
}

struct Style {
    double baseSize;
    double baseStep;
    double rubySize;
    double rubyStep;
    double romajiSize;
    double romajiStep;
    double translationSize;
    double translationStep;
    double gap;
};

struct Cell {
    QString base;
    QString ruby;
    double baseWidth;
    double rubyWidth;
    double width;
    bool breakAfter;
};

bool layoutRuby(Row &row, Glyphs &glyphs, const QString &base, const QJsonArray &annotations, double width,
                const Style &style) {
    if (annotations.isEmpty() || base.contains('\n') || base.contains('\r')) {
        return false;
    }
    QTextBoundaryFinder graphemes(QTextBoundaryFinder::Grapheme, base);
    QTextBoundaryFinder lineBreaks(QTextBoundaryFinder::Line, base);
    QVector<Cell> cells;
    auto annotation = annotations.begin();
    bool hasRuby = false;
    for (qsizetype start = 0; start < base.size();) {
        graphemes.setPosition(start);
        auto end = graphemes.toNextBoundary();
        QString ruby;
        while (annotation != annotations.end() && (*annotation).toObject()["start"].toInt(-1) < start) {
            ++annotation;
        }
        if (annotation != annotations.end()) {
            const auto span = (*annotation).toObject();
            const auto length = span["length"].toInt();
            if (span["start"].toInt(-1) == start && length > 0 && length <= base.size() - start) {
                graphemes.setPosition(start + length);
                const auto reading = span["reading"].toString();
                if (!reading.isEmpty() && reading.size() <= 64 && graphemes.isAtBoundary() &&
                    glyphs.width(reading, style.rubySize) <= width &&
                    glyphs.width(base.mid(start, length), style.baseSize, "bold") <= width) {
                    end = start + length;
                    ruby = reading;
                    hasRuby = true;
                }
            }
        }
        const auto text = base.mid(start, end - start);
        const auto baseWidth = glyphs.width(text, style.baseSize, "bold");
        const auto rubyWidth = ruby.isEmpty() ? 0. : glyphs.width(ruby, style.rubySize);
        lineBreaks.setPosition(end);
        cells.append(
            {text, ruby, baseWidth, rubyWidth, std::max(baseWidth, rubyWidth), lineBreaks.isAtBoundary()});
        start = end;
    }
    if (!hasRuby) {
        return false;
    }

    const auto scale = glyphs.textScale();
    for (qsizetype first = 0; first < cells.size();) {
        qsizetype end = first;
        qsizetype lastBreak = first;
        double used = 0;
        while (end < cells.size() && (end == first || used + cells.at(end).width <= width)) {
            used += cells.at(end).width;
            if (cells.at(end).breakAfter) {
                lastBreak = end + 1;
            }
            ++end;
        }
        if (end < cells.size() && lastBreak > first) {
            end = lastBreak;
        }
        const auto hasReading = std::any_of(cells.cbegin() + first, cells.cbegin() + end,
                                            [](const Cell &cell) { return !cell.ruby.isEmpty(); });
        const double baseY = row.height + (hasReading ? style.rubyStep * scale : 0.);
        double x = 0;
        for (auto i = first; i < end;) {
            const auto &cell = cells.at(i);
            if (cell.ruby.isEmpty()) {
                const double plainX = x;
                QString text;
                do {
                    text += cells.at(i).base;
                    x += cells.at(i).width;
                    ++i;
                } while (i < end && cells.at(i).ruby.isEmpty());
                row.runs.append({std::move(text), plainX, baseY, style.baseSize, Role::Original});
                continue;
            }

            row.runs.append(
                {cell.base, x + (cell.width - cell.baseWidth) / 2, baseY, style.baseSize, Role::Original});
            row.runs.append(
                {cell.ruby, x + (cell.width - cell.rubyWidth) / 2, row.height, style.rubySize, Role::Ruby});
            x += cell.width;
            ++i;
        }
        row.height = baseY + style.baseStep * scale;
        first = end;
    }
    return true;
}
}

Mode readMode(const QString &preference) {
    if (preference == "off") {
        return Mode::Off;
    }
    return preference == "furigana" ? Mode::Furigana : Mode::Romaji;
}

QString modePreference(Mode mode) {
    switch (mode) {
    case Mode::Off:
        return "off";
    case Mode::Romaji:
        return "romaji";
    case Mode::Furigana:
        return "furigana";
    }
    return {};
}

QString modeLabel(Mode mode) {
    switch (mode) {
    case Mode::Off:
        return QStringLiteral("注音 · 关闭");
    case Mode::Romaji:
        return QStringLiteral("注音 · 罗马音");
    case Mode::Furigana:
        return QStringLiteral("注音 · 假名（实验）");
    }
    return {};
}

QJsonArray alignRomaji(const QJsonObject &document) {
    const auto tracks = document["romanization"].toObject();
    if (tracks.isEmpty()) {
        return {};
    }
    const auto lines = document["lines"].toArray();
    const auto originals = cues(lines, document["offsetMs"].toDouble());
    QStringList matched(lines.size(), QString());
    for (const auto *name : {"line", "word"}) {
        const auto track = tracks.value(name).toObject();
        const auto reference = track["lines"].toArray();
        const auto offset = track["offsetMs"].toDouble(std::numeric_limits<double>::quiet_NaN());
        if (reference.size() > 5000 || !std::isfinite(offset) || std::abs(offset) > 10000) {
            continue;
        }
        const auto annotations = cues(reference, offset);
        for (qsizetype i = 0; i < originals.size(); ++i) {
            const auto &original = originals.at(i);
            if (!matched.at(original.line).isEmpty()) {
                continue;
            }
            const auto index = uniqueNearest(annotations, original.time);
            if (index >= 0 && uniqueNearest(originals, annotations.at(index).time) == i) {
                matched[original.line] = annotations.at(index).text;
            }
        }
    }
    return QJsonArray::fromStringList(matched);
}

Row layoutRow(Glyphs &glyphs, const QJsonObject &line, const QJsonValue &annotation, double width,
              bool compact) {
    constexpr Style Desktop{34, 47, 16, 21, 19, 26, 23, 30, 32};
    constexpr Style Compact{22, 30, 11, 15, 12, 18, 15, 20, 22};
    const auto &style = compact ? Compact : Desktop;
    const double scale = glyphs.textScale();
    Row row;
    row.gap = style.gap * scale;
    auto text = line["text"].toString();
    if (text.isEmpty()) {
        text = QStringLiteral("•••");
    }
    const auto append = [&](const QString &value, double size, double step, Role role) {
        if (value.isEmpty()) {
            return;
        }
        const auto weight = role == Role::Romaji ? "regular" : "bold";
        for (const auto &wrapped : glyphs.wrap(value, width, size, weight)) {
            row.runs.append({wrapped, 0, row.height, size, role});
            row.height += step * scale;
        }
    };
    if (!layoutRuby(row, glyphs, text, annotation.toArray(), width, style)) {
        append(text, style.baseSize, style.baseStep, Role::Original);
    }
    append(annotation.toString(), style.romajiSize, style.romajiStep, Role::Romaji);
    append(line["translation"].toString(), style.translationSize, style.translationStep, Role::Translation);
    return row;
}
}
