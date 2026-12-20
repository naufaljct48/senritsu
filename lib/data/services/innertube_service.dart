import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import '../../core/app_log.dart';
import '../../core/constants/app_constants.dart';
import '../models/lyric_line.dart';
import '../models/playlist.dart';
import '../models/track.dart';
import 'network_type.dart';
import 'potoken_webview_resolver.dart';
import 'stream_selection.dart';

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

  const ResolvedAudioStream({
    required this.url,
    this.headers = const {},
    this.lowQuality = false,
  });
}

class _CachedStream {
  final ResolvedAudioStream stream;
  final DateTime expiresAt;
  const _CachedStream(this.stream, this.expiresAt);
  bool get isValid => DateTime.now().isBefore(expiresAt);
}

/// Pure-client YouTube Music InnerTube & Multi-Tier Audio Stream Resolver.
///
/// Features:
/// - YT Music `WEB_REMIX` Songs search (with `youtube_explode_dart` fallback)
/// - YT Music `next` Up-Next / Radio recommendations
/// - 4-tier audio stream resolver (`ANDROID_VR` -> `IOS` -> `youtube_explode_dart` -> Piped)
/// - 4-hour in-memory URL cache so pre-resolved background transitions are instant
class InnerTubeService {
  final Dio _dio;
  final YoutubeExplode _yt;
  final PoTokenWebViewResolver _poTokenResolver;
  /// Keyed by [_cacheKey] so saver and normal URLs never mix.
  final Map<String, _CachedStream> _streamCache = {};
  /// Last failed resolve per videoId; only [preResolve] consults it.
  final Map<String, DateTime> _failedAt = {};
  static const _failureMemory = Duration(minutes: 10);

  /// User setting. When true, a track with no working audio-only stream may
  /// play from the muxed (audio + 360p video) file instead of failing.
  bool allowVideoFallback = false;
  String? _visitorData;
  /// Anonymous visitor id for the VISIONOS player request; kept apart from
  /// [_visitorData], which may belong to the signed-in YT Music session.
  String? _playerVisitorData;
  String? _authCookie;
  String? _sapisid;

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
    PoTokenWebViewResolver? poTokenResolver,
  })  : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 12),
              ),
            ),
        _yt = yt ?? YoutubeExplode(),
        _poTokenResolver = poTokenResolver ?? PoTokenWebViewResolver();

  bool get hasActivePoToken => _poTokenResolver.hasValidToken;
  void invalidatePoToken() => _poTokenResolver.invalidate();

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
  /// Audio-only by default: unless [allowVideoFallback] is on, a muxed
  /// (audio + video) stream is never returned, so a track with no working
  /// audio-only stream fails instead of downloading video. Each candidate must
  /// pass the start + near-EOF probe so 1-minute capped streams are never
  /// accepted. [lowQuality] (data saver) orders candidates by bitrate
  /// ascending from ~45 kbps instead of best-first.
  /// 0. InnerTube VISIONOS (audio-only without a PO Token).
  /// 1. youtube_explode manifest ([streamClients]).
  /// 2. InnerTube IOS (cached PoToken if any).
  /// 3. Fresh PoToken minted via WebView (never from [preResolve]).
  /// 4. Piped instances.
  ///
  /// Ignores the failure memory: a play-time request always runs the full chain.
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
        allowPoTokenMint: true,
      );

  Future<ResolvedAudioStream?> _resolve(
    String videoId, {
    required List<String> pipedInstances,
    required bool forceRefresh,
    required bool lowQuality,
    required bool allowPoTokenMint,
  }) async {
    final key = _cacheKey(videoId, lowQuality);
    final mode = allowPoTokenMint ? 'play' : 'preResolve';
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

    ResolvedAudioStream? resolved = await _resolveViaVisionOs(
      videoId,
      lowQuality: lowQuality,
    );

    // Tier 1: audio-only from each youtube_explode client in turn.
    final videoFallback = <(ResolvedAudioStream, int)>[];
    for (final client in streamClients) {
      if (resolved != null) break;
      final clientLabel =
          client.payload['context']?['client']?['clientName']?.toString() ??
              'client';
      try {
        final manifest = await _fetchManifest(videoId, client);
        final ua = clientUserAgent(client);
        final hdrs = <String, String>{'User-Agent': ?ua};
        if (allowVideoFallback) {
          final muxed = manifest.muxed.toList()
            ..sort((a, b) => a.size.totalBytes.compareTo(b.size.totalBytes));
          for (final s in muxed) {
            videoFallback.add((
              ResolvedAudioStream(url: s.url.toString(), headers: hdrs),
              s.size.totalBytes,
            ));
          }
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
            final candidate = ResolvedAudioStream(
              url: s.url.toString(),
              headers: hdrs,
              lowQuality: lowQuality,
            );
            final reach = await _probeStreamFullness(
              candidate,
              knownLength: s.size.totalBytes,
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
          if (resolved == null) {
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
      if (resolved != null) break;
    }

    // Opt-in only ([allowVideoFallback]): the muxed file carries video the
    // player discards, so it is never used unless the user asked for it.
    if (resolved == null && videoFallback.isNotEmpty) {
      final probes = <String>[];
      for (final (candidate, size) in videoFallback) {
        if (resolved != null) break;
        final reach = await _probeStreamFullness(candidate, knownLength: size);
        final itag = Uri.tryParse(candidate.url)?.queryParameters['itag'] ?? '-';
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
      if (resolved == null) {
        logEvent(
          'resolve',
          'tier=videoFallback vid=$videoId fail=probe probes=${probes.join(',')}',
        );
      }
    }

    // Tier 2: InnerTube IOS (only if Tier 1 failed, using cached PoToken if already minted)
    if (resolved == null) {
      final cachedPot = _poTokenResolver.currentToken;
      resolved = await _resolveViaInnerTubeIos(
        videoId,
        poToken: cachedPot?.poToken,
        lowQuality: lowQuality,
        tier: 'ios',
      );
    }

    // Tier 3: mint a fresh PoToken via WebView. Ahead of Piped because most
    // tier 1 audio-only URLs are capped without a token, and each dead Piped
    // instance costs a full request timeout.
    if (resolved == null && allowPoTokenMint) {
      final minted = await _poTokenResolver.ensurePoToken(
        seedVideoId: videoId,
        forceRefresh: true,
      );
      logEvent(
        'resolve',
        'tier=poTokenMint vid=$videoId minted=${minted != null} '
            'hasDirect=${minted?.directAudioUrl != null}',
      );
      if (minted?.visitorData != null && minted!.visitorData!.isNotEmpty) {
        _visitorData = minted.visitorData;
      }
      if (minted != null &&
          minted.seedVideoId == videoId &&
          minted.directAudioUrl != null) {
        final candidate = ResolvedAudioStream(
          url: minted.directAudioUrl!,
          headers: {'User-Agent': minted.userAgent},
          lowQuality: lowQuality,
        );
        final reach = await _probeStreamFullness(candidate);
        if (reach == 2) {
          logEvent(
            'resolve',
            'tier=poTokenDirect vid=$videoId ok '
                '${describeStreamUrl(candidate.url)}',
          );
          resolved = candidate;
        } else {
          logEvent(
            'resolve',
            'tier=poTokenDirect vid=$videoId fail=probe reach=$reach',
          );
        }
      }
      resolved ??= await _resolveViaInnerTubeIos(
        videoId,
        poToken: minted?.poToken,
        lowQuality: lowQuality,
        tier: 'poToken-ios',
      );
    }

    // Tier 4: Configurable Piped instances
    if (resolved == null) {
      for (final base in pipedInstances) {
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
          final streams = res.data?['audioStreams'] as List<dynamic>?;
          if (streams != null && streams.isNotEmpty) {
            final ordered = orderAudioCandidates<dynamic>(
              audioOnly: streams,
              bitrateOf: (s) => ((s['bitrate'] as num?) ?? 0).toInt(),
              lowQuality: lowQuality,
            );
            for (final item in ordered) {
              final url = item['url'] as String?;
              if (url == null || url.isEmpty) continue;
              final candidate =
                  ResolvedAudioStream(url: url, lowQuality: lowQuality);
              final length = int.tryParse(item['contentLength']?.toString() ?? '');
              if (await _probeStreamFullness(candidate, knownLength: length) == 2) {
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
            logEvent(
              'resolve',
              'tier=piped($host) vid=$videoId fail=unreachable '
                  'tried=${ordered.length}',
            );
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

    final now = DateTime.now();
    if (resolved != null) {
      _failedAt.remove(videoId);
      _streamCache[key] = _CachedStream(
        resolved,
        now.add(const Duration(hours: 4)),
      );
    } else {
      _failedAt
        ..removeWhere((_, t) => now.difference(t) > _failureMemory)
        ..[videoId] = now;
    }
    logEvent(
      'resolve',
      'done vid=$videoId quality=$quality mode=$mode '
          'ok=${resolved != null} ms=${sw.elapsedMilliseconds}',
    );
    return resolved;
  }

  Future<int> _probeStreamFullness(
    ResolvedAudioStream stream, {
    int? knownLength,
  }) =>
      probeStreamFullness(
        _dio,
        stream.url,
        stream.headers,
        knownLength: knownLength,
      );

  /// Pre-warms the stream URL cache for seamless iOS background transitions.
  /// Stays cheap: skips IDs that failed in the last 10 minutes and never
  /// mints a PoToken via WebView.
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
      allowPoTokenMint: false,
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

  /// Tier 0: VISIONOS audio-only. One request, no PO Token, no watch page.
  Future<ResolvedAudioStream?> _resolveViaVisionOs(
    String videoId, {
    required bool lowQuality,
  }) async {
    try {
      final (formats, visitorData) = await fetchVisionOsAudioFormats(
        _dio,
        videoId,
        visitorData: _playerVisitorData,
      );
      if (visitorData != null) _playerVisitorData = visitorData;
      if (formats.isEmpty) {
        logEvent('resolve', 'tier=visionos vid=$videoId fail=noFormats');
        return null;
      }
      final ordered = orderAudioCandidates<dynamic>(
        audioOnly: formats,
        bitrateOf: (f) => ((f['bitrate'] as num?) ?? 0).toInt(),
        isMp4: (f) => ((f['mimeType'] as String?) ?? '').startsWith('audio/mp4'),
        lowQuality: lowQuality,
      );
      if (ordered.isEmpty) {
        logEvent(
          'resolve',
          'tier=visionos vid=$videoId fail=noMatchingFormats '
              'total=${formats.length}',
        );
        return null;
      }
      final probes = <String>[];
      for (final fmt in ordered) {
        final candidate = ResolvedAudioStream(
          url: fmt['url'] as String,
          headers: const {'User-Agent': visionOsUserAgent},
          lowQuality: lowQuality,
        );
        final clen = int.tryParse(fmt['contentLength']?.toString() ?? '');
        final itag = fmt['itag'] ?? '-';
        final reach = await _probeStreamFullness(candidate, knownLength: clen);
        if (reach == 2) {
          final bitrate = ((fmt['bitrate'] as num?) ?? 0).toInt();
          logEvent(
            'resolve',
            'tier=visionos vid=$videoId ok itag=$itag bitrate=$bitrate '
                'size=${clen ?? -1}',
          );
          return candidate;
        }
        probes.add('$itag:$reach');
      }
      logEvent(
        'resolve',
        'tier=visionos vid=$videoId fail=probe probes=${probes.join(',')}',
      );
    } catch (e) {
      logEvent(
        'resolve',
        'tier=visionos vid=$videoId fail=exception type=${e.runtimeType}',
      );
    }
    return null;
  }

  Future<ResolvedAudioStream?> _resolveViaInnerTubeIos(
    String videoId, {
    String? poToken,
    required bool lowQuality,
    String tier = 'ios',
  }) async {
    final hasPot = poToken != null && poToken.isNotEmpty;
    const iosUa =
        'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';
    try {
      final res = await _dio.post<Map<String, dynamic>>(
        '${AppConstants.ytPlayerBaseUrl}/player',
        options: Options(
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': iosUa,
            'X-YouTube-Client-Name': '5',
            'X-YouTube-Client-Version': '20.10.4',
            'X-Goog-Visitor-Id': ?_visitorData,
          },
        ),
        data: {
          'context': {
            'client': {
              'clientName': 'IOS',
              'clientVersion': '20.10.4',
              'deviceModel': 'iPhone16,2',
              'osName': 'iPhone',
              'osVersion': '18.3.2.22D82',
              'visitorData': ?_visitorData,
              'hl': 'en',
            },
          },
          if (poToken != null && poToken.isNotEmpty)
            'serviceIntegrityDimensions': {'poToken': poToken},
          'videoId': videoId,
          'contentCheckOk': true,
          'racyCheckOk': true,
        },
      );

      final adaptive =
          (res.data?['streamingData']?['adaptiveFormats'] as List<dynamic>?) ?? [];

      final audioFormats = adaptive.where((f) {
        final mime = (f['mimeType'] as String?) ?? '';
        final url = f['url'] as String?;
        return mime.startsWith('audio/') && url != null && url.isNotEmpty;
      });

      final ordered = orderAudioCandidates<dynamic>(
        audioOnly: audioFormats,
        bitrateOf: (f) => ((f['bitrate'] as num?) ?? 0).toInt(),
        lowQuality: lowQuality,
      );
      if (ordered.isEmpty) {
        logEvent(
          'resolve',
          'tier=$tier vid=$videoId hasPot=$hasPot fail=noFormats',
        );
        return null;
      }
      final probes = <String>[];
      for (final fmt in ordered) {
        final rawUrl = fmt['url'] as String;
        final finalUrl = (poToken != null &&
                poToken.isNotEmpty &&
                !rawUrl.contains('pot='))
            ? '$rawUrl&pot=${Uri.encodeQueryComponent(poToken)}'
            : rawUrl;
        final clen = int.tryParse(fmt['contentLength']?.toString() ?? '');
        final itag = fmt['itag'] ?? '-';
        final candidate = ResolvedAudioStream(
          url: finalUrl,
          headers: const {'User-Agent': iosUa},
          lowQuality: lowQuality,
        );
        final reach = await _probeStreamFullness(candidate, knownLength: clen);
        if (reach == 2) {
          final bitrate = ((fmt['bitrate'] as num?) ?? 0).toInt();
          logEvent(
            'resolve',
            'tier=$tier vid=$videoId hasPot=$hasPot ok '
                'itag=$itag bitrate=$bitrate size=${clen ?? -1}',
          );
          return candidate;
        }
        probes.add('$itag:$reach');
      }
      logEvent(
        'resolve',
        'tier=$tier vid=$videoId hasPot=$hasPot fail=probe '
            'probes=${probes.join(',')}',
      );
      return null;
    } catch (e) {
      logEvent(
        'resolve',
        'tier=$tier vid=$videoId hasPot=$hasPot fail=exception '
            'type=${e.runtimeType}',
      );
      return null;
    }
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

  void dispose() => _yt.close();
}
