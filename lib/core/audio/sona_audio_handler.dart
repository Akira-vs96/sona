import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';

/// Mobile background playback integration for Android MediaSession / Foreground Service
/// and iOS AVAudioSession / MPNowPlayingInfoCenter.
class SonaAudioHandler extends BaseAudioHandler with SeekHandler {
  SonaAudioHandler(this.engine) {
    engine.currentTrack.addListener(_broadcastState);
    engine.isPlaying.addListener(_broadcastState);
    engine.progress.addListener(_broadcastState);
    unawaited(_configureAudioSession());
  }

  final SonaAudioEngine engine;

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
            unawaited(engine.setVolume((engine.volume.value * 0.35).clamp(0.0, 1.0)));
          } else {
            unawaited(engine.pause());
          }
        } else if (event.type == AudioInterruptionType.duck) {
          unawaited(engine.setVolume(0.85));
        }
      });
    } catch (e) {
      debugPrint('AudioSession configure warning: $e');
    }
  }

  void _broadcastState() {
    final track = engine.currentTrack.value;
    if (track != null) {
      mediaItem.add(MediaItem(
        id: track.id,
        title: track.title,
        artist: track.artist,
        album: track.album,
        duration: Duration(milliseconds: track.durationMs),
        artUri: track.artworkUrl != null ? Uri.tryParse(track.artworkUrl!) : null,
      ));
    }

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
