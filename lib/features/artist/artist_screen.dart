import 'dart:ui';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reicons/reicons.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/bounce_tap.dart';
import '../../core/widgets/glass_card.dart';
import '../../data/models/track.dart';
import '../../state/player_controller.dart';
import '../../state/providers.dart';
import '../album/album_screen.dart';
import '../player/mini_player.dart';

class ArtistScreen extends ConsumerStatefulWidget {
  final String artistName;
  final String? heroArtworkUrl;

  const ArtistScreen({
    super.key,
    required this.artistName,
    this.heroArtworkUrl,
  });

  @override
  ConsumerState<ArtistScreen> createState() => _ArtistScreenState();
}

class _ArtistScreenState extends ConsumerState<ArtistScreen> {
  List<Track> _tracks = [];
  Map<String, List<Track>> _albums = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadArtistData();
  }

  Future<void> _loadArtistData() async {
    final innerTube = ref.read(innerTubeServiceProvider);
    final results = await innerTube.searchSongs(widget.artistName, limit: 24);
    final grouped = <String, List<Track>>{};
    for (final t in results) {
      final albumName = (t.album != null && t.album!.trim().isNotEmpty)
          ? t.album!.trim()
          : t.title;
      grouped.putIfAbsent(albumName, () => []).add(t);
    }
    if (mounted) {
      setState(() {
        _tracks = results;
        _albums = grouped;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final isDark = context.isDarkTheme;
    final hasTrack = ref.watch(
      playerControllerProvider.select((s) => s.currentTrack != null),
    );
    final bannerArt = widget.heroArtworkUrl ??
        (_tracks.isNotEmpty ? _tracks.first.artworkUrl : null);
    final albumEntries = _albums.entries.take(10).toList();
    final topInset = MediaQuery.paddingOf(context).top;
    const expandedHeight = 290.0;

    return Scaffold(
      backgroundColor: c.baseBg,
      body: Stack(
        children: [
          CustomScrollView(
            slivers: [
              SliverAppBar(
                expandedHeight: expandedHeight,
                pinned: true,
                backgroundColor: c.baseBg,
                surfaceTintColor: Colors.transparent,
                leadingWidth: 58,
                leading: Padding(
                  padding: const EdgeInsets.only(left: 10),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => Navigator.of(context).maybePop(),
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: RepaintBoundary(
                          child: ClipOval(
                            child: BackdropFilter(
                              filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                              child: Container(
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.34),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  ReiconIcons.chevronLeft,
                                  color: Colors.white,
                                  size: 20,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                flexibleSpace: LayoutBuilder(
                  builder: (context, constraints) {
                    final minH = kToolbarHeight + topInset;
                    final maxH = expandedHeight + topInset;
                    final t = ((constraints.maxHeight - minH) / (maxH - minH))
                        .clamp(0.0, 1.0);
                    final startPad = lerpDouble(58, 20, t)!;
                    final bottomPad = lerpDouble(14, 12, t)!;

                    return FlexibleSpaceBar(
                      titlePadding: EdgeInsetsDirectional.only(
                        start: startPad,
                        end: 20,
                        bottom: bottomPad,
                      ),
                      expandedTitleScale: 1.5,
                      title: Text(
                        widget.artistName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.editorialFont(
                          fontSize: 21,
                          fontWeight: FontWeight.w700,
                          color: c.inkPrimary,
                          height: 1.1,
                        ),
                      ),
                      background: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (bannerArt != null && bannerArt.isNotEmpty)
                            CachedNetworkImage(
                              imageUrl: bannerArt,
                              fit: BoxFit.cover,
                              alignment: Alignment.topCenter,
                              memCacheWidth: 800,
                            )
                          else
                            Container(
                              color: c.accentPrimary.withValues(alpha: 0.2),
                            ),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: isDark
                                    ? [
                                        Colors.black.withValues(alpha: 0.30),
                                        c.baseBg.withValues(alpha: 0.14),
                                        c.baseBg.withValues(alpha: 0.72),
                                        c.baseBg,
                                      ]
                                    : [
                                        Colors.black.withValues(alpha: 0.22),
                                        c.baseBg.withValues(alpha: 0.16),
                                        c.baseBg.withValues(alpha: 0.84),
                                        c.baseBg,
                                      ],
                                stops: const [0.0, 0.34, 0.72, 1.0],
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),

              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      const BrandSourceIcon(
                        source: TrackSource.youtubeMusic,
                        size: 12.5,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'YouTube Music · Keeps list order',
                        style: AppTheme.bodyFont(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w400,
                          color: c.inkSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // 46pt solid Play + borderless tonal Shuffle
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      Expanded(
                        child: BounceTap(
                          pressedScale: 0.96,
                          onTap: _tracks.isEmpty
                              ? null
                              : () {
                                  HapticFeedback.lightImpact();
                                  ref
                                      .read(playerControllerProvider.notifier)
                                      .playTrack(
                                        _tracks.first,
                                        contextQueue: _tracks,
                                      );
                                },
                          child: Container(
                            height: 46,
                            decoration: BoxDecoration(
                              color: c.accentPrimary,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.play_arrow_rounded,
                                  color: c.onAccent(isDark),
                                  size: 22,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'Play',
                                  style: AppTheme.bodyFont(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w600,
                                    color: c.onAccent(isDark),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: BounceTap(
                          pressedScale: 0.96,
                          onTap: _tracks.isEmpty
                              ? null
                              : () {
                                  HapticFeedback.lightImpact();
                                  final shuffled = List<Track>.from(_tracks)
                                    ..shuffle();
                                  ref
                                      .read(playerControllerProvider.notifier)
                                      .playTrack(
                                        shuffled.first,
                                        contextQueue: shuffled,
                                      );
                                },
                          child: Container(
                            height: 46,
                            decoration: BoxDecoration(
                              color: c.tonalFill(isDark),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  ReiconIcons.shuffle,
                                  size: 17,
                                  color: c.inkPrimary,
                                ),
                                const SizedBox(width: 7),
                                Text(
                                  'Shuffle',
                                  style: AppTheme.bodyFont(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w600,
                                    color: c.inkPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              if (_loading)
                SliverFillRemaining(
                  child: Center(
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: c.accentPrimary,
                    ),
                  ),
                )
              else ...[
                if (albumEntries.isNotEmpty) ...[
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 2, 20, 11),
                    sliver: SliverToBoxAdapter(
                      child: Text(
                        'Albums & Singles',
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
                        itemCount: albumEntries.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 12),
                        itemBuilder: (context, index) {
                          final entry = albumEntries[index];
                          final firstTrack = entry.value.first;
                          final count = entry.value.length;
                          return MediaQuery.withClampedTextScaling(
                            maxScaleFactor: 1.35,
                            child: BounceTap(
                              pressedScale: 0.95,
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => AlbumScreen(
                                    albumTitle: entry.key,
                                    artistName: widget.artistName,
                                    artworkUrl: firstTrack.artworkUrl,
                                    initialTracks: entry.value,
                                  ),
                                ),
                              ),
                              child: SizedBox(
                                width: 132,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    TrackArtwork(
                                      url: firstTrack.artworkUrl,
                                      size: 132,
                                      borderRadius: 10,
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      entry.key,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTheme.bodyFont(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: c.inkPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      count == 1
                                          ? 'Single · 1 track'
                                          : '$count tracks',
                                      style: AppTheme.bodyFont(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w400,
                                        color: c.inkSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ],
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 22, 20, 6),
                  sliver: SliverToBoxAdapter(
                    child: Text(
                      'Top Songs',
                      style: AppTheme.editorialFont(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: c.inkPrimary,
                      ),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverList.separated(
                    itemCount: _tracks.length,
                    separatorBuilder: (_, _) => Divider(
                      height: 0.8,
                      thickness: 0.8,
                      indent: TrackListTile.dividerIndent,
                      color: c.hairline,
                    ),
                    itemBuilder: (context, index) {
                      final track = _tracks[index];
                      return TrackListTile(
                        track: track,
                        onTap: () => ref
                            .read(playerControllerProvider.notifier)
                            .playTrack(track, contextQueue: _tracks),
                      );
                    },
                  ),
                ),
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: senritsuBottomDockClearance(
                      context,
                      hasTrack: hasTrack,
                      includeTabBar: false,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const PushedMiniPlayerDock(),
        ],
      ),
    );
  }
}
