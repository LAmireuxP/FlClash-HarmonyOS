import 'package:fl_clash/ui/appearance/liquid_motion.dart';
import 'package:fl_clash/views/dashboard/widgets/aura_speed_chart.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/test_app.dart';

void main() {
  testWidgets('AuraSpeedChart tolerates a one-sample capacity', (tester) async {
    await tester.pumpWidget(
      const TestApp(
        child: SizedBox(
          width: 200,
          height: 80,
          child: AuraSpeedChart(
            values: [0, 0, 0],
            revision: 1,
            capacity: 1,
            minScale: -1,
            color: Color(0xFF336699),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('AuraBreath restarts when its period changes while running', (
    tester,
  ) async {
    Widget breath(Duration period) => TestApp(
      child: AuraBreath(
        active: true,
        period: period,
        builder: (_, _) => const SizedBox.square(dimension: 4),
      ),
    );

    await tester.pumpWidget(breath(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpWidget(breath(const Duration(microseconds: 1)));
    await tester.pump(const Duration(milliseconds: 5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('AuraSpeedChart resets its history when the source changes', (
    tester,
  ) async {
    List<double> heights() {
      final paint = tester
          .widgetList<CustomPaint>(
            find.descendant(
              of: find.byType(AuraSpeedChart),
              matching: find.byType(CustomPaint),
            ),
          )
          .first;
      return (paint.painter as dynamic).heights as List<double>;
    }

    Future<void> pumpChart(Object source, List<double> values, int revision) {
      return tester.pumpWidget(
        TestApp(
          child: SizedBox(
            width: 200,
            height: 80,
            child: AuraSpeedChart(
              values: values,
              revision: revision,
              capacity: 4,
              minScale: 1,
              color: const Color(0xFF336699),
              source: source,
            ),
          ),
        ),
      );
    }

    await pumpChart('old', [10, 10, 10, 10], 1);
    await pumpChart('new', [1, 1, 1, 1], 2);
    final updated = heights();

    await pumpChart('fresh', [1, 1, 1, 1], 2);
    final fresh = heights();

    expect(updated, hasLength(fresh.length));
    for (var i = 0; i < updated.length; i++) {
      expect(updated[i], closeTo(fresh[i], 1e-9));
    }
  });
}
