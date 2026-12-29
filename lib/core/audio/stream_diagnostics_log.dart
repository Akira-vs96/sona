import 'dart:io';

/// Single diagnostic entry captured in the in-memory stream ring buffer.
class StreamDiagnosticEntry {
  const StreamDiagnosticEntry({
    required this.timestamp,
    required this.event,
    this.track,
    this.route,
    this.statusCode,
    this.contentLength,
    this.contentType,
    this.elapsedMs,
    this.detail,
  });

  final DateTime timestamp;
  final String event;
  final String? track;
  final String? route;
  final int? statusCode;
  final int? contentLength;
  final String? contentType;
  final int? elapsedMs;
  final String? detail;

  String formatLine() {
    final hh = timestamp.hour.toString().padLeft(2, '0');
    final mm = timestamp.minute.toString().padLeft(2, '0');
    final ss = timestamp.second.toString().padLeft(2, '0');
    final ms = timestamp.millisecond.toString().padLeft(3, '0');
    final parts = <String>['$hh:$mm:$ss.$ms [$event]'];
    if (track != null && track!.isNotEmpty) parts.add('track="$track"');
    if (route != null && route!.isNotEmpty) parts.add('route=$route');
    if (statusCode != null) parts.add('http=$statusCode');
    if (contentLength != null) parts.add('len=$contentLength');
    if (contentType != null && contentType!.isNotEmpty) parts.add('type=$contentType');
    if (elapsedMs != null) parts.add('ms=$elapsedMs');
    if (detail != null && detail!.isNotEmpty) parts.add('detail=${redactStreamUrls(detail!)}');
    return parts.join(' ');
  }
}

/// Strips signed query strings from `googlevideo.com` URLs inside logs.
String redactStreamUrls(String text) {
  return text.replaceAllMapped(
    RegExp(r'https?://[^\s]*googlevideo\.com[^\s]*', caseSensitive: false),
    (m) {
      final raw = m.group(0)!;
      final uri = Uri.tryParse(raw);
      return uri != null ? '${uri.scheme}://${uri.host}${uri.path}?<redacted>' : '<googlevideo>';
    },
  );
}

/// In-memory ring buffer keeping the last 40 stream diagnostic events (0 bytes on disk).
class StreamDiagnosticsLog {
  StreamDiagnosticsLog({this.maxEntries = 40});

  static final StreamDiagnosticsLog instance = StreamDiagnosticsLog();

  final int maxEntries;
  final List<StreamDiagnosticEntry> _entries = [];

  List<StreamDiagnosticEntry> get entries => List<StreamDiagnosticEntry>.unmodifiable(_entries);

  void record({
    required String event,
    String? track,
    String? route,
    int? statusCode,
    int? contentLength,
    String? contentType,
    int? elapsedMs,
    String? detail,
  }) {
    final entry = StreamDiagnosticEntry(
      timestamp: DateTime.now(),
      event: event,
      track: track,
      route: route,
      statusCode: statusCode,
      contentLength: contentLength,
      contentType: contentType,
      elapsedMs: elapsedMs,
      detail: detail,
    );
    _entries.add(entry);
    while (_entries.length > maxEntries) {
      _entries.removeAt(0);
    }
  }

  void clear() {
    _entries.clear();
  }

  String formatReport({required String appVersion}) {
    final buf = StringBuffer()
      ..writeln('Sona v$appVersion (${Platform.operatingSystem}) — Stream Diagnostics (${_entries.length}/$maxEntries)');
    if (_entries.isEmpty) {
      buf.writeln('(нет записей — попробуйте воспроизвести трек)');
      return buf.toString().trimRight();
    }
    for (final e in _entries) {
      buf.writeln(e.formatLine());
    }
    return buf.toString().trimRight();
  }
}
