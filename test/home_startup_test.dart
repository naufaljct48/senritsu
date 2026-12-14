import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/data/models/track.dart';
import 'package:senritsu/data/services/innertube_service.dart';
import 'package:senritsu/state/home_feed_controller.dart';
import 'package:senritsu/state/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Feed extends InnerTubeService {
  final search = Completer<List<Track>>();
  bool fail = false;

  @override
  Future<List<HomeShelf>> fetchYtMusicHomeShelves() async {
    if (fail) throw StateError('offline');
    return [];
  }

  @override
  Future<List<Track>> searchSongs(String query, {int limit = 18}) =>
      search.future;
}

void main() {
  testWidgets('Home stops loading after a stalled search or a failed refresh', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final feed = _Feed();
    final container = ProviderContainer(
      overrides: [innerTubeServiceProvider.overrideWithValue(feed)],
    );
    addTearDown(feed.dispose);
    addTearDown(container.dispose);
    HomeFeedState home() => container.read(homeFeedControllerProvider);
    expect(home().isLoading, isTrue);
    await tester.pump();
    await tester.pump(const Duration(seconds: 13));
    expect(home().isLoading, isFalse);
    expect(home().shelves, isEmpty);
    feed.fail = true;
    await container.read(homeFeedControllerProvider.notifier).refresh();
    expect(home().isLoading, isFalse);
  });
}
