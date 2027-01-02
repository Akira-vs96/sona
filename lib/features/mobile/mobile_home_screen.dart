part of 'mobile_screens.dart';

class MobileHomeScreen extends ConsumerStatefulWidget {
  const MobileHomeScreen({super.key});

  @override
  ConsumerState<MobileHomeScreen> createState() => _MobileHomeScreenState();
}

class _MobileHomeScreenState extends ConsumerState<MobileHomeScreen> {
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
    final (tracks, recentlyPlayed, offlineMode, isAuth, remoteOffer) = ref.watch(
      sonaControllerProvider.select(
        (s) => (s.tracks, s.recentlyPlayed, s.offlineMode, s.sync.isAuthenticated, s.remotePlaybackOffer),
      ),
    );
    final controller = ref.read(sonaControllerProvider.notifier);
    final p = context.palette;
    final gridTracks = recentlyPlayed.isNotEmpty
        ? recentlyPlayed.take(4).toList()
        : tracks.take(4).toList();
    final recentList = tracks.take(20).toList();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            CircleAvatar(
              radius: 16,
              backgroundColor: p.surfaceHover,
              child: const Text('S', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Sona', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  StatusDotBadge(
                    label: isAuth ? 'Синхронизировано' : 'Локально',
                    isActive: isAuth && !offlineMode,
                  ),
                ],
              ),
            ),
            Text('Оффлайн', style: TextStyle(fontSize: 11, color: p.textSecondary)),
            Switch(value: offlineMode, onChanged: controller.setOfflineMode),
          ],
        ),
        const SizedBox(height: 18),
        const UpdateBanner(margin: EdgeInsets.only(bottom: 12)),
        if (remoteOffer != null) ...[
          StudioCard(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                SonaArtwork(url: remoteOffer.track.effectiveArtworkUrl, size: 40, borderRadius: 6),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        remoteOffer.deviceName.trim().isEmpty ||
                                remoteOffer.deviceName == 'Другое устройство' ||
                                remoteOffer.deviceName == 'Sona Device'
                            ? 'С другого устройства'
                            : 'С ${remoteOffer.deviceName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: p.accent),
                      ),
                      Text(
                        remoteOffer.track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Продолжить',
                  icon: Icon(Icons.play_arrow, color: p.accent),
                  onPressed: controller.resumeFromRemoteDevice,
                ),
                IconButton(
                  tooltip: 'Скрыть',
                  icon: Icon(Icons.close, size: 16, color: p.textSecondary),
                  onPressed: controller.dismissRemotePlaybackOffer,
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],
        Row(
          children: [
            Expanded(
              child: Text('Продолжить прослушивание', style: Theme.of(context).textTheme.titleMedium),
            ),
            if (recentlyPlayed.isNotEmpty)
              TextButton(
                onPressed: () => showClearHistoryDialog(context, ref),
                child: Text('Очистить', style: TextStyle(fontSize: 12, color: p.textSecondary)),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (gridTracks.isNotEmpty)
          MultiSelectActionBar(
            selection: _historySel,
            allTracks: gridTracks,
            compact: true,
            deleteLabel: recentlyPlayed.isNotEmpty ? 'Убрать из истории' : 'Удалить из медиатеки',
            onDelete: (selected) => recentlyPlayed.isNotEmpty
                ? controller.removeTracksFromHistory(selected.map((t) => t.id).toList())
                : controller.deleteTracksFromLibrary(selected.map((t) => t.id).toList()),
          ),
        if (gridTracks.isEmpty)
          const EmptyStateView(
            icon: Icons.library_music_outlined,
            title: 'История пуста',
            subtitle: 'Добавьте треки в медиатеку или найдите их во вкладке «Поиск».',
          )
        else
          ListenableBuilder(
            listenable: _historySel,
            builder: (context, _) => GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
                childAspectRatio: 0.9,
              ),
              itemCount: gridTracks.length,
              itemBuilder: (_, i) {
                final t = gridTracks[i];
                final selected = _historySel.contains(t.id);
                return InkWell(
                  onTap: () => _historySel.isActive
                      ? _historySel.toggle(t.id)
                      : controller.playTrack(
                          t,
                          queue: recentlyPlayed.isNotEmpty ? recentlyPlayed : tracks,
                          queueIndex: i,
                        ),
                  onLongPress: () => _historySel.enterSelection(t.id),
                  borderRadius: BorderRadius.circular(8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            SonaArtwork(url: t.effectiveArtworkUrl, size: 160, borderRadius: 8),
                            if (_historySel.isActive)
                              Positioned(
                                top: 4,
                                left: 4,
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: Colors.black.withAlpha(165),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Checkbox(
                                    value: selected,
                                    onChanged: (_) => _historySel.toggle(t.id),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                                Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.textSecondary)),
                              ],
                            ),
                          ),
                          TrackMoreButton(
                            track: t,
                            isHistoryItem: recentlyPlayed.isNotEmpty,
                            iconSize: 15,
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        const SizedBox(height: 20),
        Text('Недавно добавленные', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        MultiSelectActionBar(
          selection: _recentSel,
          allTracks: recentList,
          compact: true,
          deleteLabel: 'Удалить из медиатеки',
          confirmDeleteTitle: 'Удалить треки?',
          confirmDeleteBody: 'Выбранные треки ({n} шт.) будут скрыты из медиатеки.',
          onDelete: (selected) =>
              controller.deleteTracksFromLibrary(selected.map((t) => t.id).toList()),
        ),
        ListenableBuilder(
          listenable: _recentSel,
          builder: (context, _) => Column(
            children: recentList.map((t) {
              final selected = _recentSel.contains(t.id);
              final tile = ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                selected: selected,
                onTap: () => _recentSel.isActive
                    ? _recentSel.toggle(t.id)
                    : controller.playTrack(t, queue: tracks),
                onLongPress: () => _recentSel.enterSelection(t.id),
                leading: _recentSel.isActive
                    ? Checkbox(
                        value: selected,
                        onChanged: (_) => _recentSel.toggle(t.id),
                        visualDensity: VisualDensity.compact,
                      )
                    : SonaArtwork(url: t.effectiveArtworkUrl, size: 42, borderRadius: 8),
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
                    TrackMoreButton(track: t, isHistoryItem: false),
                  ],
                ),
              );
              return tile;
            }).toList(),
          ),
        ),
      ],
    );
  }
}

