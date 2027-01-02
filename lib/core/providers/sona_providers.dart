import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sona/core/audio/desktop_tray_service.dart';
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/linux_mpris_service.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/audio/sona_audio_handler.dart';
import 'package:sona/core/audio/windows_smtc_service.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/import/playlist_import_service.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/platform/android_media_store.dart';
import 'package:sona/core/platform/android_permissions.dart';
import 'package:sona/core/rust/sona_rust_bridge.dart';
import 'package:sona/core/sources/artwork_cache.dart';
import 'package:sona/core/sources/audius_music_source.dart';
import 'package:sona/core/sources/composite_music_source.dart';
import 'package:sona/core/sources/download_manager.dart';
import 'package:sona/core/sources/innertube_music_source.dart';
import 'package:sona/core/sources/lrclib_lyrics_service.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sources/soundcloud_music_source.dart';
import 'package:sona/core/sync/cloud_music_service.dart';
import 'package:sona/core/update/app_updater.dart';
import 'package:sona/core/sync/sync_service.dart';
import 'package:sona/core/theme/window_theme_bridge.dart';
import 'package:sona/core/utils/ru_plurals.dart';
import 'package:uuid/uuid.dart';

enum DesktopRoute { home, search, library, favorites, settings, nowPlaying, playlist, album }

enum MobileTab { home, search, library, settings }

class SonaToast {
  const SonaToast({
    required this.id,
    required this.message,
    this.isError = false,
    this.isSuccess = false,
    this.actionLabel,
    this.onAction,
  });

  final int id;
  final String message;
  final bool isError;
  final bool isSuccess;
  final String? actionLabel;
  final VoidCallback? onAction;
}

class SonaAppState {
  const SonaAppState({
    this.isInitialized = false,
    this.themeMode = SonaThemeMode.dark,
    this.localeCode = 'system',
    this.offlineMode = false,
    this.autoCachePlayed = false,
    this.autoCleanupCloudAfterDownload = false,
    this.cacheLimitGb = 4.0,
    this.cachedBytes = 0,
    this.cachePath = '',
    this.minimizeToTray = true,
    this.tracks = const [],
    this.totalTrackCount = 0,
    this.recentlyPlayed = const [],
    this.playlists = const [],
    this.localFolders = const [],
    this.searchQuery = '',
    this.sourceFilter = SourceFilter.all,
    this.searchSourceFilter = SearchSourceFilter.all,
    this.isSearching = false,
    this.searchResults = const SearchResults(),
    this.selectedPlaylistId,
    this.selectedPlaylistTracks = const [],
    this.selectedAlbum,
    this.selectedAlbumTracks = const [],
    this.isLoadingAlbum = false,
    this.desktopRoute = DesktopRoute.home,
    this.navHistory = const [DesktopRoute.home],
    this.navIndex = 0,
    this.nowPlayingQueueExpanded = true,
    this.nowPlayingLyricsFocusSeq = 0,
    this.mobileTab = MobileTab.home,
    this.sync = const SyncState(),
    this.cloudQuota,
    this.remotePlaybackOffer,
    this.lyrics = const LyricsResult(),
    this.isLoadingLyrics = false,
    this.statusMessage,
    this.toast,
    this.availableUpdate,
    this.isCheckingUpdate = false,
    this.updateError,
    this.updateBannerDismissed = false,
  });

  final bool isInitialized;
  final SonaThemeMode themeMode;
  final String localeCode; // 'system' | 'ru' | 'en'
  final bool offlineMode;
  final bool autoCachePlayed;
  final bool autoCleanupCloudAfterDownload;
  final double cacheLimitGb;
  final int cachedBytes;
  final String cachePath;
  final bool minimizeToTray;
  final List<SonaTrack> tracks;
  final int totalTrackCount;
  final List<SonaTrack> recentlyPlayed;
  final List<SonaPlaylist> playlists;
  final List<LocalFolderInfo> localFolders;
  final String searchQuery;
  final SourceFilter sourceFilter;
  final SearchSourceFilter searchSourceFilter;
  final bool isSearching;
  final SearchResults searchResults;
  final String? selectedPlaylistId;
  final List<SonaTrack> selectedPlaylistTracks;
  final SonaAlbum? selectedAlbum;
  final List<SonaTrack> selectedAlbumTracks;
  final bool isLoadingAlbum;
  final DesktopRoute desktopRoute;
  final List<DesktopRoute> navHistory;
  final int navIndex;
  final bool nowPlayingQueueExpanded;
  final int nowPlayingLyricsFocusSeq;
  final MobileTab mobileTab;
  final SyncState sync;
  final CloudQuotaInfo? cloudQuota;
  final RemotePlaybackOffer? remotePlaybackOffer;
  final LyricsResult lyrics;
  final bool isLoadingLyrics;
  final String? statusMessage;
  final SonaToast? toast;
  final AppUpdateInfo? availableUpdate;
  final bool isCheckingUpdate;
  final String? updateError;
  final bool updateBannerDismissed;

  ThemeMode get flutterThemeMode => switch (themeMode) {
        SonaThemeMode.dark => ThemeMode.dark,
        SonaThemeMode.light => ThemeMode.light,
        SonaThemeMode.system => ThemeMode.system,
      };

  List<SonaTrack> get downloadedTracks =>
      tracks.where((t) => t.isOfflineAvailable).toList(growable: false);

  List<SonaTrack> get favoriteTracks =>
      tracks.where((t) => t.isFavorite).toList(growable: false);

  bool get hasMoreTracks => tracks.length < totalTrackCount;

  SonaPlaylist? get selectedPlaylist {
    final id = selectedPlaylistId;
    if (id == null) return null;
    for (final pl in playlists) {
      if (pl.id == id) return pl;
    }
    return null;
  }

  bool get canGoBack => navIndex > 0;
  bool get canGoForward => navIndex < navHistory.length - 1;

  double get cacheUsedGb => cachedBytes / (1024 * 1024 * 1024);

  SonaAppState copyWith({
    bool? isInitialized,
    SonaThemeMode? themeMode,
    String? localeCode,
    bool? offlineMode,
    bool? autoCachePlayed,
    bool? autoCleanupCloudAfterDownload,
    double? cacheLimitGb,
    int? cachedBytes,
    String? cachePath,
    bool? minimizeToTray,
    List<SonaTrack>? tracks,
    int? totalTrackCount,
    List<SonaTrack>? recentlyPlayed,
    List<SonaPlaylist>? playlists,
    List<LocalFolderInfo>? localFolders,
    String? searchQuery,
    SourceFilter? sourceFilter,
    SearchSourceFilter? searchSourceFilter,
    bool? isSearching,
    SearchResults? searchResults,
    String? selectedPlaylistId,
    bool clearSelectedPlaylist = false,
    List<SonaTrack>? selectedPlaylistTracks,
    SonaAlbum? selectedAlbum,
    List<SonaTrack>? selectedAlbumTracks,
    bool? isLoadingAlbum,
    DesktopRoute? desktopRoute,
    List<DesktopRoute>? navHistory,
    int? navIndex,
    bool? nowPlayingQueueExpanded,
    int? nowPlayingLyricsFocusSeq,
    MobileTab? mobileTab,
    SyncState? sync,
    CloudQuotaInfo? cloudQuota,
    bool clearCloudQuota = false,
    RemotePlaybackOffer? remotePlaybackOffer,
    bool clearRemotePlaybackOffer = false,
    LyricsResult? lyrics,
    bool? isLoadingLyrics,
    String? statusMessage,
    SonaToast? toast,
    bool clearToast = false,
    AppUpdateInfo? availableUpdate,
    bool clearAvailableUpdate = false,
    bool? isCheckingUpdate,
    String? updateError,
    bool clearUpdateError = false,
    bool? updateBannerDismissed,
  }) {
    return SonaAppState(
      isInitialized: isInitialized ?? this.isInitialized,
      themeMode: themeMode ?? this.themeMode,
      localeCode: localeCode ?? this.localeCode,
      offlineMode: offlineMode ?? this.offlineMode,
      autoCachePlayed: autoCachePlayed ?? this.autoCachePlayed,
      autoCleanupCloudAfterDownload:
          autoCleanupCloudAfterDownload ?? this.autoCleanupCloudAfterDownload,
      cacheLimitGb: cacheLimitGb ?? this.cacheLimitGb,
      cachedBytes: cachedBytes ?? this.cachedBytes,
      cachePath: cachePath ?? this.cachePath,
      minimizeToTray: minimizeToTray ?? this.minimizeToTray,
      tracks: tracks ?? this.tracks,
      totalTrackCount: totalTrackCount ?? this.totalTrackCount,
      recentlyPlayed: recentlyPlayed ?? this.recentlyPlayed,
      playlists: playlists ?? this.playlists,
      localFolders: localFolders ?? this.localFolders,
      searchQuery: searchQuery ?? this.searchQuery,
      sourceFilter: sourceFilter ?? this.sourceFilter,
      searchSourceFilter: searchSourceFilter ?? this.searchSourceFilter,
      isSearching: isSearching ?? this.isSearching,
      searchResults: searchResults ?? this.searchResults,
      selectedPlaylistId: clearSelectedPlaylist ? null : (selectedPlaylistId ?? this.selectedPlaylistId),
      selectedPlaylistTracks: selectedPlaylistTracks ?? this.selectedPlaylistTracks,
      selectedAlbum: selectedAlbum ?? this.selectedAlbum,
      selectedAlbumTracks: selectedAlbumTracks ?? this.selectedAlbumTracks,
      isLoadingAlbum: isLoadingAlbum ?? this.isLoadingAlbum,
      desktopRoute: desktopRoute ?? this.desktopRoute,
      navHistory: navHistory ?? this.navHistory,
      navIndex: navIndex ?? this.navIndex,
      nowPlayingQueueExpanded: nowPlayingQueueExpanded ?? this.nowPlayingQueueExpanded,
      nowPlayingLyricsFocusSeq: nowPlayingLyricsFocusSeq ?? this.nowPlayingLyricsFocusSeq,
      mobileTab: mobileTab ?? this.mobileTab,
      sync: sync ?? this.sync,
      cloudQuota: clearCloudQuota ? null : (cloudQuota ?? this.cloudQuota),
      remotePlaybackOffer: clearRemotePlaybackOffer
          ? null
          : (remotePlaybackOffer ?? this.remotePlaybackOffer),
      lyrics: lyrics ?? this.lyrics,
      isLoadingLyrics: isLoadingLyrics ?? this.isLoadingLyrics,
      statusMessage: statusMessage ?? this.statusMessage,
      toast: clearToast ? null : (toast ?? this.toast),
      availableUpdate: clearAvailableUpdate ? null : (availableUpdate ?? this.availableUpdate),
      isCheckingUpdate: isCheckingUpdate ?? this.isCheckingUpdate,
      updateError: clearUpdateError ? null : (updateError ?? this.updateError),
      updateBannerDismissed: updateBannerDismissed ?? this.updateBannerDismissed,
    );
  }
}

class SonaServices {
  SonaServices({
    required this.db,
    required this.musicSource,
    required this.importService,
    required this.lyricsService,
    required this.lifecycle,
    required this.audio,
    required this.downloads,
    required this.sync,
    required this.cloud,
    AppUpdater? updater,
    this.enableBackgroundChecks = true,
    this.isBenchmark = false,
    this.tray,
    this.mpris,
    this.smtc,
  }) : updater = updater ?? AppUpdater();

  final SonaDatabase db;
  final MusicSource musicSource;
  final PlaylistImportService importService;
  final LrclibLyricsService lyricsService;
  final SonaLifecycleController lifecycle;
  final SonaAudioEngine audio;
  final DownloadManager downloads;
  final SyncService sync;
  final CloudMusicService cloud;
  final AppUpdater updater;
  final bool enableBackgroundChecks;
  final bool isBenchmark;
  final DesktopTrayService? tray;
  final LinuxMprisService? mpris;
  final WindowsSmtcService? smtc;

  static Future<SonaServices> bootstrap({
    SonaDatabase? overrideDb,
    bool enableNativePlayer = true,
    bool isBenchmark = false,
  }) async {
    final db = overrideDb ?? await SonaDatabase.openPersistent();
    if (enableNativePlayer) {
      unawaited(ArtworkCache.init());
    }
    final innerTube = InnerTubeMusicSource();
    final soundCloud = SoundCloudMusicSource();
    final audius = AudiusMusicSource();
    final source = CompositeMusicSource(
      innerTube: innerTube,
      soundCloud: soundCloud,
      audius: audius,
      localSearch: (q) => db.searchLocalTracks(q, filter: SourceFilter.local),
    );
    final importService = PlaylistImportService(compositeSource: source);
    final lyrics = LrclibLyricsService();
    final lifecycle = SonaLifecycleController();
    final audio = SonaAudioEngine(
      musicSource: source,
      lifecycle: lifecycle,
      enableNativePlayer: enableNativePlayer,
    );
    audio.onPersistSettings = db.setSettingsBatch;
    audio.onPersistQueueTracks = (tracks) async {
      // Batch-upsert online/search tracks placed in the queue so they survive restarts.
      // Cap batch size to avoid heavy SQLite writes on huge queues.
      final toSave = tracks.length > 500 ? tracks.take(500).toList(growable: false) : tracks;
      await db.upsertTracksBatch(toSave);
    };
    final downloads = DownloadManager(db: db, musicSource: source);
    final sync = SyncService(db: db);
    final cloud = CloudMusicService(db: db, sync: sync);

    DesktopTrayService? tray;
    LinuxMprisService? mpris;
    WindowsSmtcService? smtc;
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
      if (Platform.isWindows) {
        smtc = WindowsSmtcService(engine: audio);
        unawaited(smtc.start());
      }
      unawaited(SonaAudioHandler.initIfMobile(audio));
    }

    return SonaServices(
      db: db,
      musicSource: source,
      importService: importService,
      lyricsService: lyrics,
      lifecycle: lifecycle,
      audio: audio,
      downloads: downloads,
      sync: sync,
      cloud: cloud,
      enableBackgroundChecks: enableNativePlayer,
      isBenchmark: isBenchmark,
      tray: tray,
      mpris: mpris,
      smtc: smtc,
    );
  }

  Future<void> dispose() async {
    tray?.dispose();
    await mpris?.dispose();
    await smtc?.dispose();
    cloud.dispose();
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
    services.audio.onPlaybackPaused = _handlePlaybackPaused;
    services.audio.onPlaybackError = (msg) => showToast(msg, isError: true);
    services.audio.onRemoteLocalTrackUnavailable = (track) {
      showToast(
        'Трек не найден онлайн. Загрузите этот трек в облако (R2) на исходном устройстве',
        isError: true,
        actionLabel: 'Найти вручную',
        onAction: () => openOnlineSearchForTrack(track),
      );
    };
    services.audio.onAutoMatchLocalTrack = _autoMatchLocalTrack;
    services.downloads.onAutoMatchLocalTrack = _autoMatchLocalTrack;
    services.audio.onTrackMetadataResolved = (t) => unawaited(services.db.upsertTrack(t));
    services.audio.onSettingsPersisted = (batch) {
      if (batch.keys.any(SyncService.shouldTriggerAutoSyncForKey)) {
        _scheduleAutoSync();
      }
    };
    _wireCloudCallbacks();
    unawaited(initialize());
  }

  final SonaServices services;
  String? _lastLyricsTrackId;
  int _toastSeq = 0;
  int _authEpoch = 0;
  int _searchSeq = 0;
  int _albumSeq = 0;
  Timer? _autoSyncTimer;
  bool _isSyncRunning = false;
  bool _syncPending = false;
  bool _playbackStateDirty = false;
  DateTime? _lastPlaybackStatePushedAt;
  String? _dismissedRemoteOfferKey;
  String? _cachedCloudJwt;
  String _cachedCloudServerUrl = '';

  static const Duration _autoSyncDebounce = Duration(seconds: 15);
  static const Duration _playbackStateMinInterval = Duration(seconds: 60);

  void _wireCloudCallbacks() {
    services.audio.onResolveCloudStream = (track) =>
        services.cloud.resolveCloudStream(track, serverUrl: state.sync.serverUrl);
    services.downloads.onResolveCloudStream = (track) =>
        services.cloud.resolveCloudStream(track, serverUrl: state.sync.serverUrl);
    services.downloads.onCloudTrackDownloaded = (track) async {
      if (!state.autoCleanupCloudAfterDownload ||
          !state.sync.isAuthenticated ||
          state.offlineMode) {
        return;
      }
      try {
        final quota =
            await services.cloud.deleteCloudTrack(track, serverUrl: state.sync.serverUrl);
        state = state.copyWith(cloudQuota: quota);
        await refreshLibrary();
      } catch (e) {
        debugPrint('Auto-cleanup cloud track failed for ${track.id}: $e');
      }
    };
    ArtworkCache.setAuthHeaderProvider((url) {
      final token = _cachedCloudJwt;
      final base = _cachedCloudServerUrl;
      if (token == null || token.isEmpty || base.isEmpty) return null;
      if (url.startsWith('$base/api/v1/cloud/')) {
        return {'Authorization': 'Bearer $token'};
      }
      return null;
    });
  }

  Future<void> _refreshCachedCloudAuth() async {
    _cachedCloudServerUrl = state.sync.serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (!state.sync.isAuthenticated) {
      _cachedCloudJwt = null;
      return;
    }
    _cachedCloudJwt = await services.sync.getAuthToken();
  }

  @override
  void dispose() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
    super.dispose();
  }

  /// Free-tier D1 write conservation: batch all discrete changes into one
  /// `/api/v1/sync/delta` call after 15 seconds of quiet time.
  void _scheduleAutoSync() {
    if (state.offlineMode || !state.sync.isAuthenticated) return;
    _autoSyncTimer?.cancel();
    _autoSyncTimer = Timer(_autoSyncDebounce, () {
      _autoSyncTimer = null;
      unawaited(syncNow(silent: true));
    });
  }

  void _handlePlaybackPaused() {
    _playbackStateDirty = true;
    final last = _lastPlaybackStatePushedAt;
    if (last == null || DateTime.now().difference(last) >= _playbackStateMinInterval) {
      _scheduleAutoSync();
    }
  }

  Future<void> flushPlaybackStateOnExit() async {
    _playbackStateDirty = true;
    if (state.offlineMode || !state.sync.isAuthenticated) return;
    await syncNow(silent: true, forcePlaybackState: true);
  }

  RemotePlaybackOffer? _parseRemotePlaybackOffer(
    Map<String, String> settings,
    String? currentDeviceId,
  ) {
    final raw = settings['remote_playback_state'];
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final trackId = decoded['track_id'] as String?;
      if (trackId == null || trackId.isEmpty) return null;
      final updatedAt = DateTime.tryParse(decoded['updated_at'] as String? ?? '');
      if (updatedAt == null) return null;
      final posMs = (decoded['position_ms'] as num?)?.toInt() ?? 0;

      String deviceId = '';
      String deviceName = 'Другое устройство';
      SonaTrack? remoteTrack;
      final qRaw = decoded['queue_json'];
      if (qRaw is String && qRaw.isNotEmpty) {
        try {
          final qDecoded = jsonDecode(qRaw);
          if (qDecoded is Map<String, dynamic>) {
            deviceId = (qDecoded['device_id'] as String?) ?? '';
            final name = (qDecoded['device_name'] as String?) ?? '';
            if (name.isNotEmpty) deviceName = name;
            final tMap = qDecoded['track'];
            if (tMap is Map<String, dynamic>) {
              final srcStr = (tMap['source_type'] as String?) ?? 'online';
              remoteTrack = SonaTrack(
                id: (tMap['id'] as String?) ?? trackId,
                sourceType: srcStr == 'local' ? TrackSourceType.local : TrackSourceType.online,
                title: (tMap['title'] as String?) ?? 'Track',
                artist: (tMap['artist'] as String?) ?? 'Unknown Artist',
                album: (tMap['album'] as String?) ?? 'Album',
                durationMs: (tMap['duration_ms'] as num?)?.toInt() ?? 0,
                format: (tMap['format'] as String?) ?? 'OPUS',
                artworkUrl: tMap['artwork_url'] as String?,
              );
            }
          }
        } catch (_) {}
      }

      if (currentDeviceId != null && currentDeviceId.isNotEmpty && deviceId == currentDeviceId) {
        return null;
      }

      final localInteraction = services.audio.lastPlaybackInteractionAt;
      if (localInteraction != null && !updatedAt.isAfter(localInteraction)) {
        return null;
      }

      remoteTrack ??= state.tracks.where((t) => t.id == trackId).firstOrNull;
      if (remoteTrack == null) return null;

      final offer = RemotePlaybackOffer(
        track: remoteTrack,
        positionMs: posMs,
        deviceName: deviceName,
        deviceId: deviceId,
        updatedAt: updatedAt,
      );
      if (_dismissedRemoteOfferKey == offer.offerKey) return null;
      return offer;
    } catch (_) {
      return null;
    }
  }

  Future<void> resumeFromRemoteDevice() async {
    final offer = state.remotePlaybackOffer;
    if (offer == null) return;
    _dismissedRemoteOfferKey = offer.offerKey;
    state = state.copyWith(clearRemotePlaybackOffer: true);
    await services.audio.playTrack(
      offer.track,
      initialPosition: Duration(milliseconds: offer.positionMs),
    );
  }

  void dismissRemotePlaybackOffer() {
    final offer = state.remotePlaybackOffer;
    if (offer != null) {
      _dismissedRemoteOfferKey = offer.offerKey;
    }
    state = state.copyWith(clearRemotePlaybackOffer: true);
  }

  void showToast(
    String message, {
    bool isError = false,
    bool isSuccess = false,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final nextId = ++_toastSeq;
    state = state.copyWith(
      statusMessage: message,
      toast: SonaToast(
        id: nextId,
        message: message,
        isError: isError,
        isSuccess: isSuccess,
        actionLabel: actionLabel,
        onAction: onAction,
      ),
    );
  }

  void openOnlineSearchForTrack(SonaTrack track) {
    final parts = <String>[
      if (track.artist.trim().isNotEmpty && track.artist != 'Unknown Artist') track.artist.trim(),
      if (track.title.trim().isNotEmpty && track.title != 'Track') track.title.trim(),
    ];
    final query = parts.join(' ');
    navigateDesktop(DesktopRoute.search);
    setMobileTab(MobileTab.search);
    if (query.isNotEmpty) {
      unawaited(search(query));
    }
  }

  void dismissToast() {
    state = state.copyWith(clearToast: true);
  }

  Future<SonaTrack?> _autoMatchLocalTrack(SonaTrack track) async {
    if (state.offlineMode) return null;
    if (track.matchedOnlineId != null && track.matchedOnlineId!.isNotEmpty) {
      return SonaTrack(
        id: track.matchedOnlineId!,
        sourceType: TrackSourceType.online,
        title: track.title,
        artist: track.artist,
        album: track.album,
        durationMs: track.durationMs,
        format: track.format,
        artworkUrl: track.artworkUrl,
      );
    }
    final ms = services.musicSource;
    if (ms is! CompositeMusicSource) return null;
    final match = await ms.findBestOnlineMatch(track);
    if (match != null) {
      await services.db.setMatchedOnlineId(
        track.id,
        match.id,
        artworkUrl: match.artworkUrl,
      );
      unawaited(refreshLibrary());
    }
    return match;
  }

  Future<void> initialize() async {
    // 0. Remove any leftover benchmark tracks & repair corrupted duration-as-artist rows
    final purgedBench = services.isBenchmark ? 0 : await services.db.purgeBenchmarkTracks();
    final repairedArtists = services.isBenchmark ? 0 : await services.db.repairCorruptedArtists();

    // 1. Instant local SQLite hydration for fast cold start
    final tracks = await services.db.getAllTracks();
    final totalTrackCount = await services.db.getTotalTrackCount();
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
    final rawLocale = settings['app_locale'] ?? 'system';
    final localeCode = (rawLocale == 'ru' || rawLocale == 'en') ? rawLocale : 'system';
    final offlineMode = settings['offline_mode'] == '1';
    final autoCache = settings['auto_cache'] == '1';
    final autoCleanupCloud = settings['cloud_auto_cleanup_after_download'] == '1';
    final minToTray = (settings['minimize_to_tray'] ?? '1') == '1';
    final limitGb = double.tryParse(settings['cache_limit_gb'] ?? '4.0') ?? 4.0;
    services.tray?.minimizeToTrayOnClose = minToTray;
    services.audio.restoreFromSettings(settings, tracks);
    unawaited(WindowThemeBridge.applyThemeMode(themeMode));

    String cachePath = '';
    try {
      cachePath = await services.downloads.getCacheDirectory();
    } catch (_) {}

    state = state.copyWith(
      isInitialized: true,
      themeMode: themeMode,
      localeCode: localeCode,
      offlineMode: offlineMode,
      autoCachePlayed: autoCache,
      autoCleanupCloudAfterDownload: autoCleanupCloud,
      minimizeToTray: minToTray,
      cacheLimitGb: limitGb,
      cachedBytes: cachedBytes,
      cachePath: cachePath,
      tracks: tracks,
      totalTrackCount: totalTrackCount,
      recentlyPlayed: recent,
      playlists: playlists,
      localFolders: folders,
      sync: syncState,
      remotePlaybackOffer: _parseRemotePlaybackOffer(settings, syncState.currentDeviceId),
    );

    // 2. Non-blocking offline folder migration/reconciliation & background sync after first frame
    if (services.enableBackgroundChecks) {
      unawaited(() async {
        try {
          final changed = await services.downloads.reconcileOfflineFolder();
          if (changed > 0 && mounted) {
            await refreshLibrary();
          }
        } catch (_) {}
      }());
    }
    await _refreshCachedCloudAuth();
    if (!offlineMode && syncState.isAuthenticated) {
      if (purgedBench > 0 || repairedArtists > 0) {
        _scheduleAutoSync();
      }
      unawaited(syncNow(silent: true));
      unawaited(refreshCloudQuota());
    }
    if (!offlineMode && services.enableBackgroundChecks) {
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (!mounted) return;
        if (!state.offlineMode) {
          unawaited(checkForUpdates(manual: false));
        }
      });
    }
  }

  Future<void> checkForUpdates({bool manual = false}) async {
    if (!mounted || state.isCheckingUpdate) return;
    state = state.copyWith(isCheckingUpdate: true, clearUpdateError: true);
    final res = await services.updater.checkForUpdate();
    if (!mounted) return;
    if (res.errorMessage != null) {
      state = state.copyWith(isCheckingUpdate: false, updateError: res.errorMessage);
      if (manual) {
        showToast(res.errorMessage!, isError: true);
      }
      return;
    }
    if (res.hasUpdate && res.info != null) {
      state = state.copyWith(
        isCheckingUpdate: false,
        availableUpdate: res.info,
        updateBannerDismissed: false,
        clearUpdateError: true,
      );
      if (manual) {
        showToast('Доступно обновление Sona ${res.info!.tagName}', isSuccess: true);
      }
    } else {
      state = state.copyWith(
        isCheckingUpdate: false,
        clearAvailableUpdate: true,
        clearUpdateError: true,
      );
      if (manual) {
        showToast('Установлена актуальная версия Sona v$kSonaAppVersion', isSuccess: true);
      }
    }
  }

  void dismissUpdateBanner() {
    state = state.copyWith(updateBannerDismissed: true);
  }

  Future<void> refreshLibrary() async {
    final limit = state.tracks.length > 2000 ? state.tracks.length : 2000;
    final tracks = await services.db.getAllTracks(limit: limit);
    final totalTrackCount = await services.db.getTotalTrackCount();
    final recent = await services.db.getRecentlyPlayed();
    final playlists = await services.db.getPlaylists();
    final folders = await services.db.getLocalFolders();
    final cachedBytes = await services.db.getCachedBytesTotal();
    List<SonaTrack> plTracks = state.selectedPlaylistTracks;
    final selId = state.selectedPlaylistId;
    if (selId != null) {
      final exists = playlists.any((pl) => pl.id == selId);
      plTracks = exists ? await services.db.getPlaylistTracks(selId) : const [];
    }
    state = state.copyWith(
      tracks: tracks,
      totalTrackCount: totalTrackCount,
      recentlyPlayed: recent,
      playlists: playlists,
      localFolders: folders,
      cachedBytes: cachedBytes,
      selectedPlaylistTracks: plTracks,
    );
  }

  Future<void> loadMoreTracks() async {
    if (!state.hasMoreTracks) return;
    final more = await services.db.getAllTracks(limit: 2000, offset: state.tracks.length);
    if (more.isEmpty) return;
    final seen = state.tracks.map((t) => t.id).toSet();
    final appended = more.where((t) => seen.add(t.id)).toList(growable: false);
    if (appended.isEmpty) return;
    state = state.copyWith(tracks: [...state.tracks, ...appended]);
  }

  void _handleTrackStarted() {
    final track = services.audio.currentTrack.value;
    if (track == null) return;
    unawaited(services.db.upsertTrack(track));
    unawaited(services.db.recordPlay(track.id));
    unawaited(loadLyricsFor(track));

    _playbackStateDirty = true;
    final lastPs = _lastPlaybackStatePushedAt;
    if (lastPs == null || DateTime.now().difference(lastPs) >= _playbackStateMinInterval) {
      _scheduleAutoSync();
    }

    // Compute real waveform in background once per track if missing cached peaks
    if (track.waveform.isEmpty && track.playableLocalUri != null) {
      unawaited(() async {
        final peaks = await SonaRustBridge.computeWaveform(track.playableLocalUri!, bars: 72);
        await services.db.saveWaveform(track.id, peaks);
        if (services.audio.currentTrack.value?.id == track.id) {
          services.audio.currentTrack.value =
              services.audio.currentTrack.value!.copyWith(waveform: peaks);
        }
        await refreshLibrary();
      }());
    }

    if (state.autoCachePlayed && !state.offlineMode && !track.isOfflineAvailable) {
      unawaited(downloadTrack(track));
    }
  }

  Future<void> playTrack(
    SonaTrack track, {
    List<SonaTrack>? queue,
    int? queueIndex,
  }) async {
    await services.audio.playTrack(track, replaceQueue: queue, queueIndex: queueIndex);
  }

  Future<void> toggleFavorite(SonaTrack track) async {
    final nextFav = !track.isFavorite;
    await services.db.upsertTrack(track.copyWith(isFavorite: nextFav));
    await services.db.setFavorite(track.id, nextFav);
    if (services.audio.currentTrack.value?.id == track.id) {
      services.audio.currentTrack.value =
          services.audio.currentTrack.value!.copyWith(isFavorite: nextFav);
    }
    _patchSearchTrack(track.id, (t) => t.copyWith(isFavorite: nextFav));
    await refreshLibrary();
    _scheduleAutoSync();
  }

  void _patchSearchTrack(String trackId, SonaTrack Function(SonaTrack) patch) {
    final sr = state.searchResults;
    if (!sr.tracks.any((t) => t.id == trackId)) return;
    final nextTracks = sr.tracks.map((t) => t.id == trackId ? patch(t) : t).toList(growable: false);
    state = state.copyWith(
      searchResults: SearchResults(
        tracks: nextTracks,
        albums: sr.albums,
        artists: sr.artists,
        playlists: sr.playlists,
      ),
    );
  }

  Future<void> downloadTrack(SonaTrack track, {bool showFeedback = true}) async {
    await services.downloads.downloadTrack(
      track,
      quality: services.audio.streamingQuality.value,
      maxCacheBytes: (state.cacheLimitGb * 1024 * 1024 * 1024).round(),
    );
    await refreshLibrary();
    final task = services.downloads.tasks.value[track.id];
    if (task?.status == 'completed') {
      final downloaded = state.tracks.where((t) => t.id == track.id).firstOrNull;
      if (downloaded != null) {
        _patchSearchTrack(track.id, (_) => downloaded);
      }
      final localUri = downloaded?.playableLocalUri;
      if (downloaded != null && downloaded.waveform.isEmpty && localUri != null) {
        unawaited(() async {
          final peaks = await SonaRustBridge.computeWaveform(localUri, bars: 72);
          await services.db.saveWaveform(track.id, peaks);
          if (services.audio.currentTrack.value?.id == track.id) {
            services.audio.currentTrack.value =
                services.audio.currentTrack.value!.copyWith(waveform: peaks);
          }
        }());
      }
    }
    if (showFeedback && task != null) {
      if (task.status == 'completed') {
        showToast('Скачано: ${track.title}', isSuccess: true);
      } else if (task.status == 'failed') {
        final reason = task.error?.trim();
        showToast(
          reason != null && reason.isNotEmpty
              ? 'Ошибка загрузки «${track.title}»: $reason'
              : 'Ошибка загрузки «${track.title}»',
          isError: true,
        );
      }
    }
  }

  Future<void> removeTrackFromCache(SonaTrack track) async {
    if (track.hasLocalFile) return;
    if (track.sourceType == TrackSourceType.local && !track.cloudSynced) return;
    if (track.cachedPath != null) {
      final f = File(track.cachedPath!);
      if (await f.exists()) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
    await services.db.clearCachedTrack(track.id);
    if (services.audio.currentTrack.value?.id == track.id) {
      services.audio.currentTrack.value = services.audio.currentTrack.value!.copyWith(
        clearCachedPath: true,
        isDownloaded: false,
      );
    }
    _patchSearchTrack(track.id, (t) => t.copyWith(clearCachedPath: true, isDownloaded: false));
    await refreshLibrary();
    showToast('Удалено из кэша: ${track.title}');
  }

  Future<void> deleteTrackFromLibrary(SonaTrack track, {bool deleteFromCloud = false}) async {
    if (deleteFromCloud && track.cloudSynced && state.sync.isAuthenticated) {
      try {
        final quota = await services.cloud.deleteCloudTrack(track, serverUrl: state.sync.serverUrl);
        state = state.copyWith(cloudQuota: quota);
      } catch (_) {
        showToast('Не удалось удалить трек из облака R2', isError: true);
      }
    }
    // Delete ONLY cached offline copy — never delete user's local_path on disk.
    final cachedPath = track.cachedPath;
    if (cachedPath != null && cachedPath.isNotEmpty) {
      final f = File(cachedPath);
      if (await f.exists()) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
    await services.db.softDeleteTrackFromLibrary(track.id);
    _patchSearchTrack(track.id, (t) => t.copyWith(clearCachedPath: true, isDownloaded: false, isFavorite: false));
    await refreshLibrary();
    _scheduleAutoSync();
    showToast(
      'Удалено из медиатеки: ${track.title}',
      actionLabel: (!deleteFromCloud && cachedPath == null) ? 'Отменить' : null,
      onAction: (!deleteFromCloud && cachedPath == null)
          ? () => unawaited(undoDeleteTrackFromLibrary(track.id))
          : null,
    );
  }

  Future<void> undoDeleteTrackFromLibrary(String trackId) async {
    await services.db.restoreTrackFromTombstone(trackId);
    await refreshLibrary();
    _scheduleAutoSync();
    showToast('Трек восстановлен', isSuccess: true);
  }

  Future<void> removeFromHistory(String trackId) async {
    await services.db.removeFromPlayHistory(trackId);
    final recent = await services.db.getRecentlyPlayed(limit: 16);
    state = state.copyWith(recentlyPlayed: recent);
    _scheduleAutoSync();
    showToast(
      'Убрано из истории',
      actionLabel: 'Отменить',
      onAction: () => unawaited(undoRemoveFromHistory(trackId)),
    );
  }

  Future<void> undoRemoveFromHistory(String trackId) async {
    await services.db.restorePlayHistoryTrack(trackId);
    final recent = await services.db.getRecentlyPlayed(limit: 16);
    state = state.copyWith(recentlyPlayed: recent);
    _scheduleAutoSync();
    showToast('Возвращено в историю', isSuccess: true);
  }

  Future<void> cleanBrokenEntries() async {
    final removed = await services.db.cleanBrokenPlaceholderTracks();
    await refreshLibrary();
    if (removed > 0) {
      _scheduleAutoSync();
      showToast('Очищено битых записей: $removed', isSuccess: true);
    } else {
      showToast('Битых записей не найдено');
    }
  }

  Future<void> clearPlayHistory() async {
    await services.db.clearPlayHistory();
    state = state.copyWith(recentlyPlayed: const []);
    _scheduleAutoSync();
    showToast('История прослушивания очищена');
  }

  Future<void> removeTracksFromHistory(List<String> trackIds) async {
    if (trackIds.isEmpty) return;
    for (final id in trackIds) {
      await services.db.removeFromPlayHistory(id);
    }
    final recent = await services.db.getRecentlyPlayed(limit: 16);
    state = state.copyWith(recentlyPlayed: recent);
    _scheduleAutoSync();
    showToast('Убрано из истории: ${trackIds.length}');
  }

  Future<void> removeTracksFromPlaylist(String playlistId, List<String> trackIds) async {
    if (trackIds.isEmpty) return;
    for (final id in trackIds) {
      await services.db.removeTrackFromPlaylist(playlistId, id);
    }
    await refreshLibrary();
    showToast('Убрано из плейлиста: ${trackIds.length}');
    _scheduleAutoSync();
  }

  Future<void> removeTracksFromFavorites(List<String> trackIds) async {
    if (trackIds.isEmpty) return;
    for (final id in trackIds) {
      await services.db.setFavorite(id, false);
    }
    await refreshLibrary();
    _scheduleAutoSync();
    showToast('Убрано из избранного: ${trackIds.length}');
  }

  Future<void> deleteTracksFromLibrary(List<String> trackIds) async {
    if (trackIds.isEmpty) return;
    final idSet = trackIds.toSet();
    for (final t in state.tracks.where((t) => idSet.contains(t.id))) {
      final cachedPath = t.cachedPath;
      if (cachedPath != null && cachedPath.isNotEmpty) {
        final f = File(cachedPath);
        if (await f.exists()) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }
    }
    await services.db.softDeleteTracks(trackIds);
    await refreshLibrary();
    _scheduleAutoSync();
    showToast('Удалено треков: ${trackIds.length}');
  }

  Future<void> clearCache() async {
    await services.downloads.clearCache();
    await refreshLibrary();
    showToast('Оффлайн-кэш очищен', isSuccess: true);
  }

  Future<List<SonaTrack>> _scanSingleFolder(String folderPath, String? coverCache) async {
    if (Platform.isAndroid) {
      final mediaTracks =
          await AndroidMediaStore.scanAudioFolder(folderPath, coverCacheDir: coverCache);
      if (mediaTracks.isNotEmpty) {
        return mediaTracks;
      }
    }
    return SonaRustBridge.scanDirectory(folderPath, coverCacheDir: coverCache);
  }

  Future<void> addLocalFolder(String folderPath) async {
    if (folderPath.trim().isEmpty) return;
    if (Platform.isAndroid) {
      final granted = await AndroidPermissions.requestAudioPermission();
      if (!granted) {
        showToast('Нет разрешения на доступ к аудиофайлам', isError: true);
        return;
      }
    }
    String? coverCache;
    try {
      final base = await getApplicationSupportDirectory();
      coverCache = p.join(base.path, 'covers');
    } catch (_) {}

    final scanned = await _scanSingleFolder(folderPath, coverCache);
    await services.db.upsertTracksBatch(scanned);
    final existingPaths = scanned
        .map((t) => t.localPath)
        .whereType<String>()
        .where((s) => s.isNotEmpty)
        .toSet();
    await services.db.pruneMissingLocalTracksInFolder(folderPath, existingPaths);
    await services.db.upsertLocalFolder(folderPath, scanned.length);
    await refreshLibrary();
    if (scanned.isNotEmpty) _scheduleAutoSync();
    if (scanned.isNotEmpty && state.sync.isAuthenticated && !state.offlineMode) {
      showToast(
        'Просканировано треков: ${scanned.length}',
        isSuccess: true,
        actionLabel: 'Загрузить в облако',
        onAction: () => uploadFolderToCloud(folderPath),
      );
    } else {
      showToast('Просканировано треков: ${scanned.length}', isSuccess: true);
    }
  }

  Future<void> addLocalFolders(List<String> folderPaths) async {
    final cleaned = folderPaths.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (cleaned.isEmpty) return;
    if (Platform.isAndroid) {
      final granted = await AndroidPermissions.requestAudioPermission();
      if (!granted) {
        showToast('Нет разрешения на доступ к аудиофайлам', isError: true);
        return;
      }
    }
    String? coverCache;
    try {
      final base = await getApplicationSupportDirectory();
      coverCache = p.join(base.path, 'covers');
    } catch (_) {}

    var totalTracks = 0;
    final addedTracks = <SonaTrack>[];
    for (final folderPath in cleaned) {
      final scanned = await _scanSingleFolder(folderPath, coverCache);
      await services.db.upsertTracksBatch(scanned);
      final existingPaths = scanned
          .map((t) => t.localPath)
          .whereType<String>()
          .where((s) => s.isNotEmpty)
          .toSet();
      await services.db.pruneMissingLocalTracksInFolder(folderPath, existingPaths);
      await services.db.upsertLocalFolder(folderPath, scanned.length);
      totalTracks += scanned.length;
      addedTracks.addAll(scanned);
    }
    await refreshLibrary();
    if (totalTracks > 0) _scheduleAutoSync();
    if (totalTracks > 0 && state.sync.isAuthenticated && !state.offlineMode) {
      showToast(
        'Добавлено папок: ${cleaned.length} ($totalTracks треков)',
        isSuccess: true,
        actionLabel: 'Загрузить в облако',
        onAction: () => uploadTracksToCloud(addedTracks),
      );
    } else {
      showToast('Добавлено папок: ${cleaned.length} ($totalTracks треков)', isSuccess: true);
    }
  }

  Future<void> removeLocalFolder(String folderPath) async {
    final removed = await services.db.removeLocalFolder(folderPath);
    await refreshLibrary();
    if (removed > 0) _scheduleAutoSync();
    showToast('Папка удалена (скрыто локальных треков: $removed)');
  }

  Future<void> search(String query) async {
    final seq = ++_searchSeq;
    final trimmed = query.trim();
    state = state.copyWith(searchQuery: trimmed, isSearching: true);

    final localTracks = await services.db.searchLocalTracks(trimmed, filter: state.sourceFilter);
    if (!mounted || seq != _searchSeq) return;
    final localPlaylists = trimmed.isEmpty
        ? const <SonaRemotePlaylist>[]
        : state.playlists
            .where((pl) => pl.name.toLowerCase().contains(trimmed.toLowerCase()))
            .map((pl) => SonaRemotePlaylist(
                  id: pl.id,
                  title: pl.name,
                  subtitle: '${formatTrackCountRu(pl.trackCount)} • Локальный плейлист',
                  isLocal: true,
                ))
            .toList(growable: false);

    SearchResults remote = const SearchResults();
    bool onlineFailed = false;
    final allowOnline = !state.offlineMode &&
        state.sourceFilter != SourceFilter.local &&
        state.sourceFilter != SourceFilter.offline &&
        state.searchSourceFilter != SearchSourceFilter.local;

    if (trimmed.isNotEmpty) {
      try {
        final ms = services.musicSource;
        if (ms is CompositeMusicSource) {
          remote = await ms.searchFiltered(
            trimmed,
            filter: allowOnline ? state.searchSourceFilter : SearchSourceFilter.local,
            limit: 25,
            allowOnline: allowOnline,
          );
        } else if (allowOnline) {
          remote = await ms.search(trimmed, limit: 25);
        }
      } catch (_) {
        onlineFailed = true;
      }
    }

    final includeLocal = state.searchSourceFilter == SearchSourceFilter.all ||
        state.searchSourceFilter == SearchSourceFilter.local;
    final combinedTracks = [
      if (includeLocal) ...localTracks,
      ...remote.tracks,
    ];
    final merged = deduplicateAndRankTracks(combinedTracks, trimmed);

    // Build local album hints if user searches offline/locally
    final albums = List<SonaAlbum>.from(remote.albums);
    if (albums.isEmpty && merged.isNotEmpty) {
      final seenAlbums = <String>{};
      for (final t in merged) {
        final key = t.album.toLowerCase();
        if (t.album.isNotEmpty && t.album != 'Single' && t.album != 'YouTube' && t.album != 'SoundCloud' && seenAlbums.add(key)) {
          albums.add(SonaAlbum(
            id: t.albumId ?? 'local_alb_$key',
            title: t.album,
            artist: t.artist,
            artworkUrl: t.artworkUrl,
          ));
        }
      }
    }

    final artists = List<SonaArtist>.from(remote.artists);
    if (artists.isEmpty && merged.isNotEmpty) {
      final seenArtists = <String>{};
      for (final t in merged) {
        final key = t.artist.toLowerCase();
        if (t.artist.isNotEmpty && t.artist != 'Unknown Artist' && seenArtists.add(key)) {
          artists.add(SonaArtist(
            id: 'local_art_$key',
            name: t.artist,
            artworkUrl: t.artworkUrl,
          ));
        }
      }
    }

    if (!mounted || seq != _searchSeq) return;
    state = state.copyWith(
      isSearching: false,
      searchResults: SearchResults(
        tracks: merged,
        albums: albums,
        artists: artists,
        playlists: [...localPlaylists, ...remote.playlists],
      ),
    );

    if (onlineFailed || (allowOnline && trimmed.isNotEmpty && remote.isEmpty && state.searchSourceFilter != SearchSourceFilter.all)) {
      showToast('Онлайн-поиск временно недоступен — показаны локальные результаты', isError: true);
    }
  }

  void setSourceFilter(SourceFilter filter) {
    state = state.copyWith(sourceFilter: filter);
    if (state.searchQuery.isNotEmpty) {
      unawaited(search(state.searchQuery));
    }
  }

  void setSearchSourceFilter(SearchSourceFilter filter) {
    state = state.copyWith(
      searchSourceFilter: filter,
      sourceFilter: filter == SearchSourceFilter.local ? SourceFilter.local : SourceFilter.all,
    );
    if (state.searchQuery.isNotEmpty) {
      unawaited(search(state.searchQuery));
    }
  }

  Future<void> setLocaleCode(String code) async {
    final normalized = (code == 'ru' || code == 'en') ? code : 'system';
    await services.db.setSetting('app_locale', normalized);
    state = state.copyWith(localeCode: normalized);
    _scheduleAutoSync();
  }

  Future<void> setOfflineMode(bool enabled) async {
    await services.db.setSetting('offline_mode', enabled ? '1' : '0');
    state = state.copyWith(offlineMode: enabled);
  }

  Future<void> setAutoCache(bool enabled) async {
    await services.db.setSetting('auto_cache', enabled ? '1' : '0');
    state = state.copyWith(autoCachePlayed: enabled);
    _scheduleAutoSync();
  }

  Future<void> setCacheLimitGb(double gb) async {
    final clamped = gb.clamp(0.5, 32.0);
    await services.db.setSetting('cache_limit_gb', clamped.toStringAsFixed(1));
    state = state.copyWith(cacheLimitGb: clamped);
    _scheduleAutoSync();
  }

  Future<void> setMinimizeToTray(bool enabled) async {
    await services.db.setSetting('minimize_to_tray', enabled ? '1' : '0');
    services.tray?.minimizeToTrayOnClose = enabled;
    state = state.copyWith(minimizeToTray: enabled);
    _scheduleAutoSync();
  }

  Future<void> setThemeMode(SonaThemeMode mode) async {
    await services.db.setSetting('theme_mode', mode.name);
    unawaited(WindowThemeBridge.applyThemeMode(mode));
    state = state.copyWith(themeMode: mode);
    _scheduleAutoSync();
  }

  void clearSearch() {
    state = state.copyWith(
      searchQuery: '',
      isSearching: false,
      searchResults: const SearchResults(),
    );
  }

  Future<void> downloadTracks(List<SonaTrack> tracks) async {
    final toDownload = tracks.where((t) => !t.isOfflineAvailable).toList();
    if (toDownload.isEmpty) {
      showToast('Все треки уже доступны оффлайн', isSuccess: true);
      return;
    }
    showToast('Скачивание (${toDownload.length})...');
    var done = 0;
    for (final t in toDownload) {
      await downloadTrack(t, showFeedback: false);
      done++;
    }
    showToast('Скачано: $done', isSuccess: true);
  }

  void openNowPlaying({bool? expandQueue, bool focusLyrics = false}) {
    final nextSeq = focusLyrics ? state.nowPlayingLyricsFocusSeq + 1 : state.nowPlayingLyricsFocusSeq;
    state = state.copyWith(
      nowPlayingQueueExpanded: expandQueue ?? state.nowPlayingQueueExpanded,
      nowPlayingLyricsFocusSeq: nextSeq,
    );
    navigateDesktop(DesktopRoute.nowPlaying);
  }

  void setNowPlayingQueueExpanded(bool expanded) {
    state = state.copyWith(nowPlayingQueueExpanded: expanded);
  }

  Future<String?> createPlaylist(String name, {List<SonaTrack> tracks = const []}) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return null;
    final id = 'pl_${const Uuid().v4().substring(0, 8)}';
    await services.db.createPlaylist(id, trimmed);
    if (tracks.isNotEmpty) {
      await services.db.upsertTracksBatch(tracks);
      await services.db.addTracksToPlaylist(id, tracks.map((t) => t.id).toList());
    }
    await refreshLibrary();
    showToast('Плейлист «$trimmed» создан', isSuccess: true);
    _scheduleAutoSync();
    return id;
  }

  Future<void> openPlaylist(String playlistId, {bool navigateDesktopRoute = true}) async {
    final tracks = await services.db.getPlaylistTracks(playlistId);
    state = state.copyWith(
      selectedPlaylistId: playlistId,
      selectedPlaylistTracks: tracks,
    );
    if (navigateDesktopRoute) {
      navigateDesktop(DesktopRoute.playlist);
    }
  }

  Future<void> renamePlaylist(String playlistId, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    await services.db.renamePlaylist(playlistId, trimmed);
    await refreshLibrary();
    showToast('Плейлист переименован', isSuccess: true);
    _scheduleAutoSync();
  }

  Future<void> deletePlaylist(String playlistId) async {
    await services.db.deletePlaylist(playlistId);
    final wasSelected = state.selectedPlaylistId == playlistId;
    await refreshLibrary();
    if (wasSelected) {
      state = state.copyWith(
        clearSelectedPlaylist: true,
        selectedPlaylistTracks: const [],
      );
      if (state.desktopRoute == DesktopRoute.playlist) {
        navigateDesktop(DesktopRoute.library);
      }
    }
    showToast('Плейлист удалён');
    _scheduleAutoSync();
  }

  Future<void> addTracksToPlaylist(String playlistId, List<SonaTrack> tracks) async {
    if (tracks.isEmpty) return;
    await services.db.upsertTracksBatch(tracks);
    await services.db.addTracksToPlaylist(playlistId, tracks.map((t) => t.id).toList());
    await refreshLibrary();
    final plName = state.playlists
        .where((p) => p.id == playlistId)
        .map((p) => p.name)
        .firstOrNull;
    showToast(
      plName != null
          ? 'Добавлено в «$plName»: ${tracks.length}'
          : 'Добавлено в плейлист: ${tracks.length}',
      isSuccess: true,
    );
    _scheduleAutoSync();
  }

  Future<void> removeTrackFromPlaylist(String playlistId, String trackId) async {
    await services.db.removeTrackFromPlaylist(playlistId, trackId);
    await refreshLibrary();
    showToast('Трек удалён из плейлиста');
    _scheduleAutoSync();
  }

  Future<void> downloadPlaylist(String playlistId) async {
    final tracks = await services.db.getPlaylistTracks(playlistId);
    final toDownload = tracks.where((t) => !t.isOfflineAvailable).toList();
    if (toDownload.isEmpty) {
      showToast('Все треки плейлиста уже доступны оффлайн', isSuccess: true);
      return;
    }
    showToast('Скачивание плейлиста (${formatTrackCountRu(toDownload.length)})...');
    var done = 0;
    for (final t in toDownload) {
      await downloadTrack(t, showFeedback: false);
      done++;
    }
    showToast('Плейлист скачан (${formatTrackCountRu(done)})', isSuccess: true);
  }

  Future<void> openAlbum(SonaAlbum album, {bool navigateDesktopRoute = true}) async {
    final seq = ++_albumSeq;
    final localMatches = state.tracks
        .where((t) => t.album.toLowerCase() == album.title.toLowerCase())
        .toList();
    state = state.copyWith(
      selectedAlbum: album,
      selectedAlbumTracks: localMatches.isNotEmpty ? localMatches : album.tracks,
      isLoadingAlbum: album.id.startsWith('MPREb_') ||
          album.id.startsWith('VL') ||
          album.id.startsWith('PL') ||
          album.id.startsWith('RDCLAK'),
    );
    if (navigateDesktopRoute) {
      navigateDesktop(DesktopRoute.album);
    }

    if (!state.offlineMode &&
        (album.id.startsWith('MPREb_') ||
            album.id.startsWith('VL') ||
            album.id.startsWith('PL') ||
            album.id.startsWith('RDCLAK'))) {
      try {
        final remote = await services.musicSource.getAlbumTracks(album.id);
        if (!mounted || seq != _albumSeq) return;
        final seen = <String>{};
        final merged = <SonaTrack>[];
        for (final t in [...localMatches, ...remote]) {
          if (seen.add(t.id)) merged.add(t);
        }
        state = state.copyWith(
          selectedAlbumTracks: merged,
          isLoadingAlbum: false,
        );
      } catch (_) {
        if (!mounted || seq != _albumSeq) return;
        state = state.copyWith(isLoadingAlbum: false);
        showToast('Не удалось загрузить треки альбома', isError: true);
      }
    } else {
      state = state.copyWith(isLoadingAlbum: false);
    }
  }

  Future<void> openAlbumForTrack(SonaTrack track, {bool navigateDesktopRoute = true}) async {
    final albumTitle = track.album.trim();
    final album = SonaAlbum(
      id: track.albumId ?? 'local_alb_${albumTitle.toLowerCase()}',
      title: albumTitle.isEmpty ? 'Single' : albumTitle,
      artist: track.artist,
      artworkUrl: track.artworkUrl,
      tracks: [track],
    );
    await openAlbum(album, navigateDesktopRoute: navigateDesktopRoute);
  }

  Future<void> downloadAlbum(SonaAlbum album) async {
    var tracks = album.tracks;
    if (tracks.isEmpty &&
        !state.offlineMode &&
        (album.id.startsWith('MPREb_') ||
            album.id.startsWith('VL') ||
            album.id.startsWith('PL'))) {
      tracks = await services.musicSource.getAlbumTracks(album.id);
    }
    if (tracks.isEmpty) {
      tracks = state.tracks
          .where((t) => t.album.toLowerCase() == album.title.toLowerCase())
          .toList();
    }
    if (tracks.isEmpty) {
      tracks = state.searchResults.tracks
          .where((t) => t.album.toLowerCase() == album.title.toLowerCase())
          .toList();
    }
    final toDownload = tracks.where((t) => !t.isOfflineAvailable).toList();
    if (toDownload.isEmpty) {
      showToast('Все треки альбома уже доступны оффлайн', isSuccess: true);
      return;
    }
    showToast('Загрузка альбома «${album.title}» (${formatTrackCountRu(toDownload.length)})...');
    for (final t in toDownload) {
      await downloadTrack(t, showFeedback: false);
    }
    showToast('Альбом «${album.title}» скачан (${toDownload.length})', isSuccess: true);
  }

  Future<void> downloadAlbumForTrack(SonaTrack track) async {
    final albumTitle = track.album.trim();
    final matchingFromSearch = state.searchResults.tracks
        .where((t) => t.album.toLowerCase() == albumTitle.toLowerCase())
        .toList();
    final album = SonaAlbum(
      id: track.albumId ?? 'local_alb_${albumTitle.toLowerCase()}',
      title: albumTitle.isEmpty ? track.title : albumTitle,
      artist: track.artist,
      artworkUrl: track.artworkUrl,
      tracks: matchingFromSearch.length > 1 ? matchingFromSearch : const [],
    );
    if (album.tracks.isEmpty && !album.id.startsWith('MPREb_')) {
      final fallback = matchingFromSearch.isNotEmpty ? matchingFromSearch : [track];
      showToast('Загрузка альбома «${album.title}» (${formatTrackCountRu(fallback.length)})...');
      for (final t in fallback) {
        await downloadTrack(t, showFeedback: false);
      }
      showToast('Готово: скачано ${formatTrackCountRu(fallback.length)}', isSuccess: true);
      return;
    }
    await downloadAlbum(album);
  }

  Future<void> saveQueueAsPlaylist(String name) async {
    final items = services.audio.queueItems.value;
    if (items.isEmpty) {
      showToast('Очередь пуста — нечего сохранять', isError: true);
      return;
    }
    final tracks = items.map((e) => e.track).toList(growable: false);
    await createPlaylist(name, tracks: tracks);
  }

  /// Saves imported tracks into a new or existing playlist, optionally queues
  /// offline downloads, and triggers delta sync when authenticated and online.
  Future<String?> commitImportedPlaylist({
    String? existingPlaylistId,
    required String newPlaylistName,
    required List<SonaTrack> tracks,
    bool downloadOffline = false,
  }) async {
    if (tracks.isEmpty) return existingPlaylistId;
    String? targetId = existingPlaylistId;
    if (targetId == null || targetId.isEmpty) {
      final safeName = newPlaylistName.trim().isEmpty
          ? 'Импортированный плейлист'
          : newPlaylistName.trim();
      targetId = await createPlaylist(safeName, tracks: tracks);
    } else {
      await addTracksToPlaylist(targetId, tracks);
    }

    if (targetId != null && downloadOffline) {
      unawaited(downloadPlaylist(targetId));
    }
    if (!state.offlineMode && state.sync.isAuthenticated) {
      unawaited(syncNow());
    }
    return targetId;
  }

  /// Exports a playlist as `.m3u8` or `.json` backup via FilePicker.
  Future<void> exportPlaylist(SonaPlaylist playlist, {required bool asJson}) async {
    try {
      final tracks = await services.db.getPlaylistTracks(playlist.id);
      if (tracks.isEmpty) {
        showToast('Плейлист пуст — нечего экспортировать', isError: true);
        return;
      }
      final ext = asJson ? 'json' : 'm3u8';
      final content = asJson
          ? exportPlaylistToJson(playlist.name, tracks)
          : exportPlaylistToM3u8(playlist.name, tracks);
      final safeFile = playlist.name
          .replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_')
          .trim();
      final fileName = '${safeFile.isEmpty ? 'playlist' : safeFile}.$ext';

      final bytes = utf8.encode(content);
      final isMobile = Platform.isAndroid || Platform.isIOS;
      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Экспортировать плейлист',
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: [ext],
        bytes: isMobile ? bytes : null,
      );

      if (savedPath != null && savedPath.isNotEmpty) {
        if (!isMobile) {
          final targetPath = savedPath.toLowerCase().endsWith('.$ext')
              ? savedPath
              : '$savedPath.$ext';
          await File(targetPath).writeAsString(content, encoding: utf8);
        }
        showToast('Плейлист экспортирован ($fileName)', isSuccess: true);
      }
    } catch (e) {
      showToast('Ошибка экспорта: $e', isError: true);
    }
  }

  /// Opens the Search screen and executes a query (used by "Найти вручную").
  void openManualSearch(String query, {bool isMobile = false}) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    if (isMobile) {
      setMobileTab(MobileTab.search);
    } else {
      navigateDesktop(DesktopRoute.search);
    }
    unawaited(search(trimmed));
  }

  Future<void> loadLyricsFor(SonaTrack track) async {
    if (_lastLyricsTrackId == track.id && !state.lyrics.isEmpty) return;
    _lastLyricsTrackId = track.id;
    state = state.copyWith(isLoadingLyrics: true, lyrics: const LyricsResult());

    // 1. Check local sidecar .lrc file next to audio file (works offline, zero network)
    final localPath = track.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      for (final ext in const ['.lrc', '.LRC']) {
        final lrcPath = p.setExtension(localPath, ext);
        final lrcFile = File(lrcPath);
        if (await lrcFile.exists()) {
          try {
            final content = await lrcFile.readAsString();
            if (content.trim().isNotEmpty) {
              final parsed = parseLrcString(content);
              state = state.copyWith(
                isLoadingLyrics: false,
                lyrics: parsed.isNotEmpty
                    ? LyricsResult(syncedLines: parsed, rawLrc: content)
                    : LyricsResult(plainLyrics: content),
              );
              return;
            }
          } catch (_) {}
        }
      }
    }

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

  Future<void> refreshCloudQuota() async {
    if (state.offlineMode || !state.sync.isAuthenticated) return;
    try {
      final q = await services.cloud.fetchQuota(state.sync.serverUrl);
      state = state.copyWith(cloudQuota: q);
    } catch (_) {}
  }

  Future<void> uploadTrackToCloud(SonaTrack track, {bool showFeedback = true}) async {
    if (!state.sync.isAuthenticated) {
      if (showFeedback) showToast('Войдите в аккаунт для загрузки в облако', isError: true);
      return;
    }
    if (state.offlineMode) {
      if (showFeedback) showToast('Отключите оффлайн-режим для загрузки в облако', isError: true);
      return;
    }
    if (!track.hasLocalFile) {
      if (showFeedback) showToast('Локальный файл не найден на этом устройстве', isError: true);
      return;
    }
    try {
      final quota = await services.cloud.uploadTrack(track, serverUrl: state.sync.serverUrl);
      await _refreshCachedCloudAuth();
      state = state.copyWith(cloudQuota: quota);
      await refreshLibrary();
      if (showFeedback) {
        showToast('Загружено в облако: ${track.title}', isSuccess: true);
      }
    } on CloudQuotaExceededException catch (e) {
      if (showFeedback) showToast(e.message, isError: true);
      rethrow;
    } on CloudFileTooLargeException catch (e) {
      if (showFeedback) showToast(e.message, isError: true);
    } on CloudUploadCancelledException {
      if (showFeedback) showToast('Загрузка отменена');
    } catch (e) {
      if (showFeedback) showToast('Ошибка загрузки в облако: «${track.title}»', isError: true);
    }
  }

  Future<void> uploadTracksToCloud(List<SonaTrack> tracks) async {
    if (!state.sync.isAuthenticated) {
      showToast('Войдите в аккаунт для загрузки в облако', isError: true);
      return;
    }
    if (state.offlineMode) {
      showToast('Отключите оффлайн-режим для загрузки в облако', isError: true);
      return;
    }
    final eligible = tracks.where((t) => t.hasLocalFile && !t.cloudSynced).toList(growable: false);
    if (eligible.isEmpty) {
      showToast('Все локальные треки уже в облаке', isSuccess: true);
      return;
    }
    showToast('Загрузка в облако (${formatTrackCountRu(eligible.length)})...');
    var uploaded = 0;
    for (final t in eligible) {
      try {
        await uploadTrackToCloud(t, showFeedback: false);
        final status = services.cloud.uploads.value[t.id]?.status;
        if (status == 'completed') uploaded++;
      } on CloudQuotaExceededException catch (e) {
        showToast(e.message, isError: true);
        return;
      } catch (_) {}
    }
    showToast('Загружено в облако: ${formatTrackCountRu(uploaded)}', isSuccess: uploaded > 0);
  }

  Future<void> uploadFolderToCloud(String folderPath) async {
    final tracks = await services.db.getLocalTracksInFolder(folderPath);
    if (tracks.isEmpty) {
      showToast('В этой папке нет локальных треков', isError: true);
      return;
    }
    await uploadTracksToCloud(tracks);
  }

  Future<void> setAutoCleanupCloudAfterDownload(bool enabled) async {
    state = state.copyWith(autoCleanupCloudAfterDownload: enabled);
    await services.db.setSetting('cloud_auto_cleanup_after_download', enabled ? '1' : '0');
  }

  Future<List<SonaTrack>> getReclaimableCloudTracks() async {
    final candidates = await services.db.getReclaimableCloudTracks();
    return candidates.where((t) {
      final local = t.localPath;
      if (local != null && local.isNotEmpty && File(local).existsSync()) return true;
      final cached = t.cachedPath;
      if (t.isDownloaded && cached != null && cached.isNotEmpty && File(cached).existsSync()) {
        return true;
      }
      return false;
    }).toList(growable: false);
  }

  Future<int> reclaimCloudSpace(List<SonaTrack> tracks) async {
    if (!state.sync.isAuthenticated) {
      showToast('Войдите в аккаунт для управления облаком', isError: true);
      return 0;
    }
    if (state.offlineMode) {
      showToast('Отключите оффлайн-режим для освобождения облака', isError: true);
      return 0;
    }
    if (tracks.isEmpty) return 0;

    var freed = 0;
    CloudQuotaInfo? latestQuota = state.cloudQuota;
    for (final t in tracks) {
      try {
        // Ensure artwork is cached locally before deleting the R2 object.
        final art = t.effectiveArtworkUrl;
        if (art != null && art.contains('/api/v1/cloud/artwork/')) {
          final cachedArt = await ArtworkCache.cacheArtwork(art);
          if (cachedArt != null) {
            await services.db.setLocalArtworkUrl(t.id, cachedArt);
          }
        }
        latestQuota = await services.cloud.deleteCloudTrack(t, serverUrl: state.sync.serverUrl);
        freed++;
      } catch (e) {
        debugPrint('Reclaim cloud track failed for ${t.id}: $e');
      }
    }
    if (latestQuota != null) {
      state = state.copyWith(cloudQuota: latestQuota);
    }
    await refreshLibrary();
    showToast(
      freed > 0
          ? 'Освобождено в облаке: ${formatTrackCountRu(freed)} (локальные файлы сохранены)'
          : 'Не удалось освободить место в облаке',
      isSuccess: freed > 0,
      isError: freed == 0,
    );
    return freed;
  }

  Future<void> deleteTrackFromCloud(SonaTrack track) async {
    if (!state.sync.isAuthenticated) return;
    try {
      final quota = await services.cloud.deleteCloudTrack(track, serverUrl: state.sync.serverUrl);
      state = state.copyWith(cloudQuota: quota);
      await refreshLibrary();
      showToast('Удалено из облака: ${track.title}');
    } catch (_) {
      showToast('Не удалось удалить трек из облака', isError: true);
    }
  }

  void cancelCloudUpload(String trackId) {
    services.cloud.cancelUpload(trackId);
  }

  Future<void> cancelDownload(String trackId) =>
      services.downloads.cancelDownload(trackId);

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
      _authEpoch++;
      state = state.copyWith(sync: next);
      await _refreshCachedCloudAuth();
      await syncNow();
      unawaited(refreshCloudQuota());
    } catch (e) {
      state = state.copyWith(
        sync: state.sync.copyWith(isSyncing: false, error: 'Ошибка входа: $e'),
      );
      showToast('Ошибка входа: $e', isError: true);
    }
  }

  Future<void> logout() async {
    _authEpoch++;
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
    await services.sync.logout();
    _cachedCloudJwt = null;
    state = state.copyWith(
      sync: SyncState(serverUrl: state.sync.serverUrl),
      clearCloudQuota: true,
      clearRemotePlaybackOffer: true,
    );
    showToast('Вы вышли из аккаунта');
  }

  Future<void> syncNow({bool silent = false, bool forcePlaybackState = false}) async {
    if (state.offlineMode || !state.sync.isAuthenticated) return;
    if (_isSyncRunning) {
      _syncPending = true;
      return;
    }
    _isSyncRunning = true;
    final epoch = _authEpoch;
    state = state.copyWith(sync: state.sync.copyWith(isSyncing: true, error: null));
    try {
      final curTrack = services.audio.currentTrack.value;
      final lastInteraction = services.audio.lastPlaybackInteractionAt;
      final now = DateTime.now();
      final canSendPs = curTrack != null &&
          lastInteraction != null &&
          (forcePlaybackState ||
              (_playbackStateDirty &&
                  (_lastPlaybackStatePushedAt == null ||
                      now.difference(_lastPlaybackStatePushedAt!) >= _playbackStateMinInterval)));

      Map<String, dynamic>? localPs;
      if (canSendPs) {
        final platformLabel = Platform.isWindows
            ? 'Windows'
            : Platform.isLinux
                ? 'Linux'
                : Platform.isAndroid
                    ? 'Android'
                    : Platform.isIOS
                        ? 'iOS'
                        : 'Desktop';
        localPs = {
          'track_id': curTrack.id,
          'position_ms': services.audio.progress.value.position.inMilliseconds,
          'queue_json': jsonEncode({
            'device_id': state.sync.currentDeviceId ?? '',
            'device_name': 'Sona $platformLabel',
            'track': {
              'id': curTrack.id,
              'source_type': curTrack.sourceType.name,
              'title': curTrack.title,
              'artist': curTrack.artist,
              'album': curTrack.album,
              'duration_ms': curTrack.durationMs,
              'format': curTrack.format,
              if (SonaTrack.sanitizeRemoteArtworkUrl(curTrack.artworkUrl,
                      cloudArtworkUrl: curTrack.cloudArtworkUrl) !=
                  null)
                'artwork_url': SonaTrack.sanitizeRemoteArtworkUrl(curTrack.artworkUrl,
                    cloudArtworkUrl: curTrack.cloudArtworkUrl),
            },
            'queue_ids': services.audio.queue.value.map((t) => t.id).take(50).toList(growable: false),
          }),
          'updated_at': lastInteraction.toUtc().toIso8601String(),
        };
      }

      final next = await services.sync.syncDelta(state.sync, localPlaybackState: localPs);
      if (!mounted || epoch != _authEpoch) return;
      if (localPs != null) {
        _lastPlaybackStatePushedAt = DateTime.now();
        _playbackStateDirty = false;
      }

      final settings = await services.db.getAllSettings();
      if (!mounted || epoch != _authEpoch) return;
      final themeStr = settings['theme_mode'] ?? state.themeMode.name;
      final themeMode = SonaThemeMode.values.firstWhere(
        (m) => m.name == themeStr,
        orElse: () => state.themeMode,
      );
      final minToTray = (settings['minimize_to_tray'] ?? (state.minimizeToTray ? '1' : '0')) == '1';
      services.tray?.minimizeToTrayOnClose = minToTray;
      services.audio.applySyncedAudioPreferences(settings);
      unawaited(WindowThemeBridge.applyThemeMode(themeMode));

      await _refreshCachedCloudAuth();
      try {
        await services.downloads.reconcileOfflineFolder();
      } catch (_) {}
      await refreshLibrary();
      if (!mounted || epoch != _authEpoch) return;
      state = state.copyWith(
        sync: next,
        themeMode: themeMode,
        minimizeToTray: minToTray,
        autoCachePlayed: settings['auto_cache'] == '1',
        cacheLimitGb: double.tryParse(settings['cache_limit_gb'] ?? '') ?? state.cacheLimitGb,
        remotePlaybackOffer: _parseRemotePlaybackOffer(settings, next.currentDeviceId),
      );
      unawaited(refreshCloudQuota());
      if (!silent) {
        showToast('Синхронизация завершена', isSuccess: true);
      }
    } on SyncUnauthorizedException catch (e) {
      if (!mounted || epoch != _authEpoch) return;
      _autoSyncTimer?.cancel();
      _autoSyncTimer = null;
      _cachedCloudJwt = null;
      state = state.copyWith(
        sync: SyncState(serverUrl: state.sync.serverUrl, error: e.message),
        clearCloudQuota: true,
        clearRemotePlaybackOffer: true,
      );
      showToast('Сессия завершена: устройство было отозвано', isError: true);
    } catch (e) {
      state = state.copyWith(
        sync: state.sync.copyWith(isSyncing: false, error: 'Нет связи с сервером'),
      );
      if (!silent) {
        showToast('Ошибка синхронизации: нет связи с сервером', isError: true);
      }
    } finally {
      _isSyncRunning = false;
      if (_syncPending && state.sync.isAuthenticated && !state.offlineMode) {
        _syncPending = false;
        _scheduleAutoSync();
      } else {
        _syncPending = false;
      }
    }
  }

  Future<void> revokeDevice(String deviceId) async {
    if (!state.sync.isAuthenticated) return;
    try {
      final updated = await services.sync.revokeDevice(state.sync, deviceId);
      state = state.copyWith(sync: state.sync.copyWith(devices: updated));
      showToast('Устройство отключено');
    } catch (e) {
      showToast('Не удалось отключить устройство', isError: true);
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
