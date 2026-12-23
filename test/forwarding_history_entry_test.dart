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
  });
}
