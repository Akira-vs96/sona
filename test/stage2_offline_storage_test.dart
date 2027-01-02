import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/offline_storage.dart';

void main() {
  test('SonaOfflineStorage builds safe filenames and extracts trackId', () {
    const track = SonaTrack(
      id: 'yt_abc:123',
      sourceType: TrackSourceType.online,
      title: 'My/Song?*:"Name"',
      artist: 'Artist\\One|Two',
      album: 'Album',
      durationMs: 120000,
      format: 'OPUS',
    );
    final name = SonaOfflineStorage.buildSafeFilename(track, 'opus');
    expect(name.contains('/'), isFalse);
    expect(name.contains(':'), isFalse);
    expect(name.contains('*'), isFalse);
    expect(name.endsWith('[yt_abc_123].opus'), isTrue);
    expect(SonaOfflineStorage.extractTrackIdFromFilename(name), 'yt_abc_123');
  });

  test('SonaOfflineStorage saves downloads, migrates legacy cache, reconciles reinstall, and protects local_path', () async {
    final root = await Directory.systemTemp.createTemp('sona_offline_stage2_');
    final legacyDir = await Directory.systemTemp.createTemp('sona_legacy_cache_');
    final userMusicDir = await Directory.systemTemp.createTemp('sona_user_local_');
    try {
      final storage = SonaOfflineStorage(overrideRootDir: root.path);
      final db = await SonaDatabase.openInMemory();

      // 1. User local file must never be touched by clearManagedOfflineFiles
      final userFile = File(p.join(userMusicDir.path, 'keep_me.flac'));
      await userFile.writeAsBytes(List.filled(256, 42));
      const localTrack = SonaTrack(
        id: 'local_keep',
        sourceType: TrackSourceType.local,
        title: 'Keep Me',
        artist: 'Owner',
        album: 'Personal',
        durationMs: 5000,
        format: 'FLAC',
        localPath: '',
      );
      await db.upsertTrack(localTrack.copyWith(localPath: userFile.path));

      // 2. Save a completed download into persistent Sona folder + index
      final tempFile = File(p.join(legacyDir.path, 'tmp_dl.opus.part'));
      await tempFile.writeAsBytes(List.filled(1024, 7));
      const onlineTrack = SonaTrack(
        id: 'yt_song1',
        sourceType: TrackSourceType.online,
        title: 'Starlight',
        artist: 'Muse',
        album: 'Black Holes',
        durationMs: 240000,
        format: 'OPUS',
      );
      await db.upsertTrack(onlineTrack);
      final entry = await storage.saveCompletedDownload(
        track: onlineTrack,
        tempPath: tempFile.path,
        ext: 'opus',
        fileSizeBytes: 1024,
      );
      expect(File(p.join(root.path, entry.filename)).existsSync(), isTrue);
      expect(File(p.join(root.path, kOfflineIndexFilename)).existsSync(), isTrue);

      // 3. Migrate a legacy file from offline_cache
      final legacyFile = File(p.join(legacyDir.path, 'yt_old.mp3'));
      await legacyFile.writeAsBytes(List.filled(512, 3));
      const legacyTrack = SonaTrack(
        id: 'yt_old',
        sourceType: TrackSourceType.online,
        title: 'Old Track',
        artist: 'Retro',
        album: 'Archive',
        durationMs: 180000,
        format: 'MP3',
      );
      await db.upsertTrack(legacyTrack);
      await db.markDownloaded(legacyTrack.id, legacyFile.path, 512);
      final migratedCount = await storage.migrateLegacyCache(db, legacyDirOverride: legacyDir.path);
      expect(migratedCount, 1);
      expect(await legacyFile.exists(), isFalse);
      await db.close();

      // 4. Simulate uninstall + reinstall: brand new EMPTY database scans existing Sona folder
      final freshDb = await SonaDatabase.openInMemory();
      final restoredCount = await storage.reconcilePersistentOfflineFolder(freshDb);
      expect(restoredCount, 2);
      final downloadedAfterReinstall = await freshDb.getDownloadedTracks();
      expect(downloadedAfterReinstall.map((t) => t.id).toSet(), {'yt_song1', 'yt_old'});
      final restoredSong = downloadedAfterReinstall.firstWhere((t) => t.id == 'yt_song1');
      expect(restoredSong.title, 'Starlight');
      expect(restoredSong.artist, 'Muse');
      expect(restoredSong.isDownloaded, isTrue);

      // 5. Clearing managed offline files leaves user local_path intact
      await storage.clearManagedOfflineFiles();
      expect(await userFile.exists(), isTrue);
      final remainingIndex = await storage.readIndex();
      expect(remainingIndex, isEmpty);
      await freshDb.close();
    } finally {
      await root.delete(recursive: true);
      await legacyDir.delete(recursive: true);
      await userMusicDir.delete(recursive: true);
    }
  });
}
