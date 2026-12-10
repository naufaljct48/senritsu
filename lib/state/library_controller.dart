import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/constants/app_constants.dart';
import '../data/models/playlist.dart';
import '../data/models/track.dart';
import '../data/services/innertube_service.dart';
import '../data/services/spotify_service.dart';
import '../data/storage/local_storage.dart';
import 'providers.dart';

/// The manual override wins, then the track's own id, then a remembered
/// automatic match.
String? knownVideoId(
  Track track, {
  required Map<String, String> overrides,
  required Map<String, String> matches,
}) {
  final override = overrides[track.id];
  if (override != null && override.isNotEmpty) return override;
  return track.videoId ?? matches[track.id];
}

const searchHistoryLimit = 20;

/// [entry] moved or added to the front. [dropQuery] also removes that query's
/// entry, so a search that led to a played track leaves only the track.
List<SearchHistoryEntry> pushSearchHistory(
  List<SearchHistoryEntry> history,
  SearchHistoryEntry entry, {
  String? dropQuery,
}) {
  final drop = {
    entry.key,
    if (dropQuery != null) QueryHistoryEntry.keyFor(dropQuery),
  };
  return [entry, ...history.where((e) => !drop.contains(e.key))]
      .take(searchHistoryLimit)
      .toList();
}

class LibraryState {
  final List<Track> likedTracks;
  final List<Track> recentTracks;
  final List<SearchHistoryEntry> searchHistory;
  final List<UserPlaylist> playlists;
  final Map<String, String> videoOverrides;
  final Map<String, String> videoMatches;
  final String? spotifySpDc;
  final bool spotifyConnected;
  final String? spotifyAccountName;
  final bool ytMusicConnected;
  final String? ytMusicAccountName;
  final List<String> pipedInstances;
  final bool isSyncingSpotify;
  final bool isSyncingYtMusic;
  final bool isHydrated;

  const LibraryState({
    this.likedTracks = const [],
    this.recentTracks = const [],
    this.searchHistory = const [],
    this.playlists = const [],
    this.videoOverrides = const {},
    this.videoMatches = const {},
    this.spotifySpDc,
    this.spotifyConnected = false,
    this.spotifyAccountName,
    this.ytMusicConnected = false,
    this.ytMusicAccountName,
    this.pipedInstances = AppConstants.defaultPipedInstances,
    this.isSyncingSpotify = false,
    this.isSyncingYtMusic = false,
    this.isHydrated = false,
  });

  bool isLiked(String trackId) => likedTracks.any((t) => t.id == trackId);

  String? videoIdFor(Track track) => knownVideoId(
        track,
        overrides: videoOverrides,
        matches: videoMatches,
      );

  LibraryState copyWith({
    List<Track>? likedTracks,
    List<Track>? recentTracks,
    List<SearchHistoryEntry>? searchHistory,
    List<UserPlaylist>? playlists,
    Map<String, String>? videoOverrides,
    Map<String, String>? videoMatches,
    String? spotifySpDc,
    bool clearSpotifySpDc = false,
    bool? spotifyConnected,
    String? spotifyAccountName,
    bool clearSpotifyAccount = false,
    bool? ytMusicConnected,
    String? ytMusicAccountName,
    bool clearYtMusicAccount = false,
    List<String>? pipedInstances,
    bool? isSyncingSpotify,
    bool? isSyncingYtMusic,
    bool? isHydrated,
  }) {
    return LibraryState(
      likedTracks: likedTracks ?? this.likedTracks,
      recentTracks: recentTracks ?? this.recentTracks,
      searchHistory: searchHistory ?? this.searchHistory,
      playlists: playlists ?? this.playlists,
      videoOverrides: videoOverrides ?? this.videoOverrides,
      videoMatches: videoMatches ?? this.videoMatches,
      spotifySpDc:
          clearSpotifySpDc ? null : (spotifySpDc ?? this.spotifySpDc),
      spotifyConnected: spotifyConnected ?? this.spotifyConnected,
      spotifyAccountName: clearSpotifyAccount
          ? null
          : (spotifyAccountName ?? this.spotifyAccountName),
      ytMusicConnected: ytMusicConnected ?? this.ytMusicConnected,
      ytMusicAccountName: clearYtMusicAccount
          ? null
          : (ytMusicAccountName ?? this.ytMusicAccountName),
      pipedInstances: pipedInstances ?? this.pipedInstances,
      isSyncingSpotify: isSyncingSpotify ?? this.isSyncingSpotify,
      isSyncingYtMusic: isSyncingYtMusic ?? this.isSyncingYtMusic,
      isHydrated: isHydrated ?? this.isHydrated,
    );
  }
}

class LibraryController extends StateNotifier<LibraryState> {
  final LocalStorage _storage;
  final SpotifyService _spotify;
  final InnerTubeService _innerTube;

  LibraryController(this._storage, this._spotify, this._innerTube)
      : super(const LibraryState()) {
    _hydrate();
  }

  Future<void> _hydrate() async {
    final liked = await _storage.getLikedTracks();
    final recent = await _storage.getRecentTracks();
    final searchHistory = await _storage.getSearchHistory();
    final playlists = await _storage.getPlaylists();
    final overrides = await _storage.getVideoOverrides();
    final matches = await _storage.getVideoMatches();
    final spDc = await _storage.getSpotifySpDc();
    final (spTok, spExp, spName) = await _storage.getSpotifySessionMeta();
    final ytCookie = await _storage.getYtMusicCookie();
    final ytAccountName = await _storage.getYtMusicAccountName();
    final ytVisitor = await _storage.getYtMusicVisitorData();
    final piped = await _storage.getPipedInstances();

    if (ytCookie != null && ytCookie.isNotEmpty) {
      _innerTube.setAuthCookie(ytCookie, visitorData: ytVisitor);
    }
    if (spTok != null && spTok.isNotEmpty) {
      _spotify.setCapturedToken(spTok, expiryMs: spExp);
    }

    if (!mounted) return;
    state = state.copyWith(
      likedTracks: liked,
      recentTracks: recent,
      searchHistory: searchHistory,
      playlists: playlists,
      videoOverrides: overrides,
      videoMatches: {...matches, ...state.videoMatches},
      spotifySpDc: spDc,
      spotifyConnected:
          (spDc != null && spDc.isNotEmpty) || _spotify.hasValidToken,
      spotifyAccountName: spName,
      ytMusicConnected: _innerTube.isAuthenticated,
      ytMusicAccountName: ytAccountName,
      pipedInstances: piped,
      isHydrated: true,
    );

    if (spDc != null && spDc.isNotEmpty && !_spotify.hasValidToken) {
      final token = await _spotify.refreshWebToken(spDc);
      if (mounted && token != null) {
        state = state.copyWith(spotifyConnected: true);
      }
    }

    if (_innerTube.isAuthenticated &&
        (ytAccountName == null || ytAccountName.isEmpty)) {
      final fetchedName = await _innerTube.fetchSignedInAccountName();
      if (fetchedName != null && mounted) {
        await _storage.setYtMusicAuth(
          cookie: ytCookie,
          accountName: fetchedName,
          visitorData: ytVisitor,
        );
        state = state.copyWith(ytMusicAccountName: fetchedName);
      }
    }
  }

  Future<void> toggleLike(Track track) async {
    final exists = state.likedTracks.any((t) => t.id == track.id);
    final updated = exists
        ? state.likedTracks.where((t) => t.id != track.id).toList()
        : [track, ...state.likedTracks];
    state = state.copyWith(likedTracks: updated);
    await _storage.saveLikedTracks(updated);
  }

  Future<void> recordRecent(Track track) async {
    final filtered = state.recentTracks.where((t) => t.id != track.id).toList();
    final updated = [track, ...filtered].take(30).toList();
    state = state.copyWith(recentTracks: updated);
    await _storage.saveRecentTracks(updated);
  }

  Future<void> recordSearchQuery(String query) {
    if (query.trim().isEmpty) return Future.value();
    return _setSearchHistory(
      pushSearchHistory(state.searchHistory, QueryHistoryEntry(query)),
    );
  }

  /// [fromQuery] is the search whose results [track] was picked from.
  Future<void> recordSearchPick(Track track, {String? fromQuery}) =>
      _setSearchHistory(pushSearchHistory(
        state.searchHistory,
        TrackHistoryEntry(track),
        dropQuery: fromQuery,
      ));

  Future<void> removeSearchHistoryEntry(String key) => _setSearchHistory(
        state.searchHistory.where((e) => e.key != key).toList(),
      );

  Future<void> clearSearchHistory() => _setSearchHistory(const []);

  Future<void> _setSearchHistory(List<SearchHistoryEntry> updated) async {
    state = state.copyWith(searchHistory: updated);
    await _storage.saveSearchHistory(updated);
  }

  Future<UserPlaylist> createPlaylist(String name) async {
    final playlist = UserPlaylist(
      id: 'local:${DateTime.now().millisecondsSinceEpoch}',
      name: name.trim(),
    );
    final updated = [playlist, ...state.playlists];
    state = state.copyWith(playlists: updated);
    await _storage.savePlaylists(updated);
    return playlist;
  }

  Future<void> deletePlaylist(String playlistId) async {
    final updated = state.playlists.where((p) => p.id != playlistId).toList();
    state = state.copyWith(playlists: updated);
    await _storage.savePlaylists(updated);
  }

  Future<void> reorderPlaylists(int oldIndex, int newIndex) async {
    if (oldIndex < 0 || oldIndex >= state.playlists.length) return;
    var target = newIndex;
    if (target > oldIndex) target -= 1;
    if (target < 0 || target >= state.playlists.length || target == oldIndex) {
      return;
    }
    final updated = List<UserPlaylist>.from(state.playlists);
    final moved = updated.removeAt(oldIndex);
    updated.insert(target, moved);
    state = state.copyWith(playlists: updated);
    await _storage.savePlaylists(updated);
  }

  Future<void> reorderPlaylistTracks(
    String playlistId,
    int oldIndex,
    int newIndex,
  ) async {
    final updated = state.playlists.map((p) {
      if (p.id != playlistId) return p;
      if (oldIndex < 0 || oldIndex >= p.tracks.length) return p;
      var target = newIndex;
      if (target > oldIndex) target -= 1;
      if (target < 0 || target >= p.tracks.length || target == oldIndex) {
        return p;
      }
      final tracks = List<Track>.from(p.tracks);
      final moved = tracks.removeAt(oldIndex);
      tracks.insert(target, moved);
      return p.copyWith(tracks: tracks);
    }).toList();
    state = state.copyWith(playlists: updated);
    await _storage.savePlaylists(updated);
  }

  Future<void> addTrackToPlaylist(String playlistId, Track track) async {
    final updated = state.playlists.map((p) {
      if (p.id != playlistId) return p;
      if (p.tracks.any((t) => t.id == track.id)) return p;
      return p.copyWith(
        tracks: [...p.tracks, track],
        coverUrl: p.coverUrl ?? track.artworkUrl,
      );
    }).toList();
    state = state.copyWith(playlists: updated);
    await _storage.savePlaylists(updated);
  }

  Future<void> removeTrackFromPlaylist(String playlistId, String trackId) async {
    final updated = state.playlists.map((p) {
      if (p.id != playlistId) return p;
      return p.copyWith(
        tracks: p.tracks.where((t) => t.id != trackId).toList(),
      );
    }).toList();
    state = state.copyWith(playlists: updated);
    await _storage.savePlaylists(updated);
  }

  Future<void> saveImportedPlaylist(UserPlaylist playlist) async {
    final existsIdx = state.playlists.indexWhere((p) => p.id == playlist.id);
    final updated = List<UserPlaylist>.from(state.playlists);
    if (existsIdx >= 0) {
      updated[existsIdx] = playlist;
    } else {
      updated.insert(0, playlist);
    }
    state = state.copyWith(playlists: updated);
    await _storage.savePlaylists(updated);
  }

  Future<UserPlaylist?> importSpotifyPlaylistByUrl(String url) async {
    final parsed = SpotifyService.parseSpotifyUrl(url);
    if (parsed == null || parsed.type != 'playlist') return null;
    final imported = await _spotify.fetchPublicPlaylist(
      parsed.id,
      spDc: state.spotifySpDc,
    );
    if (imported != null) {
      await saveImportedPlaylist(imported);
    }
    return imported;
  }

  Future<bool> saveSpotifySpDc(
    String? cookie, {
    String? accessToken,
    int? expiryMs,
  }) async {
    if (cookie == null || cookie.trim().isEmpty) {
      _spotify.clearToken();
      await _storage.setSpotifySpDc(null);
      state = state.copyWith(
        clearSpotifySpDc: true,
        clearSpotifyAccount: true,
        spotifyConnected: false,
      );
      return false;
    }

    final cleaned = cookie.trim();
    await _storage.setSpotifySpDc(cleaned);

    String? verifiedToken;
    if (accessToken != null && accessToken.trim().isNotEmpty) {
      _spotify.setCapturedToken(accessToken, expiryMs: expiryMs);
      verifiedToken = accessToken.trim();
    } else {
      verifiedToken = await _spotify.refreshWebToken(cleaned);
    }

    String? displayName;
    if (verifiedToken != null) {
      displayName = await _spotify.fetchProfileDisplayName(verifiedToken);
      await _storage.setSpotifySessionMeta(
        accessToken: verifiedToken,
        expiryMs: expiryMs,
        accountName: displayName,
      );
    }

    final ok = verifiedToken != null;
    state = state.copyWith(
      spotifySpDc: cleaned,
      spotifyConnected: ok,
      spotifyAccountName: displayName ?? state.spotifyAccountName,
    );
    return ok;
  }

  Future<int> syncSpotifyAccountPlaylists() async {
    final spDc = state.spotifySpDc;
    if (spDc == null || spDc.isEmpty) return 0;
    state = state.copyWith(isSyncingSpotify: true);
    try {
      final fetched = await _spotify.fetchUserPlaylists(spDc: spDc);
      for (final pl in fetched) {
        await saveImportedPlaylist(pl);
      }
      return fetched.length;
    } finally {
      state = state.copyWith(isSyncingSpotify: false);
    }
  }

  Future<bool> saveYtMusicAuth({
    required String? cookie,
    String? visitorData,
    String? accountName,
  }) async {
    if (cookie == null || cookie.trim().isEmpty) {
      _innerTube.setAuthCookie(null);
      await _storage.setYtMusicAuth(cookie: null);
      state = state.copyWith(
        ytMusicConnected: false,
        clearYtMusicAccount: true,
      );
      return false;
    }

    _innerTube.setAuthCookie(cookie, visitorData: visitorData);
    if (!_innerTube.isAuthenticated) {
      return false;
    }

    final resolvedName =
        accountName ?? await _innerTube.fetchSignedInAccountName();
    await _storage.setYtMusicAuth(
      cookie: cookie,
      accountName: resolvedName,
      visitorData: visitorData,
    );
    state = state.copyWith(
      ytMusicConnected: true,
      ytMusicAccountName: resolvedName ?? 'Google Account',
    );
    return true;
  }

  Future<int> syncYtMusicLibraryPlaylists() async {
    if (!_innerTube.isAuthenticated) return 0;
    state = state.copyWith(isSyncingYtMusic: true);
    try {
      final fetched = await _innerTube.fetchUserLibraryPlaylists();
      for (final pl in fetched) {
        await saveImportedPlaylist(pl);
      }
      return fetched.length;
    } finally {
      if (mounted) {
        state = state.copyWith(isSyncingYtMusic: false);
      }
    }
  }

  Future<void> saveVideoOverride(String trackId, String videoId) async {
    final updated = Map<String, String>.from(state.videoOverrides)
      ..[trackId] = videoId;
    state = state.copyWith(videoOverrides: updated);
    await _storage.saveVideoOverride(trackId, videoId);
  }

  Future<void> saveVideoMatch(String trackId, String videoId) async {
    if (state.videoMatches[trackId] == videoId) return;
    state = state.copyWith(
      videoMatches: {...state.videoMatches, trackId: videoId},
    );
    await _storage.saveVideoMatch(trackId, videoId);
  }

  /// Returns [track] with its YouTube video id: a known one without network,
  /// otherwise a search match that is remembered for later plays.
  Future<Track> withVideoId(Track track) async {
    final known = state.videoIdFor(track);
    if (known != null) {
      return known == track.videoId ? track : track.copyWith(videoId: known);
    }
    final matched = await _spotify.matchToYouTube(track, _innerTube);
    final vid = matched.videoId;
    if (vid != null && mounted) unawaited(saveVideoMatch(track.id, vid));
    return matched;
  }

  Future<void> setPipedInstances(List<String> urls) async {
    final cleaned = urls.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    state = state.copyWith(pipedInstances: cleaned);
    await _storage.setPipedInstances(cleaned);
  }
}

final libraryControllerProvider =
    StateNotifierProvider<LibraryController, LibraryState>((ref) {
  return LibraryController(
    ref.read(localStorageProvider),
    ref.read(spotifyServiceProvider),
    ref.read(innerTubeServiceProvider),
  );
});
