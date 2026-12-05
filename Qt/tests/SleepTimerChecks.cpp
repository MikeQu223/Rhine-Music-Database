#include "SleepTimerController.h"
#include <QCoreApplication>
#include <QDebug>

/** 定时停止播放与到点播完当前歌曲再停止回归。 */
int main(int argc, char **argv) {
    QCoreApplication application(argc, argv);
    int testCount = 0;
    bool passed = true;
    const auto check = [&](bool value, const char *name) {
        ++testCount;
        if (!value) {
            qCritical() << "Sleep timer test failed:" << name;
            passed = false;
        }
    };

    int pauses = 0;
    SleepTimerController timer;
    timer.setPauseCallback([&] { ++pauses; });

    // 1. 普通倒计时模式（未勾选播完当前歌曲）：归零后立即暂停。
    timer.setFinishCurrentTrack(false);
    timer.observePlayback(true, true, 1, 90 * 1000);
    timer.startMinutes(15);
    check(timer.active() && timer.mode() == SleepTimerController::Mode::Countdown,
          "startMinutes enters countdown mode");
    check(timer.badgeText() == QStringLiteral("15:00"), "15 minute badge formats as 15:00");
    timer.advanceMs(65 * 1000);
    check(timer.badgeText() == QStringLiteral("13:55"), "countdown decrements accurately");
    timer.advanceMs(14 * 60 * 1000);
    check(!timer.active() && pauses == 1,
          "countdown expiry pauses immediately when finishCurrentTrack is off");

    // 2. 勾选「定时结束后播完当前歌曲再停止」且到点时正在播放：转入 AfterTrack 等曲终再停。
    timer.setFinishCurrentTrack(true);
    timer.observePlayback(true, true, 3, 95 * 1000);
    timer.startMinutes(1);
    timer.advanceMs(60 * 1000);
    check(timer.active() && timer.mode() == SleepTimerController::Mode::AfterTrack && pauses == 1,
          "expiry waits for current track when playing and finishCurrentTrack is enabled");
    check(timer.badgeText() == QStringLiteral("01:35"), "after-track badge shows track remaining MM:SS");
    timer.observePlayback(true, true, 3, 40 * 1000);
    check(timer.badgeText() == QStringLiteral("00:40") && pauses == 1,
          "same end serial updates remaining time without pausing");
    timer.observePlayback(true, true, 4, 0);
    check(!timer.active() && pauses == 2,
          "incremented end serial pauses playback after track finishes");

    // 3. 勾选「定时结束后播完当前歌曲再停止」但到点时未在播放（已暂停）：直接触发停止。
    timer.observePlayback(true, false, 4, 50 * 1000);
    timer.startMinutes(1);
    timer.advanceMs(60 * 1000);
    check(!timer.active() && pauses == 3,
          "expiry stops immediately when playback is already paused");

    // 4. 取消定时会复位为关闭状态。
    timer.startMinutes(10);
    timer.cancel();
    check(!timer.active() && timer.badgeText().isEmpty(), "cancel resets timer state");

    if (!passed) {
        return 1;
    }
    qInfo().noquote() << "Sleep timer checks passed (" << testCount << "assertions )";
    return 0;
}
