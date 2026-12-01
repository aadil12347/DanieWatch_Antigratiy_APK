import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

/// SQLite database manager — single instance, handles schema + migrations.
class AppDatabase {
  AppDatabase._();
  static final AppDatabase instance = AppDatabase._();

  static const _dbName = 'daniewatch.db';
  static const _schemaVersion = 6;
  static const int directLinkTtlMs = 3600000; // Strict 1-hour direct link TTL

  Database? _db;
  Completer<void>? _initCompleter;

  Database get db {
    if (_db == null || !_db!.isOpen) {
      throw StateError('Database not initialized. Call initialize() first.');
    }
    return _db!;
  }

  bool get isInitialized => _db != null && _db!.isOpen;

  @visibleForTesting
  void setDatabaseForTesting(Database? testDb) {
    _db = testDb;
    _initCompleter = testDb != null ? (Completer<void>()..complete()) : null;
  }

  @visibleForTesting
  Future<void> ensureSchemaForTesting(Database targetDb) =>
      _ensureContinueWatchingSchema(targetDb);

  Future<Database> ensureInitialized() async {
    if (_db != null && _db!.isOpen) return _db!;
    await initialize();
    return _db!;
  }

  Future<Database> get database async => ensureInitialized();

  Future<void> initialize() async {
    if (_db != null && _db!.isOpen) return;
    if (_initCompleter != null) return _initCompleter!.future;

    final completer = Completer<void>();
    _initCompleter = completer;

    try {
      final dbPath = await getDatabasesPath();
      final path = join(dbPath, _dbName);

      _db = await openDatabase(
        path,
        version: _schemaVersion,
        onCreate: _onCreate,
        onUpgrade: _onUpgrade,
        onOpen: (db) async {
          await _ensureContinueWatchingSchema(db);
        },
        onConfigure: (db) async {
          // Enable WAL mode for better concurrent read performance
          // PRAGMA statements that return results must use rawQuery on Android
          await db.rawQuery('PRAGMA journal_mode=WAL');
          await db.execute('PRAGMA synchronous=NORMAL');
          await db.execute('PRAGMA cache_size=-8000'); // 8MB cache
          await db.execute('PRAGMA temp_store=MEMORY');
        },
      );
      completer.complete();
      unawaited(_pruneExpiredCache());
    } catch (e, st) {
      _initCompleter = null;
      completer.completeError(e, st);
      rethrow;
    }
  }

  Future<void> _pruneExpiredCache() async {
    try {
      final d = _db;
      if (d == null || !d.isOpen) return;
      final cutoff = DateTime.now()
          .subtract(const Duration(days: 7))
          .millisecondsSinceEpoch;
      await d.delete(
        'tmdb_cache',
        where: 'updated_at < ?',
        whereArgs: [cutoff],
      );
    } catch (_) {}
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE watchlist (
        tmdb_id INTEGER NOT NULL,
        media_type TEXT NOT NULL,
        title TEXT NOT NULL,
        poster_path TEXT,
        release_date TEXT,
        vote_average REAL DEFAULT 0,
        added_at INTEGER NOT NULL,
        PRIMARY KEY (tmdb_id, media_type)
      )
    ''');

    // Continue watching (local guest storage + captured frame thumbnail paths + VCloud/direct TTL)
    await db.execute('''
      CREATE TABLE continue_watching (
        tmdb_id INTEGER NOT NULL,
        media_type TEXT NOT NULL,
        title TEXT NOT NULL,
        poster_path TEXT,
        backdrop_path TEXT,
        thumbnail_path TEXT,
        season INTEGER,
        episode INTEGER,
        episode_title TEXT,
        vcloud_url TEXT,
        play_url TEXT,
        play_url_saved_at INTEGER,
        preferred_quality TEXT,
        progress_seconds INTEGER DEFAULT 0,
        total_seconds INTEGER DEFAULT 0,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (tmdb_id, media_type)
      )
    ''');

    // TMDB raw response cache
    await db.execute('''
      CREATE TABLE tmdb_cache (
        cache_key TEXT PRIMARY KEY,
        response_json TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 3) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS tmdb_cache (
          cache_key TEXT PRIMARY KEY,
          response_json TEXT NOT NULL,
          updated_at INTEGER NOT NULL
        )
      ''');
    }
    if (oldVersion < 4) {
      try {
        await db.execute('ALTER TABLE watchlist ADD COLUMN release_date TEXT');
      } catch (_) {}
    }
    if (oldVersion < 6) {
      await _ensureContinueWatchingSchema(db);
    }
  }

  /// Safely inspects `PRAGMA table_info(continue_watching)` and adds missing
  /// columns (`thumbnail_path`, `backdrop_path`, `episode_title`, `vcloud_url`,
  /// `play_url`, `play_url_saved_at`, `preferred_quality`) so existing
  /// installations never crash on upgrade or hot-restart.
  Future<void> _ensureContinueWatchingSchema(Database db) async {
    try {
      final info = await db.rawQuery('PRAGMA table_info(continue_watching)');
      if (info.isEmpty) {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS continue_watching (
            tmdb_id INTEGER NOT NULL,
            media_type TEXT NOT NULL,
            title TEXT NOT NULL,
            poster_path TEXT,
            backdrop_path TEXT,
            thumbnail_path TEXT,
            season INTEGER,
            episode INTEGER,
            episode_title TEXT,
            vcloud_url TEXT,
            play_url TEXT,
            play_url_saved_at INTEGER,
            preferred_quality TEXT,
            progress_seconds INTEGER DEFAULT 0,
            total_seconds INTEGER DEFAULT 0,
            updated_at INTEGER NOT NULL,
            PRIMARY KEY (tmdb_id, media_type)
          )
        ''');
        return;
      }

      final existingCols = info
          .map((row) => row['name']?.toString().toLowerCase() ?? '')
          .where((name) => name.isNotEmpty)
          .toSet();

      const requiredColumns = <String, String>{
        'thumbnail_path': 'TEXT',
        'backdrop_path': 'TEXT',
        'episode_title': 'TEXT',
        'vcloud_url': 'TEXT',
        'play_url': 'TEXT',
        'play_url_saved_at': 'INTEGER',
        'preferred_quality': 'TEXT',
      };

      for (final entry in requiredColumns.entries) {
        if (!existingCols.contains(entry.key)) {
          try {
            await db.execute(
              'ALTER TABLE continue_watching ADD COLUMN ${entry.key} ${entry.value}',
            );
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  String _continueWatchingTypeKey(
    String mediaType, {
    int? season,
    int? episode,
  }) {
    final norm =
        (mediaType == 'tv' || mediaType == 'series') ? 'tv' : mediaType;
    if (norm == 'tv' && season != null && episode != null) {
      return 'tv:$season:$episode';
    }
    return norm;
  }

  Future<void> upsertContinueWatching({
    required int tmdbId,
    required String mediaType,
    required String title,
    String? posterPath,
    String? backdropPath,
    String? thumbnailPath,
    int? season,
    int? episode,
    String? episodeTitle,
    String? vcloudUrl,
    String? playUrl,
    int? playUrlSavedAt,
    String? preferredQuality,
    required int progressSeconds,
    required int totalSeconds,
    required int updatedAt,
  }) async {
    try {
      final d = await ensureInitialized();
      final typeKey = _continueWatchingTypeKey(
        mediaType,
        season: season,
        episode: episode,
      );

      // Preserve existing permanent vcloud_url if caller did not supply one
      String? effectiveVcloudUrl =
          (vcloudUrl != null && vcloudUrl.trim().isNotEmpty) ? vcloudUrl : null;
      if (effectiveVcloudUrl == null) {
        try {
          final existing = await d.query(
            'continue_watching',
            columns: ['vcloud_url'],
            where: 'tmdb_id = ? AND media_type = ?',
            whereArgs: [tmdbId, typeKey],
            limit: 1,
          );
          if (existing.isNotEmpty) {
            final prevVcloud = existing.first['vcloud_url'] as String?;
            if (prevVcloud != null && prevVcloud.trim().isNotEmpty) {
              effectiveVcloudUrl = prevVcloud;
            }
          }
        } catch (_) {}
      }

      await d.insert(
        'continue_watching',
        {
          'tmdb_id': tmdbId,
          'media_type': typeKey,
          'title': title,
          'poster_path': posterPath,
          'backdrop_path': backdropPath,
          'thumbnail_path': thumbnailPath,
          'season': season,
          'episode': episode,
          'episode_title': episodeTitle,
          'vcloud_url': effectiveVcloudUrl,
          'play_url': playUrl,
          'play_url_saved_at': playUrl != null ? playUrlSavedAt : null,
          'preferred_quality': preferredQuality,
          'progress_seconds': progressSeconds,
          'total_seconds': totalSeconds,
          'updated_at': updatedAt,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  /// Actively clears expired direct `play_url` (and `play_url_saved_at`) for a
  /// specific Continue Watching row while keeping `vcloud_url` intact.
  Future<void> clearContinueWatchingPlayUrl(
    int tmdbId, {
    required String mediaType,
    int? season,
    int? episode,
  }) async {
    try {
      final d = await ensureInitialized();
      final typeKey = _continueWatchingTypeKey(
        mediaType,
        season: season,
        episode: episode,
      );
      await d.update(
        'continue_watching',
        {
          'play_url': null,
          'play_url_saved_at': null,
        },
        where: 'tmdb_id = ? AND (media_type = ? OR media_type = ?)',
        whereArgs: [tmdbId, typeKey, mediaType],
      );
    } catch (_) {}
  }

  /// Updates the freshly re-extracted direct `play_url` + `play_url_saved_at`
  /// (and optional `vcloud_url` / `preferred_quality`) for an existing entry.
  Future<void> updateContinueWatchingPlayUrl(
    int tmdbId, {
    required String mediaType,
    int? season,
    int? episode,
    required String? playUrl,
    required int? playUrlSavedAt,
    String? vcloudUrl,
    String? preferredQuality,
  }) async {
    try {
      final d = await ensureInitialized();
      final typeKey = _continueWatchingTypeKey(
        mediaType,
        season: season,
        episode: episode,
      );
      final values = <String, Object?>{
        'play_url': playUrl,
        'play_url_saved_at': playUrl != null ? playUrlSavedAt : null,
        if (vcloudUrl != null && vcloudUrl.trim().isNotEmpty)
          'vcloud_url': vcloudUrl,
        if (preferredQuality != null && preferredQuality.trim().isNotEmpty)
          'preferred_quality': preferredQuality,
      };
      await d.update(
        'continue_watching',
        values,
        where: 'tmdb_id = ? AND (media_type = ? OR media_type = ?)',
        whereArgs: [tmdbId, typeKey, mediaType],
      );
    } catch (_) {}
  }

  /// Purges all HTTP direct stream `play_url` entries older than [ttlMs] (1h)
  /// across `continue_watching` while preserving permanent `vcloud_url` links
  /// and offline local file entries.
  Future<int> purgeExpiredContinueWatchingPlayUrls({
    int? nowMs,
    int ttlMs = directLinkTtlMs,
  }) async {
    try {
      final d = await ensureInitialized();
      final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      return await d.rawUpdate(
        '''
        UPDATE continue_watching
        SET play_url = NULL, play_url_saved_at = NULL
        WHERE media_type != 'offline'
          AND play_url IS NOT NULL
          AND (play_url LIKE 'http://%' OR play_url LIKE 'https://%')
          AND (? - COALESCE(play_url_saved_at, 0)) >= ?
        ''',
        [now, ttlMs],
      );
    } catch (_) {
      return 0;
    }
  }

  Future<List<Map<String, dynamic>>> getContinueWatchingEntries({
    int limit = 25,
  }) async {
    try {
      final d = await ensureInitialized();
      return await d.query(
        'continue_watching',
        orderBy: 'updated_at DESC',
        limit: limit,
      );
    } catch (_) {
      return const [];
    }
  }

  Future<void> removeContinueWatchingEntry(
    int tmdbId, {
    String? mediaType,
    int? season,
    int? episode,
  }) async {
    try {
      final d = await ensureInitialized();
      if (mediaType != null) {
        final typeKey = _continueWatchingTypeKey(
          mediaType,
          season: season,
          episode: episode,
        );
        await d.delete(
          'continue_watching',
          where: 'tmdb_id = ? AND (media_type = ? OR media_type = ?)',
          whereArgs: [tmdbId, typeKey, mediaType],
        );
      } else {
        await d.delete(
          'continue_watching',
          where: 'tmdb_id = ?',
          whereArgs: [tmdbId],
        );
      }
    } catch (_) {}
  }

  Future<void> clearContinueWatching() async {
    try {
      final d = await ensureInitialized();
      await d.delete('continue_watching');
    } catch (_) {}
  }

  Future<String?> getCachedTmdbResponse(String key, {Duration maxAge = const Duration(days: 1)}) async {
    try {
      final d = await ensureInitialized();
      final List<Map<String, dynamic>> maps = await d.query(
        'tmdb_cache',
        where: 'cache_key = ?',
        whereArgs: [key],
      );
      if (maps.isEmpty) return null;

      final updatedAt = maps.first['updated_at'] as int;
      final age = DateTime.now().millisecondsSinceEpoch - updatedAt;
      if (age > maxAge.inMilliseconds) {
        return null; // Cache expired
      }

      return maps.first['response_json'] as String?;
    } catch (_) {
      return null;
    }
  }

  Future<void> cacheTmdbResponse(String key, String jsonStr) async {
    try {
      final d = await ensureInitialized();
      await d.insert(
        'tmdb_cache',
        {
          'cache_key': key,
          'response_json': jsonStr,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
    _initCompleter = null;
  }

  /// Full data wipe for a Fresh Start (called on logout)
  /// Watchlist is preserved by default to protect user's device favourites.
  Future<void> clearAll({bool clearWatchlist = false}) async {
    if (_db == null) return;
    await _db!.transaction((txn) async {
      if (clearWatchlist) {
        await txn.delete('watchlist');
      }
      await txn.delete('continue_watching');
      await txn.delete('tmdb_cache');
    });
  }
}
