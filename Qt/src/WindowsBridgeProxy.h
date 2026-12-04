#pragma once

#include <QJsonObject>
#include <QNetworkProxyFactory>
#include <QUrl>

namespace WindowsBridgeProxy {
// Preserve Windows' preference order, including a bypass or PAC DIRECT decision.
inline QJsonObject route(const QList<QNetworkProxy> &proxies) {
    for (const auto &proxy : proxies) {
        if (proxy.type() == QNetworkProxy::NoProxy) {
            return {{"proxy", QString()}};
        }
        const bool http = proxy.type() == QNetworkProxy::HttpProxy;
        if ((!http && proxy.type() != QNetworkProxy::Socks5Proxy) || proxy.hostName().isEmpty() ||
            !proxy.port()) {
            continue;
        }
        // Only the endpoint crosses the plugin boundary. System credentials stay in Windows.
        QUrl endpoint;
        endpoint.setScheme(http ? QStringLiteral("http") : QStringLiteral("socks5h"));
        endpoint.setHost(proxy.hostName());
        endpoint.setPort(proxy.port());
        if (endpoint.isValid() && !endpoint.host().isEmpty()) {
            return {{"proxy", endpoint.toString(QUrl::FullyEncoded)}};
        }
    }
    return {{"error", QStringLiteral("proxy.unsupported")}};
}

inline QJsonObject resolve(const QUrl &url) {
    if (!url.isValid() || url.host().isEmpty() || !url.userInfo().isEmpty() ||
        (url.scheme() != QStringLiteral("https") && url.scheme() != QStringLiteral("http"))) {
        return {{"error", QStringLiteral("proxy.invalid-url")}};
    }
    return route(QNetworkProxyFactory::systemProxyForQuery(QNetworkProxyQuery(url.adjusted(QUrl::RemoveFragment))));
}
}
