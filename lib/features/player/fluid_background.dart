import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import '../../core/theme/app_theme.dart';
import '../../data/models/theme_settings.dart';

/// Unified Senritsu backdrop supporting:
/// 1. GPU-accelerated Ghibli/Lo-fi watercolor GLSL Fluid Mesh (from album colors or mood preset)
/// 2. Custom user gallery photo with adjustable Gaussian blur & dim scrim
class FluidBackground extends StatefulWidget {
  final List<Color> colors;
  final BackgroundStyle style;
  final String? customPhotoPath;
  final double blurSigma;
  final double dimOpacity;
  final Widget? child;

  const FluidBackground({
    super.key,
    required this.colors,
    this.style = BackgroundStyle.albumFluid,
    this.customPhotoPath,
    this.blurSigma = 18.0,
    this.dimOpacity = 0.35,
    this.child,
  });

  @override
  State<FluidBackground> createState() => _FluidBackgroundState();
}

class _FluidBackgroundState extends State<FluidBackground>
    with SingleTickerProviderStateMixin {
  ui.FragmentProgram? _program;
  late final Ticker _ticker;
  double _elapsedSeconds = 0;

  // Smooth color interpolation when album artwork changes
  late List<Color> _currentColors;

  @override
  void initState() {
    super.initState();
    _currentColors = List<Color>.from(widget.colors);
    _loadShader();
    _ticker = createTicker((elapsed) {
      if (!mounted) return;
      final dt = (elapsed.inMilliseconds / 1000.0) - _elapsedSeconds;
      _elapsedSeconds = elapsed.inMilliseconds / 1000.0;
      final lerpFactor = (dt * 2.2).clamp(0.02, 0.25);
      for (int i = 0; i < 4; i++) {
        final target = widget.colors[i % widget.colors.length];
        _currentColors[i] = Color.lerp(_currentColors[i], target, lerpFactor)!;
      }
      setState(() {});
    })..start();
  }

  @override
  void didUpdateWidget(covariant FluidBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_currentColors.length < 4) {
      _currentColors = List<Color>.generate(
        4,
        (i) => widget.colors[i % widget.colors.length],
      );
    }
  }

  Future<void> _loadShader() async {
    try {
      final program =
          await ui.FragmentProgram.fromAsset('shaders/fluid_mesh.frag');
      if (mounted) {
        setState(() => _program = program);
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkTheme;
    final hasCustomPhoto = widget.style == BackgroundStyle.customPhoto &&
        widget.customPhotoPath != null &&
        widget.customPhotoPath!.isNotEmpty &&
        File(widget.customPhotoPath!).existsSync();

    return Stack(
      fit: StackFit.expand,
      children: [
        if (hasCustomPhoto)
          _CustomPhotoLayer(
            path: widget.customPhotoPath!,
            blurSigma: widget.blurSigma,
            dimOpacity: widget.dimOpacity,
            isDark: isDark,
          )
        else if (_program != null)
          CustomPaint(
            painter: _FluidMeshPainter(
              shader: _program!.fragmentShader(),
              time: _elapsedSeconds,
              vignetteStrength: isDark ? 0.42 : 0.08,
              colors: _currentColors,
            ),
          )
        else
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  _currentColors[0],
                  _currentColors.length > 1 ? _currentColors[1] : _currentColors[0],
                ],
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
    final scrimColor = isDark ? const Color(0xFF0E1018) : const Color(0xFFF6F1E7);
    return Stack(
      fit: StackFit.expand,
      children: [
        ImageFiltered(
          imageFilter: ui.ImageFilter.blur(
            sigmaX: blurSigma,
            sigmaY: blurSigma,
          ),
          child: Image.file(
            File(path),
            fit: BoxFit.cover,
          ),
        ),
        ColoredBox(
          color: scrimColor.withValues(alpha: dimOpacity.clamp(0.05, 0.85)),
        ),
      ],
    );
  }
}

class _FluidMeshPainter extends CustomPainter {
  final ui.FragmentShader shader;
  final double time;
  final double vignetteStrength;
  final List<Color> colors;

  _FluidMeshPainter({
    required this.shader,
    required this.time,
    required this.vignetteStrength,
    required this.colors,
  });

  @override
  void paint(Canvas canvas, Size size) {
    shader.setFloat(0, size.width);
    shader.setFloat(1, size.height);
    shader.setFloat(2, time);
    shader.setFloat(3, vignetteStrength);

    int idx = 4;
    for (int i = 0; i < 4; i++) {
      final color = colors[i % colors.length];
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
      oldDelegate.time != time ||
      oldDelegate.vignetteStrength != vignetteStrength ||
      oldDelegate.colors != colors;
}
