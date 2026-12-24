import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/services/audio_handler.dart';
import '../data/services/innertube_service.dart';
import '../data/services/lyrics_service.dart';
import '../data/services/network_type.dart';
import '../data/services/romanizer_service.dart';
import '../data/services/spotify_service.dart';
import '../data/storage/local_storage.dart';

final audioHandlerProvider = Provider<SenritsuAudioHandler>(
  (ref) => throw UnimplementedError('SenritsuAudioHandler must be overridden'),
);

final localStorageProvider = Provider<LocalStorage>((ref) => LocalStorage());

final innerTubeServiceProvider = Provider<InnerTubeService>((ref) {
  final storage = ref.read(localStorageProvider);
  final service = InnerTubeService(
    loadPlayerVisitor: storage.getPlayerVisitorData,
    savePlayerVisitor: storage.setPlayerVisitorData,
  );
  ref.onDispose(service.dispose);
  return service;
});

/// Mode is pushed by ThemeController (on load and on change).
final dataSaverPolicyProvider = Provider<DataSaverPolicy>(
  (ref) => DataSaverPolicy(),
);

final spotifyServiceProvider = Provider<SpotifyService>(
  (ref) => SpotifyService(),
);

final lyricsServiceProvider = Provider<LyricsService>(
  (ref) => LyricsService(
    ytMusicLyrics: (videoId) =>
        ref.read(innerTubeServiceProvider).fetchLyrics(videoId),
  ),
);

final romanizerServiceProvider = Provider<RomanizerService>(
  (ref) => RomanizerService(),
);
