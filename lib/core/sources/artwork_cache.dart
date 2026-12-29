import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Lightweight disk cache for remote track artwork.
/// Keeps original remote URLs intact in SQLite for cross-device sync while
/// allowing offline rendering through synchronous local file lookup.
class ArtworkCache {
  ArtworkCache._();

  static String? _dirPath;
  static Map<String, String>? Function(String url)? _authHeaderProvider;

  static void setAuthHeaderProvider(Map<String, String>? Function(String url)? provider) {
    _authHeaderProvider = provider;
  }

  static Map<String, String>? headersForUrl(String? url) {
    if (url == null || url.isEmpty || !_isRemoteUrl(url)) return null;
    final provider = _authHeaderProvider;
    if (provider == null) return null;
    return provider(url);
  }

  static Future<String> init() async {
    if (_dirPath != null) return _dirPath!;
    final base = await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'offline_cache', 'artwork'));
    await dir.create(recursive: true);
    _dirPath = dir.path;
    return dir.path;
  }

  /// Overrides cache directory (useful for tests).
  static void setCacheDirForTest(String? path) {
    _dirPath = path;
  }

  static bool _isRemoteUrl(String? url) {
    if (url == null || url.isEmpty) return false;
    return url.startsWith('http://') || url.startsWith('https://');
  }

  static String _hashUrl(String url) {
    // Dual 32-bit FNV-1a hash producing a deterministic 16-char hex filename.
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193;
    for (final unit in url.codeUnits) {
      h1 ^= unit;
      h1 = (h1 * 0x01000193) & 0xFFFFFFFF;
      h2 ^= (unit + 31);
      h2 = (h2 * 0x85ebca6b) & 0xFFFFFFFF;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}${h2.toRadixString(16).padLeft(8, '0')}';
  }

  static String _extFromUrl(String url) {
    final uri = Uri.tryParse(url);
    final path = (uri?.path ?? '').toLowerCase();
    if (path.endsWith('.png')) return '.png';
    if (path.endsWith('.webp')) return '.webp';
    return '.jpg';
  }

  static File? lookupSync(String? url) {
    final dir = _dirPath;
    if (dir == null || !_isRemoteUrl(url)) return null;
    final hash = _hashUrl(url!);
    for (final ext in const ['.jpg', '.png', '.webp']) {
      final f = File(p.join(dir, '$hash$ext'));
      if (f.existsSync()) return f;
    }
    return null;
  }

  static final Set<String> _inFlight = {};

  static Future<String?> cacheArtwork(String? url, {Dio? dio}) async {
    if (!_isRemoteUrl(url)) return null;
    if (!_inFlight.add(url!)) return lookupSync(url)?.path;
    try {
      final existing = lookupSync(url);
      if (existing != null) return existing.path;
      final dir = await init();
      final hash = _hashUrl(url);
      final ext = _extFromUrl(url);
      final targetPath = p.join(dir, '$hash$ext');
      final tmpPath = '$targetPath.part';
      final client = dio ??
          Dio(BaseOptions(
            connectTimeout: const Duration(seconds: 6),
            receiveTimeout: const Duration(seconds: 6),
          ));
      final headers = headersForUrl(url);
      await client.download(
        url,
        tmpPath,
        options: headers != null && headers.isNotEmpty ? Options(headers: headers) : null,
      );
      final tmp = File(tmpPath);
      if (await tmp.exists() && await tmp.length() > 0) {
        await tmp.rename(targetPath);
        return targetPath;
      }
      if (await tmp.exists()) await tmp.delete();
    } catch (_) {
    } finally {
      _inFlight.remove(url);
    }
    return null;
  }

  static Future<void> clear() async {
    final dirPath = _dirPath;
    if (dirPath == null) return;
    final dir = Directory(dirPath);
    if (!await dir.exists()) return;
    await for (final entity in dir.list()) {
      if (entity is File) {
        try {
          await entity.delete();
        } catch (_) {}
      }
    }
  }
}
