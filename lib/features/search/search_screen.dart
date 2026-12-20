import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reicons/reicons.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_card.dart';
import '../../data/models/track.dart';
import '../../data/services/spotify_service.dart';
import '../../data/storage/local_storage.dart';
import '../../state/library_controller.dart';
import '../../state/player_controller.dart';
import '../../state/providers.dart';

enum _SearchFilter { all, ytMusic, spotify }

class SearchScreen extends ConsumerStatefulWidget {
  final String? initialQuery;
  final VoidCallback? onInitialQueryConsumed;

  const SearchScreen({
    super.key,
    this.initialQuery,
    this.onInitialQueryConsumed,
  });

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final TextEditingController _controller = TextEditingController();
  _SearchFilter _filter = _SearchFilter.all;
  List<Track> _results = [];
  bool _isLoading = false;
  String? _statusMessage;
  SpotifyUrlInfo? _detectedSpotifyLink;
  // The query the visible results came from; null for Spotify link results.
  String? _resultsQuery;
  bool _showingPlaylist = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialQuery;
    if (initial != null && initial.isNotEmpty) {
      _controller.text = initial;
      widget.onInitialQueryConsumed?.call();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _performSearch(initial);
      });
    }
  }

  @override
  void didUpdateWidget(covariant SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialQuery != null &&
        widget.initialQuery != oldWidget.initialQuery &&
        widget.initialQuery!.isNotEmpty) {
      final query = widget.initialQuery!;
      _controller.text = query;
      widget.onInitialQueryConsumed?.call();
      _performSearch(query);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _performSearch(String raw) async {
    final query = raw.trim();
    if (query.isEmpty) return;

    final spLink = SpotifyService.parseSpotifyUrl(query);
    if (spLink != null) {
      await _handleSpotifyUrl(spLink);
      return;
    }

    unawaited(
      ref.read(libraryControllerProvider.notifier).recordSearchQuery(query),
    );
    setState(() {
      _isLoading = true;
      _statusMessage = null;
      _detectedSpotifyLink = null;
    });

    try {
      final innerTube = ref.read(innerTubeServiceProvider);
      final spotify = ref.read(spotifyServiceProvider);
      final spDc = ref.read(libraryControllerProvider).spotifySpDc;

      final futures = <Future<List<Track>>>[];
      if (_filter == _SearchFilter.all || _filter == _SearchFilter.ytMusic) {
        futures.add(innerTube.searchSongs(query, limit: 15));
      }
      if (_filter == _SearchFilter.all || _filter == _SearchFilter.spotify) {
        futures.add(spotify.searchTracks(query, spDc: spDc, limit: 12));
      }

      final batches = await Future.wait(futures);
      final merged = <Track>[];
      final maxLen = batches.fold<int>(0, (m, b) => b.length > m ? b.length : m);
      for (int i = 0; i < maxLen; i++) {
        for (final batch in batches) {
          if (i < batch.length) merged.add(batch[i]);
        }
      }

      if (mounted) {
        setState(() {
          _results = merged;
          _resultsQuery = query;
          _showingPlaylist = false;
          _isLoading = false;
          if (merged.isEmpty && _statusMessage == null) {
            _statusMessage = 'No results for "$query".';
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _statusMessage = 'Search error: $e';
        });
      }
    }
  }

  Future<void> _handleSpotifyUrl(SpotifyUrlInfo info) async {
    setState(() {
      _isLoading = true;
      _statusMessage = null;
    });
    final spotify = ref.read(spotifyServiceProvider);
    final spDc = ref.read(libraryControllerProvider).spotifySpDc;

    try {
      if (info.type == 'track') {
        final track = await spotify.fetchPublicTrack(info.id, spDc: spDc);
        if (mounted) {
          setState(() {
            _isLoading = false;
            _results = track != null ? [track] : [];
            _resultsQuery = null;
            _showingPlaylist = false;
            if (track == null) {
              _statusMessage = "Couldn't read that Spotify track link.";
            }
          });
        }
      } else {
        final playlist = await spotify.fetchPublicPlaylist(info.id, spDc: spDc);
        if (mounted) {
          if (playlist != null) {
            await ref
                .read(libraryControllerProvider.notifier)
                .saveImportedPlaylist(playlist);
            if (!mounted) return;
            setState(() {
              _isLoading = false;
              _results = playlist.tracks;
              _resultsQuery = null;
              _showingPlaylist = true;
              _statusMessage =
                  'Imported "${playlist.name}" (${playlist.tracks.length} tracks) to Library.';
            });
          } else {
            setState(() {
              _isLoading = false;
              _statusMessage =
                  "Couldn't import the Spotify playlist. Make sure it's public.";
            });
          }
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _statusMessage = 'Spotify import error: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final isDark = context.isDarkTheme;
    final spConnected = ref.watch(
      libraryControllerProvider.select((s) => s.spotifyConnected),
    );
    final history = ref.watch(
      libraryControllerProvider.select((s) => s.searchHistory),
    );

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      'Search',
                      style: AppTheme.editorialFont(
                        fontSize: 31,
                        fontWeight: FontWeight.w700,
                        color: c.inkPrimary,
                        height: 1.08,
                      ),
                    ),
                    const Spacer(),
                    if (_results.isNotEmpty && !_isLoading)
                      Text(
                        '${_results.length} result${_results.length == 1 ? '' : 's'}',
                        style: AppTheme.monoFont(
                          fontSize: 11,
                          color: c.inkMuted,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                // Borderless 40pt filled iOS search field
                Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: c.fieldFill(isDark),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Icon(
                        ReiconIcons.search,
                        size: 17,
                        color: c.inkMuted,
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: TextField(
                          controller: _controller,
                          textInputAction: TextInputAction.search,
                          cursorColor: c.accentPrimary,
                          style: AppTheme.bodyFont(
                            color: c.inkPrimary,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w500,
                            height: 1.2,
                          ),
                          onChanged: (val) {
                            setState(() {
                              _detectedSpotifyLink =
                                  SpotifyService.parseSpotifyUrl(val);
                              if (val.isEmpty) {
                                _results = [];
                                _statusMessage = null;
                              }
                            });
                          },
                          onSubmitted: _performSearch,
                          decoration: InputDecoration.collapsed(
                            hintText: 'Tracks, artists, or Spotify link...',
                            hintStyle: AppTheme.bodyFont(
                              color: c.inkMuted,
                              fontSize: 14,
                              fontWeight: FontWeight.w400,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ),
                      if (_controller.text.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            _controller.clear();
                            setState(() {
                              _results = [];
                              _detectedSpotifyLink = null;
                              _statusMessage = null;
                            });
                          },
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Container(
                              width: 18,
                              height: 18,
                              decoration: BoxDecoration(
                                color: c.inkMuted.withValues(alpha: 0.36),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.close_rounded,
                                size: 12,
                                color: c.baseBg,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                // Full-width iOS segmented control with official brand icons
                SenritsuSegmentedControl<_SearchFilter>(
                  height: 34,
                  selected: _filter,
                  onChanged: _setFilter,
                  segments: [
                    const SenritsuSegment(
                      value: _SearchFilter.all,
                      child: Text('All'),
                    ),
                    const SenritsuSegment(
                      value: _SearchFilter.ytMusic,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          BrandSourceIcon(
                            source: TrackSource.youtubeMusic,
                            size: 13.5,
                          ),
                          SizedBox(width: 5.5),
                          Text('YT Music'),
                        ],
                      ),
                    ),
                    SenritsuSegment(
                      value: _SearchFilter.spotify,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const BrandSourceIcon(
                            source: TrackSource.spotify,
                            size: 13.5,
                          ),
                          const SizedBox(width: 5.5),
                          const Text('Spotify'),
                          if (spConnected) ...[
                            const SizedBox(width: 5),
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: isDark
                                    ? const Color(0xFF1ED760)
                                    : const Color(0xFF1A9E4A),
                                shape: BoxShape.circle,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          if (_detectedSpotifyLink != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Material(
                color: c.tonalFill(isDark),
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _handleSpotifyUrl(_detectedSpotifyLink!),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    child: Row(
                      children: [
                        const BrandSourceIcon(
                          source: TrackSource.spotify,
                          size: 18,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _detectedSpotifyLink!.type == 'playlist'
                                ? 'Spotify playlist detected — tap to import.'
                                : 'Spotify track detected — tap to load & play.',
                            style: AppTheme.bodyFont(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: c.inkPrimary,
                            ),
                          ),
                        ),
                        Icon(
                          ReiconIcons.arrowRight,
                          size: 16,
                          color: c.spotifyGreen,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

          if (_statusMessage != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Text(
                _statusMessage!,
                style: AppTheme.bodyFont(fontSize: 12.5, color: c.inkSecondary),
              ),
            ),

          Expanded(
            child: _isLoading
                ? Center(
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: c.accentPrimary,
                    ),
                  )
                : _results.isEmpty &&
                        _controller.text.isEmpty &&
                        history.isNotEmpty
                    ? _buildHistory(history)
                    : _results.isEmpty
                        ? Center(
                            child: Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(32, 0, 32, 120),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '探す',
                                    style: AppTheme.editorialFont(
                                      fontSize: 36,
                                      color: c.inkMuted.withValues(alpha: 0.38),
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    'Search YT Music or Spotify, or paste a Spotify track or playlist link above.',
                                    textAlign: TextAlign.center,
                                    style: AppTheme.bodyFont(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w400,
                                      color: c.inkSecondary,
                                      height: 1.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : ListView.separated(
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            padding: _listPadding(context),
                            itemCount: _results.length,
                            separatorBuilder: _divider,
                            itemBuilder: (context, index) {
                              final track = _results[index];
                              return TrackListTile(
                                track: track,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 7,
                                  horizontal: 8,
                                ),
                                onTap: () {
                                  ref
                                      .read(playerControllerProvider.notifier)
                                      .playTrack(
                                        track,
                                        contextQueue:
                                            _showingPlaylist ? _results : null,
                                      );
                                  unawaited(
                                    ref
                                        .read(
                                          libraryControllerProvider.notifier,
                                        )
                                        .recordSearchPick(
                                          track,
                                          fromQuery: _resultsQuery,
                                        ),
                                  );
                                },
                              )
                                  .animate(delay: (index.clamp(0, 7) * 24).ms)
                                  .fadeIn(duration: 210.ms);
                            },
                          ),
          ),
        ],
      ),
    );
  }

  EdgeInsets _listPadding(BuildContext context) {
    final hasTrack = ref.watch(
      playerControllerProvider.select((s) => s.currentTrack != null),
    );
    final dock = senritsuBottomDockClearance(context, hasTrack: hasTrack);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom + 20.0;
    return EdgeInsets.fromLTRB(12, 2, 12, math.max(dock, keyboard));
  }

  Widget _divider(BuildContext context, int _) => Divider(
        height: 0.8,
        thickness: 0.8,
        indent: TrackListTile.dividerIndent + 4,
        endIndent: 8,
        color: context.senritsu.hairline,
      );

  Widget _buildHistory(List<SearchHistoryEntry> history) {
    final c = context.senritsu;
    final isDark = context.isDarkTheme;
    final library = ref.read(libraryControllerProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 14, 2),
          child: Row(
            children: [
              Text(
                'Recent Searches',
                style: AppTheme.editorialFont(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  color: c.inkPrimary,
                ),
              ),
              const Spacer(),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: c.inkSecondary,
                ),
                onPressed: library.clearSearchHistory,
                child: Text(
                  'Clear',
                  style: AppTheme.bodyFont(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: c.inkSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: _listPadding(context),
            itemCount: history.length + 1,
            separatorBuilder: (context, index) => index < history.length - 1
                ? _divider(context, index)
                : const SizedBox(height: 16),
            itemBuilder: (context, index) {
              if (index == history.length) {
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: c.tonalFill(isDark),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        const BrandSourceIcon(
                          source: TrackSource.spotify,
                          size: 18,
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Text(
                            'Paste any Spotify track or playlist link above to open or import it directly.',
                            style: AppTheme.bodyFont(
                              fontSize: 12,
                              fontWeight: FontWeight.w400,
                              color: c.inkSecondary,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }
              final entry = history[index];
              final row = switch (entry) {
                TrackHistoryEntry(:final track) => TrackListTile(
                    track: track,
                    subtitleSuffix: 'Starts radio',
                    showDuration: false,
                    padding: const EdgeInsets.symmetric(
                      vertical: 7,
                      horizontal: 8,
                    ),
                    trailingOverride: IconButton(
                      onPressed: () =>
                          library.removeSearchHistoryEntry(entry.key),
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Remove',
                      icon: Icon(ReiconIcons.x, size: 16, color: c.inkMuted),
                    ),
                    onTap: () {
                      ref
                          .read(playerControllerProvider.notifier)
                          .playTrack(track);
                      unawaited(library.recordSearchPick(track));
                    },
                  ),
                QueryHistoryEntry(:final query) => _QueryHistoryRow(
                    query: query,
                    onTap: () => _searchFromHistory(query),
                    onRemove: () =>
                        library.removeSearchHistoryEntry(entry.key),
                  ),
              };
              return Dismissible(
                key: ValueKey(entry.key),
                background: ColoredBox(color: c.ytCoral.withValues(alpha: 0.15)),
                onDismissed: (_) => library.removeSearchHistoryEntry(entry.key),
                child: row,
              );
            },
          ),
        ),
      ],
    );
  }

  void _searchFromHistory(String query) {
    _controller.text = query;
    setState(() => _detectedSpotifyLink = null);
    _performSearch(query);
  }

  void _setFilter(_SearchFilter next) {
    setState(() => _filter = next);
    if (_controller.text.trim().isNotEmpty) {
      _performSearch(_controller.text);
    }
  }
}

class _QueryHistoryRow extends StatelessWidget {
  final String query;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  const _QueryHistoryRow({
    required this.query,
    required this.onTap,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final isDark = context.isDarkTheme;
    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 8),
        child: Row(
          children: [
            SizedBox(
              width: 48,
              height: 44,
              child: Center(
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: c.tonalFill(isDark),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(ReiconIcons.history, size: 17, color: c.inkMuted),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                query,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.bodyFont(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w500,
                  color: c.inkPrimary,
                ),
              ),
            ),
            IconButton(
              onPressed: onRemove,
              visualDensity: VisualDensity.compact,
              tooltip: 'Remove',
              icon: Icon(ReiconIcons.x, size: 16, color: c.inkMuted),
            ),
          ],
        ),
      ),
    );
  }
}
