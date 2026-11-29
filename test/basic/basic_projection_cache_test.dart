// `IdentityProjectionCache` 的回归（`docs/superpowers/plans/2026-11-29-discover-my-music-grid.md`
// Task 4 Step 1/Step 6）。
//
// 语义只有一条：**同一个源列表对象**重复投影返回同一份结果，**换成等长的新列表**
// 必须重算（长度相同 ≠ 内容相同）。所以这里既断言 `identical`，也断言 build 次数，
// 并且专门用等长替换（`[1,2]` → `[3,4]`、两个新空列表）来钉住「不能拿长度当键」。

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_projection_cache.dart';

void main() {
  test('projection cache invalidates on same-length source replacement', () {
    final IdentityProjectionCache<List<int>, List<int>> cache =
        IdentityProjectionCache<List<int>, List<int>>();
    final List<int> first = <int>[1, 2];
    final List<int> replacement = <int>[3, 4];
    int builds = 0;

    final List<int> a = cache.project(first, (List<int> source) {
      builds += 1;
      return List<int>.unmodifiable(source);
    });
    final List<int> b = cache.project(first, (List<int> source) {
      builds += 1;
      return List<int>.unmodifiable(source);
    });
    final List<int> c = cache.project(replacement, (List<int> source) {
      builds += 1;
      return List<int>.unmodifiable(source);
    });

    // 同一对象只建一次，两次投影拿到的是同一个列表实例。
    expect(identical(a, b), isTrue);
    expect(builds, 2, reason: '同一个源列表第二次投影不该再跑 builder');
    expect(a, <int>[1, 2]);
    // 等长替换必须失效：`[3,4]` 与 `[1,2]` 长度相同、内容不同。
    expect(identical(b, c), isFalse, reason: '等长替换不能用长度当键');
    expect(c, <int>[3, 4]);
  });

  test('两个内容相同但不同实例的空列表也各自重算', () {
    final IdentityProjectionCache<List<int>, List<int>> cache =
        IdentityProjectionCache<List<int>, List<int>>();
    final List<int> emptyOne = <int>[];
    final List<int> emptyTwo = <int>[];
    int builds = 0;
    final List<int> first = cache.project(emptyOne, (List<int> source) {
      builds += 1;
      return List<int>.unmodifiable(source);
    });
    final List<int> second = cache.project(emptyTwo, (List<int> source) {
      builds += 1;
      return List<int>.unmodifiable(source);
    });
    expect(builds, 2, reason: '不同实例的等长（都空）列表是两次投影');
    expect(identical(first, second), isFalse);
    expect(first, isEmpty);
    expect(second, isEmpty);
  });

  test('clear() 让下一帧重算，即使源对象没变', () {
    final IdentityProjectionCache<List<int>, List<int>> cache =
        IdentityProjectionCache<List<int>, List<int>>();
    final List<int> source = <int>[7];
    int builds = 0;
    List<int> run() => cache.project(source, (List<int> value) {
      builds += 1;
      return List<int>.unmodifiable(value);
    });
    final List<int> before = run();
    run();
    expect(builds, 1);
    cache.clear();
    final List<int> after = run();
    expect(builds, 2);
    expect(identical(before, after), isFalse);
    expect(after, <int>[7]);
  });

  test('不同 lane 的投影缓存互相独立（空源也是两条不同动作串）', () {
    // 真实场景：lane 3 / lane 4 各自一个缓存实例，即使两边源列表都是同一个
    // `const <T>[]` 常量，动作串里的 lane 也必须按各自 lane 编码。
    final IdentityProjectionCache<List<Object>, List<String>> lane3 =
        IdentityProjectionCache<List<Object>, List<String>>();
    final IdentityProjectionCache<List<Object>, List<String>> lane4 =
        IdentityProjectionCache<List<Object>, List<String>>();
    final List<Object> empty = const <Object>[];
    final List<String> three = lane3.project(
      empty,
      (List<Object> rows) => <String>[
        for (int index = 0; index < rows.length; index += 1)
          'music:result:3:$index',
      ],
    );
    final List<String> four = lane4.project(
      empty,
      (List<Object> rows) => <String>[
        for (int index = 0; index < rows.length; index += 1)
          'music:result:4:$index',
      ],
    );
    expect(three, isEmpty);
    expect(four, isEmpty);
    expect(
      identical(three, four),
      isFalse,
      reason: '同源空常量也要按 lane 分开缓存，动作串才不会被另一 lane 污染',
    );
  });
}
