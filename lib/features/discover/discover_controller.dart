import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:rhine_music_database/domain/domain.dart';

import 'discover_route.dart';
import 'discover_routes.dart';
import 'discover_tab.dart';

/// 执行一次发现页请求，返回统一分页结果。
///
/// 由宿主（M3/M4 的会话层）注入；本模块不直接访问 Bridge 或网络。
typedef DiscoverPageLoader = Future<PageResult<MediaItem>> Function(
  DiscoverRequest request,
);

/// 执行一次分类列表请求。
typedef DiscoverCategoryLoader = Future<List<MediaCategory>> Function(
  DiscoverRequest request,
);

/// 读取当前来源的本地播放历史。
typedef DiscoverHistoryLoader = Future<List<MediaItem>> Function();

/// 分类的默认值，与 Qt 端一致。
const String discoverAllCategory = '全部';

/// 新歌速递的默认地区 id（Qt 端默认 5）。
const String discoverDefaultArea = '5';

/// 发现页状态机：tab、分类/地区筛选、分页与去重。
///
/// 所有外部依赖都是注入的回调或路由接缝，测试可以只用 feature-local 的 fake。
class DiscoverController extends ChangeNotifier {
  DiscoverController({
    required this.provider,
    required DiscoverPageLoader loadPage,
    DiscoverRouteSeam? seam,
    this.loadCategories,
    this.loadHistory,
    bool signedIn = false,
    String category = discoverAllCategory,
    String area = discoverDefaultArea,
    List<MediaCategory> categories = const <MediaCategory>[],
  })  : seam = seam ?? DiscoverRouteSeam.of(provider),
        _loadPage = loadPage,
        _signedIn = signedIn,
        _category = category,
        _area = area,
        _categories = List<MediaCategory>.of(categories);

  final MusicProvider provider;
  final DiscoverRouteSeam seam;
  final DiscoverCategoryLoader? loadCategories;
  final DiscoverHistoryLoader? loadHistory;

  final DiscoverPageLoader _loadPage;
  final List<MediaCategory> _categories;
  final List<MediaItem> _items = <MediaItem>[];
  List<DiscoverArea> _areas = const <DiscoverArea>[];

  bool _signedIn;
  String _category;
  String _area;
  DiscoverTab _tab = DiscoverTab.playlists;
  int _offset = 0;
  bool _more = false;
  bool _loading = false;
  bool _loadingMore = false;
  bool _categoriesLoading = false;
  bool _disposed = false;
  int _generation = 0;
  String? _status;
  MusicFailure? _failure;
  PageResult<MediaItem>? _lastPage;

  /// 当前来源可见的 tab；能力外的 tab 不渲染。
  List<DiscoverTab> get tabs => seam.tabs;

  DiscoverTab get tab => _tab;
  String get category => _category;
  String get area => _area;
  bool get signedIn => _signedIn;

  List<MediaItem> get items => List<MediaItem>.unmodifiable(_items);
  List<MediaCategory> get categories => List<MediaCategory>.unmodifiable(_categories);
  List<DiscoverArea> get areas => List<DiscoverArea>.unmodifiable(_areas);
  int get offset => _offset;
  bool get more => _more;
  bool get loading => _loading;
  bool get loadingMore => _loadingMore;
  bool get categoriesLoading => _categoriesLoading;
  bool get busy => _loading || _loadingMore;
  bool get canLoadMore => _more && !busy;
  String? get status => _status;
  MusicFailure? get failure => _failure;
  bool get isEmpty => _items.isEmpty && !_loading;
  bool get isGated => _tab.requiresLogin && !_signedIn;
  bool get usesCategory => _tab.usesCategory;
  bool get usesArea => _tab.usesArea;

  /// 当前 tab 下可用于展示的分类（含默认的“全部”）。
  List<MediaCategory> get categoryChoices {
    final choices = <MediaCategory>[
      const MediaCategory(id: discoverAllCategory, name: discoverAllCategory),
    ];
    for (final entry in _categories) {
      if (entry.id == discoverAllCategory || entry.name == discoverAllCategory) {
        continue;
      }
      choices.add(entry);
    }
    return List<MediaCategory>.unmodifiable(choices);
  }

  /// 上一次成功请求的原始分页（调试/测试用，不参与渲染）。
  PageResult<MediaItem>? get lastPage => _lastPage;

  /// 切换 tab：清空内容后重新读取；需要登录的 tab 只提示不发请求。
  ///
  /// 与 Qt 一致，重复点击当前 tab 也会重新拉取（点击即刷新）。
  Future<void> selectTab(DiscoverTab tab) async {
    // 正在加载时重复点同一个 tab 忽略；切换别的 tab 允许取消旧请求。
    if (_tab == tab && busy) {
      return;
    }
    // 切 tab 会清空内容与筛选，旧请求的响应不再适用于当前视图：
    // 必须先作废代际，否则 unsupported / 需要登录的早退路径上的旧响应会写回新视图。
    _invalidateInFlight();
    _tab = tab;
    _failure = null;
    _items.clear();
    _offset = 0;
    _more = false;
    _lastPage = null;
    if (!seam.supports(tab)) {
      _status = '不支持的发现类别';
      _notify();
      return;
    }
    if (tab.requiresLogin && !_signedIn) {
      _status = _gateMessage(tab);
      _notify();
      return;
    }
    if (tab.usesCategory) {
      unawaited(ensureCategories());
    }
    await _load(append: false);
  }

  /// 切换分类；只在分类歌单 tab 生效。
  Future<void> selectCategory(String category) async {
    if (!_tab.usesCategory || category == _category) {
      return;
    }
    _category = category;
    await _load(append: false);
  }

  /// 切换新歌地区；只在新歌速递 tab 生效。
  Future<void> selectArea(String area) async {
    if (!_tab.usesArea || area == _area) {
      return;
    }
    _area = area;
    await _load(append: false);
  }

  /// 页面首次挂载时调用：未加载过且非忙碌时读取当前 tab。
  Future<void> initialize() async {
    if (busy || _items.isNotEmpty || _status != null) {
      return;
    }
    final available = tabs;
    if (available.isEmpty) {
      _status = '不支持的发现类别';
      _notify();
      return;
    }
    if (!available.contains(_tab)) {
      _tab = available.first;
    }
    await selectTab(_tab);
  }

  /// 首次进入或下拉刷新。
  Future<void> refresh() async {
    if (_tab.requiresLogin && !_signedIn) {
      // 需要登录的 tab 不允许发请求，在途响应同样失去资格。
      _invalidateInFlight();
      _status = _gateMessage(_tab);
      _notify();
      return;
    }
    await _load(append: false);
  }

  /// 追加下一页；失败时保留已加载内容。
  Future<void> loadMore() async {
    if (!_more || busy || isGated) {
      return;
    }
    await _load(append: true);
  }

  /// 失败后重试当前页；分页失败时保留已加载内容并继续追加。
  Future<void> retry() async {
    await _load(append: _items.isNotEmpty);
  }

  /// 作废所有在途请求，并让加载标志立即收敛为空闲。
  ///
  /// 递增代际号后，旧 Future 的成功、失败与 `finally` 续体都会因 token 不匹配
  /// 而退出（见 [_load] / [_loadHistory]）；清 loading 标志则保证被丢弃的请求
  /// 不会把界面留在“加载中”，也不会让 `busy` 挡住后续交互。
  /// 本方法不自行通知，调用方负责在状态收敛后统一 [_notify]。
  void _invalidateInFlight() {
    _generation++;
    _loading = false;
    _loadingMore = false;
  }

  Future<void> _load({required bool append}) async {
    if (_tab.local) {
      await _loadHistory();
      return;
    }
    final token = ++_generation;
    final start = append ? _offset : 0;
    if (!append) {
      _items.clear();
      _offset = 0;
      _more = false;
      // 地区列表保留：响应未带 areas 时仍可切回默认地区。
    }
    _loading = !append;
    _loadingMore = append;
    _failure = null;
    _status = '正在读取…';
    _notify();
    try {
      final request = seam.page(
        _tab,
        offset: start,
        category: _category,
        area: _area,
      );
      final page = await _loadPage(request);
      if (token != _generation || _disposed) {
        return;
      }
      _accept(page, append: append, start: start);
    } on MusicFailure catch (failure) {
      if (token != _generation || _disposed) {
        return;
      }
      _failure = failure;
      _status = failure.message;
    } catch (error) {
      if (token != _generation || _disposed) {
        return;
      }
      final failure = MusicFailure.runtimeUnavailable();
      _failure = failure;
      _status = '发现页读取失败：$error';
    } finally {
      if (token == _generation && !_disposed) {
        _loading = false;
        _loadingMore = false;
        _notify();
      }
    }
  }

  void _accept(PageResult<MediaItem> page, {required bool append, required int start}) {
    _lastPage = page;
    final merged = append ? _merge(_items, page.items) : List<MediaItem>.of(page.items);
    _items
      ..clear()
      ..addAll(merged);
    _offset = start + page.rawCount;
    if (page.areas.isNotEmpty) {
      _areas = List<DiscoverArea>.unmodifiable(page.areas);
    }
    // 空页且没有推进偏移时不再提供“加载更多”，避免死循环。
    _more = page.more && (page.rawCount > 0 || page.items.isNotEmpty);
    _status = _items.isEmpty ? '暂无内容' : '已载入 ${_items.length} 条';
    _loading = false;
    _loadingMore = false;
  }

  Future<void> _loadHistory() async {
    final token = ++_generation;
    _loading = true;
    _failure = null;
    _status = '正在读取…';
    _notify();
    try {
      final reader = loadHistory;
      final history = reader == null
          ? const <MediaItem>[]
          : await reader();
      if (token != _generation || _disposed) {
        return;
      }
      _items
        ..clear()
        ..addAll(_merge(const <MediaItem>[], history));
      _more = false;
      _status = _items.isEmpty ? '暂无内容' : '已载入 ${_items.length} 条';
    } on MusicFailure catch (failure) {
      if (token != _generation || _disposed) {
        return;
      }
      _failure = failure;
      _status = failure.message;
    } catch (error) {
      if (token != _generation || _disposed) {
        return;
      }
      _failure = MusicFailure.runtimeUnavailable();
      _status = '播放历史读取失败：$error';
    } finally {
      if (token == _generation && !_disposed) {
        _loading = false;
        _notify();
      }
    }
  }

  /// 读取分类列表；已加载或正在加载时直接返回。
  Future<void> ensureCategories() async {
    final loader = loadCategories;
    if (loader == null || _categories.isNotEmpty || _categoriesLoading) {
      return;
    }
    _categoriesLoading = true;
    _notify();
    try {
      final values = await loader(seam.categories());
      if (_disposed) {
        return;
      }
      _categories
        ..clear()
        ..addAll(_normalizeCategories(values));
    } on MusicFailure catch (failure) {
      if (!_disposed) {
        _failure = failure;
        _status = failure.message;
      }
    } catch (error) {
      if (!_disposed) {
        _failure = MusicFailure.runtimeUnavailable();
        _status = '分类读取失败：$error';
      }
    } finally {
      if (!_disposed) {
        _categoriesLoading = false;
        _notify();
      }
    }
  }

  /// 登录状态变化：退出登录时按 Qt 的 cancel() 语义复位发现页。
  void setSignedIn(bool value) {
    if (_signedIn == value) {
      return;
    }
    _signedIn = value;
    if (!value) {
      // 注销后旧账号的响应不再有资格写入：作废代际并立即收敛加载标志，
      // 避免迟到的成功/失败/`finally` 覆盖本次复位。
      _invalidateInFlight();
      _tab = DiscoverTab.playlists;
      _category = discoverAllCategory;
      _area = discoverDefaultArea;
      _items.clear();
      _areas = const <DiscoverArea>[];
      _offset = 0;
      _more = false;
      _lastPage = null;
      _status = null;
      _failure = null;
    }
    _notify();
  }

  void clearStatus() {
    if (_status == null && _failure == null) {
      return;
    }
    _status = null;
    _failure = null;
    _notify();
  }

  /// 网易云 /playlist/catlist 的 sub 项只有 name；用 name 合成 id 并去重。
  List<MediaCategory> _normalizeCategories(List<MediaCategory> values) {
    final result = <MediaCategory>[];
    final seen = <String>{};
    for (final entry in values) {
      final id = entry.id.trim().isEmpty ? entry.name.trim() : entry.id.trim();
      final name = entry.name.trim().isEmpty ? entry.id.trim() : entry.name.trim();
      if (id.isEmpty || !seen.add(id)) {
        continue;
      }
      result.add(MediaCategory(id: id, name: name));
    }
    return result;
  }

  String _gateMessage(DiscoverTab tab) =>
      tab == DiscoverTab.guess ? '登录后查看每日推荐' : '登录后查看${tab.label}';

  List<MediaItem> _merge(List<MediaItem> current, List<MediaItem> incoming) {
    final seen = <String>{};
    final merged = <MediaItem>[];
    for (final item in <MediaItem>[...current, ...incoming]) {
      if (seen.add(item.key)) {
        merged.add(item);
      }
    }
    return merged;
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}