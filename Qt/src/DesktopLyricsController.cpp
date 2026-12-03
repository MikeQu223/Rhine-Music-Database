#include "DesktopLyricsController.h"
#include "DesktopLyricsSettings.h"
#include "DesktopLyricsWindow.h"
#include "Engine.h"
#include <QGuiApplication>
#include <QScreen>
#include <QTimer>
#include <QtGlobal>

namespace {

DesktopLyrics::TextMetrics makeMetrics(Glyphs *glyphs) {
    return {
        [glyphs](const QString &text, double width, double size, const QString &weight) {
            return glyphs->wrapAtSize(text, width, size, weight);
        },
        [glyphs](const QString &text, double size, const QString &weight) {
            return glyphs->widthAtSize(text, size, weight);
        },
    };
}

DesktopLyrics::Content previewContent() {
    return {QStringLiteral("桌面歌词预览"), QStringLiteral("播放歌曲后显示同步歌词")};
}

DesktopLyrics::Content dragPlaceholderContent() {
    return {QStringLiteral("拖动调整桌面歌词位置"), QString()};
}

}

DesktopLyricsController::DesktopLyricsController(Engine *engine, DesktopLyricsSettings *settings,
                                                 QObject *parent)
    : QObject(parent), m_engine(engine), m_settings(settings), m_metrics(makeMetrics(engine->glyphs())),
      m_window(std::make_unique<DesktopLyricsWindow>(engine->glyphs(), createDesktopLyricsPlatform())),
      m_preview(qEnvironmentVariableIntValue("RHINE_DESKTOP_LYRICS_PREVIEW") == 1) {
    connect(m_window.get(), &DesktopLyricsWindow::visibleChanged, m_engine, &Engine::playSurfaceSound);
    connect(m_window.get(), &DesktopLyricsWindow::lockToggleRequested, this, [this] {
        if (m_settings) {
            m_settings->setLocked(!m_settings->locked());
        }
    });
    connect(m_window.get(), &DesktopLyricsWindow::positionCommitted, this,
            [this](const QPoint &anchorBottomCenter) {
                if (m_settings) {
                    m_settings->setPosition(anchorBottomCenter);
                }
            });
    connect(m_settings, &DesktopLyricsSettings::enabledChanged, this, [this] { refresh(); });
    connect(m_settings, &DesktopLyricsSettings::lockedChanged, this, [this] { refresh(); });
    connect(m_settings, &DesktopLyricsSettings::positionChanged, this, [this] { refresh(); });
    connect(m_settings, &DesktopLyricsSettings::appearanceChanged, this, [this] { refresh(); });
    auto &player = m_engine->player();
    connect(&player, &MusicPlayer::changed, this, [this] { refresh(); });
    connect(&player, &MusicPlayer::trackSelected, this, [this] { refresh(); });
    connect(&player.lyrics, &LyricsController::changed, this, [this] { refresh(); });
    connect(&m_engine->lyricDisplay(), &LyricPronunciation::Display::changed, this, [this] { refresh(); });
    connect(qGuiApp, &QGuiApplication::primaryScreenChanged, this, [this] { rebindScreens(); });
    connect(qGuiApp, &QGuiApplication::screenAdded, this, [this] { rebindScreens(); });
    connect(qGuiApp, &QGuiApplication::screenRemoved, this, [this] { rebindScreens(); });
    bindScreens();
    // 首次刷新排到事件循环，避免在 FG/主窗口之前初始化第二个 Metal 场景图。
    QTimer::singleShot(0, this, [this] { refresh(); });
}

DesktopLyricsController::~DesktopLyricsController() = default;

void DesktopLyricsController::bindScreens() {
    for (const auto &connection : m_screenConnections) {
        if (connection) {
            QObject::disconnect(connection);
        }
    }
    m_screenConnections.clear();
    // 监听全部屏幕的几何与可用区变更，保证跨屏歌词在分辨率、排列或 Dock/任务栏调整后立即重排。
    const auto screens = QGuiApplication::screens();
    m_screenConnections.reserve(screens.size() * 2);
    for (QScreen *screen : screens) {
        if (!screen) {
            continue;
        }
        m_screenConnections.append(connect(screen, &QScreen::geometryChanged, this, [this] { refresh(); }));
        m_screenConnections.append(
            connect(screen, &QScreen::availableGeometryChanged, this, [this] { refresh(); }));
    }
}

void DesktopLyricsController::rebindScreens() {
    bindScreens();
    refresh();
}

void DesktopLyricsController::refresh() {
    const bool visible = m_preview || (m_settings && m_settings->enabled());
    if (!visible) {
        m_window->hide();
        m_wasVisible = false;
        m_lastContent.reset();
        m_lastPlaceholder = false;
        return;
    }

    auto *primaryScreen = QGuiApplication::primaryScreen();
    if (!primaryScreen) {
        m_window->hide();
        m_wasVisible = false;
        return;
    }

    const bool locked = !m_settings || m_settings->locked();
    m_window->setLocked(locked);

    const auto savedPosition = m_settings ? m_settings->position() : std::optional<QPoint>{};
    QScreen *targetScreen = nullptr;
    if (savedPosition) {
        const auto screens = QGuiApplication::screens();
        QVector<QRect> geometries;
        geometries.reserve(screens.size());
        for (QScreen *screen : screens) {
            geometries.append(screen ? screen->geometry() : QRect{});
        }
        const int index = DesktopLyrics::screenIndexForAnchor(*savedPosition, geometries);
        if (index >= 0 && index < screens.size()) {
            targetScreen = screens.at(index);
        }
    }
    const bool useSavedPosition = savedPosition.has_value() && targetScreen != nullptr;
    const QRect available =
        useSavedPosition ? targetScreen->availableGeometry() : primaryScreen->availableGeometry();

    auto content = m_preview ? std::optional<DesktopLyrics::Content>(previewContent()) : currentContent();
    if (m_preview && !m_engine->lyricDisplay().showTranslation()) {
        content->translation.clear();
    }
    bool isPlaceholder = false;
    if (!content) {
        if (locked) {
            if (m_wasVisible && !m_lastContent && !m_lastPlaceholder && locked == m_lastLocked &&
                available == m_lastAvailable) {
                return;
            }
            presentEmpty(available);
            m_lastLocked = locked;
            m_lastPosition = savedPosition;
            m_lastPlaceholder = false;
            return;
        }
        // 解锁但当前无歌词时展示占位提示框，方便用户随时拖拽定位。
        content = dragPlaceholderContent();
        isPlaceholder = true;
    }

    const auto style = m_settings ? m_settings->style() : DesktopLyrics::Style{};
    if (m_wasVisible && content == m_lastContent && available == m_lastAvailable && style == m_lastStyle &&
        locked == m_lastLocked && savedPosition == m_lastPosition && isPlaceholder == m_lastPlaceholder) {
        return;
    }

    auto frame = DesktopLyrics::buildFrame(*content, m_metrics, available.width(), style);
    frame.isPlaceholder = isPlaceholder;
    const QPoint topLeft = useSavedPosition
                               ? DesktopLyrics::placeAtAnchor(frame.size, *savedPosition, available)
                               : DesktopLyrics::placeBottomCenter(frame.size, available, style);
    m_window->present(frame, topLeft);
    m_window->show();
    m_lastContent = content;
    m_lastAvailable = available;
    m_lastStyle = style;
    m_lastLocked = locked;
    m_lastPosition = savedPosition;
    m_lastPlaceholder = isPlaceholder;
    m_wasVisible = true;
}

void DesktopLyricsController::presentEmpty(const QRect &available) {
    const auto frame = DesktopLyrics::emptyFrame();
    m_window->present(frame, DesktopLyrics::placeBottomCenter(frame.size, available));
    m_window->show();
    m_lastContent.reset();
    m_lastAvailable = available;
    m_wasVisible = true;
}

std::optional<DesktopLyrics::Content> DesktopLyricsController::currentContent() const {
    const auto &lyrics = m_engine->player().lyrics;
    auto &display = m_engine->lyricDisplay();
    display.sync(lyrics.document(), m_engine->player().current);
    return DesktopLyrics::contentAt(lyrics.document(), lyrics.index, display.annotations().at(lyrics.index),
                                    display.showTranslation());
}
