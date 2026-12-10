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
}) =>
    Track(
      id: id,
      title: title,
      artist: artist,
      duration: const Duration(minutes: 3, seconds: 30),
      source: source,
      videoId: videoId ?? id,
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
  void Function()? onTrackCompleted;
  @override
  void Function(String error)? onPlaybackError;
  @override
  String? lastRawError;

  final List<String> openedIds = [];

  @override
  Future<bool> playFromCacheIfAvailable(
    Track track, {
    bool allowLowQuality = false,
    Duration startAt = Duration.zero,
    bool play = true,
    bool Function()? beforeOpen,
  }) async {
    if (beforeOpen != null && !beforeOpen()) return false;
    openedIds.add(track.id);
    return true;
  }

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
    Map<String, dynamic> videoItem(String id, String title, String artist, String dur) => {
          'playlistPanelVideoRenderer': {
            'videoId': id,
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
      expect(h.innerTube.requests, hasLength(1));
      expect(s.queue.map((t) => t.id), ['yt:seed', 'yt:r1', 'yt:r2']);
      expect(s.currentIndex, 0);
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

    test('uses continuation when topping up near queue end and re-seeds if continuation repeats',
        () async {
      final h = _makeHarness();
      h.innerTube.handler = (req) async {
        if (req.continuation == null && req.videoId == 'seed') {
          return (
            tracks: [
              _track('yt:r1', 'Song One', videoId: 'r1'),
              _track('yt:r2', 'Song Two', videoId: 'r2'),
              _track('yt:r3', 'Song Three', videoId: 'r3'),
            ],
            playlistId: 'RDAMVMseed',
            continuation: 'tok2',
          );
        }
        if (req.continuation == 'tok2') {
          return (
            tracks: [_track('yt:r1', 'Song One', videoId: 'r1')],
            playlistId: 'RDAMVMseed',
            continuation: 'tok3',
          );
        }
        return (
          tracks: [_track('yt:r4', 'Song Four', videoId: 'r4')],
          playlistId: 'RDAMVMr3',
          continuation: 'tok4',
        );
      };

      await h.controller.playTrack(_track('yt:seed', 'Sobakasu', videoId: 'seed'));
      await _flush();
      expect(h.innerTube.requests, hasLength(1));

      // Moving to index 1 leaves 2 tracks remaining (at threshold), triggering continuation then re-seed.
      await h.controller.skipToNext();
      await _flush();

      expect(h.innerTube.requests.length, 3);
      expect(h.innerTube.requests[1].continuation, 'tok2');
      expect(h.innerTube.requests[2].continuation, isNull);
      expect(h.innerTube.requests[2].videoId, 'r3');
      expect(
        h.container.read(playerControllerProvider).queue.map((t) => t.id),
        ['yt:seed', 'yt:r1', 'yt:r2', 'yt:r3', 'yt:r4'],
      );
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
      expect(h.innerTube.requests, hasLength(1));

      await h.controller.jumpToQueueIndex(2);
      await _flush();
      expect(h.innerTube.requests, hasLength(1));

      // Switch back to repeat-off (all -> one -> off) and turn on shuffle.
      h.controller.cycleRepeatMode();
      h.controller.cycleRepeatMode();
      h.controller.toggleShuffle();
      await h.controller.jumpToQueueIndex(3);
      await _flush();
      expect(h.innerTube.requests, hasLength(1));
    });

    test('trims old radio history past limit while still excluding trimmed tracks',
        () async {
      final h = _makeHarness();
      final longList = [
        for (var i = 0; i < 45; i++) _track('yt:h$i', 'History Song $i', videoId: 'h$i'),
      ];
      h.innerTube.handler = (req) async => (
            tracks: [
              _track('yt:h0', 'History Song 0', videoId: 'h0'),
              _track('yt:fresh1', 'Brand New One', videoId: 'fresh1'),
              _track('yt:fresh2', 'Brand New Two', videoId: 'fresh2'),
            ],
            playlistId: 'RDAMVMh44',
            continuation: 'tokNext',
          );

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
