import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/utils/local_track_id.dart';

class AndroidMediaFolder {
  const AndroidMediaFolder({
    required this.path,
    required this.name,
    required this.trackCount,
    this.isExternal = false,
  });

  final String path;
  final String name;
  final int trackCount;
  final bool isExternal;
}

/// Pure helper that converts raw MediaStore folder maps into sorted [AndroidMediaFolder] objects.
List<AndroidMediaFolder> parseMediaStoreFolders(List<Map<String, dynamic>> raw) {
  final result = <AndroidMediaFolder>[];
  for (final item in raw) {
    final path = (item['path'] as String?)?.trim() ?? '';
    if (path.isEmpty) continue;
    final count = (item['trackCount'] as num?)?.toInt() ?? 0;
    if (count <= 0) continue;
    final rawName = (item['name'] as String?)?.trim() ?? '';
    final name = rawName.isNotEmpty ? rawName : p.basename(path);
    final isExternal =
        item['isExternal'] == true || !path.startsWith('/storage/emulated/0');
    result.add(AndroidMediaFolder(
      path: path,
      name: name.isNotEmpty ? name : path,
      trackCount: count,
      isExternal: isExternal,
    ));
  }
  result.sort((a, b) {
    final byCount = b.trackCount.compareTo(a.trackCount);
    if (byCount != 0) return byCount;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return result;
}

/// Pure helper that converts raw MediaStore track maps into [SonaTrack] instances
/// with deterministic cross-platform IDs via [localTrackIdForPath].
List<SonaTrack> parseMediaStoreTracks(List<Map<String, dynamic>> raw) {
  final tracks = <SonaTrack>[];
  for (final item in raw) {
    final filePath = (item['path'] as String?)?.trim() ?? '';
    if (filePath.isEmpty) continue;
    final rawTitle = (item['title'] as String?)?.trim() ?? '';
    final rawArtist = (item['artist'] as String?)?.trim() ?? '';
    final rawAlbum = (item['album'] as String?)?.trim() ?? '';
    final rawFormat = (item['format'] as String?)?.trim().toUpperCase() ?? '';
    final durationMs = (item['durationMs'] as num?)?.toInt() ?? 0;
    final sizeBytes = (item['sizeBytes'] as num?)?.toInt() ?? 0;
    final artworkPath = (item['artworkPath'] as String?)?.trim();

    final title = rawTitle.isNotEmpty ? rawTitle : p.basenameWithoutExtension(filePath);
    final artist = (rawArtist.isNotEmpty && rawArtist != '<unknown>')
        ? rawArtist
        : 'Unknown Artist';
    final album = rawAlbum.isNotEmpty ? rawAlbum : 'Album';
    final extFmt = p.extension(filePath).replaceFirst('.', '').toUpperCase();
    final format = rawFormat.isNotEmpty
        ? rawFormat
        : (extFmt.isNotEmpty ? extFmt : 'AUDIO');
    final artUrl = (artworkPath != null && artworkPath.isNotEmpty)
        ? (artworkPath.startsWith('file://') ? artworkPath : 'file://$artworkPath')
        : null;

    tracks.add(SonaTrack(
      id: localTrackIdForPath(filePath),
      sourceType: TrackSourceType.local,
      title: title,
      artist: artist,
      album: album,
      durationMs: durationMs > 0 ? durationMs : 0,
      format: format,
      artworkUrl: artUrl,
      localPath: filePath,
      isDownloaded: true,
      fileSizeBytes: sizeBytes > 0 ? sizeBytes : 0,
      addedAt: DateTime.now(),
    ));
  }
  return tracks;
}

/// Native Android MediaStore bridge for Scoped-Storage-friendly folder discovery and scanning.
class AndroidMediaStore {
  static const MethodChannel _channel = MethodChannel('dev.sona.player/media_store');

  static Future<List<AndroidMediaFolder>> listAudioFolders() async {
    if (!Platform.isAndroid) return const [];
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>('listAudioFolders');
      if (raw == null || raw.isEmpty) return const [];
      final maps = raw
          .whereType<Map<dynamic, dynamic>>()
          .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
          .toList(growable: false);
      return parseMediaStoreFolders(maps);
    } on MissingPluginException {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  static Future<List<SonaTrack>> scanAudioFolder(
    String folderPath, {
    String? coverCacheDir,
  }) async {
    if (!Platform.isAndroid || folderPath.trim().isEmpty) return const [];
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>('scanAudioFolder', {
        'folderPath': folderPath,
        if (coverCacheDir != null && coverCacheDir.isNotEmpty) 'coverCacheDir': coverCacheDir,
      });
      if (raw == null || raw.isEmpty) return const [];
      final maps = raw
          .whereType<Map<dynamic, dynamic>>()
          .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
          .toList(growable: false);
      return parseMediaStoreTracks(maps);
    } on MissingPluginException {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  static Future<({String? contentUri, String? path})?> saveOfflineTrack({
    required String tempPath,
    required String filename,
    required String mimeType,
    required String title,
    required String artist,
    required String album,
  }) async {
    if (!Platform.isAndroid) return null;
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>('saveOfflineTrack', {
        'tempPath': tempPath,
        'filename': filename,
        'mimeType': mimeType,
        'title': title,
        'artist': artist,
        'album': album,
      });
      if (raw == null) return null;
      return (
        contentUri: raw['contentUri']?.toString(),
        path: raw['path']?.toString(),
      );
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

  static Future<List<AndroidOfflineTrackItem>> listOfflineTracks() async {
    if (!Platform.isAndroid) return const [];
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>('listOfflineTracks');
      if (raw == null || raw.isEmpty) return const [];
      return raw
          .whereType<Map<dynamic, dynamic>>()
          .map((m) => AndroidOfflineTrackItem(
                contentUri: m['contentUri']?.toString(),
                filename: (m['filename'] ?? '').toString(),
                title: (m['title'] ?? '').toString(),
                artist: (m['artist'] ?? '').toString(),
                album: (m['album'] ?? '').toString(),
                durationMs: (m['durationMs'] as num?)?.toInt() ?? 0,
                sizeBytes: (m['sizeBytes'] as num?)?.toInt() ?? 0,
                path: m['path']?.toString(),
              ))
          .where((item) => item.filename.isNotEmpty)
          .toList(growable: false);
    } on MissingPluginException {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  static Future<bool> deleteOfflineTrack({
    required String filename,
    String? contentUri,
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('deleteOfflineTrack', {
        'filename': filename,
        if (contentUri != null) 'contentUri': contentUri,
      });
      return ok == true;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> readOfflineIndex() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('readOfflineIndex');
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

  static Future<bool> writeOfflineIndex(String json) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('writeOfflineIndex', {'json': json});
      return ok == true;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }
}

class AndroidOfflineTrackItem {
  const AndroidOfflineTrackItem({
    required this.filename,
    required this.title,
    required this.artist,
    required this.album,
    required this.durationMs,
    required this.sizeBytes,
    this.contentUri,
    this.path,
  });

  final String filename;
  final String title;
  final String artist;
  final String album;
  final int durationMs;
  final int sizeBytes;
  final String? contentUri;
  final String? path;
}
