#pragma once

#include <QCache>
#include <QImage>
#include <QJsonObject>
#include <QList>
#include <QStringList>
#include <condition_variable>
#include <mutex>
#include <thread>

class Glyphs;

// CPU-side mip chains only. The owner of the registered application fonts must outlive this cache.
class DiscLabelCache {
  public:
    explicit DiscLabelCache(const Glyphs &rendererGlyphs);
    ~DiscLabelCache();
    void prefetch(const QList<QJsonObject> &items);
    QList<QImage> lookup(const QStringList &revision);
    static QStringList revision(const QJsonObject &item);
    static QList<QImage> buildMips(Glyphs &glyphs, const QJsonObject &item);

  private:
    struct Request {
        QStringList revision;
        QJsonObject item;
    };
    void run(Glyphs &glyphs);

    std::mutex mutex;
    std::condition_variable changed;
    QList<Request> pending;
    QStringList activeRevision;
    bool activeWanted = false;
    bool stopping = false;
    // Every 512 x 220 RGBA8 label costs about 587 KiB including mips.
    QCache<QStringList, QList<QImage>> ready{24};
    std::thread worker;
};
