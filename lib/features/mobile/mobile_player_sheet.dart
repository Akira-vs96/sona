import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/core/utils/ru_plurals.dart';
import 'package:sona/shared/widgets/eq_panel.dart';
import 'package:sona/shared/widgets/lyrics_view.dart';
import 'package:sona/shared/widgets/sona_artwork.dart';
import 'package:sona/shared/widgets/studio_badges.dart';
import 'package:sona/shared/widgets/waveform_scrubber.dart';

class MobilePlayerScreen extends ConsumerWidget {
  const MobilePlayerScreen({super.key});

  void _openLyricsOrQueue(BuildContext context, int initialSegment) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MobileLyricsQueueScreen(initialSegment: initialSegment),
      ),
    );
  }

  void _showEqSheet(BuildContext context, SonaAudioEngine audio) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.palette.shell,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(20),
        child: EqualizerPanel(engine: audio, compactFiveBand: true),
      ),
    );
  }

  void _showSleepSheet(BuildContext context, SonaAudioEngine audio) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.palette.shell,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('Таймер сна', style: TextStyle(fontWeight: FontWeight.w600))),
            ListTile(title: const Text('Выключить'), onTap: () { audio.setSleepTimer(null); Navigator.pop(ctx); }),
            ListTile(title: const Text('15 минут'), onTap: () { audio.setSleepTimer(const Duration(minutes: 15)); Navigator.pop(ctx); }),
            ListTile(title: const Text('30 минут'), onTap: () { audio.setSleepTimer(const Duration(minutes: 30)); Navigator.pop(ctx); }),
            ListTile(title: const Text('60 минут'), onTap: () { audio.setSleepTimer(const Duration(minutes: 60)); Navigator.pop(ctx); }),
            ListTile(title: const Text('В конце трека'), onTap: () { audio.setSleepTimer(null, endOfTrack: true); Navigator.pop(ctx); }),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final audio = ref.read(sonaServicesProvider).audio;
    final controller = ref.read(sonaControllerProvider.notifier);
    final p = context.palette;

    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        child: ValueListenableBuilder<SonaTrack?>(
          valueListenable: audio.currentTrack,
          builder: (_, track, _) {
            if (track == null) {
              return Center(child: Text('Нет активного трека', style: TextStyle(color: p.textSecondary)));
            }
            return LayoutBuilder(
              builder: (ctx, c) {
                final artSize = math
                    .min(c.maxWidth - 48, c.maxHeight - 360)
                    .clamp(150.0, 280.0);
                final isShort = c.maxHeight < 620;
                final content = Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                  child: Column(
                    mainAxisSize: isShort ? MainAxisSize.min : MainAxisSize.max,
                    children: [
                  Row(
                    children: [
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.keyboard_arrow_down),
                      ),
                      Expanded(
                        child: Text(
                          track.sourceType == TrackSourceType.local ? 'Локальная медиатека' : 'Онлайн / Кэш',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12, color: p.textSecondary),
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
                  if (isShort) const SizedBox(height: 12) else const Spacer(),
                  SonaArtwork(url: track.effectiveArtworkUrl, size: artSize, borderRadius: 12),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                            Text(track.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: p.textSecondary)),
                          ],
                        ),
                      ),
                      FormatBadge(label: track.formatBadge),
                    ],
                  ),
                  const SizedBox(height: 20),
                  WaveformScrubber(
                    peaks: track.effectiveWaveform,
                    progressListenable: audio.progress,
                    onSeek: audio.seek,
                    height: 48,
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
                          ValueListenableBuilder<bool>(
                            valueListenable: audio.isBuffering,
                            builder: (_, buffering, _) => buffering
                                ? Text('Загрузка…', style: TextStyle(fontSize: 11, color: p.accent))
                                : const SizedBox.shrink(),
                          ),
                          Text(fmt(prog.duration), style: TextStyle(fontSize: 11, color: p.textSecondary)),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      ValueListenableBuilder<bool>(
                        valueListenable: audio.shuffle,
                        builder: (_, sh, _) => IconButton(
                          onPressed: audio.toggleShuffle,
                          icon: Icon(Icons.shuffle, color: sh ? p.accent : p.textSecondary),
                        ),
                      ),
                      IconButton(onPressed: audio.previous, icon: const Icon(Icons.skip_previous, size: 32)),
                      ValueListenableBuilder<bool>(
                        valueListenable: audio.isBuffering,
                        builder: (_, buffering, _) => ValueListenableBuilder<bool>(
                          valueListenable: audio.isPlaying,
                          builder: (_, playing, _) => InkWell(
                            onTap: audio.togglePlayPause,
                            borderRadius: BorderRadius.circular(32),
                            child: Container(
                              width: 62,
                              height: 62,
                              decoration: BoxDecoration(color: p.textPrimary, shape: BoxShape.circle),
                              child: Center(
                                child: buffering
                                    ? SizedBox(
                                        width: 24,
                                        height: 24,
                                        child: CircularProgressIndicator(strokeWidth: 2.5, color: p.bg),
                                      )
                                    : Icon(playing ? Icons.pause : Icons.play_arrow, size: 34, color: p.bg),
                              ),
                            ),
                          ),
                        ),
                      ),
                      IconButton(onPressed: audio.next, icon: const Icon(Icons.skip_next, size: 32)),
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
                  if (isShort) const SizedBox(height: 16) else const Spacer(),
                  // Bottom 4-button action bar: Текст, Эквалайзер, Таймер сна, Очередь
                  Row(
                    children: [
                      Expanded(
                        child: TextButton.icon(
                          style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4)),
                          onPressed: () => _openLyricsOrQueue(context, 0),
                          icon: Icon(Icons.lyrics_outlined, size: 16, color: p.textSecondary),
                          label: Text('Текст', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.textSecondary)),
                        ),
                      ),
                      Expanded(
                        child: TextButton.icon(
                          style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4)),
                          onPressed: () => _showEqSheet(context, audio),
                          icon: Icon(Icons.equalizer, size: 16, color: p.textSecondary),
                          label: Text('EQ', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.textSecondary)),
                        ),
                      ),
                      Expanded(
                        child: TextButton.icon(
                          style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4)),
                          onPressed: () => _showSleepSheet(context, audio),
                          icon: Icon(Icons.bedtime_outlined, size: 16, color: p.textSecondary),
                          label: Text('Сон', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.textSecondary)),
                        ),
                      ),
                      Expanded(
                        child: TextButton.icon(
                          style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4)),
                          onPressed: () => _openLyricsOrQueue(context, 1),
                          icon: Icon(Icons.queue_music, size: 16, color: p.textSecondary),
                          label: Text('Очередь', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.textSecondary)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
                return isShort ? SingleChildScrollView(child: content) : content;
              },
            );
          },
        ),
      ),
    );
  }
}

class MobileLyricsQueueScreen extends ConsumerStatefulWidget {
  const MobileLyricsQueueScreen({super.key, this.initialSegment = 0});

  final int initialSegment;

  @override
  ConsumerState<MobileLyricsQueueScreen> createState() => _MobileLyricsQueueScreenState();
}

class _MobileLyricsQueueScreenState extends ConsumerState<MobileLyricsQueueScreen> {
  late int _segment = widget.initialSegment;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(sonaControllerProvider);
    final audio = ref.read(sonaServicesProvider).audio;
    final p = context.palette;

    return Scaffold(
      backgroundColor: p.bg,
      appBar: AppBar(
        backgroundColor: p.shell,
        elevation: 0,
        title: SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('Текст песни')),
            ButtonSegment(value: 1, label: Text('Очередь')),
          ],
          selected: {_segment},
          onSelectionChanged: (s) => setState(() => _segment = s.first),
        ),
        centerTitle: true,
      ),
      body: Column(
        children: [
          ValueListenableBuilder<SonaTrack?>(
            valueListenable: audio.currentTrack,
            builder: (_, track, _) {
              if (track == null) return const SizedBox.shrink();
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.border))),
                child: Row(
                  children: [
                    SonaArtwork(url: track.effectiveArtworkUrl, size: 40, borderRadius: 6),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500)),
                          Text(track.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: p.textSecondary)),
                        ],
                      ),
                    ),
                    FormatBadge(label: track.format),
                  ],
                ),
              );
            },
          ),
          Expanded(
            child: _segment == 0
                ? SyncedLyricsView(
                    lyrics: state.lyrics,
                    isLoading: state.isLoadingLyrics,
                    progressListenable: audio.progress,
                    onSeek: audio.seek,
                  )
                : Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        child: Row(
                          children: [
                            TextButton.icon(
                              onPressed: audio.clearQueue,
                              icon: const Icon(Icons.clear_all, size: 16),
                              label: const Text('Очистить', style: TextStyle(fontSize: 12)),
                            ),
                            const Spacer(),
                            TextButton.icon(
                              onPressed: () {
                                ref
                                    .read(sonaControllerProvider.notifier)
                                    .saveQueueAsPlaylist(formatQueuePlaylistName(DateTime.now()));
                              },
                              icon: const Icon(Icons.playlist_add_check, size: 16),
                              label: const Text('Сохранить', style: TextStyle(fontSize: 12)),
                            ),
                          ],
                        ),
                      ),
                      Divider(color: p.border, height: 1),
                      Expanded(
                        child: ValueListenableBuilder<SonaTrack?>(
                          valueListenable: audio.currentTrack,
                          builder: (_, curTrack, _) => ValueListenableBuilder<List<SonaTrack>>(
                            valueListenable: audio.queue,
                            builder: (_, q, _) {
                              if (q.isEmpty) {
                                return Center(
                                  child: Text('Очередь пуста',
                                      style: TextStyle(fontSize: 12, color: p.textSecondary)),
                                );
                              }
                              return ReorderableListView.builder(
                                itemCount: q.length,
                                onReorder: audio.reorderQueue,
                                itemBuilder: (ctx, i) {
                                  final t = q[i];
                                  final isCur = curTrack?.id == t.id;
                                  return ListTile(
                                    key: ValueKey('mq_${t.id}_$i'),
                                    onTap: () => audio.playTrack(t, queueIndex: i),
                                    leading: SonaArtwork(url: t.effectiveArtworkUrl, size: 36, borderRadius: 4),
                                    title: Text(
                                      t.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontWeight: isCur ? FontWeight.w600 : FontWeight.w400,
                                        color: isCur ? p.accent : p.textPrimary,
                                      ),
                                    ),
                                    subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                                    trailing: isCur
                                        ? Icon(Icons.equalizer, size: 16, color: p.accent)
                                        : null,
                                  );
                                },
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: p.shell,
              border: Border(top: BorderSide(color: p.border)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(onPressed: audio.previous, icon: const Icon(Icons.skip_previous)),
                const SizedBox(width: 16),
                ValueListenableBuilder<bool>(
                  valueListenable: audio.isPlaying,
                  builder: (_, playing, _) => IconButton.filled(
                    style: IconButton.styleFrom(backgroundColor: p.accent),
                    onPressed: audio.togglePlayPause,
                    icon: Icon(playing ? Icons.pause : Icons.play_arrow, color: Colors.white),
                  ),
                ),
                const SizedBox(width: 16),
                IconButton(onPressed: audio.next, icon: const Icon(Icons.skip_next)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
