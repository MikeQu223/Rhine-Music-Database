#pragma once

#include <QJsonArray>
#include <QJsonObject>
#include <QRegularExpression>
#include <QVersionNumber>

namespace PluginMarketRelease {
inline QVersionNumber version(const QString &value) {
    static const QRegularExpression pattern(QStringLiteral(
        R"(\Av?((?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*))\z)"));
    const auto parsed = QVersionNumber::fromString(pattern.match(value).captured(1));
    return parsed.segmentCount() == 3 ? parsed : QVersionNumber{};
}

inline QVersionNumber minimumClient(const QJsonObject &release, const QString &tag, bool isOfficialMarket) {
    static const QRegularExpression line(QStringLiteral(R"(^[ \t]*(?:Minimum )?Client version:[ \t]*(\S+)[ \t]*\r?$)"),
                                         QRegularExpression::MultilineOption | QRegularExpression::CaseInsensitiveOption);
    const auto declaration = line.match(release["body"].toString());
    if (declaration.hasMatch()) {
        return version(declaration.captured(1));
    }
    // 首次发布的说明没有版本字段，四个已发布包的清单均要求 >=1.3.25。
    if (isOfficialMarket && tag == "v1.0.0") {
        return QVersionNumber(1, 3, 25);
    }
    return {};
}

inline QString latestTag(const QJsonObject &release) {
    return release["tag_name"].toString(release["tag"].toString());
}

inline QJsonValue latestAssets(const QJsonObject &release) {
    const auto assets = release["assets"];
    return assets.isArray() ? assets : release["files"];
}

inline bool canUseLatest(const QJsonObject &release, const QVersionNumber &client, bool isOfficialMarket) {
    if (client.isNull()) {
        return true;
    }
    const auto minimum = minimumClient(release, latestTag(release), isOfficialMarket);
    return !minimum.isNull() && client >= minimum;
}

template <typename HasPackages>
QJsonObject newestCompatible(const QJsonArray &releases, const QVersionNumber &client,
                             const QVersionNumber &latest, bool isOfficialMarket, HasPackages hasPackages) {
    QJsonObject selected;
    QVersionNumber selectedVersion;
    for (const auto &entry : releases) {
        const auto release = entry.toObject();
        const auto tag = release["tag_name"].toString();
        const auto releaseVersion = version(tag);
        const auto minimum = minimumClient(release, tag, isOfficialMarket);
        if (release["draft"].toBool() || release["prerelease"].toBool() || !release["assets"].isArray() ||
            releaseVersion.isNull() || minimum.isNull() || client < minimum ||
            (!latest.isNull() && releaseVersion > latest) || releaseVersion <= selectedVersion ||
            !hasPackages(release)) {
            continue;
        }
        selected = release;
        selectedVersion = releaseVersion;
    }
    return selected;
}
}
