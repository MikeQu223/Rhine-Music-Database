#include "DesktopTray.h"
#include "AppStorage.h"
#include "TrayIcon.h"
#if defined(Q_OS_MACOS) || defined(Q_OS_WIN)
#include "DesktopLyricsSettings.h"
#endif
#ifdef Q_OS_MACOS
#include "MacMenuBar.h"
#endif
#include <QAction>
#include <QApplication>
#include <QCloseEvent>
#include <QCursor>
#ifdef Q_OS_LINUX
#include <QDebug>
#endif
#include <QSignalBlocker>
#include <QWindow>

namespace {
// 未保存过关闭行为时默认驻留托盘；只有显式选择“退出播放器”才结束进程。
bool closesToTray() {
    // 设置由后台服务写入同一个配置文件；读取前同步，避免用本进程缓存的旧值决定关闭方式。
    auto settings = AppStorage::settings();
    settings.sync();
    return settings.value("panel/close-behavior", QStringLiteral("tray")).toString() ==
           QLatin1String("tray");
}
} // namespace

/**
 * 建立驻留图标与退出菜单
 */
DesktopTray::DesktopTray(QWindow *window, Engine *engine, QObject *parent)
    : QObject(parent), m_window(window) {
#ifdef Q_OS_LINUX
    // 部分托盘只响应右键菜单；显式给一个恢复入口，不依赖左键单击行为。
    auto show = m_menu.addAction(QStringLiteral("显示主窗口"));
    connect(show, &QAction::triggered, this, &DesktopTray::restoreWindow);
    m_menu.addSeparator();
#endif
    auto quit = m_menu.addAction(QStringLiteral("退出"));
    m_quit = quit;
    connect(quit, &QAction::triggered, this, &DesktopTray::quitApplication);
#if defined(Q_OS_WIN) || defined(Q_OS_LINUX)
    m_icon.setObjectName("desktopTrayIcon");
    m_icon.setParent(this);
    m_icon.setIcon(rhineTrayIcon());
    m_icon.setToolTip(QGuiApplication::applicationDisplayName());
    m_icon.setContextMenu(&m_menu);
    connect(&m_icon, &QSystemTrayIcon::activated, this, [this](QSystemTrayIcon::ActivationReason reason) {
        if (reason == QSystemTrayIcon::Trigger || reason == QSystemTrayIcon::DoubleClick) {
            restoreWindow();
        }
    });
    // Qt 会在托盘服务稍后出现时重新添加已经标记为可见的图标。
    m_icon.show();
#ifdef Q_OS_LINUX
    if (!residentAvailable() && closesToTray()) {
        // 配置要求驻留但当前桌面没有托盘（例如未装 AppIndicator 的 GNOME）：
        // 明确退化为关闭即退出，避免用户以为窗口被隐藏到某个看不见的地方。
        qWarning().noquote() << "系统托盘不可用，close-behavior=tray 将按退出处理";
    }
#endif
#endif
#ifdef Q_OS_MACOS
    m_menuBar = new MacMenuBarController(
        engine, [this] { restoreWindow(); }, [this] { m_menu.popup(QCursor::pos()); }, this);
#endif
    if (residentAvailable()) {
        QGuiApplication::setQuitOnLastWindowClosed(false);
    }
    m_window->installEventFilter(this);
    qApp->installEventFilter(this);
}

bool DesktopTray::residentAvailable() const {
#ifdef Q_OS_MACOS
    return m_menuBar && m_menuBar->available();
#elif defined(Q_OS_LINUX)
    return m_icon.isVisible() && QSystemTrayIcon::isSystemTrayAvailable();
#else
    return QSystemTrayIcon::isSystemTrayAvailable();
#endif
}

/** 拦截普通窗口关闭 */
bool DesktopTray::eventFilter(QObject *watched, QEvent *event) {
    if (watched == qApp && event->type() == QEvent::Quit) {
        m_quitting = true;
    }
    if (watched == m_window && event->type() == QEvent::Close && !m_quitting && !qApp->isSavingSession()) {
        if (closesToTray() && residentAvailable()) {
            QGuiApplication::setQuitOnLastWindowClosed(false);
            static_cast<QCloseEvent *>(event)->ignore();
            m_window->hide();
            return true;
        }
        // 关闭即退出：放行关闭事件，让 Qt 在最后一个窗口关闭后结束进程。
        QGuiApplication::setQuitOnLastWindowClosed(true);
    }
    return QObject::eventFilter(watched, event);
}

#if defined(Q_OS_MACOS) || defined(Q_OS_WIN)
void DesktopTray::attachDesktopLyrics(DesktopLyricsSettings *settings) {
    if (!settings || m_desktopLyrics) {
        return;
    }
    auto *action = new QAction(QStringLiteral("桌面歌词"), this);
    action->setCheckable(true);
    action->setChecked(settings->enabled());
    connect(action, &QAction::toggled, settings, &DesktopLyricsSettings::setEnabled);
    connect(settings, &DesktopLyricsSettings::enabledChanged, action, [action](bool enabled) {
        const QSignalBlocker blocker(action);
        action->setChecked(enabled);
    });
    m_menu.insertAction(m_quit, action);
    m_desktopLyrics = action;

    auto *lockAction = new QAction(QStringLiteral("锁定桌面歌词"), this);
    lockAction->setCheckable(true);
    lockAction->setChecked(settings->locked());
    lockAction->setEnabled(settings->enabled());
    connect(lockAction, &QAction::toggled, settings, &DesktopLyricsSettings::setLocked);
    connect(settings, &DesktopLyricsSettings::lockedChanged, lockAction, [lockAction](bool locked) {
        const QSignalBlocker blocker(lockAction);
        lockAction->setChecked(locked);
    });
    connect(settings, &DesktopLyricsSettings::enabledChanged, lockAction, &QAction::setEnabled);
    m_menu.insertAction(m_quit, lockAction);
    m_desktopLyricsLocked = lockAction;
}
#endif

void DesktopTray::restoreWindow() {
    const auto restoredStates = m_window->windowStates() & ~Qt::WindowMinimized;
    m_window->setWindowStates(restoredStates);
    // show() 会按平台默认模式重置窗口状态；只恢复可见性以保留最大化与全屏。
    m_window->setVisible(true);
    // macOS 显示窗口时可能同步回报普通状态，显示后重新应用此前保留的标记。
    m_window->setWindowStates(restoredStates);
    m_window->raise();
    m_window->requestActivate();
}

void DesktopTray::quitApplication() {
    m_quitting = true;
    QCoreApplication::quit();
}
