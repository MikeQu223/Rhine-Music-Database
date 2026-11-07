import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';

import 'package:rhine_music_database/features/content/detail/detail_sort.dart';

import 'detail_test_support.dart';

void main() {
  test('默认排序保持原顺序并返回不可修改副本', () {
    final tracks = <Track>[
      buildTrack(id: 'a', title: 'B'),
      buildTrack(id: 'b', title: 'A'),
    ];
    final sorted = sortTracks(tracks, DetailSortField.none);
    expect(sorted.map((entry) => entry.id).toList(), <String>['a', 'b']);
    expect(() => sorted.add(buildTrack(id: 'c')), throwsUnsupportedError);
  });

  test('按歌曲名排序忽略大小写', () {
    final tracks = <Track>[
      buildTrack(id: 'a', title: 'beta'),
      buildTrack(id: 'b', title: 'Alpha'),
      buildTrack(id: 'c', title: 'gamma'),
    ];
    final sorted = sortTracks(tracks, DetailSortField.title);
    expect(sorted.map((entry) => entry.id).toList(), <String>['b', 'a', 'c']);
  });

  test('同名字段保持原顺序', () {
    final tracks = <Track>[
      buildTrack(id: 'a', title: 'Same', album: 'X'),
      buildTrack(id: 'b', title: 'Same', album: 'X'),
      buildTrack(id: 'c', title: 'Same', album: 'X'),
    ];
    final sorted = sortTracks(tracks, DetailSortField.title);
    expect(sorted.map((entry) => entry.id).toList(), <String>['a', 'b', 'c']);
  });

  test('按专辑名与歌手名排序（歌手名按 UTF-16 码位）', () {
    final tracks = <Track>[
      buildTrack(id: 'a', album: 'B 专辑', artist: '张三'),
      buildTrack(id: 'b', album: 'A 专辑', artist: '李四'),
      buildTrack(id: 'c', album: 'C 专辑', artist: '王五'),
    ];
    expect(
      sortTracks(tracks, DetailSortField.album).map((entry) => entry.id).toList(),
      <String>['b', 'a', 'c'],
    );
    expect(
      sortTracks(tracks, DetailSortField.artist).map((entry) => entry.id).toList(),
      <String>['a', 'b', 'c'],
    );
  });

  test('空列表与单曲直接返回', () {
    expect(sortTracks(<Track>[], DetailSortField.title), isEmpty);
    final single = <Track>[buildTrack(id: 'a')];
    expect(sortTracks(single, DetailSortField.title).single.id, 'a');
  });

  test('排序字段标签与 Qt 一致', () {
    expect(DetailSortField.none.label, '默认排序');
    expect(DetailSortField.title.label, '按歌曲名排序');
    expect(DetailSortField.album.label, '按专辑名排序');
    expect(DetailSortField.artist.label, '按歌手名排序');
  });
}