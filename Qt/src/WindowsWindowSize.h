#pragma once

#include <QSize>

class QWindow;

namespace WindowsWindowSize {
QSize restore(QSize defaultSize);
void track(QWindow *window);
}
