import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/core/theme/window_theme_bridge.dart';
import 'package:sona/l10n/app_localizations.dart';
import 'package:sona/features/desktop/desktop_shell.dart';
import 'package:sona/features/mobile/mobile_shell.dart';

bool isBenchmarkArgs(List<String> args) =>
    args.contains('--seed-benchmark') || args.contains('--bench-suite');

String benchmarkDatabasePath({Directory? tempDir}) =>
    p.join((tempDir ?? Directory.systemTemp).path, 'sona_bench.sqlite');

Future<void> main(List<String> args) async {
  final startStopwatch = Stopwatch()..start();
  WidgetsFlutterBinding.ensureInitialized();

  // Strict memory cap for decoded images (60 MiB / 150 images)
  PaintingBinding.instance.imageCache.maximumSizeBytes = 60 << 20;
  PaintingBinding.instance.imageCache.maximumSize = 150;

  try {
    MediaKit.ensureInitialized(
      libmpv: Platform.isLinux ? _findLinuxLibMpv() : null,
    );
  } catch (e) {
    debugPrint('MediaKit init warning: $e');
  }

  final isBench = isBenchmarkArgs(args);
  final services = await SonaServices.bootstrap(
    overrideDb: isBench
        ? await SonaDatabase.openPersistent(customPath: benchmarkDatabasePath())
        : null,
    isBenchmark: isBench,
  );

  // Optional benchmark hook: `sona --seed-benchmark` seeds 500+ tracks and logs timings
  if (args.contains('--seed-benchmark')) {
    await _seedBenchmarkData(services);
  }

  // Optional automated benchmark suite: idle -> playing -> tray bg -> 30 track switches
  if (args.contains('--bench-suite')) {
    unawaited(_runBenchSuite(services));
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

String? _findLinuxLibMpv() {
  final exeDir = File(Platform.resolvedExecutable).parent.path;
  final home = Platform.environment['HOME'];
  final candidates = <String>[
    p.join(exeDir, 'lib', 'libmpv.so.2'),
    p.join(exeDir, 'lib', 'libmpv.so.1'),
    p.join(exeDir, '..', 'lib', 'libmpv.so.2'),
    if (home != null && home.isNotEmpty)
      p.join(home, '.local', 'sysroot', 'usr', 'lib', 'x86_64-linux-gnu', 'libmpv.so.2'),
  ];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) {
      return candidate;
    }
  }
  return null;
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

Future<void> _runBenchSuite(SonaServices services) async {
  final dirPath = Platform.environment['SONA_BENCH_DIR'] ?? '/tmp/sona_bench';
  final dir = Directory(dirPath);
  final files = dir.existsSync()
      ? (dir.listSync().whereType<File>().where((f) => f.path.endsWith('.flac')).toList()
        ..sort((a, b) => a.path.compareTo(b.path)))
      : <File>[];
  final tracks = files.asMap().entries.map((e) {
    return SonaTrack(
      id: 'bench_sw_${e.key}',
      sourceType: TrackSourceType.local,
      title: 'Bench Track ${e.key + 1}',
      artist: 'Sona Audio Lab',
      album: 'Benchmark Suite',
      durationMs: 30000,
      format: 'FLAC',
      sampleRate: 44100,
      bitDepth: 16,
      localPath: e.value.path,
      isDownloaded: true,
    );
  }).toList();

  stdout.writeln('BENCH_PHASE=IDLE');
  await Future<void>.delayed(const Duration(seconds: 5));

  stdout.writeln('BENCH_PHASE=PLAYING');
  if (tracks.isNotEmpty) {
    await services.audio.playTrack(tracks.first, replaceQueue: tracks, queueIndex: 0);
  }
  await Future<void>.delayed(const Duration(seconds: 7));

  stdout.writeln('BENCH_PHASE=TRAY_BG');
  services.lifecycle.setWindowVisible(false);
  await Future<void>.delayed(const Duration(seconds: 7));

  stdout.writeln('BENCH_PHASE=SWITCH_30');
  services.lifecycle.setWindowVisible(true);
  if (tracks.isNotEmpty) {
    for (var i = 0; i < 30; i++) {
      final t = tracks[i % tracks.length];
      await services.audio.playTrack(t, queueIndex: i % tracks.length);
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
  }
  await Future<void>.delayed(const Duration(seconds: 5));

  stdout.writeln('BENCH_PHASE=DONE');
  await services.dispose();
  exit(0);
}

class SonaApp extends ConsumerWidget {
  const SonaApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(sonaControllerProvider.select((s) => s.themeMode));
    final localeCode = ref.watch(sonaControllerProvider.select((s) => s.localeCode));
    final flutterMode = switch (themeMode) {
      SonaThemeMode.dark => ThemeMode.dark,
      SonaThemeMode.light => ThemeMode.light,
      SonaThemeMode.system => ThemeMode.system,
    };
    final appLocale = switch (localeCode) {
      'ru' => const Locale('ru'),
      'en' => const Locale('en'),
      _ => null,
    };

    return MaterialApp(
      title: 'Sona',
      debugShowCheckedModeBanner: false,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: appLocale,
      theme: SonaTheme.build(Brightness.light),
      darkTheme: SonaTheme.build(Brightness.dark),
      themeMode: flutterMode,
      builder: (context, child) {
        final brightness = Theme.of(context).brightness;
        final overlayStyle = WindowThemeBridge.overlayStyleForBrightness(brightness);
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: child ?? const SizedBox.shrink(),
        );
      },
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
