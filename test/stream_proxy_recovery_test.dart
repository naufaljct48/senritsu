import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/data/services/stream_selection.dart';
import 'package:senritsu/data/services/local_stream_proxy.dart';
import 'package:senritsu/state/player_controller.dart';

void main() {
  group('LocalStreamProxy against a fake upstream', () {
    late Directory cache;
    late Directory downloads;
    late HttpServer upstream;
    late LocalStreamProxy proxy;
    late FutureOr<void> Function(HttpRequest) upstreamHandler;
    final client = HttpClient();
    final audio = List<int>.generate(200 * 1024, (i) => i % 251);
    final upstreamRanges = <String?>[];
    final upstreamAgents = <String?>[];
    final failed = <String>[];

    setUp(() async {
      cache = await Directory.systemTemp.createTemp('senritsu_cache');
      downloads = await Directory.systemTemp.createTemp('senritsu_dl');
      upstreamRanges.clear();
      upstreamAgents.clear();
      failed.clear();
      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((r) {
        upstreamRanges.add(r.headers.value(HttpHeaders.rangeHeader));
        upstreamAgents.add(r.headers.value(HttpHeaders.userAgentHeader));
        upstreamHandler(r);
      });
      proxy = LocalStreamProxy(
        cacheDir: cache,
        downloadsDir: downloads,
        idleTimeout: const Duration(milliseconds: 300),
      )..onRequestFailed = failed.add;
    });

    tearDown(() async {
      await proxy.close();
      await upstream.close(force: true);
      await cache.delete(recursive: true);
      await downloads.delete(recursive: true);
    });

    String upstreamUrl({int? expire}) =>
        'http://127.0.0.1:${upstream.port}/videoplayback'
        '?mime=audio%2Fmp4&clen=${audio.length}'
        '${expire == null ? '' : '&expire=$expire'}';

    int nowSec() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

    Future<(int, List<int>)> get(String url) async {
      final res = await (await client.getUrl(Uri.parse(url))).close();
      final body = await res.fold<List<int>>([], (a, b) => a..addAll(b));
      return (res.statusCode, body);
    }

    Future<void> serveRanged(HttpRequest r, {bool slow = false}) async {
      final range = r.headers.value(HttpHeaders.rangeHeader);
      var start = 0;
      var end = audio.length - 1;
      if (range != null) {
        final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range)!;
        start = int.parse(m[1]!);
        if (m[2]!.isNotEmpty) end = int.parse(m[2]!);
        r.response.statusCode = HttpStatus.partialContent;
        r.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${audio.length}',
        );
      }
      r.response.contentLength = end - start + 1;
      final mid = slow ? start + (end - start) ~/ 2 : end + 1;
      r.response.add(audio.sublist(start, mid));
      if (slow) {
        await r.response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        r.response.add(audio.sublist(mid, end + 1));
      }
      await r.response.close();
    }

    test('ranged download with the minted User-Agent is cached and served '
        'in full', () async {
      upstreamHandler = serveRanged;
      final url = await proxy.registerTrack(
        videoId: 'vid1',
        upstreamUrl: upstreamUrl(),
        headers: const {'User-Agent': 'minted-ua/1.0'},
      );
      for (var i = 0; i < 40 && !await proxy.isCached('vid1'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(await proxy.isCached('vid1'), isTrue);
      expect(upstreamRanges, ['bytes=0-']);
      expect(upstreamAgents, ['minted-ua/1.0']);

      final (status, body) = await get(url);
      expect(status, HttpStatus.ok);
      expect(body, audio);
      expect(proxy.failureFor('vid1'), isNull);
      expect(failed, isEmpty);
    });

    test('short audio needs an exact known size before it can enter the cache', () {
      bool complete(int bytes, int? total) => LocalStreamProxy.isDownloadComplete(
        bytesWritten: bytes,
        expectedLength: total,
        hadError: false,
      );
      expect(complete(32111, 32111), isTrue);
      expect(complete(32110, 32111), isFalse);
      expect(complete(32111, null), isFalse);
      expect(complete(4096, 4096), isFalse);
    });

    test('a short 206 is followed from the exact next byte before caching', () async {
      upstreamHandler = (r) async {
        if (upstreamRanges.length > 1) {
          await serveRanged(r);
          return;
        }
        r.response.statusCode = HttpStatus.partialContent;
        r.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes 0-65535/${audio.length}',
        );
        r.response.contentLength = 65536;
        r.response.add(audio.sublist(0, 65536));
        await r.response.close();
      };
      final url = await proxy.registerTrack(
        videoId: 'short',
        upstreamUrl: upstreamUrl(),
      );
      expect((await get(url)).$2, audio);
      expect(upstreamRanges, ['bytes=0-', 'bytes=65536-${audio.length - 1}']);
      expect((await get(url)).$2, audio);
    });

    test('repeated first segment cannot corrupt an offline download', () async {
      upstreamHandler = (r) async {
        r.response.statusCode = HttpStatus.partialContent;
        r.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes 0-65535/${audio.length}',
        );
        r.response.contentLength = 65536;
        r.response.add(audio.sublist(0, 65536));
        await r.response.close();
      };
      final saved = await proxy.downloadOffline(
        videoId: 'repeated',
        upstreamUrl: upstreamUrl(),
      );
      expect(saved, isFalse);
      expect(upstreamRanges, hasLength(2));
      expect(await proxy.isCached('repeated'), isFalse);
    });

    test('probe learns short track length from Content-Range without clen', () async {
      upstreamHandler = serveRanged;
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final result = await probeStreamFullness(
        dio,
        upstreamUrl().split('?').first,
        const {},
      );
      expect(result, 2);
      expect(upstreamRanges, ['bytes=0-1023', 'bytes=202752-203775']);
    });

    test('an HTML error page with HTTP 200 cannot pass as audio', () async {
      upstreamHandler = (r) {
        r.response.headers.contentType = ContentType.html;
        r.response.write('<html>Unavailable</html>');
        return r.response.close();
      };
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      expect(await probeStreamFullness(dio, upstreamUrl(), const {}), 0);
    });

    test('a download still in progress is served in full', () async {
      upstreamHandler = (r) => serveRanged(r, slow: true);
      final url = await proxy.registerTrack(
        videoId: 'vid1b',
        upstreamUrl: upstreamUrl(),
      );
      final (status, body) = await get(url);
      expect(status, HttpStatus.ok);
      expect(body, audio);
      expect(failed, isEmpty);
    });

    test('upstream 403: 502 to the player, reason recorded, listener told',
        () async {
      upstreamHandler = (r) {
        r.response.statusCode = HttpStatus.forbidden;
        return r.response.close();
      };

      final live = await proxy.registerTrack(
        videoId: 'vid2',
        upstreamUrl: upstreamUrl(expire: nowSec() + 3600),
      );
      expect((await get(live)).$1, HttpStatus.badGateway);
      expect(proxy.failureFor('vid2'), StreamFailure.refused);

      final stale = await proxy.registerTrack(
        videoId: 'vid3',
        upstreamUrl: upstreamUrl(expire: nowSec() - 60),
      );
      expect((await get(stale)).$1, HttpStatus.badGateway);
      expect(proxy.failureFor('vid3'), StreamFailure.expired);

      expect(failed, ['vid2', 'vid3']);
      // The failed jobs drop their partial files; nothing reaches the cache.
      for (var i = 0; i < 40 && cache.listSync().isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(cache.listSync(), isEmpty);
    });

    test('stalled upstream fails through the idle timeout', () async {
      final held = <HttpRequest>[];
      upstreamHandler = held.add;

      final url = await proxy.registerTrack(
        videoId: 'vid4',
        upstreamUrl: upstreamUrl(),
      );
      final watch = Stopwatch()..start();
      expect((await get(url)).$1, HttpStatus.badGateway);
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      expect(proxy.failureFor('vid4'), StreamFailure.timedOut);
      expect(failed, ['vid4']);
      expect(held, hasLength(1), reason: 'a stall skips the Range fallbacks');
    });

    test('cached-only target whose file is gone answers 404, never downloads',
        () async {
      upstreamHandler = serveRanged;
      final file = File('${cache.path}/vid5.audio');
      await file.writeAsBytes(audio);
      final url = await proxy.registerCachedOnly('vid5');
      expect(url, isNotNull);
      expect((await get(url!)).$2, audio);

      await file.delete();
      expect((await get(url)).$1, HttpStatus.notFound);
      expect(proxy.failureFor('vid5'), StreamFailure.fileMissing);
      expect(failed, ['vid5']);
      expect(upstreamRanges, isEmpty);
      expect(cache.listSync().whereType<File>(), isEmpty);
    });

    test('server socket closed underneath: the next registration rebinds the '
        'same port, so the old URL works again too', () async {
      await File('${cache.path}/vid6.audio').writeAsBytes(audio);
      final before = (await proxy.registerCachedOnly('vid6'))!;
      expect((await get(before)).$2, audio);

      await proxy.debugCloseServerSocket();
      await expectLater(get(before), throwsA(isA<IOException>()));

      final after = (await proxy.registerCachedOnly('vid6'))!;
      expect((await get(after)).$2, audio);
      expect(Uri.parse(after).port, Uri.parse(before).port);
      expect((await get(before)).$2, audio);
    });

    test('liveness check on a healthy server adds no noticeable delay',
        () async {
      await File('${cache.path}/vid7.audio').writeAsBytes(audio);
      await proxy.registerCachedOnly('vid7');
      final watch = Stopwatch()..start();
      for (var i = 0; i < 10; i++) {
        await proxy.registerCachedOnly('vid7');
      }
      expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    });
  });

  group('PlaybackRetryGate', () {
    test('one retry per load, reset by the next load', () {
      final gate = PlaybackRetryGate()..beginLoad();
      final first = gate.load;
      expect(gate.tryClaim(), isTrue);
      expect(gate.retrying, isTrue);
      expect(gate.tryClaim(), isFalse);
      gate.finish(first);
      expect(gate.retrying, isFalse);
      expect(gate.tryClaim(), isFalse, reason: 'never a second retry');

      gate.beginLoad();
      expect(gate.isCurrent(first), isFalse);
      expect(gate.tryClaim(), isTrue);
    });

    test('a retry left over from an older load cannot end the new one', () {
      final gate = PlaybackRetryGate()..beginLoad();
      final old = gate.load;
      gate.tryClaim();
      gate.beginLoad();
      expect(gate.retrying, isFalse, reason: 'moving on drops the old retry');
      gate.tryClaim();
      gate.finish(old);
      expect(gate.retrying, isTrue);
    });
  });

  test('failure message carries the reason and never a URL', () {
    expect(PlayerController.playbackFailureMessage(null),
        "Couldn't play this track.");
    expect(PlayerController.playbackFailureMessage(StreamFailure.expired),
        "Couldn't play this track (stream expired).");
    for (final reason in [null, ...StreamFailure.values]) {
      final text = PlayerController.playbackFailureMessage(reason);
      expect(text, isNot(contains('127.0.0.1')));
      expect(text, isNot(contains('http')));
    }
  });
}
