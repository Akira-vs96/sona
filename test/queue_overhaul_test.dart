import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sync/sync_service.dart';

class _TrackingMusicSource implements MusicSource {
  _TrackingMusicSource({this.failIds = const {}});

  final Set<String> failIds;
  final Map<String, int> resolveCounts = {};

  @override
  String get id => 'tracking';
  @override
  String get displayName => 'Tracking';
  @override
  bool supportsTrack(SonaTrack track) => true;
  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) async => const [];
  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {}
  @override
  Future<SearchResults> search(String query, {int limit = 20}) async => const SearchResults();
  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async =>
      failIds.contains(track.id) ? null : 'https://example.com/${track.id}.opus';
  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) async {
    resolveCounts[track.id] = (resolveCounts[track.id] ?? 0) + 1;
    if (failIds.contains(track.id)) return null;
    return ResolvedStream(
      url: 'https://example.com/${track.id}.opus',
      codec: 'OPUS',
      bitrateKbps: 160,
      routeName: 'fake',
    );
  }
}

SonaTrack _t(String id, {int durationMs = 180000}) => SonaTrack(
      id: id,
      sourceType: TrackSourceType.online,
      title: 'Track $id',
      artist: 'Artist $id',
      album: 'Album',
      durationMs: durationMs,
      format: 'OPUS',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Queue mode state machine', () {
    test('defaults to Repeat All (normalLoop) and loops seamlessly back to index 0', () async {
      final lc = SonaLifecycleController();
      final src = _TrackingMusicSource();
      final engine = SonaAudioEngine(musicSource: src, lifecycle: lc, enableNativePlayer: false);

      expect(engine.repeatMode.value, SonaRepeatMode.all);
      expect(engine.queueMode.value, SonaQueueMode.normalLoop);

      final tracks = [_t('a'), _t('b'), _t('c')];
      await engine.playTrack(tracks.last, replaceQueue: tracks, queueIndex: 2);
      await engine.seek(const Duration(seconds: 170));
      await engine.triggerTrackCompletedForTest();

      expect(engine.currentIndex.value, 0);
      expect(engine.currentTrack.value?.id, 'a');
      expect(engine.isPlaying.value, isTrue);

      await engine.dispose();
      lc.dispose();
    });

    test('shuffleLoop reshuffles on wrap with first != lastPlayed across 20 rounds', () async {
      final lc = SonaLifecycleController();
      final src = _TrackingMusicSource();
      final engine = SonaAudioEngine(
        musicSource: src,
        lifecycle: lc,
        enableNativePlayer: false,
        random: Random(123),
      );
      final tracks = List.generate(5, (i) => _t('s$i'));
      await engine.playTrack(tracks[0], replaceQueue: tracks, queueIndex: 0);
      engine.setQueueMode(SonaQueueMode.shuffleLoop);
      expect(engine.queueMode.value, SonaQueueMode.shuffleLoop);
      expect(engine.queueItems.value.first.track.id, 's0');

      for (var round = 0; round < 20; round++) {
        // Jump to last index and finish track
        final lastIdx = engine.queueItems.value.length - 1;
        await engine.jumpToIndex(lastIdx);
        final lastPlayedId = engine.currentTrack.value!.id;
        await engine.seek(const Duration(seconds: 170));
        await engine.triggerTrackCompletedForTest();

        expect(engine.currentIndex.value, 0);
        expect(engine.currentTrack.value!.id, isNot(lastPlayedId));
        expect(engine.isPlaying.value, isTrue);
      }

      await engine.dispose();
      lc.dispose();
    });

    test('repeatOne loops current track automatically while manual next/prev advances', () async {
      final lc = SonaLifecycleController();
      final src = _TrackingMusicSource();
      final engine = SonaAudioEngine(musicSource: src, lifecycle: lc, enableNativePlayer: false);
      final tracks = [_t('x'), _t('y'), _t('z')];
      await engine.playTrack(tracks[1], replaceQueue: tracks, queueIndex: 1);
      engine.setQueueMode(SonaQueueMode.repeatOne);

      await engine.seek(const Duration(seconds: 175));
      await engine.triggerTrackCompletedForTest();
      expect(engine.currentTrack.value?.id, 'y');
      expect(engine.currentPosition, Duration.zero);
      expect(engine.isPlaying.value, isTrue);

      await engine.next();
      expect(engine.currentTrack.value?.id, 'z');
      await engine.previous();
      expect(engine.currentTrack.value?.id, 'y');

      await engine.dispose();
      lc.dispose();
    });

    test('repeatOff stops cleanly at end of queue', () async {
      final lc = SonaLifecycleController();
      final src = _TrackingMusicSource();
      final engine = SonaAudioEngine(musicSource: src, lifecycle: lc, enableNativePlayer: false);
      final tracks = [_t('1'), _t('2')];
      await engine.playTrack(tracks.last, replaceQueue: tracks, queueIndex: 1);
      engine.setQueueMode(SonaQueueMode.repeatOff);

      await engine.seek(const Duration(seconds: 175));
      await engine.triggerTrackCompletedForTest();
      expect(engine.isPlaying.value, isFalse);
      expect(engine.currentIndex.value, 1);

      await engine.dispose();
      lc.dispose();
    });

    test('previous() seeks to 0 when > 3s and goes to previous track when <= 3s', () async {
      final lc = SonaLifecycleController();
      final src = _TrackingMusicSource();
      final engine = SonaAudioEngine(musicSource: src, lifecycle: lc, enableNativePlayer: false);
      final tracks = [_t('p0'), _t('p1'), _t('p2')];
      await engine.playTrack(tracks[1], replaceQueue: tracks, queueIndex: 1);

      await engine.seek(const Duration(seconds: 5));
      await engine.previous();
      expect(engine.currentIndex.value, 1);
      expect(engine.currentPosition, Duration.zero);

      await engine.seek(const Duration(seconds: 3));
      await engine.previous();
      expect(engine.currentIndex.value, 0);
      expect(engine.currentTrack.value?.id, 'p0');

      // Wrap from 0 to last in normalLoop
      await engine.seek(const Duration(seconds: 1));
      await engine.previous();
      expect(engine.currentIndex.value, 2);

      // In repeatOff, stays at 0
      engine.setQueueMode(SonaQueueMode.repeatOff);
      await engine.jumpToIndex(0);
      await engine.seek(const Duration(seconds: 2));
      await engine.previous();
      expect(engine.currentIndex.value, 0);

      await engine.dispose();
      lc.dispose();
    });

    test('1-track queue restarts without network re-resolve', () async {
      final lc = SonaLifecycleController();
      final src = _TrackingMusicSource();
      final engine = SonaAudioEngine(musicSource: src, lifecycle: lc, enableNativePlayer: false);
      final single = _t('solo');
      await engine.playTrack(single, replaceQueue: [single], queueIndex: 0);
      expect(src.resolveCounts['solo'], 1);

      await engine.seek(const Duration(seconds: 160));
      await engine.triggerTrackCompletedForTest();
      expect(engine.currentTrack.value?.id, 'solo');
      expect(engine.currentPosition, Duration.zero);
      expect(src.resolveCounts['solo'], 1);

      engine.setQueueMode(SonaQueueMode.repeatOne);
      await engine.next();
      expect(src.resolveCounts['solo'], 1);

      await engine.dispose();
      lc.dispose();
    });

    test('manual priority edits (addNext/moveToNext) override Shuffle order', () async {
      final lc = SonaLifecycleController();
      final src = _TrackingMusicSource();
      final engine = SonaAudioEngine(
        musicSource: src,
        lifecycle: lc,
        enableNativePlayer: false,
        random: Random(7),
      );
      final tracks = List.generate(6, (i) => _t('m$i'));
      await engine.playTrack(tracks[0], replaceQueue: tracks, queueIndex: 0);
      engine.setShuffle(true);

      final injected = _t('vip');
      engine.addNext([injected]);
      expect(engine.queueItems.value[1].track.id, 'vip');

      await engine.next();
      expect(engine.currentTrack.value?.id, 'vip');

      // Drag index 4 directly under current (index 1 -> 2)
      final draggedId = engine.queueItems.value[4].track.id;
      engine.moveToNext(4);
      expect(engine.queueItems.value[engine.currentIndex.value + 1].track.id, draggedId);
      await engine.next();
      expect(engine.currentTrack.value?.id, draggedId);

      await engine.dispose();
      lc.dispose();
    });

    test('circuit breaker skips broken track and stops when all tracks fail', () async {
      final lc = SonaLifecycleController();
      final src = _TrackingMusicSource(failIds: {'b1'});
      final errors = <String>[];
      final engine = SonaAudioEngine(musicSource: src, lifecycle: lc, enableNativePlayer: false);
      engine.onPlaybackError = errors.add;

      final tracks = [_t('b1'), _t('ok1'), _t('ok2')];
      await engine.playTrack(tracks[0], replaceQueue: tracks, queueIndex: 0);
      expect(errors, isEmpty);
      expect(engine.currentTrack.value?.id, 'ok1');
      expect(engine.isPlaying.value, isTrue);
      expect(engine.consecutiveFailures, 0);

      // All tracks unavailable -> circuit breaker stops cleanly with clear message
      final badSrc = _TrackingMusicSource(failIds: {'x1', 'x2', 'x3'});
      final badErrors = <String>[];
      final lc2 = SonaLifecycleController();
      final badEngine = SonaAudioEngine(musicSource: badSrc, lifecycle: lc2, enableNativePlayer: false);
      badEngine.onPlaybackError = badErrors.add;
      final badTracks = [_t('x1'), _t('x2'), _t('x3')];
      await badEngine.playTrack(badTracks[0], replaceQueue: badTracks, queueIndex: 0);

      expect(badEngine.isPlaying.value, isFalse);
      expect(badErrors.length, 1);
      expect(badErrors.first, SonaAudioEngine.kAllQueueTracksUnavailableMessage);

      await engine.dispose();
      await badEngine.dispose();
      lc.dispose();
      lc2.dispose();
    });

    test('sleep timer pauses playback even with repeatOne / normalLoop active', () async {
      final lc = SonaLifecycleController();
      final src = _TrackingMusicSource();
      final engine = SonaAudioEngine(musicSource: src, lifecycle: lc, enableNativePlayer: false);
      final single = _t('sleep1');
      await engine.playTrack(single, replaceQueue: [single], queueIndex: 0);
      engine.setQueueMode(SonaQueueMode.repeatOne);
      engine.setSleepTimer(null, endOfTrack: true);

      await engine.seek(const Duration(seconds: 170));
      await engine.triggerTrackCompletedForTest();
      expect(engine.isPlaying.value, isFalse);
      expect(engine.sleepTimer.value.isActive, isFalse);

      await engine.dispose();
      lc.dispose();
    });

    test('pre-resolve caches next track and consumes it on next()', () async {
      final lc = SonaLifecycleController();
      final src = _TrackingMusicSource();
      final engine = SonaAudioEngine(
        musicSource: src,
        lifecycle: lc,
        enableNativePlayer: false,
        enablePreResolve: true,
      );
      await engine.playTrack(_t('pr1'), replaceQueue: [_t('pr1'), _t('pr2')], queueIndex: 0);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(src.resolveCounts['pr2'], 1);

      await engine.next();
      expect(engine.currentTrack.value?.id, 'pr2');
      // Consumed pre-resolved cache instead of calling resolveStream a second time!
      expect(src.resolveCounts['pr2'], 1);

      await engine.dispose();
      lc.dispose();
    });
  });

  group('Queue editing & persistence', () {
    test('supports full editing suite with unique queueItemId for duplicates', () async {
      final lc = SonaLifecycleController();
      final src = _TrackingMusicSource();
      final engine = SonaAudioEngine(
        musicSource: src,
        lifecycle: lc,
        enableNativePlayer: false,
        random: Random(9),
      );
      final a = _t('a');
      final b = _t('b');
      final c = _t('c');
      await engine.playTrack(a, replaceQueue: [a, b, a, c, b], queueIndex: 0);

      final ids = engine.queueItems.value.map((e) => e.queueItemId).toSet();
      expect(ids.length, 5); // Every duplicate gets a distinct queueItemId

      // Reorder current track from 0 -> 2
      engine.reorderQueue(0, 3);
      expect(engine.currentIndex.value, 2);
      expect(engine.currentTrack.value?.id, 'a');

      // Move up / down
      engine.moveUp(2);
      expect(engine.currentIndex.value, 1);
      engine.moveDown(1);
      expect(engine.currentIndex.value, 2);

      // Remove duplicates keeps current item and first occurrence of others
      final activeItemId = engine.currentQueueItemId;
      final removedDupes = engine.removeDuplicates();
      expect(removedDupes, 2);
      expect(engine.queueItems.value.map((e) => e.track.id).toSet(), {'a', 'b', 'c'});
      expect(engine.currentQueueItemId, activeItemId);

      // Shuffle remaining leaves current untouched
      engine.addToEnd([_t('d'), _t('e'), _t('f')]);
      final beforeIdx = engine.currentIndex.value;
      engine.shuffleRemaining();
      expect(engine.currentIndex.value, beforeIdx);
      expect(engine.currentQueueItemId, activeItemId);

      // Clear upcoming + Undo
      final upSnap = engine.clearUpcoming();
      expect(upSnap, isNotNull);
      expect(engine.queueItems.value.length, beforeIdx + 1);
      await engine.restoreSnapshot(upSnap!);
      expect(engine.queueItems.value.length, greaterThan(beforeIdx + 1));

      // Remove current + Undo
      final curSnap = engine.removeAt(engine.currentIndex.value);
      expect(curSnap, isNotNull);
      await engine.restoreSnapshot(curSnap!);
      expect(engine.currentQueueItemId, activeItemId);

      // Clear queue + Undo
      final clearSnap = engine.clearQueue();
      expect(clearSnap, isNotNull);
      expect(engine.queueItems.value, isEmpty);
      await engine.restoreSnapshot(clearSnap!);
      expect(engine.queueItems.value, isNotEmpty);

      await engine.dispose();
      lc.dispose();
    });

    test('persists duplicates, queueItemIds, mode, index, and position across restart', () async {
      final db = await SonaDatabase.openInMemory();
      final t1 = _t('d1');
      final t2 = _t('d2');
      await db.upsertTracksBatch([t1, t2]);

      final lc1 = SonaLifecycleController();
      final e1 = SonaAudioEngine(musicSource: _TrackingMusicSource(), lifecycle: lc1, enableNativePlayer: false);
      e1.onPersistSettings = db.setSettingsBatch;
      e1.setQueueMode(SonaQueueMode.repeatOne);
      await e1.playTrack(t1, replaceQueue: [t1, t2, t1], queueIndex: 2);
      final savedItemId = e1.currentQueueItemId;
      await e1.seek(const Duration(seconds: 44));
      await e1.flushPersistence();

      final settings = await db.getAllSettings();
      final lc2 = SonaLifecycleController();
      final e2 = SonaAudioEngine(musicSource: _TrackingMusicSource(), lifecycle: lc2, enableNativePlayer: false);
      e2.restoreFromSettings(settings, [t1, t2]);

      expect(e2.queueItems.value.length, 3);
      expect(e2.queueItems.value.map((e) => e.queueItemId).toSet().length, 3);
      expect(e2.currentIndex.value, 2);
      expect(e2.currentQueueItemId, savedItemId);
      expect(e2.queueMode.value, SonaQueueMode.repeatOne);
      expect(e2.progress.value.position, const Duration(seconds: 44));

      await e1.dispose();
      await e2.dispose();
      lc1.dispose();
      lc2.dispose();
      await db.close();
    });

    test('Free-Tier sync guard blocks queue & playback mode auto-sync spam', () {
      expect(SyncService.isSyncableSettingKey('audio_queue_v2'), isFalse);
      expect(SyncService.isSyncableSettingKey('audio_original_queue_v2'), isFalse);
      expect(SyncService.shouldTriggerAutoSyncForKey('audio_queue_mode'), isFalse);
      expect(SyncService.shouldTriggerAutoSyncForKey('audio_repeat_mode'), isFalse);
      expect(SyncService.shouldTriggerAutoSyncForKey('audio_shuffle'), isFalse);
    });
  });
}
