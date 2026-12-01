import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../data/local/database.dart';
import '../../data/local/watchlist_backup_manager.dart';
import '../../domain/models/entry.dart';
import '../../domain/models/manifest_item.dart';
import '../../data/clients/tmdb_client.dart';
import '../../services/extraction/movie_site_scraper_service.dart';
import 'auth_provider.dart';

/// Watchlist provider — SQLite local sandbox with zero-load Supabase user_metadata cloud sync.
///
/// Ensures the user's watchlist is:
/// 1. Instant and responsive locally (SQLite sandbox)
/// 2. Permanently synced to the user's cloud account (via Supabase auth user_metadata, 0 DB tables)
/// 3. Automatically recovered upon login after "Clear Data", app uninstall/reinstall, or switching phones.
class WatchlistNotifier extends AsyncNotifier<List<WatchlistItem>> {
  static const String _deletedTombstonesKey = 'daniewatch_deleted_watchlist_keys';
  static const int _maxCloudMetadataItems = 250;

  Timer? _cloudDebounceTimer;
  bool _isDisposed = false;

  @override
  Future<List<WatchlistItem>> build() async {
    _isDisposed = false;
    ref.onDispose(() {
      _isDisposed = true;
      _cloudDebounceTimer?.cancel();
    });

    // Ensure SQLite database is fully initialized before loading
    await AppDatabase.instance.ensureInitialized();

    // Listen to auth state so when the user logs in or out, watchlist refreshes!
    ref.listen(authStateProvider, (prev, next) {
      if (prev?.valueOrNull?.id != next.valueOrNull?.id) {
        Future.microtask(() => ref.invalidateSelf());
      }
    });

    return _loadWatchlist();
  }

  Future<List<WatchlistItem>> _queryWatchlist(Database db) async {
    final rows = await db.query('watchlist', orderBy: 'added_at DESC');
    return rows
        .map((r) => WatchlistItem(
              tmdbId: r['tmdb_id'] as int,
              mediaType: r['media_type'] as String,
              title: r['title'] as String,
              posterPath: r['poster_path'] as String?,
              releaseDate: r['release_date'] as String?,
              voteAverage: (r['vote_average'] as num?)?.toDouble() ?? 0.0,
              addedAt:
                  DateTime.fromMillisecondsSinceEpoch(r['added_at'] as int),
            ))
        .toList();
  }

  Future<List<WatchlistItem>> _loadWatchlist() async {
    final db = await AppDatabase.instance.database;
    List<WatchlistItem> items = await _queryWatchlist(db);

    // Check if user is logged in to sync with cloud user_metadata
    final user = safeSupabaseClient?.auth.currentUser;
    if (user != null) {
      items = await _syncWithCloud(db, user, items);
    } else if (items.isEmpty) {
      // Guest fallback: restore from device backup
      final restored = await WatchlistBackupManager.instance.restoreToDatabase(db);
      if (restored.isNotEmpty) {
        items = restored;
      }
    } else {
      // In the background, keep permanent device backup fresh
      unawaited(WatchlistBackupManager.instance.saveBackup(items));
    }

    // Auto-enrich any items that have missing releaseDate from TMDB
    _enrichMissingDates(db, items);

    return items;
  }

  Future<Set<String>> _loadDeletedTombstones() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_deletedTombstonesKey);
      return list != null ? list.toSet() : <String>{};
    } catch (_) {
      return <String>{};
    }
  }

  Future<void> _saveDeletedTombstones(Set<String> tombstones) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Cap tombstone set at 500 entries
      final list = tombstones.length > 500
          ? tombstones.skip(tombstones.length - 500).toList()
          : tombstones.toList();
      await prefs.setStringList(_deletedTombstonesKey, list);
    } catch (_) {}
  }

  /// Automatically fetch and backfill missing release dates for previously saved items
  void _enrichMissingDates(Database db, List<WatchlistItem> items) {
    final missing = items
        .where((i) =>
            i.releaseDate == null ||
            i.releaseDate!.isEmpty ||
            i.releaseDate == 'N/A')
        .toList();
    if (missing.isEmpty) return;

    Future.microtask(() async {
      bool hasUpdates = false;
      for (final item in missing) {
        if (_isDisposed) return;
        try {
          String? date;

          // 1. Check if scraper has cached this item
          final cached =
              MovieSiteScraperService.instance.itemMap[item.tmdbId.toString()];
          if (cached != null) {
            final yr = cached.displayYear ?? cached.releaseYear;
            if (yr != null && yr > 0) {
              date = cached.releaseDate ?? '$yr';
            }
          }

          // 2. Check resolved TMDB ID (if item was mapped to a real TMDB ID)
          final resolvedId =
              MovieSiteScraperService.instance.getResolvedTmdbId(item.tmdbId);
          if ((date == null || date.isEmpty) &&
              ManifestItem.isRealTmdbId(resolvedId)) {
            try {
              if (item.mediaType == 'tv') {
                final details = await TmdbClient.instance.getTvDetails(resolvedId);
                date = details?['first_air_date'] as String?;
              } else {
                final details =
                    await TmdbClient.instance.getMovieDetails(resolvedId);
                date = details?['release_date'] as String?;
              }
            } catch (_) {}
          }

          // 3. Search TMDB Multi by clean title
          if (date == null || date.isEmpty) {
            try {
              final pure = MovieSiteScraperService.extractPureTitle(item.title);
              final searchResults = await TmdbClient.instance
                  .searchMulti(pure.isNotEmpty ? pure : item.title);
              if (searchResults.isNotEmpty) {
                final first = searchResults.first;
                date =
                    (first['release_date'] ?? first['first_air_date'])?.toString();
              }
            } catch (_) {}
          }

          // 4. Scraper fallback search on Vegamovies & Rogmovies
          if (date == null || date.isEmpty) {
            try {
              final pure = MovieSiteScraperService.extractPureTitle(item.title);
              final siteResults = await MovieSiteScraperService.instance
                  .searchBothSites(pure.isNotEmpty ? pure : item.title);
              if (siteResults.isNotEmpty) {
                final first = siteResults.first;
                final yr = first.displayYear ?? first.releaseYear;
                if (yr != null && yr > 0) {
                  date = '$yr';
                }
              }
            } catch (_) {}
          }

          // 5. Title regex fallback
          if (date == null || date.isEmpty) {
            final m = RegExp(r'\b(19\d\d|20\d\d)\b').firstMatch(item.title);
            if (m != null) {
              date = m.group(1);
            }
          }

          if (_isDisposed) return;
          if (date != null && date.isNotEmpty) {
            final count = await db.update(
              'watchlist',
              {'release_date': date},
              where: 'tmdb_id = ? AND media_type = ?',
              whereArgs: [item.tmdbId, item.mediaType],
            );
            if (count > 0) {
              hasUpdates = true;
            }
          }
        } catch (e) {
          debugPrint('[Watchlist] Enrich error for ${item.title}: $e');
        }
      }

      if (hasUpdates && !_isDisposed) {
        final updated = await _queryWatchlist(db);
        if (_isDisposed) return;
        state = AsyncValue.data(updated);
        _uploadToUserMetadata(updated);
        unawaited(WatchlistBackupManager.instance.saveBackup(updated));
        debugPrint(
            '[Watchlist] 📅 Enriched missing release dates for ${missing.length} items');
      }
    });
  }

  /// Two-way sync with Supabase Auth user_metadata (Zero DB tables, Zero server load)
  Future<List<WatchlistItem>> _syncWithCloud(
      Database db, User user, List<WatchlistItem> localItems) async {
    try {
      final tombstones = await _loadDeletedTombstones();
      final dynamic cloudRaw = user.userMetadata?['watchlist'];
      final List<WatchlistItem> cloudItems = [];

      if (cloudRaw is List) {
        for (final entry in cloudRaw) {
          if (entry is Map) {
            cloudItems.add(
              WatchlistItem.fromJson(Map<String, dynamic>.from(entry)),
            );
          }
        }
      }

      // Merge cloud items and local items (keyed by tmdbId + mediaType)
      final Map<String, WatchlistItem> mergedMap = {};
      bool skippedTombstonedCloudItem = false;

      // 1. Add cloud items unless explicitly deleted locally (tombstoned)
      for (final item in cloudItems) {
        final key = '${item.tmdbId}_${item.mediaType}';
        if (tombstones.contains(key)) {
          skippedTombstonedCloudItem = true;
          continue;
        }
        mergedMap[key] = item;
      }

      // 2. Add local items (local takes priority if present)
      bool hasNewLocalItems = false;
      for (final item in localItems) {
        final key = '${item.tmdbId}_${item.mediaType}';
        if (!mergedMap.containsKey(key)) {
          hasNewLocalItems = true;
        }
        mergedMap[key] = item;
      }

      final mergedList = mergedMap.values.toList()
        ..sort((a, b) => (b.addedAt ?? DateTime(2000))
            .compareTo(a.addedAt ?? DateTime(2000)));

      // If cloud had non-tombstoned items that were missing in local SQLite, populate SQLite
      if (mergedList.length > localItems.length) {
        await db.transaction((txn) async {
          for (final item in mergedList) {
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
      }

      // Sync cleaned/merged list up to user_metadata when needed
      if (hasNewLocalItems ||
          skippedTombstonedCloudItem ||
          (cloudItems.length != mergedList.length)) {
        _uploadToUserMetadata(mergedList);
      }

      unawaited(WatchlistBackupManager.instance.saveBackup(mergedList));
      debugPrint(
          '[Watchlist] ✅ Cloud sync complete: ${mergedList.length} items (Cloud had ${cloudItems.length}, Local had ${localItems.length})');
      return mergedList;
    } catch (e) {
      debugPrint('[Watchlist] ⚠️ Cloud sync warning: $e');
      return localItems;
    }
  }

  /// Debounced background upload to Supabase user_metadata (Zero DB tables, Zero Postgres rows)
  void _uploadToUserMetadata(List<WatchlistItem> items) {
    _cloudDebounceTimer?.cancel();
    _cloudDebounceTimer = Timer(const Duration(milliseconds: 1000), () async {
      if (_isDisposed) return;
      final user = safeSupabaseClient?.auth.currentUser;
      if (user == null) return;

      try {
        // Cap JWT metadata size so HTTP Authorization header limits are never exceeded
        final capped = items.take(_maxCloudMetadataItems);
        final compactList = capped.map((i) => i.toCompactJson()).toList();
        await safeSupabaseClient!.auth.updateUser(
          UserAttributes(data: {'watchlist': compactList}),
        );
        debugPrint(
            '[Watchlist] ☁️ Backed up ${compactList.length} titles to Supabase user_metadata (0 DB load)');
      } catch (e) {
        debugPrint('[Watchlist] ⚠️ Failed to update user_metadata: $e');
      }
    });
  }

  Future<void> toggle({
    required int tmdbId,
    required String mediaType,
    required String title,
    String? posterPath,
    String? releaseDate,
    double voteAverage = 0.0,
  }) async {
    final db = await AppDatabase.instance.database;
    final key = '${tmdbId}_$mediaType';
    final tombstones = await _loadDeletedTombstones();

    final existing = await db.query(
      'watchlist',
      where: 'tmdb_id = ? AND media_type = ?',
      whereArgs: [tmdbId, mediaType],
    );

    if (existing.isNotEmpty) {
      await db.delete(
        'watchlist',
        where: 'tmdb_id = ? AND media_type = ?',
        whereArgs: [tmdbId, mediaType],
      );
      tombstones.add(key);
      await _saveDeletedTombstones(tombstones);
    } else {
      await db.insert(
        'watchlist',
        {
          'tmdb_id': tmdbId,
          'media_type': mediaType,
          'title': title,
          'poster_path': posterPath,
          'release_date': releaseDate,
          'vote_average': voteAverage,
          'added_at': DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      if (tombstones.remove(key)) {
        await _saveDeletedTombstones(tombstones);
      }
    }

    final updatedItems = await _queryWatchlist(db);
    state = AsyncValue.data(updatedItems);

    // 1. Keep local device backup updated
    unawaited(WatchlistBackupManager.instance.saveBackup(updatedItems));

    // 2. Keep Supabase user_metadata cloud backup updated
    _uploadToUserMetadata(updatedItems);
  }

  bool isInWatchlist(int tmdbId, String mediaType) {
    final items = state.valueOrNull ?? [];
    return items.any((i) => i.tmdbId == tmdbId && i.mediaType == mediaType);
  }

  /// Manually trigger a restore from permanent device backup
  Future<void> restoreFromBackup() async {
    final db = await AppDatabase.instance.database;
    final restored = await WatchlistBackupManager.instance.restoreToDatabase(db);
    if (restored.isNotEmpty) {
      final updated = await _queryWatchlist(db);
      state = AsyncValue.data(updated);
      _uploadToUserMetadata(updated);
    }
  }
}

final watchlistProvider =
    AsyncNotifierProvider<WatchlistNotifier, List<WatchlistItem>>(
        () => WatchlistNotifier());
