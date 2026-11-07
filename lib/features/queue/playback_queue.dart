/// 播放队列核心：与 Qt PlaybackQueue.cpp 对齐的纯 Dart 状态机。
///
/// 只负责队列本身（来源替换、选择、历史、模式导航、按 ID 批量补全），
/// 播放器、歌词、持久化交给控制器与上层协作，便于单测与替换。
///
/// 身份规则沿用 M1 的 [MediaItem.key]（provider:kind:id）；因为队列只收
/// [MediaKind.song]，与 Qt 的 provider:id 一一对应。
library;

import 'dart:async';
import 'dart:math';

import '../../core/json.dart';
import '../../domain/domain.dart';
import 'queue_ports.dart';

/// 队列对外可见的不可变快照。
class QueueState {
  const QueueState({
    this.items = const <QueueItem>[],
    this.index = -1,
    this.mode = PlaybackMode.all,
    this.loading = false,
  });

  final List<QueueItem> items;
  final int index;
  final PlaybackMode mode;
  final bool loading;

  bool get isEmpty => items.isEmpty;

  bool get isNotEmpty => items.isNotEmpty;

  int get length => items.length;

  bool get hasCurrent => index >= 0 && index < items.length;

  QueueItem? get current => hasCurrent ? items[index] : null;

  Track? get currentTrack => current?.track;

  /// 与 Qt remove(row) 一致：正在播放的行不能移除。
  bool canRemove(int row) => row >= 0 && row < items.length && row != index;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! QueueState ||
        other.index != index ||
        other.mode != mode ||
        other.loading != loading ||
        other.items.length != items.length) {
      return false;
    }
    for (var row = 0; row < items.length; row++) {
      if (other.items[row] != items[row]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(index, mode, loading, deepHash(items));

  @override
  String toString() =>
      'QueueState(items=${items.length}, index=$index, mode=${mode.wire}, loading=$loading)';
}

/// 队列主体；所有方法同步完成，批量补全通过 [loadQueue] 异步进行。
class PlaybackQueue {
  PlaybackQueue({
    MusicProvider provider = MusicProvider.netease,
    PlaybackMode mode = PlaybackMode.all,
    Random? random,
    QueueTrackFetcher? fetcher,
    int batchSize = defaultBatchSize,
  })  : _provider = provider,
        _mode = mode,
        _random = random ?? Random(),
        _fetcher = fetcher,
        batchSize = _requireBatchSize(batchSize);

  /// 与 Qt FetchBatchSize 一致。
  static const int defaultBatchSize = 100;

  static int _requireBatchSize(int value) {
    if (value < 1) {
      throw ArgumentError.value(value, 'batchSize', '队列补全批量必须大于 0');
    }
    return value;
  }

  /// 与 Qt ShuffleHistoryLimit 一致。
  static const int shuffleHistoryLimit = 200;

  final int batchSize;
  Random _random;
  QueueTrackFetcher? _fetcher;
  MusicProvider _provider;
  PlaybackMode _mode;

  final List<QueueItem> _items = <QueueItem>[];
  int _index = -1;
  bool _loading = false;
  String _selectedKey = '';
  final List<String> _history = <String>[];
  List<String> _ids = <String>[];
  List<String> _missing = <String>[];
  final Map<String, Track> _resolved = <String, Track>{};
  int _generation = 0;
  Object? _loadError;

  /// 一次性状态回调；控制器改用监听者集合，测试可留空。
  void Function(QueueState state)? onChanged;

  final Set<void Function(QueueState)> _stateListeners =
      <void Function(QueueState)>{};

  /// 追加状态监听者；任意顺序增删都不会污染别人的槽位。
  void addStateListener(void Function(QueueState) listener) {
    _stateListeners.add(listener);
  }

  bool removeStateListener(void Function(QueueState) listener) =>
      _stateListeners.remove(listener);

  bool get hasStateListeners => _stateListeners.isNotEmpty;

  MusicProvider get provider => _provider;

  set provider(MusicProvider value) => _switchProvider(value);

  /// 切换平台：丢弃不兼容条目、隔离在途补全，并尽量保留同一平台的选中项。
  ///
  /// provider 与 generation 必须同增：[_fetchNext] 的 provider 形参依赖该
  /// 不变量与 [_provider] 保持一致，否则迟到批次会按错误平台出版。
  void _switchProvider(MusicProvider target, {bool notify = true}) {
    if (target == _provider) {
      return;
    }
    final previousKey = current?.identity ?? _selectedKey;
    _provider = target;
    _generation++;
    _loading = false;
    _loadError = null;
    _history.clear();
    final kept = <QueueItem>[
      for (final item in _items)
        if (item.track.provider == target.wire) item,
    ];
    _items
      ..clear()
      ..addAll(kept);
    _index = -1;
    var selection = '';
    if (previousKey.isNotEmpty) {
      final row = _indexOfKey(previousKey);
      if (row >= 0) {
        _index = row;
        selection = previousKey;
      }
    }
    _selectedKey = selection;
    _resetIdsFromItems();
    if (notify) {
      _notify();
    }
  }

  QueueTrackFetcher? get fetcher => _fetcher;

  set fetcher(QueueTrackFetcher? value) => _fetcher = value;

  /// 随机源可注入，测试里固定种子以复现打乱结果。
  Random get random => _random;

  set random(Random value) => _random = value;

  PlaybackMode get mode => _mode;

  List<QueueItem> get items => List<QueueItem>.unmodifiable(_items);

  int get index => _index;

  bool get loading => _loading;

  bool get isEmpty => _items.isEmpty;

  /// 上次补全失败的原因；成功加载或 [cancelLoad] 后清空。
  Object? get loadError => _loadError;

  List<String> get shuffleHistory => List<String>.unmodifiable(_history);

  QueueItem? get current {
    if (_index < 0 || _index >= _items.length) {
      return null;
    }
    return _items[_index];
  }

  Track? get currentTrack => current?.track;

  /// 是否还能前进；off 模式下末行之后视为播完。
  bool get hasNext =>
      _items.isNotEmpty &&
      !(_mode == PlaybackMode.off && _index >= _items.length - 1);

  /// 是否还能后退；随机模式沿播放历史，其余模式只要非空即可。
  bool get hasPrevious => _items.isNotEmpty;

  QueueState get state => QueueState(
        items: List<QueueItem>.unmodifiable(_items),
        index: _index,
        mode: _mode,
        loading: _loading,
      );

  /// 解析「条目」为歌曲：接受 Track、MediaItem 与规范化 JSON。
  static Track? _asTrack(Object? value) {
    if (value is Track) {
      return value;
    }
    if (value is QueueItem) {
      return value.track;
    }
    if (value is MediaItem) {
      return value.isSong ? Track.fromItem(value) : null;
    }
    final map = asJsonMap(value);
    if (map != null) {
      final kind = asString(map['kind']);
      if (kind.isNotEmpty && kind != MediaKind.song.wire) {
        return null;
      }
    }
    return MediaItemCodec.track(value);
  }

  /// 与 Qt sanitized 一致：只收歌曲、去重并保持顺序。
  List<QueueItem> _sanitize(Iterable<Object?> values) {
    final seen = <String>{};
    final result = <QueueItem>[];
    for (final value in values) {
      final track = _asTrack(value);
      if (track == null || !track.isSong || track.id.isEmpty) {
        continue;
      }
      if (!seen.add(track.key)) {
        continue;
      }
      result.add(QueueItem(track: track));
    }
    return result;
  }

  String _selectionKey(Object? item) => _asTrack(item)?.key ?? '';

  /// 以当前条目重建 ID 镜像；未落地的补全请求一并丢弃。
  void _resetIdsFromItems() {
    _resolved.clear();
    _ids = <String>[];
    for (final item in _items) {
      _resolved[item.identity] = item.track;
      _ids.add(item.track.id);
    }
    _missing = <String>[];
  }

  /// 把条目注册进 ID 镜像，保持「条目顺序 ⊆ ID 顺序」的对应关系。
  ///
  /// 插入位优先取 [afterItem] 之后；锚点不在镜像里时退回 [atIndex]；
  /// 都未给出则追加到末尾。
  void _registerItemId(
    QueueItem item, {
    QueueItem? afterItem,
    int? atIndex,
  }) {
    final track = item.track;
    if (!track.isSong || track.id.isEmpty || track.provider != _provider.wire) {
      return;
    }
    _resolved[track.key] = track;
    _ids.removeWhere((id) => _keyForId(_provider, id) == track.key);
    final at = atIndex ?? _ids.length;
    var insertAt = at < 0 ? 0 : (at > _ids.length ? _ids.length : at);
    if (afterItem != null) {
      final anchor = _ids.indexWhere(
        (id) => _keyForId(_provider, id) == afterItem.identity,
      );
      if (anchor >= 0) {
        insertAt = anchor + 1;
      }
    }
    _ids.insert(insertAt, track.id);
  }

  int _indexOfKey(String key) {
    for (var row = 0; row < _items.length; row++) {
      if (_items[row].identity == key) {
        return row;
      }
    }
    return -1;
  }

  /// 队列内查找同一首歌曲的行号；找不到返回 -1。
  int indexOfIdentity(String identity) => _indexOfKey(identity);

  void _publish(
    Iterable<QueueItem> values,
    String selectedKey, {
    bool notify = true,
  }) {
    _items
      ..clear()
      ..addAll(values);
    _index = -1;
    if (selectedKey.isNotEmpty) {
      final row = _indexOfKey(selectedKey);
      if (row >= 0) {
        _index = row;
      }
    }
    _selectedKey = selectedKey;
    if (notify) {
      _notify();
    }
  }

  void _notify() {
    onChanged?.call(state);
    if (_stateListeners.isEmpty) {
      return;
    }
    for (final listener
        in List<void Function(QueueState)>.of(_stateListeners)) {
      listener(state);
    }
  }

  /// 来源整体替换；不给 selected 时没有当前曲（与 Qt replace 一致）。
  void replace(Iterable<Object?> values, {Object? selected}) {
    cancelLoad(notify: false);
    _history.clear();
    _publish(_sanitize(values), _selectionKey(selected));
    _resetIdsFromItems();
  }

  /// 从会话快照恢复；deferred 项只留 ID，hydrate 时再按 ID 补齐。
  ///
  /// deferred 条目可能只带 id（没有 title 无法构造 Track）；这里单独识别。
  static String? _stubId(Map<String, Object?>? map) {
    if (map == null || !asBool(map['deferred'])) {
      return null;
    }
    final kind = asString(map['kind']);
    if (kind.isNotEmpty && kind != MediaKind.song.wire) {
      return null;
    }
    final id = asString(map['id']);
    if (id.isEmpty || !_isValidSongId(id)) {
      return null;
    }
    return id;
  }

  static bool _isDeferred(Map<String, Object?>? map, Track track) =>
      asBool(map?['deferred']) || asBool(track.extra['deferred']);

  /// 平台只由调用方显式指定或首个合法条目推断；其余平台的条目、ID 与选中项
  /// 全部丢弃，避免混合快照把队列带到错误的解析端口。
  void restore(
    Iterable<Object?> saved, {
    int savedIndex = 0,
    bool hydrate = false,
    MusicProvider? provider,
  }) {
    cancelLoad(notify: false);
    _history.clear();
    final entries = saved.toList(growable: false);
    var inferred = _provider;
    var hasInferred = false;
    for (final entry in entries) {
      final track = _asTrack(entry);
      final map = asJsonMap(entry);
      final id = track != null && track.isSong && track.id.isNotEmpty
          ? track.id
          : _stubId(map);
      if (id == null || id.isEmpty) {
        continue;
      }
      if (!hasInferred) {
        final wire =
            track?.provider ?? asString(map?['provider'], _provider.wire);
        inferred = MusicProvider.parse(wire, fallback: _provider);
        hasInferred = true;
      }
    }
    final target = provider ?? inferred;
    // 紧随其后的 _publish 必然通知，静音中间态。
    _switchProvider(target, notify: false);
    final complete = <QueueItem>[];
    final completeKeys = <String>{};
    final ids = <String>[];
    final seen = <String>{};
    for (final entry in entries) {
      final map = asJsonMap(entry);
      final track = _asTrack(entry);
      final hasTrack = track != null && track.isSong && track.id.isNotEmpty;
      final id = hasTrack ? track.id : _stubId(map);
      if (id == null || id.isEmpty) {
        continue;
      }
      final wire = hasTrack
          ? track.provider
          : asString(map?['provider'], _provider.wire);
      if (wire != target.wire) {
        continue;
      }
      final key = _keyForId(target, id);
      // 同一首可能先出现 ID-only stub、后出现完整条目；条目不能被 stub 挤掉。
      if (seen.add(key)) {
        ids.add(id);
      }
      if (hasTrack && !_isDeferred(map, track) && completeKeys.add(key)) {
        complete.add(QueueItem(track: track));
      }
    }
    var selectedKey = '';
    if (savedIndex >= 0 && savedIndex < entries.length) {
      final entry = entries[savedIndex];
      final track = _asTrack(entry);
      final map = asJsonMap(entry);
      final hasTrack = track != null && track.isSong && track.id.isNotEmpty;
      final id = hasTrack ? track.id : _stubId(map);
      final wire = hasTrack
          ? track.provider
          : asString(map?['provider'], _provider.wire);
      if (id != null && id.isNotEmpty && wire == target.wire) {
        // deferred 项没有完整条目，选中身份由 ID 镜像在补全后落位。
        selectedKey = _keyForId(target, id);
      }
    }
    _publish(complete, selectedKey, notify: false);
    _ids = List<String>.of(ids);
    _resolved
      ..clear()
      ..addEntries(complete.map((item) => MapEntry(item.identity, item.track)));
    _missing = <String>[
      for (final id in _ids)
        if (!_resolved.containsKey(_keyForId(target, id))) id,
    ];
    _notify();
    if (hydrate && ids.isNotEmpty) {
      unawaited(loadQueue(
        ids,
        known: complete.map((item) => item.track),
        provider: target,
      ));
    }
  }

  /// 按 ID 顺序建立队列并补全缺失歌曲；[known] 里已有的直接复用。
  ///
  /// 与 Qt 一致：先发布已知项让其立即可见，再每 [batchSize] 首批量补全；
  /// 某批失败即整批中止，不生成占位条目。
  Future<void> loadQueue(
    List<String> ids, {
    Iterable<Track> known = const <Track>[],
    MusicProvider? provider,
  }) async {
    final currentKey = current?.identity ?? '';
    // 只有「没有当前曲」时 _selectedKey 才是待落位的 deferred 选中。
    final pendingKey = currentKey.isEmpty ? _selectedKey : '';
    final currentTrack = current?.track;
    cancelLoad(notify: false);
    // 只有当前曲能决定补全端口；known 里可能混入外平台条目，
    // 用它推断会让整份歌单被带到错误的平台。
    final target = provider ??
        (currentTrack == null
            ? _provider
            : MusicProvider.parse(currentTrack.provider, fallback: _provider));
    // 紧随其后的 _publishResolved 必然通知，静音中间态。
    _switchProvider(target, notify: false);
    _ids = <String>[];
    _missing = <String>[];
    _resolved.clear();
    _selectedKey = '';
    final seenIds = <String>{};
    var validIds = 0;
    var invalidIds = 0;
    for (final id in ids) {
      if (id.isEmpty) {
        continue;
      }
      if (!_isValidSongId(id)) {
        invalidIds++;
        continue;
      }
      validIds++;
      if (seenIds.add(_keyForId(target, id))) {
        _ids.add(id);
      }
    }
    if (invalidIds > 0 && validIds == 0 && _loadError == null) {
      _loadError = const MusicFailure(
        kind: MusicFailureKind.provider,
        message: '队列请求的歌曲 ID 无效',
      );
    }
    // 当前曲总是保留；deferred 选中项只在本次请求确实包含它时保留，
    // 否则旧快照的待落位身份会污染无关歌单，让 index 永远停在 -1。
    final keepSelection = currentKey.startsWith('${target.wire}:')
        ? currentKey
        : (pendingKey.startsWith('${target.wire}:') &&
                _ids.any((id) => _keyForId(target, id) == pendingKey)
            ? pendingKey
            : '');
    _selectedKey = keepSelection;
    // 当前曲与已知项必须保留：补全只按 ID 重建，不能把它们挤掉。
    _absorbKnown(<Track>[
      if (currentTrack != null && currentTrack.provider == target.wire)
        currentTrack,
      ...known,
    ]);
    for (final id in _ids) {
      if (!_resolved.containsKey(_keyForId(target, id))) {
        _missing.add(id);
      }
    }
    _publishResolved(selectedKey: keepSelection);
    if (_missing.isEmpty) {
      _loading = false;
      return;
    }
    final fetcher = _fetcher;
    if (fetcher == null) {
      _loading = false;
      _loadError = const MusicFailure(
        kind: MusicFailureKind.unsupported,
        message: '缺少队列补全端口，无法加载歌曲详情',
      );
      _notify();
      return;
    }
    // 代际必须在通知监听者之前捕获：回调里可能已切平台/取消加载。
    final generation = _generation;
    _loading = true;
    _notify();
    await _fetchNext(generation, target);
  }

  static String _keyForId(MusicProvider provider, String id) =>
      '${provider.wire}:${MediaKind.song.wire}:$id';

  /// 只接受可直接用于请求的歌曲 ID：非空、长度受限、无空白/控制字符与路径分隔符。
  static bool _isValidSongId(String id) {
    if (id.isEmpty || id.length > 128) {
      return false;
    }
    for (final unit in id.codeUnits) {
      if (unit <= 0x20 || unit == 0x7f) {
        return false;
      }
      if (unit == 0x2f || unit == 0x5c || unit == 0x3f || unit == 0x23) {
        return false;
      }
    }
    return true;
  }

  void _absorbKnown(Iterable<Track> tracks) {
    for (final track in tracks) {
      if (!track.isSong || track.id.isEmpty) {
        continue;
      }
      if (track.provider != _provider.wire) {
        continue;
      }
      _resolved[track.key] = track;
      final key = _keyForId(_provider, track.id);
      if (!_ids.any((id) => _keyForId(_provider, id) == key)) {
        _ids.add(track.id);
      }
    }
  }

  /// 吸收一条补全结果；未请求过的曲目一律丢弃。
  void _absorbFetched(Track track, Set<String> requestedKeys) {
    if (!track.isSong || track.id.isEmpty) {
      return;
    }
    if (!requestedKeys.contains(track.key)) {
      return;
    }
    _resolved[track.key] = track;
  }

  void _publishResolved({String? selectedKey}) {
    final previous = current;
    final selected = selectedKey ?? previous?.identity ?? _selectedKey;
    final result = <QueueItem>[];
    final seen = <String>{};
    for (final id in _ids) {
      final track = _resolved[_keyForId(_provider, id)];
      if (track == null) {
        continue;
      }
      if (!seen.add(track.key)) {
        continue;
      }
      result.add(QueueItem(track: track));
    }
    _publish(result, selected);
  }

  Future<void> _fetchNext(int generation, MusicProvider provider) async {
    final fetcher = _fetcher;
    while (true) {
      if (generation != _generation) {
        return;
      }
      if (_missing.isEmpty) {
        _loading = false;
        if (_index < 0 &&
            _selectedKey.isNotEmpty &&
            !_resolved.containsKey(_selectedKey)) {
          // 等待落位的选中项最终没被解析出来，清掉以免永久卡住。
          _selectedKey = '';
        }
        _publishResolved();
        return;
      }
      if (fetcher == null) {
        _loading = false;
        _loadError = const MusicFailure(
          kind: MusicFailureKind.unsupported,
          message: '缺少队列补全端口，无法加载歌曲详情',
        );
        _publishResolved();
        return;
      }
      final batch = _missing.take(batchSize).toList(growable: false);
      _missing = _missing.skip(batch.length).toList(growable: false);
      final requestedKeys =
          batch.map((id) => _keyForId(provider, id)).toSet();
      List<Track> fetched;
      try {
        fetched = await fetcher.fetchTracks(batch, provider: provider);
      } catch (error) {
        if (generation != _generation) {
          return;
        }
        _loading = false;
        _loadError = error;
        _publishResolved();
        return;
      }
      if (generation != _generation) {
        return;
      }
      var mismatched = 0;
      for (final track in fetched) {
        if (!track.isSong || track.id.isEmpty) {
          continue;
        }
        if (track.provider != provider.wire) {
          mismatched++;
          continue;
        }
        _absorbFetched(track, requestedKeys);
      }
      if (mismatched > 0) {
        _loadError ??= MusicFailure(
          kind: MusicFailureKind.provider,
          message: '队列补全返回了不匹配的曲目，已忽略',
          details: <String, Object?>{'rejected': mismatched},
        );
      }
      _publishResolved();
    }
  }

  /// 取消进行中的补全；迟到响应由 generation 隔离。
  ///
  /// 默认在确有 loading/错误时通知监听者，供播放器立即撤下 loading；
  /// 整体替换/恢复等会紧接着发布新状态，传 [notify] = false 避免连续刷新。
  void cancelLoad({bool notify = true}) {
    final wasActive = _loading || _loadError != null;
    _generation++;
    _loading = false;
    _loadError = null;
    // 没有在途加载时保持镜像与待落位身份：取消不存在的加载不应改状态。
    if (wasActive) {
      _resetIdsFromItems();
      _selectedKey = '';
      if (notify) {
        _notify();
      }
    }
  }

  /// 选择行；非法行返回 false，与当前行相同返回 true 且不重复记历史。
  bool select(int row) => moveTo(row);

  /// 与 Qt moveTo 一致：行相同直接返回（连历史都不记）。
  bool moveTo(int row, {bool remember = true}) {
    if (row < 0 || row >= _items.length) {
      return false;
    }
    if (row == _index) {
      return true;
    }
    if (remember) {
      _rememberCurrent();
    }
    _index = row;
    _selectedKey = _items[row].identity;
    _notify();
    return true;
  }

  /// 选曲：已在队列则移动，否则追加到末尾（Qt selectTrack 语义）。
  bool selectTrack(Track track) {
    if (!track.isSong || track.id.isEmpty) {
      return false;
    }
    if (_index >= 0 && _items[_index].identity == track.key) {
      return true;
    }
    final row = _indexOfKey(track.key);
    if (row >= 0) {
      if (track.provider != _provider.wire) {
        // 队列可能仍暂存着旧平台的行；选中它需要先把解析端口迁过去，
        // 否则补全出版会把这行静默丢掉。
        _switchProvider(
          MusicProvider.parse(track.provider, fallback: _provider),
          notify: false,
        );
        final relocated = _indexOfKey(track.key);
        return relocated >= 0 ? moveTo(relocated) : false;
      }
      return moveTo(row);
    }
    // 新增曲目必须属于当前平台，否则补全出版时会静默消失。
    if (track.provider != _provider.wire) {
      return false;
    }
    _rememberCurrent();
    final item = QueueItem(track: track);
    _items.add(item);
    _registerItemId(item);
    _index = _items.length - 1;
    _selectedKey = track.key;
    _notify();
    return true;
  }

  /// 插入队列：next 为 true 时插到当前曲之后，否则追加到末尾。
  ///
  /// 同一首歌已在队列时先移除旧位置（当前曲除外，重复入队当前曲返回 false）；
  /// 跨平台曲目一律拒绝（移动端没有本地音乐，平台守卫与 Qt 一致）。
  bool enqueue(Track track, {bool next = false}) {
    if (!track.isSong || track.id.isEmpty) {
      return false;
    }
    // 与 selectTrack 一致：拒绝不匹配平台的曲目，而不是返回成功再丢 id。
    if (track.provider != _provider.wire) {
      return false;
    }
    final existing = _indexOfKey(track.key);
    if (existing >= 0) {
      if (existing == _index) {
        return false;
      }
      final removed = _items.removeAt(existing);
      _ids.removeWhere((id) => _keyForId(_provider, id) == removed.identity);
      _resolved.remove(removed.identity);
      if (existing < _index) {
        _index--;
      }
    }
    final position = next ? max(0, _index + 1) : _items.length;
    final safePosition = position < 0
        ? 0
        : (position > _items.length ? _items.length : position);
    final item = QueueItem(track: track);
    _items.insert(safePosition, item);
    _registerItemId(
      item,
      afterItem: next && safePosition > 0 ? _items[safePosition - 1] : null,
      atIndex: next && safePosition == 0 ? 0 : null,
    );
    _notify();
    return true;
  }

  /// 移除行；当前曲与越界行不可移除（与 Qt 一致）。
  bool remove(int row) {
    if (row < 0 || row >= _items.length || row == _index) {
      return false;
    }
    final removed = _items.removeAt(row);
    _ids.removeWhere((id) => _keyForId(_provider, id) == removed.identity);
    _resolved.remove(removed.identity);
    if (row < _index) {
      _index--;
    }
    _notify();
    return true;
  }

  /// 同曲信息刷新（封面、音质等），不改变顺序。
  bool updateCurrent(Track track) {
    final item = current;
    if (item == null || item.identity != track.key) {
      return false;
    }
    _items[_index] = QueueItem(track: track);
    _resolved[track.key] = track;
    _notify();
    return true;
  }

  /// 清空后续：只保留当前曲（Qt clearUpcoming 语义）。
  void clearUpcoming([Track? currentTrack]) {
    final item = current ??
        (currentTrack == null ? null : QueueItem(track: currentTrack));
    cancelLoad(notify: false);
    _history.clear();
    _items.clear();
    _index = -1;
    _selectedKey = '';
    if (item != null && item.track.isSong) {
      _items.add(item);
      _index = 0;
      _selectedKey = item.identity;
    }
    _resetIdsFromItems();
    _notify();
  }

  void clear() {
    cancelLoad(notify: false);
    _history.clear();
    _items.clear();
    _index = -1;
    _selectedKey = '';
    _resetIdsFromItems();
    _notify();
  }

  bool setMode(PlaybackMode mode) {
    if (mode == _mode) {
      return false;
    }
    _mode = mode;
    _notify();
    return true;
  }

  void _rememberCurrent() {
    final item = current;
    if (item == null) {
      return;
    }
    final key = item.identity;
    if (_history.isNotEmpty && _history.last == key) {
      return;
    }
    _history.add(key);
    while (_history.length > shuffleHistoryLimit) {
      _history.removeAt(0);
    }
  }

  int _takeShuffledPrevious() {
    while (_history.isNotEmpty) {
      final key = _history.removeLast();
      final row = _indexOfKey(key);
      if (row >= 0 && row != _index) {
        return row;
      }
    }
    return -1;
  }

  /// 上一首/下一首的行号；返回 -1 表示队列已播完（仅 off 模式）。
  ///
  /// 与 Qt 一致：单曲循环下前进后退都停在当前曲；随机后退沿真实播放历史。
  int navigate(int direction) {
    if (_items.isEmpty) {
      return -1;
    }
    if (direction == 0) {
      return _index >= 0 ? _index : -1;
    }
    if (_mode == PlaybackMode.one) {
      return _index >= 0 ? _index : 0;
    }
    if (_mode == PlaybackMode.shuffle && direction < 0) {
      final previous = _takeShuffledPrevious();
      if (previous >= 0) {
        moveTo(previous, remember: false);
        return previous;
      }
    }
    final count = _items.length;
    var selected = _index + direction;
    if (_mode == PlaybackMode.shuffle && direction > 0 && count > 1) {
      selected = (_index + 1 + _random.nextInt(count - 1)) % count;
    }
    if (selected >= count && _mode == PlaybackMode.off) {
      return -1;
    }
    selected = ((selected % count) + count) % count;
    if (!moveTo(selected)) {
      return -1;
    }
    return selected;
  }
}
