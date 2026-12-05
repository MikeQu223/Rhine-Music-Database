#include "NativeHud.h"
#include <QPainterPath>
#include <QRegularExpression>
#include <algorithm>
#include <array>
#include <cmath>
#include <numbers>

namespace {
// 保持逐曲线 512 次采样，避免绘图库长度近似改变描边时序。
constexpr int ContourSamples = 512;

const QString contour =
    "M295 73C295 41 273 15 240 15C221 15 207 23 192 38C186 43 181 47 176 52C127 96 103 128 70 128C38 128 15 "
    "101 15 70C15 39 37 15 70 15C103 15 127 48 156 75C182 99 208 128 240 128C273 128 295 105 295 73Z";

struct ContourPiece {
    QPointF from;
    QPointF controlA;
    QPointF controlB;
    QPointF to;
    double begin = 0;
    double end = 0;
};

// 曲线段顺序与 contour 路径中的 C 指令一一对应。
constexpr double ContourPoints[9][6] = {
    {295, 41, 273, 15, 240, 15}, {221, 15, 207, 23, 192, 38},  {186, 43, 181, 47, 176, 52},
    {127, 96, 103, 128, 70, 128}, {38, 128, 15, 101, 15, 70},  {15, 39, 37, 15, 70, 15},
    {103, 15, 127, 48, 156, 75}, {182, 99, 208, 128, 240, 128}, {273, 128, 295, 105, 295, 73},
};

/** 把轮廓拆成带弧长区间的曲线段，供按绘制进度截取真实的开路径。 */
QVector<ContourPiece> buildContourPieces() {
    QVector<ContourPiece> pieces;
    double accumulated = 0;
    QPointF cursor(295, 73);
    for (const auto &points : ContourPoints) {
        ContourPiece piece;
        piece.from = cursor;
        piece.controlA = QPointF(points[0], points[1]);
        piece.controlB = QPointF(points[2], points[3]);
        piece.to = QPointF(points[4], points[5]);
        piece.begin = accumulated;
        for (int sample = 1; sample <= ContourSamples; ++sample) {
            const auto time = sample / double(ContourSamples);
            const auto inverse = 1 - time;
            const auto next = piece.from * (inverse * inverse * inverse) +
                              piece.controlA * (3 * inverse * inverse * time) +
                              piece.controlB * (3 * inverse * time * time) + piece.to * (time * time * time);
            accumulated += std::hypot(next.x() - cursor.x(), next.y() - cursor.y());
            cursor = next;
        }
        piece.end = accumulated;
        pieces.append(piece);
        cursor = piece.to;
    }
    return pieces;
}

const QVector<ContourPiece> &contourPieces() {
    static const auto pieces = buildContourPieces();
    return pieces;
}

double contourSize() {
    const auto &pieces = contourPieces();
    return pieces.isEmpty() ? 0 : pieces.last().end;
}

QString numberText(double value) {
    return QString::number(value, 'g', 10);
}

/** 在参数区间 [from, to] 上切出与原曲线几何一致的四点子曲线。 */
std::array<QPointF, 4> subContour(const ContourPiece &piece, double from, double to) {
    const auto mix = [](QPointF a, QPointF b, double t) { return a + (b - a) * t; };
    const auto a1 = mix(piece.from, piece.controlA, from);
    const auto a2 = mix(piece.controlA, piece.controlB, from);
    const auto a3 = mix(piece.controlB, piece.to, from);
    const auto b1 = mix(a1, a2, from);
    const auto b2 = mix(a2, a3, from);
    const auto head = mix(b1, b2, from);
    const auto local = from >= 1 ? 1.0 : (to - from) / (1 - from);
    const auto d1 = mix(head, b2, local);
    const auto d2 = mix(b2, a3, local);
    const auto d3 = mix(a3, piece.to, local);
    const auto e1 = mix(d1, d2, local);
    const auto e2 = mix(d2, d3, local);
    return {head, d1, e1, mix(e1, e2, local)};
}

/**
 * 按绘制进度截取轮廓并输出 SVG 子路径。
 * 虚线数组会在闭合子路径的起点处让两段平头端点正面相接，抗锯齿叠加后形成发丝缝；
 * 这里改为输出跨过闭合点的连续开路径，由同一条描边一次成环，不再产生端点。
 * 循环固定为「曲线段 × 两圈」，输入任意都只有 18 次迭代。
 */
QString contourSegment(double startFraction, double lengthFraction) {
    if (lengthFraction >= 0.999999) {
        return contour;
    }
    const auto &pieces = contourPieces();
    const auto size = contourSize();
    if (pieces.isEmpty() || size <= 0 || lengthFraction <= 0) {
        return {};
    }
    const auto epsilon = 1e-9 * size;
    auto begin = std::fmod(startFraction * size, size);
    if (begin < 0) {
        begin += size;
    }
    const auto end = begin + std::clamp(lengthFraction, 0.0, 1.0) * size;
    QString path;
    for (int lap = 0; lap < 2; ++lap) {
        for (const auto &piece : pieces) {
            const auto shift = lap * size;
            const auto low = std::max(begin, shift + piece.begin);
            const auto high = std::min(end, shift + piece.end);
            const auto span = piece.end - piece.begin;
            if (high <= low + epsilon || span <= 0) {
                continue;
            }
            const auto from = std::clamp((low - shift - piece.begin) / span, 0.0, 1.0);
            const auto to = std::clamp((high - shift - piece.begin) / span, 0.0, 1.0);
            if (to <= from) {
                continue;
            }
            // 相邻子曲线首尾相接，合并进同一子路径，不产生额外端点。
            const auto points = subContour(piece, from, to);
            if (path.isEmpty()) {
                path += "M" + numberText(points[0].x()) + " " + numberText(points[0].y());
            }
            path += "C" + numberText(points[1].x()) + " " + numberText(points[1].y()) + " " +
                    numberText(points[2].x()) + " " + numberText(points[2].y()) + " " +
                    numberText(points[3].x()) + " " + numberText(points[3].y());
        }
    }
    return path;
}
}

void NativeHud::logo(double x, double y, double width) {
    save();
    translate(x, y);
    scale(width / 310, width / 310);
    op({"path",
        "M156 75C127 48 103 15 70 15C37 15 15 39 15 70C15 101 38 128 70 128C103 128 127 96 176 52M155 75C182 "
        "99 208 128 240 128C273 128 295 105 295 73C295 41 273 15 240 15C221 15 207 23 192 38",
        26, ink(), QJsonArray{}, 0});
    op({"path", "M44 70H94M69 45V95M219 70H263", 15, ink(), QJsonArray{}, 0});
    restore();
}

void NativeHud::boot(double width) {
    const auto boot = frame["boot"].toObject();
    if (boot.isEmpty()) {
        return;
    }
    const auto number = [&boot](const char *name) { return boot[name].toDouble(); };
    const auto offset = (width - 1920) / 2;
    save();
    translate(offset, 0);
    if (number("backgroundOpacity") > 0) {
        save();
        alpha(number("backgroundOpacity"));
        op({"gradient", dark});
        restore();
        const double flash = dark ? 0 : 1;
        fill(-offset, 0, width, 1080, {flash, flash, flash, number("white")});
    }
    if (number("accessOpacity") > 0) {
        save();
        alpha(number("accessOpacity"));
        art("access", 800, 532, 18, boot["access"].toString().size());
        restore();
    }
    const auto logo = boot["logo"].toObject();
    if (number("logoOpacity") > 0 && !logo.isEmpty()) {
        save();
        alpha(number("logoOpacity"));
        translate(518 + logo["offsetX"].toDouble(), 463);
        scale(296.0 / 310, 296.0 / 310);
        const auto fraction = std::clamp(logo["length"].toDouble(), 0.0, 1.0);
        const auto segment = contourSegment(logo["start"].toDouble(), fraction);
        if (!segment.isEmpty()) {
            op({"path", segment, logo["strokeWidth"], ink(), QJsonArray{}, 0});
        }
        const auto symbolScale = logo["symbolScale"].toDouble();
        if (symbolScale > 0) {
            save();
            translate(logo["plusX"].toDouble(), 70);
            op({"rotate", logo["plusAngle"].toDouble() * std::numbers::pi / 180});
            scale(symbolScale, symbolScale);
            translate(-69, -70);
            op({"path", "M44 70H94M69 45V95", 15, ink(), QJsonArray{}, 0});
            restore();
            save();
            translate(logo["minusX"].toDouble(), 70);
            scale(symbolScale, symbolScale);
            const auto half = logo["minusWidth"].toDouble() / 2;
            op({"path", "M" + QString::number(-half, 'g', 16) + " 0H" + QString::number(half, 'g', 16), 15,
                ink(), QJsonArray{}, 0});
            restore();
        }
        text(boot["logoLetters"].toString(), 20, 174 - 16 * 1.044, 16, "bold", 22);
        restore();
    }
    if (number("authOpacity") > 0) {
        save();
        alpha(number("authOpacity"));
        text("▪", 907, 528, 14);
        const auto auth = boot["auth"].toString();
        QString key = "processing";
        if (auth.startsWith("ID")) {
            key = "identity";
        } else if (auth.startsWith("REQUEST")) {
            key = "request";
        } else if (auth.startsWith(' ')) {
            key = "processingGlitch";
        }
        constexpr double size = 21.35;
        constexpr double tracking = -0.00909 * size;
        const QString prefix = "ID CONFIRMED : ";
        const auto count = key == "identity" ? std::min(auth.size(), prefix.size()) : auth.size();
        art(key, 931, 527, size, count, tracking);
        if (key == "identity" && auth.size() >= prefix.size()) {
            const auto nickname = m_music->identityName();
            const auto characters = nickname.toUcs4();
            const auto length = characters.isEmpty() ? 5 : characters.size();
            const auto frame = number("f");
            const auto visible =
                frame < 321 ? 0
                            : std::min(int(length), 1 + int(std::floor((frame - 321) * (length - 1) / 18)));
            const auto x = 931 + m_glyphs->artWidth("identity", size, tracking, prefix.size()) + tracking;
            if (!nickname.isEmpty()) {
                const auto bounds = m_glyphs->bounds(nickname, size, "regular");
                const auto scale = std::min(
                    {1.0, 650 / m_glyphs->width(nickname, size), size * 0.7 / bounds["height"].toDouble()});
                const auto y =
                    527 + size * 0.45 - (bounds["y"].toDouble() + bounds["height"].toDouble() / 2) * scale;
                text(QString::fromUcs4(reinterpret_cast<const char32_t *>(characters.constData()), visible),
                     x, y, size * scale);
            } else {
                for (int index = 0; index < visible; ++index) {
                    fill(x + index * 18, 530, 14, 14);
                }
            }
        }
        restore();
    }
    if (boot["scanVisible"].toBool()) {
        scan(boot);
    }
    if (boot["welcomeVisible"].toBool()) {
        save();
        alpha(number("welcomeOpacity"));
        translate(960, 552.6);
        scale(number("welcomeScale"), number("welcomeScale"));
        translate(-960, -552.6);
        auto panel = ink();
        panel[3] = number("welcomePanel");
        fill(725, 344, 470, 392, panel);
        const auto white = dark ? number("welcomeInk") : 1 - number("welcomeInk");
        art("welcome", 960 - m_glyphs->artWidth("welcome", 55) / 2, 403, 55, -1, 0,
            {white, white, white, 1, "calibratedWhite"});
        if (boot["companyVisible"].toBool()) {
            const bool mask = boot["companyMask"].toBool();
            save();
            alpha(mask ? 0.65 : 1);
            const auto companyWidth = m_glyphs->artWidth("company", 48, -0.5);
            art("company", 960 - companyWidth / 2, 475, 48, -1, -0.5);
            save();
            clip(755, 470, 410 * number("highlight"), 60);
            fill(755, 470, 410, 60);
            auto highlight = dark ? QJsonArray{17.0 / 255, 24.0 / 255, 27.0 / 255, 1}
                                  : QJsonArray{238.0 / 255, 237.0 / 255, 232.0 / 255, 1};
            highlight[3] = mask ? 0.06 : 1;
            art("company", 960 - companyWidth / 2, 475, 48, -1, -0.5, highlight);
            restore();
            restore();
        }
        save();
        alpha(number("databaseOpacity"));
        art("database", 960 - m_glyphs->artWidth("database", 36) / 2, 537, 36);
        restore();
        if (boot["welcomeLogo"].toBool()) {
            this->logo(858.5, 590, 203);
        }
        restore();
    }
    restore();
    const auto brand = boot["brand"].toArray();
    for (int index = 0; index < brand.size(); ++index) {
        const auto line = brand.at(index).toObject();
        save();
        alpha(line["opacity"].toDouble());
        translate(line["x"].toDouble(), 0);
        brandLine(index);
        restore();
    }
    if (number("poweredLetters") > 0) {
        save();
        clip(width - 354, 945, 295 * number("poweredLetters") / 19, 35);
        text("POWERED BY", width - 354, 947, 19);
        text("RHINE LAB", width - 218, 947, 19, "bold");
        fill(width - 84, 955, 25, 6);
        restore();
    }
    if (m_startupStatus.isEmpty()) {
        button("ENTER SYSTEM ↗", width - 261, 994, 202, 40, "skip", 14);
    }
}

void NativeHud::setStartupProgress(double progress, QString status) {
    m_startupProgress = std::clamp(progress, 0., 1.);
    m_startupStatus = std::move(status);
}

void NativeHud::drawStartupProgress(double stageWidth) {
    const bool compact = m_responsive.compact();
    const double barWidth = compact ? std::min(360., stageWidth * .82) : 300.;
    const double left = compact ? (stageWidth - barWidth) / 2. : stageWidth - barWidth - 285.;
    const double top = compact ? 953. : 990.;
    const double fontSize = compact ? 22. : 16.;
    const auto barColor = ink();
    const auto percent = QString::number(int(m_startupProgress * 100.)) + '%';
    auto trackColor = barColor;
    trackColor[3] = 0.22;
    limited(m_startupStatus, left, top, fontSize, barWidth - 65.);
    text(percent, left + barWidth - m_glyphs->width(percent, fontSize), top, fontSize);
    fill(left, top + fontSize + 10., barWidth, 4., trackColor);
    if (m_startupProgress > 0.) {
        fill(left, top + fontSize + 10., barWidth * m_startupProgress, 4., barColor);
    }
    if (m_startupProgress >= 1.) {
        const double x = compact ? left + barWidth - 162. : stageWidth - 261.;
        button(QStringLiteral("进入资料库 ↗"), x, compact ? 1008. : 994., 162., 40., "skip", fontSize);
    }
}

void NativeHud::scan(const QJsonObject &boot) {
    const auto music = boot["scan"].toObject();
    const auto orbit = boot["scanOrbit"].toObject();
    if (music.isEmpty() || orbit.isEmpty()) {
        return;
    }
    const auto arc = [this](double radius, double start, double sweep, double x = 960, double y = 540,
                            double width = 2, QJsonArray color = {}) {
        if (radius > 0 && sweep > 0) {
            op({"arc", x, y, radius, start, sweep, width, color.isEmpty() ? ink() : color});
        }
    };
    const auto dot = [this](double x, double y, double radius, QJsonArray color = {}) {
        if (radius > 0) {
            op({"ellipse", color.isEmpty() ? ink() : color, x - radius, y - radius, radius * 2, radius * 2});
        }
    };
    save();
    translate(960, 540);
    const auto paper = dark ? QJsonArray{17.0 / 255, 24.0 / 255, 27.0 / 255, 1} : QJsonArray{1, 1, 1, 1};
    const auto ringScale = boot["ringScale"].toDouble();
    scale(ringScale, ringScale);
    translate(-960, -540);
    alpha(boot["ringOpacity"].toDouble());
    arc(music["radius"].toDouble(), music["outerStart"].toDouble(), music["outerSweep"].toDouble(), 960, 540,
        2.4);
    arc(music["whiteRadius"].toDouble(), music["whiteStart"].toDouble(), music["whiteSweep"].toDouble(), 960,
        540, 4, paper);
    arc(music["innerRadius"].toDouble(), music["innerStart"].toDouble(), music["innerSweep"].toDouble());
    arc(music["innerRadius"].toDouble(), music["innerStart"].toDouble() + std::numbers::pi,
        music["innerSweep"].toDouble());
    if (orbit["sideVisible"].toBool()) {
        for (const auto &value : orbit["sides"].toArray()) {
            const auto side = value.toObject();
            arc(side["radius"].toDouble(), side["start"].toDouble(), side["sweep"].toDouble(),
                side["x"].toDouble(), side["y"].toDouble());
        }
    }
    for (const auto &value : orbit["satellites"].toArray()) {
        const auto point = value.toObject();
        dot(point["x"].toDouble(), point["y"].toDouble(), point["radius"].toDouble());
    }
    if (boot["ornament"].toBool()) {
        dot(959.5, 539.5, boot["coreRadius"].toDouble());
    }
    for (int index = 0; index < 2; ++index) {
        const auto angle = music["orbit"].toDouble() + index * std::numbers::pi;
        dot(960 + std::cos(angle) * music["orbitRadius"].toDouble(),
            540 + std::sin(angle) * music["orbitRadius"].toDouble(), music["dotRadius"].toDouble(),
            {237.0 / 255, 130.0 / 255, 27.0 / 255, 1});
    }
    const auto black = music["outerStart"].toDouble() + music["outerSweep"].toDouble();
    const auto white = music["whiteStart"].toDouble();
    dot(960 + std::cos(black) * music["radius"].toDouble(),
        540 + std::sin(black) * music["radius"].toDouble(), music["blackCap"].toDouble());
    dot(960 + std::cos(white) * music["whiteRadius"].toDouble(),
        540 + std::sin(white) * music["whiteRadius"].toDouble(), music["whiteCap"].toDouble(), paper);
    restore();
    save();
    alpha(boot["permissionOpacity"].toDouble());
    const auto font = boot["scanFont"].toDouble();
    const auto tracking = boot["scanTracking"].toDouble();
    art("permission", 960 - m_glyphs->artWidth("permission", font, tracking) / 2, 540 - font / 2, font, -1,
        tracking);
    restore();
}
