# R1537 Qt 离线场景 fixture 导出契约

- 状态：**STATIC-ONLY；未执行捕获、构建、测试或任何设备验证**
- 日期：2026-11-08
- 固定源：`888f31bdcd9212fb6198a1726bf459eb7b0d419e`
- 工作树：`/home/aibeto/code/Rhine-Music-Database/.agents/worktrees/flutter-scene-fixture-export`
- 范围：只新增 `Qt/src/SceneFixtureExport.h`、`Qt/src/Engine.cpp` 的 `Engine::snapshot` 最小调用、`Qt/tests/scene_fixture_export_test.cpp` 与本文件。没有修改 Qt 渲染器、`RhiScene`、`NativeScene` 运动/材质/GLB、Dart scene/app、`pubspec`、现有 fixture 或其它源。

## 1. 为什么需要这个导出

现有 `Assets/android-3d/scene-fixture.json` 与 `Resources/scene-fixture.json` 的 17 个 draw 都只有空 `matrices`、`matrixBuffer: -1`、`themeBuffer: -1`；其中 floor（id 1）、三个 count 257 的实例 draw（id 10/11/12）、count 296 的 draw（id 3）和 12 个单实例卡片 draw。它们能描述材质、相机与 mesh 引用，但不能描述逐实例的 4x4 矩阵或主题。

Qt 引擎运行时其实已经把这些数据放在 `Scene::drawBuffers`：

- `SceneTypes.h:8-17`：`SceneDrawData { QByteArray matrices; QByteArray themes; QVector<quint32> ids; }`，`SceneDrawBuffers = QHash<int, SceneDrawData>`；matrices 每 64 字节对应一个实例，ids 为空表示该 draw 没有实例身份。
- `NativeSceneFrame.cpp:55-77`：floor 写入 id 1；每个实例 draw 写入自己的 id；`matrixBuffer/themeBuffer` 仍为 -1，JSON `matrices/themes` 仍为空。
- `NativeSceneUpdate.cpp:240-322`：按实例写 64 字节矩阵、4 字节 float32 主题和 `uint32` 稳定 id，并按相机距离 stable_sort 后写入同一 draw id。
- `NativeCards.cpp:242-305`：卡片每个非 shadowOnly part 写入负 id 的单实例矩阵与卡片 id。
- `RhiScene.cpp:2393-2404`：提交 GPU 时先按 `draw.id` 查 native buffer；只有查不到时才读 JSON `matrices`，从不读 `matrixBuffer`。

`Engine::snapshot` 原本只写 `qt-state.json`（`Engine.cpp:1469-1472`），因此这些原生缓冲在离线快照里被丢掉。本导出器把**已经存在**的原生缓冲复制进 frame 副本，不重算矩阵、不生成几何、不把 Qt 渲染器移植进 Flutter。

## 2. 产物

每次 `Engine::snapshot(path)` 在写完原有 `qt-state.json` 后，尝试写：

```
<path>/qt-scene-fixture.json
```

它是独立 artifact，**不包含 rays**。顶层结构：

```json
{
  "schema": "rhine.qt-scene-fixture/1",
  "source": {
    "frame": "Engine::m_frame",
    "drawBuffers": "Scene::drawBuffers",
    "frameTime": 12.5,
    "frameMode": "archive"
  },
  "frame": {
    "camera": {},
    "draws": [
      {
        "id": 10,
        "count": 257,
        "matrices": [[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]],
        "themes": [0, 0],
        "instanceIds": [7, 9],
        "instanceIdsComplete": true
      }
    ]
  },
  "export": {
    "drawCount": 17,
    "instanceCount": 1080,
    "nativeThemeDrawCount": 4,
    "drawThemeFallbackCount": 13,
    "drawsWithoutInstanceIds": 1,
    "matrixEncoding": "float32[16] column-major per instance, emitted as JSON number[16] in source byte order; no transpose",
    "themeEncoding": "float32 per instance; only exact 0/1 values are emitted as int[]; any other value aborts the export instead of quantizing",
    "instanceIdEncoding": "uint32 per instance, emitted as JSON integer[]; empty means the producer supplied no stable identities",
    "byteOrder": "little-endian",
    "geometry": {"captured": false, "reason": "draw.asset/mesh refer to existing GLB assets and slots; this artifact does not read or embed geometry"},
    "materials": {"captured": false, "reason": "material parameters are copied from the frame; texture and material payloads are not embedded"},
    "animation": {"captured": false, "reason": "single frame only; no keyframes, timeline, or motion history"},
    "qtState": "qt-state.json"
  }
}
```

上面的数组长度/计数只是示意，不是本次运行结果。

### 2.1 `frame`

`frame` 是 `Engine::m_frame` 的完整副本。除下列字段外，camera、材质、asset、mesh、order、`matrixBuffer`、`themeBuffer`、floor 标记和未知字段都原样保留：

| 字段 | 类型 | 语义 |
| --- | --- | --- |
| `draws[].matrices` | `number[count][16]` | 每个实例 16 个 double，值由源 float32 精确提升；顺序就是源字节顺序，column-major，不转置、不补单位矩阵 |
| `draws[].themes` | `int[count]` 或 `[]` | 源 per-instance float32 主题；只有恰好 0 或 1 才写出。空数组表示生产者没有提供 per-instance 主题，渲染器使用 `draw.theme` |
| `draws[].instanceIds` | `int[count]` 或 `[]` | 源 `SceneDrawData.ids`；空表示没有稳定身份，不从矩阵或顺序伪造 |
| `draws[].instanceIdsComplete` | `bool` | `instanceIds` 是否覆盖全部实例；空 ids 时为 false |

### 2.2 主题的严格边界

Qt 的 `ThemeWave::sample` / `background` 返回连续 double 0..1（`SceneMotion.cpp:160-176`），`NativeSceneUpdate` 把它压成每实例 4 字节 float32；而 Flutter 候选 `SceneDrawRecord.fromJson` 要求 `themes` 的每个值 `is int`（`lib/scene/scene_fixture.dart:259-327`，candidate worktree）。

导出器**不做四舍五入、不截断、不把 0.5 写成 0 或 1**。只要任一 float32 不等于精确的 0 或 1，整个导出失败，错误包含 draw id、实例下标和实际值。这样过渡帧不会产生“能加载但主题被抹平”的 fixture。注意：`themes` 的 per-instance 值只是本导出器新增的内容；字段本身在 frame 中已存在（旧 fixture 的 `themes` 是空数组），`frame` 其它字段仍逐字复制，不重新量化。当前候选的 `SceneDrawRecord.fromJson` 还对 `quality`/`subdued`/`order` 等使用 `_int`（candidate `lib/scene/scene_fixture.dart:314-315/319`，`_int` 在 669-675 要求 `is int`）；现有 fixture 的卡片 `quality` 是 `0.9999999469966433` 这类浮点数，候选会在该字段拒绝。这是 scene owner 需单独处理的解析兼容性问题，不能由本导出器静默改写，也不能仅凭本 artifact 断言候选可解析。

同样，`draw.theme` 必须是整数 0 或 1；非整数或越界直接失败。

### 2.3 实例 id 与 count

- `count` 必须是正 int32，且严格等于 `matrices.size() / 64`。
- `themes` 为空只允许 `count == 1`（floor / NativeCards 的 `draw.theme` 回退）；`count > 1` 且为空显式失败，避免把多实例主题静默压成单一 `draw.theme`。非空时必须严格为 `count * 4` 字节，长度不符直接失败。
- `ids` 为空，或严格为 `count` 项；空是合法的“无身份”，写出空数组与 `instanceIdsComplete: false`，不伪造 id。
- 每个 draw 必须按其 `id` 在 `Scene::drawBuffers` 中找到缓冲。找不到就整体失败；绝不回退到 `draw.matrices` 或 `matrixBuffer`，也绝不合成 identity。

## 3. 失败传播与原子性

`build(frame, buffers)` 是纯数据函数：任一 draw 缺失/坏数据都返回 `ok=false` 和非空 `error`，不返回半成品 document。覆盖的失败包括：

- 非 little-endian 主机（源字节按 host byte order 解释，不能跨平台强转）；
- `frame` 为空、`draws` 缺失/非数组/空数组、draw 非对象；
- `id/count/theme` 缺失、非数字、非有限、非整数或超出 int32；
- `count <= 0`、`draw.theme` 不是 0/1；
- 按 id 找不到 native `SceneDrawData`；
- matrices 字节数不等于 `count * 64`；
- 任一矩阵 float32 非有限（NaN/Inf）；
- themes 为空但 `count > 1`；themes 非空但字节数不等于 `count * 4`、任一值非有限或不是精确 0/1；
- ids 非空但条数不等于 count。

`write(path, document, error)` 用 `QSaveFile` 写同目录临时文件，`commit()` 成功才替换目标；写入或 commit 失败会显式 `cancelWriting()` 并返回 false，打开失败不会创建目标文件。`Engine::snapshot` 在构建前尝试移除上一次的 `qt-scene-fixture.json`；若旧文件存在且移除失败，会写入 `scene fixture stale artifact removal failed:` 的 `qCritical`，旧 artifact 可能残留。因此失败时不能无条件保证目录里没有旧 artifact；请以本次 `qt-scene-fixture.json` 是否成功写入为准。失败只写 `qCritical` 日志，不创建半截文件。

原有 `qt-state.json` 的写入路径和内容不变；新增导出不替代它。

## 4. 当前 fixture 与消费方兼容性

- 当前 `Assets/android-3d/scene-fixture.json` / `Resources/scene-fixture.json` 仍是旧数据：17 个 draw 的 `matrices` 全为 `[]`，`matrixBuffer/themeBuffer` 为 -1，`theme` 为 0。本阶段**没有**生成或替换它们。
- 候选 `SceneFixture` 要求顶层 `rays` 非空（`lib/scene/scene_fixture.dart:609-611`），所以 `qt-scene-fixture.json` **不能直接**作为完整 fixture 加载。
- 合并方式只能是：保留原 fixture 的 `rays`，把 `frame` 替换为捕获文件中的 `frame`。不要复制整个 `qt-scene-fixture.json`，也不要用它覆盖 `Resources` 或 `Assets`。
- `instanceIds` / `instanceIdsComplete` 是导出器新增的元数据，当前 Flutter 解析器不消费，但不会替代 `matrices/themes`。
- 候选当前 `_int` 还要求 `quality`/`subdued`/`order` 等为整数；现有 fixture 的卡片 `quality` 为 `0.9999999469966433`（或 `1`），导出器原样复制 `frame`，不会量化这些字段。即使 `themes` 落定，候选仍可能在该字段拒绝；这是 scene 解析契约的独立问题。
- mesh sentinel `-1/-6/-7` 仍没有 GLB 映射；候选应继续记录为 unmapped，不能从本 artifact 推断几何。材质参数虽随 frame 复制，但纹理/材质负载没有导出；动画、关键帧和运动历史也没有导出。

## 5. 以后获准运行 Qt snapshot 时如何取得完整数据

本节只是操作契约；**本阶段没有执行以下任何一步**。

1. 只有在明确获得执行许可后，才按仓库正常流程构建 Qt 应用。构建不是本导出器的一部分。
2. 用现有的 capture 入口运行：
   ```
   <Qt 应用> --capture <绝对空目录> [archive|detail|viewer|viewer-back]
   ```
   `Qt/src/main.cpp:1310-1346` 会先 `scene.review(mode)`，推进到稳定帧，再调用 `Engine::snapshot(path)`。
3. 检查 `<目录>/qt-scene-fixture.json` 是否存在且 schema 正确。`Engine::snapshot` 返回 `void`，进程退出码不是导出失败信号；若文件不存在，查看 Qt stderr 的 `scene fixture export failed:`、`scene fixture write failed:` 或 `scene fixture stale artifact removal failed:`；按 draw id/实例下标修正捕获条件，**不要**手工补矩阵或降级主题。常见原因是捕获时主题仍在过渡（非 0/1）或 draw 没有 native buffer。
4. 校验 artifact：`schema` 为 `rhine.qt-scene-fixture/1`；每个 draw 的 `matrices.length == count` 且每项 16 个有限数；`themes` 为空（仅 `count == 1`）或 `count` 个整数；`instanceIds` 为空或 `count` 个整数；`export.geometry/materials/animation.captured` 均为 false。
5. 在单独的、获准的改动阶段，把同一帧的 `frame` 合并进现有 fixture，保留原文件的 `rays`。若目标同时有 `Assets/android-3d/scene-fixture.json` 和 `Resources/scene-fixture.json`，按项目资源打包路径分别处理；不要在本导出阶段擅自替换。
6. 重新核对 GLB/slots 未变、sentinel mesh 仍未映射、材质/动画仍未捕获。不得因为 matrices 已补齐就声称六状态、A/B 或视觉验证通过。

## 6. 文件与调用点

| 文件 | 作用 |
| --- | --- |
| `Qt/src/SceneFixtureExport.h` | header-only 纯数据 helper：`SceneFixtureExport::build` / `write` |
| `Qt/src/Engine.cpp` | `Engine::snapshot` 末尾最小附加调用；原 `qt-state.json` 行为不变 |
| `Qt/tests/scene_fixture_export_test.cpp` | 合成 floor/instanced 数据、坏数据失败分支与 `QSaveFile` 成功/不存在目录打开失败用例（未验证已有目标在 commit 失败时的保留）；未注册 CMake、未执行 |
| `docs/scene/fixture-export.md` | 本契约 |

API：

```cpp
namespace SceneFixtureExport {
struct Result { bool ok; QString error; QJsonObject document; };
Result build(const QJsonObject &frame, const SceneDrawBuffers &buffers);
bool write(const QString &path, const QJsonObject &document, QString *error);
}
```

## 7. 明确未做

- 未运行 Qt 应用、未执行 `--capture`、未生成任何 `qt-scene-fixture.json`。
- 未构建、未运行 `scene_fixture_export_test.cpp`、未运行任何 validation script、未改 `CMakeLists.txt`。
- 未修改现有 fixture、`rays`、GLB、slots、Dart scene/app、pubspec 或 Qt 渲染器。
- 未证明六状态、A/B、帧率、GPU 或视觉结果。本文件只定义离线数据契约。
