import '../../../domain/provider.dart';

const int defaultPlaylistNameLimit = 100;
const int qqPlaylistNameLimit = 20;

int playlistNameLimit(MusicProvider provider) =>
    provider == MusicProvider.qq ? qqPlaylistNameLimit : defaultPlaylistNameLimit;

String normalizePlaylistName(String raw) => raw.trim();

/// 与 Qt playlistForm 一致：空名或超过平台上限均拒绝。
String? validatePlaylistName(String raw, MusicProvider provider) {
  final name = normalizePlaylistName(raw);
  final limit = playlistNameLimit(provider);
  if (name.isEmpty || name.runes.length > limit) {
    return '请输入 1–$limit 字歌单名称';
  }
  return null;
}

/// 塞壬本地收藏夹使用的创建者标识，与 Qt LocalCollections::creatorID 一致。
String localCollectionsCreatorId(MusicProvider provider) => '${provider.wire}-local';
