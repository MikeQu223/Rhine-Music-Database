#include "NativeHud.h"

#include "AudioCacheCard.h"
#include "DiscoverArtwork.h"
#include "ProviderRegistry.h"
#include <QPointer>
#include <algorithm>

namespace {
constexpr int AudioCacheThumbnailDimension = 128;

QString audioCacheOperationError(const QJsonObject &result) {
    const auto error = result[QStringLiteral("error")].toString();
    if (!error.isEmpty()) {
        return error;
    }
    if (!result[QStringLiteral("available")].toBool(false)) {
        return QStringLiteral("本地音频缓存服务暂不可用");
    }
    return {};
}
}

void NativeHud::refreshAudioCache() {
    audioCacheLoading = true;
    m_music->loadAudioCache([owner = QPointer(this)](QJsonObject result) {
        if (!owner) {
            return;
        }
        owner->audioCacheLoading = false;
        owner->audioCacheAvailable = result[QStringLiteral("available")].toBool(false);
        owner->audioCacheEntries = result[QStringLiteral("entries")].toArray();
        owner->audioCacheTotalBytes = result[QStringLiteral("totalBytes")].toInteger();
        owner->audioCacheLimitMiB =
            result[QStringLiteral("limitMiB")].toInteger(AudioCacheStore::DefaultLimitMiB);
        QSet<QString> validKeys;
        for (const auto &value : owner->audioCacheEntries) {
            validKeys.insert(value.toObject()[QStringLiteral("cacheKey")].toString());
        }
        owner->audioCacheSelected.intersect(validKeys);
        owner->audioCacheOffset = std::clamp(
            owner->audioCacheOffset, 0, AudioCacheCard::maximumOffset(int(owner->audioCacheEntries.size())));
        owner->m_host->invalidate();
    });
}

void NativeHud::audioCachePanel(double x, double y, double width) {
    if (!m_audioCacheArtwork) {
        m_audioCacheArtwork = new DiscoverArtwork(m_host, this, AudioCacheThumbnailDimension);
    }
    m_audioCacheArtwork->show(QStringLiteral("audio-cache:") + QString::number(audioCacheEntries.size()), {});
    audioCacheOffset =
        std::clamp(audioCacheOffset, 0, AudioCacheCard::maximumOffset(int(audioCacheEntries.size())));

    AudioCacheCard::Model model;
    model.bounds = {x, y, width, 836};
    model.entries = audioCacheEntries;
    model.selectedKeys = audioCacheSelected;
    model.totalBytes = audioCacheTotalBytes;
    model.limitMiB = audioCacheLimitMiB;
    model.offset = audioCacheOffset;
    model.loading = audioCacheLoading;
    model.available = audioCacheAvailable;
    model.dark = dark;
    model.status = audioCacheMessage;
    model.image = [this](QString url) {
        return m_audioCacheArtwork ? m_audioCacheArtwork->image(url) : QString();
    };
    model.qualityLabel = [](QString provider, QString quality) {
        const auto info = ProviderRegistry::instance().qualityDescription(provider, quality);
        auto title = info[QStringLiteral("title")].toString();
        if (title.isEmpty()) {
            title = ProviderRegistry::instance().qualityLabel(provider, quality, quality);
        }
        return title;
    };
    model.providerLabel = [](QString provider) { return ProviderRegistry::instance().name(provider); };

    AudioCacheCard::Canvas canvas;
    canvas.fill = [this](double left, double top, double w, double h, QJsonArray color) {
        fill(left, top, w, h, color);
    };
    canvas.text = [this](QString value, double left, double top, double size, QString weight,
                         QJsonArray color) { text(value, left, top, size, weight, 0, color); };
    canvas.fit = [this](QString value, double size, double w, QString weight) {
        return fit(value, size, w, weight);
    };
    canvas.hit = [this](double left, double top, double w, double h, QString route, QString label) {
        hit(left, top, w, h, route, label);
    };
    canvas.image = [this](QString key, double left, double top, double w, double h) {
        image(key, left, top, w, h);
    };

    if (m_responsive.compact()) {
        m_responsive.setAudioCache(model);
        return;
    }
    AudioCacheCard::paint(model, canvas);
}

void NativeHud::applyAudioCacheAction(const QString &value) {
    const auto command = value.mid(QStringLiteral("audio-cache:").size());
    if (command == QLatin1String("open")) {
        settingsReturnScroll = settingsScroll;
        audioCacheSelected.clear();
        audioCacheMessage.clear();
        audioCacheOffset = 0;
        openModal(QStringLiteral("audio-cache"));
        refreshAudioCache();
        return;
    }
    if (command == QLatin1String("back")) {
        openModal(QStringLiteral("settings"), true);
        settingsScroll = settingsReturnScroll;
        refreshStorageUsage();
        return;
    }
    if (modal != QLatin1String("audio-cache") || closing) {
        return;
    }
    if (command.startsWith(QLatin1String("toggle:"))) {
        bool ok = false;
        const int index = command.mid(7).toInt(&ok);
        if (ok && index >= 0 && index < audioCacheEntries.size()) {
            const auto key = audioCacheEntries.at(index).toObject()[QStringLiteral("cacheKey")].toString();
            if (!key.isEmpty()) {
                if (audioCacheSelected.contains(key)) {
                    audioCacheSelected.remove(key);
                } else {
                    audioCacheSelected.insert(key);
                }
                audioCacheMessage.clear();
                m_host->invalidate();
            }
        }
        return;
    }
    if (command == QLatin1String("select-all")) {
        if (audioCacheSelected.size() == audioCacheEntries.size() && !audioCacheEntries.isEmpty()) {
            audioCacheSelected.clear();
        } else {
            audioCacheSelected.clear();
            for (const auto &entry : audioCacheEntries) {
                const auto key = entry.toObject()[QStringLiteral("cacheKey")].toString();
                if (!key.isEmpty()) {
                    audioCacheSelected.insert(key);
                }
            }
        }
        audioCacheMessage.clear();
        m_host->invalidate();
        return;
    }
    if (command.startsWith(QLatin1String("delete:"))) {
        bool ok = false;
        const int index = command.mid(7).toInt(&ok);
        if (!ok || index < 0 || index >= audioCacheEntries.size()) {
            return;
        }
        const auto entry = audioCacheEntries.at(index).toObject();
        const auto key = entry[QStringLiteral("cacheKey")].toString();
        if (key.isEmpty()) {
            return;
        }
        audioCacheMessage = QStringLiteral("正在删除缓存…");
        m_host->invalidate();
        m_music->deleteAudioCache({key}, [owner = QPointer(this)](QJsonObject result) {
            if (!owner) {
                return;
            }
            if (const auto err = audioCacheOperationError(result); !err.isEmpty()) {
                owner->audioCacheMessage = QStringLiteral("删除失败：") + err;
                owner->m_host->invalidate();
                return;
            }
            const auto removed = result[QStringLiteral("removedCount")].toInteger();
            const auto freed = result[QStringLiteral("freedBytes")].toInteger();
            const auto deferred = result[QStringLiteral("deferredCount")].toInteger();
            owner->audioCacheMessage =
                deferred > 0 ? QStringLiteral("已移除 %1 首缓存（播放中文件将在切歌后回收）").arg(removed)
                             : QStringLiteral("已删除 %1 首缓存，释放 %2")
                                   .arg(removed)
                                   .arg(AudioCacheCard::formatBytes(freed));
            owner->refreshAudioCache();
        });
        return;
    }
    if (command == QLatin1String("delete-selected")) {
        if (audioCacheSelected.isEmpty()) {
            return;
        }
        const QStringList keys = audioCacheSelected.values();
        audioCacheMessage = QStringLiteral("正在批量删除所选缓存…");
        m_host->invalidate();
        m_music->deleteAudioCache(keys, [owner = QPointer(this)](QJsonObject result) {
            if (!owner) {
                return;
            }
            if (const auto err = audioCacheOperationError(result); !err.isEmpty()) {
                owner->audioCacheMessage = QStringLiteral("删除失败：") + err;
                owner->m_host->invalidate();
                return;
            }
            const auto removed = result[QStringLiteral("removedCount")].toInteger();
            const auto freed = result[QStringLiteral("freedBytes")].toInteger();
            const auto deferred = result[QStringLiteral("deferredCount")].toInteger();
            owner->audioCacheSelected.clear();
            owner->audioCacheMessage =
                deferred > 0 ? QStringLiteral("已删除 %1 首缓存（其中 %2 首将在切歌后回收文件）")
                                   .arg(removed)
                                   .arg(deferred)
                             : QStringLiteral("已删除 %1 首缓存，释放 %2")
                                   .arg(removed)
                                   .arg(AudioCacheCard::formatBytes(freed));
            owner->refreshAudioCache();
        });
        return;
    }
    if (command == QLatin1String("clear")) {
        if (audioCacheEntries.isEmpty()) {
            return;
        }
        audioCacheMessage = QStringLiteral("正在清空本地音频缓存…");
        m_host->invalidate();
        m_music->clearAudioCache([owner = QPointer(this)](QJsonObject result) {
            if (!owner) {
                return;
            }
            if (const auto err = audioCacheOperationError(result); !err.isEmpty()) {
                owner->audioCacheMessage = QStringLiteral("清空失败：") + err;
                owner->m_host->invalidate();
                return;
            }
            const auto removed = result[QStringLiteral("removedCount")].toInteger();
            const auto freed = result[QStringLiteral("freedBytes")].toInteger();
            owner->audioCacheSelected.clear();
            owner->audioCacheMessage = QStringLiteral("已清空 %1 首本地音频缓存，释放 %2")
                                           .arg(removed)
                                           .arg(AudioCacheCard::formatBytes(freed));
            owner->refreshAudioCache();
        });
        return;
    }
    if (command.startsWith(QLatin1String("limit:"))) {
        bool ok = false;
        const qint64 limitMiB = command.mid(6).toLongLong(&ok);
        if (!ok) {
            return;
        }
        m_music->setAudioCacheLimit(limitMiB, [owner = QPointer(this), limitMiB](QJsonObject result) {
            if (!owner) {
                return;
            }
            if (const auto err = audioCacheOperationError(result); !err.isEmpty()) {
                owner->audioCacheMessage = QStringLiteral("设置上限失败：") + err;
                owner->m_host->invalidate();
                return;
            }
            owner->audioCacheMessage =
                QStringLiteral("缓存上限已调整为 ") + AudioCacheCard::formatLimit(limitMiB);
            owner->refreshAudioCache();
        });
        return;
    }
}
