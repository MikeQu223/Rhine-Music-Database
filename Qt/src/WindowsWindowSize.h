#pragma once

#include <QSize>
#include <QPoint>
#include <optional>

class QWindow;

namespace WindowsWindowSize {
struct Placement {
    QSize size;
    std::optional<QPoint> position;
};
Placement restore(QSize defaultSize);
void track(QWindow *window);
}
