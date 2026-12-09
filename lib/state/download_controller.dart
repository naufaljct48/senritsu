import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/models/track.dart';
import '../data/services/audio_handler.dart';
import '../data/services/innertube_service.dart';
import 'library_controller.dart';
import 'providers.dart';

class DownloadState {
  final Set<String> downloadedKeys;
  final Set<String> downloadingKeys;
  final int totalBytes;
  final Map<String, String> videoOverrides;
  final Map<String, String> videoMatches;

  const DownloadState({
    this.downloadedKeys = const {},
    this.downloadingKeys = const {},
    this.totalBytes = 0,
    this.videoOverrides = const {},
    this.videoMatches = const {},
  });

  String videoIdFor(Track track) =>
      knownVideoId(track, overrides: videoOverrides, matches: videoMatches) ??
      track.id;

  String _keyFor(Track track) =>
      videoIdFor(track).replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  bool isDownloaded(Track track) => downloadedKeys.contains(_keyFor(track));
  bool isDownloading(Track track) => downloadingKeys.contains(_keyFor(track));

  DownloadState copyWith({
    Set<String>? downloadedKeys,
    Set<String>? downloadingKeys,
    int? totalBytes,
    Map<String, String>? videoOverrides,
    Map<String, String>? videoMatches,
  }) {
    return DownloadState(
      downloadedKeys: downloadedKeys ?? this.downloadedKeys,
      downloadingKeys: downloadingKeys ?? this.downloadingKeys,
      totalBytes: totalBytes ?? this.totalBytes,
      videoOverrides: videoOverrides ?? this.videoOverrides,
      videoMatches: videoMatches ?? this.videoMatches,
    );
  }
}

/// Manages Permanent Offline Downloads (`Documents/senritsu_downloads/`).
/// Files stored here are NEVER auto-cleared by LRU stream cache.
class DownloadController extends StateNotifier<DownloadState> {
  final Ref _ref;
  final SenritsuAudioHandler _audioHandler;
  final InnerTubeService _innerTube;

  DownloadController(
    this._ref,
    this._audioHandler,
    this._innerTube,
  ) : super(const DownloadState()) {
    _ref.listen<LibraryState>(
      libraryControllerProvider,
      (prev, next) {
        if (identical(prev?.videoOverrides, next.videoOverrides) &&
            identical(prev?.videoMatches, next.videoMatches)) {
          return;
        }
        state = state.copyWith(
          videoOverrides: next.videoOverrides,
          videoMatches: next.videoMatches,
        );
      },
      fireImmediately: true,
    );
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
    final resolved =
        await _ref.read(libraryControllerProvider.notifier).withVideoId(track);

    final vid = resolved.videoId;
    if (vid == null) return false;

    final key = _safeKey(vid);
    if (state.downloadedKeys.contains(key)) return true;
    if (state.downloadingKeys.contains(key)) return false;

    state = state.copyWith(
      downloadingKeys: {...state.downloadingKeys, key},
    );

    try {
      // Offline downloads are explicit and permanent: always normal quality.
      final stream = await _innerTube.resolveAudioStream(
        vid,
        pipedInstances: lib.pipedInstances,
        lowQuality: false,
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
    await _audioHandler.removeOfflineDownload(state.videoIdFor(track));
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
  );
});
