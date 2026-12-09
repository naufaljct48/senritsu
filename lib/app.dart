import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reicons/reicons.dart';
import 'core/constants/app_constants.dart';
import 'core/theme/app_theme.dart';
import 'core/widgets/bounce_tap.dart';
import 'data/models/theme_settings.dart';
import 'features/home/home_screen.dart';
import 'features/library/library_screen.dart';
import 'features/player/fluid_background.dart';
import 'features/player/mini_player.dart';
import 'features/search/search_screen.dart';
import 'features/settings/settings_screen.dart';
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
    // Much tighter resistance than default Flutter BouncingScrollPhysics (0.52 * (1-x)^2)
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
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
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
      final mb = ref.read(themeControllerProvider).maxStreamCacheMb;
      ref.read(audioHandlerProvider).setMaxStreamCacheMb(mb);
    });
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
    final player = ref.watch(playerControllerProvider);
    final c = context.senritsu;
    final isDark = context.isDarkTheme;

    final bgColors = themeSettings.backgroundStyle == BackgroundStyle.albumFluid
        ? (isDark ? player.albumDarkPalette : player.albumLightPalette)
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
            ),
          2 => const LibraryScreen(key: ValueKey('tab_library')),
          _ => const SettingsScreen(key: ValueKey('tab_settings')),
        };

    return Scaffold(
      extendBody: true,
      backgroundColor: Colors.transparent,
      body: Stack(
        children: [
          FluidBackground(
            colors: bgColors,
            style: themeSettings.backgroundStyle,
            customPhotoPath: themeSettings.customPhotoPath,
            blurSigma: themeSettings.backgroundBlur,
            dimOpacity: themeSettings.backgroundDim,
            child: Stack(
              children: [
                // Smooth directional slide + fade transition between bottom nav tabs
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 280),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, animation) {
                    final offsetTween = Tween<Offset>(
                      begin: Offset(movingForward ? 0.045 : -0.045, 0),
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
                // Top status-bar fade scrim
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  height: MediaQuery.of(context).padding.top + 14,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            c.baseBg.withValues(alpha: 0.92),
                            c.baseBg.withValues(alpha: 0.0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                // Bottom dock fade scrim
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: player.currentTrack != null ? 195 : 120,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            c.baseBg.withValues(alpha: 0.0),
                            c.baseBg.withValues(alpha: 0.88),
                            c.baseBg,
                          ],
                          stops: const [0.0, 0.45, 0.80],
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: SafeArea(
                    top: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const MiniPlayer(),
                        _FloatingGlassNavBar(
                          selectedIndex: _index,
                          onSelected: _selectTab,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_showSplash)
            SplashOverlay(
              onFinished: () => setState(() => _showSplash = false),
            ),
        ],
      ),
    );
  }
}

class _FloatingGlassNavBar extends StatelessWidget {
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  const _FloatingGlassNavBar({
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

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(26),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
          child: Container(
            height: 62,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: c.pillBg,
              borderRadius: BorderRadius.circular(26),
              border: Border.all(color: c.cardBorder),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.14),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: List.generate(_items.length, (i) {
                final active = i == selectedIndex;
                final item = _items[i];
                return Expanded(
                  child: BounceTap(
                    pressedScale: 0.90,
                    haptic: false,
                    onTap: () => onSelected(i),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 240),
                      curve: Curves.easeOutBack,
                      margin: const EdgeInsets.symmetric(
                        vertical: 7,
                        horizontal: 3,
                      ),
                      decoration: BoxDecoration(
                        color: active
                            ? c.accentPrimary.withValues(alpha: 0.18)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            active ? item.$2 : item.$1,
                            size: 20,
                            color: active ? c.accentPrimary : c.inkMuted,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            item.$3,
                            style: AppTheme.bodyFont(
                              fontSize: 10.5,
                              fontWeight:
                                  active ? FontWeight.w700 : FontWeight.w500,
                              color: active ? c.accentPrimary : c.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      ),
    );
  }
}
