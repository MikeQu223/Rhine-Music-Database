#pragma once

#include "AudioCacheSession.h"

#include <QIODevice>
#include <atomic>
#include <memory>

/** 面向 FFmpeg / QMediaPlayer 的 QIODevice 适配器，直接读取 AudioCacheSession 稀疏缓存。 */
class AudioCacheDevice : public QIODevice {
    Q_OBJECT
  public:
    explicit AudioCacheDevice(std::shared_ptr<AudioCacheSession> session, QObject *parent = nullptr);
    ~AudioCacheDevice() override;

    void cancel();
    bool isSequential() const override;
    qint64 size() const override;
    qint64 pos() const override;
    bool seek(qint64 position) override;
    bool atEnd() const override;
    qint64 bytesAvailable() const override;

  protected:
    qint64 readData(char *data, qint64 maximum) override;
    qint64 writeData(const char *, qint64) override;

  private:
    std::shared_ptr<AudioCacheSession> m_session;
    std::atomic_bool m_aborted{false};
    qint64 m_cursor = 0;
};
