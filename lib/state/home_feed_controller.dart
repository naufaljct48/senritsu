import 'package:flutter_riverpod/flutter_riverpod.dart';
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

  HomeFeedController(this._ref, this._innerTube)
      : super(const HomeFeedState(isLoading: true)) {
    refresh();
  }

  Future<void> refresh() async {
    state = state.copyWith(isLoading: true);
    final shelves = <HomeShelf>[];
    final lib = _ref.read(libraryControllerProvider);

    // 1. Personalized shelf seeded from the user's most recent or liked track
    final seedCandidates = <Track>[
      ...lib.recentTracks.where((t) => t.videoId != null),
      ...lib.likedTracks.where((t) => t.videoId != null),
    ];

    if (seedCandidates.isNotEmpty) {
      final seed = seedCandidates.first;
      final rawRelated = await _innerTube.fetchRelatedTracks(
        seed.videoId!,
        limit: 25,
      );
      final related = filterRadioCandidates(
        rawRelated,
        existing: [seed],
        seed: seed,
      ).take(12).toList();
      if (related.isNotEmpty) {
        shelves.add(
          HomeShelf(
            title: 'Similar to "${seed.title}"',
            subtitle: 'BASED ON YOUR LISTENING',
            tracks: related,
          ),
        );
      }
    }

    // 2. Live YouTube Music algorithmic Home feed
    final ytmShelves = await _innerTube.fetchYtMusicHomeShelves();
    shelves.addAll(ytmShelves);

    // 3. Fallback curated discovery if network returned empty shelves
    if (shelves.isEmpty) {
      final picks = await _innerTube.searchSongs('Japanese lo-fi chill anime ost', limit: 10);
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

    if (mounted) {
      state = HomeFeedState(shelves: shelves, isLoading: false);
    }
  }
}

final homeFeedControllerProvider =
    StateNotifierProvider<HomeFeedController, HomeFeedState>((ref) {
  return HomeFeedController(ref, ref.read(innerTubeServiceProvider));
});
