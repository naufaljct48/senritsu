import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reicons/reicons.dart';
import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/bounce_tap.dart';
import '../../core/widgets/glass_card.dart';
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
    ('ジブリ Ghibli', 'Joe Hisaishi Ghibli piano calm'),
    ('雨音 Lo-fi', 'lofi hip hop rain chill beats'),
    ('都会 City Pop', 'Japanese city pop 80s'),
    ('弾き語り Anime', 'anime acoustic chill ost'),
    ('夜 J-Pop', 'YOASOBI Yorushika chill'),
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

    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        color: c.accentPrimary,
        onRefresh: () => ref.read(homeFeedControllerProvider.notifier).refresh(),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            // Header
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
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
                                style: AppTheme.displayFont(
                                  fontSize: 30,
                                  fontWeight: FontWeight.w700,
                                  color: c.inkPrimary,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                AppConstants.appSubtitle,
                                style: AppTheme.displayFont(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w500,
                                  color: c.accentPrimary,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${_greeting()} — santuy dulu sambil dengerin musik.',
                            style: AppTheme.bodyFont(
                              fontSize: 12.5,
                              color: c.inkSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    GlassCard(
                      padding: const EdgeInsets.all(10),
                      borderRadius: 14,
                      onTap: () {
                        HapticFeedback.lightImpact();
                        final next = isDark ? ThemeMode.light : ThemeMode.dark;
                        ref
                            .read(themeControllerProvider.notifier)
                            .setThemeMode(next);
                      },
                      child: Icon(
                        isDark ? ReiconIcons.sun : ReiconIcons.moon,
                        size: 19,
                        color: c.accentPrimary,
                      ),
                    ),
                  ],
                ).animate().fadeIn(duration: 380.ms).slideY(begin: 0.06, end: 0),
              ),
            ),

            // Compact Horizontal Mood Chips
            SliverToBoxAdapter(
              child: SizedBox(
                height: 54,
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
                  scrollDirection: Axis.horizontal,
                  itemCount: _moodPills.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (context, index) {
                    final mood = _moodPills[index];
                    return BounceTap(
                      pressedScale: 0.92,
                      onTap: () => onQuickSearch(mood.$2),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: c.cardGlass,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: c.cardBorder),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          mood.$1,
                          style: AppTheme.displayFont(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: c.inkPrimary,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),

            if (hasSleepTimer)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                sliver: SliverToBoxAdapter(
                  child: GlassCard(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    borderRadius: 14,
                    child: Row(
                      children: [
                        Icon(ReiconIcons.moonStars,
                            size: 16, color: c.accentPrimary),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            sleepAtEndOfTrack
                                ? 'Sleep timer: berhenti setelah lagu selesai'
                                : 'Sleep timer aktif',
                            style: AppTheme.bodyFont(
                              fontSize: 12.5,
                              color: c.inkPrimary,
                            ),
                          ),
                        ),
                        TextButton(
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

            // Jump Back In (Recently Played Carousel)
            if (lib.recentTracks.isNotEmpty) ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 12),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      Text(
                        'Jump Back In',
                        style: AppTheme.displayFont(
                          fontSize: 20,
                          color: c.inkPrimary,
                        ),
                      ),
                      const Spacer(),
                      if (lib.likedTracks.isNotEmpty)
                        GestureDetector(
                          onTap: () => ref
                              .read(playerControllerProvider.notifier)
                              .playTrack(
                                lib.likedTracks.first,
                                contextQueue: lib.likedTracks,
                              ),
                          child: Row(
                            children: [
                              Icon(
                                ReiconFilledIcons.heart,
                                size: 14,
                                color: c.accentSecondary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'Favorites (${lib.likedTracks.length})',
                                style: AppTheme.bodyFont(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: c.accentSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 196,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    scrollDirection: Axis.horizontal,
                    itemCount: lib.recentTracks.take(12).length,
                    separatorBuilder: (_, _) => const SizedBox(width: 14),
                    itemBuilder: (context, index) {
                      final track = lib.recentTracks[index];
                      return AlbumCarouselCard(
                        track: track,
                        onTap: () => ref
                            .read(playerControllerProvider.notifier)
                            .playTrack(track, contextQueue: lib.recentTracks),
                        onLongPress: () =>
                            showTrackOptionsSheet(context, ref, track),
                      );
                    },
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
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: c.accentPrimary,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        'Memuat rekomendasi YT Music untukmu...',
                        style: AppTheme.bodyFont(
                          fontSize: 13,
                          color: c.inkSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            for (final shelf in feed.shelves) ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (shelf.subtitle != null && shelf.subtitle!.isNotEmpty)
                        Text(
                          shelf.subtitle!.toUpperCase(),
                          style: AppTheme.monoFont(
                            fontSize: 10,
                            color: c.accentPrimary,
                          ),
                        ),
                      Text(
                        shelf.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.displayFont(
                          fontSize: 20,
                          color: c.inkPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 196,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    scrollDirection: Axis.horizontal,
                    itemCount: shelf.tracks.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 14),
                    itemBuilder: (context, index) {
                      final track = shelf.tracks[index];
                      return AlbumCarouselCard(
                        track: track,
                        onTap: () => ref
                            .read(playerControllerProvider.notifier)
                            .playTrack(track, contextQueue: shelf.tracks),
                        onLongPress: () =>
                            showTrackOptionsSheet(context, ref, track),
                      );
                    },
                  ),
                ),
              ),
            ],

            // Your Playlists (Local + Synced Spotify)
            if (lib.playlists.isNotEmpty) ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      Text(
                        'Your Playlists',
                        style: AppTheme.displayFont(
                          fontSize: 20,
                          color: c.inkPrimary,
                        ),
                      ),
                      const Spacer(),
                      GestureDetector(
                        onTap: onOpenLibrary,
                        child: Text(
                          'See all',
                          style: AppTheme.bodyFont(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: c.accentPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final pl = lib.playlists[index];
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: TrackArtwork(
                          url: pl.coverUrl ??
                              (pl.tracks.isNotEmpty
                                  ? pl.tracks.first.artworkUrl
                                  : null),
                          size: 48,
                          borderRadius: 12,
                        ),
                        title: Text(
                          pl.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.bodyFont(
                            fontWeight: FontWeight.w600,
                            color: c.inkPrimary,
                          ),
                        ),
                        subtitle: Text(
                          '${pl.tracks.length} tracks',
                          style: AppTheme.monoFont(
                            fontSize: 11,
                            color: c.inkMuted,
                          ),
                        ),
                        trailing: Icon(
                          Icons.play_arrow_rounded,
                          size: 24,
                          color: c.accentPrimary,
                        ),
                        onTap: () {
                          if (pl.tracks.isNotEmpty) {
                            ref.read(playerControllerProvider.notifier).playTrack(
                                  pl.tracks.first,
                                  contextQueue: pl.tracks,
                                );
                          } else {
                            onOpenLibrary();
                          }
                        },
                      );
                    },
                    childCount: lib.playlists.take(4).length,
                  ),
                ),
              ),
            ],

            // Dynamic bottom clearance (compact when MiniPlayer is hidden)
            SliverToBoxAdapter(
              child: SizedBox(height: hasTrack ? 168 : 102),
            ),
          ],
        ),
      ),
    );
  }
}
