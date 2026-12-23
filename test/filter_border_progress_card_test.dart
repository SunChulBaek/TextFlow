import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:text_flow/features/filters/presentation/widgets/filter_border_progress_card.dart';

void main() {
  testWidgets('FilterBorderProgressCard transitions cleanly across activity phases', (
    WidgetTester tester,
  ) async {
    Widget buildHarness(FilterActivityState state) {
      return MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              height: 96,
              child: FilterBorderProgressCard(
                activity: state,
                child: const Center(child: Text('테스트 필터')),
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildHarness(const FilterActivityState.idle()));
    expect(find.text('테스트 필터'), findsOneWidget);

    await tester.pumpWidget(
      buildHarness(
        const FilterActivityState(
          phase: FilterActivityPhase.running,
          completedTargets: 0,
          totalTargets: 2,
          eventToken: 1,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.pumpWidget(
      buildHarness(
        const FilterActivityState(
          phase: FilterActivityPhase.completed,
          completedTargets: 2,
          totalTargets: 2,
          eventToken: 1,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    await tester.pumpWidget(buildHarness(const FilterActivityState.idle()));
    await tester.pumpAndSettle();

    expect(find.text('테스트 필터'), findsOneWidget);
  });
}
