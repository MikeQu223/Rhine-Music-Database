/// 更新检查抽象；首版禁用，不做网络请求或设置项（计划 §3.10）。
library;

class ReleaseInfo {
  const ReleaseInfo({required this.version, this.url = '', this.notes = ''});

  final String version;
  final String url;
  final String notes;
}

abstract class UpdateService {
  bool get enabled;

  Future<ReleaseInfo?> check();

  Future<void> openReleasePage();
}

class DisabledUpdateService implements UpdateService {
  const DisabledUpdateService();

  @override
  bool get enabled => false;

  @override
  Future<ReleaseInfo?> check() async => null;

  @override
  Future<void> openReleasePage() async {
    // 首版没有可打开的发布页。
  }
}
