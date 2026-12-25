enum ForwardingStatus {
  pending,
  sent,
  fallbackSent,
  failed,
}

class ForwardingHistoryEntry {
  const ForwardingHistoryEntry({
    required this.id,
    required this.timestamp,
    required this.filterTitle,
    required this.messageType,
    required this.sender,
    required this.destination,
    required this.bodyPreview,
    required this.transport,
    required this.status,
    this.errorDetail,
  });

  final String id;
  final DateTime timestamp;
  final String filterTitle;
  final String messageType;
  final String sender;
  final String destination;
  final String bodyPreview;
  final String transport;
  final ForwardingStatus status;
  final String? errorDetail;

  bool get isSuccess =>
      status == ForwardingStatus.sent || status == ForwardingStatus.fallbackSent;

  bool get isFailure => status == ForwardingStatus.failed;

  String get statusLabel {
    return switch (status) {
      ForwardingStatus.pending => '전송 중',
      ForwardingStatus.sent => '전달 완료',
      ForwardingStatus.fallbackSent => 'SMS 폴백 완료',
      ForwardingStatus.failed => '전달 실패',
    };
  }

  String get messageTypeLabel {
    return switch (messageType) {
      'mms' => 'MMS',
      'notification' => '앱 알림',
      _ => 'SMS',
    };
  }

  String get transportLabel {
    return switch (transport) {
      'mms' => 'MMS',
      'multipart_sms_fallback' => 'SMS 폴백',
      'telegram' => '텔레그램',
      'webhook' => 'Webhook',
      _ => 'SMS',
    };
  }

  factory ForwardingHistoryEntry.fromMap(Map<Object?, Object?> map) {
    final rawTimestamp = map['timestamp'];
    final epochMs = switch (rawTimestamp) {
      int value => value,
      num value => value.toInt(),
      String value => int.tryParse(value) ?? 0,
      _ => 0,
    };

    final rawStatus = (map['status'] as String?)?.toLowerCase() ?? 'pending';
    final status = switch (rawStatus) {
      'sent' => ForwardingStatus.sent,
      'fallback_sent' => ForwardingStatus.fallbackSent,
      'failed' => ForwardingStatus.failed,
      _ => ForwardingStatus.pending,
    };

    final rawError = (map['errorDetail'] as String?)?.trim();

    final rawType = (map['messageType'] as String?)?.trim().toLowerCase() ?? 'sms';
    final messageType = switch (rawType) {
      'mms' => 'mms',
      'notification' => 'notification',
      _ => 'sms',
    };

    return ForwardingHistoryEntry(
      id: (map['id'] as String?)?.trim() ?? '',
      timestamp: DateTime.fromMillisecondsSinceEpoch(epochMs),
      filterTitle: (map['filterTitle'] as String?)?.trim().isNotEmpty == true
          ? (map['filterTitle'] as String).trim()
          : '자동 전달',
      messageType: messageType,
      sender: (map['sender'] as String?)?.trim().isNotEmpty == true
          ? (map['sender'] as String).trim()
          : '알 수 없음',
      destination: (map['destination'] as String?)?.trim() ?? '',
      bodyPreview: (map['bodyPreview'] as String?)?.trim() ?? '',
      transport: (map['transport'] as String?)?.trim().toLowerCase() ?? 'sms',
      status: status,
      errorDetail: rawError != null && rawError.isNotEmpty ? rawError : null,
    );
  }
}
