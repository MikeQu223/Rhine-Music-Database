import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'basic_settings_store.dart';

/// 图形后端 / 抗锯齿的启动护栏。
///
/// 需要它的原因：`panel/aa-mode` 是**下一次进程启动**才生效的偏好（Qt/src/main.cpp 的
/// `applyAntialiasingSetting()` 只在 `RHINE_AA_MODE` 为空时读这一项；而 Dart 能把偏好
/// 交给 Qt 的唯一通道是场景快照里的 `Qt/src/EmbeddedSceneHost.cpp` 的
/// `writeNextLaunch("aa", "aa-mode")`）。因此「选了 TAA、下次启动建场景时起不来」在 Dart
/// 侧没有任何同步反馈，只能靠跨进程标记反推：
///
///   * 启动早期（Qt 起来之前）把**本轮将要生效**的后端 / 抗锯齿记成
///     `render/launch-pending`（`origin=boot`）；
///   * 用户在设置页选中新值 ⇒ 再记一条 `origin=select` 的标记（这一轮还没跑过它）；
///   * 首帧出来了 ⇒ 写 `render/last-clean` 并清掉标记，证明本轮带着当前设置跑得起来；
///   * 下一次启动看到「同值的标记，且没有晚于它的 clean 记录」⇒ 上一轮带着这套设置
///     没走完 ⇒ 静默改回默认（抗锯齿 `off`，图形后端落「另一优先项」）。
///
/// `select` 与 `boot` 的区别是必要的：用户刚选中的值这一轮根本没用上（Qt 下次才读），
/// 把它当成「上一轮没跑完」会立刻吃掉用户的选择。所以 `select` 只在下一轮被消费成
/// `boot`（开始计数、不回退），而 `boot` 没等到 clean 才算真失败。
///
/// 三条硬约束：
///   * 标记**不能**写 `panel/`：`lib/data/storage/preference_store.dart` 的 `panelKeys`
///     （53 条冻结白名单）会静默丢弃白名单外的键，`SharedPreferencesBasicSettingsPort.write`
///     也直接拒绝非 `panel/` 前缀。
///   * 回退**不告知用户**：不写 notice、不写 toast、不改面板文案。
///   * 同一套设置连续失败 [maxAttempts] 次后不再强制回退（落默认并写
///     `render/guard-disabled` 闩锁），否则「回退 → 又起不来 → 再回退」会成为启动死循环。
class BasicRenderGuard {
  BasicRenderGuard({
    required this.store,
    Future<SharedPreferences> Function()? preferences,
    DateTime Function()? now,
  })  : _preferences = preferences ?? SharedPreferences.getInstance,
        _now = now ?? DateTime.now;

  /// 偏好面板键的唯一存储（带 `panel/` 前缀）。回退写回与 [BasicSettingsRuntime.load]
  /// 读的是同一份，因此写 `off` 之后运行时立刻读到 `off`。
  final BasicSettingsStore store;

  final Future<SharedPreferences> Function() _preferences;
  final DateTime Function() _now;

  /// 待确认的启动标记（JSON：`{"backend":…,"aa":…,"at":…,"attempts":…,"origin":…}`）。
  static const String pendingKey = 'render/launch-pending';

  /// 最近一次「首帧已出来」的时间戳（epoch 毫秒）。
  static const String cleanKey = 'render/last-clean';

  /// 连续失败到上限后的闩锁：存在即表示不再强制回退。
  static const String disabledKey = 'render/guard-disabled';

  /// 判定窗口：标记在这么久之内没有被 clean 覆盖，才算「上一轮没走完」。
  /// 超出窗口的残留标记按「那次其实跑起来了」处理并丢弃。
  static const Duration confirmationWindow = Duration(seconds: 90);

  /// 同一套设置最多尝试几次；到上限直接落默认并闩锁。
  static const int maxAttempts = 2;

  /// 抗锯齿默认值（`lib/hud/modals/settings_modal.dart` 的 `defaultValue: 'off'`）。
  static const String defaultAaMode = 'off';

  /// 图形后端默认值（空串 = 默认 / 自动探测）。
  static const String defaultGraphicsBackend = '';

  /// 用户显式选中、还没有任何一轮启动消费过它。
  static const String originSelection = 'select';

  /// 某一轮启动自己记的（这一轮没等到 clean 就说明它没跑起来）。
  static const String originBoot = 'boot';

  /// 启动早期调用（在 Qt 起来之前；生产装配在 `_BasicShellState._loadSettings` 首行，
  /// 因此回退落在 `_settings.load()` 读偏好之前）。
  ///
  /// 返回被静默改写的偏好键，**只用于日志**，不给用户看。
  Future<BasicRenderGuardOutcome> resolveFallbackOnStartup() async {
    try {
      final SharedPreferences prefs = await _preferences();
      if (prefs.getBool(disabledKey) ?? false) {
        // 已闩锁：不再强制回退，本次启动按已存值走（残留标记一并清掉）。
        await prefs.remove(pendingKey);
        return const BasicRenderGuardOutcome(latched: true);
      }
      final _Pending? stored = _Pending.decode(prefs.getString(pendingKey));
      final String savedAa = await store.read('aa-mode');
      final String savedBackend = await store.read('graphics-backend');
      final int nowMs = _now().millisecondsSinceEpoch;
      final int? cleanMs = prefs.getInt(cleanKey);

      int attempts = 0;
      List<String> degraded = const <String>[];
      if (stored != null) {
        final bool sameSettings = stored.aa == savedAa && stored.backend == savedBackend;
        final bool confirmed = cleanMs != null && cleanMs >= stored.atMs;
        final bool withinWindow = nowMs >= stored.atMs &&
            nowMs - stored.atMs <= confirmationWindow.inMilliseconds;
        if (sameSettings && !confirmed && withinWindow) {
          if (stored.origin == originBoot) {
            // 上一轮带着这套设置没走完：失败计数 +1。
            attempts = stored.attempts + 1;
            if (attempts >= maxAttempts) {
              // 连续失败到上限：落默认 + 闩锁，之后不再强制回退。
              degraded = await _writeDefaults(savedAa, savedBackend);
              await prefs.remove(pendingKey);
              await prefs.setBool(disabledKey, true);
              return BasicRenderGuardOutcome(
                degraded: degraded,
                hardReset: true,
                attempts: attempts,
              );
            }
            degraded = await _writeFallback(stored, savedAa, savedBackend);
          }
          // origin=select：这一轮是第一次真正用上它，只消费成 boot 记账、不回退。
        }
        await prefs.remove(pendingKey);
      }
      // 为**本轮**记账：只有非默认的后端 / 抗锯齿才可能让下一轮起不来。
      final String effectiveAa = await store.read('aa-mode');
      final String effectiveBackend = await store.read('graphics-backend');
      if (effectiveAa != defaultAaMode || effectiveBackend != defaultGraphicsBackend) {
        await prefs.setString(
          pendingKey,
          _Pending(
            backend: effectiveBackend,
            aa: effectiveAa,
            atMs: nowMs,
            attempts: attempts,
            origin: originBoot,
          ).encode(),
        );
      }
      return BasicRenderGuardOutcome(degraded: degraded, attempts: attempts);
    } catch (_) {
      // 护栏绝不阻断启动：读不到 / 写不进就当作没有标记。
      return const BasicRenderGuardOutcome();
    }
  }

  /// 用户在设置页选中了抗锯齿或图形后端：记下即将下发给 Qt 的请求值。
  ///
  /// 显式选择会清掉「不再强制回退」的闩锁：新的选择重新受护栏保护。
  Future<void> markLaunchPending({
    required String graphicsBackend,
    required String aaMode,
  }) async {
    try {
      final SharedPreferences prefs = await _preferences();
      await prefs.remove(disabledKey);
      if (aaMode == defaultAaMode && graphicsBackend == defaultGraphicsBackend) {
        // 已经是默认值：没有「起不来」的风险需要保护，不留标记。
        await prefs.remove(pendingKey);
        return;
      }
      await prefs.setString(
        pendingKey,
        _Pending(
          backend: graphicsBackend,
          aa: aaMode,
          atMs: _now().millisecondsSinceEpoch,
          attempts: 0,
          origin: originSelection,
        ).encode(),
      );
    } catch (_) {
      // 同上：标记写失败不影响本次会话。
    }
  }

  /// 首帧已经出来了：写 clean 时间戳并清掉标记，证明本轮带着当前设置跑得起来。
  ///
  /// Dart 侧拿不到 Qt 自己的首帧回调，但平台视图创建（`QtSceneView.onCreated`）发生在
  /// Qt 的 `main()` 跑完之后，所以「平台视图建成」本身就是「Qt 初始化没把进程带走」的证据。
  Future<void> commitLaunchClean() async {
    try {
      final SharedPreferences prefs = await _preferences();
      await prefs.setInt(cleanKey, _now().millisecondsSinceEpoch);
      await prefs.remove(pendingKey);
    } catch (_) {
      // 同上。
    }
  }

  /// 最近一次 clean 时间戳（测试 / 诊断用）。
  Future<int?> lastCleanMs() async {
    try {
      final SharedPreferences prefs = await _preferences();
      return prefs.getInt(cleanKey);
    } catch (_) {
      return null;
    }
  }

  /// 优先模式的另一项：「优先 Vulkan」失败 ⇒ 优先 OpenGL，反之亦然。
  static String oppositePriority(String backend) {
    switch (backend) {
      case 'vulkan':
        return 'opengl';
      case 'opengl':
        return 'vulkan';
      default:
        // 空串 / 未知值（例如 d3d12）：不猜一个优先项，交回默认探测。
        return defaultGraphicsBackend;
    }
  }

  /// 单次失败的回退：抗锯齿落 off，图形后端落「另一优先项」。
  ///
  /// 只改与标记一致的那一项（已经不是这个值的项说明用户改过，不去覆盖它）。
  Future<List<String>> _writeFallback(
    _Pending stored,
    String savedAa,
    String savedBackend,
  ) async {
    final List<String> degraded = <String>[];
    if (stored.aa != defaultAaMode && stored.aa == savedAa) {
      if (await store.write('aa-mode', defaultAaMode)) {
        degraded.add('aa-mode');
      }
    }
    if (stored.backend.isNotEmpty && stored.backend == savedBackend) {
      if (await store.write('graphics-backend', oppositePriority(stored.backend))) {
        degraded.add('graphics-backend');
      }
    }
    return degraded;
  }

  /// 连续失败到上限的硬复位：抗锯齿与图形后端一起交回默认。
  Future<List<String>> _writeDefaults(String savedAa, String savedBackend) async {
    final List<String> degraded = <String>[];
    if (savedAa.isNotEmpty && savedAa != defaultAaMode) {
      if (await store.write('aa-mode', defaultAaMode)) {
        degraded.add('aa-mode');
      }
    }
    if (savedBackend.isNotEmpty) {
      if (await store.write('graphics-backend', defaultGraphicsBackend)) {
        degraded.add('graphics-backend');
      }
    }
    return degraded;
  }
}

/// 一次启动护栏判定的结果。全部字段**只用于日志 / 诊断**，不进 UI。
class BasicRenderGuardOutcome {
  const BasicRenderGuardOutcome({
    this.degraded = const <String>[],
    this.hardReset = false,
    this.latched = false,
    this.attempts = 0,
  });

  /// 被静默改写的偏好键（`aa-mode` / `graphics-backend`）；空 = 没动。
  final List<String> degraded;

  /// true = 连续失败到上限，已落默认并闩锁。
  final bool hardReset;

  /// true = 已处于「不再强制回退」状态，本次未做任何改写。
  final bool latched;

  /// 本轮判定时该设置已经失败过几次（1 = 首次失败）。
  final int attempts;

  bool get changed => degraded.isNotEmpty;
}

/// 跨进程的待确认标记。
class _Pending {
  const _Pending({
    required this.backend,
    required this.aa,
    required this.atMs,
    required this.attempts,
    required this.origin,
  });

  final String backend;
  final String aa;
  final int atMs;
  final int attempts;

  /// [BasicRenderGuard.originSelection] 或 [BasicRenderGuard.originBoot]。
  final String origin;

  String encode() => jsonEncode(<String, Object>{
        'backend': backend,
        'aa': aa,
        'at': atMs,
        'attempts': attempts,
        'origin': origin,
      });

  static _Pending? decode(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return null;
      }
      final Object? backend = decoded['backend'];
      final Object? aa = decoded['aa'];
      final Object? at = decoded['at'];
      final Object? attempts = decoded['attempts'];
      final Object? origin = decoded['origin'];
      if (backend is! String || aa is! String || at is! int) {
        return null;
      }
      return _Pending(
        backend: backend,
        aa: aa,
        atMs: at,
        attempts: attempts is int && attempts > 0 ? attempts : 0,
        origin: origin == BasicRenderGuard.originSelection
            ? BasicRenderGuard.originSelection
            : BasicRenderGuard.originBoot,
      );
    } catch (_) {
      return null;
    }
  }
}
