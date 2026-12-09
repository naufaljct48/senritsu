import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import '../models/playlist.dart';
import '../models/track.dart';
import 'innertube_service.dart';

class SpotifyUrlInfo {
  final String type; // 'track' or 'playlist'
  final String id;
  const SpotifyUrlInfo(this.type, this.id);
}

/// Pure-client Spotify metadata provider & YouTube Music Track Matcher.
///
/// Works in TWO modes:
/// 1. Zero-login mode: Paste any public Spotify track or playlist URL
///    (parsed via Spotify's official embed JSON — no API key or login needed).
/// 2. Authenticated mode (`sp_dc` cookie): Live Spotify catalog search +
///    sync user's personal playlists & Liked Songs.
class SpotifyService {
  final Dio _dio;
  String? _cachedAccessToken;
  DateTime? _tokenExpiry;

  static final RegExp _spotifyUrlRegex = RegExp(
    r'open\.spotify\.com/(?:intl-[a-z]+/)?(track|playlist)/([A-Za-z0-9]+)',
  );

  SpotifyService({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 12),
              ),
            );

  bool get hasValidToken =>
      _cachedAccessToken != null &&
      _tokenExpiry != null &&
      DateTime.now().isBefore(_tokenExpiry!);

  static SpotifyUrlInfo? parseSpotifyUrl(String input) {
    final match = _spotifyUrlRegex.firstMatch(input.trim());
    if (match == null) return null;
    return SpotifyUrlInfo(match.group(1)!, match.group(2)!);
  }

  /// Seeds a live Bearer access token captured directly from Spotify's WebView player
  /// (completely bypasses Spotify's 2025/2026 `/get_access_token` TOTP wall).
  void setCapturedToken(String token, {int? expiryMs}) {
    _cachedAccessToken = token.trim();
    _tokenExpiry = expiryMs != null
        ? DateTime.fromMillisecondsSinceEpoch(expiryMs)
        : DateTime.now().add(const Duration(minutes: 50));
  }

  void clearToken() {
    _cachedAccessToken = null;
    _tokenExpiry = null;
  }

  /// Verifies that an access token actually works against `api.spotify.com/v1/me`.
  Future<String?> fetchProfileDisplayName(String token) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.spotify.com/v1/me',
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      return (res.data?['display_name'] as String?) ??
          (res.data?['id'] as String?);
    } catch (_) {
      return null;
    }
  }

  /// Exchanges an `sp_dc` cookie for a Spotify Web Player access token.
  ///
  /// Uses a 2-tier strategy:
  /// 1. Returns valid cached/captured token immediately.
  /// 2. Injects `sp_dc` into a silent headless `open.spotify.com` WebView so Spotify's own
  ///    web player JS computes the latest TOTP and mints a genuine Bearer accessToken
  ///    (100% immune to Spotify's 2025/2026 `/get_access_token` 403 / `/api/token` 400 TOTP wall).
  Future<String?> refreshWebToken(String spDcCookie) async {
    if (hasValidToken) return _cachedAccessToken;

    // Tier 1 (Mobile): Silent headless WebView using Spotify's own TOTP & web player JS
    final webViewToken = await _mintTokenViaHeadlessWebView(spDcCookie.trim());
    if (webViewToken != null) {
      return webViewToken;
    }

    // Tier 2 (Fallback for non-WebView environments): legacy endpoint
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://open.spotify.com/get_access_token?reason=transport&productType=web_player',
        options: Options(
          headers: {
            'Cookie': 'sp_dc=${spDcCookie.trim()}',
            'User-Agent':
                'Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15',
          },
        ),
      );
      final token = res.data?['accessToken'] as String?;
      final expiryMs = res.data?['accessTokenExpirationTimestampMs'] as int?;
      if (token != null && expiryMs != null) {
        _cachedAccessToken = token;
        _tokenExpiry = DateTime.fromMillisecondsSinceEpoch(expiryMs);
        return token;
      }
    } catch (_) {}
    return null;
  }

  Future<String?> _mintTokenViaHeadlessWebView(String spDc) async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return null;
    }

    final completer = Completer<String?>();
    HeadlessInAppWebView? headless;
    Timer? timer;

    void finish(String? token, int? expiryMs) {
      if (completer.isCompleted) return;
      timer?.cancel();
      if (token != null && token.length > 30) {
        setCapturedToken(token, expiryMs: expiryMs);
        completer.complete(token);
      } else {
        completer.complete(null);
      }
      Future<void>.microtask(() async {
        try {
          await headless?.webViewController?.loadUrl(
            urlRequest: URLRequest(url: WebUri('about:blank')),
          );
          await headless?.dispose();
        } catch (_) {}
      });
    }

    const hookJs = r'''
      (function() {
        if (window.__senritsuSpBgHook) return;
        window.__senritsuSpBgHook = true;
        function emit(tok, exp) {
          try {
            if (!tok || tok.length < 30) return;
            if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
              window.flutter_inappwebview.callHandler(
                'spBgTok',
                JSON.stringify({ token: tok, expiryMs: exp || (Date.now() + 3300000) })
              );
            }
          } catch (e) {}
        }
        var origFetch = window.fetch;
        if (origFetch) {
          window.fetch = function(input, init) {
            try {
              var u = (typeof input === 'string') ? input : (input && input.url) || '';
              if (u.indexOf('spotify.com') !== -1 && init && init.headers) {
                var a = (typeof init.headers.get === 'function')
                  ? (init.headers.get('authorization') || init.headers.get('Authorization'))
                  : (init.headers['authorization'] || init.headers['Authorization']);
                if (a && a.indexOf('Bearer ') === 0) emit(a.substring(7).trim(), Date.now() + 3300000);
              }
            } catch (e) {}
            var p = origFetch.apply(this, arguments);
            try {
              var ru = (typeof input === 'string') ? input : (input && input.url) || '';
              if (ru.indexOf('/api/token') !== -1 || ru.indexOf('/get_access_token') !== -1) {
                p.then(function(r) {
                  r.clone().json().then(function(d) {
                    if (d && d.accessToken && !d.isAnonymous) {
                      emit(d.accessToken, d.accessTokenExpirationTimestampMs);
                    }
                  }).catch(function(){});
                }).catch(function(){});
              }
            } catch (e) {}
            return p;
          };
        }
      })();
    ''';

    try {
      final cm = CookieManager.instance();
      await cm.setCookie(
        url: WebUri('https://open.spotify.com'),
        name: 'sp_dc',
        value: spDc,
        domain: '.spotify.com',
        path: '/',
        isSecure: true,
        isHttpOnly: true,
      );

      final ua = Platform.isIOS
          ? 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1'
          : 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

      headless = HeadlessInAppWebView(
        initialSize: const Size(4, 4),
        initialUrlRequest: URLRequest(url: WebUri('https://open.spotify.com/')),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          domStorageEnabled: true,
          thirdPartyCookiesEnabled: true,
          sharedCookiesEnabled: true,
          userAgent: ua,
        ),
        initialUserScripts: UnmodifiableListView<UserScript>([
          UserScript(
            source: hookJs,
            injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          ),
        ]),
        onWebViewCreated: (controller) {
          controller.addJavaScriptHandler(
            handlerName: 'spBgTok',
            callback: (args) {
              if (args.isEmpty || completer.isCompleted) return;
              try {
                final d = jsonDecode(args.first.toString()) as Map<String, dynamic>;
                finish(d['token'] as String?, d['expiryMs'] as int?);
              } catch (_) {}
            },
          );
        },
      );

      timer = Timer(const Duration(seconds: 10), () => finish(null, null));
      await headless.run();
      return await completer.future;
    } catch (_) {
      finish(null, null);
      return null;
    }
  }

  Future<String?> _ensureToken(String? spDc) async {
    if (hasValidToken) return _cachedAccessToken;
    if (spDc == null || spDc.trim().isEmpty) return null;
    return refreshWebToken(spDc);
  }

  /// Search Spotify catalog (requires `sp_dc` cookie).
  Future<List<Track>> searchTracks(
    String query, {
    required String? spDc,
    int limit = 15,
  }) async {
    final token = await _ensureToken(spDc);
    if (token == null) return [];

    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.spotify.com/v1/search',
        queryParameters: {'q': query, 'type': 'track', 'limit': limit},
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final items = res.data?['tracks']?['items'] as List<dynamic>? ?? [];
      return items.map((e) => _parseApiTrack(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  /// Fetches user's personal Spotify playlists (requires `sp_dc`).
  Future<List<UserPlaylist>> fetchUserPlaylists({required String spDc}) async {
    final token = await _ensureToken(spDc);
    if (token == null) return [];

    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.spotify.com/v1/me/playlists',
        queryParameters: {'limit': 30},
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final items = res.data?['items'] as List<dynamic>? ?? [];
      final playlists = <UserPlaylist>[];

      for (final raw in items) {
        final map = raw as Map<String, dynamic>;
        final id = map['id'] as String?;
        final name = map['name'] as String?;
        if (id == null || name == null) continue;
        final images = map['images'] as List<dynamic>? ?? [];
        final cover = images.isNotEmpty ? images.first['url'] as String? : null;
        final tracks = await _fetchPlaylistTracksApi(id, token);
        playlists.add(
          UserPlaylist(
            id: 'sp_pl:$id',
            name: name,
            coverUrl: cover,
            originSource: TrackSource.spotify,
            tracks: tracks,
          ),
        );
      }
      return playlists;
    } catch (_) {
      return [];
    }
  }

  Future<List<Track>> _fetchPlaylistTracksApi(
    String playlistId,
    String token,
  ) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.spotify.com/v1/playlists/$playlistId/tracks',
        queryParameters: {'limit': 50},
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final items = res.data?['items'] as List<dynamic>? ?? [];
      final tracks = <Track>[];
      for (final item in items) {
        final trackObj = (item as Map<String, dynamic>)['track'];
        if (trackObj is Map<String, dynamic> && trackObj['id'] != null) {
          tracks.add(_parseApiTrack(trackObj));
        }
      }
      return tracks;
    } catch (_) {
      return [];
    }
  }

  /// Imports a public Spotify track URL WITHOUT requiring login (uses Spotify embed JSON).
  Future<Track?> fetchPublicTrack(String trackId, {String? spDc}) async {
    // Prefer official API if user has sp_dc (gives ISRC + full metadata)
    final token = await _ensureToken(spDc);
    if (token != null) {
      try {
        final res = await _dio.get<Map<String, dynamic>>(
          'https://api.spotify.com/v1/tracks/$trackId',
          options: Options(headers: {'Authorization': 'Bearer $token'}),
        );
        if (res.data != null) return _parseApiTrack(res.data!);
      } catch (_) {}
    }

    // Zero-login fallback via embed __NEXT_DATA__
    final entity = await _fetchEmbedEntity('track', trackId);
    if (entity == null) return null;

    final title = (entity['name'] as String?) ?? (entity['title'] as String?) ?? 'Unknown';
    final artists = (entity['artists'] as List<dynamic>?)
            ?.map((a) => (a['name'] as String?) ?? '')
            .where((s) => s.isNotEmpty)
            .join(', ') ??
        'Unknown Artist';
    final durationMs = (entity['duration'] as int?) ?? 0;
    final images =
        entity['visualIdentity']?['image'] as List<dynamic>? ?? [];
    final artwork = images.isNotEmpty ? images.first['url'] as String? : null;

    return Track(
      id: 'sp:$trackId',
      title: title,
      artist: artists,
      artworkUrl: artwork,
      duration: Duration(milliseconds: durationMs),
      source: TrackSource.spotify,
      spotifyId: trackId,
    );
  }

  /// Imports a public Spotify playlist URL WITHOUT requiring login (up to 100 tracks via embed JSON).
  Future<UserPlaylist?> fetchPublicPlaylist(
    String playlistId, {
    String? spDc,
  }) async {
    final token = await _ensureToken(spDc);
    if (token != null) {
      try {
        final res = await _dio.get<Map<String, dynamic>>(
          'https://api.spotify.com/v1/playlists/$playlistId',
          options: Options(headers: {'Authorization': 'Bearer $token'}),
        );
        final data = res.data;
        if (data != null) {
          final images = data['images'] as List<dynamic>? ?? [];
          final cover = images.isNotEmpty ? images.first['url'] as String? : null;
          final tracks = await _fetchPlaylistTracksApi(playlistId, token);
          return UserPlaylist(
            id: 'sp_pl:$playlistId',
            name: (data['name'] as String?) ?? 'Spotify Playlist',
            coverUrl: cover,
            originSource: TrackSource.spotify,
            tracks: tracks,
          );
        }
      } catch (_) {}
    }

    final entity = await _fetchEmbedEntity('playlist', playlistId);
    if (entity == null) return null;

    final name = (entity['name'] as String?) ??
        (entity['title'] as String?) ??
        'Spotify Playlist';
    final coverArt = (entity['coverArt']?['sources'] as List<dynamic>?)
        ?.firstOrNull?['url'] as String?;
    final trackList = entity['trackList'] as List<dynamic>? ?? [];

    final tracks = <Track>[];
    for (final raw in trackList) {
      final item = raw as Map<String, dynamic>;
      final uri = (item['uri'] as String?) ?? '';
      final spId = uri.split(':').last;
      final title = (item['title'] as String?) ?? 'Unknown';
      final artist = (item['subtitle'] as String?) ?? 'Unknown Artist';
      final durationMs = (item['duration'] as int?) ?? 0;

      tracks.add(
        Track(
          id: 'sp:${spId.isNotEmpty ? spId : title.hashCode}',
          title: title,
          artist: artist,
          artworkUrl: coverArt,
          duration: Duration(milliseconds: durationMs),
          source: TrackSource.spotify,
          spotifyId: spId.isNotEmpty ? spId : null,
        ),
      );
    }

    return UserPlaylist(
      id: 'sp_pl:$playlistId',
      name: name,
      coverUrl: coverArt,
      originSource: TrackSource.spotify,
      tracks: tracks,
    );
  }

  Future<Map<String, dynamic>?> _fetchEmbedEntity(String type, String id) async {
    try {
      final res = await _dio.get<String>(
        'https://open.spotify.com/embed/$type/$id',
        options: Options(
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15',
          },
        ),
      );
      final html = res.data;
      if (html == null) return null;
      return extractNextDataEntity(html);
    } catch (_) {
      return null;
    }
  }

  /// Extracts Spotify's embedded `__NEXT_DATA__` entity JSON (pure function for easy testing).
  static Map<String, dynamic>? extractNextDataEntity(String html) {
    final regex = RegExp(
      r'<script id="__NEXT_DATA__" type="application/json">(.*?)</script>',
      dotAll: true,
    );
    final match = regex.firstMatch(html);
    if (match == null) return null;
    try {
      final decoded = jsonDecode(match.group(1)!) as Map<String, dynamic>;
      return decoded['props']?['pageProps']?['state']?['data']?['entity']
          as Map<String, dynamic>?;
    } catch (_) {
      return null;
    }
  }

  Track _parseApiTrack(Map<String, dynamic> map) {
    final id = map['id'] as String;
    final artists = (map['artists'] as List<dynamic>? ?? [])
        .map((a) => (a['name'] as String?) ?? '')
        .where((s) => s.isNotEmpty)
        .join(', ');
    final album = map['album'] as Map<String, dynamic>?;
    final images = album?['images'] as List<dynamic>? ?? [];
    final artwork = images.isNotEmpty ? images.first['url'] as String? : null;
    final isrc = map['external_ids']?['isrc'] as String?;

    return Track(
      id: 'sp:$id',
      title: (map['name'] as String?) ?? 'Unknown',
      artist: artists.isNotEmpty ? artists : 'Unknown Artist',
      album: album?['name'] as String?,
      artworkUrl: artwork,
      duration: Duration(milliseconds: (map['duration_ms'] as int?) ?? 0),
      source: TrackSource.spotify,
      spotifyId: id,
      isrc: isrc,
    );
  }

  /// Matches a Spotify track to the best studio audio on YouTube Music using:
  /// 1. Exact ISRC lookup
  /// 2. Duration proximity + penalty for unwanted keywords (live, remix, mv, sped up)
  Future<Track> matchToYouTube(
    Track spotifyTrack,
    InnerTubeService innerTube,
  ) async {
    if (spotifyTrack.videoId != null) return spotifyTrack;

    if (spotifyTrack.isrc != null && spotifyTrack.isrc!.isNotEmpty) {
      final isrcMatches = await innerTube.searchSongs(spotifyTrack.isrc!, limit: 3);
      if (isrcMatches.isNotEmpty && isrcMatches.first.videoId != null) {
        return spotifyTrack.copyWith(
          videoId: isrcMatches.first.videoId,
          artworkUrl: spotifyTrack.artworkUrl ?? isrcMatches.first.artworkUrl,
        );
      }
    }

    final candidates = await innerTube.searchSongs(
      '${spotifyTrack.title} ${spotifyTrack.artist}',
      limit: 8,
    );
    if (candidates.isEmpty) return spotifyTrack;

    final best = pickBestMatch(spotifyTrack, candidates);
    return spotifyTrack.copyWith(
      videoId: best.videoId,
      artworkUrl: spotifyTrack.artworkUrl ?? best.artworkUrl,
      duration: spotifyTrack.duration == Duration.zero
          ? best.duration
          : spotifyTrack.duration,
    );
  }

  /// Pure scoring function so track matching can be verified with unit tests.
  static Track pickBestMatch(Track target, List<Track> candidates) {
    final targetLower = target.title.toLowerCase();
    final targetSec = target.duration.inSeconds;
    const unwanted = ['live', 'remix', 'sped up', 'slowed', 'karaoke', 'cover', '8d'];

    double score(Track c) {
      double s = 0;
      final cTitle = c.title.toLowerCase();

      // Penalize duration delta
      if (targetSec > 0 && c.duration.inSeconds > 0) {
        final diff = (c.duration.inSeconds - targetSec).abs();
        s -= diff * 1.5;
      }

      // Penalize unwanted variants not requested by target title
      for (final kw in unwanted) {
        if (cTitle.contains(kw) && !targetLower.contains(kw)) {
          s -= 40;
        }
      }

      // Reward title & artist similarity
      if (cTitle.contains(targetLower) || targetLower.contains(cTitle)) {
        s += 25;
      }
      if (c.artist.toLowerCase().contains(target.artist.toLowerCase().split(',').first.trim())) {
        s += 20;
      }
      return s;
    }

    final sorted = List<Track>.from(candidates)
      ..sort((a, b) => score(b).compareTo(score(a)));
    return sorted.first;
  }
}
