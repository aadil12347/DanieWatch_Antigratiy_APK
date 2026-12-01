import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/services/notification_service.dart';
import '../../data/local/notification_storage.dart';
import '../../domain/models/local_notification.dart';
import '../../main.dart' show supabaseReady;

/// Manages local notification inbox state with Supabase sync + real-time updates.
class NotificationInboxNotifier extends StateNotifier<List<LocalNotification>> {
  RealtimeChannel? _realtimeChannel;
  StreamSubscription<LocalNotification>? _foregroundSubscription;

  NotificationInboxNotifier() : super([]) {
    _initialize();
  }

  Future<void> _initialize() async {
    await loadNotifications();

    _foregroundSubscription = NotificationService
        .instance.foregroundNotificationStream
        .listen(_addNotificationLocally);

    try {
      await supabaseReady.future;
      if (!mounted) return;
      await syncFromSupabase();
      if (!mounted) return;
      _startRealtimeSubscription();
    } catch (_) {}
  }

  /// Load notifications from local storage (instant)
  Future<void> loadNotifications() async {
    final notifications =
        await NotificationStorage.instance.loadNotifications();
    if (mounted) {
      state = notifications;
    }
  }

  /// Sync from Supabase — fetches last 7 days (after any local Clear All cutoff)
  Future<void> syncFromSupabase() async {
    try {
      final supabase = Supabase.instance.client;
      final sevenDaysAgo = DateTime.now().subtract(const Duration(days: 7));
      final clearedAt = await NotificationStorage.instance.getClearedAt();
      final cutoff =
          (clearedAt != null && clearedAt.isAfter(sevenDaysAgo))
              ? clearedAt
              : sevenDaysAgo;

      final data = await supabase
          .from('notifications')
          .select()
          .gt('created_at', cutoff.toUtc().toIso8601String())
          .order('created_at', ascending: false)
          .limit(100);

      if (data.isEmpty) {
        if (clearedAt != null && mounted) {
          state = [];
        }
        return;
      }

      final freshNotifications = <LocalNotification>[];
      for (final row in data) {
        try {
          final notification = LocalNotification(
            id: (row['id'] ?? '').toString(),
            type: (row['type'] ?? 'admin_message').toString(),
            title: (row['title'] ?? '').toString(),
            body: (row['body'] ?? '').toString(),
            data: (row['data'] is Map)
                ? Map<String, dynamic>.from(row['data'])
                : {},
            createdAt:
                DateTime.tryParse((row['created_at'] ?? '').toString()) ??
                    DateTime.now(),
            isRead: false,
          );
          if (notification.id.isNotEmpty) {
            freshNotifications.add(notification);
          }
        } catch (e) {
          debugPrint('⚠️ Failed to parse notification row: $e');
        }
      }

      if (freshNotifications.isEmpty && state.isNotEmpty) {
        return;
      }

      // Preserve read state + any local-only FCM notifications newer than cutoff
      final existingReadIds = <String>{
        for (final n in state)
          if (n.isRead) n.id,
      };

      final mergedById = <String, LocalNotification>{};
      for (final n in freshNotifications) {
        mergedById[n.id] = existingReadIds.contains(n.id)
            ? n.copyWith(isRead: true)
            : n;
      }
      for (final local in state) {
        if (local.createdAt.isAfter(cutoff) &&
            !mergedById.containsKey(local.id)) {
          final dupByContent = local.tmdbId != null &&
              mergedById.values.any((m) =>
                  m.tmdbId == local.tmdbId &&
                  m.type == local.type &&
                  m.title == local.title &&
                  m.createdAt.difference(local.createdAt).inMinutes.abs() < 5);
          if (!dupByContent) {
            mergedById[local.id] = local;
          }
        }
      }

      final mergedList = mergedById.values.toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

      final deduped = <LocalNotification>[];
      final seenLatestKeys = <String>{};
      for (final n in mergedList) {
        if (n.type == 'newly_added' && n.tmdbId != null) {
          final key = '${n.tmdbId}_${n.title}_${n.type}';
          if (seenLatestKeys.contains(key)) continue;
          seenLatestKeys.add(key);
        }
        deduped.add(n);
      }

      await NotificationStorage.instance.replaceAll(deduped);
      if (mounted) {
        state = deduped;
      }
      debugPrint('✅ Synced ${deduped.length} notifications from Supabase');
    } catch (e) {
      debugPrint('⚠️ Supabase notification sync failed (keeping cache): $e');
    }
  }

  void _startRealtimeSubscription() {
    try {
      final supabase = Supabase.instance.client;
      if (_realtimeChannel != null) {
        supabase.removeChannel(_realtimeChannel!);
        _realtimeChannel = null;
      }
      final channel = supabase.channel('notifications_realtime');
      _realtimeChannel = channel;

      channel
          .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: 'notifications',
            callback: (payload) {
              if (!mounted) return;
              final row = payload.newRecord;
              if (row.isEmpty) return;

              try {
                final notification = LocalNotification(
                  id: (row['id'] ?? '').toString(),
                  type: (row['type'] ?? 'admin_message').toString(),
                  title: (row['title'] ?? '').toString(),
                  body: (row['body'] ?? '').toString(),
                  data: (row['data'] is Map)
                      ? Map<String, dynamic>.from(row['data'])
                      : {},
                  createdAt: DateTime.tryParse(
                          (row['created_at'] ?? '').toString()) ??
                      DateTime.now(),
                  isRead: false,
                );
                if (notification.id.isNotEmpty) {
                  _addNotificationLocally(notification);
                }
              } catch (e) {
                debugPrint('⚠️ Failed to parse real-time notification: $e');
              }
            },
          )
          .subscribe();
    } catch (e) {
      debugPrint('⚠️ Real-time subscription failed: $e');
    }
  }

  Future<void> _addNotificationLocally(LocalNotification notification) async {
    if (!mounted) return;
    if (state.any((n) => n.id == notification.id)) return;

    final tmdbId = notification.tmdbId;
    if (tmdbId != null) {
      final isDuplicate = state.any((n) =>
          n.tmdbId == tmdbId &&
          n.type == notification.type &&
          n.title == notification.title &&
          n.createdAt.difference(notification.createdAt).inMinutes.abs() < 5);
      if (isDuplicate) return;
    }

    await NotificationStorage.instance.addNotification(notification);
    if (mounted && !state.any((n) => n.id == notification.id)) {
      state = [notification, ...state];
    }
  }

  Future<void> addNotification(LocalNotification notification) async {
    await _addNotificationLocally(notification);
  }

  Future<void> markAsRead(String id) async {
    await NotificationStorage.instance.markAsRead(id);
    if (!mounted) return;
    state = state.map((n) {
      if (n.id == id) return n.copyWith(isRead: true);
      return n;
    }).toList();
  }

  Future<void> markAllAsRead() async {
    await NotificationStorage.instance.markAllAsRead();
    if (!mounted) return;
    state = state.map((n) => n.copyWith(isRead: true)).toList();
  }

  Future<void> clearAll() async {
    await NotificationStorage.instance.clearAll();
    if (!mounted) return;
    state = [];
  }

  @override
  void dispose() {
    _foregroundSubscription?.cancel();
    if (_realtimeChannel != null) {
      try {
        Supabase.instance.client.removeChannel(_realtimeChannel!);
      } catch (_) {}
      _realtimeChannel = null;
    }
    super.dispose();
  }
}

final notificationInboxProvider =
    StateNotifierProvider<NotificationInboxNotifier, List<LocalNotification>>(
  (ref) => NotificationInboxNotifier(),
);

final unreadCountProvider = Provider<int>((ref) {
  final notifications = ref.watch(notificationInboxProvider);
  return notifications.where((n) => !n.isRead).length;
});
