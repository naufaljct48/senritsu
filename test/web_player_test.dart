import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/core/app_log.dart';
import 'package:senritsu/data/services/player_script.dart';
import 'package:senritsu/data/services/web_player.dart';

class _CapturedReq {
  final RequestOptions options;
  final Map<String, dynamic>? body;

  _CapturedReq(this.options, this.body);

  Uri get uri => options.uri;
  String? get rangeHeader => options.headers['Range']?.toString();
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this._handler);

  final Future<ResponseBody> Function(_CapturedReq req) _handler;
  final List<_CapturedReq> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    final body = options.data is Map<String, dynamic>
        ? options.data as Map<String, dynamic>
        : null;
    final req = _CapturedReq(options, body);
    requests.add(req);
    return _handler(req);
  }

  @override
  void close({bool force = false}) {}
}

class _FakeSolver implements PlayerScriptSolver {
  _FakeSolver({
    this.version = 'fake-1',
    this.badIds = const {},
  });

  @override
  final String version;
  final Set<String> badIds;

  int prepareCalls = 0;
  int solveCalls = 0;

  @override
  Future<int> prepare({required File player, required File prepared}) async {
    prepareCalls++;
    final text = await player.readAsString();
    final idMatch = RegExp(r'id=([0-9a-f]{8})').firstMatch(text);
    if (idMatch != null && badIds.contains(idMatch.group(1))) {
      throw PlayerScriptNotUnderstood('not understood');
    }
    await prepared.parent.create(recursive: true);
    await prepared.writeAsString('prepared:$text');
    final m = RegExp(r'sts=(\d+)').firstMatch(text);
    return int.parse(m?.group(1) ?? '20500');
  }

  @override
  Future<({String? n, String? signature})> solve(
    File prepared, {
    String? n,
    String? signature,
  }) async {
    solveCalls++;
    if (!await prepared.exists()) {
      throw PathNotFoundException(prepared.path, const OSError());
    }
    return (
      n: n == null ? null : 'SOLVED_$n',
      signature: signature == null ? null : 'SIG_$signature',
    );
  }
}

ResponseBody _json(Map<String, dynamic> data, {int statusCode = 200}) =>
    ResponseBody.fromString(
      jsonEncode(data),
      statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );

ResponseBody _plain(String body, {int statusCode = 200}) =>
    ResponseBody.fromString(
      body,
      statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/javascript; charset=utf-8'],
      },
    );

ResponseBody _range(_CapturedReq req, {int total = 2000000, bool allowTail = true}) {
  final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(req.rangeHeader ?? '');
  final start = m == null ? 0 : int.parse(m.group(1)!);
  final end = m == null ? 1023 : int.parse(m.group(2)!);
  if (start >= total) {
    return ResponseBody.fromBytes(const [], 416);
  }
  if (start > 0 && !allowTail) {
    return ResponseBody.fromString('Forbidden', 403);
  }
  return ResponseBody.fromBytes(
    Uint8List(end - start + 1),
    206,
    headers: {
      Headers.contentTypeHeader: ['video/mp4'],
      'content-range': ['bytes $start-$end/$total'],
    },
  );
}

Map<String, dynamic> _itag18CipherReply({
  required String url,
  required String sig,
  String sp = 'sig',
  int? bitrate = 160000,
  int? approxDurationMs = 100000,
}) =>
    {
      'playabilityStatus': {'status': 'OK'},
      'streamingData': {
        'formats': [
          {
            'itag': 18,
            'mimeType': 'video/mp4; codecs="avc1.42001E, mp4a.40.2"',
            'bitrate': ?bitrate,
            if (approxDurationMs != null) 'approxDurationMs': '$approxDurationMs',
            'signatureCipher':
                's=${Uri.encodeQueryComponent(sig)}&sp=$sp&url=${Uri.encodeQueryComponent(url)}',
          },
        ],
      },
    };

Map<String, dynamic> _itag18PlainReply(
  String url, {
  int? bitrate = 160000,
  int? approxDurationMs = 100000,
}) =>
    {
      'playabilityStatus': {'status': 'OK'},
      'streamingData': {
        'formats': [
          {
            'itag': 18,
            'mimeType': 'video/mp4; codecs="avc1.42001E, mp4a.40.2"',
            'bitrate': ?bitrate,
            if (approxDurationMs != null) 'approxDurationMs': '$approxDurationMs',
            'url': url,
          },
        ],
      },
    };

void main() {
  late Directory tempDir;

  setUp(() async {
    await appLog.clear();
    tempDir = await Directory.systemTemp.createTemp('senritsu_web_player_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Dio dioFor(_FakeAdapter adapter) => Dio()..httpClientAdapter = adapter;

  test('K1: resolve without a script answers noScript at once without downloading',
      () async {
    var networkCalls = 0;
    final adapter = _FakeAdapter((req) async {
      networkCalls++;
      return _plain('unexpected', statusCode: 500);
    });
    final player = WebPlayer(
      solver: _FakeSolver(),
      directory: () async => tempDir,
      dio: dioFor(adapter),
    );
    addTearDown(player.dispose);

    expect(player.isReady, isFalse);
    final res = await player.resolve('vidNoScript');
    expect(res.outcome, WebPlayerOutcome.noScript);
    expect(networkCalls, 0);
  });

  test('resolves signatureCipher + n in one estimated probe request, sends no secrets',
      () async {
    const secretN = 'SECRET_N_CHALLENGE_123';
    const secretSig = 'SECRET_SIG_CHALLENGE_456';
    var mediaRequests = 0;
    final adapter = _FakeAdapter((req) async {
      final path = req.uri.path;
      if (path == '/iframe_api') {
        return _plain(r'var u = "https:\/\/www.youtube.com\/s\/player\/1a2b3c4d\/base.js";');
      }
      if (path.contains('/s/player/1a2b3c4d/player_es6_tcl.vflset/')) {
        return _plain('not found', statusCode: 404);
      }
      if (path.contains('/s/player/1a2b3c4d/player_es6.vflset/')) {
        return _plain('/* id=1a2b3c4d */ var sts=20555;');
      }
      if (path == '/youtubei/v1/player') {
        expect(req.options.headers['X-Goog-Visitor-Id'], isNull);
        expect(req.options.headers['Cookie'], isNull);
        expect(req.options.headers['Authorization'], isNull);
        expect(req.options.headers['X-YouTube-Client-Name'], '67');
        expect(req.options.headers['X-YouTube-Client-Version'], '1.20260922.09.00');
        final client = (req.body!['context'] as Map)['client'] as Map;
        expect(client['clientName'], 'WEB_REMIX');
        expect(client.containsKey('visitorData'), isFalse);
        expect(req.body!['playbackContext']['contentPlaybackContext']['signatureTimestamp'], 20555);
        return _json(_itag18CipherReply(
          url: 'https://rr1.googlevideo.com/videoplayback?itag=18&keep=a%2Fb&n=$secretN',
          sig: secretSig,
          sp: 'sig',
        ));
      }
      if (req.uri.host == 'rr1.googlevideo.com') {
        mediaRequests++;
        expect(req.uri.queryParameters['n'], 'SOLVED_$secretN');
        expect(req.uri.queryParameters['sig'], 'SIG_$secretSig');
        expect(req.uri.toString(), contains('keep=a%2Fb'));
        return _range(req, total: 2000000);
      }
      return _plain('not found', statusCode: 404);
    });

    final solver = _FakeSolver();
    final player = WebPlayer(
      solver: solver,
      directory: () async => tempDir,
      dio: dioFor(adapter),
    );
    addTearDown(player.dispose);

    await player.warmUp();
    expect(player.isReady, isTrue);

    final res = await player.resolve('vid1');
    expect(res.outcome, WebPlayerOutcome.ok);
    expect(res.url, contains('n=SOLVED_$secretN'));
    expect(res.url, contains('sig=SIG_$secretSig'));
    expect(res.url, contains('keep=a%2Fb'));
    expect(res.headers['User-Agent'], WebPlayer.userAgent);
    expect(mediaRequests, 1, reason: 'K6 single estimated tail probe');
    expect(solver.prepareCalls, 1);
    expect(solver.solveCalls, 1);

    final allLogs = appLog.entries.map((e) => e.message).join('\n');
    expect(allLogs, contains('tier=webRemix vid=vid1 ok itag=18 size=2000000'));
    expect(allLogs, contains('script=1a2b3c4d'));
    expect(allLogs, isNot(contains('rr1.googlevideo.com')));
    expect(allLogs, isNot(contains(secretN)));
    expect(allLogs, isNot(contains(secretSig)));
    expect(allLogs, isNot(contains('SOLVED_')));
    expect(allLogs, isNot(contains('SIG_')));
  });

  test('K6: 416 or missing estimate falls back to probeStreamFullness and omits unknown size',
      () async {
    var mode = 'overshoot';
    final adapter = _FakeAdapter((req) async {
      if (req.uri.path == '/iframe_api') {
        return _plain('https://www.youtube.com/s/player/aabbccdd/base.js');
      }
      if (req.uri.path.contains('/base.js')) {
        return _plain('/* id=aabbccdd */ var sts=20600;');
      }
      if (req.uri.path == '/youtubei/v1/player') {
        if (mode == 'overshoot') {
          return _json(_itag18PlainReply(
            'https://rr2.googlevideo.com/videoplayback?itag=18',
            bitrate: 160000,
            approxDurationMs: 200000, // 4MB estimate -> 90% = 3.6MB -> 416 on 2MB file
          ));
        }
        return _json(_itag18PlainReply(
          'https://rr2.googlevideo.com/videoplayback?itag=18',
          bitrate: null,
          approxDurationMs: null,
        ));
      }
      return _range(req, total: 2000000);
    });

    final solver = _FakeSolver();
    final player = WebPlayer(
      solver: solver,
      directory: () async => tempDir,
      dio: dioFor(adapter),
    );
    addTearDown(player.dispose);

    await player.warmUp();
    expect((await player.resolve('vid416')).outcome, WebPlayerOutcome.ok);
    expect(solver.solveCalls, 0);

    await appLog.clear();
    mode = 'missing';
    expect((await player.resolve('vidNoEst')).outcome, WebPlayerOutcome.ok);
    final log = appLog.entries.map((e) => e.message).join('\n');
    expect(log, contains('tier=webRemix vid=vidNoEst ok itag=18 script=aabbccdd'));
    expect(log, isNot(contains('size=')));
  });

  test('kept script on disk is reused by a second WebPlayer instance without downloading',
      () async {
    var scriptDownloads = 0;
    final adapter = _FakeAdapter((req) async {
      if (req.uri.path == '/iframe_api') {
        scriptDownloads++;
        return _plain('https://www.youtube.com/s/player/deadbeef/base.js');
      }
      if (req.uri.path.contains('/base.js')) {
        scriptDownloads++;
        return _plain('/* id=deadbeef */ var sts=20700;');
      }
      if (req.uri.path == '/youtubei/v1/player') {
        return _json(_itag18PlainReply(
          'https://rr3.googlevideo.com/videoplayback?itag=18&n=abc',
        ));
      }
      return _range(req);
    });

    final first = WebPlayer(
      solver: _FakeSolver(),
      directory: () async => tempDir,
      dio: dioFor(adapter),
    );
    await first.warmUp();
    expect((await first.resolve('vid1')).outcome, WebPlayerOutcome.ok);
    expect(scriptDownloads, 2);
    first.dispose();

    final solver2 = _FakeSolver();
    final second = WebPlayer(
      solver: solver2,
      directory: () async => tempDir,
      dio: dioFor(adapter),
    );
    addTearDown(second.dispose);
    await second.warmUp();
    expect((await second.resolve('vid2')).outcome, WebPlayerOutcome.ok);
    expect(scriptDownloads, 2, reason: 'no iframe_api or base.js download');
    expect(solver2.prepareCalls, 0);
    expect(solver2.solveCalls, 1);
  });

  test('K2 & K5 & K7: refused file starts background renewal, answers outOfDate, keeps previous file only',
      () async {
    var now = DateTime(2026, 12, 24, 12, 0);
    var currentId = '11111111';
    final adapter = _FakeAdapter((req) async {
      if (req.uri.path == '/iframe_api') {
        return _plain('https://www.youtube.com/s/player/$currentId/base.js');
      }
      if (req.uri.path.contains('/11111111/')) {
        return _plain('/* id=11111111 */ var sts=20111;');
      }
      if (req.uri.path.contains('/22222222/')) {
        return _plain('/* id=22222222 */ var sts=20222;');
      }
      if (req.uri.path.contains('/33333333/')) {
        return _plain('/* id=33333333 */ var sts=20333;');
      }
      if (req.uri.path == '/youtubei/v1/player') {
        final sts = req.body!['playbackContext']['contentPlaybackContext']
            ['signatureTimestamp'] as int;
        return _json(_itag18PlainReply(
          'https://rr4.googlevideo.com/videoplayback?itag=18&sts=$sts&n=ch',
        ));
      }
      final allow = req.uri.queryParameters['sts'] ==
          (currentId == '22222222' ? '20222' : '20333');
      return _range(req, allowTail: allow);
    });

    final player = WebPlayer(
      solver: _FakeSolver(),
      directory: () async => tempDir,
      dio: dioFor(adapter),
      clock: () => now,
    );
    addTearDown(player.dispose);

    await player.warmUp();
    now = now.add(const Duration(hours: 1));
    currentId = '22222222';

    final first = await player.resolve('vidRenew');
    expect(first.outcome, WebPlayerOutcome.outOfDate);
    expect(await player.whenReady(), isTrue);
    expect((await player.resolve('vidRenew')).outcome, WebPlayerOutcome.ok);
    expect(
      appLog.entries.any((e) =>
          e.tag == 'script' &&
          e.message == 'renew id=11111111 reason=refused'),
      isTrue,
    );

    // Renew once more to 33333333: 33333333 and 22222222 stay, 11111111 is deleted (K5).
    now = now.add(const Duration(hours: 1));
    currentId = '33333333';
    expect((await player.resolve('vidRenew2')).outcome, WebPlayerOutcome.outOfDate);
    expect(await player.whenReady(), isTrue);
    final playerFiles = tempDir
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .where((n) => n.startsWith('player_'))
        .toSet();
    expect(playerFiles, {'player_22222222.js', 'player_33333333.js'});
  });

  test('K3 & K7: one failed song with same script does not rest; two different songs in a row rest',
      () async {
    var now = DateTime(2026, 12, 24, 12, 0);
    var playerPosts = 0;
    final adapter = _FakeAdapter((req) async {
      if (req.uri.path == '/iframe_api') {
        return _plain('https://www.youtube.com/s/player/aaaaaaaa/base.js');
      }
      if (req.uri.path.contains('/base.js')) {
        return _plain('/* id=aaaaaaaa */ var sts=20100;');
      }
      if (req.uri.path == '/youtubei/v1/player') {
        playerPosts++;
        return _json(_itag18PlainReply(
          'https://rr5.googlevideo.com/videoplayback?itag=18&n=bad',
        ));
      }
      return ResponseBody.fromString('Forbidden', 403);
    });

    final player = WebPlayer(
      solver: _FakeSolver(),
      directory: () async => tempDir,
      dio: dioFor(adapter),
      clock: () => now,
    );
    addTearDown(player.dispose);

    await player.warmUp();
    now = now.add(const Duration(hours: 1));

    expect((await player.resolve('song1')).outcome, WebPlayerOutcome.cutOff);
    expect(player.isReady, isTrue, reason: 'one bad song must not rest');
    expect(
      appLog.entries.any(
        (e) => e.tag == 'script' && e.message == 'current id=aaaaaaaa',
      ),
      isTrue,
    );

    expect((await player.resolve('song2')).outcome, WebPlayerOutcome.cutOff);
    expect(player.isReady, isFalse, reason: 'two different songs in a row trigger rest');
    expect((await player.resolve('song3')).outcome, WebPlayerOutcome.resting);
    expect(playerPosts, 2);

    now = now.add(const Duration(minutes: 11));
    expect(player.isReady, isTrue);
  });

  test('K2: solver throwing rebuilds damaged script once and answers outOfDate',
      () async {
    final adapter = _FakeAdapter((req) async {
      if (req.uri.path == '/iframe_api') {
        return _plain('https://www.youtube.com/s/player/bbbbbbbb/base.js');
      }
      if (req.uri.path.contains('/base.js')) {
        return _plain('/* id=bbbbbbbb */ var sts=20200;');
      }
      if (req.uri.path == '/youtubei/v1/player') {
        return _json(_itag18PlainReply(
          'https://rr6.googlevideo.com/videoplayback?itag=18&n=boom',
        ));
      }
      return _range(req);
    });

    final player = WebPlayer(
      solver: _FakeSolver(),
      directory: () async => tempDir,
      dio: dioFor(adapter),
    );
    addTearDown(player.dispose);

    await player.warmUp();
    // Simulate iOS deleting the prepared file while the app runs.
    File('${tempDir.path}/player_bbbbbbbb.js').deleteSync();

    final first = await player.resolve('vidRebuild');
    expect(first.outcome, WebPlayerOutcome.outOfDate);
    expect(await player.whenReady(), isTrue);
    expect((await player.resolve('vidRebuild')).outcome, WebPlayerOutcome.ok);
  });

  test('K4: script not understood is remembered on disk per solver version',
      () async {
    var now = DateTime(2026, 12, 24, 12, 0);
    var scriptDownloads = 0;
    final adapter = _FakeAdapter((req) async {
      if (req.uri.path == '/iframe_api') {
        return _plain('https://www.youtube.com/s/player/eeeeeeee/base.js');
      }
      if (req.uri.path.contains('/base.js')) {
        scriptDownloads++;
        return _plain('/* id=eeeeeeee */ var sts=20900;');
      }
      return _plain('not found', statusCode: 404);
    });

    final first = WebPlayer(
      solver: _FakeSolver(version: '1', badIds: {'eeeeeeee'}),
      directory: () async => tempDir,
      dio: dioFor(adapter),
      clock: () => now,
    );
    await first.warmUp();
    expect(scriptDownloads, 3);
    first.dispose();

    // New app instance with same solver version skips downloading eeeeeeee.
    now = now.add(const Duration(minutes: 15));
    final second = WebPlayer(
      solver: _FakeSolver(version: '1', badIds: {'eeeeeeee'}),
      directory: () async => tempDir,
      dio: dioFor(adapter),
      clock: () => now,
    );
    await second.warmUp();
    expect(scriptDownloads, 3);
    second.dispose();

    // Newer solver version tries eeeeeeee again.
    final third = WebPlayer(
      solver: _FakeSolver(version: '2'),
      directory: () async => tempDir,
      dio: dioFor(adapter),
      clock: () => now,
    );
    addTearDown(third.dispose);
    await third.warmUp();
    expect(third.isReady, isTrue);
    expect(scriptDownloads, 4);
  });

  test('K1: two concurrent warmUps share a single script preparation', () async {
    final gate = Completer<void>();
    final entered = Completer<void>();
    var baseDownloads = 0;

    final adapter = _FakeAdapter((req) async {
      if (req.uri.path == '/iframe_api') {
        return _plain('https://www.youtube.com/s/player/dddddddd/base.js');
      }
      if (req.uri.path.contains('/base.js')) {
        baseDownloads++;
        if (!entered.isCompleted) entered.complete();
        await gate.future;
        return _plain('/* id=dddddddd */ var sts=20400;');
      }
      return _range(req);
    });

    final solver = _FakeSolver();
    final player = WebPlayer(
      solver: solver,
      directory: () async => tempDir,
      dio: dioFor(adapter),
    );
    addTearDown(player.dispose);

    final f1 = player.warmUp();
    await entered.future;
    final f2 = player.warmUp();
    gate.complete();

    await Future.wait([f1, f2]);
    expect(player.isReady, isTrue);
    expect(baseDownloads, 1);
    expect(solver.prepareCalls, 1);
  });

  test('M2: HTTP 503 does not ban the script and retries after 10 minutes',
      () async {
    var now = DateTime(2026, 12, 24, 12, 0);
    var fail503 = true;
    final adapter = _FakeAdapter((req) async {
      if (req.uri.path == '/iframe_api') {
        return _plain('https://www.youtube.com/s/player/50350350/base.js');
      }
      if (req.uri.path.contains('/base.js')) {
        if (fail503) return _plain('busy', statusCode: 503);
        return _plain('/* id=50350350 */ var sts=20503;');
      }
      return _range(req);
    });

    final player = WebPlayer(
      solver: _FakeSolver(),
      directory: () async => tempDir,
      dio: dioFor(adapter),
      clock: () => now,
    );
    addTearDown(player.dispose);

    await player.warmUp();
    expect(player.isReady, isFalse);

    fail503 = false;
    now = now.add(const Duration(minutes: 11));
    await player.warmUp();
    expect(player.isReady, isTrue);
  });

  test('M2: not-understood script expires after 24 hours', () async {
    var now = DateTime(2026, 12, 24, 12, 0);
    final badIds = {'dead0001'};
    final adapter = _FakeAdapter((req) async {
      if (req.uri.path == '/iframe_api') {
        return _plain('https://www.youtube.com/s/player/dead0001/base.js');
      }
      if (req.uri.path.contains('/base.js')) {
        return _plain('/* id=dead0001 */ var sts=20901;');
      }
      return _range(req);
    });

    final player = WebPlayer(
      solver: _FakeSolver(badIds: badIds),
      directory: () async => tempDir,
      dio: dioFor(adapter),
      clock: () => now,
    );
    addTearDown(player.dispose);

    await player.warmUp();
    expect(player.isReady, isFalse);

    badIds.clear();
    now = now.add(const Duration(hours: 25));
    await player.warmUp();
    expect(player.isReady, isTrue);
  });

  test('M3: solver error rebuilds the same script id without fetching iframe_api',
      () async {
    var iframeCalls = 0;
    var currentId = '1111aaaa';
    final adapter = _FakeAdapter((req) async {
      if (req.uri.path == '/iframe_api') {
        iframeCalls++;
        return _plain('https://www.youtube.com/s/player/$currentId/base.js');
      }
      if (req.uri.path.contains('/1111aaaa/')) {
        return _plain('/* id=1111aaaa */ var sts=20111;');
      }
      if (req.uri.path == '/youtubei/v1/player') {
        return _json(_itag18PlainReply(
          'https://rr7.googlevideo.com/videoplayback?itag=18&n=ok',
        ));
      }
      return _range(req);
    });

    final player = WebPlayer(
      solver: _FakeSolver(),
      directory: () async => tempDir,
      dio: dioFor(adapter),
    );
    addTearDown(player.dispose);

    await player.warmUp();
    expect(iframeCalls, 1);

    currentId = '2222bbbb';
    File('${tempDir.path}/player_1111aaaa.js').deleteSync();
    expect((await player.resolve('vidSame')).outcome, WebPlayerOutcome.outOfDate);
    expect(await player.whenReady(), isTrue);
    expect(iframeCalls, 1, reason: 'must rebuild 1111aaaa without fetching iframe_api');
    expect((await player.resolve('vidSame')).outcome, WebPlayerOutcome.ok);
  });

  test('M6 & L1: future checkedAt counts as expired and leftovers are deleted',
      () async {
    var now = DateTime(2026, 12, 24, 12, 0).add(const Duration(days: 30));
    var currentId = '10101010';
    for (final name in ['raw_old.js', 'player_00000000.js.tmp.1', 'script_meta.json.tmp.9']) {
      File('${tempDir.path}/$name').writeAsStringSync('leftover');
    }
    final adapter = _FakeAdapter((req) async {
      if (req.uri.path == '/iframe_api') {
        return _plain('https://www.youtube.com/s/player/$currentId/base.js');
      }
      if (req.uri.path.contains('/10101010/')) {
        return _plain('/* id=10101010 */ var sts=20101;');
      }
      if (req.uri.path.contains('/20202020/')) {
        return _plain('/* id=20202020 */ var sts=20202;');
      }
      if (req.uri.path == '/youtubei/v1/player') {
        final sts = req.body!['playbackContext']['contentPlaybackContext']
            ['signatureTimestamp'] as int;
        return _json(_itag18PlainReply(
          'https://rr8.googlevideo.com/videoplayback?itag=18&sts=$sts',
        ));
      }
      return _range(req, allowTail: req.uri.queryParameters['sts'] == '20202');
    });

    final player = WebPlayer(
      solver: _FakeSolver(),
      directory: () async => tempDir,
      dio: dioFor(adapter),
      clock: () => now,
    );
    addTearDown(player.dispose);

    await player.warmUp();
    final remaining = tempDir.listSync().map((f) => f.uri.pathSegments.last).toSet();
    expect(remaining, {'player_10101010.js', 'script_meta.json'});

    // Clock jumps back 30 days: checkedAt is in the future -> expired.
    now = now.subtract(const Duration(days: 30));
    currentId = '20202020';
    expect((await player.resolve('vidFuture')).outcome, WebPlayerOutcome.outOfDate);
    expect(await player.whenReady(), isTrue);
    expect((await player.resolve('vidFuture')).outcome, WebPlayerOutcome.ok);
  });

  test('L4: hanging solver hits engineLimit and disables WebPlayer for this run',
      () async {
    final adapter = _FakeAdapter((req) async {
      if (req.uri.path == '/iframe_api') {
        return _plain('https://www.youtube.com/s/player/99999999/base.js');
      }
      if (req.uri.path.contains('/base.js')) {
        return _plain('/* id=99999999 */ var sts=20999;');
      }
      return _range(req);
    });

    final player = WebPlayer(
      solver: _HangingPrepareSolver(),
      directory: () async => tempDir,
      dio: dioFor(adapter),
      engineLimit: const Duration(milliseconds: 80),
    );
    addTearDown(player.dispose);

    await player.warmUp();
    expect(player.isReady, isFalse);
    expect((await player.resolve('vidStuck')).outcome, WebPlayerOutcome.noScript);
    expect(
      appLog.entries.any((e) => e.tag == 'script' && e.message.contains('fail=stuck')),
      isTrue,
    );
  });

  test('N1: stuck heals when a late solve returns and keeps the prepared script',
      () async {
    final gate = Completer<void>();
    final adapter = _FakeAdapter((req) async {
      if (req.uri.path == '/iframe_api') {
        return _plain('https://www.youtube.com/s/player/88888888/base.js');
      }
      if (req.uri.path.contains('/base.js')) {
        return _plain('/* id=88888888 */ var sts=20888;');
      }
      if (req.uri.path == '/youtubei/v1/player') {
        return _json(_itag18PlainReply(
          'https://rr9.googlevideo.com/videoplayback?itag=18&n=ch',
        ));
      }
      return _range(req);
    });

    final solver = _GatedSolveSolver(gate);
    final player = WebPlayer(
      solver: solver,
      directory: () async => tempDir,
      dio: dioFor(adapter),
      engineLimit: const Duration(milliseconds: 80),
    );
    addTearDown(player.dispose);

    await player.warmUp();
    expect(player.isReady, isTrue);

    expect((await player.resolve('vidLate')).outcome, WebPlayerOutcome.noScript);
    expect(player.isReady, isFalse);

    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(player.isReady, isTrue, reason: 'kept script stays after late solve finishes');
    expect(
      appLog.entries.any((e) => e.tag == 'script' && e.message.contains('unstuck stage=solve')),
      isTrue,
    );
    expect((await player.resolve('vidAfter')).outcome, WebPlayerOutcome.ok);
    expect(solver.prepareCalls, 1, reason: 'no re-prepare needed');
  });

  test('P5: rebuild of a kept script whose variants all 404 forgets it so next warmUp takes newest',
      () async {
    var currentId = '1111aaaa';
    var oldGone = false;
    final adapter = _FakeAdapter((req) async {
      if (req.uri.path == '/iframe_api') {
        return _plain('https://www.youtube.com/s/player/$currentId/base.js');
      }
      if (req.uri.path.contains('/1111aaaa/')) {
        if (oldGone) return _plain('not found', statusCode: 404);
        return _plain('/* id=1111aaaa */ var sts=20111;');
      }
      if (req.uri.path.contains('/2222bbbb/')) {
        return _plain('/* id=2222bbbb */ var sts=20222;');
      }
      if (req.uri.path == '/youtubei/v1/player') {
        return _json(_itag18PlainReply(
          'https://rr7.googlevideo.com/videoplayback?itag=18&n=ok',
        ));
      }
      return _range(req);
    });

    final player = WebPlayer(
      solver: _FakeSolver(),
      directory: () async => tempDir,
      dio: dioFor(adapter),
    );
    addTearDown(player.dispose);

    await player.warmUp();
    oldGone = true;
    currentId = '2222bbbb';
    File('${tempDir.path}/player_1111aaaa.js').deleteSync();

    expect((await player.resolve('vidGone')).outcome, WebPlayerOutcome.outOfDate);
    expect(await player.whenReady(), isFalse);

    await player.warmUp();
    expect(player.isReady, isTrue);
    expect((await player.resolve('vidNew')).outcome, WebPlayerOutcome.ok);
  });
}

class _GatedSolveSolver extends _FakeSolver {
  _GatedSolveSolver(this.gate);
  final Completer<void> gate;

  @override
  Future<({String? n, String? signature})> solve(
    File prepared, {
    String? n,
    String? signature,
  }) async {
    if (!gate.isCompleted) await gate.future;
    return super.solve(prepared, n: n, signature: signature);
  }
}

class _HangingPrepareSolver implements PlayerScriptSolver {
  @override
  String get version => 'hang-1';

  @override
  Future<int> prepare({required File player, required File prepared}) =>
      Completer<int>().future;

  @override
  Future<({String? n, String? signature})> solve(
    File prepared, {
    String? n,
    String? signature,
  }) =>
      Completer<({String? n, String? signature})>().future;
}
