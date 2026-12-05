#include "NativeHud.h"
#if RHINE_SENTRY
#include "SentryTelemetry.h"
#endif
#include "CollectionDetailCard.h"
#include "GlassPlayerBar.h"
#include "MusicData.h"
#include "PlatformFeatures.h"
#include "PlayerBar.h"
#include "ProviderRegistry.h"
#include <QDebug>
#include <QColor>
#include <QImage>
#include <QJsonDocument>
#include <QUrl>
#include "MusicDiscover.h"
#include "DiscoverArtwork.h"
#include <QtGlobal>
#include <algorithm>
#include <cmath>
#include <iterator>

namespace {
QJsonArray colorArray(const QColor &color) {
    return {color.redF(), color.greenF(), color.blueF(), color.alphaF()};
}

double relativeLuminance(const QColor &color) {
    const auto channel = [](double value) {
        return value <= .03928 ? value / 12.92 : std::pow((value + .055) / 1.055, 2.4);
    };
    return .2126 * channel(color.redF()) + .7152 * channel(color.greenF()) + .0722 * channel(color.blueF());
}

double contrastRatio(const QColor &left, const QColor &right) {
    const double first = relativeLuminance(left);
    const double second = relativeLuminance(right);
    return (std::max(first, second) + .05) / (std::min(first, second) + .05);
}

QColor blendColor(const QColor &first, const QColor &second, double amount) {
    const double t = std::clamp(amount, 0., 1.);
    return QColor::fromRgbF(first.redF() * (1. - t) + second.redF() * t,
                            first.greenF() * (1. - t) + second.greenF() * t,
                            first.blueF() * (1. - t) + second.blueF() * t);
}

QColor readablePrimary(const QColor &background) {
    const QColor dark(13, 20, 15);
    const QColor light(244, 245, 235);
    return contrastRatio(dark, background) >= contrastRatio(light, background) ? dark : light;
}

QJsonObject semanticColors(const QColor &background) {
    const auto primary = readablePrimary(background);
    auto muted = blendColor(primary, background, .28);
    if (contrastRatio(muted, background) < 3.) {
        muted = blendColor(primary, background, .12);
    }
    auto line = blendColor(primary, background, .38);
    if (contrastRatio(line, background) < 3.) {
        line = blendColor(primary, background, .22);
        if (contrastRatio(line, background) < 3.) {
            line = primary;
        }
    }
    const QColor darkGold(154, 108, 22);
    const QColor lightGold(238, 191, 83);
    const auto amber =
        contrastRatio(darkGold, background) >= contrastRatio(lightGold, background) ? darkGold : lightGold;
    return {{"ink", colorArray(primary)},
            {"muted", colorArray(muted)},
            {"line", colorArray(line)},
            {"amber", colorArray(amber)}};
}

QColor averageBand(const QImage &image, double start, double end) {
    if (image.isNull()) {
        return {};
    }
    auto source = image;
    if (source.width() != source.height()) {
        const int side = std::min(source.width(), source.height());
        source = source.copy((source.width() - side) / 2, (source.height() - side) / 2, side, side);
    }
    source = source.scaled(32, 32, Qt::IgnoreAspectRatio, Qt::SmoothTransformation)
                 .convertToFormat(QImage::Format_RGB32);
    const int first = std::clamp(int(std::floor(start * source.height())), 0, source.height() - 1);
    const int last = std::clamp(int(std::ceil(end * source.height())), first + 1, source.height());
    double red = 0;
    double green = 0;
    double blue = 0;
    double total = 0;
    for (int y = first; y < last; ++y) {
        for (int x = 0; x < source.width(); ++x) {
            const auto color = source.pixelColor(x, y);
            const double weight = .15 + 1.85 * color.saturationF();
            red += color.redF() * weight;
            green += color.greenF() * weight;
            blue += color.blueF() * weight;
            total += weight;
        }
    }
    if (total <= 0) {
        return QColor(128, 128, 128);
    }
    return QColor::fromRgbF(red / total, green / total, blue / total);
}

QJsonObject adaptiveColorGroups(const QImage &image) {
    if (image.isNull()) {
        return {};
    }
    return {{"top", semanticColors(averageBand(image, 0., .28))},
            {"lyrics", semanticColors(averageBand(image, .24, .74))},
            {"controls", semanticColors(averageBand(image, .62, 1.))}};
}

QJsonArray blendColorArrays(const QJsonArray &first, const QJsonArray &second, double amount) {
    if (first.size() < 3 || second.size() < 3) {
        return amount < .5 ? first : second;
    }
    QJsonArray result;
    for (int index = 0; index < 4; ++index) {
        const double left = first.at(index).toDouble(1.);
        const double right = second.at(index).toDouble(left);
        result.append(left + (right - left) * amount);
    }
    return result;
}

QJsonObject blendColorGroups(const QJsonObject &first, const QJsonObject &second, double amount) {
    if (first.isEmpty() || second.isEmpty()) {
        return amount < .5 ? first : second;
    }
    QJsonObject result;
    for (const auto &group : {"top", "lyrics", "controls"}) {
        const auto left = first.value(QLatin1String(group)).toObject();
        const auto right = second.value(QLatin1String(group)).toObject();
        QJsonObject colors;
        for (const auto &key : {"ink", "muted", "line", "amber"}) {
            colors.insert(QLatin1String(key),
                          blendColorArrays(left.value(QLatin1String(key)).toArray(),
                                           right.value(QLatin1String(key)).toArray(), amount));
        }
        result.insert(QLatin1String(group), colors);
    }
    return result;
}
}

QJsonArray NativeHud::ink() const {
    if (dark) {
        return {0.92, 0.92, 0.92, 1, "calibratedWhite"};
    }
    return {0.08, 0.085, 0.075, 1, "calibratedRGB"};
}

QColor NativeHud::glassInsetColor() const {
    if (m_glassBackend == GlassBackend::None) {
        return {};
    }
    const auto background = frame["background"].toArray();
    const auto srgb = [](double linear) {
        linear = std::clamp(linear, 0., 1.);
        return linear <= .0031308 ? 12.92 * linear : 1.055 * std::pow(linear, 1. / 2.4) - .055;
    };
    // 3D 场景使用线性色，HUD 和 QML 使用 sRGB。以场景底色衍生同一套内嵌控件底色。
    const QColor base = background.size() >= 3
                            ? QColor::fromRgbF(srgb(background[0].toDouble()), srgb(background[1].toDouble()),
                                              srgb(background[2].toDouble()))
                            : QColor(dark ? Qt::black : Qt::white);
    const auto peak = std::max({base.redF(), base.greenF(), base.blueF()});
    const auto stable = dark && peak > .19 ? blendColor(Qt::black, base, .19 / peak) : base;
    return blendColor(stable, QColor(dark ? Qt::white : Qt::black), .12);
}

QJsonArray NativeHud::glassInsetFill() const {
    const auto color = glassInsetColor();
    return color.isValid() ? colorArray(color) : QJsonArray{};
}
void NativeHud::op(QJsonArray command) {
    if (!m_contentSink) {
        commands.append(command);
    }
}
void NativeHud::movePageToGlass(const QRectF &bounds, QJsonArray underlay) {
    glassPageSurface = {bounds, 0, std::move(commands)};
    commands.swap(underlay);
}

void NativeHud::paintFrostedPanel(const QRectF &bounds, double radius, double opacity) {
    const QColor neutral(dark ? Qt::black : Qt::white);
    auto tint = blendColor(neutral, glassInsetColor(), dark ? .8 : .55);
    tint.setAlphaF(opacity);
    op({"frosted-panel", colorArray(tint), bounds.x(), bounds.y(), bounds.width(), bounds.height(), radius});
}

void NativeHud::paintFrostedPage(const QRectF &bounds) {
    paintFrostedPanel(bounds, 0., .88);
    m_frostedPagePainted = true;
}
void NativeHud::save() {
    op({"save"});
}
void NativeHud::restore() {
    op({"restore"});
}
void NativeHud::alpha(double value) {
    op({"alpha", value});
}
void NativeHud::translate(double x, double y) {
    op({"translate", x, y});
}
void NativeHud::scale(double x, double y) {
    op({"scale", x, y});
}
void NativeHud::clip(double x, double y, double width, double height) {
    op({"clip", x, y, width, height});
}
void NativeHud::fill(double x, double y, double width, double height, QJsonArray color) {
    op({"fill", color.isEmpty() ? ink() : color, x, y, width, height});
}
void NativeHud::text(QString value, double x, double y, double size, QString weight, double tracking,
                     QJsonArray color) {
    if (m_contentSink) {
        m_contentSink->text(value);
        return;
    }
    const auto scale = textScale();
    op({"text", value, x, y, size * scale, weight, tracking * scale, color.isEmpty() ? ink() : color});
}
void NativeHud::blurText(QString value, double x, double y, double size, QString weight, double tracking,
                         QJsonArray color, double radius) {
    if (m_contentSink) {
        m_contentSink->text(value);
        return;
    }
    const auto scale = textScale();
    op({"blur-text", value, x, y, size * scale, weight, tracking * scale, color.isEmpty() ? ink() : color,
        radius});
}
void NativeHud::aligned(QString value, double x, double y, double size, QString weight, double tracking) {
    if (m_contentSink) {
        m_contentSink->text(value);
        return;
    }
    text(value, x - m_glyphs->inset(value, size, weight), y, size, weight, tracking);
}

QString NativeHud::fit(QString value, double size, double width, QString weight) {
    if (m_contentSink) {
        return value;
    }
    // 别用 JSON 序列化当缓存 key：滑动时每个滚动标题每帧都要过一次 fit()，
    // 序列化 + UTF-8 往返比查 m_fitCache 本身还贵。定界符拼接逐项等价。
    const auto key = QString::number(size, 'g', 17) + QChar(0x1f) + QString::number(width, 'g', 17) +
                     QChar(0x1f) + weight + QChar(0x1f) + value;
    if (const auto cached = m_fitCache.object(key)) {
        return *cached;
    }
    auto length = value.size();
    if (m_glyphs->width(value, size, weight) > width) {
        qsizetype low = 1;
        auto high = length;
        while (low < high) {
            const auto middle = (low + high + 1) / 2;
            if (m_glyphs->width(value.left(middle), size, weight) <= width) {
                low = middle;
            } else {
                high = middle - 1;
            }
        }
        length = low;
    }
    auto result = value;
    if (length != value.size()) {
        auto prefix = value.left(std::max(qsizetype(0), length - 1));
        const auto boundary = prefix.lastIndexOf(' ');
        if (boundary > 0) {
            prefix = prefix.left(boundary).trimmed();
        }
        result = prefix + "…";
    }
    m_fitCache.insert(key, new QString(result));
    return result;
}
void NativeHud::limited(QString value, double x, double y, double size, double width, QString weight) {
    text(fit(value, size, width, weight), x, y, size, weight);
}
void NativeHud::centeredText(QString value, double x, double cy, double size, QString weight,
                             bool horizontal) {
    if (m_contentSink) {
        m_contentSink->text(value);
        return;
    }
    const auto bounds = m_glyphs->bounds(value, size, weight);
    text(value, x - bounds["x"].toDouble() - (horizontal ? bounds["width"].toDouble() / 2 : 0),
         cy - bounds["y"].toDouble() - bounds["height"].toDouble() / 2, size, weight);
}
void NativeHud::rollingText(QString key, QString value, double x, double y, double size, QString weight,
                            double tracking, bool numeric) {
    const auto scale = textScale();
    const auto result = m_rolling[key].render(
        value, x, y, size * scale, weight, tracking * scale, lastTime, !reduced && frame["mode"] == "archive",
        numeric, ink(), [this](const QString &text, double size, const QString &weight, double tracking) {
            return m_glyphs->widthAtSize(text, size, weight, tracking);
        });
    for (const auto &command : result) {
        commands.append(command);
    }
}
void NativeHud::roll(QString key, QString value, double x, double y, double size, double width,
                     QString weight, bool numeric) {
    const auto shown = fit(value, size, width, weight);
    rollingText(key, shown, x - m_glyphs->inset(shown, size, weight), y, size, weight, 0, numeric);
}
void NativeHud::hit(double x, double y, double width, double height, QString action, QString label) {
    if (m_contentSink) {
        m_contentSink->action(label.isNull() ? action : label, action);
        return;
    }
    hits.append(QJsonObject{{"x", x},
                            {"y", y},
                            {"width", width},
                            {"height", height},
                            {"action", action},
                            {"label", label.isNull() ? action : label}});
}
void NativeHud::button(QString label, double x, double y, double width, double height, QString action,
                       double size, QString weight) {
    if (m_contentSink) {
        m_contentSink->action(label, action);
        return;
    }
    hit(x, y, width, height, action, label);
    const auto inset = m_modalControls ? std::min(10.0, width / 8) : 0;
    if (m_modalControls) {
        fill(x, y, width, height,
             dark ? QJsonArray{0.55, 0.59, 0.46, 0.13} : QJsonArray{0.44, 0.49, 0.36, 0.1});
    }
    const auto scale = textScale();
    if (scale > 1) {
        size = std::min(size, std::max(1., height - 10) / scale);
    }
    if (m_modalControls || scale > 1) {
        label = fit(label, size, width - inset * 2, scale > 1 ? weight : QStringLiteral("regular"));
    }
    text(label, x + inset, y + (height - size * scale) / 2 - 4, size, weight);
}

/** 插件面板按钮：主操作用实底，其余用细线轮廓，避免整页灰色实底。 */
void NativeHud::pluginButton(const QString &label, double x, double y, double width, double height,
                             const QString &action, double size, bool primary, QJsonArray color) {
    if (m_contentSink) {
        m_contentSink->action(label, action);
        return;
    }
    hit(x, y, width, height, action, label);
    if (primary) {
        fill(x, y, width, height, dark ? QJsonArray{0.88, 0.89, 0.84, 1} : ink());
    } else {
        auto tint = ink();
        tint[3] = dark ? 0.1 : 0.05;
        fill(x, y, width, height, tint);
        auto line = ink();
        line[3] = dark ? 0.45 : 0.3;
        fill(x, y, width, 1, line);
        fill(x, y + height - 1, width, 1, line);
        fill(x, y, 1, height, line);
        fill(x + width - 1, y, 1, height, line);
    }
    if (color.isEmpty()) {
        color =
            primary ? (dark ? QJsonArray{0.08, 0.085, 0.075, 1} : QJsonArray{0.96, 0.95, 0.91, 1}) : ink();
    }
    const auto scale = textScale();
    if (scale > 1) {
        size = std::min(size, std::max(1., height - 10) / scale);
    }
    text(fit(label, size, width - 16, "demibold"), x + 8, y + (height - size * scale) / 2 - 4, size,
         "demibold", 0, color);
}
void NativeHud::control(QString label, double x, double y, double width, QString action, bool outlined) {
    if (m_contentSink) {
        m_contentSink->action(label, action);
        return;
    }
    const QRectF bounds(x - 10, y, width + 20, 54);
    hit(bounds.x(), bounds.y(), bounds.width(), bounds.height(), action, label);
    if (outlined) {
        auto border = ink();
        border[3] = 0.55;
        fill(bounds.left(), bounds.top(), bounds.width(), 1, border);
        fill(bounds.left(), bounds.bottom() - 1, bounds.width(), 1, border);
        fill(bounds.left(), bounds.top() + 1, 1, bounds.height() - 2, border);
        fill(bounds.right() - 1, bounds.top() + 1, 1, bounds.height() - 2, border);
    }
    constexpr double baseSize = 20.;
    const auto scale = textScale();
    auto size = baseSize;
    if (scale > 1) {
        const auto available = std::max(1., width - 6);
        const auto measured = m_glyphs->width(label, baseSize, "demibold");
        size = std::clamp(baseSize * available / std::max(1., measured), baseSize / scale, baseSize);
        if (m_glyphs->width(label, size, "demibold") > width) {
            label = fit(label, size, width, "demibold");
        }
    }
    aligned(label, x, y + 14 - (size * scale - baseSize) / 2, size, "demibold");
}
void NativeHud::rule(double x, double y, double width, double opacity) {
    auto color = ink();
    color[3] = opacity;
    fill(x, y, width, 1, color);
}
void NativeHud::image(QString key, double x, double y, double width, double height) {
    if (m_contentSink) {
        m_contentSink->image(key);
        return;
    }
    if (!key.isEmpty()) {
        op({"image", key, x, y, width, height});
    }
}
void NativeHud::art(QString key, double x, double y, double size, int count, double tracking,
                    QJsonArray color) {
    op({"art", key, x, y, size, count, tracking, color.isEmpty() ? ink() : color});
}

QRectF NativeHud::modalBounds(double width) const {
    if (desktopSettingsOpen()) {
        const double pageWidth = std::min(1460., width - 48);
        return {(width - pageWidth) / 2, 122, pageWidth, 836};
    }
    if (modal == "detail-sort") {
        const auto layout = containerLayout(width);
        return {layout.x + 195, 391, 240, 16. + 42. * MusicData::trackSortFields().size()};
    }
    if (modal == "lyrics-source") {
        // 来源菜单
        return {width * 0.56 + 156, 674, 232, 232};
    }
    if (modal == "lyrics-offset") {
        if (m_music->player.lyrics.document()["lines"].toArray().isEmpty() &&
            m_lyricDisplay.canSetCantonese()) {
            return {width * 0.56, 794, 320, 112};
        }
        const double extra = m_lyricDisplay.canSetCantonese() ? 52. : 0.;
        return {width * 0.56, 690 - extra, 320, 216 + extra};
    }
    double modalWidth = std::min(1260.0, width - 100);
    if (modal == "search") {
        modalWidth = std::min(width - 100, std::max(760.0, std::min(1000.0, width * 0.5 - 59)));
    }
    const auto left = modal == "search" ? width - modalWidth - 59 : (width - modalWidth) / 2;
    return {left, 122, modalWidth, 836};
}
NativeHud::Layout NativeHud::containerLayout(double width) const {
    Layout layout;
    layout.sidebar = std::clamp(width * 0.23 - 40, 250.0, 340.0);
    layout.x = layout.left + layout.sidebar + 36;
    layout.width = width - layout.x - 40;
    return layout;
}
QRectF NativeHud::detailBounds(double width) const {
    if (m_music->current.value("kind") == "song") {
        const auto left = width * 0.56 - 24;
        return {left, 260, width - left - 35, 696};
    }
    const auto layout = containerLayout(width);
    return {layout.left, layout.top, width - layout.left * 2, layout.bottom - layout.top};
}
QJsonObject NativeHud::state() const {
    return desktopSettingsOpen() ? sourceState() : m_responsive.state(sourceState());
}

QJsonObject NativeHud::sourceState() const {
    const auto bounds = modalBounds(width);
    const auto rect = [](const std::optional<QRectF> &value) -> QJsonValue {
        if (!value) {
            return QJsonValue::Null;
        }
        return QJsonObject{
            {"x", value->x()}, {"y", value->y()}, {"width", value->width()}, {"height", value->height()}};
    };
    auto inputX = bounds.x() + 53;
    auto inputY = bounds.y() + 180;
    auto inputWidth = bounds.width() - 106 - libraryToolbarActionWidth();
    auto inputHeight = 54.0;
    if (playlistSearchActive && frame["mode"] == "detail" && m_music->current["kind"] == "playlist") {
        const auto layout = containerLayout(width);
        const auto search = CollectionDetailCard::searchBounds(layout.x, layout.width);
        inputX = search.x();
        inputY = search.y();
        inputWidth = std::max(0., search.width() - 40);
        inputHeight = search.height();
    }
    const auto &player = m_music->player;
    const bool playbackActive = !player.current.isEmpty() && player.state["playing"].toBool() &&
                                !player.state["buffering"].toBool() && !player.loading && !player.failed;
    const bool likedArchive = isLikedArchive();
    QString archiveKind;
    QString archiveKey;
    QString archiveSort;
    if (m_music->directory) {
        archiveKind = m_music->directory->item["kind"].toString();
        archiveKey = m_music->directory->item["key"].toString(m_music->directory->item["id"].toString());
        archiveSort = m_music->directory->sortField;
        if (archiveSort == "none" && m_music->directory->sortDescending) {
            archiveSort = "reverse";
        }
    } else if (likedArchive) {
        archiveKind = QStringLiteral("playlist");
        archiveSort = m_likedArchiveSort;
    } else {
        archiveSort = detailSort;
    }
    const auto visibleQuery = isPlaylistSearchScoped() ? m_playlistSearchQuery : query;
    const auto inset = glassInsetColor();
    return {
        {"lyricsMode", lyricsMode},
        {"playerModeProgress", m_playerModeMotion.opacity},
        {"lyricsColors", m_lyricsColors},
        {"lyricsControlsVisible", lyricsControlsVisible},
        {"canSetCantonese", m_lyricDisplay.canSetCantonese()},
        {"cantoneseOverride", m_lyricDisplay.cantoneseOverride()},
        {"lyricsControlsOpacity", m_lyricsControlsMotion.opacity},
        {"lyricsBlur", !lyricsMode || m_host->preference("lyrics-blur") != "off"},
        {"lyricsFontScale", lyricsMode ? lyricsFontScale() : 1.},
        {"lyricsControlsOffset", m_lyricsControlsMotion.offset},
        {"playbackActive", playbackActive},
        {"commentsMode", commentsMode},
        {"commentsAvailable", m_music->commentsAvailable()},
        {"archiveName", m_music->libraryName()},
        {"archiveIndex", m_music->libraryIndex()},
        {"archiveTotal", m_music->libraryTotal()},
        {"archiveKind", archiveKind},
        {"archiveKey", archiveKey},
        {"archiveSort", archiveSort},
        {"archiveSortDescending", m_music->directory && m_music->directory->sortDescending},
        {"inputX", inputX},
        {"inputY", inputY},
        {"inputWidth", inputWidth},
        {"inputHeight", inputHeight},
        // QML 手势层与原生结果视口共用同一组舞台坐标。
        {"resultListHasRows", modal == "saved" ? savedRowCount > 0 : modal == "search" && searchRowCount > 0},
        {"searchListX", bounds.x() + 53},
        {"searchListY", bounds.y() + ResultListTop},
        {"searchListWidth", bounds.width() - 106},
        {"searchListHeight", ResultListBottom - ResultListTop},
        {"playerBounds", rect(playerBounds)},
        {"glassPlayer", m_glassPlayerActive},
        {"glassPage", m_frostedPagePainted || !glassPageSurface.bounds.isEmpty()},
        {"nativeGlassPage", !glassPageSurface.bounds.isEmpty()},
        {"glassInsetColor", inset.isValid() ? inset.name() : QString()},
        {"seek", rect(playerSeekRect)},
        {"volume", rect(playerVolumeRect)},
        {"loginMethod", m_music->loginMethod},
        {"loginBusy", m_music->accountLoading},
        {"smsRetrySeconds", m_music->smsRetrySeconds()},
        {"localMusic", m_music->isLocal()},
        {"formKind", formKind},
        {"formPID", formPID},
        {"modal", modal},
        {"query", visibleQuery},
        {"closing", closing},
        {"modalOpacity", motion.opacity},
        {"modalOffset", modalOffset()},
        {"dark", dark},
        {"interfaceScale", m_interfaceScale},
        {"textScale", textScale()},
        {"reduced", reduced},
        {"settingsSearchRect",
         desktopSettingsOpen() ? rect(desktopSettingsSearchRect()) : QJsonValue(QJsonValue::Null)},
        {"settingsSearchText", m_settingsSearch},
        {"settingsSearchFocus",
         categorizedSettingsOpen() && !closing && m_settingsFocus == "settings:search"},
        {"archiveMaskStrength", archiveMaskStrength},
        {"trackListMode", trackListMode},
        {"archiveTrackList", trackListMode && m_music->desktopArchiveViewing() && supportsTrackList()},
        {"detailSort", detailSort},
        {"detailQuery", detailQuery},
        {"searchStatus", m_music->sourceMessage(0)},
        {"searchLoading", m_music->searchLoading},
        {"playlistSearchActive", playlistSearchActive},
        {"playlistSearchScoped", isPlaylistSearchScoped()},
        {"playlistSearchTitle", m_playlistSearchScope ? m_playlistSearchScope->title : QString()},
        {"playlistSearchStatus", m_playlistSearchStatus},
        {"playlistSearchLoading", m_playlistSearchLoading},
        {"playlistSearchComplete", m_playlistSearchComplete},
        {"playlistSearchLoaded", m_playlistSearchLoaded},
        {"playlistSearchTotal", m_playlistSearchTotal},
        {"playlistSearchResultCount", m_playlistSearchOrder.size()},
        {"sortLoading", m_sortRequest.has_value() || m_likedSortLoading},
        {"mode", frame["mode"]},
        {"viewer", frame["viewer"]},
        {"status", m_music->status}};
}

/** 根据当前封面分区域生成前景语义色；封面切换时平滑过渡，避免控件闪烁。 */
void NativeHud::updateLyricsColors(double time) {
    QString coverKey = m_music->coverImage;
    if (coverKey.isEmpty()) {
        coverKey = m_music->player.coverImage;
    }
    if (!coverKey.isEmpty() && coverKey != m_lyricsColorCoverKey) {
        const QImage image = m_host->image(coverKey);
        const auto target = adaptiveColorGroups(image);
        if (!target.isEmpty()) {
            m_lyricsColorCoverKey = coverKey;
            m_lyricsColorFrom = m_lyricsColors;
            m_lyricsColorTarget = target;
            if (m_lyricsColors.isEmpty() || reduced) {
                m_lyricsColors = target;
                m_lyricsColorStart = -1;
            } else {
                m_lyricsColorStart = time;
            }
        }
    }
    if (m_lyricsColorStart >= 0) {
        if (reduced) {
            m_lyricsColors = m_lyricsColorTarget;
            m_lyricsColorStart = -1;
            return;
        }
        const double progress = std::clamp((time - m_lyricsColorStart) / .34, 0., 1.);
        const double eased = progress * progress * (3. - 2. * progress);
        m_lyricsColors = blendColorGroups(m_lyricsColorFrom, m_lyricsColorTarget, eased);
        if (progress >= 1.) {
            m_lyricsColors = m_lyricsColorTarget;
            m_lyricsColorStart = -1;
        }
    }
}

NativeHud::LandscapePage NativeHud::landscapePage() const {
    if (m_responsive.compact() || !modal.isEmpty() || frame["mode"] == "boot") {
        return LandscapePage::None;
    }
    if (frame["viewer"].toBool()) {
        return LandscapePage::Viewer;
    }
    if (lyricsMode && !m_music->player.current.isEmpty()) {
        return LandscapePage::Lyrics;
    }
    if (frame["mode"] == "detail" && !m_music->current.isEmpty()) {
        if (m_music->current["kind"] != "song") {
            return LandscapePage::Collection;
        }
        if (commentsMode && m_music->commentsAvailable() &&
            CommentsController::trackKey(m_music->current) == commentsTrackKey) {
            return LandscapePage::Comments;
        }
        return LandscapePage::Song;
    }
    if (trackListMode && m_music->current["kind"] == "song") {
        return LandscapePage::TrackList;
    }
    return LandscapePage::Archive;
}

void NativeHud::prepareLandscapePage(LandscapePage page, double time) {
    using Page = LandscapePage;
    const auto isArchive = [](Page value) { return value == Page::Archive || value == Page::TrackList; };
    const auto isSong = [](Page value) { return value == Page::Song || value == Page::Comments; };
    const auto previous = m_landscapePage;
    const auto collectionKey = page == Page::Collection ? m_music->current["key"].toString() : QString{};
    const bool pageChanged = page != previous.page || collectionKey != previous.collectionKey;
    // 评论页与歌曲详情共用同一层，切换时保持原详情页稳定，不做整页交叉淡入淡出。
    const bool commentsToggle =
        (previous.page == Page::Song && page == Page::Comments) ||
        (previous.page == Page::Comments && page == Page::Song);
    if (reduced || commentsToggle || page == Page::None || previous.page == Page::None ||
        (isArchive(previous.page) && isSong(page))) {
        m_landscapeFadeStart = -1.;
        m_landscapeReturningDisc = false;
    } else if (pageChanged) {
        // 只在换页时保留上一帧的共享命令数组，归位过程中复用其中的页面范围。
        m_outgoingLandscapePage = previous;
        m_outgoingLandscapeCommands = commands;
        m_outgoingLandscapeGlass = m_landscapePageGlass;
        m_landscapeReturningDisc = isSong(previous.page) && isArchive(page);
        m_landscapeFadeStart = m_landscapeReturningDisc ? -1. : time;
    }
    if (m_landscapeFadeStart >= 0. && time - m_landscapeFadeStart >= LandscapeFadeDuration) {
        m_landscapeFadeStart = -1.;
    }
    const auto discOpacity = (isSong(page) || m_landscapeReturningDisc)
                                 ? frame.value("songDetailOpacity").toDouble(frame["detail"].toDouble())
                                 : 1.;
    if ((m_landscapeReturningDisc && discOpacity <= 0.) ||
        (!m_landscapeReturningDisc && m_landscapeFadeStart < 0.)) {
        m_outgoingLandscapePage = {};
        m_outgoingLandscapeCommands = {};
        m_outgoingLandscapeGlass = {};
        m_landscapeReturningDisc = false;
    }
    m_landscapePage = {page, collectionKey};
    if (!reduced && isSong(page)) {
        m_landscapePage.opacity = discOpacity;
    } else if (m_landscapeReturningDisc) {
        m_landscapePage.opacity = 1. - discOpacity;
    }
    m_landscapePageGlass = {};
}

void NativeHud::drawLandscapePage(double width) {
    const auto &outgoing = m_outgoingLandscapePage;
    const bool timed = m_landscapeFadeStart >= 0.;
    const double t = timed ? std::clamp((lastTime - m_landscapeFadeStart) / LandscapeFadeDuration, 0., 1.) : 1.;
    const double progress = t * t * (3. - 2. * t);
    const double outgoingOpacity = m_landscapeReturningDisc
                                       ? std::min(outgoing.opacity, 1. - m_landscapePage.opacity)
                                       : outgoing.opacity * (1. - progress);
    if (outgoingOpacity > 0. && outgoing.first < outgoing.end) {
        save();
        alpha(outgoingOpacity);
        for (auto index = outgoing.first; index < outgoing.end; ++index) {
            commands.append(m_outgoingLandscapeCommands.at(index));
        }
        restore();
    }

    auto &page = m_landscapePage;
    page.opacity *= progress;
    const bool fading = page.opacity != 1.;
    if (fading) {
        save();
        alpha(page.opacity);
    }
    page.first = commands.size();
    if (frame["viewer"].toBool()) {
        viewer(width);
    } else if (frame["mode"] == "detail" || (lyricsMode && !m_music->player.current.isEmpty())) {
        detail(width, 1.);
    } else {
        archive(width);
    }
    page.end = commands.size();
    if (fading) {
        restore();
    }

    if (!glassPageSurface.bounds.isEmpty()) {
        glassPageSurface.opacity = page.opacity;
        m_landscapePageGlass = glassPageSurface;
        if (timed && !m_outgoingLandscapeGlass.bounds.isEmpty()) {
            // 原生玻璃容器在两张页面间交接，透明度变化直接在合成时应用。
            if (progress < .5) {
                glassPageSurface = m_outgoingLandscapeGlass;
                glassPageSurface.opacity = outgoing.opacity * (1. - 2. * progress);
            } else {
                glassPageSurface.opacity = page.opacity * (2. * progress - 1.) / progress;
            }
        }
    } else if (outgoingOpacity > 0. && m_glassBackend == GlassBackend::Apple &&
               !m_outgoingLandscapeGlass.bounds.isEmpty()) {
        glassPageSurface = m_outgoingLandscapeGlass;
        glassPageSurface.opacity = outgoingOpacity;
    }
}

/** 每帧清空绘制与命中数组，再按原顺序生成；文字动画由原生曲线维护。 */
void NativeHud::draw(QJsonObject next, double stageWidth, double time, double windowWidth) {
    if (stageWidth != m_settingsStageWidth) {
        stopSettingsFlick();
        stopCompactFlick();
    }
    const bool settingsLayoutChanged = modal == "settings" && m_responsive.compact() != (stageWidth < 1080.);
    if (settingsLayoutChanged) {
        rememberSettingsPage();
        setExpandedPreference({});
    }
    m_settingsStageWidth = stageWidth;
    // 探针（RHINE_HUD_PROBE=1）：HUD 的舞台宽度必须等于"离屏层实际宽度 / (高度/1080)"，
    // 否则所有按 width 相对定位的内容（导航、列表、弹窗右列）都会被画到层外。
    // 只在宽度变化时输出一次，避免刷屏。
    if (qEnvironmentVariableIntValue("RHINE_HUD_PROBE") == 1) {
        static double lastProbeWidth = -1;
        if (stageWidth != lastProbeWidth) {
            lastProbeWidth = stageWidth;
            qWarning().noquote() << "HUD 探针: 舞台宽度" << stageWidth << "模式" << next["mode"].toString();
        }
    }
    m_responsive.resize(stageWidth, windowWidth);
    if (settingsLayoutChanged) {
        settingsScroll = m_settingsSearch.trimmed().isEmpty() ? settingsOffsets().value(m_settingsCategory) : 0.;
    }
    const bool compactLayout = m_responsive.compact();
    const auto appliedScale = compactLayout || next["mode"] == "boot" ? 1. : m_interfaceScale;
    if (appliedScale != textScale()) {
        m_appliedInterfaceScale = appliedScale;
        m_fitCache.clear();
        m_rolling.clear();
        m_lyricsWidth = 0;
    }
    m_glyphs->setTextScale(appliedScale);
    if (modal == "discover" && m_discoverCompactLayout.has_value() &&
        *m_discoverCompactLayout != compactLayout) {
        if (compactLayout) {
            m_music->discover->loadSections();
        } else {
            m_music->discover->load();
        }
    }
    m_discoverCompactLayout = compactLayout;
    if (lyricsMode != m_playerModeTarget) {
        m_playerModeTarget = lyricsMode;
        m_playerModeMotion.set(lyricsMode, time, reduced, .36, .32);
        if (lyricsMode) {
            // 进入歌词模式时共享控制区已经是页面的一部分，
            // 不额外做一次入场动画。
            lyricsControlsVisible = true;
            m_lyricsControlsMotion.set(true, time, true);
            if (m_responsive.compact()) {
                m_lyricsControlsTimer.start(LyricsControlsHideMs);
            }
        } else {
            m_lyricsControlsTimer.stop();
            lyricsControlsVisible = false;
            m_lyricsControlsMotion.set(false, time, true);
        }
    }
    if (!lyricsMode || !m_responsive.compact() || !modal.isEmpty()) {
        m_lyricsControlsTimer.stop();
        if (!lyricsMode) {
            lyricsControlsVisible = false;
        }
    } else if (lyricsControlsVisible && !m_lyricsControlsTimer.isActive()) {
        // 从弹层返回后重新开始无操作计时；弹层打开期间计时被暂停。
        m_lyricsControlsTimer.start(LyricsControlsHideMs);
    }
    m_music->followPlaybackDetails = !m_responsive.compact();
    m_music->followPlaybackForLyrics = lyricsMode;
    const double actualStageWidth = stageWidth;
    stageWidth = m_responsive.sourceWidth(stageWidth);
    frame = next;
    glassPlayerSurface = {};
    glassQueueFeedbackSurface = {};
    m_glassBackend = !compactLayout && actualStageWidth > 1080. && frame["glassCase"].toBool()
                         ? glassBackend
                         : GlassBackend::None;
    m_frostedPagePainted = false;
    m_glassPlayerActive = false;
    if (!frame["glassCase"].toBool() || compactLayout || frame["mode"] == "boot") {
        m_glassSeekExpanded = false;
        m_glassSeekMotion = {};
    }
#if RHINE_SENTRY
    if (RhineSentry::active()) {
        RhineSentry::page(frame.value("mode").toString(), modal, lyricsMode, commentsMode,
                          frame.value("viewer").toBool());
    }
#endif
    width = stageWidth;
    lastTime = time;
    updateLyricsColors(time);
    m_responsive.setMotion(time, reduced);
    if (lyricsMode) {
        m_lyricDisplay.sync(m_music->player.lyrics.document(), m_music->player.current);
    }
    motion.sample(time);
    if (closing && motion.finished()) {
        modal.clear();
        closing = false;
        clearPlaylistSearchScope();
    }
    if (!compactLayout || m_landscapePage.page != LandscapePage::None) {
        prepareLandscapePage(landscapePage(), time);
    }
    glassPageSurface = {};
    if (!m_detailIdDrawn) {
        m_detailIdRaw.clear();
    }
    m_detailIdDrawn = false;
    commands = {};
    hits = {};
    m_archiveMarqueeActive = m_playerAlbumMarqueeActive = false;
#if defined(Q_OS_IOS) || defined(Q_OS_MACOS) || defined(Q_OS_WIN)
    m_staticCommands = 0;
#endif
    playerBounds.reset();
    playerSeekRect.reset();
    playerVolumeRect.reset();
    if (!trackListMode || frame["mode"] != "archive" || frame["viewer"].toBool() ||
        m_music->current.value("kind") != "song") {
        m_trackListCurve.reset();
        m_trackListScope.clear();
    }
    m_playerModeMotion.sample(time);
    m_lyricsControlsMotion.sample(time);
    if (closing || frame["viewer"].toBool() || frame["mode"] == "boot") {
        stopCompactFlick();
    }
    // During desktop transitions draw the archive beneath the fading settings page.
    if (m_glassBackend == GlassBackend::None && desktopSettingsOpen() && motion.finished()) {
        width = actualStageWidth;
        modalDraw(width);
        if (frame["mode"] != "boot") {
            playerBar(0, 984, width);
        }
        return;
    }
    if (m_responsive.compact() && frame["mode"] != "boot") {
        const auto searchViewScope = m_playlistSearchScope
                                         ? QStringLiteral("playlist:") + m_playlistSearchScope->key
                                         : QStringLiteral("global");
        const auto discoverScope =
            m_music->provider + ":" + QString::number(m_music->accountGeneration()) + ":sections";
        const auto scope =
            modal + ":" + frame["mode"].toString() + ":" + m_music->current.value("kind").toString() + ":" +
            m_music->current.value("id").toString() + ":" + tab + ":" +
            (commentsMode
                 ? QStringLiteral("comments:") + m_music->comments.sort + ":" + m_music->comments.status
                 : QStringLiteral("info")) +
            ":" + discoverScope + ":" + QString::number(musicCollection) + ":" + artistTab + ":" + query +
            ":" + searchViewScope;
        const bool home = modal.isEmpty() && frame["mode"] == "archive" && !lyricsMode && !commentsMode;
        m_responsive.prepare(scope, home);
        if (!frame["viewer"].toBool()) {
            continueCompactScroll(m_responsive.advanceFlick(), home);
            if (modal == "player") {
                playerPanel(0, 0, width);
            } else if (modal == "discover") {
                discoverPanel(0, 0, width);
            } else if (modal == "settings") {
                advanceSettingsFlick(time);
                prepareCompactSettings();
            } else if (modal == "audio-cache") {
                audioCachePanel(0, 0, width);
            } else if (!modal.isEmpty() && modal != "search" && modal != "saved" &&
                       modal != "plugins" && modal != "plugin-detail") {
                m_responsive.setAuxiliary(auxiliaryContent());
            } else if (modal.isEmpty() && frame["mode"] == "detail" && !commentsMode &&
                       !m_music->current.isEmpty()) {
                detail(width, frame["detail"].toDouble());
            }
        }
        playerBar(0, 984, width);
        drawMobile(time, scope, actualStageWidth);
        drawQueueFeedback(actualStageWidth);
        return;
    }
    if (frame["viewer"].toBool()) {
        drawLandscapePage(width);
    } else if (frame["mode"] == "boot") {
        if (m_responsive.compact()) {
            // 启动 HUD 沿用原动画，只将 1920 × 1080 画布完整缩放到实际窄舞台中央。
            const double scale = actualStageWidth / 1920.;
            save();
            translate(0, (1080 - 1080 * scale) / 2);
            this->scale(scale, scale);
            boot(1920);
            restore();
        } else {
            boot(width);
        }
        if (!m_startupStatus.isEmpty()) {
            drawStartupProgress(actualStageWidth);
        }
    } else {
        if (frame["mode"] == "archive" && !(lyricsMode && !m_music->player.current.isEmpty())) {
            archiveChrome(0, 0, [&] { archiveMask(width); });
        }
        archiveChrome(-72, -62, [&] { brand(); });
        archiveChrome(62, -64, [&] { navigation(width); });
        archiveChrome(0, 62, [&] { footer(width); });
#if defined(Q_OS_IOS) || defined(Q_OS_MACOS) || defined(Q_OS_WIN)
        // 分层切分点：以上的遮罩 / 品牌 / 导航 / footer 只在换页、换主题、改名时变，
        // 之后的详情 / 列表 / 浮层 / 播放条每帧都在动（见 render/HudLayers.h）。
        // 切在 footer 之后而不是 archiveMask 之后，是因为 brand/navigation/footer 也
        // 都属于「静态背景」，把它们留在动态层等于每帧照画一遍静态大头。
        m_staticCommands = int(commands.size());
#endif
        if (modal != "search") {
            drawLandscapePage(width);
        }
    }
    if (!modal.isEmpty()) {
        if (m_responsive.compact()) {
            commands = {};
            hits = {};
        }
        modalDraw(width);
    }
    if (frame["mode"] != "boot") {
        playerBar(0, 984, width);
    }
    if (frame["mode"] == "archive" && modal.isEmpty() && !frame["viewer"].toBool() && !lyricsMode &&
        !commentsMode &&
        !m_archiveOverviewSelection && !m_archiveGestureHint.isEmpty()) {
        archiveGestureHint(width);
    }
    drawQueueFeedback(actualStageWidth);
}

void NativeHud::drawQueueFeedback(double stageWidth) {
    if (m_queueFeedback.isEmpty() || frame["mode"] == "boot" || frame["viewer"].toBool()) {
        return;
    }
    // 使用实际命中区，桌面玻璃播放条和紧凑播放器各自决定队列入口的位置。
    const auto first = std::make_reverse_iterator(hits.cend());
    const auto end = std::make_reverse_iterator(hits.cbegin());
    const auto target = std::find_if(
        first, end, [](const auto &entry) { return entry.toObject().value("action") == "player:open"; });
    if (target == end) {
        return;
    }
    const auto queue = (*target).toObject();
    const bool compact = m_responsive.compact();
    const double unit = compact ? stageWidth / 393. : 1.;
    const double fontSize = compact ? 14. : 19.;
    const auto bounds = m_glyphs->bounds(m_queueFeedback, fontSize, "demibold");
    const double height = std::max(compact ? 34. : 44., bounds["height"].toDouble() + 16.);
    const double width = bounds["width"].toDouble() + 43.;
    const double anchorX = (queue["x"].toDouble() + queue["width"].toDouble() / 2) / unit;
    // 留出紧凑播放器的进度区，以及桌面播放条上方的页脚。
    const double gap = compact ? 20. : 40.;
    const double top = queue["y"].toDouble() / unit - height - gap;
    const double maxLeft = stageWidth / unit - width - 12.;
    if (top < 8. || maxLeft < 12.) {
        return;
    }
    const double left = std::clamp(anchorX - (compact ? 24. : width / 2), 12., maxLeft);
    const double tip = std::clamp(anchorX - left, 12., width - 12.);
    const auto foreground = colorArray(QColor::fromRgb(dark ? 0xECEEE2 : 0x222A25));
    const auto accent = colorArray(QColor::fromRgb(dark ? 0xD5A348 : 0x805600));
    const bool appleGlass = m_glassBackend == GlassBackend::Apple;
    const QRectF panel(left, top, width, height);
    constexpr double glassRadius = 10.;
    QJsonArray underlay;
    if (appleGlass) {
        // NSGlassEffectView / UIGlassEffect 裁切边缘，HUD 只交付标记和文字。
        commands.swap(underlay);
    } else if (m_glassBackend == GlassBackend::Frosted) {
        paintFrostedPanel(panel, glassRadius, GlassPlayerBar::FrostedOpacity);
    }

    save();
    translate(left * unit, top * unit);
    scale(unit, unit);
    if (m_glassBackend == GlassBackend::None) {
        const auto surface = colorArray(QColor::fromRgb(dark ? 0x131C18 : 0xF1F0E7));
        const auto edge = colorArray(QColor::fromRgb(dark ? 0x3B473D : 0xCCCEC0));
        const auto outline = QStringLiteral("M 0 0 H %1 V %2 H %3 L %4 %5 L %6 %2 H 0 Z")
                                 .arg(width)
                                 .arg(height)
                                 .arg(tip + 5.)
                                 .arg(tip)
                                 .arg(height + 6.)
                                 .arg(tip - 5.);
        op({"fill-path", outline, surface});
        op({"path", outline, 1., edge});
    }
    fill(12., (height - 14.) / 2, 2., 14., accent);
    text(m_queueFeedback, 23. - bounds["x"].toDouble(),
         (height - bounds["height"].toDouble()) / 2 - bounds["y"].toDouble(), fontSize, "demibold", 0.,
         foreground);
    restore();
    if (appleGlass) {
        glassQueueFeedbackSurface = {panel, glassRadius, std::move(commands)};
        commands.swap(underlay);
    }
    if (m_glassBackend != GlassBackend::None) {
        save();
        translate(left + tip, panel.bottom() + 3.);
        op({"path", "M -4 0 L 0 4 L 4 0", 1.4, accent});
        restore();
    }
}
/** 移动端只消费展示模型，不先生成再丢弃横屏 HUD。 */
void NativeHud::drawMobile(double time, const QString &scope, double stageWidth) {
    if (commentsMode && ((!m_music->commentsAvailable()) ||
                         CommentsController::trackKey(m_music->current) != commentsTrackKey)) {
        commentsMode = false;
    }
    auto mobile = sourceState();
    mobile["viewerFrosted"] = frame["viewerState"].toObject()["surface"] == "frosted";
    mobile["lyricsMode"] = lyricsMode;
    mobile["commentsMode"] = commentsMode;
    if (commentsMode) {
        mobile["comments"] = m_music->comments.state();
    }
    mobile["selectedSongIsCurrent"] =
        PlaybackQueue::identity(m_music->current) == PlaybackQueue::identity(m_music->player.current);
    const auto selectedLiked = m_music->songLiked(m_music->current);
    mobile["selectedSongLiked"] = selectedLiked ? QJsonValue(*selectedLiked) : QJsonValue(QJsonValue::Null);
    mobile["lyricDocument"] = m_music->player.lyrics.document();
    if (lyricsMode) {
        mobile["cantonesePlainLines"] = m_lyricDisplay.cantonesePlainLines();
        mobile["lyricAnnotations"] = m_lyricDisplay.annotations();
        mobile["lyricControls"] = m_lyricDisplay.controls();
        mobile["lyricTranslationVisible"] = m_lyricDisplay.showTranslation();
    }
    mobile["lyricIndex"] = m_music->player.lyrics.index;
    mobile["lyricMessage"] = m_music->player.lyrics.message;
    mobile["playerQuality"] = m_music->player.actualQuality;
    mobile["playerCachedPlayback"] = m_music->player.cachedPlayback;
    mobile["playerQueueCount"] = m_music->player.queue.size();
    mobile["providerName"] = m_music->providerName();
    mobile["loggedIn"] = !m_music->uid.isEmpty();
    mobile["userName"] = m_music->nickname;
    mobile["musicCollection"] = musicCollection;
    mobile["searchKind"] = m_music->searchKind;
    mobile["collectionLabels"] = QJsonArray::fromStringList(m_music->columns);
    mobile["collectionTitle"] = m_music->columns.value(musicCollection);
    mobile["provider"] = m_music->provider;
    mobile["playingProvider"] = m_music->player.current.value("provider").toString();
    mobile["canCreatePlaylist"] = m_music->editable();
    mobile["officialPlayback"] = PlatformFeatures::OfficialPlayback;
    mobile["detailBody"] = body();
    // 目录中的物理唱片会跨列排列，栏目始终使用最外层目录的来源。
    int sourceLane = m_music->selectedLane;
    if (m_music->desktopArchiveViewing()) {
        sourceLane = m_music->archiveSourceLane();
    } else {
        for (auto directory = m_music->directory; directory; directory = directory->parent) {
            sourceLane = directory->parentLane;
        }
    }
    const int columnIndex = m_music->sourceOrder().indexOf(sourceLane) + 1;
    QJsonArray archiveSources;
    for (const int lane : m_music->sourceOrder()) {
        archiveSources.append(QJsonObject{
            {"lane", lane}, {"label", m_music->columns.value(lane)}, {"selected", lane == sourceLane}});
    }
    mobile["archiveSources"] = archiveSources;
    const bool archiveVisible = modal.isEmpty() && frame["mode"] == "archive" && !lyricsMode;
    QJsonArray archiveItems;
    QJsonArray archiveRawIndices;
    const bool likedArchive = isLikedArchive();
    if (likedArchive) {
        if (m_likedArchiveCacheDirty) {
            const auto sourceRows = m_music->libraryItems();
            const auto order = MusicData::sortOrder(sourceRows, m_likedArchiveSort);
            m_likedArchiveRows = {};
            m_likedArchiveRawIndices = {};
            for (const auto position : order) {
                m_likedArchiveRows.append(sourceRows.at(position));
                m_likedArchiveRawIndices.append(position);
            }
            m_likedArchiveCacheDirty = false;
        }
        if (archiveVisible) {
            archiveItems = m_likedArchiveRows;
            archiveRawIndices = m_likedArchiveRawIndices;
            const auto selectedRaw = m_music->libraryIndex();
            mobile["archiveIndex"] = 0;
            for (int index = 0; index < archiveRawIndices.size(); ++index) {
                if (archiveRawIndices.at(index).toInt() == selectedRaw) {
                    mobile["archiveIndex"] = index;
                    break;
                }
            }
        }
    } else if (archiveVisible) {
        archiveItems = m_music->libraryItems();
    }
    mobile["archiveRows"] = archiveItems;
    mobile["archiveRawIndices"] = archiveRawIndices;
    mobile["canPlayArchive"] = !archiveItems.isEmpty() && archiveItems.first().toObject()["kind"] == "song";
    mobile["archiveShowPlayAll"] =
        !m_music->desktopArchiveEnabled() || !m_music->archiveSelectionIsPlaybackSource();
    mobile["archiveCanReturnToPlaybackSource"] = m_music->archiveCanReturnToPlaybackSource();
    mobile["archivePlayEnabled"] = mobile["canPlayArchive"].toBool() || (likedArchive && m_music->hasMore[1]);
    mobile["archiveColumnIndex"] = columnIndex;
    mobile["archiveLiked"] = likedArchive;
    mobile["archivePlaylist"] = mobile["archiveKind"] == "playlist";
    mobile["archivePlayAction"] =
        likedArchive ? QStringLiteral("mobile:play-liked") : QStringLiteral("mobile:play-archive");
    mobile["archiveKey"] = (likedArchive ? QStringLiteral("liked:") + m_music->provider + ":" +
                                               QString::number(m_music->accountGeneration())
                                         : mobile["archiveKey"].toString()) +
                           ":" + mobile["archiveSort"].toString() + ":" + QString::number(columnIndex);
    if (m_music->directory && m_music->directory->sortDescending) {
        mobile["archiveKey"] = mobile["archiveKey"].toString() + ":descending";
    }
    if (modal == "search" && isPlaylistSearchScoped()) {
        QJsonArray entries;
        const auto directory = m_playlistSearchScope->directory;
        const bool likedSearch = m_playlistSearchScope->lane == 1;
        QJsonArray songs;
        if (likedSearch) {
            songs = m_music->lists[1];
        } else if (directory) {
            songs = directory->orderedSongs();
        }
        const auto [first, last] =
            m_responsive.resultWindow(int(m_playlistSearchOrder.size()), true, false, false);
        mobile["resultTotalCount"] = m_playlistSearchOrder.size();
        for (int index = first; index < last; ++index) {
            const auto position = m_playlistSearchOrder.at(index);
            if (position < 0 || position >= songs.size()) {
                continue;
            }
            QString action;
            if (m_playlistSearchComplete) {
                const int resultLane = likedSearch ? 1 : 0;
                action = "music:result:" + QString::number(resultLane) + ":" + QString::number(position);
            }
            entries.append(QJsonObject{
                {"index", index},
                {"value", songs.at(position)},
                {"action", action},
            });
        }
        mobile["resultRows"] = entries;
    } else if (modal == "search" || modal == "saved") {
        QJsonArray entries;
        const int lane = modal == "search" ? 0 : musicCollection;
        const auto values = rows(lane);
        const bool gallery =
            modal == "saved" && lane >= 2 && !values.isEmpty() && values.first().value["kind"] != "song";
        const auto [first, last] = m_responsive.resultWindow(int(values.size()), modal == "search", gallery,
                                                             modal == "saved" && lane == 1);
        mobile["resultTotalCount"] = values.size();
        mobile["resultGallery"] = gallery;
        auto *artwork = modal == "saved" && !m_responsive.savedOverview()
                            ? &prepareLibraryArtwork(values, lane, first, last, gallery)
                            : nullptr;
        for (int index = first; index < last; ++index) {
            const auto &row = values[index];
            auto value = row.value;
            if (artwork) {
                value["image"] = artwork->image(value["cover"].toString());
            }
            const auto route =
                value["kind"] == "group"
                    ? "music:expand:" + QString::fromUtf8(QUrl::toPercentEncoding(value["key"].toString()))
                    : "music:result:" + QString::number(lane) + ":" + QString::number(row.index);
            entries.append(QJsonObject{{"index", index}, {"value", value}, {"action", route}});
        }
        mobile["resultRows"] = entries;
    }
    if (modal == "plugins") {
        mobile["pluginMarketplace"] = m_host->pluginMarketplaceState();
        mobile["pluginInstalled"] = m_host->pluginManagerState();
        mobile["pluginMessage"] = pluginManagerMessage;
        mobile["pluginPackageAvailable"] = true;
    } else if (modal == "plugin-detail") {
        mobile["pluginDetail"] = m_host->pluginDetail(pluginDetailId);
        mobile["pluginMessage"] = pluginManagerMessage;
    } else if (modal == "plugin-install") {
        mobile["pluginInstall"] = pluginInstall;
        mobile["pluginInstallLines"] = QJsonArray::fromStringList(pluginInstallLines());
    }
    m_responsive.arrange(commands, hits, mobile, scope, *m_glyphs);
    if (const auto scroll = m_responsive.settingsScroll()) {
        settingsScroll = *scroll;
    }
    QString pageKey = modal + ":" + frame["mode"].toString();
    if (commentsMode && modal.isEmpty()) {
        pageKey = "comments";
    } else if (modal.isEmpty() && frame["mode"] == "detail") {
        // 歌曲详情与歌词是同一个播放器页面的两种模式；
        // 切歌只更新内容，不触发整页换页动画。
        const bool playerPage = m_music->current.value("kind").toString() == "song";
        pageKey += ":" + (playerPage ? QStringLiteral("player") : m_music->current["key"].toString());
    }
    if (!lyricsMode && modal.isEmpty() && frame["mode"] == "archive") {
        pageKey += ":" + QString::number(mobile["archiveColumnIndex"].toInt()) + ":" + m_music->libraryName();
    } else if (modal == "search") {
        pageKey += ":" + m_music->searchKind;
    }
    using ScenePage = ResponsiveHudTransition::ScenePage;
    auto scenePage = ScenePage::Other;
    if (m_responsive.showsSongPage()) {
        scenePage = ScenePage::Song;
    } else if (frame["mode"] == "archive" && !frame["viewer"].toBool() && modal.isEmpty() && !lyricsMode &&
               !commentsMode) {
        scenePage = ScenePage::Archive;
    }
    QJsonArray pageBackground;
    if (m_mobileTransition.needsBackground(pageKey)) {
        pageBackground = {"fill", ResponsiveHudCanvas::paperColor(dark), 0, 0, stageWidth, 1080};
    }
    m_mobileTransition.apply(commands, hits, pageKey, time, 1080, reduced, scenePage,
                             frame["detail"].toDouble(), pageBackground);

    // 列表滚动把固定槽位上的歌曲交给原有选择流程；下一帧再绘制新的选中状态。
    if (const int selection = m_responsive.takeArchiveSelection(); selection >= 0) {
        m_music->selectLibraryIndex(selection);
    }
}

void NativeHud::archiveGestureHint(double width) {
    const auto &hintText = m_archiveGestureHint;
    const double ringProgress = m_archiveGestureProgress;
    constexpr double full = 6.283185307179586;
    constexpr double radius = 11.;
    constexpr double size = 17.;
    constexpr double y = 63.;
    const auto labelWidth = m_glyphs->width(hintText, size, "medium");
    const double cx = (width - labelWidth - 2 * radius - 12.) / 2 + radius;
    const auto color = ink();
    save();
    save();
    translate(cx, y);
    auto track = color;
    track[3] = .28;
    op({"arc", 0, 0, radius, -full / 4., full, 1.5, track});
    if (ringProgress > 0.) {
        op({"arc", 0, 0, radius, -full / 4., full * ringProgress, 2., color});
    }
    op({"fill-path", "M 0 -4 L 4 0 L 0 4 L -4 0 Z", color});
    restore();
    centeredText(hintText, cx + radius + 12., y, size, "medium");
    restore();
}

void NativeHud::archiveMask(double width) {
    if (archiveMaskStrength == 0) {
        return;
    }
    // 遮罩设置
    constexpr double FadeWidth = 300;
    const auto opacity = archiveMaskStrength / 100.;
    const auto color = dark ? QJsonArray{0.055, 0.075, 0.08, opacity} : QJsonArray{0.9, 0.89, 0.86, opacity};
    const auto fadeEnd = navigationLeft(width);
    const auto fadeStart = fadeEnd - FadeWidth;
    save();
    clip(0, 0, width, 984);
    op({"right-mask", color, fadeStart, fadeEnd - fadeStart, width, 984});
    restore();
}
void NativeHud::brand() {
    const auto name = m_music->libraryName();
    const auto top = 115.425 - 40 * (textScale() - 1);
    const auto available = std::min(720.0, width * 0.45);
    const auto measured = m_glyphs->width(name, 44, "bold");
    if (m_archiveAlbumTitle != name) {
        m_archiveAlbumTitle = name;
        m_archiveAlbumChanged = lastTime;
    }
    const bool overflow = m_music->desktopArchiveEnabled() && modal.isEmpty() && !reduced &&
                          measured > available;
    if (overflow) {
        constexpr double speed = 48.;
        const double duration = (measured - available) / speed;
        const double elapsed = std::max(0., lastTime - m_archiveAlbumChanged);
        // 保持首尾停顿，滚动一遍后恢复静态省略，允许窗口休眠。
        if (elapsed < duration + 2.) {
            m_archiveMarqueeActive = true;
            const auto offset = std::clamp(elapsed - 1., 0., duration) * speed;
            save();
            clip(59, top - 5, available, 178 - top);
            text(name, 59 - offset - m_glyphs->inset(name, 44, "bold"), top, 44, "bold");
            restore();
        } else {
            aligned(fit(name, 44, available, "bold"), 59, top, 44, "bold");
        }
    } else {
        roll("music-brand", name, 59, top, 44, available, "bold");
    }
    constexpr double subtitleTop = 173;
    aligned("RHINE LAB / MUSIC DATABASE", 59, subtitleTop, 14, "demibold", 1);
    if (frame["mode"] == "archive" && modal.isEmpty() && !lyricsMode && !commentsMode &&
        m_music->desktopArchiveEnabled() && m_music->directory && measured > 0) {
        const bool album = m_music->directory->item["kind"] == "album";
        hit(59, top, std::min(available, measured), subtitleTop - top, "music:directory-info",
            album ? "查看专辑详情" : "查看歌单详情");
    }
    if (reduced && modal.isEmpty() && measured > available && m_archiveHover &&
        QRectF(59, top, available, 55).contains(*m_archiveHover)) {
        const auto fullWidth = std::min(width - 118., m_glyphs->width(name, 16, "bold") + 24.);
        fill(59, 193, fullWidth, 36,
             dark ? QJsonArray{0.12, 0.15, 0.16, 1} : QJsonArray{0.95, 0.94, 0.91, 1});
        limited(name, 71, 201, 16, fullWidth - 24, "bold");
    }
}
void NativeHud::brandLine(int index) {
    if (index == 0) {
        text("RHINE LAB", 59, 115.425, 50.75, "bold", 1);
    } else if (index == 1) {
        text("MUSIC DATABASE", 59, 169, 22, "demibold", 1.7);
    } else {
        rule(59, 212, 300, 0.65);
        text("INDEX / COLLECTION / TRACK", 59, 228, 11, "regular", 1.2);
    }
}
double NativeHud::navigationLeft(double width) {
    return width - 789;
}
void NativeHud::navigation(double width) {
    const auto x = navigationLeft(width) + 210;
    if (m_music->isLocal()) {
        control("文件夹管理 ＋", x - 210, 118, 184, "discover");
    } else if (!m_music->isSiren()) {
        control("发现音乐 ↗", x - 210, 118, 184, "discover");
    }
    control("音乐检索  /", x, 118, 184, "search");
    control(m_music->isLocal() ? "本地曲库" : (m_music->isSiren() ? "＋ 塞壬曲库" : "＋ 我的音乐"), x + 200,
            118, 184, "saved");
    control(m_host->updater.available() ? "设置 · 更新" : "设置", x + 400, 118, 120, "settings");
}
void NativeHud::footer(double width) {
    fill(59, 971, 5, 5, {119.0 / 255, 123.0 / 255, 96.0 / 255, 1});
    QString session = m_music->isLocal() ? ProviderRegistry::instance().sessionLabel("local")
                                         : QStringLiteral("GUEST SESSION");
    if (m_music->isSiren()) {
        session = ProviderRegistry::instance().sessionLabel("siren");
    } else if (!m_music->uid.isEmpty()) {
        session = ProviderRegistry::instance().sessionLabel(m_music->provider);
    }
    const auto captionY = 967 - 10 * (textScale() - 1);
    text(session, 75, captionY, 10, "regular", 0.9);
    const auto credit = QStringLiteral("POWERED BY RHINE LAB");
    text(credit, width - 59 - m_glyphs->width(credit, 10, "demibold"), captionY, 10, "demibold");
}
void NativeHud::empty(double width) {
    const auto x = navigationLeft(width);
    auto &music = *m_music;
    if (music.directory && !music.desktopArchiveEnabled()) {
        control("← 返回上一级", 59, 211, 280, "music:parent");
    }
    text("MUSIC DATABASE / " + music.libraryName(), x, 471, 12);
    QString title = "音乐资料库";
    QString label = "检索音乐 →";
    QString action = "search";
    if (music.directory) {
        title = music.libraryName();
        label = "查看歌单详情 →";
        action = "music:directory-info";
    } else if (music.selectedLane > 0) {
        title = music.sourceLoading() ? QStringLiteral("正在同步音乐资料…") : music.libraryName();
        label = music.isSiren() ? QStringLiteral("查看曲库 →") : QStringLiteral("查看我的音乐 →");
        action = "saved";
        if (!music.isLocal() && !music.isSiren() && music.uid.isEmpty() && !music.restoringAccount) {
            title = "登录后查看";
            label = "登录" + music.providerName() + " →";
            action = "music:login";
        }
    }
    limited(title, x, 509, 28, width - x - 59, "bold");
    rule(x, 601, width - x - 59);
    limited(music.directory ? music.status : music.sourceMessage(music.selectedLane), x, 624, 16,
            width - x - 117);
    button(label, x, 703, 300, 32, action, 14);
}
void NativeHud::archiveChrome(double dx, double dy, const std::function<void()> &draw) {
    const double overview = frame.value("archiveOverview").toDouble();
    if ((overview <= .001 && !m_archiveOverviewSelection) || !m_music->desktopArchiveEnabled() ||
        !modal.isEmpty() || frame["mode"] != "archive" || lyricsMode) {
        draw();
        return;
    }
    const double progress = std::clamp(overview / .74, 0., 1.);
    if (progress >= 1.) {
        return;
    }
    const double ease = progress * progress * (3. - 2. * progress);
    const auto oldHits = hits.size();
    save();
    translate(dx * ease, dy * ease);
    alpha(1. - ease);
    draw();
    restore();
    while (hits.size() > oldHits) {
        hits.removeLast();
    }
}

void NativeHud::archive(double width) {
    auto &music = *m_music;
    const auto item = music.current;
    const bool desktop = music.desktopArchiveEnabled();
    const bool hasItem = !item.isEmpty() && !item["id"].toString().isEmpty();
    const bool canReturnToPlaying = music.archiveCanReturnToPlaybackSource();
    if (canReturnToPlaying) {
        archiveChrome(-88, -18, [&] {
            control("← 返回正在播放的列表", 59, 211, 310, "archive:return-playing");
        });
    } else if (!desktop && hasItem) {
        archiveChrome(-88, -18, [&] {
            if (music.directory) {
                control("← 返回上一级", 59, 211, 280, "music:parent");
                const auto kind = music.directory->item["kind"].toString();
                QString label = "查看歌单详情 ↗";
                if (kind == "album") {
                    label = "查看专辑详情 ↗";
                } else if (kind == "artist") {
                    label = "查看歌手详情 ↗";
                }
                control(label, 59, 265, 310, "music:directory-info");
            }
            const bool sirenSource = !music.directory && music.isSiren() && music.selectedLane == 3;
            const bool playableCollection =
                (music.directory && QStringList{"playlist", "album", "folder"}.contains(
                                        music.directory->item["kind"].toString())) ||
                (!music.directory && music.selectedLane == 1) || sirenSource;
            const double playY = music.directory ? 319 : 211;
            if (playableCollection) {
                control("播放全部 →", 59, playY, 310, "music:play-loaded");
            }
            if (sirenSource) {
                control("在资料库中打开 →", 59, 265, 310, "music:open-all-siren");
            }
        });
    }
    if (hasItem) {
        const auto x = navigationLeft(width);
        archiveChrome(108, 10, [&] {
            const bool song = item["kind"] == "song";
            const bool showTrackList = trackListMode && song;
            const bool hasCollection = desktop && song && music.directory;
            const bool album = hasCollection && music.directory->item["kind"] == "album";
            if (!showTrackList) {
                const auto source = "MUSIC DATABASE / " + music.libraryName();
                const auto sourceWidth = width - x - 59;
                if (hasCollection) {
                    constexpr double size = 12;
                    const auto arrow = QStringLiteral("  ↗");
                    const auto caption = fit(source, size, sourceWidth - m_glyphs->width(arrow, size)) + arrow;
                    rollingText("music-source", caption, x - m_glyphs->inset(caption, size), 471, size);
                    hit(x - 10, 453, m_glyphs->width(caption, size) + 20, 54, "music:directory-info",
                        album ? "查看专辑详情" : "查看歌单详情");
                } else {
                    roll("music-source", source, x, 471, 12, sourceWidth);
                }
            }
            if (showTrackList) {
                archiveTrackList(x, width);
            } else {
                roll("music-title", item["title"].toString(), x, 509, 28, width - x - 59, "bold");
                hit(x, 509, 414, 37, "open", item["title"].toString());
                rule(x, 601, width - x - 59);
                fill(x - 12, 598, 6, 6);
                const auto kind = item["kind"].toString();
                roll("music-id",
                     kind.toUpper() + " ID: " + item["id"].toString() + " / " + item["artist"].toString(), x,
                     624, 16, width - x - 210);
                text(kind.toUpper(), width - 170, 627, 11);
                QString label = "打开歌单资料库 →";
                if (kind == "song") {
                    label = "查看歌曲详情 →";
                } else if (kind == "album") {
                    label = "打开专辑资料库 →";
                } else if (kind == "artist") {
                    label = "浏览歌手作品 →";
                }
                control(label, x, 703, 190, "open", true);
                const bool otherCollection = hasCollection && !music.archiveSelectionIsPlaybackSource();
                const bool otherTrack =
                    desktop && song && PlaybackQueue::identity(item) != PlaybackQueue::identity(music.player.current);
                if (otherCollection || otherTrack) {
                    const auto playLabel = otherCollection ? (album ? "播放该专辑" : "播放该歌单") : "播放歌曲";
                    pluginButton(playLabel, x + 212, 703, 210, 54, "archive:play-selection", 20, true);
                }
            }
        });
        archiveChrome(-42, 64, [&] {
            if (m_showArchiveTutorial && desktop && music.desktopArchiveViewing() && item["kind"] == "song" &&
                !trackListMode && modal.isEmpty()) {
                if (PlatformFeatures::isIPad()) {
                    archiveTouchGuide();
                } else {
                    archiveShortcutGuide(canReturnToPlaying);
                }
            }
            text("TRACK / SELECT", 60, 865, 11);
            const auto number = MusicData::pad(music.libraryIndex() + 1);
            const auto numberSize =
                std::min({58., 64. / textScale(), 58. * 77 / std::max(1., m_glyphs->width(number, 58))});
            rollingText("music-number", number, 60, 901.2, numberSize, "regular", 0, true);
            text("/", 141, 925, 32, "light");
            text(QString::number(music.libraryTotal()), 172, 932, 22);
        });
    } else {
        archiveChrome(100, 10, [&] { empty(width); });
    }
    if (desktop) {
        if (supportsTrackList()) {
            archiveChrome(82, 58, [&] { archiveTabButton(width); });
        }
        if (modal.isEmpty() && !lyricsMode) {
            if (m_archiveOverviewSelection || (!reduced && frame["archiveOverview"].toDouble() > 0.01)) {
                archiveOverviewHeader(width);
            }
        }
        return;
    }
    const auto nav = width * 0.2625;
    button("↑", nav, 903, 46, 46, "prev", 28);
    for (int index = 0; index < 8; ++index) {
        const auto x = nav + 85 + index * 26;
        const auto row =
            std::max(0, int(music.physicalSlots[music.selectedLane].indexOf(frame["selected"].toInt())));
        auto color = ink();
        color[3] = index == row ? 1 : 0.45;
        fill(x, index == row ? 909 : 920, 2, index == row ? 33 : 12, color);
        if (!music.libraryItems().isEmpty()) {
            hit(x - 6, 900, 26, 50, "music:slot:" + QString::number(index),
                "选曲 " + QString::number(index + 1));
        }
    }
    button("↓", nav + 320, 903, 46, 46, "next", 28);
    const auto col = width * 0.5234375;
    button("←", col, 903, 46, 46, "column-prev", 28);
    if (!music.directory) {
        text("COLLECTION " + MusicData::pad(music.sourceOrder().indexOf(music.selectedLane) + 1) + " / " +
                 MusicData::pad(std::max(1, int(music.columns.size()))),
             col + 70, 904, 10);
        roll("music-column", music.libraryName(), col + 70, 925, 15, width - col - 360);
    } else {
        const auto label = "TRACK COLUMN " + MusicData::pad(music.selectedLane + 1) + " / 05";
        text(label, col + 62 + (171 - m_glyphs->width(label, 15)) / 2, 916, 15);
    }
    button("→", col + 310, 903, 46, 46, "column-next", 28);
    if (supportsTrackList()) {
        archiveTabButton(width);
    }
    const QString enterHint =
        enterPlaysSelection() ? QStringLiteral("ENTER 播放") : QStringLiteral("ENTER 查看");
    text(music.directory ? "← → 浏览曲目列 / ↑ ↓ 选曲 / " + enterHint + " / ESC 上一级"
                         : "← → 切换来源 / ↑ ↓ 选曲 / " + enterHint + " / 检索",
         nav, 850, 12);
}

void NativeHud::archiveShortcutGuide(bool canReturnToPlaying) {
    const double guideScale = textScale();
    const double rowHeight = 32. * guideScale;
    const QString returnLabel = QStringLiteral("返回正在播放的列表");
    double labelWidth = std::max(m_glyphs->width("切换歌单 / 专辑", 15., "demibold"),
                                 m_glyphs->width(returnLabel, 15., "demibold"));
    QList<QPair<QString, QString>> playBindings;
    if (shortcuts) {
        static const QList<QPair<QString, QString>> playActions{
            {"archive-play", "立刻播放该乐曲"},
            {"archive-append", "添加到播放队列"},
            {"archive-next", "下一首立刻播放"},
        };
#ifdef Q_OS_MACOS
        constexpr auto bindingFormat = QKeySequence::PortableText;
#else
        constexpr auto bindingFormat = QKeySequence::NativeText;
#endif
        for (const auto &[action, label] : playActions) {
            auto binding = shortcuts->binding(action, bindingFormat);
#ifdef Q_OS_MACOS
            binding.replace(QStringLiteral("Alt+"), QStringLiteral("Option+"));
#endif
            if (!binding.isEmpty()) {
                const bool opensDetails = action == "archive-play" && archiveEnterOpensDetails();
                const auto displayLabel = opensDetails ? QStringLiteral("打开歌曲详情") : label;
                playBindings.append({displayLabel, binding});
                labelWidth = std::max(labelWidth, m_glyphs->width(displayLabel, 15., "demibold"));
            }
        }
    }
    const double keyX = 60. + labelWidth + 18.;
    const int lastRow = 4 + int(playBindings.size()) + (canReturnToPlaying ? 1 : 0);
    const double firstRowY = 827. - lastRow * rowHeight;
    double guideRight = keyX;
    const auto row = [&](int index, const QString &label, const QStringList &keys, bool longPress = false) {
        const double right = shortcutGuideRow(firstRowY + index * rowHeight, keyX, label, keys, longPress);
        guideRight = std::max(guideRight, right);
    };
    row(0, "上下选曲", {"↑", "↓"});
    row(1, "切换歌单 / 专辑", {"←", "→"});
#ifdef Q_OS_MACOS
    row(2, "前后跳 8 首", {"Option", "↑ / ↓"});
#else
    row(2, "前后跳 8 首", {"PgUp", "PgDn"});
#endif
    row(3, "点选唱片", {});
    row(4, "长按切换专辑", {}, true);
    int playRow = 5;
    for (const auto &[label, binding] : playBindings) {
        row(playRow++, label, {binding});
    }
    if (canReturnToPlaying) {
        row(playRow, returnLabel, {"Esc"});
    }
    archiveTutorialClose(guideRight + 8. * guideScale, firstRowY);
}

void NativeHud::archiveTouchGuide() {
    struct Row {
        QString label;
        QString gesture;
        QString icon;
    };
    static const Row rows[]{
        {"选择歌曲", "上下左右滑动",
         "M 12 2 V 22 M 2 12 H 22 M 9 5 L 12 2 L 15 5 M 9 19 L 12 22 L 15 19 "
         "M 5 9 L 2 12 L 5 15 M 19 9 L 22 12 L 19 15"},
        {"点选唱片", "点击",
         "M 16 12 Q 16 8 12 8 Q 8 8 8 12 Q 8 16 12 16 Q 16 16 16 12 Z "
         "M 12 2 V 5 M 12 19 V 22 M 2 12 H 5 M 19 12 H 22"},
        {"长按切换专辑", "长按",
         "M 21 13 Q 21 4 12 4 Q 3 4 3 13 Q 3 22 12 22 Q 21 22 21 13 Z "
         "M 12 13 V 8 M 9 1 H 15"},
    };
    const double unit = textScale();
    const double rowHeight = 32. * unit;
    const double firstRowY = 827. - 2. * rowHeight;
    const double keyX = 60. + m_glyphs->width(rows[2].label, 15., "demibold") + 18.;
    double guideRight = keyX;
    double centerY = firstRowY;
    for (const auto &row : rows) {
        const double right = shortcutGuideRow(centerY, keyX, row.label, {row.gesture}, false, row.icon);
        guideRight = std::max(guideRight, right);
        centerY += rowHeight;
    }
    archiveTutorialClose(guideRight + 8. * unit, firstRowY);
}

void NativeHud::archiveTutorialClose(double x, double centerY) {
    const double closeSize = 28. * textScale();
    const double top = centerY - closeSize / 2.;
    fill(x, top, closeSize, closeSize,
         dark ? QJsonArray{.04, .06, .06, .72} : QJsonArray{.98, .97, .94, .85});
    centeredText("×", x + closeSize / 2., centerY, 18., "demibold", true);
    hit(x, top, closeSize, closeSize, "setting:archive-tutorial:off", "关闭新手教程");
}

double NativeHud::shortcutGuideRow(double cy, double keyX, const QString &label, const QStringList &keys,
                                   bool longPress, const QString &gestureIcon) {
    const double guideScale = textScale();
    const double keyHeight = 23. * guideScale;
    const auto color = ink();
    const auto backing = dark ? QJsonArray{.04, .06, .06, .72} : QJsonArray{.98, .97, .94, .85};
    const double top = cy - keyHeight / 2.;
    double x = keyX;
    const auto keyFrame = [&](double width) {
        fill(x, top, width, keyHeight, backing);
        const auto outline = QString("M %1 %2 H %3 V %4 H %1 Z")
                                 .arg(x).arg(top).arg(x + width).arg(top + keyHeight);
        op({"path", outline, 1., color});
    };
    if (!gestureIcon.isEmpty()) {
        keyFrame(keyHeight);
        const double inset = 3.5 * guideScale;
        const double iconScale = (keyHeight - 2. * inset) / 24.;
        save();
        translate(x + inset, top + inset);
        scale(iconScale, iconScale);
        op({"path", gestureIcon, 1.7, color});
        restore();
        x += keyHeight + 4.;
    }
    for (const auto &key : keys) {
        const double width = std::max(keyHeight, m_glyphs->width(key, 14., "demibold") + 12.);
        keyFrame(width);
        centeredText(key, x + width / 2., cy, 14., "demibold", true);
        x += width + 4.;
    }
    if (keys.isEmpty()) {
        save();
        translate(keyX, top);
        scale(guideScale, guideScale);
        op({"path", "M 3 9 Q 3 1 11 1 Q 19 1 19 9 L 19 16 Q 19 23 11 23 Q 3 23 3 16 Z", 1.4, color});
        op({"fill-path", "M 4 10 L 4 8 Q 4 2 10 2 L 10 10 Z", color});
        if (longPress) {
            op({"path", "M 24 12 H 32 M 28 8 V 16", 1.4, color});
            op({"arc", 46, 14, 8, 0, 6.283185307179586, 1.4, color});
            op({"path", "M 43 2 H 49 M 46 2 V 6 M 46 14 L 50 10", 1.4, color});
        }
        restore();
    }
    fill(55., top, keyX - 62., keyHeight, backing);
    centeredText(label, 60., cy, 15., "demibold");
    return keys.isEmpty() ? keyX + (longPress ? 54. : 19.) * guideScale : x - 4.;
}

/** Tab 按钮 */
void NativeHud::archiveTabButton(double width) {
    const auto x = width - 340;
    if (m_music->desktopArchiveEnabled()) {
        const QString title = "孤星模式";
        const auto keyX = x + m_glyphs->width(title, 18, "demibold") + 14.;
        const auto keyWidth = std::max(38., m_glyphs->width("Tab", 15, "demibold") + 14.);
        const auto foreground = ink();
        text(title, x, 866, 18, "demibold");
        if (trackListMode) {
            fill(keyX, 860, keyWidth, 29, foreground);
        } else {
            const auto outline =
                QString("M %1 860 L %2 860 L %2 889 L %1 889 Z").arg(keyX).arg(keyX + keyWidth);
            op({"path", outline, 1.1, foreground});
        }
        const auto keyInk = trackListMode
                                ? (dark ? QJsonArray{0.08, 0.10, 0.11, 1} : QJsonArray{0.97, 0.96, 0.93, 1})
                                : foreground;
        text("Tab", keyX + (keyWidth - m_glyphs->width("Tab", 15, "demibold")) / 2, 866, 15, "demibold", 0,
             keyInk);
        return;
    }
    hit(x - 8, 854, 186, 48, "archive:tab-mode", "Tab Mode，按 Tab 切换");
    text("Tab Mode", x, 866, 18, trackListMode ? "bold" : "regular");
    const auto color = ink();
    const auto keyX = x + 108;
    const auto keycap = QString("M %1 864 L %2 864 L %2 888 L %1 888 Z").arg(keyX).arg(keyX + 34);
    op({"path", keycap, 1, color});
    const auto symbol = QString("M %1 876 L %2 876 M %3 871 L %2 876 L %3 881 M %4 870 L %4 882")
                            .arg(keyX + 7)
                            .arg(keyX + 23)
                            .arg(keyX + 18)
                            .arg(keyX + 27);
    op({"path", symbol, 1.2, color});
}

void NativeHud::cornerChoice(double x, double top, const QString &label, const QString &action, bool checked) {
    save();
    translate(x, top);
    const auto color = ink();
    op({"path", "M 0 0 L 108 0 L 108 44 L 0 44 Z", 1.4, color});
    centeredText(label, 14., 22., 17., "demibold");
    if (checked) {
        ResponsiveHudCanvas::checkedCorner(commands, 108., 0., color,
                                           dark ? QJsonArray{.09, .1, .1, 1} : QJsonArray{1, 1, 1, 1});
    }
    restore();
    hit(x, top, 108., 44., action, label + (checked ? QStringLiteral("，已选中") : QStringLiteral("，未选中")));
}

void NativeHud::archiveOverviewHeader(double width) {
    const double zoom = frame["archiveOverview"].toDouble();
    const double progress = std::clamp(zoom / .74, 0., 1.);
    const double ease = progress * progress * (3. - 2. * progress);
    const double opacity = m_archiveOverviewSelection ? (reduced ? 1. : .2 + .8 * ease) : (reduced ? 0. : ease);
    if (opacity <= 0.001) {
        return;
    }
    const auto top = 115.425 - 40 * (textScale() - 1);
    const double right = width - 59.;
    const auto oldHits = hits.size();
    save();
    alpha(opacity);
    aligned(QStringLiteral("选择专辑"), 59, top, 44, "bold");
    aligned(QStringLiteral("RHINE LAB / MUSIC DATABASE"), 59, 173, 14, "demibold", 1);
    control(QStringLiteral("← 返回"), 59, 211, 200, "archive:overview:cancel");
    cornerChoice(right - 228., top, QStringLiteral("歌单"), "archive:overview:playlists", m_filterPlaylists);
    cornerChoice(right - 108., top, QStringLiteral("专辑"), "archive:overview:albums", m_filterAlbums);
    if (m_archiveOverviewSelection.value_or(0) >= 0) {
        control(QStringLiteral("确认 →"), right - 138., 873., 128., "archive:overview:confirm", true);
    } else {
        aligned(QStringLiteral("没有符合条件的收藏"), 59, 330, 20, "regular");
    }
    restore();
    if (!m_archiveOverviewSelection) {
        while (hits.size() > oldHits) {
            hits.removeLast();
        }
    }
}

/** 用连续曲目索引驱动整行位移；快速反向选曲接续当前的位置和速度。 */
double NativeHud::archiveTrackPosition(int selected) {
    const auto scope = m_music->provider + ":" + QString::number(quintptr(m_music->directory.get())) + ":" +
                       (m_music->directory ? QString() : QString::number(m_music->selectedLane)) + ":" +
                       m_music->groupName;
    const bool sameCollection = scope == m_trackListScope;
    auto position =
        m_trackListCurve ? m_trackListCurve->sample(lastTime) : std::array<double, 2>{double(selected), 0};
    if (reduced || !sameCollection || !m_trackListCurve || std::abs(selected - position[0]) > 8) {
        m_trackListCurve = UiMotion::ReelCurve(selected, selected, 0, lastTime - 0.64, 0.64);
        position = {double(selected), 0};
    } else if (m_trackListTarget != selected) {
        m_trackListCurve = UiMotion::ReelCurve(position[0], selected, position[1], lastTime, 0.64);
    }
    m_trackListScope = scope;
    m_trackListTarget = selected;
    return position[0];
}

/** 整首歌曲和对应刻度共用位移，不再使用逐字滚动；静止时保留原歌名字体和锚点。 */
void NativeHud::archiveTrackList(double x, double width) {
    const auto values = m_music->libraryItems();
    const auto selected = m_music->libraryIndex();
    if (selected < 0 || selected >= values.size()) {
        return;
    }
    const auto position = archiveTrackPosition(selected);
    constexpr double titleY = 509;
    constexpr double titleSize = 28;
    const auto extraHeight = titleSize * (textScale() - 1);
    const auto adjacentStep = 88 + extraHeight;
    const auto rowStep = 52 + extraHeight;
    const auto bounds = m_glyphs->bounds("音乐", titleSize, "bold");
    const auto centerY = titleY + bounds["y"].toDouble() + bounds["height"].toDouble() / 2;
    // 标尺与指示使用固定锚点，长歌名只截断显示，不再推动标尺左右跳动。
    const auto rulerX = width - 160;
    const bool showPlayButtons = m_music->desktopArchiveViewing() && supportsTrackList() &&
                                 !m_archiveOverviewSelection;
    const double playX = width - 81.;
    constexpr double playHitSize = 44.;
    const auto textWidth = std::max(1.0, rulerX - x - 68);
    const auto gray = dark ? QJsonArray{0.61, 0.62, 0.59, 1} : QJsonArray{0.49, 0.49, 0.46, 1};
    QVector<TrackRulerRow> rows;
    const auto first = std::max(0, int(std::floor(position)) - 5);
    const auto last = std::min(int(values.size()) - 1, int(std::ceil(position)) + 5);
    save();
    clip(x - 4, titleY - 290, width - x, 610);
    for (int index = first; index <= last; ++index) {
        const auto relative = index - position;
        const auto distance = std::abs(relative);
        const auto opacity = std::clamp(5 - distance, 0.0, 1.0);
        if (opacity <= 0.001 || values.at(index).toObject()["kind"] != "song") {
            continue;
        }
        // 第一段保留当前行两侧的大间隙，后续行按固定行距连续滑入和滑出。
        const auto offset = distance <= 1 ? distance * adjacentStep : adjacentStep + (distance - 1) * rowStep;
        const auto rowY = titleY + std::copysign(offset, relative);
        const auto emphasis = std::max(0.0, 1 - distance);
        auto color = ink();
        if (emphasis < 0.9999) {
            for (int channel = 0; channel < 3; ++channel) {
                color[channel] =
                    gray.at(channel).toDouble() * (1 - emphasis) + color.at(channel).toDouble() * emphasis;
            }
            color = QJsonArray{color.at(0), color.at(1), color.at(2), 1};
        }
        const auto name = index == selected ? m_music->current.value("title").toString()
                                            : values.at(index).toObject()["title"].toString();
        const auto shown = fit(name, titleSize, textWidth, "bold");
        const auto left = x - m_glyphs->inset(shown, titleSize, "bold");
        const auto rowBounds = m_glyphs->bounds(shown, titleSize, "bold");
        const double rowCenter = rowY + rowBounds["y"].toDouble() + rowBounds["height"].toDouble() / 2;
        rows.append({rowCenter, left + m_glyphs->width(shown, titleSize, "bold"), emphasis, opacity});
        save();
        alpha(opacity);
        text(shown, left, rowY, titleSize, "bold", 0, color);
        if (showPlayButtons) {
            auto background = ink();
            background[3] = dark ? .17 : .1;
            fill(playX - 16., rowCenter - 16., 32., 32., background);
            PlayerBar::appendPlayButton(commands, {}, {playX, rowCenter}, 32., color, {});
        }
        restore();
        if (rowY >= titleY - 270 && rowY <= titleY + 270 && opacity > 0.5) {
            hit(x, rowY - 4, textWidth, 44 + extraHeight,
                m_music->desktopArchiveViewing()
                    ? "archive:track:" + QString::number(index)
                    : (index == selected ? "open" : "music:index:" + QString::number(index)),
                name);
            if (showPlayButtons) {
                hit(playX - playHitSize / 2, rowCenter - playHitSize / 2, playHitSize, playHitSize,
                    "archive:track-play:" + QString::number(index), QStringLiteral("播放 %1").arg(name));
            }
        }
    }
    archiveTrackRuler(rulerX, centerY, rows);
    restore();
}

/** 刻度与歌曲继续同步滑动；鞍座和箭头始终固定在当前行锚点，不跟随切歌重复入场。 */
void NativeHud::archiveTrackRuler(double x, double centerY, const QVector<TrackRulerRow> &rows) {
    const auto color = dark ? QJsonArray{0.65, 0.67, 0.55, 0.8} : QJsonArray{0.46, 0.48, 0.37, 0.75};
    fill(x, centerY - 272, 1.5, 544, color);
    for (const auto &row : rows) {
        save();
        alpha(row.opacity);
        const auto length = 14 + 36 * row.emphasis;
        // 引导线和刻度以实际文字中心为准，动画中也不会与歌曲错行。
        const auto leaderStart = std::min(x - length - 8, row.textRight + 20);
        auto leader = color;
        leader[3] = 0.12 + 0.16 * row.emphasis;
        fill(leaderStart, row.centerY - 0.4, std::max(0.0, x - length - leaderStart), 0.8, leader);
        fill(x - length, row.centerY - 0.6, length, 1.2, color);
        restore();
    }
    const auto y = centerY;
    const auto saddle = QString("M %1 %2 L %1 %3 Q %1 %4 %5 %4 Q %6 %4 %6 %3 L %6 %2")
                            .arg(x - 6)
                            .arg(y - 7)
                            .arg(y + 4)
                            .arg(y + 11)
                            .arg(x + 2)
                            .arg(x + 10);
    op({"path", saddle, 2, color});
    fill(x + 10, y - 1, 16, 2, color);
    const auto arrow =
        QString("M %1 %2 L %3 %4 L %3 %5 Z").arg(x + 18).arg(y).arg(x + 29).arg(y - 5).arg(y + 5);
    op({"fill-path", arrow, color});
}
void NativeHud::actionButton(QString label, double x, double y, double width, QString action, bool primary) {
    auto color = ink();
    if (primary) {
        color = {119.0 / 255, 123.0 / 255, 96.0 / 255, 1};
    } else {
        color[3] = 0.075;
    }
    fill(x, y, width, 44, color);
    hit(x, y, width, 44, action, label);
    text(label, x + 14, y + 12, 15, "demibold", 0, primary ? QJsonArray{0.96, 0.95, 0.91, 1} : ink());
}
std::array<double, 2> NativeHud::rowMotion(const QString &signature, int index) {
    if (signature != m_resultSignature) {
        m_resultSignature = signature;
        m_resultStart = lastTime;
    }
    const auto progress =
        reduced ? 1 : std::clamp((lastTime - m_resultStart - index * 0.025) / 0.24, 0.0, 1.0);
    const auto remainder = std::pow(1 - progress, 3);
    return {1 - remainder, 10 * remainder};
}
QString NativeHud::clock(double ms) {
    return MusicData::pad(int(std::floor(ms / 60000))) + ":" +
           MusicData::pad(int(std::floor(ms / 1000)) % 60);
}
