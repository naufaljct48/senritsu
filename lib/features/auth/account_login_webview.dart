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

  const AccountLoginResult({
    this.cookieHeader,
    this.visitorData,
    this.spDc,
  });
}

/// Clean in-app browser login screen for YouTube Music (Google) & Spotify.
/// Captures authenticated session cookies (`SAPISID` / `sp_dc`) directly on device
/// with zero third-party backend servers.
class AccountLoginWebView extends StatefulWidget {
  final AccountLoginMode mode;

  const AccountLoginWebView({super.key, required this.mode});

  static Future<AccountLoginResult?> open(
    BuildContext context, {
    required AccountLoginMode mode,
  }) {
    return Navigator.of(context).push<AccountLoginResult>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => AccountLoginWebView(mode: mode),
      ),
    );
  }

  @override
  State<AccountLoginWebView> createState() => _AccountLoginWebViewState();
}

class _AccountLoginWebViewState extends State<AccountLoginWebView> {
  InAppWebViewController? _controller;
  double _progress = 0;
  bool _captured = false;
  bool _checking = false;
  String _statusHint = '';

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

  @override
  void initState() {
    super.initState();
    _statusHint = widget.mode == AccountLoginMode.googleYtMusic
        ? 'Login dengan akun Google lo — otomatis kembali setelah masuk YT Music'
        : 'Login dengan akun Spotify lo — cookie sp_dc otomatis diambil';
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
        // Spotify: inspect open.spotify.com + spotify.com cookies for HttpOnly `sp_dc`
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

        if (spDc != null) {
          _captured = true;
          HapticFeedback.mediumImpact();
          if (mounted) {
            Navigator.of(context).pop(AccountLoginResult(spDc: spDc));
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
                  : 'Cookie sp_dc belum terdeteksi — selesaikan login sampai halaman Open Spotify terbuka.',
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
      _tryCaptureSession();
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
              style: AppTheme.displayFont(fontSize: 16.5, color: c.inkPrimary),
            ),
            Text(
              _statusHint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.bodyFont(fontSize: 10.5, color: c.inkMuted),
            ),
          ],
        ),
        actions: [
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
      body: Column(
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
              onWebViewCreated: (controller) {
                _controller = controller;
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
