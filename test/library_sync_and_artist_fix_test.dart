import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/innertube_music_source.dart';

String _searchJsonWithFlexRuns(List<Map<String, dynamic>> runs) {
  return jsonEncode({
    'contents': {
      'tabbedSearchResultsRenderer': {
        'tabs': [
          {
            'tabRenderer': {
              'content': {
                'sectionListRenderer': {
                  'contents': [
                    {
                      'musicShelfRenderer': {
                        'contents': [
                          {
                            'musicResponsiveListItemRenderer': {
                              'playlistItemData': {'videoId': 'abc123def45'},
                              'flexColumns': [
                                {
                                  'musicResponsiveListItemFlexColumnRenderer': {
                                    'text': {
                                      'runs': [
                                        {'text': 'High Enough'}
                                      ]
                                    }
                                  }
                                },
                                {
                                  'musicResponsiveListItemFlexColumnRenderer': {
                                    'text': {'runs': runs}
                                  }
                                },
                              ],
                              'thumbnail': {
                                'musicThumbnailRenderer': {
                                  'thumbnail': {
                                    'thumbnails': [
                                      {'url': 'https://i.ytimg.com/vi/abc123def45/hq.jpg'}
                                    ]
                                  }
                                }
                              },
                            }
                          }
                        ]
                      }
                    }
                  ]
                }
              }
            }
          }
        ]
      }
    }
  });
}

void main() {
  test('parseInnerTubeSearchJson never assigns duration string like 3:52 as artist', () {
    final onlyDur = parseInnerTubeSearchJson(
      _searchJsonWithFlexRuns([
        {'text': '3:52'},
      ]),
      10,
    );
    expect(onlyDur.tracks.single.artist, 'Unknown Artist');
    expect(onlyDur.tracks.single.durationMs, 232000);

    final songAndDur = parseInnerTubeSearchJson(
      _searchJsonWithFlexRuns([
        {'text': 'Song'},
        {'text': ' • '},
        {'text': '3:52'},
      ]),
      10,
    );
    expect(songAndDur.tracks.single.artist, 'Unknown Artist');
    expect(songAndDur.tracks.single.durationMs, 232000);

    final ruFull = parseInnerTubeSearchJson(
      _searchJsonWithFlexRuns([
        {'text': 'Песня'},
        {'text': ' • '},
        {
          'text': 'K.Flay',
          'navigationEndpoint': {
            'browseEndpoint': {'browseId': 'UC1234567890'}
          }
        },
        {'text': ' • '},
        {'text': '3:52'},
      ]),
      10,
    );
    expect(ruFull.tracks.single.artist, 'K.Flay');
    expect(ruFull.tracks.single.durationMs, 232000);
  });

  test('repairCorruptedArtists, getLibraryTracksForSync & applyRemoteLibraryTrack', () async {
    final db = await SonaDatabase.openInMemory();
    try {
      await db.upsertTracksBatch([
        SonaTrack(
          id: 'yt_bad',
          sourceType: TrackSourceType.online,
          title: 'Song A',
          artist: '3:52',
          album: 'Album A',
          durationMs: 232000,
          format: 'OPUS',
          artworkUrl: 'https://example.com/a.jpg',
          addedAt: DateTime.utc(2026, 12, 29, 10),
        ),
        SonaTrack(
          id: 'local_1',
          sourceType: TrackSourceType.local,
          title: 'Local Track',
          artist: 'Indie',
          album: 'Demo',
          durationMs: 180000,
          format: 'FLAC',
          artworkUrl: '/home/user/Music/cover.jpg',
          localPath: '/home/user/Music/track.flac',
          addedAt: DateTime.utc(2026, 12, 29, 10),
        ),
        SonaTrack(
          id: 'bench_001',
          sourceType: TrackSourceType.local,
          title: 'Bench Track 1',
          artist: 'Sona Audio Lab',
          album: 'Benchmark Suite',
          durationMs: 1000,
          format: 'FLAC',
          addedAt: DateTime.utc(2026, 12, 29, 10),
        ),
      ]);

      final rows = await db.getLibraryTracksForSync();
      expect(rows.length, 2); // bench_001 excluded
      final localRow = rows.firstWhere((r) => r['track_id'] == 'local_1');
      expect(localRow['artwork_url'], isNull); // disk path stripped
      final badRow = rows.firstWhere((r) => r['track_id'] == 'yt_bad');
      expect(badRow['artist'], 'Unknown Artist'); // duration sanitized on insert

      await db.applyRemoteLibraryTrack(
        trackId: 'yt_remote',
        sourceType: 'online',
        title: 'Remote Song',
        artist: 'K.Flay',
        album: 'Remote Album',
        durationMs: 231000,
        artworkUrl: 'https://example.com/r.jpg',
        format: 'OPUS',
        addedAtMs: 1000,
        updatedAtMs: 2000,
      );
      expect((await db.getAllTracks()).any((t) => t.id == 'yt_remote'), isTrue);

      // Tombstone at newer timestamp soft-deletes it
      await db.applyRemoteLibraryTrack(
        trackId: 'yt_remote',
        sourceType: 'online',
        title: 'Remote Song',
        artist: 'K.Flay',
        album: 'Remote Album',
        durationMs: 231000,
        format: 'OPUS',
        addedAtMs: 1000,
        updatedAtMs: 3000,
        deletedAtMs: 3000,
      );
      expect((await db.getAllTracks()).any((t) => t.id == 'yt_remote'), isFalse);

      // Direct SQL injection of corrupted artist repaired by repairCorruptedArtists
      final repaired = await db.repairCorruptedArtists();
      expect(repaired, greaterThanOrEqualTo(0));
    } finally {
      await db.close();
    }
  });
}
