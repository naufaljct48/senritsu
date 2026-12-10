import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/data/models/track.dart';
import 'package:senritsu/data/storage/local_storage.dart';
import 'package:senritsu/state/download_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

Track _yt(String id, {String title = 'Song'}) => Track(
      id: id,
      videoId: id,
      title: title,
      artist: 'Artist',
      duration: const Duration(seconds: 200),
      source: TrackSource.youtubeMusic,
    );

void main() {
  test('addDownloadedTrack puts newest first, one entry per video id', () {
    var index = <Track>[];
    index = addDownloadedTrack(index, _yt('a'));
    index = addDownloadedTrack(index, _yt('b'));
    index = addDownloadedTrack(index, _yt('a', title: 'Again'));
    expect(index.map((t) => t.videoId), ['a', 'b']);
    expect(index.first.title, 'Again');
  });

  test('reconcile drops entries whose file is gone', () {
    final r = reconcileDownloads(
      index: [_yt('a'), _yt('gone')],
      fileKeys: {'a'},
      library: const [],
    );
    expect(r.persisted.map((t) => t.videoId), ['a']);
    expect(r.visible.map((t) => t.videoId), ['a']);
  });

  test('reconcile backfills orphans from the library, incl. Spotify matches',
      () {
    const spotify = Track(
      id: 'sp1',
      title: 'Spotify Song',
      artist: 'X',
      duration: Duration(seconds: 180),
      source: TrackSource.spotify,
    );
    final r = reconcileDownloads(
      index: [_yt('a')],
      fileKeys: {'a', 'yt1', 'vidSp'},
      library: [_yt('yt1', title: 'Liked'), spotify],
      matches: {'sp1': 'vidSp'},
    );
    expect(r.persisted.map((t) => t.videoId), ['a', 'yt1', 'vidSp']);
    final sp = r.persisted.last;
    expect(sp.id, 'sp1');
    expect(sp.title, 'Spotify Song');
    expect(r.visible.length, 3);
  });

  test('unknown orphan becomes a placeholder that is not persisted', () {
    final r = reconcileDownloads(
      index: const [],
      fileKeys: {'zzz'},
      library: [_yt('other')],
    );
    expect(r.persisted, isEmpty);
    expect(r.visible, hasLength(1));
    final p = r.visible.single;
    expect(p.id, 'zzz');
    expect(p.videoId, 'zzz');
    expect(p.title, 'Unknown track');
    expect(p.artist, 'zzz');
    expect(p.duration, Duration.zero);
    expect(p.source, TrackSource.youtubeMusic);
  });

  test('downloaded tracks survive a storage round-trip', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = LocalStorage();
    expect(await storage.getDownloadedTracks(), isEmpty);
    await storage.saveDownloadedTracks([_yt('a', title: 'One'), _yt('b')]);
    final loaded = await storage.getDownloadedTracks();
    expect(loaded.map((t) => t.videoId), ['a', 'b']);
    expect(loaded.first.title, 'One');
    expect(loaded.first.duration, const Duration(seconds: 200));
  });
}
