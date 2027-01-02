import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/platform/android_media_store.dart';

const String kOfflineIndexFilename = 'sona_offline_index.json';
const Set<String> kOfflineAudioExtensions = {
  '.flac',
  '.mp3',
  '.opus',
  '.ogg',
  '.m4a',
  '.aac',
  '.wav',
  '.webm',
  '.ts',
  '.mp4',
};

/// Metadata record persisted inside `<Music>/Sona/sona_offline_index.json` so
/// offline downloads survive uninstall/reinstall and reappear automatically.
class OfflineIndexEntry {
  const OfflineIndexEntry({
    required this.trackId,
    required this.title,
    required this.artist,
    required this.album,
    required this.durationMs,
    required this.sourceType,
    required this.filename,
    required this.fileSizeBytes,
    required this.downloadedAt,
    this.artworkUrl,
    this.format = 'OPUS',
    this.contentUri,
  });

  final String trackId;
  final String title;
  final String artist;
  final String album;
  final int durationMs;
  final String sourceType;
  final String? artworkUrl;
  final String filename;
  final int fileSizeBytes;
  final String downloadedAt;
  final String format;
  final String? contentUri;

  Map<String, dynamic> toJson() => {
        'trackId': trackId,
        'title': title,
        'artist': artist,
        'album': album,
        'durationMs': durationMs,
        'sourceType': sourceType,
        if (artworkUrl != null && artworkUrl!.isNotEmpty) 'artworkUrl': artworkUrl,
        'filename': filename,
        'fileSizeBytes': fileSizeBytes,
        'downloadedAt': downloadedAt,
        'format': format,
        if (contentUri != null && contentUri!.isNotEmpty) 'contentUri': contentUri,
      };

  static OfflineIndexEntry? fromJson(Map<String, dynamic> map) {
    final trackId = (map['trackId'] ?? '').toString().trim();
    final filename = (map['filename'] ?? '').toString().trim();
    if (trackId.isEmpty || filename.isEmpty) return null;
    return OfflineIndexEntry(
      trackId: trackId,
      title: (map['title'] ?? 'Track').toString(),
      artist: (map['artist'] ?? 'Unknown Artist').toString(),
      album: (map['album'] ?? '').toString(),
      durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
      sourceType: (map['sourceType'] ?? 'online').toString(),
      artworkUrl: map['artworkUrl']?.toString(),
      filename: filename,
      fileSizeBytes: (map['fileSizeBytes'] as num?)?.toInt() ?? 0,
      downloadedAt: (map['downloadedAt'] ?? DateTime.now().toUtc().toIso8601String()).toString(),
      format: (map['format'] ?? 'OPUS').toString(),
      contentUri: map['contentUri']?.toString(),
    );
  }
}

/// Manages Sona's persistent user-visible `Sona` offline music folder across
/// Android (`Music/Sona`), Linux (`<XDG_MUSIC_DIR>/Sona`), Windows
/// (`%USERPROFILE%\Music\Sona`), and iOS (`<AppDocuments>/Sona`).
class SonaOfflineStorage {
  SonaOfflineStorage({String? overrideRootDir}) : _overrideRootDir = overrideRootDir;

  String? _overrideRootDir;
  String? _resolvedRootDir;

  static final RegExp _safeIdPattern = RegExp(r'\[([^\[\]]+)\]\.[^./\\]+$');
  static final RegExp _forbiddenChars = RegExp(r'[/\\:*?"<>|\x00-\x1F]');
  static final RegExp _multiSpace = RegExp(r'\s+');

  void setRootDirForTest(String? path) {
    _overrideRootDir = path;
    _resolvedRootDir = path;
  }

  /// Sanitizes a track ID for inclusion in filenames while keeping it recoverable.
  static String sanitizeId(String trackId) {
    final cleaned = trackId.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_').trim();
    return cleaned.isEmpty ? 'track' : cleaned;
  }

  /// Builds a human-readable, filesystem-safe filename:
  /// `<SafeArtist> - <SafeTitle> [<safeId>].<ext>`.
  static String buildSafeFilename(SonaTrack track, String ext) {
    final cleanExt = ext.replaceAll(RegExp(r'^\.+'), '').toLowerCase();
    final safeArtist = _sanitizeSegment(track.artist, fallback: 'Unknown', maxLen: 48);
    final safeTitle = _sanitizeSegment(track.title, fallback: 'Track', maxLen: 64);
    final safeId = sanitizeId(track.id);
    final suffix = ' [$safeId].$cleanExt';
    final prefix = '$safeArtist - $safeTitle';
    final maxPrefix = 180 - suffix.length;
    final trimmedPrefix = prefix.length > maxPrefix && maxPrefix > 8
        ? prefix.substring(0, maxPrefix).trim()
        : prefix;
    return '$trimmedPrefix$suffix';
  }

  static String _sanitizeSegment(String input, {required String fallback, required int maxLen}) {
    var out = input.replaceAll(_forbiddenChars, ' ').replaceAll(_multiSpace, ' ').trim();
    while (out.endsWith('.')) {
      out = out.substring(0, out.length - 1).trim();
    }
    if (out.isEmpty) return fallback;
    if (out.length > maxLen) {
      out = out.substring(0, maxLen).trim();
    }
    return out.isEmpty ? fallback : out;
  }

  /// Extracts `<safeId>` from a Sona offline filename if present.
  static String? extractTrackIdFromFilename(String filename) {
    final m = _safeIdPattern.firstMatch(p.basename(filename));
    return m?.group(1);
  }

  /// Resolves the persistent `Sona` offline directory for the current platform.
  Future<String> getOfflineDirectory() async {
    if (_overrideRootDir != null) {
      final d = Directory(_overrideRootDir!);
      await d.create(recursive: true);
      return d.path;
    }
    if (_resolvedRootDir != null) {
      final d = Directory(_resolvedRootDir!);
      if (!await d.exists()) {
        await d.create(recursive: true);
      }
      return d.path;
    }

    String dirPath;
    if (Platform.isLinux) {
      dirPath = p.join(await _resolveLinuxMusicDir(), 'Sona');
    } else if (Platform.isWindows) {
      final userProfile = Platform.environment['USERPROFILE'];
      if (userProfile != null && userProfile.isNotEmpty) {
        dirPath = p.join(userProfile, 'Music', 'Sona');
      } else {
        final docs = await getApplicationDocumentsDirectory();
        dirPath = p.join(docs.path, 'Sona');
      }
    } else if (Platform.isIOS) {
      // Exposed in Files app thanks to UIFileSharingEnabled in Info.plist.
      final docs = await getApplicationDocumentsDirectory();
      dirPath = p.join(docs.path, 'Sona');
    } else if (Platform.isAndroid) {
      // Direct path for staging / API <= 28 fallback; API 29+ persists via MediaStore.
      final extDir = Directory('/storage/emulated/0/Music/Sona');
      try {
        await extDir.create(recursive: true);
        dirPath = extDir.path;
      } catch (_) {
        final base = await getApplicationSupportDirectory();
        dirPath = p.join(base.path, 'Sona');
      }
    } else {
      final base = await getApplicationDocumentsDirectory();
      dirPath = p.join(base.path, 'Sona');
    }

    final dir = Directory(dirPath);
    try {
      await dir.create(recursive: true);
    } catch (_) {
      final fallback = await getApplicationSupportDirectory();
      dirPath = p.join(fallback.path, 'Sona');
      await Directory(dirPath).create(recursive: true);
    }
    _resolvedRootDir = dirPath;
    return dirPath;
  }

  static Future<String> _resolveLinuxMusicDir() async {
    final home = Platform.environment['HOME'] ?? '.';
    try {
      final res = await Process.run('xdg-user-dir', ['MUSIC']);
      if (res.exitCode == 0) {
        final out = res.stdout.toString().trim();
        if (out.isNotEmpty && out != home) return out;
      }
    } catch (_) {}
    try {
      final cfg = File(p.join(home, '.config', 'user-dirs.dirs'));
      if (await cfg.exists()) {
        final lines = await cfg.readAsLines();
        for (final line in lines) {
          final trimmed = line.trim();
          if (trimmed.startsWith('XDG_MUSIC_DIR=')) {
            var val = trimmed.substring('XDG_MUSIC_DIR='.length).trim();
            if (val.startsWith('"') && val.endsWith('"') && val.length >= 2) {
              val = val.substring(1, val.length - 1);
            }
            val = val.replaceAll(r'$HOME', home);
            if (val.isNotEmpty) return val;
          }
        }
      }
    } catch (_) {}
    return p.join(home, 'Music');
  }

  Future<Map<String, OfflineIndexEntry>> readIndex() async {
    String? raw;
    if (_overrideRootDir == null && Platform.isAndroid) {
      raw = await AndroidMediaStore.readOfflineIndex();
    }
    if (raw == null || raw.trim().isEmpty) {
      final dir = await getOfflineDirectory();
      final idxFile = File(p.join(dir, kOfflineIndexFilename));
      if (await idxFile.exists()) {
        try {
          raw = await idxFile.readAsString();
        } catch (_) {}
      }
    }
    if (raw == null || raw.trim().isEmpty) return <String, OfflineIndexEntry>{};
    try {
      final decoded = jsonDecode(raw);
      final map = <String, OfflineIndexEntry>{};
      if (decoded is Map<String, dynamic>) {
        final entries = decoded['entries'];
        if (entries is Map<String, dynamic>) {
          for (final entry in entries.entries) {
            if (entry.value is Map) {
              final parsed = OfflineIndexEntry.fromJson(
                Map<String, dynamic>.from(entry.value as Map),
              );
              if (parsed != null) map[parsed.trackId] = parsed;
            }
          }
        } else {
          for (final entry in decoded.entries) {
            if (entry.value is Map) {
              final parsed = OfflineIndexEntry.fromJson(
                Map<String, dynamic>.from(entry.value as Map),
              );
              if (parsed != null) map[parsed.trackId] = parsed;
            }
          }
        }
      } else if (decoded is List) {
        for (final item in decoded) {
          if (item is Map) {
            final parsed = OfflineIndexEntry.fromJson(Map<String, dynamic>.from(item));
            if (parsed != null) map[parsed.trackId] = parsed;
          }
        }
      }
      return map;
    } catch (_) {
      return <String, OfflineIndexEntry>{};
    }
  }

  Future<void> writeIndex(Map<String, OfflineIndexEntry> entries) async {
    final payload = jsonEncode({
      'version': 1,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'entries': entries.map((k, v) => MapEntry(k, v.toJson())),
    });
    if (_overrideRootDir == null && Platform.isAndroid) {
      final ok = await AndroidMediaStore.writeOfflineIndex(payload);
      if (ok) return;
    }
    final dir = await getOfflineDirectory();
    final tmp = File(p.join(dir, '$kOfflineIndexFilename.part'));
    final target = File(p.join(dir, kOfflineIndexFilename));
    try {
      await tmp.writeAsString(payload, flush: true);
      await tmp.rename(target.path);
    } catch (_) {
      try {
        await target.writeAsString(payload, flush: true);
      } catch (_) {}
    }
  }

  /// Persists a completed download (currently at [tempPath]) into the Sona
  /// offline folder and updates `sona_offline_index.json`.
  Future<OfflineIndexEntry> saveCompletedDownload({
    required SonaTrack track,
    required String tempPath,
    required String ext,
    required int fileSizeBytes,
  }) async {
    final filename = buildSafeFilename(track, ext);
    final mime = _mimeFromExt(ext);
    String? savedContentUri;
    String finalPath;

    if (_overrideRootDir == null && Platform.isAndroid) {
      final res = await AndroidMediaStore.saveOfflineTrack(
        tempPath: tempPath,
        filename: filename,
        mimeType: mime,
        title: track.title,
        artist: track.artist,
        album: track.album,
      );
      if (res != null && (res.path?.isNotEmpty == true || res.contentUri?.isNotEmpty == true)) {
        savedContentUri = res.contentUri;
        finalPath = (res.path != null && res.path!.isNotEmpty) ? res.path! : res.contentUri!;
        try {
          final tmp = File(tempPath);
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
      } else {
        final dir = await getOfflineDirectory();
        finalPath = p.join(dir, filename);
        await _moveFile(File(tempPath), finalPath);
      }
    } else {
      final dir = await getOfflineDirectory();
      finalPath = p.join(dir, filename);
      await _moveFile(File(tempPath), finalPath);
    }

    final entry = OfflineIndexEntry(
      trackId: track.id,
      title: track.title,
      artist: track.artist,
      album: track.album,
      durationMs: track.durationMs,
      sourceType: track.sourceType.name,
      artworkUrl: track.effectiveArtworkUrl,
      filename: filename,
      fileSizeBytes: fileSizeBytes,
      downloadedAt: DateTime.now().toUtc().toIso8601String(),
      format: track.format,
      contentUri: savedContentUri,
    );

    final index = await readIndex();
    index[track.id] = entry;
    await writeIndex(index);
    return OfflineIndexEntry(
      trackId: entry.trackId,
      title: entry.title,
      artist: entry.artist,
      album: entry.album,
      durationMs: entry.durationMs,
      sourceType: entry.sourceType,
      artworkUrl: entry.artworkUrl,
      filename: entry.filename,
      fileSizeBytes: entry.fileSizeBytes,
      downloadedAt: entry.downloadedAt,
      format: entry.format,
      contentUri: finalPath,
    );
  }

  /// Soft-migrates legacy `<AppSupport>/offline_cache` files into the persistent
  /// `Sona` offline folder, updating `cached_path` in SQLite.
  Future<int> migrateLegacyCache(SonaDatabase db, {String? legacyDirOverride}) async {
    String legacyPath;
    if (legacyDirOverride != null) {
      legacyPath = legacyDirOverride;
    } else if (_overrideRootDir != null) {
      return 0;
    } else {
      try {
        final base = await getApplicationSupportDirectory();
        legacyPath = p.join(base.path, 'offline_cache');
      } catch (_) {
        return 0;
      }
    }
    final legacyDir = Directory(legacyPath);
    if (!await legacyDir.exists()) return 0;

    final targetDir = await getOfflineDirectory();
    if (p.normalize(legacyDir.path) == p.normalize(targetDir)) return 0;

    final downloaded = await db.getDownloadedTracks();
    final byPath = <String, SonaTrack>{};
    for (final t in downloaded) {
      if (t.cachedPath != null && t.cachedPath!.isNotEmpty) {
        byPath[p.normalize(t.cachedPath!)] = t;
      }
    }

    var migrated = 0;
    final index = await readIndex();
    await for (final entity in legacyDir.list()) {
      if (entity is! File) continue;
      final ext = p.extension(entity.path).toLowerCase();
      if (!kOfflineAudioExtensions.contains(ext)) continue;
      final size = await entity.length();
      if (size <= 0) continue;

      final matched = byPath[p.normalize(entity.path)];
      final cleanExt = ext.substring(1);
      final destFilename = matched != null
          ? buildSafeFilename(matched, cleanExt)
          : p.basename(entity.path);
      final destPath = p.join(targetDir, destFilename);

      try {
        await _moveFile(entity, destPath);
        if (matched != null) {
          await db.markDownloaded(matched.id, destPath, size);
          index[matched.id] = OfflineIndexEntry(
            trackId: matched.id,
            title: matched.title,
            artist: matched.artist,
            album: matched.album,
            durationMs: matched.durationMs,
            sourceType: matched.sourceType.name,
            artworkUrl: matched.effectiveArtworkUrl,
            filename: destFilename,
            fileSizeBytes: size,
            downloadedAt: DateTime.now().toUtc().toIso8601String(),
            format: matched.format,
          );
        }
        migrated++;
      } catch (_) {}
    }

    if (migrated > 0) {
      await writeIndex(index);
    }
    return migrated;
  }

  /// Scans the persistent `Sona` folder and reconciles it with SQLite so that
  /// previously downloaded tracks reappear in the Offline tab after reinstall.
  Future<int> reconcilePersistentOfflineFolder(SonaDatabase db) async {
    final index = await readIndex();
    final byFilename = <String, OfflineIndexEntry>{
      for (final e in index.values) e.filename: e,
    };

    final existingTracks = {
      for (final t in await db.getAllTracks(limit: 20000)) t.id: t,
    };

    var restored = 0;

    // 1. Android MediaStore scan for Music/Sona
    if (_overrideRootDir == null && Platform.isAndroid) {
      final items = await AndroidMediaStore.listOfflineTracks();
      for (final item in items) {
        final ext = p.extension(item.filename).toLowerCase();
        if (!kOfflineAudioExtensions.contains(ext)) continue;
        final entry = byFilename[item.filename];
        final trackId = entry?.trackId ?? extractTrackIdFromFilename(item.filename);
        if (trackId == null || trackId.isEmpty) continue;
        final resolvedPath =
            (item.path != null && item.path!.isNotEmpty) ? item.path! : item.contentUri;
        if (resolvedPath == null || resolvedPath.isEmpty) continue;

        final existing = existingTracks[trackId];
        if (existing == null) {
          await db.upsertTrack(SonaTrack(
            id: trackId,
            sourceType: entry?.sourceType == 'local' ? TrackSourceType.local : TrackSourceType.online,
            title: entry?.title ?? (item.title.isNotEmpty ? item.title : p.basenameWithoutExtension(item.filename)),
            artist: entry?.artist ?? (item.artist.isNotEmpty ? item.artist : 'Unknown Artist'),
            album: entry?.album ?? item.album,
            durationMs: entry?.durationMs ?? item.durationMs,
            format: entry?.format ?? ext.replaceFirst('.', '').toUpperCase(),
            artworkUrl: entry?.artworkUrl,
            cachedPath: resolvedPath,
            isDownloaded: true,
            fileSizeBytes: item.sizeBytes > 0 ? item.sizeBytes : (entry?.fileSizeBytes ?? 0),
          ));
          restored++;
        } else if (!existing.isDownloaded || existing.cachedPath != resolvedPath) {
          await db.markDownloaded(
            trackId,
            resolvedPath,
            item.sizeBytes > 0 ? item.sizeBytes : existing.fileSizeBytes,
          );
          restored++;
        }
      }
    }

    // 2. Direct filesystem scan (Linux/Windows/iOS/tests/Android API<=28)
    final dir = Directory(await getOfflineDirectory());
    if (await dir.exists()) {
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final filename = p.basename(entity.path);
        if (filename == kOfflineIndexFilename || filename.endsWith('.part')) continue;
        final ext = p.extension(filename).toLowerCase();
        if (!kOfflineAudioExtensions.contains(ext)) continue;
        final size = await entity.length();
        if (size <= 0) continue;

        final entry = byFilename[filename];
        final trackId = entry?.trackId ?? extractTrackIdFromFilename(filename);
        if (trackId == null || trackId.isEmpty) continue;

        final existing = existingTracks[trackId];
        if (existing == null) {
          final fallbackName = p.basenameWithoutExtension(filename);
          await db.upsertTrack(SonaTrack(
            id: trackId,
            sourceType: entry?.sourceType == 'local' ? TrackSourceType.local : TrackSourceType.online,
            title: entry?.title ?? fallbackName,
            artist: entry?.artist ?? 'Unknown Artist',
            album: entry?.album ?? '',
            durationMs: entry?.durationMs ?? 0,
            format: entry?.format ?? ext.replaceFirst('.', '').toUpperCase(),
            artworkUrl: entry?.artworkUrl,
            cachedPath: entity.path,
            isDownloaded: true,
            fileSizeBytes: size,
          ));
          restored++;
        } else if (!existing.isDownloaded || existing.cachedPath != entity.path) {
          await db.markDownloaded(trackId, entity.path, size);
          restored++;
        }
      }
    }

    return restored;
  }

  /// Deletes ONLY Sona-managed offline cache files and clears `sona_offline_index.json`.
  /// Never touches arbitrary user `local_path` folders.
  Future<void> clearManagedOfflineFiles() async {
    final index = await readIndex();
    if (_overrideRootDir == null && Platform.isAndroid) {
      for (final entry in index.values) {
        await AndroidMediaStore.deleteOfflineTrack(
          filename: entry.filename,
          contentUri: entry.contentUri,
        );
      }
    }
    final dir = Directory(await getOfflineDirectory());
    if (await dir.exists()) {
      await for (final entity in dir.list()) {
        if (entity is File) {
          final name = p.basename(entity.path);
          if (name == kOfflineIndexFilename) continue;
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    }
    await writeIndex(const {});
  }

  static Future<void> _moveFile(File src, String destPath) async {
    try {
      await src.rename(destPath);
    } catch (_) {
      await src.copy(destPath);
      try {
        await src.delete();
      } catch (_) {}
    }
  }

  static String _mimeFromExt(String ext) {
    return switch (ext.toLowerCase().replaceFirst('.', '')) {
      'flac' => 'audio/flac',
      'mp3' => 'audio/mpeg',
      'opus' => 'audio/opus',
      'ogg' => 'audio/ogg',
      'm4a' || 'mp4' => 'audio/mp4',
      'aac' => 'audio/aac',
      'wav' => 'audio/wav',
      'ts' => 'video/mp2t',
      _ => 'application/octet-stream',
    };
  }
}
