import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reicons/reicons.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/bounce_tap.dart';
import '../../core/widgets/glass_card.dart';
import '../../data/models/track.dart';
import '../../state/download_controller.dart';
import '../../state/player_controller.dart';
import '../../state/providers.dart';
import '../../state/romanization_controller.dart';
import '../artist/artist_screen.dart';
import '../player/mini_player.dart';

class AlbumScreen extends ConsumerStatefulWidget {
  final String albumTitle;
  final String artistName;
  final String? artworkUrl;
  final List<Track> initialTracks;

  const AlbumScreen({
    super.key,
    required this.albumTitle,
    required this.artistName,
    this.artworkUrl,
    this.initialTracks = const [],
  });

  @override
  ConsumerState<AlbumScreen> createState() => _AlbumScreenState();
}

class _AlbumScreenState extends ConsumerState<AlbumScreen> {
  late List<Track> _tracks;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _tracks = List<Track>.from(widget.initialTracks);
    if (_tracks.length <= 2) {
      _fetchAlbumTracks();
    }
  }

  Future<void> _fetchAlbumTracks() async {
    setState(() => _loading = true);
    final innerTube = ref.read(innerTubeServiceProvider);
    final fetched = await innerTube.searchSongs(
      '${widget.albumTitle} ${widget.artistName}',
      limit: 14,
    );
    final merged = <Track>[..._tracks];
    final existing = merged.map((t) => t.id).toSet();
    for (final t in fetched) {
      if (!existing.contains(t.id)) {
        merged.add(t);
        existing.add(t.id);
      }
    }
    if (mounted) {
      setState(() {
        _tracks = merged;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final dl = ref.watch(downloadControllerProvider);
    final romanizedAlbum = watchRomanizedTitle(
      ref,
      widget.albumTitle,
      contextHint: widget.artistName,
    );
    final art = widget.artworkUrl ??
        (_tracks.isNotEmpty ? _tracks.first.artworkUrl : null);
    final totalDuration = _tracks.fold<Duration>(
      Duration.zero,
      (sum, t) => sum + t.duration,
    );
    final downloadedCount = _tracks.where((t) => dl.isDownloaded(t)).length;
    final anyDownloading = _tracks.any((t) => dl.isDownloading(t));

    return Scaffold(
      backgroundColor: c.baseBg,
      appBar: AppBar(
        backgroundColor: c.baseBg,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        leading: IconButton(
          icon: Icon(ReiconIcons.chevronLeft, color: c.inkPrimary),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: Text(
          'Album',
          style: AppTheme.displayFont(fontSize: 18, color: c.inkPrimary),
        ),
      ),
      body: Stack(
        children: [
          CustomScrollView(
        slivers: [
          // Glassmorphic Album Header Card (inspired by attachment 2 right phone)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 18),
            sliver: SliverToBoxAdapter(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  GlassCard(
                    padding: const EdgeInsets.all(16),
                    borderRadius: 24,
                    child: Row(
                      children: [
                        TrackArtwork(
                          url: art,
                          size: 92,
                          borderRadius: 18,
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.albumTitle,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.displayFont(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w700,
                                  color: c.inkPrimary,
                                ),
                              ),
                              if (romanizedAlbum != null) ...[
                                const SizedBox(height: 2),
                                Text(
                                  romanizedAlbum,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.bodyFont(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                    color: c.inkSecondary,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 4),
                              GestureDetector(
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => ArtistScreen(
                                      artistName: widget.artistName,
                                      heroArtworkUrl: art,
                                    ),
                                  ),
                                ),
                                child: Text(
                                  'By ${widget.artistName}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.bodyFont(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: c.accentPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                '${_tracks.length} Songs${totalDuration > Duration.zero ? " • ${totalDuration.inMinutes}m" : ""}',
                                style: AppTheme.monoFont(
                                  fontSize: 11,
                                  color: c.inkMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  // Floating Play Circle on bottom-right corner of Album Card
                  Positioned(
                    right: 16,
                    bottom: -20,
                    child: BounceTap(
                      pressedScale: 0.88,
                      onTap: _tracks.isEmpty
                          ? null
                          : () {
                              HapticFeedback.mediumImpact();
                              ref
                                  .read(playerControllerProvider.notifier)
                                  .playTrack(_tracks.first, contextQueue: _tracks);
                            },
                      child: Container(
                        width: 52,
                        height: 52,
                        decoration: BoxDecoration(
                          color: c.accentPrimary,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: c.accentPrimary.withValues(alpha: 0.4),
                              blurRadius: 18,
                              offset: const Offset(0, 6),
                            ),
                          ],
                        ),
                        child: Icon(
                          Icons.play_arrow_rounded,
                          size: 30,
                          color: context.isDarkTheme
                              ? const Color(0xFF141620)
                              : Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Download Offline Pill + Artist Jump
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: [
                  BounceTap(
                    onTap: anyDownloading || _tracks.isEmpty
                        ? null
                        : () async {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  'Mengunduh ${_tracks.length} lagu album offline...',
                                ),
                              ),
                            );
                            final done = await ref
                                .read(downloadControllerProvider.notifier)
                                .downloadPlaylist(_tracks);
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    '$done/${_tracks.length} lagu tersimpan permanen offline!',
                                  ),
                                ),
                              );
                            }
                          },
                    child: GlassCard(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 9,
                      ),
                      borderRadius: 16,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (anyDownloading)
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.8,
                                color: c.accentPrimary,
                              ),
                            )
                          else
                            Icon(
                              downloadedCount == _tracks.length && _tracks.isNotEmpty
                                  ? ReiconFilledIcons.checkCircle
                                  : ReiconIcons.download,
                              size: 16,
                              color: downloadedCount == _tracks.length && _tracks.isNotEmpty
                                  ? c.accentSecondary
                                  : c.inkPrimary,
                            ),
                          const SizedBox(width: 7),
                          Text(
                            downloadedCount == _tracks.length && _tracks.isNotEmpty
                                ? 'Saved Offline'
                                : 'Download Album ($downloadedCount/${_tracks.length})',
                            style: AppTheme.bodyFont(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: c.inkPrimary,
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

          if (_loading && _tracks.isEmpty)
            const SliverFillRemaining(
              child: Center(child: CircularProgressIndicator(strokeWidth: 2.2)),
            )
          else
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
