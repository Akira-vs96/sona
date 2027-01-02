import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/sync/sync_service.dart';
import 'package:sona/core/update/app_updater.dart';

void main() {
  test('AppUpdater sanitizes assetName against path traversal', () {
    expect(AppUpdater.sanitizeAssetName('../../../etc/passwd'), 'passwd');
    expect(AppUpdater.sanitizeAssetName(r'..\..\evil.exe'), 'evil.exe');
    expect(AppUpdater.sanitizeAssetName('sona_0.8.0_amd64.deb'), 'sona_0.8.0_amd64.deb');
    expect(AppUpdater.sanitizeAssetName('..'), 'sona_update');
  });

  test('AppUpdater verifies SHA-256 checksums accurately', () async {
    final dir = await Directory.systemTemp.createTemp('sona_sha_test_');
    try {
      final f = File(p.join(dir.path, 'sona.apk'));
      final bytes = 'sona-release-binary'.codeUnits;
      await f.writeAsBytes(bytes);
      final digest = sha256.convert(bytes).toString();

      final validSums = '$digest  sona.apk\n';
      final wrongSums = '${'0' * 64}  sona.apk\n';
      final missingSums = '$digest  other.apk\n';

      expect(await AppUpdater.verifyFileSha256(f, 'sona.apk', validSums), isTrue);
      expect(await AppUpdater.verifyFileSha256(f, 'sona.apk', wrongSums), isFalse);
      expect(await AppUpdater.verifyFileSha256(f, 'sona.apk', missingSums), isFalse);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('SyncService.validateSyncServerUrl enforces HTTPS except local dev hosts', () {
    expect(
      SyncService.validateSyncServerUrl('https://sona-sync.example.com/'),
      'https://sona-sync.example.com',
    );
    expect(SyncService.validateSyncServerUrl('http://localhost:8080'), 'http://localhost:8080');
    expect(SyncService.validateSyncServerUrl('http://127.0.0.1:8080'), 'http://127.0.0.1:8080');
    expect(SyncService.validateSyncServerUrl('http://10.0.2.2:8080'), 'http://10.0.2.2:8080');

    expect(() => SyncService.validateSyncServerUrl('http://evil.example.com'), throwsFormatException);
    expect(() => SyncService.validateSyncServerUrl('ftp://example.com'), throwsFormatException);
  });
}
