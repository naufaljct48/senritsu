import 'dart:io';

import 'package:dio/dio.dart';
import '../../core/constants/app_constants.dart';

class AppUpdate {
  final String version;
  final String notes;
  final String url;

  const AppUpdate({
    required this.version,
    required this.notes,
    required this.url,
  });
}

String _stripVersion(String v) {
  var s = v.trim();
  if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
  final cut = s.indexOf(RegExp(r'[+-]'));
  return cut >= 0 ? s.substring(0, cut) : s;
}

/// Numeric dotted compare: negative if [a] < [b], 0 if equal, positive if newer.
int compareVersions(String a, String b) {
  final pa = _stripVersion(a).split('.');
  final pb = _stripVersion(b).split('.');
  final len = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < len; i++) {
    final x = i < pa.length ? int.tryParse(pa[i]) ?? 0 : 0;
    final y = i < pb.length ? int.tryParse(pb[i]) ?? 0 : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// Parses GitHub's `releases/latest` JSON; null unless it is newer than
/// [currentVersion]. A release with no installable file for the platform yet
/// (no `.apk` asset on Android, no assets at all elsewhere) is ignored.
AppUpdate? parseLatestRelease(
  dynamic json, {
  required String currentVersion,
  required bool isAndroid,
}) {
  if (json is! Map) return null;
  final tag = json['tag_name'];
  if (tag is! String || tag.trim().isEmpty) return null;
  if (compareVersions(tag, currentVersion) <= 0) return null;

  String? url;
  final assets = json['assets'];
  if (assets is! List || assets.isEmpty) return null;
  if (isAndroid) {
    for (final a in assets) {
      if (a is Map &&
          a['name'] is String &&
          (a['name'] as String).toLowerCase().endsWith('.apk') &&
          a['browser_download_url'] is String) {
        url = a['browser_download_url'] as String;
        break;
      }
    }
  } else if (json['html_url'] is String) {
    url = json['html_url'] as String;
  }
  if (url == null || url.isEmpty) return null;

  final body = json['body'];
  var version = tag.trim();
  if (version.startsWith('v') || version.startsWith('V')) {
    version = version.substring(1);
  }
  return AppUpdate(
    version: version,
    notes: body is String ? body : '',
    url: url,
  );
}

/// Null when no newer release exists (or none is published yet); throws on
/// other network/HTTP failures.
Future<AppUpdate?> fetchAppUpdate({Dio? dio}) async {
  final client = dio ??
      Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
        ),
      );
  try {
    final res = await client.get<dynamic>(
      'https://api.github.com/repos/${AppConstants.githubRepo}/releases/latest',
      options: Options(
        headers: {'Accept': 'application/vnd.github+json'},
      ),
    );
    return parseLatestRelease(
      res.data,
      currentVersion: AppConstants.appVersion,
      isAndroid: Platform.isAndroid,
    );
  } on DioException catch (e) {
    if (e.response?.statusCode == 404) return null;
    rethrow;
  }
}
