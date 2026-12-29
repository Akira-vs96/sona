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
typedef _FreeStrNative = Void Function(Pointer<Utf8>);
typedef _FreeStrDart = void Function(Pointer<Utf8>);

String? _resolveRustLibPath() {
  final exeDir = p.dirname(Platform.resolvedExecutable);
  if (Platform.isLinux) {
    final candidates = [
      p.join(exeDir, 'lib', 'libsona_core.so'),
      p.join(exeDir, 'libsona_core.so'),
      p.join(Directory.current.path, 'rust_core', 'target', 'release', 'libsona_core.so'),
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
  } else if (Platform.isWindows) {
    final candidates = [
      p.join(exeDir, 'sona_core.dll'),
      p.join(Directory.current.path, 'rust_core', 'target', 'release', 'sona_core.dll'),
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
  } else if (Platform.isMacOS || Platform.isIOS) {
    final candidates = [p.join(exeDir, 'libsona_core.dylib')];
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
  }
  return null;
}

/// Bridge to the native Rust `sona_core` library, executed strictly inside background Isolates.
/// Gracefully falls back to pure-Dart Isolate scanner when native binary is absent.
class SonaRustBridge {
  static Future<List<SonaTrack>> scanDirectory(
    String directoryPath, {
    String? coverCacheDir,
  }) async {
    final libPath = _resolveRustLibPath();
    if (libPath == null) {
      return scanDirectoryDartFallback(directoryPath);
    }

    try {
      final rawJson = await Isolate.run(() {
        final dylib = DynamicLibrary.open(libPath);
        final scanFn = dylib.lookupFunction<_ScanDirNative, _ScanDirDart>('sona_scan_directory');
        final freeFn = dylib.lookupFunction<_FreeStrNative, _FreeStrDart>('sona_free_string');
        final dirPtr = directoryPath.toNativeUtf8();
        final cachePtr = (coverCacheDir ?? '').toNativeUtf8();
        try {
          final resPtr = scanFn(dirPtr, cachePtr);
          final out = resPtr.toDartString();
          freeFn(resPtr);
          return out;
        } finally {
          malloc.free(dirPtr);
          malloc.free(cachePtr);
        }
      });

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
      final rawJson = await Isolate.run(() {
        final dylib = DynamicLibrary.open(libPath);
        final wfFn = dylib.lookupFunction<_WaveformNative, _WaveformDart>('sona_compute_waveform');
        final freeFn = dylib.lookupFunction<_FreeStrNative, _FreeStrDart>('sona_free_string');
        final pathPtr = filePath.toNativeUtf8();
        try {
          final resPtr = wfFn(pathPtr, bars);
          final out = resPtr.toDartString();
          freeFn(resPtr);
          return out;
        } finally {
          malloc.free(pathPtr);
        }
      });

      final decoded = jsonDecode(rawJson);
      if (decoded is List && decoded.isNotEmpty) {
        return decoded
            .map((e) => (e as num).toDouble().clamp(0.08, 1.0))
            .toList(growable: false);
      }
    } catch (_) {}

    return computeWaveformDartFallback(filePath, bars: bars);
  }
}
