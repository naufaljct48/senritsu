import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/data/models/playlist.dart';
import 'package:senritsu/data/models/theme_settings.dart';
import 'package:senritsu/data/models/track.dart';
import 'package:senritsu/data/services/innertube_service.dart';
import 'package:senritsu/data/services/local_stream_proxy.dart';
import 'package:senritsu/data/services/lyrics_service.dart';
import 'package:senritsu/data/services/romanizer_service.dart';
import 'package:senritsu/data/services/spotify_service.dart';
import 'package:senritsu/state/player_controller.dart';

void main() {
  group('LyricsService', () {
    test('parses standard synced LRC timestamps and skips malformed lines', () {
      final service = LyricsService();
      final parsed = service.parseLrc(
        '[00:12.34]First line\n[01:05.5]Second line\nInvalid line\n[02:00.000]Third',
      );
      expect(parsed.length, 3);
      expect(parsed[0].timestamp, const Duration(seconds: 12, milliseconds: 340));
      expect(parsed[0].text, 'First line');
      expect(parsed[1].timestamp, const Duration(minutes: 1, seconds: 5, milliseconds: 500));
      expect(parsed[2].timestamp, const Duration(minutes: 2));
    });
  });

  group('SpotifyService', () {
    test('parses public track and playlist URLs including localized intl paths', () {
      final track = SpotifyService.parseSpotifyUrl(
        'https://open.spotify.com/intl-id/track/4cOdK2wGLETKBW3PvgPWqT?si=abc',
      );
      expect(track?.type, 'track');
      expect(track?.id, '4cOdK2wGLETKBW3PvgPWqT');

      final playlist = SpotifyService.parseSpotifyUrl(
        'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
      );
      expect(playlist?.type, 'playlist');
      expect(playlist?.id, '37i9dQZF1DXcBWIGoYBM5M');

      expect(SpotifyService.parseSpotifyUrl('not a spotify link'), isNull);
    });

    test('extracts __NEXT_DATA__ entity JSON from Spotify embed HTML', () {
      const html = '''
        <html><body>
        <script id="__NEXT_DATA__" type="application/json">
          {"props":{"pageProps":{"state":{"data":{"entity":{"name":"Ghibli Rain","duration":185000}}}}}}
        </script>
        </body></html>
      ''';
      final entity = SpotifyService.extractNextDataEntity(html);
      expect(entity, isNotNull);
      expect(entity!['name'], 'Ghibli Rain');
      expect(entity['duration'], 185000);
    });

    test('pickBestMatch prefers studio version over live/remix with closer duration', () {
      const target = Track(
        id: 'sp:1',
        title: 'One Summer Day',
        artist: 'Joe Hisaishi',
        duration: Duration(minutes: 3, seconds: 10),
        source: TrackSource.spotify,
      );
      final candidates = [
        const Track(
          id: 'yt:live',
          title: 'One Summer Day (Live in Budokan)',
          artist: 'Joe Hisaishi',
          duration: Duration(minutes: 4, seconds: 20),
          source: TrackSource.youtubeMusic,
          videoId: 'live123',
        ),
        const Track(
          id: 'yt:studio',
          title: 'One Summer Day',
          artist: 'Joe Hisaishi',
          duration: Duration(minutes: 3, seconds: 11),
          source: TrackSource.youtubeMusic,
          videoId: 'studio456',
        ),
        const Track(
          id: 'yt:spedup',
          title: 'One Summer Day (Sped Up Remix)',
          artist: 'LoFi Fan',
          duration: Duration(minutes: 2, seconds: 30),
          source: TrackSource.youtubeMusic,
          videoId: 'sped789',
        ),
      ];
      final best = SpotifyService.pickBestMatch(target, candidates);
      expect(best.videoId, 'studio456');
    });

    test('computeTotp produces deterministic 6-digit code', () {
      const cipher = [
        44, 55, 47, 42, 70, 40, 34, 114, 76, 74, 50, 111, 120,
        97, 75, 76, 94, 102, 43, 69, 49, 120, 118, 80, 64, 78,
      ];
      final code = SpotifyService.computeTotp(1796834400, cipher);
      expect(code.length, 6);
      expect(int.tryParse(code), isNotNull);
      expect(SpotifyService.computeTotp(1796834405, cipher), code);
    });

    test('parsePathfinderSearchTracks extracts tracks with best artwork', () {
      final sample = {
        'data': {
          'searchV2': {
            'tracksV2': {
              'items': [
                {
                  'item': {
                    'data': {
                      'id': '7ovUcF5uHTBRzUpB6ZOmvt',
                      'name': 'アイドル',
                      'artists': {
                        'items': [
                          {
                            'profile': {'name': 'YOASOBI'}
                          }
                        ]
                      },
                      'albumOfTrack': {
                        'name': 'THE BOOK 3',
                        'coverArt': {
                          'sources': [
                            {'url': 'https://img/64.jpg', 'width': 64},
                            {'url': 'https://img/640.jpg', 'width': 640},
                          ]
                        }
                      },
                      'duration': {'totalMilliseconds': 213233},
                    }
                  }
                }
              ]
            }
          }
        }
      };
      final tracks = SpotifyService.parsePathfinderSearchTracks(sample);
      expect(tracks.length, 1);
      expect(tracks.first.id, 'sp:7ovUcF5uHTBRzUpB6ZOmvt');
      expect(tracks.first.title, 'アイドル');
      expect(tracks.first.artist, 'YOASOBI');
      expect(tracks.first.album, 'THE BOOK 3');
      expect(tracks.first.artworkUrl, 'https://img/640.jpg');
      expect(tracks.first.duration, const Duration(milliseconds: 213233));
    });
  });

  group('InnerTubeService', () {
    test('parses mm:ss and hh:mm:ss durations', () {
      expect(
        InnerTubeService.parseDurationText('3:42'),
        const Duration(minutes: 3, seconds: 42),
      );
      expect(
        InnerTubeService.parseDurationText('1:02:05'),
        const Duration(hours: 1, minutes: 2, seconds: 5),
      );
      expect(InnerTubeService.parseDurationText('invalid'), Duration.zero);
    });

    test('extracts SAPISID and generates deterministic SAPISIDHASH header', () {
      const cookie = 'HSID=abc; SAPISID=test_sapi_123/xyz; SID=def';
      final sapi = InnerTubeService.extractSapisid(cookie);
      expect(sapi, 'test_sapi_123/xyz');
      final hash = InnerTubeService.buildSapisidHash(
        sapi!,
        timestampSec: 1700000000,
      );
      expect(hash, startsWith('SAPISIDHASH 1700000000_'));
      expect(hash.length, 'SAPISIDHASH 1700000000_'.length + 40);
    });
  });

  group('Models JSON serialization', () {
    test('ThemeSettings round-trips cleanly', () {
      const original = ThemeSettings(
        themeMode: ThemeMode.light,
        palette: AppPalette.matchaPastel,
        backgroundStyle: BackgroundStyle.matchaRain,
        customPhotoPath: '/var/mobile/photo.jpg',
        backgroundBlur: 22.5,
        backgroundDim: 0.42,
        autoQueueEnabled: false,
        maxStreamCacheMb: 1024,
        showRomanized: false,
      );
      final restored = ThemeSettings.fromJson(original.toJson());
      expect(restored.themeMode, ThemeMode.light);
      expect(restored.palette, AppPalette.matchaPastel);
      expect(restored.backgroundStyle, BackgroundStyle.matchaRain);
      expect(restored.customPhotoPath, '/var/mobile/photo.jpg');
      expect(restored.backgroundBlur, 22.5);
      expect(restored.backgroundDim, 0.42);
      expect(restored.autoQueueEnabled, false);
      expect(restored.maxStreamCacheMb, 1024);
      expect(restored.showRomanized, false);
    });

    test('UserPlaylist round-trips tracks and metadata', () {
      final pl = UserPlaylist(
        id: 'local:1',
        name: 'Midnight Study',
        originSource: TrackSource.spotify,
        tracks: const [
          Track(
            id: 'sp:abc',
            title: 'Path of the Wind',
            artist: 'Joe Hisaishi',
            duration: Duration(minutes: 3, seconds: 16),
            source: TrackSource.spotify,
            spotifyId: 'abc',
            videoId: 'yt_xyz',
          ),
        ],
      );
      final restored = UserPlaylist.fromJson(pl.toJson());
      expect(restored.name, 'Midnight Study');
      expect(restored.originSource, TrackSource.spotify);
      expect(restored.tracks.length, 1);
      expect(restored.tracks.first.videoId, 'yt_xyz');
    });
  });

  group('RomanizerService', () {
    test('converts pure Hiragana, Katakana, and Korean Hangul offline', () {
      expect(RomanizerService.kanaToRomaji('アイドル'), 'Aidoru');
      expect(RomanizerService.kanaToRomaji('たぶん'), 'Tabun');
      expect(RomanizerService.kanaToRomaji('アンコール'), 'Ankōru');
      expect(RomanizerService.kanaToRomaji('ハルカ'), 'Haruka');
      expect(RomanizerService.kanaToRomaji('きゃりー'), 'Kyarī');
      expect(RomanizerService.hangulToRomanized('봄날'), 'Bomnal');
      expect(RomanizerService.hangulToRomanized('사랑해'), 'Saranghae');
    });

    test('detects JP, KR, and CN scripts and artist hints accurately', () {
      expect(RomanizerService.needsRomanization('Hello World'), false);
      expect(RomanizerService.needsRomanization('夜に駆ける'), true);
      expect(RomanizerService.detectLanguage('夜に駆ける'), 'ja');
      expect(RomanizerService.detectLanguage('紅蓮華', contextHint: 'LiSA'), 'ja');
      expect(RomanizerService.detectLanguage('봄날', contextHint: 'BTS'), 'ko');
      expect(RomanizerService.detectLanguage('告白气球', contextHint: 'Jay Chou'), 'zh-CN');
      expect(RomanizerService.detectLanguage('晴天', contextHint: '周杰倫'), 'zh-CN');
    });

    test('converts JP Kanji and CN Hanzi offline via embedded JMdict and lpinyin', () async {
      final svc = RomanizerService();
      await svc.ensureLoaded();
      expect(svc.romanizeSync('怪物', contextHint: 'YOASOBI'), 'Kaibutsu');
      expect(svc.romanizeSync('紅蓮華', contextHint: 'LiSA'), 'Gurenge');
      expect(svc.romanizeSync('紅蓮華 - Gurenge', contextHint: 'LiSA'), isNull);
      expect(svc.romanizeSync('夜に駆ける', contextHint: 'YOASOBI'), 'Yoru ni kakeru');
      expect(svc.romanizeSync('今日は誰の番だ？', contextHint: 'YOASOBI'), 'Kyō wa dare no ban da?');
      expect(svc.romanizeSync('晴天', contextHint: '周杰倫'), 'Qíng tiān');
      expect(svc.romanizeSync('告白气球', contextHint: 'Jay Chou'), 'Gào bái qì qiú');
    });
  });

  group('PlayerController queue reordering', () {
    test('keeps currentIndex locked to active track across drag directions', () {
      // Moving currently playing track (idx 1) down to idx 3 (onReorderItem post-removal index)
      expect(PlayerController.computeReorderedCurrentIndex(1, 1, 3), 3);
      // Moving track from below (idx 3) above current (idx 1) -> current shifts to 2
      expect(PlayerController.computeReorderedCurrentIndex(1, 3, 0), 2);
      // Moving track from above (idx 0) below current (idx 2) -> current shifts to 1
      expect(PlayerController.computeReorderedCurrentIndex(2, 0, 3), 1);
      // Moving track from above (idx 0) to right after current (idx 2) -> current shifts to 1
      expect(PlayerController.computeReorderedCurrentIndex(2, 0, 2), 1);
      // Moving track from above (idx 0) to right before current (idx 2) -> current stays at 2
      expect(PlayerController.computeReorderedCurrentIndex(2, 0, 1), 2);
      // Moving two tracks both below current -> current stays untouched
      expect(PlayerController.computeReorderedCurrentIndex(0, 2, 3), 0);
    });
  });

  group('LocalStreamProxy completeness guard', () {
    test('rejects truncated 1-minute clips and accepts full-song downloads', () {
      // 1MB truncated out of 3.4MB expected -> MUST reject!
      expect(
        LocalStreamProxy.isDownloadComplete(
          bytesWritten: 1024 * 1024,
          expectedLength: 3400000,
          hadError: false,
        ),
        false,
      );
      // Full 10.69MB out of 10.69MB -> accept!
      expect(
        LocalStreamProxy.isDownloadComplete(
          bytesWritten: 10690000,
          expectedLength: 10690000,
          hadError: false,
        ),
        true,
      );
      // Error during download -> reject!
      expect(
        LocalStreamProxy.isDownloadComplete(
          bytesWritten: 3400000,
          expectedLength: 3400000,
          hadError: true,
        ),
        false,
      );
    });
  });
}
