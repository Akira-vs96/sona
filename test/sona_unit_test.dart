import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/rust/dart_fallback_scanner.dart';
import 'package:sona/core/sources/innertube_music_source.dart';
import 'package:sona/core/sources/lrclib_lyrics_service.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sync/sync_service.dart';

class _FakeMusicSource implements MusicSource {
  @override
  String get id => 'fake';
  @override
  String get displayName => 'Fake';
  @override
  bool supportsTrack(SonaTrack track) => true;
  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) async => const [];
  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async =>
      'https://example.com/${track.id}.opus';
  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {}
  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) async =>
      ResolvedStream(url: 'https://example.com/${track.id}.opus', codec: 'OPUS', bitrateKbps: 160);
  @override
  Future<SearchResults> search(String query, {int limit = 20}) async => const SearchResults();
}

class _MockSyncAdapter implements HttpClientAdapter {
  _MockSyncAdapter(this.handler);

  final ResponseBody Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

String _makeTestJwt({required Duration expiresIn}) {
  String b64u(Map<String, dynamic> map) =>
      base64Url.encode(utf8.encode(jsonEncode(map))).replaceAll('=', '');
  final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
  final header = b64u({'alg': 'HS256', 'typ': 'JWT'});
  final payload = b64u({'sub': 'u1', 'email': 'test@sona.dev', 'exp': nowSec + expiresIn.inSeconds});
  return '$header.$payload.sig';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LRC lyrics parser', () {
    test('parses timestamps and locates active index', () {
      const raw = '''
[00:05.00] First line
[00:12.500] Second line
[01:02.25] Third line
''';
      final lines = parseLrcString(raw);
      expect(lines.length, 3);
      expect(lines[0].text, 'First line');
      expect(lines[1].timestamp, const Duration(seconds: 12, milliseconds: 500));
      expect(lines[2].timestamp, const Duration(minutes: 1, seconds: 2, milliseconds: 250));

      final res = LyricsResult(syncedLines: lines, rawLrc: raw);
      expect(res.activeIndexAt(const Duration(seconds: 2)), -1);
      expect(res.activeIndexAt(const Duration(seconds: 6)), 0);
      expect(res.activeIndexAt(const Duration(seconds: 15)), 1);
      expect(res.activeIndexAt(const Duration(minutes: 2)), 2);
    });
  });

  group('InnerTube & Piped JSON parsers', () {
    test('parses Piped search results with honest stream metadata', () {
      final jsonStr = jsonEncode({
        'items': [
          {
            'url': '/watch?v=dQw4w9WgXcQ',
            'title': 'Studio Reference',
            'uploaderName': 'Test Artist',
            'duration': 213,
            'thumbnail': 'https://example.com/art.jpg',
          }
        ]
      });
      final res = parsePipedSearchJson(jsonStr, 10);
      expect(res.tracks.length, 1);
      expect(res.tracks.first.id, 'yt_dQw4w9WgXcQ');
      expect(res.tracks.first.durationMs, 213000);
      expect(res.tracks.first.format, 'STREAM');
      expect(res.tracks.first.bitrateKbps, isNull);
    });

    test('pickBestAudioFormat returns real codec & bitrate without faking FLAC', () {
      final formats = [
        {'mimeType': 'video/mp4', 'bitrate': 1000000, 'url': 'https://vid'},
        {'mimeType': 'audio/webm; codecs="opus"', 'bitrate': 128000, 'audioSampleRate': '48000', 'url': 'https://a128'},
        {'mimeType': 'audio/webm; codecs="opus"', 'bitrate': 256000, 'audioSampleRate': '48000', 'url': 'https://a256'},
        {'mimeType': 'audio/mp4; codecs="mp4a.40.2"', 'bitrate': 192000, 'audioSampleRate': '44100', 'url': 'https://aac192'},
      ];
      final max = pickBestAudioFormat(formats, StreamingQuality.flac)!;
      expect(max.url, 'https://a256');
      expect(max.codec, 'OPUS');
      expect(max.bitrateKbps, 256);
      expect(max.sampleRate, 48000);

      final mid = pickBestAudioFormat(formats, StreamingQuality.kbps320)!;
      expect(mid.codec, 'AAC');
      expect(mid.bitrateKbps, 192);

      expect(pickBestAudioUrl(formats, StreamingQuality.kbps192), 'https://a128');
    });
  });

  group('SonaDatabase (SQLite)', () {
    test('batch inserts 520 tracks and searches quickly', () async {
      final db = await SonaDatabase.openInMemory();
      final batch = List<SonaTrack>.generate(520, (i) {
        return SonaTrack(
          id: 't_$i',
          sourceType: i.isEven ? TrackSourceType.local : TrackSourceType.online,
          title: 'Track Title $i',
          artist: 'Artist ${i % 10}',
          album: 'Album ${i % 5}',
          durationMs: 180000,
          format: i.isEven ? 'FLAC' : 'OPUS',
          isDownloaded: i.isEven,
          isFavorite: i == 42,
        );
      });
      await db.upsertTracksBatch(batch);

      final sw = Stopwatch()..start();
      final hits = await db.searchLocalTracks('Title 42');
      sw.stop();
      expect(hits.any((t) => t.id == 't_42'), isTrue);
      expect(sw.elapsedMilliseconds, lessThan(200));

      await db.createPlaylist('pl_1', 'Studio Mix');
      await db.addTracksToPlaylist('pl_1', ['t_1', 't_2']);
      final playlists = await db.getPlaylists();
      expect(playlists.first.trackCount, 2);

      await db.saveLyricsCache('artist__song', '[00:01.00] Hi', 'Hi');
      final cachedLyrics = await db.getCachedLyrics('artist__song');
      expect(cachedLyrics?.plainLyrics, 'Hi');

      await db.close();
    });

    test('playlist CRUD preserves sequential positions and writes tombstones', () async {
      final db = await SonaDatabase.openInMemory();
      await db.upsertTracksBatch(const [
        SonaTrack(id: 'a', sourceType: TrackSourceType.local, title: 'A', artist: 'Ar', album: 'Al', durationMs: 1000, format: 'FLAC'),
        SonaTrack(id: 'b', sourceType: TrackSourceType.local, title: 'B', artist: 'Ar', album: 'Al', durationMs: 1000, format: 'FLAC'),
        SonaTrack(id: 'c', sourceType: TrackSourceType.local, title: 'C', artist: 'Ar', album: 'Al', durationMs: 1000, format: 'FLAC'),
      ]);

      await db.createPlaylist('pl_crud', 'Initial');
      await db.addTracksToPlaylist('pl_crud', ['a', 'b']);
      await db.addTracksToPlaylist('pl_crud', ['c']);
      final ordered = await db.getPlaylistTracks('pl_crud');
      expect(ordered.map((t) => t.id).toList(), ['a', 'b', 'c']);

      await db.renamePlaylist('pl_crud', 'Renamed Mix');
      expect((await db.getPlaylists()).first.name, 'Renamed Mix');

      await db.removeTrackFromPlaylist('pl_crud', 'b');
      expect((await db.getPlaylistTracks('pl_crud')).map((t) => t.id).toList(), ['a', 'c']);

      final ptSync = await db.getPlaylistTracksForSync();
      final tombB = ptSync.firstWhere((r) => r['track_id'] == 'b');
      expect(tombB['deleted_at'], isNotNull);

      await db.deletePlaylist('pl_crud');
      expect(await db.getPlaylists(), isEmpty);
      final plSync = await db.getPlaylistsForSync();
      expect(plSync.firstWhere((r) => r['id'] == 'pl_crud')['deleted_at'], isNotNull);

      await db.close();
    });

    test('removeLocalFolder respects directory boundaries and keeps online cache', () async {
      final db = await SonaDatabase.openInMemory();
      await db.upsertTracksBatch(const [
        SonaTrack(
          id: 'loc_rock_1',
          sourceType: TrackSourceType.local,
          title: 'Rock 1',
          artist: 'A',
          album: 'Al',
          durationMs: 1000,
          format: 'FLAC',
          localPath: '/music/rock/song1.flac',
          isDownloaded: true,
        ),
        SonaTrack(
          id: 'loc_rock2_1',
          sourceType: TrackSourceType.local,
          title: 'Rock2 1',
          artist: 'A',
          album: 'Al',
          durationMs: 1000,
          format: 'FLAC',
          localPath: '/music/rock2/song2.flac',
          isDownloaded: true,
        ),
        SonaTrack(
          id: 'online_cached',
          sourceType: TrackSourceType.online,
          title: 'Online Cached',
          artist: 'B',
          album: 'Al',
          durationMs: 1000,
          format: 'OPUS',
          cachedPath: '/music/rock/cache.opus',
          isDownloaded: true,
        ),
      ]);
      await db.upsertLocalFolder('/music/rock', 1);
      await db.upsertLocalFolder('/music/rock2', 1);

      final removed = await db.removeLocalFolder('/music/rock');
      expect(removed, 1);

      final remainingIds = (await db.getAllTracks()).map((t) => t.id).toSet();
      expect(remainingIds, {'loc_rock2_1', 'online_cached'});
      await db.close();
    });
  });

  group('SyncService delta-sync tombstones & JWT refresh', () {
    test('sends tombstones, prevents resurrection, and refreshes on 401', () async {
      final db = await SonaDatabase.openInMemory();
      await db.upsertTracksBatch(const [
        SonaTrack(id: 'fav_1', sourceType: TrackSourceType.online, title: 'Fav', artist: 'A', album: 'Al', durationMs: 1000, format: 'OPUS'),
      ]);
      await db.setFavorite('fav_1', true);
      await db.setFavorite('fav_1', false); // tombstone!
      await db.createPlaylist('pl_del', 'Temp');
      await db.deletePlaylist('pl_del'); // tombstone!

      // Seed valid-looking token into fallback storage
      await db.setSetting('fallback_sona_jwt_token', _makeTestJwt(expiresIn: const Duration(days: 10)));

      Map<String, dynamic>? sentDelta;
      var syncCalls = 0;
      var refreshCalls = 0;

      final dio = Dio();
      dio.httpClientAdapter = _MockSyncAdapter((opts) {
        if (opts.path.endsWith('/api/v1/auth/refresh')) {
          refreshCalls++;
          return ResponseBody.fromString(
            jsonEncode({'token': _makeTestJwt(expiresIn: const Duration(days: 30))}),
            200,
            headers: {'content-type': ['application/json']},
          );
        }
        if (opts.path.endsWith('/api/v1/sync/delta')) {
          syncCalls++;
          if (syncCalls == 1) {
            return ResponseBody.fromString(
              jsonEncode({'error': 'expired'}),
              401,
              headers: {'content-type': ['application/json']},
            );
          }
          sentDelta = opts.data as Map<String, dynamic>;
          final futureIso = DateTime.now().toUtc().add(const Duration(seconds: 10)).toIso8601String();
          return ResponseBody.fromString(
            jsonEncode({
              'server_time': futureIso,
              'favorites': [
                {
                  'track_id': 'fav_1',
                  'title': 'Fav',
                  'artist': 'A',
                  'album': 'Al',
                  'duration_ms': 1000,
                  'format': 'OPUS',
                  'updated_at': futureIso,
                  'deleted_at': futureIso,
                }
              ],
              'playlists': [
                {'id': 'pl_del', 'name': 'Temp', 'updated_at': futureIso, 'deleted_at': futureIso}
              ],
              'playlist_tracks': [],
              'play_history': [],
              'settings': [],
              'devices': [],
            }),
            200,
            headers: {'content-type': ['application/json']},
          );
        }
        return ResponseBody.fromString('{}', 404);
      });

      final sync = SyncService(db: db, dio: dio);
      final res = await sync.syncDelta(const SyncState(
        isAuthenticated: true,
        serverUrl: 'https://sync.test',
      ));

      expect(refreshCalls, 1);
      expect(syncCalls, 2);
      expect(res.isAuthenticated, isTrue);

      final sentFavs = sentDelta!['favorites'] as List;
      expect(sentFavs.first['track_id'], 'fav_1');
      expect(sentFavs.first['deleted_at'], isNotNull);

      final sentPls = sentDelta!['playlists'] as List;
      expect(sentPls.first['id'], 'pl_del');
      expect(sentPls.first['deleted_at'], isNotNull);

      // Tombstoned favorite & playlist must NOT resurrect
      expect(await db.getFavoriteTracks(), isEmpty);
      expect(await db.getPlaylists(), isEmpty);

      await db.close();
    });
  });

  group('SonaAudioEngine (headless mode)', () {
    test('Fisher-Yates shuffle pins current track, reverses cleanly, and restores order', () async {
      final lifecycle = SonaLifecycleController();
      final engine = SonaAudioEngine(
        musicSource: _FakeMusicSource(),
        lifecycle: lifecycle,
        enableNativePlayer: false,
        random: Random(42),
      );

      final tracks = List<SonaTrack>.generate(
        8,
        (i) => SonaTrack(
          id: 't$i',
          sourceType: TrackSourceType.online,
          title: 'Track $i',
          artist: 'A',
          album: 'Al',
          durationMs: 120000,
          format: 'OPUS',
        ),
      );

      await engine.playTrack(tracks[2], replaceQueue: tracks, queueIndex: 2);
      engine.setShuffle(true);
      expect(engine.queue.value.first.id, 't2');
      expect(engine.queue.value.map((t) => t.id).toSet(), tracks.map((t) => t.id).toSet());

      // next() then previous() must be symmetric inverses
      await engine.next();
      final afterNext = engine.currentTrack.value!.id;
      expect(afterNext, isNot('t2'));
      await engine.previous();
      expect(engine.currentTrack.value!.id, 't2');

      // Turning shuffle off restores exact original order
      engine.setShuffle(false);
      expect(engine.queue.value.map((t) => t.id).toList(), tracks.map((t) => t.id).toList());
      expect(engine.currentIndex.value, 2);

      await engine.dispose();
      lifecycle.dispose();
    });

    test('persists and restores volume, EQ, audio flags, queue, index and position', () async {
      final db = await SonaDatabase.openInMemory();
      final t1 = const SonaTrack(
        id: 'p1',
        sourceType: TrackSourceType.online,
        title: 'Persist 1',
        artist: 'A',
        album: 'Al',
        durationMs: 180000,
        format: 'FLAC',
      );
      final t2 = const SonaTrack(
        id: 'p2',
        sourceType: TrackSourceType.online,
        title: 'Persist 2',
        artist: 'A',
        album: 'Al',
        durationMs: 200000,
        format: 'OPUS',
      );
      await db.upsertTracksBatch([t1, t2]);

      final lc1 = SonaLifecycleController();
      final e1 = SonaAudioEngine(musicSource: _FakeMusicSource(), lifecycle: lc1, enableNativePlayer: false);
      e1.onPersistSettings = db.setSettingsBatch;
      await e1.setVolume(0.42);
      e1.applyEqPreset(EqPreset.defaults[2]); // Bass Boost
      e1.setPreamp(-2.5);
      e1.setReplayGain(false);
      e1.setGapless(false);
      e1.setCrossfade(4.0);
      e1.setStreamingQuality(StreamingQuality.kbps192);
      await e1.playTrack(t2, replaceQueue: [t1, t2], queueIndex: 1);
      await e1.seek(const Duration(seconds: 37));
      await e1.flushPersistence();

      final savedSettings = await db.getAllSettings();
      final lc2 = SonaLifecycleController();
      final e2 = SonaAudioEngine(musicSource: _FakeMusicSource(), lifecycle: lc2, enableNativePlayer: false);
      e2.restoreFromSettings(savedSettings, [t1, t2]);

      expect(e2.volume.value, closeTo(0.42, 0.005));
      expect(e2.activeEqPreset.value, 'Bass Boost');
      expect(e2.eqGainsDb.value.first, 5.5);
      expect(e2.preampDb.value, -2.5);
      expect(e2.replayGainEnabled.value, isFalse);
      expect(e2.gaplessEnabled.value, isFalse);
      expect(e2.crossfadeSeconds.value, 4.0);
      expect(e2.streamingQuality.value, StreamingQuality.kbps192);
      expect(e2.queue.value.map((t) => t.id).toList(), ['p1', 'p2']);
      expect(e2.currentIndex.value, 1);
      expect(e2.currentTrack.value?.id, 'p2');
      expect(e2.progress.value.position, const Duration(seconds: 37));
      expect(e2.isPlaying.value, isFalse); // No autoplay on restore

      await e1.dispose();
      await e2.dispose();
      lc1.dispose();
      lc2.dispose();
      await db.close();
    });
  });

  group('Dart fallback scanner & waveform', () {
    test('computes deterministic waveform peaks from file bytes', () async {
      final tmp = File('${Directory.systemTemp.path}/sona_wf_test.bin');
      await tmp.writeAsBytes(List<int>.generate(4096, (i) => (i * 17) % 255));
      final peaks = await computeWaveformDartFallback(tmp.path, bars: 48);
      expect(peaks.length, 48);
      expect(peaks.every((v) => v >= 0.08 && v <= 1.0), isTrue);
      await tmp.delete();
    });
  });
}
