import 'dart:async';
import 'dart:io';
import 'package:path_provider/path_provider.dart';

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
  final Uri upstreamUri;
  final Map<String, String> headers;
  int? totalLength;
  String contentType;

  _ProxiedTarget({
    required this.videoId,
    this.lowQuality = false,
    required this.upstreamUri,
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
  Directory? _cacheDir;
  Directory? _downloadsDir;

  /// Directories default to path_provider's; tests pass their own.
  LocalStreamProxy({Directory? cacheDir, Directory? downloadsDir})
      : _cacheDir = cacheDir,
        _downloadsDir = downloadsDir;
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 12);
  /// Upstream stall limit: no response headers / no body bytes for this long
  /// fails the download job.
  static const _idleTimeout = Duration(seconds: 30);
  final Map<String, _ProxiedTarget> _targets = {};
  final Map<String, _DownloadJob> _activeDownloads = {};
  int _counter = 0;

  void setMaxCacheMb(int mb) {
    _maxCacheBytes = mb.clamp(100, 4096) * 1024 * 1024;
    unawaited(_enforceLruLimit());
  }

  Future<void> ensureStarted() async {
    _cacheDir ??= await _initCacheDir();
    _downloadsDir ??= await _initDownloadsDir();
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handleRequest);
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

    final key = 'c${++_counter}';
    _targets[key] = _ProxiedTarget(
      videoId: videoId,
      lowQuality: allowLowQuality,
      upstreamUri: Uri.parse('http://localhost/cached'),
      headers: const {},
      totalLength: await existing.length(),
    );
    // Touch mtime if it's in the temporary stream cache (LRU)
    if (existing.path.startsWith(_cacheDir!.path)) {
      unawaited(existing.setLastModified(DateTime.now()).catchError((_) => existing));
    }
    return 'http://127.0.0.1:${_server!.port}/stream/$key';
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
      totalLength: clenParam,
      contentType: mimeParam,
    );
    _targets[key] = target;

    final existing = await _findExistingLocalFile(
      videoId,
      allowLowQuality: lowQuality,
    );
    if (existing != null) {
      target.totalLength = await existing.length();
      if (existing.path.startsWith(_cacheDir!.path)) {
        unawaited(existing.setLastModified(DateTime.now()).catchError((_) => existing));
      }
    } else {
      _startBackgroundDownload(target, permanent: false);
    }

    return 'http://127.0.0.1:${_server!.port}/stream/$key';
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
      totalLength: clenParam,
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
      upstreamUri: target.upstreamUri,
      headers: target.headers,
      totalLength: target.totalLength,
      contentType: target.contentType,
    );
    _activeDownloads[key] = job;
    unawaited(_runDownloadJob(job, enforceLru: !permanent));
  }

  Future<void> _runDownloadJob(_DownloadJob job, {required bool enforceLru}) async {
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
      final ranges = preferRangedGet(job.upstreamUri)
          ? const ['bytes=0-', null]
          : const [null, 'bytes=0-'];
      final res = await _openUpstream(
        job.upstreamUri,
        job.headers,
        rangeHeader: ranges[0],
      ) ?? await _openUpstream(
        job.upstreamUri,
        job.headers,
        rangeHeader: ranges[1],
      );

      if (res != null) {
        final ct = res.headers.value(HttpHeaders.contentTypeHeader);
        if (ct != null && ct.isNotEmpty) job.contentType = ct;
        if (res.contentLength > 0) {
          job.totalLength = res.contentLength;
        }
        await for (final chunk in res.timeout(_idleTimeout)) {
          await raf.writeFrom(chunk);
          job.bytesWritten += chunk.length;
          job.notify();
        }
      } else {
        final endByte = (job.totalLength != null && job.totalLength! > 0)
            ? job.totalLength! - 1
            : null;
        const chunkStep = 512 * 1024;
        int cursor = 0;
        while (true) {
          final targetEnd = endByte != null
              ? (cursor + chunkStep - 1).clamp(cursor, endByte)
              : (cursor + chunkStep - 1);
          final chunkRes = await _openUpstream(
            job.upstreamUri,
            job.headers,
            rangeHeader: 'bytes=$cursor-$targetEnd',
          );
          if (chunkRes == null) {
            job.hasError = true;
            break;
          }
          final ct = chunkRes.headers.value(HttpHeaders.contentTypeHeader);
          if (ct != null && ct.isNotEmpty) job.contentType = ct;
          int got = 0;
          await for (final chunk in chunkRes.timeout(_idleTimeout)) {
            await raf.writeFrom(chunk);
            job.bytesWritten += chunk.length;
            got += chunk.length;
            job.notify();
          }
          if (got == 0) break;
          cursor += got;
          if (endByte != null && cursor > endByte) break;
          if (endByte == null && got < chunkStep) break;
        }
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
        job.isCompleted = true;
        job.notify();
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
        job.hasError = true;
        try {
          if (await job.partFile.exists()) await job.partFile.delete();
        } catch (_) {}
        job.notify();
      }
    } catch (_) {
      job.hasError = true;
      job.notify();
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
    if (hadError || bytesWritten < 32768) return false;
    if (expectedLength != null && expectedLength > 0) {
      // Allow tiny rounding variance, reject anything < 98% of expected Content-Length
      return bytesWritten >= (expectedLength * 0.98).floor();
    }
    return true;
  }

  Future<HttpClientResponse?> _openUpstream(
    Uri uri,
    Map<String, String> headers, {
    String? rangeHeader,
  }) async {
    HttpClientRequest? req;
    try {
      req = await _client.openUrl('GET', uri);
      req.followRedirects = true;
      headers.forEach(req.headers.set);
      if (rangeHeader != null) {
        req.headers.set(HttpHeaders.rangeHeader, rangeHeader);
      }
      final res = await req.close().timeout(_idleTimeout);
      if (res.statusCode == HttpStatus.ok ||
          res.statusCode == HttpStatus.partialContent) {
        return res;
      }
      await res.drain<void>();
      return null;
    } on TimeoutException {
      // A stalled upstream fails the job; the Range fallbacks would only stall too.
      req?.abort();
      rethrow;
    } catch (_) {
      return null;
    }
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final segments = req.uri.pathSegments;
    if (segments.length != 2 || segments.first != 'stream') {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    final target = _targets[segments[1]];
    if (target == null) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    final existing = await _findExistingLocalFile(
      target.videoId,
      allowLowQuality: target.lowQuality,
    );
    if (existing != null) {
      await _serveCompleteLocalFile(req, existing, target.contentType);
      return;
    }

    _startBackgroundDownload(target, permanent: false);
    final job = _activeDownloads[_jobKey(target.videoId, target.lowQuality)];
    if (job == null) {
      final afterCheck = await _findExistingLocalFile(
        target.videoId,
        allowLowQuality: target.lowQuality,
      );
      if (afterCheck != null) {
        await _serveCompleteLocalFile(req, afterCheck, target.contentType);
        return;
      }
      req.response.statusCode = HttpStatus.badGateway;
      await req.response.close();
      return;
    }

    final deadline = DateTime.now().add(const Duration(seconds: 12));
    while (job.bytesWritten == 0 &&
        !job.isCompleted &&
        !job.hasError &&
        DateTime.now().isBefore(deadline)) {
      try {
        await job.onProgress.first.timeout(const Duration(milliseconds: 250));
      } catch (_) {}
    }

    if (job.hasError && job.bytesWritten == 0) {
      req.response.statusCode = HttpStatus.badGateway;
      await req.response.close();
      return;
    }

    if (job.isCompleted && await job.finalFile.exists()) {
      await _serveCompleteLocalFile(req, job.finalFile, job.contentType);
      return;
    }

    await _serveGrowingFile(req, job);
  }

  Future<void> _serveCompleteLocalFile(
    HttpRequest req,
    File file,
    String contentType,
  ) async {
    final total = await file.length();
    req.response.headers.set(HttpHeaders.contentTypeHeader, contentType);
    req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');

    if (req.method == 'HEAD') {
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.contentLengthHeader, total);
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

    try {
      await file.openRead(start, end + 1).pipe(req.response);
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> _serveGrowingFile(HttpRequest req, _DownloadJob job) async {
    final total = job.totalLength;
    req.response.headers.set(HttpHeaders.contentTypeHeader, job.contentType);
    req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');

    if (req.method == 'HEAD') {
      req.response.statusCode = HttpStatus.ok;
      if (total != null && total > 0) {
        req.response.headers.set(HttpHeaders.contentLengthHeader, total);
      }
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
          // addStream pauses the file read while the socket is busy, so a fast
          // download never queues the rest of the track in memory.
          await req.response.addStream(
            file.openRead(cursor, readEndExclusive).map((chunk) {
              cursor += chunk.length;
              return chunk;
            }),
          );
          await req.response.flush();
          continue;
        }

        if (job.isCompleted || job.hasError) break;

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
