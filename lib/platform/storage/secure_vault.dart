/// 平台安全存储窄缝：只暴露凭据仓库需要的四个操作。
///
/// 生产实现把 `flutter_secure_storage` 隔离在此文件内，测试注入内存实现，
/// 避免测试触碰平台通道，也避免其他平台适配器直接依赖插件细节。
library;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// 凭据仓库所需的最小安全键值契约。
///
/// 值必须是调用方已经序列化好的字符串；实现不得把值写入日志。
abstract class SecureVault {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> delete(String key);

  Future<void> deleteAll();
}

/// `flutter_secure_storage` 实现。
///
/// 所有凭据共享一个专用 vault 命名空间，具体 provider/edition 的隔离由
/// [SecureVault] 的键完成（见 `FlutterSecureCredentialStore.storageKeyFor`）。
/// 这样 `deleteAll` 只会清空本应用的凭据 vault，不会误删其他插件的安全数据。
class FlutterSecureVault implements SecureVault {
  FlutterSecureVault({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              // Android：命名空间决定插件私有的 SharedPreferences 文件名与
              // Keystore 别名前缀；默认算法是 Keystore RSA-OAEP-SHA256 包裹
              // 数据密钥 + AES-GCM 数据加密（应用 minSdk 24，见
              // android/app/build.gradle.kts:159）。
              // resetOnError=false：单条记录不可解密时返回错误而不是清空
              // 全部账号；上层按“未登录”处理，不崩溃。
              aOptions: AndroidOptions(
                storageNamespace: vaultNamespace,
                resetOnError: false,
              ),
              // iOS/macOS Keychain：对齐 Qt iOS 的
              // kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly 语义，
              // 首次解锁后可用，且不随备份迁移。
              iOptions: IOSOptions(
                accountName: vaultNamespace,
                accessibility: KeychainAccessibility.first_unlock_this_device,
              ),
            );

  /// 稳定命名空间；一旦发布不得修改，否则已有凭据会“消失”。
  static const String vaultNamespace = 'rhine_credentials_v1';

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);

  // 实例级 options 是插件所有方法的默认值，deleteAll 只清本 vault。
  @override
  Future<void> deleteAll() => _storage.deleteAll();
}