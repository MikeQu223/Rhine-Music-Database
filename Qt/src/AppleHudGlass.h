#pragma once

#include <memory>

class Glyphs;
class Host;
class QJsonObject;
class QWindow;
struct HudGlassSurface;

// Apple 上屏窗口的原生覆盖层。Qt 仍负责输入和业务状态。
class AppleHudGlass {
  public:
    AppleHudGlass();
    ~AppleHudGlass();

    bool prepare(QWindow *window);
    void clear();
    void update(const HudGlassSurface &page, const HudGlassSurface &player, const HudGlassSurface &feedback,
                const QJsonObject &state, Glyphs &glyphs, Host &host);

  private:
    struct State;
    std::unique_ptr<State> m_state;
};
