import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/theme/app_theme.dart';
import '../../data/models/lyric_line.dart';

/// Crisp Apple Music-style synced karaoke lyrics view:
/// - Immediately highlights & scrolls to active line on mount AND after -15s/+15s seeks
/// - Bright, sharp active line; clean softly dimmed inactive lines (no muddy blur)
/// - Optional 1-to-1 Romanized reading (Japanese Romaji / Korean / Chinese Pinyin) below each line
/// - Tap any line to seek immediately
class SyncedLyricsView extends StatefulWidget {
  final LyricsResult lyrics;
  final bool isLoading;
  final Duration position;
  final ValueChanged<Duration> onSeek;
  final bool showRomanized;
  final VoidCallback? onToggleRomanized;

  const SyncedLyricsView({
    super.key,
    required this.lyrics,
    required this.isLoading,
    required this.position,
    required this.onSeek,
    this.showRomanized = true,
    this.onToggleRomanized,
  });

  @override
  State<SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends State<SyncedLyricsView> {
  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _lineKeys = {};
  int _activeIndex = -1;
  bool _userDragging = false;
  Timer? _resumeAutoScrollTimer;

  @override
  void initState() {
    super.initState();
    if (widget.lyrics.hasSynced) {
      _activeIndex = _findActiveIndex(widget.lyrics.synced, widget.position);
      if (_activeIndex >= 0) {
        WidgetsBinding.instance
            .addPostFrameCallback((_) => _jumpToActive(animate: false));
      }
    }
  }

  @override
  void didUpdateWidget(covariant SyncedLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.lyrics.hasSynced) {
      final idx = _findActiveIndex(widget.lyrics.synced, widget.position);
      final jumpedFar =
          (widget.position - oldWidget.position).abs().inSeconds >= 3;
      if (idx != _activeIndex || jumpedFar) {
        _activeIndex = idx;
        if (jumpedFar) _userDragging = false;
        if (!_userDragging && idx >= 0) {
          WidgetsBinding.instance
              .addPostFrameCallback((_) => _jumpToActive(animate: true));
        }
      }
    }
  }

  int _findActiveIndex(List<LyricLine> lines, Duration pos) {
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
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active ? c.accentPrimary : c.cardBorder,
            ),
          ),
          child: Text(
            active ? 'あ→A  Romaji' : 'あ→A  Off',
            style: AppTheme.monoFont(
              fontSize: 10.5,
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
              'Mencari lirik...',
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
                style: AppTheme.displayFont(
                  fontSize: 34,
                  color: c.inkMuted.withValues(alpha: 0.45),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Lirik belum tersedia untuk lagu ini',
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
          SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 42, 24, 24),
            child: Text(
              textToShow,
              style: AppTheme.bodyFont(
                fontSize: 16.5,
                height: 1.72,
                color: c.inkPrimary.withValues(alpha: 0.88),
              ),
            ),
          ),
          if (widget.lyrics.hasAnyRomanized && widget.onToggleRomanized != null)
            _buildRomajiBadge(context),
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
              stops: [0.0, 0.10, 0.88, 1.0],
            ).createShader(bounds),
            blendMode: BlendMode.dstIn,
            child: ListView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.fromLTRB(24, 52, 24, 120),
              itemCount: lines.length,
              itemBuilder: (context, index) {
                final line = lines[index];
                final isActive = index == _activeIndex;
                final distance =
                    (_activeIndex < 0) ? 1 : (index - _activeIndex).abs();
                final blurAmount =
                    isActive ? 0.0 : (distance * 0.25).clamp(0.0, 0.65);
                final key = _lineKeys.putIfAbsent(index, () => GlobalKey());
                final showRomLine = widget.showRomanized &&
                    line.romanized != null &&
                    line.romanized!.isNotEmpty;

                Widget textWidget = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      line.text.isEmpty ? '• • •' : line.text,
                      style: AppTheme.displayFont(
                        fontSize: isActive ? 22 : 18.5,
                        fontWeight:
                            isActive ? FontWeight.w700 : FontWeight.w500,
                        height: 1.35,
                        color: isActive ? c.inkPrimary : c.inkSecondary,
                      ),
                    ),
                    if (showRomLine) ...[
                      const SizedBox(height: 3),
                      Text(
                        line.romanized!,
                        style: AppTheme.bodyFont(
                          fontSize: isActive ? 14 : 12.5,
                          fontWeight:
                              isActive ? FontWeight.w600 : FontWeight.w400,
                          height: 1.32,
                          color: isActive
                              ? c.accentPrimary.withValues(alpha: 0.94)
                              : c.inkMuted,
                        ),
                      ),
                    ],
                  ],
                );

                if (blurAmount > 0.05) {
                  textWidget = ImageFiltered(
                    imageFilter: ImageFilter.blur(
                      sigmaX: blurAmount,
                      sigmaY: blurAmount,
                    ),
                    child: textWidget,
                  );
                }

                return GestureDetector(
                  key: key,
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    HapticFeedback.lightImpact();
                    _userDragging = false;
                    widget.onSeek(line.timestamp);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    child: AnimatedScale(
                      scale: isActive ? 1.02 : 0.97,
                      alignment: Alignment.centerLeft,
                      duration: const Duration(milliseconds: 280),
                      curve: Curves.easeOutCubic,
                      child: AnimatedOpacity(
                        opacity:
                            isActive ? 1.0 : (distance == 1 ? 0.56 : 0.36),
                        duration: const Duration(milliseconds: 280),
                        child: textWidget,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        if (widget.lyrics.hasAnyRomanized && widget.onToggleRomanized != null)
          _buildRomajiBadge(context),
      ],
    );
  }
}
