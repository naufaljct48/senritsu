import 'package:dio/dio.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'audio_range.dart';

// Pure Dart (no Flutter) so `tool/probe_streams.dart` runs the exact selection
// and probe code the app uses.

/// User-Agent the VISIONOS client's stream URLs are tied to.
const visionOsUserAgent =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';

/// Audio formats (raw InnerTube `adaptiveFormats` entries that carry a direct
/// `url`) from the VISIONOS client, plus the visitor id to reuse next time.
///
/// youtube_explode_dart 3.1.0 predates this client; the values mirror
/// yt-dlp's tokenless default. Its audio-only URLs are served in full without
/// a PO Token, unlike the android client's. Without a visitor id YouTube
/// answers "Sign in to confirm you're not a bot", so a first request that
/// comes back empty is repeated once with the id that response carried.
Future<(List<dynamic> formats, String? visitorData)> fetchVisionOsAudioFormats(
  Dio dio,
  String videoId, {
  String? visitorData,
}) async {
  var vd = visitorData;
  for (var attempt = 0; attempt < 2; attempt++) {
    final res = await dio.post<Map<String, dynamic>>(
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
      options: Options(
        headers: {
          'Content-Type': 'application/json',
          'User-Agent': visionOsUserAgent,
          'X-Goog-Visitor-Id': ?vd,
        },
      ),
      data: {
        'context': {
          'client': {
            'clientName': 'VISIONOS',
            'clientVersion': '1.02',
            'deviceMake': 'Apple',
            'deviceModel': 'RealityDevice17,1',
            'osName': 'visionOS',
            'osVersion': '26.5.23O471',
            'hl': 'en',
            'timeZone': 'UTC',
            'utcOffsetMinutes': 0,
            'visitorData': ?vd,
          },
        },
        'videoId': videoId,
        'contentCheckOk': true,
        'racyCheckOk': true,
      },
    );
    final adaptive =
        (res.data?['streamingData']?['adaptiveFormats'] as List<dynamic>?) ??
            const [];
    final audio = adaptive.where((f) {
      final mime = (f['mimeType'] as String?) ?? '';
      final url = f['url'] as String?;
      return mime.startsWith('audio/') && url != null && url.isNotEmpty;
    }).toList();
    final fresh = res.data?['responseContext']?['visitorData'] as String?;
    if (audio.isNotEmpty) return (audio, vd ?? fresh);
    if (fresh == null || fresh.isEmpty || fresh == vd) break;
    vd = fresh;
  }
  return (const <dynamic>[], vd);
}

/// youtube_explode manifest clients, tried in order after VISIONOS.
const streamClients = [YoutubeApiClient.android];

/// The app asks for manifests without the watch page first (see
/// `InnerTubeService._fetchManifest`); the probe script reports this mode.
const streamRequireWatchPage = false;

/// Saver mode skips the ultra-low (~30 kbps, itag 599/600) formats.
const int saverMinBitrateBps = 45000;

/// Orders audio-only candidates. Muxed (audio + video) formats are never
/// candidates: the app would download the video just to discard it.
///
/// Normal: prefer MP4/AAC, reserving one probe for another container.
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
  final selected = audio.take(maxAudio).toList();
  if (!lowQuality && isMp4 != null && maxAudio > 1 &&
      audio.length > maxAudio && selected.every(isMp4)) {
    final alternate = audio.skip(maxAudio).where((s) => !isMp4(s)).firstOrNull;
    if (alternate != null) selected.last = alternate;
  }
  return selected;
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

/// Probe both the beginning and the end before accepting a candidate.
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
  final length = knownLength != null && knownLength > 0
      ? knownLength
      : int.tryParse(Uri.tryParse(url)?.queryParameters['clen'] ?? '');
  final first = _probeRange(dio, url, headers, 0);
  // Keep the parallel fast path for manifests with a known size. Otherwise
  // learn it from the first response so short songs do not hit a false 416.
  final size = length != null && length > 0 ? length : await first;
  if (size == null) return 0;
  final offset = size > 4096 ? size - 2048 : 1800000;
  final tail = await _probeRange(dio, url, headers, offset);
  final head = await first;
  if (head == null || (head > 0 && head != size)) return 0;
  return tail != null && (tail == 0 || size == 0 || tail == size) ? 2 : 1;
}

/// Null for an invalid response, zero for a valid range of unknown total size.
Future<int?> _probeRange(
  Dio dio,
  String url,
  Map<String, String> headers,
  int offset,
) async {
  try {
    final res = await dio.get<ResponseBody>(
      url,
      options: Options(
        responseType: ResponseType.stream,
        validateStatus: (_) => true,
        headers: {...headers, 'Range': 'bytes=$offset-${offset + 1023}'},
      ),
    );
    final body = res.data;
    if (body == null) return null;
    if ((res.statusCode != 200 && res.statusCode != 206) ||
        isErrorDocument(
          res.headers.value('content-type'),
          partial: res.statusCode == 206,
        )) {
      await body.stream.listen(null).cancel();
      return null;
    }
    // Some origins ignore Range. Stop as soon as the declared length or
    // actual byte count covers this offset, without buffering the song.
    final stream = body.stream.timeout(const Duration(seconds: 12));
    if (res.statusCode == 200) {
      final length = int.tryParse(res.headers.value('content-length') ?? '');
      var received = 0;
      await for (final chunk in stream) {
        if (chunk.isEmpty) continue;
        if (length != null) return length > offset ? length : null;
        received += chunk.length;
        if (received > offset) return 0;
      }
      return null;
    }
    final segment = parseAudioRange(res.headers.value('content-range'));
    if (segment == null || segment.start != offset || segment.end > offset + 1023) {
      await body.stream.listen(null).cancel();
      return null;
    }
    var bytes = 0;
    await for (final chunk in stream) {
      bytes += chunk.length;
      if (bytes > 1024) return null;
    }
    if (bytes != segment.end - segment.start + 1) return null;
    return segment.total ?? 0;
  } catch (_) {
    return null;
  }
}
