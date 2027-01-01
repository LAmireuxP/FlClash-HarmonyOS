import 'package:fl_clash/common/app_localizations.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/state.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/access.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';

import '../helpers/glyph_finders.dart';
import '../helpers/preferences.dart';
import '../helpers/test_app.dart';

Package _package(String name, {required String label}) => Package(
  packageName: name,
  label: label,
  system: false,
  internet: true,
  lastUpdateTime: 7,
);

class _OhosSystemAction extends SystemAction {
  List<Package> picked = const [];
  int pickCount = 0;
  int loadCount = 0;
  int permissionCount = 0;

  @override
  bool get usesPackagePicker => true;

  @override
  bool get requiresInstalledAppsPermission => false;

  @override
  bool get supportsChinaPackageNames => false;

  @override
  Future<List<Package>> requestPackages() async {
    pickCount++;
    return picked;
  }

  @override
  Future<List<Package>> getPackages() async {
    loadCount++;
    return ref.read(packagesProvider);
  }

  @override
  Future<bool> isInstalledAppsPermissionGranted() async {
    permissionCount++;
    return false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => loadAppLocalizations(const Locale('en')));

  late ProviderContainer container;
  late _OhosSystemAction systemAction;

  ProviderContainer createContainer(_OhosSystemAction action) {
    final created = ProviderContainer(
      overrides: [systemActionProvider.overrideWith(() => action)],
    );
    globalState.container = created;
    return created;
  }

  setUp(() async {
    await mockPreferences();
    systemAction = _OhosSystemAction();
    container = createContainer(systemAction);
  });

  tearDown(() => container.dispose());

  void seedAccessControl(AccessControlProps props) {
    container.read(vpnSettingProvider.notifier).value = const VpnProps()
        .copyWith(accessControlProps: props);
  }

  Future<void> pumpAccessView(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    container
        .read(viewSizeProvider.notifier)
        .update((_) => const Size(1400, 1400));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(child: AccessView()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 301));
    await tester.pumpAndSettle();
  }

  Future<void> teardownView(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
  }

  Future<void> openBarMenu(WidgetTester tester) async {
    await tester.tap(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byGlyph(AppGlyphs.more),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('shows saved apps with cached and fallback labels without the '
      'picker', (tester) async {
    await preferences.savePackageLabels({'com.cached.app': 'Cached App'});
    seedAccessControl(
      const AccessControlProps(
        enable: true,
        rejectList: ['com.cached.app', 'com.unknown.app'],
      ),
    );

    await pumpAccessView(tester);

    expect(find.text('Cached App'), findsOneWidget);
    final rows = {
      for (final item in tester.widgetList<PackageListItem>(
        find.byType(PackageListItem),
      ))
        item.package.packageName: item.package,
    };
    expect(rows['com.unknown.app']?.label, 'com.unknown.app');
    expect(rows['com.cached.app']?.label, 'Cached App');
    expect(find.text('App list permission required'), findsNothing);
    expect(find.byTooltip('Select apps'), findsOneWidget);
    expect(systemAction.pickCount, 0);
    expect(systemAction.loadCount, 0);
    expect(systemAction.permissionCount, 0);
    await teardownView(tester);
  });

  testWidgets('hides smart selection on HarmonyOS', (tester) async {
    seedAccessControl(const AccessControlProps(enable: true));
    await pumpAccessView(tester);
    final l10n = currentAppLocalizations;

    await openBarMenu(tester);
    expect(find.text(l10n.action), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(PopupMenu),
        matching: find.text(l10n.action),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(l10n.intelligentSelected), findsNothing);
    expect(find.text(l10n.clipboardImport), findsOneWidget);
    expect(find.text(l10n.clipboardExport), findsOneWidget);
    await teardownView(tester);
  });

  testWidgets('empty state offers selecting apps from the system picker', (
    tester,
  ) async {
    seedAccessControl(const AccessControlProps(enable: true));
    await pumpAccessView(tester);
    expect(find.text('Select apps'), findsOneWidget);

    systemAction.picked = [_package('com.picked.app', label: 'Picked App')];
    await tester.tap(find.text('Select apps'));
    await tester.pumpAndSettle();

    expect(systemAction.pickCount, 1);
    expect(find.text('Picked App'), findsOneWidget);
  });

  testWidgets('the bar picker action is hidden while access control is off', (
    tester,
  ) async {
    seedAccessControl(
      const AccessControlProps(enable: false, rejectList: ['com.saved.app']),
    );
    await pumpAccessView(tester);

    expect(find.byTooltip('Select apps'), findsNothing);
    await teardownView(tester);
  });

  testWidgets('the bar picker action picks apps while access control is on', (
    tester,
  ) async {
    seedAccessControl(
      const AccessControlProps(enable: true, rejectList: ['com.saved.app']),
    );
    await pumpAccessView(tester);
    expect(find.byTooltip('Select apps'), findsOneWidget);

    systemAction.picked = [_package('com.picked.app', label: 'Picked App')];
    await tester.tap(find.byTooltip('Select apps'));
    await tester.pumpAndSettle();

    expect(systemAction.pickCount, 1);
    expect(
      container.read(accessControlStateProvider).currentList,
      containsAll(['com.saved.app', 'com.picked.app']),
    );
    expect(find.text('Picked App'), findsOneWidget);
    await teardownView(tester);
  });

  testWidgets('picked packages join the package list and selected list', (
    tester,
  ) async {
    seedAccessControl(
      const AccessControlProps(enable: true, rejectList: ['com.saved.app']),
    );
    systemAction.picked = [
      _package('com.picked.app', label: 'Picked App'),
      _package('com.picked.two', label: 'Picked Two'),
    ];
    await pumpAccessView(tester);

    await tester.tap(find.byTooltip('Select apps'));
    await tester.pumpAndSettle();

    expect(systemAction.pickCount, 1);
    expect(
      container.read(packagesProvider).map((item) => item.packageName),
      containsAll(['com.saved.app', 'com.picked.app', 'com.picked.two']),
    );
    expect(
      container.read(accessControlStateProvider).currentList,
      containsAll(['com.saved.app', 'com.picked.app', 'com.picked.two']),
    );
    expect(find.text('Picked App'), findsOneWidget);
    expect(find.text('Picked Two'), findsOneWidget);
    expect(await preferences.getPackageLabels(), {
      'com.picked.app': 'Picked App',
      'com.picked.two': 'Picked Two',
    });

    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    expect(
      container.read(vpnSettingProvider).accessControlProps.rejectList,
      containsAll(['com.saved.app', 'com.picked.app', 'com.picked.two']),
    );
  });

  testWidgets('cached labels survive a new container and packages list', (
    tester,
  ) async {
    seedAccessControl(
      const AccessControlProps(enable: true, rejectList: ['com.picked.app']),
    );
    systemAction.picked = [_package('com.picked.app', label: 'Picked App')];
    await pumpAccessView(tester);
    await tester.tap(find.byTooltip('Select apps'));
    await tester.pumpAndSettle();
    await teardownView(tester);

    final restartedAction = _OhosSystemAction();
    container = createContainer(restartedAction);
    seedAccessControl(
      const AccessControlProps(enable: true, rejectList: ['com.picked.app']),
    );
    await pumpAccessView(tester);

    final rows = tester
        .widgetList<PackageListItem>(find.byType(PackageListItem))
        .map((item) => item.package)
        .where((item) => item.packageName == 'com.picked.app');
    expect(rows.single.label, 'Picked App');
    expect(find.text('Picked App'), findsOneWidget);
  });

  testWidgets('an empty picker answer leaves the list unchanged', (
    tester,
  ) async {
    seedAccessControl(
      const AccessControlProps(enable: true, rejectList: ['com.saved.app']),
    );
    await pumpAccessView(tester);
    final before = container.read(accessControlStateProvider);

    await tester.tap(find.byTooltip('Select apps'));
    await tester.pumpAndSettle();

    expect(systemAction.pickCount, 1);
    expect(container.read(accessControlStateProvider), before);
  });

  testWidgets('unchecking a saved app removes it from the current list', (
    tester,
  ) async {
    seedAccessControl(
      const AccessControlProps(enable: true, rejectList: ['com.cached.app']),
    );
    await preferences.savePackageLabels({'com.cached.app': 'Cached App'});
    await pumpAccessView(tester);
    expect(
      tester.widget<PackageListItem>(find.byType(PackageListItem)).value,
      isTrue,
    );

    await tester.tap(find.text('Cached App'));
    await tester.pump();

    expect(container.read(accessControlStateProvider).currentList, isEmpty);
    expect(
      tester.widget<PackageListItem>(find.byType(PackageListItem)).value,
      isFalse,
    );
  });

  testWidgets('clipboard import shows the imported packages on HarmonyOS', (
    tester,
  ) async {
    seedAccessControl(
      const AccessControlProps(enable: true, rejectList: ['com.saved.app']),
    );
    await pumpAccessView(tester);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData'
          ? <String, Object?>{'text': 'com.clip.app\ncom.cached.app'}
          : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final l10n = currentAppLocalizations;
    Finder inMenu(Finder finder) =>
        find.descendant(of: find.byType(PopupMenu), matching: finder);

    await openBarMenu(tester);
    await tester.tap(inMenu(find.text(l10n.action)));
    await tester.pumpAndSettle();
    await tester.tap(inMenu(find.text(l10n.clipboardImport)));
    await tester.pumpAndSettle();

    expect(container.read(accessControlStateProvider).rejectList, [
      'com.clip.app',
      'com.cached.app',
    ]);
    final rows = tester
        .widgetList<PackageListItem>(find.byType(PackageListItem))
        .toList();
    expect(rows.map((item) => item.package.packageName).toList(), [
      'com.clip.app',
      'com.cached.app',
      'com.saved.app',
    ]);
    final imported = rows.firstWhere(
      (item) => item.package.packageName == 'com.clip.app',
    );
    expect(imported.package.label, 'com.clip.app');
    await teardownView(tester);
  });
}
