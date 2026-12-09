class LyricLine {
  final Duration timestamp;
  final String text;

  const LyricLine({
    required this.timestamp,
    required this.text,
  });
}

class LyricsResult {
  final List<LyricLine> synced;
  final String? plain;
  final String provider;

  const LyricsResult({
    required this.synced,
    this.plain,
    required this.provider,
  });

  bool get hasSynced => synced.isNotEmpty;
  bool get isEmpty => synced.isEmpty && (plain == null || plain!.trim().isEmpty);
}
