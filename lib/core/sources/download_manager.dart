import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/music_source.dart';

class DownloadManager {
  DownloadManager({
    required this.db,
    required this.musicSource,
    Dio? dio,
  }) : _dio = dio ?? Dio();

  final SonaDatabase db;
  final MusicSource musicSource;
  final Dio _dio;

  final ValueNotifier<Map<String, DownloadTaskState>> tasks = ValueNotifier(const {});
  String? _cacheDirPath;

  Future<String> getCacheDirectory() async {
    if (_cacheDirPath != null) return _cacheDirPath!;
    final base = await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'offline_cache'));
    await dir.create(recursive: true);
    _cacheDirPath = dir.path;
    return dir.path;
  }

  Future<void> downloadTrack(
    SonaTrack track, {
    StreamingQuality quality = StreamingQuality.kbps320,
    int maxCacheBytes = 4 * 1024 * 1024 * 1024,
  }) async {
    if (track.sourceType == TrackSourceType.local || track.isOfflineAvailable) return;
    final current = tasks.value[track.id];
    if (current != null && (current.status == 'downloading' || current.status == 'queued')) {
      return;
    }

    _updateTask(DownloadTaskState(
      trackId: track.id,
      title: track.title,
      artist: track.artist,
      status: 'downloading',
      progress: 0.0,
    ));

    try {
      await db.upsertTrack(track);
      final resolved = await musicSource.resolveStream(track, quality);
      if (resolved == null || resolved.url.isEmpty) {
        throw Exception('Audio stream URL unavailable');
      }

      // Persist honest resolved codec/bitrate metadata
      final updatedTrack = track.copyWith(
        format: resolved.codec,
        bitrateKbps: resolved.bitrateKbps ?? track.bitrateKbps,
        sampleRate: resolved.sampleRate ?? track.sampleRate,
      );
      await db.upsertTrack(updatedTrack);

      final cacheDir = await getCacheDirectory();
      final ext = switch (resolved.codec.toUpperCase()) {
        'FLAC' => 'flac',
        'OPUS' => 'opus',
        'AAC' => 'm4a',
        'MP3' => 'mp3',
        'OGG' => 'ogg',
        _ => 'webm',
      };
      final safeId = track.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
      final outPath = p.join(cacheDir, '$safeId.$ext');
      final tmpPath = '$outPath.part';

      final startedAt = DateTime.now();
      var lastTick = startedAt;
      var lastBytes = 0;

      await _dio.download(
        resolved.url,
        tmpPath,
        onReceiveProgress: (received, total) {
          final now = DateTime.now();
          if (now.difference(lastTick).inMilliseconds < 250 && received != total) return;
          final elapsedMs = now.difference(lastTick).inMilliseconds.clamp(1, 60000);
          final speed = (((received - lastBytes) * 1000) / elapsedMs).round().clamp(0, 1 << 30);
          lastTick = now;
          lastBytes = received;

          _updateTask(DownloadTaskState(
            trackId: track.id,
            title: track.title,
            artist: track.artist,
            status: 'downloading',
            progress: total > 0 ? (received / total).clamp(0.0, 1.0) : 0.0,
            speedBytesPerSec: speed,
            downloadedBytes: received,
            totalBytes: total > 0 ? total : 0,
          ));
        },
      );

      final tmpFile = File(tmpPath);
      final size = await tmpFile.length();
      await tmpFile.rename(outPath);

      await db.markDownloaded(track.id, outPath, size);
      await _enforceQuota(maxCacheBytes);

      _updateTask(DownloadTaskState(
        trackId: track.id,
        title: track.title,
        artist: track.artist,
        status: 'completed',
        progress: 1.0,
        downloadedBytes: size,
        totalBytes: size,
      ));
    } catch (e) {
      _updateTask(DownloadTaskState(
        trackId: track.id,
        title: track.title,
        artist: track.artist,
        status: 'failed',
        progress: 0.0,
        error: e.toString(),
      ));
    }
  }

  Future<void> clearCache() async {
    final cacheDir = await getCacheDirectory();
    final dir = Directory(cacheDir);
    if (await dir.exists()) {
      await for (final entity in dir.list()) {
        if (entity is File) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    }
    final tracks = await db.getDownloadedTracks();
    for (final t in tracks) {
      if (t.sourceType == TrackSourceType.online) {
        await db.clearCachedTrack(t.id);
      }
    }
    tasks.value = const {};
  }

  Future<void> _enforceQuota(int maxBytes) async {
    final total = await db.getCachedBytesTotal();
    if (total <= maxBytes) return;
    final downloaded = await db.getDownloadedTracks();
    var remaining = total;
    for (final t in downloaded.reversed) {
      if (remaining <= maxBytes) break;
      if (t.sourceType != TrackSourceType.online || t.cachedPath == null) continue;
      final file = File(t.cachedPath!);
      if (await file.exists()) {
        final len = await file.length();
        await file.delete();
        remaining -= len;
      }
      await db.clearCachedTrack(t.id);
    }
  }

  void _updateTask(DownloadTaskState task) {
    final next = Map<String, DownloadTaskState>.from(tasks.value);
    next[task.trackId] = task;
    tasks.value = next;
  }

  void dispose() {
    tasks.dispose();
  }
}
