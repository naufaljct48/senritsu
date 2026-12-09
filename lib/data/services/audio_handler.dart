import 'dart:async';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import '../models/track.dart';
import 'local_stream_proxy.dart';

/// Bridges `media_kit` (libmpv audio engine) with `audio_service` + `audio_session`
/// so iOS Lock Screen, Control Center, AirPods, and background playback stay rock-solid.
class SenritsuAudioHandler extends BaseAudioHandler with QueueHandler {
  final Player player = Player(
    configuration: const PlayerConfiguration(
      title: 'Senritsu',
      bufferSize: 16 * 1024 * 1024, // 16MB smooth buffer for unstable mobile networks
    ),
  );
  final LocalStreamProxy _streamProxy = LocalStreamProxy();

  Future<void> Function()? onSkipNext;
  Future<void> Function()? onSkipPrevious;
  void Function()? onTrackCompleted;
  void Function(String error)? onPlaybackError;

  bool _wasPlayingBeforeInterruption = false;

  /// Position to report until mpv's own `time-pos` catches up after a seek or
  /// a track load; until then `player.state.position` still holds the old value.
  Duration? _positionOverride;

  SenritsuAudioHandler() {
    _configureAudioSession();
    _configureMpvProperties();
    _bindPlayerStreams();
  }

  Future<void> _configureMpvProperties() async {
    try {
      final platform = player.platform;
      if (platform is NativePlayer) {
        await platform.setProperty('cache', 'yes');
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
        player.pause();
      });

      session.interruptionEventStream.listen((event) {
        if (event.begin) {
          if (event.type == AudioInterruptionType.duck) {
            player.setVolume(28);
          } else {
            _wasPlayingBeforeInterruption = player.state.playing;
            player.pause();
          }
        } else {
          if (event.type == AudioInterruptionType.duck) {
            player.setVolume(100);
          } else if (_wasPlayingBeforeInterruption &&
              event.type == AudioInterruptionType.pause) {
            player.play();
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

    player.stream.buffering.listen((isBuffering) {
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
        onPlaybackError?.call(err);
      }
    });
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

  Future<void> playResolvedTrack(
    Track track,
    String streamUrl, {
    Map<String, String> httpHeaders = const {},
    bool lowQuality = false,
  }) async {
    try {
      final session = await AudioSession.instance;
      await session.setActive(true);
    } catch (_) {}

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

    _positionOverride = Duration.zero;
    _broadcastState(processingState: AudioProcessingState.loading);
    final playableUrl = streamUrl.startsWith('http')
        ? await _streamProxy.registerTrack(
            videoId: track.videoId ?? track.id,
            upstreamUrl: streamUrl,
            headers: httpHeaders,
            lowQuality: lowQuality,
          )
        : streamUrl;
    await player.open(
      Media(playableUrl),
      play: true,
    );
    _broadcastState(playing: true, processingState: AudioProcessingState.ready);
  }

  /// [allowLowQuality]: data saver is active, so a saver-quality cache file
  /// may be played.
  Future<bool> playFromCacheIfAvailable(
    Track track, {
    bool allowLowQuality = false,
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

    _positionOverride = Duration.zero;
    _broadcastState(processingState: AudioProcessingState.loading);
    await player.open(Media(localUrl), play: true);
    _broadcastState(playing: true, processingState: AudioProcessingState.ready);
    return true;
  }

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

  @override
  Future<void> play() => player.play();

  @override
  Future<void> pause() => player.pause();

  @override
  Future<void> seek(Duration position) async {
    _positionOverride = position;
    await player.seek(position);
    _broadcastState();
  }

  @override
  Future<void> skipToNext() async {
    if (onSkipNext != null) {
      await onSkipNext!();
    }
  }

  @override
  Future<void> skipToPrevious() async {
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
