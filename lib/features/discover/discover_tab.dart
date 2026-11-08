import 'package:rhine_music_database/domain/domain.dart';

/// 发现页 tab；wire 与 Qt / Bridge 的 tab 名保持一致。
///
/// 能力差异（是否需要登录、是否只对网易云开放、筛选维度）都收敛在这里，
/// 页面与控制器不再散落判断字符串。
enum DiscoverTab {
  playlists('playlists', '推荐歌单'),
  daily('daily', '每日推荐'),
  guess('guess', '猜你喜欢'),
  charts('charts', '排行榜'),
  albums('albums', '新专辑'),
  categories('categories', '分类歌单'),
  artists('artists', '收藏歌手'),
  newSongs('new-songs', '新歌速递'),
  history('history', '历史');

  const DiscoverTab(this.wire, this.label);

  final String wire;
  final String label;

  /// 每日推荐与猜你喜欢需要账号；未登录时只提示，不发请求。
  bool get requiresLogin =>
      this == DiscoverTab.daily ||
      this == DiscoverTab.guess ||
      this == DiscoverTab.artists;

  /// 收藏歌手只对网易云开放（Qt 端同样只允许 netease 账号）。
  bool get neteaseOnly => this == DiscoverTab.artists;

  /// 最近播放读取本地播放历史，不走网络。
  bool get local => this == DiscoverTab.history;

  /// 新歌速递按地区筛选，地区列表来自响应体的 areas。
  bool get usesArea => this == DiscoverTab.newSongs;

  /// 分类歌单按分类筛选，分类列表来自 categories 接口。
  bool get usesCategory => this == DiscoverTab.categories;

  /// tab 栏默认顺序；与 Qt 一致：QQ 的“猜你喜欢/新歌速递”插在每日推荐之后。
  static const List<DiscoverTab> bar = <DiscoverTab>[
    playlists,
    daily,
    guess,
    newSongs,
    charts,
    albums,
    categories,
    artists,
    history,
  ];

  static DiscoverTab? tryParse(Object? value) {
    if (value is DiscoverTab) {
      return value;
    }
    if (value is! String) {
      return null;
    }
    for (final tab in DiscoverTab.values) {
      if (tab.wire == value) {
        return tab;
      }
    }
    return null;
  }

  /// 当前来源可见的 tab：由路由接缝的能力决定，能力外的 tab 不渲染。
  static List<DiscoverTab> visible(Iterable<DiscoverTab> supported) {
    final allowed = supported.toSet();
    return List<DiscoverTab>.unmodifiable(
      bar.where(allowed.contains),
    );
  }

  /// 本地音乐与塞壬官网没有发现流；塞壬走内容模块的本地收藏。
  static bool providerHasDiscover(MusicProvider provider) =>
      provider == MusicProvider.netease ||
      provider == MusicProvider.qq ||
      provider == MusicProvider.kugou;
}
