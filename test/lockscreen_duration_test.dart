import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/data/services/audio_handler.dart';

void main() {
  group('SenritsuAudioHandler.shouldUpdateMediaItemDuration', () {
    test('ignores zero or negative reported durations', () {
      expect(
        SenritsuAudioHandler.shouldUpdateMediaItemDuration(null, Duration.zero),
        isFalse,
      );
      expect(
        SenritsuAudioHandler.shouldUpdateMediaItemDuration(
          const Duration(minutes: 3),
          const Duration(seconds: -1),
        ),
        isFalse,
      );
    });

    test('updates immediately when metadata duration was missing or zero', () {
      expect(
        SenritsuAudioHandler.shouldUpdateMediaItemDuration(
          null,
          const Duration(milliseconds: 500),
        ),
        isTrue,
      );
      expect(
        SenritsuAudioHandler.shouldUpdateMediaItemDuration(
          Duration.zero,
          const Duration(seconds: 214),
        ),
        isTrue,
      );
    });

    test('skips sub-second jitter but corrects meaningful mismatches', () {
      const base = Duration(seconds: 214);
      expect(
        SenritsuAudioHandler.shouldUpdateMediaItemDuration(base, base),
        isFalse,
      );
      expect(
        SenritsuAudioHandler.shouldUpdateMediaItemDuration(
          base,
          const Duration(seconds: 214, milliseconds: 999),
        ),
        isFalse,
      );
      expect(
        SenritsuAudioHandler.shouldUpdateMediaItemDuration(
          base,
          const Duration(seconds: 215),
        ),
        isTrue,
      );
      expect(
        SenritsuAudioHandler.shouldUpdateMediaItemDuration(
          base,
          const Duration(seconds: 212),
        ),
        isTrue,
      );
    });
  });
}
