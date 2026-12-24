// Regression check for the stream resolver's tier 1 (youtube_explode manifest).
//
//   dart run tool/probe_streams.dart [--visionos-only] [--clients android]
//       [--watch-page both|true|false] [--ids id1,id2] [--no-download]
//       [--verbose]
//
// For each video it fetches the manifest the way InnerTubeService does, lists
// audio-only and muxed streams, runs the real candidate ordering + full-length
// probe (lib/data/services/stream_selection.dart) in normal and saver mode,
// then downloads the chosen audio-only stream with one plain GET and no Range
// header, exactly like LocalStreamProxy, and checks the byte count.
// A fresh manifest is used per mode: android URLs may refuse a second
// download from the same manifest. Exit code 1 if any normal-mode run with
// the app's configuration (first --clients entry, streamRequireWatchPage)
// gets no full-length audio-only stream (the app never plays muxed video, so
// such a track would fall through to the slower tiers or fail). The itag 18
// column is the muxed size, for comparison only.
//
// Pure Dart: must not import Flutter.

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:senritsu/data/services/player_route.dart';
import 'package:senritsu/data/services/stream_selection.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

const _defaultVideos = <(String, String)>[
  ('dQw4w9WgXcQ', 'music video, EN'),
  ('kJQP7kiw5Fk', 'music video, ES'),
  ('QkF3oxziUI4', 'official audio, 8min'),
  ('m9SMT5ipbxk', 'Topic, JA'),
  ('BSTsnWoslP4', 'Topic, EN, 6min'),
  ('_BJpBN9ZReQ', 'Topic, ID'),
];

final _clients = <String, YoutubeApiClient>{
  'android': YoutubeApiClient.android,
  'androidSdkless': YoutubeApiClient.androidSdkless,
  'androidVr': YoutubeApiClient.androidVr,
  'androidMusic': YoutubeApiClient.androidMusic,
  'ios': YoutubeApiClient.ios,
  'safari': YoutubeApiClient.safari,
  'tv': YoutubeApiClient.tv,
  'mweb': YoutubeApiClient.mweb,
  'mediaConnect': YoutubeApiClient.mediaConnect,
};

class _Pick {
  final String label;
  final StreamInfo? stream;
  final String probes;
  final String download;
  final bool full;
  final int? bytes;
  const _Pick(this.label, this.stream, this.probes, this.download,
      {this.full = false, this.bytes});

  bool get audioOnly => stream is AudioOnlyStreamInfo;
}

Future<void> main(List<String> args) async {
  String? arg(String name) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  final verbose = args.contains('--verbose');
  final download = !args.contains('--no-download');
  final clientNames = (arg('--clients') ?? 'android').split(',');
  final wpArg = arg('--watch-page') ?? 'both';
  final watchPages = switch (wpArg) {
    'true' => [true],
    'false' => [false],
    _ => [true, false],
  };
  final ids = arg('--ids')?.split(',').map((e) => (e, '')).toList() ??
      _defaultVideos;

  final yt = YoutubeExplode();
  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 12),
  ));
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 12);

  final rows = <List<String>>[];
  var failures = 0;
  var appRuns = 0;
  var audioOnlyRuns = 0;
  var saverAudioOnlyRuns = 0;

  // Primary tier: VISIONOS audio-only over the same IPv6-first / IPv4 routes
  // as the app (up to 12 questions), downloaded with `Range: bytes=0-`.
  const maxVisionOsQuestions = 12;
  final routes = defaultPlayerRoutes();
  PlayerRoute? preferredRoute;
  final visionRows = <List<String>>[];
  var visionFull = 0;
  String? visitorData;
  for (final (id, _) in ids) {
    final cells = <String>[id, '', ''];
    final idCounts = <int>[];
    final routeNames = <String>[];
    for (final lowQuality in [false, true]) {
      final usableRoutes = List<PlayerRoute>.of(routes);
      var routeIdx = preferredRoute != null
          ? usableRoutes.indexOf(preferredRoute)
          : 0;
      if (routeIdx < 0) routeIdx = 0;
      final refusedIds = <String>{};
      String? activeId;
      var addressRefusedStreak = 0;
      var questions = 0;
      Map<String, dynamic>? chosen;
      String? deliveredRoute;
      String? failureText;

      for (var q = 1; q <= maxVisionOsQuestions; q++) {
        if (usableRoutes.isEmpty) break;
        routeIdx = routeIdx % usableRoutes.length;
        final route = usableRoutes[routeIdx];
        if (activeId == null &&
            visitorData != null &&
            visitorData.isNotEmpty &&
            !refusedIds.contains(visitorData)) {
          activeId = visitorData;
        }
        final candidateId = activeId;
        questions++;
        try {
          final res = await probeVisionOsAttempt(
            route.dio,
            id,
            probeDio: dio,
            visitorData: candidateId,
            lowQuality: lowQuality,
            probeAllCandidates: q == maxVisionOsQuestions,
          );
          final usedId = res.visitorData ?? candidateId;
          if (res.outcome == VisionOsOutcome.ok) {
            preferredRoute = route;
            deliveredRoute = route.name;
            if (usedId != null && usedId.isNotEmpty) {
              visitorData = usedId;
            }
            chosen = res.format;
            break;
          }
          if (res.outcome == VisionOsOutcome.addressRefused) {
            route.renew();
            addressRefusedStreak++;
            if (addressRefusedStreak % 3 == 0) {
              if (usedId != null && usedId.isNotEmpty) refusedIds.add(usedId);
              activeId = null;
            } else if (usedId != null && usedId.isNotEmpty) {
              activeId = usedId;
            }
            if (usableRoutes.length > 1) {
              routeIdx = (routeIdx + 1) % usableRoutes.length;
            }
            failureText = 'address (${res.detail})';
            continue;
          }
          if (res.outcome == VisionOsOutcome.refused) {
            addressRefusedStreak = 0;
            if (usedId != null && usedId.isNotEmpty) refusedIds.add(usedId);
            activeId = null;
            failureText = res.detail;
            continue;
          }
          failureText = 'unavailable (${res.detail})';
          break;
        } on StreamProbeNetworkException catch (e) {
          failureText = _short(e.cause.toString());
          break;
        } catch (e) {
          if (isNetworkError(e)) {
            usableRoutes.removeAt(routeIdx);
            failureText = '${route.name} unreachable';
            continue;
          }
          failureText = _short(e.toString());
          break;
        }
      }
      idCounts.add(questions);
      routeNames.add(deliveredRoute ?? '-');
      if (chosen == null) {
        cells.add(_short(failureText ?? 'failed'));
        continue;
      }
      final declared = int.parse(chosen['contentLength'].toString());
      final label = '${chosen['itag']} '
          '${((chosen['bitrate'] as num) / 1000).round()}k ${_mb(declared)}';
      if (!download) {
        cells.add('$label probe ok');
        if (!lowQuality) visionFull++;
        continue;
      }
      final dl = await _plainGet(
        http,
        Uri.parse(chosen['url'] as String),
        const {'User-Agent': visionOsUserAgent},
        range: 'bytes=0-',
      );
      final ok = dl.bytes == declared && dl.error == null;
      if (ok && !lowQuality) visionFull++;
      cells.add('$label ${ok ? 'FULL' : 'FAIL'} ${dl.status} '
          '${_secs(dl.elapsed)}s');
    }
    cells[1] = routeNames[0] == routeNames[1]
        ? routeNames[0]
        : '${routeNames[0]}/${routeNames[1]}';
    cells[2] = '${idCounts[0]}/${idCounts[1]}';
    visionRows.add(cells);
  }
  stdout.writeln('\nVISIONOS (tier 0):');
  _printTable(['video', 'route', 'tries', 'normal', 'saver'], visionRows);
  stdout.writeln('full-length audio-only, normal quality: '
      '$visionFull/${ids.length}\n');
  if (args.contains('--visionos-only')) {
    for (final r in routes) {
      r.close();
    }
    dio.close(force: true);
    http.close(force: true);
    yt.close();
    exit(visionFull == ids.length ? 0 : 1);
  }

  for (final clientName in clientNames) {
    final client = _clients[clientName];
    if (client == null) {
      stderr.writeln('Unknown client "$clientName". Known: ${_clients.keys}');
      exit(2);
    }
    final ua = clientUserAgent(client);
    final hdrs = <String, String>{'User-Agent': ?ua};

    for (final (id, label) in ids) {
      Duration? duration;
      try {
        duration = (await yt.videos.get(id)).duration;
      } catch (_) {}
      final title = label.isEmpty ? id : '$id ($label)';

      for (final wp in watchPages) {
        final picks = <bool, _Pick>{};
        String listing = '';
        int? muxed18;
        String manifestSecs = '';

        for (final lowQuality in [false, true]) {
          final sw = Stopwatch()..start();
          StreamManifest manifest;
          try {
            manifest = await yt.videos.streamsClient.getManifest(
              id,
              ytClients: [client],
              requireWatchPage: wp,
            );
          } catch (e) {
            picks[lowQuality] = _Pick('manifest error', null, '',
                _short(e.toString()));
            continue;
          }
          sw.stop();
          manifestSecs += '${lowQuality ? '/' : ''}${_secs(sw.elapsed)}';
          muxed18 ??= manifest.muxed
              .where((s) => s.tag == 18)
              .map((s) => s.size.totalBytes)
              .firstOrNull;
          if (listing.isEmpty) listing = _describe(manifest);

          final ordered =
              orderManifestCandidates(manifest, lowQuality: lowQuality);
          final probeLog = <String>[];
          StreamInfo? chosen;
          final probeSw = Stopwatch()..start();
          for (final s in ordered) {
            final r = await probeStreamFullness(dio, s.url.toString(), hdrs,
                knownLength: s.size.totalBytes);
            probeLog.add('${s.tag}:$r');
            if (r == 2) {
              chosen = s;
              break;
            }
          }
          probeLog.add('(${_secs(probeSw.elapsed)}s)');
          if (chosen == null) {
            picks[lowQuality] =
                _Pick('none passed', null, probeLog.join(' '), '-');
            continue;
          }
          if (!download) {
            picks[lowQuality] = _Pick(
              '${chosen.tag} ${chosen.container.name} '
                  '${(chosen.bitrate.bitsPerSecond / 1000).round()}k '
                  '${_mb(chosen.size.totalBytes)}',
              chosen,
              probeLog.join(' '),
              'skipped',
              full: true,
            );
            continue;
          }
          final dl = await _plainGet(http, chosen.url, hdrs);
          final declared = chosen.size.totalBytes;
          final ok = dl.status == 200 && dl.bytes == declared && dl.error == null;
          picks[lowQuality] = _Pick(
            '${chosen.tag} ${chosen.container.name} '
                '${(chosen.bitrate.bitsPerSecond / 1000).round()}k '
                '${_mb(declared)}',
            chosen,
            probeLog.join(' '),
            '${ok ? 'FULL' : 'FAIL'} ${dl.status} '
                '${_mb(dl.bytes)}/${_mb(declared)} ${_secs(dl.elapsed)}'
                '${dl.error != null ? ' ${_short(dl.error!)}' : ''}',
            full: ok,
            bytes: ok ? dl.bytes : null,
          );
        }

        if (verbose || wp == watchPages.first) {
          stdout.writeln('\n== $title  client=$clientName  '
              'requireWatchPage=$wp  duration=${duration ?? '?'}');
          stdout.writeln(listing.isEmpty ? '  (no manifest)' : listing);
        }

        final normal = picks[false]!;
        final saver = picks[true]!;
        if (clientName == clientNames.first && wp == streamRequireWatchPage) {
          appRuns++;
          if (!normal.full) failures++;
          if (normal.full && normal.audioOnly) audioOnlyRuns++;
          if (saver.full && saver.audioOnly) saverAudioOnlyRuns++;
        }
        String perMin(int? bytes) => bytes == null || duration == null
            ? '-'
            : (bytes / 1e6 / (duration.inSeconds / 60)).toStringAsFixed(2);
        rows.add([
          id,
          clientName,
          '$wp',
          manifestSecs,
          normal.label,
          normal.probes,
          normal.download,
          perMin(normal.bytes),
          saver.label,
          saver.probes,
          saver.download,
          perMin(saver.bytes),
          muxed18 == null ? '-' : _mb(muxed18),
        ]);
      }
    }
  }

  stdout.writeln('\n');
  _printTable([
    'video',
    'client',
    'watchPg',
    'manifest s',
    'normal pick',
    'probes',
    'normal GET',
    'MB/min',
    'saver pick',
    'probes',
    'saver GET',
    'MB/min',
    'itag18',
  ], rows);
  stdout.writeln('\nprobe codes: 2 = start+EOF ok, 1 = start only (capped), '
      '0 = unreachable. GET = one plain GET, no Range header.');
  stdout.writeln('app config (${clientNames.first}, '
      'requireWatchPage=$streamRequireWatchPage): $appRuns videos, '
      'full-length audio-only: normal $audioOnlyRuns, '
      'saver $saverAudioOnlyRuns; $failures with none in tier 1.');

  for (final r in routes) {
    r.close();
  }
  yt.close();
  dio.close(force: true);
  http.close(force: true);
  exit(failures == 0 ? 0 : 1);
}

String _describe(StreamManifest m) {
  final lines = <String>[];
  for (final s in m.audioOnly) {
    lines.add('  audio  itag ${s.tag.toString().padLeft(3)}  '
        '${s.container.name.padRight(4)}  ${s.audioCodec.padRight(10)}  '
        '${(s.bitrate.bitsPerSecond / 1000).round().toString().padLeft(4)} kbps  '
        '${_mb(s.size.totalBytes).padLeft(8)}'
        '${s.audioTrack != null ? '  track=${s.audioTrack!.displayName}${s.audioTrack!.audioIsDefault ? '*' : ''}' : ''}');
  }
  for (final s in m.muxed) {
    lines.add('  muxed  itag ${s.tag.toString().padLeft(3)}  '
        '${s.container.name.padRight(4)}  ${s.audioCodec}+${s.videoCodec}  '
        '${(s.bitrate.bitsPerSecond / 1000).round()} kbps  '
        '${_mb(s.size.totalBytes)}');
  }
  return lines.join('\n');
}

class _Download {
  final int status;
  final int bytes;
  final Duration elapsed;
  final String? error;
  const _Download(this.status, this.bytes, this.elapsed, this.error);
}

/// Same request shape as LocalStreamProxy._openUpstream.
Future<_Download> _plainGet(
  HttpClient http,
  Uri url,
  Map<String, String> headers, {
  String? range,
}) async {
  final sw = Stopwatch()..start();
  var bytes = 0;
  var status = 0;
  try {
    final req = await http.openUrl('GET', url);
    req.followRedirects = true;
    headers.forEach(req.headers.set);
    if (range != null) req.headers.set(HttpHeaders.rangeHeader, range);
    final res = await req.close();
    status = res.statusCode;
    await for (final chunk in res.timeout(const Duration(seconds: 30))) {
      bytes += chunk.length;
    }
    return _Download(status, bytes, sw.elapsed, null);
  } catch (e) {
    return _Download(status, bytes, sw.elapsed, e.toString());
  }
}

String _mb(int bytes) => '${(bytes / 1e6).toStringAsFixed(2)}MB';
String _secs(Duration d) => (d.inMilliseconds / 1000).toStringAsFixed(1);
String _short(String s) => s.split('\n').first.length > 60
    ? '${s.split('\n').first.substring(0, 60)}...'
    : s.split('\n').first;

void _printTable(List<String> header, List<List<String>> rows) {
  final widths = List<int>.generate(header.length, (i) {
    var w = header[i].length;
    for (final r in rows) {
      if (r[i].length > w) w = r[i].length;
    }
    return w;
  });
  String line(List<String> cells) =>
      '| ${[for (var i = 0; i < cells.length; i++) cells[i].padRight(widths[i])].join(' | ')} |';
  stdout.writeln(line(header));
  stdout.writeln('|${widths.map((w) => '-' * (w + 2)).join('|')}|');
  for (final r in rows) {
    stdout.writeln(line(r));
  }
}
