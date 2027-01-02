import 'package:flutter/foundation.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/audius_music_source.dart';
import 'package:sona/core/sources/innertube_music_source.dart';
import 'package:sona/core/sources/music_source.dart';
import 'package:sona/core/sources/soundcloud_music_source.dart';

/// Aggregates YouTube / YouTube Music, SoundCloud, Audius, and local tracks with
/// smart deduplication and relevance ranking.
class CompositeMusicSource implements MusicSource {
  CompositeMusicSource({
    required this.innerTube,
    required this.soundCloud,
    this.audius,
    this.localSearch,
  });

  final InnerTubeMusicSource innerTube;
  final SoundCloudMusicSource soundCloud;
  final AudiusMusicSource? audius;
  final Future<List<SonaTrack>> Function(String query)? localSearch;

  @override
  String get id => 'composite';

  @override
  String get displayName => 'YouTube + SoundCloud + Audius + Local';

  @override
  bool supportsTrack(SonaTrack track) => true;

  @override
  Future<SearchResults> search(String query, {int limit = 20}) {
    return searchFiltered(query, filter: SearchSourceFilter.all, limit: limit);
  }

  Future<SearchResults> searchFiltered(
    String query, {
    SearchSourceFilter filter = SearchSourceFilter.all,
    int limit = 25,
    bool allowOnline = true,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const SearchResults();

    if (filter == SearchSourceFilter.local || !allowOnline) {
      final locals = localSearch != null ? await localSearch!(trimmed) : const <SonaTrack>[];
      return SearchResults(tracks: deduplicateAndRankTracks(locals, trimmed));
    }

    switch (filter) {
      case SearchSourceFilter.youtubeMusic:
        final yt = await _safe(() => innerTube.searchMusic(trimmed, limit: limit));
        return SearchResults(
          tracks: deduplicateAndRankTracks(yt.tracks, trimmed),
          albums: yt.albums,
          artists: yt.artists,
          playlists: yt.playlists,
        );
      case SearchSourceFilter.youtubeVideos:
        final ytv = await _safe(() => innerTube.searchVideos(trimmed, limit: limit));
        return SearchResults(tracks: deduplicateAndRankTracks(ytv.tracks, trimmed));
      case SearchSourceFilter.soundcloud:
        final sc = await _safe(() => soundCloud.search(trimmed, limit: limit));
        return SearchResults(
          tracks: deduplicateAndRankTracks(sc.tracks, trimmed),
          playlists: sc.playlists,
        );
      case SearchSourceFilter.audius:
        final au = audius != null
            ? await _safe(() => audius!.search(trimmed, limit: limit))
            : const SearchResults();
        return SearchResults(
          tracks: deduplicateAndRankTracks(au.tracks, trimmed),
        );
      case SearchSourceFilter.local:
        return const SearchResults();
      case SearchSourceFilter.all:
        final futures = await Future.wait([
          localSearch != null ? localSearch!(trimmed) : Future.value(const <SonaTrack>[]),
          _safe(() => innerTube.searchWithMode(trimmed, limit: limit)),
          _safe(() => soundCloud.search(trimmed, limit: (limit ~/ 2).clamp(8, 15))),
          audius != null
              ? _safe(() => audius!.search(trimmed, limit: 8))
              : Future.value(const SearchResults()),
        ]);
        final locals = futures[0] as List<SonaTrack>;
        final yt = futures[1] as SearchResults;
        final sc = futures[2] as SearchResults;
        final au = futures[3] as SearchResults;

        final ranked = deduplicateAndRankTracks(
          [...locals, ...yt.tracks, ...sc.tracks, ...au.tracks],
          trimmed,
        );
        return SearchResults(
          tracks: ranked,
          albums: yt.albums,
          artists: yt.artists,
          playlists: [...yt.playlists, ...sc.playlists],
        );
    }
  }

  Future<SearchResults> _safe(Future<SearchResults> Function() fn) async {
    try {
      return await fn();
    } catch (_) {
      return const SearchResults();
    }
  }

  @override
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality) async {
    return (await resolveStream(track, quality))?.url;
  }

  @override
  void invalidateStreamCache(SonaTrack track, {String? failedRoute}) {
    if (audius?.supportsTrack(track) == true) {
      audius?.invalidateStreamCache(track, failedRoute: failedRoute);
      return;
    }
    if (soundCloud.supportsTrack(track)) {
      soundCloud.invalidateStreamCache(track, failedRoute: failedRoute);
      return;
    }
    if (failedRoute == 'soundcloud_fallback') {
      soundCloud.invalidateStreamCache(track, failedRoute: failedRoute);
    }
    innerTube.invalidateStreamCache(track, failedRoute: failedRoute);
  }

  @override
  Future<ResolvedStream?> resolveStream(
    SonaTrack track,
    StreamingQuality quality, {
    Set<String> excludeRoutes = const {},
  }) async {
    if (audius?.supportsTrack(track) == true) {
      return audius!.resolveStream(track, quality);
    }
    if (soundCloud.supportsTrack(track)) {
      return soundCloud.resolveStream(track, quality);
    }
    final ytStream = await innerTube.resolveStream(track, quality, excludeRoutes: excludeRoutes);
    if (ytStream != null && ytStream.url.isNotEmpty) return ytStream;

    // Cross-source fallback when InnerTube/Piped/Invidious are blocked (e.g. Android 4G).
    final queryParts = <String>[
      if (track.artist.trim().isNotEmpty && track.artist != 'Unknown Artist') track.artist.trim(),
      if (track.title.trim().isNotEmpty && track.title != 'Track') track.title.trim(),
    ];
    final fallbackQuery = queryParts.join(' ');
    if (fallbackQuery.isEmpty) return null;

    if (!excludeRoutes.contains('soundcloud_fallback')) {
      try {
        final scResults = await soundCloud.search(fallbackQuery, limit: 6);
        final matches = rankFallbackCandidates(track, scResults.tracks);
        for (final candidate in matches.take(2)) {
          final stream = await soundCloud.resolveStream(candidate, quality);
          if (stream != null && stream.url.isNotEmpty) {
            debugPrint(
              'CompositeMusicSource: SoundCloud fallback matched "${candidate.artist} - ${candidate.title}"',
            );
            return ResolvedStream(
              url: stream.url,
              codec: stream.codec,
              bitrateKbps: stream.bitrateKbps,
              sampleRate: stream.sampleRate,
              mimeType: stream.mimeType,
              isHls: stream.isHls,
              headers: stream.headers,
              routeName: 'soundcloud_fallback',
            );
          }
        }
      } catch (e) {
        debugPrint('CompositeMusicSource: SoundCloud fallback failed: $e');
      }
    }

    if (audius != null && !excludeRoutes.contains('audius_fallback')) {
      try {
        final auResults = await audius!.search(fallbackQuery, limit: 6);
        final matches = rankFallbackCandidates(track, auResults.tracks);
        for (final candidate in matches.take(2)) {
          final stream = await audius!.resolveStream(candidate, quality);
          if (stream != null && stream.url.isNotEmpty) {
            debugPrint(
              'CompositeMusicSource: Audius fallback matched "${candidate.artist} - ${candidate.title}"',
            );
            return ResolvedStream(
              url: stream.url,
              codec: stream.codec,
              bitrateKbps: stream.bitrateKbps,
              sampleRate: stream.sampleRate,
              mimeType: stream.mimeType,
              isHls: stream.isHls,
              headers: stream.headers,
              routeName: 'audius_fallback',
            );
          }
        }
      } catch (e) {
        debugPrint('CompositeMusicSource: Audius fallback failed: $e');
      }
    }
    return null;
  }

  @override
  Future<List<SonaTrack>> getAlbumTracks(String albumId) {
    if (albumId.startsWith('sc_pl_')) {
      return soundCloud.getAlbumTracks(albumId);
    }
    return innerTube.getAlbumTracks(albumId);
  }

  /// Level 1 cross-device auto-match: finds the best online match for a local
  /// track using minimal metadata (`artist + title`, duration ±10s) so it can
  /// play/download seamlessly with 0 bytes in R2.
  Future<SonaTrack?> findBestOnlineMatch(SonaTrack localTrack) async {
    final queryParts = <String>[
      if (localTrack.artist.trim().isNotEmpty &&
          localTrack.artist != 'Unknown Artist' &&
          !RegExp(r'^\d{1,2}:\d{2}(?::\d{2})?$').hasMatch(localTrack.artist.trim()))
        localTrack.artist.trim(),
      if (localTrack.title.trim().isNotEmpty && localTrack.title != 'Track')
        localTrack.title.trim(),
    ];
    final query = queryParts.join(' ');
    if (query.isEmpty) return null;

    try {
      final yt = await innerTube.searchWithMode(query, limit: 8);
      final ytRanked = rankFallbackCandidates(
        localTrack,
        yt.tracks,
        maxDurationDiffMs: 10000,
      );
      if (ytRanked.isNotEmpty) return ytRanked.first;
    } catch (e) {
      debugPrint('CompositeMusicSource: YT auto-match failed: $e');
    }

    try {
      final sc = await soundCloud.search(query, limit: 6);
      final scRanked = rankFallbackCandidates(
        localTrack,
        sc.tracks,
        maxDurationDiffMs: 10000,
      );
      if (scRanked.isNotEmpty) return scRanked.first;
    } catch (e) {
      debugPrint('CompositeMusicSource: SC auto-match failed: $e');
    }

    if (audius != null) {
      try {
        final au = await audius!.search(query, limit: 6);
        final auRanked = rankFallbackCandidates(
          localTrack,
          au.tracks,
          maxDurationDiffMs: 10000,
        );
        if (auRanked.isNotEmpty) return auRanked.first;
      } catch (e) {
        debugPrint('CompositeMusicSource: Audius auto-match failed: $e');
      }
    }
    return null;
  }
}

/// Filters and ranks cross-source fallback candidates (SoundCloud/Audius) by
/// normalized `artist + title` token overlap and duration similarity.
/// Rejects 30-second previews when targeting full-length tracks.
@visibleForTesting
List<SonaTrack> rankFallbackCandidates(
  SonaTrack target,
  List<SonaTrack> candidates, {
  int maxDurationDiffMs = 15000,
}) {
  final targetTitle = normalizeTrackText(target.title);
  final targetArtist = normalizeTrackText(target.artist);
  final targetTitleTokens = targetTitle.split(' ').where((w) => w.length > 1).toSet();
  final targetAllTokens = '$targetArtist $targetTitle'
      .split(' ')
      .where((w) => w.length > 1)
      .toSet();
  if (targetAllTokens.isEmpty) return const [];

  final scored = <(int, SonaTrack)>[];
  for (final cand in candidates) {
    if (target.durationMs > 0 && cand.durationMs > 0) {
      if (target.durationMs > 45000 && cand.durationMs <= 35000) continue;
      if ((cand.durationMs - target.durationMs).abs() > maxDurationDiffMs) continue;
    }

    final candTitle = normalizeTrackText(cand.title);
    final candArtist = normalizeTrackText(cand.artist);
    final candAllTokens = '$candArtist $candTitle'
        .split(' ')
        .where((w) => w.length > 1)
        .toSet();
    final candTitleTokens = candTitle.split(' ').where((w) => w.length > 1).toSet();

    final titleOverlap = targetTitleTokens.intersection(candAllTokens).length;
    final allOverlap = targetAllTokens.intersection(candAllTokens).length;
    final ratio = allOverlap / targetAllTokens.length;
    if (titleOverlap == 0 && ratio < 0.4) continue;

    var score = allOverlap * 20;
    if (targetTitle.isNotEmpty && candTitle == targetTitle) score += 60;
    if (targetTitleTokens.isNotEmpty &&
        targetTitleTokens.intersection(candTitleTokens).length == targetTitleTokens.length) {
      score += 40;
    }
    if (targetArtist.isNotEmpty &&
        (candArtist.contains(targetArtist) || targetArtist.contains(candArtist))) {
      score += 30;
    }
    if (target.durationMs > 0 && cand.durationMs > 0) {
      final diffSec = (cand.durationMs - target.durationMs).abs() ~/ 1000;
      score += (15 - diffSec).clamp(0, 15);
    }
    scored.add((score, cand));
  }

  scored.sort((a, b) => b.$1.compareTo(a.$1));
  return scored.map((e) => e.$2).toList(growable: false);
}

/// Returns the single best cross-source fallback match or `null`.
@visibleForTesting
SonaTrack? selectBestFallbackCandidate(SonaTrack target, List<SonaTrack> candidates) {
  final ranked = rankFallbackCandidates(target, candidates);
  return ranked.isEmpty ? null : ranked.first;
}

/// Normalizes track titles/artists for deduplication and fuzzy matching.
String normalizeTrackText(String text) {
  var s = text.toLowerCase();
  s = s.replaceAll(RegExp(r'\b(feat|ft|featuring)\.?\b.*'), '');
  s = s.replaceAll(
    RegExp(
      r'[\(\[\{]\s*(official\s+(music\s+)?(audio|video|visualizer|lyric\s+video|lyrics?)|lyric\s+video|lyrics?|audio|video|music\s+video|visualizer|hd|hq|4k|prod\.?[^)\]]*)\s*[\)\]\}]',
    ),
    '',
  );
  s = s.replaceAll(RegExp(r'[^\p{L}\p{N}\s]+', unicode: true), ' ');
  s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return s;
}

/// Preserves distinct remix/slowed/cover/live variants during deduplication.
String _variantSignature(String title) {
  final lower = title.toLowerCase();
  final tags = <String>[];
  for (final k in const [
    'remix',
    'slowed',
    'reverb',
    'sped up',
    'nightcore',
    'acoustic',
    'live',
    'cover',
    'instrumental',
    'karaoke',
    'extended',
    'vip',
    'edit',
    'flip',
    'bootleg',
    'ремикс',
    'кавер',
    'лайв',
  ]) {
    if (lower.contains(k)) tags.add(k);
  }
  return tags.join(',');
}

/// Deduplicates tracks by exact ID and normalized (artist, title, variant),
/// then ranks exact matches and high token-overlap hits first.
List<SonaTrack> deduplicateAndRankTracks(List<SonaTrack> tracks, String query) {
  final seenIds = <String>{};
  final seenKeys = <String>{};
  final deduped = <SonaTrack>[];

  for (final t in tracks) {
    if (!seenIds.add(t.id)) continue;
    final normTitle = normalizeTrackText(t.title);
    final normArtist = normalizeTrackText(t.artist);
    final variant = _variantSignature(t.title);
    final key = '$normArtist|$normTitle|$variant';
    if (normTitle.isNotEmpty && !seenKeys.add(key)) {
      continue;
    }
    deduped.add(t);
  }

  final normQuery = normalizeTrackText(query);
  if (normQuery.isEmpty) return deduped;
  final queryTokens = normQuery.split(' ').where((w) => w.length > 1).toSet();

  int score(SonaTrack t) {
    var s = 0;
    final nt = normalizeTrackText(t.title);
    final na = normalizeTrackText(t.artist);
    final combined = '$na $nt';

    if (nt == normQuery) {
      s += 120;
    } else if (na == normQuery) {
      s += 100;
    } else if (combined == normQuery) {
      s += 130;
    } else if (nt.contains(normQuery) || normQuery.contains(nt) && nt.length >= 3) {
      s += 70;
    } else if (combined.contains(normQuery)) {
      s += 55;
    }

    if (queryTokens.isNotEmpty) {
      final trackTokens = combined.split(' ').where((w) => w.length > 1).toSet();
      final overlap = queryTokens.intersection(trackTokens).length;
      s += (overlap * 25) ~/ queryTokens.length;
    }

    if (t.sourceType == TrackSourceType.local) s += 12;
    if (!t.isVideoTrack && t.id.startsWith('yt_')) s += 8;
    if (t.isFavorite) s += 5;
    if (t.isOfflineAvailable) s += 4;
    return s;
  }

  final indexed = List<(int, int, SonaTrack)>.generate(
    deduped.length,
    (i) => (score(deduped[i]), i, deduped[i]),
  );
  indexed.sort((a, b) {
    final cmp = b.$1.compareTo(a.$1);
    return cmp != 0 ? cmp : a.$2.compareTo(b.$2);
  });
  return indexed.map((e) => e.$3).toList(growable: false);
}
