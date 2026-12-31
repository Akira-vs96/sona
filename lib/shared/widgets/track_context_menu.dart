import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/core/utils/ru_plurals.dart';
import 'package:sona/features/mobile/mobile_screens.dart';

enum _TrackMenuAction {
  playNext,
  addToQueue,
  addToPlaylist,
  downloadOrRemoveCache,
  uploadToCloud,
  deleteFromCloud,
  goToAlbum,
  removeFromPlaylist,
  removeFromHistory,
  deleteFromLibrary,
}

Future<void> showAddToPlaylistDialog(
  BuildContext context,
  WidgetRef ref,
  List<SonaTrack> tracks,
) async {
  if (tracks.isEmpty) return;
  final controller = ref.read(sonaControllerProvider.notifier);
  final newCtrl = TextEditingController();

  await showDialog<void>(
    context: context,
    builder: (ctx) => Consumer(
      builder: (ctx, ref, _) {
        final playlists = ref.watch(sonaControllerProvider.select((s) => s.playlists));
        final p = ctx.palette;
        return AlertDialog(
          title: Text(
            tracks.length == 1
                ? 'Добавить в плейлист'
                : 'Добавить треки (${tracks.length}) в плейлист',
            style: const TextStyle(fontSize: 15),
          ),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: newCtrl,
                        decoration: const InputDecoration(hintText: 'Новый плейлист...'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: p.accent),
                      onPressed: () async {
                        final name = newCtrl.text.trim();
                        if (name.isEmpty) return;
                        await controller.createPlaylist(name, tracks: tracks);
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                      child: const Text('Создать'),
                    ),
                  ],
                ),
                if (playlists.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Divider(color: p.border, height: 1),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 240),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: playlists.length,
                      itemBuilder: (_, i) {
                        final pl = playlists[i];
                        return ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                          leading: Icon(Icons.queue_music, size: 18, color: p.accent),
                          title: Text(pl.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(formatTrackCountRu(pl.trackCount),
                              style: TextStyle(fontSize: 11, color: p.textSecondary)),
                          onTap: () async {
                            await controller.addTracksToPlaylist(pl.id, tracks);
                            if (ctx.mounted) Navigator.pop(ctx);
                          },
                        );
                      },
                    ),
                  ),
                ] else ...[
                  const SizedBox(height: 14),
                  Text('Плейлистов пока нет — создайте первый выше.',
                      style: TextStyle(fontSize: 12, color: p.textSecondary)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Закрыть')),
          ],
        );
      },
    ),
  );
  newCtrl.dispose();
}

Future<void> showDeleteTrackDialog(
  BuildContext context,
  WidgetRef ref,
  SonaTrack track,
) async {
  final controller = ref.read(sonaControllerProvider.notifier);
  final isLocal = track.hasLocalFile || track.sourceType == TrackSourceType.local;
  final hasCache = track.isOfflineAvailable && !track.hasLocalFile;
  var deleteFromCloud = false;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final p = ctx.palette;
        return AlertDialog(
          title: const Text('Удалить из медиатеки?', style: TextStyle(fontSize: 16)),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${track.title} — ${track.artist}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: p.textPrimary),
                ),
                if (isLocal) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Локальный файл на диске не будет удалён — уберётся только запись из медиатеки Sona.',
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                ],
                if (hasCache) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Скачанный файл в кэше будет удалён с устройства.',
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                ],
                if (track.cloudSynced) ...[
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: deleteFromCloud,
                    activeColor: p.danger,
                    onChanged: (v) => setState(() => deleteFromCloud = v ?? false),
                    title: const Text('Удалить и из облака R2', style: TextStyle(fontSize: 13)),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: p.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Удалить'),
            ),
          ],
        );
      },
    ),
  );

  if (confirmed == true) {
    await controller.deleteTrackFromLibrary(track, deleteFromCloud: deleteFromCloud);
  }
}

Future<void> showClearHistoryDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final controller = ref.read(sonaControllerProvider.notifier);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final p = ctx.palette;
      return AlertDialog(
        title: const Text('Очистить историю?', style: TextStyle(fontSize: 16)),
        content: Text(
          'Все записи из «Продолжить прослушивание» будут удалены и синхронизированы на остальных устройствах.',
          style: TextStyle(fontSize: 13, color: p.textSecondary),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: p.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Очистить'),
          ),
        ],
      );
    },
  );
  if (confirmed == true) {
    await controller.clearPlayHistory();
  }
}

List<PopupMenuEntry<_TrackMenuAction>> _buildTrackMenuItems(
  BuildContext context,
  SonaTrack track, {
  String? playlistId,
  bool isHistoryItem = false,
  bool showDeleteFromLibrary = true,
}) {
  final p = context.palette;
  final canCacheLocally = !track.hasLocalFile && (track.sourceType == TrackSourceType.online || track.cloudSynced);
  return [
    const PopupMenuItem(
      value: _TrackMenuAction.playNext,
      child: Row(
        children: [
          Icon(Icons.playlist_play_rounded, size: 18),
          SizedBox(width: 10),
          Text('Играть следующим'),
        ],
      ),
    ),
    const PopupMenuItem(
      value: _TrackMenuAction.addToQueue,
      child: Row(
        children: [
          Icon(Icons.queue_music, size: 17),
          SizedBox(width: 10),
          Text('В конец очереди'),
        ],
      ),
    ),
    const PopupMenuItem(
      value: _TrackMenuAction.addToPlaylist,
      child: Row(
        children: [
          Icon(Icons.playlist_add, size: 17),
          SizedBox(width: 10),
          Text('Добавить в плейлист…'),
        ],
      ),
    ),
    if (canCacheLocally)
      PopupMenuItem(
        value: _TrackMenuAction.downloadOrRemoveCache,
        child: Row(
          children: [
            Icon(
              track.isOfflineAvailable ? Icons.delete_outline : Icons.download_outlined,
              size: 17,
              color: track.isOfflineAvailable ? p.danger : null,
            ),
            const SizedBox(width: 10),
            Text(
              track.isOfflineAvailable
                  ? 'Удалить из кэша'
                  : (track.cloudSynced ? 'Скачать на устройство' : 'Скачать'),
            ),
          ],
        ),
      ),
    if (track.hasLocalFile && !track.cloudSynced)
      const PopupMenuItem(
        value: _TrackMenuAction.uploadToCloud,
        child: Row(
          children: [
            Icon(Icons.cloud_upload_outlined, size: 17),
            SizedBox(width: 10),
            Text('Загрузить в облако'),
          ],
        ),
      ),
    if (track.cloudSynced)
      PopupMenuItem(
        value: _TrackMenuAction.deleteFromCloud,
        child: Row(
          children: [
            Icon(Icons.cloud_off_outlined, size: 17, color: p.danger),
            const SizedBox(width: 10),
            Text('Удалить из облака', style: TextStyle(color: p.danger)),
          ],
        ),
      ),
    const PopupMenuItem(
      value: _TrackMenuAction.goToAlbum,
      child: Row(
        children: [
          Icon(Icons.album_outlined, size: 17),
          SizedBox(width: 10),
          Text('Перейти к альбому'),
        ],
      ),
    ),
    if (playlistId != null)
      PopupMenuItem(
        value: _TrackMenuAction.removeFromPlaylist,
        child: Row(
          children: [
            Icon(Icons.playlist_remove, size: 17, color: p.danger),
            const SizedBox(width: 10),
            Text('Удалить из плейлиста', style: TextStyle(color: p.danger)),
          ],
        ),
      ),
    if (isHistoryItem)
      PopupMenuItem(
        value: _TrackMenuAction.removeFromHistory,
        child: Row(
          children: [
            Icon(Icons.history_toggle_off, size: 17, color: p.textSecondary),
            const SizedBox(width: 10),
            const Text('Убрать из истории'),
          ],
        ),
      ),
    if (showDeleteFromLibrary)
      PopupMenuItem(
        value: _TrackMenuAction.deleteFromLibrary,
        child: Row(
          children: [
            Icon(Icons.delete_forever_outlined, size: 17, color: p.danger),
            const SizedBox(width: 10),
            Text('Удалить из медиатеки', style: TextStyle(color: p.danger)),
          ],
        ),
      ),
  ];
}

Future<void> _handleTrackMenuAction(
  BuildContext context,
  WidgetRef ref,
  SonaTrack track,
  _TrackMenuAction action, {
  String? playlistId,
  VoidCallback? onGoToAlbum,
}) async {
  final controller = ref.read(sonaControllerProvider.notifier);
  final audio = ref.read(sonaServicesProvider).audio;

  switch (action) {
    case _TrackMenuAction.playNext:
      audio.addNext([track]);
      controller.showToast('Сыграет следующим: ${track.title}');
      break;
    case _TrackMenuAction.addToQueue:
      audio.addToEnd([track]);
      controller.showToast('Добавлено в очередь: ${track.title}');
      break;
    case _TrackMenuAction.addToPlaylist:
      await showAddToPlaylistDialog(context, ref, [track]);
      break;
    case _TrackMenuAction.downloadOrRemoveCache:
      if (track.isOfflineAvailable) {
        await controller.removeTrackFromCache(track);
      } else {
        await controller.downloadTrack(track);
      }
      break;
    case _TrackMenuAction.uploadToCloud:
      await controller.uploadTrackToCloud(track);
      break;
    case _TrackMenuAction.deleteFromCloud:
      await controller.deleteTrackFromCloud(track);
      break;
    case _TrackMenuAction.goToAlbum:
      if (onGoToAlbum != null) {
        onGoToAlbum();
      } else if (MediaQuery.of(context).size.width < 900) {
        await controller.openAlbumForTrack(track, navigateDesktopRoute: false);
        if (context.mounted) {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const MobileAlbumDetailScreen()),
          );
        }
      } else {
        await controller.openAlbumForTrack(track);
      }
      break;
    case _TrackMenuAction.removeFromPlaylist:
      if (playlistId != null) {
        await controller.removeTrackFromPlaylist(playlistId, track.id);
      }
      break;
    case _TrackMenuAction.removeFromHistory:
      await controller.removeFromHistory(track.id);
      break;
    case _TrackMenuAction.deleteFromLibrary:
      await showDeleteTrackDialog(context, ref, track);
      break;
  }
}

/// Reusable `⋮` context menu button for every track row (Desktop & Mobile).
class TrackMoreButton extends ConsumerWidget {
  const TrackMoreButton({
    super.key,
    required this.track,
    this.playlistId,
    this.onGoToAlbum,
    this.iconSize = 16,
    this.isHistoryItem = false,
    this.showDeleteFromLibrary = true,
  });

  final SonaTrack track;
  final String? playlistId;
  final VoidCallback? onGoToAlbum;
  final double iconSize;
  final bool isHistoryItem;
  final bool showDeleteFromLibrary;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.palette;
    return PopupMenuButton<_TrackMenuAction>(
      tooltip: 'Действия с треком',
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 220),
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        minimumSize: const Size(32, 32),
        padding: EdgeInsets.zero,
      ),
      icon: Icon(Icons.more_vert, size: iconSize, color: p.textSecondary),
      onSelected: (action) => _handleTrackMenuAction(
        context,
        ref,
        track,
        action,
        playlistId: playlistId,
        onGoToAlbum: onGoToAlbum,
      ),
      itemBuilder: (ctx) => _buildTrackMenuItems(
        ctx,
        track,
        playlistId: playlistId,
        isHistoryItem: isHistoryItem,
        showDeleteFromLibrary: showDeleteFromLibrary,
      ),
    );
  }
}

/// Right-click context menu helper for desktop track rows.
Future<void> showTrackContextMenu(
  BuildContext context,
  WidgetRef ref,
  Offset globalPosition,
  SonaTrack track, {
  String? playlistId,
  VoidCallback? onGoToAlbum,
  bool isHistoryItem = false,
  bool showDeleteFromLibrary = true,
}) async {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (overlay == null) return;
  final action = await showMenu<_TrackMenuAction>(
    context: context,
    position: RelativeRect.fromRect(
      globalPosition & const Size(1, 1),
      Offset.zero & overlay.size,
    ),
    items: _buildTrackMenuItems(
      context,
      track,
      playlistId: playlistId,
      isHistoryItem: isHistoryItem,
      showDeleteFromLibrary: showDeleteFromLibrary,
    ),
  );
  if (action != null && context.mounted) {
    await _handleTrackMenuAction(
      context,
      ref,
      track,
      action,
      playlistId: playlistId,
      onGoToAlbum: onGoToAlbum,
    );
  }
}
