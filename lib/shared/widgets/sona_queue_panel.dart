import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/core/utils/ru_plurals.dart';
import 'package:sona/shared/widgets/queue_mode_controls.dart';
import 'package:sona/shared/widgets/sona_artwork.dart';
import 'package:sona/shared/widgets/track_context_menu.dart';

enum _QueueItemMenuAction { playNext, moveUp, moveDown, addToPlaylist, remove }

enum _QueueHeaderAction { shuffleRemaining, removeDuplicates, savePlaylist, clearUpcoming, clearAll }

String _formatTotalDurationRu(int totalMs) {
  final totalMin = totalMs ~/ 60000;
  if (totalMin <= 0) {
    final sec = totalMs ~/ 1000;
    return '$sec сек';
  }
  if (totalMin >= 60) {
    return '${totalMin ~/ 60} ч ${totalMin % 60} мин';
  }
  return '$totalMin мин';
}

/// High-performance virtualized queue panel shared between Desktop and Mobile.
/// Strictly listens ONLY to `audio.queueState` (and active icon `audio.isPlaying`),
/// never to `audio.progress`, ensuring zero rebuilds on playback position ticks.
class SonaQueuePanel extends ConsumerStatefulWidget {
  const SonaQueuePanel({
    super.key,
    required this.isMobile,
  });

  final bool isMobile;

  @override
  ConsumerState<SonaQueuePanel> createState() => _SonaQueuePanelState();
}

class _SonaQueuePanelState extends ConsumerState<SonaQueuePanel> {
  static const double _kItemExtent = 56.0;

  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchCtrl = TextEditingController();
  final Set<String> _selectedItemIds = {};
  bool _selectionMode = false;
  bool _showSearch = false;
  String _searchQuery = '';

  @override
  void dispose() {
    _scrollController.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _scrollToCurrent(int currentIndex, int totalCount) {
    if (!_scrollController.hasClients || currentIndex < 0 || totalCount <= 0) return;
    final maxScroll = _scrollController.position.maxScrollExtent;
    final target = (currentIndex * _kItemExtent - 112.0).clamp(0.0, maxScroll);
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  void _exitSelection() {
    if (!_selectionMode && _selectedItemIds.isEmpty) return;
    setState(() {
      _selectionMode = false;
      _selectedItemIds.clear();
    });
  }

  void _toggleSelected(String itemId) {
    setState(() {
      _selectionMode = true;
      if (!_selectedItemIds.add(itemId)) {
        _selectedItemIds.remove(itemId);
        if (_selectedItemIds.isEmpty) {
          _selectionMode = false;
        }
      }
    });
  }

  void _showUndoFeedback(
    SonaController controller,
    String message,
    QueueRemovalSnapshot? snapshot,
  ) {
    if (snapshot == null) return;
    final audio = ref.read(sonaServicesProvider).audio;
    controller.showToast(
      message,
      actionLabel: 'Отменить',
      onAction: () => unawaited(audio.restoreSnapshot(snapshot)),
    );
  }

  Future<void> _showSavePlaylistDialog(SonaController controller) async {
    final ctrl = TextEditingController(text: formatQueuePlaylistName(DateTime.now()));
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Сохранить очередь как плейлист', style: TextStyle(fontSize: 15)),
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
    if (name != null && name.trim().isNotEmpty) {
      await controller.saveQueueAsPlaylist(name.trim());
    }
  }

  Future<void> _handleClearAll(SonaAudioEngine audio, SonaController controller) async {
    final snapshot = audio.clearQueue();
    _exitSelection();
    _showUndoFeedback(controller, 'Очередь очищена', snapshot);
  }

  void _handleHeaderAction(
    _QueueHeaderAction action,
    SonaAudioEngine audio,
    SonaController controller,
  ) {
    switch (action) {
      case _QueueHeaderAction.shuffleRemaining:
        audio.shuffleRemaining();
        controller.showToast('Оставшиеся треки перемешаны');
      case _QueueHeaderAction.removeDuplicates:
        final removed = audio.removeDuplicates();
        controller.showToast(
          removed > 0 ? 'Удалено дубликатов: $removed' : 'Дубликаты не найдены',
          isSuccess: removed > 0,
        );
      case _QueueHeaderAction.savePlaylist:
        unawaited(_showSavePlaylistDialog(controller));
      case _QueueHeaderAction.clearUpcoming:
        final snap = audio.clearUpcoming();
        _exitSelection();
        if (snap != null) {
          _showUndoFeedback(controller, 'Следующие треки очищены', snap);
        } else {
          controller.showToast('После текущего трека ничего нет');
        }
      case _QueueHeaderAction.clearAll:
        unawaited(_handleClearAll(audio, controller));
    }
  }

  Future<void> _handleItemAction(
    _QueueItemMenuAction action,
    int realIndex,
    QueueItem item,
    SonaAudioEngine audio,
    SonaController controller,
  ) async {
    switch (action) {
      case _QueueItemMenuAction.playNext:
        audio.moveToNext(realIndex);
        controller.showToast('Сыграет следующим: ${item.track.title}');
      case _QueueItemMenuAction.moveUp:
        audio.moveUp(realIndex);
      case _QueueItemMenuAction.moveDown:
        audio.moveDown(realIndex);
      case _QueueItemMenuAction.addToPlaylist:
        await showAddToPlaylistDialog(context, ref, [item.track]);
      case _QueueItemMenuAction.remove:
        final snap = audio.removeAt(realIndex);
        _showUndoFeedback(controller, 'Удалено: ${item.track.title}', snap);
    }
  }

  List<PopupMenuEntry<_QueueItemMenuAction>> _buildItemMenu(
    BuildContext context,
    int realIndex,
    int currentIndex,
    int totalLength,
  ) {
    final p = context.palette;
    return [
      if (realIndex != currentIndex && realIndex != currentIndex + 1)
        const PopupMenuItem(
          value: _QueueItemMenuAction.playNext,
          child: Row(
            children: [
              Icon(Icons.playlist_play_rounded, size: 17),
              SizedBox(width: 8),
              Text('Играть следующим'),
            ],
          ),
        ),
      if (realIndex > 0)
        const PopupMenuItem(
          value: _QueueItemMenuAction.moveUp,
          child: Row(
            children: [
              Icon(Icons.arrow_upward_rounded, size: 16),
              SizedBox(width: 8),
              Text('Вверх'),
            ],
          ),
        ),
      if (realIndex < totalLength - 1)
        const PopupMenuItem(
          value: _QueueItemMenuAction.moveDown,
          child: Row(
            children: [
              Icon(Icons.arrow_downward_rounded, size: 16),
              SizedBox(width: 8),
              Text('Вниз'),
            ],
          ),
        ),
      const PopupMenuItem(
        value: _QueueItemMenuAction.addToPlaylist,
        child: Row(
          children: [
            Icon(Icons.playlist_add, size: 16),
            SizedBox(width: 8),
            Text('В плейлист…'),
          ],
        ),
      ),
      PopupMenuItem(
        value: _QueueItemMenuAction.remove,
        child: Row(
          children: [
            Icon(Icons.close_rounded, size: 16, color: p.danger),
            const SizedBox(width: 8),
            Text('Удалить из очереди', style: TextStyle(color: p.danger)),
          ],
        ),
      ),
    ];
  }

  Future<void> _showContextMenu(
    Offset globalPosition,
    int realIndex,
    int currentIndex,
    int totalLength,
    QueueItem item,
    SonaAudioEngine audio,
    SonaController controller,
  ) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;
    final action = await showMenu<_QueueItemMenuAction>(
      context: context,
      position: RelativeRect.fromRect(
        globalPosition & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: _buildItemMenu(context, realIndex, currentIndex, totalLength),
    );
    if (action != null && mounted) {
      await _handleItemAction(action, realIndex, item, audio, controller);
    }
  }

  @override
  Widget build(BuildContext context) {
    final audio = ref.read(sonaServicesProvider).audio;
    final controller = ref.read(sonaControllerProvider.notifier);
    final p = context.palette;

    return ValueListenableBuilder<QueueState>(
      valueListenable: audio.queueState,
      builder: (context, qState, _) {
        final items = qState.items;
        final canSearch = items.length > 20;
        if (!canSearch && _showSearch) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            if (_showSearch || _searchQuery.isNotEmpty) {
              setState(() {
                _showSearch = false;
                _searchQuery = '';
              });
              _searchCtrl.clear();
            }
          });
        }

        // Remove stale selected IDs if queue changed externally
        if (_selectedItemIds.isNotEmpty) {
          final validIds = items.map((e) => e.queueItemId).toSet();
          final hasStale = _selectedItemIds.any((id) => !validIds.contains(id));
          if (hasStale) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              setState(() {
                _selectedItemIds.retainAll(validIds);
                if (_selectedItemIds.isEmpty) {
                  _selectionMode = false;
                }
              });
            });
          }
        }

        final q = _searchQuery.trim().toLowerCase();
        final isFiltering = q.isNotEmpty;
        final visibleIndices = isFiltering
            ? <int>[
                for (var i = 0; i < items.length; i++)
                  if (items[i].track.title.toLowerCase().contains(q) ||
                      items[i].track.artist.toLowerCase().contains(q) ||
                      items[i].track.album.toLowerCase().contains(q))
                    i,
              ]
            : null;
        final visibleCount = visibleIndices?.length ?? items.length;

        return Column(
          children: [
            // Header: title, count, duration, mode chip, quick actions
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 6, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Очередь',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: p.textPrimary,
                              ),
                            ),
                            Text(
                              items.isEmpty
                                  ? 'Пусто'
                                  : '${formatTrackCountRu(items.length)} • ${_formatTotalDurationRu(qState.totalDurationMs)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11, color: p.textSecondary),
                            ),
                          ],
                        ),
                      ),
                      if (canSearch)
                        IconButton(
                          tooltip: 'Поиск в очереди',
                          visualDensity: VisualDensity.compact,
                          iconSize: 17,
                          icon: Icon(
                            _showSearch ? Icons.search_off_rounded : Icons.search_rounded,
                            color: _showSearch ? p.accent : p.textSecondary,
                          ),
                          onPressed: () {
                            setState(() {
                              _showSearch = !_showSearch;
                              if (!_showSearch) {
                                _searchQuery = '';
                                _searchCtrl.clear();
                              }
                            });
                          },
                        ),
                      IconButton(
                        tooltip: 'К текущему треку',
                        visualDensity: VisualDensity.compact,
                        iconSize: 17,
                        icon: Icon(Icons.my_location_rounded, color: p.textSecondary),
                        onPressed: qState.currentIndex >= 0 && !isFiltering
                            ? () => _scrollToCurrent(qState.currentIndex, items.length)
                            : null,
                      ),
                      IconButton(
                        tooltip: _selectionMode ? 'Завершить выбор' : 'Выбрать',
                        visualDensity: VisualDensity.compact,
                        iconSize: 17,
                        icon: Icon(
                          _selectionMode ? Icons.check_box_rounded : Icons.checklist_rounded,
                          color: _selectionMode ? p.accent : p.textSecondary,
                        ),
                        onPressed: items.isEmpty
                            ? null
                            : () {
                                setState(() {
                                  if (_selectionMode) {
                                    _selectionMode = false;
                                    _selectedItemIds.clear();
                                  } else {
                                    _selectionMode = true;
                                  }
                                });
                              },
                      ),
                      PopupMenuButton<_QueueHeaderAction>(
                        tooltip: 'Действия с очередью',
                        enabled: items.isNotEmpty,
                        iconSize: 18,
                        icon: Icon(Icons.more_vert, color: p.textSecondary),
                        onSelected: (a) => _handleHeaderAction(a, audio, controller),
                        itemBuilder: (_) => [
                          const PopupMenuItem(
                            value: _QueueHeaderAction.shuffleRemaining,
                            child: Row(
                              children: [
                                Icon(Icons.shuffle_rounded, size: 17),
                                SizedBox(width: 8),
                                Text('Перемешать далее'),
                              ],
                            ),
                          ),
                          const PopupMenuItem(
                            value: _QueueHeaderAction.removeDuplicates,
                            child: Row(
                              children: [
                                Icon(Icons.filter_none_rounded, size: 16),
                                SizedBox(width: 8),
                                Text('Убрать дубли'),
                              ],
                            ),
                          ),
                          const PopupMenuItem(
                            value: _QueueHeaderAction.savePlaylist,
                            child: Row(
                              children: [
                                Icon(Icons.playlist_add_check_rounded, size: 17),
                                SizedBox(width: 8),
                                Text('Сохранить как плейлист'),
                              ],
                            ),
                          ),
                          const PopupMenuDivider(),
                          const PopupMenuItem(
                            value: _QueueHeaderAction.clearUpcoming,
                            child: Row(
                              children: [
                                Icon(Icons.low_priority_rounded, size: 17),
                                SizedBox(width: 8),
                                Text('Очистить следующие'),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: _QueueHeaderAction.clearAll,
                            child: Row(
                              children: [
                                Icon(Icons.clear_all_rounded, size: 17, color: p.danger),
                                const SizedBox(width: 8),
                                Text('Очистить очередь', style: TextStyle(color: p.danger)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Flexible(
                        child: QueueModeSelectorChip(engine: audio, compact: !widget.isMobile),
                      ),
                      const Spacer(),
                      if (_selectionMode)
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: Size.zero,
                          ),
                          onPressed: () {
                            setState(() {
                              final allIds = items.map((e) => e.queueItemId).toSet();
                              if (_selectedItemIds.length == allIds.length) {
                                _selectedItemIds.clear();
                              } else {
                                _selectedItemIds
                                  ..clear()
                                  ..addAll(allIds);
                              }
                            });
                          },
                          child: Text(
                            _selectedItemIds.length == items.length ? 'Снять' : 'Все',
                            style: const TextStyle(fontSize: 11),
                          ),
                        ),
                    ],
                  ),
                  if (_showSearch) ...[
                    const SizedBox(height: 6),
                    TextField(
                      controller: _searchCtrl,
                      autofocus: true,
                      style: TextStyle(fontSize: 12, color: p.textPrimary),
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                        prefixIcon: Icon(Icons.search, size: 15, color: p.textSecondary),
                        hintText: 'Поиск в очереди...',
                        suffixIcon: _searchQuery.isNotEmpty
                            ? IconButton(
                                icon: Icon(Icons.close, size: 14, color: p.textSecondary),
                                visualDensity: VisualDensity.compact,
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _searchQuery = '');
                                },
                              )
                            : null,
                      ),
                      onChanged: (v) => setState(() => _searchQuery = v),
                    ),
                  ],
                ],
              ),
            ),
            if (_selectionMode && _selectedItemIds.isNotEmpty)
              Container(
                margin: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: p.surfaceHover,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: p.accent.withAlpha(110), width: 1),
                ),
                child: Wrap(
                  spacing: 4,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Выбрано: ${_selectedItemIds.length}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: p.textPrimary,
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: Size.zero,
                      ),
                      onPressed: () {
                        final idxs = <int>{
                          for (var i = 0; i < items.length; i++)
                            if (_selectedItemIds.contains(items[i].queueItemId)) i,
                        };
                        audio.moveManyToNext(idxs);
                        controller.showToast('Перемещено следующими: ${idxs.length}');
                        _exitSelection();
                      },
                      child: const Text('Следующими', style: TextStyle(fontSize: 11)),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: Size.zero,
                      ),
                      onPressed: () async {
                        final tracks = items
                            .where((e) => _selectedItemIds.contains(e.queueItemId))
                            .map((e) => e.track)
                            .toList(growable: false);
                        await showAddToPlaylistDialog(context, ref, tracks);
                        _exitSelection();
                      },
                      child: const Text('В плейлист', style: TextStyle(fontSize: 11)),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        foregroundColor: p.danger,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: Size.zero,
                      ),
                      onPressed: () {
                        final idxs = <int>{
                          for (var i = 0; i < items.length; i++)
                            if (_selectedItemIds.contains(items[i].queueItemId)) i,
                        };
                        final snap = audio.removeMany(idxs);
                        _showUndoFeedback(controller, 'Удалено из очереди: ${idxs.length}', snap);
                        _exitSelection();
                      },
                      child: const Text('Удалить', style: TextStyle(fontSize: 11)),
                    ),
                  ],
                ),
              ),
            Divider(color: p.border, height: 1),
            Expanded(
              child: items.isEmpty
                  ? Center(
                      child: Text(
                        'Очередь пуста',
                        style: TextStyle(fontSize: 12, color: p.textSecondary),
                      ),
                    )
                  : visibleCount == 0
                      ? Center(
                          child: Text(
                            'Ничего не найдено',
                            style: TextStyle(fontSize: 12, color: p.textSecondary),
                          ),
                        )
                      : isFiltering
                          ? ListView.builder(
                              controller: _scrollController,
                              itemCount: visibleCount,
                              itemExtent: _kItemExtent,
                              itemBuilder: (ctx, vi) {
                                final realIdx = visibleIndices![vi];
                                final item = items[realIdx];
                                final isCur = realIdx == qState.currentIndex;
                                return _QueueRow(
                                  key: ValueKey('qf_${item.queueItemId}'),
                                  item: item,
                                  realIndex: realIdx,
                                  dragIndex: null,
                                  isCurrent: isCur,
                                  isSelected: _selectedItemIds.contains(item.queueItemId),
                                  selectionMode: _selectionMode,
                                  isMobile: widget.isMobile,
                                  isPlayingListenable: audio.isPlaying,
                                  onTap: () {
                                    if (_selectionMode) {
                                      _toggleSelected(item.queueItemId);
                                    } else {
                                      unawaited(audio.jumpToIndex(realIdx));
                                    }
                                  },
                                  onLongPress: () => _toggleSelected(item.queueItemId),
                                  onToggleSelect: () => _toggleSelected(item.queueItemId),
                                  onRemove: () {
                                    final snap = audio.removeAt(realIdx);
                                    _showUndoFeedback(
                                      controller,
                                      'Удалено: ${item.track.title}',
                                      snap,
                                    );
                                  },
                                  onMenuSelected: (a) => unawaited(
                                    _handleItemAction(a, realIdx, item, audio, controller),
                                  ),
                                  menuBuilder: (c) =>
                                      _buildItemMenu(c, realIdx, qState.currentIndex, items.length),
                                  onSecondaryTapDown: widget.isMobile
                                      ? null
                                      : (d) => unawaited(_showContextMenu(
                                            d.globalPosition,
                                            realIdx,
                                            qState.currentIndex,
                                            items.length,
                                            item,
                                            audio,
                                            controller,
                                          )),
                                );
                              },
                            )
                          : ReorderableListView.builder(
                              scrollController: _scrollController,
                              itemCount: items.length,
                              itemExtent: _kItemExtent,
                              buildDefaultDragHandles: false,
                              onReorder: audio.reorderQueue,
                              proxyDecorator: (child, index, animation) {
                                return Material(
                                  color: Colors.transparent,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: p.surface,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: p.accent, width: 1.5),
                                    ),
                                    child: child,
                                  ),
                                );
                              },
                              itemBuilder: (ctx, i) {
                                final item = items[i];
                                final isCur = i == qState.currentIndex;
                                final row = _QueueRow(
                                  key: ValueKey(item.queueItemId),
                                  item: item,
                                  realIndex: i,
                                  dragIndex: _selectionMode ? null : i,
                                  isCurrent: isCur,
                                  isSelected: _selectedItemIds.contains(item.queueItemId),
                                  selectionMode: _selectionMode,
                                  isMobile: widget.isMobile,
                                  isPlayingListenable: audio.isPlaying,
                                  onTap: () {
                                    if (_selectionMode) {
                                      _toggleSelected(item.queueItemId);
                                    } else {
                                      unawaited(audio.jumpToIndex(i));
                                    }
                                  },
                                  onLongPress: () => _toggleSelected(item.queueItemId),
                                  onToggleSelect: () => _toggleSelected(item.queueItemId),
                                  onRemove: () {
                                    final snap = audio.removeAt(i);
                                    _showUndoFeedback(
                                      controller,
                                      'Удалено: ${item.track.title}',
                                      snap,
                                    );
                                  },
                                  onMenuSelected: (a) => unawaited(
                                    _handleItemAction(a, i, item, audio, controller),
                                  ),
                                  menuBuilder: (c) =>
                                      _buildItemMenu(c, i, qState.currentIndex, items.length),
                                  onSecondaryTapDown: widget.isMobile
                                      ? null
                                      : (d) => unawaited(_showContextMenu(
                                            d.globalPosition,
                                            i,
                                            qState.currentIndex,
                                            items.length,
                                            item,
                                            audio,
                                            controller,
                                          )),
                                );

                                if (widget.isMobile && !_selectionMode) {
                                  return Dismissible(
                                    key: ValueKey(item.queueItemId),
                                    direction: DismissDirection.endToStart,
                                    background: Container(
                                      alignment: Alignment.centerRight,
                                      padding: const EdgeInsets.only(right: 18),
                                      color: p.danger.withAlpha(40),
                                      child: Icon(Icons.delete_outline, color: p.danger, size: 20),
                                    ),
                                    onDismissed: (_) {
                                      final snap = audio.removeAt(i);
                                      _showUndoFeedback(
                                        controller,
                                        'Удалено: ${item.track.title}',
                                        snap,
                                      );
                                    },
                                    child: row,
                                  );
                                }
                                return row;
                              },
                            ),
            ),
          ],
        );
      },
    );
  }
}

class _QueueRow extends StatefulWidget {
  const _QueueRow({
    super.key,
    required this.item,
    required this.realIndex,
    required this.dragIndex,
    required this.isCurrent,
    required this.isSelected,
    required this.selectionMode,
    required this.isMobile,
    required this.isPlayingListenable,
    required this.onTap,
    required this.onLongPress,
    required this.onToggleSelect,
    required this.onRemove,
    required this.onMenuSelected,
    required this.menuBuilder,
    this.onSecondaryTapDown,
  });

  final QueueItem item;
  final int realIndex;
  final int? dragIndex;
  final bool isCurrent;
  final bool isSelected;
  final bool selectionMode;
  final bool isMobile;
  final ValueNotifier<bool> isPlayingListenable;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onToggleSelect;
  final VoidCallback onRemove;
  final ValueChanged<_QueueItemMenuAction> onMenuSelected;
  final PopupMenuItemBuilder<_QueueItemMenuAction> menuBuilder;
  final GestureTapDownCallback? onSecondaryTapDown;

  @override
  State<_QueueRow> createState() => _QueueRowState();
}

class _QueueRowState extends State<_QueueRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = widget.item.track;
    final bg = widget.isSelected
        ? p.accent.withAlpha(24)
        : widget.isCurrent
            ? p.surfaceHover
            : Colors.transparent;

    return MouseRegion(
      onEnter: widget.isMobile ? null : (_) => setState(() => _hovered = true),
      onExit: widget.isMobile ? null : (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onSecondaryTapDown: widget.onSecondaryTapDown,
        child: InkWell(
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          child: Container(
            height: 56,
            padding: const EdgeInsets.only(left: 6, right: 2),
            decoration: BoxDecoration(
              color: bg,
              border: Border(
                bottom: BorderSide(color: p.border.withAlpha(80), width: 1),
              ),
            ),
            child: Row(
              children: [
                if (widget.selectionMode)
                  SizedBox(
                    width: 28,
                    child: Checkbox(
                      value: widget.isSelected,
                      onChanged: (_) => widget.onToggleSelect(),
                      visualDensity: VisualDensity.compact,
                    ),
                  )
                else if (widget.dragIndex != null)
                  ReorderableDragStartListener(
                    index: widget.dragIndex!,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
                      child: Icon(
                        Icons.drag_handle_rounded,
                        size: 18,
                        color: widget.isCurrent ? p.accent : p.textSecondary.withAlpha(160),
                      ),
                    ),
                  )
                else
                  const SizedBox(width: 8),
                Stack(
                  alignment: Alignment.center,
                  children: [
                    SonaArtwork(url: t.effectiveArtworkUrl, size: 36, borderRadius: 4),
                    if (widget.isCurrent)
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: Colors.black.withAlpha(135),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        alignment: Alignment.center,
                        child: ValueListenableBuilder<bool>(
                          valueListenable: widget.isPlayingListenable,
                          builder: (_, playing, _) => Icon(
                            playing ? Icons.equalizer_rounded : Icons.pause_rounded,
                            size: 17,
                            color: p.accent,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: widget.isCurrent ? FontWeight.w600 : FontWeight.w400,
                          color: widget.isCurrent ? p.accent : p.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        t.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: p.textSecondary),
                      ),
                    ],
                  ),
                ),
                if (!widget.isMobile && _hovered && !widget.selectionMode)
                  IconButton(
                    tooltip: 'Удалить из очереди',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                    padding: EdgeInsets.zero,
                    icon: Icon(Icons.close_rounded, size: 15, color: p.textSecondary),
                    onPressed: widget.onRemove,
                  )
                else if (widget.isMobile || !_hovered)
                  Padding(
                    padding: const EdgeInsets.only(right: 2),
                    child: Text(
                      t.durationLabel,
                      style: TextStyle(fontSize: 10, color: p.textSecondary),
                    ),
                  ),
                if (!widget.selectionMode)
                  PopupMenuButton<_QueueItemMenuAction>(
                    tooltip: 'Действия',
                    iconSize: 16,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 190),
                    style: IconButton.styleFrom(
                      minimumSize: const Size(26, 28),
                      padding: EdgeInsets.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: Icon(Icons.more_vert, size: 16, color: p.textSecondary),
                    onSelected: widget.onMenuSelected,
                    itemBuilder: widget.menuBuilder,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
