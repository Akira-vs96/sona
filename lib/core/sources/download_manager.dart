import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/artwork_cache.dart';
import 'package:sona/core/sources/music_source.dart';

/// Parsed HLS `.m3u8` playlist (either master variants or ordered media segments).
class HlsPlaylist {
  const HlsPlaylist({
    this.isMaster = false,
    this.bestVariantUrl,
    this.segmentUrls = const [],
  });

  final bool isMaster;
  final String? bestVariantUrl;
  final List<String> segmentUrls;
}

/// Pure top-level parser for HLS `.m3u8` master and media playlists.
HlsPlaylist parseHlsPlaylist(String content, Uri baseUri) {
  final lines = content
      .split(RegExp(r'\r?\n'))
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();

  // Prefer audio-only #EXT-X-MEDIA:TYPE=AUDIO renditions (e.g. YouTube VISIONOS HLS)
  final audioCandidates = <({String uri, int groupRank, bool isDefault})>[];
  final uriRegex = RegExp(r'URI="([^"]+)"');
  final groupRegex = RegExp(r'GROUP-ID="([^"]+)"');
  for (final line in lines) {
    if (!line.startsWith('#EXT-X-MEDIA:') || !line.contains('TYPE=AUDIO')) continue;
    final uri = uriRegex.firstMatch(line)?.group(1);
    if (uri == null || uri.isEmpty) continue;
    final groupId = groupRegex.firstMatch(line)?.group(1) ?? '';
    final numericGroup = int.tryParse(RegExp(r'\d+').firstMatch(groupId)?.group(0) ?? '') ?? 0;
    final isDefault = line.contains('DEFAULT=YES');
    audioCandidates.add((uri: uri, groupRank: numericGroup, isDefault: isDefault));
  }
  if (audioCandidates.isNotEmpty) {
    audioCandidates.sort((a, b) {
      if (a.isDefault != b.isDefault) return a.isDefault ? -1 : 1;
      return b.groupRank.compareTo(a.groupRank);
    });
    return HlsPlaylist(
      isMaster: true,
      bestVariantUrl: baseUri.resolve(audioCandidates.first.uri).toString(),
    );
  }

  final isMaster = lines.any((l) => l.startsWith('#EXT-X-STREAM-INF'));
  if (isMaster) {
    String? bestUrl;
    var bestBw = -1;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (!line.startsWith('#EXT-X-STREAM-INF')) continue;
      final bwMatch = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line);
      final bw = bwMatch != null ? int.tryParse(bwMatch.group(1)!) ?? 0 : 0;
      for (var j = i + 1; j < lines.length; j++) {
        if (!lines[j].startsWith('#')) {
          final resolved = baseUri.resolve(lines[j]).toString();
          if (bw >= bestBw) {
            bestBw = bw;
            bestUrl = resolved;
          }
          i = j;
          break;
        }
      }
    }
    return HlsPlaylist(isMaster: true, bestVariantUrl: bestUrl);
  }

  final segments = <String>[];
  for (final line in lines) {
    if (line.startsWith('#EXT-X-MAP:')) {
      final uriMatch = RegExp(r'URI="([^"]+)"').firstMatch(line);
      if (uriMatch != null) {
        segments.add(baseUri.resolve(uriMatch.group(1)!).toString());
      }
      continue;
    }
    if (line.startsWith('#')) continue;
    segments.add(baseUri.resolve(line).toString());
  }
  return HlsPlaylist(isMaster: false, segmentUrls: segments);
}

class DownloadManager {
  DownloadManager({
    required this.db,
    required this.musicSource,
    Dio? dio,
  }) : _dio = dio ?? Dio();

  final SonaDatabase db;
  final MusicSource musicSource;
  final Dio _dio;
  Future<ResolvedStream?> Function(SonaTrack track)? onResolveCloudStream;
  Future<void> Function(SonaTrack track)? onCloudTrackDownloaded;

  final ValueNotifier<Map<String, DownloadTaskState>> tasks = ValueNotifier(const {});
  String? _cacheDirPath;

  void setCacheDirForTest(String? path) {
    _cacheDirPath = path;
  }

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
    if (track.isOfflineAvailable) return;
    if (track.sourceType == TrackSourceType.local && !track.cloudSynced) return;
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
      final ResolvedStream? resolved;
      if (track.cloudSynced && !track.hasLocalFile && onResolveCloudStream != null) {
        resolved = await onResolveCloudStream!(track);
      } else {
        resolved = await musicSource.resolveStream(track, quality);
      }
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
      final isHls = resolved.isHls || resolved.url.toLowerCase().contains('.m3u8');
      final ext = isHls
          ? 'ts'
          : switch (resolved.codec.toUpperCase()) {
              'FLAC' => 'flac',
              'OPUS' => 'opus',
              'AAC' => 'm4a',
              'M4A' => 'm4a',
              'MP3' => 'mp3',
              'OGG' => 'ogg',
              'WAV' => 'wav',
              _ => 'webm',
            };
      final safeId = track.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
      final outPath = p.join(cacheDir, '$safeId.$ext');
      final tmpPath = '$outPath.part';

      try {
        if (isHls) {
          await _downloadHlsToFile(track, resolved, tmpPath);
        } else {
          await _downloadProgressiveToFile(track, resolved, tmpPath);
        }

        final tmpFile = File(tmpPath);
        final size = await tmpFile.length();
        if (size <= 0) {
          throw Exception('Downloaded audio file is empty');
        }
        if (track.durationMs > 30000) {
          final minPlausibleBytes = ((track.durationMs / 1000.0) * 4000).round();
          if (size < minPlausibleBytes) {
            throw Exception(
              'Downloaded audio file appears truncated ($size bytes for ${track.durationMs}ms)',
            );
          }
        }
        await tmpFile.rename(outPath);

        // Cache artwork locally before marking downloaded so R2 relay cleanup never loses covers.
        try {
          final cachedArtPath =
              await ArtworkCache.cacheArtwork(track.effectiveArtworkUrl, dio: _dio);
          if (cachedArtPath != null && track.cloudSynced) {
            await db.setLocalArtworkUrl(track.id, cachedArtPath);
          }
        } catch (_) {}

        await db.markDownloaded(track.id, outPath, size);
        await _enforceQuota(maxCacheBytes);

        if (track.cloudSynced && onCloudTrackDownloaded != null) {
          unawaited(onCloudTrackDownloaded!(track));
        }

        _updateTask(DownloadTaskState(
          trackId: track.id,
          title: track.title,
          artist: track.artist,
          status: 'completed',
          progress: 1.0,
          downloadedBytes: size,
          totalBytes: size,
        ));
      } catch (_) {
        final tmpFile = File(tmpPath);
        if (await tmpFile.exists()) {
          try {
            await tmpFile.delete();
          } catch (_) {}
        }
        rethrow;
      }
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

  Future<void> _downloadProgressiveToFile(
    SonaTrack track,
    ResolvedStream resolved,
    String tmpPath,
  ) async {
    var lastTick = DateTime.now();
    var lastBytes = 0;

    await _dio.download(
      resolved.url,
      tmpPath,
      options: resolved.headers.isNotEmpty ? Options(headers: resolved.headers) : null,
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
  }

  /// Downloads HLS `.m3u8` segments with bounded concurrency (3) and streams
  /// them in order into `tmpPath` using `IOSink` (constant low RAM, no ffmpeg).
  Future<void> _downloadHlsToFile(
    SonaTrack track,
    ResolvedStream resolved,
    String tmpPath,
  ) async {
    final headers = resolved.headers.isNotEmpty ? resolved.headers : null;
    var playlistUrl = resolved.url;
    var playlistResp = await _dio.get<String>(
      playlistUrl,
      options: Options(responseType: ResponseType.plain, headers: headers),
    );
    var parsed = parseHlsPlaylist(playlistResp.data ?? '', Uri.parse(playlistUrl));

    if (parsed.isMaster && parsed.bestVariantUrl != null) {
      playlistUrl = parsed.bestVariantUrl!;
      playlistResp = await _dio.get<String>(
        playlistUrl,
        options: Options(responseType: ResponseType.plain, headers: headers),
      );
      parsed = parseHlsPlaylist(playlistResp.data ?? '', Uri.parse(playlistUrl));
    }

    final segments = parsed.segmentUrls;
    if (segments.isEmpty) {
      throw Exception('HLS playlist contains no media segments');
    }

    final sink = File(tmpPath).openWrite();
    var totalBytes = 0;
    var completed = 0;
    final startedAt = DateTime.now();
    const chunkSize = 3;

    try {
      for (var i = 0; i < segments.length; i += chunkSize) {
        final batch = segments.sublist(i, (i + chunkSize).clamp(0, segments.length));
        final buffers = await Future.wait(
          batch.map((segUrl) async {
            final resp = await _dio.get<List<int>>(
              segUrl,
              options: Options(responseType: ResponseType.bytes, headers: headers),
            );
            return resp.data ?? const <int>[];
          }),
        );
        for (final buf in buffers) {
          sink.add(buf);
          totalBytes += buf.length;
          completed++;
        }
        final elapsedSec = DateTime.now().difference(startedAt).inMilliseconds / 1000.0;
        final speed = elapsedSec > 0.05 ? (totalBytes / elapsedSec).round() : 0;
        _updateTask(DownloadTaskState(
          trackId: track.id,
          title: track.title,
          artist: track.artist,
          status: 'downloading',
          progress: (completed / segments.length).clamp(0.0, 1.0),
          speedBytesPerSec: speed,
          downloadedBytes: totalBytes,
        ));
      }
      await sink.flush();
    } finally {
      await sink.close();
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
    await ArtworkCache.clear();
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
