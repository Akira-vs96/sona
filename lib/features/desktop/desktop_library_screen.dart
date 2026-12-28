import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/shared/widgets/sona_artwork.dart';
import 'package:sona/shared/widgets/studio_badges.dart';

class DesktopLibraryScreen extends ConsumerStatefulWidget {
  const DesktopLibraryScreen({super.key, this.initialTab = 0});

  final int initialTab;

  @override
  ConsumerState<DesktopLibraryScreen> createState() => _DesktopLibraryScreenState();
}

class _DesktopLibraryScreenState extends ConsumerState<DesktopLibraryScreen> {
  late int _tab = widget.initialTab;
  final Set<String> _selectedIds = {};
  static const _tabs = ['Все треки', 'Скачано', 'Локальные папки', 'Очередь загрузок'];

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
    final state = ref.watch(sonaControllerProvider);
    final controller = ref.read(sonaControllerProvider.notifier);
    final services = ref.read(sonaServicesProvider);
    final p = context.palette;

    final displayed = _tab == 1 ? state.downloadedTracks : state.tracks;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Cache status bar
          StudioCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Оффлайн-кэш: ${state.cacheUsedGb.toStringAsFixed(2)} / ${state.cacheLimitGb.toStringAsFixed(1)} ГБ',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: p.textPrimary),
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      width: 170,
                      child: LinearProgressIndicator(
                        value: (state.cacheUsedGb / state.cacheLimitGb).clamp(0.0, 1.0),
                        backgroundColor: p.border,
                        color: p.accent,
                        minHeight: 3,
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 16),
                const FormatBadge(label: 'FLAC / OPUS 256'),
                const Spacer(),
                Text('Автокэш прослушанных', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                const SizedBox(width: 6),
                Switch(value: state.autoCachePlayed, onChanged: controller.setAutoCache),
                const SizedBox(width: 12),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: p.surfaceHover,
                    foregroundColor: p.textPrimary,
                    side: BorderSide(color: p.border),
                  ),
                  onPressed: _pickLocalFolder,
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('Добавить локальную папку'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          // Tabs
          Row(
            children: [
              ...List.generate(_tabs.length, (i) {
                final active = _tab == i;
                return Padding(
                  padding: const EdgeInsets.only(right: 18),
                  child: InkWell(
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
                  ),
                );
              }),
              const Spacer(),
              if (_selectedIds.isNotEmpty) ...[
                Text('${_selectedIds.length} выбрано', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () {
                    for (final id in _selectedIds) {
                      final match = state.tracks.where((t) => t.id == id);
                      if (match.isNotEmpty) services.audio.addToQueue(match.first);
                    }
                    setState(() => _selectedIds.clear());
                  },
                  child: const Text('В очередь'),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: switch (_tab) {
              2 => _buildFoldersTab(state, controller, p),
              3 => _buildDownloadsTab(services.downloads.tasks, p),
              _ => _buildTracksTable(displayed, controller, p),
            },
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
    return ListView.builder(
      itemCount: tracks.length,
      itemExtent: 48,
      itemBuilder: (ctx, i) {
        final t = tracks[i];
        final checked = _selectedIds.contains(t.id);
        return InkWell(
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
                SonaArtwork(url: t.artworkUrl, size: 32, borderRadius: 4),
                const SizedBox(width: 10),
                Expanded(
                  flex: 4,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                      Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.textSecondary)),
                    ],
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(t.album, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: p.textSecondary)),
                ),
                SizedBox(
                  width: 90,
                  child: t.isOfflineAvailable
                      ? const StatusDotBadge(label: 'Оффлайн')
                      : FormatBadge(label: t.format),
                ),
                SizedBox(
                  width: 52,
                  child: Text(t.durationLabel, textAlign: TextAlign.right, style: TextStyle(fontSize: 12, color: p.textSecondary)),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildFoldersTab(SonaAppState state, SonaController controller, SonaPalette p) {
    if (state.localFolders.isEmpty) {
      return Center(
        child: Text(
          'Локальные папки ещё не добавлены. Нажмите «+ Добавить локальную папку».',
          style: TextStyle(color: p.textSecondary, fontSize: 13),
        ),
      );
    }
    return ListView.separated(
      itemCount: state.localFolders.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (ctx, i) {
        final f = state.localFolders[i];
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
                    Text('${f.trackCount} треков', style: TextStyle(fontSize: 11, color: p.textSecondary)),
                  ],
                ),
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

  Widget _buildDownloadsTab(ValueNotifier<Map<String, DownloadTaskState>> tasksListenable, SonaPalette p) {
    return ValueListenableBuilder<Map<String, DownloadTaskState>>(
      valueListenable: tasksListenable,
      builder: (_, map, _) {
        final list = map.values.toList();
        if (list.isEmpty) {
          return Center(
            child: Text('Активных загрузок нет', style: TextStyle(color: p.textSecondary, fontSize: 13)),
          );
        }
        return ListView.separated(
          itemCount: list.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (_, i) {
            final t = list[i];
            return StudioCard(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text('${t.title} — ${t.artist}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500))),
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
            );
          },
        );
      },
    );
  }
}
