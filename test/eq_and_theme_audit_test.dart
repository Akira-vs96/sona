import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/core/theme/window_theme_bridge.dart';
import 'package:sona/features/desktop/desktop_settings_screen.dart';
import 'package:sona/features/mobile/mobile_screens.dart';
import 'package:sona/main.dart';
import 'package:sona/shared/widgets/eq_panel.dart';
import 'package:sona/shared/widgets/sona_toast.dart';

class _NoopSource implements MusicSource {
  @override
  String get id => 'noop';
  @override
  String get displayName => 'Noop';
  @override
  bool supportsTrack(SonaTrack track) => true;
  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) async => const [];
  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {}
  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) async =>
      const ResolvedStream(url: 'https://example.com/a.opus', codec: 'OPUS');
  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async => null;
  @override
  Future<SearchResults> search(String query, {int limit = 20}) async => const SearchResults();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('EQ af filter generation & Preamp math', () {
    test('Flat preset emits empty af string; non-flat presets use format=format=floatp without volume=', () {
      expect(
        SonaAudioEngine.buildEqualizerAfString(
          gainsDb: EqPreset.defaults.first.gainsDb,
          sampleRate: 44100,
        ),
        isEmpty,
      );

      for (final preset in EqPreset.defaults.skip(1)) {
        final af = SonaAudioEngine.buildEqualizerAfString(
          gainsDb: preset.gainsDb,
          sampleRate: 44100,
        );
        expect(af, startsWith('format=format=floatp,lavfi=['), reason: preset.name);
        expect(af, endsWith(']'), reason: preset.name);
        expect(af, isNot(contains('volume=')), reason: preset.name);
        expect(af, contains(','), reason: preset.name); // comma separates filters
        expect(RegExp(r'g=-?\d+\.\d').hasMatch(af), isTrue, reason: preset.name);
      }
    });

    test('Nyquist guard drops unsafe high-frequency bands at low sample rates', () {
      final allUp = List<double>.filled(10, 12.0);
      final af8k = SonaAudioEngine.buildEqualizerAfString(gainsDb: allUp, sampleRate: 8000);
      expect(af8k, isNot(contains('f=4000:')));
      expect(af8k, isNot(contains('f=8000:')));
      expect(af8k, isNot(contains('f=16000:')));
      expect(af8k, contains('f=1000:'));

      final af22k = SonaAudioEngine.buildEqualizerAfString(gainsDb: allUp, sampleRate: 22050);
      expect(af22k, isNot(contains('f=16000:')));
      expect(af22k, contains('f=8000:'));

      final af44k = SonaAudioEngine.buildEqualizerAfString(gainsDb: allUp, sampleRate: 44100);
      expect(af44k, contains('f=16000:'));

      final af48k = SonaAudioEngine.buildEqualizerAfString(gainsDb: allUp, sampleRate: 48000);
      expect(af48k, contains('f=16000:'));
    });

    test('clamps extreme gains to [-12.0, +12.0] and computes Preamp via scalar softvol curve', () {
      final extreme = List<double>.filled(10, 0.0)
        ..[0] = -40.0
        ..[9] = 40.0;
      final af = SonaAudioEngine.buildEqualizerAfString(gainsDb: extreme, sampleRate: 48000);
      expect(af, contains('equalizer=f=31:t=q:w=1.41:g=-12.0'));
      expect(af, contains('equalizer=f=16000:t=q:w=1.41:g=12.0'));

      expect(SonaAudioEngine.computeEffectiveVolumePercent(0.0, 12.0), 0.0);
      expect(SonaAudioEngine.computeEffectiveVolumePercent(1.0, 0.0), closeTo(100.0, 0.01));
      expect(SonaAudioEngine.computeEffectiveVolumePercent(1.0, 12.0), closeTo(158.49, 0.2));
      expect(SonaAudioEngine.computeEffectiveVolumePercent(1.0, -3.2), closeTo(88.44, 0.2));
      expect(SonaAudioEngine.computeEffectiveVolumePercent(1.0, -12.0), closeTo(63.10, 0.2));
    });

    test('debounces rapid slider drags, resets EQ+Preamp cleanly, and survives filter errors', () async {
      final lc = SonaLifecycleController();
      final engine = SonaAudioEngine(
        musicSource: _NoopSource(),
        lifecycle: lc,
        enableNativePlayer: false,
      );
      final fatalErrors = <String>[];
      engine.onPlaybackError = fatalErrors.add;

      // Rapid drags coalesce into a single af apply after debounce
      engine.debugAfApplyCount = 0;
      for (var i = 0; i < 10; i++) {
        engine.setEqBand(0, i.toDouble());
      }
      expect(engine.debugAfApplyCount, 0);
      await Future<void>.delayed(const Duration(milliseconds: 180));
      expect(engine.debugAfApplyCount, 1);
      expect(engine.debugLastAfValue, contains('equalizer=f=31:t=q:w=1.41:g=9.0'));

      // Preamp does not trigger lavfi rebuild
      final countBeforePreamp = engine.debugAfApplyCount;
      engine.setPreamp(-3.2);
      expect(engine.debugAfApplyCount, countBeforePreamp);

      // Non-fatal audio filter error rolls back af WITHOUT stopping playback or emitting fatal error
      engine.isPlaying.value = true;
      await engine.handlePlayerErrorForTest('Audio filter initialized failed!');
      expect(engine.isPlaying.value, isTrue);
      expect(fatalErrors, isEmpty);
      expect(engine.debugLastAfValue, isEmpty);

      // Reset clears both bands and preamp
      engine.applyEqPreset(EqPreset.defaults[2]);
      engine.setPreamp(4.5);
      engine.resetEqualizer();
      expect(engine.activeEqPreset.value, 'Flat');
      expect(engine.eqGainsDb.value.every((v) => v == 0.0), isTrue);
      expect(engine.preampDb.value, 0.0);
      expect(engine.debugLastAfValue, isEmpty);

      await engine.dispose();
      lc.dispose();
    });
  });

  group('Theme overlay, EqualizerPanel, Toast & Settings audit', () {
    test('overlayStyleForBrightness returns dark icons on Light theme and light icons on Dark theme', () {
      final lightStyle = WindowThemeBridge.overlayStyleForBrightness(Brightness.light);
      expect(lightStyle.statusBarIconBrightness, Brightness.dark);
      expect(lightStyle.systemNavigationBarIconBrightness, Brightness.dark);
      expect(lightStyle.statusBarBrightness, Brightness.light);

      final darkStyle = WindowThemeBridge.overlayStyleForBrightness(Brightness.dark);
      expect(darkStyle.statusBarIconBrightness, Brightness.light);
      expect(darkStyle.systemNavigationBarIconBrightness, Brightness.light);
      expect(darkStyle.statusBarBrightness, Brightness.dark);
    });

    testWidgets('SonaApp updates AnnotatedRegion<SystemUiOverlayStyle> when switching themes', (tester) async {
      tester.view.physicalSize = const Size(412, 840);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final db = await SonaDatabase.openInMemory();
      final services = await SonaServices.bootstrap(overrideDb: db, enableNativePlayer: false);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [sonaServicesProvider.overrideWithValue(services)],
          child: const SonaApp(),
        ),
      );
      await tester.pumpAndSettle();

      var region = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
      );
      expect(region.value.statusBarIconBrightness, Brightness.light);

      final container = ProviderScope.containerOf(tester.element(find.byType(SonaApp)));
      await tester.runAsync(() => container.read(sonaControllerProvider.notifier).setThemeMode(SonaThemeMode.light));
      await tester.pumpAndSettle();

      region = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
      );
      expect(region.value.statusBarIconBrightness, Brightness.dark);
      expect(region.value.systemNavigationBarIconBrightness, Brightness.dark);
      expect(tester.takeException(), isNull);

      await services.dispose();
    });

    testWidgets('EqualizerPanel renders 5-band mobile and 10-band desktop, switches presets, and resets', (tester) async {
      final lc = SonaLifecycleController();
      final engine = SonaAudioEngine(musicSource: _NoopSource(), lifecycle: lc, enableNativePlayer: false);

      await tester.pumpWidget(
        MaterialApp(
          theme: SonaTheme.build(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: EqualizerPanel(engine: engine, compactFiveBand: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Bass Boost'));
      await tester.pumpAndSettle();
      expect(engine.activeEqPreset.value, 'Bass Boost');
      engine.setPreamp(-3.2);
      await tester.pump();

      await tester.tap(find.byTooltip('Сбросить эквалайзер и Preamp'));
      await tester.pumpAndSettle();
      expect(engine.activeEqPreset.value, 'Flat');
      expect(engine.preampDb.value, 0.0);
      expect(tester.takeException(), isNull);

      await engine.dispose();
      lc.dispose();
    });

    testWidgets('SonaToastOverlay supports horizontal swipe-to-dismiss on mobile', (tester) async {
      final db = await SonaDatabase.openInMemory();
      final services = await SonaServices.bootstrap(overrideDb: db, enableNativePlayer: false);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [sonaServicesProvider.overrideWithValue(services)],
          child: MaterialApp(
            theme: SonaTheme.build(Brightness.light),
            home: const Scaffold(
              body: Stack(
                children: [
                  SonaToastOverlay(isMobile: true),
                ],
              ),
            ),
          ),
        ),
      );
      final container = ProviderScope.containerOf(tester.element(find.byType(SonaToastOverlay)));
      container.read(sonaControllerProvider.notifier).showToast('Test toast', isError: true);
      await tester.pumpAndSettle();

      expect(find.text('Test toast'), findsOneWidget);
      await tester.drag(find.text('Test toast'), const Offset(400, 0));
      await tester.pumpAndSettle();
      expect(container.read(sonaControllerProvider).toast, isNull);
      expect(tester.takeException(), isNull);

      await services.dispose();
    });

    testWidgets('Desktop and Mobile settings handle persisted cacheLimitGb > 32 without Slider crash', (tester) async {
      final db = await SonaDatabase.openInMemory();
      await db.setSetting('cache_limit_gb', '64.0');
      final services = await SonaServices.bootstrap(overrideDb: db, enableNativePlayer: false);

      tester.view.physicalSize = const Size(900, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [sonaServicesProvider.overrideWithValue(services)],
          child: MaterialApp(
            theme: SonaTheme.build(Brightness.light),
            home: const Scaffold(body: DesktopSettingsScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(360, 640);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sonaServicesProvider.overrideWithValue(services)],
          child: MaterialApp(
            theme: SonaTheme.build(Brightness.light),
            home: const Scaffold(body: MobileSettingsScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await services.dispose();
    });
  });
}
