import 'dart:async';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:sona/core/rust/sona_rust_bridge.dart';

class LrcLine {
  const LrcLine({
    required this.timestamp,
    required this.text,
  });

  final Duration timestamp;
  final String text;
}

class LyricsResult {
  const LyricsResult({
    this.syncedLines = const [],
    this.rawLrc,
    this.plainLyrics,
  });

  final List<LrcLine> syncedLines;
  final String? rawLrc;
  final String? plainLyrics;

  bool get hasSynced => syncedLines.isNotEmpty;
  bool get isEmpty => syncedLines.isEmpty && (plainLyrics == null || plainLyrics!.trim().isEmpty);

  int activeIndexAt(Duration position) {
    if (syncedLines.isEmpty) return -1;
    var low = 0;
    var high = syncedLines.length - 1;
    var result = -1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (syncedLines[mid].timestamp <= position) {
        result = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return result;
  }
}

/// Parses standard LRC timestamps (`[mm:ss.xx]` / `[mm:ss.xxx]`).
List<LrcLine> parseLrcString(String rawLrc) {
  final reg = RegExp(r'\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]');
  final out = <LrcLine>[];
  for (final rawLine in rawLrc.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    final matches = reg.allMatches(line).toList();
    if (matches.isEmpty) continue;
    final text = line.replaceAll(reg, '').trim();
    if (text.isEmpty) continue;
    for (final m in matches) {
      final mins = int.tryParse(m.group(1) ?? '0') ?? 0;
      final secs = int.tryParse(m.group(2) ?? '0') ?? 0;
      final fracRaw = m.group(3) ?? '0';
      final ms = fracRaw.length == 1
          ? int.parse(fracRaw) * 100
          : fracRaw.length == 2
              ? int.parse(fracRaw) * 10
              : int.parse(fracRaw.padRight(3, '0').substring(0, 3));
      out.add(LrcLine(
        timestamp: Duration(minutes: mins, seconds: secs, milliseconds: ms),
        text: text,
      ));
    }
  }
  out.sort((a, b) => a.timestamp.compareTo(b.timestamp));
  return out;
}

class LrclibLyricsService {
  LrclibLyricsService({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              baseUrl: 'https://lrclib.net',
              connectTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 8),
              headers: const {'User-Agent': 'SonaPlayer/0.1.0 (https://github.com/Akira-vs96/sona)'},
            ));

  final Dio _dio;

  Future<List<LrcLine>> _parseLrcFast(String rawLrc) async {
    if (SonaRustBridge.isNativeAvailable && rawLrc.length >= 256) {
      final native = await SonaRustBridge.parseLrc(rawLrc);
      if (native != null) {
        return native
            .map((l) => LrcLine(timestamp: Duration(milliseconds: l.timestampMs), text: l.text))
            .toList(growable: false);
      }
    }
    return Isolate.run(() => parseLrcString(rawLrc));
  }

  Future<LyricsResult> fetchLyrics({
    required String title,
    required String artist,
    String? album,
    int? durationSeconds,
  }) async {
    try {
      final params = <String, dynamic>{
        'track_name': title,
        'artist_name': artist,
      };
      if (album != null && album.isNotEmpty && album != 'Unknown Album') {
        params['album_name'] = album;
      }
      if (durationSeconds != null && durationSeconds > 0) {
        params['duration'] = durationSeconds;
      }
      final resp = await _dio.get<Map<String, dynamic>>('/api/get', queryParameters: params);
      final data = resp.data;
      if (data != null) {
        final rawLrc = data['syncedLyrics'] as String?;
        final plain = data['plainLyrics'] as String?;
        if (rawLrc != null && rawLrc.trim().isNotEmpty) {
          final parsed = await _parseLrcFast(rawLrc);
          return LyricsResult(syncedLines: parsed, rawLrc: rawLrc, plainLyrics: plain);
        }
        if (plain != null && plain.trim().isNotEmpty) {
          return LyricsResult(plainLyrics: plain);
        }
      }
    } catch (_) {
      // Fallback to search endpoint below
    }

    try {
      final resp = await _dio.get<List<dynamic>>(
        '/api/search',
        queryParameters: {'q': '$artist $title'},
      );
      final items = resp.data ?? const [];
      for (final item in items) {
        if (item is! Map<String, dynamic>) continue;
        final rawLrc = item['syncedLyrics'] as String?;
        final plain = item['plainLyrics'] as String?;
        if (rawLrc != null && rawLrc.trim().isNotEmpty) {
          final parsed = await _parseLrcFast(rawLrc);
          return LyricsResult(syncedLines: parsed, rawLrc: rawLrc, plainLyrics: plain);
        }
        if (plain != null && plain.trim().isNotEmpty) {
          return LyricsResult(plainLyrics: plain);
        }
      }
    } catch (_) {}

    return const LyricsResult();
  }
}
