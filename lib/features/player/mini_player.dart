import 'dart:math' as math;
import 'dart:ui';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reicons/reicons.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_card.dart';
import '../../state/player_controller.dart';
import '../../state/romanization_controller.dart';
import 'full_player_sheet.dart';

class MiniPlayer extends ConsumerWidget {
  final EdgeInsetsGeometry margin;

  const MiniPlayer({
    super.key,
    this.margin = const EdgeInsets.fromLTRB(10, 6, 10, 8),
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (track, isPlaying, isResolving, isBuffering) = ref.watch(
      playerControllerProvider.select(
        (s) => (s.currentTrack, s.isPlaying, s.isResolving, s.isBuffering),
      ),
    );
    if (track == null) return const SizedBox.shrink();

    final c = context.senritsu;
    final isDark = context.isDarkTheme;
    final romanizedTitle = watchRomanizedTitle(
      ref,
      track.title,
      contextHint: track.artist,
    );

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: RepaintBoundary(
      child: GestureDetector(
        onTap: () {
          HapticFeedback.lightImpact();
          openFullPlayer(context);
        },
        onVerticalDragEnd: (details) {
          if ((details.primaryVelocity ?? 0) < -180) {
            HapticFeedback.lightImpact();
            openFullPlayer(context);
          }
        },
        child: Padding(
          padding: margin,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.10),
                  blurRadius: isDark ? 18 : 14,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                child: Container(
                  height: senritsuMiniPlayerHeight,
                  decoration: BoxDecoration(
                    color: c.miniSurface(isDark),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: c.hairline, width: 0.8),
                  ),
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(8, 0, 4, 2),
                          child: Row(
                            children: [
                              TrackArtwork(
                                url: track.artworkUrl,
                                size: 38,
                                borderRadius: 8,
                                heroTag: 'senritsu_active_artwork',
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      track.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTheme.bodyFont(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                        color: c.inkPrimary,
                                        height: 1.2,
                                      ),
                                    ),
                                    const SizedBox(height: 1.5),
                                    Text(
                                      isResolving
                                          ? 'Preparing audio...'
                                          : (romanizedTitle != null
                                              ? '$romanizedTitle · ${track.artist}'
                                              : track.artist),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTheme.bodyFont(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w400,
                                        color: c.inkSecondary,
                                        height: 1.2,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (isResolving || isBuffering)
                                SizedBox(
                                  width: 40,
                                  height: 44,
                                  child: Center(
                                    child: SizedBox(
                                      width: 17,
                                      height: 17,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: c.accentPrimary,
                                      ),
                                    ),
                                  ),
                                )
                              else
                                SizedBox(
                                  width: 40,
                                  height: 44,
                                  child: IconButton(
                                    padding: EdgeInsets.zero,
                                    icon: Icon(
                                      isPlaying
                                          ? Icons.pause_rounded
                                          : Icons.play_arrow_rounded,
                                      size: 25,
                                      color: c.inkPrimary,
                                    ),
                                    onPressed: () {
                                      HapticFeedback.lightImpact();
                                      ref
                                          .read(playerControllerProvider.notifier)
                                          .togglePlayPause();
                                    },
                                  ),
                                ),
                              SizedBox(
                                width: 38,
                                height: 44,
                                child: IconButton(
                                  padding: EdgeInsets.zero,
                                  icon: Icon(
                                    ReiconFilledIcons.skipNext,
                                    size: 18,
                                    color: c.inkPrimary.withValues(alpha: 0.86),
                                  ),
                                  onPressed: () {
                                    HapticFeedback.selectionClick();
                                    ref
                                        .read(playerControllerProvider.notifier)
                                        .skipToNext();
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: _MiniPlayerProgressBar(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      ),
    );
  }
}

/// Bottom-pinned mini player dock for pushed detail routes (Artist, Album, Playlists)
/// with a flush bottom fade gradient covering the home-indicator safe area.
class PushedMiniPlayerDock extends ConsumerWidget {
  const PushedMiniPlayerDock({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasTrack = ref.watch(
      playerControllerProvider.select((s) => s.currentTrack != null),
    );
    if (!hasTrack) return const SizedBox.shrink();

    final c = context.senritsu;
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              c.baseBg.withValues(alpha: 0.0),
              c.baseBg.withValues(alpha: 0.86),
              c.baseBg,
            ],
            stops: const [0.0, 0.45, 1.0],
          ),
        ),
        child: MiniPlayer(
          margin: EdgeInsets.fromLTRB(
            10,
            8,
            10,
            math.max(safeBottom, 10.0),
          ),
        ),
      ),
    );
  }
}

/// Isolated 2px edge progress bar so ticks never rebuild MiniPlayer's blur/artwork.
class _MiniPlayerProgressBar extends ConsumerWidget {
  const _MiniPlayerProgressBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.senritsu;
    final (positionSec, duration) = ref.watch(
      playerControllerProvider.select(
        (s) => (s.position.inSeconds, s.duration),
      ),
    );
    final progress = duration.inMilliseconds > 0
        ? (positionSec * 1000 / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;

    return RepaintBoundary(
      child: LinearProgressIndicator(
        value: progress,
        minHeight: 2,
        backgroundColor: c.hairline,
        valueColor: AlwaysStoppedAnimation<Color>(c.accentPrimary),
      ),
    );
  }
}
