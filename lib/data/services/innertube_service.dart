import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import '../../core/app_log.dart';
import '../../core/constants/app_constants.dart';
import '../models/lyric_line.dart';
import '../models/playlist.dart';
import '../models/track.dart';
import 'local_stream_proxy.dart';
import 'network_type.dart';
import 'player_route.dart';
import 'stream_selection.dart';
import 'web_player.dart';

class HomeShelf {
  final String title;
  final String? subtitle;
  final List<Track> tracks;

  const HomeShelf({
    required this.title,
    this.subtitle,
    required this.tracks,
  });
}

class YtmLyrics {
  final List<LyricLine> synced;
  final String? plain;
  final String? source;

  const YtmLyrics({
    this.synced = const [],
    this.plain,
    this.source,
  });

  bool get hasSynced => synced.any((l) => l.text.isNotEmpty && l.text != '♪');
  bool get isEmpty => !hasSynced && (plain == null || plain!.trim().isEmpty);
}

class ResolvedAudioStream {
  final String url;
  final Map<String, String> headers;

  /// Resolved under data saver (lowest-bitrate-first selection).
  final bool lowQuality;

  /// True when the stream is a video file (web player or muxed fallback).
  final bool isVideo;

  const ResolvedAudioStream({
    required this.url,
    this.headers = const {},
    this.lowQuality = false,
    this.isVideo = false,
  });
}

class _CachedStream {
  final ResolvedAudioStream stream;
  final DateTime expiresAt;
  const _CachedStream(this.stream, this.expiresAt);
  bool get isValid => DateTime.now().isBefore(expiresAt);
}

class _LookupRunState {
  bool expired = false;
  bool finished = false;
  bool sawRefusal = false;
  StreamFailure? primaryFailure;
  final Completer<void> _stopped = Completer<void>();

  bool get stopped => expired || finished;
  Future<void> get stoppedFuture => _stopped.future;

  void markExpired() {
    expired = true;
    if (!_stopped.isCompleted) _stopped.complete();
  }

  void markFinished() {
    finished = true;
    if (!_stopped.isCompleted) _stopped.complete();
  }
}

/// Pure-client YouTube Music InnerTube & Audio Stream Resolver.
///
/// Features:
/// - YT Music `WEB_REMIX` Songs search (with `youtube_explode_dart` fallback)
/// - YT Music `next` Up-Next / Radio recommendations
/// - Audio stream resolver (`VISIONOS` over IPv6-first / IPv4 routes with
///   connection renewal and visitor-id rotation -> optional on-device
///   `WEB_REMIX` web player, or `youtube_explode_dart` ANDROID where there is
///   no web player, when Video Fallback is on -> user-configured Piped)
/// - 4-hour in-memory URL cache so pre-resolved background transitions are instant
class InnerTubeService {
  static const int maxVisionOsQuestionsPlay = 12;
  static const int maxVisionOsQuestionsPreResolve = 8;

  final Dio _dio;
  final YoutubeExplode _yt;
  final List<PlayerRoute> _playerRoutes;
  final bool _ownsPlayerRoutes;
  final WebPlayer? _webPlayer;
  final Future<String?> Function()? _loadPlayerVisitor;
  final Future<void> Function(String? visitorData)? _savePlayerVisitor;
  final Duration _lookupLimit;

  /// Keyed by [_cacheKey] so saver and normal URLs never mix.
  final Map<String, _CachedStream> _streamCache = {};
  /// Last non-retryable failed resolve per videoId (`unavailable` / unknown);
  /// only [preResolve] consults it.
  final Map<String, DateTime> _failedAt = {};
  final Map<String, StreamFailure> _lookupFailures = {};
  static const _failureMemory = Duration(minutes: 10);

  /// User setting. When true, a track with no working VISIONOS audio-only
  /// stream may fall back to the on-device `WEB_REMIX` web player (`itag` 18),
  /// or to `youtube_explode` ANDROID when no web player is wired up.
  bool _allowVideoFallback = false;
  bool get allowVideoFallback => _allowVideoFallback;
  set allowVideoFallback(bool value) {
    final turnedOn = value && !_allowVideoFallback;
    final turnedOff = !value && _allowVideoFallback;
    _allowVideoFallback = value;
    if (turnedOn && _webPlayer != null) {
      unawaited(_webPlayer.warmUp());
    } else if (turnedOff) {
      _streamCache.removeWhere((_, entry) => entry.stream.isVideo);
    }
  }

  /// True when an on-device [WebPlayer] fallback is wired up.
  bool get canUseWebPlayer => _webPlayer != null;

  DateTime? _lastWebPlayerSuccessAt;
  static const Duration _recentWebPlayerWindow = Duration(minutes: 10);
  String? _visitorData;
  /// Anonymous visitor id for the VISIONOS player request; kept apart from
  /// [_visitorData], which may belong to the signed-in YT Music session.
  String? _playerVisitorData;
  String? _savedPlayerVisitorData;
  /// Visitor id and song that already delivered a full-length stream in this
  /// app session, used to distinguish a dead id from one broken song.
  String? _provenVisitorId;
  String? _provenVisitorVideoId;
  /// Last route that delivered a song in this app session (memory only).
  PlayerRoute? _preferredRoute;
  static const Duration _routeUnreachableCooldown = Duration(minutes: 2);
  final Map<PlayerRoute, DateTime> _routeCooldownUntil = {};
  bool _playerVisitorLoaded = false;
  Future<void>? _playerVisitorLoadFuture;
  String? _authCookie;
  String? _sapisid;

  Duration get lookupLimit => _lookupLimit;

  /// Why the last stream lookup for [videoId] returned null; cleared on success.
  StreamFailure? lookupFailureFor(String videoId) => _lookupFailures[videoId];

  bool get isAuthenticated =>
      _authCookie != null && _authCookie!.isNotEmpty && _sapisid != null;

  /// Extracts `SAPISID` or `__Secure-3PAPISID` from a browser Cookie header string.
  static String? extractSapisid(String cookieHeader) {
    for (final raw in cookieHeader.split(';')) {
      final idx = raw.indexOf('=');
      if (idx <= 0) continue;
      final name = raw.substring(0, idx).trim();
      final val = raw.substring(idx + 1).trim();
      if ((name == 'SAPISID' || name == '__Secure-3PAPISID') &&
          val.isNotEmpty) {
        return val;
      }
    }
    return null;
  }

  /// Generates Google's standard `SAPISIDHASH <ts>_<sha1>` Authorization header.
  static String buildSapisidHash(
    String sapisid, {
    String origin = 'https://music.youtube.com',
    int? timestampSec,
  }) {
    final ts = timestampSec ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
    final digest = sha1.convert(utf8.encode('$ts $sapisid $origin')).toString();
    return 'SAPISIDHASH ${ts}_$digest';
  }

  void setAuthCookie(String? cookie, {String? visitorData}) {
    if (cookie == null || cookie.trim().isEmpty) {
      _authCookie = null;
      _sapisid = null;
      return;
    }
    _authCookie = cookie.trim();
    _sapisid = extractSapisid(_authCookie!);
    if (visitorData != null && visitorData.isNotEmpty) {
      _visitorData = visitorData;
    }
  }

  Map<String, String> _ytMusicHeaders() {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Origin': 'https://music.youtube.com',
      'X-Origin': 'https://music.youtube.com',
      'Referer': 'https://music.youtube.com/',
      'User-Agent':
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    };
    if (_visitorData != null && _visitorData!.isNotEmpty) {
      headers['X-Goog-Visitor-Id'] = _visitorData!;
    }
    if (isAuthenticated) {
      headers['Cookie'] = _authCookie!;
      headers['Authorization'] = buildSapisidHash(_sapisid!);
      headers['X-Goog-AuthUser'] = '0';
    }
    return headers;
  }

  InnerTubeService({
    Dio? dio,
    YoutubeExplode? yt,
    List<PlayerRoute>? playerRoutes,
    this._webPlayer,
    this._loadPlayerVisitor,
    this._savePlayerVisitor,
    this._lookupLimit = const Duration(seconds: 15),
  })  : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 12),
              ),
            ),
        _yt = yt ?? YoutubeExplode(),
        _ownsPlayerRoutes = playerRoutes == null && dio == null,
        _playerRoutes = playerRoutes != null && playerRoutes.isNotEmpty
            ? List<PlayerRoute>.unmodifiable(playerRoutes)
            : dio != null
                ? [PlayerRoute.fixed('default', dio)]
                : defaultPlayerRoutes();

  /// Search songs on YouTube Music (Songs filter), falling back to youtube_explode_dart.
  Future<List<Track>> searchSongs(String query, {int limit = 18}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return [];

    // 1. Primary: Official YT Music InnerTube WEB_REMIX Songs filter
    final ytmTracks = await _searchYtMusicInnerTube(trimmed, limit: limit);
    if (ytmTracks.isNotEmpty) return ytmTracks;

    // 2. Fallback: youtube_explode_dart search
    try {
      final results = await _yt.search.search('$trimmed audio');
      return results.take(limit).map((video) {
        return Track(
          id: 'yt:${video.id.value}',
          title: video.title,
          artist: video.author.replaceAll(' - Topic', '').trim(),
          artworkUrl: video.thumbnails.highResUrl,
          duration: video.duration ?? Duration.zero,
          source: TrackSource.youtubeMusic,
          videoId: video.id.value,
        );
      }).toList();
    } catch (_) {
      return [];
    }
  }

  /// Fetches live YouTube Music Home shelves (`FEmusic_home`: Quick Picks, Trending, Moods).
  Future<List<HomeShelf>> fetchYtMusicHomeShelves() async {
    try {
      final res = await _dio.post<Map<String, dynamic>>(
        '${AppConstants.ytMusicBaseUrl}/browse',
        options: Options(headers: _ytMusicHeaders()),
        data: {
          'context': {
            'client': {
              'clientName': 'WEB_REMIX',
              'clientVersion': '1.20250501.01.00',
              'hl': 'en',
              'gl': 'ID',
              'visitorData': ?_visitorData,
            },
          },
          'browseId': 'FEmusic_home',
        },
      );

      final vd = res.data?['responseContext']?['visitorData'] as String?;
      if (vd != null && vd.isNotEmpty) _visitorData = vd;

      final tabs = res.data?['contents']?['singleColumnBrowseResultsRenderer']
          ?['tabs'] as List<dynamic>?;
      if (tabs == null || tabs.isEmpty) return [];

      final sections = tabs.first['tabRenderer']?['content']
          ?['sectionListRenderer']?['contents'] as List<dynamic>?;
      if (sections == null) return [];

      final shelves = <HomeShelf>[];
      for (final section in sections) {
        final carousel = section['musicCarouselShelfRenderer'];
        if (carousel == null) continue;

        final header = carousel['header']
            ?['musicCarouselShelfBasicHeaderRenderer'];
        final title = _extractRunsText(header?['title']) ?? 'Quick Picks';
        final subtitle = _extractRunsText(header?['strapline']);
        final contents = carousel['contents'] as List<dynamic>? ?? [];

        final tracks = <Track>[];
        for (final item in contents) {
          // Format A: musicResponsiveListItemRenderer (Quick Picks songs)
          final listItem = item['musicResponsiveListItemRenderer'];
          if (listItem != null) {
            final vid = listItem['playlistItemData']?['videoId'] as String?;
            if (vid != null && vid.isNotEmpty) {
              final flex = listItem['flexColumns'] as List<dynamic>? ?? [];
              final tTitle = _extractFlexColumnText(flex, 0) ?? 'Unknown';
              final sub = _extractFlexColumnText(flex, 1) ?? '';
              final artist = sub.split(' • ').first.trim();
              final thumbs = listItem['thumbnail']?['musicThumbnailRenderer']
                  ?['thumbnail']?['thumbnails'] as List<dynamic>?;
              final art = thumbs != null && thumbs.isNotEmpty
                  ? _upscaleYtThumb(thumbs.last['url'] as String?)
                  : null;
              tracks.add(
                Track(
                  id: 'yt:$vid',
                  title: tTitle,
                  artist: artist.isNotEmpty ? artist : 'YouTube Music',
                  artworkUrl: art,
                  duration: Duration.zero,
                  source: TrackSource.youtubeMusic,
                  videoId: vid,
                ),
              );
            }
          }

          // Format B: musicTwoRowItemRenderer (square cover art cards with videoId)
          final twoRow = item['musicTwoRowItemRenderer'];
          if (twoRow != null) {
            final vid = twoRow['navigationEndpoint']?['watchEndpoint']
                ?['videoId'] as String?;
            if (vid != null && vid.isNotEmpty) {
              final tTitle = _extractRunsText(twoRow['title']) ?? 'Unknown';
              final sub = _extractRunsText(twoRow['subtitle']) ?? '';
              final artist = sub.split(' • ').first.trim();
              final thumbs = twoRow['thumbnailRenderer']
                  ?['musicThumbnailRenderer']?['thumbnail']?['thumbnails']
                  as List<dynamic>?;
              final art = thumbs != null && thumbs.isNotEmpty
                  ? _upscaleYtThumb(thumbs.last['url'] as String?)
                  : null;
              tracks.add(
                Track(
                  id: 'yt:$vid',
                  title: tTitle,
                  artist: artist.isNotEmpty ? artist : 'YouTube Music',
                  artworkUrl: art,
                  duration: Duration.zero,
                  source: TrackSource.youtubeMusic,
                  videoId: vid,
                ),
              );
            }
          }
        }

        if (tracks.length >= 3) {
          shelves.add(
            HomeShelf(
              title: title,
              subtitle: subtitle,
              tracks: tracks.take(14).toList(),
            ),
          );
        }
        if (shelves.length >= 4) break;
      }
      return shelves;
    } catch (_) {
      return [];
    }
  }

  /// Fetches the signed-in Google/YouTube Music account display name.
  Future<String?> fetchSignedInAccountName() async {
    if (!isAuthenticated) return null;
    try {
      final res = await _dio.post<Map<String, dynamic>>(
        '${AppConstants.ytMusicBaseUrl}/account/account_menu',
        options: Options(headers: _ytMusicHeaders()),
        data: {
          'context': {
            'client': {
              'clientName': 'WEB_REMIX',
              'clientVersion': '1.20250501.01.00',
              'hl': 'en',
            },
          },
        },
      );
      final actions = res.data?['actions'] as List<dynamic>?;
      if (actions == null || actions.isEmpty) return null;
      final header = actions.first['openPopupAction']?['popup']
              ?['multiPageMenuRenderer']?['header']
          ?['activeAccountHeaderRenderer'];
      final name = _extractRunsText(header?['accountName']);
      final handle = _extractRunsText(header?['channelHandle']);
      if (name != null && name.isNotEmpty) return name;
      if (handle != null && handle.isNotEmpty) return handle;
    } catch (_) {}
    return null;
  }

  /// Fetches the signed-in user's YouTube Music library playlists + Liked Music.
  Future<List<UserPlaylist>> fetchUserLibraryPlaylists() async {
    if (!isAuthenticated) return [];
    final out = <UserPlaylist>[];
    try {
      final res = await _dio.post<Map<String, dynamic>>(
        '${AppConstants.ytMusicBaseUrl}/browse',
        options: Options(headers: _ytMusicHeaders()),
        data: {
          'context': {
            'client': {
              'clientName': 'WEB_REMIX',
              'clientVersion': '1.20250501.01.00',
              'hl': 'en',
              'gl': 'ID',
            },
          },
          'browseId': 'FEmusic_liked_playlists',
        },
      );

      final tabs = res.data?['contents']?['singleColumnBrowseResultsRenderer']
          ?['tabs'] as List<dynamic>?;
      if (tabs == null || tabs.isEmpty) return [];

      final sections = tabs.first['tabRenderer']?['content']
          ?['sectionListRenderer']?['contents'] as List<dynamic>?;
      if (sections == null) return [];

      final playlistRefs = <({String browseId, String name, String? cover})>[];

      for (final section in sections) {
        final gridItems =
            section['gridRenderer']?['items'] as List<dynamic>? ?? const [];
        final shelfItems =
            section['musicShelfRenderer']?['contents'] as List<dynamic>? ??
                const [];
        for (final item in [...gridItems, ...shelfItems]) {
          final twoRow = item['musicTwoRowItemRenderer'];
          if (twoRow != null) {
            final browseId = twoRow['navigationEndpoint']?['browseEndpoint']
                ?['browseId'] as String?;
            if (browseId == null ||
                browseId.isEmpty ||
                browseId == 'FEmusic_liked_playlists') {
              continue;
            }
            final name = _extractRunsText(twoRow['title']) ?? 'YT Playlist';
            final thumbs = twoRow['thumbnailRenderer']
                ?['musicThumbnailRenderer']?['thumbnail']?['thumbnails']
                as List<dynamic>?;
            final cover = thumbs != null && thumbs.isNotEmpty
                ? _upscaleYtThumb(thumbs.last['url'] as String?)
                : null;
            playlistRefs.add((browseId: browseId, name: name, cover: cover));
          }
        }
      }

      // Fetch tracks for up to 12 playlists concurrently (capped for speed)
      final capped = playlistRefs.take(12).toList();
      final fetchedLists = await Future.wait(
        capped.map((ref) async {
          final tracks = await fetchPlaylistTracks(ref.browseId, limit: 60);
          if (tracks.isEmpty) return null;
          return UserPlaylist(
            id: 'ytpl:${ref.browseId}',
            name: ref.name,
            coverUrl: ref.cover ?? tracks.first.artworkUrl,
            originSource: TrackSource.youtubeMusic,
            tracks: tracks,
          );
        }),
      );

      for (final pl in fetchedLists) {
        if (pl != null) out.add(pl);
      }
    } catch (_) {}
    return out;
  }

  /// Fetches tracks inside a YouTube Music playlist browseId (e.g. `VLLM`, `VLPL...`).
  Future<List<Track>> fetchPlaylistTracks(
    String browseId, {
    int limit = 60,
  }) async {
    try {
      final res = await _dio.post<Map<String, dynamic>>(
        '${AppConstants.ytMusicBaseUrl}/browse',
        options: Options(headers: _ytMusicHeaders()),
        data: {
          'context': {
            'client': {
              'clientName': 'WEB_REMIX',
              'clientVersion': '1.20250501.01.00',
              'hl': 'en',
              'gl': 'ID',
            },
          },
          'browseId': browseId,
        },
      );

      final tracks = <Track>[];
      final seen = <String>{};

      void walk(dynamic node) {
        if (tracks.length >= limit) return;
        if (node is Map<String, dynamic>) {
          final item = node['musicResponsiveListItemRenderer'];
          if (item is Map<String, dynamic>) {
            final vid = item['playlistItemData']?['videoId'] as String?;
            if (vid != null && vid.isNotEmpty && seen.add(vid)) {
              final flex = item['flexColumns'] as List<dynamic>? ?? [];
              final title = _extractFlexColumnText(flex, 0) ?? 'Unknown';
              final sub = _extractFlexColumnText(flex, 1) ?? '';
              final parts = sub.split(' • ');
              final artist =
                  parts.isNotEmpty && parts.first.trim().isNotEmpty
                      ? parts.first.trim()
                      : 'YouTube Music';
              final fixed = item['fixedColumns'] as List<dynamic>? ?? [];
              Duration dur = Duration.zero;
              if (fixed.isNotEmpty) {
                final durText = _extractRunsText(
                  fixed.first['musicResponsiveListItemFixedColumnRenderer']
                      ?['text'],
                );
                dur = parseDurationText(durText);
              }
              final thumbs = item['thumbnail']?['musicThumbnailRenderer']
                  ?['thumbnail']?['thumbnails'] as List<dynamic>?;
              final art = thumbs != null && thumbs.isNotEmpty
                  ? _upscaleYtThumb(thumbs.last['url'] as String?)
                  : null;
              tracks.add(
                Track(
                  id: 'yt:$vid',
                  title: title,
                  artist: artist,
                  artworkUrl: art,
                  duration: dur,
                  source: TrackSource.youtubeMusic,
                  videoId: vid,
                ),
              );
            }
          }
          for (final v in node.values) {
            walk(v);
          }
        } else if (node is List) {
          for (final e in node) {
            walk(e);
          }
        }
      }

      walk(res.data);
      return tracks;
    } catch (_) {
      return [];
    }
  }

  static String? _extractContinuationToken(List<dynamic>? continuations) {
    if (continuations == null) return null;
    for (final entry in continuations) {
      if (entry is! Map<String, dynamic>) continue;
      final token =
          (entry['nextRadioContinuationData'] as Map<String, dynamic>?)?['continuation']
              as String? ??
          (entry['nextContinuationData'] as Map<String, dynamic>?)?['continuation']
              as String?;
      if (token != null && token.isNotEmpty) return token;
    }
    return null;
  }

  /// Parses either an initial or continuation YouTube Music `/next` radio reply.
  static ({List<Track> tracks, String? playlistId, String? continuation})
      parseRadioResponse(
    Map<String, dynamic>? data, {
    String? excludeVideoId,
    int limit = 40,
  }) {
    if (data == null) {
      return (tracks: const [], playlistId: null, continuation: null);
    }
    Map<String, dynamic>? panel =
        data['continuationContents']?['playlistPanelContinuation']
            as Map<String, dynamic>?;
    if (panel == null) {
      final tabs = data['contents']?['singleColumnMusicWatchNextResultsRenderer']
          ?['tabbedRenderer']?['watchNextTabbedResultsRenderer']?['tabs'] as List?;
      if (tabs == null || tabs.isEmpty) {
        return (tracks: const [], playlistId: null, continuation: null);
      }
      panel = tabs.first['tabRenderer']?['content']?['musicQueueRenderer']
          ?['content']?['playlistPanelRenderer'] as Map<String, dynamic>?;
    }
    if (panel == null) {
      return (tracks: const [], playlistId: null, continuation: null);
    }

    final playlistId = panel['playlistId'] as String?;
    final continuation =
        _extractContinuationToken(panel['continuations'] as List<dynamic>?);
    final contents = panel['contents'] as List<dynamic>?;
    if (contents == null) {
      return (tracks: const [], playlistId: playlistId, continuation: continuation);
    }

    final tracks = <Track>[];
    for (final item in contents) {
      if (item is! Map<String, dynamic>) continue;
      // Song/video pairs wrap the primary song and a separate video counterpart.
      final wrapper = item['playlistPanelVideoWrapperRenderer'];
      final primary = wrapper is Map ? wrapper['primaryRenderer'] : item;
      if (primary is! Map) continue;
      final renderer = primary['playlistPanelVideoRenderer'];
      if (renderer is! Map<String, dynamic> ||
          renderer.containsKey('unplayableText')) {
        continue;
      }
      final id = renderer['videoId'] as String?;
      if (id == null || id.isEmpty || id == excludeVideoId) continue;

      final title = _extractRunsText(renderer['title']) ?? 'Unknown';
      final artist =
          _extractRunsText(renderer['shortBylineText'])?.split(' • ').first ??
              'Unknown Artist';
      final lengthText = _extractRunsText(renderer['lengthText']);
      final thumbs = renderer['thumbnail']?['thumbnails'] as List<dynamic>?;
      final art = thumbs != null && thumbs.isNotEmpty
          ? _upscaleYtThumb(thumbs.last['url'] as String?)
          : null;

      tracks.add(
        Track(
          id: 'yt:$id',
          title: title,
          artist: artist,
          artworkUrl: art,
          duration: parseDurationText(lengthText),
          source: TrackSource.youtubeMusic,
          videoId: id,
          isUserUpload: renderer['navigationEndpoint']?['watchEndpoint']
                      ?['watchEndpointMusicSupportedConfigs']
                  ?['watchEndpointMusicConfig']?['musicVideoType'] ==
              'MUSIC_VIDEO_TYPE_UGC',
        ),
      );
      if (tracks.length >= limit) break;
    }
    return (tracks: tracks, playlistId: playlistId, continuation: continuation);
  }

  /// Fetches one page of YouTube Music "Up Next" radio (`RDAMVM<videoId>`),
  /// continuing the server-side mix when [continuation] is supplied.
  Future<({List<Track> tracks, String? playlistId, String? continuation})>
      fetchRadioPage({
    required String videoId,
    String? playlistId,
    String? continuation,
    int limit = 40,
  }) async {
    final targetPlaylist =
        (playlistId != null && playlistId.isNotEmpty) ? playlistId : 'RDAMVM$videoId';
    try {
      final res = await _dio.post<Map<String, dynamic>>(
        '${AppConstants.ytMusicBaseUrl}/next',
        options: Options(headers: _ytMusicHeaders()),
        data: {
          'context': {
            'client': {
              'clientName': 'WEB_REMIX',
              'clientVersion': '1.20250501.01.00',
              'hl': 'en',
              'gl': 'ID',
              'visitorData': ?_visitorData,
            },
          },
          'videoId': videoId,
          'playlistId': targetPlaylist,
          'enablePersistentPlaylistPanel': true,
          'isAudioOnly': true,
          if (continuation != null && continuation.isNotEmpty)
            'continuation': continuation,
        },
      );
      final vd = res.data?['responseContext']?['visitorData'] as String?;
      if (vd != null && vd.isNotEmpty) _visitorData = vd;

      final page = parseRadioResponse(
        res.data,
        excludeVideoId: videoId,
        limit: limit,
      );
      return (
        tracks: page.tracks,
        playlistId: page.playlistId ?? targetPlaylist,
        continuation: page.continuation,
      );
    } catch (_) {
      return (tracks: const <Track>[], playlistId: null, continuation: null);
    }
  }

  /// Fetches "Up Next" / Radio recommendations from YouTube Music for auto-queue.
  Future<List<Track>> fetchRelatedTracks(String videoId, {int limit = 10}) async {
    final page = await fetchRadioPage(videoId: videoId, limit: limit);
    return page.tracks;
  }

  String _cacheKey(String videoId, bool lowQuality) =>
      lowQuality ? '$videoId|lo' : videoId;

  /// Skips the watch page (a full HTML download + parse per track) and only
  /// fetches it when the lighter request fails.
  Future<StreamManifest> _fetchManifest(
    String videoId,
    YoutubeApiClient client,
  ) async {
    try {
      return await _yt.videos.streamsClient.getManifest(
        videoId,
        ytClients: [client],
        requireWatchPage: false,
      );
    } catch (_) {
      return _yt.videos.streamsClient.getManifest(
        videoId,
        ytClients: [client],
      );
    }
  }

  /// Resolves a full-length playable audio stream with 4-hour caching.
  ///
  /// Audio-only by default: unless [allowVideoFallback] is on, video files
  /// (the web player and `youtube_explode` ANDROID) are not used. Each
  /// candidate must pass the start + near-EOF probe so capped streams are
  /// never accepted.
  /// [lowQuality] (data saver) orders candidates by bitrate ascending from
  /// ~45 kbps instead of best-first.
  /// 1. InnerTube VISIONOS (IPv6-first / IPv4 routes, renewing refused
  ///    connections and rotating visitor ids when an id is cut off).
  /// 2. Alongside VISIONOS when [allowVideoFallback] is on and a web player is
  ///    wired up: on-device `WEB_REMIX` (`itag` 18). Where there is no web
  ///    player, `youtube_explode` ANDROID runs after VISIONOS instead.
  /// 3. User-configured Piped instances (empty by default).
  ///
  /// Ignores the failure memory: a play-time request always runs the chain
  /// within [lookupLimit].
  Future<ResolvedAudioStream?> resolveAudioStream(
    String videoId, {
    List<String> pipedInstances = AppConstants.defaultPipedInstances,
    bool forceRefresh = false,
    bool lowQuality = false,
  }) =>
      _resolve(
        videoId,
        pipedInstances: pipedInstances,
        forceRefresh: forceRefresh,
        lowQuality: lowQuality,
        mode: 'play',
      );

  Future<ResolvedAudioStream?> _resolve(
    String videoId, {
    required List<String> pipedInstances,
    required bool forceRefresh,
    required bool lowQuality,
    required String mode,
  }) async {
    final key = _cacheKey(videoId, lowQuality);
    final quality = lowQuality ? 'saver' : 'normal';
    // Fire off-path so network detection never adds an await before stream resolution.
    unawaited(
      currentNetworkKind()
          .then(
            (kind) => logEvent(
              'net',
              'vid=$videoId kind=${kind.name} dataSaver=$lowQuality mode=$mode',
            ),
          )
          .catchError((Object _) {}),
    );
    if (forceRefresh) {
      // A failed refresh must not leave the rejected URL available to Play.
      _streamCache.remove(key);
    } else {
      final cached = _streamCache[key];
      if (cached != null && cached.isValid) {
        _lookupFailures.remove(videoId);
        logEvent(
          'resolve',
          'cache hit vid=$videoId quality=$quality mode=$mode '
              '${describeStreamUrl(cached.stream.url)}',
        );
        return cached.stream;
      }
    }

    final sw = Stopwatch()..start();
    logEvent(
      'resolve',
      'start vid=$videoId quality=$quality mode=$mode forceRefresh=$forceRefresh',
    );

    final run = _LookupRunState();
    final completer = Completer<ResolvedAudioStream?>();
    Timer? timer;

    void finish(ResolvedAudioStream? stream, StreamFailure? failure) {
      var effective = stream;
      var keptCachedAudio = false;
      if (effective != null && effective.isVideo) {
        final existing = _streamCache[key];
        if (existing != null && existing.isValid && !existing.stream.isVideo) {
          effective = existing.stream;
          keptCachedAudio = true;
        }
      }
      if (completer.isCompleted) {
        if (effective != null && !run.finished) {
          run.markFinished();
          _failedAt.remove(videoId);
          _lookupFailures.remove(videoId);
          if (!keptCachedAudio) {
            _streamCache[key] = _CachedStream(
              effective,
              DateTime.now().add(const Duration(hours: 4)),
            );
          }
        }
        return;
      }
      if (effective != null || !run.expired) {
        run.markFinished();
      }
      timer?.cancel();
      timer = null;
      final now = DateTime.now();
      if (effective != null) {
        _failedAt.remove(videoId);
        _lookupFailures.remove(videoId);
        if (!keptCachedAudio) {
          _streamCache[key] = _CachedStream(
            effective,
            now.add(const Duration(hours: 4)),
          );
        }
      }
      var result = effective;
      var fromCache = false;
      if (result == null) {
        final cached = _streamCache[key];
        if (cached != null && cached.isValid) {
          result = cached.stream;
          fromCache = true;
          _failedAt.remove(videoId);
          _lookupFailures.remove(videoId);
        } else {
          // Only skip preResolve for 10 min on song-level / unknown failures.
          if (failure == null || failure == StreamFailure.unavailable) {
            _failedAt
              ..removeWhere((_, t) => now.difference(t) > _failureMemory)
              ..[videoId] = now;
          } else {
            _failedAt.remove(videoId);
          }
          if (failure != null) {
            _lookupFailures[videoId] = failure;
          } else {
            _lookupFailures.remove(videoId);
          }
        }
      }
      logEvent(
        'resolve',
        'done vid=$videoId quality=$quality mode=$mode '
            'ok=${result != null}'
            '${fromCache ? ' fromCache=true' : ''}'
            '${result == null && failure != null ? ' reason=${failure.name}' : ''} '
            'ms=${sw.elapsedMilliseconds}',
      );
      completer.complete(result);
    }

    timer = Timer(_lookupLimit, () {
      run.markExpired();
      final failure = run.primaryFailure ??
          (run.sawRefusal ? StreamFailure.refused : StreamFailure.timedOut);
      finish(null, failure);
    });

    unawaited(
      _runResolveTiers(
        videoId,
        pipedInstances: pipedInstances,
        lowQuality: lowQuality,
        run: run,
        elapsed: sw,
        maxQuestions: mode == 'play'
            ? maxVisionOsQuestionsPlay
            : maxVisionOsQuestionsPreResolve,
        onEarlyWin: (stream) => finish(stream, null),
      ).then(
        (result) => finish(result.stream, result.failure),
        onError: (Object _) => finish(
          null,
          run.primaryFailure ??
              (run.sawRefusal ? StreamFailure.refused : null),
        ),
      ),
    );

    return completer.future;
  }

  Future<({ResolvedAudioStream? stream, StreamFailure? failure})>
      _runResolveTiers(
    String videoId, {
    required List<String> pipedInstances,
    required bool lowQuality,
    required _LookupRunState run,
    required Stopwatch elapsed,
    required int maxQuestions,
    required void Function(ResolvedAudioStream stream) onEarlyWin,
  }) async {
    final hasOptionalSources =
        (_allowVideoFallback && _webPlayer == null) || pipedInstances.isNotEmpty;
    final rotationBudget = hasOptionalSources
        ? Duration(microseconds: _lookupLimit.inMicroseconds ~/ 2)
        : null;

    Future<ResolvedAudioStream?>? webStepFuture;
    var webStepStarted = false;
    var webWarmedUp = false;
    var webWorkingOnSong = false;
    Completer<void>? webPaceWake;

    void setWebWorking(bool working) {
      webWorkingOnSong = working;
      if (!working) {
        webPaceWake?.complete();
        webPaceWake = null;
      }
    }

    Future<void> waitWhileWebWorking(Duration? lastQuestionEndedAt) async {
      if (!webWorkingOnSong || run.stopped || lastQuestionEndedAt == null) {
        return;
      }
      final remaining =
          const Duration(seconds: 1) - (elapsed.elapsed - lastQuestionEndedAt);
      if (remaining <= Duration.zero) return;
      final wake = webPaceWake ??= Completer<void>();
      await Future.any([
        Future<void>.delayed(remaining),
        wake.future,
        run.stoppedFuture,
      ]);
    }

    void warmWebOnce() {
      if (!webWarmedUp && _allowVideoFallback && _webPlayer != null) {
        webWarmedUp = true;
        unawaited(_webPlayer.warmUp());
      }
    }

    Future<ResolvedAudioStream?> runWebStep(Completer<void> pauseDone) async {
      final wp = _webPlayer!;
      void releasePause() {
        if (!pauseDone.isCompleted) pauseDone.complete();
      }

      try {
        warmWebOnce();
        for (var attempt = 0; attempt < 2; attempt++) {
          if (run.stopped || !_allowVideoFallback) return null;
          if (!wp.isReady) {
            releasePause();
            final ready = await wp.whenReady();
            if (!ready || run.stopped || !_allowVideoFallback) return null;
          }
          setWebWorking(true);
          final WebPlayerResult res;
          try {
            res = await wp.resolve(
              videoId,
              shouldStop: () => run.stopped,
            );
          } finally {
            setWebWorking(false);
          }
          if (run.stopped || !_allowVideoFallback) return null;
          if (res.outcome == WebPlayerOutcome.ok && res.url != null) {
            _lastWebPlayerSuccessAt = DateTime.now();
            final stream = ResolvedAudioStream(
              url: res.url!,
              headers: res.headers,
              lowQuality: false,
              isVideo: true,
            );
            onEarlyWin(stream);
            return stream;
          }
          if (res.outcome != WebPlayerOutcome.outOfDate) {
            return null;
          }
        }
        return null;
      } finally {
        setWebWorking(false);
        releasePause();
      }
    }

    Future<void> startWebStep({required bool pauseIfReady}) async {
      if (webStepStarted ||
          !_allowVideoFallback ||
          _webPlayer == null ||
          run.stopped) {
        return;
      }
      webStepStarted = true;
      final wp = _webPlayer;
      final wasReady = wp.isReady;
      final pauseDone = Completer<void>();
      webStepFuture = runWebStep(pauseDone);
      if (pauseIfReady && wasReady) {
        await Future.any([
          pauseDone.future,
          Future<void>.delayed(const Duration(milliseconds: 2500)),
        ]);
      }
    }

    final vision = await _resolveViaVisionOs(
      videoId,
      lowQuality: lowQuality,
      run: run,
      elapsed: elapsed,
      rotationBudget: rotationBudget,
      maxQuestions: maxQuestions,
      onFirstRefusal: warmWebOnce,
      onWebStepTrigger: () => startWebStep(pauseIfReady: true),
      waitBeforeNextQuestion: waitWhileWebWorking,
    );
    var resolved = vision.stream;
    final failure = vision.failure;
    if (resolved == null && failure != null) {
      run.primaryFailure = failure;
    }
    if (resolved == null &&
        failure == StreamFailure.refused &&
        !webStepStarted &&
        _allowVideoFallback &&
        _webPlayer != null &&
        !run.stopped) {
      unawaited(startWebStep(pauseIfReady: false));
    }

    // Optional tier: youtube_explode ANDROID, only when Video Fallback is on
    // and there is no web player.
    if (resolved == null &&
        _allowVideoFallback &&
        _webPlayer == null &&
        !run.stopped) {
      final videoFallback = <(ResolvedAudioStream, int)>[];
      for (final client in streamClients) {
        if (resolved != null || run.stopped || !_allowVideoFallback) break;
        final clientLabel =
            client.payload['context']?['client']?['clientName']?.toString() ??
                'client';
        try {
          final manifest = await _fetchManifest(videoId, client);
          if (run.stopped || !_allowVideoFallback) break;
          final ua = clientUserAgent(client);
          final hdrs = <String, String>{'User-Agent': ?ua};
          final muxed = manifest.muxed.toList()
            ..sort((a, b) => a.size.totalBytes.compareTo(b.size.totalBytes));
          for (final s in muxed) {
            videoFallback.add((
              ResolvedAudioStream(
                url: s.url.toString(),
                headers: hdrs,
                isVideo: true,
              ),
              s.size.totalBytes,
            ));
          }
          final candidates =
              orderManifestCandidates(manifest, lowQuality: lowQuality);
          if (candidates.isEmpty) {
            logEvent(
              'resolve',
              'tier=ytExplode($clientLabel) vid=$videoId fail=noFormats '
                  'muxed=${manifest.muxed.length}',
            );
          } else {
            final probes = <String>[];
            for (final s in candidates) {
              if (run.stopped || !_allowVideoFallback) break;
              final candidate = ResolvedAudioStream(
                url: s.url.toString(),
                headers: hdrs,
                lowQuality: lowQuality,
              );
              final reach = await _probeStreamFullness(
                candidate,
                knownLength: s.size.totalBytes,
                shouldStop: () => run.stopped || !_allowVideoFallback,
              );
              if (reach == 2) {
                logEvent(
                  'resolve',
                  'tier=ytExplode($clientLabel) vid=$videoId ok '
                      'itag=${s.tag} bitrate=${s.bitrate.bitsPerSecond} '
                      'size=${s.size.totalBytes}',
                );
                resolved = candidate;
                break;
              }
              probes.add('${s.tag}:$reach');
            }
            if (resolved == null && !run.stopped) {
              logEvent(
                'resolve',
                'tier=ytExplode($clientLabel) vid=$videoId fail=probe '
                    'probes=${probes.join(',')}',
              );
            }
          }
        } catch (e) {
          logEvent(
            'resolve',
            'tier=ytExplode($clientLabel) vid=$videoId fail=exception '
                'type=${e.runtimeType}',
          );
        }
      }

      if (resolved == null &&
          videoFallback.isNotEmpty &&
          _allowVideoFallback &&
          !run.stopped) {
        final probes = <String>[];
        for (final (candidate, size) in videoFallback) {
          if (resolved != null || run.stopped || !_allowVideoFallback) break;
          final reach = await _probeStreamFullness(
            candidate,
            knownLength: size,
            shouldStop: () => run.stopped || !_allowVideoFallback,
          );
          final itag =
              Uri.tryParse(candidate.url)?.queryParameters['itag'] ?? '-';
          if (reach == 2) {
            logEvent(
              'resolve',
              'tier=videoFallback vid=$videoId ok itag=$itag size=$size '
                  '${describeStreamUrl(candidate.url)}',
            );
            resolved = candidate;
          } else {
            probes.add('$itag:$reach');
          }
        }
        if (resolved == null && !run.stopped) {
          logEvent(
            'resolve',
            'tier=videoFallback vid=$videoId fail=probe '
                'probes=${probes.join(',')}',
          );
        }
      }
    }

    // Optional tier: user-configured Piped instances.
    if (resolved == null && !run.stopped) {
      for (final base in pipedInstances) {
        if (run.stopped) break;
        final cleanBase = base.endsWith('/')
            ? base.substring(0, base.length - 1)
            : base;
        final parsedBase = Uri.tryParse(cleanBase);
        final host = parsedBase != null && parsedBase.host.isNotEmpty
            ? parsedBase.host
            : '<invalid-host>';
        try {
          final res =
              await _dio.get<Map<String, dynamic>>('$cleanBase/streams/$videoId');
          if (run.stopped) break;
          final streams = res.data?['audioStreams'] as List<dynamic>?;
          if (streams != null && streams.isNotEmpty) {
            final ordered = orderAudioCandidates<dynamic>(
              audioOnly: streams,
              bitrateOf: (s) => ((s['bitrate'] as num?) ?? 0).toInt(),
              lowQuality: lowQuality,
            );
            for (final item in ordered) {
              if (run.stopped) break;
              final url = item['url'] as String?;
              if (url == null || url.isEmpty) continue;
              final candidate =
                  ResolvedAudioStream(url: url, lowQuality: lowQuality);
              final length =
                  int.tryParse(item['contentLength']?.toString() ?? '');
              if (await _probeStreamFullness(
                    candidate,
                    knownLength: length,
                    shouldStop: () => run.stopped,
                  ) ==
                  2) {
                final itag = item['itag'] ?? '-';
                final bitrate = ((item['bitrate'] as num?) ?? 0).toInt();
                final size = length ?? -1;
                logEvent(
                  'resolve',
                  'tier=piped($host) vid=$videoId ok '
                      'itag=$itag bitrate=$bitrate size=$size',
                );
                resolved = candidate;
                break;
              }
            }
            if (resolved != null) break;
            if (!run.stopped) {
              logEvent(
                'resolve',
                'tier=piped($host) vid=$videoId fail=unreachable '
                    'tried=${ordered.length}',
              );
            }
          } else {
            logEvent('resolve', 'tier=piped($host) vid=$videoId fail=noFormats');
          }
        } catch (e) {
          logEvent(
            'resolve',
            'tier=piped($host) vid=$videoId fail=exception type=${e.runtimeType}',
          );
          continue;
        }
      }
    }

    if (resolved == null &&
        failure == StreamFailure.refused &&
        _allowVideoFallback &&
        !run.stopped &&
        webStepFuture != null) {
      resolved = await webStepFuture;
    }

    return (stream: resolved, failure: resolved != null ? null : failure);
  }

  Future<int> _probeStreamFullness(
    ResolvedAudioStream stream, {
    int? knownLength,
    bool Function()? shouldStop,
  }) =>
      probeStreamFullness(
        _dio,
        stream.url,
        stream.headers,
        knownLength: knownLength,
        shouldStop: shouldStop,
      );

  /// Pre-warms the stream URL cache for seamless iOS background transitions.
  /// Skips IDs that failed as unavailable or unknown in the last 10 minutes
  /// and finishes within [lookupLimit].
  Future<void> preResolve(
    String videoId, {
    List<String> pipedInstances = AppConstants.defaultPipedInstances,
    bool lowQuality = false,
  }) async {
    final cached = _streamCache[_cacheKey(videoId, lowQuality)];
    if (cached != null && cached.isValid) {
      logEvent('resolve', 'preResolve skip vid=$videoId reason=urlCached');
      return;
    }
    final failed = _failedAt[videoId];
    if (failed != null && DateTime.now().difference(failed) < _failureMemory) {
      logEvent('resolve', 'preResolve skip vid=$videoId reason=recentFailure');
      return;
    }
    await _resolve(
      videoId,
      pipedInstances: pipedInstances,
      forceRefresh: false,
      lowQuality: lowQuality,
      mode: 'preResolve',
    );
  }

  Future<List<Track>> _searchYtMusicInnerTube(
    String query, {
    int limit = 18,
  }) async {
    try {
      final res = await _dio.post<Map<String, dynamic>>(
        '${AppConstants.ytMusicBaseUrl}/search',
        options: Options(headers: _ytMusicHeaders()),
        data: {
          'context': {
            'client': {
              'clientName': 'WEB_REMIX',
              'clientVersion': '1.20250501.01.00',
              'hl': 'en',
              'gl': 'US',
            },
          },
          'query': query,
          // Filter exclusively to YT Music "Songs" (studio audio, not random videos)
          'params': 'EgWKAQIIAWoKEAMQBBAJEAoQBQ%3D%3D',
        },
      );

      final tabs = res.data?['contents']?['tabbedSearchResultsRenderer']?['tabs']
          as List<dynamic>?;
      if (tabs == null || tabs.isEmpty) return [];

      final sections = tabs.first['tabRenderer']?['content']
          ?['sectionListRenderer']?['contents'] as List<dynamic>?;
      if (sections == null) return [];

      final tracks = <Track>[];
      for (final section in sections) {
        final shelf = section['musicShelfRenderer'];
        if (shelf == null) continue;
        final items = shelf['contents'] as List<dynamic>?;
        if (items == null) continue;

        for (final item in items) {
          final renderer = item['musicResponsiveListItemRenderer'];
          if (renderer == null) continue;

          final videoId = renderer['playlistItemData']?['videoId'] as String?;
          if (videoId == null || videoId.isEmpty) continue;

          final flexColumns = renderer['flexColumns'] as List<dynamic>?;
          if (flexColumns == null || flexColumns.isEmpty) continue;

          final title = _extractFlexColumnText(flexColumns, 0) ?? 'Unknown';
          final subtitle = _extractFlexColumnText(flexColumns, 1) ?? '';
          final parts = subtitle.split(' • ').map((e) => e.trim()).toList();

          String artist = 'Unknown Artist';
          String? album;
          Duration duration = Duration.zero;

          for (final part in parts) {
            if (RegExp(r'^\d{1,2}:\d{2}(:\d{2})?$').hasMatch(part)) {
              duration = parseDurationText(part);
            } else if (part.toLowerCase() == 'song' ||
                part.toLowerCase() == 'video' ||
                part.contains('plays')) {
              continue;
            } else if (artist == 'Unknown Artist') {
              artist = part;
            } else {
              album ??= part;
            }
          }

          final thumbs = renderer['thumbnail']?['musicThumbnailRenderer']
              ?['thumbnail']?['thumbnails'] as List<dynamic>?;
          final art = thumbs != null && thumbs.isNotEmpty
              ? _upscaleYtThumb(thumbs.last['url'] as String?)
              : null;

          tracks.add(
            Track(
              id: 'yt:$videoId',
              title: title,
              artist: artist,
              album: album,
              artworkUrl: art,
              duration: duration,
              source: TrackSource.youtubeMusic,
              videoId: videoId,
            ),
          );
          if (tracks.length >= limit) break;
        }
      }
      return tracks;
    } catch (_) {
      return [];
    }
  }

  Future<void> _ensurePlayerVisitorLoaded() {
    if (_playerVisitorLoaded) return Future<void>.value();
    return _playerVisitorLoadFuture ??= _loadSavedPlayerVisitor();
  }

  Future<void> _loadSavedPlayerVisitor() async {
    try {
      final loaded = await _loadPlayerVisitor?.call();
      final cleaned = loaded?.trim();
      if (cleaned != null && cleaned.isNotEmpty) {
        _savedPlayerVisitorData = cleaned;
        _playerVisitorData ??= cleaned;
      }
    } catch (_) {
      // A storage error must never break a lookup.
    } finally {
      _playerVisitorLoaded = true;
      _playerVisitorLoadFuture = null;
    }
  }

  Future<void> _persistPlayerVisitor(String? visitorData) async {
    if (visitorData == _savedPlayerVisitorData) return;
    _savedPlayerVisitorData = visitorData;
    try {
      await _savePlayerVisitor?.call(visitorData);
    } catch (_) {}
  }

  static StreamFailure? _failureForNetworkError(Object error) {
    if (error is TimeoutException) return StreamFailure.timedOut;
    if (error is SocketException ||
        error is HttpException ||
        error is TlsException) {
      return StreamFailure.noConnection;
    }
    if (error is DioException) {
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.transformTimeout:
        case DioExceptionType.cancel:
          return StreamFailure.timedOut;
        case DioExceptionType.connectionError:
        case DioExceptionType.badCertificate:
          return StreamFailure.noConnection;
        case DioExceptionType.badResponse:
          return null;
        case DioExceptionType.unknown:
          if (error.response != null) return null;
          if (error.error is TimeoutException) return StreamFailure.timedOut;
          return StreamFailure.noConnection;
      }
    }
    return null;
  }

  static String _describeError(Object error) {
    if (error is DioException) {
      final status = error.response?.statusCode;
      return 'type=${error.type.name}${status != null ? ' status=$status' : ''}';
    }
    return 'type=${error.runtimeType}';
  }

  void _recordGoodVisitor(String? usedId, String videoId) {
    if (usedId == null || usedId.isEmpty) return;
    _playerVisitorData = usedId;
    _provenVisitorId = usedId;
    _provenVisitorVideoId = videoId;
    unawaited(_persistPlayerVisitor(usedId));
  }

  Future<VisionOsAttempt> _runPlayerAttempt(
    PlayerRoute route,
    String videoId, {
    required String? visitorData,
    required bool lowQuality,
    required _LookupRunState run,
    bool probeAllCandidates = false,
  }) async {
    var retriedDeadConnection = false;
    while (true) {
      var retryOnRenewed = false;
      try {
        return await route.use((
          dio, {
          required bool reused,
          required void Function() markAnswered,
          required void Function() renewThis,
        }) async {
          try {
            final result = await probeVisionOsAttempt(
              dio,
              videoId,
              probeDio: _dio,
              visitorData: visitorData,
              lowQuality: lowQuality,
              probeAllCandidates: probeAllCandidates,
              shouldStop: () => run.stopped,
            );
            markAnswered();
            if (result.outcome == VisionOsOutcome.addressRefused) {
              renewThis();
            }
            return result;
          } on StreamProbeNetworkException {
            // The player endpoint answered; only the stream URL probe failed.
            markAnswered();
            rethrow;
          } catch (e) {
            if (e is DioException && e.type == DioExceptionType.badResponse) {
              markAnswered();
              rethrow;
            }
            if (reused &&
                !retriedDeadConnection &&
                !run.stopped &&
                _failureForNetworkError(e) != null) {
              retriedDeadConnection = true;
              retryOnRenewed = true;
              renewThis();
              logEvent(
                'resolve',
                'tier=visionos vid=$videoId net=${route.name} '
                    'retry=deadConnection ${_describeError(e)}',
              );
            }
            rethrow;
          }
        });
      } catch (_) {
        if (retryOnRenewed && !run.stopped) continue;
        rethrow;
      }
    }
  }

  bool _isRouteCooledDown(PlayerRoute route, DateTime now) {
    final until = _routeCooldownUntil[route];
    if (until == null) return false;
    if (!now.isBefore(until)) {
      _routeCooldownUntil.remove(route);
      return false;
    }
    return true;
  }

  void _markRouteTimedOut(PlayerRoute route) {
    _routeCooldownUntil[route] =
        DateTime.now().add(_routeUnreachableCooldown);
  }

  /// Checks whether a kept id that already delivered [checkVid] still works on
  /// it. Repeats on address refusal (at most three tries total, each counting
  /// as a question). Returns `unavailable` when the check succeeds (this song
  /// is broken), a failure when the lookup must stop, or `null` to rotate.
  Future<({StreamFailure? failure, int routeIdx})> _checkKeptVisitor({
    required List<PlayerRoute> usableRoutes,
    required List<PlayerRoute> fallbackRoutes,
    required int routeIdx,
    required bool Function() takeQuestion,
    required String videoId,
    required String checkVid,
    required String visitorId,
    required bool lowQuality,
    required _LookupRunState run,
    required Stopwatch elapsed,
    required Duration? rotationBudget,
  }) async {
    var idx = routeIdx;
    for (var attempt = 1; attempt <= 3; attempt++) {
      if (run.stopped || usableRoutes.isEmpty) {
        return (failure: null, routeIdx: idx);
      }
      if (rotationBudget != null && elapsed.elapsed >= rotationBudget) {
        return (failure: null, routeIdx: idx);
      }
      if (!takeQuestion()) {
        return (failure: null, routeIdx: idx);
      }
      idx = idx % usableRoutes.length;
      final route = usableRoutes[idx];
      try {
        final check = await _runPlayerAttempt(
          route,
          checkVid,
          visitorData: visitorId,
          lowQuality: lowQuality,
          run: run,
        );
        if (run.stopped) {
          return (failure: null, routeIdx: idx);
        }
        if (check.outcome == VisionOsOutcome.ok) {
          _routeCooldownUntil.remove(route);
          _preferredRoute = route;
          logEvent(
            'resolve',
            'tier=visionos vid=$videoId check vid=$checkVid net=${route.name} '
                'id=kept ok ${check.detail}',
          );
          return (failure: StreamFailure.unavailable, routeIdx: idx);
        }
        if (check.outcome == VisionOsOutcome.addressRefused) {
          logEvent(
            'resolve',
            'tier=visionos vid=$videoId check vid=$checkVid net=${route.name} '
                'id=kept fail=address ${check.detail}',
          );
          if (usableRoutes.length > 1) {
            idx = (idx + 1) % usableRoutes.length;
          }
          continue;
        }
        logEvent(
          'resolve',
          'tier=visionos vid=$videoId check vid=$checkVid net=${route.name} '
              'id=kept fail=${check.outcome.name} ${check.detail}',
        );
        if (_provenVisitorId == visitorId) {
          _provenVisitorId = null;
          _provenVisitorVideoId = null;
        }
        return (failure: null, routeIdx: idx);
      } on StreamProbeNetworkException catch (e) {
        logEvent(
          'resolve',
          'tier=visionos vid=$videoId check vid=$checkVid net=${route.name} '
              'id=kept fail=exception ${_describeError(e.cause)}',
        );
        return (
          failure: _failureForNetworkError(e.cause) ?? StreamFailure.noConnection,
          routeIdx: idx,
        );
      } catch (e) {
        final netFailure = _failureForNetworkError(e);
        if (netFailure != null) {
          logEvent(
            'resolve',
            'tier=visionos vid=$videoId check vid=$checkVid net=${route.name} '
                'id=kept fail=unreachable ${_describeError(e)}',
          );
          if (netFailure == StreamFailure.timedOut) {
            _markRouteTimedOut(route);
          }
          usableRoutes.removeAt(idx);
          if (usableRoutes.isEmpty && fallbackRoutes.isNotEmpty) {
            usableRoutes.addAll(fallbackRoutes);
            fallbackRoutes.clear();
            idx = 0;
          }
          if (usableRoutes.isEmpty) {
            return (failure: netFailure, routeIdx: 0);
          }
          idx = idx % usableRoutes.length;
          _preferredRoute = usableRoutes[idx];
          continue;
        }
        if (e is DioException && e.type == DioExceptionType.badResponse) {
          final status = e.response?.statusCode;
          final is4xx = status != null && status >= 400 && status < 500;
          logEvent(
            'resolve',
            'tier=visionos vid=$videoId check vid=$checkVid net=${route.name} '
                'id=kept fail=${is4xx ? 'refused' : 'exception'} ${_describeError(e)}',
          );
          if (run.stopped) {
            return (failure: null, routeIdx: idx);
          }
          if (is4xx) {
            if (_provenVisitorId == visitorId) {
              _provenVisitorId = null;
              _provenVisitorVideoId = null;
            }
            return (failure: null, routeIdx: idx);
          }
          return (failure: StreamFailure.refused, routeIdx: idx);
        }
        logEvent(
          'resolve',
          'tier=visionos vid=$videoId check vid=$checkVid net=${route.name} '
              'id=kept fail=exception ${_describeError(e)}',
        );
        return (failure: StreamFailure.refused, routeIdx: idx);
      }
    }
    return (failure: null, routeIdx: idx);
  }

  /// Primary tier: VISIONOS audio-only over IPv6-first / IPv4 routes, renewing
  /// turned-away connections and rotating visitor ids when an id is refused.
  Future<({ResolvedAudioStream? stream, StreamFailure? failure})>
      _resolveViaVisionOs(
    String videoId, {
    required bool lowQuality,
    required _LookupRunState run,
    required Stopwatch elapsed,
    required Duration? rotationBudget,
    required int maxQuestions,
    required void Function() onFirstRefusal,
    required Future<void> Function() onWebStepTrigger,
    required Future<void> Function(Duration? lastQuestionEndedAt)
        waitBeforeNextQuestion,
  }) async {
    await _ensurePlayerVisitorLoaded();
    if (_playerRoutes.isEmpty) {
      return (stream: null, failure: StreamFailure.noConnection);
    }
    final now = DateTime.now();
    final healthyRoutes = <PlayerRoute>[];
    final fallbackRoutes = <PlayerRoute>[];
    for (final route in _playerRoutes) {
      if (_isRouteCooledDown(route, now)) {
        fallbackRoutes.add(route);
      } else {
        healthyRoutes.add(route);
      }
    }
    final usableRoutes = healthyRoutes.isNotEmpty
        ? healthyRoutes
        : List<PlayerRoute>.of(_playerRoutes);
    if (healthyRoutes.isEmpty) {
      fallbackRoutes.clear();
    }
    var routeIdx = _preferredRoute != null
        ? usableRoutes.indexOf(_preferredRoute!)
        : 0;
    if (routeIdx < 0) routeIdx = 0;

    final refusedIds = <String>{};
    String? activeId;
    var activeIdIsKept = false;
    var addressRefusedStreak = 0;
    var secondOpinionOnly = false;
    StreamFailure? lastRouteFailure;
    var questionsUsed = 0;
    Duration? lastQuestionEndedAt;
    final recentWebSuccess = _lastWebPlayerSuccessAt != null &&
        DateTime.now().difference(_lastWebPlayerSuccessAt!) <
            _recentWebPlayerWindow;
    final webThreshold = recentWebSuccess ? 1 : 3;
    var sawRefusalThisLookup = false;

    void noteRefusal() {
      sawRefusalThisLookup = true;
      onFirstRefusal();
    }

    Future<void> triggerWebIfDue() async {
      if (!sawRefusalThisLookup ||
          questionsUsed < webThreshold ||
          secondOpinionOnly ||
          run.stopped) {
        return;
      }
      await onWebStepTrigger();
    }

    bool takeQuestion() {
      if (questionsUsed >= maxQuestions) return false;
      questionsUsed++;
      return true;
    }

    while (questionsUsed < maxQuestions) {
      await waitBeforeNextQuestion(lastQuestionEndedAt);
      if (run.stopped || usableRoutes.isEmpty) break;
      final cached = _streamCache[_cacheKey(videoId, lowQuality)];
      if (cached != null && cached.isValid) {
        return (stream: cached.stream, failure: null);
      }
      if (questionsUsed > 0 &&
          rotationBudget != null &&
          elapsed.elapsed >= rotationBudget) {
        break;
      }
      if (!takeQuestion()) break;
      final question = questionsUsed;
      routeIdx = routeIdx % usableRoutes.length;
      final route = usableRoutes[routeIdx];

      if (activeId == null && !secondOpinionOnly) {
        final current = _playerVisitorData;
        if (current != null &&
            current.isNotEmpty &&
            !refusedIds.contains(current)) {
          activeId = current;
          activeIdIsKept = true;
        }
      }
      final candidateId = activeId;
      final useKept = activeIdIsKept && candidateId != null;
      final idKind = useKept ? 'kept' : 'new';

      Future<StreamFailure?> handleKeptRefusal() async {
        final checkVid =
            candidateId == _provenVisitorId ? _provenVisitorVideoId : null;
        if (checkVid != null && checkVid != videoId) {
          final verdict = await _checkKeptVisitor(
            usableRoutes: usableRoutes,
            fallbackRoutes: fallbackRoutes,
            routeIdx: routeIdx,
            takeQuestion: takeQuestion,
            videoId: videoId,
            checkVid: checkVid,
            visitorId: candidateId!,
            lowQuality: lowQuality,
            run: run,
            elapsed: elapsed,
            rotationBudget: rotationBudget,
          );
          routeIdx = verdict.routeIdx;
          if (verdict.failure != null) return verdict.failure;
        }
        run.sawRefusal = true;
        return null;
      }

      try {
        final result = await _runPlayerAttempt(
          route,
          videoId,
          visitorData: candidateId,
          lowQuality: lowQuality,
          probeAllCandidates: question == maxQuestions,
          run: run,
        );
        lastQuestionEndedAt = elapsed.elapsed;
        final usedId = result.visitorData ?? candidateId;

        if (result.outcome == VisionOsOutcome.ok) {
          _routeCooldownUntil.remove(route);
          _preferredRoute = route;
          _lastWebPlayerSuccessAt = null;
          _recordGoodVisitor(usedId, videoId);
          logEvent(
            'resolve',
            'tier=visionos vid=$videoId attempt=$question/$maxQuestions '
                'net=${route.name} id=$idKind ok ${result.detail}',
          );
          if (run.finished) break;
          return (
            stream: ResolvedAudioStream(
              url: result.format!['url'] as String,
              headers: const {'User-Agent': visionOsUserAgent},
              lowQuality: lowQuality,
            ),
            failure: null,
          );
        }
        if (run.finished) break;

        switch (result.outcome) {
          case VisionOsOutcome.ok:
            break;

          case VisionOsOutcome.addressRefused:
            if (run.stopped) break;
            run.sawRefusal = true;
            logEvent(
              'resolve',
              'tier=visionos vid=$videoId attempt=$question/$maxQuestions '
                  'net=${route.name} id=$idKind fail=address ${result.detail}',
            );
            if (secondOpinionOnly) {
              return (stream: null, failure: StreamFailure.unavailable);
            }
            noteRefusal();
            if (candidateId == null && question > 1) {
              // A safety-net rotation just minted a new id; reset the streak so
              // the new id gets three full retries on fresh connections before rotating again.
              addressRefusedStreak = 0;
              if (usedId != null && usedId.isNotEmpty) activeId = usedId;
            } else {
              addressRefusedStreak++;
              if (addressRefusedStreak % 3 == 0) {
                // Safety net: every third turned-away answer in a row also rotates the id.
                if (usedId != null && usedId.isNotEmpty) refusedIds.add(usedId);
                activeId = null;
                activeIdIsKept = false;
              } else if (usedId != null && usedId.isNotEmpty) {
                activeId = usedId;
              }
            }
            if (usableRoutes.length > 1) {
              routeIdx = (routeIdx + 1) % usableRoutes.length;
            }

          case VisionOsOutcome.refused:
            if (run.stopped) break;
            addressRefusedStreak = 0;
            logEvent(
              'resolve',
              'tier=visionos vid=$videoId attempt=$question/$maxQuestions '
                  'net=${route.name} id=$idKind fail=refused ${result.detail}',
            );
            if (secondOpinionOnly) {
              return (stream: null, failure: StreamFailure.unavailable);
            }
            if (usedId != null && usedId.isNotEmpty) refusedIds.add(usedId);
            activeId = null;
            activeIdIsKept = false;
            if (useKept) {
              final stopFailure = await handleKeptRefusal();
              if (stopFailure != null) {
                return (stream: null, failure: stopFailure);
              }
              noteRefusal();
            } else {
              run.sawRefusal = true;
              noteRefusal();
            }

          case VisionOsOutcome.unavailable:
            addressRefusedStreak = 0;
            logEvent(
              'resolve',
              'tier=visionos vid=$videoId attempt=$question/$maxQuestions '
                  'net=${route.name} id=$idKind fail=unavailable ${result.detail}',
            );
            // A kept id from disk has not delivered a song in this session yet:
            // ask one new id for a second opinion before blaming the song.
            if (useKept && candidateId != _provenVisitorId) {
              refusedIds.add(candidateId);
              activeId = null;
              activeIdIsKept = false;
              secondOpinionOnly = true;
              continue;
            }
            return (stream: null, failure: StreamFailure.unavailable);
        }

        await triggerWebIfDue();
        if (run.stopped) break;
      } on StreamProbeNetworkException catch (e) {
        final netFailure =
            _failureForNetworkError(e.cause) ?? StreamFailure.noConnection;
        logEvent(
          'resolve',
          'tier=visionos vid=$videoId attempt=$question/$maxQuestions '
              'net=${route.name} id=$idKind fail=exception '
              '${_describeError(e.cause)}',
        );
        return (stream: null, failure: netFailure);
      } catch (e) {
        lastQuestionEndedAt = elapsed.elapsed;
        final netFailure = _failureForNetworkError(e);
        if (netFailure != null) {
          logEvent(
            'resolve',
            'tier=visionos vid=$videoId attempt=$question/$maxQuestions '
                'net=${route.name} id=$idKind fail=unreachable '
                '${_describeError(e)}',
          );
          lastRouteFailure = netFailure;
          if (netFailure == StreamFailure.timedOut) {
            _markRouteTimedOut(route);
          }
          usableRoutes.removeAt(routeIdx);
          if (usableRoutes.isEmpty && fallbackRoutes.isNotEmpty) {
            usableRoutes.addAll(fallbackRoutes);
            fallbackRoutes.clear();
            routeIdx = 0;
          }
          if (usableRoutes.isEmpty) {
            return (stream: null, failure: netFailure);
          }
          routeIdx = routeIdx % usableRoutes.length;
          _preferredRoute = usableRoutes[routeIdx];
          continue;
        }
        if (e is DioException && e.type == DioExceptionType.badResponse) {
          final status = e.response?.statusCode;
          final is4xx = status != null && status >= 400 && status < 500;
          if (useKept && is4xx) {
            addressRefusedStreak = 0;
            logEvent(
              'resolve',
              'tier=visionos vid=$videoId attempt=$question/$maxQuestions '
                  'net=${route.name} id=kept fail=refused ${_describeError(e)}',
            );
            if (run.stopped) break;
            refusedIds.add(candidateId);
            activeId = null;
            activeIdIsKept = false;
            final stopFailure = await handleKeptRefusal();
            if (stopFailure != null) {
              return (stream: null, failure: stopFailure);
            }
            noteRefusal();
            await triggerWebIfDue();
            if (run.stopped) break;
            continue;
          }
          logEvent(
            'resolve',
            'tier=visionos vid=$videoId attempt=$question/$maxQuestions '
                'net=${route.name} id=$idKind fail=exception ${_describeError(e)}',
          );
          return (
            stream: null,
            failure: secondOpinionOnly
                ? StreamFailure.unavailable
                : StreamFailure.refused,
          );
        }
        logEvent(
          'resolve',
          'tier=visionos vid=$videoId attempt=$question/$maxQuestions '
              'net=${route.name} id=$idKind fail=exception ${_describeError(e)}',
        );
        return (
          stream: null,
          failure: secondOpinionOnly ? StreamFailure.unavailable : null,
        );
      }
    }

    return (
      stream: null,
      failure: secondOpinionOnly
          ? StreamFailure.unavailable
          : (run.sawRefusal ? StreamFailure.refused : lastRouteFailure),
    );
  }

  String? _extractFlexColumnText(List<dynamic> columns, int index) {
    if (index >= columns.length) return null;
    final text = columns[index]['musicResponsiveListItemFlexColumnRenderer']
        ?['text'];
    return _extractRunsText(text);
  }

  static const String _androidMusicClientVersion = '7.29.52';
  static const String _androidMusicUserAgent =
      'com.google.android.apps.youtube.music/$_androidMusicClientVersion '
      '(Linux; U; Android 14; en_US; Pixel 8 Build/UQ1A.240205.004) gzip';

  Map<String, dynamic> _webRemixClientContext() => {
        'client': {
          'clientName': 'WEB_REMIX',
          'clientVersion': '1.20250501.01.00',
          'hl': 'en',
          'gl': 'ID',
          'visitorData': ?_visitorData,
        },
      };

  /// Extracts the YouTube Music lyrics tab `browseId` (`MPLYt...`) from a
  /// `WEB_REMIX` `/next` payload, returning `null` when absent or unselectable.
  static String? parseLyricsBrowseId(Map<String, dynamic>? data) {
    final contents = data?['contents'];
    if (contents is! Map) return null;
    final watchNext = contents['singleColumnMusicWatchNextResultsRenderer'];
    if (watchNext is! Map) return null;
    final tabbed = watchNext['tabbedRenderer'];
    if (tabbed is! Map) return null;
    final results = tabbed['watchNextTabbedResultsRenderer'];
    if (results is! Map) return null;
    final tabs = results['tabs'];
    if (tabs is! List) return null;
    for (final entry in tabs) {
      if (entry is! Map) continue;
      final tab = entry['tabRenderer'];
      if (tab is! Map || tab['unselectable'] == true) continue;
      final endpoint = tab['endpoint'];
      if (endpoint is! Map) continue;
      final browseEndpoint = endpoint['browseEndpoint'];
      if (browseEndpoint is! Map) continue;
      final browseId = browseEndpoint['browseId'];
      if (browseId is String && browseId.startsWith('MPLYt')) {
        return browseId;
      }
    }
    return null;
  }

  /// Parses lyrics from either an `ANDROID_MUSIC` `/browse` payload
  /// (`timedLyricsModel.lyricsData`) or a `WEB_REMIX` `/browse` payload
  /// (`sectionListRenderer` -> `musicDescriptionShelfRenderer`).
  static YtmLyrics? parseLyricsBrowseResponse(Map<String, dynamic>? data) {
    final contents = data?['contents'];
    if (contents is! Map) return null;

    // 1. ANDROID_MUSIC timed lyrics model (startTimeMilliseconds is a JSON string).
    final element = contents['elementRenderer'];
    if (element is Map) {
      final newElement = element['newElement'];
      final type = newElement is Map ? newElement['type'] : null;
      final componentType = type is Map ? type['componentType'] : null;
      final model = componentType is Map ? componentType['model'] : null;
      final timedModel = model is Map ? model['timedLyricsModel'] : null;
      final lyricsData = timedModel is Map ? timedModel['lyricsData'] : null;
      if (lyricsData is Map) {
        final rawItems = lyricsData['timedLyricsData'];
        if (rawItems is List) {
          final lines = <LyricLine>[];
          for (final item in rawItems) {
            if (item is! Map) continue;
            final rawText = item['lyricLine'];
            if (rawText is! String) continue;
            final text = rawText.trim();
            if (text.isEmpty) continue;
            final cueRange = item['cueRange'];
            if (cueRange is! Map) continue;
            final rawStart = cueRange['startTimeMilliseconds'];
            final int? startMs;
            if (rawStart is int) {
              startMs = rawStart;
            } else if (rawStart is num) {
              startMs = rawStart.round();
            } else if (rawStart is String) {
              startMs = int.tryParse(rawStart);
            } else {
              startMs = null;
            }
            if (startMs == null || startMs < 0) continue;
            lines.add(
              LyricLine(
                timestamp: Duration(milliseconds: startMs),
                text: text,
              ),
            );
          }
          lines.sort((a, b) => a.timestamp.compareTo(b.timestamp));
          final rawSource = lyricsData['sourceMessage'];
          final source = rawSource is String && rawSource.trim().isNotEmpty
              ? rawSource.trim()
              : null;
          final parsed = YtmLyrics(synced: lines, source: source);
          if (parsed.hasSynced) return parsed;
        }
      }
    }

    // 2. WEB_REMIX plain description shelf fallback.
    final sectionList = contents['sectionListRenderer'];
    final sections = sectionList is Map ? sectionList['contents'] : null;
    if (sections is List) {
      for (final section in sections) {
        if (section is! Map) continue;
        final shelf = section['musicDescriptionShelfRenderer'];
        if (shelf is! Map<String, dynamic>) continue;
        final text = _extractRunsText(shelf['description'])?.trim();
        if (text == null || text.isEmpty) continue;
        final rawFooter = _extractRunsText(shelf['footer'])?.trim();
        final source =
            rawFooter != null && rawFooter.isNotEmpty ? rawFooter : null;
        return YtmLyrics(plain: text, source: source);
      }
    }
    return null;
  }

  /// Fetches YouTube Music lyrics for [videoId] via `WEB_REMIX` `/next`, then
  /// `ANDROID_MUSIC` `/browse` for synced lines, falling back to `WEB_REMIX`
  /// `/browse` for plain text.
  ///
  /// Rethrows a [DioException] with no HTTP response so callers do not cache
  /// transient network failures as "no lyrics".
  Future<YtmLyrics?> fetchLyrics(String videoId) async {
    if (videoId.isEmpty) return null;

    final Map<String, dynamic>? nextData;
    try {
      final nextRes = await _dio.post<Map<String, dynamic>>(
        '${AppConstants.ytMusicBaseUrl}/next',
        options: Options(headers: _ytMusicHeaders()),
        data: {
          'context': _webRemixClientContext(),
          'videoId': videoId,
          'isAudioOnly': true,
        },
      );
      nextData = nextRes.data;
      final vd = nextData?['responseContext']?['visitorData'] as String?;
      if (vd != null && vd.isNotEmpty) _visitorData = vd;
    } on DioException catch (e) {
      if (e.response == null) rethrow;
      return null;
    } catch (_) {
      return null;
    }

    final browseId = parseLyricsBrowseId(nextData);
    if (browseId == null) return null;

    DioException? noResponseError;

    // 1. Synced lyrics via ANDROID_MUSIC (keep WEB_REMIX visitorData separate).
    try {
      // Lyrics are public and verified to work signed out; web session
      // cookies/SAPISIDHASH are never sent with an ANDROID_MUSIC client.
      final amHeaders = <String, String>{
        ..._ytMusicHeaders(),
        'User-Agent': _androidMusicUserAgent,
        'X-YouTube-Client-Name': '21',
        'X-YouTube-Client-Version': _androidMusicClientVersion,
      }
        ..remove('Cookie')
        ..remove('Authorization')
        ..remove('X-Goog-AuthUser');
      final amRes = await _dio.post<Map<String, dynamic>>(
        '${AppConstants.ytMusicBaseUrl}/browse',
        options: Options(headers: amHeaders),
        data: {
          'context': {
            'client': {
              'clientName': 'ANDROID_MUSIC',
              'clientVersion': _androidMusicClientVersion,
              'androidSdkVersion': 34,
              'hl': 'en',
              'gl': 'ID',
              'visitorData': ?_visitorData,
            },
          },
          'browseId': browseId,
        },
      );
      final parsed = parseLyricsBrowseResponse(amRes.data);
      if (parsed != null && !parsed.isEmpty) return parsed;
    } on DioException catch (e) {
      if (e.response == null) noResponseError = e;
    } catch (_) {}

    // 2. Plain lyrics fallback via WEB_REMIX.
    try {
      final webRes = await _dio.post<Map<String, dynamic>>(
        '${AppConstants.ytMusicBaseUrl}/browse',
        options: Options(headers: _ytMusicHeaders()),
        data: {
          'context': _webRemixClientContext(),
          'browseId': browseId,
        },
      );
      final parsed = parseLyricsBrowseResponse(webRes.data);
      if (parsed != null && !parsed.isEmpty) return parsed;
    } on DioException catch (e) {
      if (e.response == null) noResponseError ??= e;
    } catch (_) {}

    if (noResponseError != null) throw noResponseError;
    return null;
  }

  static String? _extractRunsText(dynamic obj) {
    if (obj is! Map<String, dynamic>) return null;
    final runs = obj['runs'] as List<dynamic>?;
    if (runs == null || runs.isEmpty) return null;
    return runs.map((r) => (r['text'] as String?) ?? '').join();
  }

  static String? _upscaleYtThumb(String? url) {
    if (url == null) return null;
    return url.replaceAll(RegExp(r'=w\d+-h\d+'), '=w544-h544');
  }

  static Duration parseDurationText(String? text) {
    if (text == null || text.isEmpty) return Duration.zero;
    final segments = text.split(':').map((s) => int.tryParse(s.trim())).toList();
    if (segments.any((e) => e == null)) return Duration.zero;
    if (segments.length == 2) {
      return Duration(minutes: segments[0]!, seconds: segments[1]!);
    }
    if (segments.length == 3) {
      return Duration(
        hours: segments[0]!,
        minutes: segments[1]!,
        seconds: segments[2]!,
      );
    }
    return Duration.zero;
  }

  void dispose() {
    _webPlayer?.dispose();
    if (_ownsPlayerRoutes) {
      for (final route in _playerRoutes) {
        route.close();
      }
    }
    _yt.close();
  }
}
