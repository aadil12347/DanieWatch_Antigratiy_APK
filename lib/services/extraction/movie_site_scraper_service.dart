import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:developer' as dev;
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/clients/tmdb_client.dart';
import '../../data/services/database_sync_service.dart';
import '../../domain/models/manifest_item.dart';
import 'dynamic_urls.dart';

class ScrapedSiteCard {
  final String site; // 'vegamovies' | 'rogmovies'
  final String postUrl;
  final String posterUrl;
  final String title;
  final double rating;
  final DateTime? datePublished;

  ScrapedSiteCard({
    required this.site,
    required this.postUrl,
    required this.posterUrl,
    required this.title,
    this.rating = 7.0,
    this.datePublished,
  });
}

class MovieSiteScraperService {
  MovieSiteScraperService._();
  static final MovieSiteScraperService instance = MovieSiteScraperService._();

  static String get vegaBaseUrl => DynamicUrls.vegaBase;
  static String get rogBaseUrl => DynamicUrls.rogBase;

  static final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 20),
    headers: {
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'en-US,en;q=0.9',
    },
    followRedirects: true,
    maxRedirects: 5,
  ));

  static const String edgeWorkerUrl =
      String.fromEnvironment('EDGE_WORKER_URL', defaultValue: '');
  static const String _legacyDiskCacheKeyHome = 'daniewatch_scraped_home_v1';
  static const String _legacyDiskCacheKeyCategories = 'daniewatch_scraped_cats_v1';
  static const String _homeCacheFileName = 'scraped_home_v2.json';
  static const String _catsCacheFileName = 'scraped_cats_v2.json';
  static const Duration _staleDuration = Duration(minutes: 5);

  // Memory management constants — prevent unbounded growth → OOM crashes
  static const int _maxItemMapSize = 5000;
  static const int _maxPostUrlMapSize = 5000;
  static const int _maxPostImdbCacheSize = 500;
  static const int _maxCategoryPageCacheSize = 60;

  // Pre-compiled regular expressions (avoids repeated compilation on low-end CPUs)
  static final RegExp _excludedShowPatterns = RegExp(
    r'roadies|bigg?\s*boss|dance\s*master|hustle|top\s*1\s*%|top\s*1\s*percent|sa\s*re\s*ga\s*ma|sare\s*gama|best\s*dancer|beat\s*dancer|khatron\s*ke\s*khiladi|got\s*latent|kapil\s*show|reality|tv-show|rise\s*and\s*fall|family\s*full\s*house|indian\s*idol|splitsvilla|super\s*singer|masterchef|voice\s*of\s*india|jhalak\s*dikhhla\s*jaa|nach\s*baliye|comedy\s*circus|laughter\s*challenge|fear\s*factor|lock\s*upp|temptation\s*island|talent\s*hunt|competition',
    caseSensitive: false,
  );
  static final RegExp _ampNumRegex = RegExp(r'&#038;', caseSensitive: false);
  static final RegExp _ampNamedRegex = RegExp(r'&amp;', caseSensitive: false);
  static final RegExp _ndashEntityRegex = RegExp(r'&#8211;', caseSensitive: false);
  static final RegExp _rsquoEntityRegex = RegExp(r'&#8217;', caseSensitive: false);
  static final RegExp _quotEntityRegex = RegExp(r'&quot;', caseSensitive: false);
  static final RegExp _htmlTagRegex = RegExp(r'<[^>]+>');
  static final RegExp _multiSpaceRegex = RegExp(r'\s+');
  static final RegExp _scriptBlockRegex =
      RegExp(r'<script[\s\S]*?<\/script>', caseSensitive: false);
  static final RegExp _styleBlockRegex =
      RegExp(r'<style[\s\S]*?<\/style>', caseSensitive: false);
  static final RegExp _cardBlockRegex = RegExp(
    r'<div class="poster-card"[^>]*>([\s\S]*?)(?=<div class="poster-card"|<\/section>|<\/main>|<nav class="pagination"|$)',
    caseSensitive: false,
  );
  static final RegExp _cardUrlRegex = RegExp(
    r'<meta itemprop="url" content="([^"]+)"|href="([^"]+)"',
    caseSensitive: false,
  );
  static final RegExp _cardImgRegex = RegExp(
    r'<img[^>]+(?:src|data-src)="([^"]+)"',
    caseSensitive: false,
  );
  static final RegExp _cardAltRegex = RegExp(r'alt="([^"]+)"', caseSensitive: false);
  static final RegExp _cardTitleTagRegex = RegExp(
    r'class="poster-title"[^>]*>([\s\S]*?)<\/(?:p|div|h\d)>',
    caseSensitive: false,
  );
  static final RegExp _cardRateRegex = RegExp(
    r'itemprop="ratingValue" content="([^"]+)"|imdb-score[^>]*>[^\d]*(\d+\.?\d*)',
    caseSensitive: false,
  );
  static final RegExp _cardTimeRegex =
      RegExp(r'<time[^>]*datetime="([^"]+)"', caseSensitive: false);
  static final RegExp _imdbLinkRegex =
      RegExp(r'imdb\.com/title/(tt\d+)', caseSensitive: false);
  static final RegExp _imdbBlockRegex =
      RegExp(r'imdb[\s\S]{1,100}?(tt\d{6,10})', caseSensitive: false);
  static final RegExp _imdbTtRegex = RegExp(r'\b(tt\d{6,10})\b', caseSensitive: false);
  static final RegExp _downloadPrefixRegex = RegExp(r'^download\s+');
  static final RegExp _nonAlnumSplitRegex = RegExp(r'[^a-z0-9]+');
  static final RegExp _nonAlnumStripRegex = RegExp(r'[^a-z0-9]');
  static final RegExp _seriesHintRegex = RegExp(
    r'season|\bs\d+\b|series|k-drama|episode|tv-show',
    caseSensitive: false,
  );

  // Trailing debounce timer so rapid category refreshes coalesce without dropping the final state
  Timer? _saveDebounceTimer;

  bool _isDiskCacheLoaded = false;
  bool get isDiskCacheLoaded => _isDiskCacheLoaded;
  Future<void>? _loadingDiskCacheFuture;
  String? _supportDirPath;

  DateTime? _lastHomeFetchTime;
  DateTime? _lastCategoryFetchTime;

  /// Callback invoked when background refresh completes with fresh data.
  void Function()? onHomeRefreshed;
  void Function()? onCategoriesRefreshed;

  final StreamController<({String category, List<ManifestItem> items})>
      _categoryRefreshedController =
      StreamController<({String category, List<ManifestItem> items})>.broadcast();

  Stream<({String category, List<ManifestItem> items})>
      get categoryRefreshedStream => _categoryRefreshedController.stream;

  final Map<String, DateTime> _lastCategoryRefreshTimes = {};
  static const Duration _categoryCooldown = Duration(minutes: 30);

  bool shouldRefreshCategory(String key) {
    final lastTime = _lastCategoryRefreshTimes[key.toLowerCase().trim()];
    if (lastTime == null) return true;
    return DateTime.now().difference(lastTime) > _categoryCooldown;
  }

  Map<String, ManifestItem>? _titleIndexMap;
  int _lastIndexedMapLength = 0;
  Future<Map<String, ManifestItem>>? _buildingTitleIndexFuture;

  /// Returns an already-built title index immediately if available (including
  /// the off-thread index from [DatabaseSyncService]), avoiding 20,000 regex runs
  /// on the UI isolate.
  Map<String, ManifestItem> _getTitleIndexSync(Map<String, ManifestItem>? localMap) {
    final dbIndex = DatabaseSyncService.instance.cachedTitleIndex;
    if (dbIndex != null && dbIndex.isNotEmpty) {
      return dbIndex;
    }
    if (localMap == null || localMap.isEmpty) {
      return const {};
    }
    if (_titleIndexMap != null && _lastIndexedMapLength == localMap.length) {
      return _titleIndexMap!;
    }
    // Kick off background build if not yet built; return empty for sync caller
    unawaited(_getTitleIndexAsync(localMap));
    return _titleIndexMap ?? const {};
  }

  Future<Map<String, ManifestItem>> _getTitleIndexAsync(
    Map<String, ManifestItem>? localMap,
  ) async {
    final dbIndex = DatabaseSyncService.instance.cachedTitleIndex;
    if (dbIndex != null && dbIndex.isNotEmpty) {
      return dbIndex;
    }
    if (localMap == null || localMap.isEmpty) {
      return const {};
    }
    if (_titleIndexMap != null && _lastIndexedMapLength == localMap.length) {
      return _titleIndexMap!;
    }
    if (_buildingTitleIndexFuture != null) {
      return _buildingTitleIndexFuture!;
    }
    final itemsSnapshot = localMap.values.toList(growable: false);
    final expectedLen = localMap.length;
    final future = Isolate.run(() {
      final index = <String, ManifestItem>{};
      for (final item in itemsSnapshot) {
        final clean = item.cleanTitle.toLowerCase().trim();
        if (clean.isNotEmpty) {
          index[clean] = item;
        }
      }
      return Map<String, ManifestItem>.unmodifiable(index);
    }).then((built) {
      _titleIndexMap = built;
      _lastIndexedMapLength = expectedLen;
      return built;
    }).whenComplete(() {
      _buildingTitleIndexFuture = null;
    });
    _buildingTitleIndexFuture = future;
    return future;
  }

  // Cache in-memory for live session
  List<ManifestItem>? _cachedCarousel;
  List<ManifestItem>? _cachedTop10Indian;
  List<ManifestItem>? _cachedTop10HindiDub;
  Future<Map<String, List<ManifestItem>>>? _pendingTopLists;
  final Map<String, Future<List<ManifestItem>>> _pendingCategoryPages = {};
  final Map<String, List<ManifestItem>> _categoryPageCache = {};
  final Map<String, ManifestItem> _itemMap = {};
  final Map<String, String> _postUrlMap = {};
  final Map<String, String> _postImdbCache = {};
  final Map<int, int> _resolvedTmdbIds = {};
  final Map<int, String> _resolvedMediaTypes = {};

  /// True if top lists are already loaded in memory (disk cache or live)
  bool get hasHomeTopListsCache =>
      _cachedTop10Indian != null && _cachedTop10HindiDub != null;

  final Map<String, int> _categoryTotalPages = {
    'dual-audio': 778,
    'dualaudio': 778,
    'indian': 392,
    'bollywood': 392,
    'all': 778,
    'explore': 778,
    'search': 778,
    'korean': 15,
    'k-drama': 15,
    'kdrama': 15,
    'chinese': 12,
    'anime': 15,
    'animation': 74,
    'action': 260,
    'sci-fi': 120,
    'scifi': 120,
    'comedy': 160,
    'thriller': 180,
    'horror': 110,
    'romance': 130,
    'adventure': 150,
    'crime': 140,
    'drama': 320,
    'mystery': 90,
    'fantasy': 110,
    'hollywood': 150,
    'punjabi': 25,
    'pakistani': 20,
  };

  int getTotalPages(String categorySlug) {
    final key = categorySlug.toLowerCase().trim();
    return _categoryTotalPages[key] ?? 100;
  }

  void updateCategoryTotalPages(String categorySlug, int maxPages) {
    final key = categorySlug.toLowerCase().trim();
    if (maxPages > 0) {
      _categoryTotalPages[key] = maxPages;
      dev.log('[MovieSiteScraperService] Dynamic total pages for $key set to $maxPages');
    }
  }

  /// Live fetches total page counts from Typesense in background without blocking UI.
  Future<void> fetchLiveTotalPages() async {
    try {
      final results = await Future.wait([
        _dio
            .get<String>(
              '$vegaBaseUrl/ts-search.php?q=&page=1',
              options: Options(responseType: ResponseType.plain),
            )
            .then((r) => r.data)
            .catchError((_) => null),
        _dio
            .get<String>(
              '$rogBaseUrl/ts-search.php?q=&page=1',
              options: Options(responseType: ResponseType.plain),
            )
            .then((r) => r.data)
            .catchError((_) => null),
        _dio
            .get<String>(
              '$vegaBaseUrl/ts-search.php?q=Chinese&page=1',
              options: Options(responseType: ResponseType.plain),
            )
            .then((r) => r.data)
            .catchError((_) => null),
      ]);

      final r0 = results[0];
      final r1 = results[1];
      final r2 = results[2];

      final counts = await Isolate.run(() {
        int parseFound(String? raw) {
          if (raw == null || raw.isEmpty) return 0;
          try {
            final data = jsonDecode(raw) as Map<String, dynamic>;
            return (data['found'] as num?)?.toInt() ?? 0;
          } catch (_) {
            return 0;
          }
        }

        return (parseFound(r0), parseFound(r1), parseFound(r2));
      });

      if (counts.$1 > 0) {
        final pages = (counts.$1 / 18).ceil();
        _categoryTotalPages['dual-audio'] = pages;
        _categoryTotalPages['dualaudio'] = pages;
        _categoryTotalPages['all'] = pages;
        _categoryTotalPages['explore'] = pages;
        _categoryTotalPages['search'] = pages;
        dev.log('[MovieSiteScraperService] Live Vega total pages: $pages (${counts.$1} posts)');
      }

      if (counts.$2 > 0) {
        final pages = (counts.$2 / 20).ceil();
        _categoryTotalPages['indian'] = pages;
        _categoryTotalPages['bollywood'] = pages;
        dev.log('[MovieSiteScraperService] Live Rog total pages: $pages (${counts.$2} posts)');
      }

      if (counts.$3 > 0) {
        final pages = (counts.$3 / 15).ceil();
        _categoryTotalPages['chinese'] = pages;
        dev.log('[MovieSiteScraperService] Live Chinese total pages: $pages (${counts.$3} posts)');
      }
    } catch (e) {
      dev.log('[MovieSiteScraperService] Error live fetching total pages: $e');
    }
  }

  void registerResolvedTmdb(int fastId, int tmdbId, String mediaType) {
    _resolvedTmdbIds[fastId] = tmdbId;
    _resolvedMediaTypes[fastId] = mediaType;
  }

  int getResolvedTmdbId(int fastId) => _resolvedTmdbIds[fastId] ?? fastId;
  String getResolvedMediaType(int fastId, String fallback) =>
      _resolvedMediaTypes[fastId] ?? fallback;

  String? getPostUrl(dynamic fastId) => _postUrlMap[fastId?.toString() ?? ''];

  void setPostUrl(dynamic fastId, String postUrl) {
    if (fastId != null && postUrl.isNotEmpty) {
      _postUrlMap[fastId.toString()] = postUrl;
    }
  }

  /// Fetches IMDb ID from a post's detail page off the main isolate.
  Future<String?> fetchImdbIdFromPostUrl(String postUrl) async {
    if (postUrl.isEmpty) return null;
    final cached = _postImdbCache[postUrl];
    if (cached != null) return cached;

    try {
      final html = await fetchHtml(postUrl);
      if (html == null || html.isEmpty) return null;

      final extracted = await Isolate.run(() => _extractImdbIdIsolate(html));
      if (extracted != null && extracted.isNotEmpty) {
        _postImdbCache[postUrl] = extracted;
        return extracted;
      }
    } catch (e) {
      dev.log('[MovieSiteScraperService] Failed to extract IMDb from $postUrl: $e');
    }
    return null;
  }

  static String? _extractImdbIdIsolate(String html) {
    final linkMatch = _imdbLinkRegex.firstMatch(html);
    if (linkMatch != null) return linkMatch.group(1);

    final blockMatch = _imdbBlockRegex.firstMatch(html);
    if (blockMatch != null) return blockMatch.group(1);

    final ttMatch = _imdbTtRegex.firstMatch(html);
    if (ttMatch != null) return ttMatch.group(1);

    return null;
  }

  Map<String, ManifestItem> get itemMap => _itemMap;
  bool get hasMemoryCache =>
      _cachedTop10Indian != null && _cachedTop10HindiDub != null;
  List<ManifestItem>? get cachedTop10Indian => _cachedTop10Indian;
  List<ManifestItem>? get cachedTop10HindiDub => _cachedTop10HindiDub;
  List<ManifestItem>? get cachedCarousel => _cachedCarousel;
  List<ManifestItem>? getCachedCategory(String key) =>
      _categoryPageCache['${key.toLowerCase().trim()}_page_1'];

  static bool isExcludedShow(String title) => _excludedShowPatterns.hasMatch(title);
  static bool isExcludedIndianShow(String title) => isExcludedShow(title);

  Future<String> _resolveSupportDirPath() async {
    final existing = _supportDirPath;
    if (existing != null) return existing;
    final dir = await getApplicationSupportDirectory();
    _supportDirPath = dir.path;
    return dir.path;
  }

  /// Deduplicated disk cache loader — concurrent callers share the single isolate run.
  Future<void> loadDiskCache() {
    if (_isDiskCacheLoaded) return Future.value();
    if (_loadingDiskCacheFuture != null) return _loadingDiskCacheFuture!;
    _loadingDiskCacheFuture = _doLoadDiskCache().whenComplete(() {
      _loadingDiskCacheFuture = null;
    });
    return _loadingDiskCacheFuture!;
  }

  Future<void> _doLoadDiskCache() async {
    if (_isDiskCacheLoaded) return;
    try {
      final dirPath = await _resolveSupportDirPath();
      final homePath = '$dirPath/$_homeCacheFileName';
      final catsPath = '$dirPath/$_catsCacheFileName';

      final existsCheck = await Future.wait([
        File(homePath).exists(),
        File(catsPath).exists(),
      ]);
      bool hasHomeFile = existsCheck[0];
      bool hasCatsFile = existsCheck[1];

      String? legacyHome;
      String? legacyCats;

      if (!hasHomeFile || !hasCatsFile) {
        try {
          final prefs = await SharedPreferences.getInstance();
          legacyHome = prefs.getString(_legacyDiskCacheKeyHome);
          legacyCats = prefs.getString(_legacyDiskCacheKeyCategories);
          if (legacyHome != null) unawaited(prefs.remove(_legacyDiskCacheKeyHome));
          if (legacyCats != null) unawaited(prefs.remove(_legacyDiskCacheKeyCategories));
        } catch (_) {}
      }

      String? baseAsset;
      final needHomeFallback = !hasHomeFile && (legacyHome == null || legacyHome.isEmpty);
      final needCatsFallback = !hasCatsFile && (legacyCats == null || legacyCats.isEmpty);
      if (needHomeFallback || needCatsFallback) {
        try {
          baseAsset = await rootBundle.loadString('assets/base_home.json');
        } catch (e) {
          dev.log('[MovieSiteScraperService] ⚠️ Error loading bundled base_home.json: $e');
        }
      }

      // Read files, decode JSON, construct models, and persist seed files in ONE isolate pass
      final parsed = await Isolate.run(() => _loadAndParseDiskCacheIsolate(
            homePath: homePath,
            catsPath: catsPath,
            legacyHome: legacyHome,
            legacyCats: legacyCats,
            baseAsset: baseAsset,
          ));

      if (parsed.top10Indian != null) {
        _cachedTop10Indian = parsed.top10Indian;
        for (final item in _cachedTop10Indian!) {
          _itemMap[item.id.toString()] = item;
          if (item.postUrl != null && item.postUrl!.isNotEmpty) {
            _postUrlMap[item.id.toString()] = item.postUrl!;
          }
        }
      }
      if (parsed.top10HindiDub != null) {
        _cachedTop10HindiDub = parsed.top10HindiDub;
        for (final item in _cachedTop10HindiDub!) {
          _itemMap[item.id.toString()] = item;
          if (item.postUrl != null && item.postUrl!.isNotEmpty) {
            _postUrlMap[item.id.toString()] = item.postUrl!;
          }
        }
      }
      if (parsed.carousel != null) {
        _cachedCarousel = parsed.carousel;
        for (final item in _cachedCarousel!) {
          _itemMap[item.id.toString()] = item;
          if (item.postUrl != null && item.postUrl!.isNotEmpty) {
            _postUrlMap[item.id.toString()] = item.postUrl!;
          }
        }
      }
      if (parsed.categories != null) {
        for (final entry in parsed.categories!.entries) {
          _categoryPageCache['${entry.key}_page_1'] = entry.value;
          for (final item in entry.value) {
            _itemMap[item.id.toString()] = item;
            if (item.postUrl != null && item.postUrl!.isNotEmpty) {
              _postUrlMap[item.id.toString()] = item.postUrl!;
            }
          }
        }
      }

      _categoryPageCache['search_page_1'] ??=
          _categoryPageCache['all_page_1'] ?? _categoryPageCache['dual-audio_page_1'] ?? [];
      _categoryPageCache['explore_page_1'] ??=
          _categoryPageCache['all_page_1'] ?? _categoryPageCache['dual-audio_page_1'] ?? [];

      _isDiskCacheLoaded = true;
      dev.log('[MovieSiteScraperService] Loaded disk cache (instant base)');
    } catch (e) {
      dev.log('[MovieSiteScraperService] Error reading disk cache: $e');
    }
  }

  /// Returns cached category items synchronously (0ms) if already loaded in memory
  List<ManifestItem>? getCategoryPageSync(String categoryOrGenre, {int page = 1}) {
    final key = categoryOrGenre.toLowerCase().trim();
    final cacheKey = '${key}_page_$page';
    final items = _categoryPageCache[cacheKey];
    if (items != null && items.isNotEmpty) return items;
    if (page == 1) {
      if (key == 'search' || key == 'explore') {
        return _categoryPageCache['all_page_1'] ??
            _categoryPageCache['dual-audio_page_1'];
      }
      if (key == 'indian') {
        return _categoryPageCache['bollywood_page_1'];
      }
      if (key == 'bollywood') {
        return _categoryPageCache['indian_page_1'];
      }
      if (key == 'dual-audio' || key == 'dualaudio') {
        return _categoryPageCache['all_page_1'];
      }
    }
    return null;
  }

  /// Batch-loads multiple category JSON files in a SINGLE isolate call,
  /// preventing 9 sequential isolate spawns during cold start.
  Future<Map<String, List<ManifestItem>>> loadCategoriesDiskCacheBatch(
    List<String> categorySlugs,
  ) async {
    final result = <String, List<ManifestItem>>{};
    final missingRaw = <String, String>{};

    SharedPreferences? prefs;
    for (final rawSlug in categorySlugs) {
      final key = rawSlug.toLowerCase().trim();
      final existing = _categoryPageCache['${key}_page_1'];
      if (existing != null && existing.isNotEmpty) {
        result[key] = existing;
        continue;
      }

      try {
        prefs ??= await SharedPreferences.getInstance();
        String? raw = prefs.getString('daniewatch_cat_${key}_v1');
        if (raw == null || raw.isEmpty) {
          try {
            raw = await rootBundle.loadString('assets/categories/$key.json');
          } catch (_) {
            if (key == 'k-drama') {
              try {
                raw = await rootBundle.loadString('assets/categories/korean.json');
              } catch (_) {}
            } else if (key == 'indian') {
              try {
                raw = await rootBundle.loadString('assets/categories/bollywood.json');
              } catch (_) {}
            }
          }
        }
        if (raw != null && raw.isNotEmpty) {
          missingRaw[key] = raw;
        }
      } catch (_) {}
    }

    if (missingRaw.isNotEmpty) {
      final parsedBatch = await Isolate.run(() {
        final out = <String, List<ManifestItem>>{};
        for (final entry in missingRaw.entries) {
          final parsed = _parseSingleCategoryIsolate(entry.value);
          if (parsed.isNotEmpty) {
            out[entry.key] = parsed;
          }
        }
        return out;
      });

      for (final entry in parsedBatch.entries) {
        _categoryPageCache['${entry.key}_page_1'] = entry.value;
        for (final it in entry.value) {
          _itemMap[it.id.toString()] = it;
          if (it.postUrl != null && it.postUrl!.isNotEmpty) {
            _postUrlMap[it.id.toString()] = it.postUrl!;
          }
        }
        result[entry.key] = entry.value;
      }
    }

    return result;
  }

  /// Loads an individual category's base JSON on demand.
  Future<List<ManifestItem>> loadCategoryDiskCache(String categoryOrGenre) async {
    final key = categoryOrGenre.toLowerCase().trim();
    final batch = await loadCategoriesDiskCacheBatch([key]);
    return batch[key] ?? const [];
  }

  static List<ManifestItem> _parseSingleCategoryIsolate(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      List<dynamic>? rawList;
      if (decoded is List) {
        rawList = decoded;
      } else if (decoded is Map<String, dynamic> && decoded['items'] is List) {
        rawList = decoded['items'] as List;
      }
      if (rawList != null) {
        final deduped = <ManifestItem>[];
        final seenIds = <int>{};
        final seenTitles = <String>{};
        for (final elem in rawList) {
          if (elem is! Map<String, dynamic>) continue;
          final item = ManifestItem.fromJson(elem);
          final cleanTitle =
              ManifestItem.cleanPostTitle(item.title).toLowerCase().trim();
          if (seenIds.contains(item.id) ||
              (cleanTitle.isNotEmpty && seenTitles.contains(cleanTitle))) {
            continue;
          }
          seenIds.add(item.id);
          if (cleanTitle.isNotEmpty) seenTitles.add(cleanTitle);
          deduped.add(item);
        }
        return List<ManifestItem>.unmodifiable(deduped);
      }
    } catch (_) {}
    return const [];
  }

  static void _writeAtomicSync(String filePath, String content) {
    final tmp = File('$filePath.tmp');
    tmp.writeAsStringSync(content, flush: true);
    try {
      tmp.renameSync(filePath);
    } catch (_) {
      tmp.copySync(filePath);
      if (tmp.existsSync()) tmp.deleteSync();
    }
  }

  static _ParsedDiskCache _loadAndParseDiskCacheIsolate({
    required String homePath,
    required String catsPath,
    required String? legacyHome,
    required String? legacyCats,
    required String? baseAsset,
  }) {
    String? rawHome = legacyHome;
    if (rawHome == null || rawHome.isEmpty) {
      try {
        final f = File(homePath);
        if (f.existsSync()) {
          final s = f.readAsStringSync();
          if (s.isNotEmpty && s != '{}') rawHome = s;
        } else if (legacyHome != null && legacyHome.isNotEmpty) {
          _writeAtomicSync(homePath, legacyHome);
        }
      } catch (_) {}
    } else {
      try {
        _writeAtomicSync(homePath, rawHome);
      } catch (_) {}
    }

    String? rawCats = legacyCats;
    if (rawCats == null || rawCats.isEmpty) {
      try {
        final f = File(catsPath);
        if (f.existsSync()) {
          final s = f.readAsStringSync();
          if (s.isNotEmpty && s != '{}') rawCats = s;
        }
      } catch (_) {}
    } else {
      try {
        _writeAtomicSync(catsPath, rawCats);
      } catch (_) {}
    }

    Map<String, dynamic>? assetData;
    if (baseAsset != null && baseAsset.isNotEmpty) {
      try {
        assetData = jsonDecode(baseAsset) as Map<String, dynamic>?;
      } catch (_) {}
    }

    Map<String, dynamic>? homeData;
    if (rawHome != null && rawHome.isNotEmpty && rawHome != '{}') {
      try {
        homeData = jsonDecode(rawHome) as Map<String, dynamic>?;
      } catch (_) {}
    }
    if ((homeData == null || homeData.isEmpty) &&
        assetData != null &&
        assetData['home'] is Map) {
      homeData = assetData['home'] as Map<String, dynamic>;
      try {
        _writeAtomicSync(homePath, jsonEncode(homeData));
      } catch (_) {}
    }

    List<ManifestItem>? top10Indian;
    List<ManifestItem>? top10HindiDub;
    List<ManifestItem>? carousel;

    if (homeData != null) {
      if (homeData['top10Indian'] is List) {
        top10Indian = List<ManifestItem>.unmodifiable(
          (homeData['top10Indian'] as List)
              .map((e) => ManifestItem.fromJson(e as Map<String, dynamic>)),
        );
      }
      if (homeData['top10HindiDub'] is List) {
        top10HindiDub = List<ManifestItem>.unmodifiable(
          (homeData['top10HindiDub'] as List)
              .map((e) => ManifestItem.fromJson(e as Map<String, dynamic>)),
        );
      }
      if (homeData['carousel'] is List) {
        carousel = List<ManifestItem>.unmodifiable(
          (homeData['carousel'] as List)
              .map((e) => ManifestItem.fromJson(e as Map<String, dynamic>)),
        );
      }
    }

    Map<String, dynamic>? catsData;
    if (rawCats != null && rawCats.isNotEmpty && rawCats != '{}') {
      try {
        catsData = jsonDecode(rawCats) as Map<String, dynamic>?;
      } catch (_) {}
    }
    if ((catsData == null || catsData.isEmpty) &&
        assetData != null &&
        assetData['cats'] is Map) {
      catsData = assetData['cats'] as Map<String, dynamic>;
      try {
        _writeAtomicSync(catsPath, jsonEncode(catsData));
      } catch (_) {}
    }

    Map<String, List<ManifestItem>>? categories;
    if (catsData != null) {
      categories = <String, List<ManifestItem>>{};
      for (final entry in catsData.entries) {
        if (entry.value is List) {
          final deduped = <ManifestItem>[];
          final seenIds = <int>{};
          final seenTitles = <String>{};
          for (final elem in (entry.value as List)) {
            if (elem is! Map<String, dynamic>) continue;
            final item = ManifestItem.fromJson(elem);
            final cleanTitle =
                ManifestItem.cleanPostTitle(item.title).toLowerCase().trim();
            if (seenIds.contains(item.id) ||
                (cleanTitle.isNotEmpty && seenTitles.contains(cleanTitle))) {
              continue;
            }
            seenIds.add(item.id);
            if (cleanTitle.isNotEmpty) seenTitles.add(cleanTitle);
            deduped.add(item);
          }
          categories[entry.key] = List<ManifestItem>.unmodifiable(deduped);
        }
      }
    }

    return _ParsedDiskCache(
      top10Indian: top10Indian,
      top10HindiDub: top10HindiDub,
      carousel: carousel,
      categories: categories,
    );
  }

  /// Saves current scraped items to local disk off the main UI isolate.
  Future<void> saveDiskCache({bool immediate = false}) async {
    _saveDebounceTimer?.cancel();
    if (immediate) {
      await _performSaveDiskCache();
      return;
    }
    _saveDebounceTimer = Timer(const Duration(seconds: 3), () {
      unawaited(_performSaveDiskCache());
    });
  }

  Future<void> _performSaveDiskCache() async {
    try {
      final dirPath = await _resolveSupportDirPath();
      final homePath = '$dirPath/$_homeCacheFileName';
      final catsPath = '$dirPath/$_catsCacheFileName';

      final indianSnap = _cachedTop10Indian != null
          ? List<ManifestItem>.of(_cachedTop10Indian!, growable: false)
          : null;
      final hindiSnap = _cachedTop10HindiDub != null
          ? List<ManifestItem>.of(_cachedTop10HindiDub!, growable: false)
          : null;
      final carouselSnap = (_cachedCarousel ?? _cachedTop10Indian) != null
          ? List<ManifestItem>.of(_cachedCarousel ?? _cachedTop10Indian!, growable: false)
          : null;

      final catSnaps = <String, List<ManifestItem>>{};
      for (final entry in _categoryPageCache.entries) {
        if (entry.key.endsWith('_page_1') && entry.value.isNotEmpty) {
          final catName = entry.key.substring(0, entry.key.length - 7);
          catSnaps[catName] = List<ManifestItem>.of(entry.value, growable: false);
        }
      }

      // Run .toJson(), jsonEncode(), AND atomic file writes entirely inside Isolate.run
      await Isolate.run(() {
        if (indianSnap != null && hindiSnap != null) {
          final homeData = <String, dynamic>{
            'top10Indian': indianSnap.map((e) => e.toJson()).toList(),
            'top10HindiDub': hindiSnap.map((e) => e.toJson()).toList(),
            'carousel': (carouselSnap ?? indianSnap).map((e) => e.toJson()).toList(),
            'timestamp': DateTime.now().toIso8601String(),
          };
          _writeAtomicSync(homePath, jsonEncode(homeData));
        }

        if (catSnaps.isNotEmpty) {
          final catMap = <String, List<Map<String, dynamic>>>{
            for (final e in catSnaps.entries)
              e.key: e.value.map((m) => m.toJson()).toList(),
          };
          _writeAtomicSync(catsPath, jsonEncode(catMap));
        }
      });
    } catch (e) {
      dev.log('[MovieSiteScraperService] Error saving disk cache: $e');
    }
  }

  /// Non-destructive refresh for pull-to-refresh on HomeScreen:
  /// keeps existing cards visible in memory while fetching fresh homepage lists
  /// off-thread, then updates caches atomically and queues gentle category refresh.
  Future<void> refreshHomeForPullToRefresh({
    Map<String, ManifestItem>? localMap,
  }) async {
    _lastHomeFetchTime = null;
    _lastCategoryFetchTime = null;
    _lastCategoryRefreshTimes.clear();

    try {
      await fetchHomeTopLists(localMap: localMap, forceRefresh: true);
    } catch (e) {
      dev.log('[MovieSiteScraperService] Pull-to-refresh home top lists error: $e');
    }

    // Queue gentle sequential background refresh for category rows so pull-to-refresh
    // completes immediately without firing 27 simultaneous category HTTP scrapes.
    const bgCategories = [
      'korean',
      'chinese',
      'anime',
      'action',
      'sci-fi',
      'comedy',
      'thriller',
      'horror',
      'romance',
    ];
    for (final slug in bgCategories) {
      _backgroundRefreshCategory(slug, localMap: localMap);
    }
  }

  void clearCache() {
    _saveDebounceTimer?.cancel();
    _cachedCarousel = null;
    _cachedTop10Indian = null;
    _cachedTop10HindiDub = null;
    _pendingTopLists = null;
    _pendingCategoryPages.clear();
    _categoryPageCache.clear();
    _itemMap.clear();
    _postUrlMap.clear();
    _postImdbCache.clear();
    _resolvedTmdbIds.clear();
    _resolvedMediaTypes.clear();
    _lastHomeFetchTime = null;
    _lastCategoryFetchTime = null;
    _isDiskCacheLoaded = false;
  }

  void _trimCaches() {
    if (_categoryPageCache.length > _maxCategoryPageCacheSize) {
      final nonPage1Keys = _categoryPageCache.keys
          .where((k) => !k.endsWith('_page_1'))
          .toList();
      final excess = _categoryPageCache.length - _maxCategoryPageCacheSize;
      for (final k in nonPage1Keys.take(excess)) {
        _categoryPageCache.remove(k);
      }
    }
    if (_itemMap.length > _maxItemMapSize) {
      final excess = _itemMap.length - _maxItemMapSize;
      final keysToRemove = _itemMap.keys.take(excess).toList();
      for (final k in keysToRemove) {
        _itemMap.remove(k);
      }
    }
    if (_postUrlMap.length > _maxPostUrlMapSize) {
      final excess = _postUrlMap.length - _maxPostUrlMapSize;
      final keysToRemove = _postUrlMap.keys.take(excess).toList();
      for (final k in keysToRemove) {
        _postUrlMap.remove(k);
      }
    }
    if (_postImdbCache.length > _maxPostImdbCacheSize) {
      final excess = _postImdbCache.length - _maxPostImdbCacheSize;
      final keysToRemove = _postImdbCache.keys.take(excess).toList();
      for (final k in keysToRemove) {
        _postImdbCache.remove(k);
      }
    }
    if (_resolvedTmdbIds.length > _maxItemMapSize) {
      final excess = _resolvedTmdbIds.length - _maxItemMapSize;
      final keysToRemove = _resolvedTmdbIds.keys.take(excess).toList();
      for (final k in keysToRemove) {
        _resolvedTmdbIds.remove(k);
        _resolvedMediaTypes.remove(k);
      }
    }
  }

  Future<void> clearDiskCache() async {
    try {
      _saveDebounceTimer?.cancel();
      final dirPath = await _resolveSupportDirPath();
      await Isolate.run(() {
        for (final name in [_homeCacheFileName, _catsCacheFileName]) {
          final f = File('$dirPath/$name');
          if (f.existsSync()) f.deleteSync();
        }
      });
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_legacyDiskCacheKeyHome);
      await prefs.remove(_legacyDiskCacheKeyCategories);
      _isDiskCacheLoaded = false;
    } catch (e) {
      dev.log('[MovieSiteScraperService] Error clearing disk cache: $e');
    }
  }

  bool get isHomeCacheStale {
    if (_lastHomeFetchTime == null) return true;
    return DateTime.now().difference(_lastHomeFetchTime!) > _staleDuration;
  }

  bool get isCategoryCacheStale {
    if (_lastCategoryFetchTime == null) return true;
    return DateTime.now().difference(_lastCategoryFetchTime!) > _staleDuration;
  }

  static String cleanTitle(String rawTitle) {
    return rawTitle
        .replaceAll(_ampNumRegex, '&')
        .replaceAll(_ampNamedRegex, '&')
        .replaceAll(_ndashEntityRegex, '-')
        .replaceAll(_rsquoEntityRegex, "'")
        .replaceAll(_quotEntityRegex, '"')
        .replaceAll(_htmlTagRegex, '')
        .replaceAll(_multiSpaceRegex, ' ')
        .trim();
  }

  static String extractPureTitle(String raw) => ManifestItem.cleanPostTitle(raw);

  /// Extract poster cards from VegaMovies / RogMovies HTML (safe in background isolates)
  static List<ScrapedSiteCard> parseCards(String html, String site) {
    final cards = <ScrapedSiteCard>[];
    if (html.isEmpty) return cards;
    final seenUrls = <String>{};

    final cleanedHtml = html
        .replaceAll(_scriptBlockRegex, '')
        .replaceAll(_styleBlockRegex, '');

    for (final match in _cardBlockRegex.allMatches(cleanedHtml)) {
      final block = match.group(1) ?? '';
      final urlM = _cardUrlRegex.firstMatch(block);
      final postUrl = (urlM?.group(1) ?? urlM?.group(2))?.trim();
      if (postUrl == null ||
          postUrl.isEmpty ||
          postUrl.contains(r'${') ||
          postUrl.toLowerCase().startsWith('javascript:') ||
          seenUrls.contains(postUrl)) {
        continue;
      }

      final imgM = _cardImgRegex.firstMatch(block);
      final altM = _cardAltRegex.firstMatch(block);
      final titleTagM = _cardTitleTagRegex.firstMatch(block);
      final rateM = _cardRateRegex.firstMatch(block);
      final timeM = _cardTimeRegex.firstMatch(block);

      String rawTitle = '';
      if (titleTagM != null) {
        rawTitle = titleTagM.group(1)!.replaceAll(_htmlTagRegex, '').trim();
      }
      if (rawTitle.isEmpty && altM != null) {
        rawTitle = altM.group(1)!;
      }
      final title = cleanTitle(rawTitle);
      if (title.length < 2 || title.contains(r'${')) continue;

      final rawPoster = (imgM?.group(1) ?? '').trim();
      final poster = (rawPoster.contains(r'${') ||
              rawPoster.toLowerCase().startsWith('javascript:'))
          ? ''
          : rawPoster;

      final ratingVal = rateM?.group(1) ?? rateM?.group(2);
      final parsedRating =
          ratingVal != null ? double.tryParse(ratingVal) : null;
      final rating = (parsedRating != null &&
              parsedRating.isFinite &&
              parsedRating >= 0.0 &&
              parsedRating <= 10.0)
          ? parsedRating
          : 0.0;

      DateTime? datePublished;
      if (timeM != null) {
        datePublished = DateTime.tryParse(timeM.group(1)!);
      }

      seenUrls.add(postUrl);
      cards.add(ScrapedSiteCard(
        site: site,
        postUrl: postUrl,
        posterUrl: poster,
        title: title,
        rating: rating,
        datePublished: datePublished,
      ));
    }

    return cards;
  }

  /// Parse Typesense JSON hits from VegaMovies / RogMovies (safe in background isolates)
  static List<ScrapedSiteCard> parseTsCards(
    String? jsonStr,
    String site,
    String baseUrl,
  ) {
    final cards = <ScrapedSiteCard>[];
    if (jsonStr == null || jsonStr.isEmpty) return cards;
    try {
      final data = jsonDecode(jsonStr) as Map<String, dynamic>;
      final hits = data['hits'] as List?;
      if (hits != null) {
        for (final hit in hits) {
          final doc = (hit as Map?)?['document'] as Map<String, dynamic>?;
          if (doc != null) {
            final title = doc['post_title']?.toString() ?? '';
            final permalink = doc['permalink']?.toString() ?? '';
            final thumb =
                (doc['post_thumbnail'] ?? doc['thumb'])?.toString() ?? '';
            final fullUrl = permalink.startsWith('http')
                ? permalink
                : '$baseUrl$permalink';

            DateTime? datePublished;
            final sortByDate = doc['sort_by_date'];
            if (sortByDate is num && sortByDate > 0) {
              datePublished = DateTime.fromMillisecondsSinceEpoch(
                  sortByDate.toInt() * 1000);
            } else if (doc['post_date'] != null) {
              datePublished = DateTime.tryParse(doc['post_date'].toString());
            }

            if (title.isNotEmpty &&
                fullUrl.isNotEmpty &&
                !isExcludedIndianShow(title)) {
              cards.add(ScrapedSiteCard(
                site: site,
                postUrl: fullUrl,
                posterUrl: thumb,
                title: cleanTitle(title),
                datePublished: datePublished,
              ));
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[MovieSiteScraperService] TS parse error ($site): $e');
    }
    return cards;
  }

  /// Fetches raw Typesense JSON strings without decoding on the main isolate.
  Future<(String?, String?)> _fetchTypesenseRawStrings(
    String query, {
    int page = 1,
    String? site,
  }) async {
    final cleanQ = Uri.encodeComponent(query);
    try {
      final vegaFuture = (site == null || site == 'vegamovies')
          ? _dio
              .get<String>(
                '$vegaBaseUrl/ts-search.php?q=$cleanQ&page=$page',
                options: Options(responseType: ResponseType.plain),
              )
              .then((r) => r.data)
              .catchError((_) => null)
          : Future<String?>.value(null);

      final rogFuture = (site == null || site == 'rogmovies')
          ? _dio
              .get<String>(
                '$rogBaseUrl/ts-search.php?q=$cleanQ&page=$page',
                options: Options(responseType: ResponseType.plain),
              )
              .then((r) => r.data)
              .catchError((_) => null)
          : Future<String?>.value(null);

      final results = await Future.wait([vegaFuture, rogFuture]);
      return (results[0], results[1]);
    } catch (_) {
      return (null, null);
    }
  }

  static Future<String?> fetchHtml(String url) async {
    try {
      final res = await _dio.get<String>(
        url,
        options: Options(responseType: ResponseType.plain),
      );
      if (res.statusCode == 200 && res.data != null && res.data!.isNotEmpty) {
        return res.data;
      }
    } catch (e) {
      debugPrint('[MovieSiteScraperService] Fetch failed for $url: $e');
    }
    return null;
  }

  /// Pure static ManifestItem builder safe to execute inside background isolates.
  static ManifestItem _buildManifestItemStatic(
    ScrapedSiteCard card, {
    bool isTrending = false,
    int? trendingRank,
    Map<String, ManifestItem>? titleIndex,
    String? categoryTag,
    int? currentYear,
  }) {
    String title = card.title;
    if (title.toLowerCase().startsWith('download ')) {
      title = title.substring(9).trim();
    }

    if (titleIndex != null && titleIndex.isNotEmpty) {
      final cardClean =
          ManifestItem.cleanPostTitle(card.title).toLowerCase().trim();
      if (cardClean.isNotEmpty) {
        final item = titleIndex[cardClean];
        if (item != null) {
          return item.copyWith(
            rawTitle: card.title,
            posterUrl:
                card.posterUrl.isNotEmpty ? card.posterUrl : item.posterUrl,
            postUrl: card.postUrl,
            isTrending: isTrending,
            trendingRank: trendingRank,
          );
        }
      }
    }

    final meta = ManifestItem.parsePostTitle(card.title);
    var displayTitle = meta.cleanTitle;
    if (displayTitle.length < 2) {
      displayTitle = title;
    }

    int? year = meta.year;
    if (year == null) {
      if (card.postUrl.contains('2026')) {
        year = 2026;
      } else {
        year = card.datePublished?.year ?? (currentYear ?? DateTime.now().year);
      }
    }

    final fastId = ManifestItem.syntheticIdFromKey(card.postUrl);

    final langSet = <String>{};
    final countrySet = <String>{};
    final genreSet = <String>{};
    final genreIdSet = <int>{};
    String? origLang;

    if (categoryTag != null && categoryTag.isNotEmpty) {
      final tag = categoryTag.toLowerCase().trim();
      if (tag == 'korean' || tag == 'k-drama' || tag == 'kdrama') {
        langSet.add('Korean');
        countrySet.add('KR');
        origLang = 'ko';
      } else if (tag == 'chinese') {
        langSet.add('Chinese');
        countrySet.add('CN');
        origLang = 'zh';
      } else if (tag == 'anime') {
        genreSet.addAll(['Animation', 'Anime']);
        genreIdSet.add(16);
        countrySet.add('JP');
      } else if (tag == 'indian' || tag == 'bollywood') {
        langSet.add('Hindi');
        countrySet.add('IN');
        origLang = 'hi';
      } else if (tag == 'dual-audio' || tag == 'dualaudio') {
        langSet.addAll(['Hindi', 'English', 'Dual Audio']);
      } else if (tag == 'punjabi') {
        langSet.add('Punjabi');
        countrySet.add('IN');
        origLang = 'pa';
      } else if (tag == 'pakistani') {
        langSet.add('Urdu');
        countrySet.add('PK');
        origLang = 'ur';
      } else if (tag == 'hollywood') {
        langSet.add('English');
        countrySet.add('US');
        origLang = 'en';
      } else if (tag != 'all' && tag != 'explore' && tag != 'search') {
        final capitalized =
            tag.substring(0, 1).toUpperCase() + tag.substring(1);
        genreSet.add(capitalized);
      }
    }

    final lowerTitle = card.title.toLowerCase();
    if (lowerTitle.contains('hindi')) langSet.add('Hindi');
    if (lowerTitle.contains('english')) langSet.add('English');
    if (lowerTitle.contains('korean') || lowerTitle.contains('k-drama')) {
      langSet.add('Korean');
      countrySet.add('KR');
      origLang ??= 'ko';
    }
    if (lowerTitle.contains('chinese') || lowerTitle.contains('c-drama')) {
      langSet.add('Chinese');
      countrySet.add('CN');
      origLang ??= 'zh';
    }
    if (lowerTitle.contains('anime')) {
      genreSet.addAll(['Animation', 'Anime']);
      genreIdSet.add(16);
    }
    if (lowerTitle.contains('dual audio') || lowerTitle.contains('dubbed')) {
      langSet.addAll(['Dual Audio', 'Hindi']);
    }

    return ManifestItem(
      id: fastId,
      mediaType: meta.mediaType,
      title: displayTitle,
      rawTitle: card.title,
      posterUrl: card.posterUrl.isNotEmpty ? card.posterUrl : null,
      postUrl: card.postUrl,
      releaseYear: year,
      releaseDate: card.datePublished?.toIso8601String(),
      voteAverage: card.rating,
      isTrending: isTrending,
      trendingRank: trendingRank,
      language: langSet.toList(),
      originCountry: countrySet.toList(),
      originalLanguage: origLang,
      genres: genreSet.toList(),
      genreIds: genreIdSet.toList(),
    );
  }

  void _registerBuiltItems(Iterable<ManifestItem> items) {
    for (final item in items) {
      final key = item.id.toString();
      _itemMap[key] = item;
      if (item.postUrl != null && item.postUrl!.isNotEmpty) {
        _postUrlMap[key] = item.postUrl!;
      }
    }
  }

  /// Public instance builder preserving existing signature.
  ManifestItem createFastManifestItem(
    ScrapedSiteCard card, {
    bool isTrending = false,
    int? trendingRank,
    Map<String, ManifestItem>? localMap,
    String? categoryTag,
  }) {
    final titleIndex = _getTitleIndexSync(localMap);
    final item = _buildManifestItemStatic(
      card,
      isTrending: isTrending,
      trendingRank: trendingRank,
      titleIndex: titleIndex,
      categoryTag: categoryTag,
    );
    _itemMap[item.id.toString()] = item;
    _postUrlMap[item.id.toString()] = card.postUrl;
    return item;
  }

  Future<Map<String, List<ManifestItem>>> fetchHomeTopLists({
    Map<String, ManifestItem>? localMap,
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh &&
        (_cachedTop10Indian == null || _cachedTop10HindiDub == null)) {
      await loadDiskCache();
    }

    if (!forceRefresh &&
        _cachedTop10Indian != null &&
        _cachedTop10HindiDub != null) {
      if (isHomeCacheStale) {
        _backgroundRefreshHome(localMap: localMap);
      }
      return {
        'carousel': _cachedCarousel ?? _cachedTop10Indian!,
        'top10Indian': _cachedTop10Indian!,
        'top10HindiDub': _cachedTop10HindiDub!,
        'top5': _cachedCarousel ?? _cachedTop10Indian!,
        'top10': _cachedTop10HindiDub!,
      };
    }

    if (!forceRefresh && _pendingTopLists != null) {
      return _pendingTopLists!;
    }

    if (edgeWorkerUrl.isNotEmpty) {
      final workerRes = await _fetchHomeFromWorker(localMap: localMap);
      if (workerRes != null) {
        _lastHomeFetchTime = DateTime.now();
        unawaited(saveDiskCache());
        return workerRes;
      }
    }

    final future = _doFetchHomeTopLists(localMap: localMap);
    _pendingTopLists = future;
    try {
      final res = await future;
      _lastHomeFetchTime = DateTime.now();
      unawaited(saveDiskCache());
      return res;
    } finally {
      _pendingTopLists = null;
    }
  }

  Future<void>? _backgroundRefreshFuture;
  void _backgroundRefreshHome({Map<String, ManifestItem>? localMap}) {
    if (_backgroundRefreshFuture != null) return;
    _backgroundRefreshFuture = _doBackgroundRefreshHome(localMap: localMap);
    _backgroundRefreshFuture!.whenComplete(() {
      _backgroundRefreshFuture = null;
    });
  }

  Future<void> _doBackgroundRefreshHome({
    Map<String, ManifestItem>? localMap,
  }) async {
    try {
      await Future<void>.delayed(const Duration(seconds: 3));
      dev.log('[MovieSiteScraperService] Background refresh started...');

      if (edgeWorkerUrl.isNotEmpty) {
        final workerRes = await _fetchHomeFromWorker(localMap: localMap);
        if (workerRes != null) {
          _lastHomeFetchTime = DateTime.now();
          await saveDiskCache();
          onHomeRefreshed?.call();
          return;
        }
      }

      await _doFetchHomeTopLists(localMap: localMap);
      _lastHomeFetchTime = DateTime.now();
      _trimCaches();
      await saveDiskCache();
      onHomeRefreshed?.call();
    } catch (e) {
      dev.log('[MovieSiteScraperService] Background refresh error: $e');
    }
  }

  Future<Map<String, List<ManifestItem>>?> _fetchHomeFromWorker({
    Map<String, ManifestItem>? localMap,
  }) async {
    try {
      final res = await _dio.get<String>(
        '$edgeWorkerUrl/api/home',
        options: Options(responseType: ResponseType.plain),
      );
      final rawBody = res.data;
      if (res.statusCode == 200 && rawBody != null && rawBody.isNotEmpty) {
        final parsed = await Isolate.run(() {
          final data = jsonDecode(rawBody) as Map<String, dynamic>;
          final carouselRaw = data['carousel'] as List? ?? [];
          final indianRaw = data['top10Indian'] as List? ?? [];
          final hindiDubRaw = data['top10HindiDub'] as List? ?? [];

          final carousel = List<ManifestItem>.unmodifiable(
            carouselRaw.map((e) => ManifestItem.fromJson(e as Map<String, dynamic>)),
          );
          final indian = List<ManifestItem>.unmodifiable(
            indianRaw.map((e) => ManifestItem.fromJson(e as Map<String, dynamic>)),
          );
          final hindiDub = List<ManifestItem>.unmodifiable(
            hindiDubRaw.map((e) => ManifestItem.fromJson(e as Map<String, dynamic>)),
          );
          return (carousel, indian, hindiDub);
        });

        _cachedCarousel = parsed.$1;
        _cachedTop10Indian = parsed.$2;
        _cachedTop10HindiDub = parsed.$3;

        _registerBuiltItems(parsed.$1);
        _registerBuiltItems(parsed.$2);
        _registerBuiltItems(parsed.$3);

        return {
          'carousel': parsed.$1,
          'top10Indian': parsed.$2,
          'top10HindiDub': parsed.$3,
          'top5': parsed.$1,
          'top10': parsed.$3,
        };
      }
    } catch (e) {
      dev.log('[MovieSiteScraperService] Worker home fetch error: $e');
    }
    return null;
  }

  Future<List<ManifestItem>?> _fetchCategoryFromWorker(
    String categoryOrGenre, {
    int page = 1,
    Map<String, ManifestItem>? localMap,
  }) async {
    try {
      final key = categoryOrGenre.toLowerCase().trim();
      final res = await _dio.get<String>(
        '$edgeWorkerUrl/api/category?name=$key&page=$page',
        options: Options(responseType: ResponseType.plain),
      );
      final rawBody = res.data;
      if (res.statusCode == 200 && rawBody != null && rawBody.isNotEmpty) {
        final titleIndex = await _getTitleIndexAsync(localMap);
        final items = await Isolate.run(() {
          final data = jsonDecode(rawBody) as Map<String, dynamic>;
          final itemsRaw = data['items'] as List? ?? [];
          final out = <ManifestItem>[];
          for (final c in itemsRaw) {
            if (c is! Map) continue;
            final card = ScrapedSiteCard(
              site: c['site'] as String? ?? 'vegamovies',
              postUrl: c['postUrl'] as String? ?? '',
              posterUrl: c['posterUrl'] as String? ?? '',
              title: c['title'] as String? ?? '',
              rating: (c['rating'] as num?)?.toDouble() ?? 7.2,
            );
            if (card.postUrl.isNotEmpty) {
              out.add(_buildManifestItemStatic(
                card,
                titleIndex: titleIndex,
                categoryTag: key,
              ));
            }
          }
          return List<ManifestItem>.unmodifiable(out);
        });

        if (items.isNotEmpty) {
          _categoryPageCache['${key}_page_$page'] = items;
          _registerBuiltItems(items);
          return items;
        }
      }
    } catch (e) {
      dev.log('[MovieSiteScraperService] Worker category fetch error: $e');
    }
    return null;
  }

  Future<Map<String, List<ManifestItem>>> _doFetchHomeTopLists({
    Map<String, ManifestItem>? localMap,
  }) async {
    dev.log('[MovieSiteScraperService] Live fetching Rog 2026, Vega & Rog homepages...');

    final results = await Future.wait([
      fetchHtml('$rogBaseUrl/movies-by-year/2026/'),
      fetchHtml('$rogBaseUrl/movies-by-year/2026/page/2/'),
      fetchHtml(vegaBaseUrl),
      fetchHtml(rogBaseUrl),
    ]);

    final rog2026Html1 = results[0] ?? '';
    final rog2026Html2 = results[1] ?? '';
    final vegaHtml = results[2] ?? '';
    final rogHtml = results[3] ?? '';

    final titleIndex = await _getTitleIndexAsync(localMap);

    // Offload all HTML regex parsing, deduping, and ManifestItem construction to Isolate.run
    var isolateRes = await Isolate.run(() => _parseHomeTopListsIsolate(
          rog2026Html1: rog2026Html1,
          rog2026Html2: rog2026Html2,
          vegaHtml: vegaHtml,
          vegaPage2Html: null,
          rogHtml: rogHtml,
          titleIndex: titleIndex,
        ));

    // Only fetch Vega page 2 if page 1 yielded fewer than 10 Hindi Dub items
    if (isolateRes.top10HindiDubItems.length < 10) {
      final vegaPage2Html = await fetchHtml('$vegaBaseUrl/page/2/');
      if (vegaPage2Html != null && vegaPage2Html.isNotEmpty) {
        isolateRes = await Isolate.run(() => _parseHomeTopListsIsolate(
              rog2026Html1: rog2026Html1,
              rog2026Html2: rog2026Html2,
              vegaHtml: vegaHtml,
              vegaPage2Html: vegaPage2Html,
              rogHtml: rogHtml,
              titleIndex: titleIndex,
            ));
      }
    }

    _registerBuiltItems(isolateRes.top10IndianItems);
    _registerBuiltItems(isolateRes.top10HindiDubItems);

    if (isolateRes.top10IndianItems.isNotEmpty || _cachedTop10Indian == null) {
      _cachedTop10Indian = isolateRes.top10IndianItems;
    }
    if (isolateRes.top10HindiDubItems.isNotEmpty || _cachedTop10HindiDub == null) {
      _cachedTop10HindiDub = isolateRes.top10HindiDubItems;
    }

    final effectiveIndian = _cachedTop10Indian ?? isolateRes.top10IndianItems;
    final effectiveHindiDub =
        _cachedTop10HindiDub ?? isolateRes.top10HindiDubItems;
    final effectiveCarousel = _cachedCarousel ?? effectiveIndian;

    if (isolateRes.carouselCards.isNotEmpty) {
      _enrichCarouselInBackground(isolateRes.carouselCards, localMap: localMap);
    }

    return {
      'carousel': effectiveCarousel,
      'top10Indian': effectiveIndian,
      'top10HindiDub': effectiveHindiDub,
      'top5': effectiveCarousel,
      'top10': effectiveHindiDub,
    };
  }

  static _HomeTopListsIsolateResult _parseHomeTopListsIsolate({
    required String rog2026Html1,
    required String rog2026Html2,
    required String vegaHtml,
    required String? vegaPage2Html,
    required String rogHtml,
    required Map<String, ManifestItem> titleIndex,
  }) {
    final rog2026Cards1 = parseCards(rog2026Html1, 'rogmovies');
    final vegaCards = parseCards(vegaHtml, 'vegamovies');
    final rogCards = parseCards(rogHtml, 'rogmovies');

    final usedUrls = <String>{};
    final usedTitles = <String>{};

    String cleanKey(String t) =>
        t.toLowerCase().replaceAll(_nonAlnumStripRegex, '');

    void markUsed(ScrapedSiteCard card) {
      usedUrls.add(card.postUrl);
      final k = cleanKey(card.title);
      if (k.length > 5) usedTitles.add(k);
    }

    bool isUsed(ScrapedSiteCard card) {
      if (usedUrls.contains(card.postUrl)) return true;
      final k = cleanKey(card.title);
      if (k.length > 5) {
        for (final u in usedTitles) {
          if (k.contains(u) || u.contains(k)) return true;
        }
      }
      return false;
    }

    final top10IndianCards = <ScrapedSiteCard>[];
    for (final card in rog2026Cards1) {
      if (isExcludedIndianShow(card.title)) continue;
      if (!isUsed(card)) {
        top10IndianCards.add(card);
        markUsed(card);
        if (top10IndianCards.length >= 10) break;
      }
    }

    if (top10IndianCards.length < 10 && rog2026Html2.isNotEmpty) {
      final rog2026Cards2 = parseCards(rog2026Html2, 'rogmovies');
      for (final card in rog2026Cards2) {
        if (isExcludedIndianShow(card.title)) continue;
        if (!isUsed(card)) {
          top10IndianCards.add(card);
          markUsed(card);
          if (top10IndianCards.length >= 10) break;
        }
      }
    }

    if (top10IndianCards.length < 10) {
      for (final card in rogCards) {
        if (isExcludedIndianShow(card.title)) continue;
        if (!isUsed(card)) {
          top10IndianCards.add(card);
          markUsed(card);
          if (top10IndianCards.length >= 10) break;
        }
      }
    }

    final top10IndianItems = <ManifestItem>[];
    final currentYear = DateTime.now().year;
    for (int i = 0; i < top10IndianCards.length; i++) {
      top10IndianItems.add(_buildManifestItemStatic(
        top10IndianCards[i],
        isTrending: true,
        trendingRank: i + 1,
        titleIndex: titleIndex,
        currentYear: currentYear,
      ));
    }

    final top10HindiDubCards = <ScrapedSiteCard>[];
    for (final card in vegaCards) {
      if (isExcludedShow(card.title)) continue;
      if (!isUsed(card)) {
        top10HindiDubCards.add(card);
        markUsed(card);
        if (top10HindiDubCards.length >= 10) break;
      }
    }

    if (top10HindiDubCards.length < 10 &&
        vegaPage2Html != null &&
        vegaPage2Html.isNotEmpty) {
      final vegaPage2Cards = parseCards(vegaPage2Html, 'vegamovies');
      for (final card in vegaPage2Cards) {
        if (isExcludedShow(card.title)) continue;
        if (!isUsed(card)) {
          top10HindiDubCards.add(card);
          markUsed(card);
          if (top10HindiDubCards.length >= 10) break;
        }
      }
    }

    final top10HindiDubItems = <ManifestItem>[];
    for (int i = 0; i < top10HindiDubCards.length; i++) {
      top10HindiDubItems.add(_buildManifestItemStatic(
        top10HindiDubCards[i],
        isTrending: true,
        trendingRank: i + 1,
        titleIndex: titleIndex,
        currentYear: currentYear,
      ));
    }

    final carouselCards = <ScrapedSiteCard>[];
    for (final card in vegaCards) {
      if (isExcludedShow(card.title)) continue;
      carouselCards.add(card);
      if (carouselCards.length >= 5) break;
    }

    return _HomeTopListsIsolateResult(
      top10IndianItems: List<ManifestItem>.unmodifiable(top10IndianItems),
      top10HindiDubItems: List<ManifestItem>.unmodifiable(top10HindiDubItems),
      carouselCards: carouselCards,
    );
  }

  void _enrichCarouselInBackground(
    List<ScrapedSiteCard> carouselCards, {
    Map<String, ManifestItem>? localMap,
  }) {
    Future<void>(() async {
      try {
        final carouselItems = <ManifestItem>[];
        for (final card in carouselCards) {
          await Future<void>.delayed(const Duration(milliseconds: 50));

          final pureTitle = extractPureTitle(card.title);
          final imdbId = await fetchImdbIdFromPostUrl(card.postUrl);
          int? tmdbId;
          String mediaType = _seriesHintRegex.hasMatch(card.title) ||
                  card.postUrl.contains('series') ||
                  card.postUrl.contains('season')
              ? 'tv'
              : 'movie';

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

          if (tmdbId == null) {
            final searchResults = await TmdbClient.instance.searchMulti(pureTitle);
            if (searchResults.isNotEmpty) {
              final firstMatch = searchResults.first;
              tmdbId = firstMatch['id'] as int?;
              final type = firstMatch['media_type']?.toString();
              if (type == 'tv' || type == 'movie') {
                mediaType = type!;
              }
            }
          }

          String? logoUrl;
          if (tmdbId != null) {
            registerResolvedTmdb(tmdbId, tmdbId, mediaType);
            logoUrl = await TmdbClient.instance.fetchTmdbLogo(tmdbId, mediaType);
          }

          final fastId = tmdbId ?? ManifestItem.syntheticIdFromKey(card.postUrl);
          registerResolvedTmdb(fastId, tmdbId ?? fastId, mediaType);

          final meta = ManifestItem.parsePostTitle(card.title);
          final item = ManifestItem(
            id: fastId,
            mediaType: mediaType,
            title: meta.cleanTitle,
            rawTitle: card.title,
            posterUrl: card.posterUrl.isNotEmpty ? card.posterUrl : null,
            postUrl: card.postUrl,
            logoUrl: logoUrl,
            imdbId: imdbId,
            releaseYear:
                meta.year ?? (card.datePublished?.year ?? DateTime.now().year),
            releaseDate: card.datePublished?.toIso8601String(),
            voteAverage: card.rating,
            isTrending: true,
          );
          _itemMap[item.id.toString()] = item;
          _postUrlMap[item.id.toString()] = card.postUrl;
          carouselItems.add(item);
        }

        if (carouselItems.isNotEmpty) {
          _cachedCarousel = List<ManifestItem>.unmodifiable(carouselItems);
          await saveDiskCache();
          onHomeRefreshed?.call();
        }
      } catch (e) {
        dev.log('[MovieSiteScraperService] Carousel enrichment error: $e');
      }
    });
  }

  /// Search across both Vegamovies and Rogmovies, parsing & relevance-sorting in a background isolate.
  Future<List<ManifestItem>> searchBothSites(
    String query, {
    int page = 1,
    Map<String, ManifestItem>? localMap,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return const [];

    final cleanQ = Uri.encodeComponent(q);
    final vegaBase = vegaBaseUrl;
    final rogBase = rogBaseUrl;

    try {
      final results = await Future.wait([
        _dio
            .get<String>(
              '$vegaBase/ts-search.php?q=$cleanQ&page=$page',
              options: Options(responseType: ResponseType.plain),
            )
            .then((r) => r.data)
            .catchError((_) => null),
        _dio
            .get<String>(
              '$rogBase/ts-search.php?q=$cleanQ&page=$page',
              options: Options(responseType: ResponseType.plain),
            )
            .then((r) => r.data)
            .catchError((_) => null),
        fetchHtml('$rogBase/?s=$cleanQ'),
        fetchHtml('$vegaBase/?s=$cleanQ'),
      ]);

      final titleIndex = await _getTitleIndexAsync(localMap);
      final tsVega = results[0];
      final tsRog = results[1];
      final htmlRog = results[2];
      final htmlVega = results[3];

      final items = await Isolate.run(() {
        final cards = <ScrapedSiteCard>[];
        final seenUrls = <String>{};

        void collect(Iterable<ScrapedSiteCard> source) {
          for (final c in source) {
            if (!seenUrls.contains(c.postUrl) && !isExcludedShow(c.title)) {
              seenUrls.add(c.postUrl);
              cards.add(c);
            }
          }
        }

        collect(parseTsCards(tsVega, 'vegamovies', vegaBase));
        collect(parseTsCards(tsRog, 'rogmovies', rogBase));
        if (htmlRog != null && htmlRog.isNotEmpty) {
          collect(parseCards(htmlRog, 'rogmovies'));
        }
        if (htmlVega != null && htmlVega.isNotEmpty) {
          collect(parseCards(htmlVega, 'vegamovies'));
        }

        final scores = <String, int>{
          for (final c in cards) c.postUrl: computeRelevanceScoreStatic(c.title, q),
        };

        cards.sort((a, b) {
          final scoreA = scores[a.postUrl] ?? 0;
          final scoreB = scores[b.postUrl] ?? 0;
          if (scoreA != scoreB) return scoreB.compareTo(scoreA);
          if (a.datePublished == null && b.datePublished == null) return 0;
          if (a.datePublished == null) return 1;
          if (b.datePublished == null) return -1;
          return b.datePublished!.compareTo(a.datePublished!);
        });

        final currentYear = DateTime.now().year;
        return List<ManifestItem>.unmodifiable([
          for (final card in cards)
            _buildManifestItemStatic(
              card,
              titleIndex: titleIndex,
              currentYear: currentYear,
            ),
        ]);
      });

      _registerBuiltItems(items);
      return items;
    } catch (e) {
      debugPrint('[MovieSiteScraperService] searchBothSites error: $e');
      return const [];
    }
  }

  /// Static relevance scorer safe for background isolates without capturing [instance].
  static int computeRelevanceScoreStatic(String rawTitle, String rawQuery) {
    final q = rawQuery.toLowerCase().trim();
    if (q.isEmpty) return 0;

    final title = rawTitle.toLowerCase().trim();
    if (title.isEmpty) return 0;

    final strippedTitle = title.replaceFirst(_downloadPrefixRegex, '');

    int score = 0;

    if (strippedTitle == q || title == q) {
      score += 50000;
    } else if (strippedTitle.startsWith(q) || title.startsWith(q)) {
      score += 25000;
    } else if (strippedTitle.contains(q) || title.contains(q)) {
      score += 15000;
    }

    final qTokens =
        q.split(_nonAlnumSplitRegex).where((t) => t.isNotEmpty).toList();
    if (qTokens.isEmpty) return score;

    final titleTokens = strippedTitle
        .split(_nonAlnumSplitRegex)
        .where((t) => t.isNotEmpty)
        .toList();
    final titleTokenSet = titleTokens.toSet();

    int matchedTokensCount = 0;
    int exactTokenMatches = 0;

    for (int i = 0; i < qTokens.length; i++) {
      final qt = qTokens[i];
      if (titleTokenSet.contains(qt)) {
        matchedTokensCount++;
        exactTokenMatches++;
        score += 2000;

        final idx = titleTokens.indexOf(qt);
        if (idx == 0) {
          score += 1500;
        } else if (idx <= 3) {
          score += 800;
        }
      } else {
        bool foundPrefix = false;
        for (final tt in titleTokens) {
          if (tt.startsWith(qt)) {
            matchedTokensCount++;
            score += 1000;
            foundPrefix = true;
            break;
          } else if (tt.contains(qt)) {
            score += 500;
            foundPrefix = true;
            break;
          }
        }
        if (!foundPrefix && title.contains(qt)) {
          score += 300;
        }
      }
    }

    if (matchedTokensCount >= qTokens.length) {
      score += 10000;
    } else {
      score += ((matchedTokensCount / qTokens.length) * 5000).toInt();
    }

    if (titleTokens.isNotEmpty) {
      score += ((exactTokenMatches / titleTokens.length) * 2000).toInt();
    }

    return score;
  }

  int computeRelevanceScore(String rawTitle, String rawQuery) =>
      computeRelevanceScoreStatic(rawTitle, rawQuery);

  void invalidateCategoryCache(String categoryOrGenre) {
    final key = categoryOrGenre.toLowerCase().trim();
    _categoryPageCache.removeWhere((k, _) => k.startsWith('${key}_page_'));
    _lastCategoryRefreshTimes.remove(key);
  }

  Future<List<ManifestItem>> fetchCategoryPage(
    String categoryOrGenre, {
    int page = 1,
    Map<String, ManifestItem>? localMap,
    bool forceRefresh = false,
  }) async {
    final key = categoryOrGenre.toLowerCase().trim();
    final cacheKey = '${key}_page_$page';

    if (!forceRefresh) {
      final cached = getCategoryPageSync(categoryOrGenre, page: page);
      if (cached != null && cached.isNotEmpty) {
        if (page == 1 && shouldRefreshCategory(key)) {
          _backgroundRefreshCategory(categoryOrGenre, localMap: localMap);
        }
        return cached;
      }

      if (page == 1) {
        final modular = await loadCategoryDiskCache(categoryOrGenre);
        if (modular.isNotEmpty) {
          if (shouldRefreshCategory(key)) {
            _backgroundRefreshCategory(categoryOrGenre, localMap: localMap);
          }
          return modular;
        }
      }

      if (!_isDiskCacheLoaded) {
        await loadDiskCache();
        final diskLoaded = getCategoryPageSync(categoryOrGenre, page: page);
        if (diskLoaded != null && diskLoaded.isNotEmpty) {
          if (page == 1 && shouldRefreshCategory(key)) {
            _backgroundRefreshCategory(categoryOrGenre, localMap: localMap);
          }
          return diskLoaded;
        }
      }
    }

    final pending = _pendingCategoryPages[cacheKey];
    if (pending != null) return pending;

    final future =
        _doFetchCategoryPage(categoryOrGenre, page: page, localMap: localMap);
    _pendingCategoryPages[cacheKey] = future;
    try {
      final res = await future;
      if (page == 1) {
        _lastCategoryFetchTime = DateTime.now();
        _lastCategoryRefreshTimes[key] = DateTime.now();
      }
      return res;
    } finally {
      _pendingCategoryPages.remove(cacheKey);
    }
  }

  final Queue<String> _bgCategoryQueue = Queue<String>();
  final Set<String> _queuedBgCategories = {};
  bool _isProcessingBgQueue = false;

  void _backgroundRefreshCategory(
    String categoryOrGenre, {
    Map<String, ManifestItem>? localMap,
  }) {
    final key = categoryOrGenre.toLowerCase().trim();
    if (_queuedBgCategories.contains(key)) return;
    _queuedBgCategories.add(key);
    _bgCategoryQueue.add(key);
    _processBgCategoryQueue(localMap: localMap);
  }

  Future<void> _processBgCategoryQueue({
    Map<String, ManifestItem>? localMap,
  }) async {
    if (_isProcessingBgQueue) return;
    _isProcessingBgQueue = true;

    try {
      await Future<void>.delayed(const Duration(seconds: 5));

      bool anyCategoryUpdated = false;
      while (_bgCategoryQueue.isNotEmpty) {
        final key = _bgCategoryQueue.removeFirst();
        try {
          final newItems =
              await _doFetchCategoryPage(key, page: 1, localMap: localMap);
          if (newItems.isNotEmpty) {
            _categoryPageCache['${key}_page_1'] = newItems;
            _registerBuiltItems(newItems);
            _lastCategoryRefreshTimes[key] = DateTime.now();
            _lastCategoryFetchTime = DateTime.now();
            _trimCaches();
            anyCategoryUpdated = true;
            _categoryRefreshedController.add((category: key, items: newItems));
          }
        } catch (e) {
          dev.log('[MovieSiteScraperService] Category bg refresh error ($key): $e');
        } finally {
          _queuedBgCategories.remove(key);
        }
        await Future<void>.delayed(const Duration(milliseconds: 2500));
      }
      if (anyCategoryUpdated) {
        await saveDiskCache(immediate: true);
        onCategoriesRefreshed?.call();
      }
    } finally {
      _isProcessingBgQueue = false;
    }
  }

  Future<List<ManifestItem>> _doFetchCategoryPage(
    String categoryOrGenre, {
    int page = 1,
    Map<String, ManifestItem>? localMap,
  }) async {
    final key = categoryOrGenre.toLowerCase().trim();
    final cacheKey = '${key}_page_$page';
    final vegaBase = vegaBaseUrl;
    final rogBase = rogBaseUrl;

    if (edgeWorkerUrl.isNotEmpty) {
      final workerItems = await _fetchCategoryFromWorker(
        categoryOrGenre,
        page: page,
        localMap: localMap,
      );
      if (workerItems != null && workerItems.isNotEmpty) {
        return workerItems;
      }
    }

    String? vegaHtml;
    String? rogHtml;
    String? tsVegaJson;
    String? tsRogJson;

    if (key == 'all' || key == 'explore' || key == 'search') {
      final vegaUrl = page == 1 ? vegaBase : '$vegaBase/page/$page/';
      final rogUrl = page == 1 ? rogBase : '$rogBase/page/$page/';
      final res = await Future.wait([fetchHtml(vegaUrl), fetchHtml(rogUrl)]);
      vegaHtml = res[0];
      rogHtml = res[1];
    } else if (key == 'korean' || key == 'k-drama' || key == 'kdrama') {
      final pageUrl = page == 1
          ? '$vegaBase/korean-series/'
          : '$vegaBase/korean-series/page/$page/';
      vegaHtml = await fetchHtml(pageUrl);
      if (vegaHtml == null || vegaHtml.isEmpty) {
        final ts = await _fetchTypesenseRawStrings('Korean', page: page, site: 'vegamovies');
        tsVegaJson = ts.$1;
      }
    } else if (key == 'chinese') {
      final htmlFuture = page <= 6
          ? fetchHtml(page == 1
              ? '$vegaBase/chinese-series/'
              : '$vegaBase/chinese-series/page/$page/')
          : Future<String?>.value(null);
      final tsFuture = _fetchTypesenseRawStrings('Chinese', page: page, site: 'vegamovies');
      final res = await Future.wait<dynamic>([htmlFuture, tsFuture]);
      vegaHtml = res[0] as String?;
      tsVegaJson = (res[1] as (String?, String?)).$1;
    } else if (key == 'anime') {
      final pageUrl = page == 1
          ? '$vegaBase/anime-series/'
          : '$vegaBase/anime-series/page/$page/';
      vegaHtml = await fetchHtml(pageUrl);
      if (vegaHtml == null || vegaHtml.isEmpty) {
        final ts = await _fetchTypesenseRawStrings('Anime', page: page, site: 'vegamovies');
        tsVegaJson = ts.$1;
      }
    } else if (key == 'indian' || key == 'bollywood') {
      final pageUrl = page == 1 ? rogBase : '$rogBase/page/$page/';
      rogHtml = await fetchHtml(pageUrl);
      if (rogHtml == null || rogHtml.isEmpty) {
        final ts = await _fetchTypesenseRawStrings('Hindi', page: page, site: 'rogmovies');
        tsRogJson = ts.$2;
      }
    } else if (key == 'dual-audio' || key == 'dualaudio') {
      final pageUrl = page == 1 ? vegaBase : '$vegaBase/page/$page/';
      vegaHtml = await fetchHtml(pageUrl);
      if (vegaHtml == null || vegaHtml.isEmpty) {
        final ts = await _fetchTypesenseRawStrings('Dual Audio', page: page, site: 'vegamovies');
        tsVegaJson = ts.$1;
      }
    } else if (key == 'hollywood') {
      final vegaUrl = page == 1 ? '$vegaBase/?s=Hollywood' : '$vegaBase/page/$page/?s=Hollywood';
      final rogUrl = page == 1 ? '$rogBase/?s=Hollywood' : '$rogBase/page/$page/?s=Hollywood';
      final res = await Future.wait<dynamic>([
        fetchHtml(vegaUrl),
        fetchHtml(rogUrl),
        _fetchTypesenseRawStrings('English', page: page),
      ]);
      vegaHtml = res[0] as String?;
      rogHtml = res[1] as String?;
      final ts = res[2] as (String?, String?);
      tsVegaJson = ts.$1;
      tsRogJson = ts.$2;
    } else if (key == 'punjabi') {
      final vegaUrl = page == 1 ? '$vegaBase/?s=Punjabi' : '$vegaBase/page/$page/?s=Punjabi';
      final rogUrl = page == 1 ? '$rogBase/?s=Punjabi' : '$rogBase/page/$page/?s=Punjabi';
      final res = await Future.wait<dynamic>([
        fetchHtml(vegaUrl),
        fetchHtml(rogUrl),
        _fetchTypesenseRawStrings('Punjabi', page: page),
      ]);
      vegaHtml = res[0] as String?;
      rogHtml = res[1] as String?;
      final ts = res[2] as (String?, String?);
      tsVegaJson = ts.$1;
      tsRogJson = ts.$2;
    } else if (key == 'pakistani') {
      final vegaUrl = page == 1 ? '$vegaBase/?s=Pakistani' : '$vegaBase/page/$page/?s=Pakistani';
      final rogUrl = page == 1 ? '$rogBase/?s=Pakistani' : '$rogBase/page/$page/?s=Pakistani';
      final res = await Future.wait<dynamic>([
        fetchHtml(vegaUrl),
        fetchHtml(rogUrl),
        _fetchTypesenseRawStrings('Pakistani', page: page),
      ]);
      vegaHtml = res[0] as String?;
      rogHtml = res[1] as String?;
      final ts = res[2] as (String?, String?);
      tsVegaJson = ts.$1;
      tsRogJson = ts.$2;
    } else {
      final vegaGenreUrl = page == 1
          ? '$vegaBase/movies-by-genres/$key/'
          : '$vegaBase/movies-by-genres/$key/page/$page/';
      final rogGenreUrl = page == 1
          ? '$rogBase/movies-by-genres/$key/'
          : '$rogBase/movies-by-genres/$key/page/$page/';
      final res = await Future.wait<dynamic>([
        fetchHtml(vegaGenreUrl),
        fetchHtml(rogGenreUrl),
        _fetchTypesenseRawStrings(key, page: page),
      ]);
      vegaHtml = res[0] as String?;
      rogHtml = res[1] as String?;
      final ts = res[2] as (String?, String?);
      tsVegaJson = ts.$1;
      tsRogJson = ts.$2;
    }

    final titleIndex = await _getTitleIndexAsync(localMap);

    // Offload HTML regex parsing, Typesense JSON decoding, sorting, and deduplication to Isolate.run
    final items = await Isolate.run(() => _parseCategoryPageIsolate(
          key: key,
          vegaBase: vegaBase,
          rogBase: rogBase,
          vegaHtml: vegaHtml,
          rogHtml: rogHtml,
          tsVegaJson: tsVegaJson,
          tsRogJson: tsRogJson,
          titleIndex: titleIndex,
        ));

    // Retry fallback via Typesense if HTML page returned HTML without cards
    if (items.isEmpty &&
        (key == 'korean' ||
            key == 'k-drama' ||
            key == 'kdrama' ||
            key == 'anime' ||
            key == 'indian' ||
            key == 'bollywood' ||
            key == 'dual-audio' ||
            key == 'dualaudio') &&
        tsVegaJson == null &&
        tsRogJson == null) {
      final fallbackQuery = (key == 'indian' || key == 'bollywood')
          ? 'Hindi'
          : (key == 'anime'
              ? 'Anime'
              : (key == 'dual-audio' || key == 'dualaudio' ? 'Dual Audio' : 'Korean'));
      final fallbackSite =
          (key == 'indian' || key == 'bollywood') ? 'rogmovies' : 'vegamovies';
      final tsFallback = await _fetchTypesenseRawStrings(
        fallbackQuery,
        page: page,
        site: fallbackSite,
      );
      if (tsFallback.$1 != null || tsFallback.$2 != null) {
        final retryItems = await Isolate.run(() => _parseCategoryPageIsolate(
              key: key,
              vegaBase: vegaBase,
              rogBase: rogBase,
              vegaHtml: null,
              rogHtml: null,
              tsVegaJson: tsFallback.$1,
              tsRogJson: tsFallback.$2,
              titleIndex: titleIndex,
            ));
        if (retryItems.isNotEmpty) {
          _registerBuiltItems(retryItems);
          _categoryPageCache[cacheKey] = retryItems;
          _trimCaches();
          return retryItems;
        }
      }
    }

    if (items.isEmpty && page > 1) {
      updateCategoryTotalPages(key, page - 1);
    }

    _registerBuiltItems(items);
    _categoryPageCache[cacheKey] = items;
    _trimCaches();
    return items;
  }

  static List<ManifestItem> _parseCategoryPageIsolate({
    required String key,
    required String vegaBase,
    required String rogBase,
    required String? vegaHtml,
    required String? rogHtml,
    required String? tsVegaJson,
    required String? tsRogJson,
    required Map<String, ManifestItem> titleIndex,
  }) {
    final cards = <ScrapedSiteCard>[];
    if (vegaHtml != null && vegaHtml.isNotEmpty) {
      cards.addAll(parseCards(vegaHtml, 'vegamovies'));
    }
    if (rogHtml != null && rogHtml.isNotEmpty) {
      cards.addAll(parseCards(rogHtml, 'rogmovies'));
    }
    if (tsVegaJson != null && tsVegaJson.isNotEmpty) {
      cards.addAll(parseTsCards(tsVegaJson, 'vegamovies', vegaBase));
    }
    if (tsRogJson != null && tsRogJson.isNotEmpty) {
      cards.addAll(parseTsCards(tsRogJson, 'rogmovies', rogBase));
    }

    if (key != 'dual-audio' &&
        key != 'dualaudio' &&
        key != 'indian' &&
        key != 'bollywood') {
      cards.sort((a, b) {
        if (a.datePublished == null && b.datePublished == null) return 0;
        if (a.datePublished == null) return 1;
        if (b.datePublished == null) return -1;
        return b.datePublished!.compareTo(a.datePublished!);
      });
    }

    final items = <ManifestItem>[];
    final seenUrls = <String>{};
    final seenIds = <int>{};
    final seenTitles = <String>{};
    final currentYear = DateTime.now().year;

    for (final card in cards) {
      if (seenUrls.contains(card.postUrl)) continue;
      seenUrls.add(card.postUrl);

      final item = _buildManifestItemStatic(
        card,
        titleIndex: titleIndex,
        categoryTag: key,
        currentYear: currentYear,
      );

      final cleanTitle =
          ManifestItem.cleanPostTitle(item.title).toLowerCase().trim();
      if (seenIds.contains(item.id) ||
          (cleanTitle.isNotEmpty && seenTitles.contains(cleanTitle))) {
        continue;
      }
      seenIds.add(item.id);
      if (cleanTitle.isNotEmpty) seenTitles.add(cleanTitle);
      items.add(item);
    }

    return List<ManifestItem>.unmodifiable(items);
  }

  Future<List<ManifestItem>> fetchCategoryItems(
    String categoryOrGenre, {
    Map<String, ManifestItem>? localMap,
  }) async {
    return fetchCategoryPage(categoryOrGenre, page: 1, localMap: localMap);
  }
}

class _ParsedDiskCache {
  final List<ManifestItem>? top10Indian;
  final List<ManifestItem>? top10HindiDub;
  final List<ManifestItem>? carousel;
  final Map<String, List<ManifestItem>>? categories;

  const _ParsedDiskCache({
    this.top10Indian,
    this.top10HindiDub,
    this.carousel,
    this.categories,
  });
}

class _HomeTopListsIsolateResult {
  final List<ManifestItem> top10IndianItems;
  final List<ManifestItem> top10HindiDubItems;
  final List<ScrapedSiteCard> carouselCards;

  const _HomeTopListsIsolateResult({
    required this.top10IndianItems,
    required this.top10HindiDubItems,
    required this.carouselCards,
  });
}
