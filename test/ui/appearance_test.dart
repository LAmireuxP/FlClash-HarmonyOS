import 'package:fl_clash/ui/appearance/appearance.dart';
import 'package:fl_clash/ui/appearance/aura_material.dart';
import 'package:fl_clash/ui/appearance/liquid_motion.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';

Widget _app(
  Widget child, {
  bool liquid = false,
  bool running = false,
  bool disableAnimations = false,
  Brightness brightness = Brightness.light,
}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Theme(
      data: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2196F3),
          brightness: brightness,
        ),
      ),
      child: MediaQuery(
        data: MediaQueryData(
          size: const Size(800, 600),
          disableAnimations: disableAnimations,
        ),
        child: InterfaceStyleScope(
          liquid: liquid,
          child: AuraActivityScope(running: running, child: child),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('the interface scopes answer and notify', (tester) async {
    late BuildContext context;
    Widget probe({required bool liquid, required bool running}) => _app(
      Builder(
        builder: (value) {
          context = value;
          return const SizedBox();
        },
      ),
      liquid: liquid,
      running: running,
    );

    await tester.pumpWidget(probe(liquid: false, running: false));
    expect(context.isLiquid, isFalse);
    expect(context.auraRunning, isFalse);

    await tester.pumpWidget(probe(liquid: true, running: true));
    expect(context.isLiquid, isTrue);
    expect(context.auraRunning, isTrue);

    late BuildContext plain;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Builder(
          builder: (value) {
            plain = value;
            return const SizedBox();
          },
        ),
      ),
    );
    expect(plain.isLiquid, isFalse);
    expect(plain.auraRunning, isFalse);
  });

  testWidgets('AuraMaterial derives a decoration for every tone', (
    tester,
  ) async {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
    );

    for (final brightness in Brightness.values) {
      late BuildContext context;
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (value) {
              context = value;
              return const SizedBox();
            },
          ),
          brightness: brightness,
        ),
      );
      for (final tone in AuraTone.values) {
        final decoration = AuraMaterial.decorationOf(
          context,
          shape: shape,
          tone: tone,
        );
        expect(decoration.gradient, isNotNull);
        final selected = AuraMaterial.decorationOf(
          context,
          shape: shape,
          tone: tone,
          selected: true,
        );
        expect((selected.shape as OutlinedBorder).side.color, isNotNull);
        final tinted = AuraMaterial.decorationOf(
          context,
          shape: shape,
          tone: tone,
          selected: true,
          tint: const Color(0xFFFF0000),
        );
        expect(tinted.gradient, isNotNull);
      }
    }

    await tester.pumpWidget(
      _app(
        AuraMaterial(
          shape: shape,
          tone: AuraTone.block,
          selected: true,
          tint: const Color(0xFF00FF00),
          child: const Text('aura'),
        ),
      ),
    );
    expect(find.text('aura'), findsOneWidget);
  });

  testWidgets('AuraReveal shows its child in classic and reduced modes', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(const AuraReveal(order: 8, child: Text('classic'))),
    );
    expect(find.text('classic'), findsOneWidget);

    await tester.pumpWidget(
      _app(
        const AuraReveal(order: 8, child: Text('still')),
        liquid: true,
        disableAnimations: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('still'), findsOneWidget);

    await tester.pumpWidget(
      _app(const AuraReveal(order: 2, child: Text('moving')), liquid: true),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('moving'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('AuraBreath follows its activity and period', (tester) async {
    final values = <double>[];
    Widget breath({
      required bool active,
      Duration period = const Duration(milliseconds: 200),
      bool disableAnimations = false,
    }) => _app(
      AuraBreath(
        active: active,
        period: period,
        staticValue: 0.3,
        builder: (context, value) {
          values.add(value);
          return Text(value.toStringAsFixed(2));
        },
      ),
      disableAnimations: disableAnimations,
    );

    await tester.pumpWidget(breath(active: false));
    expect(values.last, 0.3);

    await tester.pumpWidget(breath(active: true));
    await tester.pump(const Duration(milliseconds: 60));
    expect(values.length, greaterThan(1));

    await tester.pumpWidget(
      breath(active: true, period: const Duration(milliseconds: 400)),
    );
    await tester.pump(const Duration(milliseconds: 60));

    await tester.pumpWidget(breath(active: true, disableAnimations: true));
    await tester.pump();
    expect(values.last, 0.3);

    await tester.pumpWidget(breath(active: false));
    await tester.pump();
    expect(values.last, 0.3);
  });
}
