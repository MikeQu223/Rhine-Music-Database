# 场景 fixture schema 兼容性

本文只记录 `lib/scene/scene_fixture.dart` 对两种真实 JSON 形状的静态兼容边界；没有运行 exporter、Flutter、Dart test 或任何设备/视觉验证。这里的“接受”指解析器契约，不是完整场景或渲染通过。

## 1. 旧资产 fixture

来源：`Assets/android-3d/scene-fixture.json`。

- 顶层没有 `schema` 字段。
- 必须有非空 `rays` 数组；缺失或空数组都会被拒绝。
- `frame` 与 `slots` 仍按原有严格字段校验：16 个有限矩阵数、3 个颜色/视线数、`near > 0`、`far > near`、draw 的 matrices 每个 16 个有限数、themes 只接受整数。
- 真实资产里 draw 的 `quality` 是连续数值：当前文件含 9 个 `0.9999999469966433`、5 个 `0`、3 个 `1`。旧解析器只接受 `int`，会在这 9 个 draw 上失败。

当前解析器把 `SceneDrawRecord.quality` 建模为 `double`：JSON 整数和浮点数都接受，有限且位于 `[0, 1]` 才接受，然后无损提升为 `double`；`NaN`、正负无穷、负数、`> 1` 和非数字都被拒绝。整数 `0`/`1` 仍然兼容，但不再把接近 1 的真实浮点量化成 `1`。

## 2. Qt exporter schema

来源：`rhine.qt-scene-fixture/1`（exporter 固定输出）。

顶层形状：

```text
schema   = "rhine.qt-scene-fixture/1"
source   = { frame, drawBuffers, frameTime?, frameMode? }
frame    = 原生 frame（与旧资产同形的 camera/draw 字段）
export   = { drawCount, instanceCount, nativeThemeDrawCount,
             drawThemeFallbackCount, drawsWithoutInstanceIds,
             matrixEncoding, themeEncoding, instanceIdEncoding, byteOrder,
             geometry, materials, animation, qtState }
```

exporter 当前**不写 rays**，也不嵌入 geometry/materials/animation 负载；对应段落是 `{ captured: false, reason: "..." }`。它只覆盖每个 draw 的 `matrices`、`themes`、`instanceIds` 和 `instanceIdsComplete`，其余字段从 frame 原样保留。

解析器对该 schema 的规则：

- 只接受精确的 `rhine.qt-scene-fixture/1`；未知字符串和非字符串 `schema` 都拒绝。
- 必须有 `export`，且 `export.geometry`、`export.materials`、`export.animation` 必须各自是带布尔 `captured` 的对象；`captured: false` 时还必须有非空 `reason`。
- `captured: false` 会变成显式诊断：
  - `SceneFixtureDiagnosticCode.geometryNotCaptured`
  - `SceneFixtureDiagnosticCode.materialsNotCaptured`
  - `SceneFixtureDiagnosticCode.animationNotCaptured`
- 缺少 `rays` 时：`SceneFixture.rayCount == null`、`hasRays == false`，并追加 `raysUnavailable` 诊断。解析器不会生成 identity rays、空 ray 占位或任何光束数据。
- 如果导出文档真的带了 `rays`，仍要求非空；空数组视为错误，不会降级成“未捕获”。
- 因此 qt export 可以被用来校验 native frame 矩阵/主题字段，但不能被报告为完整 fixture；需要 rays 的消费者必须显式处理 `hasRays == false` 和诊断。

## 3. 保持严格的部分

两类 schema 共用以下校验，没有为了兼容 exporter 而放宽：

- `frame.projection/view/aoProjection` 必须各 16 个有限数；`eye/background/fogColor` 必须各 3 个有限数。
- 每个 draw 的 `matrices` 每个矩阵必须 16 个有限数；矩阵编码保持源字节顺序，不转置。
- `themes` 必须是整数数组；exporter 的 `themeEncoding` 已说明非精确 0/1 会在导出侧中止，不允许在解析侧静默取整。
- `instanceIds` 必须是整数数组（可为空；空数组表示生产者没有提供稳定 identity）；`instanceIdsComplete` 必须是布尔值。字段缺失时分别归一为空数组和 `false`，解析器不补 ID，也不推导 completeness。
- GLB 容器、slots、draw 的其余必填字段仍按原契约校验。

## 4. 当前 source gap

本兼容修复不需要改 Qt exporter 源码：exporter 已经按 `rhine.qt-scene-fixture/1` 输出真实 float quality，并且明确不导出 rays。剩余 gap 是消费侧必须承认该 artifact 不完整：

- 需要 rays 时，应继续使用旧资产 fixture 的 rays（exporter 文档建议的 merge 路径），或等待未来显式定义 rays 的导出 schema；不能把缺失 rays 解释为“没有光束”。
- geometry/materials/animation 的诊断表示未捕获，不是“空数据”或“默认材质”。
- 本文件的兼容结论不构成真实 capture、视觉、设备或 Vulkan 验证结论；这些门禁仍为 PENDING。
