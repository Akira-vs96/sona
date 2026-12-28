import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:smtc_windows/smtc_windows.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';

/// Windows System Media Transport Controls (SMTC) integration.
/// Provides native Windows overlay metadata, cover art, timeline, and media keys.
class WindowsSmtcService {
  WindowsSmtcService({required this.engine});

  final SonaAudioEngine engine;

  SMTCWindows? _smtc;
  StreamSubscription<PressedButton>? _buttonSub;
  bool _initialized = false;

  Future<void> start() async {
    if (!Platform.isWindows || _initialized) return;
    _initialized = true;
    try {
      await SMTCWindows.initialize();
      final smtc = SMTCWindows(
        config: const SMTCConfig(
          fastForwardEnabled: false,
          nextEnabled: true,
          pauseEnabled: true,
          playEnabled: true,
          rewindEnabled: false,
          prevEnabled: true,
          stopEnabled: true,
        ),
        enabled: true,
      );
      _smtc = smtc;

      _buttonSub = smtc.buttonPressStream.listen((button) {
        switch (button) {
          case PressedButton.play:
            unawaited(engine.resume());
            break;
          case PressedButton.pause:
            unawaited(engine.pause());
            break;
          case PressedButton.next:
            unawaited(engine.next());
            break;
          case PressedButton.previous:
            unawaited(engine.previous());
            break;
          case PressedButton.stop:
            unawaited(engine.pause());
            break;
          default:
            break;
        }
      });

      engine.addMetadataListener(_pushState);
      _pushState();
    } catch (e) {
      debugPrint('WindowsSMTC init warning: $e');
    }
  }

  void _pushState() {
    final smtc = _smtc;
    if (smtc == null) return;
    try {
      final track = engine.currentTrack.value;
      if (track != null) {
        smtc.updateMetadata(MusicMetadata(
          title: track.title,
          artist: track.artist,
          album: track.album,
          albumArtist: track.artist,
          thumbnail: track.artworkUrl,
        ));
        final durMs = track.durationMs > 0
            ? track.durationMs
            : engine.progress.value.duration.inMilliseconds;
        smtc.updateTimeline(PlaybackTimeline(
          startTimeMs: 0,
          endTimeMs: durMs,
          positionMs: engine.progress.value.position.inMilliseconds.clamp(0, durMs > 0 ? durMs : 0),
          minSeekTimeMs: 0,
          maxSeekTimeMs: durMs,
        ));
      } else {
        smtc.clearMetadata();
      }
      smtc.setPlaybackStatus(
        engine.isPlaying.value ? PlaybackStatus.playing : PlaybackStatus.paused,
      );
    } catch (e) {
      debugPrint('WindowsSMTC update warning: $e');
    }
  }

  Future<void> dispose() async {
    engine.removeMetadataListener(_pushState);
    await _buttonSub?.cancel();
    _buttonSub = null;
    try {
      await _smtc?.dispose();
    } catch (_) {}
    _smtc = null;
  }
}
