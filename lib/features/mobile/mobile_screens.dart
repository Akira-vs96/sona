import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sona/core/audio/stream_diagnostics_log.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/platform/android_media_store.dart';
import 'package:sona/core/platform/android_permissions.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/core/update/app_updater.dart';
import 'package:sona/core/utils/ru_plurals.dart';
import 'package:sona/shared/widgets/eq_panel.dart';
import 'package:sona/shared/widgets/multi_select_bar.dart';
import 'package:sona/shared/widgets/playlist_import_dialog.dart';
import 'package:sona/shared/widgets/sona_artwork.dart';
import 'package:sona/shared/widgets/studio_badges.dart';
import 'package:sona/shared/widgets/track_context_menu.dart';
import 'package:sona/shared/widgets/update_banner.dart';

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

class MobileSearchScreen extends ConsumerStatefulWidget {
  const MobileSearchScreen({super.key});

  @override
  ConsumerState<MobileSearchScreen> createState() => _MobileSearchScreenState();
}

class _MobileSearchScreenState extends ConsumerState<MobileSearchScreen> {
  final _ctrl = TextEditingController();
  final _focusNode = FocusNode();
  String _lastSyncedQuery = '';

  @override
  void dispose() {
    _ctrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(sonaControllerProvider);
    final controller = ref.read(sonaControllerProvider.notifier);
    final p = context.palette;
    if (state.searchQuery != _lastSyncedQuery) {
      _lastSyncedQuery = state.searchQuery;
      if (!_focusNode.hasFocus && _ctrl.text != state.searchQuery) {
        _ctrl.text = state.searchQuery;
      }
    }

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          TextField(
            controller: _ctrl,
            focusNode: _focusNode,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search, size: 18),
              hintText: 'Поиск треков и альбомов...',
              suffixIcon: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _ctrl,
                builder: (_, val, _) => val.text.isNotEmpty
                    ? IconButton(
                        icon: Icon(Icons.close, size: 18, color: p.textSecondary),
                        onPressed: () {
                          _ctrl.clear();
                          _lastSyncedQuery = '';
                          controller.clearSearch();
                        },
                      )
                    : const SizedBox.shrink(),
              ),
            ),
            onSubmitted: controller.search,
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final (f, label) in const [
                  (SearchSourceFilter.all, 'Все'),
                  (SearchSourceFilter.youtubeMusic, 'YouTube Music'),
                  (SearchSourceFilter.youtubeVideos, 'YouTube (ремиксы)'),
                  (SearchSourceFilter.soundcloud, 'SoundCloud'),
                  (SearchSourceFilter.audius, 'Audius'),
                  (SearchSourceFilter.local, 'Локальные'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(label, style: const TextStyle(fontSize: 12)),
                      selected: state.searchSourceFilter == f,
                      onSelected: (_) => controller.setSearchSourceFilter(f),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: state.isSearching
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : state.searchQuery.isEmpty
                    ? Center(
                        child: Text(
                          'Введите запрос для поиска треков, альбомов и исполнителей.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13, color: p.textSecondary),
                        ),
                      )
                    : state.searchResults.isEmpty
                        ? Center(
                            child: Text(
                              'Ничего не найдено по запросу «${state.searchQuery}»',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 13, color: p.textSecondary),
                            ),
                          )
                        : ListView(
                            children: [
                              if (state.searchResults.albums.isNotEmpty) ...[
                                Text('Альбомы', style: Theme.of(context).textTheme.titleSmall),
                                const SizedBox(height: 8),
                                SizedBox(
                                  height: 158,
                                  child: ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: state.searchResults.albums.length,
                                    separatorBuilder: (_, _) => const SizedBox(width: 10),
                                    itemBuilder: (_, i) {
                                      final al = state.searchResults.albums[i];
                                      return InkWell(
                                        onTap: () {
                                          controller.openAlbum(al, navigateDesktopRoute: false);
                                          Navigator.of(context).push(
                                            MaterialPageRoute<void>(
                                              builder: (_) => const MobileAlbumDetailScreen(),
                                            ),
                                          );
                                        },
                                        borderRadius: BorderRadius.circular(8),
                                        child: SizedBox(
                                          width: 112,
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              SonaArtwork(url: al.artworkUrl, size: 112, borderRadius: 6),
                                              const SizedBox(height: 5),
                                              Text(al.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                                              Text(al.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(fontSize: 10, color: p.textSecondary)),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                                const SizedBox(height: 14),
                              ],
                              if (state.searchResults.artists.isNotEmpty) ...[
                                Text('Исполнители', style: Theme.of(context).textTheme.titleSmall),
                                const SizedBox(height: 8),
                                SizedBox(
                                  height: 102,
                                  child: ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: state.searchResults.artists.length,
                                    separatorBuilder: (_, _) => const SizedBox(width: 12),
                                    itemBuilder: (_, i) {
                                      final ar = state.searchResults.artists[i];
                                      return InkWell(
                                        onTap: () {
                                          _ctrl.text = ar.name;
                                          controller.search(ar.name);
                                        },
                                        borderRadius: BorderRadius.circular(8),
                                        child: SizedBox(
                                          width: 78,
                                          child: Column(
                                            children: [
                                              ClipOval(
                                                child: SonaArtwork(url: ar.artworkUrl, size: 64, borderRadius: 32),
                                              ),
                                              const SizedBox(height: 5),
                                              Text(ar.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                                                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w500)),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                                const SizedBox(height: 12),
                              ],
                              if (state.searchResults.tracks.isNotEmpty) ...[
                                Text('Треки', style: Theme.of(context).textTheme.titleSmall),
                                const SizedBox(height: 4),
                                for (var i = 0; i < state.searchResults.tracks.length; i++)
                                  Builder(builder: (_) {
                                    final t = state.searchResults.tracks[i];
                                    return ListTile(
                                      contentPadding: EdgeInsets.zero,
                                      onTap: () => controller.playTrack(t, queue: state.searchResults.tracks, queueIndex: i),
                                      leading: SonaArtwork(url: t.effectiveArtworkUrl, size: 42, borderRadius: 6),
                                      title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                                      subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                                      trailing: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          FormatBadge(label: t.sourceTag),
                                          IconButton(
                                            icon: Icon(
                                              t.isFavorite ? Icons.favorite : Icons.favorite_border,
                                              size: 18,
                                              color: t.isFavorite ? p.accent : p.textSecondary,
                                            ),
                                            onPressed: () => controller.toggleFavorite(t),
                                          ),
                                          IconButton(
                                            icon: Icon(
                                              t.isOfflineAvailable ? Icons.check_circle : Icons.download_outlined,
                                              size: 18,
                                              color: t.isOfflineAvailable ? p.statusGreen : p.textSecondary,
                                            ),
                                            onPressed: () => controller.downloadTrack(t),
                                          ),
                                          TrackMoreButton(track: t),
                                        ],
                                      ),
                                    );
                                  }),
                              ],
                              if (state.searchResults.playlists.isNotEmpty) ...[
                                const SizedBox(height: 14),
                                Text('Плейлисты', style: Theme.of(context).textTheme.titleSmall),
                                const SizedBox(height: 6),
                                ...state.searchResults.playlists.map((pl) => ListTile(
                                      contentPadding: EdgeInsets.zero,
                                      leading: pl.artworkUrl != null
                                          ? SonaArtwork(url: pl.artworkUrl, size: 42, borderRadius: 6)
                                          : Container(
                                              width: 42,
                                              height: 42,
                                              decoration: BoxDecoration(
                                                color: p.surfaceHover,
                                                borderRadius: BorderRadius.circular(6),
                                                border: Border.all(color: p.border),
                                              ),
                                              child: Icon(Icons.queue_music, size: 18, color: p.accent),
                                            ),
                                      title: Text(pl.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                                      subtitle: Text(pl.subtitle ?? 'Плейлист', maxLines: 1, overflow: TextOverflow.ellipsis),
                                      trailing: pl.isLocal ? const StatusDotBadge(label: 'Локальный') : null,
                                      onTap: () {
                                        if (pl.isLocal) {
                                          controller.openPlaylist(pl.id, navigateDesktopRoute: false);
                                          Navigator.of(context).push(
                                            MaterialPageRoute<void>(
                                              builder: (_) => MobilePlaylistDetailScreen(playlistId: pl.id),
                                            ),
                                          );
                                        } else {
                                          controller.openAlbum(
                                            SonaAlbum(
                                              id: pl.id,
                                              title: pl.title,
                                              artist: pl.subtitle ?? 'Плейлист',
                                              artworkUrl: pl.artworkUrl,
                                              isPlaylist: true,
                                            ),
                                            navigateDesktopRoute: false,
                                          );
                                          Navigator.of(context).push(
                                            MaterialPageRoute<void>(
                                              builder: (_) => const MobileAlbumDetailScreen(),
                                            ),
                                          );
                                        }
                                      },
                                    )),
                              ],
                            ],
                          ),
          ),
        ],
      ),
    );
  }
}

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
          album?.title ?? (album?.isPlaylistCollection == true ? 'Плейлист' : 'Альбом'),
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

class MobileSettingsScreen extends ConsumerStatefulWidget {
  const MobileSettingsScreen({super.key});

  @override
  ConsumerState<MobileSettingsScreen> createState() => _MobileSettingsScreenState();
}

class _MobileSettingsScreenState extends ConsumerState<MobileSettingsScreen> {
  final _serverCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _serverCtrl.text = ref.read(sonaControllerProvider).sync.serverUrl;
  }

  @override
  void dispose() {
    _serverCtrl.dispose();
    _emailCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  IconData _platformIcon(String platform) {
    final lower = platform.toLowerCase();
    if (lower.contains('android')) return Icons.phone_android;
    if (lower.contains('ios')) return Icons.phone_iphone;
    return Icons.computer;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(sonaControllerProvider);
    final controller = ref.read(sonaControllerProvider.notifier);
    final audio = ref.read(sonaServicesProvider).audio;
    final p = context.palette;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        StudioCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Аккаунт и синхронизация', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              if (state.sync.isAuthenticated) ...[
                StatusDotBadge(
                  label: state.sync.isSyncing ? 'Синхронизация...' : 'Синхронизировано',
                  isActive: !state.offlineMode,
                ),
                const SizedBox(height: 6),
                Text(state.sync.email ?? '', style: TextStyle(fontSize: 13, color: p.textPrimary)),
                const SizedBox(height: 10),
                CloudQuotaBar(
                  quota: state.cloudQuota,
                  onRefresh: controller.refreshCloudQuota,
                  maxWidth: double.infinity,
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => showReclaimCloudDialog(context, ref),
                  icon: const Icon(Icons.cleaning_services_outlined, size: 15),
                  label: const Text('Освободить облако', style: TextStyle(fontSize: 12)),
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Авто-очистка облака после скачивания',
                    style: TextStyle(fontSize: 12),
                  ),
                  subtitle: Text(
                    'Удалять копию из R2 после оффлайн-скачивания на телефон (файл и обложка сохраняются)',
                    style: TextStyle(fontSize: 10, color: p.textSecondary),
                  ),
                  value: state.autoCleanupCloudAfterDownload,
                  onChanged: controller.setAutoCleanupCloudAfterDownload,
                ),
                const SizedBox(height: 10),
                if (state.sync.devices.isNotEmpty) ...[
                  ...state.sync.devices.map((d) {
                    final isCurrent = d.id == state.sync.currentDeviceId;
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(_platformIcon(d.platform), size: 18, color: isCurrent ? p.accent : p.textSecondary),
                      title: Text(d.deviceName, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                      subtitle: Text(isCurrent ? '${d.platform} • Это устройство' : d.platform,
                          style: TextStyle(fontSize: 10, color: p.textSecondary)),
                      trailing: isCurrent
                          ? null
                          : IconButton(
                              icon: Icon(Icons.close, size: 16, color: p.danger),
                              onPressed: () => controller.revokeDevice(d.id),
                            ),
                    );
                  }),
                  const SizedBox(height: 8),
                ],
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(backgroundColor: p.accent),
                        onPressed: state.sync.isSyncing ? null : controller.syncNow,
                        child: const Text('Синхронизировать сейчас'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(onPressed: controller.logout, child: const Text('Выйти')),
                  ],
                ),
              ] else ...[
                TextField(
                  controller: _serverCtrl,
                  decoration: const InputDecoration(labelText: 'URL сервера'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(labelText: 'Email'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _passCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Пароль'),
                ),
                if (state.sync.error != null) ...[
                  const SizedBox(height: 6),
                  Text(state.sync.error!, style: TextStyle(fontSize: 11, color: p.danger)),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(backgroundColor: p.accent),
                        onPressed: () => controller.login(
                          serverUrl: _serverCtrl.text,
                          email: _emailCtrl.text,
                          password: _passCtrl.text,
                        ),
                        child: const Text('Войти'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => controller.login(
                          serverUrl: _serverCtrl.text,
                          email: _emailCtrl.text,
                          password: _passCtrl.text,
                          register: true,
                        ),
                        child: const Text('Регистрация'),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        StudioCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Эквалайзер (5 полос)', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              EqualizerPanel(engine: audio, compactFiveBand: true),
            ],
          ),
        ),
        const SizedBox(height: 12),
        StudioCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Аудиодвижок', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              ValueListenableBuilder<StreamingQuality>(
                valueListenable: audio.streamingQuality,
                builder: (_, q, _) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Качество стриминга', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        for (final (val, label) in const [
                          (StreamingQuality.flac, 'Макс.'),
                          (StreamingQuality.kbps320, '320k'),
                          (StreamingQuality.kbps192, '192k'),
                        ])
                          Expanded(
                            child: Padding(
                              padding: EdgeInsets.only(right: val == StreamingQuality.kbps192 ? 0 : 6),
                              child: InkWell(
                                onTap: () => audio.setStreamingQuality(val),
                                borderRadius: BorderRadius.circular(6),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(vertical: 8),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: q == val ? p.surfaceHover : p.bg,
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: q == val ? p.accent : p.border, width: 1),
                                  ),
                                  child: Text(
                                    label,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: q == val ? FontWeight.w600 : FontWeight.w400,
                                      color: q == val ? p.textPrimary : p.textSecondary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder<bool>(
                valueListenable: audio.gaplessEnabled,
                builder: (_, g, _) => SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Gapless воспроизведение', style: TextStyle(fontSize: 13)),
                  value: g,
                  onChanged: audio.setGapless,
                ),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: audio.replayGainEnabled,
                builder: (_, rg, _) => SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('ReplayGain', style: TextStyle(fontSize: 13)),
                  value: rg,
                  onChanged: audio.setReplayGain,
                ),
              ),
              ValueListenableBuilder<double>(
                valueListenable: audio.crossfadeSeconds,
                builder: (_, cf, _) => Row(
                  children: [
                    Text('Плавный переход (Fade): ${cf.toStringAsFixed(1)} сек',
                        style: TextStyle(fontSize: 12, color: p.textSecondary)),
                    Expanded(
                      child: Slider(
                        min: 0,
                        max: 4,
                        divisions: 8,
                        value: cf.clamp(0.0, 4.0),
                        onChanged: audio.setCrossfade,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        StudioCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Оффлайн-кэш', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Text('${state.cacheUsedGb.toStringAsFixed(2)} / ${state.cacheLimitGb.toStringAsFixed(1)} ГБ'),
              const SizedBox(height: 6),
              LinearProgressIndicator(
                value: state.cacheLimitGb <= 0
                    ? 0.0
                    : (state.cacheUsedGb / state.cacheLimitGb).clamp(0.0, 1.0),
                backgroundColor: p.border,
                color: p.accent,
                minHeight: 3,
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Автокэш прослушанных', style: TextStyle(fontSize: 13)),
                value: state.autoCachePlayed,
                onChanged: controller.setAutoCache,
              ),
              Row(
                children: [
                  Text('Лимит: ${state.cacheLimitGb.toStringAsFixed(1)} ГБ',
                      style: TextStyle(fontSize: 12, color: p.textSecondary)),
                  Expanded(
                    child: Slider(
                      min: 0.5,
                      max: 32.0,
                      value: state.cacheLimitGb.clamp(0.5, 32.0),
                      onChanged: controller.setCacheLimitGb,
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: controller.clearCache,
                    icon: Icon(Icons.delete_sweep_outlined, size: 16, color: p.danger),
                    label: const Text('Очистить кэш'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => showClearHistoryDialog(context, ref),
                    icon: Icon(Icons.history_toggle_off, size: 16, color: p.textSecondary),
                    label: const Text('Очистить историю прослушивания'),
                  ),
                  OutlinedButton.icon(
                    onPressed: controller.cleanBrokenEntries,
                    icon: Icon(Icons.cleaning_services_outlined, size: 16, color: p.textSecondary),
                    label: const Text('Очистить битые записи'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        StudioCard(
          child: Row(
            children: [
              Icon(Icons.bedtime_outlined, size: 19, color: p.textSecondary),
              const SizedBox(width: 10),
              Expanded(
                child: ValueListenableBuilder(
                  valueListenable: audio.sleepTimer,
                  builder: (_, timer, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Таймер сна', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                      Text(
                        timer.isActive ? 'Выключить через ${timer.label}' : 'Выключен',
                        style: TextStyle(fontSize: 11, color: p.textSecondary),
                      ),
                    ],
                  ),
                ),
              ),
              ValueListenableBuilder(
                valueListenable: audio.sleepTimer,
                builder: (_, timer, _) => Switch(
                  value: timer.isActive,
                  onChanged: (on) => audio.setSleepTimer(on ? const Duration(minutes: 30) : null),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        StudioCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Тема оформления', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              Row(
                children: [
                  for (final (mode, label) in const [
                    (SonaThemeMode.dark, 'Тёмная'),
                    (SonaThemeMode.light, 'Светлая'),
                    (SonaThemeMode.system, 'Система'),
                  ])
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(right: mode == SonaThemeMode.system ? 0 : 6),
                        child: InkWell(
                          onTap: () => controller.setThemeMode(mode),
                          borderRadius: BorderRadius.circular(18),
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: state.themeMode == mode ? p.accent : p.surfaceHover,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Text(
                              label,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: state.themeMode == mode ? Colors.white : p.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        StudioCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.system_update_outlined, size: 18, color: p.accent),
                  const SizedBox(width: 8),
                  const Text('О приложении и обновления', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  const Spacer(),
                  Text('v$kSonaAppVersion', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                ],
              ),
              if (state.updateError != null) ...[
                const SizedBox(height: 8),
                Text(state.updateError!, style: TextStyle(fontSize: 12, color: p.danger)),
              ],
              if (state.availableUpdate != null) ...[
                const SizedBox(height: 8),
                Text(
                  'Доступна Sona ${state.availableUpdate!.tagName}',
                  style: TextStyle(fontSize: 12, color: p.statusGreen, fontWeight: FontWeight.w500),
                ),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: p.accent),
                    onPressed: state.isCheckingUpdate
                        ? null
                        : () => controller.checkForUpdates(manual: true),
                    icon: const Icon(Icons.refresh, size: 16),
                    label: Text(state.isCheckingUpdate ? 'Проверка…' : 'Проверить обновления'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      final report = StreamDiagnosticsLog.instance
                          .formatReport(appVersion: kSonaAppVersion);
                      final count = StreamDiagnosticsLog.instance.entries.length;
                      Clipboard.setData(ClipboardData(text: report));
                      controller.showToast(
                        'Лог потоков скопирован ($count записей)',
                        isSuccess: true,
                      );
                    },
                    icon: const Icon(Icons.bug_report_outlined, size: 16),
                    label: const Text('Скопировать лог потоков'),
                  ),
                  if (state.availableUpdate != null)
                    OutlinedButton.icon(
                      onPressed: () => showUpdateDialog(context, ref, state.availableUpdate!),
                      icon: const Icon(Icons.download_outlined, size: 16),
                      label: Text('Обновить ${state.availableUpdate!.tagName}'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () => ref.read(sonaServicesProvider).updater.openUrlInBrowser(
                          state.availableUpdate?.releaseUrl ?? kSonaLatestReleaseUrl,
                        ),
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: const Text('В браузере'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
