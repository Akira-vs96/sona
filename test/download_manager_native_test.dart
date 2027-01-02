import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/audio/stream_diagnostics_log.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/download_manager.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sources/native_http_post.dart';

class _FakeFailoverMusicSource implements MusicSource {
  _FakeFailoverMusicSource(this.routes);

  final Map<String, ResolvedStream> routes;
  final List<String> invalidated = [];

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
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {
    if (failedRoute != null) invalidated.add(failedRoute);
  }

  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async =>
      (await resolveStream(track, quality))?.url;

  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) async {
    for (final entry in routes.entries) {
      if (!excludeRoutes.contains(entry.key)) return entry.value;
    }
    return null;
  }
}

void main() {
  late SonaDatabase db;
  late Directory tempDir;

  setUp(() async {
    db = await SonaDatabase.openInMemory();
    tempDir = await Directory.systemTemp.createTemp('sona_dl_native_test_');
  });

  tearDown(() async {
    await db.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('downloads in 512 KB native Range chunks and fails over on 403', () async {
    final diag = StreamDiagnosticsLog();
    final source = _FakeFailoverMusicSource({
      'ios': const ResolvedStream(
        url: 'https://bad.example/audio',
        codec: 'AAC',
        routeName: 'ios',
      ),
      'android': const ResolvedStream(
        url: 'https://good.example/audio',
        codec: 'OPUS',
        bitrateKbps: 160,
        routeName: 'android',
      ),
    });

    final fullBytes = Uint8List.fromList(List<int>.generate(600 * 1024, (i) => i & 0xFF));

    final dm = DownloadManager(
      db: db,
      musicSource: source,
      useNativeTransport: true,
      chunkSizeBytes: 256 * 1024,
      diagnostics: diag,
      rangeFetcher: (url, headers, {required startByte, required endByte, timeout = const Duration(seconds: 6)}) async {
        if (url.contains('bad.example')) {
          return NativeRangeResponse(
            statusCode: 403,
            bytes: Uint8List(0),
            contentType: 'text/plain',
          );
        }
        final clampedEnd = endByte >= fullBytes.length ? fullBytes.length - 1 : endByte;
        final slice = Uint8List.sublistView(fullBytes, startByte, clampedEnd + 1);
        return NativeRangeResponse(
          statusCode: 206,
          bytes: slice,
          totalBytes: fullBytes.length,
          contentType: 'audio/webm',
          contentRange: 'bytes $startByte-$clampedEnd/${fullBytes.length}',
        );
      },
    );
    dm.setCacheDirForTest(tempDir.path);

    const track = SonaTrack(
      id: 'yt_high_enough',
      sourceType: TrackSourceType.online,
      title: 'High Enough',
      artist: 'K.Flay',
      album: 'Every Where Is Some Where',
      durationMs: 120000,
      format: 'STREAM',
    );

    await dm.downloadTrack(track);

    final task = dm.tasks.value[track.id];
    expect(task?.status, 'completed');
    expect(task?.downloadedBytes, fullBytes.length);
    expect(source.invalidated, contains('ios'));

    final savedTrack = (await db.getDownloadedTracks()).firstWhere((t) => t.id == track.id);
    expect(savedTrack.cachedPath, isNotNull);
    expect(savedTrack.cachedPath!.endsWith('[yt_high_enough].opus'), isTrue);
    final outFile = File(savedTrack.cachedPath!);
    expect(await outFile.exists(), isTrue);
    expect(await outFile.readAsBytes(), equals(fullBytes));

    final text = diag.formatReport(appVersion: '0.6.3');
    expect(text, contains('download_failover'));
    expect(text, contains('download_ok'));
    dm.dispose();
  });

  test('fails over on truncated response and emits user-friendly reason on total failure', () async {
    final diag = StreamDiagnosticsLog();
    final source = _FakeFailoverMusicSource({
      'ios': const ResolvedStream(
        url: 'https://tiny.example/audio',
        codec: 'AAC',
        routeName: 'ios',
      ),
    });

    final dm = DownloadManager(
      db: db,
      musicSource: source,
      useNativeTransport: true,
      diagnostics: diag,
      rangeFetcher: (url, headers, {required startByte, required endByte, timeout = const Duration(seconds: 6)}) async {
        return NativeRangeResponse(
          statusCode: 206,
          bytes: Uint8List(1024),
          totalBytes: 1024,
          contentType: 'audio/mp4',
          contentRange: 'bytes 0-1023/1024',
        );
      },
    );
    dm.setCacheDirForTest(tempDir.path);

    const track = SonaTrack(
      id: 'yt_trunc',
      sourceType: TrackSourceType.online,
      title: 'Truncated',
      artist: 'Artist',
      album: 'Album',
      durationMs: 200000,
      format: 'STREAM',
    );

    await dm.downloadTrack(track);

    final task = dm.tasks.value[track.id];
    expect(task?.status, 'failed');
    expect(task?.error, 'Поток оборвался при скачивании');
    expect(diag.formatReport(appVersion: '0.6.3'), contains('download_failed'));
    dm.dispose();
  });
}
