import 'package:flutter_test/flutter_test.dart';

import 'package:text_flow/features/history/models/forwarding_history_entry.dart';

void main() {
  group('ForwardingHistoryEntry.fromMap', () {
    test('parses failed MMS record with error detail', () {
      final entry = ForwardingHistoryEntry.fromMap({
        'id': 'rec-1',
        'timestamp': 1700000000000,
        'filterTitle': '카드 알림',
        'messageType': 'mms',
        'sender': '15881688',
        'destination': '01012345678',
        'bodyPreview': '승인 12,000원',
        'transport': 'mms',
        'status': 'failed',
        'errorDetail': 'MMS_ERROR_NO_DATA_NETWORK(8)',
      });

      expect(entry.id, 'rec-1');
      expect(entry.filterTitle, '카드 알림');
      expect(entry.messageType, 'mms');
      expect(entry.status, ForwardingStatus.failed);
      expect(entry.isFailure, isTrue);
      expect(entry.isSuccess, isFalse);
      expect(entry.statusLabel, '전달 실패');
      expect(entry.transportLabel, 'MMS');
      expect(entry.errorDetail, 'MMS_ERROR_NO_DATA_NETWORK(8)');
    });

    test('parses fallback sent record as success', () {
      final entry = ForwardingHistoryEntry.fromMap({
        'id': 'rec-2',
        'timestamp': 1700000005000,
        'filterTitle': '전체 전달',
        'messageType': 'sms',
        'sender': '01099998888',
        'destination': '01012345678',
        'bodyPreview': '긴 본문 테스트',
        'transport': 'multipart_sms_fallback',
        'status': 'fallback_sent',
        'errorDetail': 'MMS 실패 → SMS 폴백 진행',
      });

      expect(entry.status, ForwardingStatus.fallbackSent);
      expect(entry.isSuccess, isTrue);
      expect(entry.isFailure, isFalse);
      expect(entry.statusLabel, 'SMS 폴백 완료');
      expect(entry.transportLabel, 'SMS 폴백');
    });

    test('parses telegram and webhook transport labels', () {
      final telegramEntry = ForwardingHistoryEntry.fromMap({
        'id': 'rec-3',
        'timestamp': 1700000010000,
        'filterTitle': '텔레그램 알림',
        'messageType': 'sms',
        'sender': '15881688',
        'destination': 'Telegram (123456789)',
        'bodyPreview': '결제 완료',
        'transport': 'telegram',
        'status': 'sent',
      });
      final webhookEntry = ForwardingHistoryEntry.fromMap({
        'id': 'rec-4',
        'timestamp': 1700000020000,
        'filterTitle': '슬랙 웹훅',
        'messageType': 'mms',
        'sender': '0212345678',
        'destination': 'hooks.slack.com',
        'bodyPreview': '안내 메시지',
        'transport': 'webhook',
        'status': 'failed',
        'errorDetail': 'HTTP 404',
      });

      expect(telegramEntry.transportLabel, '텔레그램');
      expect(telegramEntry.isSuccess, isTrue);
      expect(webhookEntry.transportLabel, 'Webhook');
      expect(webhookEntry.isFailure, isTrue);
    });

    test('parses app notification message type and label', () {
      final entry = ForwardingHistoryEntry.fromMap({
        'id': 'rec-5',
        'timestamp': 1700000030000,
        'filterTitle': '카카오톡 알림',
        'messageType': 'notification',
        'sender': '카카오톡 · 홍길동',
        'destination': 'Telegram (123456789)',
        'bodyPreview': '오늘 회의 3시입니다',
        'transport': 'telegram',
        'status': 'sent',
      });

      expect(entry.messageType, 'notification');
      expect(entry.messageTypeLabel, '앱 알림');
      expect(entry.sender, '카카오톡 · 홍길동');
      expect(entry.isSuccess, isTrue);
    });
  });
}
