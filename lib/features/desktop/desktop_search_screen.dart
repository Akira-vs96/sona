import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/shared/widgets/sona_artwork.dart';
import 'package:sona/shared/widgets/studio_badges.dart';

class DesktopSearchScreen extends ConsumerStatefulWidget {
  const DesktopSearchScreen({super.key, required this.searchController});

  final TextEditingController searchController;

  @override
  ConsumerState<DesktopSearchScreen> createState() => _DesktopSearchScreenState();
}

class _DesktopSearchScreenState extends ConsumerState<DesktopSearchScreen> {
  int _activeTab = 0;
  static const _tabs = ['Всё', 'Треки', 'Альбомы', 'Исполнители', 'Плейлисты', 'Локальные файлы'];

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(sonaControllerProvider);
    final controller = ref.read(sonaControllerProvider.notifier);
    final audio = ref.read(sonaServicesProvider).audio;
    final p = context.palette;

    final tracks = _activeTab == 5
        ? state.searchResults.tracks.where((t) => t.sourceType == TrackSourceType.local).toList()
        : state.searchResults.tracks;
    final topTrack = tracks.isNotEmpty ? tracks.first : null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Tabs + Source Filter
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 16,
                  runSpacing: 6,
                  children: List.generate(_tabs.length, (i) {
                    final selected = i == _activeTab;
                    return InkWell(
                      onTap: () => setState(() => _activeTab = i),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              color: selected ? p.accent : Colors.transparent,
                              width: 2,
                            ),
                          ),
                        ),
                        child: Text(
                          _tabs[i],
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                            color: selected ? p.textPrimary : p.textSecondary,
                          ),
                        ),
                      ),
                    );
                  }),
                ),
              ),
              DropdownButton<SourceFilter>(
                value: state.sourceFilter,
                underline: const SizedBox.shrink(),
                dropdownColor: p.surface,
                style: TextStyle(fontSize: 12, color: p.textPrimary),
                items: const [
                  DropdownMenuItem(value: SourceFilter.all, child: Text('Онлайн + Оффлайн')),
                  DropdownMenuItem(value: SourceFilter.online, child: Text('Онлайн')),
                  DropdownMenuItem(value: SourceFilter.offline, child: Text('Оффлайн')),
                  DropdownMenuItem(value: SourceFilter.local, child: Text('Локальные')),
                ],
                onChanged: (v) {
                  if (v != null) controller.setSourceFilter(v);
                },
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (state.isSearching)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (state.searchQuery.isEmpty)
            Expanded(
              child: Center(
                child: Text(
                  'Введите запрос в верхней строке поиска (Ctrl+K)',
                  style: TextStyle(fontSize: 13, color: p.textSecondary),
                ),
              ),
            )
          else if (state.searchResults.isEmpty)
            Expanded(
              child: Center(
                child: Text(
                  'Ничего не найдено по запросу «${state.searchQuery}»',
                  style: TextStyle(fontSize: 13, color: p.textSecondary),
                ),
              ),
            )
          else
            Expanded(
              child: ListView(
                children: [
                  if (_activeTab == 0 && topTrack != null) ...[
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 300,
                          child: StudioCard(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'ЛУЧШИЙ РЕЗУЛЬТАТ',
                                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: p.textSecondary),
                                ),
                                const SizedBox(height: 12),
                                SonaArtwork(url: topTrack.artworkUrl, size: 78, borderRadius: 6),
                                const SizedBox(height: 12),
                                Text(
                                  topTrack.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: p.textPrimary),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '${topTrack.artist} • ${topTrack.album}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12, color: p.textSecondary),
                                ),
                                const SizedBox(height: 14),
                                Row(
                                  children: [
                                    FilledButton.icon(
                                      style: FilledButton.styleFrom(backgroundColor: p.accent),
                                      onPressed: () => controller.playTrack(topTrack, queue: tracks),
                                      icon: const Icon(Icons.play_arrow, size: 16),
                                      label: const Text('Играть'),
                                    ),
                                    const SizedBox(width: 8),
                                    OutlinedButton(
                                      style: OutlinedButton.styleFrom(
                                        side: BorderSide(color: p.border),
                                        foregroundColor: p.textPrimary,
                                      ),
                                      onPressed: () => controller.downloadTrack(topTrack),
                                      child: const Text('Скачать альбом'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: StudioCard(
                            padding: const EdgeInsets.all(8),
                            child: Column(
                              children: tracks.take(6).map((t) {
                                return ListTile(
                                  dense: true,
                                  onTap: () => controller.playTrack(t, queue: tracks),
                                  leading: SonaArtwork(url: t.artworkUrl, size: 36, borderRadius: 4),
                                  title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                                  subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      FormatBadge(label: t.format),
                                      const SizedBox(width: 8),
                                      IconButton(
                                        icon: Icon(
                                          t.isOfflineAvailable ? Icons.check_circle : Icons.download_outlined,
                                          size: 16,
                                          color: t.isOfflineAvailable ? p.statusGreen : p.textSecondary,
                                        ),
                                        onPressed: () => controller.downloadTrack(t),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                      IconButton(
                                        icon: Icon(Icons.playlist_add, size: 16, color: p.textSecondary),
                                        onPressed: () => audio.addToQueue(t),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                      IconButton(
                                        icon: Icon(
                                          t.isFavorite ? Icons.favorite : Icons.favorite_border,
                                          size: 16,
                                          color: t.isFavorite ? p.accent : p.textSecondary,
                                        ),
                                        onPressed: () => controller.toggleFavorite(t),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                    ],
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 22),
                  ] else ...[
                    ...tracks.map(
                      (t) => ListTile(
                        dense: true,
                        onTap: () => controller.playTrack(t, queue: tracks),
                        leading: SonaArtwork(url: t.artworkUrl, size: 36, borderRadius: 4),
                        title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text('${t.artist} • ${t.album}', maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            FormatBadge(label: t.format),
                            const SizedBox(width: 8),
                            Text(t.durationLabel, style: TextStyle(fontSize: 12, color: p.textSecondary)),
                            IconButton(
                              icon: Icon(
                                t.isOfflineAvailable ? Icons.check_circle : Icons.download_outlined,
                                size: 16,
                                color: t.isOfflineAvailable ? p.statusGreen : p.textSecondary,
                              ),
                              onPressed: () => controller.downloadTrack(t),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (state.searchResults.albums.isNotEmpty) ...[
                    Text('Альбомы', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 170,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: state.searchResults.albums.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 12),
                        itemBuilder: (_, i) {
                          final al = state.searchResults.albums[i];
                          return SizedBox(
                            width: 128,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SonaArtwork(url: al.artworkUrl, size: 128, borderRadius: 6),
                                const SizedBox(height: 6),
                                Text(al.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                                Text(al.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.textSecondary)),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}
