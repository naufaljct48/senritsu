// The web player inside whole lookups, against a fake YouTube that behaves like the
// real one did when this was written: it turns the address away for VISIONOS, answers
// WEB_REMIX, and refuses files whose address was solved with an outdated script.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
// Only to count what youtube_explode_dart sends.
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
import 'package:senritsu/core/app_log.dart';
import 'package:senritsu/data/services/innertube_service.dart';
import 'package:senritsu/data/services/local_stream_proxy.dart';
import 'package:senritsu/data/services/player_route.dart';
import 'package:senritsu/data/services/player_script.dart';
import 'package:senritsu/data/services/web_player.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

const bot = 'Sign in to confirm you’re not a bot';

/// Answers are only right when they were made with the script the question named.
class FakeSolver implements PlayerScriptSolver {
  FakeSolver({this.version = '1'});
  @override
  final String version;
  int prepared = 0, running = 0, most = 0;
  final Set<String> notUnderstood = {};
  bool solveThrows = false, solveHangs = false, prepareHangs = false;
  int prepareFails = 0, solveFails = 0;
  Duration prepareTakes = Duration.zero;
  Duration work = const Duration(milliseconds: 5);

  Future<T> _run<T>(Future<T> Function() f) async {
    running++;
    if (running > most) most = running;
    await Future<void>.delayed(work);
    try {
      return await f();
    } finally {
      running--;
    }
  }

  @override
  Future<int> prepare({required File player, required File prepared}) => _run(() async {
        this.prepared++;
        if (prepareHangs) await Completer<void>().future;
        await Future<void>.delayed(prepareTakes);
        final text = await player.readAsString();
        final id = RegExp('id:([0-9a-f]{8})').firstMatch(text)![1]!;
        if (notUnderstood.contains(id)) throw PlayerScriptNotUnderstood('no solutions');
        if (prepareFails > 0) {
          prepareFails--;
          throw const FileSystemException('No space left on device');
        }
        await prepared.writeAsString('prepared:$id');
        return int.parse(RegExp(r'signatureTimestamp:(\d+)').firstMatch(text)![1]!);
      });

  @override
  Future<({String? n, String? signature})> solve(File prepared, {String? n, String? signature}) => _run(() async {
        if (solveHangs) await Completer<void>().future;
        if (solveThrows) throw StateError('broken');
        if (solveFails > 0) {
          solveFails--;
          throw StateError('once');
        }
        final id = (await prepared.readAsString()).split(':')[1];
        return (n: n == null ? null : 'N-$id-$n', signature: signature == null ? null : 'S-$id-$signature');
      });
}

class World implements HttpClientAdapter {
  final List<String> asked = [];
  final List<RequestOptions> webQuestions = [];

  /// VISIONOS: how the nth question of a lookup ends. Null = refused address.
  String Function(String song, int nth)? visionOs;
  final Map<String, int> nth = {};

  /// Web side.
  String current = 'aaaaaaaa';
  final Map<String, int> timestamps = {'aaaaaaaa': 20001, 'bbbbbbbb': 20002, 'cccccccc': 20003};
  final Set<String> refusedScripts = {};
  final Set<String> tooOld = {};
  Set<String> variants = {'player_es6_tcl.vflset', 'player_es6.vflset', 'player_ias.vflset'};
  String webMode = 'ok';
  bool plainUrl = false, noN = false;
  bool webDown = false, scriptDown = false;
  final Set<String> badSongs = {};
  int scriptErrors = 0;
  int? visionOsHttp;
  bool piped = false;
  int media = 0;
  Completer<void>? holdScript;
  Completer<void>? holdWeb;
  int issued = 0;
  Duration visionOsTakes = Duration.zero;
  final Map<String, Duration> slowSongs = {};
  Duration audioFileTakes = Duration.zero;
  final Set<String> goneScripts = {};
  final List<String> ids = [];
  final List<int?> connections = [];

  ResponseBody _json(Map<String, Object?> m) => ResponseBody.fromString(jsonEncode(m), 200,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});

  ResponseBody _text(String s) => ResponseBody.fromBytes(utf8.encode(s), 200, headers: {
        Headers.contentTypeHeader: ['text/javascript; charset=utf-8'],
      });

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? b, Future<void>? c) async {
    final u = o.uri;
    if (u.host == 'www.youtube.com' && u.path == '/iframe_api') {
      asked.add('iframe');
      if (scriptDown) throw DioException.connectionError(requestOptions: o, reason: 'down');
      return _text("var scriptUrl = 'https:\\/\\/www.youtube.com\\/s\\/player\\/$current\\/www-widgetapi.vflset\\/www-widgetapi.js';");
    }
    if (u.path.startsWith('/s/player/')) {
      final id = u.pathSegments[2], variant = u.pathSegments[3];
      asked.add('script:$id');
      if (holdScript != null) await holdScript!.future;
      if (scriptDown) throw DioException.connectionError(requestOptions: o, reason: 'down');
      if (scriptErrors > 0) {
        scriptErrors--;
        return ResponseBody.fromString('busy', 503);
      }
      if (goneScripts.contains(id) || !variants.contains(variant)) return ResponseBody.fromString('not found', 404);
      return _text('/* id:$id $variant */ var a={signatureTimestamp:${timestamps[id]}};');
    }
    if (u.host == 'music.youtube.com' && u.path == '/youtubei/v1/player') return _web(o);
    if (u.path.endsWith('/player')) {
      final asks = (o.data as Map)['videoId'] as String;
      connections.add(o.extra['connection'] as int?);
      await Future<void>.delayed(slowSongs[asks] ?? visionOsTakes);
      if (visionOsHttp != null) {
        asked.add('v:http');
        return ResponseBody.fromString('no', visionOsHttp!);
      }
      return _visionOs(o);
    }
    if (u.host == 'piped.test') {
      asked.add('piped');
      return _json({
        'audioStreams': [
          {'url': 'https://r5.googlevideo.test/videoplayback?itag=251&how=ok&clen=1000000', 'bitrate': 128000, 'contentLength': 1000000},
        ],
      });
    }
    if (o.uri.queryParameters['itag'] == '140') await Future<void>.delayed(audioFileTakes);
    return _media(o);
  }

  ResponseBody _visionOs(RequestOptions o) {
    final d = o.data is String ? jsonDecode(o.data as String) as Map : o.data as Map;
    final song = d['videoId'] as String;
    final sent = ((d['context'] as Map)['client'] as Map)['visitorData'] as String?;
    final id = sent ?? 'visitor-${++issued}';
    if (sent == null) {
      // YouTube hands out the id with a refusal; the app repeats at once.
      return _json({
        'responseContext': {'visitorData': id},
        'playabilityStatus': {'status': 'LOGIN_REQUIRED', 'reason': bot},
      });
    }
    final n = nth[song] = (nth[song] ?? 0) + 1;
    final how = visionOs?.call(song, n) ?? 'address';
    asked.add('v:$song');
    ids.add(id);
    switch (how) {
      case 'down':
        throw DioException.connectionError(requestOptions: o, reason: 'down');
      case 'unavailable':
        return _json({
          'responseContext': {'visitorData': id},
          'playabilityStatus': {'status': 'ERROR', 'reason': 'This video is not available'},
        });
      case 'address':
        return _json({
          'responseContext': {'visitorData': id},
          'playabilityStatus': {'status': 'LOGIN_REQUIRED', 'reason': bot},
        });
    }
    return _json({
      'responseContext': {'visitorData': id},
      'playabilityStatus': {'status': 'OK'},
      'streamingData': {
        'adaptiveFormats': [
          {
            'itag': 140, 'mimeType': 'audio/mp4', 'bitrate': 129000, 'contentLength': '1000000',
            'url': 'https://r1.googlevideo.test/videoplayback?itag=140&how=$how&clen=1000000',
          },
        ],
      },
    });
  }

  Future<ResponseBody> _web(RequestOptions o) async {
    webQuestions.add(o);
    final d = o.data is String ? jsonDecode(o.data as String) as Map : o.data as Map;
    final song = d['videoId'] as String;
    final sts = ((d['playbackContext'] as Map?)?['contentPlaybackContext'] as Map?)?['signatureTimestamp'];
    asked.add('web:$song:$sts');
    if (holdWeb != null) await holdWeb!.future;
    if (webDown) throw DioException.connectionError(requestOptions: o, reason: 'down');
    final script = timestamps.entries.where((e) => e.value == sts).map((e) => e.key).firstOrNull;
    if (script == null || tooOld.contains(script)) {
      return _json({
        'playabilityStatus': {'status': 'UNPLAYABLE', 'reason': 'The page needs to be reloaded.'},
      });
    }
    switch (webMode) {
      case 'login':
        return _json({'playabilityStatus': {'status': 'LOGIN_REQUIRED', 'reason': bot}});
      case 'unplayable':
        return _json({'playabilityStatus': {'status': 'UNPLAYABLE', 'reason': 'Video unavailable'}});
      case 'noFormats':
        return _json({'playabilityStatus': {'status': 'OK'}, 'streamingData': {'adaptiveFormats': <Object>[]}});
      case 'http500':
        return ResponseBody.fromString('oops', 500);
      case 'garbage':
        return _json({'playabilityStatus': 'x', 'streamingData': {'formats': 7}});
    }
    final address = 'https://r9.googlevideo.test/videoplayback?itag=18&by=$script&song=$song'
        '${noN ? '' : '&n=rawN$song'}&mm=31%2C29&xpc=Eg%3D%3D&empty=';
    return _json({
      'playabilityStatus': {'status': 'OK'},
      'streamingData': {
        'formats': [
          {
            'itag': 18, 'mimeType': 'video/mp4; codecs="avc1.42001E, mp4a.40.2"', 'bitrate': 157238,
            if (!noEstimate) 'approxDurationMs': '${(1000000 * estimate * 8000 / 157238).round()}',
            if (plainUrl) 'url': address else 'signatureCipher': 's=raw%3DS%26$song&sp=sig&url=${Uri.encodeQueryComponent(address)}',
          },
        ],
        'adaptiveFormats': [
          {'itag': 140, 'mimeType': 'audio/mp4', 'bitrate': 129000, 'signatureCipher': 's=x&sp=sig&url=https%3A%2F%2Fr9.googlevideo.test%2Fbad'},
        ],
      },
    });
  }

  /// Factor between the size the answer suggests and the real one.
  double estimate = 1.0006;
  bool noEstimate = false;

  ResponseBody _media(RequestOptions o) {
    final q = o.uri.queryParameters;
    asked.add('media:${q['itag']}');
    final r = o.headers.entries.where((e) => e.key.toLowerCase() == 'range').firstOrNull?.value.toString() ?? 'bytes=0-1023';
    final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(r)!;
    final s = int.parse(m[1]!), e = int.parse(m[2]!);
    if (s >= 1000000) return ResponseBody.fromBytes(const [], 416);
    if (q['itag'] == '18') {
      final by = q['by']!, song = q['song']!;
      final right = !badSongs.contains(song) && !refusedScripts.contains(by) &&
          (noN || q['n'] == 'N-$by-rawN$song') &&
          (plainUrl || q['sig'] == 'S-$by-raw=S&$song') &&
          q['mm'] == '31,29' && q['xpc'] == 'Eg==' && q['empty'] == '';
      if (!right || (webMode == 'cut' && s > 0)) return ResponseBody.fromBytes(const [], 403);
    } else if (q['how'] == 'cut' && s > 500000) {
      return ResponseBody.fromBytes(const [], 403);
    }
    return ResponseBody.fromBytes(Uint8List(e - s + 1), 206, headers: {
      'content-type': [q['itag'] == '18' ? 'video/mp4' : 'audio/mp4'],
      'content-range': ['bytes $s-$e/1000000'],
    });
  }

  @override
  void close({bool force = false}) {}

  List<String> take() {
    final l = asked.where((e) => !e.startsWith('media:')).toList();
    media = asked.where((e) => e == 'media:18').length;
    asked.clear();
    nth.clear();
    return l;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late World w;
  late FakeSolver solver;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('web_accept');
    w = World();
    solver = FakeSolver();
    await appLog.clear();
  });
  tearDown(() async {
    for (var i = 0; i < 5; i++) {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
        break;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  DateTime now = DateTime.now();
  setUp(() => now = DateTime.now());
  InnerTubeService app({bool on = true, Duration limit = const Duration(seconds: 15), FakeSolver? by}) {
    final s = InnerTubeService(
      dio: Dio()..httpClientAdapter = w,
      playerRoutes: [PlayerRoute('ipv4', () => Dio()..httpClientAdapter = w)],
      lookupLimit: limit,
      webPlayer: WebPlayer(solver: by ?? solver, directory: () async => dir, dio: Dio()..httpClientAdapter = w, clock: () => now),
    );
    addTearDown(s.dispose);
    if (on) s.allowVideoFallback = true;
    return s;
  }

  Future<ResolvedAudioStream?> play(InnerTubeService s, String id) => s.resolveAudioStream(id, pipedInstances: const []);
  int count(List<String> l, String start) => l.where((e) => e.startsWith(start)).length;
  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 120));
  String log() => [for (var i = 0; i < appLog.length; i++) '${appLog.entryAt(i).tag} ${appLog.entryAt(i).message}'].join('\n');

  test('setting off: nothing of the web player is ever requested', () async {
    final s = app(on: false);
    expect(await play(s, 'a'), isNull);
    expect(s.lookupFailureFor('a'), StreamFailure.refused);
    await settle();
    final l = w.take();
    expect(count(l, 'v:'), 12);
    expect(l.where((e) => !e.startsWith('v:')), isEmpty);
    expect(s.canUseWebPlayer, isTrue);
  });

  test('switched off again: the ready web player is not asked, its addresses are forgotten', () async {
    final s = app();
    expect(await play(s, 'a'), isNotNull);
    await settle();
    s.allowVideoFallback = false;
    w.take();
    expect(await play(s, 'b'), isNull);
    expect(await play(s, 'a'), isNull, reason: 'the address of the video file must not come from the cache');
    expect(count(w.take(), 'web:'), 0);
    // An audio-only address stays.
    w.visionOs = (song, n) => 'ok';
    expect(await play(s, 'c'), isNotNull);
    s.allowVideoFallback = true;
    s.allowVideoFallback = false;
    w.take();
    expect(await play(s, 'c'), isNotNull);
    expect(count(w.take(), 'v:'), 0);
  });

  test('three refusals, then the web player delivers a correct address', () async {
    final s = app();
    await settle();
    w.take();
    final r = await play(s, 'a');
    expect(r, isNotNull);
    final l = w.take();
    expect(l.where((e) => e.startsWith('v:') || e.startsWith('web:')), ['v:a', 'v:a', 'v:a', 'web:a:20001']);
    final q = Uri.parse(r!.url).queryParameters;
    expect(q['n'], 'N-aaaaaaaa-rawNa');
    expect(q['sig'], 'S-aaaaaaaa-raw=S&a');
    expect(q['mm'], '31,29');
    expect(q['xpc'], 'Eg==');
    final asked = w.webQuestions.single;
    String? h(String name) => asked.headers.entries.where((e) => e.key.toLowerCase() == name).firstOrNull?.value?.toString();
    expect(h('user-agent'), contains('Chrome/'));
    expect(r.headers.entries.firstWhere((e) => e.key.toLowerCase() == 'user-agent').value, h('user-agent'));
    expect(s.lookupFailureFor('a'), isNull);
    // The same song again comes from the address cache.
    expect((await play(s, 'a'))!.url, r.url);
    expect(w.take(), isEmpty);
  });

  test('after a web success: one question first; back to three once VISIONOS delivers', () async {
    final s = app();
    await settle();
    expect(await play(s, 'a'), isNotNull);
    w.take();
    expect(await play(s, 'b'), isNotNull);
    expect(count(w.take(), 'v:'), 1);
    w.visionOs = (song, n) => 'ok';
    final r = await play(s, 'c');
    expect(Uri.parse(r!.url).queryParameters['itag'], '140');
    expect(w.take(), ['v:c']);
    w.visionOs = null;
    expect(await play(s, 'd'), isNotNull);
    expect(count(w.take(), 'v:'), 3);
  });

  for (final mode in ['login', 'unplayable', 'noFormats', 'http500', 'garbage']) {
    test('web answer "$mode": the VISIONOS loop goes on, asked once, result is "refused"', () async {
      w.webMode = mode;
      final s = app();
      await settle();
      w.take();
      expect(await play(s, 'a'), isNull);
      final l = w.take();
      expect(count(l, 'v:'), 12);
      expect(count(l, 'web:'), 1);
      expect(s.lookupFailureFor('a'), StreamFailure.refused);
    });
  }

  test('web fails, a later VISIONOS question succeeds', () async {
    w.webMode = 'login';
    w.visionOs = (song, n) => n >= 6 ? 'ok' : 'address';
    final s = app();
    final r = await play(s, 'a');
    expect(Uri.parse(r!.url).queryParameters['itag'], '140');
    expect(count(w.take(), 'v:'), 6);
  });

  test('a second app start uses the kept script without any script request', () async {
    final first = app();
    expect(await play(first, 'a'), isNotNull);
    await settle();
    w.take();
    final again = FakeSolver();
    final s = app(by: again);
    expect(await play(s, 'b'), isNotNull);
    await settle();
    final l = w.take();
    expect(count(l, 'iframe') + count(l, 'script:'), 0);
    expect(again.prepared, 0);
    // Another solver version must not reuse it.
    final newer = FakeSolver(version: '2');
    final s2 = app(by: newer);
    expect(await play(s2, 'c'), isNotNull);
    expect(newer.prepared, 1);
  });

  for (final how in ['file refused', 'page needs to be reloaded', 'solver throws']) {
    test('script out of date ($how): the new one is prepared, asked again once, plays', () async {
      final s = app();
      expect(await play(s, 'a'), isNotNull);
      await settle();
      w.take();
      now = now.add(const Duration(hours: 1));
      w.current = 'bbbbbbbb';
      if (how == 'file refused') w.refusedScripts.add('aaaaaaaa');
      if (how == 'page needs to be reloaded') w.tooOld.add('aaaaaaaa');
      if (how == 'solver throws') {
        // The kept file is damaged in a way only the engine notices.
        for (final f in dir.listSync(recursive: true).whereType<File>()) {
          if (f.readAsStringSync().startsWith('prepared:')) f.writeAsStringSync('nonsense');
        }
      }
      final r = await play(s, 'b');
      expect(r, isNotNull);
      final own = how == 'solver throws';
      expect(Uri.parse(r!.url).queryParameters['n'], own ? 'N-aaaaaaaa-rawNb' : 'N-bbbbbbbb-rawNb');
      final l = w.take();
      expect(l.where((e) => e.startsWith('web:')), ['web:b:20001', own ? 'web:b:20001' : 'web:b:20002']);
      expect(count(l, 'iframe'), own ? 0 : 1);
      if (own) return;
      await settle();
      final kept = dir.listSync(recursive: true).whereType<File>().where((f) => f.readAsStringSync().startsWith('prepared:')).toList();
      expect(kept.length, lessThanOrEqualTo(2), reason: 'old prepared files are deleted');
      expect(kept.map((f) => f.readAsStringSync()), contains('prepared:bbbbbbbb'));
    });
  }

  test('files refused and no newer script: one song changes nothing, two different songs in a row mean rest', () async {
    final s = app();
    await settle();
    now = now.add(const Duration(hours: 1));
    w.refusedScripts.add('aaaaaaaa');
    w.take();
    expect(await play(s, 'a'), isNull);
    var l = w.take();
    expect(count(l, 'web:'), 1);
    expect(count(l, 'iframe'), 1);
    expect(count(l, 'v:'), 12);
    expect(s.lookupFailureFor('a'), StreamFailure.refused);
    expect(await play(s, 'b'), isNull);
    l = w.take();
    expect(count(l, 'web:'), 1, reason: 'the first song may have had its own problem');
    expect(count(l, 'iframe') + count(l, 'script:'), 0, reason: 'the version was checked a moment ago');
    expect(await play(s, 'c'), isNull);
    l = w.take();
    expect(count(l, 'web:') + count(l, 'iframe') + count(l, 'script:'), 0);
    expect(count(l, 'v:'), 12);
  });

  test('one song that the web player cannot serve does not cost the next song anything', () async {
    final s = app();
    await settle();
    w.badSongs.add('a');
    expect(await play(s, 'a'), isNull);
    expect(await play(s, 'b'), isNotNull);
    expect(await play(s, 'a2'), isNotNull);
  });

  test('a file that stops after the first part is never accepted', () async {
    w.webMode = 'cut';
    final s = app();
    expect(await play(s, 'a'), isNull);
  });

  test('the solver understands no variant: no crash, not downloaded again for the next song', () async {
    solver.notUnderstood.add('aaaaaaaa');
    final s = app();
    expect(await play(s, 'a'), isNull);
    var l = w.take();
    expect(count(l, 'web:'), 0);
    expect(count(l, 'v:'), 12);
    expect(count(l, 'script:'), 3);
    expect(await play(s, 'b'), isNull);
    l = w.take();
    expect(count(l, 'script:') + count(l, 'iframe'), 0);
  });

  test('only a later variant exists', () async {
    w.variants = {'player_ias.vflset'};
    final s = app();
    expect(await play(s, 'a'), isNotNull);
  });

  test('hanging script download: the limit holds, and the script serves the next song', () async {
    w.holdScript = Completer<void>();
    final s = app(limit: const Duration(milliseconds: 900));
    final sw = Stopwatch()..start();
    expect(await play(s, 'a'), isNull);
    expect(sw.elapsedMilliseconds, lessThan(1500));
    expect(s.lookupFailureFor('a'), StreamFailure.refused);
    w.holdScript!.complete();
    await settle();
    final before = w.take();
    expect(count(before, 'script:'), 1);
    expect(count(before, 'web:'), 0, reason: 'no new question after the limit');
    expect(await play(s, 'b'), isNotNull);
    expect(count(w.take(), 'script:'), 0);
  });

  test('two lookups at once: one script, one engine run at a time', () async {
    solver.work = const Duration(milliseconds: 40);
    final s = app();
    final ahead = s.preResolve('c', pipedInstances: const []);
    final r = await Future.wait([play(s, 'a'), play(s, 'b')]);
    await ahead;
    expect(r[0], isNotNull);
    expect(r[1], isNotNull);
    final l = w.take();
    expect(count(l, 'script:'), 1);
    expect(solver.prepared, 1);
    expect(await play(s, 'c'), isNotNull);
    expect(w.take(), isEmpty, reason: 'c was looked up ahead');
  });

  test('song unavailable, or no connection: the web player is not asked', () async {
    final s = app();
    await settle();
    w.take();
    w.visionOs = (song, n) => 'unavailable';
    expect(await play(s, 'a'), isNull);
    expect(s.lookupFailureFor('a'), StreamFailure.unavailable);
    expect(count(w.take(), 'web:'), 0);
    w.visionOs = (song, n) => 'down';
    expect(await play(s, 'b'), isNull);
    expect(s.lookupFailureFor('b'), StreamFailure.noConnection);
    expect(count(w.take(), 'web:'), 0);
  });

  test('plain address without a signature, and one without n', () async {
    w.plainUrl = true;
    final s = app();
    expect(await play(s, 'a'), isNotNull);
    w.noN = true;
    expect(await play(s, 'b'), isNotNull);
    w.plainUrl = false;
    expect(await play(s, 'c'), isNotNull);
  });

  test('nothing of the account or a visitor id goes to the web player', () async {
    final s = app();
    s.setAuthCookie('SAPISID=secretcookie; HSID=1', visitorData: 'account-visitor');
    expect(await play(s, 'a'), isNotNull);
    final o = w.webQuestions.single;
    final sent = '${o.headers} ${o.data is String ? o.data : jsonEncode(o.data)} ${o.uri}'.toLowerCase();
    for (final bad in ['cookie', 'authorization', 'visitor', 'secret', 'authuser']) {
      expect(sent, isNot(contains(bad)));
    }
  });

  test('the log tells the story without secrets', () async {
    final s = app();
    expect(await play(s, 'a'), isNotNull);
    w.webMode = 'login';
    expect(await play(s, 'b'), isNull);
    final t = log();
    expect(t, contains('tier=webRemix'));
    expect(RegExp(r'tier=webRemix.* ok .*itag=18').hasMatch(t), isTrue, reason: t);
    expect(RegExp(r'tier=webRemix.*fail=').hasMatch(t), isTrue, reason: t);
    expect(t, contains('aaaaaaaa'));
    for (final bad in ['rawN', 'raw=S', 'raw%3DS', 'N-aaaa', 'S-aaaa', 'r9.googlevideo', 'visitor-']) {
      expect(t, isNot(contains(bad)));
    }
  });

  test('no network for the script: no rest, tried again at the next song', () async {
    w.scriptDown = true;
    final s = app();
    expect(await play(s, 'a'), isNull);
    w.scriptDown = false;
    expect(await play(s, 'b'), isNotNull);
  });

  test('the web player is unreachable: no renewal, no rest', () async {
    final s = app();
    await settle();
    w.take();
    w.webDown = true;
    expect(await play(s, 'a'), isNull);
    expect(count(w.take(), 'iframe'), 0);
    w.webDown = false;
    expect(await play(s, 'b'), isNotNull);
  });

  test('damaged files on disk count as no script', () async {
    final s = app();
    expect(await play(s, 'a'), isNotNull);
    await settle();
    for (final f in dir.listSync(recursive: true).whereType<File>()) {
      if (f.path.endsWith('.json')) f.writeAsStringSync('{"id": 5, "x"');
    }
    final s2 = app(by: FakeSolver());
    expect(await play(s2, 'b'), isNotNull);
    await settle();
    // The data file is gone, its description is still there.
    for (final f in dir.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.json')) f.deleteSync();
    }
    final s3 = app(by: FakeSolver());
    expect(await play(s3, 'c'), isNotNull);
  });

  test('no web request starts after the time limit', () async {
    final s = app(limit: const Duration(milliseconds: 700));
    await settle();
    w.take();
    w.holdWeb = Completer<void>();
    expect(await play(s, 'a'), isNull);
    w.asked.clear();
    w.holdWeb!.complete();
    await settle();
    expect(w.asked.where((e) => !e.startsWith('v:')), isEmpty);
  });

  test('turning the setting on prepares the script; an old one is checked and replaced behind the scenes', () async {
    final s = app();
    await settle();
    expect(solver.prepared, 1);
    expect(count(w.take(), 'v:'), 0);
    // Two days later YouTube uses another script.
    for (final f in dir.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.json')) continue;
      final old = DateTime.now().subtract(const Duration(days: 2));
      f.writeAsStringSync(f
          .readAsStringSync()
          .replaceAllMapped(RegExp(r'\b1[6-9]\d{11}\b'), (_) => '${old.millisecondsSinceEpoch}')
          .replaceAllMapped(RegExp(r'"20\d\d-\d\d-\d\dT[^"]*"'), (_) => '"${old.toUtc().toIso8601String()}"'));
    }
    w.current = 'cccccccc';
    final later = FakeSolver();
    final s2 = app(by: later);
    await settle();
    expect(later.prepared, 1, reason: 'the newer script was prepared');
    final r = await play(s2, 'b');
    expect(Uri.parse(r!.url).queryParameters['n'], 'N-cccccccc-rawNb');
    expect(s.canUseWebPlayer, isTrue);
  });

  test('ids that are cut off also lead to the web player', () async {
    w.visionOs = (song, n) => 'cut';
    final s = app();
    await settle();
    w.take();
    final r = await play(s, 'a');
    expect(Uri.parse(r!.url).queryParameters['itag'], '18');
    expect(count(w.take(), 'v:'), lessThanOrEqualTo(4));
  });

  test('without a web player everything stays as it was', () async {
    final s = InnerTubeService(
      dio: Dio()..httpClientAdapter = w,
      playerRoutes: [PlayerRoute('ipv4', () => Dio()..httpClientAdapter = w)],
    );
    addTearDown(s.dispose);
    expect(s.canUseWebPlayer, isFalse);
    expect(await play(s, 'a'), isNull);
    expect(w.take(), List.filled(12, 'v:a'));
  });

  test('the video file is never marked as saver quality: it would be downloaded twice', () async {
    final s = app();
    final r = await s.resolveAudioStream('a', pipedInstances: const [], lowQuality: true);
    expect(Uri.parse(r!.url).queryParameters['itag'], '18');
    expect(r.lowQuality, isFalse);
  });

  test('after the rest it is tried again', () async {
    final s = app();
    await settle();
    w.refusedScripts.add('aaaaaaaa');
    for (final x in ['a', 'b', 'c']) {
      expect(await play(s, x), isNull);
    }
    w.refusedScripts.clear();
    now = now.add(const Duration(minutes: 11));
    expect(await play(s, 'd'), isNotNull);
  });

  test('a new script the solver does not understand: the kept one stays, no download is repeated', () async {
    final s = app();
    expect(await play(s, 'a'), isNotNull);
    await settle();
    w.take();
    now = now.add(const Duration(days: 2));
    w.current = 'bbbbbbbb';
    solver.notUnderstood.add('bbbbbbbb');
    for (final x in ['b', 'c', 'd', 'e']) {
      final r = await play(s, x);
      expect(r, isNotNull, reason: x);
      expect(Uri.parse(r!.url).queryParameters['n'], 'N-aaaaaaaa-rawN$x');
      await settle();
    }
    expect(count(w.take(), 'script:'), lessThanOrEqualTo(3), reason: 'one try per variant, once');
    // The next app start, some hours later.
    now = now.add(const Duration(hours: 5));
    final again = FakeSolver()..notUnderstood.add('bbbbbbbb');
    final s2 = app(by: again);
    expect(await play(s2, 'f'), isNotNull);
    await settle();
    expect(count(w.take(), 'script:'), 0, reason: 'known to be of no use to this solver');
    // YouTube moves on to one that works.
    now = now.add(const Duration(days: 2));
    w.current = 'cccccccc';
    s2.allowVideoFallback = true;
    await play(s2, 'g');
    await settle();
    final r = await play(s2, 'h');
    expect(Uri.parse(r!.url).queryParameters['n'], 'N-cccccccc-rawNh');
  });

  test('nothing kept, and the current script is of no use: not downloaded again until YouTube names another', () async {
    solver.notUnderstood.add('aaaaaaaa');
    final s = app();
    expect(await play(s, 'a'), isNull);
    expect(count(w.take(), 'script:'), 3);
    now = now.add(const Duration(minutes: 11));
    expect(await play(s, 'b'), isNull);
    expect(count(w.take(), 'script:'), 0);
    final s2 = app(by: FakeSolver()..notUnderstood.add('aaaaaaaa'));
    expect(await play(s2, 'c'), isNull);
    expect(count(w.take(), 'script:'), 0, reason: 'remembered over an app start');
    // An app update with a newer solver tries it again.
    final s3 = app(by: FakeSolver(version: '2'));
    expect(await play(s3, 'd'), isNotNull);
    // And the old one goes on once YouTube names another script.
    now = now.add(const Duration(minutes: 11));
    w.current = 'bbbbbbbb';
    expect(await play(s, 'e'), isNotNull);
  });

  test('two lookups meet an outdated script at the same time: one download, both play', () async {
    solver.work = const Duration(milliseconds: 30);
    final s = app();
    expect(await play(s, 'a'), isNotNull);
    await settle();
    w.take();
    solver.prepared = 0;
    now = now.add(const Duration(hours: 1));
    w.current = 'bbbbbbbb';
    w.refusedScripts.add('aaaaaaaa');
    final r = await Future.wait([play(s, 'b'), play(s, 'c')]);
    expect(r[0], isNotNull);
    expect(r[1], isNotNull);
    expect(count(w.take(), 'script:'), 1);
    expect(solver.prepared, 1);
    expect(solver.most, lessThanOrEqualTo(2), reason: 'at most one preparation and one solve');
  });

  test('a lookup that still holds the old script when another one renewed it', () async {
    final s = app();
    expect(await play(s, 'a'), isNotNull);
    await settle();
    w.take();
    solver.prepared = 0;
    now = now.add(const Duration(hours: 1));
    w.current = 'bbbbbbbb';
    // b asks with the old script and waits for YouTube; meanwhile c renews it.
    w.holdWeb = Completer<void>();
    final slow = play(s, 'b');
    await settle();
    final gate = w.holdWeb!;
    w.holdWeb = null;
    w.refusedScripts.add('aaaaaaaa');
    expect(await play(s, 'c'), isNotNull);
    gate.complete();
    expect(await slow, isNotNull);
    expect(count(w.take(), 'script:'), 1);
  });

  test('the prepared file disappears while the app runs (iOS clears caches): made again', () async {
    final s = app();
    expect(await play(s, 'a'), isNotNull);
    await settle();
    for (final f in dir.listSync(recursive: true).whereType<File>()) {
      f.deleteSync();
    }
    w.take();
    expect(await play(s, 'b'), isNotNull);
    expect(count(w.take(), 'script:'), 1);
  });

  test('a hanging or slow engine never keeps the VISIONOS questions waiting for long', () async {
    // The script is not there yet and takes long; the address is accepted again at the 4th question.
    w.holdScript = Completer<void>();
    w.visionOs = (song, n) => n >= 4 ? 'ok' : 'address';
    final s = app();
    final sw = Stopwatch()..start();
    final r = await play(s, 'a');
    w.holdScript!.complete();
    expect(r, isNotNull);
    expect(sw.elapsedMilliseconds, lessThan(9000));
  }, timeout: const Timeout(Duration(seconds: 40)));

  test('no script yet: the VISIONOS questions go on at once, then the script is waited for', () async {
    w.holdScript = Completer<void>();
    final s = app();
    final sw = Stopwatch()..start();
    final playing = play(s, 'a');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(count(w.asked, 'v:'), 12, reason: 'asked while the script is still on its way');
    expect(count(w.asked, 'web:'), 0);
    w.holdScript!.complete();
    final r = await playing;
    expect(Uri.parse(r!.url).queryParameters['itag'], '18');
    expect(sw.elapsedMilliseconds, lessThan(1500));
  });

  test('a renewal in the middle of a lookup does not hold back the VISIONOS questions', () async {
    final s = app();
    expect(await play(s, 'a'), isNotNull);
    await settle();
    now = now.add(const Duration(hours: 1));
    w.take();
    w.current = 'bbbbbbbb';
    w.refusedScripts.add('aaaaaaaa');
    w.holdScript = Completer<void>();
    w.visionOs = (song, n) => n >= 6 ? 'ok' : 'address';
    final sw = Stopwatch()..start();
    final r = await play(s, 'b');
    expect(Uri.parse(r!.url).queryParameters['itag'], '140');
    expect(sw.elapsedMilliseconds, lessThan(1000));
    // The renewal finishes on its own and serves the next song.
    w.visionOs = null;
    w.holdScript!.complete();
    await settle();
    final next = await play(s, 'c');
    expect(Uri.parse(next!.url).queryParameters['n'], 'N-bbbbbbbb-rawNc');
  });

  test('one request proves the whole file; a wrong or missing size estimate still plays', () async {
    final s = app();
    await settle();
    w.take();
    expect(await play(s, 'a'), isNotNull);
    w.take();
    expect(w.media, 1);
    w.estimate = 1.4;
    expect(await play(s, 'b'), isNotNull);
    w.noEstimate = true;
    expect(await play(s, 'c'), isNotNull);
    expect(log(), contains('size=1000000'));
  });

  test('at most two web questions per lookup', () async {
    final s = app();
    expect(await play(s, 'a'), isNotNull);
    await settle();
    now = now.add(const Duration(hours: 1));
    w.take();
    w.current = 'bbbbbbbb';
    w.refusedScripts.addAll(['aaaaaaaa', 'bbbbbbbb']);
    expect(await play(s, 'b'), isNull);
    final l = w.take();
    expect(l.where((e) => e.startsWith('web:')), ['web:b:20001', 'web:b:20002']);
    expect(count(l, 'script:'), 1);
    expect(count(l, 'v:'), 12);
  });

  test('leftovers of a killed app are cleaned up', () async {
    for (final n in ['raw_aaaaaaaa_player_es6.vflset.1.js', 'player_00000000.js', 'player_00000000.js.tmp.1.2', 'script_meta.json.tmp.5']) {
      File('${dir.path}/$n').writeAsStringSync('x' * 1000);
    }
    final s = app();
    await settle();
    expect(await play(s, 'a'), isNotNull);
    final left = dir.listSync().map((f) => f.uri.pathSegments.last).toList()..sort();
    expect(left, hasLength(2), reason: '$left');
  });

  test('a script download that stalls half way ends, and the next try works', () async {
    // A real server and the real network stack: headers and some bytes, then silence.
    var stall = true;
    late HttpServer server;
    await HttpOverrides.runWithHttpOverrides(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        if (r.uri.path == '/iframe_api') {
          r.response.write(r's\/player\/aaaaaaaa\/x');
        } else {
          r.response.contentLength = 200;
          r.response.write('/* id:aaaaaaaa */ var a={signatureTimestamp:20001};');
          await r.response.flush();
          if (stall) return;
          r.response.write(' ' * (200 - 51));
        }
        await r.response.close();
      });
      final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 2), receiveTimeout: const Duration(seconds: 1)))
        ..interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
          o.path = 'http://127.0.0.1:${server.port}${o.uri.path}';
          h.next(o);
        }));
      final web = WebPlayer(solver: solver, directory: () async => dir, dio: dio, clock: () => now);
      await web.warmUp().timeout(const Duration(seconds: 8));
      expect(web.isReady, isFalse);
      stall = false;
      await web.warmUp().timeout(const Duration(seconds: 8));
      expect(web.isReady, isTrue, reason: 'a network problem is tried again at once');
      web.dispose();
      await server.close(force: true);
    }, _Real());
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('with a web player the dead ANDROID source is not asked; without one it still is', () async {
    final counting = _Counting();
    InnerTubeService make(WebPlayer? web) {
      final s = InnerTubeService(
        dio: Dio()..httpClientAdapter = w,
        yt: YoutubeExplode(httpClient: YoutubeHttpClient(counting)),
        playerRoutes: [PlayerRoute('ipv4', () => Dio()..httpClientAdapter = w)],
        lookupLimit: const Duration(seconds: 3),
        webPlayer: web,
      )..allowVideoFallback = true;
      addTearDown(s.dispose);
      return s;
    }

    w.webMode = 'login';
    expect(await play(make(WebPlayer(solver: solver, directory: () async => dir, dio: Dio()..httpClientAdapter = w)), 'aaaaaaaaaa1'), isNull);
    expect(counting.n, 0);
    expect(await play(make(null), 'aaaaaaaaaa1'), isNull);
    expect(counting.n, greaterThan(0));
  });

  test('the web player does not cut the time for the VISIONOS questions', () async {
    w.webMode = 'login';
    w.visionOsTakes = const Duration(milliseconds: 60);
    final s = app(limit: const Duration(milliseconds: 1500));
    await settle();
    w.take();
    expect(await play(s, 'a'), isNull);
    expect(count(w.take(), 'v:'), 12);
  });

  for (final where in ['solve', 'prepare']) {
    test('an engine run that never comes back ($where): given up for this app start, the songs go on', () async {
      final s = InnerTubeService(
        dio: Dio()..httpClientAdapter = w,
        playerRoutes: [PlayerRoute('ipv4', () => Dio()..httpClientAdapter = w)],
        lookupLimit: const Duration(seconds: 4),
        webPlayer: WebPlayer(
          solver: solver,
          directory: () async => dir,
          dio: Dio()..httpClientAdapter = w,
          engineLimit: const Duration(milliseconds: 300),
        ),
      );
      addTearDown(s.dispose);
      if (where == 'prepare') solver.prepareHangs = true;
      s.allowVideoFallback = true;
      await settle();
      solver.solveHangs = true;
      w.take();
      // The address is accepted again at the 6th question.
      w.visionOs = (song, n) => n >= 6 ? 'ok' : 'address';
      final sw = Stopwatch()..start();
      expect(await play(s, 'a'), isNotNull);
      expect(sw.elapsedMilliseconds, lessThan(1500));
      w.take();
      expect(await play(s, 'b'), isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(log(), contains('stuck'));
      w.take();
      expect(await play(s, 'c'), isNotNull);
      expect(count(w.take(), 'web:'), 0, reason: 'not asked again');
    });
  }

  test('the web question hangs: the VISIONOS questions go on after a short wait', () async {
    final s = app();
    await settle();
    w.holdWeb = Completer<void>();
    w.visionOs = (song, n) => n >= 5 ? 'ok' : 'address';
    final sw = Stopwatch()..start();
    final r = await play(s, 'a');
    expect(Uri.parse(r!.url).queryParameters['itag'], '140');
    expect(sw.elapsedMilliseconds, lessThan(5000));
    w.holdWeb!.complete();
  });

  test('while the web player works on the song, VISIONOS is asked at most once a second', () async {
    final s = app();
    await settle();
    w.holdWeb = Completer<void>();
    final playing = play(s, 'a');
    await Future<void>.delayed(const Duration(milliseconds: 5600));
    expect(count(w.asked, 'v:'), inInclusiveRange(5, 7), reason: '3 at first, a pause of 2.5 s, then one per second');
    final sw = Stopwatch()..start();
    w.holdWeb!.complete();
    expect(Uri.parse((await playing)!.url).queryParameters['itag'], '18');
    expect(sw.elapsedMilliseconds, lessThan(500));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('once the web player has failed, the remaining questions go out without a delay', () async {
    w.webMode = 'login';
    final s = app();
    await settle();
    final sw = Stopwatch()..start();
    expect(await play(s, 'a'), isNull);
    expect(sw.elapsedMilliseconds, lessThan(1000));
    expect(count(w.take(), 'v:'), 12);
  });

  test('whichever delivers first wins, and the other side stops asking', () async {
    final s = app();
    await settle();
    w.holdWeb = Completer<void>();
    w.visionOsTakes = const Duration(milliseconds: 400);
    final playing = play(s, 'a');
    await Future<void>.delayed(const Duration(milliseconds: 5400));
    expect(count(w.asked, 'v:'), greaterThan(3), reason: 'went on meanwhile');
    w.holdWeb!.complete();
    final r = await playing;
    expect(Uri.parse(r!.url).queryParameters['itag'], '18');
    final before = count(w.asked, 'v:');
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(count(w.asked, 'v:') - before, lessThanOrEqualTo(1), reason: 'only a question already on its way');
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a Piped server typed in by the user is not starved by a script on its way', () async {
    w.holdScript = Completer<void>();
    w.piped = true;
    final s = app(limit: const Duration(seconds: 4));
    final sw = Stopwatch()..start();
    final r = await s.resolveAudioStream('a', pipedInstances: const ['https://piped.test']);
    expect(Uri.parse(r!.url).queryParameters['itag'], '251');
    expect(sw.elapsedMilliseconds, lessThan(2500));
    w.holdScript!.complete();
  });

  for (final code in [403, 429]) {
    test('VISIONOS answers HTTP $code: the web player is asked', () async {
      final s = app();
      await settle();
      w.visionOsHttp = code;
      final r = await play(s, 'a');
      expect(Uri.parse(r!.url).queryParameters['itag'], '18');
    });
  }

  for (final how in ['HTTP 503', 'disk full']) {
    test('a passing problem ($how) does not ban the script', () async {
      if (how == 'HTTP 503') w.scriptErrors = 1;
      if (how == 'disk full') solver.prepareFails = 1;
      final s = app();
      expect(await play(s, 'a'), isNull);
      now = now.add(const Duration(minutes: 11));
      expect(await play(s, 'b'), isNotNull);
    });
  }

  test('a script really not understood is given another chance after a day', () async {
    solver.notUnderstood.add('aaaaaaaa');
    final s = app();
    expect(await play(s, 'a'), isNull);
    w.take();
    now = now.add(const Duration(hours: 25));
    solver.notUnderstood.clear();
    expect(await play(s, 'b'), isNotNull);
  });

  test('one failed engine run does not throw away a working script while the newest is of no use', () async {
    final s = app();
    expect(await play(s, 'a'), isNotNull);
    await settle();
    now = now.add(const Duration(days: 2));
    w.current = 'bbbbbbbb';
    solver.notUnderstood.add('bbbbbbbb');
    expect(await play(s, 'b'), isNotNull);
    await settle();
    w.take();
    solver.solveFails = 1;
    final r = await play(s, 'c');
    expect(Uri.parse(r!.url).queryParameters['n'], 'N-aaaaaaaa-rawNc');
    expect(await play(s, 'd'), isNotNull);
    expect(count(w.take(), 'script:bbbbbbbb'), 0);
  });

  test('a check time in the future counts as expired', () async {
    now = now.add(const Duration(days: 30));
    final s = app();
    expect(await play(s, 'a'), isNotNull);
    await settle();
    now = now.subtract(const Duration(days: 30));
    w.current = 'bbbbbbbb';
    w.refusedScripts.add('aaaaaaaa');
    w.take();
    final r = await play(s, 'b');
    expect(Uri.parse(r!.url).queryParameters['n'], 'N-bbbbbbbb-rawNb');
  });

  test('the daily renewal does not hold up songs that the kept script can serve', () async {
    final s = app();
    expect(await play(s, 'a'), isNotNull);
    await settle();
    now = now.add(const Duration(days: 2));
    w.current = 'bbbbbbbb';
    solver.prepareTakes = const Duration(seconds: 3);
    expect(await play(s, 'b'), isNotNull);
    await settle();
    expect(solver.running, 1, reason: 'the renewal is running');
    final sw = Stopwatch()..start();
    final r = await play(s, 'c');
    expect(Uri.parse(r!.url).queryParameters['n'], 'N-aaaaaaaa-rawNc');
    expect(sw.elapsedMilliseconds, lessThan(1000));
  });

  test('a lookup that is over starts no renewal', () async {
    final s = app(limit: const Duration(milliseconds: 700));
    expect(await play(s, 'a'), isNotNull);
    await settle();
    now = now.add(const Duration(hours: 1));
    solver.work = const Duration(milliseconds: 900);
    solver.solveThrows = true;
    w.take();
    expect(await play(s, 'b'), isNull);
    w.take();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(w.take().where((e) => e == 'iframe' || e.startsWith('script:')), isEmpty);
  });

  for (final where in ['solve', 'prepare']) {
    test('iOS froze the app during an engine run ($where): when it comes back, the web player works again', () async {
      final s = InnerTubeService(
        dio: Dio()..httpClientAdapter = w,
        playerRoutes: [PlayerRoute('ipv4', () => Dio()..httpClientAdapter = w)],
        lookupLimit: const Duration(seconds: 3),
        webPlayer: WebPlayer(
          solver: solver,
          directory: () async => dir,
          dio: Dio()..httpClientAdapter = w,
          engineLimit: const Duration(milliseconds: 200),
        ),
      );
      addTearDown(s.dispose);
      if (where == 'prepare') solver.prepareTakes = const Duration(milliseconds: 500);
      s.allowVideoFallback = true;
      if (where == 'solve') {
        await settle();
        solver.work = const Duration(milliseconds: 500);
        w.visionOs = (song, n) => n >= 6 ? 'ok' : 'address';
        expect(await play(s, 'a'), isNotNull);
        w.visionOs = null;
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(log(), contains('stuck'));
      await Future<void>.delayed(const Duration(milliseconds: 600));
      solver
        ..work = const Duration(milliseconds: 5)
        ..prepareTakes = Duration.zero;
      final r = await play(s, 'b');
      expect(r, isNotNull);
      expect(Uri.parse(r!.url).queryParameters['itag'], '18');
    });
  }

  // ---- The other side wins, or the user changes something, in the middle of a question.

  InnerTubeService make({
    bool on = true,
    WebPlayer? web,
    bool noWeb = false,
    Duration limit = const Duration(seconds: 15),
    Future<String?> Function()? load,
    Future<void> Function(String?)? save,
    YoutubeExplode? yt,
  }) {
    var connection = 0;
    final s = InnerTubeService(
      dio: Dio()..httpClientAdapter = w,
      yt: yt,
      playerRoutes: [
        PlayerRoute('ipv4', () {
          final mine = ++connection;
          return Dio(BaseOptions(extra: {'connection': mine}))..httpClientAdapter = w;
        }),
      ],
      lookupLimit: limit,
      loadPlayerVisitor: load,
      savePlayerVisitor: save,
      webPlayer: noWeb ? null : web ?? WebPlayer(solver: solver, directory: () async => dir, dio: Dio()..httpClientAdapter = w, clock: () => now),
    );
    addTearDown(s.dispose);
    if (on) s.allowVideoFallback = true;
    return s;
  }

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 1000 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ok(), isTrue);
  }

  test('the web player wins just before VISIONOS delivers: the good visitor id is kept all the same', () async {
    String? saved = 'old';
    final s = make(load: () async => saved, save: (v) async => saved = v);
    await settle();
    expect(await play(s, 'a'), isNotNull); // from now on the web player is asked after one question
    w.take();
    w.holdWeb = Completer<void>();
    w.visionOs = (song, n) => song == 'b' && n == 1 ? 'cut' : 'ok';
    w.audioFileTakes = const Duration(milliseconds: 500);
    final playing = play(s, 'b');
    await until(() => count(w.asked, 'v:b') == 2);
    final good = w.ids.last;
    w.holdWeb!.complete();
    expect(Uri.parse((await playing)!.url).queryParameters['itag'], '18');
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(saved, good);
    w.audioFileTakes = Duration.zero;
    w.take();
    final next = await play(s, 'c');
    expect(Uri.parse(next!.url).queryParameters['itag'], '140');
    expect(count(w.take(), 'v:'), 1);
    expect(w.ids.last, good);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a refusal that arrives after the web player has won still renews the connection', () async {
    final s = make();
    await settle();
    expect(await play(s, 'a'), isNotNull);
    w.holdWeb = Completer<void>();
    w.slowSongs['b'] = const Duration(milliseconds: 300);
    final playing = play(s, 'b');
    await until(() => count(w.asked, 'v:b') == 1);
    final before = w.connections.length;
    await until(() => w.connections.length > before); // the second question is on its way
    final used = w.connections.last;
    w.holdWeb!.complete();
    expect(await playing, isNotNull);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    w.visionOs = (song, n) => 'ok';
    expect(await play(s, 'c'), isNotNull);
    expect(w.connections.last, isNot(used));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('an earlier-song check cut short by the web player says nothing about the visitor id', () async {
    final s = make(load: () async => 'old', save: (_) async {});
    await settle();
    w.visionOs = (song, n) => song == 'proven' ? 'ok' : song == 'x' || song == 'a' && n == 1 ? 'address' : 'cut';
    expect(await play(s, 'proven'), isNotNull);
    expect(await play(s, 'x'), isNotNull); // the web player; from now on it is asked after one question
    w.holdWeb = Completer<void>();
    w.slowSongs['proven'] = const Duration(milliseconds: 400);
    w.connections.clear();
    w.asked.clear();
    final playing = play(s, 'a');
    await until(() => w.connections.length == 3); // one refusal, one cut-off file, then the check
    expect(count(w.asked, 'v:a'), 2);
    w.holdWeb!.complete();
    expect(Uri.parse((await playing)!.url).queryParameters['itag'], '18');
    await Future<void>.delayed(const Duration(milliseconds: 600));
    w.webMode = 'unplayable';
    w.take();
    expect(await play(s, 'broken'), isNull);
    expect(s.lookupFailureFor('broken'), StreamFailure.unavailable);
    expect(count(w.take(), 'v:'), 2);
  }, timeout: const Timeout(Duration(seconds: 30)));

  for (final how in ['unavailable', 'down']) {
    test('a verdict that is not a refusal ($how) is not held back by a script on its way', () async {
      w.holdScript = Completer<void>();
      w.visionOs = (song, n) => n <= 3 ? 'address' : how;
      final s = make();
      final sw = Stopwatch()..start();
      expect(await play(s, 'a'), isNull);
      expect(sw.elapsedMilliseconds, lessThan(1000));
      expect(s.lookupFailureFor('a'), how == 'down' ? StreamFailure.noConnection : StreamFailure.unavailable);
      w.holdScript!.complete();
    }, timeout: const Timeout(Duration(seconds: 30)));
  }

  test('switched off during a lookup: no script, no video file any more', () async {
    w.scriptDown = true;
    final s = make();
    await settle();
    w.scriptDown = false;
    w.take();
    w.visionOsTakes = const Duration(milliseconds: 60);
    final playing = play(s, 'a');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    s.allowVideoFallback = false;
    expect(await playing, isNull);
    await settle();
    expect(w.take().where((e) => !e.startsWith('v:')), isEmpty);
  });

  test('the same without a web player: ANDROID is not asked', () async {
    final counting = _Counting();
    final s = make(noWeb: true, yt: YoutubeExplode(httpClient: YoutubeHttpClient(counting)));
    w.visionOsTakes = const Duration(milliseconds: 30);
    final playing = play(s, 'aaaaaaaaaa1');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    s.allowVideoFallback = false;
    expect(await playing, isNull);
    expect(counting.n, 0);
  });

  test('the look-ahead does not replace an audio-only address by the video file', () async {
    final s = make();
    await settle();
    w.holdWeb = Completer<void>();
    final ahead = s.preResolve('a', pipedInstances: const []);
    await until(() => count(w.asked, 'web:a') == 1);
    w.visionOs = (song, n) => 'ok';
    expect(Uri.parse((await play(s, 'a'))!.url).queryParameters['itag'], '140');
    w.holdWeb!.complete();
    await ahead;
    await settle();
    w.take();
    expect(Uri.parse((await play(s, 'a'))!.url).queryParameters['itag'], '140');
    expect(w.take(), isEmpty);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a slow save of the visitor id does not delay the song', () async {
    final s = make(save: (_) => Future<void>.delayed(const Duration(milliseconds: 800)));
    w.visionOs = (song, n) => 'ok';
    final sw = Stopwatch()..start();
    expect(await play(s, 'a'), isNotNull);
    expect(sw.elapsedMilliseconds, lessThan(700));
  });

  test('the kept script is damaged and YouTube no longer has it: the newest one is taken', () async {
    final s = make();
    expect(await play(s, 'a'), isNotNull);
    await settle();
    now = now.add(const Duration(hours: 2));
    for (final f in dir.listSync().whereType<File>()) {
      if (!f.path.endsWith('.json')) f.deleteSync();
    }
    w.goneScripts.add('aaaaaaaa');
    w.current = 'bbbbbbbb';
    await play(s, 'b');
    await settle();
    final r = await play(s, 'c');
    expect(r, isNotNull);
    expect(Uri.parse(r!.url).queryParameters['n'], 'N-bbbbbbbb-rawNc');
  });

  test('setting off: a question that fails after the time limit still marks its route', () async {
    // IPv4 has delivered and then goes deaf, IPv6 has become usable.
    var deaf = false, six = false;
    final asked = <String>[];
    HttpClientAdapter route(String name) => _Net((o) async {
          asked.add('$name:${(o.data as Map)['videoId']}');
          if (name == 'ipv6' && !six) throw DioException.connectionError(requestOptions: o, reason: 'unreachable');
          if (name == 'ipv4' && deaf) {
            await Future<void>.delayed(const Duration(milliseconds: 600));
            throw DioException.connectionTimeout(timeout: const Duration(milliseconds: 600), requestOptions: o);
          }
          return w._json({
            'responseContext': {'visitorData': 'kept'},
            'playabilityStatus': {'status': 'OK'},
            'streamingData': {
              'adaptiveFormats': [
                {'itag': 140, 'mimeType': 'audio/mp4', 'bitrate': 129000, 'contentLength': '1000000', 'url': 'https://r1.googlevideo.test/a?itag=140&how=ok&clen=1000000'},
              ],
            },
          });
        });
    final s = InnerTubeService(
      dio: Dio()..httpClientAdapter = w,
      playerRoutes: [
        PlayerRoute('ipv6', () => Dio()..httpClientAdapter = route('ipv6')),
        PlayerRoute('ipv4', () => Dio()..httpClientAdapter = route('ipv4')),
      ],
      lookupLimit: const Duration(milliseconds: 300),
      loadPlayerVisitor: () async => 'kept',
    );
    addTearDown(s.dispose);
    expect(await play(s, 'one'), isNotNull);
    deaf = true;
    six = true;
    expect(await play(s, 'two'), isNull);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(log(), contains(RegExp('vid=two .*fail=unreachable')));
    asked.clear();
    final sw = Stopwatch()..start();
    expect(await play(s, 'three'), isNotNull);
    expect(sw.elapsedMilliseconds, lessThan(500));
    expect(asked, ['ipv6:three']);
  });
}

class _Net implements HttpClientAdapter {
  _Net(this.answer);
  final Future<ResponseBody> Function(RequestOptions o) answer;
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? b, Future<void>? c) => answer(o);
  @override
  void close({bool force = false}) {}
}

class _Counting extends http.BaseClient {
  int n = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    n++;
    return http.StreamedResponse(Stream.value(const <int>[]), 403);
  }
}

class _Real extends HttpOverrides {}
