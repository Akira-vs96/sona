import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/rust/dart_fallback_scanner.dart';
import 'package:sona/core/sources/audius_music_source.dart';
import 'package:sona/core/sources/composite_music_source.dart';
import 'package:sona/core/sources/innertube_music_source.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sources/soundcloud_music_source.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/shared/widgets/sona_toast.dart';

class _StubMusicSource implements MusicSource {
  final List<String> invalidated = [];
  @override
  String get id => 'stub';
  @override
  String get displayName => 'Stub';
  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) async => const [];
  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {
    invalidated.add('${track.id}:${failedRoute ?? ""}');
  }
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
  @override
  bool supportsTrack(SonaTrack track) => track.sourceType == TrackSourceType.online;
}

class _FakeInnerTube extends InnerTubeMusicSource {
  final List<String> invalidated = [];
  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {
    invalidated.add('${track.id}:${failedRoute ?? ""}');
  }
}

class _FakeSoundCloud extends SoundCloudMusicSource {
  final List<String> invalidated = [];
  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {
    invalidated.add('${track.id}:${failedRoute ?? ""}');
  }
}

class _FakeAudius extends AudiusMusicSource {
  final List<String> invalidated = [];
  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {
    invalidated.add('${track.id}:${failedRoute ?? ""}');
  }
}

void main() {
  test('DartFallbackScanner parses FLAC STREAMINFO bps and totalSamples accurately', () async {
    final dir = await Directory.systemTemp.createTemp('sona_flac_test_');
    try {
      final file = File(p.join(dir.path, 'Artist - Song.flac'));
      final header = Uint8List(42);
      // "fLaC"
      header.setRange(0, 4, 'fLaC'.codeUnits);
      // Last-metadata-block flag (0x80) | STREAMINFO type (0x00)
      header[4] = 0x80;
      header[7] = 34; // STREAMINFO length
      // Sample rate = 44100 (0x0AC44) -> 20 bits across bytes 18..20[7:4]
      const sr = 44100;
      // Channels = 2 (stored as 1) -> 3 bits in byte 20[3:1]
      const chMinus1 = 1;
      // Bits per sample = 16 (stored as 15 = 0b01111) -> byte 20[0] + byte 21[7:4]
      const bpsMinus1 = 15;
      // Total samples = 44100 * 10 = 441000 (0x00006BAA8) -> byte 21[3:0] + bytes 22..25
      const totalSamples = 441000;

      header[18] = (sr >> 12) & 0xFF;
      header[19] = (sr >> 4) & 0xFF;
      header[20] = ((sr & 0x0F) << 4) | ((chMinus1 & 0x07) << 1) | ((bpsMinus1 >> 4) & 0x01);
      header[21] = ((bpsMinus1 & 0x0F) << 4) | ((totalSamples >> 32) & 0x0F);
      header[22] = (totalSamples >> 24) & 0xFF;
      header[23] = (totalSamples >> 16) & 0xFF;
      header[24] = (totalSamples >> 8) & 0xFF;
      header[25] = totalSamples & 0xFF;

      await file.writeAsBytes(header);
      final scanned = await scanDirectoryDartFallback(dir.path);
      expect(scanned, hasLength(1));
      expect(scanned.first.sampleRate, 44100);
      expect(scanned.first.bitDepth, 16);
      expect(scanned.first.durationMs, 10000);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('InnerTubeMusicSource excludes au_ tracks and CompositeMusicSource delegates invalidation', () {
    final yt = _FakeInnerTube();
    final sc = _FakeSoundCloud();
    final au = _FakeAudius();
    final composite = CompositeMusicSource(innerTube: yt, soundCloud: sc, audius: au);

    const auTrack = SonaTrack(
      id: 'au_123',
      sourceType: TrackSourceType.online,
      title: 'A',
      artist: 'B',
      album: 'C',
      durationMs: 1000,
      format: 'MP3',
    );
    const scTrack = SonaTrack(
      id: 'sc_456',
      sourceType: TrackSourceType.online,
      title: 'A',
      artist: 'B',
      album: 'C',
      durationMs: 1000,
      format: 'MP3',
    );
    const ytTrack = SonaTrack(
      id: 'yt_789',
      sourceType: TrackSourceType.online,
      title: 'A',
      artist: 'B',
      album: 'C',
      durationMs: 1000,
      format: 'OPUS',
    );

    expect(yt.supportsTrack(auTrack), isFalse);
    expect(yt.supportsTrack(scTrack), isFalse);
    expect(yt.supportsTrack(ytTrack), isTrue);

    composite.invalidateStreamCache(auTrack);
    composite.invalidateStreamCache(scTrack);
    composite.invalidateStreamCache(ytTrack, failedRoute: 'soundcloud_fallback');

    expect(au.invalidated, ['au_123:']);
    expect(sc.invalidated, ['sc_456:', 'yt_789:soundcloud_fallback']);
    expect(yt.invalidated, ['yt_789:soundcloud_fallback']);
  });

  test('SonaAudioEngine playTrack(replaceQueue) aligns missing track and applySyncedAudioPreferences shuffles', () async {
    final db = await SonaDatabase.openInMemory();
    final lifecycle = SonaLifecycleController();
    final engine = SonaAudioEngine(
      musicSource: _StubMusicSource(),
      lifecycle: lifecycle,
      enableNativePlayer: false,
    );
    final t1 = const SonaTrack(
      id: 't1',
      sourceType: TrackSourceType.online,
      title: 'One',
      artist: 'A',
      album: 'Al',
      durationMs: 1000,
      format: 'OPUS',
    );
    final t2 = const SonaTrack(
      id: 't2',
      sourceType: TrackSourceType.online,
      title: 'Two',
      artist: 'A',
      album: 'Al',
      durationMs: 1000,
      format: 'OPUS',
    );
    final extra = const SonaTrack(
      id: 't_extra',
      sourceType: TrackSourceType.online,
      title: 'Extra',
      artist: 'A',
      album: 'Al',
      durationMs: 1000,
      format: 'OPUS',
    );

    await engine.playTrack(extra, replaceQueue: [t1, t2]);
    expect(engine.currentIndex.value, 0);
    expect(engine.queueItems.value[engine.currentIndex.value].track.id, 't_extra');
    expect(engine.queueItems.value.length, 3);

    engine.applySyncedAudioPreferences({'audio_shuffle': '1'});
    expect(engine.shuffle.value, isTrue);
    engine.applySyncedAudioPreferences({'audio_shuffle': '0'});
    expect(engine.shuffle.value, isFalse);
    expect(engine.queueItems.value.map((e) => e.track.id).toList(), ['t_extra', 't1', 't2']);

    await engine.dispose();
    lifecycle.dispose();
    await db.close();
  });

  test('SonaDatabase cascades tombstones on applyRemoteLibraryTrack and removeLocalFolder', () async {
    final db = await SonaDatabase.openInMemory();
    const folder = '/tmp/sona_test_folder';
    final track = const SonaTrack(
      id: 'local_t1',
      sourceType: TrackSourceType.local,
      title: 'Local',
      artist: 'Artist',
      album: 'Album',
      durationMs: 1000,
      format: 'FLAC',
      localPath: '$folder/song.flac',
    );
    await db.upsertTrack(track);
    await db.setFavorite(track.id, true);
    await db.createPlaylist('pl_1', 'Mix');
    await db.addTracksToPlaylist('pl_1', [track.id]);
    await db.recordPlay(track.id);

    final deletedCount = await db.removeLocalFolder(folder);
    expect(deletedCount, 1);
    expect(await db.getAllTracks(), isEmpty);
    expect(await db.getFavoriteTracks(), isEmpty);
    expect(await db.getPlaylistTracks('pl_1'), isEmpty);
    expect(await db.getRecentlyPlayed(), isEmpty);

    // Online track tombstone cascade via applyRemoteLibraryTrack
    final online = const SonaTrack(
      id: 'yt_t2',
      sourceType: TrackSourceType.online,
      title: 'Online',
      artist: 'Artist',
      album: 'Album',
      durationMs: 2000,
      format: 'OPUS',
    );
    await db.upsertTrack(online);
    await db.setFavorite(online.id, true);
    final futureMs = DateTime.now().millisecondsSinceEpoch + 60000;
    await db.applyRemoteLibraryTrack(
      trackId: online.id,
      sourceType: 'online',
      title: 'Online',
      artist: 'Artist',
      album: 'Album',
      durationMs: 2000,
      format: 'OPUS',
      addedAtMs: futureMs - 1000,
      updatedAtMs: futureMs,
      deletedAtMs: futureMs,
    );
    expect(await db.getFavoriteTracks(), isEmpty);

    // Stale cloud tombstone must be ignored
    const cloudTrack = SonaTrack(
      id: 'local_cloud',
      sourceType: TrackSourceType.local,
      title: 'Cloud',
      artist: 'Artist',
      album: 'Album',
      durationMs: 2000,
      format: 'FLAC',
      cloudSynced: true,
      cloudSha256: 'abc',
      cloudSizeBytes: 123,
    );
    await db.upsertTrack(cloudTrack);
    await db.applyRemoteCloudTrack(
      trackId: cloudTrack.id,
      sha256: 'abc',
      sizeBytes: 123,
      title: 'Cloud',
      artist: 'Artist',
      album: 'Album',
      durationMs: 2000,
      format: 'FLAC',
      updatedAtMs: 1, // stale timestamp
      deletedAtMs: 1,
    );
    final stillCloud = (await db.getAllTracks()).firstWhere((t) => t.id == cloudTrack.id);
    expect(stillCloud.cloudSynced, isTrue);

    await db.close();
  });

  testWidgets('SonaToastOverlay styles error toast with danger color', (tester) async {
    final db = await SonaDatabase.openInMemory();
    final services = await SonaServices.bootstrap(overrideDb: db, enableNativePlayer: false);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sonaServicesProvider.overrideWithValue(services)],
        child: MaterialApp(
          theme: SonaTheme.build(Brightness.dark),
          home: const Scaffold(
            body: Stack(
              children: [
                SonaToastOverlay(),
              ],
            ),
          ),
        ),
      ),
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(SonaToastOverlay)));
    container.read(sonaControllerProvider.notifier).showToast('Ошибка теста', isError: true);
    await tester.pump();

    expect(find.text('Ошибка теста'), findsOneWidget);
    final containerWidget = tester.widget<Container>(
      find.ancestor(of: find.text('Ошибка теста'), matching: find.byType(Container)).first,
    );
    final deco = containerWidget.decoration as BoxDecoration;
    final border = deco.border as Border;
    expect(border.top.color, SonaPalette.dark.danger.withAlpha(140));

    await tester.pump(const Duration(seconds: 4));
    await services.dispose();
  });
}
