import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/theme/sona_theme.dart';

/// Synchronizes native desktop window frame theme (Linux GTK / Windows DWM)
/// and mobile system status/navigation bar icon brightness (Android / iOS)
/// with the active Sona theme mode.
class WindowThemeBridge {
  static const MethodChannel _channel = MethodChannel('dev.sona.player/window_theme');

  static SystemUiOverlayStyle overlayStyleForBrightness(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final palette = isDark ? SonaPalette.dark : SonaPalette.light;
    return SystemUiOverlayStyle(
      statusBarColor: const Color(0x00000000),
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: palette.shell,
      systemNavigationBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      systemNavigationBarDividerColor: palette.border,
      systemNavigationBarContrastEnforced: false,
    );
  }

  static Brightness resolveBrightness(SonaThemeMode mode) {
    return switch (mode) {
      SonaThemeMode.dark => Brightness.dark,
      SonaThemeMode.light => Brightness.light,
      SonaThemeMode.system => PlatformDispatcher.instance.platformBrightness,
    };
  }

  static Future<void> applyThemeMode(SonaThemeMode mode) async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        SystemChrome.setSystemUIOverlayStyle(
          overlayStyleForBrightness(resolveBrightness(mode)),
        );
      } catch (_) {}
      return;
    }
    if (!Platform.isLinux && !Platform.isWindows) return;
    try {
      await _channel.invokeMethod<void>('setThemeMode', mode.name);
    } on MissingPluginException {
      // Ignored in headless / unit test environments
    } catch (_) {}
  }
}
