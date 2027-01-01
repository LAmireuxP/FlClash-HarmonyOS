import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart' hide FileInfo;
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/profiles/custom/custom_proxy_pem_field.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

class _TestCustomProxy extends CustomProxyProvider {
  @override
  CustomProxy build() => const CustomProxy(id: 1);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() => loadAppLocalizations(const Locale('en')));

  void mockClipboard(Future<Object?> Function(MethodCall call) handler) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, handler);
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
  }

  Future<void> pumpPemView(WidgetTester tester) async {
    final container = ProviderContainer(
      overrides: [customProxyProvider.overrideWith(_TestCustomProxy.new)],
    );
    addTearDown(container.dispose);
    container.listen(customProxyProvider, (_, _) {});
    globalState.container = container;
    container.read(viewSizeProvider.notifier).value = const Size(800, 600);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(
          child: ProxyPemView(title: 'CA', field: ProxyField.ca),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  String editorText(WidgetTester tester) =>
      tester.widget<EditableText>(find.byType(EditableText)).controller.text;

  testWidgets('pasting a certificate fills the editor', (tester) async {
    mockClipboard((call) async {
      if (call.method == 'Clipboard.getData') {
        return <String, Object?>{
          'text':
              '-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----',
        };
      }
      return null;
    });
    await pumpPemView(tester);

    await tester.tap(find.byTooltip(currentAppLocalizations.paste));
    await tester.pumpAndSettle();

    expect(editorText(tester), contains('BEGIN CERTIFICATE'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a denied clipboard read leaves the editor intact', (
    tester,
  ) async {
    mockClipboard((call) async {
      if (call.method == 'Clipboard.getData') {
        throw PlatformException(code: '201', message: 'permission denied');
      }
      return null;
    });
    await pumpPemView(tester);

    await tester.tap(find.byTooltip(currentAppLocalizations.paste));
    await tester.pumpAndSettle();

    expect(editorText(tester), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an empty clipboard leaves the editor intact', (tester) async {
    mockClipboard((call) async => null);
    await pumpPemView(tester);

    await tester.tap(find.byTooltip(currentAppLocalizations.paste));
    await tester.pumpAndSettle();

    expect(editorText(tester), isEmpty);
    expect(tester.takeException(), isNull);
  });
}
