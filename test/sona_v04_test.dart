import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/import/playlist_import_service.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sync/sync_service.dart';
import 'package:sona/core/utils/local_track_id.dart';
import 'package:sona/core/utils/ru_plurals.dart';

class _MockAdapter implements HttpClientAdapter {
  _MockAdapter(this.handler);
  final ResponseBody Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

class _RetryMusicSource implements MusicSource {
  final List<Set<String>> seenExcludes = [];
  final List<String?> invalidatedRoutes = [];

  @override
  String get id => 'retry';
  @override
  String get displayName => 'Retry';
  @override
  bool supportsTrack(SonaTrack track) => true;
  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) async => const [];
  @override
  Future<SearchResults> search(String query, {int limit = 20}) async => const SearchResults();
  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async => null;

  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {
    invalidatedRoutes.add(failedRoute);
  }

  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) async {
    seenExcludes.add(excludeRoutes);
    if (!excludeRoutes.contains('visionOs')) {
      return const ResolvedStream(
        url: 'https://example.com/v1.m3u8',
        codec: 'AAC',
        routeName: 'visionOs',
      );
    }
    return const ResolvedStream(
      url: 'https://example.com/v2.opus',
      codec: 'OPUS',
      routeName: 'ios',
    );
  }
}

ResponseBody _json(Object body, {int status = 200}) => ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: const {
        'content-type': ['application/json']
      },
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SyncService v0.4 fixes', () {
    test('login leaves lastSyncedAt null and first syncDelta pulls full server data', () async {
      final db = await SonaDatabase.openInMemory();
      Map<String, dynamic>? capturedDeltaBody;
      final nowIso = DateTime.now().toUtc().toIso8601String();

      final dio = Dio();
      dio.httpClientAdapter = _MockAdapter((opts) {
        if (opts.path.endsWith('/api/v1/auth/login')) {
          return _json({
            'token': 'fake.jwt.token',
            'user': {'id': 'u1', 'email': 'u@sona.dev', 'display_name': 'Akira'},
            'device_id': 'dev_clean_b',
            'devices': [],
          });
        }
        if (opts.path.endsWith('/api/v1/sync/delta')) {
          capturedDeltaBody = opts.data as Map<String, dynamic>;
          return _json({
            'server_time': nowIso,
            'favorites': [],
            'playlists': [
              {'id': 'pl_remote', 'name': 'Cloud Mix', 'updated_at': nowIso, 'deleted_at': null}
            ],
            'playlist_tracks': [
              {
                'playlist_id': 'pl_remote',
                'track_id': 'yt_cloud123',
                'position': 0,
                'title': 'Cloud Song',
                'artist': 'Cloud Artist',
                'album': 'Cloud Album',
                'duration_ms': 210000,
                'artwork_url': 'https://example.com/cover.jpg',
                'source_type': 'online',
                'format': 'OPUS',
                'updated_at': nowIso,
                'deleted_at': null,
              }
            ],
            'play_history': [],
            'settings': [],
            'devices': [],
          });
        }
        return _json({}, status: 404);
      });

      final sync = SyncService(db: db, dio: dio);
      final loggedIn = await sync.login(
        serverUrl: 'https://sync.test',
        email: 'u@sona.dev',
        password: 'password123',
      );
      expect(loggedIn.lastSyncedAt, isNull);

      final synced = await sync.syncDelta(loggedIn);
      expect(capturedDeltaBody?['since'], isNull);
      expect(synced.lastSyncedAt, isNotNull);

      // Clean device B must immediately see the playlist AND its track metadata!
      final playlists = await db.getPlaylists();
      expect(playlists.length, 1);
      expect(playlists.first.name, 'Cloud Mix');
      final tracks = await db.getPlaylistTracks('pl_remote');
      expect(tracks.length, 1);
      expect(tracks.first.title, 'Cloud Song');
      expect(tracks.first.artist, 'Cloud Artist');
      expect(tracks.first.durationMs, 210000);
      await db.close();
    });

    test('revoked device (401 on delta & refresh) clears token and throws SyncUnauthorizedException', () async {
      final db = await SonaDatabase.openInMemory();
      await db.setSetting('fallback_sona_jwt_token', 'old.jwt.token');
      await db.setSetting('sync_last_at', DateTime.now().toUtc().toIso8601String());

      final dio = Dio();
      dio.httpClientAdapter = _MockAdapter((opts) {
        return _json({'error': 'Device revoked'}, status: 401);
      });

      final sync = SyncService(db: db, dio: dio);
      await expectLater(
        () => sync.syncDelta(const SyncState(
          isAuthenticated: true,
          serverUrl: 'https://sync.test',
        )),
        throwsA(isA<SyncUnauthorizedException>()),
      );
      expect(await db.getSetting('fallback_sona_jwt_token'), '');
      expect(await db.getSetting('sync_last_at'), '');
      await db.close();
    });

    test('Free-tier auto-sync policy ignores EQ slider drags and volume/progress ticks', () {
      expect(SyncService.shouldTriggerAutoSyncForKey('audio_eq_gains'), isFalse);
      expect(SyncService.shouldTriggerAutoSyncForKey('audio_eq_preamp'), isFalse);
      expect(SyncService.shouldTriggerAutoSyncForKey('audio_volume'), isFalse);
      expect(SyncService.shouldTriggerAutoSyncForKey('audio_position_ms'), isFalse);
      expect(SyncService.shouldTriggerAutoSyncForKey('audio_queue_ids'), isFalse);
      expect(SyncService.shouldTriggerAutoSyncForKey('theme_mode'), isTrue);
      expect(SyncService.shouldTriggerAutoSyncForKey('audio_eq_preset'), isTrue);
      expect(SyncService.shouldTriggerAutoSyncForKey('audio_gapless'), isTrue);
    });
  });

  group('Russian plurals & queue naming', () {
    test('formatTrackCountRu handles Russian grammatical cases', () {
      expect(formatTrackCountRu(0), '0 треков');
      expect(formatTrackCountRu(1), '1 трек');
      expect(formatTrackCountRu(2), '2 трека');
      expect(formatTrackCountRu(4), '4 трека');
      expect(formatTrackCountRu(5), '5 треков');
      expect(formatTrackCountRu(11), '11 треков');
      expect(formatTrackCountRu(14), '14 треков');
      expect(formatTrackCountRu(21), '21 трек');
      expect(formatTrackCountRu(22), '22 трека');
      expect(formatTrackCountRu(25), '25 треков');
      expect(formatTrackCountRu(101), '101 трек');
      expect(formatTrackCountRu(111), '111 треков');
    });

    test('formatQueuePlaylistName zero-pads hours and minutes', () {
      expect(formatQueuePlaylistName(DateTime(2026, 12, 29, 9, 5)), 'Очередь 09:05');
      expect(formatQueuePlaylistName(DateTime(2026, 12, 29, 14, 5)), 'Очередь 14:05');
    });
  });

  group('Local track ID stability & pruning', () {
    test('localTrackIdForPath is deterministic, normalized, and Cyrillic-safe', () {
      final a = localTrackIdForPath('/music/Кино/Группа крови.flac');
      final b = localTrackIdForPath('/music/Кино/../Кино/Группа крови.flac');
      expect(a, b);
      expect(a, startsWith('local_'));
      expect(a.length, 'local_'.length + 8);
    });

    test('pruneMissingLocalTracksInFolder soft-deletes missing files while keeping existing & online', () async {
      final db = await SonaDatabase.openInMemory();
      await db.upsertTracksBatch(const [
        SonaTrack(
          id: 'loc_keep',
          sourceType: TrackSourceType.local,
          title: 'Keep',
          artist: 'A',
          album: 'Al',
          durationMs: 1000,
          format: 'FLAC',
          localPath: '/lib/rock/keep.flac',
          isDownloaded: true,
        ),
        SonaTrack(
          id: 'loc_gone',
          sourceType: TrackSourceType.local,
          title: 'Gone',
          artist: 'A',
          album: 'Al',
          durationMs: 1000,
          format: 'FLAC',
          localPath: '/lib/rock/gone.flac',
          isDownloaded: true,
        ),
        SonaTrack(
          id: 'online_1',
          sourceType: TrackSourceType.online,
          title: 'Online',
          artist: 'B',
          album: 'Al',
          durationMs: 1000,
          format: 'OPUS',
        ),
      ]);

      final pruned = await db.pruneMissingLocalTracksInFolder('/lib/rock', {'/lib/rock/keep.flac'});
      expect(pruned, 1);
      final remaining = (await db.getAllTracks()).map((t) => t.id).toSet();
      expect(remaining, {'loc_keep', 'online_1'});
      await db.close();
    });

    test('copyWith(clearCachedPath: true) clears cachedPath', () {
      const t = SonaTrack(
        id: 'yt_1',
        sourceType: TrackSourceType.online,
        title: 'T',
        artist: 'A',
        album: 'Al',
        durationMs: 1000,
        format: 'OPUS',
        cachedPath: '/tmp/yt_1.opus',
        isDownloaded: true,
      );
      final cleared = t.copyWith(clearCachedPath: true, isDownloaded: false);
      expect(cleared.cachedPath, isNull);
      expect(cleared.isDownloaded, isFalse);
      expect(cleared.isOfflineAvailable, isFalse);
    });
  });

  group('Sona JSON backup import round-trip', () {
    test('parseSonaJsonBackup restores exported online and local tracks', () async {
      final tmpDir = await Directory.systemTemp.createTemp('sona_json_test_');
      try {
        final localFile = File(p.join(tmpDir.path, 'track.flac'));
        await localFile.writeAsBytes(const [1, 2, 3]);

        final exported = exportPlaylistToJson('Archive Mix', [
          const SonaTrack(
            id: 'yt_abc12345678',
            sourceType: TrackSourceType.online,
            title: 'Veridis Quo',
            artist: 'Daft Punk',
            album: 'Discovery',
            durationMs: 345000,
            format: 'OPUS',
          ),
          SonaTrack(
            id: localTrackIdForPath(localFile.path),
            sourceType: TrackSourceType.local,
            title: 'Local Flac',
            artist: 'Studio',
            album: 'Master',
            durationMs: 200000,
            format: 'FLAC',
            localPath: localFile.path,
            isDownloaded: true,
          ),
        ]);

        final parsed = parseSonaJsonBackup(exported);
        expect(parsed.title, 'Archive Mix');
        expect(parsed.directTracks.length, 2);
        expect(parsed.directTracks.first.id, 'yt_abc12345678');
        expect(parsed.directTracks.last.id, localTrackIdForPath(localFile.path));
        expect(parsed.directTracks.last.sourceType, TrackSourceType.local);
        expect(parsed.seeds, isEmpty);
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });
  });

  group('Audio engine v0.4 safeguards', () {
    test('clamps crossfade to 0..4s and applies synced audio prefs without interrupting track', () async {
      final lc = SonaLifecycleController();
      final source = _RetryMusicSource();
      final engine = SonaAudioEngine(
        musicSource: source,
        lifecycle: lc,
        enableNativePlayer: false,
      );

      engine.setCrossfade(12.0);
      expect(engine.crossfadeSeconds.value, 4.0);

      const t = SonaTrack(
        id: 'yt_1',
        sourceType: TrackSourceType.online,
        title: 'Test',
        artist: 'A',
        album: 'Al',
        durationMs: 180000,
        format: 'OPUS',
      );
      await engine.playTrack(t);
      final beforeRev = engine.seekRevision.value;
      await engine.seek(const Duration(seconds: 12));
      expect(engine.seekRevision.value, greaterThan(beforeRev));

      engine.applySyncedAudioPreferences({
        'audio_eq_preset': 'Bass Boost',
        'audio_gapless': '0',
        'audio_replay_gain': '0',
        'audio_crossfade': '2.5',
      });
      expect(engine.activeEqPreset.value, 'Bass Boost');
      expect(engine.gaplessEnabled.value, isFalse);
      expect(engine.replayGainEnabled.value, isFalse);
      expect(engine.crossfadeSeconds.value, 2.5);
      expect(engine.currentTrack.value?.id, 'yt_1');

      await engine.dispose();
      lc.dispose();
    });
  });
}
