import 'dart:async';
import 'dart:collection';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/clients/tmdb_client.dart';
import '../../data/repositories/content_repository.dart';
import '../../data/services/database_sync_service.dart';
import '../../domain/models/content_detail.dart';
import '../../domain/models/manifest_item.dart';
import '../../services/streaming_links_season_service.dart';
import '../../services/extraction/dynamic_urls.dart';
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

/// Main content detail — cached per tmdbId + mediaType, with live domain normalization
/// and series mediaType protection when scraped series posts aren't indexed on TMDB yet.
final detailProvider = FutureProvider.family<ContentDetail?, DetailParams>(
  (ref, params) async {
    final existingPost = MovieSiteScraperService.instance.getPostUrl(params.tmdbId);
    if (existingPost != null && existingPost.isNotEmpty) {
      MovieSiteScraperService.instance.setPostUrl(
        params.tmdbId,
        DynamicUrls.rewriteSiteUrl(existingPost),
      );
    }

    final detail = await ContentRepository.instance.fetchContentDetail(
      params.tmdbId,
      mediaType: params.mediaType,
    );
    if (detail == null) return null;

    var normalizedPost = detail.postUrl != null && detail.postUrl!.isNotEmpty
        ? DynamicUrls.rewriteSiteUrl(detail.postUrl!)
        : null;
    final scraped = MovieSiteScraperService.instance.itemMap[params.tmdbId.toString()] ??
        MovieSiteScraperService.instance.itemMap[detail.id.toString()];
    if ((normalizedPost == null || normalizedPost.isEmpty) &&
        scraped?.postUrl != null &&
        scraped!.postUrl!.isNotEmpty) {
      normalizedPost = DynamicUrls.rewriteSiteUrl(scraped.postUrl!);
    }

    if (normalizedPost != null && normalizedPost.isNotEmpty) {
      MovieSiteScraperService.instance.setPostUrl(params.tmdbId, normalizedPost);
      MovieSiteScraperService.instance.setPostUrl(detail.id, normalizedPost);
    }

    final routeIsTv = params.mediaType.toLowerCase() == 'tv' ||
        params.mediaType.toLowerCase() == 'series';
    final scrapedIsTv = scraped != null &&
        (scraped.mediaType.toLowerCase() == 'tv' ||
            scraped.mediaType.toLowerCase() == 'series');

    // Protect series posts from accidental TMDB movie title collisions
    if ((routeIsTv || scrapedIsTv) && detail.isMovie && normalizedPost != null) {
      final lowerPost = normalizedPost.toLowerCase();
      if (lowerPost.contains('season') ||
          lowerPost.contains('series') ||
          RegExp(r'-s0*\d+-').hasMatch(lowerPost)) {
        final buttons =
            await SitePostExtractor.instance.extractPostButtons(normalizedPost);
        final seasons = <int>{
          ...SitePostExtractor.instance.getAvailableSeasons(buttons),
          ...SitePostExtractor.instance.getLinkedSeasonPosts(normalizedPost).keys,
        }.where((s) => s > 0).toList()
          ..sort();
        return detail.copyWith(
          mediaType: 'tv',
          postUrl: normalizedPost,
          siteSeasonNumbers: seasons.isNotEmpty ? seasons : null,
        );
      }
    }

    // Ensure TV series always populate actual Vegamovies/Rogmovies siteSeasonNumbers
    // even when navigated to via TMDB ID without a pre-cached postUrl.
    if (detail.isTv &&
        (detail.siteSeasonNumbers == null ||
            detail.siteSeasonNumbers!.isEmpty)) {
      var sitePost = normalizedPost;
      if (sitePost == null || sitePost.isEmpty) {
        sitePost = await SitePostExtractor.instance.findPostUrl(
          title: detail.title,
          tmdbId: detail.id,
          year: detail.releaseYear,
          imdbId: detail.imdbId,
          mediaType: 'tv',
        );
        if (sitePost != null && sitePost.isNotEmpty) {
          sitePost = DynamicUrls.rewriteSiteUrl(sitePost);
          MovieSiteScraperService.instance.setPostUrl(params.tmdbId, sitePost);
          MovieSiteScraperService.instance.setPostUrl(detail.id, sitePost);
        }
      }
      if (sitePost != null && sitePost.isNotEmpty) {
        try {
          final buttons =
              await SitePostExtractor.instance.extractPostButtons(sitePost);
          final seasons = <int>{
            ...SitePostExtractor.instance.getAvailableSeasons(buttons),
            ...SitePostExtractor.instance.getLinkedSeasonPosts(sitePost).keys,
          }.where((s) => s > 0).toList()
            ..sort();
          if (seasons.isNotEmpty) {
            return detail.copyWith(
              postUrl: sitePost,
              siteSeasonNumbers: seasons,
            );
          }
        } catch (_) {}
      }
    }

    if (normalizedPost != null && normalizedPost != detail.postUrl) {
      return detail.copyWith(postUrl: normalizedPost);
    }
    return detail;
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
  return SitePostExtractor.instance
      .extractPostButtons(DynamicUrls.rewriteSiteUrl(postUrl));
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
  final normalizedTarget = DynamicUrls.rewriteSiteUrl(postUrl);
  final controller = StreamController<int>();
  Timer? debounceTimer;
  var tick = 0;

  final sub =
      SeriesVcloudRepository.instance.updatesStream.listen((updatedUrl) {
    if (DynamicUrls.rewriteSiteUrl(updatedUrl) != normalizedTarget) return;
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

/// Fetches episodes directly from Vegamovies & Rogmovies post buttons and
/// Nextdrive/wrapper episode selector pages (supporting multi-block seasons,
/// episode ranges, complete season packs, and cross-post season lookups).
final nextdriveEpisodesProvider =
    FutureProvider.family<List<NextdriveEpisode>, NextdriveEpisodeParams>(
  (ref, params) async {
    // 0. Fast-path: Check Google Sheets / Embedded Catalog first for instant 0ms episodes
    final catalog =
        await GoogleSheetsCatalogService.instance.getSeriesData(params.tmdbId);
    if (catalog != null && catalog.hasSeason(params.seasonNumber)) {
      final catalogEps = catalog.getEpisodesForSeason(
        params.seasonNumber,
        posterUrl: params.posterUrl,
      );
      if (catalogEps.isNotEmpty) {
        // Normalize any legacy vcloud.fit URLs in catalog episodes
        final normalizedCatalogEps = catalogEps
            .map(
              (ep) => ep.copyWith(
                vcloudUrl: DynamicUrls.rewriteSiteUrl(ep.vcloudUrl),
                otherResolutions: ep.otherResolutions?.map(
                  (k, v) => MapEntry(k, DynamicUrls.rewriteSiteUrl(v)),
                ),
              ),
            )
            .toList();
        _scheduleDeferredPreResolve(normalizedCatalogEps);
        return normalizedCatalogEps;
      }
    }

    // 1. Locate & normalize the post URL
    var postUrl = params.postUrl != null && params.postUrl!.isNotEmpty
        ? DynamicUrls.rewriteSiteUrl(params.postUrl!)
        : null;
    if (postUrl == null || postUrl.isEmpty) {
      postUrl = await SitePostExtractor.instance.findPostUrl(
        title: params.title,
        tmdbId: params.tmdbId,
        season: params.seasonNumber,
        mediaType: 'tv',
      );
    }
    if (postUrl == null || postUrl.isEmpty) {
      return [];
    }

    MovieSiteScraperService.instance.setPostUrl(params.tmdbId, postUrl);

    // Fast-path: Check if SeriesVcloudRepository already has episodes for this season in memory
    if (SeriesVcloudRepository.instance.hasSeason(postUrl, params.seasonNumber)) {
      final cached = SeriesVcloudRepository.instance
          .getEpisodesForSeason(postUrl, params.seasonNumber);
      if (cached.isNotEmpty) {
        final episodes = cached.map((e) => e.toNextdriveEpisode()).toList();
        _scheduleDeferredPreResolve(episodes);
        return episodes;
      }
    }

    // 2. Extract buttons from the post page
    var activePostUrl = postUrl;
    var buttons = await SitePostExtractor.instance.extractPostButtons(activePostUrl);

    // 3. Find quality button groups for the requested season
    var qualityGroups = SitePostExtractor.instance
        .getSeasonQualityButtonGroups(buttons, params.seasonNumber);
    int storeSeasonNumber = params.seasonNumber;

    // 3b. Cross-post season lookup when a series publishes seasons on separate posts
    //     (e.g., Dark S1 vs Dark S1-3, Rings of Power S3 linking to S1 & S2, Squid Game S1/S2/S3)
    if (qualityGroups.isEmpty) {
      String? altSeasonPostUrl = SitePostExtractor.instance
          .getLinkedSeasonPosts(activePostUrl)[params.seasonNumber];

      altSeasonPostUrl ??= await SitePostExtractor.instance.findPostUrl(
        title: params.title,
        tmdbId: params.tmdbId,
        season: params.seasonNumber,
        mediaType: 'tv',
        ignoreCachedTmdb: true,
        excludeUrls: {activePostUrl},
      );

      if (altSeasonPostUrl != null &&
          altSeasonPostUrl.isNotEmpty &&
          altSeasonPostUrl != activePostUrl) {
        final altButtons =
            await SitePostExtractor.instance.extractPostButtons(altSeasonPostUrl);
        if (altButtons.isNotEmpty) {
          var altGroups = SitePostExtractor.instance
              .getSeasonQualityButtonGroups(altButtons, params.seasonNumber);
          // If the dedicated season post has only one unnumbered season block, use it
          final altSeasons =
              SitePostExtractor.instance.getAvailableSeasons(altButtons);
          if (altGroups.isEmpty &&
              altSeasons.length == 1 &&
              SitePostExtractor.titleCoversSeason(
                altSeasonPostUrl,
                params.seasonNumber,
              )) {
            altGroups = SitePostExtractor.instance
                .getSeasonQualityButtonGroups(altButtons, altSeasons.first);
          }
          if (altGroups.isNotEmpty) {
            activePostUrl = altSeasonPostUrl;
            buttons = altButtons;
            qualityGroups = altGroups;
          }
        }
      }
    }

    // 3c. Single-season post fallback when buttons had no explicit season number
    if (qualityGroups.isEmpty && buttons.isNotEmpty) {
      final availableSeasons =
          SitePostExtractor.instance.getAvailableSeasons(buttons);
      if (availableSeasons.length == 1 && params.seasonNumber == 1) {
        final fallbackBtn =
            SitePostExtractor.instance.getBestEpisodeButton(buttons, 1);
        if (fallbackBtn != null) {
          qualityGroups[fallbackBtn.quality.toLowerCase()] = [fallbackBtn];
        }
      }
    }

    if (qualityGroups.isEmpty) return [];

    // Schedule universal background crawl on the resolved postUrl
    final crawlTargetUrl = activePostUrl;
    Future<void>.delayed(const Duration(milliseconds: 450), () {
      SeriesVcloudRepository.instance
          .crawlAllSeasonsVcloud(
            postUrl: crawlTargetUrl,
            prioritySeason: storeSeasonNumber,
            posterUrl: params.posterUrl,
          )
          .catchError((Object e) {
        debugPrint('[detailProvider] Background series crawl error: $e');
      });
    });

    // 4. Extract episodes across all available qualities in parallel
    final nonBatchForSeason = buttons
        .where((b) => !b.isBatchZip && b.seasonNumber == buttons.first.seasonNumber ||
            (!b.isBatchZip && b.seasonNumber == params.seasonNumber))
        .toList();

    final Map<String, List<NextdriveEpisode>> qualityEpisodes = {};
    await Future.wait(qualityGroups.entries.map((entry) async {
      final q = entry.key;
      final allForQ = nonBatchForSeason
          .where((b) => b.quality.toLowerCase() == q)
          .toList();
      try {
        final eps = await SitePostExtractor.instance
            .extractEpisodesForQualityButtons(
          entry.value,
          allSeasonButtonsForQuality: allForQ,
        );
        if (eps.isNotEmpty) {
          qualityEpisodes[q] = eps;
        }
      } catch (e) {
        debugPrint('[detailProvider] Error extracting $q: $e');
      }
    }));

    if (qualityEpisodes.isEmpty) return [];

    // Primary list of episodes: prefer quality with the MOST episodes (in case one resolution
    // has more episodes uploaded), breaking ties by 720p > 480p > 1080p > 2160p
    int qualityPrefRank(String q) {
      switch (q) {
        case '720p':
          return 4;
        case '480p':
          return 3;
        case '1080p':
          return 2;
        default:
          return 1;
      }
    }

    final sortedQualities = qualityEpisodes.keys.toList()
      ..sort((a, b) {
        final lenCmp =
            qualityEpisodes[b]!.length.compareTo(qualityEpisodes[a]!.length);
        if (lenCmp != 0) return lenCmp;
        return qualityPrefRank(b).compareTo(qualityPrefRank(a));
      });
    final primaryQuality = sortedQualities.first;
    final episodes = qualityEpisodes[primaryQuality]!;

    // Store in SeriesVcloudRepository (under both activePostUrl and root postUrl) and link all resolutions
    for (int i = 0; i < episodes.length; i++) {
      final ep = episodes[i];
      final epKey = ep.canonicalEpisodeKey;
      final otherRes = <String, String>{};
      final otherSizes = <String, String>{};

      for (final qEntry in qualityEpisodes.entries) {
        final q = qEntry.key;
        final matchedEp = qEntry.value.where((e) {
          if (ep.episodeNumber != null && e.episodeNumber != null) {
            return e.episodeNumber == ep.episodeNumber;
          }
          if (ep.rangeStart != null && e.rangeStart != null) {
            return e.rangeStart == ep.rangeStart && e.rangeEnd == ep.rangeEnd;
          }
          return e.title.toLowerCase() == ep.title.toLowerCase();
        }).firstOrNull;

        if (matchedEp == null) continue;

        if (matchedEp.vcloudUrl.isNotEmpty) {
          otherRes[q] = matchedEp.vcloudUrl;
        }
        if (matchedEp.exactSize != null && matchedEp.exactSize!.isNotEmpty) {
          otherSizes[q] = matchedEp.exactSize!;
        }

        for (final keyUrl in <String>{postUrl, activePostUrl}) {
          SeriesVcloudRepository.instance.storeEpisodeLink(
            postKey: keyUrl,
            seasonNumber: params.seasonNumber,
            episodeNumber: epKey,
            title: ep.title,
            quality: q,
            vcloudUrl: matchedEp.vcloudUrl,
            rangeStart: ep.rangeStart,
            rangeEnd: ep.rangeEnd,
            isComplete: ep.isComplete,
            alternativeUrls: matchedEp.alternativeUrls,
            thumbnailUrl: ep.thumbnailUrl ?? params.posterUrl,
          );
        }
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
      final epKey = ep.canonicalEpisodeKey;
      final vEp = SeriesVcloudRepository.instance
          .getEpisode(postUrl, params.seasonNumber, epKey);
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
  final String? postUrl;

  const MoreLikeThisCardData({
    required this.id,
    required this.mediaType,
    required this.title,
    this.posterUrl,
    this.voteAverage = 0.0,
    this.year,
    this.badge,
    this.postUrl,
  });
}

String _normalizeMediaType(String raw) {
  final lower = raw.toLowerCase().trim();
  return (lower == 'tv' || lower == 'series' || lower == 'tv series')
      ? 'tv'
      : 'movie';
}

String _normalizeTitleKey(String raw) =>
    ManifestItem.cleanPostTitle(raw).toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

/// Pure, deterministic curator for "More Like This" recommendations.
///
/// STRICT PLAYABLE POLICY:
/// Every returned item MUST originate from the verified playable Vegamovies/Rogmovies
/// catalog ([localCatalogItems]) or live scraped Vegamovies/Rogmovies items ([scrapedItems]).
/// Raw [tmdbSimilar] items are ONLY used to boost score & enrich poster/rating when they
/// match a verified playable Vegamovies/Rogmovies item — unplayable TMDB-only items are NEVER included!
List<MoreLikeThisCardData> curatePlayableMoreLikeThis({
  required int routeTmdbId,
  required String routeMediaType,
  ContentDetail? detail,
  required Iterable<ManifestItem> localCatalogItems,
  required Iterable<ManifestItem> scrapedItems,
  List<SimilarItem> tmdbSimilar = const [],
  int maxItems = 18,
}) {
  final targetType = _normalizeMediaType(detail?.mediaType ?? routeMediaType);
  final targetGenres = (detail?.genres ?? const <String>[])
      .map((g) => g.toLowerCase().trim())
      .where((g) => g.isNotEmpty)
      .toSet();
  final currentTitleKey = detail != null
      ? _normalizeTitleKey(detail.cleanTitle)
      : '';

  final excludedIds = <int>{
    routeTmdbId,
    if (detail != null) detail.id,
  };
  final seenKeys = <String>{
    '${targetType}_$routeTmdbId',
    if (detail != null) '${targetType}_${detail.id}',
  };
  final seenTitles = <String>{
    if (currentTitleKey.isNotEmpty) currentTitleKey,
  };

  // Build unified deduplicated pool of ONLY playable Vegamovies & Rogmovies items.
  // Scraped items are indexed first (they carry live postUrl + posterUrl), then
  // localCatalogItems (vega_index.json + rog_index.json, excluding 3rd-party items).
  final playablePool = <ManifestItem>[];
  final byTypeAndId = <String, ManifestItem>{};
  final byTypeAndTitle = <String, ManifestItem>{};

  void registerPlayable(ManifestItem item) {
    if (item.id <= 0 || item.is3rdPartyHosted) return;
    if (excludedIds.contains(item.id)) return;
    if (MovieSiteScraperService.isExcludedShow(item.rawTitle ?? item.title)) {
      return;
    }

    // If postUrl is present, verify it belongs to Vegamovies or Rogmovies (not unrelated external)
    if (item.postUrl != null && item.postUrl!.isNotEmpty) {
      final lp = item.postUrl!.toLowerCase();
      if (!lp.contains('vegamovies') && !lp.contains('rogmovies')) {
        return;
      }
    }

    final itemType = _normalizeMediaType(item.mediaType);
    final tKey = _normalizeTitleKey(item.cleanTitle);
    if (tKey.isEmpty || tKey == currentTitleKey) return;

    final idKey = '${itemType}_${item.id}';
    final titleLookupKey = '${itemType}_$tKey';

    if (byTypeAndId.containsKey(idKey)) {
      // Upgrade existing entry if incoming has posterUrl or postUrl that was missing
      final existing = byTypeAndId[idKey]!;
      if ((existing.posterUrl == null || existing.posterUrl!.isEmpty) &&
          item.posterUrl != null &&
          item.posterUrl!.isNotEmpty) {
        final merged = existing.copyWith(
          posterUrl: item.posterUrl,
          postUrl: existing.postUrl ?? item.postUrl,
        );
        byTypeAndId[idKey] = merged;
        byTypeAndTitle[titleLookupKey] = merged;
      }
      return;
    }

    byTypeAndId[idKey] = item;
    byTypeAndTitle.putIfAbsent(titleLookupKey, () => item);
    playablePool.add(item);
  }

  for (final s in scrapedItems) {
    registerPlayable(s);
  }
  for (final l in localCatalogItems) {
    registerPlayable(l);
  }

  if (playablePool.isEmpty) return const [];

  // Map TMDB similar matches ONLY onto verified playable items for ranking boost + poster/rating enrichment
  final tmdbBoostById = <int, ({int bonus, String? posterUrl, double voteAverage})>{};
  for (int i = 0; i < tmdbSimilar.length; i++) {
    final sim = tmdbSimilar[i];
    if (sim.id <= 0) continue;
    final simType = _normalizeMediaType(sim.mediaType);
    final simTitleKey = _normalizeTitleKey(sim.title);

    final matchedPlayable = byTypeAndId['${simType}_${sim.id}'] ??
        (simTitleKey.isNotEmpty
            ? byTypeAndTitle['${simType}_$simTitleKey']
            : null);

    // STRICT GUARD: If TMDB similar item is NOT in Vegamovies/Rogmovies playable pool, ignore it completely!
    if (matchedPlayable == null) continue;

    final resolvedSimPoster = (sim.posterPath != null && sim.posterPath!.isNotEmpty)
        ? (sim.posterPath!.startsWith('http')
            ? sim.posterPath!
            : 'https://image.tmdb.org/t/p/w342${sim.posterPath}')
        : null;

    final rankBonus = 60 - (i.clamp(0, 20));
    tmdbBoostById[matchedPlayable.id] = (
      bonus: rankBonus,
      posterUrl: resolvedSimPoster,
      voteAverage: sim.voteAverage,
    );
  }

  // Score every verified playable item
  final scored = <({ManifestItem item, int score, String? enrichedPoster, double enrichedVote})>[];
  final evaluatedIds = <int>{};

  for (final rawItem in playablePool) {
    final itemType = _normalizeMediaType(rawItem.mediaType);
    final item = byTypeAndId['${itemType}_${rawItem.id}'] ?? rawItem;
    if (!evaluatedIds.add(item.id)) continue;

    final tKey = _normalizeTitleKey(item.cleanTitle);
    if (tKey.isEmpty || seenTitles.contains(tKey)) continue;

    int score = 0;

    // 1. Verified TMDB similar overlap (highest relevance, still 100% playable!)
    final tmdbBoost = tmdbBoostById[item.id];
    if (tmdbBoost != null) {
      score += tmdbBoost.bonus;
    }

    // 2. MediaType match (movies recommend movies first, series recommend series first)
    if (itemType == targetType) {
      score += 8;
    }

    // 3. Genre overlap
    int genreMatches = 0;
    if (targetGenres.isNotEmpty && item.genres.isNotEmpty) {
      for (final g in item.genres) {
        final lowG = g.toLowerCase().trim();
        if (targetGenres.contains(lowG) ||
            (lowG == 'sci-fi' && targetGenres.contains('science fiction')) ||
            (lowG == 'science fiction' && targetGenres.contains('sci-fi')) ||
            (lowG == 'sci-fi & fantasy' &&
                (targetGenres.contains('sci-fi') ||
                    targetGenres.contains('fantasy') ||
                    targetGenres.contains('science fiction')))) {
          genreMatches++;
        }
      }
      score += genreMatches * 6;
    }

    // 4. Prefer items that already have an immediate poster URL & live postUrl cached
    final existingPoster = item.effectivePosterUrl ?? tmdbBoost?.posterUrl;
    if (existingPoster != null && existingPoster.isNotEmpty) {
      score += 4;
    }
    if (item.postUrl != null && item.postUrl!.isNotEmpty) {
      score += 3;
    }

    final effectiveVote = item.voteAverage > 0
        ? item.voteAverage
        : (tmdbBoost?.voteAverage ?? 0.0);
    if (effectiveVote >= 7.5) score += 2;
    if (item.isTrending || item.isPopular) score += 1;

    // Require meaningful relevance when genres are known (unless boosted by TMDB similar)
    if (tmdbBoost == null && targetGenres.isNotEmpty && genreMatches == 0 && itemType != targetType) {
      continue;
    }
    if (score <= 0) continue;

    scored.add((
      item: item,
      score: score,
      enrichedPoster: existingPoster,
      enrichedVote: effectiveVote,
    ));
  }

  scored.sort((a, b) {
    final cmp = b.score.compareTo(a.score);
    if (cmp != 0) return cmp;
    final voteCmp = b.enrichedVote.compareTo(a.enrichedVote);
    if (voteCmp != 0) return voteCmp;
    return (b.item.displayYear ?? 0).compareTo(a.item.displayYear ?? 0);
  });

  final results = <MoreLikeThisCardData>[];
  for (final entry in scored) {
    if (results.length >= maxItems) break;
    final item = entry.item;
    final itemType = _normalizeMediaType(item.mediaType);
    final key = '${itemType}_${item.id}';
    final tKey = _normalizeTitleKey(item.cleanTitle);
    if (!seenKeys.add(key) || !seenTitles.add(tKey)) continue;

    String? poster = entry.enrichedPoster;
    if (poster != null && poster.startsWith('/')) {
      poster = 'https://image.tmdb.org/t/p/w342$poster';
    }

    final normalizedPostUrl = item.postUrl != null && item.postUrl!.isNotEmpty
        ? DynamicUrls.rewriteSiteUrl(item.postUrl!)
        : null;

    results.add(
      MoreLikeThisCardData(
        id: item.id,
        mediaType: itemType,
        title: item.cleanTitle,
        posterUrl: poster,
        voteAverage: entry.enrichedVote,
        year: item.displayYear,
        badge: itemType == 'tv' ? (item.seasonDetail ?? 'SERIES') : null,
        postUrl: normalizedPostUrl,
      ),
    );
  }

  return results;
}

/// Curates "More Like This" recommendations EXCLUSIVELY from playable
/// Vegamovies & Rogmovies items (never raw unplayable TMDB items).
final moreLikeThisProvider =
    FutureProvider.family<List<MoreLikeThisCardData>, DetailParams>(
  (ref, params) async {
    final detail = ref.watch(detailProvider(params)).valueOrNull;
    final targetType =
        _normalizeMediaType(detail?.mediaType ?? params.mediaType);

    // 1. Load synced local Vegamovies + Rogmovies catalog items
    var localItems =
        ref.watch(localManifestItemsProvider).valueOrNull ?? const <ManifestItem>[];
    if (localItems.isEmpty) {
      try {
        localItems = await DatabaseSyncService.instance.loadLocalIndex();
      } catch (_) {}
    }

    // 2. Ensure scraped Vegamovies + Rogmovies disk cache is loaded if memory map is empty
    if (MovieSiteScraperService.instance.itemMap.isEmpty &&
        !MovieSiteScraperService.instance.isDiskCacheLoaded) {
      try {
        await MovieSiteScraperService.instance.loadDiskCache();
      } catch (_) {}
    }
    var scrapedItems = MovieSiteScraperService.instance.itemMap.values.toList();

    // If scraped pool is sparse for the target genre, warm the matching live category page once
    if (scrapedItems.length < 12 && detail?.genres != null && detail!.genres!.isNotEmpty) {
      final primaryGenre = detail.genres!.first.toLowerCase().trim();
      final slug = primaryGenre.contains('sci') ? 'sci-fi' : primaryGenre;
      try {
        await MovieSiteScraperService.instance.fetchCategoryPage(slug, page: 1);
        scrapedItems = MovieSiteScraperService.instance.itemMap.values.toList();
      } catch (_) {}
    }

    // 3. Fetch TMDB similar ONLY as a ranking/poster signal for verified playable items
    List<SimilarItem> tmdbSimilar = const [];
    final effectiveId = detail?.id ?? params.tmdbId;
    if (ManifestItem.isRealTmdbId(effectiveId)) {
      try {
        tmdbSimilar = await ContentRepository.instance.fetchSimilar(
          effectiveId,
          targetType,
        );
      } catch (_) {}
    }

    final curated = curatePlayableMoreLikeThis(
      routeTmdbId: params.tmdbId,
      routeMediaType: params.mediaType,
      detail: detail,
      localCatalogItems: localItems,
      scrapedItems: scrapedItems,
      tmdbSimilar: tmdbSimilar,
      maxItems: 18,
    );

    // Register postUrl for every scraped item so tapping opens its playable Vegamovies/Rogmovies post directly
    for (final card in curated) {
      if (card.postUrl != null && card.postUrl!.isNotEmpty) {
        MovieSiteScraperService.instance.setPostUrl(card.id, card.postUrl!);
      }
    }

    return curated;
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
final tmdbLogoProvider = FutureProvider.family<String?, TmdbLogoParams>(
  (ref, params) async {
    try {
      final images =
          await TmdbClient.instance.getImages(params.tmdbId, params.mediaType);
      if (images == null) return null;
      final logos = images['logos'] as List?;
      if (logos == null || logos.isEmpty) return null;
      final englishLogo = logos.firstWhere(
        (l) => (l['iso_639_1'] ?? '') == 'en',
        orElse: () => logos.first,
      );
      final filePath = englishLogo['file_path'] as String?;
      if (filePath == null || filePath.isEmpty) return null;

      final uri = Uri.parse(filePath);
      final cleanPath = uri.path;
      final lowerPath = cleanPath.toLowerCase();
      if (lowerPath.endsWith('.svg')) {
        debugPrint('[TmdbLogoProvider] Skipping SVG logo: $filePath');
        final rasterLogo = logos.firstWhere(
          (l) {
            final fp = (l['file_path'] as String?) ?? '';
            final clean = Uri.parse(fp).path.toLowerCase();
            return clean.endsWith('.png') ||
                clean.endsWith('.jpg') ||
                clean.endsWith('.webp');
          },
          orElse: () => <String, dynamic>{},
        );
        final rasterPath = rasterLogo['file_path'] as String?;
        if (rasterPath == null || rasterPath.isEmpty) return null;
        return TmdbClient.logoUrl(rasterPath);
      }
      return TmdbClient.logoUrl(filePath);
    } catch (e) {
      debugPrint('[TmdbLogoProvider] Error for ${params.tmdbId}: $e');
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

// ─── Dynamic Trailer Provider (for Detail Screen) ────────────────────────────

class TrailerParams {
  final int tmdbId;
  final String mediaType;
  final String title;

  const TrailerParams({
    required this.tmdbId,
    required this.mediaType,
    required this.title,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TrailerParams &&
          runtimeType == other.runtimeType &&
          tmdbId == other.tmdbId &&
          mediaType == other.mediaType &&
          title == other.title;

  @override
  int get hashCode => Object.hash(tmdbId, mediaType, title);
}

/// Fetches the YouTube trailer URL for an item.
final trailerUrlProvider = FutureProvider.family<String?, TrailerParams>(
  (ref, params) async {
    try {
      int targetId = params.tmdbId;
      String targetType = params.mediaType;

      if (!ManifestItem.isRealTmdbId(targetId)) {
        final searchRes = await TmdbClient.instance.searchMulti(params.title);
        if (searchRes.isNotEmpty) {
          final first = searchRes.first;
          targetId = first['id'] as int? ?? 0;
          final mType = first['media_type']?.toString();
          if (mType == 'tv' || mType == 'movie') {
            targetType = mType!;
          }
        }
      }

      if (targetId <= 0) return null;

      final details = (targetType == 'tv' || targetType == 'series')
          ? await TmdbClient.instance.getTvDetails(targetId)
          : await TmdbClient.instance.getMovieDetails(targetId);

      if (details == null) return null;

      final videos = details['videos'] as Map<String, dynamic>?;
      if (videos == null) return null;
      final results = videos['results'] as List?;
      if (results == null || results.isEmpty) return null;

      final trailer = results.firstWhere(
        (v) =>
            v['type'] == 'Trailer' &&
            v['site'] == 'YouTube' &&
            (v['official'] == true),
        orElse: () => results.firstWhere(
          (v) => v['type'] == 'Trailer' && v['site'] == 'YouTube',
          orElse: () => results.firstWhere(
            (v) => v['site'] == 'YouTube',
            orElse: () => <String, dynamic>{},
          ),
        ),
      );

      final key = trailer['key']?.toString();
      if (key == null || key.isEmpty) return null;
      return 'https://www.youtube.com/watch?v=$key';
    } catch (e) {
      debugPrint('[TrailerUrlProvider] Error for ${params.title}: $e');
      return null;
    }
  },
);
