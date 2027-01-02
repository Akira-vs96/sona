part of 'mobile_screens.dart';

class MobileLibraryScreen extends ConsumerStatefulWidget {
  const MobileLibraryScreen({super.key});

  @override
  ConsumerState<MobileLibraryScreen> createState() => _MobileLibraryScreenState();
}

class _MobileLibraryScreenState extends ConsumerState<MobileLibraryScreen> {
  int _tab = 0;
  final TrackSelectionController _selection = TrackSelectionController();
  static const _tabs = ['Все треки', 'Избранное', 'Плейлисты', 'Оффлайн', 'Папки', 'Загрузки'];

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(sonaControllerProvider);
    final controller = ref.read(sonaControllerProvider.notifier);
    final services = ref.read(sonaServicesProvider);
    final p = context.palette;

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: List.generate(_tabs.length, (i) {
                final selected = _tab == i;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(_tabs[i], style: const TextStyle(fontSize: 12)),
                    selected: selected,
                    onSelected: (_) => setState(() {
                      _selection.clear();
                      _tab = i;
                    }),
                  ),
                );
              }),
            ),
          ),
          const SizedBox(height: 12),
          StudioCard(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Оффлайн-кэш: ${state.cacheUsedGb.toStringAsFixed(2)} / ${state.cacheLimitGb.toStringAsFixed(1)} ГБ',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: state.cacheLimitGb <= 0
                      ? 0.0
                      : (state.cacheUsedGb / state.cacheLimitGb).clamp(0.0, 1.0),
                  backgroundColor: p.border,
                  color: p.accent,
                  minHeight: 3,
                ),
                if (state.sync.isAuthenticated) ...[
                  const SizedBox(height: 10),
                  CloudQuotaBar(
                    quota: state.cloudQuota,
                    onRefresh: controller.refreshCloudQuota,
                    maxWidth: double.infinity,
                  ),
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => showReclaimCloudDialog(context, ref),
                      icon: const Icon(Icons.cleaning_services_outlined, size: 15),
                      label: const Text('Освободить облако', style: TextStyle(fontSize: 12)),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (_tab == 0 || _tab == 1 || _tab == 3)
            MultiSelectActionBar(
              selection: _selection,
              allTracks: switch (_tab) {
                1 => state.favoriteTracks,
                3 => state.downloadedTracks,
                _ => state.tracks,
              },
              compact: true,
              deleteLabel: _tab == 1 ? 'Убрать из избранного' : 'Удалить из медиатеки',
              confirmDeleteTitle: _tab == 1 ? 'Убрать?' : 'Удалить треки?',
              confirmDeleteBody: _tab == 1 ? null : 'Выбранные треки ({n} шт.) будут скрыты из медиатеки.',
              onDelete: (selected) => _tab == 1
                  ? controller.removeTracksFromFavorites(selected.map((t) => t.id).toList())
                  : controller.deleteTracksFromLibrary(selected.map((t) => t.id).toList()),
            ),
          Expanded(
            child: switch (_tab) {
              0 => state.tracks.isEmpty
                  ? Center(
                      child: Text('Медиатека пуста', style: TextStyle(fontSize: 13, color: p.textSecondary)),
                    )
                  : ListenableBuilder(
                      listenable: _selection,
                      builder: (context, _) => ListView.builder(
                        itemCount: state.tracks.length,
                        itemBuilder: (_, i) {
                          final t = state.tracks[i];
                          final selected = _selection.contains(t.id);
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            selected: selected,
                            onTap: () => _selection.isActive
                                ? _selection.toggle(t.id)
                                : controller.playTrack(t, queue: state.tracks, queueIndex: i),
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
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                FormatBadge(label: t.format),
                                TrackMoreButton(track: t),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
              1 => Column(
                  children: [
                    if (state.favoriteTracks.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            FilledButton.icon(
                              style: FilledButton.styleFrom(backgroundColor: p.accent),
                              onPressed: () => controller.playTrack(
                                state.favoriteTracks.first,
                                queue: state.favoriteTracks,
                              ),
                              icon: const Icon(Icons.play_arrow, size: 17),
                              label: const Text('Играть'),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton.icon(
                              onPressed: () => controller.downloadTracks(state.favoriteTracks),
                              icon: const Icon(Icons.download_outlined, size: 16),
                              label: const Text('Скачать всё'),
                            ),
                          ],
                        ),
                      ),
                    Expanded(
                      child: state.favoriteTracks.isEmpty
                          ? Center(
                              child: Text('В избранном пока пусто',
                                  style: TextStyle(fontSize: 13, color: p.textSecondary)),
                            )
                          : ListenableBuilder(
                              listenable: _selection,
                              builder: (context, _) => ListView.builder(
                                itemCount: state.favoriteTracks.length,
                                itemBuilder: (_, i) {
                                  final t = state.favoriteTracks[i];
                                  final selected = _selection.contains(t.id);
                                  return ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    selected: selected,
                                    onTap: () => _selection.isActive
                                        ? _selection.toggle(t.id)
                                        : controller.playTrack(t, queue: state.favoriteTracks, queueIndex: i),
                                    onLongPress: () => _selection.enterSelection(t.id),
                                    leading: _selection.isActive
                                        ? Checkbox(
                                            value: selected,
                                            onChanged: (_) => _selection.toggle(t.id),
                                            visualDensity: VisualDensity.compact,
                                          )
                                        : SonaArtwork(url: t.effectiveArtworkUrl, size: 42, borderRadius: 6),
                                    title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                                    subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          icon: Icon(Icons.favorite, size: 18, color: p.accent),
                                          onPressed: () => controller.toggleFavorite(t),
                                        ),
                                        TrackMoreButton(track: t),
                                      ],
                                    ),
                                  );
                                },
                              ),
                            ),
                    ),
                  ],
                ),
              2 => Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () => showPlaylistImportModal(context, ref),
                          icon: const Icon(Icons.file_download_outlined, size: 16),
                          label: const Text('Импорт'),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: () async {
                            final ctrl = TextEditingController();
                            final name = await showDialog<String>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: const Text('Новый плейлист', style: TextStyle(fontSize: 15)),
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
                                    child: const Text('Создать'),
                                  ),
                                ],
                              ),
                            );
                            ctrl.dispose();
                            if (name != null && name.trim().isNotEmpty) {
                              await controller.createPlaylist(name.trim());
                            }
                          },
                          icon: const Icon(Icons.add, size: 16),
                          label: const Text('Новый'),
                        ),
                      ],
                    ),
                    Expanded(
                      child: state.playlists.isEmpty
                          ? Center(
                              child: Text('Плейлистов пока нет',
                                  style: TextStyle(fontSize: 13, color: p.textSecondary)),
                            )
                          : ListView.builder(
                              itemCount: state.playlists.length,
                              itemBuilder: (_, i) {
                                final pl = state.playlists[i];
                                return ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.queue_music, color: p.accent),
                                  title: Text(pl.name),
                                  subtitle: Text(formatTrackCountRu(pl.trackCount)),
                                  trailing: const Icon(Icons.chevron_right, size: 18),
                                  onTap: () {
                                    controller.openPlaylist(pl.id, navigateDesktopRoute: false);
                                    Navigator.of(context).push(
                                      MaterialPageRoute<void>(
                                        builder: (_) => MobilePlaylistDetailScreen(playlistId: pl.id),
                                      ),
                                    );
                                  },
                                );
                              },
                            ),
                    ),
                  ],
                ),
              4 => Column(
                  children: [
                    Align(
                      alignment: Alignment.centerRight,
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          final ok = await AndroidPermissions.requestAudioPermission();
                          if (!ok) {
                            controller.showToast('Нет разрешения на доступ к аудиофайлам', isError: true);
                            return;
                          }
                          if (!Platform.isAndroid) {
                            final dir = await FilePicker.platform.getDirectoryPath();
                            if (dir != null) await controller.addLocalFolder(dir);
                            return;
                          }
                          final discovered = await AndroidMediaStore.listAudioFolders();
                          if (!context.mounted) return;
                          if (discovered.isEmpty) {
                            final dir = await FilePicker.platform.getDirectoryPath();
                            if (dir != null) await controller.addLocalFolder(dir);
                            return;
                          }
                          final existing = state.localFolders.map((f) => f.path).toSet();
                          final selected = <String>{
                            for (final f in discovered)
                              if (existing.contains(f.path)) f.path,
                          };
                          final result = await showModalBottomSheet<List<String>?>(
                            context: context,
                            isScrollControlled: true,
                            builder: (sheetCtx) {
                              return StatefulBuilder(
                                builder: (ctx, setSheetState) => SafeArea(
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxHeight: MediaQuery.of(ctx).size.height * 0.72,
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          const Text(
                                            'Папки с музыкой на устройстве',
                                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            'Выберите папки через MediaStore (включая SD-карту и Telegram)',
                                            style: TextStyle(fontSize: 12, color: p.textSecondary),
                                          ),
                                          const SizedBox(height: 10),
                                          Flexible(
                                            child: ListView.builder(
                                              shrinkWrap: true,
                                              itemCount: discovered.length,
                                              itemBuilder: (_, idx) {
                                                final folder = discovered[idx];
                                                final checked = selected.contains(folder.path);
                                                return CheckboxListTile(
                                                  value: checked,
                                                  dense: true,
                                                  contentPadding: EdgeInsets.zero,
                                                  controlAffinity: ListTileControlAffinity.leading,
                                                  title: Row(
                                                    children: [
                                                      Icon(
                                                        folder.isExternal
                                                            ? Icons.sd_storage_outlined
                                                            : Icons.folder_outlined,
                                                        size: 17,
                                                        color: folder.isExternal ? p.accent : p.textSecondary,
                                                      ),
                                                      const SizedBox(width: 6),
                                                      Expanded(
                                                        child: Text(
                                                          folder.name,
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                        ),
                                                      ),
                                                      const SizedBox(width: 6),
                                                      FormatBadge(label: formatTrackCountRu(folder.trackCount)),
                                                    ],
                                                  ),
                                                  subtitle: Text(
                                                    folder.path,
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: TextStyle(fontSize: 10, color: p.textSecondary),
                                                  ),
                                                  onChanged: (v) {
                                                    setSheetState(() {
                                                      if (v == true) {
                                                        selected.add(folder.path);
                                                      } else {
                                                        selected.remove(folder.path);
                                                      }
                                                    });
                                                  },
                                                );
                                              },
                                            ),
                                          ),
                                          const SizedBox(height: 10),
                                          Row(
                                            children: [
                                              TextButton.icon(
                                                onPressed: () => Navigator.of(sheetCtx).pop(const <String>[]),
                                                icon: const Icon(Icons.folder_open, size: 16),
                                                label: const Text('Выбрать вручную'),
                                              ),
                                              const Spacer(),
                                              FilledButton(
                                                style: FilledButton.styleFrom(backgroundColor: p.accent),
                                                onPressed: selected.isEmpty
                                                    ? null
                                                    : () => Navigator.of(sheetCtx).pop(selected.toList()),
                                                child: Text('Добавить (${selected.length})'),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          );
                          if (result == null) return;
                          if (result.isEmpty) {
                            final dir = await FilePicker.platform.getDirectoryPath();
                            if (dir != null) await controller.addLocalFolder(dir);
                          } else {
                            await controller.addLocalFolders(result);
                          }
                        },
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('Добавить папку'),
                      ),
                    ),
                    Expanded(
                      child: state.localFolders.isEmpty
                          ? Center(
                              child: Text('Папки не добавлены',
                                  style: TextStyle(fontSize: 13, color: p.textSecondary)),
                            )
                          : ListView.builder(
                              itemCount: state.localFolders.length,
                              itemBuilder: (_, i) {
                                final f = state.localFolders[i];
                                return ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.folder_outlined, color: p.accent),
                                  title: Text(f.path, maxLines: 1, overflow: TextOverflow.ellipsis),
                                  subtitle: Text(formatTrackCountRu(f.trackCount)),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: 'Загрузить папку в облако',
                                        icon: Icon(Icons.cloud_upload_outlined, size: 18, color: p.accent),
                                        onPressed: () => controller.uploadFolderToCloud(f.path),
                                      ),
                                      IconButton(
                                        tooltip: 'Пересканировать',
                                        icon: Icon(Icons.refresh, size: 18, color: p.textSecondary),
                                        onPressed: () => controller.addLocalFolder(f.path),
                                      ),
                                      IconButton(
                                        tooltip: 'Удалить',
                                        icon: Icon(Icons.delete_outline, size: 18, color: p.danger),
                                        onPressed: () => controller.removeLocalFolder(f.path),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              5 => ValueListenableBuilder<Map<String, CloudUploadTaskState>>(
                  valueListenable: services.cloud.uploads,
                  builder: (_, uploadMap, _) => ValueListenableBuilder<Map<String, DownloadTaskState>>(
                    valueListenable: services.downloads.tasks,
                    builder: (_, map, _) {
                      final uploads = uploadMap.values.toList();
                      final downloads = map.values.toList();
                      if (uploads.isEmpty && downloads.isEmpty) {
                        return Center(
                          child: Text('Активных загрузок нет',
                              style: TextStyle(color: p.textSecondary, fontSize: 13)),
                        );
                      }
                      return ListView(
                        children: [
                          for (final u in uploads) ...[
                            StudioCard(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(Icons.cloud_upload_outlined, size: 15, color: p.accent),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          '${u.title} — ${u.artist}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        switch (u.status) {
                                          'hashing' => 'Хэширование...',
                                          'uploading' => '${(u.progress * 100).round()}%',
                                          'completed' => 'В облаке',
                                          'cancelled' => 'Отменено',
                                          _ => 'Ошибка',
                                        },
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: u.status == 'completed'
                                              ? p.statusGreen
                                              : u.status == 'failed'
                                                  ? p.danger
                                                  : p.textSecondary,
                                        ),
                                      ),
                                      if (u.status == 'hashing' || u.status == 'uploading')
                                        IconButton(
                                          tooltip: 'Отменить загрузку',
                                          icon: Icon(Icons.close, size: 15, color: p.textSecondary),
                                          visualDensity: VisualDensity.compact,
                                          onPressed: () => controller.cancelCloudUpload(u.trackId),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  LinearProgressIndicator(
                                    value: u.status == 'hashing' ? null : u.progress,
                                    backgroundColor: p.border,
                                    color: u.status == 'completed'
                                        ? p.statusGreen
                                        : u.status == 'failed'
                                            ? p.danger
                                            : p.accent,
                                    minHeight: 3,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 8),
                          ],
                          for (final t in downloads) ...[
                            StudioCard(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          '${t.title} — ${t.artist}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        t.status == 'completed'
                                            ? 'Готово'
                                            : t.status == 'failed'
                                                ? 'Ошибка'
                                                : t.speedLabel,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: t.status == 'completed' ? p.statusGreen : p.textSecondary,
                                        ),
                                      ),
                                      if (t.status == 'queued' || t.status == 'downloading')
                                        IconButton(
                                          tooltip: 'Отменить загрузку',
                                          icon: Icon(Icons.close, size: 15, color: p.textSecondary),
                                          visualDensity: VisualDensity.compact,
                                          onPressed: () => controller.cancelDownload(t.trackId),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  LinearProgressIndicator(
                                    value: t.progress,
                                    backgroundColor: p.border,
                                    color: t.status == 'completed' ? p.statusGreen : p.accent,
                                    minHeight: 3,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 8),
                          ],
                        ],
                      );
                    },
                  ),
                ),
              _ => state.downloadedTracks.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.download_for_offline_outlined,
                                size: 36, color: p.textSecondary),
                            const SizedBox(height: 10),
                            Text(
                              'Оффлайн-треков пока нет',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                                color: p.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Скачайте треки, чтобы слушать их без интернета.',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 12, color: p.textSecondary),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListenableBuilder(
                      listenable: _selection,
                      builder: (context, _) => ListView.builder(
                        itemCount: state.downloadedTracks.length,
                        itemBuilder: (_, i) {
                          final t = state.downloadedTracks[i];
                          final selected = _selection.contains(t.id);
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            selected: selected,
                            onTap: () => _selection.isActive
                                ? _selection.toggle(t.id)
                                : controller.playTrack(
                                    t,
                                    queue: state.downloadedTracks,
                                    queueIndex: i,
                                  ),
                            onLongPress: () => _selection.enterSelection(t.id),
                            leading: _selection.isActive
                                ? Checkbox(
                                    value: selected,
                                    onChanged: (_) => _selection.toggle(t.id),
                                    visualDensity: VisualDensity.compact,
                                  )
                                : SonaArtwork(url: t.effectiveArtworkUrl, size: 42, borderRadius: 6),
                            title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const StatusDotBadge(label: 'Оффлайн'),
                                TrackMoreButton(track: t),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
            },
          ),
        ],
      ),
    );
  }
}

