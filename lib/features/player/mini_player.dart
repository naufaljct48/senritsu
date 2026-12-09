import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reicons/reicons.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_card.dart';
import '../../state/player_controller.dart';
import '../../state/romanization_controller.dart';
import 'full_player_sheet.dart';

class MiniPlayer extends ConsumerWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (track, isPlaying, isResolving, isBuffering) = ref.watch(
      playerControllerProvider.select(
        (s) => (s.currentTrack, s.isPlaying, s.isResolving, s.isBuffering),
      ),
    );
    if (track == null) return const SizedBox.shrink();

    final c = context.senritsu;
    final romanizedTitle = watchRomanizedTitle(
      ref,
      track.title,
      contextHint: track.artist,
    );

    return RepaintBoundary(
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
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
              child: Container(
                decoration: BoxDecoration(
                  color: c.pillBg,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: c.cardBorder),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.14),
                      blurRadius: 18,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
                      child: Row(
                        children: [
                          TrackArtwork(
                            url: track.artworkUrl,
                            size: 44,
                            borderRadius: 12,
                            heroTag: 'senritsu_active_artwork',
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
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: c.inkPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  isResolving
                                      ? 'Preparing audio...'
                                      : (romanizedTitle != null
                                          ? '$romanizedTitle • ${track.artist}'
                                          : track.artist),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.bodyFont(
                                    fontSize: 11.5,
                                    color: c.inkSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (isResolving || isBuffering)
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              child: SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: c.accentPrimary,
                                ),
                              ),
                            )
                          else
                            IconButton(
                              icon: Icon(
                                isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: 26,
                                color: c.inkPrimary,
                              ),
                              onPressed: () {
                                HapticFeedback.lightImpact();
                                ref
                                    .read(playerControllerProvider.notifier)
                                    .togglePlayPause();
                              },
                            ),
                          IconButton(
                            icon: Icon(
                              ReiconFilledIcons.skipNext,
                              size: 19,
                              color: c.inkSecondary,
                            ),
                            onPressed: () {
                              HapticFeedback.selectionClick();
                              ref
                                  .read(playerControllerProvider.notifier)
                                  .skipToNext();
                            },
                          ),
                        ],
                      ),
                    ),
                    const _MiniPlayerProgressBar(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Isolated 2.2px progress bar so position ticks never rebuild MiniPlayer's BackdropFilter/artwork.
class _MiniPlayerProgressBar extends ConsumerWidget {
  const _MiniPlayerProgressBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.senritsu;
    // Whole seconds are plenty of resolution for a ~2 px bar.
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
        minHeight: 2.2,
        backgroundColor: c.inkMuted.withValues(alpha: 0.14),
        valueColor: AlwaysStoppedAnimation<Color>(c.accentPrimary),
      ),
    );
  }
}
