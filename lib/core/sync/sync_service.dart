import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:uuid/uuid.dart';

class SyncUnauthorizedException implements Exception {
  const SyncUnauthorizedException(this.message);

  final String message;

  @override
  String toString() => message;
}

class SyncState {
  const SyncState({
    this.isAuthenticated = false,
    this.email,
    this.displayName,
    this.serverUrl = 'https://sona-sync.a-nurasyl-78.workers.dev',
    this.lastSyncedAt,
    this.isSyncing = false,
    this.error,
    this.currentDeviceId,
    this.devices = const [],
  });

  final bool isAuthenticated;
  final String? email;
  final String? displayName;
  final String serverUrl;
  final DateTime? lastSyncedAt;
  final bool isSyncing;
  final String? error;
  final String? currentDeviceId;
  final List<ConnectedDevice> devices;

  SyncState copyWith({
    bool? isAuthenticated,
    String? email,
    String? displayName,
    String? serverUrl,
    DateTime? lastSyncedAt,
    bool clearLastSyncedAt = false,
    bool? isSyncing,
    String? error,
    String? currentDeviceId,
    List<ConnectedDevice>? devices,
  }) {
    return SyncState(
      isAuthenticated: isAuthenticated ?? this.isAuthenticated,
      email: email ?? this.email,
      displayName: displayName ?? this.displayName,
      serverUrl: serverUrl ?? this.serverUrl,
      lastSyncedAt: clearLastSyncedAt ? null : (lastSyncedAt ?? this.lastSyncedAt),
      isSyncing: isSyncing ?? this.isSyncing,
      error: error,
      currentDeviceId: currentDeviceId ?? this.currentDeviceId,
      devices: devices ?? this.devices,
    );
  }
}

class SyncService {
  SyncService({
    required this.db,
    Dio? dio,
    FlutterSecureStorage? storage,
  })  : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 15),
            )),
        _storage = storage ?? const FlutterSecureStorage();

  final SonaDatabase db;
  final Dio _dio;
  final FlutterSecureStorage _storage;

  static const _kTokenKey = 'sona_jwt_token';
  static const _kDeviceIdKey = 'sona_device_id';
  static const _kServerUrlKey = 'sync_server_url';
  static const _kLastSyncKey = 'sync_last_at';
  static const _kLastServerTimeMsKey = 'last_server_time_ms';
  static const _kEmailKey = 'sync_user_email';
  static const _kNameKey = 'sync_user_name';
  String? _cachedStreamToken;
  DateTime? _cachedStreamTokenExpiry;
  String? _cachedStreamTokenServer;

  /// Requests a short-lived (45m) scoped `cloud_read` token for `?t=` query URLs
  /// instead of exposing the 30-day master session JWT.
  Future<String?> fetchStreamToken(String serverUrl, {String? trackId}) async {
    final cleanUrl = validateSyncServerUrl(serverUrl);
    final now = DateTime.now().toUtc();
    if (trackId == null &&
        _cachedStreamToken != null &&
        _cachedStreamTokenServer == cleanUrl &&
        _cachedStreamTokenExpiry != null &&
        _cachedStreamTokenExpiry!.difference(now) > const Duration(minutes: 2)) {
      return _cachedStreamToken;
    }
    try {
      final resp = await _withAuthRefresh(cleanUrl, (activeToken) {
        return _dio.post<Map<String, dynamic>>(
          '$cleanUrl/api/v1/cloud/stream-token',
          data: trackId != null ? {'track_id': trackId} : const <String, dynamic>{},
          options: Options(headers: {'Authorization': 'Bearer $activeToken'}),
        );
      });
      final tok = resp.data?['token'] as String?;
      final exp = DateTime.tryParse(resp.data?['expires_at'] as String? ?? '')?.toUtc();
      if (tok != null && tok.isNotEmpty) {
        if (trackId == null) {
          _cachedStreamToken = tok;
          _cachedStreamTokenServer = cleanUrl;
          _cachedStreamTokenExpiry = exp ?? now.add(const Duration(minutes: 40));
        }
        return tok;
      }
    } catch (_) {}
    return null;
  }

  String _currentPlatform() {
    if (Platform.isWindows) return 'Windows';
    if (Platform.isLinux) return 'Linux';
    if (Platform.isAndroid) return 'Android';
    if (Platform.isIOS) return 'iOS';
    return 'Desktop';
  }

  Future<String?> _readSecret(String key) async {
    try {
      return await _storage.read(key: key);
    } catch (_) {
      return db.getSetting('fallback_$key');
    }
  }

  Future<void> _writeSecret(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
    } catch (_) {
      await db.setSetting('fallback_$key', value);
    }
  }

  Future<void> _deleteSecret(String key) async {
    try {
      await _storage.delete(key: key);
    } catch (_) {}
    await db.setSetting('fallback_$key', '');
  }

  Future<String> getOrCreateDeviceId() async {
    var id = await db.getSetting(_kDeviceIdKey);
    if (id == null || id.isEmpty) {
      id = const Uuid().v4();
      await db.setSetting(_kDeviceIdKey, id);
    }
    return id;
  }

  static bool isSyncableSettingKey(String key) {
    if (key.startsWith('fallback_')) return false;
    if (key.startsWith('sona_jwt')) return false;
    if (key.startsWith('sync_')) return false;
    if (key == _kDeviceIdKey) return false;
    if (key == 'audio_device') return false;
    if (key.startsWith('audio_queue_')) return false;
    if (key.startsWith('audio_original_queue_')) return false;
    if (key == 'audio_position_ms') return false;
    if (key == 'audio_volume') return false;
    if (key == 'remote_playback_state') return false;
    return true;
  }

  /// Keys whose changes are discrete enough to trigger a debounced background sync.
  /// Slider drags (EQ gains, preamp, volume), progress ticks, and queue mode toggles
  /// never trigger Cloudflare D1/R2 network requests.
  static bool shouldTriggerAutoSyncForKey(String key) {
    if (!isSyncableSettingKey(key)) return false;
    if (key == 'audio_eq_gains' || key == 'audio_eq_preamp') return false;
    if (key == 'audio_repeat_mode' || key == 'audio_shuffle' || key == 'audio_queue_mode') {
      return false;
    }
    return true;
  }

  bool _isJwtNearExpiry(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return false;
      final normalized = base64Url.normalize(parts[1]);
      final claims = jsonDecode(utf8.decode(base64Url.decode(normalized))) as Map<String, dynamic>;
      final exp = (claims['exp'] as num?)?.toInt();
      if (exp == null) return false;
      final expiresAt = DateTime.fromMillisecondsSinceEpoch(exp * 1000, isUtc: true);
      return expiresAt.difference(DateTime.now().toUtc()) < const Duration(hours: 24);
    } catch (_) {
      return false;
    }
  }

  Future<String?>? _refreshInFlight;

  Future<String?> refreshToken(String serverUrl) {
    final existing = _refreshInFlight;
    if (existing != null) return existing;
    final future = _runRefreshToken(serverUrl);
    _refreshInFlight = future;
    return future;
  }

  Future<String?> _runRefreshToken(String serverUrl) async {
    try {
      return await _doRefreshToken(serverUrl);
    } finally {
      _refreshInFlight = null;
    }
  }

  Future<String?> _doRefreshToken(String serverUrl) async {
    final token = await _readSecret(_kTokenKey);
    if (token == null || token.isEmpty) return null;
    final deviceId = await getOrCreateDeviceId();
    final cleanUrl = validateSyncServerUrl(serverUrl);
    final resp = await _dio.post<Map<String, dynamic>>(
      '$cleanUrl/api/v1/auth/refresh',
      data: {'device_id': deviceId},
      options: Options(headers: {
        'Authorization': 'Bearer $token',
        'X-Device-Id': deviceId,
      }),
    );
    final newToken = resp.data?['token'] as String?;
    if (newToken != null && newToken.isNotEmpty) {
      await _writeSecret(_kTokenKey, newToken);
      return newToken;
    }
    return null;
  }

  Future<String?> getAuthToken({String? serverUrl}) async {
    final token = await _readSecret(_kTokenKey);
    if (token == null || token.isEmpty) return null;
    if (serverUrl != null && serverUrl.isNotEmpty && _isJwtNearExpiry(token)) {
      try {
        final refreshed = await refreshToken(serverUrl);
        if (refreshed != null && refreshed.isNotEmpty) return refreshed;
      } catch (_) {}
    }
    return token;
  }

  Future<T> runAuthenticated<T>(
    String serverUrl,
    Future<T> Function(String token) action,
  ) =>
      _withAuthRefresh(serverUrl, action);

  Future<T> _withAuthRefresh<T>(
    String serverUrl,
    Future<T> Function(String token) action,
  ) async {
    final initialToken = await _readSecret(_kTokenKey);
    if (initialToken == null || initialToken.isEmpty) {
      throw const SyncUnauthorizedException('Сессия не найдена. Войдите снова.');
    }
    var activeToken = initialToken;
    if (_isJwtNearExpiry(activeToken)) {
      try {
        final refreshed = await refreshToken(serverUrl);
        if (refreshed != null && refreshed.isNotEmpty) {
          activeToken = refreshed;
        }
      } on DioException catch (e) {
        if (e.response?.statusCode == 401) {
          await logout();
          throw const SyncUnauthorizedException('Устройство было отозвано. Войдите снова.');
        }
      } catch (_) {}
    }

    try {
      return await action(activeToken);
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        String? refreshed;
        try {
          refreshed = await refreshToken(serverUrl);
        } on DioException catch (re) {
          if (re.response?.statusCode == 401) {
            await logout();
            throw const SyncUnauthorizedException('Устройство было отозвано. Войдите снова.');
          }
          // Transient network/timeout/5xx error during refresh: do NOT log out.
          rethrow;
        }
        if (refreshed == null || refreshed.isEmpty) {
          await logout();
          throw const SyncUnauthorizedException('Устройство было отозвано. Войдите снова.');
        }
        try {
          return await action(refreshed);
        } on DioException catch (retryErr) {
          if (retryErr.response?.statusCode == 401) {
            await logout();
            throw const SyncUnauthorizedException('Устройство было отозвано. Войдите снова.');
          }
          rethrow;
        }
      }
      rethrow;
    }
  }

  static const String defaultServerUrl = 'https://sona-sync.a-nurasyl-78.workers.dev';

  /// Enforces HTTPS for remote sync servers while allowing HTTP on local dev hosts.
  static String validateSyncServerUrl(String rawUrl) {
    final cleaned = rawUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(cleaned);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw const FormatException('Некорректный адрес сервера синхронизации.');
    }
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    if (scheme == 'https') return cleaned;
    final isLocalDev = host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '10.0.2.2' ||
        host == '::1' ||
        host == '[::1]';
    if (scheme == 'http' && isLocalDev) return cleaned;
    throw const FormatException(
      'Небезопасный HTTP-адрес запрещён. Используйте HTTPS (HTTP разрешён только для localhost / 127.0.0.1 / 10.0.2.2).',
    );
  }

  Future<SyncState> loadInitialState() async {
    final token = await _readSecret(_kTokenKey);
    final rawServerUrl = await db.getSetting(_kServerUrlKey) ?? defaultServerUrl;
    String serverUrl;
    try {
      serverUrl = validateSyncServerUrl(rawServerUrl);
    } catch (_) {
      serverUrl = defaultServerUrl;
    }
    final email = await db.getSetting(_kEmailKey);
    final name = await db.getSetting(_kNameKey);
    final lastStr = await db.getSetting(_kLastSyncKey);
    final lastSync = (lastStr != null && lastStr.isNotEmpty) ? DateTime.tryParse(lastStr) : null;
    final deviceId = await getOrCreateDeviceId();
    return SyncState(
      isAuthenticated: token != null && token.isNotEmpty,
      email: email,
      displayName: name,
      serverUrl: serverUrl,
      lastSyncedAt: lastSync,
      currentDeviceId: deviceId,
    );
  }

  Future<SyncState> login({
    required String serverUrl,
    required String email,
    required String password,
    bool register = false,
    String? displayName,
  }) async {
    final cleanUrl = validateSyncServerUrl(serverUrl);
    await db.setSetting(_kServerUrlKey, cleanUrl);
    final deviceId = await getOrCreateDeviceId();
    final endpoint = register ? '/api/v1/auth/register' : '/api/v1/auth/login';
    final resp = await _dio.post<Map<String, dynamic>>(
      '$cleanUrl$endpoint',
      data: {
        'email': email.trim(),
        'password': password,
        if (register) 'display_name': displayName ?? email.split('@').first,
        'device_id': deviceId,
        'platform': _currentPlatform(),
        'device_name': 'Sona ${_currentPlatform()}',
      },
    );

    final data = resp.data ?? const {};
    final token = data['token'] as String? ?? '';
    final user = data['user'] as Map<String, dynamic>? ?? const {};
    final devicesRaw = data['devices'] as List? ?? const [];
    final serverDeviceId = (data['device_id'] as String?) ?? deviceId;
    if (serverDeviceId.isNotEmpty && serverDeviceId != deviceId) {
      await db.setSetting(_kDeviceIdKey, serverDeviceId);
    }

    await _writeSecret(_kTokenKey, token);
    await db.setSetting(_kEmailKey, (user['email'] as String?) ?? email);
    await db.setSetting(_kNameKey, (user['display_name'] as String?) ?? email.split('@').first);
    // Reset lastSyncedAt so the first syncDelta pulls the full remote library & settings.
    await db.setSetting(_kLastSyncKey, '');

    return SyncState(
      isAuthenticated: token.isNotEmpty,
      email: user['email'] as String?,
      displayName: user['display_name'] as String?,
      serverUrl: cleanUrl,
      lastSyncedAt: null,
      currentDeviceId: serverDeviceId,
      devices: _parseDevices(devicesRaw),
    );
  }

  Future<void> logout() async {
    await _deleteSecret(_kTokenKey);
    await db.setSetting(_kLastSyncKey, '');
  }

  Future<List<ConnectedDevice>> revokeDevice(SyncState current, String deviceId) async {
    final resp = await _withAuthRefresh(current.serverUrl, (token) {
      return _dio.delete<Map<String, dynamic>>(
        '${current.serverUrl}/api/v1/devices/$deviceId',
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
    });
    final devicesRaw = resp.data?['devices'] as List? ?? const [];
    return _parseDevices(devicesRaw);
  }

  Future<SyncState> syncDelta(
    SyncState current, {
    Map<String, dynamic>? localPlaybackState,
  }) async {
    final token = await _readSecret(_kTokenKey);
    if (token == null || token.isEmpty) {
      return current.copyWith(isAuthenticated: false, isSyncing: false);
    }

    final deviceId = await getOrCreateDeviceId();
    final sinceMs = current.lastSyncedAt?.millisecondsSinceEpoch;

    final [favorites, playlists, playlistTracks, playHistory, allSettings, firstLibraryBatch] =
        await Future.wait([
      db.getFavoritesForSync(sinceMs: sinceMs),
      db.getPlaylistsForSync(sinceMs: sinceMs),
      db.getPlaylistTracksForSync(sinceMs: sinceMs),
      db.getPlayHistoryForSync(sinceMs: sinceMs),
      db.getSettingsWithTimestamps(sinceMs: sinceMs),
      db.getLibraryTracksForSync(sinceMs: sinceMs, limit: 200, offset: 0),
    ]);

    final syncSettings = allSettings
        .where((s) => isSyncableSettingKey(s['key'] as String))
        .toList(growable: false);

    final resp = await _withAuthRefresh(current.serverUrl, (activeToken) {
      return _dio.post<Map<String, dynamic>>(
        '${current.serverUrl}/api/v1/sync/delta',
        data: {
          'since': current.lastSyncedAt?.toUtc().toIso8601String(),
          'device_id': deviceId,
          'platform': _currentPlatform(),
          'device_name': 'Sona ${_currentPlatform()}',
          'favorites': favorites,
          'playlists': playlists,
          'playlist_tracks': playlistTracks,
          'play_history': playHistory,
          'library_tracks': firstLibraryBatch,
          if (localPlaybackState != null) 'playback_state': localPlaybackState,
          'settings': syncSettings,
        },
        options: Options(headers: {'Authorization': 'Bearer $activeToken'}),
      );
    });

    // Push remaining library_tracks batches (200 per request) if >200 changed.
    if (firstLibraryBatch.length == 200) {
      var offset = 200;
      while (true) {
        final nextBatch = await db.getLibraryTracksForSync(
          sinceMs: sinceMs,
          limit: 200,
          offset: offset,
        );
        if (nextBatch.isEmpty) break;
        await _withAuthRefresh(current.serverUrl, (activeToken) {
          return _dio.post<Map<String, dynamic>>(
            '${current.serverUrl}/api/v1/sync/delta',
            data: {
              'since': current.lastSyncedAt?.toUtc().toIso8601String(),
              'device_id': deviceId,
              'library_tracks': nextBatch,
            },
            options: Options(headers: {'Authorization': 'Bearer $activeToken'}),
          );
        });
        if (nextBatch.length < 200) break;
        offset += 200;
      }
    }

    final data = resp.data ?? const {};

    await db.runInTransaction(() async {
      // 1. Apply favorites (including deleted_at tombstones)
    for (final f in (data['favorites'] as List? ?? const []).whereType<Map<String, dynamic>>()) {
      final trackId = f['track_id'] as String?;
      if (trackId == null || trackId.isEmpty) continue;
      final updatedAtMs = _parseIsoMs(f['updated_at']) ?? DateTime.now().millisecondsSinceEpoch;
      final deletedAtMs = _parseIsoMs(f['deleted_at']);
      await db.applyRemoteFavorite(
        trackId: trackId,
        title: (f['title'] as String?) ?? '',
        artist: (f['artist'] as String?) ?? '',
        album: (f['album'] as String?) ?? '',
        durationMs: (f['duration_ms'] as num?)?.toInt() ?? 0,
        format: (f['format'] as String?) ?? 'OPUS',
        artworkUrl: f['artwork_url'] as String?,
        updatedAtMs: updatedAtMs,
        deletedAtMs: deletedAtMs,
      );
    }

    // 2. Apply playlists (including deleted_at tombstones)
    for (final pl in (data['playlists'] as List? ?? const []).whereType<Map<String, dynamic>>()) {
      final id = pl['id'] as String?;
      final name = pl['name'] as String?;
      if (id == null || id.isEmpty || name == null) continue;
      final updatedAtMs = _parseIsoMs(pl['updated_at']) ?? DateTime.now().millisecondsSinceEpoch;
      final deletedAtMs = _parseIsoMs(pl['deleted_at']);
      await db.applyRemotePlaylist(
        id: id,
        name: name,
        updatedAtMs: updatedAtMs,
        deletedAtMs: deletedAtMs,
      );
    }

    // 3. Apply playlist tracks (including deleted_at tombstones and track metadata upsert)
    for (final pt in (data['playlist_tracks'] as List? ?? const []).whereType<Map<String, dynamic>>()) {
      final playlistId = pt['playlist_id'] as String?;
      final trackId = pt['track_id'] as String?;
      if (playlistId == null || trackId == null) continue;
      final updatedAtMs = _parseIsoMs(pt['updated_at']) ?? DateTime.now().millisecondsSinceEpoch;
      final deletedAtMs = _parseIsoMs(pt['deleted_at']);
      await db.applyRemotePlaylistTrack(
        playlistId: playlistId,
        trackId: trackId,
        position: (pt['position'] as num?)?.toInt() ?? 0,
        title: (pt['title'] as String?) ?? '',
        artist: (pt['artist'] as String?) ?? '',
        album: (pt['album'] as String?) ?? '',
        durationMs: (pt['duration_ms'] as num?)?.toInt() ?? 0,
        artworkUrl: pt['artwork_url'] as String?,
        sourceType: (pt['source_type'] as String?) ?? 'online',
        format: (pt['format'] as String?) ?? 'OPUS',
        updatedAtMs: updatedAtMs,
        deletedAtMs: deletedAtMs,
      );
    }

    // 4. Apply play history (including track metadata upsert)
    for (final h in (data['play_history'] as List? ?? const []).whereType<Map<String, dynamic>>()) {
      final id = h['id'] as String?;
      final trackId = h['track_id'] as String?;
      if (id == null || trackId == null) continue;
      final playedAtMs = _parseIsoMs(h['played_at']) ?? DateTime.now().millisecondsSinceEpoch;
      final updatedAtMs = _parseIsoMs(h['updated_at']) ?? playedAtMs;
      final deletedAtMs = _parseIsoMs(h['deleted_at']);
      await db.applyRemotePlayHistory(
        id: id,
        trackId: trackId,
        playedAtMs: playedAtMs,
        positionMs: (h['position_ms'] as num?)?.toInt() ?? 0,
        title: (h['title'] as String?) ?? '',
        artist: (h['artist'] as String?) ?? '',
        album: (h['album'] as String?) ?? '',
        durationMs: (h['duration_ms'] as num?)?.toInt() ?? 0,
        artworkUrl: h['artwork_url'] as String?,
        sourceType: (h['source_type'] as String?) ?? 'online',
        format: (h['format'] as String?) ?? 'OPUS',
        updatedAtMs: updatedAtMs,
        deletedAtMs: deletedAtMs,
      );
    }

    // 5. Apply remote playback_state (stored in kv_settings for cross-device resume)
    final remotePs = data['playback_state'];
    if (remotePs is Map<String, dynamic>) {
      final psUpdatedMs = _parseIsoMs(remotePs['updated_at']) ?? DateTime.now().millisecondsSinceEpoch;
      await db.applyRemoteSetting('remote_playback_state', jsonEncode(remotePs), psUpdatedMs);
    }

    // 6. Apply settings (LWW)
    for (final s in (data['settings'] as List? ?? const []).whereType<Map<String, dynamic>>()) {
      final key = s['key'] as String?;
      if (key == null || !isSyncableSettingKey(key)) continue;
      final value = (s['value'] ?? '').toString();
      final updatedAtMs = _parseIsoMs(s['updated_at']) ?? DateTime.now().millisecondsSinceEpoch;
      await db.applyRemoteSetting(key, value, updatedAtMs);
    }

    // 6b. Apply full library tracks metadata (LWW, tombstones, no local disk paths)
    for (final lt in (data['library_tracks'] as List? ?? const []).whereType<Map<String, dynamic>>()) {
      final trackId = lt['track_id'] as String?;
      if (trackId == null || trackId.isEmpty) continue;
      final updatedAtMs = _parseIsoMs(lt['updated_at']) ?? DateTime.now().millisecondsSinceEpoch;
      final addedAtMs = _parseIsoMs(lt['added_at']) ?? updatedAtMs;
      final deletedAtMs = _parseIsoMs(lt['deleted_at']);
      await db.applyRemoteLibraryTrack(
        trackId: trackId,
        sourceType: (lt['source_type'] as String?) ?? (trackId.startsWith('local_') ? 'local' : 'online'),
        title: (lt['title'] as String?) ?? '',
        artist: (lt['artist'] as String?) ?? '',
        album: (lt['album'] as String?) ?? '',
        durationMs: (lt['duration_ms'] as num?)?.toInt() ?? 0,
        artworkUrl: lt['artwork_url'] as String?,
        format: (lt['format'] as String?) ?? 'OPUS',
        addedAtMs: addedAtMs,
        updatedAtMs: updatedAtMs,
        deletedAtMs: deletedAtMs,
      );
    }

    // 7. Apply cloud-synced local audio tracks (R2)
    final cleanBase = current.serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    for (final ct in (data['cloud_tracks'] as List? ?? const []).whereType<Map<String, dynamic>>()) {
      final trackId = ct['track_id'] as String?;
      final sha256 = ct['sha256'] as String?;
      if (trackId == null || trackId.isEmpty) continue;
      final updatedAtMs = _parseIsoMs(ct['updated_at']) ?? DateTime.now().millisecondsSinceEpoch;
      final deletedAtMs = _parseIsoMs(ct['deleted_at']);
      final artKey = ct['artwork_r2_key'] as String?;
      final cloudArtUrl = (artKey != null && artKey.isNotEmpty)
          ? '$cleanBase/api/v1/cloud/artwork/${Uri.encodeComponent(trackId)}'
          : null;
      await db.applyRemoteCloudTrack(
        trackId: trackId,
        sha256: sha256 ?? '',
        sizeBytes: (ct['file_size_bytes'] as num?)?.toInt() ?? 0,
        title: (ct['title'] as String?) ?? '',
        artist: (ct['artist'] as String?) ?? '',
        album: (ct['album'] as String?) ?? '',
        durationMs: (ct['duration_ms'] as num?)?.toInt() ?? 0,
        format: (ct['format'] as String?) ?? 'AUDIO',
        sampleRate: (ct['sample_rate'] as num?)?.toInt(),
        bitDepth: (ct['bit_depth'] as num?)?.toInt(),
        bitrateKbps: (ct['bitrate_kbps'] as num?)?.toInt(),
        cloudArtworkUrl: cloudArtUrl,
        updatedAtMs: updatedAtMs,
        deletedAtMs: deletedAtMs,
      );
    }
    });

    final serverTime = DateTime.tryParse(data['server_time'] as String? ?? '') ?? DateTime.now();

    // Cursor pagination loop for >500 library_tracks without dropping records
    var hasMore = data['has_more'] == true;
    var nextCursor = data['next_cursor'];
    var pages = 0;
    while (hasMore && nextCursor is Map && pages < 50) {
      pages++;
      final pageResp = await _withAuthRefresh(current.serverUrl, (activeToken) {
        return _dio.post<Map<String, dynamic>>(
          '${current.serverUrl}/api/v1/sync/delta',
          data: {
            'since': current.lastSyncedAt?.toUtc().toIso8601String(),
            'device_id': deviceId,
            'library_tracks_cursor': nextCursor,
          },
          options: Options(headers: {'Authorization': 'Bearer $activeToken'}),
        );
      });
      final pageData = pageResp.data ?? const {};
      final pageTracks = (pageData['library_tracks'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .toList(growable: false);
      if (pageTracks.isNotEmpty) {
        await db.runInTransaction(() async {
          for (final lt in pageTracks) {
            final trackId = lt['track_id'] as String?;
            if (trackId == null || trackId.isEmpty) continue;
            final updatedAtMs = _parseIsoMs(lt['updated_at']) ?? DateTime.now().millisecondsSinceEpoch;
            final addedAtMs = _parseIsoMs(lt['added_at']) ?? updatedAtMs;
            final deletedAtMs = _parseIsoMs(lt['deleted_at']);
            await db.applyRemoteLibraryTrack(
              trackId: trackId,
              sourceType: (lt['source_type'] as String?) ?? 'online',
              title: (lt['title'] as String?) ?? '',
              artist: (lt['artist'] as String?) ?? '',
              album: (lt['album'] as String?) ?? '',
              durationMs: (lt['duration_ms'] as num?)?.toInt() ?? 0,
              artworkUrl: lt['artwork_url'] as String?,
              format: (lt['format'] as String?) ?? 'OPUS',
              addedAtMs: addedAtMs,
              updatedAtMs: updatedAtMs,
              deletedAtMs: deletedAtMs,
            );
          }
        });
      }
      hasMore = pageData['has_more'] == true;
      nextCursor = pageData['next_cursor'];
    }

    await db.setSetting(_kLastSyncKey, serverTime.toUtc().toIso8601String());
    await db.setSetting(_kLastServerTimeMsKey, serverTime.millisecondsSinceEpoch.toString());

    return current.copyWith(
      isAuthenticated: true,
      isSyncing: false,
      lastSyncedAt: serverTime,
      currentDeviceId: deviceId,
      devices: _parseDevices(data['devices'] as List? ?? const []),
    );
  }

  int? _parseIsoMs(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is String && raw.isNotEmpty) {
      return DateTime.tryParse(raw)?.millisecondsSinceEpoch;
    }
    return null;
  }

  List<ConnectedDevice> _parseDevices(List<dynamic> raw) {
    return raw.whereType<Map<String, dynamic>>().map((d) {
      return ConnectedDevice(
        id: (d['id'] as String?) ?? '',
        platform: (d['platform'] as String?) ?? 'Unknown',
        deviceName: (d['device_name'] as String?) ?? 'Sona Device',
        lastSeenAt: DateTime.tryParse((d['last_seen_at'] as String?) ?? '') ?? DateTime.now(),
      );
    }).toList(growable: false);
  }
}
