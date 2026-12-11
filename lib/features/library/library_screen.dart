import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reicons/reicons.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/bounce_tap.dart';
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
    final isDark = context.isDarkTheme;
    final lib = ref.watch(libraryControllerProvider);
    final hasTrack = ref.watch(
      playerControllerProvider.select((s) => s.currentTrack != null),
    );
    final (dlCount, dlBytes) = ref.watch(
      downloadControllerProvider
          .select((s) => (s.downloadedTracks.length, s.totalBytes)),
    );

    return SafeArea(
      bottom: false,
      child: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: [
                  Text(
                    'Library',
                    style: AppTheme.editorialFont(
                      fontSize: 31,
                      fontWeight: FontWeight.w700,
                      color: c.inkPrimary,
                      height: 1.08,
                    ),
                  ),
                  const Spacer(),
                  BounceTap(
                    pressedScale: 0.94,
                    onTap: () => _showImportSpotifyDialog(context, ref),
                    child: Container(
                      height: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 13),
                      decoration: BoxDecoration(
                        color: c.tonalFill(isDark),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            ReiconIcons.link,
                            size: 14.5,
                            color: c.spotifyGreen,
                          ),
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
                  ),
                  const SizedBox(width: 8),
                  BounceTap(
                    pressedScale: 0.90,
                    onTap: () => _showCreatePlaylistDialog(context, ref),
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: c.tonalFill(isDark),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        ReiconIcons.plus,
                        size: 18,
                        color: c.accentPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Quick Login / Sync Strip for YT Music & Spotify
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: [
                  Expanded(
                    child: _SyncButton(
                      source: TrackSource.youtubeMusic,
                      connected: lib.ytMusicConnected,
                      label: lib.isSyncingYtMusic
                          ? 'Syncing YT...'
                          : (lib.ytMusicConnected
                              ? 'Sync YT Music'
                              : 'Login Google'),
                      onTap: lib.isSyncingYtMusic
                          ? null
                          : () => _syncOrConnectYtMusic(context, ref, lib),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: _SyncButton(
                      source: TrackSource.spotify,
                      connected: lib.spotifyConnected,
                      label: lib.isSyncingSpotify
                          ? 'Syncing SP...'
                          : (lib.spotifyConnected
                              ? 'Sync Spotify'
                              : 'Login Spotify'),
                      onTap: lib.isSyncingSpotify
                          ? null
                          : () => _syncOrConnectSpotify(context, ref, lib),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Grouped Favorites & Offline Downloads
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverToBoxAdapter(
              child: InsetGroupCard(
                child: Column(
                  children: [
                    _CollectionRow(
                      iconBg: c.accentSecondary.withValues(
                        alpha: isDark ? 0.22 : 0.14,
                      ),
                      iconColor: c.accentSecondary,
                      icon: ReiconFilledIcons.heart,
                      title: 'Favorites',
                      subtitle:
                          '${lib.likedTracks.length} track${lib.likedTracks.length == 1 ? '' : 's'}',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => _TrackCollectionScreen(
                            title: 'Favorites',
                            tracks: lib.likedTracks,
                          ),
                        ),
                      ),
                    ),
                    const InsetGroupDivider(indent: 68),
                    _CollectionRow(
                      iconBg: c.accentPrimary.withValues(
                        alpha: isDark ? 0.22 : 0.14,
                      ),
                      iconColor: c.accentPrimary,
                      icon: ReiconFilledIcons.download,
                      title: 'Downloaded Songs',
                      subtitle: _downloadsSubtitle(dlCount, dlBytes),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const _DownloadedSongsScreen(),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 10),
            sliver: SliverToBoxAdapter(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    'Playlists (${lib.playlists.length})',
                    style: AppTheme.editorialFont(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: c.inkPrimary,
                    ),
                  ),
                  const Spacer(),
                  if (lib.playlists.length > 1)
                    Text(
                      'Drag to reorder',
                      style: AppTheme.bodyFont(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w400,
                        color: c.inkMuted,
                      ),
                    ),
                ],
              ),
            ),
          ),

          if (lib.playlists.isEmpty)
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverToBoxAdapter(
                child: InsetGroupCard(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Text(
                      'No playlists yet. Tap + to create one (YT Music and Spotify can mix), or tap Import to paste a Spotify playlist link.',
                      style: AppTheme.bodyFont(
                        fontSize: 13,
                        fontWeight: FontWeight.w400,
                        color: c.inkSecondary,
                        height: 1.5,
                      ),
                    ),
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverReorderableList(
                itemCount: lib.playlists.length,
                proxyDecorator: (child, index, animation) {
                  return Material(
                    color: Colors.transparent,
                    elevation: 10,
                    shadowColor: Colors.black.withValues(alpha: 0.28),
                    borderRadius: BorderRadius.circular(14),
                    child: child,
                  );
                },
                onReorderStart: (_) => HapticFeedback.mediumImpact(),
                onReorderItem: (oldIndex, newIndex) {
                  HapticFeedback.selectionClick();
                  ref
                      .read(libraryControllerProvider.notifier)
                      .reorderPlaylists(oldIndex, newIndex);
                },
                itemBuilder: (context, index) {
                  final pl = lib.playlists[index];
                  return Padding(
                    key: ValueKey('lib_pl_${pl.id}'),
                    padding: const EdgeInsets.only(bottom: 8),
                    child: GlassCard(
                      padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
                      borderRadius: 14,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              _PlaylistDetailScreen(playlistId: pl.id),
                        ),
                      ),
                      child: Row(
                        children: [
                          TrackArtwork(
                            url: pl.coverUrl ??
                                (pl.tracks.isNotEmpty
                                    ? pl.tracks.first.artworkUrl
                                    : null),
                            size: 48,
                            borderRadius: 9,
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
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w600,
                                    color: c.inkPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2.5),
                                Row(
                                  children: [
                                    if (pl.originSource != null) ...[
                                      BrandSourceIcon(
                                        source: pl.originSource!,
                                        size: 11.5,
                                      ),
                                      const SizedBox(width: 5),
                                    ],
                                    Text(
                                      '${pl.tracks.length} track${pl.tracks.length == 1 ? '' : 's'}',
                                      style: AppTheme.bodyFont(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w400,
                                        color: c.inkSecondary,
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
                              size: 16.5,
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
                                size: 19,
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
              height: senritsuBottomDockClearance(context, hasTrack: hasTrack),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _syncOrConnectYtMusic(
    BuildContext context,
    WidgetRef ref,
    LibraryState lib,
  ) async {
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
      return;
    }
    final res = await AccountLoginWebView.open(
      context,
      mode: AccountLoginMode.googleYtMusic,
    );
    if (res?.cookieHeader != null) {
      final ok = await ref.read(libraryControllerProvider.notifier).saveYtMusicAuth(
            cookie: res!.cookieHeader,
            visitorData: res.visitorData,
          );
      if (ok) {
        ref.read(homeFeedControllerProvider.notifier).refresh();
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

  Future<void> _syncOrConnectSpotify(
    BuildContext context,
    WidgetRef ref,
    LibraryState lib,
  ) async {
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
      return;
    }
    final res = await AccountLoginWebView.open(
      context,
      mode: AccountLoginMode.spotify,
      clearSessionFirst: lib.spotifySpDc != null,
    );
    if (res?.spDc != null) {
      final ok = await ref.read(libraryControllerProvider.notifier).saveSpotifySpDc(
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

class _SyncButton extends StatelessWidget {
  final TrackSource source;
  final bool connected;
  final String label;
  final VoidCallback? onTap;

  const _SyncButton({
    required this.source,
    required this.connected,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final isDark = context.isDarkTheme;
    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      borderRadius: 12,
      onTap: onTap,
      child: Row(
        children: [
          BrandSourceIcon(source: source, size: 17),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.bodyFont(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: c.inkPrimary,
              ),
            ),
          ),
          if (connected)
            Container(
              width: 6.5,
              height: 6.5,
              decoration: BoxDecoration(
                color: isDark
                    ? const Color(0xFF1ED760)
                    : const Color(0xFF1A9E4A),
                shape: BoxShape.circle,
              ),
            ),
        ],
      ),
    );
  }
}

String _downloadsSubtitle(int count, int bytes) {
  final mb = bytes / (1024 * 1024);
  final size = mb.toStringAsFixed(mb < 100 ? 1 : 0);
  return '$count track${count == 1 ? '' : 's'} · $size MB';
}

class _CollectionRow extends StatelessWidget {
  final Color iconBg;
  final Color iconColor;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _CollectionRow({
    required this.iconBg,
    required this.iconColor,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: iconBg,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: iconColor, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: AppTheme.bodyFont(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: c.inkPrimary,
                    ),
                  ),
                  const SizedBox(height: 1.5),
                  Text(
                    subtitle,
                    style: AppTheme.bodyFont(
                      fontSize: 12,
                      fontWeight: FontWeight.w400,
                      color: c.inkSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(ReiconIcons.chevronRight, size: 17, color: c.inkMuted),
          ],
        ),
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
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Remove Download?'),
            content:
                Text('"${track.title}" will be deleted from your device.'),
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
    final bottomPad = senritsuBottomDockClearance(
      context,
      hasTrack: hasTrack,
      includeTabBar: false,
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
              style: AppTheme.editorialFont(fontSize: 20, color: c.inkPrimary),
            ),
            if (tracks.isNotEmpty)
              Text(
                '$downloadedCount/${tracks.length} saved offline',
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
                      size: 20,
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
              icon: Icon(
                Icons.play_arrow_rounded,
                size: 28,
                color: c.accentPrimary,
              ),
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
                      padding: EdgeInsets.fromLTRB(16, 6, 8, bottomPad),
                      itemCount: tracks.length,
                      proxyDecorator: (child, index, animation) {
                        return Material(
                          color: c.groupSurface(context.isDarkTheme),
                          elevation: 10,
                          shadowColor: Colors.black.withValues(alpha: 0.28),
                          borderRadius: BorderRadius.circular(12),
                          child: child,
                        );
                      },
                      onReorderStart: (_) => HapticFeedback.mediumImpact(),
                      onReorderItem: (oldIndex, newIndex) {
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
                                height: 0.8,
                                thickness: 0.8,
                                indent: TrackListTile.dividerIndent,
                                color: c.hairline,
                              ),
                          ],
                        );
                      },
                    )
                  : ListView.separated(
                      padding: EdgeInsets.fromLTRB(16, 6, 16, bottomPad),
                      itemCount: tracks.length,
                      separatorBuilder: (_, _) => Divider(
                        height: 0.8,
                        thickness: 0.8,
                        indent: TrackListTile.dividerIndent,
                        color: c.hairline,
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
                                    size: 16.5,
                                    color: c.inkMuted,
                                  ),
                                  onPressed: () => onRemoveTrack!(track.id),
                                )
                              : null,
                        );
                      },
                    ),
          const PushedMiniPlayerDock(),
        ],
      ),
    );
  }
}
