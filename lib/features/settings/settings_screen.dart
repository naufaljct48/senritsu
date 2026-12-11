import 'dart:ui';
import 'package:material_ui/material_ui.dart';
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
import '../../data/services/update_service.dart';
import '../../state/download_controller.dart';
import '../../state/home_feed_controller.dart';
import '../../state/library_controller.dart';
import '../../state/player_controller.dart';
import '../../state/providers.dart';
import '../../state/theme_controller.dart';
import '../auth/account_login_webview.dart';
import '../player/mini_player.dart';
import 'diagnostic_log_screen.dart';
import 'update_dialog.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final ImagePicker _picker = ImagePicker();
  final ScrollController _scrollController = ScrollController();
  bool _showInlineTitle = false;
  int _cacheBytes = 0;
  int _cacheTracks = 0;
  NetworkKind? _network;
  bool _checkingUpdate = false;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _refreshCacheStats();
    _refreshNetwork();
    _lifecycle = AppLifecycleListener(onResume: _refreshNetwork);
    _scrollController.addListener(_onScroll);
  }

  void _onScroll() {
    final collapsed =
        _scrollController.hasClients && _scrollController.offset > 36;
    if (collapsed != _showInlineTitle) {
      setState(() => _showInlineTitle = collapsed);
    }
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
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

  Future<void> _openGitHub(BuildContext context) async {
    HapticFeedback.lightImpact();
    const repoUrl = 'https://github.com/${AppConstants.githubRepo}';
    try {
      await InAppBrowser.openWithSystemBrowser(url: WebUri(repoUrl));
    } catch (_) {
      await Clipboard.setData(const ClipboardData(text: repoUrl));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('GitHub link copied: $repoUrl')),
        );
      }
    }
  }

  Future<void> _checkForUpdates(BuildContext context) async {
    if (_checkingUpdate) return;
    _checkingUpdate = true;
    HapticFeedback.selectionClick();
    try {
      final update = await fetchAppUpdate();
      if (!context.mounted) return;
      if (update != null) {
        await showUpdateDialog(context, update);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("You're on the latest version.")),
        );
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't check for updates.")),
        );
      }
    } finally {
      _checkingUpdate = false;
    }
  }

  Future<void> _copyGitHub(BuildContext context) async {
    HapticFeedback.selectionClick();
    const repoUrl = 'https://github.com/${AppConstants.githubRepo}';
    await Clipboard.setData(const ClipboardData(text: repoUrl));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('GitHub link copied to clipboard.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final isDark = context.isDarkTheme;
    final theme = ref.watch(themeControllerProvider);
    final lib = ref.watch(libraryControllerProvider);
    final hasTrack = ref.watch(
      playerControllerProvider.select((s) => s.currentTrack != null),
    );
    ref.listen<String?>(
      playerControllerProvider.select((s) => s.currentTrack?.id),
      (_, _) {
        Future.delayed(const Duration(seconds: 4), _refreshCacheStats);
      },
    );

    final cacheMb = (_cacheBytes / (1024 * 1024)).toStringAsFixed(1);
    final capLabel = theme.maxStreamCacheMb >= 1024
        ? '${(theme.maxStreamCacheMb / 1024).toStringAsFixed(0)} GB'
        : '${theme.maxStreamCacheMb} MB';
    final topInset = MediaQuery.paddingOf(context).top;
    final statusGreen =
        isDark ? const Color(0xFF1ED760) : const Color(0xFF1A9E4A);
    final networkSuffix = _network == null
        ? ''
        : ' · Now ${_network == NetworkKind.cellular ? 'Cellular' : 'Wi-Fi'}';

    return Stack(
      children: [
        ListView(
          controller: _scrollController,
          padding: EdgeInsets.fromLTRB(
            16,
            topInset + 16,
            16,
            senritsuBottomDockClearance(context, hasTrack: hasTrack),
          ),
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 2),
              child: Text(
                'Settings',
                style: AppTheme.editorialFont(
                  fontSize: 31,
                  fontWeight: FontWeight.w700,
                  color: c.inkPrimary,
                  height: 1.08,
                ),
              ),
            ),

            // 1. Appearance
            const InsetGroupLabel(
              'Appearance',
              padding: EdgeInsets.fromLTRB(14, 12, 14, 7),
            ),
            InsetGroupCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 13, 14, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SenritsuSegmentedControl<ThemeMode>(
                          height: 32,
                          selected: theme.themeMode,
                          onChanged: (mode) => ref
                              .read(themeControllerProvider.notifier)
                              .setThemeMode(mode),
                          segments: const [
                            SenritsuSegment(
                              value: ThemeMode.system,
                              child: Text('System'),
                            ),
                            SenritsuSegment(
                              value: ThemeMode.light,
                              child: Text('Light'),
                            ),
                            SenritsuSegment(
                              value: ThemeMode.dark,
                              child: Text('Dark'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Text(
                          'Color Palette',
                          style: AppTheme.bodyFont(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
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
                                swatchA: isDark
                                    ? const Color(0xFFE5A97C)
                                    : const Color(0xFF5D8067),
                                swatchB: isDark
                                    ? const Color(0xFF1A1D2B)
                                    : const Color(0xFFF6F1E7),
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
                                swatchA: isDark
                                    ? const Color(0xFFA4D1A3)
                                    : const Color(0xFF6B9B72),
                                swatchB: isDark
                                    ? const Color(0xFF1C2720)
                                    : const Color(0xFFEEF3E8),
                                selected:
                                    theme.palette == AppPalette.matchaPastel,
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
                        const SizedBox(height: 14),
                        Text(
                          'Backdrop',
                          style: AppTheme.bodyFont(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: c.inkSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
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
                                duration: const Duration(milliseconds: 180),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10.5,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? c.accentPrimary.withValues(
                                          alpha: isDark ? 0.18 : 0.13,
                                        )
                                      : c.tonalFill(isDark),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: selected
                                        ? c.accentPrimary
                                            .withValues(alpha: 0.55)
                                        : Colors.transparent,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      style.japaneseTag,
                                      style: AppTheme.editorialFont(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w500,
                                        color: selected
                                            ? c.inkPrimary
                                                .withValues(alpha: 0.78)
                                            : c.inkMuted,
                                        letterSpacing: 0,
                                      ),
                                    ),
                                    const SizedBox(width: 4.5),
                                    Text(
                                      style.label,
                                      style: AppTheme.bodyFont(
                                        fontSize: 11.5,
                                        fontWeight: selected
                                            ? FontWeight.w600
                                            : FontWeight.w500,
                                        color: selected
                                            ? c.inkPrimary
                                            : c.inkSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                        if (theme.backgroundStyle ==
                                BackgroundStyle.customPhoto &&
                            theme.customPhotoPath != null) ...[
                          const SizedBox(height: 12),
                          _LabeledSlider(
                            label: 'Blur',
                            value: theme.backgroundBlur,
                            min: 0,
                            max: 35,
                            onChanged: (v) => ref
                                .read(themeControllerProvider.notifier)
                                .setBlur(v),
                          ),
                          _LabeledSlider(
                            label: 'Dim',
                            value: theme.backgroundDim,
                            min: 0.10,
                            max: 0.80,
                            onChanged: (v) => ref
                                .read(themeControllerProvider.notifier)
                                .setDim(v),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const InsetGroupDivider(indent: 0),
                  _SettingsRow(
                    minHeight: 46,
                    leading: Icon(
                      ReiconIcons.image,
                      size: 18,
                      color: c.accentPrimary,
                    ),
                    title: theme.customPhotoPath != null
                        ? 'Change Gallery Photo'
                        : 'Pick Gallery Photo',
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (theme.customPhotoPath != null)
                          _InlineAction(
                            label: 'Reset',
                            onTap: () => ref
                                .read(themeControllerProvider.notifier)
                                .clearCustomPhoto(),
                          ),
                        Icon(
                          ReiconIcons.chevronRight,
                          size: 16,
                          color: c.inkMuted,
                        ),
                      ],
                    ),
                    onTap: _pickCustomPhoto,
                  ),
                ],
              ),
            ),

            // 2. Accounts
            const InsetGroupLabel('Accounts'),
            InsetGroupCard(
              child: Column(
                children: [
                  _SettingsRow(
                    leading: const BrandSourceIcon(
                      source: TrackSource.youtubeMusic,
                      size: 21,
                    ),
                    title: 'YouTube Music',
                    subtitle: lib.ytMusicConnected
                        ? (lib.ytMusicAccountName ??
                            'Personal feed & playlists')
                        : 'Personal feed & playlists',
                    trailing: _ConnectionTrailing(
                      connected: lib.ytMusicConnected,
                      dotColor: statusGreen,
                    ),
                    onTap: () => _handleGoogleYtMusicAccount(context),
                  ),
                  const InsetGroupDivider(),
                  _SettingsRow(
                    leading: const BrandSourceIcon(
                      source: TrackSource.spotify,
                      size: 21,
                    ),
                    title: 'Spotify',
                    subtitle: lib.spotifyConnected
                        ? (lib.spotifyAccountName ?? 'Search & playlist sync')
                        : 'Search & playlist sync',
                    trailing: _ConnectionTrailing(
                      connected: lib.spotifyConnected,
                      dotColor: statusGreen,
                    ),
                    onTap: () => _handleSpotifyAccount(context),
                  ),
                ],
              ),
            ),

            // 3. Playback
            const InsetGroupLabel('Playback'),
            InsetGroupCard(
              child: Column(
                children: [
                  _SettingsRow(
                    leading: Icon(
                      ReiconIcons.radio,
                      size: 18,
                      color: c.accentPrimary,
                    ),
                    title: 'Auto-Queue Radio',
                    subtitle: 'Continue with similar YT Music tracks',
                    trailing: Switch.adaptive(
                      value: theme.autoQueueEnabled,
                      activeTrackColor:
                          isDark ? c.accentSecondary : c.accentPrimary,
                      onChanged: (v) => ref
                          .read(themeControllerProvider.notifier)
                          .setAutoQueue(v),
                    ),
                  ),
                  const InsetGroupDivider(),
                  _SettingsSegmentedRow<DataSaverMode>(
                    leading: Icon(
                      ReiconIcons.signal,
                      size: 17.5,
                      color: c.accentPrimary,
                    ),
                    title: 'Data Saver',
                    subtitle: '~0.4 MB/min audio$networkSuffix',
                    selected: theme.dataSaverMode,
                    onChanged: (mode) => ref
                        .read(themeControllerProvider.notifier)
                        .setDataSaverMode(mode),
                    segments: const [
                      SenritsuSegment(
                        value: DataSaverMode.off,
                        child: Text('Off', style: TextStyle(fontSize: 11.5)),
                      ),
                      SenritsuSegment(
                        value: DataSaverMode.cellularOnly,
                        child:
                            Text('Cellular', style: TextStyle(fontSize: 11.5)),
                      ),
                      SenritsuSegment(
                        value: DataSaverMode.always,
                        child: Text('Always', style: TextStyle(fontSize: 11.5)),
                      ),
                    ],
                  ),
                  const InsetGroupDivider(),
                  _SettingsRow(
                    leading: Icon(
                      ReiconIcons.video,
                      size: 17.5,
                      color: c.accentPrimary,
                    ),
                    title: 'Video Fallback',
                    subtitle: 'Use muxed file when audio-only fails',
                    trailing: Switch.adaptive(
                      value: theme.allowVideoFallback,
                      activeTrackColor:
                          isDark ? c.accentSecondary : c.accentPrimary,
                      onChanged: (v) => ref
                          .read(themeControllerProvider.notifier)
                          .setAllowVideoFallback(v),
                    ),
                  ),
                  const InsetGroupDivider(),
                  _SettingsRow(
                    leading: Icon(
                      ReiconIcons.text,
                      size: 17.5,
                      color: c.accentSecondary,
                    ),
                    title: 'Romanize Titles & Lyrics',
                    subtitle: 'Romaji, Hangul & Pinyin',
                    trailing: Switch.adaptive(
                      value: theme.showRomanized,
                      activeTrackColor:
                          isDark ? c.accentSecondary : c.accentPrimary,
                      onChanged: (v) => ref
                          .read(themeControllerProvider.notifier)
                          .setShowRomanized(v),
                    ),
                  ),
                ],
              ),
            ),

            // 4. Storage
            const InsetGroupLabel('Storage'),
            InsetGroupCard(
              child: Column(
                children: [
                  _SettingsSegmentedRow<int>(
                    leading: Icon(
                      ReiconIcons.hardDrive,
                      size: 17.5,
                      color: c.accentSecondary,
                    ),
                    title: 'Stream Cache',
                    subtitle:
                        '$_cacheTracks track${_cacheTracks == 1 ? '' : 's'} · $cacheMb MB of $capLabel',
                    trailing: _InlineAction(
                      label: 'Clear',
                      onTap: () async {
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
                    ),
                    selected: theme.maxStreamCacheMb,
                    onChanged: (mb) => ref
                        .read(themeControllerProvider.notifier)
                        .setMaxStreamCacheMb(mb),
                    segments: [
                      for (final mb in const [250, 500, 1024, 2048])
                        SenritsuSegment(
                          value: mb,
                          child: Text(
                            mb >= 1024 ? '${mb ~/ 1024} GB' : '$mb MB',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                        ),
                    ],
                  ),
                  const InsetGroupDivider(),
                  Builder(
                    builder: (_) {
                      final dl = ref.watch(downloadControllerProvider);
                      final dlMb =
                          (dl.totalBytes / (1024 * 1024)).toStringAsFixed(1);
                      return _SettingsRow(
                        leading: Icon(
                          ReiconIcons.download,
                          size: 17.5,
                          color: c.accentPrimary,
                        ),
                        title: 'Offline Downloads',
                        subtitle:
                            '${dl.downloadedKeys.length} saved · $dlMb MB · Never auto-cleared',
                        trailing: dl.downloadedKeys.isEmpty
                            ? null
                            : _InlineAction(
                                label: 'Clear',
                                onTap: () => _confirmClearDownloads(context),
                              ),
                      );
                    },
                  ),
                ],
              ),
            ),

            // 5. More (Audio Engine removed; PoToken & Piped moved to Advanced)
            const InsetGroupLabel('More'),
            InsetGroupCard(
              child: Column(
                children: [
                  ValueListenableBuilder<int>(
                    valueListenable: appLog.listenable,
                    builder: (context, _, _) {
                      final count = appLog.length;
                      return _SettingsRow(
                        leading: Icon(
                          ReiconIcons.fileText,
                          size: 17.5,
                          color: c.accentSecondary,
                        ),
                        title: 'Diagnostic Log',
                        subtitle:
                            '$count event${count == 1 ? '' : 's'} · Local sanitized buffer',
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _InlineAction(
                              label: 'Copy',
                              onTap: () => copyDiagnosticLog(context),
                            ),
                            Icon(
                              ReiconIcons.chevronRight,
                              size: 16,
                              color: c.inkMuted,
                            ),
                          ],
                        ),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const DiagnosticLogScreen(),
                          ),
                        ),
                      );
                    },
                  ),
                  const InsetGroupDivider(),
                  _SettingsRow(
                    leading: Icon(
                      Icons.tune_rounded,
                      size: 18,
                      color: c.accentSky,
                    ),
                    title: 'Advanced',
                    subtitle: 'PoToken reset & Piped fallback',
                    trailing: Icon(
                      ReiconIcons.chevronRight,
                      size: 16,
                      color: c.inkMuted,
                    ),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const _AdvancedSettingsScreen(),
                      ),
                    ),
                  ),
                  const InsetGroupDivider(),
                  _SettingsRow(
                    minHeight: 46,
                    leading: SvgPicture.asset(
                      'assets/icons/github.svg',
                      width: 18,
                      height: 18,
                      colorFilter: ColorFilter.mode(
                        c.inkPrimary.withValues(alpha: 0.9),
                        BlendMode.srcIn,
                      ),
                    ),
                    title: 'GitHub Repository',
                    trailing: Icon(
                      ReiconIcons.chevronRight,
                      size: 16,
                      color: c.inkMuted,
                    ),
                    onTap: () => _openGitHub(context),
                    onLongPress: () => _copyGitHub(context),
                  ),
                  const InsetGroupDivider(),
                  _SettingsRow(
                    leading: Icon(
                      ReiconIcons.refresh,
                      size: 17.5,
                      color: c.accentSky,
                    ),
                    title: 'Check for updates',
                    subtitle: 'v${AppConstants.appVersion}',
                    trailing: Icon(
                      ReiconIcons.chevronRight,
                      size: 16,
                      color: c.inkMuted,
                    ),
                    onTap: () => _checkForUpdates(context),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 18),
            Center(
              child: Text(
                '${AppConstants.appName} ${AppConstants.appSubtitle} · v${AppConstants.appVersion}',
                style: AppTheme.monoFont(
                  fontSize: 10.5,
                  color: c.inkMuted.withValues(alpha: 0.8),
                ),
              ),
            ),
          ],
        ),

        // Collapsible frosted inline navigation bar — unmounted when at offset 0
        // so no invisible BackdropFilter pass runs while viewing the top of Settings.
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            child: _showInlineTitle
                ? RepaintBoundary(
                    key: const ValueKey('settings_inline_bar'),
                    child: ClipRect(
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                        child: Container(
                          padding: EdgeInsets.only(top: topInset),
                          height: topInset + 42,
                          decoration: BoxDecoration(
                            color: c.chromeSurface(isDark),
                            border: Border(
                              bottom: BorderSide(color: c.hairline, width: 0.6),
                            ),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            'Settings',
                            style: AppTheme.bodyFont(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w600,
                              color: c.inkPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );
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
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: c.inkMuted.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 8),
            ListTile(
              leading: Icon(ReiconIcons.refresh, color: c.ytCoral),
              title: const Text('Sync YT Music Playlists Now'),
              subtitle: const Text(
                'Pull Liked Music & playlists from your Google account',
              ),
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
          content:
              Text("Couldn't verify the Google session. Try signing in again."),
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
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: c.inkMuted.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 8),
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
                        content: Text(
                          'Synced $count Spotify playlist${count == 1 ? '' : 's'}.',
                        ),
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

}

Future<void> _showPipedInstancesDialog(
  BuildContext context,
  WidgetRef ref,
) async {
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

/// Secondary screen housing rare playback fallback controls so primary Settings
/// stays scannable while keeping PoToken reset and Piped URL overrides reachable.
class _AdvancedSettingsScreen extends ConsumerStatefulWidget {
  const _AdvancedSettingsScreen();

  @override
  ConsumerState<_AdvancedSettingsScreen> createState() =>
      _AdvancedSettingsScreenState();
}

class _AdvancedSettingsScreenState
    extends ConsumerState<_AdvancedSettingsScreen> {
  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final pipedCount = ref.watch(
      libraryControllerProvider.select((s) => s.pipedInstances.length),
    );
    final hasTrack = ref.watch(
      playerControllerProvider.select((s) => s.currentTrack != null),
    );
    final hasPoToken = ref.read(innerTubeServiceProvider).hasActivePoToken;

    return Scaffold(
      backgroundColor: c.baseBg,
      appBar: AppBar(
        backgroundColor: c.baseBg,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        title: Text(
          'Advanced',
          style: AppTheme.editorialFont(fontSize: 20, color: c.inkPrimary),
        ),
      ),
      body: Stack(
        children: [
          ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              4,
              16,
              senritsuBottomDockClearance(
                context,
                hasTrack: hasTrack,
                includeTabBar: false,
              ),
            ),
            children: [
              const InsetGroupLabel(
                'Stream Fallbacks',
                padding: EdgeInsets.fromLTRB(14, 8, 14, 7),
              ),
              InsetGroupCard(
                child: Column(
                  children: [
                    _SettingsRow(
                      leading: Icon(
                        ReiconIcons.sparkles,
                        size: 18,
                        color: c.accentPrimary,
                      ),
                      title: 'Anonymous PoToken (Anti-403)',
                      subtitle: hasPoToken
                          ? 'Active · Incognito WebView, no sign-in'
                          : 'Generated on play · No Google account risk',
                      trailing: _InlineAction(
                        label: 'Reset',
                        onTap: () {
                          ref
                              .read(innerTubeServiceProvider)
                              .invalidatePoToken();
                          setState(() {});
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'PoToken reset. A new one will be made on next play.',
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const InsetGroupDivider(),
                    _SettingsRow(
                      leading: Icon(
                        ReiconIcons.server,
                        size: 17.5,
                        color: c.accentSky,
                      ),
                      title: 'Piped Fallback Instances',
                      subtitle:
                          '$pipedCount active instance${pipedCount == 1 ? '' : 's'}',
                      trailing: Icon(
                        ReiconIcons.chevronRight,
                        size: 16,
                        color: c.inkMuted,
                      ),
                      onTap: () => _showPipedInstancesDialog(context, ref),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                child: Text(
                  'Only used automatically when primary audio stream resolution returns an error or 403.',
                  style: AppTheme.bodyFont(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w400,
                    color: c.inkMuted,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
          const PushedMiniPlayerDock(),
        ],
      ),
    );
  }
}

class _SettingsRow extends StatelessWidget {
  final Widget leading;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double minHeight;

  const _SettingsRow({
    required this.leading,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.minHeight = 50,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final body = ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        child: Row(
          children: [
            SizedBox(width: 26, height: 26, child: Center(child: leading)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.bodyFont(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: c.inkPrimary,
                      height: 1.24,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 1.5),
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.bodyFont(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w400,
                        color: c.inkSecondary,
                        height: 1.25,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              trailing!,
            ],
          ],
        ),
      ),
    );

    if (onTap == null && onLongPress == null) return body;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: body,
    );
  }
}

class _SettingsSegmentedRow<T> extends StatelessWidget {
  final Widget leading;
  final String title;
  final String subtitle;
  final Widget? trailing;
  final List<SenritsuSegment<T>> segments;
  final T selected;
  final ValueChanged<T> onChanged;

  const _SettingsSegmentedRow({
    required this.leading,
    required this.title,
    required this.subtitle,
    this.trailing,
    required this.segments,
    required this.selected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      child: Column(
        children: [
          Row(
            children: [
              SizedBox(width: 26, height: 26, child: Center(child: leading)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: AppTheme.bodyFont(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: c.inkPrimary,
                        height: 1.24,
                      ),
                    ),
                    const SizedBox(height: 1.5),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.bodyFont(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w400,
                        color: c.inkSecondary,
                        height: 1.25,
                      ),
                    ),
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 9),
          Padding(
            padding: const EdgeInsets.only(left: 38),
            child: SenritsuSegmentedControl<T>(
              height: 30,
              borderRadius: 8.5,
              segments: segments,
              selected: selected,
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}

class _ConnectionTrailing extends StatelessWidget {
  final bool connected;
  final Color dotColor;

  const _ConnectionTrailing({
    required this.connected,
    required this.dotColor,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (connected) ...[
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
        ],
        Text(
          connected ? 'Connected' : 'Sign in',
          style: AppTheme.bodyFont(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            color: c.inkSecondary,
          ),
        ),
        const SizedBox(width: 3),
        Icon(ReiconIcons.chevronRight, size: 15, color: c.inkMuted),
      ],
    );
  }
}

class _InlineAction extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const _InlineAction({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Text(
          label,
          style: AppTheme.bodyFont(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: c.accentPrimary,
          ),
        ),
      ),
    );
  }
}

class _LabeledSlider extends StatelessWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  const _LabeledSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    return Row(
      children: [
        SizedBox(
          width: 40,
          child: Text(label, style: AppTheme.monoFont(color: c.inkSecondary)),
        ),
        Expanded(
          child: Slider(
            value: value,
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
      ],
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
    final isDark = context.isDarkTheme;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? c.accentPrimary.withValues(alpha: isDark ? 0.16 : 0.12)
              : c.tonalFill(isDark),
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: selected
                ? c.accentPrimary.withValues(alpha: 0.55)
                : Colors.transparent,
            width: 1.4,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [swatchA, swatchA, swatchB, swatchB],
                  stops: const [0.0, 0.5, 0.5, 1.0],
                ),
                border: Border.all(
                  color: c.inkPrimary.withValues(alpha: isDark ? 0.18 : 0.16),
                  width: 1,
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
                      color: c.inkPrimary,
                      height: 1.18,
                    ),
                  ),
                  Text(
                    jpTag,
                    style: AppTheme.editorialFont(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w500,
                      color: c.inkMuted,
                      letterSpacing: 0,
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
