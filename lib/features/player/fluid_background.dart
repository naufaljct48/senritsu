import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import '../../core/theme/app_theme.dart';
import '../../data/models/theme_settings.dart';

/// Ultra-light, battery-friendly Senritsu backdrop:
/// - Isolates shader repaints inside a `RepaintBoundary` driven by a `ChangeNotifier`
///   so `widget.child` is NEVER rebuilt by background frames!
/// - When `animate == false` (browse tabs: Home/Search/Library/Settings), smoothly
///   transitions colors over ~700ms when tracks/themes change, then STOPS the ticker
///   completely (0% idle GPU & 0 frame drops while scrolling!).
/// - When `animate == true` (Full Player), runs gentle ambient motion capped at ~15fps
///   and pauses automatically whenever the app goes to background or custom photo is active.
class FluidBackground extends StatefulWidget {
  final List<Color> colors;
  final BackgroundStyle style;
  final String? customPhotoPath;
  final double blurSigma;
  final double dimOpacity;
  final bool animate;
  final Widget? child;

  const FluidBackground({
    super.key,
    required this.colors,
    this.style = BackgroundStyle.albumFluid,
    this.customPhotoPath,
    this.blurSigma = 18.0,
    this.dimOpacity = 0.35,
    this.animate = true,
    this.child,
  });

  @override
  State<FluidBackground> createState() => _FluidBackgroundState();
}

class _FluidPaintNotifier extends ChangeNotifier {
  double time = 0;
  late List<Color> colors;

  _FluidPaintNotifier(List<Color> initial)
      : colors = List<Color>.generate(4, (i) => initial[i % initial.length]);

  void tick() => notifyListeners();
}

class _FluidBackgroundState extends State<FluidBackground>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static ui.FragmentProgram? _sharedProgram;

  late final _FluidPaintNotifier _paintNotifier;
  late final Ticker _ticker;
  double _lastTickSec = 0;
  double _lastPaintedSec = -1;
  bool _hasValidCustomPhoto = false;
  bool _appResumed = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _paintNotifier = _FluidPaintNotifier(widget.colors);
    _checkCustomPhotoAsync();
    _loadShader();

    _ticker = createTicker(_onTick);
    _syncTickerState();
  }

  Future<void> _loadShader() async {
    if (_sharedProgram != null) return;
    try {
      final program =
          await ui.FragmentProgram.fromAsset('shaders/fluid_mesh.frag');
      _sharedProgram = program;
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _checkCustomPhotoAsync() async {
    final path = widget.customPhotoPath;
    final shouldUse = widget.style == BackgroundStyle.customPhoto &&
        path != null &&
        path.isNotEmpty;
    final exists = shouldUse ? await File(path).exists() : false;
    if (mounted && exists != _hasValidCustomPhoto) {
      setState(() => _hasValidCustomPhoto = exists);
      _syncTickerState();
    }
  }

  bool _colorsConverged() {
    for (int i = 0; i < 4; i++) {
      final cur = _paintNotifier.colors[i];
      final dst = widget.colors[i % widget.colors.length];
      if ((cur.r - dst.r).abs() > 0.008 ||
          (cur.g - dst.g).abs() > 0.008 ||
          (cur.b - dst.b).abs() > 0.008) {
        return false;
      }
    }
    return true;
  }

  void _syncTickerState() {
    final needTicker =
        _appResumed && !_hasValidCustomPhoto && (widget.animate || !_colorsConverged());
    if (needTicker) {
      if (!_ticker.isActive) {
        _lastTickSec = 0;
        _lastPaintedSec = -1;
        _ticker.start();
      }
    } else {
      if (_ticker.isActive) {
        _ticker.stop();
      }
    }
  }

  void _onTick(Duration elapsed) {
    final sec = elapsed.inMilliseconds / 1000.0;
    final dt = (_lastTickSec == 0) ? 0.016 : (sec - _lastTickSec);
    _lastTickSec = sec;

    final converged = _colorsConverged();

    // Throttle to ~16fps when ambient-only, ~30fps during color transitions
    final minFrameGap = converged ? 0.064 : 0.032;
    if (_lastPaintedSec >= 0 && (sec - _lastPaintedSec) < minFrameGap) {
      return;
    }
    _lastPaintedSec = sec;

    if (!converged) {
      final lerpFactor = (dt * 4.5).clamp(0.06, 0.35);
      for (int i = 0; i < 4; i++) {
        final target = widget.colors[i % widget.colors.length];
        _paintNotifier.colors[i] =
            Color.lerp(_paintNotifier.colors[i], target, lerpFactor)!;
      }
    }

    if (widget.animate) {
      _paintNotifier.time += dt;
    }

    _paintNotifier.tick();

    // Auto-stop ticker once colors finish transitioning on browse screens (0% idle GPU!)
    if (!widget.animate && _colorsConverged()) {
      for (int i = 0; i < 4; i++) {
        _paintNotifier.colors[i] = widget.colors[i % widget.colors.length];
      }
      _paintNotifier.tick();
      _ticker.stop();
    }
  }

  @override
  void didUpdateWidget(covariant FluidBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.style != widget.style ||
        oldWidget.customPhotoPath != widget.customPhotoPath) {
      _checkCustomPhotoAsync();
    }
    _syncTickerState();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appResumed = state == AppLifecycleState.resumed;
    _syncTickerState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _paintNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkTheme;

    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: _hasValidCustomPhoto
              ? _CustomPhotoLayer(
                  path: widget.customPhotoPath!,
                  blurSigma: widget.blurSigma,
                  dimOpacity: widget.dimOpacity,
                  isDark: isDark,
                )
              : _sharedProgram != null
                  ? CustomPaint(
                      painter: _FluidMeshPainter(
                        program: _sharedProgram!,
                        notifier: _paintNotifier,
                        vignetteStrength: isDark ? 0.38 : 0.06,
                      ),
                    )
                  : AnimatedBuilder(
                      animation: _paintNotifier,
                      builder: (_, _) => DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              _paintNotifier.colors[0],
                              _paintNotifier.colors[1],
                              _paintNotifier.colors[3],
                            ],
                          ),
                        ),
                      ),
                    ),
        ),
        if (widget.child != null) widget.child!,
      ],
    );
  }
}

class _CustomPhotoLayer extends StatelessWidget {
  final String path;
  final double blurSigma;
  final double dimOpacity;
  final bool isDark;

  const _CustomPhotoLayer({
    required this.path,
    required this.blurSigma,
    required this.dimOpacity,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final scrimColor =
        isDark ? const Color(0xFF0E1018) : const Color(0xFFF6F1E7);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (blurSigma > 0.5)
          ImageFiltered(
            imageFilter: ui.ImageFilter.blur(
              sigmaX: blurSigma,
              sigmaY: blurSigma,
            ),
            child: Image.file(
              File(path),
              fit: BoxFit.cover,
              cacheWidth: 900,
            ),
          )
        else
          Image.file(
            File(path),
            fit: BoxFit.cover,
            cacheWidth: 1080,
          ),
        ColoredBox(
          color: scrimColor.withValues(alpha: dimOpacity.clamp(0.05, 0.85)),
        ),
      ],
    );
  }
}

class _FluidMeshPainter extends CustomPainter {
  final ui.FragmentProgram program;
  final _FluidPaintNotifier notifier;
  final double vignetteStrength;

  _FluidMeshPainter({
    required this.program,
    required this.notifier,
    required this.vignetteStrength,
  }) : super(repaint: notifier);

  @override
  void paint(Canvas canvas, Size size) {
    final shader = program.fragmentShader();
    shader.setFloat(0, size.width);
    shader.setFloat(1, size.height);
    shader.setFloat(2, notifier.time);
    shader.setFloat(3, vignetteStrength);

    int idx = 4;
    for (int i = 0; i < 4; i++) {
      final color = notifier.colors[i];
      shader.setFloat(idx++, color.r);
      shader.setFloat(idx++, color.g);
      shader.setFloat(idx++, color.b);
    }

    canvas.drawRect(
      Offset.zero & size,
      Paint()..shader = shader,
    );
  }

  @override
  bool shouldRepaint(covariant _FluidMeshPainter oldDelegate) =>
      oldDelegate.vignetteStrength != vignetteStrength;
}
