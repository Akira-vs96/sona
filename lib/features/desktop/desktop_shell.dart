import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/features/desktop/desktop_album_screen.dart';
import 'package:sona/features/desktop/desktop_favorites_screen.dart';
import 'package:sona/features/desktop/desktop_home_screen.dart';
import 'package:sona/features/desktop/desktop_library_screen.dart';
import 'package:sona/features/desktop/desktop_now_playing_screen.dart';
import 'package:sona/features/desktop/desktop_playlist_screen.dart';
import 'package:sona/features/desktop/desktop_search_screen.dart';
import 'package:sona/features/desktop/desktop_settings_screen.dart';
import 'package:sona/shared/widgets/desktop_title_bar.dart';
import 'package:sona/shared/widgets/eq_panel.dart';
import 'package:sona/shared/widgets/lifecycle_ticker_gate.dart';
import 'package:sona/shared/widgets/playlist_import_dialog.dart';
import 'package:sona/shared/widgets/queue_mode_controls.dart';
import 'package:sona/shared/widgets/sona_artwork.dart';
import 'package:sona/shared/widgets/sona_logo.dart';
import 'package:sona/shared/widgets/sona_toast.dart';
import 'package:sona/shared/widgets/studio_badges.dart';
import 'package:sona/shared/widgets/update_banner.dart';

class DesktopShell extends ConsumerStatefulWidget {
  const DesktopShell({super.key});

  @override
  ConsumerState<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends ConsumerState<DesktopShell> {
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  String _lastSyncedQuery = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _focusSearch() {
    ref.read(sonaControllerProvider.notifier).navigateDesktop(DesktopRoute.search);
    _searchFocus.requestFocus();
  }

  Future<void> _showCreatePlaylistDialog() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Новый плейлист', style: TextStyle(fontSize: 16)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Название плейлиста'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: context.palette.accent),
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Создать'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name != null && name.trim().isNotEmpty) {
      await ref.read(sonaControllerProvider.notifier).createPlaylist(name.trim());
    }
  }

  void _showEqDialog() {
    final audio = ref.read(sonaServicesProvider).audio;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('10-полосный эквалайзер', style: TextStyle(fontSize: 15)),
        content: SizedBox(width: 520, child: EqualizerPanel(engine: audio)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Закрыть')),
        ],
      ),
    );
  }

  bool _isEditingText() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    if (ctx.widget is EditableText) return true;
    return ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final isCtrl = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final isAlt = HardwareKeyboard.instance.isAltPressed;
    final services = ref.read(sonaServicesProvider);
    final controller = ref.read(sonaControllerProvider.notifier);
    final route = ref.read(sonaControllerProvider).desktopRoute;

    if (isCtrl && key == LogicalKeyboardKey.keyK) {
      _focusSearch();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape && route == DesktopRoute.nowPlaying) {
      controller.goBackDesktop();
      return KeyEventResult.handled;
    }
    if (_isEditingText()) return KeyEventResult.ignored;

    if (key == LogicalKeyboardKey.space && !isCtrl && !isAlt) {
      services.audio.togglePlayPause();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (isCtrl) {
        services.audio.next();
      } else {
        final cur = services.audio.progress.value.position;
        services.audio.seek(cur + const Duration(seconds: 5));
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (isCtrl) {
        services.audio.previous();
      } else {
        final cur = services.audio.progress.value.position;
        services.audio.seek(cur - const Duration(seconds: 5));
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp && !isCtrl) {
      services.audio.setVolume(services.audio.volume.value + 0.05);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown && !isCtrl) {
      services.audio.setVolume(services.audio.volume.value - 0.05);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM && !isCtrl && !isAlt) {
      services.audio.toggleMute();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyS && !isCtrl && !isAlt) {
      services.audio.toggleShuffle();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyR && !isCtrl && !isAlt) {
      services.audio.cycleRepeatMode();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final (
      desktopRoute,
      searchQuery,
      favoriteCount,
      playlists,
      selectedPlaylistId,
      displayName,
      isAuthenticated,
      offlineMode,
      canGoBack,
      canGoForward,
    ) = ref.watch(
      sonaControllerProvider.select((s) => (
            s.desktopRoute,
            s.searchQuery,
            s.favoriteTracks.length,
            s.playlists,
            s.selectedPlaylistId,
            s.sync.displayName,
            s.sync.isAuthenticated,
            s.offlineMode,
            s.canGoBack,
            s.canGoForward,
          )),
    );
    final controller = ref.read(sonaControllerProvider.notifier);
    final services = ref.read(sonaServicesProvider);
    final p = context.palette;

    if (searchQuery != _lastSyncedQuery) {
      _lastSyncedQuery = searchQuery;
      if (!_searchFocus.hasFocus && _searchCtrl.text != searchQuery) {
        _searchCtrl.text = searchQuery;
      }
    }

    final body = switch (desktopRoute) {
      DesktopRoute.home => const DesktopHomeScreen(),
      DesktopRoute.search => DesktopSearchScreen(searchController: _searchCtrl),
      DesktopRoute.library => const DesktopLibraryScreen(initialTab: 0),
      DesktopRoute.favorites => const DesktopFavoritesScreen(),
      DesktopRoute.settings => const DesktopSettingsScreen(),
      DesktopRoute.nowPlaying => const DesktopNowPlayingScreen(),
      DesktopRoute.playlist => const DesktopPlaylistScreen(),
      DesktopRoute.album => const DesktopAlbumScreen(),
    };

    return LifecycleTickerGate(
      isActiveListenable: services.lifecycle.isUiActive,
      child: Focus(
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: Scaffold(
            backgroundColor: p.bg,
            body: Column(
              children: [
                if (!kIsWeb && (Platform.isLinux || Platform.isWindows))
                  const DesktopTitleBar(),
                Expanded(
                  child: Stack(
                    children: [
                      desktopRoute == DesktopRoute.nowPlaying
                          ? body
                          : Column(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            // Left Sidebar (220px fixed)
                            Container(
                              width: 220,
                              decoration: BoxDecoration(
                                color: p.shell,
                                border: Border(right: BorderSide(color: p.border, width: 1)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
                                    child: Row(
                                      children: [
                                        Container(
                                          width: 36,
                                          height: 36,
                                          decoration: BoxDecoration(
                                            color: p.surface,
                                            borderRadius: BorderRadius.circular(8),
                                            border: Border.all(color: p.border, width: 1),
                                          ),
                                          alignment: Alignment.center,
                                          child: SonaLogoMark(size: 20, color: p.textPrimary),
                                        ),
                                        const SizedBox(width: 10),
                                        Text(
                                          'Sona',
                                          style: TextStyle(
                                            fontSize: 17,
                                            fontWeight: FontWeight.w600,
                                            color: p.textPrimary,
                                            letterSpacing: -0.3,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  _NavItem(
                                    icon: Icons.home_outlined,
                                    label: 'Главная',
                                    active: desktopRoute == DesktopRoute.home,
                                    onTap: () => controller.navigateDesktop(DesktopRoute.home),
                                  ),
                                  _NavItem(
                                    icon: Icons.search,
                                    label: 'Поиск',
                                    active: desktopRoute == DesktopRoute.search,
                                    onTap: () => controller.navigateDesktop(DesktopRoute.search),
                                  ),
                                  _NavItem(
                                    icon: Icons.library_music_outlined,
                                    label: 'Медиатека',
                                    active: desktopRoute == DesktopRoute.library,
                                    onTap: () => controller.navigateDesktop(DesktopRoute.library),
                                  ),
                                  _NavItem(
                                    icon: desktopRoute == DesktopRoute.favorites
                                        ? Icons.favorite
                                        : Icons.favorite_border,
                                    label: 'Избранное',
                                    active: desktopRoute == DesktopRoute.favorites,
                                    trailingCount: favoriteCount,
                                    onTap: () => controller.navigateDesktop(DesktopRoute.favorites),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                    child: Divider(color: p.border, height: 1),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                                    child: Row(
                                      children: [
                                        Text(
                                          'ПЛЕЙЛИСТЫ',
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w600,
                                            color: p.textSecondary,
                                            letterSpacing: 0.7,
                                          ),
                                        ),
                                        const Spacer(),
                                        InkWell(
                                          onTap: () => showPlaylistImportModal(context, ref),
                                          borderRadius: BorderRadius.circular(4),
                                          child: Tooltip(
                                            message: 'Импорт плейлиста',
                                            child: Icon(Icons.file_download_outlined,
                                                size: 16, color: p.textSecondary),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        InkWell(
                                          onTap: _showCreatePlaylistDialog,
                                          borderRadius: BorderRadius.circular(4),
                                          child: Tooltip(
                                            message: 'Создать плейлист',
                                            child: Icon(Icons.add, size: 16, color: p.textSecondary),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Expanded(
                                    child: ListView.builder(
                                      itemCount: playlists.length,
                                      padding: const EdgeInsets.symmetric(vertical: 4),
                                      itemBuilder: (ctx, i) {
                                        final pl = playlists[i];
                                        final active = desktopRoute == DesktopRoute.playlist &&
                                            selectedPlaylistId == pl.id;
                                        return Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
                                          child: InkWell(
                                            onTap: () => controller.openPlaylist(pl.id),
                                            borderRadius: BorderRadius.circular(6),
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                              decoration: BoxDecoration(
                                                color: active ? p.surfaceHover : Colors.transparent,
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              child: Row(
                                                children: [
                                                  Icon(Icons.queue_music,
                                                      size: 14, color: active ? p.accent : p.textSecondary),
                                                  const SizedBox(width: 8),
                                                  Expanded(
                                                    child: Text(
                                                      pl.name,
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        fontSize: 13,
                                                        fontWeight: active ? FontWeight.w500 : FontWeight.w400,
                                                        color: active ? p.textPrimary : p.textSecondary,
                                                      ),
                                                    ),
                                                  ),
                                                  Text(
                                                    '${pl.trackCount}',
                                                    style: TextStyle(fontSize: 11, color: p.textSecondary),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                  Divider(color: p.border, height: 1),
                                  _NavItem(
                                    icon: Icons.settings_outlined,
                                    label: 'Настройки',
                                    active: desktopRoute == DesktopRoute.settings,
                                    onTap: () => controller.navigateDesktop(DesktopRoute.settings),
                                  ),
                                  InkWell(
                                    onTap: () => controller.navigateDesktop(DesktopRoute.settings),
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(16, 10, 14, 14),
                                      child: Row(
                                        children: [
                                          CircleAvatar(
                                            radius: 13,
                                            backgroundColor: p.surfaceHover,
                                            child: Text(
                                              (displayName?.isNotEmpty == true
                                                      ? displayName![0]
                                                      : 'S')
                                                  .toUpperCase(),
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                                color: p.textPrimary,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 9),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  displayName ?? 'Локальный профиль',
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w500,
                                                    color: p.textPrimary,
                                                  ),
                                                ),
                                                const SizedBox(height: 1),
                                                StatusDotBadge(
                                                  label: isAuthenticated
                                                      ? 'Синхронизировано'
                                                      : 'Оффлайн-профиль',
                                                  isActive: isAuthenticated && !offlineMode,
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            // Main area (Top bar + Route body)
                            Expanded(
                              child: Column(
                                children: [
                                  Container(
                                    height: 54,
                                    padding: const EdgeInsets.symmetric(horizontal: 16),
                                    decoration: BoxDecoration(
                                      color: p.bg,
                                      border: Border(bottom: BorderSide(color: p.border, width: 1)),
                                    ),
                                    child: Row(
                                      children: [
                                        IconButton(
                                          onPressed: canGoBack ? controller.goBackDesktop : null,
                                          icon: const Icon(Icons.chevron_left, size: 20),
                                          visualDensity: VisualDensity.compact,
                                          tooltip: 'Назад',
                                        ),
                                        IconButton(
                                          onPressed: canGoForward ? controller.goForwardDesktop : null,
                                          icon: const Icon(Icons.chevron_right, size: 20),
                                          visualDensity: VisualDensity.compact,
                                          tooltip: 'Вперёд',
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(maxWidth: 440),
                                            child: TextField(
                                              controller: _searchCtrl,
                                              focusNode: _searchFocus,
                                              style: TextStyle(fontSize: 13, color: p.textPrimary),
                                              decoration: InputDecoration(
                                                prefixIcon: Icon(Icons.search, size: 16, color: p.textSecondary),
                                                hintText: 'Поиск треков, альбомов, исполнителей...',
                                                suffixIcon: ValueListenableBuilder<TextEditingValue>(
                                                  valueListenable: _searchCtrl,
                                                  builder: (_, val, _) {
                                                    if (val.text.isNotEmpty) {
                                                      return IconButton(
                                                        tooltip: 'Очистить поиск',
                                                        icon: Icon(Icons.close, size: 15, color: p.textSecondary),
                                                        visualDensity: VisualDensity.compact,
                                                        onPressed: () {
                                                          _searchCtrl.clear();
                                                          _lastSyncedQuery = '';
                                                          controller.clearSearch();
                                                        },
                                                      );
                                                    }
                                                    return Padding(
                                                      padding: const EdgeInsets.only(right: 8),
                                                      child: Center(
                                                        widthFactor: 1,
                                                        child: Container(
                                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                          decoration: BoxDecoration(
                                                            color: p.surfaceHover,
                                                            borderRadius: BorderRadius.circular(4),
                                                            border: Border.all(color: p.border, width: 1),
                                                          ),
                                                          child: Text(
                                                            'Ctrl+K',
                                                            style: TextStyle(fontSize: 10, color: p.textSecondary),
                                                          ),
                                                        ),
                                                      ),
                                                    );
                                                  },
                                                ),
                                              ),
                                              onSubmitted: (q) {
                                                controller.navigateDesktop(DesktopRoute.search);
                                                controller.search(q);
                                              },
                                            ),
                                          ),
                                        ),
                                        const Spacer(),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: p.surface,
                                            borderRadius: BorderRadius.circular(8),
                                            border: Border.all(color: p.border, width: 1),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                'Оффлайн-режим',
                                                style: TextStyle(fontSize: 12, color: p.textPrimary),
                                              ),
                                              const SizedBox(width: 8),
                                              Transform.scale(
                                                scale: 0.78,
                                                child: Switch(
                                                  value: offlineMode,
                                                  onChanged: controller.setOfflineMode,
                                                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const UpdateBanner(margin: EdgeInsets.fromLTRB(20, 12, 20, 0)),
                                  Expanded(
                                    child: AnimatedSwitcher(
                                      duration: const Duration(milliseconds: 160),
                                      switchInCurve: Curves.easeOut,
                                      switchOutCurve: Curves.easeIn,
                                      child: KeyedSubtree(
                                        key: ValueKey(desktopRoute),
                                        child: body,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      // Fixed bottom player bar
                      _DesktopPlayerBar(
                        onOpenNowPlaying: () => controller.openNowPlaying(),
                        onOpenLyrics: () => controller.openNowPlaying(focusLyrics: true),
                        onOpenQueue: () => controller.openNowPlaying(expandQueue: true),
                        onOpenEq: _showEqDialog,
                        onToggleFavorite: (t) => controller.toggleFavorite(t),
                      ),
                    ],
                  ),
                const SonaToastOverlay(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
    this.trailingCount = 0,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final int trailingCount;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: active ? p.surfaceHover : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            children: [
              Icon(icon, size: 17, color: active ? p.accent : p.textSecondary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: active ? FontWeight.w500 : FontWeight.w400,
                    color: active ? p.textPrimary : p.textSecondary,
                  ),
                ),
              ),
              if (trailingCount > 0)
                Text(
                  '$trailingCount',
                  style: TextStyle(fontSize: 11, color: p.textSecondary),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopPlayerBar extends ConsumerWidget {
  const _DesktopPlayerBar({
    required this.onOpenNowPlaying,
    required this.onOpenLyrics,
    required this.onOpenQueue,
    required this.onOpenEq,
    required this.onToggleFavorite,
  });

  final VoidCallback onOpenNowPlaying;
  final VoidCallback onOpenLyrics;
  final VoidCallback onOpenQueue;
  final VoidCallback onOpenEq;
  final ValueChanged<SonaTrack> onToggleFavorite;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final audio = ref.read(sonaServicesProvider).audio;
    final p = context.palette;

    return Container(
      height: 76,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: p.shell,
        border: Border(top: BorderSide(color: p.border, width: 1)),
      ),
      child: LayoutBuilder(
        builder: (ctx, c) {
          final isCompact = c.maxWidth < 1040;
          final leftWidth = isCompact ? 196.0 : 260.0;
          final rightWidth = isCompact ? 290.0 : 368.0;
          return Row(
            children: [
              // Left: Track info
              SizedBox(
                width: leftWidth,
            child: ValueListenableBuilder<SonaTrack?>(
              valueListenable: audio.currentTrack,
              builder: (ctx, track, _) {
                if (track == null) {
                  return Text(
                    'Ничего не играет',
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  );
                }
                return InkWell(
                  onTap: onOpenNowPlaying,
                  borderRadius: BorderRadius.circular(6),
                  child: Row(
                    children: [
                      SonaArtwork(url: track.effectiveArtworkUrl, size: 46, borderRadius: 6),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: p.textPrimary,
                              ),
                            ),
                            Text(
                              track.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11, color: p.textSecondary),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => onToggleFavorite(track),
                        icon: Icon(
                          track.isFavorite ? Icons.favorite : Icons.favorite_border,
                          size: 16,
                          color: track.isFavorite ? p.accent : p.textSecondary,
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          // Center: Transport & thin progress bar
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    ValueListenableBuilder<bool>(
                      valueListenable: audio.shuffle,
                      builder: (_, sh, _) => IconButton(
                        tooltip: sh ? 'Случайная очередь: вкл (S)' : 'Случайная очередь: выкл (S)',
                        onPressed: audio.toggleShuffle,
                        icon: Icon(Icons.shuffle, size: 16, color: sh ? p.accent : p.textSecondary),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Предыдущий трек (Ctrl+←)',
                      onPressed: audio.previous,
                      icon: Icon(Icons.skip_previous, size: 20, color: p.textPrimary),
                      visualDensity: VisualDensity.compact,
                    ),
                    ValueListenableBuilder<bool>(
                      valueListenable: audio.isBuffering,
                      builder: (_, buffering, _) => ValueListenableBuilder<bool>(
                        valueListenable: audio.isPlaying,
                        builder: (_, playing, _) => InkWell(
                          onTap: audio.togglePlayPause,
                          borderRadius: BorderRadius.circular(18),
                          child: Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              color: p.textPrimary,
                              shape: BoxShape.circle,
                            ),
                            child: Center(
                              child: buffering
                                  ? SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: p.bg,
                                      ),
                                    )
                                  : Icon(
                                      playing ? Icons.pause : Icons.play_arrow,
                                      size: 20,
                                      color: p.bg,
                                    ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Следующий трек (Ctrl+→)',
                      onPressed: audio.next,
                      icon: Icon(Icons.skip_next, size: 20, color: p.textPrimary),
                      visualDensity: VisualDensity.compact,
                    ),
                    ValueListenableBuilder<SonaRepeatMode>(
                      valueListenable: audio.repeatMode,
                      builder: (_, rep, _) => IconButton(
                        tooltip: '${repeatModeTooltip(rep)} (R)',
                        onPressed: audio.cycleRepeatMode,
                        icon: Icon(
                          rep == SonaRepeatMode.one ? Icons.repeat_one : Icons.repeat,
                          size: 16,
                          color: rep != SonaRepeatMode.off ? p.accent : p.textSecondary,
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ],
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: ValueListenableBuilder<PlaybackProgress>(
                    valueListenable: audio.progress,
                    builder: (_, prog, _) {
                      String fmt(Duration d) =>
                          '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
                      return Row(
                        children: [
                          SizedBox(
                            width: 34,
                            child: Text(
                              fmt(prog.position),
                              textAlign: TextAlign.right,
                              style: TextStyle(fontSize: 10, color: p.textSecondary),
                            ),
                          ),
                          Expanded(
                            child: Slider(
                              min: 0,
                              max: 1,
                              value: prog.ratio,
                              onChanged: (r) {
                                final ms = (prog.duration.inMilliseconds * r).round();
                                audio.seek(Duration(milliseconds: ms));
                              },
                            ),
                          ),
                          SizedBox(
                            width: 34,
                            child: Text(
                              fmt(prog.duration),
                              style: TextStyle(fontSize: 10, color: p.textSecondary),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          // Right: Format badge, Lyrics, EQ, Queue, Sleep Timer, Output device, Volume
          SizedBox(
            width: rightWidth,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (!isCompact) ...[
                  ValueListenableBuilder<SonaTrack?>(
                    valueListenable: audio.currentTrack,
                    builder: (_, track, _) => track != null
                        ? FormatBadge(label: track.formatBadge)
                        : const SizedBox.shrink(),
                  ),
                  const SizedBox(width: 4),
                ],
                IconButton(
                  onPressed: onOpenLyrics,
                  icon: Icon(Icons.lyrics_outlined, size: 17, color: p.textSecondary),
                  tooltip: 'Текст песни',
                  visualDensity: VisualDensity.compact,
                ),
                IconButton(
                  onPressed: onOpenEq,
                  icon: Icon(Icons.equalizer, size: 17, color: p.textSecondary),
                  tooltip: 'Эквалайзер',
                  visualDensity: VisualDensity.compact,
                ),
                IconButton(
                  onPressed: onOpenQueue,
                  icon: Icon(Icons.queue_music, size: 17, color: p.textSecondary),
                  tooltip: 'Очередь',
                  visualDensity: VisualDensity.compact,
                ),
                ValueListenableBuilder(
                  valueListenable: audio.sleepTimer,
                  builder: (_, timer, _) => PopupMenuButton<String>(
                    tooltip: timer.isActive ? 'Таймер сна: ${timer.label}' : 'Таймер сна',
                    icon: Icon(
                      Icons.bedtime_outlined,
                      size: 17,
                      color: timer.isActive ? p.accent : p.textSecondary,
                    ),
                    onSelected: (v) {
                      switch (v) {
                        case 'off':
                          audio.setSleepTimer(null);
                        case '15':
                          audio.setSleepTimer(const Duration(minutes: 15));
                        case '30':
                          audio.setSleepTimer(const Duration(minutes: 30));
                        case '60':
                          audio.setSleepTimer(const Duration(minutes: 60));
                        case 'eot':
                          audio.setSleepTimer(null, endOfTrack: true);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'off', child: Text('Выключить')),
                      PopupMenuItem(value: '15', child: Text('15 минут')),
                      PopupMenuItem(value: '30', child: Text('30 минут')),
                      PopupMenuItem(value: '60', child: Text('60 минут')),
                      PopupMenuItem(value: 'eot', child: Text('В конце трека')),
                    ],
                  ),
                ),
                ValueListenableBuilder<List<String>>(
                  valueListenable: audio.audioDevices,
                  builder: (_, devices, _) => PopupMenuButton<String>(
                    tooltip: 'Выбор аудиовывода',
                    icon: Icon(Icons.speaker_outlined, size: 17, color: p.textSecondary),
                    onSelected: audio.setAudioDevice,
                    itemBuilder: (_) => devices
                        .map((d) => PopupMenuItem<String>(value: d, child: Text(d)))
                        .toList(),
                  ),
                ),
                SizedBox(
                  width: isCompact ? 54 : 76,
                  child: ValueListenableBuilder<double>(
                    valueListenable: audio.volume,
                    builder: (_, vol, _) => Slider(
                      min: 0,
                      max: 1,
                      value: vol,
                      onChanged: audio.setVolume,
                    ),
                  ),
                ),
              ],
            ),
          ),
            ],
          );
        },
      ),
    );
  }
}
