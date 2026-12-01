import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/search_utils.dart';
import '../../domain/models/manifest_item.dart';
import '../../services/extraction/movie_site_scraper_service.dart';
import 'manifest_provider.dart';

/// Comprehensive filter state
class SearchFilters {
  final Set<String> categories;
  final Set<String> regions;
  final Set<String> originalLanguages;
  final Set<String> genres;
  final Set<String> years;
  final String sortBy;

  const SearchFilters({
    this.categories = const {},
    this.regions = const {},
    this.originalLanguages = const {},
    this.genres = const {},
    this.years = const {},
    this.sortBy = 'Popularity',
  });

  bool get hasActiveFilters =>
      categories.isNotEmpty ||
      regions.isNotEmpty ||
      originalLanguages.isNotEmpty ||
      genres.isNotEmpty ||
      years.isNotEmpty ||
      sortBy != 'Popularity';

  SearchFilters copyWith({
    Set<String>? categories,
    Set<String>? regions,
    Set<String>? originalLanguages,
    Set<String>? genres,
    Set<String>? years,
    String sortBy = '',
  }) {
    return SearchFilters(
      categories: categories ?? this.categories,
      regions: regions ?? this.regions,
      originalLanguages: originalLanguages ?? this.originalLanguages,
      genres: genres ?? this.genres,
      years: years ?? this.years,
      sortBy: sortBy.isEmpty ? this.sortBy : sortBy,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SearchFilters &&
          runtimeType == other.runtimeType &&
          sortBy == other.sortBy &&
          setEquals(categories, other.categories) &&
          setEquals(regions, other.regions) &&
          setEquals(originalLanguages, other.originalLanguages) &&
          setEquals(genres, other.genres) &&
          setEquals(years, other.years);

  static int _setHash(Set<String> s) {
    var h = 0;
    for (final item in s) {
      h ^= item.hashCode;
    }
    return h;
  }

  @override
  int get hashCode => Object.hash(
        sortBy,
        _setHash(categories),
        _setHash(regions),
        _setHash(originalLanguages),
        _setHash(genres),
        _setHash(years),
      );
}

/// Search state including filters
class SearchState {
  final String query;
  final List<ManifestItem> results;
  final bool isSearching;
  final SearchFilters filters;

  /// Category set via navbar navigation (should NOT appear as filter chip)
  final String? navCategory;

  const SearchState({
    this.query = '',
    this.results = const [],
    this.isSearching = false,
    this.filters = const SearchFilters(),
    this.navCategory,
  });

  SearchState copyWith({
    String? query,
    List<ManifestItem>? results,
    bool? isSearching,
    SearchFilters? filters,
    String? Function()? navCategoryOverride,
  }) {
    return SearchState(
      query: query ?? this.query,
      results: results ?? this.results,
      isSearching: isSearching ?? this.isSearching,
      filters: filters ?? this.filters,
      navCategory:
          navCategoryOverride != null ? navCategoryOverride() : navCategory,
    );
  }
}

class SearchNotifier extends StateNotifier<SearchState> {
  final Ref ref;
  Timer? _debounce;
  int _searchSeq = 0;
  List<ManifestItem> _unfilteredResults = const [];

  SearchNotifier(this.ref) : super(const SearchState());

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  List<ManifestItem> _applyCurrentFiltersSync(List<ManifestItem> rawResults) {
    if (!state.filters.hasActiveFilters && state.navCategory == null) {
      return rawResults;
    }
    return FilterUtils.getFilteredItems(
      allItems: rawResults,
      searchState: state.copyWith(results: rawResults),
      enforceCategory: state.navCategory,
    );
  }

  Future<List<ManifestItem>> _applyCurrentFiltersAsync(
    List<ManifestItem> rawResults,
  ) async {
    if (!state.filters.hasActiveFilters && state.navCategory == null) {
      return rawResults;
    }
    if (rawResults.length <= 80) {
      return _applyCurrentFiltersSync(rawResults);
    }
    final snapState = state.copyWith(results: rawResults);
    final navCat = state.navCategory;
    return Isolate.run(() => FilterUtils.getFilteredItems(
          allItems: rawResults,
          searchState: snapState,
          enforceCategory: navCat,
        ));
  }

  Future<void> _executeSearchInternal(
    String query,
    int seq, {
    required bool showLoadingIndicator,
  }) async {
    if (!mounted || seq != _searchSeq) return;

    if (showLoadingIndicator) {
      state = state.copyWith(isSearching: true);
    }

    try {
      final trimmed = query.trim();
      final localMap = ref.read(localManifestMapProvider);
      final liveResults = await MovieSiteScraperService.instance.searchBothSites(
        trimmed,
        localMap: localMap,
      );

      if (!mounted || seq != _searchSeq) return;

      if (liveResults.isNotEmpty) {
        _unfilteredResults = liveResults;
        final filtered = await _applyCurrentFiltersAsync(liveResults);
        if (!mounted || seq != _searchSeq) return;
        state = state.copyWith(
          results: filtered,
          isSearching: false,
        );
        return;
      }

      // Fallback: local index search offloaded to Isolate.run (never blocks UI on 20k items)
      final sortedItems = await ref.read(sortedManifestItemsProvider.future);
      if (!mounted || seq != _searchSeq) return;

      final matched = await Isolate.run(() {
        final q = trimmed.toLowerCase();
        final hits = sortedItems.where((item) {
          final titleMatch = item.title.toLowerCase().contains(q);
          final overviewMatch =
              item.overview?.toLowerCase().contains(q) ?? false;
          return titleMatch || overviewMatch;
        }).toList();

        final scores = <int, int>{
          for (final item in hits)
            item.id: MovieSiteScraperService.computeRelevanceScoreStatic(
              item.title,
              trimmed,
            ),
        };

        hits.sort((a, b) {
          final scoreA = scores[a.id] ?? 0;
          final scoreB = scores[b.id] ?? 0;
          if (scoreA != scoreB) return scoreB.compareTo(scoreA);
          return (b.releaseYear ?? 0).compareTo(a.releaseYear ?? 0);
        });
        return List<ManifestItem>.unmodifiable(hits);
      });

      if (!mounted || seq != _searchSeq) return;
      final filtered = await _applyCurrentFiltersAsync(matched);
      if (mounted && seq == _searchSeq) {
        _unfilteredResults = matched;
        state = state.copyWith(
          results: filtered,
          isSearching: false,
        );
      }
    } catch (_) {
      if (mounted && seq == _searchSeq) {
        state = state.copyWith(
          results: showLoadingIndicator ? const [] : state.results,
          isSearching: false,
        );
      }
    }
  }

  void search(String query, {bool immediate = false}) {
    _debounce?.cancel();
    final seq = ++_searchSeq;

    if (query.trim().isEmpty) {
      _unfilteredResults = const [];
      if (state.query.isNotEmpty ||
          state.results.isNotEmpty ||
          state.isSearching) {
        state = state.copyWith(
          query: '',
          results: const [],
          isSearching: false,
        );
      }
      return;
    }

    if (state.query != query) {
      state = state.copyWith(query: query);
    }

    if (immediate) {
      unawaited(_executeSearchInternal(
        query,
        seq,
        showLoadingIndicator: true,
      ));
    } else {
      _debounce = Timer(const Duration(milliseconds: 400), () {
        unawaited(_executeSearchInternal(
          query,
          seq,
          showLoadingIndicator: true,
        ));
      });
    }
  }

  /// Non-blocking refresh for pull-to-refresh on SearchScreen: awaits fresh
  /// results while keeping current search results visible (no shimmer flash).
  Future<void> refreshSearch() async {
    final q = state.query.trim();
    if (q.isEmpty) return;
    _debounce?.cancel();
    final seq = ++_searchSeq;
    await _executeSearchInternal(
      q,
      seq,
      showLoadingIndicator: state.results.isEmpty,
    );
  }

  void updateFilters(SearchFilters newFilters) {
    if (state.filters == newFilters) return;
    state = state.copyWith(filters: newFilters);

    if (state.query.trim().isNotEmpty) {
      if (_unfilteredResults.isNotEmpty) {
        state = state.copyWith(
          results: _applyCurrentFiltersSync(_unfilteredResults),
        );
      } else {
        search(state.query, immediate: true);
      }
    }
  }

  void setNavCategory(String? category) {
    if (category == null || category == 'Explore' || category == 'Search') {
      if (state.filters == const SearchFilters() && state.navCategory == null) {
        return;
      }
      state = state.copyWith(
        filters: const SearchFilters(),
        navCategoryOverride: () => null,
      );
    } else {
      const categoryMap = {
        'Search': 'Search',
        'Indian': 'Indian',
        'Dual Audio': 'Dual Audio',
        'Korean': 'Korean',
        'K-Drama': 'Korean',
        'Chinese': 'Chinese',
        'Anime': 'Anime',
        'Action': 'Action',
        'Sci-Fi': 'Sci-Fi',
        'Comedy': 'Comedy',
        'Thriller': 'Thriller',
        'Horror': 'Horror',
        'Romance': 'Romance',
        'Adventure': 'Adventure',
        'Crime': 'Crime',
        'Drama': 'Drama',
        'Mystery': 'Mystery',
        'Fantasy': 'Fantasy',
        'Animation': 'Animation',
        'Bollywood': 'Indian',
        'Hollywood': 'Hollywood',
        'Punjabi': 'Punjabi',
        'Pakistani': 'Pakistani',
      };
      final filterCat = categoryMap[category] ?? category;
      final nextFilters = SearchFilters(categories: {filterCat});
      if (state.filters == nextFilters && state.navCategory == filterCat) {
        return;
      }
      state = state.copyWith(
        filters: nextFilters,
        navCategoryOverride: () => filterCat,
      );
    }

    if (state.query.trim().isNotEmpty) {
      if (_unfilteredResults.isNotEmpty) {
        state = state.copyWith(
          results: _applyCurrentFiltersSync(_unfilteredResults),
        );
      } else if (category == 'Search') {
        search(state.query, immediate: true);
      }
    }
  }

  void clearFilters() {
    updateFilters(const SearchFilters());
  }

  void clear() {
    _debounce?.cancel();
    _searchSeq++;
    _unfilteredResults = const [];
    state = const SearchState();
  }

  void clearAll() {
    _debounce?.cancel();
    _searchSeq++;
    _unfilteredResults = const [];
    state = const SearchState(
      query: '',
      results: [],
      isSearching: false,
      filters: SearchFilters(),
    );
  }

  /// Updates query string only for screens that filter a local list (e.g. Watchlist)
  /// without firing remote Vegamovies/Rogmovies scraper requests.
  void setLocalQuery(String query) {
    _debounce?.cancel();
    _searchSeq++;
    if (state.query == query && !state.isSearching && state.results.isEmpty) {
      return;
    }
    state = state.copyWith(
      query: query,
      results: const [],
      isSearching: false,
    );
  }

  void searchInList(String query, List<ManifestItem> items) {
    _debounce?.cancel();
    final seq = ++_searchSeq;
    state = state.copyWith(query: query);

    if (query.trim().isEmpty) {
      _unfilteredResults = const [];
      state = state.copyWith(results: const [], isSearching: false);
      return;
    }

    _debounce = Timer(const Duration(milliseconds: 250), () async {
      if (!mounted || seq != _searchSeq) return;
      state = state.copyWith(isSearching: true);

      final q = query.trim().toLowerCase();
      final results = items.length > 100
          ? await Isolate.run(() => items
              .where((item) => item.title.toLowerCase().contains(q))
              .toList())
          : items
              .where((item) => item.title.toLowerCase().contains(q))
              .toList();
      if (!mounted || seq != _searchSeq) return;

      _unfilteredResults = results;
      final filtered = await _applyCurrentFiltersAsync(results);
      if (!mounted || seq != _searchSeq) return;

      state = state.copyWith(
        results: filtered,
        isSearching: false,
      );
    });
  }
}

final searchProvider =
    StateNotifierProvider.family<SearchNotifier, SearchState, String>(
        (ref, contextId) {
  return SearchNotifier(ref);
});

final searchExpandedProvider = StateProvider<bool>((ref) => false);
final searchFocusProvider = StateProvider<bool>((ref) => false);
final searchBarOpenProvider = StateProvider<bool>((ref) => false);
