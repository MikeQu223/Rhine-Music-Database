#pragma once

#include <memory>

class Glyphs;
class Host;
class QWindow;
struct HudGlassSurface;

// Apple 上屏窗口的原生覆盖层。Qt 仍负责输入和业务状态。
class AppleHudGlass {
  public:
    AppleHudGlass();
    ~AppleHudGlass();

    bool prepare(QWindow *window);
    void clear();
    void update(const HudGlassSurface &surface, bool dark, Glyphs &glyphs, Host &host);

  private:
    struct State;
    std::unique_ptr<State> m_state;
};
