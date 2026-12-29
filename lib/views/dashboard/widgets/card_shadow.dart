part of 'card.dart';

/// Casts [shadows] outside the card: cross clip when [opaque], else even-odd.
class _CardShadowPainter extends CustomPainter {
  const _CardShadowPainter({
    required this.shape,
    required this.shadows,
    required this.opaque,
    required this.textDirection,
  });

  static const _fillRim = 1.0;

  final RoundedSuperellipseBorder shape;
  final List<BoxShadow> shadows;
  final bool opaque;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    if (shadows.isEmpty || size.isEmpty) {
      return;
    }
    final rect = Offset.zero & size;
    canvas.save();
    if (opaque) {
      final inset = _straightFrom(rect);
      if (inset != null) {
        canvas
          ..clipRect(
            Rect.fromLTRB(
              inset,
              _fillRim,
              size.width - inset,
              size.height - _fillRim,
            ),
            clipOp: ClipOp.difference,
          )
          ..clipRect(
            Rect.fromLTRB(
              _fillRim,
              inset,
              size.width - _fillRim,
              size.height - inset,
            ),
            clipOp: ClipOp.difference,
          );
      }
    } else {
      final reach = shadows.fold(
        0.0,
        (reach, shadow) => math.max(
          reach,
          shadow.offset.distance +
              math.max(0.0, shadow.spreadRadius) +
              shadow.blurSigma * 3 +
              1.0,
        ),
      );
      canvas.clipPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(rect.inflate(reach))
          ..addPath(
            shape.getOuterPath(rect, textDirection: textDirection),
            Offset.zero,
          ),
      );
    }
    for (final shadow in shadows) {
      shape.paintInterior(
        canvas,
        rect.shift(shadow.offset).inflate(shadow.spreadRadius),
        shadow.toPaint(),
        textDirection: textDirection,
      );
    }
    canvas.restore();
  }

  /// Where the clip may start from a corner, clear of the fill's rim; null
  /// when the card is too small to hide any shadow.
  double? _straightFrom(Rect rect) {
    final outline = shape.borderRadius
        .resolve(textDirection)
        .toRSuperellipse(rect);
    final half = rect.shortestSide / 2;
    var outside = 0.0;
    var inside = half;
    if (!outline.contains(Offset(inside, _fillRim))) {
      return null;
    }
    while (inside - outside > 0.25) {
      final middle = (outside + inside) / 2;
      if (outline.contains(Offset(middle, _fillRim))) {
        inside = middle;
      } else {
        outside = middle;
      }
    }
    final from = inside + _fillRim;
    return from < half ? from : null;
  }

  @override
  bool shouldRepaint(_CardShadowPainter oldDelegate) =>
      oldDelegate.shape != shape ||
      !listEquals(oldDelegate.shadows, shadows) ||
      oldDelegate.opaque != opaque ||
      oldDelegate.textDirection != textDirection;
}
