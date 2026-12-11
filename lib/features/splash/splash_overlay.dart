import 'package:material_ui/material_ui.dart';
import 'package:flutter_animate/flutter_animate.dart';
import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';

/// Smooth startup splash overlay featuring the Senritsu vinyl emblem & soft breathing glow.
class SplashOverlay extends StatefulWidget {
  final VoidCallback onFinished;

  const SplashOverlay({super.key, required this.onFinished});

  @override
  State<SplashOverlay> createState() => _SplashOverlayState();
}

class _SplashOverlayState extends State<SplashOverlay> {
  bool _exiting = false;

  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(milliseconds: 950), () {
      if (!mounted) return;
      setState(() => _exiting = true);
      Future.delayed(const Duration(milliseconds: 420), () {
        if (mounted) widget.onFinished();
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;

    return IgnorePointer(
      ignoring: _exiting,
      child: AnimatedOpacity(
        opacity: _exiting ? 0.0 : 1.0,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeOutCubic,
        child: ColoredBox(
          color: c.baseBg,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 112,
                  height: 112,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(28),
                    boxShadow: [
                      BoxShadow(
                        color: c.accentPrimary.withValues(alpha: 0.34),
                        blurRadius: 36,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(28),
                    child: Image.asset(
                      'assets/icon/app_icon.png',
                      fit: BoxFit.cover,
                      cacheWidth:
                          (112 * MediaQuery.devicePixelRatioOf(context)).round(),
                    ),
                  ),
                )
                    .animate()
                    .fadeIn(duration: 420.ms, curve: Curves.easeOut)
                    .scale(
                      begin: const Offset(0.82, 0.82),
                      end: const Offset(1.0, 1.0),
                      duration: 580.ms,
                      curve: Curves.easeOutBack,
                    ),
                const SizedBox(height: 18),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      AppConstants.appName,
                      style: AppTheme.displayFont(
                        fontSize: 28,
                        fontWeight: FontWeight.w700,
                        color: c.inkPrimary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      AppConstants.appSubtitle,
                      style: AppTheme.displayFont(
                        fontSize: 16,
                        color: c.accentPrimary,
                      ),
                    ),
                  ],
                )
                    .animate(delay: 150.ms)
                    .fadeIn(duration: 380.ms)
                    .slideY(begin: 0.16, end: 0, curve: Curves.easeOutCubic),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
