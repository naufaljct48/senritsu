import 'track.dart';

class UserPlaylist {
  final String id;
  final String name;
  final String? coverUrl;
  final TrackSource? originSource;
  final List<Track> tracks;
  final DateTime createdAt;

  UserPlaylist({
    required this.id,
    required this.name,
    this.coverUrl,
    this.originSource,
    this.tracks = const [],
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  UserPlaylist copyWith({
    String? name,
    String? coverUrl,
    List<Track>? tracks,
  }) {
    return UserPlaylist(
      id: id,
      name: name ?? this.name,
      coverUrl: coverUrl ?? this.coverUrl,
      originSource: originSource,
      tracks: tracks ?? this.tracks,
      createdAt: createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'coverUrl': coverUrl,
        'originSource': originSource?.name,
        'tracks': tracks.map((t) => t.toJson()).toList(),
        'createdAt': createdAt.toIso8601String(),
      };

  factory UserPlaylist.fromJson(Map<String, dynamic> json) => UserPlaylist(
        id: json['id'] as String,
        name: json['name'] as String,
        coverUrl: json['coverUrl'] as String?,
        originSource: json['originSource'] != null
            ? TrackSource.values.firstWhere(
                (s) => s.name == json['originSource'],
                orElse: () => TrackSource.youtubeMusic,
              )
            : null,
        tracks: ((json['tracks'] as List<dynamic>?) ?? [])
            .map((e) => Track.fromJson(e as Map<String, dynamic>))
            .toList(),
        createdAt: json['createdAt'] != null
            ? DateTime.tryParse(json['createdAt'] as String) ?? DateTime.now()
            : DateTime.now(),
      );
}
