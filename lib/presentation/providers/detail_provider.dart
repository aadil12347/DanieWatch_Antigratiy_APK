import 'dart:async';
import 'dart:collection';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/clients/tmdb_client.dart';
import '../../data/repositories/content_repository.dart';
import '../../domain/models/content_detail.dart';
import '../../domain/models/manifest_item.dart';
import '../../services/streaming_links_season_service.dart';
import '../../services/extraction/movie_site_scraper_service.dart';
import '../../services/extraction/site_post_extractor.dart';
import '../../services/extraction/series_vcloud_repository.dart';
import '../../services/google_sheets_catalog_service.dart';
import 'manifest_provider.dart';

// ─── Param Classes ───────────────────────────────────────────────────────────

class DetailParams {
  final int tmdbId;
  final String mediaType;

  const DetailParams({required this.tmdbId, required this.mediaType});

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DetailParams &&
          runtimeType == other.runtimeType &&
          tmdbId == other.tmdbId &&
          mediaType == other.mediaType;

  @override
  int get hashCode => tmdbId.hashCode ^ mediaType.hashCode;
}

class EpisodeParams {
  final int tmdbId;
  final int seasonNumber;
  final Map<String, List<String>>? seasonsData;
  final bool isAdmin;
  final List<int>? availableEpisodeNumbers;

  const EpisodeParams({
    required this.tmdbId,
    required this.seasonNumber,
    this.seasonsData,
    this.isAdmin = false,
    this.availableEpisodeNumbers,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EpisodeParams &&
          runtimeType == other.runtimeType &&
          tmdbId == other.tmdbId &&
          seasonNumber == other.seasonNumber &&
          _listEquals(availableEpisodeNumbers, other.availableEpisodeNumbers);

  static bool _listEquals(List<int>? a, List<int>? b) {
    if (a == null && b == null) return true;
    if (a == null || b == null) return false;
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      tmdbId.hashCode ^
      seasonNumber.hashCode ^
      (availableEpisodeNumbers?.length ?? 0).hashCode;
}

// ─── Bounded In-Memory TMDB Season Episode Metadata Cache ────────────────────

final LinkedHashMap<String, Map<int, TmdbEpisode>> _tmdbSeasonMetaCache =
    LinkedHashMap<String, Map<int, TmdbEpisode>>();
const int _maxSeasonMetaCacheEntries = 40;

void _cacheSeasonMeta(String key, Map<int, TmdbEpisode> episodes) {
  _tmdbSeasonMetaCache.remove(key);
  _tmdbSeasonMetaCache[key] = episodes;
  while (_tmdbSeasonMetaCache.length > _maxSeasonMetaCacheEntries) {
    _tmdbSeasonMetaCache.remove(_tmdbSeasonMetaCache.keys.first);
  }
}

Future<Map<int, TmdbEpisode>> _fetchOrGetCachedSeasonMeta(
  int tmdbId,
  int seasonNumber,
) async {
  if (!ManifestItem.isRealTmdbId(tmdbId)) return const {};
  final key = '${tmdbId}_$seasonNumber';
  final cached = _tmdbSeasonMetaCache[key];
  if (cached != null) return cached;

  try {
    final seasonJson =
        await TmdbClient.instance.getSeasonDetails(tmdbId, seasonNumber);
    if (seasonJson != null && seasonJson['episodes'] is List) {
      final map = <int, TmdbEpisode>{};
      for (final raw in seasonJson['episodes']) {
        if (raw is Map<String, dynamic>) {
          final ep = TmdbEpisode.fromJson(raw);
          if (ep.episodeNumber > 0) {
            map[ep.episodeNumber] = ep;
          }
        }
      }
      _cacheSeasonMeta(key, map);
      return map;
    }
  } catch (_) {}
  return const {};
}

/// Defers background pre-resolution until route entrance animations settle,
/// keeping low-end Android frame times smooth on page open.
void _scheduleDeferredPreResolve(List<NextdriveEpisode> episodes) {
  if (episodes.isEmpty) return;
  Future<void>.delayed(const Duration(milliseconds: 550), () {
    SitePostExtractor.instance
        .preResolveSeasonEpisodes(episodes)
        .catchError((Object e) {
      debugPrint('[detailProvider] Background pre-resolve error: $e');
    });
  });
}

// ─── Providers ───────────────────────────────────────────────────────────────

/// Main content detail — cached per tmdbId + mediaType
final detailProvider = FutureProvider.family<ContentDetail?, DetailParams>(
  (ref, params) async {
    return ContentRepository.instance.fetchContentDetail(
      params.tmdbId,
      mediaType: params.mediaType,
    );
  },
);

/// Episodes for selected season — refreshed on season change only
final episodesProvider =
    FutureProvider.family<List<EpisodeData>, EpisodeParams>(
  (ref, params) async {
    return ContentRepository.instance.fetchEpisodes(
      params.tmdbId.toString(),
      params.seasonNumber,
      seasonsData: params.seasonsData,
      isAdmin: params.isAdmin,
      availableEpisodeNumbers: params.availableEpisodeNumbers,
    );
  },
);

// ─── Streaming Season Map Provider ───────────────────────────────────────────

class StreamingSeasonParams {
  final int tmdbId;
  final String mediaType;
  final String title;

  const StreamingSeasonParams({
    required this.tmdbId,
    required this.mediaType,
    required this.title,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StreamingSeasonParams &&
          runtimeType == other.runtimeType &&
          tmdbId == other.tmdbId &&
          mediaType == other.mediaType &&
          title == other.title;

  @override
  int get hashCode => Object.hash(tmdbId, mediaType, title);
}

/// Fetches available seasons & episodes from the streaming links JSON.
/// Returns `Map<int, List<int>>` — seasonNumber → sorted episode numbers.
/// Returns empty map if no streaming JSON or no seasons in it.
final streamingSeasonMapProvider =
    FutureProvider.family<Map<int, List<int>>, StreamingSeasonParams>(
  (ref, params) async {
    return StreamingLinksSeasonService().fetchAvailableSeasons(
      tmdbId: params.tmdbId,
      mediaType: params.mediaType,
      title: params.title,
    );
  },
);

// ─── Site Post & Nextdrive Episode Providers ───────────────────────────────

class NextdriveEpisodeParams {
  final int tmdbId;
  final String title;
  final int seasonNumber;
  final String? postUrl;
  final String? posterUrl;

  const NextdriveEpisodeParams({
    required this.tmdbId,
    required this.title,
    required this.seasonNumber,
    this.postUrl,
    this.posterUrl,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is NextdriveEpisodeParams &&
          runtimeType == other.runtimeType &&
          tmdbId == other.tmdbId &&
          seasonNumber == other.seasonNumber &&
          title == other.title &&
          postUrl == other.postUrl;

  @override
  int get hashCode => Object.hash(tmdbId, seasonNumber, title, postUrl);
}

/// Fetches post buttons (seasons, Batch/Zip, episode links) for a detail item.
final sitePostButtonsProvider =
    FutureProvider.family<List<SitePostButton>, String>((ref, postUrl) async {
  if (postUrl.isEmpty) return [];
  return SitePostExtractor.instance.extractPostButtons(postUrl);
});

/// Fetches TMDB episode metadata (runtime, overview, stills) per season without
/// overwriting Nextdrive episode titles. Shares cache with [nextdriveEpisodesProvider].
final seasonEpisodeMetaProvider = FutureProvider.family<Map<int, TmdbEpisode>,
    ({int tmdbId, int seasonNumber})>(
  (ref, params) async {
    return _fetchOrGetCachedSeasonMeta(params.tmdbId, params.seasonNumber);
  },
);

/// Scoped, debounced V-Cloud crawl update tick for a single postUrl so
/// background crawling only refreshes episode pills instead of rebuilding the whole screen.
final vcloudPostUpdateTickProvider =
    StreamProvider.family<int, String>((ref, postUrl) {
  if (postUrl.isEmpty) {
    return const Stream<int>.empty();
  }
  final controller = StreamController<int>();
  Timer? debounceTimer;
  var tick = 0;

  final sub =
      SeriesVcloudRepository.instance.updatesStream.listen((updatedUrl) {
    if (updatedUrl != postUrl) return;
    debounceTimer?.cancel();
    debounceTimer = Timer(const Duration(milliseconds: 750), () {
      if (!controller.isClosed) {
        tick++;
        controller.add(tick);
      }
    });
  });

  ref.onDispose(() {
    debounceTimer?.cancel();
    sub.cancel();
    controller.close();
  });

  return controller.stream;
});

/// Fetches episodes directly from the Nextdrive episode selector page.
/// Titles are strictly preserved from Nextdrive (e.g. "Episode 1-5", "Season 01 Complete").
/// Only thumbnails/stills are fetched from TMDB.
final nextdriveEpisodesProvider =
    FutureProvider.family<List<NextdriveEpisode>, NextdriveEpisodeParams>(
  (ref, params) async {
    // 0. Fast-path: Check Google Sheets Catalog first for instant 0ms episodes!
    final catalog =
        await GoogleSheetsCatalogService.instance.getSeriesData(params.tmdbId);
    if (catalog != null && catalog.hasSeason(params.seasonNumber)) {
      debugPrint(
          '[detailProvider] Serving S${params.seasonNumber} from Google Sheets catalog instantly!');
      final episodes = catalog.getEpisodesForSeason(
        params.seasonNumber,
        posterUrl: params.posterUrl,
      );
      if (episodes.isNotEmpty) {
        _scheduleDeferredPreResolve(episodes);
        return episodes;
      }
    }

    // 1. Locate the post URL
    var postUrl = params.postUrl;
    if (postUrl == null || postUrl.isEmpty) {
      postUrl = await SitePostExtractor.instance.findPostUrl(
        title: params.title,
        tmdbId: params.tmdbId,
      );
    }
    if (postUrl == null || postUrl.isEmpty) {
      return [];
    }

    // Register postUrl in scraper service for subsequent playback and download lookups
    MovieSiteScraperService.instance.setPostUrl(params.tmdbId, postUrl);

    // Defer universal series crawling slightly so initial season fetch & UI transition stay snappy
    final resolvedPostUrl = postUrl;
    Future<void>.delayed(const Duration(milliseconds: 450), () {
      SeriesVcloudRepository.instance
          .crawlAllSeasonsVcloud(
        postUrl: resolvedPostUrl,
        prioritySeason: params.seasonNumber,
        posterUrl: params.posterUrl,
      )
          .catchError((Object e) {
        debugPrint('[detailProvider] Background series crawl error: $e');
      });
    });

    // Fast-path: Check if SeriesVcloudRepository already has episodes for this season in memory!
    if (SeriesVcloudRepository.instance
        .hasSeason(postUrl, params.seasonNumber)) {
      final cached = SeriesVcloudRepository.instance
          .getEpisodesForSeason(postUrl, params.seasonNumber);
      if (cached.isNotEmpty) {
        debugPrint(
            '[detailProvider] Returning ${cached.length} cached episodes for S${params.seasonNumber} in 0ms');
        final episodes = cached.map((e) => e.toNextdriveEpisode()).toList();
        _scheduleDeferredPreResolve(episodes);
        return episodes;
      }
    }

    // 2. Extract buttons from the post page
    final buttons =
        await SitePostExtractor.instance.extractPostButtons(postUrl);
    if (buttons.isEmpty) return [];

    // 3. Find all available quality buttons for this season (480p, 720p, 1080p, 2160p)
    final qualityButtons = SitePostExtractor.instance
        .getSeasonQualityButtons(buttons, params.seasonNumber);
    if (qualityButtons.isEmpty) {
      final fallbackBtn = SitePostExtractor.instance
          .getBestEpisodeButton(buttons, params.seasonNumber);
      if (fallbackBtn != null) {
        qualityButtons[fallbackBtn.quality.toLowerCase()] = fallbackBtn;
      }
    }
    if (qualityButtons.isEmpty) return [];

    // 4. Extract episodes from Nextdrive selector pages for all available qualities in parallel
    final Map<String, List<NextdriveEpisode>> qualityEpisodes = {};
    await Future.wait(qualityButtons.entries.map((entry) async {
      try {
        final eps = await SitePostExtractor.instance
            .extractNextdriveEpisodes(entry.value.href);
        if (eps.isNotEmpty) {
          qualityEpisodes[entry.key] = eps;
        }
      } catch (e) {
        debugPrint('[detailProvider] Error extracting ${entry.key}: $e');
      }
    }));

    if (qualityEpisodes.isEmpty) return [];

    // Primary list of episodes: prefer 720p > 480p > 1080p > first available
    final primaryQuality = qualityEpisodes.containsKey('720p')
        ? '720p'
        : (qualityEpisodes.containsKey('480p')
            ? '480p'
            : (qualityEpisodes.containsKey('1080p')
                ? '1080p'
                : qualityEpisodes.keys.first));
    final episodes = qualityEpisodes[primaryQuality]!;

    // Store in SeriesVcloudRepository and link all resolutions
    for (int i = 0; i < episodes.length; i++) {
      final ep = episodes[i];
      final epNum = ep.episodeNumber ?? ep.index;
      final otherRes = <String, String>{};
      final otherSizes = <String, String>{};

      for (final qEntry in qualityEpisodes.entries) {
        final q = qEntry.key;
        final matchedEp = qEntry.value.firstWhere(
          (e) => (e.episodeNumber ?? e.index) == epNum,
          orElse: () => (i < qEntry.value.length ? qEntry.value[i] : ep),
        );
        if (matchedEp.vcloudUrl.isNotEmpty) {
          otherRes[q] = matchedEp.vcloudUrl;
        }
        if (matchedEp.exactSize != null && matchedEp.exactSize!.isNotEmpty) {
          otherSizes[q] = matchedEp.exactSize!;
        }

        // Store into SeriesVcloudRepository for universal availability
        SeriesVcloudRepository.instance.storeEpisodeLink(
          postKey: postUrl,
          seasonNumber: params.seasonNumber,
          episodeNumber: epNum,
          title: ep.title,
          quality: q,
          vcloudUrl: matchedEp.vcloudUrl,
          alternativeUrls: matchedEp.alternativeUrls,
          thumbnailUrl: ep.thumbnailUrl ?? params.posterUrl,
        );
      }

      ep.otherResolutions = otherRes;
      if (otherSizes.isNotEmpty) {
        ep.otherResolutionSizes = otherSizes;
      }
    }

    // 5. Fetch TMDB season details ONLY for stills/thumbnails & runtime cache (NEVER for titles!)
    final tmdbEpMap =
        await _fetchOrGetCachedSeasonMeta(params.tmdbId, params.seasonNumber);

    // 6. Enrich episodes with TMDB thumbnail (fallback to posterUrl)
    for (final ep in episodes) {
      final exactStill = ep.episodeNumber != null
          ? tmdbEpMap[ep.episodeNumber]?.stillPath
          : null;
      final rangeStill =
          ep.rangeStart != null ? tmdbEpMap[ep.rangeStart]?.stillPath : null;
      if (exactStill != null && exactStill.isNotEmpty) {
        ep.thumbnailUrl = 'https://image.tmdb.org/t/p/w500$exactStill';
      } else if (rangeStill != null && rangeStill.isNotEmpty) {
        ep.thumbnailUrl = 'https://image.tmdb.org/t/p/w500$rangeStill';
      } else {
        ep.thumbnailUrl = params.posterUrl;
      }
      final epNum = ep.episodeNumber ?? ep.index;
      final vEp = SeriesVcloudRepository.instance
          .getEpisode(postUrl, params.seasonNumber, epNum);
      if (vEp != null && ep.thumbnailUrl != null) {
        vEp.thumbnailUrl = ep.thumbnailUrl;
      }
    }

    // 7. Deferred background pre-resolve 720p direct links & exact file sizes
    _scheduleDeferredPreResolve(episodes);

    return episodes;
  },
);

/// Similar content
final similarProvider = FutureProvider.family<List<SimilarItem>, DetailParams>(
  (ref, params) async {
    return ContentRepository.instance.fetchSimilar(
      params.tmdbId,
      params.mediaType,
    );
  },
);

/// Reviews content
final reviewsProvider = FutureProvider.family<List<ReviewItem>, DetailParams>(
  (ref, params) async {
    return ContentRepository.instance.fetchReviews(
      params.tmdbId,
      params.mediaType,
    );
  },
);

// ─── Tech Badges & More Like This Helpers ────────────────────────────────────

class ContentTechSpecs {
  final String? qualityBadge;
  final String? audioBadge;
  final String? sourceBadge;
  final String? newEpisodeBadge;

  const ContentTechSpecs({
    this.qualityBadge,
    this.audioBadge,
    this.sourceBadge,
    this.newEpisodeBadge,
  });
}

/// Synchronously extracts authentic quality & audio badges from scraped post
/// metadata, manifest fields, or discovered post buttons in O(1) time.
ContentTechSpecs resolveContentTechSpecs({
  required int routeTmdbId,
  required ContentDetail content,
  ManifestItem? manifestItem,
  List<SitePostButton>? postButtons,
}) {
  final scrapedByRoute =
      MovieSiteScraperService.instance.itemMap[routeTmdbId.toString()];
  final scrapedByContent =
      MovieSiteScraperService.instance.itemMap[content.id.toString()];
  final scraped = manifestItem ?? scrapedByRoute ?? scrapedByContent;

  final combinedText = StringBuffer()
    ..write(scraped?.rawTitle ?? '')
    ..write(' ')
    ..write(scraped?.title ?? '')
    ..write(' ')
    ..write(content.title)
    ..write(' ')
    ..write(content.result ?? '')
    ..write(' ')
    ..write(content.language ?? '')
    ..write(' ')
    ..write(scraped?.language.join(' ') ?? '');

  if (postButtons != null && postButtons.isNotEmpty) {
    for (final b in postButtons) {
      combinedText
        ..write(' ')
        ..write(b.quality)
        ..write(' ')
        ..write(b.text);
    }
  }

  final raw = combinedText.toString();
  final lower = raw.toLowerCase();

  // 1. Quality resolution badge (highest available)
  String? qualityBadge;
  if (lower.contains('2160p') ||
      RegExp(r'\b4k\b', caseSensitive: false).hasMatch(raw)) {
    qualityBadge = '4K UHD';
  } else if (lower.contains('1080p')) {
    qualityBadge = '1080p';
  } else if (lower.contains('720p')) {
    qualityBadge = '720p HD';
  } else if (lower.contains('480p')) {
    qualityBadge = '480p';
  } else if (content.result != null && content.result!.trim().isNotEmpty) {
    qualityBadge = content.result!.trim().toUpperCase();
  } else {
    qualityBadge = 'HD';
  }

  // 2. Audio / Language badge
  String? audioBadge;
  if (lower.contains('multi audio') || lower.contains('multi-audio')) {
    audioBadge = 'Multi Audio';
  } else if (lower.contains('dual audio') ||
      lower.contains('dual-audio') ||
      (lower.contains('hindi') && lower.contains('english'))) {
    audioBadge = 'Dual Audio';
  } else if (lower.contains('hindi')) {
    audioBadge = 'Hindi';
  } else if (lower.contains('english')) {
    audioBadge = 'English';
  } else if (content.language != null && content.language!.trim().isNotEmpty) {
    final lang = content.language!.trim();
    if (lang.length <= 16) audioBadge = lang;
  }

  // 3. Source / Codec badge
  String? sourceBadge;
  if (lower.contains('bluray') || lower.contains('blu-ray')) {
    sourceBadge = 'BluRay';
  } else if (lower.contains('imax')) {
    sourceBadge = 'IMAX';
  } else if (lower.contains('10bit') || lower.contains('hevc')) {
    sourceBadge = 'HEVC';
  } else if (lower.contains('web-dl') || lower.contains('webdl')) {
    sourceBadge = 'WEB-DL';
  }

  // 4. Newly added episode tag from scraped title if present
  String? newEp;
  final sd = scraped?.seasonDetail;
  if (sd != null && sd.toLowerCase().contains('new')) {
    newEp = sd;
  }

  return ContentTechSpecs(
    qualityBadge: qualityBadge,
    audioBadge: audioBadge,
    sourceBadge: sourceBadge,
    newEpisodeBadge: newEp,
  );
}

class MoreLikeThisCardData {
  final int id;
  final String mediaType;
  final String title;
  final String? posterUrl;
  final double voteAverage;
  final int? year;
  final String? badge;

  const MoreLikeThisCardData({
    required this.id,
    required this.mediaType,
    required this.title,
    this.posterUrl,
    this.voteAverage = 0.0,
    this.year,
    this.badge,
  });
}

/// Curates "More Like This" recommendations by combining playable catalog
/// matches (scored by genre + mediaType) with TMDB similar titles.
final moreLikeThisProvider =
    FutureProvider.family<List<MoreLikeThisCardData>, DetailParams>(
  (ref, params) async {
    final detail = ref.watch(detailProvider(params)).valueOrNull;
    final targetType =
        (params.mediaType.toLowerCase() == 'tv' ||
                params.mediaType.toLowerCase() == 'series')
            ? 'tv'
            : 'movie';
    final targetGenres = (detail?.genres ?? const <String>[])
        .map((g) => g.toLowerCase().trim())
        .where((g) => g.isNotEmpty)
        .toSet();
    final currentCleanTitle =
        (detail?.cleanTitle ?? '').toLowerCase().trim();

    final seenKeys = <String>{
      '${targetType}_${params.tmdbId}',
      if (detail != null) '${targetType}_${detail.id}',
    };
    final seenTitles = <String>{
      if (currentCleanTitle.isNotEmpty) currentCleanTitle,
    };

    final results = <MoreLikeThisCardData>[];

    // 1. Score playable items already in memory (localManifestItemsProvider + scraper itemMap)
    final localItems =
        ref.read(localManifestItemsProvider).valueOrNull ?? const <ManifestItem>[];
    final scrapedItems = MovieSiteScraperService.instance.itemMap.values;

    final candidates = <({ManifestItem item, int score})>[];
    final candidateIds = <int>{};

    void evaluateManifestItem(ManifestItem item) {
      if (!candidateIds.add(item.id)) return;
      if (item.id == params.tmdbId || (detail != null && item.id == detail.id)) {
        return;
      }
      if (item.posterUrl == null || item.posterUrl!.isEmpty) return;

      final itemType =
          (item.mediaType.toLowerCase() == 'tv' ||
                  item.mediaType.toLowerCase() == 'series')
              ? 'tv'
              : 'movie';
      final clean = item.cleanTitle.toLowerCase().trim();
      if (clean.isEmpty || seenTitles.contains(clean)) return;

      int score = 0;
      if (itemType == targetType) score += 4;
      if (targetGenres.isNotEmpty && item.genres.isNotEmpty) {
        for (final g in item.genres) {
          if (targetGenres.contains(g.toLowerCase().trim())) {
            score += 5;
          }
        }
      }
      if (item.voteAverage >= 7.5) score += 2;
      if (item.isTrending || item.isPopular) score += 1;

      // Require either genre overlap or matching mediaType when genres are absent
      if (targetGenres.isNotEmpty && score < 5) return;
      if (score <= 0) return;

      candidates.add((item: item, score: score));
    }

    for (final item in localItems) {
      evaluateManifestItem(item);
    }
    for (final item in scrapedItems) {
      evaluateManifestItem(item);
    }

    candidates.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      if (cmp != 0) return cmp;
      return b.item.voteAverage.compareTo(a.item.voteAverage);
    });

    for (final entry in candidates.take(12)) {
      final item = entry.item;
      final itemType =
          (item.mediaType.toLowerCase() == 'tv' ||
                  item.mediaType.toLowerCase() == 'series')
              ? 'tv'
              : 'movie';
      final key = '${itemType}_${item.id}';
      final clean = item.cleanTitle.toLowerCase().trim();
      if (!seenKeys.add(key) || !seenTitles.add(clean)) continue;

      final poster = item.posterUrl!.startsWith('/')
          ? 'https://image.tmdb.org/t/p/w342${item.posterUrl}'
          : item.posterUrl;

      results.add(
        MoreLikeThisCardData(
          id: item.id,
          mediaType: itemType,
          title: item.cleanTitle,
          posterUrl: poster,
          voteAverage: item.voteAverage,
          year: item.displayYear,
          badge: itemType == 'tv' ? (item.seasonDetail ?? 'SERIES') : null,
        ),
      );
    }

    // 2. Supplement with TMDB similar titles if we have room (< 15 items)
    if (results.length < 15) {
      final effectiveId = detail?.id ?? params.tmdbId;
      if (ManifestItem.isRealTmdbId(effectiveId)) {
        final tmdbSimilar = await ContentRepository.instance.fetchSimilar(
          effectiveId,
          targetType,
        );
        for (final sim in tmdbSimilar) {
          if (results.length >= 18) break;
          if (sim.id <= 0 || sim.posterPath == null || sim.posterPath!.isEmpty) {
            continue;
          }
          final simType =
              (sim.mediaType.toLowerCase() == 'tv' ||
                      sim.mediaType.toLowerCase() == 'series')
                  ? 'tv'
                  : 'movie';
          final key = '${simType}_${sim.id}';
          final clean = sim.title.toLowerCase().trim();
          if (clean.isEmpty || !seenKeys.add(key) || !seenTitles.add(clean)) {
            continue;
          }
          final poster = sim.posterPath!.startsWith('http')
              ? sim.posterPath!
              : 'https://image.tmdb.org/t/p/w342${sim.posterPath}';
          results.add(
            MoreLikeThisCardData(
              id: sim.id,
              mediaType: simType,
              title: sim.title,
              posterUrl: poster,
              voteAverage: sim.voteAverage,
            ),
          );
        }
      }
    }

    return results;
  },
);

// ─── TMDB Logo Provider (for carousel) ───────────────────────────────────────

class TmdbLogoParams {
  final int tmdbId;
  final String mediaType;

  const TmdbLogoParams({required this.tmdbId, required this.mediaType});

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TmdbLogoParams &&
          runtimeType == other.runtimeType &&
          tmdbId == other.tmdbId &&
          mediaType == other.mediaType;

  @override
  int get hashCode => tmdbId.hashCode ^ mediaType.hashCode;
}

/// Fetches the TMDB logo URL for a given item.
/// Used by the carousel to show logos instead of text titles.
final tmdbLogoProvider = FutureProvider.family<String?, TmdbLogoParams>(
  (ref, params) async {
    try {
      final images =
          await TmdbClient.instance.getImages(params.tmdbId, params.mediaType);
      if (images == null) return null;
      final logos = images['logos'] as List?;
      if (logos == null || logos.isEmpty) return null;
      // Prefer English logos
      final englishLogo = logos.firstWhere(
        (l) => (l['iso_639_1'] ?? '') == 'en',
        orElse: () => logos.first,
      );
      final path = englishLogo['file_path'] as String?;
      return TmdbClient.logoUrl(path);
    } catch (_) {
      return null;
    }
  },
);

/// Fetches and caches the TMDB logo for a carousel ManifestItem.
/// Resolves via detail page -> IMDb code (tt...) -> TMDB ID -> TMDB logo.
final heroItemLogoProvider = FutureProvider.family<String?, ManifestItem>(
  (ref, item) async {
    try {
      // 1. If item already has a logoUrl, return it immediately
      if (item.logoUrl != null && item.logoUrl!.isNotEmpty) {
        return item.logoUrl;
      }

      // 2. Obtain postUrl (from item or from scraper service map)
      String? postUrl = item.postUrl;
      if (postUrl == null || postUrl.isEmpty) {
        postUrl = MovieSiteScraperService.instance.getPostUrl(item.id);
      }

      String? imdbId = item.imdbId;

      // 3. If no imdbId, fetch detail page from postUrl and extract IMDb code
      if ((imdbId == null || imdbId.isEmpty) &&
          postUrl != null &&
          postUrl.isNotEmpty) {
        imdbId = await MovieSiteScraperService.instance
            .fetchImdbIdFromPostUrl(postUrl);
      }

      int? tmdbId;
      String mediaType = item.mediaType;

      // 4. If we have an IMDb code (e.g. tt5675620), find TMDB details
      if (imdbId != null && imdbId.isNotEmpty) {
        final findData = await TmdbClient.instance.findByImdbId(imdbId);
        if (findData != null) {
          tmdbId = findData['id'] as int?;
          final type = findData['media_type']?.toString();
          if (type == 'tv' || type == 'movie') {
            mediaType = type!;
          }
        }
      }

      // 5. If still no tmdbId, check if item.id is already a real TMDB ID
      final isLegacyScrapedHash = item.postUrl != null &&
          item.postUrl!.isNotEmpty &&
          item.id >= 1000000 &&
          (item.imdbId == null || item.imdbId!.isEmpty);
      if (tmdbId == null &&
          ManifestItem.isRealTmdbId(item.id) &&
          !isLegacyScrapedHash) {
        tmdbId = item.id;
      }

      // 6. Fallback: Search TMDB by clean title
      if (tmdbId == null) {
        final pureTitle = MovieSiteScraperService.extractPureTitle(item.title);
        final searchResults = await TmdbClient.instance.searchMulti(
          pureTitle.isNotEmpty ? pureTitle : item.cleanTitle,
        );
        if (searchResults.isNotEmpty) {
          final firstMatch = searchResults.first;
          tmdbId = firstMatch['id'] as int?;
          final type = firstMatch['media_type']?.toString();
          if (type == 'tv' || type == 'movie') {
            mediaType = type!;
          }
        }
      }

      if (tmdbId == null) return null;

      // Register the resolved real tmdbId & mediaType so taps open real detail screen
      MovieSiteScraperService.instance
          .registerResolvedTmdb(item.id, tmdbId, mediaType);

      // 7. Fetch the logo
      return await TmdbClient.instance.fetchTmdbLogo(tmdbId, mediaType);
    } catch (_) {
      return null;
    }
  },
);
