import 'dart:async';

import 'package:flutter/material.dart';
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

  const SearchScreen({super.key, this.initialQuery});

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

  @override
  void didUpdateWidget(covariant SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialQuery != null &&
        widget.initialQuery != oldWidget.initialQuery &&
        widget.initialQuery!.isNotEmpty) {
      _controller.text = widget.initialQuery!;
      _performSearch(widget.initialQuery!);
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
      _resultsQuery = null;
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
            setState(() {
              _isLoading = false;
              _results = playlist.tracks;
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
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Search',
                  style: AppTheme.displayFont(fontSize: 28, color: c.inkPrimary),
                ),
                const SizedBox(height: 12),
                GlassCard(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                  borderRadius: 16,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Icon(
                        ReiconIcons.search,
                        size: 19,
                        color: c.accentPrimary,
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: TextField(
                          controller: _controller,
                          textInputAction: TextInputAction.search,
                          style: AppTheme.bodyFont(
                            color: c.inkPrimary,
                            fontSize: 14.5,
                            height: 1.2,
                          ),
                          onChanged: (val) {
                            setState(() {
                              _detectedSpotifyLink =
                                  SpotifyService.parseSpotifyUrl(val);
                              // Emptying the field by hand brings the
                              // history back, like the clear button does.
                              if (val.isEmpty) {
                                _results = [];
                                _statusMessage = null;
                              }
                            });
                          },
                          onSubmitted: _performSearch,
                          decoration: InputDecoration.collapsed(
                            hintText: 'Search tracks, artists, or paste a Spotify link...',
                            hintStyle: AppTheme.bodyFont(
                              color: c.inkMuted,
                              fontSize: 13.5,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ),
                      if (_controller.text.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            _controller.clear();
                            setState(() {
                              _results = [];
                              _detectedSpotifyLink = null;
                              _statusMessage = null;
                            });
                          },
                          child: Padding(
                            padding: const EdgeInsets.all(2),
                            child: Icon(
                              ReiconIcons.x,
                              size: 17,
                              color: c.inkMuted,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    _FilterChip(
                      label: 'All',
                      selected: _filter == _SearchFilter.all,
                      onTap: () => _setFilter(_SearchFilter.all),
                    ),
                    const SizedBox(width: 8),
                    _FilterChip(
                      label: 'YT Music',
                      brandSource: TrackSource.youtubeMusic,
                      selected: _filter == _SearchFilter.ytMusic,
                      onTap: () => _setFilter(_SearchFilter.ytMusic),
                    ),
                    const SizedBox(width: 8),
                    _FilterChip(
                      label: spConnected ? 'Spotify ✓' : 'Spotify',
                      brandSource: TrackSource.spotify,
                      selected: _filter == _SearchFilter.spotify,
                      onTap: () => _setFilter(_SearchFilter.spotify),
                    ),
                  ],
                ),
              ],
            ),
          ),

          if (_detectedSpotifyLink != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: GlassCard(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                onTap: () => _handleSpotifyUrl(_detectedSpotifyLink!),
                child: Row(
                  children: [
                    Icon(ReiconIcons.sparkles, color: c.spotifyGreen, size: 18),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _detectedSpotifyLink!.type == 'playlist'
                            ? 'Spotify playlist link detected — tap to import.'
                            : 'Spotify track link detected — tap to load & play.',
                        style: AppTheme.bodyFont(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.inkPrimary,
                        ),
                      ),
                    ),
                    Icon(ReiconIcons.arrowRight, size: 17, color: c.spotifyGreen),
                  ],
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
                : _results.isEmpty && _controller.text.isEmpty && history.isNotEmpty
                    ? _buildHistory(history)
                    : _results.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(32, 0, 32, 120),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '探す',
                                style: AppTheme.displayFont(
                                  fontSize: 34,
                                  color: c.inkMuted.withValues(alpha: 0.4),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Search YT Music / Spotify, or paste a Spotify track or playlist link above.',
                                textAlign: TextAlign.center,
                                style: AppTheme.bodyFont(
                                  fontSize: 13,
                                  color: c.inkSecondary,
                                  height: 1.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: _listPadding(),
                        itemCount: _results.length,
                        separatorBuilder: _divider,
                        itemBuilder: (context, index) {
                          final track = _results[index];
                          return TrackListTile(
                            track: track,
                            onTap: () {
                              ref
                                  .read(playerControllerProvider.notifier)
                                  .playTrack(track, contextQueue: _results);
                              unawaited(ref
                                  .read(libraryControllerProvider.notifier)
                                  .recordSearchPick(track,
                                      fromQuery: _resultsQuery));
                            },
                          )
                              .animate(delay: (index.clamp(0, 8) * 30).ms)
                              .fadeIn(duration: 240.ms)
                              .slideY(begin: 0.04, end: 0);
                        },
                      ),
          ),
        ],
      ),
    );
  }

  // Keeps the last row clear of the mini player and navigation bar.
  EdgeInsets _listPadding() => EdgeInsets.fromLTRB(
        20,
        4,
        20,
        ref.watch(playerControllerProvider.select((s) => s.currentTrack != null))
            ? 168
            : 102,
      );

  Widget _divider(BuildContext context, int _) => Divider(
        height: 1,
        indent: 69,
        color: context.senritsu.cardBorder.withValues(alpha: 0.5),
      );

  Widget _buildHistory(List<SearchHistoryEntry> history) {
    final c = context.senritsu;
    final library = ref.read(libraryControllerProvider.notifier);
    final historyTracks = [
      for (final e in history)
        if (e is TrackHistoryEntry) e.track,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
          child: Row(
            children: [
              Text(
                'Recent Searches',
                style: AppTheme.displayFont(fontSize: 20, color: c.inkPrimary),
              ),
              const Spacer(),
              TextButton(
                onPressed: library.clearSearchHistory,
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
          child: ListView.separated(
            padding: _listPadding(),
            itemCount: history.length,
            separatorBuilder: _divider,
            itemBuilder: (context, index) {
              final entry = history[index];
              final row = switch (entry) {
                TrackHistoryEntry(:final track) => TrackListTile(
                    track: track,
                    onTap: () {
                      ref
                          .read(playerControllerProvider.notifier)
                          .playTrack(track, contextQueue: historyTracks);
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
    HapticFeedback.selectionClick();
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
    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        // Same box as a TrackListTile row so both kinds share one rhythm.
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
        child: Row(
          children: [
            SizedBox(
              width: 54,
              height: 54,
              child: Icon(ReiconIcons.history, size: 20, color: c.inkMuted),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Text(
                query,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.bodyFont(fontSize: 14.5, color: c.inkPrimary),
              ),
            ),
            IconButton(
              onPressed: onRemove,
              visualDensity: VisualDensity.compact,
              tooltip: 'Remove',
              icon: Icon(ReiconIcons.x, size: 17, color: c.inkMuted),
            ),
          ],
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  final String label;
  final TrackSource? brandSource;
  final bool selected;
  final VoidCallback onTap;

  const _FilterChip({
    required this.label,
    this.brandSource,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? c.accentPrimary : c.cardGlass,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? c.accentPrimary : c.cardBorder,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (brandSource != null) ...[
              BrandSourceIcon(source: brandSource!, size: 14),
              const SizedBox(width: 6),
            ],
            Text(
              label,
              style: AppTheme.bodyFont(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: selected
                    ? (context.isDarkTheme ? const Color(0xFF141620) : Colors.white)
                    : c.inkSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
