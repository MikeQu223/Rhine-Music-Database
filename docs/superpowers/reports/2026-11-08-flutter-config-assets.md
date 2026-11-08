# Flutter 依赖与资源配置审计（M0 · config-assets）

- 日期：2026-11-08
- 当前维护工作树：`/home/aibeto/code/Rhine-Music-Database/.agents/worktrees/flutter-final-assembly/.agents/worktrees/flutter-final-config`（隔离树，基线 `0750491`）
- 历史工作树：`.agents/worktrees/flutter-config-assets`（分支 `flutter-config-assets`）；stage1–stage6 的提交均产生于该树，记录保留在 §8
- 基线提交：`89493eb`（build: 初始化 Flutter 项目结构并配置 Android 平台）
- stage1 提交：`aaab398`（build: 注册 Rhine 字体与 Android 3D 场景资源）
- stage2 提交：`3ab2189`（build: 登记播放与存储依赖占位并补齐资源审计）
- 后续文档修订：`3ab2189..HEAD` 区间内的若干纯 docs 提交（`git log --oneline 3ab2189..HEAD` 可查；以当前树 HEAD 内容为准）
- stage7（本树）：6 个 `any` 占位改为精确已检视版本、注册 `Resources/boot-lettering-art.json`，并按本树 manifest/Gradle 现状订正 §4.4 的 R1/R2/R3/R4/R6/R8/R9/R10 与 §1、§7（§4.5 为版本证据表）
- stage8（本树）：按本树 `pubspec.yaml` 实际行号修正文档内四处引用，并补 `shared_preferences` 归档与平台包证据（§4.5）；`pubspec.yaml` 取值未改
- 工具链（仅用于约束数值比对，非解析结果）：Dart `3.13.7` / Flutter `3.47.8`
- 审查方式：**纯静态**。未运行 `flutter` / `dart` / `pub` / `build` / `test` / `analyze` / `gradle` / `adb` / 真机；本阶段同样未运行。

计划依据（行号均指 `docs/superpowers/plans/2026-11-08-flutter-android-rewrite.md`）：

- §3.3 播放：`:319`（just_audio + audio_service + audio_session）。
- §3.4 持久化：`:331`（shared_preferences / flutter_secure_storage / 缓存）。
- §3.8 技术选型表：`:416-429`（`:424` cached_network_image、`:425` 音频栈、`:426` 存储栈、`:428` 3D 行、`:429` 插件策略行）。3D 引擎首选/备选见 `:357-358`，选定插件清单见 `:436`（`flutter_scene` 只是首选，从未选定）。
- §3.6 3D 硬要求：`:349-351`（四个固定资产，不重建模、不换相机、禁止 2D 替代）。
- §4/M0：`:546`（四字重 + NotoSansSymbols2）。

## 1. 结论摘要

1. **stage1 已完成**：`pubspec.yaml` 注册 4 个 RhineMiSans 字重（300/400/600/700）、NotoSansSymbols2，以及计划 §3.6 要求的 4 个 `Assets/android-3d/` 固定输入；没有引入任何 2D 替代或预烘资源。
2. **约束已定，lock 仍未解析（stage7）**：7 个插件已写入 `dependencies`，6 个改为精确已检视版本（§4.5），`shared_preferences` 保持 `>=2.5.6 <2.5.7`；QR 集成另加 `qr_flutter: 4.1.0`，当前共 8 个未锁直接依赖。`pubspec.lock` **一字未改**（SHA-256 `624a3733…` 不变），这 8 个直接依赖在 lock 中仍为 0 条。7 个插件的版本证据来自归档元数据 + 归档 sha256 + 归档内 Android 构建文件，不是解析结果；`qr_flutter` 的归档与传递依赖尚未在本报告审计，不声称已检视。
3. **3D 引擎未引入**：M0.5 候选 A/B 尚未实测、无设备、无选定引擎；因此没有加入 `flutter_scene` 或任何其他 3D renderer。另需注意：两个 GLB 依赖 `KHR_materials_transmission` / `KHR_materials_ior`，引擎是否支持该扩展必须进验收条件（§2.2 / §5）。
4. **仍未解阻塞**：lock 重生成（一次获准的 `pub get`）与随后的构建/运行验证未做。版本约束由本提交作者作出决策（证据见 §4.5；仓内没有独立的 owner 批准工件），但“能解析、能构建、能运行”一律未验证，不得据本文档声称兼容通过。
5. **字体内部名差异非阻塞**：四个 OTF 的内部 family 是 `"Rhine MiSans"`（有空格），pubspec 声明为 `RhineMiSans`（无空格）；Flutter 以 pubspec family 为准，M2 token 使用的正是 `RhineMiSans`，资产路径逐一匹配。
6. **全量清点完成**：`Assets/` 共 49 个文件（61,913,310 B / 59.05 MiB），注册其中 9 个（4 个 3D + 5 个字体，合计 35,178,936 B）；另有 `Assets/` 之外的 `Resources/boot-lettering-art.json`（39,328 B，§2.5）已注册，故注册总量为 10 个文件 / 35,218,264 B。`Assets/` 其余 40 个（26,734,374 B）为 Qt 遗留参考/角标/图标主图/字形元数据与 2 个重复 GLB；因 `assets:` 逐文件列举、无目录通配，它们不会被分包进 APK（见 §2.4）。
7. **Android 侧：权限已补，前台服务仍缺（R2/R8/R9，范围外）**：本树 `android/app/src/main/AndroidManifest.xml:4-9` 已声明 `INTERNET`、`ACCESS_NETWORK_STATE`、`POST_NOTIFICATIONS`、`FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_MEDIA_PLAYBACK`、`WAKE_LOCK`，`:15` 设 `android:allowBackup="false"`，`minSdk = 24`（`android/app/build.gradle.kts:159`）。仍缺：`<service com.ryanheise.audioservice.AudioService>`、`MediaButtonReceiver`、明文流量策略（无 `res/xml/`），release 仍用 debug 签名（`:188`）；`POST_NOTIFICATIONS` 的运行时申请未实现。这些归属 audio/Android owner，本次只记录不改（§4.4）。
8. **boot lettering 已注册（stage7）**：`Resources/boot-lettering-art.json` 进入 `flutter.assets`（`pubspec.yaml:127`），asset key 即路径本身；`lib/` 尚无人读取（`grep -rn boot-lettering lib/` 零命中），消费端属 boot/app owner（§2.5）。

> 证据文件位置：本隔离树（分支 `flutter-final-config`）不含计划与 gate 文档。计划位于仓库主 checkout 的
> `docs/superpowers/plans/2026-11-08-flutter-android-rewrite.md`，M0.5 gate 位于
> `.agents/worktrees/flutter-m0-android/.agents/worktrees/flutter-m1-domain/.agents/worktrees/flutter-m2-shell/.agents/worktrees/flutter-m05-scene/docs/scene/M0.5-3d-gate.md`。
> 下文所有行号均已按这两份文件当前内容逐条核对。

## 2. 资源登记（stage1）

### 2.1 字体文件与内部元数据

使用 Python `fontTools` 以只读方式读取 `name` / `OS/2` 表；未修改任何字体文件，未运行 Flutter 字体构建。

| 文件 | 字节 | SHA-256 | 内部 family（nameID 1） | 内部 subfamily | OS/2 usWeightClass | pubspec family / weight |
| --- | ---: | --- | --- | --- | ---: | --- |
| `Assets/fonts/RhineMiSans-light.otf` | 6,796,588 | `465f4050e0430232d87ab546b86077c744d40a0c605a00e9f4809c7ddf1a5390` | Rhine MiSans | light | 300 | RhineMiSans / 300 |
| `Assets/fonts/RhineMiSans-regular.otf` | 6,725,816 | `0fd648712a13af8ede02892f57db2f375bb5681be4172ac6b7edb300302efee7` | Rhine MiSans | regular | 400 | RhineMiSans / 400 |
| `Assets/fonts/RhineMiSans-demibold.otf` | 6,682,092 | `9e6eac121a57a296af45989212a5f98f29969a6dd68fa620db9d3e696d62ec20` | Rhine MiSans | demibold | 600 | RhineMiSans / 600 |
| `Assets/fonts/RhineMiSans-bold.otf` | 6,797,880 | `9f473f5fcf17c0163f4ce4fadfc83c9a7c489763ec24945bdc6879e112bb0c1c` | Rhine MiSans | bold | 700 | RhineMiSans / 700 |
| `Assets/fonts/NotoSansSymbols2-Regular.ttf` | 1,233,128 | `7d5fb73b7ca67a6798101741f5d280a3d016a56a197afcd4199dbb57b4b82a21` | Noto Sans Symbols 2 | Regular | 400 | NotoSansSymbols2 / 400 |

字体格式：四个 OTF 均为 `OTTO`/CFF；`fsSelection = 0x0`、`macStyle = 0x0`；四个字重的 `usWeightClass` 与 pubspec 声明逐项相等。

**内部 family 与计划名称核对**：

- 计划 §3.8 与 M0 要求 family 名为 `RhineMiSans`；文件内部 nameID 1 为 `"Rhine MiSans"`。
- Flutter 的字体 family 键来自 `pubspec.yaml` 的 `family:`，不是 OpenType nameID 1；因此声明 `RhineMiSans` 是运行时可解析的正确键。
- 消费端证据：`.agents/worktrees/flutter-m0-android/.agents/worktrees/flutter-m1-domain/.agents/worktrees/flutter-m2-shell/lib/ui/core/tokens/rhine_typography.dart:14` 为 `static const String family = 'RhineMiSans';`，`:17-21` 的五个资产路径与本登记逐字一致。
- 符号字体内部名为 `"Noto Sans Symbols 2"`；M2 在 `:15` 声明 `symbolFamily = 'NotoSansSymbols2'`，与本 pubspec 的 family 键一致，主字体可解析。M2 的 `:31-34` fallback 还列了 `'Noto Sans Symbols 2'`，但 pubspec 没有注册这个带空格的 family 键，因此该别名不是本 pack bundled 的 family；设备上是否命中取决于系统是否自带同名字体，不能作为验收依据（非阻塞，见 §7 的 N2）；本任务不改 M2 代码。
- **结论**：不重命名二进制、不修改内部 name 表；以 pubspec family 为准。若未来有代码直接写 `fontFamily: 'Rhine MiSans'`，将匹配不到本注册，需改用 `RhineTypeface.family`；当前 M2 代码没有这种用法。

### 2.2 3D / fixture 资源

| 文件 | 字节 | SHA-256 | 用途 |
| --- | ---: | --- | --- |
| `Assets/android-3d/archive-assembly.glb` | 3,343,744 | `d411170676f55a327c286e67e462f98b446667811c725318bab85657eaee06ec` | 计划 §3.6 固定装配体 3D 输入 |
| `Assets/android-3d/archive-cassette.glb` | 3,565,116 | `dda42b9b3b471d11c69820a64084d254a64b27761287ab0e35dd8387ec0a0bed` | 计划 §3.6 固定盒体/磁带 3D 输入 |
| `Assets/android-3d/scene-fixture.json` | 29,193 | `4d19799abc98a59e9be9d0e6e198a280f50e6a70970ec7ccc93e666b788c5699` | 场景 fixture（相机/布局基线） |
| `Assets/android-3d/slots.json` | 5,379 | `e373f54b42579c5015cef8ad98d019c9290b35af8f8d9e133ff32669d3b9a331` | 槽位定义 |

证据与约束：

- 计划 `docs/superpowers/plans/2026-11-08-flutter-android-rewrite.md:349-351`：直接使用上述四个文件，不重新建模、不换相机；禁止预烘 PNG、2D `Transform`、视频或截面贴图替代 3D。
- M0.5 gate `.agents/worktrees/flutter-m0-android/.agents/worktrees/flutter-m1-domain/.agents/worktrees/flutter-m2-shell/.agents/worktrees/flutter-m05-scene/docs/scene/M0.5-3d-gate.md:99` 的 G0.5-P2 明确：`pubspec.yaml` 注册 `Assets/android-3d/**` 属 M0 owner；本次已由 config-assets owner 完成。
- `Assets/android-3d/` 目录当前恰好只有这 4 个文件，无多余预烘图或替代资源。
- glTF 内容（只读解析 GLB JSON chunk）：两文件均 `magic=glTF`、`version=2`、头内声明长度与实际字节相等；`extensionsUsed = ["KHR_materials_transmission", "KHR_materials_ior"]`，无 `extensionsRequired`；assembly 22 mesh / 16 material / 0 image / 0 texture，cassette 17 mesh / 17 material / 0 image / 0 texture，二者均无 animations。透光外壳与折射率是这两个资产的核心视觉：不支持该扩展的引擎会把外壳渲染成不透明，且 0 贴图 + transmission 需要环境/背景才可见。带扩展的材质每文件各 3 个（assembly：`Frosted_Polymer.026` / `Ivory_Edges.026` / `Optical_Edges.026`；cassette 为同名 `.025`），即 3/16 与 3/17 个材质；两文件均 `cameras: 0`，相机只能来自 `scene-fixture.json` 的 `frame.aoProjection` / `frame.view`。该 fixture 只有 `frame.background`（平坦色）与 `frame.aoProjection` 矩阵，**仓库内没有 IBL/环境贴图资产**，因此 transmission 是否可见取决于引擎侧的环境来源。以上三项（扩展支持、环境来源、三组材质可见性）直接进入 §5 的引擎验收条件。

### 2.3 pubspec 注册位置

- 3D 资产：`pubspec.yaml:114-118`（`114` 为 `assets:`，`115-118` 为四个 3D 条目），逐文件列出，未使用目录通配。
- boot lettering：`pubspec.yaml:127`（`- Resources/boot-lettering-art.json`），位于 `Assets/` 之外的仓库路径，key 即路径本身（§2.5）。
- 字体：`pubspec.yaml:132-146`，两个 family（`132` 为 `fonts:`，`146` 为最后一条 `weight: 400`）；RhineMiSans 四个 weight 与文件一一对应，NotoSansSymbols2 单 weight 400。
- 没有添加 `assets:` 目录级通配，避免把未来未审查的文件自动打包。

### 2.4 全量清点：49 个 Assets 文件 + 1 个 Resources 文件 vs 10 个注册

`find Assets -type f` 共 **49** 个文件、**61,913,310 B（59.05 MiB）**；pubspec 注册其中 **9** 个（4 个 3D + 5 个字体，合计 **35,178,936 B**），另有 `Assets/` 之外的 `Resources/boot-lettering-art.json`（**39,328 B**，§2.5）也已注册，故注册总量 **10 个文件 / 35,218,264 B**；`Assets/` 内未注册 **40** 个合计 **26,734,374 B**。下表体积为逐目录 `os.path.getsize` 求和（非 `du` 块占用），只统计 `Assets/`。

| 目录 | 文件数 | 字节数 | 注册情况 | 内容与处置 |
| --- | ---: | ---: | --- | --- |
| `Assets/android-3d/` | 4 | 6,943,432 | **全部注册** | 计划 §3.6 固定 3D 输入 |
| `Assets/fonts/` | 7 | 29,918,849 | 5 个注册 | 4 个 OTF + `NotoSansSymbols2-Regular.ttf` 注册；`misans-glyphs.json`、`music-fonts.version` 未注册 |
| `Assets/animation/` | 1 | 13,084 | 未注册 | `boot-tracks.json`：Qt 启动动画曲线（brandX / highlightKeys 关键帧） |
| `Assets/icons/` | 8 | 227,324 | 未注册 | 图标主图源（`AppIcon.ico` + 7 个 PNG：16/32/64/128/256/512/1024） |
| `Assets/models/` | 2 | 6,908,860 | 未注册 | 与 `Assets/android-3d/` 的两个 GLB **逐字节相同** |
| `Assets/previews/` | 9 | 17,836,292 | 未注册 | Qt 版参考截图（detail / detail_dark / discover / list / lyrics / panel / queue / settings / tabmode_dark） |
| `Assets/quality/` | 18 | 65,469 | 未注册 | 旧 Qt 音质角标（10 个 PNG + 7 个 SVG + `sources.json` 溯源） |

`Resources/` 不在上表统计范围（上表只清点 `Assets/`）：其 3 个文件中只有 `boot-lettering-art.json`（39,328 B）注册；另两个与 `Assets/android-3d/` 同名文件 SHA-256 逐字节相同（`scene-fixture.json` 29,193 B → `4d19799abc98a59e…`，`slots.json` 5,379 B → `e373f54b42579c50…`），运行期读 `Assets/android-3d/` 副本，故不重复注册。

未注册理由与风险控制：

1. **无目录通配**：`pubspec.yaml:114-118` 逐文件列举，故 49-9 = **40 个未注册文件不会进入 APK**。若改写成 `Assets/` 或 `Assets/previews/` 通配，会把 17,836,292 B 参考截图与 6,908,860 B 重复 GLB 一起打进包，这是本次坚持逐文件列举的直接收益。
2. **`Assets/icons/` 是构建期主图**：运行期由 Android 资源打包（`android/app/src/main/AndroidManifest.xml:14` 的 `android:icon="@mipmap/ic_launcher"`；`res/mipmap-*dpi/ic_launcher.png` 为已缩放副本，MD5/SHA 与 `Assets/icons/icon-32.png` 不同），Flutter 侧不需要 `assets:` 声明。
3. **`Assets/models/` 是历史副本**：SHA-256 与 `Assets/android-3d/` 完全一致（`d411170676f55a32…` = assembly 3,343,744 B；`dda42b9b3b471d11…` = cassette 3,565,116 B）。本任务不删资产文件（不属 pubspec 所有权），只保证不注册、不双引用。
4. **`Assets/fonts/` 两个元数据文件**：`misans-glyphs.json` 是逐字 advance/path 的字形表（Qt 自绘文本用），`music-fonts.version` 记录 `full-misans-4.003-v1`；Flutter 走 `TextPainter`/字体引擎，不需要这两份数据。
5. **`Assets/previews/`、`Assets/quality/`**：前者是视觉对照素材，后者被 M2 的设计 token/矢量重绘取代（其 `sources.json` 记录了从网易云 `resources.pack` 提取的 provenance）。二者都不得进入运行时资源。

### 2.5 boot lettering 资源（stage7）

| 项 | 值 |
| --- | --- |
| 文件 | `Resources/boot-lettering-art.json`，39,328 B，权限 `644` |
| SHA-256 | `8566f894c5f5578ad635a9a6eca4bb6cb60a42d6079a8b6c454c17ebe08a1726` |
| asset key | `Resources/boot-lettering-art.json`（Flutter 以相对路径为 key，无前缀改写） |
| 结构（只读解析） | 顶层 10 个场景键：`access` / `identity` / `request` / `processing` / `processingGlitch` / `permission` / `brand` / `welcome` / `company` / `database`；每键含 `text`、`weight`、`units` 与 `letters[{width, path}]`（SVG 字形路径） |
| 打包链路证据 | `scripts/package-resources.cjs:45`（`RHINE_ANDROID_BUILD=1` 白名单）、`licenses/source-manifest.json:322-323`（`src/boot-lettering-art.json` → `Resources/boot-lettering-art.json`）、`docs/ANDROID.md:272`（Android 3D 副本不含此文件，仍与桌面共用） |
| 授权注意 | `NOTICE:5` 的 Novecento 固定字形声明写明“网页字体授权不能被视为桌面应用分发授权”；同理也不能当作 Android 分发授权。分发范围结论属授权 owner，不阻塞注册本身 |
| 消费者 | **无**：`grep -rn boot-lettering lib/` 零命中。启动动画的 Dart 消费端属 boot/app owner；本次注册只影响打包清单 |

## 3. 锁文件清点（只读）

- 文件：`pubspec.lock`
- 大小：6,086 bytes
- SHA-256：`624a37338f3ac3d8ba1b2c4df798b323e6c1fa325579bf4717b84c84bc635b68`
- 解析包数：27（4 direct + 23 transitive）
- 锁内 SDK 约束：`dart: ">=3.13.7 <4.0.0"`，`flutter: ">=3.18.0-18.0.pre.54"`
- 与 `pubspec.yaml` 的现存约束核对：`cupertino_icons ^1.0.8` → 1.0.9（满足）；`flutter_lints ^6.0.0` → 6.0.0（满足）；`environment.sdk ^3.13.7` 与锁内 dart 下界一致。

### 3.1 Direct packages

| package | version | source | sha256 |
| --- | --- | --- | --- |
| `cupertino_icons` | 1.0.9 | hosted | `41e005c33bd814be4d3096aff55b1908d419fde52ca656c8c47719ec745873cd` |
| `flutter` | 0.0.0 | sdk | — |
| `flutter_lints` | 6.0.0 | hosted | `3105dc8492f6183fb076ccf1f351ac3d60564bff92e20bfc4af9cc1651f4e7e1` |
| `flutter_test` | 0.0.0 | sdk | — |

### 3.2 Transitive packages

| package | version | source | sha256 |
| --- | --- | --- | --- |
| `async` | 2.13.1 | hosted | `e2eb0491ba5ddb6177742d2da23904574082139b07c1e33b8503b9f46f3e1a37` |
| `boolean_selector` | 2.1.2 | hosted | `8aab1771e1243a5063b8b0ff68042d67334e3feab9e95b9490f9a6ebf73b42ea` |
| `characters` | 1.4.1 | hosted | `faf38497bda5ead2a8c7615f4f7939df04333478bf32e4173fcb06d428b5716b` |
| `clock` | 1.1.3 | hosted | `e51d50bca3217c9a9fa2b41a30e4a38971133f5f9ec7a3d57bae095007f1d28e` |
| `collection` | 1.19.1 | hosted | `2f5709ae4d3d59dd8f7cd309b4e023046b57d8a6c82130785d2b0e5868084e76` |
| `fake_async` | 1.3.3 | hosted | `5368f224a74523e8d2e7399ea1638b37aecfca824a3cc4dfdf77bf1fa905ac44` |
| `leak_tracker` | 11.0.2 | hosted | `33e2e26bdd85a0112ec15400c8cbffea70d0f9c3407491f672a2fad47915e2de` |
| `leak_tracker_flutter_testing` | 3.0.10 | hosted | `1dbc140bb5a23c75ea9c4811222756104fbcd1a27173f0c34ca01e16bea473c1` |
| `leak_tracker_testing` | 3.0.2 | hosted | `8d5a2d49f4a66b49744b23b018848400d23e54caf9463f4eb20df3eb8acb2eb1` |
| `lints` | 6.1.0 | hosted | `12f842a479589fea194fe5c5a3095abc7be0c1f2ddfa9a0e76aed1dbd26a87df` |
| `matcher` | 0.12.20 | hosted | `31bd099b47c10cd1aeb55146a2d46ce0277630ecef3f7dae54ad7873f36696cd` |
| `material_color_utilities` | 0.13.0 | hosted | `9c337007e82b1889149c82ed242ed1cb24a66044e30979c44912381e9be4c48b` |
| `meta` | 1.18.3 | hosted | `c82594181e3312f3d0695fc95aaaf7758d75b8d4ae2bbecf223b9fd5109a059d` |
| `path` | 1.9.1 | hosted | `75cca69d1490965be98c73ceaea117e8a04dd21217b37b292c9ddbec0d955bc5` |
| `sky_engine` | 0.0.0 | sdk | — |
| `source_span` | 1.10.2 | hosted | `56a02f1f4cd1a2d96303c0144c93bd6d909eea6bee6bf5a0e0b685edbd4c47ab` |
| `stack_trace` | 1.12.2 | hosted | `277654b3034d17ac6f9f1cb5595db011b1d5d41e8806866db28e0abaa101c490` |
| `stream_channel` | 2.1.4 | hosted | `969e04c80b8bcdf826f8f16579c7b14d780458bd97f56d107d3950fdbeef059d` |
| `string_scanner` | 1.4.1 | hosted | `921cd31725b72fe181906c6a94d987c78e3b98c2e205b397ea399d4054872b43` |
| `term_glyph` | 1.2.2 | hosted | `7f554798625ea768a7518313e58f83891c7f5024f88e46e7182a4558850a4b8e` |
| `test_api` | 0.7.12 | hosted | `2a122cbe059f8b610d3a5415f42e255b6c17b1f21eee1d960f31080237fb4f11` |
| `vector_math` | 2.4.0 | hosted | `1d774bbdf6b72a0b12122fc1560c9c2d2a67db5a4a4cc2bd8a5c990ab20e3188` |
| `vm_service` | 15.4.0 | hosted | `89b11d62e1040ee681af3b4f1c97a803ecbf010c6e8b9c5896ee5b08c3bf7b78` |

### 3.3 与 7 个目标插件的集合比对

> QR 集成的 `qr_flutter` 不在本次 7 个插件审计范围；本节交集结论只对这 7 个插件成立。

对上述 27 个包名与目标集合 `{just_audio, audio_service, audio_session, flutter_secure_storage, shared_preferences, path_provider, cached_network_image}` 做精确比对：**交集为空**。因此 lock 中不存在可复用的 `package + version + sha256` 证据。stage7 的版本证据改由 pub.dev 归档元数据 + 归档 sha256 + 归档内 Android 构建文件提供（§4.5）；lock 本身仍未重生成。

## 4. 插件依赖登记（stage2）

### 4.1 登记表

| 包 | 计划依据 | 用途 | lock 证据 | pubspec 声明 | 状态 |
| --- | --- | --- | --- | --- | --- |
| `just_audio` | §3.3 / §3.8 | 音频播放 | 无（0/27） | `0.10.6`（精确） | 约束已定，lock 未解析 |
| `audio_service` | §3.3 / §3.8 | 后台音频/通知控制 | 无（0/27） | `0.18.19`（精确） | 约束已定，lock 未解析 |
| `audio_session` | §3.3 / §3.8 | 音频会话/焦点 | 无（0/27） | `0.2.4`（精确） | 约束已定，lock 未解析 |
| `flutter_secure_storage` | §3.4 / §3.8 | 凭据安全存储 | 无（0/27） | `11.2.0`（精确） | 约束已定，lock 未解析 |
| `shared_preferences` | §3.4 / §3.8 | 偏好设置 | 无（0/27） | `">=2.5.6 <2.5.7"` | 约束已定，lock 未解析 |
| `path_provider` | §3.4 / §3.8 | 缓存/数据目录 | 无（0/27） | `2.1.6`（精确） | 约束已定，lock 未解析 |
| `cached_network_image` | §3.8 | 封面图磁盘/内存缓存 | 无（0/27） | `3.4.1`（精确） | 约束已定，lock 未解析 |

对应 `pubspec.yaml:83-89`（版本、environment 与归档 sha256 见 §4.5）。“约束已定”只表示版本决策已作出并附静态证据，**不表示已解析、已安装或已兼容**：lock 内这 7 个已审计插件与新增的 `qr_flutter` 仍是 0 条记录（共 8 个直接依赖）。

### 4.2 约束声明已定，lock 为什么仍是原样

- 已定的是**约束**：6 个精确版本 + 1 个区间（§4.5）。证据来自 pub.dev 上同一批归档的元数据（version、environment、archive sha256）与归档内 `android/build.gradle(.kts)`，可逐条复核，不是猜测。
- `pubspec.lock` 是**完整解析结果**，含每个包的 source、version、sha256 与传递闭包；仅凭约束无法静态生成。伪造锁会破坏可复现构建，故 **lock 一字未改**（SHA-256 `624a3733…`，§3）。
- 当前状态是有意的“manifest 约束已定、lock 未重生成”。任何执行 `flutter pub get` / `dart pub get` 的环境都会重写 lock（预计新增约 20 条：`jni`、`objective_c`、`sqflite`、`rxdart`、`http`、`uuid` 等，并改写现有 `meta 1.18.3` 等条目）；该动作不在本任务权限内。
- 因此：**精确版本不代表“已安装”“已解析成功”或“已验证兼容”**。lock 仍只对现有 27 个包负责，本 manifest 在 lock 重生成前不得用于可复现构建（与 B1/B2、R6 一致）。

### 4.3 版本决策台账

| 决策项 | 结论 | 依据 |
| --- | --- | --- |
| 7 个已审计插件的版本约束 | **已确定**：6 个精确版本 + `shared_preferences` 区间 | §4.5 |
| `qr_flutter` | **已引入 4.1.0**（原“不引入”决策被 QR 固定授权取代） | 网易云只返回 unikey，需本地编码 `https://music.163.com/login?codekey=<unikey>`；QQ/酷狗仍用上游 data URI |
| `cached_network_image` 主版本 | **3.4.1**，不取 4.0.x | §3.8：4.0.6 需 `sdk ^3.12.0` / `flutter >=3.44.0`，且引入未检视的 `material_ui ^1.3.0` |
| lock 重生成 | **仍开放**：未执行 | 需一次获准的 `pub get`（B2） |
| 3D renderer | **仍开放**：未加入 | §5：M0.5 gate 未选定、无设备实测 |

补充旁证（**不构成 lock 证据**）：本机 pub cache 中存在 `shared_preferences 2.5.6`、`path_provider 2.1.6` 及其平台包；其余 5 个包未在本地 cache 中发现。`shared_preferences` 的区间正是基于该 2.5.6 归档的 pubspec（§4.5），但 cache 本身仍不能替代 lock 的 version+sha256。

### 4.4 插件原生集成风险（仅静态核查，未验证）

下列风险均在仓库内静态确认，**未**经过任何构建或设备验证（见 B4）。manifest 与 Gradle 属 M0 Android owner 范围（边界同 §5 的 G0.5-P3/P4），本次**未修改**。

| ID | 风险 | 仓库证据 | 影响 | 归属 |
| --- | --- | --- | --- | --- |
| R1 | 权限已声明，运行时请求仍缺 | main manifest `:4-9` 已声明 `INTERNET` / `ACCESS_NETWORK_STATE` / `POST_NOTIFICATIONS` / `FOREGROUND_SERVICE` / `FOREGROUND_SERVICE_MEDIA_PLAYBACK` / `WAKE_LOCK`；debug/profile manifest `:6` 仍重复声明 `INTERNET`（合并后无害） | 网络与前台服务权限在 release 已具备；但 Android 13+ 的 `POST_NOTIFICATIONS` 是运行时权限，Dart 侧尚未申请（manifest 注释已承认），通知栏控制会静默不可见 | M0 Android owner / audio owner |
| R2 | `audio_service` 仍缺 service/receiver 与 Activity 基类 | `FOREGROUND_SERVICE` 权限已有（manifest `:7-8`），但 main manifest 仍无 `<service>` / `<receiver>`；`android/app/src/main/kotlin/rhine/music/database/MainActivity.kt:14` 仍为 `class MainActivity : FlutterActivity()`，并用 `FlutterEngineCache` 复用自建引擎 | 后台播放、通知栏/锁屏控制不可用。接入时需声明 `com.ryanheise.audioservice.AudioService`（`foregroundServiceType="mediaPlayback"`）与 `MediaButtonReceiver`，并把 Activity 基类换成 `AudioServiceActivity`——后者与“Activity 自管缓存引擎”的现有实现冲突，需 audio owner 与 Android owner 共同定方案 | M0 Android owner + audio owner |
| R3 | `minSdk` 已固定为 24 | `android/app/build.gradle.kts:159` 为 `minSdk = 24`（注释明确不复用 `flutter.minSdkVersion`）；`:148` `compileSdk`、`:160` `targetSdk` 仍继承 Flutter 默认 | 下限满足 audio_session 0.2.4 与 flutter_secure_storage 11.2.0 的 24；但 `compileSdk`/`targetSdk` 继承值仍随 Flutter 漂移，若新插件要求更高 `compileSdk`（如 path_provider_android 的 jni）需显式抬升 | 依赖 owner + Android owner |
| R4 | `ndkVersion` 仍继承默认 | `android/app/build.gradle.kts:149` 为 `ndkVersion = flutter.ndkVersion`；`:165` 为 `abiFilters += listOf("arm64-v8a")` | path_provider_android 经 `jni`（本机 cache 为 1.1.1；pub.dev 最新 1.1.2，见 §4.5 第 5 条）带 CMake `libdartjni.so`，NDK 与 ABI 需在构建阶段实测（本次未验证） | Android owner |
| R5 | R8/ProGuard 规则未验证 | 未做 release 构建 | 播放/存储插件若被裁剪会在 release 崩溃 | B4 阶段 |
| R6 | 精确 pin 阻止自动升级 | `pubspec.yaml:78-84` | 上游补丁/安全更新不会自动进入，每次升级必须显式改 pubspec 并重跑本审计；换来的是解析落点固定在已检视归档 | 依赖 owner |
| R7 | 传递依赖会扩张 lock 清点 | `cached_network_image` 经 `flutter_cache_manager` 引入额外包 | §3 的 27 包清点在 lock 重生成后必然失效，必须重新清点 | B2 |
| R8 | 明文流量策略仍未定 | main manifest 无 `usesCleartextTraffic`；`android/app/src/main/res/` 下仍无 `xml/` 目录（2026-11-08 复核），即无 `network_security_config.xml` | 若流播放/封面下载走 `http://` 回环或内网地址：平台侧 HTTP 栈（ExoPlayer / OkHttp / WebView）受该策略约束会被拦，而 Dart `dart:io HttpClient` 不查该策略、需按实际实现逐通道核对；debug/profile 同样受影响。控制面已限定只授权 audio owner 在 `res/xml/network_security_config.xml` 为 localhost/127.0.0.1 放行 | audio owner（授权范围内） |
| R9 | release 仍使用 debug 签名 | `android/app/build.gradle.kts:188` 为 `signingConfig = signingConfigs.getByName("debug")` | release 包不能用于发布；计划 `:552` 明确“签名不改、沿用脚手架 debug”，故这是既定策略而非疏漏，但密钥管理仍未建立 | M0 Android owner |
| R10 | `allowBackup` 已关闭 | `android/app/src/main/AndroidManifest.xml:15` 为 `android:allowBackup="false"`，满足计划 `:552` | 阻断 Keystore 密文随备份跨设备恢复的失败路径；无需后续动作 | 已解决（记录保留） |

说明：本树 manifest 已补齐计划 `:552` 的权限集与 `allowBackup`，故 R1 降级为“权限已声明、运行时请求待实现”、R10 记为已解决；R2（service/receiver 与 Activity 基类）与 R8（明文策略）仍是发布阻塞。修复必须由 Android/audio owner 在获准的构建阶段落地并验证，不能靠 pubspec 注释代替。

另：本树 manifest `:22-28` 已写入 `EnableFlutterGPU=true` 与 `ImpellerBackend=vulkan` 两条 meta-data，而 gate G0.5-P3/P4（`:100-101`）仍写“未加”；gate 与本文档对 G0.5-P2 的描述也不一致（`:99` 仍写“当前未注册”）。gate 属 M0.5 owner，本工作树不可改，仅记录待同步。

### 4.5 约束声明与证据映射（stage7 初稿；stage8 补 2.5.6 归档与平台包证据）

本节是**版本决策的证据表**：记录“为什么钉这个版本”，不是解析结果。lock 未重生成（§3、B2），未安装、未构建、未运行。

| 包 | pubspec 声明 | environment（归档内 `pubspec.yaml`） | 归档 sha256（pub.dev `archive_sha256`） |
| --- | --- | --- | --- |
| `just_audio` | `0.10.6` | sdk `^3.6.0` / flutter `>=3.27.0` | `e60aa97b233ddea025e13dfac59195207f528fa5e9e4a4a49a8c0766701e5fe6` |
| `audio_service` | `0.18.19` | sdk `^3.6.0` / flutter `>=3.27.0` | `95f3267f3449eb5cf71c8fcf1d556f57af1e898e2dc5815fb168d1843653edb7` |
| `audio_session` | `0.2.4` | sdk `^3.6.0` / flutter `>=3.27.0` | `f9e7711a0e24ca8b40f5d7ac374c3c6e55016f3157912badd18199cdbbca5c4d` |
| `flutter_secure_storage` | `11.2.0` | sdk `>=3.8.0 <4.0.0` / flutter `>=3.19.0` | `d4e1fb6b2cb524868929e78dc0282fa000554b22060fb53789dc481c9fc95bb8` |
| `shared_preferences` | `">=2.5.6 <2.5.7"` | sdk `^3.11.0` / flutter `>=3.41.0`（pub.dev 2.5.6 元数据，与本机 cache 一致） | `1e85e0dccf5b4a016077fea7dfbb4a7cb39c759ac1596fcf60c06deadb7da91f`（2026-11-08 pub.dev 复核） |
| `path_provider` | `2.1.6` | sdk `^3.10.0` / flutter `>=3.38.0` | `a7f4874f987173da295a61c181b8ee71dab59b332a486b391babf26a1b884825` |
| `cached_network_image` | `3.4.1` | sdk `^3.0.0` / flutter `>=3.10.0` | `7c1183e361e5c8b0a0f21a28401eecdbde252441106a9816400dd4c2b2424916` |

约束形态与理由：

1. 六个包用**精确版本**（无 `^`）：把解析落点钉在已检视归档上，避免上游放宽后漂移到未审版本；代价是每次升级必须显式改 `pubspec.yaml` 并重跑审计（R6）。
2. `shared_preferences` 留区间：只检视过 2.5.6（sdk `^3.11.0` / flutter `>=3.41.0`）。注意该区间**不约束平台包**：2.5.6 依赖 `shared_preferences_foundation ^2.5.0`，而 foundation 2.6.1（sdk `^3.13.0` / flutter `>=3.47.0`）会引入 `objective_c ^9.6.2`，因此解析仍可能拉到 objective_c 并要求 Flutter 3.47.0。若要把 foundation 钉在已检视版本，需要 `dependency_overrides`，本次未添加。
3. `cached_network_image` 不取 4.0.x（§4.3）；`qr_flutter` 按 QR 集成固定 4.1.0（§4.3，原“不引入”决策已被取代）。
4. 数值比对（**只是约束下界与工具链的比较，不是解析/兼容结论**）：六个已审计精确 pin 中最高 Flutter 地板是 path_provider 2.1.6 的 `>=3.38.0`；计入 `shared_preferences 2.5.6` 后为 `>=3.41.0`，若解析取到 `shared_preferences_android 2.5.4` 则为 `>=3.44.0`，若再取到 `shared_preferences_foundation 2.6.1` 则为 `>=3.47.0`（工具链 3.47.8 仅余 0.0.8；平台包细节见第 5 条）；各包 `sdk` 上界均 `<4.0.0`，Dart 3.13.7 满足。
5. `shared_preferences 2.5.6` 的平台包地板（pub.dev 最新元数据，2026-11-08 只读复核）：`shared_preferences_android 2.5.4` 要求 sdk `^3.12.0` / flutter `>=3.44.0`，依赖 `jni ^1.1.0`；`shared_preferences_foundation 2.6.1` 要求 sdk `^3.13.0` / flutter `>=3.47.0`，依赖 `objective_c ^9.6.2`；`jni` 最新 `1.1.2` 要求 sdk `>=3.3.0 <4.0.0` / flutter `>=3.35.6`。主包固定 2.5.6 并不能约束平台包：解析仍可能把 Flutter 地板抬到 3.47.0（工具链 3.47.8），并把 `jni` / `objective_c` 带入 lock。以上均为版本元数据事实，不是解析结果。
6. 归档内 Android 构建事实（只读阅读，未构建）：`audio_session 0.2.4` 与 `flutter_secure_storage 11.2.0` 的 `minSdk` 均为 24（与本树 `minSdk = 24` 一致）；`flutter_secure_storage 11.2.0` 依赖 `tink-android 1.23.0`；`path_provider_android` 经 `jni` 1.1.1（本机 cache 版本；pub.dev 最新 1.1.2，见第 5 条）带 CMake 产物 `libdartjni.so`；`audio_service 0.18.19` 要求宿主声明 `AudioService` 前台服务与 `MediaButtonReceiver`（R2）。

**不能据此声称**：8 个直接依赖（7 个已审计插件 + `qr_flutter`）能一起解析成功、AGP 9.1.0 配置期能通过、Dart/Kotlin 能编译、设备上能播放。这些都属 B2/B4 的获准执行阶段。

## 5. 3D 引擎决策

M0.5 gate 当前状态（`.agents/worktrees/flutter-m0-android/.agents/worktrees/flutter-m1-domain/.agents/worktrees/flutter-m2-shell/.agents/worktrees/flutter-m05-scene/docs/scene/M0.5-3d-gate.md`）：

- `:99` G0.5-P2：`pubspec.yaml` 注册 `Assets/android-3d/**` 为 BLOCKED，属 M0 owner；本任务已完成注册。注意：该行状态文字仍是「未注册 / BLOCKED」，gate 文档属 M0.5 owner、本工作树不可改，需由 M0.5/M0 owner 同步；在此之前本文档与 gate 对该项描述不一致（见 B 表）。
- `:102` G0.5-P5：候选 A `flutter_scene` 依赖/API 未确认，保持 seam。
- `:103` G0.5-P6：候选 B（`just_graphics_engine` / `glint_engine` / `flutter3d`）可构建性未确认。
- `:106-113`：§4.2 A/B 比较表两行结论均为「未比较 / 未通过 / 未选定」，`:112-113` 明确「当前没有候选 A/B 比较结果」「当前没有选定引擎」，且无设备（G0.5-P1 见 `:98`）。
- `:100-101` G0.5-P3/P4：Android manifest 的 `EnableFlutterGPU` / `ImpellerBackend=vulkan` 属 M0 Android owner，本任务未改、也不应改。

> 行号说明：以上 gate 行号本轮已在 M0.5 侧最新提交 `eb7418e` 上重新核对；gate 文档仍会被 M0.5 owner 修改，引用时应以 `G0.5-Pn` ID 为准，行号仅作定位。

因此：

1. **不添加** `flutter_scene`、`just_graphics_engine`、`glint_engine`、`flutter3d` 或任何其他 3D renderer。
2. 仅注册 3D 资产，不实现 scene seam、不写渲染代码。
3. 等 M0.5 完成同六状态、同阈值设备实测并选定引擎后，再由对应 owner 以新的 lock 证据添加依赖；不得用“候选 A 是首选”替代实测结论。
4. 引擎验收必须包含 glTF 扩展支持与环境来源：候选引擎需支持 `KHR_materials_transmission` 与 `KHR_materials_ior`（见 §2.2），否则透光外壳会渲染成不透明；同时 `Assets/` 内没有 IBL/环境贴图，须明确环境来源（程序化生成，或以 `scene-fixture.json` 的 `frame.background` 作常量环境）并实测三组 transmission 材质（`Frosted_Polymer` / `Ivory_Edges` / `Optical_Edges`）的可见性。两项都通过才算还原了计划 `:349-351` 指定的资产，不能判为“能跑”。

## 6. 未执行 / 未验证

本任务明确未运行：

- `flutter pub get` / `flutter pub upgrade` / `dart pub get`
- `flutter analyze` / `flutter test` / `flutter build`
- `gradle` / `adb` / 真机或模拟器
- 任何字体构建、资源打包、APK 安装
- 本阶段（final-config 各阶段）未运行上述任何命令，也未运行格式化器或代码生成器；`pubspec.yaml` 的注释与取值是手工编辑后静态校验的

已执行的都是只读静态检查：YAML 解析（Python `yaml`）、字体 name/OS2 读取（`fontTools`）、`boot-lettering-art.json` 的 JSON 解析、SHA-256、lock 文本解析、git 只读命令。约束表与工具链的比较只是数值下界比对，不构成解析或兼容性结论。

因此本审计**不证明**运行时字体加载、资源打包体积、插件原生配置（minSdk/ProGuard/Manifest）或 3D 渲染可用；这些属于后续构建/设备验证。

## 7. 未解阻塞（BLOCKING）

| ID | 阻塞 | 影响 | 解除条件 |
| --- | --- | --- | --- |
| B1 | lock 未解析：8 个直接依赖（7 个已审计插件 + `qr_flutter`）在 lock 中 0 条记录 | manifest 与 lock 不一致，不能用于可复现构建；版本约束本身已定（§4.5） | 获准执行 `pub get` 并审查新 lock 的 version+sha256（B2） |
| B2 | `pubspec.lock` 未包含 8 个直接依赖，本任务禁止运行 pub | 任何 `pub get` 都会重写 lock（预计新增约 20 条，并改写现有 `meta 1.18.3` 等条目） | 获准执行 `pub get`，逐条审查新 lock 的 version+sha256 |
| B3 | M0.5 3D 引擎 A/B 未实测、未选定、无设备 | 不能添加任何 3D renderer 依赖 | M0.5 gate 完成设备实测并给出选择 |
| B4 | 运行时/构建验证未做 | 字体加载、原生插件配置、资源打包均未验证 | 后续 CI/设备构建阶段执行 |
| B5 | release 仍缺 audio_service service/receiver 与明文策略（R2/R8；R9 为既定策略） | 后台播放与通知/锁屏控制不可用；回环或内网明文可能被平台 HTTP 栈拦截；release 包不能发布 | audio/Android owner 在获准构建阶段补齐 `AudioService` service（`foregroundServiceType="mediaPlayback"`）、`MediaButtonReceiver`、Activity 基类方案与 `res/xml/network_security_config.xml`（仅 localhost/127.0.0.1）并逐项验证；权限集、`minSdk 24`、`allowBackup="false"` 本树已就绪 |
| B6 | gate 与本文档对 G0.5-P2 的描述不一致 | gate `:99` 仍写「当前未注册 / BLOCKED」，本文档记录为已由 config-assets owner 完成注册 | M0.5/M0 owner 同步 gate 行（gate 属 M0.5 owner，本工作树不可改） |

非阻塞记录：

- 字体内部 family 与 pubspec family 的空格差异，已按 Flutter 语义处理并在 §2.1 记录。
- M0.5 G0.5-P3/P4（manifest GPU 开关）不在本工作树范围，未修改。
- 发布签名（R9）属 M0 Android owner：`android/app/build.gradle.kts:188` 的 release 仍指向 debug 签名，本次未改，也不构成对本范围（pubspec/资产登记）的阻塞。
- **N2**：M2 侧 `lib/ui/core/tokens/rhine_typography.dart:8-12` 的注释仍写着「`pubspec.yaml` 尚未声明 `fonts:`」，本次注册后该注释已过时（运行不受影响，family/asset 常量仍正确）；同文件 `:31-34` 的 `'Noto Sans Symbols 2'` 别名非本 pack bundled（见 §2.1）。属 M2 owner，本次不改。
- `Assets/models/archive-assembly.glb`、`archive-cassette.glb` 与 `Assets/android-3d/` 同哈希（重复 6,908,860 B / 6.59 MiB）。未删除：资产文件不属本次 pubspec 所有权；建议由资产 owner 后续去重。去重前需注意 `docs/ANDROID.md:275` 仍把 `Assets/models` 描述为 Python 打包脚本的默认源路径，需先确认旧管线是否还在使用。
- **N3**：`licenses/source-manifest.json:322-323` 记录的 `sourceSHA256` 为 `8748e6b2d5431e0243ef0e2d2b4075bf5282a8e2c720cb1fc9a3c5bd7d5c208c`，与本树 `Resources/boot-lettering-art.json` 实际的 `8566f894…` 不同；其 `source`（`src/boot-lettering-art.json`）不在本树，故该条目只能证明路径映射，不能互证内容哈希。
- `Assets/previews/`（9 个，17,836,292 B）、`Assets/quality/`（18 个，65,469 B）、`Assets/icons/`（8 个，227,324 B）、`Assets/animation/boot-tracks.json`、`Assets/fonts/misans-glyphs.json`、`music-fonts.version` 保留在仓库但未注册，属 Qt 遗留或构建期主图；建议后续迁移/归档，本次不动文件。
- 体积预算：注册的 35,218,264 B 中字体占 28,235,504 B（4 个 CJK OTF 各约 6.7 MB），3D 占 6,943,432 B，boot lettering 39,328 B；字体全部进包、未做子集化评估。建议把「字体子集化 / 按需下发 / APK 体积预算」列入 M1 的输入项；本任务不裁剪字体文件。
- 计划 `:436` 的其余首选开发依赖（`freezed` / `json_serializable` / `mocktail` / `golden_toolkit`）与计划 `:418` 的状态管理（Riverpod）本次未登记：按计划 `:438` 的归口，它们属 M1 的依赖审计，不在 config-assets 范围。

## 8. 提交记录

| 阶段 | 提交 | 内容 |
| --- | --- | --- |
| stage1 | `aaab398` | 注册 4 个 RhineMiSans 字重、NotoSansSymbols2、4 个 Android 3D 固定输入 |
| stage2 | `3ab2189` | 登记 7 个插件为 blocked 占位；新增本审计文档；lock 未改 |
| stage3 | `3ab2189..HEAD` 间若干 docs 提交（SHA 见 `git log`，以 HEAD 为准） | 校正 §2.4 逐目录体积为精确字节；新增 §4.4 插件原生集成风险（R1-R7）、阻塞 B5、M2 过时注释记录；订正 §5 gate 行号 |
| stage4 | `434c743` | 补 glTF 扩展依赖（KHR_materials_transmission / ior）与引擎验收项；新增 R8 明文流量策略、R2 补 `POST_NOTIFICATIONS`、R3 补 targetSdk/compileSdk 继承；B5 扩为 R1/R2/R8；记 gate 与本文档状态不一致待同步；记字体体积预算输入；§2.1 的 N2 措辞收敛 |
| stage5 | `4623ccf` | R2 补 `audio_service` 的 Activity 基类 / service / `MediaButtonReceiver` 要求；新增 R9 release 使用 debug 签名；定义非阻塞编号 N2；修正 §0 的基线标注与提交范围表述；§3.8 范围补到 `:429` |
| stage6 | 本条所在提交（追加以 HEAD 为准） | 修 R3 的 compileSdk 行号 `:11`→`:9` 并按计划 `:552` 补 `minSdk 24`；重写 R8 拦截机制（平台 HTTP 栈受约束、`dart:io` 不受）；新增 R10 `allowBackup`、B6 gate 同步项；B5 补齐权限集并把 `POST_NOTIFICATIONS` 拆为声明+运行时请求；§2.2/§5.4 补 transmission 材质清单与环境/IBL 验收；回填 stage4/stage5 SHA |
| stage7 | `06f1187`（首发）与随后的审查修订提交 | 6 个 `any` → 精确已检视版本（§4.5）、`shared_preferences` 保持区间；注册 `Resources/boot-lettering-art.json`（§2.5）；重写 §4.1–§4.5；按本树 manifest/Gradle 现状订正 R1/R2/R3/R4/R6/R8/R9/R10 及 §1/§7；lock 未改 |
| stage8 | `d54e426` | 修正 §1/§2.3/§2.4/§4.1/§4.4 内与本树实际不符的 pubspec 行号（`:123`→`:127`、`:110-114`→`:114-118`、`:128-142`→`:132-146`、`:74-80`→`:78-84`）；补 `shared_preferences` 2.5.6 的 pub.dev 归档 sha256 与平台包地板证据（§4.5 第 5 条）；未改 pubspec 取值/Lock |
| stage9 | `b49bef7` | 按 stage8 审查 P2 意见校正记录表述：§4.5 标题标注 stage8 补证、§6「本阶段」改为 stage8、§4.5 第 4 条补 `shared_preferences_android` 地板、§4.4 R4 与 §4.5 第 6 条补 `jni` 版本指引、§8 的 stage8 行补 §2.4 并以 `d54e426` 固化；仅文档，未改 pubspec/Lock |
| stage10 | 本条所在提交（以 `git log` 为准） | 按 stage9 审查 P2-A/P2-B 收尾：§6「本阶段」改为不写死阶段号（final-config 各阶段），避免每次提交后自指标签滞后；§8 stage9 行补记 §4.4 R4 的 jni 指引；仅文档，未改 pubspec/Lock |

基线：`89493eb`。
