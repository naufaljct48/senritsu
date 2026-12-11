import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/core/theme/app_theme.dart';
import 'package:senritsu/core/widgets/glass_card.dart';
import 'package:senritsu/data/models/track.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('track options sheet shows its last option on an iPhone 12',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const track = Track(
      id: 't1',
      title: 'Sobakasu',
      artist: 'JUDY AND MARY',
      duration: Duration(minutes: 4),
      source: TrackSource.youtubeMusic,
      videoId: 'abc',
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.dark,
          home: Consumer(
            builder: (context, ref, _) => Scaffold(
              body: TextButton(
                onPressed: () => showTrackOptionsSheet(context, ref, track),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    // The download row needs the native audio handler, which a widget test
    // cannot create; its build error is expected and irrelevant here.
    tester.takeException();

    // The default sheet is capped at 9/16 of the screen and clipped the last
    // row: the row after "View Album" must still fit above the bottom edge.
    final viewAlbum = find.textContaining('View Album');
    expect(viewAlbum, findsOneWidget);
    final rowBottom = tester
        .getBottomLeft(find.ancestor(of: viewAlbum, matching: find.byType(ListTile)))
        .dy;
    expect(rowBottom + 56, lessThanOrEqualTo(844));
  });
}
