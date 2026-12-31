import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/shared/widgets/track_context_menu.dart';

/// Shared selection controller supporting Desktop checkboxes, `Ctrl+Click`,
/// `Shift+Click` range selection, `Esc` clear, and Mobile long-press selection.
class TrackSelectionController extends ChangeNotifier {
  final Set<String> _selectedIds = {};
  String? _anchorId;

  Set<String> get selectedIds => Set<String>.unmodifiable(_selectedIds);
  int get count => _selectedIds.length;
  bool get isActive => _selectedIds.isNotEmpty;

  bool contains(String trackId) => _selectedIds.contains(trackId);

  void toggle(String trackId) {
    if (_selectedIds.contains(trackId)) {
      _selectedIds.remove(trackId);
    } else {
      _selectedIds.add(trackId);
    }
    _anchorId = trackId;
    notifyListeners();
  }

  void enterSelection(String trackId) {
    _selectedIds.add(trackId);
    _anchorId = trackId;
    notifyListeners();
  }

  void selectRange(List<SonaTrack> ordered, String targetId) {
    final targetIdx = ordered.indexWhere((t) => t.id == targetId);
    if (targetIdx < 0) return;
    final anchorIdx = _anchorId != null ? ordered.indexWhere((t) => t.id == _anchorId) : -1;
    if (anchorIdx < 0) {
      _selectedIds.add(targetId);
      _anchorId = targetId;
      notifyListeners();
      return;
    }
    final start = anchorIdx < targetIdx ? anchorIdx : targetIdx;
    final end = anchorIdx < targetIdx ? targetIdx : anchorIdx;
    for (var i = start; i <= end; i++) {
      _selectedIds.add(ordered[i].id);
    }
    notifyListeners();
  }

  void selectAll(List<SonaTrack> ordered) {
    _selectedIds
      ..clear()
      ..addAll(ordered.map((t) => t.id));
    if (ordered.isNotEmpty) {
      _anchorId = ordered.first.id;
    }
    notifyListeners();
  }

  void toggleSelectAll(List<SonaTrack> ordered) {
    if (ordered.isEmpty) return;
    final allSelected = ordered.every((t) => _selectedIds.contains(t.id));
    if (allSelected) {
      clear();
    } else {
      selectAll(ordered);
    }
  }

  void clear() {
    if (_selectedIds.isEmpty && _anchorId == null) return;
    _selectedIds.clear();
    _anchorId = null;
    notifyListeners();
  }

  List<SonaTrack> selectedFrom(List<SonaTrack> source) {
    if (_selectedIds.isEmpty) return const [];
    final seen = <String>{};
    final out = <SonaTrack>[];
    for (final t in source) {
      if (_selectedIds.contains(t.id) && seen.add(t.id)) {
        out.add(t);
      }
    }
    return out;
  }

  void handleDesktopTap(
    List<SonaTrack> ordered,
    SonaTrack track,
    VoidCallback onNormalTap,
  ) {
    final kb = HardwareKeyboard.instance;
    final isShift = kb.isShiftPressed;
    final isCtrl = kb.isControlPressed || kb.isMetaPressed;
    if (isShift) {
      selectRange(ordered, track.id);
    } else if (isCtrl || isActive) {
      toggle(track.id);
    } else {
      onNormalTap();
    }
  }
}

/// Wraps a screen so pressing `Esc` clears active track selection on Desktop.
class EscapeClearSelection extends StatelessWidget {
  const EscapeClearSelection({
    super.key,
    required this.onClear,
    required this.child,
  });

  final VoidCallback onClear;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): onClear,
      },
      child: Focus(
        autofocus: false,
        canRequestFocus: true,
        child: child,
      ),
    );
  }
}

/// Unified batch action bar (`Выбрано: N`) used across Desktop and Mobile screens.
class MultiSelectActionBar extends ConsumerWidget {
  const MultiSelectActionBar({
    super.key,
    required this.selection,
    required this.allTracks,
    required this.deleteLabel,
    required this.onDelete,
    this.confirmDeleteTitle = 'Удалить выбранные треки?',
    this.confirmDeleteBody,
    this.compact = false,
  });

  final TrackSelectionController selection;
  final List<SonaTrack> allTracks;
  final String deleteLabel;
  final Future<void> Function(List<SonaTrack> selected) onDelete;
  final String confirmDeleteTitle;
  final String? confirmDeleteBody;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListenableBuilder(
      listenable: selection,
      builder: (context, _) {
        final selected = selection.selectedFrom(allTracks);
        if (selected.isEmpty) return const SizedBox.shrink();

        final p = context.palette;
        final controller = ref.read(sonaControllerProvider.notifier);
        final services = ref.read(sonaServicesProvider);
        final allSelected = allTracks.isNotEmpty && allTracks.every((t) => selection.contains(t.id));
        final hasLocalUploadable = selected.any((t) => t.hasLocalFile && !t.cloudSynced);

        return Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 12, vertical: compact ? 6 : 8),
          decoration: BoxDecoration(
            color: p.surfaceHover,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: p.accent.withAlpha(110), width: 1),
          ),
          child: Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Выбрано: ${selected.length}',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.textPrimary),
              ),
              TextButton(
                onPressed: () => selection.toggleSelectAll(allTracks),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: Text(allSelected ? 'Снять всё' : 'Выбрать все', style: const TextStyle(fontSize: 12)),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: p.danger,
                ),
                onPressed: () async {
                  if (confirmDeleteBody != null) {
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: Text(confirmDeleteTitle, style: const TextStyle(fontSize: 15)),
                        content: Text(confirmDeleteBody!.replaceAll('{n}', '${selected.length}')),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('Отмена'),
                          ),
                          FilledButton(
                            style: FilledButton.styleFrom(backgroundColor: ctx.palette.danger),
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('Удалить'),
                          ),
                        ],
                      ),
                    );
                    if (confirmed != true) return;
                  }
                  selection.clear();
                  await onDelete(selected);
                },
                icon: Icon(Icons.delete_outline, size: 15, color: p.danger),
                label: Text(deleteLabel, style: const TextStyle(fontSize: 12)),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: () async {
                  await showAddToPlaylistDialog(context, ref, selected);
                  selection.clear();
                },
                icon: const Icon(Icons.playlist_add, size: 15),
                label: const Text('В плейлист…', style: TextStyle(fontSize: 12)),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: () {
                  services.audio.addNext(selected);
                  controller.showToast('Сыграет следующими: ${selected.length}');
                  selection.clear();
                },
                icon: const Icon(Icons.playlist_play_rounded, size: 16),
                label: const Text('Играть следующими', style: TextStyle(fontSize: 12)),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: () {
                  services.audio.addToEnd(selected);
                  controller.showToast('Добавлено в очередь: ${selected.length}');
                  selection.clear();
                },
                icon: const Icon(Icons.queue_music, size: 15),
                label: const Text('В очередь', style: TextStyle(fontSize: 12)),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: () async {
                  selection.clear();
                  await controller.downloadTracks(selected);
                },
                icon: const Icon(Icons.download_outlined, size: 15),
                label: const Text('Скачать оффлайн', style: TextStyle(fontSize: 12)),
              ),
              if (hasLocalUploadable)
                TextButton.icon(
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: () async {
                    selection.clear();
                    await controller.uploadTracksToCloud(selected);
                  },
                  icon: const Icon(Icons.cloud_upload_outlined, size: 15),
                  label: const Text('В облако (R2)', style: TextStyle(fontSize: 12)),
                ),
              IconButton(
                tooltip: 'Сбросить выделение (Esc)',
                icon: Icon(Icons.close, size: 16, color: p.textSecondary),
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                padding: EdgeInsets.zero,
                onPressed: selection.clear,
              ),
            ],
          ),
        );
      },
    );
  }
}
