import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/utils/local_track_id.dart';

const _supportedExtensions = {'.flac', '.mp3', '.opus', '.ogg', '.m4a', '.aac', '.wav'};

/// Pure-Dart Isolate fallback scanner & waveform generator.
/// Ensures tests and platforms without `libsona_core` work seamlessly.
Future<List<SonaTrack>> scanDirectoryDartFallback(String directoryPath) {
  return Isolate.run(() => _scanDirSync(directoryPath));
}

Future<List<double>> computeWaveformDartFallback(String filePath, {int bars = 72}) {
  return Isolate.run(() => _computeWaveformSync(filePath, bars));
}

List<SonaTrack> _scanDirSync(String directoryPath) {
  final dir = Directory(directoryPath);
  if (!dir.existsSync()) return const [];
  final out = <SonaTrack>[];
  try {
    for (final entity in dir.listSync(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final ext = p.extension(entity.path).toLowerCase();
      if (!_supportedExtensions.contains(ext)) continue;
      out.add(_readTrackBasic(entity, ext));
    }
  } catch (_) {}
  out.sort((a, b) => (a.localPath ?? '').compareTo(b.localPath ?? ''));
  return out;
}

SonaTrack _readTrackBasic(File file, String ext) {
  final stat = file.statSync();
  final format = ext.replaceFirst('.', '').toUpperCase();
  String title = p.basenameWithoutExtension(file.path);
  String artist = 'Unknown Artist';
  String album = 'Unknown Album';
  int durationMs = 0;
  int? sampleRate;
  int? bitDepth;
  int? bitrateKbps;

  try {
    final raf = file.openSync(mode: FileMode.read);
    try {
      final headerLen = math.min(64, stat.size);
      final header = raf.readSync(headerLen);

      // WAV PCM header inspection
      if (ext == '.wav' &&
          header.length >= 44 &&
          String.fromCharCodes(header.sublist(0, 4)) == 'RIFF' &&
          String.fromCharCodes(header.sublist(8, 12)) == 'WAVE') {
        final bd = ByteData.sublistView(header);
        sampleRate = bd.getUint32(24, Endian.little);
        final byteRate = bd.getUint32(28, Endian.little);
        bitDepth = bd.getUint16(34, Endian.little);
        if (byteRate > 0) {
          durationMs = (((stat.size - 44) / byteRate) * 1000).round();
          bitrateKbps = ((byteRate * 8) / 1000).round();
        }
      }

      // FLAC STREAMINFO block inspection
      if (ext == '.flac' &&
          header.length >= 42 &&
          String.fromCharCodes(header.sublist(0, 4)) == 'fLaC') {
        final blockType = header[4] & 0x7F;
        if (blockType == 0) {
          final sr = (header[18] << 12) | (header[19] << 4) | (header[20] >> 4);
          final bps = ((header[21] & 0x01) << 4) | (header[22] >> 4);
          final totalSamples =
              ((header[22] & 0x0F) << 32) |
              (header[23] << 24) |
              (header[24] << 16) |
              (header[25] << 8) |
              header[26];
          if (sr > 0) {
            sampleRate = sr;
            bitDepth = bps + 1;
            durationMs = ((totalSamples / sr) * 1000).round();
            if (durationMs > 0) {
              bitrateKbps = ((stat.size * 8) / durationMs).round();
            }
          }
        }
      }

      // ID3v1 tag at EOF for MP3
      if (ext == '.mp3' && stat.size > 128) {
        raf.setPositionSync(stat.size - 128);
        final tail = raf.readSync(128);
        if (String.fromCharCodes(tail.sublist(0, 3)) == 'TAG') {
          String readField(int start, int len) =>
              String.fromCharCodes(tail.sublist(start, start + len).takeWhile((b) => b != 0))
                  .trim();
          final t = readField(3, 30);
          final a = readField(33, 30);
          final al = readField(63, 30);
          if (t.isNotEmpty) title = t;
          if (a.isNotEmpty) artist = a;
          if (al.isNotEmpty) album = al;
        }
      }
    } finally {
      raf.closeSync();
    }
  } catch (_) {}

  final id = localTrackIdForPath(file.path);
  return SonaTrack(
    id: id,
    sourceType: TrackSourceType.local,
    title: title,
    artist: artist,
    album: album,
    durationMs: durationMs > 0 ? durationMs : 180000,
    format: format,
    sampleRate: sampleRate,
    bitDepth: bitDepth,
    bitrateKbps: bitrateKbps,
    localPath: file.path,
    isDownloaded: true,
    fileSizeBytes: stat.size,
    addedAt: stat.modified,
  );
}

List<double> _computeWaveformSync(String filePath, int numBars) {
  final bars = numBars.clamp(16, 256);
  final file = File(filePath);
  if (!file.existsSync()) return SonaTrack.generateFallbackWaveform(filePath, bars);
  final len = file.lengthSync();
  if (len < 64) return List<double>.filled(bars, 0.25);

  final peaks = List<double>.filled(bars, 0.2);
  final chunkSize = math.max(1, len ~/ bars);
  const sampleCap = 2048;

  final raf = file.openSync(mode: FileMode.read);
  try {
    for (var i = 0; i < bars; i++) {
      final offset = math.min(len - 1, i * chunkSize);
      raf.setPositionSync(offset);
      final toRead = math.min(sampleCap, math.min(chunkSize, len - offset));
      final buf = raf.readSync(toRead);
      if (buf.length < 2) continue;
      double acc = 0;
      for (var j = 1; j < buf.length; j++) {
        acc += (buf[j] - buf[j - 1]).abs();
      }
      peaks[i] = acc / (buf.length - 1);
    }
  } finally {
    raf.closeSync();
  }

  final maxVal = peaks.reduce(math.max);
  final norm = maxVal > 0.0001 ? maxVal : 1.0;
  return peaks.map((v) => (v / norm).clamp(0.08, 1.0)).toList(growable: false);
}
