import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/models/track.dart';
import '../data/services/audio_handler.dart';
import '../data/services/innertube_service.dart';
import '../data/services/spotify_service.dart';
import 'library_controller.dart';
import 'providers.dart';

class DownloadState {
  final Set<String> downloadedKeys;
  final Set<String> downloadingKeys;
  final int totalBytes;

  const DownloadState({
    this.downloadedKeys = const {},
    this.downloadingKeys = const {},
    this.totalBytes = 0,
  });

  String _keyFor(Track track) =>
      (track.videoId ?? track.id).replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  bool isDownloaded(Track track) => downloadedKeys.contains(_keyFor(track));
  bool isDownloading(Track track) => downloadingKeys.contains(_keyFor(track));

  DownloadState copyWith({
    Set<String>? downloadedKeys,
    Set<String>? downloadingKeys,
    int? totalBytes,
  }) {
    return DownloadState(
      downloadedKeys: downloadedKeys ?? this.downloadedKeys,
      downloadingKeys: downloadingKeys ?? this.downloadingKeys,
      totalBytes: totalBytes ?? this.totalBytes,
    );
  }
}

/// Manages Permanent Offline Downloads (`Documents/senritsu_downloads/`).
/// Files stored here are NEVER auto-cleared by LRU stream cache.
class DownloadController extends StateNotifier<DownloadState> {
  final Ref _ref;
  final SenritsuAudioHandler _audioHandler;
  final InnerTubeService _innerTube;
  final SpotifyService _spotify;

  DownloadController(
    this._ref,
    this._audioHandler,
    this._innerTube,
    this._spotify,
  ) : super(const DownloadState()) {
    refresh();
  }

  String _safeKey(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  Future<void> refresh() async {
    final ids = await _audioHandler.listDownloadedIds();
    final (bytes, _) = await _audioHandler.getDownloadsStats();
    if (mounted) {
      state = state.copyWith(downloadedKeys: ids, totalBytes: bytes);
    }
  }

  Future<bool> downloadTrack(Track track) async {
    final lib = _ref.read(libraryControllerProvider);
    Track resolved = track;
    final overrideId = lib.videoOverrides[track.id];
    if (overrideId != null) {
      resolved = track.copyWith(videoId: overrideId);
    } else if (resolved.videoId == null) {
      resolved = await _spotify.matchToYouTube(resolved, _innerTube);
    }

    final vid = resolved.videoId;
    if (vid == null) return false;

    final key = _safeKey(vid);
    if (state.downloadedKeys.contains(key)) return true;
    if (state.downloadingKeys.contains(key)) return false;

    state = state.copyWith(
      downloadingKeys: {...state.downloadingKeys, key},
    );

    try {
      final stream = await _innerTube.resolveAudioStream(
        vid,
        pipedInstances: lib.pipedInstances,
      );
      if (stream == null) return false;

      final ok = await _audioHandler.downloadTrackOffline(
        videoId: vid,
        upstreamUrl: stream.url,
        headers: stream.headers,
      );
      await refresh();
      return ok;
    } finally {
      if (mounted) {
        final next = Set<String>.from(state.downloadingKeys)..remove(key);
        state = state.copyWith(downloadingKeys: next);
      }
    }
  }

  Future<int> downloadPlaylist(List<Track> tracks) async {
    int count = 0;
    for (final track in tracks) {
      if (state.isDownloaded(track)) {
        count++;
        continue;
      }
      final ok = await downloadTrack(track);
      if (ok) count++;
    }
    return count;
  }

  Future<void> removeDownload(Track track) async {
    final id = track.videoId ?? track.id;
    await _audioHandler.removeOfflineDownload(id);
    await refresh();
  }

  Future<void> clearAllDownloads() async {
    await _audioHandler.clearAllDownloads();
    await refresh();
  }
}

final downloadControllerProvider =
    StateNotifierProvider<DownloadController, DownloadState>((ref) {
  return DownloadController(
    ref,
    ref.read(audioHandlerProvider),
    ref.read(innerTubeServiceProvider),
    ref.read(spotifyServiceProvider),
  );
});
