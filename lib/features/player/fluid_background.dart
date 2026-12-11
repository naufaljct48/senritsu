import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:material_ui/material_ui.dart';
import '../../core/theme/app_theme.dart';
import '../../data/models/theme_settings.dart';

/// Ultra-light, battery-friendly Senritsu backdrop:
/// - Isolates shader repaints inside a `RepaintBoundary` driven by a `ChangeNotifier`
///   so `widget.child` is NEVER rebuilt by background frames!
/// - When `animate == false` (browse tabs: Home/Search/Library/Settings), smoothly
///   transitions colors over ~700ms when tracks/themes change, then STOPS the timer
///   completely (0% idle GPU & 0 frame drops while scrolling!).
/// - When `animate == true` (Full Player), runs gentle ambient motion capped at ~15fps
///   and pauses automatically whenever the app goes to background, the subtree's
///   [TickerMode] is disabled, or custom photo is active.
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
    with WidgetsBindingObserver {
  static ui.FragmentProgram? _sharedProgram;

  // Ambient paint rate (~16 fps) and color-transition paint rate (~30 fps).
  static const _ambientInterval = Duration(milliseconds: 64);
  static const _transitionInterval = Duration(milliseconds: 32);
  // Shader time advances one 60 Hz frame per paint interval; the ambient
  // motion speed of fluid_mesh.frag is tuned to that rate.
  static const _shaderSecPerInterval = 1 / 60;

  late final _FluidPaintNotifier _paintNotifier;
  // A one-shot Timer instead of a vsync Ticker: an active Ticker asks the
  // engine for a frame on every vsync even when the paint itself is throttled,
  // so the timer only schedules frames at the paint rate. Unlike a Ticker it
  // is not muted by TickerMode, so [_tickerModeEnabled] is checked by hand.
  Timer? _timer;
  Duration _interval = _ambientInterval;
  final Stopwatch _sinceLastPaint = Stopwatch();
  bool _hasValidCustomPhoto = false;
  bool _appResumed = true;
  bool _tickerModeEnabled = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _paintNotifier = _FluidPaintNotifier(widget.colors);
    _checkCustomPhotoAsync();
    _loadShader();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerModeEnabled = TickerMode.valuesOf(context).enabled;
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
    // Hidden (e.g. offstage under an opaque route): jump straight to the new
    // palette so it is already in place when the subtree is shown again.
    if (!_tickerModeEnabled && !_colorsConverged()) {
      for (int i = 0; i < 4; i++) {
        _paintNotifier.colors[i] = widget.colors[i % widget.colors.length];
      }
      _paintNotifier.tick();
    }
    final needTicker = _appResumed &&
        _tickerModeEnabled &&
        !_hasValidCustomPhoto &&
        (widget.animate || !_colorsConverged());
    if (needTicker) {
      if (_timer == null) {
        _sinceLastPaint
          ..reset()
          ..start();
        _scheduleNext();
      }
    } else {
      _stopTimer();
    }
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
    _sinceLastPaint.stop();
  }

  void _scheduleNext() {
    _interval = _colorsConverged() ? _ambientInterval : _transitionInterval;
    _timer = Timer(_interval, _onTick);
  }

  void _onTick() {
    final dt = _sinceLastPaint.elapsedMicroseconds / 1e6;
    _sinceLastPaint
      ..reset()
      ..start();

    final converged = _colorsConverged();
    if (!converged) {
      final lerpFactor = (dt * 4.5).clamp(0.06, 0.35);
      for (int i = 0; i < 4; i++) {
        final target = widget.colors[i % widget.colors.length];
        _paintNotifier.colors[i] =
            Color.lerp(_paintNotifier.colors[i], target, lerpFactor)!;
      }
    }

    if (widget.animate) {
      _paintNotifier.time += dt *
          _shaderSecPerInterval /
          (_interval.inMicroseconds / 1e6);
    }

    _paintNotifier.tick();

    // Stop once colors finish transitioning on browse screens.
    if (!widget.animate && _colorsConverged()) {
      for (int i = 0; i < 4; i++) {
        _paintNotifier.colors[i] = widget.colors[i % widget.colors.length];
      }
      _paintNotifier.tick();
      _stopTimer();
      return;
    }
    _scheduleNext();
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
    _stopTimer();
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
