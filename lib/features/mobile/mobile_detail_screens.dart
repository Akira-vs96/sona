part of 'mobile_screens.dart';

class MobilePlaylistDetailScreen extends ConsumerStatefulWidget {
  const MobilePlaylistDetailScreen({super.key, required this.playlistId});

  final String playlistId;

  @override
  ConsumerState<MobilePlaylistDetailScreen> createState() => _MobilePlaylistDetailScreenState();
}

class _MobilePlaylistDetailScreenState extends ConsumerState<MobilePlaylistDetailScreen> {
  final TrackSelectionController _selection = TrackSelectionController();

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  String get playlistId => widget.playlistId;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(sonaControllerProvider);
    final controller = ref.read(sonaControllerProvider.notifier);
    final p = context.palette;
    final pl = state.playlists.where((x) => x.id == playlistId).firstOrNull;
    final tracks = state.selectedPlaylistId == playlistId ? state.selectedPlaylistTracks : const <SonaTrack>[];

    return Scaffold(
      backgroundColor: p.bg,
      appBar: AppBar(
        backgroundColor: p.shell,
        elevation: 0,
        title: Text(pl?.name ?? 'Плейлист', style: const TextStyle(fontSize: 16)),
        actions: [
          if (pl != null) ...[
            if (tracks.any((t) => t.hasLocalFile && !t.cloudSynced))
              IconButton(
                tooltip: 'Загрузить локальные треки в облако',
                icon: Icon(Icons.cloud_upload_outlined, size: 20, color: p.accent),
                onPressed: () => controller.uploadTracksToCloud(tracks),
              ),
            IconButton(
              tooltip: 'Скачать плейлист',
              icon: const Icon(Icons.download_outlined, size: 20),
              onPressed: tracks.isEmpty ? null : () => controller.downloadPlaylist(pl.id),
            ),
            PopupMenuButton<bool>(
              tooltip: 'Экспортировать плейлист',
              enabled: tracks.isNotEmpty,
              icon: const Icon(Icons.file_upload_outlined, size: 20),
              onSelected: (asJson) => controller.exportPlaylist(pl, asJson: asJson),
              itemBuilder: (_) => const [
                PopupMenuItem(value: false, child: Text('Экспорт в .m3u8')),
                PopupMenuItem(value: true, child: Text('Экспорт в .json')),
              ],
            ),
            IconButton(
              tooltip: 'Переименовать',
              icon: const Icon(Icons.edit_outlined, size: 20),
              onPressed: () async {
                final ctrl = TextEditingController(text: pl.name);
                final next = await showDialog<String>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('Переименовать', style: TextStyle(fontSize: 15)),
                    content: TextField(controller: ctrl, autofocus: true),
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
                if (next != null && next.trim().isNotEmpty) {
                  await controller.renamePlaylist(pl.id, next.trim());
                }
              },
            ),
            IconButton(
              tooltip: 'Удалить плейлист',
              icon: Icon(Icons.delete_outline, size: 20, color: p.danger),
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('Удалить плейлист?', style: TextStyle(fontSize: 15)),
                    content: Text('«${pl.name}» будет удалён.'),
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
                if (ok == true) {
                  await controller.deletePlaylist(pl.id);
                  if (context.mounted) Navigator.pop(context);
                }
              },
            ),
          ],
        ],
      ),
      body: tracks.isEmpty
          ? Center(
              child: Text('Плейлист пуст', style: TextStyle(fontSize: 13, color: p.textSecondary)),
            )
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    children: [
                      FilledButton.icon(
                        style: FilledButton.styleFrom(backgroundColor: p.accent),
                        onPressed: () => controller.playTrack(tracks.first, queue: tracks),
                        icon: const Icon(Icons.play_arrow, size: 17),
                        label: const Text('Играть'),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        formatTrackCountRu(tracks.length),
                        style: TextStyle(fontSize: 12, color: p.textSecondary),
                      ),
                    ],
                  ),
                ),
                MultiSelectActionBar(
                  selection: _selection,
                  allTracks: tracks,
                  compact: true,
                  deleteLabel: 'Убрать из плейлиста',
                  onDelete: (selected) => controller.removeTracksFromPlaylist(
                    playlistId,
                    selected.map((t) => t.id).toList(),
                  ),
                ),
                ListenableBuilder(
                  listenable: _selection,
                  builder: (context, _) => Column(
                    children: tracks.map((t) {
                      final selected = _selection.contains(t.id);
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        selected: selected,
                        onTap: () => _selection.isActive
                            ? _selection.toggle(t.id)
                            : controller.playTrack(t, queue: tracks),
                        onLongPress: () => _selection.enterSelection(t.id),
                        leading: _selection.isActive
                            ? Checkbox(
                                value: selected,
                                onChanged: (_) => _selection.toggle(t.id),
                                visualDensity: VisualDensity.compact,
                              )
                            : SonaArtwork(url: t.effectiveArtworkUrl, size: 42, borderRadius: 6),
                        title: Row(
                          children: [
                            Flexible(child: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
                            if (t.cloudSynced) ...[
                              const SizedBox(width: 4),
                              const CloudSyncBadge(size: 13),
                            ],
                          ],
                        ),
                        subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: TrackMoreButton(track: t, playlistId: playlistId),
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
    );
  }
}

class MobileAlbumDetailScreen extends ConsumerWidget {
  const MobileAlbumDetailScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(sonaControllerProvider);
    final controller = ref.read(sonaControllerProvider.notifier);
    final p = context.palette;
    final album = state.selectedAlbum;
    final tracks = state.selectedAlbumTracks;

    return Scaffold(
      backgroundColor: p.bg,
      appBar: AppBar(
        backgroundColor: p.shell,
        elevation: 0,
        title: Text(
          album?.title ?? 'Альбом',
          style: const TextStyle(fontSize: 16),
        ),
        actions: [
          if (album != null && tracks.isNotEmpty)
            IconButton(
              tooltip: album.isPlaylistCollection ? 'Скачать плейлист' : 'Скачать альбом',
              icon: const Icon(Icons.download_outlined, size: 20),
              onPressed: () => controller.downloadAlbum(SonaAlbum(
                id: album.id,
                title: album.title,
                artist: album.artist,
                artworkUrl: album.artworkUrl,
                tracks: tracks,
              )),
            ),
        ],
      ),
      body: state.isLoadingAlbum
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : tracks.isEmpty
              ? Center(child: Text('Треки альбома не найдены', style: TextStyle(fontSize: 13, color: p.textSecondary)))
              : ListView(
                  padding: const EdgeInsets.all(14),
                  children: [
                    if (album != null)
                      Row(
                        children: [
                          SonaArtwork(url: album.artworkUrl, size: 88, borderRadius: 8),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(album.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                                Text('${album.artist} • ${formatTrackCountRu(tracks.length)}',
                                    style: TextStyle(fontSize: 12, color: p.textSecondary)),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    FilledButton.icon(
                                      style: FilledButton.styleFrom(backgroundColor: p.accent),
                                      onPressed: () => controller.playTrack(tracks.first, queue: tracks),
                                      icon: const Icon(Icons.play_arrow, size: 17),
                                      label: const Text('Играть'),
                                    ),
                                    OutlinedButton.icon(
                                      onPressed: () {
                                        final audio = ref.read(sonaServicesProvider).audio;
                                        audio.addToEnd(tracks);
                                        controller.showToast('Добавлено в очередь (${tracks.length})');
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
                    const SizedBox(height: 14),
                    ...tracks.map((t) => ListTile(
                          contentPadding: EdgeInsets.zero,
                          onTap: () => controller.playTrack(t, queue: tracks),
                          leading: SonaArtwork(url: t.artworkUrl, size: 40, borderRadius: 6),
                          title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                          trailing: TrackMoreButton(track: t),
                        )),
                  ],
                ),
    );
  }
}

