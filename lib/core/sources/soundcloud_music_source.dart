import 'dart:convert';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/utils/ru_plurals.dart';

/// SoundCloud API v2 provider with automatic public `client_id` extraction,
/// session caching, 401/403 refresh & retry, progressive/HLS stream resolution,
/// and full playlist/set hydration.
class SoundCloudMusicSource implements MusicSource {
  SoundCloudMusicSource({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 7),
              receiveTimeout: const Duration(seconds: 10),
              headers: const {
                'User-Agent':
                    'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36',
                'Origin': 'https://soundcloud.com',
                'Referer': 'https://soundcloud.com/',
              },
            ));

  final Dio _dio;
  String? _clientId;

  String? get cachedClientId => _clientId;

  @override
  String get id => 'soundcloud';

  @override
  String get displayName => 'SoundCloud';

  @override
  bool supportsTrack(SonaTrack track) => track.id.startsWith('sc_');

  Future<String?> ensureClientId({bool forceRefresh = false}) async {
    if (!forceRefresh && _clientId != null && _clientId!.isNotEmpty) {
      return _clientId;
    }
    try {
      final homeResp = await _dio.get<String>(
        'https://soundcloud.com/',
        options: Options(responseType: ResponseType.plain),
      );
      final html = homeResp.data ?? '';
      final scriptUrls = extractSoundCloudScriptUrls(html);
      // Scan from the tail where the main app bundle containing client_id lives.
      final candidates = scriptUrls.reversed.take(6).toList();
      for (final scriptUrl in candidates) {
        try {
          final jsResp = await _dio.get<String>(
            scriptUrl,
            options: Options(responseType: ResponseType.plain),
          );
          final found = extractSoundCloudClientId(jsResp.data ?? '');
          if (found != null && found.isNotEmpty) {
            _clientId = found;
            return found;
          }
        } catch (_) {}
      }
    } catch (_) {}
    return null;
  }

  Future<T?> _withClientId<T>(Future<T?> Function(String clientId) action) async {
    var cid = await ensureClientId();
    if (cid == null || cid.isEmpty) return null;
    try {
      return await action(cid);
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == 401 || code == 403) {
        cid = await ensureClientId(forceRefresh: true);
        if (cid == null || cid.isEmpty) return null;
        return await action(cid);
      }
      rethrow;
    }
  }

  @override
  Future<SearchResults> search(String query, {int limit = 20}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const SearchResults();

    try {
      final results = await _withClientId((cid) async {
        final responses = await Future.wait([
          _dio.get<String>(
            'https://api-v2.soundcloud.com/search/tracks',
            queryParameters: {'q': trimmed, 'client_id': cid, 'limit': limit},
            options: Options(responseType: ResponseType.plain),
          ),
          _dio.get<String>(
            'https://api-v2.soundcloud.com/search/playlists',
            queryParameters: {'q': trimmed, 'client_id': cid, 'limit': 6},
            options: Options(responseType: ResponseType.plain),
          ).catchError((_) => Response<String>(
                requestOptions: RequestOptions(path: ''),
                data: '{}',
              )),
        ]);

        final tracksBody = responses[0].data ?? '';
        final playlistsBody = responses[1].data ?? '';
        final tracks = tracksBody.isNotEmpty
            ? await Isolate.run(() => parseSoundCloudTracksJson(tracksBody, limit))
            : const <SonaTrack>[];
        final playlists = playlistsBody.isNotEmpty
            ? await Isolate.run(() => parseSoundCloudPlaylistsJson(playlistsBody, 6))
            : const <SonaRemotePlaylist>[];
        return SearchResults(tracks: tracks, playlists: playlists);
      });
      return results ?? const SearchResults();
    } catch (_) {
      return const SearchResults();
    }
  }

  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async {
    return (await resolveStream(track, quality))?.url;
  }

  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {
    _clientId = null;
  }

  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) async {
    final numericId = track.id.startsWith('sc_') ? track.id.substring(3) : track.id;
    if (numericId.isEmpty) return null;

    try {
      return await _withClientId((cid) async {
        final trackResp = await _dio.get<Map<String, dynamic>>(
          'https://api-v2.soundcloud.com/tracks/$numericId',
          queryParameters: {'client_id': cid},
        );
        final data = trackResp.data;
        if (data == null) return null;

        final transcodings = data['media']?['transcodings'] as List?;
        if (transcodings == null || transcodings.isEmpty) return null;

        final picked = pickBestSoundCloudTranscoding(transcodings);
        if (picked == null) return null;

        final queryParams = <String, dynamic>{'client_id': cid};
        final trackAuth = data['track_authorization'] as String?;
        if (trackAuth != null && trackAuth.isNotEmpty) {
          queryParams['track_authorization'] = trackAuth;
        }

        final streamResp = await _dio.get<Map<String, dynamic>>(
          picked.transcodingUrl,
          queryParameters: queryParams,
        );
        final streamUrl = streamResp.data?['url'] as String?;
        if (streamUrl == null || streamUrl.isEmpty) return null;

        return ResolvedStream(
          url: streamUrl,
          codec: picked.codec,
          bitrateKbps: picked.bitrateKbps,
          mimeType: picked.mimeType,
          isHls: picked.isHls,
        );
      });
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) async {
    final plId = albumId.startsWith('sc_pl_') ? albumId.substring(6) : albumId;
    if (plId.isEmpty) return const [];
    try {
      final fetched = await _withClientId((cid) async {
        final resp = await _dio.get<Map<String, dynamic>>(
          'https://api-v2.soundcloud.com/playlists/$plId',
          queryParameters: {'client_id': cid},
        );
        final data = resp.data;
        if (data == null) return null;
        return _hydratePlaylistData(data, cid);
      });
      return fetched?.tracks ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// Resolves a SoundCloud playlist/set URL (`soundcloud.com/.../sets/...` or `on.soundcloud.com/...`).
  Future<FetchedRemotePlaylist?> fetchPlaylistByUrl(
    String url, {
    CancelToken? cancelToken,
  }) async {
    try {
      return await _withClientId((cid) async {
        final resp = await _dio.get<Map<String, dynamic>>(
          'https://api-v2.soundcloud.com/resolve',
          queryParameters: {'url': url.trim(), 'client_id': cid},
          cancelToken: cancelToken,
        );
        final data = resp.data;
        if (data == null) return null;
        return _hydratePlaylistData(data, cid, cancelToken: cancelToken);
      });
    } catch (_) {
      return null;
    }
  }

  Future<FetchedRemotePlaylist> _hydratePlaylistData(
    Map<String, dynamic> data,
    String clientId, {
    CancelToken? cancelToken,
  }) async {
    final plId = data['id']?.toString() ?? 'set';
    final title = (data['title'] as String?)?.trim() ?? 'SoundCloud Playlist';
    final artwork = _upgradeSoundCloudArtwork(data['artwork_url'] as String?);

    final rawTracks = (data['tracks'] as List? ?? const []).whereType<Map<String, dynamic>>().toList();
    final hydrated = <SonaTrack>[];
    final missingIds = <String>[];

    for (final raw in rawTracks) {
      final rawTitle = raw['title'] as String?;
      if (rawTitle != null && rawTitle.isNotEmpty) {
        final parsed = _parseSoundCloudTrackMap(raw, fallbackAlbum: title);
        if (parsed != null) hydrated.add(parsed);
      } else if (raw['id'] != null) {
        missingIds.add(raw['id'].toString());
      }
    }

    // Batch hydrate stub tracks in chunks of 50 (SoundCloud API v2 limit)
    for (var i = 0; i < missingIds.length; i += 50) {
      if (cancelToken?.isCancelled == true) break;
      final chunk = missingIds.sublist(i, (i + 50).clamp(0, missingIds.length));
      try {
        final resp = await _dio.get<String>(
          'https://api-v2.soundcloud.com/tracks',
          queryParameters: {'ids': chunk.join(','), 'client_id': clientId},
          options: Options(responseType: ResponseType.plain),
          cancelToken: cancelToken,
        );
        final body = resp.data ?? '';
        if (body.isNotEmpty) {
          final parsed = await Isolate.run(() => parseSoundCloudTracksJson(body, chunk.length));
          hydrated.addAll(parsed);
        }
      } catch (_) {}
    }

    return FetchedRemotePlaylist(
      id: 'sc_pl_$plId',
      title: title,
      artworkUrl: artwork,
      tracks: hydrated,
    );
  }
}

/// Selected SoundCloud transcoding endpoint metadata.
class SoundCloudTranscodingChoice {
  const SoundCloudTranscodingChoice({
    required this.transcodingUrl,
    required this.codec,
    required this.isHls,
    this.mimeType,
    this.bitrateKbps,
  });

  final String transcodingUrl;
  final String codec;
  final bool isHls;
  final String? mimeType;
  final int? bitrateKbps;
}

/// Extracts SoundCloud asset bundle JS URLs from the homepage HTML.
List<String> extractSoundCloudScriptUrls(String html) {
  final re = RegExp(r'https://a-v2\.sndcdn\.com/assets/[^\s"<>]+\.js');
  return re.allMatches(html).map((m) => m.group(0)!).toList(growable: false);
}

/// Extracts a public SoundCloud `client_id` token from a JS bundle.
String? extractSoundCloudClientId(String jsContent) {
  final re = RegExp(r'client_id\s*[:=]\s*["\x27]([a-zA-Z0-9]{20,40})["\x27]');
  return re.firstMatch(jsContent)?.group(1);
}

/// Picks the best available transcoding: prefers non-snipped progressive MP3,
/// then non-snipped HLS (MP3/Opus/AAC), then falls back to any valid transcoding.
SoundCloudTranscodingChoice? pickBestSoundCloudTranscoding(List<dynamic> transcodings) {
  SoundCloudTranscodingChoice? progressive;
  SoundCloudTranscodingChoice? hlsOpus;
  SoundCloudTranscodingChoice? hlsMp3;
  SoundCloudTranscodingChoice? hlsOther;
  SoundCloudTranscodingChoice? fallback;

  for (final raw in transcodings.whereType<Map<String, dynamic>>()) {
    final url = raw['url'] as String?;
    if (url == null || url.isEmpty) continue;
    final snipped = raw['snipped'] == true;
    final fmt = raw['format'] as Map<String, dynamic>? ?? const {};
    final protocol = (fmt['protocol'] as String? ?? '').toLowerCase();
    final mime = (fmt['mime_type'] as String? ?? '').toLowerCase();

    final isHls = protocol.contains('hls') || url.toLowerCase().contains('hls');
    final codec = mime.contains('opus')
        ? 'OPUS'
        : mime.contains('mp4') || mime.contains('aac')
            ? 'AAC'
            : 'MP3';
    final bitrate = codec == 'OPUS' ? 160 : 128;

    final choice = SoundCloudTranscodingChoice(
      transcodingUrl: url,
      codec: codec,
      isHls: isHls,
      mimeType: mime.isNotEmpty ? mime : null,
      bitrateKbps: bitrate,
    );

    fallback ??= choice;
    if (snipped) continue;

    if (!isHls && protocol.contains('progressive')) {
      progressive ??= choice;
    } else if (isHls) {
      if (codec == 'OPUS') {
        hlsOpus ??= choice;
      } else if (codec == 'MP3') {
        hlsMp3 ??= choice;
      } else {
        hlsOther ??= choice;
      }
    }
  }

  return progressive ?? hlsOpus ?? hlsMp3 ?? hlsOther ?? fallback;
}

/// Top-level pure parser for SoundCloud track lists & search collection JSON.
List<SonaTrack> parseSoundCloudTracksJson(String rawJson, int limit) {
  final tracks = <SonaTrack>[];
  try {
    final decoded = jsonDecode(rawJson);
    final List<dynamic> list;
    if (decoded is Map<String, dynamic> && decoded['collection'] is List) {
      list = decoded['collection'] as List;
    } else if (decoded is List) {
      list = decoded;
    } else {
      return const [];
    }
    for (final item in list) {
      if (tracks.length >= limit) break;
      if (item is! Map<String, dynamic>) continue;
      final parsed = _parseSoundCloudTrackMap(item);
      if (parsed != null) tracks.add(parsed);
    }
  } catch (_) {}
  return tracks;
}

List<SonaRemotePlaylist> parseSoundCloudPlaylistsJson(String rawJson, int limit) {
  final playlists = <SonaRemotePlaylist>[];
  try {
    final map = jsonDecode(rawJson) as Map<String, dynamic>;
    final list = map['collection'] as List? ?? const [];
    for (final item in list) {
      if (playlists.length >= limit) break;
      if (item is! Map<String, dynamic>) continue;
      final id = item['id'];
      final title = (item['title'] as String? ?? '').trim();
      if (id == null || title.isEmpty) continue;
      final user = item['user'] as Map<String, dynamic>?;
      final author = (user?['username'] as String? ?? '').trim();
      final count = (item['track_count'] as num?)?.toInt();
      final subtitleParts = <String>[
        if (author.isNotEmpty) author,
        if (count != null && count > 0) formatTrackCountRu(count),
        'SoundCloud',
      ];
      playlists.add(SonaRemotePlaylist(
        id: 'sc_pl_$id',
        title: title,
        subtitle: subtitleParts.join(' • '),
        artworkUrl: _upgradeSoundCloudArtwork(item['artwork_url'] as String?),
      ));
    }
  } catch (_) {}
  return playlists;
}

SonaTrack? _parseSoundCloudTrackMap(Map<String, dynamic> item, {String? fallbackAlbum}) {
  final rawId = item['id'];
  if (rawId == null) return null;
  final title = (item['title'] as String? ?? '').trim();
  if (title.isEmpty) return null;
  if (item['policy'] == 'BLOCK' || item['policy'] == 'SNIP') return null;

  final transcodings = item['media']?['transcodings'];
  if (transcodings is List && transcodings.isNotEmpty) {
    final hasFull = transcodings.whereType<Map<String, dynamic>>().any((t) => t['snipped'] != true);
    if (!hasFull) return null;
  }

  final durationMs = (item['duration'] as num?)?.toInt() ?? 0;
  if (durationMs <= 0) return null;

  final user = item['user'] as Map<String, dynamic>?;
  final artist = (user?['username'] as String? ?? '').trim();
  final rawArt = (item['artwork_url'] as String?) ?? (user?['avatar_url'] as String?);
  final art = _upgradeSoundCloudArtwork(rawArt);

  return SonaTrack(
    id: 'sc_$rawId',
    sourceType: TrackSourceType.online,
    title: title,
    artist: artist.isNotEmpty ? artist : 'SoundCloud',
    album: fallbackAlbum ?? 'SoundCloud',
    durationMs: durationMs,
    format: 'MP3',
    artworkUrl: art,
    addedAt: DateTime.now(),
  );
}

String? _upgradeSoundCloudArtwork(String? url) {
  if (url == null || url.isEmpty) return null;
  return url.replaceAll('-large.', '-t500x500.');
}
