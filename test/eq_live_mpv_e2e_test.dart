import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/audio/mpv_ipc_backend.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/models/sona_models.dart';

File _writeSineWav(String name, {required int sampleRate, required int seconds}) {
  final numSamples = sampleRate * seconds;
  final dataSize = numSamples * 2;
  final bytes = BytesBuilder();
  void writeAscii(String s) => bytes.add(s.codeUnits);
  void writeU32(int v) {
    final bd = ByteData(4)..setUint32(0, v, Endian.little);
    bytes.add(bd.buffer.asUint8List());
  }

  void writeU16(int v) {
    final bd = ByteData(2)..setUint16(0, v, Endian.little);
    bytes.add(bd.buffer.asUint8List());
  }

  writeAscii('RIFF');
  writeU32(36 + dataSize);
  writeAscii('WAVEfmt ');
  writeU32(16);
  writeU16(1);
  writeU16(1);
  writeU32(sampleRate);
  writeU32(sampleRate * 2);
  writeU16(2);
  writeU16(16);
  writeAscii('data');
  writeU32(dataSize);

  final pcm = ByteData(dataSize);
  for (var i = 0; i < numSamples; i++) {
    final t = i / sampleRate;
    final sample = (sin(2 * pi * 440.0 * t) * 16000).round().clamp(-32767, 32767);
    pcm.setInt16(i * 2, sample, Endian.little);
  }
  bytes.add(pcm.buffer.asUint8List());

  final file = File('${Directory.systemTemp.path}/$name');
  file.writeAsBytesSync(bytes.toBytes());
  return file;
}

void main() {
  final hasMpv = Process.runSync('which', ['mpv']).exitCode == 0;

  test(
    'Live mpv E2E: cycles all EQ presets, 5 bands (-12..+12), Preamp, ReplayGain, 44.1kHz & 22.05kHz WAV with ZERO filter errors',
    () async {
      final wav44k = _writeSineWav('sona_eq_e2e_44k.wav', sampleRate: 44100, seconds: 6);
      final wav22k = _writeSineWav('sona_eq_e2e_22k.wav', sampleRate: 22050, seconds: 6);
      final mpvErrors = <String>[];
      int? lastSampleRate;

      final backend = await MpvIpcBackend.start(
        ao: 'null',
        initialVolumePercent: SonaAudioEngine.computeEffectiveVolumePercent(0.85, 0.0),
        onSampleRateChanged: (sr) => lastSampleRate = sr,
        onError: mpvErrors.add,
      );
      expect(backend, isNotNull);
      backend!.enableLogMessages(level: 'error');

      try {
        await backend.open(wav44k.path, play: true);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(lastSampleRate, 44100);

        // 1. Cycle all 6 presets
        for (final preset in EqPreset.defaults) {
          final af = SonaAudioEngine.buildEqualizerAfString(
            gainsDb: preset.gainsDb,
            sampleRate: lastSampleRate,
          );
          await backend.setProperty('af', af);
          await Future<void>.delayed(const Duration(milliseconds: 60));
        }

        // 2. Sweep all 5 mobile bands (31, 125, 1k, 4k, 16k) to -12 dB and +12 dB
        for (final idx in const [0, 2, 5, 7, 9]) {
          for (final g in const [-12.0, 12.0]) {
            final gains = List<double>.filled(10, 0.0)..[idx] = g;
            final af = SonaAudioEngine.buildEqualizerAfString(
              gainsDb: gains,
              sampleRate: lastSampleRate,
            );
            await backend.setProperty('af', af);
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
        }

        // 3. Sweep Preamp (-12, -3.2, 0, +12 dB) via scalar volume curve
        for (final preamp in const [-12.0, -3.2, 0.0, 12.0]) {
          await backend.setVolume(SonaAudioEngine.computeEffectiveVolumePercent(0.85, preamp));
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }

        // 4. Toggle ReplayGain
        await backend.setProperty('replaygain', 'no');
        await backend.setProperty('replaygain', 'track');

        // 5. Switch to 22.05 kHz WAV with all bands boosted +12 dB (Nyquist guard drops 16 kHz)
        final fullBoost = List<double>.filled(10, 12.0);
        await backend.setProperty(
          'af',
          SonaAudioEngine.buildEqualizerAfString(gainsDb: fullBoost, sampleRate: 22050),
        );
        await backend.open(wav22k.path, play: true);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(lastSampleRate, 22050);

        // 6. Reset to Flat
        await backend.setProperty(
          'af',
          SonaAudioEngine.buildEqualizerAfString(
            gainsDb: EqPreset.defaults.first.gainsDb,
            sampleRate: lastSampleRate,
          ),
        );
        await backend.setVolume(SonaAudioEngine.computeEffectiveVolumePercent(0.85, 0.0));
        await Future<void>.delayed(const Duration(milliseconds: 120));

        expect(mpvErrors, isEmpty, reason: 'Unexpected mpv errors: $mpvErrors');
      } finally {
        await backend.dispose();
        if (wav44k.existsSync()) wav44k.deleteSync();
        if (wav22k.existsSync()) wav22k.deleteSync();
      }
    },
    skip: !hasMpv ? 'mpv binary not installed' : false,
  );
}
