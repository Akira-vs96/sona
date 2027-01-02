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
  static Dio? _sharedDio;
  static const int kMaxCacheBytes = 150 * 1024 * 1024; // 150 MiB LRU cap
  static Map<String, String>? Function(String url)? _authHeaderProvider;

  static Dio _getDio() {
    return _sharedDio ??= Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 6),
      receiveTimeout: const Duration(seconds: 6),
    ));
  }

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
      if (f.existsSync()) {
        try {
          f.setLastModifiedSync(DateTime.now());
        } catch (_) {}
        return f;
      }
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
      final client = dio ?? _getDio();
      final headers = headersForUrl(url);
      await client.download(
        url,
        tmpPath,
        options: headers != null && headers.isNotEmpty ? Options(headers: headers) : null,
      );
      final tmp = File(tmpPath);
      if (await tmp.exists() && await tmp.length() > 0) {
        await tmp.rename(targetPath);
        await enforceCacheLimit();
        return targetPath;
      }
      if (await tmp.exists()) await tmp.delete();
    } catch (_) {
    } finally {
      _inFlight.remove(url);
    }
    return null;
  }

  /// Evicts least-recently-used artwork files when total size exceeds [maxBytes].
  static Future<int> enforceCacheLimit({int maxBytes = kMaxCacheBytes}) async {
    final dirPath = _dirPath ?? await init();
    final dir = Directory(dirPath);
    if (!await dir.exists()) return 0;
    final entries = <(File file, int size, DateTime mtime)>[];
    var totalBytes = 0;
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      if (entity.path.endsWith('.part')) continue;
      try {
        final stat = await entity.stat();
        entries.add((entity, stat.size, stat.modified));
        totalBytes += stat.size;
      } catch (_) {}
    }
    if (totalBytes <= maxBytes) return 0;
    entries.sort((a, b) => a.$3.compareTo(b.$3)); // oldest first
    var evicted = 0;
    for (final e in entries) {
      if (totalBytes <= maxBytes) break;
      try {
        await e.$1.delete();
        totalBytes -= e.$2;
        evicted++;
      } catch (_) {}
    }
    return evicted;
  }

  static Future<void> clear() async {
    final dirPath = _dirPath ?? await init();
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
