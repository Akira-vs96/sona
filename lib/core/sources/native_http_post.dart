import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

const _nativeHttpChannel = MethodChannel('dev.sona.player/native_http');

/// Raw binary Range-chunk response returned by [nativeFetchRange].
class NativeRangeResponse {
  const NativeRangeResponse({
    required this.statusCode,
    required this.bytes,
    this.totalBytes,
    this.contentType = '',
    this.contentRange,
  });

  final int statusCode;
  final Uint8List bytes;
  final int? totalBytes;
  final String contentType;
  final String? contentRange;
}

/// Fetches a bounded byte range (`startByte..endByte` inclusive) using the OS
/// native TLS stack (`HttpURLConnection` on Android, `URLSession` on iOS,
/// `curl` on Desktop).
Future<NativeRangeResponse?> nativeFetchRange(
  String url,
  Map<String, String> headers, {
  required int startByte,
  required int endByte,
  Duration timeout = const Duration(seconds: 6),
}) async {
  try {
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      final exe = Platform.isWindows ? 'curl.exe' : 'curl';
      final maxSec = timeout.inMilliseconds / 1000.0;
      final connectSec = maxSec < 3.0 ? maxSec : 3.0;
      final args = <String>[
        '--silent',
        '--show-error',
        '--location',
        '--connect-timeout',
        connectSec.toStringAsFixed(1),
        '--max-time',
        maxSec.toStringAsFixed(1),
        '-r',
        '$startByte-$endByte',
        '-i',
        for (final entry in headers.entries) ...['-H', '${entry.key}: ${entry.value}'],
        url,
      ];
      final result = await Process.run(exe, args, stdoutEncoding: null, stderrEncoding: utf8);
      if (result.exitCode != 0) return null;
      final raw = result.stdout;
      if (raw is! List<int> || raw.isEmpty) return null;
      return _parseCurlBinaryRangeResponse(Uint8List.fromList(raw));
    } else if (Platform.isAndroid || Platform.isIOS) {
      final res = await _nativeHttpChannel.invokeMethod<Map<dynamic, dynamic>>('fetchRange', {
        'url': url,
        'headers': headers,
        'startByte': startByte,
        'endByte': endByte,
        'timeoutMs': timeout.inMilliseconds,
      });
      if (res == null) return null;
      final statusCode = (res['statusCode'] as num?)?.toInt() ?? 0;
      final rawBytes = res['bytes'];
      final bytes = rawBytes is Uint8List
          ? rawBytes
          : (rawBytes is List ? Uint8List.fromList(rawBytes.cast<int>()) : Uint8List(0));
      final contentRange = res['contentRange']?.toString();
      final contentLengthStr = res['contentLength']?.toString();
      final totalBytes = parseTotalBytesFromHeaders(
        statusCode: statusCode,
        contentRange: contentRange,
        contentLength: contentLengthStr,
      );
      return NativeRangeResponse(
        statusCode: statusCode,
        bytes: bytes,
        totalBytes: totalBytes,
        contentType: res['contentType']?.toString() ?? '',
        contentRange: (contentRange != null && contentRange.isNotEmpty) ? contentRange : null,
      );
    }
    return null;
  } catch (_) {
    return null;
  }
}

NativeRangeResponse? _parseCurlBinaryRangeResponse(Uint8List raw) {
  var offset = 0;
  var lastHeaderBlock = '';

  while (offset + 5 < raw.length &&
      raw[offset] == 0x48 && // H
      raw[offset + 1] == 0x54 && // T
      raw[offset + 2] == 0x54 && // T
      raw[offset + 3] == 0x50 && // P
      raw[offset + 4] == 0x2F) {
    // /
    var sepIdx = -1;
    var sepLen = 0;
    for (var i = offset; i + 3 < raw.length; i++) {
      if (raw[i] == 0x0D && raw[i + 1] == 0x0A && raw[i + 2] == 0x0D && raw[i + 3] == 0x0A) {
        sepIdx = i;
        sepLen = 4;
        break;
      }
      if (raw[i] == 0x0A && raw[i + 1] == 0x0A) {
        sepIdx = i;
        sepLen = 2;
        break;
      }
    }
    if (sepIdx < 0) break;
    lastHeaderBlock = latin1.decode(raw.sublist(offset, sepIdx));
    offset = sepIdx + sepLen;
  }

  var statusCode = 0;
  String? contentRange;
  String? contentLength;
  var contentType = '';

  final lines = lastHeaderBlock.split(RegExp(r'\r?\n'));
  if (lines.isNotEmpty) {
    final statusMatch = RegExp(r'^HTTP/\S+\s+(\d{3})').firstMatch(lines.first.trim());
    if (statusMatch != null) {
      statusCode = int.tryParse(statusMatch.group(1)!) ?? 0;
    }
    for (final line in lines.skip(1)) {
      final colonIdx = line.indexOf(':');
      if (colonIdx <= 0) continue;
      final name = line.substring(0, colonIdx).trim().toLowerCase();
      final value = line.substring(colonIdx + 1).trim();
      if (name == 'content-range') {
        contentRange = value;
      } else if (name == 'content-length') {
        contentLength = value;
      } else if (name == 'content-type') {
        contentType = value;
      }
    }
  }

  final bodyBytes = offset <= raw.length ? Uint8List.sublistView(raw, offset) : Uint8List(0);
  return NativeRangeResponse(
    statusCode: statusCode,
    bytes: bodyBytes,
    totalBytes: parseTotalBytesFromHeaders(
      statusCode: statusCode,
      contentRange: contentRange,
      contentLength: contentLength,
    ),
    contentType: contentType,
    contentRange: contentRange,
  );
}

/// Response returned by [nativeGetText] using the OS native TLS stack.
class NativeHttpResponse {
  const NativeHttpResponse({
    required this.body,
    this.setCookies = const [],
    this.statusCode = 0,
  });

  final String body;
  final List<String> setCookies;
  final int statusCode;
}

/// Result returned by [nativeProbeStream] for fast pre-open stream validation.
class StreamProbeResult {
  const StreamProbeResult({
    required this.statusCode,
    this.contentLength,
    this.totalBytes,
    this.contentType = '',
    this.bodyPreview = '',
  });

  final int statusCode;
  final int? contentLength;
  final int? totalBytes;
  final String contentType;
  final String bodyPreview;
}

/// Parses the total resource byte size from HTTP `Content-Range` (206) or
/// `Content-Length` (200) headers.
int? parseTotalBytesFromHeaders({
  required int statusCode,
  String? contentRange,
  String? contentLength,
}) {
  if (contentRange != null && contentRange.isNotEmpty) {
    final slashMatch = RegExp(r'/(\d+)\s*$').firstMatch(contentRange.trim());
    if (slashMatch != null) {
      return int.tryParse(slashMatch.group(1)!);
    }
  }
  if (statusCode == 200 && contentLength != null && contentLength.isNotEmpty) {
    return int.tryParse(contentLength.trim());
  }
  return null;
}

/// Sends an HTTP POST JSON request using the OS native TLS stack
/// (`curl`/`curl.exe` on Desktop, `HttpURLConnection` on Android, `URLSession` on iOS).
///
/// This bypasses Dart VM BoringSSL/HTTP1.1 fingerprinting that causes YouTube's
/// `/youtubei/v1/player` endpoint to return `LOGIN_REQUIRED` bot checks.
Future<Map<String, dynamic>?> nativePostJson(
  String url,
  Map<String, dynamic> body,
  Map<String, String> headers, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  try {
    final jsonPayload = jsonEncode(body);
    String? rawResponse;

    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      final exe = Platform.isWindows ? 'curl.exe' : 'curl';
      final maxSec = timeout.inMilliseconds / 1000.0;
      final connectSec = maxSec < 2.0 ? maxSec : 2.0;
      final args = <String>[
        '--silent',
        '--show-error',
        '--connect-timeout',
        connectSec.toStringAsFixed(1),
        '--max-time',
        maxSec.toStringAsFixed(1),
        '-X',
        'POST',
        for (final entry in headers.entries) ...['-H', '${entry.key}: ${entry.value}'],
        '--data-binary',
        '@-',
        url,
      ];
      final proc = await Process.start(exe, args);
      final stdoutFuture = proc.stdout.transform(utf8.decoder).join();
      final stderrFuture = proc.stderr.transform(utf8.decoder).join();
      proc.stdin.add(utf8.encode(jsonPayload));
      await proc.stdin.close();
      final exitCode = await proc.exitCode;
      final out = await stdoutFuture;
      await stderrFuture;
      if (exitCode == 0 && out.isNotEmpty) {
        rawResponse = out;
      }
    } else if (Platform.isAndroid || Platform.isIOS) {
      rawResponse = await _nativeHttpChannel.invokeMethod<String>('postJson', {
        'url': url,
        'body': jsonPayload,
        'headers': headers,
        'timeoutMs': timeout.inMilliseconds,
      });
    }

    if (rawResponse == null || rawResponse.isEmpty) return null;
    final decoded = jsonDecode(rawResponse);
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
}

/// Sends an HTTP GET request using the OS native TLS stack and returns the
/// response body, status code, and any `Set-Cookie` headers.
Future<NativeHttpResponse?> nativeGetText(
  String url,
  Map<String, String> headers, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  try {
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      final exe = Platform.isWindows ? 'curl.exe' : 'curl';
      final maxSec = timeout.inMilliseconds / 1000.0;
      final connectSec = maxSec < 2.0 ? maxSec : 2.0;
      final args = <String>[
        '--silent',
        '--show-error',
        '--location',
        '--compressed',
        '--include',
        '--connect-timeout',
        connectSec.toStringAsFixed(1),
        '--max-time',
        maxSec.toStringAsFixed(1),
        for (final entry in headers.entries) ...['-H', '${entry.key}: ${entry.value}'],
        url,
      ];
      final result = await Process.run(exe, args, stdoutEncoding: utf8, stderrEncoding: utf8);
      if (result.exitCode != 0) return null;
      final raw = result.stdout is String ? result.stdout as String : '';
      if (raw.isEmpty) return null;
      return _parseCurlIncludedResponse(raw);
    } else if (Platform.isAndroid || Platform.isIOS) {
      final res = await _nativeHttpChannel.invokeMethod<Map<dynamic, dynamic>>('getText', {
        'url': url,
        'headers': headers,
        'timeoutMs': timeout.inMilliseconds,
      });
      if (res == null) return null;
      final body = res['body']?.toString() ?? '';
      final statusCode = (res['statusCode'] as num?)?.toInt() ?? 0;
      final cookiesRaw = res['setCookies'];
      final setCookies = cookiesRaw is List
          ? cookiesRaw.map((e) => e.toString()).where((e) => e.isNotEmpty).toList(growable: false)
          : const <String>[];
      return NativeHttpResponse(body: body, setCookies: setCookies, statusCode: statusCode);
    }
    return null;
  } catch (_) {
    return null;
  }
}

/// Probes a resolved audio stream URL before handing it to `libmpv` so 403/dead/
/// truncated URLs are rejected in <= 2 seconds instead of stalling playback.
Future<StreamProbeResult?> nativeProbeStream(
  String url,
  Map<String, String> headers, {
  bool isHls = false,
  Duration timeout = const Duration(seconds: 2),
}) async {
  try {
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      if (isHls) {
        final resp = await nativeGetText(url, headers, timeout: timeout);
        if (resp == null) return null;
        return StreamProbeResult(
          statusCode: resp.statusCode,
          bodyPreview: resp.body.length > 65536 ? resp.body.substring(0, 65536) : resp.body,
        );
      }
      final exe = Platform.isWindows ? 'curl.exe' : 'curl';
      final maxSec = timeout.inMilliseconds / 1000.0;
      final args = <String>[
        '--silent',
        '--show-error',
        '--location',
        '--connect-timeout',
        maxSec.toStringAsFixed(1),
        '--max-time',
        maxSec.toStringAsFixed(1),
        '-r',
        '0-1',
        '-D',
        '-',
        '-o',
        Platform.isWindows ? 'NUL' : '/dev/null',
        for (final entry in headers.entries) ...['-H', '${entry.key}: ${entry.value}'],
        url,
      ];
      final result = await Process.run(exe, args, stdoutEncoding: utf8, stderrEncoding: utf8);
      if (result.exitCode != 0) return null;
      final raw = result.stdout is String ? result.stdout as String : '';
      if (raw.isEmpty) return null;
      return _parseCurlProbeHeaders(raw);
    } else if (Platform.isAndroid || Platform.isIOS) {
      final res = await _nativeHttpChannel.invokeMethod<Map<dynamic, dynamic>>('probeStream', {
        'url': url,
        'headers': headers,
        'isHls': isHls,
        'timeoutMs': timeout.inMilliseconds,
      });
      if (res == null) return null;
      final statusCode = (res['statusCode'] as num?)?.toInt() ?? 0;
      final contentRange = res['contentRange']?.toString();
      final contentLengthStr = res['contentLength']?.toString();
      final contentLength = contentLengthStr != null ? int.tryParse(contentLengthStr) : null;
      final totalBytes = parseTotalBytesFromHeaders(
        statusCode: statusCode,
        contentRange: contentRange,
        contentLength: contentLengthStr,
      );
      return StreamProbeResult(
        statusCode: statusCode,
        contentLength: contentLength,
        totalBytes: totalBytes,
        contentType: res['contentType']?.toString() ?? '',
        bodyPreview: res['bodyPreview']?.toString() ?? '',
      );
    }
    return null;
  } catch (_) {
    return null;
  }
}

StreamProbeResult _parseCurlProbeHeaders(String raw) {
  final blocks = raw.split(RegExp(r'\r?\n\r?\n')).where((b) => b.trim().startsWith('HTTP/')).toList();
  final lastBlock = blocks.isNotEmpty ? blocks.last : raw;
  var statusCode = 0;
  String? contentRange;
  String? contentLength;
  var contentType = '';

  final lines = lastBlock.split(RegExp(r'\r?\n'));
  if (lines.isNotEmpty) {
    final statusMatch = RegExp(r'^HTTP/\S+\s+(\d{3})').firstMatch(lines.first.trim());
    if (statusMatch != null) {
      statusCode = int.tryParse(statusMatch.group(1)!) ?? 0;
    }
    for (final line in lines.skip(1)) {
      final colonIdx = line.indexOf(':');
      if (colonIdx <= 0) continue;
      final name = line.substring(0, colonIdx).trim().toLowerCase();
      final value = line.substring(colonIdx + 1).trim();
      if (name == 'content-range') {
        contentRange = value;
      } else if (name == 'content-length') {
        contentLength = value;
      } else if (name == 'content-type') {
        contentType = value;
      }
    }
  }

  return StreamProbeResult(
    statusCode: statusCode,
    contentLength: contentLength != null ? int.tryParse(contentLength) : null,
    totalBytes: parseTotalBytesFromHeaders(
      statusCode: statusCode,
      contentRange: contentRange,
      contentLength: contentLength,
    ),
    contentType: contentType,
  );
}

NativeHttpResponse _parseCurlIncludedResponse(String raw) {
  var remaining = raw;
  var lastHeaderBlock = '';

  while (remaining.startsWith('HTTP/')) {
    final crlfIdx = remaining.indexOf('\r\n\r\n');
    final lfIdx = remaining.indexOf('\n\n');
    int sepIdx;
    int sepLen;
    if (crlfIdx != -1 && (lfIdx == -1 || crlfIdx < lfIdx)) {
      sepIdx = crlfIdx;
      sepLen = 4;
    } else if (lfIdx != -1) {
      sepIdx = lfIdx;
      sepLen = 2;
    } else {
      break;
    }
    lastHeaderBlock = remaining.substring(0, sepIdx);
    remaining = remaining.substring(sepIdx + sepLen);
  }

  var statusCode = 0;
  final setCookies = <String>[];
  final lines = lastHeaderBlock.split(RegExp(r'\r?\n'));
  if (lines.isNotEmpty) {
    final statusMatch = RegExp(r'^HTTP/\S+\s+(\d{3})').firstMatch(lines.first.trim());
    if (statusMatch != null) {
      statusCode = int.tryParse(statusMatch.group(1)!) ?? 0;
    }
    for (final line in lines.skip(1)) {
      final colonIdx = line.indexOf(':');
      if (colonIdx <= 0) continue;
      final name = line.substring(0, colonIdx).trim().toLowerCase();
      if (name == 'set-cookie') {
        final value = line.substring(colonIdx + 1).trim();
        if (value.isNotEmpty) setCookies.add(value);
      }
    }
  }

  return NativeHttpResponse(
    body: remaining,
    setCookies: setCookies,
    statusCode: statusCode,
  );
}
