import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:senritsu/data/models/lyric_line.dart';
import 'package:senritsu/data/models/track.dart';
import 'package:senritsu/data/services/audio_handler.dart';
import 'package:senritsu/data/services/innertube_service.dart';
import 'package:senritsu/data/services/lyrics_service.dart';
import 'package:senritsu/data/services/radio_queue.dart';
import 'package:senritsu/data/storage/local_storage.dart';
import 'package:senritsu/state/home_feed_controller.dart';
import 'package:senritsu/state/player_controller.dart';
import 'package:senritsu/state/providers.dart';
import 'package:senritsu/state/theme_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

Track _track(
  String id,
  String title, {
  String artist = 'Artist',
  String? videoId,
  TrackSource source = TrackSource.youtubeMusic,
  bool ugc = false,
}) =>
    Track(
      id: id,
      title: title,
      artist: artist,
      duration: const Duration(minutes: 3, seconds: 30),
      source: source,
      videoId: videoId ?? id,
      isUserUpload: ugc,
    );

class _FakePlayerState implements PlayerState {
  @override
  bool playing = false;
  @override
  Duration position = Duration.zero;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayerStream implements PlayerStream {
  final playingCtrl = StreamController<bool>.broadcast();
  final bufferingCtrl = StreamController<bool>.broadcast();
  final durationCtrl = StreamController<Duration>.broadcast();
  final positionCtrl = StreamController<Duration>.broadcast();

  @override
  Stream<bool> get playing => playingCtrl.stream;
  @override
  Stream<bool> get buffering => bufferingCtrl.stream;
  @override
  Stream<Duration> get duration => durationCtrl.stream;
  @override
  Stream<Duration> get position => positionCtrl.stream;

  Future<void> close() async {
    await playingCtrl.close();
    await bufferingCtrl.close();
    await durationCtrl.close();
    await positionCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayer implements Player {
  @override
  final _FakePlayerState state = _FakePlayerState();
  @override
  final _FakePlayerStream stream = _FakePlayerStream();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAudioHandler implements SenritsuAudioHandler {
  @override
  final _FakePlayer player = _FakePlayer();
  @override
  Future<void> Function()? onSkipNext;
  @override
  Future<void> Function()? onSkipPrevious;
  @override
  Future<void> Function()? onPlayIdle;
  @override
  bool Function()? isLoading;
  @override
  void Function()? onTrackCompleted;
  @override
  void Function(String error)? onPlaybackError;
  @override
  String? lastRawError;
  bool _playRequested = false;
  int _intentRev = 0;

  @override
  bool get playRequested => _playRequested;

  @override
  int get intentRevision => _intentRev;

  @override
  set playRequested(bool value) {
    _playRequested = value;
    _intentRev++;
  }

  @override
  Future<void> syncPlaybackToIntent() async {}

  final List<String> openedIds = [];

  @override
  Future<bool> playFromCacheIfAvailable(
    Track track, {
    bool allowLowQuality = false,
    Duration startAt = Duration.zero,
    bool Function()? beforeOpen,
  }) async {
    if (beforeOpen != null && !beforeOpen()) return false;
    openedIds.add(track.id);
    return true;
  }

  @override
  Future<void> pauseForLoad() async {}

  @override
  Future<bool> isTrackCached(String videoId, {bool allowLowQuality = false}) async =>
      true;

  @override
  Future<void> dispose() => player.stream.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

typedef _RadioRequest = ({String videoId, String? playlistId, String? continuation});
typedef _RadioPage = ({List<Track> tracks, String? playlistId, String? continuation});

class _FakeRadioInnerTube extends InnerTubeService {
  final List<_RadioRequest> requests = [];
  Future<_RadioPage> Function(_RadioRequest req)? handler;

  @override
  Future<_RadioPage> fetchRadioPage({
    required String videoId,
    String? playlistId,
    String? continuation,
    int limit = 40,
  }) async {
    final req = (videoId: videoId, playlistId: playlistId, continuation: continuation);
    requests.add(req);
    if (handler != null) return handler!(req);
    return (tracks: const <Track>[], playlistId: null, continuation: null);
  }

  @override
  Future<void> preResolve(
    String videoId, {
    List<String> pipedInstances = const [],
    bool lowQuality = false,
  }) async {}

  @override
  Future<List<HomeShelf>> fetchYtMusicHomeShelves() async => const [];

  @override
  Future<List<Track>> searchSongs(String query, {int limit = 15}) async => const [];
}

class _FakeLyrics extends LyricsService {
  @override
  Future<LyricsResult> fetchLyrics(Track track) async =>
      const LyricsResult(synced: [], provider: 'none');
}

Future<void> _flush() async {
  for (var i = 0; i < 30; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

({
  ProviderContainer container,
  PlayerController controller,
  _FakeAudioHandler handler,
  _FakeRadioInnerTube innerTube,
}) _makeHarness() {
  final handler = _FakeAudioHandler();
  final innerTube = _FakeRadioInnerTube();
  final container = ProviderContainer(
    overrides: [
      audioHandlerProvider.overrideWithValue(handler),
      innerTubeServiceProvider.overrideWithValue(innerTube),
      lyricsServiceProvider.overrideWithValue(_FakeLyrics()),
      localStorageProvider.overrideWithValue(LocalStorage()),
    ],
  );
  addTearDown(() async {
    await _flush();
    container.dispose();
    await handler.dispose();
  });
  container.read(playerControllerProvider);
  return (
    container: container,
    controller: container.read(playerControllerProvider.notifier),
    handler: handler,
    innerTube: innerTube,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('filterRadioCandidates & title normalization', () {
    test('drops duplicates by id, videoId, decorated title, artist prefix, and bilingual form',
        () {
      final seed = _track(
        'sp:sobakasu',
        'Sobakasu',
        artist: 'JUDY AND MARY',
        videoId: '0DBkXcDU270',
        source: TrackSource.spotify,
      );
      final candidates = [
        _track('yt:0DBkXcDU270', 'Completely Different Label', videoId: '0DBkXcDU270'),
        _track('yt:dup1', 'Sobakasu (Official Music Video)', artist: 'JUDY AND MARY'),
        _track('yt:dup2', 'Sobakasu [Live 1996]', artist: 'JUDY AND MARY'),
        _track('yt:dup3', 'Sobakasu - Remastered 2020', artist: 'JUDY AND MARY'),
        _track('yt:dup4', 'JUDY AND MARY - Sobakasu', artist: 'JUDY AND MARY'),
        _track('yt:dup4b', 'JUDY AND MARY - Sobakasu', artist: 'Judy & Mary'),
        _track('yt:dup4c', 'Judy ＆ Mary - Sobakasu', artist: 'JUDY AND MARY'),
        _track('yt:dup5', 'そばかす - Sobakasu', artist: 'Judy & Mary'),
        _track('yt:ok1', 'Over Drive', artist: 'Judy & Mary'),
        _track('yt:ok2', '遥か彼方 - Haruka Kanata', artist: 'ASIAN KUNG-FU GENERATION'),
        _track('yt:ok2dup', 'Haruka Kanata (From THE FIRST TAKE)',
            artist: 'ASIAN KUNG-FU GENERATION'),
        _track(
          'yt:ok3',
          '青春狂騒曲（NARUTO-ナルト-Opening MIX） - Seishun Kyousoukyoku (NARUTO Opening MIX)',
          artist: 'Sambomaster',
        ),
        _track('yt:ok4', 'クラシック - Classic (Single Version)', artist: 'Judy & Mary'),
      ];

      final filtered = filterRadioCandidates(
        candidates,
        existing: [seed],
        seed: seed,
      );
      expect(filtered.map((t) => t.id), ['yt:ok1', 'yt:ok2', 'yt:ok3', 'yt:ok4']);
    });

    test('drops covers, karaoke, and nightcore unless the seed itself is one', () {
      final normalSeed = _track('yt:seed', 'Sobakasu', artist: 'Judy & Mary');
      final candidates = [
        _track('yt:c1', 'Unravel (Acoustic Cover)', artist: 'Someone'),
        _track('yt:c2', 'Blue Bird - AmaLee Cover', artist: 'AmaLee'),
        _track('yt:c3', 'Gurenge (Karaoke Version)', artist: 'Karaoke'),
        _track('yt:c4', 'Nightcore - Again', artist: 'NC'),
        _track('yt:c5', 'Silhoutte 歌ってみた', artist: 'Utaite'),
        _track('yt:ok1', 'Cover Me', artist: 'Stray Kids'),
        _track('yt:ok2', 'Blue Bird', artist: 'Ikimonogakari'),
      ];

      final forNormal = filterRadioCandidates(
        candidates,
        existing: [normalSeed],
        seed: normalSeed,
      );
      expect(forNormal.map((t) => t.id), ['yt:ok1', 'yt:ok2']);

      final coverSeed = _track('yt:cseed', 'Sobakasu (Acoustic Cover)', artist: 'Someone');
      final forCover = filterRadioCandidates(
        candidates,
        existing: [coverSeed],
        seed: coverSeed,
      );
      expect(forCover.map((t) => t.id), containsAll(['yt:c1', 'yt:c2', 'yt:c4', 'yt:ok1']));
    });

    test('does not collide unrelated tracks sharing the same parenthetical anime tag', () {
      final seed = _track('yt:1', 'Sobakasu (Rurouni Kenshin)');
      final other = _track('yt:2', '1/3 no Junjou na Kanjou (Rurouni Kenshin)');
      final filtered = filterRadioCandidates([other], existing: [seed], seed: seed);
      expect(filtered.map((t) => t.id), ['yt:2']);
    });
  });

  group('InnerTubeService.parseRadioResponse', () {
    Map<String, dynamic> videoItem(String id, String title, String artist, String dur,
            {String? videoType}) =>
        {
          'playlistPanelVideoRenderer': {
            'videoId': id,
            if (videoType != null)
              'navigationEndpoint': {
                'watchEndpoint': {
                  'watchEndpointMusicSupportedConfigs': {
                    'watchEndpointMusicConfig': {'musicVideoType': videoType},
                  },
                },
              },
            'title': {
              'runs': [
                {'text': title},
              ],
            },
            'shortBylineText': {
              'runs': [
                {'text': '$artist • Album'},
              ],
            },
            'lengthText': {
              'runs': [
                {'text': dur},
              ],
            },
          },
        };

    test('keeps wrapped primary songs and ignores unavailable radio entries', () {
      final blocked = videoItem('blocked', 'Blocked', 'Artist', '3:00');
      blocked['playlistPanelVideoRenderer']['unplayableText'] = {'runs': []};
      final page = InnerTubeService.parseRadioResponse({
        'continuationContents': {
          'playlistPanelContinuation': {
            'contents': [
              blocked,
              {'playlistPanelVideoWrapperRenderer': {}},
              {
                'playlistPanelVideoWrapperRenderer': {
                  'primaryRenderer': videoItem('song', 'Song', 'Artist', '2:21'),
                  'counterpart': [
                    {'counterpartRenderer': videoItem('mv', 'MV', 'Artist', '3:00')},
                  ],
                },
              },
              videoItem('plain', 'Plain', 'Artist', '4:00'),
            ],
          },
        },
      });
      expect(page.tracks.map((t) => t.videoId), ['song', 'plain']);
      expect(page.tracks.first.duration, const Duration(seconds: 141));
    });

    test('parses initial playlistPanelRenderer and continuation token', () {
      final data = {
        'contents': {
          'singleColumnMusicWatchNextResultsRenderer': {
            'tabbedRenderer': {
              'watchNextTabbedResultsRenderer': {
                'tabs': [
                  {
                    'tabRenderer': {
                      'content': {
                        'musicQueueRenderer': {
                          'content': {
                            'playlistPanelRenderer': {
                              'playlistId': 'RDAMVMseed1',
                              'contents': [
                                videoItem('seed1', 'Sobakasu', 'Judy & Mary', '4:16'),
                                videoItem('vid2', 'Over Drive', 'Judy & Mary', '4:58'),
                              ],
                              'continuations': [
                                {
                                  'nextRadioContinuationData': {
                                    'continuation': 'tok_page_2',
                                  },
                                },
                              ],
                            },
                          },
                        },
                      },
                    },
                  },
                ],
              },
            },
          },
        },
      };

      final page = InnerTubeService.parseRadioResponse(data, excludeVideoId: 'seed1');
      expect(page.playlistId, 'RDAMVMseed1');
      expect(page.continuation, 'tok_page_2');
      expect(page.tracks.map((t) => t.videoId), ['vid2']);
      expect(page.tracks.single.duration, const Duration(minutes: 4, seconds: 58));
    });

    test('parses playlistPanelContinuation response', () {
      final data = {
        'continuationContents': {
          'playlistPanelContinuation': {
            'contents': [
              videoItem('vid3', 'Blue Bird', 'Ikimonogakari', '3:36'),
            ],
            'continuations': [
              {
                'nextRadioContinuationData': {
                  'continuation': 'tok_page_3',
                },
              },
            ],
          },
        },
      };

      final page = InnerTubeService.parseRadioResponse(data, excludeVideoId: 'seed1');
      expect(page.continuation, 'tok_page_3');
      expect(page.tracks.map((t) => t.id), ['yt:vid3']);
    });

    test('flags MUSIC_VIDEO_TYPE_UGC items as user uploads', () {
      final data = {
        'continuationContents': {
          'playlistPanelContinuation': {
            'contents': [
              videoItem('ugc', 'Naruto opening 7 full', 'Fan', '3:00',
                  videoType: 'MUSIC_VIDEO_TYPE_UGC'),
              videoItem('omv', 'Blue Bird', 'Ikimonogakari', '3:36',
                  videoType: 'MUSIC_VIDEO_TYPE_OMV'),
              videoItem('atv', 'Over Drive', 'Judy & Mary', '4:58',
                  videoType: 'MUSIC_VIDEO_TYPE_ATV'),
              videoItem('none', 'Sobakasu', 'Judy & Mary', '4:16'),
            ],
          },
        },
      };

      final page = InnerTubeService.parseRadioResponse(data);
      expect(page.tracks.map((t) => t.isUserUpload), [true, false, false, false]);
    });
  });

  group('PlayerController radio queue', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      TestWidgetsFlutterBinding.instance
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });

    test('single-track play eagerly fills deduplicated radio queue in background',
        () async {
      final h = _makeHarness();
      h.innerTube.handler = (req) async => (
            tracks: [
              _track('yt:dup', 'Sobakasu (Cover by X)', artist: 'X'),
              _track('yt:r1', 'Over Drive', artist: 'Judy & Mary'),
              _track('yt:r2', 'Blue Bird', artist: 'Ikimonogakari'),
            ],
            playlistId: 'RDAMVMseed',
            continuation: 'c2',
          );

      await h.controller.playTrack(_track('yt:seed', 'Sobakasu', videoId: 'seed'));
      await _flush();

      final s = h.container.read(playerControllerProvider);
      // A short first page tries the continuation once; it only repeats, and
      // the origin page was already fetched in this fill, so it stops there.
      expect(h.innerTube.requests, hasLength(2));
      expect(h.innerTube.requests[1].continuation, 'c2');
      expect(s.queue.map((t) => t.id), ['yt:seed', 'yt:r1', 'yt:r2']);
      expect(s.currentIndex, 0);
    });

    test('Spotify completion advances into radio using the matched video', () async {
      final h = _makeHarness();
      h.innerTube.handler = (req) async => (
        tracks: [_track('yt:next', 'Second')],
        playlistId: 'RDAMVMmatched',
        continuation: null,
      );
      await h.controller.playTrack(
        _track('sp:first', 'First', source: TrackSource.spotify, videoId: 'matched'),
      );
      h.handler.onTrackCompleted!();
      await _flush();
      expect(h.innerTube.requests.first.videoId, 'matched');
      expect(h.handler.openedIds, ['sp:first', 'yt:next']);
    });

    test('contextQueue play keeps explicit list without eager radio fetch', () async {
      final h = _makeHarness();
      final album = [
        _track('yt:a1', 'Track 1'),
        _track('yt:a2', 'Track 2'),
      ];
      await h.controller.playTrack(album.first, contextQueue: album);
      await _flush();

      expect(h.innerTube.requests, isEmpty);
      expect(
        h.container.read(playerControllerProvider).queue.map((t) => t.id),
        ['yt:a1', 'yt:a2'],
      );
    });

    test('skipToNext awaits an in-flight radio fill without sending a duplicate request',
        () async {
      final h = _makeHarness();
      final gate = Completer<_RadioPage>();
      h.innerTube.handler = (_) => gate.future;

      await h.controller.playTrack(_track('yt:seed', 'Sobakasu', videoId: 'seed'));
      expect(h.innerTube.requests, hasLength(1));

      final skipFuture = h.controller.skipToNext();
      expect(h.innerTube.requests, hasLength(1));

      gate.complete((
        tracks: [
          _track('yt:r1', 'Over Drive', videoId: 'r1'),
          _track('yt:r2', 'Blue Bird', videoId: 'r2'),
          _track('yt:r3', 'Again', videoId: 'r3'),
          _track('yt:r4', 'Gurenge', videoId: 'r4'),
        ],
        playlistId: 'RDAMVMseed',
        continuation: null,
      ));
      await skipFuture;
      await _flush();

      final s = h.container.read(playerControllerProvider);
      expect(h.innerTube.requests, hasLength(1));
      expect(s.currentIndex, 1);
      expect(s.currentTrack?.id, 'yt:r1');
    });

    test('two Next taps while waiting for radio select the second recommendation',
        () async {
      final h = _makeHarness();
      final page = Completer<_RadioPage>();
      h.innerTube.handler = (_) => page.future;
      await h.controller.playTrack(_track('start', 'Start'));
      final taps = [h.controller.skipToNext(), h.controller.skipToNext()];
      expect(h.innerTube.requests, hasLength(1));
      page.complete((
        tracks: [for (var i = 1; i <= 6; i++) _track('t$i', 'Song $i')],
        playlistId: 'radio',
        continuation: null,
      ));
      await Future.wait(taps);
      expect(h.handler.openedIds, ['start', 't2']);
    });

    test('drops stale radio response if user switches to another track mid-fetch',
        () async {
      final h = _makeHarness();
      final firstGate = Completer<_RadioPage>();
      h.innerTube.handler = (req) {
        if (req.videoId == 'seed1') return firstGate.future;
        return Future.value((
          tracks: [_track('yt:new1', 'Fresh Song', videoId: 'new1')],
          playlistId: 'RDAMVMseed2',
          continuation: null,
        ));
      };

      await h.controller.playTrack(_track('yt:seed1', 'Old Song', videoId: 'seed1'));
      await h.controller.playTrack(_track('yt:seed2', 'Second Song', videoId: 'seed2'));
      firstGate.complete((
        tracks: [_track('yt:stale', 'Stale Song', videoId: 'stale')],
        playlistId: 'RDAMVMseed1',
        continuation: null,
      ));
      await _flush();

      expect(
        h.container.read(playerControllerProvider).queue.map((t) => t.id),
        ['yt:seed2', 'yt:new1'],
      );
    });

    test('uses continuation when topping up near queue end and restarts from the origin if continuation repeats',
        () async {
      final h = _makeHarness();
      var originCalls = 0;
      h.innerTube.handler = (req) async {
        if (req.continuation == null) {
          originCalls++;
          if (originCalls == 1) {
            return (
              tracks: [
                for (var i = 1; i <= 20; i++) _track('yt:r$i', 'Song $i', videoId: 'r$i'),
              ],
              playlistId: 'RDAMVMseed',
              continuation: 'tok2',
            );
          }
          return (
            tracks: [_track('yt:r21', 'Song 21', videoId: 'r21')],
            playlistId: 'RDAMVMseed',
            continuation: null,
          );
        }
        return (
          tracks: [_track('yt:r1', 'Song 1', videoId: 'r1')],
          playlistId: 'RDAMVMseed',
          continuation: 'tok3',
        );
      };

      await h.controller.playTrack(_track('yt:seed', 'Sobakasu', videoId: 'seed'));
      await _flush();
      expect(h.innerTube.requests, hasLength(1));
      expect(h.container.read(playerControllerProvider).queue, hasLength(19));

      // Index 17 of 19 leaves 1 track remaining, triggering the refill.
      await h.controller.jumpToQueueIndex(17);
      await _flush();

      final reqs = h.innerTube.requests;
      expect(reqs, hasLength(3));
      expect(reqs[1].continuation, 'tok2');
      expect(reqs[2].continuation, isNull);
      expect(reqs[2].playlistId, isNull);
      expect(reqs.map((r) => r.videoId), everyElement('seed'));
      expect(
        h.container.read(playerControllerProvider).queue.skip(19).map((t) => t.id),
        ['yt:r19', 'yt:r20', 'yt:r21'],
      );
    });

    test('keeps leftover candidates and refills from them without a request',
        () async {
      final h = _makeHarness();
      h.innerTube.handler = (req) async => (
            tracks: [
              for (var i = 1; i <= 40; i++) _track('yt:r$i', 'Song $i', videoId: 'r$i'),
            ],
            playlistId: 'RDAMVMseed',
            continuation: 'tok2',
          );

      await h.controller.playTrack(_track('yt:seed', 'Sobakasu', videoId: 'seed'));
      await _flush();
      expect(h.innerTube.requests, hasLength(1));
      expect(h.container.read(playerControllerProvider).queue, hasLength(19));

      await h.controller.jumpToQueueIndex(17);
      await _flush();

      final s = h.container.read(playerControllerProvider);
      expect(h.innerTube.requests, hasLength(1));
      expect(s.queue, hasLength(34));
      expect(s.queue.skip(19).first.id, 'yt:r19');
      expect(s.queue.last.id, 'yt:r33');
    });

    test('user uploads only fill in after official tracks run short', () async {
      final h = _makeHarness();
      h.innerTube.handler = (req) async => (
            tracks: [
              _track('yt:u1', 'Naruto opening 7 full', videoId: 'u1', ugc: true),
              for (var i = 1; i <= 20; i++) _track('yt:o$i', 'Song $i', videoId: 'o$i'),
            ],
            playlistId: 'RDAMVMseed',
            continuation: null,
          );

      await h.controller.playTrack(_track('yt:seed', 'Sobakasu', videoId: 'seed'));
      await _flush();
      var s = h.container.read(playerControllerProvider);
      expect(s.queue, hasLength(19));
      expect(s.queue.any((t) => t.id == 'yt:u1'), isFalse);

      await h.controller.jumpToQueueIndex(17);
      await _flush();

      s = h.container.read(playerControllerProvider);
      expect(s.queue.skip(19).map((t) => t.id), ['yt:o19', 'yt:o20', 'yt:u1']);
      expect(h.innerTube.requests.map((r) => r.videoId), everyElement('seed'));
    });

    test('loops back to origin-related tracks once the pool is exhausted',
        () async {
      final h = _makeHarness();
      final context = [
        for (var i = 0; i < 45; i++) _track('yt:h$i', 'History Song $i', videoId: 'h$i'),
      ];
      final h0 = _track('yt:h0', 'History Song 0', videoId: 'h0');
      final h1 = _track('yt:h1', 'History Song 1', videoId: 'h1');
      final x1 = _track('yt:x1', 'Extra One', videoId: 'x1');
      final x2 = _track('yt:x2', 'Extra Two', videoId: 'x2');
      final x3 = _track('yt:x3', 'Extra Three', videoId: 'x3');
      h.innerTube.handler = (req) async => switch (req.continuation) {
            null => (tracks: [h0, h1, x1], playlistId: 'RDAMVMh44', continuation: 'tok2'),
            'tok2' => (tracks: [h0, x2], playlistId: 'RDAMVMh44', continuation: 'tok3'),
            'tok3' => (tracks: [h1, x3], playlistId: 'RDAMVMh44', continuation: 'tok4'),
            _ => (tracks: [h0, x1], playlistId: 'RDAMVMh44', continuation: 'tok5'),
          };

      await h.controller.playTrack(context.last, contextQueue: context);
      await _flush();
      // End of context: the fill appends x1..x3 (3 requests), trims h0..h3 into
      // history, advances to x1, and the near-end refill finds nothing fresh.
      await h.controller.skipToNext();
      await _flush();

      final reqs = h.innerTube.requests;
      expect(reqs, hasLength(5));
      expect(reqs[3].continuation, 'tok4');
      expect(reqs[4].continuation, isNull);
      expect(reqs.map((r) => r.videoId), everyElement('h44'));
      final ids = h.container.read(playerControllerProvider).queue.map((t) => t.id).toList();
      expect(ids.sublist(ids.indexOf('yt:x3') + 1), ['yt:h0', 'yt:h1']);
    });

    test('restored session keeps refilling from the saved radio origin', () async {
      final queue = [
        _track('yt:a', 'Alpha', videoId: 'a'),
        _track('yt:b', 'Beta', videoId: 'b'),
        _track('yt:c', 'Gamma', videoId: 'c'),
      ];
      SharedPreferences.setMockInitialValues({
        'playback_session_queue': jsonEncode(queue.map((t) => t.toJson()).toList()),
        'playback_session_state': jsonEncode(const SavedPlaybackState(
          index: 0,
          trackId: 'yt:a',
          positionMs: 0,
          shuffle: false,
          repeatMode: 'off',
          radioSeedVideoId: 'origin',
        ).toJson()),
      });
      final h = _makeHarness();
      h.innerTube.handler = (req) async => (
            tracks: [_track('yt:o1', 'Origin Related', videoId: 'o1')],
            playlistId: 'RDAMVMorigin',
            continuation: null,
          );
      await _flush();
      expect(h.container.read(playerControllerProvider).queue, hasLength(3));

      await h.controller.jumpToQueueIndex(1);
      await _flush();

      expect(h.innerTube.requests, hasLength(1));
      expect(h.innerTube.requests.single.videoId, 'origin');
      expect(h.innerTube.requests.single.continuation, isNull);
      expect(h.container.read(playerControllerProvider).queue.last.id, 'yt:o1');
      expect((await LocalStorage().getPlaybackState())?.radioSeedVideoId, 'origin');
    });

    test('respects autoQueueEnabled = false', () async {
      final h = _makeHarness();
      h.container.read(themeControllerProvider);
      await _flush();
      await h.container.read(themeControllerProvider.notifier).setAutoQueue(false);

      await h.controller.playTrack(_track('yt:seed', 'Sobakasu', videoId: 'seed'));
      await _flush();

      expect(h.innerTube.requests, isEmpty);
      expect(
        h.container.read(playerControllerProvider).queue.map((t) => t.id),
        ['yt:seed'],
      );
    });

    test('still fills initially but skips mid-queue top-up under repeat-all and shuffle',
        () async {
      final h = _makeHarness();
      h.innerTube.handler = (req) async => (
            tracks: [
              _track('yt:r1', 'Alpha', videoId: 'r1'),
              _track('yt:r2', 'Beta', videoId: 'r2'),
              _track('yt:r3', 'Gamma', videoId: 'r3'),
            ],
            playlistId: 'RDAMVMseed',
            continuation: 'tok2',
          );

      // Enable repeat-all (off -> all).
      h.controller.cycleRepeatMode();
      await h.controller.playTrack(_track('yt:seed', 'Sobakasu', videoId: 'seed'));
      await _flush();
      // Initial page + one (repeating) continuation try.
      expect(h.innerTube.requests, hasLength(2));

      await h.controller.jumpToQueueIndex(2);
      await _flush();
      expect(h.innerTube.requests, hasLength(2));

      // Switch back to repeat-off (all -> one -> off) and turn on shuffle.
      h.controller.cycleRepeatMode();
      h.controller.cycleRepeatMode();
      h.controller.toggleShuffle();
      await h.controller.jumpToQueueIndex(3);
      await _flush();
      expect(h.innerTube.requests, hasLength(2));
    });

    test('trims old radio history past limit while still excluding trimmed tracks',
        () async {
      final h = _makeHarness();
      final longList = [
        for (var i = 0; i < 45; i++) _track('yt:h$i', 'History Song $i', videoId: 'h$i'),
      ];
      // Every page carries one brand-new track so the pool never runs dry
      // (an exhausted pool deliberately loops back past trimmed history).
      var page = 0;
      h.innerTube.handler = (req) async {
        page++;
        return (
          tracks: [
            _track('yt:h0', 'History Song 0', videoId: 'h0'),
            if (page == 1) ...[
              _track('yt:fresh1', 'Brand New One', videoId: 'fresh1'),
              _track('yt:fresh2', 'Brand New Two', videoId: 'fresh2'),
            ] else
              _track('yt:more$page', 'More Song $page', videoId: 'more$page'),
          ],
          playlistId: 'RDAMVMh44',
          continuation: 'tokNext',
        );
      };

      await h.controller.playTrack(longList.last, contextQueue: longList);
      await _flush();
      await h.controller.skipToNext();
      await _flush();

      final s = h.container.read(playerControllerProvider);
      // After reaching index 44 and trimming to keep 40 tracks behind it,
      // h0..h3 were dropped (shifting index 44 -> 40) before advancing to 41.
      expect(s.currentIndex, PlayerController.maxRadioHistoryBehind + 1);
      expect(s.queue.any((t) => t.id == 'yt:h0'), isFalse);
      expect(s.queue.map((t) => t.id), containsAll(['yt:fresh1', 'yt:fresh2']));

      // Advancing to the last track tries to re-introduce trimmed h0, which stays filtered.
      await h.controller.jumpToQueueIndex(s.queue.length - 1);
      await _flush();
      expect(
        h.container.read(playerControllerProvider).queue.any((t) => t.id == 'yt:h0'),
        isFalse,
      );
    });
  });

  group('HomeFeedController hydration race', () {
    test('prepends Similar-to shelf once LibraryController finishes hydrating',
        () async {
      final recent = _track('yt:seed', 'Sobakasu', videoId: 'seed');
      SharedPreferences.setMockInitialValues({
        'recent_tracks': jsonEncode([recent.toJson()]),
      });
      final innerTube = _FakeRadioInnerTube()
        ..handler = (req) async => (
              tracks: [
                _track('yt:dup', 'Sobakasu (Cover by X)', videoId: 'dup'),
                _track('yt:r1', 'Over Drive', videoId: 'r1'),
              ],
              playlistId: 'RDAMVMseed',
              continuation: null,
            );
      final container = ProviderContainer(
        overrides: [
          innerTubeServiceProvider.overrideWithValue(innerTube),
          localStorageProvider.overrideWithValue(LocalStorage()),
        ],
      );
      addTearDown(() async {
        await _flush();
        container.dispose();
      });

      // Reading homeFeedControllerProvider triggers initial refresh before LibraryController hydrates.
      container.read(homeFeedControllerProvider);
      await _flush();

      final shelves = container.read(homeFeedControllerProvider).shelves;
      expect(shelves, hasLength(1));
      expect(shelves.first.title, 'Similar to "Sobakasu"');
      expect(shelves.first.tracks.map((t) => t.id), ['yt:r1']);
      expect(innerTube.requests, hasLength(1));
    });
  });
}
