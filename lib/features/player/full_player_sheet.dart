import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reicons/reicons.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/bounce_tap.dart';
import '../../core/widgets/glass_card.dart';
import '../../data/models/lyric_line.dart';
import '../../data/models/theme_settings.dart';
import '../../data/models/track.dart';
import '../../state/download_controller.dart';
import '../../state/library_controller.dart';
import '../../state/player_controller.dart';
import '../../state/providers.dart';
import '../../state/romanization_controller.dart';
import '../../state/theme_controller.dart';
import '../artist/artist_screen.dart';
import 'fluid_background.dart';
import 'lyrics_view.dart';

void openFullPlayer(BuildContext context) {
  // The shader backgrounds paint every pixel opaquely, so the shell beneath can
  // stop rendering once the route is fully open (routes stay translucent while
  // animating). A blurred custom photo can have soft, translucent edges, so
  // that style keeps showing the shell through.
  final style = ProviderScope.containerOf(context, listen: false)
      .read(themeControllerProvider)
      .backgroundStyle;
  Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: style != BackgroundStyle.customPhoto,
      transitionDuration: const Duration(milliseconds: 380),
      reverseTransitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (_, _, _) => const FullPlayerScreen(),
      transitionsBuilder: (_, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 1),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        );
      },
    ),
  );
}

class FullPlayerScreen extends ConsumerStatefulWidget {
  const FullPlayerScreen({super.key});

  @override
  ConsumerState<FullPlayerScreen> createState() => _FullPlayerScreenState();
}

class _FullPlayerScreenState extends ConsumerState<FullPlayerScreen> {
  bool _showLyrics = false;
  bool _immersiveCover = false;

  void _toggleImmersiveCover() {
    HapticFeedback.lightImpact();
    setState(() {
      _immersiveCover = !_immersiveCover;
      if (_immersiveCover) _showLyrics = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final (
      track,
      isPlaying,
      isResolving,
      isBuffering,
      lyrics,
      isLoadingLyrics,
      albumDarkPalette,
      albumLightPalette,
      errorMessage,
      shuffle,
      repeatMode,
      hasSleepTimer,
      queueLength,
    ) = ref.watch(
      playerControllerProvider.select(
        (s) => (
          s.currentTrack,
          s.isPlaying,
          s.isResolving,
          s.isBuffering,
          s.lyrics,
          s.isLoadingLyrics,
          s.albumDarkPalette,
          s.albumLightPalette,
          s.errorMessage,
          s.shuffle,
          s.repeatMode,
          s.hasSleepTimer,
          s.queue.length,
        ),
      ),
    );
    final themeSettings = ref.watch(themeControllerProvider);
    final lib = ref.watch(libraryControllerProvider);
    final c = context.senritsu;
    final isDark = context.isDarkTheme;

    if (track == null) {
      return const Scaffold(body: Center(child: Text('No track playing')));
    }

    final isLiked = lib.isLiked(track.id);
    final bgColors = themeSettings.backgroundStyle == BackgroundStyle.albumFluid
        ? (isDark ? albumDarkPalette : albumLightPalette)
        : themeSettings.backgroundStyle.presetColors(isDark);

    final isImmersive = _immersiveCover && !_showLyrics;
    final primaryInk = isImmersive ? const Color(0xFFF4EFE6) : c.inkPrimary;
    final secondaryInk =
        isImmersive ? const Color(0xFFBDB6AA) : c.inkSecondary;
    final mutedInk = isImmersive ? const Color(0xFF8B867E) : c.inkMuted;
    final romanizedTitle = watchRomanizedTitle(
      ref,
      track.title,
      contextHint: track.artist,
    );

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: GestureDetector(
        onVerticalDragEnd: (details) {
          final v = details.primaryVelocity ?? 0;
          if (v > 420) {
            Navigator.of(context).maybePop();
          } else if (v < -420 && !_showLyrics) {
            HapticFeedback.lightImpact();
            _openQueueSheet(context);
          }
        },
        child: FluidBackground(
          colors: bgColors,
          style: themeSettings.backgroundStyle,
          customPhotoPath: themeSettings.customPhotoPath,
          blurSigma: themeSettings.backgroundBlur,
          dimOpacity: themeSettings.backgroundDim,
          animate: isPlaying,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Immersive Full-Bleed Artwork Background Layer (Attachment 2 center style!)
              IgnorePointer(
                ignoring: !isImmersive,
                child: AnimatedOpacity(
                  opacity: isImmersive ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 420),
                  curve: Curves.easeOutCubic,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (track.artworkUrl != null &&
                          track.artworkUrl!.isNotEmpty)
                        CachedNetworkImage(
                          imageUrl: track.artworkUrl!,
                          fit: BoxFit.cover,
                          alignment: Alignment.topCenter,
                          memCacheWidth: 800,
                        ),
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Color(0x550C0E16),
                              Color(0x180C0E16),
                              Color(0xB80C0E16),
                              Color(0xF50B0D14),
                              Color(0xFF0A0C12),
                            ],
                            stops: [0.0, 0.28, 0.56, 0.78, 1.0],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SafeArea(
                child: Column(
                  children: [
                    // Top bar (true-centered NOW PLAYING even with Heart + More in immersive mode)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                      child: SizedBox(
                        height: 48,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            Align(
                              alignment: Alignment.centerLeft,
                              child: IconButton(
                                icon: Icon(
                                  ReiconIcons.chevronDown,
                                  color: primaryInk,
                                ),
                                onPressed: () =>
                                    Navigator.of(context).maybePop(),
                              ),
                            ),
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'NOW PLAYING',
                                  style: AppTheme.monoFont(
                                    fontSize: 10,
                                    color: mutedInk,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                SourceBadge(source: track.source),
                              ],
                            ),
                            Align(
                              alignment: Alignment.centerRight,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (isImmersive)
                                    IconButton(
                                      icon: Icon(
                                        isLiked
                                            ? ReiconFilledIcons.heart
                                            : ReiconIcons.heart,
                                        color: isLiked
                                            ? c.accentSecondary
                                            : primaryInk,
                                        size: 22,
                                      ),
                                      onPressed: () {
                                        HapticFeedback.lightImpact();
                                        ref
                                            .read(libraryControllerProvider
                                                .notifier)
                                            .toggleLike(track);
                                      },
                                    ),
                                  IconButton(
                                    icon: Icon(
                                      ReiconIcons.moreH,
                                      color: primaryInk,
                                    ),
                                    onPressed: () => showTrackOptionsSheet(
                                        context, ref, track),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    // Main Center Area: Square Card Artwork OR Immersive Spacer OR Synced Lyrics
                    Expanded(
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 360),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        child: _showLyrics
                            ? SyncedLyricsView(
                                key: const ValueKey('lyrics'),
                                lyrics: lyrics,
                                isLoading: isLoadingLyrics,
                                showRomanized: themeSettings.showRomanized,
                                onToggleRomanized: () => ref
                                    .read(themeControllerProvider.notifier)
                                    .setShowRomanized(
                                      !themeSettings.showRomanized,
                                    ),
                                onSeek: (pos) => ref
                                    .read(playerControllerProvider.notifier)
                                    .seek(pos),
                              )
                            : isImmersive
                                ? GestureDetector(
                                    key: const ValueKey('immersive_tap_zone'),
                                    behavior: HitTestBehavior.translucent,
                                    onTap: _toggleImmersiveCover,
                                    child: const SizedBox.expand(),
                                  )
                                : _ArtworkCenter(
                                    key: const ValueKey('artwork'),
                                    track: track,
                                    isPlaying: isPlaying,
                                    onTap: _toggleImmersiveCover,
                                  ),
                      ),
                    ),

                    if (errorMessage != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 4,
                        ),
                        child: Text(
                          errorMessage,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: AppTheme.bodyFont(
                            fontSize: 12,
                            color: c.ytCoral,
                          ),
                        ),
                      ),

                    // Track Info + Offline Download + Like Heart (Centered in Immersive Mode!)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(26, 4, 20, 4),
                      child: isImmersive
                          ? Column(
                              children: [
                                Text(
                                  track.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: AppTheme.displayFont(
                                    fontSize: 26,
                                    fontWeight: FontWeight.w700,
                                    color: primaryInk,
                                  ),
                                ),
                                if (romanizedTitle != null) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    romanizedTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: AppTheme.bodyFont(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                      color: c.accentPrimary
                                          .withValues(alpha: 0.90),
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 4),
                                GestureDetector(
                                  onTap: () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => ArtistScreen(
                                        artistName: track.artist
                                            .split(',')
                                            .first
                                            .trim(),
                                        heroArtworkUrl: track.artworkUrl,
                                      ),
                                    ),
                                  ),
                                  child: Text(
                                    track.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: AppTheme.bodyFont(
                                      fontSize: 14.5,
                                      color: secondaryInk,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        track.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppTheme.displayFont(
                                          fontSize: 22,
                                          fontWeight: FontWeight.w700,
                                          color: primaryInk,
                                        ),
                                      ),
                                      if (romanizedTitle != null) ...[
                                        const SizedBox(height: 2),
                                        Text(
                                          romanizedTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTheme.bodyFont(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w500,
                                            color: c.accentPrimary
                                                .withValues(alpha: 0.88),
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 3),
                                      GestureDetector(
                                        onTap: () => Navigator.of(context).push(
                                          MaterialPageRoute<void>(
                                            builder: (_) => ArtistScreen(
                                              artistName: track.artist
                                                  .split(',')
                                                  .first
                                                  .trim(),
                                              heroArtworkUrl: track.artworkUrl,
                                            ),
                                          ),
                                        ),
                                        child: Text(
                                          track.artist,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTheme.bodyFont(
                                            fontSize: 14,
                                            color: secondaryInk,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                // 1-Tap Permanent Offline Download button
                                Builder(
                                  builder: (_) {
                                    final dl =
                                        ref.watch(downloadControllerProvider);
                                    final isOffline = dl.isDownloaded(track);
                                    final isDownloading =
                                        dl.isDownloading(track);
                                    return IconButton(
                                      tooltip: isOffline
                                          ? 'Saved Offline'
                                          : 'Download Offline (Anti Auto-Clear)',
                                      icon: isDownloading
                                          ? SizedBox(
                                              width: 19,
                                              height: 19,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                                color: c.accentPrimary,
                                              ),
                                            )
                                          : Icon(
                                              isOffline
                                                  ? ReiconFilledIcons
                                                      .checkCircle
                                                  : ReiconIcons.download,
                                              color: isOffline
                                                  ? c.accentSecondary
                                                  : secondaryInk,
                                              size: 22,
                                            ),
                                      onPressed: isDownloading
                                          ? null
                                          : () async {
                                              HapticFeedback.lightImpact();
                                              if (isOffline) {
                                                await ref
                                                    .read(
                                                      downloadControllerProvider
                                                          .notifier,
                                                    )
                                                    .removeDownload(track);
                                              } else {
                                                await ref
                                                    .read(
                                                      downloadControllerProvider
                                                          .notifier,
                                                    )
                                                    .downloadTrack(track);
                                              }
                                            },
                                    );
                                  },
                                ),
                                IconButton(
                                  icon: Icon(
                                    isLiked
                                        ? ReiconFilledIcons.heart
                                        : ReiconIcons.heart,
                                    color: isLiked
                                        ? c.accentSecondary
                                        : secondaryInk,
                                    size: 25,
                                  )
                                      .animate(target: isLiked ? 1 : 0)
                                      .scale(
                                        begin: const Offset(1, 1),
                                        end: const Offset(1.18, 1.18),
                                        duration: 180.ms,
                                      )
                                      .then()
                                      .scale(
                                        begin: const Offset(1.18, 1.18),
                                        end: const Offset(1, 1),
                                        duration: 180.ms,
                                      ),
                                  onPressed: () {
                                    HapticFeedback.lightImpact();
                                    ref
                                        .read(
                                          libraryControllerProvider.notifier,
                                        )
                                        .toggleLike(track);
                                  },
                                ),
                              ],
                            ),
                    ),

                    // Scrub Slider & Mono Timestamps
                    _SeekBar(mutedInk: mutedInk),

                    const SizedBox(height: 6),

                    // Main Playback Controls with -15s & +15s Quick Seek
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          IconButton(
                            icon: Icon(
                              ReiconIcons.shuffle,
                              size: 19,
                              color:
                                  shuffle ? c.accentPrimary : mutedInk,
                            ),
                            onPressed: () {
                              HapticFeedback.selectionClick();
                              ref
                                  .read(playerControllerProvider.notifier)
                                  .toggleShuffle();
                            },
                          ),
                          IconButton(
                            icon: Icon(
                              ReiconIcons.rewind15S,
                              size: 22,
                              color: secondaryInk,
                            ),
                            onPressed: () {
                              HapticFeedback.selectionClick();
                              ref
                                  .read(playerControllerProvider.notifier)
                                  .seekBy(const Duration(seconds: -15));
                            },
                          ),
                          IconButton(
                            icon: Icon(
                              ReiconFilledIcons.skipPrev,
                              size: 26,
                              color: primaryInk,
                            ),
                            onPressed: () {
                              HapticFeedback.lightImpact();
                              ref
                                  .read(playerControllerProvider.notifier)
                                  .skipToPrevious();
                            },
                          ),
                          BounceTap(
                            pressedScale: 0.88,
                            haptic: false,
                            onTap: () {
                              HapticFeedback.mediumImpact();
                              ref
                                  .read(playerControllerProvider.notifier)
                                  .togglePlayPause();
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 220),
                              width: 66,
                              height: 66,
                              decoration: BoxDecoration(
                                color: c.accentPrimary,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: c.accentPrimary
                                        .withValues(alpha: 0.35),
                                    blurRadius: isPlaying ? 22 : 10,
                                    spreadRadius: isPlaying ? 2 : 0,
                                  ),
                                ],
                              ),
                              child: Center(
                                child: isResolving ||
                                        (isBuffering &&
                                            !isPlaying)
                                    ? SizedBox(
                                        width: 24,
                                        height: 24,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2.6,
                                          color: isDark || isImmersive
                                              ? const Color(0xFF141620)
                                              : Colors.white,
                                        ),
                                      )
                                    : Icon(
                                        isPlaying
                                            ? Icons.pause_rounded
                                            : Icons.play_arrow_rounded,
                                        size: 34,
                                        color: isDark || isImmersive
                                            ? const Color(0xFF141620)
                                            : Colors.white,
                                      ),
                              ),
                            ),
                          ),
                          IconButton(
                            icon: Icon(
                              ReiconFilledIcons.skipNext,
                              size: 26,
                              color: primaryInk,
                            ),
                            onPressed: () {
                              HapticFeedback.lightImpact();
                              ref
                                  .read(playerControllerProvider.notifier)
                                  .skipToNext();
                            },
                          ),
                          IconButton(
                            icon: Icon(
                              ReiconIcons.forward15S,
                              size: 22,
                              color: secondaryInk,
                            ),
                            onPressed: () {
                              HapticFeedback.selectionClick();
                              ref
                                  .read(playerControllerProvider.notifier)
                                  .seekBy(const Duration(seconds: 15));
                            },
                          ),
                          IconButton(
                            icon: Icon(
                              repeatMode == SenritsuRepeatMode.one
                                  ? ReiconIcons.repeatOne
                                  : ReiconIcons.repeat,
                              size: 19,
                              color: repeatMode != SenritsuRepeatMode.off
                                  ? c.accentPrimary
                                  : mutedInk,
                            ),
                            onPressed: () {
                              HapticFeedback.selectionClick();
                              ref
                                  .read(playerControllerProvider.notifier)
                                  .cycleRepeatMode();
                            },
                          ),
                        ],
                      ),
                    ),

                    // Subtle live 2-line synced lyrics peek in Immersive Mode (Attachment 2 center!)
                    if (isImmersive)
                      _ImmersiveLyricPeek(
                        showRomanized: themeSettings.showRomanized,
                        primaryInk: primaryInk,
                        secondaryInk: secondaryInk,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() {
                            _immersiveCover = false;
                            _showLyrics = true;
                          });
                        },
                      ),

                    const SizedBox(height: 12),

                    // Bottom Utility Row
                    Padding(
                      padding: const EdgeInsets.fromLTRB(22, 0, 22, 6),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _UtilityPill(
                            icon: ReiconIcons.text,
                            label: 'Lyrics',
                            active: _showLyrics,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() {
                                _showLyrics = !_showLyrics;
                                if (_showLyrics) _immersiveCover = false;
                              });
                            },
                          ),
                          _UtilityPill(
                            icon: ReiconIcons.arrowSwapHorizontal,
                            label: 'Match',
                            active: false,
                            onTap: () => _openMatchSwitcher(context, track),
                          ),
                          _UtilityPill(
                            icon: ReiconIcons.moonStars,
                            label: hasSleepTimer ? 'Timer On' : 'Sleep',
                            active: hasSleepTimer,
                            onTap: () => _openSleepTimerSheet(context),
                          ),
                          _UtilityPill(
                            icon: ReiconIcons.playlist,
                            label: 'Queue ($queueLength)',
                            active: false,
                            onTap: () => _openQueueSheet(context),
                          ),
                        ],
                      ),
                    ),

                    // Subtle swipe-up grabber hint for Queue
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        _openQueueSheet(context);
                      },
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(0, 2, 0, 8),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              ReiconIcons.chevronUp,
                              size: 14,
                              color: mutedInk.withValues(alpha: 0.65),
                            ),
                            Text(
                              'SWIPE UP FOR QUEUE',
                              style: AppTheme.monoFont(
                                fontSize: 9,
                                color: mutedInk.withValues(alpha: 0.55),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openSleepTimerSheet(BuildContext context) async {
    final c = context.senritsu;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: c.pillBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Sleep Timer',
                style: AppTheme.displayFont(fontSize: 21, color: c.inkPrimary),
              ),
              const SizedBox(height: 12),
              for (final mins in [15, 30, 45, 60])
                ListTile(
                  leading: Icon(ReiconIcons.clock, color: c.accentPrimary),
                  title: Text('$mins min'),
                  onTap: () {
                    ref
                        .read(playerControllerProvider.notifier)
                        .setSleepTimer(Duration(minutes: mins));
                    Navigator.pop(ctx);
                  },
                ),
              ListTile(
                leading: Icon(ReiconIcons.musicNote, color: c.accentSecondary),
                title: const Text('Stop after this track'),
                onTap: () {
                  ref
                      .read(playerControllerProvider.notifier)
                      .setSleepTimer(null, endOfTrack: true);
                  Navigator.pop(ctx);
                },
              ),
              ListTile(
                leading: Icon(ReiconIcons.closeCircle, color: c.inkMuted),
                title: const Text('Turn Off Sleep Timer'),
                onTap: () {
                  ref
                      .read(playerControllerProvider.notifier)
                      .setSleepTimer(null);
                  Navigator.pop(ctx);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openQueueSheet(BuildContext context) async {
    final c = context.senritsu;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: c.pillBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.64,
        minChildSize: 0.38,
        maxChildSize: 0.90,
        builder: (_, scrollCtrl) => Consumer(
          builder: (context, ref, _) {
            final (queue, currentIndex) = ref.watch(
              playerControllerProvider.select((s) => (s.queue, s.currentIndex)),
            );
            final hasUpNext = currentIndex >= 0 &&
                currentIndex < queue.length - 1;
            return Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: c.inkMuted.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 14, 8),
                  child: Row(
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Up Next Queue',
                            style: AppTheme.displayFont(
                              fontSize: 19,
                              color: c.inkPrimary,
                            ),
                          ),
                          Text(
                            '${queue.length} tracks • hold & drag ≡ to reorder',
                            style: AppTheme.bodyFont(
                              fontSize: 11,
                              color: c.inkMuted,
                            ),
                          ),
                        ],
                      ),
                      const Spacer(),
                      if (hasUpNext)
                        TextButton(
                          onPressed: () {
                            HapticFeedback.lightImpact();
                            ref
                                .read(playerControllerProvider.notifier)
                                .clearUpNext();
                          },
                          child: Text(
                            'Clear',
                            style: AppTheme.bodyFont(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: c.ytCoral,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: ReorderableListView.builder(
                    scrollController: scrollCtrl,
                    buildDefaultDragHandles: false,
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                    itemCount: queue.length,
                    proxyDecorator: (child, index, animation) {
                      return Material(
                        color: c.cardGlass,
                        elevation: 10,
                        shadowColor: Colors.black.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(14),
                        child: child,
                      );
                    },
                    onReorderStart: (_) => HapticFeedback.mediumImpact(),
                    onReorder: (oldIndex, newIndex) {
                      HapticFeedback.selectionClick();
                      ref
                          .read(playerControllerProvider.notifier)
                          .reorderQueue(oldIndex, newIndex);
                    },
                    itemBuilder: (_, idx) {
                      final item = queue[idx];
                      final isCurrent = idx == currentIndex;
                      final rom = watchRomanizedTitle(
                        ref,
                        item.title,
                        contextHint: item.artist,
                      );
                      return Container(
                        key: ValueKey('q_${item.id}_$idx'),
                        margin: const EdgeInsets.symmetric(vertical: 2),
                        decoration: BoxDecoration(
                          color: isCurrent
                              ? c.accentPrimary.withValues(alpha: 0.12)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: ListTile(
                          dense: true,
                          contentPadding:
                              const EdgeInsets.fromLTRB(10, 2, 6, 2),
                          leading: Stack(
                            alignment: Alignment.center,
                            children: [
                              TrackArtwork(
                                url: item.artworkUrl,
                                size: 42,
                                borderRadius: 10,
                              ),
                              if (isCurrent)
                                Container(
                                  width: 42,
                                  height: 42,
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.45),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Icon(
                                    ReiconIcons.soundwave,
                                    size: 18,
                                    color: c.accentPrimary,
                                  ),
                                ),
                            ],
                          ),
                          title: Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.bodyFont(
                              fontSize: 13.5,
                              fontWeight: isCurrent
                                  ? FontWeight.w700
                                  : FontWeight.w600,
                              color: isCurrent ? c.accentPrimary : c.inkPrimary,
                            ),
                          ),
                          subtitle: Text(
                            rom != null ? '$rom • ${item.artist}' : item.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.bodyFont(
                              fontSize: 11.5,
                              color: c.inkSecondary,
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (!isCurrent)
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(
                                    ReiconIcons.x,
                                    size: 15,
                                    color: c.inkMuted,
                                  ),
                                  onPressed: () {
                                    HapticFeedback.lightImpact();
                                    ref
                                        .read(playerControllerProvider.notifier)
                                        .removeFromQueue(idx);
                                  },
                                ),
                              ReorderableDragStartListener(
                                index: idx,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 8,
                                  ),
                                  child: Icon(
                                    Icons.drag_handle_rounded,
                                    size: 20,
                                    color: c.inkMuted,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          onTap: () {
                            ref
                                .read(playerControllerProvider.notifier)
                                .jumpToQueueIndex(idx);
                            Navigator.pop(ctx);
                          },
                        ),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _openMatchSwitcher(BuildContext context, Track track) async {
    final c = context.senritsu;
    final futureMatches = ref
        .read(innerTubeServiceProvider)
        .searchSongs('${track.title} ${track.artist}', limit: 8);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: c.pillBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: SizedBox(
            height: 420,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Change Audio Source',
                  style: AppTheme.displayFont(fontSize: 20, color: c.inkPrimary),
                ),
                const SizedBox(height: 4),
                Text(
                  'Pick the YouTube audio version that fits best — your choice is saved.',
                  style: AppTheme.bodyFont(fontSize: 12.5, color: c.inkSecondary),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: FutureBuilder<List<Track>>(
                    future: futureMatches,
                    builder: (_, snap) {
                      if (snap.connectionState == ConnectionState.waiting) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      final list = snap.data ?? [];
                      if (list.isEmpty) {
                        return const Center(
                          child: Text('No alternative audio found.'),
                        );
                      }
                      return ListView.builder(
                        itemCount: list.length,
                        itemBuilder: (_, i) {
                          final alt = list[i];
                          final isSelected = alt.videoId == track.videoId;
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: TrackArtwork(
                              url: alt.artworkUrl,
                              size: 44,
                              borderRadius: 10,
                            ),
                            title: Text(
                              alt.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '${alt.artist} • ${formatDuration(alt.duration)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: isSelected
                                ? Icon(ReiconFilledIcons.checkCircle,
                                    color: c.accentPrimary)
                                : null,
                            onTap: () {
                              Navigator.pop(ctx);
                              ref
                                  .read(playerControllerProvider.notifier)
                                  .switchAudioMatch(alt);
                            },
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Seek slider + timestamps; the only part of the screen that follows position.
class _SeekBar extends ConsumerStatefulWidget {
  final Color mutedInk;

  const _SeekBar({required this.mutedInk});

  @override
  ConsumerState<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends ConsumerState<_SeekBar> {
  double? _dragSeekMs;

  @override
  Widget build(BuildContext context) {
    final (position, duration) = ref.watch(
      playerControllerProvider.select((s) => (s.position, s.duration)),
    );
    final totalMs =
        duration.inMilliseconds.toDouble().clamp(1.0, double.infinity);
    final currentMs = (_dragSeekMs ?? position.inMilliseconds.toDouble())
        .clamp(0.0, totalMs);

    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Column(
          children: [
            Slider(
              value: currentMs,
              min: 0,
              max: totalMs,
              onChanged: (v) => setState(() => _dragSeekMs = v),
              onChangeEnd: (v) {
                setState(() => _dragSeekMs = null);
                ref
                    .read(playerControllerProvider.notifier)
                    .seek(Duration(milliseconds: v.round()));
              },
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    formatDuration(Duration(milliseconds: currentMs.round())),
                    style: AppTheme.monoFont(
                      fontSize: 11,
                      color: widget.mutedInk,
                    ),
                  ),
                  Text(
                    formatDuration(duration),
                    style: AppTheme.monoFont(
                      fontSize: 11,
                      color: widget.mutedInk,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Live 2-line lyric peek for immersive mode; rebuilds only when the active
/// lyric line changes.
class _ImmersiveLyricPeek extends ConsumerWidget {
  final bool showRomanized;
  final Color primaryInk;
  final Color secondaryInk;
  final VoidCallback onTap;

  const _ImmersiveLyricPeek({
    required this.showRomanized,
    required this.primaryInk,
    required this.secondaryInk,
    required this.onTap,
  });

  static List<String> _peekLines(
    LyricsResult lyrics,
    int idx, {
    required bool showRomanized,
  }) {
    if (!lyrics.hasSynced) return const [];
    if (idx < 0) {
      final firstNonEmpty = lyrics.synced
          .where((e) => e.text.trim().isNotEmpty)
          .take(2)
          .toList();
      if (firstNonEmpty.isEmpty) return const [];
      final first = firstNonEmpty.first;
      if (showRomanized &&
          first.romanized != null &&
          first.romanized!.isNotEmpty) {
        return [first.text.trim(), first.romanized!.trim()];
      }
      return firstNonEmpty.map((e) => e.text.trim()).toList();
    }

    final active = lyrics.synced[idx];
    if (active.text.trim().isNotEmpty &&
        showRomanized &&
        active.romanized != null &&
        active.romanized!.isNotEmpty) {
      return [active.text.trim(), active.romanized!.trim()];
    }

    final out = <String>[];
    for (int j = idx; j < lyrics.synced.length && out.length < 2; j++) {
      if (lyrics.synced[j].text.trim().isNotEmpty) {
        out.add(lyrics.synced[j].text.trim());
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (lyrics, idx) = ref.watch(
      playerControllerProvider.select(
        (s) => (s.lyrics, findActiveLyricIndex(s.lyrics.synced, s.position)),
      ),
    );
    final peek = _peekLines(lyrics, idx, showRomanized: showRomanized);
    if (peek.isEmpty) return const SizedBox.shrink();

    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(28, 12, 28, 4),
        child: Column(
          children: [
            Text(
              peek.first,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: AppTheme.displayFont(
                fontSize: 15.5,
                fontWeight: FontWeight.w600,
                color: primaryInk.withValues(alpha: 0.78),
              ),
            ),
            if (peek.length > 1)
              Text(
                peek[1],
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: AppTheme.displayFont(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w400,
                  color: secondaryInk.withValues(alpha: 0.45),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ArtworkCenter extends StatelessWidget {
  final Track track;
  final bool isPlaying;
  final VoidCallback onTap;

  const _ArtworkCenter({
    super.key,
    required this.track,
    required this.isPlaying,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final size = (MediaQuery.of(context).size.width - 76).clamp(210.0, 330.0);

    return Center(
      child: BounceTap(
        pressedScale: 0.96,
        haptic: false,
        onTap: onTap,
        child: AnimatedScale(
          scale: isPlaying ? 1.0 : 0.90,
          duration: const Duration(milliseconds: 420),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 420),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(28),
              boxShadow: [
                BoxShadow(
                  color:
                      c.accentPrimary.withValues(alpha: isPlaying ? 0.28 : 0.10),
                  blurRadius: isPlaying ? 40 : 18,
                  offset: const Offset(0, 16),
                ),
                BoxShadow(
                  color: Colors.black.withValues(alpha: isPlaying ? 0.34 : 0.18),
                  blurRadius: 28,
                  offset: const Offset(0, 14),
                ),
              ],
            ),
            child: TrackArtwork(
              url: track.artworkUrl,
              size: size,
              borderRadius: 28,
              heroTag: 'senritsu_active_artwork',
            ),
          ),
        ),
      ),
    );
  }
}

class _UtilityPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _UtilityPill({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    return BounceTap(
      pressedScale: 0.92,
      haptic: false,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        decoration: BoxDecoration(
          color: active
              ? c.accentPrimary.withValues(alpha: 0.22)
              : c.cardGlass,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: active
                ? c.accentPrimary.withValues(alpha: 0.6)
                : c.cardBorder,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: active ? c.accentPrimary : c.inkSecondary,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: AppTheme.bodyFont(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: active ? c.accentPrimary : c.inkSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
