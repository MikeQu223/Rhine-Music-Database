#include "WindowsBridgeProxy.h"
#include <QCoreApplication>
#include <QDebug>

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    using WindowsBridgeProxy::route;
    const QNetworkProxy direct(QNetworkProxy::NoProxy);
    const QNetworkProxy http(QNetworkProxy::HttpProxy, "127.0.0.1", 8080);
    const QNetworkProxy socks(QNetworkProxy::Socks5Proxy, "::1", 1080);
    const QJsonObject directReply{{"proxy", QString()}};
    if (route({direct}) != directReply || route({direct, http}) != directReply ||
        route({http, direct})["proxy"] != QStringLiteral("http://127.0.0.1:8080") ||
        route({socks})["proxy"] != QStringLiteral("socks5h://[::1]:1080")) {
        qCritical() << "System proxy order, bypass or address scheme was lost";
        return 1;
    }
    auto authenticated = http;
    authenticated.setUser("user");
    authenticated.setPassword("password");
    if (route({authenticated}) != route({http}) || !route({QNetworkProxy::FtpCachingProxy}).contains("error") ||
        !WindowsBridgeProxy::resolve(QUrl("file:///local")).contains("error") ||
        !WindowsBridgeProxy::resolve(QUrl("https://user:password@example.org")).contains("error")) {
        qCritical() << "Unexpected proxy credentials, unsupported proxy or invalid lookup";
        return 1;
    }
    return 0;
}
