class SupportBan {
  final String userId;
  final String? bannedBy;
  final String reason;
  final DateTime bannedAt;
  // Optional profile fields (joined for admin UI)
  final String? username;
  final String? email;
  final String? avatarUrl;

  const SupportBan({
    required this.userId,
    this.bannedBy,
    this.reason = '',
    required this.bannedAt,
    this.username,
    this.email,
    this.avatarUrl,
  });

  factory SupportBan.fromJson(Map<String, dynamic> json) {
    final profile = json['profiles'] is Map ? json['profiles'] as Map : null;
    final rawAt = json['banned_at']?.toString() ?? json['created_at']?.toString();
    return SupportBan(
      userId: json['user_id']?.toString() ?? json['id']?.toString() ?? '',
      bannedBy: json['banned_by']?.toString(),
      reason: json['reason']?.toString() ?? '',
      bannedAt: (rawAt != null ? DateTime.tryParse(rawAt) : null) ?? DateTime.now(),
      username: profile?['username']?.toString() ?? json['username']?.toString(),
      email: profile?['email']?.toString() ?? json['email']?.toString(),
      avatarUrl:
          profile?['avatar_url']?.toString() ?? json['avatar_url']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'user_id': userId,
        if (bannedBy != null) 'banned_by': bannedBy,
        'reason': reason,
        'banned_at': bannedAt.toUtc().toIso8601String(),
        if (username != null) 'username': username,
        if (email != null) 'email': email,
        if (avatarUrl != null) 'avatar_url': avatarUrl,
      };

  SupportBan copyWith({
    String? reason,
    String? username,
    String? email,
    String? avatarUrl,
  }) {
    return SupportBan(
      userId: userId,
      bannedBy: bannedBy,
      reason: reason ?? this.reason,
      bannedAt: bannedAt,
      username: username ?? this.username,
      email: email ?? this.email,
      avatarUrl: avatarUrl ?? this.avatarUrl,
    );
  }

  String get displayName {
    if (username != null && username!.trim().isNotEmpty) {
      return '@${username!.trim()}';
    }
    if (email != null && email!.trim().isNotEmpty) {
      return email!.trim();
    }
    return userId.length > 10 ? '${userId.substring(0, 10)}…' : userId;
  }

  String get timeAgo {
    final diff = DateTime.now().difference(bannedAt.toLocal());
    if (diff.isNegative || diff.inSeconds < 60) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    if (diff.inDays < 30) return '${(diff.inDays / 7).floor()}w ago';
    return '${(diff.inDays / 30).floor()}mo ago';
  }
}
