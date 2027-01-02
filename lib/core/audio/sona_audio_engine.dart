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
    bool enablePreResolve = false,
    Random? random,
    SonaStreamProxy? streamProxy,
  })  : _enableNativePlayer = enableNativePlayer,
        _enablePreResolve = enableNativePlayer || enablePreResolve,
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
  final bool _enablePreResolve;
  final Random _rng;
  final SonaStreamProxy _streamProxy;

  Player? _player;
  MpvIpcBackend? _mpvIpc;
  Future<void>? _mpvIpcInitFuture;
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _progressTimer;
  Timer? _sleepTimer;
  Timer? _persistDebounceTimer;
  Timer? _preResolveTimer;
  Timer? _eqApplyDebounceTimer;
  final Map<String, String> _pendingPersist = {};
  DateTime _lastPositionPersistAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _isRestoring = false;
  bool _hasOpenedCurrentInPlayer = false;
  bool _sleepTimerTriggered = false;
  int _consecutiveFailures = 0;
  int _queueItemSeq = 0;
  int? _activeStreamSampleRate;
  String _lastAppliedAf = '';
  @visibleForTesting
  int debugAfApplyCount = 0;
  @visibleForTesting
  String debugLastAfValue = '';
  String? _currentQueueItemId;
  String? _desiredDevice;
  double _volumeBeforeMute = 0.85;
  int _playRequestSeq = 0;
  String? _currentStreamRouteName;
  final Set<String> _failedStreamRoutes = {};
  bool _isRetryingStream = false;
  bool _queueTracksDirty = false;
  String? _preResolvedTrackId;
  StreamingQuality? _preResolvedQuality;
  ResolvedStream? _preResolvedStream;
  DateTime? _preResolvedAt;
  static const int _maxFallbackRetries = 9;
  static const Duration _persistDebounceDelay = Duration(milliseconds: 650);
  static const Duration _eqApplyDebounceDelay = Duration(milliseconds: 120);
  static const Duration _preResolveTtl = Duration(minutes: 4);
  static const String kGenericPlaybackErrorMessage =
      'Не удалось загрузить этот трек. Попробуйте позже или выберите другую версию';
  static const String kAllQueueTracksUnavailableMessage =
      'Не удалось воспроизвести очередь — все треки недоступны';

  static String? _cachedAndroidCaBundlePath;

  static String? _ensureAndroidCaBundle() {
    if (_cachedAndroidCaBundlePath != null) {
      final cached = File(_cachedAndroidCaBundlePath!);
      if (cached.existsSync() && cached.lengthSync() > 0) {
        return _cachedAndroidCaBundlePath;
      }
    }
    try {
      const caDirPaths = [
        '/apex/com.android.conscrypt/cacerts',
        '/system/etc/security/cacerts',
      ];
      final buf = StringBuffer();
      for (final dirPath in caDirPaths) {
        final caDir = Directory(dirPath);
        if (!caDir.existsSync()) continue;
        for (final entity in caDir.listSync()) {
          if (entity is! File) continue;
          try {
            final text = entity.readAsStringSync(encoding: latin1);
            final begin = text.indexOf('-----BEGIN CERTIFICATE-----');
            final end = text.indexOf('-----END CERTIFICATE-----');
            if (begin >= 0 && end > begin) {
              buf.writeln(text.substring(begin, end + '-----END CERTIFICATE-----'.length));
            }
          } catch (_) {}
        }
        if (buf.isNotEmpty) break;
      }
      if (buf.isEmpty) return null;
      final bundle = File('${Directory.systemTemp.path}/sona_android_ca_bundle.pem');
      bundle.writeAsStringSync(buf.toString(), flush: true);
      if (!bundle.existsSync() || bundle.lengthSync() == 0) return null;
      _cachedAndroidCaBundlePath = bundle.path;
      return bundle.path;
    } catch (_) {
      return null;
    }
  }

  /// Converts user volume (`0.0..1.0`) and preamp gain (`-12.0..+12.0 dB`) into
  /// libmpv's cubic softvol percent (`0.0..200.0`, where `dB = 60 * log10(vol/100)`).
  /// Works identically across Linux, Windows, Android, and iOS without requiring
  /// FFmpeg's `lavfi=[volume=...]` filter (which is stripped from Android libmpv).
  @visibleForTesting
  static double computeEffectiveVolumePercent(double volume, double preampDb) {
    final v = volume.clamp(0.0, 1.0);
    if (v <= 0.0001) return 0.0;
    final db = preampDb.clamp(-12.0, 12.0);
    final linear = v * 100.0 * pow(10.0, db / 60.0).toDouble();
    return linear.clamp(0.0, 200.0);
  }

  /// Builds a cross-platform libmpv `af` string using ONLY mpv's built-in `format`
  /// filter and FFmpeg's `equalizer` biquad filter (both verified present in
  /// `media_kit_libs_android_audio` v1.1.8 `libmpv.so`, Linux, Windows, and iOS).
  ///
  /// - Converts to planar `floatp` BEFORE `lavfi` because `af_aresample` is stripped
  ///   from Android `libmpv.so`.
  /// - Never emits `volume=...` (handled via scalar `volume` + `volume-max=200`).
  /// - Drops bands at or above `0.45 * sampleRate` to avoid Nyquist init errors
  ///   (`Invalid frequency and/or width!`) on <= 32 kHz streams.
  /// - Returns `''` when all bands are flat so no filter graph overhead remains.
  @visibleForTesting
  static String buildEqualizerAfString({
    required List<double> gainsDb,
    int? sampleRate,
  }) {
    final effectiveSr = (sampleRate != null && sampleRate >= 8000) ? sampleRate : 44100;
    final maxFreq = effectiveSr * 0.45;
    final filters = <String>[];
    final count = gainsDb.length < EqPreset.frequenciesHz.length
        ? gainsDb.length
        : EqPreset.frequenciesHz.length;
    for (var i = 0; i < count; i++) {
      final gain = gainsDb[i].clamp(-12.0, 12.0);
      if (gain.abs() <= 0.05) continue;
      final freq = EqPreset.frequenciesHz[i];
      if (freq >= maxFreq) continue;
      filters.add('equalizer=f=$freq:t=q:w=1.41:g=${gain.toStringAsFixed(1)}');
    }
    if (filters.isEmpty) return '';
    return 'format=format=floatp,lavfi=[${filters.join(',')}]';
  }

  /// Detects non-fatal audio filter graph initialization errors so EQ issues
  /// never kill active playback or trigger fallback retry storms.
  @visibleForTesting
  static bool isAudioFilterError(String rawMsg) {
    final lower = rawMsg.toLowerCase();
    return lower.contains('audio filter') ||
        lower.contains('lavfi') ||
        lower.contains('af_biquad') ||
        lower.contains('no such filter') ||
        lower.contains('invalid frequency') ||
        lower.contains('equalizer');
  }

  double get _effectiveVolumePercent =>
      computeEffectiveVolumePercent(volume.value, preampDb.value);

  Future<void> _applyEffectiveVolume() async {
    final pct = _effectiveVolumePercent;
    try {
      await _player?.setVolume(pct);
      await _mpvIpc?.setVolume(pct);
    } catch (_) {}
  }

  /// Converts internal/raw playback error strings into a clean user-facing
  /// message without leaking URLs, HTTP codes, or internal markers.
  @visibleForTesting
  static String sanitizePlaybackError(String rawMsg) {
    final lower = rawMsg.toLowerCase();
    if (lower.contains('локальный трек с другого устройства') ||
        lower.contains('аудиодвижок недоступен') ||
        lower.contains('все треки недоступны')) {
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
  List<QueueItem> _originalQueueItems = const [];
  final List<VoidCallback> _metadataListeners = [];

  // Exposed reactive state — fine-grained ValueNotifiers to prevent whole-screen rebuilds
  final ValueNotifier<SonaTrack?> currentTrack = ValueNotifier(null);
  final ValueNotifier<bool> isPlaying = ValueNotifier(false);
  final ValueNotifier<bool> isBuffering = ValueNotifier(false);
  final ValueNotifier<PlaybackProgress> progress = ValueNotifier(PlaybackProgress.zero);
  final ValueNotifier<Duration> currentDuration = ValueNotifier(Duration.zero);
  final ValueNotifier<double> volume = ValueNotifier(0.85);
  final ValueNotifier<bool> shuffle = ValueNotifier(false);
  final ValueNotifier<SonaRepeatMode> repeatMode = ValueNotifier(SonaRepeatMode.all);
  final ValueNotifier<SonaQueueMode> queueMode = ValueNotifier(SonaQueueMode.normalLoop);
  final ValueNotifier<List<QueueItem>> queueItems = ValueNotifier(const []);
  final ValueNotifier<QueueState> queueState = ValueNotifier(const QueueState());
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
  String? get currentQueueItemId => _currentQueueItemId;
  int get consecutiveFailures => _consecutiveFailures;
  bool get canGoNext {
    final len = queueItems.value.length;
    if (len == 0) return false;
    if (repeatMode.value != SonaRepeatMode.off) return true;
    return currentIndex.value < len - 1;
  }

  bool get canGoPrevious {
    if (queueItems.value.isEmpty) return false;
    if (_lastKnownPosition > const Duration(seconds: 3)) return true;
    if (repeatMode.value != SonaRepeatMode.off) return true;
    return currentIndex.value > 0;
  }

  VoidCallback? onTrackStarted;
  VoidCallback? onPlaybackPaused;
  VoidCallback? onMetadataChanged;
  void Function(String message)? onPlaybackError;
  void Function(SonaTrack track)? onRemoteLocalTrackUnavailable;
  Future<SonaTrack?> Function(SonaTrack track)? onAutoMatchLocalTrack;
  void Function(SonaTrack track)? onTrackMetadataResolved;
  Future<ResolvedStream?> Function(SonaTrack track)? onResolveCloudStream;
  Future<void> Function(Map<String, String> batch)? onPersistSettings;
  Future<void> Function(List<SonaTrack> tracks)? onPersistQueueTracks;
  void Function(Map<String, String> persisted)? onSettingsPersisted;
  DateTime? lastPlaybackInteractionAt;

  QueueItem _newQueueItem(SonaTrack track, {bool isManualPriority = false, String? id}) {
    return QueueItem(
      queueItemId: id ?? 'qi_${++_queueItemSeq}',
      track: track,
      isManualPriority: isManualPriority,
    );
  }

  int _totalDurationMs(List<QueueItem> items) {
    var sum = 0;
    for (final item in items) {
      if (item.track.durationMs > 0) sum += item.track.durationMs;
    }
    return sum;
  }

  void _emitQueueState({
    bool persist = true,
    bool updatePreResolve = true,
    bool markTracksDirty = false,
  }) {
    final items = queueItems.value;
    final idx = currentIndex.value;
    final mode = SonaQueueMode.fromFlags(repeatMode.value, shuffle.value);
    if (queueMode.value != mode) {
      queueMode.value = mode;
    }
    _currentQueueItemId = (idx >= 0 && idx < items.length) ? items[idx].queueItemId : null;
    queue.value = List<SonaTrack>.unmodifiable(items.map((e) => e.track));
    queueState.value = QueueState(
      items: items,
      currentIndex: idx,
      currentItemId: _currentQueueItemId,
      mode: mode,
      shuffle: shuffle.value,
      repeatMode: repeatMode.value,
      totalDurationMs: _totalDurationMs(items),
    );
    if (markTracksDirty) _queueTracksDirty = true;
    if (persist) _persistQueueState();
    if (updatePreResolve) _schedulePreResolveNext();
  }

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
    _persistDebounceTimer = Timer(_persistDebounceDelay, () {
      unawaited(flushPersistence());
    });
  }

  Future<void> flushPersistence() async {
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    if (_pendingPersist.isEmpty && !_queueTracksDirty) return;
    if (_queueTracksDirty && onPersistQueueTracks != null) {
      _queueTracksDirty = false;
      final tracksSnapshot = queueItems.value.map((e) => e.track).toList(growable: false);
      if (tracksSnapshot.isNotEmpty) {
        try {
          await onPersistQueueTracks!(tracksSnapshot);
        } catch (e) {
          debugPrint('SonaAudioEngine persist queue tracks warning: $e');
        }
      }
    }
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
    final items = queueItems.value;
    final encodedV2 = jsonEncode(
      items.map((e) => [e.queueItemId, e.track.id]).toList(growable: false),
    );
    final encodedOrigV2 = shuffle.value
        ? jsonEncode(
            _originalQueueItems.map((e) => [e.queueItemId, e.track.id]).toList(growable: false),
          )
        : '';
    _schedulePersist({
      'audio_queue_v2': encodedV2,
      'audio_original_queue_v2': encodedOrigV2,
      if (items.length <= 200)
        'audio_queue_ids': jsonEncode(items.map((e) => e.track.id).toList(growable: false)),
      'audio_queue_index': currentIndex.value.toString(),
      'audio_queue_mode': queueMode.value.name,
      'audio_repeat_mode': repeatMode.value.name,
      'audio_shuffle': shuffle.value ? '1' : '0',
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
          orElse: () => SonaRepeatMode.all,
        );
      }

      final sh = settings['audio_shuffle'];
      if (sh != null) {
        final nextShuffle = sh == '1';
        if (shuffle.value != nextShuffle) {
          _applyShuffleOrder(nextShuffle);
        }
      }
      queueMode.value = SonaQueueMode.fromFlags(repeatMode.value, shuffle.value);

      _applyAudioFilters();
    } finally {
      _isRestoring = false;
    }
    _clearPreResolvedStream();
    _emitQueueState(persist: false, updatePreResolve: false);
    _notifyMetadataChanged();
  }

  /// Restores audio engine preferences, EQ, queue, index, and position from `kv_settings`
  /// without auto-playing on launch.
  void restoreFromSettings(Map<String, String> settings, List<SonaTrack> allTracks) {
    _isRestoring = true;
    try {
      final vol = double.tryParse(settings['audio_volume'] ?? '');
      if (vol != null) {
        volume.value = vol.clamp(0.0, 1.0);
        unawaited(_applyEffectiveVolume());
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
          orElse: () => SonaRepeatMode.all,
        );
      } else {
        repeatMode.value = SonaRepeatMode.all;
      }

      final sh = settings['audio_shuffle'];
      if (sh != null) {
        shuffle.value = sh == '1';
      }

      final modeName = settings['audio_queue_mode'];
      if (modeName != null && repName == null) {
        final mode = SonaQueueMode.values.firstWhere(
          (m) => m.name == modeName,
          orElse: () => SonaQueueMode.normalLoop,
        );
        switch (mode) {
          case SonaQueueMode.normalLoop:
            repeatMode.value = SonaRepeatMode.all;
            shuffle.value = false;
          case SonaQueueMode.shuffleLoop:
            repeatMode.value = SonaRepeatMode.all;
            shuffle.value = true;
          case SonaQueueMode.repeatOne:
            repeatMode.value = SonaRepeatMode.one;
          case SonaQueueMode.repeatOff:
            repeatMode.value = SonaRepeatMode.off;
        }
      }
      queueMode.value = SonaQueueMode.fromFlags(repeatMode.value, shuffle.value);

      // Restore queue (prefer v2 preserving queueItemIds & duplicates; fall back to legacy ids)
      final byId = {for (final t in allTracks) t.id: t};
      List<QueueItem> decodeQueueV2(String? raw) {
        if (raw == null || raw.isEmpty) return const [];
        try {
          final decoded = jsonDecode(raw);
          if (decoded is! List) return const [];
          final out = <QueueItem>[];
          for (final entry in decoded) {
            if (entry is List && entry.length >= 2) {
              final qId = entry[0]?.toString() ?? '';
              final tId = entry[1]?.toString() ?? '';
              final track = byId[tId];
              if (track != null) {
                final seqMatch = RegExp(r'^qi_(\d+)$').firstMatch(qId);
                if (seqMatch != null) {
                  final parsedSeq = int.tryParse(seqMatch.group(1)!) ?? 0;
                  if (parsedSeq > _queueItemSeq) _queueItemSeq = parsedSeq;
                }
                out.add(_newQueueItem(track, id: qId.isNotEmpty ? qId : null));
              }
            }
          }
          return out;
        } catch (_) {
          return const [];
        }
      }

      var restoredItems = decodeQueueV2(settings['audio_queue_v2']);
      if (restoredItems.isEmpty) {
        final queueJson = settings['audio_queue_ids'];
        if (queueJson != null && queueJson.isNotEmpty) {
          try {
            final decoded = jsonDecode(queueJson);
            if (decoded is List && decoded.isNotEmpty) {
              final list = <QueueItem>[];
              for (final rawId in decoded) {
                final track = byId[rawId.toString()];
                if (track != null) list.add(_newQueueItem(track));
              }
              restoredItems = list;
            }
          } catch (_) {}
        }
      }

      if (restoredItems.isNotEmpty) {
        final savedOrig = decodeQueueV2(settings['audio_original_queue_v2']);
        final savedIdx = int.tryParse(settings['audio_queue_index'] ?? '') ?? 0;
        final idx = savedIdx.clamp(0, restoredItems.length - 1);
        final posMs = int.tryParse(settings['audio_position_ms'] ?? '') ?? 0;
        final item = restoredItems[idx];
        final track = item.track;
        _originalQueueItems = List<QueueItem>.unmodifiable(
          savedOrig.isNotEmpty ? savedOrig : restoredItems,
        );
        queueItems.value = List<QueueItem>.unmodifiable(restoredItems);
        currentIndex.value = idx;
        _currentQueueItemId = item.queueItemId;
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

      _applyAudioFilters();
    } finally {
      _isRestoring = false;
    }
    _emitQueueState(persist: false, updatePreResolve: true);
    _notifyMetadataChanged();
  }

  List<QueueItem> _fisherYatesShuffleItems(
    List<QueueItem> source, {
    String? pinItemId,
    String? pinTrackId,
    String? avoidFirstTrackId,
    String? avoidFirstItemId,
  }) {
    if (source.length <= 1) return List<QueueItem>.from(source);
    final list = List<QueueItem>.from(source);
    QueueItem? pinned;
    if (pinItemId != null) {
      final idx = list.indexWhere((e) => e.queueItemId == pinItemId);
      if (idx >= 0) pinned = list.removeAt(idx);
    } else if (pinTrackId != null) {
      final idx = list.indexWhere((e) => e.track.id == pinTrackId);
      if (idx >= 0) pinned = list.removeAt(idx);
    }
    for (var i = list.length - 1; i > 0; i--) {
      final j = _rng.nextInt(i + 1);
      final tmp = list[i];
      list[i] = list[j];
      list[j] = tmp;
    }
    if (pinned != null) {
      list.insert(0, pinned);
    } else if (avoidFirstTrackId != null || avoidFirstItemId != null) {
      final first = list.first;
      final violatesTrack = avoidFirstTrackId != null && first.track.id == avoidFirstTrackId;
      final violatesItem = avoidFirstItemId != null && first.queueItemId == avoidFirstItemId;
      if (violatesTrack || violatesItem) {
        final swapIdx = list.indexWhere(
          (e) =>
              (avoidFirstTrackId == null || e.track.id != avoidFirstTrackId) &&
              (avoidFirstItemId == null || e.queueItemId != avoidFirstItemId),
        );
        if (swapIdx > 0) {
          final tmp = list[0];
          list[0] = list[swapIdx];
          list[swapIdx] = tmp;
        } else if (avoidFirstItemId != null) {
          final fallbackIdx = list.indexWhere((e) => e.queueItemId != avoidFirstItemId);
          if (fallbackIdx > 0) {
            final tmp = list[0];
            list[0] = list[fallbackIdx];
            list[fallbackIdx] = tmp;
          }
        }
      }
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
        unawaited(platform.setProperty('volume-max', '200'));
        unawaited(platform.setProperty('network-timeout', '8'));
        unawaited(platform.setProperty('hls-bitrate', 'max'));
        if (Platform.isAndroid) {
          // Verify TLS certificates using a combined PEM bundle built from Android
          // system trust store (`/system/etc/security/cacerts`). Fall back to disabling
          // verification only if system certs are unreadable (logged explicitly).
          final caFile = _ensureAndroidCaBundle();
          if (caFile != null) {
            unawaited(platform.setProperty('tls-ca-file', caFile));
            unawaited(platform.setProperty('tls-verify', 'yes'));
          } else {
            debugPrint('SonaAudioEngine: Android CA bundle unavailable; TLS verify disabled');
            unawaited(platform.setProperty('tls-verify', 'no'));
          }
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

      unawaited(player.setVolume(_effectiveVolumePercent));

      _subs.add(player.stream.audioParams.listen((params) {
        final sr = params.sampleRate;
        if (sr != null && sr >= 8000 && sr != _activeStreamSampleRate) {
          _activeStreamSampleRate = sr;
          if (_lastAppliedAf.isNotEmpty) {
            _applyAudioFiltersNow();
          }
        }
      }));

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
        unawaited(_handlePlayerError(msg));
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
      initialVolumePercent: _effectiveVolumePercent,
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
      onSampleRateChanged: (sr) {
        if (sr >= 8000 && sr != _activeStreamSampleRate) {
          _activeStreamSampleRate = sr;
          if (_lastAppliedAf.isNotEmpty) {
            _applyAudioFiltersNow();
          }
        }
      },
      onCompleted: () {
        unawaited(_handleTrackCompleted());
      },
      onError: (msg) {
        unawaited(_handlePlayerError(msg));
      },
    );
    if (backend != null) {
      _mpvIpc = backend;
      await backend.setProperty('volume-max', 200);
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

  @visibleForTesting
  Future<void> triggerTrackCompletedForTest() => _handleTrackCompleted();

  Future<void> _restartCurrentTrackInPlace() async {
    _lastKnownPosition = Duration.zero;
    progress.value = PlaybackProgress(position: Duration.zero, duration: _lastKnownDuration);
    final cur = currentTrack.value;
    final hasLocalOrCached = cur?.playableLocalUri != null &&
        cur!.playableLocalUri!.isNotEmpty &&
        File(cur.playableLocalUri!).existsSync();
    if (_hasOpenedCurrentInPlayer || (!_enableNativePlayer && cur != null)) {
      await seek(Duration.zero);
      await _player?.play();
      await _mpvIpc?.play();
      isPlaying.value = true;
      lastPlaybackInteractionAt = DateTime.now();
      _syncProgressTimer();
      _notifyMetadataChanged();
      return;
    }
    if (cur != null && hasLocalOrCached) {
      await playTrack(
        cur,
        queueIndex: currentIndex.value >= 0 ? currentIndex.value : null,
        initialPosition: Duration.zero,
      );
      return;
    }
    if (cur != null) {
      await playTrack(
        cur,
        queueIndex: currentIndex.value >= 0 ? currentIndex.value : null,
        initialPosition: Duration.zero,
      );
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

    if (sleepTimer.value.endOfTrack || _sleepTimerTriggered) {
      _sleepTimerTriggered = false;
      sleepTimer.value = const SleepTimerState();
      await pause();
      return;
    }
    if (repeatMode.value == SonaRepeatMode.one) {
      await _restartCurrentTrackInPlace();
      return;
    }
    await _advanceNext(userInitiated: false);
  }

  /// Returns the next track that would play after the current track under active mode,
  /// or `null` if queue ends in Repeat Off mode or has < 2 tracks.
  SonaTrack? peekNextTrack() {
    final items = queueItems.value;
    if (items.isEmpty) return null;
    if (repeatMode.value == SonaRepeatMode.one) return null;
    final nextIdx = currentIndex.value + 1;
    if (nextIdx < items.length) {
      return items[nextIdx].track;
    }
    if (repeatMode.value == SonaRepeatMode.off || items.length == 1) return null;
    if (shuffle.value) return null; // Next round will be reshuffled at wrap boundary.
    return items.first.track;
  }

  void _schedulePreResolveNext() {
    if (!_enablePreResolve || _isRestoring) return;
    _preResolveTimer?.cancel();
    _preResolveTimer = Timer(const Duration(milliseconds: 250), () {
      unawaited(_runPreResolveNext());
    });
  }

  Future<void> _runPreResolveNext() async {
    final candidate = peekNextTrack();
    if (candidate == null) return;
    final localUri = candidate.playableLocalUri;
    if (localUri != null && localUri.isNotEmpty && File(localUri).existsSync()) {
      return;
    }
    final SonaTrack resolveTarget = (candidate.sourceType == TrackSourceType.local &&
            !candidate.cloudSynced &&
            candidate.matchedOnlineId != null &&
            candidate.matchedOnlineId!.isNotEmpty)
        ? SonaTrack(
            id: candidate.matchedOnlineId!,
            sourceType: TrackSourceType.online,
            title: candidate.title,
            artist: candidate.artist,
            album: candidate.album,
            durationMs: candidate.durationMs,
            format: candidate.format,
            artworkUrl: candidate.artworkUrl,
          )
        : candidate;
    if (candidate.sourceType == TrackSourceType.local &&
        !candidate.cloudSynced &&
        resolveTarget.sourceType == TrackSourceType.local) {
      return;
    }
    final q = streamingQuality.value;
    if (_preResolvedTrackId == candidate.id &&
        _preResolvedQuality == q &&
        _preResolvedStream != null &&
        _preResolvedAt != null &&
        DateTime.now().difference(_preResolvedAt!) < _preResolveTtl) {
      return;
    }
    try {
      final ResolvedStream? resolved;
      if (candidate.cloudSynced && onResolveCloudStream != null) {
        resolved = await onResolveCloudStream!(candidate);
      } else {
        resolved = await musicSource.resolveStream(resolveTarget, q);
      }
      if (resolved != null && resolved.url.isNotEmpty && peekNextTrack()?.id == candidate.id) {
        _preResolvedTrackId = candidate.id;
        _preResolvedQuality = q;
        _preResolvedStream = resolved;
        _preResolvedAt = DateTime.now();
      }
    } catch (_) {}
  }

  ResolvedStream? _takePreResolvedStream(SonaTrack track, StreamingQuality quality) {
    if (_preResolvedTrackId == track.id &&
        _preResolvedQuality == quality &&
        _preResolvedStream != null &&
        _preResolvedAt != null &&
        DateTime.now().difference(_preResolvedAt!) < _preResolveTtl) {
      final hit = _preResolvedStream;
      _preResolvedTrackId = null;
      _preResolvedQuality = null;
      _preResolvedStream = null;
      _preResolvedAt = null;
      return hit;
    }
    return null;
  }

  void _clearPreResolvedStream() {
    _preResolvedTrackId = null;
    _preResolvedQuality = null;
    _preResolvedStream = null;
    _preResolvedAt = null;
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
          final resolveTarget = (track.sourceType == TrackSourceType.local &&
                  track.matchedOnlineId != null &&
                  track.matchedOnlineId!.isNotEmpty)
              ? SonaTrack(
                  id: track.matchedOnlineId!,
                  sourceType: TrackSourceType.online,
                  title: track.title,
                  artist: track.artist,
                  album: track.album,
                  durationMs: track.durationMs,
                  format: track.format,
                  artworkUrl: track.artworkUrl,
                )
              : track;
          musicSource.invalidateStreamCache(resolveTarget, failedRoute: failedRoute);
          resolved = await musicSource.resolveStream(
            resolveTarget,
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

    await _handleTerminalPlaybackFailure(rawMsg, reqSeq: _playRequestSeq);
  }

  Future<void> _handleTerminalPlaybackFailure(String rawMsg, {required int reqSeq}) async {
    if (reqSeq != _playRequestSeq) return;
    _consecutiveFailures++;
    final items = queueItems.value;
    final canAutoSkip = items.length > 1 && _consecutiveFailures < items.length;
    if (canAutoSkip) {
      final nextIdx = currentIndex.value + 1;
      if (nextIdx < items.length || repeatMode.value != SonaRepeatMode.off) {
        StreamDiagnosticsLog.instance.record(
          event: 'circuit_breaker_skip',
          track: currentTrack.value?.title,
          detail: 'consecutiveFailures=$_consecutiveFailures/${items.length} err=$rawMsg',
        );
        await _advanceNext(userInitiated: false, fromErrorRecovery: true);
        return;
      }
    }

    isPlaying.value = false;
    isBuffering.value = false;
    _hasOpenedCurrentInPlayer = false;
    _syncProgressTimer();
    debugPrint('SonaAudioEngine terminal playback failure: $rawMsg');
    final userMsg = items.length > 1 && _consecutiveFailures >= items.length
        ? kAllQueueTracksUnavailableMessage
        : sanitizePlaybackError(rawMsg);
    onPlaybackError?.call(userMsg);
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
    bool fromErrorRecovery = false,
  }) async {
    final reqSeq = ++_playRequestSeq;
    _failedStreamRoutes.clear();
    _isRetryingStream = false;
    _currentStreamRouteName = null;
    _sleepTimerTriggered = false;
    if (!fromErrorRecovery) {
      _consecutiveFailures = 0;
    }

    if (replaceQueue != null) {
      final rawItems = replaceQueue.map((t) => _newQueueItem(t)).toList(growable: true);
      final foundIdx = (queueIndex != null && queueIndex >= 0 && queueIndex < rawItems.length)
          ? queueIndex
          : rawItems.indexWhere((e) => e.track.id == track.id);
      final QueueItem targetItem;
      final int targetOrigIdx;
      if (foundIdx >= 0) {
        targetItem = rawItems[foundIdx];
        targetOrigIdx = foundIdx;
      } else {
        targetItem = _newQueueItem(track);
        rawItems.insert(0, targetItem);
        targetOrigIdx = 0;
      }
      final builtItems = List<QueueItem>.unmodifiable(rawItems);
      _originalQueueItems = builtItems;
      if (shuffle.value && builtItems.length > 1) {
        final shuffled = _fisherYatesShuffleItems(
          builtItems,
          pinItemId: targetItem.queueItemId,
        );
        queueItems.value = List<QueueItem>.unmodifiable(shuffled);
        currentIndex.value = 0;
      } else {
        queueItems.value = builtItems;
        currentIndex.value = targetOrigIdx;
      }
      _emitQueueState(persist: false, updatePreResolve: false, markTracksDirty: true);
    } else if (queueItems.value.isEmpty) {
      final item = _newQueueItem(track);
      _originalQueueItems = List<QueueItem>.unmodifiable([item]);
      queueItems.value = List<QueueItem>.unmodifiable([item]);
      currentIndex.value = 0;
      _emitQueueState(persist: false, updatePreResolve: false, markTracksDirty: true);
    } else {
      final currentList = queueItems.value;
      final existingIdx = queueIndex != null && queueIndex >= 0 && queueIndex < currentList.length
          ? queueIndex
          : currentList.indexWhere((e) => e.track.id == track.id);
      if (existingIdx >= 0) {
        currentIndex.value = existingIdx;
        _emitQueueState(persist: false, updatePreResolve: false);
      } else {
        final newItem = _newQueueItem(track);
        final nextItems = List<QueueItem>.from(currentList)..add(newItem);
        queueItems.value = List<QueueItem>.unmodifiable(nextItems);
        _originalQueueItems = List<QueueItem>.unmodifiable([..._originalQueueItems, newItem]);
        currentIndex.value = nextItems.length - 1;
        _emitQueueState(persist: false, updatePreResolve: false, markTracksDirty: true);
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
      final cached = _takePreResolvedStream(track, streamingQuality.value);
      if (cached != null) {
        resolvedOnline = cached;
        targetUri = cached.url;
        streamHeaders = cached.headers;
        _currentStreamRouteName = cached.routeName;
      } else {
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
      }
    } else {
      final cached = _takePreResolvedStream(track, streamingQuality.value);
      if (cached != null) {
        resolvedOnline = cached;
        targetUri = cached.url;
        streamHeaders = cached.headers;
        _currentStreamRouteName = cached.routeName;
        effectiveTrack = track.copyWith(
          format: cached.codec,
          bitrateKbps: cached.bitrateKbps ?? track.bitrateKbps,
          sampleRate: cached.sampleRate ?? track.sampleRate,
        );
        currentTrack.value = effectiveTrack;
        onTrackMetadataResolved?.call(effectiveTrack);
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
      StreamDiagnosticsLog.instance.record(
        event: 'resolve_failed',
        track: track.title,
        elapsedMs: resolveSw.elapsedMilliseconds,
        detail: 'all_sources_unavailable',
      );
      debugPrint('SonaAudioEngine: all stream sources failed for "${track.title}" (${track.id})');
      await _handleTerminalPlaybackFailure(kGenericPlaybackErrorMessage, reqSeq: reqSeq);
      return;
    }

    if (resolvedOnline != null && _enableNativePlayer) {
      final proxyTrack = (track.sourceType == TrackSourceType.local &&
              !track.cloudSynced &&
              effectiveTrack.matchedOnlineId != null &&
              effectiveTrack.matchedOnlineId!.isNotEmpty)
          ? SonaTrack(
              id: effectiveTrack.matchedOnlineId!,
              sourceType: TrackSourceType.online,
              title: effectiveTrack.title,
              artist: effectiveTrack.artist,
              album: effectiveTrack.album,
              durationMs: effectiveTrack.durationMs,
              format: effectiveTrack.format,
              artworkUrl: effectiveTrack.artworkUrl,
            )
          : track;
      targetUri = await _prepareProxyUriIfOnline(proxyTrack, resolvedOnline);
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

    _consecutiveFailures = 0;
    _syncProgressTimer();
    _schedulePreResolveNext();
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

  @visibleForTesting
  Future<void> handlePlayerErrorForTest(String rawMsg) => _handlePlayerError(rawMsg);

  Future<void> _handlePlayerError(String rawMsg) async {
    final msg = rawMsg.trim();
    if (msg.isEmpty) return;
    if (isAudioFilterError(msg)) {
      debugPrint('SonaAudioEngine non-fatal audio filter error (rolling back af): $msg');
      StreamDiagnosticsLog.instance.record(
        event: 'audio_filter_error',
        track: currentTrack.value?.title,
        route: _currentStreamRouteName,
        detail: msg,
      );
      _clearAfSafely();
      return;
    }
    debugPrint('SonaAudioEngine playback error: $msg');
    StreamDiagnosticsLog.instance.record(
      event: 'mpv_error',
      track: currentTrack.value?.title,
      route: _currentStreamRouteName,
      detail: msg,
    );
    await _handlePlaybackFailure(msg);
  }

  void _clearAfSafely() {
    _eqApplyDebounceTimer?.cancel();
    _eqApplyDebounceTimer = null;
    _lastAppliedAf = '';
    debugLastAfValue = '';
    try {
      final platform = _player?.platform;
      if (platform is NativePlayer) {
        unawaited(platform.setProperty('af', '').catchError((_) {}));
      } else if (_mpvIpc != null) {
        unawaited(_mpvIpc!.setProperty('af', '').catchError((_) {}));
      }
    } catch (_) {}
  }

  Future<bool> _crossfadeOpen(
    Player player,
    String uri,
    int reqSeq, {
    Map<String, String> headers = const {},
  }) async {
    final targetVol = _effectiveVolumePercent;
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
    _sleepTimerTriggered = false;
    if (currentTrack.value == null && queueItems.value.isNotEmpty) {
      await playTrack(queueItems.value.first.track, queueIndex: 0);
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

  Future<void> next() => _advanceNext(userInitiated: true);

  Future<void> _advanceNext({
    required bool userInitiated,
    bool fromErrorRecovery = false,
  }) async {
    final items = queueItems.value;
    if (items.isEmpty) return;
    if (items.length == 1) {
      if (repeatMode.value == SonaRepeatMode.off) {
        await pause();
        return;
      }
      await _restartCurrentTrackInPlace();
      return;
    }

    var nextIdx = currentIndex.value + 1;
    if (nextIdx >= items.length) {
      if (repeatMode.value == SonaRepeatMode.off) {
        await pause();
        return;
      }
      if (shuffle.value) {
        final lastItem = currentIndex.value >= 0 && currentIndex.value < items.length
            ? items[currentIndex.value]
            : items.last;
        final reshuffled = _fisherYatesShuffleItems(
          items,
          avoidFirstTrackId: lastItem.track.id,
          avoidFirstItemId: lastItem.queueItemId,
        );
        queueItems.value = List<QueueItem>.unmodifiable(reshuffled);
        currentIndex.value = 0;
        _emitQueueState(persist: false, updatePreResolve: false);
        await playTrack(
          reshuffled.first.track,
          queueIndex: 0,
          fromErrorRecovery: fromErrorRecovery,
        );
        return;
      }
      nextIdx = 0;
    }
    await playTrack(
      items[nextIdx].track,
      queueIndex: nextIdx,
      fromErrorRecovery: fromErrorRecovery,
    );
  }

  Future<void> previous() async {
    if (_lastKnownPosition > const Duration(seconds: 3)) {
      await seek(Duration.zero);
      return;
    }
    final items = queueItems.value;
    if (items.isEmpty) return;
    if (items.length == 1) {
      await _restartCurrentTrackInPlace();
      return;
    }
    var prevIdx = currentIndex.value - 1;
    if (prevIdx < 0) {
      if (repeatMode.value == SonaRepeatMode.off) {
        await seek(Duration.zero);
        return;
      }
      prevIdx = items.length - 1;
    }
    await playTrack(items[prevIdx].track, queueIndex: prevIdx);
  }

  Future<void> jumpToIndex(int index) async {
    final items = queueItems.value;
    if (index < 0 || index >= items.length) return;
    if (index == currentIndex.value) {
      await togglePlayPause();
      return;
    }
    await playTrack(items[index].track, queueIndex: index);
  }

  Future<void> setVolume(double value, {bool persist = true}) async {
    final clamped = value.clamp(0.0, 1.0);
    if (clamped > 0.01) {
      _volumeBeforeMute = clamped;
    }
    volume.value = clamped;
    await _applyEffectiveVolume();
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
    _applyShuffleOrder(enabled);
    _clearPreResolvedStream();
    _emitQueueState(persist: true, updatePreResolve: true);
    _notifyMetadataChanged();
  }

  void _applyShuffleOrder(bool enabled) {
    shuffle.value = enabled;
    final items = queueItems.value;
    final activeItemId = _currentQueueItemId;
    final activeTrackId = currentTrack.value?.id;
    if (enabled) {
      if (_originalQueueItems.isEmpty && items.isNotEmpty) {
        _originalQueueItems = List<QueueItem>.unmodifiable(items);
      }
      if (items.length > 1) {
        final shuffled = _fisherYatesShuffleItems(
          items,
          pinItemId: activeItemId,
          pinTrackId: activeTrackId,
        );
        queueItems.value = List<QueueItem>.unmodifiable(shuffled);
        currentIndex.value = activeItemId != null
            ? shuffled.indexWhere((e) => e.queueItemId == activeItemId)
            : (activeTrackId != null
                ? shuffled.indexWhere((e) => e.track.id == activeTrackId)
                : 0);
      }
    } else {
      if (_originalQueueItems.isNotEmpty) {
        queueItems.value = List<QueueItem>.unmodifiable(_originalQueueItems);
        final restoredIdx = activeItemId != null
            ? _originalQueueItems.indexWhere((e) => e.queueItemId == activeItemId)
            : -1;
        currentIndex.value = restoredIdx >= 0
            ? restoredIdx
            : (activeTrackId != null
                ? _originalQueueItems.indexWhere((e) => e.track.id == activeTrackId)
                : (queueItems.value.isNotEmpty ? 0 : -1));
      }
    }
  }

  void setRepeatMode(SonaRepeatMode mode) {
    if (repeatMode.value == mode) return;
    repeatMode.value = mode;
    _clearPreResolvedStream();
    _emitQueueState(persist: true, updatePreResolve: true);
    _notifyMetadataChanged();
  }

  void cycleRepeatMode() {
    setRepeatMode(switch (repeatMode.value) {
      SonaRepeatMode.all => SonaRepeatMode.one,
      SonaRepeatMode.one => SonaRepeatMode.off,
      SonaRepeatMode.off => SonaRepeatMode.all,
    });
  }

  void setQueueMode(SonaQueueMode mode) {
    switch (mode) {
      case SonaQueueMode.normalLoop:
        repeatMode.value = SonaRepeatMode.all;
        if (shuffle.value) {
          setShuffle(false);
          return;
        }
      case SonaQueueMode.shuffleLoop:
        repeatMode.value = SonaRepeatMode.all;
        if (!shuffle.value) {
          setShuffle(true);
          return;
        }
      case SonaQueueMode.repeatOne:
        repeatMode.value = SonaRepeatMode.one;
      case SonaQueueMode.repeatOff:
        repeatMode.value = SonaRepeatMode.off;
    }
    _clearPreResolvedStream();
    _emitQueueState(persist: true, updatePreResolve: true);
    _notifyMetadataChanged();
  }

  void cycleQueueMode() {
    setQueueMode(switch (queueMode.value) {
      SonaQueueMode.normalLoop => SonaQueueMode.shuffleLoop,
      SonaQueueMode.shuffleLoop => SonaQueueMode.repeatOne,
      SonaQueueMode.repeatOne => SonaQueueMode.repeatOff,
      SonaQueueMode.repeatOff => SonaQueueMode.normalLoop,
    });
  }

  int _recomputeCurrentIndex(List<QueueItem> list, String? activeItemId, int fallback) {
    if (list.isEmpty) return -1;
    if (activeItemId != null) {
      final found = list.indexWhere((e) => e.queueItemId == activeItemId);
      if (found >= 0) return found;
    }
    return fallback.clamp(0, list.length - 1);
  }

  void _syncOriginalWithEdit(void Function(List<QueueItem> orig) mutate) {
    if (!shuffle.value) {
      _originalQueueItems = List<QueueItem>.unmodifiable(queueItems.value);
      return;
    }
    final nextOrig = List<QueueItem>.from(_originalQueueItems);
    mutate(nextOrig);
    _originalQueueItems = List<QueueItem>.unmodifiable(nextOrig);
  }

  void addToQueue(SonaTrack track) => addToEnd([track]);

  void addToEnd(List<SonaTrack> tracks) {
    if (tracks.isEmpty) return;
    final newItems = tracks.map((t) => _newQueueItem(t)).toList(growable: false);
    final next = List<QueueItem>.from(queueItems.value)..addAll(newItems);
    queueItems.value = List<QueueItem>.unmodifiable(next);
    if (currentIndex.value < 0 && next.isNotEmpty) {
      currentIndex.value = 0;
    }
    _syncOriginalWithEdit((orig) => orig.addAll(newItems));
    _emitQueueState(persist: true, updatePreResolve: true, markTracksDirty: true);
    _notifyMetadataChanged();
  }

  void addNext(List<SonaTrack> tracks) {
    if (tracks.isEmpty) return;
    final newItems = tracks
        .map((t) => _newQueueItem(t, isManualPriority: true))
        .toList(growable: false);
    final next = List<QueueItem>.from(queueItems.value);
    final insertAt = (currentIndex.value >= 0 && currentIndex.value < next.length)
        ? currentIndex.value + 1
        : next.length;
    next.insertAll(insertAt, newItems);
    queueItems.value = List<QueueItem>.unmodifiable(next);
    if (currentIndex.value < 0) currentIndex.value = 0;
    _syncOriginalWithEdit((orig) {
      final origInsertAt = _currentQueueItemId != null
          ? orig.indexWhere((e) => e.queueItemId == _currentQueueItemId)
          : -1;
      if (origInsertAt >= 0) {
        orig.insertAll(origInsertAt + 1, newItems);
      } else {
        orig.addAll(newItems);
      }
    });
    _clearPreResolvedStream();
    _emitQueueState(persist: true, updatePreResolve: true, markTracksDirty: true);
    _notifyMetadataChanged();
  }

  void reorderQueue(int oldIndex, int newIndex) {
    final list = List<QueueItem>.from(queueItems.value);
    if (oldIndex < 0 || oldIndex >= list.length) return;
    var target = newIndex;
    if (target > oldIndex) target -= 1;
    target = target.clamp(0, list.length - 1);
    if (oldIndex == target) return;

    final activeId = _currentQueueItemId;
    final item = list.removeAt(oldIndex);
    list.insert(target, item);
    queueItems.value = List<QueueItem>.unmodifiable(list);
    if (!shuffle.value) {
      _originalQueueItems = List<QueueItem>.unmodifiable(list);
    }
    currentIndex.value = _recomputeCurrentIndex(list, activeId, currentIndex.value);
    _clearPreResolvedStream();
    _emitQueueState(persist: true, updatePreResolve: true);
    _notifyMetadataChanged();
  }

  void moveToNext(int index) {
    final list = queueItems.value;
    if (index < 0 || index >= list.length) return;
    if (index == currentIndex.value) return;
    final target = currentIndex.value >= 0
        ? (index < currentIndex.value ? currentIndex.value : currentIndex.value + 1)
        : 0;
    if (target == index) return;
    final adjustedNewIndex = target > index ? target + 1 : target;
    reorderQueue(index, adjustedNewIndex);
  }

  void moveManyToNext(Set<int> indices) {
    final list = List<QueueItem>.from(queueItems.value);
    if (list.isEmpty || indices.isEmpty) return;
    final validSorted = indices.where((i) => i >= 0 && i < list.length).toList()..sort();
    if (validSorted.isEmpty) return;
    final activeId = _currentQueueItemId;
    final curIdx = currentIndex.value;

    final moving = <QueueItem>[];
    final movingIds = <String>{};
    for (final i in validSorted) {
      if (i == curIdx) continue;
      moving.add(list[i].copyWith(isManualPriority: true));
      movingIds.add(list[i].queueItemId);
    }
    if (moving.isEmpty) return;

    final remaining = list.where((e) => !movingIds.contains(e.queueItemId)).toList();
    final newCurIdx = activeId != null
        ? remaining.indexWhere((e) => e.queueItemId == activeId)
        : -1;
    final insertAt = newCurIdx >= 0 ? newCurIdx + 1 : 0;
    remaining.insertAll(insertAt, moving);

    queueItems.value = List<QueueItem>.unmodifiable(remaining);
    if (!shuffle.value) {
      _originalQueueItems = List<QueueItem>.unmodifiable(remaining);
    }
    currentIndex.value = _recomputeCurrentIndex(remaining, activeId, newCurIdx);
    _clearPreResolvedStream();
    _emitQueueState(persist: true, updatePreResolve: true);
    _notifyMetadataChanged();
  }

  void moveUp(int index) {
    if (index <= 0 || index >= queueItems.value.length) return;
    reorderQueue(index, index - 1);
  }

  void moveDown(int index) {
    if (index < 0 || index >= queueItems.value.length - 1) return;
    reorderQueue(index, index + 2);
  }

  QueueRemovalSnapshot _captureSnapshot() {
    return QueueRemovalSnapshot(
      items: queueItems.value,
      originalItems: _originalQueueItems,
      currentIndex: currentIndex.value,
      currentItemId: _currentQueueItemId,
      currentTrack: currentTrack.value,
      wasPlaying: isPlaying.value,
      position: _lastKnownPosition,
    );
  }

  QueueRemovalSnapshot? removeAt(int index) => removeMany({index});

  QueueRemovalSnapshot? removeMany(Set<int> indices) {
    final list = queueItems.value;
    if (list.isEmpty || indices.isEmpty) return null;
    final valid = indices.where((i) => i >= 0 && i < list.length).toSet();
    if (valid.isEmpty) return null;

    final snapshot = _captureSnapshot();
    final activeId = _currentQueueItemId;
    final oldCurIdx = currentIndex.value;
    final removedIds = {for (final i in valid) list[i].queueItemId};
    final removedActive = oldCurIdx >= 0 && valid.contains(oldCurIdx);
    final wasPlaying = isPlaying.value;

    final nextList = list.where((e) => !removedIds.contains(e.queueItemId)).toList(growable: false);
    queueItems.value = List<QueueItem>.unmodifiable(nextList);
    _syncOriginalWithEdit((orig) => orig.removeWhere((e) => removedIds.contains(e.queueItemId)));

    if (nextList.isEmpty) {
      currentIndex.value = -1;
      currentTrack.value = null;
      _hasOpenedCurrentInPlayer = false;
      _clearPreResolvedStream();
      unawaited(pause());
      _emitQueueState(persist: true, updatePreResolve: false);
      _notifyMetadataChanged();
      return snapshot;
    }

    if (removedActive) {
      final nextIdx = oldCurIdx < nextList.length
          ? oldCurIdx
          : (repeatMode.value != SonaRepeatMode.off ? 0 : nextList.length - 1);
      currentIndex.value = nextIdx;
      _clearPreResolvedStream();
      _emitQueueState(persist: true, updatePreResolve: true);
      if (wasPlaying) {
        unawaited(playTrack(nextList[nextIdx].track, queueIndex: nextIdx));
      } else {
        final t = nextList[nextIdx].track;
        currentTrack.value = t;
        _lastKnownPosition = Duration.zero;
        _lastKnownDuration = Duration(milliseconds: t.durationMs);
        currentDuration.value = _lastKnownDuration;
        progress.value = PlaybackProgress(position: Duration.zero, duration: _lastKnownDuration);
        _hasOpenedCurrentInPlayer = false;
        _notifyMetadataChanged();
      }
      return snapshot;
    }

    currentIndex.value = _recomputeCurrentIndex(nextList, activeId, oldCurIdx);
    _clearPreResolvedStream();
    _emitQueueState(persist: true, updatePreResolve: true);
    _notifyMetadataChanged();
    return snapshot;
  }

  /// Removes duplicate tracks from the queue keeping the currently playing item
  /// and the first occurrence of every other track ID. Returns count removed.
  int removeDuplicates() {
    final list = queueItems.value;
    if (list.length <= 1) return 0;
    final activeId = _currentQueueItemId;
    final activeTrackId = (currentIndex.value >= 0 && currentIndex.value < list.length)
        ? list[currentIndex.value].track.id
        : null;

    final seen = <String>{};
    if (activeTrackId != null) {
      seen.add(activeTrackId);
    }

    final kept = <QueueItem>[];
    final keptIds = <String>{};
    var removed = 0;
    for (final item in list) {
      if (item.queueItemId == activeId) {
        kept.add(item);
        keptIds.add(item.queueItemId);
        continue;
      }
      if (seen.add(item.track.id)) {
        kept.add(item);
        keptIds.add(item.queueItemId);
      } else {
        removed++;
      }
    }
    if (removed == 0) return 0;

    queueItems.value = List<QueueItem>.unmodifiable(kept);
    _syncOriginalWithEdit((orig) => orig.removeWhere((e) => !keptIds.contains(e.queueItemId)));
    currentIndex.value = _recomputeCurrentIndex(kept, activeId, currentIndex.value);
    _clearPreResolvedStream();
    _emitQueueState(persist: true, updatePreResolve: true);
    _notifyMetadataChanged();
    return removed;
  }

  /// Shuffles only tracks strictly after [currentIndex], leaving current track untouched.
  void shuffleRemaining() {
    final list = queueItems.value;
    final curIdx = currentIndex.value;
    if (list.length - (curIdx + 1) <= 1) return;
    final head = curIdx >= 0 ? list.sublist(0, curIdx + 1) : <QueueItem>[];
    final tail = curIdx >= 0 ? list.sublist(curIdx + 1) : List<QueueItem>.from(list);
    final shuffledTail = _fisherYatesShuffleItems(tail);
    final next = <QueueItem>[...head, ...shuffledTail];
    queueItems.value = List<QueueItem>.unmodifiable(next);
    if (!shuffle.value) {
      _originalQueueItems = List<QueueItem>.unmodifiable(next);
    }
    _clearPreResolvedStream();
    _emitQueueState(persist: true, updatePreResolve: true);
    _notifyMetadataChanged();
  }

  QueueRemovalSnapshot? clearUpcoming() {
    final list = queueItems.value;
    final curIdx = currentIndex.value;
    if (curIdx < 0 || curIdx >= list.length - 1) return null;
    final snapshot = _captureSnapshot();
    final kept = list.sublist(0, curIdx + 1);
    final keptIds = kept.map((e) => e.queueItemId).toSet();
    queueItems.value = List<QueueItem>.unmodifiable(kept);
    _syncOriginalWithEdit((orig) => orig.removeWhere((e) => !keptIds.contains(e.queueItemId)));
    _clearPreResolvedStream();
    _emitQueueState(persist: true, updatePreResolve: true);
    _notifyMetadataChanged();
    return snapshot;
  }

  QueueRemovalSnapshot? clearQueue() {
    if (queueItems.value.isEmpty && currentTrack.value == null) return null;
    final snapshot = _captureSnapshot();
    queueItems.value = const [];
    _originalQueueItems = const [];
    currentIndex.value = -1;
    _currentQueueItemId = null;
    currentTrack.value = null;
    _lastKnownPosition = Duration.zero;
    _lastKnownDuration = Duration.zero;
    currentDuration.value = Duration.zero;
    progress.value = PlaybackProgress.zero;
    _hasOpenedCurrentInPlayer = false;
    _clearPreResolvedStream();
    unawaited(pause());
    _emitQueueState(persist: true, updatePreResolve: false);
    _notifyMetadataChanged();
    return snapshot;
  }

  Future<void> restoreSnapshot(QueueRemovalSnapshot snapshot) async {
    queueItems.value = List<QueueItem>.unmodifiable(snapshot.items);
    _originalQueueItems = List<QueueItem>.unmodifiable(snapshot.originalItems);
    currentIndex.value = snapshot.currentIndex;
    _currentQueueItemId = snapshot.currentItemId;
    currentTrack.value = snapshot.currentTrack;
    _lastKnownPosition = snapshot.position;
    if (snapshot.currentTrack != null) {
      _lastKnownDuration = Duration(milliseconds: snapshot.currentTrack!.durationMs);
      currentDuration.value = _lastKnownDuration;
      progress.value = PlaybackProgress(
        position: snapshot.position,
        duration: _lastKnownDuration,
      );
    }
    _hasOpenedCurrentInPlayer = false;
    _clearPreResolvedStream();
    _emitQueueState(persist: true, updatePreResolve: true);
    _notifyMetadataChanged();
    if (snapshot.wasPlaying && snapshot.currentTrack != null) {
      await playTrack(
        snapshot.currentTrack!,
        queueIndex: snapshot.currentIndex >= 0 ? snapshot.currentIndex : null,
        initialPosition: snapshot.position,
      );
    }
  }

  void setEqBand(int bandIndex, double gainDb, {bool immediate = false}) {
    if (bandIndex < 0 || bandIndex >= 10) return;
    final next = List<double>.from(eqGainsDb.value);
    next[bandIndex] = gainDb.clamp(-12.0, 12.0);
    eqGainsDb.value = List<double>.unmodifiable(next);
    activeEqPreset.value = 'Custom';
    _scheduleAudioFilters(immediate: immediate);
    _schedulePersist({
      'audio_eq_gains': jsonEncode(eqGainsDb.value),
      'audio_eq_preset': 'Custom',
    });
  }

  /// Immediately flushes any pending debounced EQ filter graph update (e.g. `onChangeEnd`).
  void commitEqFilters() {
    _eqApplyDebounceTimer?.cancel();
    _eqApplyDebounceTimer = null;
    _applyAudioFiltersNow();
  }

  void applyEqPreset(EqPreset preset) {
    eqGainsDb.value = List<double>.unmodifiable(preset.gainsDb);
    activeEqPreset.value = preset.name;
    _scheduleAudioFilters(immediate: true);
    _schedulePersist({
      'audio_eq_gains': jsonEncode(eqGainsDb.value),
      'audio_eq_preset': preset.name,
    });
  }

  /// Resets all 10 EQ bands AND Preamp back to 0 dB (`Flat`), clearing `af`.
  void resetEqualizer() {
    eqGainsDb.value = List<double>.unmodifiable(EqPreset.defaults.first.gainsDb);
    activeEqPreset.value = EqPreset.defaults.first.name;
    preampDb.value = 0.0;
    unawaited(_applyEffectiveVolume());
    _scheduleAudioFilters(immediate: true);
    _schedulePersist({
      'audio_eq_gains': jsonEncode(eqGainsDb.value),
      'audio_eq_preset': EqPreset.defaults.first.name,
      'audio_eq_preamp': '0.0',
    });
  }

  void setPreamp(double db) {
    preampDb.value = db.clamp(-12.0, 12.0);
    // Scalar volume-based preamp avoids rebuilding libmpv's lavfi graph (and works on Android!).
    unawaited(_applyEffectiveVolume());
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
    _sleepTimerTriggered = false;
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
        _sleepTimerTriggered = true;
        sleepTimer.value = const SleepTimerState();
        unawaited(pause());
      } else {
        sleepTimer.value = SleepTimerState(remaining: rem - const Duration(seconds: 1));
      }
    });
  }

  void _applyAudioFilters() => _scheduleAudioFilters(immediate: true);

  void _scheduleAudioFilters({bool immediate = false}) {
    _eqApplyDebounceTimer?.cancel();
    _eqApplyDebounceTimer = null;
    if (immediate) {
      _applyAudioFiltersNow();
      return;
    }
    _eqApplyDebounceTimer = Timer(_eqApplyDebounceDelay, () {
      _eqApplyDebounceTimer = null;
      _applyAudioFiltersNow();
    });
  }

  void _applyAudioFiltersNow() {
    unawaited(_applyEffectiveVolume());
    final afValue = buildEqualizerAfString(
      gainsDb: eqGainsDb.value,
      sampleRate: _activeStreamSampleRate,
    );
    _lastAppliedAf = afValue;
    debugLastAfValue = afValue;
    debugAfApplyCount++;
    try {
      final platform = _player?.platform;
      if (platform is NativePlayer) {
        unawaited(
          platform.setProperty('af', afValue).catchError((Object e) {
            debugPrint('SonaAudioEngine setProperty(af) error: $e');
            _clearAfSafely();
          }),
        );
      } else if (_mpvIpc != null) {
        unawaited(
          _mpvIpc!.setProperty('af', afValue).catchError((Object e) {
            debugPrint('SonaAudioEngine mpvIpc setProperty(af) error: $e');
            _clearAfSafely();
          }),
        );
      }
    } catch (e) {
      debugPrint('SonaAudioEngine apply af exception: $e');
      _clearAfSafely();
    }
  }

  Future<void> dispose() async {
    _pendingPersist['audio_position_ms'] = _lastKnownPosition.inMilliseconds.toString();
    await flushPersistence();
    lifecycle.isUiActive.removeListener(_onUiActiveChanged);
    _progressTimer?.cancel();
    _sleepTimer?.cancel();
    _persistDebounceTimer?.cancel();
    _preResolveTimer?.cancel();
    _eqApplyDebounceTimer?.cancel();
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
    queueMode.dispose();
    queueItems.dispose();
    queueState.dispose();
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
