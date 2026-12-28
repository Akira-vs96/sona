import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

const _nativeHttpChannel = MethodChannel('dev.sona.player/native_http');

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
