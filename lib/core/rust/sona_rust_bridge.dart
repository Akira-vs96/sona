import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/rust/dart_fallback_scanner.dart';
import 'package:sona/core/utils/local_track_id.dart';

typedef _ScanDirNative = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _ScanDirDart = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _WaveformNative = Pointer<Utf8> Function(Pointer<Utf8>, Uint32);
typedef _WaveformDart = Pointer<Utf8> Function(Pointer<Utf8>, int);
typedef _SingleStrNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _SingleStrDart = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _FreeStrNative = Void Function(Pointer<Utf8>);
typedef _FreeStrDart = void Function(Pointer<Utf8>);

String? _cachedLibPath;
bool _libPathChecked = false;

String? _resolveRustLibPath() {
  if (_libPathChecked) return _cachedLibPath;
  _libPathChecked = true;
  final exeDir = p.dirname(Platform.resolvedExecutable);
  if (Platform.isLinux) {
    final candidates = [
      p.join(exeDir, 'lib', 'libsona_core.so'),
      p.join(exeDir, 'libsona_core.so'),
      p.join(Directory.current.path, 'rust_core', 'target', 'release', 'libsona_core.so'),
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) {
        _cachedLibPath = c;
        return c;
      }
    }
  } else if (Platform.isWindows) {
    final candidates = [
      p.join(exeDir, 'sona_core.dll'),
      p.join(Directory.current.path, 'rust_core', 'target', 'release', 'sona_core.dll'),
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) {
        _cachedLibPath = c;
        return c;
      }
    }
  } else if (Platform.isMacOS || Platform.isIOS) {
    final candidates = [p.join(exeDir, 'libsona_core.dylib')];
    for (final c in candidates) {
      if (File(c).existsSync()) {
        _cachedLibPath = c;
        return c;
      }
    }
  } else if (Platform.isAndroid) {
    try {
      DynamicLibrary.open('libsona_core.so');
      _cachedLibPath = 'libsona_core.so';
      return _cachedLibPath;
    } catch (_) {}
  }
  return null;
}

/// Raw parsed entry returned by native `sona_parse_m3u`.
class NativeM3uEntry {
  const NativeM3uEntry({
    required this.path,
    required this.artist,
    required this.title,
    required this.durationMs,
  });

  final String path;
  final String artist;
  final String title;
  final int durationMs;
}

class NativeM3uResult {
  const NativeM3uResult({this.title, this.entries = const []});

  final String? title;
  final List<NativeM3uEntry> entries;
}

class NativeCsvSeed {
  const NativeCsvSeed({
    required this.title,
    required this.artist,
    required this.album,
    required this.durationMs,
    required this.rawLine,
  });

  final String title;
  final String artist;
  final String album;
  final int durationMs;
  final String rawLine;
}

class NativeLrcLine {
  const NativeLrcLine({
    required this.timestampMs,
    required this.text,
  });

  final int timestampMs;
  final String text;
}

/// Bridge to the native Rust `sona_core` library, executed strictly inside background Isolates.
/// Gracefully falls back to pure-Dart implementations when native binary is absent.
class SonaRustBridge {
  static bool get isNativeAvailable => _resolveRustLibPath() != null;

  static SendPort? _workerPort;
  static String? _workerLibPath;
  static Future<SendPort?>? _workerStarting;

  /// Clears cached library lookup (used mainly by tests).
  static void resetLibraryCache() {
    _libPathChecked = false;
    _cachedLibPath = null;
    _workerPort = null;
    _workerLibPath = null;
    _workerStarting = null;
  }

  static Future<SendPort?> _ensureWorker(String libPath) {
    if (_workerPort != null && _workerLibPath == libPath) {
      return Future.value(_workerPort);
    }
    final pending = _workerStarting;
    if (pending != null && _workerLibPath == libPath) return pending;
    _workerLibPath = libPath;
    final completer = _spawnWorker(libPath);
    _workerStarting = completer;
    return completer;
  }

  static Future<SendPort?> _spawnWorker(String libPath) async {
    try {
      final readyPort = ReceivePort();
      await Isolate.spawn(_rustWorkerMain, (readyPort.sendPort, libPath));
      final msg = await readyPort.first;
      readyPort.close();
      if (msg is SendPort) {
        _workerPort = msg;
        return msg;
      }
    } catch (_) {}
    _workerStarting = null;
    return null;
  }

  static Future<String?> _sendWorkerRequest(String libPath, Map<String, Object?> payload) async {
    final port = await _ensureWorker(libPath);
    if (port == null) return null;
    final reply = ReceivePort();
    port.send({...payload, 'reply': reply.sendPort});
    final res = await reply.first;
    reply.close();
    if (res is String) return res;
    return null;
  }

  static void _rustWorkerMain((SendPort, String) init) {
    final (readyPort, libPath) = init;
    DynamicLibrary dylib;
    try {
      dylib = DynamicLibrary.open(libPath);
    } catch (_) {
      readyPort.send(null);
      return;
    }
    final freeFn = dylib.lookupFunction<_FreeStrNative, _FreeStrDart>('sona_free_string');
    final scanFn = dylib.lookupFunction<_ScanDirNative, _ScanDirDart>('sona_scan_directory');
    final wfFn = dylib.lookupFunction<_WaveformNative, _WaveformDart>('sona_compute_waveform');
    final singleCache = <String, _SingleStrDart>{};

    final commands = ReceivePort();
    readyPort.send(commands.sendPort);

    commands.listen((raw) {
      if (raw is! Map) return;
      final reply = raw['reply'] as SendPort?;
      if (reply == null) return;
      final op = raw['op'] as String?;
      try {
        switch (op) {
          case 'single':
            final symbol = raw['symbol'] as String;
            final input = raw['input'] as String;
            final fn = singleCache.putIfAbsent(
              symbol,
              () => dylib.lookupFunction<_SingleStrNative, _SingleStrDart>(symbol),
            );
            final inPtr = input.toNativeUtf8();
            try {
              final resPtr = fn(inPtr);
              if (resPtr == nullptr) {
                reply.send(null);
              } else {
                try {
                  reply.send(resPtr.toDartString());
                } finally {
                  freeFn(resPtr);
                }
              }
            } finally {
              malloc.free(inPtr);
            }
          case 'scan':
            final dir = raw['dir'] as String;
            final cache = raw['cache'] as String;
            final dirPtr = dir.toNativeUtf8();
            final cachePtr = cache.toNativeUtf8();
            try {
              final resPtr = scanFn(dirPtr, cachePtr);
              if (resPtr == nullptr) {
                reply.send(null);
              } else {
                try {
                  reply.send(resPtr.toDartString());
                } finally {
                  freeFn(resPtr);
                }
              }
            } finally {
              malloc.free(dirPtr);
              malloc.free(cachePtr);
            }
          case 'waveform':
            final path = raw['path'] as String;
            final bars = raw['bars'] as int;
            final pathPtr = path.toNativeUtf8();
            try {
              final resPtr = wfFn(pathPtr, bars);
              if (resPtr == nullptr) {
                reply.send(null);
              } else {
                try {
                  reply.send(resPtr.toDartString());
                } finally {
                  freeFn(resPtr);
                }
              }
            } finally {
              malloc.free(pathPtr);
            }
          default:
            reply.send(null);
        }
      } catch (_) {
        reply.send(null);
      }
    });
  }

  static Future<String?> _callSingleStringFn(String symbol, String input) async {
    final libPath = _resolveRustLibPath();
    if (libPath == null) return null;
    try {
      return await _sendWorkerRequest(libPath, {
        'op': 'single',
        'symbol': symbol,
        'input': input,
      });
    } catch (_) {
      return null;
    }
  }

  static Future<List<SonaTrack>> scanDirectory(
    String directoryPath, {
    String? coverCacheDir,
  }) async {
    final libPath = _resolveRustLibPath();
    if (libPath == null) {
      return scanDirectoryDartFallback(directoryPath);
    }

    try {
      final rawJson = await _sendWorkerRequest(libPath, {
        'op': 'scan',
        'dir': directoryPath,
        'cache': coverCacheDir ?? '',
      });
      if (rawJson == null) {
        return await scanDirectoryDartFallback(directoryPath);
      }

      final list = jsonDecode(rawJson);
      if (list is! List) return const [];
      return list.whereType<Map<String, dynamic>>().map((m) {
        final localPath = m['local_path'] as String? ?? '';
        final id = localTrackIdForPath(localPath);
        final artPath = m['artwork_path'] as String?;
        return SonaTrack(
          id: id,
          sourceType: TrackSourceType.local,
          title: (m['title'] as String?) ?? p.basenameWithoutExtension(localPath),
          artist: (m['artist'] as String?) ?? 'Unknown Artist',
          album: (m['album'] as String?) ?? 'Unknown Album',
          durationMs: (m['duration_ms'] as num?)?.toInt() ?? 0,
          format: (m['format'] as String?) ?? 'AUDIO',
          sampleRate: (m['sample_rate'] as num?)?.toInt(),
          bitDepth: (m['bit_depth'] as num?)?.toInt(),
          bitrateKbps: (m['bitrate_kbps'] as num?)?.toInt(),
          artworkUrl: artPath != null && artPath.isNotEmpty ? 'file://$artPath' : null,
          localPath: localPath,
          isDownloaded: true,
          fileSizeBytes: (m['file_size_bytes'] as num?)?.toInt() ?? 0,
          addedAt: DateTime.now(),
        );
      }).toList(growable: false);
    } catch (_) {
      return scanDirectoryDartFallback(directoryPath);
    }
  }

  static Future<List<double>> computeWaveform(String filePath, {int bars = 72}) async {
    final libPath = _resolveRustLibPath();
    if (libPath == null) {
      return computeWaveformDartFallback(filePath, bars: bars);
    }

    try {
      final rawJson = await _sendWorkerRequest(libPath, {
        'op': 'waveform',
        'path': filePath,
        'bars': bars,
      });
      if (rawJson == null) {
        return await computeWaveformDartFallback(filePath, bars: bars);
      }

      final decoded = jsonDecode(rawJson);
      if (decoded is List && decoded.isNotEmpty) {
        return decoded
            .map((e) => (e as num).toDouble().clamp(0.08, 1.0))
            .toList(growable: false);
      }
    } catch (_) {}

    return computeWaveformDartFallback(filePath, bars: bars);
  }

  /// Parses synced LRC text using native Rust zero-regex parser when available.
  /// Returns `null` when native library is absent so caller can use pure-Dart fallback.
  static Future<List<NativeLrcLine>?> parseLrc(String rawLrc) async {
    final rawJson = await _callSingleStringFn('sona_parse_lrc', rawLrc);
    if (rawJson == null) return null;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! List) return null;
      return decoded
          .whereType<Map<String, dynamic>>()
          .map((m) => NativeLrcLine(
                timestampMs: (m['timestamp_ms'] as num?)?.toInt() ?? 0,
                text: (m['text'] as String?) ?? '',
              ))
          .toList(growable: false);
    } catch (_) {
      return null;
    }
  }

  /// Parses `.m3u` / `.m3u8` text using native Rust parser when available.
  static Future<NativeM3uResult?> parseM3u(String content) async {
    final rawJson = await _callSingleStringFn('sona_parse_m3u', content);
    if (rawJson == null) return null;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;
      final title = decoded['title'] as String?;
      final entriesRaw = decoded['entries'] as List? ?? const [];
      final entries = entriesRaw
          .whereType<Map<String, dynamic>>()
          .map((m) => NativeM3uEntry(
                path: (m['path'] as String?) ?? '',
                artist: (m['artist'] as String?) ?? '',
                title: (m['title'] as String?) ?? '',
                durationMs: (m['duration_ms'] as num?)?.toInt() ?? 0,
              ))
          .toList(growable: false);
      return NativeM3uResult(title: title, entries: entries);
    } catch (_) {
      return null;
    }
  }

  /// Parses `.csv` playlist exports using native Rust RFC-4180 parser when available.
  static Future<List<NativeCsvSeed>?> parseCsv(String content) async {
    final rawJson = await _callSingleStringFn('sona_parse_csv', content);
    if (rawJson == null) return null;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! List) return null;
      return decoded
          .whereType<Map<String, dynamic>>()
          .map((m) => NativeCsvSeed(
                title: (m['title'] as String?) ?? '',
                artist: (m['artist'] as String?) ?? '',
                album: (m['album'] as String?) ?? '',
                durationMs: (m['duration_ms'] as num?)?.toInt() ?? 0,
                rawLine: (m['raw_line'] as String?) ?? '',
              ))
          .toList(growable: false);
    } catch (_) {
      return null;
    }
  }

  /// Filters, deduplicates, and sorts large track lists (`>= 2000` tracks) via native Rust.
  /// Returns original indices into [tracks], or `null` if native library is unavailable
  /// or list size is below the FFI threshold (unless [forceNative] is true for benchmarks).
  static Future<List<int>?> batchFilterSortIndices(
    List<SonaTrack> tracks, {
    String query = '',
    String sortBy = 'none',
    bool ascending = true,
    bool dedupe = false,
    bool forceNative = false,
  }) async {
    if (!forceNative && tracks.length < 2000) return null;
    if (_resolveRustLibPath() == null) return null;

    final req = jsonEncode({
      'items': tracks
          .map((t) => {
                'id': t.id,
                'title': t.title,
                'artist': t.artist,
                'album': t.album,
                'format': t.format,
                'duration_ms': t.durationMs,
              })
          .toList(growable: false),
      'query': query,
      'sort_by': sortBy,
      'ascending': ascending,
      'dedupe': dedupe,
    });
    final rawJson = await _callSingleStringFn('sona_batch_process_tracks', req);
    if (rawJson == null) return null;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;
      final list = decoded['indices'];
      if (list is! List) return null;
      return list.map((e) => (e as num).toInt()).toList(growable: false);
    } catch (_) {
      return null;
    }
  }
}
