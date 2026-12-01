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
  int get hashCode => tmdbId.hashCode ^ seasonNumber.hashCode ^ (availableEpisodeNumbers?.length ?? 0).hashCode;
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

/// Fetches episodes directly from the Nextdrive episode selector page.
/// Titles are strictly preserved from Nextdrive (e.g. "Episode 1-5", "Season 01 Complete").
/// Only thumbnails/stills are fetched from TMDB.
final nextdriveEpisodesProvider =
    FutureProvider.family<List<NextdriveEpisode>, NextdriveEpisodeParams>(
  (ref, params) async {
    // 0. Fast-path: Check Google Sheets Catalog first for instant 0ms episodes!
    final catalog = await GoogleSheetsCatalogService.instance.getSeriesData(params.tmdbId);
    if (catalog != null && catalog.hasSeason(params.seasonNumber)) {
      debugPrint('[detailProvider] Serving S${params.seasonNumber} from Google Sheets catalog instantly!');
      final episodes = catalog.getEpisodesForSeason(params.seasonNumber, posterUrl: params.posterUrl);
      if (episodes.isNotEmpty) {
        SitePostExtractor.instance.preResolveSeasonEpisodes(episodes).catchError((e) {
          debugPrint('[detailProvider] Background pre-resolve error: $e');
        });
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

    // Trigger universal series crawling across all seasons and all qualities in the background
    SeriesVcloudRepository.instance.crawlAllSeasonsVcloud(
      postUrl: postUrl,
      prioritySeason: params.seasonNumber,
      posterUrl: params.posterUrl,
    ).catchError((e) {
      debugPrint('[detailProvider] Background series crawl error: $e');
    });

    // Fast-path: Check if SeriesVcloudRepository already has episodes for this season in memory!
    if (SeriesVcloudRepository.instance.hasSeason(postUrl, params.seasonNumber)) {
      final cached = SeriesVcloudRepository.instance
          .getEpisodesForSeason(postUrl, params.seasonNumber);
      if (cached.isNotEmpty) {
        debugPrint('[detailProvider] Returning ${cached.length} cached episodes for S${params.seasonNumber} in 0ms');
        final episodes = cached.map((e) => e.toNextdriveEpisode()).toList();
        SitePostExtractor.instance.preResolveSeasonEpisodes(episodes).catchError((e) {
          debugPrint('[detailProvider] Background pre-resolve error: $e');
        });
        return episodes;
      }
    }

    // 2. Extract buttons from the post page
    final buttons = await SitePostExtractor.instance.extractPostButtons(postUrl);
    if (buttons.isEmpty) return [];

    // 3. Find all available quality buttons for this season (480p, 720p, 1080p, 2160p)
    final qualityButtons = SitePostExtractor.instance.getSeasonQualityButtons(buttons, params.seasonNumber);
    if (qualityButtons.isEmpty) {
      final fallbackBtn = SitePostExtractor.instance.getBestEpisodeButton(buttons, params.seasonNumber);
      if (fallbackBtn != null) {
        qualityButtons[fallbackBtn.quality.toLowerCase()] = fallbackBtn;
      }
    }
    if (qualityButtons.isEmpty) return [];

    // 4. Extract episodes from Nextdrive selector pages for all available qualities in parallel
    final Map<String, List<NextdriveEpisode>> qualityEpisodes = {};
    await Future.wait(qualityButtons.entries.map((entry) async {
      try {
        final eps = await SitePostExtractor.instance.extractNextdriveEpisodes(entry.value.href);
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

    // 5. Fetch TMDB season details ONLY for stills/thumbnails (NEVER for titles!)
    Map<int, String?> stillMap = {};
    try {
      final seasonJson = await TmdbClient.instance.getSeasonDetails(params.tmdbId, params.seasonNumber);
      if (seasonJson != null && seasonJson['episodes'] is List) {
        for (final ep in seasonJson['episodes']) {
          final epNum = ep['episode_number'] as int?;
          final still = ep['still_path'] as String?;
          if (epNum != null && still != null && still.isNotEmpty) {
            stillMap[epNum] = 'https://image.tmdb.org/t/p/w500$still';
          }
        }
      }
    } catch (_) {}

    // 6. Enrich episodes with TMDB thumbnail (fallback to posterUrl)
    for (final ep in episodes) {
      if (ep.episodeNumber != null && stillMap.containsKey(ep.episodeNumber)) {
        ep.thumbnailUrl = stillMap[ep.episodeNumber];
      } else if (ep.rangeStart != null && stillMap.containsKey(ep.rangeStart)) {
        ep.thumbnailUrl = stillMap[ep.rangeStart];
      } else {
        ep.thumbnailUrl = params.posterUrl;
      }
      final epNum = ep.episodeNumber ?? ep.index;
      final vEp = SeriesVcloudRepository.instance.getEpisode(postUrl, params.seasonNumber, epNum);
      if (vEp != null && ep.thumbnailUrl != null) {
        vEp.thumbnailUrl = ep.thumbnailUrl;
      }
    }

    // 7. Background pre-resolve 720p direct links & exact file sizes for all episodes of this season
    SitePostExtractor.instance.preResolveSeasonEpisodes(episodes).catchError((e) {
      debugPrint('[detailProvider] Background pre-resolve error: $e');
    });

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
      final images = await TmdbClient.instance.getImages(params.tmdbId, params.mediaType);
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
      if ((imdbId == null || imdbId.isEmpty) && postUrl != null && postUrl.isNotEmpty) {
        imdbId = await MovieSiteScraperService.instance.fetchImdbIdFromPostUrl(postUrl);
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
      if (tmdbId == null && ManifestItem.isRealTmdbId(item.id) && !isLegacyScrapedHash) {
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
      MovieSiteScraperService.instance.registerResolvedTmdb(item.id, tmdbId, mediaType);

      // 7. Fetch the logo
      return await TmdbClient.instance.fetchTmdbLogo(tmdbId, mediaType);
    } catch (_) {
      return null;
    }
  },
);
