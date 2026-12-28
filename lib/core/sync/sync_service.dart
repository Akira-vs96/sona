import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:uuid/uuid.dart';

class SyncState {
  const SyncState({
    this.isAuthenticated = false,
    this.email,
    this.displayName,
    this.serverUrl = 'https://sona-sync.a-nurasyl-78.workers.dev',
    this.lastSyncedAt,
    this.isSyncing = false,
    this.error,
    this.devices = const [],
  });

  final bool isAuthenticated;
  final String? email;
  final String? displayName;
  final String serverUrl;
  final DateTime? lastSyncedAt;
  final bool isSyncing;
  final String? error;
  final List<ConnectedDevice> devices;

  SyncState copyWith({
    bool? isAuthenticated,
    String? email,
    String? displayName,
    String? serverUrl,
    DateTime? lastSyncedAt,
    bool? isSyncing,
    String? error,
    List<ConnectedDevice>? devices,
  }) {
    return SyncState(
      isAuthenticated: isAuthenticated ?? this.isAuthenticated,
      email: email ?? this.email,
      displayName: displayName ?? this.displayName,
      serverUrl: serverUrl ?? this.serverUrl,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      isSyncing: isSyncing ?? this.isSyncing,
      error: error,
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
  static const _kEmailKey = 'sync_user_email';
  static const _kNameKey = 'sync_user_name';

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
      // Graceful fallback on headless Linux without unlocked keyring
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
  }

  Future<String> _getOrCreateDeviceId() async {
    var id = await db.getSetting(_kDeviceIdKey);
    if (id == null || id.isEmpty) {
      id = const Uuid().v4();
      await db.setSetting(_kDeviceIdKey, id);
    }
    return id;
  }

  Future<SyncState> loadInitialState() async {
    final token = await _readSecret(_kTokenKey);
    final serverUrl = await db.getSetting(_kServerUrlKey) ?? 'https://sona-sync.a-nurasyl-78.workers.dev';
    final email = await db.getSetting(_kEmailKey);
    final name = await db.getSetting(_kNameKey);
    final lastStr = await db.getSetting(_kLastSyncKey);
    final lastSync = lastStr != null ? DateTime.tryParse(lastStr) : null;
    return SyncState(
      isAuthenticated: token != null && token.isNotEmpty,
      email: email,
      displayName: name,
      serverUrl: serverUrl,
      lastSyncedAt: lastSync,
    );
  }

  Future<SyncState> login({
    required String serverUrl,
    required String email,
    required String password,
    bool register = false,
    String? displayName,
  }) async {
    final cleanUrl = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    await db.setSetting(_kServerUrlKey, cleanUrl);
    final endpoint = register ? '/api/v1/auth/register' : '/api/v1/auth/login';
    final resp = await _dio.post<Map<String, dynamic>>(
      '$cleanUrl$endpoint',
      data: {
        'email': email.trim(),
        'password': password,
        if (register) 'display_name': displayName ?? email.split('@').first,
        'platform': _currentPlatform(),
        'device_name': 'Sona ${_currentPlatform()}',
      },
    );

    final data = resp.data ?? const {};
    final token = data['token'] as String? ?? '';
    final user = data['user'] as Map<String, dynamic>? ?? const {};
    final devicesRaw = data['devices'] as List? ?? const [];

    await _writeSecret(_kTokenKey, token);
    await db.setSetting(_kEmailKey, (user['email'] as String?) ?? email);
    await db.setSetting(_kNameKey, (user['display_name'] as String?) ?? email.split('@').first);

    return SyncState(
      isAuthenticated: token.isNotEmpty,
      email: user['email'] as String?,
      displayName: user['display_name'] as String?,
      serverUrl: cleanUrl,
      lastSyncedAt: DateTime.now(),
      devices: _parseDevices(devicesRaw),
    );
  }

  Future<void> logout() async {
    await _deleteSecret(_kTokenKey);
  }

  Future<SyncState> syncDelta(SyncState current) async {
    final token = await _readSecret(_kTokenKey);
    if (token == null || token.isEmpty) {
      return current.copyWith(isAuthenticated: false, isSyncing: false);
    }

    final deviceId = await _getOrCreateDeviceId();
    final favorites = await db.getFavoriteTracks();
    final playlists = await db.getPlaylists();
    final settingsMap = await db.getAllSettings();
    final nowIso = DateTime.now().toUtc().toIso8601String();

    final resp = await _dio.post<Map<String, dynamic>>(
      '${current.serverUrl}/api/v1/sync/delta',
      data: {
        'since': current.lastSyncedAt?.toUtc().toIso8601String(),
        'device_id': deviceId,
        'platform': _currentPlatform(),
        'device_name': 'Sona ${_currentPlatform()}',
        'favorites': favorites
            .map((t) => {
                  'track_id': t.id,
                  'title': t.title,
                  'artist': t.artist,
                  'album': t.album,
                  'duration_ms': t.durationMs,
                  'format': t.format,
                  'artwork_url': t.artworkUrl,
                  'updated_at': nowIso,
                  'deleted_at': null,
                })
            .toList(),
        'playlists': playlists
            .map((pl) => {
                  'id': pl.id,
                  'name': pl.name,
                  'updated_at': pl.updatedAt.toUtc().toIso8601String(),
                  'deleted_at': null,
                })
            .toList(),
        'playlist_tracks': const [],
        'play_history': const [],
        'settings': settingsMap.entries
            .where((e) => !e.key.startsWith('fallback_') && !e.key.startsWith('sona_jwt'))
            .map((e) => {'key': e.key, 'value': e.value, 'updated_at': nowIso})
            .toList(),
      },
      options: Options(headers: {'Authorization': 'Bearer $token'}),
    );

    final data = resp.data ?? const {};
    final remoteFavs = data['favorites'] as List? ?? const [];
    for (final f in remoteFavs.whereType<Map<String, dynamic>>()) {
      final deleted = f['deleted_at'] != null;
      final trackId = f['track_id'] as String?;
      if (trackId == null) continue;
      if (!deleted) {
        await db.upsertTrack(SonaTrack(
          id: trackId,
          sourceType: trackId.startsWith('local_') ? TrackSourceType.local : TrackSourceType.online,
          title: (f['title'] as String?) ?? 'Track',
          artist: (f['artist'] as String?) ?? 'Unknown Artist',
          album: (f['album'] as String?) ?? 'Album',
          durationMs: (f['duration_ms'] as num?)?.toInt() ?? 0,
          format: (f['format'] as String?) ?? 'OPUS',
          artworkUrl: f['artwork_url'] as String?,
          isFavorite: true,
        ));
      }
      await db.setFavorite(trackId, !deleted);
    }

    final remotePlaylists = data['playlists'] as List? ?? const [];
    for (final pl in remotePlaylists.whereType<Map<String, dynamic>>()) {
      final id = pl['id'] as String?;
      final name = pl['name'] as String?;
      if (id != null && name != null && pl['deleted_at'] == null) {
        await db.createPlaylist(id, name);
      }
    }

    final serverTime = DateTime.tryParse(data['server_time'] as String? ?? '') ?? DateTime.now();
    await db.setSetting(_kLastSyncKey, serverTime.toIso8601String());

    return current.copyWith(
      isAuthenticated: true,
      isSyncing: false,
      lastSyncedAt: serverTime,
      devices: _parseDevices(data['devices'] as List? ?? const []),
    );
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
