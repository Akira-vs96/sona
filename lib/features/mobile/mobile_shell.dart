import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/features/mobile/mobile_player_sheet.dart';
import 'package:sona/features/mobile/mobile_screens.dart';
import 'package:sona/shared/widgets/lifecycle_ticker_gate.dart';
import 'package:sona/shared/widgets/sona_artwork.dart';
import 'package:sona/shared/widgets/sona_toast.dart';

class MobileShell extends ConsumerWidget {
  const MobileShell({super.key});

  void _openPlayer(BuildContext context) {
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        pageBuilder: (_, _, _) => const MobilePlayerScreen(),
        transitionsBuilder: (_, anim, _, child) => SlideTransition(
          position: Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero).animate(
            CurvedAnimation(parent: anim, curve: Curves.easeOutCubic),
          ),
          child: child,
        ),
        transitionDuration: const Duration(milliseconds: 200),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mobileTab = ref.watch(sonaControllerProvider.select((s) => s.mobileTab));
    final controller = ref.read(sonaControllerProvider.notifier);
    final services = ref.read(sonaServicesProvider);
    final p = context.palette;

    final body = switch (mobileTab) {
      MobileTab.home => const MobileHomeScreen(),
      MobileTab.search => const MobileSearchScreen(),
      MobileTab.library => const MobileLibraryScreen(),
      MobileTab.settings => const MobileSettingsScreen(),
    };

    return LifecycleTickerGate(
      isActiveListenable: services.lifecycle.isUiActive,
      child: Scaffold(
        backgroundColor: p.bg,
        body: SafeArea(
          child: Stack(
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 160),
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeIn,
                child: KeyedSubtree(
                  key: ValueKey(mobileTab),
                  child: body,
                ),
              ),
              const SonaToastOverlay(isMobile: true),
            ],
          ),
        ),
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Compact swipeable MiniPlayer directly above bottom navigation
            ValueListenableBuilder<SonaTrack?>(
              valueListenable: services.audio.currentTrack,
              builder: (ctx, track, _) {
                if (track == null) return const SizedBox.shrink();
                return GestureDetector(
                  onTap: () => _openPlayer(context),
                  onVerticalDragEnd: (d) {
                    if ((d.primaryVelocity ?? 0) < -180) _openPlayer(context);
                  },
                  onHorizontalDragEnd: (d) {
                    final v = d.primaryVelocity ?? 0;
                    if (v < -250) {
                      services.audio.next();
                    } else if (v > 250) {
                      services.audio.previous();
                    }
                  },
                  child: RepaintBoundary(
                    child: Container(
                      decoration: BoxDecoration(
                        color: p.shell,
                        border: Border(top: BorderSide(color: p.border, width: 1)),
                      ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ValueListenableBuilder<bool>(
                          valueListenable: services.audio.isBuffering,
                          builder: (_, buffering, _) {
                            if (buffering) {
                              return LinearProgressIndicator(
                                value: null,
                                minHeight: 2,
                                backgroundColor: p.border,
                                color: p.accent,
                              );
                            }
                            return ValueListenableBuilder<PlaybackProgress>(
                              valueListenable: services.audio.progress,
                              builder: (_, prog, _) => LinearProgressIndicator(
                                value: prog.ratio,
                                minHeight: 2,
                                backgroundColor: p.border,
                                color: p.accent,
                              ),
                            );
                          },
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          child: Row(
                            children: [
                              SonaArtwork(url: track.effectiveArtworkUrl, size: 40, borderRadius: 6),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                                    ValueListenableBuilder<bool>(
                                      valueListenable: services.audio.isBuffering,
                                      builder: (_, buffering, _) => Text(
                                        buffering ? 'Загрузка…' : track.artist,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: buffering ? p.accent : p.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              ValueListenableBuilder<bool>(
                                valueListenable: services.audio.isBuffering,
                                builder: (_, buffering, _) => ValueListenableBuilder<bool>(
                                  valueListenable: services.audio.isPlaying,
                                  builder: (_, playing, _) => IconButton(
                                    onPressed: services.audio.togglePlayPause,
                                    icon: buffering
                                        ? SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: p.accent,
                                            ),
                                          )
                                        : AnimatedSwitcher(
                                            duration: const Duration(milliseconds: 150),
                                            child: Icon(
                                              playing ? Icons.pause : Icons.play_arrow,
                                              key: ValueKey(playing),
                                              color: p.textPrimary,
                                            ),
                                          ),
                                  ),
                                ),
                              ),
                              IconButton(
                                onPressed: services.audio.next,
                                icon: Icon(Icons.skip_next, color: p.textPrimary),
                              ),
                              IconButton(
                                onPressed: () => controller.toggleFavorite(track),
                                icon: AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 150),
                                  child: Icon(
                                    track.isFavorite ? Icons.favorite : Icons.favorite_border,
                                    key: ValueKey(track.isFavorite),
                                    size: 19,
                                    color: track.isFavorite ? p.accent : p.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    ),
                  ),
                );
              },
            ),
            // 4-tab bottom navigation
            Container(
              decoration: BoxDecoration(
                color: p.shell,
                border: Border(top: BorderSide(color: p.border, width: 1)),
              ),
              child: NavigationBarTheme(
                data: NavigationBarThemeData(
                  indicatorColor: Colors.transparent,
                  iconTheme: WidgetStateProperty.resolveWith((states) {
                    final sel = states.contains(WidgetState.selected);
                    return IconThemeData(color: sel ? p.accent : p.textSecondary, size: 22);
                  }),
                  labelTextStyle: WidgetStateProperty.resolveWith((states) {
                    final sel = states.contains(WidgetState.selected);
                    return TextStyle(
                      fontSize: 11,
                      fontWeight: sel ? FontWeight.w600 : FontWeight.w400,
                      color: sel ? p.accent : p.textSecondary,
                    );
                  }),
                ),
                child: NavigationBar(
                  height: 60,
                  backgroundColor: p.shell,
                  selectedIndex: mobileTab.index,
                  onDestinationSelected: (i) => controller.setMobileTab(MobileTab.values[i]),
                  destinations: const [
                    NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Главная'),
                    NavigationDestination(icon: Icon(Icons.search), label: 'Поиск'),
                    NavigationDestination(icon: Icon(Icons.library_music_outlined), selectedIcon: Icon(Icons.library_music), label: 'Медиатека'),
                    NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Настройки'),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
