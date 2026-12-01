import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../../domain/models/local_notification.dart';

/// Local notification storage using SharedPreferences.
/// Reloads across isolates and serializes mutations to prevent lost updates.
class NotificationStorage {
  static const String _key = 'local_notifications';
  static const String _clearedAtKey = 'cleared_notifications_at_ms';
  static final NotificationStorage instance = NotificationStorage._();
  NotificationStorage._();

  Future<void> _writeChain = Future<void>.value();

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _writeChain = _writeChain.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<DateTime?> getClearedAt() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final ms = prefs.getInt(_clearedAtKey);
      if (ms != null && ms > 0) {
        return DateTime.fromMillisecondsSinceEpoch(ms);
      }
    } catch (_) {}
    return null;
  }

  /// Load all notifications from local storage (cross-isolate safe)
  Future<List<LocalNotification>> loadNotifications({bool reload = true}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (reload) {
        await prefs.reload();
      }
      final jsonStr = prefs.getString(_key);
      if (jsonStr == null || jsonStr.isEmpty) return [];

      final decoded = json.decode(jsonStr);
      if (decoded is! List) return [];

      final parsed = <LocalNotification>[];
      for (final entry in decoded) {
        if (entry is Map) {
          try {
            parsed.add(
              LocalNotification.fromJson(Map<String, dynamic>.from(entry)),
            );
          } catch (_) {}
        }
      }
      parsed.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return parsed;
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveRaw(List<LocalNotification> notifications) async {
    final prefs = await SharedPreferences.getInstance();
    final jsonStr = json.encode(notifications.map((n) => n.toJson()).toList());
    await prefs.setString(_key, jsonStr);
  }

  /// Save the full list of notifications
  Future<void> saveNotifications(List<LocalNotification> notifications) {
    return _synchronized(() => _saveRaw(notifications));
  }

  /// Replace all notifications with fresh data from Supabase
  Future<void> replaceAll(List<LocalNotification> notifications) {
    return _synchronized(() async {
      final capped = notifications.length > 100
          ? notifications.sublist(0, 100)
          : notifications;
      await _saveRaw(capped);
    });
  }

  /// Add a new notification (prepends to list, marks as unread)
  Future<void> addNotification(LocalNotification notification) {
    return _synchronized(() async {
      final existing = await loadNotifications(reload: true);
      if (existing.any((n) => n.id == notification.id)) return;
      existing.insert(0, notification);
      if (existing.length > 100) {
        existing.removeRange(100, existing.length);
      }
      await _saveRaw(existing);
    });
  }

  /// Mark a specific notification as read
  Future<void> markAsRead(String id) {
    return _synchronized(() async {
      final notifications = await loadNotifications(reload: false);
      final updated = notifications.map((n) {
        if (n.id == id) return n.copyWith(isRead: true);
        return n;
      }).toList();
      await _saveRaw(updated);
    });
  }

  /// Mark all notifications as read
  Future<void> markAllAsRead() {
    return _synchronized(() async {
      final notifications = await loadNotifications(reload: false);
      final updated =
          notifications.map((n) => n.copyWith(isRead: true)).toList();
      await _saveRaw(updated);
    });
  }

  /// Clear all notifications and record cutoff so remote sync doesn't resurrect old items
  Future<void> clearAll() {
    return _synchronized(() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key);
      await prefs.setInt(_clearedAtKey, DateTime.now().millisecondsSinceEpoch);
    });
  }

  /// Get count of unread notifications
  Future<int> getUnreadCount() async {
    final notifications = await loadNotifications();
    return notifications.where((n) => !n.isRead).length;
  }
}
