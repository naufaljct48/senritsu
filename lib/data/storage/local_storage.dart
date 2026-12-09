import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/constants/app_constants.dart';
import '../models/playlist.dart';
import '../models/theme_settings.dart';
import '../models/track.dart';

class LocalStorage {
  static const _keySpotifySpDc = 'spotify_sp_dc';
  static const _keyPipedInstances = 'piped_instances';
  static const _keyLikedTracks = 'liked_tracks';
  static const _keyRecentTracks = 'recent_tracks';
  static const _keyPlaylists = 'user_playlists';
  static const _keyVideoOverrides = 'track_video_overrides';
  static const _keyThemeSettings = 'theme_settings';
  static const _keyRomanizedCache = 'romanized_cache_v1';

  Future<String?> getSpotifySpDc() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keySpotifySpDc);
  }

  Future<void> setSpotifySpDc(String? cookie) async {
    final prefs = await SharedPreferences.getInstance();
    if (cookie == null || cookie.trim().isEmpty) {
      await prefs.remove(_keySpotifySpDc);
    } else {
      await prefs.setString(_keySpotifySpDc, cookie.trim());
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

  Future<Map<String, String>> getVideoOverrides() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyVideoOverrides);
    if (raw == null) return {};
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    return decoded.map((k, v) => MapEntry(k, v.toString()));
  }

  Future<void> saveVideoOverride(String trackId, String videoId) async {
    final prefs = await SharedPreferences.getInstance();
    final map = await getVideoOverrides();
    map[trackId] = videoId;
    await prefs.setString(_keyVideoOverrides, jsonEncode(map));
  }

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
}
