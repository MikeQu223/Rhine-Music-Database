#pragma once

#include <QJsonArray>
#include <QPointF>
#include <QRectF>
#include <QSizeF>
#include <QString>
#include <QStringView>
#include <QTransform>
#include <QVector>
#include <QtGlobal>
#include <algorithm>
#include <cmath>

namespace RhineRender {

/** 命令流两帧之间的差异区域；`full` 为真时调用方必须整块重画。 */
struct HudDirtyResult {
    QRectF rect;
    bool full = true;
    /// 两份命令流逐条相同。调用方可以拿它代替 `before != after` 的第二次深比较。
    bool equal = false;
};

namespace hud_dirty {

/// save/restore 作用域：记录舞台空间裁剪区、变换与不透明度。
struct Scope {
    QRectF clip;
    QTransform transform;
    double opacity = 1.0;
    bool operator==(const Scope &other) const {
        return clip == other.clip && transform == other.transform && opacity == other.opacity;
    }
};

/// 计算与 Glyphs::path 支持范围一致的 SVG 路径保守包围盒（控制点凸包必然覆盖曲线）。
inline bool svgPathBounds(const QString &svg, QRectF *out) {
    const QStringView view(svg);
    const qsizetype len = view.size();
    qsizetype pos = 0;
    auto skipSep = [&] {
        while (pos < len && (view[pos].isSpace() || view[pos] == u',')) {
            ++pos;
        }
    };
    auto readNumber = [&](double *value) {
        skipSep();
        if (pos >= len) {
            return false;
        }
        const qsizetype start = pos;
        if (view[pos] == u'+' || view[pos] == u'-') {
            ++pos;
        }
        bool digits = false;
        while (pos < len && view[pos].isDigit()) {
            digits = true;
            ++pos;
        }
        if (pos < len && view[pos] == u'.') {
            ++pos;
            while (pos < len && view[pos].isDigit()) {
                digits = true;
                ++pos;
            }
        }
        if (!digits) {
            pos = start;
            return false;
        }
        if (pos < len && (view[pos] == u'e' || view[pos] == u'E')) {
            const qsizetype expStart = pos++;
            if (pos < len && (view[pos] == u'+' || view[pos] == u'-')) {
                ++pos;
            }
            bool expDigits = false;
            while (pos < len && view[pos].isDigit()) {
                expDigits = true;
                ++pos;
            }
            if (!expDigits) {
                pos = expStart;
            }
        }
        bool ok = false;
        *value = view.mid(start, pos - start).toDouble(&ok);
        return ok && std::isfinite(*value);
    };
    QChar cmd = u'M';
    QPointF point(0.0, 0.0);
    QPointF start(0.0, 0.0);
    bool hasPoint = false;
    double minX = 0.0, minY = 0.0, maxX = 0.0, maxY = 0.0;
    auto include = [&](const QPointF &p) {
        if (!hasPoint) {
            minX = maxX = p.x();
            minY = maxY = p.y();
            hasPoint = true;
        } else {
            minX = qMin(minX, p.x());
            minY = qMin(minY, p.y());
            maxX = qMax(maxX, p.x());
            maxY = qMax(maxY, p.y());
        }
    };
    while (true) {
        skipSep();
        if (pos >= len) {
            break;
        }
        if (view[pos].isLetter()) {
            cmd = view[pos++];
            if (cmd == u'Z' || cmd == u'z') {
                point = start;
                continue;
            }
        }
        const bool relative = cmd.isLower();
        const QPointF origin = relative ? point : QPointF(0.0, 0.0);
        auto readPair = [&](QPointF *p) {
            double x = 0.0, y = 0.0;
            if (!readNumber(&x) || !readNumber(&y)) {
                return false;
            }
            *p = QPointF(x + origin.x(), y + origin.y());
            return true;
        };
        switch (cmd.toUpper().unicode()) {
        case 'M': {
            QPointF p;
            if (!readPair(&p)) {
                return false;
            }
            point = start = p;
            include(p);
            cmd = relative ? u'l' : u'L';
            break;
        }
        case 'L': {
            QPointF p;
            if (!readPair(&p)) {
                return false;
            }
            point = p;
            include(p);
            break;
        }
        case 'H': {
            double x = 0.0;
            if (!readNumber(&x)) {
                return false;
            }
            point.setX(x + (relative ? point.x() : 0.0));
            include(point);
            break;
        }
        case 'V': {
            double y = 0.0;
            if (!readNumber(&y)) {
                return false;
            }
            point.setY(y + (relative ? point.y() : 0.0));
            include(point);
            break;
        }
        case 'C': {
            QPointF a, b, p;
            if (!readPair(&a) || !readPair(&b) || !readPair(&p)) {
                return false;
            }
            include(a);
            include(b);
            include(p);
            point = p;
            break;
        }
        case 'Q': {
            QPointF a, p;
            if (!readPair(&a) || !readPair(&p)) {
                return false;
            }
            include(a);
            include(p);
            point = p;
            break;
        }
        default:
            return false;
        }
    }
    if (!hasPoint) {
        return false;
    }
    *out = QRectF(minX, minY, maxX - minX, maxY - minY);
    return true;
}

/// 将局部坐标矩形映射到舞台坐标，并裁到当前作用域裁剪区。
inline QRectF mapToStage(const Scope &scope, const QRectF &local) {
    const QRectF stage = scope.transform.isIdentity() ? local : scope.transform.mapRect(local);
    return stage.intersected(scope.clip);
}

/**
 * 单条绘制命令在舞台坐标（1080 高度、原点左上）里的保守包围盒。
 *
 * 能精确算的用参数算并经当前 transform 映射到舞台坐标；文字与艺术字宽度不查字体表，
 * 横向取当前裁剪区全宽，纵向按真实基线（text 为 y + 1.044*size）保守包住升降部。
 */
inline bool bounds(const QJsonArray &command, const Scope &scope, QRectF *out) {
    if (command.isEmpty()) {
        return false;
    }
    const auto op = command.at(0).toString();
    const auto n = [&command](int i) { return command.at(i).toDouble(); };
    if (op == QLatin1String("fill") || op == QLatin1String("ellipse") || op == QLatin1String("image") ||
        op == QLatin1String("vertical-mask") || op == QLatin1String("frosted-panel")) {
        *out = mapToStage(scope, QRectF(n(2), n(3), n(4), n(5)));
        return true;
    }
    if (op == QLatin1String("ellipse-stroke")) {
        const double pen = std::max(0.5, n(6));
        *out = mapToStage(scope, QRectF(n(2), n(3), n(4), n(5)).adjusted(-pen, -pen, pen, pen));
        return true;
    }
    if (op == QLatin1String("rounded-image")) {
        // 覆盖 (0, 2) 柔和阴影与圆角抗锯齿边缘。
        *out = mapToStage(scope, QRectF(n(2), n(3), n(4), n(5)).adjusted(-8.0, -8.0, 8.0, 8.0));
        return true;
    }
    if (op == QLatin1String("right-mask")) {
        // 与 Glyphs::renderCommands 一致：从 start 铺到 endX，纵向 0..height。
        *out = mapToStage(scope, QRectF(n(2), 0.0, n(4) - n(2), n(5)));
        return true;
    }
    if (op == QLatin1String("text")) {
        const double size = n(4);
        // Glyphs::text 的基线在 y + 1.044*size，上沿预留重音/回退字形余量，下沿覆盖降部。
        const QRectF vertical = scope.transform.mapRect(QRectF(0.0, n(3) - size * 0.45, 1.0, size * 2.10));
        *out = QRectF(scope.clip.left(), vertical.top(), scope.clip.width(), vertical.height())
                   .intersected(scope.clip);
        return true;
    }
    if (op == QLatin1String("rolling-text")) {
        *out = mapToStage(scope, QRectF(n(2), n(3), n(4), n(5)));
        return true;
    }
    if (op == QLatin1String("blur-text")) {
        const double size = n(4);
        const double radius = command.size() > 8 ? n(8) : 1.6;
        const double margin = radius * 3.0 + 2.0;
        const QRectF vertical = scope.transform.mapRect(
            QRectF(0.0, n(3) - size * 0.45 - margin, 1.0, size * 2.10 + margin * 2.0));
        *out = QRectF(scope.clip.left(), vertical.top(), scope.clip.width(), vertical.height())
                   .intersected(scope.clip);
        return true;
    }
    if (op == QLatin1String("art")) {
        const double size = n(4);
        const QRectF vertical = scope.transform.mapRect(QRectF(0.0, n(3) - size * 1.35, 1.0, size * 3.0));
        *out = QRectF(scope.clip.left(), vertical.top(), scope.clip.width(), vertical.height())
                   .intersected(scope.clip);
        return true;
    }
    if (op == QLatin1String("arc")) {
        const double r = std::abs(n(3)) + std::abs(n(6)) + 1.0;
        *out = mapToStage(scope, QRectF(n(1) - r, n(2) - r, r * 2.0, r * 2.0));
        return true;
    }
    if (op == QLatin1String("fill-path")) {
        QRectF local;
        if (svgPathBounds(command.at(1).toString(), &local)) {
            *out = mapToStage(scope, local.adjusted(-1.0, -1.0, 1.0, 1.0));
        } else {
            *out = scope.clip;
        }
        return true;
    }
    if (op == QLatin1String("path")) {
        QRectF local;
        if (svgPathBounds(command.at(1).toString(), &local)) {
            const double pad = std::abs(n(2)) + 1.0;
            *out = mapToStage(scope, local.adjusted(-pad, -pad, pad, pad));
        } else {
            *out = scope.clip;
        }
        return true;
    }
    // gradient 是整屏铺底，其余命令未登记：都按"无法定位"处理。
    return false;
}

inline void merge(QRectF *box, const QRectF &piece) {
    if (piece.isEmpty()) {
        return;
    }
    *box = box->isNull() ? piece : box->united(piece);
}

/// clip 命令的语义是 IntersectClip，与 Glyphs::renderCommands 保持一致。
inline QRectF intersectClip(const Scope &scope, const QJsonArray &command) {
    const QRectF local(command.at(1).toDouble(), command.at(2).toDouble(), command.at(3).toDouble(),
                       command.at(4).toDouble());
    if (local.isNull()) {
        return scope.clip;
    }
    const QRectF stage = scope.transform.isIdentity() ? local : scope.transform.mapRect(local);
    return scope.clip.intersected(stage);
}

/// 处理 translate / scale；遇到 rotate 或非法缩放返回 false（退回整块重画）。
inline bool applyTransform(Scope *scope, const QString &op, const QJsonArray &command) {
    if (op == QLatin1String("translate")) {
        const double dx = command.at(1).toDouble();
        const double dy = command.at(2).toDouble();
        if (!std::isfinite(dx) || !std::isfinite(dy)) {
            return false;
        }
        scope->transform.translate(dx, dy);
        return true;
    }
    if (op == QLatin1String("scale")) {
        const double sx = command.at(1).toDouble();
        const double sy = command.at(2).toDouble();
        if (!std::isfinite(sx) || !std::isfinite(sy) || sx == 0.0 || sy == 0.0) {
            return false;
        }
        scope->transform.scale(sx, sy);
        return true;
    }
    return false;
}

/// 从流首走到 prefix 结束，重建 save/restore、变换与裁剪栈。出现旋转或非法变换就放弃。
inline bool seedClips(const QJsonArray &commands, qsizetype end, QVector<Scope> *stack) {
    for (qsizetype i = 0; i < end; ++i) {
        const QJsonArray command = commands.at(i).toArray();
        if (command.isEmpty()) {
            return false;
        }
        const auto op = command.at(0).toString();
        if (op == QLatin1String("save")) {
            stack->append(stack->last());
        } else if (op == QLatin1String("restore")) {
            if (stack->size() < 2) {
                return false;
            }
            stack->removeLast();
        } else if (op == QLatin1String("clip")) {
            stack->last().clip = intersectClip(stack->last(), command);
        } else if (op == QLatin1String("alpha")) {
            stack->last().opacity = qBound(0.0, stack->last().opacity * command.at(1).toDouble(), 1.0);
        } else if (op == QLatin1String("translate") || op == QLatin1String("scale")) {
            if (!applyTransform(&stack->last(), op, command)) {
                return false;
            }
        } else if (op == QLatin1String("rotate")) {
            return false;
        }
    }
    return true;
}

/// 把 [begin, end) 这一段所有命令的包围盒并进 rect，并保留出栈后的状态供后缀一致性校验。
inline bool collectRange(const QJsonArray &commands, qsizetype begin, qsizetype end, QVector<Scope> *stack,
                         QRectF *rect) {
    for (qsizetype i = begin; i < end; ++i) {
        const QJsonArray command = commands.at(i).toArray();
        if (command.isEmpty()) {
            return false;
        }
        const auto op = command.at(0).toString();
        if (op == QLatin1String("save")) {
            stack->append(stack->last());
            continue;
        }
        if (op == QLatin1String("restore")) {
            if (stack->size() < 2) {
                return false;
            }
            stack->removeLast();
            continue;
        }
        if (op == QLatin1String("alpha")) {
            stack->last().opacity = qBound(0.0, stack->last().opacity * command.at(1).toDouble(), 1.0);
            continue;
        }
        if (op == QLatin1String("translate") || op == QLatin1String("scale")) {
            if (!applyTransform(&stack->last(), op, command)) {
                return false;
            }
            continue;
        }
        if (op == QLatin1String("rotate")) {
            return false;
        }
        if (op == QLatin1String("clip")) {
            stack->last().clip = intersectClip(stack->last(), command);
            merge(rect, stack->last().clip);
            continue;
        }
        QRectF box;
        if (!bounds(command, stack->last(), &box)) {
            return false;
        }
        merge(rect, box);
    }
    return true;
}

} // namespace hud_dirty

/**
 * 比对前后两份 HUD 命令流，算出真正需要重画与重传纹理的舞台矩形。
 *
 * 为什么要自己算：Hud 是 QQuickPaintedItem，一条命令流画满整张画布，每帧都要重新
 * 栅格化全屏并整张上传。QPainter 只能靠 clip 省栅格化，纹理要省带宽就得先知道"哪块变了"。
 *
 * 对齐方式用**公共前缀 + 公共后缀**，不再按下标一一配对：
 * 滚动文字（`save/alpha/clip/text/restore`）与数字化滚动会在动画中增删命令，
 * 按下标配对会从插入点开始全部错位，一路撞到 save/restore 结构变化就退回全屏重画
 * ——切歌动画（0.64s 的 ReelCurve + 数字滚动）正好每帧都在增删命令。
 * 前缀/后缀夹出"中间段"后，中间段整体当脏，两端各自的变换与裁剪栈都由前缀重放得到。
 *
 * 安全优先：中间段里出现 rotate、未登记命令、save/restore 不平衡，或前后两份流的
 * 变换栈在后缀入口处不一致时退回整块重画。裁剪或不透明度不同时，继续收集两边的后缀绘制区域。
 */
inline HudDirtyResult hudDirtyRect(const QJsonArray &before, const QJsonArray &after, const QSizeF &stage) {
    using namespace hud_dirty;
    HudDirtyResult result;
    result.full = false;
    result.rect = QRectF();
    const qsizetype oldSize = before.size();
    const qsizetype newSize = after.size();
    const qsizetype shortest = qMin(oldSize, newSize);
    qsizetype prefix = 0;
    while (prefix < shortest && before.at(prefix) == after.at(prefix)) {
        ++prefix;
    }
    if (prefix == oldSize && prefix == newSize) {
        result.equal = true;
        return result; // 逐条相同：没有任何像素需要重画。
    }
    qsizetype suffix = 0;
    while (suffix < shortest - prefix && before.at(oldSize - 1 - suffix) == after.at(newSize - 1 - suffix)) {
        ++suffix;
    }
    const QRectF root(0, 0, stage.width() > 0 ? stage.width() : 1920, 1080);
    QVector<Scope> stack{Scope{root, QTransform()}};
    if (!seedClips(before, prefix, &stack)) {
        result.full = true;
        return result;
    }
    QVector<Scope> beforeStack = stack;
    QVector<Scope> afterStack = stack;
    QRectF rect;
    if (!collectRange(before, prefix, oldSize - suffix, &beforeStack, &rect) ||
        !collectRange(after, prefix, newSize - suffix, &afterStack, &rect)) {
        result.full = true;
        return result;
    }
    if (suffix > 0 && beforeStack != afterStack) {
        // 滚动标签的公共后缀常从 text 或 restore 开始。保留前后两个裁剪区，
        // 直到 restore 等命令让状态重新一致，避免重画后面无关的播放器和页面元素。
        if (beforeStack.size() != afterStack.size() ||
            !std::equal(beforeStack.cbegin(), beforeStack.cend(), afterStack.cbegin(),
                        [](const Scope &a, const Scope &b) { return a.transform == b.transform; })) {
            result.full = true;
            return result;
        }
        for (qsizetype offset = 0; offset < suffix && beforeStack != afterStack; ++offset) {
            const qsizetype oldIndex = oldSize - suffix + offset;
            const qsizetype newIndex = newSize - suffix + offset;
            if (!collectRange(before, oldIndex, oldIndex + 1, &beforeStack, &rect) ||
                !collectRange(after, newIndex, newIndex + 1, &afterStack, &rect)) {
                result.full = true;
                return result;
            }
        }
    }
    result.rect = rect;
    return result;
}

} // namespace RhineRender
