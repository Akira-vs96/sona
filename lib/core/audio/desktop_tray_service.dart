import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

/// Desktop system tray & close-to-tray controller for Linux and Windows.
class DesktopTrayService with WindowListener, TrayListener {
  DesktopTrayService({
    required this.engine,
    required this.lifecycle,
  });

  final SonaAudioEngine engine;
  final SonaLifecycleController lifecycle;

  bool minimizeToTrayOnClose = true;
  bool _initialized = false;

  Future<void> init() async {
    if (!Platform.isLinux && !Platform.isWindows) return;
    if (_initialized) return;
    _initialized = true;

    try {
      await windowManager.ensureInitialized();
      const windowOptions = WindowOptions(
        titleBarStyle: TitleBarStyle.hidden,
        windowButtonVisibility: false,
      );
      await windowManager.waitUntilReadyToShow(windowOptions, () async {
        await windowManager.setTitleBarStyle(
          TitleBarStyle.hidden,
          windowButtonVisibility: false,
        );
        await windowManager.show();
        await windowManager.focus();
      });
      await windowManager.setPreventClose(true);
      windowManager.addListener(this);

      final iconPath = _resolveTrayIconPath();
      if (iconPath != null) {
        await trayManager.setIcon(iconPath);
      }
      trayManager.addListener(this);
      await _updateMenu();
      engine.isPlaying.addListener(_updateMenu);
    } catch (e) {
      debugPrint('DesktopTrayService init warning: $e');
    }
  }

  String? _resolveTrayIconPath() {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final ext = Platform.isWindows ? 'sona_icon.ico' : 'sona_tray.png';
    final candidates = [
      p.join(exeDir, 'data', 'flutter_assets', 'assets', 'icons', ext),
      p.join(Directory.current.path, 'assets', 'icons', ext),
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return null;
  }

  Future<void> _updateMenu() async {
    try {
      final menu = Menu(
        items: [
          MenuItem(
            key: 'play_pause',
            label: engine.isPlaying.value ? 'Пауза' : 'Воспроизвести',
          ),
          MenuItem(key: 'next', label: 'Следующий'),
          MenuItem(key: 'prev', label: 'Предыдущий'),
          MenuItem.separator(),
          MenuItem(key: 'show', label: 'Показать окно'),
          MenuItem(key: 'quit', label: 'Выход'),
        ],
      );
      await trayManager.setContextMenu(menu);
    } catch (_) {}
  }

  Future<void> showWindow() async {
    try {
      await windowManager.show();
      await windowManager.focus();
      lifecycle.setWindowVisible(true);
    } catch (_) {}
  }

  Future<void> hideToTray() async {
    try {
      lifecycle.setWindowVisible(false);
      await windowManager.hide();
    } catch (_) {}
  }

  Future<void> quitApp() async {
    try {
      await windowManager.setPreventClose(false);
      await trayManager.destroy();
      await engine.flushPersistence();
      await engine.dispose();
    } finally {
      exit(0);
    }
  }

  @override
  void onWindowClose() {
    if (minimizeToTrayOnClose) {
      unawaited(hideToTray());
    } else {
      unawaited(quitApp());
    }
  }

  @override
  void onWindowMinimize() {
    lifecycle.setWindowVisible(false);
  }

  @override
  void onWindowRestore() {
    lifecycle.setWindowVisible(true);
  }

  @override
  void onTrayIconMouseDown() {
    unawaited(showWindow());
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'play_pause':
        unawaited(engine.togglePlayPause());
        break;
      case 'next':
        unawaited(engine.next());
        break;
      case 'prev':
        unawaited(engine.previous());
        break;
      case 'show':
        unawaited(showWindow());
        break;
      case 'quit':
        unawaited(quitApp());
        break;
    }
  }

  void dispose() {
    if (!_initialized) return;
    engine.isPlaying.removeListener(_updateMenu);
    windowManager.removeListener(this);
    trayManager.removeListener(this);
  }
}
