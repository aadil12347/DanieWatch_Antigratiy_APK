import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../../domain/models/entry.dart';

/// App-private Watchlist Backup Manager.
///
/// Persists timestamped backups inside app-private support & external directories
/// (never spamming public user-visible folders) and restores the newest valid snapshot.
class WatchlistBackupManager {
  WatchlistBackupManager._();
  static final WatchlistBackupManager instance = WatchlistBackupManager._();

  static const String _backupFileName = 'daniewatch_watchlist_backup.json';
  static const String _prefBackupKey = 'permanent_watchlist_backup_v1';

  Future<List<Directory>> _getWriteDirectories() async {
    final dirs = <Directory>[];
    final seen = <String>{};

    void addDir(Directory? dir) {
      if (dir == null || seen.contains(dir.path)) return;
      seen.add(dir.path);
      dirs.add(dir);
    }

    try {
      addDir(await getApplicationSupportDirectory());
    } catch (_) {}
    try {
      addDir(await getApplicationDocumentsDirectory());
    } catch (_) {}
    if (!kIsWeb && Platform.isAndroid) {
      try {
        addDir(await getExternalStorageDirectory());
      } catch (_) {}
    }
    return dirs;
  }

  /// Saves the current watchlist atomically with a monotonic timestamp.
  Future<void> saveBackup(List<WatchlistItem> items) async {
    try {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final payload = jsonEncode({
        'updatedAt': nowMs,
        'items': items.map((i) => i.toJson()).toList(),
      });

      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_prefBackupKey, payload);
      } catch (e) {
        debugPrint('[WatchlistBackup] ⚠️ Prefs backup warning: $e');
      }

      final dirs = await _getWriteDirectories();
      int successCount = 0;
      for (final dir in dirs) {
        try {
          if (!await dir.exists()) {
            await dir.create(recursive: true);
          }
          final targetPath = '${dir.path}/$_backupFileName';
          final tmpFile = File('$targetPath.tmp');
          await tmpFile.writeAsString(payload, flush: true);
          await tmpFile.rename(targetPath);
          successCount++;
        } catch (_) {}
      }

      debugPrint(
        '[WatchlistBackup] 💾 Saved backup of ${items.length} items to $successCount app-private location(s)',
      );
    } catch (e) {
      debugPrint('[WatchlistBackup] ⚠️ Error saving watchlist backup: $e');
    }
  }

  (int timestampMs, List<WatchlistItem> items)? _decodeSnapshot(
    String raw, {
    int fallbackTimestampMs = 0,
  }) {
    if (raw.trim().isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic> && decoded['items'] is List) {
      final ts = (decoded['updatedAt'] as num?)?.toInt() ?? fallbackTimestampMs;
      final list = (decoded['items'] as List)
          .whereType<Map>()
          .map((m) => WatchlistItem.fromJson(Map<String, dynamic>.from(m)))
          .toList();
      return (ts, list);
    }
    if (decoded is List) {
      final list = decoded
          .whereType<Map>()
          .map((m) => WatchlistItem.fromJson(Map<String, dynamic>.from(m)))
          .toList();
      return (fallbackTimestampMs, list);
    }
    return null;
  }

  /// Loads watchlist items from the newest valid snapshot across files and SharedPreferences.
  Future<List<WatchlistItem>> loadBackup() async {
    int bestTs = -1;
    List<WatchlistItem>? bestItems;

    final dirs = await _getWriteDirectories();
    for (final dir in dirs) {
      try {
        final file = File('${dir.path}/$_backupFileName');
        if (!await file.exists()) continue;
        final stat = await file.stat();
        final content = await file.readAsString();
        final parsed = _decodeSnapshot(
          content,
          fallbackTimestampMs: stat.modified.millisecondsSinceEpoch,
        );
        if (parsed != null &&
            parsed.$2.isNotEmpty &&
            parsed.$1 >= bestTs) {
          bestTs = parsed.$1;
          bestItems = parsed.$2;
        }
      } catch (_) {}
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final content = prefs.getString(_prefBackupKey);
      if (content != null && content.trim().isNotEmpty) {
        final parsed = _decodeSnapshot(content, fallbackTimestampMs: 0);
        if (parsed != null &&
            parsed.$2.isNotEmpty &&
            parsed.$1 >= bestTs) {
          bestTs = parsed.$1;
          bestItems = parsed.$2;
        }
      }
    } catch (e) {
      debugPrint('[WatchlistBackup] ⚠️ Error reading prefs backup: $e');
    }

    return bestItems ?? [];
  }

  /// Restores items from the newest device backup into SQLite.
  Future<List<WatchlistItem>> restoreToDatabase(Database db) async {
    try {
      final backupItems = await loadBackup();
      if (backupItems.isEmpty) return [];

      await db.transaction((txn) async {
        for (final item in backupItems) {
          await txn.insert(
            'watchlist',
            {
              'tmdb_id': item.tmdbId,
              'media_type': item.mediaType,
              'title': item.title,
              'poster_path': item.posterPath,
              'release_date': item.releaseDate,
              'vote_average': item.voteAverage,
              'added_at':
                  (item.addedAt ?? DateTime.now()).millisecondsSinceEpoch,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      });

      return backupItems;
    } catch (e) {
      debugPrint('[WatchlistBackup] ⚠️ Error restoring to database: $e');
      return [];
    }
  }
}
