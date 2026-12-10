import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/data/models/track.dart';
import 'package:senritsu/data/services/innertube_service.dart';
import 'package:senritsu/data/services/spotify_service.dart';
import 'package:senritsu/data/storage/local_storage.dart';
import 'package:senritsu/state/library_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

Track _t(String id, {String title = 'Song'}) => Track(
      id: id,
      videoId: id,
      title: title,
      artist: 'Artist',
      duration: const Duration(seconds: 200),
      source: TrackSource.youtubeMusic,
    );

List<String> _keys(List<SearchHistoryEntry> h) => h.map((e) => e.key).toList();

Future<LibraryController> _controller() async {
  final lib = LibraryController(LocalStorage(), SpotifyService(), InnerTubeService());
  await Future<void>.delayed(const Duration(milliseconds: 10));
  return lib;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('queries are de-duplicated by trimmed, case-insensitive text', () {
    var h = <SearchHistoryEntry>[];
    h = pushSearchHistory(h, QueryHistoryEntry('YOASOBI'));
    h = pushSearchHistory(h, QueryHistoryEntry('lisa'));
    h = pushSearchHistory(h, QueryHistoryEntry('  yoasobi '));
    expect(_keys(h), ['q:yoasobi', 'q:lisa']);
    expect((h.first as QueryHistoryEntry).query, 'yoasobi');
  });

  test('tracks are newest first, one entry per id', () {
    var h = <SearchHistoryEntry>[];
    h = pushSearchHistory(h, TrackHistoryEntry(_t('a')));
    h = pushSearchHistory(h, TrackHistoryEntry(_t('b')));
    h = pushSearchHistory(h, TrackHistoryEntry(_t('a', title: 'Again')));
    expect(_keys(h), ['t:a', 't:b']);
    expect((h.first as TrackHistoryEntry).track.title, 'Again');
  });

  test('cap of 20 applies across both kinds', () {
    var h = <SearchHistoryEntry>[];
    for (var i = 0; i < 15; i++) {
      h = pushSearchHistory(h, QueryHistoryEntry('q$i'));
      h = pushSearchHistory(h, TrackHistoryEntry(_t('t$i')));
    }
    expect(h, hasLength(searchHistoryLimit));
    expect(h.first.key, 't:t14');
    expect(h.last.key, 'q:q5');
  });

  test('submitted query stays when nothing is played', () async {
    final lib = await _controller();
    await lib.recordSearchQuery('Yoasobi');
    await lib.recordSearchQuery('lisa');
    await lib.recordSearchQuery('yoasobi');
    expect(_keys(lib.state.searchHistory), ['q:yoasobi', 'q:lisa']);
  });

  test('playing a result adds the track and removes that query', () async {
    final lib = await _controller();
    await lib.recordSearchQuery('lisa');
    await lib.recordSearchQuery('Yoasobi');
    await lib.recordSearchPick(_t('a'), fromQuery: 'yoasobi');
    expect(_keys(lib.state.searchHistory), ['t:a', 'q:lisa']);

    await lib.recordSearchPick(_t('b'), fromQuery: 'nothing here');
    await lib.recordSearchPick(_t('a'));
    expect(_keys(lib.state.searchHistory), ['t:a', 't:b', 'q:lisa']);
  });

  test('remove one and clear, persisted', () async {
    final lib = await _controller();
    await lib.recordSearchQuery('lisa');
    await lib.recordSearchPick(_t('a'));
    await lib.recordSearchPick(_t('b'));
    await lib.removeSearchHistoryEntry('t:a');
    expect(_keys(lib.state.searchHistory), ['t:b', 'q:lisa']);
    expect(_keys(await LocalStorage().getSearchHistory()), ['t:b', 'q:lisa']);

    await lib.clearSearchHistory();
    expect(lib.state.searchHistory, isEmpty);
    expect(await LocalStorage().getSearchHistory(), isEmpty);
  });

  test('history is loaded with the library after a restart', () async {
    final first = await _controller();
    await first.recordSearchQuery('lisa');
    await first.recordSearchPick(_t('a', title: 'One'));
    final second = await _controller();
    expect(_keys(second.state.searchHistory), ['t:a', 'q:lisa']);
  });

  test('storage round-trips both kinds and skips malformed elements', () async {
    final storage = LocalStorage();
    expect(await storage.getSearchHistory(), isEmpty);
    await storage.saveSearchHistory([
      QueryHistoryEntry('lisa'),
      TrackHistoryEntry(_t('a', title: 'One')),
    ]);
    final loaded = await storage.getSearchHistory();
    expect(_keys(loaded), ['q:lisa', 't:a']);
    final track = (loaded[1] as TrackHistoryEntry).track;
    expect(track.title, 'One');
    expect(track.duration, const Duration(seconds: 200));

    SharedPreferences.setMockInitialValues({
      'search_history': jsonEncode([
        {'q': 'ok'},
        {'q': '   '},
        {'x': 1},
        'junk',
        {'t': 'not a track'},
        {'t': {'id': 5}},
        {'t': _t('b').toJson()},
      ]),
    });
    expect(_keys(await LocalStorage().getSearchHistory()), ['q:ok', 't:b']);
  });
}
