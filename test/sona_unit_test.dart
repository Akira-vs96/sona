import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/rust/dart_fallback_scanner.dart';
import 'package:sona/core/sources/innertube_music_source.dart';
import 'package:sona/core/sources/lrclib_lyrics_service.dart';
import 'package:sona/core/sources/music_source.dart';

class _FakeMusicSource implements MusicSource {
  @override
  String get id => 'fake';
  @override
  String get displayName => 'Fake';
  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) async => const [];
  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async =>
      'https://example.com/${track.id}.opus';
  @override
  Future<ResolvedStream?> resolveStream(SonaTrack track, StreamingQuality quality) async =>
      ResolvedStream(url: 'https://example.com/${track.id}.opus', codec: 'OPUS', bitrateKbps: 160);
  @override
  Future<SearchResults> search(String query, {int limit = 20}) async => const SearchResults();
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
    test('parses Piped search results cleanly', () {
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

    test('picks audio format closest to target quality', () {
      final formats = [
        {'mimeType': 'video/mp4', 'bitrate': 1000000, 'url': 'https://vid'},
        {'mimeType': 'audio/webm; codecs="opus"', 'bitrate': 128000, 'url': 'https://a128'},
        {'mimeType': 'audio/webm; codecs="opus"', 'bitrate': 256000, 'url': 'https://a256'},
      ];
      expect(pickBestAudioUrl(formats, StreamingQuality.flac), 'https://a256');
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
  });

  group('SonaAudioEngine (headless mode)', () {
    test('manages queue, repeat, shuffle, EQ, and sleep timer', () async {
      final lifecycle = SonaLifecycleController();
      final engine = SonaAudioEngine(
        musicSource: _FakeMusicSource(),
        lifecycle: lifecycle,
        enableNativePlayer: false,
      );

      final t1 = const SonaTrack(
        id: '1',
        sourceType: TrackSourceType.online,
        title: 'One',
        artist: 'A',
        album: 'Al',
        durationMs: 100000,
        format: 'FLAC',
      );
      final t2Real = const SonaTrack(
        id: '2',
        sourceType: TrackSourceType.online,
        title: 'Two',
        artist: 'A',
        album: 'Al',
        durationMs: 120000,
        format: 'OPUS',
      );

      await engine.playTrack(t1, replaceQueue: [t1, t2Real], queueIndex: 0);
      expect(engine.currentTrack.value?.id, '1');
      expect(engine.isPlaying.value, isTrue);

      await engine.next();
      expect(engine.currentTrack.value?.id, '2');

      engine.reorderQueue(1, 0);
      expect(engine.queue.value.first.id, '2');

      engine.applyEqPreset(EqPreset.defaults[2]); // Bass Boost
      expect(engine.eqGainsDb.value.first, 5.5);

      engine.setPreamp(-3.0);
      expect(engine.preampDb.value, -3.0);

      engine.cycleRepeatMode();
      expect(engine.repeatMode.value, SonaRepeatMode.all);

      engine.setSleepTimer(null, endOfTrack: true);
      expect(engine.sleepTimer.value.endOfTrack, isTrue);

      await engine.dispose();
      lifecycle.dispose();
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
