#pragma once

#include "AudioCacheSession.h"

#include <QHash>
#include <QObject>
#include <QTcpServer>
#include <QUrl>
#include <memory>

/**
 * 进程内本地回环 HTTP/1.1 Range 代理（仅监听 127.0.0.1 随机端口）。
 * 面向 Apple AVPlayer 提供标准 Range 206 流式读取，所有请求均校验每会话随机 Token。
 */
class LocalAudioCacheProxy : public QObject {
    Q_OBJECT
  public:
    explicit LocalAudioCacheProxy(QObject *parent = nullptr);
    ~LocalAudioCacheProxy() override;

    /** 按需启动本地回环监听。 */
    bool ensureStarted();
    quint16 port() const;

    /** 注册一个边下边播会话并返回带随机 Token 与扩展名的本地代理 URL。 */
    QUrl registerSession(std::shared_ptr<AudioCacheSession> session, const QString &extension,
                         QString *outToken = nullptr);

    /** 注销指定 Token，后续新连接将返回 403。 */
    void unregisterSession(const QString &token);

    /** 校验 URL 是否由本代理实例签发且 Token 当前有效。 */
    bool isAuthorizedUrl(const QUrl &url) const;

  private:
    class ClientConnection;
    void acceptConnections();

    QTcpServer m_server;
    QHash<QString, std::shared_ptr<AudioCacheSession>> m_sessions;
};
