import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/core/app_log.dart';
import 'package:senritsu/core/constants/app_constants.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('senritsu_app_log_test');
  });

  tearDown(() async {
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
  });

  test('ring buffer keeps newest 800 entries oldest-first and single-line', () {
    var tick = DateTime(2026, 12, 10, 11, 0, 0);
    final log = AppLog(
      now: () {
        final current = tick;
        tick = tick.add(const Duration(milliseconds: 1));
        return current;
      },
    );
    addTearDown(log.dispose);

    var notifications = 0;
    log.listenable.addListener(() => notifications++);

    for (var i = 0; i < 850; i++) {
      log.log('player', 'event $i\nline2');
    }

    expect(log.length, AppLog.defaultMaxEntries);
    expect(log.length, 800);
    expect(notifications, 850);
    expect(log.entryAt(0).message, 'event 50 line2');
    expect(log.entryAt(799).message, 'event 849 line2');
    expect(log.entries.first.message, 'event 50 line2');
    expect(log.entries.last.message, 'event 849 line2');
    expect(log.entryAt(0).format().contains('\n'), isFalse);
  });

  test('batches file writes and reloads tail into a fresh instance', () async {
    final file = File('${tmp.path}${Platform.pathSeparator}${AppLog.fileName}');
    final first = AppLog(
      directoryProvider: () async => tmp,
      flushInterval: const Duration(milliseconds: 80),
      now: () => DateTime(2026, 12, 10, 11, 20, 5, 123),
    );
    addTearDown(first.dispose);

    await first.init();
    first.log('app', 'start');
    first.log('player', 'load #1');

    // Buffered until the batch timer elapses.
    expect(file.existsSync(), isFalse);

    await Future<void>.delayed(const Duration(milliseconds: 160));
    await first.flush();
    expect(file.existsSync(), isTrue);

    final second = AppLog(directoryProvider: () async => tmp);
    addTearDown(second.dispose);
    await second.init();

    expect(second.length, 2);
    expect(second.entryAt(0).tag, 'app');
    expect(second.entryAt(0).message, 'start');
    expect(second.entryAt(0).timestamp, DateTime(2026, 12, 10, 11, 20, 5, 123));
    expect(second.entryAt(1).tag, 'player');
    expect(second.entryAt(1).message, 'load #1');
  });

  test('rewrites persisted file to stay bounded past maxFileBytes', () async {
    final file = File('${tmp.path}${Platform.pathSeparator}${AppLog.fileName}');
    final log = AppLog(
      directoryProvider: () async => tmp,
      maxEntries: 50,
      maxFileBytes: 512,
      flushInterval: const Duration(seconds: 30),
      now: () => DateTime(2026, 12, 10, 11, 20, 5, 1),
    );
    addTearDown(log.dispose);

    await log.init();
    for (var i = 0; i < 20; i++) {
      log.log('proxy', 'req #$i ${'x' * 40}');
      await log.flush();
    }

    expect(await file.length(), lessThanOrEqualTo(512));

    final reloaded = AppLog(
      directoryProvider: () async => tmp,
      maxEntries: 50,
      maxFileBytes: 512,
    );
    addTearDown(reloaded.dispose);
    await reloaded.init();
    expect(reloaded.length, greaterThan(0));
    expect(reloaded.entries.last.message, startsWith('req #19 '));
  });

  test('keeps working in memory when storage directory fails', () async {
    final log = AppLog(
      directoryProvider: () async => throw const FileSystemException('denied'),
      flushInterval: const Duration(milliseconds: 20),
    );
    addTearDown(log.dispose);

    await log.init();
    log.log('audio', 'still buffered');
    await log.flush();

    expect(log.length, 1);
    expect(log.entryAt(0).message, 'still buffered');
  });

  test('exportText includes header fields and entries oldest-first', () {
    var step = 0;
    final log = AppLog(
      now: () => DateTime(2026, 12, 10, 12, 34, 56, step++),
    );
    addTearDown(log.dispose);

    log.log('app', 'first');
    log.log('player', 'second');

    final text = log.exportText();
    final lines = text.trimRight().split('\n');
    expect(lines[0], '${AppConstants.appName} v${AppConstants.appVersion}');
    expect(lines[1], startsWith('Platform: ${Platform.operatingSystem} '));
    expect(lines[1], contains(Platform.operatingSystemVersion.replaceAll(RegExp(r'[\r\n]+'), ' ').trimRight()));
    expect(lines[2], 'Exported: 2026-12-10 12:34:56.002');
    expect(lines[3], 'Entries: 2');
    expect(lines[4], '---');
    expect(lines[5], '2026-12-10 12:34:56.000 [app] first');
    expect(lines[6], '2026-12-10 12:34:56.001 [player] second');
  });

  test('clear empties memory and deletes the persisted file', () async {
    final file = File('${tmp.path}${Platform.pathSeparator}${AppLog.fileName}');
    final log = AppLog(directoryProvider: () async => tmp);
    addTearDown(log.dispose);

    await log.init();
    log.log('player', 'something');
    await log.flush();
    expect(file.existsSync(), isTrue);

    await log.clear();
    expect(log.length, 0);
    expect(file.existsSync(), isFalse);

    final reloaded = AppLog(directoryProvider: () async => tmp);
    addTearDown(reloaded.dispose);
    await reloaded.init();
    expect(reloaded.length, 0);
  });

  test('describeStreamUri omits query strings and signatures', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000, isUtc: true);
    final expire = 1700000000 + 90 * 60;
    final uri = Uri.parse(
      'https://rr3---sn-ab5sznlk.googlevideo.com/videoplayback'
      '?expire=$expire&ei=secretEi&ip=203.0.113.10&itag=140'
      '&mime=audio%2Fmp4&clen=3456789&sig=TOP_SECRET_SIG&lsig=SECRET_LSIG&pot=SECRET_POT',
    );

    final desc = describeStreamUri(uri, now: now);
    expect(
      desc,
      'host=rr3---sn-ab5sznlk.googlevideo.com itag=140 mime=audio/mp4 '
      'clen=3456789 expire=present(90m)',
    );
    expect(desc, isNot(contains('?')));
    expect(desc, isNot(contains('&')));
    expect(desc, isNot(contains('TOP_SECRET_SIG')));
    expect(desc, isNot(contains('SECRET_LSIG')));
    expect(desc, isNot(contains('SECRET_POT')));
    expect(desc, isNot(contains('secretEi')));
    expect(desc, isNot(contains('203.0.113.10')));

    final noExpire = describeStreamUri(
      Uri.parse('https://audio.example.com/stream?itag=251&mime=audio%2Fwebm'),
      now: now,
    );
    expect(
      noExpire,
      'host=audio.example.com itag=251 mime=audio/webm clen=- expire=absent',
    );

    expect(
      describeLoopbackUrl('http://127.0.0.1:54321/stream/s7'),
      'port=54321 key=s7',
    );
  });

  test('sanitizeLogError strips URL query strings and secrets', () {
    const raw =
        'Failed to open https://rr1---sn-test.googlevideo.com/videoplayback'
        '?itag=140&expire=1700009999&sig=SECRET_VALUE&pot=TOKEN_123 (status 403)\n'
        'Authorization: SAPISIDHASH 123_abcdef sp_dc=COOKIE_VAL';

    final clean = sanitizeLogError(raw);
    expect(clean.contains('\n'), isFalse);
    expect(clean, contains('https://rr1---sn-test.googlevideo.com/videoplayback?<redacted>'));
    expect(clean, contains('(status 403)'));
    expect(clean, isNot(contains('SECRET_VALUE')));
    expect(clean, isNot(contains('TOKEN_123')));
    expect(clean, isNot(contains('1700009999')));
    expect(clean, isNot(contains('123_abcdef')));
    expect(clean, isNot(contains('COOKIE_VAL')));
  });
}
