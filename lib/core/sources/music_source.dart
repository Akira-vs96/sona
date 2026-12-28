import 'package:sona/core/models/sona_models.dart';

/// Abstract interface for online or local music providers.
abstract class MusicSource {
  String get id;
  String get displayName;

  Future<SearchResults> search(String query, {int limit = 20});
  Future<String?> resolveStreamUrl(SonaTrack track, StreamingQuality quality);
  Future<List<SonaTrack>> getAlbumTracks(String albumId);
}
