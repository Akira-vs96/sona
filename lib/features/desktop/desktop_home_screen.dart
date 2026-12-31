import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/shared/widgets/multi_select_bar.dart';
import 'package:sona/shared/widgets/sona_artwork.dart';
import 'package:sona/shared/widgets/studio_badges.dart';
import 'package:sona/shared/widgets/track_context_menu.dart';

class DesktopHomeScreen extends ConsumerStatefulWidget {
  const DesktopHomeScreen({super.key});

  @override
  ConsumerState<DesktopHomeScreen> createState() => _DesktopHomeScreenState();
}

class _DesktopHomeScreenState extends ConsumerState<DesktopHomeScreen> {
  final TrackSelectionController _historySel = TrackSelectionController();
  final TrackSelectionController _recentSel = TrackSelectionController();

  @override
  void dispose() {
    _historySel.dispose();
    _recentSel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (tracks, recentlyPlayed, remoteOffer) = ref.watch(
      sonaControllerProvider.select((s) => (s.tracks, s.recentlyPlayed, s.remotePlaybackOffer)),
    );
    final controller = ref.read(sonaControllerProvider.notifier);
    final p = context.palette;

    final continueTracks = recentlyPlayed.isNotEmpty
        ? recentlyPlayed.take(6).toList()
        : tracks.take(6).toList();

    return EscapeClearSelection(
      onClear: () {
        _historySel.clear();
        _recentSel.clear();
      },
      child: CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 12),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (remoteOffer != null) ...[
                  StudioCard(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    child: Row(
                      children: [
                        SonaArtwork(url: remoteOffer.track.effectiveArtworkUrl, size: 42, borderRadius: 6),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                remoteOffer.deviceName.trim().isEmpty ||
                                        remoteOffer.deviceName == 'Другое устройство' ||
                                        remoteOffer.deviceName == 'Sona Device'
                                    ? 'Продолжить с другого устройства'
                                    : 'Продолжить с ${remoteOffer.deviceName}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: p.accent),
                              ),
                              Text(
                                '${remoteOffer.track.title} — ${remoteOffer.track.artist}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: p.textPrimary),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(backgroundColor: p.accent),
                          onPressed: controller.resumeFromRemoteDevice,
                          icon: const Icon(Icons.play_arrow, size: 16),
                          label: const Text('Продолжить'),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          tooltip: 'Скрыть',
                          icon: Icon(Icons.close, size: 16, color: p.textSecondary),
                          onPressed: controller.dismissRemotePlaybackOffer,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                Row(
                  children: [
                    Text('Продолжить прослушивание', style: Theme.of(context).textTheme.headlineSmall),
                    const Spacer(),
                    if (recentlyPlayed.isNotEmpty)
                      TextButton.icon(
                        onPressed: () => showClearHistoryDialog(context, ref),
                        icon: Icon(Icons.history_toggle_off, size: 15, color: p.textSecondary),
                        label: Text('Очистить историю', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                      ),
                    TextButton(
                      onPressed: () => controller.navigateDesktop(DesktopRoute.library),
                      child: Text('Показать все', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (continueTracks.isNotEmpty)
                  MultiSelectActionBar(
                    selection: _historySel,
                    allTracks: continueTracks,
                    deleteLabel: recentlyPlayed.isNotEmpty ? 'Убрать из истории' : 'Удалить из медиатеки',
                    onDelete: (selected) => recentlyPlayed.isNotEmpty
                        ? controller.removeTracksFromHistory(selected.map((t) => t.id).toList())
                        : controller.deleteTracksFromLibrary(selected.map((t) => t.id).toList()),
                  ),
                if (continueTracks.isEmpty)
                  EmptyStateView(
                    icon: Icons.library_music_outlined,
                    title: 'Медиатека пуста',
                    subtitle: 'Добавьте локальную папку или найдите треки через поиск (Ctrl+K).',
                    actionLabel: 'Поиск',
                    onAction: () => controller.navigateDesktop(DesktopRoute.search),
                  )
                else
                  SizedBox(
                    height: 196,
                    child: ListenableBuilder(
                      listenable: _historySel,
                      builder: (context, _) => ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: continueTracks.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 14),
                        itemBuilder: (ctx, i) {
                          final t = continueTracks[i];
                          final selected = _historySel.contains(t.id);
                          return _RecentTrackCard(
                            track: t,
                            isHistoryItem: recentlyPlayed.isNotEmpty,
                            isSelected: selected,
                            selectionActive: _historySel.isActive,
                            onToggleSelect: () => _historySel.toggle(t.id),
                            onPlay: () => _historySel.handleDesktopTap(
                              continueTracks,
                              t,
                              () => controller.playTrack(
                                t,
                                queue: recentlyPlayed.isNotEmpty ? recentlyPlayed : tracks,
                                queueIndex: i,
                              ),
                            ),
                            onRemoveHistory: () => controller.removeFromHistory(t.id),
                            onContextMenu: (pos) => showTrackContextMenu(
                              ctx,
                              ref,
                              pos,
                              t,
                              isHistoryItem: recentlyPlayed.isNotEmpty,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                const SizedBox(height: 24),
                Text('Недавно добавленные', style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 10),
                MultiSelectActionBar(
                  selection: _recentSel,
                  allTracks: tracks,
                  deleteLabel: 'Удалить из медиатеки',
                  confirmDeleteTitle: 'Удалить треки?',
                  confirmDeleteBody: 'Выбранные треки ({n} шт.) будут скрыты из медиатеки.',
                  onDelete: (selected) =>
                      controller.deleteTracksFromLibrary(selected.map((t) => t.id).toList()),
                ),
                ListenableBuilder(
                  listenable: _recentSel,
                  builder: (context, _) => _TrackTableHeader(
                    allChecked: tracks.isNotEmpty && tracks.every((t) => _recentSel.contains(t.id)),
                    onToggleAll: () => _recentSel.toggleSelectAll(tracks),
                  ),
                ),
              ],
            ),
          ),
        ),
        // Virtualized dense track table with fixed itemExtent for steady 60-120 FPS
        SliverFixedExtentList(
          itemExtent: 44,
          delegate: SliverChildBuilderDelegate(
            (ctx, index) {
              final track = tracks[index];
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: ListenableBuilder(
                  listenable: _recentSel,
                  builder: (context, _) => _DenseTrackRow(
                    index: index + 1,
                    track: track,
                    isSelected: _recentSel.contains(track.id),
                    onToggleSelect: () => _recentSel.toggle(track.id),
                    onTap: () => _recentSel.handleDesktopTap(
                      tracks,
                      track,
                      () => controller.playTrack(track, queue: tracks, queueIndex: index),
                    ),
                    onFavorite: () => controller.toggleFavorite(track),
                    onDownload: () => controller.downloadTrack(track),
                  ),
                ),
              );
            },
            childCount: tracks.length,
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    ),
    );
  }
}

class _TrackTableHeader extends StatelessWidget {
  const _TrackTableHeader({
    required this.allChecked,
    required this.onToggleAll,
  });

  final bool allChecked;
  final VoidCallback onToggleAll;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final style = TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: p.textSecondary);
    return Container(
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
              value: allChecked,
              onChanged: (_) => onToggleAll(),
              visualDensity: VisualDensity.compact,
            ),
          ),
          SizedBox(width: 28, child: Text('#', style: style)),
          Expanded(flex: 4, child: Text('НАЗВАНИЕ', style: style)),
          Expanded(flex: 3, child: Text('АЛЬБОМ', style: style)),
          SizedBox(width: 96, child: Text('ФОРМАТ', style: style)),
          SizedBox(width: 56, child: Text('ВРЕМЯ', textAlign: TextAlign.right, style: style)),
          const SizedBox(width: 112),
        ],
      ),
    );
  }
}

class _DenseTrackRow extends ConsumerWidget {
  const _DenseTrackRow({
    required this.index,
    required this.track,
    required this.isSelected,
    required this.onToggleSelect,
    required this.onTap,
    required this.onFavorite,
    required this.onDownload,
  });

  final int index;
  final SonaTrack track;
  final bool isSelected;
  final VoidCallback onToggleSelect;
  final VoidCallback onTap;
  final VoidCallback onFavorite;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.palette;
    return GestureDetector(
      onSecondaryTapDown: (d) => showTrackContextMenu(context, ref, d.globalPosition, track),
      child: InkWell(
        onTap: onTap,
        child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: isSelected ? p.accent.withAlpha(22) : null,
          border: Border(bottom: BorderSide(color: p.border.withAlpha(110), width: 1)),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 32,
              child: Checkbox(
                value: isSelected,
                onChanged: (_) => onToggleSelect(),
                visualDensity: VisualDensity.compact,
              ),
            ),
            SizedBox(
              width: 28,
              child: Text('$index', style: TextStyle(fontSize: 12, color: p.textSecondary)),
            ),
            Expanded(
              flex: 4,
              child: Row(
                children: [
                  Flexible(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: track.title,
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: p.textPrimary),
                          ),
                          TextSpan(
                            text: '  ·  ${track.artist}',
                            style: TextStyle(fontSize: 12, color: p.textSecondary),
                          ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (track.cloudSynced) ...[
                    const SizedBox(width: 6),
                    const CloudSyncBadge(size: 13),
                  ],
                ],
              ),
            ),
            Expanded(
              flex: 3,
              child: Text(
                track.album,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: p.textSecondary),
              ),
            ),
            SizedBox(
              width: 96,
              child: Align(
                alignment: Alignment.centerLeft,
                child: FormatBadge(label: track.format),
              ),
            ),
            SizedBox(
              width: 56,
              child: Text(
                track.durationLabel,
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 12, color: p.textSecondary),
              ),
            ),
            SizedBox(
              width: 112,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (track.isOfflineAvailable)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Icon(Icons.check_circle, size: 16, color: p.statusGreen),
                    )
                  else
                    IconButton(
                      onPressed: onDownload,
                      padding: EdgeInsets.zero,
                      style: IconButton.styleFrom(
                        minimumSize: const Size(32, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        padding: EdgeInsets.zero,
                      ),
                      constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                      icon: Icon(Icons.download_outlined, size: 16, color: p.textSecondary),
                    ),
                  IconButton(
                    onPressed: onFavorite,
                    padding: EdgeInsets.zero,
                    style: IconButton.styleFrom(
                      minimumSize: const Size(32, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: EdgeInsets.zero,
                    ),
                    constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                    icon: Icon(
                      track.isFavorite ? Icons.favorite : Icons.favorite_border,
                      size: 16,
                      color: track.isFavorite ? p.accent : p.textSecondary,
                    ),
                  ),
                  SizedBox(
                    width: 32,
                    height: 32,
                    child: TrackMoreButton(track: track),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
    );
  }
}

class _RecentTrackCard extends StatefulWidget {
  const _RecentTrackCard({
    required this.track,
    required this.isHistoryItem,
    required this.isSelected,
    required this.selectionActive,
    required this.onToggleSelect,
    required this.onPlay,
    required this.onRemoveHistory,
    required this.onContextMenu,
  });

  final SonaTrack track;
  final bool isHistoryItem;
  final bool isSelected;
  final bool selectionActive;
  final VoidCallback onToggleSelect;
  final VoidCallback onPlay;
  final VoidCallback onRemoveHistory;
  final void Function(Offset globalPosition) onContextMenu;

  @override
  State<_RecentTrackCard> createState() => _RecentTrackCardState();
}

class _RecentTrackCardState extends State<_RecentTrackCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = widget.track;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onSecondaryTapDown: (d) => widget.onContextMenu(d.globalPosition),
        child: InkWell(
          onTap: widget.onPlay,
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            width: 144,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Stack(
                  children: [
                    SonaArtwork(url: t.effectiveArtworkUrl, size: 144, borderRadius: 12),
                    if (_hovered || widget.isSelected || widget.selectionActive)
                      Positioned(
                        top: 4,
                        left: 4,
                        child: Container(
                          decoration: BoxDecoration(
                            color: Colors.black.withAlpha(165),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Checkbox(
                            value: widget.isSelected,
                            onChanged: (_) => widget.onToggleSelect(),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      ),
                    if (_hovered && widget.isHistoryItem && !widget.selectionActive)
                      Positioned(
                        top: 6,
                        right: 6,
                        child: Tooltip(
                          message: 'Убрать из истории',
                          child: InkWell(
                            onTap: widget.onRemoveHistory,
                            borderRadius: BorderRadius.circular(999),
                            child: Container(
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                color: Colors.black.withAlpha(185),
                                shape: BoxShape.circle,
                              ),
                              alignment: Alignment.center,
                              child: const Icon(Icons.close, size: 14, color: Colors.white),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: p.textPrimary,
                            ),
                          ),
                          Text(
                            t.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: p.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    TrackMoreButton(
                      track: t,
                      isHistoryItem: widget.isHistoryItem,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
