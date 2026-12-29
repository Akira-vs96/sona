import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/platform/android_permissions.dart';

/// Mobile background playback integration for Android MediaSession / Foreground Service
/// and iOS AVAudioSession / MPNowPlayingInfoCenter.
/// Emits `mediaItem` only when track/metadata changes and `playbackState` only on
/// state transitions (play/pause/buffering/seek/skip), avoiding 3 Hz IPC spam.
class SonaAudioHandler extends BaseAudioHandler with SeekHandler {
  SonaAudioHandler(this.engine) {
    engine.currentTrack.addListener(_onTrackChanged);
    engine.isPlaying.addListener(_broadcastPlaybackState);
    engine.isBuffering.addListener(_broadcastPlaybackState);
    engine.seekRevision.addListener(_broadcastPlaybackState);
    _onTrackChanged();
    unawaited(_configureAudioSession());
  }

  final SonaAudioEngine engine;
  String? _lastMediaItemSignature;
  double? _volumeBeforeDuck;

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

  void _onTrackChanged() {
    final track = engine.currentTrack.value;
    if (track != null) {
      final sig = '${track.id}|${track.title}|${track.artist}|${track.album}|${track.durationMs}|${track.artworkUrl ?? ''}';
      if (sig != _lastMediaItemSignature) {
        _lastMediaItemSignature = sig;
        mediaItem.add(MediaItem(
          id: track.id,
          title: track.title,
          artist: track.artist,
          album: track.album,
          duration: Duration(milliseconds: track.durationMs),
          artUri: track.artworkUrl != null ? Uri.tryParse(track.artworkUrl!) : null,
        ));
      }
    }
    _broadcastPlaybackState();
  }

  void _broadcastPlaybackState() {
    final playing = engine.isPlaying.value;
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
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: engine.isBuffering.value
          ? AudioProcessingState.buffering
          : AudioProcessingState.ready,
      playing: playing,
      updatePosition: engine.progress.value.position,
      speed: playing ? 1.0 : 0.0,
    ));
  }

  @override
  Future<void> play() => engine.resume();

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
      if (Platform.isAndroid) {
        unawaited(AndroidPermissions.requestNotificationPermission());
      }
      return await AudioService.init(
        builder: () => SonaAudioHandler(engine),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'dev.sona.audio',
          androidNotificationChannelName: 'Sona Playback',
          androidNotificationOngoing: true,
          androidStopForegroundOnPause: true,
        ),
      );
    } catch (e) {
      debugPrint('AudioService init warning: $e');
      return null;
    }
  }
}
