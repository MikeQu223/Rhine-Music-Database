# Flutter Android M0 原生集成检查清单

范围：本 worktree 的 M0 原生承载（Manifest/Gradle/CMake/JNI/Kotlin 宿主/首启资源）。
计划文件在主 checkout：`/home/aibeto/code/Rhine-Music-Database/docs/superpowers/plans/2026-11-08-flutter-android-rewrite.md`
（本 worktree 不含 `plans/`，按任务约束未修改计划）。
**本清单是待执行清单，不是 gate 通过证明**：按任务约束，本阶段没有运行 flutter/dart、Gradle、
adb 或任何真机/模拟器验证，JVM 单测也只编写未执行。除 §3 #6 已有静态失败证据外，其余
device-gated 项状态均为「未验证」。
**当前结论：M0 不具备通过条件**——#6 已有静态失败证据，#1–#4 被 Dart 侧未实现阻塞，其余项无设备验证。

**文档同步（2026-11-08）**：仅按固定来源 `e7ab199` / `03dda999` 校正系统栏、NodeHost 与资源脚本三处口径及来源提交列表；未新增验证，§3 门禁状态不变。

**范围现状**：本 worktree 只完成 M0 的 Android 原生承载（`android/**`、`scripts/**`）。Dart 侧 M0
（替换 `lib/main.dart` 模板、`MusicGateway`、回环 `ServerSocket`、`just_audio`/`audio_service`、
应用骨架与字体/令牌、移除模板测试）尚未实现。因此 §3 中依赖 Dart 控制面的条目是**未实现导致的阻塞**，
不是「代码已就绪、只差真机验证」。

## 1. 已落地的代码

| 文件 | 作用 |
| --- | --- |
| `android/app/src/main/AndroidManifest.xml` | 6 个权限、`allowBackup=false`、`EnableFlutterGPU=true`、`ImpellerBackend=vulkan`；未写 `screenOrientation` |
| `android/app/build.gradle.kts` | `minSdk=24`（不用 `flutter.minSdkVersion`）、`abiFilters=arm64-v8a`、`-DANDROID_STL=c++_shared`；配置时 libnode 存在才注册 CMake（`cmakeConfigured`）；release `verifyM0NativeInputs` 校验 libnode 的字节数/SHA-256 与 `bundle.json` 每个条目；JVM 单测依赖 |
| `android/app/src/main/cpp/CMakeLists.txt` | IMPORTED `rhine_node` 只链接 `jniLibs/arm64-v8a/libnode.so`；`nodehost` 使用 `-Wl,-z,max-page-size=16384`；缺少 `liblog` 时配置期 `FATAL_ERROR` |
| `android/app/src/main/cpp/nodehost.cpp` | JNI 入口：8 MiB 栈 pthread → `node::Start(4, argv)`；argv 生命周期覆盖运行时；logcat 记录退出码；`onRuntimeExited(I)V` 回调；`ReadString` 先按 UTF-16 拒 U+0000，失败清 pending exception；失败路径先回滚 claim 再打不分配日志 |
| `android/app/src/main/kotlin/rhine/music/database/node/NodeHost.kt` | MethodChannel `rhine.music.database/nodehost`、EventChannel `.../events`；prepare/start/status；staging→rename 原子切换；prepare 返回值始终含 `state`，start 参数类型错误统一映射 `invalid_arguments`；`nativeStart` 返回 false 时状态回 `READY`，可重试；`attach` 在 messenger 相同且通道已存在时直接返回；首次挂载或 messenger 变化时重绑 |
| `.../node/NodeBundle.kt` | `bundle.json` 白名单、路径穿越防护、逐文件 size+sha256、版本戳；拒绝把 `bundle.json`/`.bundle-stamp.json` 作为内容条目；必需 `MusicBridge/ios-runtime.cjs`、`MusicBridge/worker.cjs` |
| `.../node/NodeStartRequest.kt` | port 1..65535、token 长度 16..512 且仅可打印 ASCII `0x21..0x7E` |
| `.../MainActivity.kt` | `super.onCreate` 之后调用 `WindowCompat.setDecorFitsSystemWindows(window,false)`（避免 FlutterActivity 在 super 末尾覆盖 legacy visibility）；仅 API 29+ 导航栏透明（系统有对比度兜底），API 24–28 导航栏保留主题色；状态栏未在 `styles.xml` 定义，保留 Flutter 默认，不是全版本透明；API 28+ 刘海 `shortEdges`；`FlutterEngineCache` 复用 `rhine-main-engine`；`configureFlutterEngine` 中 `NodeHost.attach` |
| `android/app/src/test/kotlin/.../NodeBundleTest.kt`、`NodeStartRequestTest.kt` | 24 个 JVM 单测（17 + 7，未执行） |
| `scripts/prepare-flutter-android-bundle.cjs` | 下载/校验 nodejs-mobile、跑 `bundle-bridge`、生成 `assets/node` 与 `bundle.json`；libnode 按 `version+archive sha+libnode sha` 分桶解压并校验 `libnodeSha256`（缓存不符先删再解一次，marker 校验后才写）；libnode 与 assets 均先 staging 再原子 rename，staging/backup 位于 `android/app/build/tmp/node-bundle/` 而非 assets 源集；`replaceAssets` 先创建 assets 父目录，干净 checkout 不依赖旧目录 |
| `scripts/check-libnode-16kb.sh` | 只读静态检查 libnode 的 `LOAD` 段对齐为 16384 的整数倍；兼容 bash 3.2，可从任意目录调用；工具缺失 exit 2，产物不合格 exit 1 |
| `android/.gitignore` | 忽略生成的 `jniLibs/` 与 `assets/node/` |

提交（分支 `flutter-m0-android`）：

- `89493eb` 初始化 Flutter 项目结构并配置 Android 平台
- `d0bdd0b` 阶段一（Manifest/Gradle/CMake/JNI）
- `a904d98` 阶段二（Kotlin 宿主 + 单测）
- `1e40339` 阶段三（原生输入准备脚本 + M0 检查清单）
- `629d854` 收紧 nodehost 的 JNI 入参与脚本可读性校验
- `b33bf72` 修正 nodehost 字符串读取的 JNI 异常与 NUL 校验
- `17fdde5` 加固 NodeHost 生命周期与 NodeBundle 清单校验
- `9db6037` 启用 edge-to-edge 并校正 Impeller 与原生构建配置
- `e3590f7` 收紧 nodehost 失败路径的日志与回滚顺序
- `0245c7a` 校验 libnode 指纹并加固 bundle 资源与 16KB 检查
- `d94a536` 校正 NodeHost 通道重绑定注释
- `3d2b40b` 更新 M0 原生检查清单与 release 渲染结论
- `935ce51` 对齐 bundle gate 与运行时的路径规则
- `6ce7ffe` 修正检查清单中的 16KB 与 attach 结论
- `f299bc2` 修正 NodeHost 重试与参数类型边界
- `4205ecd` 校正 M0 门禁状态并补全阶段提交
- `5278a00` 补充 M0 未决门禁与跨端契约
- `56412c8` 拒绝非整数端口入参
- `c5a9a8f` 更新 M0 JVM 单测计数
- `774310c` 补充 M0 结论与 start 消息契约
- `6073871` 修正 edge-to-edge 时序与系统栏透明
- `94b81b2` 修正 attach 与配置变更注释
- `968c69d` 修正 edge-to-edge 的清单状态
- `896a5dc` 隔离 bundle 暂存目录并加固解压缓存
- `65a8137` 区分 16 KB 检查的工具缺失与产物不合格
- `1bb463d` 记录 bundle 暂存与 16KB 检查状态
- `80be9fe` 保留崩溃回退目录并显式忽略构建产物
- `8d2d7ad` 补齐 M0 检查清单的提交与设备边界
- `4adf8b4` 创建 bundle 资源父目录以支持干净 checkout
- `7bdba13` 统一 prepare 状态与参数异常边界
- `7587d5a` 避免低版本系统栏对比度回归

以上为来源分支的既有序列。本次固定 M0 来源为独立 worktree 提交
`03dda9994388c70a566a6ae93a3cd74343397ffb`（parent `43fa75c`，title-only
`fix(android): 整合 M0 NodeHost 状态、系统栏与资源目录修正`；3 files，+10/−8）。
其 `MainActivity.kt`、`NodeHost.kt`、`scripts/prepare-flutter-android-bundle.cjs`
三个 blob 与来源 `e7ab199` 逐字一致；`e7ab199` 是来源分支的 docs 同步提交
（本清单的系统栏口径即据此校准；上述三个提交是 `e7ab199` 之前的源码修正）。审查回执：
`012ed3f6-0433-4ed7-8c8f-cade340014a0`（ginka / deepseek-v4.1-flash / max，
只读递归）2026-11-08 11:08 返回 `APPROVE_WITH_MINOR`，无代码 finding。
本次同步只改本文档，不改源码，不改变任何 gate 结论。

## 2. 构建前置（本任务均未执行）

1. 安装 Node 依赖并生成桥接源：先在仓库根运行 `npm ci`（提供 esbuild；根 `npm install` 不会创建
   `output/resources/MusicBridge/node_modules`），再运行
   `RHINE_ANDROID_BUILD=1 node scripts/build.cjs --resources-only`（需要 `output/resources/MusicBridge/node_modules`）。
   需要 Node >= 16.7（`fs.cpSync`）与 curl >= 7.71（`--retry-all-errors`）；bundle-bridge 的 esbuild target 是 node18。
2. 主机工具：`curl`、`unzip`、JDK 17、Android SDK/NDK（Flutter 自带版本即可）、`llvm-readelf` 或 `readelf`。
3. 生成原生输入：

   ```sh
   node scripts/prepare-flutter-android-bundle.cjs
   ```

   产物：
   - `android/app/src/main/jniLibs/arm64-v8a/libnode.so`（大小与 SHA-256 对照 `vendor/nodejs-mobile/android-source.json`）
   - `android/app/src/main/assets/node/bundle.json` 与 `MusicBridge/`、`data/`、`modules/`
4. 静态预检 16 KB 页对齐（不构建、不安装）：

   ```sh
   bash scripts/check-libnode-16kb.sh
   ```

5. release gate（Gradle 任务 `verifyM0NativeInputs`，未运行）：校验 libnode 的 `libnodeBytes`/`libnodeSha256`、
   `bundle.json` 的 format/bundleVersion/path/size/sha256/路径包含关系，以及必需 MusicBridge 条目。
6. 出包（device-gated，未运行）：

   ```sh
   flutter build apk --debug
   # release：flutter build apk --release
   ```

   缺少 libnode 时 debug 仍可出纯 Dart 包（无 Node）；release 会被 `verifyM0NativeInputs` 拒绝。
   若准备 libnode 之前已经 sync 过 Gradle，必须重新 sync：`cmakeConfigured` 在配置阶段求值，
   否则 `verifyM0NativeInputs` 会直接拒绝 release（不会产出缺 nodehost 的包）。本阶段只打 `arm64-v8a`；主机 x86_64 上的标准 Android 15
   模拟器是 x86_64，装不上该 APK，M0 #1/#2/#5/#6 需 arm64 真机或 arm64 AVD。

## 3. M0 退出标准逐项

| # | 计划要求 | 验证方法（待执行） | 状态 |
| --- | --- | --- | --- |
| 1 | arm64 冷启动首启 ≤10s、后续 ≤5s、无 native crash | `adb shell am start` + `adb logcat -s RhineNodeHost flutter`；杀进程复测 | 阻塞：Dart 尚未调用 `NodeHost.prepare/start`；无设备 |
| 2 | 解压完成到 Node 握手 ≤3s、`/native/netease/search` ≥20 条、Worker stderr 进 logcat | 看 Dart 控制面计时与 `stderr` 事件；`stderrLog:true` 时必须由 Dart 转 logcat | 阻塞：Dart 控制面未实现；无设备 |
| 3 | 网易云一首 ≥30s 暂停/继续/seek、锁屏媒体控制 | 真机播放 + 锁屏/通知栏操作 | 阻塞：`just_audio`/`audio_service` 未接入；无设备 |
| 4 | 锁屏队列自动续播 ≥2 首 | 真机播放队列 + 锁屏等待 | 阻塞：队列/`audio_service` 未实现；无设备 |
| 5 | 竖/横屏保持 + 旋转 10 次不崩 | 真机旋转；Manifest 未固定方向 | 未验证（无设备）；播放不中断还依赖 #3 |
| 6 | Android 15 16KB 页模拟器能加载 libnode | `bash scripts/check-libnode-16kb.sh` 已失败；AVD 仅作确认，预计同样失败，需先重编/替换 nodejs-mobile 产物 | **静态预检失败**：4 个 LOAD 段 Align=0x1000 不是 0x4000 的整数倍（exit 1）；设备验证仍待执行 |

## 4. 已知风险 / 待办

1. **release 不能强制 Vulkan**：Flutter 3.47.8 的 `FlutterEngineFlags.java:162` 中
   `ImpellerBackend` 的 `allowedInRelease=true`，所以 Manifest 里的 `vulkan` 会被读入；
   但 `flutter_main.cc:283-292` 的 `opengles`/`vulkan` 分支包在 `#ifndef FLUTTER_RELEASE` 内，
   release 的 `SelectedRenderingAPI` 只会在满足条件时返回 `kImpellerAutoselect`（294-297），
   否则 `kSkiaOpenGLES`。因此 release 实际走自动选择；Vulkan 不可用时的 3D 降级需 Dart
   `SceneBackend` 运行时检测。Manifest 中的 `ImpellerBackend=vulkan` 只对 debug/profile 有意义。
   新增 gate：`adb shell getprop ro.hardware.egl` 必须 ≠ `VIVANTE`；release 必须用 logcat 确认实际
   后端为 Vulkan——若落到 `kSkiaOpenGLES`，Impeller 与 Flutter GPU 都不可用。
2. **libnode 不能同进程重启**：`node::Start` 只允许一次；退出后 `NodeHost.start` 返回
   `runtime_exited`，只能由系统杀进程重来。
3. **16KB 页（当前 blocker）**：nodehost 已链接 16KB 对齐参数，但预编译 `libnode.so`
   （62,475,584 字节，SHA-256 `7c907316beb6e78e34495926c9ac1befe079369b14650d508ea812929258250c`）
   的 4 个 LOAD 段 Align 均为 `0x1000`。审查时对 nodejs-mobile v18.20.4 归档解出的 libnode
   执行静态 `readelf` 得到该结果；本 worktree 当前未生成 `jniLibs/`，直接跑脚本会先报缺文件。
   `-Wl,-z,max-page-size=16384` 只作用于 nodehost，不会改变 libnode；
   M0 #6 必须重编 nodejs-mobile 或换用合规产物，而不是改 APK 对齐。
   release gate 只校验字节数/SHA 与 `bundle.json`，**不包含 LOAD 段页对齐**，因此 gate 绿
   不等于 #6 通过；`check-libnode-16kb.sh` 必须作为独立必跑项。
4. **libc++_shared.so**：`ANDROID_STL=c++_shared` 由 AGP/NDK 打包，需用 `unzip -l app-debug.apk`
   确认 APK 内同时存在 `lib/arm64-v8a/libc++_shared.so` 与 `libnode.so`、`libnodehost.so`。
   `llvm-readelf -d` 对真实 libnode 实测 `NEEDED` 为 `libm.so`、`libdl.so`、`liblog.so`、
   `libc++_shared.so`、`libc.so`；除 `libc++_shared.so` 外均由系统提供。
5. **首启解压体积**：`worker.cjs` 约 14 MB（估计值，随构建变化）+ upstream/data；当前每次 bundleVersion/versionCode
   变化都全量重解压，M0 接受，后续可做差分。
6. **Gradle Kotlin 插件**：`android.builtInKotlin=false`，原模板未显式应用 KGP，本次在
   `android/app/build.gradle.kts` 补了 `org.jetbrains.kotlin.android`；需 Gradle sync 后确认无版本冲突。
7. **Worker stderr → logcat**：native 只记录 runtime 退出码；Worker 的 stderr 由 `ios-runtime.cjs`
   通过控制面 `{type:'stderr'}` 发给 Dart，必须由 Dart 侧在 `stderrLog:true` 时写 logcat。
   这是跨边界待办，不属于本次可改的 Dart 范围。`start` 消息还必须带 `TMPDIR`、
   `RHINE_QQ_DEVICE_STATE_PATH`、`RHINE_KUGOU_DEVICE_STATE_PATH`、`RHINE_KUGOU_EDITION`
   （路径可由 `prepare()` 返回值提供），否则 Node 侧状态目录/版本行为不完整。
8. **Activity 重建**：MainActivity 用 `FlutterEngineCache` 复用 engine；旋转/分屏由 Manifest 的
   `configChanges`（`orientation|screenSize|smallestScreenSize|screenLayout|density|uiMode`）处理，
   不重建 Activity；即使重建也拿到同一 engine，`BinaryMessenger` 不变。`NodeHost.attach` 在
   messenger 相同且 `methodChannel` 已存在时直接返回，保留 EventChannel 订阅；只有首次挂载或
   将来 shell 换成新 engine（messenger 变化）时才重绑。运行时状态保留在 `NodeHost` object 里，
   不随 Activity 重建。
9. **明文流量**：未设置全局 `usesCleartextTraffic`，只记录不改；loopback 由 Node 原生 socket 连接，
   不受 Android 网络安全配置拦截。
10. **单元测试未执行**：按约束没有跑 Gradle/JVM 测试；代码走查覆盖了 JNI 签名、路径与状态机，但不能替代执行。
11. **release gate 的输入依赖**：`verifyM0NativeInputs` 读取 `vendor/nodejs-mobile/android-source.json`
    的 `libnodeBytes`/`libnodeSha256`；这两个字段缺失或与 `libnode.so` 不符会拒绝 release。
12. **nativeStart 失败只回传布尔**：Kotlin 只能区分成功/false，具体原因（端口、路径、claim、线程创建）
    只在 logcat；M0 接受，后续可改为错误码。
13. **token 字符集是跨端隐形契约**：Dart 必须生成 16..512 个可打印 ASCII（`0x21..0x7E`）字符；
    建议用 32 字节随机数的 base64url/hex。控制字符或非 ASCII 会被 `NodeStartRequest` 拒绝为
    `invalid_arguments`，错误只回到 Dart，Kotlin 无日志。
14. **`prepare()` 成功 ≠ native 可用**：`loadNativeLibraries` 失败只置 `nativeLoaded=false`，
    `prepareBlocking` 仍可能解压完成并返回 `READY`；Dart 必须用 `status().nativeLoaded` 判断，
    否则要到 `start()` 才收到 `native_unavailable`。
15. **edge-to-edge 的 API 差异未验证**：已按静态审查把 `WindowCompat.setDecorFitsSystemWindows`
    挪到 `super.onCreate` 之后；现在只在 API 29+ 把导航栏设透明（系统有对比度兜底），API 24–28
    导航栏保留主题色，避免浅色背景下三键按钮不可见；状态栏未在 `styles.xml` 定义 `statusBarColor`，
    保留 Flutter 默认，不是本文设置的全版本透明。API 28+ 设 `shortEdges`。API 24–29 的三键导航栏
    覆盖、API 30+ 的 fitInsets 复位仍需真机确认（设备 gate）；源码事实不等于视觉对齐。
    若 Dart 之后调用 `setSystemUIOverlayStyle`，会覆盖这里的设置，需重新核对。
    不要在 Dart 使用 legacy `SystemChrome.setEnabledSystemUIMode`，否则会关闭 edge-to-edge。

## 5. 依赖与边界

- 原生二进制：nodejs-mobile v18.20.4 的 `libnode.so`，62,475,584 字节，
  SHA-256 `7c907316beb6e78e34495926c9ac1befe079369b14650d508ea812929258250c`。本轮只链接预编译产物、
  未重编；M0 #6 的 16KB 合规化需另起重编 nodejs-mobile 或换用合规产物。
- JS 资源：`scripts/bundle-bridge.cjs`（`RHINE_ANDROID_BUILD=1`）+ `MusicBridge/ios-runtime.cjs`
  + `data/`、`modules/`，布局与 Qt resources 一致（`MusicBridge/` 与 `data/` 同级）。
- 不改：Dart `lib/`、`pubspec.yaml`、`main.dart`、计划文件；不改签名与包名。
- 控制面方向：Dart 先 `ServerSocket.bind(127.0.0.1, 0)`，把 port+token 交给原生；Node 主动连接并以
  token 作为首条消息。原生只负责启动，不监听端口。token 长度 16..512、仅可打印 ASCII
  （`0x21..0x7E`），建议 32 字节随机数的 base64url/hex。
