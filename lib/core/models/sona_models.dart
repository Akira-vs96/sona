import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;

enum TrackSourceType { online, local }

enum SonaRepeatMode { off, all, one }

/// Unified high-level playback queue mode shown in player bars and queue header.
enum SonaQueueMode {
  normalLoop,
  shuffleLoop,
  repeatOne,
  repeatOff;

  String get label => switch (this) {
        SonaQueueMode.normalLoop => 'По порядку (повтор)',
        SonaQueueMode.shuffleLoop => 'Случайная',
        SonaQueueMode.repeatOne => 'Повтор трека',
        SonaQueueMode.repeatOff => 'Без повтора',
      };

  String get shortLabel => switch (this) {
        SonaQueueMode.normalLoop => 'По порядку',
        SonaQueueMode.shuffleLoop => 'Случайная',
        SonaQueueMode.repeatOne => 'Повтор трека',
        SonaQueueMode.repeatOff => 'Без повтора',
      };

  String get tooltip => switch (this) {
        SonaQueueMode.normalLoop => 'Обычная очередь с автоповтором круга',
        SonaQueueMode.shuffleLoop => 'Случайная очередь с автоперемешиванием',
        SonaQueueMode.repeatOne => 'Повтор текущего трека',
        SonaQueueMode.repeatOff => 'Остановить в конце очереди',
      };

  static SonaQueueMode fromFlags(SonaRepeatMode repeat, bool shuffle) {
    if (repeat == SonaRepeatMode.one) return SonaQueueMode.repeatOne;
    if (repeat == SonaRepeatMode.off) return SonaQueueMode.repeatOff;
    return shuffle ? SonaQueueMode.shuffleLoop : SonaQueueMode.normalLoop;
  }
}

/// Unique wrapper around a [SonaTrack] inside the playback queue so duplicate
/// tracks have stable, collision-free keys and independent positions.
class QueueItem {
  const QueueItem({
    required this.queueItemId,
    required this.track,
    this.isManualPriority = false,
  });

  final String queueItemId;
  final SonaTrack track;
  final bool isManualPriority;

  QueueItem copyWith({
    String? queueItemId,
    SonaTrack? track,
    bool? isManualPriority,
  }) {
    return QueueItem(
      queueItemId: queueItemId ?? this.queueItemId,
      track: track ?? this.track,
      isManualPriority: isManualPriority ?? this.isManualPriority,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is QueueItem &&
          queueItemId == other.queueItemId &&
          track == other.track &&
          isManualPriority == other.isManualPriority;

  @override
  int get hashCode => Object.hash(queueItemId, track, isManualPriority);
}

/// Immutable queue snapshot decoupled from playback position ticks so queue UI
/// never rebuilds while the track progress advances.
class QueueState {
  const QueueState({
    this.items = const [],
    this.currentIndex = -1,
    this.currentItemId,
    this.mode = SonaQueueMode.normalLoop,
    this.shuffle = false,
    this.repeatMode = SonaRepeatMode.all,
    this.totalDurationMs = 0,
  });

  final List<QueueItem> items;
  final int currentIndex;
  final String? currentItemId;
  final SonaQueueMode mode;
  final bool shuffle;
  final SonaRepeatMode repeatMode;
  final int totalDurationMs;

  int get length => items.length;
  bool get isEmpty => items.isEmpty;

  QueueItem? get currentItem =>
      (currentIndex >= 0 && currentIndex < items.length) ? items[currentIndex] : null;
}

/// Snapshot captured before destructive queue edits to allow instant Undo.
class QueueRemovalSnapshot {
  const QueueRemovalSnapshot({
    required this.items,
    required this.originalItems,
    required this.currentIndex,
    required this.currentItemId,
    required this.currentTrack,
    required this.wasPlaying,
    required this.position,
  });

  final List<QueueItem> items;
  final List<QueueItem> originalItems;
  final int currentIndex;
  final String? currentItemId;
  final SonaTrack? currentTrack;
  final bool wasPlaying;
  final Duration position;
}

enum StreamingQuality { flac, kbps320, kbps192 }

enum SourceFilter { all, online, offline, local }

enum SearchSourceFilter { all, youtubeMusic, youtubeVideos, soundcloud, audius, local }

enum SonaThemeMode { dark, light, system }

class SonaTrack {
  const SonaTrack({
    required this.id,
    required this.sourceType,
    required this.title,
    required this.artist,
    required this.album,
    required this.durationMs,
    required this.format,
    this.albumId,
    this.sampleRate,
    this.bitDepth,
    this.bitrateKbps,
    this.artworkUrl,
    this.localPath,
    this.cachedPath,
    this.isDownloaded = false,
    this.isFavorite = false,
    this.waveform = const [],
    this.fileSizeBytes = 0,
    this.addedAt,
    this.isVideoTrack = false,
    this.cloudSynced = false,
    this.cloudSha256,
    this.cloudSizeBytes = 0,
    this.cloudArtworkUrl,
    this.matchedOnlineId,
  });

  final String id;
  final TrackSourceType sourceType;
  final String title;
  final String artist;
  final String album;
  final int durationMs;
  final String format;
  final String? albumId;
  final int? sampleRate;
  final int? bitDepth;
  final int? bitrateKbps;
  final String? artworkUrl;
  final String? localPath;
  final String? cachedPath;
  final bool isDownloaded;
  final bool isFavorite;
  final List<double> waveform;
  final int fileSizeBytes;
  final DateTime? addedAt;
  final bool isVideoTrack;
  final bool cloudSynced;
  final String? cloudSha256;
  final int cloudSizeBytes;
  final String? cloudArtworkUrl;
  final String? matchedOnlineId;

  String get sourceTag {
    if (sourceType == TrackSourceType.local) return 'LOCAL';
    if (id.startsWith('sc_')) return 'SC';
    if (id.startsWith('au_')) return 'AU';
    if (id.startsWith('yt_')) return 'YT';
    return 'ONLINE';
  }

  bool get hasLocalFile => localPath != null && localPath!.isNotEmpty;

  bool get isOfflineAvailable =>
      hasLocalFile ||
      (isDownloaded && cachedPath != null && cachedPath!.isNotEmpty) ||
      (sourceType == TrackSourceType.local && !cloudSynced && isDownloaded);

  static bool isRemoteArtworkUrl(String? url) {
    if (url == null || url.isEmpty) return false;
    return url.startsWith('http://') || url.startsWith('https://');
  }

  static bool isLocalDiskPath(String? url) {
    if (url == null || url.isEmpty) return false;
    if (url.startsWith('file://') || url.startsWith('/')) return true;
    return RegExp(r'^[A-Za-z]:[\\/]').hasMatch(url);
  }

  /// Never leaks local disk paths (`/home/...`, `C:\...`, `/data/...`) over sync.
  static String? sanitizeRemoteArtworkUrl(String? url, {String? cloudArtworkUrl}) {
    if (isRemoteArtworkUrl(url)) return url;
    if (isRemoteArtworkUrl(cloudArtworkUrl)) return cloudArtworkUrl;
    return null;
  }

  static const int _maxLocalExistsCache = 2000;
  static final Map<String, bool> _localFileExistsCache = {};

  /// Clears cached `File.existsSync()` lookups (call after deleting/moving covers).
  static void invalidateLocalFileCache([String? path]) {
    if (path == null) {
      _localFileExistsCache.clear();
    } else {
      _localFileExistsCache.remove(path);
    }
  }

  static bool _localFileExistsCached(String path) {
    final cached = _localFileExistsCache[path];
    if (cached != null) return cached;
    final exists = File(path).existsSync();
    if (_localFileExistsCache.length >= _maxLocalExistsCache) {
      final firstKey = _localFileExistsCache.keys.first;
      _localFileExistsCache.remove(firstKey);
    }
    _localFileExistsCache[path] = exists;
    return exists;
  }

  String? get effectiveArtworkUrl {
    final art = artworkUrl;
    if (isRemoteArtworkUrl(art)) return art;
    if (art != null && art.isNotEmpty && isLocalDiskPath(art)) {
      final path = art.startsWith('file://') ? art.replaceFirst('file://', '') : art;
      if (_localFileExistsCached(path)) return art;
    }
    if (isRemoteArtworkUrl(cloudArtworkUrl)) return cloudArtworkUrl;
    return null;
  }

  String? get playableLocalUri => hasLocalFile ? localPath : cachedPath;

  String get formatBadge {
    final fmt = format.toUpperCase();
    if (sampleRate != null && sampleRate! > 0) {
      final khz = (sampleRate! / 1000.0).toStringAsFixed(sampleRate! % 1000 == 0 ? 0 : 1);
      return '$fmt ${khz}kHz';
    }
    if (bitrateKbps != null && bitrateKbps! > 0) {
      return '$fmt ${bitrateKbps}k';
    }
    return fmt;
  }

  String get audioPathSpec {
    final fmt = format.toUpperCase();
    final parts = <String>[fmt];
    if (bitDepth != null && bitDepth! > 0) {
      parts.add('$bitDepth-bit');
    }
    if (sampleRate != null && sampleRate! > 0) {
      final khz = (sampleRate! / 1000.0).toStringAsFixed(sampleRate! % 1000 == 0 ? 0 : 1);
      parts.add('$khz kHz');
    } else if (bitrateKbps != null && bitrateKbps! > 0) {
      parts.add('$bitrateKbps kbps');
    }
    return parts.join(' / ');
  }

  String get durationLabel {
    final totalSec = (durationMs / 1000).round();
    final m = totalSec ~/ 60;
    final s = totalSec % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  List<double> get effectiveWaveform {
    if (waveform.length >= 16) return waveform;
    return generateFallbackWaveform(id, 72);
  }

  SonaTrack copyWith({
    String? title,
    String? artist,
    String? album,
    String? albumId,
    int? durationMs,
    String? format,
    int? sampleRate,
    int? bitDepth,
    int? bitrateKbps,
    String? artworkUrl,
    String? localPath,
    String? cachedPath,
    bool clearCachedPath = false,
    bool? isDownloaded,
    bool? isFavorite,
    List<double>? waveform,
    int? fileSizeBytes,
    DateTime? addedAt,
    bool? isVideoTrack,
    bool? cloudSynced,
    String? cloudSha256,
    int? cloudSizeBytes,
    String? cloudArtworkUrl,
    bool clearCloudMeta = false,
    String? matchedOnlineId,
  }) {
    return SonaTrack(
      id: id,
      sourceType: sourceType,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      albumId: albumId ?? this.albumId,
      durationMs: durationMs ?? this.durationMs,
      format: format ?? this.format,
      sampleRate: sampleRate ?? this.sampleRate,
      bitDepth: bitDepth ?? this.bitDepth,
      bitrateKbps: bitrateKbps ?? this.bitrateKbps,
      artworkUrl: artworkUrl ?? this.artworkUrl,
      localPath: localPath ?? this.localPath,
      cachedPath: clearCachedPath ? null : (cachedPath ?? this.cachedPath),
      isDownloaded: isDownloaded ?? this.isDownloaded,
      isFavorite: isFavorite ?? this.isFavorite,
      waveform: waveform ?? this.waveform,
      fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes,
      addedAt: addedAt ?? this.addedAt,
      isVideoTrack: isVideoTrack ?? this.isVideoTrack,
      cloudSynced: clearCloudMeta ? false : (cloudSynced ?? this.cloudSynced),
      cloudSha256: clearCloudMeta ? null : (cloudSha256 ?? this.cloudSha256),
      cloudSizeBytes: clearCloudMeta ? 0 : (cloudSizeBytes ?? this.cloudSizeBytes),
      cloudArtworkUrl: clearCloudMeta ? null : (cloudArtworkUrl ?? this.cloudArtworkUrl),
      matchedOnlineId: matchedOnlineId ?? this.matchedOnlineId,
    );
  }

  static List<double> parseWaveformJson(String? jsonStr) {
    if (jsonStr == null || jsonStr.isEmpty) return const [];
    try {
      final decoded = jsonDecode(jsonStr);
      if (decoded is List) {
        return decoded
            .map((e) => (e as num).toDouble().clamp(0.06, 1.0))
            .toList(growable: false);
      }
    } catch (_) {}
    return const [];
  }

  static List<double> generateFallbackWaveform(String seed, int bars) {
    var h = 2166136261;
    for (final unit in seed.codeUnits) {
      h ^= unit;
      h = (h * 16777619) & 0xFFFFFFFF;
    }
    return List<double>.generate(bars, (i) {
      h = (h * 1103515245 + 12345) & 0x7FFFFFFF;
      final r = (h % 1000) / 1000.0;
      final envelope = 0.35 + 0.65 * (1.0 - ((i / bars) * 2.0 - 1.0).abs() * 0.45);
      return (0.14 + r * 0.86 * envelope).clamp(0.10, 1.0);
    }, growable: false);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SonaTrack &&
          id == other.id &&
          sourceType == other.sourceType &&
          title == other.title &&
          artist == other.artist &&
          album == other.album &&
          durationMs == other.durationMs &&
          format == other.format &&
          albumId == other.albumId &&
          sampleRate == other.sampleRate &&
          bitDepth == other.bitDepth &&
          bitrateKbps == other.bitrateKbps &&
          artworkUrl == other.artworkUrl &&
          localPath == other.localPath &&
          cachedPath == other.cachedPath &&
          isDownloaded == other.isDownloaded &&
          isFavorite == other.isFavorite &&
          listEquals(waveform, other.waveform) &&
          fileSizeBytes == other.fileSizeBytes &&
          addedAt == other.addedAt &&
          isVideoTrack == other.isVideoTrack &&
          cloudSynced == other.cloudSynced &&
          cloudSha256 == other.cloudSha256 &&
          cloudSizeBytes == other.cloudSizeBytes &&
          cloudArtworkUrl == other.cloudArtworkUrl &&
          matchedOnlineId == other.matchedOnlineId;

  @override
  int get hashCode => Object.hashAll([
        id,
        sourceType,
        title,
        artist,
        album,
        durationMs,
        format,
        albumId,
        sampleRate,
        bitDepth,
        bitrateKbps,
        artworkUrl,
        localPath,
        cachedPath,
        isDownloaded,
        isFavorite,
        Object.hashAll(waveform),
        fileSizeBytes,
        addedAt,
        isVideoTrack,
        cloudSynced,
        cloudSha256,
        cloudSizeBytes,
        cloudArtworkUrl,
        matchedOnlineId,
      ]);
}

class SonaAlbum {
  const SonaAlbum({
    required this.id,
    required this.title,
    required this.artist,
    this.artworkUrl,
    this.year,
    this.tracks = const [],
    this.isPlaylist = false,
  });

  final String id;
  final String title;
  final String artist;
  final String? artworkUrl;
  final int? year;
  final List<SonaTrack> tracks;
  final bool isPlaylist;

  bool get isPlaylistCollection =>
      isPlaylist ||
      id.startsWith('VL') ||
      id.startsWith('PL') ||
      id.startsWith('RDCLAK') ||
      id.startsWith('sc_pl_');
}

class SonaArtist {
  const SonaArtist({
    required this.id,
    required this.name,
    this.artworkUrl,
    this.subtitle,
  });

  final String id;
  final String name;
  final String? artworkUrl;
  final String? subtitle;
}

class SonaRemotePlaylist {
  const SonaRemotePlaylist({
    required this.id,
    required this.title,
    this.subtitle,
    this.artworkUrl,
    this.isLocal = false,
  });

  final String id;
  final String title;
  final String? subtitle;
  final String? artworkUrl;
  final bool isLocal;
}

class SearchResults {
  const SearchResults({
    this.tracks = const [],
    this.albums = const [],
    this.artists = const [],
    this.playlists = const [],
  });

  final List<SonaTrack> tracks;
  final List<SonaAlbum> albums;
  final List<SonaArtist> artists;
  final List<SonaRemotePlaylist> playlists;

  bool get isEmpty => tracks.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty;
}

class SonaPlaylist {
  const SonaPlaylist({
    required this.id,
    required this.name,
    required this.trackCount,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final int trackCount;
  final DateTime updatedAt;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SonaPlaylist &&
          id == other.id &&
          name == other.name &&
          trackCount == other.trackCount &&
          updatedAt == other.updatedAt;

  @override
  int get hashCode => Object.hash(id, name, trackCount, updatedAt);
}

class LocalFolderInfo {
  const LocalFolderInfo({
    required this.path,
    required this.trackCount,
    this.lastScannedAt,
  });

  final String path;
  final int trackCount;
  final DateTime? lastScannedAt;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LocalFolderInfo &&
          path == other.path &&
          trackCount == other.trackCount &&
          lastScannedAt == other.lastScannedAt;

  @override
  int get hashCode => Object.hash(path, trackCount, lastScannedAt);
}

class DownloadTaskState {
  const DownloadTaskState({
    required this.trackId,
    required this.title,
    required this.artist,
    required this.status,
    required this.progress,
    this.speedBytesPerSec = 0,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.error,
  });

  final String trackId;
  final String title;
  final String artist;
  final String status; // queued, downloading, completed, failed
  final double progress;
  final int speedBytesPerSec;
  final int downloadedBytes;
  final int totalBytes;
  final String? error;

  String get speedLabel {
    if (speedBytesPerSec <= 0) return '';
    final mb = speedBytesPerSec / (1024 * 1024);
    if (mb >= 1.0) return '${mb.toStringAsFixed(1)} MB/s';
    final kb = speedBytesPerSec / 1024;
    return '${kb.toStringAsFixed(0)} KB/s';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DownloadTaskState &&
          trackId == other.trackId &&
          title == other.title &&
          artist == other.artist &&
          status == other.status &&
          progress == other.progress &&
          speedBytesPerSec == other.speedBytesPerSec &&
          downloadedBytes == other.downloadedBytes &&
          totalBytes == other.totalBytes &&
          error == other.error;

  @override
  int get hashCode => Object.hash(
        trackId,
        title,
        artist,
        status,
        progress,
        speedBytesPerSec,
        downloadedBytes,
        totalBytes,
        error,
      );
}

class PlaybackProgress {
  const PlaybackProgress({
    required this.position,
    required this.duration,
  });

  final Duration position;
  final Duration duration;

  double get ratio {
    if (duration.inMilliseconds <= 0) return 0.0;
    return (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0);
  }

  static const PlaybackProgress zero = PlaybackProgress(
    position: Duration.zero,
    duration: Duration.zero,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlaybackProgress &&
          position == other.position &&
          duration == other.duration;

  @override
  int get hashCode => Object.hash(position, duration);
}

class ConnectedDevice {
  const ConnectedDevice({
    required this.id,
    required this.platform,
    required this.deviceName,
    required this.lastSeenAt,
  });

  final String id;
  final String platform;
  final String deviceName;
  final DateTime lastSeenAt;
}

class RemotePlaybackOffer {
  const RemotePlaybackOffer({
    required this.track,
    required this.positionMs,
    required this.deviceName,
    required this.deviceId,
    required this.updatedAt,
  });

  final SonaTrack track;
  final int positionMs;
  final String deviceName;
  final String deviceId;
  final DateTime updatedAt;

  String get offerKey => '${deviceId}_${track.id}_${updatedAt.millisecondsSinceEpoch}';
}

class EqPreset {
  const EqPreset({
    required this.name,
    required this.gainsDb,
  });

  final String name;
  final List<double> gainsDb; // 10 bands: 31,62,125,250,500,1k,2k,4k,8k,16k

  static const List<int> frequenciesHz = [
    31,
    62,
    125,
    250,
    500,
    1000,
    2000,
    4000,
    8000,
    16000,
  ];

  static const List<String> frequencyLabels = [
    '31',
    '62',
    '125',
    '250',
    '500',
    '1k',
    '2k',
    '4k',
    '8k',
    '16k',
  ];

  static const List<EqPreset> defaults = [
    EqPreset(name: 'Flat', gainsDb: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
    EqPreset(name: 'Studio', gainsDb: [1.5, 1.0, 0.0, -0.5, 0.0, 0.5, 1.5, 2.0, 1.5, 1.0]),
    EqPreset(name: 'Bass Boost', gainsDb: [5.5, 4.5, 3.0, 1.5, 0.0, 0.0, 0.0, 0.5, 0.5, 0.0]),
    EqPreset(name: 'Vocal', gainsDb: [-2.0, -1.5, -0.5, 1.0, 3.0, 3.5, 2.5, 1.0, -0.5, -1.0]),
    EqPreset(name: 'Acoustic', gainsDb: [3.0, 2.0, 1.0, 0.5, 1.5, 1.5, 2.0, 2.5, 2.0, 1.5]),
    EqPreset(name: 'Electronic', gainsDb: [4.5, 3.5, 1.0, 0.0, -1.0, 0.5, 1.5, 3.0, 4.0, 3.5]),
  ];
}

class CloudQuotaInfo {
  const CloudQuotaInfo({
    required this.usedBytes,
    this.limitBytes = defaultLimitBytes,
    this.trackCount = 0,
  });

  static const int defaultLimitBytes = 5500000000; // 5.5 GB decimal (Free Tier account share)

  final int usedBytes;
  final int limitBytes;
  final int trackCount;

  double get usedGb => usedBytes / 1000000000;
  double get limitGb => limitBytes / 1000000000;
  double get ratio => limitBytes <= 0 ? 0.0 : (usedBytes / limitBytes).clamp(0.0, 1.0);

  factory CloudQuotaInfo.fromJson(Map<String, dynamic> json) {
    return CloudQuotaInfo(
      usedBytes: (json['used_bytes'] as num?)?.toInt() ?? 0,
      limitBytes: (json['limit_bytes'] as num?)?.toInt() ?? defaultLimitBytes,
      trackCount: (json['track_count'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CloudQuotaInfo &&
          usedBytes == other.usedBytes &&
          limitBytes == other.limitBytes &&
          trackCount == other.trackCount;

  @override
  int get hashCode => Object.hash(usedBytes, limitBytes, trackCount);
}

class CloudUploadTaskState {
  const CloudUploadTaskState({
    required this.trackId,
    required this.title,
    required this.artist,
    required this.status,
    required this.progress,
    this.uploadedBytes = 0,
    this.totalBytes = 0,
    this.error,
  });

  final String trackId;
  final String title;
  final String artist;
  final String status; // hashing, uploading, completed, failed, cancelled
  final double progress;
  final int uploadedBytes;
  final int totalBytes;
  final String? error;
}
