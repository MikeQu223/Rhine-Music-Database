#pragma once
#include <algorithm>

namespace ArchiveOverviewLayout {
// 舞台以 1080 为基准高度，右侧歌单列表和远景相机共用这条边界。
inline double listLeft(double stageWidth) {
    return stageWidth - 59. - std::clamp(stageWidth * .27, 300., 540.);
}
}
