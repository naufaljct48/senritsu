import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/services/audio_handler.dart';
import '../data/services/innertube_service.dart';
import '../data/services/lyrics_service.dart';
import '../data/services/romanizer_service.dart';
import '../data/services/spotify_service.dart';
import '../data/storage/local_storage.dart';

final audioHandlerProvider = Provider<SenritsuAudioHandler>(
  (ref) => throw UnimplementedError('SenritsuAudioHandler must be overridden'),
);

final localStorageProvider = Provider<LocalStorage>((ref) => LocalStorage());

final innerTubeServiceProvider = Provider<InnerTubeService>((ref) {
  final service = InnerTubeService();
  ref.onDispose(service.dispose);
  return service;
});

final spotifyServiceProvider = Provider<SpotifyService>(
  (ref) => SpotifyService(),
);

final lyricsServiceProvider = Provider<LyricsService>(
  (ref) => LyricsService(),
);

final romanizerServiceProvider = Provider<RomanizerService>(
  (ref) => RomanizerService(),
);
