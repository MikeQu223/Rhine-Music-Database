#!/usr/bin/env bash
# 从受支持的 nodejs-mobile 源码为 Android arm64 构建 16 KB page-size 兼容的 libnode.so。
#
# 背景：nodejs-mobile v18.20.4 的预编译 libnode.so 只有 4 KB LOAD 对齐
# (Align=0x1000)，不满足 Android 15 的 16 KB page-size 要求；上游把修复放在
# main（PR #154，commit d9552e0e…）：CI 用
#   LDFLAGS=-Wl,-z,max-page-size=16384 ./tools/android_build.sh <ndk> 24 <arch>
# 从源码重编。本脚本复刻这条受支持路径（不 zipalign、不改 manifest）：
#   1. 校验 NDK r24（上游 CI 固定版本）与 Python 3.11（android-configure 接受范围）
#   2. 下载/校验固定 commit 的源码包
#   3. ./android-configure <ndk> 24 arm64 + make -j<JOBS>，链接时传 16 KB page size
#   4. 取出 libnode.so，跑 scripts/check-libnode-16kb.sh 的 ELF LOAD 对齐检查
#   5. 写 output/native/libnode-build.json 记录可复现来源与产物指纹
#
# 用法：
#   scripts/build-libnode-android.sh [输出目录]
# 环境变量：
#   ANDROID_NDK_HOME   NDK 路径（默认 $HOME/.local/ndk/r24，本轨道独立目录）
#   RHINE_NATIVE_CACHE 源码/压缩包缓存（默认 $HOME/.cache/rhine-native）
#   JOBS               make 并行度（默认 6；本机内存紧张，别用 nproc）
#   RHINE_PYTHON       python3.11 可执行文件（默认在 PATH 里找 python3.11）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CACHE="${RHINE_NATIVE_CACHE:-$HOME/.cache/rhine-native}"
NDK="${ANDROID_NDK_HOME:-$HOME/.local/ndk/r24}"
JOBS="${JOBS:-6}"
OUT_DIR="${1:-$ROOT/output/native/arm64-v8a}"
PROVENANCE="$ROOT/output/native/libnode-build.json"

COMMIT=d9552e0e01ed5bdbe12a31d1ce6c0877a4f39580
TARBALL_SHA256=e27d6aad2551b47d81fff65fa7027358435fd7a9761869a302baabf4b84b2983
NDK_REVISION=24.0.8215888
NDK_ZIP_SHA256=caac638f060347c9aae994e718ba00bb18413498d8e0ad4e12e1482964032997
TARBALL="$CACHE/nodejs-mobile-$COMMIT.tar.gz"
SRC="$CACHE/nodejs-mobile-$COMMIT"
URL="https://codeload.github.com/nodejs-mobile/nodejs-mobile/tar.gz/$COMMIT"
LDFLAGS_16KB="-Wl,-z,max-page-size=16384"

log() { printf '[build-libnode] %s\n' "$*"; }
die() { printf '[build-libnode] ERROR: %s\n' "$*" >&2; exit 1; }

command -v sha256sum >/dev/null || die "缺少 sha256sum"
command -v curl >/dev/null || die "缺少 curl"

# --- 1. NDK ---------------------------------------------------------------
[ -f "$NDK/source.properties" ] || die "找不到 NDK: $NDK（可设 ANDROID_NDK_HOME）"
grep -q "^Pkg.Revision = $NDK_REVISION$" "$NDK/source.properties" \
    || die "$NDK 不是 NDK r24（需要 Pkg.Revision = $NDK_REVISION）"
NDK="$(cd "$NDK" && pwd)"
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64"
[ -x "$TOOLCHAIN/bin/llvm-readelf" ] || die "NDK 缺少 llvm-readelf: $TOOLCHAIN"

# --- 2. Python 3.11（android-configure 白名单） ----------------------------
PYTHON="${RHINE_PYTHON:-}"
[ -n "$PYTHON" ] || PYTHON="$(command -v python3.11 || true)"
[ -n "$PYTHON" ] && [ -x "$PYTHON" ] \
    || die "找不到 python3.11；先运行: uv python install 3.11"
"$PYTHON" -c 'import sys; assert sys.version_info[:2] == (3, 11)' \
    || die "$PYTHON 不是 Python 3.11"
# node 的 ./configure 用 `#!/usr/bin/env python3`，PATH 里可能有 python3.12（无 distutils）。
# 放一个只含 python3/python/python3.11 的垫片目录到 PATH 最前，确保 configure 也用 3.11。
PY_BIN="$CACHE/python-bin"
mkdir -p "$PY_BIN"
ln -sf "$PYTHON" "$PY_BIN/python3"
ln -sf "$PYTHON" "$PY_BIN/python"
ln -sf "$PYTHON" "$PY_BIN/python3.11"
# node18 的 configure 会优先 exec python3.12（其配置只接受 distutils）；同样指到 3.11。
ln -sf "$PYTHON" "$PY_BIN/python3.12"
export PATH="$PY_BIN:$(dirname "$PYTHON"):$PATH"
command -v python3 | grep -q "^$PY_BIN/" || die "python3 垫片未生效: $(command -v python3)"
log "python: $("$PYTHON" --version 2>&1)"

# --- 3. 源码（固定 commit） ------------------------------------------------
mkdir -p "$CACHE"
if [ ! -f "$TARBALL" ]; then
    log "下载 $URL"
    curl -fL --retry 3 --retry-all-errors --max-time 1800 -o "$TARBALL.tmp" "$URL"
    mv "$TARBALL.tmp" "$TARBALL"
fi
ACTUAL_SHA="$(sha256sum "$TARBALL" | awk '{print $1}')"
[ "$ACTUAL_SHA" = "$TARBALL_SHA256" ] \
    || die "源码包 sha256 不符：期望 $TARBALL_SHA256，实际 $ACTUAL_SHA（$TARBALL）"

if [ ! -f "$SRC/.rhine-source-commit" ]; then
    log "解压源码到 $SRC"
    rm -rf "$SRC" "$SRC.extract"
    mkdir -p "$SRC.extract"
    tar -xzf "$TARBALL" -C "$SRC.extract" --strip-components=1
    [ -f "$SRC.extract/android-configure" ] || die "源码包结构异常（缺 android-configure）"
    mv "$SRC.extract" "$SRC"
    printf '%s\n' "$COMMIT" > "$SRC/.rhine-source-commit"
fi
[ "$(cat "$SRC/.rhine-source-commit")" = "$COMMIT" ] || die "源码缓存 commit 标记不符：$SRC"

# --- 4. 配置 + 编译（上游 CI 同款命令与 LDFLAGS） -------------------------
export ANDROID_NDK_HOME="$NDK"
export ANDROID_NDK_ROOT="$NDK"
export LDFLAGS="$LDFLAGS_16KB"
log "配置: ./android-configure $NDK 24 arm64 (LDFLAGS=$LDFLAGS)"
( cd "$SRC" && ./android-configure "$NDK" 24 arm64 )
log "编译: make -j$JOBS"
( cd "$SRC" && make -j"$JOBS" )

# --- 5. 产物 + ELF 验证 ----------------------------------------------------
BUILT=""
for candidate in "$SRC/out/Release/lib.target/libnode.so" "$SRC/out/Release/obj.target/libnode.so"; do
    if [ -f "$candidate" ]; then BUILT="$candidate"; break; fi
done
[ -n "$BUILT" ] || die "编译结束但找不到 out/Release/lib.target/libnode.so 或 out/Release/obj.target/libnode.so"

mkdir -p "$OUT_DIR"
install -m 0644 "$BUILT" "$OUT_DIR/libnode.so"
LIB="$OUT_DIR/libnode.so"
LIB_SHA="$(sha256sum "$LIB" | awk '{print $1}')"
LIB_BYTES="$(stat -c %s "$LIB")"
log "libnode.so: $LIB ($LIB_BYTES bytes, sha256=$LIB_SHA)"

log "16 KB ELF 检查: scripts/check-libnode-16kb.sh"
ANDROID_NDK_HOME="$NDK" bash "$ROOT/scripts/check-libnode-16kb.sh" "$LIB"

READELF="$TOOLCHAIN/bin/llvm-readelf"
LOAD_ALIGNS="$("$READELF" -lW "$LIB" | awk '$1 == "LOAD" {print $NF}' | sort -u | paste -sd, -)"
START_SYMBOL="$("$READELF" -Ws "$LIB" | grep -c '_ZN4node5StartEiPPc' || true)"
[ "$START_SYMBOL" -ge 1 ] || die "libnode.so 缺 node::Start(int,char**) 导出符号（nodehost.cpp ABI 契约）"

# --- 6. 可复现来源记录 -----------------------------------------------------
mkdir -p "$(dirname "$PROVENANCE")"
HOST_CC="$(gcc --version | head -1)"
cat > "$PROVENANCE" <<JSON
{
  "format": 1,
  "abi": "arm64-v8a",
  "source": {
    "repository": "https://github.com/nodejs-mobile/nodejs-mobile",
    "commit": "$COMMIT",
    "archive": "https://codeload.github.com/nodejs-mobile/nodejs-mobile/tar.gz/$COMMIT",
    "archiveSha256": "$TARBALL_SHA256",
    "nodeVersion": "18.20.4"
  },
  "toolchain": {
    "ndk": "$NDK",
    "ndkRevision": "$NDK_REVISION",
    "ndkArchiveSha256": "$NDK_ZIP_SHA256",
    "python": "$("$PYTHON" --version 2>&1 | head -1)",
    "hostCc": "$HOST_CC"
  },
  "build": {
    "command": "./android-configure <ndk> 24 arm64 && make -j$JOBS",
    "ldflags": "$LDFLAGS_16KB",
    "jobs": $JOBS,
    "builtAt": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  },
  "artifact": {
    "path": "output/native/arm64-v8a/libnode.so",
    "sha256": "$LIB_SHA",
    "bytes": $LIB_BYTES,
    "elfLoadAligns": "$LOAD_ALIGNS",
    "nodeStartSymbol": true
  }
}
JSON
log "来源记录: $PROVENANCE"
log "完成：$LIB"
