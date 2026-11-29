# Portrait Library Index Implementation Plan

> **For agentic workers:** Execute with an authorized `ginka/deepseek-v4.1-flash` high-reasoning subagent in an independent worktree. Work task-by-task and commit each completed task; do not push.

**Goal:** Remove full-list projection and identity scans from portrait library drag, release, inertia and frame-build paths while preserving selection and scroll behavior.

**Architecture:** Reuse the worker pool and immutable `BasicLibraryIndexSnapshot` from `2026-11-29-scroll-workers.md`. `SirenController` identifies source changes with immutable list references and explicit catalog/query/page dimensions, asynchronously builds a new snapshot, and atomically installs only the latest generation. Scroll handlers read count, nearest row and `(kind,id)` from the installed snapshot in O(1); HUD row wrappers lazily project only `visibleRows`.

**Tech Stack:** Dart 3.13, Flutter, `BasicLibraryIndexPool`, existing `BasicViewState.laneItems`, `PortraitCanvas.visibleRows`, `flutter_test`; no new dependencies.

---

## File Map

| File | Responsibility |
|---|---|
| Modify `lib/basic/basic_models.dart` | Add a current-lane snapshot accessor and explicit ready/generation metadata while preserving existing `laneItems` compatibility. |
| Modify `lib/basic/siren_controller.dart` | Replace `_collectionsDigest()` cache key with source identity, build/install lane snapshots by generation, use O(1) identity lookup and close owned pool. |
| Modify `lib/basic/basic_hud.dart` | Use installed lane rows for all counts; lazily map `BasicListItem` to visible portrait rows and collection tuples. |
| Modify `test/basic/siren_controller_test.dart` | Add worker call-count, same-length source replacement and stale-generation tests. |
| Modify `test/basic/library_scroll_sync_141_test.dart` | Preserve fractional observe, native archive scroll, nearest-row selection and commit behavior under indexed lookup. |
| Modify `test/basic/library_scroll_inertia_test.dart` | Preserve multi-frame inertia, final snap and one commit while count comes from the cached snapshot. |
| Modify `test/basic/portrait_hud_142_test.dart` | Verify the HUD reads only visible row values from a large installed lane snapshot. |
| Modify `test/hud/portrait_scroll_bounds_test.dart` | Re-run and extend portrait visible-row bounds for large lists. |
| Create `test/basic/library_index_generation_test.dart` | Isolate asynchronous source-key/generation behavior and stale-result rejection. |

## Task 1: Pin Controller Snapshot Invalidation and Scroll Semantics

**Files:** Create `test/basic/library_index_generation_test.dart`; modify `test/basic/siren_controller_test.dart`.

- [ ] **Step 1: Add a controllable index-pool test double**

Implement a test-only pool with `build(BasicLibraryIndexInput input)` returning a completer per generation and a `buildCalls` counter. It records the supplied generation and source lane states; it must not invoke production code through an arbitrary isolate callback.

- [ ] **Step 2: Write same-length replacement and stale-result tests**

Start the controller with rows `s1,s2`, leave the first generation pending, trigger repeated player `_publish()` updates and a directory `index`/`anchor` change through `copyWith`; assert `buildCalls` stays one. Complete the build, replace the source with `x1,x2`, and verify the second generation is requested despite equal length. Complete the second result before the first; assert the controller publishes only the newer IDs. Capture `controller.state.songs` / `.albums` for an unchanged search query and assert their list identities survive repeated `updateLibraryScroll` and `_publish()`-causing player updates in one generation.

- [ ] **Step 3: Run the tests to confirm the current length/digest path fails**

Run: `flutter test test/basic/library_index_generation_test.dart test/basic/siren_controller_test.dart -r expanded`
Expected: FAIL because `SirenController` has no injected index pool/generation snapshot and `_laneItemTable()` still computes `_collectionsDigest()` on every publish.

## Task 2: Replace Full Digest with Source-Identity Generations

**Files:** Modify `lib/basic/siren_controller.dart`; modify `lib/basic/basic_models.dart`; modify `test/basic/library_index_generation_test.dart`.

- [ ] **Step 1: Define the lane source key test cases**

  Cover changes to catalog generation, query/search kind, directory ID/key/song-list identity, album ID/song-list identity, phase, `searchRemote`, `_likedSongs`, `_localPlaylists`, `_serverPlaylists`, `_serverCollectedPlaylists`, `_serverAlbums`, `_serverLikedSongs`, remote-provider identity and local-collection availability. For directory tests, change only `BasicDirectory.index` and `anchor` through `copyWith`; assert the source key stays equal and `buildCalls` does not increase. Also cover a legacy manually-created `BasicViewState` with `laneItems` populated but default `selectedLaneIndex == -1`; verify `_buildPortraitFrame` falls back to `_selectedRow` for that state, while controller snapshots always use the installed O(1) index. Replace `directory.songs` with a same-length list or change the directory ID and assert the key changes. For all collection lists, use different immutable instances with equal lengths and verify the key changes; reuse each list and verify it does not.

- [ ] **Step 2: Add immutable source-key comparison and worker injection**

Add `bool laneIndexReady = true`, `int laneItemsGeneration = 0`, and `int selectedLaneIndex = -1` to `BasicViewState` and `copyWith`; `true` and `-1` preserve manually-built test states by selecting through the legacy fallback until a controller snapshot installs. Retain actual source references in `BasicLibrarySourceKey` and compare list references with `identical`, primitive values by value. For `BasicDirectory`, key only stable `id`/`key` plus `songs` list identity; `index` and `anchor` are scroll/selection state and must not invalidate the lane snapshot because `copyWith` creates a new directory object for them. For album details, key `id` plus `songs` list identity, not the album object. Add optional `BasicLibraryIndexPool? indexPool` to `SirenController`, with explicit ownership tracking. Store `_laneSnapshot`, `_installedLaneSourceKey`, `_requestedLaneSourceKey`, `_failedLaneSourceKey` and `_laneBuildGeneration`. Remove `_collectionsDigest()` and the four server `.length` fields from the hot cache signature.

```dart
final class BasicLibrarySourceKey {
  const BasicLibrarySourceKey({
    required this.catalogGeneration,
    required this.catalogSongs,
    required this.catalogAlbums,
    required this.query,
    required this.searchKind,
    required this.phase,
    required this.searchRemote,
    required this.directoryId,
    required this.directoryKey,
    required this.directorySongs,
    required this.albumId,
    required this.albumSongs,
    required this.remoteProvider,
    required this.remoteProviderId,
    required this.likedSongs,
    required this.localPlaylists,
    required this.serverPlaylists,
    required this.serverCollectedPlaylists,
    required this.serverAlbums,
    required this.serverLikedSongs,
    required this.localCollectionsAvailable,
  });

  final int catalogGeneration;
  final List<SirenSong> catalogSongs;
  final List<SirenAlbum> catalogAlbums;
  final String query;
  final String searchKind;
  final BasicPhase phase;
  final bool searchRemote;
  final String? directoryId;
  final String? directoryKey;
  final List<SirenSong>? directorySongs;
  final String? albumId;
  final List<SirenSong>? albumSongs;
  final Object? remoteProvider;
  final String remoteProviderId;
  final List<SirenSong> likedSongs;
  final List<BasicLocalPlaylist> localPlaylists;
  final List<BasicLocalPlaylist> serverPlaylists;
  final List<BasicLocalPlaylist> serverCollectedPlaylists;
  final List<SirenAlbum> serverAlbums;
  final List<SirenSong> serverLikedSongs;
  final bool localCollectionsAvailable;

  bool sameAs(BasicLibrarySourceKey other) =>
      catalogGeneration == other.catalogGeneration &&
      identical(catalogSongs, other.catalogSongs) &&
      identical(catalogAlbums, other.catalogAlbums) &&
      query == other.query && searchKind == other.searchKind &&
      phase == other.phase && searchRemote == other.searchRemote &&
      directoryId == other.directoryId &&
      directoryKey == other.directoryKey &&
      identical(directorySongs, other.directorySongs) &&
      albumId == other.albumId && identical(albumSongs, other.albumSongs) &&
      identical(remoteProvider, other.remoteProvider) &&
      remoteProviderId == other.remoteProviderId &&
      identical(likedSongs, other.likedSongs) &&
      identical(localPlaylists, other.localPlaylists) &&
      identical(serverPlaylists, other.serverPlaylists) &&
      identical(serverCollectedPlaylists, other.serverCollectedPlaylists) &&
      identical(serverAlbums, other.serverAlbums) &&
      identical(serverLikedSongs, other.serverLikedSongs) &&
      localCollectionsAvailable == other.localCollectionsAvailable;
}
```

The key intentionally does not digest list contents; all listed collection values are replaced with immutable lists when changed.

- [ ] **Step 3: Build candidate snapshots only on key change**

Apply the same cache key to albums. Call these helpers only from the existing search-lane branches of `_visibleSongs({int? lane})` / `_visibleAlbums({int? lane})`; directory, detail, liked and ordinary catalog branches continue returning their original source lists. The song helper is:

```dart
List<SirenSong> _filteredCatalogSongs() {
  if (_searchSongs != null &&
      identical(_searchSongsCatalog, _catalogSongs) &&
      _searchSongsGeneration == _catalogGeneration &&
      _searchSongsQuery == _query &&
      _searchSongsKind == _searchKind) {
    return _searchSongs!;
  }
  final List<SirenSong> rows = List<SirenSong>.unmodifiable(
    filterSirenSongs(_catalogSongs, _query),
  );
  _searchSongsCatalog = _catalogSongs;
  _searchSongsGeneration = _catalogGeneration;
  _searchSongsQuery = _query;
  _searchSongsKind = _searchKind;
  _searchSongs = rows;
  return rows;
}
```

Apply the corresponding `_filteredCatalogAlbums()` only to the album-search branch. Thus cache hits return the identical immutable search result, preventing `_publish()` from rerunning `filterSirenSongs`/`filterSirenAlbums` during scroll; rebuild only when the source list identity, catalog generation, query or search kind changes. On `_publish()`, construct the current key from source references plus catalog/query/search-kind/phase/searchRemote/directory/album/provider/local-collection values. If it matches `_installedLaneSourceKey`, mark ready and clear any abandoned request key; if it matches `_requestedLaneSourceKey`, keep pending without another `build`; if it differs from both, increment `_laneBuildGeneration`, mark pending and schedule one build. A failed key is not retried on every playback publish; clear it only when source changes or an explicit retry is requested. Keep the previous complete `laneItems` internally while pending. Build `BasicLibraryLaneState.fromViewState(_probeState(lane: lane))` inputs for all lanes and submit them to `BasicLibraryIndexPool`. The key ignores `BasicDirectory.index` and `anchor`, so `_observeWindow`/directory `copyWith` calls never submit lane jobs. Do not create a worker from a scroll callback.

On completion, accept only if both the reply generation and current source key still match; the pool returns `null` for superseded or closed builds. Install every lane's items and identity map in one state update, derive `selectedLaneIndex` from that map (`directory.index` in directory state), set `laneItemsGeneration` and `laneIndexReady: true`, then publish. A stale result is discarded. A worker error leaves `laneIndexReady: false` and publishes the existing loading/error state; never expose old-source rows or synchronously call `basicLibraryItems` per frame:

```dart
final BasicLibraryIndexSnapshot? candidate = await _indexPool.build(input);
if (candidate == null || _disposed || generation != _laneBuildGeneration ||
    !key.sameAs(_currentLaneSourceKey())) {
  return;
}
_laneSnapshot = candidate;
_installedLaneSourceKey = key;
_requestedLaneSourceKey = null;
_failedLaneSourceKey = null;
_laneItemsCache = List<List<BasicListItem>>.unmodifiable(
  candidate.lanes.map((BasicLaneIndex lane) => lane.items),
);
_publish();
```

- [ ] **Step 4: Install without changing initial-selection semantics**

Move `_selectInitialRow()` to run after the initial current-generation snapshot is installed, keeping the existing `if (_selection == null)` guard. If a worker fails after a source change, keep the prior complete snapshot only as internal state, leave `laneIndexReady: false`, and show the existing loading/error state; do not expose stale rows through `currentLaneItems`, publish partial lanes, or call `basicLibraryItems` as a per-frame fallback.

- [ ] **Step 5: Verify invalidation and stale generation behavior**

Run: `flutter test test/basic/library_index_generation_test.dart test/basic/siren_controller_test.dart -r expanded`
Expected: PASS; same-length identity replacement schedules exactly one new build, reordered replies never replace the newest generation, and scroll/player publishes reuse one snapshot.

- [ ] **Step 6: Commit controller generation snapshots**

```bash
git add lib/basic/basic_models.dart lib/basic/siren_controller.dart test/basic/library_index_generation_test.dart test/basic/siren_controller_test.dart
git commit -m "perf(controller): cache library lane indexes by generation"
```

## Task 3: Use Indexed Selection and O(1) Scroll Counts

**Files:** Modify `lib/basic/siren_controller.dart`; modify `lib/basic/basic_models.dart`; modify `test/basic/library_scroll_sync_141_test.dart`.

- [ ] **Step 1: Write identity-selection tests**

Use duplicate song titles and two row kinds with overlapping IDs. Verify selected row comes from the `(kind,id)` identity index, directory selection remains `directory.index`, and an absent identity uses the existing `basicSelectedItemIndex` fallback. The test must not assert selection by title or fixed offset.

- [ ] **Step 2: Read cached rows in all scroll paths**

Replace the `basicLibraryItems(_state)` call in `_observeWindow(double position)` with the installed current lane snapshot. Use its `items.length` for clamp, `items[row]` for nearest-row selection, and its identity map to compare the selected row without calling `basicSelectedItemIndex` on every move. Publish `selectedLaneIndex` from that same identity map; preserve directory `directory.index` semantics. Apply the same count source to `applyNativeArchiveScroll(double deltaRows, {bool committed = false, bool started = false})`, `_selectInitialRow`, and release/commit paths. Preserve `_maybeLoadMoreServerLiked(clamped.round())` and existing generation checks:

```dart
if (!_state.laneIndexReady || _laneSnapshot == null) return;
final BasicLaneIndex lane = _laneSnapshot!.lanes[_selectedLane];
final List<BasicListItem> items = lane.items;
if (items.isEmpty) {
  _listPosition = position;
  _publish();
  return;
}
final double clamped = position.clamp(0.0, (items.length - 1).toDouble());
if (_phase == BasicPhase.library) {
  final int row = clamped.round();
  final BasicDirectory? directory = _directory;
  final int selectedRow;
  if (directory != null) {
    selectedRow = directory.index;
  } else {
    final BasicSelection? selection = _selection;
    final int indexedRow = selection == null
        ? -1
        : lane.indexOf(selection.kind, selection.id);
    selectedRow = indexedRow >= 0
        ? indexedRow
        : basicSelectedItemIndex(_state, items);
  }
  if (row != selectedRow) {
    _selectRow(items, row, recordWindow: false, announce: false);
  }
}
```

Keep the existing list-position tolerance, remembered lane position, pagination trigger and final `_publish()` after this block.

- [ ] **Step 3: Replace HUD drag/inertia count projections**

In `lib/basic/basic_models.dart`, add this getter to `BasicViewState`:

```dart
List<BasicListItem> get currentLaneItems {
  if (!laneIndexReady) return const <BasicListItem>[];
  if (laneItems.isEmpty) return basicLibraryItems(this);
  if (selectedLane < 0 || selectedLane >= laneItems.length) {
    return const <BasicListItem>[];
  }
  return laneItems[selectedLane];
}
```

The empty-table fallback is only for manually-built legacy states; controller snapshots always publish a complete lane table. The previous complete snapshot remains stored in `laneItems` while a new generation is pending, but is not exposed through this getter. In `lib/basic/basic_hud.dart`, use `state.selectedLaneIndex` instead of `_selectedRow(state, items)` whenever the installed lane generation matches. Change the count reads at `:4048`, `:4106` and `:4362` to `widget.state.currentLaneItems.length`; never scan `basicLibraryItems` on those event paths.

- [ ] **Step 4: Run scroll synchronization and inertia tests**

Run:

```bash
flutter test test/basic/library_scroll_sync_141_test.dart test/basic/library_scroll_inertia_test.dart test/basic/siren_controller_test.dart -r expanded
```

Expected: PASS; fractional `listPosition`, nearest-row preview, release snap, archive start/move/commit, no-play/no-queue behavior, inertia direction and one final commit all match existing tests.

## Task 4: Project Only Visible Portrait Library Rows

**Files:** Modify `lib/basic/basic_hud.dart`; modify `lib/hud/portrait/portrait_layout.dart`; modify `lib/hud/portrait/portrait_pages_library.dart`; modify `test/basic/portrait_hud_142_test.dart`; modify `test/hud/portrait_scroll_bounds_test.dart`.

- [ ] **Step 1: Add an indexed-access regression fixture**

Build a ready `BasicViewState` with `laneItems: <List<BasicListItem>>[countingRows]`, `laneIndexReady: true`, and an explicitly installed `selectedLaneIndex` for a 2,000-row counting `ListBase<BasicListItem>`. Paint at the top, middle and last legal scroll position. Assert item reads and emitted row commands are bounded by visible rows plus one guard row, and the last hit preserves the original row index.

- [ ] **Step 2: Add a lazy row view in the HUD**

At the top of `_buildPortraitFrame`, replace `basicLibraryItems(state)` with `final List<BasicListItem> items = state.currentLaneItems;`. Replace `_selectedRow(state, items)` with `final int selected = !state.laneIndexReady ? 0 : (state.selectedLaneIndex >= 0 ? state.selectedLaneIndex : _selectedRow(state, items));`. The fallback is only for manually constructed legacy states with no installed selection index; production controller states use the cached lane list and O(1) `selectedLaneIndex`.

Implement this read-only mapped list in `lib/basic/basic_hud.dart` and use it for home rows and directory tuples:

```dart
final class _MappedReadOnlyList<S, T> extends ListBase<T> {
  _MappedReadOnlyList(this.source, this.project);
  final List<S> source;
  final T Function(S value) project;

  @override
  int get length => source.length;

  @override
  T operator [](int index) => project(source[index]);

  @override
  set length(int value) => throw UnsupportedError('read-only projection');

  @override
  void operator []=(int index, T value) =>
      throw UnsupportedError('read-only projection');
}
```

Add `import 'dart:collection';`. Use these views rather than eager list literals:

```dart
final List<PortraitRow> homeRows = _MappedReadOnlyList<BasicListItem, PortraitRow>(
  items,
  (BasicListItem item) => PortraitRow(title: item.title, kind: item.kind),
);
final List<(String, String, String, String)> directoryRows =
    _MappedReadOnlyList<BasicListItem, (String, String, String, String)>(
  items,
  (BasicListItem item) => (item.title, item.artist, '', item.kind),
);
```

Pass `homeRows` to `PortraitArchive.rows` and `directoryRows` to `paintPortraitCollectionPage`. In `_buildPortraitFrame`, feed `items.length` to the subtitle and use the lazy views only for page rows. When `laneIndexReady` is false, show `正在更新…`, do not create row hits, and keep player/footer controls active.

- [ ] **Step 3: Keep page total height independent of lazy reads**

Keep `portrait_layout.dart` row count based on `archive.rows.length`; retain `c.visibleRows` before reading `archive.rows[row]`. In `portrait_pages_library.dart`, retain full row count for `onLayout` and scroll maximum while iterating only the `(first,last)` interval. Do not change `portraitRowHeight`, current-row slot offset, or hit action format.

- [ ] **Step 4: Gate stale and pending snapshots**

When `BasicViewState.laneIndexReady` is false, show a transient updating state and emit no row hits; once a matching generation publishes, rows and hit actions become active. Ensure this gate does not suppress player/footer controls and does not change non-library modal pages.

- [ ] **Step 5: Run portrait rendering and scroll bounds tests**

Run:

```bash
flutter test test/basic/portrait_hud_142_test.dart test/hud/portrait_scroll_bounds_test.dart test/hud/portrait_gallery_page_test.dart test/basic/library_scroll_sync_141_test.dart test/basic/library_scroll_inertia_test.dart -r expanded
```

Expected: PASS; the 2,000-row fixture reads only the visible window, all current bounds/hits remain valid, and top/middle/end scroll positions show no blank-frame or stale-row action.

- [ ] **Step 6: Analyze and commit the main library optimization**

Run: `dart analyze lib/basic/basic_models.dart lib/basic/basic_index_worker.dart lib/basic/siren_controller.dart lib/basic/basic_hud.dart lib/hud/portrait/portrait_layout.dart lib/hud/portrait/portrait_pages_library.dart`
Expected: `No issues found!`

```bash
git diff --check
git add lib/basic/basic_models.dart lib/basic/siren_controller.dart lib/basic/basic_hud.dart lib/hud/portrait/portrait_layout.dart lib/hud/portrait/portrait_pages_library.dart test/basic/library_index_generation_test.dart test/basic/siren_controller_test.dart test/basic/library_scroll_sync_141_test.dart test/basic/library_scroll_inertia_test.dart test/basic/portrait_hud_142_test.dart test/hud/portrait_scroll_bounds_test.dart
git commit -m "perf(ui): use indexed snapshots for portrait library scroll"
```

## Self-Review

- Spec coverage: source-identity generation, lane snapshots, `(kind,id)` map, visible row projection, pending/stale generation handling, fractional scroll, release snap, inertia, directory semantics and pagination trigger are addressed.
- Complexity: `_collectionsDigest()` and scroll-frame `basicLibraryItems`/selection scans are removed from production hot paths; only source changes build an index. Visible rendering uses indexed `ListBase` views and preserves full list length for layout.
- Compatibility: keep `BasicViewState.laneItems` and `basicLibraryItems` for existing readers and manually-built tests; a snapshot is published as a complete lane set.
- Ordering: start after the index-pool commit; controller/model/index-generation tasks can run in a separate worktree beside the grid culling/projection work. Keep `lib/basic/basic_hud.dart` out of both parallel feature commits; a dedicated HUD integration worktree applies the pending-state gate, lazy row views and prefetch direction once both branches are available. The grid and library feature commits remain separate. Do not push.
