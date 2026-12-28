import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/music_source.dart';

class SleepTimerState {
  const SleepTimerState({
    this.remaining,
    this.endOfTrack = false,
  });

  final Duration? remaining;
  final bool endOfTrack;

  bool get isActive => endOfTrack || remaining != null;

  String get label {
    if (endOfTrack) return 'Конец трека';
    if (remaining == null) return 'Выкл';
    final m = remaining!.inMinutes;
    final s = remaining!.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}

class SonaAudioEngine {
  SonaAudioEngine({
    required this.musicSource,
    required this.lifecycle,
    bool enableNativePlayer = true,
  }) : _enableNativePlayer = enableNativePlayer {
    lifecycle.isUiActive.addListener(_onUiActiveChanged);
    if (_enableNativePlayer) {
      _initPlayer();
    }
  }

  final MusicSource musicSource;
  final SonaLifecycleController lifecycle;
  final bool _enableNativePlayer;

  Player? _player;
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _progressTimer;
  Timer? _sleepTimer;
  Timer? _crossfadeTimer;

  // Exposed reactive state — fine-grained ValueNotifiers to prevent whole-screen rebuilds
  final ValueNotifier<SonaTrack?> currentTrack = ValueNotifier(null);
  final ValueNotifier<bool> isPlaying = ValueNotifier(false);
  final ValueNotifier<bool> isBuffering = ValueNotifier(false);
  final ValueNotifier<PlaybackProgress> progress = ValueNotifier(PlaybackProgress.zero);
  final ValueNotifier<double> volume = ValueNotifier(0.85);
  final ValueNotifier<bool> shuffle = ValueNotifier(false);
  final ValueNotifier<SonaRepeatMode> repeatMode = ValueNotifier(SonaRepeatMode.off);
  final ValueNotifier<List<SonaTrack>> queue = ValueNotifier(const []);
  final ValueNotifier<int> currentIndex = ValueNotifier(-1);
  final ValueNotifier<List<String>> audioDevices = ValueNotifier(const ['Auto (Default)']);
  final ValueNotifier<String> selectedDevice = ValueNotifier('Auto (Default)');
  final ValueNotifier<List<double>> eqGainsDb = ValueNotifier(List<double>.filled(10, 0.0));
  final ValueNotifier<double> preampDb = ValueNotifier(0.0);
  final ValueNotifier<bool> replayGainEnabled = ValueNotifier(true);
  final ValueNotifier<bool> gaplessEnabled = ValueNotifier(true);
  final ValueNotifier<double> crossfadeSeconds = ValueNotifier(0.0);
  final ValueNotifier<StreamingQuality> streamingQuality = ValueNotifier(StreamingQuality.flac);
  final ValueNotifier<SleepTimerState> sleepTimer = ValueNotifier(const SleepTimerState());

  Duration _lastKnownPosition = Duration.zero;
  Duration _lastKnownDuration = Duration.zero;

  VoidCallback? onTrackStarted;
  VoidCallback? onMetadataChanged;

  void _initPlayer() {
    try {
      final player = Player(
        configuration: const PlayerConfiguration(
          title: 'Sona',
          vo: 'null',
          bufferSize: 16 * 1024 * 1024, // 16 MiB strict cap
        ),
      );
      _player = player;

      // Apply strict audio-only libmpv properties to minimize RAM & eliminate video/GPU overhead
      final platform = player.platform;
      if (platform is NativePlayer) {
        unawaited(platform.setProperty('vid', 'no'));
        unawaited(platform.setProperty('video', 'no'));
        unawaited(platform.setProperty('demuxer-max-bytes', '16MiB'));
        unawaited(platform.setProperty('demuxer-max-back-bytes', '8MiB'));
        unawaited(platform.setProperty('gapless-audio', 'yes'));
        unawaited(platform.setProperty('replaygain', 'track'));
        unawaited(platform.setProperty('audio-display', 'no'));
      }

      unawaited(player.setVolume(volume.value * 100.0));

      _subs.add(player.stream.playing.listen((playing) {
        isPlaying.value = playing;
        _syncProgressTimer();
        onMetadataChanged?.call();
      }));

      _subs.add(player.stream.buffering.listen((buf) {
        isBuffering.value = buf;
      }));

      _subs.add(player.stream.position.listen((pos) {
        _lastKnownPosition = pos;
      }));

      _subs.add(player.stream.duration.listen((dur) {
        _lastKnownDuration = dur;
        if (lifecycle.isUiActive.value) {
          progress.value = PlaybackProgress(position: _lastKnownPosition, duration: dur);
        }
      }));

      _subs.add(player.stream.completed.listen((done) {
        if (done) {
          unawaited(_handleTrackCompleted());
        }
      }));

      _subs.add(player.stream.audioDevices.listen((devices) {
        final names = devices.map((d) => d.description.isNotEmpty ? d.description : d.name).toList();
        if (names.isNotEmpty) {
          audioDevices.value = names;
          if (!names.contains(selectedDevice.value)) {
            selectedDevice.value = names.first;
          }
        }
      }));

      _applyAudioFilters();
    } catch (e) {
      debugPrint('SonaAudioEngine init warning: $e');
    }
  }

  /// Polls position at 3 Hz ONLY while playing AND UI is visible/foregrounded.
  /// Zero timer wakeups when paused or minimized to system tray.
  void _syncProgressTimer() {
    final shouldRun = isPlaying.value && lifecycle.isUiActive.value;
    if (shouldRun) {
      _progressTimer ??= Timer.periodic(const Duration(milliseconds: 333), (_) {
        progress.value = PlaybackProgress(
          position: _lastKnownPosition,
          duration: _lastKnownDuration.inMilliseconds > 0
              ? _lastKnownDuration
              : Duration(milliseconds: currentTrack.value?.durationMs ?? 0),
        );
      });
    } else {
      _progressTimer?.cancel();
      _progressTimer = null;
    }
  }

  void _onUiActiveChanged() {
    if (lifecycle.isUiActive.value) {
      // Refresh immediately on return to foreground
      progress.value = PlaybackProgress(
        position: _lastKnownPosition,
        duration: _lastKnownDuration.inMilliseconds > 0
            ? _lastKnownDuration
            : Duration(milliseconds: currentTrack.value?.durationMs ?? 0),
      );
    }
    _syncProgressTimer();
  }

  Future<void> _handleTrackCompleted() async {
    if (sleepTimer.value.endOfTrack) {
      sleepTimer.value = const SleepTimerState();
      await pause();
      return;
    }
    if (repeatMode.value == SonaRepeatMode.one) {
      await seek(Duration.zero);
      await resume();
      return;
    }
    await next();
  }

  String get currentOutputBackend {
    if (selectedDevice.value != 'Auto (Default)') {
      return selectedDevice.value;
    }
    if (Platform.isLinux) return 'PipeWire';
    if (Platform.isWindows) return 'WASAPI';
    if (Platform.isAndroid) return 'AAudio / OpenSL';
    if (Platform.isIOS) return 'AVAudioSession';
    return 'System Output';
  }

  String get audioPathIndicator {
    final track = currentTrack.value;
    if (track == null) return 'IDLE → $currentOutputBackend';
    return '${track.audioPathSpec} → $currentOutputBackend';
  }

  Future<void> playTrack(
    SonaTrack track, {
    List<SonaTrack>? replaceQueue,
    int? queueIndex,
  }) async {
    if (replaceQueue != null) {
      queue.value = List<SonaTrack>.unmodifiable(replaceQueue);
      currentIndex.value = queueIndex ?? replaceQueue.indexWhere((t) => t.id == track.id);
    } else if (queue.value.isEmpty) {
      queue.value = [track];
      currentIndex.value = 0;
    } else {
      final existingIdx = queue.value.indexWhere((t) => t.id == track.id);
      if (existingIdx >= 0) {
        currentIndex.value = existingIdx;
      } else {
        final nextQueue = List<SonaTrack>.from(queue.value)..add(track);
        queue.value = List<SonaTrack>.unmodifiable(nextQueue);
        currentIndex.value = nextQueue.length - 1;
      }
    }

    currentTrack.value = track;
    _lastKnownPosition = Duration.zero;
    _lastKnownDuration = Duration(milliseconds: track.durationMs);
    progress.value = PlaybackProgress(
      position: Duration.zero,
      duration: _lastKnownDuration,
    );
    onMetadataChanged?.call();

    final localUri = track.playableLocalUri;
    String? targetUri;
    if (localUri != null && localUri.isNotEmpty && File(localUri).existsSync()) {
      targetUri = localUri;
    } else {
      isBuffering.value = true;
      targetUri = await musicSource.resolveStreamUrl(track, streamingQuality.value);
      isBuffering.value = false;
    }

    if (targetUri == null || targetUri.isEmpty) {
      isPlaying.value = false;
      onMetadataChanged?.call();
      return;
    }

    final player = _player;
    if (player != null) {
      if (crossfadeSeconds.value > 0.2 && isPlaying.value) {
        await _crossfadeOpen(player, targetUri);
      } else {
        await player.open(Media(targetUri), play: true);
      }
      isPlaying.value = true;
    } else {
      // Headless / test mode
      isPlaying.value = true;
    }

    _syncProgressTimer();
    onTrackStarted?.call();
    onMetadataChanged?.call();
  }

  Future<void> _crossfadeOpen(Player player, String uri) async {
    _crossfadeTimer?.cancel();
    final targetVol = volume.value * 100.0;
    final fadeMs = (crossfadeSeconds.value * 400).round().clamp(150, 2000);
    const steps = 6;
    final stepDur = Duration(milliseconds: fadeMs ~/ steps);
    for (var i = steps - 1; i >= 0; i--) {
      await player.setVolume(targetVol * (i / steps));
      await Future<void>.delayed(stepDur);
    }
    await player.open(Media(uri), play: true);
    for (var i = 1; i <= steps; i++) {
      await player.setVolume(targetVol * (i / steps));
      await Future<void>.delayed(stepDur);
    }
  }

  Future<void> togglePlayPause() async {
    if (isPlaying.value) {
      await pause();
    } else {
      await resume();
    }
  }

  Future<void> pause() async {
    await _player?.pause();
    isPlaying.value = false;
    _syncProgressTimer();
    onMetadataChanged?.call();
  }

  Future<void> resume() async {
    if (currentTrack.value == null && queue.value.isNotEmpty) {
      await playTrack(queue.value.first, queueIndex: 0);
      return;
    }
    await _player?.play();
    isPlaying.value = true;
    _syncProgressTimer();
    onMetadataChanged?.call();
  }

  Future<void> seek(Duration position) async {
    final clamped = position < Duration.zero ? Duration.zero : position;
    _lastKnownPosition = clamped;
    progress.value = PlaybackProgress(position: clamped, duration: _lastKnownDuration);
    await _player?.seek(clamped);
    onMetadataChanged?.call();
  }

  Future<void> next() async {
    final list = queue.value;
    if (list.isEmpty) return;
    int nextIdx;
    if (shuffle.value && list.length > 1) {
      nextIdx = (currentIndex.value + 1 + (DateTime.now().millisecond % (list.length - 1))) % list.length;
    } else {
      nextIdx = currentIndex.value + 1;
      if (nextIdx >= list.length) {
        if (repeatMode.value == SonaRepeatMode.all) {
          nextIdx = 0;
        } else {
          await pause();
          return;
        }
      }
    }
    await playTrack(list[nextIdx], queueIndex: nextIdx);
  }

  Future<void> previous() async {
    if (_lastKnownPosition.inSeconds > 4) {
      await seek(Duration.zero);
      return;
    }
    final list = queue.value;
    if (list.isEmpty) return;
    var prevIdx = currentIndex.value - 1;
    if (prevIdx < 0) prevIdx = list.length - 1;
    await playTrack(list[prevIdx], queueIndex: prevIdx);
  }

  Future<void> setVolume(double value) async {
    final clamped = value.clamp(0.0, 1.0);
    volume.value = clamped;
    await _player?.setVolume(clamped * 100.0);
    onMetadataChanged?.call();
  }

  void toggleShuffle() {
    shuffle.value = !shuffle.value;
    onMetadataChanged?.call();
  }

  void cycleRepeatMode() {
    repeatMode.value = switch (repeatMode.value) {
      SonaRepeatMode.off => SonaRepeatMode.all,
      SonaRepeatMode.all => SonaRepeatMode.one,
      SonaRepeatMode.one => SonaRepeatMode.off,
    };
    onMetadataChanged?.call();
  }

  void addToQueue(SonaTrack track) {
    final next = List<SonaTrack>.from(queue.value)..add(track);
    queue.value = List<SonaTrack>.unmodifiable(next);
  }

  void reorderQueue(int oldIndex, int newIndex) {
    final list = List<SonaTrack>.from(queue.value);
    if (oldIndex < 0 || oldIndex >= list.length) return;
    if (newIndex > oldIndex) newIndex -= 1;
    final item = list.removeAt(oldIndex);
    list.insert(newIndex.clamp(0, list.length), item);
    queue.value = List<SonaTrack>.unmodifiable(list);
    final curId = currentTrack.value?.id;
    if (curId != null) {
      currentIndex.value = list.indexWhere((t) => t.id == curId);
    }
  }

  void clearQueue() {
    queue.value = currentTrack.value != null ? [currentTrack.value!] : const [];
    currentIndex.value = currentTrack.value != null ? 0 : -1;
  }

  void setEqBand(int bandIndex, double gainDb) {
    if (bandIndex < 0 || bandIndex >= 10) return;
    final next = List<double>.from(eqGainsDb.value);
    next[bandIndex] = gainDb.clamp(-12.0, 12.0);
    eqGainsDb.value = List<double>.unmodifiable(next);
    _applyAudioFilters();
  }

  void applyEqPreset(EqPreset preset) {
    eqGainsDb.value = List<double>.unmodifiable(preset.gainsDb);
    _applyAudioFilters();
  }

  void setPreamp(double db) {
    preampDb.value = db.clamp(-12.0, 12.0);
    _applyAudioFilters();
  }

  void setReplayGain(bool enabled) {
    replayGainEnabled.value = enabled;
    final platform = _player?.platform;
    if (platform is NativePlayer) {
      unawaited(platform.setProperty('replaygain', enabled ? 'track' : 'no'));
    }
  }

  void setGapless(bool enabled) {
    gaplessEnabled.value = enabled;
    final platform = _player?.platform;
    if (platform is NativePlayer) {
      unawaited(platform.setProperty('gapless-audio', enabled ? 'yes' : 'no'));
    }
  }

  void setCrossfade(double seconds) {
    crossfadeSeconds.value = seconds.clamp(0.0, 12.0);
  }

  void setStreamingQuality(StreamingQuality q) {
    streamingQuality.value = q;
  }

  Future<void> setAudioDevice(String deviceDescription) async {
    selectedDevice.value = deviceDescription;
    final player = _player;
    if (player == null) return;
    final match = player.state.audioDevices.where(
      (d) => d.description == deviceDescription || d.name == deviceDescription,
    );
    if (match.isNotEmpty) {
      await player.setAudioDevice(match.first);
    }
  }

  void setSleepTimer(Duration? duration, {bool endOfTrack = false}) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (endOfTrack) {
      sleepTimer.value = const SleepTimerState(endOfTrack: true);
      return;
    }
    if (duration == null || duration <= Duration.zero) {
      sleepTimer.value = const SleepTimerState();
      return;
    }
    sleepTimer.value = SleepTimerState(remaining: duration);
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      final rem = sleepTimer.value.remaining;
      if (rem == null || rem <= const Duration(seconds: 1)) {
        t.cancel();
        _sleepTimer = null;
        sleepTimer.value = const SleepTimerState();
        unawaited(pause());
      } else {
        sleepTimer.value = SleepTimerState(remaining: rem - const Duration(seconds: 1));
      }
    });
  }

  void _applyAudioFilters() {
    final platform = _player?.platform;
    if (platform is! NativePlayer) return;

    final filters = <String>[];
    if (preampDb.value.abs() > 0.05) {
      filters.add('volume=${preampDb.value.toStringAsFixed(1)}dB');
    }
    final gains = eqGainsDb.value;
    for (var i = 0; i < gains.length; i++) {
      if (gains[i].abs() > 0.05) {
        final f = EqPreset.frequenciesHz[i];
        filters.add('equalizer=f=$f:t=q:w=1.41:g=${gains[i].toStringAsFixed(1)}');
      }
    }
    final afValue = filters.isEmpty ? '' : 'lavfi=[${filters.join(',')}]';
    unawaited(platform.setProperty('af', afValue));
  }

  Future<void> dispose() async {
    lifecycle.isUiActive.removeListener(_onUiActiveChanged);
    _progressTimer?.cancel();
    _sleepTimer?.cancel();
    _crossfadeTimer?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    await _player?.dispose();
    currentTrack.dispose();
    isPlaying.dispose();
    isBuffering.dispose();
    progress.dispose();
    volume.dispose();
    shuffle.dispose();
    repeatMode.dispose();
    queue.dispose();
    currentIndex.dispose();
    audioDevices.dispose();
    selectedDevice.dispose();
    eqGainsDb.dispose();
    preampDb.dispose();
    replayGainEnabled.dispose();
    gaplessEnabled.dispose();
    crossfadeSeconds.dispose();
    streamingQuality.dispose();
    sleepTimer.dispose();
  }
}
