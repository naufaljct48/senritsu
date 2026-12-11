import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/data/services/romanizer_service.dart';
import 'package:senritsu/features/player/fluid_background.dart';

void main() {
  group('RomanizerService isolate dictionary load', () {
    test('romanizes Kanji text the same as the synchronous parser did', () async {
      final svc = RomanizerService();
      await svc.ensureLoaded();
      expect(svc.isDictionaryLoaded, isTrue);
      // Expected values captured from the pre-isolate implementation.
      const expected = {
        '怪物': 'Kaibutsu',
        '夜に駆ける': 'Yoru ni kakeru',
        '群青': 'Gunjō',
        '時々 君を思い出す': 'Tokidoki kimi o omoidasu',
        '私は東京へ行きます': 'Watashi wa tōkyō e iki masu',
        '残酷な天使のテーゼ': 'Zankoku na tenshi no tēze',
        '千本桜 (Senbonzakura)': 'Sen moto sakura (Senbonzakura)',
        '未来へ向かって走れ！': 'Mirai e muka te hashire!',
        '心臓を捧げよ': 'Shinzō o sasage yo',
        '空の青さを知る人よ': 'Sora no aosa o shiru hito yo',
      };
      expected.forEach((input, output) {
        expect(svc.romanizeSync(input), output, reason: input);
      });
    });

    test('returns null for Kanji before the dictionary is loaded', () {
      final svc = RomanizerService();
      expect(svc.romanizeSync('怪物'), isNull);
      expect(svc.romanizeSync('사랑해'), 'Saranghae');
    });

    test('memory cache is capped and evicts oldest entries first', () {
      final svc = RomanizerService();
      const cap = RomanizerService.memCacheMaxEntries;
      String hangul(int i) =>
          String.fromCharCodes([0xAC00 + i ~/ 100, 0xAC00 + i % 100]);
      for (int i = 0; i < cap + 50; i++) {
        expect(svc.romanizeSync(hangul(i)), isNotNull);
      }
      expect(svc.memCacheLength, cap);
      // Re-romanizing an evicted entry still works and keeps the cap.
      expect(svc.romanizeSync(hangul(0)), isNotNull);
      expect(svc.memCacheLength, cap);
    });
  });

  group('FluidBackground frame scheduling', () {
    const colors = [
      Color(0xFF223344),
      Color(0xFF334455),
      Color(0xFF445566),
      Color(0xFF141620),
    ];

    Widget host({required bool animate, bool tickerEnabled = true}) =>
        MaterialApp(
          home: TickerMode(
            enabled: tickerEnabled,
            child: FluidBackground(colors: colors, animate: animate),
          ),
        );

    testWidgets('schedules no frames when not animating and converged',
        (tester) async {
      await tester.pumpWidget(host(animate: false));
      await tester.pumpAndSettle();
      await tester.binding.delayed(const Duration(milliseconds: 500));
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('ambient motion requests frames only while animating',
        (tester) async {
      await tester.pumpWidget(host(animate: true));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      // Between paints nothing is scheduled (a vsync Ticker would be).
      await tester.binding.delayed(const Duration(milliseconds: 10));
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.binding.delayed(const Duration(milliseconds: 60));
      expect(tester.binding.hasScheduledFrame, isTrue);

      await tester.pumpWidget(host(animate: false));
      await tester.pumpAndSettle();
      await tester.binding.delayed(const Duration(milliseconds: 500));
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('disabled TickerMode stops ambient motion', (tester) async {
      await tester.pumpWidget(host(animate: true, tickerEnabled: false));
      await tester.pumpAndSettle();
      await tester.binding.delayed(const Duration(milliseconds: 500));
      expect(tester.binding.hasScheduledFrame, isFalse);

      await tester.pumpWidget(host(animate: true));
      await tester.pump();
      await tester.binding.delayed(const Duration(milliseconds: 70));
      expect(tester.binding.hasScheduledFrame, isTrue);
    });
  });
}
