# T12 候选B：Qt 离屏纹理宿主（TextureHost）源码注册。
# 本目录只做源码注册，不建立独立 target：宿主可执行目标 RhineMusicDatabase 由
# Qt/CMakeLists.txt 的 qt_add_executable() 建立，所以这里只向它追加源文件。
# 之所以按平台分叉：TextureHost 的发布路径依赖 EGL + ANativeWindow 取得 Android
# Surface，桌面构建没有 SurfaceTexture 消费者，编进来只会扩大非目标平台的构建面，
# 也会让"这个文件到底有没有被编译"变得不可判定。

if(NOT TARGET RhineMusicDatabase)
    message(WARNING
        "Qt/porting: 未找到 RhineMusicDatabase 目标，TextureHost 源码未注册。"
        "应在 Qt/CMakeLists.txt 的 qt_add_executable() 之后 add_subdirectory(porting)。")
    return()
endif()

set(RHINE_TEXTURE_HOST_SOURCES
    "${CMAKE_CURRENT_SOURCE_DIR}/TextureHost.h"
    "${CMAKE_CURRENT_SOURCE_DIR}/TextureHost.cpp")

if(ANDROID)
    target_sources(RhineMusicDatabase PRIVATE ${RHINE_TEXTURE_HOST_SOURCES})
    target_include_directories(RhineMusicDatabase PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
    # EGL/GLESv2 来自 NDK sysroot；libandroid 提供 ANativeWindow_fromSurface。
    target_link_libraries(RhineMusicDatabase PRIVATE EGL GLESv2 android)
    message(STATUS "Qt/porting: TextureHost 已注册到 RhineMusicDatabase (Android)")
else()
    message(STATUS "Qt/porting: 非 Android 构建，TextureHost 不注册（候选B离屏纹理宿主仅 Android 需要）")
endif()
