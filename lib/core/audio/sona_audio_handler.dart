import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/platform/android_permissions.dart';
import 'package:sona/core/sources/artwork_cache.dart';

/// Mobile background playback integration for Android MediaSession / Foreground Service
/// and iOS AVAudioSession / MPNowPlayingInfoCenter.
/// Emits `mediaItem` only when track/metadata/duration/artwork changes and `playbackState`
/// only on state transitions (play/pause/buffering/seek/skip), avoiding 3 Hz IPC spam.
class SonaAudioHandler extends BaseAudioHandler with SeekHandler {
  SonaAudioHandler(this.engine) {
    engine.currentTrack.addListener(_onTrackChanged);
    engine.currentDuration.addListener(_onTrackChanged);
    engine.isPlaying.addListener(_broadcastPlaybackState);
    engine.isBuffering.addListener(_broadcastPlaybackState);
    engine.seekRevision.addListener(_broadcastPlaybackState);
    engine.queueState.addListener(_broadcastPlaybackState);
    _onTrackChanged();
    unawaited(_configureAudioSession());
  }

  final SonaAudioEngine engine;
  String? _lastMediaItemSignature;
  double? _volumeBeforeDuck;
  bool _notificationPermissionRequested = false;
  String? _cachingArtworkUrl;

  void _ensureNotificationPermissionRequested() {
    if (_notificationPermissionRequested || !Platform.isAndroid) return;
    _notificationPermissionRequested = true;
    unawaited(AndroidPermissions.requestNotificationPermission());
  }

  Future<void> _configureAudioSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      session.becomingNoisyEventStream.listen((_) {
        unawaited(engine.pause());
      });
      session.interruptionEventStream.listen((event) {
        if (event.begin) {
          if (event.type == AudioInterruptionType.duck) {
            _volumeBeforeDuck ??= engine.volume.value;
            unawaited(engine.setVolume(
              (_volumeBeforeDuck! * 0.35).clamp(0.0, 1.0),
              persist: false,
            ));
          } else {
            unawaited(engine.pause());
          }
        } else if (event.type == AudioInterruptionType.duck) {
          final restore = _volumeBeforeDuck;
          _volumeBeforeDuck = null;
          if (restore != null) {
            unawaited(engine.setVolume(restore, persist: false));
          }
        }
      });
    } catch (e) {
      debugPrint('AudioSession configure warning: $e');
    }
  }

  Uri? _resolveNotificationArtUri(SonaTrack track) {
    final art = track.effectiveArtworkUrl;
    if (art == null || art.isEmpty) return null;
    if (SonaTrack.isLocalDiskPath(art)) {
      final path = art.startsWith('file://') ? art.replaceFirst('file://', '') : art;
      if (File(path).existsSync()) {
        return Uri.file(path);
      }
      return null;
    }
    if (SonaTrack.isRemoteArtworkUrl(art)) {
      final cached = ArtworkCache.lookupSync(art);
      if (cached != null) {
        return Uri.file(cached.path);
      }
      if (art.contains('/api/v1/cloud/artwork/')) {
        if (_cachingArtworkUrl != art) {
          _cachingArtworkUrl = art;
          unawaited(ArtworkCache.cacheArtwork(art).then((path) {
            if (_cachingArtworkUrl == art) _cachingArtworkUrl = null;
            if (path != null && engine.currentTrack.value?.id == track.id) {
              _lastMediaItemSignature = null;
              _onTrackChanged();
            }
          }));
        }
        return null;
      }
      return Uri.tryParse(art);
    }
    return null;
  }

  void _onTrackChanged() {
    final track = engine.currentTrack.value;
    if (track != null) {
      final engineDur = engine.currentDuration.value;
      final effectiveDuration = engineDur > Duration.zero
          ? engineDur
          : Duration(milliseconds: track.durationMs > 0 ? track.durationMs : 0);
      final artUri = _resolveNotificationArtUri(track);
      final sig =
          '${track.id}|${track.title}|${track.artist}|${track.album}|${effectiveDuration.inMilliseconds}|${artUri?.toString() ?? ''}';
      if (sig != _lastMediaItemSignature) {
        _lastMediaItemSignature = sig;
        mediaItem.add(MediaItem(
          id: track.id,
          title: track.title,
          artist: track.artist,
          album: track.album,
          duration: effectiveDuration,
          artUri: artUri,
        ));
      }
    }
    _broadcastPlaybackState();
  }

  void _broadcastPlaybackState() {
    final playing = engine.isPlaying.value;
    if (playing) {
      _ensureNotificationPermissionRequested();
    }
    final hasTrack = engine.currentTrack.value != null;
    final processingState = engine.isBuffering.value
        ? AudioProcessingState.buffering
        : (hasTrack ? AudioProcessingState.ready : AudioProcessingState.idle);
    final qState = engine.queueState.value;
    final repMode = switch (qState.repeatMode) {
      SonaRepeatMode.off => AudioServiceRepeatMode.none,
      SonaRepeatMode.all => AudioServiceRepeatMode.all,
      SonaRepeatMode.one => AudioServiceRepeatMode.one,
    };
    final shufMode =
        qState.shuffle ? AudioServiceShuffleMode.all : AudioServiceShuffleMode.none;
    playbackState.add(PlaybackState(
      controls: [
        MediaControl.skipToPrevious,
        playing ? MediaControl.pause : MediaControl.play,
        MediaControl.skipToNext,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
        MediaAction.setRepeatMode,
        MediaAction.setShuffleMode,
        MediaAction.skipToQueueItem,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: processingState,
      playing: playing,
      updatePosition: engine.currentPosition,
      speed: playing ? 1.0 : 0.0,
      repeatMode: repMode,
      shuffleMode: shufMode,
      queueIndex: qState.currentIndex >= 0 ? qState.currentIndex : null,
    ));
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    final mapped = switch (repeatMode) {
      AudioServiceRepeatMode.none => SonaRepeatMode.off,
      AudioServiceRepeatMode.one => SonaRepeatMode.one,
      AudioServiceRepeatMode.all || AudioServiceRepeatMode.group => SonaRepeatMode.all,
    };
    engine.setRepeatMode(mapped);
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    engine.setShuffle(shuffleMode != AudioServiceShuffleMode.none);
  }

  @override
  Future<void> skipToQueueItem(int index) => engine.jumpToIndex(index);

  @override
  Future<void> play() {
    _ensureNotificationPermissionRequested();
    return engine.resume();
  }

  @override
  Future<void> pause() => engine.pause();

  @override
  Future<void> skipToNext() => engine.next();

  @override
  Future<void> skipToPrevious() => engine.previous();

  @override
  Future<void> seek(Duration position) => engine.seek(position);

  static Future<SonaAudioHandler?> initIfMobile(SonaAudioEngine engine) async {
    if (!Platform.isAndroid && !Platform.isIOS) return null;
    try {
      return await AudioService.init(
        builder: () => SonaAudioHandler(engine),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'dev.sona.audio',
          androidNotificationChannelName: 'Sona Playback',
          androidNotificationOngoing: false,
          androidStopForegroundOnPause: false,
        ),
      );
    } catch (e) {
      debugPrint('AudioService init warning: $e');
      return null;
    }
  }
}
