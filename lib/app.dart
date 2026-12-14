import 'dart:math' as math;
import 'dart:ui';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reicons/reicons.dart';
import 'core/app_log.dart';
import 'core/constants/app_constants.dart';
import 'core/theme/app_theme.dart';
import 'core/widgets/glass_card.dart';
import 'data/models/theme_settings.dart';
import 'data/services/update_service.dart';
import 'features/home/home_screen.dart';
import 'features/library/library_screen.dart';
import 'features/player/fluid_background.dart';
import 'features/player/mini_player.dart';
import 'features/search/search_screen.dart';
import 'features/settings/settings_screen.dart';
import 'features/settings/update_dialog.dart';
import 'features/splash/splash_overlay.dart';
import 'state/player_controller.dart';
import 'state/providers.dart';
import 'state/theme_controller.dart';

/// Tight, authentic iOS rubber-band bounce physics (prevents overly loose overscroll).
class _TightBouncingScrollPhysics extends BouncingScrollPhysics {
  const _TightBouncingScrollPhysics({super.parent});

  @override
  _TightBouncingScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return _TightBouncingScrollPhysics(parent: buildParent(ancestor));
  }

  @override
  double frictionFactor(double overscrollFraction) {
    return 0.18 * math.pow(1 - overscrollFraction, 3);
  }
}

/// Enables crisp, tight iOS-style overscroll bouncing on EVERY scrollable view.
class _SenritsuBouncingScrollBehavior extends MaterialScrollBehavior {
  const _SenritsuBouncingScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const _TightBouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics());
}

class SenritsuApp extends ConsumerWidget {
  const SenritsuApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeSettings = ref.watch(themeControllerProvider);

    // Keep LocalStreamProxy's LRU cache cap synchronized with Settings
    ref.listen<int>(
      themeControllerProvider.select((s) => s.maxStreamCacheMb),
      (_, mb) => ref.read(audioHandlerProvider).setMaxStreamCacheMb(mb),
    );

    return MaterialApp(
      title: AppConstants.appName,
      debugShowCheckedModeBanner: false,
      scrollBehavior: const _SenritsuBouncingScrollBehavior(),
      themeMode: themeSettings.themeMode,
      theme: AppTheme.lightFor(themeSettings.palette),
      darkTheme: AppTheme.darkFor(themeSettings.palette),
      home: const _MainShell(),
    );
  }
}

class _MainShell extends ConsumerStatefulWidget {
  const _MainShell();

  @override
  ConsumerState<_MainShell> createState() => _MainShellState();
}

class _MainShellState extends ConsumerState<_MainShell> {
  int _index = 0;
  int _prevIndex = 0;
  String? _pendingQuickSearch;
  bool _showSplash = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      logEvent('app', 'first frame');
      final mb = ref.read(themeControllerProvider).maxStreamCacheMb;
      ref.read(audioHandlerProvider).setMaxStreamCacheMb(mb);
    });
  }

  // Runs once per launch, after the splash overlay has gone (it only shows once).
  Future<void> _checkForUpdate() async {
    try {
      final update = await fetchAppUpdate();
      logEvent(
        'update',
        update == null
            ? 'none'
            : 'current=${AppConstants.appVersion} latest=${update.version}',
      );
      if (update == null || !mounted) return;
      final skipped =
          await ref.read(localStorageProvider).getSkippedUpdateVersion();
      if (update.version == skipped || !mounted) return;
      await showUpdateDialog(context, update);
    } catch (e) {
      logEvent('update', 'error=${sanitizeLogError(e)}');
    }
  }

  void _selectTab(int next) {
    if (next == _index) return;
    HapticFeedback.selectionClick();
    setState(() {
      _prevIndex = _index;
      _index = next;
    });
  }

  void _openQuickSearch(String query) {
    setState(() {
      _pendingQuickSearch = query;
      _prevIndex = _index;
      _index = 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    final themeSettings = ref.watch(themeControllerProvider);
    final hasTrack = ref.watch(
      playerControllerProvider.select((s) => s.currentTrack != null),
    );
    final isDark = context.isDarkTheme;
    final c = context.senritsu;

    final bgColors = themeSettings.backgroundStyle == BackgroundStyle.albumFluid
        ? ref.watch(
            playerControllerProvider.select(
              (s) => isDark ? s.albumDarkPalette : s.albumLightPalette,
            ),
          )
        : themeSettings.backgroundStyle.presetColors(isDark);

    final movingForward = _index >= _prevIndex;

    Widget currentScreen() => switch (_index) {
          0 => HomeScreen(
              key: const ValueKey('tab_home'),
              onQuickSearch: _openQuickSearch,
              onOpenLibrary: () => _selectTab(2),
            ),
          1 => SearchScreen(
              key: const ValueKey('tab_search'),
              initialQuery: _pendingQuickSearch,
              onInitialQueryConsumed: () => _pendingQuickSearch = null,
            ),
          2 => const LibraryScreen(key: ValueKey('tab_library')),
          _ => const SettingsScreen(key: ValueKey('tab_settings')),
        };

    final overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarContrastEnforced: false,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      systemNavigationBarIconBrightness:
          isDark ? Brightness.light : Brightness.dark,
    );

    final chromeBg = c.chromeSurface(isDark);
    final baseTheme = Theme.of(context);
    final dockClearance =
        senritsuBottomDockClearance(context, hasTrack: hasTrack);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Theme(
        data: baseTheme.copyWith(
          snackBarTheme: baseTheme.snackBarTheme.copyWith(
            insetPadding: EdgeInsets.fromLTRB(
              16,
              5,
              16,
              math.max(0.0, dockClearance - 8.0),
            ),
          ),
        ),
        child: Scaffold(
        extendBody: true,
        extendBodyBehindAppBar: true,
        // Let the keyboard overlay the flush tab bar like native iOS UITabBarController
        // instead of lifting a gap underneath or bouncing the bar during keyboard transitions.
        resizeToAvoidBottomInset: false,
        backgroundColor: bgColors.first,
        body: Stack(
          fit: StackFit.expand,
          children: [
            FluidBackground(
              colors: bgColors,
              style: themeSettings.backgroundStyle,
              customPhotoPath: themeSettings.customPhotoPath,
              blurSigma: themeSettings.backgroundBlur,
              dimOpacity: themeSettings.backgroundDim,
              animate: false,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 240),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (child, animation) {
                      final offsetTween = Tween<Offset>(
                        begin: Offset(movingForward ? 0.035 : -0.035, 0),
                        end: Offset.zero,
                      );
                      return FadeTransition(
                        opacity: animation,
                        child: SlideTransition(
                          position: offsetTween.animate(animation),
                          child: child,
                        ),
                      );
                    },
                    child: currentScreen(),
                  ),
                  // Full-bleed bottom chrome pinned flush to the physical screen edge
                  // on every device (no outer SafeArea gap; bottom inset lives inside the bar).
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (hasTrack)
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  chromeBg.withValues(alpha: 0.0),
                                  chromeBg.withValues(alpha: 0.78),
                                  chromeBg,
                                ],
                                stops: const [0.0, 0.50, 1.0],
                              ),
                            ),
                            child: const MiniPlayer(
                              margin: EdgeInsets.fromLTRB(10, 6, 10, 8),
                            ),
                          ),
                        DockedGlassTabBar(
                          selectedIndex: _index,
                          onSelected: _selectTab,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (_showSplash)
              SplashOverlay(
                onFinished: () {
                  setState(() => _showSplash = false);
                  logEvent('app', 'splash finished');
                  _checkForUpdate();
                },
              ),
          ],
        ),
      ),
      ),
    );
  }
}

/// Full-width frosted iOS tab bar extending all the way through the bottom
/// system inset so no gap or bleeding content can appear beneath it.
class DockedGlassTabBar extends StatelessWidget {
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  const DockedGlassTabBar({
    super.key,
    required this.selectedIndex,
    required this.onSelected,
  });

  static const _items = [
    (ReiconIcons.home, ReiconFilledIcons.home, 'Home'),
    (ReiconIcons.search, ReiconFilledIcons.search, 'Search'),
    (ReiconIcons.musicLibrary, ReiconFilledIcons.musicLibrary, 'Library'),
    (ReiconIcons.settings, ReiconFilledIcons.settings, 'Settings'),
  ];

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final isDark = context.isDarkTheme;
    // Use viewPadding so the bar remains flush through the home-indicator zone
    // and avoids horizontal notch cutouts in landscape even over a keyboard.
    final viewPad = MediaQuery.viewPaddingOf(context);
    final bottomPad = math.max(viewPad.bottom, 6.0);
    final leftPad = math.max(viewPad.left, 4.0);
    final rightPad = math.max(viewPad.right, 4.0);

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: RepaintBoundary(
        child: ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: Container(
              width: double.infinity,
              padding: EdgeInsets.only(
                top: senritsuTabBarTopPadding,
                left: leftPad,
                right: rightPad,
                bottom: bottomPad,
              ),
              decoration: BoxDecoration(
                color: c.chromeSurface(isDark),
                border: Border(
                  top: BorderSide(color: c.hairline, width: 0.6),
                ),
              ),
              child: SizedBox(
                height: senritsuTabBarContentHeight,
                child: Row(
                  children: List.generate(_items.length, (i) {
                    final active = i == selectedIndex;
                    final item = _items[i];
                    final color = active ? c.accentPrimary : c.inkMuted;
                    return Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onSelected(i),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              active ? item.$2 : item.$1,
                              size: 21,
                              color: color,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              item.$3,
                              maxLines: 1,
                              overflow: TextOverflow.fade,
                              softWrap: false,
                              style: AppTheme.bodyFont(
                                fontSize: 10.5,
                                fontWeight:
                                    active ? FontWeight.w600 : FontWeight.w500,
                                color: color,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
