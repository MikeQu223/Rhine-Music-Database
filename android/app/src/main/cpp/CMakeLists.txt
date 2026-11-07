cmake_minimum_required(VERSION 3.22.1)
project(rhine_nodehost LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# libnode.so 由 scripts/prepare-flutter-android-bundle.cjs 解压到
# src/main/jniLibs/<abi>/。这里只声明 IMPORTED 目标并链接，绝不重复构建 Node。
set(RHINE_LIBNODE "${CMAKE_CURRENT_SOURCE_DIR}/../jniLibs/${ANDROID_ABI}/libnode.so")
if(NOT EXISTS "${RHINE_LIBNODE}")
    message(FATAL_ERROR
        "libnode.so 不存在: ${RHINE_LIBNODE}\n"
        "先运行 node scripts/prepare-flutter-android-bundle.cjs（需要 vendor/nodejs-mobile/android-source.json）。")
endif()

add_library(rhine_node SHARED IMPORTED)
set_target_properties(rhine_node PROPERTIES IMPORTED_LOCATION "${RHINE_LIBNODE}")

add_library(nodehost SHARED nodehost.cpp)
target_compile_options(nodehost PRIVATE -Wall -Wextra)
# Android 15 的 16 KB 页设备/模拟器要求新 so 按 16 KB 对齐；
# 预编译 libnode.so 自身是否合规由 scripts/check-libnode-16kb.sh 静态核对。
target_link_options(nodehost PRIVATE "-Wl,-z,max-page-size=16384")

find_library(rhine_log log)
target_link_libraries(nodehost rhine_node ${rhine_log})
