import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/shared/widgets/sona_queue_panel.dart';

late File _dummyAudioFile;

List<SonaTrack> _makeTracks(int count) => List.generate(
      count,
      (i) => SonaTrack(
        id: 'qw_$i',
        sourceType: TrackSourceType.local,
        title: 'Queue Song $i',
        artist: 'Artist $i',
        album: 'Album',
        durationMs: 180000,
        format: 'FLAC',
        localPath: _dummyAudioFile.path,
        isDownloaded: true,
      ),
    );

void main() {
  setUpAll(() {
    _dummyAudioFile = File('${Directory.systemTemp.path}/sona_queue_widget_test_dummy.flac');
    _dummyAudioFile.writeAsBytesSync(const [0, 1, 2, 3]);
  });

  tearDownAll(() {
    if (_dummyAudioFile.existsSync()) {
      _dummyAudioFile.deleteSync();
    }
  });
  testWidgets('SonaQueuePanel switches modes, searches large queue, and multi-selects', (tester) async {
    tester.view.physicalSize = const Size(420, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final db = await SonaDatabase.openInMemory();
    final services = await SonaServices.bootstrap(overrideDb: db, enableNativePlayer: false);
    final tracks = _makeTracks(25);
    await services.audio.playTrack(tracks.first, replaceQueue: tracks, queueIndex: 0);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sonaServicesProvider.overrideWithValue(services)],
        child: MaterialApp(
          theme: SonaTheme.build(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(
              width: 380,
              height: 760,
              child: SonaQueuePanel(isMobile: false),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Default mode chip visible
    expect(find.text('По порядку'), findsOneWidget);

    // Switch mode via chip menu
    await tester.tap(find.text('По порядку'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Случайная'));
    await tester.pumpAndSettle();
    expect(services.audio.queueMode.value, SonaQueueMode.shuffleLoop);
    expect(find.text('Случайная'), findsOneWidget);

    // Search icon visible because > 20 tracks
    await tester.tap(find.byTooltip('Поиск в очереди'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Queue Song 22');
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(ListView), matching: find.text('Queue Song 22')),
      findsOneWidget,
    );
    expect(find.text('Queue Song 1'), findsNothing);

    // Clear search
    await tester.tap(find.byTooltip('Поиск в очереди'));
    await tester.pumpAndSettle();

    // Multi-select and delete 2 items
    await tester.tap(find.byTooltip('Выбрать'));
    await tester.pumpAndSettle();
    final checkboxes = find.byType(Checkbox);
    await tester.tap(checkboxes.at(1));
    await tester.tap(checkboxes.at(2));
    await tester.pumpAndSettle();
    expect(find.text('Выбрано: 2'), findsOneWidget);

    await tester.tap(find.text('Удалить'));
    await tester.pumpAndSettle();
    expect(services.audio.queueItems.value.length, 23);

    expect(tester.takeException(), isNull);
    await services.dispose();
  });

  testWidgets('SonaQueuePanel supports Mobile swipe-to-dismiss with Undo', (tester) async {
    tester.view.physicalSize = const Size(412, 840);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final db = await SonaDatabase.openInMemory();
    final services = await SonaServices.bootstrap(overrideDb: db, enableNativePlayer: false);
    final tracks = _makeTracks(5);
    await services.audio.playTrack(tracks.first, replaceQueue: tracks, queueIndex: 0);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sonaServicesProvider.overrideWithValue(services)],
        child: MaterialApp(
          theme: SonaTheme.build(Brightness.dark),
          home: const Scaffold(
            body: SonaQueuePanel(isMobile: true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Queue Song 1'), findsOneWidget);
    await tester.drag(find.text('Queue Song 1'), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(services.audio.queueItems.value.length, 4);

    // Trigger Undo from controller toast action
    final container = ProviderScope.containerOf(tester.element(find.byType(SonaQueuePanel)));
    final toast = container.read(sonaControllerProvider).toast;
    expect(toast?.actionLabel, 'Отменить');
    toast!.onAction!();
    await tester.pumpAndSettle();
    expect(services.audio.queueItems.value.length, 5);

    expect(tester.takeException(), isNull);
    await services.dispose();
  });

  testWidgets('SonaQueuePanel performs zero rebuilds on 30 position progress ticks', (tester) async {
    final db = await SonaDatabase.openInMemory();
    final services = await SonaServices.bootstrap(overrideDb: db, enableNativePlayer: false);
    final tracks = _makeTracks(10);
    await services.audio.playTrack(tracks.first, replaceQueue: tracks, queueIndex: 0);

    var panelQueueStateListeners = 0;
    void onQueueStateChanged() => panelQueueStateListeners++;
    services.audio.queueState.addListener(onQueueStateChanged);

    var wrapperBuilds = 0;
    var rowElementCountBefore = 0;
    final panelKey = GlobalKey();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sonaServicesProvider.overrideWithValue(services)],
        child: MaterialApp(
          theme: SonaTheme.build(Brightness.dark),
          home: Scaffold(
            body: SizedBox(
              width: 340,
              height: 600,
              child: Builder(
                builder: (ctx) {
                  wrapperBuilds++;
                  return SonaQueuePanel(key: panelKey, isMobile: false);
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final initialWrapperBuilds = wrapperBuilds;
    final initialQueueNotifications = panelQueueStateListeners;
    // Track actual inner ListTile/row Element identity to verify rows are not rebuilt
    final initialRowWidgets = find
        .descendant(of: find.byKey(panelKey), matching: find.byType(InkWell))
        .evaluate()
        .map((e) => e.widget)
        .toList();
    rowElementCountBefore = initialRowWidgets.length;
    expect(rowElementCountBefore, greaterThan(0));

    // Simulate 30 position ticks (10 seconds at 3 Hz)
    for (var i = 1; i <= 30; i++) {
      services.audio.progress.value = PlaybackProgress(
        position: Duration(milliseconds: i * 333),
        duration: const Duration(minutes: 3),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }

    final afterRowWidgets = find
        .descendant(of: find.byKey(panelKey), matching: find.byType(InkWell))
        .evaluate()
        .map((e) => e.widget)
        .toList();

    expect(wrapperBuilds, initialWrapperBuilds);
    expect(panelQueueStateListeners, initialQueueNotifications);
    expect(afterRowWidgets.length, rowElementCountBefore);
    for (var i = 0; i < rowElementCountBefore; i++) {
      expect(identical(afterRowWidgets[i], initialRowWidgets[i]), isTrue);
    }
    expect(tester.takeException(), isNull);

    services.audio.queueState.removeListener(onQueueStateChanged);
    await services.dispose();
  });
}
