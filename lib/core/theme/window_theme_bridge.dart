import 'dart:io';

import 'package:flutter/services.dart';
import 'package:sona/core/models/sona_models.dart';

/// Synchronizes native desktop window frame theme (Linux GTK / Windows DWM)
/// with the active Sona theme mode.
class WindowThemeBridge {
  static const MethodChannel _channel = MethodChannel('dev.sona.player/window_theme');

  static Future<void> applyThemeMode(SonaThemeMode mode) async {
    if (!Platform.isLinux && !Platform.isWindows) return;
    try {
      await _channel.invokeMethod<void>('setThemeMode', mode.name);
    } on MissingPluginException {
      // Ignored in headless / unit test environments
    } catch (_) {}
  }
}
