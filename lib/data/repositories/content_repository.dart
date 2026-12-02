import 'dart:convert';
import 'dart:developer' as dev;
import 'dart:isolate';

import '../../domain/models/content_detail.dart';
import '../../domain/models/entry.dart';
import '../../domain/models/manifest_item.dart';
import '../clients/tmdb_client.dart';
import '../../services/embedded_catalog.dart';
import '../../services/extraction/movie_site_scraper_service.dart';
import '../../services/extraction/site_post_extractor.dart';
import '../../services/google_sheets_catalog_service.dart';

class ContentRepository {
  ContentRepository._();
  static final ContentRepository instance = ContentRepository._();

  static final RegExp _iframeSrcRegex = RegExp(r'src="([^"]+)"');
  static final RegExp _nonAlnumRegex = RegExp(r'[^a-z0-9]');
  static final RegExp _whitespaceRegex = RegExp(r'\s+');

  // ─── Suspicious Domains Filter ─────────────────────────────────────────────
  static const List<String> _suspiciousDomains = [
    'click',
    'clk',
    'ads',
    'pop',
    'banner',
    'tracker',
    'analytics',
    'doubleclick',
    'googlesyndication',
    'googleadservices',
    'adf',
    'adb',
    'traffic',
    'visit',
  ];

  static bool isSuspiciousLink(String url) {
    if (url.contains('daniewatch')) return false;
    final lowerUrl = url.toLowerCase();
    for (final domain in _suspiciousDomains) {
      if (lowerUrl.contains(domain)) return true;
    }
    return false;
  }

  static String? extractValidEmbedUrl(String iframeString) {
    if (!iframeString.contains('<iframe')) {
      if (isSuspiciousLink(iframeString)) return null;
      return iframeString;
    }
    final srcMatch = _iframeSrcRegex.firstMatch(iframeString);
    if (srcMatch != null) {
      final embedUrl = srcMatch.group(1);
      if (embedUrl != null && !isSuspiciousLink(embedUrl)) return embedUrl;
    }
    return null;
  }

  static String? extractValidDownloadUrl(String url) {
    if (isSuspiciousLink(url)) return null;
    if (url.contains('<iframe')) return null;
    return url;
  }

  // ─── Parse Genres ──────────────────────────────────────────────────────────
  static List<String> _parseGenres(dynamic genresData) {
    if (genresData == null) return [];
    if (genresData is List) {
      return genresData
          .map((e) {
            if (e is Map) return e['name']?.toString() ?? e.toString();
            return e.toString();
          })
          .where((g) => g.isNotEmpty)
          .toList();
    }
    if (genresData is String) {
      try {
        final decoded = jsonDecode(genresData);
        if (decoded is List) return _parseGenres(decoded);
      } catch (_) {}
      return genresData
          .split(',')
          .map((e) => e.trim())
          .where((g) => g.isNotEmpty)
          .toList();
    }
    return [];
  }

  // ─── Parse Cast from TMDB Credits ──────────────────────────────────────────
  static List<CastMember> _parseTmdbCredits(Map<String, dynamic>? tmdbDetails) {
    if (tmdbDetails == null) return [];
    final credits = tmdbDetails['credits'] as Map<String, dynamic>?;
    if (credits == null) return [];
    final cast = credits['cast'] as List?;
    if (cast == null) return [];
    return cast.take(20).map((c) {
      final m = c as Map<String, dynamic>;
      return CastMember(
        id: m['id'] as int? ?? 0,
        name: m['name']?.toString() ?? '',
        character: m['character']?.toString(),
        profilePath: m['profile_path']?.toString(),
      );
    }).toList();
  }

  // ─── TMDB Logo Extraction ──────────────────────────────────────────────────
  static String? _extractTmdbLogo(Map<String, dynamic>? tmdbDetails) {
    if (tmdbDetails == null) return null;
    final images = tmdbDetails['images'] as Map<String, dynamic>?;
    if (images == null) return null;
    final logos = images['logos'] as List?;
    if (logos == null || logos.isEmpty) return null;
    final englishLogo = logos.firstWhere(
      (l) => (l['iso_639_1'] ?? '') == 'en',
      orElse: () => logos.first,
    );
    return TmdbClient.logoUrl(englishLogo['file_path'] as String?);
  }

  // ─── TMDB Trailer Extraction ───────────────────────────────────────────────
  static String? _extractTmdbTrailer(Map<String, dynamic>? tmdbDetails) {
    if (tmdbDetails == null) return null;
    final videos = tmdbDetails['videos'] as Map<String, dynamic>?;
    if (videos == null) return null;
    final results = videos['results'] as List?;
    if (results == null || results.isEmpty) return null;
    final trailer = results.firstWhere(
      (v) => v['type'] == 'Trailer' && v['site'] == 'YouTube' && (v['official'] == true),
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
  }

  /// Validates whether a TMDB search/find title is consistent with the scraped post title.
  static bool _isTitleMatchSane(String tmdbTitle, String postTitle) {
    if (tmdbTitle.isEmpty || postTitle.isEmpty) return true;
    final t1 = tmdbTitle.toLowerCase().replaceAll(_nonAlnumRegex, ' ').trim();
    final t2 = postTitle.toLowerCase().replaceAll(_nonAlnumRegex, ' ').trim();
    if (t1 == t2) return true;
    if (t1.contains(t2) || t2.contains(t1)) return true;

    const stopWords = {'the', 'a', 'an', 'and', 'or', 'of', 'in', 'on', 'at', 'to', 'for', 'with', 'by'};
    final words1 = t1.split(_whitespaceRegex).where((w) => w.length > 2 && !stopWords.contains(w)).toSet();
    final words2 = t2.split(_whitespaceRegex).where((w) => w.length > 2 && !stopWords.contains(w)).toSet();
    if (words1.isEmpty || words2.isEmpty) return true;

    final common = words1.intersection(words2);
    if (words2.length >= 2) {
      return common.length >= 2 || (common.length / words2.length) >= 0.5;
    }
    return common.isNotEmpty;
  }

  Future<List<int>?> _resolveSiteSeasons(int effectiveTmdbId, String? postUrl) async {
    if (postUrl != null && postUrl.isNotEmpty) {
      try {
        final postButtons = await SitePostExtractor.instance.extractPostButtons(postUrl);
        final seasonsFromButtons = SitePostExtractor.instance.getAvailableSeasons(postButtons);
        final linkedSeasons = SitePostExtractor.instance.getLinkedSeasonPosts(postUrl).keys;
        final combined = <int>{...seasonsFromButtons, ...linkedSeasons}
            .where((s) => s > 0)
            .toList()
          ..sort();
        if (combined.isNotEmpty) {
          return combined;
        }
      } catch (_) {}
    }
    if (EmbeddedCatalog.isAvailable(effectiveTmdbId)) {
      await EmbeddedCatalog.getCatalogAsync(effectiveTmdbId);
    }
    final catalog = await GoogleSheetsCatalogService.instance.getSeriesData(effectiveTmdbId);
    if (catalog != null && catalog.availableSeasons.isNotEmpty) {
      return catalog.availableSeasons;
    }
    return null;
  }

  Future<ContentDetail?> fetchContentDetail(int tmdbId,
      {String mediaType = 'movie'}) async {
    try {
      int effectiveTmdbId = tmdbId;
      String effectiveMediaType = mediaType;

      // 1. Determine postUrl (from scraper service, itemMap, or resolved cache)
      String? postUrl = MovieSiteScraperService.instance.getPostUrl(tmdbId);
      final scraped = MovieSiteScraperService.instance.itemMap[tmdbId.toString()];
      postUrl ??= scraped?.postUrl;

      final cachedTmdbId = MovieSiteScraperService.instance.getResolvedTmdbId(tmdbId);
      if (cachedTmdbId != tmdbId && ManifestItem.isRealTmdbId(cachedTmdbId)) {
        effectiveTmdbId = cachedTmdbId;
        effectiveMediaType = MovieSiteScraperService.instance.getResolvedMediaType(tmdbId, mediaType);
      }

      final bool looksSynthetic = !ManifestItem.isRealTmdbId(effectiveTmdbId) ||
          (scraped != null &&
              effectiveTmdbId >= 1000000 &&
              cachedTmdbId == tmdbId &&
              (scraped.imdbId == null || scraped.imdbId!.isEmpty));

      if ((postUrl == null || postUrl.isEmpty) && scraped != null) {
        postUrl = await SitePostExtractor.instance.findPostUrl(
          title: scraped.cleanTitle,
          tmdbId: tmdbId,
          year: scraped.releaseYear,
        );
      }

      // 2. If we have a postUrl and effectiveTmdbId is synthetic, extract IMDb ID & query TMDB /find
      if (postUrl != null && postUrl.isNotEmpty && looksSynthetic) {
        final imdbId = await MovieSiteScraperService.instance.fetchImdbIdFromPostUrl(postUrl);
        if (imdbId != null && imdbId.isNotEmpty) {
          final findData = await TmdbClient.instance.findByImdbId(imdbId);
          if (findData != null) {
            final tmdbTitle = (findData['title'] ?? findData['name'] ?? '').toString();
            final postClean = scraped?.cleanTitle ?? ManifestItem.cleanPostTitle(postUrl);

            if (_isTitleMatchSane(tmdbTitle, postClean)) {
              final realId = findData['id'] as int?;
              final realType = findData['media_type']?.toString();
              if (realId != null) {
                effectiveTmdbId = realId;
                if (realType == 'tv' || realType == 'movie') {
                  effectiveMediaType = realType!;
                }
                MovieSiteScraperService.instance.registerResolvedTmdb(tmdbId, realId, effectiveMediaType);
                MovieSiteScraperService.instance.registerResolvedTmdb(realId, realId, effectiveMediaType);
              }
            } else {
              dev.log('[ContentRepository] Rejecting IMDb ID $imdbId: TMDB title "$tmdbTitle" does not match post "$postClean". Falling back to title search.');
            }
          }
        }
      }

      // 3. Fallback title search on TMDB if still synthetic
      if ((!ManifestItem.isRealTmdbId(effectiveTmdbId) || (looksSynthetic && effectiveTmdbId == tmdbId)) &&
          scraped != null) {
        final pureTitle = MovieSiteScraperService.extractPureTitle(scraped.cleanTitle);
        final searchResults = await TmdbClient.instance.searchMulti(
          pureTitle.isNotEmpty ? pureTitle : scraped.cleanTitle,
        );
        for (final candidate in searchResults) {
          final candTitle = (candidate['title'] ?? candidate['name'] ?? '').toString();
          if (_isTitleMatchSane(candTitle, scraped.cleanTitle)) {
            final realId = candidate['id'] as int?;
            final realType = candidate['media_type']?.toString();
            if (realId != null) {
              effectiveTmdbId = realId;
              if (realType == 'tv' || realType == 'movie') {
                effectiveMediaType = realType!;
              }
              MovieSiteScraperService.instance.registerResolvedTmdb(tmdbId, realId, effectiveMediaType);
              break;
            }
          }
        }
      }

      if (postUrl != null && postUrl.isNotEmpty) {
        MovieSiteScraperService.instance.setPostUrl(tmdbId, postUrl);
        MovieSiteScraperService.instance.setPostUrl(effectiveTmdbId, postUrl);
      }

      final isTv = effectiveMediaType.toLowerCase() == 'tv' ||
          effectiveMediaType.toLowerCase() == 'series' ||
          effectiveMediaType.toLowerCase() == 'tv series';
      final resolvedMediaType = isTv ? 'tv' : 'movie';

      // 4 & 5. Fetch catalog/site seasons AND full TMDB details concurrently
      final siteSeasonsFuture = _resolveSiteSeasons(effectiveTmdbId, postUrl);
      final Future<Map<String, dynamic>?> tmdbFuture = ManifestItem.isRealTmdbId(effectiveTmdbId)
          ? (isTv
              ? TmdbClient.instance.getTvDetails(effectiveTmdbId)
              : TmdbClient.instance.getMovieDetails(effectiveTmdbId))
          : Future.value(null);

      final parallelRes = await Future.wait<dynamic>([siteSeasonsFuture, tmdbFuture]);
      final siteSeasons = parallelRes[0] as List<int>?;
      final tmdbDetails = parallelRes[1] as Map<String, dynamic>?;

      if (tmdbDetails == null) {
        if (scraped != null) {
          return ContentDetail(
            id: effectiveTmdbId,
            title: scraped.cleanTitle,
            description: scraped.overview,
            overview: scraped.overview,
            mediaType: resolvedMediaType,
            voteAverage: scraped.voteAverage,
            posterUrl: scraped.posterUrl,
            backdropUrl: scraped.backdropUrl ?? scraped.posterUrl,
            releaseYear: scraped.releaseYear,
            postUrl: postUrl,
            siteSeasonNumbers: siteSeasons,
            genres: null,
            watchLink: '',
            downloadLink: '',
          );
        }
        return null;
      }

      // Offload heavy credits/images/videos/seasons mapping to a background isolate
      final scrapedCleanTitle = scraped?.cleanTitle;
      final scrapedOverview = scraped?.overview;
      final scrapedVoteAverage = scraped?.voteAverage;
      final scrapedPosterUrl = scraped?.posterUrl;
      final scrapedBackdropUrl = scraped?.backdropUrl;
      final scrapedReleaseYear = scraped?.releaseYear;

      return await Isolate.run(() => _buildContentDetailIsolate(
            effectiveTmdbId: effectiveTmdbId,
            resolvedMediaType: resolvedMediaType,
            tmdbDetails: tmdbDetails,
            postUrl: postUrl,
            siteSeasons: siteSeasons,
            scrapedCleanTitle: scrapedCleanTitle,
            scrapedOverview: scrapedOverview,
            scrapedVoteAverage: scrapedVoteAverage,
            scrapedPosterUrl: scrapedPosterUrl,
            scrapedBackdropUrl: scrapedBackdropUrl,
            scrapedReleaseYear: scrapedReleaseYear,
          ));
    } catch (e, stack) {
      dev.log('[ContentRepo] fetchContentDetail error: $e', stackTrace: stack);
      return null;
    }
  }

  static ContentDetail _buildContentDetailIsolate({
    required int effectiveTmdbId,
    required String resolvedMediaType,
    required Map<String, dynamic> tmdbDetails,
    required String? postUrl,
    required List<int>? siteSeasons,
    required String? scrapedCleanTitle,
    required String? scrapedOverview,
    required double? scrapedVoteAverage,
    required String? scrapedPosterUrl,
    required String? scrapedBackdropUrl,
    required int? scrapedReleaseYear,
  }) {
    final title = tmdbDetails['title']?.toString() ??
        tmdbDetails['name']?.toString() ??
        (scrapedCleanTitle ?? 'Unknown');
    final overview = tmdbDetails['overview']?.toString() ?? scrapedOverview;
    final tmdbPosterUrl = TmdbClient.posterUrl(tmdbDetails['poster_path']?.toString());
    final tmdbBackdropUrl = TmdbClient.backdropUrl(tmdbDetails['backdrop_path']?.toString());
    final tmdbLogoUrl = _extractTmdbLogo(tmdbDetails);
    final trailerUrl = _extractTmdbTrailer(tmdbDetails);
    final tagline = tmdbDetails['tagline']?.toString();
    final voteAverage =
        (tmdbDetails['vote_average'] as num?)?.toDouble() ?? (scrapedVoteAverage ?? 0.0);
    final voteCount = (tmdbDetails['vote_count'] as num?)?.toInt();
    final runtime = (tmdbDetails['runtime'] as num?)?.toInt();
    final status = tmdbDetails['status']?.toString();
    final imdbId = tmdbDetails['imdb_id']?.toString();
    final genres = _parseGenres(tmdbDetails['genres']);
    final castMembers = _parseTmdbCredits(tmdbDetails);

    List<TmdbSeason>? tmdbSeasons;
    if (tmdbDetails['seasons'] is List) {
      tmdbSeasons = (tmdbDetails['seasons'] as List)
          .whereType<Map<String, dynamic>>()
          .map((s) => TmdbSeason.fromJson(s))
          .where((s) => s.seasonNumber > 0)
          .toList();
    }

    int? releaseYear = scrapedReleaseYear;
    final dateStr = tmdbDetails['release_date']?.toString() ??
        tmdbDetails['first_air_date']?.toString();
    if (dateStr != null && dateStr.length >= 4) {
      releaseYear = int.tryParse(dateStr.substring(0, 4)) ?? releaseYear;
    }

    final finalPoster = tmdbPosterUrl.isNotEmpty ? tmdbPosterUrl : scrapedPosterUrl;
    final finalBackdrop = tmdbBackdropUrl.isNotEmpty
        ? tmdbBackdropUrl
        : (scrapedBackdropUrl ?? finalPoster);

    return ContentDetail(
      id: effectiveTmdbId,
      title: title,
      description: overview,
      overview: overview,
      mediaType: resolvedMediaType,
      voteAverage: voteAverage,
      voteCount: voteCount,
      posterUrl: finalPoster,
      backdropUrl: finalBackdrop,
      logoUrl: tmdbLogoUrl,
      tmdbLogoUrl: tmdbLogoUrl,
      trailerUrl: trailerUrl,
      releaseDate: dateStr,
      releaseYear: releaseYear,
      genreIds: const [],
      genres: genres.isNotEmpty ? genres : null,
      castMembers: castMembers,
      tagline: tagline,
      runtime: runtime,
      status: status,
      imdbId: imdbId,
      postUrl: postUrl,
      siteSeasonNumbers: siteSeasons,
      numberOfSeasons: (tmdbDetails['number_of_seasons'] as num?)?.toInt() ??
          siteSeasons?.length ??
          (tmdbSeasons?.isNotEmpty == true ? tmdbSeasons!.length : 1),
      numberOfEpisodes: (tmdbDetails['number_of_episodes'] as num?)?.toInt(),
      tmdbSeasons: tmdbSeasons,
      watchLink: '',
      downloadLink: '',
    );
  }

  Future<List<EpisodeData>> fetchEpisodes(
    String entryId,
    int seasonNumber, {
    Map<String, List<String>>? seasonsData,
    bool isAdmin = false,
    List<int>? availableEpisodeNumbers,
  }) async {
    try {
      final tmdbId = int.tryParse(entryId) ?? 0;
      final tmdbSeasonDetails =
          await TmdbClient.instance.getSeasonDetails(tmdbId, seasonNumber);

      if (tmdbSeasonDetails == null &&
          (availableEpisodeNumbers == null || availableEpisodeNumbers.isEmpty)) {
        return [];
      }

      return await Isolate.run(() => _buildEpisodesIsolate(
            tmdbSeasonDetails: tmdbSeasonDetails,
            availableEpisodeNumbers: availableEpisodeNumbers,
          ));
    } catch (e, stack) {
      dev.log('[ContentRepo] fetchEpisodes error: $e', stackTrace: stack);

      if (availableEpisodeNumbers != null && availableEpisodeNumbers.isNotEmpty) {
        return availableEpisodeNumbers
            .map((epNum) => EpisodeData(
                  episodeNumber: epNum,
                  title: null,
                  description: null,
                  thumbnailUrl: null,
                  playLink: '',
                  downloadLink: '',
                ))
            .toList();
      }
      return [];
    }
  }

  static List<EpisodeData> _buildEpisodesIsolate({
    required Map<String, dynamic>? tmdbSeasonDetails,
    required List<int>? availableEpisodeNumbers,
  }) {
    List<EpisodeData> episodes = [];
    if (tmdbSeasonDetails != null) {
      final eps = tmdbSeasonDetails['episodes'] as List?;
      if (eps != null) {
        episodes = eps.map((e) {
          final t = TmdbEpisode.fromJson(e as Map<String, dynamic>);
          return EpisodeData(
            episodeNumber: t.episodeNumber,
            title: t.name,
            description: t.overview,
            thumbnailUrl: t.stillPath != null ? TmdbClient.thumbUrl(t.stillPath!) : null,
            runtime: t.runtime,
            airDate: t.airDate,
            voteAverage: t.voteAverage,
            playLink: '',
            downloadLink: '',
          );
        }).toList();
      }
    }

    if (availableEpisodeNumbers != null && availableEpisodeNumbers.isNotEmpty) {
      final Map<int, EpisodeData> tmdbMap = {};
      for (final ep in episodes) {
        if (ep.episodeNumber != null) {
          tmdbMap[ep.episodeNumber!] = ep;
        }
      }

      final List<EpisodeData> filtered = [];
      for (final epNum in availableEpisodeNumbers) {
        final matched = tmdbMap[epNum];
        if (matched != null) {
          filtered.add(matched);
        } else {
          filtered.add(EpisodeData(
            episodeNumber: epNum,
            title: null,
            description: null,
            thumbnailUrl: null,
            playLink: '',
            downloadLink: '',
          ));
        }
      }
      return filtered;
    }

    return episodes;
  }

  // ─── Fetch Similar Content ─────────────────────────────────────────────────
  Future<List<SimilarItem>> fetchSimilar(int tmdbId, String mediaType) async {
    try {
      final isTv = mediaType.toLowerCase() == 'tv' ||
          mediaType.toLowerCase() == 'series';
      final results = isTv
          ? await TmdbClient.instance.getSimilarTv(tmdbId)
          : await TmdbClient.instance.getSimilarMovies(tmdbId);
      if (results.isEmpty) return [];
      final resolvedType = isTv ? 'tv' : 'movie';
      return await Isolate.run(
        () => results.map((r) => SimilarItem.fromTmdbJson(r, resolvedType)).toList(),
      );
    } catch (e) {
      dev.log('[ContentRepo] fetchSimilar error: $e');
      return [];
    }
  }

  // ─── Fetch Reviews ─────────────────────────────────────────────────────────
  Future<List<ReviewItem>> fetchReviews(int tmdbId, String mediaType) async {
    try {
      final results = await TmdbClient.instance.getReviews(tmdbId, mediaType);
      if (results.isEmpty) return [];
      return await Isolate.run(
        () => results.map((r) => ReviewItem.fromTmdbJson(r)).toList(),
      );
    } catch (e) {
      dev.log('[ContentRepo] fetchReviews error: $e');
      return [];
    }
  }
}
