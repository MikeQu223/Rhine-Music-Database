# Flutter 集成测试 fixture（integration_test）

## 目的

本目录补上 §7 的真实缺口：仓库此前只有 `test/` 单元/组件测试，没有 `integration_test/`。
这里用**真实 feature controller + widget + fake 端口**验证三条关键闭环，而不是再抄一遍单元测试：

1. **塞壬主链路**：检索 -> 详情 -> 本地喜欢/歌单 -> 播放请求 -> 歌词同步。
2. **队列/歌词/布局**：下一首/上一首、逐行歌词定位、横竖视口切换后的状态保留。
3. **平台隔离/设置错误**：切换 provider 清空旧结果、酷狗标准版/概念版账号存储隔离、
   设置页退出失败可见且不丢登录态。

## 文件

- `integration_test/siren_search_library_flow_test.dart`
- `integration_test/lyrics_queue_rotation_test.dart`
- `integration_test/provider_edition_settings_test.dart`
- `integration_test/support/fixtures.dart`：fake `SearchGateway`、
  `AudioEngine`、`PlaybackResolver`、`LyricsRepository`、收藏存储、设置效果与偏好。
- `integration_test/support/fixture_app.dart`：测试专用组合壳。它组合真实
  `SearchController`、`SirenCollectionController`、`PlaybackController`、
  `LyricsController` 与真实页面，**不依赖 `AppComposition`**（app 层由 app-leaseowner
  接管，测试不应锁死启动构造）。
- `integration_test/support/test_actions.dart`：底部导航与模拟视口的小工具。

## 边界

- 所有播放地址固定为 `https://cdn.example.com/fixture.mp3`，不会发起真实网络请求。
- 音频引擎、播放解析、歌词仓储、检索网关、收藏存储全部是 fake/内存实现；
  不启动 Node、native bridge、audio plugin，也不读取真实账号。
- 不消耗网易额度；QQ/酷狗真实账号调用为 0。
- 酷狗 edition 隔离通过 `AccountScope.kugou(...).accountStorageKey` 与
  `MemoryAccountStore` 验证，不登录真实酷狗。
- 横竖布局使用 `tester.binding.setSurfaceSize` 模拟视口。它是**状态保留**测试，
  不是真机旋转、传感器、安全区或 Vulkan/16KB 设备验收。

## 依赖契约（需 delivery 唯一 owner 合入）

`pubspec.yaml` 需要且仅需要一处 dev dependency：

```yaml
dev_dependencies:
  flutter_test:
    sdk: flutter
  integration_test:
    sdk: flutter
```

本工作树已加入该 hunk，**没有修改 `pubspec.lock`**。由于当前禁止运行 pub，
lock 解析与 SDK 约束核验仍为 PENDING；合入时由 delivery owner 统一处理。

## 执行状态

**全部执行 gate 仍为 PENDING。** 按当前控制面约束，本工作树没有运行：

- `flutter test integration_test/...`
- `flutter test` / `dart test`
- `flutter analyze` / `dart analyze`
- `flutter build` / Gradle / adb / 设备部署
- 任何 formatter 或测试脚本

因此这些测试是**已编写、待执行**的源文件；不能把本文件当作测试已通过的凭证。
恢复执行后，建议先在宿主侧运行：

```sh
flutter pub get
flutter test integration_test/siren_search_library_flow_test.dart
flutter test integration_test/lyrics_queue_rotation_test.dart
flutter test integration_test/provider_edition_settings_test.dart
```

真机/模拟器验收（旋转、音频插件、16KB page、Vulkan、平台桥）仍由设备 gate 负责，
不属于本 fixture 的已证明范围。
