import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:text_flow/features/filters/models/filter_models.dart';
import 'package:text_flow/features/filters/presentation/filter_create_wizard_page.dart';

void main() {
  testWidgets('filter wizard validates app selection when notification is enabled',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: FilterCreateWizardPage(
          nextIndex: 1,
          installedApps: [
            InstalledAppInfo(packageName: 'com.kakao.talk', appName: '카카오톡'),
            InstalledAppInfo(packageName: 'com.Slack', appName: 'Slack'),
          ],
        ),
      ),
    );

    // 앱 알림 칩 선택
    await tester.tap(find.text('앱 알림'));
    await tester.pumpAndSettle();

    expect(find.text('대상 앱 선택'), findsOneWidget);
    expect(find.text('앱 선택하기'), findsOneWidget);

    // 앱을 고르지 않고 다음 단계로 진행하면 경고 스낵바 표시
    await tester.tap(find.text('다음'));
    await tester.pumpAndSettle();

    expect(find.text('알림을 감지할 앱을 1개 이상 선택해 주세요.'), findsOneWidget);
    ScaffoldMessenger.of(tester.element(find.text('다음'))).hideCurrentSnackBar();
    await tester.pumpAndSettle();

    // 앱 선택 다이얼로그에서 카카오톡 선택
    await tester.tap(find.text('앱 선택하기'));
    await tester.pumpAndSettle();

    expect(find.text('알림 감지할 앱 선택'), findsOneWidget);
    await tester.tap(find.text('카카오톡'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('선택 완료'));
    await tester.pumpAndSettle();

    expect(find.text('카카오톡'), findsOneWidget);

    // 다음 단계(대상)로 정상 이동
    await tester.tap(find.text('다음'));
    await tester.pumpAndSettle();

    expect(find.text('어디로 전달할까요?'), findsOneWidget);
  });

  testWidgets('filter wizard saves notification filter draft with selected apps',
      (WidgetTester tester) async {
    FilterWizardResult? savedResult;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  savedResult = await Navigator.of(context).push<FilterWizardResult>(
                    MaterialPageRoute(
                      builder: (_) => const FilterCreateWizardPage(
                        nextIndex: 2,
                        installedApps: [
                          InstalledAppInfo(
                            packageName: 'com.kakao.talk',
                            appName: '카카오톡',
                          ),
                        ],
                      ),
                    ),
                  );
                },
                child: const Text('열기'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('열기'));
    await tester.pumpAndSettle();

    // SMS/MMS 끄고 앱 알림만 선택
    await tester.tap(find.text('SMS'));
    await tester.tap(find.text('MMS'));
    await tester.tap(find.text('앱 알림'));
    await tester.pumpAndSettle();

    // 앱 선택
    await tester.tap(find.text('앱 선택하기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('카카오톡'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('선택 완료'));
    await tester.pumpAndSettle();

    // 2단계: 대상 추가
    await tester.tap(find.text('다음'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('전달 대상 추가'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '01012345678');
    await tester.tap(find.text('추가'));
    await tester.pumpAndSettle();

    // 3단계: 설정
    await tester.tap(find.text('다음'));
    await tester.pumpAndSettle();

    // 4단계: 요약 확인 후 저장
    await tester.tap(find.text('다음'));
    await tester.pumpAndSettle();

    expect(find.text('앱 알림'), findsOneWidget);
    expect(find.text('카카오톡'), findsOneWidget);

    await tester.tap(find.text('저장 완료'));
    await tester.pumpAndSettle();

    expect(savedResult, isNotNull);
    expect(savedResult!.deleted, isFalse);
    final draft = savedResult!.draft!;
    expect(draft.allowSms, isFalse);
    expect(draft.allowMms, isFalse);
    expect(draft.allowNotification, isTrue);
    expect(draft.appPackages, ['com.kakao.talk']);
    expect(draft.destinations, ['01012345678']);
  });
}
