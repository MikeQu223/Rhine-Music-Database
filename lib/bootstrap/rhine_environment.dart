import 'package:flutter/foundation.dart';

import '../features/accounts/domain/account_scope.dart';

/// Node worker 的进程环境（计划 §3.2）。
///
/// 这四个值必须由 Dart 侧组装并随 `start` 命令一起下发。TMPDIR 指向应用可写
/// 的缓存目录；QQ/酷狗的设备状态文件固定在应用私有目录，避免每次启动重建设备
/// 身份；RHINE_KUGOU_EDITION 区分标准版与概念版。
@immutable
class RhineEnvironment {
  const RhineEnvironment({
    required this.tmpDir,
    required this.qqDeviceStatePath,
    required this.kugouDeviceStatePath,
    this.kugouEdition = KugouEdition.standard,
  });

  /// Node 运行时读取的环境变量名。
  static const String tmpDirKey = 'TMPDIR';
  static const String qqDeviceStatePathKey = 'RHINE_QQ_DEVICE_STATE_PATH';
  static const String kugouDeviceStatePathKey = 'RHINE_KUGOU_DEVICE_STATE_PATH';
  static const String kugouEditionKey = 'RHINE_KUGOU_EDITION';

  /// Node 可写的临时目录（Android 侧为 cacheDir/node-tmp）。
  final String tmpDir;

  /// QQ 设备身份状态文件（Android 侧为 filesDir/qq-device-state.json）。
  final String qqDeviceStatePath;

  /// 酷狗设备身份状态文件（Android 侧为 filesDir/kugou-device-state.json）。
  final String kugouDeviceStatePath;

  /// 酷狗版本；线协议使用 [KugouEdition.wire]（standard/lite）。
  final KugouEdition kugouEdition;

  /// 严格使用计划约定的四个键；不携带其他宿主环境。
  Map<String, String> toWorkerEnvironment() {
    return <String, String>{
      tmpDirKey: tmpDir,
      qqDeviceStatePathKey: qqDeviceStatePath,
      kugouDeviceStatePathKey: kugouDeviceStatePath,
      kugouEditionKey: kugouEdition.wire,
    };
  }

  /// 三个路径都必须非空，否则 Node 会把临时文件写到不可写目录。
  bool get isComplete {
    return tmpDir.trim().isNotEmpty &&
        qqDeviceStatePath.trim().isNotEmpty &&
        kugouDeviceStatePath.trim().isNotEmpty;
  }

  RhineEnvironment copyWith({
    String? tmpDir,
    String? qqDeviceStatePath,
    String? kugouDeviceStatePath,
    KugouEdition? kugouEdition,
  }) {
    return RhineEnvironment(
      tmpDir: tmpDir ?? this.tmpDir,
      qqDeviceStatePath: qqDeviceStatePath ?? this.qqDeviceStatePath,
      kugouDeviceStatePath: kugouDeviceStatePath ?? this.kugouDeviceStatePath,
      kugouEdition: kugouEdition ?? this.kugouEdition,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is RhineEnvironment &&
        other.tmpDir == tmpDir &&
        other.qqDeviceStatePath == qqDeviceStatePath &&
        other.kugouDeviceStatePath == kugouDeviceStatePath &&
        other.kugouEdition == kugouEdition;
  }

  @override
  int get hashCode =>
      Object.hash(tmpDir, qqDeviceStatePath, kugouDeviceStatePath, kugouEdition);

  @override
  String toString() =>
      'RhineEnvironment(tmpDir: $tmpDir, kugouEdition: ${kugouEdition.wire})';
}
