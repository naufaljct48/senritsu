import 'dart:ui';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:reicons/reicons.dart';
import '../theme/app_theme.dart';
import 'bounce_tap.dart';
import '../../data/models/track.dart';
import '../../state/download_controller.dart';
import '../../state/library_controller.dart';
import '../../state/player_controller.dart';
import '../../state/romanization_controller.dart';
import '../../features/album/album_screen.dart';
import '../../features/artist/artist_screen.dart';

String formatDuration(Duration d) {
  if (d.inSeconds < 0) return '0:00';
  final hours = d.inHours;
  final minutes = d.inMinutes.remainder(60);
  final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:$seconds';
  }
  return '$minutes:$seconds';
}

class GlassCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double borderRadius;
  final double blur;
  final VoidCallback? onTap;

  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.borderRadius = 20,
    this.blur = 0,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    Widget content = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: c.cardGlass,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: c.cardBorder, width: 1),
      ),
      child: child,
    );

    if (blur > 0) {
      content = ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: content,
        ),
      );
    }

    if (onTap == null) return content;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(borderRadius),
        child: content,
      ),
    );
  }
}

class TrackArtwork extends StatelessWidget {
  final String? url;
  final double size;
  final double borderRadius;
  final String? heroTag;

  const TrackArtwork({
    super.key,
    required this.url,
    this.size = 54,
    this.borderRadius = 12,
    this.heroTag,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    Widget image = ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: Container(
        width: size,
        height: size,
        color: c.accentPrimary.withValues(alpha: 0.14),
        child: url != null && url!.isNotEmpty
            ? CachedNetworkImage(
                imageUrl: url!,
                fit: BoxFit.cover,
                memCacheWidth: (size * 2.5).round().clamp(96, 480),
                errorWidget: (_, _, _) => Icon(
                  ReiconIcons.musicNote,
                  color: c.accentPrimary,
                  size: size * 0.42,
                ),
              )
            : Icon(
                ReiconIcons.musicNote,
                color: c.accentPrimary,
                size: size * 0.42,
              ),
      ),
    );

    if (heroTag != null) {
      image = Hero(tag: heroTag!, child: image);
    }
    return image;
  }
}

/// Official brand vector icon sourced from `thesvg.org` (YouTube Music & Spotify).
class BrandSourceIcon extends StatelessWidget {
  final TrackSource source;
  final double size;

  const BrandSourceIcon({
    super.key,
    required this.source,
    this.size = 16,
  });

  @override
  Widget build(BuildContext context) {
    final asset = source == TrackSource.spotify
        ? 'assets/icons/spotify.svg'
        : 'assets/icons/youtube_music.svg';
    return SvgPicture.asset(
      asset,
      width: size,
      height: size,
    );
  }
}

class SourceBadge extends StatelessWidget {
  final TrackSource source;
  final bool compact;

  const SourceBadge({
    super.key,
    required this.source,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final isSpotify = source == TrackSource.spotify;
    final color = isSpotify ? c.spotifyGreen : c.ytCoral;
    final label = isSpotify
        ? (compact ? 'SP' : 'Spotify')
        : (compact ? 'YT' : 'YT Music');

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 8,
        vertical: compact ? 1.5 : 3,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          BrandSourceIcon(source: source, size: compact ? 10.5 : 13),
          SizedBox(width: compact ? 3.5 : 5),
          Text(
            label,
            style: AppTheme.monoFont(
              fontSize: compact ? 9 : 10.5,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// Clean, spacious Apple Music / Spotify-style flat track row (zero boxed cramping).
class TrackListTile extends ConsumerWidget {
  final Track track;
  final VoidCallback onTap;
  final Widget? trailingOverride;

  const TrackListTile({
    super.key,
    required this.track,
    required this.onTap,
    this.trailingOverride,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.senritsu;
    final isPlayingThis =
        ref.watch(playerControllerProvider.select((s) => s.currentTrack?.id)) ==
            track.id;
    final (isOffline, isDownloading) = ref.watch(
      downloadControllerProvider.select(
        (d) => (d.isDownloaded(track), d.isDownloading(track)),
      ),
    );
    final romanizedTitle = watchRomanizedTitle(
      ref,
      track.title,
      contextHint: track.artist,
    );

    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
        child: Row(
          children: [
            Stack(
              alignment: Alignment.center,
              children: [
                TrackArtwork(url: track.artworkUrl, size: 54, borderRadius: 12),
                if (isPlayingThis)
                  Container(
                    width: 54,
                    height: 54,
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.42),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      ReiconIcons.soundwave,
                      color: c.accentPrimary,
                      size: 22,
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.bodyFont(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: isPlayingThis ? c.accentPrimary : c.inkPrimary,
                    ),
                  ),
                  if (romanizedTitle != null) ...[
                    const SizedBox(height: 1.5),
                    Text(
                      romanizedTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.bodyFont(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: c.accentPrimary.withValues(alpha: 0.82),
                      ),
                    ),
                  ],
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      SourceBadge(source: track.source, compact: true),
                      if (isOffline) ...[
                        const SizedBox(width: 5),
                        Icon(
                          ReiconFilledIcons.checkCircle,
                          size: 13,
                          color: c.accentSecondary,
                        ),
                      ] else if (isDownloading) ...[
                        const SizedBox(width: 5),
                        SizedBox(
                          width: 11,
                          height: 11,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.6,
                            color: c.accentPrimary,
                          ),
                        ),
                      ],
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          track.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.bodyFont(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w400,
                            color: c.inkSecondary,
                          ),
                        ),
                      ),
                      if (track.duration > Duration.zero) ...[
                        const SizedBox(width: 6),
                        Text(
                          formatDuration(track.duration),
                          style: AppTheme.monoFont(
                            fontSize: 10.5,
                            color: c.inkMuted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 2),
            trailingOverride ??
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    ReiconIcons.more,
                    size: 19,
                    color: c.inkMuted,
                  ),
                  onPressed: () => showTrackOptionsSheet(context, ref, track),
                ),
          ],
        ),
      ),
    );
  }
}

/// Square album-art carousel card for Home algorithmic shelves.
class AlbumCarouselCard extends ConsumerWidget {
  final Track track;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const AlbumCarouselCard({
    super.key,
    required this.track,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.senritsu;
    final romanizedTitle = watchRomanizedTitle(
      ref,
      track.title,
      contextHint: track.artist,
    );
    return BounceTap(
      pressedScale: 0.94,
      onTap: onTap,
      onLongPress: onLongPress,
      child: SizedBox(
        width: 142,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.14),
                    blurRadius: 14,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: TrackArtwork(
                url: track.artworkUrl,
                size: 142,
                borderRadius: 18,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              track.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.bodyFont(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: c.inkPrimary,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              romanizedTitle != null
                  ? '$romanizedTitle • ${track.artist}'
                  : track.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.bodyFont(
                fontSize: 11.5,
                fontWeight: FontWeight.w400,
                color: c.inkSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> showTrackOptionsSheet(
  BuildContext context,
  WidgetRef ref,
  Track track,
) async {
  final c = context.senritsu;
  final lib = ref.read(libraryControllerProvider);
  final isLiked = lib.isLiked(track.id);

  // isScrollControlled: the default sheet is capped at 9/16 of the screen,
  // which clips the last options on a phone. Sized to its content instead,
  // and scrollable if even that does not fit.
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: c.pillBg,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
    ),
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: c.inkMuted.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                TrackArtwork(url: track.artworkUrl, size: 48, borderRadius: 12),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.bodyFont(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: c.inkPrimary,
                        ),
                      ),
                      Text(
                        track.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.bodyFont(
                          fontSize: 12.5,
                          color: c.inkSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                SourceBadge(source: track.source),
              ],
            ),
            const SizedBox(height: 14),
            ListTile(
              leading: Icon(
                isLiked ? ReiconFilledIcons.heart : ReiconIcons.heart,
                color: c.accentSecondary,
              ),
              title: Text(
                isLiked ? 'Remove from Favorites' : 'Add to Favorites',
              ),
              onTap: () {
                ref.read(libraryControllerProvider.notifier).toggleLike(track);
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: Icon(ReiconIcons.playCircle, color: c.accentPrimary),
              title: const Text('Play Next'),
              onTap: () {
                ref.read(playerControllerProvider.notifier).playNextInQueue(track);
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: Icon(ReiconIcons.playlist, color: c.accentSky),
              title: const Text('Add to Queue'),
              onTap: () {
                ref.read(playerControllerProvider.notifier).addToQueue(track);
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: Icon(ReiconIcons.folderPlus, color: c.inkPrimary),
              title: const Text('Add to Playlist'),
              onTap: () {
                Navigator.pop(ctx);
                showAddToPlaylistSheet(context, ref, track);
              },
            ),
            ListTile(
              leading: Icon(ReiconIcons.vinyl, color: c.accentPrimary),
              title: Text('View Artist • ${track.artist.split(',').first.trim()}'),
              onTap: () {
                Navigator.pop(ctx);
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ArtistScreen(
                      artistName: track.artist.split(',').first.trim(),
                      heroArtworkUrl: track.artworkUrl,
                    ),
                  ),
                );
              },
            ),
            ListTile(
              leading: Icon(ReiconIcons.musicLibrary, color: c.accentSky),
              title: Text(
                'View Album${track.album != null ? " • ${track.album}" : ""}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () {
                Navigator.pop(ctx);
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => AlbumScreen(
                      albumTitle: track.album ?? track.title,
                      artistName: track.artist.split(',').first.trim(),
                      artworkUrl: track.artworkUrl,
                      initialTracks: [track],
                    ),
                  ),
                );
              },
            ),
            Builder(
              builder: (_) {
                final dl = ref.read(downloadControllerProvider);
                final saved = dl.isDownloaded(track);
                return ListTile(
                  leading: Icon(
                    saved ? ReiconIcons.trash : ReiconIcons.download,
                    color: saved ? c.ytCoral : c.accentSecondary,
                  ),
                  title: Text(
                    saved
                        ? 'Remove Offline Download'
                        : 'Download Offline (Anti Auto-Clear)',
                  ),
                  onTap: () async {
                    Navigator.pop(ctx);
                    if (saved) {
                      await ref
                          .read(downloadControllerProvider.notifier)
                          .removeDownload(track);
                    } else {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Downloading "${track.title}" offline...'),
                          ),
                        );
                      }
                      final ok = await ref
                          .read(downloadControllerProvider.notifier)
                          .downloadTrack(track);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              ok
                                  ? '"${track.title}" saved offline.'
                                  : 'Couldn\'t download "${track.title}".',
                            ),
                          ),
                        );
                      }
                    }
                  },
                );
              },
            ),
          ],
        ),
      ),
    ),
  );
}

Future<void> showAddToPlaylistSheet(
  BuildContext context,
  WidgetRef ref,
  Track track,
) async {
  final c = context.senritsu;
  final playlists = ref.read(libraryControllerProvider).playlists;

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: c.pillBg,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
    ),
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Add to Playlist',
              style: AppTheme.displayFont(fontSize: 21, color: c.inkPrimary),
            ),
            const SizedBox(height: 12),
            if (playlists.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'No playlists yet. Create one in Library first.',
                  style: AppTheme.bodyFont(color: c.inkSecondary),
                ),
              )
            else
              ...playlists.map(
                (pl) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: TrackArtwork(
                    url: pl.coverUrl,
                    size: 42,
                    borderRadius: 10,
                  ),
                  title: Text(pl.name),
                  subtitle: Text('${pl.tracks.length} tracks'),
                  onTap: () {
                    ref
                        .read(libraryControllerProvider.notifier)
                        .addTrackToPlaylist(pl.id, track);
                    Navigator.pop(ctx);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Added to "${pl.name}"')),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
