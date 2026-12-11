import 'dart:math' as math;
import 'dart:ui';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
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

/// Shared geometry constants for the flush bottom tab bar and docked mini player.
const double senritsuTabBarContentHeight = 46.0;
const double senritsuTabBarTopPadding = 6.0;
const double senritsuMiniPlayerHeight = 54.0;
const double senritsuMiniPlayerSlotHeight = senritsuMiniPlayerHeight + 14.0;

/// Scroll clearance matching the actual device bottom inset plus docked chrome.
double senritsuBottomDockClearance(
  BuildContext context, {
  required bool hasTrack,
  bool includeTabBar = true,
}) {
  final safeBottom = includeTabBar
      ? MediaQuery.viewPaddingOf(context).bottom
      : MediaQuery.paddingOf(context).bottom;
  final bottomPad = math.max(safeBottom, includeTabBar ? 6.0 : 10.0);
  final tabHeight = includeTabBar
      ? (senritsuTabBarTopPadding + senritsuTabBarContentHeight + bottomPad)
      : bottomPad;
  final miniHeight = hasTrack ? senritsuMiniPlayerSlotHeight : 0.0;
  return tabHeight + miniHeight + 20.0;
}

/// Dynamic height for square-artwork horizontal shelves covering CJK fallback
/// font metrics and clamped iOS Dynamic Type scaling without vertical overflow.
double senritsuCarouselHeight(BuildContext context, {double artSize = 132}) {
  final scale = MediaQuery.textScalerOf(context)
      .clamp(minScaleFactor: 1.0, maxScaleFactor: 1.35)
      .scale(1.0);
  return artSize + 58.0 * scale;
}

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
  final Color? color;

  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.borderRadius = 15,
    this.blur = 0,
    this.onTap,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final isDark = context.isDarkTheme;
    Widget content = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? c.groupSurface(isDark),
        borderRadius: BorderRadius.circular(borderRadius),
        border: isDark ? Border.all(color: c.hairline, width: 0.6) : null,
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 4,
                  offset: const Offset(0, 1),
                ),
              ],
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

/// Quiet section label sitting above an [InsetGroupCard].
class InsetGroupLabel extends StatelessWidget {
  final String text;
  final EdgeInsetsGeometry padding;

  const InsetGroupLabel(
    this.text, {
    super.key,
    this.padding = const EdgeInsets.fromLTRB(14, 18, 14, 7),
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    return Padding(
      padding: padding,
      child: Text(
        text,
        style: AppTheme.bodyFont(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: c.inkSecondary,
        ),
      ),
    );
  }
}

/// Borderless iOS inset-grouped card container with subtle light-mode lift.
class InsetGroupCard extends StatelessWidget {
  final Widget child;
  final double borderRadius;

  const InsetGroupCard({
    super.key,
    required this.child,
    this.borderRadius = 15,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final isDark = context.isDarkTheme;
    return Container(
      decoration: BoxDecoration(
        color: c.groupSurface(isDark),
        borderRadius: BorderRadius.circular(borderRadius),
        border: isDark ? Border.all(color: c.hairline, width: 0.6) : null,
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 3,
                  offset: const Offset(0, 1),
                ),
              ],
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

/// Soft hairline divider inset past row icons inside an [InsetGroupCard].
class InsetGroupDivider extends StatelessWidget {
  final double indent;

  const InsetGroupDivider({super.key, this.indent = 52});

  @override
  Widget build(BuildContext context) {
    return Divider(
      height: 0.8,
      thickness: 0.8,
      indent: indent,
      color: context.senritsu.hairline,
    );
  }
}

/// Full-width iOS-style segmented control shared by Search and Settings.
class SenritsuSegment<T> {
  final T value;
  final Widget child;

  const SenritsuSegment({required this.value, required this.child});
}

class SenritsuSegmentedControl<T> extends StatelessWidget {
  final List<SenritsuSegment<T>> segments;
  final T selected;
  final ValueChanged<T> onChanged;
  final double height;
  final double borderRadius;

  const SenritsuSegmentedControl({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
    this.height = 34,
    this.borderRadius = 9.5,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final isDark = context.isDarkTheme;
    final selectedIndex = segments.indexWhere((s) => s.value == selected);

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: Container(
        height: height,
        padding: const EdgeInsets.all(2.5),
        decoration: BoxDecoration(
          color: c.segmentTrack(isDark),
          borderRadius: BorderRadius.circular(borderRadius),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final count = segments.length;
            final thumbWidth = count > 0 ? constraints.maxWidth / count : 0.0;
            return Stack(
              children: [
                if (selectedIndex >= 0)
                  AnimatedPositioned(
                    duration: const Duration(milliseconds: 210),
                    curve: Curves.easeOutCubic,
                    left: selectedIndex * thumbWidth,
                    top: 0,
                    bottom: 0,
                    width: thumbWidth,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: c.segmentThumb(isDark),
                        borderRadius: BorderRadius.circular(borderRadius - 2),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: isDark ? 0.22 : 0.11,
                            ),
                            blurRadius: 4,
                            offset: const Offset(0, 1),
                          ),
                        ],
                      ),
                    ),
                  ),
                Row(
                  children: segments.map((seg) {
                    final active = seg.value == selected;
                    return Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          if (!active) {
                            HapticFeedback.selectionClick();
                            onChanged(seg.value);
                          }
                        },
                        child: DefaultTextStyle.merge(
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.bodyFont(
                            fontSize: 12.5,
                            fontWeight:
                                active ? FontWeight.w600 : FontWeight.w500,
                            color: active ? c.inkPrimary : c.inkSecondary,
                          ),
                          child: Center(child: seg.child),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            );
          },
        ),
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
    this.size = 48,
    this.borderRadius = 9,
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
                memCacheWidth: (size * 2.5).round().clamp(96, 960),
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

/// Quiet Apple Music-style flat track row with an inline official brand SVG icon.
class TrackListTile extends ConsumerWidget {
  final Track track;
  final VoidCallback onTap;
  final Widget? trailingOverride;
  final String? subtitleSuffix;
  final bool showDuration;
  final EdgeInsetsGeometry padding;

  const TrackListTile({
    super.key,
    required this.track,
    required this.onTap,
    this.trailingOverride,
    this.subtitleSuffix,
    this.showDuration = true,
    this.padding = const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
  });

  static const double dividerIndent = 64;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.senritsu;
    final isDark = context.isDarkTheme;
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

    final subtitleText = subtitleSuffix != null
        ? '${track.artist} · $subtitleSuffix'
        : track.artist;

    return Material(
      color: isPlayingThis
          ? c.accentPrimary.withValues(alpha: isDark ? 0.13 : 0.10)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: padding,
          child: Row(
            children: [
              Stack(
                alignment: Alignment.center,
                children: [
                  TrackArtwork(
                    url: track.artworkUrl,
                    size: 48,
                    borderRadius: 9,
                  ),
                  if (isPlayingThis)
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Icon(
                        ReiconIcons.soundwave,
                        color: c.accentPrimary,
                        size: 20,
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.bodyFont(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: isPlayingThis ? c.accentPrimary : c.inkPrimary,
                        height: 1.22,
                      ),
                    ),
                    if (romanizedTitle != null) ...[
                      const SizedBox(height: 1),
                      Text(
                        romanizedTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.bodyFont(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: isPlayingThis
                              ? c.accentPrimary.withValues(alpha: 0.85)
                              : c.inkMuted,
                          height: 1.2,
                        ),
                      ),
                    ],
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        BrandSourceIcon(source: track.source, size: 12),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            subtitleText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.bodyFont(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w400,
                              color: c.inkSecondary,
                              height: 1.2,
                            ),
                          ),
                        ),
                        if (isOffline) ...[
                          const SizedBox(width: 5),
                          Icon(
                            ReiconFilledIcons.checkCircle,
                            size: 12.5,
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
                      ],
                    ),
                  ],
                ),
              ),
              if (showDuration &&
                  trailingOverride == null &&
                  track.duration > Duration.zero) ...[
                const SizedBox(width: 8),
                Text(
                  formatDuration(track.duration),
                  style: AppTheme.monoFont(
                    fontSize: 11,
                    color: c.inkMuted,
                  ),
                ),
              ],
              const SizedBox(width: 2),
              trailingOverride ??
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      ReiconIcons.more,
                      size: 18,
                      color: c.inkMuted,
                    ),
                    onPressed: () => showTrackOptionsSheet(context, ref, track),
                  ),
            ],
          ),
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
    final isDark = context.isDarkTheme;
    final romanizedTitle = watchRomanizedTitle(
      ref,
      track.title,
      contextHint: track.artist,
    );
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.35,
      child: BounceTap(
        pressedScale: 0.95,
        onTap: onTap,
        onLongPress: onLongPress,
        child: SizedBox(
          width: 132,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  boxShadow: [
                    BoxShadow(
                      color:
                          Colors.black.withValues(alpha: isDark ? 0.28 : 0.12),
                      blurRadius: 12,
                      offset: const Offset(0, 5),
                    ),
                  ],
                ),
                child: TrackArtwork(
                  url: track.artworkUrl,
                  size: 132,
                  borderRadius: 10,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                track.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.bodyFont(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: c.inkPrimary,
                  height: 1.22,
                ),
              ),
              const SizedBox(height: 2.5),
              Row(
                children: [
                  BrandSourceIcon(source: track.source, size: 11),
                  const SizedBox(width: 4.5),
                  Expanded(
                    child: Text(
                      romanizedTitle != null
                          ? '$romanizedTitle · ${track.artist}'
                          : track.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.bodyFont(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w400,
                        color: c.inkSecondary,
                        height: 1.2,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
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
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: c.inkMuted.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                TrackArtwork(url: track.artworkUrl, size: 46, borderRadius: 9),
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
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          BrandSourceIcon(source: track.source, size: 12),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              track.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.bodyFont(
                                fontSize: 12.5,
                                color: c.inkSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Divider(height: 1, color: c.hairline),
            const SizedBox(height: 4),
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
              title: Text('View Artist · ${track.artist.split(',').first.trim()}'),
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
                'View Album${track.album != null ? " · ${track.album}" : ""}',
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
                    saved ? 'Remove Offline Download' : 'Download Offline',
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
                            content:
                                Text('Downloading "${track.title}" offline...'),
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
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: c.inkMuted.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Add to Playlist',
              style: AppTheme.editorialFont(fontSize: 21, color: c.inkPrimary),
            ),
            const SizedBox(height: 10),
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
                    borderRadius: 8,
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
