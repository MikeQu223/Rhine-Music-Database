#include "AudioCacheCard.h"

#include <algorithm>
#include <cmath>

namespace AudioCacheCard {
namespace {
void borderRect(const Canvas &canvas, const QRectF &rect, const QJsonArray &color) {
    canvas.fill(rect.x(), rect.y(), rect.width(), 1, color);
    canvas.fill(rect.x(), rect.bottom() - 1, rect.width(), 1, color);
    canvas.fill(rect.x(), rect.y(), 1, rect.height(), color);
    canvas.fill(rect.right() - 1, rect.y(), 1, rect.height(), color);
}
}

int maximumOffset(int entryCount) {
    return std::max(0, entryCount - 1);
}

QString formatBytes(qint64 bytes) {
    const double value = std::max<qint64>(0, bytes);
    if (value >= 1024.0 * 1024.0 * 1024.0) {
        return QString::number(value / (1024.0 * 1024.0 * 1024.0), 'f', 2) + QStringLiteral(" GiB");
    }
    if (value >= 1024.0 * 1024.0) {
        return QString::number(value / (1024.0 * 1024.0), 'f', 1) + QStringLiteral(" MiB");
    }
    if (value >= 1024.0) {
        return QString::number(value / 1024.0, 'f', 0) + QStringLiteral(" KiB");
    }
    return QString::number(qint64(value)) + QStringLiteral(" B");
}

QString formatLimit(qint64 limitMiB) {
    if (limitMiB < 0) {
        return QStringLiteral("不限制");
    }
    if (limitMiB == 0) {
        return QStringLiteral("已关闭");
    }
    if (limitMiB >= 1024 && limitMiB % 1024 == 0) {
        return QString::number(limitMiB / 1024) + QStringLiteral(" GiB");
    }
    return QString::number(limitMiB) + QStringLiteral(" MiB");
}

/** 仿照播放队列与莱茵档案视觉规范绘制本地音频缓存管理页。 */
void paint(const Model &model, const Canvas &canvas) {
    const auto x = model.bounds.x() + 53;
    const auto y = model.bounds.y();
    const auto width = model.bounds.width() - 106;

    const QJsonArray ink =
        model.dark ? QJsonArray{0.929, 0.941, 0.875, 1} : QJsonArray{0.133, 0.165, 0.145, 1};
    const QJsonArray muted =
        model.dark ? QJsonArray{0.647, 0.678, 0.616, 1} : QJsonArray{0.384, 0.420, 0.376, 1};
    const QJsonArray line = model.dark ? QJsonArray{0.31, 0.35, 0.29, 1} : QJsonArray{0.800, 0.808, 0.753, 1};
    const QJsonArray selected =
        model.dark ? QJsonArray{0.24, 0.28, 0.22, 1} : QJsonArray{0.898, 0.906, 0.855, 1};
    const QJsonArray inverse =
        model.dark ? QJsonArray{0.133, 0.161, 0.137, 1} : QJsonArray{0.973, 0.969, 0.933, 1};
    const QJsonArray amber{0.835, 0.639, 0.282, 1};
    const QJsonArray danger =
        model.dark ? QJsonArray{0.86, 0.45, 0.32, 1} : QJsonArray{0.600, 0.263, 0.125, 1};

    const auto label = [&](QString value, double left, double top, double size, double limit,
                           bool secondary = false, QString weight = QStringLiteral("regular")) {
        canvas.text(canvas.fit(value, size, limit, weight), left, top, size, weight, secondary ? muted : ink);
    };

    const auto action = [&](const QRectF &rect, QString title, QString id, bool primary = false,
                            bool destructive = false, bool enabled = true) {
        if (!enabled) {
            borderRect(canvas, rect, line);
            canvas.text(canvas.fit(title, 13, rect.width() - 16, QStringLiteral("regular")), rect.x() + 10,
                        rect.y() + (rect.height() - 16) * 0.5, 13, QStringLiteral("regular"), muted);
            return;
        }
        if (primary) {
            canvas.fill(rect.x(), rect.y(), rect.width(), rect.height(), destructive ? danger : ink);
        } else {
            borderRect(canvas, rect, line);
        }
        const auto textColor = primary ? inverse : (destructive ? danger : ink);
        const auto weight = primary ? QStringLiteral("demibold") : QStringLiteral("regular");
        canvas.text(canvas.fit(title, 13, rect.width() - 16, weight), rect.x() + 10,
                    rect.y() + (rect.height() - 16) * 0.5, 13, weight, textColor);
        canvas.hit(rect.x(), rect.y(), rect.width(), rect.height(), id, title);
    };

    // 顶部眉标与返回按钮，保持与播放队列/设置子页一致的档案头结构。
    label(QStringLiteral("RHINE LAB / MUSIC DATABASE / LOCAL AUDIO CACHE"), x, y + 37, 11, width - 220, true);
    canvas.text(QStringLiteral("← 返回"), x + width - 155, y + 30, 20, QStringLiteral("demibold"), ink);
    canvas.hit(x + width - 167, y + 18, 167, 54, QStringLiteral("audio-cache:back"),
               QStringLiteral("返回设置"));

    label(QStringLiteral("Local Cache"), x, y + 91, 38, width * 0.48, false, QStringLiteral("demibold"));
    label(QStringLiteral("本地音频缓存 / CACHED TRACKS"), x, y + 147, 13, width * 0.48, true);

    // 标题右侧占用概览摘要。
    const auto summaryX = x + width * 0.54;
    const auto summaryWidth = width * 0.46;
    label(QStringLiteral("STORAGE SUMMARY / 占用概览"), summaryX, y + 94, 10, summaryWidth, true);
    const auto usageTitle =
        formatBytes(model.totalBytes) + QStringLiteral("  /  ") + formatLimit(model.limitMiB);
    label(usageTitle, summaryX, y + 112, 18, summaryWidth, false, QStringLiteral("demibold"));
    canvas.fill(summaryX, y + 140, summaryWidth, 3, line);
    if (model.limitMiB > 0 && model.totalBytes > 0) {
        const double ratio =
            std::clamp(double(model.totalBytes) / (double(model.limitMiB) * 1024.0 * 1024.0), 0.0, 1.0);
        canvas.fill(summaryX, y + 140, std::max(3.0, summaryWidth * ratio), 3, amber);
    } else if (model.limitMiB < 0 && model.totalBytes > 0) {
        canvas.fill(summaryX, y + 140, summaryWidth, 3, amber);
    }
    const auto summaryNote =
        model.limitMiB == 0
            ? QStringLiteral("已关闭自动缓存 · 仍可管理历史缓存")
            : QStringLiteral("已缓存 %1 首 · 命中时优先本地离线播放").arg(model.entries.size());
    label(summaryNote, summaryX, y + 150, 11, summaryWidth, true);

    // 统计选中数量与将释放空间。
    int selectedCount = 0;
    qint64 selectedBytes = 0;
    for (const auto &value : model.entries) {
        const auto obj = value.toObject();
        if (model.selectedKeys.contains(obj[QStringLiteral("cacheKey")].toString())) {
            ++selectedCount;
            selectedBytes += obj[QStringLiteral("sizeBytes")].toInteger();
        }
    }
    const bool allSelected = !model.entries.isEmpty() && selectedCount == model.entries.size();

    const QString sectionTitle = selectedCount > 0
                                     ? QStringLiteral("已选择 %1 / %2 首 · 将释放 %3")
                                           .arg(selectedCount)
                                           .arg(model.entries.size())
                                           .arg(formatBytes(selectedBytes))
                                     : QStringLiteral("已缓存曲目  %1").arg(model.entries.size());
    label(sectionTitle, x, y + 194, 20, width - 410, false, QStringLiteral("demibold"));

    action({x + width - 392, y + 185, 110, 38},
           allSelected ? QStringLiteral("取消全选") : QStringLiteral("全选"),
           QStringLiteral("audio-cache:select-all"), false, false, !model.entries.isEmpty());
    action({x + width - 274, y + 185, 150, 38},
           selectedCount > 0 ? QStringLiteral("删除选中 (%1)").arg(selectedCount)
                             : QStringLiteral("删除选中"),
           QStringLiteral("audio-cache:delete-selected"), selectedCount > 0, true, selectedCount > 0);
    action({x + width - 116, y + 185, 116, 38}, QStringLiteral("清空全部"),
           QStringLiteral("audio-cache:clear"), false, true, !model.entries.isEmpty());

    canvas.fill(x, y + 233, width, 2, ink);

    // 缓存上限切换栏，复用播放队列的模式选择条排版。
    label(QStringLiteral("CACHE LIMIT / 缓存上限"), x, y + 247, 10, width, true);
    const QVector<QPair<qint64, QString>> limits{
        {0, QStringLiteral("关闭")},     {512, QStringLiteral("512 MiB")}, {1024, QStringLiteral("1 GiB")},
        {2048, QStringLiteral("2 GiB")}, {4096, QStringLiteral("4 GiB")},  {8192, QStringLiteral("8 GiB")},
        {-1, QStringLiteral("不限制")},
    };
    const double limitGap = 8;
    const double limitWidth = (width - limitGap * (limits.size() - 1)) / limits.size();
    for (int index = 0; index < limits.size(); ++index) {
        const auto &item = limits[index];
        const QRectF rect(x + index * (limitWidth + limitGap), y + 269, limitWidth, 38);
        const bool active = model.limitMiB == item.first;
        if (active) {
            canvas.fill(rect.x(), rect.y(), rect.width(), rect.height(), ink);
        } else {
            borderRect(canvas, rect, line);
        }
        canvas.text(canvas.fit(item.second, 13, rect.width() - 12,
                               active ? QStringLiteral("demibold") : QStringLiteral("regular")),
                    rect.x() + 10, rect.y() + 11, 13,
                    active ? QStringLiteral("demibold") : QStringLiteral("regular"), active ? inverse : ink);
        canvas.hit(rect.x(), rect.y(), rect.width(), rect.height(),
                   QStringLiteral("audio-cache:limit:") + QString::number(item.first),
                   QStringLiteral("缓存上限 ") + item.second);
    }

    canvas.fill(x, y + 320, width, 1, line);

    // 列坐标计算（稳定对齐，适应不同窗口宽度）。
    const double checkX = x + 10;
    const double artworkX = x + 38;
    const double trackX = x + 88;
    const double removeWidth = 38;
    const double sizeWidth = 88;
    const double qualityWidth = 132;
    const double removeX = x + width - removeWidth;
    const double sizeX = removeX - sizeWidth - 10;
    const double qualityX = sizeX - qualityWidth - 14;
    const double trackWidth = std::max(140.0, qualityX - trackX - 14);

    label(QStringLiteral("选"), checkX + 2, y + 332, 10, 24, true);
    label(QStringLiteral("曲目 / TRACK"), trackX, y + 332, 10, trackWidth, true);
    label(QStringLiteral("缓存音质 / QUALITY"), qualityX, y + 332, 10, qualityWidth, true);
    label(QStringLiteral("缓存大小"), sizeX, y + 332, 10, sizeWidth, true);

    const auto offset = std::clamp(model.offset, 0, maximumOffset(int(model.entries.size())));
    for (int row = 0; row < VisibleRows && offset + row < model.entries.size(); ++row) {
        const int index = offset + row;
        const auto entry = model.entries.at(index).toObject();
        const auto cacheKey = entry[QStringLiteral("cacheKey")].toString();
        const bool isSelected = model.selectedKeys.contains(cacheKey);
        const double top = y + 356 + row * 56;

        if (isSelected) {
            canvas.fill(x, top, width, 56, selected);
            canvas.fill(x, top, 3, 56, amber);
        }

        // 多选勾选框（直角几何框，不只靠颜色区分，选中内嵌 ✓）。
        const QRectF checkBox(checkX, top + 19, 18, 18);
        if (isSelected) {
            canvas.fill(checkBox.x(), checkBox.y(), checkBox.width(), checkBox.height(), ink);
            canvas.text(QStringLiteral("✓"), checkBox.x() + 4, checkBox.y() + 2, 12,
                        QStringLiteral("demibold"), inverse);
        } else {
            borderRect(canvas, checkBox, muted);
        }

        // 40×40 缩略图封面框。
        const auto coverUrl = entry[QStringLiteral("cover")].toString();
        const auto coverKey = model.image ? model.image(coverUrl) : coverUrl;
        const QRectF artwork(artworkX, top + 8, 40, 40);
        const QJsonArray artworkFill =
            model.dark ? QJsonArray{0.18, 0.21, 0.18, 1} : QJsonArray{0.88, 0.88, 0.82, 1};
        canvas.fill(artwork.x(), artwork.y(), artwork.width(), artwork.height(), artworkFill);
        if (!coverKey.isEmpty()) {
            canvas.image(coverKey, artwork.x(), artwork.y(), artwork.width(), artwork.height());
        }
        borderRect(canvas, artwork, line);

        // 歌名 + 歌手/来源。
        const auto title = entry[QStringLiteral("title")].toString(QStringLiteral("未知曲目"));
        const auto artist = entry[QStringLiteral("artist")].toString();
        const auto provider = entry[QStringLiteral("provider")].toString();
        const auto providerName = model.providerLabel ? model.providerLabel(provider) : provider;
        const auto subtitle = artist.isEmpty() ? providerName : artist + QStringLiteral(" · ") + providerName;
        label(title, trackX, top + 7, 17, trackWidth, false,
              isSelected ? QStringLiteral("demibold") : QStringLiteral("regular"));
        label(subtitle, trackX, top + 32, 11, trackWidth, true);

        // 缓存音质直角标签（低对比浅底 + 细框）。
        const auto qualityId = entry[QStringLiteral("quality")].toString();
        const auto formatText = entry[QStringLiteral("format")].toString().toUpper();
        auto qualityName = model.qualityLabel ? model.qualityLabel(provider, qualityId) : qualityId;
        if (qualityName.isEmpty()) {
            qualityName = qualityId.isEmpty() ? QStringLiteral("标准") : qualityId;
        }
        if (!formatText.isEmpty() && !qualityName.contains(formatText, Qt::CaseInsensitive)) {
            qualityName += QStringLiteral(" · ") + formatText;
        }
        const QRectF qualityBadge(qualityX, top + 15, qualityWidth - 6, 24);
        canvas.fill(qualityBadge.x(), qualityBadge.y(), qualityBadge.width(), qualityBadge.height(),
                    isSelected ? inverse : selected);
        borderRect(canvas, qualityBadge, line);
        canvas.text(canvas.fit(qualityName, 11, qualityBadge.width() - 12, QStringLiteral("regular")),
                    qualityBadge.x() + 6, qualityBadge.y() + 5, 11, QStringLiteral("regular"), ink);

        // 单首缓存大小。
        const auto sizeText = formatBytes(entry[QStringLiteral("sizeBytes")].toInteger());
        label(sizeText, sizeX, top + 19, 12, sizeWidth, false, QStringLiteral("regular"));

        // 行主体点击切换多选；右侧 × 独立命中单条删除。
        canvas.hit(x + 4, top, removeX - x - 8, 55,
                   QStringLiteral("audio-cache:toggle:") + QString::number(index),
                   (isSelected ? QStringLiteral("取消选择 ") : QStringLiteral("选择 ")) + title);
        canvas.text(QStringLiteral("×"), removeX + 12, top + 16, 16, QStringLiteral("regular"), muted);
        canvas.hit(removeX, top + 6, removeWidth, 42,
                   QStringLiteral("audio-cache:delete:") + QString::number(index),
                   QStringLiteral("删除缓存 ") + title);

        canvas.fill(x, top + 55, width, 1, line);
    }

    if (model.loading && model.entries.isEmpty()) {
        label(QStringLiteral("正在读取本地音频缓存…"), x + 30, y + 476, 22, width - 60, false,
              QStringLiteral("demibold"));
    } else if (!model.available) {
        label(QStringLiteral("本地音频缓存暂不可用"), x + 30, y + 476, 22, width - 60, false,
              QStringLiteral("demibold"));
        label(QStringLiteral("请检查缓存目录写入权限或后台播放服务连接状态。"), x + 30, y + 520, 14,
              width - 60, true);
    } else if (model.entries.isEmpty()) {
        label(QStringLiteral("暂无本地音频缓存"), x + 30, y + 476, 24, width - 60, false,
              QStringLiteral("demibold"));
        label(QStringLiteral("播放远程歌曲时会自动边下边播并缓存到本地，便于下次秒开与离线聆听。"), x + 30,
              y + 523, 15, width - 60, true);
    }

    label(QStringLiteral("点击曲目行可多选删除；正在播放的曲目删除后将在切歌时回收文件。"), x, y + 768, 11,
          width * 0.65, true);
    label(QString::number(offset + (model.entries.isEmpty() ? 0 : 1)) + QStringLiteral("–") +
              QString::number(std::min(offset + VisibleRows, int(model.entries.size()))) +
              QStringLiteral(" / ") + QString::number(model.entries.size()) + QStringLiteral("  · 滚轮浏览"),
          x + width * 0.68, y + 768, 11, width * 0.32, true);
    if (!model.status.isEmpty()) {
        label(model.status, x, y + 800, 11, width, true);
    }
}
}
