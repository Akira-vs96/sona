import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/artwork_cache.dart';

void main() {
  test('Key immutable models implement value equality and hashCode', () {
    final now = DateTime.utc(2027, 1, 1);
    const t1 = SonaTrack(
      id: 't1',
      sourceType: TrackSourceType.online,
      title: 'A',
      artist: 'B',
      album: 'C',
      durationMs: 1000,
      format: 'OPUS',
      waveform: [0.2, 0.5, 0.8],
    );
    const t2 = SonaTrack(
      id: 't1',
      sourceType: TrackSourceType.online,
      title: 'A',
      artist: 'B',
      album: 'C',
      durationMs: 1000,
      format: 'OPUS',
      waveform: [0.2, 0.5, 0.8],
    );
    expect(t1, equals(t2));
    expect(t1.hashCode, equals(t2.hashCode));

    expect(
      SonaPlaylist(id: 'p1', name: 'Mix', trackCount: 2, updatedAt: now),
      equals(SonaPlaylist(id: 'p1', name: 'Mix', trackCount: 2, updatedAt: now)),
    );
    expect(
      const QueueItem(queueItemId: 'q1', track: t1),
      equals(const QueueItem(queueItemId: 'q1', track: t2)),
    );
    expect(
      const PlaybackProgress(position: Duration(seconds: 10), duration: Duration(seconds: 60)),
      equals(const PlaybackProgress(position: Duration(seconds: 10), duration: Duration(seconds: 60))),
    );
    expect(
      LocalFolderInfo(path: '/music', trackCount: 5, lastScannedAt: now),
      equals(LocalFolderInfo(path: '/music', trackCount: 5, lastScannedAt: now)),
    );
    expect(
      const CloudQuotaInfo(usedBytes: 100, limitBytes: 1000, trackCount: 1),
      equals(const CloudQuotaInfo(usedBytes: 100, limitBytes: 1000, trackCount: 1)),
    );
    expect(
      const DownloadTaskState(trackId: 't1', title: 'A', artist: 'B', status: 'downloading', progress: 0.5),
      equals(const DownloadTaskState(trackId: 't1', title: 'A', artist: 'B', status: 'downloading', progress: 0.5)),
    );
  });

  test('ArtworkCache.enforceCacheLimit evicts oldest files first', () async {
    final dir = await Directory.systemTemp.createTemp('sona_art_lru_');
    try {
      ArtworkCache.setCacheDirForTest(dir.path);
      final oldFile = File(p.join(dir.path, 'old.jpg'));
      final newFile = File(p.join(dir.path, 'new.jpg'));
      await oldFile.writeAsBytes(List.filled(100, 1));
      await newFile.writeAsBytes(List.filled(100, 2));
      oldFile.setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 2)));
      newFile.setLastModifiedSync(DateTime.now());

      final evicted = await ArtworkCache.enforceCacheLimit(maxBytes: 120);
      expect(evicted, 1);
      expect(await oldFile.exists(), isFalse);
      expect(await newFile.exists(), isTrue);
    } finally {
      ArtworkCache.setCacheDirForTest(null);
      await dir.delete(recursive: true);
    }
  });

  test('SonaDatabase.runInTransaction batches writes atomically', () async {
    final db = await SonaDatabase.openInMemory();
    await db.runInTransaction(() async {
      await db.setSetting('k1', 'v1');
      await db.setSetting('k2', 'v2');
    });
    expect(await db.getSetting('k1'), 'v1');
    expect(await db.getSetting('k2'), 'v2');
    await db.close();
  });
}
