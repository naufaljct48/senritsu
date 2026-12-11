import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ui';
import 'package:crypto/crypto.dart';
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
/// 1. Zero-login mode: Live Spotify catalog search via Pathfinder v2 (`searchTracks`)
///    using Spotify's own Web Player TOTP + Client-Token flow, PLUS zero-login public
///    Spotify track/playlist URL import.
/// 2. Authenticated mode (`sp_dc` cookie): Instant TOTP token exchange (with automatic
///    secret & query-hash self-healing + headless WebView fallback), profile verification
///    via Pathfinder `profileAttributes`, and personal playlist sync.
class SpotifyService {
  final Dio _dio;

  // Separate caches for authenticated vs anonymous tokens so logging in/out never collides.
  String? _authToken;
  DateTime? _authTokenExpiry;
  String? _authClientId;

  String? _anonToken;
  DateTime? _anonTokenExpiry;
  String? _anonClientId;

  String? _clientToken;
  DateTime? _clientTokenExpiry;

  // Built-in Spotify Web Player TOTP v61 secret (auto-refreshed if Spotify rotates).
  int _totpVer = 61;
  List<int> _totpCipherBytes = const [
    44, 55, 47, 42, 70, 40, 34, 114, 76, 74, 50, 111, 120,
    97, 75, 76, 94, 102, 43, 69, 49, 120, 118, 80, 64, 78,
  ];
  bool _refreshedRemoteSecrets = false;

  // Built-in Pathfinder persisted query hashes (auto-discovered if Spotify rotates).
  String _searchTracksHash =
      'b02683192a98dde7966b5e6655a79eeb62713eab703eda9902c932818dd52751';
  String _profileAttributesHash =
      '08ffb4730af3746e04a8301396f20875dbbce10c75243803091a9274eacc8ac0';
  bool _refreshedRemoteHashes = false;

  static const String _desktopUa =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
      'AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/131.0.0.0 Safari/537.36';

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
      _authToken != null &&
      _authTokenExpiry != null &&
      DateTime.now().isBefore(_authTokenExpiry!);

  bool get _hasValidAnonToken =>
      _anonToken != null &&
      _anonTokenExpiry != null &&
      DateTime.now().isBefore(_anonTokenExpiry!);

  bool get _hasValidClientToken =>
      _clientToken != null &&
      _clientTokenExpiry != null &&
      DateTime.now().isBefore(_clientTokenExpiry!);

  static SpotifyUrlInfo? parseSpotifyUrl(String input) {
    final match = _spotifyUrlRegex.firstMatch(input.trim());
    if (match == null) return null;
    return SpotifyUrlInfo(match.group(1)!, match.group(2)!);
  }

  /// Seeds a live authenticated Bearer access token captured from Spotify's WebView.
  void setCapturedToken(String token, {int? expiryMs, String? clientId}) {
    _authToken = token.trim();
    _authClientId = clientId ?? _authClientId;
    _authTokenExpiry = expiryMs != null
        ? DateTime.fromMillisecondsSinceEpoch(expiryMs)
        : DateTime.now().add(const Duration(minutes: 50));
  }

  void clearToken() {
    _authToken = null;
    _authTokenExpiry = null;
    _authClientId = null;
  }

  // ---------------------------------------------------------------------------
  // TOTP + Client-Token Engine (Pure HTTP, <300ms, Self-Healing)
  // ---------------------------------------------------------------------------

  /// Pure function to compute Spotify Web Player 6-digit TOTP from cipher bytes.
  static String computeTotp(int serverTimeSec, List<int> cipherBytes) {
    final buf = StringBuffer();
    for (int i = 0; i < cipherBytes.length; i++) {
      buf.write(cipherBytes[i] ^ ((i % 33) + 9));
    }
    final secretBytes = utf8.encode(buf.toString());
    final counter = serverTimeSec ~/ 30;
    final msg = ByteData(8)..setInt64(0, counter, Endian.big);
    final digest = Hmac(sha1, secretBytes).convert(msg.buffer.asUint8List()).bytes;
    final offset = digest.last & 0x0F;
    final binary = ((digest[offset] & 0x7F) << 24) |
        ((digest[offset + 1] & 0xFF) << 16) |
        ((digest[offset + 2] & 0xFF) << 8) |
        (digest[offset + 3] & 0xFF);
    return (binary % 1000000).toString().padLeft(6, '0');
  }

  Future<int> _fetchServerTimeSec() async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://open.spotify.com/api/server-time',
        options: Options(headers: const {'User-Agent': _desktopUa}),
      );
      final st = res.data?['serverTime'];
      if (st is int && st > 0) return st;
    } catch (_) {}
    return DateTime.now().millisecondsSinceEpoch ~/ 1000;
  }

  Future<bool> _refreshLatestTotpSecret() async {
    if (_refreshedRemoteSecrets) return false;
    _refreshedRemoteSecrets = true;
    try {
      final res = await _dio.get<String>(
        'https://raw.githubusercontent.com/xyloflake/spot-secrets-go/main/secrets/secretDict.json',
        options: Options(
          responseType: ResponseType.plain,
          headers: const {'User-Agent': _desktopUa},
        ),
      );
      final raw = res.data;
      if (raw == null || raw.isEmpty) return false;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      int bestVer = _totpVer;
      List<int>? bestBytes;
      for (final entry in decoded.entries) {
        final v = int.tryParse(entry.key);
        if (v != null && v >= bestVer && entry.value is List) {
          bestVer = v;
          bestBytes = (entry.value as List).map((e) => (e as num).toInt()).toList();
        }
      }
      if (bestBytes != null && bestBytes.isNotEmpty) {
        _totpVer = bestVer;
        _totpCipherBytes = bestBytes;
        return true;
      }
    } catch (_) {}
    return false;
  }

  Future<({String token, int expiryMs, String clientId, bool isAnonymous})?>
      _requestTotpToken({String? spDc, bool allowSecretRetry = true}) async {
    try {
      final serverSec = await _fetchServerTimeSec();
      final totp = computeTotp(serverSec, _totpCipherBytes);

      final headers = <String, String>{
        'User-Agent': _desktopUa,
        'Accept': 'application/json',
        'Referer': 'https://open.spotify.com/',
        'Origin': 'https://open.spotify.com',
      };
      if (spDc != null && spDc.trim().isNotEmpty) {
        headers['Cookie'] = 'sp_dc=${spDc.trim()}';
      }

      final res = await _dio.get<Map<String, dynamic>>(
        'https://open.spotify.com/api/token',
        queryParameters: {
          'reason': 'init',
          'productType': 'web-player',
          'totp': totp,
          'totpServer': totp,
          'totpVer': _totpVer.toString(),
        },
        options: Options(headers: headers),
      );

      final data = res.data;
      final token = data?['accessToken'] as String?;
      final expiryMs = (data?['accessTokenExpirationTimestampMs'] as num?)?.toInt();
      final clientId = (data?['clientId'] as String?) ?? 'd8a5ed958d274c2e8ee717e6a4b0971d';
      final isAnon = data?['isAnonymous'] == true;

      if (token != null && token.length > 30) {
        return (
          token: token,
          expiryMs: expiryMs ??
              DateTime.now().add(const Duration(minutes: 45)).millisecondsSinceEpoch,
          clientId: clientId,
          isAnonymous: isAnon,
        );
      }
    } on DioException catch (e) {
      if (allowSecretRetry &&
          (e.response?.statusCode == 400 || e.response?.statusCode == 401)) {
        final updated = await _refreshLatestTotpSecret();
        if (updated) {
          return _requestTotpToken(spDc: spDc, allowSecretRetry: false);
        }
      }
    } catch (_) {}
    return null;
  }

  Future<String?> _ensureClientToken(String clientId) async {
    if (_hasValidClientToken) return _clientToken;
    try {
      final res = await _dio.post<Map<String, dynamic>>(
        'https://clienttoken.spotify.com/v1/clienttoken',
        data: {
          'client_data': {
            'client_version': '1.2.56.245.g94172b5e',
            'client_id': clientId,
            'js_sdk_data': {
              'device_brand': 'Apple',
              'device_model': 'unknown',
              'os': 'macos',
              'os_version': '10.15.7',
              'device_id': '00000000000000000000000000000000',
              'device_type': 'computer',
            },
          },
        },
        options: Options(
          headers: const {
            'User-Agent': _desktopUa,
            'Content-Type': 'application/json',
            'Accept': 'application/json',
          },
        ),
      );
      final granted = res.data?['granted_token'] as Map<String, dynamic>?;
      final tok = granted?['token'] as String?;
      final expiresSec = (granted?['expires_after_seconds'] as num?)?.toInt() ?? 3600;
      if (tok != null && tok.isNotEmpty) {
        _clientToken = tok;
        _clientTokenExpiry = DateTime.now().add(
          Duration(seconds: (expiresSec - 120).clamp(300, 7200)),
        );
        return tok;
      }
    } catch (_) {}
    return null;
  }

  /// Auto-discovers updated Pathfinder persistedQuery sha256 hashes from Spotify's
  /// live web-player JS bundles if Spotify rotates hashes in the future.
  Future<bool> _refreshPathfinderHashes() async {
    if (_refreshedRemoteHashes) return false;
    _refreshedRemoteHashes = true;
    try {
      final htmlRes = await _dio.get<String>(
        'https://open.spotify.com/',
        options: Options(
          responseType: ResponseType.plain,
          headers: const {'User-Agent': _desktopUa},
        ),
      );
      final html = htmlRes.data ?? '';
      final jsMatch = RegExp(
        r'https://open\.spotifycdn\.com/cdn/build/web-player/web-player\.[0-9a-f]+\.js',
      ).firstMatch(html);
      if (jsMatch == null) return false;

      final mainJsRes = await _dio.get<String>(
        jsMatch.group(0)!,
        options: Options(
          responseType: ResponseType.plain,
          headers: const {'User-Agent': _desktopUa},
        ),
      );
      final mainJs = mainJsRes.data ?? '';
      bool updated = false;

      final profMatch = RegExp(
        r'''["']profileAttributes["']\s*,\s*["']query["']\s*,\s*["']([0-9a-f]{64})["']''',
      ).firstMatch(mainJs);
      if (profMatch != null) {
        _profileAttributesHash = profMatch.group(1)!;
        updated = true;
      }

      final searchChunkMatch = RegExp(r'(\d+):"xpui-routes-search"').firstMatch(mainJs);
      if (searchChunkMatch != null) {
        final chunkId = searchChunkMatch.group(1)!;
        final hashMatch = RegExp(r'\b' + chunkId + r':"([0-9a-f]{8})"').firstMatch(mainJs);
        if (hashMatch != null) {
          final chunkUrl =
              'https://open.spotifycdn.com/cdn/build/web-player/xpui-routes-search.${hashMatch.group(1)!}.js';
          final chunkRes = await _dio.get<String>(
            chunkUrl,
            options: Options(
              responseType: ResponseType.plain,
              headers: const {'User-Agent': _desktopUa},
            ),
          );
          final cjs = chunkRes.data ?? '';
          final stMatch = RegExp(
            r'''["']searchTracks["']\s*,\s*["']query["']\s*,\s*["']([0-9a-f]{64})["']''',
          ).firstMatch(cjs);
          if (stMatch != null) {
            _searchTracksHash = stMatch.group(1)!;
            updated = true;
          }
        }
      }
      return updated;
    } catch (_) {
      return false;
    }
  }

  /// Obtains a valid Spotify Web Player session (authenticated if `spDc` is provided,
  /// otherwise anonymous so public catalog search works immediately with ZERO login).
  Future<({String token, String clientId, String? clientToken})?> _ensureWebSession({
    String? spDc,
    bool requireAuth = false,
  }) async {
    final cleanSpDc = spDc?.trim();
    if (cleanSpDc != null && cleanSpDc.isNotEmpty) {
      final tok = await refreshWebToken(cleanSpDc);
      if (tok != null) {
        final cid = _authClientId ?? 'd8a5ed958d274c2e8ee717e6a4b0971d';
        final ct = await _ensureClientToken(cid);
        return (token: tok, clientId: cid, clientToken: ct);
      }
      if (requireAuth) return null;
    } else if (requireAuth) {
      return null;
    }

    // Anonymous web player session (zero-login Spotify catalog search!)
    if (_hasValidAnonToken) {
      final cid = _anonClientId ?? 'd8a5ed958d274c2e8ee717e6a4b0971d';
      final ct = await _ensureClientToken(cid);
      return (token: _anonToken!, clientId: cid, clientToken: ct);
    }

    final anon = await _requestTotpToken();
    if (anon != null) {
      _anonToken = anon.token;
      _anonClientId = anon.clientId;
      _anonTokenExpiry = DateTime.fromMillisecondsSinceEpoch(anon.expiryMs)
          .subtract(const Duration(minutes: 2));
      final ct = await _ensureClientToken(anon.clientId);
      return (token: anon.token, clientId: anon.clientId, clientToken: ct);
    }
    return null;
  }

  Future<Map<String, dynamic>?> _pathfinderQuery({
    required String operationName,
    required String sha256Hash,
    required Map<String, dynamic> variables,
    required String token,
    String? clientToken,
    bool allowHashRetry = true,
  }) async {
    final headers = <String, String>{
      'Authorization': 'Bearer $token',
      'app-platform': 'WebPlayer',
      'User-Agent': _desktopUa,
      'Content-Type': 'application/json;charset=UTF-8',
      'Accept': 'application/json',
      'Origin': 'https://open.spotify.com',
      'Referer': 'https://open.spotify.com/',
    };
    if (clientToken != null && clientToken.isNotEmpty) {
      headers['client-token'] = clientToken;
    }

    try {
      final res = await _dio.post<Map<String, dynamic>>(
        'https://api-partner.spotify.com/pathfinder/v2/query',
        data: {
          'variables': variables,
          'operationName': operationName,
          'extensions': {
            'persistedQuery': {
              'version': 1,
              'sha256Hash': sha256Hash,
            },
          },
        },
        options: Options(headers: headers),
      );
      final data = res.data;
      final errors = data?['errors'] as List<dynamic>?;
      if (allowHashRetry &&
          errors != null &&
          errors.any((e) => e.toString().contains('PersistedQueryNotFound'))) {
        final refreshed = await _refreshPathfinderHashes();
        if (refreshed) {
          final nextHash = operationName == 'searchTracks'
              ? _searchTracksHash
              : _profileAttributesHash;
          return await _pathfinderQuery(
            operationName: operationName,
            sha256Hash: nextHash,
            variables: variables,
            token: token,
            clientToken: clientToken,
            allowHashRetry: false,
          );
        }
      }
      return data;
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Authentication & Profile Verification
  // ---------------------------------------------------------------------------

  /// Verifies that an access token works (prefers Pathfinder `profileAttributes`
  /// which avoids `api.spotify.com/v1/me` rate limits, then falls back to `v1/me`).
  Future<String?> fetchProfileDisplayName(String token) async {
    final cid = _authClientId ?? 'd8a5ed958d274c2e8ee717e6a4b0971d';
    final ct = await _ensureClientToken(cid);
    final pf = await _pathfinderQuery(
      operationName: 'profileAttributes',
      sha256Hash: _profileAttributesHash,
      variables: const {},
      token: token,
      clientToken: ct,
    );
    final profile = pf?['data']?['me']?['profile'] as Map<String, dynamic>?;
    final pfName = (profile?['name'] as String?) ?? (profile?['username'] as String?);
    if (pfName != null && pfName.isNotEmpty) return pfName;

    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.spotify.com/v1/me',
        options: Options(
          headers: {
            'Authorization': 'Bearer $token',
            'client-token': ?ct,
            'User-Agent': _desktopUa,
          },
        ),
      );
      return (res.data?['display_name'] as String?) ??
          (res.data?['id'] as String?);
    } catch (_) {
      return null;
    }
  }

  /// Exchanges an `sp_dc` cookie for an authenticated Spotify Web Player Bearer token.
  ///
  /// 2-tier strategy:
  /// 1. Pure HTTP TOTP exchange against `open.spotify.com/api/token` (<300ms, works everywhere).
  /// 2. Silent headless WebView with Desktop UA (never hits mobile app-download wall).
  Future<String?> refreshWebToken(String spDcCookie) async {
    if (hasValidToken) return _authToken;
    final cleanSpDc = spDcCookie.trim();
    if (cleanSpDc.isEmpty) return null;

    // Tier 1: Pure HTTP TOTP exchange (instant, works for both WebView login & manual paste)
    final totpRes = await _requestTotpToken(spDc: cleanSpDc);
    if (totpRes != null && !totpRes.isAnonymous) {
      setCapturedToken(
        totpRes.token,
        expiryMs: totpRes.expiryMs - 120000,
        clientId: totpRes.clientId,
      );
      return _authToken;
    }

    // Tier 2 (Mobile fallback): Headless WebView with Desktop UA
    final webViewToken = await _mintTokenViaHeadlessWebView(cleanSpDc);
    if (webViewToken != null) {
      return webViewToken;
    }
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
        var origSetHdr = XMLHttpRequest.prototype.setRequestHeader;
        if (origSetHdr) {
          XMLHttpRequest.prototype.setRequestHeader = function(name, value) {
            try {
              if (name && name.toLowerCase() === 'authorization' && value && value.indexOf('Bearer ') === 0) {
                emit(value.substring(7).trim(), Date.now() + 3300000);
              }
            } catch (e) {}
            return origSetHdr.apply(this, arguments);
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

      headless = HeadlessInAppWebView(
        initialSize: const Size(1280, 800),
        initialUrlRequest: URLRequest(url: WebUri('https://open.spotify.com/')),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          domStorageEnabled: true,
          thirdPartyCookiesEnabled: true,
          sharedCookiesEnabled: true,
          userAgent: _desktopUa,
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

  // ---------------------------------------------------------------------------
  // Catalog Search (Pathfinder v2 — Works With OR Without Login!)
  // ---------------------------------------------------------------------------

  /// Search Spotify catalog via Pathfinder v2 (`searchTracks`).
  /// Works even WITHOUT logging in (uses anonymous Web Player TOTP + client-token),
  /// and automatically upgrades to the authenticated session when `spDc` is present.
  Future<List<Track>> searchTracks(
    String query, {
    String? spDc,
    int limit = 15,
  }) async {
    final session = await _ensureWebSession(spDc: spDc);
    if (session == null) return [];

    // Primary: Pathfinder v2 GraphQL searchTracks (zero 429 rate-limit!)
    final pfData = await _pathfinderQuery(
      operationName: 'searchTracks',
      sha256Hash: _searchTracksHash,
      variables: {
        'searchTerm': query,
        'offset': 0,
        'limit': limit,
        'numberOfTopResults': 5,
        'includeAudiobooks': false,
        'includeArtistHasConcertsField': false,
        'includePreReleases': false,
        'includeAuthors': false,
      },
      token: session.token,
      clientToken: session.clientToken,
    );

    final parsed = parsePathfinderSearchTracks(pfData);
    if (parsed.isNotEmpty) return parsed;

    // Fallback: legacy Web API v1/search (in case Pathfinder schema ever changes)
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.spotify.com/v1/search',
        queryParameters: {'q': query, 'type': 'track', 'limit': limit},
        options: Options(
          headers: {
            'Authorization': 'Bearer ${session.token}',
            if (session.clientToken != null) 'client-token': session.clientToken!,
            'User-Agent': _desktopUa,
          },
        ),
      );
      final items = res.data?['tracks']?['items'] as List<dynamic>? ?? [];
      return items.map((e) => _parseApiTrack(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  /// Pure parser for Pathfinder v2 `searchTracks` JSON response.
  static List<Track> parsePathfinderSearchTracks(Map<String, dynamic>? root) {
    if (root == null) return [];
    final items = root['data']?['searchV2']?['tracksV2']?['items'] as List<dynamic>?;
    if (items == null || items.isEmpty) return [];

    final tracks = <Track>[];
    for (final raw in items) {
      if (raw is! Map<String, dynamic>) continue;
      final td = raw['item']?['data'] as Map<String, dynamic>?;
      if (td == null) continue;
      final id = (td['id'] as String?) ??
          ((td['uri'] as String?)?.split(':').last ?? '');
      final name = td['name'] as String?;
      if (id.isEmpty || name == null || name.isEmpty) continue;

      final artistItems = td['artists']?['items'] as List<dynamic>? ?? [];
      final artistNames = artistItems
          .map((a) => (a as Map<String, dynamic>)['profile']?['name'] as String? ?? '')
          .where((s) => s.isNotEmpty)
          .join(', ');

      final albumObj = td['albumOfTrack'] as Map<String, dynamic>?;
      final albumName = albumObj?['name'] as String?;
      final coverSources = albumObj?['coverArt']?['sources'] as List<dynamic>? ?? [];
      String? artwork;
      if (coverSources.isNotEmpty) {
        // Prefer 640px or 300px square cover over 64px thumbnail
        final sorted = List<Map<String, dynamic>>.from(
          coverSources.whereType<Map<String, dynamic>>(),
        )..sort(
            (a, b) => ((b['width'] as num?) ?? 0).compareTo((a['width'] as num?) ?? 0),
          );
        artwork = sorted.first['url'] as String?;
      }

      final durationMs = (td['duration']?['totalMilliseconds'] as num?)?.toInt() ?? 0;

      tracks.add(
        Track(
          id: 'sp:$id',
          title: name,
          artist: artistNames.isNotEmpty ? artistNames : 'Unknown Artist',
          album: albumName,
          artworkUrl: artwork,
          duration: Duration(milliseconds: durationMs),
          source: TrackSource.spotify,
          spotifyId: id,
        ),
      );
    }
    return tracks;
  }

  // ---------------------------------------------------------------------------
  // Personal Playlists & Public URL Imports
  // ---------------------------------------------------------------------------

  /// Fetches user's personal Spotify playlists (requires `sp_dc`).
  Future<List<UserPlaylist>> fetchUserPlaylists({required String spDc}) async {
    final session = await _ensureWebSession(spDc: spDc, requireAuth: true);
    if (session == null) return [];

    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.spotify.com/v1/me/playlists',
        queryParameters: {'limit': 30},
        options: Options(
          headers: {
            'Authorization': 'Bearer ${session.token}',
            if (session.clientToken != null) 'client-token': session.clientToken!,
            'User-Agent': _desktopUa,
          },
        ),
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
        final tracks = await _fetchPlaylistTracksApi(
          id,
          session.token,
          clientToken: session.clientToken,
        );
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
    String token, {
    String? clientToken,
  }) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.spotify.com/v1/playlists/$playlistId/tracks',
        queryParameters: {'limit': 50},
        options: Options(
          headers: {
            'Authorization': 'Bearer $token',
            'client-token': ?clientToken,
            'User-Agent': _desktopUa,
          },
        ),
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
    if (spDc != null && spDc.trim().isNotEmpty) {
      final session = await _ensureWebSession(spDc: spDc, requireAuth: true);
      if (session != null) {
        try {
          final res = await _dio.get<Map<String, dynamic>>(
            'https://api.spotify.com/v1/tracks/$trackId',
            options: Options(
              headers: {
                'Authorization': 'Bearer ${session.token}',
                if (session.clientToken != null) 'client-token': session.clientToken!,
                'User-Agent': _desktopUa,
              },
            ),
          );
          if (res.data != null) return _parseApiTrack(res.data!);
        } catch (_) {}
      }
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
    final images = entity['visualIdentity']?['image'] as List<dynamic>? ?? [];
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
    if (spDc != null && spDc.trim().isNotEmpty) {
      final session = await _ensureWebSession(spDc: spDc, requireAuth: true);
      if (session != null) {
        try {
          final res = await _dio.get<Map<String, dynamic>>(
            'https://api.spotify.com/v1/playlists/$playlistId',
            options: Options(
              headers: {
                'Authorization': 'Bearer ${session.token}',
                if (session.clientToken != null) 'client-token': session.clientToken!,
                'User-Agent': _desktopUa,
              },
            ),
          );
          final data = res.data;
          if (data != null) {
            final images = data['images'] as List<dynamic>? ?? [];
            final cover = images.isNotEmpty ? images.first['url'] as String? : null;
            final tracks = await _fetchPlaylistTracksApi(
              playlistId,
              session.token,
              clientToken: session.clientToken,
            );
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
        options: Options(headers: const {'User-Agent': _desktopUa}),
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

      if (targetSec > 0 && c.duration.inSeconds > 0) {
        final diff = (c.duration.inSeconds - targetSec).abs();
        s -= diff * 1.5;
      }

      for (final kw in unwanted) {
        if (cTitle.contains(kw) && !targetLower.contains(kw)) {
          s -= 40;
        }
      }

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
