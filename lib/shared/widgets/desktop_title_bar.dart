import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/shared/widgets/sona_logo.dart';
import 'package:window_manager/window_manager.dart';

class DesktopTitleBar extends ConsumerStatefulWidget {
  const DesktopTitleBar({super.key});

  @override
  ConsumerState<DesktopTitleBar> createState() => _DesktopTitleBarState();
}

class _DesktopTitleBarState extends ConsumerState<DesktopTitleBar> with WindowListener {
  bool _isMaximized = false;

  bool get _isDesktopNative => !kIsWeb && (Platform.isLinux || Platform.isWindows);

  @override
  void initState() {
    super.initState();
    if (_isDesktopNative) {
      try {
        windowManager.addListener(this);
        unawaited(_syncMaximized());
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    if (_isDesktopNative) {
      try {
        windowManager.removeListener(this);
      } catch (_) {}
    }
    super.dispose();
  }

  Future<void> _syncMaximized() async {
    try {
      final maximized = await windowManager.isMaximized();
      if (mounted && maximized != _isMaximized) {
        setState(() => _isMaximized = maximized);
      }
    } catch (_) {}
  }

  @override
  void onWindowMaximize() {
    if (mounted) {
      setState(() => _isMaximized = true);
    }
  }

  @override
  void onWindowUnmaximize() {
    if (mounted) {
      setState(() => _isMaximized = false);
    }
  }

  Future<void> _minimize() async {
    try {
      await windowManager.minimize();
    } catch (_) {}
  }

  Future<void> _toggleMaximize() async {
    try {
      final maximized = await windowManager.isMaximized();
      if (maximized) {
        await windowManager.unmaximize();
      } else {
        await windowManager.maximize();
      }
    } catch (_) {}
  }

  void _closeToTray() {
    final tray = ref.read(sonaServicesProvider).tray;
    if (tray != null) {
      tray.onWindowClose();
      return;
    }
    try {
      unawaited(windowManager.close());
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      height: 34,
      decoration: BoxDecoration(
        color: p.shell,
        border: Border(bottom: BorderSide(color: p.border, width: 1)),
      ),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onDoubleTap: _toggleMaximize,
              child: DragToMoveArea(
                child: Padding(
                  padding: const EdgeInsets.only(left: 12),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SonaLogoMark(size: 14, color: p.textPrimary),
                        const SizedBox(width: 8),
                        Text(
                          'Sona',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: p.textPrimary,
                            letterSpacing: -0.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          _WindowControlButton(
            icon: Icons.remove,
            iconSize: 15,
            tooltip: 'Свернуть',
            onPressed: _minimize,
          ),
          _WindowControlButton(
            icon: _isMaximized ? Icons.filter_none : Icons.crop_square,
            iconSize: 13,
            tooltip: _isMaximized ? 'Восстановить' : 'Развернуть',
            onPressed: _toggleMaximize,
          ),
          _WindowControlButton(
            icon: Icons.close,
            iconSize: 15,
            tooltip: 'Закрыть в трей',
            isClose: true,
            onPressed: _closeToTray,
          ),
        ],
      ),
    );
  }
}

class _WindowControlButton extends StatefulWidget {
  const _WindowControlButton({
    required this.icon,
    required this.iconSize,
    required this.tooltip,
    required this.onPressed,
    this.isClose = false,
  });

  final IconData icon;
  final double iconSize;
  final String tooltip;
  final VoidCallback onPressed;
  final bool isClose;

  @override
  State<_WindowControlButton> createState() => _WindowControlButtonState();
}

class _WindowControlButtonState extends State<_WindowControlButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bgColor = _hovered
        ? (widget.isClose ? p.danger : p.surfaceHover)
        : Colors.transparent;
    final fgColor = _hovered && widget.isClose
        ? Colors.white
        : (_hovered ? p.textPrimary : p.textSecondary);

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 500),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onPressed,
          behavior: HitTestBehavior.opaque,
          child: Container(
            width: 40,
            height: 34,
            color: bgColor,
            alignment: Alignment.center,
            child: Icon(widget.icon, size: widget.iconSize, color: fgColor),
          ),
        ),
      ),
    );
  }
}
