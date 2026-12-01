#include "LyricPronunciation.h"
#include "Glyphs.h"
#include "Host.h"

#include <QPointer>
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

}

QVector<RubyRow> layoutRubyRows(const QString &base, const QJsonArray &annotations, double width,
                                const RubyStyle &style, const MeasureText &measure, int maximumRows) {
    if (annotations.isEmpty() || maximumRows == 0 || base.contains('\n') || base.contains('\r')) {
        return {};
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
                    measure(reading, style.rubySize, "regular") <= width &&
                    measure(base.mid(start, length), style.baseSize, style.baseWeight) <= width) {
                    end = start + length;
                    ruby = reading;
                    hasRuby = true;
                }
            }
        }
        const auto text = base.mid(start, end - start);
        const auto baseWidth = measure(text, style.baseSize, style.baseWeight);
        const auto rubyWidth = ruby.isEmpty() ? 0. : measure(ruby, style.rubySize, "regular");
        lineBreaks.setPosition(end);
        cells.append(
            {text, ruby, baseWidth, rubyWidth, std::max(baseWidth, rubyWidth), lineBreaks.isAtBoundary()});
        start = end;
    }
    if (!hasRuby) {
        return {};
    }

    QVector<RubyRow> rows;
    for (qsizetype first = 0; first < cells.size() && (maximumRows < 0 || rows.size() < maximumRows);) {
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
        const bool truncated = rows.size() + 1 == maximumRows && end < cells.size();
        double ellipsisWidth = 0;
        if (truncated) {
            ellipsisWidth = measure(QStringLiteral("…"), style.baseSize, style.baseWeight);
            used = ellipsisWidth;
            for (auto i = first; i < end; ++i) {
                used += cells.at(i).width;
            }
            while (end > first && used > width) {
                used -= cells.at(--end).width;
            }
        }
        const auto hasReading = std::any_of(cells.cbegin() + first, cells.cbegin() + end,
                                            [](const Cell &cell) { return !cell.ruby.isEmpty(); });
        RubyRow row;
        const double baseY = hasReading ? style.rubyStep : 0.;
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
                {cell.ruby, x + (cell.width - cell.rubyWidth) / 2, 0, style.rubySize, Role::Ruby});
            x += cell.width;
            ++i;
        }
        if (truncated) {
            row.runs.append({QStringLiteral("…"), x, baseY, style.baseSize, Role::Original});
        }
        row.width = x + ellipsisWidth;
        row.height = baseY + style.baseStep;
        rows.append(std::move(row));
        first = end;
    }
    return rows;
}

Display::Mode Display::readMode(const QString &preference) {
    if (preference == "off") {
        return Mode::Off;
    }
    return preference == "furigana" ? Mode::Furigana : Mode::Romaji;
}

QString Display::modePreference(Mode mode) {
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
    if (std::all_of(matched.cbegin(), matched.cend(), [](const QString &text) { return text.isEmpty(); })) {
        return {};
    }
    return QJsonArray::fromStringList(matched);
}

Display::Display(Host *host) : m_host(host) {
    if (Available) {
        m_mode = readMode(host->preference(PreferenceKey));
        m_showTranslation = host->preference(TranslationPreferenceKey) != "off";
    }
}

Display::Mode Display::visibleMode() const {
    if (m_mode == Mode::Furigana && m_canFurigana) {
        return Mode::Furigana;
    }
    return m_mode != Mode::Off && !m_romaji.isEmpty() ? Mode::Romaji : Mode::Off;
}

QJsonArray Display::annotations() const {
    switch (visibleMode()) {
    case Mode::Off:
        return {};
    case Mode::Romaji:
        return m_romaji;
    case Mode::Furigana:
        return m_furigana;
    }
    return {};
}

QJsonArray Display::controls() const {
    QJsonArray result;
    const auto mode = visibleMode();
    if (m_canFurigana || !m_romaji.isEmpty()) {
        const bool furigana = mode == Mode::Furigana;
        QString label = furigana ? QStringLiteral("日语假名") : QStringLiteral("歌词注音");
        if (furigana && m_furiganaState == FuriganaState::Loading) {
            label = QStringLiteral("正在生成假名");
        } else if (furigana && m_furiganaState == FuriganaState::Failed) {
            label = QStringLiteral("暂时无法生成假名");
        }
        result.append(QJsonObject{{"glyph", furigana ? QStringLiteral("あ") : QStringLiteral("音")},
                                  {"label", label},
                                  {"action", "player:lyrics-pronunciation"},
                                  {"selected", mode != Mode::Off}});
    }
    if (m_hasTranslation) {
        result.append(QJsonObject{{"glyph", QStringLiteral("译")},
                                  {"label", QStringLiteral("歌词译文")},
                                  {"action", "player:lyrics-translation"},
                                  {"selected", m_showTranslation}});
    }
    return result;
}

void Display::cyclePronunciation() {
    if (m_romaji.isEmpty() && !m_canFurigana) {
        return;
    }
    switch (visibleMode()) {
    case Mode::Off:
        m_mode = m_romaji.isEmpty() ? Mode::Furigana : Mode::Romaji;
        break;
    case Mode::Romaji:
        m_mode = m_canFurigana ? Mode::Furigana : Mode::Off;
        break;
    case Mode::Furigana:
        m_mode = Mode::Off;
        break;
    }
    if (m_furiganaState == FuriganaState::Failed) {
        m_furiganaState = FuriganaState::Idle;
    }
    m_host->setPreference(PreferenceKey, modePreference(m_mode));
    emit changed();
}

void Display::toggleTranslation() {
    if (m_hasTranslation) {
        m_showTranslation = !m_showTranslation;
        m_host->setPreference(TranslationPreferenceKey, m_showTranslation ? "on" : "off");
        emit changed();
    }
}

void Display::sync(const QJsonObject &document) {
    if (!Available) {
        return;
    }
    if (m_document != document) {
        m_document = document;
        m_romaji = alignRomaji(document);
        m_furigana = {};
        m_furiganaState = FuriganaState::Idle;
        ++m_generation;

        bool hasKana = false;
        bool hasHan = false;
        m_hasTranslation = false;
        for (const auto &value : document["lines"].toArray()) {
            const auto line = value.toObject();
            m_hasTranslation = m_hasTranslation || !line["translation"].toString().trimmed().isEmpty();
            if (!hasKana || !hasHan) {
                const auto text = line["text"].toString();
                for (const auto ch : text) {
                    hasKana = hasKana || ch.script() == QChar::Script_Hiragana ||
                              ch.script() == QChar::Script_Katakana;
                    hasHan = hasHan || ch.script() == QChar::Script_Han;
                }
            }
        }
        m_canFurigana = hasKana && hasHan;
    }

    if (visibleMode() != Mode::Furigana || m_furiganaState != FuriganaState::Idle) {
        return;
    }
    const auto lines = document["lines"].toArray();
    QJsonArray input;
    for (qsizetype index = 0; index < lines.size(); ++index) {
        QJsonObject row{{"text", lines.at(index).toObject()["text"].toString()}};
        const auto romaji = m_romaji.at(index).toString();
        if (!romaji.isEmpty()) {
            row["romaji"] = romaji;
        }
        input.append(row);
    }
    m_furiganaState = FuriganaState::Loading;
    m_host->requestJson(
        "/local/furigana", {{"lines", input}},
        [owner = QPointer(this), generation = m_generation](QJsonObject reply, QString error) {
            if (!owner || generation != owner->m_generation) {
                return;
            }
            const auto body = reply["body"].toObject();
            if (error.isEmpty() && body["code"].toInt() == 200 && body["value"].isArray()) {
                owner->m_furigana = body["value"].toArray();
                owner->m_furiganaState = FuriganaState::Complete;
            } else {
                owner->m_furiganaState = FuriganaState::Failed;
            }
            emit owner->changed();
        });
}

Row layoutRow(Glyphs &glyphs, const QJsonObject &line, const QJsonValue &annotation, double width,
              bool compact, bool showTranslation, double fontScale) {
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
        const double fontSize = size * fontScale;
        for (const auto &wrapped : glyphs.wrap(value, width, fontSize, weight)) {
            row.runs.append({wrapped, 0, row.height, fontSize, role});
            row.height += step * scale * fontScale;
        }
    };
    const auto rubyRows = layoutRubyRows(
        text, annotation.toArray(), width,
        {style.baseSize * fontScale, style.baseStep * scale * fontScale, style.rubySize * fontScale,
         style.rubyStep * scale * fontScale, "bold"},
        [&glyphs](const QString &value, double size, const QString &weight) {
            return glyphs.width(value, size, weight);
        });
    if (rubyRows.isEmpty()) {
        append(text, style.baseSize, style.baseStep, Role::Original);
    } else {
        for (const auto &rubyRow : rubyRows) {
            for (auto run : rubyRow.runs) {
                run.y += row.height;
                row.runs.append(std::move(run));
            }
            row.height += rubyRow.height;
        }
    }
    append(annotation.toString(), style.romajiSize, style.romajiStep, Role::Romaji);
    if (showTranslation) {
        append(line["translation"].toString(), style.translationSize, style.translationStep,
               Role::Translation);
    }
    return row;
}
}
