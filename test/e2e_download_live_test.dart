import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/audio/stream_diagnostics_log.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/audius_music_source.dart';
import 'package:sona/core/sources/composite_music_source.dart';
import 'package:sona/core/sources/download_manager.dart';
import 'package:sona/core/sources/innertube_music_source.dart';
import 'package:sona/core/sources/soundcloud_music_source.dart';

void main() {
  final runLive = Platform.environment['SONA_LIVE_E2E'] == '1';

  test(
    'Live E2E: search and download "High Enough K.Flay" with native transport',
    () async {
      final db = await SonaDatabase.openInMemory();
      final tempDir = await Directory.systemTemp.createTemp('sona_live_e2e_');
      final diag = StreamDiagnosticsLog();

      final source = CompositeMusicSource(
        innerTube: InnerTubeMusicSource(),
        soundCloud: SoundCloudMusicSource(),
        audius: AudiusMusicSource(),
      );
      final dm = DownloadManager(
        db: db,
        musicSource: source,
        useNativeTransport: true,
        diagnostics: diag,
      );
      dm.setCacheDirForTest(tempDir.path);

      try {
        final results = await source.search('High Enough K.Flay', limit: 10);
        expect(results.tracks, isNotEmpty, reason: 'Live search returned no tracks');
        final track = results.tracks.firstWhere(
          (t) => t.title.toLowerCase().contains('high enough'),
          orElse: () => results.tracks.first,
        );
        // ignore: avoid_print
        print('Found track: id=${track.id} title="${track.title}" artist="${track.artist}" durMs=${track.durationMs}');
        expect(SonaDatabase.isDurationString(track.artist), isFalse);

        await dm.downloadTrack(track);
        final task = dm.tasks.value[track.id];
        // ignore: avoid_print
        print('Download task: status=${task?.status} bytes=${task?.downloadedBytes} err=${task?.error}');
        // ignore: avoid_print
        print(diag.formatReport(appVersion: '0.6.3'));

        expect(task?.status, 'completed', reason: task?.error ?? 'Download failed');
        final files = await tempDir.list().where((e) => e is File).cast<File>().toList();
        expect(files, isNotEmpty);
        final size = await files.first.length();
        // ignore: avoid_print
        print('Downloaded file: ${files.first.path} ($size bytes)');
        expect(size, greaterThan(1024 * 1024));
        expect(diag.formatReport(appVersion: '0.6.3'), isNot(contains('truncated_duration')));
      } finally {
        dm.dispose();
        await db.close();
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
    skip: !runLive ? 'Set SONA_LIVE_E2E=1 to run live network download test' : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
