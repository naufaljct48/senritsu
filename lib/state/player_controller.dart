import 'dart:async';
import 'dart:math';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/models/lyric_line.dart';
import '../data/models/track.dart';
import '../data/services/audio_handler.dart';
import '../data/services/innertube_service.dart';
import '../data/services/lyrics_service.dart';
import 'library_controller.dart';
import 'providers.dart';
import 'theme_controller.dart';

enum SenritsuRepeatMode { off, all, one }

class PlayerUiState {
  final List<Track> queue;
  final int currentIndex;
  final bool isPlaying;
  final bool isBuffering;
  final bool isResolving;
  final Duration position;
  final Duration duration;
  final bool shuffle;
  final SenritsuRepeatMode repeatMode;
  final LyricsResult lyrics;
  final bool isLoadingLyrics;
  final List<Color> albumDarkPalette;
  final List<Color> albumLightPalette;
  final DateTime? sleepTimerEndsAt;
  final bool sleepAtEndOfTrack;
  final String? errorMessage;

  const PlayerUiState({
    this.queue = const [],
    this.currentIndex = -1,
    this.isPlaying = false,
    this.isBuffering = false,
    this.isResolving = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.shuffle = false,
    this.repeatMode = SenritsuRepeatMode.off,
    this.lyrics = const LyricsResult(synced: [], provider: 'none'),
    this.isLoadingLyrics = false,
    this.albumDarkPalette = const [
      Color(0xFF181C2A),
      Color(0xFF24293C),
      Color(0xFF282032),
      Color(0xFF141620),
    ],
    this.albumLightPalette = const [
      Color(0xFFF5EFE3),
      Color(0xFFE7EFE4),
      Color(0xFFEFE1D6),
      Color(0xFFF7F2E8),
    ],
    this.sleepTimerEndsAt,
    this.sleepAtEndOfTrack = false,
    this.errorMessage,
  });

  Track? get currentTrack =>
      currentIndex >= 0 && currentIndex < queue.length ? queue[currentIndex] : null;

  bool get hasSleepTimer => sleepTimerEndsAt != null || sleepAtEndOfTrack;

  PlayerUiState copyWith({
    List<Track>? queue,
    int? currentIndex,
    bool? isPlaying,
    bool? isBuffering,
    bool? isResolving,
    Duration? position,
    Duration? duration,
    bool? shuffle,
    SenritsuRepeatMode? repeatMode,
    LyricsResult? lyrics,
    bool? isLoadingLyrics,
    List<Color>? albumDarkPalette,
    List<Color>? albumLightPalette,
    DateTime? sleepTimerEndsAt,
    bool clearSleepTimer = false,
    bool? sleepAtEndOfTrack,
    String? errorMessage,
    bool clearError = false,
  }) {
    return PlayerUiState(
      queue: queue ?? this.queue,
      currentIndex: currentIndex ?? this.currentIndex,
      isPlaying: isPlaying ?? this.isPlaying,
      isBuffering: isBuffering ?? this.isBuffering,
      isResolving: isResolving ?? this.isResolving,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      shuffle: shuffle ?? this.shuffle,
      repeatMode: repeatMode ?? this.repeatMode,
      lyrics: lyrics ?? this.lyrics,
      isLoadingLyrics: isLoadingLyrics ?? this.isLoadingLyrics,
      albumDarkPalette: albumDarkPalette ?? this.albumDarkPalette,
      albumLightPalette: albumLightPalette ?? this.albumLightPalette,
      sleepTimerEndsAt:
          clearSleepTimer ? null : (sleepTimerEndsAt ?? this.sleepTimerEndsAt),
      sleepAtEndOfTrack: sleepAtEndOfTrack ?? this.sleepAtEndOfTrack,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

/// Shuffle picks the next track at random; keeping the pick made for the
/// pre-resolve makes the advance play the track that was pre-resolved.
class NextTrackPlanner {
  NextTrackPlanner([Random? rng]) : _rng = rng ?? Random();

  final Random _rng;
  int? _index;
  String? _trackId;

  void invalidate() {
    _index = null;
    _trackId = null;
  }

  int? nextIndex(PlayerUiState s) {
    final planned = _index;
    if (s.shuffle &&
        planned != null &&
        planned < s.queue.length &&
        planned != s.currentIndex &&
        s.queue[planned].id == _trackId) {
      return planned;
    }
    final next = _compute(s);
    _index = next;
    _trackId = next == null ? null : s.queue[next].id;
    return next;
  }

  int? _compute(PlayerUiState s) {
    if (s.queue.isEmpty) return null;
    if (s.shuffle && s.queue.length > 1) {
      int candidate;
      do {
        candidate = _rng.nextInt(s.queue.length);
      } while (candidate == s.currentIndex);
      return candidate;
    }
    if (s.currentIndex + 1 < s.queue.length) {
      return s.currentIndex + 1;
    }
    if (s.repeatMode == SenritsuRepeatMode.all) {
      return 0;
    }
    return null;
  }
}

class PlayerController extends StateNotifier<PlayerUiState> {
  final Ref _ref;
  final SenritsuAudioHandler _audioHandler;
  final InnerTubeService _innerTube;
  final LyricsService _lyrics;

  final List<StreamSubscription<dynamic>> _subs = [];
  final NextTrackPlanner _nextPlanner = NextTrackPlanner();
  late final AppLifecycleListener _lifecycle;
  Timer? _sleepTimer;
  String? _preResolvedForTrackId;
  String? _uiExtrasTrackId;
  bool _isAdvancing = false;
  DateTime _lastPositionEmit = DateTime.fromMillisecondsSinceEpoch(0);
  Duration _lastEmittedPosition = Duration.zero;

  PlayerController(
    this._ref,
    this._audioHandler,
    this._innerTube,
    this._lyrics,
  ) : super(const PlayerUiState()) {
    _lifecycle = AppLifecycleListener(onResume: _loadUiExtrasIfStale);
    _wireAudioCallbacks();
  }

  static bool get _isForeground {
    final s = WidgetsBinding.instance.lifecycleState;
    return s == null || s == AppLifecycleState.resumed;
  }

  /// Throttles position pushes into UI state: ~5/s in the foreground, at most
  /// 1/s otherwise. Track starts (zero) and seeks always go through at once.
  static bool shouldEmitPosition({
    required Duration position,
    required Duration lastEmitted,
    required Duration sinceLastEmit,
    required bool foreground,
  }) {
    if (position == Duration.zero) return true;
    // In the background normal progress between emits nears a second, so a
    // jump is measured against wall-clock progress there.
    final drift =
        position - lastEmitted - (foreground ? Duration.zero : sinceLastEmit);
    if (drift.abs() >= const Duration(milliseconds: 900)) return true;
    return sinceLastEmit >= Duration(milliseconds: foreground ? 200 : 1000);
  }

  void _wireAudioCallbacks() {
    _audioHandler.onSkipNext = skipToNext;
    _audioHandler.onSkipPrevious = skipToPrevious;
    _audioHandler.onTrackCompleted = _handleTrackCompleted;
    _audioHandler.onPlaybackError = (err) {
      if (!mounted) return;
      state = state.copyWith(isBuffering: false, isResolving: false, errorMessage: err);
    };

    _subs.add(
      _audioHandler.player.stream.playing.listen((playing) {
        if (!mounted) return;
        state = state.copyWith(isPlaying: playing);
      }),
    );

    _subs.add(
      _audioHandler.player.stream.buffering.listen((buffering) {
        if (!mounted) return;
        state = state.copyWith(isBuffering: buffering);
      }),
    );

    _subs.add(
      _audioHandler.player.stream.duration.listen((dur) {
        if (!mounted) return;
        if (dur > Duration.zero) {
          state = state.copyWith(duration: dur);
        }
      }),
    );

    _subs.add(
      _audioHandler.player.stream.position.listen((pos) {
        if (!mounted) return;
        final now = DateTime.now();
        if (shouldEmitPosition(
          position: pos,
          lastEmitted: _lastEmittedPosition,
          sinceLastEmit: now.difference(_lastPositionEmit),
          foreground: _isForeground,
        )) {
          _lastPositionEmit = now;
          _lastEmittedPosition = pos;
          state = state.copyWith(position: pos);
          _maybePreResolveNextTrack(pos);
        }
      }),
    );
  }

  /// Plays a single track immediately (replaces queue or starts radio queue).
  Future<void> playTrack(Track track, {List<Track>? contextQueue}) async {
    final queue = contextQueue != null && contextQueue.isNotEmpty
        ? List<Track>.from(contextQueue)
        : [track];
    var idx = queue.indexWhere((t) => t.id == track.id);
    if (idx < 0) {
      queue.insert(0, track);
      idx = 0;
    }
    state = state.copyWith(queue: queue, currentIndex: idx, clearError: true);
    await _loadAndPlayAtIndex(idx);
  }

  void addToQueue(Track track) {
    final updated = [...state.queue, track];
    state = state.copyWith(queue: updated);
    if (state.currentIndex < 0) {
      playTrack(track, contextQueue: updated);
    }
  }

  void playNextInQueue(Track track) {
    if (state.queue.isEmpty || state.currentIndex < 0) {
      playTrack(track);
      return;
    }
    final updated = List<Track>.from(state.queue);
    updated.insert(state.currentIndex + 1, track);
    state = state.copyWith(queue: updated);
  }

  void removeFromQueue(int index) {
    if (index < 0 || index >= state.queue.length || index == state.currentIndex) {
      return;
    }
    final updated = List<Track>.from(state.queue)..removeAt(index);
    final newIdx = index < state.currentIndex ? state.currentIndex - 1 : state.currentIndex;
    _preResolvedForTrackId = null;
    _nextPlanner.invalidate();
    state = state.copyWith(queue: updated, currentIndex: newIdx);
  }

  /// Computes the updated [currentIndex] after moving a queue item from [oldIndex]
  /// to [newIndex] (using Flutter's ReorderableListView index convention).
  static int computeReorderedCurrentIndex(
    int currentIndex,
    int oldIndex,
    int newIndex,
  ) {
    var target = newIndex;
    if (target > oldIndex) target -= 1;
    if (currentIndex == oldIndex) return target;
    if (oldIndex < currentIndex && target >= currentIndex) {
      return currentIndex - 1;
    }
    if (oldIndex > currentIndex && target <= currentIndex) {
      return currentIndex + 1;
    }
    return currentIndex;
  }

  /// Drag-to-reorder any track in the active queue without interrupting playback.
  void reorderQueue(int oldIndex, int newIndex) {
    if (oldIndex < 0 ||
        oldIndex >= state.queue.length ||
        newIndex < 0 ||
        newIndex > state.queue.length) {
      return;
    }
    var target = newIndex;
    if (target > oldIndex) target -= 1;
    if (oldIndex == target) return;

    final updated = List<Track>.from(state.queue);
    final moved = updated.removeAt(oldIndex);
    updated.insert(target, moved);

    final nextCurrent = computeReorderedCurrentIndex(
      state.currentIndex,
      oldIndex,
      newIndex,
    );
    _preResolvedForTrackId = null;
    _nextPlanner.invalidate();
    state = state.copyWith(queue: updated, currentIndex: nextCurrent);
  }

  /// Clears all upcoming tracks after the currently playing track.
  void clearUpNext() {
    if (state.currentIndex < 0 ||
        state.currentIndex >= state.queue.length - 1) {
      return;
    }
    final kept = state.queue.sublist(0, state.currentIndex + 1);
    _preResolvedForTrackId = null;
    _nextPlanner.invalidate();
    state = state.copyWith(queue: kept);
  }

  Future<void> jumpToQueueIndex(int index) async {
    if (index < 0 || index >= state.queue.length) return;
    state = state.copyWith(currentIndex: index, clearError: true);
    await _loadAndPlayAtIndex(index);
  }

  Future<void> togglePlayPause() async {
    if (state.isPlaying) {
      await _audioHandler.pause();
    } else {
      await _audioHandler.play();
    }
  }

  Future<void> seek(Duration position) async {
    final maxDur = state.duration > Duration.zero ? state.duration : position;
    final clamped = Duration(
      milliseconds: position.inMilliseconds.clamp(0, maxDur.inMilliseconds),
    );
    state = state.copyWith(position: clamped);
    await _audioHandler.seek(clamped);
  }

  Future<void> seekBy(Duration delta) => seek(state.position + delta);

  void toggleShuffle() {
    _nextPlanner.invalidate();
    state = state.copyWith(shuffle: !state.shuffle);
  }

  void cycleRepeatMode() {
    final next = switch (state.repeatMode) {
      SenritsuRepeatMode.off => SenritsuRepeatMode.all,
      SenritsuRepeatMode.all => SenritsuRepeatMode.one,
      SenritsuRepeatMode.one => SenritsuRepeatMode.off,
    };
    _nextPlanner.invalidate();
    state = state.copyWith(repeatMode: next);
  }

  Future<void> skipToNext() async {
    if (_isAdvancing || state.queue.isEmpty) return;
    _isAdvancing = true;
    try {
      final nextIdx = _computeNextIndex();
      if (nextIdx != null) {
        state = state.copyWith(currentIndex: nextIdx, clearError: true);
        await _loadAndPlayAtIndex(nextIdx);
        return;
      }

      // Smart Auto-Queue (YT Music Up Next radio)
      final autoQueue = _ref.read(themeControllerProvider).autoQueueEnabled;
      final currentVideoId = state.currentTrack?.videoId;
      if (autoQueue && currentVideoId != null) {
        final related = await _innerTube.fetchRelatedTracks(currentVideoId, limit: 8);
        final existingIds = state.queue.map((t) => t.id).toSet();
        final fresh = related.where((t) => !existingIds.contains(t.id)).toList();
        if (fresh.isNotEmpty) {
          final updatedQueue = [...state.queue, ...fresh];
          final next = state.queue.length;
          state = state.copyWith(queue: updatedQueue, currentIndex: next);
          await _loadAndPlayAtIndex(next);
        }
      }
    } finally {
      _isAdvancing = false;
    }
  }

  Future<void> skipToPrevious() async {
    if (state.queue.isEmpty) return;
    if (state.position.inSeconds > 3) {
      await seek(Duration.zero);
      return;
    }
    final prevIdx = state.currentIndex > 0
        ? state.currentIndex - 1
        : (state.repeatMode == SenritsuRepeatMode.all ? state.queue.length - 1 : 0);
    state = state.copyWith(currentIndex: prevIdx, clearError: true);
    await _loadAndPlayAtIndex(prevIdx);
  }

  void setSleepTimer(Duration? duration, {bool endOfTrack = false}) {
    _sleepTimer?.cancel();
    _sleepTimer = null;

    if (endOfTrack) {
      state = state.copyWith(clearSleepTimer: true, sleepAtEndOfTrack: true);
      return;
    }

    if (duration == null) {
      state = state.copyWith(clearSleepTimer: true, sleepAtEndOfTrack: false);
      return;
    }

    final target = DateTime.now().add(duration);
    state = state.copyWith(sleepTimerEndsAt: target, sleepAtEndOfTrack: false);
    _sleepTimer = Timer(duration, () async {
      await _audioHandler.pause();
      if (mounted) {
        state = state.copyWith(clearSleepTimer: true, sleepAtEndOfTrack: false);
      }
    });
  }

  /// Manual Audio Match Switcher: override which YouTube video plays for the current track.
  Future<void> switchAudioMatch(Track alternateYtTrack) async {
    final current = state.currentTrack;
    final newVideoId = alternateYtTrack.videoId;
    if (current == null || newVideoId == null) return;

    await _ref
        .read(libraryControllerProvider.notifier)
        .saveVideoOverride(current.id, newVideoId);

    final patched = current.copyWith(videoId: newVideoId);
    final updatedQueue = List<Track>.from(state.queue);
    updatedQueue[state.currentIndex] = patched;
    state = state.copyWith(queue: updatedQueue);

    final resumePos = state.position;
    await _loadAndPlayAtIndex(state.currentIndex, seekAfterOpen: resumePos);
  }

  Future<void> _handleTrackCompleted() async {
    if (state.sleepAtEndOfTrack) {
      state = state.copyWith(sleepAtEndOfTrack: false, clearSleepTimer: true);
      await _audioHandler.pause();
      return;
    }
    if (state.repeatMode == SenritsuRepeatMode.one) {
      await seek(Duration.zero);
      await _audioHandler.play();
      return;
    }
    await skipToNext();
  }

  int? _computeNextIndex() => _nextPlanner.nextIndex(state);

  Future<void> _loadAndPlayAtIndex(
    int index, {
    Duration? seekAfterOpen,
  }) async {
    if (index < 0 || index >= state.queue.length) return;
    final rawTrack = state.queue[index];
    _preResolvedForTrackId = null;
    _nextPlanner.invalidate();

    state = state.copyWith(
      isResolving: true,
      position: Duration.zero,
      duration: rawTrack.duration,
      lyrics: const LyricsResult(synced: [], provider: 'none'),
      isLoadingLyrics: true,
      clearError: true,
    );

    _uiExtrasTrackId = null;
    if (_isForeground) _loadUiExtras(rawTrack);

    try {
      final lib = _ref.read(libraryControllerProvider);
      // Manual override, known match, or a Spotify -> YouTube search.
      final resolvedTrack = await _ref
          .read(libraryControllerProvider.notifier)
          .withVideoId(rawTrack);

      if (resolvedTrack.videoId == null) {
        state = state.copyWith(
          isResolving: false,
          errorMessage: 'No audio source found for "${rawTrack.title}".',
        );
        return;
      }

      // Persist resolved videoId back into queue slot
      if (index < state.queue.length && state.queue[index].id == rawTrack.id) {
        final q = List<Track>.from(state.queue);
        q[index] = resolvedTrack;
        state = state.copyWith(queue: q);
      }

      final dataSaver = await _ref.read(dataSaverPolicyProvider).isActive();

      Future<void> finishOpen() async {
        if (seekAfterOpen != null && seekAfterOpen > Duration.zero) {
          await _audioHandler.seek(seekAfterOpen);
        }
        state = state.copyWith(isResolving: false);
        unawaited(
          _ref.read(libraryControllerProvider.notifier).recordRecent(resolvedTrack),
        );
      }

      // Fast-path: if already downloaded in local cache, play instantly with 0 network!
      final playedCached = await _audioHandler.playFromCacheIfAvailable(
        resolvedTrack,
        allowLowQuality: dataSaver,
      );
      if (playedCached) {
        await finishOpen();
        return;
      }

      ResolvedAudioStream? resolvedStream;
      Object? resolveError;
      try {
        resolvedStream = await _innerTube.resolveAudioStream(
          resolvedTrack.videoId!,
          pipedInstances: lib.pipedInstances,
          lowQuality: dataSaver,
        );
      } catch (e) {
        resolveError = e;
      }

      if (resolvedStream == null) {
        // Usually no network: a saver-quality local file beats no playback.
        if (!dataSaver &&
            await _audioHandler.playFromCacheIfAvailable(
              resolvedTrack,
              allowLowQuality: true,
            )) {
          await finishOpen();
          return;
        }
        state = state.copyWith(
          isResolving: false,
          errorMessage: resolveError != null
              ? 'Playback error: $resolveError'
              : 'No audio-only stream for this track. Check your connection, '
                  'or turn on Video Fallback in Settings.',
        );
        return;
      }

      await _audioHandler.playResolvedTrack(
        resolvedTrack,
        resolvedStream.url,
        httpHeaders: resolvedStream.headers,
        lowQuality: resolvedStream.lowQuality,
      );
      await finishOpen();
    } catch (e) {
      state = state.copyWith(
        isResolving: false,
        errorMessage: 'Playback error: $e',
      );
    }
  }

  /// Crucial for iOS Background Playback:
  /// Pre-resolves the next track's YouTube stream URL at 65% playback so
  /// switching tracks while locked is instant and never triggers iOS suspension.
  void _maybePreResolveNextTrack(Duration pos) {
    final current = state.currentTrack;
    final dur = state.duration;
    if (current == null || dur.inSeconds < 10) return;
    if (_preResolvedForTrackId == current.id) return;

    if (pos.inMilliseconds / dur.inMilliseconds >= 0.65) {
      _preResolvedForTrackId = current.id;
      unawaited(_preResolveUpcoming());
    }
  }

  Future<void> _preResolveUpcoming() async {
    final nextIdx = _computeNextIndex();
    final queued = nextIdx == null ? null : state.queue[nextIdx];
    final lib = _ref.read(libraryControllerProvider);
    final dataSaver = await _ref.read(dataSaverPolicyProvider).isActive();
    if (nextIdx != null && queued != null) {
      final nextTrack = await _ref
          .read(libraryControllerProvider.notifier)
          .withVideoId(queued);
      final vid = nextTrack.videoId;
      if (vid == null) return;
      if (queued.videoId == null &&
          mounted &&
          nextIdx < state.queue.length &&
          state.queue[nextIdx].id == queued.id) {
        final q = List<Track>.from(state.queue);
        q[nextIdx] = nextTrack;
        state = state.copyWith(queue: q);
      }
      await _preResolveUnlessCached(vid, lib.pipedInstances, dataSaver);
      return;
    }

    // Also pre-warm Up Next radio if at end of queue
    final autoQueue = _ref.read(themeControllerProvider).autoQueueEnabled;
    final curVid = state.currentTrack?.videoId;
    if (autoQueue && curVid != null) {
      final related = await _innerTube.fetchRelatedTracks(curVid, limit: 3);
      if (related.isNotEmpty && related.first.videoId != null) {
        await _preResolveUnlessCached(
          related.first.videoId!,
          lib.pipedInstances,
          dataSaver,
        );
      }
    }
  }

  Future<void> _preResolveUnlessCached(
    String videoId,
    List<String> pipedInstances,
    bool dataSaver,
  ) async {
    if (await _audioHandler.isTrackCached(videoId, allowLowQuality: dataSaver)) {
      return;
    }
    await _innerTube.preResolve(
      videoId,
      pipedInstances: pipedInstances,
      lowQuality: dataSaver,
    );
  }

  void _loadUiExtras(Track track) {
    _uiExtrasTrackId = track.id;
    unawaited(_extractWatercolorPalette(track.artworkUrl));
    unawaited(_loadLyrics(track));
  }

  /// Palette and lyrics are skipped while the app is not visible.
  void _loadUiExtrasIfStale() {
    final track = state.currentTrack;
    if (mounted && track != null && _uiExtrasTrackId != track.id) {
      _loadUiExtras(track);
    }
  }

  Future<void> _loadLyrics(Track track) async {
    final result = await _lyrics.fetchLyrics(track);
    if (!mounted || state.currentTrack?.id != track.id) return;
    state = state.copyWith(lyrics: result, isLoadingLyrics: false);

    // Enrich Japanese/Korean/Chinese lyrics with 1-to-1 Romanization asynchronously
    if (!result.isEmpty) {
      final romanizer = _ref.read(romanizerServiceProvider);
      final enriched = await romanizer.romanizeLyrics(
        result,
        contextHint: '${track.title} ${track.artist}',
      );
      if (!mounted || state.currentTrack?.id != track.id) return;
      if (enriched.hasAnyRomanized) {
        state = state.copyWith(lyrics: enriched);
      }
    }
  }

  /// Extracts a calm, watercolor-softened Ghibli/Lo-fi palette from album art.
  Future<void> _extractWatercolorPalette(String? artworkUrl) async {
    if (artworkUrl == null || artworkUrl.isEmpty) return;
    try {
      // fromImageProvider samples at most 112 px anyway; resizing at decode
      // keeps the full-size cover out of memory.
      final provider = ResizeImage(
        CachedNetworkImageProvider(artworkUrl),
        width: 112,
        height: 112,
        policy: ResizeImagePolicy.fit,
      );
      final darkScheme = await ColorScheme.fromImageProvider(
        provider: provider,
        brightness: Brightness.dark,
      );
      final lightScheme = await ColorScheme.fromImageProvider(
        provider: provider,
        brightness: Brightness.light,
      );

      if (!mounted) return;

      // Soften saturation & blend toward cozy slate / warm washi so it stays calm
      Color softenDark(Color c) =>
          Color.lerp(const Color(0xFF151823), c, 0.42)!;
      Color softenLight(Color c) =>
          Color.lerp(const Color(0xFFF6F1E7), c, 0.28)!;

      state = state.copyWith(
        albumDarkPalette: [
          softenDark(darkScheme.primaryContainer),
          softenDark(darkScheme.secondaryContainer),
          softenDark(darkScheme.tertiaryContainer),
          const Color(0xFF141620),
        ],
        albumLightPalette: [
          softenLight(lightScheme.primaryContainer),
          softenLight(lightScheme.secondaryContainer),
          softenLight(lightScheme.tertiaryContainer),
          const Color(0xFFF6F1E7),
        ],
      );
    } catch (_) {}
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _sleepTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }
}

final playerControllerProvider =
    StateNotifierProvider<PlayerController, PlayerUiState>((ref) {
  return PlayerController(
    ref,
    ref.read(audioHandlerProvider),
    ref.read(innerTubeServiceProvider),
    ref.read(lyricsServiceProvider),
  );
});
