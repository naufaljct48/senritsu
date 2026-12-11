import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import '../core/app_log.dart';
import '../data/models/track.dart';
import '../data/services/audio_handler.dart';
import '../data/services/innertube_service.dart';
import '../data/storage/local_storage.dart';
import 'library_controller.dart';
import 'providers.dart';

/// File-name key of a download, matching the audio handler's on-disk naming.
String downloadKey(String videoId) =>
    videoId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

String _entryKey(Track t) => downloadKey(t.videoId ?? t.id);

/// [track] (with `videoId` set) goes first; any older entry for the same
/// video id is dropped.
List<Track> addDownloadedTrack(List<Track> index, Track track) {
  final key = _entryKey(track);
  return [track, ...index.where((t) => _entryKey(t) != key)];
}

Track placeholderDownload(String videoId) => Track(
      id: videoId,
      videoId: videoId,
      title: 'Unknown track',
      artist: videoId,
      duration: Duration.zero,
      source: TrackSource.youtubeMusic,
    );

/// Matches the persisted [index] against the files on disk ([fileKeys]).
/// `persisted` is what should be stored; `visible` adds placeholders for
/// files no library track is known for, which are never stored so a later
/// library match replaces them.
({List<Track> persisted, List<Track> visible}) reconcileDownloads({
  required List<Track> index,
  required Set<String> fileKeys,
  required Iterable<Track> library,
  Map<String, String> overrides = const {},
  Map<String, String> matches = const {},
}) {
  final persisted = <Track>[];
  final seen = <String>{};
  for (final t in index) {
    final key = _entryKey(t);
    if (fileKeys.contains(key) && seen.add(key)) persisted.add(t);
  }
  final orphans = fileKeys.difference(seen);
  if (orphans.isEmpty) return (persisted: persisted, visible: persisted);

  final found = <String, Track>{};
  for (final t in library) {
    final vid = knownVideoId(t, overrides: overrides, matches: matches);
    if (vid == null) continue;
    final key = downloadKey(vid);
    if (orphans.contains(key)) {
      found.putIfAbsent(
        key,
        () => vid == t.videoId ? t : t.copyWith(videoId: vid),
      );
    }
  }
  final placeholders = <Track>[];
  for (final key in orphans) {
    final match = found[key];
    if (match != null) {
      persisted.add(match);
    } else {
      placeholders.add(placeholderDownload(key));
    }
  }
  return (persisted: persisted, visible: [...persisted, ...placeholders]);
}

class DownloadState {
  final Set<String> downloadedKeys;
  final Set<String> downloadingKeys;
  final int totalBytes;
  final Map<String, String> videoOverrides;
  final Map<String, String> videoMatches;

  /// Downloaded tracks, newest first.
  final List<Track> downloadedTracks;

  const DownloadState({
    this.downloadedKeys = const {},
    this.downloadingKeys = const {},
    this.totalBytes = 0,
    this.videoOverrides = const {},
    this.videoMatches = const {},
    this.downloadedTracks = const [],
  });

  String videoIdFor(Track track) =>
      knownVideoId(track, overrides: videoOverrides, matches: videoMatches) ??
      track.id;

  String _keyFor(Track track) => downloadKey(videoIdFor(track));

  bool isDownloaded(Track track) => downloadedKeys.contains(_keyFor(track));
  bool isDownloading(Track track) => downloadingKeys.contains(_keyFor(track));

  DownloadState copyWith({
    Set<String>? downloadedKeys,
    Set<String>? downloadingKeys,
    int? totalBytes,
    Map<String, String>? videoOverrides,
    Map<String, String>? videoMatches,
    List<Track>? downloadedTracks,
  }) {
    return DownloadState(
      downloadedKeys: downloadedKeys ?? this.downloadedKeys,
      downloadingKeys: downloadingKeys ?? this.downloadingKeys,
      totalBytes: totalBytes ?? this.totalBytes,
      videoOverrides: videoOverrides ?? this.videoOverrides,
      videoMatches: videoMatches ?? this.videoMatches,
      downloadedTracks: downloadedTracks ?? this.downloadedTracks,
    );
  }
}

/// Manages Permanent Offline Downloads (`Documents/senritsu_downloads/`).
/// Files stored here are NEVER auto-cleared by LRU stream cache.
class DownloadController extends StateNotifier<DownloadState> {
  final Ref _ref;
  final SenritsuAudioHandler _audioHandler;
  final InnerTubeService _innerTube;

  List<Track> _index = const [];
  Future<void>? _indexLoad;
  bool _hasPlaceholders = false;
  Future<void> _queue = Future.value();

  DownloadController(
    this._ref,
    this._audioHandler,
    this._innerTube,
  ) : super(const DownloadState()) {
    _ref.listen<LibraryState>(
      libraryControllerProvider,
      (prev, next) {
        final idsChanged = !identical(prev?.videoOverrides, next.videoOverrides) ||
            !identical(prev?.videoMatches, next.videoMatches);
        if (idsChanged) {
          state = state.copyWith(
            videoOverrides: next.videoOverrides,
            videoMatches: next.videoMatches,
          );
        }
        // The library hydrates after startup; re-match unknown files in
        // memory against the last disk listing instead of re-reading disk.
        if (_hasPlaceholders &&
            (idsChanged ||
                !identical(prev?.likedTracks, next.likedTracks) ||
                !identical(prev?.playlists, next.playlists) ||
                !identical(prev?.recentTracks, next.recentTracks))) {
          _reconcile();
        }
      },
      fireImmediately: true,
    );
    refresh();
  }

  LocalStorage get _storage => _ref.read(localStorageProvider);

  Future<void> _ensureIndex() => _indexLoad ??=
      _storage.getDownloadedTracks().then((tracks) => _index = tracks);

  // Index edits and disk listings run one at a time: a listing taken before a
  // concurrent download finished would otherwise drop that download's entry.
  Future<void> _serial(Future<void> Function() task) {
    final run = _queue.then((_) => task());
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<void> refresh() => _serial(_refreshNow);

  Future<void> _refreshNow() async {
    if (!mounted) return;
    await _ensureIndex();
    final ids = await _audioHandler.listDownloadedIds();
    final (bytes, _) = await _audioHandler.getDownloadsStats();
    if (!mounted) return;
    state = state.copyWith(downloadedKeys: ids, totalBytes: bytes);
    _reconcile();
  }

  void _reconcile() {
    final lib = _ref.read(libraryControllerProvider);
    final result = reconcileDownloads(
      index: _index,
      fileKeys: state.downloadedKeys,
      library: [
        ...lib.likedTracks,
        for (final p in lib.playlists) ...p.tracks,
        ...lib.recentTracks,
      ],
      overrides: lib.videoOverrides,
      matches: lib.videoMatches,
    );
    _hasPlaceholders = result.visible.length > result.persisted.length;
    if (!listEquals(result.persisted, _index)) {
      _index = result.persisted;
      unawaited(_storage.saveDownloadedTracks(_index));
    }
    state = state.copyWith(downloadedTracks: result.visible);
  }

  Future<bool> downloadTrack(Track track) async {
    final lib = _ref.read(libraryControllerProvider);
    final resolved =
        await _ref.read(libraryControllerProvider.notifier).withVideoId(track);

    final vid = resolved.videoId;
    if (vid == null) {
      logEvent(
        'download',
        'failed id=${track.id} title="${track.title}" reason=noVideoId',
      );
      return false;
    }

    final key = downloadKey(vid);
    if (state.downloadedKeys.contains(key)) return true;
    if (state.downloadingKeys.contains(key)) return false;

    logEvent('download', 'start vid=$vid title="${resolved.title}"');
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
      if (stream == null) {
        logEvent('download', 'failed vid=$vid reason=noStream');
        return false;
      }

      final ok = await _audioHandler.downloadTrackOffline(
        videoId: vid,
        upstreamUrl: stream.url,
        headers: stream.headers,
      );
      if (ok) {
        logEvent('download', 'success vid=$vid title="${resolved.title}"');
      } else {
        final reason =
            _audioHandler.streamFailureFor(vid)?.name ?? 'downloadError';
        logEvent('download', 'failed vid=$vid reason=$reason');
      }
      await _serial(() async {
        if (!mounted) return;
        if (ok) {
          await _ensureIndex();
          if (!mounted) return;
          _index = addDownloadedTrack(_index, resolved);
          await _storage.saveDownloadedTracks(_index);
        }
        await _refreshNow();
      });
      if (ok && mounted) {
        unawaited(
          _ref
              .read(lyricsServiceProvider)
              .fetchLyrics(resolved)
              .then<void>((_) {}, onError: (_) {}),
        );
      }
      return ok;
    } catch (e) {
      logEvent('download', 'failed vid=$vid err=${sanitizeLogError(e)}');
      rethrow;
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

  Future<void> removeDownload(Track track) =>
      removeDownloadById(state.videoIdFor(track));

  /// Deletes by the stored video id, which may differ from what
  /// [removeDownload] resolves if the audio source was changed afterwards.
  Future<void> removeDownloadById(String videoId) => _serial(() async {
        await _audioHandler.removeOfflineDownload(videoId);
        if (!mounted) return;
        await _ensureIndex();
        if (!mounted) return;
        final key = downloadKey(videoId);
        _index = _index.where((t) => _entryKey(t) != key).toList();
        await _storage.saveDownloadedTracks(_index);
        await _refreshNow();
        logEvent('download', 'removed vid=$videoId');
      });

  Future<void> clearAllDownloads() => _serial(() async {
        await _audioHandler.clearAllDownloads();
        if (!mounted) return;
        await _ensureIndex();
        if (!mounted) return;
        _index = const [];
        await _storage.saveDownloadedTracks(_index);
        await _refreshNow();
        logEvent('download', 'clearedAll');
      });
}

final downloadControllerProvider =
    StateNotifierProvider<DownloadController, DownloadState>((ref) {
  return DownloadController(
    ref,
    ref.read(audioHandlerProvider),
    ref.read(innerTubeServiceProvider),
  );
});
