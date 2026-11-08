# Flutter 集成台账（worktree: .agents/worktrees/flutter-integration）

> 记录者：最终整合协调者（单一只读整合角色）。本文件只记录**集成事实**，不含验收结论；本阶段**未启动任何 validation**。

## 0. 快照

- 集成基线分支：`flutter-integration`（HEAD 见下），起点 `a2787ef`，本轮整合范围 `af893ff~1..HEAD` = 80 个提交。
- 快照时刻 HEAD：`416b7d1`（`fix(data): 版本门按值拒收字符串与非整数`）。
- 模块 tip（快照时刻）：M0 `e219051`、M0.5 `962199b`、M1 `e497df9`、M2 `0c3a575`、M3 `c5d45d3`、M4 `cc0a5ff`、M5 `b680076`、M6 `e112826`、config `d69283b`、app-entry `678ccd3`。
- 保留区（app finalizer 所有，未触碰）：`lib/main.dart`、`lib/app/**`。

## 1. 约束与口径

1. 禁止 `git reset`/`clean`/`checkout`/`add -A`；所有落盘均为**标题一致的 title-only 提交**，只含源提交自身路径。
2. 判定"补丁是否已在"用三层证据，任一为真即跳过：
   - `git merge-base --is-ancestor <src> HEAD`；
   - `git cherry HEAD <branch>` 的 `-` 行（patch-id 命中）；
   - 临时 index 三方 apply：`git read-tree HEAD`（GIT_INDEX_FILE 指向临时文件）+ `git apply --cached --3way` + `git write-tree` 与 `HEAD^{tree}` 相等。
3. 落盘每笔提交后校验：变更路径集合等于源提交、`git patch-id --stable` 与源相等。
4. 遇真实冲突即停该分支（BLOCK-CONFLICT），不回滚、不手工混编、不 abort（abort 会重置同一 worktree 中他人的未暂存改动）。
5. 只有 `git status --porcelain -- <paths>` 为空的提交才落盘；脏路径一律 BLOCK-DIRTY 并重试。
6. 未执行任何 flutter/dart/pub/build/test/analyze/gradle/adb/device 命令。

## 2. 阶段整合明细

说明：`src` 为源模块提交，`dst` 为集成分支对应提交；`patch-id(16)` 前 16 位。

| stage | src | dst | subject | files | patch-id(16) |
|---|---|---|---|---|---|
| M0 | e3590f7 | 789031b | fix(android): 收紧 nodehost 失败路径的日志与回滚顺序 | 1 | d534829b21f81f07 |
| M0 | d94a536 | 9c4a56a | docs(android): 校正 NodeHost 通道重绑定注释 | 1 | 02c7f9b3d7a07f37 |
| M0 | 3d2b40b | 32d94e9 | docs(android): 更新 M0 原生检查清单与 release 渲染结论 | 1 | ac054e0baa77ff41 |
| M0 | 935ce51 | 9a4e501 | fix(android): 对齐 bundle gate 与运行时的路径规则 | 1 | 8564ae7a2bbf67e8 |
| M0 | f299bc2 | 2f7264a | fix(android): 修正 NodeHost 重试与参数类型边界 | 4 | 0850801c5fcd2192 |
| M0 | 4205ecd | cf8bb94 | docs: 校正 M0 门禁状态并补全阶段提交 | 1 | 0e712c489a194423 |
| M0 | 5278a00 | 3349e21 | docs: 补充 M0 未决门禁与跨端契约 | 1 | ca31a551b1d06d5c |
| M0 | c5a9a8f | 2ec8c77 | docs: 更新 M0 JVM 单测计数 | 1 | d6a9daa227bb3571 |
| M0 | 774310c | ee53d9c | docs: 补充 M0 结论与 start 消息契约 | 1 | c33ce397d6b51e07 |
| M0 | 6073871 | bc06ca0 | fix(android): 修正 edge-to-edge 时序与系统栏透明 | 3 | ace094e0aa3be609 |
| M0 | 94b81b2 | 1a6f539 | docs(android): 修正 attach 与配置变更注释 | 2 | 59bf929b54b6a71f |
| M0 | 968c69d | eeaba67 | docs(android): 修正 edge-to-edge 的清单状态 | 1 | 3494e8b81f24b821 |
| M0 | 896a5dc | c4a5f93 | fix(android): 隔离 bundle 暂存目录并加固解压缓存 | 2 | e83cececee4da848 |
| M0 | 65a8137 | fb2e3d3 | fix(android): 区分 16 KB 检查的工具缺失与产物不合格 | 1 | a30d773bc585ebb0 |
| M0 | 80be9fe | 8193213 | fix(android): 保留崩溃回退目录并显式忽略构建产物 | 2 | cc4c4fc6d5d443f5 |
| M0 | 8d2d7ad | cada587 | docs: 补齐 M0 检查清单的提交与设备边界 | 1 | 6c7ecb960916760c |
| M0 | e219051 | bca1cef | docs: 消除 M0 清单的自相矛盾与陈旧措辞 | 1 | ae45a0fdf96cd567 |
| M0.5 | c2c9f0b | 2ead601 | fix(scene): serialize scene loads and resolve viewports | 7 | 7bcd787d1776868f |
| M1 | 257fd7a | 25d0672 | feat(bridge): 硬化桥接协议、请求治理与重启看护 | 11 | e9e3b404f18c858a |
| M1 | e497df9 | 585e20b | test(data): 播放历史迁移只接受 song 与安全标识 | 1 | e545e97070366259 |
| M2 | b2cc4d3 | af893ff | fix(ui): 加固旋转回填的空测量判据 | 1 | 190d3e4fe6eb6981 |
| M2 | 5c3ca51 | 2177002 | fix(ui): 以注解区域作为系统栏唯一来源 | 4 | a74ce34e28a140e0 |
| M2 | 4825969 | b66785b | fix(ui): 让弹层直接监听控制器并以按键链处理返回 | 2 | 4d514c6e1c545d00 |
| M2 | ba11bc8 | 2368bcf | fix(ui): 旋转回填按分区重试并收敛预算 | 3 | c3d1913dc7fe7df0 |
| M2 | 0c3a575 | 62a847f | fix(ui): 页面过渡改用单曲线并加固几何令牌校验 | 2 | 638eeebd67ad7743 |
| M3 | 0a85b93 | 51944e7 | fix(accounts): 统一限流文案与刷新语义并收敛通用错误 | 5 | c7b656cb1c945c9c |
| M3 | f3f9f52 | ea1a7cc | fix(search): 收紧输入校验与失败恢复 | 5 | 482cf256b144b921 |
| M3 | 7ff03f1 | e227884 | test(library): 覆盖歌单创建改名删除与曲目移除 | 1 | 6b718b02c4b6fb01 |
| M3 | cd1566a | d9e7cde | fix(accounts): 串行化账号缓存变更以避免迟到写入覆盖退出 | 4 | 57b16275e473081b |
| M3 | 0d3a282 | 98dee13 | fix(library): 修复加载入口与跨账号写入竞态 | 3 | de7c3574c80e9ac6 |
| M3 | 03ced17 | f374003 | fix(library): 对齐平台栏目与默认排序 | 4 | f861f7d661a8d3a2 |
| M3 | 8964854 | 6679970 | fix(library): 正确归属塞壬本地歌单 | 1 | 6c437e95e176290c |
| M3 | c5d45d3 | 357dcc4 | fix(search): 修复取消态与失败分类并补齐重试入口 | 5 | 049486dff4317de9 |
| M4 | b03b47e | ec4ec30 | fix(queue): 补全平台只由当前曲或显式参数决定 | 1 | 0fe340876306e511 |
| M4 | a3f5652 | e2c17fe | fix(playback): 修正降级断言并拒绝吞掉非音乐错误 | 2 | 470c9c09d55f3f01 |
| M4 | ba95be1 | 11d8cc1 | fix(queue): 修正无选中行时环形预取的容量边界 | 3 | 6c358a2a6a72e030 |
| M4 | 3fe9de5 | 1a9558b | fix(playback): 对齐试听终点、音质映射与恢复意图 | 2 | 2019229e740d3c8e |
| M4 | fc28e20 | 3a465a1 | feat(lyrics): 支持将单曲偏移提升为全局 | 3 | 7e8974c8ba3e3779 |
| M4 | ffe5e9d | 03e57be | fix(queue): 空闲取消不再改写镜像与待落位身份 | 2 | 82cc2e235fa2d8e1 |
| M4 | 4fea68a | f485ec6 | test(queue): 补全单圈环形预取的当前行排除用例 | 1 | 89d2ee97167e7d9e |
| M4 | 124ad27 | da9f7ab | test(playback): 覆盖试听回退与解析异常提示 | 1 | c8dc55630fb3c22e |
| M4 | 45d5de5 | 38982ba | fix(queue): 恢复历史写入对 Track 对象的清洗 | 2 | a5d634fa633e367f |
| M4 | f39fb7b | df38013 | fix(queue): 以监听者集合隔离共享队列销毁 | 4 | b944d70c7dc00644 |
| M4 | bc37f47 | 70f7ef7 | test(playback): 覆盖平台档位映射与 level 音质 | 1 | 1f7d5f474bf2e65e |
| M5 | 863a98e | 3bc1aed | fix(content): 修正目录加载初值与封面背面键冲突 | 2 | 1895c95d4c00bda0 |
| M5 | a9fa733 | f189b81 | feat(content): 完善封面手势边界与初始化行为 | 4 | bab6aa57417ac541 |
| M5 | bca850d | 2178508 | fix(settings): 加固控制器加载、退出与恢复默认 | 4 | b82b8c641ea9cd45 |
| M5 | b680076 | 7387bab | fix(content): 修复本地收藏排序、并发写与读失败覆盖 | 6 | 9b44b2f4a8240f50 |
| M6 | b04e3af | 8ffd60f | docs(m6): 修复复审的空结果重试与清单映射 | 9 | 325b48899c51a2dc |
| M6 | a78f273 | 8cb32c9 | docs(m6): 收敛覆盖索引与阻塞口径 | 1 | 8006b8703e520fb6 |
| M6 | e112826 | bc583d1 | docs(m6): 补强 C-08/C-09/C-10 覆盖项 | 1 | b8c82d7b5bff98a0 |
| ? | — | 39af1bc | docs: 合入配置与资产报告修订链 | 1 | fcf98ec5d3af67c8 |
| ? | — | 5f2441f | fix(domain): 明确旧档车道归一语义 | 2 | 1b521a7c2abdaa95 |
| ? | — | fd268e4 | fix(android): 校验 libnode 指纹并加固 bundle 资源与 16KB 检查 | 4 | 580456991fbaa556 |
| ? | — | e7ad51b | docs: 修正 M0 检查清单中的 16KB 与 attach 结论 | 1 | 53fafcb1678982b7 |
| ? | — | f095fb8 | fix(android): 拒绝非整数端口入参 | 1 | 6beb88932ddc61bb |
| ? | — | 46da094 | feat(content): 合入塞壬本地收藏与详情分页排序修正 | 19 | 991ee8ff63bac128 |
| ? | — | cd38182 | fix(accounts): 加固退出重置并保证切换以最后一次选择为准 | 8 |  |
| ? | — | 18a7845 | feat(library): 接入歌单管理界面与本地收藏 | 7 | 41d2876f9bb8332c |
| ? | — | 44eba5b | fix(queue): 合入补全平台判定与仅 ID 快照落位 | 3 | 7ac5b0743dcc553d |
| ? | — | 451a101 | feat(lyrics): 合入 LRC/YRC/KRC 解析与来源回退保护 | 5 | cacc817ebcc0de34 |
| ? | — | 2792aa4 | fix(test): 修正曲目夹具来源参数类型 | 3 | ce6c285499f37df5 |
| ? | — | e8e902d | docs: 按交叉审查收口 minSdk 权限 环境验收与提交 SHA | 1 |  |
| ? | — | 1ce1b53 | fix(scene): 修正滚轮半径方向与非法缩放基线重同步 | 2 | 4fc0b40cecc2c73b |
| ? | — | 636db7f | docs(scene): 记录场景 DTO 不迁移决定 | 1 | 34f113b7533d6f58 |
| ? | — | cc68833 | docs: 补全 M0 提交记录与 Activity 重建说明 | 1 | f4d1b2891605bf36 |
| ? | — | 8d3c7bd | fix(accounts): 回滚取消登录的迟到缓存并修正测试视口 | 3 | c26c78a1825cfeb1 |
| ? | — | 1eb99b9 | feat(app): 对齐 NodeHost 契约并显式声明未接入能力 | 6 | 1318bed71a2523cb |
| ? | — | 26cff61 | fix(data): 拒收非有限版本号避免误判整档损坏 | 2 | 971333c4bcd24314 |
| ? | — | 4fbc4d9 | refactor(settings): 复用播放层音质档位类型 | 1 | 9ecf9fa92756570e |
| ? | — | aed3e3f | docs(android): 记录 bundle 暂存与 16KB 检查状态 | 1 | 091d47a12caec143 |
| ? | — | add91d6 | fix(ui): 让键盘避让从外壳作用域读取真实偏移 | 4 | 90e4c3b63828baed |
| ? | — | fae8307 | feat(app): 桥接接线口径改由组合根持有的通道提供 | 3 | 9ea0fc1ad33144c7 |
| ? | — | 0311c72 | fix(lyrics): 对齐正向偏移公式并保留最新缓存 | 4 |  |
| ? | — | 6c38ff8 | fix(playback): 播放结束与试听终点清除播放意图 | 2 | ead5ebaa00ef9938 |
| ? | — | 683561e | fix(discover): 修复猜你喜欢缺失、地区栏丢失与页面自举 | 9 |  |
| ? | — | 9974ddd | docs(domain): 限定车道归一语义的适用范围 | 1 | 6add3f7a41a53d18 |
| ? | — | 18bb68d | fix(lyrics): 修复解析器编译与词级时间语义 | 2 | 42cfab0959ca7845 |
| ? | — | 416b7d1 | fix(data): 版本门按值拒收字符串与非整数 | 2 | 66923d1699efc39d |
| ? | — | 05b6b1e | fix(data): 补齐历史迁移校验与凭据恢复分类 | 3 |  |

## 3. 跳过（内容已在 HEAD，形态不同）

| 源提交 | 判定依据 | 说明 |
|---|---|---|
| M3 `23c0163` 建立能力模型与分页状态 / `57a3d50` 红心与歌单乐观写入回滚 | 内容由 squash `570c0b5` 带入（10 文件 2412 行）；domain blob 全等（165959e8 / 8b696db6 / a2cf03c1 / 5795384f / 91e9c140 / 8d697c06 / 9994aac4），`library_controller.dart` 27b46b14 与 `fakes.dart` 6dfc563c 全等 | HEAD 版为严格超集（+107 行：`library_limits` 导入、`_writeScope` 写作用域守卫、`_needsLogin`、`canLoadMore`、`creatorId` 本地集合归属、删除后 section/pages/openPlaylist 重置、`_status()` 的 `_disposed` 守卫） |
| M0.5 `d073fe9` / `eb7418e` | squash `2ba0fef` 带入；`scene.dart` 内容与 eb7418e 完全一致（含 `export 'scene_input.dart'`） | 文档侧 HEAD 为更新版 |
| M5 `70e2db0` | squash `46da094` 带入；6 个 `lib/features/content/collections/*.dart` blob 全等 | 预检报 "and index mismatch" 是 1:1 patch-id 对多源 squash 的正常形态 |
| M4 分支边界（`44eba5b` queue / `451a101` lyrics） | boundary 即 tip，`nothing to integrate` | 内容已由并发执行体 squash 提前带入 |
| M4 `ae184ec` 对齐正向偏移公式 | 并发执行体以 `0311c72` 落地；`lib/domain/models/lyrics.dart` ddd3057、`lyrics_controller.dart` 74200d1、`lyrics_cache_test.dart` 80df7bd 与源 blob 全等 | 仅 `test/domain/models_test.dart` 不同（源 eae9927 / HEAD 862218b），M4 评审确认该回归用例未丢失 |
| M2 `a7b7bd1` / `0145e83` | 首次 BLOCK-DIRTY（并发执行体暂存 `rhine_breakpoints.dart`、`rhine_keyboard_auto_scroll.dart`） | 之后由该执行体自行提交，边界前移后转为已存在 |
| app-entry `b5b2785` / `678ccd3` | 仅 `lib/bootstrap/**` 与 `test/bootstrap/**` | 不在本次模块清单内且属 app 侧，整支跳过并记录 |

## 4. 阻塞冲突（未合入，需人工裁决）

### 4.1 `962199b` fix(scene): close M0.5 static contract gaps（M0.5）

- 父 `c2c9f0b`，8 文件 +364/−71，patch-id `b19813ff`，在 HEAD 无对应。
- 冲突文件恰好 2 个：`lib/scene/scene_input.dart`、`test/scene/scene_input_test.dart`（旧式 `git merge-tree c2c9f0b HEAD 962199b` 亦确认）。其余 6 文件可自动应用。
- 冲突性质：HEAD 侧 `scene_input.dart:154` 保留 `1ce1b53` 的 `radiusFactorForWheelDelta`（`delta < 0 ? scale : 1/scale`），962199b 直接删除该 helper 并改为"触点数量变化首帧一律丢帧 + `_needsBaseline`"路线。
- 取 theirs 的影响面：丢失 `radiusFactorForWheelDelta`、`wheelZoomBase/Exponent/Scale`（:116-118）、`maxPanStageFraction`（:131），`maxPitch` 由 getter 变 `const`，`map()` 新增 `pointerCount < 0` 与 `!dx.isFinite` 校验，新增 `clampPanDistance`。`git grep -nE 'scene_input|SceneInput' HEAD -- lib/app lib/main.dart` **零命中** → 无跨模块断裂。
- 未合入原因：按"遇冲突即停"策略，未手工混编。建议裁决：整体取 theirs，提交信息注明 `supersedes 1ce1b53 wheel helper`，并保留两条不变量（非法 scale 不得把基线重置成 1.0；滚轮半径方向 `delta < 0 ? scale : 1/scale`，出处 Qt `NativeViewer.cpp:184-185`）。

### 4.2 `c3f4e61` fix(data): 对齐 Qt 偏好键与发现/登录适配（M1）

- 14 文件，patch-id `e3ea174b` 在 HEAD 无对应。逐路径 blob 比对：2 个 SAME（`credential_store.dart`、`gateway_account_repository.dart`），12 个 DIFF。
- **是真内容缺口**（HEAD 未含）：`lib/data/settings_store.dart:14/16/18` 默认值 `alternateSource true → false`、`theme 'system' → 'light'`、`startupAnimation true → false`；`keyLocalCover` 由 `local-cover-cache` 改为 `local-cover-cache-enabled`；`alternateSource` 读取判定由 `!= 'off'` 改为 `== 'on'`。另涉 `cache_store`(13 行)、`history_store`(3)、`gateway_repositories`(50)、`session_store`(12)、`discover_repository`(7)、`library_repository`(12) 与 5 个 test。
- 未合入原因：三方预检在部分文件冲突（该提交基线早于 HEAD 的 data 层重构）。

### 4.3 `47a676a` fix(domain): 同步会话浏览字段与失败分类（M1）

- 6 文件；冲突于 `lib/domain/domain.dart` 与 `lib/domain/models/session.dart`。
- 定性：**基线陈旧**。它重新加入 `export 'scene_backend.dart'`、`export 'models/detail_result.dart'`、`export 'repositories/repositories.dart'`（HEAD 已由 `7507cdf` 收敛到 `lib/scene/scene.dart` 单一导出面），且 `selectedLane` 为 `int`（HEAD 已是 `String` + `_laneKey` 兼容旧档），并缺 `newSongArea`。
- 其独有真内容仅 2 处，属**小型语义补丁**：
  1. `static const Object _unset = Object();` + `copyWith({Object? current = _unset})`，区分"未传 current"与"显式清空 current"（HEAD 的 `SessionSnapshot` 无此 sentinel）；
  2. `fromJson` 对 current 的 provider 一致性守卫 `rawCurrent != null && rawCurrent.provider == provider.wire ? rawCurrent : null`。

## 5. 静态契约冲突（需人工确认，均未在本轮改动）

| # | 位置 | 现象 | 建议 |
|---|---|---|---|
| C1 | `docs/scene/M0.5-3d-gate.md:99` | G0.5-P2 仍写"`pubspec.yaml` 注册 `Assets/android-3d/**` = BLOCKED / 当前未注册"，而 `pubspec.yaml:85-88` 已注册 4 个资产；962199b 也未改该行 | 拆为"资产注册（已达成）"与"引擎依赖（P5 BLOCKED）"两行 |
| C2 | `docs/scene/reviews/eb7418e.md` | 仅存在于 962199b，HEAD 无 | 随 4.1 一并合入 |
| C3 | `lib/domain/repositories/lyrics_repository.dart:7` vs `lib/features/lyrics/lyrics_repository.dart:7` | `LyricsRepository` 同名双定义 | 二者择一或改名 |
| C4 | `lib/scene/scene_backend.dart`（源）vs `lib/scene/scene.dart` | M4 tip `cc0a5ff` 仍带 `lib/domain/scene_backend.dart`（119 行）与 `test/domain/scene_and_update_test.dart`，整支合并会与 `lib/scene/scene.dart` 撞名 | 后续整支合并前先删该文件（本轮按提交粒度整合未受影响） |
| C5 | `pubspec.yaml:48-54` | 7 个依赖写 `any`，`pub get --enforce-lockfile` 必失败；音频栈（just_audio/audio_service/audio_session）实际未接线 | 由 config owner 批准并重生成 lock |
| C6 | `lib/app/node_host_bridge.dart` | `ephemeralPort = 0` 与原生 `1..65535` 校验冲突（app 侧，未触碰） | 交 app finalizer |

## 6. 独立只读评审（ginka / deepseek-v4.1-flash / reasoning=max）

| 阶段 | agent | 结论 | 要点 |
|---|---|---|---|
| M0 | eecd1df8 | **PASS** | 22/22 patch-id 等价且 `diff <(git diff src^ src) <(git diff dst^ dst)` 逐字节相同；22 个 dst 路径并集无 `lib/`、无 `main.dart`；minor：QualityOption 双定义（已被 HEAD `4fbc4d9` 消解）、checklist 列源 SHA、`ephemeralPort=0` |
| M0.5 | 7f09c0c9 | **FAIL** | 唯一 blocker = 4.1 未合入；major：C1 文档陈述矛盾、`scene_input.dart` 双路线冲突；已以符号表证明"整体取 theirs 无跨模块断裂" |
| M1 | 584cee6e | **PASS-WITH-NOTES** | tip 非祖先但 5 笔 patch-id 全在 HEAD 且 `git diff a062cef cc35339d -- lib/domain test/domain` 为空；21 个 domain 文件中 17 个 blob 相同；minor：`LyricsRepository` 双定义、tip 的 `m1_gate_test.dart` 不可编译（HEAD `3273e97` 已修） |
| M2 | 18046c67 | **PASS-WITH-NOTES** | 9/9 patch-id；`git diff b2cc4d3 af893ff -- lib/ui test/ui docs/M2-UI-SHELL.md` 为空；23 文件、对保留区命中 0；8 minor（`rhine_shell_controller.dart:3` 反向依赖、`rhine_modal_layer.dart:57-62` 违反 `rhine_transitions.dart:22-24` 规则、`rhine_transitions.dart:7` 拼写、`rhine_confirm.dart:103-104/114-115` 缩进、`rhine_shell.dart:340`/`rhine_keyboard_auto_scroll.dart:126` 未 await、`rhine_modal_layer.dart:15/209-212` 焦点陷阱文案与实现不符、`:79-83` 隐式 body 收缩契约） |
| M3 | 043aae85 | **PASS-WITH-NOTES** | 7/7 patch-id 全等 + 路径集合与逐文件 blob 全等；无 blocker；blocked 项 23c0163/57a3d50 由 `570c0b5` 承载的判断被逐 blob 复核确认；minor：`session_controller.dart:43` 冗余 cast、`library_limits.dart:12` 与 `library_capabilities.dart:145` 规则双写 |
| M4 | 281f362d | **PASS-WITH-NOTES** | `b03b47e→ec4ec30`(md5 e23c10c1)、`a3f5652→e2c17fe`(md5 c8766fd6) 逐字节相同；`lib/features/{queue,playback,lyrics}` 与 m4 tip 零差异；major（风险）：C4 |
| M5 | 5d287272 | **PASS-WITH-NOTES** | `863a98e→3bc1aed`(1895c95d)、`a9fa733→f189b81`(bab6aa57) patch 与 sha256 均相同；major：塞壬本地收藏 P1 在 `lib/` 内零引用（未接线）、音质档位双真源（`playback_quality.dart:28-54` vs `settings_catalog.dart:91-116`）；minor：`file_local_collections_store.dart:37-50` 首次写盘未 `create(recursive:true)`、`local_collections.dart:249` toJson 取 display getter 会改歌单顺序、`:264` 版本不匹配静默降级 |
| M6 | 77e7f68b | **PASS** | `git log 8ffd60f..HEAD -- <10 个 M6 文件>` 为空；M6 树指纹 `ed39153f…e19549e` 双端相同；6 笔非模块提交仅 `39af1bc` 触及 `reports/2026-11-08-flutter-config-assets.md`；4 minor 全在文档措辞 |
| config | d8548a01 | **PASS-WITH-NOTES** | `e8e902d` patch-id `1da29aaa`；`39af1bc` 一次 squash 6 笔（累计 patch-id `fcf98ec5`）；`git diff d69283b HEAD -- pubspec.yaml <doc>` 为空；minor：`rhine_typography.dart:8-10` 注释已过期、报告 §1.7/§4.4 的 R1/R3/R10 已被 M0 解决、gate G0.5-P2/P3/P4 陈旧、C5 |

## 7. 复核方法（可复现）

```bash
# 1) 单笔等价性
git show <src> | git patch-id --stable
git show <dst> | git patch-id --stable
# 2) 路径纯净性
diff <(git show --pretty=format: --name-only <src> | sort) \
     <(git show --pretty=format: --name-only <dst> | sort)
# 3) 内容一致性（逐路径 blob）
for p in $(git show --pretty=format: --name-only <src>); do
  [ "$(git rev-parse <src>:$p)" = "$(git rev-parse <dst>:$p)" ] || echo "DIFF $p"
done
# 4) 保留区未被波及
git diff --name-only <dst>^ <dst> | grep -E '^(lib/main\.dart|lib/app/)' || echo OK
# 5) 全分支残量（'+' 只是 patch-id 未见，不代表缺失；须做 blob 复核）
git cherry -v HEAD flutter-<module>
```

## 8. 未做事项

- **未启动 validation**（无 flutter/dart/pub/build/test/analyze/gradle/adb 调用）。
- 未合入 4.1/4.2/4.3 三笔冲突提交；未修改 `lib/main.dart` 与 `lib/app/**`；未清理他人未提交改动。
- 仓库尚无 `.dart_tool/package_config.json`，所有评审结论均为人工静态阅读，未获 analyzer 级验证。
