import 'package:dio/dio.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

// Pure Dart (no Flutter) so `tool/probe_streams.dart` runs the exact selection
// and probe code the app uses.

/// Tier 1 manifest clients, tried in order.
const streamClients = [YoutubeApiClient.android];

/// The app asks for manifests without the watch page first (see
/// `InnerTubeService._fetchManifest`); the probe script reports this mode.
const streamRequireWatchPage = false;

/// Saver mode skips the ultra-low (~30 kbps, itag 599/600) formats.
const int saverMinBitrateBps = 45000;

/// Orders audio-only candidates. Muxed (audio + video) formats are never
/// candidates: the app would download the video just to discard it.
///
/// Normal: MP4/AAC first, then bitrate descending.
/// Saver: bitrate ascending from [saverMinBitrateBps] upward.
List<T> orderAudioCandidates<T>({
  required Iterable<T> audioOnly,
  required int Function(T) bitrateOf,
  bool Function(T)? isMp4,
  required bool lowQuality,
  int maxAudio = 3,
}) {
  final List<T> audio;
  if (lowQuality) {
    audio = audioOnly.where((s) => bitrateOf(s) >= saverMinBitrateBps).toList()
      ..sort((a, b) => bitrateOf(a).compareTo(bitrateOf(b)));
  } else {
    int mp4(T s) => (isMp4?.call(s) ?? false) ? 1 : 0;
    audio = audioOnly.toList()
      ..sort((a, b) {
        final byContainer = mp4(b).compareTo(mp4(a));
        if (byContainer != 0) return byContainer;
        return bitrateOf(b).compareTo(bitrateOf(a));
      });
  }
  return audio.take(maxAudio).toList();
}

/// [orderAudioCandidates] over a youtube_explode manifest. Dubbed/secondary
/// audio tracks are dropped when the default track is present.
List<AudioOnlyStreamInfo> orderManifestCandidates(
  StreamManifest manifest, {
  required bool lowQuality,
}) {
  final audio = manifest.audioOnly.toList();
  if (audio.any((s) => s.audioTrack?.audioIsDefault ?? false)) {
    audio.removeWhere((s) => s.audioTrack != null && !s.audioTrack!.audioIsDefault);
  }
  return orderAudioCandidates<AudioOnlyStreamInfo>(
    audioOnly: audio,
    bitrateOf: (s) => s.bitrate.bitsPerSecond,
    isMp4: (s) => s.container.name.toLowerCase() == 'mp4',
    lowQuality: lowQuality,
  );
}

/// The User-Agent a stream URL from [client] expects. It lives in the payload,
/// not in `client.headers`, for every built-in client.
String? clientUserAgent(YoutubeApiClient client) =>
    (client.payload['context']?['client']?['userAgent'] as String?) ??
    client.headers['User-Agent']?.toString();

/// Start + near-EOF range probe so 1-minute-capped streams are never accepted:
/// - `2`: start (`0-1023`) AND deep offset (`EOF-2KB`, or 1.8MB when the
///   length is unknown) both return HTTP 200/206.
/// - `1`: only the start answers (capped stream).
/// - `0`: unreachable / 403.
Future<int> probeStreamFullness(
  Dio dio,
  String url,
  Map<String, String> headers, {
  int? knownLength,
}) async {
  final clen =
      knownLength ?? int.tryParse(Uri.tryParse(url)?.queryParameters['clen'] ?? '');
  final deepOffset = (clen != null && clen > 4096)
      ? (clen - 2048).clamp(0, clen - 1024)
      : 1800000;
  final results = await Future.wait([
    verifyRange(dio, url, headers, 'bytes=0-1023'),
    verifyRange(dio, url, headers, 'bytes=$deepOffset-${deepOffset + 1023}'),
  ]);
  if (!results[0]) return 0;
  return results[1] ? 2 : 1;
}

Future<bool> verifyRange(
  Dio dio,
  String url,
  Map<String, String> headers,
  String range,
) async {
  try {
    final res = await dio.get<dynamic>(
      url,
      options: Options(
        responseType: ResponseType.bytes,
        validateStatus: (_) => true,
        headers: {'Range': range, ...headers},
      ),
    );
    return res.statusCode == 200 || res.statusCode == 206;
  } catch (_) {
    return false;
  }
}
