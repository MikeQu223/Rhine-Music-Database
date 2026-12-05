#include "Host.h"
#include "AppStorage.h"
#include "PluginInstaller.h"
#include "PluginMarketRelease.h"
#include "PluginTestPackage.h"
#include "ProviderRegistry.h"
#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QUrl>
#include <QElapsedTimer>
#include <QJsonArray>
#include <QThread>

#ifdef Q_OS_IOS
bool runIOSBridgeChecks(const QString &root);
#endif

namespace {
bool waitFor(const std::function<bool()> &ready) {
    QElapsedTimer elapsed;
    elapsed.start();
    while (!ready() && elapsed.elapsed() < 2000) {
        QCoreApplication::processEvents();
        QThread::msleep(1);
    }
    return ready();
}
QJsonObject marketAsset(const QString &name, const QByteArray &bytes) {
    const auto digest = QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex();
    QUrl download;
    download.setPath(name);
    return {{"name", name},
            {"size", bytes.size()},
            {"digest", "sha256:" + QString::fromLatin1(digest)},
            {"download_url", download.toString(QUrl::FullyEncoded)}};
}

bool checkMarketReleaseCompatibility() {
    using namespace PluginMarketRelease;
    const QJsonArray assets{QJsonObject{{"name", "fixture-1.0.0.rhineplugin"}}};
    const QJsonObject latest{{"tag_name", "v2.0.0"}, {"assets", assets},
                             {"body", "Minimum client version: v2.0.0\r\n\r\nSDK commit: fixture"}};
    const QJsonObject proxyLatest{{"tag", "v2.0.0"}, {"files", assets}, {"body", latest["body"]}};
    const auto historical = [&assets](const QString &tag, const QString &body) {
        return QJsonObject{{"tag_name", tag}, {"body", body}, {"assets", assets}};
    };
    auto withoutPackage = historical("v1.15.0", "Minimum client version: v1.3.25");
    withoutPackage["assets"] = QJsonArray{QJsonObject{{"name", "index.json"}}};
    const auto hasPackage = [&assets](const QJsonObject &release) {
        return release["assets"].toArray() == assets;
    };
    auto draft = historical("v1.12.0", "Minimum client version: v1.3.25");
    draft["draft"] = true;
    auto prerelease = historical("v1.11.0", "Minimum client version: v1.3.25");
    prerelease["prerelease"] = true;
    const QJsonArray history{
        historical("v1.9.0", "Minimum client version: v1.3.25"),
        historical("v1.13.0", "Unrecognized release note"),
        historical("v1.14.0", "Minimum client version: v1.4.1"),
        historical("v1.10.0", "Client version: v1.4.0"),
        historical("v3.0.0", "Minimum client version: v1.4.0"),
        prerelease,
        draft,
        withoutPackage,
    };
    const auto v140 = version("1.4.0");
    const auto latestRelease = version(latestTag(latest));
    const QJsonObject firstRelease{{"tag", "v1.0.0"}, {"body", "SDK commit: fixture"}};
    const bool ok = latestTag(latest) == "v2.0.0" && latestTag(proxyLatest) == "v2.0.0" &&
                    latestAssets(latest).toArray() == assets && latestAssets(proxyLatest).toArray() == assets &&
                    canUseLatest(latest, version("2.0.1"), true) &&
                    canUseLatest(latest, version("2.0.0"), true) &&
                    !canUseLatest(latest, v140, true) &&
                    canUseLatest(latest, version("1.4.0-dev"), true) &&
                    canUseLatest(latest, version({}), true) &&
                    newestCompatible(history, v140, latestRelease, true, hasPackage)["tag_name"] == "v1.10.0" &&
                    newestCompatible(history, version("1.3.24"), latestRelease, true, hasPackage).isEmpty() &&
                    canUseLatest(firstRelease, version("1.3.25"), true) &&
                    !canUseLatest(firstRelease, version("1.3.24"), true) &&
                    !canUseLatest(firstRelease, version("1.3.25"), false);
    if (!ok) {
        qCritical() << "Marketplace release compatibility selection failed";
    }
    return ok;
}

bool checkLocalPluginPackage(Host &host) {
    QTemporaryDir temporary;
    if (!temporary.isValid()) {
        return false;
    }
    const auto id = QStringLiteral("native-zip-fixture");
    const auto directory = AppStorage::dataDirectory() + "/plugins/" + id;
    const auto packagePath = temporary.filePath(id + "-1.0.0.rhineplugin");
    const QByteArray javascript = "module.exports = { create() { return { dispatchNative() {} }; } };\n";
    QJsonObject manifest{{"schemaVersion", 2},
                         {"apiVersion", "2.0"},
                         {"id", id},
                         {"version", "1.0.0"},
                         {"requiresHost", ">=9999.0.0"},
                         {"requiresClient", "=9999.0.0"},
                         {"display", QJsonObject{{"name", "Offline ZIP"}, {"label", "ZIP"}, {"detail", ""}}},
                         {"capabilities", QJsonObject{{"search", true}}}};
    const auto write = [&] {
        return PluginTestPackage::write(packagePath, PluginTestPackage::encode(manifest, javascript));
    };
    QString failure;
    QJsonObject preview;
    QObject notifier;
    QObject::connect(&host, &Host::pluginInstallConfirmation, &notifier,
                     [&](QJsonObject prepared) { preview = std::move(prepared); });
    QObject::connect(&host, &Host::pluginInstallFinished, &notifier,
                     [&](const QString &error) { failure = error; });
    const auto folder = temporary.filePath("folder");
    const auto folderWithPackageSuffix = temporary.filePath("folder.rhineplugin");
    if (!QDir().mkpath(folder) || !QDir().mkpath(folderWithPackageSuffix) ||
        host.importPluginPackage(QUrl::fromLocalFile(folder)).isEmpty() ||
        host.importPluginPackage(QUrl::fromLocalFile(folderWithPackageSuffix)).isEmpty() ||
        host.pluginInstallPending()) {
        qCritical() << "Local plugin import did not reject directories";
        return false;
    }

    const auto url = QUrl::fromLocalFile(packagePath);
    if (!write() || !host.importPluginPackage(url).isEmpty() ||
        !waitFor([&] { return !failure.isEmpty(); }) || !failure.contains("9999.0.0") ||
        QFileInfo::exists(directory)) {
        qCritical() << "Incompatible ZIP was not rejected before confirmation" << failure;
        return false;
    }
    const auto client = PluginInstaller::clientVersion();
    manifest.remove("requiresHost");
    manifest["requiresClient"] = client.isEmpty() ? QStringLiteral("=9999.0.0") : "=" + client;
    failure.clear();
    if (!write() || !host.importPluginPackage(url).isEmpty() ||
        !waitFor([&] { return !preview.isEmpty(); }) || preview["format"] != "zip" ||
        QFileInfo::exists(directory)) {
        qCritical() << "Offline ZIP did not reach confirmation" << failure;
        return false;
    }
    host.cancelPluginInstall();
    if (host.pluginInstallPending() || QFileInfo::exists(directory)) {
        return false;
    }
    preview = {};
    if (!host.importPluginPackage(url).isEmpty() || !waitFor([&] { return !preview.isEmpty(); })) {
        return false;
    }
    host.confirmPluginInstall();
    bool ok = waitFor([&] { return !host.pluginInstallPending(); }) && failure.isEmpty() &&
              host.pluginEnabled(id) && QFileInfo::exists(directory + "/plugin.cjs");
    const auto localManifest = directory + "/manifest.json";
    const auto read = [](const QString &path) {
        QFile file(path);
        return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray();
    };
    const auto localBytes = read(localManifest);
    const auto archive = read(packagePath);
    const auto listing = marketAsset(QFileInfo(packagePath).fileName(), archive);
    const auto indexPath = temporary.filePath("files.json");
    ok &= PluginTestPackage::write(
        indexPath, QJsonDocument(QJsonObject{{"body", "Minimum client version: v0.0.0"}, {"files", QJsonArray{listing}}}).toJson());
    ok &= host.uninstallPlugin(id).isEmpty();
    preview = {};
    qputenv("RHINE_PLUGIN_MARKETPLACE_URL", QUrl::fromLocalFile(indexPath).toString().toUtf8());
    host.refreshPluginMarketplace();
    const auto marketError = host.installMarketplacePlugin(id);
    qunsetenv("RHINE_PLUGIN_MARKETPLACE_URL");
    ok &= marketError.isEmpty() && waitFor([&] { return !preview.isEmpty(); });
    ok &= preview["format"] == "zip" && preview["origin"] == "插件市场";
    host.confirmPluginInstall();
    ok &= waitFor([&] { return !host.pluginInstallPending(); }) && failure.isEmpty() &&
          host.pluginEnabled(id) && localBytes == read(localManifest) && javascript == read(directory + "/plugin.cjs");
    // 模拟原版本已经改名，进程在候选提交前退出。
    QDir pluginRoot(AppStorage::dataDirectory() + "/plugins");
    const auto backup = ".backup-" + id;
    QFile journal(pluginRoot.filePath(".install-transaction.json"));
    const QJsonObject interrupted{{"id", id}, {"hadPlugin", true}, {"hadBackup", false}};
    ok &= pluginRoot.rename(id, backup) && journal.open(QIODevice::WriteOnly) &&
          journal.write(QJsonDocument(interrupted).toJson()) > 0;
    journal.close();
    ok &= PluginInstaller::recover(pluginRoot.path()).isEmpty() &&
          !journal.exists() && javascript == read(directory + "/plugin.cjs");
    QFile installed(localManifest);
    manifest = QJsonDocument::fromJson(localBytes).object();
    manifest["requiresHost"] = ">=9999.0.0";
    ok &= installed.open(QIODevice::WriteOnly | QIODevice::Truncate) &&
          installed.write(QJsonDocument(manifest).toJson()) > 0;
    installed.close();
    host.reloadPlugins();
    ok &= !host.pluginEnabled(id) && QFileInfo::exists(localManifest) &&
          host.pluginDetail(id)["compatibilityProblem"].toString().contains("9999.0.0");
    ok &= host.uninstallPlugin(id).isEmpty();
    if (!ok) {
        qCritical() << "Offline ZIP install or revalidation failed" << failure;
    }
    return ok;
}

}

/** 不创建脚本引擎，验证原生业务可直接使用缓存、账号代数、封面和官方播放边界。 */
bool runNativeHostChecks(const QString &root) {
    Host host(root, true);
    int requests = 0;
    host.fixture = [&](QString, QJsonObject parameters) {
        ++requests;
        return QJsonObject{{"body", QJsonObject{{"code", 200}, {"query", parameters["keywords"]}}}};
    };
    int replies = 0;
    bool ok = checkMarketReleaseCompatibility();
    // descriptor 在桥启动前加载；core-only 时仍保留 siren/local。
    const auto &registry = ProviderRegistry::instance();
    ok &= registry.contains("siren") && registry.contains("local");
    ok &= registry.sessionLabel("siren") == "MONSTER SIREN";
    ok &= registry.columns("siren").size() == 5;
    ok &= registry.qualityOptions("siren").size() == 1;
    for (const auto &id : registry.ids()) {
        if (id == "local" || id == "siren") {
            continue;
        }
        ok &= !registry.name(id).isEmpty();
        ok &= !registry.columns(id).isEmpty();
        ok &= registry.maxQueryLength(id) > 0;
    }
    QTemporaryDir emptyRoot;
    ProviderRegistry::instance().load(emptyRoot.path());
    ok &= ProviderRegistry::instance().ids() == QStringList{"siren", "local"};
    ok &= ProviderRegistry::instance().defaultId().isEmpty();
    ok &= ProviderRegistry::instance().fallbackId() == "siren";
    ProviderRegistry::instance().load(root);
#ifdef Q_OS_MACOS
    ok &= Host::isPreferenceKey("menu-bar-layout");
    ok &= Host::isPreferenceKey("menu-bar-lyrics-translation");
#endif

    // 插件市场：本地 file:// 索引、下载、安装与启用/禁用。
    QTemporaryDir market;
    ok &= market.isValid();
    const QJsonObject fixtureManifest{
        {"schemaVersion", 2},
        {"apiVersion", "2.0"},
        {"id", "fixture"},
        {"display", QJsonObject{{"name", "Fixture"}}},
        {"capabilities", QJsonObject{{"search", true}}},
    };
    const QByteArray javascript = "module.exports = { create() { return { dispatchNative() {} }; } };\n";
    const auto indexPath = market.filePath("files.json");
    const auto writeMarket = [&](const QString &version, const QByteArray &script, bool badDigest = false) {
        auto manifest = fixtureManifest;
        manifest["version"] = version;
        const auto name = "fixture-" + version + ".rhineplugin";
        const auto bytes = PluginTestPackage::encode(manifest, script);
        auto listing = marketAsset(name, bytes);
        if (badDigest) {
            listing["digest"] = "sha256:" + QString(64, '0');
        }
        const QJsonArray files{listing, QJsonObject{{"name", "index.json"}}};
        return PluginTestPackage::write(market.filePath(name), bytes) &&
               PluginTestPackage::write(indexPath, QJsonDocument(QJsonObject{{"body", "Minimum client version: v0.0.0"}, {"files", files}}).toJson());
    };
    ok &= writeMarket("1.0.0", javascript);
    qputenv("RHINE_PLUGIN_MARKETPLACE_URL", QUrl::fromLocalFile(indexPath).toString().toUtf8());
    Host marketplaceHost(root, true);
    int pluginReloads = 0;
    QString marketInstallError;
    QJsonObject installPreview;
    QObject::connect(&marketplaceHost, &Host::pluginInstallConfirmation,
                     [&installPreview](QJsonObject preview) { installPreview = std::move(preview); });
    QObject::connect(&marketplaceHost, &Host::pluginInstallFinished,
                     [&marketInstallError](const QString &error) { marketInstallError = error; });
    QObject::connect(&marketplaceHost, &Host::pluginsReloaded, [&] { ++pluginReloads; });
    marketplaceHost.refreshPluginMarketplace();
    ok &= waitFor([&] {
        const auto state = marketplaceHost.pluginMarketplaceState();
        return !state["loading"].toBool() && state["plugins"].toArray().size() == 1;
    });
    ok &= marketplaceHost.installMarketplacePlugin("fixture").isEmpty();
    ok &= waitFor([&] { return !installPreview.isEmpty(); });
    ok &= installPreview["action"] == "新安装";
    ok &= !QFile::exists(AppStorage::dataDirectory() + "/plugins/fixture/plugin.cjs");
    marketplaceHost.confirmPluginInstall();
    ok &= waitFor(
        [&] { return marketplaceHost.pluginMarketplaceState()["status"].toString().startsWith("已安装"); });
    ok &= QFile::exists(AppStorage::dataDirectory() + "/plugins/fixture/plugin.cjs");
    if (pluginReloads != 1) {
        qCritical() << "Marketplace install reload count" << pluginReloads << marketInstallError
                    << marketplaceHost.pluginMarketplaceState()["status"].toString();
        ok = false;
    }
    ok &= marketplaceHost.pluginEnabled("fixture");
    marketplaceHost.setPluginEnabled("fixture", false);
    ok &= !marketplaceHost.pluginEnabled("fixture");
    ok &= !ProviderRegistry::instance().contains("fixture");
    marketplaceHost.setPluginEnabled("fixture", true);
    ok &= ProviderRegistry::instance().contains("fixture");
    ok &= writeMarket("2.0.0", javascript);
    marketplaceHost.checkPluginUpdates();
    ok &= waitFor([&] { return !marketplaceHost.pluginMarketplaceState()["loading"].toBool(); });
    const auto beforeUpdate = marketplaceHost.pluginMarketplaceState();
    bool managerDetectedUpdate = false;
    for (const auto &entry : marketplaceHost.pluginManagerState()) {
        if (entry.toObject()["id"].toString() == "fixture") {
            managerDetectedUpdate = entry.toObject()["updateAvailable"].toBool();
            break;
        }
    }
    if (beforeUpdate["updatesAvailable"].toInt() != 1 || !managerDetectedUpdate) {
        qCritical() << "Plugin update was not detected" << beforeUpdate["status"].toString()
                    << beforeUpdate["updatesAvailable"].toInt();
        ok = false;
    }
    installPreview = {};
    ok &= marketplaceHost.installMarketplacePlugin("fixture").isEmpty();
    ok &= waitFor([&] { return !installPreview.isEmpty(); });
    ok &= installPreview["action"] == "升级";
    marketplaceHost.confirmPluginInstall();
    ok &= waitFor([&] {
        return marketplaceHost.pluginMarketplaceState()["status"].toString().startsWith("已安装") &&
               ProviderRegistry::instance().manifest("fixture")["version"].toString() == "2.0.0";
    });
    if (pluginReloads != 4) {
        qCritical() << "Marketplace update reload count" << pluginReloads << marketInstallError
                    << marketplaceHost.pluginMarketplaceState()["status"].toString();
        ok = false;
    }
    {
        ok &= writeMarket("2.0.0", javascript, true);
        marketplaceHost.refreshPluginMarketplace();
        installPreview = {};
        marketInstallError.clear();
        ok &= marketplaceHost.installMarketplacePlugin("fixture").isEmpty();
        ok &= waitFor([&] { return !marketInstallError.isEmpty(); });
        ok &= marketInstallError.contains("SHA-256") && installPreview.isEmpty();
        ok &= ProviderRegistry::instance().manifest("fixture")["version"] == "2.0.0";

        ok &= writeMarket("2.0.0", "module.exports = { create() { throw Error('fixture failure'); } };\n");
        marketplaceHost.refreshPluginMarketplace();
        installPreview = {};
        ok &= marketplaceHost.installMarketplacePlugin("fixture").isEmpty();
        ok &= waitFor([&] { return !installPreview.isEmpty(); });
        ok &= installPreview["action"] == "覆盖安装";
        QString installError;
        const auto connection = QObject::connect(&marketplaceHost, &Host::pluginInstallFinished,
                                                 [&installError](QString error) { installError = error; });
        marketplaceHost.confirmPluginInstall();
        ok &= waitFor([&] { return !installError.isEmpty(); });
        QObject::disconnect(connection);
        QFile current(AppStorage::dataDirectory() + "/plugins/fixture/plugin.cjs");
        ok &= current.open(QIODevice::ReadOnly) && !current.readAll().contains("fixture failure");
        ok &= ProviderRegistry::instance().manifest("fixture")["version"] == "2.0.0";
    }
    qInfo() << "market re-enabled" << ok << ProviderRegistry::instance().contains("fixture");
    qunsetenv("RHINE_PLUGIN_MARKETPLACE_URL");
    QDir(AppStorage::dataDirectory() + "/plugins/.backup-fixture").removeRecursively();
    QDir(AppStorage::dataDirectory() + "/plugins/fixture").removeRecursively();
    marketplaceHost.reloadPlugins();
    ok &= checkLocalPluginPackage(marketplaceHost);
#ifdef Q_OS_IOS
    ok &= runIOSBridgeChecks(root);
#endif
    const auto receive = [&](QJsonObject response, QString error) {
        ++replies;
        ok &= error.isEmpty() && response["body"].toObject()["query"] == "native" &&
              response["_epoch"].toInt() == host.epoch;
    };
    host.requestJson("/native/siren/search", {{"keywords", "native"}}, receive);
    host.requestJson("/native/siren/search", {{"keywords", "native"}}, receive);
    ok &= waitFor([&] { return replies == 2; }) && requests == 1;
    host.requestJson("/native/siren/search", {{"keywords", "native"}}, receive);
    ok &= waitFor([&] { return replies == 3; }) && requests == 1;

    const auto originalEpoch = host.epoch;
    bool staleReceived = false;
    host.requestJson("/login/qr/check", {}, [&](QJsonObject response, QString error) {
        staleReceived = error.isEmpty() && response["_epoch"].toInt() == originalEpoch &&
                        response["_epoch"].toInt() != host.epoch;
    });
    host.logout();
    ok &= waitFor([&] { return staleReceived; });

    // v2 凭据原样保存；旧扁平 jar 的迁移映射由插件 manifest 声明。
    const QJsonObject credentials{{"version", 2},
                                  {"providers", QJsonObject{{"alpha", QJsonObject{{"cookies", QJsonObject{{"a", "1"}}}}}}}};
    ok &= Host::storageCredential(credentials) == credentials;
    const auto migrated = Host::migrateCredential(credentials);
    ok &= migrated["version"].toInt() == 2 && migrated["providers"].isObject();
    const bool idempotent = Host::migrateCredential(migrated) == migrated;
    ok &= idempotent;

    // Cookie 按 provider 写入不同切片；旧代数的响应不能覆盖新登录。
    const auto available = ProviderRegistry::instance().ids();
    if (available.size() >= 2) {
        const auto first = available.at(0);
        const auto second = available.at(1);
        Host scoped(root, true);
        scoped.setProvider(first);
        scoped.acceptCookies(R"(["alpha=one; Path=/"])", scoped.epoch, {}, first);
        scoped.setProvider(second);
        scoped.acceptCookies(R"(["beta=two; Path=/"])", scoped.epoch, {}, second);
        const auto firstCookies = Host::credentialCookies(scoped.credentials, first);
        const auto secondCookies = Host::credentialCookies(scoped.credentials, second);
        ok &= firstCookies["alpha"].toString() == "one" && !firstCookies.contains("beta");
        ok &= secondCookies["beta"].toString() == "two" && !secondCookies.contains("alpha");
        const auto staleEpoch = scoped.epoch;
        scoped.bumpEpoch();
        ok &= scoped.epoch == staleEpoch + 1;
        scoped.acceptCookies(R"(["beta=stale; Path=/"])", staleEpoch, {}, second);
        ok &= Host::credentialCookies(scoped.credentials, second)["beta"].toString() == "two";
        // 跨命名空间写入只落在当前来源，不能改写其他来源的账号。
        scoped.acceptCookies(R"(["alpha=leak; Path=/"])", scoped.epoch, {}, second);
        ok &= Host::credentialCookies(scoped.credentials, first)["alpha"].toString() == "one";
        scoped.logout();
        ok &= Host::credentialCookies(scoped.credentials, first)["alpha"].toString() == "one";
        scoped.setProvider(first);
        scoped.logout();
        ok &= Host::credentialCookies(scoped.credentials, first).isEmpty();
    }
    qInfo() << "host check scoped" << ok;

    QImage image(2, 2, QImage::Format_RGBA8888);
    image.fill(Qt::red);
    const QString cover = "https://hycdn.cn/native-fixture.jpg";
    host.fixtureImage(cover, image);
    bool coverReady = false;
    host.loadCover(cover, [&](QString key) { coverReady = key == cover && host.image(key) == image; });
    ok &= coverReady;
    QImage largeCover(1024, 1024, QImage::Format_RGBA8888);
    largeCover.fill(Qt::blue);
    host.fixtureImage("current-cover", largeCover);
    host.fixtureImage("playing-cover", largeCover);
    host.trimMemory({"current-cover", "playing-cover"});
    ok &= host.image("current-cover") == largeCover && host.image("playing-cover") == largeCover;
    bool invalidId = false;
    bool official = false;
#ifdef Q_OS_IOS
    host.playOfficial("invalid", [&](QString error) { invalidId = error == "当前平台仅支持面板内播放"; });
    host.playOfficial("42", [&](QString value) { official = value == "当前平台仅支持面板内播放"; });
    host.mediaControl("volume", 0.2);
    ok &= host.mediaState()["volume"].toDouble() == 1.0;
#else
    host.playOfficial("invalid", [&](QString error) { invalidId = error == "请先选择一首歌曲"; });
    host.playOfficial("42", [&](QString value) { official = value == "OFFLINE_PLAY:42"; });
#endif
    ok &= invalidId && official;
    bool delayed = false;
    host.schedule(0, [&] { delayed = true; });
    ok &= !delayed && waitFor([&] { return delayed; });
    bool afterShutdown = false;
    host.schedule(0, [&] { afterShutdown = true; });
    host.shutdown();
    QCoreApplication::processEvents();
    ok &= !afterShutdown;
    qInfo() << "Native Host callbacks, request merging, cache, epoch, images and shutdown:"
            << (ok ? "passed" : "FAILED");
    return ok;
}
