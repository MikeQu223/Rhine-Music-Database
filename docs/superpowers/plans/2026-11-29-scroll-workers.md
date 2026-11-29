# Scroll Workers and Cache Foundation Implementation Plan

> **For agentic workers:** Execute with an authorized `ginka/deepseek-v4.1-flash` high-reasoning subagent in an independent worktree. Work task-by-task and commit each completed task; do not push.

**Goal:** Add bounded generation-based data indexing and background artwork I/O without running worker work during scroll frames.

**Architecture:** A persistent isolate pool builds pure-Dart lane snapshots when source data changes. A separate long-lived artwork isolate owns cache filesystem and HTTP work, with four active requests, a bounded priority queue, URL coalescing, and an injectable in-process worker for tests. Flutter canvases and `ui.Image` decoding remain on the UI isolate.

**Tech Stack:** Dart 3.13, Flutter isolates, `dart:io` `HttpClient`/`File`, `flutter_test`; no new package dependencies.

---

## File Map

| File | Responsibility |
|---|---|
| Create `lib/basic/basic_index_worker.dart` | Immutable worker input/output DTOs, `(kind,id)` lane index, bounded persistent isolate pool, generation-safe replies. |
| Create `lib/basic/basic_art_cache_worker.dart` | Artwork worker interface, isolate protocol, bounded scheduler, priority upgrades, in-isolate cache core. |
| Modify `lib/basic/basic_art_cache.dart` | Keep the public cache facade and `generation`/`activeDirectory`/`close()` contracts; delegate filesystem and HTTP work. |
| Modify `lib/basic/basic_cover_images.dart` | Forward visible versus prefetch priority while retaining 512px decode and 24-image LRU. |
| Create `test/basic/basic_index_worker_test.dart` | Snapshot equivalence, identity lookup, transfer and pool bounds. |
| Create `test/basic/basic_art_cache_worker_test.dart` | Worker-core priority, coalescing, queue, shutdown and filesystem limits. |
| Create `test/basic/basic_art_cache_proxy_test.dart` | Long-lived isolate proxy, byte transfer and BasicCoverImages prefetch promotion. |
| Modify `test/basic/user_scope_152_test.dart` | Preserve real cache behavior coverage through the injectable worker core. |
| Modify `test/basic/final_acceptance_155_test.dart` | Preserve late-failure and in-flight deduplication contracts. |

## Task 1: Define and Test the Lane Snapshot

**Files:** Create `test/basic/basic_index_worker_test.dart`; create `lib/basic/basic_index_worker.dart`.

- [ ] **Step 1: Write snapshot equivalence and identity tests**

Add fixtures for song, album, playlist, query, and directory states. Compare each lane's result against the existing `basicLibraryItems` projection and verify that two rows with the same title still resolve by `(kind,id)`:

```dart
test('snapshot preserves projection order and indexes by kind and id', () {
  final BasicViewState inputState = BasicViewState(
    phase: BasicPhase.library,
    selectedLane: 3,
    songs: <SirenSong>[_song('s1', 'Same'), _song('s2', 'Same')],
  );
  final BasicLibraryIndexSnapshot snapshot =
      BasicLibraryIndexSnapshot.build(BasicLibraryIndexInput(
    generation: 4,
    lanes: <BasicLibraryLaneState>[
      BasicLibraryLaneState.fromViewState(inputState),
    ],
  ));

  expect(snapshot.generation, 4);
  List<(String, String, int, String)> fields(List<BasicListItem> items) =>
      <(String, String, int, String)>[
        for (final BasicListItem item in items)
          (item.kind, item.id, item.index, item.title),
      ];
  expect(fields(snapshot.lanes.single.items),
      fields(basicLibraryItems(inputState)));
  expect(snapshot.lanes.single.indexOf('song', 's1'), 0);
  expect(snapshot.lanes.single.indexOf('song', 's2'), 1);
  expect(snapshot.lanes.single.indexOf('song', 'missing'), -1);
});
```

Use the model constructors from `lib/basic/basic_models.dart` and define a local helper `SirenSong _song(String id, String title)` in the new test (the matching fixture shape is in `test/basic/basic_app_test.dart:14-24`); keep each fixture's IDs unique and do not infer row position from title.

- [ ] **Step 2: Run the new test and confirm the missing API failure**

Run: `flutter test test/basic/basic_index_worker_test.dart -r expanded`
Expected: FAIL because `BasicLibraryIndexSnapshot` and its DTOs do not exist yet.

- [ ] **Step 3: Add immutable snapshot DTOs and the pure builder**

Implement the declared API in `lib/basic/basic_index_worker.dart`:

```dart
final class BasicLaneIndex {
  BasicLaneIndex({required List<BasicListItem> items})
      : items = List<BasicListItem>.unmodifiable(items),
        indexByIdentity = Map<(String, String), int>.unmodifiable(<(String, String), int>{
          for (int i = 0; i < items.length; i += 1)
            if (items[i].id.isNotEmpty) (items[i].kind, items[i].id): i,
        });

  final List<BasicListItem> items;
  final Map<(String, String), int> indexByIdentity;

  int indexOf(String kind, String id) => indexByIdentity[(kind, id)] ?? -1;
}

final class BasicLibraryLaneState {
  const BasicLibraryLaneState({
    required this.phase,
    required this.selectedLane,
    required this.query,
    required this.songs,
    required this.albums,
    required this.album,
    required this.directory,
    required this.searchRemote,
    required this.localCollectionsAvailable,
    required this.localPlaylists,
    required this.serverPlaylists,
    required this.serverCollectedPlaylists,
    required this.serverAlbums,
  });

  factory BasicLibraryLaneState.fromViewState(BasicViewState state) =>
      BasicLibraryLaneState(
        phase: state.phase,
        selectedLane: state.selectedLane,
        query: state.query,
        songs: state.songs,
        albums: state.albums,
        album: state.album,
        directory: state.directory,
        searchRemote: state.searchRemote,
        localCollectionsAvailable: state.localCollectionsAvailable,
        localPlaylists: state.localPlaylists,
        serverPlaylists: state.serverPlaylists,
        serverCollectedPlaylists: state.serverCollectedPlaylists,
        serverAlbums: state.serverAlbums,
      );

  final BasicPhase phase;
  final int selectedLane;
  final String query;
  final List<SirenSong> songs;
  final List<SirenAlbum> albums;
  final SirenAlbum? album;
  final BasicDirectory? directory;
  final bool searchRemote;
  final bool localCollectionsAvailable;
  final List<BasicLocalPlaylist> localPlaylists;
  final List<BasicLocalPlaylist> serverPlaylists;
  final List<BasicLocalPlaylist> serverCollectedPlaylists;
  final List<SirenAlbum> serverAlbums;

  BasicViewState toViewState() => BasicViewState(
        phase: phase,
        selectedLane: selectedLane,
        query: query,
        songs: songs,
        albums: albums,
        album: album,
        directory: directory,
        searchRemote: searchRemote,
        localCollectionsAvailable: localCollectionsAvailable,
        localPlaylists: localPlaylists,
        serverPlaylists: serverPlaylists,
        serverCollectedPlaylists: serverCollectedPlaylists,
        serverAlbums: serverAlbums,
      );
}

final class BasicLibraryIndexInput {
  BasicLibraryIndexInput({
    required this.generation,
    required List<BasicLibraryLaneState> lanes,
  }) : lanes = List<BasicLibraryLaneState>.unmodifiable(lanes);
  final int generation;
  final List<BasicLibraryLaneState> lanes;
}

final class BasicLibraryIndexSnapshot {
  BasicLibraryIndexSnapshot({
    required this.generation,
    required List<BasicLaneIndex> lanes,
  }) : lanes = List<BasicLaneIndex>.unmodifiable(lanes);
  final int generation;
  final List<BasicLaneIndex> lanes;

  factory BasicLibraryIndexSnapshot.build(BasicLibraryIndexInput input) =>
      BasicLibraryIndexSnapshot(
        generation: input.generation,
        lanes: <BasicLaneIndex>[
          for (final BasicLibraryLaneState state in input.lanes)
            BasicLaneIndex(items: basicLibraryItems(state.toViewState())),
        ],
      );
}
```

The snapshot DTOs and pure builder import only `basic_models.dart`; add `dart:io` and `dart:isolate` only for the pool implementation. The lane DTO shares controller-owned source lists instead of copying each large list per lane; require immutable source snapshots and do not mutate them until all jobs for that generation settle. `BasicLibraryIndexInput` and `BasicLibraryIndexSnapshot` freeze their lane containers. Do not import Flutter UI, Canvas or `dart:ui`. Keep the builder deterministic and synchronous so it can be tested independently of isolate scheduling.

- [ ] **Step 4: Run the snapshot test**

Run: `flutter test test/basic/basic_index_worker_test.dart -r expanded`
Expected: PASS; snapshot item lists equal the current projection for every fixture and identity lookup distinguishes duplicate titles.

- [ ] **Step 5: Commit the pure snapshot API**

```bash
git add lib/basic/basic_index_worker.dart test/basic/basic_index_worker_test.dart
git commit -m "feat(perf): add immutable library index snapshots"
```

## Task 2: Add a Bounded Persistent Index Pool

**Files:** Modify `lib/basic/basic_index_worker.dart`; modify `test/basic/basic_index_worker_test.dart`.

- [ ] **Step 1: Add pool-bound tests**

Construct `BasicLibraryIndexPool.test(maxWorkers: 2, executor: gatedExecutor)` with a test executor that records active lane jobs. Submit one input containing five lane states; verify at most two run simultaneously and the combined result restores input order. Submit a newer generation before completing the older gate; verify queued old-generation lane jobs are canceled and the old build completes with `null`, while the newer build returns a complete snapshot. Keep the test-only executor separate from the production isolate messages.

- [ ] **Step 2: Run the pool tests before implementation**

Run: `flutter test test/basic/basic_index_worker_test.dart -r expanded`
Expected: FAIL because `BasicLibraryIndexPool` is undefined.

- [ ] **Step 3: Implement the worker protocol and fixed-size pool**

Add top-level `BasicLaneIndexRequest` and the lane executor type `Future<BasicLaneIndex> Function(BasicLaneIndexRequest request)`. Production uses `BasicLibraryIndexPool({int? maxWorkers})` with the isolate runner; tests use `BasicLibraryIndexPool.test({required int maxWorkers, required Future<BasicLaneIndex> Function(BasicLaneIndexRequest request) executor})`. Each production job contains a generation, lane ordinal and one `BasicLibraryLaneState`. `BasicLibraryIndexPool.build(BasicLibraryIndexInput input)` fans the lane states out across the fixed worker set, combines `BasicLaneIndex` results in input order, and returns `Future<BasicLibraryIndexSnapshot?>` (`null` means superseded/closed). Default worker count is `max(1, min(4, Platform.numberOfProcessors - 1))`; tests pass an explicit count. Queue at most 32 pending lane jobs; a newer generation cancels queued stale jobs and resolves their aggregate build with `null`; active old jobs may finish but cannot be combined or published as current. `close()` is idempotent, rejects new work, resolves pending aggregate builds with `null`, sends shutdown, closes receive ports and terminates isolates after in-flight work settles. Never call `Isolate.spawn` from `build`, pointer-move handlers or `BasicViewState` getters. The test-only executor is invoked directly in-process and is never sent through a `SendPort`.

- [ ] **Step 4: Verify pool bounds and close behavior**

Run: `flutter test test/basic/basic_index_worker_test.dart -r expanded`
Expected: PASS; measured worker concurrency never exceeds `maxWorkers`, stale queued lane jobs resolve their build as `null`, current builds return complete snapshots in lane order, and `close()` resolves pending builds without leaking a port.

- [ ] **Step 5: Commit the bounded index pool**

```bash
git add lib/basic/basic_index_worker.dart test/basic/basic_index_worker_test.dart
git commit -m "feat(perf): add bounded lane index workers"
```

## Task 3: Extract and Test the Artwork I/O Worker Core

**Files:** Create `lib/basic/basic_art_cache_worker.dart`; create `test/basic/basic_art_cache_worker_test.dart`.

- [ ] **Step 1: Write worker-core tests with a gated local fake transport**

Test same-URL requests coalesce, max active requests never exceed four, visible requests start before queued prefetch requests, and `promote(url)` upgrades a matching queued request in the worker core. Also verify prefetch is evicted before any visible request when the 64-slot queue is full. When the queue contains only visible requests, a new visible request waits asynchronously for capacity and is never dropped; closing the worker resolves it with `null`. Verify core `readBytes(path)` returns the exact cache bytes as `TransferableTypedData`, and that file-size, empty-response, failed-status, timeout, atomic-rename and LRU-bound assertions hold using the existing fake `HttpClient` patterns.

- [ ] **Step 2: Run the tests and confirm the missing worker API**

Run: `flutter test test/basic/basic_art_cache_worker_test.dart -r expanded`
Expected: FAIL because `BasicArtCacheWorkerCore` and `BasicArtRequestPriority` do not exist.

- [ ] **Step 3: Implement the in-isolate worker core**

Define `enum BasicArtRequestPriority { visible, prefetch }` and `abstract interface class BasicArtCacheWorker` with `Future<String?> localPath(String url, {required String? baseDirectory, required BasicArtRequestPriority priority})`, `Future<TransferableTypedData?> readBytes(String path)`, `void promote(String url)` and `Future<void> close()`. Implement `BasicArtCacheWorkerCore`; `readBytes` reads cache files in the worker and returns transferable bytes for main-isolate decode. `promote` raises a queued matching URL to visible priority and is a no-op for a request already active or absent. The core receives the already-resolved base directory per request, `maxEntries`, `maxTotalBytes`, `maxEntryBytes`, timeout, and optional `HttpClient` for tests. Create and own an `HttpClient` only when none is injected; close owned clients when the worker shuts down, but leave an injected fake to its test. Move `_cachedPath`, `_fetch`, `_readBounded`, `_pathOf` and `_prune` logic out of `BasicArtCache`; keep the platform `_directory()` callback and `_resolveDirectory()` on the facade/main isolate, updating `activeDirectory` there before sending the path to the worker. Preserve `kBasicArtUserAgent`, 4MiB item cap, 16 files, 16MiB aggregate cap and 12-second timeout. Run synchronous file operations only inside the core's worker isolate in production. Make URL keys the deduplication key and share the same future across visible and prefetch callers. Keep at most 64 queued requests; when full, evict the lowest-priority prefetch for a visible request, or await queue capacity if all pending entries are visible. Closing completes queued and waiting requests with `null`. Worker results carry only request IDs, strings, primitives, and `TransferableTypedData`, never `HttpClient`, `File`, Flutter state or `ui.Image`.

- [ ] **Step 4: Run worker-core tests**

Run: `flutter test test/basic/basic_art_cache_worker_test.dart -r expanded`
Expected: PASS; HTTP failures still yield `null`, file writes remain atomic, cache limits are unchanged, and scheduler counters meet the configured bounds.

## Task 4: Proxy the Cache Through a Long-Lived I/O Isolate

**Files:** Modify `lib/basic/basic_art_cache_worker.dart`; modify `lib/basic/basic_art_cache.dart`; modify `lib/basic/basic_cover_images.dart`; create `test/basic/basic_art_cache_proxy_test.dart`; modify `test/basic/user_scope_152_test.dart` and `test/basic/final_acceptance_155_test.dart`.

- [ ] **Step 1: Add isolate round-trip and priority tests**

Start a local `HttpServer` in `test/basic/basic_art_cache_proxy_test.dart`, return a short image byte body, and request it through `BasicArtCache`:

```dart
final Directory tempDir = await Directory.systemTemp.createTemp('art_worker');
final HttpServer server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
final List<int> bytes = <int>[1, 2, 3, 4];
server.listen((HttpRequest request) async {
  request.response.add(bytes);
  await request.response.close();
});
final String url = 'http://127.0.0.1:${server.port}/cover.jpg';
final BasicArtCache cache = BasicArtCache(directory: () async => tempDir.path);
try {
  final String? path = await cache.localPath(url);
  expect(path, isNotNull);
  expect(await File(path!).exists(), isTrue);
  final TransferableTypedData? transferred = await cache.readBytes(path);
  expect(transferred!.materialize().asUint8List(), bytes);

  await cache.close();
  expect(await cache.localPath(url), isNull);
} finally {
  await cache.close();
  await server.close(force: true);
  await tempDir.delete(recursive: true);
}
```

In a separate test, use a gated `_RecordingWorker` that implements `BasicArtCacheWorker` and leaves `localPath` pending:

```dart
const String url = 'https://cover.test/prefetch.png';
final Directory tempDir = await Directory.systemTemp.createTemp('art_prefetch');
final _RecordingWorker worker = _RecordingWorker();
final BasicArtCache cache = BasicArtCache(
  directory: () async => tempDir.path,
  worker: worker,
);
final BasicCoverImages covers = BasicCoverImages(cache: cache);
addTearDown(() async {
  covers.dispose();
  await cache.close();
  await tempDir.delete(recursive: true);
});
covers.prime(<String>[url]);
expect(covers.imageFor(url), isNull);
expect(worker.localPathCalls, 1);
expect(worker.promotedUrls, <String>[url]);
```

Have `_RecordingWorker.close()` resolve its held path request with `null` so the test also proves shutdown releases waiters. Import `dart:async`, `dart:io`, `dart:isolate` and `dart:typed_data` in the test.

- [ ] **Step 2: Run the new facade tests and confirm the missing API**

Run: `flutter test test/basic/basic_art_cache_proxy_test.dart -r expanded`

Expected: FAIL because `BasicArtCache` has no `worker` injection yet and `BasicCoverImages.prime` is not implemented.

- [ ] **Step 3: Implement the isolate proxy and cache facade**

The worker receives the resolved platform base path from the main-isolate `_directory()` callback, creates `basic_art` and handles all synchronous filesystem operations. Keep `BasicArtCache.localPath(String url, {BasicArtRequestPriority priority = BasicArtRequestPriority.visible})`, `beginGeneration()`, `generation`, `activeDirectory` and idempotent `close()` contracts. Add optional `BasicArtCacheWorker? worker` injection; default production construction starts one lazy persistent isolate. Preserve same-URL facade deduplication and no-throw failure behavior. Worker messages contain request IDs, strings, integers, result/error fields and `TransferableTypedData`; never send `HttpClient`, `File`, Flutter state or `ui.Image` across the port.

- [ ] **Step 4: Move disk reads to the worker and keep image decode on the UI isolate**

Extend `BasicCoverImages.prime(Iterable<String> urls, {bool prefetch = true})` to start `_load(url, priority: BasicArtRequestPriority.prefetch)` for each uncached URL. `imageFor` remains visible priority; if the URL is already in `_loading`, call `_cache.promote(url)` before returning `null`, so an adjacent-row prefetch still queued becomes visible priority without starting duplicate work. Add a `void promote(String url)` facade method forwarding to the worker. In `BasicArtCache`, implement `Future<TransferableTypedData?> readBytes(String path)` by forwarding to the worker; update `BasicCoverImages._decode(String path)` to await `_cache.readBytes(path)`, materialize the bytes once, and then use `ui.ImmutableBuffer.fromUint8List`/`ui.ImageDescriptor` on the UI isolate. Remove the direct `File(path).readAsBytes()` from `BasicCoverImages`; no disk/network I/O remains there. Keep the 512px target width, 24-entry decoded-image LRU, URL `_loading` deduplication and disposed checks.

- [ ] **Step 5: Adapt and run existing cache contract tests**

Update `_GatedThrowingCache` in `test/basic/final_acceptance_155_test.dart:286-299`: change its constructor from `super.client` to `super.worker`, update its override to accept `{BasicArtRequestPriority priority = BasicArtRequestPriority.visible}` and forward that priority to `super.localPath(url, priority: priority)`. Its call at `:432-435` must inject `BasicArtCacheWorkerCore(client: client, maxEntries: kBasicArtMaxEntries, maxTotalBytes: kBasicArtMaxTotalBytes, maxEntryBytes: kBasicArtMaxEntryBytes, timeout: const Duration(seconds: 12))`. Replace direct `client:` construction at `test/basic/user_scope_152_test.dart:530` and `test/basic/final_acceptance_155_test.dart:320,490` with the same worker core injection, using `client2` at `:490`. The facade passes the resolved base directory on each request. Keep the fake request gates and assertions for local path reporting, failure handling, A→B→A stale media state, late exceptions, file-system failures and same-URL in-flight deduplication.

Run:

```bash
flutter test test/basic/basic_art_cache_worker_test.dart test/basic/basic_art_cache_proxy_test.dart test/basic/user_scope_152_test.dart test/basic/final_acceptance_155_test.dart -r expanded
```

Expected: PASS; all historical cache contracts remain, actual-isolate HTTP round-trip succeeds, and `BasicArtCache.close()` terminates the worker.

- [ ] **Step 6: Analyze and commit the worker foundation**

Run: `dart analyze lib/basic/basic_index_worker.dart lib/basic/basic_art_cache_worker.dart lib/basic/basic_art_cache.dart lib/basic/basic_cover_images.dart test/basic/basic_index_worker_test.dart test/basic/basic_art_cache_worker_test.dart test/basic/basic_art_cache_proxy_test.dart`
Expected: `No issues found!`

```bash
git diff --check
git add lib/basic/basic_index_worker.dart lib/basic/basic_art_cache_worker.dart lib/basic/basic_art_cache.dart lib/basic/basic_cover_images.dart test/basic/basic_index_worker_test.dart test/basic/basic_art_cache_worker_test.dart test/basic/basic_art_cache_proxy_test.dart test/basic/user_scope_152_test.dart test/basic/final_acceptance_155_test.dart
git commit -m "feat(perf): add bounded scroll and artwork workers"
```

## Self-Review

- Spec coverage: bounded index pool, generation-tagged immutable lane snapshots, background HTTP/filesystem I/O, priority queue, URL coalescing, unchanged cache caps, test injection and deterministic shutdown are included.
- UI safety: the worker protocol excludes `Canvas`, `BasicHudFrame`, `ui.Image` and platform callbacks; image decode and LRU remain in `BasicCoverImages`.
- Existing behavior: cache failure remains `null`, controller-visible `generation` remains available, and injected worker core keeps the current fake HTTP tests deterministic.
- Ordering: finish and commit this plan before either grid integration or controller lane-index integration.
