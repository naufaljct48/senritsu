import 'dart:ui';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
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
    final bannerArt = widget.heroArtworkUrl ??
        (_tracks.isNotEmpty ? _tracks.first.artworkUrl : null);
    final albumEntries = _albums.entries.take(10).toList();

    return Scaffold(
      backgroundColor: c.baseBg,
      body: Stack(
        children: [
          CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 270,
            pinned: true,
            backgroundColor: c.baseBg,
            leading: IconButton(
              icon: Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: c.pillBg.withValues(alpha: 0.72),
                  shape: BoxShape.circle,
                ),
                child: Icon(ReiconIcons.chevronLeft, color: c.inkPrimary, size: 20),
              ),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            flexibleSpace: FlexibleSpaceBar(
              titlePadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              title: Text(
                widget.artistName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.displayFont(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: c.inkPrimary,
                ),
              ),
              background: Stack(
                fit: StackFit.expand,
                children: [
                  if (bannerArt != null && bannerArt.isNotEmpty)
                    CachedNetworkImage(
                      imageUrl: bannerArt,
                      fit: BoxFit.cover,
                    )
                  else
                    Container(color: c.accentPrimary.withValues(alpha: 0.2)),
                  BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 2, sigmaY: 2),
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            c.baseBg.withValues(alpha: 0.15),
                            c.baseBg.withValues(alpha: 0.55),
                            c.baseBg,
                          ],
                          stops: const [0.0, 0.58, 1.0],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Action buttons (Play All + Shuffle)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: [
                  Expanded(
                    child: BounceTap(
                      onTap: _tracks.isEmpty
                          ? null
                          : () {
                              HapticFeedback.lightImpact();
                              ref
                                  .read(playerControllerProvider.notifier)
                                  .playTrack(_tracks.first, contextQueue: _tracks);
                            },
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        decoration: BoxDecoration(
                          color: c.accentPrimary,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.play_arrow_rounded,
                              color: context.isDarkTheme
                                  ? const Color(0xFF141620)
                                  : Colors.white,
                              size: 22,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'Play All',
                              style: AppTheme.bodyFont(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: context.isDarkTheme
                                    ? const Color(0xFF141620)
                                    : Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: BounceTap(
                      onTap: _tracks.isEmpty
                          ? null
                          : () {
                              HapticFeedback.lightImpact();
                              final shuffled = List<Track>.from(_tracks)..shuffle();
                              ref
                                  .read(playerControllerProvider.notifier)
                                  .playTrack(shuffled.first, contextQueue: shuffled);
                            },
                      child: GlassCard(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        borderRadius: 16,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(ReiconIcons.shuffle,
                                size: 18, color: c.inkPrimary),
                            const SizedBox(width: 6),
                            Text(
                              'Shuffle',
                              style: AppTheme.bodyFont(
                                fontSize: 14,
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
            const SliverFillRemaining(
              child: Center(child: CircularProgressIndicator(strokeWidth: 2.2)),
            )
          else ...[
            if (albumEntries.isNotEmpty) ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                sliver: SliverToBoxAdapter(
                  child: Text(
                    'Albums & Singles',
                    style: AppTheme.displayFont(fontSize: 19, color: c.inkPrimary),
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 196,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    scrollDirection: Axis.horizontal,
                    itemCount: albumEntries.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 14),
                    itemBuilder: (context, index) {
                      final entry = albumEntries[index];
                      final firstTrack = entry.value.first;
                      return BounceTap(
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
                          width: 140,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              TrackArtwork(
                                url: firstTrack.artworkUrl,
                                size: 140,
                                borderRadius: 18,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                entry.key,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.bodyFont(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.inkPrimary,
                                ),
                              ),
                              Text(
                                '${entry.value.length} track${entry.value.length > 1 ? 's' : ''}',
                                style: AppTheme.monoFont(
                                  fontSize: 11,
                                  color: c.inkMuted,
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
            ],

            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              sliver: SliverToBoxAdapter(
                child: Text(
                  'Top Songs',
                  style: AppTheme.displayFont(fontSize: 19, color: c.inkPrimary),
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              sliver: SliverList.separated(
                itemCount: _tracks.length,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  indent: 69,
                  color: c.cardBorder.withValues(alpha: 0.45),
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
            const SliverToBoxAdapter(child: SizedBox(height: 112)),
          ],
        ],
      ),
          const Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: MiniPlayer(),
            ),
          ),
        ],
      ),
    );
  }
}
