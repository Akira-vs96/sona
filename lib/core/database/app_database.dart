import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sona/core/models/sona_models.dart';

/// Fast, offline-first SQLite database with WAL mode and indexed queries.
/// Uses Drift's raw SQLite executor in a background isolate to avoid codegen drift
/// while preserving full type safety and zero main-thread I/O.
class SonaDatabase {
  SonaDatabase(this._executor);

  final QueryExecutor _executor;
  late final _SonaDriftDb _db = _SonaDriftDb(_executor);

  static Future<SonaDatabase> openPersistent({String? customPath}) async {
    final String dbPath;
    if (customPath != null && customPath.isNotEmpty) {
      dbPath = customPath;
    } else {
      final dir = await getApplicationSupportDirectory();
      await dir.create(recursive: true);
      dbPath = p.join(dir.path, 'sona.sqlite');
    }
    final executor = NativeDatabase.createInBackground(
      File(dbPath),
      setup: (rawDb) {
        rawDb.execute('PRAGMA journal_mode = WAL;');
        rawDb.execute('PRAGMA synchronous = NORMAL;');
        rawDb.execute('PRAGMA cache_size = -8000;');
        rawDb.execute('PRAGMA temp_store = MEMORY;');
        rawDb.execute('PRAGMA foreign_keys = ON;');
      },
    );
    final db = SonaDatabase(executor);
    await db.initSchema();
    return db;
  }

  static Future<SonaDatabase> openInMemory() async {
    final executor = NativeDatabase.memory(
      setup: (rawDb) {
        rawDb.execute('PRAGMA foreign_keys = ON;');
      },
    );
    final db = SonaDatabase(executor);
    await db.initSchema();
    return db;
  }

  Future<void> initSchema() async {
    await _db.customStatement('''
      CREATE TABLE IF NOT EXISTS tracks (
        id TEXT PRIMARY KEY,
        source_type TEXT NOT NULL,
        title TEXT NOT NULL,
        artist TEXT NOT NULL,
        album TEXT NOT NULL,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        format TEXT NOT NULL DEFAULT 'OPUS',
        sample_rate INTEGER,
        bit_depth INTEGER,
        bitrate_kbps INTEGER,
        artwork_url TEXT,
        local_path TEXT,
        cached_path TEXT,
        is_downloaded INTEGER NOT NULL DEFAULT 0,
        is_favorite INTEGER NOT NULL DEFAULT 0,
        waveform_json TEXT,
        file_size_bytes INTEGER NOT NULL DEFAULT 0,
        added_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        deleted_at INTEGER,
        cloud_synced INTEGER NOT NULL DEFAULT 0,
        cloud_sha256 TEXT,
        cloud_size_bytes INTEGER NOT NULL DEFAULT 0,
        cloud_artwork_url TEXT,
        matched_online_id TEXT
      );
    ''');
    // Safe additive migrations for existing v0.1-v0.4 SQLite databases
    final colRows = await _db.customSelect('PRAGMA table_info(tracks)').get();
    final cols = colRows.map((r) => r.read<String>('name')).toSet();
    if (!cols.contains('cloud_synced')) {
      await _db.customStatement('ALTER TABLE tracks ADD COLUMN cloud_synced INTEGER NOT NULL DEFAULT 0;');
    }
    if (!cols.contains('cloud_sha256')) {
      await _db.customStatement('ALTER TABLE tracks ADD COLUMN cloud_sha256 TEXT;');
    }
    if (!cols.contains('cloud_size_bytes')) {
      await _db.customStatement('ALTER TABLE tracks ADD COLUMN cloud_size_bytes INTEGER NOT NULL DEFAULT 0;');
    }
    if (!cols.contains('cloud_artwork_url')) {
      await _db.customStatement('ALTER TABLE tracks ADD COLUMN cloud_artwork_url TEXT;');
    }
    if (!cols.contains('matched_online_id')) {
      await _db.customStatement('ALTER TABLE tracks ADD COLUMN matched_online_id TEXT;');
    }
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_tracks_title ON tracks(title);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_tracks_artist ON tracks(artist);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_tracks_album ON tracks(album);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_tracks_downloaded ON tracks(is_downloaded);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_tracks_favorite ON tracks(is_favorite);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_tracks_updated ON tracks(updated_at);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_tracks_cloud_synced ON tracks(cloud_synced);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_tracks_deleted_at ON tracks(deleted_at);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_tracks_added_at ON tracks(added_at);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_tracks_local_path ON tracks(local_path);');

    await _db.customStatement('''
      CREATE TABLE IF NOT EXISTS playlists (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        updated_at INTEGER NOT NULL,
        deleted_at INTEGER
      );
    ''');
    await _db.customStatement('''
      CREATE TABLE IF NOT EXISTS playlist_tracks (
        playlist_id TEXT NOT NULL,
        track_id TEXT NOT NULL,
        position INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL,
        deleted_at INTEGER,
        PRIMARY KEY (playlist_id, track_id)
      );
    ''');
    await _db.customStatement('''
      CREATE TABLE IF NOT EXISTS play_history (
        id TEXT PRIMARY KEY,
        track_id TEXT NOT NULL,
        played_at INTEGER NOT NULL,
        position_ms INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL,
        deleted_at INTEGER
      );
    ''');
    final histCols = (await _db.customSelect('PRAGMA table_info(play_history)').get())
        .map((r) => r.read<String>('name'))
        .toSet();
    if (!histCols.contains('deleted_at')) {
      await _db.customStatement('ALTER TABLE play_history ADD COLUMN deleted_at INTEGER;');
    }
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_history_played ON play_history(played_at DESC);');

    await _db.customStatement('''
      CREATE TABLE IF NOT EXISTS local_folders (
        path TEXT PRIMARY KEY,
        track_count INTEGER NOT NULL DEFAULT 0,
        last_scanned_at INTEGER
      );
    ''');
    await _db.customStatement('''
      CREATE TABLE IF NOT EXISTS lyrics_cache (
        track_key TEXT PRIMARY KEY,
        synced_lrc TEXT,
        plain_lyrics TEXT,
        cached_at INTEGER NOT NULL
      );
    ''');
    await _db.customStatement('''
      CREATE TABLE IF NOT EXISTS kv_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      );
    ''');
    await _db.customStatement('''
      CREATE TABLE IF NOT EXISTS favorite_sync (
        track_id TEXT PRIMARY KEY,
        is_favorite INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        deleted_at INTEGER
      );
    ''');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_playlists_updated ON playlists(updated_at);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_playlist_tracks_track_id ON playlist_tracks(track_id);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_playlist_tracks_updated ON playlist_tracks(updated_at);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_play_history_track_id ON play_history(track_id);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_play_history_updated ON play_history(updated_at);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_favorite_sync_updated ON favorite_sync(updated_at);');
    await _db.customStatement('CREATE INDEX IF NOT EXISTS idx_kv_settings_updated ON kv_settings(updated_at);');
  }

  /// Runs [action] inside a single SQLite transaction for batched sync/bulk writes.
  Future<T> runInTransaction<T>(Future<T> Function() action) => _db.transaction(action);

  /// Returns a monotonic local sync timestamp safe against backward clock skew:
  /// `max(DateTime.now().millisecondsSinceEpoch, lastServerTimeMs + 1)`.
  Future<int> nextSyncTimestampMs() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final raw = await getSetting('last_server_time_ms');
    final lastServer = int.tryParse(raw ?? '') ?? 0;
    final next = now > lastServer ? now : lastServer + 1;
    return next;
  }

  SonaTrack _rowToTrack(QueryRow r) {
    final sourceStr = r.read<String>('source_type');
    return SonaTrack(
      id: r.read<String>('id'),
      sourceType: sourceStr == 'local' ? TrackSourceType.local : TrackSourceType.online,
      title: r.read<String>('title'),
      artist: r.read<String>('artist'),
      album: r.read<String>('album'),
      durationMs: r.read<int>('duration_ms'),
      format: r.read<String>('format'),
      sampleRate: r.readNullable<int>('sample_rate'),
      bitDepth: r.readNullable<int>('bit_depth'),
      bitrateKbps: r.readNullable<int>('bitrate_kbps'),
      artworkUrl: r.readNullable<String>('artwork_url'),
      localPath: r.readNullable<String>('local_path'),
      cachedPath: r.readNullable<String>('cached_path'),
      isDownloaded: r.read<int>('is_downloaded') == 1,
      isFavorite: r.read<int>('is_favorite') == 1,
      waveform: SonaTrack.parseWaveformJson(r.readNullable<String>('waveform_json')),
      fileSizeBytes: r.read<int>('file_size_bytes'),
      addedAt: DateTime.fromMillisecondsSinceEpoch(r.read<int>('added_at')),
      cloudSynced: r.read<int>('cloud_synced') == 1,
      cloudSha256: r.readNullable<String>('cloud_sha256'),
      cloudSizeBytes: r.read<int>('cloud_size_bytes'),
      cloudArtworkUrl: r.readNullable<String>('cloud_artwork_url'),
      matchedOnlineId: r.readNullable<String>('matched_online_id'),
    );
  }

  Future<void> upsertTrack(SonaTrack t) async {
    await upsertTracksBatch([t]);
  }

  static final RegExp _durationRegex = RegExp(r'^\d{1,2}:\d{2}(?::\d{2})?$');

  static bool isDurationString(String s) => _durationRegex.hasMatch(s.trim());

  static bool _isPlaceholderTitle(String s) {
    final t = s.trim();
    return t.isEmpty || t == 'Track';
  }

  static bool _isPlaceholderArtist(String s) {
    final t = s.trim();
    return t.isEmpty || t == 'Unknown Artist' || isDurationString(t);
  }

  static bool _isPlaceholderAlbum(String s) {
    final t = s.trim();
    return t.isEmpty || t == 'Album';
  }

  Future<void> upsertTracksBatch(List<SonaTrack> tracks) async {
    if (tracks.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.transaction(() async {
      for (final t in tracks) {
        final added = (t.addedAt ?? DateTime.now()).millisecondsSinceEpoch;
        final wfJson = t.waveform.isNotEmpty ? jsonEncode(t.waveform) : null;
        await _db.customStatement(
          '''
          INSERT INTO tracks (
            id, source_type, title, artist, album, duration_ms, format,
            sample_rate, bit_depth, bitrate_kbps, artwork_url, local_path,
            cached_path, is_downloaded, is_favorite, waveform_json,
            file_size_bytes, added_at, updated_at, deleted_at,
            cloud_synced, cloud_sha256, cloud_size_bytes, cloud_artwork_url, matched_online_id
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, ?, ?, ?, ?)
          ON CONFLICT(id) DO UPDATE SET
            title = CASE
              WHEN excluded.title != '' AND excluded.title != 'Track' THEN excluded.title
              WHEN tracks.title = '' OR tracks.title = 'Track' THEN excluded.title
              ELSE tracks.title
            END,
            artist = CASE
              WHEN excluded.artist != '' AND excluded.artist != 'Unknown Artist' THEN excluded.artist
              WHEN tracks.artist = '' OR tracks.artist = 'Unknown Artist' THEN excluded.artist
              ELSE tracks.artist
            END,
            album = CASE
              WHEN excluded.album != '' AND excluded.album != 'Album' THEN excluded.album
              WHEN tracks.album = '' OR tracks.album = 'Album' THEN excluded.album
              ELSE tracks.album
            END,
            duration_ms = CASE WHEN excluded.duration_ms > 0 THEN excluded.duration_ms ELSE tracks.duration_ms END,
            format = excluded.format,
            sample_rate = COALESCE(excluded.sample_rate, tracks.sample_rate),
            bit_depth = COALESCE(excluded.bit_depth, tracks.bit_depth),
            bitrate_kbps = COALESCE(excluded.bitrate_kbps, tracks.bitrate_kbps),
            artwork_url = COALESCE(excluded.artwork_url, tracks.artwork_url),
            local_path = COALESCE(excluded.local_path, tracks.local_path),
            cached_path = COALESCE(excluded.cached_path, tracks.cached_path),
            is_downloaded = MAX(tracks.is_downloaded, excluded.is_downloaded),
            waveform_json = COALESCE(excluded.waveform_json, tracks.waveform_json),
            file_size_bytes = CASE WHEN excluded.file_size_bytes > 0 THEN excluded.file_size_bytes ELSE tracks.file_size_bytes END,
            cloud_synced = MAX(tracks.cloud_synced, excluded.cloud_synced),
            cloud_sha256 = COALESCE(excluded.cloud_sha256, tracks.cloud_sha256),
            cloud_size_bytes = CASE WHEN excluded.cloud_size_bytes > 0 THEN excluded.cloud_size_bytes ELSE tracks.cloud_size_bytes END,
            cloud_artwork_url = COALESCE(excluded.cloud_artwork_url, tracks.cloud_artwork_url),
            matched_online_id = COALESCE(excluded.matched_online_id, tracks.matched_online_id),
            updated_at = excluded.updated_at,
            deleted_at = NULL
          ''',
          [
            t.id,
            t.sourceType == TrackSourceType.local ? 'local' : 'online',
            t.title,
            isDurationString(t.artist) ? 'Unknown Artist' : t.artist,
            t.album,
            t.durationMs,
            t.format,
            t.sampleRate,
            t.bitDepth,
            t.bitrateKbps,
            t.artworkUrl,
            t.localPath,
            t.cachedPath,
            t.isDownloaded ? 1 : 0,
            t.isFavorite ? 1 : 0,
            wfJson,
            t.fileSizeBytes,
            added,
            now,
            t.cloudSynced ? 1 : 0,
            t.cloudSha256,
            t.cloudSizeBytes,
            t.cloudArtworkUrl,
            t.matchedOnlineId,
          ],
        );
      }
    });
  }

  Future<List<SonaTrack>> getAllTracks({int limit = 2000, int offset = 0}) async {
    final rows = await _db.customSelect(
      'SELECT * FROM tracks WHERE deleted_at IS NULL ORDER BY added_at DESC LIMIT ? OFFSET ?',
      variables: [Variable.withInt(limit), Variable.withInt(offset)],
    ).get();
    return rows.map(_rowToTrack).toList(growable: false);
  }

  Future<int> getTotalTrackCount() async {
    final row = await _db.customSelect(
      'SELECT COUNT(*) AS cnt FROM tracks WHERE deleted_at IS NULL',
    ).getSingle();
    return row.read<int>('cnt');
  }

  Future<List<SonaTrack>> getDownloadedTracks() async {
    final rows = await _db.customSelect(
      "SELECT * FROM tracks WHERE deleted_at IS NULL AND (is_downloaded = 1 OR (local_path IS NOT NULL AND local_path != '')) ORDER BY added_at DESC",
    ).get();
    return rows.map(_rowToTrack).toList(growable: false);
  }

  Future<List<SonaTrack>> getFavoriteTracks() async {
    final rows = await _db.customSelect(
      'SELECT * FROM tracks WHERE deleted_at IS NULL AND is_favorite = 1 ORDER BY updated_at DESC',
    ).get();
    return rows.map(_rowToTrack).toList(growable: false);
  }

  Future<List<SonaTrack>> searchLocalTracks(String query, {SourceFilter filter = SourceFilter.all}) async {
    final q = '%${query.trim()}%';
    String filterSql = '';
    if (filter == SourceFilter.offline) {
      filterSql = "AND (is_downloaded = 1 OR source_type = 'local')";
    } else if (filter == SourceFilter.local) {
      filterSql = "AND source_type = 'local'";
    } else if (filter == SourceFilter.online) {
      filterSql = "AND source_type = 'online'";
    }
    final rows = await _db.customSelect(
      '''
      SELECT * FROM tracks
      WHERE deleted_at IS NULL
      $filterSql
      AND (title LIKE ? OR artist LIKE ? OR album LIKE ?)
      ORDER BY is_favorite DESC, added_at DESC
      LIMIT 200
      ''',
      variables: [
        Variable.withString(q),
        Variable.withString(q),
        Variable.withString(q),
      ],
    ).get();
    return rows.map(_rowToTrack).toList(growable: false);
  }

  Future<void> setFavorite(String trackId, bool favorite) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final deletedAt = favorite ? null : now;
    await _db.transaction(() async {
      await _db.customStatement(
        'UPDATE tracks SET is_favorite = ?, updated_at = ? WHERE id = ?',
        [favorite ? 1 : 0, now, trackId],
      );
      await _db.customStatement(
        '''
        INSERT INTO favorite_sync (track_id, is_favorite, updated_at, deleted_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(track_id) DO UPDATE SET
          is_favorite = excluded.is_favorite,
          updated_at = excluded.updated_at,
          deleted_at = excluded.deleted_at
        ''',
        [trackId, favorite ? 1 : 0, now, deletedAt],
      );
    });
  }

  Future<List<Map<String, dynamic>>> getFavoritesForSync({int? sinceMs}) async {
    final hasSince = sinceMs != null && sinceMs > 0;
    final rows = await _db.customSelect(
      hasSince
          ? '''
            SELECT fs.track_id, fs.is_favorite, fs.updated_at, fs.deleted_at,
                   t.title, t.artist, t.album, t.duration_ms, t.format, t.artwork_url, t.cloud_artwork_url
            FROM favorite_sync fs
            LEFT JOIN tracks t ON t.id = fs.track_id
            WHERE fs.updated_at > ?
            '''
          : '''
            SELECT fs.track_id, fs.is_favorite, fs.updated_at, fs.deleted_at,
                   t.title, t.artist, t.album, t.duration_ms, t.format, t.artwork_url, t.cloud_artwork_url
            FROM favorite_sync fs
            LEFT JOIN tracks t ON t.id = fs.track_id
            ''',
      variables: hasSince ? [Variable.withInt(sinceMs)] : const [],
    ).get();

    return rows.map((r) {
      final updatedAtMs = r.read<int>('updated_at');
      final deletedAtMs = r.readNullable<int>('deleted_at');
      final safeArt = SonaTrack.sanitizeRemoteArtworkUrl(
        r.readNullable<String>('artwork_url'),
        cloudArtworkUrl: r.readNullable<String>('cloud_artwork_url'),
      );
      return <String, dynamic>{
        'track_id': r.read<String>('track_id'),
        'title': r.readNullable<String>('title') ?? '',
        'artist': r.readNullable<String>('artist') ?? '',
        'album': r.readNullable<String>('album') ?? '',
        'duration_ms': r.readNullable<int>('duration_ms') ?? 0,
        'format': r.readNullable<String>('format') ?? 'OPUS',
        'artwork_url': safeArt,
        'updated_at': DateTime.fromMillisecondsSinceEpoch(updatedAtMs, isUtc: true).toIso8601String(),
        'deleted_at': deletedAtMs != null
            ? DateTime.fromMillisecondsSinceEpoch(deletedAtMs, isUtc: true).toIso8601String()
            : null,
      };
    }).toList(growable: false);
  }

  Future<void> applyRemoteFavorite({
    required String trackId,
    required String title,
    required String artist,
    required String album,
    required int durationMs,
    required String format,
    String? artworkUrl,
    required int updatedAtMs,
    int? deletedAtMs,
  }) async {
    await _db.transaction(() async {
      final existing = await _db.customSelect(
        'SELECT updated_at FROM favorite_sync WHERE track_id = ?',
        variables: [Variable.withString(trackId)],
      ).getSingleOrNull();
      final localUpdated = existing?.read<int>('updated_at') ?? -1;
      if (updatedAtMs < localUpdated) return;

      final isFav = deletedAtMs == null;
      if (isFav) {
        final safeArt = SonaTrack.sanitizeRemoteArtworkUrl(artworkUrl);
        final incomingTitle = _isPlaceholderTitle(title) ? '' : title.trim();
        final incomingArtist = _isPlaceholderArtist(artist) ? '' : artist.trim();
        final incomingAlbum = _isPlaceholderAlbum(album) ? '' : album.trim();
        await _db.customStatement(
          '''
          INSERT INTO tracks (
            id, source_type, title, artist, album, duration_ms, format,
            artwork_url, is_downloaded, is_favorite, file_size_bytes, added_at, updated_at, deleted_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, 1, 0, ?, ?, NULL)
          ON CONFLICT(id) DO UPDATE SET
            is_favorite = 1,
            title = CASE
              WHEN (tracks.title = '' OR tracks.title = 'Track') AND ? != '' THEN ?
              ELSE tracks.title
            END,
            artist = CASE
              WHEN (tracks.artist = '' OR tracks.artist = 'Unknown Artist') AND ? != '' THEN ?
              ELSE tracks.artist
            END,
            album = CASE
              WHEN (tracks.album = '' OR tracks.album = 'Album') AND ? != '' THEN ?
              ELSE tracks.album
            END,
            duration_ms = CASE WHEN tracks.duration_ms = 0 AND excluded.duration_ms > 0 THEN excluded.duration_ms ELSE tracks.duration_ms END,
            artwork_url = CASE
              WHEN ? IS NOT NULL AND (
                tracks.artwork_url IS NULL OR tracks.artwork_url = '' OR
                tracks.artwork_url LIKE 'file://%' OR tracks.artwork_url LIKE '/%' OR
                substr(tracks.artwork_url, 2, 2) = ':\\' OR substr(tracks.artwork_url, 2, 2) = ':/'
              ) THEN ?
              ELSE tracks.artwork_url
            END,
            updated_at = excluded.updated_at,
            deleted_at = NULL
          ''',
          [
            trackId,
            trackId.startsWith('local_') ? 'local' : 'online',
            incomingTitle.isEmpty ? 'Track' : incomingTitle,
            incomingArtist.isEmpty ? 'Unknown Artist' : incomingArtist,
            incomingAlbum.isEmpty ? 'Album' : incomingAlbum,
            durationMs,
            format.isEmpty ? 'OPUS' : format,
            safeArt,
            updatedAtMs,
            updatedAtMs,
            incomingTitle,
            incomingTitle,
            incomingArtist,
            incomingArtist,
            incomingAlbum,
            incomingAlbum,
            safeArt,
            safeArt,
          ],
        );
      } else {
        await _db.customStatement(
          'UPDATE tracks SET is_favorite = 0, updated_at = ? WHERE id = ?',
          [updatedAtMs, trackId],
        );
      }

      await _db.customStatement(
        '''
        INSERT INTO favorite_sync (track_id, is_favorite, updated_at, deleted_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(track_id) DO UPDATE SET
          is_favorite = excluded.is_favorite,
          updated_at = excluded.updated_at,
          deleted_at = excluded.deleted_at
        WHERE excluded.updated_at >= favorite_sync.updated_at
        ''',
        [trackId, isFav ? 1 : 0, updatedAtMs, deletedAtMs],
      );
    });
  }

  Future<List<Map<String, dynamic>>> getPlaylistsForSync({int? sinceMs}) async {
    final hasSince = sinceMs != null && sinceMs > 0;
    final rows = await _db.customSelect(
      hasSince
          ? 'SELECT id, name, updated_at, deleted_at FROM playlists WHERE updated_at > ?'
          : 'SELECT id, name, updated_at, deleted_at FROM playlists',
      variables: hasSince ? [Variable.withInt(sinceMs)] : const [],
    ).get();
    return rows.map((r) {
      final updatedAtMs = r.read<int>('updated_at');
      final deletedAtMs = r.readNullable<int>('deleted_at');
      return <String, dynamic>{
        'id': r.read<String>('id'),
        'name': r.read<String>('name'),
        'updated_at': DateTime.fromMillisecondsSinceEpoch(updatedAtMs, isUtc: true).toIso8601String(),
        'deleted_at': deletedAtMs != null
            ? DateTime.fromMillisecondsSinceEpoch(deletedAtMs, isUtc: true).toIso8601String()
            : null,
      };
    }).toList(growable: false);
  }

  Future<void> applyRemotePlaylist({
    required String id,
    required String name,
    required int updatedAtMs,
    int? deletedAtMs,
  }) async {
    await _db.customStatement(
      '''
      INSERT INTO playlists (id, name, updated_at, deleted_at)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        name = excluded.name,
        updated_at = excluded.updated_at,
        deleted_at = excluded.deleted_at
      WHERE excluded.updated_at >= playlists.updated_at
      ''',
      [id, name, updatedAtMs, deletedAtMs],
    );
  }

  Future<List<Map<String, dynamic>>> getPlaylistTracksForSync({int? sinceMs}) async {
    final hasSince = sinceMs != null && sinceMs > 0;
    final rows = await _db.customSelect(
      hasSince
          ? '''
            SELECT pt.playlist_id, pt.track_id, pt.position, pt.updated_at, pt.deleted_at,
                   t.title, t.artist, t.album, t.duration_ms, t.artwork_url, t.cloud_artwork_url, t.source_type, t.format
            FROM playlist_tracks pt
            LEFT JOIN tracks t ON t.id = pt.track_id
            WHERE pt.updated_at > ?
            '''
          : '''
            SELECT pt.playlist_id, pt.track_id, pt.position, pt.updated_at, pt.deleted_at,
                   t.title, t.artist, t.album, t.duration_ms, t.artwork_url, t.cloud_artwork_url, t.source_type, t.format
            FROM playlist_tracks pt
            LEFT JOIN tracks t ON t.id = pt.track_id
            ''',
      variables: hasSince ? [Variable.withInt(sinceMs)] : const [],
    ).get();
    return rows.map((r) {
      final updatedAtMs = r.read<int>('updated_at');
      final deletedAtMs = r.readNullable<int>('deleted_at');
      final trackId = r.read<String>('track_id');
      final safeArt = SonaTrack.sanitizeRemoteArtworkUrl(
        r.readNullable<String>('artwork_url'),
        cloudArtworkUrl: r.readNullable<String>('cloud_artwork_url'),
      );
      return <String, dynamic>{
        'playlist_id': r.read<String>('playlist_id'),
        'track_id': trackId,
        'position': r.read<int>('position'),
        'title': r.readNullable<String>('title') ?? '',
        'artist': r.readNullable<String>('artist') ?? '',
        'album': r.readNullable<String>('album') ?? '',
        'duration_ms': r.readNullable<int>('duration_ms') ?? 0,
        'artwork_url': safeArt,
        'source_type': r.readNullable<String>('source_type') ?? (trackId.startsWith('local_') ? 'local' : 'online'),
        'format': r.readNullable<String>('format') ?? 'OPUS',
        'updated_at': DateTime.fromMillisecondsSinceEpoch(updatedAtMs, isUtc: true).toIso8601String(),
        'deleted_at': deletedAtMs != null
            ? DateTime.fromMillisecondsSinceEpoch(deletedAtMs, isUtc: true).toIso8601String()
            : null,
      };
    }).toList(growable: false);
  }

  Future<void> _ensureRemoteTrackStub({
    required String trackId,
    required String title,
    required String artist,
    required String album,
    required int durationMs,
    String? artworkUrl,
    required String sourceType,
    required String format,
    required int updatedAtMs,
  }) async {
    final incomingTitle = _isPlaceholderTitle(title) ? '' : title.trim();
    final incomingArtist = _isPlaceholderArtist(artist) ? '' : artist.trim();
    final incomingAlbum = _isPlaceholderAlbum(album) ? '' : album.trim();
    final safeArt = SonaTrack.sanitizeRemoteArtworkUrl(artworkUrl);
    if (incomingTitle.isEmpty && incomingArtist.isEmpty) {
      // Never create empty 'Track / Unknown Artist' stubs when metadata is absent.
      return;
    }
    final resolvedSource =
        sourceType.isNotEmpty ? sourceType : (trackId.startsWith('local_') ? 'local' : 'online');
    await _db.customStatement(
      '''
      INSERT INTO tracks (
        id, source_type, title, artist, album, duration_ms, format,
        artwork_url, is_downloaded, is_favorite, file_size_bytes, added_at, updated_at, deleted_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, 0, 0, ?, ?, NULL)
      ON CONFLICT(id) DO UPDATE SET
        title = CASE WHEN (tracks.title = '' OR tracks.title = 'Track') AND ? != '' THEN ? ELSE tracks.title END,
        artist = CASE WHEN (tracks.artist = '' OR tracks.artist = 'Unknown Artist') AND ? != '' THEN ? ELSE tracks.artist END,
        album = CASE WHEN (tracks.album = '' OR tracks.album = 'Album') AND ? != '' THEN ? ELSE tracks.album END,
        duration_ms = CASE WHEN tracks.duration_ms = 0 AND excluded.duration_ms > 0 THEN excluded.duration_ms ELSE tracks.duration_ms END,
        artwork_url = CASE
          WHEN ? IS NOT NULL AND (
            tracks.artwork_url IS NULL OR tracks.artwork_url = '' OR
            tracks.artwork_url LIKE 'file://%' OR tracks.artwork_url LIKE '/%' OR
            substr(tracks.artwork_url, 2, 2) = ':\\' OR substr(tracks.artwork_url, 2, 2) = ':/'
          ) THEN ?
          ELSE tracks.artwork_url
        END,
        format = CASE WHEN tracks.format = '' AND excluded.format != '' THEN excluded.format ELSE tracks.format END,
        deleted_at = CASE WHEN tracks.deleted_at IS NOT NULL AND tracks.deleted_at >= excluded.updated_at THEN tracks.deleted_at ELSE NULL END
      ''',
      [
        trackId,
        resolvedSource,
        incomingTitle.isEmpty ? 'Track' : incomingTitle,
        incomingArtist.isEmpty ? 'Unknown Artist' : incomingArtist,
        incomingAlbum.isEmpty ? 'Album' : incomingAlbum,
        durationMs,
        format.isEmpty ? 'OPUS' : format,
        safeArt,
        updatedAtMs,
        updatedAtMs,
        incomingTitle,
        incomingTitle,
        incomingArtist,
        incomingArtist,
        incomingAlbum,
        incomingAlbum,
        safeArt,
        safeArt,
      ],
    );
  }

  Future<void> applyRemotePlaylistTrack({
    required String playlistId,
    required String trackId,
    required int position,
    String title = '',
    String artist = '',
    String album = '',
    int durationMs = 0,
    String? artworkUrl,
    String sourceType = 'online',
    String format = 'OPUS',
    required int updatedAtMs,
    int? deletedAtMs,
  }) async {
    await _db.transaction(() async {
      if (deletedAtMs == null) {
        await _ensureRemoteTrackStub(
          trackId: trackId,
          title: title,
          artist: artist,
          album: album,
          durationMs: durationMs,
          artworkUrl: artworkUrl,
          sourceType: sourceType,
          format: format,
          updatedAtMs: updatedAtMs,
        );
      }
      await _db.customStatement(
        '''
        INSERT INTO playlist_tracks (playlist_id, track_id, position, updated_at, deleted_at)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(playlist_id, track_id) DO UPDATE SET
          position = excluded.position,
          updated_at = excluded.updated_at,
          deleted_at = excluded.deleted_at
        WHERE excluded.updated_at >= playlist_tracks.updated_at
        ''',
        [playlistId, trackId, position, updatedAtMs, deletedAtMs],
      );
    });
  }

  Future<List<Map<String, dynamic>>> getPlayHistoryForSync({int? sinceMs, int limit = 200}) async {
    final hasSince = sinceMs != null && sinceMs > 0;
    final rows = await _db.customSelect(
      hasSince
          ? '''
            SELECT ph.id, ph.track_id, ph.played_at, ph.position_ms, ph.updated_at, ph.deleted_at,
                   t.title, t.artist, t.album, t.duration_ms, t.artwork_url, t.cloud_artwork_url, t.source_type, t.format
            FROM play_history ph
            LEFT JOIN tracks t ON t.id = ph.track_id
            WHERE ph.updated_at > ?
            ORDER BY ph.played_at DESC LIMIT ?
            '''
          : '''
            SELECT ph.id, ph.track_id, ph.played_at, ph.position_ms, ph.updated_at, ph.deleted_at,
                   t.title, t.artist, t.album, t.duration_ms, t.artwork_url, t.cloud_artwork_url, t.source_type, t.format
            FROM play_history ph
            LEFT JOIN tracks t ON t.id = ph.track_id
            ORDER BY ph.played_at DESC LIMIT ?
            ''',
      variables: hasSince ? [Variable.withInt(sinceMs), Variable.withInt(limit)] : [Variable.withInt(limit)],
    ).get();
    return rows.map((r) {
      final playedAtMs = r.read<int>('played_at');
      final updatedAtMs = r.read<int>('updated_at');
      final deletedAtMs = r.readNullable<int>('deleted_at');
      final trackId = r.read<String>('track_id');
      final safeArt = SonaTrack.sanitizeRemoteArtworkUrl(
        r.readNullable<String>('artwork_url'),
        cloudArtworkUrl: r.readNullable<String>('cloud_artwork_url'),
      );
      return <String, dynamic>{
        'id': r.read<String>('id'),
        'track_id': trackId,
        'played_at': DateTime.fromMillisecondsSinceEpoch(playedAtMs, isUtc: true).toIso8601String(),
        'position_ms': r.read<int>('position_ms'),
        'title': r.readNullable<String>('title') ?? '',
        'artist': r.readNullable<String>('artist') ?? '',
        'album': r.readNullable<String>('album') ?? '',
        'duration_ms': r.readNullable<int>('duration_ms') ?? 0,
        'artwork_url': safeArt,
        'source_type': r.readNullable<String>('source_type') ?? (trackId.startsWith('local_') ? 'local' : 'online'),
        'format': r.readNullable<String>('format') ?? 'OPUS',
        'updated_at': DateTime.fromMillisecondsSinceEpoch(updatedAtMs, isUtc: true).toIso8601String(),
        'deleted_at': deletedAtMs != null
            ? DateTime.fromMillisecondsSinceEpoch(deletedAtMs, isUtc: true).toIso8601String()
            : null,
      };
    }).toList(growable: false);
  }

  Future<void> applyRemotePlayHistory({
    required String id,
    required String trackId,
    required int playedAtMs,
    required int positionMs,
    String title = '',
    String artist = '',
    String album = '',
    int durationMs = 0,
    String? artworkUrl,
    String sourceType = 'online',
    String format = 'OPUS',
    required int updatedAtMs,
    int? deletedAtMs,
  }) async {
    if (deletedAtMs != null) {
      await _db.customStatement(
        'UPDATE play_history SET deleted_at = ?, updated_at = ? WHERE id = ? AND updated_at <= ?',
        [deletedAtMs, updatedAtMs, id, updatedAtMs],
      );
      return;
    }
    await _db.transaction(() async {
      if (!_isPlaceholderTitle(title) || !_isPlaceholderArtist(artist)) {
        await _ensureRemoteTrackStub(
          trackId: trackId,
          title: title,
          artist: artist,
          album: album,
          durationMs: durationMs,
          artworkUrl: artworkUrl,
          sourceType: sourceType,
          format: format,
          updatedAtMs: updatedAtMs,
        );
      }
      await _db.customStatement(
        '''
        INSERT INTO play_history (id, track_id, played_at, position_ms, updated_at, deleted_at)
        VALUES (?, ?, ?, ?, ?, NULL)
        ON CONFLICT(id) DO UPDATE SET
          played_at = excluded.played_at,
          position_ms = excluded.position_ms,
          updated_at = excluded.updated_at,
          deleted_at = NULL
        WHERE excluded.updated_at >= play_history.updated_at
        ''',
        [id, trackId, playedAtMs, positionMs, updatedAtMs],
      );
    });
  }

  Future<List<Map<String, dynamic>>> getSettingsWithTimestamps({int? sinceMs}) async {
    final hasSince = sinceMs != null && sinceMs > 0;
    final rows = await _db.customSelect(
      hasSince
          ? 'SELECT key, value, updated_at FROM kv_settings WHERE updated_at > ?'
          : 'SELECT key, value, updated_at FROM kv_settings',
      variables: hasSince ? [Variable.withInt(sinceMs)] : const [],
    ).get();
    return rows.map((r) {
      final updatedAtMs = r.read<int>('updated_at');
      return <String, dynamic>{
        'key': r.read<String>('key'),
        'value': r.read<String>('value'),
        'updated_at': DateTime.fromMillisecondsSinceEpoch(updatedAtMs, isUtc: true).toIso8601String(),
      };
    }).toList(growable: false);
  }

  Future<void> applyRemoteSetting(String key, String value, int updatedAtMs) async {
    await _db.customStatement(
      '''
      INSERT INTO kv_settings (key, value, updated_at)
      VALUES (?, ?, ?)
      ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
      WHERE excluded.updated_at >= kv_settings.updated_at
      ''',
      [key, value, updatedAtMs],
    );
  }

  Future<void> markDownloaded(String trackId, String cachedPath, int sizeBytes) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.customStatement(
      'UPDATE tracks SET cached_path = ?, is_downloaded = 1, file_size_bytes = ?, updated_at = ? WHERE id = ?',
      [cachedPath, sizeBytes, now, trackId],
    );
  }

  Future<void> clearCachedTrack(String trackId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.customStatement(
      "UPDATE tracks SET cached_path = NULL, is_downloaded = CASE WHEN local_path IS NOT NULL AND local_path != '' THEN 1 ELSE 0 END, updated_at = ? WHERE id = ?",
      [now, trackId],
    );
  }

  Future<void> markTrackCloudSynced({
    required String trackId,
    required String sha256,
    required int sizeBytes,
    String? cloudArtworkUrl,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.customStatement(
      '''
      UPDATE tracks SET
        cloud_synced = 1,
        cloud_sha256 = ?,
        cloud_size_bytes = ?,
        cloud_artwork_url = COALESCE(?, cloud_artwork_url),
        updated_at = ?
      WHERE id = ?
      ''',
      [sha256, sizeBytes, cloudArtworkUrl, now, trackId],
    );
  }

  /// Clears cloud metadata for [trackId]. Never deletes local files on disk;
  /// if the track exists ONLY in the cloud (no localPath and no cachedPath), it is soft-deleted locally.
  Future<void> clearTrackCloudSync(String trackId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.customStatement(
      '''
      UPDATE tracks SET
        cloud_synced = 0,
        cloud_sha256 = NULL,
        cloud_size_bytes = 0,
        cloud_artwork_url = NULL,
        deleted_at = CASE
          WHEN (local_path IS NULL OR local_path = '') AND (cached_path IS NULL OR cached_path = '')
          THEN ?
          ELSE deleted_at
        END,
        updated_at = ?
      WHERE id = ?
      ''',
      [now, now, trackId],
    );
  }

  Future<void> applyRemoteCloudTrack({
    required String trackId,
    required String sha256,
    required int sizeBytes,
    required String title,
    required String artist,
    required String album,
    required int durationMs,
    required String format,
    int? sampleRate,
    int? bitDepth,
    int? bitrateKbps,
    String? cloudArtworkUrl,
    required int updatedAtMs,
    int? deletedAtMs,
  }) async {
    if (deletedAtMs != null) {
      await _db.customStatement(
        '''
        UPDATE tracks
        SET cloud_synced = 0,
            cloud_sha256 = NULL,
            cloud_size_bytes = 0,
            cloud_artwork_url = NULL,
            updated_at = ?,
            deleted_at = CASE
              WHEN (local_path IS NULL OR local_path = '') AND (cached_path IS NULL OR cached_path = '') THEN ?
              ELSE deleted_at
            END
        WHERE id = ? AND updated_at <= ?
        ''',
        [updatedAtMs, deletedAtMs, trackId, updatedAtMs],
      );
      return;
    }
    final incomingTitle = _isPlaceholderTitle(title) ? '' : title.trim();
    final incomingArtist = _isPlaceholderArtist(artist) ? '' : artist.trim();
    final incomingAlbum = _isPlaceholderAlbum(album) ? '' : album.trim();
    final safeCloudArt = SonaTrack.sanitizeRemoteArtworkUrl(cloudArtworkUrl);
    await _db.customStatement(
      '''
      INSERT INTO tracks (
        id, source_type, title, artist, album, duration_ms, format,
        sample_rate, bit_depth, bitrate_kbps, artwork_url,
        is_downloaded, is_favorite, file_size_bytes, added_at, updated_at, deleted_at,
        cloud_synced, cloud_sha256, cloud_size_bytes, cloud_artwork_url
      ) VALUES (?, 'local', ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, ?, ?, ?, NULL, 1, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        title = CASE
          WHEN ? != '' AND (tracks.title = '' OR tracks.title = 'Track' OR excluded.updated_at >= tracks.updated_at) THEN ?
          ELSE tracks.title
        END,
        artist = CASE
          WHEN ? != '' AND (tracks.artist = '' OR tracks.artist = 'Unknown Artist' OR excluded.updated_at >= tracks.updated_at) THEN ?
          ELSE tracks.artist
        END,
        album = CASE
          WHEN ? != '' AND (tracks.album = '' OR tracks.album = 'Album' OR excluded.updated_at >= tracks.updated_at) THEN ?
          ELSE tracks.album
        END,
        duration_ms = CASE WHEN excluded.duration_ms > 0 AND (tracks.duration_ms = 0 OR excluded.updated_at >= tracks.updated_at) THEN excluded.duration_ms ELSE tracks.duration_ms END,
        format = CASE WHEN excluded.format != '' AND (tracks.format = '' OR excluded.updated_at >= tracks.updated_at) THEN excluded.format ELSE tracks.format END,
        sample_rate = COALESCE(excluded.sample_rate, tracks.sample_rate),
        bit_depth = COALESCE(excluded.bit_depth, tracks.bit_depth),
        bitrate_kbps = COALESCE(excluded.bitrate_kbps, tracks.bitrate_kbps),
        artwork_url = CASE
          WHEN tracks.artwork_url IS NULL OR tracks.artwork_url = '' THEN ?
          WHEN (tracks.local_path IS NULL OR tracks.local_path = '') AND (
            tracks.artwork_url LIKE 'file://%' OR tracks.artwork_url LIKE '/%' OR
            substr(tracks.artwork_url, 2, 2) = ':\\' OR substr(tracks.artwork_url, 2, 2) = ':/'
          ) THEN COALESCE(?, tracks.artwork_url)
          ELSE tracks.artwork_url
        END,
        file_size_bytes = CASE WHEN tracks.file_size_bytes > 0 THEN tracks.file_size_bytes ELSE excluded.file_size_bytes END,
        cloud_synced = 1,
        cloud_sha256 = excluded.cloud_sha256,
        cloud_size_bytes = excluded.cloud_size_bytes,
        cloud_artwork_url = COALESCE(?, tracks.cloud_artwork_url),
        updated_at = MAX(tracks.updated_at, excluded.updated_at),
        deleted_at = CASE WHEN tracks.deleted_at IS NOT NULL AND tracks.deleted_at >= excluded.updated_at THEN tracks.deleted_at ELSE NULL END
      ''',
      [
        trackId,
        incomingTitle.isEmpty ? 'Track' : incomingTitle,
        incomingArtist.isEmpty ? 'Unknown Artist' : incomingArtist,
        incomingAlbum.isEmpty ? 'Album' : incomingAlbum,
        durationMs,
        format.isEmpty ? 'AUDIO' : format,
        sampleRate,
        bitDepth,
        bitrateKbps,
        safeCloudArt,
        sizeBytes,
        updatedAtMs,
        updatedAtMs,
        sha256,
        sizeBytes,
        safeCloudArt,
        incomingTitle,
        incomingTitle,
        incomingArtist,
        incomingArtist,
        incomingAlbum,
        incomingAlbum,
        safeCloudArt,
        safeCloudArt,
        safeCloudArt,
      ],
    );
  }

  /// Persists a locally cached artwork file path for a track (e.g. before removing it from R2).
  Future<void> setLocalArtworkUrl(String trackId, String localPath) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final uri = localPath.startsWith('file://') ? localPath : 'file://$localPath';
    await _db.customStatement(
      'UPDATE tracks SET artwork_url = ?, updated_at = ? WHERE id = ?',
      [uri, now, trackId],
    );
  }

  /// Cloud-synced tracks that already have a local file or offline download on this device.
  Future<List<SonaTrack>> getReclaimableCloudTracks() async {
    final rows = await _db.customSelect(
      '''
      SELECT * FROM tracks
      WHERE deleted_at IS NULL AND cloud_synced = 1
        AND ((local_path IS NOT NULL AND local_path != '')
          OR (is_downloaded = 1 AND cached_path IS NOT NULL AND cached_path != ''))
      ORDER BY added_at DESC
      ''',
    ).get();
    return rows.map(_rowToTrack).toList(growable: false);
  }

  Future<List<SonaTrack>> getLocalTracksInFolder(String folderPath) async {
    var cleanPath = folderPath.trim();
    final sep = Platform.pathSeparator;
    while (cleanPath.length > 1 && cleanPath.endsWith(sep)) {
      cleanPath = cleanPath.substring(0, cleanPath.length - 1);
    }
    final prefix = cleanPath.endsWith(sep) ? cleanPath : '$cleanPath$sep';
    final rows = await _db.customSelect(
      '''
      SELECT * FROM tracks
      WHERE source_type = 'local' AND deleted_at IS NULL
        AND local_path IS NOT NULL AND local_path != ''
        AND (local_path = ? OR substr(local_path, 1, ?) = ?)
      ORDER BY title ASC
      ''',
      variables: [
        Variable.withString(cleanPath),
        Variable.withInt(prefix.length),
        Variable.withString(prefix),
      ],
    ).get();
    return rows.map(_rowToTrack).toList(growable: false);
  }

  Future<void> saveWaveform(String trackId, List<double> waveform) async {
    await _db.customStatement(
      'UPDATE tracks SET waveform_json = ? WHERE id = ?',
      [jsonEncode(waveform), trackId],
    );
  }

  Future<int> getCachedBytesTotal() async {
    final row = await _db.customSelect(
      "SELECT COALESCE(SUM(file_size_bytes), 0) AS total FROM tracks WHERE cached_path IS NOT NULL AND cached_path != '' AND is_downloaded = 1 AND deleted_at IS NULL",
    ).getSingle();
    return row.read<int>('total');
  }

  Future<void> recordPlay(String trackId, {int positionMs = 0}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = 'hist_${trackId}_$now';
    await _db.customStatement(
      'INSERT INTO play_history (id, track_id, played_at, position_ms, updated_at) VALUES (?, ?, ?, ?, ?)',
      [id, trackId, now, positionMs, now],
    );
  }

  Future<List<SonaTrack>> getRecentlyPlayed({int limit = 12}) async {
    final rows = await _db.customSelect(
      '''
      SELECT t.* FROM tracks t
      INNER JOIN (
        SELECT track_id, MAX(played_at) AS last_play
        FROM play_history
        WHERE deleted_at IS NULL
        GROUP BY track_id
      ) h ON h.track_id = t.id
      WHERE t.deleted_at IS NULL
        AND NOT (TRIM(t.title) IN ('', 'Track') AND TRIM(t.artist) IN ('', 'Unknown Artist'))
      ORDER BY h.last_play DESC
      LIMIT ?
      ''',
      variables: [Variable.withInt(limit)],
    ).get();
    return rows.map(_rowToTrack).toList(growable: false);
  }

  Future<void> removeFromPlayHistory(String trackId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.customStatement(
      'UPDATE play_history SET deleted_at = ?, updated_at = ? WHERE track_id = ? AND deleted_at IS NULL',
      [now, now, trackId],
    );
  }

  Future<void> restorePlayHistoryTrack(String trackId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.customStatement(
      'UPDATE play_history SET deleted_at = NULL, updated_at = ? WHERE track_id = ?',
      [now, trackId],
    );
  }

  Future<void> restoreTrackFromTombstone(String trackId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.transaction(() async {
      await _db.customStatement(
        'UPDATE tracks SET deleted_at = NULL, updated_at = ? WHERE id = ?',
        [now, trackId],
      );
      await _db.customStatement(
        'UPDATE playlist_tracks SET deleted_at = NULL, updated_at = ? WHERE track_id = ?',
        [now, trackId],
      );
      await _db.customStatement(
        'UPDATE play_history SET deleted_at = NULL, updated_at = ? WHERE track_id = ?',
        [now, trackId],
      );
    });
  }

  Future<void> setMatchedOnlineId(
    String trackId,
    String matchedOnlineId, {
    String? artworkUrl,
  }) async {
    final safeArt = SonaTrack.sanitizeRemoteArtworkUrl(artworkUrl);
    await _db.customStatement(
      '''
      UPDATE tracks SET
        matched_online_id = ?,
        artwork_url = CASE
          WHEN ? IS NOT NULL AND (
            artwork_url IS NULL OR artwork_url = '' OR
            artwork_url LIKE 'file://%' OR artwork_url LIKE '/%' OR
            substr(artwork_url, 2, 2) = ':\\' OR substr(artwork_url, 2, 2) = ':/'
          ) THEN ?
          ELSE artwork_url
        END
      WHERE id = ?
      ''',
      [matchedOnlineId, safeArt, safeArt, trackId],
    );
  }

  /// Repairs tracks where a duration string (e.g. "3:52") was erroneously stored as `artist`.
  Future<int> repairCorruptedArtists() async {
    final rows = await _db.customSelect(
      "SELECT id, artist FROM tracks WHERE artist GLOB '[0-9]*:[0-9][0-9]*'",
    ).get();
    var fixed = 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final r in rows) {
      final artist = r.read<String>('artist');
      if (isDurationString(artist)) {
        await _db.customStatement(
          "UPDATE tracks SET artist = 'Unknown Artist', updated_at = ? WHERE id = ?",
          [now, r.read<String>('id')],
        );
        fixed++;
      }
    }
    return fixed;
  }

  /// Minimal metadata rows for full library sync (`library_tracks` in D1).
  /// Never includes local disk paths or benchmark tracks.
  Future<List<Map<String, dynamic>>> getLibraryTracksForSync({
    int? sinceMs,
    int limit = 200,
    int offset = 0,
  }) async {
    final hasSince = sinceMs != null && sinceMs > 0;
    final rows = await _db.customSelect(
      hasSince
          ? '''
            SELECT id, source_type, title, artist, album, duration_ms,
                   artwork_url, cloud_artwork_url, format, added_at, updated_at, deleted_at
            FROM tracks
            WHERE updated_at > ?
              AND id NOT LIKE 'bench_%'
              AND artist != 'Sona Audio Lab'
              AND album != 'Benchmark Suite'
              AND title NOT LIKE 'Bench Track %'
            ORDER BY updated_at ASC
            LIMIT ? OFFSET ?
            '''
          : '''
            SELECT id, source_type, title, artist, album, duration_ms,
                   artwork_url, cloud_artwork_url, format, added_at, updated_at, deleted_at
            FROM tracks
            WHERE id NOT LIKE 'bench_%'
              AND artist != 'Sona Audio Lab'
              AND album != 'Benchmark Suite'
              AND title NOT LIKE 'Bench Track %'
            ORDER BY updated_at ASC
            LIMIT ? OFFSET ?
            ''',
      variables: hasSince
          ? [Variable.withInt(sinceMs), Variable.withInt(limit), Variable.withInt(offset)]
          : [Variable.withInt(limit), Variable.withInt(offset)],
    ).get();

    return rows.map((r) {
      final addedAtMs = r.read<int>('added_at');
      final updatedAtMs = r.read<int>('updated_at');
      final deletedAtMs = r.readNullable<int>('deleted_at');
      final rawArtist = r.read<String>('artist');
      final safeArt = SonaTrack.sanitizeRemoteArtworkUrl(
        r.readNullable<String>('artwork_url'),
        cloudArtworkUrl: r.readNullable<String>('cloud_artwork_url'),
      );
      return <String, dynamic>{
        'track_id': r.read<String>('id'),
        'source_type': r.read<String>('source_type'),
        'title': r.read<String>('title'),
        'artist': isDurationString(rawArtist) ? '' : rawArtist,
        'album': r.read<String>('album'),
        'duration_ms': r.read<int>('duration_ms'),
        'artwork_url': safeArt,
        'format': r.read<String>('format'),
        'added_at': DateTime.fromMillisecondsSinceEpoch(addedAtMs, isUtc: true).toIso8601String(),
        'updated_at': DateTime.fromMillisecondsSinceEpoch(updatedAtMs, isUtc: true).toIso8601String(),
        'deleted_at': deletedAtMs != null
            ? DateTime.fromMillisecondsSinceEpoch(deletedAtMs, isUtc: true).toIso8601String()
            : null,
      };
    }).toList(growable: false);
  }

  /// Applies a remote `library_tracks` metadata record using LWW (`updated_at`).
  /// Never deletes local files on disk and never overwrites valid metadata with placeholders.
  Future<void> applyRemoteLibraryTrack({
    required String trackId,
    required String sourceType,
    required String title,
    required String artist,
    required String album,
    required int durationMs,
    String? artworkUrl,
    required String format,
    required int addedAtMs,
    required int updatedAtMs,
    int? deletedAtMs,
  }) async {
    if (trackId.startsWith('bench_') ||
        artist == 'Sona Audio Lab' ||
        album == 'Benchmark Suite' ||
        title.startsWith('Bench Track ')) {
      return;
    }
    if (deletedAtMs != null) {
      await _db.transaction(() async {
        await _db.customStatement(
          'UPDATE tracks SET deleted_at = ?, updated_at = ?, is_favorite = 0 WHERE id = ? AND updated_at <= ?',
          [deletedAtMs, updatedAtMs, trackId, updatedAtMs],
        );
        final row = await _db.customSelect(
          'SELECT deleted_at FROM tracks WHERE id = ?',
          variables: [Variable.withString(trackId)],
        ).getSingleOrNull();
        if (row != null && row.read<int?>('deleted_at') != null) {
          await _db.customStatement(
            'UPDATE favorite_sync SET deleted_at = ?, updated_at = ? WHERE track_id = ? AND updated_at <= ?',
            [deletedAtMs, updatedAtMs, trackId, updatedAtMs],
          );
          await _db.customStatement(
            'UPDATE playlist_tracks SET deleted_at = ?, updated_at = ? WHERE track_id = ? AND updated_at <= ?',
            [deletedAtMs, updatedAtMs, trackId, updatedAtMs],
          );
          await _db.customStatement(
            'UPDATE play_history SET deleted_at = ?, updated_at = ? WHERE track_id = ? AND updated_at <= ?',
            [deletedAtMs, updatedAtMs, trackId, updatedAtMs],
          );
        }
      });
      return;
    }
    final incomingTitle = _isPlaceholderTitle(title) ? '' : title.trim();
    final incomingArtist = _isPlaceholderArtist(artist) ? '' : artist.trim();
    final incomingAlbum = _isPlaceholderAlbum(album) ? '' : album.trim();
    final safeArt = SonaTrack.sanitizeRemoteArtworkUrl(artworkUrl);
    if (incomingTitle.isEmpty && incomingArtist.isEmpty) return;

    final resolvedSource = sourceType == 'local' ? 'local' : 'online';
    await _db.customStatement(
      '''
      INSERT INTO tracks (
        id, source_type, title, artist, album, duration_ms, format,
        artwork_url, is_downloaded, is_favorite, file_size_bytes, added_at, updated_at, deleted_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, 0, 0, ?, ?, NULL)
      ON CONFLICT(id) DO UPDATE SET
        source_type = CASE
          WHEN tracks.local_path IS NOT NULL AND tracks.local_path != '' THEN tracks.source_type
          ELSE excluded.source_type
        END,
        title = CASE
          WHEN ? != '' AND (tracks.title = '' OR tracks.title = 'Track' OR excluded.updated_at >= tracks.updated_at) THEN ?
          ELSE tracks.title
        END,
        artist = CASE
          WHEN ? != '' AND (tracks.artist = '' OR tracks.artist = 'Unknown Artist' OR excluded.updated_at >= tracks.updated_at) THEN ?
          ELSE tracks.artist
        END,
        album = CASE
          WHEN ? != '' AND (tracks.album = '' OR tracks.album = 'Album' OR excluded.updated_at >= tracks.updated_at) THEN ?
          ELSE tracks.album
        END,
        duration_ms = CASE WHEN tracks.duration_ms = 0 AND excluded.duration_ms > 0 THEN excluded.duration_ms ELSE tracks.duration_ms END,
        artwork_url = CASE
          WHEN ? IS NOT NULL AND (
            tracks.artwork_url IS NULL OR tracks.artwork_url = '' OR
            tracks.artwork_url LIKE 'file://%' OR tracks.artwork_url LIKE '/%' OR
            substr(tracks.artwork_url, 2, 2) = ':\\' OR substr(tracks.artwork_url, 2, 2) = ':/'
          ) THEN ?
          ELSE tracks.artwork_url
        END,
        format = CASE WHEN tracks.format = '' AND excluded.format != '' THEN excluded.format ELSE tracks.format END,
        updated_at = MAX(tracks.updated_at, excluded.updated_at),
        deleted_at = CASE WHEN tracks.deleted_at IS NOT NULL AND tracks.deleted_at >= excluded.updated_at THEN tracks.deleted_at ELSE NULL END
      ''',
      [
        trackId,
        resolvedSource,
        incomingTitle.isEmpty ? 'Track' : incomingTitle,
        incomingArtist.isEmpty ? 'Unknown Artist' : incomingArtist,
        incomingAlbum.isEmpty ? 'Album' : incomingAlbum,
        durationMs,
        format.isEmpty ? 'OPUS' : format,
        safeArt,
        addedAtMs,
        updatedAtMs,
        incomingTitle,
        incomingTitle,
        incomingArtist,
        incomingArtist,
        incomingAlbum,
        incomingAlbum,
        safeArt,
        safeArt,
      ],
    );
  }

  /// Soft-deletes any leftover benchmark tracks (`Bench Track *`, `Sona Audio Lab`,
  /// `bench_*`, `Benchmark Suite`) so they never pollute a user's real library
  /// and tombstones propagate across synced devices.
  Future<int> purgeBenchmarkTracks() async {
    final rows = await _db.customSelect(
      '''
      SELECT id FROM tracks
      WHERE deleted_at IS NULL
        AND (
          id LIKE 'bench_%'
          OR artist = 'Sona Audio Lab'
          OR album = 'Benchmark Suite'
          OR title LIKE 'Bench Track %'
        )
      ''',
    ).get();
    final ids = rows.map((r) => r.read<String>('id')).toList(growable: false);
    if (ids.isEmpty) return 0;
    await softDeleteTracks(ids);
    return ids.length;
  }

  Future<int> cleanBrokenPlaceholderTracks() async {
    final rows = await _db.customSelect(
      '''
      SELECT id FROM tracks
      WHERE deleted_at IS NULL
        AND TRIM(title) IN ('', 'Track')
        AND TRIM(artist) IN ('', 'Unknown Artist')
      ''',
    ).get();
    final ids = rows.map((r) => r.read<String>('id')).toList(growable: false);
    if (ids.isEmpty) return 0;
    await softDeleteTracks(ids);
    return ids.length;
  }

  Future<void> clearPlayHistory() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.customStatement(
      'UPDATE play_history SET deleted_at = ?, updated_at = ? WHERE deleted_at IS NULL',
      [now, now],
    );
  }

  // Playlists
  Future<List<SonaPlaylist>> getPlaylists() async {
    final rows = await _db.customSelect(
      '''
      SELECT p.id, p.name, p.updated_at,
        (SELECT COUNT(*) FROM playlist_tracks pt WHERE pt.playlist_id = p.id AND pt.deleted_at IS NULL) AS track_count
      FROM playlists p
      WHERE p.deleted_at IS NULL
      ORDER BY p.updated_at DESC
      ''',
    ).get();
    return rows
        .map((r) => SonaPlaylist(
              id: r.read<String>('id'),
              name: r.read<String>('name'),
              trackCount: r.read<int>('track_count'),
              updatedAt: DateTime.fromMillisecondsSinceEpoch(r.read<int>('updated_at')),
            ))
        .toList(growable: false);
  }

  Future<void> createPlaylist(String id, String name) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.customStatement(
      'INSERT INTO playlists (id, name, updated_at, deleted_at) VALUES (?, ?, ?, NULL) ON CONFLICT(id) DO UPDATE SET name = excluded.name, updated_at = excluded.updated_at, deleted_at = NULL',
      [id, name, now],
    );
  }

  Future<void> addTracksToPlaylist(String playlistId, List<String> trackIds) async {
    if (trackIds.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.transaction(() async {
      final maxRow = await _db.customSelect(
        'SELECT COALESCE(MAX(position), -1) AS max_pos FROM playlist_tracks WHERE playlist_id = ? AND deleted_at IS NULL',
        variables: [Variable.withString(playlistId)],
      ).getSingle();
      var nextPos = maxRow.read<int>('max_pos') + 1;
      for (final trackId in trackIds) {
        await _db.customStatement(
          '''
          INSERT INTO playlist_tracks (playlist_id, track_id, position, updated_at, deleted_at)
          VALUES (?, ?, ?, ?, NULL)
          ON CONFLICT(playlist_id, track_id) DO UPDATE SET
            position = CASE WHEN playlist_tracks.deleted_at IS NULL THEN playlist_tracks.position ELSE excluded.position END,
            updated_at = excluded.updated_at,
            deleted_at = NULL
          ''',
          [playlistId, trackId, nextPos, now],
        );
        nextPos++;
      }
      await _db.customStatement(
        'UPDATE playlists SET updated_at = ? WHERE id = ?',
        [now, playlistId],
      );
    });
  }

  Future<void> renamePlaylist(String playlistId, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.customStatement(
      'UPDATE playlists SET name = ?, updated_at = ? WHERE id = ? AND deleted_at IS NULL',
      [trimmed, now, playlistId],
    );
  }

  Future<void> deletePlaylist(String playlistId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.transaction(() async {
      await _db.customStatement(
        'UPDATE playlists SET deleted_at = ?, updated_at = ? WHERE id = ?',
        [now, now, playlistId],
      );
      await _db.customStatement(
        'UPDATE playlist_tracks SET deleted_at = ?, updated_at = ? WHERE playlist_id = ? AND deleted_at IS NULL',
        [now, now, playlistId],
      );
    });
  }

  Future<void> removeTrackFromPlaylist(String playlistId, String trackId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.transaction(() async {
      await _db.customStatement(
        'UPDATE playlist_tracks SET deleted_at = ?, updated_at = ? WHERE playlist_id = ? AND track_id = ?',
        [now, now, playlistId, trackId],
      );
      await _db.customStatement(
        'UPDATE playlists SET updated_at = ? WHERE id = ?',
        [now, playlistId],
      );
    });
  }

  Future<void> softDeleteTrackFromLibrary(String trackId) async {
    await softDeleteTracks([trackId]);
  }

  Future<void> softDeleteTracks(List<String> trackIds) async {
    if (trackIds.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.transaction(() async {
      for (final id in trackIds) {
        await _db.customStatement(
          'UPDATE tracks SET deleted_at = ?, updated_at = ?, is_favorite = 0, is_downloaded = 0, cached_path = NULL WHERE id = ?',
          [now, now, id],
        );
        await _db.customStatement(
          '''
          INSERT INTO favorite_sync (track_id, is_favorite, updated_at, deleted_at)
          VALUES (?, 0, ?, ?)
          ON CONFLICT(track_id) DO UPDATE SET
            is_favorite = 0,
            updated_at = excluded.updated_at,
            deleted_at = excluded.deleted_at
          ''',
          [id, now, now],
        );
        await _db.customStatement(
          'UPDATE playlist_tracks SET deleted_at = ?, updated_at = ? WHERE track_id = ? AND deleted_at IS NULL',
          [now, now, id],
        );
        await _db.customStatement(
          'UPDATE play_history SET deleted_at = ?, updated_at = ? WHERE track_id = ? AND deleted_at IS NULL',
          [now, now, id],
        );
      }
    });
  }

  Future<List<SonaTrack>> getPlaylistTracks(String playlistId) async {
    final rows = await _db.customSelect(
      '''
      SELECT t.* FROM tracks t
      INNER JOIN playlist_tracks pt ON pt.track_id = t.id
      WHERE pt.playlist_id = ? AND pt.deleted_at IS NULL AND t.deleted_at IS NULL
      ORDER BY pt.position ASC
      ''',
      variables: [Variable.withString(playlistId)],
    ).get();
    return rows.map(_rowToTrack).toList(growable: false);
  }

  // Local folders
  Future<List<LocalFolderInfo>> getLocalFolders() async {
    final rows = await _db.customSelect('SELECT * FROM local_folders ORDER BY path ASC').get();
    return rows
        .map((r) => LocalFolderInfo(
              path: r.read<String>('path'),
              trackCount: r.read<int>('track_count'),
              lastScannedAt: r.readNullable<int>('last_scanned_at') != null
                  ? DateTime.fromMillisecondsSinceEpoch(r.read<int>('last_scanned_at'))
                  : null,
            ))
        .toList(growable: false);
  }

  Future<void> upsertLocalFolder(String path, int trackCount) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.customStatement(
      '''
      INSERT INTO local_folders (path, track_count, last_scanned_at)
      VALUES (?, ?, ?)
      ON CONFLICT(path) DO UPDATE SET track_count = excluded.track_count, last_scanned_at = excluded.last_scanned_at
      ''',
      [path, trackCount, now],
    );
  }

  Future<int> removeLocalFolder(String path) async {
    var cleanPath = path.trim();
    final sep = Platform.pathSeparator;
    while (cleanPath.length > 1 && cleanPath.endsWith(sep)) {
      cleanPath = cleanPath.substring(0, cleanPath.length - 1);
    }
    final prefix = cleanPath.endsWith(sep) ? cleanPath : '$cleanPath$sep';
    final now = DateTime.now().millisecondsSinceEpoch;
    return _db.transaction(() async {
      final rows = await _db.customSelect(
        '''
        SELECT id FROM tracks
        WHERE source_type = 'local' AND deleted_at IS NULL
          AND (local_path = ? OR substr(local_path, 1, ?) = ?)
        ''',
        variables: [
          Variable.withString(cleanPath),
          Variable.withInt(prefix.length),
          Variable.withString(prefix),
        ],
      ).get();
      final ids = rows.map((r) => r.read<String>('id')).toList();
      final count = ids.length;

      if (ids.isNotEmpty) {
        await _db.customStatement(
          '''
          UPDATE tracks
          SET deleted_at = ?, updated_at = ?, is_favorite = 0
          WHERE source_type = 'local' AND deleted_at IS NULL
            AND (local_path = ? OR substr(local_path, 1, ?) = ?)
          ''',
          [now, now, cleanPath, prefix.length, prefix],
        );
        for (final id in ids) {
          await _db.customStatement(
            'UPDATE favorite_sync SET deleted_at = ?, updated_at = ? WHERE track_id = ? AND deleted_at IS NULL',
            [now, now, id],
          );
          await _db.customStatement(
            'UPDATE playlist_tracks SET deleted_at = ?, updated_at = ? WHERE track_id = ? AND deleted_at IS NULL',
            [now, now, id],
          );
          await _db.customStatement(
            'UPDATE play_history SET deleted_at = ?, updated_at = ? WHERE track_id = ? AND deleted_at IS NULL',
            [now, now, id],
          );
        }
      }
      await _db.customStatement('DELETE FROM local_folders WHERE path = ?', [path]);
      if (cleanPath != path) {
        await _db.customStatement('DELETE FROM local_folders WHERE path = ?', [cleanPath]);
      }
      return count;
    });
  }

  /// Soft-deletes local tracks inside [folderPath] that are no longer present in [existingPaths].
  Future<int> pruneMissingLocalTracksInFolder(String folderPath, Set<String> existingPaths) async {
    var cleanPath = folderPath.trim();
    final sep = Platform.pathSeparator;
    while (cleanPath.length > 1 && cleanPath.endsWith(sep)) {
      cleanPath = cleanPath.substring(0, cleanPath.length - 1);
    }
    final prefix = cleanPath.endsWith(sep) ? cleanPath : '$cleanPath$sep';
    final normalizedExisting = existingPaths.map(p.normalize).toSet();
    final now = DateTime.now().millisecondsSinceEpoch;

    return _db.transaction(() async {
      final rows = await _db.customSelect(
        '''
        SELECT id, local_path FROM tracks
        WHERE source_type = 'local' AND deleted_at IS NULL
          AND (local_path = ? OR substr(local_path, 1, ?) = ?)
        ''',
        variables: [
          Variable.withString(cleanPath),
          Variable.withInt(prefix.length),
          Variable.withString(prefix),
        ],
      ).get();

      var pruned = 0;
      for (final r in rows) {
        final id = r.read<String>('id');
        final lp = r.readNullable<String>('local_path') ?? '';
        if (lp.isNotEmpty && !normalizedExisting.contains(p.normalize(lp))) {
          await _db.customStatement(
            'UPDATE tracks SET deleted_at = ?, updated_at = ? WHERE id = ?',
            [now, now, id],
          );
          pruned++;
        }
      }
      return pruned;
    });
  }

  // Lyrics cache
  Future<({String? syncedLrc, String? plainLyrics})?> getCachedLyrics(String trackKey) async {
    final row = await _db.customSelect(
      'SELECT synced_lrc, plain_lyrics FROM lyrics_cache WHERE track_key = ?',
      variables: [Variable.withString(trackKey)],
    ).getSingleOrNull();
    if (row == null) return null;
    return (
      syncedLrc: row.readNullable<String>('synced_lrc'),
      plainLyrics: row.readNullable<String>('plain_lyrics'),
    );
  }

  Future<void> saveLyricsCache(String trackKey, String? syncedLrc, String? plainLyrics) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.customStatement(
      '''
      INSERT INTO lyrics_cache (track_key, synced_lrc, plain_lyrics, cached_at)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(track_key) DO UPDATE SET
        synced_lrc = excluded.synced_lrc,
        plain_lyrics = excluded.plain_lyrics,
        cached_at = excluded.cached_at
      ''',
      [trackKey, syncedLrc, plainLyrics, now],
    );
  }

  // Settings
  Future<String?> getSetting(String key) async {
    final row = await _db.customSelect(
      'SELECT value FROM kv_settings WHERE key = ?',
      variables: [Variable.withString(key)],
    ).getSingleOrNull();
    return row?.read<String>('value');
  }

  Future<void> setSetting(String key, String value) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.customStatement(
      '''
      INSERT INTO kv_settings (key, value, updated_at)
      VALUES (?, ?, ?)
      ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
      ''',
      [key, value, now],
    );
  }

  Future<void> setSettingsBatch(Map<String, String> entries) async {
    if (entries.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.transaction(() async {
      for (final e in entries.entries) {
        await _db.customStatement(
          '''
          INSERT INTO kv_settings (key, value, updated_at)
          VALUES (?, ?, ?)
          ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
          ''',
          [e.key, e.value, now],
        );
      }
    });
  }

  Future<Map<String, String>> getAllSettings() async {
    final rows = await _db.customSelect('SELECT key, value FROM kv_settings').get();
    return {for (final r in rows) r.read<String>('key'): r.read<String>('value')};
  }

  Future<void> close() => _db.close();
}

class _SonaDriftDb extends GeneratedDatabase {
  _SonaDriftDb(super.e);

  @override
  int get schemaVersion => 1;

  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => const [];
}
