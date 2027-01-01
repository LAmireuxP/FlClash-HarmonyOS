import 'dart:ui' show ClipOp, ImageFilter, lerpDouble;

import 'package:fl_clash/ui/appearance/appearance.dart';
import 'package:fl_clash/ui/appearance/aura_material.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import 'common.dart';

Color _litGlass(Color base, double highlight, double alpha) => Color.alphaBlend(
  const Color(0xFFFFFFFF).withValues(alpha: highlight),
  base,
).withValues(alpha: alpha);

/// Seamless Liquid Glass surface for the proxy group's body and header, with
/// optional seam-edge rim suppression so header + rows merge into one rounded
/// glass container at rest without a horizontal cut line.
class _ProxyGlassDecoration extends Decoration {
  const _ProxyGlassDecoration({
    required this.shape,
    required this.topColor,
    required this.bottomColor,
    required this.borderColor,
    this.omitTop = false,
    this.omitBottom = false,
  });

  final OutlinedBorder shape;
  final Color topColor;
  final Color bottomColor;
  final Color borderColor;
  final bool omitTop;
  final bool omitBottom;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _ProxyGlassPainter(this);

  @override
  bool operator ==(Object other) =>
      other is _ProxyGlassDecoration &&
      other.shape == shape &&
      other.topColor == topColor &&
      other.bottomColor == bottomColor &&
      other.borderColor == borderColor &&
      other.omitTop == omitTop &&
      other.omitBottom == omitBottom;

  @override
  int get hashCode => Object.hash(
    shape,
    topColor,
    bottomColor,
    borderColor,
    omitTop,
    omitBottom,
  );
}

class _ProxyGlassPainter extends BoxPainter {
  _ProxyGlassPainter(this.decoration);

  final _ProxyGlassDecoration decoration;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null || size.isEmpty) {
      return;
    }
    final rect = offset & size;
    final textDirection = configuration.textDirection;
    final fill = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [decoration.topColor, decoration.bottomColor],
      ).createShader(rect);
    if (decoration.shape.preferPaintInterior) {
      decoration.shape.paintInterior(
        canvas,
        rect,
        fill,
        textDirection: textDirection,
      );
    } else {
      canvas.drawPath(
        decoration.shape.getOuterPath(rect, textDirection: textDirection),
        fill,
      );
    }
    if (decoration.borderColor.a <= 0) {
      return;
    }
    final stroked = decoration.shape.copyWith(
      side: BorderSide(color: decoration.borderColor, width: 0.8),
    );
    if ((!decoration.omitTop && !decoration.omitBottom) || rect.width <= 2.0) {
      stroked.paint(canvas, rect, textDirection: textDirection);
      return;
    }
    canvas.save();
    if (decoration.omitTop) {
      canvas.clipRect(
        Rect.fromLTRB(
          rect.left + 1.0,
          rect.top - 1.0,
          rect.right - 1.0,
          rect.top + 1.2,
        ),
        clipOp: ClipOp.difference,
      );
    }
    if (decoration.omitBottom) {
      canvas.clipRect(
        Rect.fromLTRB(
          rect.left + 1.0,
          rect.bottom - 1.2,
          rect.right - 1.0,
          rect.bottom + 1.0,
        ),
        clipOp: ClipOp.difference,
      );
    }
    stroked.paint(canvas, rect, textDirection: textDirection);
    canvas.restore();
  }
}

Decoration proxyGroupHeaderDecoration(
  BuildContext context, {
  required OutlinedBorder shape,
  required bool unfolded,
  required double floating,
}) {
  final scheme = context.colorScheme;
  final dark = scheme.brightness == Brightness.dark;
  final t = floating.clamp(0.0, 1.0);
  final restBase = SurfaceLevel.block.colorOf(scheme);
  final floatBase = SurfaceLevel.floatingOf(scheme).colorOf(scheme);
  final base = Color.lerp(restBase, floatBase, t)!;
  final (
    restAlpha,
    floatAlpha,
    restTop,
    restMid,
    restBot,
    floatTop,
    floatBot,
  ) = dark
      ? (0.50, 0.90, 0.06, 0.03, 0.01, 0.10, 0.03)
      : (0.55, 0.92, 0.12, 0.06, 0.02, 0.22, 0.06);
  final alpha = lerpDouble(restAlpha, floatAlpha, t)!;
  final topHi = lerpDouble(restTop, floatTop, t)!;
  final botHi = lerpDouble(unfolded ? restMid : restBot, floatBot, t)!;
  final rimAlpha = lerpDouble(dark ? 0.09 : 0.30, dark ? 0.16 : 0.45, t)!;
  return _ProxyGlassDecoration(
    shape: shape,
    topColor: _litGlass(base, topHi, alpha),
    bottomColor: _litGlass(base, botHi, alpha),
    borderColor: const Color(0xFFFFFFFF).withValues(alpha: rimAlpha),
    omitBottom: unfolded && t == 0,
  );
}

Decoration proxyGroupDecoration(BuildContext context) {
  final shape = AppShape.vertical(
    top: AppCorner.none,
    bottom: AppCorner.xl.ap(context),
  );
  if (!context.isLiquid) {
    return ShapeDecoration(
      color: context.raisedSurfaceLevel.colorOf(context.colorScheme),
      shape: shape,
    );
  }
  final scheme = context.colorScheme;
  final dark = scheme.brightness == Brightness.dark;
  final base = SurfaceLevel.block.colorOf(scheme);
  final (alpha, midHi, botHi, rimAlpha) = dark
      ? (0.50, 0.03, 0.01, 0.09)
      : (0.55, 0.06, 0.02, 0.30);
  return _ProxyGlassDecoration(
    shape: shape,
    topColor: _litGlass(base, midHi, alpha),
    bottomColor: _litGlass(base, botHi, alpha),
    borderColor: const Color(0xFFFFFFFF).withValues(alpha: rimAlpha),
    omitTop: true,
  );
}

List<Widget> proxyStickyDecals(
  BuildContext context, {
  required double cover,
  required Color pageColor,
  required bool coversRows,
  required double floating,
}) {
  if (context.isLiquid || !coversRows) {
    return const [];
  }
  return [
    Positioned(
      top: -cover,
      left: 0,
      right: 0,
      height: cover + listHeaderHeight / 2,
      child: ColoredBox(color: pageColor),
    ),
  ];
}

Widget proxyLiquidHeader(
  BuildContext context, {
  required OutlinedBorder shape,
  required double radius,
  required bool unfolded,
  required double floating,
  required Animation<double> unfold,
  required List<BoxShadow>? shadows,
  required Widget child,
}) {
  final glass = LiquidGlassScope.of(context);
  Widget buildSurface(OutlinedBorder currentShape, bool joinBottom) {
    final glassDecoration = proxyGroupHeaderDecoration(
      context,
      shape: currentShape,
      unfolded: joinBottom,
      floating: floating,
    );
    final blurSigma = 18 * floating.clamp(0.0, 1.0);
    Widget surface = DecoratedBox(decoration: glassDecoration, child: child);
    if (glass && blurSigma > 0.25) {
      surface = ClipPath(
        clipper: ShapeBorderClipper(
          shape: currentShape,
          textDirection: Directionality.of(context),
        ),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
          child: surface,
        ),
      );
    }
    if (shadows == null) {
      return surface;
    }
    return AuraOuterShadow(
      shape: currentShape,
      shadows: shadows,
      child: surface,
    );
  }

  if (!unfolded && !unfold.isDismissed) {
    return ListenableBuilder(
      listenable: unfold,
      builder: (context, _) {
        final progress = (unfold.value * 4).clamp(0.0, 1.0);
        final animatedShape = AppShape.vertical(
          top: radius,
          bottom: floating > 0 ? radius * floating : radius * (1 - progress),
        );
        return buildSurface(animatedShape, progress >= 1);
      },
    );
  }
  return buildSurface(shape, unfolded);
}
