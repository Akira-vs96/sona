import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:sona/core/audio/lifecycle_controller.dart';
import 'package:sona/core/audio/mpv_ipc_backend.dart';
import 'package:sona/core/audio/sona_stream_proxy.dart';
import 'package:sona/core/audio/stream_diagnostics_log.dart';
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
    Random? random,
    SonaStreamProxy? streamProxy,
  })  : _enableNativePlayer = enableNativePlayer,
        _rng = random ?? Random(),
        _streamProxy = streamProxy ?? SonaStreamProxy() {
    lifecycle.isUiActive.addListener(_onUiActiveChanged);
    if (_enableNativePlayer) {
      _initPlayer();
    }
  }

  final MusicSource musicSource;
  final SonaLifecycleController lifecycle;
  final bool _enableNativePlayer;
  final Random _rng;
  final SonaStreamProxy _streamProxy;

  Player? _player;
  MpvIpcBackend? _mpvIpc;
  Future<void>? _mpvIpcInitFuture;
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _progressTimer;
  Timer? _sleepTimer;
  Timer? _crossfadeTimer;
  Timer? _persistDebounceTimer;
  final Map<String, String> _pendingPersist = {};
  DateTime _lastPositionPersistAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _isRestoring = false;
  bool _hasOpenedCurrentInPlayer = false;
  String? _desiredDevice;
  double _volumeBeforeMute = 0.85;
  int _playRequestSeq = 0;
  String? _currentStreamRouteName;
  final Set<String> _failedStreamRoutes = {};
  bool _isRetryingStream = false;
  static const int _maxFallbackRetries = 9;
  static const String kGenericPlaybackErrorMessage =
      'Не удалось загрузить этот трек. Попробуйте позже или выберите другую версию';

  /// Converts internal/raw playback error strings into a clean user-facing
  /// message without leaking URLs, HTTP codes, or internal markers.
  @visibleForTesting
  static String sanitizePlaybackError(String rawMsg) {
    final lower = rawMsg.toLowerCase();
    if (lower.contains('локальный трек с другого устройства') ||
        lower.contains('аудиодвижок недоступен')) {
      return rawMsg;
    }
    return kGenericPlaybackErrorMessage;
  }

  /// Splits `User-Agent` and `Referer` out into explicit libmpv properties so
  /// they match the InnerTube request without duplicate/conflicting headers.
  Future<Map<String, String>> _applyStreamHeaders(
    NativePlayer? platform,
    Map<String, String> headers,
  ) async {
    String? userAgent;
    String? referer;
    final remaining = <String, String>{};
    for (final entry in headers.entries) {
      final lowerKey = entry.key.toLowerCase();
      if (lowerKey == 'user-agent') {
        userAgent = entry.value;
      } else if (lowerKey == 'referer' || lowerKey == 'referrer') {
        referer = entry.value;
      } else {
        remaining[entry.key] = entry.value;
      }
    }
    if (platform != null) {
      await platform.setProperty(
        'user-agent',
        (userAgent != null && userAgent.isNotEmpty) ? userAgent : 'Sona/0.6',
      );
      await platform.setProperty('referrer', referer ?? '');
    }
    return remaining;
  }
  List<SonaTrack> _originalQueue = const [];
  final List<VoidCallback> _metadataListeners = [];

  // Exposed reactive state — fine-grained ValueNotifiers to prevent whole-screen rebuilds
  final ValueNotifier<SonaTrack?> currentTrack = ValueNotifier(null);
  final ValueNotifier<bool> isPlaying = ValueNotifier(false);
  final ValueNotifier<bool> isBuffering = ValueNotifier(false);
  final ValueNotifier<PlaybackProgress> progress = ValueNotifier(PlaybackProgress.zero);
  final ValueNotifier<Duration> currentDuration = ValueNotifier(Duration.zero);
  final ValueNotifier<double> volume = ValueNotifier(0.85);
  final ValueNotifier<bool> shuffle = ValueNotifier(false);
  final ValueNotifier<SonaRepeatMode> repeatMode = ValueNotifier(SonaRepeatMode.off);
  final ValueNotifier<List<SonaTrack>> queue = ValueNotifier(const []);
  final ValueNotifier<int> currentIndex = ValueNotifier(-1);
  final ValueNotifier<int> seekRevision = ValueNotifier(0);
  final ValueNotifier<List<String>> audioDevices = ValueNotifier(const ['Auto (Default)']);
  final ValueNotifier<String> selectedDevice = ValueNotifier('Auto (Default)');
  final ValueNotifier<List<double>> eqGainsDb = ValueNotifier(List<double>.filled(10, 0.0));
  final ValueNotifier<double> preampDb = ValueNotifier(0.0);
  final ValueNotifier<String> activeEqPreset = ValueNotifier('Flat');
  final ValueNotifier<bool> replayGainEnabled = ValueNotifier(true);
  final ValueNotifier<bool> gaplessEnabled = ValueNotifier(true);
  final ValueNotifier<double> crossfadeSeconds = ValueNotifier(0.0);
  final ValueNotifier<StreamingQuality> streamingQuality = ValueNotifier(StreamingQuality.flac);
  final ValueNotifier<SleepTimerState> sleepTimer = ValueNotifier(const SleepTimerState());

  Duration _lastKnownPosition = Duration.zero;
  Duration _lastKnownDuration = Duration.zero;

  Duration get currentPosition => _lastKnownPosition;

  VoidCallback? onTrackStarted;
  VoidCallback? onPlaybackPaused;
  VoidCallback? onMetadataChanged;
  void Function(String message)? onPlaybackError;
  void Function(SonaTrack track)? onRemoteLocalTrackUnavailable;
  Future<SonaTrack?> Function(SonaTrack track)? onAutoMatchLocalTrack;
  void Function(SonaTrack track)? onTrackMetadataResolved;
  Future<ResolvedStream?> Function(SonaTrack track)? onResolveCloudStream;
  Future<void> Function(Map<String, String> batch)? onPersistSettings;
  void Function(Map<String, String> persisted)? onSettingsPersisted;
  DateTime? lastPlaybackInteractionAt;

  void addMetadataListener(VoidCallback listener) {
    if (!_metadataListeners.contains(listener)) {
      _metadataListeners.add(listener);
    }
  }

  void removeMetadataListener(VoidCallback listener) {
    _metadataListeners.remove(listener);
  }

  void _notifyMetadataChanged() {
    onMetadataChanged?.call();
    for (final l in List<VoidCallback>.from(_metadataListeners)) {
      l();
    }
  }

  void _schedulePersist(Map<String, String> entries, {bool immediate = false}) {
    if (_isRestoring || onPersistSettings == null) return;
    _pendingPersist.addAll(entries);
    if (immediate) {
      unawaited(flushPersistence());
      return;
    }
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(flushPersistence());
    });
  }

  Future<void> flushPersistence() async {
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    if (_pendingPersist.isEmpty || onPersistSettings == null) return;
    final batch = Map<String, String>.from(_pendingPersist);
    _pendingPersist.clear();
    try {
      await onPersistSettings!(batch);
      onSettingsPersisted?.call(batch);
    } catch (e) {
      debugPrint('SonaAudioEngine persist warning: $e');
    }
  }

  void _persistQueueState() {
    _schedulePersist({
      'audio_queue_ids': jsonEncode(queue.value.map((t) => t.id).toList(growable: false)),
      'audio_queue_index': currentIndex.value.toString(),
      'audio_position_ms': _lastKnownPosition.inMilliseconds.toString(),
    });
  }

  /// Applies synced audio preferences (EQ, Crossfade, Gapless, ReplayGain, quality, repeat, shuffle)
  /// immediately at runtime without interrupting or replacing the active queue.
  void applySyncedAudioPreferences(Map<String, String> settings) {
    _isRestoring = true;
    try {
      final eqJson = settings['audio_eq_gains'];
      if (eqJson != null && eqJson.isNotEmpty) {
        try {
          final decoded = jsonDecode(eqJson);
          if (decoded is List && decoded.length == 10) {
            eqGainsDb.value = List<double>.unmodifiable(
              decoded.map((e) => (e as num).toDouble().clamp(-12.0, 12.0)),
            );
          }
        } catch (_) {}
      }

      final preamp = double.tryParse(settings['audio_eq_preamp'] ?? '');
      if (preamp != null) {
        preampDb.value = preamp.clamp(-12.0, 12.0);
      }

      final preset = settings['audio_eq_preset'];
      if (preset != null && preset.isNotEmpty) {
        activeEqPreset.value = preset;
      }

      final rg = settings['audio_replay_gain'];
      if (rg != null) {
        final enabled = rg == '1';
        replayGainEnabled.value = enabled;
        final platform = _player?.platform;
        if (platform is NativePlayer) {
          unawaited(platform.setProperty('replaygain', enabled ? 'track' : 'no'));
        } else if (_mpvIpc != null) {
          unawaited(_mpvIpc!.setProperty('replaygain', enabled ? 'track' : 'no'));
        }
      }

      final gl = settings['audio_gapless'];
      if (gl != null) {
        final enabled = gl == '1';
        gaplessEnabled.value = enabled;
        final platform = _player?.platform;
        if (platform is NativePlayer) {
          unawaited(platform.setProperty('gapless-audio', enabled ? 'yes' : 'no'));
        } else if (_mpvIpc != null) {
          unawaited(_mpvIpc!.setProperty('gapless-audio', enabled ? 'yes' : 'no'));
        }
      }

      final cf = double.tryParse(settings['audio_crossfade'] ?? '');
      if (cf != null) {
        crossfadeSeconds.value = cf.clamp(0.0, 4.0);
      }

      final qName = settings['audio_streaming_quality'];
      if (qName != null) {
        streamingQuality.value = StreamingQuality.values.firstWhere(
          (q) => q.name == qName,
          orElse: () => StreamingQuality.flac,
        );
      }

      final repName = settings['audio_repeat_mode'];
      if (repName != null) {
        repeatMode.value = SonaRepeatMode.values.firstWhere(
          (r) => r.name == repName,
          orElse: () => SonaRepeatMode.off,
        );
      }

      final sh = settings['audio_shuffle'];
      if (sh != null) {
        shuffle.value = sh == '1';
      }

      _applyAudioFilters();
    } finally {
      _isRestoring = false;
    }
    _notifyMetadataChanged();
  }

  /// Restores audio engine preferences, EQ, queue, index, and position from `kv_settings`
  /// without auto-playing on launch.
  void restoreFromSettings(Map<String, String> settings, List<SonaTrack> allTracks) {
    _isRestoring = true;
    try {
      final vol = double.tryParse(settings['audio_volume'] ?? '');
      if (vol != null) {
        final clamped = vol.clamp(0.0, 1.0);
        volume.value = clamped;
        unawaited(_player?.setVolume(clamped * 100.0));
        unawaited(_mpvIpc?.setVolume(clamped * 100.0));
      }

      final dev = settings['audio_device'];
      if (dev != null && dev.isNotEmpty) {
        _desiredDevice = dev;
        selectedDevice.value = dev;
        final player = _player;
        if (player != null) {
          final match = player.state.audioDevices.where(
            (d) => d.description == dev || d.name == dev,
          );
          if (match.isNotEmpty) {
            unawaited(player.setAudioDevice(match.first));
          }
        }
      }

      final eqJson = settings['audio_eq_gains'];
      if (eqJson != null && eqJson.isNotEmpty) {
        try {
          final decoded = jsonDecode(eqJson);
          if (decoded is List && decoded.length == 10) {
            eqGainsDb.value = List<double>.unmodifiable(
              decoded.map((e) => (e as num).toDouble().clamp(-12.0, 12.0)),
            );
          }
        } catch (_) {}
      }

      final preamp = double.tryParse(settings['audio_eq_preamp'] ?? '');
      if (preamp != null) {
        preampDb.value = preamp.clamp(-12.0, 12.0);
      }

      final preset = settings['audio_eq_preset'];
      if (preset != null && preset.isNotEmpty) {
        activeEqPreset.value = preset;
      }

      final rg = settings['audio_replay_gain'];
      if (rg != null) {
        final enabled = rg == '1';
        replayGainEnabled.value = enabled;
        final platform = _player?.platform;
        if (platform is NativePlayer) {
          unawaited(platform.setProperty('replaygain', enabled ? 'track' : 'no'));
        } else if (_mpvIpc != null) {
          unawaited(_mpvIpc!.setProperty('replaygain', enabled ? 'track' : 'no'));
        }
      }

      final gl = settings['audio_gapless'];
      if (gl != null) {
        final enabled = gl == '1';
        gaplessEnabled.value = enabled;
        final platform = _player?.platform;
        if (platform is NativePlayer) {
          unawaited(platform.setProperty('gapless-audio', enabled ? 'yes' : 'no'));
        } else if (_mpvIpc != null) {
          unawaited(_mpvIpc!.setProperty('gapless-audio', enabled ? 'yes' : 'no'));
        }
      }

      final cf = double.tryParse(settings['audio_crossfade'] ?? '');
      if (cf != null) {
        crossfadeSeconds.value = cf.clamp(0.0, 4.0);
      }

      final qName = settings['audio_streaming_quality'];
      if (qName != null) {
        streamingQuality.value = StreamingQuality.values.firstWhere(
          (q) => q.name == qName,
          orElse: () => StreamingQuality.flac,
        );
      }

      final repName = settings['audio_repeat_mode'];
      if (repName != null) {
        repeatMode.value = SonaRepeatMode.values.firstWhere(
          (r) => r.name == repName,
          orElse: () => SonaRepeatMode.off,
        );
      }

      final sh = settings['audio_shuffle'];
      if (sh != null) {
        shuffle.value = sh == '1';
      }

      // Restore queue, index, and position (no autoplay)
      final queueJson = settings['audio_queue_ids'];
      if (queueJson != null && queueJson.isNotEmpty) {
        try {
          final decoded = jsonDecode(queueJson);
          if (decoded is List && decoded.isNotEmpty) {
            final byId = {for (final t in allTracks) t.id: t};
            final restored = <SonaTrack>[];
            for (final rawId in decoded) {
              final track = byId[rawId.toString()];
              if (track != null) restored.add(track);
            }
            if (restored.isNotEmpty) {
              final savedIdx = int.tryParse(settings['audio_queue_index'] ?? '') ?? 0;
              final idx = savedIdx.clamp(0, restored.length - 1);
              final posMs = int.tryParse(settings['audio_position_ms'] ?? '') ?? 0;
              final track = restored[idx];
              _originalQueue = List<SonaTrack>.unmodifiable(restored);
              queue.value = List<SonaTrack>.unmodifiable(restored);
              currentIndex.value = idx;
              currentTrack.value = track;
              _lastKnownDuration = Duration(milliseconds: track.durationMs);
              currentDuration.value = _lastKnownDuration;
              _lastKnownPosition = Duration(
                milliseconds: posMs.clamp(0, track.durationMs > 0 ? track.durationMs : posMs),
              );
              progress.value = PlaybackProgress(
                position: _lastKnownPosition,
                duration: _lastKnownDuration,
              );
              _hasOpenedCurrentInPlayer = false;
            }
          }
        } catch (_) {}
      }

      _applyAudioFilters();
    } finally {
      _isRestoring = false;
    }
    _notifyMetadataChanged();
  }

  List<SonaTrack> _fisherYatesShuffle(List<SonaTrack> source, {SonaTrack? pinFirst}) {
    if (source.length <= 1) return List<SonaTrack>.from(source);
    final list = List<SonaTrack>.from(source);
    SonaTrack? pinned;
    if (pinFirst != null) {
      final idx = list.indexWhere((t) => t.id == pinFirst.id);
      if (idx >= 0) {
        pinned = list.removeAt(idx);
      }
    }
    for (var i = list.length - 1; i > 0; i--) {
      final j = _rng.nextInt(i + 1);
      final tmp = list[i];
      list[i] = list[j];
      list[j] = tmp;
    }
    if (pinned != null) {
      list.insert(0, pinned);
    }
    return list;
  }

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
        unawaited(platform.setProperty('network-timeout', '8'));
        unawaited(platform.setProperty('hls-bitrate', 'max'));
        if (Platform.isAndroid) {
          unawaited(platform.setProperty('tls-verify', 'no'));
        }
        unawaited(platform.setProperty(
          'demuxer-lavf-o',
          'http_persistent=0,reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=3',
        ));
        unawaited(platform.setProperty(
          'stream-lavf-o',
          'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=3',
        ));
      }

      unawaited(player.setVolume(volume.value * 100.0));

      _subs.add(player.stream.playing.listen((playing) {
        isPlaying.value = playing;
        _syncProgressTimer();
        _notifyMetadataChanged();
      }));

      _subs.add(player.stream.buffering.listen((buf) {
        isBuffering.value = buf;
      }));

      _subs.add(player.stream.position.listen((pos) {
        _lastKnownPosition = pos;
        if (isPlaying.value) {
          final now = DateTime.now();
          if (now.difference(_lastPositionPersistAt).inSeconds >= 5) {
            _lastPositionPersistAt = now;
            _schedulePersist({'audio_position_ms': pos.inMilliseconds.toString()});
          }
        }
      }));

      _subs.add(player.stream.duration.listen((dur) {
        unawaited(handleReportedDuration(dur));
      }));

      _subs.add(player.stream.completed.listen((done) {
        if (done) {
          unawaited(_handleTrackCompleted());
        }
      }));

      _subs.add(player.stream.error.listen((err) {
        final msg = err.trim();
        if (msg.isEmpty) return;
        debugPrint('SonaAudioEngine playback error: $msg');
        StreamDiagnosticsLog.instance.record(
          event: 'mpv_error',
          track: currentTrack.value?.title,
          route: _currentStreamRouteName,
          detail: msg,
        );
        unawaited(_handlePlaybackFailure(msg));
      }));

      _subs.add(player.stream.audioDevices.listen((devices) {
        final names = devices.map((d) => d.description.isNotEmpty ? d.description : d.name).toList();
        if (names.isNotEmpty) {
          audioDevices.value = names;
          if (_desiredDevice != null && names.contains(_desiredDevice)) {
            selectedDevice.value = _desiredDevice!;
            final match = devices.where(
              (d) => d.description == _desiredDevice || d.name == _desiredDevice,
            );
            if (match.isNotEmpty) {
              unawaited(player.setAudioDevice(match.first));
            }
          } else if (!names.contains(selectedDevice.value)) {
            selectedDevice.value = names.first;
          }
        }
      }));

      _applyAudioFilters();
    } catch (e) {
      debugPrint('SonaAudioEngine init warning: $e');
      if (Platform.isLinux || Platform.isMacOS) {
        _mpvIpcInitFuture = _initMpvIpcFallback();
      }
    }
  }

  Future<void> _initMpvIpcFallback() async {
    final backend = await MpvIpcBackend.start(
      initialVolumePercent: volume.value * 100.0,
      onPlayingChanged: (playing) {
        isPlaying.value = playing;
        _syncProgressTimer();
        _notifyMetadataChanged();
      },
      onBufferingChanged: (buf) {
        isBuffering.value = buf;
      },
      onPositionChanged: (pos) {
        _lastKnownPosition = pos;
        if (isPlaying.value) {
          final now = DateTime.now();
          if (now.difference(_lastPositionPersistAt).inSeconds >= 5) {
            _lastPositionPersistAt = now;
            _schedulePersist({'audio_position_ms': pos.inMilliseconds.toString()});
          }
        }
      },
      onDurationChanged: (dur) {
        unawaited(handleReportedDuration(dur));
      },
      onCompleted: () {
        unawaited(_handleTrackCompleted());
      },
      onError: (msg) {
        unawaited(_handlePlaybackFailure(msg));
      },
    );
    if (backend != null) {
      _mpvIpc = backend;
      await backend.setProperty('replaygain', replayGainEnabled.value ? 'track' : 'no');
      await backend.setProperty('gapless-audio', gaplessEnabled.value ? 'yes' : 'no');
      await backend.setProperty('network-timeout', '8');
      await backend.setProperty('hls-bitrate', 'max');
      await backend.setProperty(
        'demuxer-lavf-o',
        'http_persistent=0,reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=3',
      );
      await backend.setProperty(
        'stream-lavf-o',
        'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=3',
      );
      _applyAudioFilters();
      debugPrint('SonaAudioEngine using mpv IPC fallback');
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

  @visibleForTesting
  static bool isSuspiciouslyShortDuration({
    required Duration expected,
    required Duration actual,
  }) {
    if (expected <= const Duration(seconds: 30) || actual <= Duration.zero) {
      return false;
    }
    return actual < const Duration(seconds: 15) ||
        actual.inMilliseconds < (expected.inMilliseconds * 0.25);
  }

  @visibleForTesting
  Future<void> handleReportedDuration(Duration dur) async {
    final cur = currentTrack.value;
    final isLocalFile = cur?.playableLocalUri != null &&
        cur!.playableLocalUri!.isNotEmpty &&
        File(cur.playableLocalUri!).existsSync();

    if (cur != null &&
        !isLocalFile &&
        isSuspiciouslyShortDuration(
          expected: Duration(milliseconds: cur.durationMs),
          actual: dur,
        )) {
      debugPrint(
        'SonaAudioEngine: ignoring truncated duration ${dur.inSeconds}s '
        '(expected ${cur.durationMs ~/ 1000}s) for "${cur.title}" '
        'on route ${_currentStreamRouteName ?? "unknown"}',
      );
      StreamDiagnosticsLog.instance.record(
        event: 'truncated_duration',
        track: cur.title,
        route: _currentStreamRouteName ?? 'unknown',
        detail: 'actual=${dur.inSeconds}s expected=${cur.durationMs ~/ 1000}s',
      );
      unawaited(_handlePlaybackFailure('truncated_duration_${dur.inSeconds}s'));
      return;
    }

    _lastKnownDuration = dur;
    currentDuration.value = dur;
    if (dur > Duration.zero && cur != null && cur.durationMs <= 0) {
      currentTrack.value = cur.copyWith(durationMs: dur.inMilliseconds);
    }
    if (lifecycle.isUiActive.value) {
      progress.value = PlaybackProgress(position: _lastKnownPosition, duration: dur);
    }
  }

  Future<void> _handleTrackCompleted() async {
    final cur = currentTrack.value;
    final isLocalFile = cur?.playableLocalUri != null &&
        cur!.playableLocalUri!.isNotEmpty &&
        File(cur.playableLocalUri!).existsSync();
    if (cur != null &&
        !isLocalFile &&
        _failedStreamRoutes.length < _maxFallbackRetries &&
        !_isRetryingStream &&
        isSuspiciouslyShortDuration(
          expected: Duration(milliseconds: cur.durationMs),
          actual: _lastKnownPosition,
        )) {
      await _handlePlaybackFailure('premature_eof_${_lastKnownPosition.inSeconds}s');
      return;
    }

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

  Future<void> _handlePlaybackFailure(String rawMsg) async {
    final track = currentTrack.value;
    final isLocalFile = track?.playableLocalUri != null &&
        track!.playableLocalUri!.isNotEmpty &&
        File(track.playableLocalUri!).existsSync();

    if (track != null &&
        !isLocalFile &&
        _failedStreamRoutes.length < _maxFallbackRetries &&
        !_isRetryingStream) {
      _isRetryingStream = true;
      isBuffering.value = true;
      final failedRoute = _currentStreamRouteName;
      if (failedRoute != null && failedRoute.isNotEmpty) {
        _failedStreamRoutes.add(failedRoute);
      } else {
        _failedStreamRoutes.add('unknown_${_failedStreamRoutes.length}');
      }
      final reqSeq = _playRequestSeq;
      try {
        final ResolvedStream? resolved;
        if (track.cloudSynced && onResolveCloudStream != null) {
          resolved = await onResolveCloudStream!(track);
        } else {
          musicSource.invalidateStreamCache(track, failedRoute: failedRoute);
          resolved = await musicSource.resolveStream(
            track,
            streamingQuality.value,
            excludeRoutes: Set<String>.from(_failedStreamRoutes),
          );
        }
        if (reqSeq != _playRequestSeq) return;
        if (resolved != null && resolved.url.isNotEmpty) {
          _currentStreamRouteName = resolved.routeName;
          final effective = track.copyWith(
            format: resolved.codec,
            bitrateKbps: resolved.bitrateKbps ?? track.bitrateKbps,
            sampleRate: resolved.sampleRate ?? track.sampleRate,
          );
          currentTrack.value = effective;
          onTrackMetadataResolved?.call(effective);
          final player = _player;
          final mpvIpc = _mpvIpc;
          if (player != null) {
            final uriToOpen = await _prepareProxyUriIfOnline(track, resolved);
            final platform = player.platform;
            final extraHeaders = await _applyStreamHeaders(
              platform is NativePlayer ? platform : null,
              uriToOpen == resolved.url ? resolved.headers : const {},
            );
            await player.open(Media(uriToOpen, httpHeaders: extraHeaders), play: true);
            if (_lastKnownPosition > Duration.zero) {
              await player.seek(_lastKnownPosition);
            }
            _hasOpenedCurrentInPlayer = true;
            isPlaying.value = true;
            isBuffering.value = false;
            seekRevision.value++;
            _syncProgressTimer();
            _notifyMetadataChanged();
            return;
          } else if (mpvIpc != null) {
            final uriToOpen = await _prepareProxyUriIfOnline(track, resolved);
            await mpvIpc.open(
              uriToOpen,
              headers: uriToOpen == resolved.url ? resolved.headers : const {},
              play: true,
            );
            if (_lastKnownPosition > Duration.zero) {
              await mpvIpc.seek(_lastKnownPosition);
            }
            _hasOpenedCurrentInPlayer = true;
            isPlaying.value = true;
            isBuffering.value = false;
            seekRevision.value++;
            _syncProgressTimer();
            _notifyMetadataChanged();
            return;
          } else if (!_enableNativePlayer) {
            _hasOpenedCurrentInPlayer = true;
            isPlaying.value = true;
            isBuffering.value = false;
            seekRevision.value++;
            _syncProgressTimer();
            _notifyMetadataChanged();
            return;
          }
        }
      } catch (e) {
        debugPrint('Stream fallback retry failed: $e');
      } finally {
        _isRetryingStream = false;
        if (reqSeq == _playRequestSeq && !isPlaying.value) {
          isBuffering.value = false;
        }
      }
    }

    isPlaying.value = false;
    isBuffering.value = false;
    _hasOpenedCurrentInPlayer = false;
    _syncProgressTimer();
    debugPrint('SonaAudioEngine terminal playback failure: $rawMsg');
    onPlaybackError?.call(sanitizePlaybackError(rawMsg));
    _notifyMetadataChanged();
  }

  Future<String> _prepareProxyUriIfOnline(
    SonaTrack track,
    ResolvedStream resolved,
  ) async {
    if (!_enableNativePlayer) return resolved.url;
    if (!resolved.url.startsWith('http://') && !resolved.url.startsWith('https://')) {
      return resolved.url;
    }
    if (resolved.url.startsWith('http://127.0.0.1:')) {
      return resolved.url;
    }
    final proxyUri = await _streamProxy.registerStream(
      trackId: track.id,
      trackTitle: track.title,
      initialStream: resolved,
      expectedDurationMs: track.durationMs,
      onFallbackResolve: (excluded) async {
        if (track.cloudSynced && onResolveCloudStream != null) {
          return onResolveCloudStream!(track);
        }
        musicSource.invalidateStreamCache(track, failedRoute: _currentStreamRouteName);
        final next = await musicSource.resolveStream(
          track,
          streamingQuality.value,
          excludeRoutes: excluded,
        );
        if (next != null) {
          _currentStreamRouteName = next.routeName;
        }
        return next;
      },
    );
    return proxyUri.toString();
  }

  Future<void> playTrack(
    SonaTrack track, {
    List<SonaTrack>? replaceQueue,
    int? queueIndex,
    Duration initialPosition = Duration.zero,
  }) async {
    final reqSeq = ++_playRequestSeq;
    _failedStreamRoutes.clear();
    _isRetryingStream = false;
    _currentStreamRouteName = null;

    if (replaceQueue != null) {
      _originalQueue = List<SonaTrack>.unmodifiable(replaceQueue);
      if (shuffle.value && replaceQueue.length > 1) {
        final shuffled = _fisherYatesShuffle(replaceQueue, pinFirst: track);
        queue.value = List<SonaTrack>.unmodifiable(shuffled);
        currentIndex.value = 0;
      } else {
        queue.value = List<SonaTrack>.unmodifiable(replaceQueue);
        currentIndex.value = queueIndex ?? replaceQueue.indexWhere((t) => t.id == track.id);
      }
    } else if (queue.value.isEmpty) {
      _originalQueue = [track];
      queue.value = [track];
      currentIndex.value = 0;
    } else {
      final existingIdx = queueIndex != null && queueIndex >= 0 && queueIndex < queue.value.length
          ? queueIndex
          : queue.value.indexWhere((t) => t.id == track.id);
      if (existingIdx >= 0) {
        currentIndex.value = existingIdx;
      } else {
        final nextQueue = List<SonaTrack>.from(queue.value)..add(track);
        queue.value = List<SonaTrack>.unmodifiable(nextQueue);
        _originalQueue = List<SonaTrack>.unmodifiable([..._originalQueue, track]);
        currentIndex.value = nextQueue.length - 1;
      }
    }

    currentTrack.value = track;
    lastPlaybackInteractionAt = DateTime.now();
    _lastKnownPosition = initialPosition;
    _lastKnownDuration = Duration(milliseconds: track.durationMs);
    currentDuration.value = _lastKnownDuration;
    progress.value = PlaybackProgress(
      position: initialPosition,
      duration: _lastKnownDuration,
    );
    _hasOpenedCurrentInPlayer = false;
    _persistQueueState();
    _notifyMetadataChanged();

    final localUri = track.playableLocalUri;
    String? targetUri;
    Map<String, String> streamHeaders = const {};
    ResolvedStream? resolvedOnline;
    SonaTrack effectiveTrack = track;
    final resolveSw = Stopwatch()..start();
    if (localUri != null && localUri.isNotEmpty && File(localUri).existsSync()) {
      targetUri = localUri;
    } else if (track.sourceType == TrackSourceType.local && !track.cloudSynced) {
      // Level 1 auto-matching (0 bytes in R2): reuse cached matchedOnlineId or search online.
      isBuffering.value = true;
      SonaTrack? matchedTarget;
      if (track.matchedOnlineId != null && track.matchedOnlineId!.isNotEmpty) {
        matchedTarget = track.copyWith(
          id: track.matchedOnlineId!,
        );
        matchedTarget = SonaTrack(
          id: track.matchedOnlineId!,
          sourceType: TrackSourceType.online,
          title: track.title,
          artist: track.artist,
          album: track.album,
          durationMs: track.durationMs,
          format: track.format,
          artworkUrl: track.artworkUrl,
        );
      } else if (onAutoMatchLocalTrack != null) {
        try {
          matchedTarget = await onAutoMatchLocalTrack!(track);
        } catch (e) {
          debugPrint('Auto-match error for ${track.title}: $e');
        }
      }
      if (reqSeq != _playRequestSeq) return;
      if (matchedTarget != null) {
        try {
          final resolved = await musicSource.resolveStream(matchedTarget, streamingQuality.value);
          if (reqSeq != _playRequestSeq) return;
          resolvedOnline = resolved;
          targetUri = resolved?.url;
          if (resolved != null) {
            streamHeaders = resolved.headers;
            _currentStreamRouteName = resolved.routeName;
            effectiveTrack = track.copyWith(
              matchedOnlineId: matchedTarget.id,
              bitrateKbps: resolved.bitrateKbps ?? track.bitrateKbps,
              sampleRate: resolved.sampleRate ?? track.sampleRate,
            );
            currentTrack.value = effectiveTrack;
            onTrackMetadataResolved?.call(effectiveTrack);
          }
        } catch (e) {
          targetUri = null;
          debugPrint('Auto-matched stream resolution error: $e');
        } finally {
          if (reqSeq == _playRequestSeq) {
            isBuffering.value = false;
          }
        }
      } else {
        isPlaying.value = false;
        isBuffering.value = false;
        if (onRemoteLocalTrackUnavailable != null) {
          onRemoteLocalTrackUnavailable!(track);
        } else {
          onPlaybackError?.call(
            'Трек не найден онлайн. Загрузите этот трек в облако (R2) на исходном устройстве',
          );
        }
        _notifyMetadataChanged();
        return;
      }
    } else if (track.cloudSynced && onResolveCloudStream != null) {
      isBuffering.value = true;
      try {
        final resolved = await onResolveCloudStream!(track);
        if (reqSeq != _playRequestSeq) return;
        resolvedOnline = resolved;
        targetUri = resolved?.url;
        if (resolved != null) {
          streamHeaders = resolved.headers;
          _currentStreamRouteName = resolved.routeName;
        }
      } catch (e) {
        targetUri = null;
        debugPrint('Cloud stream resolution error: $e');
      } finally {
        if (reqSeq == _playRequestSeq) {
          isBuffering.value = false;
        }
      }
    } else {
      isBuffering.value = true;
      try {
        final resolved = await musicSource.resolveStream(track, streamingQuality.value);
        if (reqSeq != _playRequestSeq) return;
        resolvedOnline = resolved;
        targetUri = resolved?.url;
        if (resolved != null) {
          streamHeaders = resolved.headers;
          _currentStreamRouteName = resolved.routeName;
          effectiveTrack = track.copyWith(
            format: resolved.codec,
            bitrateKbps: resolved.bitrateKbps ?? track.bitrateKbps,
            sampleRate: resolved.sampleRate ?? track.sampleRate,
          );
          currentTrack.value = effectiveTrack;
          onTrackMetadataResolved?.call(effectiveTrack);
        }
      } catch (e) {
        targetUri = null;
        debugPrint('Stream resolution error: $e');
      } finally {
        if (reqSeq == _playRequestSeq) {
          isBuffering.value = false;
        }
      }
    }
    resolveSw.stop();
    if (resolvedOnline != null) {
      StreamDiagnosticsLog.instance.record(
        event: 'resolve',
        track: track.title,
        route: resolvedOnline.routeName ?? 'direct',
        contentType: resolvedOnline.mimeType,
        elapsedMs: resolveSw.elapsedMilliseconds,
        detail: '${resolvedOnline.codec} hls=${resolvedOnline.isHls}',
      );
    }

    if (reqSeq != _playRequestSeq) return;

    if (targetUri == null || targetUri.isEmpty) {
      isPlaying.value = false;
      isBuffering.value = false;
      StreamDiagnosticsLog.instance.record(
        event: 'resolve_failed',
        track: track.title,
        elapsedMs: resolveSw.elapsedMilliseconds,
        detail: 'all_sources_unavailable',
      );
      debugPrint('SonaAudioEngine: all stream sources failed for "${track.title}" (${track.id})');
      onPlaybackError?.call(kGenericPlaybackErrorMessage);
      _notifyMetadataChanged();
      return;
    }

    if (resolvedOnline != null && _enableNativePlayer) {
      targetUri = await _prepareProxyUriIfOnline(track, resolvedOnline);
      if (reqSeq != _playRequestSeq) return;
      if (targetUri.startsWith('http://127.0.0.1:')) {
        streamHeaders = const {};
      }
    }

    if (_player == null && _mpvIpc == null && _mpvIpcInitFuture != null) {
      await _mpvIpcInitFuture;
      if (reqSeq != _playRequestSeq) return;
    }

    final player = _player;
    final mpvIpc = _mpvIpc;
    if (player != null) {
      try {
        final platform = player.platform;
        final extraHeaders = await _applyStreamHeaders(
          platform is NativePlayer ? platform : null,
          streamHeaders,
        );
        if (crossfadeSeconds.value > 0.2 && isPlaying.value) {
          final completed = await _crossfadeOpen(player, targetUri, reqSeq, headers: extraHeaders);
          if (!completed || reqSeq != _playRequestSeq) return;
        } else {
          await player.open(Media(targetUri, httpHeaders: extraHeaders), play: true);
        }
        if (reqSeq != _playRequestSeq) return;
        if (initialPosition > Duration.zero) {
          await player.seek(initialPosition);
        }
        _hasOpenedCurrentInPlayer = true;
        isPlaying.value = true;
        seekRevision.value++;
      } catch (e) {
        await _handlePlaybackFailure('«${track.title}»: $e');
        return;
      }
    } else if (mpvIpc != null) {
      try {
        await mpvIpc.open(targetUri, headers: streamHeaders, play: true);
        if (reqSeq != _playRequestSeq) return;
        if (initialPosition > Duration.zero) {
          await mpvIpc.seek(initialPosition);
        }
        _hasOpenedCurrentInPlayer = true;
        isPlaying.value = true;
        seekRevision.value++;
      } catch (e) {
        await _handlePlaybackFailure('«${track.title}»: $e');
        return;
      }
    } else if (_enableNativePlayer) {
      isPlaying.value = false;
      _hasOpenedCurrentInPlayer = false;
      onPlaybackError?.call('Аудиодвижок недоступен: установите libmpv2 или mpv');
      _notifyMetadataChanged();
      return;
    } else {
      // Headless / unit test mode
      _hasOpenedCurrentInPlayer = true;
      isPlaying.value = true;
      seekRevision.value++;
    }

    _syncProgressTimer();
    StreamDiagnosticsLog.instance.record(
      event: 'playback_start',
      track: effectiveTrack.title,
      route: _currentStreamRouteName ?? 'local',
      elapsedMs: resolveSw.elapsedMilliseconds,
      detail: targetUri.startsWith('http://127.0.0.1:') ? 'via_loopback_proxy' : 'direct',
    );
    onTrackStarted?.call();
    _notifyMetadataChanged();
  }

  Future<bool> _crossfadeOpen(
    Player player,
    String uri,
    int reqSeq, {
    Map<String, String> headers = const {},
  }) async {
    _crossfadeTimer?.cancel();
    final targetVol = volume.value * 100.0;
    final fadeMs = (crossfadeSeconds.value * 400).round().clamp(150, 1600);
    const steps = 6;
    final stepDur = Duration(milliseconds: fadeMs ~/ steps);
    for (var i = steps - 1; i >= 0; i--) {
      if (reqSeq != _playRequestSeq) {
        await player.setVolume(targetVol);
        return false;
      }
      await player.setVolume(targetVol * (i / steps));
      await Future<void>.delayed(stepDur);
    }
    if (reqSeq != _playRequestSeq) {
      await player.setVolume(targetVol);
      return false;
    }
    await player.open(Media(uri, httpHeaders: headers), play: true);
    for (var i = 1; i <= steps; i++) {
      if (reqSeq != _playRequestSeq) {
        await player.setVolume(targetVol);
        return false;
      }
      await player.setVolume(targetVol * (i / steps));
      await Future<void>.delayed(stepDur);
    }
    return true;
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
    await _mpvIpc?.pause();
    isPlaying.value = false;
    lastPlaybackInteractionAt = DateTime.now();
    _syncProgressTimer();
    _schedulePersist({'audio_position_ms': _lastKnownPosition.inMilliseconds.toString()});
    onPlaybackPaused?.call();
    _notifyMetadataChanged();
  }

  Future<void> resume() async {
    if (currentTrack.value == null && queue.value.isNotEmpty) {
      await playTrack(queue.value.first, queueIndex: 0);
      return;
    }
    if (currentTrack.value != null && !_hasOpenedCurrentInPlayer) {
      await playTrack(
        currentTrack.value!,
        queueIndex: currentIndex.value >= 0 ? currentIndex.value : null,
        initialPosition: _lastKnownPosition,
      );
      return;
    }
    await _player?.play();
    await _mpvIpc?.play();
    isPlaying.value = true;
    lastPlaybackInteractionAt = DateTime.now();
    _syncProgressTimer();
    _notifyMetadataChanged();
  }

  Future<void> seek(Duration position) async {
    final clamped = position < Duration.zero ? Duration.zero : position;
    _lastKnownPosition = clamped;
    lastPlaybackInteractionAt = DateTime.now();
    progress.value = PlaybackProgress(position: clamped, duration: _lastKnownDuration);
    await _player?.seek(clamped);
    await _mpvIpc?.seek(clamped);
    seekRevision.value++;
    _schedulePersist({'audio_position_ms': clamped.inMilliseconds.toString()});
    _notifyMetadataChanged();
  }

  Future<void> next() async {
    final list = queue.value;
    if (list.isEmpty) return;
    var nextIdx = currentIndex.value + 1;
    if (nextIdx >= list.length) {
      if (repeatMode.value == SonaRepeatMode.all) {
        nextIdx = 0;
      } else {
        await pause();
        return;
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

  Future<void> setVolume(double value, {bool persist = true}) async {
    final clamped = value.clamp(0.0, 1.0);
    if (clamped > 0.01) {
      _volumeBeforeMute = clamped;
    }
    volume.value = clamped;
    await _player?.setVolume(clamped * 100.0);
    await _mpvIpc?.setVolume(clamped * 100.0);
    if (persist) {
      _schedulePersist({'audio_volume': clamped.toStringAsFixed(3)});
    }
    _notifyMetadataChanged();
  }

  Future<void> toggleMute() async {
    if (volume.value > 0.01) {
      _volumeBeforeMute = volume.value;
      await setVolume(0.0, persist: false);
    } else {
      await setVolume(_volumeBeforeMute > 0.01 ? _volumeBeforeMute : 0.85, persist: false);
    }
  }

  void toggleShuffle() {
    setShuffle(!shuffle.value);
  }

  void setShuffle(bool enabled) {
    if (shuffle.value == enabled) return;
    shuffle.value = enabled;
    final current = currentTrack.value;
    if (enabled) {
      if (_originalQueue.isEmpty && queue.value.isNotEmpty) {
        _originalQueue = List<SonaTrack>.unmodifiable(queue.value);
      }
      if (queue.value.length > 1) {
        final shuffled = _fisherYatesShuffle(_originalQueue, pinFirst: current);
        queue.value = List<SonaTrack>.unmodifiable(shuffled);
        currentIndex.value = current != null ? shuffled.indexWhere((t) => t.id == current.id) : 0;
      }
    } else {
      if (_originalQueue.isNotEmpty) {
        queue.value = List<SonaTrack>.unmodifiable(_originalQueue);
        currentIndex.value = current != null
            ? _originalQueue.indexWhere((t) => t.id == current.id)
            : (queue.value.isNotEmpty ? 0 : -1);
      }
    }
    _schedulePersist({
      'audio_shuffle': enabled ? '1' : '0',
      'audio_queue_ids': jsonEncode(queue.value.map((t) => t.id).toList(growable: false)),
      'audio_queue_index': currentIndex.value.toString(),
    });
    _notifyMetadataChanged();
  }

  void cycleRepeatMode() {
    repeatMode.value = switch (repeatMode.value) {
      SonaRepeatMode.off => SonaRepeatMode.all,
      SonaRepeatMode.all => SonaRepeatMode.one,
      SonaRepeatMode.one => SonaRepeatMode.off,
    };
    _schedulePersist({'audio_repeat_mode': repeatMode.value.name});
    _notifyMetadataChanged();
  }

  void addToQueue(SonaTrack track) {
    final next = List<SonaTrack>.from(queue.value)..add(track);
    queue.value = List<SonaTrack>.unmodifiable(next);
    _originalQueue = List<SonaTrack>.unmodifiable([..._originalQueue, track]);
    _persistQueueState();
  }

  void reorderQueue(int oldIndex, int newIndex) {
    final list = List<SonaTrack>.from(queue.value);
    if (oldIndex < 0 || oldIndex >= list.length) return;
    if (newIndex > oldIndex) newIndex -= 1;
    final item = list.removeAt(oldIndex);
    list.insert(newIndex.clamp(0, list.length), item);
    queue.value = List<SonaTrack>.unmodifiable(list);
    if (!shuffle.value) {
      _originalQueue = List<SonaTrack>.unmodifiable(list);
    }
    final curId = currentTrack.value?.id;
    if (curId != null) {
      currentIndex.value = list.indexWhere((t) => t.id == curId);
    }
    _persistQueueState();
  }

  void clearQueue() {
    final keep = currentTrack.value != null ? [currentTrack.value!] : const <SonaTrack>[];
    queue.value = List<SonaTrack>.unmodifiable(keep);
    _originalQueue = List<SonaTrack>.unmodifiable(keep);
    currentIndex.value = currentTrack.value != null ? 0 : -1;
    _persistQueueState();
  }

  void setEqBand(int bandIndex, double gainDb) {
    if (bandIndex < 0 || bandIndex >= 10) return;
    final next = List<double>.from(eqGainsDb.value);
    next[bandIndex] = gainDb.clamp(-12.0, 12.0);
    eqGainsDb.value = List<double>.unmodifiable(next);
    activeEqPreset.value = 'Custom';
    _applyAudioFilters();
    _schedulePersist({
      'audio_eq_gains': jsonEncode(eqGainsDb.value),
      'audio_eq_preset': 'Custom',
    });
  }

  void applyEqPreset(EqPreset preset) {
    eqGainsDb.value = List<double>.unmodifiable(preset.gainsDb);
    activeEqPreset.value = preset.name;
    _applyAudioFilters();
    _schedulePersist({
      'audio_eq_gains': jsonEncode(eqGainsDb.value),
      'audio_eq_preset': preset.name,
    });
  }

  void setPreamp(double db) {
    preampDb.value = db.clamp(-12.0, 12.0);
    _applyAudioFilters();
    _schedulePersist({'audio_eq_preamp': preampDb.value.toStringAsFixed(1)});
  }

  void setReplayGain(bool enabled) {
    replayGainEnabled.value = enabled;
    final platform = _player?.platform;
    if (platform is NativePlayer) {
      unawaited(platform.setProperty('replaygain', enabled ? 'track' : 'no'));
    } else if (_mpvIpc != null) {
      unawaited(_mpvIpc!.setProperty('replaygain', enabled ? 'track' : 'no'));
    }
    _schedulePersist({'audio_replay_gain': enabled ? '1' : '0'});
  }

  void setGapless(bool enabled) {
    gaplessEnabled.value = enabled;
    final platform = _player?.platform;
    if (platform is NativePlayer) {
      unawaited(platform.setProperty('gapless-audio', enabled ? 'yes' : 'no'));
    } else if (_mpvIpc != null) {
      unawaited(_mpvIpc!.setProperty('gapless-audio', enabled ? 'yes' : 'no'));
    }
    _schedulePersist({'audio_gapless': enabled ? '1' : '0'});
  }

  void setCrossfade(double seconds) {
    crossfadeSeconds.value = seconds.clamp(0.0, 4.0);
    _schedulePersist({'audio_crossfade': crossfadeSeconds.value.toStringAsFixed(1)});
  }

  void setStreamingQuality(StreamingQuality q) {
    streamingQuality.value = q;
    _schedulePersist({'audio_streaming_quality': q.name});
  }

  Future<void> setAudioDevice(String deviceDescription) async {
    _desiredDevice = deviceDescription;
    selectedDevice.value = deviceDescription;
    _schedulePersist({'audio_device': deviceDescription});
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
    final platform = _player?.platform;
    if (platform is NativePlayer) {
      unawaited(platform.setProperty('af', afValue));
    } else if (_mpvIpc != null) {
      unawaited(_mpvIpc!.setProperty('af', afValue));
    }
  }

  Future<void> dispose() async {
    _pendingPersist['audio_position_ms'] = _lastKnownPosition.inMilliseconds.toString();
    await flushPersistence();
    lifecycle.isUiActive.removeListener(_onUiActiveChanged);
    _progressTimer?.cancel();
    _sleepTimer?.cancel();
    _crossfadeTimer?.cancel();
    _persistDebounceTimer?.cancel();
    _metadataListeners.clear();
    for (final s in _subs) {
      await s.cancel();
    }
    await _player?.dispose();
    await _mpvIpc?.dispose();
    await _streamProxy.stop();
    currentTrack.dispose();
    isPlaying.dispose();
    isBuffering.dispose();
    progress.dispose();
    currentDuration.dispose();
    volume.dispose();
    shuffle.dispose();
    repeatMode.dispose();
    queue.dispose();
    currentIndex.dispose();
    seekRevision.dispose();
    audioDevices.dispose();
    selectedDevice.dispose();
    eqGainsDb.dispose();
    preampDb.dispose();
    activeEqPreset.dispose();
    replayGainEnabled.dispose();
    gaplessEnabled.dispose();
    crossfadeSeconds.dispose();
    streamingQuality.dispose();
    sleepTimer.dispose();
  }
}
