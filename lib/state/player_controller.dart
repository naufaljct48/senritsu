import 'dart:async';
import 'dart:math';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import '../core/app_log.dart';
import '../data/models/lyric_line.dart';
import '../data/models/track.dart';
import '../data/services/audio_handler.dart';
import '../data/services/innertube_service.dart';
import '../data/services/local_stream_proxy.dart';
import '../data/services/lyrics_service.dart';
import '../data/services/radio_queue.dart';
import '../data/storage/local_storage.dart';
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

/// One automatic retry per track load; a new load resets it and makes any
/// retry still running for the old load stale.
class PlaybackRetryGate {
  int _load = 0;
  int? _claimedLoad;
  bool _inFlight = false;

  int get load => _load;

  /// A retry has been claimed and has not opened the track again yet.
  bool get retrying => _inFlight;

  void beginLoad() {
    _load++;
    _inFlight = false;
  }

  bool isCurrent(int load) => load == _load;

  /// True at most once per load.
  bool tryClaim() {
    if (_claimedLoad == _load) return false;
    _claimedLoad = _load;
    _inFlight = true;
    return true;
  }

  void finish(int load) {
    if (load == _load) _inFlight = false;
  }
}

/// Validated session snapshot ready to place into [PlayerUiState] paused.
class RestoredPlaybackSession {
  final List<Track> queue;
  final int currentIndex;
  final Duration position;
  final Duration duration;
  final bool shuffle;
  final SenritsuRepeatMode repeatMode;
  final SavedPlaybackState rawState;

  const RestoredPlaybackSession({
    required this.queue,
    required this.currentIndex,
    required this.position,
    required this.duration,
    required this.shuffle,
    required this.repeatMode,
    required this.rawState,
  });

  static RestoredPlaybackSession? tryBuild(
    List<Track>? queue,
    SavedPlaybackState? saved,
  ) {
    if (queue == null || saved == null || queue.isEmpty) return null;
    if (saved.index < 0 || saved.index >= queue.length) return null;
    final track = queue[saved.index];
    if (track.id != saved.trackId) return null;
    final repeatMode = SenritsuRepeatMode.values
        .where((m) => m.name == saved.repeatMode)
        .firstOrNull;
    if (repeatMode == null) return null;
    final duration =
        track.duration > Duration.zero ? track.duration : Duration.zero;
    return RestoredPlaybackSession(
      queue: List<Track>.unmodifiable(queue),
      currentIndex: saved.index,
      position: PlaybackSessionTracker.clampRestoredPosition(
        saved.positionMs,
        duration,
      ),
      duration: duration,
      shuffle: saved.shuffle,
      repeatMode: repeatMode,
      rawState: saved,
    );
  }
}

/// Persists queue contents only when tracks change and cursor state only when
/// fields change, throttling periodic playing writes to [saveInterval].
class PlaybackSessionTracker {
  static const saveInterval = Duration(seconds: 10);
  static const endResetWindow = Duration(seconds: 3);
  static const maxUnknownDurationPosition = Duration(hours: 12);

  final LocalStorage _storage;
  final DateTime Function() _now;

  List<Track>? _savedQueue;
  SavedPlaybackState? _savedState;
  DateTime? _lastStateSaveAt;
  bool _hasPersisted = false;
  Future<void> _writeChain = Future.value();

  PlaybackSessionTracker(this._storage, {DateTime Function()? now})
      : _now = now ?? DateTime.now;

  static Duration clampRestoredPosition(int positionMs, Duration trackDuration) {
    if (positionMs <= 0) return Duration.zero;
    final pos = Duration(milliseconds: positionMs);
    if (trackDuration > Duration.zero) {
      if (trackDuration <= endResetWindow ||
          pos >= trackDuration - endResetWindow) {
        return Duration.zero;
      }
      return pos;
    }
    return pos > maxUnknownDurationPosition ? Duration.zero : pos;
  }

  void seed(RestoredPlaybackSession session) {
    _savedQueue = session.queue;
    _savedState = session.rawState;
    _lastStateSaveAt = _now();
    _hasPersisted = true;
  }

  /// Shifts the periodic throttle window forward without writing (used when
  /// playback opens or unpauses so an initial stale tick cannot flush early).
  void resetPeriodicClock() {
    _lastStateSaveAt = _now();
  }

  Future<void> save(
    PlayerUiState s, {
    bool periodic = false,
    String? radioSeedVideoId,
  }) {
    final track = s.currentTrack;
    if (track == null) {
      if (!_hasPersisted) return Future.value();
      _savedQueue = null;
      _savedState = null;
      _lastStateSaveAt = null;
      _hasPersisted = false;
      return _enqueue(_storage.clearPlaybackSession);
    }

    final now = _now();
    if (periodic) {
      final last = _lastStateSaveAt;
      if (last != null && now.difference(last) < saveInterval) {
        return Future.value();
      }
    }

    final nextState = SavedPlaybackState(
      index: s.currentIndex,
      trackId: track.id,
      positionMs: max(0, s.position.inMilliseconds),
      shuffle: s.shuffle,
      repeatMode: s.repeatMode.name,
      radioSeedVideoId: radioSeedVideoId,
    );

    final writeQueue = !_sameQueue(_savedQueue, s.queue);
    final writeState = nextState != _savedState;
    if (!writeQueue) {
      _savedQueue = s.queue;
    }
    if (!writeQueue && !writeState) return Future.value();

    List<Track>? queueSnapshot;
    if (writeQueue) {
      // Keep the caller's list reference for O(1) identical checks on ticks,
      // and hand storage a snapshot so async serialization stays isolated.
      _savedQueue = s.queue;
      queueSnapshot = List<Track>.of(s.queue);
    }
    SavedPlaybackState? stateToWrite;
    if (writeState) {
      _savedState = nextState;
      _lastStateSaveAt = now;
      stateToWrite = nextState;
    }
    _hasPersisted = true;
    return _enqueue(() async {
      if (queueSnapshot != null) {
        await _storage.savePlaybackQueue(queueSnapshot);
      }
      if (stateToWrite != null) {
        await _storage.savePlaybackState(stateToWrite);
      }
    });
  }

  Future<void> _enqueue(Future<void> Function() op) {
    final next = _writeChain.then((_) => op());
    _writeChain = next.catchError((Object _) {});
    return next;
  }

  static bool _sameQueue(List<Track>? a, List<Track> b) {
    if (identical(a, b)) return true;
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x.id != y.id ||
          x.title != y.title ||
          x.artist != y.artist ||
          x.album != y.album ||
          x.artworkUrl != y.artworkUrl ||
          x.duration != y.duration ||
          x.source != y.source ||
          x.videoId != y.videoId ||
          x.spotifyId != y.spotifyId ||
          x.isrc != y.isrc) {
        return false;
      }
    }
    return true;
  }
}

class PlayerController extends StateNotifier<PlayerUiState> {
  final Ref _ref;
  final SenritsuAudioHandler _audioHandler;
  final InnerTubeService _innerTube;
  final LyricsService _lyrics;
  final LocalStorage _storage;

  final List<StreamSubscription<dynamic>> _subs = [];
  final NextTrackPlanner _nextPlanner = NextTrackPlanner();
  final PlaybackRetryGate _retryGate = PlaybackRetryGate();
  static const int _maxAutomaticAdvanceLoads = 3;
  // Until beforeOpen runs, engine events still describe the previous song.
  int? _openedLoad;
  // Automatic-advance state for the currently opened load, used to continue
  // advancing if a pre-resolved track fails before any sound plays.
  int? _autoAdvanceLoad;
  int _autoAdvanceLoadsUsed = 0;
  int? _autoAdvanceActiveLoad;
  bool get _isAutoAdvanceLoading => _autoAdvanceActiveLoad == _retryGate.load;
  Set<Track> _autoAdvanceTriedTracks = Set<Track>.identity();
  bool _heardSoundOnCurrentLoad = false;
  bool get _acceptPlayerEvents =>
      mounted &&
      _openedLoad == _retryGate.load &&
      _pendingRestorePosition == null &&
      state.errorMessage == null;
  late final PlaybackSessionTracker _session;
  late final AppLifecycleListener _lifecycle;
  Timer? _sleepTimer;
  Duration? _pendingRestorePosition;
  @visibleForTesting
  static Duration preResolveRetryDelay = const Duration(seconds: 20);
  static const int _maxPreResolvesPerSong = 8;
  String? _preResolvedForTrackId;
  bool _preResolveInFlight = false;
  bool _preResolveDone = false;
  DateTime? _preResolveRetryAfter;
  int _preResolveAttempts = 0;
  int _preResolveEpoch = 0;
  String? _uiExtrasTrackId;
  static const int _initialRadioCount = 18;
  static const int _refillRadioCount = 15;
  static const int _radioRefillThreshold = 2;
  static const int maxRadioHistoryBehind = 40;
  static const int _maxRetiredRadioHistory = 100;

  bool _radioMode = false;
  bool _lastRadioFillFailed = false;
  int _radioEpoch = 0;
  int _radioFillEpoch = -1;
  String? _radioPlaylistId;
  String? _radioContinuation;
  /// Video the radio epoch started from; every fresh radio page is seeded here.
  String? _radioSeedVideoId;
  /// Filtered radio candidates not yet appended (official tracks / user uploads).
  List<Track> _radioOfficialBuffer = [];
  List<Track> _radioUploadBuffer = [];
  Future<void>? _radioFillFuture;
  final List<Track> _trimmedRadioHistory = [];
  int _pendingRadioSkips = 0;
  DateTime _lastPositionEmit = DateTime.fromMillisecondsSinceEpoch(0);
  Duration _lastEmittedPosition = Duration.zero;

  PlayerController(
    this._ref,
    this._audioHandler,
    this._innerTube,
    this._lyrics,
    this._storage,
  ) : super(const PlayerUiState()) {
    _session = PlaybackSessionTracker(_storage);
    _lifecycle = AppLifecycleListener(
      onStateChange: _handleLifecycleStateChange,
    );
    _wireAudioCallbacks();
    unawaited(_restoreSession());
  }

  void _saveSession() => unawaited(
        _session
            .save(state, radioSeedVideoId: _radioMode ? _radioSeedVideoId : null)
            .catchError((Object _) {}),
      );

  bool get _canApplyRestore =>
      _retryGate.load == 0 &&
      state.queue.isEmpty &&
      state.currentIndex < 0 &&
      !state.isPlaying &&
      !_audioHandler.player.state.playing;

  static String _restoreDropReason(
    List<Track>? queue,
    SavedPlaybackState? saved,
  ) {
    if (queue == null || saved == null) return 'empty';
    if (queue.isEmpty) return 'emptyQueue';
    if (saved.index < 0 || saved.index >= queue.length) {
      return 'indexOutOfRange(${saved.index}/${queue.length})';
    }
    if (queue[saved.index].id != saved.trackId) return 'trackIdMismatch';
    final hasMode =
        SenritsuRepeatMode.values.any((m) => m.name == saved.repeatMode);
    if (!hasMode) return 'invalidRepeatMode(${saved.repeatMode})';
    return 'invalid';
  }

  void _resetRadio({required bool enabled}) {
    _pendingRadioSkips = 0;
    _radioEpoch++;
    _radioMode = enabled;
    _lastRadioFillFailed = false;
    _radioPlaylistId = null;
    _radioContinuation = null;
    _radioSeedVideoId = null;
    _radioOfficialBuffer = [];
    _radioUploadBuffer = [];
    _radioFillFuture = null;
    _radioFillEpoch = -1;
    _trimmedRadioHistory.clear();
  }

  /// Appends deduplicated YouTube Music radio tracks in the background,
  /// coalescing concurrent requests for the same queue epoch.
  Future<void> _fillRadioQueue(
    String seedVideoId, {
    required int epoch,
    required int targetCount,
    bool enableRadio = false,
  }) {
    if (!mounted || epoch != _radioEpoch) return Future<void>.value();
    if (!_ref.read(themeControllerProvider).autoQueueEnabled) {
      return Future<void>.value();
    }
    if (_radioFillFuture != null && _radioFillEpoch == epoch) {
      return _radioFillFuture!;
    }
    _radioFillEpoch = epoch;
    final future = _runRadioFill(
      seedVideoId,
      epoch: epoch,
      targetCount: targetCount,
      enableRadio: enableRadio,
    );
    _radioFillFuture = future;
    return future.whenComplete(() {
      if (identical(_radioFillFuture, future)) {
        _radioFillFuture = null;
        _radioFillEpoch = -1;
      }
    });
  }

  Future<void> _runRadioFill(
    String seedVideoId, {
    required int epoch,
    required int targetCount,
    required bool enableRadio,
  }) async {
    _lastRadioFillFailed = false;
    // Every fresh page comes from the epoch's origin so the radio never drifts
    // away from the song the user started from.
    final origin = _radioSeedVideoId ??= seedVideoId;
    List<Track> filter(Iterable<Track> tracks, List<Track> existing) =>
        filterRadioCandidates(tracks, existing: existing, seed: state.currentTrack);

    final played = [..._trimmedRadioHistory, ...state.queue];
    _radioOfficialBuffer = filter(_radioOfficialBuffer, played);
    _radioUploadBuffer =
        filter(_radioUploadBuffer, [...played, ..._radioOfficialBuffer]);

    var requests = 0;
    var fetchedOrigin = false;
    while (_radioOfficialBuffer.length < targetCount && requests < 3) {
      final continued = _radioContinuation != null && _radioPlaylistId != null;
      // At most one fresh origin page per fill: a second one would repeat it.
      if (!continued && fetchedOrigin) break;
      final page = await _innerTube.fetchRadioPage(
        videoId: origin,
        playlistId: continued ? _radioPlaylistId : null,
        continuation: continued ? _radioContinuation : null,
      );
      requests++;
      if (!mounted || epoch != _radioEpoch) return;
      // Failed fetch: keep cursor and origin so a later fill can retry.
      if (page.tracks.isEmpty && page.playlistId == null) {
        _lastRadioFillFailed = true;
        break;
      }
      if (!continued) fetchedOrigin = true;
      _radioPlaylistId = page.playlistId;
      _radioContinuation = page.continuation;

      var fresh = filter(page.tracks, [
        ..._trimmedRadioHistory,
        ...state.queue,
        ..._radioOfficialBuffer,
        ..._radioUploadBuffer,
      ]);
      if (fresh.isEmpty && continued) {
        _radioContinuation = null; // restart from the origin next iteration
        continue;
      }
      final stop = fresh.isEmpty;
      if (stop && _radioOfficialBuffer.isEmpty && _radioUploadBuffer.isEmpty) {
        // Pool exhausted: loop back to the origin's related songs that are
        // not in the queue right now instead of stalling or drifting.
        fresh = filter(page.tracks, state.queue);
      }
      for (final t in fresh) {
        (t.isUserUpload ? _radioUploadBuffer : _radioOfficialBuffer).add(t);
      }
      if (stop) break;
    }

    // Official tracks first; user uploads only top up a short official buffer.
    final fromOfficial = min(targetCount, _radioOfficialBuffer.length);
    final fromUploads =
        min(targetCount - fromOfficial, _radioUploadBuffer.length);
    final toAdd = [
      ..._radioOfficialBuffer.take(fromOfficial),
      ..._radioUploadBuffer.take(fromUploads),
    ];
    _radioOfficialBuffer = _radioOfficialBuffer.sublist(fromOfficial);
    _radioUploadBuffer = _radioUploadBuffer.sublist(fromUploads);
    final buffered = '${_radioOfficialBuffer.length}+${_radioUploadBuffer.length}';
    if (toAdd.isEmpty) {
      logEvent(
        'player',
        'radio fill origin=$origin added=0 total=${state.queue.length} '
            'hasMore=${_radioContinuation != null} requests=$requests '
            'buffered=$buffered',
      );
      return;
    }

    if (enableRadio) _radioMode = true;
    var updatedQueue = [...state.queue, ...toAdd];
    var nextIndex = state.currentIndex;
    if (nextIndex > maxRadioHistoryBehind) {
      final drop = nextIndex - maxRadioHistoryBehind;
      _trimmedRadioHistory.addAll(updatedQueue.sublist(0, drop));
      if (_trimmedRadioHistory.length > _maxRetiredRadioHistory) {
        _trimmedRadioHistory.removeRange(
          0,
          _trimmedRadioHistory.length - _maxRetiredRadioHistory,
        );
      }
      updatedQueue = updatedQueue.sublist(drop);
      nextIndex -= drop;
    }
    _nextPlanner.invalidate();
    state = state.copyWith(queue: updatedQueue, currentIndex: nextIndex);
    _saveSession();
    logEvent(
      'player',
      'radio fill origin=$origin added=${toAdd.length} '
          'total=${updatedQueue.length} hasMore=${_radioContinuation != null} '
          'requests=$requests buffered=$buffered',
    );
  }

  void _maybeTopUpRadio(String seedVideoId, {required int epoch}) {
    if (!_radioMode || epoch != _radioEpoch) return;
    final isInitial = _radioPlaylistId == null && state.queue.length <= 1;
    // Once seeded, respect Repeat All and avoid refilling mid-shuffle just
    // because a random jump landed near the tail index.
    if (!isInitial &&
        (state.repeatMode == SenritsuRepeatMode.all || state.shuffle)) {
      return;
    }
    final remaining = state.queue.length - 1 - state.currentIndex;
    if (remaining > _radioRefillThreshold) return;
    final count = isInitial ? _initialRadioCount : _refillRadioCount;
    unawaited(
      _fillRadioQueue(seedVideoId, epoch: epoch, targetCount: count)
          .catchError((Object _) {}),
    );
  }

  Future<void> _restoreSession() async {
    final raw = await _storage.getPlaybackSession().catchError((Object e) {
      logEvent('player', 'session read failed: ${e.runtimeType}');
      return null;
    });
    if (!mounted) return;
    if (!_canApplyRestore) {
      logEvent(
        'player',
        'restore dropped reason=playerActive load=${_retryGate.load} '
            'queue=${state.queue.length} playing=${state.isPlaying}',
      );
      return;
    }
    final restored = RestoredPlaybackSession.tryBuild(raw?.queue, raw?.state);
    if (restored == null) {
      logEvent(
        'player',
        'restore dropped reason=${_restoreDropReason(raw?.queue, raw?.state)}',
      );
      return;
    }
    final track = restored.queue[restored.currentIndex];
    logEvent(
      'player',
      'restore ok idx=${restored.currentIndex}/${restored.queue.length} '
          'id=${track.id} vid=${track.videoId ?? 'none'} title="${track.title}" '
          'pos=${restored.position.inMilliseconds}ms '
          'shuffle=${restored.shuffle} repeat=${restored.repeatMode.name}',
    );
    _session.seed(restored);
    final radioSeed = restored.rawState.radioSeedVideoId;
    _resetRadio(enabled: radioSeed != null);
    _radioSeedVideoId = radioSeed;
    _pendingRestorePosition = restored.position;
    _lastEmittedPosition = restored.position;
    state = state.copyWith(
      queue: restored.queue,
      currentIndex: restored.currentIndex,
      position: restored.position,
      duration: restored.duration,
      isPlaying: false,
      shuffle: restored.shuffle,
      repeatMode: restored.repeatMode,
      lyrics: const LyricsResult(synced: [], provider: 'none'),
      isLoadingLyrics: _isForeground,
      clearError: true,
    );
    _uiExtrasTrackId = null;
    if (_isForeground) _loadUiExtras(track);
  }

  Future<void> _resumePendingRestore() async {
    final startAt = _pendingRestorePosition;
    if (startAt == null || state.isResolving) return;
    logEvent(
      'player',
      'restore resume idx=${state.currentIndex} '
          'id=${state.currentTrack?.id ?? 'none'} '
          'startAt=${startAt.inMilliseconds}ms',
    );
    await _loadAndPlayAtIndex(
      state.currentIndex,
      startAt: startAt,
      fromPendingRestore: true,
    );
  }

  Future<void> _resumeSelection() async {
    if (!mounted || state.currentTrack == null) return;
    _audioHandler.playRequested = true;
    if (state.isResolving || _isAutoAdvanceLoading) return;
    if (_pendingRestorePosition != null) {
      await _resumePendingRestore();
    } else if (state.errorMessage != null) {
      await _loadAndPlayAtIndex(state.currentIndex, startAt: state.position);
    }
  }

  void _handleLifecycleStateChange(AppLifecycleState lifecycleState) {
    if (!mounted) return;
    switch (lifecycleState) {
      case AppLifecycleState.resumed:
        _loadUiExtrasIfStale();
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _saveSession();
    }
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
    _audioHandler.onPlayIdle = _resumeSelection;
    _audioHandler.isLoading =
        () => mounted && (state.isResolving || _isAutoAdvanceLoading);
    _audioHandler.onTrackCompleted = _handleTrackCompleted;
    _audioHandler.onPlaybackError = (_) => _recoverFromPlaybackError();

    _subs.add(
      _audioHandler.player.stream.playing.listen((playing) {
        if (!_acceptPlayerEvents) return;
        final wasPlaying = state.isPlaying;
        state = state.copyWith(isPlaying: playing);
        if (playing && !wasPlaying) {
          _session.resetPeriodicClock();
        } else if (!playing && wasPlaying && !state.isResolving) {
          _saveSession();
        }
      }),
    );

    _subs.add(
      _audioHandler.player.stream.buffering.listen((buffering) {
        if (!_acceptPlayerEvents) return;
        state = state.copyWith(isBuffering: buffering);
      }),
    );

    _subs.add(
      _audioHandler.player.stream.duration.listen((dur) {
        if (!_acceptPlayerEvents) return;
        if (dur > Duration.zero) {
          state = state.copyWith(duration: dur);
        }
      }),
    );

    _subs.add(
      _audioHandler.player.stream.position.listen((pos) {
        if (!_acceptPlayerEvents || state.isResolving) return;
        if (pos > Duration.zero) _heardSoundOnCurrentLoad = true;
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
          if (state.isPlaying && !state.isResolving) {
            unawaited(
              _session
                  .save(
                    state,
                    periodic: true,
                    radioSeedVideoId: _radioMode ? _radioSeedVideoId : null,
                  )
                  .catchError((Object _) {}),
            );
          }
        }
      }),
    );
  }

  /// Plays a single track immediately (replaces queue or starts radio queue).
  Future<void> playTrack(Track track, {List<Track>? contextQueue}) async {
    _audioHandler.playRequested = true;
    final hasContext = contextQueue != null && contextQueue.isNotEmpty;
    final queue = hasContext ? List<Track>.from(contextQueue) : [track];
    // A playlist may contain the same Spotify id at several positions.
    var idx = queue.indexOf(track);
    if (idx < 0) idx = queue.indexWhere((t) => t.id == track.id);
    if (idx < 0) {
      queue.insert(0, track);
      idx = 0;
    }
    _resetRadio(enabled: !hasContext);
    state = state.copyWith(queue: queue, currentIndex: idx, clearError: true);
    await _loadAndPlayAtIndex(idx);
  }

  void _resetPreResolve() {
    _preResolveEpoch++;
    _preResolvedForTrackId = null;
    _preResolveDone = false;
    _preResolveRetryAfter = null;
    _preResolveAttempts = 0;
  }

  void addToQueue(Track track) {
    final updated = [...state.queue, track];
    _resetPreResolve();
    state = state.copyWith(queue: updated);
    if (state.currentIndex < 0) {
      playTrack(track, contextQueue: updated);
    } else {
      _saveSession();
    }
  }

  void playNextInQueue(Track track) {
    if (state.queue.isEmpty || state.currentIndex < 0) {
      playTrack(track);
      return;
    }
    final updated = List<Track>.from(state.queue);
    updated.insert(state.currentIndex + 1, track);
    _resetPreResolve();
    state = state.copyWith(queue: updated);
    _saveSession();
  }

  void removeFromQueue(int index) {
    if (index < 0 || index >= state.queue.length || index == state.currentIndex) {
      return;
    }
    final updated = List<Track>.from(state.queue)..removeAt(index);
    final newIdx = index < state.currentIndex ? state.currentIndex - 1 : state.currentIndex;
    _resetPreResolve();
    _nextPlanner.invalidate();
    state = state.copyWith(queue: updated, currentIndex: newIdx);
    _saveSession();
  }

  /// Computes the updated [currentIndex] after moving a queue item from [oldIndex]
  /// to [newIndex] (using Flutter's `onReorderItem` post-removal index convention).
  static int computeReorderedCurrentIndex(
    int currentIndex,
    int oldIndex,
    int newIndex,
  ) {
    if (currentIndex == oldIndex) return newIndex;
    if (oldIndex < currentIndex && newIndex >= currentIndex) {
      return currentIndex - 1;
    }
    if (oldIndex > currentIndex && newIndex <= currentIndex) {
      return currentIndex + 1;
    }
    return currentIndex;
  }

  /// Drag-to-reorder any track in the active queue without interrupting playback.
  void reorderQueue(int oldIndex, int newIndex) {
    if (oldIndex < 0 ||
        oldIndex >= state.queue.length ||
        newIndex < 0 ||
        newIndex >= state.queue.length ||
        oldIndex == newIndex) {
      return;
    }

    final updated = List<Track>.from(state.queue);
    final moved = updated.removeAt(oldIndex);
    updated.insert(newIndex, moved);

    final nextCurrent = computeReorderedCurrentIndex(
      state.currentIndex,
      oldIndex,
      newIndex,
    );
    _resetPreResolve();
    _nextPlanner.invalidate();
    state = state.copyWith(queue: updated, currentIndex: nextCurrent);
    _saveSession();
  }

  /// Clears all upcoming tracks after the currently playing track.
  void clearUpNext() {
    if (state.currentIndex < 0 ||
        state.currentIndex >= state.queue.length - 1) {
      return;
    }
    final kept = state.queue.sublist(0, state.currentIndex + 1);
    _resetRadio(enabled: false);
    _resetPreResolve();
    _nextPlanner.invalidate();
    state = state.copyWith(queue: kept);
    _saveSession();
  }

  Future<void> jumpToQueueIndex(int index) async {
    if (index < 0 || index >= state.queue.length) return;
    _audioHandler.playRequested = true;
    state = state.copyWith(currentIndex: index, clearError: true);
    await _loadAndPlayAtIndex(index);
  }

  Future<void> togglePlayPause() async {
    if (state.errorMessage != null) {
      _audioHandler.playRequested = true;
      await _resumeSelection();
    } else if (state.isResolving) {
      // Tapping the spinner only ever reinforces play intent.
      logEvent(
        'player',
        'play id=${state.currentTrack?.id ?? 'none'} resolving=true',
      );
      _audioHandler.playRequested = true;
    } else if (state.isPlaying) {
      logEvent(
        'player',
        'pause id=${state.currentTrack?.id ?? 'none'} '
            'pos=${state.position.inMilliseconds}ms',
      );
      await _audioHandler.pause();
    } else if (_pendingRestorePosition != null) {
      logEvent(
        'player',
        'play id=${state.currentTrack?.id ?? 'none'} '
            'pendingRestore=${_pendingRestorePosition!.inMilliseconds}ms',
      );
      _audioHandler.playRequested = true;
      await _resumePendingRestore();
    } else {
      logEvent(
        'player',
        'play id=${state.currentTrack?.id ?? 'none'} '
            'pos=${state.position.inMilliseconds}ms',
      );
      await _audioHandler.play();
    }
  }

  Future<void> seek(Duration position) async {
    final maxMs = state.duration > Duration.zero
        ? state.duration.inMilliseconds
        : max(0, position.inMilliseconds);
    final clamped = Duration(
      milliseconds: position.inMilliseconds.clamp(0, maxMs),
    );
    logEvent(
      'player',
      'seek target=${clamped.inMilliseconds}ms'
          '${_pendingRestorePosition != null ? ' pendingRestore=true' : ''}',
    );
    _lastEmittedPosition = clamped;
    state = state.copyWith(position: clamped);
    if (_pendingRestorePosition != null) {
      _pendingRestorePosition = clamped;
      _saveSession();
      return;
    }
    if (!_acceptPlayerEvents) {
      _saveSession();
      return;
    }
    await _audioHandler.seek(clamped);
    if (mounted) _saveSession();
  }

  Future<void> seekBy(Duration delta) => seek(state.position + delta);

  void toggleShuffle() {
    _resetPreResolve();
    _nextPlanner.invalidate();
    final next = !state.shuffle;
    logEvent('player', 'shuffle enabled=$next');
    state = state.copyWith(shuffle: next);
    _saveSession();
  }

  void cycleRepeatMode() {
    final next = switch (state.repeatMode) {
      SenritsuRepeatMode.off => SenritsuRepeatMode.all,
      SenritsuRepeatMode.all => SenritsuRepeatMode.one,
      SenritsuRepeatMode.one => SenritsuRepeatMode.off,
    };
    _resetPreResolve();
    _nextPlanner.invalidate();
    logEvent('player', 'repeat mode=${next.name}');
    state = state.copyWith(repeatMode: next);
    _saveSession();
  }

  Future<void> skipToNext() async {
    if (!mounted || state.queue.isEmpty) return;
    final previousIntent = _audioHandler.playRequested;
    _audioHandler.playRequested = true;
    final intentRev = _audioHandler.intentRevision;
    final startedLoad = await _advance(automatic: false);
    if (!startedLoad &&
        mounted &&
        _audioHandler.intentRevision == intentRev) {
      _audioHandler.playRequested = previousIntent;
    }
  }

  Future<bool> _advance({required bool automatic}) async {
    // Each tap advances the cursor immediately. The load token prevents a
    // pending match or stream from opening over the newer selection.
    if (!mounted || state.queue.isEmpty) return false;
    final autoLoad = automatic ? _retryGate.load : null;
    if (autoLoad != null) _autoAdvanceActiveLoad = autoLoad;
    try {
      var next = _computeNextIndex();
      if (next == null) {
        final videoId = state.currentTrack?.videoId;
        final autoQueue = _ref.read(themeControllerProvider).autoQueueEnabled;
        if (!autoQueue || videoId == null) return false;
        final epoch = _radioEpoch;
        final load = _retryGate.load;
        if (!automatic) _pendingRadioSkips++;
        await _fillRadioQueue(
          videoId,
          epoch: epoch,
          targetCount: _refillRadioCount,
          enableRadio: true,
        );
        if (!mounted || epoch != _radioEpoch || !_retryGate.isCurrent(load)) {
          return false;
        }
        final taps = _pendingRadioSkips;
        _pendingRadioSkips = 0;
        next = _computeNextIndex();
        if (next == null) {
          logEvent('player', 'skip next endOfQueue autoQueue=true related=0');
          return false;
        }
        if (!state.shuffle && taps > 1) {
          next = min(next + taps - 1, state.queue.length - 1);
        }
      }

      if (!automatic) {
        logEvent(
          'player',
          'skip next idx=$next/${state.queue.length} '
              'id=${state.queue[next].id} automatic=false attempt=1',
        );
        state = state.copyWith(currentIndex: next, clearError: true);
        await _loadAndPlayAtIndex(next);
        return true;
      }

      await _runAutomaticAdvance(
        startIndex: next,
        loadsUsedSoFar: 0,
        triedTracks: Set<Track>.identity(),
      );
      return true;
    } finally {
      if (autoLoad != null && _autoAdvanceActiveLoad == autoLoad) {
        _autoAdvanceActiveLoad = null;
      }
    }
  }

  Future<void> _runAutomaticAdvance({
    required int startIndex,
    required int loadsUsedSoFar,
    required Set<Track> triedTracks,
    bool preferLocalCache = false,
  }) async {
    var index = startIndex;
    var loadsUsed = loadsUsedSoFar;
    var useLocalCache = preferLocalCache;
    int? ownedLoad;

    try {
      while (loadsUsed < _maxAutomaticAdvanceLoads) {
        if (!mounted) return;
        if (index < 0 || index >= state.queue.length) return;
        final target = state.queue[index];
        triedTracks.add(target);
        loadsUsed++;
        final expectedLoad = _retryGate.load + 1;
        ownedLoad = expectedLoad;
        _autoAdvanceActiveLoad = expectedLoad;
        logEvent(
          'player',
          'skip next idx=$index/${state.queue.length} '
              'id=${target.id} automatic=true attempt=$loadsUsed',
        );
        state = state.copyWith(currentIndex: index, clearError: true);
        final outcome = await _loadAndPlayAtIndex(
          index,
          allowLowQualityCache: useLocalCache,
          clearIntentOnFailure: false,
        );
        if (!mounted || !_retryGate.isCurrent(expectedLoad)) return;

        if (state.errorMessage == null) {
          _autoAdvanceLoad = expectedLoad;
          _autoAdvanceLoadsUsed = loadsUsed;
          _autoAdvanceTriedTracks = triedTracks;
          return;
        }

        if (!_audioHandler.playRequested) return;
        if (loadsUsed >= _maxAutomaticAdvanceLoads) {
          _audioHandler.playRequested = false;
          return;
        }

        final nextTarget = await _pickNextAfterAutoFailure(
          expectedLoad: expectedLoad,
          failure: outcome.failure,
          triedTracks: triedTracks,
        );
        if (!mounted || !_retryGate.isCurrent(expectedLoad)) return;
        if (!_audioHandler.playRequested) return;
        if (nextTarget == null) {
          _audioHandler.playRequested = false;
          return;
        }
        index = nextTarget.index;
        useLocalCache = nextTarget.preferLocalCache;
      }
    } finally {
      if (ownedLoad != null && _autoAdvanceActiveLoad == ownedLoad) {
        _autoAdvanceActiveLoad = null;
      }
    }
  }

  Future<({int index, bool preferLocalCache})?> _pickNextAfterAutoFailure({
    required int expectedLoad,
    required StreamFailure? failure,
    required Set<Track> triedTracks,
  }) async {
    if (_isConnectionFailure(failure)) {
      final cachedIdx = await _findNextCachedIndex(
        expectedLoad: expectedLoad,
        wrap: state.shuffle || state.repeatMode == SenritsuRepeatMode.all,
        excludeTracks: triedTracks,
      );
      if (cachedIdx == null) return null;
      return (index: cachedIdx, preferLocalCache: true);
    }
    if (state.shuffle || state.currentIndex + 1 >= state.queue.length) {
      return null;
    }
    return (index: state.currentIndex + 1, preferLocalCache: false);
  }

  static bool _isConnectionFailure(StreamFailure? failure) =>
      failure == StreamFailure.refused ||
      failure == StreamFailure.timedOut ||
      failure == StreamFailure.noConnection;

  /// Finds the next queue entry already cached on disk, re-resolving its live
  /// index if the queue was edited during the async disk checks.
  Future<int?> _findNextCachedIndex({
    required int expectedLoad,
    required bool wrap,
    required Set<Track> excludeTracks,
  }) async {
    while (mounted && _retryGate.isCurrent(expectedLoad)) {
      if (!_audioHandler.playRequested) return null;
      final snapshot = state.queue;
      final afterIndex = state.currentIndex;
      if (snapshot.isEmpty || afterIndex < 0 || afterIndex >= snapshot.length) {
        return null;
      }
      final lib = _ref.read(libraryControllerProvider);
      final order = <Track>[
        for (var i = afterIndex + 1; i < snapshot.length; i++) snapshot[i],
        if (wrap)
          for (var i = 0; i < afterIndex; i++) snapshot[i],
      ];

      Track? chosen;
      for (final track in order) {
        if (!mounted || !_retryGate.isCurrent(expectedLoad)) return null;
        if (!_audioHandler.playRequested) return null;
        if (excludeTracks.contains(track)) continue;
        final vid = lib.videoIdFor(track);
        if (vid == null || vid.isEmpty) continue;
        if (await _audioHandler.isTrackCached(vid, allowLowQuality: true)) {
          chosen = track;
          break;
        }
      }

      if (!mounted || !_retryGate.isCurrent(expectedLoad)) return null;
      if (!_audioHandler.playRequested) return null;
      if (chosen == null) return null;

      var liveIdx = state.queue.indexOf(chosen);
      if (liveIdx < 0) {
        liveIdx = state.queue.indexWhere(
          (t) => t.id == chosen!.id && !excludeTracks.contains(t),
        );
      }
      if (liveIdx >= 0) return liveIdx;
      excludeTracks.add(chosen);
    }
    return null;
  }

  Future<void> skipToPrevious() async {
    if (state.queue.isEmpty) return;
    if (state.position.inSeconds > 3) {
      logEvent(
        'player',
        'skip prev restart pos=${state.position.inMilliseconds}ms',
      );
      await seek(Duration.zero);
      return;
    }
    _audioHandler.playRequested = true;
    final prevIdx = state.currentIndex > 0
        ? state.currentIndex - 1
        : (state.repeatMode == SenritsuRepeatMode.all ? state.queue.length - 1 : 0);
    final prevTrack = state.queue[prevIdx];
    logEvent(
      'player',
      'skip prev idx=$prevIdx/${state.queue.length} '
          'id=${prevTrack.id} title="${prevTrack.title}"',
    );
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
      logEvent(
        'player',
        'sleepTimer fired mode=duration secs=${duration.inSeconds}',
      );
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
    _audioHandler.playRequested = true;

    await _ref
        .read(libraryControllerProvider.notifier)
        .saveVideoOverride(current.id, newVideoId);

    final patched = current.copyWith(videoId: newVideoId);
    final updatedQueue = List<Track>.from(state.queue);
    updatedQueue[state.currentIndex] = patched;
    state = state.copyWith(queue: updatedQueue);

    final resumePos = state.position;
    final fromPending = _pendingRestorePosition != null;
    await _loadAndPlayAtIndex(
      state.currentIndex,
      startAt: fromPending ? resumePos : Duration.zero,
      seekAfterOpen: fromPending ? null : resumePos,
    );
  }

  Future<void> _handleTrackCompleted() async {
    // The end of a stream that just failed; the retry reopens the track.
    if (!_acceptPlayerEvents || _retryGate.retrying) return;
    if (state.sleepAtEndOfTrack) {
      logEvent(
        'player',
        'completed id=${state.currentTrack?.id ?? 'none'} '
            'next=pause(sleepEndOfTrack)',
      );
      logEvent('player', 'sleepTimer fired mode=endOfTrack');
      state = state.copyWith(sleepAtEndOfTrack: false, clearSleepTimer: true);
      await _audioHandler.pause();
      return;
    }
    if (state.repeatMode == SenritsuRepeatMode.one) {
      logEvent(
        'player',
        'completed id=${state.currentTrack?.id ?? 'none'} next=repeatOne',
      );
      await seek(Duration.zero);
      if (mounted && _audioHandler.playRequested) {
        await _audioHandler.play();
      }
      return;
    }
    logEvent(
      'player',
      'completed id=${state.currentTrack?.id ?? 'none'} '
          'idx=${state.currentIndex}/${state.queue.length} next=skipToNext',
    );
    await _advance(automatic: true);
  }

  int? _computeNextIndex() => _nextPlanner.nextIndex(state);

  Future<({bool ok, StreamFailure? failure})> _loadAndPlayAtIndex(
    int index, {
    Duration? seekAfterOpen,
    Duration startAt = Duration.zero,
    bool fromPendingRestore = false,
    bool allowLowQualityCache = false,
    bool clearIntentOnFailure = true,
  }) async {
    if (index < 0 || index >= state.queue.length) {
      return (ok: false, failure: null);
    }
    final rawTrack = state.queue[index];
    _retryGate.beginLoad();
    _autoAdvanceLoad = null;
    _heardSoundOnCurrentLoad = false;
    _pendingRadioSkips = 0;
    _audioHandler.onPlayIdle = _resumeSelection;
    final load = _retryGate.load;
    logEvent(
      'player',
      'load #$load start title="${rawTrack.title}" source=${rawTrack.source.name} '
          'id=${rawTrack.id} vid=${rawTrack.videoId ?? 'none'} '
          'queue=$index/${state.queue.length}'
          '${fromPendingRestore ? ' fromRestore=true startAt=${startAt.inMilliseconds}ms' : ''}',
    );
    if (!fromPendingRestore) {
      _pendingRestorePosition = null;
    }
    _resetPreResolve();
    _nextPlanner.invalidate();

    final initialPos = startAt > Duration.zero ? startAt : Duration.zero;
    _lastEmittedPosition = initialPos;
    state = state.copyWith(
      isResolving: true,
      isPlaying: false,
      isBuffering: false,
      position: initialPos,
      duration: rawTrack.duration,
      lyrics: const LyricsResult(synced: [], provider: 'none'),
      isLoadingLyrics: true,
      clearError: true,
    );
    _saveSession();

    _uiExtrasTrackId = null;
    if (_isForeground) _loadUiExtras(rawTrack);

    bool isCurrent() => mounted && _retryGate.isCurrent(load);
    Duration currentStartAt() =>
        fromPendingRestore ? (_pendingRestorePosition ?? initialPos) : initialPos;
    // Keep pending restore until mpv actually opens so a failed resolve can be
    // retried with Play instead of calling player.play() on an idle engine.
    bool beforeOpen() {
      if (!isCurrent()) return false;
      _openedLoad = load;
      _pendingRestorePosition = null;
      _session.resetPeriodicClock();
      return true;
    }

    ({bool ok, StreamFailure? failure}) failLoad(
      String msg, {
      StreamFailure? failure,
      bool resetPlayerFlags = false,
    }) {
      if (clearIntentOnFailure) {
        _audioHandler.playRequested = false;
      }
      state = state.copyWith(
        isPlaying: resetPlayerFlags ? false : null,
        isBuffering: resetPlayerFlags ? false : null,
        isResolving: false,
        errorMessage: msg,
      );
      return (ok: false, failure: failure);
    }

    try {
      if (_audioHandler.player.state.playing) {
        await _audioHandler.pauseForLoad();
        if (!isCurrent()) {
          return (ok: false, failure: null);
        }
      }
      final lib = _ref.read(libraryControllerProvider);
      // Manual override, known match, or a Spotify -> YouTube search.
      final Track resolvedTrack;
      try {
        resolvedTrack = await _ref
            .read(libraryControllerProvider.notifier)
            .withVideoId(rawTrack)
            .timeout(_innerTube.lookupLimit);
      } on TimeoutException {
        if (!isCurrent()) {
          return (ok: false, failure: StreamFailure.timedOut);
        }
        final msg = playbackFailureMessage(StreamFailure.timedOut);
        logEvent('player', 'error load=#$load reason=timedOut msg=$msg');
        return failLoad(msg, failure: StreamFailure.timedOut);
      }
      if (!isCurrent()) {
        return (ok: false, failure: null);
      }

      if (resolvedTrack.videoId == null) {
        final msg = 'No audio source found for "${rawTrack.title}".';
        logEvent('player', 'error load=#$load msg=$msg');
        return failLoad(msg);
      }
      if (rawTrack.videoId == null) {
        logEvent(
          'player',
          'load #$load matched id=${rawTrack.id} vid=${resolvedTrack.videoId}',
        );
      }

      // Persist resolved videoId back into queue slot
      if (index < state.queue.length && state.queue[index].id == rawTrack.id) {
        final q = List<Track>.from(state.queue);
        q[index] = resolvedTrack;
        state = state.copyWith(queue: q);
        _saveSession();
      }
      _maybeTopUpRadio(resolvedTrack.videoId!, epoch: _radioEpoch);

      final dataSaver = await _ref.read(dataSaverPolicyProvider).isActive();
      if (!isCurrent()) {
        return (ok: false, failure: null);
      }

      Future<void> finishOpen() async {
        if (seekAfterOpen != null && seekAfterOpen > Duration.zero) {
          await _audioHandler.seek(seekAfterOpen);
          if (!isCurrent()) return;
          _lastEmittedPosition = seekAfterOpen;
          state = state.copyWith(position: seekAfterOpen);
          _saveSession();
        }
        await _audioHandler.syncPlaybackToIntent();
        if (!isCurrent()) return;
        if (state.errorMessage == null) _audioHandler.onPlayIdle = null;
        if (!_retryGate.retrying) state = state.copyWith(isResolving: false);
        logEvent(
          'player',
          'load #$load open finished vid=${resolvedTrack.videoId}'
              '${seekAfterOpen != null && seekAfterOpen > Duration.zero ? ' seekAfterOpen=${seekAfterOpen.inMilliseconds}ms' : ''}',
        );
        unawaited(
          _ref.read(libraryControllerProvider.notifier).recordRecent(resolvedTrack),
        );
      }

      // Fast-path: if already downloaded in local cache, play instantly with 0 network!
      final playedCached = await _audioHandler.playFromCacheIfAvailable(
        resolvedTrack,
        allowLowQuality: dataSaver || allowLowQualityCache,
        startAt: currentStartAt(),
        beforeOpen: beforeOpen,
      );
      if (playedCached) {
        final bucket =
            LocalStreamProxy.lastLocalBucket(resolvedTrack.videoId!) ?? 'local';
        logEvent(
          'player',
          'load #$load served path=$bucket vid=${resolvedTrack.videoId} '
              'dataSaver=$dataSaver',
        );
        if (!isCurrent()) {
          return (ok: false, failure: null);
        }
        await finishOpen();
        return (ok: true, failure: null);
      }
      if (!isCurrent()) {
        return (ok: false, failure: null);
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
      if (!isCurrent()) {
        return (ok: false, failure: null);
      }

      if (resolvedStream == null) {
        final why =
            resolveError != null ? sanitizeLogError(resolveError) : 'no stream';
        // Usually no network: a saver-quality local file beats no playback.
        if (!dataSaver &&
            await _audioHandler.playFromCacheIfAvailable(
              resolvedTrack,
              allowLowQuality: true,
              startAt: currentStartAt(),
              beforeOpen: beforeOpen,
            )) {
          final bucket =
              LocalStreamProxy.lastLocalBucket(resolvedTrack.videoId!) ??
                  'saver cache';
          logEvent(
            'player',
            'load #$load resolve failed ($why) fallback=$bucket '
                'vid=${resolvedTrack.videoId}',
          );
          if (!isCurrent()) {
            return (ok: false, failure: null);
          }
          await finishOpen();
          return (ok: true, failure: null);
        }
        if (!isCurrent()) {
          return (ok: false, failure: null);
        }
        logEvent(
          'player',
          'load #$load resolve failed ($why) fallback=none '
              'vid=${resolvedTrack.videoId}',
        );
        final failure = resolveError != null
            ? null
            : _innerTube.lookupFailureFor(resolvedTrack.videoId!);
        final msg = playbackFailureMessage(
          failure,
          suggestVideoFallback:
              _innerTube.canUseWebPlayer && !_innerTube.allowVideoFallback,
        );
        logEvent(
          'player',
          'error load=#$load reason=${failure?.name ?? 'none'} '
              'msg=${sanitizeLogError(msg)}',
        );
        return failLoad(msg, failure: failure);
      }

      logEvent(
        'player',
        'load #$load served path=stream vid=${resolvedTrack.videoId} '
            'quality=${resolvedStream.lowQuality ? 'saver' : 'normal'} '
            '${describeStreamUrl(resolvedStream.url)}',
      );
      await _audioHandler.playResolvedTrack(
        resolvedTrack,
        resolvedStream.url,
        httpHeaders: resolvedStream.headers,
        lowQuality: resolvedStream.lowQuality,
        startAt: currentStartAt(),
        beforeOpen: beforeOpen,
      );
      if (!isCurrent()) {
        return (ok: false, failure: null);
      }
      await finishOpen();
      return (ok: true, failure: null);
    } catch (e) {
      if (!isCurrent()) {
        return (ok: false, failure: null);
      }
      _audioHandler.onPlayIdle = _resumeSelection;
      _audioHandler.lastRawError = '$e';
      final msg = playbackFailureMessage(null);
      logEvent(
        'player',
        'error load=#$load msg=$msg raw=${sanitizeLogError(e)}',
      );
      return failLoad(msg, resetPlayerFlags: true);
    }
  }

  /// Short, URL-free text for a track that could not be played.
  static String playbackFailureMessage(
    StreamFailure? reason, {
    bool suggestVideoFallback = false,
  }) {
    final why = switch (reason) {
      StreamFailure.expired => 'stream expired',
      StreamFailure.refused => suggestVideoFallback
          ? 'YouTube refused it, try again, switch networks or turn on Video Fallback'
          : 'YouTube refused it, try again or switch networks',
      StreamFailure.unavailable => 'not available on YouTube',
      StreamFailure.noConnection => 'no connection',
      StreamFailure.timedOut => 'connection timed out',
      StreamFailure.fileMissing => 'saved file not found',
      null => null,
    };
    return why == null
        ? "Couldn't play this track."
        : "Couldn't play this track ($why).";
  }

  /// Retries the current track once from where it was: the cached file if one
  /// is complete, else a freshly resolved stream. A second failure, or a
  /// failed retry, leaves a short message. Same path in the background.
  Future<void> _recoverFromPlaybackError() async {
    if (!_acceptPlayerEvents || _retryGate.retrying) {
      return;
    }
    final track = state.currentTrack;
    final videoId = track?.videoId;
    if (track == null || videoId == null || !_retryGate.tryClaim()) {
      logEvent(
        'player',
        'retry denied load=#${_retryGate.load} vid=${videoId ?? 'none'}',
      );
      _showPlaybackFailure(videoId);
      return;
    }
    final load = _retryGate.load;
    bool current() => mounted && _retryGate.isCurrent(load);
    // Errors from here until the reopen belong to the failure being retried.
    bool beforeOpen() {
      if (!current()) return false;
      _retryGate.finish(load);
      return true;
    }

    final from = state.position;
    logEvent(
      'player',
      'retry claimed load=#$load vid=$videoId from=${from.inMilliseconds}ms '
          'play=${_audioHandler.playRequested}',
    );
    state = state.copyWith(isResolving: true, clearError: true);
    var reopened = false;
    var lookupFailed = false;
    var reopenedVia = 'none';
    try {
      // One failure arrives as several mpv lines plus maybe a proxy report,
      // and an end-of-file; let them land before the reopen.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (!current()) return;
      final dataSaver = await _ref.read(dataSaverPolicyProvider).isActive();
      if (current()) {
        reopened = await _audioHandler.playFromCacheIfAvailable(
          track,
          allowLowQuality: dataSaver,
          startAt: from,
          beforeOpen: beforeOpen,
        );
        if (reopened) {
          reopenedVia = LocalStreamProxy.lastLocalBucket(videoId) ?? 'local';
        }
      }
      if (!reopened && current()) {
        final stream = await _innerTube.resolveAudioStream(
          videoId,
          pipedInstances: _ref.read(libraryControllerProvider).pipedInstances,
          forceRefresh: true,
          lowQuality: dataSaver,
        );
        if (stream != null) {
          await _audioHandler.playResolvedTrack(
            track,
            stream.url,
            httpHeaders: stream.headers,
            lowQuality: stream.lowQuality,
            startAt: from,
            beforeOpen: beforeOpen,
          );
          reopened = true;
          reopenedVia = 'stream(${stream.lowQuality ? 'saver' : 'normal'})';
        } else {
          lookupFailed = true;
        }
      }
    } catch (e) {
      _audioHandler.lastRawError = '$e';
      logEvent(
        'player',
        'retry error load=#$load vid=$videoId err=${sanitizeLogError(e)}',
      );
    } finally {
      _retryGate.finish(load);
    }
    if (!current()) {
      logEvent('player', 'retry superseded load=#$load vid=$videoId');
      return;
    }
    if (reopened) {
      logEvent(
        'player',
        'retry ok load=#$load vid=$videoId via=$reopenedVia '
            'from=${from.inMilliseconds}ms',
      );
      state = state.copyWith(isResolving: false);
    } else {
      logEvent('player', 'retry failed load=#$load vid=$videoId');
      _showPlaybackFailure(videoId, lookupFailed: lookupFailed);
    }
  }

  void _showPlaybackFailure(
    String? videoId, {
    bool lookupFailed = false,
  }) {
    if (!mounted) return;
    _audioHandler.onPlayIdle = _resumeSelection;
    final reason = videoId == null
        ? null
        : lookupFailed
            ? (_innerTube.lookupFailureFor(videoId) ??
                _audioHandler.streamFailureFor(videoId))
            : _audioHandler.streamFailureFor(videoId);
    final msg = playbackFailureMessage(
      reason,
      suggestVideoFallback:
          _innerTube.canUseWebPlayer && !_innerTube.allowVideoFallback,
    );
    logEvent(
      'player',
      'error vid=${videoId ?? 'none'} reason=${reason?.name ?? 'none'} msg=$msg',
    );
    state = state.copyWith(
      isPlaying: false,
      isBuffering: false,
      isResolving: false,
      errorMessage: msg,
    );

    final load = _retryGate.load;
    final canContinueAuto = _autoAdvanceLoad == load &&
        !_heardSoundOnCurrentLoad &&
        _audioHandler.playRequested &&
        _autoAdvanceLoadsUsed < _maxAutomaticAdvanceLoads;
    if (canContinueAuto) {
      final loadsUsed = _autoAdvanceLoadsUsed;
      final tried = _autoAdvanceTriedTracks;
      _autoAdvanceLoad = null;
      unawaited(
        _continueAutomaticAdvanceAfterOpenFailure(
          expectedLoad: load,
          failure: reason,
          loadsUsed: loadsUsed,
          triedTracks: tried,
        ),
      );
      return;
    }
    _autoAdvanceLoad = null;
    _audioHandler.playRequested = false;
  }

  Future<void> _continueAutomaticAdvanceAfterOpenFailure({
    required int expectedLoad,
    required StreamFailure? failure,
    required int loadsUsed,
    required Set<Track> triedTracks,
  }) async {
    _autoAdvanceActiveLoad = expectedLoad;
    try {
      final nextTarget = await _pickNextAfterAutoFailure(
        expectedLoad: expectedLoad,
        failure: failure,
        triedTracks: triedTracks,
      );
      if (!mounted || !_retryGate.isCurrent(expectedLoad)) return;
      if (!_audioHandler.playRequested) return;
      if (nextTarget == null) {
        _audioHandler.playRequested = false;
        return;
      }
      await _runAutomaticAdvance(
        startIndex: nextTarget.index,
        loadsUsedSoFar: loadsUsed,
        triedTracks: triedTracks,
        preferLocalCache: nextTarget.preferLocalCache,
      );
    } finally {
      if (_autoAdvanceActiveLoad == expectedLoad) {
        _autoAdvanceActiveLoad = null;
      }
    }
  }

  /// Crucial for iOS Background Playback:
  /// Starts pre-resolving the next track at 50% playback and retries every
  /// [preResolveRetryDelay] while playing after connection/refusal failures.
  void _maybePreResolveNextTrack(Duration pos) {
    final current = state.currentTrack;
    final dur = state.duration;
    if (current == null || dur.inSeconds < 10) return;
    if (state.repeatMode == SenritsuRepeatMode.one) return;
    if (!state.isPlaying) return;
    if (pos.inMilliseconds / dur.inMilliseconds < 0.50) return;
    if (_preResolveInFlight) return;

    if (_preResolvedForTrackId != current.id) {
      _preResolvedForTrackId = current.id;
      _preResolveDone = false;
      _preResolveRetryAfter = null;
      _preResolveAttempts = 0;
    }
    if (_preResolveDone || _preResolveAttempts >= _maxPreResolvesPerSong) {
      return;
    }
    final retryAfter = _preResolveRetryAfter;
    if (retryAfter != null && DateTime.now().isBefore(retryAfter)) return;

    _preResolveInFlight = true;
    _preResolveAttempts++;
    final epoch = _preResolveEpoch;
    final trackId = current.id;
    unawaited(_runPreResolveAttempt(epoch: epoch, trackId: trackId));
  }

  Future<void> _runPreResolveAttempt({
    required int epoch,
    required String trackId,
  }) async {
    StreamFailure? failure;
    try {
      failure = await _preResolveUpcoming();
    } catch (_) {
      failure = null;
    } finally {
      _preResolveInFlight = false;
    }
    if (!mounted ||
        epoch != _preResolveEpoch ||
        state.currentTrack?.id != trackId) {
      return;
    }
    if (_isConnectionFailure(failure)) {
      _preResolveDone = false;
      _preResolveRetryAfter = DateTime.now().add(preResolveRetryDelay);
    } else {
      _preResolveDone = true;
      _preResolveRetryAfter = null;
    }
  }

  Future<StreamFailure?> _preResolveUpcoming() async {
    final nextIdx = _computeNextIndex();
    final queued = nextIdx == null ? null : state.queue[nextIdx];
    final lib = _ref.read(libraryControllerProvider);
    final dataSaver = await _ref.read(dataSaverPolicyProvider).isActive();
    if (!mounted) return null;
    if (nextIdx != null && queued != null) {
      final Track nextTrack;
      try {
        nextTrack = await _ref
            .read(libraryControllerProvider.notifier)
            .withVideoId(queued)
            .timeout(_innerTube.lookupLimit);
      } on TimeoutException {
        logEvent('player', 'preResolve skip reason=matchTimedOut id=${queued.id}');
        return StreamFailure.timedOut;
      }
      final vid = nextTrack.videoId;
      if (vid == null) {
        logEvent('player', 'preResolve skip reason=noVideoId id=${queued.id}');
        return null;
      }
      if (queued.videoId == null &&
          mounted &&
          nextIdx < state.queue.length &&
          state.queue[nextIdx].id == queued.id) {
        final q = List<Track>.from(state.queue);
        q[nextIdx] = nextTrack;
        state = state.copyWith(queue: q);
        _saveSession();
      }
      return _preResolveUnlessCached(vid, lib.pipedInstances, dataSaver);
    }

    // Append and pre-warm Up Next radio once approaching the end of the queue.
    final autoQueue = _ref.read(themeControllerProvider).autoQueueEnabled;
    final curVid = state.currentTrack?.videoId;
    if (autoQueue && curVid != null) {
      final epoch = _radioEpoch;
      await _fillRadioQueue(
        curVid,
        epoch: epoch,
        targetCount: _refillRadioCount,
        enableRadio: true,
      );
      if (!mounted || epoch != _radioEpoch) return null;
      final filledIdx = _computeNextIndex();
      final upcoming = filledIdx == null ? null : state.queue[filledIdx];
      if (upcoming?.videoId != null) {
        return _preResolveUnlessCached(
          upcoming!.videoId!,
          lib.pipedInstances,
          dataSaver,
        );
      }
      if (_lastRadioFillFailed) {
        return StreamFailure.noConnection;
      }
    }
    return null;
  }

  Future<StreamFailure?> _preResolveUnlessCached(
    String videoId,
    List<String> pipedInstances,
    bool dataSaver,
  ) async {
    if (await _audioHandler.isTrackCached(videoId, allowLowQuality: dataSaver)) {
      logEvent(
        'player',
        'preResolve skip reason=cached vid=$videoId dataSaver=$dataSaver',
      );
      return null;
    }
    logEvent('player', 'preResolve start vid=$videoId dataSaver=$dataSaver');
    await _innerTube.preResolve(
      videoId,
      pipedInstances: pipedInstances,
      lowQuality: dataSaver,
    );
    logEvent('player', 'preResolve done vid=$videoId dataSaver=$dataSaver');
    return _innerTube.lookupFailureFor(videoId);
  }

  void _loadUiExtras(Track track) {
    _uiExtrasTrackId = track.id;
    unawaited(_extractWatercolorPalette(track.artworkUrl));
    unawaited(_loadLyrics(track).catchError((Object e) {
      logEvent('lyrics', 'load failed: ${e.runtimeType}');
      if (mounted && state.currentTrack?.id == track.id) {
        state = state.copyWith(isLoadingLyrics: false);
      }
    }));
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
    if (_audioHandler.onPlayIdle == _resumeSelection) {
      _audioHandler.onPlayIdle = null;
    }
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
    ref.read(localStorageProvider),
  );
});
