#pragma once
#include "NativeHud.h"
#include "GlobalShortcuts.h"
#include "NativeScene.h"

class NativeApplication : public QObject {
  public:
    NativeApplication(Host *host, Glyphs *glyphs, NativeScene *scene, QJsonObject content,
                      QObject *parent = nullptr);
    void initialize();
    void setStartupScenePrepared();
    QJsonObject sessionState() const;
    bool restoreSessionState(const QJsonObject &saved);
    void saveSession();
    QJsonObject step(double time, double width, bool reuseScene = false, double windowWidth = 393.);
    void poll(double time, bool force = false);
    void mediaAction(QString action);
    void pointer(QString type, double x, double y);
    MusicLibrary music;
    GlobalShortcuts shortcuts;
    NativeHud hud;

  private:
    enum class ProtectedStartup { None, FirstRun, PluginLogin };
    ProtectedStartup m_protectedStartup = ProtectedStartup::None;
    bool m_bootClockPending = false;
    bool m_startupScenePrepared = false;
    bool m_startupReady = false;
    double m_startupStartedAt = 0.;
    Host *m_host;
    NativeScene *m_scene;
    bool m_dragging = false;
    bool m_hudPointerSequence = false;
    bool m_moved = false;
    QPointF m_down;
    HudSceneActions sceneActions(NativeScene *scene);
    void setSceneMode(QString mode);
    void beginProtectedStartup(ProtectedStartup reason);
    void updateProtectedStartupProgress(double time);
    void completeProtectedStartup();
    void traceProtectedStartup(const char *event) const;
    void finishDesktopStartup();
    QString m_startupDetailKey;
    void playViewerTransition(bool wasVisible);
};
