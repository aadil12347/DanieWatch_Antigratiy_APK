import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A single watch-history entry persisted to SharedPreferences.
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
  final String? playUrl;
  final int timestamp; // millisecondsSinceEpoch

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
    this.playUrl,
    required this.timestamp,
  });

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

  /// Human-readable time watched, e.g. "23 min watched" or "5:30 watched"
  String get timeWatchedText {
    final watched = currentTime.clamp(0, duration > 0 ? duration : double.infinity);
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

  /// Display subtitle: "S01 E03" or movie title
  String get displaySubtitle {
    if (mediaType != 'movie' && season != null && episode != null) {
      final epTitle = episodeTitle ?? 'Episode $episode';
      return 'S${season.toString().padLeft(2, '0')} E${episode.toString().padLeft(2, '0')}: $epTitle';
    }
    return title;
  }

  /// Display-ready title with year and season info stripped.
  static final RegExp _seasonPattern =
      RegExp(r'\(S\d+(?:-S?\d+)?\)|\(Season\s*\d+(?:\s*-\s*\d+)?\)', caseSensitive: false);
  static final RegExp _yearPattern = RegExp(r'\(\d{4}\)');

  String get cleanTitle {
    String cleaned = title;
    cleaned = cleaned.replaceAll(_yearPattern, '');
    cleaned = cleaned.replaceAll(_seasonPattern, '');
    return cleaned.trim();
  }

  /// Whether this item is basically finished (>95% watched)
  bool get isFinished => progress > 0.95;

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
      playUrl: json['playUrl'] as String?,
      timestamp: json['timestamp'] as int? ?? 0,
    );
  }
}

// ─── Provider ────────────────────────────────────────────────────────────────

class WatchHistoryNotifier extends StateNotifier<List<WatchHistoryItem>> {
  static const _storageKey = 'daniewatch_watch_history';
  static const _maxItems = 25;

  late final Future<void> _loadFuture = _loadFromStorage();

  WatchHistoryNotifier() : super([]) {
    _loadFuture;
  }

  Future<void> ensureLoaded() => _loadFuture;

  Future<void> _loadFromStorage() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        final List<dynamic> decoded = jsonDecode(raw);
        state = decoded
            .whereType<Map>()
            .map((e) => WatchHistoryItem.fromJson(Map<String, dynamic>.from(e)))
            .toList()
          ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
      }
    } catch (_) {
      // Corrupted data — start fresh
      state = [];
    }
  }

  Future<void> _persistToStorage() async {
    final prefs = await SharedPreferences.getInstance();
    final json = jsonEncode(state.map((e) => e.toJson()).toList());
    await prefs.setString(_storageKey, json);
  }

  /// Save or update watch progress for a video.
  /// Deduplicates by mediaType + tmdbId + season + episode. Keeps most recent 25.
  /// Removes finished items (>95%) from Continue Watching automatically.
  Future<void> saveProgress(WatchHistoryItem item) async {
    await _loadFuture;

    final key = item.uniqueKey;
    final legacyKey = item.legacyKey;

    if (item.isFinished) {
      final filtered = state
          .where((existing) =>
              existing.uniqueKey != key && existing.legacyKey != legacyKey)
          .toList();
      if (filtered.length != state.length) {
        state = filtered;
        await _persistToStorage();
      }
      return;
    }

    // Don't save very short watches (< 15 seconds)
    if (item.currentTime < 15) return;

    final updated = <WatchHistoryItem>[item];
    for (final existing in state) {
      if (existing.uniqueKey != key && existing.legacyKey != legacyKey) {
        updated.add(existing);
      }
    }
    // Sort by most recent first, cap at max items
    updated.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    state = updated.take(_maxItems).toList();
    await _persistToStorage();
  }

  /// Remove a specific item from watch history (e.g. when finished or dismissed)
  Future<void> removeItem(
    int tmdbId, {
    String? mediaType,
    int? season,
    int? episode,
  }) async {
    await _loadFuture;

    final normType = mediaType == null
        ? null
        : ((mediaType == 'tv' || mediaType == 'series') ? 'tv' : 'movie');

    state = state.where((e) {
      if (e.tmdbId != tmdbId) return true;
      if (normType != null && e.normalizedMediaType != normType) return true;
      if (season != null && episode != null) {
        return e.season != season || e.episode != episode;
      }
      return e.season != null || e.episode != null;
    }).toList();
    await _persistToStorage();
  }

  /// Clear all watch history
  Future<void> clearAll() async {
    await _loadFuture;
    state = [];
    await _persistToStorage();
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

