import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import '../../core/theme/app_theme.dart';
import '../../data/services/innertube_service.dart';

enum AccountLoginMode {
  googleYtMusic,
  spotify,
}

class AccountLoginResult {
  final String? cookieHeader;
  final String? visitorData;
  final String? spDc;
  final String? spotifyAccessToken;
  final int? spotifyTokenExpiryMs;

  const AccountLoginResult({
    this.cookieHeader,
    this.visitorData,
    this.spDc,
    this.spotifyAccessToken,
    this.spotifyTokenExpiryMs,
  });
}

/// Clean in-app browser login screen for YouTube Music (Google) & Spotify.
/// - Supports `clearSessionFirst: true` for clean account switching (no auto-redirect loop!).
/// - For Spotify, intercepts BOTH `sp_dc` cookie AND the genuine `Bearer` web access token
///   minted by Spotify's own web player JS (immune to `/get_access_token` TOTP blocks).
class AccountLoginWebView extends StatefulWidget {
  final AccountLoginMode mode;
  final bool clearSessionFirst;

  const AccountLoginWebView({
    super.key,
    required this.mode,
    this.clearSessionFirst = false,
  });

  static Future<AccountLoginResult?> open(
    BuildContext context, {
    required AccountLoginMode mode,
    bool clearSessionFirst = false,
  }) {
    return Navigator.of(context).push<AccountLoginResult>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => AccountLoginWebView(
          mode: mode,
          clearSessionFirst: clearSessionFirst,
        ),
      ),
    );
  }

  @override
  State<AccountLoginWebView> createState() => _AccountLoginWebViewState();
}

class _AccountLoginWebViewState extends State<AccountLoginWebView> {
  InAppWebViewController? _controller;
  double _progress = 0;
  bool _ready = false;
  bool _captured = false;
  bool _checking = false;
  String? _capturedSpotifyToken;
  int? _capturedSpotifyExpiryMs;

  String get _initialUrl => switch (widget.mode) {
        AccountLoginMode.googleYtMusic =>
          'https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&passive=true&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26next%3Dhttps%253A%252F%252Fmusic.youtube.com%252F',
        AccountLoginMode.spotify =>
          'https://accounts.spotify.com/en/login?continue=https%3A%2F%2Fopen.spotify.com%2F',
      };

  String get _title => switch (widget.mode) {
        AccountLoginMode.googleYtMusic => 'Login Google / YT Music',
        AccountLoginMode.spotify => 'Login Spotify',
      };

  String get _statusHint => switch (widget.mode) {
        AccountLoginMode.googleYtMusic =>
          'Login akun Google — otomatis kembali setelah masuk YT Music',
        AccountLoginMode.spotify =>
          'Login akun Spotify — token & sp_dc otomatis terverifikasi',
      };

  /// Clean modern Safari / Chrome mobile UA (never includes Android `; wv)` so
  /// Google Sign-In never blocks with `403 disallowed_useragent`).
  String get _cleanUserAgent {
    if (Platform.isIOS) {
      return 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) '
          'AppleWebKit/605.1.15 (KHTML, like Gecko) '
          'Version/18.3 Mobile/15E148 Safari/604.1';
    }
    return 'Mozilla/5.0 (Linux; Android 14; Pixel 8) '
        'AppleWebKit/537.36 (KHTML, like Gecko) '
        'Chrome/131.0.0.0 Mobile Safari/537.36';
  }

  /// Injects a lightweight hook on Spotify pages to capture the live `Bearer` access token
  /// minted by Spotify's own web player JS (bypasses TOTP restrictions cleanly).
  static const String _spotifyHookScript = r'''
    (function() {
      if (window.__senritsuSpHooked) return;
      window.__senritsuSpHooked = true;

      function emitToken(token, expiryMs) {
        try {
          if (!token || token.length < 30) return;
          if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
            window.flutter_inappwebview.callHandler(
              'senritsuSpotifyToken',
              JSON.stringify({ token: token, expiryMs: expiryMs || (Date.now() + 3300000) })
            );
          }
        } catch (e) {}
      }

      var origFetch = window.fetch;
      if (origFetch) {
        window.fetch = function(input, init) {
          try {
            var urlStr = (typeof input === 'string') ? input : (input && input.url) || '';
            // 1. Inspect outgoing Authorization: Bearer headers to Spotify APIs
            if (urlStr.indexOf('spotify.com') !== -1 && init && init.headers) {
              var auth = null;
              if (typeof init.headers.get === 'function') {
                auth = init.headers.get('authorization') || init.headers.get('Authorization');
              } else {
                auth = init.headers['authorization'] || init.headers['Authorization'];
              }
              if (auth && auth.indexOf('Bearer ') === 0) {
                emitToken(auth.substring(7).trim(), Date.now() + 3300000);
              }
            }
          } catch (e) {}

          var p = origFetch.apply(this, arguments);
          try {
            var reqUrl = (typeof input === 'string') ? input : (input && input.url) || '';
            if (reqUrl.indexOf('/api/token') !== -1 || reqUrl.indexOf('/get_access_token') !== -1) {
              p.then(function(resp) {
                try {
                  resp.clone().json().then(function(data) {
                    if (data && data.accessToken && !data.isAnonymous) {
                      emitToken(data.accessToken, data.accessTokenExpirationTimestampMs);
                    }
                  }).catch(function(){});
                } catch (e) {}
              }).catch(function(){});
            }
          } catch (e) {}
          return p;
        };
      }
    })();
  ''';

  @override
  void initState() {
    super.initState();
    _prepareWebView();
  }

  Future<void> _prepareWebView() async {
    if (widget.clearSessionFirst) {
      await _clearDomainCookies();
    }
    if (mounted) {
      setState(() => _ready = true);
    }
  }

  Future<void> _clearDomainCookies() async {
    final cm = CookieManager.instance();
    try {
      if (widget.mode == AccountLoginMode.spotify) {
        await cm.deleteCookies(url: WebUri('https://open.spotify.com'));
        await cm.deleteCookies(url: WebUri('https://accounts.spotify.com'));
        await cm.deleteCookies(url: WebUri('https://spotify.com'));
      } else {
        await cm.deleteCookies(url: WebUri('https://music.youtube.com'));
        await cm.deleteCookies(url: WebUri('https://www.youtube.com'));
        await cm.deleteCookies(url: WebUri('https://accounts.google.com'));
        await cm.deleteCookies(url: WebUri('https://google.com'));
      }
      // On iOS WKHTTPCookieStore, domain-scoped delete sometimes leaves parent cookies
      await cm.deleteAllCookies();
    } catch (_) {}
  }

  Future<void> _resetAndReloadLogin() async {
    HapticFeedback.lightImpact();
    _captured = false;
    _capturedSpotifyToken = null;
    _capturedSpotifyExpiryMs = null;
    await _clearDomainCookies();
    await _controller?.loadUrl(urlRequest: URLRequest(url: WebUri(_initialUrl)));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Session dibersihkan — silakan login dengan akun baru.'),
        ),
      );
    }
  }

  Future<void> _tryCaptureSession({bool manual = false}) async {
    if (_captured || _checking) return;
    _checking = true;
    try {
      final cm = CookieManager.instance();

      if (widget.mode == AccountLoginMode.googleYtMusic) {
        final cookiesMusic = await cm.getCookies(
          url: WebUri('https://music.youtube.com'),
        );
        final cookiesYt = await cm.getCookies(
          url: WebUri('https://www.youtube.com'),
        );

        final merged = <String, String>{};
        for (final ck in [...cookiesYt, ...cookiesMusic]) {
          final v = ck.value?.toString() ?? '';
          if (ck.name.isNotEmpty && v.isNotEmpty) {
            merged[ck.name] = v;
          }
        }

        final header =
            merged.entries.map((e) => '${e.key}=${e.value}').join('; ');
        final sapisid = InnerTubeService.extractSapisid(header);

        if (sapisid != null && sapisid.isNotEmpty) {
          String? visitorData;
          try {
            final vd = await _controller?.evaluateJavascript(
              source:
                  "window.ytcfg && window.ytcfg.get ? window.ytcfg.get('VISITOR_DATA') : ''",
            );
            if (vd is String && vd.isNotEmpty && vd != 'null') {
              visitorData = vd;
            }
          } catch (_) {}

          _captured = true;
          HapticFeedback.mediumImpact();
          if (mounted) {
            Navigator.of(context).pop(
              AccountLoginResult(
                cookieHeader: header,
                visitorData: visitorData,
              ),
            );
          }
          return;
        }
      } else {
        // Spotify: grab HttpOnly `sp_dc` cookie AND wait briefly for live Bearer token if on open.spotify.com
        final cookiesOpen = await cm.getCookies(
          url: WebUri('https://open.spotify.com'),
        );
        final cookiesRoot = await cm.getCookies(
          url: WebUri('https://spotify.com'),
        );
        String? spDc;
        for (final ck in [...cookiesOpen, ...cookiesRoot]) {
          if (ck.name == 'sp_dc') {
            final v = ck.value?.toString().trim() ?? '';
            if (v.isNotEmpty) {
              spDc = v;
              break;
            }
          }
        }

        // Also check DOM <script id="session"> as bonus token source
        if (_capturedSpotifyToken == null && _controller != null) {
          try {
            final raw = await _controller!.evaluateJavascript(
              source: '''
                (function() {
                  var el = document.getElementById('session');
                  return el ? el.textContent : '';
                })()
              ''',
            );
            if (raw is String && raw.trim().startsWith('{')) {
              final obj = jsonDecode(raw) as Map<String, dynamic>;
              final t = obj['accessToken'] as String?;
              final anon = obj['isAnonymous'] == true;
              if (t != null && t.length > 30 && !anon) {
                _capturedSpotifyToken = t;
                _capturedSpotifyExpiryMs =
                    obj['accessTokenExpirationTimestampMs'] as int?;
              }
            }
          } catch (_) {}
        }

        // Finish automatically once we have sp_dc (TOTP exchange verifies it in <300ms,
        // and any captured WebView Bearer token is passed along as an instant bonus!)
        if (spDc != null) {
          _captured = true;
          HapticFeedback.mediumImpact();
          if (mounted) {
            Navigator.of(context).pop(
              AccountLoginResult(
                spDc: spDc,
                spotifyAccessToken: _capturedSpotifyToken,
                spotifyTokenExpiryMs: _capturedSpotifyExpiryMs,
              ),
            );
          }
          return;
        }
      }

      if (manual && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.mode == AccountLoginMode.googleYtMusic
                  ? 'Session Google belum terdeteksi — selesaikan login sampai halaman YT Music terbuka.'
                  : 'Session Spotify belum terdeteksi — selesaikan login sampai Open Spotify terbuka.',
            ),
          ),
        );
      }
    } finally {
      _checking = false;
    }
  }

  void _handleUrlChanged(String url) {
    if (_captured) return;
    if (widget.mode == AccountLoginMode.googleYtMusic &&
        url.contains('music.youtube.com')) {
      _tryCaptureSession();
    } else if (widget.mode == AccountLoginMode.spotify &&
        url.contains('open.spotify.com')) {
      // Give Spotify web player 1.5s to mint its own Bearer token via JS
      Future.delayed(const Duration(milliseconds: 1500), () {
        if (mounted && !_captured) _tryCaptureSession();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;

    return Scaffold(
      backgroundColor: c.baseBg,
      appBar: AppBar(
        leading: IconButton(
          icon: Icon(Icons.close_rounded, color: c.inkPrimary),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _title,
              style: AppTheme.displayFont(fontSize: 15.5, color: c.inkPrimary),
            ),
            Text(
              _statusHint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.bodyFont(fontSize: 10, color: c.inkMuted),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Ganti Akun (Clear Session)',
            icon: Icon(Icons.restart_alt_rounded, color: c.inkSecondary),
            onPressed: _resetAndReloadLogin,
          ),
          TextButton(
            onPressed: () => _tryCaptureSession(manual: true),
            child: Text(
              'Selesai',
              style: AppTheme.bodyFont(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: c.accentPrimary,
              ),
            ),
          ),
        ],
      ),
      body: !_ready
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : Column(
              children: [
                if (_progress > 0 && _progress < 1)
                  LinearProgressIndicator(
                    value: _progress,
                    minHeight: 2.5,
                    backgroundColor: Colors.transparent,
                    valueColor: AlwaysStoppedAnimation<Color>(c.accentPrimary),
                  ),
                Expanded(
                  child: InAppWebView(
                    initialUrlRequest: URLRequest(url: WebUri(_initialUrl)),
                    initialSettings: InAppWebViewSettings(
                      javaScriptEnabled: true,
                      domStorageEnabled: true,
                      thirdPartyCookiesEnabled: true,
                      sharedCookiesEnabled: true,
                      userAgent: _cleanUserAgent,
                      applicationNameForUserAgent: '',
                    ),
                    initialUserScripts: widget.mode == AccountLoginMode.spotify
                        ? UnmodifiableListView<UserScript>([
                            UserScript(
                              source: _spotifyHookScript,
                              injectionTime:
                                  UserScriptInjectionTime.AT_DOCUMENT_START,
                            ),
                          ])
                        : null,
                    onWebViewCreated: (controller) {
                      _controller = controller;
                      if (widget.mode == AccountLoginMode.spotify) {
                        controller.addJavaScriptHandler(
                          handlerName: 'senritsuSpotifyToken',
                          callback: (args) {
                            if (args.isEmpty || _captured) return;
                            try {
                              final data = jsonDecode(args.first.toString())
                                  as Map<String, dynamic>;
                              final tok = data['token'] as String?;
                              final exp = data['expiryMs'] as int?;
                              if (tok != null && tok.length > 30) {
                                _capturedSpotifyToken = tok;
                                _capturedSpotifyExpiryMs = exp;
                                _tryCaptureSession();
                              }
                            } catch (_) {}
                          },
                        );
                      }
                    },
                    onProgressChanged: (_, progress) {
                      if (mounted) setState(() => _progress = progress / 100.0);
                    },
                    onUpdateVisitedHistory: (_, url, _) {
                      if (url != null) _handleUrlChanged(url.toString());
                    },
                    onLoadStop: (_, url) {
                      if (url != null) _handleUrlChanged(url.toString());
                    },
                  ),
                ),
              ],
            ),
    );
  }
}
