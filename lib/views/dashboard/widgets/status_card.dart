import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/appearance/appearance.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/layout.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'card.dart';
import 'current_outbound.dart';
import 'current_outbound_toggle.dart';
import 'run_status.dart';
import 'status_backdrop.dart';
import 'status_metrics.dart';
import 'su_access_glow.dart';

typedef _Button = ({double size, double slot, double end});

_Button _buttonOf(StatusCardStyle style, DashboardDensity density) =>
    switch ((density, style)) {
      (DashboardDensity.standard, _) => (size: 104, slot: 120, end: 22),
      (DashboardDensity.compact, _) => (size: 84, slot: 100, end: 20),
      (DashboardDensity.mobile, StatusCardStyle.classic) => (
        size: 88,
        slot: 88,
        end: 16,
      ),
      (DashboardDensity.mobile, StatusCardStyle.bloom) => (
        size: 100,
        slot: 100,
        end: 18,
      ),
    };

CookieBackdrop _cookieOf(DashboardDensity density, {required bool running}) {
  final (size, end, top) = switch (density) {
    DashboardDensity.standard => (290.0, -64.0, -87.0),
    DashboardDensity.compact => (250.0, -64.0, -75.0),
    DashboardDensity.mobile => (240.0, -60.0, -66.0),
  };
  return CookieBackdrop(running: running, size: size, end: end, top: top);
}

/// The card with the start button. Its [StatusCardStyle] sets how it looks;
/// whether the exit address is looked up sets what it says.
class StatusCard extends ConsumerWidget {
  const StatusCard({super.key, this.style, this.preview = false});

  /// Drawn in place of the saved style.
  final StatusCardStyle? style;

  /// A preview shows an example exit address and looks nothing up.
  final bool preview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final density = DashboardDensityScope.of(context);
    final saved = ref.watch(
      appSettingProvider.select((state) => state.statusCardStyle),
    );
    final style = this.style ?? saved;
    final exitAddress = ref.watch(
      appSettingProvider.select((state) => state.statusCardExitAddress),
    );
    final running = ref.watch(isStartProvider);
    final suspended = running && ref.watch(servicePausedProvider);
    final active =
        ref.watch(
          androidServiceViewProvider.select(
            (s) => s.last == null ? null : s.last!.run != null,
          ),
        ) ??
        running;
    final animate =
        ref.watch(androidServiceViewProvider.select((s) => s.animation)) ??
        running;
    final metrics = statusMetricsOf(density);
    final button = _buttonOf(style, density);
    final shape = AppShape.all(dashboardCardRadius(density));
    final header = StatusCardHeader(running: running, suspended: suspended);
    final backdrop = switch (style) {
      StatusCardStyle.classic => _cookieOf(density, running: animate),
      StatusCardStyle.bloom => GlowBackdrop(
        running: animate,
        centerFromEnd: button.end + button.slot / 2,
        buttonSize: button.size,
      ),
    };
    final content = Stack(
      children: [
        Positioned.fill(
          child: ClipRSuperellipse(
            borderRadius: AppRadius.all(dashboardCardRadius(density)),
            child: context.isLiquid
                ? Stack(
                    fit: StackFit.expand,
                    children: [
                      backdrop,
                      IgnorePointer(
                        child: _StatusAuraGlow(
                          running: animate,
                          centerFromEnd: button.end + button.slot / 2,
                        ),
                      ),
                    ],
                  )
                : backdrop,
          ),
        ),
        Row(
          spacing: metrics.gap,
          children: [
            Expanded(
              child: !exitAddress
                  ? RunTimeStatusContent(header: header)
                  : preview
                  ? ExitStatusPreview(
                      header: header,
                      running: active,
                      suspended: suspended,
                    )
                  : ExitStatusContent(
                      header: header,
                      running: active,
                      suspended: suspended,
                    ),
            ),
            Padding(
              padding: EdgeInsetsDirectional.only(end: button.end),
              child: SizedBox(
                width: button.slot,
                child: Center(
                  child: switch (style) {
                    StatusCardStyle.classic => OutboundStartToggle(
                      size: button.size,
                      running: animate,
                      suspended: suspended,
                    ),
                    StatusCardStyle.bloom => BloomStartToggle(
                      size: button.size,
                      running: animate,
                      suspended: suspended,
                    ),
                  },
                ),
              ),
            ),
          ],
        ),
      ],
    );
    if (!suAccessGlowShown) {
      return DashboardCard(
        padding: EdgeInsets.zero,
        semanticLabel: context.appLocalizations.status,
        child: content,
      );
    }
    return SuAccessGlow(
      granted: ref.watch(rootAccessProvider).value ?? false,
      shape: shape,
      child: content,
    );
  }
}

class _StatusAuraGlow extends StatelessWidget {
  const _StatusAuraGlow({required this.running, required this.centerFromEnd});

  final bool running;
  final double centerFromEnd;

  @override
  Widget build(BuildContext context) {
    final color = context.colorScheme.primary;
    final textDirection = Directionality.of(context);
    return RepaintBoundary(
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: running ? 1 : 0),
        duration: context.motionDuration(const Duration(milliseconds: 600)),
        curve: Curves.easeInOut,
        builder: (context, value, _) => CustomPaint(
          painter: _StatusGlowPainter(
            color: color,
            alpha: 0.35 * value + 0.27 * value * value,
            centerFromEnd: centerFromEnd,
            textDirection: textDirection,
          ),
        ),
      ),
    );
  }
}

class _StatusGlowPainter extends CustomPainter {
  const _StatusGlowPainter({
    required this.color,
    required this.alpha,
    required this.centerFromEnd,
    required this.textDirection,
  });

  final Color color;
  final double alpha;
  final double centerFromEnd;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    if (alpha <= 0 || size.isEmpty) {
      return;
    }
    final centerX = textDirection == TextDirection.rtl
        ? centerFromEnd
        : size.width - centerFromEnd;
    final center = Offset(centerX, size.height / 2);
    final radius = math.max(size.width, size.height) * 0.55;
    final rect = Rect.fromCircle(center: center, radius: radius);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          colors: [
            color.withValues(alpha: alpha * 0.55),
            color.withValues(alpha: alpha * 0.18),
            color.withValues(alpha: 0),
          ],
          stops: const [0, 0.55, 1],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_StatusGlowPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.alpha != alpha ||
      oldDelegate.centerFromEnd != centerFromEnd ||
      oldDelegate.textDirection != textDirection;
}

/// The title the status card opens with, beside the tunnel's state.
class StatusCardHeader extends StatelessWidget {
  const StatusCardHeader({
    super.key,
    required this.running,
    required this.suspended,
  });

  final bool running;
  final bool suspended;

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final (label, tone) = suspended
        ? (appLocalizations.suspended, DashboardChipTone.warn)
        : running
        ? (appLocalizations.running, DashboardChipTone.ok)
        : (appLocalizations.notRunning, DashboardChipTone.idle);
    return DashboardCardHeader(
      glyph: AppGlyphs.status,
      title: appLocalizations.status,
      leading: [DashboardChip(label: label, tone: tone, dot: running)],
      scalesDown: true,
    );
  }
}
