import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/data/models/track.dart';
import 'package:senritsu/data/services/innertube_service.dart';
import 'package:senritsu/data/services/spotify_service.dart';
import 'package:senritsu/data/storage/local_storage.dart';
import 'package:senritsu/state/download_controller.dart';
import 'package:senritsu/state/library_controller.dart';
import 'package:senritsu/state/player_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SeqRandom implements Random {
  _SeqRandom(this.values);
  final List<int> values;
  int _i = 0;

  @override
  int nextInt(int max) => values[_i++ % values.length] % max;
  @override
  double nextDouble() => 0;
  @override
  bool nextBool() => false;
}

class _CountingSpotify extends SpotifyService {
  int calls = 0;

  @override
  Future<Track> matchToYouTube(Track spotifyTrack, InnerTubeService innerTube) async {
    calls++;
    return spotifyTrack.copyWith(videoId: 'yt_${spotifyTrack.id}');
  }
}

Track _yt(String id) => Track(
      id: id,
      title: id,
      artist: 'a',
      duration: const Duration(minutes: 3),
      source: TrackSource.youtubeMusic,
      videoId: id,
    );

Track _sp(String id) => Track(
      id: id,
      title: id,
      artist: 'a',
      duration: const Duration(minutes: 3),
      source: TrackSource.spotify,
    );

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(done(), isTrue);
}

void main() {
  group('NextTrackPlanner', () {
    final queue = [for (var i = 0; i < 5; i++) _yt('t$i')];

    test('shuffle reuses the planned index until invalidated', () {
      final planner = NextTrackPlanner(_SeqRandom([3, 1, 4]));
      final s = PlayerUiState(queue: queue, currentIndex: 0, shuffle: true);
      expect(planner.nextIndex(s), 3); // pre-resolve
      expect(planner.nextIndex(s), 3); // actual advance
      planner.invalidate();
      expect(planner.nextIndex(s), 1);
    });

    test('shuffle drops the plan when the planned slot holds another track', () {
      final planner = NextTrackPlanner(_SeqRandom([3, 2]));
      final s = PlayerUiState(queue: queue, currentIndex: 0, shuffle: true);
      expect(planner.nextIndex(s), 3);
      final edited = [...queue]..removeAt(1);
      expect(
        planner.nextIndex(PlayerUiState(queue: edited, currentIndex: 0, shuffle: true)),
        2,
      );
    });

    test('shuffle never returns the planned index once it is current', () {
      final planner = NextTrackPlanner(_SeqRandom([3, 3, 1]));
      expect(
        planner.nextIndex(PlayerUiState(queue: queue, currentIndex: 0, shuffle: true)),
        3,
      );
      expect(
        planner.nextIndex(PlayerUiState(queue: queue, currentIndex: 3, shuffle: true)),
        1,
      );
    });

    test('non-shuffle is always sequential, even with a stale plan', () {
      final planner = NextTrackPlanner(_SeqRandom([0]));
      expect(planner.nextIndex(PlayerUiState(queue: queue, currentIndex: 1)), 2);
      final inserted = [...queue]..insert(2, _yt('new'));
      expect(planner.nextIndex(PlayerUiState(queue: inserted, currentIndex: 1)), 2);
      expect(planner.nextIndex(PlayerUiState(queue: queue, currentIndex: 4)), isNull);
      expect(
        planner.nextIndex(PlayerUiState(
          queue: queue,
          currentIndex: 4,
          repeatMode: SenritsuRepeatMode.all,
        )),
        0,
      );
    });
  });

  group('PlayerController.shouldEmitPosition', () {
    bool emit(int pos, int last, int since, {required bool fg}) =>
        PlayerController.shouldEmitPosition(
          position: Duration(milliseconds: pos),
          lastEmitted: Duration(milliseconds: last),
          sinceLastEmit: Duration(milliseconds: since),
          foreground: fg,
        );

    test('foreground keeps the 200 ms cadence and the jump rule', () {
      expect(emit(10100, 10000, 100, fg: true), isFalse);
      expect(emit(10200, 10000, 200, fg: true), isTrue);
      expect(emit(11000, 10000, 50, fg: true), isTrue);
      expect(emit(0, 10000, 10, fg: true), isTrue);
    });

    test('background emits at most once per second for normal progress', () {
      expect(emit(10200, 10000, 200, fg: false), isFalse);
      expect(emit(10950, 10000, 950, fg: false), isFalse);
      expect(emit(11000, 10000, 1000, fg: false), isTrue);
    });

    test('background still passes seeks and track starts at once', () {
      expect(emit(40000, 10000, 100, fg: false), isTrue);
      expect(emit(2000, 10000, 100, fg: false), isTrue);
      expect(emit(0, 10000, 100, fg: false), isTrue);
    });
  });

  group('Spotify match persistence', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('matches round-trip through storage, separate from overrides', () async {
      final storage = LocalStorage();
      await Future.wait([
        storage.saveVideoMatch('sp:1', 'vidA'),
        storage.saveVideoMatch('sp:2', 'vidB'),
      ]);
      await storage.saveVideoOverride('sp:3', 'vidC');
      expect(await LocalStorage().getVideoMatches(), {'sp:1': 'vidA', 'sp:2': 'vidB'});
      expect(await LocalStorage().getVideoOverrides(), {'sp:3': 'vidC'});
    });

    test('a match is searched once and reused after a restart', () async {
      final spotify = _CountingSpotify();
      final first = LibraryController(LocalStorage(), spotify, InnerTubeService());
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect((await first.withVideoId(_sp('sp:1'))).videoId, 'yt_sp:1');
      expect((await first.withVideoId(_sp('sp:1'))).videoId, 'yt_sp:1');
      expect(spotify.calls, 1);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final restartSpotify = _CountingSpotify();
      final second =
          LibraryController(LocalStorage(), restartSpotify, InnerTubeService());
      await _until(() => second.state.videoMatches.isNotEmpty);
      expect((await second.withVideoId(_sp('sp:1'))).videoId, 'yt_sp:1');
      expect(restartSpotify.calls, 0);
    });

    test('a manual override wins and is not stored as a match', () async {
      final spotify = _CountingSpotify();
      final lib = LibraryController(LocalStorage(), spotify, InnerTubeService());
      await lib.saveVideoMatch('sp:1', 'auto');
      await lib.saveVideoOverride('sp:1', 'manual');
      expect((await lib.withVideoId(_sp('sp:1'))).videoId, 'manual');
      expect(lib.state.videoMatches['sp:1'], 'auto');
      expect(spotify.calls, 0);
    });
  });

  group('DownloadState for Spotify tracks', () {
    test('isDownloaded / isDownloading use the known match or override', () {
      final track = _sp('spotify:track:1');
      const plain = DownloadState(downloadedKeys: {'vidA'}, downloadingKeys: {'vidB'});
      expect(plain.isDownloaded(track), isFalse);

      const matched = DownloadState(
        downloadedKeys: {'vidA'},
        videoMatches: {'spotify:track:1': 'vidA'},
      );
      expect(matched.isDownloaded(track), isTrue);

      const overridden = DownloadState(
        downloadedKeys: {'vidA'},
        downloadingKeys: {'vidB'},
        videoMatches: {'spotify:track:1': 'vidA'},
        videoOverrides: {'spotify:track:1': 'vidB'},
      );
      expect(overridden.isDownloaded(track), isFalse);
      expect(overridden.isDownloading(track), isTrue);
    });
  });
}
