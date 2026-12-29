import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/platform/android_media_store.dart';
import 'package:sona/core/utils/local_track_id.dart';

void main() {
  group('Sona v0.5.2 Android MediaStore parsing', () {
    test('parseMediaStoreFolders filters empty entries, detects SD card, and sorts by count desc', () {
      final folders = parseMediaStoreFolders([
        {
          'path': '/storage/emulated/0/Download',
          'name': 'Download',
          'trackCount': 5,
          'isExternal': false,
        },
        {
          'path': '/storage/1234-5678/Music',
          'name': 'Music',
          'trackCount': 42,
        },
        {
          'path': '',
          'name': 'Empty',
          'trackCount': 10,
        },
        {
          'path': '/storage/emulated/0/EmptyDir',
          'name': 'EmptyDir',
          'trackCount': 0,
        },
        {
          'path': '/storage/emulated/0/Android/media/org.telegram.messenger/Telegram/Telegram Audio',
          'name': '',
          'trackCount': 12,
          'isExternal': false,
        },
      ]);

      expect(folders.length, 3);
      expect(folders[0].path, '/storage/1234-5678/Music');
      expect(folders[0].isExternal, isTrue);
      expect(folders[0].trackCount, 42);

      expect(folders[1].name, 'Telegram Audio');
      expect(folders[1].isExternal, isFalse);
      expect(folders[1].trackCount, 12);

      expect(folders[2].name, 'Download');
      expect(folders[2].isExternal, isFalse);
    });

    test('parseMediaStoreTracks produces deterministic local IDs, file:// artwork, and safe defaults', () {
      final tracks = parseMediaStoreTracks([
        {
          'path': '/storage/emulated/0/Music/midnight.flac',
          'title': 'Midnight City',
          'artist': 'M83',
          'album': 'Hurry Up',
          'durationMs': 243000,
          'sizeBytes': 32000000,
          'format': 'flac',
          'artworkPath': '/data/user/0/dev.sona.sona/files/covers/ms_1234.jpg',
        },
        {
          'path': '/storage/emulated/0/Download/demo_track.mp3',
          'title': '',
          'artist': '<unknown>',
          'album': '',
          'durationMs': 90000,
          'sizeBytes': 2000000,
          'format': '',
          'artworkPath': null,
        },
      ]);

      expect(tracks.length, 2);

      final t0 = tracks[0];
      expect(t0.id, localTrackIdForPath('/storage/emulated/0/Music/midnight.flac'));
      expect(t0.sourceType, TrackSourceType.local);
      expect(t0.title, 'Midnight City');
      expect(t0.artist, 'M83');
      expect(t0.format, 'FLAC');
      expect(t0.artworkUrl, 'file:///data/user/0/dev.sona.sona/files/covers/ms_1234.jpg');
      expect(t0.isDownloaded, isTrue);

      final t1 = tracks[1];
      expect(t1.id, localTrackIdForPath('/storage/emulated/0/Download/demo_track.mp3'));
      expect(t1.title, 'demo_track');
      expect(t1.artist, 'Unknown Artist');
      expect(t1.album, 'Album');
      expect(t1.format, 'MP3');
      expect(t1.artworkUrl, isNull);
    });
  });
}
