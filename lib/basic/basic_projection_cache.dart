/// 单槽 identity 投影缓存（`docs/superpowers/plans/2026-11-29-discover-my-music-grid.md`
/// Task 4 Step 3）。
///
/// 只认**同一个对象引用**：同一份列表对象重复投影返回上一次的结果，换成**等长的新列表**
/// 也必须重算（长度相同不代表内容相同，所以绝不能用长度或内容摘要做键）。空列表常量
/// （`const <T>[]`）在 Dart 里是同一个对象，因此「空」也能命中缓存。
///
/// 一个缓存实例只服务一种投影形状；「我的音乐」lane 3（收藏歌单）与 lane 4（收藏专辑）
/// 的动作串编码了不同的 lane，必须各用一个实例，即使两边源列表都是同一个空常量。
final class IdentityProjectionCache<S extends Object, T> {
  S? _source;
  T? _value;
  bool _hasValue = false;

  /// 同一 `source` 对象返回上次的 `build` 结果；否则跑 `build` 并记住。
  ///
  /// `build` 应当返回不可变列表（`List.unmodifiable`/`const`），缓存结果会被
  /// 直接交给 HUD 帧，调用方不得原地改它。
  T project(S source, T Function(S source) build) {
    if (_hasValue && identical(source, _source)) {
      return _value as T;
    }
    final T value = build(source);
    _source = source;
    _value = value;
    _hasValue = true;
    return value;
  }

  /// 丢弃缓存（下一帧一定重算）。
  void clear() {
    _source = null;
    _value = null;
    _hasValue = false;
  }
}
