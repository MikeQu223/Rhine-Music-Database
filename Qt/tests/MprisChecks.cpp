#include "LinuxMediaSession.h"

#include <QCoreApplication>
#include <QDBusObjectPath>
#include <QVariantMap>
#include <cmath>
#include <QtDebug>

/**
 * MPRIS 适配器映射回归：不连接真实会话总线，只构造适配器并喂快照，
 * 校验 Metadata、Can*、循环/随机映射、音量与跳转边界。
 */
namespace {
QVariantMap snapshot(const QString &mode, const QString &trackId, bool canNext, bool canPrev) {
    return {{QStringLiteral("playing"), true},
            {QStringLiteral("position"), 5000.0},
            {QStringLiteral("duration"), 200000.0},
            {QStringLiteral("seekable"), true},
            {QStringLiteral("volume"), 0.8},
            {QStringLiteral("mode"), mode},
            {QStringLiteral("trackId"), trackId},
            {QStringLiteral("canNext"), canNext},
            {QStringLiteral("canPrev"), canPrev}};
}
} // namespace

int main(int argc, char **argv) {
    if (qEnvironmentVariableIsEmpty("QT_QPA_PLATFORM")) {
        qputenv("QT_QPA_PLATFORM", "offscreen");
    }
    QCoreApplication application(argc, argv);
    int testCount = 0;
    bool passed = true;
    const auto check = [&](bool value, const char *name) {
        ++testCount;
        if (!value) {
            qCritical() << "MPRIS test failed:" << name;
            passed = false;
        }
    };

    // 适配器只做状态映射：update()、Metadata、Can*、循环/随机、音量与跳转都不读父对象，
    // 也不碰 QDBusConnection（announce() 在未注册时直接返回）。父对象仅在 registerObject
    // 导出接口时使用，所以这里留空，避免在开发者真实会话总线上注册 MediaPlayer2 服务。
    MprisPlayerAdaptor player(nullptr);
    QStringList actions;
    player.setCommands([&](QString action, double value) {
        actions.append(action + QLatin1Char(':') + QString::number(value, 'f', 0));
    });

    player.update(QStringLiteral("Song A"), QStringLiteral("Artist"), QStringLiteral("Album"),
                  snapshot(QStringLiteral("all"), QStringLiteral("alpha:1"), true, true),
                  QStringLiteral("/tmp/cover.png"));
    const auto metadata = player.metadata();
    check(player.playbackStatus() == QLatin1String("Playing"), "playing status");
    check(metadata.value(QStringLiteral("xesam:title")).toString() == QLatin1String("Song A"),
          "metadata title");
    check(metadata.value(QStringLiteral("xesam:artist")).toStringList() == QStringList{"Artist"},
          "metadata artist list");
    check(metadata.value(QStringLiteral("mpris:length")).toLongLong() == 200000000,
          "metadata length in microseconds");
    check(metadata.value(QStringLiteral("mpris:artUrl")).toString().startsWith(QStringLiteral("file://")),
          "metadata art url");
    const auto trackId = metadata.value(QStringLiteral("mpris:trackid")).value<QDBusObjectPath>().path();
    check(trackId == QLatin1String("/org/rhine/music/track/t616c7068613a31"),
          "track id follows provider:identifier");
    check(player.canSeek() && player.canGoNext() && player.canGoPrevious(), "capabilities from snapshot");
    check(player.loopStatus() == QLatin1String("Playlist") && !player.shuffle(),
          "all maps to Playlist without shuffle");

    // 相同曲目身份必须保持同一个 trackid，元数据变化不应换 id。
    player.update(QStringLiteral("Song A (Live)"), QStringLiteral("Artist"), QStringLiteral("Album"),
                  snapshot(QStringLiteral("all"), QStringLiteral("alpha:1"), true, true), QString());
    check(player.metadata().value(QStringLiteral("mpris:trackid")).value<QDBusObjectPath>().path() ==
              trackId,
          "track id stable across metadata updates");
    player.update(QStringLiteral("Song B"), QStringLiteral("Artist"), QStringLiteral("Album"),
                  snapshot(QStringLiteral("all"), QStringLiteral("alpha:2"), true, true), QString());
    check(player.metadata().value(QStringLiteral("mpris:trackid")).value<QDBusObjectPath>().path() !=
              trackId,
          "track id changes with a new track");

    // 循环与随机在应用里是互斥单选模式。
    player.update(QStringLiteral("Song B"), QStringLiteral("Artist"), QStringLiteral("Album"),
                  snapshot(QStringLiteral("one"), QStringLiteral("alpha:2"), true, true), QString());
    check(player.loopStatus() == QLatin1String("Track"), "one maps to Track");
    player.update(QStringLiteral("Song B"), QStringLiteral("Artist"), QStringLiteral("Album"),
                  snapshot(QStringLiteral("shuffle"), QStringLiteral("alpha:2"), true, true), QString());
    check(player.loopStatus() == QLatin1String("None") && player.shuffle(),
          "shuffle maps to Shuffle with LoopStatus None");
    player.update(QStringLiteral("Song B"), QStringLiteral("Artist"), QStringLiteral("Album"),
                  snapshot(QStringLiteral("off"), QStringLiteral("alpha:2"), false, true), QString());
    check(player.loopStatus() == QLatin1String("None") && !player.shuffle(),
          "off maps to LoopStatus None");

    // CanGoNext/Previous 跟随队列边界，而不是“有曲目即可用”。
    check(!player.canGoNext() && player.canGoPrevious(), "queue boundary capabilities");
    player.update(QString(), QString(), QString(),
                  snapshot(QStringLiteral("all"), QString(), true, true), QString());
    check(!player.canGoNext() && !player.canGoPrevious() && !player.canPlay(),
          "no track disables transport capabilities");

    // 写入循环/随机时立即公布与即将生效模式一致的状态。
    player.update(QStringLiteral("Song C"), QStringLiteral("Artist"), QStringLiteral("Album"),
                  snapshot(QStringLiteral("shuffle"), QStringLiteral("alpha:3"), true, true), QString());
    actions.clear();
    player.setShuffle(false);
    check(player.loopStatus() == QLatin1String("Playlist") && !player.shuffle() &&
              actions == QStringList{"mode:all:0"},
          "disabling shuffle publishes Playlist immediately");
    player.setLoopStatus(QStringLiteral("Track"));
    check(player.loopStatus() == QLatin1String("Track") && !player.shuffle() &&
              actions.contains(QStringLiteral("mode:one:0")),
          "writing LoopStatus clears shuffle");

    // 音量：NaN 被忽略，越界被夹取，正常值下发。
    actions.clear();
    player.setVolume(std::nan(""));
    check(std::isfinite(player.volume()) && qAbs(player.volume() - 0.8) < 0.001, "NaN volume ignored");
    player.setVolume(2.0);
    check(qAbs(player.volume() - 1.0) < 0.001 && actions.contains(QStringLiteral("volume:1")),
          "volume clamped to 1");
    actions.clear();
    player.setRate(2.0);
    check(player.rate() == 1.0 && actions.isEmpty(), "rate writes are ignored");

    // 位置跳变发 Seeked；播放中周期广播由客户端轮询，不在这里产生属性变更。
    int seekedCount = 0;
    QObject::connect(&player, &MprisPlayerAdaptor::Seeked, &player,
                     [&seekedCount](qlonglong) { ++seekedCount; });
    auto jump = snapshot(QStringLiteral("all"), QStringLiteral("alpha:3"), true, true);
    jump.insert(QStringLiteral("position"), 30000.0);
    player.update(QStringLiteral("Song C"), QStringLiteral("Artist"), QStringLiteral("Album"), jump,
                  QString());
    check(seekedCount == 1, "position jump emits Seeked");

    // Seek 越过结尾按产品选择切到下一首；负偏移回到开头。
    actions.clear();
    player.Seek(500000000);
    check(actions.contains(QStringLiteral("next:0")), "seek past the end goes next");
    actions.clear();
    player.Seek(-90000000);
    check(actions.contains(QStringLiteral("seek:0")), "seek before the start clamps to zero");

    // SetPosition：trackid 不匹配、负值、超过曲长都不动作，合法值才下发。
    player.update(QStringLiteral("Song D"), QStringLiteral("Artist"), QStringLiteral("Album"),
                  snapshot(QStringLiteral("all"), QStringLiteral("alpha:4"), true, true), QString());
    const auto currentTrackId =
        player.metadata().value(QStringLiteral("mpris:trackid")).value<QDBusObjectPath>().path();
    actions.clear();
    player.SetPosition(QDBusObjectPath(QStringLiteral("/org/rhine/music/track/tdeadbeef")), 10000000);
    check(actions.isEmpty(), "set position ignores foreign track id");
    player.SetPosition(QDBusObjectPath(currentTrackId), -1);
    player.SetPosition(QDBusObjectPath(currentTrackId), 900000000);
    check(actions.isEmpty(), "set position ignores out of range values");
    player.SetPosition(QDBusObjectPath(currentTrackId), 10000000);
    check(actions.contains(QStringLiteral("seek:10000")), "set position forwards milliseconds");

    // Stop 用暂停 + 归零实现，播放状态立即变为 Stopped；Play 请求 resume。
    actions.clear();
    player.Stop();
    check(player.playbackStatus() == QLatin1String("Stopped") &&
              actions.contains(QStringLiteral("pause:0")) && actions.contains(QStringLiteral("seek:0")),
          "stop pauses and rewinds");
    actions.clear();
    player.Play();
    check(actions.contains(QStringLiteral("resume:0")), "play after stop resumes");

    qInfo() << "MPRIS adaptor tests:" << testCount << (passed ? "passed" : "FAILED");
    return passed ? 0 : 1;
}
