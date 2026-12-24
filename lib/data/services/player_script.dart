import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'javascript_core.dart';

/// Thrown when a downloaded YouTube player script cannot be understood by this
/// solver version (missing timestamp, rejected by solver, or failed self-test).
class PlayerScriptNotUnderstood implements Exception {
  const PlayerScriptNotUnderstood(this.message);

  final String message;

  @override
  String toString() => 'PlayerScriptNotUnderstood: $message';
}

abstract class PlayerScriptSolver {
  /// A script prepared by another solver version is not reused.
  String get version;

  /// Checks that this solver understands [player], writes the reusable form to
  /// [prepared] and returns the script's signatureTimestamp.
  Future<int> prepare({required File player, required File prepared});

  Future<({String? n, String? signature})> solve(
    File prepared, {
    String? n,
    String? signature,
  });
}

/// Runs the bundled yt-dlp/ejs solver inside JavaScriptCore on a worker isolate.
class JavaScriptCoreSolver implements PlayerScriptSolver {
  static const String solverVersion = 'ejs-0.9.0';
  static const String _libAssetPath = 'assets/js/ejs/yt.solver.lib.min.js';
  static const String _coreAssetPath = 'assets/js/ejs/yt.solver.core.min.js';
  static const Duration _prepareEngineLimit = Duration(seconds: 25);
  static const Duration _solveEngineLimit = Duration(seconds: 8);

  static const String _bootstrapPolyfill =
      'if (typeof structuredClone !== "function") { '
      'globalThis.structuredClone = function (x) { return JSON.parse(JSON.stringify(x)); }; '
      '}';
  static const String _requireShim =
      'var require = function (name) { return (lib.lib || lib)[name]; };';

  static const String _selfTestN = 'ZdZIqFPQK-Ty8wId';
  static const String _selfTestSig =
      'gN7a-hudCuAuPH6fByOk1_GNXN0yNMHShjZXS2VOgsEItAJz0tipeavEOmNdYN-wUtcEqD3bCXjc0iyKfAyZxCBGgIARwsSdQfJ2CJtt';

  static final RegExp _stsPattern =
      RegExp(r'(?:signatureTimestamp|sts)[=:](\d{5,8})');

  JavaScriptCoreSolver({
    required this._loadAsset,
    this._libraryPath,
  });

  final Future<String> Function(String assetPath) _loadAsset;
  final String? _libraryPath;

  Future<({String lib, String core})>? _assetsFuture;

  @override
  String get version => solverVersion;

  Future<({String lib, String core})> _ensureAssets() {
    return _assetsFuture ??= () async {
      final results = await Future.wait([
        _loadAsset(_libAssetPath),
        _loadAsset(_coreAssetPath),
      ]);
      return (lib: results[0], core: results[1]);
    }().catchError((Object e, StackTrace st) {
      _assetsFuture = null;
      Error.throwWithStackTrace(e, st);
    });
  }

  @override
  Future<int> prepare({required File player, required File prepared}) async {
    final assets = await _ensureAssets();
    return _spawnPrepare(
      playerPath: player.path,
      preparedPath: prepared.path,
      libSource: assets.lib,
      coreSource: assets.core,
      libraryPath: _libraryPath,
    );
  }

  @override
  Future<({String? n, String? signature})> solve(
    File prepared, {
    String? n,
    String? signature,
  }) async {
    if (n == null && signature == null) {
      return (n: null, signature: null);
    }
    final assets = await _ensureAssets();
    return _spawnSolve(
      preparedPath: prepared.path,
      n: n,
      signature: signature,
      libSource: assets.lib,
      coreSource: assets.core,
      libraryPath: _libraryPath,
    );
  }

  static Future<int> _spawnPrepare({
    required String playerPath,
    required String preparedPath,
    required String libSource,
    required String coreSource,
    required String? libraryPath,
  }) =>
      Isolate.run(
        () => _prepareInIsolate(
          playerPath: playerPath,
          preparedPath: preparedPath,
          libSource: libSource,
          coreSource: coreSource,
          libraryPath: libraryPath,
        ),
      );

  static Future<({String? n, String? signature})> _spawnSolve({
    required String preparedPath,
    required String? n,
    required String? signature,
    required String libSource,
    required String coreSource,
    required String? libraryPath,
  }) =>
      Isolate.run(
        () => _solveInIsolate(
          preparedPath: preparedPath,
          n: n,
          signature: signature,
          libSource: libSource,
          coreSource: coreSource,
          libraryPath: libraryPath,
        ),
      );

  static void _bootEngine(
    JavaScriptCore jsc, {
    required String libSource,
    required String coreSource,
  }) {
    jsc.run(_bootstrapPolyfill);
    jsc.run(libSource);
    jsc.run(_requireShim);
    jsc.run(coreSource);
  }

  static int _prepareInIsolate({
    required String playerPath,
    required String preparedPath,
    required String libSource,
    required String coreSource,
    required String? libraryPath,
  }) {
    final playerText = File(playerPath).readAsStringSync();
    final stsMatch = _stsPattern.firstMatch(playerText);
    final sts = stsMatch == null ? null : int.tryParse(stsMatch.group(1)!);
    if (sts == null) {
      throw const PlayerScriptNotUnderstood(
        'Player script has no signatureTimestamp',
      );
    }

    final jsc = JavaScriptCore.open(
      libraryPath: libraryPath,
      executionTimeLimit: _prepareEngineLimit,
    );
    try {
      _bootEngine(jsc, libSource: libSource, coreSource: coreSource);
      jsc.setString('__senritsuPlayer', playerText);
      jsc.setString(
        '__senritsuRequests',
        jsonEncode([
          {'type': 'n', 'challenges': [_selfTestN]},
          {'type': 'sig', 'challenges': [_selfTestSig]},
        ]),
      );
      try {
        jsc.run(
          'globalThis.__senritsuRes = jsc.default({'
          'type: "player", '
          'player: __senritsuPlayer, '
          'output_preprocessed: true, '
          'requests: JSON.parse(__senritsuRequests)'
          '}); '
          'globalThis.__senritsuMeta = JSON.stringify({'
          'type: __senritsuRes && __senritsuRes.type, '
          'error: __senritsuRes && __senritsuRes.error, '
          'responses: __senritsuRes && __senritsuRes.responses, '
          'hasPreprocessed: typeof (__senritsuRes && __senritsuRes.preprocessed_player) === "string" '
          '&& __senritsuRes.preprocessed_player.length > 0'
          '});',
        );
      } on JavaScriptCoreException catch (e) {
        if (e.message.toLowerCase().contains('terminated')) rethrow;
        throw PlayerScriptNotUnderstood('Solver threw on player script: ${e.message}');
      }
      final meta = jsonDecode(jsc.readString('__senritsuMeta'));
      if (meta is! Map<String, dynamic> ||
          meta['type'] != 'result' ||
          meta['hasPreprocessed'] != true) {
        throw PlayerScriptNotUnderstood(
          'Solver rejected player script: ${meta is Map ? meta['error'] : 'bad output'}',
        );
      }
      final responses = meta['responses'];
      if (responses is! List || responses.length < 2) {
        throw const PlayerScriptNotUnderstood(
          'Solver returned incomplete self-test responses',
        );
      }
      _requireChangedAnswer(responses[0], _selfTestN, 'n');
      _requireChangedAnswer(responses[1], _selfTestSig, 'sig');

      jsc.run('globalThis.__senritsuOut = __senritsuRes.preprocessed_player;');
      final preprocessed = jsc.readString('__senritsuOut');
      if (preprocessed.isEmpty) {
        throw const PlayerScriptNotUnderstood(
          'Solver produced empty preprocessed script',
        );
      }

      final target = File(preparedPath);
      target.parent.createSync(recursive: true);
      final tmp = File(
        '$preparedPath.tmp.$pid.${DateTime.now().microsecondsSinceEpoch}',
      );
      try {
        tmp.writeAsStringSync(preprocessed, flush: true);
        tmp.renameSync(preparedPath);
      } catch (_) {
        if (tmp.existsSync()) {
          try {
            tmp.deleteSync();
          } catch (_) {}
        }
        rethrow;
      }
      return sts;
    } finally {
      jsc.close();
    }
  }

  static void _requireChangedAnswer(
    Object? rawResponse,
    String challenge,
    String kind,
  ) {
    if (rawResponse is! Map || rawResponse['type'] != 'result') {
      final err = rawResponse is Map ? rawResponse['error'] : null;
      throw PlayerScriptNotUnderstood(
        'Solver failed $kind self-test: ${err ?? 'error'}',
      );
    }
    final data = rawResponse['data'];
    final answer = data is Map ? data[challenge] : null;
    if (answer is! String || answer.isEmpty || answer == challenge) {
      throw PlayerScriptNotUnderstood(
        'Solver did not transform $kind self-test challenge',
      );
    }
  }

  static ({String? n, String? signature}) _solveInIsolate({
    required String preparedPath,
    required String? n,
    required String? signature,
    required String libSource,
    required String coreSource,
    required String? libraryPath,
  }) {
    final preparedText = File(preparedPath).readAsStringSync();
    final requests = <Map<String, dynamic>>[
      if (n != null) {'type': 'n', 'challenges': [n]},
      if (signature != null) {'type': 'sig', 'challenges': [signature]},
    ];

    final jsc = JavaScriptCore.open(
      libraryPath: libraryPath,
      executionTimeLimit: _solveEngineLimit,
    );
    try {
      _bootEngine(jsc, libSource: libSource, coreSource: coreSource);
      jsc.setString('__senritsuPreprocessed', preparedText);
      jsc.setString('__senritsuRequests', jsonEncode(requests));
      jsc.run(
        'globalThis.__senritsuOut = JSON.stringify(jsc.default({'
        'type: "preprocessed", '
        'preprocessed_player: __senritsuPreprocessed, '
        'requests: JSON.parse(__senritsuRequests)'
        '}));',
      );
      final out = jsonDecode(jsc.readString('__senritsuOut'));
      if (out is! Map<String, dynamic> || out['type'] != 'result') {
        throw StateError(
          'Solver failed: ${out is Map ? out['error'] : 'bad output'}',
        );
      }
      final responses = out['responses'];
      if (responses is! List || responses.length != requests.length) {
        throw StateError('Solver returned unexpected response count');
      }

      var cursor = 0;
      String? solvedN;
      String? solvedSig;
      if (n != null) {
        solvedN = _extractAnswer(responses[cursor++], n, 'n');
      }
      if (signature != null) {
        solvedSig = _extractAnswer(responses[cursor++], signature, 'sig');
      }
      return (n: solvedN, signature: solvedSig);
    } finally {
      jsc.close();
    }
  }

  static String _extractAnswer(
    Object? rawResponse,
    String challenge,
    String kind,
  ) {
    if (rawResponse is! Map || rawResponse['type'] != 'result') {
      final err = rawResponse is Map ? rawResponse['error'] : null;
      throw StateError('Solver error for $kind: ${err ?? 'unknown'}');
    }
    final data = rawResponse['data'];
    final answer = data is Map ? data[challenge] : null;
    if (answer is! String || answer.isEmpty) {
      throw StateError('Solver returned empty answer for $kind');
    }
    return answer;
  }
}
