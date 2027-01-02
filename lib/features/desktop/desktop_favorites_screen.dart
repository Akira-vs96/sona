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

enum _FavSortColumn { title, artist, album, format, duration }

class DesktopFavoritesScreen extends ConsumerStatefulWidget {
  const DesktopFavoritesScreen({super.key});

  @override
  ConsumerState<DesktopFavoritesScreen> createState() => _DesktopFavoritesScreenState();
}

class _DesktopFavoritesScreenState extends ConsumerState<DesktopFavoritesScreen> {
  final TextEditingController _filterCtrl = TextEditingController();
  final TrackSelectionController _selection = TrackSelectionController();
  String _filter = '';
  _FavSortColumn _sortColumn = _FavSortColumn.title;
  bool _sortAscending = true;

  List<SonaTrack>? _cachedSource;
  String _cachedFilter = '';
  _FavSortColumn _cachedSortCol = _FavSortColumn.title;
  bool _cachedSortAsc = true;
  List<SonaTrack> _cachedResult = const [];

  @override
  void dispose() {
    _filterCtrl.dispose();
    _selection.dispose();
    super.dispose();
  }

  String _totalDuration(List<SonaTrack> tracks) {
    final totalMin = tracks.fold<int>(0, (acc, t) => acc + t.durationMs) ~/ 60000;
    if (totalMin >= 60) {
      return '${totalMin ~/ 60} ч ${totalMin % 60} мин';
    }
    return '$totalMin мин';
  }

  List<SonaTrack> _filterAndSort(List<SonaTrack> input) {
    if (identical(_cachedSource, input) &&
        _cachedFilter == _filter &&
        _cachedSortCol == _sortColumn &&
        _cachedSortAsc == _sortAscending) {
      return _cachedResult;
    }
    final q = _filter.trim().toLowerCase();
    final filtered = q.isEmpty
        ? List<SonaTrack>.from(input)
        : input
            .where((t) =>
                t.title.toLowerCase().contains(q) ||
                t.artist.toLowerCase().contains(q) ||
                t.album.toLowerCase().contains(q))
            .toList();
    filtered.sort((a, b) {
      final cmp = switch (_sortColumn) {
        _FavSortColumn.title => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        _FavSortColumn.artist => a.artist.toLowerCase().compareTo(b.artist.toLowerCase()),
        _FavSortColumn.album => a.album.toLowerCase().compareTo(b.album.toLowerCase()),
        _FavSortColumn.format => a.format.toLowerCase().compareTo(b.format.toLowerCase()),
        _FavSortColumn.duration => a.durationMs.compareTo(b.durationMs),
      };
      return _sortAscending ? cmp : -cmp;
    });
    _cachedSource = input;
    _cachedFilter = _filter;
    _cachedSortCol = _sortColumn;
    _cachedSortAsc = _sortAscending;
    _cachedResult = filtered;
    return filtered;
  }

  void _toggleSort(_FavSortColumn col) {
    setState(() {
      if (_sortColumn == col) {
        _sortAscending = !_sortAscending;
      } else {
        _sortColumn = col;
        _sortAscending = true;
      }
    });
  }

  Widget _sortHeaderCell(String label, _FavSortColumn col, SonaPalette p, {TextAlign align = TextAlign.left}) {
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

  @override
  Widget build(BuildContext context) {
    final allTracks = ref.watch(sonaControllerProvider.select((s) => s.tracks));
    final favorites = allTracks.where((t) => t.isFavorite).toList(growable: false);
    final displayed = _filterAndSort(favorites);
    final controller = ref.read(sonaControllerProvider.notifier);
    final p = context.palette;

    return EscapeClearSelection(
      onClear: _selection.clear,
      child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          StudioCard(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    color: p.surfaceHover,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: p.border, width: 1),
                  ),
                  alignment: Alignment.center,
                  child: Icon(Icons.favorite, size: 28, color: p.accent),
                ),
                const SizedBox(width: 18),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'ИЗБРАННОЕ',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: p.textSecondary,
                          letterSpacing: 0.7,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Любимые треки',
                        style: Theme.of(context).textTheme.headlineMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${formatTrackCountRu(favorites.length)} • ${_totalDuration(favorites)}',
                        style: TextStyle(fontSize: 12, color: p.textSecondary),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            style: FilledButton.styleFrom(backgroundColor: p.accent),
                            onPressed: displayed.isEmpty
                                ? null
                                : () => controller.playTrack(displayed.first, queue: displayed),
                            icon: const Icon(Icons.play_arrow, size: 17),
                            label: const Text('Играть'),
                          ),
                          OutlinedButton.icon(
                            onPressed: favorites.isEmpty
                                ? null
                                : () => controller.downloadTracks(favorites),
                            icon: const Icon(Icons.download_outlined, size: 16),
                            label: const Text('Скачать всё'),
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
          Row(
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: TextField(
                  controller: _filterCtrl,
                  style: TextStyle(fontSize: 13, color: p.textPrimary),
                  decoration: InputDecoration(
                    prefixIcon: Icon(Icons.filter_list, size: 16, color: p.textSecondary),
                    hintText: 'Фильтр по названию, артисту...',
                    suffixIcon: _filter.isNotEmpty
                        ? IconButton(
                            icon: Icon(Icons.close, size: 15, color: p.textSecondary),
                            visualDensity: VisualDensity.compact,
                            onPressed: () {
                              _filterCtrl.clear();
                              setState(() => _filter = '');
                            },
                          )
                        : null,
                  ),
                  onChanged: (v) => setState(() => _filter = v),
                ),
              ),
              const Spacer(),
              if (_filter.isNotEmpty)
                Text(
                  'Найдено: ${displayed.length}',
                  style: TextStyle(fontSize: 12, color: p.textSecondary),
                ),
            ],
          ),
          const SizedBox(height: 10),
          MultiSelectActionBar(
            selection: _selection,
            allTracks: displayed,
            deleteLabel: 'Убрать из избранного',
            confirmDeleteTitle: 'Убрать из избранного?',
            confirmDeleteBody: 'Выбранные треки ({n} шт.) будут убраны из избранного.',
            onDelete: (selected) =>
                controller.removeTracksFromFavorites(selected.map((t) => t.id).toList()),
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
                      value: displayed.isNotEmpty && displayed.every((t) => _selection.contains(t.id)),
                      onChanged: (_) => _selection.toggleSelectAll(displayed),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                  const SizedBox(width: 44),
                Expanded(flex: 3, child: _sortHeaderCell('НАЗВАНИЕ', _FavSortColumn.title, p)),
                Expanded(flex: 2, child: _sortHeaderCell('ИСПОЛНИТЕЛЬ', _FavSortColumn.artist, p)),
                Expanded(flex: 2, child: _sortHeaderCell('АЛЬБОМ', _FavSortColumn.album, p)),
                SizedBox(width: 78, child: _sortHeaderCell('ФОРМАТ', _FavSortColumn.format, p)),
                SizedBox(width: 56, child: _sortHeaderCell('ВРЕМЯ', _FavSortColumn.duration, p, align: TextAlign.right)),
                const SizedBox(width: 92),
              ],
            ),
          ),
          ),
          Expanded(
            child: displayed.isEmpty
                ? Center(
                    child: Text(
                      favorites.isEmpty
                          ? 'В избранном пока пусто. Нажмите ♡ на любом треке.'
                          : 'Ничего не найдено по фильтру «$_filter».',
                      style: TextStyle(fontSize: 13, color: p.textSecondary),
                    ),
                  )
                : ListenableBuilder(
                    listenable: _selection,
                    builder: (context, _) => ListView.builder(
                    itemCount: displayed.length,
                    itemExtent: 48,
                    itemBuilder: (ctx, i) {
                      final t = displayed[i];
                      final selected = _selection.contains(t.id);
                      return GestureDetector(
                        onSecondaryTapDown: (d) => showTrackContextMenu(ctx, ref, d.globalPosition, t),
                        child: InkWell(
                          onTap: () => _selection.handleDesktopTap(
                            displayed,
                            t,
                            () => controller.playTrack(t, queue: displayed, queueIndex: i),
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
                                SonaArtwork(url: t.effectiveArtworkUrl, size: 32, borderRadius: 4),
                                const SizedBox(width: 12),
                                Expanded(
                                  flex: 3,
                                  child: Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          t.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                                        ),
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
                                  child: Text(
                                    t.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                                  ),
                                ),
                                Expanded(
                                  flex: 2,
                                  child: Text(
                                    t.album,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                                  ),
                                ),
                                SizedBox(
                                  width: 78,
                                  child: t.isOfflineAvailable
                                      ? const StatusDotBadge(label: 'Оффлайн')
                                      : FormatBadge(label: t.format),
                                ),
                                SizedBox(
                                  width: 56,
                                  child: Text(
                                    t.durationLabel,
                                    textAlign: TextAlign.right,
                                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                                  ),
                                ),
                                SizedBox(
                                  width: 92,
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      IconButton(
                                        tooltip: 'Убрать из избранного',
                                        icon: Icon(Icons.favorite, size: 16, color: p.accent),
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () => controller.toggleFavorite(t),
                                      ),
                                      TrackMoreButton(track: t),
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
}
