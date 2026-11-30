#pragma once
#include <QtGlobal>

// 移动端（iOS / iPadOS）架构能力边界：单进程运行、无独立后台播放服务进程、无桌面窗口装饰。
// 涉及具体平台 API（钥匙串、UIKit、NodeMobile 框架）的位置仍直接使用 Q_OS_IOS。
#if defined(Q_OS_IOS)
#define RHINE_MOBILE 1
#else
#define RHINE_MOBILE 0
#endif
