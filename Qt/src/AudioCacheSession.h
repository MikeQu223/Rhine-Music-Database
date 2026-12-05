#pragma once

#include "storage/AudioCacheStore.h"

#include <QFile>
#include <QJsonObject>
#include <QMutex>
#include <QObject>
#include <QThread>
#include <QUrl>
#include <atomic>
#include <functional>
#include <memory>
#include <optional>

/**
 * 统一远程音频边下边播会话（支持多读端、稀疏块 Range 调度、后台缺口补全与完整原子落盘）。
 * 同时服务于 FFmpeg（AudioCacheDevice）与 Apple AVPlayer（LocalAudioCacheProxy）。
 */
class AudioCacheSession : public QObject {
    Q_OBJECT
  public:
    using AllowsUrl = std::function<bool(const QUrl &)>;

    struct Options {
        QUrl sourceUrl;
        AudioCacheMeta meta;
        std::shared_ptr<AudioCacheStore> store;
        AllowsUrl allowsUrl;
        // 插件声明的媒体 User-Agent；为空时保留 Qt 默认值。
        QString userAgent;
        bool persistToCache = true;
    };

    explicit AudioCacheSession(Options options, QObject *parent = nullptr);
    ~AudioCacheSession() override;

    /** 启动临时文件与后台网络线程。 */
    bool start();

    /** 停止下载并唤醒所有等待读端；未提交的临时文件将在销毁时清理。 */
    void cancel();

    /** 等待至少首段头部就绪（可供代理或播放器读取大小、格式与前段字节）。 */
    bool isReady() const;
    bool isBroken() const;
    bool isCancelled() const;
    bool isComplete() const;
    qint64 totalSize() const;
    QString contentType() const;
    QString detectedExtension() const;
    QString committedBlobPath() const;
    QJsonObject diagnosticState() const;

    /** 请求优先拉取指定偏移；若该偏移已在本地或正在临近范围内下载则忽略。 */
    void requestOffset(qint64 offset);

    /**
     * 请求优先拉取区间 [start, end]（end < start 表示开放区间到文件末尾）。
     * 若目标为有界小范围探测（<= 256 KiB）且主下载正在进行中，则走带外探测通道而不中止主下载流。
     */
    void requestRange(qint64 start, qint64 end = -1);

    /**
     * 阻塞读取 [offset, offset + maximum) 的数据（面向 QIODevice / FFmpeg 解码线程）。
     * 返回 0 表示 EOF，-1 表示出错或取消。
     */
    qint64 readBlocking(qint64 offset, char *buffer, qint64 maximum,
                        const std::atomic_bool *abortFlag = nullptr);

    /**
     * 非阻塞尝试读取 [offset, offset + maximum)（面向 LocalAudioCacheProxy 主线程事件循环）。
     * 返回 > 0 表示读到字节，0 表示 EOF，-2 表示暂未到达（已自动触发 Range 调度），-1 表示失败。
     */
    qint64 tryRead(qint64 offset, char *buffer, qint64 maximum, qint64 rangeEnd = -1);

  signals:
    /** 收到首批有效响应头与首块音频字节后发出（用于触发播放器起播）。 */
    void ready();
    /** 有新字节写入或流结束/失败时发出（用于唤醒非阻塞代理连接）。 */
    void dataAvailable();
    /** 传输状态变化（供诊断使用）。 */
    void transportChanged();
    /** 不可恢复失败时发出。 */
    void failed();
    /** 主动取消时发出（用于唤醒非阻塞代理连接）。 */
    void cancelled();
    /** 音源不适合缓存或暂存失败时，通知播放器绕过缓存。 */
    void cacheBypassRequested(bool playlist);
    /** 100% 下载并原子提交为正式本地缓存后发出。 */
    void committed(AudioCacheEntry entry);

  private:
    struct State;
    class Worker;

    qint64 readFromActiveFile(qint64 offset, char *buffer, qint64 maximum, const QString &path,
                              quint64 generation) const;
    void scheduleFetchLocked(qint64 start, qint64 end, bool &needsAux, bool &needsReposition);
    void notifyReady();
    void notifyData();
    void notifyTransport();
    void notifyFailed();
    void notifyCancelled();
    void notifyCacheBypass(bool playlist);
    void notifyCommitted(AudioCacheEntry entry);

    Options m_options;
    std::unique_ptr<State> m_state;
    mutable QMutex m_readerMutex;
    mutable QFile m_reader;
    mutable quint64 m_readerGeneration = 0;
    std::atomic_bool m_dataNotifyPending{false};
    QThread m_networkThread;
    Worker *m_worker = nullptr;
    QString m_stagingPath;
    bool m_started = false;
};
