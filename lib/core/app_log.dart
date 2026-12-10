import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState;
import 'package:path_provider/path_provider.dart';

import 'constants/app_constants.dart';

/// Process-wide diagnostic log written to `<appSupport>/diagnostic.log`.
final AppLog appLog = AppLog();

/// Appends a single-line event to [appLog]. Safe from anywhere; never throws.
void logEvent(String tag, String message) => appLog.log(tag, message);

String _two(int n) => n < 10 ? '0$n' : '$n';
String _three(int n) => n < 10 ? '00$n' : (n < 100 ? '0$n' : '$n');

String _singleLine(String input) =>
    input.replaceAll(RegExp(r'[\r\n]+'), ' ').trimRight();

String _paramOrDash(String? value) {
  if (value == null || value.isEmpty) return '-';
  return _singleLine(value);
}

/// Formats a local [DateTime] as `HH:mm:ss.SSS`.
String formatLogTime(DateTime dt) {
  final local = dt.toLocal();
  return '${_two(local.hour)}:${_two(local.minute)}:${_two(local.second)}.'
      '${_three(local.millisecond)}';
}

/// Formats a local [DateTime] as `YYYY-MM-DD HH:mm:ss.SSS`.
String formatLogTimestamp(DateTime dt) {
  final local = dt.toLocal();
  return '${local.year}-${_two(local.month)}-${_two(local.day)} '
      '${formatLogTime(local)}';
}

/// Reduces a remote stream [Uri] to non-sensitive metadata (no path, query, or signature).
String describeStreamUri(Uri uri, {DateTime? now}) {
  final host = uri.host.isNotEmpty ? _singleLine(uri.host) : '<no-host>';
  final params = uri.queryParameters;
  final itag = _paramOrDash(params['itag']);
  final mime = _paramOrDash(params['mime']);
  final clen = _paramOrDash(params['clen']);
  final String expireDesc;
  if (!params.containsKey('expire')) {
    expireDesc = 'absent';
  } else {
    final expireSec = int.tryParse(params['expire'] ?? '');
    if (expireSec == null) {
      expireDesc = 'present(invalid)';
    } else {
      final nowSec = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
      final remainingMin = ((expireSec - nowSec) / 60).round();
      expireDesc = 'present(${remainingMin}m)';
    }
  }
  return 'host=$host itag=$itag mime=$mime clen=$clen expire=$expireDesc';
}

/// Parses [rawUrl] and formats it via [describeStreamUri].
String describeStreamUrl(String rawUrl, {DateTime? now}) {
  final uri = Uri.tryParse(rawUrl);
  if (uri == null || uri.host.isEmpty) return '<invalid-url>';
  return describeStreamUri(uri, now: now);
}

/// Formats a loopback proxy URL as `port` and stream key only.
String describeLoopbackUrl(String rawUrl) {
  final uri = Uri.tryParse(rawUrl);
  if (uri == null) return '<invalid-url>';
  final isLoopback = uri.host == '127.0.0.1' || uri.host == 'localhost';
  final segments = uri.pathSegments;
  if (isLoopback && segments.length == 2 && segments.first == 'stream') {
    return 'port=${uri.port} key=${_singleLine(segments[1])}';
  }
  if (uri.scheme == 'http' || uri.scheme == 'https') {
    return describeStreamUri(uri);
  }
  return 'local';
}

final RegExp _urlCredentialsPattern =
    RegExp(r'([a-zA-Z][a-zA-Z0-9+.-]*://)[^\s/@]+@');
final RegExp _queryStringPattern = RegExp(r'\?[^\s"\x27<>)\]]+');
final RegExp _pathSigPattern =
    RegExp(r'/(sig|signature|lsig)/[^/\s"\x27<>)\]]+', caseSensitive: false);
final RegExp _authHeaderPattern =
    RegExp(r'\b(Bearer|SAPISIDHASH)\s+\S+', caseSensitive: false);
final RegExp _secretFieldPattern = RegExp(
  r'\b(sp_dc|SAPISID|__Secure-3PAPISID|pot|poToken|visitorData|signature|lsig|sig)\s*[:=]\s*[^\s,;}"\x27<>)\]]+',
  caseSensitive: false,
);

/// Flattens [error] to one line and strips URL query strings and credential-like values.
String sanitizeLogError(Object error) {
  var text = _singleLine('$error');
  text = text.replaceAllMapped(
    _urlCredentialsPattern,
    (m) => '${m[1]}<redacted>@',
  );
  text = text.replaceAll(_queryStringPattern, '?<redacted>');
  text = text.replaceAllMapped(_pathSigPattern, (m) => '/${m[1]}/<redacted>');
  text = text.replaceAllMapped(_authHeaderPattern, (m) => '${m[1]} <redacted>');
  text = text.replaceAllMapped(
    _secretFieldPattern,
    (m) => '${m[1]}=<redacted>',
  );
  return text;
}

class LogEntry {
  final DateTime timestamp;
  final String tag;
  final String message;

  const LogEntry({
    required this.timestamp,
    required this.tag,
    required this.message,
  });

  static final RegExp _linePattern = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2}):(\d{2})\.(\d{3}) \[([^\]]+)\] (.*)$',
  );

  String get timeText => formatLogTime(timestamp);

  String format() => '${formatLogTimestamp(timestamp)} [$tag] $message';

  static LogEntry? tryParse(String line) {
    final m = _linePattern.firstMatch(line);
    if (m == null) return null;
    try {
      return LogEntry(
        timestamp: DateTime(
          int.parse(m[1]!),
          int.parse(m[2]!),
          int.parse(m[3]!),
          int.parse(m[4]!),
          int.parse(m[5]!),
          int.parse(m[6]!),
          int.parse(m[7]!),
        ),
        tag: m[8]!,
        message: m[9]!,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Bounded in-memory ring buffer backed by one lazily flushed text file.
class AppLog {
  static const int defaultMaxEntries = 800;
  static const int defaultMaxFileBytes = 256 * 1024;
  static const Duration defaultFlushInterval = Duration(seconds: 2);
  static const String fileName = 'diagnostic.log';

  final int maxEntries;
  final int maxFileBytes;
  final Duration flushInterval;
  final DateTime Function() _now;
  Future<Directory> Function()? _directoryProvider;

  final List<LogEntry?> _ring;
  int _start = 0;
  int _count = 0;

  final List<String> _pendingLines = [];
  bool _persistenceEnabled = false;
  File? _file;
  int _fileBytes = 0;
  int _clearGeneration = 0;
  Timer? _flushTimer;
  Future<void> _ioChain = Future<void>.value();
  AppLifecycleListener? _lifecycle;

  final ValueNotifier<int> _revision = ValueNotifier<int>(0);

  AppLog({
    Future<Directory> Function()? directoryProvider,
    this.maxEntries = defaultMaxEntries,
    this.maxFileBytes = defaultMaxFileBytes,
    this.flushInterval = defaultFlushInterval,
    DateTime Function()? now,
  })  : assert(maxEntries > 0),
        assert(maxFileBytes > 0),
        _directoryProvider = directoryProvider,
        _now = now ?? DateTime.now,
        _ring = List<LogEntry?>.filled(maxEntries, null);

  /// Increments whenever entries are appended, reloaded from disk, or cleared.
  ValueListenable<int> get listenable => _revision;

  int get length => _count;

  bool get isEmpty => _count == 0;

  /// Returns the entry at [index], where `0` is oldest and `length - 1` is newest.
  LogEntry entryAt(int index) {
    RangeError.checkValidIndex(index, this, 'index', _count);
    return _ring[(_start + index) % maxEntries]!;
  }

  /// Snapshot of buffered entries, oldest first.
  List<LogEntry> get entries => [
        for (var i = 0; i < _count; i++) _ring[(_start + i) % maxEntries]!,
      ];

  /// Enables disk persistence and loads the tail of any existing log file.
  Future<void> init({Future<Directory> Function()? directoryProvider}) {
    _directoryProvider =
        directoryProvider ?? _directoryProvider ?? getApplicationSupportDirectory;
    _persistenceEnabled = true;
    final gen = _clearGeneration;
    return _enqueue(() async {
      final dir = await _directoryProvider!();
      final file = File('${dir.path}${Platform.pathSeparator}$fileName');
      _file = file;
      if (!await file.exists()) {
        _fileBytes = 0;
        return;
      }
      final len = await file.length();
      final loaded = await _readTailEntries(file, len);
      if (gen != _clearGeneration) return;
      _fileBytes += len;
      if (loaded.isNotEmpty) {
        final combined = <LogEntry>[...loaded, ...entries];
        final keepFrom =
            combined.length > maxEntries ? combined.length - maxEntries : 0;
        _resetRing();
        for (var i = keepFrom; i < combined.length; i++) {
          _push(combined[i]);
        }
        _bumpRevision();
      }
      if (_pendingLines.isNotEmpty) {
        _scheduleFlush();
      }
    });
  }

  /// Logs every app lifecycle change and flushes buffered lines when leaving foreground.
  void attachLifecycleListener() {
    _lifecycle?.dispose();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        log('app', 'lifecycle state=${state.name}');
        if (state != AppLifecycleState.resumed) {
          unawaited(flush());
        }
      },
    );
  }

  /// Appends a one-line entry. Safe to call even without [init] or writable storage.
  void log(String tag, String message) {
    try {
      final cleanTag = _singleLine(tag).replaceAll(']', '');
      final cleanMessage = _singleLine(message);
      final entry = LogEntry(
        timestamp: _now().toLocal(),
        tag: cleanTag.isEmpty ? 'log' : cleanTag,
        message: cleanMessage,
      );
      _push(entry);
      if (_persistenceEnabled) {
        if (_pendingLines.length >= maxEntries) {
          _pendingLines.removeAt(0);
        }
        _pendingLines.add(entry.format());
        _scheduleFlush();
      }
      _bumpRevision();
    } catch (_) {}
  }

  /// Writes all pending lines to disk, compacting the file when it crosses [maxFileBytes].
  Future<void> flush() {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (!_persistenceEnabled || _pendingLines.isEmpty) return _ioChain;

    final batchBytes = utf8.encode('${_pendingLines.join('\n')}\n');
    _pendingLines.clear();
    final gen = _clearGeneration;
    final rewrite = _fileBytes + batchBytes.length > maxFileBytes;
    final payload = rewrite ? _encodeBoundedEntries() : batchBytes;
    _fileBytes = rewrite ? payload.length : _fileBytes + payload.length;

    return _enqueue(() async {
      if (gen != _clearGeneration) return;
      final file = await _ensureFile();
      if (file == null) return;
      await file.parent.create(recursive: true);
      await file.writeAsBytes(
        payload,
        mode: rewrite ? FileMode.write : FileMode.append,
        flush: true,
      );
    });
  }

  /// Empties the in-memory ring buffer and deletes the persisted log file.
  Future<void> clear() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _clearGeneration++;
    _resetRing();
    _pendingLines.clear();
    _fileBytes = 0;
    _bumpRevision();
    if (!_persistenceEnabled) return Future<void>.value();
    return _enqueue(() async {
      final file = await _ensureFile();
      if (file != null && await file.exists()) {
        await file.delete();
      }
    });
  }

  /// Exports the buffered log oldest-first with an environment header.
  String exportText() {
    final buf = StringBuffer()
      ..writeln('${AppConstants.appName} v${AppConstants.appVersion}')
      ..writeln(
        'Platform: ${Platform.operatingSystem} '
        '${_singleLine(Platform.operatingSystemVersion)}',
      )
      ..writeln('Exported: ${formatLogTimestamp(_now())}')
      ..writeln('Entries: $_count')
      ..writeln('---');
    for (var i = 0; i < _count; i++) {
      buf.writeln(_ring[(_start + i) % maxEntries]!.format());
    }
    return buf.toString();
  }

  void dispose() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _lifecycle?.dispose();
    _lifecycle = null;
  }

  void _push(LogEntry entry) {
    if (_count < maxEntries) {
      _ring[(_start + _count) % maxEntries] = entry;
      _count++;
    } else {
      _ring[_start] = entry;
      _start = (_start + 1) % maxEntries;
    }
  }

  void _resetRing() {
    _ring.fillRange(0, maxEntries, null);
    _start = 0;
    _count = 0;
  }

  void _bumpRevision() {
    _revision.value++;
  }

  void _scheduleFlush() {
    if (_flushTimer != null) return;
    _flushTimer = Timer(flushInterval, () {
      _flushTimer = null;
      unawaited(flush());
    });
  }

  Future<File?> _ensureFile() async {
    if (_file != null) return _file;
    final provider = _directoryProvider;
    if (provider == null) return null;
    final dir = await provider();
    return _file = File('${dir.path}${Platform.pathSeparator}$fileName');
  }

  Future<List<LogEntry>> _readTailEntries(File file, int fileLength) async {
    if (fileLength <= 0) return const [];
    final offset = fileLength > maxFileBytes ? fileLength - maxFileBytes : 0;
    List<int> raw;
    if (offset > 0) {
      final raf = await file.open();
      try {
        await raf.setPosition(offset);
        raw = await raf.read(fileLength - offset);
      } finally {
        await raf.close();
      }
    } else {
      raw = await file.readAsBytes();
    }
    var text = utf8.decode(raw, allowMalformed: true);
    if (offset > 0) {
      final firstNewline = text.indexOf('\n');
      if (firstNewline < 0) return const [];
      text = text.substring(firstNewline + 1);
    }
    final parsed = <LogEntry>[];
    for (final line in text.split('\n')) {
      final trimmed = line.endsWith('\r')
          ? line.substring(0, line.length - 1)
          : line;
      if (trimmed.isEmpty) continue;
      final entry = LogEntry.tryParse(trimmed);
      if (entry != null) parsed.add(entry);
    }
    if (parsed.length <= maxEntries) return parsed;
    return parsed.sublist(parsed.length - maxEntries);
  }

  List<int> _encodeBoundedEntries() {
    final chunks = <List<int>>[];
    var total = 0;
    for (var i = _count - 1; i >= 0; i--) {
      final encoded = utf8.encode('${_ring[(_start + i) % maxEntries]!.format()}\n');
      if (total + encoded.length > maxFileBytes && chunks.isNotEmpty) break;
      chunks.add(encoded);
      total += encoded.length;
    }
    final out = Uint8List(total);
    var pos = 0;
    for (var i = chunks.length - 1; i >= 0; i--) {
      final c = chunks[i];
      out.setRange(pos, pos + c.length, c);
      pos += c.length;
    }
    return out;
  }

  Future<void> _enqueue(Future<void> Function() op) {
    final next = _ioChain.then((_) => op()).catchError((Object _) {});
    _ioChain = next;
    return next;
  }
}
