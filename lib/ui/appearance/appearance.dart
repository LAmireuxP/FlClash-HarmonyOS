import 'package:flutter/widgets.dart';

class InterfaceStyleScope extends InheritedWidget {
  const InterfaceStyleScope({
    super.key,
    required this.liquid,
    required super.child,
  });

  final bool liquid;

  static bool liquidOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<InterfaceStyleScope>()
          ?.liquid ??
      false;

  @override
  bool updateShouldNotify(InterfaceStyleScope oldWidget) =>
      liquid != oldWidget.liquid;
}

class AuraActivityScope extends InheritedWidget {
  const AuraActivityScope({
    super.key,
    required this.running,
    required super.child,
  });

  final bool running;

  static bool runningOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<AuraActivityScope>()
          ?.running ??
      false;

  @override
  bool updateShouldNotify(AuraActivityScope oldWidget) =>
      running != oldWidget.running;
}

extension InterfaceStyleContext on BuildContext {
  bool get isLiquid => InterfaceStyleScope.liquidOf(this);

  bool get auraRunning => AuraActivityScope.runningOf(this);
}
