# Flutter Android 构建入口

`scripts/build-flutter-android.cjs` 是 Flutter Android 的 debug/release 构建入口。它只做串行编排：确认仓库与 Flutter、按需准备原生输入、跑真实的 16KB 页对齐门禁，最后调用 `flutter build apk`。包名和签名由现有的 `android/app/build.gradle.kts` 决定；ABI 过滤固定为 `arm64-v8a`，脚本只显式传 `--target-platform android-arm64` 以避免误选其它 ABI。本脚本不修改也不复制这些 Gradle 配置。

> 本工作树内没有执行过本脚本或任何 Flutter/Dart/pub/Gradle 命令，也没有生成 APK。下面的“当前阻塞”是静态源码与已有报告的事实，不是构建结果。设备已断开，所有真机构建/安装/16KB/Vulkan/3D A-B/lock 执行门禁仍为 **PENDING**；其中 B-05 对 pinned 归档 libnode 的静态 16KB 检查已失败，见下。

## 用法

```sh
# 已有原生输入时构建 debug
node scripts/build-flutter-android.cjs --debug

# 已有原生输入时构建 release
node scripts/build-flutter-android.cjs --release

# 先复用现有准备脚本，再构建
node scripts/build-flutter-android.cjs --debug --prepare
node scripts/build-flutter-android.cjs --release --prepare
```

- 必须且只能指定 `--debug` 或 `--release` 之一；重复模式、缺少模式、未知选项和位置参数都以退出码 2 拒绝。
- `--prepare` 是显式的可选步骤：它只调用 `scripts/prepare-flutter-android-bundle.cjs`，由后者取 pinned 的 nodejs-mobile 运行时并组装桥接资源；该准备脚本可能下载 pinned 运行时，但不会编译 Node，本脚本也不重复编译。
- 不加 `--prepare` 时不会隐式下载或重新生成原生输入；缺输入就直接失败（debug 的“两边都缺”例外，见下）。这样做是为了避免构建命令偷偷产生网络/文件副作用；是否准备由调用者明确决定。
- 构建调用带 `--no-pub`：本脚本不会隐式运行 `flutter pub get`，也不会改写 `pubspec.lock`；依赖解析必须由调用者在构建前显式完成（见前置条件）。
- `-h` / `--help` 单独使用时只打印帮助，不访问仓库或执行任何步骤；与其它参数组合会被当作未知/冲突参数拒绝（退出码 2）。

## 前置条件（由调用者完成，不由本脚本代跑）

- 已安装 Flutter SDK（版本按仓库当前 pin 的 3.47.8 使用；脚本不校验实际版本）、Android SDK/NDK、JDK，并确保 Flutter 能找到它们。
- 构建前显式完成依赖解析：运行 `flutter pub get`，按 B-04 的 8 个直接依赖重新生成 `pubspec.lock`；确认这 8 个依赖已锁定后再构建。本脚本调用 `flutter build apk --no-pub`，不代跑 `pub get`，也不会隐式改写锁文件。
- 若需要 `--prepare`，先完成桥接资源的前置：`npm ci`，再执行 `RHINE_ANDROID_BUILD=1 node scripts/build.cjs --resources-only`，使 `output/resources/MusicBridge/node_modules` 存在；否则准备脚本会拒绝继续。
- 准备脚本只取 pinned 的 nodejs-mobile Android 运行时并组装 `assets/node`，不编译 Node。Flutter 首次构建可能按自身缓存策略下载 SDK artifacts；本脚本不额外下载 Flutter 或 Android 工具链。

## Flutter 查找顺序

1. `RHINE_FLUTTER`：显式指定的 flutter 可执行文件；相对路径按仓库根解析。
2. `FLUTTER_ROOT`：Flutter SDK 根目录，使用其中的 `bin/flutter`（Windows 为 `bin/flutter.bat`、`bin/flutter.cmd` 或 `bin/flutter.exe`）。
3. `PATH` 中的 `flutter`（Windows 为上述批处理/可执行文件）。

设置了的显式环境变量无效时直接报错，不会静默回退到另一套 Flutter。脚本只使用已有安装，不下载 Flutter 或 Android 工具链；Android SDK/JDK 的可见性仍由 Flutter/Gradle 自己的解析规则决定。

## 串行顺序

1. 校验脚本位于仓库的 `scripts/` 下：需要 `pubspec.yaml`、`android/app/build.gradle.kts`、`android/app/src/main/AndroidManifest.xml`。
2. 按上面的顺序解析 Flutter 可执行文件。
3. 如果给了 `--prepare`，运行一次 `scripts/prepare-flutter-android-bundle.cjs`；失败状态原样返回。
4. 检查原生输入是否成对：
   - `android/app/src/main/jniLibs/arm64-v8a/libnode.so`
   - `android/app/src/main/assets/node/bundle.json`（以及 `assets/node` 目录）

   两者必须同时存在或同时缺失。只出现一半会报错，避免打出“有 Node 库但没有桥接资源”或相反的半套包。release 要求两者都存在；debug 在两者都缺时按 Gradle 现状允许构建纯 Dart 包，但该包不含 NodeHost，productionNodeHost 无法启动，B-04/B-07 仍是阻塞，不能把它当作功能完整的 debug 应用；B-06 只影响 release 的真机 Vulkan 验证。
5. 只要 libnode 存在，就真实调用 `bash scripts/check-libnode-16kb.sh <libnode>`，检查每个 `LOAD` 的 `Align` 是否 `>= 16384` 且能被 `16384` 整除。失败（包括 exit 1/2）会立即中断，绝不跳过或用别的检查代替。
6. 调用：
   ```sh
   flutter build apk --target-platform android-arm64 --no-pub --debug
   flutter build apk --target-platform android-arm64 --no-pub --release
   ```

   显式选择 `android-arm64`，与现有 Gradle 的 `abiFilters = arm64-v8a` 一致，避免误打 armeabi-v7a/x86；不附加包名、签名或额外 ABI 过滤参数。`--no-pub` 禁止 Flutter 隐式执行 `pub get` 或改写锁文件。release 继续使用 Gradle 现有的 debug 签名配置。
7. release 的 Gradle `verifyM0NativeInputs` 会在 `preReleaseBuild` / `assembleRelease` / `bundleRelease` 链上再次校验 libnode 大小/SHA 与 `bundle.json`。本脚本不复制这套逻辑，也不在 debug 下假装它已经运行。

## 当前阻塞与未验证事实

- **B-04 / 依赖锁**：`pubspec.lock` 尚未按 8 个直接依赖重新生成（7 个已审计插件 + `qr_flutter`，当前 0 条），依赖解析仍是执行门禁。本脚本传 `--no-pub`，不会代跑 `pub get`；在 B-04 解决前，缺少已解析的 package config 会让 Flutter 明确失败，而不是静默改写锁。
- **B-05 / 16KB（真实静态阻塞；测量自 pinned 归档，不是本工作树产物）**：从 pinned nodejs-mobile v18.20.4 归档解出的 `libnode.so` 为 62,475,584 字节，SHA-256 `7c907316beb6e78e34495926c9ac1befe079369b14650d508ea812929258250c`；`readelf -lW` 显示 4 个 `LOAD` 的 `Align=0x1000`（`0x1000 < 0x4000`），`scripts/check-libnode-16kb.sh` 已失败并退出 1。**本工作树尚未生成 `jniLibs/arm64-v8a/libnode.so`**（见 B-07），所以直接在此工作树运行 check 会先因文件缺失退出 1；这并不改变归档 libnode 的 4 个 LOAD 对齐失败。`-Wl,-z,max-page-size=16384` 只作用于 `nodehost`，不能修预编译的 `libnode`；必须从源码重编或替换运行时，不能改 APK 对齐来绕过。本脚本不会绕过这个 check，也不会宣称已有可安装产物。
- **B-06 / release Vulkan**：固定 Flutter 3.47.8 的 release 路径按源码审查，`SelectedRenderingAPI` 只可能返回 `kImpellerAutoselect` 或 `kSkiaOpenGLES`；autoselect 最终选择哪个后端仍需真机确认。`ImpellerBackend=vulkan` 的 Manifest 配置只对 debug/profile 有意义。release 是否实际走 Vulkan 仍必须用真机 logcat 与 `ro.hardware.egl` 门禁确认；本脚本不校验实际 Flutter 版本，只打印条件性提示，不把“release 强 Vulkan”当成已验证事实。
- **B-07 / 原生输入缺失**：当前工作树没有 `jniLibs/arm64-v8a/libnode.so`、`assets/node`，release 的 Gradle 门禁无法执行；本目录也没有 `android/local.properties`。
- **BG-01 / BG-02**：debug 在原生输入都缺时可按 Gradle 现状产出纯 Dart 包，但不含 NodeHost，productionNodeHost 无法启动，功能完整性受 B-04、B-07 阻塞；release 受 B-04、B-06、B-07 阻塞。两者都未执行。
- **A/B 3D**：候选 A 为 `flutter_scene`（Flutter GPU / Impeller / Vulkan），候选 B 为 `just_graphics_engine` / `glint_engine` / `flutter3d`；两者尚未完成 A/B 选定。3D 模块仍按计划保留扩展点，不能从本构建入口推断已选型。
- **设备**：设备已断开，没有 adb、安装、启动、logcat 或 Vulkan/16KB 真机验证；本脚本也不调用 adb。

## 退出码

| 退出码 | 含义 |
| --- | --- |
| 0 | 命令链全部成功退出；不表示 APK 内容或门禁已验证 |
| 1 | 仓库/Flutter 解析/原生输入/16KB/构建失败，或被信号终止 |
| 2 | 参数错误（缺少或重复模式、未知参数、位置参数）；子进程返回 2 时也原样保留 |
| 127 | 启动命令时 spawn ENOENT（例如缺少 `bash`）；Flutter 解析失败按 1 处理 |
| 其它非零 | 子进程自己的非零退出码原样返回 |

脚本对每一步只调用一次，不重试，不会把非零状态改写成 0。顶层只负责把 `BuildError` 写到 stderr 并设置 `process.exitCode`。

## 明确不做的事

- 不修改 Gradle、CMake、Manifest、`pubspec.yaml` 或锁文件。
- 不改变包名 `rhine.music.database`、minSdk、arm64-v8a 过滤或 release 的 debug 签名现状。
- 不读取 `key.properties`、私钥或密码文件，不创建 keystore，不添加签名参数。
- 不运行或替换 Qt/CMake 的 `scripts/build-android.cjs`，也不调用它的 Gradle 同步逻辑。
- 不执行 `npm ci`、资源构建、Gradle、adb、安装、启动或测试；这些是后续执行阶段的事，当前全部 PENDING。
