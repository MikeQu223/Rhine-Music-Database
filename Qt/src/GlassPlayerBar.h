#pragma once

#include "HudGlassSurface.h"
#include "PlayerBar.h"

namespace GlassPlayerBar {
constexpr double EdgeInset = 12.;
constexpr double RowHeight = 82.;
constexpr double CornerRadius = 33. * RowHeight / PlayerBar::RowHeight;
constexpr double FrostedOpacity = .79;

PlayerBar::Drawing render(const PlayerBar::State &state, const QRectF &row, bool dark, Glyphs &glyphs,
                          HudGlassSurface *nativeSurface, double focus, bool frosted);
}
