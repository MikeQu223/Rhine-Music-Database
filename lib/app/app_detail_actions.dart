/// 详情页动作宿主：每个回调都必须落到真实播放/资料库/导航，不允许空实现。
library;

import '../domain/domain.dart';
import '../features/content/content.dart';

/// 由组合根实现，AppContentDetailActions 只做转发。
abstract interface class DetailActionHost {
  Future<void> playDetailItem(MediaItem item, {required bool replaceQueue});

  Future<void> playDetailTrack(Track track, {required List<Track> queue});

  Future<void> setDetailLiked(Track track, {required bool liked});

  Future<void> addDetailToPlaylist(MediaItem item);

  Future<void> enqueueDetail(MediaItem item);

  Future<void> playDetailNext(MediaItem item);

  Future<void> openDetailArtist(Artist artist);

  Future<void> copyDetailLink(MediaItem item);

  Future<void> setDetailSubscribed(MediaItem item, {required bool subscribed});

  Future<void> removeDetailFromPlaylist(MediaItem item);

  Future<void> renameDetailPlaylist(MediaItem item);

  Future<void> deleteDetailPlaylist(MediaItem item);
}

/// 详情页动作的完整实现；任何一项未接线都会在编译期被要求补齐。
class AppContentDetailActions extends ContentDetailActions {
  AppContentDetailActions(this._host);

  final DetailActionHost _host;

  @override
  Future<void> play(MediaItem item, {required bool replaceQueue}) =>
      _host.playDetailItem(item, replaceQueue: replaceQueue);

  @override
  Future<void> playTrack(Track track, {required List<Track> queue}) =>
      _host.playDetailTrack(track, queue: queue);

  @override
  Future<void> setLiked(Track track, {required bool liked}) =>
      _host.setDetailLiked(track, liked: liked);

  @override
  Future<void> addToPlaylist(MediaItem item) => _host.addDetailToPlaylist(item);

  @override
  Future<void> addToQueue(MediaItem item) => _host.enqueueDetail(item);

  @override
  Future<void> playNext(MediaItem item) => _host.playDetailNext(item);

  @override
  Future<void> openArtist(Artist artist) => _host.openDetailArtist(artist);

  @override
  Future<void> copyLink(MediaItem item) => _host.copyDetailLink(item);

  @override
  Future<void> setSubscribed(MediaItem item, {required bool subscribed}) =>
      _host.setDetailSubscribed(item, subscribed: subscribed);

  @override
  Future<void> removeFromPlaylist(MediaItem item) =>
      _host.removeDetailFromPlaylist(item);

  @override
  Future<void> renamePlaylist(MediaItem item) => _host.renameDetailPlaylist(item);

  @override
  Future<void> deletePlaylist(MediaItem item) => _host.deleteDetailPlaylist(item);
}
