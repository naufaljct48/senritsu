import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/constants/app_constants.dart';
import '../models/playlist.dart';
import '../models/theme_settings.dart';
import '../models/track.dart';

/// One Search screen history row: a submitted query or a picked track.
sealed class SearchHistoryEntry {
  const SearchHistoryEntry();

  /// Identity for de-duplication: queries ignore case and outer spaces.
  String get key;

  Map<String, dynamic> toJson();

  static SearchHistoryEntry? tryFromJson(dynamic json) {
    if (json is! Map<String, dynamic>) return null;
    try {
      final q = json['q'];
      if (q is String && q.trim().isNotEmpty) return QueryHistoryEntry(q);
      final t = json['t'];
      if (t is Map<String, dynamic>) return TrackHistoryEntry(Track.fromJson(t));
    } catch (_) {}
    return null;
  }
}

class QueryHistoryEntry extends SearchHistoryEntry {
  final String query;
  QueryHistoryEntry(String query) : query = query.trim();

  static String keyFor(String query) => 'q:${query.trim().toLowerCase()}';

  @override
  String get key => keyFor(query);

  @override
  Map<String, dynamic> toJson() => {'q': query};
}

class TrackHistoryEntry extends SearchHistoryEntry {
  final Track track;
  const TrackHistoryEntry(this.track);

  @override
  String get key => 't:${track.id}';

  @override
  Map<String, dynamic> toJson() => {'t': track.toJson()};
}

/// Playback cursor stored separately from the queue track list.
class SavedPlaybackState {
  final int index;
  final String trackId;
  final int positionMs;
  final bool shuffle;
  final String repeatMode;

  /// Origin videoId of the active auto-queue radio, if any.
  final String? radioSeedVideoId;

  const SavedPlaybackState({
    required this.index,
    required this.trackId,
    required this.positionMs,
    required this.shuffle,
    required this.repeatMode,
    this.radioSeedVideoId,
  });

  Map<String, dynamic> toJson() => {
        'index': index,
        'trackId': trackId,
        'positionMs': positionMs,
        'shuffle': shuffle,
        'repeatMode': repeatMode,
        if (radioSeedVideoId != null) 'radioSeedVideoId': radioSeedVideoId,
      };

  static SavedPlaybackState? tryFromJson(dynamic json) {
    if (json is! Map<String, dynamic>) return null;
    final index = json['index'];
    final trackId = json['trackId'];
    final positionMs = json['positionMs'];
    final shuffle = json['shuffle'];
    final repeatMode = json['repeatMode'];
    final radioSeed = json['radioSeedVideoId'];
    if (index is! int ||
        trackId is! String ||
        trackId.isEmpty ||
        positionMs is! int ||
        shuffle is! bool ||
        repeatMode is! String) {
      return null;
    }
    return SavedPlaybackState(
      index: index,
      trackId: trackId,
      positionMs: positionMs,
      shuffle: shuffle,
      repeatMode: repeatMode,
      radioSeedVideoId:
          radioSeed is String && radioSeed.isNotEmpty ? radioSeed : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SavedPlaybackState &&
      other.index == index &&
      other.trackId == trackId &&
      other.positionMs == positionMs &&
      other.shuffle == shuffle &&
      other.repeatMode == repeatMode &&
      other.radioSeedVideoId == radioSeedVideoId;

  @override
  int get hashCode => Object.hash(
      index, trackId, positionMs, shuffle, repeatMode, radioSeedVideoId);
}

class LocalStorage {
  static const _keySpotifySpDc = 'spotify_sp_dc';
  static const _keySpotifyAccessToken = 'spotify_access_token';
  static const _keySpotifyTokenExpiry = 'spotify_token_expiry';
  static const _keySpotifyAccountName = 'spotify_account_name';
  static const _keyYtMusicCookie = 'yt_music_cookie';
  static const _keyYtMusicAccountName = 'yt_music_account_name';
  static const _keyYtMusicVisitorData = 'yt_music_visitor_data';
  static const _keyPipedInstances = 'piped_instances';
  static const _keyLikedTracks = 'liked_tracks';
  static const _keyRecentTracks = 'recent_tracks';
  static const _keySearchHistory = 'search_history';
  static const _keyDownloadedTracks = 'downloaded_tracks';
  static const _keyPlaylists = 'user_playlists';
  static const _keyVideoOverrides = 'track_video_overrides';
  static const _keyVideoMatches = 'track_video_matches';
  static const _keyThemeSettings = 'theme_settings';
  static const _keyRomanizedCache = 'romanized_cache_v1';
  static const _keyPlaybackQueue = 'playback_session_queue';
  static const _keyPlaybackState = 'playback_session_state';
  static const _keySkippedUpdateVersion = 'update_skipped_version';

  Future<String?> getSkippedUpdateVersion() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keySkippedUpdateVersion);
  }

  Future<void> setSkippedUpdateVersion(String version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keySkippedUpdateVersion, version);
  }

  Future<String?> getSpotifySpDc() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keySpotifySpDc);
  }

  Future<void> setSpotifySpDc(String? cookie) async {
    final prefs = await SharedPreferences.getInstance();
    if (cookie == null || cookie.trim().isEmpty) {
      await prefs.remove(_keySpotifySpDc);
      await prefs.remove(_keySpotifyAccessToken);
      await prefs.remove(_keySpotifyTokenExpiry);
      await prefs.remove(_keySpotifyAccountName);
    } else {
      await prefs.setString(_keySpotifySpDc, cookie.trim());
    }
  }

  Future<(String? token, int? expiryMs, String? accountName)>
      getSpotifySessionMeta() async {
    final prefs = await SharedPreferences.getInstance();
    return (
      prefs.getString(_keySpotifyAccessToken),
      prefs.getInt(_keySpotifyTokenExpiry),
      prefs.getString(_keySpotifyAccountName),
    );
  }

  Future<void> setSpotifySessionMeta({
    String? accessToken,
    int? expiryMs,
    String? accountName,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (accessToken != null && accessToken.isNotEmpty) {
      await prefs.setString(_keySpotifyAccessToken, accessToken);
    }
    if (expiryMs != null) {
      await prefs.setInt(_keySpotifyTokenExpiry, expiryMs);
    }
    if (accountName != null && accountName.isNotEmpty) {
      await prefs.setString(_keySpotifyAccountName, accountName);
    }
  }

  Future<String?> getYtMusicCookie() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keyYtMusicCookie);
  }

  Future<String?> getYtMusicAccountName() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keyYtMusicAccountName);
  }

  Future<String?> getYtMusicVisitorData() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keyYtMusicVisitorData);
  }

  Future<void> setYtMusicAuth({
    String? cookie,
    String? accountName,
    String? visitorData,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (cookie == null || cookie.trim().isEmpty) {
      await prefs.remove(_keyYtMusicCookie);
      await prefs.remove(_keyYtMusicAccountName);
      await prefs.remove(_keyYtMusicVisitorData);
      return;
    }
    await prefs.setString(_keyYtMusicCookie, cookie.trim());
    if (accountName != null && accountName.trim().isNotEmpty) {
      await prefs.setString(_keyYtMusicAccountName, accountName.trim());
    }
    if (visitorData != null && visitorData.trim().isNotEmpty) {
      await prefs.setString(_keyYtMusicVisitorData, visitorData.trim());
    }
  }

  Future<List<String>> getPipedInstances() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_keyPipedInstances) ??
        AppConstants.defaultPipedInstances;
  }

  Future<void> setPipedInstances(List<String> urls) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_keyPipedInstances, urls);
  }

  Future<List<Track>> getLikedTracks() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyLikedTracks);
    if (raw == null) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list
        .map((e) => Track.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> saveLikedTracks(List<Track> tracks) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _keyLikedTracks,
      jsonEncode(tracks.map((e) => e.toJson()).toList()),
    );
  }

  Future<List<Track>> getDownloadedTracks() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyDownloadedTracks);
    if (raw == null) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list
        .map((e) => Track.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> saveDownloadedTracks(List<Track> tracks) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _keyDownloadedTracks,
      jsonEncode(tracks.map((e) => e.toJson()).toList()),
    );
  }

  Future<List<Track>> getRecentTracks() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyRecentTracks);
    if (raw == null) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list
        .map((e) => Track.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> saveRecentTracks(List<Track> tracks) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _keyRecentTracks,
      jsonEncode(tracks.take(30).map((e) => e.toJson()).toList()),
    );
  }

  Future<List<SearchHistoryEntry>> getSearchHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keySearchHistory);
    if (raw == null) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .map(SearchHistoryEntry.tryFromJson)
          .whereType<SearchHistoryEntry>()
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveSearchHistory(List<SearchHistoryEntry> entries) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _keySearchHistory,
      jsonEncode(entries.map((e) => e.toJson()).toList()),
    );
  }

  Future<List<UserPlaylist>> getPlaylists() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyPlaylists);
    if (raw == null) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list
        .map((e) => UserPlaylist.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> savePlaylists(List<UserPlaylist> playlists) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _keyPlaylists,
      jsonEncode(playlists.map((e) => e.toJson()).toList()),
    );
  }

  static Map<String, String> _readStringMap(SharedPreferences prefs, String key) {
    final raw = prefs.getString(key);
    if (raw == null) return {};
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    return decoded.map((k, v) => MapEntry(k, v.toString()));
  }

  Future<Map<String, String>> _getStringMap(String key) async =>
      _readStringMap(await SharedPreferences.getInstance(), key);

  // Read and write stay in one synchronous step so concurrent saves
  // cannot drop each other's entries.
  Future<void> _putStringMapEntry(String key, String k, String v) async {
    final prefs = await SharedPreferences.getInstance();
    final map = _readStringMap(prefs, key)..[k] = v;
    await prefs.setString(key, jsonEncode(map));
  }

  /// Manual picks from the "Change Audio Source" sheet.
  Future<Map<String, String>> getVideoOverrides() =>
      _getStringMap(_keyVideoOverrides);

  Future<void> saveVideoOverride(String trackId, String videoId) =>
      _putStringMapEntry(_keyVideoOverrides, trackId, videoId);

  /// Automatic Spotify -> YouTube matches, so offline plays need no search.
  Future<Map<String, String>> getVideoMatches() =>
      _getStringMap(_keyVideoMatches);

  Future<void> saveVideoMatch(String trackId, String videoId) =>
      _putStringMapEntry(_keyVideoMatches, trackId, videoId);

  Future<ThemeSettings> getThemeSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyThemeSettings);
    if (raw == null) return const ThemeSettings();
    try {
      return ThemeSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return const ThemeSettings();
    }
  }

  Future<void> saveThemeSettings(ThemeSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyThemeSettings, jsonEncode(settings.toJson()));
  }

  Future<Map<String, String>> getRomanizedCache() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyRomanizedCache);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map((k, v) => MapEntry(k, v.toString()));
    } catch (_) {
      return {};
    }
  }

  Future<void> saveRomanizedCache(Map<String, String> cache) async {
    final prefs = await SharedPreferences.getInstance();
    // Cap persisted cache to 1200 most recent entries to keep SharedPreferences snappy
    Map<String, String> toSave = cache;
    if (cache.length > 1200) {
      final entries = cache.entries.toList();
      toSave = Map.fromEntries(entries.sublist(entries.length - 1200));
    }
    await prefs.setString(_keyRomanizedCache, jsonEncode(toSave));
  }

  Future<List<Track>?> getPlaybackQueue() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyPlaybackQueue);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List<dynamic>) return null;
      // Reject the whole queue on any malformed item rather than shifting indices.
      final tracks = <Track>[];
      for (final item in decoded) {
        final track = Track.fromJson(item as Map<String, dynamic>);
        if (track.id.isEmpty) return null;
        tracks.add(track);
      }
      return tracks;
    } catch (_) {
      return null;
    }
  }

  Future<void> savePlaybackQueue(List<Track> queue) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _keyPlaybackQueue,
      jsonEncode(queue.map((e) => e.toJson()).toList()),
    );
  }

  Future<SavedPlaybackState?> getPlaybackState() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyPlaybackState);
    if (raw == null) return null;
    try {
      return SavedPlaybackState.tryFromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  Future<void> savePlaybackState(SavedPlaybackState state) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyPlaybackState, jsonEncode(state.toJson()));
  }

  Future<({List<Track> queue, SavedPlaybackState state})?>
      getPlaybackSession() async {
    final state = await getPlaybackState();
    if (state == null) return null;
    final queue = await getPlaybackQueue();
    if (queue == null) return null;
    return (queue: queue, state: state);
  }

  Future<void> clearPlaybackSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyPlaybackQueue);
    await prefs.remove(_keyPlaybackState);
  }
}
