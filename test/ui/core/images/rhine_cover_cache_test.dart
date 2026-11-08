import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/images/rhine_cover_cache.dart';

void main() {
  test('provider delegates trimmed url and maxWidth without backend IO', () {
    final _FakeBackend fake = _FakeBackend();
    final RhineCoverCache cache = RhineCoverCache(backend: fake);

    expect(fake.events, isEmpty);

    final ImageProvider<Object> provider = cache.provider(
      '  https://cdn.example/cover.jpg  ',
      maxWidth: 320,
    );

    expect(provider, isA<NetworkImage>());
    expect((provider as NetworkImage).url, 'https://cdn.example/cover.jpg');
    expect(fake.providerUrls, <String>['https://cdn.example/cover.jpg']);
    expect(fake.providerWidths, <int?>[320]);

    cache.provider('https://cdn.example/other.jpg');
    expect(fake.providerWidths, <int?>[320, null]);
    expect(
      () => cache.provider('https://cdn.example/zero.jpg', maxWidth: 0),
      throwsArgumentError,
    );
  });

  testWidgets('invalid urls fail visibly without backend calls', (
    WidgetTester tester,
  ) async {
    final _FakeBackend fake = _FakeBackend();
    final RhineCoverCache cache = RhineCoverCache(backend: fake);

    for (final String url in <String>[
      '',
      '   ',
      'ftp://cdn.example/a.png',
      '/relative.png',
    ]) {
      final Future<Object> error = _firstImageError(cache.provider(url));
      final Object? resolved = await tester.runAsync<Object>(() => error);
      expect(resolved, isA<FlutterError>());
      expect(
        (resolved! as FlutterError).message,
        contains('RhineCoverCache'),
      );
    }

    expect(fake.providerUrls, isEmpty);
  });

  test('prefetch trims the url and completes without decoding', () async {
    final _FakeBackend fake = _FakeBackend();
    final RhineCoverCache cache = RhineCoverCache(backend: fake);

    await cache.prefetch('  https://cdn.example/a.jpg  ');

    expect(fake.prefetchUrls, <String>['https://cdn.example/a.jpg']);
    expect(fake.providerUrls, isEmpty);
    expect(fake.events, <String>['prefetch-start', 'prefetch-end']);
  });

  test('prefetch rejects invalid urls without touching the backend', () async {
    final _FakeBackend fake = _FakeBackend();
    final RhineCoverCache cache = RhineCoverCache(backend: fake);

    await expectLater(
      cache.prefetch('relative/cover.jpg'),
      throwsArgumentError,
    );
    expect(fake.events, isEmpty);
  });

  test('clear is serialized behind an in-flight prefetch', () async {
    final _FakeBackend fake = _FakeBackend()
      ..prefetchGate = Completer<void>();
    final RhineCoverCache cache = RhineCoverCache(backend: fake);

    final Future<void> prefetch = cache.prefetch('https://cdn.example/a.jpg');
    final Future<void> clear = cache.clear();
    await pumpEventQueue();

    expect(fake.events, <String>['prefetch-start']);

    fake.prefetchGate!.complete();
    await Future.wait(<Future<void>>[prefetch, clear]);

    expect(fake.events, <String>['prefetch-start', 'prefetch-end', 'clear']);
    expect(fake.clearCalls, 1);
  });

  test('clear failures propagate and log only a generic category', () async {
    final _FakeBackend fake = _FakeBackend()
      ..clearError = StateError('disk full');
    final List<String> logs = <String>[];
    final RhineCoverCache cache = RhineCoverCache(
      backend: fake,
      log: logs.add,
    );

    await expectLater(cache.clear(), throwsA(isA<StateError>()));

    expect(logs, contains('cover cache: clear failed'));
    expect(logs.join('\n'), isNot(contains('https://')));
    expect(logs.join('\n'), isNot(contains('disk full')));
  });

  test('a throwing log sink cannot break prefetch', () async {
    final _FakeBackend fake = _FakeBackend();
    final RhineCoverCache cache = RhineCoverCache(
      backend: fake,
      log: (String message) => throw StateError('sink failed'),
    );

    await cache.prefetch('https://cdn.example/a.jpg');

    expect(fake.events, contains('prefetch-end'));
  });

  test('dispose waits for queued work, closes once and rejects later use', () async {
    final _FakeBackend fake = _FakeBackend()
      ..prefetchGate = Completer<void>();
    final RhineCoverCache cache = RhineCoverCache(backend: fake);

    final Future<void> prefetch = cache.prefetch('https://cdn.example/a.jpg');
    final Future<void> dispose = cache.dispose();
    await pumpEventQueue();

    expect(fake.events, <String>['prefetch-start']);

    fake.prefetchGate!.complete();
    await prefetch;
    await dispose;

    expect(fake.events, <String>['prefetch-start', 'prefetch-end', 'dispose']);
    await cache.dispose();
    expect(fake.disposeCalls, 1);

    expect(
      () => cache.provider('https://cdn.example/b.jpg'),
      throwsStateError,
    );
    await expectLater(
      cache.prefetch('https://cdn.example/c.jpg'),
      throwsStateError,
    );
    await expectLater(cache.clear(), throwsStateError);
  });
}

Future<Object> _firstImageError(ImageProvider<Object> provider) {
  final Completer<Object> completer = Completer<Object>();
  final ImageStream stream = provider.resolve(ImageConfiguration.empty);
  stream.addListener(
    ImageStreamListener(
      (ImageInfo image, bool synchronousCall) {},
      onError: (Object error, StackTrace? stackTrace) {
        if (!completer.isCompleted) {
          completer.complete(error);
        }
      },
    ),
  );
  return completer.future;
}

class _FakeBackend implements RhineCoverCacheBackend {
  final List<String> events = <String>[];
  final List<String> providerUrls = <String>[];
  final List<int?> providerWidths = <int?>[];
  final List<String> prefetchUrls = <String>[];

  Completer<void>? prefetchGate;
  Object? prefetchError;
  Object? clearError;
  Object? disposeError;

  int clearCalls = 0;
  int disposeCalls = 0;

  @override
  ImageProvider<Object> provider(String url, {int? maxWidth}) {
    providerUrls.add(url);
    providerWidths.add(maxWidth);
    return NetworkImage(url);
  }

  @override
  Future<void> prefetch(String url) async {
    prefetchUrls.add(url);
    events.add('prefetch-start');

    final Completer<void>? gate = prefetchGate;
    if (gate != null) {
      await gate.future;
    }

    final Object? error = prefetchError;
    if (error != null) {
      throw error;
    }
    events.add('prefetch-end');
  }

  @override
  Future<void> clear() async {
    clearCalls += 1;
    events.add('clear');
    final Object? error = clearError;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<void> dispose() async {
    disposeCalls += 1;
    events.add('dispose');
    final Object? error = disposeError;
    if (error != null) {
      throw error;
    }
  }
}