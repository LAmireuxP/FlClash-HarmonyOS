import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';
import 'package:prism_ui/context.dart';
import 'package:prism_ui/line_chart.dart' show chartStroke, monotonePath;

class AuraSpeedChart extends StatefulWidget {
  const AuraSpeedChart({
    super.key,
    required this.values,
    required this.revision,
    required this.capacity,
    required this.minScale,
    required this.color,
    this.source,
  });

  final List<double> values;
  final int revision;
  final int capacity;
  final double minScale;
  final Color color;
  final Object? source;

  @override
  State<AuraSpeedChart> createState() => _AuraSpeedChartState();
}

class _AuraSpeedChartState extends State<AuraSpeedChart>
    with SingleTickerProviderStateMixin {
  static const _pulseDuration = Duration(milliseconds: 240);

  late _Series _series;
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: _pulseDuration,
    value: 1,
  );
  var _burst = false;
  var _reduced = false;

  @override
  void initState() {
    super.initState();
    _series = _Series.of(widget.values, widget.capacity);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = context.disableAnimations;
    if (_reduced) {
      _pulse.value = 1;
    }
  }

  @override
  void didUpdateWidget(AuraSpeedChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    final appended = oldWidget.revision != widget.revision
        ? widget.revision - oldWidget.revision
        : oldWidget.source != widget.source
        ? null
        : 0;
    _series = _series.updated(widget.values, widget.capacity, appended);
    if (appended != 0 && !_reduced) {
      _burst = true;
      _pulse.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _pulse,
        builder: (_, _) => CustomPaint(
          size: Size.infinite,
          painter: _AuraChartPainter(
            heights: _series.heights,
            capacity: widget.capacity,
            minScale: widget.minScale,
            color: widget.color,
            dot: _burst && !_reduced ? _pulse.value : 1,
          ),
        ),
      ),
    );
  }
}

class _Series {
  _Series._(this.values) : heights = _blur(values);

  factory _Series.of(Iterable<double> window, int capacity) {
    final length = capacity + _radius + 1;
    final count = math.min(window.length, length);
    return _Series._(
      List.filled(length, 0.0)
        ..setAll(length - count, window.skip(window.length - count)),
    );
  }

  static const _sigma = 1.5;
  static final _radius = (_sigma * 2.5).ceil();
  static final _kernel = [
    for (var d = 0; d <= _radius; d++) math.exp(-d * d / (2 * _sigma * _sigma)),
  ];

  final List<double> values;
  final List<double> heights;

  _Series updated(Iterable<double> window, int capacity, int? appended) {
    if (appended == null ||
        _radius + 1 + capacity != values.length ||
        appended < 0 ||
        appended > window.length) {
      return _Series.of(window, capacity);
    }
    if (appended == 0) {
      return this;
    }
    final count = math.min(appended, values.length);
    return _Series._([
      ...values.skip(count),
      ...window.skip(window.length - count),
    ]);
  }

  static List<double> _blur(List<double> values) {
    return [for (var i = 0; i < values.length; i++) _blurAt(values, i)];
  }

  static double _blurAt(List<double> values, int i) {
    var sum = 0.0;
    var weight = 0.0;
    final from = math.max(i - _radius, 0);
    final to = math.min(i + _radius, values.length - 1);
    for (var j = from; j <= to; j++) {
      final w = _kernel[(j - i).abs()];
      sum += w * values[j];
      weight += w;
    }
    return sum / weight;
  }
}

class _AuraChartPainter extends CustomPainter {
  _AuraChartPainter({
    required List<double> heights,
    required this.capacity,
    required this.minScale,
    required this.color,
    required this.dot,
  }) : heights = _normalized(heights, minScale);

  static const _strokeWidth = 2.4;

  final List<double> heights;
  final int capacity;
  final double minScale;
  final Color color;
  final double dot;

  static List<double> _normalized(List<double> heights, double minScale) {
    final top = heights.fold(minScale, math.max);
    return [for (final height in heights) height / top];
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= _strokeWidth) {
      return;
    }
    final step = size.width / (capacity - 1);
    final baseline = size.height;
    final points = [
      for (var i = 0; i < heights.length; i++)
        Offset(
          size.width - (heights.length - 1 - i) * step,
          baseline - heights[i] * (baseline - _strokeWidth),
        ),
    ];
    final line = monotonePath(points);
    final left = size.width - (heights.length - 1) * step;
    final area = Path.from(line)
      ..lineTo(size.width, size.height)
      ..lineTo(left, size.height)
      ..close();
    final fill = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          color.withValues(alpha: color.a * 0.34),
          color.withValues(alpha: color.a * 0.02),
        ],
      ).createShader(Offset.zero & size);
    final stroke = chartStroke(color, _strokeWidth);
    canvas
      ..save()
      ..clipRect(Offset.zero & size)
      ..drawPath(area, fill)
      ..drawPath(line, stroke);
    final tip = points.last;
    final glow = dot == 0 ? null : (0.32 + 0.4 * dot) * color.a;
    if (glow != null) {
      canvas.drawCircle(
        tip,
        3.2 + 3.2 * dot,
        Paint()
          ..shader = RadialGradient(
            colors: [
              color.withValues(alpha: glow),
              color.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: tip, radius: 3.2 + 3.2 * dot)),
      );
    }
    canvas
      ..drawCircle(tip, 2 * dot, Paint()..color = color)
      ..restore();
  }

  @override
  bool shouldRepaint(_AuraChartPainter oldDelegate) =>
      oldDelegate.capacity != capacity ||
      oldDelegate.minScale != minScale ||
      oldDelegate.color != color ||
      oldDelegate.dot != dot ||
      !listEquals(oldDelegate.heights, heights);
}
