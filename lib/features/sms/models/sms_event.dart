class SmsEvent {
  const SmsEvent({
    required this.messageType,
    required this.address,
    required this.body,
    required this.receivedAt,
    this.packageName,
  });

  final String messageType;
  final String address;
  final String body;
  final DateTime receivedAt;
  final String? packageName;

  factory SmsEvent.fromMap(Map<Object?, Object?> map) {
    final rawTimestamp = map['receivedAt'];
    final timestamp = switch (rawTimestamp) {
      int value => value,
      num value => value.toInt(),
      String value => int.tryParse(value) ?? DateTime.now().millisecondsSinceEpoch,
      _ => DateTime.now().millisecondsSinceEpoch,
    };

    final rawType = (map['messageType'] as String?)?.trim().toLowerCase() ?? 'sms';
    final messageType = switch (rawType) {
      'mms' => 'mms',
      'notification' => 'notification',
      _ => 'sms',
    };
    final rawPackage = (map['packageName'] as String?)?.trim();

    return SmsEvent(
      messageType: messageType,
      address: (map['address'] as String?)?.trim().isNotEmpty == true
          ? map['address']! as String
          : '알 수 없음',
      body: (map['body'] as String?)?.trim() ?? '',
      receivedAt: DateTime.fromMillisecondsSinceEpoch(timestamp),
      packageName: rawPackage != null && rawPackage.isNotEmpty ? rawPackage : null,
    );
  }
}

