import 'dart:async';
import 'package:flutter/foundation.dart';
import 'dynamic_urls.dart';
import 'site_post_extractor.dart';

/// Represents a single episode (or episode range / complete pack) of a TV series
/// with all its discovered V-Cloud links across multiple qualities (480p, 720p, 1080p, 2160p/4K).
class SeriesVcloudEpisode {
  final int seasonNumber;
  final int episodeNumber;
  final String title;
  final int? rangeStart;
  final int? rangeEnd;
  final bool isComplete;
  String? thumbnailUrl;

  /// Map of quality -> V-Cloud URL
  final Map<String, String> vcloudUrls;

  /// Alternative fallback URLs (e.g. FastDL mirrors if V-Cloud is unreachable)
  final Map<String, List<String>> alternativeUrls;

  /// Exact file sizes per quality (e.g. {'720p': '477.72 MB', '1080p': '1.1 GB'})
  final Map<String, String> exactSizes;

  /// Cached direct stream results resolved on-demand when user plays or downloads
  final Map<String, VcloudStreamResult> resolvedStreams;

  SeriesVcloudEpisode({
    required this.seasonNumber,
    required this.episodeNumber,
    required this.title,
    this.rangeStart,
    this.rangeEnd,
    this.isComplete = false,
    this.thumbnailUrl,
    Map<String, String>? vcloudUrls,
    Map<String, List<String>>? alternativeUrls,
    Map<String, String>? exactSizes,
    Map<String, VcloudStreamResult>? resolvedStreams,
  })  : vcloudUrls = vcloudUrls ?? {},
        alternativeUrls = alternativeUrls ?? {},
        exactSizes = exactSizes ?? {},
        resolvedStreams = resolvedStreams ?? {};

  /// Returns the primary V-Cloud URL for a quality, or null.
  String? getVcloudUrl(String quality) => vcloudUrls[quality.toLowerCase()];

  /// Check if any V-Cloud URL exists for this episode.
  bool get hasAnyVcloudUrl => vcloudUrls.isNotEmpty;

  /// Preferred default quality: 720p > 480p > 1080p > any available
  String? get bestQuality {
    if (vcloudUrls.containsKey('720p')) return '720p';
    if (vcloudUrls.containsKey('480p')) return '480p';
    if (vcloudUrls.containsKey('1080p')) return '1080p';
    return vcloudUrls.keys.firstOrNull;
  }

  /// Convert this V-Cloud episode to a NextdriveEpisode model for UI consumption
  NextdriveEpisode toNextdriveEpisode({String defaultQuality = '720p'}) {
    final primaryQuality = vcloudUrls.containsKey(defaultQuality.toLowerCase())
        ? defaultQuality.toLowerCase()
        : (bestQuality ?? '720p');
    final primaryUrl =
        vcloudUrls[primaryQuality] ?? (vcloudUrls.values.firstOrNull ?? '');
    return NextdriveEpisode(
      index: episodeNumber,
      title: title,
      episodeNumber: (rangeStart == null && !isComplete) ? episodeNumber : null,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      isComplete: isComplete,
      vcloudUrl: primaryUrl,
      alternativeUrls: alternativeUrls[primaryQuality] ?? [],
      thumbnailUrl: thumbnailUrl,
      exactSize: exactSizes[primaryQuality],
      preResolvedStream: resolvedStreams[primaryQuality],
      otherResolutions: Map<String, String>.from(vcloudUrls),
      otherResolutionSizes: Map<String, String>.from(exactSizes),
    );
  }

  @override
  String toString() =>
      'SeriesVcloudEpisode(S$seasonNumber E$episodeNumber, "$title", qualities: ${vcloudUrls.keys.toList()})';
}

/// In-memory repository that manages all discovered seasons and episodes V-Cloud links
/// across all post button types (G-Direct, Instant, V-Cloud, Episode Links, Download Now, etc.).
class SeriesVcloudRepository {
  static final SeriesVcloudRepository instance =
      SeriesVcloudRepository._internal();
  SeriesVcloudRepository._internal();

  static const int _maxCachedSeries = 30;

  /// Cache: normalized postUrl -> `Map<int seasonNumber, Map<int episodeKey, SeriesVcloudEpisode>>`
  final Map<String, Map<int, Map<int, SeriesVcloudEpisode>>> _seriesCache = {};

  /// Tracks ongoing background crawling futures so concurrent callers await the in-flight crawl
  final Map<String, Future<void>> _crawlingFutures = {};

  /// Stream controller to notify UI when new seasons or qualities finish crawling
  final StreamController<String> _updatesController =
      StreamController<String>.broadcast();
  Stream<String> get updatesStream => _updatesController.stream;

  static String _normKey(String postKey) =>
      postKey.isEmpty ? postKey : DynamicUrls.rewriteSiteUrl(postKey);

  /// Check whether a season has any extracted episodes in memory
  bool hasSeason(String postKey, int seasonNumber) {
    final epMap = _seriesCache[_normKey(postKey)]?[seasonNumber] ??
        _seriesCache[postKey]?[seasonNumber];
    return epMap != null && epMap.isNotEmpty;
  }

  /// Get all episodes for a specific season, sorted chronologically
  List<SeriesVcloudEpisode> getEpisodesForSeason(
      String postKey, int seasonNumber) {
    final seasonsMap = _seriesCache[_normKey(postKey)] ?? _seriesCache[postKey];
    if (seasonsMap == null) return [];
    final epMap = seasonsMap[seasonNumber];
    if (epMap == null) return [];
    final sortedEps = epMap.values.toList()
      ..sort((a, b) {
        if (a.isComplete != b.isComplete) return a.isComplete ? 1 : -1;
        return a.episodeNumber.compareTo(b.episodeNumber);
      });
    return sortedEps;
  }

  /// Get a specific episode by season and episode number (or range containing it)
  SeriesVcloudEpisode? getEpisode(
      String postKey, int seasonNumber, int episodeNumber) {
    final epMap = _seriesCache[_normKey(postKey)]?[seasonNumber] ??
        _seriesCache[postKey]?[seasonNumber];
    if (epMap == null) return null;
    final exact = epMap[episodeNumber];
    if (exact != null) return exact;
    for (final ep in epMap.values) {
      if (ep.rangeStart != null &&
          ep.rangeEnd != null &&
          episodeNumber >= ep.rangeStart! &&
          episodeNumber <= ep.rangeEnd!) {
        return ep;
      }
    }
    return epMap.values.where((e) => e.isComplete).firstOrNull;
  }

  /// Check if a URL is a V-Cloud / HubCloud link (domain-agnostic: matches any TLD)
  static bool isVcloudLink(String url) {
    if (url.isEmpty) return false;
    final l = url.toLowerCase();
    if (l.contains('telegram') ||
        l.contains('t.me') ||
        l.contains('facebook') ||
        l.contains('twitter') ||
        l.contains('.fans') ||
        l.contains('signup') ||
        l.contains('whatsapp')) {
      return false;
    }
    return l.contains('vcloud') ||
        l.contains('v-cloud') ||
        l.contains('hubcloud');
  }

  /// Store an extracted episode link for a given quality
  void storeEpisodeLink({
    required String postKey,
    required int seasonNumber,
    required int episodeNumber,
    required String title,
    required String quality,
    required String vcloudUrl,
    int? rangeStart,
    int? rangeEnd,
    bool isComplete = false,
    List<String>? alternativeUrls,
    String? thumbnailUrl,
  }) {
    if (vcloudUrl.isEmpty) return;
    final normPost = _normKey(postKey);
    final q = quality.toLowerCase().trim();
    if (!_seriesCache.containsKey(normPost) &&
        _seriesCache.length >= _maxCachedSeries) {
      _seriesCache.remove(_seriesCache.keys.first);
    }
    final seasons = _seriesCache.putIfAbsent(normPost, () => {});
    final episodes = seasons.putIfAbsent(seasonNumber, () => {});

    // Use a collision-free canonical key: single episodeNumber > rangeStart > 9999 (complete)
    final canonicalKey = isComplete ? 9999 : (rangeStart ?? episodeNumber);

    var ep = episodes[canonicalKey];
    if (ep == null) {
      ep = SeriesVcloudEpisode(
        seasonNumber: seasonNumber,
        episodeNumber: canonicalKey,
        title: title,
        rangeStart: rangeStart,
        rangeEnd: rangeEnd,
        isComplete: isComplete,
        thumbnailUrl: thumbnailUrl,
      );
      episodes[canonicalKey] = ep;
    }

    final isNewVcloud = isVcloudLink(vcloudUrl);
    final existingUrl = ep.vcloudUrls[q];
    final isExistingVcloud = existingUrl != null && isVcloudLink(existingUrl);

    if (existingUrl == null || (isNewVcloud && !isExistingVcloud)) {
      ep.vcloudUrls[q] = vcloudUrl;
      if (existingUrl != null && existingUrl != vcloudUrl) {
        ep.alternativeUrls.putIfAbsent(q, () => []).add(existingUrl);
      }
    } else if (existingUrl != vcloudUrl) {
      final altList = ep.alternativeUrls.putIfAbsent(q, () => []);
      if (!altList.contains(vcloudUrl)) {
        altList.add(vcloudUrl);
      }
    }

    if (alternativeUrls != null) {
      for (final alt in alternativeUrls) {
        if (alt.isNotEmpty &&
            !ep.alternativeUrls.putIfAbsent(q, () => []).contains(alt) &&
            alt != ep.vcloudUrls[q]) {
          ep.alternativeUrls[q]!.add(alt);
        }
      }
    }

    if (thumbnailUrl != null &&
        (ep.thumbnailUrl == null || ep.thumbnailUrl!.isEmpty)) {
      ep.thumbnailUrl = thumbnailUrl;
    }
  }

  /// Crawls all non-batch buttons on the post detail page and extracts all episodes'
  /// V-Cloud links for all seasons and all qualities (720p, 480p, 1080p, etc.).
  Future<void> crawlAllSeasonsVcloud({
    required String postUrl,
    int? prioritySeason,
    String? posterUrl,
  }) {
    if (postUrl.isEmpty) return Future.value();
    final normUrl = _normKey(postUrl);
    final existing = _crawlingFutures[normUrl];
    if (existing != null) {
      debugPrint(
          '[SeriesVcloudRepository] Joining in-flight crawl for $normUrl');
      return existing;
    }
    final future = _doCrawlAllSeasonsVcloud(
      postUrl: normUrl,
      prioritySeason: prioritySeason,
      posterUrl: posterUrl,
    ).whenComplete(() => _crawlingFutures.remove(normUrl));
    _crawlingFutures[normUrl] = future;
    return future;
  }

  Future<void> _doCrawlAllSeasonsVcloud({
    required String postUrl,
    int? prioritySeason,
    String? posterUrl,
  }) async {
    try {
      debugPrint(
          '[SeriesVcloudRepository] Starting universal V-Cloud extraction for $postUrl');
      final extractor = SitePostExtractor.instance;
      final buttons = await extractor.extractPostButtons(postUrl);
      if (buttons.isEmpty) return;

      final nonBatchButtons = buttons.where((b) => !b.isBatchZip).toList();
      if (nonBatchButtons.isEmpty) return;

      final allSeasonNums = <int>{
        for (final b in nonBatchButtons)
          if (b.seasonNumber > 0) b.seasonNumber,
      }.toList()
        ..sort();
      if (allSeasonNums.isEmpty) return;

      final pSeason = (prioritySeason != null &&
              allSeasonNums.contains(prioritySeason))
          ? prioritySeason
          : allSeasonNums.first;

      final orderedSeasons = <int>[pSeason];
      for (final s in allSeasonNums) {
        if (s != pSeason) orderedSeasons.add(s);
      }

      for (final sNum in orderedSeasons) {
        final groups = extractor.getSeasonQualityButtonGroups(buttons, sNum);
        if (groups.isEmpty) continue;

        final allForSeason = nonBatchButtons
            .where((b) => b.seasonNumber == sNum)
            .toList();

        await Future.wait(groups.entries.map((entry) async {
          final q = entry.key;
          final allForQ = allForSeason
              .where((b) => b.quality.toLowerCase() == q)
              .toList();
          try {
            final episodes = await extractor.extractEpisodesForQualityButtons(
              entry.value,
              allSeasonButtonsForQuality: allForQ,
            );
            for (final ep in episodes) {
              storeEpisodeLink(
                postKey: postUrl,
                seasonNumber: sNum,
                episodeNumber: ep.canonicalEpisodeKey,
                title: ep.title,
                quality: q,
                vcloudUrl: ep.vcloudUrl,
                rangeStart: ep.rangeStart,
                rangeEnd: ep.rangeEnd,
                isComplete: ep.isComplete,
                alternativeUrls: ep.alternativeUrls,
                thumbnailUrl: ep.thumbnailUrl ?? posterUrl,
              );
            }
          } catch (e) {
            debugPrint(
                '[SeriesVcloudRepository] Error extracting S$sNum [$q]: $e');
          }
        }));

        _updatesController.add(postUrl);
        debugPrint(
          '[SeriesVcloudRepository] Season $sNum V-Cloud links stored: '
          '${getEpisodesForSeason(postUrl, sNum).length} episodes',
        );
      }
    } catch (e) {
      debugPrint('[SeriesVcloudRepository] Error in crawlAllSeasonsVcloud: $e');
    }
  }

  /// Resolve direct stream link on-demand for playback
  Future<String?> resolvePlaybackStream({
    required String postKey,
    required int seasonNumber,
    required int episodeNumber,
    String? preferredQuality,
  }) async {
    final ep = getEpisode(postKey, seasonNumber, episodeNumber);
    if (ep == null || !ep.hasAnyVcloudUrl) return null;

    final quality = (preferredQuality != null &&
            ep.vcloudUrls.containsKey(preferredQuality.toLowerCase()))
        ? preferredQuality.toLowerCase()
        : ep.bestQuality!;

    final cachedStream = ep.resolvedStreams[quality];
    if (cachedStream?.canStreamOnline == true &&
        cachedStream?.onlineStreamUrl != null) {
      debugPrint(
          '[SeriesVcloudRepository] Returning cached online stream for S$seasonNumber E$episodeNumber [$quality]');
      return cachedStream!.onlineStreamUrl!;
    }

    final vcloudUrl = ep.vcloudUrls[quality]!;
    final alts = ep.alternativeUrls[quality];

    final res = await SitePostExtractor.instance.resolveVcloudStream(
      vcloudUrl,
      alternativeUrls: alts,
    );

    ep.resolvedStreams[quality] = res;
    if (res.fileSize != null && res.fileSize!.isNotEmpty) {
      ep.exactSizes[quality] = res.fileSize!;
    }

    if (res.canStreamOnline && res.onlineStreamUrl != null) {
      return res.onlineStreamUrl!;
    }
    return null;
  }
}
