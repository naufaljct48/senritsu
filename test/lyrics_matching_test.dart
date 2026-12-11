import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/data/models/lyric_line.dart';
import 'package:senritsu/data/models/track.dart';
import 'package:senritsu/data/services/innertube_service.dart';
import 'package:senritsu/data/services/lyrics_service.dart';
import 'package:senritsu/data/services/radio_queue.dart';

Track _track({
  String id = 'yt:1',
  required String title,
  required String artist,
  String? album,
  String? videoId,
  Duration duration = const Duration(seconds: 200),
}) =>
    Track(
      id: id,
      title: title,
      artist: artist,
      album: album,
      videoId: videoId,
      duration: duration,
      source: TrackSource.youtubeMusic,
    );

LyricsCandidate _cand({
  String provider = 'LRCLIB',
  required String title,
  required String artist,
  Duration? duration = const Duration(seconds: 200),
  String? synced = '[00:01.00] line',
  String? plain,
  bool instrumental = false,
}) =>
    LyricsCandidate(
      provider: provider,
      title: title,
      artist: artist,
      duration: duration,
      syncedLyrics: synced,
      plainLyrics: plain,
      instrumental: instrumental,
    );

void main() {
  group('LyricsService.pickBest', () {
    test('skips wrong first hit and selects the matching second candidate', () {
      final track = _track(
        title: 'Yellow',
        artist: 'Coldplay',
        duration: const Duration(seconds: 267),
      );
      final wrong = _cand(
        title: 'Mellow',
        artist: 'Coldplay',
        duration: const Duration(seconds: 267),
        synced: '[00:01.00] wrong',
      );
      final right = _cand(
        title: 'Yellow',
        artist: 'Coldplay',
        duration: const Duration(seconds: 267),
        synced: '[00:35.66] Look at the stars',
      );
      final picked = LyricsService.pickBest(track, [wrong, right]);
      expect(picked?.syncedLyrics, '[00:35.66] Look at the stars');
    });

    test('rejects candidate 30 s longer than track', () {
      final track = _track(
        title: 'Yellow',
        artist: 'Coldplay',
        duration: const Duration(seconds: 267),
      );
      final extended = _cand(
        title: 'Yellow',
        artist: 'Coldplay',
        duration: const Duration(seconds: 297),
      );
      final loop = _cand(
        title: 'Yellow',
        artist: 'Coldplay',
        duration: const Duration(hours: 10),
      );
      expect(LyricsService.pickBest(track, [extended, loop]), isNull);
    });

    test('accepts Artist - Title (Official Audio) against LRCLIB Title by Artist', () {
      final track = _track(
        title: 'Coldplay - Yellow (Official Audio)',
        artist: 'Coldplay',
        duration: const Duration(seconds: 267),
      );
      final cand = _cand(
        title: 'Yellow',
        artist: 'Coldplay',
        duration: const Duration(seconds: 267),
      );
      expect(LyricsService.pickBest(track, [cand]), same(cand));
    });

    test('accepts YouTube channel suffixes and shared collaboration artists', () {
      // 4 s diff exceeds the 2 s artist-bypass window, so artist match is required.
      final topicTrack = _track(
        title: '夜に駆ける',
        artist: 'YOASOBI - Topic',
        duration: const Duration(seconds: 263),
      );
      final yoasobi = _cand(
        title: '夜に駆ける',
        artist: 'YOASOBI',
        duration: const Duration(seconds: 259),
      );
      expect(LyricsService.pickBest(topicTrack, [yoasobi]), same(yoasobi));

      final vevoTrack = _track(
        title: 'Anti-Hero',
        artist: 'TaylorSwiftVEVO',
        duration: const Duration(seconds: 204),
      );
      final vevoCand = _cand(
        title: 'Anti-Hero',
        artist: 'Taylor Swift',
        duration: const Duration(seconds: 200),
      );
      expect(LyricsService.pickBest(vevoTrack, [vevoCand]), same(vevoCand));

      final collabTrack = _track(
        title: 'Song Title',
        artist: 'Artist A & Artist B Official',
        duration: const Duration(seconds: 204),
      );
      final collabCand = _cand(
        title: 'Song Title',
        artist: 'Artist B',
        duration: const Duration(seconds: 200),
      );
      expect(LyricsService.pickBest(collabTrack, [collabCand]), same(collabCand));
    });

    test('accepts bilingual JP - Romaji track title against Japanese candidate', () {
      final track = _track(
        title: '夜に駆ける - Yoru ni Kakeru',
        artist: 'YOASOBI',
        duration: const Duration(seconds: 261),
      );
      final cand = _cand(
        title: '夜に駆ける',
        artist: 'YOASOBI',
        duration: const Duration(seconds: 259),
      );
      expect(LyricsService.pickBest(track, [cand]), same(cand));
    });

    test('prefers synced over plain, then smaller durDiff, then higher titleSim', () {
      final track = _track(
        title: 'Never Gonna',
        artist: 'Artist A',
        duration: const Duration(seconds: 200),
      );
      final plainExact = _cand(
        title: 'Never Gonna',
        artist: 'Artist A',
        duration: const Duration(seconds: 200),
        synced: null,
        plain: 'plain lyrics',
      );
      final syncedFarther = _cand(
        title: 'Never Gonna',
        artist: 'Artist A',
        duration: const Duration(seconds: 203),
        synced: '[00:01.00] farther',
      );
      final syncedFuzzy = _cand(
        title: 'Never Gonn',
        artist: 'Artist A',
        duration: const Duration(seconds: 201),
        synced: '[00:01.00] fuzzy',
      );
      final syncedExact = _cand(
        title: 'Never Gonna',
        artist: 'Artist A',
        duration: const Duration(seconds: 201),
        synced: '[00:01.00] exact',
      );

      expect(LyricsService.pickBest(track, [plainExact, syncedFarther]), same(syncedFarther));
      expect(LyricsService.pickBest(track, [syncedFarther, syncedFuzzy]), same(syncedFuzzy));
      expect(LyricsService.pickBest(track, [syncedFuzzy, syncedExact]), same(syncedExact));
    });

    test('allows cross-script artist when duration is within 2 s, requires artist when unknown', () {
      final withDur = _track(
        title: 'Pretender',
        artist: 'Official HIGE DANdism',
        duration: const Duration(seconds: 326),
      );
      final closeCand = _cand(
        title: 'Pretender',
        artist: 'Official髭男dism',
        duration: const Duration(seconds: 327),
      );
      final driftCand = _cand(
        title: 'Pretender',
        artist: 'Official髭男dism',
        duration: const Duration(seconds: 330),
      );
      expect(LyricsService.pickBest(withDur, [closeCand]), same(closeCand));
      expect(LyricsService.pickBest(withDur, [driftCand]), isNull);

      final unknownDur = _track(
        title: 'Pretender',
        artist: 'Official HIGE DANdism',
        duration: Duration.zero,
      );
      expect(LyricsService.pickBest(unknownDur, [closeCand]), isNull);
    });

    test('returns null when nothing matches or when candidate is instrumental', () {
      final track = _track(
        title: 'そばかす',
        artist: 'JUDY AND MARY',
        duration: const Duration(seconds: 253),
      );
      final unrelated = _cand(
        title: 'Completely Different Song',
        artist: 'Other Artist',
        duration: const Duration(seconds: 253),
      );
      final instrumental = _cand(
        title: 'そばかす',
        artist: 'JUDY AND MARY',
        duration: const Duration(seconds: 253),
        instrumental: true,
      );
      expect(LyricsService.pickBest(track, [unrelated]), isNull);
      expect(LyricsService.pickBest(track, [instrumental]), isNull);
    });
  });

  group('artist & lookup normalisation', () {
    test('splits collaborators and preserves leading Official / X JAPAN / band names', () {
      expect(normalizedArtistKeys('A, B、C x D and E feat. F ft. G'), {
        'a',
        'b',
        'c',
        'd',
        'e',
        'f',
        'g',
      });
      expect(normalizedArtistKeys('Official HIGE DANdism Official'), {
        'official hige dandism',
      });
      expect(normalizedArtistKeys('X JAPAN'), {'x japan'});
      expect(primaryArtistForLookup('JUDY AND MARY'), 'JUDY AND MARY');
      expect(primaryArtistForLookup('YOASOBI - Topic'), 'YOASOBI');
      expect(
        cleanTitleForLookup('夜に駆ける - Yoru ni Kakeru (Official Video)', artist: 'YOASOBI - Topic'),
        '夜に駆ける',
      );
    });
  });

  group('LyricsService.parseLrc', () {
    final service = LyricsService();

    test('expands multi-timestamp lines and sorts chronologically', () {
      final lines = service.parseLrc(
        '[00:12.00][00:45.10]Chorus line\n[00:20.5]Verse line\n[102:05.007]Encore',
      );
      expect(lines.map((l) => l.timestamp.inMilliseconds), [12000, 20500, 45100, 6125007]);
      expect(lines.map((l) => l.text), ['Chorus line', 'Verse line', 'Chorus line', 'Encore']);
    });

    test('applies positive [offset:500] earlier and clamps below zero', () {
      final lines = service.parseLrc(
        '[offset:500]\n[00:00.20]Early\n[00:10.00]Main line',
      );
      expect(lines.map((l) => l.timestamp.inMilliseconds), [0, 9500]);

      final delayed = service.parseLrc('[offset:-500]\n[00:10.00]Main line');
      expect(delayed.single.timestamp.inMilliseconds, 10500);
    });

    test('skips metadata tags and intro credit lines while preserving lyric colons', () {
      final lines = service.parseLrc(
        '[ti:そばかす]\n'
        '[ar:JUDY AND MARY]\n'
        '[al:THE POWER SOURCE]\n'
        '[by:uploader]\n'
        '[length:04:13]\n'
        '[re:editor]\n'
        '[ve:1.0]\n'
        '[00:00.00] 作词 : Writer A\n'
        '[00:00.50] 作曲 : Composer B\n'
        '[00:01.00] Lyrics by: Writer A\n'
        '[00:01.50] Composed by : Composer B\n'
        '[00:05.00] Time: midnight in Tokyo\n'
        '[00:10.75] 編曲：JUDY AND MARY\n'
        '[00:17.58] 答え: まだここにある',
      );
      expect(
        lines.map((l) => l.text),
        ['Time: midnight in Tokyo', '答え: まだここにある'],
      );
    });
  });

  group('LyricsService request routing', () {
    late Directory tmp;
    late Future<Directory> Function() dirFn;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('lyrics_matching_test');
      dirFn = () async => Directory('${tmp.path}${Platform.pathSeparator}cache');
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('omits album_name on LRCLIB /get and falls back to structured /search scoring', () async {
      final seen = <RequestOptions>[];
      final dio = Dio()
        ..interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
          seen.add(o);
          if (o.path.endsWith('/get')) {
            h.reject(DioException.badResponse(
              statusCode: 404,
              requestOptions: o,
              response: Response(requestOptions: o, statusCode: 404),
            ));
            return;
          }
          h.resolve(Response(requestOptions: o, statusCode: 200, data: [
            {
              'trackName': 'Wrong Song',
              'artistName': 'Other Artist',
              'duration': 259.0,
              'instrumental': false,
              'syncedLyrics': '[00:01.00] wrong',
            },
            {
              'trackName': '夜に駆ける',
              'artistName': 'YOASOBI',
              'duration': 259.0,
              'instrumental': false,
              'syncedLyrics': '[00:01.43] 沈むように',
            },
          ]));
        }));

      final svc = LyricsService(dio: dio, cacheDir: dirFn);
      final result = await svc.fetchLyrics(_track(
        title: 'YOASOBI - 夜に駆ける (Official Video)',
        artist: 'YOASOBI - Topic',
        album: 'Wrong YouTube Compilation',
        duration: const Duration(seconds: 261),
      ));

      expect(seen, hasLength(2));
      expect(seen[0].path, endsWith('/get'));
      expect(seen[0].queryParameters.containsKey('album_name'), isFalse);
      expect(seen[0].queryParameters['track_name'], '夜に駆ける');
      expect(seen[0].queryParameters['artist_name'], 'YOASOBI');
      expect(seen[1].path, endsWith('/search'));
      expect(seen[1].queryParameters['track_name'], '夜に駆ける');
      expect(seen[1].queryParameters['artist_name'], 'YOASOBI');
      expect(result.provider, 'LRCLIB');
      expect(result.synced.single.text, '沈むように');
    });

    test('falls back to Netease (text/plain JSON string) when LRCLIB has no accepted match',
        () async {
      final dio = Dio()
        ..interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
          if (o.uri.host == 'lrclib.net') {
            h.reject(DioException.badResponse(
              statusCode: 404,
              requestOptions: o,
              response: Response(requestOptions: o, statusCode: 404),
            ));
            return;
          }
          if (o.path.endsWith('/search/get')) {
            h.resolve(Response(
              requestOptions: o,
              statusCode: 200,
              data: jsonEncode({
                'code': 200,
                'result': {
                  'songs': [
                    {
                      'id': 999,
                      'name': '夜に駆ける (Live)',
                      'artists': [
                        {'name': 'YOASOBI'},
                      ],
                      'duration': 293100,
                    },
                    {
                      'id': 1409311773,
                      'name': '夜に駆ける',
                      'artists': [
                        {'name': 'YOASOBI'},
                      ],
                      'duration': 261013,
                    },
                  ],
                },
              }),
            ));
            return;
          }
          expect(o.path, endsWith('/song/lyric'));
          expect(o.queryParameters['id'], '1409311773');
          h.resolve(Response(
            requestOptions: o,
            statusCode: 200,
            data: jsonEncode({
              'code': 200,
              'lrc': {
                'lyric': '[00:00.000] 制作人 : Ayase\n'
                    '[00:00.357] 作词 : Ayase\n'
                    '[00:01.430]沈むように溶けてゆくように',
              },
            }),
          ));
        }));

      final svc = LyricsService(dio: dio, cacheDir: dirFn);
      final result = await svc.fetchLyrics(_track(
        title: '夜に駆ける',
        artist: 'YOASOBI',
        duration: const Duration(seconds: 261),
      ));
      expect(result.provider, 'Netease');
      expect(result.synced.map((l) => l.text), ['沈むように溶けてゆくように']);
    });

    test('keeps searching after plain LRCLIB /get and picks synced structured /search hit',
        () async {
      final paths = <String>[];
      var ytmCalls = 0;
      final dio = Dio()
        ..interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
          paths.add(o.path);
          if (o.path.endsWith('/get')) {
            h.resolve(Response(requestOptions: o, statusCode: 200, data: <String, dynamic>{
              'trackName': '夜に駆ける',
              'artistName': 'YOASOBI',
              'duration': 259.0,
              'instrumental': false,
              'plainLyrics': 'plain from get',
              'syncedLyrics': null,
            }));
            return;
          }
          h.resolve(Response(requestOptions: o, statusCode: 200, data: [
            {
              'trackName': '夜に駆ける',
              'artistName': 'YOASOBI',
              'duration': 259.0,
              'instrumental': false,
              'plainLyrics': 'plain from search',
              'syncedLyrics': '[00:01.43] 沈むように溶けてゆくように',
            },
          ]));
        }));

      final svc = LyricsService(
        dio: dio,
        cacheDir: dirFn,
        ytMusicLyrics: (_) async {
          ytmCalls++;
          return const YtmLyrics(plain: 'ytm plain');
        },
      );
      final result = await svc.fetchLyrics(_track(
        title: '夜に駆ける',
        artist: 'YOASOBI',
        videoId: 'by4SYYWlhEs',
        duration: const Duration(seconds: 261),
      ));

      expect(paths, hasLength(2));
      expect(ytmCalls, 0);
      expect(result.provider, 'LRCLIB');
      expect(result.hasSynced, isTrue);
      expect(result.synced.single.text, '沈むように溶けてゆくように');
    });

    test('YouTube Music synced beats plain LRCLIB; plain LRCLIB beats plain YouTube Music',
        () async {
      Dio plainLrclibDio() => Dio()
        ..interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
          if (o.path.endsWith('/get')) {
            h.resolve(Response(requestOptions: o, statusCode: 200, data: <String, dynamic>{
              'trackName': 'End Of Beginning',
              'artistName': 'Djo',
              'duration': 162.0, // 3 s diff
              'instrumental': false,
              'plainLyrics': 'farther plain from get',
              'syncedLyrics': null,
            }));
            return;
          }
          if (o.path.endsWith('/search') && o.queryParameters.containsKey('track_name')) {
            h.resolve(Response(requestOptions: o, statusCode: 200, data: [
              {
                'trackName': 'End Of Beginning',
                'artistName': 'Djo',
                'duration': 160.0, // 1 s diff — better plain fallback
                'instrumental': false,
                'plainLyrics': 'closer plain from search',
                'syncedLyrics': null,
              },
            ]));
            return;
          }
          h.reject(DioException.badResponse(
            statusCode: 404,
            requestOptions: o,
            response: Response(requestOptions: o, statusCode: 404),
          ));
        }));

      final track = _track(
        id: 'yt:xy3AcmW0lrQ',
        title: 'End Of Beginning',
        artist: 'Djo',
        videoId: 'xy3AcmW0lrQ',
        duration: const Duration(seconds: 159),
      );

      final syncedSvc = LyricsService(
        dio: plainLrclibDio(),
        cacheDir: () async => Directory('${tmp.path}${Platform.pathSeparator}c_synced'),
        ytMusicLyrics: (vid) async {
          expect(vid, 'xy3AcmW0lrQ');
          return const YtmLyrics(
            synced: [LyricLine(timestamp: Duration(milliseconds: 4034), text: 'Just one more tear to cry')],
            source: 'Source: LyricFind',
          );
        },
      );
      final syncedResult = await syncedSvc.fetchLyrics(track);
      expect(syncedResult.provider, 'YouTube Music');
      expect(syncedResult.hasSynced, isTrue);
      expect(syncedResult.synced.single.text, 'Just one more tear to cry');

      var ytmPlainCalls = 0;
      final plainSvc = LyricsService(
        dio: plainLrclibDio(),
        cacheDir: () async => Directory('${tmp.path}${Platform.pathSeparator}c_plain'),
        ytMusicLyrics: (_) async {
          ytmPlainCalls++;
          return const YtmLyrics(plain: 'ytm plain', source: 'Source: LyricFind');
        },
      );
      final plainResult = await plainSvc.fetchLyrics(track);
      expect(ytmPlainCalls, 1);
      expect(plainResult.provider, 'LRCLIB');
      expect(plainResult.hasSynced, isFalse);
      expect(plainResult.plain, 'closer plain from search');
    });

    test('returns YouTube Music plain lyrics when LRCLIB and Netease return nothing', () async {
      final dio = Dio()
        ..interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
          h.reject(DioException.badResponse(
            statusCode: 404,
            requestOptions: o,
            response: Response(requestOptions: o, statusCode: 404),
          ));
        }));

      final svc = LyricsService(
        dio: dio,
        cacheDir: dirFn,
        ytMusicLyrics: (_) async => const YtmLyrics(
          plain: 'Just one more tear to cry',
          source: 'Source: LyricFind',
        ),
      );
      final result = await svc.fetchLyrics(_track(
        title: 'End Of Beginning',
        artist: 'Djo',
        videoId: 'xy3AcmW0lrQ',
        duration: const Duration(seconds: 159),
      ));
      expect(result.provider, 'YouTube Music');
      expect(result.hasSynced, isFalse);
      expect(result.plain, 'Just one more tear to cry');
    });

    test('does not cache miss when YouTube Music fetcher throws or times out', () async {
      final dio = Dio()
        ..interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
          h.reject(DioException.badResponse(
            statusCode: 404,
            requestOptions: o,
            response: Response(requestOptions: o, statusCode: 404),
          ));
        }));

      var ytmCalls = 0;
      var shouldTimeout = true;
      final svc = LyricsService(
        dio: dio,
        cacheDir: dirFn,
        ytMusicLyrics: (_) async {
          ytmCalls++;
          if (shouldTimeout) throw TimeoutException('ytm timeout');
          return const YtmLyrics(plain: 'recovered lyrics', source: 'Source: LyricFind');
        },
      );
      final track = _track(
        title: 'End Of Beginning',
        artist: 'Djo',
        videoId: 'xy3AcmW0lrQ',
        duration: const Duration(seconds: 159),
      );

      final first = await svc.fetchLyrics(track);
      expect(first.isEmpty, isTrue);
      expect(ytmCalls, 1);

      shouldTimeout = false;
      final second = await svc.fetchLyrics(track);
      expect(ytmCalls, 2);
      expect(second.provider, 'YouTube Music');
      expect(second.plain, 'recovered lyrics');
    });
  });

  group('InnerTubeService lyrics parsing', () {
    test('extracts MPLYt browseId from WEB_REMIX /next and skips unselectable tab', () {
      const nextFixture = <String, dynamic>{
        'contents': {
          'singleColumnMusicWatchNextResultsRenderer': {
            'tabbedRenderer': {
              'watchNextTabbedResultsRenderer': {
                'tabs': [
                  {'tabRenderer': {'title': 'Up next'}},
                  {
                    'tabRenderer': {
                      'title': 'Lyrics',
                      'endpoint': {
                        'browseEndpoint': {
                          'browseId': 'MPLYt_48KwoO3uOw3',
                          'browseEndpointContextSupportedConfigs': {
                            'browseEndpointContextMusicConfig': {
                              'pageType': 'MUSIC_PAGE_TYPE_TRACK_LYRICS',
                            },
                          },
                        },
                      },
                    },
                  },
                  {'tabRenderer': {'title': 'Comments', 'unselectable': true}},
                  {
                    'tabRenderer': {
                      'title': 'Related',
                      'endpoint': {
                        'browseEndpoint': {'browseId': 'MPTRt_48KwoO3uOw3'},
                      },
                    },
                  },
                ],
              },
            },
          },
        },
      };
      expect(InnerTubeService.parseLyricsBrowseId(nextFixture), 'MPLYt_48KwoO3uOw3');

      const unselectableFixture = <String, dynamic>{
        'contents': {
          'singleColumnMusicWatchNextResultsRenderer': {
            'tabbedRenderer': {
              'watchNextTabbedResultsRenderer': {
                'tabs': [
                  {
                    'tabRenderer': {
                      'title': 'Lyrics',
                      'unselectable': true,
                      'endpoint': {
                        'browseEndpoint': {'browseId': 'MPLYt_I6tKdeiQbhp-2'},
                      },
                    },
                  },
                ],
              },
            },
          },
        },
      };
      expect(InnerTubeService.parseLyricsBrowseId(unselectableFixture), isNull);
    });

    test('parses ANDROID_MUSIC timedLyricsModel browse response and rejects note-only/message payloads',
        () {
      const timedFixture = <String, dynamic>{
        'contents': {
          'elementRenderer': {
            'newElement': {
              'type': {
                'componentType': {
                  'model': {
                    'timedLyricsModel': {
                      'lyricsData': {
                        'sourceMessage': 'Source: Musixmatch',
                        'timedLyricsData': [
                          {
                            'lyricLine': '二人だけの空が広がる夜に',
                            'cueRange': {'startTimeMilliseconds': '9040', 'endTimeMilliseconds': '16720'},
                          },
                          {
                            'lyricLine': '沈むように溶けてゆくように',
                            'cueRange': {'startTimeMilliseconds': '1530', 'endTimeMilliseconds': '6500'},
                          },
                          {
                            'lyricLine': '♪',
                            'cueRange': {'startTimeMilliseconds': '16720', 'endTimeMilliseconds': '31460'},
                          },
                        ],
                      },
                    },
                  },
                },
              },
            },
          },
        },
      };
      final parsed = InnerTubeService.parseLyricsBrowseResponse(timedFixture);
      expect(parsed, isNotNull);
      expect(parsed!.hasSynced, isTrue);
      expect(parsed.source, 'Source: Musixmatch');
      expect(parsed.synced.map((l) => l.timestamp.inMilliseconds), [1530, 9040, 16720]);
      expect(parsed.synced.map((l) => l.text), [
        '沈むように溶けてゆくように',
        '二人だけの空が広がる夜に',
        '♪',
      ]);

      const messageFixture = <String, dynamic>{
        'contents': {
          'elementRenderer': {
            'newElement': {
              'type': {
                'componentType': {
                  'model': {'musicMessageModel': <String, dynamic>{}},
                },
              },
            },
          },
        },
      };
      expect(InnerTubeService.parseLyricsBrowseResponse(messageFixture), isNull);
    });

    test('parses WEB_REMIX musicDescriptionShelfRenderer plain browse response', () {
      const webFixture = <String, dynamic>{
        'contents': {
          'sectionListRenderer': {
            'contents': [
              {
                'musicDescriptionShelfRenderer': {
                  'description': {
                    'runs': [
                      {'text': 'Just one more tear to cry\nOne teardrop from my eye'},
                    ],
                  },
                  'footer': {
                    'runs': [
                      {'text': 'Source: LyricFind'},
                    ],
                  },
                },
              },
            ],
          },
        },
      };
      final parsed = InnerTubeService.parseLyricsBrowseResponse(webFixture);
      expect(parsed, isNotNull);
      expect(parsed!.hasSynced, isFalse);
      expect(parsed.plain, 'Just one more tear to cry\nOne teardrop from my eye');
      expect(parsed.source, 'Source: LyricFind');
    });
  });
}
