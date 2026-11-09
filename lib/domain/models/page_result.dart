/// 分页结果与发现页辅助类型，字段与 MusicBridge 适配层一致。
library;

import '../../core/json.dart';
import 'library_item.dart';

class MediaCategory {
  const MediaCategory({required this.id, required this.name});

  final String id;
  final String name;

  factory MediaCategory.fromJson(Object? value) {
    final map = asJsonMap(value) ?? const <String, Object?>{};
    return MediaCategory(id: asString(map['id']), name: asString(map['name']));
  }

  Map<String, Object?> toJson() => <String, Object?>{'id': id, 'name': name};

  @override
  bool operator ==(Object other) =>
      other is MediaCategory && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);
}

class DiscoverArea {
  const DiscoverArea({required this.id, required this.name});

  final String id;
  final String name;

  factory DiscoverArea.fromJson(Object? value) {
    final map = asJsonMap(value) ?? const <String, Object?>{};
    return DiscoverArea(id: asString(map['id']), name: asString(map['name']));
  }

  Map<String, Object?> toJson() => <String, Object?>{'id': id, 'name': name};

  @override
  bool operator ==(Object other) =>
      other is DiscoverArea && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);
}

class PageResult<T> {
  const PageResult({
    this.items = const <Never>[],
    this.total = 0,
    this.rawCount = 0,
    this.more = false,
    this.category = '',
    this.areas = const <DiscoverArea>[],
  });

  final List<T> items;
  final int total;
  final int rawCount;
  final bool more;
  final String category;
  final List<DiscoverArea> areas;

  bool get isEmpty => items.isEmpty;

  bool get isNotEmpty => items.isNotEmpty;

  int get length => items.length;

  PageResult<T> copyWith({
    List<T>? items,
    int? total,
    int? rawCount,
    bool? more,
    String? category,
    List<DiscoverArea>? areas,
  }) =>
      PageResult<T>(
        items: items ?? this.items,
        total: total ?? this.total,
        rawCount: rawCount ?? this.rawCount,
        more: more ?? this.more,
        category: category ?? this.category,
        areas: areas ?? this.areas,
      );

  static PageResult<MediaItem> fromJson(Object? value, MediaKind kind) {
    final map = asJsonMap(value) ?? const <String, Object?>{};
    final areas = <DiscoverArea>[];
    for (final entry in asJsonList(map['areas'])) {
      areas.add(DiscoverArea.fromJson(entry));
    }
    return PageResult<MediaItem>(
      items: MediaItemCodec.list(map['items'], kind),
      total: asInt(map['total']),
      rawCount: asInt(map['rawCount']),
      more: asBool(map['more']),
      category: asString(map['category']),
      areas: List<DiscoverArea>.unmodifiable(areas),
    );
  }

  static PageResult<Track> tracks(Object? value) {
    final map = asJsonMap(value) ?? const <String, Object?>{};
    return PageResult<Track>(
      items: MediaItemCodec.tracks(map['items']),
      total: asInt(map['total']),
      rawCount: asInt(map['rawCount']),
      more: asBool(map['more']),
    );
  }
}
