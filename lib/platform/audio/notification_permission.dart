import 'package:flutter/services.dart';

const MethodChannel _notificationPermissionChannel = MethodChannel(
  'rhine.music.database/notification_permission',
);

/// Seam for requesting Android 13+ POST_NOTIFICATIONS.
///
/// `audio_service` 0.18.19 does not request this permission itself (verified in
/// its Android sources). The app owns the Activity-side request; this adapter
/// only asks through a MethodChannel and treats every failure as "not granted".
abstract interface class NotificationPermissionRequester {
  /// Returns the current grant state; never throws.
  Future<bool> requestNotificationPermission();
}

/// Requests the permission from the host Activity.
///
/// The host must register this channel in `MainActivity.configureFlutterEngine`
/// (see `final-audio.md` for the exact hook). A missing handler only means the
/// media notification stays hidden on Android 13+; playback is unaffected.
class MethodChannelNotificationPermissionRequester
    implements NotificationPermissionRequester {
  const MethodChannelNotificationPermissionRequester({
    MethodChannel channel = _notificationPermissionChannel,
  }) : _channel = channel;

  final MethodChannel _channel;

  @override
  Future<bool> requestNotificationPermission() async {
    try {
      final granted = await _channel.invokeMethod<bool>(
        'requestNotificationPermission',
      );
      return granted ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}

/// Requester for hosts that do not wire the permission channel yet.
class NoopNotificationPermissionRequester
    implements NotificationPermissionRequester {
  const NoopNotificationPermissionRequester();

  @override
  Future<bool> requestNotificationPermission() async => false;
}
