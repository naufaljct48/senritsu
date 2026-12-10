class LyricLine {
  final Duration timestamp;
  final String text;
  final String? romanized;

  const LyricLine({
    required this.timestamp,
    required this.text,
    this.romanized,
  });

  LyricLine copyWith({
    Duration? timestamp,
    String? text,
    String? romanized,
  }) {
    return LyricLine(
      timestamp: timestamp ?? this.timestamp,
      text: text ?? this.text,
      romanized: romanized ?? this.romanized,
    );
  }

  /// Romanized text is recomputed locally, so it is not serialized.
  Map<String, dynamic> toJson() => {'ms': timestamp.inMilliseconds, 'text': text};

  factory LyricLine.fromJson(Map<String, dynamic> json) => LyricLine(
        timestamp: Duration(milliseconds: json['ms'] as int),
        text: json['text'] as String,
      );
}

class LyricsResult {
  final List<LyricLine> synced;
  final String? plain;
  final String? romanizedPlain;
  final String provider;

  const LyricsResult({
    required this.synced,
    this.plain,
    this.romanizedPlain,
    required this.provider,
  });

  bool get hasSynced => synced.isNotEmpty;
  bool get isEmpty =>
      synced.isEmpty && (plain == null || plain!.trim().isEmpty);

  bool get hasAnyRomanized =>
      synced.any((l) => l.romanized != null && l.romanized!.isNotEmpty) ||
      (romanizedPlain != null && romanizedPlain!.isNotEmpty);

  LyricsResult copyWith({
    List<LyricLine>? synced,
    String? plain,
    String? romanizedPlain,
    String? provider,
  }) {
    return LyricsResult(
      synced: synced ?? this.synced,
      plain: plain ?? this.plain,
      romanizedPlain: romanizedPlain ?? this.romanizedPlain,
      provider: provider ?? this.provider,
    );
  }

  /// Romanized fields are recomputed locally, so they are not serialized.
  Map<String, dynamic> toJson() => {
        'synced': [for (final l in synced) l.toJson()],
        'plain': plain,
        'provider': provider,
      };

  factory LyricsResult.fromJson(Map<String, dynamic> json) => LyricsResult(
        synced: [
          for (final l in json['synced'] as List)
            LyricLine.fromJson(l as Map<String, dynamic>),
        ],
        plain: json['plain'] as String?,
        provider: json['provider'] as String,
      );
}
