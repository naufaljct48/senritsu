import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/data/services/update_service.dart';

void main() {
  group('compareVersions', () {
    test('numeric, not lexical', () {
      expect(compareVersions('0.1.10', '0.1.9'), greaterThan(0));
      expect(compareVersions('v0.2.0', '0.1.9'), greaterThan(0));
      expect(compareVersions('0.1.9', '0.1.10'), lessThan(0));
    });

    test('build/pre-release suffix and missing parts', () {
      expect(compareVersions('0.1.9+10', '0.1.9'), 0);
      expect(compareVersions('1.2', '1.2.0'), 0);
    });

    test('garbage does not throw', () {
      expect(() => compareVersions('', 'abc'), returnsNormally);
      expect(() => compareVersions('v.x..', '1.-2'), returnsNormally);
      expect(compareVersions('abc', '0'), 0);
    });
  });

  group('parseLatestRelease', () {
    Map<String, dynamic> release(String tag, {bool apk = true}) => {
          'tag_name': tag,
          'html_url': 'https://github.com/o/r/releases/tag/$tag',
          'body': 'Fixes',
          'assets': [
            {
              'name': 'checksums.txt',
              'browser_download_url': 'https://x/checksums.txt',
            },
            if (apk)
              {
                'name': 'Senritsu-$tag.APK',
                'browser_download_url': 'https://x/app.apk',
              },
          ],
        };

    test('newer tag with apk: apk on Android, html_url elsewhere', () {
      final android = parseLatestRelease(release('v0.2.0'),
          currentVersion: '0.1.9', isAndroid: true);
      expect(android?.version, '0.2.0');
      expect(android?.url, 'https://x/app.apk');
      expect(android?.notes, 'Fixes');

      final ios = parseLatestRelease(release('v0.2.0'),
          currentVersion: '0.1.9', isAndroid: false);
      expect(ios?.url, 'https://github.com/o/r/releases/tag/v0.2.0');
    });

    test('no apk asset on Android returns null', () {
      expect(
          parseLatestRelease(release('v0.2.0', apk: false),
              currentVersion: '0.1.9', isAndroid: true),
          isNull);
    });

    test('non-Android needs at least one asset', () {
      final any = parseLatestRelease(release('v0.2.0', apk: false),
          currentVersion: '0.1.9', isAndroid: false);
      expect(any?.url, 'https://github.com/o/r/releases/tag/v0.2.0');

      final empty = release('v0.2.0')..['assets'] = <dynamic>[];
      expect(
          parseLatestRelease(empty, currentVersion: '0.1.9', isAndroid: false),
          isNull);

      final missing = release('v0.2.0')..remove('assets');
      expect(
          parseLatestRelease(missing,
              currentVersion: '0.1.9', isAndroid: false),
          isNull);
    });

    test('same or older tag returns null', () {
      expect(
          parseLatestRelease(release('v0.1.9'),
              currentVersion: '0.1.9', isAndroid: true),
          isNull);
      expect(
          parseLatestRelease(release('v0.1.8'),
              currentVersion: '0.1.9', isAndroid: true),
          isNull);
    });

    test('malformed json returns null', () {
      expect(
          parseLatestRelease('nope', currentVersion: '0.1.9', isAndroid: true),
          isNull);
      expect(
          parseLatestRelease(<String, dynamic>{'html_url': 'https://x'},
              currentVersion: '0.1.9', isAndroid: false),
          isNull);
    });
  });
}
