import 'dart:io';

import 'package:flutter/services.dart';

/// Runtime permission helper for Android 13+ (`READ_MEDIA_AUDIO`, `POST_NOTIFICATIONS`)
/// with fallback to `READ_EXTERNAL_STORAGE` on Android <= 12.
class AndroidPermissions {
  static const MethodChannel _channel = MethodChannel('dev.sona.player/permissions');

  static Future<bool> requestAudioPermission() async {
    if (!Platform.isAndroid) return true;
    try {
      final granted = await _channel.invokeMethod<bool>('requestAudioPermission');
      return granted ?? true;
    } on MissingPluginException {
      return true;
    } catch (_) {
      return true;
    }
  }

  static Future<bool> requestNotificationPermission() async {
    if (!Platform.isAndroid) return true;
    try {
      final granted = await _channel.invokeMethod<bool>('requestNotificationPermission');
      return granted ?? true;
    } on MissingPluginException {
      return true;
    } catch (_) {
      return true;
    }
  }
}
