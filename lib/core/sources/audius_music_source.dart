import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/music_source.dart';

/// Open-API online music provider backed by Audius (320 kbps MP3, zero auth).
class AudiusMusicSource implements MusicSource {
  AudiusMusicSource({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 4),
              receiveTimeout: const Duration(seconds: 4),
            ));

  static const String _apiBase = 'https://api.audius.co/v1';
  static const String _appName = 'sona';

  final Dio _dio;

  @override
  String get id => 'audius';

  @override
  String get displayName => 'Audius';

  @override
  bool supportsTrack(SonaTrack track) =>
      track.sourceType == TrackSourceType.online && track.id.startsWith('au_');

  @override
  Future<SearchResults> search(String query, {int limit = 10}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const SearchResults();
    try {
      final resp = await _dio.get<String>(
        '$_apiBase/tracks/search',
        queryParameters: {'query': trimmed, 'app_name': _appName},
        options: Options(responseType: ResponseType.plain),
      );
      final body = resp.data;
      if (body == null || body.isEmpty) return const SearchResults();
      return SearchResults(tracks: parseAudiusSearchJson(body, limit));
    } catch (_) {
      return const SearchResults();
    }
  }

  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async {
    return (await resolveStream(track, quality))?.url;
  }

  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {}

  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) async {
    if (!supportsTrack(track)) return null;
    final rawId = track.id.substring(3).trim();
    if (rawId.isEmpty) return null;
    return ResolvedStream(
      url: '$_apiBase/tracks/$rawId/stream?app_name=$_appName',
      codec: 'MP3',
      bitrateKbps: 320,
      mimeType: 'audio/mpeg',
    );
  }

  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) async => const [];
}

/// Pure top-level parser for Audius `/v1/tracks/search` JSON responses.
List<SonaTrack> parseAudiusSearchJson(String rawJson, int limit) {
  final tracks = <SonaTrack>[];
  try {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) return tracks;
    final data = decoded['data'];
    if (data is! List) return tracks;

    for (final item in data.whereType<Map<String, dynamic>>()) {
      if (tracks.length >= limit) break;
      final id = item['id']?.toString() ?? '';
      final title = (item['title'] as String?)?.trim() ?? '';
      if (id.isEmpty || title.isEmpty) continue;

      final user = item['user'];
      final artist = user is Map<String, dynamic>
          ? ((user['name'] as String?)?.trim() ?? 'Unknown Artist')
          : 'Unknown Artist';
      final durationSec = (item['duration'] as num?)?.toInt() ?? 0;
      final artwork = item['artwork'];
      String? artworkUrl;
      if (artwork is Map<String, dynamic>) {
        artworkUrl = (artwork['480x480'] as String?) ?? (artwork['150x150'] as String?);
      }

      tracks.add(SonaTrack(
        id: 'au_$id',
        sourceType: TrackSourceType.online,
        title: title,
        artist: artist.isEmpty ? 'Unknown Artist' : artist,
        album: 'Audius',
        durationMs: durationSec > 0 ? durationSec * 1000 : 0,
        format: 'MP3',
        bitrateKbps: 320,
        artworkUrl: artworkUrl,
        addedAt: DateTime.now(),
      ));
    }
  } catch (_) {}
  return tracks;
}
