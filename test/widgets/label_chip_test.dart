import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:macos_ui/macos_ui.dart';
import 'package:agent_watcher/widgets/label_chip.dart';

double _linearize(double c) =>
    c <= 0.03928 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

double _luminance(Color color) {
  final r = _linearize(color.r);
  final g = _linearize(color.g);
  final b = _linearize(color.b);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

Color _compositeOver(Color fg, double alpha, Color backdrop) {
  return Color.from(
    alpha: 1.0,
    red: fg.r * alpha + backdrop.r * (1 - alpha),
    green: fg.g * alpha + backdrop.g * (1 - alpha),
    blue: fg.b * alpha + backdrop.b * (1 - alpha),
  );
}

double _contrastRatio(Color fg, Color bg) {
  final l1 = _luminance(fg);
  final l2 = _luminance(bg);
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  testWidgets(
    'LabelChip resolves WCAG AA (>= 4.5:1) dynamic colors in both light and dark modes',
    (tester) async {
      // Sample enough distinct labels to hit all 10 palette buckets.
      final sampleLabels = [
        for (var i = 0; i < 40; i++) 'label-$i',
        'bug',
        'feature',
        'ui',
        'backend',
        'p0',
      ];

      final lightColors = <Color>{};
      final darkColors = <Color>{};

      Future<void> pumpAndVerify(
        Brightness brightness,
        Color surface,
        Set<Color> seen,
      ) async {
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(platformBrightness: brightness),
            child: MacosTheme(
              data: brightness == Brightness.dark
                  ? MacosThemeData.dark()
                  : MacosThemeData.light(),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Builder(
                  builder: (context) {
                    for (final label in sampleLabels) {
                      final color = LabelChip.colorFor(label, context);
                      seen.add(color);
                      final effectiveBg = _compositeOver(color, 0.15, surface);
                      final ratio = _contrastRatio(color, effectiveBg);
                      expect(
                        ratio,
                        greaterThanOrEqualTo(4.5),
                        reason:
                            'Label "$label" ($color) in $brightness had '
                            'contrast ${ratio.toStringAsFixed(2)}:1 (< 4.5:1)',
                      );
                    }
                    return const LabelChip(label: 'bug');
                  },
                ),
              ),
            ),
          ),
        );
      }

      await pumpAndVerify(
        Brightness.light,
        const Color(0xFFFFFFFF),
        lightColors,
      );
      await pumpAndVerify(Brightness.dark, const Color(0xFF28282B), darkColors);

      // Confirm all 10 palette buckets were exercised and light != dark.
      expect(lightColors.length, 10);
      expect(darkColors.length, 10);
      expect(lightColors.intersection(darkColors), isEmpty);
    },
  );
}
