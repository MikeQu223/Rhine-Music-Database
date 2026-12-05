#pragma once

#include <QJsonArray>
#include <QJsonObject>
#include <QObject>
#include <QString>
#include <QVector>
#include <functional>

class Glyphs;
class Host;

namespace LyricPronunciation {
#if defined(Q_OS_WIN) || defined(Q_OS_MACOS)
inline constexpr bool Available = true;
#else
inline constexpr bool Available = false;
#endif

inline constexpr auto PreferenceKey = "lyrics-pronunciation";
inline constexpr auto TranslationPreferenceKey = "lyrics-translation";

QJsonArray alignRomaji(const QJsonObject &document);

// 同一份显隐设置与注音结果供主歌词页和桌面歌词使用。
class Display final : public QObject {
    Q_OBJECT
  public:
    explicit Display(Host *host);
    void sync(const QJsonObject &document, const QJsonObject &track);
    void cyclePronunciation();
    void toggleTranslation();
    bool canSetCantonese() const;
    bool cantoneseOverride() const;
    void toggleCantoneseOverride();
    QJsonArray cantonesePlainLines() const;
    QJsonArray controls() const;
    QJsonArray annotations() const;
    bool showTranslation() const {
        return m_showTranslation;
    }

  signals:
    void changed();

  private:
    enum class Mode { Off, Line, Ruby };
    enum class ReadingState { Idle, Loading, Complete, Failed };
    Mode visibleMode() const;
    bool cantonese() const;
    void clearReadings();
    static Mode readMode(const QString &preference);
    static QString modePreference(Mode mode);
    Host *m_host;
    Mode m_mode = Mode::Off;
    bool m_showTranslation = true;
    bool m_hasTranslation = false;
    bool m_canFurigana = false;
    bool m_hasHan = false;
    bool m_autoCantonese = false;
    ReadingState m_readingState = ReadingState::Idle;
    quint64 m_generation = 0;
    QJsonObject m_document;
    QJsonObject m_track;
    QString m_trackKey;
    QString m_spelling;
    QJsonObject m_cantoneseOverrides;
    QJsonArray m_romaji;
    QJsonArray m_ruby;
    QJsonArray m_cantoneseLines;
    QJsonArray m_plainLines;
};

enum class Role { Original, Romaji, Ruby, Translation };
struct Run {
    QString text;
    double x = 0;
    double y = 0;
    double size = 0;
    Role role = Role::Original;
};
struct Row {
    QVector<Run> runs;
    double top = 0;
    double height = 0;
    double gap = 0;
};

struct RubyStyle {
    double baseSize;
    double baseStep;
    double rubySize;
    double rubyStep;
    QString baseWeight;
};

struct RubyRow {
    QVector<Run> runs;
    double width = 0;
    double height = 0;
};

using MeasureText = std::function<double(const QString &, double, const QString &)>;
QVector<RubyRow> layoutRubyRows(const QString &base, const QJsonArray &annotations, double width,
                                const RubyStyle &style, const MeasureText &measure, int maximumRows = -1);

Row layoutRow(Glyphs &glyphs, const QJsonObject &line, const QJsonValue &annotation, double width,
              bool compact, bool showTranslation = true, double fontScale = 1.);
/// 把从 first 开始的 count 行的文字交给 Glyphs 后台预排版，滚动到之前就准备好字形。
void prefetchRows(Glyphs &glyphs, const QVector<Row> &rows, int first, int count);
}
