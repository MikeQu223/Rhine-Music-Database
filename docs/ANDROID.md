# Android（arm64-v8a）构建与平台说明

Android 版本只支持一个 ABI：`arm64-v8a`。目标设备是 Android 9（API 28）以上的手机与平板，界面固定横屏。默认用工作区内的调试密钥签名，可以直接侧载；项目根存在发布密钥时会自动改用它，产物加 `-signed` 后缀。

## 1. 环境与构建

### 1.1 前置条件

| 依赖                  | 要求                                                                                                                                                    |
| --------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Qt 6.12.0 Android kit | 两选一：Qt 在线安装器的 `Android` 组件（`android_arm64_v8a`，默认找 `~/Qt/6.12.0/android_arm64_v8a`），或用仓库里的 `third_party/qt` 自行构建（见 1.2） |
| Android SDK           | 至少一套 `platforms/android-*`（Qt 的 Java 库按最高版本编）和一套 `build-tools`；默认找 `~/Android/Sdk`                                                 |
| Android NDK           | r27 及以上；默认用 `$ANDROID_SDK_ROOT/ndk` 下版本号最大的那一套                                                                                         |
| JDK                   | **三个用途三个区间**：① `build:qt:android` 的 Qt 交叉编译要求 **17–21**（Qt 的 `find_package(Java Development)` 不认 22+，系统 JDK 27 与 Android Studio jbr 25 都不行）；② Gradle 9 出包要求 17–25；③ javapatch 的 sha256 门禁要求 **javac 27.0.x**。默认找 `output/android-work/jdk/`——**放一份 JDK 21 即同时满足 ①②**，③ 用系统 javac 或把上游 JDK 27 也解压进去。JDK 缺失时脚本会 fail-fast 并给出放置命令（此前是静默拿不存在的路径，错误要等到 qtbase configure 才炸且不含 JDK 字样） |
| Node.js               | 构建脚本与桥接打包使用，版本要求与桌面构建相同                                                                                                          |

路径可以用环境变量覆盖：`RHINE_ANDROID_QT`、`JAVA_HOME`、`ANDROID_SDK_ROOT`、`ANDROID_NDK_ROOT`。Gradle 缓存默认用标准的 `~/.gradle`；搬进工作区会让 wrapper 与 AGP 依赖重新下载几百 MB。要让构建完全落在工作区里，把 `RHINE_GRADLE_HOME` 指到任意目录即可。

JDK 21 就位的标准操作（2026-11-20 在本机踩过：`JAVA_HOME` 未设且 `output/android-work/jdk/` 为空，`toolchain.jdkHome` 静默返回不存在路径，qtbase configure 阶段才炸且报错不含 JDK 字样；已加 fail-fast）：

```sh
mkdir -p output/android-work/jdk
curl -L --fail -o output/android-work/jdk/temurin21.tar.gz \
  "https://api.adoptium.net/v3/binary/latest/21/ga/linux/x64/jdk/hotspot/normal/eclipse"
tar xzf output/android-work/jdk/temurin21.tar.gz -C output/android-work/jdk/
```

`--check` 会把 JDK 项列为 `ok/MISS`，先跑一次比盲跑省事：`npm run build:qt:android -- --check`。

### 1.2 从固定提交构建 Qt kit

Qt 6.12 的 Android 预编译包没有公开下载，Qt 在线仓库的 Android 组件只到 6.6.3。仓库把用到的五个模块按 `v6.12.0` 标签记成 submodule，和 FFmpeg、dxc 一样用 pinned-commit 固定版本：

```sh
git submodule update --init --depth 1 third_party/qt
npm run build:qt:android          # 只体检：npm run build:qt:android -- --check
```

脚本按 `OpenSSL（静态）→ qtbase → qtshadertools → qtdeclarative → qtsvg → qtmultimedia` 的顺序交叉编译，产物装到 `output/dependencies/qt-android`，中间构建树在 `output/qt-android-build`。换 Qt 版本时改 `.gitmodules` 里的 `branch` / `pinned-commit` 和脚本里的 `qtVersion`，再带 `--force` 重跑。

submodule 的源码补丁（Vulkan surface 竞态修复等，见 `scripts/qt-android-patches.cjs`）按内容锚点在构建期应用到 `third_party/qt/qtbase` 工作树，构建结束（成功或失败）在 `finally` 里 `git checkout` 还原——**submodule 始终保持干净**，`git status` 不会挂 `-dirty`；构建中断遗留的 dirty 也会被下次运行的 finally 收拾。补丁只存在于编译期，装出来的 kit 已包含补丁产物。

host 侧工具（moc、rcc、qsb、qmlcachegen）用系统 Qt 6.12（`RHINE_HOST_QT`，默认 `/usr`）。版本必须与目标一致，否则 Qt 的 configure 会直接报错。

Qt 的 jar 规则是 `cmake -E env ANDROID_SDK_ROOT=… gradlew …`，`JAVA_HOME` 只能靠继承调用方的环境。脚本给 configure、build、install 每一步都注入 `JAVA_HOME`（指向 JDK 21），并在生成的 `build.ninja` 里给这些 Gradle 规则补上同一个 `JAVA_HOME`。构建被打断后直接重跑 `ninja`，也不会退回系统默认的 Java 27。

OpenSSL 采用静态链接。APK 的 `lib/arm64-v8a/` 只接受 `lib*.so` 形态，带版本号的 `libssl.so.3` 塞不进去；静态库直接进 `libQt6Network.so`，既没有 SONAME 问题，也不用额外往包里加两份 `.so`。

### 1.3 构建 APK（Qt 直接出包；2026-11-17 起已停用，见 §1.3.1）

```sh
npm run build:android
```

只体检不出包，几秒内跑完，缺什么直接列出来：

```sh
npm run build:android -- --check
```

脚本按顺序做四件事：

1. 解包 pin 住的 nodejs-mobile Android 包（`vendor/nodejs-mobile/android-source.json`，校验 sha256），取出 `bin/arm64-v8a/libnode.so`。
2. 准备资源：`scripts/build.cjs --resources-only` 生成场景与字体，再用 `RHINE_ANDROID_BUILD=1` 打一份 Node 18 语法的桥接 bundle，最后按白名单组装到 `output/android-resources`。
3. 用 kit 里的 `qt-cmake` 配置 `output/android-build`，再构建 `apk` 目标（走 Gradle）。
4. 跑 `zipalign` 和 `apksigner`，签出 `output/RhineMusicDatabase-<版本>-android-arm64-v8a.apk`（用发布密钥时末尾多 `-signed`），最后用 `scripts/audit-android.py` 校验 ABI、横屏声明、权限与签名。

`ANDROID_USER_HOME` 指向 `output/android-work`。脚本只签名，不安装，也不调用 `adb`，真机验收不在这里做。

### 1.3.1 当前打包路径：由 Flutter 工程产出

2026-11-17（`83cdb2b`）起纯 Qt 的 APK 打包被堵死（`scripts/build-android.cjs` 直接拒绝），Android 包只由 Flutter 工程产出。Qt 侧的 `build:qt:android` 仍然负责编 kit（§1.2），但不再直接出包：

先编 Qt 侧运行时，再由 Flutter 出包。CI 与本地共用同一个入口脚本（`scripts/build-flutter-android.cjs`），不要再手拼下面的命令：

```sh
# release（与 CI 完全一致）
npm run build:flutter:android

# debug
npm run build:flutter:android -- --debug
```

脚本按顺序执行：

1. `node scripts/build-android.cjs --prepare-only` 准备 nodejs-mobile 与 Android 资源；
2. 配置 `output/qt-android-flutter`（`RHINE_FLUTTER_HOST_ONLY=ON` + `QT_NO_GLOBAL_APK_TARGET_PART_OF_ALL=ON`），构建 `RhineMusicDatabase_prepare_apk_dir`；
3. 用宿主 Qt 的 `androiddeployqt --aux-mode` 落 staging（libs / jar / assets / `res/values/libs.xml`）。脚本按 `<host>/bin` → `<host>/lib/qt6/bin` → `<host>/lib64/qt6/bin` → PATH → kit 的 `bin` 顺序找它：发行版包（如 Fedora）把它放 `lib/qt6/bin` 而非官方安装器的 `bin/`，交叉编译的 kit 也不产出该工具（qtbase 的工具门控 `qt_internal_return_unless_building_tools`）；
4. `flutter build apk --<mode> --split-per-abi --target-platform android-arm64 --android-project-arg=rhineJavacHome=<javac 27> --android-project-arg=force-version-code-ignoring-abi=true`。

依赖定位与 JDK 选择也由脚本统一处理：Gradle 用 JDK 17–25（`RHINE_GRADLE_JDK` > `JAVA_HOME` > Android Studio JBR），`patchQtAndroidJar` 单独用 javac 27（`RHINE_JAVAC_HOME` / `JDK27_HOME`），两者互不干扰。CI 只额外负责装 SDK/NDK/宿主 Qt 与缓存 kit，出包命令与本地相同。

- 部署目录读取顺序：`-PrhineQtAndroidDeployDir` > `RHINE_QT_ANDROID_DEPLOY_DIR` > 缺省 `output/qt-android-flutter/Qt/android-build`（`android/app/build.gradle.kts:158-184`）。缺 `libs/arm64-v8a` 或 `res/values/libs.xml` 时**配置阶段**直接失败，不允许静默产出没有 Qt 运行时的空场景包。
- **入口层级**：`npm run` 与裸 `flutter build apk` 是同一条流水线的两个入口，不是两套构建。`npm run build:flutter:android` 只是 `package.json` 的别名，指向编排脚本，脚本最后一步调的就是 `flutter build apk`。裸命令"也能出包"的原因：`android/app/build.gradle.kts:271-278` 的 `sourceSets` 把磁盘上的 staging（`libs/`、`assets/`、`res/`）直接挂成 `jniLibs`/`assets`/`res`，gradle 只认目录现状、不验证出处——staging 缺失时配置阶段失败（上一条），staging 是旧的则照打。于是裸命令只执行了流水线最后一步，静默跳过：资源收集（qrc 输入陈旧）、CMake configure 钉参（LTO/RGBA8/SIZE_OPT 档位不保证）、主 so 编译（旧 `libRhineMusicDatabase` 直接进包）、`--split-per-abi --target-platform android-arm64`（出 universal 胖包）与 `force-version-code-ignoring-abi=true`（versionCode +2000 → 81900，机制见下）、末尾的 aapt2 断言。裸命令只允许在 staging 与 native 均未变化时快速重打 Dart 层，且必须自行补齐上述参数；任何正式产物一律走 `npm run`。
- `npm run build:android` 自 2026-11-17 起在任何动作前 `process.exit(1)`（`scripts/build-android.cjs:23-37`），**不再产出** `output/android-build`；旧文档若让你指向它，那是封堵前的路径。
- Gradle 任务 `patchQtAndroidJar`（`android/app/build.gradle.kts:201`，实际调用 `apply.sh`）在打包前用 `android/app/javapatch/apply.sh` 按 class 内容 sha256 校验并替换 `QtEmbeddedDelegate`、`QtView`、`QtClipboardManager` 三个类。
- release 会启用 R8 与资源压缩（Flutter Gradle 插件的默认行为）。Qt 的 Java 桥与 QtLoader 按名字读取的资源没有静态引用，必须靠 `android/app/proguard-rules.pro`（保留 `org.qtproject.qt.android.**`）和 `android/app/src/main/res/raw/keep.xml`（保留 `qt_libs` / `use_local_qt_libs` 等）保活；否则设备上会停在 `QtLoader: Use local Qt libs is false`，随后全部 JNI 方法 `UnsatisfiedLinkError`。
- Impeller 关闭：`android/app/src/main/AndroidManifest.xml:37` 写 `io.flutter.embedding.android.EnableImpeller=false`，实际走 Skia(OpenGL)；崩溃链与量化结论见 `docs/flutter-migration/archive/qt-flutter-state-2026-11-19.md`。
- 产物是 `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`（debug 为 `app-arm64-v8a-debug.apk`）——`--split-per-abi` 让文件名带 ABI，且只切 arm64-v8a 一片，没有 universal APK；每次构建覆盖：必须另存独立文件名并记 sha256 与字节数，文件名本身不是证据。分片本身会让 Flutter 把 versionCode 改写成 `ABI 系数*1000 + pubspec build number`（arm64-v8a 系数 2，即 +2000，`FlutterPlugin.kt:659-676`）。本项目只出 arm64 一片，不需要 ABI 区分码，脚本因此显式传 `--android-project-arg=force-version-code-ignoring-abi=true` 关掉它：**APK 里的 versionCode 就等于 `pubspec.yaml` 的 `+N`**（`+79900` → 79900，不是 81900）。脚本末尾还会用 aapt2 断言这一点，偏移一旦回来直接出包失败，不会等发版时才发现版本号对不上。

### 1.4 CI

Android 构建是 `.github/workflows/desktop.yml` 里一个独立的 `android` job，与其他平台完全隔离。它失败不会影响同一工作流里的桌面和 iOS 构建，反过来也一样。

- 与本机走同一套脚本：CI 只准备环境与缓存 Qt kit，出包调用 `npm run build:flutter:android`（`scripts/build-flutter-android.cjs`），没有第二套流程。
- Qt kit 从五个 `third_party/qt` 子模块现场交叉编译。产物（`output/dependencies/qt-android` 与 `output/dependencies/openssl-android`）按「子模块提交 + 构建/补丁脚本内容 + NDK 与宿主 Qt 版本」做缓存键。缓存命中后几分钟出包，冷启动约两小时。
- 构建期补丁（`scripts/qt-android-patches.cjs`）在 CI 里同样按内容锚点生效，子模块保持干净。
- 产物默认用 `keytool` 现场生成的调试密钥签名，密钥不入库，所以每次运行的 APK 签名不同。要出可覆盖升级的发布包，在项目根放发布密钥即可，这两个文件不入库，CI 里不存在。
- 上传的 artifact 名为 `RHINE-MUSIC-DATABASE-Android-arm64`。它暂不进入桌面更新源：`scripts/release-version.cjs` 的 `distributionPlatforms` 只列桌面三平台与 iOS。

### 1.5 签名

默认使用调试密钥。第一次构建时由 `keytool` 生成到 `output/android-work/debug.keystore`（`storepass` 与 `keypass` 均为 `android`，别名 `rhine-debug`），产物名 `RhineMusicDatabase-<版本>-android-arm64-v8a.apk`。干净检出会重新生成密钥，所以 CI 出的包无法覆盖安装到同一台设备。

项目根同时存在下面两个文件时自动改用发布密钥：

| 文件                                    | 用途                                                                        |
| --------------------------------------- | --------------------------------------------------------------------------- |
| `Rhine-Music-Database.key`              | PKCS12 keystore。`.key` 后缀无法推断容器类型，脚本显式传 `--ks-type PKCS12` |
| `Rhine-Music-Database.key.password.key` | 密码文件，单行或两行                                                        |

两个文件都被 `.gitignore` 的 `*.key` 规则覆盖，不入库。只放其中一个会安静回退到调试密钥，日志里写明用了哪一把。产物名改成 `RhineMusicDatabase-<版本>-android-arm64-v8a-signed.apk`；`--unsigned` 出未签名包，不加 `-signed`。

密码以 `--ks-pass file:<密码文件>` 传给 apksigner，不进命令行、不进日志、不需要转义特殊字符。脚本只读取它来数行数：

- 单行（最常见，PKCS12 的库密码与私钥密码相同）：只给 `--ks-pass`，apksigner 会用同一个密码解私钥。
- 两行（两者不同）：第一行给库，第二行给私钥，脚本同时给 `--key-pass`。apksigner 对同一个 `file:` 是按行依次读取的，所以单行密码文件不能同时给两个密码选项，否则第二个会读到空密码。

可选环境变量：`RHINE_SIGN_KEY_ALIAS`（keystore 含多个 key 时指定别名，只有一个时 apksigner 自动选）、`RHINE_SIGN_KS_TYPE`（默认 `PKCS12`）。apksigner 的 stdin 被设为 EOF，密码不匹配会直接报错，不会挂住构建。

`scripts/optimize-apk.py` 的 zopfli 后处理用同一套判定重签，否则会把发布包改成 debug 密钥签名，导致无法覆盖安装。它的输出名是 `<原名>-zopfli-signed.apk`，显式 `-o` 时以用户给的名字为准。

## 2. 平台集成

### 2.1 横屏与窗口

Android 上的「横屏」由三件事共同保证，缺一件就会看到竖屏或旋转后重排：

1. 清单声明：`Qt/android/AndroidManifest.xml` 里 `android:screenOrientation="sensorLandscape"`。`sensorLandscape` 允许左右两个横屏方向，转 180° 时界面跟着翻转；`landscape` 会锁死一个方向，倒过来拿就是上下颠倒的画面。
2. 运行期再请求一次：`Qt/src/AndroidWindow.cpp` 通过 JNI 调 `Activity.setRequestedOrientation(SCREEN_ORIENTATION_SENSOR_LANDSCAPE)`。分屏、多窗口、进程被系统回收后重建 Activity 都可能把方向改回竖屏，只靠清单不够。
3. `configChanges` 必须包含方向与尺寸：清单里的 `orientation|screenLayout|screenSize|smallestScreenSize` 让旋转走 `onConfigurationChanged`，而不是重建 Activity。Qt 的渲染表面会跟着尺寸变化，不需要重走启动流程。

同一处 JNI 还负责另外两个窗口属性：`FLAG_FULLSCREEN`（隐藏状态栏）与 `FLAG_KEEP_SCREEN_ON`（播放时不息屏），以及 `setSystemUiVisibility` 的沉浸式粘滞模式（隐藏导航栏，边缘滑动临时唤出）。这些标志只能由 Android UI 线程修改，Qt 主线程直接调 JNI 会抛 `CalledFromWrongThreadException`，所以整段通过 `runOnAndroidMainThread` 投递。

清单里的 `android:resizeableActivity="false"` 表示固定横屏的 3D 面板没有合理的分屏布局。Android 12 起大屏可能忽略该标记，那时由 `configureAndroidWindow()` 重新请求横屏兜底。

### 2.2 权限

只申请普通权限，安装时不需要用户授权：

- `android.permission.INTERNET`：面板的全部内容来自远端接口。
- `android.permission.ACCESS_NETWORK_STATE`：判断当前是否联网，用于把请求失败区分为「无网络」与「接口报错」。
- `android.permission.FOREGROUND_SERVICE` 与 `FOREGROUND_SERVICE_MEDIA_PLAYBACK`：系统媒体控件的前台服务。后者是 targetSdk 34+ 对 mediaPlayback 类型的配套要求。
- `android.permission.POST_NOTIFICATIONS`：Android 13+ 的运行时权限，首次播放时申请。

存储权限不申请，Android 端不提供本地音乐扫描。

清单里的 `android:usesCleartextTraffic="true"` 是有意保留的。上游接口返回的部分试听与封面地址仍是 `http`，Android 9 起默认拒绝明文连接，表现为「封面灰块、试听无声」。

`android:glEsVersion="0x00030000"` 让低于 OpenGL ES 3.0 的设备在安装期就被过滤掉。自绘场景的着色器只烘了 GLSL ES 300，装上去也只会黑屏。触摸屏声明为 `required="false"`，电视盒和投屏设备也能安装。

### 2.3 Application、第三方 SDK 与 Gradle

Gradle 工程由 androiddeployqt 按 kit 里的模板（`<kit>/src/android/templates/build.gradle`）现场生成。包源目录里的同名文件会整份覆盖它，这是 Qt 应用添加第三方依赖的唯一入口。因此 `Qt/android/build.gradle` 是「模板逐字节副本 + 末尾追加段」：

- 上半部分来自当前 Qt 模板，不要手改。
- `// ===== RHINE additions below` 之后才是本项目的内容，包括 Clarity、Bugly 与 ABI 过滤。
- `scripts/build-android.cjs` 在构建前校验前缀。模板对不上就直接失败，不会静默沿用旧配置。升级 Qt 后跑一次 `node scripts/android-gradle-sync.cjs` 重新生成，追加段原样保留。

Clarity（会话行为分析，项目 ID `z8vbz4b078`）与 Bugly（崩溃上报，AppID `22c01c69b9`）都不在 `RhineApplication.onCreate()` 里无条件初始化。统一入口是 `ConsentStore.startSdks()`，只有启动许可闸门放行后才调用。清单的 `android:name` 仍要从 `org.qtproject.qt.android.bindings.QtApplication` 换成继承它的 `rhine.music.database.RhineApplication`。Qt 的启动 Activity 在 Qt 自己的 jar 里，插不了代码；Application 还能覆盖「后台任务唤醒进程」这条路径。初始化整段用 `try/catch` 包住，分析或上报 SDK 出问题不该拖垮面板本身。Clarity 日志级别取 `LogLevel.None`，排查初始化问题时可临时改 `Verbose`。

#### Clarity

依赖链是 `com.microsoft.clarity:clarity:3.10.0` → `kotlin-stdlib`、`protobuf-javalite`（Maven Central）、`com.android.installreferrer`（Google Maven）。两个仓库 Qt 模板都已声明，无需补配置。后者的清单会带进一条 `BIND_GET_INSTALL_REFERRER_SERVICE` 权限（Play 商店 signature 级，非 Play 渠道等于没有），`scripts/audit-android.py` 的白名单里注明了来源。`kotlin-stdlib` 只出现在 Clarity 的 runtime 变体里，编译期并不在 classpath 上。追加段里那条 `compileOnly` 只是防将来用到带 `kotlin.*` 签名的成员时，javac 抛出「cannot access kotlin.jvm.functions.Function2」这类没头没脑的错误。当前用法（`ClarityConfig(String)` 加 `setLogLevel`）不加它也编得过。`compileOnly` 不进 APK，运行期的 stdlib 由 Clarity 自己传递。

Clarity 的截屏方式是把 View 树重画进 Bitmap。反编译 `classes.jar` 可见 `Picture.beginRecording`、`Canvas`、`getDecorView`（配 `hardwareBitmapCache`），SDK 里没有 `PixelCopy`、`MediaProjection`、`SurfaceControl` 或 `AccessibilityNodeInfo`。Qt 的界面由 GPU 直接画到 Surface 上，不属于任何 View 的绘制内容，因此回放里永远没有画面，只有会话与点击事件。

2026-11-05 在 OPD2511 上验证过：

- Qt 默认的 SurfaceView 与强制 TextureView（`QT_ANDROID_SURFACE_CONTAINER_TYPE=1`）都试过。`dumpsys activity top` 确认视图树里已是 `QtTextureView`，`dumpsys SurfaceFlinger --list` 也没有 SurfaceView 层，容器确实换了，回放依旧空白。
- 同一时刻 `adb exec-out screencap -p` 能抓到完整界面（2880×1800，1.4 MB），说明像素存在，只是 Clarity 不读。

问题出在采集方式。元素遮罩、遮罩模式、换渲染后端都改变不了。若将来确实需要画面，只能换采集方式：基于 `PixelCopy` 的 SDK（例如 Sentry Session Replay 的 `isCaptureSurfaceViews`），或自己按帧抓取（`PixelCopy.request(SurfaceView, …)`，本项目已实测可取到画面）；再或者用 `MediaProjection` 录屏，每次会话都需要用户授权。

历史上曾尝试 TextureView、按时间调用 `Clarity.pause()/resume()`、登录失败事件化上报等手段绕开限制，都没能让 Clarity 产出画面，相关改动已撤回。Clarity 现在只承担会话与事件统计。

#### Bugly

依赖 `com.tencent.bugly:crashreport:4.1.9.7`（Maven Central），初始化在 `ConsentStore.startSdks()`：

```java
CrashReport.UserStrategy strategy = new CrashReport.UserStrategy(application);
strategy.setEnableNativeCrashMonitor(BUGLY_NATIVE_MONITOR);
CrashReport.initCrashReport(application, BUGLY_APP_ID, BUGLY_DEBUG, strategy);
```

官方要求用户授权隐私政策后再初始化，且不要放到异步线程。调用点是 `RhineApplication.onCreate()` 与 `ConsentActivity`，都在主线程，且都在许可闸门之后。AppID `22c01c69b9` 写在 `ConsentStore.BUGLY_APP_ID`。提供的 AppKey 不参与客户端初始化，它用于 Bugly 后台开放接口与符号表上传；本项目当前不上传符号表，因此没有写进仓库。若日后在 CI 里配置符号表上传，请放进 CI secret。

Bugly 只在 CN 放行时启动。欧盟地区许可文案只写 Clarity，其他地区没有许可流程，所以 `startSdks(context, region)` 只在 `region == REGION_CN` 时拉起 Bugly。后台任务唤醒进程时，地区从 `grantedRegion()` 读取。Clarity 则在所有放行的情况下启动。两个 SDK 各自记幂等标志，避免「先按其他地区启动 Clarity」挡掉随后 CN 同意下的 Bugly。

native 崩溃由 Bugly 接管（`BUGLY_NATIVE_MONITOR = true`）。AAR 里的 `libBugly_Native.so` 会注册自己的 SIGSEGV、SIGBUS、SIGABRT handler 并上报 tombstone 现场。为避免两套 handler 抢同一组信号，`Qt/src/main.cpp` 的 RHINE-SIGNAL 诊断链默认整段不编译（文件顶部 `RHINE_ANDROID_SIGNAL_DIAG = 0`），两处调用点 `rhineInstallSignalDiag()` 与 `rhineOpenSignalDiagFile()` 一并关闭。Android 的 include 仍保留在宏外，文件后面的代码不受影响。需要离线抓自有链现场时，把宏改成 `1`，并同时把 `BUGLY_NATIVE_MONITOR` 改回 `false`，两者永远只开一个。`scripts/audit-android.py` 会断言 `lib/arm64-v8a/libBugly_Native.so` 确实在包里。

native 堆栈要可读，还得按 Bugly 官方《符号表配置》上传带调试信息的 `.so`。本项目当前没有配置这一步，后台看到的 native 栈可能只有地址。

依赖本身没有传递依赖，AAR 的清单只声明 `uses-sdk`，不带任何权限，所以 `scripts/audit-android.py` 的权限白名单没有变化。官方建议的 `ACCESS_WIFI_STATE` 不是必须的，网络类型用已有的 `ACCESS_NETWORK_STATE` 即可。AAR 自带 5 个 ABI 的 so，追加段按 `qtTargetAbiList` 排除其余 ABI，保证 APK 里只有 `lib/arm64-v8a/`。工程未启用 `minifyEnabled`，官方的 `-keep com.tencent.bugly.**` 混淆规则暂时用不上，将来开启混淆时再补。

### 2.4 启动许可闸门

清单里唯一的 LAUNCHER 是 `ConsentActivity`，`QtActivity` 改为 `exported=false`。同意之前 Qt 界面、Clarity、Bugly 都不会启动，启动页只有许可对话框。

判定顺序在 `ConsentActivity.onCreate` 的后台线程里执行，入口是 `GeoIp.resolveRegion`：

1. `SharedPreferences("rhine-consent")` 里 `granted=true` 就直接进入，SDK 由 `RhineApplication` 重新拉起。后台任务唤醒进程时也走这条路。
2. 否则判定地区，IPv4 与 IPv6 都支持：
    - 本机网卡若是公网 IPv4，直接查表。
    - 否则若是公网 IPv6（排除 ULA `fc00::/7`、链路本地 `fe80::/10`、v4-mapped），直接查 IPv6 表。
    - 两者都是私有地址时（典型情况是 Wi-Fi 只有 `192.168.x`），才取一次公网地址回显。有 IPv4 网络先试 `myip.ipip.net`、`api-ipv4.ipify.org`、`ipv4.icanhazip.com`；否则先试 `api6.ipify.org`、`ipv6.icanhazip.com`、`v6.ident.me`。这是同意前唯一的网络请求，只为决定弹哪份许可，不携带设备信息。
    - 判定结果不缓存，每次启动都重新请求。所有端点共享 3 秒总预算（`GeoIp.TOTAL_TIMEOUT_MS`），不是每个端点各 3 秒。另有一层硬闸门 `Future.get(3s)`，因为 `connectTimeout` 管不住 DNS 解析，这样启动页最多等 3 秒。
3. 中国大陆弹中文许可（Clarity 跨境数据传输、Bugly 隐私政策与信息类型）；欧盟地区（EU 27 国）弹英文许可，只写 Clarity，也不启动 Bugly。EEA 的挪威、冰岛、列支敦士登、英国、瑞士不再属于需要确认的地区。
4. 其他地区不弹窗，正常启动，只启动 Clarity。
5. 3 秒内取不到地址（超时、断网、解析失败）按其他地区处理：不弹窗，照常启动界面与 Clarity。这只对本次运行有效，下次启动重新判定。地区判定只决定「该不该弹许可」，不影响是否采集。

同意后写入 `granted` 并启动 SDK，拒绝则 `finishAffinity()` 退出。每个地区只确认一次，点过同意就永久记住，此后既不弹窗也不再请求地区。

许可对话框只有「同意」与「退出」两个按钮。空白区域与返回键都不生效（`setCancelable(false)`、`setCanceledOnTouchOutside(false)`，并拦截 `KEYCODE_BACK`），不存在点一下就算默认同意的路径。未同意时 Activity 的返回键也被吞掉，只能点「退出」。

SDK 启动集中在 `ConsentStore.startSdks(context, region)`，Clarity 与 Bugly 各自幂等。`RhineApplication` 只在已同意时调用无参重载，地区取自许可记录；`ConsentActivity` 把本次判定的地区一路传进来。Clarity 放行即启动，Bugly 仅 `REGION_CN` 启动。

#### 内置地区表

`python3 scripts/gen-region-tables.py [--refresh]` 一次生成两张表。数据取 RIPE Stat 的 country-resource-list（按国家汇总各 RIR 分配），把中国大陆与欧盟地区（EU 27 国）的前缀转成闭区间、合并相邻段后写入二进制。EEA 三国、英国、瑞士不收，这些地区的用户不再需要确认许可。

| 文件                       | 规模               | 格式（大端）                                                                                 |
| -------------------------- | ------------------ | -------------------------------------------------------------------------------------------- |
| `res/raw/ipv4_regions.bin` | 25,995 段 / 228 KB | `"RHIP"` + 版本 + 条数 + `(start u32, end u32, region u8)`×N                                 |
| `res/raw/ipv6_regions.bin` | 16,755 段 / 540 KB | `"RH6P"` + 版本 + 条数 + `(start_hi u64, start_lo u64, end_hi u64, end_lo u64, region u8)`×N |

`region` 取值：1 是中国大陆，2 是欧盟地区。IPv6 在 Java 侧拆成两个 64 位整数，用 `Long.compareUnsigned` 比较，因为 128 位地址没有原生整数类型。

为什么要 IPv6 表：手机流量和多数家用宽带的 IPv6 是公网地址。没有这张表时，纯 IPv6 网络（或 Wi-Fi 下只有私有 IPv4、靠 IPv6 上网）只能走公网回显，一旦回显超时就按其他地区放行，中国大陆和欧盟用户会漏掉许可弹窗。有了本机 IPv6 直查，这类网络连请求都不需要发。

抓取缓存在 `.workbuddy/tmp/geo/`，删掉它并加 `--refresh` 即可更新。表只用于判断「是否需要弹隐私许可」，不追求精确到城市。

国内许可文案里的 Bugly 段落对应 `ConsentStore.startSdks()` 里的实际初始化。若日后移除 Bugly，必须同步删掉这段文案、Gradle 依赖和审计脚本里的 dex 断言。

### 2.5 音频与系统媒体控件

- 播放走 Qt Multimedia 的 Android 后端（系统 MediaPlayer）。它的 `setMedia` 会忽略 `QIODevice`，所以 `AudioPlayer` 在 Android 上不启动 `HttpAudioStream` 预下载，而是把锁定链接直接交给系统播放器流式播放，Range 续传与 seek 由系统处理。
- `rhine.music.database.RhineMediaService`（`Qt/android/src/`）提供 MediaSession、MediaStyle 通知与音频焦点。通知栏和锁屏的播放、暂停、上下曲，耳机与蓝牙按键，拔耳机自动暂停，被其他应用抢占焦点时暂停，都由它处理。
- 通知按钮的动作经 JNI 送回 `Host::mediaAction`，与桌面快捷键、iOS 遥控共用一条通路。动作字符串与 iOS 的 MPRemoteCommandCenter 完全一致。
- `POST_NOTIFICATIONS` 在 Android 13+ 于首次播放时向用户申请。拒绝只是通知不显示，会话与耳机按键仍可用。
- 通知栏和锁屏显示专辑封面：`Host` 把 QML 上报的封面地址经既有下载缓存取到应用私有目录，路径随元数据一并传给服务，Java 侧解码成 `METADATA_KEY_ALBUM_ART`，路径变化才重新解码。
- 待机保活：播放清空后服务不撤岗，通知转入「未在播放」的待机态，前台服务持续持有，系统不会回收进程，重新打开立即可续播。音频焦点在待机时释放，不拦其他应用出声。
- 会话状态按桌面同样的格式恢复。移动端没有干净退出（滑掉应用是 SIGKILL，`aboutToQuit` 不会触发），所以每 15 秒与退后台时把 `session.json` 落盘一次，启动时按同一份格式恢复。

### 2.6 触摸、滑动与命中范围

- 点击与拖动由 Qt 的合成鼠标事件走桌面同一条 pointer 通路。
- 滚动：`Qt/qml/TouchInput.qml` 把纵向拖动换算成 `wheelInput`，与桌面滚轮同一条通路。iOS 只在弹层与详情里启用，Android 全程启用。
- 系统返回手势和返回键由 Qt 转成 Escape 键，与桌面的 Esc 语义一致。

命中范围与滑动步进有三处 Android 专属调整：

- 命中范围：`Qt/qml/Overlay.qml` 的 `touchHitPadding`（舞台像素，Android `16`，其他平台 `0`）把 `rhine.hits` 的每个热区四周外扩。`hitArea()` 同时用于 Repeater 的 MouseArea 和弹层列表的手工命中判定。播放栏 seek 与 volume 只竖向扩，横向保持原样，否则 `adjustPlayer` 用 `mouse.x / width` 算出的进度比例会偏。舞台坐标按 1080 高归一化，16 在常见手机上约 1 到 1.5 mm，按手感改这一个值即可。相邻热区很近时会有少量重叠，后者在上层，这是手指命中率的取舍。桌面与 iOS 取 0，`hitArea()` 逐值返回原矩形。
- 滑动步进：`Qt/src/Engine.cpp` 的 `WHEEL_STEP_PIXELS` 连续像素每累积 15 舞台像素算 1 step，资料库 archive 模式下 1 step 切一首歌，详情、队列等列表也是 1 step 一行。Android 编译分支把它放大 5 倍到 `75`，翻一首歌需要约 5 倍滑动距离；列表的连续滚动（`m_wheelDistance`）不受影响。桌面、iOS 与其他平台仍是 `15`，滚轮的离散分支（`-delta / 15. * WHEEL_DISTANCE_PER_NOTCH`）也不在这个改动里。
- 设置页只响应右侧控件：`Qt/src/SettingsCard.cpp` 的 `drawChoice()` 在 `#if !defined(Q_OS_ANDROID)` 里注册左侧标题热区。那条热区绑定的是旧版 `binding.action`「点名称循环到下一个值」，手指擦过名称就会误改设置且无法撤销。Android 编译期不注册它，左侧标题区完全没有热区，但仍可拖动滚动列表。设置项只能点右侧 300 宽的控件：Choice 与 Switch 先点 `expand:<id>` 展开下拉，再点具体选项走 `setting:<id>:<value>` 精确设值；Stepper 点 ± 或轨道；Action、TextInput、Link 与自定义区块的按钮本来也都在右侧。所有 Choice 行都带 `actionPrefix`，所以去掉标题热区不会让任何设置项变得不可修改。`touchHitPadding` 仍会把这些右侧热区外扩 16。桌面与 iOS 的 `drawChoice()` 逐字不变，点标题仍可循环切值。

### 2.7 无障碍桥与前台 ANR

现象：前台滑动时界面突然消失。系统记录的是 `Input dispatching timed out` 触发的 ANR，随后按 `user request after error` 杀掉进程，`ApplicationExitInfo reason=6 (ANR)`。后台限制和自启动白名单对此无效。

2026-11-06 的四次 ANR 记录（OPD2511）指向同一处：

- 两次有栈的 ANR 里，Java 主线程都停在 `QtNativeAccessibility.childIdListForAccessibleObject` 或 `descriptionForAccessibleObject`，调用链是 `QtAccessibilityDelegate.getEventForVirtualViewId` ← `invalidateVirtualViewId` ← `notifyObjectShow` / `notifyObjectHide`。
- Qt 主线程（`qtMainLoopThread`，`state=R`）一次栈顶是 `QInternal::activateCallbacks` 加 `sendPostedEvents`，另一次是 `QAccessibleQuickWindow::child` 的四层递归加 `sendPostedEvents`。这些正是 Java 侧 `runInObjectContext()` 用 `Qt::BlockingQueuedConnection` 同步投递过来的调用。
- `QtThread`（渲染线程）在 `pthread_cond_wait`，与渲染无关。当天没有任何属于本应用的 native crash tombstone。
- 设备上 `accessibility_enabled=1`，唯一启用的是系统常驻服务 `com.itos.metric.monitor/...RealtimeNotificationAccessibilityService`（「Metric 实时通知」）。它不是 Clarity 注册的，Clarity 重画 View 树，本身不读 `QAccessible` 节点。

机制：系统有无障碍服务时，`QtNativeAccessibility.setActive(true)`，`QAndroidPlatformAccessibility::notifyAccessibilityUpdate()` 把每次 QML 对象的显示或隐藏转发给 Java delegate，delegate 的 `getEventForVirtualViewId()` 再经 JNI 用 `BlockingQueuedConnection` 同步回 Qt 主线程递归遍历整棵可访问树。QML 面板对象多，滑动时 `ObjectShow` / `ObjectHide` 高频，Qt 主线程被打满，Java UI 线程一直等，5 秒后 ANR。

两次 `No response to onStartJob` 超时也需要单独说明。它超时的是 Clarity 的 `UploadSessionJob`，但根因同样不在 Clarity：`onStartJob` 跑在应用主线程，主线程被 Qt 无障碍递归占住时，job 的绑定回调排在消息队列里出不来，系统不需要任何触摸输入也能据此把进程判死。Clarity 在这里是报警器，也放大了故障。dropbox 的 `Debug Store` 里 `SvcCreate` / `SvcBind` 成对出现，`UploadSessionJob` 大致每 8.4 到 11.4 秒被调度一次，任何超过 8 秒的主线程停顿都更容易撞上这个周期性 deadline。JobScheduler 的 job 跨进程存活，上次崩溃遗留的待上传会话会在冷启动期重试。

修法只在 Android 生效：`Qt/src/AndroidWindow.cpp::configureAndroidAccessibility()` 在 `QGuiApplication` 创建后、任何 QML 场景加载前，装一个空的 `QAccessible::UpdateHandler` 并调 `QAccessible::setActive(false)`。`updateAccessibility()` 会优先调用 handler 并直接 `return`，事件不再到达 `notifyAccessibilityUpdate()`。这一步是关键，因为 Java 侧随时可能把 `QPlatformAccessibility::m_active` 改回 true，但碰不到这个全局函数指针。

本项目是 GPU 自绘面板，没有原生可访问控件，关掉这条桥不影响任何功能，也不影响 Clarity 的采集。代价是依赖 TalkBack 的用户会失去 QML 内容的可访问节点。`RHINE_ANDROID_ACCESSIBILITY=1` 可保留原行为做 A/B，日志会打 `Qt accessibility bridge kept`。`AndroidWindow.cpp` 只在 `Qt/Android.cmake` 里编入，`main.cpp` 的调用包在 `#if defined(Q_OS_ANDROID)`，桌面与 iOS 逐值不变。

装新包后的验证要点，用一次性 `adb logcat -d -b all`，不要常驻 logcat：

1. 启动日志出现 `Android: Qt accessibility bridge disabled (foreground ANR safeguard)`。
2. 复现滑动、锁屏解锁、快速换面，`am_anr` 里 `Input dispatching timed out` 与 `No response to onStartJob` 两条都不再出现。
3. 若只剩 `No response to onStartJob`，尤其是冷启动 30 秒内，说明冷启动本身仍会堵住主线程超过 8 秒。这时再考虑 Android-only 的启动宽限：把 `ConsentStore.startSdks()` 里的 Clarity 初始化推迟到 Qt 首帧之后，让 `UploadSessionJob` 不与约 500 MB 的资源加载抢主线程。这是候选方案，本轮未实现。
4. A/B 复现旧行为用 `RHINE_ANDROID_ACCESSIBILITY=1`。

这件事与 11-04 的 Vulkan surface 崩溃是两个独立问题。那一批是 `SIGABRT` 加 `FORTIFY: pthread_mutex_lock called on a destroyed mutex`，栈为 `QRhi::endFrame` → `QueuePresentKHR` → `android::Surface::hook_queueBuffer`，由前台 Surface 换面（BLAST relayout）触发，`applicationStateChanged` 根本不跑。`scripts/qt-android-patches.cjs` 里的 qtbase 竞态补丁仍在，且按设计只改构建期源码、submodule 工作树保持干净。但 `output/dependencies/qt-android/plugins/platforms/libplugins_platforms_qtforandroid_arm64-v8a.so` 的 mtime 停在 2026-11-03 20:54，BuildId 与当前 APK 里那份完全一致，补丁新增的 `destroySurfaceResources` 也不在其中，说明它从未编译进 kit。要让那条修复生效，需重跑 `npm run build:qt:android` 再重建 APK。在此之前前台换面仍可能复发旧的 SIGABRT。

## 3. 架构

### 3.1 Node 运行时编进进程

Android 不允许从应用私有目录执行可执行文件，桌面那条「起一个 `node` 子进程」的路子在这里不存在。`libnode.so`（nodejs-mobile 18.20.4，与 iOS 同一个版本）被链接进 `RhineCore`，`Qt/src/BridgeProcessAndroid.cpp` 用 8 MB 栈的 pthread 调 `node::Start`，再通过 `127.0.0.1` 的回环连接加随机令牌控制 Worker。协议与 iOS 完全一致，`MusicBridge/ios-runtime.cjs` 两个平台共用。它本身只是一条按行 JSON 的通道，里面对 `system-trust` 的转发只有在装了 iOS 信任补丁时才会触发。

### 3.2 资源用 Qt 资源系统

Android 的 `assets/` 目录枚举依赖 `AAssetDir`，它不保证列出子目录。靠构建期清单兜底，一旦资源切片变化就会静默漏文件。改成 `qt_add_resources`（前缀 `/rhine-assets`）编进二进制后，枚举语义在所有平台一致。首次启动时 `Qt/src/AndroidAssets.cpp` 把资源解包到应用私有目录，用 `RHINE_VERSION|RHINE_COMMIT_SHA` 做标记。Node 与 `QFontDatabase` 都需要真实文件路径，APK 内的路径只有 Qt 的 qrc 引擎认得。

### 3.3 Vulkan 优先，GLES 回退

`qt_add_shaders` 烘出的 .qsb 本来就含 SPIR-V（`GLSL 130,150,300es` 只是附加的翻译产物），所以 Android 与桌面共用同一条后端选择链：`RHINE_GRAPHICS` → 设置页偏好 → Vulkan 可用则优先，否则退回 OpenGL ES。FidelityFX / FSR3 在 Android 仍默认关闭（`RHINE_ENABLE_FIDELITYFX=OFF`，没有 D3D12 或 Vulkan 呈现层）。

其他平台行为不变的判定收在 `Qt/src/MobileTarget.h` 的 `RHINE_MOBILE` 与 `RHINE_LINUX_DESKTOP` 里。移动端没有独立播放服务，也没有桌面窗口装饰。Android 虽然定义 `Q_OS_LINUX`，但桌面 Linux 专有的判断（X11 / DRI3、显卡选择）都用 `RHINE_LINUX_DESKTOP` 排除。

### 3.4 3D 资源独立副本

Android 的 3D 配置与模型从一套独立副本生成，其他平台继续用公共源。副本目前逐字节复制自公共资源，内容没有改动，这一步只把「单独调整 Android 3D」的入口留出来。

- 仓库副本 `Assets/android-3d/`：两个 `glb` 模型（`archive-assembly`、`archive-cassette`）、`slots.json` 与 `scene-fixture.json`（场景与槽位配置）。不含 `boot-tracks.json`（启动动画走 qrc）与 `boot-lettering-art.json`（2D 字形），这两个仍与桌面共用。
- 构建期：`scripts/build-android.cjs` 用 `RHINE_3D_SOURCE` / `RHINE_3D_OUTPUT` 把 `scripts/export-assets.py` 与 `scripts/bake-archive-lighting.py` 指向副本，重新导出与烘焙到 `output/android-3d/`。烘焙贴图由同一套脚本按程序化参数生成，仓库里没有它的源二进制，当前产物与公共目录一致。将来要单独换一套，把同名 `.bin` 放进 `Assets/android-3d/` 就会被打包优先采用，或在脚本里加 Android 分支参数。
- 打包期：`scripts/package-resources.cjs` 在 `RHINE_ANDROID_BUILD=1` 时，白名单里 12 个 3D 文件（模型导出 6 个、烘焙 4 个、配置 2 个）优先取 `Assets/android-3d/` 里的同名文件，没有则取 `output/android-3d/` 里重新生成的产物。字体、质量图标、`boot-lettering-art.json`、桥接与许可证仍取 `output/resources`。文件名不变，所以 `Qt/Android.cmake` 的 qrc 装配与运行时的 `root + 文件名` 读取都不需要改。
- 桌面与 iOS 不设置这两个环境变量。两个 Python 脚本的默认路径仍是 `Assets/models`、`Resources/`、`output/resources`，`package-resources.cjs` 的 Android 分支也不命中，源路径、生成产物、打包清单都不变。

将来单独调整 Android 的 3D，改 `Assets/android-3d/` 里的文件即可。`archive-*.json` 里记着源 glb 的 SHA-256，换模型后重新跑 `npm run build:android` 会一并更新。

## 4. 渲染与性能

Android 的 3D 走 `RhiScene`（`QQuickRhiItem`）加 `QRhi::OpenGLES2`（GLES 3.0），不进桌面与 Apple 的 `PresentationShell` 补帧层。FidelityFX 不编入，AA 默认 `off`。优化分两批：第一批只改 buffer 组织、render pass 存储策略和 Android 上白跑的 CPU 工作，不改任何像素；第二批把会轻微改变像素的两项 GPU 杠杆设成 Android 默认值。人为限帧刻意不做，`RHINE_TICK_MS`、`Engine::frameIntervalMs()`、`FramePacingPolicy` 一行未改，仍走动态自适应节奏。

### 4.1 Android 默认渲染策略

默认值集中在 `Qt/src/render/AndroidRenderPolicy.h`，`Qt/src/RhiScene.cpp` 只负责取值。显式环境变量永远优先：写 `=0` 可逐项关掉做 A/B，写 `=1` 可在桌面强制开。未设置时 Android 取本文件的新默认值，桌面与 iOS 取历史默认值，逐值不变。总开关 `RHINE_ANDROID_RENDER_TUNING=0` 让 Android 整体退回改动前的默认值。

| 优化                                                      | Android 默认     | 收益                                                                                                      | 为什么画面不变                                                                                                                                                                                                                                                                                 |
| --------------------------------------------------------- | ---------------- | --------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 紧凑实例 80 B（`RHINE_VK_COMPACT_INSTANCES`）             | 开               | 每实例少传 64 B，实例载荷省约 44%                                                                         | `opticalGeometry.vert` 的 `previousModel` 整段包在 `RHINE_SINGLE_PASS_MOTION` 里，该宏只给桌面 Linux 与 Apple 定义。Android 主变体本就只读 location 0..7，与 `/opticalCompact` 在 GLES 下逐字同构，shader 读到的 80 字节完全相同                                                               |
| 丢弃无人读取的深度（`RHINE_VK_DISCARD_UNUSED_DEPTH`）     | 开               | tile-based GPU 每帧少一次 D32F 写回主存，1080p 约 8 MB                                                    | 只改 pass 结束后的 `storeOp`，不改深度测试与颜色。`resize()` 用保守的 `depthStoreRequired()` 兜底，motion、TAA、warp、MetalFX 任一存在就照旧 store                                                                                                                                             |
| GLES 实例池（原 `ensureInstancePool()` 只放行 Vulkan）    | 放行 `OpenGLES2` | 几十个逐 draw 小 VertexBuffer 合成一个大 buffer，配合内容差分把每帧约 165 KB 上传压到接近 0               | 只改 buffer 组织与 `VertexInput::offset`，顶点、材质、纹理内容不变。容量或对齐放不下时 `poolInstances()` 整帧回退逐 draw                                                                                                                                                                       |
| 跳过无消费者的运动矢量收尾（`RHINE_VK_SKIP_IDLE_MOTION`） | 开               | 每帧省掉 `publishMotionInputs()` 的矩阵解析、`atan`、近远平面计算，以及 Globals 尾部 128 B 的两次矩阵填充 | `Q_OS_ANDROID` 蕴含 `Q_OS_LINUX`，这段原本会跟着桌面 Linux 分支一起跑。300es 主变体没有 `RHINE_SINGLE_PASS_MOTION`，shader 不读那两个矩阵，`FgFrameTap::publish()` 在 tap 未启用时也只是空操作。打开 TAA、FSR、FG 或 `RHINE_WARP_PROBE` 时 `idleMotionWork` 自动翻回 false，不会静默丢运动矢量 |
| Globals 差分上传（`RHINE_VK_DIFF_GLOBALS`）               | 开               | 相机、选中项、主题不变的帧里省掉一次 832 B 拷贝和一条 `resourceUpdate` 记录                               | 只在内容逐字节相同时跳过上传。`qrhigles2.cpp:2846` 把 Dynamic UniformBuffer 存成 `QByteArray` 字节镜像，内容跨帧保留，uniform 仍由 `setShaderResources` 每帧从镜像读值下发，结果不变。Vulkan 的 per-frame ring 不在此列，所以只在 Android 启用。首帧强制上传，避免读到未定义内容               |
| 材质 UBO arena（`RHINE_VK_UNIFORM_ARENA`）                | 关（保持原样）   | GLES 上收益拿不到                                                                                         | 见下方说明                                                                                                                                                                                                                                                                                     |

无损项清掉的是每帧白跑的 CPU 工作：一次 `QJsonObject` 矩阵解析、`atan` 与近远平面计算、两次矩阵填充，以及一次 832 B 拷贝。它们不改任何像素，静态分析证明不了实际帧率提升，真机上看 `RHINE_STEP_PROBE` 的 CPU 分段即可。GPU 侧的大头由 4.2 的两项观感档位承接。

材质 arena 刻意不在 GLES 上默认开。Qt 的 GLES2 后端把 `QRhi::NonDynamicUniformBuffers` 报为 true，没有真正的 UBO，uniform 靠 `glUniform` 逐次下发。SRB 一旦带动态偏移，后端就跳过「相同 SRB 不重绑」的优化，每个 draw 都重设一遍 uniform。arena 的「一次绑定加动态偏移」收益在 GLES 上拿不到，甚至可能比逐材质 buffer 更慢。想实机 A/B 可显式设 `RHINE_VK_UNIFORM_ARENA=1`，`ensureMaterialArena()` 有能力探测，不满足会自动回退并在日志里给出原因。

### 4.2 分辨率与合成折叠

渲染分辨率默认 75%。`AndroidRenderPolicy.h::androidDefaultRenderScale()` 返回 75，内部渲染目标与全屏合成的像素数降到约 56%（0.75²），是 GLES 上最直接的 GPU 杠杆。这个默认值有两个消费点，必须一致，否则设置页显示与实际生效值会打架：

- `Qt/src/main.cpp::applyRenderScaleSetting()` 把它作为 `panel/render-scale` 的缺省值，非 100 时写入 `RHINE_RENDER_SCALE`；`Qt/src/render/ScenePostProcess.cpp::renderSize()` 读这个环境变量，再交给 `RenderModePolicy.h::renderTargetSize()` 换算内部渲染尺寸。
- `Qt/src/SettingsSchema.cpp` 的 `render-scale` 描述符 `.defaultValue` 用同一个函数，档位仍是 `{50, 60, 75, 90, 100}`。

**Android 在实际渲染目标上再乘 0.9。** 设定值（`RHINE_RENDER_SCALE` 的数值口径，也是设置页与性能面板显示的数字）不变，但 `RenderModePolicy.h::AndroidRenderTargetDiscount = 0.9` 会在 `renderTargetFactor()` 里落到最终像素：先按 2× 封顶、再乘折扣，所以 100 档实际是 0.9 倍（不是原生像素），200 档实际是 1.8 倍。折扣乘在消费点而不是默认值上，因此用户改过设置后仍然成立；`renderTargetDiscount()` 只在 `Q_OS_ANDROID` 且 `RHINE_ANDROID_RENDER_TUNING != 0` 时返回 0.9，桌面与 iOS 恒为 1.0。HUD/UI 是独立的 QML item，不吃这条折扣，文字仍是满分辨率（见 4.5）。

**竖屏在 0.9 之上再乘 0.8（合计 0.72）。** 手机竖屏的可视面积只有横屏的一部分，却照旧按整幅离屏像素付带宽，所以 `RenderModePolicy.h::AndroidPortraitRenderTargetDiscount = 0.8` 只在竖屏生效：横屏 0.9、竖屏 0.9×0.8=0.72，100 档在 1080×1920 窗口上实际是 778×1382。方向真值在 Flutter（`classifyOrientation()`，阈值 `lib/app/orientation_state.dart` 的 1.05）：`BasicSceneSettings.portrait` 随每份场景快照下发，`Qt/src/EmbeddedSceneHost.cpp` 把它翻成 `RHINE_RENDER_PORTRAIT`（只写环境变量、不写偏好——朝向是逐帧事实，不是用户的设定），`ScenePostProcess::renderSize()` 每帧读它，转屏后下一帧就按新尺寸重建目标，不需要重启。刻意不在 Dart 里把百分比乘成 60 再下发：`panel/render-scale` 是用户设定值的落盘位置，写进去会让转一次屏就改掉用户设的 75，而且 50% 档乘完会被 50 下限夹回。竖屏折扣同样吃 `RHINE_ANDROID_RENDER_TUNING=0` 的一键回退。

优先级：显式 `RHINE_RENDER_SCALE` 环境变量 > 用户在设置页存下的 preference > 默认 75。`RHINE_ANDROID_RENDER_SCALE=50..100` 可以只改默认值，`RHINE_ANDROID_RENDER_TUNING=0` 退回 100 并同时关掉 0.9 折扣。桌面与 iOS 恒为 100，`applyRenderScaleSetting()` 在它们身上的分支逐值不变。

折扣的回归用例在 `Qt/tests/RenderChecks.cpp::renderTargetDiscount()`：固定 1920×1080 窗口，断言 Android 横屏设定 100 → 1728×972、75 → 1296×729、200 → 3456×1944，桌面三种设置分别是 1920×1080、1440×810、3840×2160；竖屏再断言 100 档 → 1382×778（0.72 倍）、1080×1920 窗口 75 档 → 583×1037（0.54 倍），以及桌面竖窗口不叠这条折扣。

合成 9→4 折叠由 `CMakeLists.txt` 的 `if(ANDROID)` 块控制。`option(RHINE_ANDROID_QUAD_FOLD ... ON)` 给 `RHINE_OPTICAL_SHADER_DEFINES` 追加 `RHINE_OPTICAL_QUAD_FOLD=1`。`Qt/shaders/enhancement/opticalFinalFragment.frag` 在宏下新增一条 `k≈1` 分支，用 `v_uv ± 0.5 texel` 的四个对角双线性采样求和乘 4。线性采样器把它们展开后正是 `[1 2 1; 2 4 2; 1 2 1]`，末尾统一 `/16`，与原九点加权和等价。`k>1`（焦点外柔化半径放大）时走 `else` 的九点分支；宏未定义时整块只有九点路径。

`DEFINES` 是 CMake 配置期参数。Android 与桌面、iOS 是各自独立 configure 出来的构建树，`if(ANDROID)` 只影响 Android 的 qsb 烘焙，所以不需要另起 `/opticalMobile` 变体，也不用在运行期切换 qrc 路径。桌面与 iOS 不带这个宏，着色器产物与改动前逐字节相同。

限帧没有做。`RHINE_TICK_MS` 只是 `Engine::frameIntervalMs()` 里的排障覆盖旋钮，默认返回 `-1` 交给 `tick()` 动态自适应；静止 750 ms 后 timer 本来就会停。本轮没有给它任何 Android 默认值，也没有改 `FramePacingPolicy`。

仍未纳入的一项：烘焙表面图集 `archive-baked-surface-bc7.bin`（1.4 MB）在 GLES 上永不被读，回落到 5.6 MB 的 RGBA8。ETC2 一度实现并接入过，但手写编码器有字节序与位布局两处缺陷，真机表现为花屏，已默认回退，详见 4.3 的 T1。要省这 4.9 MB，得换可靠编码器，并以标准解码器的 PSNR 大于 30 作为验收线。

回退与 A/B：

- 无损项单项：`RHINE_VK_COMPACT_INSTANCES`、`RHINE_VK_DISCARD_UNUSED_DEPTH`、`RHINE_VK_SKIP_IDLE_MOTION`、`RHINE_VK_DIFF_GLOBALS` 写 `=0` 即关，也可写 `=1` 在桌面强制开做对照；`RHINE_VK_UNIFORM_ARENA` 仍默认关。显式设置永远优先。
- 渲染分辨率：`RHINE_RENDER_SCALE=100` 或设置页改回 100 即回到「0.9 倍（竖屏 0.72 倍）」（折扣仍在）；要真正原生像素得 `RHINE_ANDROID_RENDER_TUNING=0` 同时关掉默认值与折扣。`RHINE_ANDROID_RENDER_SCALE=100` 只改默认值、不改折扣。
- 合成折叠：`-DRHINE_ANDROID_QUAD_FOLD=OFF` 重新配置 Android 构建树即可关掉，不改源码、不动其他平台。
- 总开关：`RHINE_ANDROID_RENDER_TUNING=0` 把 Android 的全部默认值（含 GLES 实例池与 75% 分辨率）以及 0.9 折扣整体退回改动前。它管不到 CMake 的 `RHINE_ANDROID_QUAD_FOLD`，那个要用上面的 `-D...=OFF`。
- `Renderer::vulkanConfig()` 分别上报请求值、生效值、回退原因，可据此确认实际命中；紧凑实例还有 `compactInstancesAllowed()` 兜底，开了 TAA、FSR 或 warp 探针时存在运动矢量消费者，会自动回到 144 B。

A/B 观测入口：`RHINE_STEP_PROBE`、`RHINE_POST_PROBE`、`RHINE_DRAW_PROBE` 分别记 CPU 分段、全屏 pass 数、draw 数。逐像素对照可用 `RhiScene::renderReference()`：Android 上以 `OpenGLES 3.0` 加 `QRhi::OpenGLES2` 渲一帧并读回 `QImage`。比较 `RHINE_ANDROID_RENDER_SCALE=100` 加 `-DRHINE_ANDROID_QUAD_FOLD=OFF` 与默认配置，即可把两项观感差异单独量出来。运行期还可看 `Renderer` 上报的 `samples`、`renderSize`、`drawCalls` 与 GPU 分项，确认分辨率、采样与绘制次数的变化符合预期。

仍然刻意没做的：砍后处理链、降 MSAA、降低模型顶点数或 `DiscGeometry::Segments`、下调单帧上传预算（会改变封面出现的时机）。这些都会明显改变观感，不在授权范围内。

隔离性：`renderFlag()` 在桌面与 iOS 恒返回 `legacyDefault`，`androidInstancePoolOnGles()` 恒为 false，`ensureInstancePool()` 的 `backendAllowed` 也就退化为原来的 `rhi->backend() == QRhi::Vulkan`，`androidDefaultRenderScale()` 恒返回 100。CMake 的折叠开关包在 `if(ANDROID)` 里，着色器改动包在 `#ifdef` 里，非 Android 分支展开后与改动前逐字相同。新头文件在非 Android 平台只是几个返回常量的内联函数，不参与任何渲染路径；资源打包与其他平台脚本一行未改。

### 4.3 烘焙期与纹理开销

2026-11-06 盘点后用户批准全部执行。T2 到 T5、T7、T8 已落地，T1 已回退，T6 经核实不可行。共同约束是所有改动只影响 Android 的烘焙产物与默认值，桌面与 iOS 的纹理格式、文件内容、着色器产物逐字节不变。判据是代码里实际声明的格式与 shader 里实际发生的采样次数，不用估算值。

#### T1 · surfaceAtlas 换 ETC2 RGB8：已回退

- 现状：`RhiScene.cpp` 优先 BC7（1.4 MB），GLES 不支持 BC7，回退 `RGBA8` 1024² 全 mip 链 5.6 MB，每片元 4 B/texel。
- 机会确实存在：shader 只读 `baked.rgb`，即 `color = baked.rgb * normalResponse.rgb + vec3(normalResponse.a)`。那个 `a` 来自 normalAtlas，surfaceAtlas 的 alpha 从未被读取。ETC2 RGB8 是 0.5 B/px（4×4 块 64 bit），全 mip 链 699 KB（`1024²` 到 `1×1` 共 699064 B），体积减 87%，采样带宽是 RGBA8 的 1/8。
- 但 `bake-archive-lighting.py` 里那套手写编码器是坏的，已默认关闭（`RHINE_SURFACE_ETC2=1` 才启用）。真机症状是花屏：磁带盒边缘一圈粉、紫、黄、青的彩色噪点。
- 两个缺陷，用标准解码器 `texture2ddecoder` 按规范复核（1024² L0 对 RGBA8 原图）：
    1. 字节序反了。`_etc2_encode_block` 用 `struct.pack("<Q", value)` 写出，而 ETC2 规定每块 64 bit 按大端存储。按规范解 L0，PSNR 5.71 dB，纯噪声；把每 8 字节翻转后再解，PSNR 21.31 dB，能看出材质块了。
    2. individual 模式的基色位偏移与规范不符。翻转后仍不行：棕色材质 `(120,100,85)` 被解成蓝灰，说明 `base << 60/56/52/48/44/40` 这套偏移让 R 与 B 错位。21 dB 远低于可用线。
- 教训：上一版「PSNR 40.5 / 35.7 dB」是用自己写的解码器测的。编码和解码共用同一套错误位定义，所以自洽通过。纹理压缩必须用独立的标准解码器验证 PSNR，自写解码器只能验证逻辑自洽，验证不了规范符合性。
- 后续要用，得换可靠实现（etcpak、etc2comp、PVRTexTool）或按规范重写位布局，并以 `texture2ddecoder` 解出的 PSNR 大于 30 为验收线。

#### T2 · normalAtlas 降到 RGBA8：已落地

- 原来 `RGBA16F` 128×256，显存只有 262 KB，但它是逐像素的：夜间采两次（`v_normalUv` 与 `+0.5` 偏移），一次 8 B，合计 16 B/px。
- 改成 8 位 UNORM：rgb 存 `response/4`（值域 0..4），a 存 `highlight/0.25`（0..0.18），着色器按同样比例乘回，逐像素带宽减半，夜间每片元省 8 B。
- 位宽有三处必须同源：烘焙脚本设 `RHINE_BAKE_NORMAL_RGBA8=1`（`scripts/build-android.cjs`）；CMake 的 `RHINE_ANDROID_NORMAL_RGBA8` 生成 `RHINE_NORMAL_RGBA8=1` 进 qsb；`Qt/Android.cmake` 把同一个宏 `target_compile_definitions` 给 `RhineMusicDatabase`，也必须给 `RhineCore`，与 `RHINE_FSR3_VULKAN` 的写法一致。
- 第 3 项踩过一次真崩溃（2026-11-06 21:28，启动主界面即 abort）。最初的实现只把宏加给了 `RhineCore`。但 `CMakeLists.txt` 的 `RHINE_CORE_SOURCES` 有一行 `list(FILTER ... EXCLUDE REGEX "/(main|Engine|Icon|RhiScene|Hud|FrameProfiler)\.(cpp|h)$|/tests/|/fsr/|/fg/|/render/")`，`RhiScene.cpp` 根本不在 RhineCore 里，它只编进 `RhineMusicDatabase`（`build.ninja` 里的 object 路径是 `Qt/CMakeFiles/RhineMusicDatabase.dir/src/RhiScene.cpp.o`）。于是宏全程没生效，C++ 按 RGBA16F 去校验 8 位烘焙产物，直接 `qFatal("archive-baked-normal.bin is 131072 bytes (expected 262144 for RGBA16F)")`。着色器和烘焙都是对的，只有 C++ 的判断错了；CMakeCache 里选项是 ON，所以「配置看起来没问题」完全掩盖了这个错。
- 现在的写法不再依赖宏来判断格式。纹理格式从文件字节数反推（131072 是 RGBA8，262144 是 RGBA16F），宏与文件不一致时只 `qWarning` 提示偏色，不再 `qFatal`。启动崩溃比画面偏色严重得多。宏本身仍然保留，用来做这条一致性检查。
- 一般化教训：这个项目里 `RhineCore` 与 `RhineMusicDatabase` 的源文件集合不是包含关系。前者用 `FILTER EXCLUDE` 剔掉了 main、Engine、RhiScene、Hud、FrameProfiler 与整个 `/render/`、`/fsr/`、`/fg/`。任何被 RhiScene、Hud、Engine 或 render 消费的宏，都必须同时挂到 `RhineMusicDatabase`，只挂 `RhineCore` 等于没挂。

#### T3 · 夜间模式短路：已落地

- `if (v_theme > 0.0)` 时采 day 与 night 再 `mix(day, night, v_theme)`。夜间固定模式下 `v_theme == 1.0`，`mix` 结果精确等于 night，day 那两次采样纯浪费。
- 改成 `const bool nightOnly = v_theme >= 1.0;` 让 UV 直接取下半张，`mix` 分支加 `&& !nightOnly`。白天与主题切换动画的中间态仍走原路径，结果逐位不变。
- 与同一文件里封面那段已做的短路（`blur <= 1e-6` 时 17 次降到 1 次）是同一个套路。
- `opticalSurface.frag` 与 `opticalSurfaceNoMrt.frag` 逐行同构，只差 MRT 声明，改一处必须同步另一处。Android GLES 走的正是 NoMrt 变体。

#### T4 · lightAtlas 的 mask 早退：已落地

- `opticalGeometry.vert:102` 的 `v_lightMask = step(abs(local.x), 9.0) * step(abs(local.z), 7.0)` 说明只有落在 ±9 × ±7 平面内的几何受光，机架、地面、远处全是 0。
- 但 `bakedIllumination()` 无条件做一次三维纹理三线性采样（硬件三线性等于 8 次 texel fetch），再乘这个 0。
- 加了 `if (v_lightMask <= 0.0) return vec3(0.0);`，结果逐位相同。

#### T5 · lightAtlas 空间分辨率减半：已落地

- 原 576×96×24 `RGBA8` 是 5.3 MB，远超移动 GPU 的 L2（通常 512 KB 到 1 MB），硬件三线性必然穿到 DRAM。
- `RHINE_BAKE_LIGHT_HALF=1`（Android）把空间维减半到 288×48×24，即 1.33 MB，有机会留在 L2。
- 层数刻意不动。脚本注释里写着「高度切片是光场误差的主导项」，砍层会直接看出来；光场是低频数据，空间维减半有三线性插值兜着。
- 运行时尺寸从文件大小反推（`sqrt(bytes / (24*6*4))`），不按平台硬编码。`upload3D` 是按 `bytes.size()/depth` 切片的，尺寸对不上会静默切错、画面直接乱，所以算出 `fieldSize` 后还要校验 `fieldSize² × 24 × 6 × 4 == bytes`，不成立就 `qFatal`。

#### T6 · 主颜色附件 RGBA16F 换 RG11B10F：不可行

- 原判断：`RGBA16F` 是 8 B/px，`RG11B10F` 是 4 B/px，75% 分辨率下每帧写约 23 MB，换掉能省一半。
- 核实后不可行。Qt 6.12 的 `QRhiTexture::Format`（`qrhi.h:934-980`）里没有 `R11G11B10F`，可选的四字节 HDR 格式只有 `RGB10A2`。那是 10 位定点归一化，装不下主目标里可能大于 1 的线性 HDR 值。用它就得在 3D pass 里先 tonemap 到 LDR，等于改画质，不在削减开销的范围内。
- 结论：这条在 RHI 抽象层做不到，除非把主目标改成 LDR 并在 3D pass 里 tonemap。已记录，避免以后重复尝试。

#### T7 · 深度 D32F 换 D24S8：已落地

- `RhiScene.cpp` 原来固定 `D32F`（4 B/px）。场景是封闭小场景，深度范围不大，Android 上改用 `D24S8`（3 B/px），并用 `isTextureFormatSupported` 先问一次。`create()` 失败会 `qFatal`，不能靠试试看。不支持就回退 `D32F`。

#### T8 · decorationTextureHigh：Android 上不建

- `RhiScene.cpp:775-791` 原本无条件创建并上传两份：High 2000×1480（含 mip 约 15.8 MB）与 Low 1000×740（约 3.9 MB）。
- 实际只按页面二选一：`mode == "detail" || mode == "boot"` 用 High，归档页用 Low。归档页时 High 那份纯占显存。
- Android 默认只建 Low，`RHINE_DECORATION_HIGH=1` 可建回两份。`prepare()` 里 High 指针为空时回落到 Low，两份都不可用时保持白色占位，宁可没有印刷面，也不给 SRB 一个空纹理。

#### T9 · 一处注释与实际值不符：已修正

`AndroidRenderPolicy.h` 的 `androidDefaultRenderScale()` 注释曾写「90%」，实际返回 75（像素 56%）。注释已改，行为不变。

#### 不推荐动的

- draw call 数：全场景只有 2 个 draw（`RhiScene.cpp:2937/2939`，已实例化）加 2 个全屏，压无可压。
- 顶点量：两套模型各 639 KB 顶点、279 KB 索引，80 B/vertex。draw 少、顶点不多，半精度法线或 UV 的收益远小于上面几项，且要改导出链。

#### 回退开关汇总

| 开关                                                | 作用                                                          |
| --------------------------------------------------- | ------------------------------------------------------------- |
| `RHINE_ANDROID_RENDER_TUNING=0`                     | 总开关，退回本文件所有 Android 默认值                         |
| `RHINE_BAKE_LIGHT_HALF` / `RHINE_BAKE_NORMAL_RGBA8` | 烘焙期；决定产物形态，改完要重跑 `npm run build:android`      |
| `-DRHINE_ANDROID_NORMAL_RGBA8=OFF`                  | 配置期；必须与 `RHINE_BAKE_NORMAL_RGBA8` 同时关               |
| `RHINE_DECORATION_HIGH=1`                           | 强制建 2000×1480 装饰面                                       |
| `RHINE_SURFACE_ETC2=1`                              | 启用 ETC2 图集，默认关：编码器有字节序与位布局缺陷，会花屏    |
| `RHINE_DEBUG_ATLAS=1`                               | 启动时打印实际选中的表面图集格式（ETC2 RGB8、BC7、RGBA8）     |
| `-DRHINE_ANDROID_LTO=full\|thin\|off`               | 配置期；默认 full，构建时间敏感时切 thin，兜底 off            |
| `RHINE_ANDROID_LEGACY_PACKAGING=0`                  | 打包期；关掉后 `.so` 恢复 STORED 存储，APK 变大、安装后省空间 |
| `RHINE_ANDROID_R8=0`                                | 打包期；关掉 R8 收缩，`classes.dex` 回到 6.9 MB               |

### 4.4 滑动列表掉帧：HUD 软件栅格

现场数据来自 OPD2511（Adreno 730、Vulkan、120 Hz、窗口 1219×762 逻辑、DPR 2.36）。`RHINE Diagnostics` 采样 19.2 秒、322 帧（`rhine-performance-20261106-103531-133-*.json`）：

| 指标                           | 数值                                       |
| ------------------------------ | ------------------------------------------ |
| `latestSyncCpuMs`              | 均值 41.8 ms，p50 47.5，p90 61.2，max 76.3 |
| `latestSubmitCpuMs`            | 均值 2.4 ms（渲染加提交整段）              |
| `presentGapMs`                 | 均值 59.6 ms，p50 63.1，p90 80.6           |
| `stepMeanCpuMs`                | 约 15 ms（GUI 线程每拍）                   |
| `over33ms`                     | 每 500 ms 采样里 7 到 11 帧，几乎全超      |
| `mainProcessCpuOneCorePercent` | 150% 到 180%，约 1.5 核                    |

帧时间的账能对上：GUI 15 ms 加 sync 42 ms 加渲染 2.4 ms 约等于 59.6 ms，也就是 17 fps 左右。掉帧发生在 `sync` 段。`submit` 只有 2.4 ms，FG 层未启用，`gpuTimingStatus=noSample`，所以不是 3D、不是后处理，也不是纹理上传。

`sync` 段里唯一的重活是 `Hud`。它是 `QQuickPaintedItem`，`Overlay.qml` 里 `anchors.fill: parent`，每次 `Engine::hudUpdated` 调用 `update()` 都是整窗重绘（QPainter 软件栅格，2880×1800）。`QSGDefaultPainterNode` 在没有 `update(rect)` 时会裁都不裁，连 20 MB 的整张纹理一起刷。列表页每帧都在动（`UiMotion::ReelCurve`），于是每帧全付开销。

两条 Android-only 尝试在 `Qt/src/Glyphs.cpp`，实测是负优化，默认已关闭：

- 整段文本或整串字形合成一条路径（`textRunPath` / `artRunPath` 加 `runPaths` 缓存）。原本逐字符 `save + translate + scale + fillPath + restore`，改成按「文本、字重、字距」缓存一条 em 单位路径，每帧只做一次 `fillPath`。`RHINE_HUD_RUN_CACHE=1` 可重新打开。
- 归档页右侧淡出遮罩烘成一行图（`drawCachedMask`）。把 `right-mask` 的 789×984 线性渐变烘成 W×1 图再拉伸。`RHINE_HUD_MASK_CACHE=1`。

把这两条默认打开后重编，同机同场景再录一份，结果如下：

|                                | 10:35（两条都关） | 11:21（两条都开） |
| ------------------------------ | ----------------- | ----------------- |
| `latestSyncCpuMs` 均值         | 41.8 ms           | 63.0 ms           |
| `headlineFps`                  | 17.2              | 12.1              |
| `mainProcessCpuOneCorePercent` | 154%              | 183%              |
| `latestSubmitCpuMs`            | 3.05 ms           | 2.60 ms（没变差） |

原因在 `QRasterizer` 的覆盖率按包围盒遍历，不是按墨水面积。把一行字并成一条复合路径后，包围盒变成整行；逐字形时每个字形只扫自己那个紧包围盒。合并把扫描线工作量放大了，腾出的变换次数根本抵不过。遮罩那条同理：776k 像素上双线性拉伸（4 次采样加 2 次插值）比水平 `QLinearGradient` 的色表查找更贵。教训是 HUD 这种软件栅格的瓶颈在覆盖率面积，别用「减少 draw call 次数」的直觉去优化它。两条代码保留，作为 A/B 用的负样本。

`RHINE_RENDER_SCALE` 只改 `ScenePostProcess::renderSize()`，那是 3D 场景的内部渲染目标。`Hud` 是独立的 QML item，尺寸跟窗口走（2880×1800 设备像素），不吃这个开关。所以「分辨率降了帧率没变」恰好是瓶颈不在 3D 填充率的证据。

#### 局部重绘与子区域上传

上一节把每帧的重复计算换成了缓存，但每帧仍然在整张 2880×1800 画布上重来一遍：`QPainter` 全量栅格写 20.7 MB，`QSGDefaultPainterNode` 全量 `uploadTexture` 再写 20.7 MB，60 fps 下就是约 2.5 GB/s 的纯搬运。原因是「不该重画的地方也重画了」。

- 差异计算：`Qt/src/render/HudDirtyRect.h`（新文件）。`Engine::update()` 在把新命令流覆盖旧快照之前，算出真正变化的舞台矩形（1080 高度坐标系）。对齐用公共前缀加公共后缀夹出中间段，中间段整体当脏，不按下标一一配对。滚动文字（`save/alpha/clip/text/restore`）和数字滚动会在动画中增删命令，按下标配对会从插入点整段错位，一路撞到结构变化就退回全屏；切歌动画正好每帧都在增删命令。两端的裁剪栈由前缀重放得到（`seedClips`），语义与 `Glyphs::renderCommands` 对齐：`fill/ellipse/image/right-mask` 取参数矩形；`text/art` 取「当前裁剪区整幅宽度加基线上下 1.35/1.85 em」的保守条带；`fill-path/path/arc` 解析路径代价太高，直接用当前裁剪区兜底；`alpha` 是作用域级修饰，把当前裁剪区并进脏区；`clip` 只并本作用域裁剪后的矩形。中间段里出现 `translate/scale/rotate`、未登记命令或 save/restore 不平衡，一律 `full = true` 退回整块重画。宁可多画一帧，也不能留残影。
- 只重画脏区：`Hud::scheduleUpdate()` 把脏区换算到 item 逻辑坐标，外扩 2 像素（抗锯齿溢出），交给 `QQuickPaintedItem::update(rect)`，QPainter 自动只栅格化这块。脏区超过画布 92% 时直接退回整窗。归因出空矩形时在 `adjusted(-2,-2,2,2)` 之前就整窗兜底，不让空矩形变成 4×4 伪区域。
- 只上传脏区：`Hud::updatePaintNode()` 的 Android 分支改用 `Qt/src/render/HudUploadTexture.h` 的 `paintRegion()`。换掉 Qt 默认的 painter 节点，它不看脏区，每次 `commit` 都整张 `uploadTexture`。现在是一张自管的 `QRhiTexture`，`paintRegion()` 只把这块清成透明、只画这块，`commitTextureOperations()` 只上传这块子矩形。尺寸变化时自动退回整块。
- 封面到达要补一帧：`image` 命令只带 key，封面解码完成时命令流逐字相同，差异比对会认为什么都没变。`Engine` 用 `coverRevision` 单独记一笔，强制整块重画一次。

滑列表时 3D 层所有元素都在动，但这不影响上面的做法，因为两个层互相独立：

- 3D 场景（`RhiScene` / `QQuickRhiItem`）每帧都重新渲染，`renderFrames == presentCount`。旋转、镜头推拉、材质动画全部发生在 GPU 上，每帧本来就要整屏重画，从来不存在复用上一帧的问题，也没有被这次改动碰过。
- HUD（`Hud`，`QQuickPaintedItem`）是一张独立的 ARGB 画布，用 QPainter 软件栅格，再作为一个贴图四边形叠加在 3D 之上合成。它的像素只由自己的命令流决定，不采样 3D 的任何内容，也没有背景模糊或毛玻璃依赖场景。

所以合成链路是「新 3D 帧 + HUD 贴图」每帧重新合成，HUD 贴图里没变的那部分内容本来就没变，复用是安全的。脏块省掉的是 HUD 贴图的 CPU 重画与上传，3D 那 2.4 ms 的 `submit` 一分不少地照付。

带宽账如下（1219×762 逻辑、DPR 2.36、2880×1800 像素）：

|                        | 每帧 CPU 写                   | 每帧纹理上传 | 60 fps 合计 |
| ---------------------- | ----------------------------- | ------------ | ----------- |
| 改动前（整窗）         | 20.7 MB 清屏加全量栅格        | 20.7 MB      | 约 2.5 GB/s |
| 改动后（只画曲目条带） | 约 8 MB（条带面积占比约 40%） | 约 8 MB      | 约 1 GB/s   |

条带占比是估的：`archiveTrackList` 的裁剪区是 `(x-4, 219, width-x, 610)`，在舞台坐标里约 1274×610 / 1727×1080。真实占比看 `hudDirtyPercent`，不要照抄。

三次实测与两个根因：

|       | sync 均值 | fps   | submit  | 说明                           |
| ----- | --------- | ----- | ------- | ------------------------------ |
| 10:35 | 41.8 ms   | 17.2  | 3.05 ms | 基线：整窗重绘、缓存关         |
| 11:21 | 63.0 ms   | 12.1  | 2.60 ms | 两个 HUD 缓存打开，负优化      |
| 11:32 | 47.5 ms   | 约 18 | 5.83 ms | 缓存关、脏区重绘生效但算成整屏 |

11:21 的加 21 ms 来自 `runPaths` 与 `maskGradients` 两个缓存，机理见上节，已默认关闭。11:32 的加 5.6 ms 落在 `submit`，不在 `sync`：脏区算成了整屏，于是每帧多做一次 `canvas.copy(20.7MB)` 交给上传批次。根因是 `hudDirtyRect` 在 `clip` 变化时把父裁剪也并进了脏区，而滚动文字的 `clip` 每帧都在动，它的父裁剪就是整屏。改成只并本作用域裁剪之后的两块即可。这一条回归测试抓不到，只能靠 `hudDirtyPercent` 看。教训是脏区算法里任何「并上一个更大的矩形求稳」的写法都会把优化整条吃掉；宁可在小区域上多画几次，也不能把父容器拉进来。

#### 相交预筛

脏区解决了像素，但没解决命令条数：`Glyphs::renderCommands` 仍然是整条流走一遍。QPainter 会把裁剪区外的像素丢掉，可下面这些跟像素无关的成本一样照付：每条命令的 `QJsonArray` 取元素与 `toDouble()` 换参数；`text` 的字形查找与 `layoutText`，`art` 的美术字遍历；`fill-path` 与 `path` 的 SVG 路径解析；`image` 的 `host.image(key)` 封面查找。滑列表时 `brand`、`navigation`、`footer`、`playerBar`、右侧遮罩一条都没变，却每帧重算。

`Glyphs.cpp` 因此加了一层相交预筛：按命令自己的舞台包围盒（1080 高度坐标系）先判一次与当前裁剪区是否相交，整体在外面的直接 `continue`。规则三条，都是拿不准就照画：

1. 结构命令永不跳过。`save/restore/alpha/clip` 只影响状态，跳过会让裁剪栈错位。
2. 坐标一变就整帧放弃。出现 `translate/scale/rotate` 后，命令坐标不再等同舞台空间，`cull` 置 false，本帧剩下的命令全部照画。列表页本身不用变换，只有 boot、弹层与设置页用。
3. 包围盒保守。`text` 按「每字符 1.1 em 加字距」估宽（中文全宽 1 em，拉丁约 0.55 em，取 1.1 对拉丁是两倍富余），基线上下取 −1.05 与 +0.4 em；路径类用 `boundingRect()` 再按半个笔宽外扩；`gradient` 是整屏铺底，`art` 的 `count < 0` 长度不可知，一律照画。

整窗重画时裁剪区就是整屏，所有命令都相交，行为与改动前逐条一致。代价是每条命令多一次矩形相交判断。

命中率进性能 JSON：`hudCullPercent` 等于被跳过的命令数除以参与判断的命令数。滑列表时静态画面一条都没动，这个数应该很高；接近 0 说明脏区几乎盖满全屏，预筛没有可用空间。

#### 三处 GUI 线程白付开销

`width()`、`wrap()`、`NativeHud::fit()` 原来都用「把参数序列化成一份 JSON」当缓存 key。这三者都在热路径上：滑动时每个滚动标题每帧都要过一遍 `fit()`，而序列化加 UTF-8 往返比查缓存本身还贵。已改成 `QChar(0x1f)` 定界符拼接，double 用 `'g', 17` 保证往返精确，缓存语义逐项等价、命中率不变。

`Engine::commands()` 从按值返回改成 `const QJsonArray &`。命令流只在下一帧 `update()` 才换，本帧绘制期间读取是安全的，省掉每帧几次原子引用计数往返。

`Engine::update()` 里那次「命令流是否变化」的 `commands != m_commands` 深比较也删了，仅 Android 分支。`hudDirtyRect` 的公共前缀比对顺带就能判出逐条相同，并把结论放在 `HudDirtyResult::equal` 里，同一条流不必遍历两遍。

#### 探针与回退

- `hudDirtyPercent` 是性能 JSON 新字段，主通道。每个 500 ms 采样里记录「重画像素 / 画布像素」。接近 100 就是整屏重绘，优化没生效；40 左右说明只重画了曲目条带；`hudPaints` 是同窗口的绘制次数。设备上设不了环境变量，OPPO 的 logcat 配额还会把行挤掉，而 `RHINE Diagnostics` 每次都会拉回来，所以优先看这个。
- 日志副本：同一组数字每 240 次绘制打一行 `HUD 脏区: 平均 x% / 峰值 y% 画布`。
- `RHINE_HUD_TEXTURE_SCALE=50..100`（默认 100）：HUD 纹理分辨率档。脏区再小，遇到整块重画（换页、启动动画、封面到达）时这是唯一能直接砍像素数的旋钮；85 就是 0.72 倍像素，上传量同比例下降。纹理被缩过会自动切成线性过滤。
- `RHINE_HUD_DIRTY_RECT=0`：一键退回 Qt 默认节点加整窗重绘，用于 A/B。默认开启。
- `RHINE_HUD_CULL=0`：关掉相交预筛，回到整条命令流每帧全走一遍。默认开启，只在脏区重画的路径上起作用；整窗重画时本来就没有可跳过的命令。

开关默认值有一个坑：`qEnvironmentVariableIntValue(name) != 0` 在变量未设置时返回 0，拿它当「默认开启」会让开关实际是关的，11:21 那轮就踩了这一下，白费一次构建。默认开启必须写 `qEnvironmentVariable(name).isEmpty() || value != "0"`。自检脚本里已加断言防回归。

隔离性：`render/HudDirtyRect.h` 只在 `Engine.cpp` 的 `#if defined(Q_OS_ANDROID)` 分支里 include 和调用；`Hud` 的脏区成员、`scheduleUpdate()` 的局部分支、`updatePaintNode()` 的 Android 实现全部包在 `#if defined(Q_OS_ANDROID)`；`HudUploadTexture` 只新增了 `paintRegion()`，macOS 用的 `paint()` 加 `findDirtyPixels()` 逐字未动。相交预筛同样整段包在 `#if defined(Q_OS_ANDROID)`，`RHINE_HUD_CULL` 只在 Android 读；非 Android 连 `outside()` 都不存在。三处缓存 key 与 `commands()` 返回引用是全平台改动，但语义逐值不变，`Qt/tests/` 里与 HUD 相关的断言不涉及 key 的构造方式。

验证方法：装新包后重录一份 `RHINE Diagnostics`，看 `latestSyncCpuMs` 是否从约 42 ms 掉下来、`presentGapMs` p50 是否接近 33 ms（30 fps）、`over33ms` 是否明显变少，同时抓一行 `HUD 脏区` 日志确认占比。没有实机数据前不要下结论。

还没做：把 HUD 命令流按「静态背景 / 动态条带」拆成两张纹理叠层。那样静态层（brand、导航、footer、播放栏、右侧遮罩）连脏区那 40% 都不用重画，是这条路的终点，但需要先给命令流打上分区标记。

### 4.5 HUD 换页不刷新：一个脏区归因故障

症状：在列表页静止数秒、引擎进入按需休眠后，再进入歌曲详情，HUD 停在上一页内容。3D 唱片已切换，顶部标题、右上导航、底部播放栏都在，唯独右侧新增的详情卡片整块空白。按钮命中区是独立发布的，所以会出现「看不见但点得到，点一下 HUD 就显示」。用户实测开启唱片旋转即可绕过。

前五轮修复都在加固 `hudUpdated → 置脏 → 出帧` 这条事件链，分别改了数据判据、`notifySceneRenderers`、alpha 收敛、伪时钟和让出握手。第五轮曾把根因定为「0/1 ms QTimer 连轴转饿死 Qt Quick render sync」，并落地了 `m_hudFramePending` 握手。2026-11-07 04:15 的设备包经 APK 字符串比对确认已含第五轮代码，`libRhineMusicDatabase_arm64-v8a.so` 里能找到 `HUD frame: consumed`、`HUD detail:`、`publishHudFrame`，症状依旧，该结论至少不完整。

先看呈现架构，相关代码在 `Qt/src/render/SceneLayerHost.*` 与 `PresentationShell.*`。Android 没有 Qt 默认渲染循环。两层离屏 `QQuickWindow`（3D 与 UI/HUD）各挂一个 `QQuickRenderControl`，由 `PresentationShell::step()` 在 GUI 线程用单发 `QTimer` 手动驱动 `polishItems → beginFrame → sync → render → endFrame`。`Q_OS_LINUX` 分支（Android 命中）里，Qt 的 `renderRequested` 与 `sceneChanged` 信号只计数不置脏，overlay 层的 dirty 只来自三处：`hudUpdated` 转发（`PresentationShell` 构造时连接）、每 20 帧 renderFrame 兜底、输入转发 `markContentDirty()`。`renderLayer()` 只有在该层 dirty 时才 `sync()`，`updatePaintNode` 才有机会执行。`requestWindowFrame()` 的注释也印证：没有帧就不会走 `commitTextureOperations`，纹理仍是空的，按钮能点但整层 HUD 不显示。vulkan 后端在 step 尾部 `scheduleNext(idle ? 100 : 0)` 自续；非 vulkan（GLES 回退）走 `else if`，只在 `contentDirty || m_pendingRealFrame` 时续排，否则停泵。`step()` 开头的 `!isVisible() || !isExposed()` 是静默 return、不重排，Surface 状态瞬时抖动就能让泵无声死亡。

这条事件链环节多、跨两层、全靠信号接力。五轮修复只要断点在链上任何一处，症状就不会变，而静态推演找不到断点。输入转发路径（`markContentDirty` 加引擎唤醒加命令流真变化）恰好完整，这就是「点一下就好」的原因。

运行时证据（`adb logcat -d` 加连续 `screencap`，静止 8 秒后操作）：

| 观测                                                                                          | 结论                                      |
| --------------------------------------------------------------------------------------------- | ----------------------------------------- |
| `HUD detail: scene=1.000 wall=1.000 alpha=1.000` 每 30 次 draw 一行，间隔 30 ms（约 1 ms/帧） | `step()` 与 `draw()` 一直在跑，数据没冻结 |
| 40 帧 PNG 逐字节相同，连 3D 都静止                                                            | 渲染帧根本没出                            |
| 拼图对比：休眠后进详情右侧空白；未休眠切换右侧完整                                            | 纹理停在上一页，新增区域从未上传          |
| 诊断曾中断 53 秒                                                                              | 那段时间确实在按需休眠                    |
| APK 解包 grep 诊断字符串命中                                                                  | 第五轮代码确实在设备上，「没重编」已排除  |

第六轮不再依赖信号接力，把「HUD 纹理落后于命令流」变成每个呈现步自检的不变量：

1. 轮询兜底：`PresentationShell::step()` 在 renderFrame 之前，仅 Android，检查 `m_backend->hudFramePending()`。为真就 `m_host->markOverlayDirty()` 强制 overlay 层置脏，本次 renderFrame 必然重画 HUD；pending 一清位即零开销。Engine 侧另有 2 秒 failsafe 兜住病态。
2. 泵续命：`step()` 的不可见或 exposed 早退分支不再静默 return，改为每 100 ms 重排一步，并在累计 60 步时打诊断；Surface 抖动后最多 100 ms 自动复活。
3. GLES 停泵路径：非 vulkan 后端的尾部 `else if` 纳入 `m_backend->hudFramePending()`，停泵期间 pending 也能继续排队。
4. HUDFLOW 埋点五处，默认开、限流 1/60 到 1/240：发布侧（`HUDFLOW 发布`）、Hud 调度侧（`HUDFLOW 调度`）、sync 侧（`HUDFLOW sync`，含 region 尺寸与空区域）、轮询兜底（`HUDFLOW 轮询兜底`）、泵停摆（`HUDFLOW step 停摆`）。

复现后的取数命令如下。OPPO 系统日志会淹没全量 logcat，必须按 PID 过滤：

```sh
adb logcat -d --pid=$(adb shell pidof rhine.music.database) | grep HUDFLOW
```

判读方式：有「发布」无「轮询兜底」，说明泵没跑到 renderFrame，去看「step 停摆」；有「轮询兜底」无「sync」，说明 overlay 置脏了但 renderFrame 没消费；有「sync」且 region 大于 0 但屏幕没变，问题在合成与呈现段；`sync` 的 region 是 0x0，说明 item 脏位或基线又出了问题。

第七轮拿到了决定性证据。第六轮包复现后，`adb logcat -d` 仍抓不到任何应用日志。OPPO 的 logd 环形缓冲会覆盖旧日志，改用实时监听（`adb logcat --pid=<pid>` 后台写文件）后一次拿全，复现时刻的日志是：

```
HUDFLOW 发布 #241: grace=0 过渡窗口=1
HUDFLOW 调度 #241: fullRepaint=0 engineDirtyFull=1 item=1219x762
HUDFLOW sync  #241: region=2880x1800 full=1
HUD detail: scene=0.000 wall=0.892 alpha=0.892
HUD frame: consumed region=6x6
HUD detail: scene=1.000 wall=1.000 alpha=1.000
```

每次 render sync 只重画了 6×6 设备像素。事件链从发布到调度再到 sync 全程通畅，前六轮加固的方向全部落空，坏的是 sync 画的内容。三层缺陷叠在一起：

1. `HudDirtyRect.h` 的 `collectRange` 静默跳过 `alpha` 命令。前缀与后缀对齐会把未变命令尽量归入两端，详情淡入期间命令流里唯一逐帧变化的命令就是 alpha（详情卡片的透明度）。它被跳过后归因结果就是空矩形。
2. `Hud::scheduleUpdate()` 的空矩形被 `adjusted(-2,-2,2,2)` 变成 4×4 伪区域，恰好绕过「宽小于 1 整窗兜底」，换算成设备像素正是日志里的 6×6。
3. 第一次进详情能正常显示纯属侥幸：封面异步加载完成触发 `coverArrived` 分支强制整窗；第二次封面已缓存，没有兜底，归因缺陷暴露。「点一下就好」是输入转发走全量置脏，「开唱片旋转能绕过」是持续出帧加封面与时序差异。

修法分三层，根因、防御、兜底各一层：

1. `collectRange` 遇 `alpha` 不再跳过，把当前裁剪区并进脏区。alpha 是作用域级修饰，保守覆盖其可视范围（`HudDirtyRect.h`）。
2. `scheduleUpdate()` 在 `adjusted` 之前判 `stage.isNull()`，空归因直接整窗，不给 adjusted 变出伪区域的机会（`Hud.cpp`）。
3. Engine 侧归因后，过渡窗口与详情宽限期内不信任归因结果，强制 `m_hudDirtyFull = true`。详情淡入是整页过渡，约一秒的全屏成本可接受，也兜住「alpha 作用域延伸到后缀段」的残余风险（`Engine.cpp`）。

`m_fullRepaint` 在 `updatePaintNode` 尾部清位，过渡期结束后自动恢复局部重绘，滑动优化不受影响。

前几轮有几处改动保留下来，作为补充防御，不是主因：

- 页面身份 `mode / viewer / detail` 变化触发 600 ms 过渡窗口，`pageSwitch` 当帧强制 `m_hudDirtyFull = true` 整窗重绘，局部重绘会留上一页残影。
- `Hud::requestWindowFrame()` 在 `scheduleUpdate()` 四条出口显式调用 `window()->update()`；脏区归因不到时不再静默 return，改整窗兜底。
- `notifySceneRenderers(visualChanged || hudChanged || m_detailGrace)`。
- `NativeSceneFrame.cpp` 的 `m_changed = detailFading`、`updateDetailGrace()` 墙钟宽限期、`NativeHud` 详情淡入的墙钟下限。这些在正常路径下无害。

这轮最该记住的是排障顺序：连续多轮「改完让用户重建、问题依旧」时，先拿运行时证据再动手。`adb logcat` 探针加逐帧截图比静态推理便宜得多。用户提供的「某个看似无关的设置能绕过」这类线索，往往直接指向真正的时序条件。三条实证手段这次立了功：APK 解包 grep 诊断字符串，能确认设备上装的到底是不是最新代码；`adb logcat -d --pid=<pid>`，能在全量 logcat 被系统日志淹没时按进程过滤；`-d` 读的是环形缓冲，OPPO 上会被冲掉，真正可靠的是实时监听，复现完再读。另外，多环节信号链靠逐环加固修不完。改成「每步自检的不变量轮询」能保证有帧，但帧里画的内容是另一条独立故障线，埋点必须覆盖到「每次 sync 实际画了多大区域」这一层。

封面页触控在 `Overlay.qml` 与 `TouchInput.qml` 里，桌面、iOS、Android 一致：

- 单指拖动走 `inputLayer` 的 `pointer*`，再到 `NativeViewer::pointer` 改 theta 与 phi，即旋转。
- 双指捏合新增 `PinchHandler`（仅触屏、仅 viewer），经 `wheelInput` 到 `NativeHud::wheel` 的 viewer 分支，再到 `NativeViewer::pointer("wheel")` 改 radius，即缩放。
- 双指拖动做平移（2026-11-07 新增）：PinchHandler 的双指质心位移经差分后 `rhine.pointer("pan", dx, dy)` 直通 `NativeViewer::pointer` 的新 "pan" 分支——沿相机右、上向量一次合成移动注视点（与方向键平移同一机制、同一 5 长度限幅），dx 与 dy 同时生效，任意斜向平移都是一条直线，不做轴向吸附。语义是「拖动内容」：手指往哪拖，内容往哪走。灵敏度按焦点平面 `2*radius*tan(fov/2)` 投影换算，与 `perspective(34°)` 一致，约 1:1 跟手且随缩放半径自适应。两个实现要点：QML 侧 `Connections` 同时挂 `onTranslationChanged` 与 `onCentroidChanged` 双信号，Qt 版本 API 有差异时哪个存在都能触发，重复触发时位移差为 0 天然幂等，且 Connections 的函数语法在信号不存在时静默跳过，不会像 `onXxx:` 赋值那样让整个 Overlay 加载失败；`NativeApplication::pointer` 开头的播放栏与弹窗命中判定按指针位置过滤事件，而 pan 的 x 与 y 是增量，必须用 `type != "pan"` 豁免，否则往左上拖时增量值恰好落进播放栏矩形会被误判吞掉。`NativeScene::pointer` 开头的 `m_changed = true` 保证平移每帧出帧。
- `TouchInput` 的 DragHandler 在 viewer 打开时禁用，否则单指拖动会被同时换算成滚轮，变成边旋转边缩放。
- 双指激活时发一次 `pointercancel` 结束可能已开始的单指旋转，并屏蔽捏合期间的 `pointerdown/move/up` 转发。桌面滚轮缩放语义逐值不变。

Qt 6 的坑：`PinchHandler` 没有 `onActiveScaleChanged`，`activeScale` 的 NOTIFY 是 `scaleChanged(qreal delta)`，`delta` 本身就是这一帧的乘法变化量。缩放系数 350 来自 `NativeViewer` 的 `pow(0.95, 0.7*|delta|*0.01)` 与 `-delta*8` 换算。

自检脚本 `.workbuddy/tmp/perf/hud-viewer-touch-check.py`（63 项）覆盖墙钟宽限期、休眠实时判据、HUD 墙钟下限与诊断日志、四条出帧出口、空脏区兜底（含第七轮 `stage.isNull()` 前置整窗）、待呈现握手、`alpha(opacity)` 来源、捏合信号名、第六轮轮询兜底与泵续命、第七轮 alpha 归因与过渡期强制整窗、双指平移的向量合成与增量豁免、括号配对。`hud-dirty-check.py`（57 项）的「alpha 参与脏区」断言已随第七轮语义反转。

### 4.6 冷纹理准入：Android 放宽到 500 ms

`Qt/src/render/MusicTextureAdmission.h` 是「快速滚动时先别建封面或标签纹理」的那道闸。焦点 key 在单调时钟上稳定 `delayMs` 之后才允许创建。桌面默认 100 ms，Android 改成 500 ms（`PlatformTextureAdmissionMs`）。

手机上一次 fling 能跨过十几条，100 ms 后焦点早已换过两轮，等于边滑边给已经离开视野的条目建纹理，GPU 上传和 GUI 线程都被拖住。500 ms 让手指停稳半秒才建冷纹理。已经准入过的 key 仍然立即命中（`MaxAdmitted = 32` 的热缓存），切歌回来不等待；隐藏窗口期间不计时，恢复后从恢复时刻重新计时。`RHINE_TEXTURE_ADMISSION_MS` 仍然优先：设 `0` 关闭延迟，设 `0..60000` 内的毫秒值生效，非法值回落到平台默认，不是 0。非 Android 逐值不变，`Qt/tests/MusicTextureAdmissionChecks.cpp` 的 `== 100` 断言不受影响，Android 不编译 `Qt/tests/`。

#### 非当前唱片不再是白板

放宽到 500 ms 后暴露出一个一直存在的缺陷：非当前命中卡片的标签面回落到 1×1 白色，盘面回落到 `placeholderCover`，于是除了当前命中，其他唱片全是白板或灰块。真机截图里左侧归位的那只磁带盒正面是一个空白灰方块，右侧选中那只才有印刷。

先排除一个自己挖的坑：`scene-fixture.json` 的结构是 `{"frame": {...}, "rays": [...]}`，draws 在 `frame.draws` 下面。直接读顶层 `draws` 会得到 0 条，上一版就是据此误判「fixture 没有 draw」。两份 fixture 各 17 条，其中 `frame.draws[16]` 是唯一 `label: true` 的 `mesh=-1` 静态陈列唱片，没有 `musicKey`。运行期的卡片由 `SceneAppearance::actorTemplate` 的部件经 `NativeCards::makeDraw` 逐帧展开，模板里 `label` 恒为 `false`，每个 actor 只贡献 `mesh=-1` 一块标签 draw。`TEXDIAG` 的 `label=N` 等于静态唱片 1 加本帧 actor 数。

- 标签：`key == selectedKey` 才查 `labels[]`，否则 `labels.value(key, white)`，即白板。
- 盘面：`mesh == -2` 才读 `covers[]`，`key` 不是当前曲目就回落到 `placeholderCover`（灰绿圆环）。

修法是 `updateMusic()` 的 `labelOnly` 参数加停稳后按预算补建。`RhiScene::render()` 里 `settled`（当前焦点已准入）才放开 `labelTopUp` 与 `coverTopUp`，各 2 张/帧。名字带 `TopUp` 是必须的：`coverBudget` 已经是成员 `RhineRender::CoverPrepBudget`（封面预处理的在途并发闸），同名局部变量会静默遮蔽它。

- 标签先补。512×220 加 mip 约 600 KB，是封面成本的十分之一，缺它的表现最刺眼。
- 封面要 `!it->cover.isNull()` 才补。上一版漏了这一步：Engine 只给当前曲目写 `m_musicTextures[musicKey] = {current, m_coverImage}`，非当前条目的 `cover` 是空图，而旧条件又要求它非空，补建循环一行都没跑到。这就是「改了但问题依旧」的直接原因。
- 已准入分支也要同时判 `labels` 与 `covers`。曾在「只补标签」版本里补过标签的 key，`labels` 命中而 `covers` 空缺，只看 `labels` 就永远不补封面。这一段用 `#if` 包住，桌面与 iOS 的判据逐字不变。

为什么不一次补完：可见的归位卡片通常个位数，2 张/帧两秒内补齐；同帧全建会在手指抬起那一帧堆出十几毫秒的 GUI 尖峰，正好落在观感最敏感的节点上。

上游还有一个问题：非当前条目的封面图根本没有被加载。第一轮改完重建后 TEXDIAG 变成 `mt=7 adm=2 gated=5 discO=6 covers=2`，标签补上了（`labels` 从 1 到 8），封面却只涨到 2。原因在 Engine 里只有「成为当前曲目」的那一帧取一次图：

```cpp
m_musicTextures[musicKey] = {current, m_coverImage};   // m_coverImage = host.image(m_cover)
```

切歌瞬间 `host.image()` 往往还没解码完，条目里就留下空 `QImage`，之后永不回填，于是 `RhiScene` 的 `!it->cover.isNull()` 把这些条目全挡在门外。两点关键：

- 不能只查 `host.image(url)`。缓存键是 `Host::loadCover()` 里加过 `param=NyN` 的改写 URL，拿 `item["cover"]` 的原始地址去查永远 miss。必须主动 `loadCover`，回调里再按返回的键取图。`Host::image()` 只读缓存，不触发加载。
- 回填放在 prune 之后，只给真正留下来的条目请求。`QSet<QString> m_coverRequests` 记已发起的 key，防止每帧重复排队，`trimMemory()` 时清空，Host 丢像素后要允许重试。
- 取 512 像素（`loadCover(..., 512)`），一张约 1 MB，是当前曲目 1024 封面的四分之一。`MUSIC_TEXTURE_BUDGET_BYTES` 是 64 MB，7 张各 1.4 MB（含 mip）远没到线。
- 全部包在 `#if defined(Q_OS_ANDROID)` 内，桌面与 iOS 不做这份回填。

有曲目身份但不是当前曲目的卡片不许借当前曲目的文字（B02），否则上一首标题会跟着卡片飞。它们只要当过焦点就会有 `m_musicTextures` 条目，被上面的补建逻辑填上自己的标签。

TEXDIAG 现在多几栏：`mt`（`musicTextures` 条数）、`adm` / `gated`（本帧准入与被闸）、`curC` / `curL`（当前 key 是否已有封面或标签纹理）、`discE` / `discS` / `discO`（盘面 draw 的 key 分别是空、当前、别的曲目）与 `discKey`（第一条盘面 draw 的 key 前缀）。`mt == 1` 就说明 Engine 没登记非当前条目，补建无从下手，要往上游查；`mt >= 2` 而 `labels` 迟迟不涨，才是本段逻辑没生效。

先分清是哪条通道：截图里那块灰方块的实测像素是 `200,203,192`（G 大于 R 大于 B，偏青绿），与 `placeholderCover` 的底色 `94,115,112` 同色系；白标签面在暖光下是 R 大于 G 大于 B（同一张图卡片亮面 `177,174,170`）。颜色通道顺序就能区分缺标签和缺盘面封面，不必等重建。

自检 `.workbuddy/tmp/perf/label-fallback-check.py`（19 项）覆盖「空 key 回落」「封面仍用 allowResources」「非 Android 判据逐字不变」「`!it->cover.isNull()` 必须还在」「盘面 key 分三类」「`updateMusic(item, cover` 只有一处」等这段最容易写错的点。

### 4.7 性能探针与性能面板

切歌动画的掉帧要先把 `step` 分成三段看。`stepSceneSampleMs` 是场景采样，`stepObserveMs` 是曲目观察与专辑跟随，`stepHudDrawMs` 是命令流重建。三者之和加上返回对象组装约等于 `stepMeanCpuMs`。Android 上无条件计时，设备设不了 `RHINE_STEP_PROBE`；非 Android 仍然只在环境变量开启时才打印。

判断方法：录一份 `RHINE Diagnostics`，不要滑动。`stepHudDrawMs` 占大头就是命令流重建贵，下一步要复用或懒构建命令数组，而不是继续抠绘制；`hudDirtyPercent` 仍接近 100 说明脏区没生效；`hudCullPercent` 很低说明脏区盖满全屏、相交预筛没有空间；三者都不高而帧仍然长，那就是 3D 换纹理或封面准入时机的问题。

打开性能面板后掉帧，在 Android 上很容易误判成移动端性能不够。实测归因后跟平台无关，是面板自己的刷新链路：`details` 是几百行的长文本，`Text` 每次拿到新 text 都要重新布局并重建字形；而 7 个 `Q_PROPERTY` 原本共用一个 `NOTIFY changed`，每 500 ms 采样一次，整段详情就必然重排一次。观测本身成了被测对象的一部分。

修法与验证要点见 `docs/RENDER-ARCHITECTURE.md` §3.4「面板自身不能拖帧」：属性各自 `NOTIFY`、`details` 独立降频到 1 s、收起面板时直接停止重建。这一版收敛了面板刷新，但打开面板后掉帧的问题仍未完全解决。排查 Android 掉帧时，如果面板是打开的，先把它关掉再录 `RHINE Diagnostics`，否则采样里会混进面板刷新带来的周期性尖峰，与 HUD 和 3D 的账混在一起。

## 5. 打包与体积

### 5.1 LTO

`CMakeLists.txt` 给 Release 打开的 `INTERPROCEDURAL_OPTIMIZATION` 在 Clang（含 NDK）上展开成 `-flto=thin`。`Qt/Android.cmake` 现在关掉它，改成显式可切换的 `RHINE_ANDROID_LTO`（CMake cache 变量，`-D` 可覆盖），默认 `full`：

- `full`（默认，死代码消除最彻底）：`-flto` 编译，链接带 `--lto-partitions=<nproc>`（`ProcessorCount` 探测）。全量 IR 合并的单线程是瓶颈，分区只是把 codegen 拆开并行，分区之间不再互相内联。实际效果介于 thin 与纯 full 之间，但死代码消除仍是三种形态里最彻底的。
- `thin`（回退，并行）：`-flto=thin` 编译，链接带 `--thinlto-jobs=<nproc>`。构建时间接近普通编译，跨 TU 内联受导入限制；full 的链接耗时不可接受时切到它。
- `off`（兜底）：不加任何 LTO 标志。

三种形态都由同一个 generator expression 限制在 Release。IPO 的关闭是无条件的，任何形态下都不能让 `-flto=thin` 与 `-flto` 出现在同一条命令行上。桌面与 iOS 保持 CMake 默认的 thin。

两条 Android 链路都显式钉住档位，防 cache 漂移（§5.5 的教训：CMake 不会用源码新默认覆盖已有 cache）：`scripts/build-android.cjs` 与 `scripts/build-flutter-android.cjs`（2026-11-20 起）都在 configure 时传 `-DRHINE_ANDROID_LTO=${RHINE_ANDROID_LTO || 'full'}`、`-DRHINE_ANDROID_SIZE_OPT=${RHINE_ANDROID_SIZE_OPT || 'oz'}` 与 `-DRHINE_ANDROID_NORMAL_RGBA8=ON`（最后一个与烘焙硬编码 `RHINE_BAKE_NORMAL_RGBA8=1` 强绑定）。

**Qt kit 本身**（`build-qt-android.cjs` 交叉编译的 `libQt6*.so`）2026-11-20 起也开 LTO：qtbase 的 configure 传裸 `-ltcg`（boolean 类型选项不消费下一个参数，`qt_commandline_boolean` 对空 val 默认取 yes；写成 `-ltcg yes` 会让 `yes` 留在参数队列报 `Invalid command line parameter 'yes'`），经 `QtProcessConfigureArgs.cmake` 落成 `CMAKE_INTERPROCEDURAL_OPTIMIZATION_<CONFIG>=ON`，其余模块在 `buildModule()` 直接传 `-DCMAKE_INTERPROCEDURAL_OPTIMIZATION=ON`。注意 Qt 的 ltcg 走 CMake IPO，Clang 上是 **thin** 而非 full——Qt 没有暴露 full 的入口，手工塞 `-flto` 脱离官方路径，不做。shared 库的导出符号拦掉跨库 DCE，收益主要是各库内部的死代码消除与 ICF（Qt modules 约 43 MB 原始，估 5-8%）；代价是每个模块的大链接显著变慢，且 Qt 官方 Android 包同样不开 ltcg，属冷门组合，kit 重建后需真机回归。

### 5.2 APK 体积构成

168 MB、`a6724e5` 那一版的构成：

| 项                                            | 体积    | 处理                                    |
| --------------------------------------------- | ------- | --------------------------------------- |
| `libnode.so`                                  | 47.2 MB | Node 运行时，动不了，已 strip           |
| `libRhineMusicDatabase.so`                    | 39.7 MB | 其中 `.rodata` 约 35 MB 是内嵌 qrc 资源 |
| Qt6Core / Gui / Quick / Qml                   | 31.1 MB | 必需                                    |
| QuickControls2 六套样式                       | 15.6 MB | 必须保留，在 QtLoader 启动清单里        |
| `classes.dex`                                 | 6.9 MB  | Clarity、Bugly、Kotlin、protobuf        |
| QuickDialogs2QuickImpl                        | 3.0 MB  | `QtQuick.Dialogs` 在用，保留            |
| 字体 ×4（MiSans light/regular/demibold/bold） | 28 MB   | 未动                                    |

已做的裁剪与压缩：

1. QuickControls2 样式包曾按「QML 没有 import QtQuick.Controls」排除，现已全部恢复。这个判据是错的，原因见下文 QtLoader 的教训。
2. qmltooling 调试插件约 1 MB，是唯一还保留的 `.so` 排除项，它不在部署清单里。Qt 打包链路经 `scripts/android-gradle-sync.cjs` 注入 excludes；Flutter 链路的 `android/app/build.gradle.kts`（`packaging.jniLibs.excludes`）2026-11-19 起补齐了同一条规则。
3. Android 包不再带 `archive-baked-surface-bc7.bin`（1.4 MB）。GLES 上 `isTextureFormatSupported(BC7)` 恒为 false，RhiScene 直接跳过。
4. ETC2 产物不再烘焙也不再打包（699 KB，每次省十几秒）。编码器有缺陷，已默认关闭，见 T1。
5. `.so` 压缩存储（`RHINE_ANDROID_LEGACY_PACKAGING`，默认 `1`）。Qt 模板的 `useLegacyPackaging=false` 把 152 MB 的 `.so` 原样塞进 APK，九成体积都在这。改成 `true` 后 AGP 用 deflate 压缩，下载体积大约降到六成。代价是安装时解压到 `/data/app/.../lib/`，首次启动多一次解压。对 sideload 分发，下载体积比安装后占用重要，所以默认开；改回用 `RHINE_ANDROID_LEGACY_PACKAGING=0`。
6. R8 收缩（`RHINE_ANDROID_R8`，默认 `1`）：`minifyEnabled` 加 `shrinkResources`，但不混淆（`-dontobfuscate`）。所有 JNI 入口（QtActivity、QtNative、RhineMediaService、Consent 系列）都按类名与方法名字符串查找，混淆改了名字就是启动即崩。keep 规则在追加段里配置期生成到 `projectDir/rhine-r8.pro`：`org.qtproject.**`、`rhine.music.database.**`、两个 SDK 全类名加各自 `dontwarn`，以及 `keepclasseswithmembernames ... native <methods>`。效果实测 `classes.dex` 从 6.9 MB 降到 1.7 MB，androidx 与 Kotlin stdlib 被大幅收缩。

实际效果：`6d0c95f` 起的 APK 从 168 MB 降到 69 MB，主要来自 `.so` 压缩与 R8。2026-11-07 恢复 10 个 QQC2 样式库后体积会回升若干 MB。正确性优先，这 10 个库在 `qt_libs` 启动清单里，删掉就起不来。

排除清单的教训值得单独记：QtLoader 按 `array/qt_libs`（`aapt2 dump resources <apk>` 可读）顺序逐个 `System.load`，遇到第一个缺失就抛 `UnsatisfiedLinkError` 并 `System.exit(-1)`，弹「您的应用程序遇到一个致命错误导致它无法继续」。真机日志一次只暴露一个缺失库，修好一个才轮到下一个。第一晚是 `Qt6LabsFolderListModel`（0.1 MB，`QtQuick.Dialogs` 的 FolderListModel 后端），第二晚是 `Qt6QuickControls2UniversalStyleImpl`。正确做法是离线把部署清单与 APK 内容做完整差集（`.workbuddy/tmp/crash/qt-libs-diff.py`），一次补全。清单 38 项缺 10 个，全是五套 QQC2 样式及 StyleImpl，且全部在 `qt_libs` 里。Android 部署清单是整模块收集的，与 QML 是否 import 具体样式无关，「QML 没 import」不能作为裁剪依据。结论是只能排除 `qt_libs`、`bundled_libs`、`load_local_libs` 里没有的库。排除前用 `.workbuddy/tmp/crash/qt-libs-verify.py` 预演，别靠真机逐个试错。`apk-size-check.py` 与 `gradle-additions-check.py` 都有「不得排除 qt_libs 库」的防回归断言。

### 5.3 zipalign 与 zopfli

zipalign 已在构建链里：`scripts/build-android.cjs` 在 apksigner 之前跑 `zipalign -p -f 4`。顺序不能反，v2/v3 签名的摘要覆盖整个 ZIP 字节流，签名后再对齐会破坏签名块。

zopfli 是可选工具，默认不接入构建链。DEFLATE 的高强度编码器输出仍是合法 DEFLATE 流，对 AGP 已压缩的数据通常再省 3% 到 8%。`scripts/optimize-apk.py` 做完整三步：重压、`zipalign -p -f 4`、用与构建链同一把钥匙重新签名并 `verify`。项目根发布密钥优先，否则用 `output/android-work/debug.keystore` 的 `rhine-debug`。重写 ZIP 一定破坏 v2/v3 签名，必须重签。

条目策略：STORED 原样拷贝（`resources.arsc`、noCompress 的 rcc 资源）；DEFLATED 重压后没有占到便宜，或低于 `--min-size`（默认 64 KiB）的，字节级保留原流。参数：`--iterations` 默认 15（官方默认，15 到 50 实测小于 0.3%，不值得），blocksplitting 00 保持开；zopfli 的 C 扩展不释放 GIL，实测双线程 1.08x 约等于无加速，所以并行用 `ProcessPoolExecutor`，每条目一个任务，主进程按 ZIP 顺序写回，峰值内存约 300 MB；`--workers` 默认核心数乘 4。iter1 实测（`--min-size 150000 --iterations 1`）：28 条重压、净省 1.9 MB、墙钟 257 s、CPU 并行约 3.7x。全量 iter15 慢一个数量级，交由构建者自行取舍。用法：

```sh
/home/aibeto/.workbuddy/binaries/python/envs/default/bin/python3 \
scripts/optimize-apk.py output/android-work/aligned.apk
```

实现要点：CPython 的 `zipfile` 对 DEFLATED 条目内部用 `zlib.compressobj(-15)`，脚本替换 `zipfile.zlib.compressobj`，把压缩器输出换成预备好的 raw DEFLATE，CRC 与 size 仍按原文计算。zopfli 0.4.x 的 `compress()` 输出的是 zlib 容器，要剥掉 2 字节头与 4 字节 Adler-32 并 round-trip 校验。保留原流的路径同样做 round-trip。第一版这里有个偏移 bug，`fp.read(n)` 的参数是读取字节数而非绝对偏移，写出的 APK 里 manifest 是 0 字节压缩流；zipalign 不校验放行，apksigner 才炸。round-trip 在写入前就拦住这一类结构损坏。

### 5.4 还剩两块大的

- 字体 28 MB：4 个字重各约 7 MB，是整个 `.rodata` 的最大头。可行方向是减少字重（light 与 demibold 交给 `QFont::setWeight` 匹配到 regular 与 bold），或按常用字子集化。两者都会改变界面观感，且中文歌名与歌手是动态文本，子集必须覆盖任意汉字。
- Node bundle 20 MB（`worker.cjs` 14 MB 加 `xhr-sync-worker.js` 6.4 MB）：2026-11-19 起 `scripts/bundle-bridge.cjs` 与 `scripts/bundle-plugins.cjs`（xhr-sync-worker 的 build）的 esbuild 已开 `minifyWhitespace` 与 `minifySyntax`（不开 `minifyIdentifiers`，jsdom 依赖函数名与类名），预计砍掉四成。仍需真机验证桥接与歌词、登录链路。

其余常见体积手段在 AGP 9.1.0 下核实过现状（2026-11-20，结论同时钉在 `android/gradle.properties` 注释里）：

- **R8 已是 full mode**：AGP 8 起 full mode 是唯一行为且不可关，`android.enableR8*` flag 已废弃（写上只会有 unknown-property 警告）。full mode 的高危点排查过：app 侧 Kotlin 无 native 方法、无 Parcelable，enum 全部编译期静态引用；按名查找的类只有 `org.qtproject.qt.android.*`（`proguard-rules.pro` 已整体 keep）与 manifest 声明的 `MediaPlaybackService`（入口组件 R8 自动保留）。现有 release 包即 full mode 产物，真机已验证。
- **AAPT2 optimize**：`enableResourceOptimizations` 与资源名混淆/路径缩短在 release + `minifyEnabled` 下默认开启；本包 `res/` + `resources.arsc` 压缩后合计 0.08 MB，没有再压的空间。
- **AndResGuard 不接入**：项目停更（最后版本支持 AGP 7，对 AGP 9 兼容性存疑），且它只处理 `res/arsc`——收益上限就是上面那 0.08 MB，换一个停更插件不成立。
- **主 so 体积档位**：`Qt/Android.cmake` 的 `RHINE_ANDROID_SIZE_OPT`（默认 `oz`）给 RhineCore/RhineMusicDatabase 的 Release 挂 `-Oz`，链接侧 `-Wl,--icf=safe`（safe 而非 all：Qt 大量按虚函数地址比较的分支经不起 all 的合并）。只影响 app 自己的 so，Qt kit 仍是预编译档位。

### 5.5 CI 与本机的一致性

`.github/workflows/desktop.yml` 的 `android` job 只跑 `npm run build:android`，不单独设置任何优化开关。所有档位由 `scripts/build-android.cjs` 一份默认值决定，这是两边一致的基础。

| 项                                         | 本机                            | CI                      | 结论                                        |
| ------------------------------------------ | ------------------------------- | ----------------------- | ------------------------------------------- |
| `RHINE_ANDROID_LTO`（默认 full）           | configure 显式传                | 干净 checkout 用默认值  | 一致，见下方缓存坑                          |
| R8 与 legacy packaging（默认 `1`）         | 默认                            | 默认                    | 一致                                        |
| 烘焙 `LIGHT_HALF`、`NORMAL_RGBA8`、3D 副本 | 脚本硬编码                      | 同一脚本                | 一致                                        |
| ETC2（已停用）                             | 不烘焙                          | 不烘焙                  | 一致                                        |
| `RHINE_ANDROID_NORMAL_RGBA8`               | 显式 `ON`                       | 显式 `ON`               | 一致，与烘焙产物强绑定                      |
| `RHINE_ANDROID_QUAD_FOLD`                  | option 默认 ON，可手动关        | 默认 ON                 | 一致                                        |
| 签名                                       | 有本地发布密钥，出 `-signed` 包 | 密钥不入库，出 debug 包 | 规则一致、结果有意不同                      |
| `RHINE_BUILD_JOBS`                         | 8（默认）                       | 4（runner 资源限制）    | 只影响并行度                                |
| build-tools                                | 取最高版本（37.0.0）            | 固定 36.0.0             | 参数能力一致，`file:` 与 `--ks-type` 都支持 |
| Node / Python                              | 26.13 / 3.13                    | 26.11.1 / 3.12          | 锁文件加纯标准库烘焙，无功能差异            |
| zopfli 后处理                              | 用户手动跑                      | 不跑                    | 可选工具，不影响 CI 产物                    |

CMake 缓存漂移是这次真正修掉的不一致。`Qt/Android.cmake` 用 `set(RHINE_ANDROID_LTO "full" CACHE STRING ...)`，而 CMake 不会用源码里的新默认值覆盖已有缓存。本机 `output/android-build/CMakeCache.txt` 曾停在 `thin`（LTO 默认值改成 full 之前生成的），于是本机增量构建一直用 thin，CI 干净构建用 full。现在 `build-android.cjs` 每次 configure 都显式传 `-DRHINE_ANDROID_LTO=${RHINE_ANDROID_LTO || 'full'}` 和 `-DRHINE_ANDROID_NORMAL_RGBA8=ON`，后者必须与硬编码的 `RHINE_BAKE_NORMAL_RGBA8=1` 同步，否则法线位宽对不上会启动崩溃。`QUAD_FOLD` 刻意不钉死，保留手动 `-DRHINE_ANDROID_QUAD_FOLD=OFF` 的能力。

两点不构成不一致：

- Full LTO 的 `--lto-partitions` 由 `ProcessorCount()` 决定，CI runner 与本机核心数不同，产物不会逐字节相同，但档位与语义一致。可复现构建需要另外固定分区数。
- CI 的 `check-repository.cjs` 步骤带 `if: ${{ false }}`，本机构建链也不调用它，所以两边都不跑。此前误报过「CI 会因此失败」。

自检 `.workbuddy/tmp/perf/ci-parity-check.py`（16 项）盯住「默认值只有一个真相来源」「CI 不单独覆盖」「上传 glob 兼容 `-signed`」，它与 `signing-check.py`（21 项）、`apk-size-check.py`（33 项）一起构成本次改动的静态验证。

## 6. 已知限制

- TLS 用 Node 自带的根证书。Android 没有从 Node 侧访问系统信任库的通道（iOS 走 Security.framework），所以用户自己安装的 CA 不会被采纳；公共 CA 签发的证书正常工作。
- 没有本地音乐与官方客户端交付。与 iOS 一致：`PlatformFeatures` 在这两个平台关闭 `LocalMusic` 与 `OfficialPlayback`，面板只做检索、歌词与面板内播放。
- 切后台画面冻结，声音继续。GPU 提交在后台停止；音频由前台服务持有，通知栏、锁屏与耳机按键控制它的播放与暂停。

## 7. 排障

| 现象                                                                                                                           | 原因                                                                                                                                                                                                                                             |
| ------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `Qt for Android kit not found`                                                                                                 | 没装 Qt 的 Android 组件，或路径不是 `~/Qt/6.12.0/android_arm64_v8a`；用 `RHINE_ANDROID_QT` 指定                                                                                                                                                  |
| `libnode.so not found`                                                                                                         | nodejs-mobile 的包没解出来；删掉 `output/dependencies/node-mobile` 重新构建                                                                                                                                                                      |
| Gradle 报 `Unsupported class file major version`                                                                               | Gradle 跑在了 JDK 22 以上的 JVM 上。用 `npm run build:qt:android` 重跑，它会钉住 JDK 21；或先 `export JAVA_HOME=<JDK 21>` 再直接跑 `ninja`                                                                                                       |
| 首次启动白屏十几秒                                                                                                             | 正在解包资源（约 45 MB）到应用私有目录，只在版本号或提交变化后的第一次发生                                                                                                                                                                       |
| 界面能起但列表空白                                                                                                             | Node 运行时没起来；`adb logcat` 里看 `Android:` 与 node 的 stderr 输出。本仓库不做实机调试                                                                                                                                                       |
| 画面上下颠倒                                                                                                                   | 清单被模板覆盖回 `unspecified`；`scripts/audit-android.py` 会直接报 `screenOrientation is not sensorLandscape`                                                                                                                                   |
| `Qt/android/build.gradle 的前缀不再等于…`                                                                                      | Qt 升级换了 Gradle 模板；跑 `node scripts/android-gradle-sync.cjs` 重新生成，末尾追加的依赖会保留                                                                                                                                                |
| Clarity 后台没有会话                                                                                                           | 清单 `android:name` 被改回 `QtApplication`；`scripts/audit-android.py` 会报 `RhineApplication (Clarity entry point) missing`                                                                                                                     |
| Clarity 回放只有点击、没有画面                                                                                                 | 已知限制：Clarity 只重画 View 树，拍不到 GL 内容，换容器或后端都没用，见 2.3                                                                                                                                                                     |
| Bugly 后台没有崩溃数据                                                                                                         | 只有中国大陆用户同意后才初始化。欧盟地区、其他地区、地区判定超时都没有 Bugly。看 logcat 的 `RhineConsent`，初始化失败会打 `Bugly initialization failed`                                                                                          |
| 崩溃列表里 native 栈只有地址、没有符号                                                                                         | 需按 Bugly 官方《符号表配置》上传带调试信息的 `.so`；AppKey 放 CI secret，不要写进仓库                                                                                                                                                           |
| logcat 里找不到 `RHINE-SIGNAL`                                                                                                 | 预期行为：native 已交给 Bugly，自有诊断链默认不编译（`RHINE_ANDROID_SIGNAL_DIAG=0`）；要抓自有现场把宏改 `1`，且把 `BUGLY_NATIVE_MONITOR` 改 `false`                                                                                             |
| 审计报 `unexpected ABIs`                                                                                                       | Bugly AAR 的 5 个 `libBugly_Native.so` 没被排掉；检查 `Qt/android/build.gradle` 标记行之后的 `jniLibs.excludes` 是否还在                                                                                                                         |
| 首次启动黑屏最多 3 秒                                                                                                          | 未同意、且本机只有私有地址时才会取公网出口地址（`GeoIp.TOTAL_TIMEOUT_MS`）；本机有公网 IPv4 或 IPv6 时直接查表、不等待。已同意后不再请求                                                                                                         |
| 点「退出」后应用直接关闭                                                                                                       | 预期行为：未同意数据传输许可时 `finishAffinity()` 结束进程                                                                                                                                                                                       |
| 国内用户没看到许可弹窗                                                                                                         | IP 判定失败（断网、端点超时或表未命中），按其他地区放行：照常启动界面与 Clarity，不弹窗、不启动 Bugly，下次启动会重新判定                                                                                                                        |
| Android 画面比桌面略软                                                                                                         | 预期行为：默认渲染分辨率 75%，且实际离屏目标还要再乘 0.9（`RenderModePolicy.h::AndroidRenderTargetDiscount`），所以 100 档也不是原生像素。要完全原生清晰度用 `RHINE_ANDROID_RENDER_TUNING=0`；只想抬一档可用设置页 100 或 `RHINE_RENDER_SCALE=100`，此时仍是 0.9 倍                                                                                                      |
| Android 想关掉合成 9→4 折叠做对照                                                                                              | 用 `-DRHINE_ANDROID_QUAD_FOLD=OFF` 重新配置 Android 构建树。这是 CMake 配置期开关，桌面与 iOS 本来就没有这个宏                                                                                                                                   |
| 前台滑动时界面突然消失（无响应后退出）                                                                                         | ANR：`Input dispatching timed out`，系统按 `user request after error` 杀进程。根因是系统无障碍服务激活了 Qt 的可访问树遍历，见 2.7；默认已关闭该桥，`RHINE_ANDROID_ACCESSIBILITY=1` 可恢复                                                       |
| logcat 出现 `No response to onStartJob` / `com.microsoft.clarity.jobs.UploadSessionJob`                                        | 不是 Clarity 崩溃，也不是本应用 native crash。`onStartJob` 跑在主线程，主线程被卡住时它的 8 秒 deadline 到期，系统据此判 ANR 并杀进程。该 job 每约 10 秒调度一次、跨进程存活，冷启动重试时最容易撞上。先按上一行修无障碍桥，再看冷启动是否仍超时 |
| logcat 又出现 `destroyed mutex` 的 SIGABRT                                                                                     | 与前台 ANR 不同的老问题：Vulkan surface 换面竞态。`scripts/qt-android-patches.cjs` 的补丁还在，但 kit 没重编过；重跑 `npm run build:qt:android` 再重建 APK 才会生效                                                                              |
| 启动到主界面立刻闪退，`crash` 缓冲区是 `SIGABRT`，`QtThread`，`Abort message: archive-baked-normal.bin is ... expected 262144` | 宏挂错目标：`RHINE_NORMAL_RGBA8` 只加到 `RhineCore`，而 `RhiScene.cpp` 被 `RHINE_CORE_SOURCES` 的 `FILTER EXCLUDE` 排除，只编进 `RhineMusicDatabase`。现已改为按文件字节数选格式，不再 `qFatal`，并把宏同时挂到应用目标，见 T2                   |
| 启动后 3D 画面颜色明显偏亮或偏暗，logcat 有「法线图集位宽与着色器宏不一致」                                                    | 烘焙的 `RHINE_BAKE_NORMAL_RGBA8` 与 CMake 的 `RHINE_ANDROID_NORMAL_RGBA8` 不同步：两者必须同为开或同为关，改一个就要重跑 `npm run build:android`                                                                                                 |
| 进详情后 HUD 停在上一页，新增卡片空白，点一下才刷新                                                                            | 脏区归因把 alpha 变化漏成空矩形，见 4.5。第七轮已修，若复现先抓 `HUDFLOW` 实时日志                                                                                                                                                               |
| 打开性能面板后帧率下降                                                                                                         | 面板的 `details` 长文本每 500 ms 重排一次，见 4.7。录诊断前先关掉面板                                                                                                                                                                            |
