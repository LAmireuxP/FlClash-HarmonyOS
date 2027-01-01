import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/common.dart';
import 'package:fl_clash/ui/appearance/appearance.dart';
import 'package:fl_clash/views/proxies/group_tabs.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/tab_view.dart' show TabController;

import '../helpers/test_app.dart';

Group _group(String name) => Group(type: GroupType.Selector, name: name);

void main() {
  Future<ScrollableState> pumpTabs(
    WidgetTester tester,
    List<Group> groups,
  ) async {
    tester.view.physicalSize = const Size(400, 300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = TabController(
      length: groups.length,
      vsync: const TestVSync(),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      TestApp(
        child: InterfaceStyleScope(
          liquid: true,
          child: Center(
            child: SizedBox(
              width: 360,
              child: GroupTabs(controller: controller, groups: groups),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    final list = find.descendant(
      of: find.byType(GroupTabs),
      matching: find.byType(ListView),
    );
    return tester.state<ScrollableState>(
      find.descendant(of: list, matching: find.byType(Scrollable)),
    );
  }

  testWidgets('liquid tabs without overflow skip ShaderMask', (tester) async {
    final scrollable = await pumpTabs(tester, [_group('A'), _group('B')]);

    expect(scrollable.position.maxScrollExtent, 0);
    expect(find.byType(ShaderMask), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('liquid tabs drop ShaderMask at the end of an overflow without '
      'resetting scroll', (tester) async {
    final scrollable = await pumpTabs(tester, [
      for (var i = 0; i < 20; i++) _group('Overflow Group Name $i'),
    ]);

    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    expect(find.byType(ShaderMask), findsOneWidget);

    scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
    await tester.pump();
    await tester.pump();

    expect(find.byType(ShaderMask), findsNothing);
    expect(scrollable.position.pixels, scrollable.position.maxScrollExtent);
    expect(scrollable.position.pixels, greaterThan(0));
    final list = find.descendant(
      of: find.byType(GroupTabs),
      matching: find.byType(ListView),
    );
    expect(
      tester.state<ScrollableState>(
        find.descendant(of: list, matching: find.byType(Scrollable)),
      ),
      same(scrollable),
    );

    scrollable.position.jumpTo(scrollable.position.maxScrollExtent - 10);
    await tester.pump();
    await tester.pump();

    expect(find.byType(ShaderMask), findsOneWidget);
    expect(
      scrollable.position.pixels,
      closeTo(scrollable.position.maxScrollExtent - 10, 0.01),
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
