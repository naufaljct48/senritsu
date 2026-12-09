import 'package:dio/dio.dart';
import '../../core/constants/app_constants.dart';
import '../models/lyric_line.dart';
import '../models/track.dart';

/// Fetches time-synced LRC lyrics from LRCLIB with fuzzy search fallback & caching.
class LyricsService {
  final Dio _dio;
  final Map<String, LyricsResult> _cache = {};

  static final RegExp _lrcLinePattern =
      RegExp(r'^\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]\s*(.*)$');

  LyricsService({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 10),
              ),
            );

  Future<LyricsResult> fetchLyrics(Track track) async {
    final cached = _cache[track.id];
    if (cached != null) return cached;

    final cleanTitle = _cleanTitle(track.title);
    final cleanArtist = track.artist.split(',').first.trim();

    // 1. Exact lookup
    LyricsResult? result = await _tryExactGet(
      title: cleanTitle,
      artist: cleanArtist,
      album: track.album,
      durationSec: track.duration.inSeconds,
    );

    // 2. Fuzzy search fallback (crucial for YT Music titles with "(Official Audio)" etc.)
    if (result == null || result.isEmpty) {
      result = await _tryFuzzySearch(cleanTitle, cleanArtist);
    }

    final finalResult = result ?? const LyricsResult(synced: [], provider: 'none');
    _cache[track.id] = finalResult;
    return finalResult;
  }

  Future<LyricsResult?> _tryExactGet({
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
      return _mapPayload(res.data);
    } catch (_) {
      return null;
    }
  }

  Future<LyricsResult?> _tryFuzzySearch(String title, String artist) async {
    try {
      final res = await _dio.get<List<dynamic>>(
        '${AppConstants.lrcLibBaseUrl}/search',
        queryParameters: {'q': '$title $artist'},
        options: Options(
          headers: const {'User-Agent': 'Senritsu/1.0 (https://github.com/senritsu)'},
        ),
      );
      final list = res.data;
      if (list == null || list.isEmpty) return null;

      // Prefer entries that actually have syncedLyrics
      final withSynced = list.cast<Map<String, dynamic>>().where(
            (e) => (e['syncedLyrics'] as String?)?.trim().isNotEmpty == true,
          );
      final picked = withSynced.isNotEmpty
          ? withSynced.first
          : list.first as Map<String, dynamic>;
      return _mapPayload(picked);
    } catch (_) {
      return null;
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
