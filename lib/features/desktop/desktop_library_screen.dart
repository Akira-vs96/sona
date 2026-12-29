import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/core/utils/ru_plurals.dart';
import 'package:sona/shared/widgets/sona_artwork.dart';
import 'package:sona/shared/widgets/studio_badges.dart';
import 'package:sona/shared/widgets/track_context_menu.dart';

enum _LibrarySortColumn { title, artist, album, format, duration }

class DesktopLibraryScreen extends ConsumerStatefulWidget {
  const DesktopLibraryScreen({super.key, this.initialTab = 0});

  final int initialTab;

  @override
  ConsumerState<DesktopLibraryScreen> createState() => _DesktopLibraryScreenState();
}

class _DesktopLibraryScreenState extends ConsumerState<DesktopLibraryScreen> {
  late int _tab = widget.initialTab;
  final Set<String> _selectedIds = {};
  _LibrarySortColumn _sortColumn = _LibrarySortColumn.title;
  bool _sortAscending = true;
  static const _tabs = ['Все треки', 'Скачано', 'Локальные папки', 'Очередь загрузок'];

  List<SonaTrack>? _cachedSource;
  int _cachedTab = -1;
  _LibrarySortColumn _cachedSortCol = _LibrarySortColumn.title;
  bool _cachedSortAsc = true;
  List<SonaTrack> _cachedSorted = const [];

  List<SonaTrack> _sortTracks(List<SonaTrack> input) {
    if (identical(_cachedSource, input) &&
        _cachedTab == _tab &&
        _cachedSortCol == _sortColumn &&
        _cachedSortAsc == _sortAscending) {
      return _cachedSorted;
    }
    final sorted = List<SonaTrack>.from(input);
    sorted.sort((a, b) {
      final cmp = switch (_sortColumn) {
        _LibrarySortColumn.title => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        _LibrarySortColumn.artist => a.artist.toLowerCase().compareTo(b.artist.toLowerCase()),
        _LibrarySortColumn.album => a.album.toLowerCase().compareTo(b.album.toLowerCase()),
        _LibrarySortColumn.format => a.format.toLowerCase().compareTo(b.format.toLowerCase()),
        _LibrarySortColumn.duration => a.durationMs.compareTo(b.durationMs),
      };
      return _sortAscending ? cmp : -cmp;
    });
    _cachedSource = input;
    _cachedTab = _tab;
    _cachedSortCol = _sortColumn;
    _cachedSortAsc = _sortAscending;
    _cachedSorted = sorted;
    return sorted;
  }

  void _toggleSort(_LibrarySortColumn col) {
    setState(() {
      if (_sortColumn == col) {
        _sortAscending = !_sortAscending;
      } else {
        _sortColumn = col;
        _sortAscending = true;
      }
    });
  }

  @override
  void didUpdateWidget(DesktopLibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTab != widget.initialTab) {
      _tab = widget.initialTab;
    }
  }

  Future<void> _pickLocalFolder() async {
    final path = await FilePicker.platform.getDirectoryPath(dialogTitle: 'Выберите папку с музыкой');
    if (path != null && path.isNotEmpty) {
      await ref.read(sonaControllerProvider.notifier).addLocalFolder(path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final (tracks, localFolders, cacheUsedGb, cacheLimitGb, autoCachePlayed, isAuth, cloudQuota) = ref.watch(
      sonaControllerProvider.select(
        (s) => (
          s.tracks,
          s.localFolders,
          s.cacheUsedGb,
          s.cacheLimitGb,
          s.autoCachePlayed,
          s.sync.isAuthenticated,
          s.cloudQuota,
        ),
      ),
    );
    final controller = ref.read(sonaControllerProvider.notifier);
    final services = ref.read(sonaServicesProvider);
    final p = context.palette;

    final downloadedTracks = tracks.where((t) => t.isOfflineAvailable).toList(growable: false);
    final displayed = _sortTracks(_tab == 1 ? downloadedTracks : tracks);

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Cache status bar
          StudioCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 14,
              runSpacing: 10,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Оффлайн-кэш: ${cacheUsedGb.toStringAsFixed(2)} / ${cacheLimitGb.toStringAsFixed(1)} ГБ',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: p.textPrimary),
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      width: 170,
                      child: LinearProgressIndicator(
                        value: (cacheUsedGb / cacheLimitGb).clamp(0.0, 1.0),
                        backgroundColor: p.border,
                        color: p.accent,
                        minHeight: 3,
                      ),
                    ),
                  ],
                ),
                if (isAuth) ...[
                  CloudQuotaBar(
                    quota: cloudQuota,
                    onRefresh: controller.refreshCloudQuota,
                    maxWidth: 190,
                    compact: true,
                  ),
                  TextButton.icon(
                    onPressed: () => showReclaimCloudDialog(context, ref),
                    icon: const Icon(Icons.cleaning_services_outlined, size: 15),
                    label: const Text('Освободить облако', style: TextStyle(fontSize: 12)),
                  ),
                ],
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Автокэш прослушанных', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                    const SizedBox(width: 6),
                    Switch(value: autoCachePlayed, onChanged: controller.setAutoCache),
                  ],
                ),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: p.surfaceHover,
                    foregroundColor: p.textPrimary,
                    side: BorderSide(color: p.border),
                  ),
                  onPressed: _pickLocalFolder,
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('Добавить папку'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          // Tabs
          Wrap(
            spacing: 18,
            runSpacing: 4,
            children: List.generate(_tabs.length, (i) {
              final active = _tab == i;
              return InkWell(
                onTap: () => setState(() => _tab = i),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: active ? p.accent : Colors.transparent,
                        width: 2,
                      ),
                    ),
                  ),
                  child: Text(
                    _tabs[i],
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      color: active ? p.textPrimary : p.textSecondary,
                    ),
                  ),
                ),
              );
            }),
          ),
          if (_selectedIds.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('${_selectedIds.length} выбрано', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                TextButton.icon(
                  onPressed: () async {
                    final selected = tracks.where((t) => _selectedIds.contains(t.id)).toList();
                    setState(() => _selectedIds.clear());
                    for (final t in selected.where((t) => !t.isOfflineAvailable)) {
                      await controller.downloadTrack(t, showFeedback: false);
                    }
                    controller.showToast('Скачивание завершено (${formatTrackCountRu(selected.length)})', isSuccess: true);
                  },
                  icon: const Icon(Icons.download_outlined, size: 15),
                  label: const Text('Скачать'),
                ),
                TextButton.icon(
                  onPressed: () async {
                    final selected = tracks.where((t) => _selectedIds.contains(t.id)).toList();
                    setState(() => _selectedIds.clear());
                    await controller.uploadTracksToCloud(selected);
                  },
                  icon: const Icon(Icons.cloud_upload_outlined, size: 15),
                  label: const Text('В облако'),
                ),
                TextButton.icon(
                  onPressed: () async {
                    final selected = tracks.where((t) => _selectedIds.contains(t.id)).toList();
                    await showAddToPlaylistDialog(context, ref, selected);
                    if (mounted) setState(() => _selectedIds.clear());
                  },
                  icon: const Icon(Icons.playlist_add, size: 15),
                  label: const Text('В плейлист'),
                ),
                TextButton(
                  onPressed: () {
                    for (final id in _selectedIds) {
                      final match = tracks.where((t) => t.id == id);
                      if (match.isNotEmpty) services.audio.addToQueue(match.first);
                    }
                    controller.showToast('Добавлено в очередь: ${_selectedIds.length}');
                    setState(() => _selectedIds.clear());
                  },
                  child: const Text('В очередь'),
                ),
                TextButton.icon(
                  onPressed: () async {
                    final count = _selectedIds.length;
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Удалить треки?', style: TextStyle(fontSize: 15)),
                        content: Text('Выбранные треки ($count шт.) будут скрыты из медиатеки.'),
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
                      final ids = _selectedIds.toList();
                      setState(() => _selectedIds.clear());
                      await controller.deleteTracksFromLibrary(ids);
                    }
                  },
                  icon: Icon(Icons.delete_outline, size: 15, color: p.danger),
                  label: Text('Удалить', style: TextStyle(color: p.danger)),
                ),
                IconButton(
                  tooltip: 'Снять выделение',
                  icon: Icon(Icons.close, size: 16, color: p.textSecondary),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() => _selectedIds.clear()),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Expanded(
            child: switch (_tab) {
              2 => _buildFoldersTab(localFolders, controller, p),
              3 => _buildDownloadsTab(services.cloud.uploads, services.downloads.tasks, controller, p),
              _ => _buildTracksTable(displayed, controller, p),
            },
          ),
        ],
      ),
    );
  }

  Widget _sortHeaderCell(String label, _LibrarySortColumn col, SonaPalette p, {TextAlign align = TextAlign.left}) {
    final active = _sortColumn == col;
    return InkWell(
      onTap: () => _toggleSort(col),
      child: Row(
        mainAxisAlignment: align == TextAlign.right ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: active ? p.textPrimary : p.textSecondary,
              ),
            ),
          ),
          if (active)
            Icon(
              _sortAscending ? Icons.arrow_drop_up : Icons.arrow_drop_down,
              size: 16,
              color: p.accent,
            ),
        ],
      ),
    );
  }

  Widget _buildTracksTable(List<SonaTrack> tracks, SonaController controller, SonaPalette p) {
    if (tracks.isEmpty) {
      return Center(
        child: Text('Список пуст', style: TextStyle(color: p.textSecondary, fontSize: 13)),
      );
    }
    final allChecked = tracks.isNotEmpty && tracks.every((t) => _selectedIds.contains(t.id));
    return Column(
      children: [
        Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: p.border, width: 1)),
          ),
          child: Row(
            children: [
              Checkbox(
                value: allChecked,
                onChanged: (v) {
                  setState(() {
                    if (v == true) {
                      _selectedIds.addAll(tracks.map((t) => t.id));
                    } else {
                      _selectedIds.removeAll(tracks.map((t) => t.id));
                    }
                  });
                },
              ),
              const SizedBox(width: 42),
              Expanded(
                flex: 3,
                child: _sortHeaderCell('НАЗВАНИЕ', _LibrarySortColumn.title, p),
              ),
              Expanded(
                flex: 2,
                child: _sortHeaderCell('ИСПОЛНИТЕЛЬ', _LibrarySortColumn.artist, p),
              ),
              Expanded(
                flex: 2,
                child: _sortHeaderCell('АЛЬБОМ', _LibrarySortColumn.album, p),
              ),
              SizedBox(
                width: 90,
                child: _sortHeaderCell('ФОРМАТ', _LibrarySortColumn.format, p),
              ),
              SizedBox(
                width: 56,
                child: _sortHeaderCell('ВРЕМЯ', _LibrarySortColumn.duration, p, align: TextAlign.right),
              ),
              const SizedBox(width: 36),
            ],
          ),
        ),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: (n) {
              if (_tab == 0 && n.metrics.pixels >= n.metrics.maxScrollExtent - 300) {
                controller.loadMoreTracks();
              }
              return false;
            },
            child: ListView.builder(
              itemCount: tracks.length,
              itemExtent: 48,
            itemBuilder: (ctx, i) {
              final t = tracks[i];
              final checked = _selectedIds.contains(t.id);
              return GestureDetector(
                onSecondaryTapDown: (d) => showTrackContextMenu(ctx, ref, d.globalPosition, t),
                child: InkWell(
                  onTap: () => controller.playTrack(t, queue: tracks),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: p.border.withAlpha(110), width: 1)),
                    ),
                    child: Row(
                      children: [
                        Checkbox(
                          value: checked,
                          onChanged: (v) {
                            setState(() {
                              if (v == true) {
                                _selectedIds.add(t.id);
                              } else {
                                _selectedIds.remove(t.id);
                              }
                            });
                          },
                        ),
                        SonaArtwork(url: t.effectiveArtworkUrl, size: 32, borderRadius: 4),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 3,
                          child: Row(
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
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(t.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: p.textSecondary)),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(t.album,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: p.textSecondary)),
                        ),
                        SizedBox(
                          width: 90,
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
                          width: 36,
                          child: TrackMoreButton(track: t),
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
    );
  }

  Widget _buildFoldersTab(List<LocalFolderInfo> localFolders, SonaController controller, SonaPalette p) {
    if (localFolders.isEmpty) {
      return Center(
        child: Text(
          'Локальные папки ещё не добавлены. Нажмите «+ Добавить локальную папку».',
          style: TextStyle(color: p.textSecondary, fontSize: 13),
        ),
      );
    }
    return ListView.separated(
      itemCount: localFolders.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (ctx, i) {
        final f = localFolders[i];
        return StudioCard(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.folder_outlined, color: p.accent, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(f.path, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                    Text(formatTrackCountRu(f.trackCount), style: TextStyle(fontSize: 11, color: p.textSecondary)),
                  ],
                ),
              ),
              IconButton(
                icon: Icon(Icons.cloud_upload_outlined, size: 17, color: p.accent),
                onPressed: () => controller.uploadFolderToCloud(f.path),
                tooltip: 'Загрузить папку в облако',
              ),
              IconButton(
                icon: Icon(Icons.refresh, size: 17, color: p.textSecondary),
                onPressed: () => controller.addLocalFolder(f.path),
                tooltip: 'Пересканировать',
              ),
              IconButton(
                icon: Icon(Icons.delete_outline, size: 17, color: p.danger),
                onPressed: () => controller.removeLocalFolder(f.path),
                tooltip: 'Удалить',
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDownloadsTab(
    ValueNotifier<Map<String, CloudUploadTaskState>> uploadsListenable,
    ValueNotifier<Map<String, DownloadTaskState>> tasksListenable,
    SonaController controller,
    SonaPalette p,
  ) {
    return ValueListenableBuilder<Map<String, CloudUploadTaskState>>(
      valueListenable: uploadsListenable,
      builder: (_, uploadMap, _) => ValueListenableBuilder<Map<String, DownloadTaskState>>(
        valueListenable: tasksListenable,
        builder: (_, map, _) {
          final uploads = uploadMap.values.toList();
          final downloads = map.values.toList();
          if (uploads.isEmpty && downloads.isEmpty) {
            return Center(
              child: Text('Активных загрузок нет', style: TextStyle(color: p.textSecondary, fontSize: 13)),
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
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${u.title} — ${u.artist}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            switch (u.status) {
                              'hashing' => 'Хэширование...',
                              'uploading' => 'В облако ${(u.progress * 100).round()}%',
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
    );
  }
}
