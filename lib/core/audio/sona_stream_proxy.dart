import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sona/core/audio/stream_diagnostics_log.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sources/native_http_post.dart';

typedef ProxyRangeFetcher = Future<NativeRangeResponse?> Function(
  String url,
  Map<String, String> headers, {
  required int startByte,
  required int endByte,
  Duration timeout,
});

typedef ProxyTextFetcher = Future<NativeHttpResponse?> Function(
  String url,
  Map<String, String> headers, {
  Duration timeout,
});

class _ProxyStreamSession {
  _ProxyStreamSession({
    required this.id,
    required this.trackId,
    required this.trackTitle,
    required this.currentStream,
    required this.onFallbackResolve,
    this.expectedDurationMs,
  });

  final String id;
  final String trackId;
  final String trackTitle;
  ResolvedStream currentStream;
  final Future<ResolvedStream?> Function(Set<String> excludeRoutes) onFallbackResolve;
  final int? expectedDurationMs;
  final Set<String> excludedRoutes = {};
  Future<bool>? failoverInFlight;
  int? totalBytes;
  String? contentType;
}

/// Lightweight loopback (`127.0.0.1`) HTTP proxy for online audio streams.
///
/// `libmpv` connects strictly to `http://127.0.0.1:<port>/stream/<id>`, while
/// this proxy fetches 512 KB Range chunks through the OS native TLS stack
/// (`HttpURLConnection` / `URLSession` / `curl`) with matching `User-Agent`,
/// `Origin`, `Referer`, and `Cookie` headers and transparent failover on
/// `403`, timeout, or truncated responses.
class SonaStreamProxy {
  SonaStreamProxy({
    ProxyRangeFetcher? rangeFetcher,
    ProxyTextFetcher? textFetcher,
    this.chunkSizeBytes = 512 * 1024,
    this.chunkTimeout = const Duration(seconds: 6),
    StreamDiagnosticsLog? diagnostics,
  })  : _rangeFetcher = rangeFetcher ?? nativeFetchRange,
        _textFetcher = textFetcher ?? nativeGetText,
        _diagnostics = diagnostics ?? StreamDiagnosticsLog.instance;

  final ProxyRangeFetcher _rangeFetcher;
  final ProxyTextFetcher _textFetcher;
  final int chunkSizeBytes;
  final Duration chunkTimeout;
  final StreamDiagnosticsLog _diagnostics;

  HttpServer? _server;
  final Map<String, _ProxyStreamSession> _sessions = {};
  int _sessionSeq = 0;

  static const int _maxFailoverAttempts = 8;

  int? get port => _server?.port;

  Future<HttpServer> _ensureServer() async {
    final existing = _server;
    if (existing != null) return existing;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    unawaited(server.forEach(_handleRequest));
    return server;
  }

  /// Registers a resolved online stream and returns its loopback URI for `libmpv`.
  Future<Uri> registerStream({
    required String trackId,
    required String trackTitle,
    required ResolvedStream initialStream,
    required Future<ResolvedStream?> Function(Set<String> excludeRoutes) onFallbackResolve,
    int? expectedDurationMs,
  }) async {
    final server = await _ensureServer();
    final sessionId = '${++_sessionSeq}_${DateTime.now().millisecondsSinceEpoch}';
    _sessions[sessionId] = _ProxyStreamSession(
      id: sessionId,
      trackId: trackId,
      trackTitle: trackTitle,
      currentStream: initialStream,
      onFallbackResolve: onFallbackResolve,
      expectedDurationMs: expectedDurationMs,
    );
    // Keep at most 2 active sessions (current + previous during seek/crossfade).
    while (_sessions.length > 2) {
      _sessions.remove(_sessions.keys.first);
    }
    final suffix = initialStream.isHls ? '.m3u8' : '';
    return Uri.parse('http://127.0.0.1:${server.port}/stream/$sessionId$suffix');
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final segments = req.uri.pathSegments;
    try {
      if (segments.length == 2 && segments[0] == 'stream') {
        final rawId = segments[1];
        if (rawId.endsWith('.m3u8')) {
          final id = rawId.substring(0, rawId.length - 5);
          await _handleHlsManifest(req, id);
        } else {
          await _handleProgressiveStream(req, rawId);
        }
        return;
      }
      if (segments.length == 2 && segments[0] == 'seg') {
        await _handleHlsSegment(req, segments[1]);
        return;
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    } on SocketException {
      // Client disconnected (seek / track switch / pause) — expected.
    } on HttpException {
      // Client closed connection mid-response — expected.
    } catch (e) {
      debugPrint('SonaStreamProxy error: $e');
      try {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      } catch (_) {}
    }
  }

  /// Parses an HTTP `Range` header. Supports `bytes=start-end`, `bytes=start-`,
  /// and suffix ranges `bytes=-N` (using [totalBytes] when known).
  @visibleForTesting
  static (int start, int? end) parseRangeHeader(String? header, {int? totalBytes}) {
    if (header == null || header.isEmpty) return (0, null);
    final match = RegExp(r'bytes=(\d*)-(\d*)', caseSensitive: false).firstMatch(header);
    if (match == null) return (0, null);
    final startStr = match.group(1) ?? '';
    final endStr = match.group(2) ?? '';
    if (startStr.isEmpty && endStr.isNotEmpty) {
      final suffixLen = int.tryParse(endStr) ?? 0;
      if (suffixLen <= 0) return (0, null);
      if (totalBytes != null && totalBytes > 0) {
        final start = (totalBytes - suffixLen).clamp(0, totalBytes - 1);
        return (start, totalBytes - 1);
      }
      // Sentinel indicating suffix range of length `suffixLen`
      return (-suffixLen, null);
    }
    final start = int.tryParse(startStr) ?? 0;
    final end = int.tryParse(endStr);
    return (start, end);
  }

  bool _isTinyTotal(int? totalBytes, int? expectedDurationMs) {
    if (totalBytes == null || totalBytes <= 0) return false;
    if (expectedDurationMs == null || expectedDurationMs <= 30000) return false;
    return totalBytes < 300 * 1024;
  }

  Future<bool> _failoverSession(_ProxyStreamSession session, String reason) {
    final existing = session.failoverInFlight;
    if (existing != null) return existing;
    final future = _runFailoverSession(session, reason);
    session.failoverInFlight = future;
    return future;
  }

  Future<bool> _runFailoverSession(_ProxyStreamSession session, String reason) async {
    try {
      final failedRoute = session.currentStream.routeName ?? 'unknown_${session.excludedRoutes.length}';
      session.excludedRoutes.add(failedRoute);
      _diagnostics.record(
        event: 'proxy_failover',
        track: session.trackTitle,
        route: failedRoute,
        detail: reason,
      );
      final next = await session.onFallbackResolve(Set<String>.from(session.excludedRoutes));
      if (next == null || next.url.isEmpty) return false;
      session.currentStream = next;
      session.totalBytes = null;
      session.contentType = null;
      _diagnostics.record(
        event: 'proxy_switched',
        track: session.trackTitle,
        route: next.routeName ?? 'fallback',
        detail: next.codec,
      );
      return true;
    } finally {
      session.failoverInFlight = null;
    }
  }

  Future<void> _handleProgressiveStream(HttpRequest req, String sessionId) async {
    final session = _sessions[sessionId];
    if (session == null) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
    var (reqStart, reqEndOpt) = parseRangeHeader(rangeHeader, totalBytes: session.totalBytes);
    if (reqStart < 0) {
      reqStart = 0;
      reqEndOpt = null;
    }
    final firstChunkEnd = reqEndOpt != null
        ? (reqEndOpt < reqStart + chunkSizeBytes - 1 ? reqEndOpt : reqStart + chunkSizeBytes - 1)
        : (reqStart + chunkSizeBytes - 1);

    NativeRangeResponse? firstChunk;
    for (var attempt = 0; attempt < _maxFailoverAttempts; attempt++) {
      final sw = Stopwatch()..start();
      final stream = session.currentStream;
      final resp = await _rangeFetcher(
        stream.url,
        stream.headers,
        startByte: reqStart,
        endByte: firstChunkEnd,
        timeout: chunkTimeout,
      );
      sw.stop();

      final status = resp?.statusCode ?? 0;
      final okStatus = status == 200 || status == 206;
      final hasBytes = resp != null && resp.bytes.isNotEmpty;
      final isTruncated = _isTinyTotal(resp?.totalBytes, session.expectedDurationMs);

      _diagnostics.record(
        event: 'proxy_chunk',
        track: session.trackTitle,
        route: stream.routeName ?? 'direct',
        statusCode: status,
        contentLength: resp?.totalBytes ?? resp?.bytes.length,
        contentType: resp?.contentType,
        elapsedMs: sw.elapsedMilliseconds,
        detail: okStatus && hasBytes && !isTruncated
            ? 'bytes=$reqStart-${reqStart + resp.bytes.length - 1}'
            : 'rejected',
      );

      if (okStatus && hasBytes && !isTruncated) {
        firstChunk = resp;
        if (resp.totalBytes != null && resp.totalBytes! > 0) {
          session.totalBytes = resp.totalBytes;
        }
        if (resp.contentType.isNotEmpty) {
          session.contentType = resp.contentType;
        }
        break;
      }

      final reason = !okStatus
          ? 'http_$status'
          : (!hasBytes ? 'empty_body' : 'tiny_total_${resp.totalBytes}');
      final switched = await _failoverSession(session, reason);
      if (!switched) break;
    }

    if (firstChunk == null) {
      req.response.statusCode = HttpStatus.badGateway;
      await req.response.close();
      return;
    }

    final totalBytes = session.totalBytes ?? firstChunk.totalBytes;
    final contentType = (session.contentType?.isNotEmpty == true)
        ? session.contentType!
        : (session.currentStream.mimeType?.isNotEmpty == true
            ? session.currentStream.mimeType!
            : 'audio/mp4');
    final respEnd = reqEndOpt ?? (totalBytes != null ? totalBytes - 1 : null);

    req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    req.response.headers.set(HttpHeaders.contentTypeHeader, contentType);
    if (totalBytes != null && respEnd != null && respEnd >= reqStart) {
      final length = respEnd - reqStart + 1;
      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $reqStart-$respEnd/$totalBytes');
      req.response.headers.set(HttpHeaders.contentLengthHeader, length.toString());
    } else if (rangeHeader != null && respEnd != null && respEnd >= reqStart) {
      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $reqStart-$respEnd/*');
      req.response.headers.set(HttpHeaders.contentLengthHeader, (respEnd - reqStart + 1).toString());
    } else {
      req.response.statusCode = HttpStatus.ok;
      if (totalBytes != null && reqStart == 0) {
        req.response.headers.set(HttpHeaders.contentLengthHeader, totalBytes.toString());
      }
    }

    if (req.method.toUpperCase() == 'HEAD') {
      await req.response.close();
      return;
    }

    // Write first chunk
    req.response.add(firstChunk.bytes);
    var cursor = reqStart + firstChunk.bytes.length;

    // Stream remaining chunks up to respEnd / totalBytes
    while (true) {
      if (respEnd != null && cursor > respEnd) break;
      if (totalBytes != null && cursor >= totalBytes) break;

      final nextEnd = respEnd != null
          ? (respEnd < cursor + chunkSizeBytes - 1 ? respEnd : cursor + chunkSizeBytes - 1)
          : (cursor + chunkSizeBytes - 1);

      NativeRangeResponse? chunk = await _rangeFetcher(
        session.currentStream.url,
        session.currentStream.headers,
        startByte: cursor,
        endByte: nextEnd,
        timeout: chunkTimeout,
      );

      if (chunk == null || (chunk.statusCode != 200 && chunk.statusCode != 206) || chunk.bytes.isEmpty) {
        // Retry once on the same URL before failing over.
        chunk = await _rangeFetcher(
          session.currentStream.url,
          session.currentStream.headers,
          startByte: cursor,
          endByte: nextEnd,
          timeout: chunkTimeout,
        );
      }

      if (chunk == null || (chunk.statusCode != 200 && chunk.statusCode != 206) || chunk.bytes.isEmpty) {
        final switched = await _failoverSession(
          session,
          'mid_stream_http_${chunk?.statusCode ?? 0}_at_$cursor',
        );
        if (!switched) break;
        // Close cleanly after switching so libmpv immediately requests Range from cursor on new route.
        break;
      }

      req.response.add(chunk.bytes);
      await req.response.flush();
      cursor += chunk.bytes.length;
    }

    await req.response.close();
  }

  Future<void> _handleHlsManifest(HttpRequest req, String sessionId) async {
    final session = _sessions[sessionId];
    if (session == null) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    final sw = Stopwatch()..start();
    final resp = await _textFetcher(
      session.currentStream.url,
      session.currentStream.headers,
      timeout: const Duration(seconds: 4),
    );
    sw.stop();
    _diagnostics.record(
      event: 'proxy_hls',
      track: session.trackTitle,
      route: session.currentStream.routeName ?? 'hls',
      statusCode: resp?.statusCode ?? 0,
      contentLength: resp?.body.length,
      elapsedMs: sw.elapsedMilliseconds,
    );

    if (resp == null || resp.statusCode < 200 || resp.statusCode >= 300 || !resp.body.contains('#EXTM3U')) {
      req.response.statusCode = HttpStatus.badGateway;
      await req.response.close();
      return;
    }

    final baseUri = Uri.parse(session.currentStream.url);
    final port = _server!.port;
    final rewritten = resp.body.split(RegExp(r'\r?\n')).map((line) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) {
        return line.replaceAllMapped(RegExp(r'URI="([^"]+)"'), (m) {
          final abs = baseUri.resolve(m.group(1)!).toString();
          final encoded = base64Url.encode(utf8.encode(abs));
          return 'URI="http://127.0.0.1:$port/seg/$sessionId?u=$encoded"';
        });
      }
      final abs = baseUri.resolve(trimmed).toString();
      final encoded = base64Url.encode(utf8.encode(abs));
      return 'http://127.0.0.1:$port/seg/$sessionId?u=$encoded';
    }).join('\n');

    req.response.statusCode = HttpStatus.ok;
    req.response.headers.set(HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl');
    req.response.write(rewritten);
    await req.response.close();
  }

  Future<void> _handleHlsSegment(HttpRequest req, String sessionId) async {
    final session = _sessions[sessionId];
    final encoded = req.uri.queryParameters['u'];
    if (session == null || encoded == null || encoded.isEmpty) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }
    final targetUrl = utf8.decode(base64Url.decode(encoded));
    const segChunk = 1024 * 1024; // 1 MiB chunked loop with NO 2 MiB truncation cap
    var offset = 0;
    int? total;
    String contentType = '';
    var wroteHeader = false;
    var ok = false;

    while (true) {
      final resp = await _rangeFetcher(
        targetUrl,
        session.currentStream.headers,
        startByte: offset,
        endByte: offset + segChunk - 1,
        timeout: chunkTimeout,
      );
      if (resp == null || (resp.statusCode != 200 && resp.statusCode != 206) || resp.bytes.isEmpty) {
        if (!wroteHeader) break;
        break;
      }
      if (!wroteHeader) {
        total = resp.totalBytes;
        contentType = resp.contentType;
        req.response.statusCode = HttpStatus.ok;
        if (contentType.isNotEmpty) {
          req.response.headers.set(HttpHeaders.contentTypeHeader, contentType);
        }
        if (total != null && total > 0) {
          req.response.headers.set(HttpHeaders.contentLengthHeader, total.toString());
        }
        wroteHeader = true;
        ok = true;
      }
      req.response.add(resp.bytes);
      offset += resp.bytes.length;
      if (resp.statusCode == 200) break;
      if (total != null && offset >= total) break;
      if (resp.bytes.length < segChunk && total == null) break;
    }

    if (!ok) {
      req.response.statusCode = HttpStatus.badGateway;
    }
    await req.response.close();
  }

  Future<void> stop() async {
    _sessions.clear();
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }
}
