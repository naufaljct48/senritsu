enum TrackSource {
  youtubeMusic,
  spotify,
}

class Track {
  final String id;
  final String title;
  final String artist;
  final String? album;
  final String? artworkUrl;
  final Duration duration;
  final TrackSource source;

  /// YouTube videoId once resolved (native for YT Music, matched for Spotify).
  final String? videoId;

  /// Spotify track ID (if sourced from Spotify).
  final String? spotifyId;

  /// International Standard Recording Code for exact studio-version matching.
  final String? isrc;

  /// YouTube user upload (UGC) flag; only read right after a radio fetch, so not serialized.
  final bool isUserUpload;

  const Track({
    required this.id,
    required this.title,
    required this.artist,
    this.album,
    this.artworkUrl,
    required this.duration,
    required this.source,
    this.videoId,
    this.spotifyId,
    this.isrc,
    this.isUserUpload = false,
  });

  Track copyWith({
    String? videoId,
    String? spotifyId,
    String? isrc,
    String? artworkUrl,
    Duration? duration,
  }) {
    return Track(
      id: id,
      title: title,
      artist: artist,
      album: album,
      artworkUrl: artworkUrl ?? this.artworkUrl,
      duration: duration ?? this.duration,
      source: source,
      videoId: videoId ?? this.videoId,
      spotifyId: spotifyId ?? this.spotifyId,
      isrc: isrc ?? this.isrc,
      isUserUpload: isUserUpload,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'album': album,
        'artworkUrl': artworkUrl,
        'durationMs': duration.inMilliseconds,
        'source': source.name,
        'videoId': videoId,
        'spotifyId': spotifyId,
        'isrc': isrc,
      };

  factory Track.fromJson(Map<String, dynamic> json) => Track(
        id: json['id'] as String,
        title: json['title'] as String,
        artist: json['artist'] as String,
        album: json['album'] as String?,
        artworkUrl: json['artworkUrl'] as String?,
        duration: Duration(milliseconds: (json['durationMs'] as int?) ?? 0),
        source: TrackSource.values.firstWhere(
          (e) => e.name == json['source'],
          orElse: () => TrackSource.youtubeMusic,
        ),
        videoId: json['videoId'] as String?,
        spotifyId: json['spotifyId'] as String?,
        isrc: json['isrc'] as String?,
      );
}
