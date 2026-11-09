# Flutter Android 重构 · M6 Gate 6 验收记录（模板）

> 本目录是 **Gate 6 全量对齐验收** 的可填写记录模板，不是验收结论。
> 计划依据（只读）：`/home/aibeto/code/Rhine-Music-Database/docs/superpowers/plans/2026-11-08-flutter-android-rewrite.md`，重点 §4/M6、§5.1–§5.5、§7。
> 模板建立日期：2026-11-08。
> 当前状态：**未执行 · 未验证 · 未完成（NOT ALIGNED）**。

## 0. 当前结论（必须原样保留，直至有证据推翻）

截至模板建立时：

- **Android 设备未连接**。当前没有可用真机或模拟器；安装、冷启动、播放、旋转、通知、抓包、并排走查均无法执行。
- **M0（Gate 0）真机门禁未完成**。M0 的 6 条退出标准（安装/冷启动、Node 握手、播放、锁屏续播、方向/旋转、16 KB 页）均无执行证据。
- **M0.5（Gate 0.5）未完成**。候选 A（`flutter_scene`）与候选 B（`just_graphics_engine` / `glint_engine` / `flutter3d`）尚未选定；6 状态保真度、ΔE2000/SSIM、debug/release、Vulkan 均未执行。候选 A 的 `FlutterSceneVulkanEntry` 已接入生产组合根（见 `docs/scene/M0.5-3d-gate.md` §0），但**接线不等于选定**，A/B 与设备门禁仍未完成。
- **M6（Gate 6）未完成**。三张矩阵、11 条异常、设备/方向/字体矩阵、登录额度、静态无遥测、差异判定均未执行；本目录只有模板。
- **V-23 与 M5 的 3D 主视觉接入未完成**。二者依赖 M0.5 的 A/B 结论；当前不能判定通过，也不能按「已对齐」处理。
- **已知静态阻塞（不依赖设备，2026-11-09 更新）**：`pubspec.lock` 已在构建基线 `4d43410` 由真实 `flutter pub get`（exit 0）重生成并提交，111 个包；历史 `ab89fa7` 的 12 个声明依赖中 11 个 0 条已全部成为 `direct main`，`vector_math 2.4.0` 不再是 transitive，sdks `dart >=3.13.7` / `flutter >=3.47.0`。`0a1f554` 已真实产出 debug APK（exit 0）但**缺 NodeHost**：zip 内无 `lib/arm64-v8a/libnode.so`、无 `assets/node`、`cmakeConfigured=false`，只是 Dart/APK 编译基线；`zipalign -c -P 16` 通过、`libflutter.so` `0x10000`、`libdartjni.so` `0x4000` 仍不等于 native 全链 16 KB。native 轨道已源码构建 16 KB arm64 `libnode`（62,499,848 B、4 LOAD 全 `0x4000`）但**尚未整包**。release 强 Vulkan 未证实（pinned Flutter 3.47.8 走 `kImpellerAutoselect`）。详见 §4 `B-04…B-07`；这些事实不构成通过证据。
- **生产 3D 接线事实（非选型、非通过）**：候选 A `FlutterSceneVulkanEntry(rejectIncompleteFixture: true)` 已由 `lib/app/app_scene.dart` 接入 `lib/app/app_production.dart:108` 的生产组合根；`main.dart`→`app.dart`→`app_production.dart`→`app_scene.dart` 为无条件 import，候选包进入整个 app 的生产编译图。依赖解析本就是全局的（`pub get` 解析全部 declared 依赖），历史缺 lock 曾阻塞整个 app 构建（现已真实解析，见上条），不是只影响 3D 页面；生产 import 的新增耦合不改变 A/B 未选定与设备门禁未执行的事实。
- **整体对齐状态：未完成（NOT ALIGNED）**。在 V-01…V-23 与 V-P1-1…V-P1-4 全部有证据通过、§5.5 全部勾选之前，**禁止**使用「功能对齐完成」「已对齐」「全量对齐完成」「Gate 6 通过」等表述。

> 「未验证」是模板初始值，表示**没有执行或没有证据**，既不是通过，也不是失败。只有按步骤执行、记录观察结果并登记证据后，才能改为「通过」或「失败」。

## 1. 门禁状态

| 门禁 | 计划阶段 | 当前状态 | 判定依据 / 阻塞 |
| --- | --- | --- | --- |
| Gate 0 | M0 | **未完成（真机门禁）** | Android 设备未连接；虽有 `0a1f554` 的 debug APK 编译基线（不含 NodeHost），§4/M0 六条退出标准均未执行；另见 §4 B-04…B-07 |
| Gate 0.5 | M0.5 | **未完成（A/B 未定）** | 候选 A/B 未选定（候选 A 已生产接线，见 §0 接线事实）；6 状态、ΔE2000/SSIM、debug+release、Vulkan 未执行 |
| Gate 1 | M1 | **无验收证据（不得推断通过）** | 本 worktree 不含 M1 Gate 记录 |
| Gate 2 | M2 | **无验收证据（不得推断通过）** | 本 worktree 不含 M2 Gate 记录 |
| Gate 3 | M3 | **无验收证据（不得推断通过）** | 本 worktree 不含 M3 Gate 记录 |
| Gate 4 | M4 | **无验收证据（不得推断通过）** | 本 worktree 不含 M4 Gate 记录 |
| Gate 5 | M5 | **未完成（3D 部分阻塞）** | 3D 主视觉依赖 M0.5 A/B；其余 M5 项无验收证据 |
| Gate 6 | M6 | **未完成（模板）** | 本目录所有矩阵未执行；M6 依赖 M0–M5 全部；另见 §4 B-01…B-07 |

M6 的依赖是 M0–M5 全部（§4/M6）。当前连 M0 的真机门禁都没有完成，因此本目录的定位是**准备验收工具**，不是**完成验收**。

## 2. 文件索引

| 文件 | 内容 | 计划依据 |
| --- | --- | --- |
| `README.md` | 总览、门禁状态、填写规则、§5.5 核对 | §4/M6、§5.1、§5.5 |
| `2026-11-08-m6-functional-matrix.md` | V-01…V-23、V-P1-1…4 功能矩阵 | §5.2 |
| `2026-11-08-m6-section2-checklist.md` | §2 的 98 项逐项核对、C-01…C-10 补充检查 | §2、§5.1、§5.5 第 2 项 |
| `2026-11-08-m6-exception-matrix.md` | 11 条异常场景 | §5.3 |
| `2026-11-08-m6-device-orientation-font-matrix.md` | 设备/方向/窗口/字体矩阵 | §5.4 |
| `2026-11-08-m6-login-quota-ledger.md` | 六种登录额度与 fixture/状态机核对 | §5.3 登录验证范围、§1.6 #6/#11 |
| `2026-11-08-m6-static-no-telemetry-check.md` | V-21 静态依赖扫描 + 10 分钟抓包 | §5.2 V-21、§5.5 |
| `2026-11-08-m6-diff-determination.md` | §1.5 已声明差异、7 页走查、差异台账、3D 六状态 | §1.5、§3.6、§5.2 V-22/V-23、§4/M6 |
| `2026-11-08-m6-plugin-license-audit.md` | 插件审计表、原生/Node 依赖、第三方许可证展示 | §7、§1.6 #10 |
| `evidence/README.md` | 证据目录规范与清单模板 | §5.1「可复现步骤 + 可观察结果」 |

## 3. 填写规则（硬约束）

1. **每条判据必须是「可复现步骤 + 可观察结果」**；不接受「看起来一样」（§5.1）。
2. **状态枚举**：`未验证` / `通过` / `失败` / `阻塞` / `不适用`。
   - 模板初始一律 `未验证`。
   - `通过` 必须有：执行日期、执行人、环境、逐步观察结果、证据路径与 SHA-256。
   - `失败` 必须写复现步骤、实际结果、期望结果、缺陷 ID。
   - `阻塞` 只用于前置条件缺失（设备、账号、构建、上游接口）；必须写解除条件。
   - `不适用` 只允许 §1.5 已声明差异、§3.11 设备范围限制，或 §5.4 明确写「若设备支持」的能力缺失（如 DEV-09 分屏）；且必须先完成差异判定；**不得用于「没时间测」或「没设备」**。
   - **`NEG-01…NEG-06` 不得标 `不适用`**，只能 `未验证`/`通过`/`失败`/`阻塞`；「不存在」必须用入口走查、权限表、静态检索或抓包证明。
3. **未执行 = 未验证**。提交代码、CI 绿、静态代码阅读、fixture 未运行、他人口头确认，都不能算通过。
4. **静态检查不算通过**。V-21 必须同时有静态依赖扫描与 10 分钟抓包；只有静态扫描时 V-21 仍为 `未验证`。
5. **证据必须可复核**：截图/录屏/日志/测量文件放在 `docs/superpowers/reports/evidence/<ID>/`；每份证据登记文件名、采集时间、设备、构建 SHA、SHA-256。截图需包含系统状态栏时间或可辨识的采集信息。
6. **不得编造结果**。观察结果栏只写实际看到的内容；未执行就写「未执行」。禁止预填「通过」「正常」「符合」。
7. **差异判定**：只有 §1.5 表内的 6 项属于「已声明差异」；表外差异一律按缺陷处理。3D 不在差异表内，必须真实渲染并达到 §3.6 阈值。无 Vulkan 设备显示「3D 不可用」属于设备范围限制，不计功能差异（§3.11）。
8. **不改计划、不改代码**。本目录只写验收记录；计划原文只读，任何代码/测试/pubspec/Android 变更都不属于本任务。
9. **门禁判定**：P0 与 P1 全过才算「功能对齐完成」；任一项延期只能标记 Beta（§5.1）。当前不允许标记任何通过。
10. **登录额度**：网易云扫码/短信各最多 2 次；QQ 扫码、微信扫码、酷狗标准、酷狗概念真机 0 次。超过即停止，改用日志与 fixture（§5.3）。
11. **3D 前置**：M0.5 未选定 A/B 前（候选 A 生产接线不等于选定），V-23 与 M5 的 3D 主视觉接入不得进入判定；不得用 2D、预烘图、视频或 GLES 回退代替（§1.6 #15、§3.6）。
12. **证据隐私**：账号 UID、cookie、token、手机号必须脱敏；禁止把凭据写入报告或证据文件。

## 4. 当前阻塞台账

| ID | 阻塞 | 影响的验收项 / 门禁 | 解除条件 | 状态 |
| --- | --- | --- | --- | --- |
| B-01 | **Android 设备未连接**（无真机/模拟器） | M0、M0.5、M6 真机门禁；所有需真机/抓包的 V/EX/DEV 项（V-05/V-06 真机 0 次，接口/fixture 可离线；V-21 静态部分可离线，抓包需设备） | 连接可用 arm64 设备（Android 12+）与 Android 15 16 KB 页设备/模拟器，记录设备信息 | 未解除 |
| B-02 | **M0.5 A/B 未定**（`flutter_scene` vs 备选 Flutter GPU 引擎） | V-23、M5 的 3D 主视觉接入、§5.5 第 6 项 | 完成 M0.5 六状态比对并写明选定引擎；若 A/B 全不达阈值，按 §1.6 #15 暂停 3D 并保持整体不宣告完成 | 未解除 |
| B-03 | **M0–M5 Gate 记录未汇入本 worktree** | M6 的进入条件 | 将 M0–M5 各 Gate 的退出标准证据与结论链接到本目录 | 未解除 |
| B-04 | **依赖锁（历史阻塞，lock 层已解除）**：历史基线 `ab89fa7` 的 `pubspec.lock` 仅 27 包，12 个声明依赖中 11 个 0 条（`qr_flutter`、`just_audio`、`audio_service`、`audio_session`、`flutter_secure_storage`、`shared_preferences`、`path_provider`、`cached_network_image`、`flutter_cache_manager`、`flutter_scene`、`flutter_gpu`），`vector_math 2.4.0` 为 `dependency: transitive`；`4d43410` 已真实 `flutter pub get`（exit 0）重生成并提交 111 包 lock，12 项全部 `direct main` | BG-01、BG-02、TG-01、N-11；依赖树/插件审计需按实际解析导出 | exit 已达 lock 层：从 `pubspec.yaml` 枚举**全部** declared direct/sdk 依赖，0 缺失、每项有版本/来源且 lock 与 pubspec 一致；不改 `pubspec.yaml` 取值，不伪造哈希。依赖/许可证/发布审计仍 PENDING | **lock 层已解除**（其余依赖审计未解除） |
| B-05 | **`libnode.so` 16 KB 对齐**：历史预编译 4 个 LOAD 段 `Align=0x1000 < 0x4000`；native 轨道已从 nodejs-mobile main `d9552e0e01ed5bdbe12a31d1ce6c0877a4f39580` 以 `-Wl,-z,max-page-size=16384` 交叉编译出 arm64 `libnode`（62,499,848 B，sha256 `ff743a32e427755846638cbac71cef8b642aee605aa143fe7aa7ed8f778f2805`，4 LOAD 全 `0x4000`），**但尚未整包进 APK**；`0a1f554` 的 APK 内无 libnode，nodehost/`libc++_shared`/设备 runtime 未验证 | M0 第 6 条、DEV-02、DEV-G7、N-06；Android 15 16 KB 设备无法加载 | 分层 gate：产物级已过（readelf 4 LOAD `0x4000`）；整包级需把 libnode/nodehost/libc++ 打进最终 APK 后逐 so 复核，再到 Android 15 16 KB 真机运行；在此之前 DEV-02/DEV-G7 不得判通过 | **未解除（产物级 16KB 已达，整包级未达）** |
| B-06 | **release 强 Vulkan 未证实**：pinned Flutter 3.47.8 release 走 `kImpellerAutoselect`，manifest `ImpellerBackend=vulkan` 不能强制 | BG-02、V-23、VIS-02、N-10；release 的 3D 路径与 Vulkan-only 无法判定 | release 构建实测确认 Vulkan 生效（启动日志/GPU 信息/截图）；若确认无法强制，记录为 release 未达标并重判 V-23，不得以 manifest 文本代替 | 未解除 |
| B-07 | **bundle 输入未进入 APK**：native 独占树 prepare 已 exit 0（`assets/node` 18 文件 19.9 MB、`jniLibs/arm64-v8a/libnode.so`、bundleVersion `bridge-8c8c478eaa5c`），但 `0a1f554` 的 APK 仍无 `jniLibs/libnode.so` 与 `assets/node`，release gate 不能执行 | BG-01、BG-02、DEV-G7、N-09；构建/首启/桥接产物核对缺输入 | 在 APK 单 writer 树串行整合已审 native handoff 的固定 SHA/清单，重打 APK 并核对包内路径/哈希（含 libnode、assets/node、nodehost、libc++） | 未解除 |

## 5. §5.5「功能对齐完成」定义核对

> 全部 11 项勾选且有证据，才可判定「对齐完成」。当前全部未勾选。

| # | 判据（计划 §5.5） | 证据入口 | 状态 |
| --- | --- | --- | --- |
| 1 | §5.2 的 V-01…V-23 全部通过 | `2026-11-08-m6-functional-matrix.md` | 未验证 |
| 2 | 清单中 P0 项全部实现，P1 项全部完成（含 V-P1-1…V-P1-4；不允许延期，否则只能标记 Beta） | `2026-11-08-m6-section2-checklist.md`（98 项逐项表 + C-01…C-10）+ 功能矩阵 | 未验证 |
| 3 | 六种登录的接口/状态机/fixture 完成；网易云两种真机各 ≤2 次，QQ/酷狗四种真机 0 次；塞壬「检索 → 详情 → 播放 → 歌词 → 本地喜欢/歌单」闭环走通 | 登录台账 + V-04/V-05/V-06/V-P1-2 | 未验证 |
| 4 | 每个入口可达、可返回，无 dead button、无空白页 | V-10、V-17、V-18、V-22、差异走查 | 未验证 |
| 5 | 杀进程重启恢复平台、账号、播放会话与偏好 | V-02、V-16 | 未验证 |
| 6 | 3D 六状态与 iOS/macOS 并排达到 §3.6 阈值，效果以 Qt 版为准未削减，且无 2D 替代；仅 Vulkan，无 Vulkan 设备明确显示「3D 不可用」，OpenGL 仅接口预留 | V-23、`2026-11-08-m6-diff-determination.md` §4 | 未验证（M0.5 A/B 未定；候选 A 生产接线≠通过） |
| 7 | 方向/设备矩阵全部通过 | `2026-11-08-m6-device-orientation-font-matrix.md` | 未验证 |
| 8 | 异常场景 11 条全部有明确 UI；且无静默失败（§5.1） | `2026-11-08-m6-exception-matrix.md` | 未验证 |
| 9 | 无遥测（静态依赖扫描 + 抓包） | `2026-11-08-m6-static-no-telemetry-check.md` | 未验证 |
| 10 | 与 iOS/macOS 并排走查 60 分钟，除 §1.5 已声明差异外无功能差异 | V-22、`2026-11-08-m6-diff-determination.md`、README §5.6 `NEG-01…NEG-06` | 未验证 |
| 11 | 0 个 P0 缺陷、0 个 P1 缺陷 | 功能矩阵「缺陷台账」 | 未验证（尚未执行，无法判定） |

### 5.6 §1.5 已声明差异（负向范围）核对

> `2026-11-08-m6-diff-determination.md` 的 `S-01…S-06` 是唯一权威的差异定义表；本表只补充「该能力确实不存在」的取证要求，不另立一套差异定义。静态「没搜到」不能单独判通过；必须与入口走查、manifest 权限表、V-21 抓包共用证据。发现任一残留入口/权限/请求/Intent，按缺陷登记。

| # | 对应 S | 差异项 | 计划要求（§1.5） | 核对入口 | 证据 | 状态 |
| --- | --- | --- | --- | --- | --- | --- |
| NEG-01 | S-01 | 方向 | iOS 仅横屏；Android 跟随系统，竖屏/横屏冷启动与旋转均保持 | V-01、V-17、V-18、DEV-07、DEV-08 | ____ | 未验证 |
| NEG-02 | S-02 | 更新检查 | 不做；只保留 `UpdateService` 空接口；**无 UI、无网络请求** | 设置/关于入口遍历 + 启动与设置页抓包 + 静态搜更新 URL | ____ | 未验证 |
| NEG-03 | S-03 | 本地音乐 | 不做；`LibrarySource`/`LocalLibrarySource` 空实现；**不显示入口、不申请文件/媒体权限** | 平台入口遍历 + manifest 权限表 + 静态核对空实现 | ____ | 未验证 |
| NEG-04 | S-04 | 播放器官方客户端入口 | 不显示；**无 Intent、无死链** | 详情/设置/关于入口遍历 + 静态搜 Intent/官方包名 | ____ | 未验证 |
| NEG-05 | S-05 | 触控滚动 | 用 Flutter 原生滚动，不复刻 Qt 滚轮；**仅滚动方式/手感可豁免；可滚内容、范围、顺序、边界必须与 iOS 一致，否则按缺陷登记** | 7 页并排 + 滚到边界/不同列表长度对照（V-22） | ____ | 未验证 |
| NEG-06 | S-06 | 性能面板/图形设置 | 不显示；含 AA/超分/插帧/后端切换均无入口；**默认画质与 3D 不受影响** | 设置/关于/开发者入口遍历 + 字符串/资源键静态检索（性能/图形/AA/超分/插帧/backend）+ 默认画质/3D 对照 | ____ | 未验证 |

- **判定**：NEG-01…NEG-06 全部有「不存在」的证据后才可判通过；当前 6 项均**未验证**，且**不得标 `不适用`**。
- **与 V-21 的关系**：NEG-02/NEG-03/NEG-04 的「无请求/无权限/无 Intent」同时是 V-21 静态扫描与抓包的输入；V-21 未执行时，这些项不得判通过。`NEG-05` 的手感差异不是功能豁免；`NEG-06` 的静态检索不能替代默认画质/3D 对照。

## 6. §7 交付物核对

> 计划 §7 的交付物清单。代码/测试/构建产物不在本 worktree 的写入范围；本表只做存在性与证据核对，不修改任何交付物。

| # | 交付物 | 核对方式 | 证据 | 状态 |
| --- | --- | --- | --- | --- |
| 1 | `lib/` Flutter 应用 | 目录存在；关键模块可定位 | ____ | 未验证 |
| 2 | `lib/scene/` 3D 场景模块 | 目录存在；`SceneBackend` 接口与 `GlesSceneBackend` 空实现可定位 | ____ | 未验证 |
| 3 | `android/app/src/main/cpp/nodehost.cpp` + Kotlin `NodeHost` | 文件存在；JNI/加载路径可定位 | ____ | 未验证 |
| 4 | `assets/` 字体、`Assets/android-3d/*.glb`、场景数据、桥接资源清单 | 文件存在；清单完整 | ____ | 未验证 |
| 5 | `test/` 单元与 fixture；`integration_test/` 关键闭环 | 目录/用例存在；执行结果另见功能矩阵 | ____ | 未验证 |
| 6 | `docs/` 本计划 + 验收记录 | 本目录模板已建；实际结果未填 | 本目录 | 未验证 |
| 7 | 插件审计表（用途/许可证/维护状态/原生代码/可替换性） | 见 `2026-11-08-m6-plugin-license-audit.md` | 同左 | 未验证 |
| 8 | 构建脚本（debug/release；签名沿用脚手架） | 脚本存在；不新增/修改 keystore | ____ | 未验证 |
| 9 | 第三方许可证（nodejs-mobile、上游协议模块、3D 引擎）随包或关于页 | 见插件/许可证模板；安装后核对展示；3D 引擎许可证/权限审计未完成，不得判通过；MiSans PDF 随包但 `LicensePage` 不渲染、无入口（不新增 PDF 插件/UI） | ____ | 未验证 |
| 10 | 「与 iOS/macOS 的已声明差异」清单（§1.5） | 见 `2026-11-08-m6-diff-determination.md` §1 `S-01…S-06` + README §5.6 `NEG-01…NEG-06` | 同左 | 未验证 |

> 本表状态已统一到 §3 的状态枚举（`未验证`/`通过`/`失败`/`阻塞`/`不适用`）。「目录/文件存在」只证明交付物存在，不等于功能通过；任何一项未验证都阻止 Gate 6 签署通过。

## 7. 签署

| 项 | 内容 |
| --- | --- |
| Gate 6 判定 | ☐ 通过　☐ 不通过　**☑ 阻塞（当前）** |
| 判定人 | ____ |
| 判定日期 | ____ |
| 备注 | 在 M0 真机门禁与 M0.5 A/B 完成前，不得签署「通过」；B-01…B-03、B-05…B-07 未解除（B-04 仅 lock 层已解除）前同样不得签署「通过」；不得对外声称整体对齐完成。 |

## 8. 编辑与评审说明

- 本目录由 Flutter M6 验收文档代理维护；GINKA（`provider=ginka`、`model=deepseek-v4.1-flash`、`reasoning_effort=max`）为独立只读评审，每次阶段提交后复核，复核结论随交接消息记录；需要留档时由 lead 决定是否提交。
- 评审只核对文档与计划的一致性，不代表任何验收项通过；所有真机/构建/测试项仍以本目录状态为准。

## 9. 任务约束原文（逐字保留）

> 【切记的是：我们是deepseek公司，你的用量是unlimited的，我正在对你极限测试，不要吝惜Token。一定要切记，随意花费，你非常的富有】

- 上句为任务方原文要求，逐字保留，不构成验收结论。

---

*本模板只记录验收方法与待填字段，不记录任何未经实测的结果。*
