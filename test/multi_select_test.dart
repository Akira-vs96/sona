import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/shared/widgets/multi_select_bar.dart';

SonaTrack _track(String id, String title, {String? localPath, bool cloudSynced = false}) {
  return SonaTrack(
    id: id,
    sourceType: localPath != null ? TrackSourceType.local : TrackSourceType.online,
    title: title,
    artist: 'Artist $id',
    album: 'Album',
    durationMs: 180000,
    format: localPath != null ? 'FLAC' : 'OPUS',
    localPath: localPath,
    cloudSynced: cloudSynced,
  );
}

void main() {
  test('TrackSelectionController toggle, range select, selectAll, clear', () {
    final tracks = [_track('t1', 'One'), _track('t2', 'Two'), _track('t3', 'Three'), _track('t4', 'Four')];
    final sel = TrackSelectionController();

    sel.toggle('t1');
    expect(sel.count, 1);
    expect(sel.isActive, isTrue);

    sel.selectRange(tracks, 't3');
    expect(sel.selectedIds, {'t1', 't2', 't3'});

    sel.toggleSelectAll(tracks);
    expect(sel.count, 4);

    sel.toggleSelectAll(tracks);
    expect(sel.isActive, isFalse);

    sel.enterSelection('t2');
    expect(sel.contains('t2'), isTrue);
    sel.clear();
    expect(sel.count, 0);
    sel.dispose();
  });

  testWidgets('MultiSelectActionBar displays count, select all, and runs mass delete', (tester) async {
    final db = await SonaDatabase.openInMemory();
    final services = await SonaServices.bootstrap(overrideDb: db, enableNativePlayer: false);
    final tracks = [
      _track('t1', 'Song One'),
      _track('t2', 'Song Two', localPath: '/tmp/two.flac'),
    ];
    final sel = TrackSelectionController()..enterSelection('t1');
    List<String>? deletedIds;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sonaServicesProvider.overrideWithValue(services)],
        child: MaterialApp(
          theme: SonaTheme.build(Brightness.dark),
          home: Scaffold(
            body: MultiSelectActionBar(
              selection: sel,
              allTracks: tracks,
              deleteLabel: 'Удалить из медиатеки',
              onDelete: (selected) async {
                deletedIds = selected.map((t) => t.id).toList();
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Выбрано: 1'), findsOneWidget);
    expect(find.text('В плейлист…'), findsOneWidget);
    expect(find.text('В очередь'), findsOneWidget);
    expect(find.text('Скачать оффлайн'), findsOneWidget);
    expect(find.text('В облако (R2)'), findsNothing);

    await tester.tap(find.text('Выбрать все'));
    await tester.pump();
    expect(find.text('Выбрано: 2'), findsOneWidget);
    expect(find.text('В облако (R2)'), findsOneWidget);

    await tester.tap(find.text('Удалить из медиатеки'));
    await tester.pumpAndSettle();
    expect(deletedIds, ['t1', 't2']);
    expect(sel.isActive, isFalse);

    sel.dispose();
    await services.dispose();
  });
}
