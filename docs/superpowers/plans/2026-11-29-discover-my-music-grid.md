# Discover and My Music Grid Implementation Plan

> **For agentic workers:** Execute with an authorized `ginka/deepseek-v4.1-flash` high-reasoning subagent in an independent worktree. Work task-by-task and commit each completed task; do not push.

**Goal:** Bound Discover and My Music grid scroll work by the visible window, keep non-active list projections out of scroll rebuilds, and prefetch one adjacent row through the bounded artwork worker.

**Architecture:** Portrait painters calculate visible rows from their fixed content clip and stride before indexing entries; landscape Discover keeps its existing `visibleIndices` window and additionally culls artwork rectangles. BasicApp caches projections by immutable source-list identity and passes only the active page projection. Paint paths report adjacent-row artwork keys to `BasicCoverImages.prime` at prefetch priority; rendering and decode stay on the UI side.

**Tech Stack:** Dart 3.13, Flutter Canvas command model, existing `PortraitCanvas` and `DiscoverCard`, `BasicCoverImages`, worker facade from `2026-11-29-scroll-workers.md`; no added dependencies.

---

## File Map

| File | Responsibility |
|---|---|
| Modify `lib/hud/portrait/portrait_discover_page.dart` | Compute visible tile/list rows before reading `entries`; preserve count-based height and global indices. |
| Modify `lib/hud/portrait/portrait_pages_gallery.dart` | Compute visible gallery rows before reading `tiles`; retain total row count and actions. |
| Modify `lib/hud/portrait/portrait_canvas.dart` | Record visible and adjacent prefetch artwork keys without issuing offscreen image commands. |
| Modify `lib/hud/widgets/discover_card.dart` | Retain `visibleIndices`; skip image calls when the actual artwork rect does not intersect the viewport; report prefetch keys. |
| Modify `lib/basic/basic_hud.dart` | Forward scroll direction and carry prefetch URLs from both portrait and landscape painters. |
| Modify `lib/basic/basic_hud_resources.dart` | Add a narrow `primeImages` port that delegates to `BasicCoverImages.prime`. |
| Modify `lib/basic/basic_app.dart` | Cache row/tile projections by immutable source identity; supply only active likes/playlists/gallery data and direction. |
| Create `lib/basic/basic_projection_cache.dart` | Small identity-keyed immutable projection cache used by likes, playlists and gallery projections. |
| Modify `test/basic/discover_columns_test.dart` | Add large-list portrait tile and row access-count tests. |
| Modify `test/hud/portrait_gallery_page_test.dart` | Add large-list gallery indexed-read and action preservation tests. |
| Modify `test/hud/t38/discover_card_test.dart` | Add landscape artwork viewport and image-command bounds tests. |
| Create `test/basic/basic_projection_cache_test.dart` | Prove identity invalidation and reuse without public performance counters. |
| Modify `test/basic/basic_app_test.dart` | Verify active saved projections preserve row data and global action indices. |

## Task 1: Add Large-List Painter Regression Tests

**Files:** Modify `test/basic/discover_columns_test.dart`; modify `test/hud/portrait_gallery_page_test.dart`.

- [ ] **Step 1: Add a counting indexed list test helper**

In each test file, import `dart:collection` and add the same minimal test-only `ListBase` wrapper (do not add a production abstraction just for tests):

```dart
class _CountingList<E> extends ListBase<E> {
  _CountingList(this.values);
  final List<E> values;
  int reads = 0;

  @override
  int get length => values.length;

  @override
  E operator [](int index) {
    reads += 1;
    return values[index];
  }

  @override
  set length(int value) => throw UnsupportedError('fixed test list');

  @override
  void operator []=(int index, E value) =>
      throw UnsupportedError('fixed test list');
}
```

- [ ] **Step 2: Write failing Discover grid and list access tests**

Use 1,000 entries with stable `index` and image URLs. Paint at the top and near the maximum scroll. Assert `reads < 80`, image commands and hits are bounded by rows in the viewport, and the bottom visible hit still uses `discover:item:999`. Repeat the row-list branch with `tab: 'charts'`, `scroll: 500 * 68`, and assert only a bounded number of entry reads. Keep the existing 13-entry geometry tests unchanged.

- [ ] **Step 3: Write failing gallery access/action test**

Use 1,000 tiles whose `action` values include their original global indices. Paint near the end of content. Assert `reads < 80`, a visible late tile retains `music:result:4:999`, and the first tile has no hit. Keep existing 30-tile maximum-scroll test.

- [ ] **Step 4: Run the painter tests and confirm they fail on full traversal**

Run: `flutter test test/basic/discover_columns_test.dart test/hud/portrait_gallery_page_test.dart -r expanded`
Expected: FAIL because current painters read all 1,000 entries/tiles before clipping.

## Task 2: Window Portrait Discover and Gallery Before Indexing

**Files:** Modify `lib/hud/portrait/portrait_discover_page.dart`; modify `lib/hud/portrait/portrait_pages_gallery.dart`.

- [ ] **Step 1: Window Discover tile rows**

In `paintPortraitDiscoverPage`, retain `entries.length` for `tileRows` and total height. Replace `entries.skip(1)` with visible row and column indexing:

```dart
final int tileRows = entries.length <= 1
    ? 0
    : (entries.length - 1 + columns - 1) ~/ columns;
final (int firstRow, int lastRow) = c.visibleRows(y, tileStride, tileRows);
final double playWidth = c.measure('▶ 全部', 9);
for (int row = firstRow; row < lastRow; row += 1) {
  for (int column = 0; column < columns; column += 1) {
    final int entryOffset = 1 + row * columns + column;
    if (entryOffset >= entries.length) break;
    final PortraitDiscoverEntry tile = entries[entryOffset];
    final int actionIndex = tile.index;
    final double x = 20 + column * tileStep;
    final double top = y + row * tileStride;
    c.fill(Rect.fromLTWH(x, top, cardWidth, coverSize), c.surface);
    if (tile.image.isNotEmpty) {
      c.image(tile.image, Rect.fromLTWH(x, top, coverSize, coverSize));
    }
    c.text(_pad(actionIndex + 1), x + coverSize + 6, top + 8,
        size: 8, width: 19, color: c.muted);
    final double playRight = x + cardWidth;
    final double playLeft = playRight - playWidth;
    final double titleLimit = math.max(48, playLeft - 6 - x);
    c.text(tile.title, x, top + coverSize + 9,
        size: 12, width: titleLimit, weight: 'demibold');
    c.text(tile.artist, x, top + coverSize + 29,
        size: 9, width: cardWidth, color: c.muted);
    final Rect tileRect = Rect.fromLTWH(x, top, cardWidth, coverSize + 42);
    final Rect? visible = _intersect(
      tileRect,
      Rect.fromLTWH(20, 130, w - 40, contentBottom - 130),
    );
    if (visible != null && visible.height >= 8) {
      c.hit(visible, '$portraitDiscoverItemPrefix$actionIndex', tile.title);
      if (tile.isPlaylist) {
        c.text('▶ 全部', playLeft, top + coverSize + 10,
            size: 9, width: playWidth + 2);
        c.hit(
          Rect.fromLTWH(playLeft - 4, top + coverSize, playWidth + 4, 42),
          '$portraitPlayDiscoverPrefix$actionIndex',
          '播放全部',
        );
      }
    }
  }
}
y += tileRows * tileStride;
```

- [ ] **Step 2: Window Discover list rows before calling `c.row`**

Use `final (int first, int last) = c.visibleRows(y, 68, entries.length);` and access only entries in that interval:

```dart
final (int first, int last) = c.visibleRows(y, 68, entries.length);
for (int index = first; index < last; index += 1) {
  final PortraitDiscoverEntry entry = entries[index];
  c.row(y + index * 68,
      title: entry.title,
      artist: entry.artist,
      stamp: '',
      action: '$portraitDiscoverItemPrefix${entry.index}',
      number: _pad(entry.index + 1),
      remove: entry.isPlaylist ? '$portraitPlayDiscoverPrefix${entry.index}' : '',
      image: entry.image,
      hasImage: entry.image.isNotEmpty);
}
y += entries.length * 68;
```

Keep total height as `entries.length * 68`; this also prevents offscreen `PortraitCanvas.icon('close', ...)` calls, which are not clip-gated.

- [ ] **Step 3: Window gallery rows before reading tiles**

In `paintPortraitGalleryPage`, calculate the complete row count, then index only the visible range:

```dart
final int tileRows = (tiles.length + columns - 1) ~/ columns;
final (int first, int last) = c.visibleRows(y, stride, tileRows);
for (int row = first; row < last; row += 1) {
  for (int column = 0; column < columns; column += 1) {
    final int index = row * columns + column;
    if (index >= tiles.length) break;
    final PortraitGalleryTile tile = tiles[index];
    final double x = 20 + column * columnStep;
    final double tileTop = y + row * stride;
    c.fill(Rect.fromLTWH(x, tileTop, cardWidth, cardWidth), c.surface);
    if (tile.cover.isNotEmpty) {
      c.image(tile.cover, Rect.fromLTWH(x, tileTop, cardWidth, cardWidth));
    }
    final double textWidth = tile.isPlaylist
        ? math.max(48.0, cardWidth - 65)
        : cardWidth;
    c.text(tile.title, x, tileTop + titleDy + cardWidth,
        size: 13, width: textWidth, weight: 'demibold');
    c.text(tile.subtitle, x, tileTop + artistDy + cardWidth,
        size: 10, width: cardWidth, color: c.muted);
    c.hit(
      Rect.fromLTWH(x, tileTop, cardWidth, cardWidth + hitHeight),
      tile.action,
      tile.title,
    );
    if (tile.isPlaylist && tile.playAction.isNotEmpty) {
      final double playWidth = c.measure('▶ 全部', 9);
      c.text('▶ 全部', x + cardWidth - playWidth - 2,
          tileTop + cardWidth + 11, size: 9, width: playWidth + 2);
      c.hit(
        Rect.fromLTWH(x + cardWidth - playWidth - 6,
            tileTop + cardWidth, playWidth + 6, 44),
        tile.playAction,
        '播放全部',
      );
    }
  }
}
```

Preserve the existing `tileTop`, hit height, playlist action and maximum scroll derived from full `tiles.length`; do not read `tiles[index]` before checking the range.

- [ ] **Step 4: Run the bounded-read and existing geometry tests**

Run: `flutter test test/basic/discover_columns_test.dart test/hud/portrait_gallery_page_test.dart test/hud/portrait_scroll_bounds_test.dart -r expanded`
Expected: PASS; indexed reads remain below the test bound at top/middle/end, late global actions remain correct, and prior layout/scroll bounds are unchanged.

- [ ] **Step 5: Commit portrait painter windowing**

```bash
git add lib/hud/portrait/portrait_discover_page.dart lib/hud/portrait/portrait_pages_gallery.dart test/basic/discover_columns_test.dart test/hud/portrait_gallery_page_test.dart
git commit -m "perf(ui): window portrait discover and gallery rows"
```

## Task 3: Cull Landscape Artwork by Its Own Bounds

**Files:** Modify `lib/hud/widgets/discover_card.dart`; modify `test/hud/t38/discover_card_test.dart`.

- [ ] **Step 1: Add an edge-viewport image regression test**

Build a 1,000-entry `DiscoverModel` with unique image keys, set `scroll` so the last visible card is clipped to its text/footer area, and compare image keys emitted with `DiscoverCard.visibleIndices`. Assert an artwork rectangle fully outside `DiscoverCard.layout(bounds, count).viewport` produces no image call while the card's existing visible hit remains. Also assert fully visible covers still produce one image call.

- [ ] **Step 2: Run the landscape test and confirm the edge image is emitted**

Run: `flutter test test/hud/t38/discover_card_test.dart -r expanded`
Expected: FAIL only for the new edge-image assertion; existing geometry and hit assertions remain passing.

- [ ] **Step 3: Check image intersection at emission**

In `_Painter.artwork`, keep background fill and aspect-ratio fit unchanged. Build the image rectangle in command coordinates, translate only a copy for the viewport check, and skip the image command when there is no intersection:

```dart
final double aspect = math.max(0.1, entry.imageAspect);
final double imageWidth = math.min(available, height * aspect);
final double imageHeight = imageWidth / aspect;
final double imageLeft = left + (available - imageWidth) / 2;
final double imageTop = y + top + (height - imageHeight) / 2;
final Rect viewport = DiscoverCard.layout(model.bounds, model.loadedCount).viewport;
final Rect imageInViewport = Rect.fromLTWH(
  imageLeft, imageTop, imageWidth, imageHeight,
).translate(0, -model.scroll);
if (!DiscoverCard._isEmpty(
    DiscoverCard._intersected(imageInViewport, viewport))) {
  canvas.image(entry.image, imageLeft, imageTop, imageWidth, imageHeight);
}
```

Do not change `visibleIndices` or `contentHit`, so partially visible card hit behavior is preserved; keep the enclosing clip/translate/restore commands unchanged.

- [ ] **Step 4: Run landscape Discover tests**

Run: `flutter test test/hud/t38/discover_card_test.dart test/hud/discover_test.dart -r expanded`
Expected: PASS; offscreen artwork commands are omitted and all existing card, hit and paging tests pass.

## Task 4: Cache Active-Page Projections and Add Directional Prefetch

**Files:** Create `lib/basic/basic_projection_cache.dart` and `test/basic/basic_projection_cache_test.dart`; modify `lib/basic/basic_app.dart`, `lib/basic/basic_hud.dart`, `lib/basic/basic_hud_resources.dart`, `lib/hud/portrait/portrait_canvas.dart`, `lib/hud/widgets/discover_card.dart`, and `test/basic/basic_app_test.dart`.

- [ ] **Step 1: Test identity-cache behavior first**

Add unit tests for a projection cache whose builder runs once for the same source list object and again for a new list with identical length:

```dart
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

  expect(identical(a, b), isTrue);
  expect(identical(b, c), isFalse);
  expect(c, <int>[3, 4]);
  expect(builds, 2);
});
```

- [ ] **Step 2: Run the projection-cache test and confirm the missing type**

Run: `flutter test test/basic/basic_projection_cache_test.dart -r expanded`
Expected: FAIL because `IdentityProjectionCache` does not exist.

- [ ] **Step 3: Implement immutable identity-keyed projection cache**

Create `IdentityProjectionCache<S extends Object, T>` with `project(S source, T Function(S source) build)`, store the last source reference and result, and reuse only when `identical(source, _source)` is true. Cache projections separately for liked rows, playlist rows and gallery tiles, with distinct gallery caches for saved collection lane 3 and album lane 4 because their action strings encode different source lanes. Do not key by list length or content digest:

```dart
final class IdentityProjectionCache<S extends Object, T> {
  S? _source;
  T? _value;
  bool _hasValue = false;

  T project(S source, T Function(S source) build) {
    if (_hasValue && identical(source, _source)) return _value!;
    final T value = build(source);
    _source = source;
    _value = value;
    _hasValue = true;
    return value;
  }

  void clear() {
    _source = null;
    _value = null;
    _hasValue = false;
  }
}
```

Projection builders must return immutable lists; use one cache instance per projection shape.

- [ ] **Step 4: Limit BasicApp projection to active content**

In `BasicApp.build`, pass liked rows only when saved lane 1 is active, playlist rows only when saved lane 2 is active, and gallery tiles only for active saved lanes 3/4. Resolve each source list once and pass it through the identity cache, so a scroll `setState` does not rebuild the full row/tile model list. Keep separate gallery cache instances for lanes 3/4 even if both source lists are the same empty constant; action strings depend on the lane. Keep the existing projection and action-string formats unchanged.

- [ ] **Step 5: Carry prefetch URLs through the frame**

Add a deduplicated `prefetchImages` collection to `PortraitCanvas` and a `prefetch(String key)` operation to `DiscoverCanvas`. `paintPortraitDiscoverPage`, `paintPortraitGalleryPage`, and horizontal `DiscoverCard` add URLs from exactly one adjacent row in the scroll direction after computing the visible row range. Pass direction from scroll callbacks in `BasicApp` through `BasicHudFrame.build`. Add `BasicGlyphPorts.primeImages(Iterable<String>)` and call it after frame composition; it delegates to `BasicCoverImages.prime(urls, prefetch: true)`. `image()` remains visible priority. If a visible request targets an URL still being decoded from prefetch, `BasicCoverImages.imageFor` calls the cache facade's `promote(url)` to upgrade that queued request without duplicate work. Do not alter `DiscoverArtwork` scope/generation; a prefetch never sets or replaces the visible scope.

- [ ] **Step 6: Test projection reuse, prefetch bounds and lifecycle**

In `test/basic/basic_projection_cache_test.dart`, use a counting mapper to prove repeated projection with the same immutable source list returns the identical list and does not increase the build count; replace the source with a same-length list and assert a rebuild. In `test/basic/basic_app_test.dart`, use unique tile action values to verify active saved projection still carries the correct original global lane/index. Do not add public diagnostic counters to `BasicApp`.

- [ ] **Step 7: Run all grid/cache integration tests**

Run:

```bash
flutter test test/basic/basic_projection_cache_test.dart test/basic/basic_app_test.dart test/basic/discover_columns_test.dart test/hud/portrait_gallery_page_test.dart test/hud/t38/discover_card_test.dart test/hud/discover_test.dart test/basic/discover_wiring_test.dart -r expanded
```

Expected: PASS; image and projection counts are bounded by the viewport, global action indices and scroll maxima remain unchanged, and stale Discover scopes do not update the active page.

- [ ] **Step 8: Analyze and commit grid integration**

Run: `dart analyze lib/basic/basic_projection_cache.dart lib/basic/basic_app.dart lib/basic/basic_hud.dart lib/basic/basic_hud_resources.dart lib/hud/portrait/portrait_canvas.dart lib/hud/portrait/portrait_discover_page.dart lib/hud/portrait/portrait_pages_gallery.dart lib/hud/widgets/discover_card.dart`
Expected: `No issues found!`

```bash
git diff --check
git add lib/basic/basic_projection_cache.dart lib/basic/basic_app.dart lib/basic/basic_hud.dart lib/basic/basic_hud_resources.dart lib/hud/portrait/portrait_canvas.dart lib/hud/portrait/portrait_discover_page.dart lib/hud/portrait/portrait_pages_gallery.dart lib/hud/widgets/discover_card.dart test/basic/basic_projection_cache_test.dart test/basic/basic_app_test.dart test/basic/discover_columns_test.dart test/hud/portrait_gallery_page_test.dart test/hud/t38/discover_card_test.dart
git commit -m "perf(ui): bound discover and music grid scrolling"
```

## Self-Review

- Spec coverage: portrait grid/list, My Music likes/playlists/gallery, horizontal Discover image bounds, active-page projection cache, visible-priority requests and one-row directional prefetch are covered.
- Index semantics: all geometry uses the full list length; drawing indexes only the visible interval; emitted actions keep the original global index.
- Cache semantics: the projection cache uses object identity so same-length replacement invalidates; artwork memory/disk limits are untouched.
- Parallel scope: Tasks 1–3 and the active-page projection cache can run beside the worker foundation in a separate worktree. Defer prefetch calls that require new worker APIs until the artwork worker commit is available. Keep `lib/basic/basic_hud.dart` out of both parallel feature commits; a dedicated HUD integration worktree wires scroll direction through `BasicHudFrame` and invokes priming after both grid and controller changes are present.
