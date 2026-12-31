import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/shared/widgets/sona_artwork.dart';
import 'package:sona/shared/widgets/studio_badges.dart';
import 'package:sona/shared/widgets/track_context_menu.dart';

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
    final albums = state.searchResults.albums;
    final artists = state.searchResults.artists;
    final playlists = state.searchResults.playlists;
    final topTrack = tracks.isNotEmpty ? tracks.first : null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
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
              DropdownButton<SearchSourceFilter>(
                value: state.searchSourceFilter,
                underline: const SizedBox.shrink(),
                dropdownColor: p.surface,
                style: TextStyle(fontSize: 12, color: p.textPrimary),
                items: const [
                  DropdownMenuItem(value: SearchSourceFilter.all, child: Text('Все')),
                  DropdownMenuItem(value: SearchSourceFilter.youtubeMusic, child: Text('YouTube Music')),
                  DropdownMenuItem(value: SearchSourceFilter.youtubeVideos, child: Text('YouTube (ремиксы)')),
                  DropdownMenuItem(value: SearchSourceFilter.soundcloud, child: Text('SoundCloud')),
                  DropdownMenuItem(value: SearchSourceFilter.audius, child: Text('Audius')),
                  DropdownMenuItem(value: SearchSourceFilter.local, child: Text('Локальные')),
                ],
                onChanged: (v) {
                  if (v != null) controller.setSearchSourceFilter(v);
                },
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (state.isSearching)
            const Expanded(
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
              child: switch (_activeTab) {
                2 => _buildAlbumsGrid(albums, controller, p),
                3 => _buildArtistsGrid(artists, controller, p),
                4 => _buildPlaylistsList(playlists, controller, p),
                1 || 5 => _buildTracksList(tracks, controller, p),
                _ => _buildAllTab(
                    context,
                    tracks: tracks,
                    albums: albums,
                    artists: artists,
                    playlists: playlists,
                    topTrack: topTrack,
                    controller: controller,
                    onQueue: audio.addToQueue,
                    p: p,
                  ),
              },
            ),
        ],
      ),
    );
  }

  Widget _buildAllTab(
    BuildContext context, {
    required List<SonaTrack> tracks,
    required List<SonaAlbum> albums,
    required List<SonaArtist> artists,
    required List<SonaRemotePlaylist> playlists,
    required SonaTrack? topTrack,
    required SonaController controller,
    required ValueChanged<SonaTrack> onQueue,
    required SonaPalette p,
  }) {
    return ListView(
      children: [
        if (topTrack != null) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 310,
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
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            style: FilledButton.styleFrom(backgroundColor: p.accent),
                            onPressed: () => controller.playTrack(topTrack, queue: tracks, queueIndex: 0),
                            icon: const Icon(Icons.play_arrow, size: 16),
                            label: const Text('Играть'),
                          ),
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(color: p.border),
                              foregroundColor: p.textPrimary,
                            ),
                            onPressed: () => controller.downloadAlbumForTrack(topTrack),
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
                    children: [
                      for (var i = 0; i < tracks.length && i < 6; i++)
                        Builder(builder: (_) {
                          final t = tracks[i];
                          return GestureDetector(
                            onSecondaryTapDown: (d) =>
                                showTrackContextMenu(context, ref, d.globalPosition, t),
                            child: ListTile(
                              dense: true,
                              onTap: () => controller.playTrack(t, queue: tracks, queueIndex: i),
                              leading: SonaArtwork(url: t.artworkUrl, size: 36, borderRadius: 4),
                              title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  FormatBadge(label: t.sourceTag),
                                  const SizedBox(width: 4),
                                  FormatBadge(label: t.formatBadge),
                                  const SizedBox(width: 4),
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
                                    icon: Icon(
                                      t.isFavorite ? Icons.favorite : Icons.favorite_border,
                                      size: 16,
                                      color: t.isFavorite ? p.accent : p.textSecondary,
                                    ),
                                    onPressed: () => controller.toggleFavorite(t),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  TrackMoreButton(track: t),
                                ],
                              ),
                            ),
                          );
                        }),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
        ],
        if (albums.isNotEmpty) ...[
          Text('Альбомы', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 10),
          SizedBox(
            height: 178,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: albums.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (_, i) => _albumCard(albums[i], controller, p),
            ),
          ),
          const SizedBox(height: 20),
        ],
        if (artists.isNotEmpty) ...[
          Text('Исполнители', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 10),
          SizedBox(
            height: 136,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: artists.length,
              separatorBuilder: (_, _) => const SizedBox(width: 14),
              itemBuilder: (_, i) => _artistCard(artists[i], controller, p),
            ),
          ),
          const SizedBox(height: 20),
        ],
        if (playlists.isNotEmpty) ...[
          Text('Плейлисты', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          ...playlists.take(6).map((pl) => _playlistTile(pl, controller, p)),
        ],
      ],
    );
  }

  Widget _buildTracksList(List<SonaTrack> tracks, SonaController controller, SonaPalette p) {
    if (tracks.isEmpty) {
      return Center(child: Text('Треки не найдены', style: TextStyle(fontSize: 13, color: p.textSecondary)));
    }
    return ListView.builder(
      itemCount: tracks.length,
      itemBuilder: (ctx, i) {
        final t = tracks[i];
        return GestureDetector(
          onSecondaryTapDown: (d) => showTrackContextMenu(ctx, ref, d.globalPosition, t),
          child: ListTile(
            dense: true,
            onTap: () => controller.playTrack(t, queue: tracks, queueIndex: i),
            leading: SonaArtwork(url: t.artworkUrl, size: 36, borderRadius: 4),
            title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text('${t.artist} • ${t.album}', maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FormatBadge(label: t.sourceTag),
                const SizedBox(width: 4),
                FormatBadge(label: t.formatBadge),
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
                TrackMoreButton(track: t),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _albumCard(SonaAlbum al, SonaController controller, SonaPalette p) {
    return InkWell(
      onTap: () => controller.openAlbum(al),
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 132,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SonaArtwork(url: al.artworkUrl, size: 132, borderRadius: 6),
            const SizedBox(height: 6),
            Text(al.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
            Text(al.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: p.textSecondary)),
          ],
        ),
      ),
    );
  }

  Widget _artistCard(SonaArtist ar, SonaController controller, SonaPalette p) {
    return InkWell(
      onTap: () {
        widget.searchController.text = ar.name;
        controller.search(ar.name);
      },
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 104,
        child: Column(
          children: [
            ClipOval(child: SonaArtwork(url: ar.artworkUrl, size: 84, borderRadius: 42)),
            const SizedBox(height: 6),
            Text(
              ar.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
            ),
            if (ar.subtitle != null)
              Text(
                ar.subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10, color: p.textSecondary),
              ),
          ],
        ),
      ),
    );
  }

  Widget _playlistTile(SonaRemotePlaylist pl, SonaController controller, SonaPalette p) {
    return ListTile(
      dense: true,
      leading: pl.artworkUrl != null
          ? SonaArtwork(url: pl.artworkUrl, size: 40, borderRadius: 6)
          : Container(
              width: 40,
              height: 40,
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
          controller.openPlaylist(pl.id);
        } else {
          controller.openAlbum(SonaAlbum(
            id: pl.id,
            title: pl.title,
            artist: pl.subtitle ?? 'Плейлист',
            artworkUrl: pl.artworkUrl,
            isPlaylist: true,
          ));
        }
      },
    );
  }

  Widget _buildAlbumsGrid(List<SonaAlbum> albums, SonaController controller, SonaPalette p) {
    if (albums.isEmpty) {
      return Center(child: Text('Альбомы не найдены', style: TextStyle(fontSize: 13, color: p.textSecondary)));
    }
    return GridView.builder(
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 170,
        childAspectRatio: 0.78,
        crossAxisSpacing: 14,
        mainAxisSpacing: 14,
      ),
      itemCount: albums.length,
      itemBuilder: (_, i) => _albumCard(albums[i], controller, p),
    );
  }

  Widget _buildArtistsGrid(List<SonaArtist> artists, SonaController controller, SonaPalette p) {
    if (artists.isEmpty) {
      return Center(child: Text('Исполнители не найдены', style: TextStyle(fontSize: 13, color: p.textSecondary)));
    }
    return GridView.builder(
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 140,
        childAspectRatio: 0.85,
        crossAxisSpacing: 14,
        mainAxisSpacing: 14,
      ),
      itemCount: artists.length,
      itemBuilder: (_, i) => _artistCard(artists[i], controller, p),
    );
  }

  Widget _buildPlaylistsList(List<SonaRemotePlaylist> playlists, SonaController controller, SonaPalette p) {
    if (playlists.isEmpty) {
      return Center(child: Text('Плейлисты не найдены', style: TextStyle(fontSize: 13, color: p.textSecondary)));
    }
    return ListView.builder(
      itemCount: playlists.length,
      itemBuilder: (_, i) => _playlistTile(playlists[i], controller, p),
    );
  }
}
