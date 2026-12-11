import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_theme.dart';
import '../../data/models/lyric_line.dart';
import '../../state/player_controller.dart';

/// Index of the last line whose timestamp is at or before [pos], or -1.
int findActiveLyricIndex(List<LyricLine> lines, Duration pos) {
  int active = -1;
  for (int i = 0; i < lines.length; i++) {
    if (pos >= lines[i].timestamp) {
      active = i;
    } else {
      break;
    }
  }
  return active;
}

/// Crisp Apple Music-style synced karaoke lyrics view:
/// - Immediately highlights & scrolls to active line on mount and seeks
/// - Bright, sharp active line; clearly stepped inactive line opacity (no muddy blur)
/// - Optional 1-to-1 Romanized reading below each line
/// - Tap any line to seek immediately
/// - Listens to player position directly so only line changes rebuild the list
class SyncedLyricsView extends ConsumerStatefulWidget {
  final LyricsResult lyrics;
  final bool isLoading;
  final ValueChanged<Duration> onSeek;
  final bool showRomanized;
  final VoidCallback? onToggleRomanized;
  final bool showFloatingRomajiToggle;

  const SyncedLyricsView({
    super.key,
    required this.lyrics,
    required this.isLoading,
    required this.onSeek,
    this.showRomanized = true,
    this.onToggleRomanized,
    this.showFloatingRomajiToggle = true,
  });

  @override
  ConsumerState<SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends ConsumerState<SyncedLyricsView> {
  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _lineKeys = {};
  int _activeIndex = -1;
  bool _userDragging = false;
  Timer? _resumeAutoScrollTimer;
  Duration _position = Duration.zero;

  @override
  void initState() {
    super.initState();
    _position = ref.read(playerControllerProvider).position;
    if (widget.lyrics.hasSynced) {
      _activeIndex = findActiveLyricIndex(widget.lyrics.synced, _position);
      if (_activeIndex >= 0) {
        WidgetsBinding.instance
            .addPostFrameCallback((_) => _jumpToActive(animate: false));
      }
    }
    ref.listenManual<Duration>(
      playerControllerProvider.select((s) => s.position),
      (_, next) {
        final jumpedFar = (next - _position).abs().inSeconds >= 3;
        _position = next;
        if (_syncActiveLine(jumpedFar: jumpedFar)) setState(() {});
      },
    );
  }

  @override
  void didUpdateWidget(covariant SyncedLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncActiveLine(jumpedFar: false);
  }

  bool _syncActiveLine({required bool jumpedFar}) {
    if (!widget.lyrics.hasSynced) return false;
    final idx = findActiveLyricIndex(widget.lyrics.synced, _position);
    if (idx == _activeIndex && !jumpedFar) return false;
    _activeIndex = idx;
    if (jumpedFar) _userDragging = false;
    if (!_userDragging && idx >= 0) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _jumpToActive(animate: true));
    }
    return true;
  }

  void _jumpToActive({required bool animate}) {
    if (!mounted || _activeIndex < 0) return;
    final key = _lineKeys[_activeIndex];
    final ctx = key?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.34,
        duration: animate ? const Duration(milliseconds: 440) : Duration.zero,
        curve: Curves.easeOutCubic,
      );
      return;
    }

    if (_scrollController.hasClients) {
      final est = (_activeIndex * 74.0 - 110.0).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.jumpTo(est);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _activeIndex < 0) return;
        final builtCtx = _lineKeys[_activeIndex]?.currentContext;
        if (builtCtx != null) {
          Scrollable.ensureVisible(
            builtCtx,
            alignment: 0.34,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
          );
        }
      });
    }
  }

  void _onUserScroll() {
    _userDragging = true;
    _resumeAutoScrollTimer?.cancel();
    _resumeAutoScrollTimer = Timer(const Duration(seconds: 4), () {
      _userDragging = false;
      if (mounted && _activeIndex >= 0) {
        _jumpToActive(animate: true);
      }
    });
  }

  @override
  void dispose() {
    _resumeAutoScrollTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  static TextStyle _fade(TextStyle style, double opacity) {
    final color = style.color!;
    return style.copyWith(color: color.withValues(alpha: color.a * opacity));
  }

  Widget _buildRomajiBadge(BuildContext context) {
    final c = context.senritsu;
    final active = widget.showRomanized;
    return Positioned(
      top: 8,
      right: 20,
      child: GestureDetector(
        onTap: () {
          HapticFeedback.selectionClick();
          widget.onToggleRomanized?.call();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            color: active
                ? c.accentPrimary.withValues(alpha: 0.22)
                : c.pillBg.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active ? c.accentPrimary : c.hairline,
            ),
          ),
          child: Text(
            active ? 'Romaji' : 'Romaji off',
            style: AppTheme.bodyFont(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: active ? c.accentPrimary : c.inkSecondary,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final showFloating = widget.showFloatingRomajiToggle &&
        widget.lyrics.hasAnyRomanized &&
        widget.onToggleRomanized != null;

    if (widget.isLoading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: c.accentPrimary,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Searching for lyrics...',
              style: AppTheme.bodyFont(color: c.inkSecondary, fontSize: 13),
            ),
          ],
        ),
      );
    }

    if (widget.lyrics.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '無言',
                style: AppTheme.editorialFont(
                  fontSize: 36,
                  color: c.inkMuted.withValues(alpha: 0.42),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'No lyrics available for this track',
                textAlign: TextAlign.center,
                style: AppTheme.bodyFont(color: c.inkSecondary, fontSize: 14),
              ),
            ],
          ),
        ),
      );
    }

    if (!widget.lyrics.hasSynced && widget.lyrics.plain != null) {
      final textToShow =
          (widget.showRomanized && widget.lyrics.romanizedPlain != null)
              ? widget.lyrics.romanizedPlain!
              : widget.lyrics.plain!;
      return Stack(
        children: [
          ShaderMask(
            shaderCallback: (bounds) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
              stops: [0.0, 0.06, 0.90, 1.0],
            ).createShader(bounds),
            blendMode: BlendMode.dstIn,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(26, showFloating ? 44 : 24, 26, 40),
              child: Text(
                textToShow,
                style: AppTheme.bodyFont(
                  fontSize: 16,
                  height: 1.75,
                  color: c.inkPrimary.withValues(alpha: 0.90),
                ),
              ),
            ),
          ),
          if (showFloating) _buildRomajiBadge(context),
        ],
      );
    }

    final lines = widget.lyrics.synced;
    return Stack(
      children: [
        NotificationListener<UserScrollNotification>(
          onNotification: (_) {
            _onUserScroll();
            return false;
          },
          child: ShaderMask(
            shaderCallback: (bounds) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
              stops: [0.0, 0.09, 0.87, 1.0],
            ).createShader(bounds),
            blendMode: BlendMode.dstIn,
            child: ListView.builder(
              controller: _scrollController,
              padding: EdgeInsets.fromLTRB(26, showFloating ? 52 : 28, 26, 128),
              itemCount: lines.length,
              itemBuilder: (context, index) {
                final line = lines[index];
                final isActive = index == _activeIndex;
                final distance =
                    (_activeIndex < 0) ? 1 : (index - _activeIndex).abs();
                final key = _lineKeys.putIfAbsent(index, () => GlobalKey());
                final showRomLine = widget.showRomanized &&
                    line.romanized != null &&
                    line.romanized!.isNotEmpty;
                final opacity =
                    isActive ? 1.0 : (distance == 1 ? 0.50 : 0.27);
                final lineStyle = AppTheme.displayFont(
                  fontSize: isActive ? 21 : 17.5,
                  fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                  height: 1.38,
                  color: isActive ? c.inkPrimary : c.inkSecondary,
                );
                final romStyle = showRomLine
                    ? AppTheme.bodyFont(
                        fontSize: isActive ? 13.5 : 12,
                        fontWeight:
                            isActive ? FontWeight.w500 : FontWeight.w400,
                        height: 1.34,
                        color: isActive
                            ? c.accentPrimary.withValues(alpha: 0.95)
                            : c.inkMuted,
                      )
                    : null;

                final textWidget = TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: opacity, end: opacity),
                  duration: const Duration(milliseconds: 260),
                  builder: (context, o, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        line.text.isEmpty ? '• • •' : line.text,
                        style: _fade(lineStyle, o),
                      ),
                      if (romStyle != null) ...[
                        const SizedBox(height: 3),
                        Text(line.romanized!, style: _fade(romStyle, o)),
                      ],
                    ],
                  ),
                );

                return GestureDetector(
                  key: key,
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    HapticFeedback.lightImpact();
                    _userDragging = false;
                    widget.onSeek(line.timestamp);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: AnimatedScale(
                      scale: isActive ? 1.0 : 0.97,
                      alignment: Alignment.centerLeft,
                      duration: const Duration(milliseconds: 260),
                      curve: Curves.easeOutCubic,
                      child: textWidget,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        if (showFloating) _buildRomajiBadge(context),
      ],
    );
  }
}
