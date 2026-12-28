import 'package:sona/core/models/sona_models.dart';

/// Resolved audio stream URL paired with honest codec and bitrate metadata.
class ResolvedStream {
  const ResolvedStream({
    required this.url,
    required this.codec,
    this.bitrateKbps,
    this.sampleRate,
    this.mimeType,
    this.isHls = false,
    this.headers = const {},
  });

  final String url;
  final String codec;
  final int? bitrateKbps;
  final int? sampleRate;
  final String? mimeType;
  final bool isHls;
  final Map<String, String> headers;
}

/// Remote playlist metadata and tracks returned by URL import / browse APIs.
class FetchedRemotePlaylist {
  const FetchedRemotePlaylist({
    required this.id,
    required this.title,
    this.artworkUrl,
    this.tracks = const [],
  });

  final String id;
  final String title;
  final String? artworkUrl;
  final List<SonaTrack> tracks;
}

/// Abstract interface for online or local music providers.
abstract class MusicSource {
  String get id;
  String get displayName;

  bool supportsTrack(SonaTrack track) => true;

  Future<SearchResults> search(String query, {int limit = 20});
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality);
  Future<ResolvedStream?> resolveStream(SonaTrack track, StreamingQuality quality) async {
    final url = await resolveStreamUrl(track, quality);
    if (url == null || url.isEmpty) return null;
    return ResolvedStream(url: url, codec: track.format, bitrateKbps: track.bitrateKbps);
  }
  Future<List<SonaTrack>> getAlbumTracks(String albumId);
}
