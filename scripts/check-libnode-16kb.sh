#!/usr/bin/env bash
# M0 静态预检：确认预编译 libnode.so 的 LOAD 段按 Android 15 的 16 KB 页要求对齐。
# 只读文件，不构建、不安装；找不到 llvm-readelf 时退化为系统 readelf。
set -euo pipefail

# 默认路径按脚本位置解析，允许从仓库任意目录调用（macOS 自带 bash 3.2 也能跑）。
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd -- "$script_dir/.." && pwd)"
lib="${1:-$repo_root/android/app/src/main/jniLibs/arm64-v8a/libnode.so}"
if [[ "$lib" != /* && -f "$repo_root/$lib" ]]; then
    lib="$repo_root/$lib"
fi
if [[ ! -f "$lib" ]]; then
    echo "[M0] 找不到 $lib；先运行 node scripts/prepare-flutter-android-bundle.cjs" >&2
    exit 1
fi

sdk_dir=""
local_properties="$repo_root/android/local.properties"
if [[ -f "$local_properties" ]]; then
    # local.properties 是 Java properties；这里只取未转义的 sdk.dir 单行值。
    sdk_dir="$(sed -n 's/^sdk\.dir=//p' "$local_properties" | tail -n 1)"
fi

find_readelf() {
    local candidate
    for candidate in \
        "${ANDROID_NDK_HOME:-}/toolchains/llvm/prebuilt/"*/bin/llvm-readelf \
        "${ANDROID_NDK_ROOT:-}/toolchains/llvm/prebuilt/"*/bin/llvm-readelf \
        "${ANDROID_HOME:-}/ndk/"*/toolchains/llvm/prebuilt/*/bin/llvm-readelf \
        "${sdk_dir:-}/ndk/"*/toolchains/llvm/prebuilt/*/bin/llvm-readelf; do
        if [[ -x "$candidate" ]]; then
            printf "%s\n" "$candidate"
            return 0
        fi
    done
    return 1
}

readelf_bin="$(find_readelf || true)"
if [[ -z "$readelf_bin" ]]; then
    readelf_bin="$(command -v llvm-readelf || command -v readelf || true)"
fi
if [[ -z "$readelf_bin" ]]; then
    echo "[M0] 找不到 llvm-readelf/readelf；设置 ANDROID_NDK_HOME 或安装 binutils" >&2
    # 2 表示“工具缺失”，与 1“产物不合格”区分，便于 CI 判断。
    exit 2
fi

echo "[M0] readelf: $readelf_bin"
echo "[M0] 目标: $lib"
if ! readelf_output="$("$readelf_bin" -lW "$lib")"; then
    echo "[M0] readelf 读取失败：$lib" >&2
    exit 1
fi

# 不用 mapfile（bash 4+）；while read 在 bash 3.2 上同样可用。
aligns=()
while IFS= read -r align; do
    if [[ -n "$align" ]]; then
        aligns+=("$align")
    fi
done < <(printf "%s\n" "$readelf_output" | awk '$1 == "LOAD" { print $NF }')
if [[ "${#aligns[@]}" -eq 0 ]]; then
    echo "[M0] 没有解析到 LOAD 段，libnode.so 可能不是 ELF" >&2
    exit 1
fi

failed=0
for align in "${aligns[@]}"; do
    hex="${align#0x}"
    if [[ ! "$hex" =~ ^[0-9a-fA-F]+$ ]]; then
        echo "[M0] LOAD 段对齐值无法解析: $align" >&2
        failed=1
        continue
    fi
    value=$((16#$hex))
    if (( value < 16384 || value % 16384 != 0 )); then
        echo "[M0] LOAD 段对齐 $align 不是 0x4000（16 KB）的整数倍" >&2
        failed=1
    else
        echo "[M0] LOAD 段对齐 $align >= 0x4000"
    fi
done

if (( failed != 0 )); then
    echo "[M0] libnode.so 不满足 16 KB 页对齐；M0 #6 需要重编 nodejs-mobile 或换用合规产物。" >&2
    exit 1
fi
echo "[M0] 静态检查通过；仍需在 Android 15 16 KB 页 arm64 设备/模拟器上实际加载验证。"
