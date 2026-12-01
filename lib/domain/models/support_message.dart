class SupportMessage {
  final String id;
  final String ticketId;
  final String senderId;
  final String body;
  final bool isAdmin;
  final DateTime createdAt;
  final DateTime? readAt;

  const SupportMessage({
    required this.id,
    required this.ticketId,
    required this.senderId,
    required this.body,
    this.isAdmin = false,
    required this.createdAt,
    this.readAt,
  });

  factory SupportMessage.fromJson(Map<String, dynamic> json) {
    final createdRaw = json['created_at']?.toString();
    final readRaw = json['read_at']?.toString();
    return SupportMessage(
      id: json['id']?.toString() ?? '',
      ticketId: json['ticket_id']?.toString() ?? '',
      senderId: json['sender_id']?.toString() ?? '',
      body: json['body']?.toString() ?? '',
      isAdmin: (json['is_admin'] as bool?) ?? false,
      createdAt: (createdRaw != null ? DateTime.tryParse(createdRaw) : null) ??
          DateTime.now(),
      readAt: readRaw != null ? DateTime.tryParse(readRaw) : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'ticket_id': ticketId,
        'sender_id': senderId,
        'body': body,
        'is_admin': isAdmin,
      };

  /// WhatsApp-style message status
  /// - sent: message exists in DB
  /// - read: readAt is set (recipient opened the chat)
  MessageStatus get status {
    if (readAt != null) return MessageStatus.read;
    return MessageStatus.delivered;
  }

  String get timeFormatted {
    final local = createdAt.toLocal();
    final h = local.hour;
    final m = local.minute.toString().padLeft(2, '0');
    final period = h >= 12 ? 'PM' : 'AM';
    final hour12 = h > 12 ? h - 12 : (h == 0 ? 12 : h);
    return '$hour12:$m $period';
  }

  String get dateFormatted {
    final local = createdAt.toLocal();
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return '${months[local.month - 1]} ${local.day}';
  }
}

enum MessageStatus { delivered, read }
