class AppConstants {
  static const String appName = 'Senritsu';
  static const String appSubtitle = '旋律';
  static const String appVersion = '0.1.0'; // x-release-please-version
  static const String githubRepo = 'naufaljct48/senritsu';

  // InnerTube (YouTube Music)
  static const String ytMusicBaseUrl = 'https://music.youtube.com/youtubei/v1';
  static const String ytPlayerBaseUrl = 'https://youtubei.googleapis.com/youtubei/v1';

  // Lyrics (LRCLIB)
  static const String lrcLibBaseUrl = 'https://lrclib.net/api';

  // Default fallback Piped instances (editable in Settings)
  static const List<String> defaultPipedInstances = [
    'https://pipedapi.kavin.rocks',
    'https://pipedapi.adminforge.de',
    'https://api.piped.private.coffee',
  ];
}
