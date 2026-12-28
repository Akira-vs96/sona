import 'dart:convert';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/music_source.dart';

/// Hybrid online provider using YouTube Music InnerTube (WEB_REMIX) search
/// with ANDROID_VR audio stream resolution and public Piped API fallback.
/// Remembers the working Piped instance for the current session and parses
/// honest codec/bitrate metadata from resolved streams.
class InnerTubeMusicSource implements MusicSource {
  InnerTubeMusicSource({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 7),
              receiveTimeout: const Duration(seconds: 10),
              headers: const {
                'User-Agent':
                    'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36',
              },
            ));

  final Dio _dio;
  String? _workingPipedInstance;

  static const _pipedInstances = [
    'https://pipedapi.kavin.rocks',
    'https://pipedapi-libre.kavin.rocks',
    'https://pipedapi.leptons.xyz',
    'https://pipedapi.adminforge.de',
    'https://api.piped.private.coffee',
    'https://pipedapi.drgns.space',
    'https://pipedapi.nosebs.ru',
    'https://pipedapi.owo.si',
  ];

  List<String> _orderedPipedInstances() {
    final pinned = _workingPipedInstance;
    if (pinned == null) return _pipedInstances;
    return [pinned, ..._pipedInstances.where((e) => e != pinned)];
  }

  @override
  String get id => 'innertube';

  @override
  String get displayName => 'InnerTube / Piped';

  @override
  Future<SearchResults> search(String query, {int limit = 20}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const SearchResults();

    // 1. Try YouTube Music InnerTube WEB_REMIX search
    try {
      final resp = await _dio.post<String>(
        'https://music.youtube.com/youtubei/v1/search?prettyPrint=false',
        data: jsonEncode({
          'context': {
            'client': {
              'clientName': 'WEB_REMIX',
              'clientVersion': '1.20241118.01.00',
              'hl': 'en',
              'gl': 'US',
            },
          },
          'query': trimmed,
        }),
        options: Options(
          responseType: ResponseType.plain,
          headers: const {
            'Content-Type': 'application/json',
            'Origin': 'https://music.youtube.com',
            'Referer': 'https://music.youtube.com/',
          },
        ),
      );
      final body = resp.data;
      if (body != null && body.isNotEmpty) {
        final parsed = await Isolate.run(() => parseInnerTubeSearchJson(body, limit));
        if (!parsed.isEmpty) return parsed;
      }
    } catch (_) {}

    // 2. Fallback to public Piped API (pinned working instance first)
    for (final base in _orderedPipedInstances()) {
      try {
        final resp = await _dio.get<String>(
          '$base/search',
          queryParameters: {'q': trimmed, 'filter': 'music_songs'},
          options: Options(responseType: ResponseType.plain),
        );
        final body = resp.data;
        if (body != null && body.isNotEmpty) {
          final parsed = await Isolate.run(() => parsePipedSearchJson(body, limit));
          if (!parsed.isEmpty) {
            _workingPipedInstance = base;
            return parsed;
          }
        }
      } catch (_) {
        if (_workingPipedInstance == base) _workingPipedInstance = null;
      }
    }

    return const SearchResults();
  }

  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async {
    return (await resolveStream(track, quality))?.url;
  }

  @override
  Future<ResolvedStream?> resolveStream(SonaTrack track, StreamingQuality quality) async {
    final videoId = track.id.startsWith('yt_') ? track.id.substring(3) : track.id;

    // 1. InnerTube ANDROID_VR player request
    try {
      final resp = await _dio.post<Map<String, dynamic>>(
        'https://music.youtube.com/youtubei/v1/player?prettyPrint=false',
        data: {
          'context': {
            'client': {
              'clientName': 'ANDROID_VR',
              'clientVersion': '1.60.19',
              'hl': 'en',
              'gl': 'US',
            },
          },
          'videoId': videoId,
        },
        options: Options(
          headers: const {'Content-Type': 'application/json'},
        ),
      );
      final data = resp.data;
      final formats = data?['streamingData']?['adaptiveFormats'];
      if (formats is List) {
        final resolved = pickBestAudioFormat(formats, quality);
        if (resolved != null) return resolved;
      }
    } catch (_) {}

    // 2. Piped fallback (pinned working instance first)
    for (final base in _orderedPipedInstances()) {
      try {
        final resp = await _dio.get<Map<String, dynamic>>('$base/streams/$videoId');
        final streams = resp.data?['audioStreams'];
        if (streams is List) {
          final resolved = pickBestPipedAudioFormat(streams, quality);
          if (resolved != null) {
            _workingPipedInstance = base;
            return resolved;
          }
        }
      } catch (_) {
        if (_workingPipedInstance == base) _workingPipedInstance = null;
      }
    }
    return null;
  }

  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) async {
    try {
      final resp = await _dio.post<String>(
        'https://music.youtube.com/youtubei/v1/browse?prettyPrint=false',
        data: jsonEncode({
          'context': {
            'client': {
              'clientName': 'WEB_REMIX',
              'clientVersion': '1.20241118.01.00',
              'hl': 'en',
              'gl': 'US',
            },
          },
          'browseId': albumId,
        }),
        options: Options(
          responseType: ResponseType.plain,
          headers: const {'Content-Type': 'application/json'},
        ),
      );
      final body = resp.data;
      if (body != null && body.isNotEmpty) {
        return await Isolate.run(() => parseInnerTubeAlbumTracksJson(body, albumId));
      }
    } catch (_) {}
    return const [];
  }
}

/// Top-level pure parser suitable for `Isolate.run` and unit testing.
SearchResults parseInnerTubeSearchJson(String rawJson, int limit) {
  final tracks = <SonaTrack>[];
  final albums = <SonaAlbum>[];
  final artists = <SonaArtist>[];
  final playlists = <SonaRemotePlaylist>[];
  final seenAlbumIds = <String>{};
  final seenArtistIds = <String>{};
  final seenPlaylistIds = <String>{};

  try {
    final root = jsonDecode(rawJson);
    void walk(dynamic node) {
      if (tracks.length >= limit &&
          albums.length >= 16 &&
          artists.length >= 12 &&
          playlists.length >= 12) {
        return;
      }
      if (node is Map<String, dynamic>) {
        final mrl = node['musicResponsiveListItemRenderer'];
        if (mrl is Map<String, dynamic>) {
          final parsedTrack = _parseResponsiveItem(mrl);
          if (parsedTrack != null && tracks.length < limit) {
            tracks.add(parsedTrack);
          } else {
            final browseId =
                mrl['navigationEndpoint']?['browseEndpoint']?['browseId'] as String?;
            final title = _readFlexRuns(mrl, 0);
            final subtitle = _readFlexRuns(mrl, 1);
            final thumbs = mrl['thumbnail']?['musicThumbnailRenderer']?['thumbnail']
                ?['thumbnails'] as List?;
            final art = thumbs?.isNotEmpty == true ? (thumbs!.last['url'] as String?) : null;
            if (browseId != null && title.isNotEmpty) {
              if (browseId.startsWith('MPREb_') &&
                  albums.length < 16 &&
                  seenAlbumIds.add(browseId)) {
                albums.add(SonaAlbum(
                  id: browseId,
                  title: title,
                  artist: _extractArtistFromSubtitle(subtitle),
                  artworkUrl: art,
                ));
              } else if (browseId.startsWith('UC') &&
                  artists.length < 12 &&
                  seenArtistIds.add(browseId)) {
                artists.add(SonaArtist(
                  id: browseId,
                  name: title,
                  artworkUrl: art,
                  subtitle: subtitle.isNotEmpty ? subtitle : null,
                ));
              } else if ((browseId.startsWith('VL') ||
                      browseId.startsWith('PL') ||
                      browseId.startsWith('RDCLAK')) &&
                  playlists.length < 12 &&
                  seenPlaylistIds.add(browseId)) {
                playlists.add(SonaRemotePlaylist(
                  id: browseId,
                  title: title,
                  subtitle: subtitle.isNotEmpty ? subtitle : null,
                  artworkUrl: art,
                ));
              }
            }
          }
        }
        final mtr = node['musicTwoRowItemRenderer'];
        if (mtr is Map<String, dynamic>) {
          final browseId =
              mtr['navigationEndpoint']?['browseEndpoint']?['browseId'] as String?;
          final titleRuns = mtr['title']?['runs'] as List?;
          final title =
              titleRuns?.isNotEmpty == true ? (titleRuns!.first['text'] as String? ?? '') : '';
          final subRuns = mtr['subtitle']?['runs'] as List?;
          final subtitle = subRuns?.map((e) => e['text'] as String? ?? '').join('') ?? '';
          final thumbs = mtr['thumbnailRenderer']?['musicThumbnailRenderer']?['thumbnail']
              ?['thumbnails'] as List?;
          final art = thumbs?.isNotEmpty == true ? (thumbs!.last['url'] as String?) : null;
          if (browseId != null && title.isNotEmpty) {
            if (browseId.startsWith('MPREb_') &&
                albums.length < 16 &&
                seenAlbumIds.add(browseId)) {
              albums.add(SonaAlbum(
                id: browseId,
                title: title,
                artist: _extractArtistFromSubtitle(subtitle),
                artworkUrl: art,
              ));
            } else if (browseId.startsWith('UC') &&
                artists.length < 12 &&
                seenArtistIds.add(browseId)) {
              artists.add(SonaArtist(
                id: browseId,
                name: title,
                artworkUrl: art,
                subtitle: subtitle.isNotEmpty ? subtitle : null,
              ));
            } else if ((browseId.startsWith('VL') ||
                    browseId.startsWith('PL') ||
                    browseId.startsWith('RDCLAK')) &&
                playlists.length < 12 &&
                seenPlaylistIds.add(browseId)) {
              playlists.add(SonaRemotePlaylist(
                id: browseId,
                title: title,
                subtitle: subtitle.isNotEmpty ? subtitle : null,
                artworkUrl: art,
              ));
            }
          }
        }
        for (final v in node.values) {
          walk(v);
        }
      } else if (node is List) {
        for (final item in node) {
          walk(item);
        }
      }
    }

    walk(root);
  } catch (_) {}

  return SearchResults(tracks: tracks, albums: albums, artists: artists, playlists: playlists);
}

List<SonaTrack> parseInnerTubeAlbumTracksJson(String rawJson, String albumId) {
  String albumTitle = 'Album';
  String albumArtist = 'Unknown Artist';
  String? albumArt;
  try {
    final root = jsonDecode(rawJson) as Map<String, dynamic>;
    final header = root['header']?['musicDetailHeaderRenderer'] ??
        root['header']?['musicImmersiveHeaderRenderer'] ??
        root['header']?['musicResponsiveHeaderRenderer'];
    if (header is Map<String, dynamic>) {
      final tRuns = header['title']?['runs'] as List?;
      if (tRuns != null && tRuns.isNotEmpty) {
        albumTitle = (tRuns.first['text'] as String?) ?? albumTitle;
      }
      final sRuns = header['subtitle']?['runs'] as List?;
      if (sRuns != null && sRuns.isNotEmpty) {
        final joined = sRuns.map((e) => e['text'] as String? ?? '').join('');
        albumArtist = _extractArtistFromSubtitle(joined);
      }
      final thumbs = header['thumbnail']?['croppedSquareThumbnailRenderer']?['thumbnail']
          ?['thumbnails'] as List?;
      if (thumbs != null && thumbs.isNotEmpty) {
        albumArt = thumbs.last['url'] as String?;
      }
    }
  } catch (_) {}

  final parsed = parseInnerTubeSearchJson(rawJson, 100).tracks;
  return parsed
      .map((t) => t.copyWith(
            album: t.album == 'Single' ? albumTitle : t.album,
            albumId: albumId,
            artist: t.artist == 'Unknown Artist' ? albumArtist : t.artist,
            artworkUrl: t.artworkUrl ?? albumArt,
          ))
      .toList(growable: false);
}

String _readFlexRuns(Map<String, dynamic> item, int index) {
  final flex = item['flexColumns'] as List?;
  if (flex == null || index >= flex.length) return '';
  final runs = flex[index]?['musicResponsiveListItemFlexColumnRenderer']?['text']?['runs'] as List?;
  if (runs == null || runs.isEmpty) return '';
  return runs.map((r) => (r['text'] as String? ?? '')).join('').trim();
}

String _extractArtistFromSubtitle(String subtitle) {
  final parts = subtitle
      .split('•')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  if (parts.isEmpty) return 'Artist';
  final first = parts.first.toLowerCase();
  if ((first == 'album' || first == 'ep' || first == 'single' || first == 'playlist') &&
      parts.length > 1) {
    return parts[1];
  }
  return parts.first;
}

SonaTrack? _parseResponsiveItem(Map<String, dynamic> item) {
  final videoId = item['playlistItemData']?['videoId'] as String?;
  if (videoId == null || videoId.isEmpty) return null;

  final flex = item['flexColumns'] as List?;
  if (flex == null || flex.isEmpty) return null;

  String readFirstRun(int index) {
    if (index >= flex.length) return '';
    final runs =
        flex[index]?['musicResponsiveListItemFlexColumnRenderer']?['text']?['runs'] as List?;
    if (runs == null || runs.isEmpty) return '';
    return runs.first['text'] as String? ?? '';
  }

  final title = readFirstRun(0);
  if (title.isEmpty) return null;

  String artist = 'Unknown Artist';
  String album = 'Single';
  String? albumId;
  int durationMs = 0;

  if (flex.length > 1) {
    final runs =
        flex[1]?['musicResponsiveListItemFlexColumnRenderer']?['text']?['runs'] as List? ?? const [];
    for (final r in runs) {
      final bId = r['navigationEndpoint']?['browseEndpoint']?['browseId'] as String?;
      if (bId != null && bId.startsWith('MPREb_')) {
        albumId = bId;
        break;
      }
    }
    final textParts = runs
        .map((r) => (r['text'] as String? ?? '').trim())
        .where((s) => s.isNotEmpty && s != '•' && s != '&')
        .toList();
    if (textParts.isNotEmpty) {
      final first = textParts.first.toLowerCase();
      final offset = (first == 'song' || first == 'video') && textParts.length > 1 ? 1 : 0;
      artist = textParts[offset];
      if (textParts.length > offset + 1) {
        final maybeDur = _parseDurationMs(textParts.last);
        if (maybeDur > 0) {
          durationMs = maybeDur;
          if (textParts.length > offset + 2) {
            album = textParts[offset + 1];
          }
        } else {
          album = textParts[offset + 1];
        }
      }
    }
  }

  final thumbs =
      item['thumbnail']?['musicThumbnailRenderer']?['thumbnail']?['thumbnails'] as List?;
  final art = thumbs?.isNotEmpty == true ? (thumbs!.last['url'] as String?) : null;

  return SonaTrack(
    id: 'yt_$videoId',
    sourceType: TrackSourceType.online,
    title: title,
    artist: artist,
    album: album,
    albumId: albumId,
    durationMs: durationMs > 0 ? durationMs : 210000,
    format: 'STREAM',
    artworkUrl: art,
    addedAt: DateTime.now(),
  );
}

SearchResults parsePipedSearchJson(String rawJson, int limit) {
  final tracks = <SonaTrack>[];
  try {
    final map = jsonDecode(rawJson) as Map<String, dynamic>;
    final items = map['items'] as List? ?? const [];
    for (final item in items) {
      if (tracks.length >= limit) break;
      if (item is! Map<String, dynamic>) continue;
      final url = item['url'] as String? ?? '';
      final idMatch = RegExp(r'v=([A-Za-z0-9_-]{11})').firstMatch(url);
      final vid = idMatch?.group(1);
      if (vid == null) continue;
      final title = item['title'] as String? ?? '';
      if (title.isEmpty) continue;
      final durSec = (item['duration'] as num?)?.toInt() ?? 0;
      tracks.add(SonaTrack(
        id: 'yt_$vid',
        sourceType: TrackSourceType.online,
        title: title,
        artist: (item['uploaderName'] as String?) ?? 'Unknown Artist',
        album: 'YouTube Music',
        durationMs: durSec > 0 ? durSec * 1000 : 180000,
        format: 'STREAM',
        artworkUrl: item['thumbnail'] as String?,
        addedAt: DateTime.now(),
      ));
    }
  } catch (_) {}
  return SearchResults(tracks: tracks);
}

String _codecFromMime(String mime, {String? explicitCodec}) {
  final lower = '${mime.toLowerCase()} ${(explicitCodec ?? '').toLowerCase()}';
  if (lower.contains('opus')) return 'OPUS';
  if (lower.contains('flac')) return 'FLAC';
  if (lower.contains('mp4a') || lower.contains('aac')) return 'AAC';
  if (lower.contains('vorbis') || lower.contains('ogg')) return 'OGG';
  if (lower.contains('mpeg') || lower.contains('mp3')) return 'MP3';
  return 'AUDIO';
}

/// Pure selector returning the best adaptive audio format URL and honest codec/bitrate metadata.
ResolvedStream? pickBestAudioFormat(List<dynamic> adaptiveFormats, StreamingQuality quality) {
  Map<String, dynamic>? best;
  final target = switch (quality) {
    StreamingQuality.flac => 256000, // YouTube max is ~256k, never labeled as FLAC
    StreamingQuality.kbps320 => 192000,
    StreamingQuality.kbps192 => 128000,
  };
  for (final fmt in adaptiveFormats.whereType<Map<String, dynamic>>()) {
    final mime = (fmt['mimeType'] as String?) ?? '';
    if (!mime.startsWith('audio/')) continue;
    final url = fmt['url'] as String?;
    if (url == null || url.isEmpty) continue;
    if (best == null) {
      best = fmt;
      continue;
    }
    final curBr = (fmt['bitrate'] as num?)?.toInt() ?? 0;
    final bestBr = (best['bitrate'] as num?)?.toInt() ?? 0;
    if ((curBr - target).abs() < (bestBr - target).abs()) {
      best = fmt;
    }
  }
  if (best == null) return null;
  final mime = (best['mimeType'] as String?) ?? '';
  final bitrate = (best['bitrate'] as num?)?.toInt();
  final srRaw = best['audioSampleRate'];
  final sampleRate = srRaw is int ? srRaw : int.tryParse(srRaw?.toString() ?? '');
  return ResolvedStream(
    url: best['url'] as String,
    codec: _codecFromMime(mime),
    bitrateKbps: bitrate != null && bitrate > 0 ? (bitrate / 1000).round() : null,
    sampleRate: sampleRate,
    mimeType: mime,
  );
}

ResolvedStream? pickBestPipedAudioFormat(List<dynamic> streams, StreamingQuality quality) {
  Map<String, dynamic>? best;
  final target = switch (quality) {
    StreamingQuality.flac => 256000,
    StreamingQuality.kbps320 => 192000,
    StreamingQuality.kbps192 => 128000,
  };
  for (final s in streams.whereType<Map<String, dynamic>>()) {
    final url = s['url'] as String?;
    if (url == null || url.isEmpty) continue;
    if (best == null) {
      best = s;
      continue;
    }
    final curBr = (s['bitrate'] as num?)?.toInt() ?? 0;
    final bestBr = (best['bitrate'] as num?)?.toInt() ?? 0;
    if ((curBr - target).abs() < (bestBr - target).abs()) {
      best = s;
    }
  }
  if (best == null) return null;
  final mime = (best['mimeType'] as String?) ?? '';
  final codecStr = best['codec'] as String?;
  final bitrate = (best['bitrate'] as num?)?.toInt();
  return ResolvedStream(
    url: best['url'] as String,
    codec: _codecFromMime(mime, explicitCodec: codecStr),
    bitrateKbps: bitrate != null && bitrate > 0 ? (bitrate / 1000).round() : null,
    mimeType: mime,
  );
}

/// Backward-compatible helper returning only the resolved URL string.
String? pickBestAudioUrl(List<dynamic> adaptiveFormats, StreamingQuality quality) {
  return pickBestAudioFormat(adaptiveFormats, quality)?.url;
}

int _parseDurationMs(String text) {
  final m = RegExp(r'^(\d{1,2}):(\d{2})(?::(\d{2}))?$').firstMatch(text.trim());
  if (m == null) return 0;
  if (m.group(3) != null) {
    final h = int.parse(m.group(1)!);
    final min = int.parse(m.group(2)!);
    final s = int.parse(m.group(3)!);
    return ((h * 3600) + (min * 60) + s) * 1000;
  }
  final min = int.parse(m.group(1)!);
  final s = int.parse(m.group(2)!);
  return ((min * 60) + s) * 1000;
}
