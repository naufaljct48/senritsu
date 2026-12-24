import 'dart:async';
import 'dart:io';
import 'dart:math' show min;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';
import '../../core/app_log.dart';
import 'audio_range.dart';

/// Why a track could not be resolved or served, as far as the app knows.
enum StreamFailure {
  expired,
  refused,
  unavailable,
  noConnection,
  timedOut,
  fileMissing,
}

class _DownloadJob {
  final String videoId;
  final bool lowQuality;
  final File partFile;
  final File finalFile;
  final Uri upstreamUri;
  final Map<String, String> headers;
  int? totalLength;
  String contentType;

  int bytesWritten = 0;
  bool isCompleted = false;
  bool hasError = false;
  StreamFailure? failure;
  final StreamController<void> _progress = StreamController<void>.broadcast();

  _DownloadJob({
    required this.videoId,
    this.lowQuality = false,
    required this.partFile,
    required this.finalFile,
    required this.upstreamUri,
    required this.headers,
    this.totalLength,
    this.contentType = 'audio/mp4',
  });

  Stream<void> get onProgress => _progress.stream;

  void notify() {
    if (!_progress.isClosed) _progress.add(null);
  }

  void closeNotifier() {
    if (!_progress.isClosed) _progress.close();
  }
}

class _ProxiedTarget {
  final String videoId;
  /// Saver-quality target: may be served from, and downloads into, the
  /// `.lo.audio` cache file.
  final bool lowQuality;
  /// Null for a cached-only target: it is served from local files only.
  final Uri? upstreamUri;
  final Map<String, String> headers;
  int? totalLength;
  String contentType;

  _ProxiedTarget({
    required this.videoId,
    this.lowQuality = false,
    this.upstreamUri,
    required this.headers,
    this.totalLength,
    this.contentType = 'audio/mp4',
  });
}

/// Local loopback HTTP server (`127.0.0.1`) with TWO cleanly separated storage buckets:
///
/// 1. **Temporary Stream Cache (`tmp/senritsu_audio_cache/`)**:
///    - Progressive cache while streaming so `-15s`/`+15s` seeking is instant.
///    - Auto-cleaned by LRU when exceeding `maxCacheBytes` (user configurable: 250MB-2GB).
///
/// 2. **Permanent Offline Downloads (`Documents/senritsu_downloads/`)**:
///    - Tracks & playlists explicitly downloaded by the user.
///    - NEVER auto-cleared by LRU cache, "Clear Stream Cache", or iOS temp purges.
class LocalStreamProxy {
  int _maxCacheBytes = 500 * 1024 * 1024; // Default 500 MB LRU cap

  HttpServer? _server;
  int? _port;
  Future<void>? _starting;
  Directory? _cacheDir;
  Directory? _downloadsDir;

  /// Directories default to path_provider's; tests pass their own.
  /// [idleTimeout]: upstream stall limit; no response headers / no body bytes
  /// for this long fails the download job.
  LocalStreamProxy({
    this._cacheDir,
    this._downloadsDir,
    this._idleTimeout = const Duration(seconds: 30),
  });
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 12);
  final Duration _idleTimeout;
  static const _selfCheckTimeout = Duration(seconds: 1);
  static const _serveChunk = 256 * 1024;
  final Map<String, _ProxiedTarget> _targets = {};
  final Map<String, _DownloadJob> _activeDownloads = {};
  final Map<String, StreamFailure> _failures = {};
  int _counter = 0;

  /// A stream request for this videoId got an error response, or its response
  /// was cut short because the download failed.
  void Function(String videoId)? onRequestFailed;

  /// Why the last stream of [videoId] failed; cleared when it is registered
  /// again or downloads completely.
  StreamFailure? failureFor(String videoId) => _failures[videoId];

  static final Map<String, String> _lastLocalBuckets = {};

  /// Storage bucket matched by the most recent cached-only registration for [videoId].
  static String? lastLocalBucket(String videoId) => _lastLocalBuckets[videoId];

  String _bucketOf(File file) {
    if (_downloadsDir != null && file.parent.path == _downloadsDir!.path) {
      return 'download';
    }
    return file.path.endsWith('.lo.audio') ? 'saver cache' : 'cache';
  }

  void setMaxCacheMb(int mb) {
    _maxCacheBytes = mb.clamp(100, 4096) * 1024 * 1024;
    unawaited(_enforceLruLimit());
  }

  /// Binds the loopback server, or rebinds it when it no longer answers: iOS
  /// may reclaim a suspended app's listening socket, leaving it deaf after the
  /// app resumes (Apple TN2277). Call before mpv (re)connects.
  Future<void> ensureStarted() =>
      _starting ??= _ensureServing().whenComplete(() => _starting = null);

  Future<void> _ensureServing() async {
    _cacheDir ??= await _initCacheDir();
    _downloadsDir ??= await _initDownloadsDir();
    final port = _port;
    if (_server != null && port != null && await _answers(port)) return;

    final isRebind = _server != null || port != null;
    final old = _server;
    _server = null;
    try {
      await old?.close().timeout(_selfCheckTimeout);
    } catch (_) {}
    HttpServer? server;
    if (port != null) {
      // The same port keeps the URL mpv holds for the open track valid.
      try {
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      } catch (_) {}
    }
    server ??= await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handleRequest, onError: (Object _) {});
    _server = server;
    _port = server.port;
    if (isRebind) {
      logEvent(
        'proxy',
        'rebind reason=selfCheckFailed prevPort=${port ?? 'none'} port=${server.port}',
      );
    } else {
      logEvent('proxy', 'bind port=${server.port}');
    }
  }

  Future<bool> _answers(int port) async {
    Socket? socket;
    try {
      socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: _selfCheckTimeout,
      );
      socket.write('GET /ping HTTP/1.0\r\n\r\n');
      return (await socket.first.timeout(_selfCheckTimeout)).isNotEmpty;
    } catch (_) {
      return false;
    } finally {
      socket?.destroy();
    }
  }

  String _url(String key) => 'http://127.0.0.1:$_port/stream/$key';

  @visibleForTesting
  Future<void> debugCloseServerSocket() async {
    await _server?.close(force: true);
  }

  Future<Directory> _initCacheDir() async {
    final tmp = await getTemporaryDirectory();
    final dir =
        Directory('${tmp.path}${Platform.pathSeparator}senritsu_audio_cache');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    // One-time cache migration (v2): purge any truncated 1-minute temp cache files
    // from older builds so tracks never replay truncated clips. Permanent Offline Downloads untouched!
    final marker = File('${dir.path}${Platform.pathSeparator}.cache_v2_ok');
    if (!await marker.exists()) {
      await for (final entity in dir.list()) {
        if (entity is File &&
            (entity.path.endsWith('.audio') || entity.path.endsWith('.part'))) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
      try {
        await marker.writeAsString('ok');
      } catch (_) {}
    }
    return dir;
  }

  Future<Directory> _initDownloadsDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir =
        Directory('${docs.path}${Platform.pathSeparator}senritsu_downloads');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  String _safeId(String videoId) =>
      videoId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  // Saver-quality cache files are `<safeId>.lo.audio` / `.lo.part`. `_safeId`
  // has no dots, so they never collide with a normal file, and the LRU, stats,
  // clear and migration code (all `.audio` / `.part` suffix matches) cover them.
  File _cacheFinalFile(String videoId, {bool low = false}) => File(
        '${_cacheDir!.path}${Platform.pathSeparator}${_safeId(videoId)}${low ? '.lo' : ''}.audio',
      );

  File _cachePartFile(String videoId, {bool low = false}) => File(
        '${_cacheDir!.path}${Platform.pathSeparator}${_safeId(videoId)}${low ? '.lo' : ''}.part',
      );

  String _jobKey(String videoId, bool low) => low ? '$videoId|lo' : videoId;

  File _downloadFinalFile(String videoId) => File(
        '${_downloadsDir!.path}${Platform.pathSeparator}${_safeId(videoId)}.audio',
      );

  File _downloadPartFile(String videoId) => File(
        '${_downloadsDir!.path}${Platform.pathSeparator}${_safeId(videoId)}.part',
      );

  /// Permanent download → normal cache file → saver cache file (only when
  /// [allowLowQuality], i.e. data saver is active).
  Future<File?> _findExistingLocalFile(
    String videoId, {
    bool allowLowQuality = false,
  }) async {
    _downloadsDir ??= await _initDownloadsDir();
    final perm = _downloadFinalFile(videoId);
    if (await perm.exists() && (await perm.length()) > 4096) return perm;

    _cacheDir ??= await _initCacheDir();
    final cached = _cacheFinalFile(videoId);
    if (await cached.exists() && (await cached.length()) > 4096) return cached;

    if (allowLowQuality) {
      final low = _cacheFinalFile(videoId, low: true);
      if (await low.exists() && (await low.length()) > 4096) return low;
    }

    return null;
  }

  Future<bool> isCached(String videoId, {bool allowLowQuality = false}) async =>
      (await _findExistingLocalFile(
        videoId,
        allowLowQuality: allowLowQuality,
      )) !=
      null;

  Future<bool> isDownloadedOffline(String videoId) async {
    _downloadsDir ??= await _initDownloadsDir();
    final perm = _downloadFinalFile(videoId);
    return await perm.exists() && (await perm.length()) > 4096;
  }

  Future<Set<String>> listDownloadedIds() async {
    try {
      final dir = _downloadsDir ?? await _initDownloadsDir();
      final ids = <String>{};
      await for (final entity in dir.list()) {
        if (entity is File && entity.path.endsWith('.audio')) {
          final name = entity.uri.pathSegments.last;
          ids.add(name.substring(0, name.length - '.audio'.length));
        }
      }
      return ids;
    } catch (_) {
      return {};
    }
  }

  /// Serves an already-downloaded or cached local track with ZERO network calls.
  Future<String?> registerCachedOnly(
    String videoId, {
    bool allowLowQuality = false,
  }) async {
    await ensureStarted();
    final existing = await _findExistingLocalFile(
      videoId,
      allowLowQuality: allowLowQuality,
    );
    if (existing == null) return null;

    _failures.remove(videoId);
    final key = 'c${++_counter}';
    final len = await existing.length();
    final bucket = _bucketOf(existing);
    if (_lastLocalBuckets.length >= 16) {
      _lastLocalBuckets.remove(_lastLocalBuckets.keys.first);
    }
    _lastLocalBuckets[videoId] = bucket;
    _targets[key] = _ProxiedTarget(
      videoId: videoId,
      lowQuality: allowLowQuality,
      headers: const {},
      totalLength: len,
    );
    logEvent(
      'proxy',
      'register key=$key port=$_port vid=$videoId mode=cached-only '
          'quality=${allowLowQuality ? 'saver' : 'normal'} '
          'bucket=$bucket bytes=$len',
    );
    // Touch mtime if it's in the temporary stream cache (LRU)
    if (existing.path.startsWith(_cacheDir!.path)) {
      unawaited(existing.setLastModified(DateTime.now()).catchError((_) => existing));
    }
    return _url(key);
  }

  /// Registers a track for playback and kicks off progressive caching immediately.
  /// [lowQuality]: [upstreamUrl] is a saver-quality stream; it is cached as
  /// `.lo.audio`, and an existing `.lo.audio` may be served instead.
  Future<String> registerTrack({
    required String videoId,
    required String upstreamUrl,
    Map<String, String> headers = const {},
    bool lowQuality = false,
  }) async {
    await ensureStarted();
    _failures.remove(videoId);
    final key = 's${++_counter}';
    if (_targets.length > 24) {
      _targets.remove(_targets.keys.first);
    }

    final uri = Uri.parse(upstreamUrl);
    final clenParam = int.tryParse(uri.queryParameters['clen'] ?? '');
    final mimeParam = uri.queryParameters['mime'] ?? 'audio/mp4';

    final target = _ProxiedTarget(
      videoId: videoId,
      lowQuality: lowQuality,
      upstreamUri: uri,
      headers: headers,
      totalLength: clenParam != null && clenParam > 0 ? clenParam : null,
      contentType: mimeParam,
    );
    _targets[key] = target;

    final existing = await _findExistingLocalFile(
      videoId,
      allowLowQuality: lowQuality,
    );
    if (existing != null) {
      final len = await existing.length();
      target.totalLength = len;
      logEvent(
        'proxy',
        'register key=$key port=$_port vid=$videoId mode=stream '
            'quality=${lowQuality ? 'saver' : 'normal'} '
            'existing=${_bucketOf(existing)} bytes=$len',
      );
      if (existing.path.startsWith(_cacheDir!.path)) {
        unawaited(existing.setLastModified(DateTime.now()).catchError((_) => existing));
      }
    } else {
      logEvent(
        'proxy',
        'register key=$key port=$_port vid=$videoId mode=stream '
            'quality=${lowQuality ? 'saver' : 'normal'} '
            '${describeStreamUri(uri)}',
      );
      _startBackgroundDownload(target, permanent: false);
    }

    return _url(key);
  }

  /// Downloads a track into Permanent Offline Storage (`Documents/senritsu_downloads/`).
  /// Never auto-cleared by LRU stream cache.
  Future<bool> downloadOffline({
    required String videoId,
    required String upstreamUrl,
    Map<String, String> headers = const {},
  }) async {
    await ensureStarted();
    final permFile = _downloadFinalFile(videoId);
    if (await permFile.exists() && (await permFile.length()) > 4096) {
      return true;
    }

    // Fast-path: if already in temporary stream cache, copy directly to Permanent storage!
    final cachedFile = _cacheFinalFile(videoId);
    if (await cachedFile.exists() && (await cachedFile.length()) > 4096) {
      await cachedFile.copy(permFile.path);
      return true;
    }

    final uri = Uri.parse(upstreamUrl);
    final clenParam = int.tryParse(uri.queryParameters['clen'] ?? '');
    final mimeParam = uri.queryParameters['mime'] ?? 'audio/mp4';

    final job = _DownloadJob(
      videoId: videoId,
      partFile: _downloadPartFile(videoId),
      finalFile: permFile,
      upstreamUri: uri,
      headers: headers,
      totalLength: clenParam != null && clenParam > 0 ? clenParam : null,
      contentType: mimeParam,
    );
    await _runDownloadJob(job, enforceLru: false);
    return job.isCompleted;
  }

  Future<void> removeOfflineDownload(String videoId) async {
    _downloadsDir ??= await _initDownloadsDir();
    final perm = _downloadFinalFile(videoId);
    if (await perm.exists()) {
      await perm.delete();
    }
  }

  void _startBackgroundDownload(_ProxiedTarget target, {required bool permanent}) {
    final upstream = target.upstreamUri;
    if (upstream == null) return;
    final low = target.lowQuality && !permanent;
    final key = _jobKey(target.videoId, low);
    if (_activeDownloads.containsKey(key)) return;

    final job = _DownloadJob(
      videoId: target.videoId,
      lowQuality: low,
      partFile: permanent
          ? _downloadPartFile(target.videoId)
          : _cachePartFile(target.videoId, low: low),
      finalFile: permanent
          ? _downloadFinalFile(target.videoId)
          : _cacheFinalFile(target.videoId, low: low),
      upstreamUri: upstream,
      headers: target.headers,
      totalLength: target.totalLength,
      contentType: target.contentType,
    );
    _activeDownloads[key] = job;
    unawaited(_runDownloadJob(job, enforceLru: !permanent));
  }

  Future<void> _runDownloadJob(_DownloadJob job, {required bool enforceLru}) async {
    final sw = Stopwatch()..start();
    final preferRanged = preferRangedGet(job.upstreamUri);
    logEvent(
      'proxy',
      'job start vid=${job.videoId} mode=${preferRanged ? 'ranged' : 'plain'} '
          'quality=${job.lowQuality ? 'saver' : 'normal'} '
          '${describeStreamUri(job.upstreamUri)}',
    );
    RandomAccessFile? raf;
    try {
      if (await job.partFile.exists()) {
        await job.partFile.delete();
      }
      await job.partFile.create(recursive: true);
      raf = await job.partFile.open(mode: FileMode.writeOnly);

      // YouTube throttles an un-ranged GET of an audio-only (adaptive) stream
      // to about playback speed; `Range: bytes=0-` gets the same bytes at full
      // speed. Other URLs keep the plain GET first.
      final ranges = preferRanged
          ? const ['bytes=0-', null]
          : const [null, 'bytes=0-'];
      var res = await _openUpstream(job, rangeHeader: ranges[0]) ??
          await _openUpstream(job, rangeHeader: ranges[1]);

      const chunkStep = 512 * 1024;
      while (true) {
        final cursor = job.bytesWritten;
        if (res == null) {
          final last = (job.totalLength ?? (cursor + chunkStep)) - 1;
          final targetEnd = (cursor + chunkStep - 1).clamp(cursor, last);
          res = await _openUpstream(job, rangeHeader: 'bytes=$cursor-$targetEnd');
          if (res == null) {
            _markFailed(job);
            break;
          }
        }
        final ct = res.headers.value(HttpHeaders.contentTypeHeader);
        final partial = res.statusCode == HttpStatus.partialContent;
        final segment = parseAudioRange(
          res.headers.value(HttpHeaders.contentRangeHeader),
        );
        final total = partial ? segment?.total : res.contentLength;
        // Never append a repeated prefix or mistake a segment for a full song.
        if (isErrorDocument(ct, partial: partial) ||
            (partial ? segment?.start != cursor : cursor != 0) ||
            (total != null && total > 0 && job.totalLength != null &&
                total != job.totalLength)) {
          await res.listen(null).cancel();
          job.failure = StreamFailure.refused;
          _markFailed(job);
          break;
        }
        if (ct != null && ct.isNotEmpty) job.contentType = ct;
        if (total != null && total > 0) job.totalLength = total;
        await for (final chunk in res.timeout(_idleTimeout)) {
          await raf.writeFrom(chunk);
          job.bytesWritten += chunk.length;
          job.notify();
        }
        if (!partial) break;
        if (job.totalLength == null || job.bytesWritten != segment!.end + 1) {
          _markFailed(job);
          break;
        }
        if (job.bytesWritten >= job.totalLength!) break;
        res = null;
      }

      await raf.flush();
      await raf.close();
      raf = null;

      // Strict completeness check: NEVER promote a truncated/1-minute stream into the local cache!
      final isComplete = isDownloadComplete(
        bytesWritten: job.bytesWritten,
        expectedLength: job.totalLength,
        hadError: job.hasError,
      );

      if (isComplete) {
        job.totalLength = job.bytesWritten;
        if (await job.finalFile.exists()) {
          await job.finalFile.delete();
        }
        await job.partFile.rename(job.finalFile.path);
        _failures.remove(job.videoId);
        job.isCompleted = true;
        job.notify();
        logEvent(
          'proxy',
          'job done vid=${job.videoId} bytes=${job.bytesWritten} '
              'secs=${(sw.elapsedMilliseconds / 1000).toStringAsFixed(2)}',
        );
        if (!job.lowQuality && _cacheDir != null) {
          final low = _cacheFinalFile(job.videoId, low: true);
          if (await low.exists()) {
            try {
              await low.delete();
            } catch (_) {}
          }
        }
        if (enforceLru) {
          unawaited(_enforceLruLimit());
        }
      } else {
        _markFailed(job);
        logEvent(
          'proxy',
          'job failed vid=${job.videoId} bytes=${job.bytesWritten} '
              'expected=${job.totalLength ?? -1} '
              'secs=${(sw.elapsedMilliseconds / 1000).toStringAsFixed(2)} '
              'reason=${job.failure?.name ?? 'incomplete'}',
        );
        try {
          if (await job.partFile.exists()) await job.partFile.delete();
        } catch (_) {}
      }
    } catch (e) {
      job.failure = _failureOf(e) ?? job.failure;
      _markFailed(job);
      logEvent(
        'proxy',
        'job failed vid=${job.videoId} bytes=${job.bytesWritten} '
            'secs=${(sw.elapsedMilliseconds / 1000).toStringAsFixed(2)} '
            'reason=${job.failure?.name ?? 'unknown'} '
            'err=${sanitizeLogError(e)}',
      );
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
      job.closeNotifier();
      final key = _jobKey(job.videoId, job.lowQuality);
      if (identical(_activeDownloads[key], job)) _activeDownloads.remove(key);
    }
  }

  /// True for googlevideo audio-only stream URLs (`mime=audio/...`).
  static bool preferRangedGet(Uri uri) =>
      (uri.queryParameters['mime'] ?? '').startsWith('audio/');

  /// Validates whether a downloaded audio file is genuinely complete (not a 1-minute truncated clip).
  static bool isDownloadComplete({
    required int bytesWritten,
    required int? expectedLength,
    required bool hadError,
  }) {
    // Use the same lower bound as the cache reader. Short audio can be
    // complete too, but require an exact length below the heuristic cutoff.
    if (hadError || bytesWritten <= 4096) return false;
    if (expectedLength != null && expectedLength > 0) {
      return bytesWritten == expectedLength;
    }
    return bytesWritten >= 32768;
  }

  void _markFailed(_DownloadJob job) {
    job.hasError = true;
    final reason = job.failure;
    if (reason != null) _failures[job.videoId] = reason;
    job.notify();
  }

  static StreamFailure? _failureOf(Object error) => switch (error) {
        TimeoutException() => StreamFailure.timedOut,
        SocketException() || HttpException() || TlsException() =>
          StreamFailure.noConnection,
        _ => null,
      };

  static bool _isExpired(Uri uri) {
    final expire = int.tryParse(uri.queryParameters['expire'] ?? '');
    return expire != null &&
        DateTime.now().millisecondsSinceEpoch ~/ 1000 >= expire;
  }

  /// Null when the upstream answers non-2xx or the connection fails; the
  /// reason is left in [_DownloadJob.failure].
  Future<HttpClientResponse?> _openUpstream(
    _DownloadJob job, {
    String? rangeHeader,
  }) async {
    HttpClientRequest? req;
    try {
      req = await _client.openUrl('GET', job.upstreamUri);
      req.followRedirects = true;
      job.headers.forEach(req.headers.set);
      if (rangeHeader != null) {
        req.headers.set(HttpHeaders.rangeHeader, rangeHeader);
      }
      final res = await req.close().timeout(_idleTimeout);
      if (res.statusCode == HttpStatus.ok ||
          res.statusCode == HttpStatus.partialContent) {
        return res;
      }
      await res.drain<void>().catchError((_) {});
      job.failure = _isExpired(job.upstreamUri)
          ? StreamFailure.expired
          : StreamFailure.refused;
      logEvent(
        'proxy',
        'upstream vid=${job.videoId} range=${rangeHeader ?? 'plain'} '
            'status=${res.statusCode} reason=${job.failure!.name}',
      );
      return null;
    } on TimeoutException {
      // A stalled upstream fails the job; the Range fallbacks would only stall too.
      req?.abort();
      rethrow;
    } catch (e) {
      job.failure = _failureOf(e) ?? job.failure;
      return null;
    }
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final segments = req.uri.pathSegments;
    final isStream = segments.length == 2 && segments.first == 'stream';
    final key = isStream ? segments[1] : req.uri.path;
    final range = req.headers.value(HttpHeaders.rangeHeader) ?? 'none';
    final target = isStream ? _targets[key] : null;
    try {
      if (target == null) {
        if (req.uri.path != '/ping') {
          logEvent(
            'proxy',
            'req key=$key method=${req.method} range=$range '
                'status=${HttpStatus.notFound} avail=0 reason=unknownKey',
          );
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      await _serveTarget(req, target, key, range);
    } catch (e) {
      logEvent(
        'proxy',
        'req key=$key method=${req.method} range=$range '
            'status=${HttpStatus.internalServerError} '
            'err=${sanitizeLogError(e)}',
      );
      // e.g. a cache file deleted between lookup and read; answer rather than
      // leave mpv waiting for headers.
      try {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> _failRequest(
    HttpRequest req,
    _ProxiedTarget target,
    int status,
  ) async {
    onRequestFailed?.call(target.videoId);
    req.response.statusCode = status;
    await req.response.close();
  }

  Future<void> _serveTarget(
    HttpRequest req,
    _ProxiedTarget target,
    String key,
    String range,
  ) async {
    final existing = await _findExistingLocalFile(
      target.videoId,
      allowLowQuality: target.lowQuality,
    );
    if (existing != null) {
      await _serveCompleteLocalFile(req, existing, target.contentType, key, range);
      return;
    }

    _startBackgroundDownload(target, permanent: false);
    final job = _activeDownloads[_jobKey(target.videoId, target.lowQuality)];
    if (job == null) {
      // Cached-only target whose file is gone (LRU, cache clear, removed download).
      final afterCheck = await _findExistingLocalFile(
        target.videoId,
        allowLowQuality: target.lowQuality,
      );
      if (afterCheck != null) {
        await _serveCompleteLocalFile(
          req,
          afterCheck,
          target.contentType,
          key,
          range,
        );
        return;
      }
      _failures[target.videoId] = StreamFailure.fileMissing;
      logEvent(
        'proxy',
        'cached-only file missing key=$key vid=${target.videoId} '
            'range=$range status=${HttpStatus.notFound} avail=0',
      );
      await _failRequest(req, target, HttpStatus.notFound);
      return;
    }

    // No deadline here: the job's own upstream timeouts end the wait, and mpv's
    // network-timeout (set in SenritsuAudioHandler) is longer than they are.
    while (job.bytesWritten == 0 && !job.isCompleted && !job.hasError) {
      try {
        await job.onProgress.first.timeout(const Duration(milliseconds: 250));
      } catch (_) {}
    }

    if (job.hasError && job.bytesWritten == 0) {
      logEvent(
        'proxy',
        'req key=$key vid=${target.videoId} method=${req.method} range=$range '
            'status=${HttpStatus.badGateway} avail=0 '
            'reason=${job.failure?.name ?? 'unknown'}',
      );
      await _failRequest(req, target, HttpStatus.badGateway);
      return;
    }

    if (job.isCompleted && await job.finalFile.exists()) {
      await _serveCompleteLocalFile(req, job.finalFile, job.contentType, key, range);
      return;
    }

    await _serveGrowingFile(req, job, key, range);
  }

  Future<void> _serveCompleteLocalFile(
    HttpRequest req,
    File file,
    String contentType,
    String key,
    String range,
  ) async {
    final total = await file.length();
    req.response.headers.set(HttpHeaders.contentTypeHeader, contentType);
    req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');

    if (req.method == 'HEAD') {
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.contentLengthHeader, total);
      logEvent(
        'proxy',
        'req key=$key method=HEAD range=$range status=${HttpStatus.ok} '
            'avail=$total source=file',
      );
      await req.response.close();
      return;
    }

    final (start, end, hasRange) = _parseRange(
      req.headers.value(HttpHeaders.rangeHeader),
      total,
    );

    if (start >= total) {
      req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
      logEvent(
        'proxy',
        'req key=$key method=${req.method} range=$range '
            'status=${HttpStatus.requestedRangeNotSatisfiable} '
            'avail=$total source=file',
      );
      await req.response.close();
      return;
    }

    final length = end - start + 1;
    if (hasRange) {
      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$total',
      );
    } else {
      req.response.statusCode = HttpStatus.ok;
    }
    req.response.headers.set(HttpHeaders.contentLengthHeader, length);
    logEvent(
      'proxy',
      'req key=$key method=${req.method} range=$range '
          'status=${req.response.statusCode} avail=$total source=file',
    );

    try {
      await file.openRead(start, end + 1).pipe(req.response);
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> _serveGrowingFile(
    HttpRequest req,
    _DownloadJob job,
    String key,
    String range,
  ) async {
    final total = job.totalLength;
    req.response.headers.set(HttpHeaders.contentTypeHeader, job.contentType);
    req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');

    if (req.method == 'HEAD') {
      req.response.statusCode = HttpStatus.ok;
      if (total != null && total > 0) {
        req.response.headers.set(HttpHeaders.contentLengthHeader, total);
      }
      logEvent(
        'proxy',
        'req key=$key method=HEAD range=$range status=${HttpStatus.ok} '
            'avail=${job.bytesWritten} total=${total ?? -1} source=growing',
      );
      await req.response.close();
      return;
    }

    final (start, end, hasRange) = total != null && total > 0
        ? _parseRange(req.headers.value(HttpHeaders.rangeHeader), total)
        : (0, -1, false);

    if (hasRange && total != null && end >= start) {
      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$total',
      );
      req.response.headers.set(HttpHeaders.contentLengthHeader, end - start + 1);
    } else {
      req.response.statusCode = HttpStatus.ok;
      if (total != null && total > 0 && start == 0) {
        req.response.headers.set(HttpHeaders.contentLengthHeader, total);
      }
    }
    logEvent(
      'proxy',
      'req key=$key method=${req.method} range=$range '
          'status=${req.response.statusCode} avail=${job.bytesWritten} '
          'total=${total ?? -1} source=growing',
    );

    int cursor = start;
    try {
      while (true) {
        if (end >= 0 && cursor > end) break;

        final file = job.isCompleted && await job.finalFile.exists()
            ? job.finalFile
            : job.partFile;

        final available = await file.exists() ? await file.length() : 0;

        if (available > cursor) {
          final readEndExclusive = end >= 0
              ? (available < end + 1 ? available : end + 1)
              : available;
          final RandomAccessFile src;
          try {
            src = await file.open();
          } on FileSystemException {
            // The job renamed the part file to the final file after we picked
            // it; pick again rather than cut the response short.
            continue;
          }
          try {
            await src.setPosition(cursor);
            while (cursor < readEndExclusive) {
              final chunk = await src.read(
                min(_serveChunk, readEndExclusive - cursor),
              );
              if (chunk.isEmpty) break;
              req.response.add(chunk);
              cursor += chunk.length;
              // Wait for the socket, so a fast download never queues the
              // rest of the track in memory.
              await req.response.flush();
            }
          } finally {
            await src.close();
          }
          continue;
        }

        if (job.hasError) {
          logEvent(
            'proxy',
            'req aborted key=$key vid=${job.videoId} sent=${cursor - start} '
                'avail=${job.bytesWritten} '
                'reason=${job.failure?.name ?? 'unknown'}',
          );
          onRequestFailed?.call(job.videoId);
          break;
        }
        if (job.isCompleted) {
          // Completion may have renamed the part file between our pick and
          // its length check; the rest is in the final file.
          if (identical(file, job.partFile) && await job.finalFile.exists()) {
            continue;
          }
          break;
        }

        try {
          await job.onProgress.first.timeout(const Duration(milliseconds: 200));
        } catch (_) {}
      }
    } catch (_) {
      // Client disconnected (seek/skip)
    } finally {
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  (int, int, bool) _parseRange(String? rangeHeader, int total) {
    if (rangeHeader == null || !rangeHeader.startsWith('bytes=')) {
      return (0, total - 1, false);
    }
    final spec = rangeHeader.substring('bytes='.length).split(',').first.trim();
    final parts = spec.split('-');
    int start = 0;
    int end = total - 1;
    if (parts.isNotEmpty && parts[0].isNotEmpty) {
      start = int.tryParse(parts[0]) ?? 0;
    }
    if (parts.length > 1 && parts[1].isNotEmpty) {
      end = (int.tryParse(parts[1]) ?? (total - 1)).clamp(start, total - 1);
    }
    return (start, end, true);
  }

  Future<void> _enforceLruLimit() async {
    try {
      final dir = _cacheDir ?? await _initCacheDir();
      final files = await dir
          .list()
          .where((e) => e is File && e.path.endsWith('.audio'))
          .cast<File>()
          .toList();
      final stats = <(File, FileStat)>[];
      int totalBytes = 0;
      for (final f in files) {
        final s = await f.stat();
        totalBytes += s.size;
        stats.add((f, s));
      }
      if (totalBytes <= _maxCacheBytes) return;
      stats.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
      for (final entry in stats) {
        if (totalBytes <= (_maxCacheBytes * 0.8).round()) break;
        try {
          await entry.$1.delete();
          totalBytes -= entry.$2.size;
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<(int bytes, int count)> getCacheStats() => _dirStats(_cacheDir, _initCacheDir);

  Future<(int bytes, int count)> getDownloadsStats() =>
      _dirStats(_downloadsDir, _initDownloadsDir);

  Future<(int bytes, int count)> _dirStats(
    Directory? cached,
    Future<Directory> Function() init,
  ) async {
    try {
      final dir = cached ?? await init();
      int bytes = 0;
      int count = 0;
      await for (final entity in dir.list()) {
        if (entity is File && entity.path.endsWith('.audio')) {
          bytes += await entity.length();
          count++;
        }
      }
      return (bytes, count);
    } catch (_) {
      return (0, 0);
    }
  }

  /// Clears ONLY the temporary Stream Cache. Permanent Offline Downloads are untouched!
  Future<void> clearCache() => _clearDir(_cacheDir, _initCacheDir);

  /// Clears all Permanent Offline Downloads (only when user explicitly confirms).
  Future<void> clearAllDownloads() => _clearDir(_downloadsDir, _initDownloadsDir);

  Future<void> _clearDir(
    Directory? cached,
    Future<Directory> Function() init,
  ) async {
    try {
      final dir = cached ?? await init();
      await for (final entity in dir.list()) {
        if (entity is File &&
            (entity.path.endsWith('.audio') || entity.path.endsWith('.part'))) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
    _client.close(force: true);
  }
}
