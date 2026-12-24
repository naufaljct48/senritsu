import 'dart:async';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import '../../core/app_log.dart';
import '../models/track.dart';
import 'local_stream_proxy.dart';

/// Bridges `media_kit` (libmpv audio engine) with `audio_service` + `audio_session`
/// so iOS Lock Screen, Control Center, AirPods, and background playback stay rock-solid.
class SenritsuAudioHandler extends BaseAudioHandler with QueueHandler {
  final Player player;
  final LocalStreamProxy _streamProxy = LocalStreamProxy();

  Future<void> Function()? onSkipNext;
  Future<void> Function()? onSkipPrevious;
  /// Set while the selected track still needs to be opened. The engine
  /// may still hold the previous song after a failed or pending selection.
  Future<void> Function()? onPlayIdle;
  /// Reports whether a track is currently being resolved/loaded.
  bool Function()? isLoading;
  void Function()? onTrackCompleted;

  /// An mpv error, or the proxy failing a request for the open track.
  void Function(String error)? onPlaybackError;

  /// Last raw mpv/proxy error text; kept out of the UI, readable for debugging.
  String? lastRawError;

  /// videoId of the track mpv was last told to open; proxy failures for any
  /// other video are stale.
  String? _openVideoId;

  bool _wasPlayingBeforeInterruption = false;
  // User's playback intent; mpv reports playing=false on failure as well as pause.
  bool _playRequested = false;
  int _intentRev = 0;
  int _openingCount = 0;

  bool get playRequested => _playRequested;
  int get intentRevision => _intentRev;
  set playRequested(bool value) {
    _playRequested = value;
    _intentRev++;
  }

  bool? _lastBuffering;
  Duration? _previousDuration;
  int _openSeq = 0;

  /// Position to report until mpv's own `time-pos` catches up after a seek or
  /// a track load; until then `player.state.position` still holds the old value.
  Duration? _positionOverride;

  /// Resume after an audio interruption only when the user still wanted music
  /// and audio was playing or loading.
  static bool shouldResumeAfterInterruption({
    required bool playing,
    required bool loading,
    required bool playRequested,
  }) =>
      playRequested && (playing || loading);

  /// Avoids republishing [mediaItem] (which reloads artwork on iOS) for
  /// sub-second container duration jitter once a valid duration is set.
  static bool shouldUpdateMediaItemDuration(
    Duration? current,
    Duration reported,
  ) {
    if (reported <= Duration.zero) return false;
    if (current == null || current <= Duration.zero) return true;
    return (current - reported).abs() >= const Duration(seconds: 1);
  }

  SenritsuAudioHandler({Player? player})
      : player = player ??
            Player(
              configuration: const PlayerConfiguration(
                title: 'Senritsu',
                bufferSize: 16 * 1024 * 1024, // 16MB smooth buffer for unstable mobile networks
              ),
            ) {
    _streamProxy.onRequestFailed = (videoId) {
      if (videoId != _openVideoId) return;
      final why = _streamProxy.failureFor(videoId)?.name ?? 'unknown';
      logEvent('audio', 'proxy error vid=$videoId reason=$why');
      _reportError('Stream proxy: request for $videoId failed ($why)');
    };
    _configureAudioSession();
    _configureMpvProperties();
    _bindPlayerStreams();
  }

  void _reportError(String error) {
    lastRawError = error;
    onPlaybackError?.call(error);
  }

  Future<void> _configureMpvProperties() async {
    try {
      final platform = player.platform;
      if (platform is NativePlayer) {
        // media_kit sets 5 s. mpv only talks to the loopback proxy, which holds
        // the response until the upstream's first byte or its own timeouts
        // (12 s connect, 30 s idle); 5 s turned a slow first byte into
        // "Failed to open".
        await platform.setProperty('network-timeout', '60');
        await platform.setProperty('cache', 'yes');
        // The loopback proxy already caches to disk. Keep mpv's read-ahead
        // in memory so it doesn't need a second writable cache directory.
        await platform.setProperty('cache-on-disk', 'no');
        await platform.setProperty('demuxer-max-bytes', '16M');
        await platform.setProperty('demuxer-readahead-secs', '10');
        await platform.setProperty('force-seekable', 'yes');
        await platform.setProperty('vid', 'no');
      }
    } catch (_) {}
  }

  Future<void> _configureAudioSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      await session.setActive(true);

      session.becomingNoisyEventStream.listen((_) {
        logEvent('audio', 'becomingNoisy action=pause');
        pause();
      });

      session.interruptionEventStream.listen((event) {
        if (event.begin) {
          final loading = isLoading?.call() ?? (onPlayIdle != null);
          logEvent(
            'audio',
            'interruption begin type=${event.type.name} '
                'playing=${player.state.playing} loading=$loading '
                'playRequested=$playRequested',
          );
          if (event.type == AudioInterruptionType.duck) {
            player.setVolume(28);
          } else {
            _wasPlayingBeforeInterruption = shouldResumeAfterInterruption(
              playing: player.state.playing,
              loading: loading,
              playRequested: playRequested,
            );
            pause();
          }
        } else {
          logEvent(
            'audio',
            'interruption end type=${event.type.name} '
                'wasPlaying=$_wasPlayingBeforeInterruption',
          );
          if (event.type == AudioInterruptionType.duck) {
            player.setVolume(100);
          } else if (_wasPlayingBeforeInterruption &&
              event.type == AudioInterruptionType.pause) {
            play();
          }
          _wasPlayingBeforeInterruption = false;
        }
      });
    } catch (_) {}
  }

  void _bindPlayerStreams() {
    player.stream.playing.listen((isPlaying) {
      _broadcastState(playing: isPlaying);
    });

    // Lock screen extrapolates from updatePosition + speed, so position is only
    // broadcast on discontinuities; this listener just retires the override.
    player.stream.position.listen((position) {
      final target = _positionOverride;
      if (target != null &&
          (position - target).abs() < const Duration(milliseconds: 1500)) {
        _positionOverride = null;
      }
    });

    player.stream.duration.listen(_syncMediaItemDuration);

    player.stream.buffering.listen((isBuffering) {
      if (_lastBuffering != isBuffering) {
        _lastBuffering = isBuffering;
        logEvent(
          'audio',
          'buffering ${isBuffering ? 'start' : 'end'} vid=${_openVideoId ?? 'none'}',
        );
      }
      _broadcastState(
        processingState: isBuffering
            ? AudioProcessingState.buffering
            : AudioProcessingState.ready,
      );
    });

    player.stream.completed.listen((isCompleted) {
      if (isCompleted) {
        _broadcastState();
        onTrackCompleted?.call();
      }
    });

    player.stream.error.listen((err) {
      if (err.trim().isNotEmpty) {
        logEvent('audio', 'mpv error: ${sanitizeLogError(err)}');
        _reportError(err);
      }
    });
  }

  void _syncMediaItemDuration(Duration reported) {
    if (reported <= Duration.zero) {
      _previousDuration = null;
      return;
    }
    if (_previousDuration != null && reported == _previousDuration) return;
    _previousDuration = null;
    if (_openVideoId == null) return;
    final current = mediaItem.value;
    if (current == null ||
        !shouldUpdateMediaItemDuration(current.duration, reported)) {
      return;
    }
    // Sync elapsed position before setMediaItem triggers updateNowPlayingInfo on iOS.
    _broadcastState(playing: playbackState.value.playing);
    mediaItem.add(current.copyWith(duration: reported));
  }

  // PlaybackState.copyWith keeps the old updatePosition but stamps a new
  // updateTime, so every broadcast must carry the current position.
  void _broadcastState({
    bool? playing,
    AudioProcessingState? processingState,
  }) {
    final isPlaying = playing ?? player.state.playing;
    playbackState.add(
      playbackState.value.copyWith(
        playing: isPlaying,
        processingState: processingState ?? playbackState.value.processingState,
        updatePosition: _positionOverride ?? player.state.position,
        controls: [
          MediaControl.skipToPrevious,
          isPlaying ? MediaControl.pause : MediaControl.play,
          MediaControl.skipToNext,
        ],
        androidCompactActionIndices: const [0, 1, 2],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
          MediaAction.skipToNext,
          MediaAction.skipToPrevious,
        },
      ),
    );
  }

  /// [startAt]: position to open at. Reads [playRequested] right before mpv
  /// opens the URL and reconciles afterwards if play/pause arrived during open.
  /// [beforeOpen]: called right before mpv opens the URL; returning false skips
  /// the open (the caller's load was superseded meanwhile).
  Future<void> playResolvedTrack(
    Track track,
    String streamUrl, {
    Map<String, String> httpHeaders = const {},
    bool lowQuality = false,
    Duration startAt = Duration.zero,
    bool Function()? beforeOpen,
  }) async {
    try {
      final session = await AudioSession.instance;
      await session.setActive(true);
    } catch (_) {}

    final playableUrl = streamUrl.startsWith('http')
        ? await _streamProxy.registerTrack(
            videoId: track.videoId ?? track.id,
            upstreamUrl: streamUrl,
            headers: httpHeaders,
            lowQuality: lowQuality,
          )
        : streamUrl;
    if (beforeOpen != null && !beforeOpen()) return;
    await _openTrack(track, playableUrl, startAt: startAt);
  }

  /// [allowLowQuality]: data saver is active, so a saver-quality cache file
  /// may be played. Other parameters as in [playResolvedTrack].
  Future<bool> playFromCacheIfAvailable(
    Track track, {
    bool allowLowQuality = false,
    Duration startAt = Duration.zero,
    bool Function()? beforeOpen,
  }) async {
    final vid = track.videoId ?? track.id;
    final localUrl = await _streamProxy.registerCachedOnly(
      vid,
      allowLowQuality: allowLowQuality,
    );
    if (localUrl == null) return false;

    try {
      final session = await AudioSession.instance;
      await session.setActive(true);
    } catch (_) {}

    if (beforeOpen != null && !beforeOpen()) return false;
    await _openTrack(track, localUrl, startAt: startAt);
    return true;
  }

  Future<void> _openTrack(
    Track track,
    String url, {
    required Duration startAt,
  }) async {
    mediaItem.add(
      MediaItem(
        id: track.id,
        title: track.title,
        artist: track.artist,
        album: track.album ??
            (track.source == TrackSource.spotify ? 'Spotify' : 'YouTube Music'),
        duration: track.duration > Duration.zero ? track.duration : null,
        artUri: track.artworkUrl != null ? Uri.tryParse(track.artworkUrl!) : null,
      ),
    );

    final nextVideoId = track.videoId ?? track.id;
    final openSeq = ++_openSeq;
    _previousDuration =
        nextVideoId != _openVideoId && player.state.duration > Duration.zero
            ? player.state.duration
            : null;
    _positionOverride = startAt;
    _openVideoId = nextVideoId;
    final openPlay = playRequested;
    final openRev = _intentRev;
    logEvent(
      'audio',
      'open vid=$_openVideoId ${describeLoopbackUrl(url)} '
          'startAt=${startAt.inMilliseconds}ms play=$openPlay',
    );
    _broadcastState(processingState: AudioProcessingState.loading);
    _openingCount++;
    try {
      await player.open(
        Media(url, start: startAt > Duration.zero ? startAt : null),
        play: openPlay,
      );
    } finally {
      _openingCount--;
    }
    if (_openSeq != openSeq) return;
    var lastRev = openRev;
    while (_intentRev != lastRev) {
      lastRev = _intentRev;
      if (playRequested) {
        await player.play();
      } else {
        await player.pause();
      }
      if (_openSeq != openSeq) return;
    }
    _broadcastState(
      playing: player.state.playing,
      processingState: AudioProcessingState.ready,
    );
    _syncMediaItemDuration(player.state.duration);
  }

  /// Reconciles the engine with [playRequested] after post-open steps such as
  /// seeking to a resumed position, repeating if intent changes mid-step.
  Future<void> syncPlaybackToIntent() async {
    final seq = _openSeq;
    if (_openingCount > 0) return;
    var lastRev = _intentRev;
    if (player.state.playing == playRequested) return;
    var changed = false;

    Future<void> apply() async {
      changed = true;
      if (playRequested) {
        await _ensureProxy();
        if (_openSeq != seq || _openingCount > 0) return;
        if (playRequested) {
          await player.play();
        } else {
          await player.pause();
        }
      } else {
        await player.pause();
      }
    }

    await apply();
    if (_openSeq != seq || _openingCount > 0) return;
    while (_intentRev != lastRev) {
      lastRev = _intentRev;
      if (player.state.playing != playRequested) {
        await apply();
        if (_openSeq != seq || _openingCount > 0) return;
      }
    }
    if (changed) {
      _broadcastState(playing: player.state.playing);
    }
  }

  /// Last failure the proxy recorded for [videoId] (null if none known).
  StreamFailure? streamFailureFor(String videoId) =>
      _streamProxy.failureFor(videoId);

  void setMaxStreamCacheMb(int mb) => _streamProxy.setMaxCacheMb(mb);
  Future<(int bytes, int count)> getCacheStats() => _streamProxy.getCacheStats();
  Future<(int bytes, int count)> getDownloadsStats() =>
      _streamProxy.getDownloadsStats();
  Future<void> clearCache() => _streamProxy.clearCache();
  Future<void> clearAllDownloads() => _streamProxy.clearAllDownloads();
  Future<bool> isTrackCached(String videoId, {bool allowLowQuality = false}) =>
      _streamProxy.isCached(videoId, allowLowQuality: allowLowQuality);
  Future<Set<String>> listDownloadedIds() => _streamProxy.listDownloadedIds();
  Future<bool> downloadTrackOffline({
    required String videoId,
    required String upstreamUrl,
    Map<String, String> headers = const {},
  }) =>
      _streamProxy.downloadOffline(
        videoId: videoId,
        upstreamUrl: upstreamUrl,
        headers: headers,
      );
  Future<void> removeOfflineDownload(String videoId) =>
      _streamProxy.removeOfflineDownload(videoId);

  // Resuming or seeking may make mpv reconnect to the proxy, which iOS may have
  // silenced while the app was suspended (paused with the screen locked).
  Future<void> _ensureProxy() =>
      _streamProxy.ensureStarted().catchError((Object _) {});

  /// Stops the current audio engine while loading the next track without
  /// clearing the user's [playRequested] intent.
  Future<void> pauseForLoad() {
    logEvent('audio', 'cmd pauseForLoad vid=${_openVideoId ?? 'none'}');
    return player.pause();
  }

  @override
  Future<void> play() async {
    logEvent('audio', 'cmd play vid=${_openVideoId ?? 'idle'}');
    final pending = onPlayIdle;
    if (pending != null) {
      await pending();
      return;
    }
    playRequested = true;
    if (_openingCount > 0 || (isLoading?.call() ?? false)) return;
    await _ensureProxy();
    if (playRequested &&
        onPlayIdle == null &&
        _openingCount == 0 &&
        !(isLoading?.call() ?? false)) {
      await player.play();
    }
  }

  @override
  Future<void> pause() {
    playRequested = false;
    logEvent('audio', 'cmd pause vid=${_openVideoId ?? 'none'}');
    return player.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    logEvent(
      'audio',
      'cmd seek target=${position.inMilliseconds}ms vid=${_openVideoId ?? 'none'}',
    );
    _positionOverride = position;
    await _ensureProxy();
    await player.seek(position);
    _broadcastState();
  }

  @override
  Future<void> skipToNext() async {
    logEvent('audio', 'cmd skipToNext vid=${_openVideoId ?? 'none'}');
    if (onSkipNext != null) {
      await onSkipNext!();
    }
  }

  @override
  Future<void> skipToPrevious() async {
    logEvent(
      'audio',
      'cmd skipToPrevious pos=${player.state.position.inMilliseconds}ms '
          'vid=${_openVideoId ?? 'none'}',
    );
    if (player.state.position.inSeconds > 3) {
      await seek(Duration.zero);
      return;
    }
    if (onSkipPrevious != null) {
      await onSkipPrevious!();
    }
  }

  @override
  Future<void> stop() async {
    logEvent('audio', 'cmd stop vid=${_openVideoId ?? 'none'}');
    _openVideoId = null;
    playRequested = false;
    _previousDuration = null;
    _openSeq++;
    await player.stop();
    _positionOverride = Duration.zero;
    _broadcastState(playing: false, processingState: AudioProcessingState.idle);
    await super.stop();
  }

  Future<void> dispose() async {
    await _streamProxy.close();
    await player.dispose();
  }
}
