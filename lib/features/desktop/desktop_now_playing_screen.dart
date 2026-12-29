import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/core/utils/ru_plurals.dart';
import 'package:sona/shared/widgets/lyrics_view.dart';
import 'package:sona/shared/widgets/sona_artwork.dart';
import 'package:sona/shared/widgets/studio_badges.dart';
import 'package:sona/shared/widgets/waveform_scrubber.dart';

class DesktopNowPlayingScreen extends ConsumerStatefulWidget {
  const DesktopNowPlayingScreen({super.key});

  @override
  ConsumerState<DesktopNowPlayingScreen> createState() => _DesktopNowPlayingScreenState();
}

class _DesktopNowPlayingScreenState extends ConsumerState<DesktopNowPlayingScreen> {
  @override
  Widget build(BuildContext context) {
    final lyrics = ref.watch(sonaControllerProvider.select((s) => s.lyrics));
    final isLoadingLyrics = ref.watch(sonaControllerProvider.select((s) => s.isLoadingLyrics));
    final queueExpanded = ref.watch(sonaControllerProvider.select((s) => s.nowPlayingQueueExpanded));
    final controller = ref.read(sonaControllerProvider.notifier);
    final audio = ref.read(sonaServicesProvider).audio;
    final p = context.palette;

    return Column(
      children: [
        // Top bar: bordered Back pill | centered title | green dot audio path pill
        Container(
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          decoration: BoxDecoration(
            color: p.shell,
            border: Border(bottom: BorderSide(color: p.border, width: 1)),
          ),
          child: Row(
            children: [
              InkWell(
                onTap: controller.goBackDesktop,
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: p.border, width: 1),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.arrow_back, size: 15, color: p.textPrimary),
                      const SizedBox(width: 6),
                      Text('Назад в библиотеку', style: TextStyle(fontSize: 12, color: p.textPrimary)),
                    ],
                  ),
                ),
              ),
              const Spacer(),
              Text('Сейчас играет', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.textPrimary)),
              const Spacer(),
              Flexible(
                child: ValueListenableBuilder<SonaTrack?>(
                  valueListenable: audio.currentTrack,
                  builder: (_, _, _) => Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: p.border, width: 1),
                    ),
                    child: StatusDotBadge(label: audio.audioPathIndicator, isActive: true),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ValueListenableBuilder(
                valueListenable: audio.sleepTimer,
                builder: (_, timer, _) => PopupMenuButton<String>(
                  tooltip: timer.isActive ? 'Таймер сна: ${timer.label}' : 'Таймер сна',
                  icon: Icon(
                    Icons.bedtime_outlined,
                    size: 18,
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
              IconButton(
                onPressed: () => controller.setNowPlayingQueueExpanded(!queueExpanded),
                icon: Icon(Icons.queue_music, size: 18, color: queueExpanded ? p.accent : p.textSecondary),
                tooltip: 'Показать / скрыть очередь',
              ),
            ],
          ),
        ),
        // 3-column studio layout
        Expanded(
          child: Row(
            children: [
              // Left column: Artwork, waveform scrubber, transport & volume
              SizedBox(
                width: 390,
                child: LayoutBuilder(
                  builder: (ctx, c) {
                    final artSize = (c.maxHeight - 320).clamp(140.0, 280.0);
                    return SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: (c.maxHeight - 48).clamp(0.0, double.infinity)),
                        child: ValueListenableBuilder<SonaTrack?>(
                          valueListenable: audio.currentTrack,
                          builder: (_, track, _) {
                            if (track == null) {
                              return Center(
                                child: Text('Выберите трек для воспроизведения', style: TextStyle(color: p.textSecondary)),
                              );
                            }
                            return Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                SonaArtwork(url: track.effectiveArtworkUrl, size: artSize, borderRadius: 10),
                                const SizedBox(height: 18),
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      track.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600, color: p.textPrimary),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      track.artist,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 13, color: p.textSecondary),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                onPressed: () => controller.toggleFavorite(track),
                                icon: Icon(
                                  track.isFavorite ? Icons.favorite : Icons.favorite_border,
                                  color: track.isFavorite ? p.accent : p.textSecondary,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Row(
                              children: [
                                FormatBadge(label: track.formatBadge),
                                const SizedBox(width: 10),
                                if (track.isOfflineAvailable) const StatusDotBadge(label: 'Скачано'),
                              ],
                            ),
                          ),
                          const SizedBox(height: 18),
                          WaveformScrubber(
                            peaks: track.effectiveWaveform,
                            progressListenable: audio.progress,
                            onSeek: audio.seek,
                            height: 54,
                          ),
                          const SizedBox(height: 6),
                          ValueListenableBuilder<PlaybackProgress>(
                            valueListenable: audio.progress,
                            builder: (_, prog, _) {
                              String fmt(Duration d) =>
                                  '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
                              return Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(fmt(prog.position), style: TextStyle(fontSize: 11, color: p.textSecondary)),
                                  Text(fmt(prog.duration), style: TextStyle(fontSize: 11, color: p.textSecondary)),
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 16),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              ValueListenableBuilder<bool>(
                                valueListenable: audio.shuffle,
                                builder: (_, sh, _) => IconButton(
                                  onPressed: audio.toggleShuffle,
                                  icon: Icon(Icons.shuffle, color: sh ? p.accent : p.textSecondary),
                                ),
                              ),
                              IconButton(
                                onPressed: audio.previous,
                                icon: Icon(Icons.skip_previous, size: 28, color: p.textPrimary),
                              ),
                              const SizedBox(width: 8),
                              ValueListenableBuilder<bool>(
                                valueListenable: audio.isPlaying,
                                builder: (_, playing, _) => InkWell(
                                  onTap: audio.togglePlayPause,
                                  borderRadius: BorderRadius.circular(26),
                                  child: Container(
                                    width: 52,
                                    height: 52,
                                    decoration: BoxDecoration(color: p.textPrimary, shape: BoxShape.circle),
                                    child: Icon(
                                      playing ? Icons.pause : Icons.play_arrow,
                                      size: 30,
                                      color: p.bg,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              IconButton(
                                onPressed: audio.next,
                                icon: Icon(Icons.skip_next, size: 28, color: p.textPrimary),
                              ),
                              ValueListenableBuilder<SonaRepeatMode>(
                                valueListenable: audio.repeatMode,
                                builder: (_, rep, _) => IconButton(
                                  onPressed: audio.cycleRepeatMode,
                                  icon: Icon(
                                    rep == SonaRepeatMode.one ? Icons.repeat_one : Icons.repeat,
                                    color: rep != SonaRepeatMode.off ? p.accent : p.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Icon(Icons.volume_down, size: 16, color: p.textSecondary),
                              Expanded(
                                child: ValueListenableBuilder<double>(
                                  valueListenable: audio.volume,
                                  builder: (_, v, _) => Slider(min: 0, max: 1, value: v, onChanged: audio.setVolume),
                                ),
                              ),
                              Icon(Icons.volume_up, size: 16, color: p.textSecondary),
                            ],
                          ),
                        ],
                      );
                    },
                  ),
                ),
                );
                },
                ),
              ),
              VerticalDivider(color: p.border, width: 1),
              // Center column: Synced LRC Lyrics
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 18, 24, 4),
                      child: Text('Текст песни', style: Theme.of(context).textTheme.titleMedium),
                    ),
                    Expanded(
                      child: SyncedLyricsView(
                        lyrics: lyrics,
                        isLoading: isLoadingLyrics,
                        progressListenable: audio.progress,
                        onSeek: audio.seek,
                      ),
                    ),
                  ],
                ),
              ),
              // Right column: Collapsible drag-and-drop queue
              if (queueExpanded) ...[
                VerticalDivider(color: p.border, width: 1),
                SizedBox(
                  width: 300,
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text('Очередь', style: Theme.of(context).textTheme.titleMedium),
                            ),
                            TextButton(
                              onPressed: audio.clearQueue,
                              child: const Text('Очистить', style: TextStyle(fontSize: 12)),
                            ),
                            IconButton(
                              onPressed: () => controller.saveQueueAsPlaylist(formatQueuePlaylistName(DateTime.now())),
                              icon: Icon(Icons.playlist_add_check, size: 18, color: p.textSecondary),
                              tooltip: 'Сохранить как плейлист',
                              visualDensity: VisualDensity.compact,
                            ),
                          ],
                        ),
                      ),
                      Divider(color: p.border, height: 1),
                      Expanded(
                        child: ValueListenableBuilder<List<SonaTrack>>(
                          valueListenable: audio.queue,
                          builder: (_, q, _) {
                            if (q.isEmpty) {
                              return Center(
                                child: Text('Очередь пуста', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                              );
                            }
                            return ReorderableListView.builder(
                              itemCount: q.length,
                              onReorder: audio.reorderQueue,
                              itemBuilder: (ctx, i) {
                                final t = q[i];
                                final isCur = audio.currentTrack.value?.id == t.id;
                                return ListTile(
                                  key: ValueKey('${t.id}_$i'),
                                  dense: true,
                                  onTap: () => audio.playTrack(t, queueIndex: i),
                                  leading: SonaArtwork(url: t.effectiveArtworkUrl, size: 34, borderRadius: 4),
                                  title: Text(
                                    t.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: isCur ? FontWeight.w600 : FontWeight.w400,
                                      color: isCur ? p.accent : p.textPrimary,
                                    ),
                                  ),
                                  subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.textSecondary)),
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
