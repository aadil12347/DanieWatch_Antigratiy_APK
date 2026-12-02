import 'package:flutter_test/flutter_test.dart';
import 'package:daniewatch_app/domain/models/support_ban.dart';
import 'package:daniewatch_app/domain/models/support_ticket.dart';

void main() {
  group('SupportBan model', () {
    test('parses joined profile JSON and formats displayName', () {
      final now = DateTime.now().toUtc();
      final ban = SupportBan.fromJson({
        'user_id': 'user-1234567890',
        'banned_by': 'admin-1',
        'reason': 'Spam flooding',
        'banned_at': now.toIso8601String(),
        'profiles': {
          'username': 'spammer99',
          'email': 'spam@example.com',
          'avatar_url': 'https://example.com/a.png',
        },
      });

      expect(ban.userId, 'user-1234567890');
      expect(ban.bannedBy, 'admin-1');
      expect(ban.reason, 'Spam flooding');
      expect(ban.username, 'spammer99');
      expect(ban.email, 'spam@example.com');
      expect(ban.avatarUrl, 'https://example.com/a.png');
      expect(ban.displayName, '@spammer99');
      expect(ban.timeAgo, 'just now');
    });

    test('falls back to email or truncated userId when username missing', () {
      final withEmail = SupportBan(
        userId: '1234567890abcdef',
        email: 'viewer@daniewatch.app',
        bannedAt: DateTime.now().subtract(const Duration(hours: 3)),
      );
      expect(withEmail.displayName, 'viewer@daniewatch.app');
      expect(withEmail.timeAgo, '3h ago');

      final idOnly = SupportBan(
        userId: '1234567890abcdef',
        bannedAt: DateTime.now().subtract(const Duration(days: 2)),
      );
      expect(idOnly.displayName, '1234567890…');
      expect(idOnly.timeAgo, '2d ago');
    });

    test('round-trips toJson and copyWith cleanly', () {
      final ban = SupportBan(
        userId: 'u-42',
        bannedBy: 'admin-7',
        reason: 'Abusive language',
        bannedAt: DateTime.utc(2026, 12, 1, 10, 0, 0),
        username: 'tester',
      );
      final json = ban.toJson();
      final restored = SupportBan.fromJson(json);

      expect(restored.userId, ban.userId);
      expect(restored.bannedBy, ban.bannedBy);
      expect(restored.reason, ban.reason);
      expect(restored.username, 'tester');

      final updated = restored.copyWith(reason: 'Updated reason');
      expect(updated.reason, 'Updated reason');
      expect(updated.userId, 'u-42');
    });
  });

  group('SupportTicket helpers', () {
    test('detects closed status and hides open status badge', () {
      final openTicket = SupportTicket(
        id: 't1',
        userId: 'u1',
        subject: 'Add Inception',
        category: 'add_movie_series',
        status: 'open',
        createdAt: DateTime.now(),
      );
      expect(openTicket.isClosed, isFalse);
      expect(openTicket.showStatusBadge, isFalse);

      final completed = openTicket.copyWith(status: 'completed');
      expect(completed.isClosed, isTrue);
      expect(completed.showStatusBadge, isTrue);

      final rejected = openTicket.copyWith(status: 'rejected');
      expect(rejected.isClosed, isTrue);
      expect(rejected.showStatusBadge, isTrue);
    });
  });
}
