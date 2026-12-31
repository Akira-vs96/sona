import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/rust/sona_rust_bridge.dart';
import 'package:sona/core/sources/composite_music_source.dart';
import 'package:sona/core/sources/innertube_music_source.dart';
import 'package:sona/core/sources/soundcloud_music_source.dart';
import 'package:sona/core/utils/local_track_id.dart';

enum ImportSourceKind { youtube, spotify, soundcloud, m3u, csv, json, text, unknown }

/// Lightweight track description extracted from Spotify/CSV/M3U/TXT before online matching.
class ImportTrackSeed {
  const ImportTrackSeed({
    required this.title,
    this.artist = '',
    this.album = '',
    this.durationMs = 0,
    this.artworkUrl,
    this.localPath,
    this.rawLine = '',
  });

  final String title;
  final String artist;
  final String album;
  final int durationMs;
  final String? artworkUrl;
  final String? localPath;
  final String rawLine;

  String get displayLabel {
    if (artist.isNotEmpty && title.isNotEmpty) return '$artist — $title';
    if (title.isNotEmpty) return title;
    return rawLine;
  }

  String get searchQuery {
    if (artist.isNotEmpty && title.isNotEmpty) return '$artist $title';
    if (title.isNotEmpty) return title;
    return rawLine;
  }
}

/// Parsed playlist container produced by file/embed parsers before matching.
class ParsedImportList {
  const ParsedImportList({
    this.title,
    this.artworkUrl,
    this.seeds = const [],
    this.directTracks = const [],
  });

  final String? title;
  final String? artworkUrl;
  final List<ImportTrackSeed> seeds;
  final List<SonaTrack> directTracks;
}

class ImportProgress {
  const ImportProgress({
    required this.processed,
    required this.total,
    required this.found,
    required this.notFound,
    this.skipped = 0,
    this.currentLabel = '',
    this.statusText = '',
  });

  final int processed;
  final int total;
  final int found;
  final int notFound;
  final int skipped;
  final String currentLabel;
  final String statusText;

  double get ratio => total > 0 ? (processed / total).clamp(0.0, 1.0) : 0.0;
}

class ImportReport {
  const ImportReport({
    required this.suggestedTitle,
    required this.sourceKind,
    this.tracks = const [],
    this.foundCount = 0,
    this.skippedCount = 0,
    this.notFound = const [],
    this.cancelled = false,
  });

  final String suggestedTitle;
  final ImportSourceKind sourceKind;
  final List<SonaTrack> tracks;
  final int foundCount;
  final int skippedCount;
  final List<ImportTrackSeed> notFound;
  final bool cancelled;
}

/// Cancellation handle shared across HTTP requests and the matching worker pool.
class ImportCancelToken {
  bool _cancelled = false;
  final CancelToken dioToken = CancelToken();

  bool get isCancelled => _cancelled || dioToken.isCancelled;

  void cancel([String reason = 'Import cancelled by user']) {
    if (_cancelled) return;
    _cancelled = true;
    if (!dioToken.isCancelled) {
      dioToken.cancel(reason);
    }
  }
}

/// Identifies the import provider from a pasted URL.
ImportSourceKind detectImportUrlKind(String rawUrl) {
  final lower = rawUrl.trim().toLowerCase();
  if (lower.contains('open.spotify.com/') &&
      (lower.contains('/playlist/') || lower.contains('/album/'))) {
    return ImportSourceKind.spotify;
  }
  if ((lower.contains('youtube.com/') ||
          lower.contains('music.youtube.com/') ||
          lower.contains('youtu.be/')) &&
      lower.contains('list=')) {
    return ImportSourceKind.youtube;
  }
  if (lower.contains('soundcloud.com/') || lower.contains('on.soundcloud.com/')) {
    return ImportSourceKind.soundcloud;
  }
  return ImportSourceKind.unknown;
}

/// Extracts YouTube / YT Music playlist ID from `list=...` query parameter.
String? extractYouTubePlaylistId(String rawUrl) {
  final uri = Uri.tryParse(rawUrl.trim());
  final listParam = uri?.queryParameters['list'];
  if (listParam != null && listParam.isNotEmpty) return listParam;
  final match = RegExp(r'[?&]list=([A-Za-z0-9_-]+)').firstMatch(rawUrl);
  return match?.group(1);
}

/// Extracts `(kind, id)` from a Spotify playlist or album URL (handles `intl-xx` prefixes).
(String kind, String id)? extractSpotifyTarget(String rawUrl) {
  final match = RegExp(
    r'open\.spotify\.com/(?:intl-[a-z]{2}/)?(playlist|album)/([A-Za-z0-9]+)',
    caseSensitive: false,
  ).firstMatch(rawUrl.trim());
  if (match == null) return null;
  return (match.group(1)!.toLowerCase(), match.group(2)!);
}

/// Cross-platform playlist import & export service.
/// Heavy parsing runs in `Isolate.run`; online matching is capped at 3-4 concurrent requests.
class PlaylistImportService {
  PlaylistImportService({
    required this.compositeSource,
    Dio? dio,
    this.maxConcurrency = 3,
  }) : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 12),
              headers: const {
                'User-Agent':
                    'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36',
              },
            ));

  final CompositeMusicSource compositeSource;
  final Dio _dio;
  final int maxConcurrency;

  InnerTubeMusicSource get _innerTube => compositeSource.innerTube;
  SoundCloudMusicSource get _soundCloud => compositeSource.soundCloud;

  /// Imports a playlist directly from a YouTube, YouTube Music, Spotify, or SoundCloud URL.
  Future<ImportReport> importFromUrl(
    String rawUrl, {
    ImportCancelToken? cancelToken,
    void Function(ImportProgress)? onProgress,
  }) async {
    final url = rawUrl.trim();
    final kind = detectImportUrlKind(url);

    switch (kind) {
      case ImportSourceKind.youtube:
        final plId = extractYouTubePlaylistId(url);
        if (plId == null || plId.isEmpty) {
          throw const FormatException('Не удалось извлечь ID плейлиста из ссылки YouTube');
        }
        onProgress?.call(const ImportProgress(
          processed: 0,
          total: 0,
          found: 0,
          notFound: 0,
          statusText: 'Загрузка плейлиста YouTube...',
        ));
        final fetched = await _innerTube.fetchPlaylist(
          plId,
          cancelToken: cancelToken?.dioToken,
        );
        if (fetched == null || fetched.tracks.isEmpty) {
          throw Exception('Плейлист YouTube пуст или недоступен');
        }
        final cancelled = cancelToken?.isCancelled == true;
        onProgress?.call(ImportProgress(
          processed: fetched.tracks.length,
          total: fetched.tracks.length,
          found: fetched.tracks.length,
          notFound: 0,
          statusText: 'Готово',
        ));
        return ImportReport(
          suggestedTitle: fetched.title,
          sourceKind: ImportSourceKind.youtube,
          tracks: fetched.tracks,
          foundCount: fetched.tracks.length,
          cancelled: cancelled,
        );

      case ImportSourceKind.soundcloud:
        onProgress?.call(const ImportProgress(
          processed: 0,
          total: 0,
          found: 0,
          notFound: 0,
          statusText: 'Загрузка плейлиста SoundCloud...',
        ));
        final fetched = await _soundCloud.fetchPlaylistByUrl(
          url,
          cancelToken: cancelToken?.dioToken,
        );
        if (fetched == null || fetched.tracks.isEmpty) {
          throw Exception('Плейлист SoundCloud пуст или недоступен');
        }
        final cancelled = cancelToken?.isCancelled == true;
        onProgress?.call(ImportProgress(
          processed: fetched.tracks.length,
          total: fetched.tracks.length,
          found: fetched.tracks.length,
          notFound: 0,
          statusText: 'Готово',
        ));
        return ImportReport(
          suggestedTitle: fetched.title,
          sourceKind: ImportSourceKind.soundcloud,
          tracks: fetched.tracks,
          foundCount: fetched.tracks.length,
          cancelled: cancelled,
        );

      case ImportSourceKind.spotify:
        final target = extractSpotifyTarget(url);
        if (target == null) {
          throw const FormatException('Некорректная ссылка Spotify');
        }
        onProgress?.call(const ImportProgress(
          processed: 0,
          total: 0,
          found: 0,
          notFound: 0,
          statusText: 'Чтение плейлиста Spotify...',
        ));
        final embedUrl = 'https://open.spotify.com/embed/${target.$1}/${target.$2}';
        final resp = await _dio.get<String>(
          embedUrl,
          options: Options(responseType: ResponseType.plain),
          cancelToken: cancelToken?.dioToken,
        );
        final html = resp.data ?? '';
        final parsed = await Isolate.run(() => parseSpotifyEmbedHtml(html));
        if (parsed.seeds.isEmpty) {
          throw Exception('Не удалось извлечь треки из Spotify (возможно, плейлист приватный)');
        }
        return matchSeeds(
          parsed.seeds,
          suggestedTitle: parsed.title ?? 'Spotify Playlist',
          sourceKind: ImportSourceKind.spotify,
          cancelToken: cancelToken,
          onProgress: onProgress,
        );

      default:
        throw const FormatException(
          'Поддерживаются ссылки YouTube, YouTube Music, Spotify и SoundCloud',
        );
    }
  }

  /// Imports a playlist from a local `.m3u`, `.m3u8`, `.csv`, or `.txt` file.
  Future<ImportReport> importFromFile(
    String filePath, {
    ImportCancelToken? cancelToken,
    void Function(ImportProgress)? onProgress,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw Exception('Файл не найден: $filePath');
    }
    final content = await file.readAsString(encoding: utf8);
    final ext = p.extension(filePath).toLowerCase();
    final fallbackTitle = p.basenameWithoutExtension(filePath);
    final baseDir = p.dirname(filePath);

    if (ext == '.m3u' || ext == '.m3u8') {
      ParsedImportList parsed;
      final nativeM3u = content.length >= 2048 ? await SonaRustBridge.parseM3u(content) : null;
      if (nativeM3u != null) {
        parsed = _buildImportListFromNativeM3u(nativeM3u, baseDir: baseDir);
      } else {
        parsed = await Isolate.run(() => parseM3uContent(content, baseDir: baseDir));
      }
      return matchSeeds(
        parsed.seeds,
        directTracks: parsed.directTracks,
        suggestedTitle: parsed.title ?? fallbackTitle,
        sourceKind: ImportSourceKind.m3u,
        cancelToken: cancelToken,
        onProgress: onProgress,
      );
    }

    if (ext == '.csv') {
      ParsedImportList parsed;
      final nativeCsv = content.length >= 2048 ? await SonaRustBridge.parseCsv(content) : null;
      if (nativeCsv != null) {
        parsed = ParsedImportList(
          seeds: nativeCsv
              .map((s) => ImportTrackSeed(
                    title: s.title,
                    artist: s.artist,
                    album: s.album,
                    durationMs: s.durationMs,
                    rawLine: s.rawLine,
                  ))
              .toList(growable: false),
        );
      } else {
        parsed = await Isolate.run(() => parseCsvContent(content));
      }
      return matchSeeds(
        parsed.seeds,
        suggestedTitle: parsed.title ?? fallbackTitle,
        sourceKind: ImportSourceKind.csv,
        cancelToken: cancelToken,
        onProgress: onProgress,
      );
    }

    if (ext == '.json') {
      final parsed = await Isolate.run(() => parseSonaJsonBackup(content));
      return matchSeeds(
        parsed.seeds,
        directTracks: parsed.directTracks,
        suggestedTitle: parsed.title ?? fallbackTitle,
        sourceKind: ImportSourceKind.json,
        cancelToken: cancelToken,
        onProgress: onProgress,
      );
    }

    final parsed = await Isolate.run(() => parseTextTrackList(content));
    return matchSeeds(
      parsed.seeds,
      suggestedTitle: fallbackTitle,
      sourceKind: ImportSourceKind.text,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
  }

  /// Imports tracks from a pasted multi-line text list (`Artist - Title`, numbered lines, etc.).
  Future<ImportReport> importFromText(
    String rawText, {
    String suggestedTitle = 'Импортированный плейлист',
    ImportCancelToken? cancelToken,
    void Function(ImportProgress)? onProgress,
  }) async {
    final parsed = await Isolate.run(() => parseTextTrackList(rawText));
    return matchSeeds(
      parsed.seeds,
      suggestedTitle: suggestedTitle,
      sourceKind: ImportSourceKind.text,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
  }

  /// Matches extracted seeds against `CompositeMusicSource` using a fixed-size
  /// worker pool (hard cap `maxConcurrency` = 3) with soft backoff and deduplication.
  Future<ImportReport> matchSeeds(
    List<ImportTrackSeed> seeds, {
    List<SonaTrack> directTracks = const [],
    required String suggestedTitle,
    required ImportSourceKind sourceKind,
    ImportCancelToken? cancelToken,
    void Function(ImportProgress)? onProgress,
  }) async {
    // Deduplicate identical normalized seeds before hitting the network
    final seenSeeds = <String>{};
    final uniqueSeeds = <ImportTrackSeed>[];
    var skipped = 0;

    for (final seed in seeds) {
      final key = '${normalizeTrackText(seed.artist)}|${normalizeTrackText(seed.title)}';
      if (key == '|' || !seenSeeds.add(key)) {
        skipped++;
        continue;
      }
      uniqueSeeds.add(seed);
    }

    final total = directTracks.length + uniqueSeeds.length;
    final matchedTracks = List<SonaTrack?>.filled(uniqueSeeds.length, null);
    final notFound = <ImportTrackSeed>[];
    var processed = directTracks.length;
    var found = directTracks.length;
    var nextIndex = 0;

    onProgress?.call(ImportProgress(
      processed: processed,
      total: total,
      found: found,
      notFound: 0,
      skipped: skipped,
      statusText: uniqueSeeds.isEmpty ? 'Готово' : 'Поиск треков...',
    ));

    final workersCount = maxConcurrency.clamp(1, 4);
    Future<void> worker() async {
      while (true) {
        if (cancelToken?.isCancelled == true) return;
        final idx = nextIndex;
        if (idx >= uniqueSeeds.length) return;
        nextIndex++;

        final seed = uniqueSeeds[idx];
        SonaTrack? best;

        for (var attempt = 0; attempt < 2; attempt++) {
          if (cancelToken?.isCancelled == true) return;
          try {
            final res = await compositeSource.searchFiltered(
              seed.searchQuery,
              filter: SearchSourceFilter.all,
              limit: 8,
            );
            best = pickBestTrackMatch(seed, res.tracks);
            break;
          } catch (_) {
            if (attempt == 0) {
              await Future<void>.delayed(const Duration(milliseconds: 450));
            }
          }
        }

        if (best != null) {
          if (best.artworkUrl == null && seed.artworkUrl != null) {
            best = best.copyWith(artworkUrl: seed.artworkUrl);
          }
          matchedTracks[idx] = best;
          found++;
        } else {
          notFound.add(seed);
        }

        processed++;
        onProgress?.call(ImportProgress(
          processed: processed,
          total: total,
          found: found,
          notFound: notFound.length,
          skipped: skipped,
          currentLabel: seed.displayLabel,
        ));

        // Gentle pacing delay to avoid triggering upstream rate limits
        if (nextIndex < uniqueSeeds.length && cancelToken?.isCancelled != true) {
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
      }
    }

    if (uniqueSeeds.isNotEmpty) {
      await Future.wait(List.generate(workersCount, (_) => worker()));
    }

    final finalTracks = <SonaTrack>[];
    final seenIds = <String>{};
    for (final t in [...directTracks, ...matchedTracks.whereType<SonaTrack>()]) {
      if (seenIds.add(t.id)) {
        finalTracks.add(t);
      }
    }

    return ImportReport(
      suggestedTitle: suggestedTitle,
      sourceKind: sourceKind,
      tracks: finalTracks,
      foundCount: finalTracks.length,
      skippedCount: skipped,
      notFound: notFound,
      cancelled: cancelToken?.isCancelled == true,
    );
  }
}

/// Pure top-level parser for Spotify embed HTML (`__NEXT_DATA__` JSON).
ParsedImportList parseSpotifyEmbedHtml(String html) {
  String? title;
  String? artworkUrl;
  final seeds = <ImportTrackSeed>[];

  try {
    final match = RegExp(
      r'<script[^>]*id="__NEXT_DATA__"[^>]*>(.*?)</script>',
      dotAll: true,
    ).firstMatch(html);
    if (match == null) return const ParsedImportList();

    final rawJson = match.group(1)!.trim();
    final root = jsonDecode(rawJson) as Map<String, dynamic>;
    final entity = root['props']?['pageProps']?['state']?['data']?['entity']
        as Map<String, dynamic>?;
    if (entity == null) return const ParsedImportList();

    title = (entity['name'] as String?)?.trim() ?? (entity['title'] as String?)?.trim();
    final coverImages = entity['coverArt']?['sources'] as List?;
    if (coverImages != null && coverImages.isNotEmpty) {
      artworkUrl = coverImages.first['url'] as String?;
    }

    final trackList = entity['trackList'] as List? ?? const [];
    for (final raw in trackList) {
      if (raw is! Map<String, dynamic>) continue;
      final tTitle = (raw['title'] as String? ?? '').trim();
      if (tTitle.isEmpty) continue;
      final artist = (raw['subtitle'] as String? ?? '').replaceAll('\u00a0', ' ').trim();
      final durationMs = (raw['duration'] as num?)?.toInt() ?? 0;
      seeds.add(ImportTrackSeed(
        title: tTitle,
        artist: artist,
        durationMs: durationMs,
        artworkUrl: artworkUrl,
        rawLine: artist.isNotEmpty ? '$artist - $tTitle' : tTitle,
      ));
    }
  } catch (_) {}

  return ParsedImportList(title: title, artworkUrl: artworkUrl, seeds: seeds);
}

ParsedImportList _buildImportListFromNativeM3u(
  NativeM3uResult native, {
  String? baseDir,
}) {
  final directTracks = <SonaTrack>[];
  final seeds = <ImportTrackSeed>[];
  for (final e in native.entries) {
    final line = e.path.trim();
    if (line.isEmpty) continue;
    final isRemote = line.startsWith('http://') || line.startsWith('https://');
    if (!isRemote) {
      final candidatePath = line.startsWith('file://')
          ? Uri.parse(line).toFilePath()
          : (p.isAbsolute(line) || baseDir == null ? line : p.normalize(p.join(baseDir, line)));
      if (File(candidatePath).existsSync()) {
        final fallbackName = p.basenameWithoutExtension(candidatePath);
        final (fArtist, fTitle) = _splitSeedArtistTitle(fallbackName);
        final tTitle = e.title.isNotEmpty ? e.title : fTitle;
        final tArtist = e.artist.isNotEmpty ? e.artist : fArtist;
        final ext = p.extension(candidatePath).replaceFirst('.', '').toUpperCase();
        directTracks.add(SonaTrack(
          id: localTrackIdForPath(candidatePath),
          sourceType: TrackSourceType.local,
          title: tTitle.isNotEmpty ? tTitle : fallbackName,
          artist: tArtist.isNotEmpty ? tArtist : 'Unknown Artist',
          album: native.title ?? 'Local Playlist',
          durationMs: e.durationMs,
          format: ext.isNotEmpty ? ext : 'AUDIO',
          localPath: candidatePath,
          isDownloaded: true,
          addedAt: DateTime.now(),
        ));
        continue;
      }
    }
    final fallbackLabel = isRemote ? e.title : p.basenameWithoutExtension(line);
    final (fArtist, fTitle) = _splitSeedArtistTitle(fallbackLabel);
    final title = e.title.isNotEmpty ? e.title : fTitle;
    final artist = e.artist.isNotEmpty ? e.artist : fArtist;
    if (title.isNotEmpty) {
      seeds.add(ImportTrackSeed(
        title: title,
        artist: artist,
        durationMs: e.durationMs,
        rawLine: artist.isNotEmpty ? '$artist - $title' : title,
      ));
    }
  }
  return ParsedImportList(
    title: native.title,
    directTracks: directTracks,
    seeds: seeds,
  );
}

/// Pure top-level parser for `.m3u` / `.m3u8` playlists.
/// Existing local files on disk are bound directly; missing/remote entries become seeds.
ParsedImportList parseM3uContent(String content, {String? baseDir}) {
  final cleaned = _stripBom(content);
  final lines = cleaned.split(RegExp(r'\r?\n'));
  String? playlistTitle;
  String? pendingArtist;
  String? pendingTitle;
  int pendingDurationMs = 0;

  final directTracks = <SonaTrack>[];
  final seeds = <ImportTrackSeed>[];

  for (final raw in lines) {
    final line = raw.trim();
    if (line.isEmpty) continue;

    if (line.startsWith('#PLAYLIST:')) {
      playlistTitle = line.substring(10).trim();
      continue;
    }
    if (line.startsWith('#EXTINF:')) {
      final body = line.substring(8);
      final commaIdx = body.indexOf(',');
      final durPart = commaIdx >= 0 ? body.substring(0, commaIdx).trim() : body.trim();
      final durSec = int.tryParse(durPart.split(' ').first) ?? 0;
      pendingDurationMs = durSec > 0 ? durSec * 1000 : 0;

      if (commaIdx >= 0) {
        final label = body.substring(commaIdx + 1).trim();
        final (artist, title) = _splitSeedArtistTitle(label);
        pendingArtist = artist;
        pendingTitle = title;
      }
      continue;
    }
    if (line.startsWith('#')) continue;

    // Resolve local path if not an HTTP stream
    final isRemote = line.startsWith('http://') || line.startsWith('https://');
    if (!isRemote) {
      final candidatePath = line.startsWith('file://')
          ? Uri.parse(line).toFilePath()
          : (p.isAbsolute(line) || baseDir == null ? line : p.normalize(p.join(baseDir, line)));
      final file = File(candidatePath);
      if (file.existsSync()) {
        final fallbackName = p.basenameWithoutExtension(candidatePath);
        final (fArtist, fTitle) = _splitSeedArtistTitle(fallbackName);
        final tTitle = (pendingTitle != null && pendingTitle.isNotEmpty) ? pendingTitle : fTitle;
        final tArtist =
            (pendingArtist != null && pendingArtist.isNotEmpty) ? pendingArtist : fArtist;
        final ext = p.extension(candidatePath).replaceFirst('.', '').toUpperCase();
        directTracks.add(SonaTrack(
          id: localTrackIdForPath(candidatePath),
          sourceType: TrackSourceType.local,
          title: tTitle.isNotEmpty ? tTitle : fallbackName,
          artist: tArtist.isNotEmpty ? tArtist : 'Unknown Artist',
          album: playlistTitle ?? 'Local Playlist',
          durationMs: pendingDurationMs,
          format: ext.isNotEmpty ? ext : 'AUDIO',
          localPath: candidatePath,
          isDownloaded: true,
          addedAt: DateTime.now(),
        ));
        pendingArtist = null;
        pendingTitle = null;
        pendingDurationMs = 0;
        continue;
      }
    }

    // Fallback: search online using #EXTINF metadata or filename
    final fallbackLabel = isRemote ? (pendingTitle ?? '') : p.basenameWithoutExtension(line);
    final (fArtist, fTitle) = _splitSeedArtistTitle(fallbackLabel);
    final title = (pendingTitle != null && pendingTitle.isNotEmpty) ? pendingTitle : fTitle;
    final artist = (pendingArtist != null && pendingArtist.isNotEmpty) ? pendingArtist : fArtist;
    if (title.isNotEmpty) {
      seeds.add(ImportTrackSeed(
        title: title,
        artist: artist,
        durationMs: pendingDurationMs,
        rawLine: artist.isNotEmpty ? '$artist - $title' : title,
      ));
    }

    pendingArtist = null;
    pendingTitle = null;
    pendingDurationMs = 0;
  }

  return ParsedImportList(
    title: playlistTitle,
    directTracks: directTracks,
    seeds: seeds,
  );
}

/// Pure top-level parser for `.csv` exports (Exportify/Spotify, TuneMyMusic, Soundiiz, VK, Yandex).
ParsedImportList parseCsvContent(String content) {
  final cleaned = _stripBom(content).trim();
  if (cleaned.isEmpty) return const ParsedImportList();

  final firstLine = cleaned.split(RegExp(r'\r?\n')).first;
  final delimiter = _detectCsvDelimiter(firstLine);
  final rows = _parseCsvRows(cleaned, delimiter);
  if (rows.length < 2) return const ParsedImportList();

  final headers = rows.first.map((h) => h.trim().toLowerCase()).toList();
  final titleIdx = _findColumnIndex(headers, const [
    'track name',
    'title',
    'song',
    'track',
    'name',
    'название',
    'трек',
    'композиция',
  ]);
  final artistIdx = _findColumnIndex(headers, const [
    'artist name(s)',
    'artist name',
    'artists',
    'artist',
    'performer',
    'author',
    'исполнитель',
    'артист',
    'автор',
  ]);
  final albumIdx = _findColumnIndex(headers, const [
    'album name',
    'album',
    'release',
    'альбом',
  ]);
  final durationMsIdx = _findColumnIndex(headers, const [
    'duration (ms)',
    'duration_ms',
    'durationms',
  ]);
  final durationIdx = _findColumnIndex(headers, const [
    'duration',
    'length',
    'длительность',
    'время',
  ]);

  final seeds = <ImportTrackSeed>[];
  for (final row in rows.skip(1)) {
    if (row.isEmpty) continue;
    String cell(int idx) => (idx >= 0 && idx < row.length) ? row[idx].trim() : '';

    var title = titleIdx >= 0 ? cell(titleIdx) : cell(0);
    var artist = artistIdx >= 0 ? cell(artistIdx) : (row.length > 1 ? cell(1) : '');
    if (artist.contains(';')) {
      artist = artist.split(';').first.trim();
    }
    final album = albumIdx >= 0 ? cell(albumIdx) : '';

    var durationMs = 0;
    if (durationMsIdx >= 0) {
      durationMs = int.tryParse(cell(durationMsIdx)) ?? 0;
    } else if (durationIdx >= 0) {
      durationMs = _parseFlexibleDurationMs(cell(durationIdx));
    }

    if (title.isEmpty && artist.isEmpty) continue;
    if (title.isEmpty) continue;

    seeds.add(ImportTrackSeed(
      title: title,
      artist: artist,
      album: album,
      durationMs: durationMs,
      rawLine: artist.isNotEmpty ? '$artist - $title' : title,
    ));
  }

  return ParsedImportList(seeds: seeds);
}

/// Pure top-level parser for `.txt` files and pasted multi-line track lists.
ParsedImportList parseTextTrackList(String content) {
  final cleaned = _stripBom(content);
  final lines = cleaned.split(RegExp(r'\r?\n'));
  final seeds = <ImportTrackSeed>[];

  for (final raw in lines) {
    var line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    // Strip leading numbering or bullet symbols: "1. ", "02) ", "- ", "• "
    line = line.replaceFirst(RegExp(r'^(\d+[.)\]]\s*|[-•*]\s+)'), '').trim();
    if (line.isEmpty) continue;

    final (artist, title) = _splitSeedArtistTitle(line);
    if (title.isEmpty) continue;

    seeds.add(ImportTrackSeed(
      title: title,
      artist: artist,
      rawLine: line,
    ));
  }

  return ParsedImportList(seeds: seeds);
}

/// Smart best-match selector using title/artist similarity and duration closeness.
/// Rejects hour-long mixes/podcasts when target duration is known and penalizes
/// unrequested remix/karaoke/instrumental variants.
SonaTrack? pickBestTrackMatch(ImportTrackSeed seed, List<SonaTrack> candidates) {
  if (candidates.isEmpty) return null;

  final normTitle = normalizeTrackText(seed.title);
  final normArtist = normalizeTrackText(seed.artist);
  final seedLower = '${seed.artist} ${seed.title}'.toLowerCase();
  final titleTokens = normTitle.split(' ').where((w) => w.length > 1).toSet();
  final artistTokens = normArtist.split(' ').where((w) => w.length > 1).toSet();

  SonaTrack? bestTrack;
  var bestScore = -1000.0;

  for (final c in candidates) {
    final cTitle = normalizeTrackText(c.title);
    final cArtist = normalizeTrackText(c.artist);
    final cCombined = '$cArtist $cTitle';
    final cLower = c.title.toLowerCase();

    // Reject hour-long podcasts/mixes when we know it's a regular track
    if (seed.durationMs > 0 && seed.durationMs < 10 * 60 * 1000 && c.durationMs > 20 * 60 * 1000) {
      continue;
    }

    var score = 0.0;

    // Title matching (strongest weight)
    if (normTitle.isNotEmpty) {
      if (cTitle == normTitle) {
        score += 55;
      } else if (cTitle.contains(normTitle) || (normTitle.contains(cTitle) && cTitle.length >= 3)) {
        score += 36;
      } else if (titleTokens.isNotEmpty) {
        final cTokens = cCombined.split(' ').where((w) => w.length > 1).toSet();
        final overlap = titleTokens.intersection(cTokens).length;
        score += 32.0 * (overlap / titleTokens.length);
      }
    }

    // Artist matching
    if (normArtist.isNotEmpty) {
      if (cArtist == normArtist) {
        score += 35;
      } else if (cArtist.contains(normArtist) || cCombined.contains(normArtist)) {
        score += 24;
      } else if (artistTokens.isNotEmpty) {
        final cTokens = cCombined.split(' ').where((w) => w.length > 1).toSet();
        final overlap = artistTokens.intersection(cTokens).length;
        score += 22.0 * (overlap / artistTokens.length);
      }
    }

    // Duration closeness bonus/penalty
    if (seed.durationMs > 0 && c.durationMs > 0) {
      final diffSec = ((seed.durationMs - c.durationMs).abs() / 1000.0);
      if (diffSec <= 4) {
        score += 18;
      } else if (diffSec <= 12) {
        score += 10;
      } else if (diffSec <= 30) {
        score += 2;
      } else if (diffSec > 90) {
        score -= 22;
      }
    }

    // Penalize unwanted variant mismatches unless requested in the seed
    for (final tag in const ['karaoke', 'instrumental', 'slowed', 'nightcore', '8d audio', 'live', 'cover']) {
      if (cLower.contains(tag) && !seedLower.contains(tag)) {
        score -= 18;
      }
    }

    // Small preference for official YT Music tracks and local copies
    if (c.sourceType == TrackSourceType.local) score += 6;
    if (!c.isVideoTrack && c.id.startsWith('yt_')) score += 5;

    if (score > bestScore) {
      bestScore = score;
      bestTrack = c;
    }
  }

  return bestScore >= 28.0 ? bestTrack : null;
}

/// Pure top-level parser for Sona `.json` playlist backups exported by [exportPlaylistToJson].
ParsedImportList parseSonaJsonBackup(String content) {
  try {
    final cleaned = _stripBom(content).trim();
    if (cleaned.isEmpty) return const ParsedImportList();
    final root = jsonDecode(cleaned);
    if (root is! Map<String, dynamic>) return const ParsedImportList();

    final plMap = root['playlist'];
    final title = plMap is Map<String, dynamic>
        ? (plMap['name'] as String?)?.trim()
        : (root['name'] as String?)?.trim();

    final rawTracks = root['tracks'];
    if (rawTracks is! List) return ParsedImportList(title: title);

    final directTracks = <SonaTrack>[];
    final seeds = <ImportTrackSeed>[];

    for (final item in rawTracks.whereType<Map<String, dynamic>>()) {
      final id = (item['id'] as String?)?.trim() ?? '';
      final tTitle = (item['title'] as String?)?.trim() ?? '';
      if (tTitle.isEmpty) continue;
      final artist = (item['artist'] as String?)?.trim() ?? 'Unknown Artist';
      final album = (item['album'] as String?)?.trim() ?? 'Album';
      final durationMs = (item['duration_ms'] as num?)?.toInt() ?? 0;
      final format = (item['format'] as String?)?.trim() ?? 'OPUS';
      final artworkUrl = item['artwork_url'] as String?;
      final localPath = item['local_path'] as String?;
      final sourceStr = (item['source_type'] as String?)?.trim() ?? 'online';

      if (localPath != null && localPath.isNotEmpty && File(localPath).existsSync()) {
        directTracks.add(SonaTrack(
          id: localTrackIdForPath(localPath),
          sourceType: TrackSourceType.local,
          title: tTitle,
          artist: artist,
          album: album,
          durationMs: durationMs,
          format: format,
          artworkUrl: artworkUrl,
          localPath: localPath,
          isDownloaded: true,
          addedAt: DateTime.now(),
        ));
        continue;
      }

      final isDirectOnline = id.startsWith('yt_') || id.startsWith('sc_') || id.startsWith('au_');
      if (isDirectOnline && sourceStr != 'local') {
        directTracks.add(SonaTrack(
          id: id,
          sourceType: TrackSourceType.online,
          title: tTitle,
          artist: artist,
          album: album,
          durationMs: durationMs,
          format: format,
          artworkUrl: artworkUrl,
          addedAt: DateTime.now(),
        ));
      } else {
        seeds.add(ImportTrackSeed(
          title: tTitle,
          artist: artist == 'Unknown Artist' ? '' : artist,
          album: album,
          durationMs: durationMs,
          artworkUrl: artworkUrl,
          rawLine: '$artist - $tTitle',
        ));
      }
    }

    return ParsedImportList(
      title: (title != null && title.isNotEmpty) ? title : null,
      directTracks: directTracks,
      seeds: seeds,
    );
  } catch (_) {
    return const ParsedImportList();
  }
}

/// Formats a playlist as a standard UTF-8 `.m3u8` file.
String exportPlaylistToM3u8(String playlistName, List<SonaTrack> tracks) {
  final buf = StringBuffer()
    ..writeln('#EXTM3U')
    ..writeln('#PLAYLIST:$playlistName');
  for (final t in tracks) {
    final sec = t.durationMs > 0 ? (t.durationMs / 1000).round() : -1;
    buf.writeln('#EXTINF:$sec,${t.artist} - ${t.title}');
    if (t.localPath != null && t.localPath!.isNotEmpty) {
      buf.writeln(t.localPath);
    } else if (t.id.startsWith('yt_')) {
      buf.writeln('https://music.youtube.com/watch?v=${t.id.substring(3)}');
    } else if (t.id.startsWith('sc_')) {
      buf.writeln('https://soundcloud.com/tracks/${t.id.substring(3)}');
    } else {
      buf.writeln('${t.artist} - ${t.title}');
    }
  }
  return buf.toString();
}

/// Formats a playlist as a structured `.json` backup file.
String exportPlaylistToJson(String playlistName, List<SonaTrack> tracks) {
  final payload = {
    'app': 'Sona',
    'version': '0.3.0',
    'exported_at': DateTime.now().toUtc().toIso8601String(),
    'playlist': {
      'name': playlistName,
      'track_count': tracks.length,
    },
    'tracks': tracks
        .map((t) => {
              'id': t.id,
              'source_type': t.sourceType.name,
              'title': t.title,
              'artist': t.artist,
              'album': t.album,
              'duration_ms': t.durationMs,
              'format': t.format,
              if (t.artworkUrl != null) 'artwork_url': t.artworkUrl,
              if (t.localPath != null) 'local_path': t.localPath,
            })
        .toList(growable: false),
  };
  return const JsonEncoder.withIndent('  ').convert(payload);
}

String _stripBom(String s) => s.startsWith('\uFEFF') ? s.substring(1) : s;

(String artist, String title) _splitSeedArtistTitle(String raw) {
  for (final sep in const [' — ', ' – ', ' - ']) {
    final idx = raw.indexOf(sep);
    if (idx > 0 && idx < raw.length - sep.length) {
      final left = raw.substring(0, idx).trim();
      final right = raw.substring(idx + sep.length).trim();
      if (left.isNotEmpty && right.isNotEmpty) {
        return (left, right);
      }
    }
  }
  return ('', raw.trim());
}

String _detectCsvDelimiter(String headerLine) {
  final commas = ','.allMatches(headerLine).length;
  final semis = ';'.allMatches(headerLine).length;
  final tabs = '\t'.allMatches(headerLine).length;
  if (tabs >= semis && tabs >= commas && tabs > 0) return '\t';
  if (semis > commas) return ';';
  return ',';
}

int _findColumnIndex(List<String> headers, List<String> candidates) {
  for (final c in candidates) {
    final idx = headers.indexOf(c);
    if (idx >= 0) return idx;
  }
  for (final c in candidates) {
    for (var i = 0; i < headers.length; i++) {
      if (headers[i].contains(c)) return i;
    }
  }
  return -1;
}

List<List<String>> _parseCsvRows(String input, String delimiter) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var inQuotes = false;

  for (var i = 0; i < input.length; i++) {
    final ch = input[i];
    if (ch == '"') {
      if (inQuotes && i + 1 < input.length && input[i + 1] == '"') {
        cell.write('"');
        i++;
      } else {
        inQuotes = !inQuotes;
      }
    } else if (ch == delimiter && !inQuotes) {
      row.add(cell.toString());
      cell.clear();
    } else if ((ch == '\n' || ch == '\r') && !inQuotes) {
      if (ch == '\r' && i + 1 < input.length && input[i + 1] == '\n') i++;
      row.add(cell.toString());
      cell.clear();
      if (row.any((e) => e.trim().isNotEmpty)) {
        rows.add(row);
      }
      row = <String>[];
    } else {
      cell.write(ch);
    }
  }

  if (cell.isNotEmpty || row.isNotEmpty) {
    row.add(cell.toString());
    if (row.any((e) => e.trim().isNotEmpty)) {
      rows.add(row);
    }
  }
  return rows;
}

int _parseFlexibleDurationMs(String text) {
  final t = text.trim();
  if (t.isEmpty) return 0;
  final m = RegExp(r'^(\d{1,2}):(\d{2})(?::(\d{2}))?$').firstMatch(t);
  if (m != null) {
    if (m.group(3) != null) {
      return (int.parse(m.group(1)!) * 3600 + int.parse(m.group(2)!) * 60 + int.parse(m.group(3)!)) * 1000;
    }
    return (int.parse(m.group(1)!) * 60 + int.parse(m.group(2)!)) * 1000;
  }
  final numVal = int.tryParse(t);
  if (numVal == null || numVal <= 0) return 0;
  return numVal > 10000 ? numVal : numVal * 1000;
}
