import 'dart:math' as math;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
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
  final style = ProviderScope.containerOf(context, listen: false)
      .read(themeControllerProvider)
      .backgroundStyle;
  Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: style != BackgroundStyle.customPhoto,
      transitionDuration: const Duration(milliseconds: 360),
      reverseTransitionDuration: const Duration(milliseconds: 280),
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
    final isLiked = ref.watch(
      libraryControllerProvider.select(
        (s) => track != null && s.isLiked(track.id),
      ),
    );
    final c = context.senritsu;
    final isDark = context.isDarkTheme;

    if (track == null) {
      return const Scaffold(body: Center(child: Text('No track playing')));
    }

    final bgColors = themeSettings.backgroundStyle == BackgroundStyle.albumFluid
        ? (isDark ? albumDarkPalette : albumLightPalette)
        : themeSettings.backgroundStyle.presetColors(isDark);

    final isImmersive = _immersiveCover && !_showLyrics;
    final primaryInk = isImmersive ? const Color(0xFFF4EFE6) : c.inkPrimary;
    final secondaryInk =
        isImmersive ? const Color(0xFFD2CBBF) : c.inkSecondary;
    final mutedInk = isImmersive ? const Color(0xFFA7A095) : c.inkMuted;
    final sourceLabel =
        track.source == TrackSource.spotify ? 'Spotify' : 'YouTube Music';
    final romanizedTitle = watchRomanizedTitle(
      ref,
      track.title,
      contextHint: track.artist,
    );

    final overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarContrastEnforced: false,
      statusBarBrightness:
          (isDark || isImmersive) ? Brightness.dark : Brightness.light,
      statusBarIconBrightness:
          (isDark || isImmersive) ? Brightness.light : Brightness.dark,
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Scaffold(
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
                // Full-bleed immersive cover backdrop with high-contrast top & bottom scrims
                IgnorePointer(
                  ignoring: !isImmersive,
                  child: AnimatedOpacity(
                    opacity: isImmersive ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 380),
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
                                Color(0xA80A0C12),
                                Color(0x520A0C12),
                                Color(0x160A0C12),
                                Color(0xB80C0E16),
                                Color(0xF50B0D14),
                                Color(0xFF0A0C12),
                              ],
                              stops: [0.0, 0.16, 0.34, 0.57, 0.78, 1.0],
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
                      const SizedBox(height: 6),
                      // Native iOS sheet grabber
                      Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: primaryInk.withValues(alpha: 0.24),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      // Header swaps to docked track bar + Romaji toggle while viewing Lyrics
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          _showLyrics ? 20 : 12,
                          8,
                          12,
                          _showLyrics ? 4 : 0,
                        ),
                        child: _showLyrics
                            ? _LyricsDockedHeader(
                                track: track,
                                primaryInk: primaryInk,
                                secondaryInk: secondaryInk,
                                hasRomanized: lyrics.hasAnyRomanized,
                                showRomanized: themeSettings.showRomanized,
                                onCollapseLyrics: () {
                                  HapticFeedback.selectionClick();
                                  setState(() => _showLyrics = false);
                                },
                                onToggleRomanized: () {
                                  HapticFeedback.selectionClick();
                                  ref
                                      .read(themeControllerProvider.notifier)
                                      .setShowRomanized(
                                        !themeSettings.showRomanized,
                                      );
                                },
                                onMore: () =>
                                    showTrackOptionsSheet(context, ref, track),
                              )
                            : SizedBox(
                                height: 46,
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
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 56,
                                      ),
                                      child: Text(
                                        'Up Next · $sourceLabel',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppTheme.bodyFont(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w500,
                                          color: secondaryInk,
                                        ),
                                      ),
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
                                                size: 21,
                                              ),
                                              onPressed: () {
                                                HapticFeedback.lightImpact();
                                                ref
                                                    .read(
                                                      libraryControllerProvider
                                                          .notifier,
                                                    )
                                                    .toggleLike(track);
                                              },
                                            ),
                                          IconButton(
                                            icon: Icon(
                                              ReiconIcons.moreH,
                                              color: primaryInk,
                                            ),
                                            onPressed: () =>
                                                showTrackOptionsSheet(
                                              context,
                                              ref,
                                              track,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                      ),

                      // Main center region: Cover Artwork, Immersive Spacer, or Synced Lyrics
                      Expanded(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 300),
                          switchInCurve: Curves.easeOutCubic,
                          switchOutCurve: Curves.easeInCubic,
                          child: _showLyrics
                              ? SyncedLyricsView(
                                  key: const ValueKey('lyrics'),
                                  lyrics: lyrics,
                                  isLoading: isLoadingLyrics,
                                  showRomanized: themeSettings.showRomanized,
                                  showFloatingRomajiToggle: false,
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

                      // Track title, artist & actions (hidden in Lyrics mode because header holds it)
                      if (!_showLyrics)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(26, 6, 16, 4),
                          child: isImmersive
                              ? _buildCenteredTrackInfo(
                                  context,
                                  track: track,
                                  romanizedTitle: romanizedTitle,
                                  primaryInk: primaryInk,
                                  secondaryInk: secondaryInk,
                                  accent: c.accentPrimary,
                                )
                              : _buildSplitTrackInfo(
                                  context,
                                  track: track,
                                  romanizedTitle: romanizedTitle,
                                  isLiked: isLiked,
                                  primaryInk: primaryInk,
                                  secondaryInk: secondaryInk,
                                  c: c,
                                ),
                        ),

                      // Slim tactile scrubber & elapsed / remaining tabular timestamps
                      _SeekBar(
                        activeInk: primaryInk,
                        mutedInk: mutedInk,
                      ),

                      SizedBox(height: _showLyrics ? 4 : 8),

                      // Transport controls (5 spacious targets on cover; quiet 3-button bar on lyrics)
                      if (_showLyrics)
                        _buildLyricsTransport(
                          isDark: isDark,
                          isPlaying: isPlaying,
                          isResolving: isResolving,
                          isBuffering: isBuffering,
                          primaryInk: primaryInk,
                          c: c,
                        )
                      else
                        _buildMainTransport(
                          isDark: isDark,
                          isImmersive: isImmersive,
                          isPlaying: isPlaying,
                          isResolving: isResolving,
                          isBuffering: isBuffering,
                          shuffle: shuffle,
                          repeatMode: repeatMode,
                          primaryInk: primaryInk,
                          mutedInk: mutedInk,
                          c: c,
                        ),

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

                      SizedBox(height: _showLyrics ? 12 : 18),

                      // Borderless 4-icon bottom utility dock
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                        child: Row(
                          children: [
                            Expanded(
                              child: _UtilityAction(
                                icon: ReiconIcons.text,
                                label: 'Lyrics',
                                active: _showLyrics,
                                inactiveColor: mutedInk,
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  setState(() {
                                    _showLyrics = !_showLyrics;
                                    if (_showLyrics) _immersiveCover = false;
                                  });
                                },
                              ),
                            ),
                            Expanded(
                              child: _UtilityAction(
                                icon: ReiconIcons.arrowSwapHorizontal,
                                label: 'Match',
                                active: false,
                                inactiveColor: mutedInk,
                                onTap: () => _openMatchSwitcher(context, track),
                              ),
                            ),
                            Expanded(
                              child: _UtilityAction(
                                icon: ReiconIcons.moonStars,
                                label: hasSleepTimer ? 'Timer' : 'Sleep',
                                active: hasSleepTimer,
                                inactiveColor: mutedInk,
                                onTap: () => _openSleepTimerSheet(context),
                              ),
                            ),
                            Expanded(
                              child: _UtilityAction(
                                icon: ReiconIcons.playlist,
                                label: 'Queue · $queueLength',
                                active: false,
                                inactiveColor: mutedInk,
                                onTap: () => _openQueueSheet(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCenteredTrackInfo(
    BuildContext context, {
    required Track track,
    required String? romanizedTitle,
    required Color primaryInk,
    required Color secondaryInk,
    required Color accent,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 10),
      child: Column(
        children: [
          Text(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: AppTheme.displayFont(
              fontSize: 25,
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
                color: accent.withValues(alpha: 0.92),
              ),
            ),
          ],
          const SizedBox(height: 4),
          GestureDetector(
            onTap: () => _openArtist(context, track),
            child: Text(
              track.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: AppTheme.bodyFont(
                fontSize: 14.5,
                fontWeight: FontWeight.w400,
                color: secondaryInk,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSplitTrackInfo(
    BuildContext context, {
    required Track track,
    required String? romanizedTitle,
    required bool isLiked,
    required Color primaryInk,
    required Color secondaryInk,
    required SenritsuColors c,
  }) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                track.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.displayFont(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: primaryInk,
                  height: 1.2,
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
                    color: c.accentPrimary.withValues(alpha: 0.88),
                  ),
                ),
              ],
              const SizedBox(height: 3),
              GestureDetector(
                onTap: () => _openArtist(context, track),
                child: Text(
                  track.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.bodyFont(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w400,
                    color: secondaryInk,
                  ),
                ),
              ),
            ],
          ),
        ),
        Builder(
          builder: (_) {
            final dl = ref.watch(downloadControllerProvider);
            final isOffline = dl.isDownloaded(track);
            final isDownloading = dl.isDownloading(track);
            return IconButton(
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              tooltip: isOffline ? 'Saved Offline' : 'Download Offline',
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
                          ? ReiconFilledIcons.checkCircle
                          : ReiconIcons.download,
                      color: isOffline ? c.accentSecondary : secondaryInk,
                      size: 21,
                    ),
              onPressed: isDownloading
                  ? null
                  : () async {
                      HapticFeedback.lightImpact();
                      if (isOffline) {
                        await ref
                            .read(downloadControllerProvider.notifier)
                            .removeDownload(track);
                      } else {
                        await ref
                            .read(downloadControllerProvider.notifier)
                            .downloadTrack(track);
                      }
                    },
            );
          },
        ),
        IconButton(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          icon: Icon(
            isLiked ? ReiconFilledIcons.heart : ReiconIcons.heart,
            color: isLiked ? c.accentSecondary : secondaryInk,
            size: 24,
          )
              .animate(target: isLiked ? 1 : 0)
              .scale(
                begin: const Offset(1, 1),
                end: const Offset(1.16, 1.16),
                duration: 160.ms,
              )
              .then()
              .scale(
                begin: const Offset(1.16, 1.16),
                end: const Offset(1, 1),
                duration: 160.ms,
              ),
          onPressed: () {
            HapticFeedback.lightImpact();
            ref.read(libraryControllerProvider.notifier).toggleLike(track);
          },
        ),
      ],
    );
  }

  Widget _buildMainTransport({
    required bool isDark,
    required bool isImmersive,
    required bool isPlaying,
    required bool isResolving,
    required bool isBuffering,
    required bool shuffle,
    required SenritsuRepeatMode repeatMode,
    required Color primaryInk,
    required Color mutedInk,
    required SenritsuColors c,
  }) {
    final playFg = (isDark || isImmersive)
        ? const Color(0xFF141620)
        : Colors.white;
    final repeatActive = repeatMode != SenritsuRepeatMode.off;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _TransportModeButton(
            icon: ReiconIcons.shuffle,
            active: shuffle,
            activeColor: c.accentPrimary,
            inactiveColor: mutedInk,
            onTap: () {
              HapticFeedback.selectionClick();
              ref.read(playerControllerProvider.notifier).toggleShuffle();
            },
          ),
          IconButton(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            icon: Icon(
              ReiconFilledIcons.skipPrev,
              size: 28,
              color: primaryInk,
            ),
            onPressed: () {
              HapticFeedback.lightImpact();
              ref.read(playerControllerProvider.notifier).skipToPrevious();
            },
          ),
          BounceTap(
            pressedScale: 0.90,
            haptic: false,
            onTap: () {
              HapticFeedback.mediumImpact();
              ref.read(playerControllerProvider.notifier).togglePlayPause();
            },
            child: Container(
              width: 66,
              height: 66,
              decoration: BoxDecoration(
                color: c.accentPrimary,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.22),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Center(
                child: isResolving || (isBuffering && !isPlaying)
                    ? SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          color: playFg,
                        ),
                      )
                    : Icon(
                        isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        size: 35,
                        color: playFg,
                      ),
              ),
            ),
          ),
          IconButton(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            icon: Icon(
              ReiconFilledIcons.skipNext,
              size: 28,
              color: primaryInk,
            ),
            onPressed: () {
              HapticFeedback.lightImpact();
              ref.read(playerControllerProvider.notifier).skipToNext();
            },
          ),
          _TransportModeButton(
            icon: repeatMode == SenritsuRepeatMode.one
                ? ReiconIcons.repeatOne
                : ReiconIcons.repeat,
            active: repeatActive,
            activeColor: c.accentPrimary,
            inactiveColor: mutedInk,
            onTap: () {
              HapticFeedback.selectionClick();
              ref.read(playerControllerProvider.notifier).cycleRepeatMode();
            },
          ),
        ],
      ),
    );
  }

  Widget _buildLyricsTransport({
    required bool isDark,
    required bool isPlaying,
    required bool isResolving,
    required bool isBuffering,
    required Color primaryInk,
    required SenritsuColors c,
  }) {
    final playBg = primaryInk;
    final playFg = isDark ? const Color(0xFF141620) : const Color(0xFFFFFDF8);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          constraints: const BoxConstraints(minWidth: 52, minHeight: 52),
          icon: Icon(
            ReiconFilledIcons.skipPrev,
            size: 24,
            color: primaryInk.withValues(alpha: 0.90),
          ),
          onPressed: () {
            HapticFeedback.lightImpact();
            ref.read(playerControllerProvider.notifier).skipToPrevious();
          },
        ),
        const SizedBox(width: 26),
        BounceTap(
          pressedScale: 0.90,
          haptic: false,
          onTap: () {
            HapticFeedback.mediumImpact();
            ref.read(playerControllerProvider.notifier).togglePlayPause();
          },
          child: Container(
            width: 54,
            height: 54,
            decoration: BoxDecoration(
              color: playBg,
              shape: BoxShape.circle,
            ),
            child: Center(
              child: isResolving || (isBuffering && !isPlaying)
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.3,
                        color: playFg,
                      ),
                    )
                  : Icon(
                      isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: 29,
                      color: playFg,
                    ),
            ),
          ),
        ),
        const SizedBox(width: 26),
        IconButton(
          constraints: const BoxConstraints(minWidth: 52, minHeight: 52),
          icon: Icon(
            ReiconFilledIcons.skipNext,
            size: 24,
            color: primaryInk.withValues(alpha: 0.90),
          ),
          onPressed: () {
            HapticFeedback.lightImpact();
            ref.read(playerControllerProvider.notifier).skipToNext();
          },
        ),
      ],
    );
  }

  void _openArtist(BuildContext context, Track track) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ArtistScreen(
          artistName: track.artist.split(',').first.trim(),
          heroArtworkUrl: track.artworkUrl,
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
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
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
                'Sleep Timer',
                style: AppTheme.editorialFont(fontSize: 21, color: c.inkPrimary),
              ),
              const SizedBox(height: 8),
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
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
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
            final hasUpNext =
                currentIndex >= 0 && currentIndex < queue.length - 1;
            return Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 36,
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
                            'Up Next',
                            style: AppTheme.editorialFont(
                              fontSize: 20,
                              color: c.inkPrimary,
                            ),
                          ),
                          Text(
                            '${queue.length} track${queue.length == 1 ? '' : 's'} · drag to reorder',
                            style: AppTheme.bodyFont(
                              fontSize: 11.5,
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
                        color: c.groupSurface(context.isDarkTheme),
                        elevation: 10,
                        shadowColor: Colors.black.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(12),
                        child: child,
                      );
                    },
                    onReorderStart: (_) => HapticFeedback.mediumImpact(),
                    onReorderItem: (oldIndex, newIndex) {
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
                              ? c.accentPrimary.withValues(alpha: 0.13)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(12),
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
                                borderRadius: 8,
                              ),
                              if (isCurrent)
                                Container(
                                  width: 42,
                                  height: 42,
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.45),
                                    borderRadius: BorderRadius.circular(8),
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
                              color:
                                  isCurrent ? c.accentPrimary : c.inkPrimary,
                            ),
                          ),
                          subtitle: Text(
                            rom != null ? '$rom · ${item.artist}' : item.artist,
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
                                    size: 19,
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
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: SizedBox(
            height: 420,
            child: Column(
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
                  'Change Audio Source',
                  style:
                      AppTheme.editorialFont(fontSize: 20, color: c.inkPrimary),
                ),
                const SizedBox(height: 4),
                Text(
                  'Pick the YouTube audio version that fits best — your choice is saved.',
                  style:
                      AppTheme.bodyFont(fontSize: 12.5, color: c.inkSecondary),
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
                              borderRadius: 8,
                            ),
                            title: Text(
                              alt.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '${alt.artist} · ${formatDuration(alt.duration)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: isSelected
                                ? Icon(
                                    ReiconFilledIcons.checkCircle,
                                    color: c.accentPrimary,
                                  )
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

/// Docked compact header shown in Lyrics mode so the Romaji toggle never
/// overlaps scrolling lyrics.
class _LyricsDockedHeader extends StatelessWidget {
  final Track track;
  final Color primaryInk;
  final Color secondaryInk;
  final bool hasRomanized;
  final bool showRomanized;
  final VoidCallback onCollapseLyrics;
  final VoidCallback onToggleRomanized;
  final VoidCallback onMore;

  const _LyricsDockedHeader({
    required this.track,
    required this.primaryInk,
    required this.secondaryInk,
    required this.hasRomanized,
    required this.showRomanized,
    required this.onCollapseLyrics,
    required this.onToggleRomanized,
    required this.onMore,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final isDark = context.isDarkTheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(
        children: [
          GestureDetector(
            onTap: onCollapseLyrics,
            child: TrackArtwork(
              url: track.artworkUrl,
              size: 40,
              borderRadius: 8,
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onCollapseLyrics,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.displayFont(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      color: primaryInk,
                      height: 1.2,
                    ),
                  ),
                  Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.bodyFont(
                      fontSize: 12,
                      fontWeight: FontWeight.w400,
                      color: secondaryInk,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (hasRomanized) ...[
            const SizedBox(width: 8),
            GestureDetector(
              onTap: onToggleRomanized,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                decoration: BoxDecoration(
                  color: showRomanized
                      ? c.accentPrimary.withValues(alpha: 0.22)
                      : c.tonalFill(isDark),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: showRomanized
                        ? c.accentPrimary.withValues(alpha: 0.52)
                        : Colors.transparent,
                  ),
                ),
                child: Text(
                  'Romaji',
                  style: AppTheme.bodyFont(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: showRomanized ? c.accentPrimary : secondaryInk,
                  ),
                ),
              ),
            ),
          ],
          IconButton(
            constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
            icon: Icon(ReiconIcons.moreH, color: primaryInk),
            onPressed: onMore,
          ),
        ],
      ),
    );
  }
}

class _TransportModeButton extends StatelessWidget {
  final IconData icon;
  final bool active;
  final Color activeColor;
  final Color inactiveColor;
  final VoidCallback onTap;

  const _TransportModeButton({
    required this.icon,
    required this.active,
    required this.activeColor,
    required this.inactiveColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 48,
        height: 48,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox(height: 4),
            Icon(
              icon,
              size: 19.5,
              color: active ? activeColor : inactiveColor,
            ),
            const SizedBox(height: 4),
            AnimatedOpacity(
              opacity: active ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 180),
              child: Container(
                width: 4,
                height: 4,
                decoration: BoxDecoration(
                  color: activeColor,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Seek slider + elapsed / remaining tabular timestamps.
class _SeekBar extends ConsumerStatefulWidget {
  final Color activeInk;
  final Color mutedInk;

  const _SeekBar({
    required this.activeInk,
    required this.mutedInk,
  });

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
    final remainingMs = (duration.inMilliseconds - currentMs.round())
        .clamp(0, duration.inMilliseconds);

    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: Column(
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: widget.activeInk.withValues(alpha: 0.90),
                inactiveTrackColor: widget.activeInk.withValues(alpha: 0.18),
                thumbColor: widget.activeInk,
                overlayColor: widget.activeInk.withValues(alpha: 0.14),
                trackHeight: 3.5,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 15),
              ),
              child: Slider(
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
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    formatDuration(Duration(milliseconds: currentMs.round())),
                    style: AppTheme.monoFont(
                      fontSize: 10.5,
                      color: widget.mutedInk,
                    ),
                  ),
                  Text(
                    duration > Duration.zero
                        ? '-${formatDuration(Duration(milliseconds: remainingMs))}'
                        : '0:00',
                    style: AppTheme.monoFont(
                      fontSize: 10.5,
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

/// Live 2-line lyric peek for immersive mode; rebuilds only when active index flips.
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
        padding: const EdgeInsets.fromLTRB(28, 12, 28, 2),
        child: Column(
          children: [
            Text(
              peek.first,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: AppTheme.displayFont(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: primaryInk.withValues(alpha: 0.82),
              ),
            ),
            if (peek.length > 1)
              Text(
                peek[1],
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: AppTheme.displayFont(
                  fontSize: 13,
                  fontWeight: FontWeight.w400,
                  color: secondaryInk.withValues(alpha: 0.52),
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
    final isDark = context.isDarkTheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final available =
            math.min(constraints.maxWidth - 48, constraints.maxHeight - 20);
        final size = available <= 0 ? 0.0 : available.clamp(0.0, 356.0);
        if (size < 48) return const SizedBox.shrink();
        return Center(
          child: BounceTap(
            pressedScale: 0.97,
            haptic: false,
            onTap: onTap,
            child: AnimatedScale(
              scale: isPlaying ? 1.0 : 0.92,
              duration: const Duration(milliseconds: 380),
              curve: Curves.easeOutCubic,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 380),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isDark
                            ? (isPlaying ? 0.44 : 0.28)
                            : (isPlaying ? 0.20 : 0.12),
                      ),
                      blurRadius: isPlaying ? 32 : 18,
                      offset: Offset(0, isPlaying ? 16 : 10),
                    ),
                  ],
                ),
                child: TrackArtwork(
                  url: track.artworkUrl,
                  size: size,
                  borderRadius: 16,
                  heroTag: 'senritsu_active_artwork',
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _UtilityAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final Color inactiveColor;
  final VoidCallback onTap;

  const _UtilityAction({
    required this.icon,
    required this.label,
    required this.active,
    required this.inactiveColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final fg = active ? c.accentPrimary : inactiveColor;
    return BounceTap(
      pressedScale: 0.92,
      haptic: false,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
        decoration: BoxDecoration(
          color: active
              ? c.accentPrimary.withValues(alpha: 0.16)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(11),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 19, color: fg),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.bodyFont(
                fontSize: 10.5,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
