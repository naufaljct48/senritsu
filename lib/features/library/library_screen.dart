import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reicons/reicons.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_card.dart';
import '../../data/models/playlist.dart';
import '../../data/models/track.dart';
import '../../state/download_controller.dart';
import '../../state/home_feed_controller.dart';
import '../../state/library_controller.dart';
import '../../state/player_controller.dart';
import '../auth/account_login_webview.dart';
import '../player/mini_player.dart';

class LibraryScreen extends ConsumerWidget {
  const LibraryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.senritsu;
    final lib = ref.watch(libraryControllerProvider);
    final (dlCount, dlBytes) = ref.watch(
      downloadControllerProvider
          .select((s) => (s.downloadedTracks.length, s.totalBytes)),
    );

    return SafeArea(
      bottom: false,
      child: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 14),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: [
                  Text(
                    'Library',
                    style: AppTheme.displayFont(fontSize: 28, color: c.inkPrimary),
                  ),
                  const Spacer(),
                  GlassCard(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    borderRadius: 14,
                    onTap: () => _showImportSpotifyDialog(context, ref),
                    child: Row(
                      children: [
                        Icon(ReiconIcons.link, size: 15, color: c.spotifyGreen),
                        const SizedBox(width: 6),
                        Text(
                          'Import',
                          style: AppTheme.bodyFont(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: c.inkPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  GlassCard(
                    padding: const EdgeInsets.all(9),
                    borderRadius: 14,
                    onTap: () => _showCreatePlaylistDialog(context, ref),
                    child: Icon(ReiconIcons.plus, size: 18, color: c.accentPrimary),
                  ),
                ],
              ),
            ),
          ),

          // Quick Login / Sync Strip for Google (YT Music) & Spotify
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: [
                  Expanded(
                    child: GlassCard(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 11,
                      ),
                      borderRadius: 16,
                      onTap: lib.isSyncingYtMusic
                          ? null
                          : () async {
                              if (lib.ytMusicConnected) {
                                final count = await ref
                                    .read(libraryControllerProvider.notifier)
                                    .syncYtMusicLibraryPlaylists();
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'Synced $count YT Music playlist${count == 1 ? '' : 's'}.',
                                      ),
                                    ),
                                  );
                                }
                              } else {
                                final res = await AccountLoginWebView.open(
                                  context,
                                  mode: AccountLoginMode.googleYtMusic,
                                );
                                if (res?.cookieHeader != null) {
                                  final ok = await ref
                                      .read(libraryControllerProvider.notifier)
                                      .saveYtMusicAuth(
                                        cookie: res!.cookieHeader,
                                        visitorData: res.visitorData,
                                      );
                                  if (ok) {
                                    ref
                                        .read(homeFeedControllerProvider.notifier)
                                        .refresh();
                                    final count = await ref
                                        .read(libraryControllerProvider.notifier)
                                        .syncYtMusicLibraryPlaylists();
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'Google connected! ($count YT Music playlist${count == 1 ? '' : 's'} synced)',
                                          ),
                                        ),
                                      );
                                    }
                                  }
                                }
                              }
                            },
                      child: Row(
                        children: [
                          const BrandSourceIcon(
                            source: TrackSource.youtubeMusic,
                            size: 17,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              lib.isSyncingYtMusic
                                  ? 'Syncing YT...'
                                  : (lib.ytMusicConnected
                                      ? 'Sync YT Music'
                                      : 'Login Google'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.bodyFont(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: c.inkPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: GlassCard(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 11,
                      ),
                      borderRadius: 16,
                      onTap: lib.isSyncingSpotify
                          ? null
                          : () async {
                              if (lib.spotifyConnected) {
                                final count = await ref
                                    .read(libraryControllerProvider.notifier)
                                    .syncSpotifyAccountPlaylists();
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'Synced $count Spotify playlist${count == 1 ? '' : 's'}.',
                                      ),
                                    ),
                                  );
                                }
                              } else {
                                final res = await AccountLoginWebView.open(
                                  context,
                                  mode: AccountLoginMode.spotify,
                                  clearSessionFirst: lib.spotifySpDc != null,
                                );
                                if (res?.spDc != null) {
                                  final ok = await ref
                                      .read(libraryControllerProvider.notifier)
                                      .saveSpotifySpDc(
                                        res!.spDc,
                                        accessToken: res.spotifyAccessToken,
                                        expiryMs: res.spotifyTokenExpiryMs,
                                      );
                                  if (ok) {
                                    final count = await ref
                                        .read(libraryControllerProvider.notifier)
                                        .syncSpotifyAccountPlaylists();
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'Spotify connected! ($count playlist${count == 1 ? '' : 's'} synced)',
                                          ),
                                        ),
                                      );
                                    }
                                  }
                                }
                              }
                            },
                      child: Row(
                        children: [
                          const BrandSourceIcon(
                            source: TrackSource.spotify,
                            size: 17,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              lib.isSyncingSpotify
                                  ? 'Syncing SP...'
                                  : (lib.spotifyConnected
                                      ? 'Sync Spotify'
                                      : 'Login Spotify'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.bodyFont(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: c.inkPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            sliver: SliverToBoxAdapter(
              child: _CollectionCard(
                gradient: [c.accentPrimary, c.accentSecondary],
                icon: ReiconFilledIcons.heart,
                title: 'Favorites (Liked Songs)',
                subtitle: '${lib.likedTracks.length} tracks',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => _TrackCollectionScreen(
                      title: 'Favorites',
                      tracks: lib.likedTracks,
                    ),
                  ),
                ),
              ),
            ),
          ),

          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            sliver: SliverToBoxAdapter(
              child: _CollectionCard(
                gradient: [c.accentSecondary, c.accentPrimary],
                icon: ReiconFilledIcons.download,
                title: 'Downloaded Songs',
                subtitle: _downloadsSubtitle(dlCount, dlBytes),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const _DownloadedSongsScreen(),
                  ),
                ),
              ),
            ),
          ),

          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 10),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: [
                  Text(
                    'Playlists (${lib.playlists.length})',
                    style: AppTheme.displayFont(fontSize: 19, color: c.inkPrimary),
                  ),
                  const Spacer(),
                  if (lib.playlists.length > 1)
                    Text(
                      'drag ≡ to reorder',
                      style: AppTheme.monoFont(fontSize: 10.5, color: c.inkMuted),
                    ),
                ],
              ),
            ),
          ),

          if (lib.playlists.isEmpty)
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              sliver: SliverToBoxAdapter(
                child: GlassCard(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    'No playlists yet. Tap + to create one (YT Music and Spotify can mix), or tap Import to paste a Spotify playlist link.',
                    style: AppTheme.bodyFont(
                      fontSize: 13,
                      color: c.inkSecondary,
                      height: 1.5,
                    ),
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              sliver: SliverReorderableList(
                itemCount: lib.playlists.length,
                proxyDecorator: (child, index, animation) {
                  return Material(
                    color: Colors.transparent,
                    elevation: 10,
                    shadowColor: Colors.black.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(18),
                    child: child,
                  );
                },
                onReorderStart: (_) => HapticFeedback.mediumImpact(),
                onReorder: (oldIndex, newIndex) {
                  HapticFeedback.selectionClick();
                  ref
                      .read(libraryControllerProvider.notifier)
                      .reorderPlaylists(oldIndex, newIndex);
                },
                itemBuilder: (context, index) {
                  final pl = lib.playlists[index];
                  return Padding(
                    key: ValueKey('lib_pl_${pl.id}'),
                    padding: const EdgeInsets.only(bottom: 10),
                    child: GlassCard(
                      padding: const EdgeInsets.fromLTRB(12, 12, 6, 12),
                      borderRadius: 18,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => _PlaylistDetailScreen(playlistId: pl.id),
                        ),
                      ),
                      child: Row(
                        children: [
                          TrackArtwork(
                            url: pl.coverUrl ??
                                (pl.tracks.isNotEmpty
                                    ? pl.tracks.first.artworkUrl
                                    : null),
                            size: 52,
                            borderRadius: 12,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  pl.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.bodyFont(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: c.inkPrimary,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Row(
                                  children: [
                                    if (pl.originSource != null) ...[
                                      SourceBadge(
                                        source: pl.originSource!,
                                        compact: true,
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    Text(
                                      '${pl.tracks.length} tracks',
                                      style: AppTheme.monoFont(
                                        fontSize: 11,
                                        color: c.inkMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: Icon(
                              ReiconIcons.trash,
                              size: 17,
                              color: c.inkMuted,
                            ),
                            onPressed: () => ref
                                .read(libraryControllerProvider.notifier)
                                .deletePlaylist(pl.id),
                          ),
                          ReorderableDragStartListener(
                            index: index,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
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
                    ),
                  );
                },
              ),
            ),

          SliverToBoxAdapter(
            child: SizedBox(
              height: ref.watch(playerControllerProvider.select((s) => s.currentTrack != null))
                  ? 168
                  : 102,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showCreatePlaylistDialog(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final ctrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New Playlist'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'e.g. Late Night Rain'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (ctrl.text.trim().isNotEmpty) {
                ref
                    .read(libraryControllerProvider.notifier)
                    .createPlaylist(ctrl.text.trim());
                Navigator.pop(ctx);
              }
            },
            child: const Text('Create'),
          ),
        ],
      ),
    );
  }

  Future<void> _showImportSpotifyDialog(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final ctrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Import Spotify Playlist'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'https://open.spotify.com/playlist/...',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final url = ctrl.text.trim();
              Navigator.pop(ctx);
              final imported = await ref
                  .read(libraryControllerProvider.notifier)
                  .importSpotifyPlaylistByUrl(url);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      imported != null
                          ? 'Imported "${imported.name}" (${imported.tracks.length} tracks)!'
                          : 'Import failed. Make sure the Spotify playlist link is valid and public.',
                    ),
                  ),
                );
              }
            },
            child: const Text('Import'),
          ),
        ],
      ),
    );
  }
}

String _downloadsSubtitle(int count, int bytes) {
  final mb = bytes / (1024 * 1024);
  final size = mb.toStringAsFixed(mb < 100 ? 1 : 0);
  return '$count track${count == 1 ? '' : 's'} • $size MB';
}

class _CollectionCard extends StatelessWidget {
  final List<Color> gradient;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _CollectionCard({
    required this.gradient,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    return GlassCard(
      padding: const EdgeInsets.all(14),
      borderRadius: 18,
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: gradient),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, color: Colors.white, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppTheme.bodyFont(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: c.inkPrimary,
                  ),
                ),
                Text(
                  subtitle,
                  style: AppTheme.monoFont(fontSize: 11.5, color: c.inkMuted),
                ),
              ],
            ),
          ),
          Icon(ReiconIcons.chevronRight, color: c.inkMuted),
        ],
      ),
    );
  }
}

class _DownloadedSongsScreen extends ConsumerWidget {
  const _DownloadedSongsScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tracks = ref.watch(
      downloadControllerProvider.select((s) => s.downloadedTracks),
    );
    return _TrackCollectionScreen(
      title: 'Downloaded Songs',
      tracks: tracks,
      showDownloadAll: false,
      removeTooltip: 'Remove download',
      onRemoveTrack: (trackId) async {
        final track = tracks.where((t) => t.id == trackId).firstOrNull;
        if (track == null) return;
        // Getting the file back costs data, so one stray tap must not delete it.
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Remove Download?'),
            content: Text('"${track.title}" will be deleted from your device.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Remove'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
        await ref
            .read(downloadControllerProvider.notifier)
            .removeDownloadById(track.videoId ?? track.id);
      },
    );
  }
}

class _PlaylistDetailScreen extends ConsumerWidget {
  final String playlistId;

  const _PlaylistDetailScreen({required this.playlistId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playlists = ref.watch(libraryControllerProvider).playlists;
    final playlist = playlists.cast<UserPlaylist?>().firstWhere(
          (p) => p?.id == playlistId,
          orElse: () => null,
        );

    if (playlist == null) {
      return const Scaffold(body: Center(child: Text('Playlist not found')));
    }

    return _TrackCollectionScreen(
      title: playlist.name,
      tracks: playlist.tracks,
      onRemoveTrack: (trackId) => ref
          .read(libraryControllerProvider.notifier)
          .removeTrackFromPlaylist(playlist.id, trackId),
      onReorderTrack: (oldIndex, newIndex) => ref
          .read(libraryControllerProvider.notifier)
          .reorderPlaylistTracks(playlist.id, oldIndex, newIndex),
    );
  }
}

class _TrackCollectionScreen extends ConsumerWidget {
  final String title;
  final List<Track> tracks;
  final ValueChanged<String>? onRemoveTrack;
  final void Function(int oldIndex, int newIndex)? onReorderTrack;
  final String? removeTooltip;
  final bool showDownloadAll;

  const _TrackCollectionScreen({
    required this.title,
    required this.tracks,
    this.onRemoveTrack,
    this.onReorderTrack,
    this.removeTooltip,
    this.showDownloadAll = true,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.senritsu;
    final dl = ref.watch(downloadControllerProvider);
    final downloadedCount = tracks.where((t) => dl.isDownloaded(t)).length;
    final anyDownloading = tracks.any((t) => dl.isDownloading(t));

    final hasTrack = ref.watch(
      playerControllerProvider.select((s) => s.currentTrack != null),
    );

    return Scaffold(
      backgroundColor: c.baseBg,
      appBar: AppBar(
        backgroundColor: c.baseBg,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: AppTheme.displayFont(fontSize: 20, color: c.inkPrimary),
            ),
            if (tracks.isNotEmpty)
              Text(
                '$downloadedCount/${tracks.length} offline (anti auto-clear)',
                style: AppTheme.monoFont(fontSize: 10.5, color: c.inkMuted),
              ),
          ],
        ),
        actions: [
          if (tracks.isNotEmpty && showDownloadAll)
            IconButton(
              tooltip: 'Download All Offline',
              icon: anyDownloading
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: c.accentSecondary,
                      ),
                    )
                  : Icon(
                      downloadedCount == tracks.length
                          ? ReiconFilledIcons.checkCircle
                          : ReiconIcons.download,
                      color: downloadedCount == tracks.length
                          ? c.accentSecondary
                          : c.inkPrimary,
                      size: 21,
                    ),
              onPressed: anyDownloading
                  ? null
                  : () async {
                      HapticFeedback.lightImpact();
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            'Downloading ${tracks.length} tracks to Offline Downloads...',
                          ),
                        ),
                      );
                      final done = await ref
                          .read(downloadControllerProvider.notifier)
                          .downloadPlaylist(tracks);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              '$done/${tracks.length} tracks saved offline.',
                            ),
                          ),
                        );
                      }
                    },
            ),
          if (tracks.isNotEmpty)
            IconButton(
              icon: Icon(Icons.play_arrow_rounded, size: 28, color: c.accentPrimary),
              onPressed: () {
                HapticFeedback.lightImpact();
                ref.read(playerControllerProvider.notifier).playTrack(
                      tracks.first,
                      contextQueue: tracks,
                    );
              },
            ),
        ],
      ),
      body: Stack(
        children: [
          tracks.isEmpty
              ? Center(
                  child: Text(
                    'No tracks here yet.',
                    style: AppTheme.bodyFont(color: c.inkSecondary),
                  ),
                )
              : onReorderTrack != null
                  ? ReorderableListView.builder(
                      buildDefaultDragHandles: false,
                      padding: EdgeInsets.fromLTRB(
                        20,
                        8,
                        12,
                        hasTrack ? 112 : 40,
                      ),
                      itemCount: tracks.length,
                      proxyDecorator: (child, index, animation) {
                        return Material(
                          color: c.cardGlass,
                          elevation: 10,
                          shadowColor: Colors.black.withValues(alpha: 0.3),
                          borderRadius: BorderRadius.circular(14),
                          child: child,
                        );
                      },
                      onReorderStart: (_) => HapticFeedback.mediumImpact(),
                      onReorder: (oldIndex, newIndex) {
                        HapticFeedback.selectionClick();
                        onReorderTrack!(oldIndex, newIndex);
                      },
                      itemBuilder: (context, index) {
                        final track = tracks[index];
                        return Column(
                          key: ValueKey('pl_trk_${track.id}_$index'),
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TrackListTile(
                              track: track,
                              onTap: () => ref
                                  .read(playerControllerProvider.notifier)
                                  .playTrack(track, contextQueue: tracks),
                              trailingOverride: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (onRemoveTrack != null)
                                    IconButton(
                                      tooltip: removeTooltip,
                                      visualDensity: VisualDensity.compact,
                                      icon: Icon(
                                        ReiconIcons.x,
                                        size: 16,
                                        color: c.inkMuted,
                                      ),
                                      onPressed: () => onRemoveTrack!(track.id),
                                    ),
                                  ReorderableDragStartListener(
                                    index: index,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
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
                            ),
                            if (index < tracks.length - 1)
                              Divider(
                                height: 1,
                                indent: 69,
                                color: c.cardBorder.withValues(alpha: 0.5),
                              ),
                          ],
                        );
                      },
                    )
                  : ListView.separated(
                      padding: EdgeInsets.fromLTRB(
                        20,
                        8,
                        20,
                        hasTrack ? 112 : 40,
                      ),
                      itemCount: tracks.length,
                      separatorBuilder: (_, _) => Divider(
                        height: 1,
                        indent: 69,
                        color: c.cardBorder.withValues(alpha: 0.5),
                      ),
                      itemBuilder: (context, index) {
                        final track = tracks[index];
                        return TrackListTile(
                          track: track,
                          onTap: () => ref
                              .read(playerControllerProvider.notifier)
                              .playTrack(track, contextQueue: tracks),
                          trailingOverride: onRemoveTrack != null
                              ? IconButton(
                                  tooltip: removeTooltip,
                                  icon: Icon(
                                    ReiconIcons.x,
                                    size: 17,
                                    color: c.inkMuted,
                                  ),
                                  onPressed: () => onRemoveTrack!(track.id),
                                )
                              : null,
                        );
                      },
                    ),
          const Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: MiniPlayer(),
            ),
          ),
        ],
      ),
    );
  }
}
