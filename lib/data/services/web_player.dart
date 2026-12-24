import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../../core/app_log.dart';
import 'player_script.dart';
import 'stream_selection.dart';

enum WebPlayerOutcome {
  ok,
  refused,
  unavailable,
  noFormats,
  noScript,
  cutOff,
  outOfDate,
  unreachable,
  resting,
  stopped,
}

class WebPlayerResult {
  final WebPlayerOutcome outcome;
  final String? url;
  final Map<String, String> headers;
  final String detail;

  const WebPlayerResult({
    required this.outcome,
    this.url,
    this.headers = const {},
    this.detail = '',
  });
}

class _ScriptMeta {
  final String id;
  final int sts;
  final String solverVersion;
  final DateTime checkedAt;
  final File preparedFile;

  const _ScriptMeta({
    required this.id,
    required this.sts,
    required this.solverVersion,
    required this.checkedAt,
    required this.preparedFile,
  });

  _ScriptMeta withCheckedAt(DateTime at) => _ScriptMeta(
        id: id,
        sts: sts,
        solverVersion: solverVersion,
        checkedAt: at,
        preparedFile: preparedFile,
      );
}

/// Resolves progressive `itag` 18 streams via `WEB_REMIX` using an on-device
/// [PlayerScriptSolver] to descramble `n` and `signatureCipher`.
class WebPlayer {
  static const String userAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
      'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  static const String _clientVersion = '1.20260922.09.00';
  static const String _iframeApiUrl = 'https://www.youtube.com/iframe_api';
  static const String _playerEndpoint =
      'https://music.youtube.com/youtubei/v1/player?prettyPrint=false';
  static const List<String> _variants = [
    'player_es6_tcl.vflset',
    'player_es6.vflset',
    'player_ias.vflset',
  ];
  static const String _metaFileName = 'script_meta.json';
  static const Duration _tenMinutes = Duration(minutes: 10);
  static const Duration _dailyInterval = Duration(hours: 24);
  static final RegExp _scriptIdPattern =
      RegExp(r'player\\?/([0-9a-fA-F]{8})\\?/');

  WebPlayer({
    required this._solver,
    required Future<Directory> Function() directory,
    Dio? dio,
    DateTime Function()? clock,
    Duration? engineLimit,
  })  : _directoryProvider = directory,
        _ownsDio = dio == null,
        _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 12),
            )),
        _now = clock ?? DateTime.now,
        _prepareTimeout = engineLimit ?? const Duration(seconds: 40),
        _solveTimeout = engineLimit ?? const Duration(seconds: 12);

  final PlayerScriptSolver _solver;
  final Future<Directory> Function() _directoryProvider;
  final Dio _dio;
  final bool _ownsDio;
  final DateTime Function() _now;
  final Duration _prepareTimeout;
  final Duration _solveTimeout;

  _ScriptMeta? _activeScript;
  bool _diskLoaded = false;
  final Map<String, DateTime> _badIds = {};
  DateTime? _noScriptCheckedAt;
  DateTime? _lastSolverRebuildAt;
  DateTime? _restingSince;
  String? _lastNothingToRenewSong;

  Future<void>? _warmUpFuture;
  Future<void>? _prepareFuture;
  Future<({String? id, bool unreachable})>? _iframeFuture;
  // Serializes solves only; one preparation may run concurrently so daily
  // renewals do not block songs served by the kept script.
  Future<void> _solveQueue = Future<void>.value();
  bool _renewing = false;
  int _stuckRuns = 0;
  bool _disposed = false;

  bool get _stuck => _stuckRuns > 0;

  bool _expired(DateTime at, Duration limit) {
    final age = _now().difference(at);
    return age.isNegative || age >= limit;
  }

  bool get _isResting =>
      _restingSince != null && !_expired(_restingSince!, _tenMinutes);

  /// True when a usable prepared script is ready and the web player is active.
  bool get isReady =>
      !_disposed && !_stuck && !_renewing && _activeScript != null && !_isResting;

  bool _isBadId(String id) {
    final at = _badIds[id];
    if (at == null) return false;
    if (_expired(at, _dailyInterval)) {
      _badIds.remove(id);
      return false;
    }
    return true;
  }

  void _pruneBadIds() =>
      _badIds.removeWhere((_, at) => _expired(at, _dailyInterval));

  void _markStuck(
    String stage,
    Stopwatch sw,
    Future<Object?> lateRun, {
    Future<void> Function()? onLateDone,
  }) {
    _stuckRuns++;
    _renewing = false;
    logEvent('script', 'fail=stuck stage=$stage ms=${sw.elapsedMilliseconds}');
    final lateSw = Stopwatch()..start();
    unawaited(
      lateRun.then((_) {}, onError: (Object _) {}).whenComplete(() async {
        try {
          await onLateDone?.call();
        } catch (_) {}
        if (_stuckRuns > 0) _stuckRuns--;
        if (!_disposed && _stuckRuns == 0) {
          logEvent('script', 'unstuck stage=$stage ms=${lateSw.elapsedMilliseconds}');
        }
      }),
    );
  }

  Future<T> _awaitEngine<T>(
    String stage,
    Duration limit,
    Future<T> Function() start,
    Stopwatch sw, {
    Future<void> Function()? onLateDone,
  }) async {
    final run = start();
    try {
      return await run.timeout(limit);
    } on TimeoutException {
      _markStuck(stage, sw, run, onLateDone: onLateDone);
      rethrow;
    }
  }

  Future<T> _runSolve<T>(Future<T> Function() action, Stopwatch sw) {
    final completer = Completer<T>();
    final next = _solveQueue.then((_) async {
      try {
        completer.complete(
          await _awaitEngine('solve', _solveTimeout, action, sw),
        );
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _solveQueue = next.catchError((Object _) {});
    return completer.future;
  }

  /// Loads any kept script from disk, prepares one if missing, and checks for
  /// a newer version once per day in the background. Never throws.
  Future<void> warmUp() {
    if (_disposed || _stuck) return Future<void>.value();
    final running = _warmUpFuture;
    if (running != null) return running;
    final fut = _runWarmUp();
    _warmUpFuture = fut;
    return fut.whenComplete(() {
      if (identical(_warmUpFuture, fut)) _warmUpFuture = null;
    });
  }

  Future<void> _runWarmUp() async {
    try {
      await _ensureDiskLoaded();
      if (_disposed || _stuck) return;

      final kept = _activeScript;
      if (kept == null) {
        if (_prepareFuture != null) {
          await _prepareFuture;
          return;
        }
        if (_noScriptCheckedAt != null &&
            !_expired(_noScriptCheckedAt!, _tenMinutes)) {
          return;
        }
        await _startPrepare(renewing: false);
        return;
      }

      if (_expired(kept.checkedAt, _dailyInterval) && _prepareFuture == null) {
        final fetch = await _fetchScriptId();
        if (_disposed || _stuck || fetch.unreachable || fetch.id == null) return;
        if (fetch.id == kept.id || _isBadId(fetch.id!)) {
          _activeScript = kept.withCheckedAt(_now());
          await _persistMeta();
        } else {
          unawaited(_startPrepare(knownId: fetch.id, renewing: false));
        }
      }
    } catch (_) {}
  }

  /// Waits for whatever preparation or warm-up is running, then reports [isReady].
  Future<bool> whenReady() async {
    if (_disposed || _stuck) return false;
    if (isReady) return true;
    while (!_disposed && !_stuck && !isReady) {
      final pending = _prepareFuture ?? _warmUpFuture;
      if (pending == null) break;
      try {
        await pending;
      } catch (_) {}
      if (identical(pending, _prepareFuture ?? _warmUpFuture)) break;
    }
    return isReady;
  }

  /// Sends one `WEB_REMIX` question using the script currently at hand and
  /// checks the resulting `itag` 18 file. Never downloads or prepares a script.
  Future<WebPlayerResult> resolve(
    String videoId, {
    bool Function()? shouldStop,
  }) async {
    final sw = Stopwatch()..start();
    bool stopped() => _disposed || (shouldStop?.call() ?? false);
    try {
      if (stopped()) return const WebPlayerResult(outcome: WebPlayerOutcome.stopped);
      if (_stuck) return _logFail(videoId, WebPlayerOutcome.noScript, 'stuck', 'none', sw);
      if (_isResting) {
        return _logFail(videoId, WebPlayerOutcome.resting, '', _activeScript?.id ?? 'none', sw);
      }
      final script = _activeScript;
      if (script == null) {
        return _logFail(videoId, WebPlayerOutcome.noScript, '', 'none', sw);
      }

      final askSw = Stopwatch()..start();
      final Map<String, dynamic>? data;
      try {
        final res = await _dio.post<Map<String, dynamic>>(
          _playerEndpoint,
          options: Options(headers: const {
            'Content-Type': 'application/json',
            'User-Agent': userAgent,
            'Origin': 'https://music.youtube.com',
            'Referer': 'https://music.youtube.com/',
            'X-YouTube-Client-Name': '67',
            'X-YouTube-Client-Version': _clientVersion,
          }),
          data: {
            'context': {
              'client': {
                'clientName': 'WEB_REMIX',
                'clientVersion': _clientVersion,
                'hl': 'en',
                'utcOffsetMinutes': 0,
              },
            },
            'videoId': videoId,
            'contentCheckOk': true,
            'racyCheckOk': true,
            'playbackContext': {
              'contentPlaybackContext': {
                'html5Preference': 'HTML5_PREF_WANTS',
                'signatureTimestamp': script.sts,
              },
            },
          },
        );
        data = res.data;
      } catch (e) {
        askSw.stop();
        if (isNetworkError(e)) {
          return _logFail(videoId, WebPlayerOutcome.unreachable, 'type=${e.runtimeType}', script.id, sw);
        }
        final code = e is DioException ? e.response?.statusCode : null;
        return _logFail(videoId, WebPlayerOutcome.refused, 'status=${code ?? e.runtimeType}', script.id, sw);
      }
      askSw.stop();
      if (stopped()) return const WebPlayerResult(outcome: WebPlayerOutcome.stopped);

      final playability = data?['playabilityStatus'];
      final playMap = playability is Map<String, dynamic>
          ? playability
          : playability is Map
              ? Map<String, dynamic>.from(playability)
              : null;
      final status = playMap?['status'] as String?;
      final reason = _extractReason(playMap);
      final statusDetail = _formatStatus(status, reason);

      if (reason != null && reason.toLowerCase().contains('needs to be reloaded')) {
        return await _handleStale(videoId, script, reason: 'reload', fallback: WebPlayerOutcome.cutOff, detail: statusDetail, sw: sw, stopped: stopped);
      }

      final fmt = _findItag18(data);
      if (fmt == null) {
        final outcome = status == 'LOGIN_REQUIRED'
            ? WebPlayerOutcome.refused
            : status == 'OK'
                ? WebPlayerOutcome.noFormats
                : WebPlayerOutcome.unavailable;
        return _logFail(videoId, outcome, statusDetail, script.id, sw);
      }

      final parsed = _parseFormat(fmt);
      if (parsed == null) {
        return _logFail(videoId, WebPlayerOutcome.noFormats, statusDetail, script.id, sw);
      }
      if (stopped()) return const WebPlayerResult(outcome: WebPlayerOutcome.stopped);

      var finalUrl = parsed.url;
      var solveMs = 0;
      if (parsed.n != null || parsed.signature != null) {
        final solveSw = Stopwatch()..start();
        try {
          final solved = await _runSolve(
            () => _solver.solve(script.preparedFile, n: parsed.n, signature: parsed.signature),
            solveSw,
          );
          solveSw.stop();
          solveMs = solveSw.elapsedMilliseconds;
          if (stopped()) return const WebPlayerResult(outcome: WebPlayerOutcome.stopped);
          if ((parsed.n != null && (solved.n == null || solved.n!.isEmpty)) ||
              (parsed.signature != null && (solved.signature == null || solved.signature!.isEmpty))) {
            return await _handleStale(videoId, script, reason: 'solver', fallback: WebPlayerOutcome.noScript, detail: 'solver=empty', sw: sw, stopped: stopped);
          }
          finalUrl = applySolvedParams(finalUrl, solvedN: solved.n, sigParam: parsed.sp, solvedSig: solved.signature);
        } on TimeoutException {
          solveSw.stop();
          return _logFail(videoId, WebPlayerOutcome.noScript, 'solver=stuck', script.id, sw);
        } catch (e) {
          solveSw.stop();
          if (stopped()) return const WebPlayerResult(outcome: WebPlayerOutcome.stopped);
          return await _handleStale(videoId, script, reason: 'solver', fallback: WebPlayerOutcome.noScript, detail: 'solver=${e.runtimeType}', sw: sw, stopped: stopped);
        }
      }
      if (stopped()) return const WebPlayerResult(outcome: WebPlayerOutcome.stopped);

      final ({int reach, int? size}) probe;
      try {
        probe = await probeEstimatedStreamFullness(
          _dio,
          finalUrl,
          const {'User-Agent': userAgent},
          bitrate: _parseInt(fmt['bitrate']),
          approxDurationMs: _parseInt(fmt['approxDurationMs']),
          shouldStop: shouldStop,
          rethrowNetworkErrors: true,
        );
      } catch (e) {
        if (isNetworkError(e)) {
          return _logFail(videoId, WebPlayerOutcome.unreachable, 'probe=${e.runtimeType}', script.id, sw);
        }
        if (stopped()) return const WebPlayerResult(outcome: WebPlayerOutcome.stopped);
        return await _handleStale(videoId, script, reason: 'refused', fallback: WebPlayerOutcome.cutOff, detail: 'probe=${e.runtimeType}', sw: sw, stopped: stopped);
      }
      if (stopped()) return const WebPlayerResult(outcome: WebPlayerOutcome.stopped);
      if (probe.reach != 2) {
        return await _handleStale(videoId, script, reason: 'refused', fallback: WebPlayerOutcome.cutOff, detail: 'probe=${probe.reach}', sw: sw, stopped: stopped);
      }

      _lastNothingToRenewSong = null;
      final size = probe.size ?? _parseInt(fmt['contentLength']);
      final sizePart = size != null && size > 0 ? ' size=$size' : '';
      logEvent(
        'resolve',
        'tier=webRemix vid=$videoId ok itag=18$sizePart script=${script.id} '
            'askMs=${askSw.elapsedMilliseconds} solveMs=$solveMs ms=${sw.elapsedMilliseconds}',
      );
      return WebPlayerResult(
        outcome: WebPlayerOutcome.ok,
        url: finalUrl,
        headers: const {'User-Agent': userAgent},
        detail: 'itag=18$sizePart script=${script.id}',
      );
    } catch (e) {
      final outcome = isNetworkError(e) ? WebPlayerOutcome.unreachable : WebPlayerOutcome.cutOff;
      return _logFail(videoId, outcome, 'type=${e.runtimeType}', _activeScript?.id ?? 'none', sw);
    }
  }

  /// Single renewal decision point for file refusal, reload text, or solver error.
  Future<WebPlayerResult> _handleStale(
    String videoId,
    _ScriptMeta usedScript, {
    required String reason,
    required WebPlayerOutcome fallback,
    required String detail,
    required Stopwatch sw,
    required bool Function() stopped,
  }) async {
    if (stopped()) return const WebPlayerResult(outcome: WebPlayerOutcome.stopped);
    if (_stuck) return _logFail(videoId, WebPlayerOutcome.noScript, 'stuck', usedScript.id, sw);
    if (_activeScript != null && _activeScript!.id != usedScript.id) {
      return _logFail(videoId, WebPlayerOutcome.outOfDate, detail, usedScript.id, sw);
    }
    if (_prepareFuture != null) {
      _renewing = true;
      return _logFail(videoId, WebPlayerOutcome.outOfDate, detail, usedScript.id, sw);
    }
    if (reason == 'solver') {
      if (_lastSolverRebuildAt != null && !_expired(_lastSolverRebuildAt!, _tenMinutes)) {
        _recordNothingToRenew(videoId);
        return _logFail(videoId, WebPlayerOutcome.noScript, detail, usedScript.id, sw);
      }
      _lastSolverRebuildAt = _now();
      logEvent('script', 'renew id=${usedScript.id} reason=solver');
      unawaited(_startPrepare(knownId: usedScript.id, renewing: true));
      return _logFail(videoId, WebPlayerOutcome.outOfDate, detail, usedScript.id, sw);
    }
    if (!_expired(usedScript.checkedAt, _tenMinutes)) {
      _recordNothingToRenew(videoId);
      return _logFail(videoId, fallback, detail, usedScript.id, sw);
    }
    final fetch = await _fetchScriptId();
    if (stopped()) return const WebPlayerResult(outcome: WebPlayerOutcome.stopped);
    if (_stuck) return _logFail(videoId, WebPlayerOutcome.noScript, 'stuck', usedScript.id, sw);
    if (fetch.unreachable) {
      return _logFail(videoId, WebPlayerOutcome.unreachable, 'iframe=unreachable', usedScript.id, sw);
    }
    if (_activeScript != null && _activeScript!.id != usedScript.id) {
      return _logFail(videoId, WebPlayerOutcome.outOfDate, detail, usedScript.id, sw);
    }
    if (_prepareFuture != null) {
      _renewing = true;
      return _logFail(videoId, WebPlayerOutcome.outOfDate, detail, usedScript.id, sw);
    }
    final latestId = fetch.id;
    if (latestId == null) {
      _recordNothingToRenew(videoId);
      return _logFail(videoId, WebPlayerOutcome.noScript, detail, usedScript.id, sw);
    }
    if (latestId == usedScript.id || _isBadId(latestId)) {
      logEvent('script', 'current id=$latestId');
      if (_activeScript != null && _activeScript!.id == usedScript.id) {
        _activeScript = _activeScript!.withCheckedAt(_now());
        await _persistMeta();
      }
      _recordNothingToRenew(videoId);
      return _logFail(videoId, fallback, detail, usedScript.id, sw);
    }
    logEvent('script', 'renew id=${usedScript.id} reason=$reason');
    unawaited(_startPrepare(knownId: latestId, renewing: true));
    return _logFail(videoId, WebPlayerOutcome.outOfDate, detail, usedScript.id, sw);
  }

  void _recordNothingToRenew(String videoId) {
    if (_lastNothingToRenewSong != null && _lastNothingToRenewSong != videoId) {
      _restingSince = _now();
      _lastNothingToRenewSong = null;
    } else {
      _lastNothingToRenewSong = videoId;
    }
  }

  WebPlayerResult _logFail(
    String videoId,
    WebPlayerOutcome outcome,
    String detail,
    String scriptId,
    Stopwatch sw,
  ) {
    logEvent(
      'resolve',
      'tier=webRemix vid=$videoId fail=${outcome.name}'
          '${detail.isNotEmpty ? ' $detail' : ''} script=$scriptId '
          'ms=${sw.elapsedMilliseconds}',
    );
    return WebPlayerResult(outcome: outcome, detail: detail);
  }

  Future<void> _startPrepare({String? knownId, required bool renewing}) {
    if (_disposed || _stuck) return Future<void>.value();
    final existing = _prepareFuture;
    if (existing != null) {
      if (renewing) _renewing = true;
      return existing;
    }
    if (renewing) _renewing = true;
    final fut = _prepareScript(knownId: knownId);
    _prepareFuture = fut;
    return fut.whenComplete(() {
      if (identical(_prepareFuture, fut)) {
        _prepareFuture = null;
        _renewing = false;
      }
    });
  }

  Future<({String? id, bool unreachable})> _fetchScriptId() {
    final existing = _iframeFuture;
    if (existing != null) return existing;
    final fut = () async {
      try {
        final res = await _dio.get<String>(
          _iframeApiUrl,
          options: Options(responseType: ResponseType.plain, headers: const {'User-Agent': userAgent}),
        );
        return (id: _scriptIdPattern.firstMatch(res.data ?? '')?.group(1), unreachable: false);
      } catch (e) {
        return (id: null, unreachable: isNetworkError(e));
      }
    }();
    _iframeFuture = fut;
    return fut.whenComplete(() {
      if (identical(_iframeFuture, fut)) _iframeFuture = null;
    });
  }

  Future<void> _prepareScript({String? knownId}) async {
    final sw = Stopwatch()..start();
    try {
      String? id = knownId;
      if (id == null) {
        final fetch = await _fetchScriptId();
        if (fetch.unreachable) {
          logEvent('script', 'fail=unreachable stage=iframeApi ms=${sw.elapsedMilliseconds}');
          return;
        }
        id = fetch.id;
      }
      if (id == null || id.isEmpty || _isBadId(id)) {
        _markCheckDone();
        await _persistMeta();
        if (id == null || id.isEmpty) logEvent('script', 'fail=noId ms=${sw.elapsedMilliseconds}');
        return;
      }

      final dir = await _directoryProvider();
      await dir.create(recursive: true);
      final previousName = _activeScript?.preparedFile.uri.pathSegments.last;
      final preparedName = 'player_$id.js';
      final preparedFile = File('${dir.path}/$preparedName');
      var downloaded = 0;
      var notUnderstood = 0;

      for (final variant in _variants) {
        if (_disposed || _stuck) return;
        final rawFile = File('${dir.path}/raw_${id}_$variant.${DateTime.now().microsecondsSinceEpoch}.js');
        var deferRawDelete = false;
        try {
          final dl = await _downloadVariant(id, variant, rawFile);
          if (dl.status == _DlStatus.unreachable) {
            logEvent('script', 'fail=unreachable id=$id variant=$variant ${dl.detail} ms=${sw.elapsedMilliseconds}');
            return;
          }
          if (dl.status == _DlStatus.otherError) {
            _markCheckDone();
            await _persistMeta();
            logEvent('script', 'fail=download id=$id variant=$variant ${dl.detail} ms=${sw.elapsedMilliseconds}');
            return;
          }
          if (dl.status == _DlStatus.notFound) continue;

          downloaded++;
          final sts = await _awaitEngine(
            'prepare',
            _prepareTimeout,
            () => _solver.prepare(player: rawFile, prepared: preparedFile),
            sw,
            onLateDone: () async {
              await _tryDelete(rawFile);
              if (_activeScript?.preparedFile.path != preparedFile.path) {
                await _tryDelete(preparedFile);
              }
            },
          );
          if (_disposed || _stuck) return;
          _activeScript = _ScriptMeta(
            id: id,
            sts: sts,
            solverVersion: _solver.version,
            checkedAt: _now(),
            preparedFile: preparedFile,
          );
          _noScriptCheckedAt = null;
          await _persistMeta();
          await _cleanupOldScripts(dir, keepName: preparedName, previousName: previousName);
          logEvent('script', 'ready id=$id sts=$sts source=network ms=${sw.elapsedMilliseconds}');
          return;
        } on TimeoutException {
          deferRawDelete = true;
          return;
        } on PlayerScriptNotUnderstood {
          notUnderstood++;
          if (_activeScript?.preparedFile.path != preparedFile.path) await _tryDelete(preparedFile);
        } catch (e) {
          if (_activeScript?.preparedFile.path != preparedFile.path) await _tryDelete(preparedFile);
          if (isNetworkError(e)) {
            logEvent('script', 'fail=unreachable id=$id variant=$variant ms=${sw.elapsedMilliseconds}');
            return;
          }
          _markCheckDone();
          await _persistMeta();
          logEvent('script', 'fail=prepare id=$id variant=$variant type=${e.runtimeType} ms=${sw.elapsedMilliseconds}');
          return;
        } finally {
          if (!deferRawDelete) await _tryDelete(rawFile);
        }
      }

      if (downloaded == 0 &&
          knownId != null &&
          _activeScript != null &&
          _activeScript!.id == knownId) {
        _activeScript = null;
        _noScriptCheckedAt = null;
        await _persistMeta();
        logEvent('script', 'fail=gone id=$id ms=${sw.elapsedMilliseconds}');
        return;
      }
      if (downloaded > 0 && notUnderstood == downloaded) {
        _badIds[id] = _now();
      }
      _markCheckDone();
      await _persistMeta();
      logEvent('script', 'fail=noScript id=$id ms=${sw.elapsedMilliseconds}');
    } catch (e) {
      if (!isNetworkError(e)) {
        _markCheckDone();
        await _persistMeta();
      }
      logEvent('script', 'fail=exception type=${e.runtimeType} ms=${sw.elapsedMilliseconds}');
    }
  }

  void _markCheckDone() {
    final now = _now();
    if (_activeScript != null) {
      _activeScript = _activeScript!.withCheckedAt(now);
    } else {
      _noScriptCheckedAt = now;
    }
  }

  Future<({_DlStatus status, String detail})> _downloadVariant(
    String id,
    String variant,
    File target,
  ) async {
    final url = 'https://www.youtube.com/s/player/$id/$variant/en_US/base.js';
    final Response<ResponseBody> res;
    try {
      res = await _dio.get<ResponseBody>(
        url,
        options: Options(
          responseType: ResponseType.stream,
          headers: const {'User-Agent': userAgent},
          validateStatus: (_) => true,
        ),
      );
    } catch (e) {
      return (status: isNetworkError(e) ? _DlStatus.unreachable : _DlStatus.otherError, detail: 'type=${e.runtimeType}');
    }
    final body = res.data;
    final code = res.statusCode;
    if (code != 200 || body == null) {
      if (body != null) await body.stream.listen(null).cancel();
      return (status: code == 404 ? _DlStatus.notFound : _DlStatus.otherError, detail: 'status=${code ?? 'none'}');
    }
    final readTimeout = _dio.options.receiveTimeout ?? const Duration(seconds: 12);
    final sink = target.openWrite();
    try {
      await for (final chunk in body.stream.timeout(readTimeout)) {
        sink.add(chunk);
      }
      await sink.flush();
      return (status: _DlStatus.ok, detail: '');
    } catch (e) {
      return (status: isNetworkError(e) ? _DlStatus.unreachable : _DlStatus.otherError, detail: 'type=${e.runtimeType}');
    } finally {
      await sink.close();
    }
  }

  Future<void> _ensureDiskLoaded() async {
    if (_diskLoaded) return;
    _diskLoaded = true;
    final sw = Stopwatch()..start();
    try {
      final dir = await _directoryProvider();
      final metaFile = File('${dir.path}/$_metaFileName');
      if (!await metaFile.exists()) return;
      final decoded = jsonDecode(await metaFile.readAsString());
      if (decoded is! Map<String, dynamic>) return;

      if (decoded['badSolverVersion'] == _solver.version && decoded['badIds'] is Map) {
        for (final entry in (decoded['badIds'] as Map).entries) {
          final key = entry.key;
          final rawAt = entry.value;
          if (key is! String || key.isEmpty || rawAt is! String) continue;
          final at = DateTime.tryParse(rawAt);
          if (at != null && !_expired(at, _dailyInterval)) _badIds[key] = at;
        }
      }

      final id = decoded['id'];
      final sts = decoded['sts'];
      final fileName = decoded['file'];
      final checkedAt = decoded['checkedAt'] is String
          ? DateTime.tryParse(decoded['checkedAt'] as String)
          : null;
      if (id is! String || id.isEmpty || sts is! int || sts <= 0 ||
          decoded['solverVersion'] != _solver.version ||
          fileName is! String || fileName.isEmpty || checkedAt == null) {
        return;
      }
      final preparedFile = File('${dir.path}/$fileName');
      if (!await preparedFile.exists() || await preparedFile.length() == 0) return;

      _activeScript = _ScriptMeta(
        id: id,
        sts: sts,
        solverVersion: _solver.version,
        checkedAt: checkedAt,
        preparedFile: preparedFile,
      );
      logEvent('script', 'ready id=$id sts=$sts source=disk ms=${sw.elapsedMilliseconds}');
    } catch (_) {}
  }

  Future<void> _persistMeta() async {
    try {
      _pruneBadIds();
      final dir = await _directoryProvider();
      await dir.create(recursive: true);
      final metaFile = File('${dir.path}/$_metaFileName');
      final tmp = File('${metaFile.path}.tmp.${DateTime.now().microsecondsSinceEpoch}');
      final script = _activeScript;
      await tmp.writeAsString(
        jsonEncode({
          if (script != null) ...{
            'id': script.id,
            'sts': script.sts,
            'solverVersion': script.solverVersion,
            'checkedAt': script.checkedAt.toUtc().toIso8601String(),
            'file': script.preparedFile.uri.pathSegments.last,
          },
          if (_badIds.isNotEmpty) ...{
            'badSolverVersion': _solver.version,
            'badIds': {for (final e in _badIds.entries) e.key: e.value.toUtc().toIso8601String()},
          },
        }),
        flush: true,
      );
      await tmp.rename(metaFile.path);
    } catch (_) {}
  }

  Future<void> _cleanupOldScripts(
    Directory dir, {
    required String keepName,
    String? previousName,
  }) async {
    try {
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        if (name == keepName || name == previousName || name == _metaFileName) continue;
        await _tryDelete(entity);
      }
    } catch (_) {}
  }

  static Future<void> _tryDelete(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  /// Replaces `n` and adds/replaces [sigParam] while leaving all other query
  /// parameters untouched.
  static String applySolvedParams(
    String rawUrl, {
    String? solvedN,
    String sigParam = 'signature',
    String? solvedSig,
  }) {
    if (solvedN == null && solvedSig == null) return rawUrl;
    final hashIdx = rawUrl.indexOf('#');
    final fragment = hashIdx >= 0 ? rawUrl.substring(hashIdx) : '';
    final withoutHash = hashIdx >= 0 ? rawUrl.substring(0, hashIdx) : rawUrl;
    final qIdx = withoutHash.indexOf('?');
    final base = qIdx >= 0 ? withoutHash.substring(0, qIdx) : withoutHash;
    final query = qIdx >= 0 ? withoutHash.substring(qIdx + 1) : '';
    final parts = query.isEmpty ? <String>[] : query.split('&');
    final encodedSigParam = Uri.encodeQueryComponent(sigParam);

    var replacedN = false;
    var replacedSig = false;
    for (var i = 0; i < parts.length; i++) {
      final eq = parts[i].indexOf('=');
      final key = eq < 0 ? parts[i] : parts[i].substring(0, eq);
      if (solvedN != null && key == 'n') {
        parts[i] = 'n=${Uri.encodeQueryComponent(solvedN)}';
        replacedN = true;
      } else if (solvedSig != null && key == encodedSigParam) {
        parts[i] = '$encodedSigParam=${Uri.encodeQueryComponent(solvedSig)}';
        replacedSig = true;
      }
    }
    if (solvedN != null && !replacedN) parts.add('n=${Uri.encodeQueryComponent(solvedN)}');
    if (solvedSig != null && !replacedSig) parts.add('$encodedSigParam=${Uri.encodeQueryComponent(solvedSig)}');
    return '$base?${parts.join('&')}$fragment';
  }

  static Map<String, dynamic>? _findItag18(Map<String, dynamic>? data) {
    final formats = data?['streamingData']?['formats'];
    if (formats is! List) return null;
    for (final item in formats) {
      if (item is Map && (item['itag'] == 18 || item['itag'] == '18')) {
        return item is Map<String, dynamic> ? item : Map<String, dynamic>.from(item);
      }
    }
    return null;
  }

  static ({String url, String? n, String? signature, String sp})? _parseFormat(
    Map<String, dynamic> fmt,
  ) {
    String? rawUrl = fmt['url'] as String?;
    String? sig;
    var sp = 'signature';
    if (rawUrl == null || rawUrl.isEmpty) {
      final cipher = fmt['signatureCipher'] as String?;
      if (cipher == null || cipher.isEmpty) return null;
      final params = Uri.splitQueryString(cipher);
      rawUrl = params['url'];
      sig = params['s'];
      if (params['sp'] != null && params['sp']!.isNotEmpty) sp = params['sp']!;
    }
    if (rawUrl == null || rawUrl.isEmpty) return null;
    final n = Uri.tryParse(rawUrl)?.queryParameters['n'];
    return (
      url: rawUrl,
      n: n != null && n.isNotEmpty ? n : null,
      signature: sig != null && sig.isNotEmpty ? sig : null,
      sp: sp,
    );
  }

  static int? _parseInt(Object? raw) =>
      raw is int ? raw : int.tryParse(raw?.toString() ?? '');

  static String? _extractReason(Map<String, dynamic>? playability) {
    final reason = playability?['reason'];
    if (reason is String && reason.trim().isNotEmpty) return reason.trim();
    final messages = playability?['messages'];
    if (messages is List && messages.isNotEmpty && messages.first is String) {
      final first = (messages.first as String).trim();
      if (first.isNotEmpty) return first;
    }
    return null;
  }

  static String _formatStatus(String? status, String? reason) {
    final st = status != null && status.isNotEmpty ? status : 'unknown';
    if (reason == null || reason.isEmpty) return 'status=$st';
    final clean = reason.replaceAll(RegExp(r'\s+'), ' ').trim();
    return 'status=$st reason="${clean.length <= 80 ? clean : clean.substring(0, 80)}"';
  }

  void dispose() {
    _disposed = true;
    if (_ownsDio) _dio.close(force: true);
  }
}

enum _DlStatus { ok, notFound, otherError, unreachable }
