#include "LyricPronunciation.h"
#include "Glyphs.h"
#include "Host.h"
#include "LyricsController.h"

#include <QJsonDocument>
#include <QPair>
#include <QPointer>
#include <QRegularExpression>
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

bool cantoneseLanguage(QString language) {
    language = language.trimmed().toLower().replace('_', '-');
    return language == "yue" || language.startsWith("yue-") || language == "zh-yue" ||
           language.startsWith("zh-yue-") || language == "cantonese" || language == QStringLiteral("粤语") ||
           language == QStringLiteral("粵語");
}

// 保留未定时歌词原本的行和字位，不为它编造时间轴。
QJsonArray plainLyricLines(QString text) {
    if (text.isEmpty() || text.size() > 250000) {
        return {};
    }
    text.replace("\r\n", "\n").replace(u'\r', u'\n');
    QJsonArray lines;
    for (const auto line : QStringView(text).tokenize(u'\n')) {
        if (lines.size() >= 5000 || line.size() > 2000) {
            return {};
        }
        lines.append(QJsonObject{{"text", line.toString()}});
    }
    return lines;
}

// 裸汉字和普通话数字拼音都不够明确。只对有多个带调音节且有粤语特征的来源开启。
bool looksLikeJyutping(const QJsonArray &readings, const QJsonArray &lines) {
    static const QRegularExpression numbered(
        QStringLiteral(
            R"((?<![a-z0-9])((?:(?:gw|kw|ng|[bpmfdtnlgkhwzcsj])?[aeiouy]{1,3}(?:ng|[mnptk])?|ng|m))([1-6])(?![a-z0-9]))"),
        QRegularExpression::CaseInsensitiveOption);
    static const QRegularExpression distinctive(
        QStringLiteral(R"((?:[ptk]$|^ng|^gw|^kw|aa|oe|eo|^[zcsjh]yu))"),
        QRegularExpression::CaseInsensitiveOption);
    int syllables = 0;
    bool evidence = false;
    for (qsizetype i = 0; i < readings.size(); ++i) {
        auto matches = numbered.globalMatch(readings.at(i).toString());
        while (matches.hasNext()) {
            const auto match = matches.next();
            ++syllables;
            // 「你 / nei5」与普通话拼音不同；单独一个数字 5 也可能是普通话的轻声。
            if (match.capturedView().compare(u"nei5", Qt::CaseInsensitive) == 0) {
                const auto text = lines.at(i).toObject()["text"].toString();
                evidence |= text.contains(u'你') || text.contains(u'妳');
            }
            evidence |=
                match.capturedView(2) == u"6" || distinctive.matchView(match.capturedView(1)).hasMatch();
            if (evidence && syllables >= 2) {
                return true;
            }
        }
    }
    return false;
}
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
    return preference == "furigana" ? Mode::Ruby : Mode::Line;
}

QString Display::modePreference(Mode mode) {
    switch (mode) {
    case Mode::Off:
        return "off";
    case Mode::Line:
        return "romaji";
    case Mode::Ruby:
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
        m_spelling = host->preference("cantoneseSpelling") == "jyutping" ? "jyutping" : "yale";
        m_cantoneseOverrides =
            QJsonDocument::fromJson(host->preference("cantonese-track-overrides").toUtf8()).object();
        connect(host, &Host::preferenceChanged, this, [this](const QString &key, const QString &value) {
            if (key == "cantoneseSpelling") {
                const auto spelling =
                    value == "jyutping" ? QStringLiteral("jyutping") : QStringLiteral("yale");
                if (m_spelling != spelling) {
                    m_spelling = spelling;
                    if (cantonese()) {
                        clearReadings();
                        emit changed();
                    }
                }
            }
        });
    }
}

bool Display::cantoneseOverride() const {
    return m_cantoneseOverrides.contains(m_trackKey);
}

bool Display::cantonese() const {
    return m_hasHan && (m_autoCantonese || cantoneseOverride());
}

QJsonArray Display::cantonesePlainLines() const {
    return cantonese() ? m_plainLines : QJsonArray{};
}

bool Display::canSetCantonese() const {
    return !m_trackKey.isEmpty() && m_hasHan && (cantoneseOverride() || (!m_autoCantonese && !m_canFurigana));
}

void Display::clearReadings() {
    m_ruby = {};
    m_cantoneseLines = {};
    m_readingState = ReadingState::Idle;
    ++m_generation;
}

void Display::toggleCantoneseOverride() {
    if (!canSetCantonese()) {
        return;
    }
    if (cantoneseOverride()) {
        m_cantoneseOverrides.remove(m_trackKey);
    } else {
        m_cantoneseOverrides.insert(m_trackKey, true);
        if (m_mode == Mode::Off) {
            m_mode = Mode::Line;
            m_host->setPreference(PreferenceKey, modePreference(m_mode));
        }
    }
    m_host->setPreference(
        "cantonese-track-overrides",
        QString::fromUtf8(QJsonDocument(m_cantoneseOverrides).toJson(QJsonDocument::Compact)));
    clearReadings();
    emit changed();
}

Display::Mode Display::visibleMode() const {
    if (cantonese()) {
        return m_mode;
    }
    if (m_mode == Mode::Ruby && m_canFurigana) {
        return Mode::Ruby;
    }
    return m_mode != Mode::Off && !m_romaji.isEmpty() ? Mode::Line : Mode::Off;
}

QJsonArray Display::annotations() const {
    switch (visibleMode()) {
    case Mode::Off:
        return {};
    case Mode::Line:
        return cantonese() && !m_cantoneseLines.isEmpty() ? m_cantoneseLines : m_romaji;
    case Mode::Ruby:
        return m_ruby;
    }
    return {};
}

QJsonArray Display::controls() const {
    QJsonArray result;
    const auto mode = visibleMode();
    if (cantonese() || m_canFurigana || !m_romaji.isEmpty()) {
        const bool furigana = !cantonese() && mode == Mode::Ruby;
        QString label = furigana ? QStringLiteral("日语假名") : QStringLiteral("歌词注音");
        if (cantonese()) {
            label = mode == Mode::Ruby ? QStringLiteral("字上粤语注音") : QStringLiteral("粤语注音");
            if (mode != Mode::Off && m_readingState == ReadingState::Loading) {
                label = QStringLiteral("正在生成粤语注音");
            } else if (mode != Mode::Off && m_readingState == ReadingState::Failed) {
                label = QStringLiteral("暂时无法生成粤语注音");
            }
        } else if (furigana && m_readingState == ReadingState::Loading) {
            label = QStringLiteral("正在生成假名");
        } else if (furigana && m_readingState == ReadingState::Failed) {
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
    if (m_romaji.isEmpty() && !m_canFurigana && !cantonese()) {
        return;
    }
    switch (visibleMode()) {
    case Mode::Off:
        m_mode = !cantonese() && m_romaji.isEmpty() ? Mode::Ruby : Mode::Line;
        break;
    case Mode::Line:
        m_mode = (m_canFurigana || cantonese()) ? Mode::Ruby : Mode::Off;
        break;
    case Mode::Ruby:
        m_mode = Mode::Off;
        break;
    }
    if (m_readingState == ReadingState::Failed) {
        m_readingState = ReadingState::Idle;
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

void Display::sync(const QJsonObject &document, const QJsonObject &track) {
    if (!Available) {
        return;
    }
    if (m_document != document || m_track != track) {
        m_document = document;
        m_track = track;
        m_trackKey = track["provider"].toString().isEmpty() || track["id"].toString().isEmpty()
                         ? QString()
                         : LyricsController::trackKey(track);
        m_romaji = alignRomaji(document);
        clearReadings();

        bool hasKana = false;
        bool hasHan = false;
        m_hasTranslation = false;
        const auto timed = document["lines"].toArray();
        m_plainLines = timed.isEmpty() ? plainLyricLines(document["plainText"].toString()) : QJsonArray{};
        for (const auto &value : (timed.isEmpty() ? m_plainLines : timed)) {
            const auto line = value.toObject();
            m_hasTranslation = m_hasTranslation || !line["translation"].toString().trimmed().isEmpty();
            if (!hasKana || !hasHan) {
                const auto text = line["text"].toString();
                for (const auto ch : text.toUcs4()) {
                    const auto script = QChar::script(ch);
                    hasKana = hasKana || script == QChar::Script_Hiragana || script == QChar::Script_Katakana;
                    hasHan = hasHan || script == QChar::Script_Han;
                }
            }
        }
        m_hasHan = hasHan;
        m_canFurigana = !timed.isEmpty() && hasKana && hasHan;
        const auto language = document["language"].toString(track["language"].toString());
        const auto scheme = document["romanization"].toObject()["scheme"].toString().toLower();
        m_autoCantonese = cantoneseLanguage(language) || scheme == "jyutping" ||
                          (scheme.isEmpty() && !hasKana && hasHan &&
                           (language.isEmpty() || language.startsWith("zh", Qt::CaseInsensitive)) &&
                           looksLikeJyutping(m_romaji, timed));
    }

    const auto mode = visibleMode();
    if (mode == Mode::Off || (mode != Mode::Ruby && !cantonese()) || m_readingState != ReadingState::Idle) {
        return;
    }
    const auto lines = m_plainLines.isEmpty() ? document["lines"].toArray() : m_plainLines;
    QJsonArray input;
    for (qsizetype index = 0; index < lines.size(); ++index) {
        QJsonObject row{{"text", lines.at(index).toObject()["text"].toString()}};
        const auto romaji = m_romaji.at(index).toString();
        if (!romaji.isEmpty()) {
            row["romaji"] = romaji;
        }
        input.append(row);
    }
    m_readingState = ReadingState::Loading;
    QJsonObject params{{"lines", input}};
    const bool isCantonese = cantonese();
    if (isCantonese) {
        params["spelling"] = m_spelling;
        params["sourceScheme"] = document["romanization"].toObject()["scheme"].toString().toLower();
    }
    m_host->requestJson(
        isCantonese ? "/local/cantonese" : "/local/furigana", params,
        [owner = QPointer(this), generation = m_generation, isCantonese](QJsonObject reply, QString error) {
            if (!owner || generation != owner->m_generation) {
                return;
            }
            const auto body = reply["body"].toObject();
            if (error.isEmpty() && body["code"].toInt() == 200 && body["value"].isArray() &&
                (!isCantonese || body["lineReadings"].isArray())) {
                owner->m_ruby = body["value"].toArray();
                owner->m_cantoneseLines = body["lineReadings"].toArray();
                owner->m_readingState = ReadingState::Complete;
            } else {
                owner->m_readingState = ReadingState::Failed;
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
    if (!line.contains("startMs") && text.trimmed().isEmpty()) {
        return row;
    }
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
    const auto rubyRows =
        layoutRubyRows(text, annotation.toArray(), width,
                       {style.baseSize * fontScale, style.baseStep * scale * fontScale,
                        style.rubySize * fontScale, style.rubyStep * scale * fontScale, "bold"},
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

void prefetchRows(Glyphs &glyphs, const QVector<Row> &rows, int first, int count) {
    if (rows.isEmpty() || count <= 0) {
        return;
    }
    const int begin = std::clamp(first, 0, int(rows.size()));
    const int end = std::min(int(rows.size()), begin + count);
    QVector<QPair<QString, QString>> items;
    for (int index = begin; index < end; ++index) {
        for (const auto &run : rows.at(index).runs) {
            if (run.text.isEmpty()) {
                continue;
            }
            items.append({run.text, (run.role == Role::Original || run.role == Role::Translation)
                                         ? QStringLiteral("bold")
                                         : QStringLiteral("regular")});
        }
    }
    glyphs.prefetch(items);
}
}
