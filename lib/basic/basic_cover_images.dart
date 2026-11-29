/// 封面像素：把 Siren 的专辑封面 URL 变成可绘制的 `ui.Image`。
///
/// HUD 命令流里的 image 只带键，像素由宿主提供；复用 [BasicArtCache] 做下载/落盘/去重，
/// 本层只做两件事：
///
///  * **解码留在主 isolate**：worker isolate 只负责 HTTP 与磁盘，字节以
///    `TransferableTypedData` 零拷贝过线，`ui.ImageDescriptor` 在这里跑；
///  * **优先级**：`prime` 是相邻行的预热，按 `prefetch` 排队；`imageFor` 是真正
///    要画的那张，命中在飞集合时调 [BasicArtCache.promote] 把它提成 `visible`，
///    绝不重复发起抓取。
///
/// 按 URL 记内存 LRU 并在解码后回调重绘。失败留空。
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show debugPrint;

import 'basic_art_cache.dart';
import 'dart:isolate' show TransferableTypedData;

/// 内存里同时保留的封面上限（一张 512px 方图约 1 MiB，24 张留出安全余量）。
const int kBasicCoverImageMaxEntries = 24;

/// 解码目标边长：竖屏封面最大约 300 逻辑像素、乘以像素比 3 也只有 900，
/// 512 足够清晰又不会让每张图占掉几 MiB。
const int kBasicCoverImageDecodeSize = 512;

/// 同一条 URL 允许的失败次数。
///
/// 不能"失败一次就永久拉黑"：worker 侧排队的 prefetch 被挤出队列时返回 null
/// （这不是失败，只是"这次没轮到"），若把它记进 [_failed]，用户滚回这一行
/// 就永远拿不到封面。也不能无限重试：连续失败（404/超时/不是图片）到上限后
/// 停手，避免每一帧都重新跨 isolate 抓一次。
const int kBasicCoverImageMaxFailures = 3;

/// 封面 URL → `ui.Image` 的异步缓存。
class BasicCoverImages {
  BasicCoverImages({
    required BasicArtCache cache,
    this.maxEntries = kBasicCoverImageMaxEntries,
    this.decodeSize = kBasicCoverImageDecodeSize,
    this.onChanged,
  }) {
    _cache = cache;
  }

  /// 落盘缓存（下载/去重/上限都在它里面，本层只读文件并解码）。
  late final BasicArtCache _cache;

  /// 内存里最多留几张解码后的图。
  final int maxEntries;

  /// 解码目标宽度（高度按原图比例）。
  final int decodeSize;

  /// 一张新封面解码完成时回调（宿主用它 setState 触发重绘）。
  final void Function()? onChanged;

  final Map<String, ui.Image> _images = <String, ui.Image>{};
  /// 已摘出缓存、等待释放的图（见 [_retire]）。
  final List<ui.Image> _retired = <ui.Image>[];
  final List<String> _order = <String>[];
  final Set<String> _loading = <String>{};

  /// 连续失败计数：达到 [kBasicCoverImageMaxFailures] 才真正拉黑。
  final Map<String, int> _failures = <String, int>{};
  bool _disposed = false;

  /// 退场图的安全期：远大于一帧（最坏单帧约 460ms，见 [_retire]）。
  static const Duration _retireDelay = Duration(seconds: 2);

  /// 缓存命中数/总量，只用于诊断与测试断言。
  int get length => _images.length;

  /// 命令流查询入口：命中直接返回，未命中就**开始**加载并先返回 null
  /// （这一帧画空槽，加载完成后宿主重绘再补上）。
  ///
  /// 正在预热（`prefetch` 排队）的那张，这里顺手提成 `visible`：真正要显示的
  /// 图不该排在相邻行的预热后面，也不该为此再发一次请求。
  ui.Image? imageFor(String key) {
    final String url = key.trim();
    if (_disposed || url.isEmpty) {
      return null;
    }
    final ui.Image? cached = _images[url];
    if (cached != null) {
      _touch(url);
      return cached;
    }
    if (_loading.contains(url)) {
      _cache.promote(url);
      return null;
    }
    if (_failures[url] != null &&
        _failures[url]! >= kBasicCoverImageMaxFailures) {
      return null;
    }
    _loading.add(url);
    unawaited(_load(url, prefetch: false));
    return null;
  }

  /// 提前预热一批 URL（例如当前曲目与详情页的封面），不等待结果。
  ///
  /// 这些是**相邻行的邻居**，不是当前要画的那张，所以按 `prefetch` 排在可见
  /// 请求之后；真的被画到时 [imageFor] 会把它们提成 `visible`。
  void prime(Iterable<String> urls, {bool prefetch = true}) {
    for (final String url in urls) {
      final String trimmed = url.trim();
      if (_disposed || trimmed.isEmpty) {
        continue;
      }
      if (_images.containsKey(trimmed) ||
          (_failures[trimmed] ?? 0) >= kBasicCoverImageMaxFailures) {
        continue;
      }
      if (_loading.contains(trimmed)) {
        // 已经排上了：预取语义下不抢可见请求的位置。
        if (!prefetch) {
          _cache.promote(trimmed);
        }
        continue;
      }
      _loading.add(trimmed);
      unawaited(_load(trimmed, prefetch: prefetch));
    }
  }

  Future<void> _load(String url, {required bool prefetch}) async {
    ui.Image? image;
    try {
      final String? path = await _cache.localPath(
        url,
        priority: prefetch
            ? BasicArtRequestPriority.prefetch
            : BasicArtRequestPriority.visible,
      );
      if (path != null) {
        image = await _decode(path);
      }
    } on Object catch (error) {
      // 没有目录 / 没有网络 / 404 / 不是图片：一律当成「这张没有封面」。
      debugPrint('[cover] load failed $url -> $error');
      image = null;
    }
    _loading.remove(url);
    if (_disposed) {
      image?.dispose();
      return;
    }
    if (image == null) {
      debugPrint('[cover] decode failed $url');
      _failures[url] = (_failures[url] ?? 0) + 1;
      return;
    }
    _failures.remove(url);
    _images[url] = image;
    _touch(url);
    _evict();
    onChanged?.call();
  }

  /// 解码在主 isolate：字节由 worker 以 `TransferableTypedData` 过线，
  /// `materialize()` 之后不再持有额外副本。
  Future<ui.Image?> _decode(String path) async {
    final TransferableTypedData? transferred = await _cache.readBytes(path);
    if (transferred == null) {
      return null;
    }
    final ByteBuffer data = transferred.materialize();
    final Uint8List bytes = data.asUint8List();
    if (bytes.isEmpty) {
      return null;
    }
    final ui.ImmutableBuffer buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      final ui.ImageDescriptor descriptor = await ui.ImageDescriptor.encoded(buffer);
      final ui.Codec codec = await descriptor.instantiateCodec(
        targetWidth: descriptor.width > decodeSize ? decodeSize : descriptor.width,
      );
      final ui.FrameInfo frame = await codec.getNextFrame();
      codec.dispose();
      return frame.image;
    } finally {
      buffer.dispose();
    }
  }

  void _touch(String url) {
    _order.remove(url);
    _order.add(url);
  }

  /// 淘汰不立即 `dispose`，见 [_retire]。
  void _evict() {
    while (_order.length > maxEntries) {
      final String oldest = _order.removeAt(0);
      final ui.Image? image = _images.remove(oldest);
      if (image != null) {
        _retire(image);
      }
    }
  }

  /// 退场图延后释放：正在栅格化或等在 GPU fence 上的那帧仍引用这张图，
  /// 当场 dispose 就是 use-after-free。摘出缓存后留两秒，引擎在跑就顺延一帧再计时。
  void _retire(ui.Image image) {
    _retired.add(image);
    Future<void>.delayed(_retireDelay, () {
      if (_disposed) {
        return;
      }
      final List<ui.Image> pending = List<ui.Image>.of(_retired);
      _retired.clear();
      for (final ui.Image image in pending) {
        image.dispose();
      }
    });
  }

  /// 宿主销毁时释放所有解码后的像素。
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    for (final ui.Image image in _images.values) {
      image.dispose();
    }
    for (final ui.Image image in _retired) {
      image.dispose();
    }
    _retired.clear();
    _images.clear();
    _order.clear();
    _loading.clear();
    _failures.clear();
  }
}
