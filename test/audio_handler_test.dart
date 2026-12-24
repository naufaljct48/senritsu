import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:senritsu/data/models/track.dart';
import 'package:senritsu/data/services/audio_handler.dart';

class _FakePlayerState implements PlayerState {
  @override
  bool playing = false;
  @override
  Duration position = Duration.zero;
  @override
  Duration duration = Duration.zero;
  @override
  bool buffering = false;
  @override
  bool completed = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayerStream implements PlayerStream {
  final playingCtrl = StreamController<bool>.broadcast();
  final bufferingCtrl = StreamController<bool>.broadcast();
  final durationCtrl = StreamController<Duration>.broadcast();
  final positionCtrl = StreamController<Duration>.broadcast();
  final completedCtrl = StreamController<bool>.broadcast();
  final errorCtrl = StreamController<String>.broadcast();

  @override
  Stream<bool> get playing => playingCtrl.stream;
  @override
  Stream<bool> get buffering => bufferingCtrl.stream;
  @override
  Stream<Duration> get duration => durationCtrl.stream;
  @override
  Stream<Duration> get position => positionCtrl.stream;
  @override
  Stream<bool> get completed => completedCtrl.stream;
  @override
  Stream<String> get error => errorCtrl.stream;

  Future<void> close() async {
    await playingCtrl.close();
    await bufferingCtrl.close();
    await durationCtrl.close();
    await positionCtrl.close();
    await completedCtrl.close();
    await errorCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OpenRecord {
  final String uri;
  final bool play;
  const _OpenRecord(this.uri, this.play);
}

class _FakePlayer implements Player {
  @override
  final _FakePlayerState state = _FakePlayerState();

  @override
  final _FakePlayerStream stream = _FakePlayerStream();

  @override
  PlatformPlayer? get platform => null;

  final List<_OpenRecord> opens = [];
  int playCalls = 0;
  int pauseCalls = 0;
  Completer<void>? openGate;
  void Function()? onOpenEntered;
  Future<void> Function()? onPause;

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    final uri = playable is Media ? playable.uri : playable.toString();
    opens.add(_OpenRecord(uri, play));
    onOpenEntered?.call();
    if (openGate != null) {
      await openGate!.future;
    }
    state.playing = play;
    stream.playingCtrl.add(play);
  }

  @override
  Future<void> play() async {
    playCalls++;
    state.playing = true;
    stream.playingCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    if (onPause != null) await onPause!();
    state.playing = false;
    stream.playingCtrl.add(false);
  }

  @override
  Future<void> stop() async {
    state.playing = false;
    stream.playingCtrl.add(false);
  }

  @override
  Future<void> dispose() => stream.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Track _track(String id) => Track(
      id: id,
      title: 'Track $id',
      artist: 'Artist',
      duration: const Duration(minutes: 3),
      source: TrackSource.youtubeMusic,
      videoId: id,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SenritsuAudioHandler with injected fake Player', () {
    late _FakePlayer player;
    late SenritsuAudioHandler handler;

    setUp(() {
      player = _FakePlayer();
      handler = SenritsuAudioHandler(player: player);
    });

    tearDown(() async {
      await handler.dispose();
    });

    test('pause during lookup opens paused', () async {
      handler.playRequested = true;
      await handler.pause();
      expect(handler.playRequested, isFalse);

      await handler.playResolvedTrack(_track('t1'), 'file:///t1.mp3');
      expect(player.opens, hasLength(1));
      expect(player.opens.single.play, isFalse);
      expect(player.state.playing, isFalse);
    });

    test('pause then play during lookup opens playing', () async {
      handler.playRequested = true;
      handler.onPlayIdle = () async {
        handler.playRequested = true;
      };
      await handler.pause();
      expect(handler.playRequested, isFalse);

      await handler.play();
      expect(handler.playRequested, isTrue);

      await handler.playResolvedTrack(_track('t2'), 'file:///t2.mp3');
      expect(player.opens, hasLength(1));
      expect(player.opens.single.play, isTrue);
      expect(player.state.playing, isTrue);
    });

    test('play while file is being opened starts the player after open',
        () async {
      handler.playRequested = false;
      final entered = Completer<void>();
      final gate = Completer<void>();
      player
        ..openGate = gate
        ..onOpenEntered = () {
          if (!entered.isCompleted) entered.complete();
        };

      final opening = handler.playResolvedTrack(_track('t3'), 'file:///t3.mp3');
      await entered.future;
      expect(player.opens.single.play, isFalse);

      await handler.play();
      expect(handler.playRequested, isTrue);
      // Must wait for open to finish before calling player.play().
      expect(player.playCalls, 0);

      gate.complete();
      await opening;
      expect(player.playCalls, 1);
      expect(player.state.playing, isTrue);
    });

    test('pause while file is being opened stops the player after open',
        () async {
      handler.playRequested = true;
      final entered = Completer<void>();
      final gate = Completer<void>();
      player
        ..openGate = gate
        ..onOpenEntered = () {
          if (!entered.isCompleted) entered.complete();
        };

      final opening = handler.playResolvedTrack(_track('t4'), 'file:///t4.mp3');
      await entered.future;
      expect(player.opens.single.play, isTrue);

      await handler.pause();
      expect(handler.playRequested, isFalse);

      gate.complete();
      await opening;
      expect(player.pauseCalls, greaterThanOrEqualTo(1));
      expect(player.state.playing, isFalse);
    });

    test('pauseForLoad stops the old song without clearing playRequested',
        () async {
      handler.playRequested = true;
      player.state.playing = true;

      await handler.pauseForLoad();
      expect(player.pauseCalls, 1);
      expect(player.state.playing, isFalse);
      expect(handler.playRequested, isTrue);
    });

    test('shouldResumeAfterInterruption requires playRequested and (playing or loading)',
        () {
      expect(
        SenritsuAudioHandler.shouldResumeAfterInterruption(
          playing: true,
          loading: false,
          playRequested: true,
        ),
        isTrue,
      );
      expect(
        SenritsuAudioHandler.shouldResumeAfterInterruption(
          playing: false,
          loading: true,
          playRequested: true,
        ),
        isTrue,
      );
      // Engine still reports playing after a failed open -> must NOT resume.
      expect(
        SenritsuAudioHandler.shouldResumeAfterInterruption(
          playing: true,
          loading: false,
          playRequested: false,
        ),
        isFalse,
      );
      expect(
        SenritsuAudioHandler.shouldResumeAfterInterruption(
          playing: false,
          loading: true,
          playRequested: false,
        ),
        isFalse,
      );
      expect(
        SenritsuAudioHandler.shouldResumeAfterInterruption(
          playing: false,
          loading: false,
          playRequested: false,
        ),
        isFalse,
      );
      expect(
        SenritsuAudioHandler.shouldResumeAfterInterruption(
          playing: false,
          loading: false,
          playRequested: true,
        ),
        isFalse,
      );
    });

    test('H7: play arriving during reconcile pause repeats until player matches intent',
        () async {
      handler.playRequested = true;
      final entered = Completer<void>();
      final gate = Completer<void>();
      var sentPlayDuringReconcile = false;
      player
        ..openGate = gate
        ..onOpenEntered = () {
          if (!entered.isCompleted) entered.complete();
        }
        ..onPause = () async {
          // On the handler's reconcile pause (2nd pause), simulate user tapping Play.
          if (player.pauseCalls == 2 && !sentPlayDuringReconcile) {
            sentPlayDuringReconcile = true;
            await Future<void>.delayed(const Duration(milliseconds: 5));
            handler.playRequested = true;
          }
        };

      final opening = handler.playResolvedTrack(_track('c1'), 'file:///c1.mp3');
      await entered.future;
      await handler.pause(); // 1st pause during open
      gate.complete();
      await opening;

      expect(sentPlayDuringReconcile, isTrue);
      expect(player.state.playing, isTrue);
      expect(handler.playbackState.value.playing, isTrue);
    });

    test('H7: syncPlaybackToIntent starts player when intent flipped during seek',
        () async {
      handler.playRequested = false;
      await handler.playResolvedTrack(_track('c2'), 'file:///c2.mp3');
      expect(player.state.playing, isFalse);

      handler.playRequested = true;
      await handler.syncPlaybackToIntent();
      expect(player.state.playing, isTrue);
      expect(handler.playbackState.value.playing, isTrue);
    });
  });
}
