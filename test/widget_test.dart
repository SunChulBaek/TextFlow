// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:text_flow/app/text_flow_app.dart';

void main() {
  testWidgets('main page renders filter list and fab', (WidgetTester tester) async {
    await tester.pumpWidget(const TextFlowApp());
    await tester.pump();

    expect(find.text('아직 생성된 필터가 없습니다.'), findsOneWidget);
    expect(find.text('필터 추가'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(find.byIcon(Icons.history), findsOneWidget);
  });

  testWidgets('history icon navigates to forwarding history page', (WidgetTester tester) async {
    await tester.pumpWidget(const TextFlowApp());
    await tester.pump();

    await tester.tap(find.byIcon(Icons.history));
    await tester.pumpAndSettle();

    expect(find.text('전송 기록'), findsOneWidget);
    expect(find.text('아직 저장된 전송 기록이 없습니다.'), findsOneWidget);
  });
}
