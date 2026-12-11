import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import '../../core/app_log.dart';
import '../../core/constants/app_constants.dart';
import '../models/lyric_line.dart';
import '../models/track.dart';
import 'innertube_service.dart' show YtmLyrics;
import 'radio_queue.dart';

export 'innertube_service.dart' show YtmLyrics;

/// A candidate lyrics entry returned by a provider prior to match scoring.
class LyricsCandidate {
  final String provider;
  final String title;
  final String artist;
  final Duration? duration;
  final String? syncedLyrics;
  final String? plainLyrics;
  final bool instrumental;
  final String? trackId;

  /// Set for two-step providers (Netease) whose lyric body is fetched only
  /// after search metadata is accepted by [LyricsService.pickBest].
  final bool deferContent;

  const LyricsCandidate({
    required this.provider,
    required this.title,
    required this.artist,
    this.duration,
    this.syncedLyrics,
    this.plainLyrics,
    this.instrumental = false,
    this.trackId,
    this.deferContent = false,
  });

  bool get hasSynced => syncedLyrics?.trim().isNotEmpty == true;
  bool get hasPlain => plainLyrics?.trim().isNotEmpty == true;
  bool get hasContent => hasSynced || hasPlain;
}

class _ScoredCandidate {
  final LyricsCandidate candidate;
  final double titleSim;
  final double artistSim;
  final bool artistMatches;
  final double? durDiffSec;
  final bool accepted;

  const _ScoredCandidate({
    required this.candidate,
    required this.titleSim,
    required this.artistSim,
    required this.artistMatches,
    required this.durDiffSec,
    required this.accepted,
  });
}

class _MatchHit {
  final LyricsResult result;
  final _ScoredCandidate? scored;
  final String query;
  final int candidateCount;
  final String? ytmSource;

  const _MatchHit({
    required this.result,
    this.scored,
    required this.query,
    this.candidateCount = 0,
    this.ytmSource,
  });
}

/// Fetches verified time-synced LRC lyrics from LRCLIB with Netease and
/// optional YouTube Music fallbacks.
///
/// Lookup order: memory -> disk (versioned JSON per track) -> network
/// (LRCLIB synced -> Netease synced -> YouTube Music synced -> best accepted
/// plain from LRCLIB/Netease -> YouTube Music plain).
// ponytail: no size cap or eviction on the disk cache, files are a few KB each;
// add LRU by file mtime if the lyrics_cache_v2 folder ever matters.
class LyricsService {
  static const int cacheVersion = 2;
  static const double minTitleSimilarity = 0.85;
  static const double minArtistSimilarity = 0.80;
  static const double closeDurationToleranceSec = 2.0;
  static const double maxDurationDiffSec = 5.0;
  static const int _maxNeteaseLyricFetches = 3;
  static const String _neteaseBaseUrl = 'https://music.163.com/api';
  static const String _userAgent = 'Senritsu/1.0 (https://github.com/senritsu)';
  static const Map<String, String> _lrclibHeaders = {'User-Agent': _userAgent};
  static const Map<String, String> _neteaseHeaders = {
    'User-Agent': _userAgent,
    'Referer': 'https://music.163.com/',
  };

  static final RegExp _lrcLeadingTimestampsRe =
      RegExp(r'^(?:\s*\[\d+:\d{2}(?:[.:]\d{1,3})?\])+');
  static final RegExp _lrcTimestampRe =
      RegExp(r'\[(\d+):(\d{2})(?:[.:](\d{1,3}))?\]');
  static final RegExp _lrcOffsetRe =
      RegExp(r'^\[offset\s*:\s*([+-]?\d+)\s*\]$', caseSensitive: false);
  static final RegExp _lrcMetadataRe = RegExp(
    r'^\[(?:ar|ti|al|au|by|length|offset|re|ve):.*\]$',
    caseSensitive: false,
  );
  static final RegExp _lrcCreditLineRe = RegExp(
    r'^(?:'
    r'作[词詞]|作曲|[编編]曲|[制製]作人?|原唱|演唱|[词詞]曲|和[声聲]|混音|[录錄]音|母[带帶]|'
    r'lyrics\s+by|written\s+by|composed\s+by|arranged\s+by|produced\s+by|'
    r'words\s+by|music\s+by'
    r')\s*[:：]\s*\S',
    caseSensitive: false,
  );
  static const Duration _introCreditWindow = Duration(seconds: 15);

  final Dio _dio;
  final Future<Directory> Function() _cacheDir;
  final bool _usingDefaultCacheDir;
  final Future<YtmLyrics?> Function(String videoId)? _ytMusicLyrics;
  final Map<String, LyricsResult> _cache = {};
  bool _legacyCleaned = false;

  /// [cacheDir] returns the folder holding the per-track JSON files; defaults
  /// to `<application support>/lyrics_cache_v2` (not purged by iOS).
  /// [ytMusicLyrics], when provided, is consulted only when LRCLIB and Netease
  /// yield no accepted synced candidate and the track carries a `videoId`.
  LyricsService({
    Dio? dio,
    Future<Directory> Function()? cacheDir,
    this._ytMusicLyrics,
  })  : _cacheDir = cacheDir ?? _defaultCacheDir,
        _usingDefaultCacheDir = cacheDir == null,
        _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 10),
              ),
            );

  static Future<Directory> _defaultCacheDir() async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}${Platform.pathSeparator}lyrics_cache_v2');
  }

  Future<void> _cleanupLegacyCache() async {
    if (_legacyCleaned || !_usingDefaultCacheDir) return;
    _legacyCleaned = true;
    try {
      final base = await getApplicationSupportDirectory();
      final legacy = Directory(
        '${base.path}${Platform.pathSeparator}lyrics_cache',
      );
      if (await legacy.exists()) {
        await legacy.delete(recursive: true);
      }
    } catch (_) {}
  }

  /// Picks the highest-ranked [LyricsCandidate] that satisfies title, artist,
  /// and duration thresholds for [track], or `null` when none qualifies.
  static LyricsCandidate? pickBest(
    Track track,
    List<LyricsCandidate> candidates,
  ) {
    final evaluated = _evaluate(track, candidates);
    return evaluated.accepted.isEmpty
        ? null
        : evaluated.accepted.first.candidate;
  }

  static ({List<_ScoredCandidate> accepted, List<_ScoredCandidate> rejected})
      _evaluate(Track track, List<LyricsCandidate> candidates) {
    final trackTitles = trackTitleKeys(track);
    final trackArtists = normalizedArtistKeys(track.artist);
    final accepted = <_ScoredCandidate>[];
    final rejected = <_ScoredCandidate>[];
    for (final candidate in candidates) {
      final scored = _scoreCandidate(track, trackTitles, trackArtists, candidate);
      if (scored.accepted) {
        accepted.add(scored);
      } else {
        rejected.add(scored);
      }
    }
    accepted.sort(_compareAccepted);
    rejected.sort(_compareRejected);
    return (accepted: accepted, rejected: rejected);
  }

  static _ScoredCandidate _scoreCandidate(
    Track track,
    Set<String> trackTitles,
    Set<String> trackArtists,
    LyricsCandidate candidate,
  ) {
    final candTitles = normalizedTitleKeys(
      candidate.title,
      artist: candidate.artist,
    );
    final candArtists = normalizedArtistKeys(candidate.artist);

    final titleExact =
        trackTitles.isNotEmpty && trackTitles.any(candTitles.contains);
    final titleSim =
        titleExact ? 1.0 : _bestSetSimilarity(trackTitles, candTitles);

    final artistExact =
        trackArtists.isNotEmpty && trackArtists.any(candArtists.contains);
    final artistSim =
        artistExact ? 1.0 : _bestSetSimilarity(trackArtists, candArtists);

    final candDur = candidate.duration;
    final double? durDiffSec = (track.duration > Duration.zero &&
            candDur != null &&
            candDur > Duration.zero)
        ? (track.duration.inMilliseconds - candDur.inMilliseconds).abs() / 1000.0
        : null;

    final titleMatches = titleExact || titleSim >= minTitleSimilarity;
    final artistMatches = artistExact || artistSim >= minArtistSimilarity;
    final closeDuration =
        durDiffSec != null && durDiffSec <= closeDurationToleranceSec;
    final durationOk = durDiffSec == null || durDiffSec <= maxDurationDiffSec;
    final usable = !candidate.instrumental &&
        (candidate.hasContent || candidate.deferContent);
    final accepted =
        usable && titleMatches && (artistMatches || closeDuration) && durationOk;

    return _ScoredCandidate(
      candidate: candidate,
      titleSim: titleSim,
      artistSim: artistSim,
      artistMatches: artistMatches,
      durDiffSec: durDiffSec,
      accepted: accepted,
    );
  }

  static int _compareAccepted(_ScoredCandidate a, _ScoredCandidate b) {
    if (a.candidate.hasSynced != b.candidate.hasSynced) {
      return a.candidate.hasSynced ? -1 : 1;
    }
    final durA = a.durDiffSec;
    final durB = b.durDiffSec;
    if (durA != null && durB != null) {
      final cmp = durA.compareTo(durB);
      if (cmp != 0) return cmp;
    } else if (durA != null || durB != null) {
      return durA != null ? -1 : 1;
    }
    final titleCmp = b.titleSim.compareTo(a.titleSim);
    if (titleCmp != 0) return titleCmp;
    if (a.artistMatches != b.artistMatches) {
      return a.artistMatches ? -1 : 1;
    }
    return b.artistSim.compareTo(a.artistSim);
  }

  static int _compareRejected(_ScoredCandidate a, _ScoredCandidate b) {
    final titleCmp = b.titleSim.compareTo(a.titleSim);
    if (titleCmp != 0) return titleCmp;
    if (a.artistMatches != b.artistMatches) {
      return a.artistMatches ? -1 : 1;
    }
    final durA = a.durDiffSec;
    final durB = b.durDiffSec;
    if (durA != null && durB != null) return durA.compareTo(durB);
    if (durA != null || durB != null) return durA != null ? -1 : 1;
    return 0;
  }

  static double _bestSetSimilarity(Set<String> a, Set<String> b) {
    if (a.isEmpty || b.isEmpty) return 0.0;
    var best = 0.0;
    for (final left in a) {
      final leftRunes = left.runes.toList(growable: false);
      if (leftRunes.isEmpty || leftRunes.length > 500) continue;
      for (final right in b) {
        final rightRunes = right.runes.toList(growable: false);
        if (rightRunes.isEmpty || rightRunes.length > 500) continue;
        final maxLen = max(leftRunes.length, rightRunes.length);
        final sim = 1.0 - (_levenshtein(leftRunes, rightRunes) / maxLen);
        if (sim > best) best = sim;
      }
    }
    return best;
  }

  static int _levenshtein(List<int> a, List<int> b) {
    final m = a.length;
    final n = b.length;
    var prev = List<int>.generate(n + 1, (j) => j, growable: false);
    var curr = List<int>.filled(n + 1, 0, growable: false);
    for (var i = 1; i <= m; i++) {
      curr[0] = i;
      final ai = a[i - 1];
      for (var j = 1; j <= n; j++) {
        final sub = prev[j - 1] + (ai == b[j - 1] ? 0 : 1);
        final ins = curr[j - 1] + 1;
        final del = prev[j] + 1;
        curr[j] = min(sub, min(ins, del));
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }
    return prev[n];
  }

  static String _fmtDurDiff(double? sec) =>
      sec == null ? 'na' : '${sec.toStringAsFixed(1)}s';

  static Object? _tryJsonDecode(String raw) {
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic>? _decodeJsonMap(Object? data) {
    final decoded = data is String ? _tryJsonDecode(data) : data;
    return decoded is Map<String, dynamic> ? decoded : null;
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
            'provider=${fromDisk.provider} synced=${fromDisk.synced.length}',
      );
      return _cache[track.id] = fromDisk;
    }

    const empty = LyricsResult(synced: [], provider: 'none');
    final cleanTitle = cleanTitleForLookup(track.title, artist: track.artist);
    final primaryArtist = primaryArtistForLookup(track.artist);

    _MatchHit? syncedHit;
    _MatchHit? plainFallback;
    _MatchHit? ytmPlainFallback;
    var answered = true;
    var totalRejected = 0;
    _ScoredCandidate? bestRejected;

    void recordRejected(List<_ScoredCandidate> rejected) {
      if (rejected.isEmpty) return;
      totalRejected += rejected.length;
      final top = rejected.first;
      final current = bestRejected;
      if (current == null || _compareRejected(top, current) < 0) {
        bestRejected = top;
      }
    }

    void recordPlainFallback(_MatchHit candidate) {
      final current = plainFallback;
      final candScored = candidate.scored;
      final currScored = current?.scored;
      if (current == null ||
          (candScored != null &&
              currScored != null &&
              _compareAccepted(candScored, currScored) < 0)) {
        plainFallback = candidate;
      }
    }

    if (cleanTitle.isNotEmpty) {
      final freeQuery =
          primaryArtist.isEmpty ? cleanTitle : '$cleanTitle $primaryArtist';
      final lrclibQueries = <(String, String, Map<String, dynamic>, bool)>[
        (
          'get',
          '/get',
          {
            'track_name': cleanTitle,
            if (primaryArtist.isNotEmpty) 'artist_name': primaryArtist,
            if (track.duration.inSeconds > 0) 'duration': track.duration.inSeconds,
          },
          true,
        ),
        (
          'search',
          '/search',
          {
            'track_name': cleanTitle,
            if (primaryArtist.isNotEmpty) 'artist_name': primaryArtist,
          },
          false,
        ),
        ('q', '/search', {'q': freeQuery}, false),
      ];

      for (final (queryName, path, params, singleObject) in lrclibQueries) {
        final res = await _fetchLrclib(path, params, singleObject: singleObject);
        answered = answered && res.answered;
        if (res.candidates.isEmpty) continue;
        final evaluated = _evaluate(track, res.candidates);
        recordRejected(evaluated.rejected);
        if (evaluated.accepted.isNotEmpty) {
          final picked = evaluated.accepted.first;
          final built = _resultFromLrclib(picked.candidate);
          if (!built.isEmpty) {
            final matchHit = _MatchHit(
              result: built,
              scored: picked,
              query: queryName,
              candidateCount: res.candidates.length,
            );
            if (built.hasSynced) {
              syncedHit = matchHit;
              break;
            }
            recordPlainFallback(matchHit);
          }
        }
      }

      if (syncedHit == null) {
        final netease = await _tryNetease(track, freeQuery);
        answered = answered && netease.answered;
        recordRejected(netease.rejected);
        final neteaseHit = netease.hit;
        if (neteaseHit != null) {
          if (neteaseHit.result.hasSynced) {
            syncedHit = neteaseHit;
          } else {
            recordPlainFallback(neteaseHit);
          }
        }
      }
    }

    final ytmFetcher = _ytMusicLyrics;
    final videoId = track.videoId;
    if (syncedHit == null &&
        ytmFetcher != null &&
        videoId != null &&
        videoId.isNotEmpty) {
      try {
        final ytm = await ytmFetcher(videoId);
        if (ytm != null && !ytm.isEmpty) {
          if (ytm.hasSynced) {
            syncedHit = _MatchHit(
              result: LyricsResult(
                synced: ytm.synced,
                plain: ytm.plain,
                provider: 'YouTube Music',
              ),
              query: 'ytmusic',
              ytmSource: ytm.source,
            );
          } else {
            ytmPlainFallback = _MatchHit(
              result: LyricsResult(
                synced: const [],
                plain: ytm.plain?.trim(),
                provider: 'YouTube Music',
              ),
              query: 'ytmusic',
              ytmSource: ytm.source,
            );
          }
        }
      } on DioException catch (e) {
        if (e.response == null) answered = false;
      } catch (_) {
        answered = false;
      }
    }

    final bestPlain = plainFallback;
    final chosen = syncedHit ?? bestPlain ?? ytmPlainFallback;
    if (chosen != null) {
      final result = chosen.result;
      final scored = chosen.scored;
      final isPlainFallback = syncedHit == null;
      final upgradedPart =
          !isPlainFallback && bestPlain != null ? ' upgradedFromPlain=true' : '';
      _cache[track.id] = result;
      await _writeDisk(track.id, result);
      if (scored != null) {
        logEvent(
          'lyrics',
          'fetch id=${track.id} source=network found=true '
              'provider=${result.provider} query=${chosen.query} '
              'durDiff=${_fmtDurDiff(scored.durDiffSec)} '
              'titleSim=${scored.titleSim.toStringAsFixed(2)} '
              'artist=${scored.artistMatches ? 'match' : 'miss'} '
              'candidates=${chosen.candidateCount} '
              'plainFallback=$isPlainFallback$upgradedPart '
              'synced=${result.synced.length}',
        );
      } else {
        final ytmSrc = chosen.ytmSource;
        final attrPart =
            ytmSrc != null && ytmSrc.isNotEmpty ? ' attribution=$ytmSrc' : '';
        logEvent(
          'lyrics',
          'fetch id=${track.id} source=network found=true '
              'provider=${result.provider} query=${chosen.query} '
              'plainFallback=$isPlainFallback$upgradedPart '
              'synced=${result.synced.length}$attrPart',
        );
      }
      return result;
    }

    // Only remember "no lyrics" when every queried service actually answered;
    // a request that got no response (offline, timeout, DNS) is retried next time.
    if (answered) _cache[track.id] = empty;
    final best = bestRejected;
    final bestInfo = best == null
        ? ''
        : ' bestDurDiff=${_fmtDurDiff(best.durDiffSec)}'
            ' bestTitleSim=${best.titleSim.toStringAsFixed(2)}'
            ' bestArtist=${best.artistMatches ? 'match' : 'miss'}';
    logEvent(
      'lyrics',
      'fetch id=${track.id} source=network found=false answered=$answered '
          'rejected=$totalRejected$bestInfo',
    );
    return empty;
  }

  Future<File> _cacheFile(String trackId) async {
    final dir = await _cacheDir();
    final name = trackId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return File('${dir.path}${Platform.pathSeparator}$name.json');
  }

  /// Corrupt, unversioned, stale-version, missing or unreadable file = miss.
  Future<LyricsResult?> _readDisk(String trackId) async {
    if (!_legacyCleaned && _usingDefaultCacheDir) {
      unawaited(_cleanupLegacyCache());
    }
    try {
      final file = await _cacheFile(trackId);
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic> || decoded['v'] != cacheVersion) {
        return null;
      }
      final result = LyricsResult.fromJson(decoded);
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
      final payload = <String, dynamic>{...result.toJson(), 'v': cacheVersion};
      await file.writeAsString(jsonEncode(payload), flush: true);
    } catch (_) {}
  }

  Future<({List<LyricsCandidate> candidates, bool answered})> _fetchLrclib(
    String path,
    Map<String, dynamic> queryParameters, {
    required bool singleObject,
  }) async {
    try {
      final res = await _dio.get<dynamic>(
        '${AppConstants.lrcLibBaseUrl}$path',
        queryParameters: queryParameters,
        options: Options(headers: _lrclibHeaders),
      );
      final data =
          res.data is String ? _tryJsonDecode(res.data as String) : res.data;
      if (singleObject) {
        if (data is Map<String, dynamic>) {
          return (candidates: [_candidateFromLrclib(data)], answered: true);
        }
        return (candidates: const <LyricsCandidate>[], answered: true);
      }
      if (data is List) {
        final candidates = <LyricsCandidate>[
          for (final item in data)
            if (item is Map<String, dynamic>) _candidateFromLrclib(item),
        ];
        return (candidates: candidates, answered: true);
      }
      return (candidates: const <LyricsCandidate>[], answered: true);
    } on DioException catch (e) {
      return (
        candidates: const <LyricsCandidate>[],
        answered: e.response != null,
      );
    } catch (_) {
      return (candidates: const <LyricsCandidate>[], answered: true);
    }
  }

  LyricsCandidate _candidateFromLrclib(Map<String, dynamic> data) {
    final title =
        (data['trackName'] as String?) ?? (data['name'] as String?) ?? '';
    final artist = (data['artistName'] as String?) ?? '';
    final durRaw = data['duration'];
    final duration = durRaw is num && durRaw > 0
        ? Duration(milliseconds: (durRaw * 1000).round())
        : null;
    final instrumental = data['instrumental'] == true;
    final syncedRaw = data['syncedLyrics'] as String?;
    final hasUsableSynced = syncedRaw != null &&
        parseLrc(syncedRaw).any((line) => line.text.isNotEmpty);
    final plainRaw = data['plainLyrics'] as String?;
    final cleanedPlain = plainRaw != null ? _cleanPlainLyrics(plainRaw) : null;
    return LyricsCandidate(
      provider: 'LRCLIB',
      title: title,
      artist: artist,
      duration: duration,
      syncedLyrics: hasUsableSynced ? syncedRaw : null,
      plainLyrics:
          cleanedPlain != null && cleanedPlain.isNotEmpty ? cleanedPlain : null,
      instrumental: instrumental,
    );
  }

  LyricsResult _resultFromLrclib(LyricsCandidate candidate) {
    final synced = candidate.syncedLyrics != null
        ? parseLrc(candidate.syncedLyrics!)
        : const <LyricLine>[];
    return LyricsResult(
      synced: synced,
      plain: candidate.plainLyrics,
      provider: candidate.provider,
    );
  }

  /// Uses Netease `/api/search/get` (not `/web`, which now wraps `result` as an
  /// opaque hex string) and decodes via `ResponseType.plain` because Netease
  /// serves JSON with `Content-Type: text/plain;charset=UTF-8`.
  Future<({_MatchHit? hit, List<_ScoredCandidate> rejected, bool answered})>
      _tryNetease(Track track, String query) async {
    try {
      final searchRes = await _dio.get<dynamic>(
        '$_neteaseBaseUrl/search/get',
        queryParameters: {
          's': query,
          'type': '1',
          'limit': '8',
          'offset': '0',
        },
        options: Options(
          responseType: ResponseType.plain,
          headers: _neteaseHeaders,
        ),
      );
      final map = _decodeJsonMap(searchRes.data);
      if (map == null) {
        return (hit: null, rejected: const <_ScoredCandidate>[], answered: false);
      }
      final code = map['code'];
      if (code is int && code != 200) {
        return (hit: null, rejected: const <_ScoredCandidate>[], answered: false);
      }
      final resultObj = map['result'];
      if (resultObj is! Map) {
        return (hit: null, rejected: const <_ScoredCandidate>[], answered: false);
      }
      final songs = resultObj['songs'];
      if (songs is! List || songs.isEmpty) {
        return (hit: null, rejected: const <_ScoredCandidate>[], answered: true);
      }

      final candidates = <LyricsCandidate>[];
      for (final item in songs) {
        if (item is! Map) continue;
        final rawId = item['id'];
        final id = rawId == null ? '' : '$rawId'.trim();
        if (id.isEmpty) continue;
        final title = (item['name'] as String?) ?? '';
        final artistList =
            (item['artists'] as List?) ?? (item['ar'] as List?) ?? const [];
        final artistNames = <String>[];
        for (final entry in artistList) {
          if (entry is Map) {
            final name = (entry['name'] as String?)?.trim();
            if (name != null && name.isNotEmpty) artistNames.add(name);
          }
        }
        final durRaw = item['duration'] ?? item['dt'];
        final duration = durRaw is num && durRaw > 0
            ? Duration(milliseconds: durRaw.round())
            : null;
        candidates.add(
          LyricsCandidate(
            provider: 'Netease',
            title: title,
            artist: artistNames.join(', '),
            duration: duration,
            trackId: id,
            deferContent: true,
          ),
        );
      }
      if (candidates.isEmpty) {
        return (hit: null, rejected: const <_ScoredCandidate>[], answered: true);
      }

      final evaluated = _evaluate(track, candidates);
      final rejected = List<_ScoredCandidate>.of(evaluated.rejected);
      var answered = true;
      _MatchHit? plainFallback;

      final limit = min(evaluated.accepted.length, _maxNeteaseLyricFetches);
      for (var i = 0; i < limit; i++) {
        final scored = evaluated.accepted[i];
        final id = scored.candidate.trackId;
        if (id == null || id.isEmpty) continue;
        final lyricRes = await _fetchNeteaseLyric(id);
        answered = answered && lyricRes.answered;
        final built = lyricRes.result;
        if (built == null || built.isEmpty) {
          rejected.add(scored);
          continue;
        }
        final candidateHit = _MatchHit(
          result: built,
          scored: scored,
          query: 'netease',
          candidateCount: candidates.length,
        );
        if (built.hasSynced) {
          rejected.sort(_compareRejected);
          return (hit: candidateHit, rejected: rejected, answered: true);
        }
        plainFallback ??= candidateHit;
      }
      rejected.sort(_compareRejected);
      return (hit: plainFallback, rejected: rejected, answered: answered);
    } on DioException catch (e) {
      return (
        hit: null,
        rejected: const <_ScoredCandidate>[],
        answered: e.response != null,
      );
    } catch (_) {
      return (hit: null, rejected: const <_ScoredCandidate>[], answered: true);
    }
  }

  Future<({LyricsResult? result, bool answered})> _fetchNeteaseLyric(
    String id,
  ) async {
    try {
      final res = await _dio.get<dynamic>(
        '$_neteaseBaseUrl/song/lyric',
        queryParameters: {'id': id, 'lv': '-1', 'kv': '-1', 'tv': '-1'},
        options: Options(
          responseType: ResponseType.plain,
          headers: _neteaseHeaders,
        ),
      );
      final map = _decodeJsonMap(res.data);
      if (map == null) return (result: null, answered: false);
      final code = map['code'];
      if (code is int && code != 200) return (result: null, answered: false);
      if (map['nolyric'] == true || map['uncollected'] == true) {
        return (result: null, answered: true);
      }
      final lrcObj = map['lrc'];
      final rawLrc = lrcObj is Map ? lrcObj['lyric'] as String? : null;
      if (rawLrc == null || rawLrc.trim().isEmpty) {
        return (result: null, answered: true);
      }
      final synced = parseLrc(rawLrc);
      if (synced.any((line) => line.text.isNotEmpty)) {
        return (
          result: LyricsResult(synced: synced, provider: 'Netease'),
          answered: true,
        );
      }
      if (_lrcTimestampRe.hasMatch(rawLrc)) {
        return (result: null, answered: true);
      }
      final plain = _cleanPlainLyrics(rawLrc);
      if (plain.isNotEmpty) {
        return (
          result: LyricsResult(
            synced: const [],
            plain: plain,
            provider: 'Netease',
          ),
          answered: true,
        );
      }
      return (result: null, answered: true);
    } on DioException catch (e) {
      return (result: null, answered: e.response != null);
    } catch (_) {
      return (result: null, answered: true);
    }
  }

  String _cleanPlainLyrics(String raw) {
    final out = <String>[];
    var inLeadingCredits = true;
    for (final rawLine in raw.replaceAll('\r', '').split('\n')) {
      final trimmed = rawLine.trim();
      if (_lrcMetadataRe.hasMatch(trimmed)) continue;
      if (trimmed.isEmpty) {
        if (out.isNotEmpty) out.add('');
        continue;
      }
      if (inLeadingCredits && _lrcCreditLineRe.hasMatch(trimmed)) continue;
      inLeadingCredits = false;
      out.add(rawLine.trimRight());
    }
    while (out.isNotEmpty && out.last.isEmpty) {
      out.removeLast();
    }
    return out.join('\n');
  }

  /// Parses synced LRC text into sorted [LyricLine]s.
  ///
  /// Supports multiple leading timestamps per line, global `[offset:+/-ms]`
  /// (positive values shift lyrics earlier, i.e. `timestamp - offset`, clamped
  /// at zero), 1–3 digit sub-second fractions, and minutes >= 100. Skips
  /// standard metadata tags and intro `label : value` credit lines.
  List<LyricLine> parseLrc(String raw) {
    final rawLines = raw.split('\n');
    var offsetMs = 0;
    for (final rawLine in rawLines) {
      final offsetMatch = _lrcOffsetRe.firstMatch(rawLine.trim());
      if (offsetMatch != null) {
        offsetMs = int.tryParse(offsetMatch.group(1)!) ?? 0;
        break;
      }
    }

    final lines = <LyricLine>[];
    for (final rawLine in rawLines) {
      final line = rawLine.trim();
      if (line.isEmpty || _lrcMetadataRe.hasMatch(line)) continue;
      final leading = _lrcLeadingTimestampsRe.firstMatch(line);
      if (leading == null) continue;
      final text = line.substring(leading.end).trim();
      for (final match in _lrcTimestampRe.allMatches(leading.group(0)!)) {
        final minutes = int.parse(match.group(1)!);
        final seconds = int.parse(match.group(2)!);
        final fracStr = match.group(3) ?? '0';
        final ms = int.parse(fracStr.padRight(3, '0').substring(0, 3));
        final adjustedMs = (minutes * 60 + seconds) * 1000 + ms - offsetMs;
        lines.add(
          LyricLine(
            timestamp: Duration(milliseconds: adjustedMs < 0 ? 0 : adjustedMs),
            text: text,
          ),
        );
      }
    }

    lines.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    final cleaned = <LyricLine>[];
    var inLeadingCredits = true;
    for (final entry in lines) {
      if (entry.text.isEmpty) {
        cleaned.add(entry);
        continue;
      }
      if ((inLeadingCredits || entry.timestamp <= _introCreditWindow) &&
          _lrcCreditLineRe.hasMatch(entry.text)) {
        continue;
      }
      inLeadingCredits = false;
      cleaned.add(entry);
    }
    return cleaned;
  }
}
