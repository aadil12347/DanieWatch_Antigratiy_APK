import 'package:flutter/material.dart';

class SupportTicket {
  final String id;
  final String userId;
  final String subject;
  final String description;
  final String category;
  final String status;
  final DateTime? lastMessageAt;
  final String? lastMessagePreview;
  final String? lastMessageBy;
  final bool unreadByAdmin;
  final bool unreadByUser;
  final DateTime createdAt;
  // Joined from profiles (for admin view)
  final String? username;
  final String? userAvatarUrl;
  final String? userEmail;

  const SupportTicket({
    required this.id,
    required this.userId,
    required this.subject,
    this.description = '',
    required this.category,
    required this.status,
    this.lastMessageAt,
    this.lastMessagePreview,
    this.lastMessageBy,
    this.unreadByAdmin = true,
    this.unreadByUser = false,
    required this.createdAt,
    this.username,
    this.userAvatarUrl,
    this.userEmail,
  });

  factory SupportTicket.fromJson(Map<String, dynamic> json) {
    // Handle joined profile data
    final profile = json['profiles'] is Map ? json['profiles'] as Map : null;
    final lastMsgRaw = json['last_message_at']?.toString();
    final createdRaw = json['created_at']?.toString();
    return SupportTicket(
      id: json['id']?.toString() ?? '',
      userId: json['user_id']?.toString() ?? '',
      subject: json['subject']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      category: json['category']?.toString() ?? 'other',
      status: json['status']?.toString() ?? 'new',
      lastMessageAt: lastMsgRaw != null ? DateTime.tryParse(lastMsgRaw) : null,
      lastMessagePreview: json['last_message_preview']?.toString(),
      lastMessageBy: json['last_message_by']?.toString(),
      unreadByAdmin: (json['unread_by_admin'] as bool?) ?? true,
      unreadByUser: (json['unread_by_user'] as bool?) ?? false,
      createdAt: (createdRaw != null ? DateTime.tryParse(createdRaw) : null) ??
          DateTime.now(),
      username: profile?['username']?.toString(),
      userAvatarUrl: profile?['avatar_url']?.toString(),
      userEmail: profile?['email']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'user_id': userId,
        'subject': subject,
        'description': description,
        'category': category,
        'status': status,
      };

  SupportTicket copyWith({
    String? status,
    DateTime? lastMessageAt,
    String? lastMessagePreview,
    String? lastMessageBy,
    bool? unreadByAdmin,
    bool? unreadByUser,
  }) {
    return SupportTicket(
      id: id,
      userId: userId,
      subject: subject,
      description: description,
      category: category,
      status: status ?? this.status,
      lastMessageAt: lastMessageAt ?? this.lastMessageAt,
      lastMessagePreview: lastMessagePreview ?? this.lastMessagePreview,
      lastMessageBy: lastMessageBy ?? this.lastMessageBy,
      unreadByAdmin: unreadByAdmin ?? this.unreadByAdmin,
      unreadByUser: unreadByUser ?? this.unreadByUser,
      createdAt: createdAt,
      username: username,
      userAvatarUrl: userAvatarUrl,
      userEmail: userEmail,
    );
  }

  // ── Helpers ──────────────────────────────────────────────────

  String get categoryLabel {
    switch (category) {
      case 'add_movie_series':
        return 'Add Movie or Series';
      case 'add_movie':
        return 'Add Movie';
      case 'add_tv_show':
        return 'Add TV Show';
      case 'bug_report':
        return 'Bug Report';
      case 'feature_request':
        return 'Feature Request';
      default:
        return 'Other';
    }
  }

  IconData get categoryIcon {
    switch (category) {
      case 'add_movie_series':
        return Icons.movie_filter_rounded;
      case 'add_movie':
        return Icons.movie_rounded;
      case 'add_tv_show':
        return Icons.tv_rounded;
      case 'bug_report':
        return Icons.bug_report_rounded;
      case 'feature_request':
        return Icons.lightbulb_rounded;
      default:
        return Icons.chat_bubble_rounded;
    }
  }

  Color get categoryColor {
    switch (category) {
      case 'add_movie_series':
        return const Color(0xFFFF6B74);
      case 'add_movie':
        return const Color(0xFFFF6B74);
      case 'add_tv_show':
        return const Color(0xFF38BDF8);
      case 'bug_report':
        return const Color(0xFFF87171);
      case 'feature_request':
        return const Color(0xFFFBBF24);
      default:
        return const Color(0xFFA1A1AC);
    }
  }

  String get statusLabel {
    switch (status) {
      case 'new':
        return 'New';
      case 'open':
        return 'Open';
      case 'pending':
        return 'Pending';
      case 'completed':
        return 'Completed';
      case 'rejected':
        return 'Rejected';
      default:
        return status;
    }
  }

  /// Whether the status badge should be visible in the UI.
  /// 'open' status (admin has seen the ticket) shows no badge.
  bool get showStatusBadge => status != 'open';

  Color get statusColor {
    switch (status) {
      case 'new':
        return const Color(0xFF38BDF8);
      case 'open':
        return const Color(0xFF94A3B8);
      case 'pending':
        return const Color(0xFFFBBF24);
      case 'completed':
        return const Color(0xFF34D399);
      case 'rejected':
        return const Color(0xFFF87171);
      default:
        return const Color(0xFF94A3B8);
    }
  }

  bool get isClosed => status == 'completed' || status == 'rejected';

  String get timeAgo {
    final now = DateTime.now();
    final target = (lastMessageAt ?? createdAt).toLocal();
    final diff = now.difference(target);
    if (diff.isNegative) return 'now';
    if (diff.inSeconds < 60) return 'now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    if (diff.inDays < 30) return '${(diff.inDays / 7).floor()}w ago';
    return '${(diff.inDays / 30).floor()}mo ago';
  }
}
