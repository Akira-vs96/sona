import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/download_manager.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sync/cloud_music_service.dart';
import 'package:sona/core/sync/sync_service.dart';

class _MockAdapter implements HttpClientAdapter {
  _MockAdapter(this.handler);
  final Future<ResponseBody> Function(RequestOptions options, Stream<Uint8List>? requestStream) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options, requestStream);

  @override
  void close({bool force = false}) {}
}

class _NoopMusicSource implements MusicSource {
  @override
  String get id => 'noop';
  @override
  String get displayName => 'Noop';
  @override
  bool supportsTrack(SonaTrack track) => false;
  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) async => const [];
  @override
  Future<SearchResults> search(String query, {int limit = 20}) async => const SearchResults();
  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async => null;
  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) async =>
      null;
  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {}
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

  group('CloudMusicService v0.5.0', () {
    test('computeFileSha256 matches known SHA-256 digest via streaming Isolate', () async {
      final tmp = await Directory.systemTemp.createTemp('sona_sha_');
      try {
        final f = File(p.join(tmp.path, 'sample.bin'));
        final bytes = utf8.encode('sona-r2-lossless-audio-payload');
        await f.writeAsBytes(bytes);

        final expected = sha256.convert(bytes).toString();
        final actual = await CloudMusicService.computeFileSha256(f.path);
        expect(actual, expected);
      } finally {
        await tmp.delete(recursive: true);
      }
    });

    test('uploadTrack handles HTTP 507 quota exceeded with CloudQuotaExceededException', () async {
      final tmp = await Directory.systemTemp.createTemp('sona_507_');
      final db = await SonaDatabase.openInMemory();
      try {
        final f = File(p.join(tmp.path, 'big.flac'));
        await f.writeAsBytes(List<int>.filled(1024, 7));

        await db.setSetting('fallback_sona_jwt_token', 'valid.jwt.token');
        final dio = Dio();
        dio.httpClientAdapter = _MockAdapter((opts, _) async {
          return _json(
            {'error': 'Превышен лимит облачного хранилища (9.0 ГБ). Удалите ненужные треки из облака.'},
            status: 507,
          );
        });
        final sync = SyncService(db: db, dio: dio);
        final cloud = CloudMusicService(db: db, sync: sync, dio: dio);

        final track = SonaTrack(
          id: 'local_507',
          sourceType: TrackSourceType.local,
          title: 'Big Flac',
          artist: 'Studio',
          album: 'Master',
          durationMs: 240000,
          format: 'FLAC',
          localPath: f.path,
          isDownloaded: true,
        );
        await db.upsertTrack(track);

        await expectLater(
          () => cloud.uploadTrack(track, serverUrl: 'https://sync.test'),
          throwsA(isA<CloudQuotaExceededException>()),
        );
        expect(cloud.uploads.value['local_507']?.status, 'failed');
        cloud.dispose();
      } finally {
        await db.close();
        await tmp.delete(recursive: true);
      }
    });

    test('uploadTrack marks SQLite track as cloud_synced on deduplicated response', () async {
      final tmp = await Directory.systemTemp.createTemp('sona_dedup_');
      final db = await SonaDatabase.openInMemory();
      try {
        final f = File(p.join(tmp.path, 'dup.flac'));
        final payload = List<int>.filled(2048, 42);
        await f.writeAsBytes(payload);
        final expectedHash = sha256.convert(payload).toString();

        await db.setSetting('fallback_sona_jwt_token', 'valid.jwt.token');
        String? capturedShaHeader;
        final dio = Dio();
        dio.httpClientAdapter = _MockAdapter((opts, _) async {
          capturedShaHeader = opts.headers['X-Sona-Sha256']?.toString();
          return _json({
            'track_id': 'local_dup',
            'sha256': expectedHash,
            'r2_key': 'users/u1/audio/$expectedHash.flac',
            'file_size_bytes': 2048,
            'deduplicated': true,
            'quota': {
              'used_bytes': 2048,
              'limit_bytes': CloudQuotaInfo.defaultLimitBytes,
              'track_count': 2,
            },
          });
        });

        final sync = SyncService(db: db, dio: dio);
        final cloud = CloudMusicService(db: db, sync: sync, dio: dio);

        final track = SonaTrack(
          id: 'local_dup',
          sourceType: TrackSourceType.local,
          title: 'Dup Flac',
          artist: 'Studio',
          album: 'Master',
          durationMs: 120000,
          format: 'FLAC',
          localPath: f.path,
          isDownloaded: true,
        );
        await db.upsertTrack(track);

        final quota = await cloud.uploadTrack(track, serverUrl: 'https://sync.test');
        expect(capturedShaHeader, expectedHash);
        expect(quota.usedBytes, 2048);
        expect(quota.trackCount, 2);

        final reloaded = (await db.getAllTracks()).single;
        expect(reloaded.cloudSynced, isTrue);
        expect(reloaded.cloudSha256, expectedHash);
        expect(reloaded.cloudSizeBytes, 2048);
        cloud.dispose();
      } finally {
        await db.close();
        await tmp.delete(recursive: true);
      }
    });
  });

  group('SyncService cloud_tracks delta sync & tombstones', () {
    test('syncDelta inserts cloud track on Device B, preserves localPath on Device A, and handles tombstones', () async {
      final nowIso = DateTime.now().toUtc().toIso8601String();
      final laterIso = DateTime.now().toUtc().add(const Duration(seconds: 5)).toIso8601String();

      // Clean Device B
      final dbB = await SonaDatabase.openInMemory();
      await dbB.setSetting('fallback_sona_jwt_token', 'jwt.b');
      final dioB = Dio();
      var step = 0;
      dioB.httpClientAdapter = _MockAdapter((opts, _) async {
        step++;
        if (step == 1) {
          return _json({
            'server_time': nowIso,
            'cloud_tracks': [
              {
                'track_id': 'local_cloud_1',
                'sha256': 'c' * 64,
                'r2_key': 'users/u1/audio/${'c' * 64}.flac',
                'artwork_r2_key': 'users/u1/art/${'c' * 64}.jpg',
                'file_size_bytes': 4096,
                'mime_type': 'audio/flac',
                'title': 'Cloud Master',
                'artist': 'Akira',
                'album': 'R2 Tape',
                'duration_ms': 185000,
                'format': 'FLAC',
                'sample_rate': 48000,
                'bit_depth': 24,
                'updated_at': nowIso,
                'deleted_at': null,
              }
            ],
            'favorites': [],
            'playlists': [],
            'playlist_tracks': [],
            'play_history': [],
            'settings': [],
            'devices': [],
          });
        }
        return _json({
          'server_time': laterIso,
          'cloud_tracks': [
            {
              'track_id': 'local_cloud_1',
              'sha256': 'c' * 64,
              'updated_at': laterIso,
              'deleted_at': laterIso,
            }
          ],
          'favorites': [],
          'playlists': [],
          'playlist_tracks': [],
          'play_history': [],
          'settings': [],
          'devices': [],
        });
      });

      final syncB = SyncService(db: dbB, dio: dioB);
      final stateB1 = await syncB.syncDelta(const SyncState(
        isAuthenticated: true,
        serverUrl: 'https://sync.test',
      ));
      final tracksB1 = await dbB.getAllTracks();
      expect(tracksB1.length, 1);
      final ct = tracksB1.single;
      expect(ct.cloudSynced, isTrue);
      expect(ct.hasLocalFile, isFalse);
      expect(ct.isOfflineAvailable, isFalse);
      expect(ct.cloudArtworkUrl, 'https://sync.test/api/v1/cloud/artwork/local_cloud_1');
      expect(ct.effectiveArtworkUrl, ct.cloudArtworkUrl);

      // Tombstone on remote-only Device B removes the ghost track
      await syncB.syncDelta(stateB1);
      expect(await dbB.getAllTracks(), isEmpty);
      await dbB.close();

      // Device A with existing local file keeps its local_path on both upsert & tombstone
      final dbA = await SonaDatabase.openInMemory();
      await dbA.upsertTrack(const SonaTrack(
        id: 'local_cloud_1',
        sourceType: TrackSourceType.local,
        title: 'Cloud Master',
        artist: 'Akira',
        album: 'R2 Tape',
        durationMs: 185000,
        format: 'FLAC',
        localPath: '/music/cloud_master.flac',
        isDownloaded: true,
        cloudSynced: true,
      ));
      await dbA.clearTrackCloudSync('local_cloud_1');
      final preserved = (await dbA.getAllTracks()).single;
      expect(preserved.localPath, '/music/cloud_master.flac');
      expect(preserved.cloudSynced, isFalse);
      expect(preserved.isOfflineAvailable, isTrue);
      await dbA.close();
    });
  });

  group('Cloud streaming & offline download on Device B', () {
    test('SonaAudioEngine resolves cloud stream with Bearer header when local file is absent', () async {
      final lc = SonaLifecycleController();
      final engine = SonaAudioEngine(
        musicSource: _NoopMusicSource(),
        lifecycle: lc,
        enableNativePlayer: false,
      );
      String? resolvedForId;
      engine.onResolveCloudStream = (track) async {
        resolvedForId = track.id;
        return const ResolvedStream(
          url: 'https://sync.test/api/v1/cloud/tracks/local_cloud_x/stream',
          codec: 'FLAC',
          headers: {'Authorization': 'Bearer jwt.token'},
          routeName: 'cloudflare_r2',
        );
      };

      const cloudTrack = SonaTrack(
        id: 'local_cloud_x',
        sourceType: TrackSourceType.local,
        title: 'Remote Flac',
        artist: 'Akira',
        album: 'Cloud',
        durationMs: 200000,
        format: 'FLAC',
        cloudSynced: true,
      );
      await engine.playTrack(cloudTrack);
      expect(resolvedForId, 'local_cloud_x');
      expect(engine.currentTrack.value?.id, 'local_cloud_x');
      await engine.dispose();
      lc.dispose();
    });

    test('DownloadManager downloads lossless file from cloud stream and marks offline available', () async {
      final db = await SonaDatabase.openInMemory();
      final tmp = await Directory.systemTemp.createTemp('sona_dl_');
      try {
        final fakeFlac = List<int>.filled(512, 9);
        final dio = Dio();
        dio.httpClientAdapter = _MockAdapter((opts, _) async {
          expect(opts.headers['Authorization'], 'Bearer jwt.dl');
          return ResponseBody.fromBytes(
            fakeFlac,
            200,
            headers: {
              'content-type': ['audio/flac'],
              'content-length': ['${fakeFlac.length}'],
            },
          );
        });

        final dm = DownloadManager(db: db, musicSource: _NoopMusicSource(), dio: dio);
        dm.setCacheDirForTest(tmp.path);
        dm.onResolveCloudStream = (track) async => ResolvedStream(
              url: 'https://sync.test/api/v1/cloud/tracks/${track.id}/stream',
              codec: 'FLAC',
              headers: const {'Authorization': 'Bearer jwt.dl'},
              routeName: 'cloudflare_r2',
            );

        const track = SonaTrack(
          id: 'local_dl_flac',
          sourceType: TrackSourceType.local,
          title: 'Lossless Cloud',
          artist: 'Akira',
          album: 'R2',
          durationMs: 180000,
          format: 'FLAC',
          cloudSynced: true,
        );
        await db.upsertTrack(track);
        await dm.downloadTrack(track);

        expect(dm.tasks.value['local_dl_flac']?.status, 'completed');
        final saved = (await db.getAllTracks()).single;
        expect(saved.isOfflineAvailable, isTrue);
        expect(saved.cachedPath, isNotNull);
        expect(saved.cachedPath!.endsWith('.flac'), isTrue);
        dm.dispose();
      } finally {
        await db.close();
        await tmp.delete(recursive: true);
      }
    });
  });
}
