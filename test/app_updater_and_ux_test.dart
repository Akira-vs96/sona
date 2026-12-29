import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/update/app_updater.dart';

class _MockGitHubAdapter implements HttpClientAdapter {
  _MockGitHubAdapter(this.statusCode, this.body);
  final int statusCode;
  final Map<String, dynamic> body;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      jsonEncode(body),
      statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }
}

class _NetworkErrorAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    throw DioException(
      requestOptions: options,
      type: DioExceptionType.connectionError,
      message: 'No internet',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppUpdater semver and asset selection', () {
    test('compareSemver handles v prefix and +build suffixes', () {
      expect(compareSemver('v0.6.0', '0.5.3+12'), greaterThan(0));
      expect(compareSemver('v0.5.3', '0.5.3+12'), 0);
      expect(compareSemver('0.5.2', 'v0.5.3'), lessThan(0));
      expect(compareSemver('1.0.0-beta.1', '0.9.9'), greaterThan(0));
    });

    test('selectReleaseAsset picks right binary per OS and falls back cleanly', () {
      final assets = [
        {'name': 'sona-universal-release.apk', 'browser_download_url': 'https://gh/uni.apk', 'size': 10},
        {'name': 'sona-arm64-v8a-release.apk', 'browser_download_url': 'https://gh/arm64.apk', 'size': 8},
        {'name': 'sona_0.6.0_amd64.deb', 'browser_download_url': 'https://gh/app.deb', 'size': 20},
        {'name': 'Sona-x86_64.AppImage', 'browser_download_url': 'https://gh/app.AppImage', 'size': 25},
        {'name': 'Sona-Setup-x64.exe', 'browser_download_url': 'https://gh/setup.exe', 'size': 30},
        {'name': 'Sona-iOS-unsigned.ipa', 'browser_download_url': 'https://gh/app.ipa', 'size': 15},
      ];

      expect(selectReleaseAsset(assets, SonaUpdatePlatform.androidArm64)?.name, 'sona-arm64-v8a-release.apk');
      expect(selectReleaseAsset(assets, SonaUpdatePlatform.androidUniversal)?.name, 'sona-universal-release.apk');
      expect(selectReleaseAsset(assets, SonaUpdatePlatform.linuxDeb)?.name, 'sona_0.6.0_amd64.deb');
      expect(selectReleaseAsset(assets, SonaUpdatePlatform.linuxAppImage)?.name, 'Sona-x86_64.AppImage');
      expect(selectReleaseAsset(assets, SonaUpdatePlatform.windowsExe)?.name, 'Sona-Setup-x64.exe');
      expect(selectReleaseAsset(assets, SonaUpdatePlatform.ios)?.name, 'Sona-iOS-unsigned.ipa');

      // Fallback when arm64 APK is missing
      final noArm64 = assets.where((a) => a['name'] != 'sona-arm64-v8a-release.apk').toList();
      expect(selectReleaseAsset(noArm64, SonaUpdatePlatform.androidArm64)?.name, 'sona-universal-release.apk');
    });

    test('checkForUpdate reports update available, already latest, 403 rate limit, and network error', () async {
      final updateDio = Dio()
        ..httpClientAdapter = _MockGitHubAdapter(200, {
          'tag_name': 'v0.7.0',
          'html_url': 'https://github.com/Akira-vs96/sona/releases/tag/v0.7.0',
          'body': 'New release',
          'assets': [
            {'name': 'sona_0.7.0_amd64.deb', 'browser_download_url': 'https://gh/app.deb', 'size': 1234},
          ],
        });
      final res = await AppUpdater(dio: updateDio).checkForUpdate(
        currentVersion: '0.6.0',
        platform: SonaUpdatePlatform.linuxDeb,
      );
      expect(res.hasUpdate, isTrue);
      expect(res.info?.assetName, 'sona_0.7.0_amd64.deb');
      expect(res.errorMessage, isNull);

      final sameDio = Dio()
        ..httpClientAdapter = _MockGitHubAdapter(200, {
          'tag_name': 'v0.6.0',
          'html_url': 'https://github.com/Akira-vs96/sona/releases/tag/v0.6.0',
          'assets': <Map<String, dynamic>>[],
        });
      final sameRes = await AppUpdater(dio: sameDio).checkForUpdate(
        currentVersion: '0.6.0',
        platform: SonaUpdatePlatform.linuxDeb,
      );
      expect(sameRes.hasUpdate, isFalse);
      expect(sameRes.errorMessage, isNull);

      final rateDio = Dio()..httpClientAdapter = _MockGitHubAdapter(403, {'message': 'rate limit'});
      final rateRes = await AppUpdater(dio: rateDio).checkForUpdate(
        currentVersion: '0.6.0',
        platform: SonaUpdatePlatform.linuxDeb,
      );
      expect(rateRes.hasUpdate, isFalse);
      expect(rateRes.errorMessage, contains('403'));

      final netDio = Dio()..httpClientAdapter = _NetworkErrorAdapter();
      final netRes = await AppUpdater(dio: netDio).checkForUpdate(
        currentVersion: '0.6.0',
        platform: SonaUpdatePlatform.linuxDeb,
      );
      expect(netRes.hasUpdate, isFalse);
      expect(netRes.errorMessage, isNotNull);
    });
  });

  group('Undo delete and broken placeholder cleanup', () {
    test('restorePlayHistoryTrack and restoreTrackFromTombstone undo soft deletes', () async {
      final db = await SonaDatabase.openInMemory();
      final t = SonaTrack(
        id: 'yt_undo1',
        sourceType: TrackSourceType.online,
        title: 'Undo Track',
        artist: 'Artist',
        album: 'Album',
        durationMs: 180000,
        format: 'OPUS',
        addedAt: DateTime(2026),
      );
      await db.upsertTrack(t);
      await db.recordPlay(t.id);

      await db.removeFromPlayHistory(t.id);
      expect(await db.getRecentlyPlayed(), isEmpty);

      await db.restorePlayHistoryTrack(t.id);
      expect((await db.getRecentlyPlayed()).map((e) => e.id).toList(), [t.id]);

      await db.softDeleteTrackFromLibrary(t.id);
      expect(await db.getAllTracks(), isEmpty);

      await db.restoreTrackFromTombstone(t.id);
      expect((await db.getAllTracks()).map((e) => e.id).toList(), [t.id]);

      await db.close();
    });

    test('getRecentlyPlayed hides broken placeholders and cleanBrokenPlaceholderTracks tombstones them', () async {
      final db = await SonaDatabase.openInMemory();
      final broken = SonaTrack(
        id: 'yt_broken',
        sourceType: TrackSourceType.online,
        title: 'Track',
        artist: 'Unknown Artist',
        album: 'Album',
        durationMs: 0,
        format: 'OPUS',
        addedAt: DateTime(2026),
      );
      final good = SonaTrack(
        id: 'yt_good',
        sourceType: TrackSourceType.online,
        title: 'Real Song',
        artist: 'Real Artist',
        album: 'Real Album',
        durationMs: 210000,
        format: 'OPUS',
        addedAt: DateTime(2026),
      );
      await db.upsertTracksBatch([broken, good]);
      await db.recordPlay(broken.id);
      await db.recordPlay(good.id);

      final recent = await db.getRecentlyPlayed();
      expect(recent.map((e) => e.id).toList(), [good.id]);

      final cleaned = await db.cleanBrokenPlaceholderTracks();
      expect(cleaned, 1);
      expect((await db.getAllTracks()).map((e) => e.id).toList(), [good.id]);

      await db.close();
    });
  });
}
