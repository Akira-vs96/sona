import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/import/playlist_import_service.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/rust/sona_rust_bridge.dart';
import 'package:sona/core/sources/lrclib_lyrics_service.dart';
import 'package:sona/core/sources/music_source.dart';

class _NoopMusicSource implements MusicSource {
  @override
  String get id => 'noop';
  @override
  String get displayName => 'Noop';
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
  }) async =>
      const ResolvedStream(url: 'https://example.com/a.opus', codec: 'OPUS');
  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async => null;
  @override
  Future<SearchResults> search(String query, {int limit = 20}) async => const SearchResults();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('5,000-track queue stress test and Rust vs Dart benchmark', () async {
    final db = await SonaDatabase.openInMemory();
    final lc = SonaLifecycleController();
    final engine = SonaAudioEngine(
      musicSource: _NoopMusicSource(),
      lifecycle: lc,
      enableNativePlayer: false,
      random: Random(42),
    );
    engine.onPersistSettings = db.setSettingsBatch;

    final tracks = List<SonaTrack>.generate(
      5000,
      (i) => SonaTrack(
        id: 'perf_${i % 4500}', // 500 duplicates included
        sourceType: TrackSourceType.online,
        title: 'Perf Track ${5000 - i}',
        artist: 'Artist ${i % 80}',
        album: 'Album ${i % 30}',
        durationMs: (150 + (i % 120)) * 1000,
        format: i.isEven ? 'FLAC' : 'OPUS',
      ),
    );

    final swLoad = Stopwatch()..start();
    await engine.playTrack(tracks.first, replaceQueue: tracks, queueIndex: 0);
    swLoad.stop();

    final swReorder = Stopwatch()..start();
    engine.reorderQueue(10, 4900);
    swReorder.stop();

    final swShuffle = Stopwatch()..start();
    engine.setShuffle(true);
    swShuffle.stop();

    final swShuffleRem = Stopwatch()..start();
    engine.shuffleRemaining();
    swShuffleRem.stop();

    final swDedup = Stopwatch()..start();
    final removed = engine.removeDuplicates();
    swDedup.stop();
    expect(removed, 500);
    expect(engine.queueItems.value.length, 4500);

    final swSave = Stopwatch()..start();
    await engine.flushPersistence();
    swSave.stop();

    final settings = await db.getAllSettings();
    final swRestore = Stopwatch()..start();
    final lc2 = SonaLifecycleController();
    final e2 = SonaAudioEngine(musicSource: _NoopMusicSource(), lifecycle: lc2, enableNativePlayer: false);
    e2.restoreFromSettings(settings, tracks);
    swRestore.stop();
    expect(e2.queueItems.value.length, 4500);

    // Benchmark Dart vs Rust batch filter/sort/dedupe on 5,000 tracks
    final swDartFilter = Stopwatch()..start();
    final seen = <String>{};
    final dartFiltered = tracks
        .where((t) => seen.add(t.id) && t.artist.toLowerCase().contains('artist 1'))
        .toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    swDartFilter.stop();

    final swRustFilter = Stopwatch()..start();
    final rustIndices = await SonaRustBridge.batchFilterSortIndices(
      tracks,
      query: 'artist 1',
      sortBy: 'title',
      ascending: true,
      dedupe: true,
      forceNative: true,
    );
    swRustFilter.stop();

    // Benchmark large LRC (2,000 lines) & M3U8 (2,000 entries)
    final bigLrc = List.generate(
      2000,
      (i) => '[${(i ~/ 60).toString().padLeft(2, '0')}:${(i % 60).toString().padLeft(2, '0')}.50] Line $i',
    ).join('\n');
    final swDartLrc = Stopwatch()..start();
    final dartLrc = parseLrcString(bigLrc);
    swDartLrc.stop();
    final swRustLrc = Stopwatch()..start();
    final rustLrc = await SonaRustBridge.parseLrc(bigLrc);
    swRustLrc.stop();

    final bigM3u = '#EXTM3U\n#PLAYLIST:Big\n${List.generate(2000, (i) => '#EXTINF:200,Artist $i - Song $i\nhttps://example.com/$i.mp3').join('\n')}';
    final swDartM3u = Stopwatch()..start();
    final dartM3u = parseM3uContent(bigM3u);
    swDartM3u.stop();
    final swRustM3u = Stopwatch()..start();
    final rustM3u = await SonaRustBridge.parseM3u(bigM3u);
    swRustM3u.stop();

    debugPrint('=== SONA 5,000-TRACK PERF BENCH ===');
    debugPrint('rust_native_available=${SonaRustBridge.isNativeAvailable}');
    debugPrint('load_5000_ms=${swLoad.elapsedMilliseconds}');
    debugPrint('reorder_ms=${swReorder.elapsedMicroseconds / 1000.0}');
    debugPrint('shuffle_ms=${swShuffle.elapsedMicroseconds / 1000.0}');
    debugPrint('shuffle_remaining_ms=${swShuffleRem.elapsedMicroseconds / 1000.0}');
    debugPrint('remove_duplicates_ms=${swDedup.elapsedMicroseconds / 1000.0} (removed=$removed)');
    debugPrint('sqlite_wal_save_ms=${swSave.elapsedMilliseconds}');
    debugPrint('sqlite_wal_restore_ms=${swRestore.elapsedMilliseconds}');
    debugPrint('filter_sort_dedupe_5000_dart_ms=${swDartFilter.elapsedMicroseconds / 1000.0} (hits=${dartFiltered.length})');
    debugPrint('filter_sort_dedupe_5000_rust_ffi_ms=${swRustFilter.elapsedMicroseconds / 1000.0} (hits=${rustIndices?.length})');
    debugPrint('lrc_2000_dart_ms=${swDartLrc.elapsedMicroseconds / 1000.0} (lines=${dartLrc.length})');
    debugPrint('lrc_2000_rust_ffi_ms=${swRustLrc.elapsedMicroseconds / 1000.0} (lines=${rustLrc?.length})');
    debugPrint('m3u_2000_dart_ms=${swDartM3u.elapsedMicroseconds / 1000.0} (seeds=${dartM3u.seeds.length})');
    debugPrint('m3u_2000_rust_ffi_ms=${swRustM3u.elapsedMicroseconds / 1000.0} (entries=${rustM3u?.entries.length})');

    expect(swReorder.elapsedMilliseconds, lessThan(200));
    expect(swShuffle.elapsedMilliseconds, lessThan(200));
    expect(swDedup.elapsedMilliseconds, lessThan(200));
    if (rustIndices != null) {
      expect(rustIndices.length, dartFiltered.length);
    }
    if (rustLrc != null) {
      expect(rustLrc.length, dartLrc.length);
    }
    if (rustM3u != null) {
      expect(rustM3u.entries.length, dartM3u.seeds.length);
    }

    await engine.dispose();
    await e2.dispose();
    lc.dispose();
    lc2.dispose();
    await db.close();
  });
}
