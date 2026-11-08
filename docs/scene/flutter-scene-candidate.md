# Flutter scene candidate (R1537)

固定 base: `cee8dab91ecf9dec8cdd5cd30673a863e2292165`（worktree `flutter-scene-candidate`）。
本文件只描述候选源码，不代表引擎选定、设备通过或 M0.5 门禁完成。

## 实际窄 API

- `FlutterSceneVulkanEntry({SceneVulkanProbe? probe, bool rejectIncompleteFixture = true})` 实现 `VulkanSceneEntry` 与 `SceneInputSink`。
  - 构造只保存 probe，不创建 `Scene`、不访问 Flutter GPU。
  - `initialize()` 先探测，再延迟创建 `Scene()` 与 `Scene.preload(physicalMaterials: true)`；失败时释放 Scene。
  - `load(SceneFixture)` 从 `fixture.assets` 读取两个固定 GLB，按 `frame.draws` 的 asset/mesh 表构造 per-draw 节点；不会把 imported GLB root 当作 fixture 布局。
  - `build(SceneState)` 只更新已有 Camera/Scene 节点，不按 moment 重建 Scene 或 GPU engine。
  - `dispose()` 幂等；释放 Scene，并让未完成的异步 load 失效。
  - 默认 `rejectIncompleteFixture=true`（fail-closed）；缺失实例矩阵或 sentinel 映射的 fixture 会以 `SceneUnavailable(fixtureInvalid)` 拒绝，而不是声称正式布局可用。只有显式传 `false` 才进入明确标注的候选检视表面。
- `SceneInputTarget`：`VulkanSceneBackend` 在 fixture 已加载且 entry 实现 `SceneInputSink` 时暴露 `inputSink`；Fake/GLES/未加载状态返回 null，旧契约无需改动。
- 生产组合根直接使用默认 fail-closed 行为；`false` 只允许用于明确标注的候选检视，不能把缺失 257/296 实例矩阵的 identity 几何当作正式 fixture。
- `SceneSurface` 输入链：`Listener` + `GestureDetector(onScaleStart/Update/End)` → `SceneInputMapper` → `SceneInputSink`；单指旋转、双指缩放/平移，触点变化先重建基线，pointer cancel/归零会 reset，不把残帧送到相机。
- `FlutterGpuVulkanProbe.supportsVulkan()`：仅 Android 读取
  `gpu.gpuContext.doesSupportFramebufferRenderMipmap`，非 Android 或异常返回 false。
  这是 Vulkan 代理，不是精确 backend 证明。
- `FixtureCamera` / `FixtureProjection`：保留 fixture raw projection/view/eye；
  Qt 视图同时翻转 row0/row2 得到引擎前向 +z、det=+1 的左手基，投影先转标准
  P01（深度 [0,1]，w=+z，m00 随 row0 同步取反），再由 flutter_scene 的
  reversed depth 处理。
- `SceneDrawRecord`：只新增 draw 输入记录；`SceneFrameData.draws` 默认空列表，旧构造/测试仍兼容。

## 映射与已知 pending

- 17 条 fixture draw 全部 `asset=cassette`；当前 JSON 中 `matrices=[]`、`matrixBuffer=-1`，
  没有捕获 Qt drawBuffers 的实例矩阵。候选只按 mesh 索引建立 per-draw 几何节点，矩阵数量记录为 0；
  不把 identity 或 257 实例数组冒充 fixture 完整布局。
- mesh sentinel `-1`、`-6`、`-7`（floor / lettering / transparent）没有可直接对应的 GLB mesh，
  记录到 `unmappedDraws`，不伪造节点。
- assembly GLB 只按 `extras.assemblyPart` 分组为 cover / disc / other，用于六态 cover 视觉；
  当前 fixture draws 没有 assembly asset，因此没有 assembly draw 映射。
- `selectedSlotId` 只更新状态；fixture 没有可静态证明的 slot→node 映射，不声称高亮。
- 当前 archive fixture 无 mesh -2/-3/-4 的合成唱片 draw；Qt 只在 `musicSelected` 时
  生成 `Music_Disc_Print/Silver/Hub` 并把 `discAngle` 用在 type 6。因此本 fixture 的
  可见 disc 旋转与 selectedSlot 高亮仍是 pending，不能把 assembly optical 节点旋转
  当作已证明的 fixture 唱片。
- 六态使用确定性 pose/cover 预设；`discAngle` 只更新现有 pivot，当前 fixture 无可证明
  的可见唱片几何；与 Qt 版的实际构图、动画曲线、材质视觉差异仍是 pending，
  需设备 A/B 与 ΔE2000/SSIM 证据。
- 测试只编写、不运行；本阶段没有执行 flutter/dart/pub/build/test/analyze/Gradle/adb 或应用。
