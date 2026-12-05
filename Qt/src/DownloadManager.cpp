#include "DownloadManager.h"
#include "Host.h"
#include "ProviderRegistry.h"
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QNetworkRequest>
#if !defined(Q_OS_IOS)
#include <QProcess>
#endif
#include <QRegularExpression>
#include <QSaveFile>
#include <QUrl>
#include <QUuid>
#include <fileref.h>
#include <tag.h>
#include <tpropertymap.h>
#include <tlist.h>
#include <tstring.h>
#include <tvariant.h>
#include <algorithm>

namespace {
TagLib::String tagString(const QString &value) {
    return TagLib::String(value.toUtf8().constData(), TagLib::String::UTF8);
}
QString cleanExtension(QString value) {
    value = value.toLower().trimmed();
    if (value.startsWith('.')) value.remove(0, 1);
    return value;
}
bool matchesHost(const QString &host, const QJsonArray &values) {
    for (const auto &value : values) {
        const auto pattern = value.toString();
        if (pattern == host || (pattern.startsWith("*.") && host.endsWith(pattern.mid(1)))) return true;
    }
    return false;
}
bool allowsDownloadEndpoint(const QUrl &url, const QString &provider) {
    const auto media = ProviderRegistry::instance().mediaPolicy(provider);
    const auto httpAllowed = media["allowHttp"].toBool() || media["schemePolicy"].toString() == "http-or-https";
    const auto schemeAllowed = url.scheme() == "https" || (url.scheme() == "http" && httpAllowed);
    return schemeAllowed && (matchesHost(url.host(), media["hosts"].toArray()) ||
                             matchesHost(url.host(), media["alternativeHosts"].toArray()));
}
bool allowsCoverEndpoint(const QUrl &url, const QString &provider) {
    const auto media = ProviderRegistry::instance().mediaPolicy(provider);
    return (url.scheme() == "https" || (url.scheme() == "http" && media["allowHttp"].toBool())) &&
           matchesHost(url.host(), media["coverHosts"].toArray());
}
}

DownloadManager::DownloadManager(Host *host, QObject *parent) : QObject(parent), m_host(host) {}

QString DownloadManager::start(const QJsonArray &tracks, QString outputDirectory, QString quality,
                               QString format, bool includeLyrics) {
    if (tracks.isEmpty()) return {};
    QDir directory(outputDirectory);
    if (outputDirectory.isEmpty()) outputDirectory = QDir::homePath() + "/Downloads/Rhine Music";
    directory = QDir(outputDirectory);
    if (!directory.exists()) directory.mkpath(".");
    m_outputDirectory = directory.absolutePath();
    m_quality = quality.isEmpty() ? QStringLiteral("auto") : std::move(quality);
    m_format = format.isEmpty() ? QStringLiteral("source") : std::move(format);
    m_includeLyrics = includeLyrics;
    const auto batch = QUuid::createUuid().toString(QUuid::Id128);
    for (const auto &value : tracks) {
        const auto track = value.toObject();
        if (track["kind"] != "song" || track["id"].toString().isEmpty()) continue;
        const auto id = batch + "-" + QString::number(m_pending.size());
        m_jobs.append(QJsonObject{{"id", id}, {"title", track["title"]}, {"status", "queued"},
                                   {"progress", 0.0}, {"provider", track["provider"]}});
        m_pending.enqueue({id, track});
    }
    emit changed();
    if (m_activeId.isEmpty()) processNext();
    return batch;
}

QJsonArray DownloadManager::snapshot() const { return m_jobs; }

void DownloadManager::cancel(const QString &id) {
    if (!id.isEmpty() && id != m_activeId) return;
    if (m_reply) m_reply->abort();
    if (!m_activeId.isEmpty()) {
        setJob(m_activeId, "cancelled", 0, QStringLiteral("用户取消"));
        if (m_stageFile) {
            m_stageFile->cancelWriting();
            m_stageFile.reset();
        }
        QFile::remove(m_stagePath);
    }
    while (!m_pending.isEmpty()) {
        const auto pending = m_pending.dequeue();
        setJob(pending.jobId, "cancelled", 0, QStringLiteral("用户取消"));
    }
    m_activeId.clear();
    m_stagePath.clear();
    m_reply = nullptr;
    emit changed();
}

void DownloadManager::setJob(const QString &id, const QString &status, double progress,
                             const QString &error, const QString &path) {
    for (int index = 0; index < m_jobs.size(); ++index) {
        auto value = m_jobs[index].toObject();
        if (value["id"] != id) continue;
        value["status"] = status;
        if (progress >= 0) value["progress"] = progress;
        if (!error.isEmpty()) value["error"] = error;
        if (!path.isEmpty()) value["outputPath"] = path;
        m_jobs[index] = value;
        emit changed();
        return;
    }
}

void DownloadManager::processNext() {
    if (m_activeId.isEmpty() && !m_pending.isEmpty()) {
        const auto item = m_pending.dequeue();
        m_activeId = item.jobId;
        m_cover.clear();
        m_coverNotice.clear();
        m_lyrics.clear();
        m_source = {};
        setJob(item.jobId, "downloading", 0);
        resolveSource(item, false);
    }
}

void DownloadManager::resolveSource(const Item &item, bool fallback) {
    const auto provider = item.track["provider"].toString();
    const auto operation = fallback ? QStringLiteral("playback") : QStringLiteral("downloadSource");
    m_host->requestJson("/native/" + provider + "/" + operation,
                       QJsonObject{{"args", fallback ? QJsonArray{item.track, m_quality, false}
                                                        : QJsonArray{item.track, m_quality}},
                                   {"_bypassCache", true}},
                       [this, item, fallback](QJsonObject response, QString error) {
                           const auto body = response["body"].toObject();
                           const auto source = body["value"].toObject();
                           const auto restricted = source["trial"].toBool() ||
                                                   !source["restriction"].toString().trimmed().isEmpty();
                           if (!error.isEmpty() || body["code"].toInt(503) != 200 ||
                               source["url"].toString().isEmpty() || restricted) {
                               if (!fallback) {
                                   resolveSource(item, true);
                               } else {
                                   failItem(item, QStringLiteral("音源未提供可下载地址"));
                               }
                               return;
                           }
                           m_source = source;
                           downloadAudio(item);
                       });
}

void DownloadManager::downloadAudio(const Item &item) {
    setJob(item.jobId, "downloading", 0);
    const auto url = QUrl(m_source["url"].toString());
    if (!url.isValid() || !allowsDownloadEndpoint(url, item.track["provider"].toString())) {
        failItem(item, QStringLiteral("下载地址无效"));
        return;
    }
    const auto stageExtension = extensionOf(m_source, m_source["url"].toString());
    m_stagePath = QDir(m_outputDirectory).filePath("." + item.jobId + ".part." + stageExtension);
    m_stageFile = std::make_unique<QSaveFile>(m_stagePath);
    if (!m_stageFile->open(QIODevice::WriteOnly)) {
        m_stageFile.reset();
        failItem(item, QStringLiteral("音频文件写入失败"));
        return;
    }
    QNetworkRequest request(url);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                         QNetworkRequest::NoLessSafeRedirectPolicy);
    auto *reply = m_network.get(request);
    m_reply = reply;
    connect(reply, &QNetworkReply::readyRead, this, [this, reply] {
        const auto chunk = reply->readAll();
        if (!m_stageFile || m_stageFile->write(chunk) != chunk.size()) {
            reply->abort();
        }
    });
    connect(reply, &QNetworkReply::downloadProgress, this, [this, item](qint64 done, qint64 total) {
        setJob(item.jobId, "downloading", total > 0 ? double(done) / total : 0);
    });
    connect(reply, &QNetworkReply::finished, this, [this, item, reply] {
        if (m_activeId != item.jobId) {
            reply->deleteLater();
            return;
        }
        m_reply = nullptr;
        if (reply->error() != QNetworkReply::NoError ||
            !allowsDownloadEndpoint(reply->url(), item.track["provider"].toString()) ||
            QFileInfo(reply->url().path()).suffix().compare(QStringLiteral("m3u8"), Qt::CaseInsensitive) == 0 ||
            reply->header(QNetworkRequest::ContentTypeHeader).toString().contains("mpegurl", Qt::CaseInsensitive)) {
            const auto message = reply->errorString();
            reply->deleteLater();
            failItem(item, message.isEmpty() ? QStringLiteral("下载地址不是可直接保存的音频文件") : message);
            return;
        }
        const auto tail = reply->readAll();
        const bool written = m_stageFile && (tail.isEmpty() || m_stageFile->write(tail) == tail.size());
        reply->deleteLater();
        if (!written || !m_stageFile->commit()) {
            if (m_stageFile) m_stageFile->cancelWriting();
            m_stageFile.reset();
            failItem(item, QStringLiteral("音频文件写入失败"));
            return;
        }
        m_stageFile.reset();
        fetchLyrics(item);
    });
}

void DownloadManager::fetchLyrics(const Item &item) {
    if (!m_includeLyrics) {
        fetchCover(item);
        return;
    }
    setJob(item.jobId, "downloading", 0.8);
    const auto provider = item.track["provider"].toString();
    m_host->requestJson("/native/" + provider + "/lyrics", QJsonObject{{"args", QJsonArray{item.track}}},
                       [this, item](QJsonObject response, QString) {
                           const auto value = response["body"].toObject()["value"].toObject();
                           QStringList lines;
                           for (const auto &line : value["lines"].toArray()) {
                               const auto object = line.toObject();
                               const auto ms = object["startMs"].toInt();
                               lines.append(QString("[%1:%2.%3] %4")
                                                 .arg(ms / 60000, 2, 10, QLatin1Char('0'))
                                                 .arg((ms / 1000) % 60, 2, 10, QLatin1Char('0'))
                                                 .arg((ms % 1000) / 10, 2, 10, QLatin1Char('0'))
                                                 .arg(object["text"].toString()));
                           }
                           m_lyrics = lines.join('\n');
                           fetchCover(item);
                       });
}

void DownloadManager::fetchCover(const Item &item) {
    const auto url = QUrl(item.track["cover"].toString());
    if (!url.isValid() || !allowsCoverEndpoint(url, item.track["provider"].toString())) {
        m_coverNotice = QStringLiteral("封面下载失败，已完成音频导出");
        finishItem(item);
        return;
    }
    QNetworkRequest request(url);
    auto *reply = m_network.get(request);
    connect(reply, &QNetworkReply::finished, this, [this, item, reply] {
        if (reply->error() == QNetworkReply::NoError &&
            allowsCoverEndpoint(reply->url(), item.track["provider"].toString())) {
            m_cover = reply->readAll();
        } else {
            m_coverNotice = QStringLiteral("封面下载失败，已完成音频导出");
        }
        reply->deleteLater();
        finishItem(item);
    });
}

void DownloadManager::finishItem(const Item &item) {
    auto extension = extensionOf(m_source, m_source["url"].toString());
    if (m_format != "source") extension = cleanExtension(m_format);
    const auto directory = QDir(m_outputDirectory);
    const auto firstDestination = directory.filePath(safeName(item.track, extension));
    auto destination = firstDestination;
    const auto suffix = QStringLiteral(".") + extension;
    const auto stem = firstDestination.endsWith(suffix)
                          ? firstDestination.left(firstDestination.size() - suffix.size())
                          : firstDestination;
    for (int serial = 2; QFileInfo::exists(destination); ++serial) {
        destination = stem + QStringLiteral(" (") + QString::number(serial) + QStringLiteral(")") + suffix;
    }
    QString encoded = m_stagePath;
    if (m_format != "source" && cleanExtension(extensionOf(m_source, m_source["url"].toString())) != extension) {
#if defined(Q_OS_IOS)
        failItem(item, QStringLiteral("移动端不支持格式转换"));
        return;
#else
        setJob(item.jobId, "encoding", 0.85);
        encoded = QDir(m_outputDirectory).filePath("." + item.jobId + ".encode." + extension);
        QProcess process;
        process.start("ffmpeg", {"-y", "-i", m_stagePath, "-vn", encoded});
        if (!process.waitForFinished(-1) || process.exitCode() != 0 || !QFileInfo::exists(encoded)) {
            QFile::remove(encoded);
            failItem(item, QStringLiteral("未找到可用的 FFmpeg 编码器"));
            return;
        }
#endif
    }
    if (QStringList{"mp3", "flac", "m4a"}.contains(extension)) {
        writeTags(encoded, item.track, {}, m_cover);
    }
    if (m_includeLyrics && !m_lyrics.isEmpty()) {
        const QFileInfo audio(destination);
        const auto lrcPath = QDir(audio.absolutePath()).filePath(audio.completeBaseName() + ".lrc");
        QFile lrc(lrcPath);
        if (lrc.open(QIODevice::WriteOnly)) lrc.write(m_lyrics.toUtf8());
    }
    if (encoded != destination && !QFile::rename(encoded, destination)) {
        QFile::remove(destination);
        if (!QFile::rename(encoded, destination)) {
            failItem(item, QStringLiteral("导出文件提交失败"));
            return;
        }
    }
    QFile::remove(m_stagePath);
    setJob(item.jobId, "completed", 1, m_coverNotice, destination);
    m_activeId.clear();
    m_stagePath.clear();
    processNext();
}

void DownloadManager::failItem(const Item &item, QString message) {
    if (m_stageFile) {
        m_stageFile->cancelWriting();
        m_stageFile.reset();
    }
    QFile::remove(m_stagePath);
    setJob(item.jobId, "failed", 0, std::move(message));
    m_activeId.clear();
    m_stagePath.clear();
    m_reply = nullptr;
    processNext();
}

QString DownloadManager::safeName(const QJsonObject &track, const QString &extension) {
    auto value = track["artist"].toString() + " - " + track["title"].toString();
    value.replace(QRegularExpression("[\\/:*?\"<>|\\x00-\\x1F]"), "_");
    value = value.trimmed();
    if (value.isEmpty()) value = "Rhine Download";
    return value.left(180) + "." + extension;
}

QString DownloadManager::extensionOf(const QJsonObject &source, const QString &url) {
    auto extension = cleanExtension(source["format"].toString());
    if (!QRegularExpression("^[a-z0-9]{1,8}$").match(extension).hasMatch()) extension.clear();
    if (extension.isEmpty()) extension = cleanExtension(QFileInfo(QUrl(url).path()).suffix());
    if (!QRegularExpression("^[a-z0-9]{1,8}$").match(extension).hasMatch()) extension.clear();
    return extension.isEmpty() ? QStringLiteral("bin") : extension;
}

QString DownloadManager::mimeOf(const QByteArray &bytes) {
    if (bytes.startsWith("\x89PNG")) return "image/png";
    if (bytes.startsWith("\xFF\xD8")) return "image/jpeg";
    if (bytes.startsWith("RIFF")) return "image/webp";
    return "application/octet-stream";
}

bool DownloadManager::writeTags(const QString &path, const QJsonObject &track, const QString &lyrics,
                                const QByteArray &cover) {
    TagLib::FileRef file(path.toUtf8().constData(), true, TagLib::AudioProperties::Average);
    if (file.isNull() || !file.file()->isValid()) return false;
    if (auto *tag = file.tag()) {
        tag->setTitle(tagString(track["title"].toString()));
        tag->setArtist(tagString(track["artist"].toString()));
        tag->setAlbum(tagString(track["album"].toString()));
    }
    auto properties = file.file()->properties();
    if (!lyrics.isEmpty()) {
        TagLib::StringList values;
        values.append(tagString(lyrics));
        properties.replace("LYRICS", values);
    } else {
        properties.erase("LYRICS");
    }
    file.file()->setProperties(properties);
    if (!cover.isEmpty()) {
        TagLib::VariantMap picture;
        picture.insert("data", TagLib::ByteVector(cover.constData(), static_cast<unsigned int>(cover.size())));
        picture.insert("mimeType", tagString(mimeOf(cover)));
        picture.insert("pictureType", TagLib::String("Front Cover"));
        TagLib::List<TagLib::VariantMap> pictures;
        pictures.append(picture);
        file.file()->setComplexProperties("PICTURE", pictures);
    }
    return file.save();
}
