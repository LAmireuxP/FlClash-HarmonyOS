import 'dart:typed_data';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/ip_quality.dart';
import 'package:fl_clash/providers/outbound_ip.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/routed_probe.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/appearance/appearance.dart';
import 'package:fl_clash/ui/appearance/liquid_motion.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/dashboard/layout.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/views/dashboard/widgets/status_card.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/test_app.dart';
import '../../helpers/test_profiles.dart';

class _TickPainter extends CustomPainter {
  _TickPainter(this.tick, this.onPaint);

  final int tick;
  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) {
    onPaint();
    canvas.drawRect(
      Rect.fromLTWH(0, 0, (tick % 10 + 1).toDouble(), size.height),
      Paint()..color = const Color(0xFF336699),
    );
  }

  @override
  bool shouldRepaint(_TickPainter oldDelegate) => oldDelegate.tick != tick;
}

class _IdleIps extends OutboundIpProbe {
  @override
  RoutedProbeState<String, IpInfo> build() => const RoutedProbeState({});

  @override
  void watch(String target) {}

  @override
  void unwatch(String target) {}
}

const _backdropColor = Color(0xFF38A3FF);
const _sceneKey = Key('card shadow scene');

ThemeData _theme(Brightness brightness) => ThemeData(
  colorScheme: ColorScheme.fromSeed(
    seedColor: const Color(0xFF2196F3),
    brightness: brightness,
  ),
);

({int r, int g, int b, int a}) _rgbaAt(
  ByteData pixels,
  int width,
  int x,
  int y,
) {
  final offset = (y * width + x) * 4;
  return (
    r: pixels.getUint8(offset),
    g: pixels.getUint8(offset + 1),
    b: pixels.getUint8(offset + 2),
    a: pixels.getUint8(offset + 3),
  );
}

double _luma(({int r, int g, int b, int a}) pixel) =>
    0.2126 * pixel.r + 0.7152 * pixel.g + 0.0722 * pixel.b;

Future<({ByteData pixels, int width, Rect cardRect})> _renderCardScene(
  WidgetTester tester, {
  required bool liquid,
  required ThemeMode themeMode,
}) async {
  setTestView(tester, const Size(400, 300));
  final previousDisableShadows = debugDisableShadows;
  debugDisableShadows = false;
  try {
    await tester.pumpWidget(
      TestApp(
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        themeMode: themeMode,
        child: InterfaceStyleScope(
          liquid: liquid,
          child: const Center(
            child: RepaintBoundary(
              key: _sceneKey,
              child: SizedBox(
                width: 360,
                height: 240,
                child: ColoredBox(
                  color: _backdropColor,
                  child: Center(
                    child: SizedBox(
                      width: 240,
                      height: 140,
                      child: DashboardDensityScope(
                        density: DashboardDensity.mobile,
                        scale: 1,
                        child: DashboardCard(child: SizedBox.expand()),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final sceneFinder = find.byKey(_sceneKey);
    final boundary = tester.renderObject<RenderRepaintBoundary>(sceneFinder);
    final cardRect = tester
        .getRect(find.byType(DashboardCard))
        .shift(-tester.getTopLeft(sceneFinder));
    final captured = (await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        final data = (await image.toByteData())!;
        final width = image.width;
        return (pixels: data, width: width);
      } finally {
        image.dispose();
      }
    }))!;
    return (pixels: captured.pixels, width: captured.width, cardRect: cardRect);
  } finally {
    debugDisableShadows = previousDisableShadows;
  }
}

void main() {
  testWidgets('repainting a card child does not repaint the card shadow', (
    tester,
  ) async {
    final tick = ValueNotifier(0);
    addTearDown(tick.dispose);
    var childPaints = 0;

    await tester.pumpWidget(
      TestApp(
        child: Center(
          child: SizedBox(
            width: 300,
            height: 160,
            child: DashboardDensityScope(
              density: DashboardDensity.standard,
              scale: 1,
              child: DashboardCard(
                child: ValueListenableBuilder<int>(
                  valueListenable: tick,
                  builder: (_, value, _) => CustomPaint(
                    painter: _TickPainter(value, () => childPaints++),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    childPaints = 0;
    var shadowPaints = 0;
    final previous = debugOnProfilePaint;
    debugOnProfilePaint = (renderObject) {
      if (renderObject is RenderCustomPaint &&
          renderObject.painter.runtimeType.toString() == '_CardShadowPainter') {
        shadowPaints++;
      }
    };
    addTearDown(() => debugOnProfilePaint = previous);

    for (var i = 1; i <= 10; i++) {
      tick.value = i;
      await tester.pump();
    }

    expect(childPaints, 10);
    expect(shadowPaints, 0);
  });

  testWidgets(
    'liquid dark card keeps interior corners free of rectangular shadow blocks while preserving exterior shadow',
    (tester) async {
      final scene = await _renderCardScene(
        tester,
        liquid: true,
        themeMode: ThemeMode.dark,
      );
      final rect = scene.cardRect;
      final left = rect.left.round();
      final top = rect.top.round();
      final right = rect.right.round();
      final bottom = rect.bottom.round();

      final bg = _rgbaAt(scene.pixels, scene.width, 4, 4);
      expect((bg.r, bg.g, bg.b), (0x38, 0xA3, 0xFF));

      final center = _rgbaAt(
        scene.pixels,
        scene.width,
        rect.center.dx.round(),
        rect.center.dy.round(),
      );
      expect(center.b - center.r, greaterThan(20));

      final corners = [
        (
          name: 'top-left',
          corner: (left + 16, top + 16),
          horiz: (left + 40, top + 16),
          vert: (left + 16, top + 40),
        ),
        (
          name: 'top-right',
          corner: (right - 16, top + 16),
          horiz: (right - 40, top + 16),
          vert: (right - 16, top + 40),
        ),
        (
          name: 'bottom-left',
          corner: (left + 16, bottom - 16),
          horiz: (left + 40, bottom - 16),
          vert: (left + 16, bottom - 40),
        ),
        (
          name: 'bottom-right',
          corner: (right - 16, bottom - 16),
          horiz: (right - 40, bottom - 16),
          vert: (right - 16, bottom - 40),
        ),
      ];
      for (final sample in corners) {
        final cornerLuma = _luma(
          _rgbaAt(
            scene.pixels,
            scene.width,
            sample.corner.$1,
            sample.corner.$2,
          ),
        );
        final horizLuma = _luma(
          _rgbaAt(scene.pixels, scene.width, sample.horiz.$1, sample.horiz.$2),
        );
        final vertLuma = _luma(
          _rgbaAt(scene.pixels, scene.width, sample.vert.$1, sample.vert.$2),
        );
        expect(
          (cornerLuma - horizLuma).abs(),
          lessThan(5.0),
          reason: '${sample.name} corner differed from horizontal neighbor',
        );
        expect(
          (cornerLuma - vertLuma).abs(),
          lessThan(5.0),
          reason: '${sample.name} corner differed from vertical neighbor',
        );
      }

      final exteriorShadow = _rgbaAt(
        scene.pixels,
        scene.width,
        rect.center.dx.round(),
        bottom + 4,
      );
      expect(_luma(exteriorShadow), lessThan(_luma(bg) - 10.0));
    },
  );

  for (final liquid in [true, false]) {
    for (final themeMode in [ThemeMode.dark, ThemeMode.light]) {
      testWidgets(
        'renders card cleanly in ${liquid ? 'liquid' : 'classic'} ${themeMode.name} mode',
        (tester) async {
          final scene = await _renderCardScene(
            tester,
            liquid: liquid,
            themeMode: themeMode,
          );
          expect(tester.takeException(), isNull);
          expect(find.byType(DashboardCard), findsOneWidget);

          final rect = scene.cardRect;
          final left = rect.left.round();
          final top = rect.top.round();
          final right = rect.right.round();
          final bottom = rect.bottom.round();
          if (liquid) {
            for (final (cx, cy, nx, ny) in [
              (left + 16, top + 16, left + 40, top + 16),
              (right - 16, top + 16, right - 40, top + 16),
              (left + 16, bottom - 16, left + 40, bottom - 16),
              (right - 16, bottom - 16, right - 40, bottom - 16),
            ]) {
              final cornerLuma = _luma(
                _rgbaAt(scene.pixels, scene.width, cx, cy),
              );
              final neighborLuma = _luma(
                _rgbaAt(scene.pixels, scene.width, nx, ny),
              );
              expect((cornerLuma - neighborLuma).abs(), lessThan(5.0));
            }
          }
          final bgLuma = _luma(_rgbaAt(scene.pixels, scene.width, 4, 4));
          final shadowLuma = _luma(
            _rgbaAt(
              scene.pixels,
              scene.width,
              rect.center.dx.round(),
              bottom + 4,
            ),
          );
          expect(shadowLuma, lessThan(bgLuma));
        },
      );
    }
  }

  for (final style in StatusCardStyle.values) {
    testWidgets(
      'StatusCard clips its liquid aura glow inside ClipRSuperellipse for ${style.name}',
      (tester) async {
        final container = ProviderContainer(
          overrides: [
            initProvider.overrideWithBuild((_, _) => true),
            runTimeProvider.overrideWithBuild((_, _) => 1000),
            profilesProvider.overrideWith(
              () => TestProfiles(const [
                Profile(
                  id: 1,
                  label: 'Home',
                  autoUpdateDuration: Duration.zero,
                ),
              ]),
            ),
            currentProfileIdProvider.overrideWithBuild((_, _) => 1),
            appSettingProvider.overrideWithBuild(
              (_, _) => AppSettingProps(
                statusCardStyle: style,
                statusCardExitAddress: false,
                trafficStatistics: false,
              ),
            ),
            outboundIpProbeProvider.overrideWith(_IdleIps.new),
            ipQualityProvider.overrideWith(
              (_, _) async => throw StateError('unused'),
            ),
          ],
        );
        addTearDown(container.dispose);
        ProviderContainer? previousContainer;
        try {
          previousContainer = globalState.container;
        } catch (_) {
          previousContainer = null;
        }
        addTearDown(() {
          if (previousContainer != null) {
            globalState.container = previousContainer;
          }
        });
        globalState.container = container;

        Future<void> pumpStatus({required bool liquid}) async {
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MediaQuery(
                data: MediaQueryData.fromView(
                  tester.view,
                ).copyWith(disableAnimations: true),
                child: TestApp(
                  locale: const Locale('en'),
                  theme: _theme(Brightness.light),
                  darkTheme: _theme(Brightness.dark),
                  themeMode: ThemeMode.dark,
                  child: InterfaceStyleScope(
                    liquid: liquid,
                    child: const Center(
                      child: SizedBox(
                        width: 380,
                        child: DashboardDensityScope(
                          density: DashboardDensity.mobile,
                          scale: 1,
                          child: StatusCard(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
        }

        await pumpStatus(liquid: true);
        final clip = find.descendant(
          of: find.byType(StatusCard),
          matching: find.byType(ClipRSuperellipse),
        );
        expect(clip, findsOneWidget);
        expect(
          find.descendant(of: clip, matching: find.byType(AuraBreath)),
          findsNothing,
        );
        expect(find.byType(AuraBreath), findsNothing);
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is CustomPaint &&
                widget.painter.runtimeType.toString() == '_StatusGlowPainter',
          ),
          findsOneWidget,
        );

        await pumpStatus(liquid: false);
        expect(find.byType(AuraBreath), findsNothing);
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is CustomPaint &&
                widget.painter.runtimeType.toString() == '_StatusGlowPainter',
          ),
          findsNothing,
        );
      },
    );
  }
}
