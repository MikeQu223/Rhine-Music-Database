# Flutter Android M0 原生集成检查清单

范围：本 worktree 的 M0 原生承载（Manifest/Gradle/CMake/JNI/Kotlin 宿主/首启资源）。
**本清单是待执行清单，不是 gate 通过证明**：按任务约束，本阶段没有运行 flutter/dart、Gradle、
adb 或任何真机/模拟器验证，JVM 单测也只编写未执行。所有 device-gated 项状态均为「未验证」。

## 1. 已落地的代码

| 文件 | 作用 |
| --- | --- |
| `android/app/src/main/AndroidManifest.xml` | 6 个权限、`allowBackup=false`、`EnableFlutterGPU=true`、`ImpellerBackend=vulkan`；未写 `screenOrientation` |
| `android/app/build.gradle.kts` | `minSdk=24`（不用 `flutter.minSdkVersion`）、`abiFilters=arm64-v8a`、`-DANDROID_STL=c++_shared`、libnode 存在才注册 CMake、release `verifyM0NativeInputs` 硬门禁、JVM 单测依赖 |
| `android/app/src/main/cpp/CMakeLists.txt` | IMPORTED `rhine_node` 只链接 `jniLibs/arm64-v8a/libnode.so`；`nodehost` 使用 `-Wl,-z,max-page-size=16384` |
| `android/app/src/main/cpp/nodehost.cpp` | JNI 入口：8 MiB 栈 pthread → `node::Start(4, argv)`；argv 生命周期覆盖运行时；logcat 记录退出码；`onRuntimeExited(I)V` 回调 |
| `android/app/src/main/kotlin/rhine/music/database/node/NodeHost.kt` | MethodChannel `rhine.music.database/nodehost`、EventChannel `.../events`；prepare/start/status；staging→rename 原子切换 |
| `.../node/NodeBundle.kt` | `bundle.json` 白名单、路径穿越防护、逐文件 size+sha256、版本戳 |
| `.../node/NodeStartRequest.kt` | port 1..65535、token 非空且 ≥16 字符 |
| `.../MainActivity.kt` | `configureFlutterEngine` 中 `NodeHost.attach` |
| `android/app/src/test/kotlin/.../NodeBundleTest.kt`、`NodeStartRequestTest.kt` | 17 个 JVM 单测（未执行） |
| `scripts/prepare-flutter-android-bundle.cjs` | 下载/校验 nodejs-mobile、跑 `bundle-bridge`、生成 `assets/node` 与 `bundle.json` |
| `android/.gitignore` | 忽略生成的 `jniLibs/` 与 `assets/node/` |

提交：
- 阶段一 `d0bdd0b2d35dbb7656b2655995d6ac01da9a6c29`（Manifest/Gradle/CMake/JNI）
- 阶段二 `a904d9841e0f607ca8c8e15993ef9f032e1bf061`（Kotlin 宿主 + 单测）

## 2. 构建前置（本任务均未执行）

1. 安装 Node 依赖并生成桥接源：`npm install && npm run build`（需要 `output/resources/MusicBridge/node_modules`）。
2. 主机工具：`curl`、`unzip`、JDK 17、Android SDK/NDK（Flutter 自带版本即可）。
3. 生成原生输入：

   ```sh
   node scripts/prepare-flutter-android-bundle.cjs
   ```

   产物：
   - `android/app/src/main/jniLibs/arm64-v8a/libnode.so`（SHA 校验 `vendor/nodejs-mobile/android-source.json`）
   - `android/app/src/main/assets/node/bundle.json` 与 `MusicBridge/`、`data/`、`modules/`
4. 出包（device-gated，未运行）：

   ```sh
   cd android && ./gradlew :app:assembleDebug
   ```

   缺少 libnode 时 debug 仍可出纯 Dart 包（无 Node）；release 会被 `verifyM0NativeInputs` 拒绝。

## 3. M0 退出标准逐项

| # | 计划要求 | 验证方法（待执行） | 状态 |
| --- | --- | --- | --- |
| 1 | arm64 冷启动首启 ≤10s、后续 ≤5s、无 native crash | `adb shell am start` + `adb logcat -s RhineNodeHost flutter`；杀进程复测 | 未验证（无设备） |
| 2 | 解压完成到 Node 握手 ≤3s、`/native/netease/search` ≥20 条、Worker stderr 进 logcat | 看 Dart 控制面计时与 `stderr` 事件；`stderrLog:true` 时必须由 Dart 转 logcat | 未验证；stderr 落 logcat 属 Dart 控制面职责（见 §4.7） |
| 3 | 网易云一首 ≥30s 暂停/继续/seek、锁屏媒体控制 | 真机播放 + 锁屏/通知栏操作 | 未验证 |
| 4 | 锁屏队列自动续播 ≥2 首 | 真机播放队列 + 锁屏等待 | 未验证 |
| 5 | 竖/横屏保持 + 旋转 10 次不崩 | 真机旋转；Manifest 未固定方向 | 未验证 |
| 6 | Android 15 16KB 页模拟器能加载 libnode | 16KB 页 AVD 安装启动；失败则用 `-Wl,-z,max-page-size=16384` 重编 nodejs-mobile | 未验证；预编译 libnode 的页对齐未知 |

## 4. 已知风险 / 待办

1. **ImpellerBackend 在 release 被引擎忽略**：`FlutterEngineFlags` 中该 Flag `allowedInRelease=false`，
   且 `flutter_main.cc` 的 opengles/vulkan 分支在 `#ifndef FLUTTER_RELEASE` 内。Manifest 仍按计划写
   `vulkan`，但 release 实际走自动选择；Vulkan 不可用时的 3D 降级需 Dart `SceneBackend` 运行时检测。
   已上报 lead，等待决策。
2. **libnode 不能同进程重启**：`node::Start` 只允许一次；退出后 `NodeHost.start` 返回
   `runtime_exited`，只能由系统杀进程重来。
3. **16KB 页**：nodehost 已链接 16KB 对齐参数，但预编译 `libnode.so` 是否满足需模拟器/真机确认；
   不满足时按计划重编 nodejs-mobile，而不是改 APK 对齐。
4. **libc++_shared.so**：`ANDROID_STL=c++_shared` 由 AGP/NDK 打包，需用 `unzip -l app-debug.apk`
   确认 APK 内同时存在 `lib/arm64-v8a/libc++_shared.so` 与 `libnode.so`、`libnodehost.so`。
5. **首启解压体积**：`worker.cjs` 约 14 MB + upstream/data；当前每次 bundleVersion/versionCode
   变化都全量重解压，M0 接受，后续可做差分。
6. **Gradle Kotlin 插件**：`android.builtInKotlin=false`，原模板未显式应用 KGP，本次在
   `android/app/build.gradle.kts` 补了 `org.jetbrains.kotlin.android`；需 Gradle sync 后确认无版本冲突。
7. **Worker stderr → logcat**：native 只记录 runtime 退出码；Worker 的 stderr 由 `ios-runtime.cjs`
   通过控制面 `{type:'stderr'}` 发给 Dart，必须由 Dart 侧在 `stderrLog:true` 时写 logcat。
   这是跨边界待办，不属于本次可改的 Dart 范围。
8. **Activity 重建**：`NodeHost.attach` 幂等；若未来 shell 改为销毁/重建引擎，旧 messenger 不会自动迁移。
9. **明文流量**：未设置全局 `usesCleartextTraffic`，只记录不改；loopback 由 Node 原生 socket 连接，
   不受 Android 网络安全配置拦截。
10. **单元测试未执行**：按约束没有跑 Gradle/JVM 测试；静态检查覆盖了签名、路径与状态机，但不能替代执行。

## 5. 依赖与边界

- 原生二进制：nodejs-mobile v18.20.4（`libnode.so`，47.2 MB 量级），只链接不重编。
- JS 资源：`scripts/bundle-bridge.cjs`（`RHINE_ANDROID_BUILD=1`）+ `MusicBridge/ios-runtime.cjs`
  + `data/`、`modules/`，布局与 Qt resources 一致（`MusicBridge/` 与 `data/` 同级）。
- 不改：Dart `lib/`、`pubspec.yaml`、`main.dart`、计划文件；不改签名与包名。
- 控制面方向：Dart 先 `ServerSocket.bind(127.0.0.1, 0)`，把 port+token 交给原生；Node 主动连接并以
  token 作为首条消息。原生只负责启动，不监听端口。
