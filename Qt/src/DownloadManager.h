#pragma once

#include <QJsonArray>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QSaveFile>
#include <QObject>
#include <QQueue>
#include <memory>

class Host;

/** 桌面下载任务的唯一实现；凭据、音源解析和网络传输都留在后台播放服务。 */
class DownloadManager final : public QObject {
    Q_OBJECT
  public:
    explicit DownloadManager(Host *host, QObject *parent = nullptr);

    QString start(const QJsonArray &tracks, QString outputDirectory, QString quality,
                  QString format, bool includeLyrics = true);
    QJsonArray snapshot() const;
    void cancel(const QString &id = {});

  signals:
    void changed();

  private:
    struct Item {
        QString jobId;
        QJsonObject track;
    };
    Host *m_host;
    QNetworkAccessManager m_network;
    QQueue<Item> m_pending;
    QJsonArray m_jobs;
    QString m_outputDirectory;
    QString m_quality;
    QString m_format;
    bool m_includeLyrics = true;
    QString m_activeId;
    QString m_stagePath;
    std::unique_ptr<QSaveFile> m_stageFile;
    QNetworkReply *m_reply = nullptr;
    QByteArray m_cover;
    QString m_coverNotice;
    QString m_lyrics;
    QJsonObject m_source;

    void processNext();
    void resolveSource(const Item &item, bool fallback);
    void downloadAudio(const Item &item);
    void fetchLyrics(const Item &item);
    void fetchCover(const Item &item);
    void finishItem(const Item &item);
    void failItem(const Item &item, QString message);
    void setJob(const QString &id, const QString &status, double progress = -1,
                const QString &error = {}, const QString &path = {});
    static QString safeName(const QJsonObject &track, const QString &extension);
    static QString extensionOf(const QJsonObject &source, const QString &url);
    static QString mimeOf(const QByteArray &bytes);
    static bool writeTags(const QString &path, const QJsonObject &track, const QString &lyrics,
                          const QByteArray &cover);
};
