import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/data/models/lyric_line.dart';
import 'package:senritsu/data/services/romanizer_service.dart';

// A blocked synchronous parser also blocks test timeouts. Run it separately
// so a regression fails the test instead of hanging the entire test runner.
Future<void> _probe(SendPort port) async {
  final service = RomanizerService();
  await service.ensureLoaded();
  final title = service.romanizeSync('髙の夜');
  final lyrics = await service.romanizeLyrics(
    const LyricsResult(
      synced: [LyricLine(timestamp: Duration.zero, text: '々夜に㐀')],
      provider: 'cache',
    ),
  );
  port.send([
    title,
    lyrics.synced.single.romanized,
    service.romanizeSync('髙'),
    RomanizerService().japaneseToRomaji('夜の夢'),
  ]);
}

void main() {
  test('restored titles and lyrics make progress on unknown kanji', () async {
    final results = ReceivePort();
    final isolate = await Isolate.spawn(
      _probe,
      results.sendPort,
      onError: results.sendPort,
    );
    try {
      expect(await results.first.timeout(const Duration(seconds: 5)), [
        '髙 no yoru',
        '々 yoru ni 㐀',
        null,
        '夜 no 夢',
      ]);
    } finally {
      isolate.kill(priority: Isolate.immediate);
      results.close();
    }
  });
}
