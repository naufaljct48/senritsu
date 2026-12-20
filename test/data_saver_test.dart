import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/data/models/theme_settings.dart';
import 'package:senritsu/data/services/local_stream_proxy.dart';
import 'package:senritsu/data/services/network_type.dart';
import 'package:senritsu/data/services/stream_selection.dart';

typedef _Fmt = (int tag, int bps, bool mp4);

void main() {
  group('classifyNetwork', () {
    test('iOS: Wi-Fi + cellular both up counts as Wi-Fi', () {
      expect(classifyNetwork(['en0', 'pdp_ip0'], 'ios'), NetworkKind.wifi);
    });

    test('iOS: cellular only counts as cellular', () {
      expect(classifyNetwork(['pdp_ip0', 'awdl0'], 'ios'), NetworkKind.cellular);
    });

    test('Android: rmnet/ccmni only is cellular, with wlan it is Wi-Fi', () {
      expect(classifyNetwork(['rmnet_data0'], 'android'), NetworkKind.cellular);
      expect(classifyNetwork(['ccmni1'], 'android'), NetworkKind.cellular);
      expect(classifyNetwork(['wlan0', 'rmnet_data0'], 'android'),
          NetworkKind.wifi);
    });

    test('desktop and unknown setups count as Wi-Fi', () {
      expect(classifyNetwork(['pdp_ip0'], 'macos'), NetworkKind.wifi);
      expect(classifyNetwork(['Ethernet'], 'windows'), NetworkKind.wifi);
      expect(classifyNetwork(const [], 'ios'), NetworkKind.wifi);
      expect(classifyNetwork(['utun3'], 'ios'), NetworkKind.wifi);
    });
  });

  group('DataSaverPolicy', () {
    test('off / always ignore the network; cellularOnly is off on desktop',
        () async {
      expect(await DataSaverPolicy(mode: DataSaverMode.off).isActive(), false);
      expect(await DataSaverPolicy(mode: DataSaverMode.always).isActive(), true);
      expect(
        await DataSaverPolicy(mode: DataSaverMode.cellularOnly).isActive(),
        false,
      );
    });
  });

  group('orderAudioCandidates', () {
    // Formats as the android client returned them for dQw4w9WgXcQ.
    const audio = <_Fmt>[
      (139, 50000, true),
      (140, 131000, true),
      (249, 49000, false),
      (251, 137000, false),
      (599, 32000, true),
      (600, 34000, false),
    ];

    List<int> order(bool lowQuality, {List<_Fmt> a = audio}) =>
        orderAudioCandidates<_Fmt>(
          audioOnly: a,
          bitrateOf: (f) => f.$2,
          isMp4: (f) => f.$3,
          lowQuality: lowQuality,
        ).map((f) => f.$1).toList();

    test('normal: reserve a probe for the best alternate container', () {
      expect(order(false), [140, 139, 251]);
      expect(order(false, a: const [(140, 131000, true), (139, 50000, true)]),
          [140, 139]);
    });

    test('saver: ascending from the 45 kbps floor', () {
      expect(order(true), [249, 139, 140]);
    });

    test('saver: nothing above the floor leaves no candidate', () {
      expect(order(true, a: const [(599, 32000, true), (600, 34000, false)]),
          isEmpty);
    });

    test('without isMp4 normal mode is pure bitrate descending', () {
      final tags = orderAudioCandidates<_Fmt>(
        audioOnly: audio,
        bitrateOf: (f) => f.$2,
        lowQuality: false,
      ).map((f) => f.$1);
      expect(tags, [251, 140, 139]);
    });
  });

  group('ThemeSettings.dataSaverMode', () {
    test('round-trips and defaults to cellularOnly', () {
      for (final mode in DataSaverMode.values) {
        final restored = ThemeSettings.fromJson(
          ThemeSettings(dataSaverMode: mode).toJson(),
        );
        expect(restored.dataSaverMode, mode);
      }
      expect(const ThemeSettings().dataSaverMode, DataSaverMode.cellularOnly);
      expect(ThemeSettings.fromJson(const {}).dataSaverMode,
          DataSaverMode.cellularOnly);
      expect(ThemeSettings.fromJson(const {'dataSaverMode': 'turbo'}).dataSaverMode,
          DataSaverMode.cellularOnly);
    });
  });

  test('ThemeSettings.allowVideoFallback defaults to off and round-trips', () {
    expect(ThemeSettings.fromJson(const {}).allowVideoFallback, isFalse);
    expect(
      ThemeSettings.fromJson(
        const ThemeSettings(allowVideoFallback: true).toJson(),
      ).allowVideoFallback,
      isTrue,
    );
  });

  test('audio-only stream URLs are downloaded with a Range request', () {
    bool ranged(String query) => LocalStreamProxy.preferRangedGet(
          Uri.parse('https://r1.googlevideo.com/videoplayback?$query'),
        );
    expect(ranged('itag=140&mime=audio%2Fmp4&clen=1'), isTrue);
    expect(ranged('itag=249&mime=audio%2Fwebm'), isTrue);
    expect(ranged('itag=18&mime=video%2Fmp4'), isFalse);
    expect(ranged('itag=140'), isFalse);
  });

  group('LocalStreamProxy cache lookup', () {
    late Directory cache;
    late Directory downloads;
    late LocalStreamProxy proxy;
    final bytes = List<int>.filled(8192, 0);

    setUp(() async {
      cache = await Directory.systemTemp.createTemp('senritsu_cache');
      downloads = await Directory.systemTemp.createTemp('senritsu_dl');
      proxy = LocalStreamProxy(cacheDir: cache, downloadsDir: downloads);
    });

    tearDown(() async {
      await cache.delete(recursive: true);
      await downloads.delete(recursive: true);
    });

    test('saver file is used only while data saver is active', () async {
      await File('${cache.path}/abc.lo.audio').writeAsBytes(bytes);
      expect(await proxy.isCached('abc'), false);
      expect(await proxy.isCached('abc', allowLowQuality: true), true);

      await File('${cache.path}/abc.audio').writeAsBytes(bytes);
      expect(await proxy.isCached('abc'), true);
    });

    test('cache stats count saver files', () async {
      await File('${cache.path}/abc.audio').writeAsBytes(bytes);
      await File('${cache.path}/def.lo.audio').writeAsBytes(bytes);
      expect(await proxy.getCacheStats(), (bytes.length * 2, 2));
    });
  });
}
