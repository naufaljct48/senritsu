import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import '../../core/app_log.dart';
import '../../core/constants/app_constants.dart';
import '../models/lyric_line.dart';
import '../models/track.dart';

/// Fetches time-synced LRC lyrics from LRCLIB with fuzzy search fallback & caching.
///
/// Lookup order: memory -> disk (one JSON file per track) -> network.
// ponytail: no size cap or eviction on the disk cache, files are a few KB each;
// add LRU by file mtime if the lyrics_cache folder ever matters.
class LyricsService {
  final Dio _dio;
  final Future<Directory> Function() _cacheDir;
  final Map<String, LyricsResult> _cache = {};

  static final RegExp _lrcLinePattern =
      RegExp(r'^\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]\s*(.*)$');

  /// [cacheDir] returns the folder holding the per-track JSON files; defaults
  /// to `<application support>/lyrics_cache` (not purged by iOS).
  LyricsService({Dio? dio, Future<Directory> Function()? cacheDir})
      : _cacheDir = cacheDir ?? _defaultCacheDir,
        _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 10),
              ),
            );

  static Future<Directory> _defaultCacheDir() async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}${Platform.pathSeparator}lyrics_cache');
  }

  Future<LyricsResult> fetchLyrics(Track track) async {
    final cached = _cache[track.id];
    if (cached != null) {
      logEvent(
        'lyrics',
        'fetch id=${track.id} source=memory found=${!cached.isEmpty}',
      );
      return cached;
    }

    final fromDisk = await _readDisk(track.id);
    if (fromDisk != null) {
      logEvent(
        'lyrics',
        'fetch id=${track.id} source=disk found=true '
            'synced=${fromDisk.synced.length}',
      );
      return _cache[track.id] = fromDisk;
    }

    final cleanTitle = _cleanTitle(track.title);
    final cleanArtist = track.artist.split(',').first.trim();

    // 1. Exact lookup
    var (result, answered) = await _tryExactGet(
      title: cleanTitle,
      artist: cleanArtist,
      album: track.album,
      durationSec: track.duration.inSeconds,
    );

    // 2. Fuzzy search fallback (crucial for YT Music titles with "(Official Audio)" etc.)
    if (result == null || result.isEmpty) {
      final (fuzzy, fuzzyAnswered) = await _tryFuzzySearch(cleanTitle, cleanArtist);
      result = fuzzy;
      answered = answered && fuzzyAnswered;
    }

    if (result != null && !result.isEmpty) {
      _cache[track.id] = result;
      await _writeDisk(track.id, result);
      logEvent(
        'lyrics',
        'fetch id=${track.id} source=network found=true '
            'synced=${result.synced.length}',
      );
      return result;
    }
    const empty = LyricsResult(synced: [], provider: 'none');
    // Only remember "no lyrics" when LRCLIB actually said so; a request that
    // never got a response (offline, timeout, DNS) is retried on the next call.
    if (answered) _cache[track.id] = empty;
    logEvent(
      'lyrics',
      'fetch id=${track.id} source=network found=false answered=$answered',
    );
    return empty;
  }

  Future<File> _cacheFile(String trackId) async {
    final dir = await _cacheDir();
    final name = trackId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return File('${dir.path}${Platform.pathSeparator}$name.json');
  }

  /// Corrupt, missing or unreadable file = miss.
  Future<LyricsResult?> _readDisk(String trackId) async {
    try {
      final file = await _cacheFile(trackId);
      if (!await file.exists()) return null;
      final result = LyricsResult.fromJson(
        jsonDecode(await file.readAsString()) as Map<String, dynamic>,
      );
      return result.isEmpty ? null : result;
    } catch (_) {
      return null;
    }
  }

  /// A failed write just means no disk cache for this track.
  Future<void> _writeDisk(String trackId, LyricsResult result) async {
    try {
      final file = await _cacheFile(trackId);
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(result.toJson()), flush: true);
    } catch (_) {}
  }

  /// Returns the result and whether LRCLIB answered at all (an HTTP response,
  /// including 404). `answered == false` means no response (offline/timeout).
  Future<(LyricsResult?, bool)> _tryExactGet({
    required String title,
    required String artist,
    String? album,
    required int durationSec,
  }) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        '${AppConstants.lrcLibBaseUrl}/get',
        queryParameters: {
          'track_name': title,
          'artist_name': artist,
          if (album != null && album.isNotEmpty) 'album_name': album,
          if (durationSec > 0) 'duration': durationSec,
        },
        options: Options(
          headers: const {'User-Agent': 'Senritsu/1.0 (https://github.com/senritsu)'},
        ),
      );
      return (_mapPayload(res.data), true);
    } on DioException catch (e) {
      return (null, e.response != null);
    } catch (_) {
      return (null, true);
    }
  }

  Future<(LyricsResult?, bool)> _tryFuzzySearch(String title, String artist) async {
    try {
      final res = await _dio.get<List<dynamic>>(
        '${AppConstants.lrcLibBaseUrl}/search',
        queryParameters: {'q': '$title $artist'},
        options: Options(
          headers: const {'User-Agent': 'Senritsu/1.0 (https://github.com/senritsu)'},
        ),
      );
      final list = res.data;
      if (list == null || list.isEmpty) return (null, true);

      // Prefer entries that actually have syncedLyrics
      final withSynced = list.cast<Map<String, dynamic>>().where(
            (e) => (e['syncedLyrics'] as String?)?.trim().isNotEmpty == true,
          );
      final picked = withSynced.isNotEmpty
          ? withSynced.first
          : list.first as Map<String, dynamic>;
      return (_mapPayload(picked), true);
    } on DioException catch (e) {
      return (null, e.response != null);
    } catch (_) {
      return (null, true);
    }
  }

  LyricsResult? _mapPayload(Map<String, dynamic>? data) {
    if (data == null) return null;
    final syncedRaw = data['syncedLyrics'] as String?;
    final plainRaw = data['plainLyrics'] as String?;
    return LyricsResult(
      synced: syncedRaw != null ? parseLrc(syncedRaw) : const [],
      plain: plainRaw,
      provider: 'LRCLIB',
    );
  }

  String _cleanTitle(String raw) {
    return raw
        .replaceAll(
          RegExp(
            r'\s*[\(\[](?:official\s*(?:audio|video|music\s*video|lyric\s*video)|lyrics?|hd|4k|audio|mv)[\)\]]',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
  }

  List<LyricLine> parseLrc(String raw) {
    final lines = <LyricLine>[];
    for (final line in raw.split('\n')) {
      final match = _lrcLinePattern.firstMatch(line.trim());
      if (match == null) continue;
      final minutes = int.parse(match.group(1)!);
      final seconds = int.parse(match.group(2)!);
      final fracStr = match.group(3) ?? '0';
      final ms = int.parse(fracStr.padRight(3, '0').substring(0, 3));
      final text = match.group(4)?.trim() ?? '';
      lines.add(
        LyricLine(
          timestamp: Duration(minutes: minutes, seconds: seconds, milliseconds: ms),
          text: text,
        ),
      );
    }
    lines.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return lines;
  }
}
