import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import 'appearance.dart';

const _crossfade = Duration(milliseconds: 700);
const _idleStrength = 0.45;

class AuraBackdrop extends StatelessWidget {
  const AuraBackdrop({super.key});

  @override
  Widget build(BuildContext context) {
    final running = context.auraRunning;
    return TweenAnimationBuilder<double>(
      tween: Tween(end: running ? 1.0 : _idleStrength),
      duration: context.motionDuration(_crossfade),
      curve: Curves.easeInOut,
      builder: (context, strength, _) => RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _AuraPainter(
            colorScheme: context.colorScheme,
            strength: strength,
          ),
        ),
      ),
    );
  }
}

class _AuraPainter extends CustomPainter {
  const _AuraPainter({required this.colorScheme, required this.strength});

  final ColorScheme colorScheme;
  final double strength;

  void _blob(
    Canvas canvas,
    Rect rect,
    Offset center,
    double radius,
    Color color,
    double alpha,
  ) {
    final paint = Paint()
      ..shader = ui.Gradient.radial(center, radius, [
        color.withValues(alpha: alpha * strength),
        color.withValues(alpha: 0),
      ]);
    canvas.drawRect(rect, paint);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final dark = colorScheme.brightness == Brightness.dark;
    canvas.drawRect(
      rect,
      Paint()..color = SurfaceLevel.page.colorOf(colorScheme),
    );
    final width = size.width;
    _blob(
      canvas,
      rect,
      Offset(width * 0.85, size.height * 0.06),
      width * 0.95,
      colorScheme.primary,
      dark ? 0.26 : 0.16,
    );
    _blob(
      canvas,
      rect,
      Offset(width * 0.10, size.height * 0.72),
      width * 0.8,
      colorScheme.secondary,
      dark ? 0.16 : 0.10,
    );
    _blob(
      canvas,
      rect,
      Offset(width * 0.5, size.height * 1.05),
      width * 0.7,
      colorScheme.tertiary,
      dark ? 0.10 : 0.06,
    );
  }

  @override
  bool shouldRepaint(_AuraPainter oldDelegate) =>
      oldDelegate.colorScheme != colorScheme ||
      oldDelegate.strength != strength;
}
