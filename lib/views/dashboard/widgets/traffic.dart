import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/appearance/appearance.dart';
import 'package:fl_clash/ui/appearance/aura_material.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/layout.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';

import 'aura_speed_chart.dart';
import 'card.dart';

const _minSpeedScale = 8 * 1024.0;

const _chartBleed = 3.0;
const _pulseInset = 8.0;

enum TrafficDirection {
  upload,
  download;

  num of(Traffic traffic) => this == upload ? traffic.up : traffic.down;

  Glyph get glyph => this == upload ? AppGlyphs.arrowUp : AppGlyphs.arrowDown;

  Color colorOf(BuildContext context) => this == upload
      ? DashboardColors.of(context).series2
      : context.colorScheme.primary;

  Color glyphColorOf(BuildContext context) => this == upload
      ? context.colorScheme.onSurfaceVariant
      : context.colorScheme.primary;

  String labelOf(BuildContext context) => this == upload
      ? context.appLocalizations.upload
      : context.appLocalizations.download;
}

String _speedUnit(TrafficShow show) => '${show.unit}/s';

class _Figure extends StatelessWidget {
  const _Figure({
    required this.show,
    required this.unit,
    required this.style,
    required this.unitStyle,
  });

  final TrafficShow show;
  final String unit;
  final AppTextStyle style;
  final AppTextStyle unitStyle;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: show.value,
            style: DashboardText.figure(context, style),
          ),
          TextSpan(
            text: ' $unit',
            style: DashboardText.unit(context, unitStyle),
          ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.clip,
    );
  }
}

class _SpeedChart extends StatefulWidget {
  const _SpeedChart({
    super.key,
    required this.direction,
    required this.traffics,
  });

  final TrafficDirection direction;
  final FixedList<Traffic> traffics;

  @override
  State<_SpeedChart> createState() => _SpeedChartState();
}

class _SpeedChartState extends State<_SpeedChart> {
  var _epoch = 0;

  @override
  void didUpdateWidget(_SpeedChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.traffics.revision == oldWidget.traffics.revision &&
        widget.traffics != oldWidget.traffics) {
      _epoch++;
    }
  }

  @override
  Widget build(BuildContext context) {
    final traffics = widget.traffics;
    final direction = widget.direction;
    return LineChart(
      key: ValueKey(_epoch),
      values: [for (final t in traffics.list) direction.of(t).toDouble()],
      revision: traffics.revision,
      capacity: traffics.maxLength,
      minScale: _minSpeedScale,
      color: direction.colorOf(context),
    );
  }
}

Widget _speedChart(
  BuildContext context,
  TrafficDirection direction,
  FixedList<Traffic> traffics,
) {
  if (!context.isLiquid) {
    return _SpeedChart(
      key: ValueKey(direction),
      direction: direction,
      traffics: traffics,
    );
  }
  return AuraSpeedChart(
    key: ValueKey(direction),
    values: [for (final t in traffics.list) direction.of(t).toDouble()],
    revision: traffics.revision,
    capacity: traffics.maxLength,
    minScale: _minSpeedScale,
    color: direction.colorOf(context),
    source: traffics,
  );
}

/// The upload or the download on its own desktop card.
class SpeedCard extends ConsumerWidget {
  const SpeedCard({super.key, required this.direction});

  final TrafficDirection direction;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final density = DashboardDensityScope.of(context);
    final compact = density.isCompact;
    final scale = DashboardDensityScope.scaleOf(context);
    final padding = dashboardCardPadding(density);
    final appLocalizations = context.appLocalizations;
    final traffics = ref.watch(trafficsProvider);
    final total = ref.watch(
      totalTrafficProvider.select((state) => direction.of(state)),
    );
    final current = direction.of(traffics.list.safeLast(const Traffic()));
    final peak = traffics.list.fold<num>(
      0,
      (peak, traffic) => math.max(peak, direction.of(traffic)),
    );
    final speed = current.traffic;
    return DashboardCard(
      padding: EdgeInsets.zero,
      semanticLabel: direction.labelOf(context),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            left: -_chartBleed,
            right: _pulseInset,
            bottom: -_chartBleed,
            height: compact ? 62 : 88,
            child: _speedChart(context, direction, traffics),
          ),
          Padding(
            padding: padding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 24 * scale,
                  child: Row(
                    spacing: 8,
                    children: [
                      GlyphIcon(
                        direction.glyph,
                        size: 18,
                        color: direction.glyphColorOf(context),
                      ),
                      Text(
                        direction.labelOf(context),
                        maxLines: 1,
                        style: DashboardText.cardTitle(context),
                      ),
                      Expanded(
                        child: Text(
                          appLocalizations.trafficPeak(
                            '${dashboardTraffic(peak)}/s',
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: DashboardText.label(context),
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: compact ? 6 : 10),
                _Figure(
                  show: speed,
                  unit: _speedUnit(speed),
                  style: compact
                      ? AppTextStyle.largeTitle
                      : AppTextStyle.display,
                  unitStyle: AppTextStyle.subheadline,
                ),
                const SizedBox(height: 2),
                Text(
                  appLocalizations.trafficTotal(dashboardTraffic(total)),
                  maxLines: 1,
                  style: DashboardText.label(context),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The phone's single card: both directions side by side.
class NetworkSpeedCard extends ConsumerWidget {
  const NetworkSpeedCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DashboardCard(
      semanticLabel: context.appLocalizations.networkSpeed,
      child: Column(
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.speed,
            title: context.appLocalizations.networkSpeed,
          ),
          const SizedBox(height: 12),
          Row(
            spacing: 10,
            children: [
              for (final direction in TrafficDirection.values)
                Expanded(child: _SpeedTile(direction: direction)),
            ],
          ),
        ],
      ),
    );
  }
}

/// Keeps one shape at every width, growing only when the text needs more. The
/// chart fills the tile under the title row, behind the figure and the total.
class _SpeedTile extends ConsumerWidget {
  const _SpeedTile({required this.direction});

  final TrafficDirection direction;

  static const _aspectRatio = 1.45;
  static const _padding = EdgeInsets.fromLTRB(16, 14, 16, 12);
  static const _titleGap = 4.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final traffics = ref.watch(trafficsProvider);
    final latest = traffics.list.safeLast(const Traffic());
    final speed = direction.of(latest);
    final total = ref.watch(
      totalTrafficProvider.select((state) => direction.of(state)),
    );
    final color = direction.glyphColorOf(context);
    final show = speed.traffic;
    final scale = DashboardDensityScope.scaleOf(context);
    final chartTop =
        _padding.top + _titleGap + AppTextStyle.footnote.leading * scale;
    return LayoutBuilder(
      builder: (context, constraints) {
        return Container(
          constraints: BoxConstraints(
            minHeight: constraints.maxWidth / _aspectRatio,
          ),
          clipBehavior: Clip.antiAlias,
          decoration: context.isLiquid
              ? AuraMaterial.decorationOf(
                  context,
                  shape: AppShape.all(DashboardCorner.mobileBlock),
                  tone: AuraTone.block,
                )
              : ShapeDecoration(
                  color: DashboardColors.of(context).tone,
                  shape: AppShape.all(DashboardCorner.mobileBlock),
                ),
          child: Stack(
            children: [
              Positioned(
                left: -2,
                right: _pulseInset,
                top: chartTop,
                bottom: -2,
                child: _speedChart(context, direction, traffics),
              ),
              Padding(
                padding: _padding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      spacing: 4,
                      children: [
                        GlyphIcon(direction.glyph, size: 16, color: color),
                        Flexible(
                          child: Text(
                            direction.labelOf(context),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyle.footnote
                                .of(context, emphasized: true)
                                .copyWith(
                                  color: context.colorScheme.onSurfaceVariant,
                                ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: _titleGap),
                    _Figure(
                      show: show,
                      unit: _speedUnit(show),
                      style: AppTextStyle.title1,
                      unitStyle: AppTextStyle.footnote,
                    ),
                    Text(
                      context.appLocalizations.trafficTotal(
                        dashboardTraffic(total),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DashboardText.label(context),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
