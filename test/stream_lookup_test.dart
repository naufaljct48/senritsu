import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/core/app_log.dart';
import 'package:senritsu/core/constants/app_constants.dart';
import 'package:senritsu/data/services/innertube_service.dart';
import 'package:senritsu/data/services/local_stream_proxy.dart';
import 'package:senritsu/data/services/player_route.dart';
import 'package:senritsu/data/services/player_script.dart';
import 'package:senritsu/data/services/web_player.dart';
import 'package:senritsu/data/storage/local_storage.dart';
import 'package:senritsu/state/player_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CapturedRequest {
  final RequestOptions options;
  final Map<String, dynamic>? body;

  _CapturedRequest(this.options, this.body);

  bool get isPlayer => options.uri.path.contains('/youtubei/v1/player');
  String? get visitorHeader => options.headers['X-Goog-Visitor-Id'] as String?;
  String? get visitorBody =>
      (body?['context'] as Map?)?['client']?['visitorData'] as String?;
  String? get rangeHeader => options.headers['Range'] as String?;
}

class _FakeYouTubeAdapter implements HttpClientAdapter {
  final List<_CapturedRequest> requests = [];
  final Future<ResponseBody> Function(_CapturedRequest req) handler;

  _FakeYouTubeAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    Map<String, dynamic>? body;
    if (options.data is Map<String, dynamic>) {
      body = options.data as Map<String, dynamic>;
    }
    final captured = _CapturedRequest(options, body);
    requests.add(captured);
    return handler(captured);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(
  Map<String, dynamic> data, {
  int statusCode = 200,
}) =>
    ResponseBody.fromString(
      jsonEncode(data),
      statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );

ResponseBody _rangeResponse(
  _CapturedRequest req, {
  required int totalLength,
  required bool allowTail,
}) {
  final range = req.rangeHeader ?? '';
  final match = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range);
  final start = match == null ? 0 : int.parse(match.group(1)!);
  final end = match == null ? 1023 : int.parse(match.group(2)!);
  if (start > 0 && !allowTail) {
    return ResponseBody.fromString('Forbidden', 403);
  }
  final len = end - start + 1;
  return ResponseBody.fromBytes(
    Uint8List(len),
    206,
    headers: {
      Headers.contentTypeHeader: ['audio/mp4'],
      'content-range': ['bytes $start-$end/$totalLength'],
    },
  );
}

Map<String, dynamic> _okPlayerJson({
  required String visitorData,
  required List<Map<String, dynamic>> formats,
}) =>
    {
      'responseContext': {'visitorData': visitorData},
      'playabilityStatus': {'status': 'OK'},
      'streamingData': {'adaptiveFormats': formats},
    };

Map<String, dynamic> _statusPlayerJson({
  String? visitorData,
  required String status,
  String? reason,
}) =>
    {
      if (visitorData != null)
        'responseContext': {'visitorData': visitorData},
      'playabilityStatus': {
        'status': status,
        'reason': ?reason,
      },
    };

List<Map<String, dynamic>> _twoAudioFormats(String tag) => [
      {
        'itag': 140,
        'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
        'bitrate': 129000,
        'contentLength': '3000000',
        'url': 'https://stream.example.test/$tag/140?clen=3000000',
      },
      {
        'itag': 251,
        'mimeType': 'audio/webm; codecs="opus"',
        'bitrate': 135000,
        'contentLength': '3000000',
        'url': 'https://stream.example.test/$tag/251?clen=3000000',
      },
    ];

Dio _dioFor(_FakeYouTubeAdapter adapter) =>
    Dio()..httpClientAdapter = adapter;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LocalStorage visitor id and Piped defaults', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('player visitor id round-trips, null removes key, separate from YT Music id',
        () async {
      final storage = LocalStorage();
      await storage.setYtMusicAuth(
        cookie: 'SAPISID=abc',
        visitorData: 'ytm-session-visitor',
      );
      expect(await storage.getPlayerVisitorData(), isNull);

      await storage.setPlayerVisitorData('player-visitor-1');
      expect(await storage.getPlayerVisitorData(), 'player-visitor-1');
      expect(await storage.getYtMusicVisitorData(), 'ytm-session-visitor');

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('player_visitor_data'), 'player-visitor-1');

      await storage.setPlayerVisitorData(null);
      expect(await storage.getPlayerVisitorData(), isNull);
      expect(prefs.containsKey('player_visitor_data'), isFalse);
      expect(await storage.getYtMusicVisitorData(), 'ytm-session-visitor');
    });

    test('default Piped list is empty, legacy 3-server default is dropped, custom list kept',
        () async {
      expect(AppConstants.defaultPipedInstances, isEmpty);

      final storage = LocalStorage();
      expect(await storage.getPipedInstances(), isEmpty);

      SharedPreferences.setMockInitialValues({
        'piped_instances': [
          'https://pipedapi.kavin.rocks',
          'https://pipedapi.adminforge.de',
          'https://api.piped.private.coffee',
        ],
      });
      expect(await LocalStorage().getPipedInstances(), isEmpty);

      SharedPreferences.setMockInitialValues({
        'piped_instances': ['https://piped.custom.example'],
      });
      expect(
        await LocalStorage().getPipedInstances(),
        ['https://piped.custom.example'],
      );
    });
  });

  group('InnerTubeService VISIONOS visitor rotation and limits', () {
    setUp(() async {
      await appLog.clear();
    });

    test('refused id rotates to a good new id and never logs the visitor id',
        () async {
      var mintCount = 0;
      final adapter = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          final vd = req.visitorHeader;
          if (vd == null) {
            mintCount++;
            final fresh = mintCount == 1
                ? 'SECRET_BAD_VISITOR_1'
                : 'SECRET_GOOD_VISITOR_2';
            return _jsonResponse(_statusPlayerJson(
              visitorData: fresh,
              status: 'LOGIN_REQUIRED',
              reason: "Sign in to confirm you're not a bot. ${'x' * 120}",
            ));
          }
          if (vd == 'SECRET_BAD_VISITOR_1') {
            return _jsonResponse(_statusPlayerJson(
              visitorData: vd,
              status: 'LOGIN_REQUIRED',
              reason: "Sign in to confirm you're not a bot. ${'x' * 120}",
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: vd,
            formats: _twoAudioFormats('good'),
          ));
        }
        return _rangeResponse(req, totalLength: 3000000, allowTail: true);
      });

      final saved = <String?>[];
      final service = InnerTubeService(
        dio: _dioFor(adapter),
        savePlayerVisitor: (v) async => saved.add(v),
      );

      final stream = await service.resolveAudioStream('vid1');
      expect(stream, isNotNull);
      expect(stream!.url, contains('/good/140'));
      expect(service.lookupFailureFor('vid1'), isNull);
      expect(saved, ['SECRET_GOOD_VISITOR_2']);

      final resolveLogs = appLog.entries
          .where((e) => e.tag == 'resolve')
          .map((e) => e.message)
          .toList();
      expect(
        resolveLogs.any((m) =>
            m.contains('attempt=1/12') &&
            m.contains('net=default') &&
            m.contains('id=new') &&
            m.contains('fail=address') &&
            m.contains('LOGIN_REQUIRED')),
        isTrue,
      );
      expect(
        resolveLogs.any((m) =>
            m.contains('attempt=4/12') && m.contains('id=new') && m.contains('ok')),
        isTrue,
      );
      for (final line in resolveLogs) {
        expect(line, isNot(contains('SECRET_BAD_VISITOR_1')));
        expect(line, isNot(contains('SECRET_GOOD_VISITOR_2')));
        // Long reason must be truncated to 80 chars.
        expect(line, isNot(contains('x' * 81)));
      }
    });

    test('cut-off stream skips remaining candidates and rotates to a good id',
        () async {
      var mintCount = 0;
      final adapter = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          final vd = req.visitorHeader;
          if (vd == null) {
            mintCount++;
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'v$mintCount',
              status: 'LOGIN_REQUIRED',
              reason: 'Sign in',
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: vd,
            formats: _twoAudioFormats(vd),
          ));
        }
        final isGood = req.options.uri.path.contains('/v2/');
        return _rangeResponse(req, totalLength: 3000000, allowTail: isGood);
      });

      final service = InnerTubeService(dio: _dioFor(adapter));
      final stream = await service.resolveAudioStream('vidCut');
      expect(stream, isNotNull);
      expect(stream!.url, contains('/v2/140'));

      // On v1, itag 140 probed as 1 so itag 251 must NOT be probed.
      final v1Probes = adapter.requests
          .where((r) => !r.isPlayer && r.options.uri.path.contains('/v1/'))
          .toList();
      expect(v1Probes.every((r) => r.options.uri.path.contains('/140')), isTrue);
    });

    test('good id is saved and reused with a single player request by a new service',
        () async {
      String? persisted;
      var saveCalls = 0;
      var loadCalls = 0;

      final adapter1 = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          final vd = req.visitorHeader;
          if (vd == null) {
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'vGoodSaved',
              status: 'LOGIN_REQUIRED',
              reason: 'Sign in',
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: vd,
            formats: _twoAudioFormats('ok'),
          ));
        }
        return _rangeResponse(req, totalLength: 3000000, allowTail: true);
      });

      final s1 = InnerTubeService(
        dio: _dioFor(adapter1),
        loadPlayerVisitor: () async {
          loadCalls++;
          return persisted;
        },
        savePlayerVisitor: (v) async {
          saveCalls++;
          persisted = v;
        },
      );
      expect(await s1.resolveAudioStream('vidA'), isNotNull);
      expect(persisted, 'vGoodSaved');
      expect(saveCalls, 1);
      expect(loadCalls, 1);

      // New service instance loads lazily once and sends only 1 player request.
      final adapter2 = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          expect(req.visitorHeader, 'vGoodSaved');
          expect(req.visitorBody, 'vGoodSaved');
          return _jsonResponse(_okPlayerJson(
            visitorData: 'vGoodSaved',
            formats: _twoAudioFormats('reused'),
          ));
        }
        return _rangeResponse(req, totalLength: 3000000, allowTail: true);
      });

      final s2 = InnerTubeService(
        dio: _dioFor(adapter2),
        loadPlayerVisitor: () async {
          loadCalls++;
          return persisted;
        },
        savePlayerVisitor: (v) async {
          saveCalls++;
          persisted = v;
        },
      );
      expect(loadCalls, 1, reason: 'must load lazily on first lookup');
      expect(await s2.resolveAudioStream('vidB'), isNotNull);
      expect(loadCalls, 2);
      // Same id succeeded -> savePlayerVisitor must not be called again.
      expect(saveCalls, 1);
      expect(adapter2.requests.where((r) => r.isPlayer), hasLength(1));

      // Second lookup on s2 does not reload from storage.
      expect(await s2.resolveAudioStream('vidC'), isNotNull);
      expect(loadCalls, 2);
    });

    test('saved but refused id is replaced (never deleted); callback errors do not break lookup',
        () async {
      final saveHistory = <String?>[];
      final adapter = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          final vd = req.visitorHeader;
          if (vd == 'vStale') {
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'vStale',
              status: 'OK',
            ));
          }
          if (vd == null) {
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'vFreshGood',
              status: 'LOGIN_REQUIRED',
              reason: 'Sign in',
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: vd,
            formats: _twoAudioFormats('fresh'),
          ));
        }
        return _rangeResponse(req, totalLength: 3000000, allowTail: true);
      });

      final service = InnerTubeService(
        dio: _dioFor(adapter),
        loadPlayerVisitor: () async => 'vStale',
        savePlayerVisitor: (v) async {
          saveHistory.add(v);
        },
      );

      final stream = await service.resolveAudioStream('vidReplace');
      expect(stream, isNotNull);
      // Kept id is replaced once a new id works, never cleared with null.
      expect(saveHistory, ['vFreshGood']);
      // Kept id used exactly 1 player request before rotating to new id (2 reqs).
      expect(
        adapter.requests
            .where((r) => r.isPlayer && r.visitorHeader == 'vStale'),
        hasLength(1),
      );

      // Callback errors must never break a lookup.
      final faultyService = InnerTubeService(
        dio: _dioFor(adapter),
        loadPlayerVisitor: () async => throw StateError('disk read failed'),
        savePlayerVisitor: (_) async => throw StateError('disk write failed'),
      );
      expect(await faultyService.resolveAudioStream('vidFaulty'), isNotNull);
    });

    test('unavailable song (UNPLAYABLE, age-restricted, private) does not rotate',
        () async {
      for (final (status, reason) in const [
        ('UNPLAYABLE', 'Video unavailable'),
        ('LOGIN_REQUIRED', 'Sign in to confirm your age'),
        ('LOGIN_REQUIRED', 'This video is private'),
      ]) {
        final adapter = _FakeYouTubeAdapter((req) async {
          final vd = req.visitorHeader;
          if (vd == null) {
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'v1',
              status: 'LOGIN_REQUIRED',
              reason: "Sign in to confirm you're not a bot",
            ));
          }
          return _jsonResponse(_statusPlayerJson(
            visitorData: vd,
            status: status,
            reason: reason,
          ));
        });

        final service = InnerTubeService(dio: _dioFor(adapter));
        expect(await service.resolveAudioStream('vidUnavail'), isNull);
        expect(service.lookupFailureFor('vidUnavail'), StreamFailure.unavailable);
        // Only one id tried: initial blank + repeat with v1 = 2 player requests.
        expect(adapter.requests.where((r) => r.isPlayer), hasLength(2));
      }
    });

    test('no connection and HTTP error do not rotate and map failure reasons',
        () async {
      final offlineAdapter = _FakeYouTubeAdapter((req) async {
        throw DioException(
          requestOptions: req.options,
          type: DioExceptionType.connectionError,
        );
      });
      final offlineService = InnerTubeService(dio: _dioFor(offlineAdapter));
      expect(await offlineService.resolveAudioStream('vidOff'), isNull);
      expect(
        offlineService.lookupFailureFor('vidOff'),
        StreamFailure.noConnection,
      );
      expect(offlineAdapter.requests.where((r) => r.isPlayer), hasLength(1));

      final httpErrAdapter = _FakeYouTubeAdapter((req) async {
        throw DioException(
          requestOptions: req.options,
          type: DioExceptionType.badResponse,
          response: Response<dynamic>(
            requestOptions: req.options,
            statusCode: 429,
          ),
        );
      });
      final httpErrService = InnerTubeService(dio: _dioFor(httpErrAdapter));
      expect(await httpErrService.resolveAudioStream('vid429'), isNull);
      expect(httpErrService.lookupFailureFor('vid429'), StreamFailure.refused);
      expect(httpErrAdapter.requests.where((r) => r.isPlayer), hasLength(1));
    });

    test('all ids refused stops after at most 12 questions (play) and probes every candidate on last question',
        () async {
      var mintCount = 0;
      final adapter = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          final vd = req.visitorHeader;
          if (vd == null) {
            mintCount++;
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'v$mintCount',
              status: 'LOGIN_REQUIRED',
              reason: 'Sign in',
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: vd,
            formats: _twoAudioFormats(vd),
          ));
        }
        return _rangeResponse(req, totalLength: 3000000, allowTail: false);
      });

      final service = InnerTubeService(dio: _dioFor(adapter));
      expect(await service.resolveAudioStream('vidAllBad'), isNull);
      expect(service.lookupFailureFor('vidAllBad'), StreamFailure.refused);
      expect(mintCount, 12);

      // Attempts 1..11 skip 251 after 140 probes as 1; attempt 12 probes both.
      final attempt11Probes = adapter.requests
          .where((r) => !r.isPlayer && r.options.uri.path.contains('/v11/'))
          .toList();
      expect(
        attempt11Probes.any((r) => r.options.uri.path.contains('/251')),
        isFalse,
      );
      final attempt12Probes = adapter.requests
          .where((r) => !r.isPlayer && r.options.uri.path.contains('/v12/'))
          .toList();
      expect(
        attempt12Probes.any((r) => r.options.uri.path.contains('/251')),
        isTrue,
      );

      final doneLine = appLog.entries
          .where((e) => e.tag == 'resolve' && e.message.startsWith('done '))
          .last
          .message;
      expect(doneLine, contains('ok=false'));
      expect(doneLine, contains('reason=refused'));
    });

    test('hanging request ends within lookupLimit with timedOut and starts no further requests',
        () async {
      final gate = Completer<void>();
      final adapter = _FakeYouTubeAdapter((req) async {
        await gate.future;
        return _jsonResponse(_statusPlayerJson(
          visitorData: 'vLate',
          status: 'LOGIN_REQUIRED',
          reason: 'Sign in',
        ));
      });

      final service = InnerTubeService(
        dio: _dioFor(adapter),
        lookupLimit: const Duration(milliseconds: 60),
      );
      final sw = Stopwatch()..start();
      final res = await service.resolveAudioStream('vidHang');
      sw.stop();

      expect(res, isNull);
      expect(sw.elapsedMilliseconds, lessThan(400));
      expect(service.lookupFailureFor('vidHang'), StreamFailure.timedOut);
      final countAtLimit = adapter.requests.length;
      expect(countAtLimit, 1);

      // Even after the hanging request finally answers, no new request starts.
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(adapter.requests.length, countAtLimit);
    });

    test('limit hit after at least one refusal reports refused', () async {
      var mintCount = 0;
      final hangSecond = Completer<void>();
      final adapter = _FakeYouTubeAdapter((req) async {
        final vd = req.visitorHeader;
        if (vd == null) {
          mintCount++;
          if (mintCount == 2) {
            await hangSecond.future;
          }
          return _jsonResponse(_statusPlayerJson(
            visitorData: 'v$mintCount',
            status: 'LOGIN_REQUIRED',
            reason: 'Sign in',
          ));
        }
        return _jsonResponse(_statusPlayerJson(
          visitorData: vd,
          status: 'LOGIN_REQUIRED',
          reason: "Sign in to confirm you're not a bot",
        ));
      });

      final service = InnerTubeService(
        dio: _dioFor(adapter),
        lookupLimit: const Duration(milliseconds: 80),
      );
      expect(await service.resolveAudioStream('vidRefuseThenHang'), isNull);
      expect(
        service.lookupFailureFor('vidRefuseThenHang'),
        StreamFailure.refused,
      );
      hangSecond.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });

    test('two parallel lookups do not discard each other good id and reuse it',
        () async {
      final bStaleEntered = Completer<void>();
      final allowBStaleFinish = Completer<void>();
      var newMints = 0;

      final adapter = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          final videoId = req.body?['videoId'] as String?;
          final vd = req.visitorHeader;
          if (vd == 'vStale') {
            if (videoId == 'vidB') {
              bStaleEntered.complete();
              await allowBStaleFinish.future;
            }
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'vStale',
              status: 'OK',
            ));
          }
          if (vd == null) {
            newMints++;
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'vGood$newMints',
              status: 'LOGIN_REQUIRED',
              reason: 'Sign in',
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: vd,
            formats: _twoAudioFormats(vd),
          ));
        }
        return _rangeResponse(req, totalLength: 3000000, allowTail: true);
      });

      final saved = <String?>[];
      final service = InnerTubeService(
        dio: _dioFor(adapter),
        loadPlayerVisitor: () async => 'vStale',
        savePlayerVisitor: (v) async => saved.add(v),
      );

      final futB = service.resolveAudioStream('vidB');
      await bStaleEntered.future;
      // Lookup A sees vStale refused, mints vGood1, succeeds and saves it.
      final resA = await service.resolveAudioStream('vidA');
      expect(resA, isNotNull);
      expect(newMints, 1);

      // Now Lookup B's stale vStale refusal arrives: must NOT wipe vGood1,
      // and must try vGood1 next instead of minting a second new id.
      allowBStaleFinish.complete();
      final resB = await futB;
      expect(resB, isNotNull);
      expect(resB!.url, contains('/vGood1/'));
      expect(newMints, 1);
      expect(saved.last, 'vGood1');
    });

    test('status OK with no formats rotates as refused', () async {
      var mintCount = 0;
      final adapter = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          final vd = req.visitorHeader;
          if (vd == null) {
            mintCount++;
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'v$mintCount',
              status: 'OK',
            ));
          }
          if (vd == 'v1') {
            return _jsonResponse(_statusPlayerJson(
              visitorData: vd,
              status: 'OK',
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: vd,
            formats: _twoAudioFormats('ok2'),
          ));
        }
        return _rangeResponse(req, totalLength: 3000000, allowTail: true);
      });

      final service = InnerTubeService(dio: _dioFor(adapter));
      final stream = await service.resolveAudioStream('vidOkEmpty');
      expect(stream, isNotNull);
      expect(mintCount, 2);
    });

    test('preResolve finishes within lookupLimit and late probe result still caches',
        () async {
      final finishProbe = Completer<void>();
      final adapter = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          return _jsonResponse(_okPlayerJson(
            visitorData: 'vSlowProbe',
            formats: _twoAudioFormats('late'),
          ));
        }
        await finishProbe.future;
        return _rangeResponse(req, totalLength: 3000000, allowTail: true);
      });

      final service = InnerTubeService(
        dio: _dioFor(adapter),
        loadPlayerVisitor: () async => 'vSlowProbe',
        lookupLimit: const Duration(milliseconds: 60),
      );

      final sw = Stopwatch()..start();
      await service.preResolve('vidLate');
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(400));
      expect(service.lookupFailureFor('vidLate'), StreamFailure.timedOut);

      // Let the already in-flight head+tail probes finish late.
      finishProbe.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final reqsAfterLate = adapter.requests.length;

      // Late result landed in URL cache -> next resolve hits cache with 0 requests.
      final cached = await service.resolveAudioStream('vidLate');
      expect(cached, isNotNull);
      expect(cached!.url, contains('/late/140'));
      expect(adapter.requests.length, reqsAfterLate);
    });

    test('F3: network error during parallel probe keeps saved id and reports noConnection without unhandled error',
        () async {
      String? disk = 'vGood';
      final adapter = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          return _jsonResponse(_okPlayerJson(
            visitorData: 'vGood',
            formats: _twoAudioFormats('netdrop'),
          ));
        }
        throw DioException.connectionError(
          requestOptions: req.options,
          reason: 'reset',
          error: const SocketException('Network is unreachable'),
        );
      });

      final service = InnerTubeService(
        dio: _dioFor(adapter),
        loadPlayerVisitor: () async => disk,
        savePlayerVisitor: (v) async => disk = v,
      );

      Object? uncaught;
      await runZonedGuarded(() async {
        expect(await service.resolveAudioStream('vidDrop'), isNull);
      }, (e, _) => uncaught = e);

      expect(uncaught, isNull);
      expect(service.lookupFailureFor('vidDrop'), StreamFailure.noConnection);
      expect(disk, 'vGood');
      // Only 1 player request (no rotation on network trouble).
      expect(adapter.requests.where((r) => r.isPlayer), hasLength(1));
    });

    test('F3: saved id HTTP 4xx and rate-limit text rotate and replace disk id',
        () async {
      for (final mode in ['http403', 'rateLimit']) {
        String? disk = 'vOld';
        final adapter = _FakeYouTubeAdapter((req) async {
          if (req.isPlayer) {
            final vd = req.visitorHeader;
            if (vd == 'vOld') {
              if (mode == 'http403') {
                return _jsonResponse({'error': {'code': 403}}, statusCode: 403);
              }
              return _jsonResponse(_statusPlayerJson(
                visitorData: 'vOld',
                status: 'UNPLAYABLE',
                reason: "This content isn't available, try again later.",
              ));
            }
            if (vd == null) {
              return _jsonResponse(_statusPlayerJson(
                visitorData: 'vReplaced',
                status: 'LOGIN_REQUIRED',
                reason: 'Sign in',
              ));
            }
            return _jsonResponse(_okPlayerJson(
              visitorData: vd,
              formats: _twoAudioFormats('ok'),
            ));
          }
          return _rangeResponse(req, totalLength: 3000000, allowTail: true);
        });

        final service = InnerTubeService(
          dio: _dioFor(adapter),
          loadPlayerVisitor: () async => disk,
          savePlayerVisitor: (v) async => disk = v,
        );

        expect(await service.resolveAudioStream('song_$mode'), isNotNull);
        expect(disk, 'vReplaced');
      }
    });

    test('F3: proven kept id checks earlier song on refusal and marks bad song unavailable without rotating',
        () async {
      String? disk = 'vGood';
      final adapter = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          final vid = req.body?['videoId'] as String?;
          final vd = req.visitorHeader;
          if (vd == 'vGood') {
            return _jsonResponse(_okPlayerJson(
              visitorData: 'vGood',
              formats: _twoAudioFormats(vid ?? 'x'),
            ));
          }
          return _jsonResponse(_statusPlayerJson(
            visitorData: vd ?? 'vNew',
            status: 'LOGIN_REQUIRED',
            reason: 'Sign in',
          ));
        }
        final isBad = req.options.uri.path.contains('/badSong/');
        return _rangeResponse(req, totalLength: 3000000, allowTail: !isBad);
      });

      final service = InnerTubeService(
        dio: _dioFor(adapter),
        loadPlayerVisitor: () async => disk,
        savePlayerVisitor: (v) async => disk = v,
      );

      // Prove vGood on fine1.
      expect(await service.resolveAudioStream('fine1'), isNotNull);
      final before = adapter.requests.where((r) => r.isPlayer).length;

      // badSong is cut off -> checks fine1 -> fine1 still works -> unavailable, 0 new ids!
      expect(await service.resolveAudioStream('badSong'), isNull);
      expect(service.lookupFailureFor('badSong'), StreamFailure.unavailable);
      expect(disk, 'vGood');
      // Only 2 player requests: badSong + check of fine1.
      expect(adapter.requests.where((r) => r.isPlayer).length - before, 2);
      expect(
        appLog.entries
            .any((e) => e.tag == 'resolve' && e.message.contains('check vid=fine1')),
        isTrue,
      );
      // Next song still uses vGood seamlessly.
      expect(await service.resolveAudioStream('fine2'), isNotNull);
    });

    test('F3: un-proven disk id saying unavailable asks one new id for a second opinion',
        () async {
      // Case A: new id succeeds -> replaces disk id.
      String? diskA = 'vDisk';
      final adapterA = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          final vd = req.visitorHeader;
          if (vd == 'vDisk') {
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'vDisk',
              status: 'UNPLAYABLE',
              reason: 'Video unavailable',
            ));
          }
          if (vd == null) {
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'vOpinion',
              status: 'LOGIN_REQUIRED',
              reason: 'Sign in',
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: vd,
            formats: _twoAudioFormats('ok'),
          ));
        }
        return _rangeResponse(req, totalLength: 3000000, allowTail: true);
      });
      final serviceA = InnerTubeService(
        dio: _dioFor(adapterA),
        loadPlayerVisitor: () async => diskA,
        savePlayerVisitor: (v) async => diskA = v,
      );
      expect(await serviceA.resolveAudioStream('vidA'), isNotNull);
      expect(diskA, 'vOpinion');

      // Case B: new id also says unavailable / refused -> stops with unavailable after 1 new id.
      String? diskB = 'vDisk';
      var mintsB = 0;
      final adapterB = _FakeYouTubeAdapter((req) async {
        final vd = req.visitorHeader;
        if (vd == null) {
          mintsB++;
          return _jsonResponse(_statusPlayerJson(
            visitorData: 'vNew$mintsB',
            status: 'LOGIN_REQUIRED',
            reason: 'Sign in',
          ));
        }
        return _jsonResponse(_statusPlayerJson(
          visitorData: vd,
          status: 'UNPLAYABLE',
          reason: 'Video unavailable',
        ));
      });
      final serviceB = InnerTubeService(
        dio: _dioFor(adapterB),
        loadPlayerVisitor: () async => diskB,
        savePlayerVisitor: (v) async => diskB = v,
      );
      expect(await serviceB.resolveAudioStream('vidB'), isNull);
      expect(serviceB.lookupFailureFor('vidB'), StreamFailure.unavailable);
      expect(mintsB, 1);
      expect(diskB, 'vDisk');
    });

    test('F4: known unavailable verdict survives a hanging Piped server',
        () async {
      final hangPiped = Completer<void>();
      final adapter = _FakeYouTubeAdapter((req) async {
        if (req.options.uri.host == 'dead.piped.test') {
          await hangPiped.future;
          return _jsonResponse({});
        }
        if (req.visitorHeader == null) {
          return _jsonResponse(_statusPlayerJson(
            visitorData: 'v1',
            status: 'LOGIN_REQUIRED',
            reason: 'Sign in',
          ));
        }
        return _jsonResponse(_statusPlayerJson(
          visitorData: req.visitorHeader,
          status: 'ERROR',
          reason: 'Video unavailable',
        ));
      });

      final service = InnerTubeService(
        dio: _dioFor(adapter),
        lookupLimit: const Duration(milliseconds: 120),
      );
      expect(
        await service.resolveAudioStream(
          'vidGone',
          pipedInstances: const ['https://dead.piped.test'],
        ),
        isNull,
      );
      expect(service.lookupFailureFor('vidGone'), StreamFailure.unavailable);
      hangPiped.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });

    test('F4: id rotation leaves time for a working Piped server after 2/3 of lookupLimit',
        () async {
      var mints = 0;
      final adapter = _FakeYouTubeAdapter((req) async {
        await Future<void>.delayed(const Duration(milliseconds: 35));
        if (req.options.uri.path.startsWith('/streams/')) {
          return _jsonResponse({
            'audioStreams': [
              {
                'url': 'https://piped.ok.test/audio/1?clen=3000000',
                'bitrate': 128000,
                'itag': 140,
              },
            ],
          });
        }
        if (req.isPlayer) {
          if (req.visitorHeader == null) {
            mints++;
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'v$mints',
              status: 'LOGIN_REQUIRED',
              reason: 'Sign in',
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: req.visitorHeader!,
            formats: _twoAudioFormats(req.visitorHeader!),
          ));
        }
        final isPiped = req.options.uri.host == 'piped.ok.test';
        return _rangeResponse(req, totalLength: 3000000, allowTail: isPiped);
      });

      final service = InnerTubeService(
        dio: _dioFor(adapter),
        lookupLimit: const Duration(milliseconds: 600),
      );
      final stream = await service.resolveAudioStream(
        'vidPiped',
        pipedInstances: const ['https://piped.ok.test'],
      );
      expect(stream, isNotNull);
      expect(stream!.url, contains('piped.ok.test'));
      expect(mints, lessThan(8));
    });

    test('G3: overlapping lookup ending without result (limit or failure) returns valid cached stream for same song and quality',
        () async {
      // Case A: lookup 1 hits lookupLimit while lookup 2 succeeds and fills cache.
      var call = 0;
      final hangFirst = Completer<void>();
      final adapterA = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          call++;
          if (call == 1) await hangFirst.future;
          return _jsonResponse(_okPlayerJson(
            visitorData: 'vGood',
            formats: _twoAudioFormats('cachedOk'),
          ));
        }
        return _rangeResponse(req, totalLength: 3000000, allowTail: true);
      });

      final serviceA = InnerTubeService(
        dio: _dioFor(adapterA),
        loadPlayerVisitor: () async => 'vGood',
        lookupLimit: const Duration(milliseconds: 100),
      );

      final first = serviceA.resolveAudioStream('vidSame');
      await Future<void>.delayed(const Duration(milliseconds: 15));
      await serviceA.preResolve('vidSame');
      final resA = await first;

      expect(resA, isNotNull);
      expect(resA!.url, contains('/cachedOk/140'));
      expect(serviceA.lookupFailureFor('vidSame'), isNull);
      final doneLogs = appLog.entries
          .where((e) => e.tag == 'resolve' && e.message.startsWith('done '))
          .map((e) => e.message)
          .toList();
      expect(
        doneLogs.any((m) => m.contains('ok=true') && m.contains('fromCache=true')),
        isTrue,
      );
      hangFirst.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Case B: lookup 1 fails with noConnection after lookup 2 cached a valid URL.
      var callB = 0;
      final failFirst = Completer<void>();
      final adapterB = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          callB++;
          if (callB == 1) {
            await failFirst.future;
            throw DioException.connectionError(
              requestOptions: req.options,
              reason: 'offline',
            );
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: 'vGood',
            formats: _twoAudioFormats('cachedB'),
          ));
        }
        return _rangeResponse(req, totalLength: 3000000, allowTail: true);
      });
      final serviceB = InnerTubeService(
        dio: _dioFor(adapterB),
        loadPlayerVisitor: () async => 'vGood',
      );
      final firstB = serviceB.resolveAudioStream('vidFailAfterOk');
      await Future<void>.delayed(const Duration(milliseconds: 15));
      await serviceB.preResolve('vidFailAfterOk');
      failFirst.complete();
      final resB = await firstB;
      expect(resB, isNotNull);
      expect(resB!.url, contains('/cachedB/140'));
      expect(serviceB.lookupFailureFor('vidFailAfterOk'), isNull);

      // Case C: different quality (saver cached, normal fails) must NOT cross qualities.
      var callC = 0;
      final failNormal = Completer<void>();
      final adapterC = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          callC++;
          if (callC == 1) {
            await failNormal.future;
            throw DioException.connectionError(
              requestOptions: req.options,
              reason: 'offline',
            );
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: 'vGood',
            formats: _twoAudioFormats('saverOnly'),
          ));
        }
        return _rangeResponse(req, totalLength: 3000000, allowTail: true);
      });
      final serviceC = InnerTubeService(
        dio: _dioFor(adapterC),
        loadPlayerVisitor: () async => 'vGood',
      );
      final normalFut = serviceC.resolveAudioStream('vidQuality', lowQuality: false);
      await Future<void>.delayed(const Duration(milliseconds: 15));
      await serviceC.preResolve('vidQuality', lowQuality: true);
      failNormal.complete();
      expect(await normalFut, isNull);
      expect(serviceC.lookupFailureFor('vidQuality'), StreamFailure.noConnection);
    });
  });

  group('PlayerRoute and multi-route lookup (brief-4)', () {
    setUp(() async {
      await appLog.clear();
    });

    test('defaultPlayerRoutes returns ipv6 then ipv4 and renew creates a new Dio',
        () {
      final routes = defaultPlayerRoutes();
      addTearDown(() {
        for (final r in routes) {
          r.close();
        }
      });
      expect(routes.map((r) => r.name).toList(), ['ipv6', 'ipv4']);
      final first = routes.first.dio;
      expect(identical(routes.first.dio, first), isTrue);
      routes.first.renew();
      final renewed = routes.first.dio;
      expect(identical(renewed, first), isFalse);
    });

    test('IPv4 turned away and IPv6 fine delivers over IPv6 and logs route',
        () async {
      final probeAdapter = _FakeYouTubeAdapter(
        (req) async => _rangeResponse(req, totalLength: 3000000, allowTail: true),
      );
      var v6Calls = 0;
      var v4Calls = 0;
      final v6Route = PlayerRoute(
        'ipv6',
        () => _dioFor(_FakeYouTubeAdapter((req) async {
          v6Calls++;
          final vd = req.visitorHeader;
          if (vd == null) {
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'idV6',
              status: 'LOGIN_REQUIRED',
              reason: 'Sign in',
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: vd,
            formats: _twoAudioFormats('v6ok'),
          ));
        })),
      );
      final v4Route = PlayerRoute(
        'ipv4',
        () => _dioFor(_FakeYouTubeAdapter((req) async {
          v4Calls++;
          return _jsonResponse(_statusPlayerJson(
            visitorData: req.visitorHeader ?? 'idV4',
            status: 'LOGIN_REQUIRED',
            reason: "Sign in to confirm you're not a bot",
          ));
        })),
      );

      final service = InnerTubeService(
        dio: _dioFor(probeAdapter),
        playerRoutes: [v6Route, v4Route],
      );
      final stream = await service.resolveAudioStream('vidV6');
      expect(stream, isNotNull);
      expect(stream!.url, contains('/v6ok/140'));
      expect(v6Calls, 2);
      expect(v4Calls, 0);
      expect(
        appLog.entries
            .any((e) => e.tag == 'resolve' && e.message.contains('net=ipv6')),
        isTrue,
      );
    });

    test('IPv6 unreachable falls back to IPv4 and next song starts on IPv4',
        () async {
      final probeAdapter = _FakeYouTubeAdapter(
        (req) async => _rangeResponse(req, totalLength: 3000000, allowTail: true),
      );
      var v6Calls = 0;
      var v4Calls = 0;
      final v6Route = PlayerRoute(
        'ipv6',
        () => _dioFor(_FakeYouTubeAdapter((req) async {
          v6Calls++;
          throw DioException.connectionError(
            requestOptions: req.options,
            reason: 'No IPv6',
            error: const SocketException('Network is unreachable'),
          );
        })),
      );
      final v4Route = PlayerRoute(
        'ipv4',
        () => _dioFor(_FakeYouTubeAdapter((req) async {
          v4Calls++;
          final vd = req.visitorHeader;
          if (vd == null) {
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'idV4',
              status: 'LOGIN_REQUIRED',
              reason: 'Sign in',
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: vd,
            formats: _twoAudioFormats('v4ok'),
          ));
        })),
      );

      final service = InnerTubeService(
        dio: _dioFor(probeAdapter),
        playerRoutes: [v6Route, v4Route],
      );
      expect(await service.resolveAudioStream('song1'), isNotNull);
      expect(v6Calls, 1);
      expect(v4Calls, 2);
      expect(
        appLog.entries.any(
          (e) =>
              e.tag == 'resolve' &&
              e.message.contains('net=ipv6') &&
              e.message.contains('fail=unreachable'),
        ),
        isTrue,
      );

      // Next song remembers IPv4 as preferred and does not try IPv6 first.
      expect(await service.resolveAudioStream('song2'), isNotNull);
      expect(v6Calls, 1);
      expect(v4Calls, 3);
    });

    test('kept id turned away on IPv4 delivers over IPv6 without asking for a new id',
        () async {
      final probeAdapter = _FakeYouTubeAdapter(
        (req) async => _rangeResponse(req, totalLength: 3000000, allowTail: true),
      );
      var blankRequests = 0;
      var v4Renewals = 0;
      final v4Route = PlayerRoute(
        'ipv4',
        () {
          v4Renewals++;
          return _dioFor(_FakeYouTubeAdapter((req) async {
            if (req.visitorHeader == null) blankRequests++;
            return _jsonResponse(_statusPlayerJson(
              visitorData: req.visitorHeader ?? 'mint',
              status: 'LOGIN_REQUIRED',
              reason: "Sign in to confirm you're not a bot",
            ));
          }));
        },
      );
      final v6Route = PlayerRoute(
        'ipv6',
        () => _dioFor(_FakeYouTubeAdapter((req) async {
          if (req.visitorHeader == null) blankRequests++;
          expect(req.visitorHeader, 'keptGoodId');
          return _jsonResponse(_okPlayerJson(
            visitorData: 'keptGoodId',
            formats: _twoAudioFormats('v6kept'),
          ));
        })),
      );

      final service = InnerTubeService(
        dio: _dioFor(probeAdapter),
        playerRoutes: [v4Route, v6Route],
        loadPlayerVisitor: () async => 'keptGoodId',
      );
      final stream = await service.resolveAudioStream('vidKeptSwitch');
      expect(stream, isNotNull);
      expect(stream!.url, contains('/v6kept/140'));
      expect(blankRequests, 0);
      expect(v4Renewals, 1);
      expect(
        appLog.entries.any(
          (e) =>
              e.tag == 'resolve' &&
              e.message.contains('net=ipv4') &&
              e.message.contains('fail=address'),
        ),
        isTrue,
      );
    });

    test('both routes turned away ends with refused within 12 questions and keeps saved id',
        () async {
      String? disk = 'savedId';
      final order = <String>[];
      var v6Conns = 0;
      var v4Conns = 0;
      var mints = 0;
      final probeAdapter = _FakeYouTubeAdapter(
        (req) async => _rangeResponse(req, totalLength: 3000000, allowTail: true),
      );
      PlayerRoute makeRefusing(String name, void Function() onConn) =>
          PlayerRoute(name, () {
            onConn();
            return _dioFor(_FakeYouTubeAdapter((req) async {
              if (req.visitorHeader == null) {
                return _jsonResponse(_statusPlayerJson(
                  visitorData: 'minted${++mints}',
                  status: 'LOGIN_REQUIRED',
                  reason: 'Sign in',
                ));
              }
              order.add('$name:${req.visitorHeader}');
              return _jsonResponse(_statusPlayerJson(
                visitorData: req.visitorHeader,
                status: 'LOGIN_REQUIRED',
                reason: "Sign in to confirm you're not a bot",
              ));
            }));
          });

      final service = InnerTubeService(
        dio: _dioFor(probeAdapter),
        playerRoutes: [
          makeRefusing('ipv6', () => v6Conns++),
          makeRefusing('ipv4', () => v4Conns++),
        ],
        loadPlayerVisitor: () async => disk,
        savePlayerVisitor: (v) async => disk = v,
      );

      expect(await service.resolveAudioStream('vidAllAddr'), isNull);
      expect(service.lookupFailureFor('vidAllAddr'), StreamFailure.refused);
      expect(order, hasLength(12));
      expect(disk, 'savedId');
      // Alternates ipv6 and ipv4 on every question, and renews connections.
      expect(order[0], 'ipv6:savedId');
      expect(order[1], 'ipv4:savedId');
      expect(order[2], 'ipv6:savedId');
      // After 3rd turned-away answer in a row, safety net takes a new id.
      expect(order[3], 'ipv4:minted1');
      expect(v6Conns, 6);
      expect(v4Conns, 6);
    });

    test('IPv4 only where only third connection is accepted plays with the same id',
        () async {
      final probeAdapter = _FakeYouTubeAdapter(
        (req) async => _rangeResponse(req, totalLength: 3000000, allowTail: true),
      );
      var conn = 0;
      var mints = 0;
      final seenIds = <String>[];
      final v4Route = PlayerRoute('ipv4', () {
        final thisConn = ++conn;
        return _dioFor(_FakeYouTubeAdapter((req) async {
          final vd = req.visitorHeader;
          if (vd == null) {
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'sameId${++mints}',
              status: 'LOGIN_REQUIRED',
              reason: 'Sign in',
            ));
          }
          seenIds.add(vd);
          if (thisConn < 3) {
            return _jsonResponse(_statusPlayerJson(
              visitorData: vd,
              status: 'LOGIN_REQUIRED',
              reason: "Sign in to confirm you're not a bot",
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: vd,
            formats: _twoAudioFormats('conn3'),
          ));
        }));
      });

      final service = InnerTubeService(
        dio: _dioFor(probeAdapter),
        playerRoutes: [v4Route],
      );
      final stream = await service.resolveAudioStream('vidConn3');
      expect(stream, isNotNull);
      expect(stream!.url, contains('/conn3/140'));
      expect(conn, 3);
      expect(mints, 1);
      expect(seenIds, ['sameId1', 'sameId1', 'sameId1']);
    });

    test('cut-off stream takes a new id on the same route', () async {
      var v4Calls = 0;
      var mints = 0;
      final probeAdapter = _FakeYouTubeAdapter((req) async {
        final isGood = req.options.uri.path.contains('/id2/');
        return _rangeResponse(req, totalLength: 3000000, allowTail: isGood);
      });
      final v6Route = PlayerRoute(
        'ipv6',
        () => _dioFor(_FakeYouTubeAdapter((req) async {
          final vd = req.visitorHeader;
          if (vd == null) {
            return _jsonResponse(_statusPlayerJson(
              visitorData: 'id${++mints}',
              status: 'LOGIN_REQUIRED',
              reason: 'Sign in',
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: vd,
            formats: _twoAudioFormats(vd),
          ));
        })),
      );
      final v4Route = PlayerRoute(
        'ipv4',
        () => _dioFor(_FakeYouTubeAdapter((req) async {
          v4Calls++;
          return _jsonResponse(_okPlayerJson(
            visitorData: req.visitorHeader ?? 'v4',
            formats: _twoAudioFormats('v4'),
          ));
        })),
      );

      final service = InnerTubeService(
        dio: _dioFor(probeAdapter),
        playerRoutes: [v6Route, v4Route],
      );
      final stream = await service.resolveAudioStream('vidCutSameRoute');
      expect(stream, isNotNull);
      expect(stream!.url, contains('/id2/140'));
      expect(v4Calls, 0);
      expect(mints, 2);
    });

    test('no route reachable ends with noConnection and keeps saved id',
        () async {
      String? disk = 'keepMe';
      PlayerRoute deadRoute(String name) => PlayerRoute(
            name,
            () => _dioFor(_FakeYouTubeAdapter((req) async {
              throw DioException.connectionError(
                requestOptions: req.options,
                reason: 'unreachable',
                error: const SocketException('Network is unreachable'),
              );
            })),
          );

      final service = InnerTubeService(
        dio: _dioFor(_FakeYouTubeAdapter(
          (req) async => _rangeResponse(req, totalLength: 3000000, allowTail: true),
        )),
        playerRoutes: [deadRoute('ipv6'), deadRoute('ipv4')],
        loadPlayerVisitor: () async => disk,
        savePlayerVisitor: (v) async => disk = v,
      );
      expect(await service.resolveAudioStream('vidDead'), isNull);
      expect(service.lookupFailureFor('vidDead'), StreamFailure.noConnection);
      expect(disk, 'keepMe');
    });

    test('preResolve skips for 10 min only on unavailable/unknown, not refused/noConnection',
        () async {
      var calls = 0;
      final adapter = _FakeYouTubeAdapter((req) async {
        calls++;
        throw DioException.connectionError(
          requestOptions: req.options,
          reason: 'offline',
        );
      });
      final service = InnerTubeService(dio: _dioFor(adapter));
      await service.preResolve('vidRetry');
      await service.preResolve('vidRetry');
      expect(calls, 2, reason: 'noConnection must not trigger 10-min skip');

      var unavailCalls = 0;
      final unavailAdapter = _FakeYouTubeAdapter((req) async {
        unavailCalls++;
        if (req.visitorHeader == null) {
          return _jsonResponse(_statusPlayerJson(
            visitorData: 'v1',
            status: 'LOGIN_REQUIRED',
            reason: 'Sign in',
          ));
        }
        return _jsonResponse(_statusPlayerJson(
          visitorData: req.visitorHeader,
          status: 'ERROR',
          reason: 'Video unavailable',
        ));
      });
      final service2 = InnerTubeService(dio: _dioFor(unavailAdapter));
      await service2.preResolve('vidUnavail');
      final afterFirst = unavailCalls;
      await service2.preResolve('vidUnavail');
      expect(unavailCalls, afterFirst,
          reason: 'unavailable must still be skipped for 10 min');
    });

    test('H1: renew does not kill an in-flight lookup or close its client until done',
        () async {
      final probeAdapter = _FakeYouTubeAdapter(
        (req) async => _rangeResponse(req, totalLength: 3000000, allowTail: true),
      );
      var createdClients = 0;
      var firstClientClosed = false;
      final bConnecting = Completer<void>();
      final bProceed = Completer<void>();

      // Fake adapter that behaves like real IOHttpClientAdapter: close() fails
      // new requests and cancels any request still waiting to connect.
      final route = PlayerRoute('ipv4', () {
        final clientIndex = ++createdClients;
        var closed = false;
        final pendingConnects = <Completer<void>>[];
        final adapter = _ClosableAdapter(
          onFetch: (req) async {
            if (closed) {
              throw StateError('adapter closed');
            }
            final vid = req.body?['videoId'] as String?;
            if (vid == 'songB') {
              final connectWait = Completer<void>();
              pendingConnects.add(connectWait);
              if (!bConnecting.isCompleted) bConnecting.complete();
              await Future.any([bProceed.future, connectWait.future]);
              pendingConnects.remove(connectWait);
              if (closed) {
                throw DioException.connectionError(
                  requestOptions: req.options,
                  reason: 'cancelled by close',
                  error: const SocketException('Connection attempt cancelled'),
                );
              }
              return _jsonResponse(_okPlayerJson(
                visitorData: req.visitorHeader ?? 'kept',
                formats: _twoAudioFormats('songB'),
              ));
            }
            return _jsonResponse(_statusPlayerJson(
              visitorData: req.visitorHeader ?? 'kept',
              status: 'LOGIN_REQUIRED',
              reason: "Sign in to confirm you're not a bot",
            ));
          },
          onClose: () {
            closed = true;
            if (clientIndex == 1) firstClientClosed = true;
            for (final c in List<Completer<void>>.of(pendingConnects)) {
              if (!c.isCompleted) c.complete();
            }
          },
        );
        return Dio()..httpClientAdapter = adapter;
      });

      final service = InnerTubeService(
        dio: _dioFor(probeAdapter),
        playerRoutes: [route],
        loadPlayerVisitor: () async => 'kept',
      );

      final futB = service.resolveAudioStream('songB');
      await bConnecting.future;
      // Parallel lookup A is turned away and calls route.renew() while B is waiting.
      final futA = service.resolveAudioStream('songA');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // The client B is using must NOT be closed while B is still running.
      expect(firstClientClosed, isFalse);

      bProceed.complete();
      final resB = await futB;
      expect(resB, isNotNull);
      expect(resB!.url, contains('/songB/140'));
      await futA;
      expect(firstClientClosed, isTrue);
    });

    test('H2: dead kept-alive connection on a reused client renews and retries once',
        () async {
      final probeAdapter = _FakeYouTubeAdapter(
        (req) async => _rangeResponse(req, totalLength: 3000000, allowTail: true),
      );
      var generation = 0;
      var networkChanged = false;
      final v6 = PlayerRoute(
        'ipv6',
        () => _dioFor(_FakeYouTubeAdapter((req) async {
          throw DioException.connectionError(
            requestOptions: req.options,
            reason: 'no ipv6',
          );
        })),
      );
      final v4 = PlayerRoute('ipv4', () {
        final myGen = ++generation;
        return _dioFor(_FakeYouTubeAdapter((req) async {
          if (networkChanged && myGen == 1) {
            throw DioException.connectionError(
              requestOptions: req.options,
              reason: 'dead keep-alive',
              error: const SocketException('Software caused connection abort'),
            );
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: req.visitorHeader ?? 'kept',
            formats: _twoAudioFormats('ok'),
          ));
        }));
      });

      final service = InnerTubeService(
        dio: _dioFor(probeAdapter),
        playerRoutes: [v6, v4],
        loadPlayerVisitor: () async => 'kept',
      );
      expect(await service.resolveAudioStream('song1'), isNotNull);
      expect(generation, 1);

      networkChanged = true;
      expect(await service.resolveAudioStream('song2'), isNotNull);
      expect(generation, 2);
    });

    test('H3: earlier-song check retries on address refusal up to 3 tries',
        () async {
      var t0Calls = 0;
      var conn = 0;
      final probeAdapter = _FakeYouTubeAdapter((req) async {
        final isBad = req.options.uri.path.contains('/t1/');
        return _rangeResponse(req, totalLength: 3000000, allowTail: !isBad);
      });
      final route = PlayerRoute('ipv4', () {
        conn++;
        return _dioFor(_FakeYouTubeAdapter((req) async {
          final vid = req.body?['videoId'] as String?;
          if (vid == 't0') {
            t0Calls++;
            // 1st call proves t0; 2nd call (check try 1) gets address refusal;
            // 3rd call (check try 2 on renewed conn) succeeds!
            if (t0Calls == 2) {
              return _jsonResponse(_statusPlayerJson(
                visitorData: req.visitorHeader ?? 'kept',
                status: 'LOGIN_REQUIRED',
                reason: "Sign in to confirm you're not a bot",
              ));
            }
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: req.visitorHeader ?? 'kept',
            formats: _twoAudioFormats(vid ?? 'x'),
          ));
        }));
      });

      final service = InnerTubeService(
        dio: _dioFor(probeAdapter),
        playerRoutes: [route],
        loadPlayerVisitor: () async => 'kept',
      );
      expect(await service.resolveAudioStream('t0'), isNotNull);
      expect(await service.resolveAudioStream('t1'), isNull);
      expect(service.lookupFailureFor('t1'), StreamFailure.unavailable);
      expect(t0Calls, 3);
      expect(conn, 2);
    });

    test('H9: ipv6 uses 5s receiveTimeout and a timed-out route is deprioritized next lookup',
        () async {
      final defaults = defaultPlayerRoutes();
      addTearDown(() {
        for (final r in defaults) {
          r.close();
        }
      });
      expect(defaults[0].dio.options.receiveTimeout, const Duration(seconds: 5));
      expect(defaults[1].dio.options.receiveTimeout, const Duration(seconds: 12));

      final probeAdapter = _FakeYouTubeAdapter(
        (req) async => _rangeResponse(req, totalLength: 3000000, allowTail: true),
      );
      var v6Calls = 0;
      var v4Calls = 0;
      final v6 = PlayerRoute(
        'ipv6',
        () => _dioFor(_FakeYouTubeAdapter((req) async {
          v6Calls++;
          await Future<void>.delayed(const Duration(milliseconds: 120));
          throw DioException.receiveTimeout(
            timeout: const Duration(seconds: 5),
            requestOptions: req.options,
          );
        })),
      );
      final v4 = PlayerRoute(
        'ipv4',
        () => _dioFor(_FakeYouTubeAdapter((req) async {
          v4Calls++;
          // First 2 questions on v4 turned away, 3rd accepted.
          if (v4Calls <= 2) {
            await Future<void>.delayed(const Duration(milliseconds: 30));
            return _jsonResponse(_statusPlayerJson(
              visitorData: req.visitorHeader ?? 'kept',
              status: 'LOGIN_REQUIRED',
              reason: "Sign in to confirm you're not a bot",
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: req.visitorHeader ?? 'kept',
            formats: _twoAudioFormats('v4win'),
          ));
        })),
      );

      final service = InnerTubeService(
        dio: _dioFor(probeAdapter),
        playerRoutes: [v6, v4],
        loadPlayerVisitor: () async => 'kept',
        lookupLimit: const Duration(milliseconds: 160),
      );
      // s1 times out on v6 (120ms) then hits limit while v4 is still trying.
      await service.resolveAudioStream('s1');
      expect(v6Calls, 1);

      // s2 must start on ipv4 first (v6 stays at 1 call) and succeed!
      expect(await service.resolveAudioStream('s2'), isNotNull);
      expect(v6Calls, 1);
    });

    test('J2: unreachable route is not set aside and is tried after address refusal on the other route',
        () async {
      final probeAdapter = _FakeYouTubeAdapter(
        (req) async => _rangeResponse(req, totalLength: 3000000, allowTail: true),
      );
      var ipv6Works = false;
      var ipv4RefusesAll = false;
      final log = <String>[];

      final v6 = PlayerRoute(
        'ipv6',
        () => _dioFor(_FakeYouTubeAdapter((req) async {
          final vid = req.body?['videoId'] as String?;
          log.add('ipv6:$vid:${req.visitorHeader}');
          if (!ipv6Works) {
            throw DioException.connectionError(
              requestOptions: req.options,
              reason: 'unreachable',
              error: const SocketException('Network is unreachable'),
            );
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: req.visitorHeader ?? 'kept',
            formats: _twoAudioFormats('v6_$vid'),
          ));
        })),
      );
      final v4 = PlayerRoute(
        'ipv4',
        () => _dioFor(_FakeYouTubeAdapter((req) async {
          final vid = req.body?['videoId'] as String?;
          log.add('ipv4:$vid:${req.visitorHeader}');
          if (ipv4RefusesAll) {
            return _jsonResponse(_statusPlayerJson(
              visitorData: req.visitorHeader ?? 'kept',
              status: 'LOGIN_REQUIRED',
              reason: "Sign in to confirm you're not a bot",
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: req.visitorHeader ?? 'kept',
            formats: _twoAudioFormats('v4_$vid'),
          ));
        })),
      );

      final service = InnerTubeService(
        dio: _dioFor(probeAdapter),
        playerRoutes: [v6, v4],
        loadPlayerVisitor: () async => 'kept',
      );

      // Song a: ipv6 unreachable, ipv4 delivers.
      expect(await service.resolveAudioStream('songA'), isNotNull);
      expect(log, ['ipv6:songA:kept', 'ipv4:songA:kept']);
      log.clear();

      // Now ipv6 works and ipv4 turns everything away.
      ipv6Works = true;
      ipv4RefusesAll = true;

      // Song b: first question goes to ipv4, second to ipv6 with the same id, and it plays.
      final resB = await service.resolveAudioStream('songB');
      expect(resB, isNotNull);
      expect(resB!.url, contains('/v6_songB/140'));
      expect(log, ['ipv4:songB:kept', 'ipv6:songB:kept']);
      log.clear();

      // Song c: starts with ipv6.
      final resC = await service.resolveAudioStream('songC');
      expect(resC, isNotNull);
      expect(log, ['ipv6:songC:kept']);
    });

    test('J3: id rotation uses at most half of lookupLimit so a slow Piped server finishes',
        () async {
      var pipedCalls = 0;
      final adapter = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          await Future<void>.delayed(const Duration(milliseconds: 45));
          return _jsonResponse(_statusPlayerJson(
            visitorData: req.visitorHeader ?? 'kept',
            status: 'LOGIN_REQUIRED',
            reason: "Sign in to confirm you're not a bot",
          ));
        }
        if (req.options.uri.path.contains('/streams/')) {
          pipedCalls++;
          await Future<void>.delayed(const Duration(milliseconds: 110));
          return _jsonResponse({
            'audioStreams': [
              {
                'url': 'https://piped.test/audio/slow.m4a?itag=140',
                'bitrate': 128000,
                'itag': 140,
                'contentLength': '3000000',
              },
            ],
          });
        }
        return _rangeResponse(req, totalLength: 3000000, allowTail: true);
      });

      final service = InnerTubeService(
        dio: _dioFor(adapter),
        loadPlayerVisitor: () async => 'kept',
        lookupLimit: const Duration(milliseconds: 280),
      );
      final stream = await service.resolveAudioStream(
        'vidSlowPiped',
        pipedInstances: const ['https://piped.test'],
      );
      expect(pipedCalls, 1);
      expect(stream, isNotNull);
      expect(stream!.url, contains('piped.test/audio/slow.m4a'));
    });
  });

  group('InnerTubeService WebPlayer fallback (brief-7)', () {
    late Directory scriptDir;

    setUp(() async {
      scriptDir = await Directory.systemTemp.createTemp('senritsu_it_web_');
    });

    tearDown(() async {
      if (await scriptDir.exists()) {
        await scriptDir.delete(recursive: true);
      }
    });

    WebPlayer makeWebPlayer({
      required bool succeed,
      required void Function(String kind) onCall,
    }) {
      final webAdapter = _FakeYouTubeAdapter((req) async {
        final path = req.options.uri.path;
        if (path == '/iframe_api') {
          onCall('iframe_api');
          return ResponseBody.fromString(
            'https://www.youtube.com/s/player/12345678/base.js',
            200,
          );
        }
        if (path.contains('/base.js')) {
          onCall('base.js');
          return ResponseBody.fromString('var sts=20888;', 200);
        }
        if (path == '/youtubei/v1/player') {
          onCall('web_player');
          if (!succeed) {
            return _jsonResponse({
              'playabilityStatus': {
                'status': 'LOGIN_REQUIRED',
                'reason': 'Sign in',
              },
            });
          }
          return _jsonResponse({
            'playabilityStatus': {'status': 'OK'},
            'streamingData': {
              'formats': [
                {
                  'itag': 18,
                  'mimeType': 'video/mp4',
                  'contentLength': '2000000',
                  'url':
                      'https://web.googlevideo.com/videoplayback?itag=18&n=rawN',
                },
              ],
            },
          });
        }
        return _rangeResponse(req, totalLength: 2000000, allowTail: true);
      });
      return WebPlayer(
        solver: _FakeScriptSolver(),
        directory: () async => scriptDir,
        dio: _dioFor(webAdapter),
      );
    }

    test('allowVideoFallback off makes no WebPlayer requests and drops cached video URLs',
        () async {
      final webCalls = <String>[];
      final webPlayer = makeWebPlayer(succeed: true, onCall: webCalls.add);
      final visionAdapter = _FakeYouTubeAdapter((req) async {
        return _jsonResponse(_statusPlayerJson(
          visitorData: req.visitorHeader ?? 'kept',
          status: 'LOGIN_REQUIRED',
          reason: "Sign in to confirm you're not a bot",
        ));
      });
      final service = InnerTubeService(
        dio: _dioFor(visionAdapter),
        webPlayer: webPlayer,
        loadPlayerVisitor: () async => 'kept',
      )..allowVideoFallback = true;
      addTearDown(service.dispose);

      // Warm up and cache a video-fallback stream, then switch the setting off.
      await webPlayer.warmUp();
      expect(webPlayer.isReady, isTrue);
      final video = await service.resolveAudioStream('vidCachedVideo');
      expect(video, isNotNull);
      expect(video!.isVideo, isTrue);

      service.allowVideoFallback = false;
      webCalls.clear();

      expect(service.canUseWebPlayer, isTrue);
      expect(service.allowVideoFallback, isFalse);
      expect(await service.resolveAudioStream('vidCachedVideo'), isNull);
      expect(await service.resolveAudioStream('vidOff'), isNull);
      expect(webCalls, isEmpty);
      expect(
        PlayerController.playbackFailureMessage(
          StreamFailure.refused,
          suggestVideoFallback:
              service.canUseWebPlayer && !service.allowVideoFallback,
        ),
        contains('turn on Video Fallback'),
      );
    });

    test('asks WebPlayer after 3 refusals, then after 1 question following a recent success',
        () async {
      final events = <String>[];
      final webPlayer = makeWebPlayer(
        succeed: true,
        onCall: (k) {
          if (k == 'web_player') events.add('web');
        },
      );
      final visionAdapter = _FakeYouTubeAdapter((req) async {
        events.add('vision');
        return _jsonResponse(_statusPlayerJson(
          visitorData: req.visitorHeader ?? 'kept',
          status: 'LOGIN_REQUIRED',
          reason: "Sign in to confirm you're not a bot",
        ));
      });
      final service = InnerTubeService(
        dio: _dioFor(visionAdapter),
        webPlayer: webPlayer,
        loadPlayerVisitor: () async => 'kept',
      )..allowVideoFallback = true;
      addTearDown(service.dispose);
      await webPlayer.warmUp();

      final s1 = await service.resolveAudioStream('vid1', lowQuality: true);
      expect(s1, isNotNull);
      expect(s1!.url, contains('web.googlevideo.com'));
      expect(s1.headers['User-Agent'], WebPlayer.userAgent);
      expect(s1.lowQuality, isFalse);
      expect(s1.isVideo, isTrue);
      expect(events, ['vision', 'vision', 'vision', 'web']);

      events.clear();
      final s2 = await service.resolveAudioStream('vid2');
      expect(s2, isNotNull);
      expect(events, ['vision', 'web']);
    });

    test('M1: VISIONOS HTTP 403 still triggers WebPlayer', () async {
      final webCalls = <String>[];
      final webPlayer = makeWebPlayer(succeed: true, onCall: webCalls.add);
      final visionAdapter = _FakeYouTubeAdapter((req) async {
        return ResponseBody.fromString('forbidden', 403);
      });
      final service = InnerTubeService(
        dio: _dioFor(visionAdapter),
        webPlayer: webPlayer,
      )..allowVideoFallback = true;
      addTearDown(service.dispose);
      await webPlayer.warmUp();

      final stream = await service.resolveAudioStream('vid403');
      expect(stream, isNotNull);
      expect(stream!.url, contains('web.googlevideo.com'));
      expect(webCalls, contains('web_player'));
    });

    test('K1: hanging script preparation does not block VISIONOS from succeeding on Q4',
        () async {
      final holdScript = Completer<void>();
      final webAdapter = _FakeYouTubeAdapter((req) async {
        if (req.options.uri.path == '/iframe_api') {
          return ResponseBody.fromString(
            'https://www.youtube.com/s/player/12345678/base.js',
            200,
          );
        }
        await holdScript.future;
        return ResponseBody.fromString('var sts=20888;', 200);
      });
      final webPlayer = WebPlayer(
        solver: _FakeScriptSolver(),
        directory: () async => scriptDir,
        dio: _dioFor(webAdapter),
      );
      var visionCalls = 0;
      final visionAdapter = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          visionCalls++;
          if (visionCalls <= 3) {
            return _jsonResponse(_statusPlayerJson(
              visitorData: req.visitorHeader ?? 'kept',
              status: 'LOGIN_REQUIRED',
              reason: "Sign in to confirm you're not a bot",
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: req.visitorHeader ?? 'kept',
            formats: _twoAudioFormats('visionQ4'),
          ));
        }
        return _rangeResponse(req, totalLength: 3000000, allowTail: true);
      });
      final service = InnerTubeService(
        dio: _dioFor(visionAdapter),
        webPlayer: webPlayer,
        loadPlayerVisitor: () async => 'kept',
      )..allowVideoFallback = true;
      addTearDown(() async {
        if (!holdScript.isCompleted) holdScript.complete();
        await webPlayer.whenReady();
        service.dispose();
      });

      final stream = await service.resolveAudioStream('vidNonBlock');
      expect(stream, isNotNull);
      expect(stream!.url, contains('/visionQ4/140'));
      expect(visionCalls, 4);
    });

    test('VISIONOS loop continues where it left off when WebPlayer fails',
        () async {
      var visionCount = 0;
      var webCount = 0;
      final webPlayer = makeWebPlayer(
        succeed: false,
        onCall: (k) {
          if (k == 'web_player') webCount++;
        },
      );
      final visionAdapter = _FakeYouTubeAdapter((req) async {
        if (req.isPlayer) {
          visionCount++;
          if (visionCount <= 4) {
            return _jsonResponse(_statusPlayerJson(
              visitorData: req.visitorHeader ?? 'kept',
              status: 'LOGIN_REQUIRED',
              reason: "Sign in to confirm you're not a bot",
            ));
          }
          return _jsonResponse(_okPlayerJson(
            visitorData: req.visitorHeader ?? 'kept',
            formats: _twoAudioFormats('visionRecovered'),
          ));
        }
        return _rangeResponse(req, totalLength: 3000000, allowTail: true);
      });
      final service = InnerTubeService(
        dio: _dioFor(visionAdapter),
        webPlayer: webPlayer,
        loadPlayerVisitor: () async => 'kept',
      )..allowVideoFallback = true;
      addTearDown(service.dispose);
      await webPlayer.warmUp();

      final stream = await service.resolveAudioStream('vidContinue');
      expect(stream, isNotNull);
      expect(stream!.url, contains('/visionRecovered/140'));
      expect(webCount, 1);
      expect(visionCount, greaterThanOrEqualTo(5));
    });

    test('unavailable and noConnection paths do not ask WebPlayer', () async {
      var webCount = 0;
      final webPlayer = makeWebPlayer(
        succeed: true,
        onCall: (k) {
          if (k == 'web_player') webCount++;
        },
      );
      await webPlayer.warmUp();
      final unavailAdapter = _FakeYouTubeAdapter((req) async {
        return _jsonResponse(_statusPlayerJson(
          visitorData: req.visitorHeader ?? 'kept',
          status: 'ERROR',
          reason: 'Video unavailable',
        ));
      });
      final service1 = InnerTubeService(
        dio: _dioFor(unavailAdapter),
        webPlayer: webPlayer,
        loadPlayerVisitor: () async => 'kept',
      )..allowVideoFallback = true;
      addTearDown(service1.dispose);
      expect(await service1.resolveAudioStream('vidUnavail'), isNull);
      expect(webCount, 0);

      final offlineAdapter = _FakeYouTubeAdapter((req) async {
        throw DioException.connectionError(
          requestOptions: req.options,
          reason: 'offline',
          error: const SocketException('Network is unreachable'),
        );
      });
      final service2 = InnerTubeService(
        dio: _dioFor(offlineAdapter),
        webPlayer: webPlayer,
        loadPlayerVisitor: () async => 'kept',
      )..allowVideoFallback = true;
      addTearDown(service2.dispose);
      expect(await service2.resolveAudioStream('vidOffline'), isNull);
      expect(webCount, 0);
      await webPlayer.warmUp();
    });
  });
}

class _FakeScriptSolver implements PlayerScriptSolver {
  @override
  String get version => 'fake-1';

  @override
  Future<int> prepare({required File player, required File prepared}) async {
    await prepared.parent.create(recursive: true);
    await prepared.writeAsString('prepared');
    return 20888;
  }

  @override
  Future<({String? n, String? signature})> solve(
    File prepared, {
    String? n,
    String? signature,
  }) async =>
      (
        n: n == null ? null : 'ok_$n',
        signature: signature == null ? null : 'ok_$signature',
      );
}

class _ClosableAdapter implements HttpClientAdapter {
  _ClosableAdapter({required this.onFetch, required this.onClose});

  final Future<ResponseBody> Function(_CapturedRequest req) onFetch;
  final void Function() onClose;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    final body = options.data is Map<String, dynamic>
        ? options.data as Map<String, dynamic>
        : null;
    return onFetch(_CapturedRequest(options, body));
  }

  @override
  void close({bool force = false}) => onClose();
}
