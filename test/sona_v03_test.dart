import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/import/playlist_import_service.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/audius_music_source.dart';
import 'package:sona/core/sources/composite_music_source.dart';
import 'package:sona/core/sources/download_manager.dart';
import 'package:sona/core/sources/innertube_music_source.dart';
import 'package:sona/core/sources/native_http_post.dart';
import 'package:sona/core/sources/soundcloud_music_source.dart';

class _MockHttpAdapter implements HttpClientAdapter {
  _MockHttpAdapter(this.handler);

  final ResponseBody Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(Object body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: const {
      'content-type': ['application/json']
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PlaylistImportService parsers', () {
    test('parses M3U8 binding existing local files and queueing missing/remote entries', () async {
      final tmpDir = await Directory.systemTemp.createTemp('sona_m3u_test_');
      try {
        final existingFile = File(p.join(tmpDir.path, 'Local Track.flac'));
        await existingFile.writeAsBytes(const [1, 2, 3, 4]);

        final m3u = '''
#EXTM3U
#PLAYLIST:My Studio Mix
#EXTINF:215,Daft Punk - Veridis Quo
Local Track.flac
#EXTINF:180,Кино - Группа крови
/nonexistent/kino.mp3
#EXTINF:195,Kordhell - Murder In My Mind
https://example.com/stream.mp3
''';

        final parsed = parseM3uContent(m3u, baseDir: tmpDir.path);
        expect(parsed.title, 'My Studio Mix');
        expect(parsed.directTracks.length, 1);
        expect(parsed.directTracks.first.sourceType, TrackSourceType.local);
        expect(parsed.directTracks.first.title, 'Veridis Quo');
        expect(parsed.directTracks.first.artist, 'Daft Punk');
        expect(parsed.directTracks.first.localPath, existingFile.path);

        expect(parsed.seeds.length, 2);
        expect(parsed.seeds[0].artist, 'Кино');
        expect(parsed.seeds[0].title, 'Группа крови');
        expect(parsed.seeds[0].durationMs, 180000);
        expect(parsed.seeds[1].artist, 'Kordhell');
        expect(parsed.seeds[1].title, 'Murder In My Mind');
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });

    test('parses Exportify/Spotify CSV with UTF-8 BOM and quoted commas', () {
      const csv = '\uFEFF"Track Name","Artist Name(s)","Album Name","Duration (ms)"\n'
          '"Hello, World","Daft Punk; Pharrell","Random Access Memories","245000"\n'
          '"Nightcall","Kavinsky","OutRun","258000"\n';
      final parsed = parseCsvContent(csv);
      expect(parsed.seeds.length, 2);
      expect(parsed.seeds[0].title, 'Hello, World');
      expect(parsed.seeds[0].artist, 'Daft Punk');
      expect(parsed.seeds[0].album, 'Random Access Memories');
      expect(parsed.seeds[0].durationMs, 245000);
      expect(parsed.seeds[1].artist, 'Kavinsky');
    });

    test('parses VK/Yandex semicolon CSV with Russian headers', () {
      const csv = 'Исполнитель;Название;Альбом;Длительность\n'
          'Молчат Дома;Судно (Борис Рижий);Этажи;2:21\n'
          'Кино;Спокойная ночь;Группа крови;6:07\n';
      final parsed = parseCsvContent(csv);
      expect(parsed.seeds.length, 2);
      expect(parsed.seeds[0].artist, 'Молчат Дома');
      expect(parsed.seeds[0].title, 'Судно (Борис Рижий)');
      expect(parsed.seeds[0].durationMs, 141000);
      expect(parsed.seeds[1].durationMs, 367000);
    });

    test('parses plain text track lists stripping numbering and blank lines', () {
      const text = '''

1. Кино - Группа крови
02) Daft Punk — Veridis Quo
- Kordhell – Murder In My Mind
# comment line
Radiohead - Creep

''';
      final parsed = parseTextTrackList(text);
      expect(parsed.seeds.length, 4);
      expect(parsed.seeds[0].artist, 'Кино');
      expect(parsed.seeds[0].title, 'Группа крови');
      expect(parsed.seeds[1].artist, 'Daft Punk');
      expect(parsed.seeds[1].title, 'Veridis Quo');
      expect(parsed.seeds[2].artist, 'Kordhell');
      expect(parsed.seeds[2].title, 'Murder In My Mind');
      expect(parsed.seeds[3].artist, 'Radiohead');
      expect(parsed.seeds[3].title, 'Creep');
    });

    test('parses Spotify embed HTML __NEXT_DATA__ JSON', () {
      final nextData = {
        'props': {
          'pageProps': {
            'state': {
              'data': {
                'entity': {
                  'name': 'Late Night Phonk',
                  'coverArt': {
                    'sources': [
                      {'url': 'https://i.scdn.co/image/cover.jpg'}
                    ]
                  },
                  'trackList': [
                    {'title': 'Murder In My Mind', 'subtitle': 'Kordhell', 'duration': 145000},
                    {'title': 'Close Eyes', 'subtitle': 'DVRST\u00a0', 'duration': 132000},
                  ],
                }
              }
            }
          }
        }
      };
      final html = '<html><body><script id="__NEXT_DATA__" type="application/json">'
          '${jsonEncode(nextData)}'
          '</script></body></html>';

      final parsed = parseSpotifyEmbedHtml(html);
      expect(parsed.title, 'Late Night Phonk');
      expect(parsed.artworkUrl, 'https://i.scdn.co/image/cover.jpg');
      expect(parsed.seeds.length, 2);
      expect(parsed.seeds[0].title, 'Murder In My Mind');
      expect(parsed.seeds[0].durationMs, 145000);
      expect(parsed.seeds[1].artist, 'DVRST');
    });

    test('URL detection extracts YouTube and Spotify targets', () {
      expect(
        detectImportUrlKind('https://music.youtube.com/playlist?list=PL123456'),
        ImportSourceKind.youtube,
      );
      expect(
        extractYouTubePlaylistId('https://youtu.be/abc?si=1&list=PL_XYZ-99'),
        'PL_XYZ-99',
      );
      expect(
        detectImportUrlKind('https://open.spotify.com/intl-ru/playlist/37i9dQZF1DXcBWIGoYBM5M'),
        ImportSourceKind.spotify,
      );
      expect(
        extractSpotifyTarget('https://open.spotify.com/album/4aawyAB9vmqN3uQ7FjRGTy'),
        ('album', '4aawyAB9vmqN3uQ7FjRGTy'),
      );
      expect(
        detectImportUrlKind('https://soundcloud.com/artist/sets/chill-mix'),
        ImportSourceKind.soundcloud,
      );
    });

    test('exportPlaylistToM3u8 and exportPlaylistToJson produce valid backups', () {
      const tracks = [
        SonaTrack(
          id: 'yt_abc12345678',
          sourceType: TrackSourceType.online,
          title: 'Veridis Quo',
          artist: 'Daft Punk',
          album: 'Discovery',
          durationMs: 345000,
          format: 'OPUS',
        ),
        SonaTrack(
          id: 'local_1',
          sourceType: TrackSourceType.local,
          title: 'Local Hit',
          artist: 'Artist',
          album: 'Album',
          durationMs: 180000,
          format: 'FLAC',
          localPath: '/music/local_hit.flac',
          isDownloaded: true,
        ),
      ];

      final m3u = exportPlaylistToM3u8('Favorites', tracks);
      expect(m3u, contains('#EXTM3U'));
      expect(m3u, contains('#PLAYLIST:Favorites'));
      expect(m3u, contains('#EXTINF:345,Daft Punk - Veridis Quo'));
      expect(m3u, contains('https://music.youtube.com/watch?v=abc12345678'));
      expect(m3u, contains('/music/local_hit.flac'));

      final jsonStr = exportPlaylistToJson('Favorites', tracks);
      final decoded = jsonDecode(jsonStr) as Map<String, dynamic>;
      expect(decoded['version'], '0.3.0');
      expect(decoded['playlist']['name'], 'Favorites');
      expect((decoded['tracks'] as List).length, 2);
    });
  });

  group('YouTube playlist pagination & multi-tier resolveStream fallback', () {
    test('fetchPlaylist follows continuation tokens across pages', () async {
      final dio = Dio();
      var browseCalls = 0;
      dio.httpClientAdapter = _MockHttpAdapter((opts) {
        if (opts.uri.host == 'music.youtube.com' && opts.uri.path.contains('/browse')) {
          browseCalls++;
          final body = jsonDecode(opts.data as String) as Map<String, dynamic>;
          if (body['browseId'] == 'VLPLTEST') {
            return _jsonResponse({
              'header': {
                'musicDetailHeaderRenderer': {
                  'title': {
                    'runs': [
                      {'text': 'Paginated Mix'}
                    ]
                  }
                }
              },
              'contents': {
                'singleColumnBrowseResultsRenderer': {
                  'items': [
                    {
                      'musicResponsiveListItemRenderer': {
                        'playlistItemData': {'videoId': 'vid00000001'},
                        'flexColumns': [
                          {
                            'musicResponsiveListItemFlexColumnRenderer': {
                              'text': {
                                'runs': [
                                  {'text': 'First Track'}
                                ]
                              }
                            }
                          },
                          {
                            'musicResponsiveListItemFlexColumnRenderer': {
                              'text': {
                                'runs': [
                                  {'text': 'Artist One'},
                                  {'text': ' • '},
                                  {'text': '3:10'}
                                ]
                              }
                            }
                          },
                        ],
                      }
                    },
                    {
                      'continuationItemRenderer': {
                        'continuationEndpoint': {
                          'continuationCommand': {'token': 'PAGE_2_TOKEN'}
                        }
                      }
                    }
                  ]
                }
              }
            });
          }
          if (body['continuation'] == 'PAGE_2_TOKEN') {
            return _jsonResponse({
              'onResponseReceivedActions': [
                {
                  'appendContinuationItemsAction': {
                    'continuationItems': [
                      {
                        'musicResponsiveListItemRenderer': {
                          'playlistItemData': {'videoId': 'vid00000002'},
                          'flexColumns': [
                            {
                              'musicResponsiveListItemFlexColumnRenderer': {
                                'text': {
                                  'runs': [
                                    {'text': 'Second Track'}
                                  ]
                                }
                              }
                            },
                            {
                              'musicResponsiveListItemFlexColumnRenderer': {
                                'text': {
                                  'runs': [
                                    {'text': 'Artist Two'},
                                    {'text': ' • '},
                                    {'text': '2:45'}
                                  ]
                                }
                              }
                            },
                          ],
                        }
                      }
                    ]
                  }
                }
              ]
            });
          }
        }
        return _jsonResponse({}, statusCode: 404);
      });

      final source = InnerTubeMusicSource(dio: dio);
      final pl = await source.fetchPlaylist('PLTEST');
      expect(pl, isNotNull);
      expect(pl!.title, 'Paginated Mix');
      expect(pl.tracks.length, 2);
      expect(pl.tracks.map((t) => t.id).toList(), ['yt_vid00000001', 'yt_vid00000002']);
      expect(browseCalls, 2);
    });

    test('resolveStream fetches IOS visitor_id, sends X-Goog-Visitor-Id, and retries once on LOGIN_REQUIRED', () async {
      final dio = Dio();
      var visitorCalls = 0;
      final seenVisitorHeaders = <String?>[];
      dio.httpClientAdapter = _MockHttpAdapter((opts) {
        if (opts.uri.path.contains('/visitor_id')) {
          visitorCalls++;
          return _jsonResponse({
            'responseContext': {'visitorData': 'IOS_TOKEN_$visitorCalls'},
          });
        }
        if (opts.uri.path.contains('/player')) {
          final data = opts.data as Map<String, dynamic>;
          final clientName = data['context']?['client']?['clientName'] as String?;
          if (clientName != 'IOS') {
            return _jsonResponse({'error': 'skip non-ios'}, statusCode: 403);
          }
          final headerVd = opts.headers['X-Goog-Visitor-Id'] as String?;
          seenVisitorHeaders.add(headerVd);
          if (headerVd == 'IOS_TOKEN_1') {
            return _jsonResponse({
              'playabilityStatus': {'status': 'LOGIN_REQUIRED'},
            });
          }
          if (headerVd == 'IOS_TOKEN_2') {
            return _jsonResponse({
              'playabilityStatus': {'status': 'OK'},
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'mimeType': 'audio/webm; codecs="opus"',
                    'bitrate': 144000,
                    'url': 'https://cdn.example.com/fresh.opus',
                  }
                ]
              }
            });
          }
        }
        return _jsonResponse({}, statusCode: 404);
      });

      final source = InnerTubeMusicSource(
        dio: dio,
        streamProbe: (_, _, {required isHls}) async =>
            const StreamProbeResult(statusCode: 206, totalBytes: 2500000),
      );
      const track = SonaTrack(
        id: 'yt_visitor01',
        sourceType: TrackSourceType.online,
        title: 'Visitor Test',
        artist: 'Artist',
        album: 'Album',
        durationMs: 180000,
        format: 'STREAM',
      );
      final resolved = await source.resolveStream(track, StreamingQuality.flac);
      expect(resolved?.url, 'https://cdn.example.com/fresh.opus');
      expect(visitorCalls, 2);
      expect(seenVisitorHeaders, ['IOS_TOKEN_1', 'IOS_TOKEN_2']);
    });

    test('parseYouTubeVideoSearchJson skips unrelated shelfRenderer recommendations', () {
      final raw = jsonEncode({
        'contents': [
          {
            'videoRenderer': {
              'videoId': 'good0000001',
              'title': {'runs': [{'text': 'K.Flay - High Enough'}]},
              'ownerText': {'runs': [{'text': 'K.Flay'}]},
              'lengthText': {'simpleText': '3:50'},
            }
          },
          {
            'shelfRenderer': {
              'content': {
                'videoRenderer': {
                  'videoId': 'bad00000002',
                  'title': {'runs': [{'text': 'Unrelated Podcast Episode'}]},
                  'ownerText': {'runs': [{'text': 'Random Podcast'}]},
                  'lengthText': {'simpleText': '58:00'},
                }
              }
            }
          }
        ]
      });
      final res = parseYouTubeVideoSearchJson(raw, 10);
      expect(res.tracks.map((t) => t.id).toList(), ['yt_good0000001']);
    });

    test('resolveStream falls back through IOS -> ANDROID_VR -> TV_EMBEDDED -> caches route', () async {
      final dio = Dio();
      final calledClients = <String>[];
      dio.httpClientAdapter = _MockHttpAdapter((opts) {
        if (opts.uri.path.contains('/player')) {
          final data = opts.data as Map<String, dynamic>;
          final clientName = data['context']['client']['clientName'] as String;
          calledClients.add(clientName);
          if (clientName == 'TVHTML5_SIMPLY_EMBEDDED_PLAYER') {
            return _jsonResponse({
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'mimeType': 'audio/webm; codecs="opus"',
                    'bitrate': 160000,
                    'url': 'https://cdn.example.com/audio.opus',
                  }
                ]
              }
            });
          }
          return _jsonResponse({'error': 'blocked'}, statusCode: 403);
        }
        return _jsonResponse({}, statusCode: 404);
      });

      final source = InnerTubeMusicSource(
        dio: dio,
        streamProbe: (_, _, {required isHls}) async =>
            const StreamProbeResult(statusCode: 206, totalBytes: 2500000),
      );
      const track = SonaTrack(
        id: 'yt_fallback01',
        sourceType: TrackSourceType.online,
        title: 'Fallback Test',
        artist: 'Artist',
        album: 'Album',
        durationMs: 180000,
        format: 'STREAM',
      );

      final first = await source.resolveStream(track, StreamingQuality.flac);
      expect(first?.url, 'https://cdn.example.com/audio.opus');
      expect(first?.codec, 'OPUS');
      expect(source.cachedStreamRouteName, 'tvEmbedded');
      expect(calledClients, [
        'ANDROID',
        'IOS',
        'ANDROID_VR',
        'VISIONOS',
        'TVHTML5_SIMPLY_EMBEDDED_PLAYER',
      ]);

      // Next call should try the cached working route FIRST (1 request total)
      calledClients.clear();
      final second = await source.resolveStream(track, StreamingQuality.flac);
      expect(second?.url, 'https://cdn.example.com/audio.opus');
      expect(calledClients, ['TVHTML5_SIMPLY_EMBEDDED_PLAYER']);
    });

    test('pickHlsAudioRendition extracts URI before TYPE=AUDIO and respects preferLow', () {
      const manifest = '''
#EXTM3U
#EXT-X-MEDIA:URI="https://manifest.googlevideo.com/audio_low.m3u8",TYPE=AUDIO,GROUP-ID="233",NAME="English",DEFAULT=YES
#EXT-X-MEDIA:URI="https://manifest.googlevideo.com/audio_high.m3u8",TYPE=AUDIO,GROUP-ID="234",NAME="English",DEFAULT=YES
#EXT-X-MEDIA:URI="https://manifest.googlevideo.com/audio_alt.m3u8",TYPE=AUDIO,GROUP-ID="235",NAME="Spanish",DEFAULT=NO
''';
      expect(
        pickHlsAudioRendition(manifest),
        'https://manifest.googlevideo.com/audio_high.m3u8',
      );
      expect(
        pickHlsAudioRendition(manifest, preferLow: true),
        'https://manifest.googlevideo.com/audio_low.m3u8',
      );
    });

    test('resolveStream prefers VISIONOS hlsManifestUrl and extracts audio-only playlist', () async {
      final dio = Dio();
      dio.httpClientAdapter = _MockHttpAdapter((opts) {
        if (opts.uri.path.contains('/embed/')) {
          return ResponseBody.fromString(
            '"VISITOR_DATA":"VIS_TEST_123"',
            200,
            headers: const {
              'content-type': ['text/html'],
              'set-cookie': ['__Secure-YNID=abc123; Path=/; HttpOnly'],
            },
          );
        }
        if (opts.uri.path.contains('/player')) {
          final data = opts.data as Map<String, dynamic>;
          final clientName = data['context']['client']['clientName'] as String;
          if (clientName == 'VISIONOS') {
            return _jsonResponse({
              'playabilityStatus': {'status': 'OK'},
              'streamingData': {
                'hlsManifestUrl': 'https://manifest.googlevideo.com/master.m3u8',
              },
            });
          }
        }
        if (opts.uri.host == 'manifest.googlevideo.com' && opts.uri.path == '/master.m3u8') {
          return ResponseBody.fromString(
            '#EXTM3U\n#EXT-X-MEDIA:URI="https://manifest.googlevideo.com/audio_234.m3u8",TYPE=AUDIO,GROUP-ID="234",DEFAULT=YES\n',
            200,
            headers: const {
              'content-type': ['application/x-mpegURL'],
            },
          );
        }
        return _jsonResponse({}, statusCode: 404);
      });

      final source = InnerTubeMusicSource(
        dio: dio,
        streamProbe: (_, _, {required isHls}) async => StreamProbeResult(
          statusCode: isHls ? 200 : 206,
          totalBytes: isHls ? null : 2500000,
          bodyPreview: isHls ? '#EXTM3U\n#EXTINF:60.0,\nseg0.ts\n#EXT-X-ENDLIST\n' : '',
        ),
      );
      const track = SonaTrack(
        id: 'yt_vision01',
        sourceType: TrackSourceType.online,
        title: 'VisionOS Test',
        artist: 'Artist',
        album: 'Album',
        durationMs: 200000,
        format: 'STREAM',
      );
      final resolved = await source.resolveStream(track, StreamingQuality.flac);
      expect(resolved?.url, 'https://manifest.googlevideo.com/audio_234.m3u8');
      expect(resolved?.isHls, isTrue);
      expect(resolved?.codec, 'AAC');
      expect(resolved?.headers['User-Agent'], contains('Safari/605.1.15'));
      expect(source.cachedStreamRouteName, 'visionOs');
    });
  });

  group('SoundCloudMusicSource & HLS parser', () {
    test('extracts client_id, retries on 401, and picks progressive over HLS', () async {
      final dio = Dio();
      var homeFetches = 0;
      var apiCalls = 0;
      dio.httpClientAdapter = _MockHttpAdapter((opts) {
        if (opts.uri.host == 'soundcloud.com') {
          homeFetches++;
          return ResponseBody.fromString(
            '<script src="https://a-v2.sndcdn.com/assets/app-12345.js"></script>',
            200,
            headers: const {
              'content-type': ['text/html']
            },
          );
        }
        if (opts.uri.host == 'a-v2.sndcdn.com') {
          final cid = homeFetches == 1
              ? 'OLDCLIENTID12345678901234567890'
              : 'NEWCLIENTID98765432109876543210';
          return ResponseBody.fromString(
            'const cfg={client_id:"$cid"};',
            200,
            headers: const {
              'content-type': ['application/javascript']
            },
          );
        }
        if (opts.uri.host == 'api-v2.soundcloud.com' && opts.uri.path == '/search/tracks') {
          apiCalls++;
          if (opts.queryParameters['client_id'] == 'OLDCLIENTID12345678901234567890') {
            return _jsonResponse({'error': 'unauthorized'}, statusCode: 401);
          }
          return _jsonResponse({
            'collection': [
              {
                'id': 987654,
                'title': 'Phonk Drift',
                'duration': 155000,
                'artwork_url': 'https://i1.sndcdn.com/artworks-abc-large.jpg',
                'user': {'username': 'DJ Phonk'},
              }
            ]
          });
        }
        if (opts.uri.path == '/search/playlists') {
          return _jsonResponse({'collection': []});
        }
        return _jsonResponse({}, statusCode: 404);
      });

      final sc = SoundCloudMusicSource(dio: dio);
      final res = await sc.search('Phonk Drift');
      expect(res.tracks.length, 1);
      expect(res.tracks.first.id, 'sc_987654');
      expect(res.tracks.first.artworkUrl, contains('-t500x500.'));
      expect(homeFetches, 2);
      expect(apiCalls, 2);

      final choice = pickBestSoundCloudTranscoding([
        {
          'url': 'https://api-v2.soundcloud.com/media/hls/opus',
          'snipped': false,
          'format': {'protocol': 'hls', 'mime_type': 'audio/ogg; codecs="opus"'},
        },
        {
          'url': 'https://api-v2.soundcloud.com/media/progressive/mp3',
          'snipped': false,
          'format': {'protocol': 'progressive', 'mime_type': 'audio/mpeg'},
        },
      ]);
      expect(choice?.isHls, isFalse);
      expect(choice?.codec, 'MP3');
    });

    test('parseSoundCloudTracksJson skips 30s SNIP previews and keeps full ALLOW tracks', () {
      final raw = jsonEncode({
        'collection': [
          {
            'id': 1,
            'title': 'High Enough',
            'policy': 'SNIP',
            'duration': 30000,
            'user': {'username': 'K.Flay'},
            'media': {
              'transcodings': [
                {'snipped': true, 'url': 'https://example.com/snip'}
              ]
            }
          },
          {
            'id': 2,
            'title': 'High Enough (Remix)',
            'policy': 'ALLOW',
            'duration': 238000,
            'user': {'username': 'DJ Remix'},
            'media': {
              'transcodings': [
                {'snipped': false, 'url': 'https://example.com/full'}
              ]
            }
          },
        ]
      });
      final tracks = parseSoundCloudTracksJson(raw, 10);
      expect(tracks.length, 1);
      expect(tracks.first.id, 'sc_2');
      expect(tracks.first.title, 'High Enough (Remix)');
    });

    test('parseHlsPlaylist handles master variant and media segments with EXT-X-MAP', () {
      const master = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=64000
low/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=160000
high/index.m3u8
''';
      final parsedMaster = parseHlsPlaylist(master, Uri.parse('https://cdn.test/track/master.m3u8'));
      expect(parsedMaster.isMaster, isTrue);
      expect(parsedMaster.bestVariantUrl, 'https://cdn.test/track/high/index.m3u8');

      const media = '''
#EXTM3U
#EXT-X-MAP:URI="init.mp4"
#EXTINF:6.0,
seg1.m4s
#EXTINF:6.0,
seg2.m4s
#EXT-X-ENDLIST
''';
      final parsedMedia = parseHlsPlaylist(media, Uri.parse('https://cdn.test/track/high/index.m3u8'));
      expect(parsedMedia.isMaster, isFalse);
      expect(parsedMedia.segmentUrls, [
        'https://cdn.test/track/high/init.mp4',
        'https://cdn.test/track/high/seg1.m4s',
        'https://cdn.test/track/high/seg2.m4s',
      ]);
    });

    test('parseHlsPlaylist prefers EXT-X-MEDIA TYPE=AUDIO over EXT-X-STREAM-INF', () {
      const master = '''
#EXTM3U
#EXT-X-MEDIA:URI="audio_234/index.m3u8",TYPE=AUDIO,GROUP-ID="234",DEFAULT=YES
#EXT-X-STREAM-INF:BANDWIDTH=2000000
video_1080/index.m3u8
''';
      final parsed = parseHlsPlaylist(master, Uri.parse('https://cdn.test/track/master.m3u8'));
      expect(parsed.isMaster, isTrue);
      expect(parsed.bestVariantUrl, 'https://cdn.test/track/audio_234/index.m3u8');
    });

    test('AudiusMusicSource parses search results and resolves stream URL', () async {
      const sampleJson = '''
{
  "data": [
    {
      "id": "abc123",
      "title": "Midnight Drive",
      "duration": 215,
      "user": {"name": "Synthwave Lab"},
      "artwork": {"480x480": "https://cdn.audius.co/art480.jpg"}
    }
  ]
}
''';
      final tracks = parseAudiusSearchJson(sampleJson, 10);
      expect(tracks.length, 1);
      expect(tracks.first.id, 'au_abc123');
      expect(tracks.first.sourceTag, 'AU');
      expect(tracks.first.artist, 'Synthwave Lab');
      expect(tracks.first.durationMs, 215000);
      expect(tracks.first.artworkUrl, 'https://cdn.audius.co/art480.jpg');

      final audius = AudiusMusicSource();
      expect(audius.supportsTrack(tracks.first), isTrue);
      final resolved = await audius.resolveStream(tracks.first, StreamingQuality.flac);
      expect(resolved?.url, 'https://api.audius.co/v1/tracks/abc123/stream?app_name=sona');
      expect(resolved?.codec, 'MP3');
      expect(resolved?.bitrateKbps, 320);
    });
  });

  group('CompositeMusicSource deduplication, ranking & smart matching', () {
    test('deduplicates identical tracks, preserves distinct remixes, and ranks exact matches first', () {
      const tracks = [
        SonaTrack(
          id: 'yt_other',
          sourceType: TrackSourceType.online,
          title: 'Veridis Quo Remix Collection',
          artist: 'Someone',
          album: 'Mix',
          durationMs: 240000,
          format: 'STREAM',
          isVideoTrack: true,
        ),
        SonaTrack(
          id: 'yt_orig',
          sourceType: TrackSourceType.online,
          title: 'Veridis Quo (Official Audio)',
          artist: 'Daft Punk',
          album: 'Discovery',
          durationMs: 345000,
          format: 'STREAM',
        ),
        SonaTrack(
          id: 'sc_dup',
          sourceType: TrackSourceType.online,
          title: 'Veridis Quo',
          artist: 'Daft Punk',
          album: 'SoundCloud',
          durationMs: 345000,
          format: 'MP3',
        ),
        SonaTrack(
          id: 'sc_remix',
          sourceType: TrackSourceType.online,
          title: 'Veridis Quo (Slowed Reverb)',
          artist: 'Daft Punk',
          album: 'SoundCloud',
          durationMs: 410000,
          format: 'MP3',
        ),
      ];

      final ranked = deduplicateAndRankTracks(tracks, 'Veridis Quo');
      expect(ranked.length, 3); // sc_dup collapsed into yt_orig, remix preserved
      expect(ranked.first.id, 'yt_orig');
      expect(ranked.any((t) => t.id == 'sc_remix'), isTrue);
    });

    test('pickBestTrackMatch rejects hour-long mixes and chooses closest duration match', () {
      const seed = ImportTrackSeed(
        artist: 'Kordhell',
        title: 'Murder In My Mind',
        durationMs: 145000,
      );
      final match = pickBestTrackMatch(seed, const [
        SonaTrack(
          id: 'yt_hour',
          sourceType: TrackSourceType.online,
          title: 'Kordhell - Murder In My Mind 1 HOUR LOOP',
          artist: 'Kordhell',
          album: 'YouTube',
          durationMs: 3600000,
          format: 'STREAM',
          isVideoTrack: true,
        ),
        SonaTrack(
          id: 'yt_karaoke',
          sourceType: TrackSourceType.online,
          title: 'Murder In My Mind (Karaoke)',
          artist: 'Kordhell',
          album: 'YouTube',
          durationMs: 145000,
          format: 'STREAM',
          isVideoTrack: true,
        ),
        SonaTrack(
          id: 'yt_exact',
          sourceType: TrackSourceType.online,
          title: 'Murder In My Mind',
          artist: 'Kordhell',
          album: 'Single',
          durationMs: 146000,
          format: 'STREAM',
        ),
      ]);
      expect(match?.id, 'yt_exact');
    });

    test('ImportCancelToken stops matching early', () async {
      final token = ImportCancelToken()..cancel();
      final service = PlaylistImportService(
        compositeSource: CompositeMusicSource(
          innerTube: InnerTubeMusicSource(),
          soundCloud: SoundCloudMusicSource(),
        ),
      );
      final report = await service.matchSeeds(
        const [
          ImportTrackSeed(artist: 'A', title: 'Track 1'),
          ImportTrackSeed(artist: 'B', title: 'Track 2'),
        ],
        suggestedTitle: 'Cancelled',
        sourceKind: ImportSourceKind.text,
        cancelToken: token,
      );
      expect(report.cancelled, isTrue);
      expect(report.tracks, isEmpty);
    });
  });
}
