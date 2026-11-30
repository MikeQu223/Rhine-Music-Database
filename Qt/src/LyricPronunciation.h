#pragma once

#include <QJsonArray>
#include <QJsonObject>
#include <QString>
#include <QVector>

class Glyphs;

namespace LyricPronunciation {
#if defined(Q_OS_WIN) || defined(Q_OS_MACOS)
inline constexpr bool Available = true;
#else
inline constexpr bool Available = false;
#endif

inline constexpr auto PreferenceKey = "lyrics-pronunciation";
enum class Mode { Off, Romaji, Furigana };
Mode readMode(const QString &preference);
QString modePreference(Mode mode);
QString modeLabel(Mode mode);

QJsonArray alignRomaji(const QJsonObject &document);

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

Row layoutRow(Glyphs &glyphs, const QJsonObject &line, const QJsonValue &annotation, double width,
              bool compact);
}
