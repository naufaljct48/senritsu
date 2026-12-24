import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'audio_range.dart';

// Pure Dart (no Flutter) so `tool/probe_streams.dart` runs the exact selection
// and probe code the app uses.

/// User-Agent the VISIONOS client's stream URLs are tied to.
const visionOsUserAgent =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';

/// Outcome of one VISIONOS lookup + probe attempt for a single route and id.
/// - `refused`: verdict on the visitor id (cut-off stream, OK without formats,
///   or rate-limit text).
/// - `addressRefused`: `LOGIN_REQUIRED` (not age/private) on a request that
///   carried an id — verdict on the sender's address / connection.
enum VisionOsOutcome { ok, refused, addressRefused, unavailable }

/// Wraps a network/timeout error from the stream range probe so callers can
/// distinguish it from a player-route transport failure.
class StreamProbeNetworkException implements Exception {
  final Object cause;
  const StreamProbeNetworkException(this.cause);

  @override
  String toString() => 'StreamProbeNetworkException($cause)';
}

class VisionOsAttempt {
  final VisionOsOutcome outcome;
  final Map<String, dynamic>? format;
  final String? visitorData;
  final String detail;

  const VisionOsAttempt({
    required this.outcome,
    this.format,
    this.visitorData,
    required this.detail,
  });
}

final RegExp _unavailableLoginReason = RegExp(
  r'\bage\b|age[- ]?restricted|inappropriate|\bprivate\b',
  caseSensitive: false,
);

final RegExp _rateLimitedReason = RegExp(
  r"this content isn['’]t available,\s*try again later",
  caseSensitive: false,
);

/// True for transport/timeout failures (not an HTTP error response).
bool isNetworkError(Object error) {
  if (error is TimeoutException ||
      error is SocketException ||
      error is HttpException ||
      error is TlsException) {
    return true;
  }
  if (error is DioException) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
      case DioExceptionType.connectionError:
      case DioExceptionType.badCertificate:
        return true;
      case DioExceptionType.badResponse:
      case DioExceptionType.cancel:
        return false;
      case DioExceptionType.unknown:
        return error.response == null;
    }
  }
  return false;
}

String? _playabilityReason(Map<String, dynamic>? playability) {
  final reason = playability?['reason'];
  if (reason is String && reason.trim().isNotEmpty) return reason.trim();
  final messages = playability?['messages'];
  if (messages is List && messages.isNotEmpty && messages.first is String) {
    final first = (messages.first as String).trim();
    if (first.isNotEmpty) return first;
  }
  return null;
}

String _truncateReason(String reason) {
  final singleLine = reason.replaceAll(RegExp(r'\s+'), ' ').trim();
  return singleLine.length <= 80 ? singleLine : singleLine.substring(0, 80);
}

VisionOsOutcome _classifyNoFormats(
  String? status,
  String? reason, {
  required bool sentVisitorId,
}) {
  if (reason != null && _rateLimitedReason.hasMatch(reason)) {
    return VisionOsOutcome.refused;
  }
  if (status == 'LOGIN_REQUIRED') {
    if (reason != null && _unavailableLoginReason.hasMatch(reason)) {
      return VisionOsOutcome.unavailable;
    }
    return sentVisitorId
        ? VisionOsOutcome.addressRefused
        : VisionOsOutcome.refused;
  }
  if (status == 'OK') return VisionOsOutcome.refused;
  return VisionOsOutcome.unavailable;
}

String _formatStatusDetail(String? status, String? reason) {
  final st = status != null && status.isNotEmpty ? status : 'unknown';
  if (reason == null || reason.isEmpty) return 'status=$st';
  return 'status=$st reason="${_truncateReason(reason)}"';
}

Future<Map<String, dynamic>?> _postVisionOsPlayer(
  Dio dio,
  String videoId, {
  String? visitorData,
}) async {
  final res = await dio.post<Map<String, dynamic>>(
    'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
    options: Options(
      headers: {
        'Content-Type': 'application/json',
        'User-Agent': visionOsUserAgent,
        'X-Goog-Visitor-Id': ?visitorData,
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
          'visitorData': ?visitorData,
        },
      },
      'videoId': videoId,
      'contentCheckOk': true,
      'racyCheckOk': true,
    },
  );
  return res.data;
}

List<Map<String, dynamic>> _extractAudioFormats(Map<String, dynamic>? data) {
  final adaptive =
      (data?['streamingData']?['adaptiveFormats'] as List<dynamic>?) ??
          const [];
  final audio = <Map<String, dynamic>>[];
  for (final item in adaptive) {
    if (item is! Map) continue;
    final fmt = item is Map<String, dynamic>
        ? item
        : Map<String, dynamic>.from(item);
    final mime = (fmt['mimeType'] as String?) ?? '';
    final url = fmt['url'] as String?;
    if (mime.startsWith('audio/') && url != null && url.isNotEmpty) {
      audio.add(fmt);
    }
  }
  return audio;
}

/// Asks VISIONOS for [videoId] over [dio] with one visitor id and probes the
/// audio candidates over [probeDio] (defaults to [dio]) for full-length
/// reachability.
///
/// With a non-empty [visitorData], sends exactly one player request. Without
/// one, a refusal carrying a fresh `responseContext.visitorData` is repeated
/// once with that id. When a candidate probes as 1 (capped), remaining
/// candidates for this id are skipped unless [probeAllCandidates] is true.
/// Player Dio exceptions pass through; stream-probe network errors are wrapped
/// in [StreamProbeNetworkException].
Future<VisionOsAttempt> probeVisionOsAttempt(
  Dio dio,
  String videoId, {
  Dio? probeDio,
  String? visitorData,
  bool lowQuality = false,
  bool probeAllCandidates = false,
  bool Function()? shouldStop,
}) async {
  var vd = visitorData != null && visitorData.isNotEmpty ? visitorData : null;
  var sentVisitorId = vd != null;
  var data = await _postVisionOsPlayer(dio, videoId, visitorData: vd);
  var audio = _extractAudioFormats(data);
  var playability = data?['playabilityStatus'] as Map<String, dynamic>?;
  var status = playability?['status'] as String?;
  var reason = _playabilityReason(playability);

  if (vd == null) {
    final fresh = data?['responseContext']?['visitorData'] as String?;
    if (fresh != null && fresh.isNotEmpty) {
      vd = fresh;
      final firstOutcome = _classifyNoFormats(
        status,
        reason,
        sentVisitorId: false,
      );
      if (audio.isEmpty &&
          (firstOutcome == VisionOsOutcome.refused ||
              firstOutcome == VisionOsOutcome.addressRefused)) {
        if (shouldStop?.call() ?? false) {
          return VisionOsAttempt(
            outcome: VisionOsOutcome.refused,
            visitorData: vd,
            detail: 'aborted',
          );
        }
        sentVisitorId = true;
        data = await _postVisionOsPlayer(dio, videoId, visitorData: vd);
        audio = _extractAudioFormats(data);
        playability = data?['playabilityStatus'] as Map<String, dynamic>?;
        status = playability?['status'] as String?;
        reason = _playabilityReason(playability);
      }
    }
  }

  final ordered = audio.isEmpty
      ? const <Map<String, dynamic>>[]
      : orderAudioCandidates<Map<String, dynamic>>(
          audioOnly: audio,
          bitrateOf: (f) => ((f['bitrate'] as num?) ?? 0).toInt(),
          isMp4: (f) =>
              ((f['mimeType'] as String?) ?? '').startsWith('audio/mp4'),
          lowQuality: lowQuality,
        );

  if (ordered.isEmpty) {
    return VisionOsAttempt(
      outcome: _classifyNoFormats(
        status,
        reason,
        sentVisitorId: sentVisitorId,
      ),
      visitorData: vd,
      detail: audio.isEmpty
          ? _formatStatusDetail(status, reason)
          : 'noMatchingFormats total=${audio.length} '
              '${_formatStatusDetail(status, reason)}',
    );
  }

  final probes = <String>[];
  for (final fmt in ordered) {
    if (shouldStop?.call() ?? false) {
      return VisionOsAttempt(
        outcome: VisionOsOutcome.refused,
        visitorData: vd,
        detail: probes.isEmpty ? 'aborted' : 'probes=${probes.join(',')}',
      );
    }
    final clen = int.tryParse(fmt['contentLength']?.toString() ?? '');
    final itag = fmt['itag'] ?? '-';
    final int reach;
    try {
      reach = await probeStreamFullness(
        probeDio ?? dio,
        fmt['url'] as String,
        const {'User-Agent': visionOsUserAgent},
        knownLength: clen,
        shouldStop: shouldStop,
        rethrowNetworkErrors: true,
      );
    } catch (e) {
      if (isNetworkError(e)) throw StreamProbeNetworkException(e);
      rethrow;
    }
    probes.add('$itag:$reach');
    if (reach == 2) {
      final bitrate = ((fmt['bitrate'] as num?) ?? 0).toInt();
      return VisionOsAttempt(
        outcome: VisionOsOutcome.ok,
        format: fmt,
        visitorData: vd,
        detail: 'itag=$itag bitrate=$bitrate size=${clen ?? -1}',
      );
    }
    if (reach == 1 && !probeAllCandidates) break;
  }

  return VisionOsAttempt(
    outcome: VisionOsOutcome.refused,
    visitorData: vd,
    detail: 'probes=${probes.join(',')}',
  );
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
  bool Function()? shouldStop,
  bool rethrowNetworkErrors = false,
}) async {
  if (shouldStop?.call() ?? false) return 0;
  final length = knownLength != null && knownLength > 0
      ? knownLength
      : int.tryParse(Uri.tryParse(url)?.queryParameters['clen'] ?? '');
  if (length != null && length > 0) {
    final offset = length > 4096 ? length - 2048 : 1800000;
    final firstFuture = _probeRange(
      dio,
      url,
      headers,
      0,
      rethrowNetworkErrors: rethrowNetworkErrors,
    );
    final tailFuture = _probeRange(
      dio,
      url,
      headers,
      offset,
      rethrowNetworkErrors: rethrowNetworkErrors,
    );
    // Attach handlers to both parallel probes so neither leaks an unhandled
    // async error when both fail.
    Object? firstErr;
    Object? tailErr;
    final results = await Future.wait([
      firstFuture.catchError((Object e) {
        firstErr = e;
        return null;
      }),
      tailFuture.catchError((Object e) {
        tailErr = e;
        return null;
      }),
    ]);
    final err = firstErr ?? tailErr;
    if (err != null) throw err;
    final head = results[0];
    final tail = results[1];
    if (head == null || (head > 0 && head != length)) return 0;
    return tail != null && (tail == 0 || tail == length) ? 2 : 1;
  }
  final size = await _probeRange(
    dio,
    url,
    headers,
    0,
    rethrowNetworkErrors: rethrowNetworkErrors,
  );
  if (size == null) return 0;
  if (shouldStop?.call() ?? false) return 0;
  final offset = size > 4096 ? size - 2048 : 1800000;
  final tail = await _probeRange(
    dio,
    url,
    headers,
    offset,
    rethrowNetworkErrors: rethrowNetworkErrors,
  );
  return tail != null && (tail == 0 || size == 0 || tail == size) ? 2 : 1;
}

/// Checks a progressive stream in one Range request at 90% of the size
/// estimated from [bitrate] (bps) and [approxDurationMs], falling back to
/// [probeStreamFullness] when either number is missing or the server replies 416.
Future<({int reach, int? size})> probeEstimatedStreamFullness(
  Dio dio,
  String url,
  Map<String, String> headers, {
  int? bitrate,
  int? approxDurationMs,
  bool Function()? shouldStop,
  bool rethrowNetworkErrors = false,
}) async {
  if (bitrate != null &&
      bitrate > 0 &&
      approxDurationMs != null &&
      approxDurationMs > 0) {
    final estimated = (bitrate * approxDurationMs) ~/ 8000;
    final offset = (estimated * 9) ~/ 10;
    if (offset > 0) {
      int? status;
      final total = await _probeRange(
        dio,
        url,
        headers,
        offset,
        rethrowNetworkErrors: rethrowNetworkErrors,
        onStatus: (code) => status = code,
      );
      if (total != null) {
        return (reach: 2, size: total > 0 ? total : null);
      }
      if (status != 416) {
        return (reach: 0, size: null);
      }
      if (shouldStop?.call() ?? false) {
        return (reach: 0, size: null);
      }
    }
  }
  final reach = await probeStreamFullness(
    dio,
    url,
    headers,
    shouldStop: shouldStop,
    rethrowNetworkErrors: rethrowNetworkErrors,
  );
  return (reach: reach, size: null);
}

/// Null for an invalid response, zero for a valid range of unknown total size.
Future<int?> _probeRange(
  Dio dio,
  String url,
  Map<String, String> headers,
  int offset, {
  bool rethrowNetworkErrors = false,
  void Function(int? statusCode)? onStatus,
}) async {
  try {
    final res = await dio.get<ResponseBody>(
      url,
      options: Options(
        responseType: ResponseType.stream,
        validateStatus: (_) => true,
        headers: {...headers, 'Range': 'bytes=$offset-${offset + 1023}'},
      ),
    );
    onStatus?.call(res.statusCode);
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
  } catch (e) {
    if (rethrowNetworkErrors && isNetworkError(e)) rethrow;
    return null;
  }
}
