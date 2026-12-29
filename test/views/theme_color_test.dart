import 'package:fl_clash/views/theme_color.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('themeSwatchColors', () {
    const primaryColors = [0xFF007AFF, 0xFFFF8D28];

    test('keeps the follow-system swatch on other platforms', () {
      expect(
        themeSwatchColors(
          isOhos: false,
          primaryColor: 0xFF007AFF,
          primaryColors: primaryColors,
        ),
        [null, ...primaryColors],
      );
    });

    test(
      'drops the follow-system swatch on HarmonyOS once a color is chosen',
      () {
        expect(
          themeSwatchColors(
            isOhos: true,
            primaryColor: 0xFF007AFF,
            primaryColors: primaryColors,
          ),
          primaryColors,
        );
      },
    );

    test('keeps a fallback swatch for a legacy HarmonyOS null selection', () {
      expect(
        themeSwatchColors(
          isOhos: true,
          primaryColor: null,
          primaryColors: primaryColors,
        ),
        [null, ...primaryColors],
      );
    });

    test('keeps an unlisted selection visible on HarmonyOS', () {
      expect(
        themeSwatchColors(
          isOhos: true,
          primaryColor: 0xFF123456,
          primaryColors: primaryColors,
        ),
        [...primaryColors, 0xFF123456],
      );
    });
  });
}
