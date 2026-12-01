import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../data/local/database.dart';

/// A single watch-history entry persisted to SharedPreferences + SQLite.
class WatchHistoryItem {
  final int tmdbId;
  final String mediaType;
  final String title;
  final int? season;
  final int? episode;
  final String? episodeTitle;
  final double currentTime; // seconds
  final double duration; // seconds
  final String? posterUrl;
  final String? thumbnailUrl;
  final String? backdropUrl;
  final String? thumbnailPath; // Local captured live video frame PNG path
  final int? thumbnailUpdatedAt; // Cache-busting timestamp for FileImage
  final String? playUrl;
  final int timestamp; // millisecondsSinceEpoch

  /// Standard 3-second reverse offset when resuming saved playback.
  static const double resumeRewindSeconds = 3.0;

  /// Computes the target start timestamp 3 seconds behind [savedSeconds],
  /// clamped to `>= 0.0`.
  static double computeResumePosition(double savedSeconds) {
    if (savedSeconds <= 0) return 0.0;
    return math.max(0.0, savedSeconds - resumeRewindSeconds);
  }

  WatchHistoryItem({
    required this.tmdbId,
    required this.mediaType,
    required this.title,
    this.season,
    this.episode,
    this.episodeTitle,
    required this.currentTime,
    required this.duration,
    this.posterUrl,
    this.thumbnailUrl,
    this.backdropUrl,
    this.thumbnailPath,
    this.thumbnailUpdatedAt,
    this.playUrl,
    required this.timestamp,
  });

  WatchHistoryItem copyWith({
    int? tmdbId,
    String? mediaType,
    String? title,
    int? season,
    int? episode,
    String? episodeTitle,
    double? currentTime,
    double? duration,
    String? posterUrl,
    String? thumbnailUrl,
    String? backdropUrl,
    String? thumbnailPath,
    int? thumbnailUpdatedAt,
    String? playUrl,
    int? timestamp,
  }) {
    return WatchHistoryItem(
      tmdbId: tmdbId ?? this.tmdbId,
      mediaType: mediaType ?? this.mediaType,
      title: title ?? this.title,
      season: season ?? this.season,
      episode: episode ?? this.episode,
      episodeTitle: episodeTitle ?? this.episodeTitle,
      currentTime: currentTime ?? this.currentTime,
      duration: duration ?? this.duration,
      posterUrl: posterUrl ?? this.posterUrl,
      thumbnailUrl: thumbnailUrl ?? this.thumbnailUrl,
      backdropUrl: backdropUrl ?? this.backdropUrl,
      thumbnailPath: thumbnailPath ?? this.thumbnailPath,
      thumbnailUpdatedAt: thumbnailUpdatedAt ?? this.thumbnailUpdatedAt,
      playUrl: playUrl ?? this.playUrl,
      timestamp: timestamp ?? this.timestamp,
    );
  }

  /// Normalized media type ('tv' or 'movie') so 'series' and 'tv' never collide.
  String get normalizedMediaType =>
      (mediaType == 'tv' || mediaType == 'series') ? 'tv' : 'movie';

  /// Unique key for deduplication: mediaType + tmdbId (+ season + episode for TV)
  String get uniqueKey {
    if (normalizedMediaType == 'tv' && season != null && episode != null) {
      return 'tv-$tmdbId-$season-$episode';
    }
    return '$normalizedMediaType-$tmdbId';
  }

  /// Legacy key format prior to mediaType prefixing, used for seamless migration.
  String get legacyKey {
    if (normalizedMediaType == 'tv' && season != null && episode != null) {
      return '$tmdbId-$season-$episode';
    }
    return '$tmdbId';
  }

  /// Progress as a 0.0–1.0 fraction
  double get progress =>
      duration > 0 ? (currentTime / duration).clamp(0.0, 1.0) : 0.0;

  /// Target resume timestamp (3 seconds before where playback stopped).
  double get resumeStartSeconds => computeResumePosition(currentTime);

  /// Human-readable time watched, e.g. "23m watched" or "45s watched"
  String get timeWatchedText {
    final watched =
        currentTime.clamp(0, duration > 0 ? duration : double.infinity);
    final minutes = (watched / 60).floor();
    final seconds = (watched % 60).floor();
    if (minutes >= 60) {
      final hours = (minutes / 60).floor();
      final mins = minutes % 60;
      return '${hours}h ${mins}m watched';
    }
    if (minutes > 0) return '${minutes}m ${seconds}s watched';
    return '${seconds}s watched';
  }

  /// Human-readable remaining time when total duration is known, e.g. "42m left".
  String get timeRemainingOrWatchedText {
    if (duration > 0 && duration > currentTime) {
      final rem = (duration - currentTime).clamp(0.0, duration);
      final totalMins = (rem / 60).floor();
      final secs = (rem % 60).floor();
      if (totalMins >= 60) {
        final hours = totalMins ~/ 60;
        final mins = totalMins % 60;
        return '${hours}h ${mins}m left';
      }
      if (totalMins > 0) {
        return '${totalMins}m left';
      }
      return '${secs}s left';
    }
    return timeWatchedText;
  }

  /// Display subtitle: "S01 E03" or movie title
  String get displaySubtitle {
    if (mediaType != 'movie' && season != null && episode != null) {
      final epTitle = episodeTitle ?? 'Episode $episode';
      return 'S${season.toString().padLeft(2, '0')} E${episode.toString().padLeft(2, '0')}: $epTitle';
    }
    return title;
  }

  /// Display-ready title with year and season info stripped.
  static final RegExp _seasonPattern = RegExp(
    r'\(S\d+(?:-S?\d+)?\)|\(Season\s*\d+(?:\s*-\s*\d+)?\)',
    caseSensitive: false,
  );
  static final RegExp _yearPattern = RegExp(r'\(\d{4}\)');
  static final RegExp _trailingEpPattern = RegExp(
    r'\s*[\-–—:]\s*(?:S\d+\s*E\d+|Episode\s*\d+|Ep\.?\s*\d+).*$',
    caseSensitive: false,
  );

  String get cleanTitle {
    String cleaned = title;
    cleaned = cleaned.replaceAll(_yearPattern, '');
    cleaned = cleaned.replaceAll(_seasonPattern, '');
    if (normalizedMediaType == 'tv') {
      cleaned = cleaned.replaceAll(_trailingEpPattern, '');
    }
    return cleaned.trim().isEmpty ? title.trim() : cleaned.trim();
  }

  /// Whether this item is basically finished (>95% watched)
  bool get isFinished => duration > 0 && progress > 0.95;

  Map<String, dynamic> toJson() => {
        'tmdbId': tmdbId,
        'mediaType': mediaType,
        'title': title,
        'season': season,
        'episode': episode,
        'episodeTitle': episodeTitle,
        'currentTime': currentTime,
        'duration': duration,
        'posterUrl': posterUrl,
        'thumbnailUrl': thumbnailUrl,
        'backdropUrl': backdropUrl,
        'thumbnailPath': thumbnailPath,
        'thumbnailUpdatedAt': thumbnailUpdatedAt,
        'playUrl': playUrl,
        'timestamp': timestamp,
      };

  factory WatchHistoryItem.fromJson(Map<String, dynamic> json) {
    return WatchHistoryItem(
      tmdbId: json['tmdbId'] as int? ?? 0,
      mediaType: json['mediaType'] as String? ?? 'movie',
      title: json['title'] as String? ?? '',
      season: json['season'] as int?,
      episode: json['episode'] as int?,
      episodeTitle: json['episodeTitle'] as String?,
      currentTime: (json['currentTime'] as num?)?.toDouble() ?? 0.0,
      duration: (json['duration'] as num?)?.toDouble() ?? 0.0,
      posterUrl: json['posterUrl'] as String?,
      thumbnailUrl: json['thumbnailUrl'] as String?,
      backdropUrl: json['backdropUrl'] as String?,
      thumbnailPath: json['thumbnailPath'] as String?,
      thumbnailUpdatedAt: json['thumbnailUpdatedAt'] as int?,
      playUrl: json['playUrl'] as String?,
      timestamp: json['timestamp'] as int? ?? 0,
    );
  }

  factory WatchHistoryItem.fromSqliteRow(Map<String, dynamic> row) {
    final rawType = row['media_type']?.toString() ?? 'movie';
    final cleanMediaType =
        rawType.startsWith('tv:') ? 'tv' : rawType;
    final updatedAt = (row['updated_at'] as num?)?.toInt() ?? 0;
    final thumbPath = row['thumbnail_path'] as String?;
    return WatchHistoryItem(
      tmdbId: (row['tmdb_id'] as num?)?.toInt() ?? 0,
      mediaType: cleanMediaType,
      title: row['title']?.toString() ?? '',
      season: (row['season'] as num?)?.toInt(),
      episode: (row['episode'] as num?)?.toInt(),
      episodeTitle: row['episode_title'] as String?,
      currentTime: (row['progress_seconds'] as num?)?.toDouble() ?? 0.0,
      duration: (row['total_seconds'] as num?)?.toDouble() ?? 0.0,
      posterUrl: row['poster_path'] as String?,
      backdropUrl: row['backdrop_path'] as String?,
      thumbnailPath: thumbPath,
      thumbnailUpdatedAt: thumbPath != null ? updatedAt : null,
      playUrl: row['play_url'] as String?,
      timestamp: updatedAt,
    );
  }
}

// ─── Provider ────────────────────────────────────────────────────────────────

class WatchHistoryNotifier extends StateNotifier<List<WatchHistoryItem>> {
  static const _storageKey = 'daniewatch_watch_history';
  static const _maxItems = 25;

  bool _isLoaded = false;
  late final Future<void> _loadFuture = _loadFromStorage();

  WatchHistoryNotifier() : super([]) {
    _loadFuture;
  }

  Future<void> ensureLoaded() => _loadFuture;

  Future<void> _loadFromStorage() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      final Map<String, WatchHistoryItem> mergedByKey = {};

      if (raw != null && raw.isNotEmpty) {
        final List<dynamic> decoded = jsonDecode(raw);
        for (final entry in decoded.whereType<Map>()) {
          final item =
              WatchHistoryItem.fromJson(Map<String, dynamic>.from(entry));
          if (item.tmdbId > 0) {
            mergedByKey[item.uniqueKey] = item;
          }
        }
      }

      // Enrich / hydrate from SQLite `continue_watching` table (including `thumbnail_path`)
      final sqlRows = await AppDatabase.instance.getContinueWatchingEntries(
        limit: _maxItems,
      );
      for (final row in sqlRows) {
        final sqlItem = WatchHistoryItem.fromSqliteRow(row);
        if (sqlItem.tmdbId <= 0) continue;
        final existing = mergedByKey[sqlItem.uniqueKey];
        if (existing == null) {
          if (!sqlItem.isFinished && sqlItem.currentTime >= 3) {
            mergedByKey[sqlItem.uniqueKey] = sqlItem;
          }
        } else if ((existing.thumbnailPath == null ||
                existing.thumbnailPath!.isEmpty) &&
            sqlItem.thumbnailPath != null &&
            sqlItem.thumbnailPath!.isNotEmpty) {
          mergedByKey[sqlItem.uniqueKey] = existing.copyWith(
            thumbnailPath: sqlItem.thumbnailPath,
            thumbnailUpdatedAt:
                sqlItem.thumbnailUpdatedAt ?? existing.timestamp,
          );
        } else if (sqlItem.timestamp > existing.timestamp &&
            sqlItem.thumbnailPath != null &&
            sqlItem.thumbnailPath!.isNotEmpty) {
          mergedByKey[sqlItem.uniqueKey] = existing.copyWith(
            thumbnailPath: sqlItem.thumbnailPath,
            thumbnailUpdatedAt: sqlItem.timestamp,
          );
        }
      }

      final sorted = mergedByKey.values.toList()
        ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
      _isLoaded = true;
      state = sorted.take(_maxItems).toList();
    } catch (_) {
      _isLoaded = true;
      state = [];
    }
  }

  Future<void> _persistToStorage(List<WatchHistoryItem> snapshot) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final json = jsonEncode(snapshot.map((e) => e.toJson()).toList());
      await prefs.setString(_storageKey, json);
    } catch (_) {}
  }

  Future<void> _persistItemToSqlite(WatchHistoryItem item) async {
    await AppDatabase.instance.upsertContinueWatching(
      tmdbId: item.tmdbId,
      mediaType: item.mediaType,
      title: item.title,
      posterPath: item.posterUrl,
      backdropPath: item.backdropUrl,
      thumbnailPath: item.thumbnailPath,
      season: item.season,
      episode: item.episode,
      episodeTitle: item.episodeTitle,
      playUrl: item.playUrl,
      progressSeconds: item.currentTime.round(),
      totalSeconds: item.duration.round(),
      updatedAt: item.timestamp,
    );
  }

  void _deleteLocalThumbnailIfUnused(
    String? path,
    List<WatchHistoryItem> activeItems,
  ) {
    if (path == null || path.isEmpty) return;
    if (activeItems.any((e) => e.thumbnailPath == path)) return;
    try {
      final file = File(path);
      PaintingBinding.instance.imageCache.evict(FileImage(file));
      if (file.existsSync()) {
        unawaited(file.delete().catchError((_) => file));
      }
    } catch (_) {}
  }

  /// Save or update watch progress for a video.
  /// Updates Riverpod state synchronously once hydrated so Home/ContinueWatching
  /// reflects the new captured frame thumbnail immediately upon navigation pop.
  Future<void> saveProgress(WatchHistoryItem item) async {
    if (!_isLoaded) {
      await _loadFuture;
    }

    final key = item.uniqueKey;
    final legacyKey = item.legacyKey;

    WatchHistoryItem? previous;
    for (final existing in state) {
      if (existing.uniqueKey == key || existing.legacyKey == legacyKey) {
        previous = existing;
        break;
      }
    }

    if (item.isFinished) {
      final filtered = state
          .where((existing) =>
              existing.uniqueKey != key && existing.legacyKey != legacyKey)
          .toList();
      if (filtered.length != state.length) {
        state = filtered;
        _deleteLocalThumbnailIfUnused(
          previous?.thumbnailPath ?? item.thumbnailPath,
          filtered,
        );
        await Future.wait([
          _persistToStorage(filtered),
          AppDatabase.instance.removeContinueWatchingEntry(
            item.tmdbId,
            mediaType: item.mediaType,
            season: item.season,
            episode: item.episode,
          ),
        ]);
      }
      return;
    }

    // Save watches of >= 3 seconds so brief test/preview sessions also appear cleanly
    if (item.currentTime < 3) return;

    // Preserve previously captured frame thumbnail if this periodic tick didn't capture a new one
    final mergedItem = (item.thumbnailPath == null || item.thumbnailPath!.isEmpty) &&
            previous?.thumbnailPath != null &&
            previous!.thumbnailPath!.isNotEmpty
        ? item.copyWith(
            thumbnailPath: previous.thumbnailPath,
            thumbnailUpdatedAt: previous.thumbnailUpdatedAt,
            episodeTitle: item.episodeTitle ?? previous.episodeTitle,
            backdropUrl: item.backdropUrl ?? previous.backdropUrl,
            posterUrl: item.posterUrl ?? previous.posterUrl,
          )
        : item.copyWith(
            episodeTitle: item.episodeTitle ?? previous?.episodeTitle,
            backdropUrl: item.backdropUrl ?? previous?.backdropUrl,
            posterUrl: item.posterUrl ?? previous?.posterUrl,
          );

    final updated = <WatchHistoryItem>[mergedItem];
    for (final existing in state) {
      if (existing.uniqueKey != key && existing.legacyKey != legacyKey) {
        updated.add(existing);
      }
    }
    updated.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    final nextState = updated.take(_maxItems).toList();
    state = nextState;

    await Future.wait([
      _persistToStorage(nextState),
      _persistItemToSqlite(mergedItem),
    ]);
  }

  /// Remove a specific item from watch history (e.g. when finished or dismissed)
  Future<void> removeItem(
    int tmdbId, {
    String? mediaType,
    int? season,
    int? episode,
  }) async {
    if (!_isLoaded) {
      await _loadFuture;
    }

    final normType = mediaType == null
        ? null
        : ((mediaType == 'tv' || mediaType == 'series') ? 'tv' : 'movie');

    final removed = <WatchHistoryItem>[];
    final nextState = state.where((e) {
      bool keep = true;
      if (e.tmdbId == tmdbId) {
        if (normType == null || e.normalizedMediaType == normType) {
          if (season != null && episode != null) {
            keep = e.season != season || e.episode != episode;
          } else {
            keep = e.season != null || e.episode != null;
          }
        }
      }
      if (!keep) removed.add(e);
      return keep;
    }).toList();

    state = nextState;
    for (final r in removed) {
      _deleteLocalThumbnailIfUnused(r.thumbnailPath, nextState);
    }

    await Future.wait([
      _persistToStorage(nextState),
      AppDatabase.instance.removeContinueWatchingEntry(
        tmdbId,
        mediaType: mediaType,
        season: season,
        episode: episode,
      ),
    ]);
  }

  /// Clear all watch history
  Future<void> clearAll() async {
    if (!_isLoaded) {
      await _loadFuture;
    }
    final oldItems = state;
    state = [];
    for (final r in oldItems) {
      _deleteLocalThumbnailIfUnused(r.thumbnailPath, const []);
    }
    await Future.wait([
      _persistToStorage(const []),
      AppDatabase.instance.clearContinueWatching(),
    ]);
  }
}

final watchHistoryProvider =
    StateNotifierProvider<WatchHistoryNotifier, List<WatchHistoryItem>>(
  (ref) => WatchHistoryNotifier(),
);

class ContinueWatchingSettingsNotifier extends StateNotifier<bool> {
  static const _key = 'daniewatch_history_enabled';

  ContinueWatchingSettingsNotifier() : super(true) {
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    state = prefs.getBool(_key) ?? true;
  }

  Future<void> toggle(bool value) async {
    state = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_key, value);
  }
}

final continueWatchingSettingsProvider =
    StateNotifierProvider<ContinueWatchingSettingsNotifier, bool>(
  (ref) => ContinueWatchingSettingsNotifier(),
);
