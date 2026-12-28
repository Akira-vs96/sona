import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sona/core/audio/desktop_tray_service.dart';
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/linux_mpris_service.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/audio/sona_audio_handler.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/rust/sona_rust_bridge.dart';
import 'package:sona/core/sources/download_manager.dart';
import 'package:sona/core/sources/innertube_music_source.dart';
import 'package:sona/core/sources/lrclib_lyrics_service.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sync/sync_service.dart';
import 'package:uuid/uuid.dart';

enum DesktopRoute { home, search, library, offline, folders, settings, nowPlaying }

enum MobileTab { home, search, library, settings }

class SonaAppState {
  const SonaAppState({
    this.isInitialized = false,
    this.themeMode = SonaThemeMode.dark,
    this.offlineMode = false,
    this.autoCachePlayed = false,
    this.cacheLimitGb = 4.0,
    this.cachedBytes = 0,
    this.cachePath = '',
    this.minimizeToTray = true,
    this.tracks = const [],
    this.recentlyPlayed = const [],
    this.playlists = const [],
    this.localFolders = const [],
    this.searchQuery = '',
    this.sourceFilter = SourceFilter.all,
    this.isSearching = false,
    this.searchResults = const SearchResults(),
    this.selectedPlaylistId,
    this.desktopRoute = DesktopRoute.home,
    this.navHistory = const [DesktopRoute.home],
    this.navIndex = 0,
    this.mobileTab = MobileTab.home,
    this.sync = const SyncState(),
    this.lyrics = const LyricsResult(),
    this.isLoadingLyrics = false,
    this.statusMessage,
  });

  final bool isInitialized;
  final SonaThemeMode themeMode;
  final bool offlineMode;
  final bool autoCachePlayed;
  final double cacheLimitGb;
  final int cachedBytes;
  final String cachePath;
  final bool minimizeToTray;
  final List<SonaTrack> tracks;
  final List<SonaTrack> recentlyPlayed;
  final List<SonaPlaylist> playlists;
  final List<LocalFolderInfo> localFolders;
  final String searchQuery;
  final SourceFilter sourceFilter;
  final bool isSearching;
  final SearchResults searchResults;
  final String? selectedPlaylistId;
  final DesktopRoute desktopRoute;
  final List<DesktopRoute> navHistory;
  final int navIndex;
  final MobileTab mobileTab;
  final SyncState sync;
  final LyricsResult lyrics;
  final bool isLoadingLyrics;
  final String? statusMessage;

  ThemeMode get flutterThemeMode => switch (themeMode) {
        SonaThemeMode.dark => ThemeMode.dark,
        SonaThemeMode.light => ThemeMode.light,
        SonaThemeMode.system => ThemeMode.system,
      };

  List<SonaTrack> get downloadedTracks =>
      tracks.where((t) => t.isOfflineAvailable).toList(growable: false);

  bool get canGoBack => navIndex > 0;
  bool get canGoForward => navIndex < navHistory.length - 1;

  double get cacheUsedGb => cachedBytes / (1024 * 1024 * 1024);

  SonaAppState copyWith({
    bool? isInitialized,
    SonaThemeMode? themeMode,
    bool? offlineMode,
    bool? autoCachePlayed,
    double? cacheLimitGb,
    int? cachedBytes,
    String? cachePath,
    bool? minimizeToTray,
    List<SonaTrack>? tracks,
    List<SonaTrack>? recentlyPlayed,
    List<SonaPlaylist>? playlists,
    List<LocalFolderInfo>? localFolders,
    String? searchQuery,
    SourceFilter? sourceFilter,
    bool? isSearching,
    SearchResults? searchResults,
    String? selectedPlaylistId,
    DesktopRoute? desktopRoute,
    List<DesktopRoute>? navHistory,
    int? navIndex,
    MobileTab? mobileTab,
    SyncState? sync,
    LyricsResult? lyrics,
    bool? isLoadingLyrics,
    String? statusMessage,
  }) {
    return SonaAppState(
      isInitialized: isInitialized ?? this.isInitialized,
      themeMode: themeMode ?? this.themeMode,
      offlineMode: offlineMode ?? this.offlineMode,
      autoCachePlayed: autoCachePlayed ?? this.autoCachePlayed,
      cacheLimitGb: cacheLimitGb ?? this.cacheLimitGb,
      cachedBytes: cachedBytes ?? this.cachedBytes,
      cachePath: cachePath ?? this.cachePath,
      minimizeToTray: minimizeToTray ?? this.minimizeToTray,
      tracks: tracks ?? this.tracks,
      recentlyPlayed: recentlyPlayed ?? this.recentlyPlayed,
      playlists: playlists ?? this.playlists,
      localFolders: localFolders ?? this.localFolders,
      searchQuery: searchQuery ?? this.searchQuery,
      sourceFilter: sourceFilter ?? this.sourceFilter,
      isSearching: isSearching ?? this.isSearching,
      searchResults: searchResults ?? this.searchResults,
      selectedPlaylistId: selectedPlaylistId ?? this.selectedPlaylistId,
      desktopRoute: desktopRoute ?? this.desktopRoute,
      navHistory: navHistory ?? this.navHistory,
      navIndex: navIndex ?? this.navIndex,
      mobileTab: mobileTab ?? this.mobileTab,
      sync: sync ?? this.sync,
      lyrics: lyrics ?? this.lyrics,
      isLoadingLyrics: isLoadingLyrics ?? this.isLoadingLyrics,
      statusMessage: statusMessage,
    );
  }
}

class SonaServices {
  SonaServices({
    required this.db,
    required this.musicSource,
    required this.lyricsService,
    required this.lifecycle,
    required this.audio,
    required this.downloads,
    required this.sync,
    this.tray,
    this.mpris,
  });

  final SonaDatabase db;
  final MusicSource musicSource;
  final LrclibLyricsService lyricsService;
  final SonaLifecycleController lifecycle;
  final SonaAudioEngine audio;
  final DownloadManager downloads;
  final SyncService sync;
  final DesktopTrayService? tray;
  final LinuxMprisService? mpris;

  static Future<SonaServices> bootstrap({
    SonaDatabase? overrideDb,
    bool enableNativePlayer = true,
  }) async {
    final db = overrideDb ?? await SonaDatabase.openPersistent();
    final source = InnerTubeMusicSource();
    final lyrics = LrclibLyricsService();
    final lifecycle = SonaLifecycleController();
    final audio = SonaAudioEngine(
      musicSource: source,
      lifecycle: lifecycle,
      enableNativePlayer: enableNativePlayer,
    );
    final downloads = DownloadManager(db: db, musicSource: source);
    final sync = SyncService(db: db);

    DesktopTrayService? tray;
    LinuxMprisService? mpris;
    if (enableNativePlayer) {
      if (Platform.isLinux || Platform.isWindows) {
        tray = DesktopTrayService(engine: audio, lifecycle: lifecycle);
        unawaited(tray.init());
      }
      if (Platform.isLinux) {
        mpris = LinuxMprisService(
          engine: audio,
          onRaiseWindow: () => tray?.showWindow(),
          onQuitApp: () => tray?.quitApp(),
        );
        unawaited(mpris.start());
      }
      unawaited(SonaAudioHandler.initIfMobile(audio));
    }

    return SonaServices(
      db: db,
      musicSource: source,
      lyricsService: lyrics,
      lifecycle: lifecycle,
      audio: audio,
      downloads: downloads,
      sync: sync,
      tray: tray,
      mpris: mpris,
    );
  }

  Future<void> dispose() async {
    tray?.dispose();
    await mpris?.dispose();
    downloads.dispose();
    await audio.dispose();
    lifecycle.dispose();
    await db.close();
  }
}

final sonaServicesProvider = Provider<SonaServices>((ref) {
  throw UnimplementedError('sonaServicesProvider must be overridden in ProviderScope');
});

final sonaControllerProvider = StateNotifierProvider<SonaController, SonaAppState>((ref) {
  return SonaController(ref.watch(sonaServicesProvider));
});

class SonaController extends StateNotifier<SonaAppState> {
  SonaController(this.services) : super(const SonaAppState()) {
    services.audio.onTrackStarted = _handleTrackStarted;
    unawaited(initialize());
  }

  final SonaServices services;
  String? _lastLyricsTrackId;

  Future<void> initialize() async {
    // 1. Instant local SQLite hydration for fast cold start
    final tracks = await services.db.getAllTracks();
    final recent = await services.db.getRecentlyPlayed();
    final playlists = await services.db.getPlaylists();
    final folders = await services.db.getLocalFolders();
    final cachedBytes = await services.db.getCachedBytesTotal();
    final settings = await services.db.getAllSettings();
    final syncState = await services.sync.loadInitialState();

    final themeStr = settings['theme_mode'] ?? 'dark';
    final themeMode = SonaThemeMode.values.firstWhere(
      (m) => m.name == themeStr,
      orElse: () => SonaThemeMode.dark,
    );
    final offlineMode = settings['offline_mode'] == '1';
    final autoCache = settings['auto_cache'] == '1';
    final minToTray = (settings['minimize_to_tray'] ?? '1') == '1';
    final limitGb = double.tryParse(settings['cache_limit_gb'] ?? '4.0') ?? 4.0;
    services.tray?.minimizeToTrayOnClose = minToTray;

    String cachePath = '';
    try {
      cachePath = await services.downloads.getCacheDirectory();
    } catch (_) {}

    state = state.copyWith(
      isInitialized: true,
      themeMode: themeMode,
      offlineMode: offlineMode,
      autoCachePlayed: autoCache,
      minimizeToTray: minToTray,
      cacheLimitGb: limitGb,
      cachedBytes: cachedBytes,
      cachePath: cachePath,
      tracks: tracks,
      recentlyPlayed: recent,
      playlists: playlists,
      localFolders: folders,
      sync: syncState,
    );

    // 2. Non-blocking background sync after first frame if authenticated & online
    if (!offlineMode && syncState.isAuthenticated) {
      unawaited(syncNow());
    }
  }

  Future<void> refreshLibrary() async {
    final tracks = await services.db.getAllTracks();
    final recent = await services.db.getRecentlyPlayed();
    final playlists = await services.db.getPlaylists();
    final folders = await services.db.getLocalFolders();
    final cachedBytes = await services.db.getCachedBytesTotal();
    state = state.copyWith(
      tracks: tracks,
      recentlyPlayed: recent,
      playlists: playlists,
      localFolders: folders,
      cachedBytes: cachedBytes,
    );
  }

  void _handleTrackStarted() {
    final track = services.audio.currentTrack.value;
    if (track == null) return;
    unawaited(services.db.upsertTrack(track));
    unawaited(services.db.recordPlay(track.id));
    unawaited(loadLyricsFor(track));

    // Compute real waveform in background if local file lacks cached peaks
    if (track.waveform.isEmpty && track.playableLocalUri != null) {
      unawaited(() async {
        final peaks = await SonaRustBridge.computeWaveform(track.playableLocalUri!, bars: 72);
        await services.db.saveWaveform(track.id, peaks);
        if (services.audio.currentTrack.value?.id == track.id) {
          services.audio.currentTrack.value =
              services.audio.currentTrack.value!.copyWith(waveform: peaks);
        }
      }());
    }

    if (state.autoCachePlayed && !state.offlineMode && !track.isOfflineAvailable) {
      unawaited(downloadTrack(track));
    }
  }

  Future<void> playTrack(SonaTrack track, {List<SonaTrack>? queue}) async {
    await services.audio.playTrack(track, replaceQueue: queue);
  }

  Future<void> toggleFavorite(SonaTrack track) async {
    final nextFav = !track.isFavorite;
    await services.db.upsertTrack(track.copyWith(isFavorite: nextFav));
    await services.db.setFavorite(track.id, nextFav);
    if (services.audio.currentTrack.value?.id == track.id) {
      services.audio.currentTrack.value =
          services.audio.currentTrack.value!.copyWith(isFavorite: nextFav);
    }
    await refreshLibrary();
  }

  Future<void> downloadTrack(SonaTrack track) async {
    await services.downloads.downloadTrack(
      track,
      quality: services.audio.streamingQuality.value,
      maxCacheBytes: (state.cacheLimitGb * 1024 * 1024 * 1024).round(),
    );
    await refreshLibrary();
  }

  Future<void> clearCache() async {
    await services.downloads.clearCache();
    await refreshLibrary();
  }

  Future<void> addLocalFolder(String folderPath) async {
    if (folderPath.trim().isEmpty) return;
    String? coverCache;
    try {
      final base = await getApplicationSupportDirectory();
      coverCache = p.join(base.path, 'covers');
    } catch (_) {}

    final scanned = await SonaRustBridge.scanDirectory(folderPath, coverCacheDir: coverCache);
    await services.db.upsertTracksBatch(scanned);
    await services.db.upsertLocalFolder(folderPath, scanned.length);
    await refreshLibrary();
  }

  Future<void> removeLocalFolder(String folderPath) async {
    await services.db.removeLocalFolder(folderPath);
    await refreshLibrary();
  }

  Future<void> search(String query) async {
    final trimmed = query.trim();
    state = state.copyWith(searchQuery: trimmed, isSearching: true);

    final localTracks = await services.db.searchLocalTracks(trimmed, filter: state.sourceFilter);
    SearchResults online = const SearchResults();
    if (!state.offlineMode &&
        trimmed.isNotEmpty &&
        (state.sourceFilter == SourceFilter.all || state.sourceFilter == SourceFilter.online)) {
      online = await services.musicSource.search(trimmed, limit: 20);
    }

    final seen = <String>{};
    final merged = <SonaTrack>[];
    for (final t in [...localTracks, ...online.tracks]) {
      if (seen.add(t.id)) merged.add(t);
    }

    state = state.copyWith(
      isSearching: false,
      searchResults: SearchResults(
        tracks: merged,
        albums: online.albums,
        artists: online.artists,
      ),
    );
  }

  void setSourceFilter(SourceFilter filter) {
    state = state.copyWith(sourceFilter: filter);
    if (state.searchQuery.isNotEmpty) {
      unawaited(search(state.searchQuery));
    }
  }

  Future<void> setOfflineMode(bool enabled) async {
    await services.db.setSetting('offline_mode', enabled ? '1' : '0');
    state = state.copyWith(offlineMode: enabled);
  }

  Future<void> setAutoCache(bool enabled) async {
    await services.db.setSetting('auto_cache', enabled ? '1' : '0');
    state = state.copyWith(autoCachePlayed: enabled);
  }

  Future<void> setCacheLimitGb(double gb) async {
    final clamped = gb.clamp(0.5, 64.0);
    await services.db.setSetting('cache_limit_gb', clamped.toStringAsFixed(1));
    state = state.copyWith(cacheLimitGb: clamped);
  }

  Future<void> setMinimizeToTray(bool enabled) async {
    await services.db.setSetting('minimize_to_tray', enabled ? '1' : '0');
    services.tray?.minimizeToTrayOnClose = enabled;
    state = state.copyWith(minimizeToTray: enabled);
  }

  Future<void> setThemeMode(SonaThemeMode mode) async {
    await services.db.setSetting('theme_mode', mode.name);
    state = state.copyWith(themeMode: mode);
  }

  Future<void> createPlaylist(String name, {List<SonaTrack> tracks = const []}) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final id = 'pl_${const Uuid().v4().substring(0, 8)}';
    await services.db.createPlaylist(id, trimmed);
    if (tracks.isNotEmpty) {
      await services.db.upsertTracksBatch(tracks);
      await services.db.addTracksToPlaylist(id, tracks.map((t) => t.id).toList());
    }
    await refreshLibrary();
  }

  Future<void> saveQueueAsPlaylist(String name) async {
    await createPlaylist(name, tracks: services.audio.queue.value);
  }

  Future<void> loadLyricsFor(SonaTrack track) async {
    if (_lastLyricsTrackId == track.id && !state.lyrics.isEmpty) return;
    _lastLyricsTrackId = track.id;
    state = state.copyWith(isLoadingLyrics: true, lyrics: const LyricsResult());

    final key = '${track.artist.toLowerCase()}__${track.title.toLowerCase()}';
    final cached = await services.db.getCachedLyrics(key);
    if (cached != null && (cached.syncedLrc != null || cached.plainLyrics != null)) {
      final parsed = cached.syncedLrc != null ? parseLrcString(cached.syncedLrc!) : const <LrcLine>[];
      state = state.copyWith(
        isLoadingLyrics: false,
        lyrics: LyricsResult(
          syncedLines: parsed,
          rawLrc: cached.syncedLrc,
          plainLyrics: cached.plainLyrics,
        ),
      );
      return;
    }

    if (state.offlineMode) {
      state = state.copyWith(isLoadingLyrics: false);
      return;
    }

    final result = await services.lyricsService.fetchLyrics(
      title: track.title,
      artist: track.artist,
      album: track.album,
      durationSeconds: (track.durationMs / 1000).round(),
    );
    if (!result.isEmpty) {
      await services.db.saveLyricsCache(key, result.rawLrc, result.plainLyrics);
    }
    if (services.audio.currentTrack.value?.id == track.id) {
      state = state.copyWith(isLoadingLyrics: false, lyrics: result);
    }
  }

  Future<void> login({
    required String serverUrl,
    required String email,
    required String password,
    bool register = false,
  }) async {
    state = state.copyWith(sync: state.sync.copyWith(isSyncing: true, error: null));
    try {
      final next = await services.sync.login(
        serverUrl: serverUrl,
        email: email,
        password: password,
        register: register,
      );
      state = state.copyWith(sync: next);
      await syncNow();
    } catch (e) {
      state = state.copyWith(
        sync: state.sync.copyWith(isSyncing: false, error: 'Ошибка входа: $e'),
      );
    }
  }

  Future<void> logout() async {
    await services.sync.logout();
    state = state.copyWith(sync: SyncState(serverUrl: state.sync.serverUrl));
  }

  Future<void> syncNow() async {
    if (state.offlineMode || !state.sync.isAuthenticated) return;
    state = state.copyWith(sync: state.sync.copyWith(isSyncing: true, error: null));
    try {
      final next = await services.sync.syncDelta(state.sync);
      state = state.copyWith(sync: next);
      await refreshLibrary();
    } catch (e) {
      state = state.copyWith(
        sync: state.sync.copyWith(isSyncing: false, error: 'Нет связи с сервером'),
      );
    }
  }

  // Navigation helpers
  void navigateDesktop(DesktopRoute route) {
    if (state.desktopRoute == route) return;
    final trimmed = state.navHistory.sublist(0, state.navIndex + 1);
    trimmed.add(route);
    state = state.copyWith(
      desktopRoute: route,
      navHistory: trimmed,
      navIndex: trimmed.length - 1,
    );
  }

  void goBackDesktop() {
    if (!state.canGoBack) return;
    final idx = state.navIndex - 1;
    state = state.copyWith(navIndex: idx, desktopRoute: state.navHistory[idx]);
  }

  void goForwardDesktop() {
    if (!state.canGoForward) return;
    final idx = state.navIndex + 1;
    state = state.copyWith(navIndex: idx, desktopRoute: state.navHistory[idx]);
  }

  void setMobileTab(MobileTab tab) {
    state = state.copyWith(mobileTab: tab);
  }
}
