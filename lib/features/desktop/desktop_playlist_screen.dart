import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/core/utils/ru_plurals.dart';
import 'package:sona/shared/widgets/multi_select_bar.dart';
import 'package:sona/shared/widgets/sona_artwork.dart';
import 'package:sona/shared/widgets/studio_badges.dart';
import 'package:sona/shared/widgets/track_context_menu.dart';

class DesktopPlaylistScreen extends ConsumerStatefulWidget {
  const DesktopPlaylistScreen({super.key});

  @override
  ConsumerState<DesktopPlaylistScreen> createState() => _DesktopPlaylistScreenState();
}

class _DesktopPlaylistScreenState extends ConsumerState<DesktopPlaylistScreen> {
  final TrackSelectionController _selection = TrackSelectionController();

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  String _totalDuration(List<SonaTrack> tracks) {
    final totalMs = tracks.fold<int>(0, (acc, t) => acc + t.durationMs);
    final totalMin = totalMs ~/ 60000;
    if (totalMin >= 60) {
      final h = totalMin ~/ 60;
      final m = totalMin % 60;
      return '$h ч $m мин';
    }
    return '$totalMin мин';
  }

  Future<void> _renameDialog(BuildContext context, WidgetRef ref, SonaPlaylist pl) async {
    final ctrl = TextEditingController(text: pl.name);
    final nextName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Переименовать плейлист', style: TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Название плейлиста'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: ctx.palette.accent),
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (nextName != null && nextName.trim().isNotEmpty) {
      await ref.read(sonaControllerProvider.notifier).renamePlaylist(pl.id, nextName.trim());
    }
  }

  Future<void> _deleteDialog(BuildContext context, WidgetRef ref, SonaPlaylist pl) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить плейлист?', style: TextStyle(fontSize: 15)),
        content: Text('Плейлист «${pl.name}» будет удалён. Треки останутся в медиатеке.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: ctx.palette.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(sonaControllerProvider.notifier).deletePlaylist(pl.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(sonaControllerProvider);
    final controller = ref.read(sonaControllerProvider.notifier);
    final p = context.palette;
    final pl = state.selectedPlaylist;

    if (pl == null) {
      return Center(
        child: Text('Плейлист не найден', style: TextStyle(fontSize: 13, color: p.textSecondary)),
      );
    }

    final tracks = state.selectedPlaylistTracks;

    return EscapeClearSelection(
      onClear: _selection.clear,
      child: Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          StudioCard(
            padding: const EdgeInsets.all(18),
            child: Row(
              children: [
                Container(
                  width: 84,
                  height: 84,
                  decoration: BoxDecoration(
                    color: p.surfaceHover,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: p.border, width: 1),
                  ),
                  alignment: Alignment.center,
                  child: Icon(Icons.queue_music, size: 36, color: p.accent),
                ),
                const SizedBox(width: 18),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'ПЛЕЙЛИСТ',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: p.textSecondary,
                          letterSpacing: 0.7,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        pl.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.headlineMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${formatTrackCountRu(tracks.length)} • ${_totalDuration(tracks)}',
                        style: TextStyle(fontSize: 12, color: p.textSecondary),
                      ),
                      const SizedBox(height: 12),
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
                            onPressed: tracks.isEmpty ? null : () => controller.downloadPlaylist(pl.id),
                            icon: const Icon(Icons.download_outlined, size: 16),
                            label: const Text('Скачать плейлист'),
                          ),
                          if (tracks.any((t) => t.hasLocalFile && !t.cloudSynced))
                            OutlinedButton.icon(
                              onPressed: () => controller.uploadTracksToCloud(tracks),
                              icon: const Icon(Icons.cloud_upload_outlined, size: 16),
                              label: const Text('Загрузить локальные треки в облако'),
                            ),
                          PopupMenuButton<bool>(
                            tooltip: 'Экспортировать плейлист',
                            enabled: tracks.isNotEmpty,
                            onSelected: (asJson) => controller.exportPlaylist(pl, asJson: asJson),
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: false, child: Text('Экспорт в .m3u8')),
                              PopupMenuItem(value: true, child: Text('Экспорт в .json')),
                            ],
                            child: IgnorePointer(
                              child: OutlinedButton.icon(
                                onPressed: tracks.isEmpty ? null : () {},
                                icon: const Icon(Icons.file_upload_outlined, size: 16),
                                label: const Text('Экспорт'),
                              ),
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _renameDialog(context, ref, pl),
                            icon: const Icon(Icons.edit_outlined, size: 16),
                            label: const Text('Переименовать'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _deleteDialog(context, ref, pl),
                            icon: Icon(Icons.delete_outline, size: 16, color: p.danger),
                            label: Text('Удалить', style: TextStyle(color: p.danger)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          MultiSelectActionBar(
            selection: _selection,
            allTracks: tracks,
            deleteLabel: 'Убрать из плейлиста',
            onDelete: (selected) => controller.removeTracksFromPlaylist(
              pl.id,
              selected.map((t) => t.id).toList(),
            ),
          ),
          ListenableBuilder(
            listenable: _selection,
            builder: (context, _) => Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: p.border, width: 1)),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 32,
                    child: Checkbox(
                      value: tracks.isNotEmpty && tracks.every((t) => _selection.contains(t.id)),
                      onChanged: (_) => _selection.toggleSelectAll(tracks),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                  SizedBox(width: 28, child: Text('#', style: _hdrStyle(p))),
                  Expanded(flex: 4, child: Text('НАЗВАНИЕ', style: _hdrStyle(p))),
                  Expanded(flex: 3, child: Text('АЛЬБОМ', style: _hdrStyle(p))),
                  SizedBox(width: 96, child: Text('ФОРМАТ', style: _hdrStyle(p))),
                  SizedBox(width: 56, child: Text('ВРЕМЯ', textAlign: TextAlign.right, style: _hdrStyle(p))),
                  const SizedBox(width: 92),
                ],
              ),
            ),
          ),
          Expanded(
            child: tracks.isEmpty
                ? Center(
                    child: Text(
                      'Плейлист пуст. Добавьте треки через меню «⋮» в медиатеке или поиске.',
                      style: TextStyle(fontSize: 13, color: p.textSecondary),
                    ),
                  )
                : ListenableBuilder(
                    listenable: _selection,
                    builder: (context, _) => ListView.builder(
                    itemCount: tracks.length,
                    itemExtent: 48,
                    itemBuilder: (ctx, i) {
                      final t = tracks[i];
                      final selected = _selection.contains(t.id);
                      return GestureDetector(
                        onSecondaryTapDown: (d) =>
                            showTrackContextMenu(ctx, ref, d.globalPosition, t, playlistId: pl.id),
                        child: InkWell(
                          onTap: () => _selection.handleDesktopTap(
                            tracks,
                            t,
                            () => controller.playTrack(t, queue: tracks, queueIndex: i),
                          ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: selected ? p.accent.withAlpha(22) : null,
                              border: Border(bottom: BorderSide(color: p.border.withAlpha(110), width: 1)),
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 32,
                                  child: Checkbox(
                                    value: selected,
                                    onChanged: (_) => _selection.toggle(t.id),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ),
                                SizedBox(
                                  width: 28,
                                  child: Text('${i + 1}', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                                ),
                                SonaArtwork(url: t.effectiveArtworkUrl, size: 32, borderRadius: 4),
                                const SizedBox(width: 10),
                                Expanded(
                                  flex: 4,
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Flexible(
                                            child: Text(t.title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                                          ),
                                          if (t.cloudSynced) ...[
                                            const SizedBox(width: 5),
                                            const CloudSyncBadge(size: 13),
                                          ],
                                        ],
                                      ),
                                      Text(t.artist,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(fontSize: 11, color: p.textSecondary)),
                                    ],
                                  ),
                                ),
                                Expanded(
                                  flex: 3,
                                  child: Text(t.album,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 12, color: p.textSecondary)),
                                ),
                                SizedBox(
                                  width: 96,
                                  child: t.isOfflineAvailable
                                      ? const StatusDotBadge(label: 'Оффлайн')
                                      : FormatBadge(label: t.format),
                                ),
                                SizedBox(
                                  width: 56,
                                  child: Text(t.durationLabel,
                                      textAlign: TextAlign.right,
                                      style: TextStyle(fontSize: 12, color: p.textSecondary)),
                                ),
                                SizedBox(
                                  width: 92,
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      IconButton(
                                        tooltip: 'Удалить из плейлиста',
                                        icon: Icon(Icons.close, size: 16, color: p.textSecondary),
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () => controller.removeTrackFromPlaylist(pl.id, t.id),
                                      ),
                                      TrackMoreButton(track: t, playlistId: pl.id),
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
                  ),
          ),
        ],
      ),
    ),
    );
  }

  TextStyle _hdrStyle(SonaPalette p) =>
      TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: p.textSecondary);
}
