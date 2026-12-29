import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import 'appearance.dart';

abstract final class LiquidMotion {
  static final snappy = SpringCurve(
    SpringDescription.withDampingRatio(mass: 1, stiffness: 420, ratio: 0.72),
    seconds: 0.55,
  );

  static final fluid = SpringCurve(
    SpringDescription.withDampingRatio(mass: 1, stiffness: 180, ratio: 0.82),
    seconds: 0.7,
  );

  static final bouncy = SpringCurve(
    SpringDescription.withDampingRatio(mass: 1, stiffness: 260, ratio: 0.62),
    seconds: 0.65,
  );

  static const staggerStep = Duration(milliseconds: 32);
  static const staggerMax = 6;
  static const breathPeriod = Duration(milliseconds: 2800);
  static const revealDuration = Duration(milliseconds: 380);
}

class AuraReveal extends StatefulWidget {
  const AuraReveal({super.key, this.order = 0, required this.child});

  final int order;
  final Widget child;

  @override
  State<AuraReveal> createState() => _AuraRevealState();
}

class _AuraRevealState extends State<AuraReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: LiquidMotion.revealDuration,
  );
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _controller,
    curve: LiquidMotion.fluid,
  );
  var _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) {
      return;
    }
    _started = true;
    if (!context.isLiquid || context.disableAnimations) {
      _controller.value = 1;
      return;
    }
    final order = widget.order.clamp(0, LiquidMotion.staggerMax - 1);
    _controller.duration =
        LiquidMotion.revealDuration + LiquidMotion.staggerStep * order;
    _controller.forward();
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!context.isLiquid) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _curve,
      builder: (_, child) {
        final t = _curve.value;
        if (t >= 1) {
          return child!;
        }
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, (1 - t) * 12),
            child: child,
          ),
        );
      },
      child: widget.child,
    );
  }
}

class AuraBreath extends StatefulWidget {
  const AuraBreath({
    super.key,
    required this.active,
    this.period = LiquidMotion.breathPeriod,
    this.staticValue = 0,
    required this.builder,
  });

  final bool active;
  final Duration period;
  final double staticValue;
  final Widget Function(BuildContext context, double value) builder;

  @override
  State<AuraBreath> createState() => _AuraBreathState();
}

class _AuraBreathState extends State<AuraBreath>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this);
  var _animating = false;
  Duration _period = Duration.zero;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(AuraBreath oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active ||
        oldWidget.period != widget.period) {
      _sync();
    }
  }

  void _sync() {
    final period = Duration(
      microseconds: math.max(2, widget.period.inMicroseconds),
    );
    final periodChanged = period != _period;
    _period = period;
    final animating = widget.active && !context.disableAnimations;
    if (animating == _animating) {
      if (_animating && periodChanged) {
        _controller
          ..duration = Duration(microseconds: period.inMicroseconds ~/ 2)
          ..repeat(reverse: true);
      }
      return;
    }
    _animating = animating;
    _controller.duration = Duration(microseconds: period.inMicroseconds ~/ 2);
    if (animating) {
      _controller.repeat(reverse: true);
    } else {
      _controller
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_animating) {
      return widget.builder(context, widget.staticValue);
    }
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final value = Curves.easeInOut.transform(_controller.value);
        return widget.builder(context, value);
      },
    );
  }
}
