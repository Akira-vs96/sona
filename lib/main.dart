import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/features/desktop/desktop_shell.dart';
import 'package:sona/features/mobile/mobile_shell.dart';

Future<void> main(List<String> args) async {
  final startStopwatch = Stopwatch()..start();
  WidgetsFlutterBinding.ensureInitialized();

  // Strict memory cap for decoded images (60 MiB / 150 images)
  PaintingBinding.instance.imageCache.maximumSizeBytes = 60 << 20;
  PaintingBinding.instance.imageCache.maximumSize = 150;

  try {
    MediaKit.ensureInitialized();
  } catch (e) {
    debugPrint('MediaKit init warning: $e');
  }

  final services = await SonaServices.bootstrap();

  // Optional benchmark hook: `sona --seed-benchmark` seeds 500+ tracks and logs timings
  if (args.contains('--seed-benchmark')) {
    await _seedBenchmarkData(services);
  }

  runApp(
    ProviderScope(
      overrides: [sonaServicesProvider.overrideWithValue(services)],
      child: const SonaApp(),
    ),
  );

  WidgetsBinding.instance.addPostFrameCallback((_) {
    startStopwatch.stop();
    debugPrint('SONA_COLD_START_FIRST_FRAME_MS=${startStopwatch.elapsedMilliseconds}');
  });
}

Future<void> _seedBenchmarkData(SonaServices services) async {
  final existing = await services.db.getAllTracks(limit: 10);
  if (existing.length < 10) {
    final now = DateTime.now();
    final batch = List<SonaTrack>.generate(520, (i) {
      final isFlac = i % 3 == 0;
      return SonaTrack(
        id: 'bench_${i.toString().padLeft(4, '0')}',
        sourceType: isFlac ? TrackSourceType.local : TrackSourceType.online,
        title: 'Studio Session Track #${i + 1}',
        artist: 'Artist ${(i % 24) + 1}',
        album: 'Archive Vol. ${(i % 12) + 1}',
        durationMs: (160 + (i % 140)) * 1000,
        format: isFlac ? 'FLAC' : 'OPUS',
        sampleRate: isFlac ? 44100 : 48000,
        bitDepth: isFlac ? 16 : null,
        bitrateKbps: isFlac ? 960 : 160,
        isDownloaded: isFlac,
        isFavorite: i % 15 == 0,
        addedAt: now.subtract(Duration(minutes: i)),
      );
    });
    await services.db.upsertTracksBatch(batch);
  }
  final sw = Stopwatch()..start();
  final hits = await services.db.searchLocalTracks('Session Track #25');
  sw.stop();
  debugPrint('SONA_DB_SEARCH_520_MS=${sw.elapsedMilliseconds} HITS=${hits.length}');

  // Auto-play first local fixture file if present via environment var
  final fixture = Platform.environment['SONA_BENCH_AUDIO'];
  if (fixture != null && File(fixture).existsSync()) {
    unawaited(services.audio.playTrack(SonaTrack(
      id: 'bench_fixture',
      sourceType: TrackSourceType.local,
      title: 'Studio Reference Tone',
      artist: 'Sona Audio Lab',
      album: 'Benchmark Suite',
      durationMs: 60000,
      format: 'FLAC',
      sampleRate: 44100,
      bitDepth: 16,
      localPath: fixture,
      isDownloaded: true,
    )));
  }
}

class SonaApp extends ConsumerWidget {
  const SonaApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(sonaControllerProvider.select((s) => s.themeMode));
    final flutterMode = switch (themeMode) {
      SonaThemeMode.dark => ThemeMode.dark,
      SonaThemeMode.light => ThemeMode.light,
      SonaThemeMode.system => ThemeMode.system,
    };

    return MaterialApp(
      title: 'Sona',
      debugShowCheckedModeBanner: false,
      theme: SonaTheme.build(Brightness.light),
      darkTheme: SonaTheme.build(Brightness.dark),
      themeMode: flutterMode,
      home: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 900) {
            return const DesktopShell();
          }
          return const MobileShell();
        },
      ),
    );
  }
}
