import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../domain/models/support_ban.dart';
import '../../domain/models/support_ticket.dart';
import '../../domain/models/support_message.dart';
import '../../main.dart' show supabaseReady;
import 'auth_provider.dart';
import 'admin_provider.dart';

SupabaseClient get _supabase => Supabase.instance.client;

const String _banTable = 'support_banned_users';
const String _banConfigKey = 'support_banned_users';

/// Result returned from admin block / unblock operations.
class SupportBanResult {
  final bool success;
  final String? errorMessage;
  final bool needsMigration;
  final SupportBan? ban;

  const SupportBanResult({
    required this.success,
    this.errorMessage,
    this.needsMigration = false,
    this.ban,
  });
}

/// Detailed result returned when sending a support message.
class SupportSendResult {
  final bool success;
  final bool isBlocked;
  final String? errorMessage;

  const SupportSendResult({
    required this.success,
    this.isBlocked = false,
    this.errorMessage,
  });
}

// ─── Support Service (mutations) ──────────────────────────────────────────

class SupportService {
  SupportService._();
  static final instance = SupportService._();

  bool _isTableMissingError(Object error) {
    final msg = error.toString().toLowerCase();
    return msg.contains('42p01') ||
        msg.contains('pgrst205') ||
        msg.contains('does not exist') ||
        msg.contains('could not find the table');
  }

  bool _isPermissionDeniedError(Object error) {
    final msg = error.toString().toLowerCase();
    return msg.contains('42501') ||
        msg.contains('row-level security') ||
        msg.contains('permission denied') ||
        msg.contains('blocked from');
  }

  Future<bool> _isUserAdminInDb(String userId) async {
    try {
      final row = await _supabase
          .from('admins')
          .select('id')
          .eq('user_id', userId)
          .maybeSingle();
      return row != null;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, Map<String, dynamic>>> _fetchProfileMap(
    List<String> userIds,
  ) async {
    if (userIds.isEmpty) return {};
    try {
      final rows = await _supabase
          .from('profiles')
          .select('id, username, avatar_url, email')
          .inFilter('id', userIds);
      final map = <String, Map<String, dynamic>>{};
      for (final row in rows) {
        final id = row['id']?.toString();
        if (id != null && id.isNotEmpty) {
          map[id] = Map<String, dynamic>.from(row);
        }
      }
      return map;
    } catch (e) {
      debugPrint('Error fetching profiles for support: $e');
      return {};
    }
  }

  Future<Map<String, dynamic>> _readFallbackBanMap() async {
    try {
      final row = await _supabase
          .from('app_config')
          .select('value')
          .eq('key', _banConfigKey)
          .maybeSingle();
      if (row != null && row['value'] is Map) {
        return Map<String, dynamic>.from(row['value'] as Map);
      }
    } catch (e) {
      debugPrint('Fallback ban map read error: $e');
    }
    return {};
  }

  Future<List<SupportBan>> _parseBanMapWithProfiles(
    Map<String, dynamic> rawMap,
  ) async {
    if (rawMap.isEmpty) return [];
    final userIds = rawMap.keys.where((k) => k.isNotEmpty).toList();
    final profiles = await _fetchProfileMap(userIds);
    final list = <SupportBan>[];
    for (final entry in rawMap.entries) {
      if (entry.value is! Map) continue;
      final json = Map<String, dynamic>.from(entry.value as Map);
      json['user_id'] = json['user_id'] ?? entry.key;
      final profile = profiles[entry.key];
      if (profile != null) {
        json['profiles'] = profile;
      }
      list.add(SupportBan.fromJson(json));
    }
    list.sort((a, b) => b.bannedAt.compareTo(a.bannedAt));
    return list;
  }

  /// Fetch all currently blocked users (admin).
  Future<List<SupportBan>> fetchBannedUsers() async {
    final client = safeSupabaseClient;
    if (client == null) return [];
    try {
      final rows = await client
          .from(_banTable)
          .select('user_id, banned_by, reason, banned_at')
          .order('banned_at', ascending: false);
      final rawList = List<Map<String, dynamic>>.from(rows);
      final userIds = rawList
          .map((r) => r['user_id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();
      final profiles = await _fetchProfileMap(userIds);
      return rawList.map((r) {
        final copy = Map<String, dynamic>.from(r);
        final uid = copy['user_id']?.toString() ?? '';
        if (profiles[uid] != null) {
          copy['profiles'] = profiles[uid];
        }
        return SupportBan.fromJson(copy);
      }).toList();
    } catch (e) {
      if (_isTableMissingError(e)) {
        final map = await _readFallbackBanMap();
        return _parseBanMapWithProfiles(map);
      }
      debugPrint('Error fetching banned users: $e');
      return [];
    }
  }

  /// Check if a specific user is currently blocked from support chat.
  Future<SupportBan?> getUserBan(String userId) async {
    if (userId.isEmpty) return null;
    final client = safeSupabaseClient;
    if (client == null) return null;
    try {
      final row = await client
          .from(_banTable)
          .select('user_id, banned_by, reason, banned_at')
          .eq('user_id', userId)
          .maybeSingle();
      if (row == null) return null;
      return SupportBan.fromJson(Map<String, dynamic>.from(row));
    } catch (e) {
      if (_isTableMissingError(e)) {
        final map = await _readFallbackBanMap();
        final entry = map[userId];
        if (entry is Map) {
          final json = Map<String, dynamic>.from(entry);
          json['user_id'] = json['user_id'] ?? userId;
          return SupportBan.fromJson(json);
        }
        return null;
      }
      debugPrint('Error checking user ban status: $e');
      return null;
    }
  }

  /// Block/ban a user from sending messages or creating new support tickets.
  Future<SupportBanResult> banUser({
    required String userId,
    String reason = '',
    String? ticketId,
    String? username,
    String? email,
    String? avatarUrl,
  }) async {
    final admin = safeSupabaseClient?.auth.currentUser;
    if (admin == null) {
      return const SupportBanResult(
        success: false,
        errorMessage: 'You must be signed in as an admin.',
      );
    }
    if (userId.isEmpty) {
      return const SupportBanResult(
        success: false,
        errorMessage: 'Invalid user ID.',
      );
    }
    if (userId == admin.id || await _isUserAdminInDb(userId)) {
      return const SupportBanResult(
        success: false,
        errorMessage: 'Admins cannot be blocked from support.',
      );
    }

    final trimmedReason = reason.trim();
    final now = DateTime.now().toUtc();
    final nowIso = now.toIso8601String();
    final dbPayload = {
      'user_id': userId,
      'banned_by': admin.id,
      'reason': trimmedReason,
      'banned_at': nowIso,
    };

    try {
      await _supabase
          .from(_banTable)
          .upsert(dbPayload, onConflict: 'user_id');
    } catch (e) {
      if (_isTableMissingError(e)) {
        try {
          final map = await _readFallbackBanMap();
          map[userId] = {
            ...dbPayload,
            if (username != null) 'username': username,
            if (email != null) 'email': email,
            if (avatarUrl != null) 'avatar_url': avatarUrl,
          };
          await _supabase.from('app_config').upsert({
            'key': _banConfigKey,
            'value': map,
          }, onConflict: 'key');
        } catch (fallbackError) {
          debugPrint('Fallback ban write error: $fallbackError');
          return const SupportBanResult(
            success: false,
            needsMigration: true,
            errorMessage:
                'Run supabase/migrations/20261202_support_ban_system.sql in your Supabase SQL Editor to activate user blocking.',
          );
        }
      } else {
        debugPrint('Error banning user: $e');
        return SupportBanResult(
          success: false,
          errorMessage: _isPermissionDeniedError(e)
              ? 'Permission denied. Verify your admin role in Supabase.'
              : 'Failed to block user. Please try again.',
        );
      }
    }

    if (ticketId != null && ticketId.isNotEmpty) {
      await _postModerationSystemMessage(
        ticketId: ticketId,
        adminId: admin.id,
        body: trimmedReason.isNotEmpty
            ? '🚫 User blocked from support chat · $trimmedReason'
            : '🚫 User blocked from support chat',
        preview: 'User blocked from support chat',
      );
    }

    return SupportBanResult(
      success: true,
      ban: SupportBan(
        userId: userId,
        bannedBy: admin.id,
        reason: trimmedReason,
        bannedAt: now,
        username: username,
        email: email,
        avatarUrl: avatarUrl,
      ),
    );
  }

  /// Block a user by their email address or @username from the admin manager.
  Future<SupportBanResult> banUserByIdentifier({
    required String identifier,
    String reason = '',
  }) async {
    final cleaned = identifier.trim().replaceFirst(RegExp(r'^@+'), '');
    if (cleaned.isEmpty) {
      return const SupportBanResult(
        success: false,
        errorMessage: 'Enter a username or email address.',
      );
    }

    try {
      Map<String, dynamic>? profile;
      if (cleaned.contains('@')) {
        profile = await _supabase
            .from('profiles')
            .select('id, username, email, avatar_url')
            .ilike('email', cleaned)
            .maybeSingle();
      } else {
        profile = await _supabase
            .from('profiles')
            .select('id, username, email, avatar_url')
            .ilike('username', cleaned)
            .maybeSingle();
      }

      if (profile == null) {
        return SupportBanResult(
          success: false,
          errorMessage: 'No user found matching "$identifier".',
        );
      }

      return banUser(
        userId: profile['id']?.toString() ?? '',
        reason: reason,
        username: profile['username']?.toString(),
        email: profile['email']?.toString(),
        avatarUrl: profile['avatar_url']?.toString(),
      );
    } catch (e) {
      debugPrint('Error finding user to ban: $e');
      return const SupportBanResult(
        success: false,
        errorMessage: 'Could not look up user profile.',
      );
    }
  }

  /// Unblock/unban a user so they can send messages and open tickets again.
  Future<SupportBanResult> unbanUser({
    required String userId,
    String? ticketId,
  }) async {
    final admin = safeSupabaseClient?.auth.currentUser;
    if (admin == null) {
      return const SupportBanResult(
        success: false,
        errorMessage: 'You must be signed in as an admin.',
      );
    }
    if (userId.isEmpty) {
      return const SupportBanResult(
        success: false,
        errorMessage: 'Invalid user ID.',
      );
    }

    try {
      await _supabase.from(_banTable).delete().eq('user_id', userId);
    } catch (e) {
      if (_isTableMissingError(e)) {
        try {
          final map = await _readFallbackBanMap();
          map.remove(userId);
          await _supabase.from('app_config').upsert({
            'key': _banConfigKey,
            'value': map,
          }, onConflict: 'key');
        } catch (fallbackError) {
          debugPrint('Fallback unban write error: $fallbackError');
          return const SupportBanResult(
            success: false,
            needsMigration: true,
            errorMessage:
                'Run supabase/migrations/20261202_support_ban_system.sql in Supabase SQL Editor.',
          );
        }
      } else {
        debugPrint('Error unbanning user: $e');
        return const SupportBanResult(
          success: false,
          errorMessage: 'Failed to unblock user. Please try again.',
        );
      }
    }

    if (ticketId != null && ticketId.isNotEmpty) {
      await _postModerationSystemMessage(
        ticketId: ticketId,
        adminId: admin.id,
        body: '✅ User unblocked from support chat',
        preview: 'User unblocked from support chat',
      );
    }

    return const SupportBanResult(success: true);
  }

  Future<void> _postModerationSystemMessage({
    required String ticketId,
    required String adminId,
    required String body,
    required String preview,
  }) async {
    try {
      await _supabase.from('support_messages').insert({
        'ticket_id': ticketId,
        'sender_id': adminId,
        'body': body,
        'is_admin': true,
      });
      await _supabase.from('support_tickets').update({
        'last_message_at': DateTime.now().toIso8601String(),
        'last_message_preview': preview,
        'last_message_by': adminId,
        'unread_by_user': true,
        'updated_at': DateTime.now().toIso8601String(),
      }).eq('id', ticketId);
    } catch (e) {
      debugPrint('Moderation notice message failed (ban state saved): $e');
    }
  }

  /// Create a new ticket with an initial message
  Future<SupportTicket?> createTicket({
    required String subject,
    required String description,
    required String category,
  }) async {
    final user = _supabase.auth.currentUser;
    if (user == null) return null;

    // Enforce block status before creating a new ticket
    final isAdmin = await _isUserAdminInDb(user.id);
    if (!isAdmin) {
      final ban = await getUserBan(user.id);
      if (ban != null) {
        debugPrint('Blocked user ${user.id} attempted to create ticket.');
        return null;
      }
    }

    try {
      // 1. Insert the ticket
      final ticketData = await _supabase.from('support_tickets').insert({
        'user_id': user.id,
        'subject': subject,
        'description': description,
        'category': category,
        'status': 'new',
        'last_message_at': DateTime.now().toIso8601String(),
        'last_message_preview': description.length > 100
            ? '${description.substring(0, 100)}...'
            : description,
        'last_message_by': user.id,
        'unread_by_admin': true,
        'unread_by_user': false,
      }).select().single();

      final ticket = SupportTicket.fromJson(ticketData);

      // 2. Insert the initial message
      await _supabase.from('support_messages').insert({
        'ticket_id': ticket.id,
        'sender_id': user.id,
        'body': description,
        'is_admin': false,
      });

      // 3. Notify all admins about the new ticket
      try {
        String userName = 'User';
        try {
          final profile = await _supabase
              .from('profiles')
              .select('full_name, username')
              .eq('id', user.id)
              .maybeSingle();
          if (profile != null) {
            userName = (profile['full_name'] as String?)?.isNotEmpty == true
                ? profile['full_name'] as String
                : (profile['username'] as String?) ?? 'User';
          }
        } catch (_) {}

        await _supabase.functions.invoke(
          'send-push-notification',
          body: {
            'type': 'support_admin_notify',
            'sender_id': user.id,
            'ticket_id': ticket.id,
            'title': '🆕 $userName',
            'body': subject,
            'data': {
              'type': 'support_ticket',
              'ticket_id': ticket.id,
            },
          },
        );
      } catch (e) {
        debugPrint('Push notification failed (ticket still created): $e');
      }

      return ticket;
    } catch (e) {
      debugPrint('Error creating ticket: $e');
      return null;
    }
  }

  /// Send a message in a ticket with detailed block/error reporting
  Future<SupportSendResult> sendMessageDetailed({
    required String ticketId,
    required String body,
    required bool isAdmin,
  }) async {
    final user = _supabase.auth.currentUser;
    if (user == null) {
      return const SupportSendResult(
        success: false,
        errorMessage: 'Please sign in to send a message.',
      );
    }

    // Enforce block check before hitting DB (DB trigger also enforces server-side)
    if (!isAdmin) {
      final ban = await getUserBan(user.id);
      if (ban != null) {
        return SupportSendResult(
          success: false,
          isBlocked: true,
          errorMessage: ban.reason.isNotEmpty
              ? 'You are blocked from sending messages: ${ban.reason}'
              : 'You have been blocked from sending messages by an admin.',
        );
      }
    }

    try {
      // 1. Insert message
      await _supabase.from('support_messages').insert({
        'ticket_id': ticketId,
        'sender_id': user.id,
        'body': body,
        'is_admin': isAdmin,
      });

      // 2. Update ticket metadata
      final preview = body.length > 100 ? '${body.substring(0, 100)}...' : body;
      await _supabase.from('support_tickets').update({
        'last_message_at': DateTime.now().toIso8601String(),
        'last_message_preview': preview,
        'last_message_by': user.id,
        'unread_by_admin': !isAdmin,
        'unread_by_user': isAdmin,
        'updated_at': DateTime.now().toIso8601String(),
      }).eq('id', ticketId);

      // 3. Send push notification to the other party
      try {
        if (isAdmin) {
          final ticketData = await _supabase
              .from('support_tickets')
              .select('user_id')
              .eq('id', ticketId)
              .single();
          final targetUserId = ticketData['user_id'] as String;

          await _supabase.functions.invoke(
            'send-push-notification',
            body: {
              'target_user_id': targetUserId,
              'sender_id': user.id,
              'ticket_id': ticketId,
              'title': '💬 Support Reply',
              'body': preview,
              'data': {
                'type': 'support_ticket',
                'ticket_id': ticketId,
              },
            },
          );
        } else {
          String userName = 'User';
          try {
            final profile = await _supabase
                .from('profiles')
                .select('full_name, username')
                .eq('id', user.id)
                .maybeSingle();
            if (profile != null) {
              userName = (profile['full_name'] as String?)?.isNotEmpty == true
                  ? profile['full_name'] as String
                  : (profile['username'] as String?) ?? 'User';
            }
          } catch (_) {}

          await _supabase.functions.invoke(
            'send-push-notification',
            body: {
              'type': 'support_admin_notify',
              'sender_id': user.id,
              'ticket_id': ticketId,
              'title': '💬 $userName',
              'body': preview,
              'data': {
                'type': 'support_ticket',
                'ticket_id': ticketId,
              },
            },
          );
        }
      } catch (e) {
        debugPrint('Push notification failed (message still sent): $e');
      }

      return const SupportSendResult(success: true);
    } catch (e) {
      debugPrint('Error sending message: $e');
      if (_isPermissionDeniedError(e)) {
        return const SupportSendResult(
          success: false,
          isBlocked: true,
          errorMessage: 'You have been blocked from sending messages.',
        );
      }
      return const SupportSendResult(
        success: false,
        errorMessage: 'Failed to send message. Please try again.',
      );
    }
  }

  /// Send a message in a ticket (backwards-compatible boolean wrapper)
  Future<bool> sendMessage({
    required String ticketId,
    required String body,
    required bool isAdmin,
  }) async {
    final result = await sendMessageDetailed(
      ticketId: ticketId,
      body: body,
      isAdmin: isAdmin,
    );
    return result.success;
  }

  /// Update ticket status (admin only)
  Future<bool> updateTicketStatus(String ticketId, String newStatus) async {
    try {
      await _supabase.from('support_tickets').update({
        'status': newStatus,
        'updated_at': DateTime.now().toIso8601String(),
        'unread_by_user': true,
      }).eq('id', ticketId);

      // Insert a system-like message about the status change
      final user = _supabase.auth.currentUser;
      if (user != null) {
        final statusLabel = _statusLabel(newStatus);
        await _supabase.from('support_messages').insert({
          'ticket_id': ticketId,
          'sender_id': user.id,
          'body': '📋 Request status changed to "$statusLabel"',
          'is_admin': true,
        });

        // Update last message preview
        await _supabase.from('support_tickets').update({
          'last_message_at': DateTime.now().toIso8601String(),
          'last_message_preview': 'Status changed to $statusLabel',
          'last_message_by': user.id,
        }).eq('id', ticketId);

        // Notify the ticket owner about the status change
        try {
          final ticketData = await _supabase
              .from('support_tickets')
              .select('user_id')
              .eq('id', ticketId)
              .single();
          final targetUserId = ticketData['user_id'] as String;

          await _supabase.functions.invoke(
            'send-push-notification',
            body: {
              'target_user_id': targetUserId,
              'sender_id': user.id,
              'ticket_id': ticketId,
              'title': '📋 Request $statusLabel',
              'body': 'Your support request status changed to "$statusLabel"',
              'data': {
                'type': 'support_ticket',
                'ticket_id': ticketId,
              },
            },
          );
        } catch (e) {
          debugPrint('Status change push failed: $e');
        }
      }

      return true;
    } catch (e) {
      debugPrint('Error updating ticket status: $e');
      return false;
    }
  }

  /// Bulk update status for multiple tickets
  Future<bool> bulkUpdateStatus(List<String> ticketIds, String newStatus) async {
    try {
      final user = safeSupabaseClient?.auth.currentUser;
      if (user == null || ticketIds.isEmpty) return false;

      var allOk = true;
      for (final ticketId in ticketIds) {
        final ok = await updateTicketStatus(ticketId, newStatus);
        if (!ok) allOk = false;
      }
      return allOk;
    } catch (e) {
      debugPrint('Error bulk updating: $e');
      return false;
    }
  }

  /// Bulk reply to multiple tickets
  Future<bool> bulkReply(List<String> ticketIds, String message) async {
    try {
      if (ticketIds.isEmpty) return false;
      var allOk = true;
      for (final ticketId in ticketIds) {
        final ok =
            await sendMessage(ticketId: ticketId, body: message, isAdmin: true);
        if (!ok) allOk = false;
      }
      return allOk;
    } catch (e) {
      debugPrint('Error bulk replying: $e');
      return false;
    }
  }

  /// Mark ticket as read.
  /// When an admin reads a 'new' ticket, status transitions to 'open'
  /// so the "New" badge disappears until admin explicitly sets a status.
  Future<void> markTicketRead(String ticketId, {required bool isAdmin}) async {
    try {
      if (isAdmin) {
        await _supabase.from('support_tickets').update({
          'unread_by_admin': false,
        }).eq('id', ticketId);

        // Auto-transition 'new' → 'open' when admin views the ticket
        await _supabase.from('support_tickets').update({
          'status': 'open',
        }).eq('id', ticketId).eq('status', 'new');
      } else {
        await _supabase.from('support_tickets').update({
          'unread_by_user': false,
        }).eq('id', ticketId);
      }
    } catch (e) {
      debugPrint('Error marking ticket read: $e');
    }
  }

  /// Mark all messages from the other party as read (blue ticks)
  Future<void> markMessagesRead(
    String ticketId, {
    required bool isAdmin,
  }) async {
    try {
      await _supabase
          .from('support_messages')
          .update({'read_at': DateTime.now().toIso8601String()})
          .eq('ticket_id', ticketId)
          .eq('is_admin', !isAdmin)
          .isFilter('read_at', null);
    } catch (e) {
      debugPrint('Error marking messages read: $e');
    }
  }

  String _statusLabel(String status) {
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

  /// Delete tickets from the database permanently
  Future<bool> deleteTickets(List<String> ticketIds) async {
    if (ticketIds.isEmpty) return true;
    try {
      await _supabase
          .from('support_messages')
          .delete()
          .inFilter('ticket_id', ticketIds);
      await _supabase
          .from('support_tickets')
          .delete()
          .inFilter('id', ticketIds);
      return true;
    } catch (e) {
      debugPrint('Error deleting tickets: $e');
      return false;
    }
  }

  /// Hide tickets locally (only from this user's view) — legacy fallback
  Future<void> hideTickets(
    List<String> ticketIds, {
    required bool isAdmin,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final key = isAdmin ? 'hidden_tickets_admin' : 'hidden_tickets_user';
    final existing = prefs.getStringList(key) ?? [];
    final updated = {...existing, ...ticketIds}.toList();
    await prefs.setStringList(key, updated);
  }

  /// Get hidden ticket IDs for this role
  Future<Set<String>> getHiddenTicketIds({required bool isAdmin}) async {
    final prefs = await SharedPreferences.getInstance();
    final key = isAdmin ? 'hidden_tickets_admin' : 'hidden_tickets_user';
    return (prefs.getStringList(key) ?? []).toSet();
  }
}

// ─── Providers ────────────────────────────────────────────────────────────

final supportServiceProvider =
    Provider<SupportService>((_) => SupportService.instance);

/// Bump this counter after any manual ban/unban to refresh all ban streams immediately.
final banRefreshTickProvider = StateProvider<int>((ref) => 0);

/// Hidden ticket IDs provider (triggers re-filter when updated)
final hiddenUserTicketIdsProvider = StateProvider<Set<String>>((ref) => {});
final hiddenAdminTicketIdsProvider = StateProvider<Set<String>>((ref) => {});

/// Initialize hidden ticket IDs from SharedPreferences
Future<void> loadHiddenTicketIds(WidgetRef ref, {required bool isAdmin}) async {
  final service = ref.read(supportServiceProvider);
  final hiddenIds = await service.getHiddenTicketIds(isAdmin: isAdmin);
  if (isAdmin) {
    ref.read(hiddenAdminTicketIdsProvider.notifier).state = hiddenIds;
  } else {
    ref.read(hiddenUserTicketIdsProvider.notifier).state = hiddenIds;
  }
}

/// Real-time list of all banned/blocked users (admin only).
/// Uses `support_banned_users` table when available, seamlessly falling back to
/// `app_config` real-time updates if the SQL migration hasn't been applied yet.
final bannedUsersProvider = StreamProvider<List<SupportBan>>((ref) async* {
  final isAdmin = await ref.watch(isAdminProvider.future);
  ref.watch(banRefreshTickProvider);
  if (!isAdmin) {
    yield [];
    return;
  }
  await supabaseReady.future;
  final client = safeSupabaseClient;
  if (client == null) {
    yield [];
    return;
  }

  // Immediate initial fetch so UI renders without waiting on realtime handshake
  final initial = await SupportService.instance.fetchBannedUsers();
  yield initial;

  try {
    await for (final rows in client
        .from(_banTable)
        .stream(primaryKey: ['user_id'])
        .order('banned_at', ascending: false)) {
      final rawList = List<Map<String, dynamic>>.from(rows);
      final userIds = rawList
          .map((r) => r['user_id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();
      final profiles = await SupportService.instance._fetchProfileMap(userIds);
      yield rawList.map((r) {
        final copy = Map<String, dynamic>.from(r);
        final uid = copy['user_id']?.toString() ?? '';
        if (profiles[uid] != null) {
          copy['profiles'] = profiles[uid];
        }
        return SupportBan.fromJson(copy);
      }).toList();
    }
  } catch (e) {
    debugPrint('support_banned_users stream fallback to app_config: $e');
    try {
      await for (final rows in client
          .from('app_config')
          .stream(primaryKey: ['key'])
          .eq('key', _banConfigKey)) {
        if (rows.isEmpty) {
          yield [];
        } else {
          final val = rows.first['value'];
          if (val is Map) {
            yield await SupportService.instance._parseBanMapWithProfiles(
              Map<String, dynamic>.from(val),
            );
          } else {
            yield [];
          }
        }
      }
    } catch (_) {
      // Keep initial yielded value
    }
  }
});

/// Fast lookup set of all banned user IDs for admin screens.
final bannedUserIdsProvider = Provider<Set<String>>((ref) {
  final bans = ref.watch(bannedUsersProvider).valueOrNull ?? const [];
  return {for (final b in bans) b.userId};
});

/// Look up a specific user's ban record from the admin ban stream.
final ticketOwnerBanProvider = Provider.family<SupportBan?, String>((ref, userId) {
  if (userId.isEmpty) return null;
  final bans = ref.watch(bannedUsersProvider).valueOrNull ?? const [];
  for (final b in bans) {
    if (b.userId == userId) return b;
  }
  return null;
});

/// Real-time ban status for the currently signed-in non-admin user.
/// Locks/unlocks the user's chat composer immediately when an admin toggles their ban.
final currentUserBanProvider = StreamProvider<SupportBan?>((ref) async* {
  final authUser = ref.watch(authStateProvider).valueOrNull;
  final isAdmin = await ref.watch(isAdminProvider.future);
  ref.watch(banRefreshTickProvider);

  await supabaseReady.future;
  final user = authUser ?? safeSupabaseClient?.auth.currentUser;
  if (user == null || isAdmin) {
    yield null;
    return;
  }
  final client = safeSupabaseClient;
  if (client == null) {
    yield null;
    return;
  }

  // Immediate check
  yield await SupportService.instance.getUserBan(user.id);

  try {
    await for (final rows in client
        .from(_banTable)
        .stream(primaryKey: ['user_id'])
        .eq('user_id', user.id)) {
      if (rows.isEmpty) {
        yield null;
      } else {
        yield SupportBan.fromJson(Map<String, dynamic>.from(rows.first));
      }
    }
  } catch (e) {
    debugPrint('currentUserBanProvider stream fallback to app_config: $e');
    try {
      await for (final rows in client
          .from('app_config')
          .stream(primaryKey: ['key'])
          .eq('key', _banConfigKey)) {
        if (rows.isEmpty) {
          yield null;
        } else {
          final val = rows.first['value'];
          if (val is Map && val[user.id] is Map) {
            final json = Map<String, dynamic>.from(val[user.id] as Map);
            json['user_id'] = json['user_id'] ?? user.id;
            yield SupportBan.fromJson(json);
          } else {
            yield null;
          }
        }
      }
    } catch (_) {}
  }
});

/// Stream of current user's tickets (real-time) with hidden filter
final userTicketsProvider = StreamProvider<List<SupportTicket>>((ref) async* {
  final authUser = ref.watch(authStateProvider).valueOrNull;
  await supabaseReady.future;
  final user = authUser ?? safeSupabaseClient?.auth.currentUser;
  if (user == null) {
    yield [];
    return;
  }
  final hiddenIds = ref.watch(hiddenUserTicketIdsProvider);
  final client = safeSupabaseClient;
  if (client == null) {
    yield [];
    return;
  }

  yield* client
      .from('support_tickets')
      .stream(primaryKey: ['id'])
      .eq('user_id', user.id)
      .order('last_message_at', ascending: false)
      .map((data) => data
          .map((e) => SupportTicket.fromJson(e))
          .where((t) => !hiddenIds.contains(t.id))
          .toList());
});

/// Stream of ALL tickets for admin (real-time) — with profile join and hidden filter
final allTicketsProvider = StreamProvider<List<SupportTicket>>((ref) async* {
  final isAdmin = await ref.watch(isAdminProvider.future);
  if (!isAdmin) {
    yield [];
    return;
  }
  final hiddenIds = ref.watch(hiddenAdminTicketIdsProvider);
  await supabaseReady.future;
  final client = safeSupabaseClient;
  if (client == null) {
    yield [];
    return;
  }

  yield* client
      .from('support_tickets')
      .stream(primaryKey: ['id'])
      .order('last_message_at', ascending: false)
      .asyncMap((tickets) async {
        final userIds = tickets
            .map((t) => t['user_id']?.toString() ?? '')
            .where((id) => id.isNotEmpty)
            .toSet()
            .toList();
        if (userIds.isEmpty) return <SupportTicket>[];

        try {
          final profiles = await client
              .from('profiles')
              .select('id, username, avatar_url, email')
              .inFilter('id', userIds);

          final profileMap = <String, Map<String, dynamic>>{};
          for (final p in profiles) {
            final pid = p['id']?.toString();
            if (pid != null) profileMap[pid] = p;
          }

          return tickets
              .map((t) {
                final copy = Map<String, dynamic>.from(t);
                final userId = copy['user_id']?.toString() ?? '';
                final profile = profileMap[userId];
                if (profile != null) {
                  copy['profiles'] = profile;
                }
                return SupportTicket.fromJson(copy);
              })
              .where((t) => !hiddenIds.contains(t.id))
              .toList();
        } catch (e) {
          return tickets
              .map((t) => SupportTicket.fromJson(Map<String, dynamic>.from(t)))
              .where((t) => !hiddenIds.contains(t.id))
              .toList();
        }
      });
});

/// Stream of messages for a specific ticket (real-time)
final ticketMessagesProvider =
    StreamProvider.family<List<SupportMessage>, String>((ref, ticketId) async* {
  await supabaseReady.future;
  final client = safeSupabaseClient;
  if (client == null) {
    yield [];
    return;
  }
  yield* client
      .from('support_messages')
      .stream(primaryKey: ['id'])
      .eq('ticket_id', ticketId)
      .order('created_at', ascending: true)
      .map((data) => data.map((e) => SupportMessage.fromJson(e)).toList());
});

/// Count of unread tickets for admin
final adminUnreadCountProvider = Provider<int>((ref) {
  final ticketsAsync = ref.watch(allTicketsProvider);
  return ticketsAsync.whenOrNull(
        data: (tickets) => tickets.where((t) => t.unreadByAdmin).length,
      ) ??
      0;
});

/// Count of unread tickets for user
final userUnreadCountProvider = Provider<int>((ref) {
  final ticketsAsync = ref.watch(userTicketsProvider);
  return ticketsAsync.whenOrNull(
        data: (tickets) => tickets.where((t) => t.unreadByUser).length,
      ) ??
      0;
});
