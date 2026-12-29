import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/audio/sona_audio_handler.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/artwork_cache.dart';
import 'package:sona/core/sources/music_source.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Sona v0.5.1 artwork sanitization & metadata healing', () {
    test('sanitizeRemoteArtworkUrl never leaks local disk paths', () {
      expect(SonaTrack.sanitizeRemoteArtworkUrl('/home/user/cover.jpg'), isNull);
      expect(SonaTrack.sanitizeRemoteArtworkUrl('file:///data/user/0/cover.png'), isNull);
      expect(SonaTrack.sanitizeRemoteArtworkUrl(r'C:\Users\akira\cover.jpg'), isNull);
      expect(
        SonaTrack.sanitizeRemoteArtworkUrl(
          '/home/user/cover.jpg',
          cloudArtworkUrl: 'https://worker.example/api/v1/cloud/artwork/local_1',
        ),
        'https://worker.example/api/v1/cloud/artwork/local_1',
      );
      expect(
        SonaTrack.sanitizeRemoteArtworkUrl('https://i.ytimg.com/vi/abc/hqdefault.jpg'),
        'https://i.ytimg.com/vi/abc/hqdefault.jpg',
      );
    });

    test('sync payloads strip local disk paths and prefer https/cloud artwork', () async {
      final db = await SonaDatabase.openInMemory();
      addTearDown(db.close);

      await db.upsertTrack(const SonaTrack(
        id: 'local_art_1',
        sourceType: TrackSourceType.local,
        title: 'Midnight',
        artist: 'Artist A',
        album: 'Album A',
        durationMs: 180000,
        format: 'FLAC',
        artworkUrl: '/home/akira/.local/share/sona/cover.jpg',
        localPath: '/home/akira/Music/midnight.flac',
        cloudSynced: true,
        cloudArtworkUrl: 'https://worker.example/api/v1/cloud/artwork/local_art_1',
      ));
      await db.setFavorite('local_art_1', true);
      await db.createPlaylist('pl_1', 'Test PL');
      await db.addTracksToPlaylist('pl_1', ['local_art_1']);
      await db.recordPlay('local_art_1');

      final favs = await db.getFavoritesForSync();
      final pts = await db.getPlaylistTracksForSync();
      final hist = await db.getPlayHistoryForSync();

      expect(favs.single['artwork_url'], 'https://worker.example/api/v1/cloud/artwork/local_art_1');
      expect(pts.single['artwork_url'], 'https://worker.example/api/v1/cloud/artwork/local_art_1');
      expect(hist.single['artwork_url'], 'https://worker.example/api/v1/cloud/artwork/local_art_1');
    });

    test('placeholder Track / Unknown Artist never overwrites real metadata, and real metadata heals stubs', () async {
      final db = await SonaDatabase.openInMemory();
      addTearDown(db.close);
      final now = DateTime.now().millisecondsSinceEpoch;

      // 1. Insert real track, then receive placeholder favorite update -> keeps real metadata.
      await db.upsertTrack(const SonaTrack(
        id: 'yt_real',
        sourceType: TrackSourceType.online,
        title: 'Starboy',
        artist: 'The Weeknd',
        album: 'Starboy',
        durationMs: 230000,
        format: 'OPUS',
        artworkUrl: 'https://i.ytimg.com/vi/real/hq.jpg',
      ));
      await db.applyRemoteFavorite(
        trackId: 'yt_real',
        title: 'Track',
        artist: 'Unknown Artist',
        album: 'Album',
        durationMs: 0,
        format: 'OPUS',
        artworkUrl: '/data/user/0/foreign.jpg',
        updatedAtMs: now + 1000,
      );

      // 2. Insert stub track, then heal it via remote favorite with real metadata.
      await db.applyRemoteFavorite(
        trackId: 'yt_stub',
        title: '',
        artist: '',
        album: '',
        durationMs: 0,
        format: 'OPUS',
        updatedAtMs: now,
      );
      await db.applyRemoteFavorite(
        trackId: 'yt_stub',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        album: 'After Hours',
        durationMs: 200000,
        format: 'OPUS',
        artworkUrl: 'https://i.ytimg.com/vi/bl/hq.jpg',
        updatedAtMs: now + 2000,
      );

      // 3. Empty play_history must not create a Track / Unknown Artist row.
      await db.applyRemotePlayHistory(
        id: 'hist_empty',
        trackId: 'yt_ghost',
        playedAtMs: now,
        positionMs: 1000,
        title: 'Track',
        artist: 'Unknown Artist',
        updatedAtMs: now,
      );

      final all = await db.getAllTracks();
      final real = all.firstWhere((t) => t.id == 'yt_real');
      final healed = all.firstWhere((t) => t.id == 'yt_stub');
      expect(real.title, 'Starboy');
      expect(real.artist, 'The Weeknd');
      expect(real.artworkUrl, 'https://i.ytimg.com/vi/real/hq.jpg');
      expect(healed.title, 'Blinding Lights');
      expect(healed.artist, 'The Weeknd');
      expect(healed.artworkUrl, 'https://i.ytimg.com/vi/bl/hq.jpg');
      expect(all.where((t) => t.id == 'yt_ghost'), isEmpty);
    });
  });

  group('Sona v0.5.1 R2 relay transit mode', () {
    test('deleting from R2 preserves local/downloaded files and artwork, soft-deletes cloud-only tracks', () async {
      final db = await SonaDatabase.openInMemory();
      addTearDown(db.close);
      final now = DateTime.now().millisecondsSinceEpoch;

      // Track with offline downloaded file on device
      await db.upsertTrack(const SonaTrack(
        id: 'local_downloaded',
        sourceType: TrackSourceType.local,
        title: 'Kept Offline',
        artist: 'Artist',
        album: 'Album',
        durationMs: 120000,
        format: 'FLAC',
        cachedPath: '/data/user/0/dev.sona.sona/offline_cache/local_downloaded.flac',
        isDownloaded: true,
        artworkUrl: 'file:///data/user/0/dev.sona.sona/offline_cache/artwork/abc.jpg',
        cloudSynced: true,
        cloudSizeBytes: 25000000,
      ));

      // Cloud-only track with no local/cached file
      await db.applyRemoteCloudTrack(
        trackId: 'local_cloud_only',
        sha256: 'deadbeef',
        sizeBytes: 12000000,
        title: 'Cloud Only',
        artist: 'Artist',
        album: 'Album',
        durationMs: 100000,
        format: 'MP3',
        updatedAtMs: now,
      );

      final reclaimable = await db.getReclaimableCloudTracks();
      expect(reclaimable.map((t) => t.id), ['local_downloaded']);

      // Simulate tombstone from R2 delete for both tracks
      await db.applyRemoteCloudTrack(
        trackId: 'local_downloaded',
        sha256: '',
        sizeBytes: 0,
        title: '',
        artist: '',
        album: '',
        durationMs: 0,
        format: 'FLAC',
        updatedAtMs: now + 1000,
        deletedAtMs: now + 1000,
      );
      await db.clearTrackCloudSync('local_cloud_only');

      final all = await db.getAllTracks();
      final kept = all.firstWhere((t) => t.id == 'local_downloaded');
      expect(kept.cloudSynced, isFalse);
      expect(kept.cachedPath, '/data/user/0/dev.sona.sona/offline_cache/local_downloaded.flac');
      expect(kept.isDownloaded, isTrue);
      expect(kept.artworkUrl, 'file:///data/user/0/dev.sona.sona/offline_cache/artwork/abc.jpg');
      expect(all.where((t) => t.id == 'local_cloud_only'), isEmpty);
    });
  });

  group('Sona v0.5.1 Android media notification & remote local track UX', () {
    test('SonaAudioHandler emits full MediaItem with duration/artUri and PlaybackState with seek action', () async {
      final tmp = await Directory.systemTemp.createTemp('sona_art_');
      addTearDown(() => tmp.delete(recursive: true));
      ArtworkCache.setCacheDirForTest(tmp.path);
      final coverFile = File(p.join(tmp.path, 'cover.jpg'))..writeAsBytesSync([1, 2, 3]);

      final lifecycle = SonaLifecycleController();
      final engine = SonaAudioEngine(
        musicSource: _NoopMusicSource(),
        lifecycle: lifecycle,
        enableNativePlayer: false,
      );
      final handler = SonaAudioHandler(engine);
      addTearDown(() async {
        await engine.dispose();
        lifecycle.dispose();
      });

      final track = SonaTrack(
        id: 'yt_notify',
        sourceType: TrackSourceType.online,
        title: 'Notify Track',
        artist: 'Notify Artist',
        album: 'Notify Album',
        durationMs: 0,
        format: 'AAC',
        artworkUrl: 'file://${coverFile.path}',
      );

      engine.currentTrack.value = track;
      engine.currentDuration.value = const Duration(seconds: 195);
      engine.isPlaying.value = true;

      final item = handler.mediaItem.value;
      final state = handler.playbackState.value;

      expect(item, isNotNull);
      expect(item!.title, 'Notify Track');
      expect(item.artist, 'Notify Artist');
      expect(item.duration, const Duration(seconds: 195));
      expect(item.artUri, Uri.file(coverFile.path));

      expect(state.processingState, AudioProcessingState.ready);
      expect(state.playing, isTrue);
      expect(state.androidCompactActionIndices, [0, 1, 2]);
      expect(state.systemActions, contains(MediaAction.seek));
      expect(state.speed, 1.0);
    });

    test('playing an un-uploaded remote local track triggers onRemoteLocalTrackUnavailable', () async {
      final lifecycle = SonaLifecycleController();
      final engine = SonaAudioEngine(
        musicSource: _NoopMusicSource(),
        lifecycle: lifecycle,
        enableNativePlayer: false,
      );
      addTearDown(() async {
        await engine.dispose();
        lifecycle.dispose();
      });

      SonaTrack? unavailable;
      String? genericError;
      engine.onRemoteLocalTrackUnavailable = (t) => unavailable = t;
      engine.onPlaybackError = (msg) => genericError = msg;

      const remoteLocal = SonaTrack(
        id: 'local_pc_only',
        sourceType: TrackSourceType.local,
        title: 'PC Song',
        artist: 'PC Artist',
        album: 'PC Album',
        durationMs: 180000,
        format: 'FLAC',
        cloudSynced: false,
      );

      await engine.playTrack(remoteLocal);
      expect(unavailable?.id, 'local_pc_only');
      expect(genericError, isNull);
    });
  });
}
