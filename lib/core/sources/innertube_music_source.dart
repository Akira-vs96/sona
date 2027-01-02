import 'dart:convert';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:sona/core/audio/stream_diagnostics_log.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sources/native_http_post.dart';

enum _StreamRoute { visionOs, ios, android, androidVr, tvEmbedded, piped, invidious }

const _kVisionOsUserAgent =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';

/// Pre-open validation for a probed audio stream URL. Rejects HTTP errors,
/// suspiciously tiny progressive files (< 300 KB for >30s tracks), and
/// truncated HLS playlists (e.g. 6-second manifests from VISIONOS).
@visibleForTesting
bool isStreamProbeValid({
  required StreamProbeResult? probe,
  required int expectedDurationMs,
  required bool isHls,
}) {
  if (probe == null) return false;
  if (probe.statusCode != 200 && probe.statusCode != 206) return false;

  if (isHls) {
    if (!probe.bodyPreview.contains('#EXTM3U')) return false;
    if (expectedDurationMs > 30000) {
      final matches = RegExp(r'#EXTINF:\s*([0-9]+(?:\.[0-9]+)?)').allMatches(probe.bodyPreview);
      if (matches.isNotEmpty) {
        var totalSec = 0.0;
        for (final m in matches) {
          totalSec += double.tryParse(m.group(1)!) ?? 0.0;
        }
        final minExpectedSec = (expectedDurationMs / 1000.0) * 0.25;
        if (totalSec > 0 && (totalSec < 15.0 || totalSec < minExpectedSec)) {
          return false;
        }
      }
    }
    return true;
  }

  if (expectedDurationMs > 30000) {
    final total = probe.totalBytes;
    if (total != null && total > 0 && total < 300 * 1024) {
      return false;
    }
  }
  return true;
}

/// Hybrid online provider using YouTube Music InnerTube (WEB_REMIX) + standard
/// YouTube InnerTube (WEB) video/remix search, multi-tier stream resolution
/// (ANDROID -> IOS -> ANDROID_VR -> VISIONOS HLS -> TV_EMBEDDED -> Piped -> Invidious)
/// via the OS native TLS stack with pre-open byte probing, session route caching,
/// and paginated playlists.
class InnerTubeMusicSource implements MusicSource {
  InnerTubeMusicSource({
    Dio? dio,
    this.streamProbe,
  })  : _useNativeHttp = dio == null,
        _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 3),
              receiveTimeout: const Duration(seconds: 5),
              headers: const {
                'User-Agent':
                    'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36',
              },
            ));

  final bool _useNativeHttp;
  final Dio _dio;
  final Future<StreamProbeResult?> Function(
    String url,
    Map<String, String> headers, {
    required bool isHls,
  })? streamProbe;
  _StreamRoute? _preferredStreamRoute;
  String? _workingPipedInstance;
  String? _workingInvidiousInstance;
  String? _iosVisitorData;
  String? _webSessionCookie;
  String? _webSessionVisitorData;
  DateTime? _webSessionFetchedAt;
  String? lastFailureReason;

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

  static const _invidiousInstances = [
    'https://yt.chocolatemoo53.com',
    'https://inv.nadeko.net',
    'https://invidious.nerdvpn.de',
    'https://yewtu.be',
    'https://invidious.jing.rocks',
    'https://iv.ggtyler.dev',
    'https://invidious.privacyredirect.com',
  ];

  List<String> _orderedPipedInstances() {
    final pinned = _workingPipedInstance;
    if (pinned == null) return _pipedInstances;
    return [pinned, ..._pipedInstances.where((e) => e != pinned)];
  }

  List<String> _orderedInvidiousInstances() {
    final pinned = _workingInvidiousInstance;
    if (pinned == null) return _invidiousInstances;
    return [pinned, ..._invidiousInstances.where((e) => e != pinned)];
  }

  List<_StreamRoute> _orderedStreamRoutes() {
    const defaults = [
      _StreamRoute.android,
      _StreamRoute.ios,
      _StreamRoute.androidVr,
      _StreamRoute.visionOs,
      _StreamRoute.tvEmbedded,
      _StreamRoute.piped,
      _StreamRoute.invidious,
    ];
    final pinned = _preferredStreamRoute;
    if (pinned == null) return defaults;
    return [pinned, ...defaults.where((r) => r != pinned)];
  }

  Future<StreamProbeResult?> _probeResolvedStream(ResolvedStream stream) async {
    final customProbe = streamProbe;
    if (customProbe != null) {
      return customProbe(stream.url, stream.headers, isHls: stream.isHls);
    }
    if (_useNativeHttp) {
      return nativeProbeStream(
        stream.url,
        stream.headers,
        isHls: stream.isHls,
        timeout: const Duration(seconds: 2),
      );
    }
    try {
      final resp = await _dio.get<String>(
        stream.url,
        options: Options(
          responseType: ResponseType.plain,
          sendTimeout: const Duration(seconds: 2),
          receiveTimeout: const Duration(seconds: 2),
          validateStatus: (_) => true,
          headers: {
            ...stream.headers,
            if (!stream.isHls) 'Range': 'bytes=0-1',
          },
        ),
      );
      final statusCode = resp.statusCode ?? 0;
      final contentRange = resp.headers.value('content-range');
      final contentLengthStr = resp.headers.value('content-length');
      final body = resp.data ?? '';
      return StreamProbeResult(
        statusCode: statusCode,
        contentLength: contentLengthStr != null ? int.tryParse(contentLengthStr) : null,
        totalBytes: parseTotalBytesFromHeaders(
          statusCode: statusCode,
          contentRange: contentRange,
          contentLength: contentLengthStr,
        ),
        contentType: resp.headers.value('content-type') ?? '',
        bodyPreview: stream.isHls
            ? (body.length > 65536 ? body.substring(0, 65536) : body)
            : '',
      );
    } catch (_) {
      return null;
    }
  }

  /// Sends player/visitor POST JSON using the OS native TLS stack when enabled
  /// (avoiding Dart BoringSSL bot-checks), falling back to Dio otherwise.
  Future<Map<String, dynamic>?> _postPlayerJson(
    String url,
    Map<String, dynamic> body,
    Map<String, String> headers,
  ) async {
    if (_useNativeHttp) {
      final nativeRes = await nativePostJson(
        url,
        body,
        headers,
        timeout: const Duration(seconds: 3),
      );
      if (nativeRes != null) return nativeRes;
    }
    final resp = await _dio.post<Map<String, dynamic>>(
      url,
      data: body,
      options: Options(
        headers: headers,
        sendTimeout: const Duration(seconds: 3),
        receiveTimeout: const Duration(seconds: 3),
      ),
    );
    return resp.data;
  }

  /// Fetches and caches a native IOS `visitorData` token from YouTube's
  /// `/youtubei/v1/visitor_id` endpoint so IOS player requests match the token's
  /// client family and avoid `LOGIN_REQUIRED` bot checks in Dart `Dio`.
  Future<String?> _ensureIosVisitorData({bool forceRefresh = false}) async {
    if (!forceRefresh && _iosVisitorData != null && _iosVisitorData!.isNotEmpty) {
      return _iosVisitorData;
    }
    try {
      final data = await _postPlayerJson(
        'https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false',
        const {
          'context': {
            'client': {
              'clientName': 'IOS',
              'clientVersion': '20.10.4',
              'deviceMake': 'Apple',
              'deviceModel': 'iPhone16,2',
              'osName': 'iPhone',
              'osVersion': '18.3.2.22D82',
              'hl': 'en',
              'gl': 'US',
            },
          },
        },
        const {
          'Content-Type': 'application/json',
          'User-Agent': 'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)',
          'X-YouTube-Client-Name': '5',
          'X-YouTube-Client-Version': '20.10.4',
        },
      );
      final vd = data?['responseContext']?['visitorData'] as String?;
      if (vd != null && vd.isNotEmpty) {
        _iosVisitorData = vd;
        return vd;
      }
    } catch (_) {}
    return null;
  }

  /// Exposes the currently cached stream route name for debugging/tests.
  String? get cachedStreamRouteName => _preferredStreamRoute?.name;

  @override
  String get id => 'innertube';

  @override
  String get displayName => 'YouTube / YT Music';

  @override
  bool supportsTrack(SonaTrack track) =>
      track.sourceType == TrackSourceType.online &&
      !track.id.startsWith('sc_') &&
      !track.id.startsWith('au_');

  @override
  Future<SearchResults> search(String query, {int limit = 20}) {
    return searchWithMode(query, limit: limit, includeMusic: true, includeVideos: true);
  }

  Future<SearchResults> searchWithMode(
    String query, {
    int limit = 20,
    bool includeMusic = true,
    bool includeVideos = true,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const SearchResults();

    if (includeMusic && !includeVideos) {
      return searchMusic(trimmed, limit: limit);
    }
    if (!includeMusic && includeVideos) {
      return searchVideos(trimmed, limit: limit);
    }

    final videoLimit = (limit ~/ 2).clamp(6, 15);
    final results = await Future.wait([
      searchMusic(trimmed, limit: limit),
      searchVideos(trimmed, limit: videoLimit),
    ]);
    final music = results[0];
    final videos = results[1];

    final seenIds = <String>{};
    final mergedTracks = <SonaTrack>[];
    for (final t in [...music.tracks, ...videos.tracks]) {
      if (seenIds.add(t.id)) mergedTracks.add(t);
    }

    return SearchResults(
      tracks: mergedTracks,
      albums: music.albums,
      artists: music.artists,
      playlists: music.playlists,
    );
  }

  Future<SearchResults> searchMusic(String query, {int limit = 20}) async {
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

    // 2. Fallback to public Piped API (music_songs)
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

  Future<SearchResults> searchVideos(String query, {int limit = 20}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const SearchResults();

    // 1. Standard YouTube InnerTube WEB search (captures remixes, covers, phonk, live sets)
    try {
      final resp = await _dio.post<String>(
        'https://www.youtube.com/youtubei/v1/search?prettyPrint=false',
        data: jsonEncode({
          'context': {
            'client': {
              'clientName': 'WEB',
              'clientVersion': '2.20241120.01.00',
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
            'Origin': 'https://www.youtube.com',
            'Referer': 'https://www.youtube.com/',
          },
        ),
      );
      final body = resp.data;
      if (body != null && body.isNotEmpty) {
        final parsed = await Isolate.run(() => parseYouTubeVideoSearchJson(body, limit));
        if (!parsed.isEmpty) return parsed;
      }
    } catch (_) {}

    // 2. Piped video search fallback
    for (final base in _orderedPipedInstances()) {
      try {
        final resp = await _dio.get<String>(
          '$base/search',
          queryParameters: {'q': trimmed, 'filter': 'videos'},
          options: Options(responseType: ResponseType.plain),
        );
        final body = resp.data;
        if (body != null && body.isNotEmpty) {
          final parsed =
              await Isolate.run(() => parsePipedSearchJson(body, limit, isVideo: true));
          if (!parsed.isEmpty) {
            _workingPipedInstance = base;
            return parsed;
          }
        }
      } catch (_) {
        if (_workingPipedInstance == base) _workingPipedInstance = null;
      }
    }

    // 3. Invidious search fallback
    for (final base in _orderedInvidiousInstances()) {
      try {
        final resp = await _dio.get<String>(
          '$base/api/v1/search',
          queryParameters: {'q': trimmed, 'type': 'video'},
          options: Options(responseType: ResponseType.plain),
        );
        final body = resp.data;
        if (body != null && body.isNotEmpty) {
          final parsed = await Isolate.run(() => parseInvidiousSearchJson(body, limit));
          if (!parsed.isEmpty) {
            _workingInvidiousInstance = base;
            return parsed;
          }
        }
      } catch (_) {
        if (_workingInvidiousInstance == base) _workingInvidiousInstance = null;
      }
    }

    return const SearchResults();
  }

  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async {
    return (await resolveStream(track, quality))?.url;
  }

  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {
    if (failedRoute == null || _preferredStreamRoute?.name == failedRoute) {
      _preferredStreamRoute = null;
    }
    if (failedRoute == 'visionOs') {
      _webSessionCookie = null;
      _webSessionVisitorData = null;
      _webSessionFetchedAt = null;
    } else if (failedRoute == 'ios') {
      _iosVisitorData = null;
    }
  }

  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) async {
    final videoId = track.id.startsWith('yt_') ? track.id.substring(3) : track.id;
    lastFailureReason = null;
    final failures = <String>[];

    for (final route in _orderedStreamRoutes()) {
      if (excludeRoutes.contains(route.name)) continue;
      ResolvedStream? resolved;
      try {
        resolved = switch (route) {
          _StreamRoute.visionOs => await _resolveViaVisionOs(videoId, quality),
          _StreamRoute.ios => await _resolveViaIos(videoId, quality),
          _StreamRoute.android => await _resolveViaAndroid(videoId, quality),
          _StreamRoute.androidVr => await _resolveViaAndroidVr(videoId, quality),
          _StreamRoute.tvEmbedded => await _resolveViaTvEmbedded(videoId, quality),
          _StreamRoute.piped => await _resolveViaPiped(videoId, quality),
          _StreamRoute.invidious => await _resolveViaInvidious(videoId, quality),
        };
      } catch (e) {
        resolved = null;
        failures.add('${route.name}: $e');
        debugPrint('InnerTube route ${route.name} failed for $videoId: $e');
      }

      if (resolved != null && resolved.url.isNotEmpty) {
        final probeSw = Stopwatch()..start();
        final probe = await _probeResolvedStream(resolved);
        probeSw.stop();
        final valid = isStreamProbeValid(
          probe: probe,
          expectedDurationMs: track.durationMs,
          isHls: resolved.isHls,
        );
        StreamDiagnosticsLog.instance.record(
          event: valid ? 'probe_ok' : 'probe_reject',
          track: track.title,
          route: route.name,
          statusCode: probe?.statusCode ?? 0,
          contentLength: probe?.totalBytes ?? probe?.contentLength,
          contentType: probe?.contentType,
          elapsedMs: probeSw.elapsedMilliseconds,
        );
        if (!valid) {
          final reason =
              'probe_rejected(status=${probe?.statusCode ?? 0}, bytes=${probe?.totalBytes ?? -1})';
          failures.add('${route.name}: $reason');
          debugPrint('InnerTube route ${route.name} rejected for $videoId: $reason');
          if (_preferredStreamRoute == route) {
            _preferredStreamRoute = null;
          }
          continue;
        }
        _preferredStreamRoute = route;
        return ResolvedStream(
          url: resolved.url,
          codec: resolved.codec,
          bitrateKbps: resolved.bitrateKbps,
          sampleRate: resolved.sampleRate,
          mimeType: resolved.mimeType,
          isHls: resolved.isHls,
          headers: resolved.headers,
          routeName: route.name,
        );
      }
      if (!failures.any((f) => f.startsWith('${route.name}:'))) {
        failures.add('${route.name}: empty');
        debugPrint('InnerTube route ${route.name} returned no stream for $videoId');
      }
      if (_preferredStreamRoute == route) {
        _preferredStreamRoute = null;
      }
    }
    lastFailureReason = failures.join(' | ');
    debugPrint('InnerTube all routes failed for $videoId: $lastFailureReason');
    return null;
  }

  /// Bootstraps anonymous web session cookies + VISITOR_DATA from the embed page.
  Future<void> _ensureWebSession({bool forceRefresh = false}) async {
    final fetchedAt = _webSessionFetchedAt;
    if (!forceRefresh &&
        _webSessionCookie != null &&
        fetchedAt != null &&
        DateTime.now().difference(fetchedAt) < const Duration(minutes: 30)) {
      return;
    }
    const headers = {
      'Cookie': 'PREF=hl=en&tz=UTC; SOCS=CAI',
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    };
    const embedUrl = 'https://www.youtube.com/embed/dQw4w9WgXcQ';
    try {
      String body = '';
      List<String> setCookies = const [];

      if (_useNativeHttp) {
        final nativeResp = await nativeGetText(
          embedUrl,
          headers,
          timeout: const Duration(seconds: 3),
        );
        if (nativeResp != null && nativeResp.body.isNotEmpty) {
          body = nativeResp.body;
          setCookies = nativeResp.setCookies;
        }
      }

      if (body.isEmpty) {
        final resp = await _dio.get<String>(
          embedUrl,
          options: Options(
            responseType: ResponseType.plain,
            sendTimeout: const Duration(seconds: 3),
            receiveTimeout: const Duration(seconds: 3),
            headers: headers,
          ),
        );
        body = resp.data ?? '';
        setCookies = resp.headers.map['set-cookie'] ?? const <String>[];
      }

      final pairs = <String>['PREF=hl=en&tz=UTC', 'SOCS=CAI'];
      for (final c in setCookies) {
        final pair = c.split(';').first.trim();
        if (pair.contains('=')) pairs.add(pair);
      }
      final vd = RegExp(r'"(?:VISITOR_DATA|visitorData)"\s*:\s*"([^"]+)"').firstMatch(body)?.group(1);
      _webSessionCookie = pairs.join('; ');
      _webSessionVisitorData = vd;
      _webSessionFetchedAt = DateTime.now();
    } catch (_) {}
  }

  /// VISIONOS client returns an HLS manifest whose audio-only playlist plays
  /// reliably in libmpv (direct `googlevideo` URLs from IOS/ANDROID get 403).
  Future<ResolvedStream?> _resolveViaVisionOs(String videoId, StreamingQuality quality) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      await _ensureWebSession(forceRefresh: attempt > 0);
      final vd = _webSessionVisitorData;
      final data = await _postPlayerJson(
        'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
        {
          'context': {
            'client': {
              'clientName': 'VISIONOS',
              'clientVersion': '1.02',
              'deviceMake': 'Apple',
              'deviceModel': 'RealityDevice17,1',
              'userAgent': _kVisionOsUserAgent,
              'osName': 'visionOS',
              'osVersion': '26.5.23O471',
              'hl': 'en',
              'timeZone': 'UTC',
              'utcOffsetMinutes': 0,
            },
          },
          'videoId': videoId,
          'playbackContext': {
            'contentPlaybackContext': {'html5Preference': 'HTML5_PREF_WANTS'},
          },
          'contentCheckOk': true,
          'racyCheckOk': true,
        },
        {
          'Content-Type': 'application/json',
          'User-Agent': _kVisionOsUserAgent,
          'Origin': 'https://www.youtube.com',
          'X-YouTube-Client-Name': '101',
          'X-YouTube-Client-Version': '1.02',
          if (_webSessionCookie != null) 'Cookie': _webSessionCookie!,
          if (vd != null && vd.isNotEmpty) 'X-Goog-Visitor-Id': vd,
        },
      );
      final status = data?['playabilityStatus']?['status'] as String?;
      final hlsUrl = data?['streamingData']?['hlsManifestUrl'] as String?;
      if (hlsUrl != null && hlsUrl.isNotEmpty) {
        final audioUrl = await _pickHlsAudioPlaylist(hlsUrl, quality);
        return ResolvedStream(
          url: audioUrl ?? hlsUrl,
          codec: 'AAC',
          bitrateKbps: quality == StreamingQuality.kbps192 ? 128 : 192,
          mimeType: 'application/x-mpegURL',
          isHls: true,
          headers: {
            'User-Agent': _kVisionOsUserAgent,
            'Origin': 'https://www.youtube.com',
            'Referer': 'https://www.youtube.com/',
            if (_webSessionCookie != null) 'Cookie': _webSessionCookie!,
          },
        );
      }
      if (status == 'LOGIN_REQUIRED' && attempt == 0) continue;
      break;
    }
    return null;
  }

  Future<String?> _pickHlsAudioPlaylist(String masterUrl, StreamingQuality quality) async {
    const headers = {'User-Agent': _kVisionOsUserAgent};
    try {
      String? body;
      if (_useNativeHttp) {
        final nativeResp = await nativeGetText(
          masterUrl,
          headers,
          timeout: const Duration(seconds: 3),
        );
        if (nativeResp != null && nativeResp.body.isNotEmpty) {
          body = nativeResp.body;
        }
      }
      if (body == null || body.isEmpty) {
        final resp = await _dio.get<String>(
          masterUrl,
          options: Options(
            responseType: ResponseType.plain,
            sendTimeout: const Duration(seconds: 3),
            receiveTimeout: const Duration(seconds: 3),
            headers: headers,
          ),
        );
        body = resp.data;
      }
      return pickHlsAudioRendition(body ?? '', preferLow: quality == StreamingQuality.kbps192);
    } catch (_) {
      return null;
    }
  }

  Future<ResolvedStream?> _resolveViaAndroid(String videoId, StreamingQuality quality) async {
    final data = await _postPlayerJson(
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
      {
        'context': {
          'client': {
            'clientName': 'ANDROID',
            'clientVersion': '20.10.38',
            'androidSdkVersion': 35,
            'hl': 'en',
            'gl': 'US',
          },
        },
        'videoId': videoId,
        'contentCheckOk': true,
        'racyCheckOk': true,
      },
      const {
        'Content-Type': 'application/json',
        'User-Agent': 'com.google.android.youtube/20.10.38 (Linux; U; Android 15) gzip',
        'X-YouTube-Client-Name': '3',
        'X-YouTube-Client-Version': '20.10.38',
      },
    );
    final formats = data?['streamingData']?['adaptiveFormats'];
    if (formats is List) {
      final resolved = pickBestAudioFormat(formats, quality);
      if (resolved != null) {
        return ResolvedStream(
          url: resolved.url,
          codec: resolved.codec,
          bitrateKbps: resolved.bitrateKbps,
          sampleRate: resolved.sampleRate,
          mimeType: resolved.mimeType,
          isHls: resolved.isHls,
          headers: const {
            'User-Agent': 'com.google.android.youtube/20.10.38 (Linux; U; Android 15) gzip',
          },
        );
      }
    }
    return null;
  }

  Future<ResolvedStream?> _resolveViaAndroidVr(String videoId, StreamingQuality quality) async {
    final data = await _postPlayerJson(
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
      {
        'context': {
          'client': {
            'clientName': 'ANDROID_VR',
            'clientVersion': '1.61.48',
            'deviceMake': 'Oculus',
            'deviceModel': 'Quest 3',
            'osName': 'Android',
            'osVersion': '12L',
            'androidSdkVersion': 32,
            'hl': 'en',
            'gl': 'US',
          },
        },
        'videoId': videoId,
        'contentCheckOk': true,
        'racyCheckOk': true,
      },
      const {
        'Content-Type': 'application/json',
        'User-Agent':
            'com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip',
        'X-YouTube-Client-Name': '28',
        'X-YouTube-Client-Version': '1.61.48',
      },
    );
    final formats = data?['streamingData']?['adaptiveFormats'];
    if (formats is List) {
      final resolved = pickBestAudioFormat(formats, quality);
      if (resolved != null) {
        return ResolvedStream(
          url: resolved.url,
          codec: resolved.codec,
          bitrateKbps: resolved.bitrateKbps,
          sampleRate: resolved.sampleRate,
          mimeType: resolved.mimeType,
          isHls: resolved.isHls,
          headers: const {
            'User-Agent':
                'com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip',
          },
        );
      }
    }
    return null;
  }

  Future<ResolvedStream?> _resolveViaIos(String videoId, StreamingQuality quality) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final vd = await _ensureIosVisitorData(forceRefresh: attempt > 0);
      final data = await _postPlayerJson(
        'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
        {
          'context': {
            'client': {
              'clientName': 'IOS',
              'clientVersion': '20.10.4',
              'deviceMake': 'Apple',
              'deviceModel': 'iPhone16,2',
              'osName': 'iPhone',
              'osVersion': '18.3.2.22D82',
              if (vd != null && vd.isNotEmpty) 'visitorData': vd,
              'hl': 'en',
              'gl': 'US',
            },
          },
          'videoId': videoId,
          'contentCheckOk': true,
          'racyCheckOk': true,
        },
        {
          'Content-Type': 'application/json',
          'User-Agent': 'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)',
          'X-YouTube-Client-Name': '5',
          'X-YouTube-Client-Version': '20.10.4',
          if (vd != null && vd.isNotEmpty) 'X-Goog-Visitor-Id': vd,
        },
      );
      final status = data?['playabilityStatus']?['status'] as String?;
      final formats = data?['streamingData']?['adaptiveFormats'];
      if (formats is List) {
        final resolved = pickBestAudioFormat(formats, quality);
        if (resolved != null) {
          return ResolvedStream(
            url: resolved.url,
            codec: resolved.codec,
            bitrateKbps: resolved.bitrateKbps,
            sampleRate: resolved.sampleRate,
            mimeType: resolved.mimeType,
            isHls: resolved.isHls,
            headers: const {
              'User-Agent':
                  'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)',
            },
          );
        }
      }
      if (status == 'LOGIN_REQUIRED' && attempt == 0) {
        continue;
      }
      break;
    }
    return null;
  }

  Future<ResolvedStream?> _resolveViaTvEmbedded(String videoId, StreamingQuality quality) async {
    const tvHeaders = {
      'Content-Type': 'application/json',
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
      'Origin': 'https://www.youtube.com',
      'Referer': 'https://www.youtube.com/',
    };
    final data = await _postPlayerJson(
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
      {
        'context': {
          'client': {
            'clientName': 'TVHTML5_SIMPLY_EMBEDDED_PLAYER',
            'clientVersion': '2.0',
            'hl': 'en',
            'gl': 'US',
          },
          'thirdParty': {
            'embedUrl': 'https://www.youtube.com/',
          },
        },
        'videoId': videoId,
      },
      tvHeaders,
    );
    final formats = data?['streamingData']?['adaptiveFormats'];
    if (formats is List) {
      final resolved = pickBestAudioFormat(formats, quality);
      if (resolved != null) {
        return ResolvedStream(
          url: resolved.url,
          codec: resolved.codec,
          bitrateKbps: resolved.bitrateKbps,
          sampleRate: resolved.sampleRate,
          mimeType: resolved.mimeType,
          isHls: resolved.isHls,
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
            'Origin': 'https://www.youtube.com',
            'Referer': 'https://www.youtube.com/',
          },
        );
      }
    }
    return null;
  }

  Future<ResolvedStream?> _resolveViaPiped(String videoId, StreamingQuality quality) async {
    for (final base in _orderedPipedInstances().take(2)) {
      try {
        final resp = await _dio.get<Map<String, dynamic>>(
          '$base/streams/$videoId',
          options: Options(
            sendTimeout: const Duration(milliseconds: 2500),
            receiveTimeout: const Duration(milliseconds: 2500),
          ),
        );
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

  Future<ResolvedStream?> _resolveViaInvidious(String videoId, StreamingQuality quality) async {
    for (final base in _orderedInvidiousInstances().take(2)) {
      try {
        final resp = await _dio.get<Map<String, dynamic>>(
          '$base/api/v1/videos/$videoId',
          options: Options(
            sendTimeout: const Duration(milliseconds: 2500),
            receiveTimeout: const Duration(milliseconds: 2500),
          ),
        );
        final formats = resp.data?['adaptiveFormats'];
        if (formats is List) {
          final resolved = pickBestInvidiousAudioFormat(formats, quality);
          if (resolved != null) {
            _workingInvidiousInstance = base;
            return resolved;
          }
        }
      } catch (_) {
        if (_workingInvidiousInstance == base) _workingInvidiousInstance = null;
      }
    }
    return null;
  }

  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) async {
    if (albumId.startsWith('VL') || albumId.startsWith('PL') || albumId.startsWith('RDCLAK')) {
      final fetched = await fetchPlaylist(albumId);
      if (fetched != null && fetched.tracks.isNotEmpty) return fetched.tracks;
    }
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

  /// Fetches a full YouTube / YouTube Music playlist with continuation pagination
  /// (supports 100-500+ tracks) and Piped `/playlists/:id` fallback.
  Future<FetchedRemotePlaylist?> fetchPlaylist(
    String playlistId, {
    CancelToken? cancelToken,
    int maxTracks = 500,
  }) async {
    final trimmed = playlistId.trim();
    if (trimmed.isEmpty) return null;
    final rawId = trimmed.startsWith('VL') ? trimmed.substring(2) : trimmed;
    final browseId = trimmed.startsWith('MPREb_') || trimmed.startsWith('VL') ? trimmed : 'VL$rawId';

    // 1. InnerTube WEB_REMIX browse + continuation pagination
    final ytMusicPlaylist = await _fetchInnerTubePlaylist(
      endpoint: 'https://music.youtube.com/youtubei/v1/browse?prettyPrint=false',
      client: const {
        'clientName': 'WEB_REMIX',
        'clientVersion': '1.20241118.01.00',
        'hl': 'en',
        'gl': 'US',
      },
      browseId: browseId,
      fallbackId: rawId,
      maxTracks: maxTracks,
      cancelToken: cancelToken,
    );
    if (ytMusicPlaylist != null && ytMusicPlaylist.tracks.isNotEmpty) {
      return ytMusicPlaylist;
    }

    // 2. Standard YouTube WEB browse (handles regular YT playlists reliably)
    final ytWebPlaylist = await _fetchInnerTubePlaylist(
      endpoint: 'https://www.youtube.com/youtubei/v1/browse?prettyPrint=false',
      client: const {
        'clientName': 'WEB',
        'clientVersion': '2.20241120.01.00',
        'hl': 'en',
        'gl': 'US',
      },
      browseId: browseId,
      fallbackId: rawId,
      maxTracks: maxTracks,
      cancelToken: cancelToken,
    );
    if (ytWebPlaylist != null && ytWebPlaylist.tracks.isNotEmpty) {
      return ytWebPlaylist;
    }

    // 3. Fallback to Piped /playlists/:id (+ /nextpage pagination)
    for (final base in _orderedPipedInstances()) {
      if (cancelToken?.isCancelled == true) return null;
      try {
        final resp = await _dio.get<String>(
          '$base/playlists/$rawId',
          options: Options(responseType: ResponseType.plain),
          cancelToken: cancelToken,
        );
        final body = resp.data;
        if (body == null || body.isEmpty) continue;
        final first = await Isolate.run(() => parsePipedPlaylistJson(body, rawId));
        if (first.tracks.isEmpty) continue;

        final allTracks = <SonaTrack>[...first.tracks];
        final seenIds = allTracks.map((t) => t.id).toSet();
        String? nextPage = first.continuation;
        var pages = 1;
        while (nextPage != null &&
            nextPage.isNotEmpty &&
            allTracks.length < maxTracks &&
            pages < 25 &&
            cancelToken?.isCancelled != true) {
          pages++;
          try {
            final pageResp = await _dio.get<String>(
              '$base/nextpage/playlists/$rawId',
              queryParameters: {'nextpage': nextPage},
              options: Options(responseType: ResponseType.plain),
              cancelToken: cancelToken,
            );
            final pageBody = pageResp.data;
            if (pageBody == null || pageBody.isEmpty) break;
            final page = await Isolate.run(() => parsePipedPlaylistJson(pageBody, rawId));
            var added = 0;
            for (final t in page.tracks) {
              if (allTracks.length >= maxTracks) break;
              if (seenIds.add(t.id)) {
                allTracks.add(t);
                added++;
              }
            }
            nextPage = added > 0 ? page.continuation : null;
          } catch (_) {
            break;
          }
        }

        _workingPipedInstance = base;
        return FetchedRemotePlaylist(
          id: rawId,
          title: first.title ?? 'YouTube Playlist',
          artworkUrl: first.artworkUrl,
          tracks: allTracks,
        );
      } catch (_) {
        if (_workingPipedInstance == base) _workingPipedInstance = null;
      }
    }

    return null;
  }

  Future<FetchedRemotePlaylist?> _fetchInnerTubePlaylist({
    required String endpoint,
    required Map<String, dynamic> client,
    required String browseId,
    required String fallbackId,
    required int maxTracks,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.post<String>(
        endpoint,
        data: jsonEncode({
          'context': {'client': client},
          'browseId': browseId,
        }),
        options: Options(
          responseType: ResponseType.plain,
          headers: const {'Content-Type': 'application/json'},
        ),
        cancelToken: cancelToken,
      );
      final body = resp.data;
      if (body == null || body.isEmpty) return null;

      final firstPage = await Isolate.run(() => parseInnerTubePlaylistPageJson(body));
      final allTracks = <SonaTrack>[];
      final seenIds = <String>{};
      for (final t in firstPage.tracks) {
        if (allTracks.length >= maxTracks) break;
        if (seenIds.add(t.id)) allTracks.add(t);
      }

      final seenTokens = <String>{};
      String? token = firstPage.continuation;
      var pageCount = 1;
      while (token != null &&
          token.isNotEmpty &&
          allTracks.length < maxTracks &&
          pageCount < 25 &&
          seenTokens.add(token) &&
          cancelToken?.isCancelled != true) {
        pageCount++;
        try {
          final pageResp = await _dio.post<String>(
            endpoint,
            data: jsonEncode({
              'context': {'client': client},
              'continuation': token,
            }),
            options: Options(
              responseType: ResponseType.plain,
              headers: const {'Content-Type': 'application/json'},
            ),
            cancelToken: cancelToken,
          );
          final pageBody = pageResp.data;
          if (pageBody == null || pageBody.isEmpty) break;
          final page = await Isolate.run(() => parseInnerTubePlaylistPageJson(pageBody));
          var added = 0;
          for (final t in page.tracks) {
            if (allTracks.length >= maxTracks) break;
            if (seenIds.add(t.id)) {
              allTracks.add(t);
              added++;
            }
          }
          token = added > 0 ? page.continuation : null;
        } catch (_) {
          break;
        }
      }

      if (allTracks.isEmpty) return null;
      return FetchedRemotePlaylist(
        id: fallbackId,
        title: firstPage.title ?? 'YouTube Playlist',
        artworkUrl: firstPage.artworkUrl,
        tracks: allTracks,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Parsed playlist page with optional continuation token.
class PlaylistPageResult {
  const PlaylistPageResult({
    this.title,
    this.artworkUrl,
    this.tracks = const [],
    this.continuation,
  });

  final String? title;
  final String? artworkUrl;
  final List<SonaTrack> tracks;
  final String? continuation;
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
        for (final entry in node.entries) {
          // Skip unrelated recommendation/Shorts shelves in YouTube WEB search results
          if (entry.key == 'shelfRenderer' || entry.key == 'reelShelfRenderer') {
            continue;
          }
          walk(entry.value);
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

/// Parses standard YouTube `WEB` search JSON (`videoRenderer` entries) for remixes/covers/phonk.
SearchResults parseYouTubeVideoSearchJson(String rawJson, int limit) {
  final tracks = <SonaTrack>[];
  final seen = <String>{};
  try {
    final root = jsonDecode(rawJson);
    void walk(dynamic node) {
      if (tracks.length >= limit) return;
      if (node is Map<String, dynamic>) {
        final vr = node['videoRenderer'];
        if (vr is Map<String, dynamic>) {
          final parsed = _parseVideoRenderer(vr);
          if (parsed != null && seen.add(parsed.id) && tracks.length < limit) {
            tracks.add(parsed);
          }
        }
        for (final entry in node.entries) {
          // Skip unrelated recommendation/Shorts shelves in YouTube WEB search results
          if (entry.key == 'shelfRenderer' || entry.key == 'reelShelfRenderer') {
            continue;
          }
          walk(entry.value);
        }
      } else if (node is List) {
        for (final item in node) {
          walk(item);
        }
      }
    }

    walk(root);
  } catch (_) {}
  return SearchResults(tracks: tracks);
}

/// Parses a single YouTube or YT Music playlist browse/continuation page.
PlaylistPageResult parseInnerTubePlaylistPageJson(String rawJson) {
  String? title;
  String? artworkUrl;
  String? continuation;
  final tracks = <SonaTrack>[];
  final seenIds = <String>{};

  try {
    final root = jsonDecode(rawJson);
    if (root is Map<String, dynamic>) {
      final header = root['header']?['musicDetailHeaderRenderer'] ??
          root['header']?['musicEditablePlaylistDetailHeaderRenderer']?['header']
              ?['musicDetailHeaderRenderer'] ??
          root['header']?['musicResponsiveHeaderRenderer'] ??
          root['header']?['playlistHeaderRenderer'] ??
          root['header']?['pageHeaderRenderer'];
      if (header is Map<String, dynamic>) {
        title = _readTextObject(header['title']) ?? header['pageTitle'] as String?;
        final thumbs = header['thumbnail']?['croppedSquareThumbnailRenderer']?['thumbnail']
                ?['thumbnails'] as List? ??
            header['thumbnail']?['musicThumbnailRenderer']?['thumbnail']?['thumbnails'] as List? ??
            header['playlistHeaderBanner']?['heroPlaylistThumbnailRenderer']?['thumbnail']
                ?['thumbnails'] as List?;
        if (thumbs != null && thumbs.isNotEmpty) {
          artworkUrl = thumbs.last['url'] as String?;
        }
      }
      if (title == null || title.isEmpty) {
        title = root['metadata']?['playlistMetadataRenderer']?['title'] as String?;
      }
    }

    void walk(dynamic node) {
      if (node is Map<String, dynamic>) {
        final mrl = node['musicResponsiveListItemRenderer'];
        if (mrl is Map<String, dynamic>) {
          final parsed = _parseResponsiveItem(mrl);
          if (parsed != null && seenIds.add(parsed.id)) {
            tracks.add(parsed);
          }
        }
        final pvr = node['playlistVideoRenderer'];
        if (pvr is Map<String, dynamic>) {
          final parsed = _parseVideoRenderer(pvr);
          if (parsed != null && seenIds.add(parsed.id)) {
            tracks.add(parsed);
          }
        }
        if (continuation == null) {
          final nextCont = node['nextContinuationData']?['continuation'] as String?;
          if (nextCont != null && nextCont.isNotEmpty) {
            continuation = nextCont;
          } else {
            final cir = node['continuationItemRenderer'];
            if (cir is Map<String, dynamic>) {
              final token = cir['continuationEndpoint']?['continuationCommand']?['token']
                  as String?;
              if (token != null && token.isNotEmpty) {
                continuation = token;
              }
            }
          }
        }
        for (final entry in node.entries) {
          // Skip unrelated recommendation/Shorts shelves in YouTube WEB search results
          if (entry.key == 'shelfRenderer' || entry.key == 'reelShelfRenderer') {
            continue;
          }
          walk(entry.value);
        }
      } else if (node is List) {
        for (final item in node) {
          walk(item);
        }
      }
    }

    walk(root);
  } catch (_) {}

  return PlaylistPageResult(
    title: title,
    artworkUrl: artworkUrl,
    tracks: tracks,
    continuation: continuation,
  );
}

PlaylistPageResult parsePipedPlaylistJson(String rawJson, String playlistId) {
  String? title;
  String? artworkUrl;
  String? continuation;
  final tracks = <SonaTrack>[];
  try {
    final map = jsonDecode(rawJson) as Map<String, dynamic>;
    title = map['name'] as String?;
    artworkUrl = map['thumbnailUrl'] as String?;
    continuation = map['nextpage'] as String?;
    final items = map['relatedStreams'] as List? ?? const [];
    for (final item in items) {
      if (item is! Map<String, dynamic>) continue;
      final url = item['url'] as String? ?? '';
      final vid = RegExp(r'v=([A-Za-z0-9_-]{11})').firstMatch(url)?.group(1);
      if (vid == null) continue;
      final tTitle = (item['title'] as String? ?? '').trim();
      if (tTitle.isEmpty) continue;
      final durSec = (item['duration'] as num?)?.toInt() ?? 0;
      if (durSec <= 0) continue;
      final artist = _cleanChannelName((item['uploaderName'] as String?) ?? 'Unknown Artist');
      final split = splitArtistAndTitle(tTitle, artist);
      tracks.add(SonaTrack(
        id: 'yt_$vid',
        sourceType: TrackSourceType.online,
        title: split.$2,
        artist: split.$1,
        album: title ?? 'YouTube Playlist',
        albumId: playlistId,
        durationMs: durSec * 1000,
        format: 'STREAM',
        artworkUrl: item['thumbnail'] as String?,
        addedAt: DateTime.now(),
      ));
    }
  } catch (_) {}
  return PlaylistPageResult(
    title: title,
    artworkUrl: artworkUrl,
    tracks: tracks,
    continuation: continuation,
  );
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
      final strapRuns = header['straplineTextOne']?['runs'] as List?;
      if (strapRuns != null && strapRuns.isNotEmpty) {
        final joined = strapRuns.map((e) => e['text'] as String? ?? '').join('').trim();
        if (joined.isNotEmpty) albumArtist = joined;
      }
      final sRuns = header['subtitle']?['runs'] as List?;
      if (sRuns != null && sRuns.isNotEmpty && albumArtist == 'Unknown Artist') {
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

SonaTrack? _parseVideoRenderer(Map<String, dynamic> vr) {
  final videoId = vr['videoId'] as String?;
  if (videoId == null || videoId.isEmpty) return null;
  final rawTitle = _readTextObject(vr['title']) ?? '';
  if (rawTitle.isEmpty) return null;

  final durText = _readTextObject(vr['lengthText']) ?? '';
  final durationMs = durText.isNotEmpty
      ? _parseDurationMs(durText)
      : ((int.tryParse(vr['lengthSeconds']?.toString() ?? '') ?? 0) * 1000);
  if (durationMs <= 0) return null; // Skip livestreams

  final rawArtist = _readTextObject(vr['ownerText']) ??
      _readTextObject(vr['shortBylineText']) ??
      _readTextObject(vr['longBylineText']) ??
      'YouTube';
  final cleanedArtist = _cleanChannelName(rawArtist);
  final (artist, title) = splitArtistAndTitle(rawTitle, cleanedArtist);

  final thumbs = vr['thumbnail']?['thumbnails'] as List?;
  final art = thumbs?.isNotEmpty == true ? (thumbs!.last['url'] as String?) : null;

  return SonaTrack(
    id: 'yt_$videoId',
    sourceType: TrackSourceType.online,
    title: title,
    artist: artist,
    album: 'YouTube',
    durationMs: durationMs,
    format: 'STREAM',
    artworkUrl: art,
    addedAt: DateTime.now(),
    isVideoTrack: true,
  );
}

String? _readTextObject(dynamic obj) {
  if (obj is String) return obj.trim();
  if (obj is Map<String, dynamic>) {
    final simple = obj['simpleText'] as String?;
    if (simple != null && simple.isNotEmpty) return simple.trim();
    final runs = obj['runs'] as List?;
    if (runs != null && runs.isNotEmpty) {
      return runs.map((r) => r['text'] as String? ?? '').join('').trim();
    }
    final content = obj['content'] as String?;
    if (content != null && content.isNotEmpty) return content.trim();
  }
  return null;
}

String _cleanChannelName(String name) {
  var out = name.trim();
  if (out.endsWith(' - Topic')) {
    out = out.substring(0, out.length - 8).trim();
  }
  if (out.endsWith('VEVO')) {
    out = out.substring(0, out.length - 4).trim();
  }
  return out.isEmpty ? 'YouTube' : out;
}

/// Splits `"Artist - Title"` / `"Artist — Title"` video titles when present.
(String artist, String title) splitArtistAndTitle(String rawTitle, String fallbackArtist) {
  for (final sep in const [' — ', ' – ', ' - ']) {
    final idx = rawTitle.indexOf(sep);
    if (idx > 0 && idx < rawTitle.length - sep.length) {
      final left = rawTitle.substring(0, idx).trim();
      final right = rawTitle.substring(idx + sep.length).trim();
      if (left.isNotEmpty && right.isNotEmpty && left.length <= 60) {
        return (left, right);
      }
    }
  }
  return (fallbackArtist, rawTitle.trim());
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
    String? browseArtist;
    for (final r in runs) {
      final bId = r['navigationEndpoint']?['browseEndpoint']?['browseId'] as String?;
      final text = (r['text'] as String? ?? '').trim();
      if (bId != null && bId.startsWith('MPREb_')) {
        albumId = bId;
      } else if (browseArtist == null &&
          bId != null &&
          bId.startsWith('UC') &&
          text.isNotEmpty &&
          _parseDurationMs(text) == 0) {
        browseArtist = text;
      }
    }
    if (browseArtist != null && browseArtist.isNotEmpty) {
      artist = browseArtist;
    }
    final textParts = runs
        .map((r) => (r['text'] as String? ?? '').trim())
        .where((s) => s.isNotEmpty && s != '•' && s != '&' && s != ',')
        .toList();
    final metaParts = <String>[];
    for (final part in textParts) {
      final lower = part.toLowerCase();
      if (lower == 'song' ||
          lower == 'video' ||
          lower == 'песня' ||
          lower == 'видео' ||
          lower == 'трек') {
        continue;
      }
      final maybeDur = _parseDurationMs(part);
      if (maybeDur > 0) {
        durationMs = maybeDur;
        continue;
      }
      if (RegExp(r'\b(views|plays|watching|просмотр|прослуш)', caseSensitive: false)
          .hasMatch(part)) {
        continue;
      }
      metaParts.add(part);
    }
    if (metaParts.isNotEmpty) {
      var albumIdx = 1;
      if (browseArtist == null) {
        artist = metaParts.first;
      } else if (metaParts.first != browseArtist) {
        albumIdx = 0;
      }
      if (metaParts.length > albumIdx) {
        final candidateAlbum = metaParts[albumIdx];
        if (candidateAlbum.isNotEmpty && candidateAlbum != artist) {
          album = candidateAlbum;
        }
      }
    }
  }

  if (durationMs == 0) {
    final fixed = item['fixedColumns'] as List?;
    if (fixed != null && fixed.isNotEmpty) {
      final runs =
          fixed[0]?['musicResponsiveListItemFixedColumnRenderer']?['text']?['runs'] as List?;
      if (runs != null && runs.isNotEmpty) {
        durationMs = _parseDurationMs(runs.first['text'] as String? ?? '');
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

SearchResults parsePipedSearchJson(String rawJson, int limit, {bool isVideo = false}) {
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
      final rawTitle = (item['title'] as String? ?? '').trim();
      if (rawTitle.isEmpty) continue;
      final durSec = (item['duration'] as num?)?.toInt() ?? 0;
      if (isVideo && durSec <= 0) continue;
      final rawArtist = _cleanChannelName((item['uploaderName'] as String?) ?? 'Unknown Artist');
      final (artist, title) = isVideo ? splitArtistAndTitle(rawTitle, rawArtist) : (rawArtist, rawTitle);
      tracks.add(SonaTrack(
        id: 'yt_$vid',
        sourceType: TrackSourceType.online,
        title: title,
        artist: artist,
        album: isVideo ? 'YouTube' : 'YouTube Music',
        durationMs: durSec > 0 ? durSec * 1000 : 180000,
        format: 'STREAM',
        artworkUrl: item['thumbnail'] as String?,
        addedAt: DateTime.now(),
        isVideoTrack: isVideo,
      ));
    }
  } catch (_) {}
  return SearchResults(tracks: tracks);
}

SearchResults parseInvidiousSearchJson(String rawJson, int limit) {
  final tracks = <SonaTrack>[];
  try {
    final list = jsonDecode(rawJson);
    if (list is! List) return const SearchResults();
    for (final item in list) {
      if (tracks.length >= limit) break;
      if (item is! Map<String, dynamic>) continue;
      final vid = item['videoId'] as String?;
      if (vid == null || vid.isEmpty) continue;
      final rawTitle = (item['title'] as String? ?? '').trim();
      if (rawTitle.isEmpty) continue;
      final durSec = (item['lengthSeconds'] as num?)?.toInt() ?? 0;
      if (durSec <= 0) continue;
      final rawArtist = _cleanChannelName((item['author'] as String?) ?? 'YouTube');
      final (artist, title) = splitArtistAndTitle(rawTitle, rawArtist);
      final thumbs = item['videoThumbnails'] as List?;
      final art = thumbs?.isNotEmpty == true ? (thumbs!.first['url'] as String?) : null;
      tracks.add(SonaTrack(
        id: 'yt_$vid',
        sourceType: TrackSourceType.online,
        title: title,
        artist: artist,
        album: 'YouTube',
        durationMs: durSec * 1000,
        format: 'STREAM',
        artworkUrl: art,
        addedAt: DateTime.now(),
        isVideoTrack: true,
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
    final mime = (fmt['mimeType'] as String?) ?? (fmt['type'] as String?) ?? '';
    if (!mime.startsWith('audio/')) continue;
    final url = fmt['url'] as String?;
    if (url == null || url.isEmpty) continue;
    if (best == null) {
      best = fmt;
      continue;
    }
    final curBr = int.tryParse(fmt['bitrate']?.toString() ?? '') ?? 0;
    final bestBr = int.tryParse(best['bitrate']?.toString() ?? '') ?? 0;
    if ((curBr - target).abs() < (bestBr - target).abs()) {
      best = fmt;
    }
  }
  if (best == null) return null;
  final mime = (best['mimeType'] as String?) ?? (best['type'] as String?) ?? '';
  final bitrate = int.tryParse(best['bitrate']?.toString() ?? '');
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

ResolvedStream? pickBestInvidiousAudioFormat(List<dynamic> formats, StreamingQuality quality) {
  return pickBestAudioFormat(formats, quality);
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

/// Pure selector for extracting an audio-only rendition URI from an HLS master
/// playlist (`#EXT-X-MEDIA:...TYPE=AUDIO...`). Handles any attribute order
/// (YouTube places `URI="..."` before `TYPE=AUDIO`).
String? pickHlsAudioRendition(String m3u8Content, {bool preferLow = false}) {
  final candidates = <({String uri, int groupRank, bool isDefault})>[];
  final uriRegex = RegExp(r'URI="([^"]+)"');
  final groupRegex = RegExp(r'GROUP-ID="([^"]+)"');

  for (final rawLine in m3u8Content.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (!line.startsWith('#EXT-X-MEDIA:') || !line.contains('TYPE=AUDIO')) continue;
    final uriMatch = uriRegex.firstMatch(line);
    final uri = uriMatch?.group(1);
    if (uri == null || uri.isEmpty) continue;

    final groupId = groupRegex.firstMatch(line)?.group(1) ?? '';
    final numericGroup = int.tryParse(RegExp(r'\d+').firstMatch(groupId)?.group(0) ?? '') ?? 0;
    final isDefault = line.contains('DEFAULT=YES');
    candidates.add((uri: uri, groupRank: numericGroup, isDefault: isDefault));
  }

  if (candidates.isEmpty) return null;

  candidates.sort((a, b) {
    if (a.isDefault != b.isDefault) return a.isDefault ? -1 : 1;
    return preferLow ? a.groupRank.compareTo(b.groupRank) : b.groupRank.compareTo(a.groupRank);
  });
  return candidates.first.uri;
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
