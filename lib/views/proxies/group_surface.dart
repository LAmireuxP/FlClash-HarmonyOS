import 'package:fl_clash/ui/appearance/appearance.dart';
import 'package:fl_clash/ui/appearance/aura_material.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import 'common.dart';

ShapeDecoration _liquidCoverDecoration(
  BuildContext context,
  OutlinedBorder shape,
) {
  final aura = AuraMaterial.decorationOf(
    context,
    shape: shape,
    tone: AuraTone.block,
  );
  return ShapeDecoration(
    gradient: aura.gradient,
    shape: shape.copyWith(side: BorderSide.none),
  );
}

Decoration proxyGroupDecoration(BuildContext context) {
  final shape = AppShape.vertical(
    top: AppCorner.none,
    bottom: AppCorner.xl.ap(context),
  );
  return context.isLiquid
      ? AuraMaterial.decorationOf(context, shape: shape)
      : ShapeDecoration(
          color: context.raisedSurfaceLevel.colorOf(context.colorScheme),
          shape: shape,
        );
}

List<Widget> proxyStickyDecals(
  BuildContext context, {
  required double cover,
  required Color pageColor,
  required bool coversRows,
}) {
  final liquid = context.isLiquid;
  return [
    if (coversRows)
      Positioned(
        top: -cover,
        left: 0,
        right: 0,
        height: cover + (liquid ? listHeaderHeight : listHeaderHeight / 2),
        child: liquid
            ? DecoratedBox(
                decoration: _liquidCoverDecoration(
                  context,
                  AppShape.all(AppCorner.none),
                ),
              )
            : ColoredBox(color: pageColor),
      ),
    if (liquid)
      Positioned(
        top: listHeaderHeight,
        left: 0,
        right: 0,
        height: 24,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  pageColor.withValues(alpha: 0.72),
                  pageColor.withValues(alpha: 0),
                ],
              ),
            ),
          ),
        ),
      ),
  ];
}
