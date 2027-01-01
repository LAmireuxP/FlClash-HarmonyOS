import 'package:fl_clash/ui/appearance/aura_material.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';

import '../helpers/host_scaffold.dart';
import '../helpers/test_app.dart';

void main() {
  testWidgets('AuraOuterShadow adds a painter only when it has shadows', (
    tester,
  ) async {
    Future<void> pump(List<BoxShadow> shadows) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox.square(
            dimension: 48,
            child: AuraOuterShadow(
              shape: AppShape.all(12),
              shadows: shadows,
              child: const ColoredBox(color: Color(0xFFFFFFFF)),
            ),
          ),
        ),
      ),
    );

    await pump(const []);
    expect(find.byType(CustomPaint), findsNothing);

    await pump(const [
      BoxShadow(color: Color(0x33000000), blurRadius: 12, offset: Offset(0, 4)),
    ]);
    expect(find.byType(CustomPaint), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('liquid glass lists use the segmented corner gap', (
    tester,
  ) async {
    Future<double> gapWith({required bool glass}) async {
      await tester.pumpWidget(
        TestApp(
          liquidGlass: glass ? LiquidGlassQuality.standard : null,
          child: HostScaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: generateGroup(const [
                DecorationListItem(title: Text('first')),
                DecorationListItem(title: Text('second')),
              ]),
            ),
          ),
        ),
      );
      await tester.pump();
      final rows = find.byType(DecorationListItem);
      final cards = [
        for (var i = 0; i < 2; i++)
          tester.getRect(
            find.descendant(of: rows.at(i), matching: find.byType(Card)),
          ),
      ];
      return cards[1].top - cards[0].bottom;
    }

    final plain = await gapWith(glass: false);
    final glass = await gapWith(glass: true);

    expect(plain, 0);
    expect(glass, closeTo(2, 0.01));
  });
}
