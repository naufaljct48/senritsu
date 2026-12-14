import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import '../core/app_log.dart';
import '../data/models/track.dart';
import '../data/services/innertube_service.dart';
import '../data/services/radio_queue.dart';
import 'library_controller.dart';
import 'providers.dart';

class HomeFeedState {
  final List<HomeShelf> shelves;
  final bool isLoading;

  const HomeFeedState({
    this.shelves = const [],
    this.isLoading = false,
  });

  HomeFeedState copyWith({
    List<HomeShelf>? shelves,
    bool? isLoading,
  }) {
    return HomeFeedState(
      shelves: shelves ?? this.shelves,
      isLoading: isLoading ?? this.isLoading,
    );
  }
}

/// Builds a live algorithmic Home feed driven by:
/// 1. User's listening history & liked tracks -> YT Music Radio (`RDAMVM<videoId>`)
/// 2. Live YouTube Music Home (`FEmusic_home`) Quick Picks & Discover shelves
class HomeFeedController extends StateNotifier<HomeFeedState> {
  final Ref _ref;
  final InnerTubeService _innerTube;
  int _refreshGen = 0;
  bool _isRefreshing = false;
  String? _seededVideoId;

  HomeFeedController(this._ref, this._innerTube)
      : super(const HomeFeedState(isLoading: true)) {
    _ref.listen<bool>(
      libraryControllerProvider.select((s) => s.isHydrated),
      (prev, hydrated) {
        if (prev != true && hydrated) {
          unawaited(_fillSeedShelfAfterHydration());
        }
      },
    );
    unawaited(refresh());
  }

  ({Track track, String videoId})? _pickSeed(LibraryState lib) {
    for (final t in [...lib.recentTracks, ...lib.likedTracks]) {
      final vid = lib.videoIdFor(t);
      if (vid != null && vid.isNotEmpty) return (track: t, videoId: vid);
    }
    return null;
  }

  Future<HomeShelf?> _buildSeedShelf(Track seed, String videoId) async {
    final rawRelated = await _innerTube
        .fetchRelatedTracks(videoId, limit: 25)
        .timeout(const Duration(seconds: 12), onTimeout: () => <Track>[]);
    final related = filterRadioCandidates(
      rawRelated,
      existing: [seed],
      seed: seed,
    ).take(12).toList();
    if (related.isEmpty) return null;
    return HomeShelf(
      title: 'Similar to "${seed.title}"',
      subtitle: 'BASED ON YOUR LISTENING',
      tracks: related,
    );
  }

  Future<void> _fillSeedShelfAfterHydration() async {
    if (_seededVideoId != null || _isRefreshing) return;
    final seed = _pickSeed(_ref.read(libraryControllerProvider));
    if (seed == null) return;
    final gen = _refreshGen;
    _seededVideoId = seed.videoId;
    try {
      final shelf = await _buildSeedShelf(seed.track, seed.videoId);
      if (!mounted || gen != _refreshGen || shelf == null) return;
      state = state.copyWith(shelves: [shelf, ...state.shelves]);
    } catch (e) {
      logEvent('home', 'related failed: ${e.runtimeType}');
    }
  }

  Future<void> refresh() async {
    final gen = ++_refreshGen;
    _isRefreshing = true;
    _seededVideoId = null;
    state = state.copyWith(isLoading: true);
    try {
      final shelves = <HomeShelf>[];

      // 1. Personalized shelf seeded from the user's most recent or liked track
      final initialSeed = _pickSeed(_ref.read(libraryControllerProvider));
      if (initialSeed != null) {
        _seededVideoId = initialSeed.videoId;
        final shelf =
            await _buildSeedShelf(initialSeed.track, initialSeed.videoId);
        if (!mounted || gen != _refreshGen) return;
        if (shelf != null) shelves.add(shelf);
      }

      // 2. Live YouTube Music algorithmic Home feed
      final ytmShelves = await _innerTube
          .fetchYtMusicHomeShelves()
          .timeout(const Duration(seconds: 12), onTimeout: () => <HomeShelf>[]);
      if (!mounted || gen != _refreshGen) return;
      shelves.addAll(ytmShelves);

      // Re-check if LibraryController finished hydrating while Home shelves loaded.
      if (_seededVideoId == null) {
        final lateSeed = _pickSeed(_ref.read(libraryControllerProvider));
        if (lateSeed != null) {
          _seededVideoId = lateSeed.videoId;
          final shelf =
              await _buildSeedShelf(lateSeed.track, lateSeed.videoId);
          if (!mounted || gen != _refreshGen) return;
          if (shelf != null) shelves.insert(0, shelf);
        }
      }

      // 3. Fallback curated discovery if network returned empty shelves
      if (shelves.isEmpty) {
        final picks = await _innerTube
            .searchSongs('Japanese lo-fi chill anime ost', limit: 10)
            .timeout(const Duration(seconds: 12), onTimeout: () => <Track>[]);
        if (!mounted || gen != _refreshGen) return;
        if (picks.isNotEmpty) {
          shelves.add(
            HomeShelf(
              title: 'Quick Picks',
              subtitle: 'YOUTUBE MUSIC',
              tracks: picks,
            ),
          );
        }
      }

      state = HomeFeedState(shelves: shelves, isLoading: false);
    } catch (e) {
      logEvent('home', 'refresh failed: ${e.runtimeType}');
      if (mounted && gen == _refreshGen) {
        state = state.copyWith(isLoading: false);
      }
    } finally {
      if (gen == _refreshGen) _isRefreshing = false;
    }
  }
}

final homeFeedControllerProvider =
    StateNotifierProvider<HomeFeedController, HomeFeedState>((ref) {
  return HomeFeedController(ref, ref.read(innerTubeServiceProvider));
});
