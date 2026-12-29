import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/main.dart';

void main() {
  testWidgets('renders desktop studio shell and navigates to settings', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final db = await SonaDatabase.openInMemory();
    await db.upsertTrack(const SonaTrack(
      id: 'demo_1',
      sourceType: TrackSourceType.local,
      title: 'Graphite Pulse',
      artist: 'Sona Studio',
      album: 'Reference One',
      durationMs: 215000,
      format: 'FLAC',
      sampleRate: 44100,
      bitDepth: 16,
      isDownloaded: true,
    ));

    final services = await SonaServices.bootstrap(
      overrideDb: db,
      enableNativePlayer: false,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sonaServicesProvider.overrideWithValue(services)],
        child: const SonaApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Sona'), findsAtLeastNWidgets(1));
    expect(find.byTooltip('Свернуть'), findsOneWidget);
    expect(find.byTooltip('Развернуть'), findsOneWidget);
    expect(find.byTooltip('Закрыть в трей'), findsOneWidget);
    expect(find.text('Продолжить прослушивание'), findsOneWidget);
    expect(find.text('Недавно добавленные'), findsOneWidget);
    expect(find.text('Оффлайн-режим'), findsOneWidget);

    await tester.tap(find.text('Настройки'));
    await tester.pumpAndSettle();
    expect(find.text('10-полосный эквалайзер'), findsOneWidget);
    expect(find.text('Аудиодвижок (libmpv)'), findsOneWidget);

    await services.dispose();
  });

  testWidgets('renders mobile shell below 900px width', (tester) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final db = await SonaDatabase.openInMemory();
    final services = await SonaServices.bootstrap(
      overrideDb: db,
      enableNativePlayer: false,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sonaServicesProvider.overrideWithValue(services)],
        child: const SonaApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Главная'), findsOneWidget);
    expect(find.text('Поиск'), findsOneWidget);
    expect(find.text('Медиатека'), findsOneWidget);
    expect(find.text('Настройки'), findsOneWidget);

    await services.dispose();
  });

  testWidgets('opens playlist import dialog from desktop sidebar', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final db = await SonaDatabase.openInMemory();
    final services = await SonaServices.bootstrap(
      overrideDb: db,
      enableNativePlayer: false,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sonaServicesProvider.overrideWithValue(services)],
        child: const SonaApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Импорт плейлиста'));
    await tester.pumpAndSettle();

    expect(find.text('Импорт плейлиста'), findsOneWidget);
    expect(find.text('По ссылке'), findsOneWidget);
    expect(find.text('Из файла'), findsOneWidget);
    expect(find.text('Списком текста'), findsOneWidget);
    expect(find.text('Сразу скачать все треки в оффлайн'), findsOneWidget);

    await services.dispose();
  });

  testWidgets('desktop sidebar shows Favorites without duplicates and avoids overflow at 900x600', (tester) async {
    tester.view.physicalSize = const Size(900, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final db = await SonaDatabase.openInMemory();
    await db.upsertTrack(const SonaTrack(
      id: 'fav_demo',
      sourceType: TrackSourceType.local,
      title: 'Studio Favorite',
      artist: 'Sona Lab',
      album: 'Test Album',
      durationMs: 195000,
      format: 'FLAC',
      isFavorite: true,
      isDownloaded: true,
    ));

    final services = await SonaServices.bootstrap(
      overrideDb: db,
      enableNativePlayer: false,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sonaServicesProvider.overrideWithValue(services)],
        child: const SonaApp(),
      ),
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(SonaApp)));
    await tester.runAsync(() => container.read(sonaControllerProvider.notifier).refreshLibrary());
    await tester.pumpAndSettle();

    expect(find.text('Избранное'), findsOneWidget);
    expect(find.text('Оффлайн'), findsNothing);
    expect(find.text('Локальные папки'), findsNothing);

    await tester.tap(find.text('Избранное'));
    await tester.pumpAndSettle();
    expect(find.text('Любимые треки'), findsOneWidget);
    expect(find.text('1 трек • 3 мин'), findsOneWidget);
    expect(find.text('Studio Favorite'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await services.dispose();
  });

  testWidgets('mobile shell avoids overflow at narrow 360x640 viewport', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final db = await SonaDatabase.openInMemory();
    final services = await SonaServices.bootstrap(
      overrideDb: db,
      enableNativePlayer: false,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sonaServicesProvider.overrideWithValue(services)],
        child: const SonaApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Медиатека'));
    await tester.pumpAndSettle();
    expect(find.text('Все треки'), findsOneWidget);
    expect(find.text('Избранное'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await services.dispose();
  });

  testWidgets('cloud sync badge and quota bar render without overflow on desktop 900x600 and mobile 360x640', (tester) async {
    tester.view.physicalSize = const Size(900, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final db = await SonaDatabase.openInMemory();
    await db.upsertTrack(const SonaTrack(
      id: 'cloud_demo',
      sourceType: TrackSourceType.local,
      title: 'Cloud Reference Track',
      artist: 'Sona Studio',
      album: 'R2 Sync',
      durationMs: 210000,
      format: 'FLAC',
      isDownloaded: false,
      cloudSynced: true,
      cloudSizeBytes: 1024 * 1024 * 25,
    ));

    final services = await SonaServices.bootstrap(
      overrideDb: db,
      enableNativePlayer: false,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sonaServicesProvider.overrideWithValue(services)],
        child: const SonaApp(),
      ),
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(SonaApp)));
    await tester.runAsync(() => container.read(sonaControllerProvider.notifier).refreshLibrary());
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.cloud_done_outlined), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Медиатека'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.cloud_done_outlined), findsOneWidget);
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(360, 640);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await services.dispose();
  });

  testWidgets('custom desktop title bar stays visible on DesktopNowPlayingScreen', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final db = await SonaDatabase.openInMemory();
    final services = await SonaServices.bootstrap(
      overrideDb: db,
      enableNativePlayer: false,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sonaServicesProvider.overrideWithValue(services)],
        child: const SonaApp(),
      ),
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(SonaApp)));
    container.read(sonaControllerProvider.notifier).openNowPlaying();
    await tester.pumpAndSettle();

    expect(find.text('Sona'), findsOneWidget);
    expect(find.byTooltip('Свернуть'), findsOneWidget);
    expect(find.byTooltip('Развернуть'), findsOneWidget);
    expect(find.byTooltip('Закрыть в трей'), findsOneWidget);
    expect(find.text('Сейчас играет'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await services.dispose();
  });
}
