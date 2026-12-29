import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

const _nativeHttpChannel = MethodChannel('dev.sona.player/native_http');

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

/// Sends an HTTP POST JSON request using the OS native TLS stack
/// (`curl`/`curl.exe` on Desktop, `HttpURLConnection` on Android, `URLSession` on iOS).
///
/// This bypasses Dart VM BoringSSL/HTTP1.1 fingerprinting that causes YouTube's
/// `/youtubei/v1/player` endpoint to return `LOGIN_REQUIRED` bot checks.
Future<Map<String, dynamic>?> nativePostJson(
  String url,
  Map<String, dynamic> body,
  Map<String, String> headers,
) async {
  try {
    final jsonPayload = jsonEncode(body);
    String? rawResponse;

    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      final exe = Platform.isWindows ? 'curl.exe' : 'curl';
      final args = <String>[
        '--silent',
        '--show-error',
        '--max-time',
        '8',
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
  Map<String, String> headers,
) async {
  try {
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      final exe = Platform.isWindows ? 'curl.exe' : 'curl';
      final args = <String>[
        '--silent',
        '--show-error',
        '--location',
        '--compressed',
        '--include',
        '--max-time',
        '8',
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
