import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/audio/sona_stream_proxy.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/download_manager.dart';
import 'package:sona/core/sources/music_source.dart';

class _SlowSource implements MusicSource {
  final completer = Completer<ResolvedStream?>();
  @override
  String get id => 'slow';
  @override
  String get displayName => 'Slow';
  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) async => const [];
  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {}
  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) =>
      completer.future;
  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async => null;
  @override
  Future<SearchResults> search(String query, {int limit = 20}) async => const SearchResults();
  @override
  bool supportsTrack(SonaTrack track) => true;
}

void main() {
  test('SonaDatabase.nextSyncTimestampMs protects against backward clock skew', () async {
    final db = await SonaDatabase.openInMemory();
    final futureServerMs = DateTime.now().millisecondsSinceEpoch + 3600 * 1000;
    await db.setSetting('last_server_time_ms', futureServerMs.toString());
    final next = await db.nextSyncTimestampMs();
    expect(next, greaterThan(futureServerMs));
    await db.close();
  });

  test('SonaStreamProxy.parseRangeHeader handles suffix ranges accurately', () {
    expect(
      SonaStreamProxy.parseRangeHeader('bytes=-500', totalBytes: 2000),
      equals((1500, 1999)),
    );
    expect(
      SonaStreamProxy.parseRangeHeader('bytes=-500'),
      equals((-500, null)),
    );
    expect(
      SonaStreamProxy.parseRangeHeader('bytes=100-200', totalBytes: 2000),
      equals((100, 200)),
    );
  });

  test('DownloadManager detects fMP4/AAC HLS extensions and enforces concurrency queue + cancel', () async {
    expect(
      DownloadManager.detectHlsExtension(url: 'https://cdn/seg.m4s', hasExtXMap: true),
      'm4a',
    );
    expect(
      DownloadManager.detectHlsExtension(url: 'https://cdn/seg.aac', mimeType: 'audio/aac'),
      'm4a',
    );
    expect(
      DownloadManager.detectHlsExtension(
        url: 'https://cdn/seg.bin',
        firstBytes: [0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70],
      ),
      'm4a',
    );
    expect(DownloadManager.detectHlsExtension(url: 'https://cdn/seg.ts'), 'ts');

    final db = await SonaDatabase.openInMemory();
    final dir = await Directory.systemTemp.createTemp('sona_dm_v2_');
    final source = _SlowSource();
    final dm = DownloadManager(db: db, musicSource: source);
    dm.setCacheDirForTest(dir.path);

    SonaTrack mk(int i) => SonaTrack(
          id: 'yt_q$i',
          sourceType: TrackSourceType.online,
          title: 'Track $i',
          artist: 'Artist',
          album: 'Album',
          durationMs: 10000,
          format: 'OPUS',
        );

    final futures = [
      dm.downloadTrack(mk(1)),
      dm.downloadTrack(mk(2)),
      dm.downloadTrack(mk(3)),
      dm.downloadTrack(mk(4)),
    ];
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(dm.tasks.value['yt_q1']?.status, 'downloading');
    expect(dm.tasks.value['yt_q2']?.status, 'downloading');
    expect(dm.tasks.value['yt_q3']?.status, 'downloading');
    expect(dm.tasks.value['yt_q4']?.status, 'queued');

    // Cancel queued task
    await dm.cancelDownload('yt_q4');
    expect(dm.tasks.value.containsKey('yt_q4'), isFalse);

    source.completer.complete(null);
    await Future.wait(futures);
    dm.dispose();
    await db.close();
    await dir.delete(recursive: true);
  });
}
