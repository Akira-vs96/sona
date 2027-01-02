import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Lightweight audio-only `mpv` CLI JSON-IPC fallback backend for Linux/macOS
/// when `libmpv.so.2` cannot be loaded directly by `media_kit`.
class MpvIpcBackend {
  MpvIpcBackend._({
    required this.socketPath,
    required Process process,
    required Socket socket,
    this.onPlayingChanged,
    this.onBufferingChanged,
    this.onPositionChanged,
    this.onDurationChanged,
    this.onSampleRateChanged,
    this.onCompleted,
    this.onError,
  })  : _process = process,
        _socket = socket {
    _startListening();
  }

  final String socketPath;
  final Process _process;
  final Socket _socket;

  final void Function(bool playing)? onPlayingChanged;
  final void Function(bool buffering)? onBufferingChanged;
  final void Function(Duration pos)? onPositionChanged;
  final void Function(Duration dur)? onDurationChanged;
  final void Function(int sampleRate)? onSampleRateChanged;
  final VoidCallback? onCompleted;
  final void Function(String message)? onError;

  StreamSubscription<String>? _sub;
  bool _disposed = false;
  bool _paused = true;
  bool _coreIdle = true;
  int _nextRequestId = 1;
  final Set<int> _sampleRateRequestIds = <int>{};

  static Future<MpvIpcBackend?> start({
    double initialVolumePercent = 85.0,
    void Function(bool playing)? onPlayingChanged,
    void Function(bool buffering)? onBufferingChanged,
    void Function(Duration pos)? onPositionChanged,
    void Function(Duration dur)? onDurationChanged,
    void Function(int sampleRate)? onSampleRateChanged,
    VoidCallback? onCompleted,
    void Function(String message)? onError,
    String ao = '',
  }) async {
    if (!Platform.isLinux && !Platform.isMacOS) return null;

    final sockPath =
        '${Directory.systemTemp.path}/sona_mpv_${pid}_${DateTime.now().microsecondsSinceEpoch}.sock';
    final sockFile = File(sockPath);
    if (sockFile.existsSync()) {
      try {
        sockFile.deleteSync();
      } catch (_) {}
    }

    Process? proc;
    try {
      proc = await Process.start('mpv', [
        '--idle=yes',
        '--vid=no',
        '--vo=null',
        if (ao.isNotEmpty) '--ao=$ao',
        '--no-terminal',
        '--audio-display=no',
        '--demuxer-max-bytes=16MiB',
        '--demuxer-max-back-bytes=8MiB',
        '--gapless-audio=yes',
        '--replaygain=track',
        '--volume-max=200',
        '--volume=${initialVolumePercent.clamp(0.0, 200.0).toStringAsFixed(1)}',
        '--input-ipc-server=$sockPath',
      ]);
      // Drain stdout/stderr immediately so child mpv pipe buffers can never stall.
      proc.stdout.drain<void>().catchError((_) {});
      proc.stderr.drain<void>().catchError((_) {});
    } catch (e) {
      debugPrint('MpvIpcBackend spawn warning: $e');
      return null;
    }

    Socket? socket;
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (FileSystemEntity.typeSync(sockPath) == FileSystemEntityType.notFound) {
        continue;
      }
      try {
        socket = await Socket.connect(
          InternetAddress(sockPath, type: InternetAddressType.unix),
          0,
          timeout: const Duration(milliseconds: 250),
        );
        break;
      } catch (_) {}
    }

    if (socket == null) {
      proc.kill();
      try {
        if (sockFile.existsSync()) sockFile.deleteSync();
      } catch (_) {}
      return null;
    }

    final backend = MpvIpcBackend._(
      socketPath: sockPath,
      process: proc,
      socket: socket,
      onPlayingChanged: onPlayingChanged,
      onBufferingChanged: onBufferingChanged,
      onPositionChanged: onPositionChanged,
      onDurationChanged: onDurationChanged,
      onSampleRateChanged: onSampleRateChanged,
      onCompleted: onCompleted,
      onError: onError,
    );
    await backend._observeProperties();
    backend.enableLogMessages();
    return backend;
  }

  void _startListening() {
    _sub = _socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
      (line) {
        if (line.trim().isEmpty) return;
        try {
          final decoded = jsonDecode(line);
          if (decoded is Map<String, dynamic>) {
            _handleMessage(decoded);
          }
        } catch (_) {}
      },
      onError: (_) {},
      onDone: () {},
    );
  }

  Future<void> _observeProperties() async {
    _sendCommand(['observe_property', 1, 'time-pos']);
    _sendCommand(['observe_property', 2, 'duration']);
    _sendCommand(['observe_property', 3, 'pause']);
    _sendCommand(['observe_property', 4, 'paused-for-cache']);
    _sendCommand(['observe_property', 5, 'core-idle']);
    _sendCommand(['observe_property', 6, 'audio-params/samplerate']);
  }

  void _handleMessage(Map<String, dynamic> msg) {
    final event = msg['event'] as String?;
    if (event == null) {
      final reqId = msg['request_id'];
      if (reqId is int && _sampleRateRequestIds.remove(reqId)) {
        final data = msg['data'];
        if (data is num && data > 0) {
          onSampleRateChanged?.call(data.toInt());
        }
      }
      return;
    }
    if (event == 'log-message') {
      final level = msg['level'] as String?;
      final text = (msg['text'] as String?)?.trim() ?? '';
      if ((level == 'error' || level == 'fatal') && text.isNotEmpty) {
        onError?.call(text);
      }
      return;
    }
    if (event == 'property-change') {
      final name = msg['name'] as String?;
      final data = msg['data'];
      switch (name) {
        case 'time-pos':
          if (data is num && data >= 0) {
            onPositionChanged?.call(Duration(milliseconds: (data * 1000).round()));
          }
        case 'duration':
          if (data is num && data >= 0) {
            onDurationChanged?.call(Duration(milliseconds: (data * 1000).round()));
          }
        case 'audio-params/samplerate':
          if (data is num && data > 0) {
            onSampleRateChanged?.call(data.toInt());
          }
        case 'pause':
          if (data is bool) {
            _paused = data;
            onPlayingChanged?.call(!_paused && !_coreIdle);
          }
        case 'core-idle':
          if (data is bool) {
            _coreIdle = data;
            onPlayingChanged?.call(!_paused && !_coreIdle);
          }
        case 'paused-for-cache':
          if (data is bool) {
            onBufferingChanged?.call(data);
          }
      }
    } else if (event == 'file-loaded' || event == 'playback-restart') {
      _querySampleRate();
    } else if (event == 'end-file') {
      final reason = msg['reason'] as String?;
      if (reason == 'eof') {
        onCompleted?.call();
      } else if (reason == 'error') {
        final err = msg['file_error']?.toString() ?? 'unknown error';
        onError?.call('Ошибка воспроизведения mpv: $err');
      }
    }
  }

  void _querySampleRate() {
    if (_disposed) return;
    final reqId = _nextRequestId++;
    _sampleRateRequestIds.add(reqId);
    try {
      final payload = jsonEncode({
        'command': ['get_property', 'audio-params/samplerate'],
        'request_id': reqId,
      });
      _socket.writeln(payload);
    } catch (_) {
      _sampleRateRequestIds.remove(reqId);
    }
  }

  void _sendCommand(List<dynamic> command) {
    if (_disposed) return;
    try {
      final payload = jsonEncode({
        'command': command,
        'request_id': _nextRequestId++,
      });
      _socket.writeln(payload);
    } catch (_) {}
  }

  Future<void> open(
    String uri, {
    Map<String, String> headers = const {},
    bool play = true,
  }) async {
    String? userAgent;
    String? referer;
    final remaining = <String>[];
    for (final entry in headers.entries) {
      final lowerKey = entry.key.toLowerCase();
      if (lowerKey == 'user-agent') {
        userAgent = entry.value;
      } else if (lowerKey == 'referer' || lowerKey == 'referrer') {
        referer = entry.value;
      } else {
        remaining.add('${entry.key}: ${entry.value}');
      }
    }
    _sendCommand([
      'set_property',
      'user-agent',
      (userAgent != null && userAgent.isNotEmpty) ? userAgent : 'Sona/0.6',
    ]);
    _sendCommand(['set_property', 'referrer', referer ?? '']);
    _sendCommand(['set_property', 'http-header-fields', remaining]);
    _sendCommand(['set_property', 'pause', !play]);
    _paused = !play;
    _sendCommand(['loadfile', uri, 'replace']);
  }

  Future<void> play() async {
    _paused = false;
    _sendCommand(['set_property', 'pause', false]);
  }

  Future<void> pause() async {
    _paused = true;
    _sendCommand(['set_property', 'pause', true]);
  }

  Future<void> seek(Duration position) async {
    final sec = position.inMilliseconds / 1000.0;
    _sendCommand(['seek', sec, 'absolute']);
  }

  Future<void> setVolume(double volumePercent) async {
    _sendCommand(['set_property', 'volume', volumePercent.clamp(0.0, 200.0)]);
  }

  void enableLogMessages({String level = 'error'}) {
    _sendCommand(['request_log_messages', level]);
  }

  Future<void> setProperty(String name, dynamic value) async {
    _sendCommand(['set_property', name, value]);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    try {
      _socket.writeln(jsonEncode({'command': ['quit']}));
    } catch (_) {}
    await _sub?.cancel();
    try {
      await _socket.close();
    } catch (_) {}
    _process.kill();
    try {
      final f = File(socketPath);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }
}
