#pragma once
#include <QtGlobal>
#include "MobileTarget.h"
#include <QHash>
#include <QJsonObject>
#include <QJsonArray>
#include <QLocalSocket>
#include <QObject>
#include <functional>
#ifdef Q_OS_WIN
#include <QElapsedTimer>
#include <QTimer>
#endif

/** 用户私有的本地连接；GUI 只保存服务快照，不持有解码器或服务进程。 */
class PlaybackConnection : public QObject {
    Q_OBJECT
  public:
    static constexpr int ProtocolVersion = 5;
    using Reply = std::function<void(QJsonObject, QString)>;
    explicit PlaybackConnection(QObject *parent = nullptr);
    ~PlaybackConnection() override;
    bool connectToService(const QString &endpoint, int timeoutMs = 1000);
#ifdef Q_OS_WIN
    bool isConnected() const;
    void enableRecovery(const QString &root, QJsonObject attachArguments, const QString &offlineDirectory);
    void markInterfaceReady();
#endif
    QJsonObject call(const QString &method, QJsonObject arguments = {}, int timeoutMs = 5000);
    void request(const QString &method, QJsonObject arguments, Reply reply);
    const QJsonObject &snapshot() const;
    QString error() const;
    static QString endpoint();
    static QString serviceExecutable();

  signals:
    void pluginRuntimeFailed(QString id, QString reason);
    void snapshotChanged();
    void activateRequested();
    void pluginPackageOpened(QString path);
    void quitRequested();
#ifdef Q_OS_LINUX
    /// 后台服务要求按新配置重建界面（图形后端切换）：
    /// 收到后界面进程应自行退出，但**不能**通知服务一起退出——服务要靠自己重新拉起新界面。
    void restartRequested();
#endif
    void disconnected();
    void storageInvalidated();
    void diagnosticEvent(QString event, QJsonObject values);
    void spectrumChanged(QJsonArray levels);

  private:
    void readMessages();
    void failPending(const QString &message);
    QLocalSocket m_socket;
    QByteArray m_buffer;
    QHash<QString, Reply> m_pending;
    QJsonObject m_snapshot;
    QString m_error;
    quint64 m_serial = 0;
#ifdef Q_OS_WIN
    void reconnect();
    void stopRecovery();
    QTimer m_reconnectTimer;
    QElapsedTimer m_launchWait;
    QElapsedTimer m_connectedTime;
    QStringList m_serviceArguments;
    QJsonObject m_attachArguments;
    int m_restartCount = 0;
    bool m_recovering = false;
    bool m_interfaceReady = false;
#endif
};

#if !RHINE_MOBILE
/**
 * 连接同一用户的唯一服务；没有运行时按需拉起后台 helper，
 * 并校验协议版本，避免新版界面连到旧版服务。
 */
bool connectPlaybackService(PlaybackConnection &connection, const QString &root, QString &error);
#endif
