/// 播放模式、队列条目、浏览状态与会话快照；字段与 Qt 会话 JSON 对齐。
library;

import '../../core/json.dart';
import '../provider.dart';
import 'library_item.dart';

enum PlaybackMode {
  all('all', '列表循环'),
  one('one', '单曲循环'),
  off('off', '顺序播放'),
  shuffle('shuffle', '随机播放');

  const PlaybackMode(this.wire, this.label);

  final String wire;
  final String label;

  static PlaybackMode parse(Object? value) {
    for (final mode in PlaybackMode.values) {
      if (mode.wire == value) {
        return mode;
      }
    }
    return PlaybackMode.all;
  }
}

class QueueItem {
  const QueueItem({required this.track});

  final Track track;

  String get id => track.id;

  String get title => track.title;

  String get artist => track.artistsLabel;

  /// 与队列查找、洗牌历史、会话恢复共用 MediaItem.key（provider:kind:id）。
  /// 队列只收歌曲，故与 Qt PlaybackQueue::identity（provider:id）在歌曲域一一对应。
  String get identity => track.key;

  Duration get duration => track.duration;

  Map<String, Object?> toJson() => track.toJson();

  factory QueueItem.fromJson(Object? value) {
    final track = MediaItemCodec.track(value);
    if (track == null) {
      throw const FormatException('队列条目缺少有效歌曲');
    }
    return QueueItem(track: track);
  }

  @override
  bool operator ==(Object other) => other is QueueItem && other.track == track;

  @override
  int get hashCode => track.hashCode;
}

/// 浏览状态只保存可恢复的定位信息，不保存整页列表，避免会话文件失控。
class BrowseSnapshot {
  const BrowseSnapshot({
    this.provider = MusicProvider.netease,
    this.tab = 'discover',
    this.keyword = '',
    this.searchKind = 'song',
    this.selectedLane = '',
    this.laneOffsets = const <String, int>{},
    this.discoverTab = 'playlists',
    this.discoverOffset = 0,
    this.discoverCategory = '全部',
    // Qt 新歌速递默认地区是 "5"（MusicDiscover.h newSongArea = "5"）。
    this.newSongArea = '5',
    this.current,
  });

  final MusicProvider provider;
  final String tab;
  final String keyword;
  final String searchKind;
  /// 选中车道键；若该车道有记录偏移，键须与 [laneOffsets] 中的键一致。
  /// 空串表示未选择。Dart 旧模型把车道写成 int（默认 0），读入时 0 归为未选择；
  /// 字符串原样保留（'0' 仍是 '0'）。Qt 会话的 0 是「搜索结果」列，将来若导入
  /// Qt 档不能沿用本条归一，须保留 '0'。
  final String selectedLane;
  final Map<String, int> laneOffsets;
  final String discoverTab;
  final int discoverOffset;
  final String discoverCategory;
  final String newSongArea;
  final MediaItem? current;

  Map<String, Object?> toJson() => <String, Object?>{
        'provider': provider.wire,
        'tab': tab,
        'keyword': keyword,
        'searchKind': searchKind,
        'selectedLane': selectedLane,
        'laneOffsets': laneOffsets,
        'discoverTab': discoverTab,
        'discoverOffset': discoverOffset,
        'discoverCategory': discoverCategory,
        'newSongArea': newSongArea,
        'current': current?.toJson(),
      };

  factory BrowseSnapshot.fromJson(Object? value) {
    final map = asJsonMap(value) ?? const <String, Object?>{};
    final offsets = <String, int>{};
    final rawOffsets = asJsonMap(map['laneOffsets']);
    if (rawOffsets != null) {
      rawOffsets.forEach((key, item) => offsets[key] = asInt(item));
    }
    return BrowseSnapshot(
      provider: MusicProvider.parse(map['provider']),
      tab: asString(map['tab'], 'discover'),
      keyword: asString(map['keyword']),
      searchKind: asString(map['searchKind'], 'song'),
      selectedLane: _laneKey(map['selectedLane']),
      laneOffsets: Map<String, int>.unmodifiable(offsets),
      discoverTab: asString(map['discoverTab'], 'playlists'),
      discoverOffset: asInt(map['discoverOffset']),
      discoverCategory: asString(map['discoverCategory'], '全部'),
      newSongArea: asString(map['newSongArea'], '5'),
      current: MediaItemCodec.fromJson(map['current']),
    );
  }

  /// 兼容 Dart 旧模型的数字车道序号：字符串原样返回；数字（有限）向零截断后
  /// 转十进制字符串，≤0 归为空串（旧模型默认 0 且 lib 内从无其它赋值）。
  /// 非有限数字（1e401 解码成 Infinity）拒收，避免 toInt 抛错拖垮整档恢复。
  static String _laneKey(Object? value) {
    if (value is String) {
      return value;
    }
    if (value is num && value.isFinite) {
      final int index = value.toInt();
      return index <= 0 ? '' : index.toString();
    }
    return '';
  }

  @override
  bool operator ==(Object other) =>
      other is BrowseSnapshot &&
      other.provider == provider &&
      other.tab == tab &&
      other.keyword == keyword &&
      other.searchKind == searchKind &&
      other.selectedLane == selectedLane &&
      deepEquals(other.laneOffsets, laneOffsets) &&
      other.discoverTab == discoverTab &&
      other.discoverOffset == discoverOffset &&
      other.discoverCategory == discoverCategory &&
      other.newSongArea == newSongArea &&
      other.current == current;

  @override
  int get hashCode => Object.hash(
        provider,
        tab,
        keyword,
        searchKind,
        selectedLane,
        deepHash(laneOffsets),
        discoverTab,
        discoverOffset,
        discoverCategory,
        newSongArea,
        current,
      );
}

/// 会话语义：provider/edition/uid + 播放器 7 字段 + 浏览定位。
class SessionSnapshot {
  const SessionSnapshot({
    this.version = schemaVersion,
    this.provider = MusicProvider.netease,
    this.edition = 'standard',
    this.uid = '',
    this.current,
    this.queue = const <QueueItem>[],
    this.index = 0,
    this.mode = PlaybackMode.all,
    this.position = Duration.zero,
    this.requested = false,
    this.preview = false,
    this.browse = const BrowseSnapshot(),
  });

  static const int schemaVersion = 1;

  /// Qt 侧允许的最大位置（毫秒），超出视为损坏记录。
  static const int maxPositionMs = 1000000000000;

  final int version;
  final MusicProvider provider;
  final String edition;
  final String uid;
  final Track? current;
  final List<QueueItem> queue;
  final int index;
  final PlaybackMode mode;
  final Duration position;
  final bool requested;
  final bool preview;
  final BrowseSnapshot browse;

  factory SessionSnapshot.empty(MusicProvider provider) =>
      SessionSnapshot(provider: provider, browse: BrowseSnapshot(provider: provider));

  bool get hasPlayback => current != null || queue.isNotEmpty;

  /// 越界索引或空队列一律归零，恢复时不跳到错误曲目。
  int get safeIndex {
    if (queue.isEmpty) {
      return 0;
    }
    if (index < 0) {
      return 0;
    }
    if (index >= queue.length) {
      return queue.length - 1;
    }
    return index;
  }

  Track? get currentTrack {
    if (current != null) {
      return current;
    }
    if (queue.isEmpty) {
      return null;
    }
    return queue[safeIndex].track;
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'version': version,
        'provider': provider.wire,
        'edition': edition,
        'uid': uid,
        'current': current?.toJson(),
        'queue': queue.map((item) => item.toJson()).toList(growable: false),
        'index': safeIndex,
        'mode': mode.wire,
        'position': position.inMilliseconds,
        'requested': requested,
        'preview': preview,
        'browse': browse.toJson(),
      };

  /// 损坏字段退化而不抛错：宁愿丢一条队列，也不让应用启动失败。
  factory SessionSnapshot.fromJson(Object? value) {
    final map = asJsonMap(value);
    if (map == null) {
      return const SessionSnapshot();
    }
    final provider = MusicProvider.parse(map['provider']);
    final queue = <QueueItem>[];
    for (final entry in asJsonList(map['queue'])) {
      final track = MediaItemCodec.track(entry);
      if (track == null || track.provider != provider.wire) {
        continue;
      }
      queue.add(QueueItem(track: track));
    }
    final rawCurrent = MediaItemCodec.track(map['current']);
    final current = rawCurrent != null && rawCurrent.provider == provider.wire ? rawCurrent : null;
    // 切换过 provider 的旧档不得沿用别的源的浏览定位（如 newSongArea 是源内 id）。
    final rawBrowse = BrowseSnapshot.fromJson(map['browse']);
    final browse = rawBrowse.provider == provider ? rawBrowse : BrowseSnapshot(provider: provider);
    final rawPosition = asInt(map['position']);
    final position = rawPosition < 0 || rawPosition > maxPositionMs
        ? Duration.zero
        : Duration(milliseconds: rawPosition);
    return SessionSnapshot(
      version: asInt(map['version'], schemaVersion),
      provider: provider,
      edition: asString(map['edition'], 'standard'),
      uid: asString(map['uid']),
      current: current,
      queue: List<QueueItem>.unmodifiable(queue),
      index: asInt(map['index']),
      mode: PlaybackMode.parse(map['mode']),
      position: position,
      requested: asBool(map['requested']),
      preview: asBool(map['preview']),
      browse: browse,
    );
  }

  /// 区分「未传」与「显式传 null」：copyWith(current: null) 表示清空当前曲目，
  /// 而未传 current 时保持原值。
  static const Object _unset = Object();

  SessionSnapshot copyWith({
    MusicProvider? provider,
    String? edition,
    String? uid,
    Object? current = _unset,
    List<QueueItem>? queue,
    int? index,
    PlaybackMode? mode,
    Duration? position,
    bool? requested,
    bool? preview,
    BrowseSnapshot? browse,
  }) =>
      SessionSnapshot(
        version: version,
        provider: provider ?? this.provider,
        edition: edition ?? this.edition,
        uid: uid ?? this.uid,
        current: identical(current, _unset) ? this.current : current as Track?,
        queue: queue ?? this.queue,
        index: index ?? this.index,
        mode: mode ?? this.mode,
        position: position ?? this.position,
        requested: requested ?? this.requested,
        preview: preview ?? this.preview,
        browse: browse ?? this.browse,
      );

  @override
  bool operator ==(Object other) =>
      other is SessionSnapshot &&
      other.version == version &&
      other.provider == provider &&
      other.edition == edition &&
      other.uid == uid &&
      other.current == current &&
      deepEquals(other.queue, queue) &&
      other.index == index &&
      other.mode == mode &&
      other.position == position &&
      other.requested == requested &&
      other.preview == preview &&
      other.browse == browse;

  @override
  int get hashCode => Object.hash(
        version,
        provider,
        edition,
        uid,
        current,
        deepHash(queue),
        index,
        mode,
        position,
        requested,
        preview,
        browse,
      );
}
