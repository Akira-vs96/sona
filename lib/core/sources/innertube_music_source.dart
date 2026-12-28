import 'dart:convert';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/music_source.dart';

/// Hybrid online provider using YouTube Music InnerTube (WEB_REMIX) search
/// with ANDROID_VR audio stream resolution and public Piped API fallback.
/// Heavy JSON parsing is executed in background Isolates.
class InnerTubeMusicSource implements MusicSource {
  InnerTubeMusicSource({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 7),
              receiveTimeout: const Duration(seconds: 10),
              headers: const {
                'User-Agent': 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36',
              },
            ));

  final Dio _dio;

  static const _pipedInstances = [
    'https://pipedapi.kavin.rocks',
    'https://api.piped.projectsegfau.lt',
  ];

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

    // 2. Fallback to public Piped API
    for (final base in _pipedInstances) {
      try {
        final resp = await _dio.get<String>(
          '$base/search',
          queryParameters: {'q': trimmed, 'filter': 'music_songs'},
          options: Options(responseType: ResponseType.plain),
        );
        final body = resp.data;
        if (body != null && body.isNotEmpty) {
          final parsed = await Isolate.run(() => parsePipedSearchJson(body, limit));
          if (!parsed.isEmpty) return parsed;
        }
      } catch (_) {}
    }

    return const SearchResults();
  }

  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async {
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
        final url = pickBestAudioUrl(formats, quality);
        if (url != null) return url;
      }
    } catch (_) {}

    // 2. Piped fallback
    for (final base in _pipedInstances) {
      try {
        final resp = await _dio.get<Map<String, dynamic>>('$base/streams/$videoId');
        final streams = resp.data?['audioStreams'];
        if (streams is List) {
          Map<String, dynamic>? best;
          for (final s in streams.whereType<Map<String, dynamic>>()) {
            final url = s['url'] as String?;
            if (url == null || url.isEmpty) continue;
            if (best == null) {
              best = s;
              continue;
            }
            final curBr = (s['bitrate'] as num?)?.toInt() ?? 0;
            final bestBr = (best['bitrate'] as num?)?.toInt() ?? 0;
            final target = quality == StreamingQuality.kbps192 ? 192000 : 320000;
            if ((curBr - target).abs() < (bestBr - target).abs()) {
              best = s;
            }
          }
          final bestUrl = best?['url'] as String?;
          if (bestUrl != null && bestUrl.isNotEmpty) return bestUrl;
        }
      } catch (_) {}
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
      if (resp.data != null) {
        return (await Isolate.run(() => parseInnerTubeSearchJson(resp.data!, 50))).tracks;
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

  try {
    final root = jsonDecode(rawJson);
    void walk(dynamic node) {
      if (tracks.length >= limit && albums.length >= 10) return;
      if (node is Map<String, dynamic>) {
        final mrl = node['musicResponsiveListItemRenderer'];
        if (mrl is Map<String, dynamic>) {
          final parsed = _parseResponsiveItem(mrl);
          if (parsed != null && tracks.length < limit) {
            tracks.add(parsed);
          }
        }
        final mtr = node['musicTwoRowItemRenderer'];
        if (mtr is Map<String, dynamic> && albums.length < 10) {
          final browseId = mtr['navigationEndpoint']?['browseEndpoint']?['browseId'] as String?;
          final titleRuns = mtr['title']?['runs'] as List?;
          final title = titleRuns?.isNotEmpty == true ? (titleRuns!.first['text'] as String? ?? '') : '';
          final subRuns = mtr['subtitle']?['runs'] as List?;
          final subtitle = subRuns?.map((e) => e['text'] as String? ?? '').join('') ?? '';
          final thumbs = mtr['thumbnailRenderer']?['musicThumbnailRenderer']?['thumbnail']?['thumbnails'] as List?;
          final art = thumbs?.isNotEmpty == true ? (thumbs!.last['url'] as String?) : null;
          if (browseId != null && title.isNotEmpty) {
            if (browseId.startsWith('MPREb_')) {
              albums.add(SonaAlbum(
                id: browseId,
                title: title,
                artist: subtitle.isNotEmpty ? subtitle : 'Artist',
                artworkUrl: art,
              ));
            } else if (browseId.startsWith('UC') && artists.length < 8) {
              artists.add(SonaArtist(id: browseId, name: title, artworkUrl: art, subtitle: subtitle));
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

  return SearchResults(tracks: tracks, albums: albums, artists: artists);
}

SonaTrack? _parseResponsiveItem(Map<String, dynamic> item) {
  final videoId = item['playlistItemData']?['videoId'] as String?;
  if (videoId == null || videoId.isEmpty) return null;

  final flex = item['flexColumns'] as List?;
  if (flex == null || flex.isEmpty) return null;

  String readRuns(int index) {
    if (index >= flex.length) return '';
    final runs = flex[index]?['musicResponsiveListItemFlexColumnRenderer']?['text']?['runs'] as List?;
    if (runs == null || runs.isEmpty) return '';
    return runs.first['text'] as String? ?? '';
  }

  final title = readRuns(0);
  if (title.isEmpty) return null;

  String artist = 'Unknown Artist';
  String album = 'Single';
  int durationMs = 0;

  if (flex.length > 1) {
    final runs = flex[1]?['musicResponsiveListItemFlexColumnRenderer']?['text']?['runs'] as List? ?? const [];
    final textParts = runs
        .map((r) => (r['text'] as String? ?? '').trim())
        .where((s) => s.isNotEmpty && s != '•' && s != '&')
        .toList();
    if (textParts.isNotEmpty) {
      // Skip leading type label like "Song" / "Video"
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

  final thumbs = item['thumbnail']?['musicThumbnailRenderer']?['thumbnail']?['thumbnails'] as List?;
  final art = thumbs?.isNotEmpty == true ? (thumbs!.last['url'] as String?) : null;

  return SonaTrack(
    id: 'yt_$videoId',
    sourceType: TrackSourceType.online,
    title: title,
    artist: artist,
    album: album,
    durationMs: durationMs > 0 ? durationMs : 210000,
    format: 'OPUS',
    bitrateKbps: 160,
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
        format: 'OPUS',
        bitrateKbps: 160,
        artworkUrl: item['thumbnail'] as String?,
        addedAt: DateTime.now(),
      ));
    }
  } catch (_) {}
  return SearchResults(tracks: tracks);
}

String? pickBestAudioUrl(List<dynamic> adaptiveFormats, StreamingQuality quality) {
  Map<String, dynamic>? best;
  final target = switch (quality) {
    StreamingQuality.flac => 256000,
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
  return best?['url'] as String?;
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
