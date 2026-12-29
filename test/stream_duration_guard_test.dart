import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/download_manager.dart';
import 'package:sona/core/sources/music_source.dart';

class _FakeRouteMusicSource implements MusicSource {
  final List<Set<String>> excludedHistory = [];
  final List<String?> invalidatedRoutes = [];

  @override
  String get id => 'fake';

  @override
  String get displayName => 'Fake';

  @override
  bool supportsTrack(SonaTrack track) => true;

  @override
  Future<SearchResults> search(String query, {int limit = 20}) async => const SearchResults();

  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) async => const [];

  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async =>
      (await resolveStream(track, quality))?.url;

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
    excludedHistory.add(Set<String>.from(excludeRoutes));
    if (!excludeRoutes.contains('visionOs')) {
      return const ResolvedStream(
        url: 'https://example.com/broken.m3u8',
        codec: 'AAC',
        bitrateKbps: 192,
        isHls: true,
        routeName: 'visionOs',
      );
    }
    return const ResolvedStream(
      url: 'https://example.com/good.m4a',
      codec: 'OPUS',
      bitrateKbps: 160,
      isHls: false,
      routeName: 'ios',
    );
  }
}

class _TruncatedDownloadAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    // Only 1024 bytes for a 231-second track -> must be rejected as truncated.
    return ResponseBody.fromBytes(
      List<int>.filled(1024, 0x42),
      200,
      headers: {
        Headers.contentTypeHeader: ['audio/mp4'],
      },
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SonaAudioEngine truncated stream duration guard', () {
    test('isSuspiciouslyShortDuration flags 3s for 231s track and allows normal durations', () {
      expect(
        SonaAudioEngine.isSuspiciouslyShortDuration(
          expected: const Duration(seconds: 231),
          actual: const Duration(seconds: 3),
        ),
        isTrue,
      );
      expect(
        SonaAudioEngine.isSuspiciouslyShortDuration(
          expected: const Duration(seconds: 231),
          actual: const Duration(seconds: 229),
        ),
        isFalse,
      );
      // Short tracks (<=30s) should never trigger false positives.
      expect(
        SonaAudioEngine.isSuspiciouslyShortDuration(
          expected: const Duration(seconds: 20),
          actual: const Duration(seconds: 3),
        ),
        isFalse,
      );
    });

    test('does not overwrite durationMs/UI on 3s report and triggers fallback route', () async {
      final source = _FakeRouteMusicSource();
      final lifecycle = SonaLifecycleController();
      final engine = SonaAudioEngine(
        musicSource: source,
        lifecycle: lifecycle,
        enableNativePlayer: false,
      );

      final track = SonaTrack(
        id: 'yt_j04JKdcXjkU',
        sourceType: TrackSourceType.online,
        title: 'High Enough (Lyric Video)',
        artist: 'K.Flay',
        album: 'Every Where Is Some Where',
        durationMs: 231000,
        format: 'AAC',
        addedAt: DateTime(2026),
      );

      await engine.playTrack(track);
      expect(engine.currentTrack.value?.durationMs, 231000);
      expect(engine.progress.value.duration, const Duration(seconds: 231));
      expect(source.excludedHistory.length, 1);

      // Simulate libmpv reporting 3s from broken HLS segment 0
      await engine.handleReportedDuration(const Duration(seconds: 3));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(engine.currentTrack.value?.durationMs, 231000);
      expect(engine.progress.value.duration, const Duration(seconds: 231));
      expect(source.invalidatedRoutes, contains('visionOs'));
      expect(source.excludedHistory.length, 2);
      expect(source.excludedHistory.last, contains('visionOs'));
      expect(engine.currentTrack.value?.format, 'OPUS');

      engine.dispose();
      lifecycle.dispose();
    });
  });

  group('DownloadManager truncated file guard', () {
    test('deletes .part file and does not mark track downloaded when truncated', () async {
      final db = await SonaDatabase.openInMemory();
      final dio = Dio()..httpClientAdapter = _TruncatedDownloadAdapter();
      final tmpDir = await Directory.systemTemp.createTemp('sona_dl_test_');
      final dm = DownloadManager(
        db: db,
        musicSource: _FakeRouteMusicSource(),
        dio: dio,
      )..setCacheDirForTest(tmpDir.path);

      final track = SonaTrack(
        id: 'yt_trunc_test',
        sourceType: TrackSourceType.online,
        title: 'High Enough',
        artist: 'K.Flay',
        album: 'Test',
        durationMs: 231000,
        format: 'AAC',
        addedAt: DateTime(2026),
      );

      await dm.downloadTrack(track);
      final task = dm.tasks.value[track.id];
      expect(task?.status, 'failed');
      expect(task?.error, 'Поток оборвался при скачивании');

      final downloaded = await db.getDownloadedTracks();
      expect(downloaded, isEmpty);

      final files = await tmpDir.list().toList();
      expect(files, isEmpty);

      dm.dispose();
      await db.close();
      await tmpDir.delete(recursive: true);
    });
  });
}
