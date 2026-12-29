import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/audio/sona_stream_proxy.dart';
import 'package:sona/core/audio/stream_diagnostics_log.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sources/native_http_post.dart';

Uint8List _makeBytes(int length) {
  final data = Uint8List(length);
  for (var i = 0; i < length; i++) {
    data[i] = i % 251;
  }
  return data;
}

Future<({int status, String? contentRange, String? contentLength, Uint8List body})> _httpGet(
  Uri uri, {
  String? range,
}) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri);
    if (range != null) {
      req.headers.set(HttpHeaders.rangeHeader, range);
    }
    final resp = await req.close();
    final builder = BytesBuilder(copy: false);
    await for (final chunk in resp) {
      builder.add(chunk);
    }
    return (
      status: resp.statusCode,
      contentRange: resp.headers.value(HttpHeaders.contentRangeHeader),
      contentLength: resp.headers.value(HttpHeaders.contentLengthHeader),
      body: builder.takeBytes(),
    );
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('SonaStreamProxy loopback HTTP proxy', () {
    test('serves 1.5 MB stream in 512 KB Range 206 chunks with byte-for-byte integrity', () async {
      final totalData = _makeBytes(1536 * 1024); // 1.5 MB
      final requestedRanges = <String>[];
      final proxy = SonaStreamProxy(
        chunkSizeBytes: 512 * 1024,
        rangeFetcher: (url, headers, {required startByte, required endByte, timeout = const Duration(seconds: 6)}) async {
          requestedRanges.add('$startByte-$endByte');
          final safeEnd = endByte < totalData.length - 1 ? endByte : totalData.length - 1;
          final slice = Uint8List.sublistView(totalData, startByte, safeEnd + 1);
          return NativeRangeResponse(
            statusCode: 206,
            bytes: Uint8List.fromList(slice),
            totalBytes: totalData.length,
            contentType: 'audio/mp4',
            contentRange: 'bytes $startByte-$safeEnd/${totalData.length}',
          );
        },
      );

      final uri = await proxy.registerStream(
        trackId: 'yt_1',
        trackTitle: 'Chunk Test',
        initialStream: const ResolvedStream(
          url: 'https://rr1.googlevideo.com/videoplayback?id=1',
          codec: 'AAC',
          mimeType: 'audio/mp4',
          routeName: 'android',
        ),
        onFallbackResolve: (_) async => null,
        expectedDurationMs: 210000,
      );

      final full = await _httpGet(uri, range: 'bytes=0-');
      expect(full.status, HttpStatus.partialContent);
      expect(full.contentRange, 'bytes 0-${totalData.length - 1}/${totalData.length}');
      expect(full.contentLength, totalData.length.toString());
      expect(full.body, equals(totalData));
      expect(requestedRanges.length, 3); // 3 x 512 KB chunks

      // Mid-file seek range
      final seekRes = await _httpGet(uri, range: 'bytes=600000-1100000');
      expect(seekRes.status, HttpStatus.partialContent);
      expect(seekRes.contentRange, 'bytes 600000-1100000/${totalData.length}');
      expect(seekRes.body, equals(Uint8List.sublistView(totalData, 600000, 1100001)));

      await proxy.stop();
    });

    test('transparently fails over on HTTP 403 and tiny truncated response', () async {
      final goodData = _makeBytes(400 * 1024);
      final diag = StreamDiagnosticsLog();
      var fallbackCalls = 0;

      final proxy = SonaStreamProxy(
        chunkSizeBytes: 512 * 1024,
        diagnostics: diag,
        rangeFetcher: (url, headers, {required startByte, required endByte, timeout = const Duration(seconds: 6)}) async {
          if (url.contains('bad403')) {
            return NativeRangeResponse(statusCode: 403, bytes: Uint8List(0));
          }
          if (url.contains('tiny')) {
            return NativeRangeResponse(
              statusCode: 206,
              bytes: _makeBytes(50 * 1024),
              totalBytes: 50 * 1024,
              contentType: 'audio/mp4',
            );
          }
          final safeEnd = endByte < goodData.length - 1 ? endByte : goodData.length - 1;
          return NativeRangeResponse(
            statusCode: 206,
            bytes: Uint8List.fromList(Uint8List.sublistView(goodData, startByte, safeEnd + 1)),
            totalBytes: goodData.length,
            contentType: 'audio/webm',
          );
        },
      );

      final uri = await proxy.registerStream(
        trackId: 'yt_2',
        trackTitle: 'Failover Test',
        initialStream: const ResolvedStream(
          url: 'https://bad403.googlevideo.com/videoplayback',
          codec: 'AAC',
          routeName: 'android',
        ),
        expectedDurationMs: 210000,
        onFallbackResolve: (excluded) async {
          fallbackCalls++;
          if (fallbackCalls == 1) {
            expect(excluded, contains('android'));
            return const ResolvedStream(
              url: 'https://tiny.googlevideo.com/videoplayback',
              codec: 'AAC',
              routeName: 'visionOs',
            );
          }
          expect(excluded, containsAll(['android', 'visionOs']));
          return const ResolvedStream(
            url: 'https://good.googlevideo.com/videoplayback',
            codec: 'OPUS',
            routeName: 'ios',
          );
        },
      );

      final res = await _httpGet(uri, range: 'bytes=0-');
      expect(res.status, HttpStatus.partialContent);
      expect(res.body, equals(goodData));
      expect(fallbackCalls, 2);

      await proxy.stop();
    });

    test('transparently fails over on chunk timeout (null) and returns 502 if all routes fail', () async {
      final goodData = _makeBytes(350 * 1024);
      final proxy = SonaStreamProxy(
        rangeFetcher: (url, headers, {required startByte, required endByte, timeout = const Duration(seconds: 6)}) async {
          if (url.contains('timeout')) return null;
          final safeEnd = endByte < goodData.length - 1 ? endByte : goodData.length - 1;
          return NativeRangeResponse(
            statusCode: 206,
            bytes: Uint8List.fromList(Uint8List.sublistView(goodData, startByte, safeEnd + 1)),
            totalBytes: goodData.length,
            contentType: 'audio/mpeg',
          );
        },
      );

      final uri1 = await proxy.registerStream(
        trackId: 'yt_3',
        trackTitle: 'Timeout Recovery',
        initialStream: const ResolvedStream(
          url: 'https://timeout.googlevideo.com/a',
          codec: 'AAC',
          routeName: 'android',
        ),
        expectedDurationMs: 180000,
        onFallbackResolve: (_) async => const ResolvedStream(
          url: 'https://ok.audius.co/stream',
          codec: 'MP3',
          routeName: 'audius_fallback',
        ),
      );

      final okRes = await _httpGet(uri1, range: 'bytes=0-');
      expect(okRes.status, HttpStatus.partialContent);
      expect(okRes.body, equals(goodData));

      // Exhaust all routes -> 502 Bad Gateway
      final uri2 = await proxy.registerStream(
        trackId: 'yt_4',
        trackTitle: 'All Dead',
        initialStream: const ResolvedStream(
          url: 'https://timeout.googlevideo.com/b',
          codec: 'AAC',
          routeName: 'android',
        ),
        onFallbackResolve: (_) async => null,
      );
      final failRes = await _httpGet(uri2, range: 'bytes=0-');
      expect(failRes.status, HttpStatus.badGateway);

      await proxy.stop();
    });
  });

  group('StreamDiagnosticsLog ring buffer', () {
    test('caps at 40 entries, formats report, and redacts googlevideo query strings', () {
      final log = StreamDiagnosticsLog(maxEntries: 40);
      for (var i = 0; i < 48; i++) {
        log.record(
          event: 'ev_$i',
          track: 'Track $i',
          route: 'android',
          statusCode: 206,
          contentLength: 1000 + i,
          contentType: 'audio/mp4',
          elapsedMs: 100 + i,
          detail: 'url=https://rr4---sn-a5msen76.googlevideo.com/videoplayback?expire=999&sig=secret',
        );
      }
      expect(log.entries.length, 40);
      expect(log.entries.first.event, 'ev_8');
      expect(log.entries.last.event, 'ev_47');

      final report = log.formatReport(appVersion: '0.6.2');
      expect(report, contains('Sona v0.6.2'));
      expect(report, contains('[ev_47]'));
      expect(report, contains('?<redacted>'));
      expect(report, isNot(contains('sig=secret')));
      expect(report, isNot(contains('expire=999')));
    });
  });
}
