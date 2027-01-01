import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';
import 'package:prism_ui/outer_shadows.dart';
import 'package:prism_ui/prism_ui.dart';

enum AuraTone { card, block, inset }

class AuraMaterial extends StatelessWidget {
  const AuraMaterial({
    super.key,
    required this.shape,
    this.tone = AuraTone.card,
    this.selected = false,
    this.tint,
    required this.child,
  });

  final OutlinedBorder shape;
  final AuraTone tone;
  final bool selected;
  final Color? tint;
  final Widget child;

  static ShapeDecoration decorationOf(
    BuildContext context, {
    required OutlinedBorder shape,
    AuraTone tone = AuraTone.card,
    bool selected = false,
    Color? tint,
  }) {
    final scheme = context.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final base = switch (tone) {
      AuraTone.card => SurfaceLevel.card.colorOf(scheme),
      AuraTone.block => SurfaceLevel.block.colorOf(scheme),
      AuraTone.inset => SurfaceLevel.inset.colorOf(scheme),
    };
    final (baseAlpha, hiStart, hiEnd, rimAlpha) = switch ((tone, dark)) {
      (AuraTone.card, false) => (0.72, 0.22, 0.04, 0.42),
      (AuraTone.card, true) => (0.66, 0.10, 0.02, 0.14),
      (AuraTone.block, false) => (0.55, 0.12, 0.02, 0.28),
      (AuraTone.block, true) => (0.50, 0.06, 0.01, 0.08),
      (AuraTone.inset, false) => (0.50, 0.10, 0.02, 0.24),
      (AuraTone.inset, true) => (0.45, 0.05, 0.01, 0.07),
    };
    final accent = selected ? (tint ?? scheme.primary) : null;
    Color lit(double highlight) {
      final color = Color.alphaBlend(
        const Color(0xFFFFFFFF).withValues(alpha: highlight),
        base,
      );
      final top = accent == null
          ? color
          : Color.alphaBlend(accent.withValues(alpha: 0.12), color);
      return top.withValues(alpha: baseAlpha);
    }

    return ShapeDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [lit(hiStart), lit(hiEnd)],
      ),
      shape: shape.copyWith(
        side: BorderSide(
          color: accent != null
              ? accent.withValues(alpha: 0.42)
              : const Color(0xFFFFFFFF).withValues(alpha: rimAlpha),
          width: 0.8,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: decorationOf(
        context,
        shape: shape,
        tone: tone,
        selected: selected,
        tint: tint,
      ),
      child: child,
    );
  }
}

class AuraOuterShadow extends StatelessWidget {
  const AuraOuterShadow({
    super.key,
    required this.shape,
    required this.shadows,
    required this.child,
  });

  final OutlinedBorder shape;
  final List<BoxShadow>? shadows;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final shadows = this.shadows;
    if (shadows == null || shadows.isEmpty) {
      return child;
    }
    return CustomPaint(
      painter: _AuraOuterShadowPainter(
        shape: shape,
        shadows: shadows,
        textDirection: Directionality.of(context),
      ),
      child: child,
    );
  }
}

class _AuraOuterShadowPainter extends CustomPainter {
  const _AuraOuterShadowPainter({
    required this.shape,
    required this.shadows,
    required this.textDirection,
  });

  final OutlinedBorder shape;
  final List<BoxShadow> shadows;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    final rect = Offset.zero & size;
    paintOuterShadows(
      canvas,
      shape.getOuterPath(rect, textDirection: textDirection),
      rect,
      shadows,
      (shadow) {
        final paint = shadow.toPaint();
        final shadowRect = rect
            .shift(shadow.offset)
            .inflate(shadow.spreadRadius);
        if (shape.preferPaintInterior) {
          shape.paintInterior(
            canvas,
            shadowRect,
            paint,
            textDirection: textDirection,
          );
        } else {
          canvas.drawPath(
            shape.getOuterPath(shadowRect, textDirection: textDirection),
            paint,
          );
        }
      },
    );
  }

  @override
  bool shouldRepaint(_AuraOuterShadowPainter oldDelegate) =>
      oldDelegate.shape != shape ||
      !listEquals(oldDelegate.shadows, shadows) ||
      oldDelegate.textDirection != textDirection;
}
