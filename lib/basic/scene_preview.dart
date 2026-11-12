import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';

/// BASIC-89 lane C — Siren 3D preview (real GLB inside an Android WebView).
///
/// The public surface is frozen by the cross-lane contract v1:
///   * [basicSceneViewType] == 'rhine/basic_scene'
///   * [ScenePreview] constructor: songId, albumId, initialYaw, onReady
///
/// The widget mounts a PlatformView only on Android. Everywhere else it renders
/// an explicit "not available" panel; it never fakes a 3D scene with images or
/// CSS transforms.
///
/// The GLB is verified against Flutter's [AssetManifest] before the view is
/// created, then served to the WebView by the native request interceptor from
/// the same flutter_assets bundle (the only channel through which a WebView can
/// read packaged assets). No network, no file scheme, no CDN.
const String basicSceneViewType = 'rhine/basic_scene';

/// MethodChannel shared with BasicSceneView.kt (contract v1).
const String basicSceneChannel = 'rhine.music.database/basic_scene';

/// The single virtual origin the preview WebView is allowed to load.
const String basicSceneOrigin = 'https://basic-preview.local';

/// Real, bundled GLB candidates (Assets/models/ is declared in pubspec.yaml).
const String basicSceneDefaultModel = 'Assets/models/archive-assembly.glb';
const String basicSceneCassetteModel = 'Assets/models/archive-cassette.glb';

const Color _sceneBackground = Color(0xFF11181B);
const Color _sceneText = Color(0xFFE7E0D7);
const Color _sceneMuted = Color(0xFF98A2A6);
const Color _sceneWarning = Color(0xFFE3B15C);

/// True only where a real PlatformView implementation exists (lane C ships
/// Android only). Web and desktop deliberately fall through to a placeholder.
bool get basicScenePlatformSupported =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Human readable platform label for the honest placeholder copy.
String basicScenePlatformLabel() =>
    kIsWeb ? 'Web' : defaultTargetPlatform.name;

/// Event names emitted by BasicSceneView.kt over [basicSceneChannel].
enum BasicSceneEventKind { ready, selection, yaw, error }

/// Parsed, immutable view of one native event.
///
/// Parsing is deliberately strict: unknown methods, a missing/non-int viewId,
/// a non-finite yaw or a blank selection name are dropped instead of being
/// forwarded into the widget tree.
@immutable
class BasicSceneEvent {
  const BasicSceneEvent({
    required this.kind,
    this.viewId,
    this.model,
    this.partName,
    this.yawRadians,
    this.message,
    this.meshCount,
    this.triangleCount,
    this.webgl2,
  });

  final BasicSceneEventKind kind;
  final int? viewId;
  final String? model;
  final String? partName;
  final double? yawRadians;
  final String? message;
  final int? meshCount;
  final int? triangleCount;
  final bool? webgl2;

  /// Parses the MethodChannel call emitted by BasicSceneView.kt.
  static BasicSceneEvent? fromMethodCall(MethodCall call) =>
      fromPlatformMessage(call.method, call.arguments);

  /// Pure parser used by tests and [fromMethodCall].
  static BasicSceneEvent? fromPlatformMessage(String method, Object? arguments) {
    if (arguments is! Map) return null;
    final viewId = arguments['viewId'];
    if (viewId is! int) return null;

    switch (method) {
      case 'ready':
        return BasicSceneEvent(
          kind: BasicSceneEventKind.ready,
          viewId: viewId,
          model: _asString(arguments['model']),
          meshCount: _asInt(arguments['meshes']),
          triangleCount: _asInt(arguments['triangles']),
          yawRadians: _asFiniteDouble(arguments['yaw']),
          webgl2: arguments['webgl2'] is bool
              ? arguments['webgl2'] as bool
              : null,
        );
      case 'selection':
        final name = _asString(arguments['partName'])?.trim();
        if (name == null || name.isEmpty) return null;
        return BasicSceneEvent(
          kind: BasicSceneEventKind.selection,
          viewId: viewId,
          partName: name,
        );
      case 'yaw':
        final radians = _asFiniteDouble(arguments['radians']);
        if (radians == null) return null;
        return BasicSceneEvent(
          kind: BasicSceneEventKind.yaw,
          viewId: viewId,
          yawRadians: radians,
        );
      case 'error':
        return BasicSceneEvent(
          kind: BasicSceneEventKind.error,
          viewId: viewId,
          message: _asString(arguments['message']) ?? 'unknown scene error',
        );
      default:
        return null;
    }
  }
}

/// Immutable creation params handed to the PlatformView factory.
///
/// [toMap] is the StandardMessageCodec payload. songId/albumId are carried for
/// the embedding page (selection wiring) even though the native view currently
/// only consumes model/initialYaw/theme.
@immutable
class BasicSceneCreationParams {
  const BasicSceneCreationParams({
    required this.songId,
    required this.albumId,
    this.model = basicSceneDefaultModel,
    this.initialYaw = 0,
    this.theme = 1,
  });

  final String songId;
  final String albumId;
  final String model;
  final double initialYaw;

  /// 0 = day palette, 1 = night palette (Qt theme blend).
  final double theme;

  static const List<String> allowedModels = <String>[
    basicSceneDefaultModel,
    basicSceneCassetteModel,
  ];

  Map<String, Object?> toMap() => <String, Object?>{
        'songId': songId,
        'albumId': albumId,
        'model': model,
        'initialYaw': initialYaw,
        'theme': theme,
      };

  /// Tolerant decoder for the platform-channel map (tests cover hostile input).
  factory BasicSceneCreationParams.fromMap(Map<Object?, Object?> map) {
    final requestedModel = _asString(map['model']);
    final model = allowedModels.contains(requestedModel)
        ? requestedModel!
        : basicSceneDefaultModel;
    final yaw = _asFiniteDouble(map['initialYaw']) ?? 0;
    final theme = (_asFiniteDouble(map['theme']) ?? 1).clamp(0.0, 1.0);
    return BasicSceneCreationParams(
      songId: _asString(map['songId']) ?? '',
      albumId: _asString(map['albumId']) ?? '',
      model: model,
      initialYaw: _wrapRadians(yaw),
      theme: theme.toDouble(),
    );
  }
}

/// Pure-Dart mirror of the Kotlin request policy in BasicSceneView.kt.
///
/// The native implementation is authoritative; this mirror exists so the
/// allow-list / MIME rules can be unit tested without an emulator.
@immutable
class BasicSceneAssetPolicy {
  const BasicSceneAssetPolicy._();

  static const String host = 'basic-preview.local';
  static const String assetRoot = 'web/basic_preview';
  static const Set<String> allowedModelAssets = <String>{
    basicSceneDefaultModel,
    basicSceneCassetteModel,
  };

  static final RegExp _segment = RegExp(r'^[A-Za-z0-9._-]+$');

  /// True only for https://basic-preview.local with clean, non-traversing path
  /// segments. It does not imply the path is serveable (see [assetKeyFor]).
  static bool isAllowedUri(Uri uri) {
    if (uri.scheme != 'https') return false;
    if (uri.host.toLowerCase() != host) return false;
    if (uri.hasPort && uri.port != 443) return false;
    if (uri.userInfo.isNotEmpty) return false;
    final path = uri.path;
    if (path.isEmpty || path.length > 512) return false;
    if (path == '/' || path == '/index.html') return true;
    if (!path.startsWith('/')) return false;
    if (path.contains('//')) return false;
    for (final segment in path.substring(1).split('/')) {
      if (segment.isEmpty || segment == '.' || segment == '..') return false;
      if (!_segment.hasMatch(segment)) return false;
    }
    return true;
  }

  /// Maps an allowed request URI to a Flutter asset key, or null when denied.
  static String? assetKeyFor(Uri uri) {
    if (!isAllowedUri(uri)) return null;
    final path = uri.path;
    if (path == '/') return '$assetRoot/index.html';
    if (path.startsWith('/Assets/models/')) {
      final key = path.substring(1);
      return allowedModelAssets.contains(key) ? key : null;
    }
    if (path == '/index.html' ||
        path == '/renderer.js' ||
        path.startsWith('/vendor/three/')) {
      return '$assetRoot$path';
    }
    return null;
  }

  /// Explicit MIME map (the native side must answer with these exact types).
  static String? mimeTypeFor(String assetKey) {
    final dot = assetKey.lastIndexOf('.');
    if (dot < 0 || dot == assetKey.length - 1) return null;
    final extension = assetKey.substring(dot + 1).toLowerCase();
    switch (extension) {
      case 'html':
        return 'text/html';
      case 'js':
      case 'mjs':
        return 'text/javascript';
      case 'css':
        return 'text/css';
      case 'json':
        return 'application/json';
      case 'glb':
        return 'model/gltf-binary';
      case 'gltf':
        return 'model/gltf+json';
      case 'wasm':
        return 'application/wasm';
      case 'png':
        return 'image/png';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'svg':
        return 'image/svg+xml';
      case 'txt':
      case 'md':
        return 'text/plain';
      default:
        return null;
    }
  }
}

/// Siren 3D scene preview.
///
/// On Android this is a real WebView PlatformView showing a real bundled GLB
/// via three.js. On any other platform it renders an explicit unavailable panel.
class ScenePreview extends StatelessWidget {
  const ScenePreview({
    super.key,
    required this.songId,
    required this.albumId,
    this.initialYaw = 0,
    this.model = basicSceneDefaultModel,
    this.theme = 1,
    this.onReady,
  });

  final String songId;
  final String albumId;
  final double initialYaw;

  /// Bundled GLB asset key. Only [BasicSceneCreationParams.allowedModels] are
  /// served; any other value falls back to [basicSceneDefaultModel].
  final String model;

  /// 0 = day palette, 1 = night palette (Qt theme blend).
  final double theme;

  /// Called once with true after the first rendered frame, or once with false
  /// when the asset/bridge/scene fails. Never called for the placeholder path.
  final ValueChanged<bool>? onReady;

  @override
  Widget build(BuildContext context) {
    if (!basicScenePlatformSupported) {
      return _UnsupportedScenePreview(platformLabel: basicScenePlatformLabel());
    }
    final effectiveModel =
        BasicSceneCreationParams.allowedModels.contains(model)
            ? model
            : basicSceneDefaultModel;
    final effectiveTheme =
        theme.isFinite ? theme.clamp(0.0, 1.0).toDouble() : 1.0;
    return _BasicSceneHost(
      params: BasicSceneCreationParams(
        songId: songId,
        albumId: albumId,
        model: effectiveModel,
        initialYaw: initialYaw,
        theme: effectiveTheme,
      ),
      onReady: onReady,
    );
  }
}

class _BasicSceneHost extends StatefulWidget {
  const _BasicSceneHost({required this.params, this.onReady});

  final BasicSceneCreationParams params;
  final ValueChanged<bool>? onReady;

  @override
  State<_BasicSceneHost> createState() => _BasicSceneHostState();
}

class _BasicSceneHostState extends State<_BasicSceneHost> {
  /// 启动兜底：过旧的 WebView（不支持 import maps，web/basic_preview/index.html:37-40）
  /// 在解析模块说明符时失败，既不触发 renderer.js:222 的 window error，也不会走
  /// onReceivedError，Dart 侧就会永远停在 _LoadingStatus。
  ///
  /// 到点只升级提示文案（[_slowHint]），**不是错误终态**：低端机冷启动解压 3.3MB
  /// GLB 完全可能超过这个阈值，若把超时当 _fail，build 会按 _error 卸载 AndroidView
  /// （见 build 里 `_assetChecked && _error == null`），而 _error 永不清空、ready 分支
  /// 又会被 _error 挡住——场景就被永久打死，比无声 loading 更糟。
  static const Duration _startupTimeout = Duration(seconds: 12);

  /// 第二段提示（45s）：index.html 的 importmap 需要 Chromium >= 89，老内核上模块
  /// 解析失败**没有任何可捕获的回调**（既不触发 window error 也不走 onReceivedError），
  /// 第一段提示会一直挂着。这里只把文案说得更明确——仍然不判错、不卸载 PlatformView，
  /// 用户至少知道「可能不受支持」，而不是无限等待。
  static const Duration _unsupportedHintTimeout = Duration(seconds: 45);

  int? _viewId;
  bool _assetChecked = false;
  bool _ready = false;
  bool _failureReported = false;
  String? _error;
  Timer? _startupTimer;

  /// 慢启动提示（不是错误）：超时只把「还在加载」说得更诚实，
  /// 绝不置 _error、绝不回调 onReady、绝不卸载 PlatformView。
  String? _slowHint;

  /// ready 之后的运行期错误（非破坏性通道）：场景此时已经在显示，若仍走 _fail
  /// 置 _error，build 的 `_assetChecked && _error == null` 闸门会卸载 AndroidView，
  /// 把「可用」变成「永久错误面板」——正是本次要修的「3D 全无」的延迟版。
  /// renderer.js:222-227 的 window error / unhandledrejection 在 ready 之后依然会 post，
  /// 所以这里只记文案、在场景之上叠一个警示徽标：不写 _error、不 _fail、
  /// 不卸载 PlatformView、不二次回调 onReady。
  String? _lateError;

  @override
  void initState() {
    super.initState();
    _verifyBundledModel();
  }

  /// Fail closed: if Flutter's asset manifest does not contain the requested
  /// GLB, never mount the WebView (the interceptor would 404 it anyway).
  Future<void> _verifyBundledModel() async {
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final present = manifest.listAssets().contains(widget.params.model);
      if (!mounted) return;
      if (!present) {
        _fail('资源清单中缺少 ${widget.params.model}');
        return;
      }
      setState(() => _assetChecked = true);
      _armStartupTimer();
    } catch (error) {
      if (!mounted) return;
      _fail('无法读取 Flutter 资源清单：$error');
    }
  }

  void _fail(String message) {
    _cancelStartupTimer();
    setState(() {
      _assetChecked = true;
      _slowHint = null;
      _error = message;
    });
    _reportFailure();
  }

  /// 资源清单确认后才开始计时：只有真正挂上 PlatformView 才可能收到 ready/error，
  /// 所以起点放在这里而不是 initState（清单读取本身失败会直接 _fail）。
  void _armStartupTimer() {
    _startupTimer?.cancel();
    _startupTimer = Timer(_startupTimeout, () {
      if (!mounted || _ready || _error != null) return;
      // 非破坏性：只换徽标文案，WebView 继续跑，迟到的 ready 仍能恢复场景。
      setState(() {
        _slowHint = '3D 场景仍在启动…（已 ${_startupTimeout.inSeconds} 秒）';
      });
      // 第二段：给「WebView 太旧、importmap 不被支持」的情形一个说法。仍然只换文案：
      // 超时不得拆场景，所以这里不 _fail、不 onReady、不置 _error。
      _startupTimer = Timer(_unsupportedHintTimeout - _startupTimeout, () {
        if (!mounted || _ready || _error != null) return;
        setState(() {
          _slowHint = '3D 场景仍未就绪（已 ${_unsupportedHintTimeout.inSeconds} 秒）：'
              '系统的 WebView 可能过旧，不支持该预览所需的模块加载';
        });
      });
    });
  }

  void _cancelStartupTimer() {
    _startupTimer?.cancel();
    _startupTimer = null;
  }

  void _reportFailure() {
    if (_failureReported) return;
    _failureReported = true;
    // [onReady] 的契约是恰好一次（见 ScenePreview.onReady：true 或 false 只报一次）。
    // 已经报过 true 之后再失败，只把错误面板亮出来，不再回调第二次。
    if (_ready) return;
    widget.onReady?.call(false);
  }

  void _onPlatformViewCreated(int id) {
    _viewId = id;
    BasicSceneBridge.attach(id, _handleEvent);
    // 新 PlatformView 意味着 WebView 从头起了一轮（首次挂载、换视图重建）。
    // 上一轮的运行期错误徽标必须清掉，否则重建后的干净场景还挂着过期警告。
    // 注意：ready 分支 `if (_ready || _error != null) break;` 不会再触发，
    // 所以这里是“场景换了新生命周期”唯一可靠的复位点。
    if (_lateError != null) {
      setState(() {
        _lateError = null;
      });
    }
  }

  void _handleEvent(BasicSceneEvent event) {
    if (!mounted) return;
    switch (event.kind) {
      case BasicSceneEventKind.ready:
        if (_ready || _error != null) break;
        _cancelStartupTimer();
        setState(() {
          _ready = true;
          _slowHint = null;
        });
        widget.onReady?.call(true);
        break;
      case BasicSceneEventKind.error:
        final String message = event.message ?? '3D 场景加载失败';
        // 首帧之前的失败：诚实卸载场景并显示错误面板（用户需要知道 3D 起不来）。
        if (!_ready) {
          _fail(message);
          break;
        }
        // 首帧之后：运行期异常。只更新徽标文案（同一类错误重复到达就覆盖，不叠加），
        // 场景继续显示；_error 保持 null，挂载闸门因此仍然放行。
        setState(() {
          _lateError = message;
        });
        break;
      case BasicSceneEventKind.selection:
      case BasicSceneEventKind.yaw:
        break;
    }
  }

  @override
  void dispose() {
    _cancelStartupTimer();
    final id = _viewId;
    if (id != null) BasicSceneBridge.detach(id);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: 'Siren 3D 场景预览',
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            const ColoredBox(color: _sceneBackground),
            if (_assetChecked && _error == null)
              AndroidView(
                viewType: basicSceneViewType,
                creationParams: widget.params.toMap(),
                creationParamsCodec: const StandardMessageCodec(),
                onPlatformViewCreated: _onPlatformViewCreated,
                hitTestBehavior: PlatformViewHitTestBehavior.opaque,
              ),
            if (!_ready || _error != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: _StatusBadge(
                      child: _error != null
                          ? _ErrorStatus(message: _error!)
                          : _LoadingStatus(message: _slowHint),
                    ),
                  ),
                ),
              ),
            // ready 之后的运行期错误：场景不拆，只在左上叠一条警示徽标。
            if (_ready && _error == null && _lateError != null)
              Positioned(
                left: 12,
                top: 12,
                child: IgnorePointer(
                  child: _LateErrorBadge(message: _lateError!),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _LoadingStatus extends StatelessWidget {
  const _LoadingStatus({this.message});

  /// 慢启动提示（[_startupTimeout] 到点后才有值）。它是“还在加载”的更诚实说法，
  /// 不是错误态：PlatformView 仍挂在树上，ready 到达即恢复。
  final String? message;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2, color: _sceneMuted),
        ),
        const SizedBox(width: 10),
        Text(
          message ?? '正在加载 3D 场景…',
          style: const TextStyle(fontSize: 12.5, color: _sceneMuted),
        ),
      ],
    );
  }
}

class _ErrorStatus extends StatelessWidget {
  const _ErrorStatus({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 300),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const Icon(Icons.warning_amber_rounded, size: 18, color: _sceneWarning),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              '3D 场景不可用\n$message',
              style: const TextStyle(
                fontSize: 12,
                height: 1.35,
                color: _sceneText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// ready 之后的运行期异常徽标：场景仍在显示，所以不能盖住画面，也不能吃掉触摸
/// （外层 IgnorePointer）。文案明确区分「不可用」与「运行中出现问题，仍可继续看」。
class _LateErrorBadge extends StatelessWidget {
  const _LateErrorBadge({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xD911181B),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0x66D9A05B)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(
                Icons.warning_amber_rounded,
                size: 14,
                color: _sceneWarning,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  '3D 场景运行中出现问题：$message（场景仍在显示）',
                  style: const TextStyle(
                    fontSize: 11.5,
                    height: 1.3,
                    color: _sceneText,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xD911181B),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0x33E7E0D7)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: child,
      ),
    );
  }
}

class _UnsupportedScenePreview extends StatelessWidget {
  const _UnsupportedScenePreview({required this.platformLabel});

  final String platformLabel;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: _sceneBackground,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(
                Icons.view_in_ar_outlined,
                size: 30,
                color: _sceneMuted,
              ),
              const SizedBox(height: 10),
              const Text(
                '3D 场景预览仅在 Android 可用',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: _sceneText,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '当前平台：$platformLabel。这里不渲染模型、截图或旋转动画；'
                'Android 上通过 WebView 显示真实 GLB。',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 11.5,
                  height: 1.4,
                  color: _sceneMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Per-viewId dispatcher for the single engine MethodChannel.
///
/// Native payloads always carry a viewId; listeners are keyed by it so several
/// previews can coexist without a global "current view".
class BasicSceneBridge {
  BasicSceneBridge._();

  static const MethodChannel channel = MethodChannel(basicSceneChannel);
  static final Map<int, void Function(BasicSceneEvent)> _listeners =
      <int, void Function(BasicSceneEvent)>{};
  static bool _handlerInstalled = false;

  static void attach(int viewId, void Function(BasicSceneEvent) listener) {
    _installHandler();
    _listeners[viewId] = listener;
  }

  static void detach(int viewId) {
    _listeners.remove(viewId);
  }

  static void _installHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    channel.setMethodCallHandler((MethodCall call) async {
      final event = BasicSceneEvent.fromMethodCall(call);
      final viewId = event?.viewId;
      if (event == null || viewId == null) return null;
      _listeners[viewId]?.call(event);
      return null;
    });
  }
}

String? _asString(Object? value) => value is String ? value : null;

int? _asInt(Object? value) =>
    value is num && value.isFinite ? value.toInt() : null;

double? _asFiniteDouble(Object? value) =>
    value is num && value.isFinite ? value.toDouble() : null;

double _wrapRadians(double value) {
  if (!value.isFinite) return 0;
  return math.atan2(math.sin(value), math.cos(value));
}
