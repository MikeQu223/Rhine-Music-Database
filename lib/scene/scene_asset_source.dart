import 'dart:typed_data';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;

/// 场景资源读取入口。
///
/// 不直接依赖 Flutter 的资源清单，便于静态测试注入内存资源，也避免在
/// pubspec 尚未注册 Assets/android-3d/** 时把加载失败误判为“设备不支持”。
abstract interface class SceneAssetSource {
  Future<Uint8List> read(String assetPath);
}

/// 从 Flutter asset bundle 读取场景资源。
///
/// 注意：M0 必须在 pubspec.yaml 注册 `Assets/android-3d/`；本任务不修改
/// pubspec。未注册时读取会抛出异常，由上层转换为 [SceneUnavailable]，
/// 不能静默改用 2D 资源。
final class BundleSceneAssetSource implements SceneAssetSource {
  const BundleSceneAssetSource({AssetBundle? bundle}) : _bundle = bundle;

  final AssetBundle? _bundle;

  @override
  Future<Uint8List> read(String assetPath) async {
    final data = await (_bundle ?? rootBundle).load(assetPath);
    // 复制而不是返回 ByteData 的视图：调用方改写返回值时不能污染缓存，
    // 否则同一 fixture 的第二次读取会得到被改过的字节。
    return Uint8List.fromList(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  }
}

/// 内存资源源；用于静态单测和离线 fixture 回放。
final class MemorySceneAssetSource implements SceneAssetSource {
  MemorySceneAssetSource(Map<String, List<int>> assets)
      : _assets = <String, Uint8List>{
          for (final entry in assets.entries)
            entry.key: Uint8List.fromList(entry.value),
        };

  final Map<String, Uint8List> _assets;

  @override
  Future<Uint8List> read(String assetPath) async {
    final bytes = _assets[assetPath];
    if (bytes == null) {
      throw StateError('Missing scene asset: $assetPath');
    }
    return Uint8List.fromList(bytes);
  }
}
