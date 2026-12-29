import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sync/sync_service.dart';

class CloudQuotaExceededException implements Exception {
  const CloudQuotaExceededException(this.message);
  final String message;
  @override
  String toString() => message;
}

class CloudFileTooLargeException implements Exception {
  const CloudFileTooLargeException(this.message);
  final String message;
  @override
  String toString() => message;
}

class CloudUploadCancelledException implements Exception {
  const CloudUploadCancelledException();
  @override
  String toString() => 'Загрузка отменена';
}

class CloudMusicService {
  CloudMusicService({
    required this.db,
    required this.sync,
    Dio? dio,
  }) : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 12),
              receiveTimeout: const Duration(minutes: 5),
              sendTimeout: const Duration(minutes: 5),
            ));

  static const int maxFileBytes = 104857600; // 100 MiB
  static const int maxArtworkBytes = 524288; // 512 KiB

  final SonaDatabase db;
  final SyncService sync;
  final Dio _dio;

  final ValueNotifier<Map<String, CloudUploadTaskState>> uploads = ValueNotifier(const {});
  final Map<String, CancelToken> _cancelTokens = {};

  /// Computes SHA-256 hex digest using streaming reads inside a background Isolate
  /// so large lossless FLAC files never spike main-thread CPU or RAM.
  static Future<String> computeFileSha256(String filePath) {
    return Isolate.run(() async {
      final file = File(filePath);
      final digest = await sha256.bind(file.openRead()).first;
      return digest.toString();
    });
  }

  static String mimeTypeForPath(String filePath, String format) {
    final ext = p.extension(filePath).toLowerCase();
    final fmt = format.toUpperCase();
    if (ext == '.flac' || fmt == 'FLAC') return 'audio/flac';
    if (ext == '.mp3' || fmt == 'MP3') return 'audio/mpeg';
    if (ext == '.opus' || fmt == 'OPUS') return 'audio/opus';
    if (ext == '.ogg' || fmt == 'OGG') return 'audio/ogg';
    if (ext == '.m4a' || ext == '.aac' || fmt == 'M4A' || fmt == 'AAC') return 'audio/mp4';
    if (ext == '.wav' || fmt == 'WAV') return 'audio/wav';
    return 'application/octet-stream';
  }

  String _cleanUrl(String serverUrl) => serverUrl.trim().replaceAll(RegExp(r'/+$'), '');

  void cancelUpload(String trackId) {
    final token = _cancelTokens.remove(trackId);
    token?.cancel('user_cancelled');
  }

  Future<CloudQuotaInfo> fetchQuota(String serverUrl) async {
    final base = _cleanUrl(serverUrl);
    final resp = await sync.runAuthenticated<Response<Map<String, dynamic>>>(base, (token) {
      return _dio.get<Map<String, dynamic>>(
        '$base/api/v1/cloud/quota',
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
    });
    return CloudQuotaInfo.fromJson(resp.data ?? const {});
  }

  Future<CloudQuotaInfo> uploadTrack(
    SonaTrack track, {
    required String serverUrl,
  }) async {
    final localPath = track.localPath;
    if (localPath == null || localPath.isEmpty) {
      throw const CloudFileTooLargeException('Локальный файл трека не найден на этом устройстве');
    }
    final file = File(localPath);
    if (!await file.exists()) {
      throw const CloudFileTooLargeException('Файл недоступен на диске');
    }
    final sizeBytes = await file.length();
    if (sizeBytes <= 0) {
      throw const CloudFileTooLargeException('Файл пуст');
    }
    if (sizeBytes > maxFileBytes) {
      throw const CloudFileTooLargeException('Файл превышает лимит 100 МБ');
    }

    final base = _cleanUrl(serverUrl);
    final cancelToken = CancelToken();
    _cancelTokens[track.id] = cancelToken;

    _updateUpload(CloudUploadTaskState(
      trackId: track.id,
      title: track.title,
      artist: track.artist,
      status: 'hashing',
      progress: 0.0,
      totalBytes: sizeBytes,
    ));

    try {
      final hash = await computeFileSha256(localPath);
      if (cancelToken.isCancelled) {
        throw const CloudUploadCancelledException();
      }

      final metaJson = jsonEncode({
        'title': track.title,
        'artist': track.artist,
        'album': track.album,
        'duration_ms': track.durationMs,
        'format': track.format,
        if (track.sampleRate != null) 'sample_rate': track.sampleRate,
        if (track.bitDepth != null) 'bit_depth': track.bitDepth,
        if (track.bitrateKbps != null) 'bitrate_kbps': track.bitrateKbps,
        'mime_type': mimeTypeForPath(localPath, track.format),
      });
      final metaB64 = base64Encode(utf8.encode(metaJson));
      final encodedId = Uri.encodeComponent(track.id);
      final mime = mimeTypeForPath(localPath, track.format);

      _updateUpload(CloudUploadTaskState(
        trackId: track.id,
        title: track.title,
        artist: track.artist,
        status: 'uploading',
        progress: 0.0,
        totalBytes: sizeBytes,
      ));

      final resp = await sync.runAuthenticated<Response<Map<String, dynamic>>>(base, (token) {
        return _dio.put<Map<String, dynamic>>(
          '$base/api/v1/cloud/tracks/$encodedId',
          data: file.openRead(),
          cancelToken: cancelToken,
          options: Options(
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': mime,
              'Content-Length': sizeBytes.toString(),
              'X-Sona-Sha256': hash,
              'X-Sona-Meta': metaB64,
            },
          ),
          onSendProgress: (sent, total) {
            final denom = total > 0 ? total : sizeBytes;
            _updateUpload(CloudUploadTaskState(
              trackId: track.id,
              title: track.title,
              artist: track.artist,
              status: 'uploading',
              progress: (sent / denom).clamp(0.0, 1.0),
              uploadedBytes: sent,
              totalBytes: denom,
            ));
          },
        );
      });

      final data = resp.data ?? const {};
      final quotaJson = data['quota'];
      final quota = quotaJson is Map<String, dynamic>
          ? CloudQuotaInfo.fromJson(quotaJson)
          : await fetchQuota(base);

      String? cloudArtUrl;
      final localArt = track.artworkUrl;
      if (localArt != null && localArt.isNotEmpty) {
        final artPath = localArt.startsWith('file://') ? localArt.replaceFirst('file://', '') : localArt;
        if (!artPath.startsWith('http://') && !artPath.startsWith('https://')) {
          final artFile = File(artPath);
          if (await artFile.exists()) {
            final artLen = await artFile.length();
            if (artLen > 0 && artLen <= maxArtworkBytes) {
              final artExt = p.extension(artPath).toLowerCase();
              final artMime = switch (artExt) {
                '.png' => 'image/png',
                '.webp' => 'image/webp',
                _ => 'image/jpeg',
              };
              try {
                await sync.runAuthenticated<Response<dynamic>>(base, (token) {
                  return _dio.put<dynamic>(
                    '$base/api/v1/cloud/artwork/$encodedId',
                    data: artFile.openRead(),
                    options: Options(
                      headers: {
                        'Authorization': 'Bearer $token',
                        'Content-Type': artMime,
                        'Content-Length': artLen.toString(),
                      },
                    ),
                  );
                });
                cloudArtUrl = '$base/api/v1/cloud/artwork/$encodedId';
              } catch (e) {
                debugPrint('Cloud artwork upload warning for ${track.id}: $e');
              }
            }
          }
        }
      }

      await db.markTrackCloudSynced(
        trackId: track.id,
        sha256: (data['sha256'] as String?) ?? hash,
        sizeBytes: (data['file_size_bytes'] as num?)?.toInt() ?? sizeBytes,
        cloudArtworkUrl: cloudArtUrl,
      );

      _updateUpload(CloudUploadTaskState(
        trackId: track.id,
        title: track.title,
        artist: track.artist,
        status: 'completed',
        progress: 1.0,
        uploadedBytes: sizeBytes,
        totalBytes: sizeBytes,
      ));
      return quota;
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        _updateUpload(CloudUploadTaskState(
          trackId: track.id,
          title: track.title,
          artist: track.artist,
          status: 'cancelled',
          progress: 0.0,
        ));
        throw const CloudUploadCancelledException();
      }
      final status = e.response?.statusCode;
      final serverErr = e.response?.data is Map
          ? (e.response?.data['error']?.toString() ?? '')
          : '';
      if (status == 507) {
        final msg = serverErr.isNotEmpty
            ? serverErr
            : 'Превышен лимит облачного хранилища (5.5 ГБ). Удалите ненужные треки из облака.';
        _updateUpload(CloudUploadTaskState(
          trackId: track.id,
          title: track.title,
          artist: track.artist,
          status: 'failed',
          progress: 0.0,
          error: msg,
        ));
        throw CloudQuotaExceededException(msg);
      }
      if (status == 413) {
        final msg = serverErr.isNotEmpty ? serverErr : 'Файл превышает лимит 100 МБ';
        _updateUpload(CloudUploadTaskState(
          trackId: track.id,
          title: track.title,
          artist: track.artist,
          status: 'failed',
          progress: 0.0,
          error: msg,
        ));
        throw CloudFileTooLargeException(msg);
      }
      final msg = serverErr.isNotEmpty ? serverErr : (e.message ?? 'Ошибка загрузки');
      _updateUpload(CloudUploadTaskState(
        trackId: track.id,
        title: track.title,
        artist: track.artist,
        status: 'failed',
        progress: 0.0,
        error: msg,
      ));
      rethrow;
    } catch (e) {
      if (e is CloudUploadCancelledException ||
          e is CloudQuotaExceededException ||
          e is CloudFileTooLargeException) {
        rethrow;
      }
      _updateUpload(CloudUploadTaskState(
        trackId: track.id,
        title: track.title,
        artist: track.artist,
        status: 'failed',
        progress: 0.0,
        error: e.toString(),
      ));
      rethrow;
    } finally {
      _cancelTokens.remove(track.id);
    }
  }

  Future<CloudQuotaInfo> deleteCloudTrack(
    SonaTrack track, {
    required String serverUrl,
  }) async {
    final base = _cleanUrl(serverUrl);
    final encodedId = Uri.encodeComponent(track.id);
    final resp = await sync.runAuthenticated<Response<Map<String, dynamic>>>(base, (token) {
      return _dio.delete<Map<String, dynamic>>(
        '$base/api/v1/cloud/tracks/$encodedId',
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
    });
    await db.clearTrackCloudSync(track.id);
    final quotaJson = resp.data?['quota'];
    if (quotaJson is Map<String, dynamic>) {
      return CloudQuotaInfo.fromJson(quotaJson);
    }
    return fetchQuota(base);
  }

  Future<ResolvedStream?> resolveCloudStream(
    SonaTrack track, {
    required String serverUrl,
  }) async {
    final base = _cleanUrl(serverUrl);
    final token = await sync.getAuthToken(serverUrl: base);
    if (token == null || token.isEmpty) return null;
    final encodedId = Uri.encodeComponent(track.id);
    return ResolvedStream(
      url: '$base/api/v1/cloud/tracks/$encodedId/stream',
      codec: track.format,
      bitrateKbps: track.bitrateKbps,
      sampleRate: track.sampleRate,
      headers: {'Authorization': 'Bearer $token'},
      routeName: 'cloudflare_r2',
    );
  }

  void _updateUpload(CloudUploadTaskState task) {
    final next = Map<String, CloudUploadTaskState>.from(uploads.value);
    next[task.trackId] = task;
    uploads.value = next;
  }

  void dispose() {
    for (final t in _cancelTokens.values) {
      t.cancel('disposed');
    }
    _cancelTokens.clear();
    uploads.dispose();
  }
}
