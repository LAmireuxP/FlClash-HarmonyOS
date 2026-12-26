import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

void paintMiniAura(Canvas canvas, Size size, ColorScheme scheme) {
  final dark = scheme.brightness == Brightness.dark;
  final width = size.width;
  final rect = Offset.zero & size;
  void blob(Offset center, double radius, Color color, double alpha) {
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.radial(center, radius, [
          color.withValues(alpha: alpha),
          color.withValues(alpha: 0),
        ]),
    );
  }

  blob(
    Offset(width * 0.85, size.height * 0.06),
    width * 0.95,
    scheme.primary,
    dark ? 0.26 : 0.16,
  );
  blob(
    Offset(width * 0.10, size.height * 0.72),
    width * 0.8,
    scheme.secondary,
    dark ? 0.16 : 0.10,
  );
  blob(
    Offset(width * 0.5, size.height * 1.05),
    width * 0.7,
    scheme.tertiary,
    dark ? 0.10 : 0.06,
  );
}

Color miniCardColor(ColorScheme scheme, {required bool liquid}) {
  final card = SurfaceLevel.card.colorOf(scheme);
  if (!liquid) {
    return card;
  }
  final dark = scheme.brightness == Brightness.dark;
  return card.withValues(alpha: dark ? 0.66 : 0.72);
}

BorderSide miniRimSide(ColorScheme scheme) => BorderSide(
  color: const Color(
    0xFFFFFFFF,
  ).withValues(alpha: scheme.brightness == Brightness.dark ? 0.14 : 0.42),
  width: 0.6,
);
