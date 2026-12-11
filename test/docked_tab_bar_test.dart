import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/app.dart';
import 'package:senritsu/core/theme/app_theme.dart';
import 'package:senritsu/core/widgets/glass_card.dart';

void main() {
  final devices = <(String, Size, double, double)>[
    ('iPhone SE (no inset)', const Size(375, 667), 0, 0),
    ('iPhone 12 (home indicator)', const Size(390, 844), 34, 0),
    ('iPhone 12 (keyboard open)', const Size(390, 844), 34, 302),
    ('iPhone 15 Pro Max', const Size(430, 932), 34, 0),
    ('iPad portrait', const Size(768, 1024), 20, 0),
    ('Android 3-button nav', const Size(412, 915), 48, 0),
    ('iPhone 12 landscape', const Size(844, 390), 21, 0),
  ];

  for (final (label, size, bottomInset, keyboardInset) in devices) {
    testWidgets('DockedGlassTabBar stays flush to bottom edge on $label',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewPadding = FakeViewPadding(
        left: size.width > size.height ? 47 : 0,
        right: size.width > size.height ? 47 : 0,
        bottom: bottomInset,
      );
      tester.view.padding = FakeViewPadding(
        bottom: keyboardInset > 0 ? 0 : bottomInset,
      );
      tester.view.viewInsets = FakeViewPadding(bottom: keyboardInset);
      addTearDown(tester.view.reset);

      late double clearanceWithTrack;
      late double clearanceWithoutTrack;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: Builder(
            builder: (context) {
              clearanceWithTrack = senritsuBottomDockClearance(
                context,
                hasTrack: true,
              );
              clearanceWithoutTrack = senritsuBottomDockClearance(
                context,
                hasTrack: false,
              );
              return Scaffold(
                extendBody: true,
                extendBodyBehindAppBar: true,
                resizeToAvoidBottomInset: false,
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    const SizedBox.expand(),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: DockedGlassTabBar(
                        selectedIndex: 0,
                        onSelected: (_) {},
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();

      final rect = tester.getRect(find.byType(DockedGlassTabBar));
      expect(rect.left, 0.0);
      expect(rect.right, size.width);
      expect(rect.bottom, size.height);
      expect(
        rect.height,
        greaterThanOrEqualTo(
          senritsuTabBarTopPadding +
              senritsuTabBarContentHeight +
              bottomInset,
        ),
      );
      expect(clearanceWithoutTrack, greaterThan(rect.height));
      expect(
        clearanceWithTrack,
        closeTo(clearanceWithoutTrack + senritsuMiniPlayerSlotHeight, 0.01),
      );
    });
  }

  testWidgets('DockedGlassTabBar does not overflow under 2.0x text scaling',
      (tester) async {
    const size = Size(375, 667);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    late double carouselAt2x;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: Builder(
          builder: (context) {
            carouselAt2x = senritsuCarouselHeight(context);
            return Scaffold(
              extendBody: true,
              resizeToAvoidBottomInset: false,
              body: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: DockedGlassTabBar(
                      selectedIndex: 1,
                      onSelected: (_) {},
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.byType(DockedGlassTabBar)).bottom, size.height);
    expect(carouselAt2x, closeTo(132 + 58 * 1.35, 0.01));
  });
}
