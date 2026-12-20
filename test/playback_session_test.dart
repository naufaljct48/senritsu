import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show MaterialApp, Scaffold;
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:reicons/reicons.dart';
import 'package:senritsu/app.dart';
import 'package:senritsu/core/theme/app_theme.dart';
import 'package:senritsu/data/models/lyric_line.dart';
import 'package:senritsu/data/models/playlist.dart';
import 'package:senritsu/data/models/theme_settings.dart';
import 'package:senritsu/data/models/track.dart';
import 'package:senritsu/data/services/audio_handler.dart';
import 'package:senritsu/data/services/innertube_service.dart';
import 'package:senritsu/data/services/lyrics_service.dart';
import 'package:senritsu/data/services/spotify_service.dart';
import 'package:senritsu/data/storage/local_storage.dart';
import 'package:senritsu/features/home/home_screen.dart';
import 'package:senritsu/features/player/mini_player.dart';
import 'package:senritsu/features/search/search_screen.dart';
import 'package:senritsu/features/splash/splash_overlay.dart';
import 'package:senritsu/state/library_controller.dart';
import 'package:senritsu/state/player_controller.dart';
import 'package:senritsu/state/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _queueKey = 'playback_session_queue';
const _stateKey = 'playback_session_state';

Track _yt(
  String id, {
  String title = 'Track',
  Duration duration = const Duration(minutes: 3),
  String? videoId,
}) =>
    Track(
      id: id,
      title: title,
      artist: 'Artist',
      album: 'Album',
      duration: duration,
      source: TrackSource.youtubeMusic,
      videoId: videoId ?? id,
    );

Track _sp(
  String id, {
  String? videoId,
  Duration duration = const Duration(minutes: 3),
}) =>
    Track(
      id: id,
      title: 'Track $id',
      artist: 'Artist',
      duration: duration,
      source: TrackSource.spotify,
      videoId: videoId,
      spotifyId: id,
    );

SavedPlaybackState _saved({
  int index = 0,
  String trackId = 't0',
  int positionMs = 42000,
  bool shuffle = false,
  String repeatMode = 'off',
}) =>
    SavedPlaybackState(
      index: index,
      trackId: trackId,
      positionMs: positionMs,
      shuffle: shuffle,
      repeatMode: repeatMode,
    );

class _RecordingStorage extends LocalStorage {
  int queueWrites = 0;
  int stateWrites = 0;
  int clears = 0;
  final List<String> ops = [];
  Completer<void>? readGate;

  @override
  Future<({List<Track> queue, SavedPlaybackState state})?>
      getPlaybackSession() async {
    if (readGate != null) await readGate!.future;
    return super.getPlaybackSession();
  }

  @override
  Future<void> savePlaybackQueue(List<Track> queue) async {
    queueWrites++;
    ops.add('queue');
    await super.savePlaybackQueue(queue);
  }

  @override
  Future<void> savePlaybackState(SavedPlaybackState state) async {
    stateWrites++;
    ops.add('state:${state.positionMs}');
    await super.savePlaybackState(state);
  }

  @override
  Future<void> clearPlaybackSession() async {
    clears++;
    ops.add('clear');
    await super.clearPlaybackSession();
  }
}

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

class _OpenCall {
  final String kind;
  final Track track;
  final Duration startAt;
  final bool play;

  _OpenCall(this.kind, this.track, this.startAt, this.play);
}

class _FakeAudioHandler implements SenritsuAudioHandler {
  @override
  void setMaxStreamCacheMb(int mb) {}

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

  bool cached = false;
  @override
  bool playRequested = true;
  int playCalls = 0;
  int pauseCalls = 0;
  final List<Duration> seeks = [];
  final List<_OpenCall> opens = [];

  @override
  Future<bool> playFromCacheIfAvailable(
    Track track, {
    bool allowLowQuality = false,
    Duration startAt = Duration.zero,
    bool play = true,
    bool Function()? beforeOpen,
  }) async {
    if (!cached) return false;
    if (beforeOpen != null && !beforeOpen()) return false;
    opens.add(_OpenCall('cache', track, startAt, play));
    return true;
  }

  @override
  Future<void> playResolvedTrack(
    Track track,
    String streamUrl, {
    Map<String, String> httpHeaders = const {},
    bool lowQuality = false,
    Duration startAt = Duration.zero,
    bool play = true,
    bool Function()? beforeOpen,
  }) async {
    if (beforeOpen != null && !beforeOpen()) return;
    opens.add(_OpenCall('stream', track, startAt, play));
  }

  @override
  Future<void> play() async {
    playCalls++;
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
  }

  @override
  Future<bool> isTrackCached(String videoId, {bool allowLowQuality = false}) async =>
      cached;

  @override
  Future<void> dispose() => player.stream.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeInnerTube extends InnerTubeService {
  @override
  Future<List<HomeShelf>> fetchYtMusicHomeShelves() async => [];

  @override
  Future<List<Track>> searchSongs(String query, {int limit = 18}) async => [];

  ResolvedAudioStream? nextStream;
  Future<ResolvedAudioStream?> Function(String)? resolve;
  int resolveCalls = 0;

  @override
  Future<ResolvedAudioStream?> resolveAudioStream(
    String videoId, {
    List<String> pipedInstances = const [],
    bool forceRefresh = false,
    bool lowQuality = false,
  }) async {
    resolveCalls++;
    if (resolve != null) return resolve!(videoId);
    return nextStream;
  }

  @override
  Future<({List<Track> tracks, String? playlistId, String? continuation})>
      fetchRadioPage({
    required String videoId,
    String? playlistId,
    String? continuation,
    int limit = 40,
  }) async =>
      (tracks: const <Track>[], playlistId: null, continuation: null);

  @override
  Future<void> preResolve(
    String videoId, {
    List<String> pipedInstances = const [],
    bool lowQuality = false,
  }) async {}
}

class _FakeLyrics extends LyricsService {
  final List<String> requestedIds = [];
  bool fail = false;

  @override
  Future<LyricsResult> fetchLyrics(Track track) async {
    requestedIds.add(track.id);
    if (fail) throw const FormatException('bad lyric');
    return const LyricsResult(synced: [], provider: 'none');
  }
}

class _CountingSpotify extends SpotifyService {
  int matchCalls = 0;
  UserPlaylist? playlist;

  @override
  Future<UserPlaylist?> fetchPublicPlaylist(String playlistId, {String? spDc}) async =>
      playlist;

  @override
  Future<Track> matchToYouTube(
    Track spotifyTrack,
    InnerTubeService innerTube,
  ) async {
    matchCalls++;
    return spotifyTrack;
  }
}

Future<void> _flush() async {
  // LibraryController._hydrate performs 12 sequential SharedPreferences reads.
  for (var i = 0; i < 30; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> _seedPrefs(List<Track> queue, SavedPlaybackState saved,
    {Map<String, Object> extra = const {}}) async {
  SharedPreferences.setMockInitialValues({
    _queueKey: jsonEncode(queue.map((t) => t.toJson()).toList()),
    _stateKey: jsonEncode(saved.toJson()),
    ...extra,
  });
}

({
  ProviderContainer container,
  PlayerController controller,
  _FakeAudioHandler handler,
  _FakeInnerTube innerTube,
  _FakeLyrics lyrics,
  _CountingSpotify spotify,
  _RecordingStorage storage,
}) _makeHarness({_RecordingStorage? storage}) {
  final handler = _FakeAudioHandler();
  final innerTube = _FakeInnerTube();
  final lyrics = _FakeLyrics();
  final spotify = _CountingSpotify();
  final store = storage ?? _RecordingStorage();
  final container = ProviderContainer(
    overrides: [
      audioHandlerProvider.overrideWithValue(handler),
      innerTubeServiceProvider.overrideWithValue(innerTube),
      lyricsServiceProvider.overrideWithValue(lyrics),
      spotifyServiceProvider.overrideWithValue(spotify),
      localStorageProvider.overrideWithValue(store),
    ],
  );
  addTearDown(() async {
    await _flush();
    container.dispose();
    await handler.dispose();
  });
  container.read(playerControllerProvider);
  final controller = container.read(playerControllerProvider.notifier);
  return (
    container: container,
    controller: controller,
    handler: handler,
    innerTube: innerTube,
    lyrics: lyrics,
    spotify: spotify,
    storage: store,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PlaybackSessionTracker.clampRestoredPosition', () {
    const threeMin = Duration(minutes: 3);

    test('keeps valid mid-track positions and clamps non-positive to zero', () {
      expect(PlaybackSessionTracker.clampRestoredPosition(-500, threeMin),
          Duration.zero);
      expect(PlaybackSessionTracker.clampRestoredPosition(0, threeMin),
          Duration.zero);
      expect(PlaybackSessionTracker.clampRestoredPosition(65432, threeMin),
          const Duration(milliseconds: 65432));
    });

    test('resets positions within 3 seconds of the end or past it', () {
      expect(PlaybackSessionTracker.clampRestoredPosition(176999, threeMin),
          const Duration(milliseconds: 176999));
      expect(PlaybackSessionTracker.clampRestoredPosition(177000, threeMin),
          Duration.zero);
      expect(PlaybackSessionTracker.clampRestoredPosition(179500, threeMin),
          Duration.zero);
      expect(PlaybackSessionTracker.clampRestoredPosition(180000, threeMin),
          Duration.zero);
      expect(PlaybackSessionTracker.clampRestoredPosition(240000, threeMin),
          Duration.zero);
      expect(
        PlaybackSessionTracker.clampRestoredPosition(
            1000, const Duration(seconds: 3)),
        Duration.zero,
      );
    });

    test('resets implausible positions when duration is unknown', () {
      const limitMs = 12 * 60 * 60 * 1000;
      expect(PlaybackSessionTracker.clampRestoredPosition(45000, Duration.zero),
          const Duration(seconds: 45));
      expect(
        PlaybackSessionTracker.clampRestoredPosition(limitMs, Duration.zero),
        const Duration(hours: 12),
      );
      expect(
        PlaybackSessionTracker.clampRestoredPosition(limitMs + 1, Duration.zero),
        Duration.zero,
      );
      expect(
        PlaybackSessionTracker.clampRestoredPosition(
            45000, const Duration(seconds: -5)),
        const Duration(seconds: 45),
      );
    });
  });

  group('RestoredPlaybackSession.tryBuild', () {
    final queue = [_yt('t0'), _yt('t1', duration: const Duration(seconds: 100))];

    test('accepts a matching session and clamps position', () {
      final restored = RestoredPlaybackSession.tryBuild(
        queue,
        _saved(
          index: 1,
          trackId: 't1',
          positionMs: 30500,
          shuffle: true,
          repeatMode: 'all',
        ),
      );
      expect(restored, isNotNull);
      expect(restored!.currentIndex, 1);
      expect(restored.position, const Duration(milliseconds: 30500));
      expect(restored.duration, const Duration(seconds: 100));
      expect(restored.shuffle, isTrue);
      expect(restored.repeatMode, SenritsuRepeatMode.all);
    });

    test('rejects missing, empty, out-of-range, mismatched, or bad mode data',
        () {
      expect(RestoredPlaybackSession.tryBuild(null, _saved()), isNull);
      expect(RestoredPlaybackSession.tryBuild(queue, null), isNull);
      expect(RestoredPlaybackSession.tryBuild(const [], _saved()), isNull);
      expect(RestoredPlaybackSession.tryBuild(queue, _saved(index: -1)), isNull);
      expect(RestoredPlaybackSession.tryBuild(queue, _saved(index: 2)), isNull);
      expect(
        RestoredPlaybackSession.tryBuild(
            queue, _saved(index: 1, trackId: 't0')),
        isNull,
      );
      expect(
        RestoredPlaybackSession.tryBuild(
            queue, _saved(repeatMode: 'unknown')),
        isNull,
      );
    });

    test('normalizes negative stored track duration to zero', () {
      final restored = RestoredPlaybackSession.tryBuild(
        [_yt('t0', duration: const Duration(seconds: -10))],
        _saved(index: 0, trackId: 't0', positionMs: 5000),
      );
      expect(restored, isNotNull);
      expect(restored!.duration, Duration.zero);
      expect(restored.position, const Duration(seconds: 5));
    });
  });

  group('LocalStorage playback session', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('round-trips queue and state and clears both keys', () async {
      final storage = LocalStorage();
      expect(await storage.getPlaybackSession(), isNull);

      final queue = [_yt('yt1', title: 'One'), _sp('sp2')];
      final saved = _saved(
        index: 1,
        trackId: 'sp2',
        positionMs: 12345,
        shuffle: true,
        repeatMode: 'one',
      );
      await storage.savePlaybackQueue(queue);
      await storage.savePlaybackState(saved);

      final loaded = await LocalStorage().getPlaybackSession();
      expect(loaded, isNotNull);
      expect(loaded!.queue.map((t) => t.id), ['yt1', 'sp2']);
      expect(loaded.queue[1].source, TrackSource.spotify);
      expect(loaded.queue[1].videoId, isNull);
      expect(loaded.state, saved);

      await storage.clearPlaybackSession();
      expect(await storage.getPlaybackQueue(), isNull);
      expect(await storage.getPlaybackState(), isNull);
      expect(await storage.getPlaybackSession(), isNull);
    });

    test('round-trips radioSeedVideoId and tolerates states saved without it', () {
      const withSeed = SavedPlaybackState(
        index: 2,
        trackId: 't2',
        positionMs: 1000,
        shuffle: false,
        repeatMode: 'off',
        radioSeedVideoId: 'origin',
      );
      final decoded = SavedPlaybackState.tryFromJson(
        jsonDecode(jsonEncode(withSeed.toJson())),
      );
      expect(decoded, withSeed);
      expect(decoded!.radioSeedVideoId, 'origin');
      expect(decoded == _saved(index: 2, trackId: 't2', positionMs: 1000), isFalse);

      final legacy = _saved().toJson();
      expect(legacy.containsKey('radioSeedVideoId'), isFalse);
      final old = SavedPlaybackState.tryFromJson(jsonDecode(jsonEncode(legacy)));
      expect(old, _saved());
      expect(old!.radioSeedVideoId, isNull);

      final badSeed = SavedPlaybackState.tryFromJson({
        ..._saved().toJson(),
        'radioSeedVideoId': 42,
      });
      expect(badSeed?.radioSeedVideoId, isNull);
    });

    test('returns null without throwing on corrupt or partial values', () async {
      final validQueue = jsonEncode([_yt('t0').toJson()]);
      final validState = jsonEncode(_saved().toJson());
      final cases = <Map<String, Object>>[
        {_queueKey: validQueue},
        {_stateKey: validState},
        {_queueKey: 42, _stateKey: validState},
        {_queueKey: validQueue, _stateKey: false},
        {_queueKey: '{bad json', _stateKey: validState},
        {_queueKey: validQueue, _stateKey: '{bad json'},
        {_queueKey: jsonEncode({'not': 'a list'}), _stateKey: validState},
        {_queueKey: jsonEncode(['bad item']), _stateKey: validState},
        {
          // One bad track invalidates the whole queue instead of shifting indices.
          _queueKey: jsonEncode([{'id': 99}, _yt('t0').toJson()]),
          _stateKey: validState,
        },
        {
          _queueKey: jsonEncode([_yt('').toJson()]),
          _stateKey: jsonEncode(_saved(trackId: '').toJson()),
        },
        {
          _queueKey: validQueue,
          _stateKey: jsonEncode({
            'index': 0,
            'trackId': 't0',
            'positionMs': 1.5,
            'shuffle': false,
            'repeatMode': 'off',
          }),
        },
        {
          _queueKey: validQueue,
          _stateKey: jsonEncode({'index': 0, 'trackId': 't0'}),
        },
      ];
      for (final values in cases) {
        SharedPreferences.setMockInitialValues(values);
        expect(await LocalStorage().getPlaybackSession(), isNull);
      }
    });
  });

  group('PlaybackSessionTracker', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('writes queue only when contents change and skips unchanged saves',
        () async {
      var now = DateTime(2026, 1, 1, 12, 0, 0);
      final storage = _RecordingStorage();
      final tracker = PlaybackSessionTracker(storage, now: () => now);
      final q = [_yt('t0'), _yt('t1')];

      final s0 = PlayerUiState(queue: q, currentIndex: 0);
      await tracker.save(s0);
      expect(storage.queueWrites, 1);
      expect(storage.stateWrites, 1);
      expect(storage.ops, ['queue', 'state:0']);

      // Identical state is a no-op.
      await tracker.save(s0);
      expect(storage.queueWrites, 1);
      expect(storage.stateWrites, 1);

      // Position, shuffle, repeat, and an equal copied list only write state.
      await tracker.save(s0.copyWith(
        queue: [_yt('t0'), _yt('t1')],
        position: const Duration(seconds: 25),
        shuffle: true,
        repeatMode: SenritsuRepeatMode.all,
      ));
      expect(storage.queueWrites, 1);
      expect(storage.stateWrites, 2);

      // Reordering or updating a track videoId rewrites the queue.
      await tracker.save(s0.copyWith(
        queue: [_yt('t1'), _yt('t0')],
        currentIndex: 1,
        position: const Duration(seconds: 25),
        shuffle: true,
        repeatMode: SenritsuRepeatMode.all,
      ));
      expect(storage.queueWrites, 2);
      expect(storage.stateWrites, 3);

      await tracker.save(s0.copyWith(
        queue: [_yt('t1'), _yt('t0', videoId: 'newVid')],
        currentIndex: 1,
        position: const Duration(seconds: 25),
        shuffle: true,
        repeatMode: SenritsuRepeatMode.all,
      ));
      expect(storage.queueWrites, 3);
      expect(storage.stateWrites, 3);
    });

    test('throttles periodic saves to 10 seconds and skips idle ticks',
        () async {
      var now = DateTime(2026, 1, 1, 12, 0, 0);
      final storage = _RecordingStorage();
      final tracker = PlaybackSessionTracker(storage, now: () => now);
      final q = [_yt('t0')];
      final base = PlayerUiState(queue: q, currentIndex: 0, isPlaying: true);

      await tracker.save(base);
      expect(storage.stateWrites, 1);

      now = now.add(const Duration(seconds: 9));
      await tracker.save(
        base.copyWith(position: const Duration(seconds: 9)),
        periodic: true,
      );
      expect(storage.stateWrites, 1);

      // At 10 s with no position movement, nothing is written yet.
      now = now.add(const Duration(seconds: 1));
      await tracker.save(base, periodic: true);
      expect(storage.stateWrites, 1);

      // Once position advances past the 10 s mark, state flushes without queue.
      now = now.add(const Duration(milliseconds: 200));
      await tracker.save(
        base.copyWith(position: const Duration(seconds: 10)),
        periodic: true,
      );
      expect(storage.queueWrites, 1);
      expect(storage.stateWrites, 2);

      // Resetting the clock pushes the next periodic flush out by another 10 s.
      now = now.add(const Duration(seconds: 8));
      tracker.resetPeriodicClock();
      now = now.add(const Duration(seconds: 5));
      await tracker.save(
        base.copyWith(position: const Duration(seconds: 23)),
        periodic: true,
      );
      expect(storage.stateWrites, 2);

      now = now.add(const Duration(seconds: 5));
      await tracker.save(
        base.copyWith(position: const Duration(seconds: 28)),
        periodic: true,
      );
      expect(storage.stateWrites, 3);
    });

    test('only clears storage when a session was previously persisted or seeded',
        () async {
      final storage = _RecordingStorage();
      final tracker = PlaybackSessionTracker(storage);

      // Before restore or any save, an empty state must not delete disk data.
      await tracker.save(const PlayerUiState());
      expect(storage.clears, 0);

      final q = [_yt('t0')];
      final restored = RestoredPlaybackSession.tryBuild(q, _saved())!;
      tracker.seed(restored);
      await tracker.save(PlayerUiState(
        queue: q,
        currentIndex: 0,
        position: const Duration(milliseconds: 42000),
      ));
      expect(storage.queueWrites, 0);
      expect(storage.stateWrites, 0);

      await tracker.save(const PlayerUiState());
      expect(storage.clears, 1);

      // A second empty save does not issue another remove.
      await tracker.save(const PlayerUiState());
      expect(storage.clears, 1);
    });

    test('clamps negative positions to zero when saving', () async {
      final storage = _RecordingStorage();
      final tracker = PlaybackSessionTracker(storage);
      await tracker.save(PlayerUiState(
        queue: [_yt('t0')],
        currentIndex: 0,
        position: const Duration(milliseconds: -250),
      ));
      expect((await storage.getPlaybackState())?.positionMs, 0);
    });
  });

  group('PlayerController restore and continuation', () {
    setUp(() {
      TestWidgetsFlutterBinding.instance
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });

    testWidgets('offline launch dismisses the splash with a restored kanji title',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _seedPrefs([_yt('t0', title: '髙の夜')], _saved());
      final handler = _FakeAudioHandler();
      final innerTube = _FakeInnerTube();
      final container = ProviderContainer(overrides: [
        audioHandlerProvider.overrideWithValue(handler),
        innerTubeServiceProvider.overrideWithValue(innerTube),
        lyricsServiceProvider.overrideWithValue(_FakeLyrics()),
      ]);
      addTearDown(handler.dispose);
      addTearDown(innerTube.dispose);
      addTearDown(container.dispose);
      await tester.runAsync(
        () => container.read(romanizerServiceProvider).ensureLoaded(),
      );
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const SenritsuApp(),
      ));
      expect(find.byType(SplashOverlay), findsOneWidget);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 950));
      await tester.pump(const Duration(milliseconds: 420));
      expect(find.byType(SplashOverlay), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(MiniPlayer), findsOneWidget);
      expect(find.textContaining('髙 no yoru'), findsOneWidget);
      expect(handler.opens, isEmpty);
    });

    test('bad library entries and lyrics do not abort a cold restore', () async {
      final track = _yt('t0', title: '髙の夜');
      final likes = jsonEncode([null, {'id': 42}, track.toJson()]);
      await _seedPrefs([track], _saved(), extra: {
        'liked_tracks': likes,
        'recent_tracks': '{',
        'user_playlists': jsonEncode([{}, {'id': 'p1', 'name': 'One'}]),
        'downloaded_tracks': likes,
        'track_video_overrides': 'oops',
        'track_video_matches': '{"t0":"abc","invalid":false}',
        'theme_settings': 7,
        'piped_instances': true,
        'spotify_sp_dc': 14,
      });
      final h = _makeHarness();
      h.lyrics.fail = true;
      h.container.read(libraryControllerProvider);
      await _flush();
      final lib = h.container.read(libraryControllerProvider);
      expect(lib.isHydrated, isTrue);
      expect(lib.likedTracks.single.id, 't0');
      expect(lib.recentTracks, isEmpty);
      expect(lib.playlists.single.id, 'p1');
      expect(lib.videoOverrides, isEmpty);
      expect(lib.videoMatches, {'t0': 'abc'});
      expect((await h.storage.getDownloadedTracks()).single.id, 't0');
      expect((await SharedPreferences.getInstance()).get('liked_tracks'), likes);
      final player = h.container.read(playerControllerProvider);
      expect(player.currentTrack?.title, track.title);
      expect(player.isLoadingLyrics, isFalse);
      expect(h.lyrics.requestedIds, ['t0']);
      expect(h.handler.opens, isEmpty);
      expect(h.storage.clears, 0);
    });

    test('restores silently paused without opening audio or resolving streams',
        () async {
      final queue = [_yt('t0'), _yt('t1', duration: const Duration(seconds: 200))];
      await _seedPrefs(
        queue,
        _saved(
          index: 1,
          trackId: 't1',
          positionMs: 55000,
          shuffle: true,
          repeatMode: 'all',
        ),
      );
      final h = _makeHarness();
      await _flush();

      final s = h.container.read(playerControllerProvider);
      expect(s.queue.map((t) => t.id), ['t0', 't1']);
      expect(s.currentIndex, 1);
      expect(s.position, const Duration(seconds: 55));
      expect(s.duration, const Duration(seconds: 200));
      expect(s.isPlaying, isFalse);
      expect(s.shuffle, isTrue);
      expect(s.repeatMode, SenritsuRepeatMode.all);
      expect(h.handler.opens, isEmpty);
      expect(h.handler.playCalls, 0);
      expect(h.handler.seeks, isEmpty);
      expect(h.innerTube.resolveCalls, 0);
      expect(h.lyrics.requestedIds, ['t1']);
      expect(h.storage.queueWrites, 0);
      expect(h.storage.stateWrites, 0);

      // Stray startup zero tick from mpv must not wipe the restored position.
      h.handler.player.stream.positionCtrl.add(Duration.zero);
      await _flush();
      expect(h.container.read(playerControllerProvider).position,
          const Duration(seconds: 55));
    });

    test('drops delayed restore if live playback starts first', () async {
      await _seedPrefs([_yt('old')], _saved(trackId: 'old', positionMs: 30000));
      final gate = Completer<void>();
      final h = _makeHarness(storage: _RecordingStorage()..readGate = gate);
      h.handler.cached = true;

      await h.controller.playTrack(_yt('live'));
      gate.complete();
      await _flush();

      final s = h.container.read(playerControllerProvider);
      expect(s.currentTrack?.id, 'live');
      expect(s.queue.map((t) => t.id), ['live']);
      expect(h.handler.opens.single.track.id, 'live');
    });

    test('seek before play only updates state and saved cursor; cached play uses startAt with no network',
        () async {
      await _seedPrefs([_yt('t0')], _saved(trackId: 't0', positionMs: 20000));
      final h = _makeHarness();
      h.handler.cached = true;
      await _flush();

      await h.controller.seek(const Duration(seconds: 75));
      await _flush();
      expect(h.container.read(playerControllerProvider).position,
          const Duration(seconds: 75));
      expect(h.handler.seeks, isEmpty);
      expect(h.handler.opens, isEmpty);
      expect(h.storage.queueWrites, 0);
      expect(h.storage.stateWrites, 1);
      expect((await h.storage.getPlaybackState())?.positionMs, 75000);

      await h.controller.togglePlayPause();
      expect(h.handler.opens, hasLength(1));
      expect(h.handler.opens.single.kind, 'cache');
      expect(h.handler.opens.single.startAt, const Duration(seconds: 75));
      expect(h.handler.seeks, isEmpty);
      expect(h.innerTube.resolveCalls, 0);

      // Pending restore is over; subsequent seek forwards to the audio handler.
      await h.controller.seek(const Duration(seconds: 90));
      expect(h.handler.seeks, [const Duration(seconds: 90)]);
    });

    test('stream play and remote idle play both open via startAt without open-then-seek',
        () async {
      await _seedPrefs([_yt('t0')], _saved(trackId: 't0', positionMs: 64000));
      final h = _makeHarness();
      h.innerTube.nextStream = const ResolvedAudioStream(
        url: 'https://example.com/audio',
      );
      await _flush();

      await h.handler.onPlayIdle!.call();
      expect(h.innerTube.resolveCalls, 1);
      expect(h.handler.opens, hasLength(1));
      expect(h.handler.opens.single.kind, 'stream');
      expect(h.handler.opens.single.startAt, const Duration(seconds: 64));
      expect(h.handler.seeks, isEmpty);
    });

    testWidgets('Search keeps the imported Spotify playlist through completion',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final h = _makeHarness();
      h.handler.cached = true;
      h.spotify.playlist = UserPlaylist(
        id: 'qa_playlist',
        name: 'Test playlist',
        tracks: [_sp('a', videoId: 'v1'), _sp('b', videoId: 'v2')],
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: MaterialApp(
            theme: AppTheme.dark,
            home: const Scaffold(
              body: SearchScreen(
                initialQuery: 'https://open.spotify.com/playlist/0123456789012345678901',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Avoid real network interface discovery under the widget test clock.
      h.container.read(dataSaverPolicyProvider).mode = DataSaverMode.off;
      await tester.tap(find.text('Track a'));
      await tester.pumpAndSettle();
      expect(h.container.read(playerControllerProvider).queue, hasLength(2));
      expect(h.handler.opens.single.track.id, 'a');
      h.handler.onTrackCompleted!();
      await tester.pumpAndSettle();
      expect(h.handler.opens.map((o) => o.track.id), ['a', 'b']);
    });

    test('Spotify playlist continues from the tapped occurrence of a song', () async {
      SharedPreferences.setMockInitialValues({});
      final h = _makeHarness();
      h.handler.cached = true;
      final queue = [
        _sp('a', videoId: 'v1'),
        _sp('b', videoId: 'v2'),
        _sp('a', videoId: 'v1'),
        _sp('c', videoId: 'v3'),
      ];
      await h.controller.playTrack(queue[2], contextQueue: queue);
      expect(h.container.read(playerControllerProvider).currentIndex, 2);
      h.handler.onTrackCompleted!();
      await _flush();
      expect(h.handler.opens.map((o) => o.track.id), ['a', 'c']);
    });

    testWidgets('mini player accepts repeated Next taps during loading', (tester) async {
      SharedPreferences.setMockInitialValues({
        'theme_settings': '{"dataSaverMode":"off"}',
      });
      final h = _makeHarness();
      final pending = Completer<ResolvedAudioStream?>();
      h.innerTube.resolve = (id) async {
        if (id == 'slow') return pending.future;
        return ResolvedAudioStream(url: 'file:///$id');
      };
      final queue = [
        _yt('a', title: 'First'),
        _sp('b', videoId: 'slow'),
        _yt('c', title: 'Third'),
        _sp('d', videoId: 'fourth'),
      ];
      h.container.read(dataSaverPolicyProvider).mode = DataSaverMode.off;
      await h.controller.playTrack(queue.first, contextQueue: queue);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: MaterialApp(
            theme: AppTheme.dark,
            home: const Scaffold(bottomNavigationBar: MiniPlayer()),
          ),
        ),
      );
      final next = find.byIcon(ReiconFilledIcons.skipNext);
      await tester.tap(next);
      await tester.pump();
      expect(h.innerTube.resolveCalls, 2);
      expect(h.container.read(playerControllerProvider).isResolving, isTrue);
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(find.text('Third'), findsOneWidget);
      await tester.tap(next);
      pending.complete(const ResolvedAudioStream(url: 'file:///late'));
      await tester.pumpAndSettle();
      expect(find.text('Track d'), findsOneWidget);
      expect(h.handler.opens.map((o) => o.track.id), ['a', 'c', 'd']);
      expect(h.handler.opens.every((o) => o.play), isTrue);
    });

    test('Next while resolving B opens C and ignores a late B result', () async {
      SharedPreferences.setMockInitialValues({});
      final h = _makeHarness();
      final started = Completer<void>();
      final delayed = Completer<ResolvedAudioStream?>();
      h.innerTube.resolve = (id) async {
        if (id == 'b') {
          started.complete();
          return delayed.future;
        }
        return ResolvedAudioStream(url: 'file:///$id');
      };
      final queue = [_yt('a'), _sp('spotify-b', videoId: 'b'), _yt('c')];
      await h.controller.playTrack(queue.first, contextQueue: queue);
      final firstNext = h.controller.skipToNext();
      await started.future.timeout(const Duration(seconds: 3));
      h.handler.onTrackCompleted!(); // Late EOF from A.
      await h.handler.onSkipNext!();
      delayed.complete(const ResolvedAudioStream(url: 'file:///b'));
      await firstNext;
      expect(h.handler.opens.map((o) => o.track.id), ['a', 'c']);
      expect(h.handler.opens.last.play, isTrue);
      expect(h.container.read(playerControllerProvider).currentTrack?.id, 'c');
    });

    test('completion skips an unmatched Spotify entry in an explicit queue', () async {
      SharedPreferences.setMockInitialValues({});
      final h = _makeHarness();
      h.handler.cached = true;
      final queue = [_sp('a', videoId: 'v1'), _sp('b'), _sp('c', videoId: 'v3')];
      await h.controller.playTrack(queue.first, contextQueue: queue);
      h.handler.onTrackCompleted!();
      await _flush();
      expect(h.handler.opens.map((o) => o.track.id), ['a', 'c']);
      expect(h.container.read(playerControllerProvider).currentIndex, 2);
    });

    test('automatic advance stops at three failures and manual Play retries that entry',
        () async {
      SharedPreferences.setMockInitialValues({});
      final h = _makeHarness();
      h.handler.cached = true;
      final queue = [_yt('first'), for (var i = 1; i <= 5; i++) _yt('t$i')];
      await h.controller.playTrack(queue.first, contextQueue: queue);
      h.handler.cached = false;
      h.handler.onTrackCompleted!();
      await _flush();
      expect(h.innerTube.resolveCalls, 3);
      expect(h.container.read(playerControllerProvider).currentTrack?.id, 't3');
      h.handler.cached = true;
      await h.handler.onPlayIdle!();
      expect(h.handler.opens.last.track.id, 't3');
      expect(h.handler.onPlayIdle, isNull);
    });

    test('Play retries the selected song after an empty stream result', () async {
      SharedPreferences.setMockInitialValues({});
      final h = _makeHarness();
      h.handler.cached = true;
      await h.controller.playTrack(_yt('old'));
      h.handler.cached = false;
      await h.controller.playTrack(_yt('new'));
      expect(h.container.read(playerControllerProvider).errorMessage, isNotNull);
      h.handler.player.stream.positionCtrl.add(const Duration(seconds: 42));
      h.handler.onTrackCompleted!();
      await _flush();
      expect(h.container.read(playerControllerProvider).position, Duration.zero);
      h.innerTube.nextStream = const ResolvedAudioStream(url: 'file:///new');
      await h.controller.togglePlayPause();
      expect(h.handler.opens.map((o) => o.track.id), ['old', 'new']);
      expect(h.handler.playCalls, 0);
    });

    for (final requested in [true, false]) {
      test('recovery respects play intent $requested after the engine stops', () async {
        SharedPreferences.setMockInitialValues({});
        final h = _makeHarness();
        h.handler.cached = true;
        await h.controller.playTrack(_yt('song'));
        h.handler.player.state.playing = false;
        h.handler.onPlaybackError!('interrupted');
        h.handler.onTrackCompleted!();
        h.handler.playRequested = requested;
        await Future<void>.delayed(const Duration(milliseconds: 600));
        expect(h.handler.opens, hasLength(2));
        expect(h.handler.opens.last.play, requested);
      });
    }

    test('unresolvable restored track keeps queue, reports error, and can retry via play',
        () async {
      await _seedPrefs(
        [_yt('t0'), _yt('t1')],
        _saved(index: 0, trackId: 't0', positionMs: 50000),
      );
      final h = _makeHarness();
      h.innerTube.nextStream = null;
      await _flush();

      await h.controller.togglePlayPause();
      final failed = h.container.read(playerControllerProvider);
      expect(failed.queue.map((t) => t.id), ['t0', 't1']);
      expect(failed.isResolving, isFalse);
      expect(failed.errorMessage, isNotNull);
      expect(failed.position, const Duration(seconds: 50));

      h.innerTube.nextStream = const ResolvedAudioStream(
        url: 'https://example.com/recovered',
      );
      await h.controller.togglePlayPause();
      expect(h.handler.opens, hasLength(1));
      expect(h.handler.opens.single.startAt, const Duration(seconds: 50));
    });

    test('Spotify track without videoId resolves through stored library match',
        () async {
      await _seedPrefs(
        [_sp('sp:track:1')],
        _saved(index: 0, trackId: 'sp:track:1', positionMs: 33000),
        extra: {
          'track_video_matches': jsonEncode({'sp:track:1': 'matchedVid'}),
        },
      );
      final h = _makeHarness();
      h.handler.cached = true;
      // Mirror HomeScreen watching libraryControllerProvider at startup.
      h.container.read(libraryControllerProvider);
      for (var i = 0;
          i < 50 &&
              h.container.read(libraryControllerProvider).videoMatches.isEmpty;
          i++) {
        await Future<void>.delayed(Duration.zero);
      }

      await h.controller.togglePlayPause();
      expect(h.spotify.matchCalls, 0);
      expect(h.handler.opens, hasLength(1));
      expect(h.handler.opens.single.track.videoId, 'matchedVid');
      expect(h.handler.opens.single.startAt, const Duration(seconds: 33));
      expect(
        h.container.read(playerControllerProvider).currentTrack?.videoId,
        'matchedVid',
      );
    });

    test('skipToNext ends pending restore and loads next track from zero',
        () async {
      await _seedPrefs(
        [_yt('t0'), _yt('t1')],
        _saved(index: 0, trackId: 't0', positionMs: 48000),
      );
      final h = _makeHarness();
      h.handler.cached = true;
      await _flush();

      await h.controller.skipToNext();
      expect(h.container.read(playerControllerProvider).currentIndex, 1);
      expect(h.handler.opens.single.track.id, 't1');
      expect(h.handler.opens.single.startAt, Duration.zero);

      await h.controller.togglePlayPause();
      expect(h.handler.playCalls, 1);
      expect(h.handler.opens, hasLength(1));
    });

    test('jumpToQueueIndex ends pending restore and opens target from zero',
        () async {
      await _seedPrefs(
        [_yt('t0'), _yt('t1'), _yt('t2')],
        _saved(index: 0, trackId: 't0', positionMs: 48000),
      );
      final h = _makeHarness();
      h.handler.cached = true;
      await _flush();

      await h.controller.jumpToQueueIndex(2);
      expect(h.container.read(playerControllerProvider).currentIndex, 2);
      expect(h.handler.opens.single.track.id, 't2');
      expect(h.handler.opens.single.startAt, Duration.zero);
    });

    test('pausing and leaving foreground persist state without rewriting queue',
        () async {
      SharedPreferences.setMockInitialValues({});
      final h = _makeHarness();
      h.handler.cached = true;
      await _flush();

      await h.controller.playTrack(_yt('t0'));
      await _flush();
      final queueWritesAfterPlay = h.storage.queueWrites;

      h.handler.player.state.playing = true;
      h.handler.player.stream.playingCtrl.add(true);
      await _flush();

      h.handler.player.stream.positionCtrl.add(const Duration(seconds: 4));
      await _flush();
      final stateWritesBeforePause = h.storage.stateWrites;

      h.handler.player.state.playing = false;
      h.handler.player.stream.playingCtrl.add(false);
      await _flush();
      expect(h.storage.stateWrites, stateWritesBeforePause + 1);
      expect(h.storage.queueWrites, queueWritesAfterPlay);
      expect((await h.storage.getPlaybackState())?.positionMs, 4000);

      // Consecutive background lifecycle states with no position change write nothing.
      final writesAtPause = h.storage.stateWrites;
      for (final lifecycle in const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        TestWidgetsFlutterBinding.instance
            .handleAppLifecycleStateChanged(lifecycle);
      }
      await _flush();
      expect(h.storage.stateWrites, writesAtPause);

      // Advancing position and transitioning to detached writes once.
      h.handler.player.stream.positionCtrl.add(const Duration(seconds: 7));
      await _flush();
      TestWidgetsFlutterBinding.instance
          .handleAppLifecycleStateChanged(AppLifecycleState.detached);
      await _flush();
      expect(h.storage.stateWrites, writesAtPause + 1);
      expect(h.storage.queueWrites, queueWritesAfterPlay);
      expect((await h.storage.getPlaybackState())?.positionMs, 7000);
    });
  });
}
