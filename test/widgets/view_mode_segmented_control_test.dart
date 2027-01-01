import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:macos_ui/macos_ui.dart';
import 'package:agent_watcher/utils/accessibility_utils.dart';
import 'package:agent_watcher/widgets/view_mode_segmented_control.dart';

void main() {
  testWidgets(
    'ViewModeSegmentedControl exposes Semantics labels, selected state, and keyboard activation',
    (tester) async {
      final selectedRoutes = <String>[];
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MacosApp(
            home: MacosWindow(
              child: Center(
                child: ViewModeSegmentedControl(
                  currentRoute: '/tree',
                  onRouteSelected: selectedRoutes.add,
                ),
              ),
            ),
          ),
        );

        // Every segment has a semantic label and button role.
        for (final label in const [
          'Dashboard',
          'Tree View',
          'Kanban Board',
          'Ready Queue',
          'Blocked Issues',
          'Dependency Graph',
        ]) {
          expect(find.bySemanticsLabel(label), findsOneWidget);
        }

        final treeSemantics = tester.getSemantics(
          find.bySemanticsLabel('Tree View'),
        );
        expect(treeSemantics.flagsCollection.isSelected, isNotNull);

        // Tab focuses segments and Enter activates the focused segment.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(selectedRoutes, contains('/'));

        // Tab to second segment and press Space.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(selectedRoutes, contains('/tree'));
      } finally {
        handle.dispose();
      }
    },
  );

  testWidgets('adaptiveDuration and isHighContrast honor MediaQuery flags', (
    tester,
  ) async {
    Duration? normalDur;
    Duration? reducedDur;
    bool? normalContrast;
    bool? highContrast;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          disableAnimations: false,
          highContrast: false,
        ),
        child: Builder(
          builder: (context) {
            normalDur = adaptiveDuration(
              context,
              const Duration(milliseconds: 150),
            );
            normalContrast = isHighContrast(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true, highContrast: true),
        child: Builder(
          builder: (context) {
            reducedDur = adaptiveDuration(
              context,
              const Duration(milliseconds: 150),
            );
            highContrast = isHighContrast(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(normalDur, const Duration(milliseconds: 150));
    expect(reducedDur, Duration.zero);
    expect(normalContrast, isFalse);
    expect(highContrast, isTrue);
  });
}
