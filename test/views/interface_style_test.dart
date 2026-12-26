import 'dart:convert';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/appearance/appearance.dart';
import 'package:fl_clash/ui/appearance/aura_backdrop.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/theme.dart';
import 'package:fl_clash/views/theme_preview.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('interface style persistence', () {
    test('defaults to classic for missing or unknown values', () {
      expect(const ThemeProps().interfaceStyle, InterfaceStyle.classic);
      expect(
        ThemeProps.fromJson(const {}).interfaceStyle,
        InterfaceStyle.classic,
      );
      expect(
        ThemeProps.fromJson(const {'interfaceStyle': 'unknown'}).interfaceStyle,
        InterfaceStyle.classic,
      );
      expect(
        ThemeProps.fromJson(const {'interfaceStyle': 'liquid'}).interfaceStyle,
        InterfaceStyle.liquid,
      );
    });

    test('round-trips every style through JSON', () {
      for (final style in InterfaceStyle.values) {
        final encoded = jsonEncode(ThemeProps(interfaceStyle: style).toJson());
        final decoded = jsonDecode(encoded) as Map<String, Object?>;
        expect(ThemeProps.fromJson(decoded).interfaceStyle, style);
      }
    });

    test('config carries the chosen interface style', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.listen(configProvider, (_, _) {});
      container
          .read(themeSettingProvider.notifier)
          .update(
            (state) => state.copyWith(interfaceStyle: InterfaceStyle.liquid),
          );
      expect(
        container.read(configProvider).themeProps.interfaceStyle,
        InterfaceStyle.liquid,
      );
    });

    test('liquid promotes an off glass tier to standard once', () {
      expect(
        liquidGlassForInterfaceStyle(
          InterfaceStyle.liquid,
          LiquidGlassMode.none,
        ),
        LiquidGlassMode.standard,
      );
      expect(
        liquidGlassForInterfaceStyle(
          InterfaceStyle.liquid,
          LiquidGlassMode.ultra,
        ),
        LiquidGlassMode.ultra,
      );
      expect(
        liquidGlassForInterfaceStyle(
          InterfaceStyle.classic,
          LiquidGlassMode.none,
        ),
        LiquidGlassMode.none,
      );
      expect(liquidGlassQualityOf(LiquidGlassMode.none), isNull);
      expect(
        liquidGlassQualityOf(LiquidGlassMode.standard),
        LiquidGlassQuality.standard,
      );
      expect(
        liquidGlassQualityOf(LiquidGlassMode.ultra),
        LiquidGlassQuality.ultra,
      );
    });
  });

  group('theme settings switch', () {
    late ProviderContainer container;

    setUp(() {
      container = ProviderContainer(
        overrides: [profilesProvider.overrideWith(TestProfiles.new)],
      );
      globalState.container = container;
      container.read(viewSizeProvider.notifier).value = const Size(1400, 2400);
    });

    tearDown(() => container.dispose());

    Future<void> pumpThemeView(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1400, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TestApp(child: ThemeView()),
        ),
      );
      await tester.pumpAndSettle();
    }

    ThemeProps readTheme() => container.read(themeSettingProvider);

    Finder styleChoice(String label) => find
        .descendant(
          of: find.byType(PreviewChoiceGroup<InterfaceStyle>),
          matching: find.text(label),
        )
        .last;

    testWidgets('switches both ways and promotes glass to standard', (
      tester,
    ) async {
      await pumpThemeView(tester);
      expect(readTheme().interfaceStyle, InterfaceStyle.classic);
      expect(readTheme().liquidGlass, LiquidGlassMode.none);

      await tester.tap(styleChoice('Liquid Aura'));
      await tester.pumpAndSettle();
      expect(readTheme().interfaceStyle, InterfaceStyle.liquid);
      expect(readTheme().liquidGlass, LiquidGlassMode.standard);

      await tester.tap(styleChoice('Classic'));
      await tester.pumpAndSettle();
      expect(readTheme().interfaceStyle, InterfaceStyle.classic);
      expect(readTheme().liquidGlass, LiquidGlassMode.standard);
    });

    testWidgets('keeps an explicitly chosen glass tier', (tester) async {
      container
          .read(themeSettingProvider.notifier)
          .update(
            (state) => state.copyWith(liquidGlass: LiquidGlassMode.ultra),
          );
      await pumpThemeView(tester);

      await tester.tap(styleChoice('Liquid Aura'));
      await tester.pumpAndSettle();
      expect(readTheme().interfaceStyle, InterfaceStyle.liquid);
      expect(readTheme().liquidGlass, LiquidGlassMode.ultra);

      await tester.tap(styleChoice('Classic'));
      await tester.pumpAndSettle();
      expect(readTheme().liquidGlass, LiquidGlassMode.ultra);
    });

    testWidgets('the live preview shows the chosen style', (tester) async {
      await pumpThemeView(tester);
      MiniScreen preview() => tester.widget<MiniScreen>(
        find.descendant(
          of: find.byType(ThemeLivePreview),
          matching: find.byType(MiniScreen),
        ),
      );
      expect(preview().liquid, isFalse);

      await tester.tap(styleChoice('Liquid Aura'));
      await tester.pumpAndSettle();
      expect(preview().liquid, isTrue);
    });
  });

  group('scaffold backdrop', () {
    Future<void> pumpScaffold(
      WidgetTester tester, {
      required bool liquid,
    }) async {
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          child: InterfaceStyleScope(
            liquid: liquid,
            child: const Scaffold(title: 'Style', body: SizedBox.expand()),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('classic paints no aura backdrop', (tester) async {
      await pumpScaffold(tester, liquid: false);
      expect(find.byType(AuraBackdrop), findsNothing);
    });

    testWidgets(
      'liquid paints the aura backdrop and ends under reduced motion',
      (tester) async {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        await pumpScaffold(tester, liquid: true);
        expect(find.byType(AuraBackdrop), findsOneWidget);
      },
    );
  });
}
