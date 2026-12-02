import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../data/local/database.dart';
import '../../data/local/download_manager.dart';
import '../../services/extraction/series_vcloud_repository.dart';
import '../../services/extraction/site_post_extractor.dart';
import '../../services/vcloud_extractor.dart';
import 'playback_settings_provider.dart';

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
  final String? vcloudUrl; // Permanent raw VCloud/HubCloud URL (never expires)
  final String? playUrl; // Direct stream URL (FSLv2, FSL, Pixeldrain, R2, m3u8, or offline file)
  final int? playUrlSavedAt; // Epoch ms when direct playUrl was obtained/saved
  final String? preferredQuality; // e.g. '720p', '1080p'
  final int timestamp; // millisecondsSinceEpoch

  /// Standard 3-second reverse offset when resuming saved playback.
  static const double resumeRewindSeconds = 3.0;

  /// Strict 1-hour TTL (3,600,000 ms) for extracted direct CDN links.
  static const int directLinkTtlMs = 3600000;

  /// Computes the target start timestamp 3 seconds behind [savedSeconds],
  /// clamped to `>= 0.0`.
  static double computeResumePosition(double savedSeconds) {
    if (savedSeconds <= 0) return 0.0;
    return math.max(0.0, savedSeconds - resumeRewindSeconds);
  }

  /// Returns true if [url] is an HTTP(S) direct stream URL rather than a raw
  /// VCloud/HubCloud/NexDrive landing page.
  static bool isDirectStreamUrl(String? url) {
    if (url == null || url.trim().isEmpty) return false;
    final lower = url.trim().toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return false;
    }
    if (SeriesVcloudRepository.isVcloudLink(lower) &&
        !lower.contains('r2.dev') &&
        !lower.contains('r2.cloudflarestorage.com') &&
        !lower.contains('fsl') &&
        !(lower.contains('download.php') && lower.contains('token='))) {
      return false;
    }
    if (lower.contains('nexdrive') ||
        lower.contains('nextdrive') ||
        lower.contains('vgmlink') ||
        lower.contains('gdflix') ||
        lower.contains('gdlink') ||
        lower.contains('driveleech') ||
        lower.contains('driveseed') ||
        lower.contains('vegadrive') ||
        lower.contains('filebee') ||
        (lower.contains('download.php') && !lower.contains('token='))) {
      return false;
    }
    return true;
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
    this.vcloudUrl,
    this.playUrl,
    this.playUrlSavedAt,
    this.preferredQuality,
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
    String? vcloudUrl,
    String? playUrl,
    int? playUrlSavedAt,
    String? preferredQuality,
    bool clearPlayUrl = false,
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
      vcloudUrl: vcloudUrl ?? this.vcloudUrl,
      playUrl: clearPlayUrl ? null : (playUrl ?? this.playUrl),
      playUrlSavedAt:
          clearPlayUrl ? null : (playUrlSavedAt ?? this.playUrlSavedAt),
      preferredQuality: preferredQuality ?? this.preferredQuality,
      timestamp: timestamp ?? this.timestamp,
    );
  }

  /// Whether this entry points to a downloaded local file (never expires).
  bool get isOfflineItem {
    if (mediaType == 'offline') return true;
    final p = playUrl?.trim();
    if (p != null &&
        p.isNotEmpty &&
        !p.startsWith('http://') &&
        !p.startsWith('https://')) {
      return true;
    }
    return false;
  }

  /// True when a non-null HTTP direct [playUrl] is `>= 1 hour` (3,600,000 ms)
  /// old and must be actively cleared from SQLite and memory.
  bool shouldPurgeDirectPlayUrl({int? nowMs}) {
    if (isOfflineItem) return false;
    if (playUrl == null || playUrl!.isEmpty) return false;
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return (now - (playUrlSavedAt ?? 0)) >= directLinkTtlMs;
  }

  /// True when [playUrl] is absent or `>= 1 hour` old for online items.
  bool isDirectPlayUrlExpired({int? nowMs}) {
    if (isOfflineItem) return false;
    if (playUrl == null || playUrl!.isEmpty) return true;
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return (now - (playUrlSavedAt ?? 0)) >= directLinkTtlMs;
  }

  /// True when [playUrl] is non-null, non-empty, and `< 1 hour` old (or offline).
  bool hasValidDirectPlayUrl({int? nowMs}) {
    if (playUrl == null || playUrl!.isEmpty) return false;
    if (isOfflineItem) return true;
    return !isDirectPlayUrlExpired(nowMs: nowMs);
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

  static final RegExp _dedupeTrailingSeasonEpPattern = RegExp(
    r'\s*(?:[\-–—:]\s*)?(?:Season\s*\d+\s*)?(?:S\d+\s*E\d+|(?:Episode|Ep\.?)\s*\d+).*$',
    caseSensitive: false,
  );
  static final RegExp _dedupeNonAlnumPattern = RegExp(r'[^a-z0-9]+');

  /// Canonical lowercase title used to deduplicate the exact same movie or
  /// season+episode when opened via two different IDs (e.g. a synthetic
  /// Vegamovies/Rogmovies hash ID vs the real TMDB ID).
  String get normalizedTitleKey {
    var t = cleanTitle;
    if (normalizedMediaType == 'tv') {
      t = t.replaceAll(_dedupeTrailingSeasonEpPattern, '');
    }
    return t.toLowerCase().replaceAll(_dedupeNonAlnumPattern, ' ').trim();
  }

  /// True when [other] represents the exact same Continue Watching entry
  /// (same movie, or same series + same season + same episode), even if one
  /// entry was saved under a synthetic scraper ID and another under a real
  /// TMDB ID. Different episodes in the same season (e.g. S01E01 vs S01E02)
  /// always return `false` so both are kept.
  bool isSameEntryAs(WatchHistoryItem other) {
    if (uniqueKey == other.uniqueKey || legacyKey == other.legacyKey) {
      return true;
    }
    if (mediaType == 'offline' || other.mediaType == 'offline') {
      return false;
    }
    if (normalizedMediaType != other.normalizedMediaType) {
      return false;
    }
    if (normalizedMediaType == 'tv') {
      if (season != other.season || episode != other.episode) {
        return false;
      }
      if (tmdbId > 0 && tmdbId == other.tmdbId) return true;
      final myVcloud = vcloudUrl?.trim();
      final otherVcloud = other.vcloudUrl?.trim();
      if (myVcloud != null &&
          myVcloud.isNotEmpty &&
          myVcloud == otherVcloud) {
        return true;
      }
      final myTitle = normalizedTitleKey;
      final otherTitle = other.normalizedTitleKey;
      return myTitle.isNotEmpty && myTitle == otherTitle;
    }

    if (tmdbId > 0 && tmdbId == other.tmdbId) return true;
    final myVcloud = vcloudUrl?.trim();
    final otherVcloud = other.vcloudUrl?.trim();
    if (myVcloud != null &&
        myVcloud.isNotEmpty &&
        myVcloud == otherVcloud) {
      return true;
    }
    final myTitle = normalizedTitleKey;
    final otherTitle = other.normalizedTitleKey;
    return myTitle.isNotEmpty && myTitle == otherTitle;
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
    String cleaned = DownloadItem.sanitizeDisplayTitle(title);
    cleaned = cleaned.replaceAll(_yearPattern, '');
    cleaned = cleaned.replaceAll(_seasonPattern, '');
    if (normalizedMediaType == 'tv') {
      cleaned = cleaned.replaceAll(_trailingEpPattern, '');
    }
    cleaned = DownloadItem.sanitizeDisplayTitle(cleaned);
    return cleaned.trim().isEmpty
        ? DownloadItem.sanitizeDisplayTitle(title)
        : cleaned.trim();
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
        'vcloudUrl': vcloudUrl,
        'playUrl': playUrl,
        'playUrlSavedAt': playUrlSavedAt,
        'preferredQuality': preferredQuality,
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
      thumbnailUpdatedAt: (json['thumbnailUpdatedAt'] as num?)?.toInt(),
      vcloudUrl: json['vcloudUrl'] as String?,
      playUrl: json['playUrl'] as String?,
      playUrlSavedAt: (json['playUrlSavedAt'] as num?)?.toInt(),
      preferredQuality: json['preferredQuality'] as String?,
      timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
    );
  }

  factory WatchHistoryItem.fromSqliteRow(Map<String, dynamic> row) {
    final rawType = row['media_type']?.toString() ?? 'movie';
    final cleanMediaType = rawType.startsWith('tv:') ? 'tv' : rawType;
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
      vcloudUrl: row['vcloud_url'] as String?,
      playUrl: row['play_url'] as String?,
      playUrlSavedAt: (row['play_url_saved_at'] as num?)?.toInt(),
      preferredQuality: row['preferred_quality'] as String?,
      timestamp: updatedAt,
    );
  }
}

// ─── Provider ────────────────────────────────────────────────────────────────

class WatchHistoryNotifier extends StateNotifier<List<WatchHistoryItem>> {
  static const _storageKey = 'daniewatch_watch_history';
  static const _maxItems = 25;

  final int Function() _clock;
  final Future<Map<String, String>> Function(String vcloudUrl)?
      _vcloudExtractorOverride;
  final Future<Map<String, String>> Function({
    required int tmdbId,
    required String mediaType,
    required String title,
    int? season,
    int? episode,
  })? _resolutionMapFetcherOverride;

  Timer? _expiryCheckTimer;
  bool _isLoaded = false;
  late final Future<void> _loadFuture = _loadFromStorage();

  WatchHistoryNotifier({
    int Function()? clock,
    Future<Map<String, String>> Function(String vcloudUrl)?
        vcloudExtractorOverride,
    Future<Map<String, String>> Function({
      required int tmdbId,
      required String mediaType,
      required String title,
      int? season,
      int? episode,
    })? resolutionMapFetcherOverride,
    bool enablePeriodicExpiryCheck = true,
  })  : _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch),
        _vcloudExtractorOverride = vcloudExtractorOverride,
        _resolutionMapFetcherOverride = resolutionMapFetcherOverride,
        super([]) {
    _loadFuture;
    if (enablePeriodicExpiryCheck) {
      _expiryCheckTimer = Timer.periodic(
        const Duration(seconds: 60),
        (_) => unawaited(purgeExpiredDirectLinks()),
      );
    }
  }

  @override
  void dispose() {
    _expiryCheckTimer?.cancel();
    super.dispose();
  }

  Future<void> ensureLoaded() => _loadFuture;

  WatchHistoryItem _mergeDuplicatePair(
    WatchHistoryItem a,
    WatchHistoryItem b,
  ) {
    final primary = a.timestamp >= b.timestamp ? a : b;
    final secondary = identical(primary, a) ? b : a;

    String? bestThumb = primary.thumbnailPath;
    int? bestThumbUpdated = primary.thumbnailUpdatedAt;
    if ((bestThumb == null || bestThumb.isEmpty) &&
        secondary.thumbnailPath != null &&
        secondary.thumbnailPath!.isNotEmpty) {
      bestThumb = secondary.thumbnailPath;
      bestThumbUpdated = secondary.thumbnailUpdatedAt ?? secondary.timestamp;
    }

    final mergedVcloud =
        (primary.vcloudUrl != null && primary.vcloudUrl!.isNotEmpty)
            ? primary.vcloudUrl
            : secondary.vcloudUrl;

    final useSecondaryPlay =
        (secondary.playUrl != null && secondary.playUrl!.isNotEmpty) &&
            ((primary.playUrl == null || primary.playUrl!.isEmpty) ||
                (secondary.playUrlSavedAt ?? 0) >
                    (primary.playUrlSavedAt ?? 0));
    final mergedPlayUrl =
        useSecondaryPlay ? secondary.playUrl : primary.playUrl;
    final mergedPlaySavedAt =
        useSecondaryPlay ? secondary.playUrlSavedAt : primary.playUrlSavedAt;

    return primary.copyWith(
      episodeTitle: primary.episodeTitle ?? secondary.episodeTitle,
      posterUrl: primary.posterUrl ?? secondary.posterUrl,
      thumbnailUrl: primary.thumbnailUrl ?? secondary.thumbnailUrl,
      backdropUrl: primary.backdropUrl ?? secondary.backdropUrl,
      thumbnailPath: bestThumb,
      thumbnailUpdatedAt: bestThumbUpdated,
      vcloudUrl: mergedVcloud,
      playUrl: mergedPlayUrl,
      playUrlSavedAt: mergedPlaySavedAt,
      preferredQuality: primary.preferredQuality ?? secondary.preferredQuality,
    );
  }

  Future<void> _loadFromStorage() async {
    try {
      final now = _clock();
      // Purge expired SQLite direct stream links (`>= 1h`) upfront while preserving `vcloud_url`
      await AppDatabase.instance.purgeExpiredContinueWatchingPlayUrls(
        nowMs: now,
      );

      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      final mergedList = <WatchHistoryItem>[];
      final supersededDuplicates = <WatchHistoryItem>[];
      bool dedupedAny = false;

      void mergeCandidate(WatchHistoryItem incoming) {
        final existingIdx =
            mergedList.indexWhere((e) => e.isSameEntryAs(incoming));
        if (existingIdx == -1) {
          mergedList.add(incoming);
          return;
        }
        final existing = mergedList[existingIdx];
        final merged = _mergeDuplicatePair(existing, incoming);
        mergedList[existingIdx] = merged;
        if (existing.uniqueKey != incoming.uniqueKey) {
          dedupedAny = true;
          final dropped =
              merged.uniqueKey == existing.uniqueKey ? incoming : existing;
          supersededDuplicates.add(dropped);
        }
      }

      if (raw != null && raw.isNotEmpty) {
        final List<dynamic> decoded = jsonDecode(raw);
        for (final entry in decoded.whereType<Map>()) {
          final item =
              WatchHistoryItem.fromJson(Map<String, dynamic>.from(entry));
          if (item.tmdbId > 0) {
            mergeCandidate(item);
          }
        }
      }

      // Enrich / hydrate from SQLite `continue_watching` table
      final sqlRows = await AppDatabase.instance.getContinueWatchingEntries(
        limit: _maxItems,
      );
      for (final row in sqlRows) {
        final sqlItem = WatchHistoryItem.fromSqliteRow(row);
        if (sqlItem.tmdbId <= 0) continue;
        final hasMatch = mergedList.any((e) => e.isSameEntryAs(sqlItem));
        if (!hasMatch) {
          if (!sqlItem.isFinished && sqlItem.currentTime >= 3) {
            mergedList.add(sqlItem);
          }
        } else {
          mergeCandidate(sqlItem);
        }
      }

      bool purgedAny = false;
      final cleanedItems = <WatchHistoryItem>[];
      final sqlCleanupFutures = <Future<void>>[];

      for (final item in mergedList) {
        if (item.shouldPurgeDirectPlayUrl(nowMs: now)) {
          purgedAny = true;
          cleanedItems.add(item.copyWith(clearPlayUrl: true));
          sqlCleanupFutures.add(
            AppDatabase.instance.clearContinueWatchingPlayUrl(
              item.tmdbId,
              mediaType: item.mediaType,
              season: item.season,
              episode: item.episode,
            ),
          );
        } else {
          cleanedItems.add(item);
        }
      }

      cleanedItems.sort((a, b) => b.timestamp.compareTo(a.timestamp));
      final nextState = cleanedItems.take(_maxItems).toList();
      final keptKeys = {for (final e in nextState) e.uniqueKey};

      for (final dup in supersededDuplicates) {
        if (!keptKeys.contains(dup.uniqueKey)) {
          _deleteLocalThumbnailIfUnused(dup.thumbnailPath, nextState);
          sqlCleanupFutures.add(
            AppDatabase.instance.removeContinueWatchingEntry(
              dup.tmdbId,
              mediaType: dup.mediaType,
              season: dup.season,
              episode: dup.episode,
            ),
          );
        }
      }

      _isLoaded = true;
      state = nextState;

      if (purgedAny || dedupedAny) {
        await Future.wait([
          _persistToStorage(nextState),
          ...sqlCleanupFutures,
        ]);
      }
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
      vcloudUrl: item.vcloudUrl,
      playUrl: item.playUrl,
      playUrlSavedAt: item.playUrlSavedAt,
      preferredQuality: item.preferredQuality,
      progressSeconds: item.currentTime.round(),
      totalSeconds: item.duration.round(),
      updatedAt: item.timestamp,
    );
  }

  /// Actively clears any direct `playUrl` whose age is `>= 1 hour` (3,600,000 ms)
  /// across both in-memory state, SharedPreferences, and SQLite, while keeping
  /// permanent `vcloudUrl` links intact.
  Future<int> purgeExpiredDirectLinks({int? nowMs}) async {
    if (!_isLoaded) {
      await _loadFuture;
    }
    final now = nowMs ?? _clock();
    int purgedCount = 0;
    final nextState = <WatchHistoryItem>[];
    final sqlClearFutures = <Future<void>>[];

    for (final item in state) {
      if (item.shouldPurgeDirectPlayUrl(nowMs: now)) {
        purgedCount++;
        nextState.add(item.copyWith(clearPlayUrl: true));
        sqlClearFutures.add(
          AppDatabase.instance.clearContinueWatchingPlayUrl(
            item.tmdbId,
            mediaType: item.mediaType,
            season: item.season,
            episode: item.episode,
          ),
        );
      } else {
        nextState.add(item);
      }
    }

    if (purgedCount > 0) {
      state = nextState;
      await Future.wait([
        _persistToStorage(nextState),
        ...sqlClearFutures,
        AppDatabase.instance.purgeExpiredContinueWatchingPlayUrls(nowMs: now),
      ]);
    } else {
      await AppDatabase.instance.purgeExpiredContinueWatchingPlayUrls(
        nowMs: now,
      );
    }
    return purgedCount;
  }

  /// Synchronously inspects [item] (and the matching item in `state`) when
  /// reading/tapping a Continue Watching card; if `playUrl` is `>= 1 hour` old,
  /// clears `playUrl` immediately in memory + schedules SQLite/SharedPreferences
  /// cleanup while preserving `vcloudUrl`.
  WatchHistoryItem purgeItemIfExpiredSync(
    WatchHistoryItem item, {
    int? nowMs,
  }) {
    final now = nowMs ?? _clock();
    WatchHistoryItem current = item;
    for (final existing in state) {
      if (existing.uniqueKey == item.uniqueKey ||
          existing.legacyKey == item.legacyKey) {
        current = existing;
        break;
      }
    }

    if (!current.shouldPurgeDirectPlayUrl(nowMs: now)) {
      return current;
    }

    final cleaned = current.copyWith(clearPlayUrl: true);
    state = [
      for (final existing in state)
        if (existing.uniqueKey == current.uniqueKey ||
            existing.legacyKey == current.legacyKey)
          cleaned
        else
          existing,
    ];

    unawaited(_persistToStorage(state));
    unawaited(
      AppDatabase.instance.clearContinueWatchingPlayUrl(
        cleaned.tmdbId,
        mediaType: cleaned.mediaType,
        season: cleaned.season,
        episode: cleaned.episode,
      ),
    );
    return cleaned;
  }

  /// Async variant of [purgeItemIfExpiredSync] that awaits SQLite & storage writes.
  Future<WatchHistoryItem> checkAndPurgeExpiredItem(
    WatchHistoryItem item, {
    int? nowMs,
  }) async {
    if (!_isLoaded) {
      await _loadFuture;
    }
    final now = nowMs ?? _clock();
    WatchHistoryItem current = item;
    for (final existing in state) {
      if (existing.uniqueKey == item.uniqueKey ||
          existing.legacyKey == item.legacyKey) {
        current = existing;
        break;
      }
    }

    if (!current.shouldPurgeDirectPlayUrl(nowMs: now)) {
      return current;
    }

    final cleaned = current.copyWith(clearPlayUrl: true);
    final nextState = [
      for (final existing in state)
        if (existing.uniqueKey == current.uniqueKey ||
            existing.legacyKey == current.legacyKey)
          cleaned
        else
          existing,
    ];
    state = nextState;

    await Future.wait([
      _persistToStorage(nextState),
      AppDatabase.instance.clearContinueWatchingPlayUrl(
        cleaned.tmdbId,
        mediaType: cleaned.mediaType,
        season: cleaned.season,
        episode: cleaned.episode,
      ),
    ]);
    return cleaned;
  }

  /// Persists a freshly extracted direct [playUrl] + [savedAtMs] timestamp
  /// (valid for the next 1 hour) and optional [vcloudUrl] to memory,
  /// SharedPreferences, and SQLite.
  Future<void> updateDirectPlayUrl({
    required int tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    required String playUrl,
    int? savedAtMs,
    String? vcloudUrl,
    String? preferredQuality,
  }) async {
    if (!_isLoaded) {
      await _loadFuture;
    }
    final savedAt = savedAtMs ?? _clock();
    final targetNormType =
        (mediaType == 'tv' || mediaType == 'series') ? 'tv' : mediaType;
    final targetKey =
        (targetNormType == 'tv' && season != null && episode != null)
            ? 'tv-$tmdbId-$season-$episode'
            : '$targetNormType-$tmdbId';

    bool matchedAny = false;
    final nextState = [
      for (final existing in state)
        if (existing.uniqueKey == targetKey)
          (() {
            matchedAny = true;
            return existing.copyWith(
              playUrl: playUrl,
              playUrlSavedAt: savedAt,
              vcloudUrl: (vcloudUrl != null && vcloudUrl.isNotEmpty)
                  ? vcloudUrl
                  : existing.vcloudUrl,
              preferredQuality: preferredQuality ?? existing.preferredQuality,
            );
          })()
        else
          existing,
    ];

    if (matchedAny) {
      state = nextState;
      await _persistToStorage(nextState);
    }

    await AppDatabase.instance.updateContinueWatchingPlayUrl(
      tmdbId,
      mediaType: mediaType,
      season: season,
      episode: episode,
      playUrl: playUrl,
      playUrlSavedAt: savedAt,
      vcloudUrl: vcloudUrl,
      preferredQuality: preferredQuality,
    );
  }

  /// Resolves a playable direct stream URL for [item]:
  /// - If [playUrl] is non-null and `< 1 hour` old (and [forceReExtract] is false):
  ///   returns [playUrl] immediately without re-extracting.
  /// - If [playUrl] is `>= 1 hour` old (or null, or [forceReExtract] is true):
  ///   actively clears expired `play_url` in SQLite & memory, then uses
  ///   `VcloudExtractorService` on [vcloudUrl] (preferring FSLv2 > FSL and
  ///   honoring [preferredQuality]), persists the newly extracted `play_url` +
  ///   fresh `play_url_saved_at` timestamp for the next 1 hour, and returns it.
  Future<String?> resolveOrExtractPlayUrl(
    WatchHistoryItem item, {
    DefaultWatchQuality? preferredQuality,
    bool forceReExtract = false,
  }) async {
    if (!_isLoaded) {
      await _loadFuture;
    }

    final checked = await checkAndPurgeExpiredItem(item);
    if (checked.isOfflineItem) {
      return checked.playUrl;
    }

    final now = _clock();
    if (!forceReExtract && checked.hasValidDirectPlayUrl(nowMs: now)) {
      return checked.playUrl;
    }

    if (forceReExtract && checked.playUrl != null) {
      final cleared = checked.copyWith(clearPlayUrl: true);
      final nextState = [
        for (final existing in state)
          if (existing.uniqueKey == checked.uniqueKey) cleared else existing,
      ];
      state = nextState;
      await Future.wait([
        _persistToStorage(nextState),
        AppDatabase.instance.clearContinueWatchingPlayUrl(
          checked.tmdbId,
          mediaType: checked.mediaType,
          season: checked.season,
          episode: checked.episode,
        ),
      ]);
    }

    DefaultWatchQuality effQuality;
    try {
      effQuality = preferredQuality ??
          await PlaybackSettingsNotifier.loadSavedWatchQuality();
    } catch (_) {
      effQuality = preferredQuality ?? DefaultWatchQuality.defaultValue;
    }

    String? targetVcloudUrl = checked.vcloudUrl;
    String? chosenQualityLabel = checked.preferredQuality;

    // Honor DefaultWatchQuality if user switched preferred quality or vcloudUrl is missing
    final wantsSpecificQuality = !effQuality.isAuto;
    final storedMatchesQuality = chosenQualityLabel != null &&
        PlaybackQualityHelper.normalizeQualityLabel(chosenQualityLabel)
                .toLowerCase() ==
            effQuality.shortLabel.toLowerCase();

    if ((targetVcloudUrl == null || targetVcloudUrl.isEmpty) ||
        (wantsSpecificQuality && !storedMatchesQuality)) {
      try {
        final fetchFn = _resolutionMapFetcherOverride ??
            ({
              required int tmdbId,
              required String mediaType,
              required String title,
              int? season,
              int? episode,
            }) =>
                VcloudExtractorService().fetchResolutionLinksMap(
                  tmdbId: tmdbId,
                  mediaType: mediaType,
                  title: title,
                  season: season,
                  episode: episode,
                );

        final resMap = await fetchFn(
          tmdbId: checked.tmdbId,
          mediaType: checked.normalizedMediaType,
          title: checked.cleanTitle,
          season: checked.season,
          episode: checked.episode,
        ).timeout(const Duration(seconds: 4), onTimeout: () => const {});

        if (resMap.isNotEmpty) {
          final ranked = PlaybackQualityHelper.rankResolutionMap(
            resMap,
            preferredQuality: effQuality.value,
          );
          if (ranked.isNotEmpty) {
            targetVcloudUrl = ranked.first.value;
            chosenQualityLabel =
                PlaybackQualityHelper.normalizeQualityLabel(ranked.first.key);
          }
        }
      } catch (e) {
        debugPrint('[WatchHistory] Resolution map lookup fallback: $e');
      }
    }

    targetVcloudUrl ??= checked.vcloudUrl;
    if (targetVcloudUrl == null || targetVcloudUrl.trim().isEmpty) {
      return null;
    }

    String? freshPlayUrl = await _extractBestOnlineDirectLink(targetVcloudUrl);
    if (freshPlayUrl == null || freshPlayUrl.isEmpty) {
      return null;
    }

    final savedAt = _clock();
    await updateDirectPlayUrl(
      tmdbId: checked.tmdbId,
      mediaType: checked.mediaType,
      season: checked.season,
      episode: checked.episode,
      playUrl: freshPlayUrl,
      savedAtMs: savedAt,
      vcloudUrl: targetVcloudUrl,
      preferredQuality: chosenQualityLabel,
    );

    return freshPlayUrl;
  }

  /// Extracts a direct streamable URL from [vcloudUrl], strictly preferring
  /// FSLv2 (`Server 2`) > FSL (`Server 1`) > PixelServer / FastDL and NEVER 10Gbps.
  Future<String?> _extractBestOnlineDirectLink(String vcloudUrl) async {
    try {
      final extractor = _vcloudExtractorOverride ??
          (String url) => VcloudExtractorService().extractVcloud(url);
      final servers = await extractor(vcloudUrl);

      final s2 = servers['Server 2']?.trim();
      if (s2 != null &&
          s2.isNotEmpty &&
          WatchHistoryItem.isDirectStreamUrl(s2)) {
        return s2;
      }

      final s1 = servers['Server 1']?.trim();
      if (s1 != null &&
          s1.isNotEmpty &&
          WatchHistoryItem.isDirectStreamUrl(s1)) {
        return s1;
      }

      final px = servers['PixelServer']?.trim();
      if (px != null &&
          px.isNotEmpty &&
          WatchHistoryItem.isDirectStreamUrl(px)) {
        return px;
      }
    } catch (e) {
      debugPrint('[WatchHistory] VCloudExtractor error for $vcloudUrl: $e');
    }

    if (_vcloudExtractorOverride != null) {
      return null;
    }

    try {
      final siteRes =
          await SitePostExtractor.instance.resolveVcloudStream(vcloudUrl);
      final candidate = siteRes.fslv2Url ??
          siteRes.fslUrl ??
          siteRes.onlineStreamUrl;
      if (candidate != null &&
          candidate.isNotEmpty &&
          WatchHistoryItem.isDirectStreamUrl(candidate)) {
        return candidate;
      }
    } catch (e) {
      debugPrint('[WatchHistory] SitePostExtractor fallback error: $e');
    }

    return null;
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

    final matchedPrevious = <WatchHistoryItem>[];
    for (final existing in state) {
      if (existing.isSameEntryAs(item)) {
        matchedPrevious.add(existing);
      }
    }
    WatchHistoryItem? previous;
    if (matchedPrevious.isNotEmpty) {
      previous = matchedPrevious.reduce((a, b) => _mergeDuplicatePair(a, b));
    }

    if (item.isFinished) {
      final filtered =
          state.where((existing) => !existing.isSameEntryAs(item)).toList();
      if (filtered.length != state.length) {
        state = filtered;
        for (final prev in matchedPrevious) {
          _deleteLocalThumbnailIfUnused(prev.thumbnailPath, filtered);
        }
        _deleteLocalThumbnailIfUnused(item.thumbnailPath, filtered);
        await Future.wait([
          _persistToStorage(filtered),
          AppDatabase.instance.removeContinueWatchingEntry(
            item.tmdbId,
            mediaType: item.mediaType,
            season: item.season,
            episode: item.episode,
          ),
          for (final prev in matchedPrevious)
            if (prev.uniqueKey != key)
              AppDatabase.instance.removeContinueWatchingEntry(
                prev.tmdbId,
                mediaType: prev.mediaType,
                season: prev.season,
                episode: prev.episode,
              ),
        ]);
      }
      return;
    }

    // Save watches of >= 3 seconds so brief test/preview sessions also appear cleanly
    if (item.currentTime < 3) return;

    final now = _clock();

    // Never lose permanent raw VCloud URL if previously known
    final effectiveVcloudUrl =
        (item.vcloudUrl != null && item.vcloudUrl!.trim().isNotEmpty)
            ? item.vcloudUrl!.trim()
            : previous?.vcloudUrl;

    // Sanitize playUrl: allow offline local paths or valid HTTP direct stream URLs
    String? effectivePlayUrl;
    int? effectivePlayUrlSavedAt;

    if (item.isOfflineItem) {
      effectivePlayUrl = item.playUrl;
      effectivePlayUrlSavedAt = item.playUrlSavedAt ?? item.timestamp;
    } else if (WatchHistoryItem.isDirectStreamUrl(item.playUrl)) {
      effectivePlayUrl = item.playUrl!.trim();
      effectivePlayUrlSavedAt = item.playUrlSavedAt ?? now;
    } else if (previous != null && previous.hasValidDirectPlayUrl(nowMs: now)) {
      effectivePlayUrl = previous.playUrl;
      effectivePlayUrlSavedAt = previous.playUrlSavedAt;
    }

    final keepPreviousThumb =
        (item.thumbnailPath == null || item.thumbnailPath!.isEmpty) &&
            previous?.thumbnailPath != null &&
            previous!.thumbnailPath!.isNotEmpty;

    final mergedItem = WatchHistoryItem(
      tmdbId: item.tmdbId,
      mediaType: item.mediaType,
      title: item.title,
      season: item.season,
      episode: item.episode,
      episodeTitle: item.episodeTitle ?? previous?.episodeTitle,
      currentTime: item.currentTime,
      duration: item.duration,
      posterUrl: item.posterUrl ?? previous?.posterUrl,
      thumbnailUrl: item.thumbnailUrl ?? previous?.thumbnailUrl,
      backdropUrl: item.backdropUrl ?? previous?.backdropUrl,
      thumbnailPath:
          keepPreviousThumb ? previous.thumbnailPath : item.thumbnailPath,
      thumbnailUpdatedAt: keepPreviousThumb
          ? previous.thumbnailUpdatedAt
          : item.thumbnailUpdatedAt,
      vcloudUrl: effectiveVcloudUrl,
      playUrl: effectivePlayUrl,
      playUrlSavedAt: effectivePlayUrlSavedAt,
      preferredQuality: item.preferredQuality ?? previous?.preferredQuality,
      timestamp: item.timestamp,
    );

    final updated = <WatchHistoryItem>[mergedItem];
    for (final existing in state) {
      if (!existing.isSameEntryAs(item)) {
        if (existing.shouldPurgeDirectPlayUrl(nowMs: now)) {
          updated.add(existing.copyWith(clearPlayUrl: true));
        } else {
          updated.add(existing);
        }
      }
    }
    updated.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    final nextState = updated.take(_maxItems).toList();
    state = nextState;

    final staleDuplicateRows = matchedPrevious
        .where((prev) => prev.uniqueKey != key)
        .toList();
    for (final dup in staleDuplicateRows) {
      _deleteLocalThumbnailIfUnused(dup.thumbnailPath, nextState);
    }

    await Future.wait([
      _persistToStorage(nextState),
      _persistItemToSqlite(mergedItem),
      for (final dup in staleDuplicateRows)
        AppDatabase.instance.removeContinueWatchingEntry(
          dup.tmdbId,
          mediaType: dup.mediaType,
          season: dup.season,
          episode: dup.episode,
        ),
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
