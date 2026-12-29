import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/core/utils/ru_plurals.dart';
import 'package:sona/shared/widgets/sona_artwork.dart';
import 'package:sona/shared/widgets/studio_badges.dart';
import 'package:sona/shared/widgets/track_context_menu.dart';

class DesktopAlbumScreen extends ConsumerWidget {
  const DesktopAlbumScreen({super.key});

  String _totalDuration(List<SonaTrack> tracks) {
    final totalMin = tracks.fold<int>(0, (acc, t) => acc + t.durationMs) ~/ 60000;
    if (totalMin >= 60) {
      return '${totalMin ~/ 60} ч ${totalMin % 60} мин';
    }
    return '$totalMin мин';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(sonaControllerProvider);
    final controller = ref.read(sonaControllerProvider.notifier);
    final audio = ref.read(sonaServicesProvider).audio;
    final p = context.palette;
    final album = state.selectedAlbum;

    if (album == null) {
      return Center(
        child: Text('Альбом не выбран', style: TextStyle(fontSize: 13, color: p.textSecondary)),
      );
    }

    final tracks = state.selectedAlbumTracks;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: controller.goBackDesktop,
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.arrow_back, size: 15, color: p.textSecondary),
                  const SizedBox(width: 6),
                  Text('Назад', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          StudioCard(
            padding: const EdgeInsets.all(18),
            child: Row(
              children: [
                SonaArtwork(url: album.artworkUrl, size: 120, borderRadius: 8),
                const SizedBox(width: 20),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        album.isPlaylistCollection ? 'ПЛЕЙЛИСТ' : 'АЛЬБОМ',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: p.textSecondary,
                          letterSpacing: 0.7,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        album.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.headlineMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [
                          album.artist,
                          if (album.year != null) '${album.year}',
                          formatTrackCountRu(tracks.length),
                          if (tracks.isNotEmpty) _totalDuration(tracks),
                        ].join(' • '),
                        style: TextStyle(fontSize: 12, color: p.textSecondary),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            style: FilledButton.styleFrom(backgroundColor: p.accent),
                            onPressed: tracks.isEmpty
                                ? null
                                : () => controller.playTrack(tracks.first, queue: tracks),
                            icon: const Icon(Icons.play_arrow, size: 17),
                            label: const Text('Играть'),
                          ),
                          OutlinedButton.icon(
                            onPressed: tracks.isEmpty
                                ? null
                                : () => controller.downloadAlbum(
                                      SonaAlbum(
                                        id: album.id,
                                        title: album.title,
                                        artist: album.artist,
                                        artworkUrl: album.artworkUrl,
                                        tracks: tracks,
                                      ),
                                    ),
                            icon: const Icon(Icons.download_outlined, size: 16),
                            label: Text(album.isPlaylistCollection ? 'Скачать плейлист' : 'Скачать альбом'),
                          ),
                          OutlinedButton.icon(
                            onPressed: tracks.isEmpty
                                ? null
                                : () {
                                    for (final t in tracks) {
                                      audio.addToQueue(t);
                                    }
                                    controller.showToast('Альбом добавлен в очередь (${tracks.length})');
                                  },
                            icon: const Icon(Icons.queue_music, size: 16),
                            label: const Text('В очередь'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (state.isLoadingAlbum)
            const Expanded(
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (tracks.isEmpty)
            Expanded(
              child: Center(
                child: Text(
                  'Треки альбома не найдены',
                  style: TextStyle(fontSize: 13, color: p.textSecondary),
                ),
              ),
            )
          else
            Expanded(
              child: ListView.builder(
                itemCount: tracks.length,
                itemExtent: 46,
                itemBuilder: (ctx, i) {
                  final t = tracks[i];
                  return GestureDetector(
                    onSecondaryTapDown: (d) => showTrackContextMenu(ctx, ref, d.globalPosition, t),
                    child: InkWell(
                      onTap: () => controller.playTrack(t, queue: tracks),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          border: Border(bottom: BorderSide(color: p.border.withAlpha(110), width: 1)),
                        ),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 30,
                              child: Text('${i + 1}', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                            ),
                            Expanded(
                              child: Text(
                                t.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                              ),
                            ),
                            SizedBox(
                              width: 90,
                              child: t.isOfflineAvailable
                                  ? const StatusDotBadge(label: 'Оффлайн')
                                  : FormatBadge(label: t.format),
                            ),
                            SizedBox(
                              width: 52,
                              child: Text(
                                t.durationLabel,
                                textAlign: TextAlign.right,
                                style: TextStyle(fontSize: 12, color: p.textSecondary),
                              ),
                            ),
                            TrackMoreButton(track: t),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
