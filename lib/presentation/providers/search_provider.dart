import 'dart:async';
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
      navCategory: navCategoryOverride != null
          ? navCategoryOverride()
          : navCategory,
    );
  }
}

class SearchNotifier extends StateNotifier<SearchState> {
  final Ref ref;
  Timer? _debounce;
  int _searchSeq = 0;
  List<ManifestItem> _unfilteredResults = [];

  SearchNotifier(this.ref) : super(const SearchState());

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  List<ManifestItem> _applyCurrentFilters(List<ManifestItem> rawResults) {
    if (!state.filters.hasActiveFilters && state.navCategory == null) {
      return rawResults;
    }
    return FilterUtils.getFilteredItems(
      allItems: rawResults,
      searchState: state.copyWith(results: rawResults),
      enforceCategory: state.navCategory,
    );
  }

  void search(String query, {bool immediate = false}) {
    _debounce?.cancel();
    final seq = ++_searchSeq;

    // Instant clear for empty/whitespace query
    if (query.trim().isEmpty) {
      _unfilteredResults = [];
      state = state.copyWith(
        query: '',
        results: [],
        isSearching: false,
      );
      return;
    }

    state = state.copyWith(query: query);

    Future<void> executeSearch() async {
      if (!mounted || seq != _searchSeq) return;

      state = state.copyWith(isSearching: true);

      try {
        final localMap = ref.read(localManifestMapProvider);
        // Live search across both Vegamovies and Rogmovies sorted by query relevance
        final liveResults =
            await MovieSiteScraperService.instance.searchBothSites(
          query.trim(),
          localMap: localMap,
        );

        if (!mounted || seq != _searchSeq) return;

        if (liveResults.isNotEmpty) {
          _unfilteredResults = liveResults;
          state = state.copyWith(
            results: _applyCurrentFilters(liveResults),
            isSearching: false,
          );
          return;
        }

        // Fallback: local index search if live search had 0 hits or offline
        final sortedItems = await ref.read(sortedManifestItemsProvider.future);
        if (!mounted || seq != _searchSeq) return;

        final q = query.trim().toLowerCase();
        final matched = sortedItems.where((item) {
          final titleMatch = item.title.toLowerCase().contains(q);
          final overviewMatch =
              item.overview?.toLowerCase().contains(q) ?? false;
          return titleMatch || overviewMatch;
        }).toList();

        // Sort fallback matched items by query relevance as well
        matched.sort((a, b) {
          final scoreA = MovieSiteScraperService.instance
              .computeRelevanceScore(a.title, query);
          final scoreB = MovieSiteScraperService.instance
              .computeRelevanceScore(b.title, query);
          if (scoreA != scoreB) return scoreB.compareTo(scoreA);
          return (b.releaseYear ?? 0).compareTo(a.releaseYear ?? 0);
        });

        if (mounted && seq == _searchSeq) {
          _unfilteredResults = matched;
          state = state.copyWith(
            results: _applyCurrentFilters(matched),
            isSearching: false,
          );
        }
      } catch (e) {
        if (mounted && seq == _searchSeq) {
          state = state.copyWith(results: [], isSearching: false);
        }
      }
    }

    if (immediate) {
      executeSearch();
    } else {
      // Responsive 400ms debounce instead of sluggish 1500ms
      _debounce = Timer(const Duration(milliseconds: 400), executeSearch);
    }
  }

  void updateFilters(SearchFilters newFilters) {
    if (state.filters == newFilters) return;
    state = state.copyWith(filters: newFilters);

    if (state.query.trim().isNotEmpty) {
      if (_unfilteredResults.isNotEmpty) {
        state = state.copyWith(
          results: _applyCurrentFilters(_unfilteredResults),
        );
      } else {
        search(state.query, immediate: true);
      }
    }
  }

  void setNavCategory(String? category) {
    if (category == null || category == 'Explore' || category == 'Search') {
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
      state = state.copyWith(
        filters: SearchFilters(categories: {filterCat}),
        navCategoryOverride: () => filterCat,
      );
    }

    if (state.query.trim().isNotEmpty) {
      if (_unfilteredResults.isNotEmpty) {
        state = state.copyWith(
          results: _applyCurrentFilters(_unfilteredResults),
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
    _unfilteredResults = [];
    state = const SearchState();
  }

  void clearAll() {
    _debounce?.cancel();
    _searchSeq++;
    _unfilteredResults = [];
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
      _unfilteredResults = [];
      state = state.copyWith(results: [], isSearching: false);
      return;
    }

    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted || seq != _searchSeq) return;
      state = state.copyWith(isSearching: true);

      final q = query.trim().toLowerCase();
      final results =
          items.where((item) => item.title.toLowerCase().contains(q)).toList();
      _unfilteredResults = results;

      state = state.copyWith(
        results: _applyCurrentFilters(results),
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
