import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reicons/reicons.dart';
import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/bounce_tap.dart';
import '../../core/widgets/glass_card.dart';
import '../../data/models/track.dart';
import '../../state/home_feed_controller.dart';
import '../../state/library_controller.dart';
import '../../state/player_controller.dart';
import '../../state/theme_controller.dart';

class HomeScreen extends ConsumerWidget {
  final ValueChanged<String> onQuickSearch;
  final VoidCallback onOpenLibrary;

  const HomeScreen({
    super.key,
    required this.onQuickSearch,
    required this.onOpenLibrary,
  });

  static const _moodPills = [
    ('ジブリ', 'Ghibli', 'Joe Hisaishi Ghibli piano calm'),
    ('雨音', 'Lo-fi', 'lofi hip hop rain chill beats'),
    ('都会', 'City Pop', 'Japanese city pop 80s'),
    ('弾き語り', 'Anime', 'anime acoustic chill ost'),
    ('夜', 'J-Pop', 'YOASOBI Yorushika chill'),
  ];

  String _greeting() {
    final hour = DateTime.now().hour;
    if (hour < 11) return 'Ohayou';
    if (hour < 17) return 'Konnichiwa';
    return 'Konbanwa';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.senritsu;
    final lib = ref.watch(libraryControllerProvider);
    final (hasTrack, hasSleepTimer, sleepAtEndOfTrack) = ref.watch(
      playerControllerProvider.select(
        (s) => (s.currentTrack != null, s.hasSleepTimer, s.sleepAtEndOfTrack),
      ),
    );
    final feed = ref.watch(homeFeedControllerProvider);
    final isDark = context.isDarkTheme;
    final quickTracks = lib.recentTracks.take(4).toList();

    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        color: c.accentPrimary,
        onRefresh: () => ref.read(homeFeedControllerProvider.notifier).refresh(),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            // Editorial header
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              sliver: SliverToBoxAdapter(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.baseline,
                            textBaseline: TextBaseline.alphabetic,
                            children: [
                              Text(
                                AppConstants.appName,
                                style: AppTheme.editorialFont(
                                  fontSize: 31,
                                  fontWeight: FontWeight.w700,
                                  color: c.inkPrimary,
                                  height: 1.08,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                AppConstants.appSubtitle,
                                style: AppTheme.editorialFont(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                  color: c.accentPrimary,
                                  letterSpacing: 0.4,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '${_greeting()} — kick back and listen.',
                            style: AppTheme.bodyFont(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w400,
                              color: c.inkSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    BounceTap(
                      pressedScale: 0.90,
                      onTap: () {
                        final next = isDark ? ThemeMode.light : ThemeMode.dark;
                        ref
                            .read(themeControllerProvider.notifier)
                            .setThemeMode(next);
                      },
                      child: Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: c.tonalFill(isDark),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          isDark ? ReiconIcons.sun : ReiconIcons.moon,
                          size: 18,
                          color: c.accentPrimary,
                        ),
                      ),
                    ),
                  ],
                ).animate().fadeIn(duration: 320.ms).slideY(begin: 0.04, end: 0),
              ),
            ),

            // Tonal borderless mood chips
            SliverToBoxAdapter(
              child: SizedBox(
                height: 50,
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 2),
                  scrollDirection: Axis.horizontal,
                  itemCount: _moodPills.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 7),
                  itemBuilder: (context, index) {
                    final mood = _moodPills[index];
                    return BounceTap(
                      pressedScale: 0.94,
                      onTap: () => onQuickSearch(mood.$3),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 13),
                        decoration: BoxDecoration(
                          color: c.tonalFill(isDark),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        alignment: Alignment.center,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              mood.$1,
                              style: AppTheme.editorialFont(
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                                color: c.inkMuted,
                                letterSpacing: 0,
                              ),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              mood.$2,
                              style: AppTheme.bodyFont(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: c.inkPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),

            if (hasSleepTimer)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                sliver: SliverToBoxAdapter(
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
                    decoration: BoxDecoration(
                      color: c.tonalFill(isDark),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          ReiconIcons.moonStars,
                          size: 16,
                          color: c.accentPrimary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            sleepAtEndOfTrack
                                ? 'Sleep Timer: stops after this track'
                                : 'Sleep Timer active',
                            style: AppTheme.bodyFont(
                              fontSize: 12.5,
                              color: c.inkPrimary,
                            ),
                          ),
                        ),
                        TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: c.accentPrimary,
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => ref
                              .read(playerControllerProvider.notifier)
                              .setSleepTimer(null),
                          child: const Text('Off'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // Jump Back In — 2x2 compact quick grid
            if (quickTracks.isNotEmpty || lib.likedTracks.isNotEmpty) ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 11),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Text(
                        'Jump Back In',
                        style: AppTheme.editorialFont(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: c.inkPrimary,
                        ),
                      ),
                      const Spacer(),
                      if (lib.likedTracks.isNotEmpty)
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            ref.read(playerControllerProvider.notifier).playTrack(
                                  lib.likedTracks.first,
                                  contextQueue: lib.likedTracks,
                                );
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  ReiconFilledIcons.heart,
                                  size: 13,
                                  color: c.accentPrimary,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  'Favorites (${lib.likedTracks.length})',
                                  style: AppTheme.bodyFont(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: c.accentPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (quickTracks.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      children: [
                        for (int row = 0; row < quickTracks.length; row += 2) ...[
                          if (row > 0) const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: _QuickJumpTile(
                                  track: quickTracks[row],
                                  onTap: () => ref
                                      .read(playerControllerProvider.notifier)
                                      .playTrack(quickTracks[row]),
                                  onLongPress: () => showTrackOptionsSheet(
                                    context,
                                    ref,
                                    quickTracks[row],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: row + 1 < quickTracks.length
                                    ? _QuickJumpTile(
                                        track: quickTracks[row + 1],
                                        onTap: () => ref
                                            .read(playerControllerProvider
                                                .notifier)
                                            .playTrack(quickTracks[row + 1]),
                                        onLongPress: () =>
                                            showTrackOptionsSheet(
                                          context,
                                          ref,
                                          quickTracks[row + 1],
                                        ),
                                      )
                                    : const SizedBox.shrink(),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],

            // Live Algorithmic Shelves (YT Music Radio + FEmusic_home)
            if (feed.isLoading && feed.shelves.isEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 32, 20, 20),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      SizedBox(
                        width: 17,
                        height: 17,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: c.accentPrimary,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Flexible(
                        child: Text(
                          'Loading YT Music picks for you...',
                          style: AppTheme.bodyFont(
                            fontSize: 13,
                            color: c.inkSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            for (final shelf in feed.shelves) ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 11),
                sliver: SliverToBoxAdapter(
                  child: Text(
                    shelf.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.editorialFont(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: c.inkPrimary,
                    ),
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: senritsuCarouselHeight(context),
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    scrollDirection: Axis.horizontal,
                    itemCount: shelf.tracks.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 12),
                    itemBuilder: (context, index) {
                      final track = shelf.tracks[index];
                      return AlbumCarouselCard(
                        track: track,
                        onTap: () => ref
                            .read(playerControllerProvider.notifier)
                            .playTrack(track),
                        onLongPress: () =>
                            showTrackOptionsSheet(context, ref, track),
                      );
                    },
                  ),
                ),
              ),
            ],

            // Your Playlists (Local + Synced Spotify / YT Music)
            if (lib.playlists.isNotEmpty) ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 8),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      Text(
                        'Your Playlists',
                        style: AppTheme.editorialFont(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: c.inkPrimary,
                        ),
                      ),
                      const Spacer(),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: onOpenLibrary,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Text(
                            'See all',
                            style: AppTheme.bodyFont(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: c.accentPrimary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                sliver: SliverList.separated(
                  itemCount: lib.playlists.take(4).length,
                  separatorBuilder: (_, _) => Divider(
                    height: 0.8,
                    thickness: 0.8,
                    indent: 58,
                    color: c.hairline,
                  ),
                  itemBuilder: (context, index) {
                    final pl = lib.playlists[index];
                    final cover = pl.coverUrl ??
                        (pl.tracks.isNotEmpty
                            ? pl.tracks.first.artworkUrl
                            : null);
                    return InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        if (pl.tracks.isNotEmpty) {
                          ref.read(playerControllerProvider.notifier).playTrack(
                                pl.tracks.first,
                                contextQueue: pl.tracks,
                              );
                        } else {
                          onOpenLibrary();
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            TrackArtwork(
                              url: cover,
                              size: 46,
                              borderRadius: 9,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    pl.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTheme.bodyFont(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: c.inkPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Row(
                                    children: [
                                      if (pl.originSource != null) ...[
                                        BrandSourceIcon(
                                          source: pl.originSource!,
                                          size: 11,
                                        ),
                                        const SizedBox(width: 5),
                                      ],
                                      Text(
                                        '${pl.tracks.length} track${pl.tracks.length == 1 ? '' : 's'}',
                                        style: AppTheme.bodyFont(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w400,
                                          color: c.inkSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(
                                color: c.tonalFill(isDark),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.play_arrow_rounded,
                                size: 19,
                                color: c.accentPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],

            SliverToBoxAdapter(
              child: SizedBox(
                height: senritsuBottomDockClearance(context, hasTrack: hasTrack),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickJumpTile extends StatelessWidget {
  final Track track;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _QuickJumpTile({
    required this.track,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final isDark = context.isDarkTheme;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: BounceTap(
        pressedScale: 0.96,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          height: 54,
        decoration: BoxDecoration(
          color: c.tonalFill(isDark),
          borderRadius: BorderRadius.circular(10),
        ),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            TrackArtwork(
              url: track.artworkUrl,
              size: 54,
              borderRadius: 0,
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.bodyFont(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: c.inkPrimary,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 2.5),
                    Row(
                      children: [
                        BrandSourceIcon(source: track.source, size: 10.5),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            track.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.bodyFont(
                              fontSize: 11,
                              fontWeight: FontWeight.w400,
                              color: c.inkSecondary,
                              height: 1.15,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}
