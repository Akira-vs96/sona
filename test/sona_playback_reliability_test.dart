import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/audius_music_source.dart';
import 'package:sona/core/sources/composite_music_source.dart';
import 'package:sona/core/sources/innertube_music_source.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sources/native_http_post.dart';
import 'package:sona/core/sources/soundcloud_music_source.dart';
import 'package:sona/main.dart' as app_main;

class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.handler);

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

class _FakeInnerTube extends InnerTubeMusicSource {
  _FakeInnerTube(this.stream);

  final ResolvedStream? stream;

  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) async {
    return stream;
  }
}

class _FakeSoundCloud extends SoundCloudMusicSource {
  _FakeSoundCloud({
    this.searchTracks = const [],
    this.resolvedById = const {},
  });

  final List<SonaTrack> searchTracks;
  final Map<String, ResolvedStream?> resolvedById;

  @override
  Future<SearchResults> search(String query, {int limit = 20}) async {
    return SearchResults(tracks: searchTracks);
  }

  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) async {
    return resolvedById[track.id];
  }
}

class _FakeAudius extends AudiusMusicSource {
  _FakeAudius({
    this.searchTracks = const [],
    this.resolvedById = const {},
  });

  final List<SonaTrack> searchTracks;
  final Map<String, ResolvedStream?> resolvedById;

  @override
  Future<SearchResults> search(String query, {int limit = 10}) async {
    return SearchResults(tracks: searchTracks);
  }

  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) async {
    return resolvedById[track.id];
  }
}

class _RetryMusicSource implements MusicSource {
  _RetryMusicSource(this.routes);

  final List<ResolvedStream?> routes;
  int calls = 0;

  @override
  String get id => 'retry';

  @override
  String get displayName => 'Retry';

  @override
  bool supportsTrack(SonaTrack track) => true;

  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) async => const [];

  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {}

  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) async {
    if (calls >= routes.length) return null;
    return routes[calls++];
  }

  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async => null;

  @override
  Future<SearchResults> search(String query, {int limit = 20}) async => const SearchResults();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Pre-open stream probe validation', () {
    test('parseTotalBytesFromHeaders extracts total from Content-Range and Content-Length', () {
      expect(
        parseTotalBytesFromHeaders(
          statusCode: 206,
          contentRange: 'bytes 0-1/3512345',
          contentLength: '2',
        ),
        3512345,
      );
      expect(
        parseTotalBytesFromHeaders(
          statusCode: 200,
          contentLength: '4200000',
        ),
        4200000,
      );
      expect(
        parseTotalBytesFromHeaders(
          statusCode: 403,
          contentLength: '1024',
        ),
        isNull,
      );
    });

    test('rejects 403, small <300KB files, and 6s truncated HLS manifests', () {
      expect(
        isStreamProbeValid(
          probe: const StreamProbeResult(statusCode: 403, totalBytes: 4000000),
          expectedDurationMs: 180000,
          isHls: false,
        ),
        isFalse,
      );
      expect(
        isStreamProbeValid(
          probe: const StreamProbeResult(statusCode: 206, totalBytes: 120 * 1024),
          expectedDurationMs: 180000,
          isHls: false,
        ),
        isFalse,
      );
      expect(
        isStreamProbeValid(
          probe: const StreamProbeResult(
            statusCode: 200,
            bodyPreview: '#EXTM3U\n#EXTINF:6.0,\nseg0.ts\n#EXT-X-ENDLIST\n',
          ),
          expectedDurationMs: 231000,
          isHls: true,
        ),
        isFalse,
      );
      expect(
        isStreamProbeValid(
          probe: const StreamProbeResult(statusCode: 206, totalBytes: 3500000),
          expectedDurationMs: 231000,
          isHls: false,
        ),
        isTrue,
      );
    });

    test('InnerTube skips 403/tiny URLs and caches winning route', () async {
      final dio = Dio();
      dio.httpClientAdapter = _StubAdapter((options) {
        final bodyStr = options.data is String ? options.data as String : jsonEncode(options.data);
        if (bodyStr.contains('"ANDROID"')) {
          return ResponseBody.fromString(
            jsonEncode({
              'playabilityStatus': {'status': 'OK'},
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'mimeType': 'audio/webm; codecs="opus"',
                    'bitrate': 160000,
                    'url': 'https://rr4---bad-403.googlevideo.com/videoplayback?bad=1',
                  },
                ],
              },
            }),
            200,
            headers: {
              Headers.contentTypeHeader: ['application/json'],
            },
          );
        }
        if (bodyStr.contains('"IOS"')) {
          return ResponseBody.fromString(
            jsonEncode({
              'playabilityStatus': {'status': 'OK'},
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                    'bitrate': 128000,
                    'url': 'https://rr1---good-ios.googlevideo.com/videoplayback?ok=1',
                  },
                ],
              },
            }),
            200,
            headers: {
              Headers.contentTypeHeader: ['application/json'],
            },
          );
        }
        if (options.uri.path.contains('visitor_id')) {
          return ResponseBody.fromString(
            jsonEncode({'responseContext': {'visitorData': 'vd_test'}}),
            200,
            headers: {
              Headers.contentTypeHeader: ['application/json'],
            },
          );
        }
        return ResponseBody.fromString('{}', 404);
      });

      final source = InnerTubeMusicSource(
        dio: dio,
        streamProbe: (url, headers, {required isHls}) async {
          if (url.contains('bad-403')) {
            return const StreamProbeResult(statusCode: 403, totalBytes: 0);
          }
          return const StreamProbeResult(statusCode: 206, totalBytes: 2800000);
        },
      );

      final track = const SonaTrack(
        id: 'yt_j6Keg3XKKjM',
        sourceType: TrackSourceType.online,
        title: 'High Enough',
        artist: 'K.Flay',
        album: 'Every Where Is Some Where',
        durationMs: 231000,
        format: 'STREAM',
      );

      final resolved = await source.resolveStream(track, StreamingQuality.kbps320);
      expect(resolved, isNotNull);
      expect(resolved!.routeName, 'ios');
      expect(resolved.url, contains('good-ios'));
      expect(source.cachedStreamRouteName, 'ios');
    });
  });

  group('SoundCloud & Audius cross-source fallback', () {
    const target = SonaTrack(
      id: 'yt_abc12345678',
      sourceType: TrackSourceType.online,
      title: 'High Enough',
      artist: 'K.Flay',
      album: 'Every Where Is Some Where',
      durationMs: 231000,
      format: 'STREAM',
    );

    test('falls back to SoundCloud skipping 30s preview and wrong-duration matches', () async {
      final scPreview = const SonaTrack(
        id: 'sc_1',
        sourceType: TrackSourceType.online,
        title: 'High Enough',
        artist: 'K.Flay',
        album: 'SoundCloud',
        durationMs: 30000,
        format: 'MP3',
      );
      final scWrongDur = const SonaTrack(
        id: 'sc_2',
        sourceType: TrackSourceType.online,
        title: 'High Enough',
        artist: 'K.Flay',
        album: 'SoundCloud',
        durationMs: 290000,
        format: 'MP3',
      );
      final scGood = const SonaTrack(
        id: 'sc_3',
        sourceType: TrackSourceType.online,
        title: 'High Enough',
        artist: 'K.Flay',
        album: 'SoundCloud',
        durationMs: 235000,
        format: 'MP3',
      );

      final composite = CompositeMusicSource(
        innerTube: _FakeInnerTube(null),
        soundCloud: _FakeSoundCloud(
          searchTracks: [scPreview, scWrongDur, scGood],
          resolvedById: {
            'sc_1': const ResolvedStream(url: 'https://sc/preview.mp3', codec: 'MP3'),
            'sc_2': const ResolvedStream(url: 'https://sc/wrong.mp3', codec: 'MP3'),
            'sc_3': const ResolvedStream(url: 'https://sc/good.mp3', codec: 'MP3', bitrateKbps: 128),
          },
        ),
        audius: _FakeAudius(),
      );

      final resolved = await composite.resolveStream(target, StreamingQuality.kbps320);
      expect(resolved, isNotNull);
      expect(resolved!.routeName, 'soundcloud_fallback');
      expect(resolved.url, 'https://sc/good.mp3');
    });

    test('falls back to Audius when YouTube and SoundCloud fail', () async {
      final auGood = const SonaTrack(
        id: 'au_9',
        sourceType: TrackSourceType.online,
        title: 'High Enough',
        artist: 'K.Flay',
        album: 'Audius',
        durationMs: 229000,
        format: 'MP3',
      );

      final composite = CompositeMusicSource(
        innerTube: _FakeInnerTube(null),
        soundCloud: _FakeSoundCloud(searchTracks: const []),
        audius: _FakeAudius(
          searchTracks: [auGood],
          resolvedById: {
            'au_9': const ResolvedStream(
              url: 'https://api.audius.co/v1/tracks/9/stream?app_name=sona',
              codec: 'MP3',
              bitrateKbps: 320,
            ),
          },
        ),
      );

      final resolved = await composite.resolveStream(target, StreamingQuality.kbps320);
      expect(resolved, isNotNull);
      expect(resolved!.routeName, 'audius_fallback');
      expect(resolved.url, contains('api.audius.co'));
    });
  });

  group('Error sanitization and silent retry', () {
    test('sanitizePlaybackError strips raw codes and googlevideo URLs', () {
      const raw1 = 'truncated_duration_6s';
      const raw2 = 'Failed to open https://rr4---sn-a5msen76.googlevideo.com/videoplayback?expire=123';
      for (final msg in [raw1, raw2]) {
        final clean = SonaAudioEngine.sanitizePlaybackError(msg);
        expect(clean, isNot(contains('truncated_duration')));
        expect(clean, isNot(contains('googlevideo.com')));
        expect(clean, isNot(contains('https://')));
        expect(clean, isNot(contains('Failed to open')));
        expect(clean, SonaAudioEngine.kGenericPlaybackErrorMessage);
      }
    });

    test('retries silently on truncated duration and reports clean message only if all fail', () async {
      final errors = <String>[];
      final source = _RetryMusicSource([
        const ResolvedStream(
          url: 'https://rr4---sn-a5msen76.googlevideo.com/videoplayback?bad=1',
          codec: 'AAC',
          routeName: 'visionOs',
        ),
        const ResolvedStream(
          url: 'https://rr2---good.googlevideo.com/videoplayback?ok=1',
          codec: 'OPUS',
          routeName: 'android',
        ),
      ]);
      final lifecycle = SonaLifecycleController();
      final engine = SonaAudioEngine(
        musicSource: source,
        lifecycle: lifecycle,
        enableNativePlayer: false,
      );
      engine.onPlaybackError = errors.add;

      const t1 = SonaTrack(
        id: 'yt_track1',
        sourceType: TrackSourceType.online,
        title: 'High Enough',
        artist: 'K.Flay',
        album: 'Album',
        durationMs: 231000,
        format: 'STREAM',
      );
      const t2 = SonaTrack(
        id: 'yt_track2',
        sourceType: TrackSourceType.online,
        title: 'Next Track',
        artist: 'Artist',
        album: 'Album',
        durationMs: 200000,
        format: 'STREAM',
      );

      await engine.playTrack(t1, replaceQueue: const [t1, t2], queueIndex: 0);
      await engine.handleReportedDuration(const Duration(seconds: 6));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(errors, isEmpty);
      expect(engine.currentTrack.value?.id, 'yt_track1');
      expect(engine.isPlaying.value, isTrue);

      await engine.dispose();
      lifecycle.dispose();

      // Exhaust all routes -> sanitized message only
      final terminalErrors = <String>[];
      final emptySource = _RetryMusicSource(const []);
      final lc2 = SonaLifecycleController();
      final engine2 = SonaAudioEngine(
        musicSource: emptySource,
        lifecycle: lc2,
        enableNativePlayer: false,
      );
      engine2.onPlaybackError = terminalErrors.add;
      await engine2.playTrack(t1);
      expect(terminalErrors.length, 1);
      expect(terminalErrors.first, SonaAudioEngine.kGenericPlaybackErrorMessage);
      expect(terminalErrors.first, isNot(contains('googlevideo.com')));
      expect(terminalErrors.first, isNot(contains('truncated_duration')));
      await engine2.dispose();
      lc2.dispose();
    });
  });

  group('Benchmark DB isolation and cleanup', () {
    test('detects benchmark CLI args and uses separate sona_bench.sqlite path', () {
      expect(app_main.isBenchmarkArgs(const []), isFalse);
      expect(app_main.isBenchmarkArgs(const ['--bench-suite']), isTrue);
      expect(app_main.isBenchmarkArgs(const ['--seed-benchmark']), isTrue);
      final benchPath = app_main.benchmarkDatabasePath(tempDir: Directory('/tmp'));
      expect(benchPath, endsWith('sona_bench.sqlite'));
      expect(benchPath, isNot(endsWith('sona.sqlite')));
    });

    test('purgeBenchmarkTracks removes Bench Track 1/2/3 and keeps real tracks', () async {
      final db = await SonaDatabase.openInMemory();
      await db.upsertTracksBatch([
        const SonaTrack(
          id: 'bench_sw_0',
          sourceType: TrackSourceType.local,
          title: 'Bench Track 1',
          artist: 'Sona Audio Lab',
          album: 'Benchmark Suite',
          durationMs: 30000,
          format: 'FLAC',
        ),
        const SonaTrack(
          id: 'bench_sw_1',
          sourceType: TrackSourceType.local,
          title: 'Bench Track 2',
          artist: 'Sona Audio Lab',
          album: 'Benchmark Suite',
          durationMs: 30000,
          format: 'FLAC',
        ),
        const SonaTrack(
          id: 'user_real_1',
          sourceType: TrackSourceType.online,
          title: 'High Enough',
          artist: 'K.Flay',
          album: 'Every Where Is Some Where',
          durationMs: 231000,
          format: 'OPUS',
        ),
      ]);

      final removed = await db.purgeBenchmarkTracks();
      expect(removed, 2);

      final remaining = await db.getAllTracks();
      expect(remaining.map((t) => t.id).toList(), ['user_real_1']);
      await db.close();
    });
  });
}
