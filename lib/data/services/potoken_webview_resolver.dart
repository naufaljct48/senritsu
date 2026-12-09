import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

class MintedPoToken {
  final String seedVideoId;
  final String poToken;
  final String? visitorData;
  final String userAgent;
  final String? directAudioUrl;
  final DateTime expiresAt;

  const MintedPoToken({
    required this.seedVideoId,
    required this.poToken,
    this.visitorData,
    required this.userAgent,
    this.directAudioUrl,
    required this.expiresAt,
  });

  bool get isValid => DateTime.now().isBefore(expiresAt);
}

/// Anonymous, zero-login BotGuard `PoToken` minter powered by an invisible
/// OS-native WebView (`WKWebView` on iOS, `WebView` on Android).
///
/// How it works:
/// 1. Loads `m.youtube.com/watch?v=<videoId>` silently (muted, no Google login).
/// 2. Injects an `AT_DOCUMENT_START` JS hook on `fetch` & `XMLHttpRequest`.
/// 3. Captures the genuine BotGuard-signed `poToken` + `visitorData` from
///    YouTube's own `/youtubei/v1/player` call or `googlevideo.com` `&pot=` param,
///    plus any clean non-UMP audio URL.
/// 4. Caches the minted `poToken` for 3 hours and immediately disposes the
///    WebView so zero extra RAM/battery is consumed during playback.
class PoTokenWebViewResolver {
  MintedPoToken? _cachedSession;
  Completer<MintedPoToken?>? _inFlight;

  bool get hasValidToken => _cachedSession != null && _cachedSession!.isValid;
  MintedPoToken? get currentToken => hasValidToken ? _cachedSession : null;

  void invalidate() {
    _cachedSession = null;
  }

  /// Ensures we have a fresh anonymous BotGuard `poToken` (cached 3 hours).
  Future<MintedPoToken?> ensurePoToken({
    required String seedVideoId,
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh && hasValidToken) {
      return _cachedSession;
    }
    if (_inFlight != null) {
      return _inFlight!.future;
    }

    // Only run WebView on mobile platforms (Android / iOS)
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return null;
    }

    final completer = Completer<MintedPoToken?>();
    _inFlight = completer;

    HeadlessInAppWebView? headless;
    Timer? timeoutTimer;

    String? capturedPot;
    String? capturedVd;
    String? capturedAudioUrl;
    String capturedUa =
        'Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1';

    void finish(MintedPoToken? result) {
      if (completer.isCompleted) return;
      timeoutTimer?.cancel();
      if (result != null) {
        _cachedSession = result;
      }
      completer.complete(result);
      _inFlight = null;
      // Cleanly dispose headless WebView after handing off the token
      Future<void>.microtask(() async {
        try {
          await headless?.webViewController?.loadUrl(
            urlRequest: URLRequest(url: WebUri('about:blank')),
          );
          await headless?.dispose();
        } catch (_) {}
      });
    }

    const hookScript = r'''
      (function() {
        if (window.__senritsuHooked) return;
        window.__senritsuHooked = true;

        function emit(payload) {
          try {
            if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
              window.flutter_inappwebview.callHandler('senritsuPot', JSON.stringify(payload));
            }
          } catch (e) {}
        }

        function inspectUrl(rawUrl) {
          try {
            if (!rawUrl || typeof rawUrl !== 'string') return;
            if (rawUrl.indexOf('googlevideo.com/videoplayback') !== -1) {
              var u = new URL(rawUrl, location.href);
              var pot = u.searchParams.get('pot');
              var mime = u.searchParams.get('mime') || '';
              var ump = u.searchParams.get('ump');
              var isAd = !!document.querySelector('.ad-showing');
              var isCleanAudio = mime.indexOf('audio') !== -1 && ump !== '1' && !isAd;
              if (pot || isCleanAudio) {
                emit({
                  type: 'googlevideo',
                  pot: pot,
                  audioUrl: isCleanAudio ? rawUrl : null,
                  ua: navigator.userAgent
                });
              }
            }
          } catch (e) {}
        }

        function inspectPlayerBody(rawUrl, body) {
          try {
            if (!rawUrl || rawUrl.indexOf('/youtubei/v1/player') === -1) return;
            if (typeof body !== 'string') return;
            var obj = JSON.parse(body);
            var pot = obj && obj.serviceIntegrityDimensions && obj.serviceIntegrityDimensions.poToken;
            var vd = obj && obj.context && obj.context.client && obj.context.client.visitorData;
            if (pot || vd) {
              emit({
                type: 'player_req',
                pot: pot || null,
                visitorData: vd || null,
                ua: navigator.userAgent
              });
            }
          } catch (e) {}
        }

        var origFetch = window.fetch;
        if (origFetch) {
          window.fetch = function(input, init) {
            try {
              var urlStr = (typeof input === 'string') ? input : (input && input.url);
              inspectUrl(urlStr);
              if (init && init.body) inspectPlayerBody(urlStr, init.body);
            } catch (e) {}
            return origFetch.apply(this, arguments);
          };
        }

        var origOpen = XMLHttpRequest.prototype.open;
        var origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function(method, url) {
          this.__sUrl = url;
          inspectUrl(url);
          return origOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function(body) {
          inspectPlayerBody(this.__sUrl, body);
          return origSend.apply(this, arguments);
        };

        // Keep any video muted & nudge autoplay so BotGuard mints poToken quickly
        setInterval(function() {
          try {
            var v = document.querySelector('video');
            if (v) {
              v.muted = true;
              v.volume = 0;
              if (v.paused) v.play().catch(function(){});
            }
            if (window.ytcfg && window.ytcfg.get) {
              var vd = window.ytcfg.get('VISITOR_DATA');
              if (vd) emit({ type: 'ytcfg', visitorData: vd, ua: navigator.userAgent });
            }
          } catch (e) {}
        }, 600);
      })();
    ''';

    try {
      headless = HeadlessInAppWebView(
        initialSize: const Size(2, 2),
        initialUrlRequest: URLRequest(
          url: WebUri('https://m.youtube.com/watch?v=$seedVideoId'),
        ),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          domStorageEnabled: true,
          databaseEnabled: true,
          mediaPlaybackRequiresUserGesture: false,
          allowsInlineMediaPlayback: true,
          cacheEnabled: true,
          incognito: true, // Strictly anonymous — never shares or stores Google logins
          userAgent: capturedUa,
        ),
        initialUserScripts: UnmodifiableListView<UserScript>([
          UserScript(
            source: hookScript,
            injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          ),
        ]),
        onWebViewCreated: (controller) {
          controller.addJavaScriptHandler(
            handlerName: 'senritsuPot',
            callback: (args) {
              if (args.isEmpty || completer.isCompleted) return;
              try {
                final data = jsonDecode(args.first.toString()) as Map<String, dynamic>;
                final ua = data['ua'] as String?;
                if (ua != null && ua.isNotEmpty) capturedUa = ua;

                final vd = data['visitorData'] as String?;
                if (vd != null && vd.isNotEmpty) capturedVd = vd;

                final pot = data['pot'] as String?;
                if (pot != null && pot.length > 20) capturedPot = pot;

                final audioUrl = data['audioUrl'] as String?;
                if (audioUrl != null && audioUrl.isNotEmpty) {
                  capturedAudioUrl = _cleanStreamUrl(audioUrl);
                }

                if (capturedPot != null) {
                  finish(
                    MintedPoToken(
                      seedVideoId: seedVideoId,
                      poToken: capturedPot!,
                      visitorData: capturedVd,
                      userAgent: capturedUa,
                      directAudioUrl: capturedAudioUrl,
                      expiresAt: DateTime.now().add(const Duration(hours: 3)),
                    ),
                  );
                }
              } catch (_) {}
            },
          );
        },
        shouldInterceptRequest: (controller, request) async {
          final url = request.url.toString();
          if (url.contains('googlevideo.com/videoplayback') && !completer.isCompleted) {
            final uri = Uri.tryParse(url);
            final pot = uri?.queryParameters['pot'];
            final mime = uri?.queryParameters['mime'] ?? '';
            final ump = uri?.queryParameters['ump'];
            if (pot != null && pot.length > 20) {
              capturedPot = pot;
              if (mime.contains('audio') && ump != '1') {
                capturedAudioUrl = _cleanStreamUrl(url);
              }
              finish(
                MintedPoToken(
                  seedVideoId: seedVideoId,
                  poToken: capturedPot!,
                  visitorData: capturedVd,
                  userAgent: capturedUa,
                  directAudioUrl: capturedAudioUrl,
                  expiresAt: DateTime.now().add(const Duration(hours: 3)),
                ),
              );
            }
          }
          return null;
        },
      );

      timeoutTimer = Timer(const Duration(seconds: 12), () {
        if (capturedPot != null) {
          finish(
            MintedPoToken(
              seedVideoId: seedVideoId,
              poToken: capturedPot!,
              visitorData: capturedVd,
              userAgent: capturedUa,
              directAudioUrl: capturedAudioUrl,
              expiresAt: DateTime.now().add(const Duration(hours: 3)),
            ),
          );
        } else {
          finish(null);
        }
      });

      await headless.run();
      return await completer.future;
    } catch (_) {
      finish(null);
      return null;
    }
  }

  /// Strips transient WebView playback range/buffer params so our LocalStreamProxy
  /// can download the complete track cleanly from byte 0 to EOF.
  static String _cleanStreamUrl(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null) return raw;
    final params = Map<String, String>.from(uri.queryParameters)
      ..remove('range')
      ..remove('rn')
      ..remove('rbuf');
    return uri.replace(queryParameters: params).toString();
  }
}
