# Flutter Android §7 插件与许可证来源审计

- 状态：源码/许可证打包阶段完成；执行、构建、测试、设备、3D 第三方许可证/权限与发布审计全部 PENDING。锁解析属历史缺口：构建基线 `4d43410` 已真实 `flutter pub get`（exit 0）提交 111 包 lock，`0a1f554` 有 debug APK 编译基线但缺 NodeHost；这些均不改变本行其余 PENDING 判定。
- 工作树：`/home/aibeto/code/Rhine-Music-Database/.agents/worktrees/flutter-license-delivery`，分支 `flutter-license-delivery`，固定基底 `cee8dab91ecf9dec8cdd5cd30673a863e2292165`。
- 日期：2026-11-08（Asia/Shanghai）。
- 范围：`lib/legal/**`、`assets/legal/**`、`test/legal/**`、本报告、`pubspec.yaml` 的 `assets/legal/` 单行注册。未修改 app/settings、gateway、feature、native、lock、M6 模板。

> **历史快照与当前覆写（2026-11-09 追加；不改写下文原审计证据）**
>
> 本报告固定于基底 `cee8dab91ecf9dec8cdd5cd30673a863e2292165`（工作树 `flutter-license-delivery`），记录该时点的静态审计。最终代码树 `ab89fa7` 已在其后变化：`5dd9b6e` 将候选 A `FlutterSceneVulkanEntry(rejectIncompleteFixture: true)` 接入生产组合根（`lib/app/app_production.dart:108` → `lib/app/app_scene.dart:21-25`）；`pubspec.yaml` 现声明 `flutter_scene: 0.24.3`（line 100）、`flutter_gpu: sdk: flutter`（line 101-102）、`vector_math: 2.4.0`（line 103），`assets/legal/` 注册在 line 135（行号按 `3c05e77`，与 `1a9132f` 相同；`ab89fa7` 时点各为 99 / 100-101 / 102 / 134）。
>
> 因此下文 §3「八个声明插件」、§4「八个包一个都没有」、§7「没有声明 3D 渲染器依赖 / 没有引入任何 3D 包」均只对 `cee8dab` 时点成立，**不适用于当前 HEAD**；当前口径以 `docs/scene/M0.5-3d-gate.md` §0 与 `assets/legal/STATUS-3d-engine.txt` 为准。§4/§7 行号为当时快照、现已漂移，本报告不追改历史证据，也不把历史结论当作当前事实。3D 第三方许可证/权限审计（候选包、传递依赖、NOTICES 实际生成、发布审计）未完成，本文任何“未选型”表述都不得反推为“无 3D 依赖”。
>
> 依赖与构建口径（2026-11-09 续作核对）：`ab89fa7` 的 `pubspec.lock` 仅 27 包、11 个声明依赖 0 条、`vector_math` 为 transitive；构建基线 `4d43410` 已真实 `flutter pub get`（exit 0，Flutter 3.47.8 / Dart 3.13.7）提交 111 包 lock，12 项全部 `direct main`，sdks `dart >=3.13.7` / `flutter >=3.47.0`。`0a1f554` 真实产出 debug APK（exit 0，132,124,985 B，sha256 `a95f8a31…5536e79`，compileSdk/targetSdk 36）但**缺 NodeHost**（zip 内无 `lib/arm64-v8a/libnode.so`、无 `assets/node`，`cmakeConfigured=false`），只是 Dart/APK 编译基线。lock 解析与编译成功都不构成 §7 许可证审计/发布审计通过。

## 1. §7 要求与当前差距

计划 `docs/superpowers/plans/2026-11-08-flutter-android-rewrite.md:870-879` 要求：

- `:876`：插件审计表必须包含用途/许可证/维护状态/原生代码/可替换性。
- `:878`：第三方许可证（nodejs-mobile、上游协议模块、3D 引擎）随包或关于页展示。

计划决策 `:109` 还要求只使用活跃维护、许可证兼容、无遥测的插件；`:438` 要求每个插件登记用途、许可证、最后更新、原生代码和可替换性。本报告分别给出这些字段；无法证实的位置明确标为 PENDING，不填猜测值。

现状（固定基底 `cee8dab`）：

- `lib/` 与 `test/` 中没有任何 `LicenseRegistry`、`showLicensePage`、LicensePage 或“关于”入口调用。
- `app/rhine_app.dart` 只有 `MaterialApp(home: AppShell(...))`，没有路由或许可证入口。
- 旧 `docs/superpowers/reports/2026-11-08-m6-plugin-license-audit.md` 仍是“模板，未执行”，本阶段不修改它。

## 2. 本阶段交付

`lib/legal/rhine_licenses.dart` 提供并冻结以下窄 API：

```dart
typedef RhineLicenseTextLoader = Future<String> Function(String assetPath);

const String rhineApplicationName = 'Rhine Music Database';
const String rhineApplicationLegalese = 'Copyright (c) 2026 LBEILC';

class RhineLicenseDocument {
  const RhineLicenseDocument({required this.packageName, required this.assetPath});
  final String packageName;
  final String assetPath;
}

const List<RhineLicenseDocument> rhineLicenseDocuments;

void registerRhineLicenses({RhineLicenseTextLoader loadText = loadRhineLicenseAsset});
Future<String> loadRhineLicenseAsset(String assetPath);

class RhineLicensePage extends StatefulWidget {
  const RhineLicensePage({super.key, this.loadText});
  final RhineLicenseTextLoader? loadText;
}

@visibleForTesting
void resetRhineLicenseRegistrationForTest();
```

注册通过 Flutter 原生 `LicenseRegistry.addLicense` 完成；`LicensePage` 自带滚动、包分组和系统返回行为，但没有内置搜索框。`RhineLicensePage` 在 `initState` 中再次调用幂等注册，因此 app 可以只在启动时调用 `registerRhineLicenses()`，也可以只从“关于”页跳到 `const RhineLicensePage()`；两者单独成立。注册只保留进程内第一次调用传入的 loader，后续调用（包括页面的 `loadText`）不会替换它。

app 接入（由 app-lease owner ddd52621 在其 scope 执行，本工作树不改）：

```dart
// main(): WidgetsFlutterBinding.ensureInitialized() 之后
registerRhineLicenses();

// 现有关于/设置入口：
Navigator.of(context).push(
  MaterialPageRoute<void>(builder: (_) => const RhineLicensePage()),
);
```

`test/legal/rhine_licenses_test.dart` 已编写：声明文档唯一且完整（长度 10）、每个声明资产可加载为非空文本、注册幂等、缺失资产错误条目、`RhineLicensePage` 包装 Material `LicensePage`。未运行。

`pubspec.yaml` 仅增加一行 `- assets/legal/`（历史基线 line 120；当前 HEAD 行号已漂移，见顶部覆写），没有改依赖、版本、lock 或其它配置。

## 3. 八个声明插件（历史范围：截至 `cee8dab`；当前 HEAD 另声明 `flutter_cache_manager 3.5.0`、`flutter_scene 0.24.3`、`flutter_gpu: sdk: flutter`）

下表的“声明版本”是 `pubspec.yaml` 的约束/版本，不是 `pubspec.lock` 已解析版本；后者见 §4。包归档取证自 `/tmp/deps-audit/`（pub.dev 归档副本）；`shared_preferences 2.5.6` 取自 `~/.pub-cache/hosted/pub.dev/shared_preferences-2.5.6`。原生代码计数来自包归档的 `android/`、`darwin/`、`ios/`、`macos/` 文件数（不含 example）。维护状态只用 pub.dev 最新发布日期作代理，未审计仓库提交活跃度。

| 插件 | 声明版本 | 用途 | 许可证 | 原生代码 | 可替换性 | 最新发布（维护代理） |
|---|---|---|---|---|---|---|
| qr_flutter | 4.1.0 | 登录二维码渲染 | BSD-3-Clause，Copyright (c) 2020 Luke Freeman | 无原生目录，纯 Dart | 低耦合；仅 `lib/features/accounts/presentation/widgets/login_panel.dart:10` 使用，可换 `qr` + CustomPainter | 4.1.0 / 2023-05-14（长期无新版本） |
| just_audio | 0.10.6 | 音频播放（尚未接线） | MIT，Copyright (c) 2019-2020 Ryan Heise and project contributors | Android 14 文件，darwin 29 文件 | 未被 `lib/` 导入；`lib/app/app_adapters.dart:32-37` 明确为占位，可移除或替换 | 0.10.6 / 2026-06-29 |
| audio_service | 0.18.19 | 后台音频/媒体通知（尚未接线） | MIT，Copyright (c) 2018-2021 Ryan Heise and project contributors | Android 64 文件，darwin 9 文件 | 未被 `lib/` 导入；占位同上，可移除或替换 | 0.18.19 / 2026-06-29 |
| audio_session | 0.2.4 | 音频会话/焦点（尚未接线） | MIT，Copyright (c) 2020 Ryan Heise and project contributors | Android 16 文件，iOS 11 文件，macOS 9 文件 | 未被 `lib/` 导入；占位同上，可移除或替换 | 0.2.4 / 2026-06-29 |
| flutter_secure_storage | 11.2.0 | Android Keystore/Apple Keychain 加密凭据 | BSD-3-Clause，Copyright 2017 German Saprykin | Android 50 文件；Apple/Linux/Web 由 federated 子包提供 | 已隔离在 `lib/platform/storage/secure_vault.dart:12` 的 `SecureVault` 声明后（插件 import 在 `:7`），可替换实现 | 11.2.0 / 2026-09-16 |
| shared_preferences | `>=2.5.6 <2.5.7` | 轻量键值/偏好 | BSD-3-Clause，Copyright 2013 The Flutter Authors | 根包无原生目录；平台能力在 `shared_preferences_android` 等子包 | 已隔离在 `lib/platform/shared_preferences_key_value_store.dart:18` 的 `PreferencesBackend` 声明后（插件 import 在 `:7`） | 2.5.6 / 2026-10-05 |
| path_provider | 2.1.6 | 应用 support/cache 目录 | BSD-3-Clause，Copyright 2013 The Flutter Authors | 根包无原生目录；平台能力在 federated 子包 | 已隔离在 `lib/platform/storage/platform_cache_paths.dart:17` 的 `PlatformCachePaths` 声明后（插件 import 在 `:9`） | 2.1.6 / 2026-06-15 |
| cached_network_image | 3.4.1 | 网络图片缓存（未使用） | MIT，Copyright (c) 2018 Rene Floor | 无原生目录，纯 Dart | 未被 `lib/` 导入；可直接移除或替换 | 3.4.1 / 2024-08-13；最新 4.0.6 / 2026-10-29 |

### 3.1 逐项证据与限制

- **qr_flutter 4.1.0**：pubspec 依赖 `qr ^3.0.1`，SDK `>=2.19.6 <4.0.0`、Flutter `>=3.7.0`；包内无 `android/`/`ios/` 原生目录。归档内未发现 analytics/telemetry SDK；纯 Dart 绘制。它是八个声明插件中发布最久未更新者（2023-05-14），维护活跃度须在替换评估时复核。
- **just_audio 0.10.6**：pubspec 依赖 `just_audio_platform_interface ^4.6.0`、`just_audio_web ^0.4.15`、`audio_session >=0.1.24 <0.3.0`、rxdart、path、path_provider、async、uuid、crypto、meta、synchronized；Android manifest 为空，未声明权限。当前没有 `package:just_audio` 导入，只有 pubspec 占位。播放器一旦接入会按 URL 访问网络，因此不能据此包得出“无网络请求”结论。
- **audio_service 0.18.19**：Android 侧包含 `AudioService`、`MediaButtonReceiver` 等原生 service/receiver 代码；接入时 app manifest 需要 `FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_MEDIA_PLAYBACK`、`WAKE_LOCK` 等声明（见包 example manifest）。本阶段没有改 app manifest，也没有把该插件接入播放链路。
- **audio_session 0.2.4**：Android/iOS/macOS 原生音频会话配置；当前无 `package:audio_session` 导入。其许可证为 MIT，未发现独立遥测 SDK。
- **flutter_secure_storage 11.2.0**：Android 50 个原生文件；依赖 federated `flutter_secure_storage_darwin ^0.4.0`、`flutter_secure_storage_linux >=3.0.1 <5.0.0`、`flutter_secure_storage_web ^2.1.1`、`flutter_secure_storage_platform_interface ^2.1.0`。生产实现通过 `FlutterSecureVault` 的 `AndroidOptions(storageNamespace: 'rhine_credentials_v1', resetOnError: false)` 隔离；许可证 BSD-3-Clause。该插件是本地加密存储，不是遥测 SDK。
- **shared_preferences 2.5.6**：根包是 federated 接口，平台实现位于 `shared_preferences_android`、`_foundation`、`_linux`、`_web`、`_windows`；本机 pub-cache 中存在候选 `shared_preferences_android-2.5.4`、`foundation-2.5.7/2.6.1`、`linux-2.4.1`、`platform_interface-2.4.2`、`web-2.4.3`、`windows-2.4.1`，但都未写入 `pubspec.lock`。因此“平台子包已锁定”不成立。
- **path_provider 2.1.6**：根包 federated，依赖 `path_provider_android ^2.2.5`、`_foundation ^2.3.2`、`_linux ^2.2.0`、`_windows ^2.2.0`；无根原生目录。应用只用 `getApplicationSupportDirectory` 与 `getApplicationCacheDirectory`，通过 `PlatformCachePaths` 注入。
- **cached_network_image 3.4.1**：纯 Dart，依赖 `flutter_cache_manager ^3.4.1` 等；当前无导入。pub.dev 最新为 4.0.6（2026-10-29，要求 Dart `^3.12.0`、Flutter `>=3.44.0`），声明版本 3.4.1 发布于 2024-08-13；没有为升级到 4.x 做解析或兼容性验证。

### 3.2 遥测边界

以上结论只来自包归档的静态文件/依赖检查，不是运行时网络审计，也不是全量发布审计。legacy Android 包仍引用 Microsoft Clarity 3.10.0 与 Bugly 4.1.9.7（见 `NOTICE:115-123` 等）；Lead 2026-11-08 报告称对当前 `delivery/android` 的静态 grep 未命中 Clarity/Bugly/Firebase/Sentry，但该目录不在本工作树/当前 checkout，本 scope 无法独立复核，故只作为 Lead 报告的线索，不作为本报告的可复现证据。它不能替代运行时/发布遥测审计，因此本报告不宣称“全量无遥测”。V-21 扫描仍为 PENDING；Flutter 运行时是否建立网络连接、各插件在真实设备上的行为均未执行验证。

## 4. 约束与实际 lock 的区别

- `pubspec.yaml` 声明八个插件，但 `pubspec.lock` 里这八个包一个都没有；lock 目前只包含 Flutter SDK、`cupertino_icons 1.0.9`、`flutter_lints 6.0.0` 及其传递依赖。（历史基线结论。`ab89fa7` 的 lock 仅 27 包：11 个声明依赖 0 条（上述八项之外还有 `flutter_cache_manager 3.5.0`、`flutter_scene 0.24.3`、`flutter_gpu: sdk: flutter`），`vector_math 2.4.0` 为 `dependency: transitive`。构建基线 `0a1f554`（`1a9132f`/`3c05e77` 仅追加文档/注释提交）的 lock 来自 `4d43410` 的真实 `pub get`，共 111 包，上述 11 项与 `vector_math` 全部 `direct main`；lock 解析只解决依赖锁定，不构成 §7 许可证/发布审计通过。）
- 本阶段没有运行 `flutter pub get`，没有解析 lock，没有安装包，也没有启动任何 package 代码。因此不能声称八个插件在同一 SDK 约束下可共同解析、可构建或可运行。
- `pubspec.yaml` 注释给出的目标工具链是 Dart 3.13.7 / Flutter 3.47.8（静态注释，不是执行结果）；八个包的实际最新 SDK 约束分别见上表。
- `shared_preferences` 的平台子包未锁定是明确缺口：pub-cache 里存在多个候选版本，但“存在”不等于“已选”；发布前必须重新解析并审查实际平台实现。
- `cached_network_image` 保持 3.4.1 是声明选择，不代表 4.0.6 不可用；升级所需的 Flutter 3.44+ 与新增传递依赖未审查。

## 5. 上游协议模块与运行时许可证

以下文本均已按工作树字节复制到 `assets/legal/`；sha256 在 §6。复制不修改文字，不删除版权行。仓库 `.gitattributes` 为 `* text=auto eol=lf`；QQ LICENSE 与 ATTRIBUTION 的上游源文件使用 CRLF，Git 提交/检出会把这两份文本行尾规范为 LF，字符与版权行不变，§6 同时记录工作树与 Git blob 的差异。

| 组件 | 版本/固定点 | 许可证与版权 | 包内事实 | 打包文件 |
|---|---|---|---|---|
| Node.js for Mobile Apps | 18.20.4；`vendor/nodejs-mobile/android-source.json` 的 source zip sha256 `bd7321eaa1a7602fbe0bb87302df2d79d87835cf4363fbdd17c350dbb485c2af`；libnode.so sha256 `7c907316beb6e78e34495926c9ac1befe079369b14650d508ea812929258250c` | Node.js 完整许可证，Copyright Node.js contributors. All rights reserved.，含 Joyent 段落 | `licenses/nodejs-mobile/LICENSE` 2183 行 / 116078 B；`NOTICE:113` 指向不存在的 `MusicBridge/NODE-LICENSE` | `LICENSE-nodejs-mobile.txt` |
| YesPlayMusic auth.js/user.js | 提交 `df075cca247eab7bf8686155cb8cc9a1f4c7e271`；来源哈希见 `MusicBridge/upstream/source.json` | MIT，Copyright (c) 2020-2023 qier222 | `MusicBridge/upstream/LICENSE` 1069 B；仅适配 import/export 与原生传输 | `LICENSE-yes-play-music.txt` |
| @neteasecloudmusicapienhanced/api | 4.41.1；npm tarball `https://registry.npmjs.org/@neteasecloudmusicapienhanced/api/-/api-4.41.1.tgz`；`MusicBridge/package-lock.json` 记录 integrity `sha512-0QDKtLrSLfz4iP2M57nQTqRQuJkzJV2AUOjHSCSBgqOFQEoGkw4zSue8bbfkzz/lFRLvnIr9SjsrPj95BThxUQ==` | MIT，Copyright (c) 2013-2022 Binaryify | 从精确 tarball 取出的 `package/LICENSE` 21 行 / 1081 B | `LICENSE-netease-cloud-music-api-enhanced.txt` |
| @yakult-green-tea/qq-music-api | 3.3.1；npm tarball `https://registry.npmjs.org/@yakult-green-tea/qq-music-api/-/qq-music-api-3.3.1.tgz`；`MusicBridge/package-lock.json` 记录 integrity `sha512-RoY8H3jL47RvkUoYjDbIvciuoSizVe6Kr70DFnu+uQ6qXFMQmDmEFvVGZ2R4SvKbnFeNth7XSNVtCtMISR8f9w==` | MIT，原文版权行为 `Copyright (c) 2019 `（上游留空，未补写） | `package/LICENSE` 21 行 / 1078 B；`package/ATTRIBUTION.md` 说明是 Rain120/qq-music-api 的下游 fork、npm 分发为 yakult-green-tea、列出 chthollyphile 与 lantudou 的贡献 | `LICENSE-qq-music-api.txt` + `ATTRIBUTION-qq-music-api.md` |
| KuGouMusicApi | 1.6.2；commit `ba3645f2c89e6b9d4fec82ff783c15287e4c5f43`；tarball `https://codeload.github.com/MakcRe/KuGouMusicApi/tar.gz/ba3645f2c89e6b9d4fec82ff783c15287e4c5f43` | MIT，Copyright (c) 2023 MakcRe | 根 `LICENSE` 14 行 / 1063 B | `LICENSE-kugou-music-api.txt` |
| LyricsKit | rev `bb255842eb8fe48880e15c23c0a7704599dd3504`（`MusicBridge/lyrics-source.json`）；适配文件列表同文件 | MPL-2.0 全文 | `MusicBridge/LyricsKit-LICENSE` 373 行 / 16725 B | `LICENSE-lyrics-kit.txt` |

补充：`MusicBridge/upstream/source.json` 记录 YesPlayMusic 的 repo/commit 与 `auth.js`、`user.js`、`LICENSE` 的哈希；`MusicBridge/lyrics-source.json` 记录 LyricsKit 的 rev 与 adapted Files。二者是来源证据，不是许可证替代品。

## 6. 打包许可证文件校验值

以下为当前工作树的精确字节数/sha256；在当前工作树内，源文件与副本逐字节一致。仓库文本行尾规范为 LF：QQ LICENSE 与 ATTRIBUTION 的源文件为 CRLF。Git 提交后的 LF blob 为 1057 B（Git blob id `8b23445f4a55ae5f9e38055dec94b27ef2b14150`，内容 sha256 `feb87a2e0c305de3464cc44077da5393c52d8ca6362d37427157d04ec6f4510d`）与 1025 B（Git blob id `17ffa6c1833090755140d9b87e645f6d9decf913`，内容 sha256 `a6ca466071633cf0d640d23c9acecad7947a6de960bae2bb5d8f453a9f9482e6`）；检出后文案不变，仅行尾不同。MiSans PDF 为二进制，Git 不做行尾转换，打包副本的 Git blob id 与源文件同为 `1fe2a6fb53f35da55fe3bf93b14ce2f37bbc2c53`。`git diff --check cee8dab..86faeae` 还会报告 `LICENSE-noto-sans-symbols-2.txt:21` 与 `LICENSE-qq-music-api.txt:3` 的 trailing whitespace；两处均为上游原文，按字节保真保留，未 trim。

> 历史快照说明：本表数值对应 `cee8dab` / `86faeae` 时点的 `flutter-license-delivery` 工作树。2026-11-09 F-DOC 小修更新了 `assets/legal/STATUS-3d-engine.txt` 文本（增补生产接线与未审计口径），该文件当前的字节数/sha256 已不同；其余列出的许可证文件未改。

| 文件（历史工作树） | 字节 | sha256 |
|---|---:|---|
| LICENSE-rhine-music-database.txt | 1063 | `b42f104f4b3687773c76efbf990c1ab7b306a8c59035958c0b886dfbbcf2cd91` |
| LICENSE-nodejs-mobile.txt | 116078 | `66233b87054d6bca9b0c2f23b027bb2caf1ebd961a6f981616d098dade33af34` |
| LICENSE-yes-play-music.txt | 1069 | `c33378c6fd12e6d040cedd06dc0d1bedfca74fd66bc46cc2cf10cc10e0906be6` |
| LICENSE-netease-cloud-music-api-enhanced.txt | 1081 | `e463bb821c363e6182f16ec1bf24405af3315b4adc72fc1402232fa98b9a0b12` |
| LICENSE-qq-music-api.txt | 1078 | `1562a639d7aeab4f9ab3a262e0c96c593b29a99b55031fd1ec8394ee6dd77727` |
| ATTRIBUTION-qq-music-api.md | 1044 | `52842497259067daf358bb77283edbb359933fb805b0b5279cfa1c0e635725de` |
| LICENSE-kugou-music-api.txt | 1063 | `1002dfdd55aac5e31b39e840c6db2f9f7c25924d1e61a11bbb33343d5d6d324f` |
| LICENSE-lyrics-kit.txt | 16725 | `1f256ecad192880510e84ad60474eab7589218784b9a50bc7ceee34c2b91f1d5` |
| LICENSE-noto-sans-symbols-2.txt | 4383 | `b118dd41337806a5d4797052c77caf3bd096aed783e5eb21b4d11154351e1ac0` |
| STATUS-3d-engine.txt | 905 | `4ef9d73a41d1f317a9b6c9c404486b855ffcdcf1922d89ad1653f18ac2c8b8ac` |
| LICENSE-misans.pdf | 79535 | `4a93a27cd2bd81b3b5ecfd0a853144a876fa26938a93a68443c67d74172fcb86` |

## 7. 3D 引擎（历史快照：截至 `cee8dab`；当前 HEAD 覆写见本节末与顶部）

- `pubspec.yaml:116-118` 明确写着：没有声明 3D 渲染器依赖，`flutter_scene` 与 `just_graphics_engine/glint_engine/flutter3d` 的 A/B 未在设备上测试，且没有引擎被选中。（`cee8dab` 时点行号；当前 HEAD 的 `pubspec.yaml` 已不同，见顶部覆写。）
- 因此本阶段（仅 `cee8dab`）没有引入任何 3D 包，也没有可打包的 3D 引擎许可证；当前 HEAD 已声明并生产接线候选 A，见顶部覆写。`Assets/android-3d/*.glb` 是随应用打包的场景资产，不是引擎；其存在不能推出引擎已选型。
- `assets/legal/STATUS-3d-engine.txt` 明确显示“未选型 / 待审（PENDING）”，并写明不得把候选许可证（包括 `licenses/Three.js-LICENSE`）当作本应用 3D 引擎许可证。
- 3D A/B、Vulkan、16KB 页大小与设备渲染验证全部 PENDING。§7 的 3D 引擎许可证要求没有在本阶段闭环。
- **覆写（代码树内容同 `ab89fa7`；行号按 `3c05e77`，与 `1a9132f` 相同）**：`pubspec.yaml:100-103` 已声明 `flutter_scene 0.24.3`、`flutter_gpu: sdk: flutter`、`vector_math 2.4.0`；`lib/app/app_scene.dart:21-25` 与 `lib/app/app_production.dart:108` 已把 `FlutterSceneVulkanEntry(rejectIncompleteFixture: true)` 接为生产组合根的唯一 3D entry，生产根无条件 import 候选包进入全 app 编译图。这仍是候选接线：不是 A/B 选定，不是 Vulkan release/视觉/性能/设备验收通过。3D 第三方许可证/权限审计（候选包、传递依赖、NOTICES 实际生成、发布审计）未完成，**不得写“已通过”**；`assets/legal/STATUS-3d-engine.txt` 已同步为“未选型/待审 + 未审计”。

## 8. 字体、旧桌面组件与其他边界

- **Noto Sans Symbols 2**：OFL 文本已打包为 `LICENSE-noto-sans-symbols-2.txt`；对应字体在 `Assets/fonts/NotoSansSymbols2-Regular.ttf`。
- **RhineMiSans**：源文件 `licenses/MiSans-license.pdf`（79535 B）已按原始字节复制为 `assets/legal/LICENSE-misans.pdf`，`cmp` 逐字节一致，sha256 `4a93a27cd2bd81b3b5ecfd0a853144a876fa26938a93a68443c67d74172fcb86`（§6）；`assets/legal/` 目录注册只证明该 PDF 随包分发，**不证明应用内可达**。Flutter `LicensePage` 不能渲染 PDF，因此本阶段没有把它注册为文本 `LicenseEntry`、没有转写或伪造文本，也没有添加 PDF 插件或打开入口；按计划允许原始 PDF 随包分发、应用内不展示。运行时包内存在性、权利与发布审计仍为 PENDING。
- **Flutter 引擎**：Flutter 的 `services/binding.dart:191` 自动注册 `NOTICES` 收集器，依赖包的 LICENSE 由 Flutter 工具生成的 `NOTICES` 提供；本阶段没有手工复制 Flutter 引擎许可证，也没有用 Three.js 文本冒充它。
- **旧桌面/Android 组件**：Qt、FFmpeg、Microsoft Clarity、Bugly 等属于旧包或桌面构建，不是当前 Flutter 包的依赖；它们的文本仍在仓库 `licenses/` 与 `NOTICE` 中。不能据此宣称新 Flutter 包已覆盖 Qt/FFmpeg 许可证，也不能宣称全量无遥测。
- **NOTICE 缺陷**：`NOTICE:113` 声称 Node 许可证在 `MusicBridge/NODE-LICENSE`，该路径不存在；实际完整文本是 `licenses/nodejs-mobile/LICENSE`，本阶段已按实际路径打包。该 NOTICE 修正不属于本 scope，留给文档/法务 owner。

## 9. 验证状态

已做（只读静态检查）：

- 在当前工作树内逐字节复制并比对源文件 sha256（§6；Git 行尾规范化说明同节）。
- 复制 MiSans 原始 PDF 并用 `cmp`/sha256 验证字节一致（§6）；未转写、未执行、未渲染 PDF。
- 读取包归档的 pubspec、LICENSE、原生目录、Android manifest 与 example 接入要求。
- 读取 pub.dev metadata 的版本、发布日期、SDK 约束与 `archive_sha256`。
- 静态检查直接导入：qr_flutter、flutter_secure_storage、shared_preferences、path_provider 有实际导入；just_audio、audio_service、audio_session、cached_network_image 无导入。
- 静态确认固定基底没有 LicenseRegistry/关于页调用。

未做（按任务禁令保持 PENDING）：

- 未运行 Flutter/Dart/pub/build/test/analyze/Gradle/adb，未启动应用或设备。
- 未执行测试文件；测试仅编写。
- 本阶段（固定基底 `cee8dab` 时点）未解析/生成 `pubspec.lock`，未安装任何包，未运行 package 代码；当前 HEAD 的 lock 状态见 §4。
- 未做 3D A/B、Vulkan、16KB 页大小、锁文件、运行时遥测与发布审计。
- 未在设备上验证 LicensePage 的滚动/返回行为；其源码（`about.dart:609` 起）没有内置搜索框，因此不能声称有搜索。

## 10. 结论

本阶段把 §7 已能证实的许可证文本与 MiSans 原始 PDF 真实打包，并提供了不侵入 app 的窄注册 API 与可复用页面。八个声明插件的用途/许可证/原生代码/可替换性/维护代理已逐项记录；但八个包在 `cee8dab` 时点尚未被 lock 解析（当前 HEAD 的 111 包 lock 已全部解析，见 §4），shared_preferences 平台子包当时未锁，MiSans 原始 PDF 已随包但 LicensePage 不渲染、应用内无入口（按计划仅随包分发；运行时存在性/权利/发布审计仍 PENDING），3D 引擎未选型（当前 HEAD 已生产接线候选 A，仍不等于选型；3D 第三方许可证/权限审计未完成），旧包遥测声明不能被新包继承。因此本报告只声明“源码与许可证打包阶段完成”，不声明构建、测试、发布或全量无遥测通过。

## 11. 引用

- `docs/superpowers/plans/2026-11-08-flutter-android-rewrite.md:109`、`:438`、`:870-879`
- `.agents/final-assembly-control.md` R1537（2026-11-08 17:48）§7 补充
- `.agents/final-reports/restart-app-lease.md` Reply（app-lease owner 的接入边界）
- `docs/superpowers/reports/2026-11-08-m6-plugin-license-audit.md`（模板，未修改）
- `pubspec.yaml`、`pubspec.lock`、`NOTICE`、`licenses/`、`MusicBridge/`、`vendor/nodejs-mobile/android-source.json`
- `lib/legal/rhine_licenses.dart`、`assets/legal/`、`test/legal/rhine_licenses_test.dart`
