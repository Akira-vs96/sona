import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/audio/sona_stream_proxy.dart';
import 'package:sona/core/audio/stream_diagnostics_log.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/artwork_cache.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sources/native_http_post.dart';
import 'package:sona/core/sources/offline_storage.dart';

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

class _DownloadHttpException implements Exception {
  const _DownloadHttpException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
  @override
  String toString() => message;
}

class DownloadManager {
  DownloadManager({
    required this.db,
    required this.musicSource,
    Dio? dio,
    ProxyRangeFetcher? rangeFetcher,
    ProxyTextFetcher? textFetcher,
    bool? useNativeTransport,
    this.chunkSizeBytes = 512 * 1024,
    this.chunkTimeout = const Duration(seconds: 8),
    StreamDiagnosticsLog? diagnostics,
    SonaOfflineStorage? offlineStorage,
  })  : _dio = dio ?? Dio(),
        _rangeFetcher = rangeFetcher ?? nativeFetchRange,
        _textFetcher = textFetcher ?? nativeGetText,
        _useNativeTransport = useNativeTransport ?? (dio == null || rangeFetcher != null),
        _diagnostics = diagnostics ?? StreamDiagnosticsLog.instance,
        offlineStorage = offlineStorage ?? SonaOfflineStorage();

  final SonaDatabase db;
  final MusicSource musicSource;
  final SonaOfflineStorage offlineStorage;
  final Dio _dio;
  final ProxyRangeFetcher _rangeFetcher;
  final ProxyTextFetcher _textFetcher;
  final bool _useNativeTransport;
  final int chunkSizeBytes;
  final Duration chunkTimeout;
  final StreamDiagnosticsLog _diagnostics;
  Future<ResolvedStream?> Function(SonaTrack track)? onResolveCloudStream;
  Future<void> Function(SonaTrack track)? onCloudTrackDownloaded;
  Future<SonaTrack?> Function(SonaTrack track)? onAutoMatchLocalTrack;

  static const int _maxFailoverAttempts = 8;
  static const int maxConcurrent = 3;

  final ValueNotifier<Map<String, DownloadTaskState>> tasks = ValueNotifier(const {});
  final List<_QueuedDownload> _pendingQueue = [];
  final Set<String> _activeTrackIds = {};
  final Set<String> _cancelledTrackIds = {};
  final Map<String, CancelToken> _cancelTokens = {};
  String? _cacheDirPath;

  /// Detects the best container extension for an HLS stream (`m4a`/`mp4` for fMP4/AAC, `ts` otherwise).
  static String detectHlsExtension({
    required String url,
    String? mimeType,
    bool hasExtXMap = false,
    List<int>? firstBytes,
  }) {
    final lowerUrl = url.toLowerCase();
    final lowerMime = (mimeType ?? '').toLowerCase();
    if (hasExtXMap ||
        lowerUrl.contains('.m4s') ||
        lowerUrl.contains('.m4a') ||
        lowerMime.contains('mp4')) {
      return 'm4a';
    }
    if (lowerUrl.contains('.aac') || lowerMime.contains('aac')) {
      return 'm4a';
    }
    if (firstBytes != null && firstBytes.length >= 8) {
      final box = String.fromCharCodes(firstBytes.sublist(4, 8));
      if (box == 'ftyp' || box == 'moof' || box == 'styp') {
        return 'm4a';
      }
    }
    return 'ts';
  }

  /// Cancels a queued or active download, cleaning up any `.part` temp files.
  Future<void> cancelDownload(String trackId) async {
    _cancelledTrackIds.add(trackId);
    final removed = _pendingQueue.where((q) => q.track.id == trackId).toList();
    _pendingQueue.removeWhere((q) => q.track.id == trackId);
    for (final q in removed) {
      if (!q.completer.isCompleted) q.completer.complete();
    }
    final token = _cancelTokens.remove(trackId);
    if (token != null && !token.isCancelled) {
      token.cancel('Cancelled by user');
    }
    final next = Map<String, DownloadTaskState>.from(tasks.value);
    next.remove(trackId);
    tasks.value = next;
    try {
      final dir = Directory(await getCacheDirectory());
      if (await dir.exists()) {
        final safeId = SonaOfflineStorage.sanitizeId(trackId);
        await for (final entity in dir.list()) {
          if (entity is File &&
              entity.path.endsWith('.part') &&
              p.basename(entity.path).contains('[$safeId]')) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
  }

  void _checkCancelled(String trackId) {
    if (_cancelledTrackIds.contains(trackId)) {
      throw const _DownloadCancelledException();
    }
  }

  void setCacheDirForTest(String? path) {
    _cacheDirPath = path;
    offlineStorage.setRootDirForTest(path);
  }

  Future<String> getCacheDirectory() async {
    if (_cacheDirPath != null) return _cacheDirPath!;
    final dirPath = await offlineStorage.getOfflineDirectory();
    _cacheDirPath = dirPath;
    return dirPath;
  }

  Future<int> reconcileOfflineFolder() async {
    final migrated = await offlineStorage.migrateLegacyCache(db);
    final restored = await offlineStorage.reconcilePersistentOfflineFolder(db);
    return migrated + restored;
  }

  String _friendlyFailureReason(Object e) {
    if (e is _DownloadHttpException) {
      if (e.statusCode == 403) return 'Сервер отклонил загрузку (403)';
      if (e.statusCode == 404) return 'Аудиопоток не найден (404)';
    }
    final s = e.toString().toLowerCase();
    if (s.contains('unavailable')) return 'Нет доступного аудиопотока';
    if (s.contains('truncated')) return 'Поток оборвался при скачивании';
    if (s.contains('empty')) return 'Получен пустой аудиофайл';
    if (s.contains('403')) return 'Сервер отклонил загрузку (403)';
    if (s.contains('timeout')) return 'Превышено время ожидания';
    if (s.contains('не найден онлайн')) return e.toString();
    if (e is _DownloadHttpException) return e.message;
    return 'Поток недоступен, попробуйте позже';
  }

  Future<void> downloadTrack(
    SonaTrack track, {
    StreamingQuality quality = StreamingQuality.kbps320,
    int maxCacheBytes = 4 * 1024 * 1024 * 1024,
  }) async {
    if (track.isOfflineAvailable) return;
    if (track.sourceType == TrackSourceType.local &&
        !track.cloudSynced &&
        (track.matchedOnlineId == null || track.matchedOnlineId!.isEmpty) &&
        onAutoMatchLocalTrack == null) {
      return;
    }
    final current = tasks.value[track.id];
    if (current != null && (current.status == 'downloading' || current.status == 'queued')) {
      return;
    }
    _cancelledTrackIds.remove(track.id);

    final completer = Completer<void>();
    _pendingQueue.add(_QueuedDownload(
      track: track,
      quality: quality,
      maxCacheBytes: maxCacheBytes,
      completer: completer,
    ));
    if (_activeTrackIds.length >= maxConcurrent) {
      _updateTask(DownloadTaskState(
        trackId: track.id,
        title: track.title,
        artist: track.artist,
        status: 'queued',
        progress: 0.0,
      ));
    }
    _pumpQueue();
    return completer.future;
  }

  void _pumpQueue() {
    while (_activeTrackIds.length < maxConcurrent && _pendingQueue.isNotEmpty) {
      final job = _pendingQueue.removeAt(0);
      if (_cancelledTrackIds.contains(job.track.id)) {
        job.completer.complete();
        continue;
      }
      _activeTrackIds.add(job.track.id);
      unawaited(
        _executeDownload(
          job.track,
          quality: job.quality,
          maxCacheBytes: job.maxCacheBytes,
        ).whenComplete(() {
          _activeTrackIds.remove(job.track.id);
          _cancelTokens.remove(job.track.id);
          _cancelledTrackIds.remove(job.track.id);
          if (!job.completer.isCompleted) job.completer.complete();
          _pumpQueue();
        }),
      );
    }
  }

  Future<void> _executeDownload(
    SonaTrack track, {
    required StreamingQuality quality,
    required int maxCacheBytes,
  }) async {
    _cancelTokens[track.id] = CancelToken();
    _updateTask(DownloadTaskState(
      trackId: track.id,
      title: track.title,
      artist: track.artist,
      status: 'downloading',
      progress: 0.0,
    ));

    try {
      await db.upsertTrack(track);

      // Determine effective source track (handle Level 1 auto-match for remote local tracks).
      SonaTrack resolveTarget = track;
      if (track.sourceType == TrackSourceType.local && !track.cloudSynced && !track.hasLocalFile) {
        if (track.matchedOnlineId != null && track.matchedOnlineId!.isNotEmpty) {
          resolveTarget = SonaTrack(
            id: track.matchedOnlineId!,
            sourceType: TrackSourceType.online,
            title: track.title,
            artist: track.artist,
            album: track.album,
            durationMs: track.durationMs,
            format: track.format,
            artworkUrl: track.artworkUrl,
          );
        } else if (onAutoMatchLocalTrack != null) {
          final matched = await onAutoMatchLocalTrack!(track);
          if (matched == null) {
            throw const _DownloadHttpException(
              'Трек не найден онлайн — загрузите его в облако (R2) на исходном устройстве',
            );
          }
          resolveTarget = matched;
        }
      }

      final cacheDir = await getCacheDirectory();
      final excludedRoutes = <String>{};
      Object? lastError;
      String? savedPath;
      int savedSize = 0;

      final isCloudTrack = track.cloudSynced && !track.hasLocalFile && onResolveCloudStream != null;
      final maxAttempts = isCloudTrack ? 2 : _maxFailoverAttempts;

      for (var attempt = 0; attempt < maxAttempts; attempt++) {
        final ResolvedStream? resolved;
        if (isCloudTrack) {
          resolved = await onResolveCloudStream!(track);
        } else {
          resolved = await musicSource.resolveStream(
            resolveTarget,
            quality,
            excludeRoutes: Set<String>.from(excludedRoutes),
          );
        }
        if (resolved == null || resolved.url.isEmpty) {
          lastError ??= const _DownloadHttpException('Audio stream URL unavailable');
          break;
        }

        final routeName = resolved.routeName ?? 'direct_$attempt';
        _diagnostics.record(
          event: 'download_attempt',
          track: track.title,
          route: routeName,
          contentType: resolved.mimeType,
          detail: 'attempt=${attempt + 1} hls=${resolved.isHls} native=$_useNativeTransport',
        );

        final isHls = resolved.isHls || resolved.url.toLowerCase().contains('.m3u8');
        final ext = isHls
            ? detectHlsExtension(url: resolved.url, mimeType: resolved.mimeType)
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
        final stagingName = SonaOfflineStorage.buildSafeFilename(track, ext);
        final outPath = p.join(cacheDir, stagingName);
        final tmpPath = '$outPath.part';

        try {
          if (isHls) {
            if (_useNativeTransport) {
              await _downloadHlsNative(track, resolved, tmpPath);
            } else {
              await _downloadHlsToFile(track, resolved, tmpPath);
            }
          } else {
            if (_useNativeTransport) {
              await _downloadProgressiveNative(track, resolved, tmpPath);
            } else {
              await _downloadProgressiveToFile(track, resolved, tmpPath);
            }
          }

          final tmpFile = File(tmpPath);
          final size = await tmpFile.length();
          if (size <= 0) {
            throw const _DownloadHttpException('Downloaded audio file is empty');
          }
          if (track.durationMs > 30000) {
            final minPlausibleBytes = ((track.durationMs / 1000.0) * 4000).round();
            if (size < minPlausibleBytes) {
              throw _DownloadHttpException(
                'Downloaded audio file appears truncated ($size bytes for ${track.durationMs}ms)',
              );
            }
          }
          // Persist honest resolved codec/bitrate metadata only after a valid download.
          final updatedTrack = track.copyWith(
            format: resolved.codec,
            bitrateKbps: resolved.bitrateKbps ?? track.bitrateKbps,
            sampleRate: resolved.sampleRate ?? track.sampleRate,
          );
          await db.upsertTrack(updatedTrack);
          final savedEntry = await offlineStorage.saveCompletedDownload(
            track: updatedTrack,
            tempPath: tmpPath,
            ext: ext,
            fileSizeBytes: size,
          );
          savedPath = (savedEntry.contentUri != null && savedEntry.contentUri!.isNotEmpty)
              ? savedEntry.contentUri!
              : outPath;
          savedSize = size;
          break;
        } catch (e) {
          lastError = e;
          final tmpFile = File(tmpPath);
          if (await tmpFile.exists()) {
            try {
              await tmpFile.delete();
            } catch (_) {}
          }
          _diagnostics.record(
            event: 'download_failover',
            track: track.title,
            route: routeName,
            detail: e.toString(),
          );
          excludedRoutes.add(routeName);
          musicSource.invalidateStreamCache(resolveTarget, failedRoute: routeName);
        }
      }

      if (savedPath == null) {
        throw lastError ?? const _DownloadHttpException('Audio stream URL unavailable');
      }

      // Cache artwork locally before marking downloaded so R2 relay cleanup never loses covers.
      try {
        final cachedArtPath =
            await ArtworkCache.cacheArtwork(track.effectiveArtworkUrl, dio: _dio);
        if (cachedArtPath != null && track.cloudSynced) {
          await db.setLocalArtworkUrl(track.id, cachedArtPath);
        }
      } catch (_) {}

      await db.markDownloaded(track.id, savedPath, savedSize);
      await _enforceQuota(maxCacheBytes);

      if (track.cloudSynced && onCloudTrackDownloaded != null) {
        unawaited(onCloudTrackDownloaded!(track));
      }

      _diagnostics.record(
        event: 'download_ok',
        track: track.title,
        contentLength: savedSize,
        detail: p.basename(savedPath),
      );
      _updateTask(DownloadTaskState(
        trackId: track.id,
        title: track.title,
        artist: track.artist,
        status: 'completed',
        progress: 1.0,
        downloadedBytes: savedSize,
        totalBytes: savedSize,
      ));
    } on _DownloadCancelledException {
      return;
    } catch (e) {
      if (_cancelledTrackIds.contains(track.id)) return;
      _diagnostics.record(
        event: 'download_failed',
        track: track.title,
        detail: e.toString(),
      );
      _updateTask(DownloadTaskState(
        trackId: track.id,
        title: track.title,
        artist: track.artist,
        status: 'failed',
        progress: 0.0,
        error: _friendlyFailureReason(e),
      ));
    }
  }

  /// Downloads a progressive audio file in 512 KB `Range` chunks through the
  /// OS native TLS stack (`HttpURLConnection` / `URLSession` / `curl`) with
  /// one retry per failed chunk.
  Future<void> _downloadProgressiveNative(
    SonaTrack track,
    ResolvedStream resolved,
    String tmpPath,
  ) async {
    final sink = File(tmpPath).openWrite();
    var cursor = 0;
    int? totalBytes;
    final startedAt = DateTime.now();
    var lastTick = startedAt;

    try {
      while (true) {
        _checkCancelled(track.id);
        final endByte = totalBytes != null
            ? ((cursor + chunkSizeBytes - 1) < totalBytes ? cursor + chunkSizeBytes - 1 : totalBytes - 1)
            : (cursor + chunkSizeBytes - 1);
        if (totalBytes != null && cursor >= totalBytes) break;

        NativeRangeResponse? chunk = await _rangeFetcher(
          resolved.url,
          resolved.headers,
          startByte: cursor,
          endByte: endByte,
          timeout: chunkTimeout,
        );
        if (chunk == null || (chunk.statusCode != 200 && chunk.statusCode != 206) || chunk.bytes.isEmpty) {
          chunk = await _rangeFetcher(
            resolved.url,
            resolved.headers,
            startByte: cursor,
            endByte: endByte,
            timeout: chunkTimeout,
          );
        }
        if (chunk == null) {
          throw const _DownloadHttpException('Timeout fetching audio chunk');
        }
        if (chunk.statusCode != 200 && chunk.statusCode != 206) {
          throw _DownloadHttpException(
            'HTTP ${chunk.statusCode} while downloading audio',
            statusCode: chunk.statusCode,
          );
        }
        if (chunk.bytes.isEmpty) break;

        totalBytes ??= chunk.totalBytes;
        sink.add(chunk.bytes);
        cursor += chunk.bytes.length;

        // If server ignored Range and returned the full body with 200 OK, stop after writing it.
        if (chunk.statusCode == 200 && cursor > 0 && (totalBytes == null || cursor >= totalBytes)) {
          break;
        }

        final now = DateTime.now();
        if (now.difference(lastTick).inMilliseconds >= 200 ||
            (totalBytes != null && cursor >= totalBytes)) {
          lastTick = now;
          final elapsedSec = now.difference(startedAt).inMilliseconds / 1000.0;
          final speed = elapsedSec > 0.05 ? (cursor / elapsedSec).round() : 0;
          _updateTask(DownloadTaskState(
            trackId: track.id,
            title: track.title,
            artist: track.artist,
            status: 'downloading',
            progress: (totalBytes != null && totalBytes > 0)
                ? (cursor / totalBytes).clamp(0.0, 1.0)
                : 0.0,
            speedBytesPerSec: speed,
            downloadedBytes: cursor,
            totalBytes: totalBytes ?? 0,
          ));
        }

        if (totalBytes != null && cursor >= totalBytes) break;
        if (chunk.statusCode == 206 && chunk.bytes.length < (endByte - (cursor - chunk.bytes.length) + 1)) {
          // Short partial response at EOF.
          break;
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  /// Downloads HLS `.m3u8` playlist and segments through the OS native TLS stack
  /// with bounded concurrency (3) and streaming writes to `tmpPath`.
  Future<void> _downloadHlsNative(
    SonaTrack track,
    ResolvedStream resolved,
    String tmpPath,
  ) async {
    var playlistUrl = resolved.url;
    var playlistResp = await _textFetcher(
      playlistUrl,
      resolved.headers,
      timeout: chunkTimeout,
    );
    if (playlistResp == null || playlistResp.statusCode < 200 || playlistResp.statusCode >= 300) {
      throw _DownloadHttpException(
        'HTTP ${playlistResp?.statusCode ?? 0} fetching HLS playlist',
        statusCode: playlistResp?.statusCode,
      );
    }
    var parsed = parseHlsPlaylist(playlistResp.body, Uri.parse(playlistUrl));

    if (parsed.isMaster && parsed.bestVariantUrl != null) {
      playlistUrl = parsed.bestVariantUrl!;
      playlistResp = await _textFetcher(
        playlistUrl,
        resolved.headers,
        timeout: chunkTimeout,
      );
      if (playlistResp == null || playlistResp.statusCode < 200 || playlistResp.statusCode >= 300) {
        throw _DownloadHttpException(
          'HTTP ${playlistResp?.statusCode ?? 0} fetching HLS variant',
          statusCode: playlistResp?.statusCode,
        );
      }
      parsed = parseHlsPlaylist(playlistResp.body, Uri.parse(playlistUrl));
    }

    final segments = parsed.segmentUrls;
    if (segments.isEmpty) {
      throw const _DownloadHttpException('HLS playlist contains no media segments');
    }

    final sink = File(tmpPath).openWrite();
    var totalBytes = 0;
    var completed = 0;
    final startedAt = DateTime.now();
    const batchSize = 3;

    try {
      for (var i = 0; i < segments.length; i += batchSize) {
        _checkCancelled(track.id);
        final batch = segments.sublist(i, (i + batchSize).clamp(0, segments.length));
        final buffers = await Future.wait(
          batch.map((segUrl) async {
            const segChunk = 1024 * 1024; // 1 MiB loop, NO 2 MiB truncation cap
            final builder = BytesBuilder(copy: false);
            var offset = 0;
            int? segTotal;
            while (true) {
              _checkCancelled(track.id);
              var seg = await _rangeFetcher(
                segUrl,
                resolved.headers,
                startByte: offset,
                endByte: offset + segChunk - 1,
                timeout: chunkTimeout,
              );
              if (seg == null || (seg.statusCode != 200 && seg.statusCode != 206) || seg.bytes.isEmpty) {
                seg = await _rangeFetcher(
                  segUrl,
                  resolved.headers,
                  startByte: offset,
                  endByte: offset + segChunk - 1,
                  timeout: chunkTimeout,
                );
              }
              if (seg == null || (seg.statusCode != 200 && seg.statusCode != 206)) {
                throw _DownloadHttpException(
                  'HTTP ${seg?.statusCode ?? 0} fetching HLS segment',
                  statusCode: seg?.statusCode,
                );
              }
              if (seg.bytes.isEmpty) break;
              segTotal ??= seg.totalBytes;
              builder.add(seg.bytes);
              offset += seg.bytes.length;
              if (seg.statusCode == 200) break;
              if (segTotal != null && offset >= segTotal) break;
              if (seg.bytes.length < segChunk && segTotal == null) break;
            }
            return builder.takeBytes();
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
    await offlineStorage.clearManagedOfflineFiles();
    await ArtworkCache.clear();
    final tracks = await db.getDownloadedTracks();
    for (final t in tracks) {
      await db.clearCachedTrack(t.id);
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
      if (t.cachedPath == null) continue;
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

class _QueuedDownload {
  _QueuedDownload({
    required this.track,
    required this.quality,
    required this.maxCacheBytes,
    required this.completer,
  });

  final SonaTrack track;
  final StreamingQuality quality;
  final int maxCacheBytes;
  final Completer<void> completer;
}

class _DownloadCancelledException implements Exception {
  const _DownloadCancelledException();
}
