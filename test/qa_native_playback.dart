// Run from the repo root with FFmpeg on PATH and an audio-capable libmpv:
// flutter test test/qa_native_playback.dart --dart-define=qa_libmpv=<absolute library path>
// Optionally set --dart-define=qa_ffmpeg=<absolute executable path>.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show Endian;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:senritsu/data/models/lyric_line.dart';
import 'package:senritsu/data/models/track.dart';
import 'package:senritsu/data/services/audio_handler.dart';
import 'package:senritsu/data/services/innertube_service.dart';
import 'package:senritsu/data/services/lyrics_service.dart';
import 'package:senritsu/state/player_controller.dart';
import 'package:senritsu/state/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LocalHttp extends HttpOverrides {}

class _LocalMusic extends InnerTubeService {
  final HttpServer server;
  final Map<String, List<int>> data;
  final NativePlayer native;
  final Directory dir;
  final resolutions = <String>[];
  _LocalMusic(this.server, this.data, this.native, this.dir);

  @override
  Future<({List<Track> tracks, String? playlistId, String? continuation})>
  fetchRadioPage({
    required String videoId,
    String? playlistId,
    String? continuation,
    int limit = 40,
  }) async => (tracks: const <Track>[], playlistId: null, continuation: null);

  @override
  Future<ResolvedAudioStream?> resolveAudioStream(
    String videoId, {
    List<String> pipedInstances = const [],
    bool forceRefresh = false,
    bool lowQuality = false,
  }) async {
    resolutions.add('$videoId:$forceRefresh');
    final uri = Uri.http('127.0.0.1:${server.port}', '/$videoId', {
      'clen': '${data[videoId]!.length}',
      'mime': videoId == 'a' ? 'audio/mp4' : 'audio/webm',
      'refresh': '$forceRefresh',
    });
    await native.setProperty('ao-pcm-file', '${dir.path}/$videoId.wav');
    return ResolvedAudioStream(url: uri.toString());
  }

  @override
  Future<void> preResolve(
    String videoId, {
    List<String> pipedInstances = const [],
    bool lowQuality = false,
  }) async {}
}

class _NoLyrics extends LyricsService {
  @override
  Future<LyricsResult> fetchLyrics(Track track) async =>
      const LyricsResult(synced: [], provider: 'none');
}

Future<List<int>> _tone(
  Directory tmp,
  int hz,
  String codec,
  String extension,
) async {
  final file = File('${tmp.path}/input.$extension');
  final result = await Process.run(
    const String.fromEnvironment('qa_ffmpeg', defaultValue: 'ffmpeg'),
    [
      '-hide_banner',
      '-loglevel',
      'error',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=$hz:duration=4:sample_rate=48000',
      '-c:a',
      codec,
      '-b:a',
      '128k',
      file.path,
    ],
  );
  expect(result.exitCode, 0, reason: result.stderr.toString());
  return file.readAsBytes();
}

// Count crossings over the central three seconds of the mono s16 output.
// Check level and duration as well: end-of-file alone can also mean failure.
Future<void> _checkTone(File file, int expectedHz) async {
  final bytes = await file.readAsBytes();
  final pcm = ByteData.sublistView(bytes);
  expect(pcm.getUint16(22, Endian.little), 1);
  expect(pcm.getUint32(24, Endian.little), 48000);
  expect(pcm.getUint16(34, Endian.little), 16);
  var start = 12;
  while (pcm.getUint32(start) != 0x64617461) {
    final size = pcm.getUint32(start + 4, Endian.little);
    start += 8 + size + size % 2;
  }
  start += 8;
  expect((bytes.length - start) / 96000, closeTo(4, 0.05));
  var sum = 0.0;
  var crossings = 0;
  var previous = 0;
  for (var i = 24000; i < 168000; i++) {
    final sample = pcm.getInt16(start + 2 * i, Endian.little);
    if (previous <= 0 && sample > 0) crossings++;
    previous = sample;
    sum += sample * sample;
  }
  final rms = math.sqrt(sum / 144000) / 32768;
  expect(rms, greaterThan(0.03));
  expect(crossings / 3, closeTo(expectedHz, 3));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'libmpv decodes retry, auto-next, offline replay and repeated manual skips',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final tmp = await Directory.systemTemp.createTemp('qa_audio_');
        addTearDown(() => tmp.delete(recursive: true));
        final data = {
          'a': await _tone(tmp, 440, 'aac', 'm4a'),
          'b': await _tone(tmp, 880, 'libopus', 'webm'),
        };
        const paths = MethodChannel('plugins.flutter.io/path_provider');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(paths, (call) async => tmp.path);
        addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
        SharedPreferences.setMockInitialValues({
          'theme_settings': '{"autoQueueEnabled":false}',
        });
        MediaKit.ensureInitialized(
          libmpv: const String.fromEnvironment('qa_libmpv'),
        );
        final h = SenritsuAudioHandler();
        addTearDown(h.dispose);
        final native = h.player.platform as NativePlayer;
        await native.setProperty('ao', 'pcm');
        expect(await native.getProperty('ao'), 'pcm');
        await native.setProperty('audio-format', 's16');
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          final id = req.uri.pathSegments.first;
          if (id == 'a' && req.uri.queryParameters['refresh'] == 'false') {
            req.response.statusCode = 403;
            await req.response.close();
            return;
          }
          final b = data[id]!;
          req.response.statusCode = 206;
          req.response.headers.set(
            'Content-Range',
            'bytes 0-${b.length - 1}/${b.length}',
          );
          req.response.headers.set(
            'Content-Type',
            id == 'a' ? 'audio/mp4' : 'audio/webm',
          );
          req.response.contentLength = b.length;
          req.response.add(b);
          await req.response.close();
        });
        final music = _LocalMusic(server, data, native, tmp);
        addTearDown(music.dispose);
        final c = ProviderContainer(
          overrides: [
            audioHandlerProvider.overrideWithValue(h),
            innerTubeServiceProvider.overrideWithValue(music),
            lyricsServiceProvider.overrideWithValue(_NoLyrics()),
          ],
        );
        addTearDown(c.dispose);
        final p = c.read(playerControllerProvider.notifier);
        final queue = [
          for (final id in ['a', 'b'])
            Track(
              id: id,
              videoId: id,
              title: id,
              artist: 'qa',
              duration: const Duration(seconds: 4),
              source: id == 'a'
                  ? TrackSource.spotify
                  : TrackSource.youtubeMusic,
            ),
        ];
        final completed = h.player.stream.completed
            .where((v) => v)
            .map((_) => h.mediaItem.value?.id);
        final played = completed
            .take(2)
            .toList()
            .timeout(const Duration(seconds: 15));
        await p.playTrack(queue.first, contextQueue: queue);
        expect(await played, ['a', 'b']);
        await h.player.stop();
        expect(c.read(playerControllerProvider).errorMessage, isNull);
        expect(music.resolutions, ['a:false', 'a:true', 'b:false']);
        await server.close(force: true);
        for (final song in queue) {
          expect(await h.isTrackCached(song.id), isTrue);
          final hz = song.id == 'a' ? 440 : 880;
          await _checkTone(File('${tmp.path}/${song.id}.wav'), hz);
          final replay = File('${tmp.path}/replay-${song.id}.wav');
          await native.setProperty('ao-pcm-file', replay.path);
          final done = completed.first.timeout(const Duration(seconds: 8));
          await p.playTrack(song, contextQueue: [song]);
          expect(await done, song.id);
          await h.player.stop();
          await _checkTone(replay, hz);
        }
        // Capture each manual selection without letting EOF advance for us.
        final sequence = [...queue, ...queue, ...queue];
        for (var i = 0; i < sequence.length; i++) {
          final file = File('${tmp.path}/skip-$i.wav');
          await native.setProperty('ao-pcm-file', file.path);
          p.setSleepTimer(null, endOfTrack: true);
          final ended = completed.first.timeout(const Duration(seconds: 8));
          if (i == 0) {
            await p.playTrack(sequence.first, contextQueue: sequence);
          } else {
            await h.skipToNext();
          }
          expect(await ended, sequence[i].id);
          expect(c.read(playerControllerProvider).currentIndex, i);
          expect(h.mediaItem.value?.id, sequence[i].id);
          await h.player.stop();
          await _checkTone(file, i.isEven ? 440 : 880);
        }
        // Use the timing of a real audio device and interrupt active decoders.
        await native.setProperty('ao', 'null');
        await native.setProperty('ao-null-untimed', 'no');
        Future<void> checkActive(int i) async {
          final codec = i.isEven ? 'aac' : 'opus';
          for (var tick = 0; tick < 50; tick++) {
            if (await native.getProperty('audio-codec-name') == codec &&
                h.player.state.position.inMilliseconds >= 250) {
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
          expect(c.read(playerControllerProvider).currentIndex, i);
          expect(h.mediaItem.value?.id, sequence[i].id);
          expect(h.player.state.playing, isTrue);
          expect(await native.getProperty('audio-codec-name'), codec);
          expect(
            h.player.state.position.inMilliseconds,
            inExclusiveRange(200, 3000),
          );
        }

        await p.playTrack(sequence.first, contextQueue: sequence);
        await checkActive(0);
        for (var i = 1; i < sequence.length; i++) {
          await p.skipToNext();
          await checkActive(i);
        }

        // Five taps without waiting for a previous load to finish.
        await p.playTrack(sequence.first, contextQueue: sequence);
        await checkActive(0);
        await Future.wait([
          for (var i = 1; i < sequence.length; i++) h.skipToNext(),
        ]);
        await checkActive(sequence.length - 1);
        await h.player.stop();
        expect(music.resolutions, hasLength(3));
      }, _LocalHttp());
    },
  );
}
