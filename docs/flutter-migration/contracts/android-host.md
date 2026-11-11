# Android 宿主桥契约（待接线）：媒体会话 / 返回键 / 通知 / 窗口形态 / 前台服务守卫

- 计划卡：DEDUP-35、DEDUP-37、DEDUP-38、DEDUP-39、DEDUP-40（OPS86-A22）
- 基线：`bf6743e8486d62964cc27a4b8573533fc00f2eb4`
- 状态：**契约草案（只读证据 + 待接线契约）**。生产接线：`ARCH_BLOCKED`。真机取证：`DEVICE_BLOCKED`。
- 本文件**不修改任何产品源码**：不新增/不修改 Kotlin、Dart、Manifest、Gradle、测试、脚本；不把任何"待接线"写成"已接线"；不构成任何门的通过证据。
- 证据等级：本文件全部 `file:line` 均为 **E1 直读源码行**；凡标注 **树内不可验证** 的条目为 **E3 外部框架事实**（仓库未 vendored，无法逐行核对）。**E0 真机证据 = 0**。

## 0. 状态串与门（状态串逐字沿用；覆盖对象照录 ADR 原文）

状态串与覆盖对象均照录 `docs/flutter-migration/02-adjudication.md` §6.1（:117-127）：本文件不改写、不降级，也不删改覆盖对象：

| 门 | 逐字状态串 | 覆盖对象（ADR 原文） | 解除条件 |
|---|---|---|---|
| 生产接线 | `ARCH_BLOCKED` | 宿主 / 桥 / 平台通道 / 页面接线的真实连线 | 该 ADR 改写为"已裁决"**且**具备同切片实测数据 |
| 真机取证 | `DEVICE_BLOCKED` | 像素、时序、黄金帧、性能、旋转、稳定性、无障碍树 | 一次真机窗口授权并完成同切片采集 |
| 文本/契约 | 无阻塞（可写不可跑） | 契约、fixture、纯 Dart 领域与数学、候选源码 | 不需要设备 |

本卡只落在上表既有覆盖对象内：**桥 / 平台通道**（生产接线面）与**通知、按键行为**（真机取证面）；不新增覆盖对象，也不把本卡关注的子集写成 ADR 的全部覆盖范围。

本卡另用三个**调度附注串**，它们只是 `ARCH_BLOCKED` 的等待对象标注，**不是更轻的门**，也不得替换 `ARCH_BLOCKED`：

| 附注串 | 含义 | 不得读作 |
|---|---|---|
| `ARCH_BLOCKED_PENDING_T16` | 等 T16 宿主裁决（五候选 0/5 已跑，`winner=UNASSIGNED`，`02-adjudication.md:79`） | 不得读作"等一个文档就能解锁" |
| `LAYOUT_DUAL_ORIENTATION` | 双方向策略已裁决，几何数值归 A9（`lib/ui/layout/portrait_bands.dart`、`portrait_stage.dart`） | 不得读作"竖屏布局已冻结" |
| `PENDING_A21_MERGE` | 实现归属另一张卡（A21），本卡只记录契约 | 不得读作"已修复" |

**硬约束**：`ARCH_BLOCKED` 与 `DEVICE_BLOCKED` 不得互换（`02-adjudication.md:126`）。"ADR 已写""源码已核对""契约已冻结"都不构成门通过，也不得据此降级任一状态（`02-adjudication.md:127`）。

## 1. 现状证据：媒体链是死代码（只读，不改）

### 1.1 声明齐备，但启动点为零

| 事实 | 证据 | 结论 |
|---|---|---|
| 前台服务已在清单声明，类型 `mediaPlayback` | `android/app/src/main/AndroidManifest.xml:48-51`（:49 name、:51 type） | 声明 ≠ 启动 |
| `ensureStarted` 只有声明，无任何 Dart/Kotlin 调用点 | `MediaSessionHost.kt:204-210`；`android/app/src/main/kotlin` 内 grep 仅命中 :51（注释）与 :204（声明）；树内其他命中都是 Qt 源码 / 注释 / 文档（如 `Qt/src/AndroidWindow.cpp:79`、`Qt/src/AndroidMediaSession.h:7`、`docs/flutter-migration/01-slice.md:236`、`lib/domain/models/media_snapshot.dart:21,92`），不是 Flutter 侧调用点 | 零调用 |
| `install` 只有声明，无任何调用点 | `MediaSessionHost.kt:127-133`；`android/app/src/main/kotlin` 下 `grep -rn "\.install("` 为空 | 零调用 |
| 服务侧仅 `onCreate` 有 `startForeground` 降级 | `MediaPlaybackService.kt:104-110` | 服务自己活着才执行，而服务没人拉起 |
| `stopWithTask` 保持默认 false | 清单 :42-47 注释（无 `android:stopWithTask` 属性） | 滑掉任务不销毁服务（设计意图，尚无可观察对象） |

### 1.2 无 Dart 侧通道

| 事实 | 证据 |
|---|---|
| 文件自述"不含任何 MethodChannel，也不改 MainActivity" | `MediaSessionHost.kt:51-52` |
| `lib/platform/` 只有 `qt_platform_view.dart` 与 `update_service.dart`，无 `media_session.dart` | 目录直读 |
| 除本文件外，android / lib / test 三目录内 token `media_session` 零命中；`docs/flutter-migration` 内只有本文件因书写通道名而自命中 3 处（§1.2 两处 :48 与 :49、§2.1 通道名表行 :71）；仓库其他位置只有计划文档提及待建文件（`docs/superpowers/plans/2026-11-09-qt-to-flutter-parity-plan.md:558`） | grep |
| 现存唯一通道是平台视图控制/事件通道 | `lib/platform/qt_platform_view.dart:101-102`、`:105-106`；Kotlin 侧 `QtPlatformViewHost.kt:713` |

### 1.3 通知请求物理不可达

| 事实 | 证据 |
|---|---|
| 唯一请求实现：SDK<33 直接 return；进程级去重；找不到 Activity 只打日志 | `MediaSessionHost.kt:282-299`（:283、:286-288、:289-293） |
| 唯一调用者是零调用的 `ensureStarted` | `:208` |
| `install` 把上下文强制存成 `applicationContext` | `:127-133`，关键行 `:129` |
| `findActivity` 沿 `ContextWrapper.baseContext` 上溯，applicationContext 链上无 Activity | `:302-311` |

⇒ `DEDUP-35`（死代码）与 `DEDUP-38`（不可达）的静态判断成立。**成立的是"缺口存在"，不是"应当现在接根"**：接线需要宿主根，宿主由 T16 裁决。

## 2. DEDUP-35：媒体会话通道契约（待接线）

通道为**宿主无关的 Dart 侧 ABI**：名字与方法不随 T16 候选改变；实现方（Kotlin owner）可随裁决变化。

### 2.1 通道与方法

| 项 | 值 | 现状对照 |
|---|---|---|
| 通道名 | `rhine.music.database/media_session` | 不存在（§1.2） |
| Dart→Kotlin 方法 | `ensureStarted` / `update` / `stop` | `MediaSessionHost.kt:204` / `:229` / `:266` |
| Kotlin→Dart 回调（拟议） | `command`，参数 `action: String` | `install(dispatch)` 的 `commandSink`（`:127-133`）+ `enqueue`（`:139-142`） |

### 2.2 方法契约

| 方法 | 入参 | 语义 | 返回值 |
|---|---|---|---|
| `ensureStarted` | 无（Activity 由实现方从宿主取） | 幂等拉起前台服务；已起则直接返回 | `null` |
| `update` | map，字段见 2.3 | 全量覆盖当前媒体元数据与播放态；服务未起时为空操作 | `null` |
| `stop` | 无 | **清空播放**（playing=false、position=0、释放音频焦点），**不销毁服务** | `null` |

`stop` 的语义来自现状实现与注释：`MediaSessionHost.kt:262-271` 明写"服务与通知保持前台待机——这是应用保活的根"。

### 2.3 `update` 字段（与 Kotlin 形参一一对应）

| 字段 | Dart 类型 | Kotlin 形参 | 单位/约定 | 证据 |
|---|---|---|---|---|
| `playing` | `bool` | `playingNow` | 播放态 | `:229-259` |
| `position` | `int` | `position` | 毫秒；Dart int → Kotlin Long，实现方须按 Long 读取 | 同上 |
| `duration` | `int` | `duration` | 毫秒；**0 表示"播放已清空"**（应改走 `stop()`），不得读作"时长未知" | 同上 |
| `title` | `String` | `mediaTitle` | 空串表示无 | 同上 |
| `artist` | `String` | `mediaArtist` | 空串表示无 | 同上 |
| `album` | `String` | `mediaAlbum` | 空串表示无 | 同上 |
| `coverPath` | `String` | `mediaCoverPath` | 本地文件路径；空串表示无封面 | 同上 |

实现方须保留现状的"仅当路径变化才解码封面"行为（`:229-259`），否则每帧元数据更新都会重新解码位图。

时长为 0 与 title 为空的清空语义来自现状注释：`MediaSessionHost.kt:222-225`（title 为空或时长为 0 表示播放已清空，由调用方判定后改走 `stop()`），与 `Qt/src/PlatformAndroid.cpp:62-66` 的待机判据一致。

### 2.4 合法调用点（绑定）

| 允许 | 证据/对照 |
|---|---|
| Activity `onStart` / `onResume`（前台生命周期内） | Qt 在窗口配置期调用一次 `ensureStarted`：`Qt/src/AndroidWindow.cpp:79`（首帧前）；`:85-91` 在回到 active 时只重放 `applyWindowShape()` / `showFullScreen()`，**不含** `ensureStarted`，不得当作"回前台重拉服务"的证据 |
| Dart 侧仅当应用生命周期为 resumed 时发起 | `lib/app/lifecycle.dart:394-425`（active 分支才走端口） |

| 禁止 | 理由 |
|---|---|
| `Application.onCreate` / 任意 Service / 后台 isolate / 广播接收器 | Android 12+ 非前台启动前台服务抛 `ForegroundServiceStartNotAllowedException`（见 §6）；且通知请求拿不到 Activity（§1.3） |
| 后台上下文（后台线程不算"前台"，但 applicationContext 一定不算） | 同上 |

Qt 侧在每次元数据更新时也会再调一次 `ensureStarted`（`Qt/src/PlatformAndroid.cpp:62-72`，`:69` 调用、`:70-71` 更新），但该调用点仍处于活动窗口的绘制路径内；**不得**据此把 `ensureStarted` 挂到"任意一次元数据更新"上（Dart 侧可能在后台收到更新）。

### 2.5 反向命令契约（拟议）

| 项 | 值 | 现状来源 |
|---|---|---|
| 回调名 | `command` | — |
| 参数 | `action: String` | `drainPending` 的动作串（`:162-198`） |
| 取值 | `resume` / `pause` / `next` / `prev` / `rhine.media.SEEK:<ms>`（大写 `SEEK`） | 服务侧映射 `MediaPlaybackService.kt:118-125`（:123-125 拼 `ACTION_SEEK + ":" + position`）；动作常量 `MediaSessionHost.kt:70-74`（:74 `ACTION_SEEK = "rhine.media.SEEK"`）；Qt 同名前缀 `Qt/src/NativeApplication.cpp:26-27` |
| 线程 | 主线程（现状约定：所有入口与回调都在主线程，状态不加锁） | `MediaSessionHost.kt:54-56` |
| 丢帧语义 | 至多投递一次；异常记日志后继续 | `:162-198` |

### 2.6 状态

`ARCH_BLOCKED`（依赖 T16 宿主裁决；桥的接线 owner 属 T21，见 `02-adjudication.md:110` 的 `PRODUCTION WIRING` 行）。**本轮不得接根**：`lib/main.dart:3-5` 只有 `runApp(const MyApp())`，`MyApp` 仍是 `Flutter Demo` 计数器模板（`lib/main.dart:14`、`:33`），没有可挂载的根；此时接通道只能接在无人调用的死路径上。

## 3. DEDUP-37：返回键契约（待接线）

### 3.1 现状

| 事实 | 证据 |
|---|---|
| Flutter 清单无 `android:enableOnBackInvokedCallback` | `android/app/src/main/AndroidManifest.xml:16-28`（application 与 activity 均无该属性） |
| Qt 清单在 application 级声明为 true | `Qt/android/AndroidManifest.xml:64` |
| `MainActivity` 只有 5 行，无任何 back 处理 | `android/app/src/main/kotlin/rhine/music/database/MainActivity.kt`（共 5 行） |
| 平台视图控制通道只认两个 verb，其余 `notImplemented()` | `QtPlatformViewHost.kt:855-874`（:857 `refreshProbe`、:864 `flutterLifecycle`、:872 `else`） |
| Dart 侧唯一 `PopScope` 在同意页，且该页从未挂载 | `lib/ui/pages/consent_page.dart:375-378`；ConsentPage 仅被自身与测试引用 |

> 证据缺陷记录：`DEDUP-37` 的 files 列表把 `:855-874` 挂在 `NodeRuntimeHost.kt` 名下，但 `NodeRuntimeHost.kt` 仅 625 行，该区间不存在；真实 handler 在 `QtPlatformViewHost.kt:855-874`。本文件按真实位置引用。

### 3.2 规则 R1：IME 优先（IME-first）

返回键的第一消费者是输入法，不是导航栈：

1. 若 IME 可见 → 收起 IME，**消费掉本次返回**，不导航、不退出；
2. 否则进入下一步（同意守卫或导航）。

现状证据：树内**没有** IME-first 的实现，也没有可供核对的 Qt 输入委托源码——`QtInputDelegate.java` 未 vendored（树内命中均为注释：`QtPlatformViewHost.kt:134`、`:143-145`、`:401-402`、`:575-576`、`:942,948`、`lib/platform/qt_platform_view.dart:37,57,167,177,316`、`integration_test/slice_platformview_test.dart:437,749-764`）。`DEDUP-37` 引用的 `QtInputDelegate.java:524-528` 属**树内不可验证（E3）**，不得当作已核对事实；契约以此规则为目标，但**不声称 Qt 侧已如此实现**。

同源纪律的树内旁证：同意对话框用 `setCancelable(false)` + 显式 `setOnKeyListener` 吃掉返回键（`Qt/android/src/rhine/music/database/ConsentActivity.java:121`、`:131`、`:132-134`），即"返回键先由当前最上层消费者处置"。

### 3.3 规则 R2：同意守卫（consent guard）

| 层 | 行为 | 证据 |
|---|---|---|
| Qt（参照实现） | 未同意时吞掉返回键；已同意才走默认返回 | `ConsentActivity.java:158-164`（`:161` 仅 `isGranted` 时 `super.onBackPressed()`） |
| Dart（镜像，未挂载） | `canPop: widget.gate.backPressed()` | `lib/ui/pages/consent_page.dart:375-378` |
| Dart 真值表 | 未持久化 → `false`（不可 pop，页内消化）；已持久化 → `true`（交给宿主默认处理） | `lib/app/consent_gate.dart:582-587` |

### 3.4 规则 R3：业务页不得 `finish()`

`finish()/finishAffinity()` 只允许出现在"拒绝同意 → 退出应用"这一条路径（`ConsentActivity.java:126`）。业务页调用 `finish()` 会绕过 Flutter 导航栈，表现为"返回直接退到桌面"，属于第 7 节列出的假修复。

### 3.5 待裁决：back 的目标

| 方案 | 形态 | 依赖 |
|---|---|---|
| A. Flutter Navigator 拥有返回 | Activity 级 `OnBackInvokedCallback` 交给 Flutter 路由 | 需要真实根与路由表（当前无） |
| B. Qt 控制通道拥有返回 | 在 `QtPlatformViewHost.kt:855-874` 增 `back` verb，调用 Qt 返回 | 需 T16 确认宿主仍由 Qt 渲染 |

两案都必须排在 IME（R1）与同意守卫（R2）之后。**T16 未裁决前不得实现任一案**；清单里的 `enableOnBackInvokedCallback` 也不得先加——加了却没有 callback 会让系统按默认行为直接 finish。

### 3.6 状态

`ARCH_BLOCKED`（T16 决定 back 目标）。

## 4. DEDUP-38：通知权限契约（待接线）

### 4.1 契约

| 编号 | 规则 |
|---|---|
| AHC-N1 | 请求必须由**真实 Activity** 发起；`applicationContext` 永远拿不到 Activity，`findActivity` 会返回 null 并只打日志（`MediaSessionHost.kt:289-293`、`:302-311`）。 |
| AHC-N2 | 请求时机在**首次启动前台服务之前**；顺序为 request →（结果）→ start，参照 Qt `Qt/src/AndroidMediaSession.cpp:44-46`（`requestPermission(...).then(startService)`）。 |
| AHC-N3 | 拒绝**不阻塞**：通知不显示，MediaSession 与耳机键仍可用。清单注释与 Qt 注释同义（`android/app/src/main/AndroidManifest.xml:11-12`；`Qt/src/AndroidMediaSession.cpp:32-33`）。 |
| AHC-N4 | 进程内只请求一次（`permissionRequested`，`MediaSessionHost.kt:101`、`:286-288`）；用户拒绝后不再重复弹。 |
| AHC-N5 | SDK < 33 直接跳过（`:283-285`）。 |
| AHC-N6 | 请求失败或异常不得影响播放与媒体控制；只降级为无通知。 |

### 4.2 两种合法接线形态（择一，待 T16/T21）

1. `ensureStarted(Activity)`：由 Activity 生命周期调用，实现方从传入上下文取 Activity 并传给 `requestNotificationPermissionOnce`；
2. 独立 `requestNotifications(Activity)` 通道：Dart 根在首次启动服务前显式调用，成功/失败都不改播放路径。

### 4.3 已知偏差（记录，不修）

现状 `:208-209` 先请求、**不等待结果**就 `startForegroundService`：首启可能"服务已起、通知未授权"，此时通知不显示（不崩溃）。契约允许该行为（AHC-N3 非阻塞），但实现方须保证"用户授权后无需重启服务即可出现通知"，或明确接受"下次启动才出现"——二者择一写入实现卡，本文件不裁决。

### 4.4 状态

`ARCH_BLOCKED`（与 §2 同一条 T16 接线）。

## 5. DEDUP-39：双方向窗口形态契约（绑定裁决）

### 5.1 裁决（binding，不得回退）

| 编号 | 规则 |
|---|---|
| AHC-O1 | **不得锁横屏**：不得在清单写 `android:screenOrientation`，也不得在运行期固定单一方向。 |
| AHC-O2 | **不得恢复单方向**：不接受"只允许一个横屏方向"作为折中。 |
| AHC-O3 | **不采用** `android:resizeableActivity="false"`（Qt 的取舍见 `Qt/android/AndroidManifest.xml:67`，Flutter 不继承）。 |
| AHC-O4 | 方向与系统 UI 的权威在 **Dart 根**，由根在 `resumed` 时**重放**，不依赖"设置一次"。 |
| AHC-O5 | 几何数值归 A9（`portrait_bands` / `portrait_stage`）；本契约只写方向与系统 UI，不写任何尺寸公式。 |

### 5.2 现状

| 事实 | 证据 |
|---|---|
| Flutter 清单无 `screenOrientation`（现状符合 AHC-O1） | `AndroidManifest.xml:20-28` |
| 全树无 `SystemChrome` / `setPreferredOrientations` / `SystemUiOverlayStyle` 调用 | grep 零命中（仅 `qt_platform_view.dart:501` 的常量） |
| 常量类只声明数值，不产生行为 | `lib/platform/qt_platform_view.dart:493-507`（:495 方向 6、:498 窗口 flag、:501-502 immersive 位） |
| 该文件 :504-506 注释仍写"固定横屏 / 宿主切片必须自己保证横屏" | `qt_platform_view.dart:504-506` —— **与 5.1 裁决冲突，标记 SUPERSEDED；本卡不改**（见 §8 待办） |
| 生命周期已有重放入口，但端口无生产实现 | `lib/app/lifecycle.dart:394-425`（:408-409 调 `applyWindowShape()` / `showFullScreen()`）；`LifecyclePorts` 仅测试有 `_FakePorts`（`test/app/lifecycle_test.dart:6`） |
| `activityReattached()` 已有重放；旋转路径**无**重放入口 | `:449-450` 属 `activityReattached()`（Activity 重建 / 分屏返回）；`rotation()`（`:435-439`）不调用任何端口，注释 `:432` 明写 "No port is called"——旋转重放属**待新增** |

### 5.3 契约：根在 resumed 重放

| 步骤 | 必做 | 对照 |
|---|---|---|
| 1 | 允许四方向：`setPreferredOrientations` 传竖屏上下 + 横屏左右（或等价的 `DeviceOrientation` 全集） | Qt 允许两个横屏方向（`Qt/android/AndroidManifest.xml:106-111` 注释），本契约在其上追加竖屏 |
| 2 | 进入沉浸：`setEnabledSystemUIMode(SystemUiMode.immersiveSticky)`，与 Qt 的 `kImmersiveSticky` 位等价（`Qt/src/AndroidWindow.cpp:22`） | Qt 在 :25-51 一次 + :85-91 重放 |
| 3 | 首次在前台时执行一次 | `AndroidWindow.cpp:81-82`（首帧前 apply + 全屏） |
| 4 | **每次回到 active 重放** | `AndroidWindow.cpp:85-91`（`ApplicationActive` 分支） |
| 5 | 旋转后重放（**待新增**） | 现状 `rotation()` 不调端口（`lifecycle.dart:435-439`）；`:449-450` 是 `activityReattached()`，不得当作旋转调用点 |

**为什么必须重放**：Qt 注释写明进程被回收后重建的窗口是竖屏的（`Qt/src/AndroidWindow.cpp:83-84`），Flutter 侧的 Activity 重建同理（清单 `configChanges` 含 `orientation|screenSize`，`AndroidManifest.xml:26`，旋转不重建 Activity，但进程恢复会重建）。

### 5.4 状态

`ARCH_BLOCKED_PENDING_T16` + `LAYOUT_DUAL_ORIENTATION`。**不得**读作"横屏可以删掉"：横屏舞台仍是已冻结契约（`docs/flutter-migration/contracts/layout.md` §1），本裁决只追加竖屏方向，不替换横屏。

## 6. DEDUP-40：前台服务启动守卫契约（只记录，不实现）

### 6.1 现状

| 事实 | 证据 |
|---|---|
| `startForegroundServiceCompat` 直接调用，无 try/catch、无前台判定 | `MediaSessionHost.kt:213-220`（:216 `startForegroundService`） |
| 服务侧只有 `onCreate` 的 `startForeground` 降级（`catch (e: Exception) { stopSelf() }`） | `MediaPlaybackService.kt:104-110` |
| 启动前的权限/上下文缺失会让异常从 `ensureStarted` 抛出 | 同上 + §4.1 |

### 6.2 契约

| 编号 | 规则 |
|---|---|
| AHC-F1 | 合法调用点同 §2.4：仅 Activity `onStart/onResume` 或 Dart 侧 `resumed`。 |
| AHC-F2 | 必须捕获 `ForegroundServiceStartNotAllowedException`（API 31+）与 `IllegalStateException`：记日志后**降级**，不得崩溃。 |
| AHC-F3 | 降级语义：无前台服务、无通知；播放控制与媒体会话在应用内仍可用（与 `MediaPlaybackService.kt:104-105` 的降级注释一致）。 |
| AHC-F4 | 不做重试风暴；唯一允许的重试时机是"下一次 resumed"。 |
| AHC-F5 | 通知请求失败（§4）与服务启动失败（§6）是两件事，不得互相吞并异常。 |

### 6.3 归属与状态

实现归 A21（给 `startForegroundServiceCompat` 加 guard）。本文件**不重复实现**，也不预判其代码形态。A21 commit 合入前：`PENDING_A21_MERGE`；合入后 45 集群记 `CLOSED_STATIC`（静态闭合：代码存在且调用点受限；**不是**运行验证）。

## 7. 禁止的假修复

| 伪修复 | 为什么是假的 | 后果 |
|---|---|---|
| 在无根 / 无 T16 时接 `MethodChannel` 并宣称闭合 | 通道两侧都不在真实生命周期上：Dart 根是 counter 模板（`lib/main.dart`），Kotlin 侧无 Activity 调用点 | 静态"有代码"，运行时零调用，等于把死代码换成两条死代码 |
| 把 `ensureStarted` 挂到 `Application.onCreate` | 非前台启动前台服务在 Android 12+ 抛 `ForegroundServiceStartNotAllowedException`（`MediaSessionHost.kt:213-220` 无 guard） | 冷启动即崩或被系统降级 |
| 锁横屏（清单 `sensorLandscape` 或运行期固定 6） | 违反 5.1 裁决；用户要求竖屏响应式 | 竖屏不可用，且与 A9 几何冲突 |
| 清单补 `screenOrientation` 冒充"窗口形态已对齐" | 只改声明，不改 Dart 根的重放；进程恢复后仍回竖屏（`AndroidWindow.cpp:83-84` 同源问题） | 首帧正确、恢复后错 |
| 无 Activity 上下文请求通知 | `findActivity` 必为 null，只打日志（`:289-293`） | 永远不弹权限框，看似"实现过" |
| 用 `ours`/`theirs` 掩盖冲突 | 冲突双方对"谁拥有返回键/方向"的假设不同，机械取舍会静默丢一边 | 语义回归，且无法从 diff 看出 |

## 8. 未执行、未取证与待办

**NOT EXECUTED**：本卡未运行任何 `flutter test`、`dart test`、`build`、`analyze`、`run`、Gradle、adb、Qt 构建、`pub get`、formatter、generator 或项目脚本；未安装/未启动 APK；未观察任何设备行为。因此本文件**不是**任何门通过的证据。

| 项 | 状态 | 说明 |
|---|---|---|
| 通知是否实际出现 | `DEVICE_BLOCKED` | 需真机授权后观察 |
| IME-first 返回行为 | `DEVICE_BLOCKED` | 且 Qt 参照实现树内不可验证（E3） |
| 旋转/进程恢复后的方向重放 | `DEVICE_BLOCKED` | 需真机旋转与低内存重建 |
| 后台调用 `startForegroundService` 的系统异常 | `DEVICE_BLOCKED` | 需 Android 12+ 真机 |
| `qt_platform_view.dart:504-506` 的 SUPERSEDED 注释清理 | 待办（后续卡） | 本卡禁改产品源码 |
| `MainActivity` 的 `OnBackInvokedCallback` 接线 | 待办（T16 后） | 目标未裁决，见 §3.5 |
| 根 widget 与 `SystemChrome` 重放 | 待办（T16 后） | 当前 `lib/main.dart` 为模板 |

## 9. 45 集群映射建议（只建议，不改 OPS78 控制面）

汇总报告的 `dedupedClusters` 为 45（`.agents/parity-20261109/reports/OPS78-FINAL-DEDUP.json:315`）；注意 `DEDUP-45` 是另一个集群（:1306），与本节的"45 个集群"不是同一概念。**本卡不改写 OPS78 的任何控制面或报告**，以下仅为落图建议：

| 集群 | 建议状态 | 附注 | 依据 | 解除条件 |
|---|---|---|---|---|
| `DEDUP-35` | `ARCH_BLOCKED` | 等 T16 + T21 桥 owner | §1、§2 | ADR 已裁决 且 同切片实测 |
| `DEDUP-37` | `ARCH_BLOCKED` | 等 T16 定 back 目标 | §3 | 同上 |
| `DEDUP-38` | `ARCH_BLOCKED` | 与 35 同一接线 | §4 | 同上 |
| `DEDUP-39` | `ARCH_BLOCKED` | `ARCH_BLOCKED_PENDING_T16` + `LAYOUT_DUAL_ORIENTATION` | §5 | ADR 已裁决 且 同切片实测（含竖屏几何） |
| `DEDUP-40` | `PENDING_A21_MERGE` → 合入后 `CLOSED_STATIC` | 静态闭合，非运行验证 | §6、A21 报告 | A21 commit 合入 |

**不得**把上述任何一条记为已闭合、已修复或已通过；`CLOSED_STATIC` 只表示"静态缺口被代码补齐且调用点受限"，真机行为仍是 `DEVICE_BLOCKED`。本卡不覆盖 `DEDUP-36`，其状态不得由本文件推断。

## 10. 证据索引

| 事实 | 文件:行 |
|---|---|
| 服务声明、类型、exported | `android/app/src/main/AndroidManifest.xml:48-51` |
| 无 enableOnBackInvokedCallback（application/activity） | `android/app/src/main/AndroidManifest.xml:16-28` |
| POST_NOTIFICATIONS 被拒不阻塞 | `android/app/src/main/AndroidManifest.xml:11-12` |
| configChanges 含 orientation/screenSize | `android/app/src/main/AndroidManifest.xml:26` |
| MainActivity 仅 5 行 | `android/app/src/main/kotlin/rhine/music/database/MainActivity.kt:1-5` |
| 门面自述、无 MethodChannel | `MediaSessionHost.kt:51-52` |
| install 存 applicationContext | `MediaSessionHost.kt:127-133`（:129） |
| ensureStarted 零调用 | `MediaSessionHost.kt:204-210` |
| 无 guard 的前台服务启动 | `MediaSessionHost.kt:213-220` |
| update 形参与单位 | `MediaSessionHost.kt:229-259` |
| stop 保持前台待机 | `MediaSessionHost.kt:262-271` |
| 通知请求实现与 null 分支 | `MediaSessionHost.kt:282-299` |
| findActivity 上溯 | `MediaSessionHost.kt:302-311` |
| enqueue / drainPending | `MediaSessionHost.kt:139-142`、`:162-198` |
| 服务 onCreate 的 startForeground 降级 | `MediaPlaybackService.kt:104-110` |
| ACTION_* → 动作串（含 `rhine.media.SEEK:<ms>`） | `MediaPlaybackService.kt:118-125`；常量 `MediaSessionHost.kt:70-74`（:74）；Qt 同前缀 `Qt/src/NativeApplication.cpp:26-27` |
| update 的 0 值清空语义 | `MediaSessionHost.kt:222-225` |
| startForeground 类型分支 | `MediaPlaybackService.kt:331-341` |
| 控制通道只认两 verb | `QtPlatformViewHost.kt:855-874` |
| Qt 通道名与平台视图名 | `lib/platform/qt_platform_view.dart:98`、`:101-102`、`:105-106` |
| 方向/immersive 常量与"固定横屏"注释 | `lib/platform/qt_platform_view.dart:493-507` |
| 生命周期重放入口（resumed / Activity 重建） | `lib/app/lifecycle.dart:394-425`、`:449-450`；`rotation()` 无端口调用（`:435-439`） |
| 同意页 PopScope（未挂载） | `lib/ui/pages/consent_page.dart:375-378` |
| backPressed 真值表 | `lib/app/consent_gate.dart:582-587` |
| Qt 首帧前 ensureStarted + applyWindowShape + 全屏 | `Qt/src/AndroidWindow.cpp:79`、`:81-82` |
| Qt 回前台只重放窗口形态（不含 `ensureStarted`） | `Qt/src/AndroidWindow.cpp:85-91`（重建回竖屏注释 :83-84） |
| Qt 方向旗标与 immersive 位 | `Qt/src/AndroidWindow.cpp:16`、`:18`、`:22`、`:25-51` |
| Qt 通知请求后启动（拒绝也启动） | `Qt/src/AndroidMediaSession.cpp:32-47` |
| Qt 元数据更新时 ensureStarted | `Qt/src/PlatformAndroid.cpp:62-72` |
| Qt 清单 enableOnBackInvokedCallback / resizeableActivity | `Qt/android/AndroidManifest.xml:64`、`:67` |
| Qt sensorLandscape（两个 activity） | `Qt/android/AndroidManifest.xml:89`、`:103`（注释 :106-111） |
| 同意对话框吃返回键 | `Qt/android/src/rhine/music/database/ConsentActivity.java:121`、`:131`、`:132-134` |
| 同意 Activity 的返回守卫 | `ConsentActivity.java:158-164` |
| 拒绝同意的唯一退出路径 | `ConsentActivity.java:126` |
| T16 状态与门措辞 | `docs/flutter-migration/02-adjudication.md:79`、`:110`、`:117-127` |
