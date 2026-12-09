import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/services/romanizer_service.dart';
import 'providers.dart';
import 'theme_controller.dart';

/// Tracks whether the offline Japanese reading dictionary has finished its one-time ~18ms load.
/// Widgets watching [watchRomanizedTitle] rebuild automatically the instant it finishes!
final romanizerReadyProvider = FutureProvider<bool>((ref) async {
  await ref.read(romanizerServiceProvider).ensureLoaded();
  return true;
});

/// Instant 0ms offline lookup for track/album titles (JP Romaji / KR Hangul / CN Pinyin).
/// Returns null if Romanization is turned off in Settings or if text is already Latin.
String? watchRomanizedTitle(
  WidgetRef ref,
  String text, {
  String? contextHint,
}) {
  final enabled = ref.watch(
    themeControllerProvider.select((s) => s.showRomanized),
  );
  if (!enabled) return null;

  final key = text.trim();
  if (!RomanizerService.needsRomanization(key)) return null;

  // Trigger & subscribe to one-time offline dictionary load
  ref.watch(romanizerReadyProvider);

  return ref
      .read(romanizerServiceProvider)
      .romanizeSync(key, contextHint: contextHint);
}
