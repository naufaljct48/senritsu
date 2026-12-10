import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:image_picker/image_picker.dart';
import 'package:reicons/reicons.dart';
import '../../core/app_log.dart';
import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_card.dart';
import '../../data/models/theme_settings.dart';
import '../../data/models/track.dart';
import '../../data/services/network_type.dart';
import '../../state/download_controller.dart';
import '../../state/home_feed_controller.dart';
import '../../state/library_controller.dart';
import '../../state/player_controller.dart';
import '../../state/providers.dart';
import '../../state/theme_controller.dart';
import '../auth/account_login_webview.dart';
import 'diagnostic_log_screen.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final ImagePicker _picker = ImagePicker();
  int _cacheBytes = 0;
  int _cacheTracks = 0;
  NetworkKind? _network;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _refreshCacheStats();
    _refreshNetwork();
    _lifecycle = AppLifecycleListener(onResume: _refreshNetwork);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _refreshNetwork() async {
    final kind = await currentNetworkKind(fresh: true);
    if (mounted) setState(() => _network = kind);
  }

  Future<void> _refreshCacheStats() async {
    final (bytes, count) = await ref.read(audioHandlerProvider).getCacheStats();
    if (mounted) {
      setState(() {
        _cacheBytes = bytes;
        _cacheTracks = count;
      });
    }
  }

  Future<void> _pickCustomPhoto() async {
    try {
      final file = await _picker.pickImage(source: ImageSource.gallery);
      if (file != null) {
        await ref
            .read(themeControllerProvider.notifier)
            .setCustomPhoto(file.path);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Couldn't pick photo: $e")),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final theme = ref.watch(themeControllerProvider);
    final lib = ref.watch(libraryControllerProvider);
    ref.listen<String?>(
      playerControllerProvider.select((s) => s.currentTrack?.id),
      (_, _) {
        Future.delayed(const Duration(seconds: 4), _refreshCacheStats);
      },
    );
    final cacheMb = (_cacheBytes / (1024 * 1024)).toStringAsFixed(1);

    return SafeArea(
      bottom: false,
      child: ListTileTheme(
        data: ListTileThemeData(
          dense: true,
          visualDensity: const VisualDensity(vertical: -1.5),
          minLeadingWidth: 22,
          horizontalTitleGap: 12,
          iconColor: c.inkSecondary,
          titleTextStyle: AppTheme.bodyFont(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: c.inkPrimary,
          ),
          subtitleTextStyle: AppTheme.bodyFont(
            fontSize: 11.5,
            height: 1.32,
            color: c.inkSecondary,
          ),
        ),
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            18,
            16,
            18,
            ref.watch(
                    playerControllerProvider.select((s) => s.currentTrack != null))
                ? 170
                : 105,
          ),
          children: [
            Text(
              'Settings',
              style: AppTheme.displayFont(fontSize: 23, color: c.inkPrimary),
            ),
            const SizedBox(height: 16),

            // 1. Theme Atmosphere
            Text(
              'THEME ATMOSPHERE',
              style: AppTheme.monoFont(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: c.inkMuted,
              ),
            ),
            const SizedBox(height: 8),
          GlassCard(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: _ModeTile(
                        label: 'Komorebi',
                        sub: 'Light',
                        icon: ReiconIcons.sun,
                        selected: theme.themeMode == ThemeMode.light,
                        onTap: () => _setThemeMode(ThemeMode.light),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _ModeTile(
                        label: 'Yoru Lo-fi',
                        sub: 'Dark',
                        icon: ReiconIcons.moon,
                        selected: theme.themeMode == ThemeMode.dark,
                        onTap: () => _setThemeMode(ThemeMode.dark),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _ModeTile(
                        label: 'System',
                        sub: 'Auto',
                        icon: ReiconIcons.phone,
                        selected: theme.themeMode == ThemeMode.system,
                        onTap: () => _setThemeMode(ThemeMode.system),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  'Color Palette',
                  style: AppTheme.bodyFont(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: c.inkSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _PaletteTile(
                        jpTag: AppPalette.warmAmber.japaneseTag,
                        label: AppPalette.warmAmber.label,
                        swatchA: const Color(0xFFF2C68D),
                        swatchB: const Color(0xFF1A1D2B),
                        selected: theme.palette == AppPalette.warmAmber,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          ref
                              .read(themeControllerProvider.notifier)
                              .setPalette(AppPalette.warmAmber);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _PaletteTile(
                        jpTag: AppPalette.matchaPastel.japaneseTag,
                        label: AppPalette.matchaPastel.label,
                        swatchA: const Color(0xFFA4D1A3),
                        swatchB: const Color(0xFF1C2720),
                        selected: theme.palette == AppPalette.matchaPastel,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          ref
                              .read(themeControllerProvider.notifier)
                              .setPalette(AppPalette.matchaPastel);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  'Backdrop Style',
                  style: AppTheme.bodyFont(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: c.inkSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 7,
                  runSpacing: 7,
                  children: BackgroundStyle.values.map((style) {
                    final selected = theme.backgroundStyle == style;
                    return GestureDetector(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        if (style == BackgroundStyle.customPhoto &&
                            theme.customPhotoPath == null) {
                          _pickCustomPhoto();
                        } else {
                          ref
                              .read(themeControllerProvider.notifier)
                              .setBackgroundStyle(style);
                        }
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: selected
                              ? c.accentPrimary.withValues(alpha: 0.22)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(11),
                          border: Border.all(
                            color: selected ? c.accentPrimary : c.cardBorder,
                          ),
                        ),
                        child: Text(
                          '${style.japaneseTag}  ${style.label}',
                          style: AppTheme.displayFont(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: selected ? c.accentPrimary : c.inkPrimary,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: _pickCustomPhoto,
                      icon: const Icon(ReiconIcons.image, size: 15),
                      label: Text(
                        theme.customPhotoPath != null
                            ? 'Change Gallery Photo'
                            : 'Pick Gallery Photo',
                      ),
                    ),
                    if (theme.customPhotoPath != null) ...[
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: () => ref
                            .read(themeControllerProvider.notifier)
                            .clearCustomPhoto(),
                        child: const Text('Reset'),
                      ),
                    ],
                  ],
                ),
                if (theme.backgroundStyle == BackgroundStyle.customPhoto &&
                    theme.customPhotoPath != null) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      SizedBox(
                        width: 44,
                        child: Text('Blur',
                            style: AppTheme.monoFont(color: c.inkSecondary)),
                      ),
                      Expanded(
                        child: Slider(
                          value: theme.backgroundBlur,
                          min: 0,
                          max: 35,
                          onChanged: (v) => ref
                              .read(themeControllerProvider.notifier)
                              .setBlur(v),
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      SizedBox(
                        width: 44,
                        child: Text('Dim',
                            style: AppTheme.monoFont(color: c.inkSecondary)),
                      ),
                      Expanded(
                        child: Slider(
                          value: theme.backgroundDim,
                          min: 0.10,
                          max: 0.80,
                          onChanged: (v) => ref
                              .read(themeControllerProvider.notifier)
                              .setDim(v),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),

          const SizedBox(height: 22),

          // 2. Music Sources & Local Cache
          Text(
            'ACCOUNTS, SOURCES & CACHE',
            style: AppTheme.monoFont(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: c.inkMuted,
            ),
          ),
          const SizedBox(height: 8),
          GlassCard(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const BrandSourceIcon(
                    source: TrackSource.youtubeMusic,
                    size: 22,
                  ),
                  title: const Text('YouTube Music (Google Login)'),
                  subtitle: Text(
                    lib.ytMusicConnected
                        ? 'Connected (${lib.ytMusicAccountName ?? "Google Account"}) — personal feed & playlists on'
                        : 'Tap to sign in with Google in the app (YT Music feed & playlists)',
                  ),
                  trailing: lib.ytMusicConnected
                      ? Icon(
                          ReiconFilledIcons.checkCircle,
                          color: c.accentSecondary,
                          size: 20,
                        )
                      : const Icon(ReiconIcons.chevronRight, size: 18),
                  onTap: () => _handleGoogleYtMusicAccount(context),
                ),
                Divider(height: 1, color: c.cardBorder),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const BrandSourceIcon(
                    source: TrackSource.spotify,
                    size: 22,
                  ),
                  title: const Text('Spotify Account (Auto Login)'),
                  subtitle: Text(
                    lib.spotifyConnected
                        ? 'Connected (${lib.spotifyAccountName ?? "Spotify"}) — search & playlists on'
                        : 'Tap to sign in to Spotify (token & sp_dc set up automatically)',
                  ),
                  trailing: lib.spotifyConnected
                      ? Icon(
                          ReiconFilledIcons.checkCircle,
                          color: c.spotifyGreen,
                          size: 20,
                        )
                      : const Icon(ReiconIcons.chevronRight, size: 18),
                  onTap: () => _handleSpotifyAccount(context),
                ),
                Divider(height: 1, color: c.cardBorder),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: Icon(ReiconIcons.radio, color: c.accentPrimary),
                  title: const Text('YT Music Auto-Queue (Radio)'),
                  subtitle: const Text(
                    'Keeps playing similar tracks when the queue runs out',
                  ),
                  value: theme.autoQueueEnabled,
                  onChanged: (v) =>
                      ref.read(themeControllerProvider.notifier).setAutoQueue(v),
                ),
                Divider(height: 1, color: c.cardBorder),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(ReiconIcons.signal, color: c.accentPrimary),
                  title: const Text('Data Saver'),
                  subtitle: Text(
                    'Lower-bitrate audio (about 0.4 MB/min) to save data'
                    '${_network == null ? '' : ' • Now: ${_network == NetworkKind.cellular ? 'Cellular' : 'Wi-Fi'}'}',
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      for (final (mode, label) in const [
                        (DataSaverMode.off, 'Off'),
                        (DataSaverMode.cellularOnly, 'Cellular'),
                        (DataSaverMode.always, 'Always'),
                      ])
                        Expanded(
                          child: _ChoiceChip(
                            label: label,
                            selected: theme.dataSaverMode == mode,
                            onTap: () => ref
                                .read(themeControllerProvider.notifier)
                                .setDataSaverMode(mode),
                          ),
                        ),
                    ],
                  ),
                ),
                Divider(height: 1, color: c.cardBorder),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: Icon(ReiconIcons.video, color: c.accentPrimary),
                  title: const Text('Video Fallback'),
                  subtitle: const Text(
                    'Off: audio only. On: tracks with no audio-only stream '
                    'play from the video file (uses more data)',
                  ),
                  value: theme.allowVideoFallback,
                  onChanged: (v) => ref
                      .read(themeControllerProvider.notifier)
                      .setAllowVideoFallback(v),
                ),
                Divider(height: 1, color: c.cardBorder),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: Icon(ReiconIcons.text, color: c.accentSecondary),
                  title: const Text('Romanize Titles & Lyrics'),
                  subtitle: const Text(
                    'Show Romaji (JP), Hangul (KR) & Pinyin (CN) automatically',
                  ),
                  value: theme.showRomanized,
                  onChanged: (v) => ref
                      .read(themeControllerProvider.notifier)
                      .setShowRomanized(v),
                ),
                Divider(height: 1, color: c.cardBorder),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(ReiconIcons.hardDrive, color: c.accentSecondary),
                  title: const Text('Stream Cache (Auto-LRU)'),
                  subtitle: Text(
                    '$_cacheTracks track${_cacheTracks == 1 ? '' : 's'} ($cacheMb MB / ${theme.maxStreamCacheMb >= 1024 ? "${(theme.maxStreamCacheMb / 1024).toStringAsFixed(0)} GB" : "${theme.maxStreamCacheMb} MB"}) • Offline Downloads are kept',
                  ),
                  trailing: TextButton(
                    onPressed: () async {
                      await ref.read(audioHandlerProvider).clearCache();
                      await _refreshCacheStats();
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Stream Cache cleared. Offline Downloads were kept.',
                            ),
                          ),
                        );
                      }
                    },
                    child: const Text('Clear'),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      for (final mb in [250, 500, 1024, 2048])
                        Expanded(
                          child: _ChoiceChip(
                            label: mb >= 1024 ? '${mb ~/ 1024} GB' : '$mb MB',
                            selected: theme.maxStreamCacheMb == mb,
                            onTap: () => ref
                                .read(themeControllerProvider.notifier)
                                .setMaxStreamCacheMb(mb),
                          ),
                        ),
                    ],
                  ),
                ),
                Divider(height: 1, color: c.cardBorder),
                Builder(
                  builder: (_) {
                    final dl = ref.watch(downloadControllerProvider);
                    final dlMb = (dl.totalBytes / (1024 * 1024)).toStringAsFixed(1);
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(ReiconIcons.download, color: c.accentPrimary),
                      title: const Text('Offline Downloads (Permanent)'),
                      subtitle: Text(
                        '${dl.downloadedKeys.length} track${dl.downloadedKeys.length == 1 ? '' : 's'} saved ($dlMb MB) • Never auto-cleared',
                      ),
                      trailing: dl.downloadedKeys.isEmpty
                          ? null
                          : TextButton(
                              onPressed: () => _confirmClearDownloads(context),
                              child: const Text('Clear'),
                            ),
                    );
                  },
                ),
                Divider(height: 1, color: c.cardBorder),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(ReiconIcons.server, color: c.accentSky),
                  title: const Text('Piped Fallback Instances'),
                  subtitle: Text('${lib.pipedInstances.length} active instance${lib.pipedInstances.length == 1 ? '' : 's'}'),
                  trailing: const Icon(ReiconIcons.chevronRight, size: 18),
                  onTap: () => _showPipedInstancesDialog(context),
                ),
                Divider(height: 1, color: c.cardBorder),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(ReiconIcons.sparkles, color: c.accentPrimary),
                  title: const Text('Anonymous PoToken (Anti-403)'),
                  subtitle: Text(
                    ref.read(innerTubeServiceProvider).hasActivePoToken
                        ? 'Active ✓ (Incognito WebView, no Google sign-in)'
                        : 'Created on play (no risk to your Google account)',
                  ),
                  trailing: TextButton(
                    onPressed: () {
                      ref.read(innerTubeServiceProvider).invalidatePoToken();
                      setState(() {});
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('PoToken reset. A new one will be made on next play.'),
                        ),
                      );
                    },
                    child: const Text('Reset'),
                  ),
                ),
                Divider(height: 1, color: c.cardBorder),
                ValueListenableBuilder<int>(
                  valueListenable: appLog.listenable,
                  builder: (context, _, _) {
                    final count = appLog.length;
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(ReiconIcons.fileText, color: c.accentSecondary),
                      title: const Text('Diagnostic Log'),
                      subtitle: Text(
                        '$count event${count == 1 ? '' : 's'} • Open to read, or copy to share',
                      ),
                      trailing: TextButton(
                        onPressed: () => copyDiagnosticLog(context),
                        child: const Text('Copy'),
                      ),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const DiagnosticLogScreen(),
                        ),
                      ),
                    );
                  },
                ),
                Divider(height: 1, color: c.cardBorder),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(ReiconIcons.headphones,
                      size: 19, color: c.inkSecondary),
                  title: const Text('Audio Engine'),
                  subtitle: const Text(
                    'media_kit (libmpv) • Local Cache Proxy + iOS Background',
                  ),
                ),
                Divider(height: 1, color: c.cardBorder),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: SvgPicture.asset(
                    'assets/icons/github.svg',
                    width: 21,
                    height: 21,
                    colorFilter: ColorFilter.mode(
                      c.inkPrimary,
                      BlendMode.srcIn,
                    ),
                  ),
                  title: const Text('GitHub Repository'),
                  subtitle: const Text('github.com/naufaljct48/senritsu'),
                  trailing: const Icon(ReiconIcons.chevronRight, size: 18),
                  onTap: () async {
                    HapticFeedback.lightImpact();
                    const repoUrl = 'https://github.com/naufaljct48/senritsu';
                    try {
                      await InAppBrowser.openWithSystemBrowser(
                        url: WebUri(repoUrl),
                      );
                    } catch (_) {
                      await Clipboard.setData(const ClipboardData(text: repoUrl));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('GitHub link copied: $repoUrl'),
                          ),
                        );
                      }
                    }
                  },
                  onLongPress: () async {
                    HapticFeedback.selectionClick();
                    const repoUrl = 'https://github.com/naufaljct48/senritsu';
                    await Clipboard.setData(const ClipboardData(text: repoUrl));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('GitHub link copied to clipboard.'),
                        ),
                      );
                    }
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Center(
            child: Text(
              '${AppConstants.appName} ${AppConstants.appSubtitle}  •  v${AppConstants.appVersion}',
              style: AppTheme.monoFont(fontSize: 10.5, color: c.inkMuted),
            ),
          ),
        ],
      ),
      ),
    );
  }

  void _setThemeMode(ThemeMode mode) {
    HapticFeedback.selectionClick();
    ref.read(themeControllerProvider.notifier).setThemeMode(mode);
  }

  Future<void> _handleGoogleYtMusicAccount(BuildContext context) async {
    final lib = ref.read(libraryControllerProvider);
    if (!lib.ytMusicConnected) {
      await _launchGoogleLoginFlow(context);
      return;
    }

    final c = context.senritsu;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: c.pillBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(ReiconIcons.refresh, color: c.ytCoral),
              title: const Text('Sync YT Music Playlists Now'),
              subtitle: const Text('Pull Liked Music & playlists from your Google account'),
              onTap: () async {
                Navigator.pop(ctx);
                final count = await ref
                    .read(libraryControllerProvider.notifier)
                    .syncYtMusicLibraryPlaylists();
                await ref.read(homeFeedControllerProvider.notifier).refresh();
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        'Synced $count YT Music playlist${count == 1 ? '' : 's'} and your Home feed.',
                      ),
                    ),
                  );
                }
              },
            ),
            ListTile(
              leading: Icon(ReiconIcons.login, color: c.accentPrimary),
              title: const Text('Switch Google Account'),
              subtitle: const Text(
                'Clears the old session so you can pick another account',
              ),
              onTap: () async {
                Navigator.pop(ctx);
                await _launchGoogleLoginFlow(context, clearSessionFirst: true);
              },
            ),
            ListTile(
              leading: Icon(ReiconIcons.trash, color: c.ytCoral),
              title: const Text('Logout Google / YT Music'),
              onTap: () async {
                Navigator.pop(ctx);
                await CookieManager.instance().deleteAllCookies();
                await ref
                    .read(libraryControllerProvider.notifier)
                    .saveYtMusicAuth(cookie: null);
                await ref.read(homeFeedControllerProvider.notifier).refresh();
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Signed out of Google / YT Music.'),
                    ),
                  );
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _launchGoogleLoginFlow(
    BuildContext context, {
    bool clearSessionFirst = false,
  }) async {
    final res = await AccountLoginWebView.open(
      context,
      mode: AccountLoginMode.googleYtMusic,
      clearSessionFirst: clearSessionFirst,
    );
    if (res == null || res.cookieHeader == null) return;

    final ok = await ref
        .read(libraryControllerProvider.notifier)
        .saveYtMusicAuth(
          cookie: res.cookieHeader,
          visitorData: res.visitorData,
        );
    if (ok) {
      // Refresh personal Home feed + pull YT Music playlists automatically
      ref.read(homeFeedControllerProvider.notifier).refresh();
      final count = await ref
          .read(libraryControllerProvider.notifier)
          .syncYtMusicLibraryPlaylists();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Google / YT Music connected. Personal Home on ($count playlist${count == 1 ? '' : 's'} synced).',
            ),
          ),
        );
      }
    } else if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("Couldn't verify the Google session. Try signing in again."),
        ),
      );
    }
  }

  Future<void> _handleSpotifyAccount(BuildContext context) async {
    final c = context.senritsu;
    final lib = ref.read(libraryControllerProvider);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: c.pillBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const BrandSourceIcon(
                source: TrackSource.spotify,
                size: 20,
              ),
              title: Text(
                (lib.spotifyConnected || lib.spotifySpDc != null)
                    ? 'Switch Spotify Account'
                    : 'Sign In to Spotify (Auto)',
              ),
              subtitle: Text(
                (lib.spotifyConnected || lib.spotifySpDc != null)
                    ? 'Clear old cookies & sign in again with your Spotify account'
                    : 'Normal sign-in. Token & sp_dc are fetched for you, no copy-paste',
              ),
              onTap: () async {
                Navigator.pop(ctx);
                await _launchSpotifyLoginFlow(
                  context,
                  clearSessionFirst:
                      lib.spotifyConnected || lib.spotifySpDc != null,
                );
              },
            ),
            if (lib.spotifyConnected)
              ListTile(
                leading: Icon(ReiconIcons.refresh, color: c.spotifyGreen),
                title: const Text('Sync Spotify Playlists Now'),
                onTap: () async {
                  Navigator.pop(ctx);
                  final count = await ref
                      .read(libraryControllerProvider.notifier)
                      .syncSpotifyAccountPlaylists();
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('Synced $count Spotify playlist${count == 1 ? '' : 's'}.'),
                      ),
                    );
                  }
                },
              ),
            ListTile(
              leading: Icon(ReiconIcons.key, color: c.inkSecondary),
              title: const Text('Paste sp_dc Manually (Optional)'),
              onTap: () {
                Navigator.pop(ctx);
                _showSpotifyCookieDialog(context);
              },
            ),
            if (lib.spotifyConnected || lib.spotifySpDc != null)
              ListTile(
                leading: Icon(ReiconIcons.trash, color: c.ytCoral),
                title: const Text('Logout Spotify'),
                onTap: () async {
                  Navigator.pop(ctx);
                  await CookieManager.instance().deleteAllCookies();
                  await ref
                      .read(libraryControllerProvider.notifier)
                      .saveSpotifySpDc(null);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Signed out of Spotify.')),
                    );
                  }
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _launchSpotifyLoginFlow(
    BuildContext context, {
    bool clearSessionFirst = false,
  }) async {
    final res = await AccountLoginWebView.open(
      context,
      mode: AccountLoginMode.spotify,
      clearSessionFirst: clearSessionFirst,
    );
    if (res == null || res.spDc == null) return;

    final ok = await ref
        .read(libraryControllerProvider.notifier)
        .saveSpotifySpDc(
          res.spDc,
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
              'Spotify connected. $count personal playlist${count == 1 ? '' : 's'} synced.',
            ),
          ),
        );
      }
    } else if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            "Got the sp_dc cookie but couldn't verify it. Try signing in again.",
          ),
        ),
      );
    }
  }

  Future<void> _showSpotifyCookieDialog(BuildContext context) async {
    final current = ref.read(libraryControllerProvider).spotifySpDc ?? '';
    final ctrl = TextEditingController(text: current);

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Spotify sp_dc Cookie'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Copy the "sp_dc" cookie value from open.spotify.com (DevTools → Application → Cookies) to enable Spotify search & personal playlist sync.',
              style: TextStyle(fontSize: 12.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              maxLines: 2,
              decoration: const InputDecoration(
                hintText: 'AQ...',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await ref
                  .read(libraryControllerProvider.notifier)
                  .saveSpotifySpDc(null);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Disconnect'),
          ),
          FilledButton(
            onPressed: () async {
              final ok = await ref
                  .read(libraryControllerProvider.notifier)
                  .saveSpotifySpDc(ctrl.text);
              if (ctx.mounted) Navigator.pop(ctx);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      ok
                          ? 'Spotify connected. Search & playlist sync ready.'
                          : "Cookie saved but couldn't be verified. Check your sp_dc.",
                    ),
                  ),
                );
              }
            },
            child: const Text('Save & Verify'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmClearDownloads(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete All Offline Downloads?'),
        content: const Text(
          'All tracks & playlists saved for offline use will be deleted from your device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await ref
                  .read(downloadControllerProvider.notifier)
                  .clearAllDownloads();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('All Offline Downloads deleted.'),
                  ),
                );
              }
            },
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  Future<void> _showPipedInstancesDialog(BuildContext context) async {
    final current = ref.read(libraryControllerProvider).pipedInstances;
    final ctrl = TextEditingController(text: current.join('\n'));

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Piped Fallback Instances'),
        content: TextField(
          controller: ctrl,
          maxLines: 5,
          decoration: const InputDecoration(
            hintText: 'One URL per line',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              ctrl.text = AppConstants.defaultPipedInstances.join('\n');
            },
            child: const Text('Reset Defaults'),
          ),
          FilledButton(
            onPressed: () {
              ref
                  .read(libraryControllerProvider.notifier)
                  .setPipedInstances(ctrl.text.split('\n'));
              Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}

/// Equal-width option chip (stream cache size, data saver mode).
class _ChoiceChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _ChoiceChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        margin: const EdgeInsets.symmetric(horizontal: 3),
        padding: const EdgeInsets.symmetric(vertical: 7),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected
              ? c.accentPrimary.withValues(alpha: 0.22)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? c.accentPrimary : c.cardBorder,
          ),
        ),
        child: Text(
          label,
          style: AppTheme.monoFont(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: selected ? c.accentPrimary : c.inkSecondary,
          ),
        ),
      ),
    );
  }
}

class _ModeTile extends StatelessWidget {
  final String label;
  final String sub;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _ModeTile({
    required this.label,
    required this.sub,
    required this.icon,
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
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        decoration: BoxDecoration(
          color: selected
              ? c.accentPrimary.withValues(alpha: 0.2)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? c.accentPrimary : c.cardBorder,
          ),
        ),
        child: Column(
          children: [
            Icon(
              icon,
              size: 18,
              color: selected ? c.accentPrimary : c.inkSecondary,
            ),
            const SizedBox(height: 6),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.bodyFont(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: selected ? c.accentPrimary : c.inkPrimary,
              ),
            ),
            Text(
              sub,
              style: AppTheme.monoFont(fontSize: 10, color: c.inkMuted),
            ),
          ],
        ),
      ),
    );
  }
}

class _PaletteTile extends StatelessWidget {
  final String jpTag;
  final String label;
  final Color swatchA;
  final Color swatchB;
  final bool selected;
  final VoidCallback onTap;

  const _PaletteTile({
    required this.jpTag,
    required this.label,
    required this.swatchA,
    required this.swatchB,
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
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? c.accentPrimary.withValues(alpha: 0.18)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: selected ? c.accentPrimary : c.cardBorder,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [swatchA, swatchB],
                ),
                border: Border.all(
                  color: selected ? c.accentPrimary : c.cardBorder,
                  width: 1.2,
                ),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.bodyFont(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: selected ? c.accentPrimary : c.inkPrimary,
                    ),
                  ),
                  Text(
                    jpTag,
                    style: AppTheme.monoFont(fontSize: 10, color: c.inkMuted),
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
