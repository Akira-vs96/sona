part of 'mobile_screens.dart';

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

