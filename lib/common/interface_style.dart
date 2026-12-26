import 'package:fl_clash/enum/enum.dart';
import 'package:prism_ui/prism_ui.dart';

LiquidGlassQuality? liquidGlassQualityOf(LiquidGlassMode mode) =>
    switch (mode) {
      LiquidGlassMode.none => null,
      LiquidGlassMode.standard => LiquidGlassQuality.standard,
      LiquidGlassMode.ultra => LiquidGlassQuality.ultra,
    };

LiquidGlassMode liquidGlassForInterfaceStyle(
  InterfaceStyle style,
  LiquidGlassMode mode,
) => style == InterfaceStyle.liquid && mode == LiquidGlassMode.none
    ? LiquidGlassMode.standard
    : mode;
