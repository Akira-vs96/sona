import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

const String kSonaAppVersion = '0.8.0';
const String kSonaLatestReleaseApiUrl =
    'https://api.github.com/repos/Akira-vs96/sona/releases/latest';
const String kSonaLatestReleaseUrl =
    'https://github.com/Akira-vs96/sona/releases/latest';

enum SonaUpdatePlatform {
  androidArm64,
  androidUniversal,
  linuxDeb,
  linuxAppImage,
  windowsExe,
  ios,
  unknown,
}

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.tagName,
    required this.releaseNotes,
    required this.releaseUrl,
    this.assetName,
    this.assetUrl,
    this.assetSizeBytes = 0,
    this.checksumsUrl,
  });

  final String currentVersion;
  final String latestVersion;
  final String tagName;
  final String releaseNotes;
  final String releaseUrl;
  final String? assetName;
  final String? assetUrl;
  final int assetSizeBytes;
  final String? checksumsUrl;

  bool get hasDownloadableAsset => assetUrl != null && assetUrl!.isNotEmpty;
}

class AppUpdateCheckResult {
  const AppUpdateCheckResult({
    required this.hasUpdate,
    this.info,
    this.errorMessage,
  });

  final bool hasUpdate;
  final AppUpdateInfo? info;
  final String? errorMessage;
}

/// Compares two semantic version strings (strips leading `v`, ignores `+build` / `-pre`).
/// Returns `> 0` if `a > b`, `< 0` if `a < b`, `0` if equal.
int compareSemver(String a, String b) {
  List<int> parse(String raw) {
    final cleaned = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
    final core = cleaned.split(RegExp(r'[+\-]')).first;
    final parts = core.split('.');
    return [
      parts.isNotEmpty ? (int.tryParse(parts[0]) ?? 0) : 0,
      parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0,
      parts.length > 2 ? (int.tryParse(parts[2]) ?? 0) : 0,
    ];
  }

  final pa = parse(a);
  final pb = parse(b);
  for (var i = 0; i < 3; i++) {
    if (pa[i] != pb[i]) return pa[i].compareTo(pb[i]);
  }
  return 0;
}

/// Picks the best GitHub Release asset for the target platform and architecture.
({String name, String url, int size})? selectReleaseAsset(
  List<Map<String, dynamic>> assets,
  SonaUpdatePlatform platform,
) {
  ({String name, String url, int size})? pick(bool Function(String lowerName) pred) {
    for (final a in assets) {
      final name = (a['name'] as String?) ?? '';
      final url = (a['browser_download_url'] as String?) ?? '';
      if (name.isEmpty || url.isEmpty) continue;
      if (pred(name.toLowerCase())) {
        return (
          name: name,
          url: url,
          size: (a['size'] as num?)?.toInt() ?? 0,
        );
      }
    }
    return null;
  }

  switch (platform) {
    case SonaUpdatePlatform.androidArm64:
      return pick((n) => n == 'sona-arm64-v8a-release.apk') ??
          pick((n) => n.contains('arm64') && n.endsWith('.apk')) ??
          pick((n) => n == 'sona-universal-release.apk') ??
          pick((n) => n.endsWith('.apk'));
    case SonaUpdatePlatform.androidUniversal:
      return pick((n) => n == 'sona-universal-release.apk') ??
          pick((n) => n.contains('universal') && n.endsWith('.apk')) ??
          pick((n) => n.endsWith('.apk'));
    case SonaUpdatePlatform.linuxAppImage:
      return pick((n) => n.endsWith('.appimage')) ?? pick((n) => n.endsWith('.deb'));
    case SonaUpdatePlatform.linuxDeb:
      return pick((n) => n.endsWith('.deb')) ?? pick((n) => n.endsWith('.appimage'));
    case SonaUpdatePlatform.windowsExe:
      return pick((n) => n.contains('setup') && n.endsWith('.exe')) ??
          pick((n) => n.endsWith('.exe')) ??
          pick((n) => n.contains('portable') && n.endsWith('.zip'));
    case SonaUpdatePlatform.ios:
      return pick((n) => n.endsWith('.ipa'));
    case SonaUpdatePlatform.unknown:
      return null;
  }
}

class AppUpdater {
  AppUpdater({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 15),
              followRedirects: true,
              maxRedirects: 5,
            ));

  final Dio _dio;
  static const MethodChannel _channel = MethodChannel('dev.sona.player/updater');

  Future<SonaUpdatePlatform> detectPlatform() async {
    if (kIsWeb) return SonaUpdatePlatform.unknown;
    if (Platform.isAndroid) {
      try {
        final abi = await _channel.invokeMethod<String>('getPrimaryAbi') ?? '';
        if (abi.toLowerCase().contains('arm64')) {
          return SonaUpdatePlatform.androidArm64;
        }
      } catch (_) {}
      return SonaUpdatePlatform.androidUniversal;
    }
    if (Platform.isLinux) {
      final appImage = Platform.environment['APPIMAGE'];
      if (appImage != null && appImage.isNotEmpty) {
        return SonaUpdatePlatform.linuxAppImage;
      }
      return SonaUpdatePlatform.linuxDeb;
    }
    if (Platform.isWindows) return SonaUpdatePlatform.windowsExe;
    if (Platform.isIOS) return SonaUpdatePlatform.ios;
    return SonaUpdatePlatform.unknown;
  }

  Future<AppUpdateCheckResult> checkForUpdate({
    String currentVersion = kSonaAppVersion,
    SonaUpdatePlatform? platform,
  }) async {
    final targetPlatform = platform ?? await detectPlatform();
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        kSonaLatestReleaseApiUrl,
        options: Options(
          headers: {
            'Accept': 'application/vnd.github+json',
            'User-Agent': 'Sona/$currentVersion',
            'X-GitHub-Api-Version': '2022-11-28',
          },
          validateStatus: (s) => s != null && s < 600,
          followRedirects: true,
          receiveTimeout: const Duration(seconds: 10),
        ),
      );

      final code = resp.statusCode ?? 0;
      if (code == 403 || code == 429) {
        return const AppUpdateCheckResult(
          hasUpdate: false,
          errorMessage: 'Превышен лимит запросов GitHub API (403/429). Попробуйте позже или откройте релиз в браузере.',
        );
      }
      if (code == 404) {
        return const AppUpdateCheckResult(
          hasUpdate: false,
          errorMessage: 'Релизы не найдены на GitHub (HTTP 404).',
        );
      }
      if (code < 200 || code >= 300 || resp.data == null) {
        return AppUpdateCheckResult(
          hasUpdate: false,
          errorMessage: 'Ошибка ответа GitHub API (HTTP $code).',
        );
      }

      final data = resp.data!;
      final tagName = (data['tag_name'] as String?)?.trim() ?? '';
      if (tagName.isEmpty) {
        return const AppUpdateCheckResult(
          hasUpdate: false,
          errorMessage: 'GitHub API вернул релиз без тега версии.',
        );
      }
      final latestVersion = tagName.replaceFirst(RegExp(r'^[vV]'), '');
      final releaseUrl = (data['html_url'] as String?)?.trim() ?? kSonaLatestReleaseUrl;
      final notes = (data['body'] as String?)?.trim() ?? '';
      final rawAssets = (data['assets'] as List?)
              ?.whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList(growable: false) ??
          const <Map<String, dynamic>>[];
      final picked = selectReleaseAsset(rawAssets, targetPlatform);
      String? checksumsUrl;
      for (final a in rawAssets) {
        final name = (a['name'] as String?)?.trim() ?? '';
        if (name == 'SHA256SUMS.txt') {
          checksumsUrl = (a['browser_download_url'] as String?)?.trim();
          break;
        }
      }

      final info = AppUpdateInfo(
        currentVersion: currentVersion,
        latestVersion: latestVersion,
        tagName: tagName,
        releaseNotes: notes,
        releaseUrl: releaseUrl,
        assetName: picked?.name,
        assetUrl: picked?.url,
        assetSizeBytes: picked?.size ?? 0,
        checksumsUrl: checksumsUrl,
      );

      final hasUpdate = compareSemver(latestVersion, currentVersion) > 0;
      return AppUpdateCheckResult(hasUpdate: hasUpdate, info: info);
    } on DioException catch (e) {
      final msg = switch (e.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout =>
          'Таймаут соединения с GitHub. Проверьте интернет или VPN.',
        DioExceptionType.connectionError =>
          'Нет подключения к GitHub API. Проверьте сеть.',
        DioExceptionType.badCertificate =>
          'Ошибка TLS-сертификата при обращении к GitHub.',
        _ => 'Ошибка проверки обновлений: ${e.message ?? e.type.name}',
      };
      return AppUpdateCheckResult(hasUpdate: false, errorMessage: msg);
    } catch (e) {
      return AppUpdateCheckResult(
        hasUpdate: false,
        errorMessage: 'Ошибка проверки обновлений: $e',
      );
    }
  }

  /// Parses a standard `sha256sum` output file into `{ basename: lowercaseHex }`.
  static Map<String, String> parseSha256Sums(String content) {
    final map = <String, String>{};
    for (final rawLine in content.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final match = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(line);
      if (match != null) {
        final digest = match.group(1)!.toLowerCase();
        final file = p.basename(match.group(2)!.trim());
        map[file] = digest;
      }
    }
    return map;
  }

  /// Sanitizes a release asset name against path traversal (`../`, slashes).
  static String sanitizeAssetName(String rawName) {
    final base = p.basename(rawName.replaceAll('\\', '/')).trim();
    if (base.isEmpty || base == '.' || base == '..') return 'sona_update';
    return base;
  }

  /// Verifies [file]'s SHA-256 digest against [sumsContent] for [assetName].
  static Future<bool> verifyFileSha256(File file, String assetName, String sumsContent) async {
    final sums = parseSha256Sums(sumsContent);
    final expected = sums[sanitizeAssetName(assetName)];
    if (expected == null) return false;
    final actual = (await sha256.bind(file.openRead()).first).toString().toLowerCase();
    return actual == expected;
  }

  Future<void> _verifyDownloadedAsset(File file, String safeName, AppUpdateInfo info) async {
    final sumsUrl = info.checksumsUrl;
    if (sumsUrl == null || sumsUrl.isEmpty) {
      if (await file.exists()) await file.delete();
      throw Exception('В релизе отсутствует SHA256SUMS.txt — автоматическая установка заблокирована из соображений безопасности.');
    }
    final resp = await _dio.get<String>(
      sumsUrl,
      options: Options(
        headers: {'User-Agent': 'Sona/${info.currentVersion}'},
        responseType: ResponseType.plain,
        receiveTimeout: const Duration(seconds: 20),
      ),
    );
    final sumsBody = resp.data ?? '';
    final ok = await verifyFileSha256(file, safeName, sumsBody);
    if (!ok) {
      if (await file.exists()) await file.delete();
      throw Exception('Контрольная сумма SHA-256 не совпала для $safeName. Файл удалён.');
    }
  }

  Future<bool> openUrlInBrowser(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      return false;
    }
    try {
      if (Platform.isAndroid || Platform.isIOS) {
        final ok = await _channel.invokeMethod<bool>('openUrl', {'url': uri.toString()});
        return ok ?? false;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', [uri.toString()], mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isWindows) {
        await Process.start(
          'rundll32',
          ['url.dll,FileProtocolHandler', uri.toString()],
          mode: ProcessStartMode.detached,
        );
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start('open', [uri.toString()], mode: ProcessStartMode.detached);
        return true;
      }
    } catch (e) {
      debugPrint('AppUpdater openUrlInBrowser failed: $e');
    }
    return false;
  }

  /// Downloads, verifies SHA-256, and launches installation of the release asset.
  Future<String?> downloadAndInstall(
    AppUpdateInfo info, {
    void Function(double progress, int received, int total)? onProgress,
    Future<void> Function()? onBeforeExit,
  }) async {
    if (Platform.isIOS) {
      await openUrlInBrowser(info.releaseUrl);
      return 'Откройте страницу релиза в Safari / AltStore или SideStore для установки .ipa.';
    }
    if (!info.hasDownloadableAsset) {
      throw Exception('Подходящий файл для текущей ОС не найден в релизе ${info.tagName}.');
    }

    final assetUrl = info.assetUrl!;
    final assetName = sanitizeAssetName(info.assetName ?? 'sona_update');
    final downloadHeaders = {'User-Agent': 'Sona/${info.currentVersion}'};
    final privateTempDir = await Directory.systemTemp.createTemp('sona_update_');
    final outPath = p.join(
      privateTempDir.path,
      Platform.isAndroid ? 'sona_update.apk' : assetName,
    );
    final file = File(outPath);

    await _dio.download(
      assetUrl,
      outPath,
      options: Options(
        headers: downloadHeaders,
        followRedirects: true,
        receiveTimeout: const Duration(minutes: 5),
      ),
      onReceiveProgress: (received, total) {
        final effTotal = total > 0 ? total : info.assetSizeBytes;
        final ratio = effTotal > 0 ? (received / effTotal).clamp(0.0, 1.0) : 0.0;
        onProgress?.call(ratio, received, effTotal);
      },
    );
    if (!await file.exists() || await file.length() == 0) {
      throw Exception('Скачанный файл пуст или повреждён.');
    }

    await _verifyDownloadedAsset(file, assetName, info);

    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod<void>('installApk', {'filePath': outPath});
      } on PlatformException catch (e) {
        throw Exception(e.message ?? 'Не удалось запустить установщик APK (${e.code}).');
      }
      return 'Установщик Android запущен.';
    }

    if (Platform.isLinux) {
      if (assetName.toLowerCase().endsWith('.appimage')) {
        await Process.run('chmod', ['+x', outPath]);
        return 'Новый AppImage сохранён в $outPath. Замените текущий файл и перезапустите Sona.';
      }
      try {
        await Process.start('pkexec', ['apt', 'install', '-y', outPath], mode: ProcessStartMode.detached);
        return 'Запущена установка пакета $assetName (подтвердите пароль в окне системы).';
      } catch (_) {
        await Process.start('xdg-open', [outPath], mode: ProcessStartMode.detached);
        return 'Файл сохранён в $outPath и открыт в системном установщике.';
      }
    }

    if (Platform.isWindows) {
      if (assetName.toLowerCase().endsWith('.exe')) {
        if (onBeforeExit != null) {
          try {
            await onBeforeExit();
          } catch (_) {}
        }
        await Process.start(outPath, const [], mode: ProcessStartMode.detached);
        exit(0);
      }
      await Process.start('explorer.exe', ['/select,', outPath], mode: ProcessStartMode.detached);
      return 'Архив сохранён в $outPath.';
    }

    await openUrlInBrowser(info.releaseUrl);
    return 'Открыта страница релиза в браузере.';
  }
}
