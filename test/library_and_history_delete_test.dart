import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Library deletion tombstones', () {
    test('softDeleteTrackFromLibrary sets tombstones across all tables and keeps local file', () async {
      final db = await SonaDatabase.openInMemory();
      final tmpDir = await Directory.systemTemp.createTemp('sona_del_test_');
      final localFile = File('${tmpDir.path}/song.flac');
      await localFile.writeAsBytes([1, 2, 3, 4]);

      final cachedFile = File('${tmpDir.path}/cached.opus');
      await cachedFile.writeAsBytes([5, 6, 7, 8]);

      final track = SonaTrack(
        id: 'local_abc123',
        sourceType: TrackSourceType.local,
        title: 'Studio Track',
        artist: 'Artist',
        album: 'Album',
        durationMs: 180000,
        format: 'FLAC',
        localPath: localFile.path,
        cachedPath: cachedFile.path,
        isDownloaded: true,
        isFavorite: true,
        addedAt: DateTime(2026),
      );

      await db.upsertTrack(track);
      await db.setFavorite(track.id, true);
      await db.createPlaylist('pl_1', 'Favorites Mix');
      await db.addTracksToPlaylist('pl_1', [track.id]);
      await db.recordPlay(track.id);

      // Simulate controller deleting only cached copy, never local_path
      if (await cachedFile.exists()) {
        await cachedFile.delete();
      }
      await db.softDeleteTrackFromLibrary(track.id);

      expect(await localFile.exists(), isTrue);
      expect(await cachedFile.exists(), isFalse);
      expect(await db.getAllTracks(), isEmpty);
      expect(await db.getRecentlyPlayed(), isEmpty);
      expect(await db.getPlaylistTracks('pl_1'), isEmpty);

      final favSync = await db.getFavoritesForSync();
      expect(favSync.any((f) => f['track_id'] == track.id && f['deleted_at'] != null), isTrue);

      final ptSync = await db.getPlaylistTracksForSync();
      expect(ptSync.any((pt) => pt['track_id'] == track.id && pt['deleted_at'] != null), isTrue);

      final histSync = await db.getPlayHistoryForSync();
      expect(histSync.any((h) => h['track_id'] == track.id && h['deleted_at'] != null), isTrue);

      await db.close();
      await tmpDir.delete(recursive: true);
    });
  });

  group('Play history deletion tombstones', () {
    test('removeFromPlayHistory removes single track and emits deleted_at tombstone', () async {
      final db = await SonaDatabase.openInMemory();
      final t1 = SonaTrack(
        id: 'yt_one',
        sourceType: TrackSourceType.online,
        title: 'One',
        artist: 'A',
        album: 'Al',
        durationMs: 200000,
        format: 'OPUS',
        addedAt: DateTime(2026),
      );
      final t2 = SonaTrack(
        id: 'yt_two',
        sourceType: TrackSourceType.online,
        title: 'Two',
        artist: 'A',
        album: 'Al',
        durationMs: 200000,
        format: 'OPUS',
        addedAt: DateTime(2026),
      );
      await db.upsertTracksBatch([t1, t2]);
      await db.recordPlay(t1.id);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await db.recordPlay(t2.id);

      await db.removeFromPlayHistory(t1.id);

      final recent = await db.getRecentlyPlayed();
      expect(recent.map((t) => t.id).toList(), [t2.id]);

      final syncRows = await db.getPlayHistoryForSync();
      final row1 = syncRows.firstWhere((r) => r['track_id'] == t1.id);
      final row2 = syncRows.firstWhere((r) => r['track_id'] == t2.id);
      expect(row1['deleted_at'], isNotNull);
      expect(row2['deleted_at'], isNull);

      await db.close();
    });

    test('clearPlayHistory clears all entries and emits tombstones for sync', () async {
      final db = await SonaDatabase.openInMemory();
      final t1 = SonaTrack(
        id: 'yt_a',
        sourceType: TrackSourceType.online,
        title: 'Alpha',
        artist: 'A',
        album: 'Al',
        durationMs: 180000,
        format: 'OPUS',
        addedAt: DateTime(2026),
      );
      final t2 = SonaTrack(
        id: 'yt_b',
        sourceType: TrackSourceType.online,
        title: 'Beta',
        artist: 'A',
        album: 'Al',
        durationMs: 180000,
        format: 'OPUS',
        addedAt: DateTime(2026),
      );
      await db.upsertTracksBatch([t1, t2]);
      await db.recordPlay(t1.id);
      await db.recordPlay(t2.id);

      await db.clearPlayHistory();

      expect(await db.getRecentlyPlayed(), isEmpty);
      final syncRows = await db.getPlayHistoryForSync();
      expect(syncRows.length, 2);
      expect(syncRows.every((r) => r['deleted_at'] != null), isTrue);

      await db.close();
    });
  });
}
