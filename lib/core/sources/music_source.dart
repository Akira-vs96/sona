import 'package:sona/core/models/sona_models.dart';

/// Resolved audio stream URL paired with honest codec and bitrate metadata.
class ResolvedStream {
  const ResolvedStream({
    required this.url,
    required this.codec,
    this.bitrateKbps,
    this.sampleRate,
    this.mimeType,
  });

  final String url;
  final String codec;
  final int? bitrateKbps;
  final int? sampleRate;
  final String? mimeType;
}

/// Abstract interface for online or local music providers.
abstract class MusicSource {
  String get id;
  String get displayName;

  Future<SearchResults> search(String query, {int limit = 20});
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality);
  Future<ResolvedStream?> resolveStream(SonaTrack track, StreamingQuality quality) async {
    final url = await resolveStreamUrl(track, quality);
    if (url == null || url.isEmpty) return null;
    return ResolvedStream(url: url, codec: track.format, bitrateKbps: track.bitrateKbps);
  }
  Future<List<SonaTrack>> getAlbumTracks(String albumId);
}
