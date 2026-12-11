import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/data/models/lyric_line.dart';
import 'package:senritsu/data/models/track.dart';
import 'package:senritsu/data/services/lyrics_service.dart';

enum _Net { ok, offline, notFound }

/// Dio whose requests never leave the process; [calls] counts requests.
class _FakeNet {
  _Net mode = _Net.ok;
  int calls = 0;
  late final Dio dio = Dio()
    ..interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
      calls++;
      switch (mode) {
        case _Net.offline:
          h.reject(DioException.connectionError(requestOptions: o, reason: 'offline'));
        case _Net.notFound:
          h.reject(DioException.badResponse(
            statusCode: 404,
            requestOptions: o,
            response: Response(requestOptions: o, statusCode: 404),
          ));
        case _Net.ok:
          h.resolve(Response(requestOptions: o, statusCode: 200, data: <String, dynamic>{
            'trackName': 'Song',
            'artistName': 'Artist',
            'duration': 180.0,
            'instrumental': false,
            'syncedLyrics': '[00:01.50] hello\n[01:02.03] world',
            'plainLyrics': 'hello\nworld',
          }));
      }
    }));
}

const _track = Track(
  id: 'yt:abc/def?x=1',
  title: 'Song (Official Audio)',
  artist: 'Artist',
  duration: Duration(minutes: 3),
  source: TrackSource.youtubeMusic,
);

void main() {
  late Directory tmp;
  late Future<Directory> Function() dirFn;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('lyrics_cache_test');
    dirFn = () async => Directory('${tmp.path}${Platform.pathSeparator}lyrics_cache');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  File cacheFile() => File(
      '${tmp.path}${Platform.pathSeparator}lyrics_cache${Platform.pathSeparator}yt_abc_def_x_1.json');

  test('fetched result is written and served from disk while offline', () async {
    final net = _FakeNet();
    final first = await LyricsService(dio: net.dio, cacheDir: dirFn).fetchLyrics(_track);
    expect(first.synced, hasLength(2));
    expect(cacheFile().existsSync(), isTrue);

    final offline = _FakeNet()..mode = _Net.offline;
    final fresh = LyricsService(dio: offline.dio, cacheDir: dirFn);
    final r = await fresh.fetchLyrics(_track);
    expect(offline.calls, 0);
    expect(r.provider, 'LRCLIB');
    expect(r.plain, 'hello\nworld');
    expect(r.synced.map((l) => l.timestamp.inMilliseconds), [1500, 62030]);
  });

  test('JSON round-trip keeps timestamps and text, drops romanized', () {
    const src = LyricsResult(
      synced: [
        LyricLine(timestamp: Duration(milliseconds: 1234), text: 'a', romanized: 'ra'),
        LyricLine(timestamp: Duration(minutes: 2, milliseconds: 7), text: 'b'),
      ],
      plain: 'a\nb',
      romanizedPlain: 'ra',
      provider: 'LRCLIB',
    );
    final back = LyricsResult.fromJson(src.toJson());
    expect(back.synced.map((l) => l.timestamp), src.synced.map((l) => l.timestamp));
    expect(back.synced.map((l) => l.text), ['a', 'b']);
    expect(back.synced.every((l) => l.romanized == null), isTrue);
    expect(back.plain, 'a\nb');
    expect(back.romanizedPlain, isNull);
    expect(back.provider, 'LRCLIB');
  });

  test('definitive miss: cached in memory, never written to disk', () async {
    final net = _FakeNet()..mode = _Net.notFound;
    final svc = LyricsService(dio: net.dio, cacheDir: dirFn);
    expect((await svc.fetchLyrics(_track)).isEmpty, isTrue);
    expect(net.calls, 4); // LRCLIB /get, /search structured, /search?q=, Netease
    expect(cacheFile().existsSync(), isFalse);

    await svc.fetchLyrics(_track);
    expect(net.calls, 4); // served from memory
  });

  test('connection failure is not cached; next call hits the network', () async {
    final net = _FakeNet()..mode = _Net.offline;
    final svc = LyricsService(dio: net.dio, cacheDir: dirFn);
    expect((await svc.fetchLyrics(_track)).isEmpty, isTrue);
    expect(net.calls, 4);
    expect(cacheFile().existsSync(), isFalse);

    net.mode = _Net.ok;
    final r = await svc.fetchLyrics(_track);
    expect(net.calls, 5);
    expect(r.hasSynced, isTrue);
  });

  test('legacy unversioned cache file is treated as a miss and rewritten', () async {
    const stale = LyricsResult(
      synced: [LyricLine(timestamp: Duration(seconds: 1), text: 'wrong song')],
      provider: 'LRCLIB',
    );
    cacheFile()
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(jsonEncode(stale.toJson()));

    final net = _FakeNet();
    final r = await LyricsService(dio: net.dio, cacheDir: dirFn).fetchLyrics(_track);
    expect(net.calls, 1);
    expect(r.synced.first.text, 'hello');
    final rewritten = jsonDecode(cacheFile().readAsStringSync()) as Map<String, dynamic>;
    expect(rewritten['v'], LyricsService.cacheVersion);
  });

  test('corrupt cache file is a miss, not an exception', () async {
    cacheFile()
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('{not json');
    final net = _FakeNet();
    final r = await LyricsService(dio: net.dio, cacheDir: dirFn).fetchLyrics(_track);
    expect(net.calls, 1);
    expect(r.hasSynced, isTrue);
  });
}
