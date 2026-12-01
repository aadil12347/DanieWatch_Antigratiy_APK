import 'dart:async';
import 'dart:developer' as dev;
import 'dart:isolate';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/search_utils.dart';
import '../../data/clients/omdb_client.dart';
import '../../data/clients/tmdb_client.dart';
import '../../data/repositories/posting_record_repository.dart';
import '../../data/services/database_sync_service.dart';
import '../../domain/models/manifest_item.dart';
import '../../services/extraction/movie_site_scraper_service.dart';
import 'app_init_provider.dart';

final RegExp _yearPattern = RegExp(r'\b(19\d\d|20\d\d)\b');

// ═══════════════════════════════════════════════════════════════════════════════
// Local Database Synchronizer & Loader Providers
// ═══════════════════════════════════════════════════════════════════════════════

final databaseSyncProvider = FutureProvider<bool>((ref) async {
  dev.log('[DatabaseSyncProvider] Remote GitHub database sync disabled.');
  return true;
});

/// Exposes all ManifestItems loaded from the locally cached database file.
final localManifestItemsProvider = FutureProvider<List<ManifestItem>>((ref) async {
  final initState = await ref.watch(appInitProvider.future);
  if (!initState.isComplete) {
    return const [];
  }

  // Yield a frame so initial paint completes; Isolate.run parses off the UI thread.
  await Future<void>.delayed(Duration.zero);

  final items = await DatabaseSyncService.instance.loadLocalIndex();
  dev.log('[localManifestItemsProvider] Loaded ${items.length} items from local database.');
  return items;
});

/// Exposes an O(1) lookup map of all items: ID -> ManifestItem.
/// Reuses the pre-built map from [DatabaseSyncService] so 20,000 entries are
/// never iterated or allocated on the UI isolate.
final localManifestMapProvider = Provider<Map<String, ManifestItem>>((ref) {
  final itemsAsync = ref.watch(localManifestItemsProvider);
  final prebuilt = DatabaseSyncService.instance.cachedByStringId;
  if (prebuilt != null && prebuilt.isNotEmpty) {
    return prebuilt;
  }
  final items = itemsAsync.valueOrNull;
  if (items == null || items.isEmpty) return const {};
  return {for (final item in items) item.id.toString(): item};
});

/// Exposes the list of ManifestItems sorted by release date, priority, and ID
/// on a background isolate so sorting 20,000 items never blocks UI frames.
final sortedManifestItemsProvider = FutureProvider<List<ManifestItem>>((ref) async {
  final items = await ref.watch(localManifestItemsProvider.future);
  if (items.isEmpty) return const [];

  final priorityMap = await PostingRecordRepository.instance.buildPriorityMap();

  return Isolate.run(() {
    final sorted = List<ManifestItem>.of(items);
    sorted.sort((a, b) {
      final dateA = a.releaseDate ?? '';
      final dateB = b.releaseDate ?? '';
      final dateCompare = dateB.compareTo(dateA);
      if (dateCompare != 0) return dateCompare;

      final prioA = priorityMap['${a.id}-${a.mediaType}'] ?? 999999;
      final prioB = priorityMap['${b.id}-${b.mediaType}'] ?? 999999;
      final prioCompare = prioA.compareTo(prioB);
      if (prioCompare != 0) return prioCompare;

      return b.id.compareTo(a.id);
    });
    return List<ManifestItem>.unmodifiable(sorted);
  });
});

// ═══════════════════════════════════════════════════════════════════════════════
// Dynamic Poster Loading Provider (TMDB -> OMDb Fallback)
// ═══════════════════════════════════════════════════════════════════════════════

final posterUrlProvider = FutureProvider.family<String?, String>((ref, idAndType) async {
  final parts = idAndType.split('_');
  final id = parts[0];
  final type = parts.length > 1 ? parts[1] : 'movie';

  final scrapedItem = MovieSiteScraperService.instance.itemMap[id];
  if (scrapedItem != null) {
    if (scrapedItem.posterUrl != null && scrapedItem.posterUrl!.isNotEmpty) {
      return scrapedItem.posterUrl;
    }
    if (scrapedItem.tmdbPosterPath != null && scrapedItem.tmdbPosterPath!.isNotEmpty) {
      return TmdbClient.posterUrl(scrapedItem.tmdbPosterPath);
    }
  }

  if (id.startsWith('tt')) {
    return OmdbClient.instance.getPoster(id);
  }

  final tmdbId = int.tryParse(id);
  if (tmdbId != null && tmdbId > 0) {
    try {
      final isTv = type == 'tv' || type == 'series';
      final details = isTv
          ? await TmdbClient.instance.getTvDetails(tmdbId)
          : await TmdbClient.instance.getMovieDetails(tmdbId);
      final posterPath = details?['poster_path']?.toString();
      if (posterPath != null && posterPath.isNotEmpty) {
        return TmdbClient.posterUrl(posterPath);
      }
    } catch (_) {}
  }

  final map = ref.read(localManifestMapProvider);
  final item = map[id];
  if (item != null && item.imdbId != null && item.imdbId!.startsWith('tt')) {
    return OmdbClient.instance.getPoster(item.imdbId!);
  }

  return null;
});

/// Dynamically resolves a release year for an item if not present in the initial item model.
/// Checks O(1) local caches and title regex BEFORE making any network calls.
final releaseYearProvider = FutureProvider.family<int?, String>((ref, key) async {
  final parts = key.split('___');
  final idStr = parts[0];
  final type = parts.length > 1 ? parts[1] : 'movie';
  final rawTitle = parts.length > 2 ? parts.sublist(2).join('___') : '';

  // 1. Check live scraped service itemMap first (0ms)
  final scrapedItem = MovieSiteScraperService.instance.itemMap[idStr];
  if (scrapedItem != null) {
    final yr = scrapedItem.displayYear ?? scrapedItem.releaseYear;
    if (yr != null && yr > 0) return yr;
  }

  // 2. Check local manifest map (0ms)
  final localItem = ref.read(localManifestMapProvider)[idStr];
  if (localItem != null) {
    final yr = localItem.displayYear ?? localItem.releaseYear;
    if (yr != null && yr > 0) return yr;
  }

  // 3. Fast regex extraction from rawTitle BEFORE firing network requests (0ms)
  if (rawTitle.isNotEmpty) {
    final m = _yearPattern.firstMatch(rawTitle);
    if (m != null) {
      final parsed = int.tryParse(m.group(1)!);
      if (parsed != null && parsed > 0) return parsed;
    }
  }

  final parsedId = int.tryParse(idStr);
  final resolvedId = parsedId != null
      ? MovieSiteScraperService.instance.getResolvedTmdbId(parsedId)
      : 0;

  // 4. Query cached TMDB details if we have a valid real TMDB ID
  if (ManifestItem.isRealTmdbId(resolvedId) && scrapedItem == null) {
    try {
      final isTv = type == 'tv' || type == 'series';
      final details = isTv
          ? await TmdbClient.instance.getTvDetails(resolvedId)
          : await TmdbClient.instance.getMovieDetails(resolvedId);
      final relDate =
          (details?['release_date'] ?? details?['first_air_date'])?.toString();
      if (relDate != null && relDate.isNotEmpty) {
        final m = _yearPattern.firstMatch(relDate);
        if (m != null) return int.tryParse(m.group(1)!);
      }
    } catch (_) {}
  }

  // 5. Lightweight TMDB Multi search fallback (cached in SQLite)
  final pureTitle = MovieSiteScraperService.extractPureTitle(rawTitle);
  final query = pureTitle.isNotEmpty ? pureTitle : rawTitle;
  if (query.isNotEmpty) {
    try {
      final results = await TmdbClient.instance.searchMulti(query);
      if (results.isNotEmpty) {
        final relDate = (results.first['release_date'] ??
                results.first['first_air_date'])
            ?.toString();
        if (relDate != null && relDate.isNotEmpty) {
          final m = _yearPattern.firstMatch(relDate);
          if (m != null) return int.tryParse(m.group(1)!);
        }
      }
    } catch (_) {}
  }

  return null;
});

// ═══════════════════════════════════════════════════════════════════════════════
// Home Screen Providers (Local-Cache Powered)
// ═══════════════════════════════════════════════════════════════════════════════

class ContentSection {
  final String title;
  final List<ManifestItem> items;
  final bool isRanked;
  final String? categorySlug;
  const ContentSection({
    required this.title,
    required this.items,
    this.isRanked = false,
    this.categorySlug,
  });
}

Future<List<ManifestItem>> _buildHybridTopList({
  required String folder,
  required int maxSlots,
  required Map<String, ManifestItem> localMap,
  required List<Map<String, dynamic>> trendingPool,
  required Set<int> excludeIds,
  required List<ManifestItem> sortedItems,
}) async {
  final curatedPicks = await DatabaseSyncService.instance.loadTopPicks(folder);

  final List<ManifestItem?> slots = List.filled(maxSlots, null);
  final Set<int> usedIds = {...excludeIds};

  for (final entry in curatedPicks.entries) {
    final pos = entry.key;
    final tmdbId = entry.value;
    if (pos < 1 || pos > maxSlots) continue;
    if (usedIds.contains(tmdbId)) continue;

    final localItem = localMap[tmdbId.toString()];
    if (localItem != null) {
      slots[pos - 1] = localItem.copyWith(isTrending: true, trendingRank: pos);
      usedIds.add(tmdbId);
    }
  }

  int trendingIdx = 0;
  for (int i = 0; i < maxSlots; i++) {
    if (slots[i] != null) continue;
    while (trendingIdx < trendingPool.length) {
      final trendingItem = trendingPool[trendingIdx];
      trendingIdx++;
      final tId = trendingItem['id'];
      if (tId is! int || tId <= 0) continue;
      if (usedIds.contains(tId)) continue;

      final localItem = localMap[tId.toString()];
      if (localItem != null) {
        slots[i] = localItem.copyWith(isTrending: true, trendingRank: i + 1);
        usedIds.add(tId);
        break;
      }
    }
  }

  int sortedIdx = 0;
  for (int i = 0; i < maxSlots; i++) {
    if (slots[i] != null) continue;
    while (sortedIdx < sortedItems.length) {
      final item = sortedItems[sortedIdx];
      sortedIdx++;
      if (usedIds.contains(item.id)) continue;

      slots[i] = item.copyWith(isTrending: true, trendingRank: i + 1);
      usedIds.add(item.id);
      break;
    }
  }

  return slots.whereType<ManifestItem>().toList();
}

final _tmdbDailyTrendingProvider =
    FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final results = await Future.wait([
    TmdbClient.instance.getTrending('all', timeWindow: 'day'),
    TmdbClient.instance.getTrending('all', timeWindow: 'week'),
  ]);

  final seen = <int>{};
  final merged = <Map<String, dynamic>>[];
  for (final list in results) {
    for (final item in list) {
      final id = item['id'];
      if (id is int && seen.add(id)) {
        merged.add(item);
      }
    }
  }
  return merged;
});

final topPicksSyncProvider = FutureProvider<bool>((ref) async {
  return true;
});

/// Featured content for the Carousel (Top 5 from VegaMovies homepage)
final mergedCarouselProvider = FutureProvider<List<ManifestItem>>((ref) async {
  await ensureAppCachesPrepared();
  final scraper = MovieSiteScraperService.instance;
  final localMap =
      scraper.hasHomeTopListsCache ? null : ref.read(localManifestMapProvider);
  try {
    final topLists = await scraper.fetchHomeTopLists(localMap: localMap);
    final carousel = topLists['carousel'] ?? topLists['top5'];
    if (carousel != null && carousel.isNotEmpty) {
      return carousel;
    }
  } catch (e) {
    dev.log('[mergedCarouselProvider] Live fetch error: $e, falling back to local hybrid');
  }

  final trending = await ref.watch(_tmdbDailyTrendingProvider.future);
  final sorted = await ref.watch(sortedManifestItemsProvider.future);
  return _buildHybridTopList(
    folder: 'Top 5',
    maxSlots: 5,
    localMap: localMap ?? const {},
    trendingPool: trending,
    excludeIds: {},
    sortedItems: sorted,
  );
});

/// Top 10 Indian Today provider (2026 Indian releases from RogMovies)
final top10IndianProvider = FutureProvider<List<ManifestItem>>((ref) async {
  await ensureAppCachesPrepared();
  final scraper = MovieSiteScraperService.instance;
  final localMap =
      scraper.hasHomeTopListsCache ? null : ref.read(localManifestMapProvider);
  try {
    final topLists = await scraper.fetchHomeTopLists(localMap: localMap);
    final indian = topLists['top10Indian'];
    if (indian != null && indian.isNotEmpty) {
      return indian;
    }
  } catch (e) {
    dev.log('[top10IndianProvider] Live fetch error: $e, falling back to sorted items');
  }

  final sorted = await ref.watch(sortedManifestItemsProvider.future);
  return sorted.take(10).toList();
});

/// Top 10 Hindi Dub Today provider
final top10HindiDubProvider = FutureProvider<List<ManifestItem>>((ref) async {
  await ensureAppCachesPrepared();
  final scraper = MovieSiteScraperService.instance;
  final localMap =
      scraper.hasHomeTopListsCache ? null : ref.read(localManifestMapProvider);
  try {
    final topLists = await scraper.fetchHomeTopLists(localMap: localMap);
    final top10 = topLists['top10HindiDub'] ?? topLists['top10'];
    if (top10 != null && top10.isNotEmpty) {
      return top10;
    }
  } catch (e) {
    dev.log('[top10HindiDubProvider] Live fetch error: $e, falling back to local hybrid');
  }

  final trending = await ref.watch(_tmdbDailyTrendingProvider.future);
  final sorted = await ref.watch(sortedManifestItemsProvider.future);
  final indianItems = await ref.watch(top10IndianProvider.future);
  final indianIds = indianItems.map((item) => item.id).toSet();

  return _buildHybridTopList(
    folder: 'Top 10',
    maxSlots: 10,
    localMap: localMap ?? const {},
    trendingPool: trending,
    excludeIds: indianIds,
    sortedItems: sorted,
  );
});

final mergedTop10Provider = top10HindiDubProvider;

final categoryRefreshTriggerProvider = StateProvider<int>((ref) => 0);

bool _sectionsContentEqual(
  List<ContentSection>? prev,
  List<ContentSection> next,
) {
  if (prev == null || prev.length != next.length) return false;
  for (int i = 0; i < prev.length; i++) {
    final a = prev[i];
    final b = next[i];
    if (a.title != b.title || a.items.length != b.items.length) return false;
    if (identical(a.items, b.items)) continue;
    for (int j = 0; j < a.items.length; j++) {
      if (a.items[j].id != b.items[j].id) return false;
    }
  }
  return true;
}

/// Home screen sections compiled with 0ms disk cache and batched emissions.
/// Coalesces section emissions into at most 1–2 batched snapshots instead of
/// rebuilding the scroll tree 11 times sequentially.
final homeSectionsProvider = StreamProvider<List<ContentSection>>((ref) async* {
  ref.watch(categoryRefreshTriggerProvider);
  final localMap = ref.read(localManifestMapProvider);
  final scraper = MovieSiteScraperService.instance;

  Timer? homeInvalidateDebounce;
  Timer? catTriggerDebounce;

  scraper.onHomeRefreshed = () {
    homeInvalidateDebounce?.cancel();
    homeInvalidateDebounce = Timer(const Duration(milliseconds: 250), () {
      ref.invalidate(mergedCarouselProvider);
      ref.invalidate(top10IndianProvider);
      ref.invalidate(top10HindiDubProvider);
      ref.read(categoryRefreshTriggerProvider.notifier).state++;
    });
  };
  scraper.onCategoriesRefreshed = () {
    catTriggerDebounce?.cancel();
    catTriggerDebounce = Timer(const Duration(milliseconds: 300), () {
      ref.read(categoryRefreshTriggerProvider.notifier).state++;
    });
  };

  ref.onDispose(() {
    homeInvalidateDebounce?.cancel();
    catTriggerDebounce?.cancel();
    scraper.onHomeRefreshed = null;
    scraper.onCategoriesRefreshed = null;
  });

  const categoryDefs = [
    ('korean', 'Korean'),
    ('chinese', 'Chinese'),
    ('anime', 'Anime'),
    ('action', 'Action'),
    ('sci-fi', 'Sci-Fi'),
    ('comedy', 'Comedy'),
    ('thriller', 'Thriller'),
    ('horror', 'Horror'),
    ('romance', 'Romance'),
  ];

  await ensureAppCachesPrepared();
  await scraper.loadDiskCache();

  List<ContentSection>? lastYielded;

  // Check whether all 9 category caches are already warm in RAM
  final missingSlugs = <String>[
    for (final def in categoryDefs)
      if (scraper.getCachedCategory(def.$1) == null ||
          scraper.getCachedCategory(def.$1)!.isEmpty)
        def.$1,
  ];

  // If we need to batch-parse missing category assets, emit Top 10 rows first
  // so above-the-fold content paints on frame 1 while the single batch isolate runs.
  if (missingSlugs.isNotEmpty) {
    final topFast = <ContentSection>[
      if (scraper.cachedTop10Indian != null && scraper.cachedTop10Indian!.isNotEmpty)
        ContentSection(
          title: 'Top 10 Indian Today',
          items: scraper.cachedTop10Indian!,
          isRanked: true,
        ),
      if (scraper.cachedTop10HindiDub != null &&
          scraper.cachedTop10HindiDub!.isNotEmpty)
        ContentSection(
          title: 'Top 10 Hindi Dub Today',
          items: scraper.cachedTop10HindiDub!,
          isRanked: true,
        ),
    ];
    if (topFast.isNotEmpty) {
      lastYielded = List<ContentSection>.unmodifiable(topFast);
      yield lastYielded;
    }

    // Batch-parse ALL missing categories in ONE background isolate run (instead of 9!)
    await scraper.loadCategoriesDiskCacheBatch(missingSlugs);
  }

  final cachedSections = <ContentSection>[
    if (scraper.cachedTop10Indian != null && scraper.cachedTop10Indian!.isNotEmpty)
      ContentSection(
        title: 'Top 10 Indian Today',
        items: scraper.cachedTop10Indian!,
        isRanked: true,
      ),
    if (scraper.cachedTop10HindiDub != null &&
        scraper.cachedTop10HindiDub!.isNotEmpty)
      ContentSection(
        title: 'Top 10 Hindi Dub Today',
        items: scraper.cachedTop10HindiDub!,
        isRanked: true,
      ),
    for (final def in categoryDefs)
      if (scraper.getCachedCategory(def.$1) != null &&
          scraper.getCachedCategory(def.$1)!.isNotEmpty)
        ContentSection(
          title: def.$2,
          items: scraper.getCachedCategory(def.$1)!,
          categorySlug: def.$1,
        ),
  ];

  if (cachedSections.isNotEmpty) {
    if (!_sectionsContentEqual(lastYielded, cachedSections)) {
      lastYielded = List<ContentSection>.unmodifiable(cachedSections);
      yield lastYielded;
    }
  } else {
    final emptySections = List<ContentSection>.unmodifiable([
      const ContentSection(title: 'Top 10 Indian Today', items: [], isRanked: true),
      const ContentSection(title: 'Top 10 Hindi Dub Today', items: [], isRanked: true),
      ...categoryDefs.map(
        (d) => ContentSection(title: d.$2, items: const [], categorySlug: d.$1),
      ),
    ]);
    lastYielded = emptySections;
    yield emptySections;
  }

  // Trigger staleness checks / live fallback (returns immediately when cache is warm)
  List<ManifestItem> liveIndian = scraper.cachedTop10Indian ?? const [];
  List<ManifestItem> liveHindiDub = scraper.cachedTop10HindiDub ?? const [];

  try {
    final topLists = await scraper.fetchHomeTopLists(localMap: localMap);
    liveIndian = topLists['top10Indian'] ?? liveIndian;
    liveHindiDub = topLists['top10HindiDub'] ?? topLists['top10'] ?? liveHindiDub;
  } catch (e) {
    dev.log('[homeSectionsProvider] Top lists fetch error: $e');
  }

  final categoryResults = await Future.wait(
    categoryDefs.map((def) async {
      try {
        final items =
            await scraper.fetchCategoryPage(def.$1, page: 1, localMap: localMap);
        if (items.isNotEmpty) {
          return MapEntry(
            def.$2,
            ContentSection(title: def.$2, items: items, categorySlug: def.$1),
          );
        }
      } catch (e) {
        dev.log('[homeSectionsProvider] Category ${def.$2} fetch error: $e');
      }
      return null;
    }),
  );

  final currentSectionsMap = <String, ContentSection>{
    for (final res in categoryResults)
      if (res != null) res.key: res.value,
  };

  final fullSections = <ContentSection>[
    if (liveIndian.isNotEmpty)
      ContentSection(
        title: 'Top 10 Indian Today',
        items: liveIndian,
        isRanked: true,
      ),
    if (liveHindiDub.isNotEmpty)
      ContentSection(
        title: 'Top 10 Hindi Dub Today',
        items: liveHindiDub,
        isRanked: true,
      ),
    for (final catDef in categoryDefs)
      if (currentSectionsMap.containsKey(catDef.$2))
        currentSectionsMap[catDef.$2]!
      else if (scraper.getCachedCategory(catDef.$1) != null &&
          scraper.getCachedCategory(catDef.$1)!.isNotEmpty)
        ContentSection(
          title: catDef.$2,
          items: scraper.getCachedCategory(catDef.$1)!,
          categorySlug: catDef.$1,
        ),
  ];

  // Only emit & persist if sections actually changed — avoids redundant scroll rebuilds!
  if (fullSections.isNotEmpty && !_sectionsContentEqual(lastYielded, fullSections)) {
    yield List<ContentSection>.unmodifiable(fullSections);
    await scraper.saveDiskCache();
  }
});

// ═══════════════════════════════════════════════════════════════════════════════
// Category Pagination via Local Database Cache
// ═══════════════════════════════════════════════════════════════════════════════

class PaginatedCategoryState {
  final List<ManifestItem> items;
  final int currentPage;
  final int minPage;
  final int maxPage;
  final bool isLoadingMore;
  final bool isLoadingPrevious;
  final bool isJumping;
  final int? targetPage;
  final bool scrollToBottomOnLoad;
  final bool hasMore;
  final bool hasPrevious;
  final String? error;

  const PaginatedCategoryState({
    this.items = const [],
    this.currentPage = 0,
    this.minPage = 1,
    this.maxPage = 1,
    this.isLoadingMore = false,
    this.isLoadingPrevious = false,
    this.isJumping = false,
    this.targetPage,
    this.scrollToBottomOnLoad = false,
    this.hasMore = true,
    this.hasPrevious = false,
    this.error,
  });

  PaginatedCategoryState copyWith({
    List<ManifestItem>? items,
    int? currentPage,
    int? minPage,
    int? maxPage,
    bool? isLoadingMore,
    bool? isLoadingPrevious,
    bool? isJumping,
    int? targetPage,
    bool? scrollToBottomOnLoad,
    bool? hasMore,
    bool? hasPrevious,
    String? Function()? errorOverride,
  }) {
    return PaginatedCategoryState(
      items: items ?? this.items,
      currentPage: currentPage ?? this.currentPage,
      minPage: minPage ?? this.minPage,
      maxPage: maxPage ?? this.maxPage,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      isLoadingPrevious: isLoadingPrevious ?? this.isLoadingPrevious,
      isJumping: isJumping ?? this.isJumping,
      targetPage: targetPage ?? this.targetPage,
      scrollToBottomOnLoad: scrollToBottomOnLoad ?? this.scrollToBottomOnLoad,
      hasMore: hasMore ?? this.hasMore,
      hasPrevious: hasPrevious ?? this.hasPrevious,
      error: errorOverride != null ? errorOverride() : error,
    );
  }
}

class PaginatedCategoryNotifier
    extends StateNotifier<AsyncValue<PaginatedCategoryState>> {
  final String category;
  final Ref ref;
  bool _initialized = false;
  StreamSubscription<({String category, List<ManifestItem> items})>? _refreshSub;

  static const Set<String> _liveCategories = {
    'all',
    'explore',
    'search',
    'action',
    'indian',
    'dual-audio',
    'dualaudio',
    'bollywood',
    'hollywood',
    'anime',
    'korean',
    'k-drama',
    'chinese',
    'punjabi',
    'pakistani',
    'comedy',
    'thriller',
    'horror',
    'sci-fi',
    'romance',
    'adventure',
    'crime',
    'drama',
    'fantasy',
    'mystery',
    'animation',
  };

  PaginatedCategoryNotifier(this.category, this.ref)
      : super(_getInitialState(category)) {
    if (state.hasValue && state.value!.items.isNotEmpty) {
      _initialized = true;
    }
    _listenToBackgroundRefresh();
  }

  @override
  void dispose() {
    _refreshSub?.cancel();
    super.dispose();
  }

  static AsyncValue<PaginatedCategoryState> _getInitialState(String category) {
    final cat = category.toLowerCase().trim();
    final cached =
        MovieSiteScraperService.instance.getCategoryPageSync(cat, page: 1);
    if (cached != null && cached.isNotEmpty) {
      return AsyncValue.data(PaginatedCategoryState(
        items: cached,
        currentPage: 1,
        minPage: 1,
        maxPage: 1,
        hasMore: cached.length >= 10,
        hasPrevious: false,
      ));
    }
    return const AsyncValue.loading();
  }

  void _listenToBackgroundRefresh() {
    final thisCat = category.toLowerCase().trim();
    _refreshSub =
        MovieSiteScraperService.instance.categoryRefreshedStream.listen((event) {
      if (!mounted) return;
      if (event.category == thisCat && event.items.isNotEmpty) {
        final current = state.valueOrNull;
        if (current != null &&
            current.currentPage == 1 &&
            !identical(current.items, event.items)) {
          state = AsyncValue.data(current.copyWith(items: event.items));
        }
      }
    });
  }

  void ensureInitialized() {
    if (_initialized) {
      _backgroundCheck();
      return;
    }
    _initialized = true;
    _loadFirstPage();
  }

  Future<void> _backgroundCheck() async {
    try {
      final results = await _fetchLocalPage(1);
      if (!mounted) return;
      if (results.isNotEmpty) {
        final current = state.valueOrNull;
        if (current != null &&
            current.currentPage == 1 &&
            !identical(current.items, results)) {
          state = AsyncValue.data(current.copyWith(items: results));
        }
      }
    } catch (_) {}
  }

  Future<void> _loadFirstPage() async {
    try {
      final results = await _fetchLocalPage(1);
      if (!mounted) return;
      final cat = category.toLowerCase().trim();
      final minPageSize = _liveCategories.contains(cat) ? 10 : 30;

      state = AsyncValue.data(PaginatedCategoryState(
        items: results,
        currentPage: 1,
        minPage: 1,
        maxPage: 1,
        hasMore: results.length >= minPageSize,
        hasPrevious: false,
      ));
    } catch (e, stack) {
      dev.log('[PaginatedCategory] $category page 1 error: $e', stackTrace: stack);
      final fallback =
          MovieSiteScraperService.instance.getCategoryPageSync(category, page: 1);
      if (fallback != null && fallback.isNotEmpty) {
        state = AsyncValue.data(PaginatedCategoryState(
          items: fallback,
          currentPage: 1,
          minPage: 1,
          maxPage: 1,
          hasMore: true,
          hasPrevious: false,
        ));
      } else {
        state = AsyncValue.error(e, stack);
      }
    }
  }

  Future<void> loadNextPage() async {
    final current = state.valueOrNull;
    if (current == null || current.isLoadingMore || !current.hasMore) return;

    final nextPage = current.maxPage + 1;
    state = AsyncValue.data(
      current.copyWith(isLoadingMore: true, errorOverride: () => null),
    );

    try {
      final results = await _fetchLocalPage(nextPage);
      if (!mounted) return;

      final cat = category.toLowerCase().trim();
      final minPageSize = _liveCategories.contains(cat) ? 10 : 30;

      state = AsyncValue.data(current.copyWith(
        items: List<ManifestItem>.unmodifiable([...current.items, ...results]),
        maxPage: nextPage,
        currentPage: nextPage,
        isLoadingMore: false,
        hasMore: results.length >= minPageSize,
      ));
    } catch (e, stack) {
      dev.log('[PaginatedCategory] $category page $nextPage error: $e',
          stackTrace: stack);
      if (mounted) {
        state = AsyncValue.data(current.copyWith(
          isLoadingMore: false,
          errorOverride: () => e.toString(),
        ));
      }
    }
  }

  Future<void> loadPreviousPage() async {
    final current = state.valueOrNull;
    if (current == null ||
        current.isLoadingPrevious ||
        !current.hasPrevious ||
        current.minPage <= 1) {
      return;
    }

    final prevPage = current.minPage - 1;
    state = AsyncValue.data(
      current.copyWith(isLoadingPrevious: true, errorOverride: () => null),
    );

    try {
      final results = await _fetchLocalPage(prevPage);
      if (!mounted) return;

      state = AsyncValue.data(current.copyWith(
        items: List<ManifestItem>.unmodifiable([...results, ...current.items]),
        minPage: prevPage,
        currentPage: prevPage,
        isLoadingPrevious: false,
        hasPrevious: prevPage > 1,
      ));
    } catch (e, stack) {
      dev.log('[PaginatedCategory] $category previous page $prevPage error: $e',
          stackTrace: stack);
      if (mounted) {
        state = AsyncValue.data(current.copyWith(
          isLoadingPrevious: false,
          errorOverride: () => e.toString(),
        ));
      }
    }
  }

  Future<void> jumpToPage(int targetPage) async {
    final current = state.valueOrNull;
    if (current == null) return;
    if (targetPage == current.currentPage && current.items.isNotEmpty) return;

    final wasMovingUp = targetPage < current.currentPage;

    state = AsyncValue.data(current.copyWith(
      isJumping: true,
      targetPage: targetPage,
      isLoadingMore: true,
      scrollToBottomOnLoad: wasMovingUp,
      errorOverride: () => null,
    ));

    try {
      final results = await _fetchLocalPage(targetPage);
      if (!mounted) return;

      final cat = category.toLowerCase().trim();
      final minPageSize = _liveCategories.contains(cat) ? 10 : 30;

      if (results.isEmpty) {
        if (targetPage > 1) {
          MovieSiteScraperService.instance
              .updateCategoryTotalPages(cat, targetPage - 1);
        }
        state = AsyncValue.data(current.copyWith(
          isJumping: false,
          isLoadingMore: false,
          targetPage: null,
          scrollToBottomOnLoad: false,
          hasMore: false,
        ));
        return;
      }

      state = AsyncValue.data(PaginatedCategoryState(
        items: results,
        currentPage: targetPage,
        minPage: targetPage,
        maxPage: targetPage,
        isJumping: false,
        targetPage: null,
        isLoadingMore: false,
        isLoadingPrevious: false,
        scrollToBottomOnLoad: wasMovingUp,
        hasMore: results.length >= minPageSize,
        hasPrevious: targetPage > 1,
      ));
    } catch (e, stack) {
      dev.log('[PaginatedCategory] $category jump to page $targetPage error: $e',
          stackTrace: stack);
      if (mounted) {
        state = AsyncValue.data(current.copyWith(
          isJumping: false,
          isLoadingMore: false,
          targetPage: null,
          errorOverride: () => e.toString(),
        ));
      }
    }
  }

  Future<List<ManifestItem>> _fetchLocalPage(
    int page, {
    bool forceRefresh = false,
  }) async {
    final cat = category.toLowerCase().trim();
    if (_liveCategories.contains(cat)) {
      try {
        final localMap = ref.read(localManifestMapProvider);
        final liveItems = await MovieSiteScraperService.instance
            .fetchCategoryPage(cat,
                page: page, localMap: localMap, forceRefresh: forceRefresh);
        if (liveItems.isNotEmpty) {
          return liveItems;
        }
      } catch (e) {
        dev.log('[_fetchLocalPage] Error fetching live $cat page $page: $e');
      }
      if (page == 1 && !forceRefresh) {
        final syncFallback =
            MovieSiteScraperService.instance.getCategoryPageSync(cat, page: 1);
        if (syncFallback != null && syncFallback.isNotEmpty) {
          return syncFallback;
        }
      }
      return const [];
    }

    final sorted = await ref.read(sortedManifestItemsProvider.future);
    final slug = category;
    // Offload scanning 20,000 items to a background isolate
    return Isolate.run(() {
      final filtered = _filterCategory(sorted, slug);
      const int limit = 30;
      final int offset = (page - 1) * limit;
      if (offset >= filtered.length) return const <ManifestItem>[];
      return List<ManifestItem>.unmodifiable(
        filtered.skip(offset).take(limit),
      );
    });
  }

  /// Non-blocking pull-to-refresh: keeps existing grid items visible while
  /// fetching & parsing page 1 off the UI isolate, then swaps atomically.
  Future<void> refresh({bool forceRefresh = true}) async {
    try {
      final results = await _fetchLocalPage(1, forceRefresh: forceRefresh);
      if (!mounted) return;
      if (results.isNotEmpty) {
        state = AsyncValue.data(PaginatedCategoryState(
          items: results,
          currentPage: 1,
          minPage: 1,
          maxPage: 1,
          hasMore: results.length >= 10,
          hasPrevious: false,
        ));
      }
    } catch (e, stack) {
      dev.log('[PaginatedCategory] $category refresh error: $e', stackTrace: stack);
    }
  }
}

final paginatedCategoryProvider = StateNotifierProvider.family<
    PaginatedCategoryNotifier, AsyncValue<PaginatedCategoryState>, String>(
  (ref, category) {
    return PaginatedCategoryNotifier(category, ref);
  },
);

String categoryLabelToSlug(String label) {
  const map = {
    'Search': 'search',
    'Explore': 'search',
    'Indian': 'indian',
    'Dual Audio': 'dual-audio',
    'Korean': 'korean',
    'K-Drama': 'korean',
    'Chinese': 'chinese',
    'Anime': 'anime',
    'Action': 'action',
    'Sci-Fi': 'sci-fi',
    'Comedy': 'comedy',
    'Thriller': 'thriller',
    'Horror': 'horror',
    'Romance': 'romance',
    'Adventure': 'adventure',
    'Crime': 'crime',
    'Drama': 'drama',
    'Mystery': 'mystery',
    'Fantasy': 'fantasy',
    'Animation': 'animation',
    'Bollywood': 'indian',
    'Hollywood': 'hollywood',
    'Punjabi': 'punjabi',
    'Pakistani': 'pakistani',
  };
  return map[label] ?? label.toLowerCase();
}

List<ManifestItem> _filterCategory(List<ManifestItem> all, String categorySlug) {
  final s = categorySlug.toLowerCase();
  if (s == 'all') return all;
  return all.where((item) => FilterUtils.matchesCategorySlug(item, s)).toList();
}

// ═══════════════════════════════════════════════════════════════════════════════
// UI Grid Category Aliases
// ═══════════════════════════════════════════════════════════════════════════════

final globalItemsProvider = Provider<AsyncValue<List<ManifestItem>>>((ref) {
  return ref.watch(paginatedCategoryProvider('all')).whenData((s) => s.items);
});

final allItemsProvider = Provider<List<ManifestItem>>((ref) {
  return ref.watch(globalItemsProvider).valueOrNull ?? const [];
});

final indianProvider = Provider<AsyncValue<List<ManifestItem>>>((ref) {
  return ref.watch(paginatedCategoryProvider('indian')).whenData((s) => s.items);
});

final bollywoodProvider = indianProvider;

final koreanProvider = Provider<AsyncValue<List<ManifestItem>>>((ref) {
  return ref.watch(paginatedCategoryProvider('korean')).whenData((s) => s.items);
});

final animeProvider = Provider<AsyncValue<List<ManifestItem>>>((ref) {
  return ref.watch(paginatedCategoryProvider('anime')).whenData((s) => s.items);
});

final hollywoodProvider = Provider<AsyncValue<List<ManifestItem>>>((ref) {
  return ref
      .watch(paginatedCategoryProvider('hollywood'))
      .whenData((s) => s.items);
});

final chineseProvider = Provider<AsyncValue<List<ManifestItem>>>((ref) {
  return ref.watch(paginatedCategoryProvider('chinese')).whenData((s) => s.items);
});

final punjabiProvider = Provider<AsyncValue<List<ManifestItem>>>((ref) {
  return ref.watch(paginatedCategoryProvider('punjabi')).whenData((s) => s.items);
});

final pakistaniProvider = Provider<AsyncValue<List<ManifestItem>>>((ref) {
  return ref
      .watch(paginatedCategoryProvider('pakistani'))
      .whenData((s) => s.items);
});
