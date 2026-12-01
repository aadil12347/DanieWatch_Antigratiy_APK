import 'package:flutter_test/flutter_test.dart';
import 'package:daniewatch_app/core/utils/search_utils.dart';
import 'package:daniewatch_app/domain/models/manifest_item.dart';
import 'package:daniewatch_app/presentation/providers/search_provider.dart';

void main() {
  group('SearchFilters value equality', () {
    test('equal sets in different insertion order have identical == and hashCode', () {
      final f1 = SearchFilters(
        categories: {'Movie', 'Action'},
        years: {'2024', '2025'},
        sortBy: 'Latest',
      );
      final f2 = SearchFilters(
        categories: {'Action', 'Movie'},
        years: {'2025', '2024'},
        sortBy: 'Latest',
      );

      expect(f1, equals(f2));
      expect(f1.hashCode, equals(f2.hashCode));
    });
  });

  group('FilterUtils.getFilteredItems', () {
    final items = <ManifestItem>[
      ManifestItem(
        id: 101,
        mediaType: 'tv',
        title: 'Frieren: Beyond Journey\'s End',
        originalLanguage: 'ja',
        originCountry: const ['JP'],
        genreIds: const [16, 10765],
        genres: const ['Animation', 'Sci-Fi & Fantasy'],
        voteAverage: 8.9,
        releaseDate: '2023-09-29',
      ),
      ManifestItem(
        id: 102,
        mediaType: 'tv',
        title: 'Alice in Borderland',
        originalLanguage: 'ja',
        originCountry: const ['JP'],
        genreIds: const [18, 9648],
        genres: const ['Drama', 'Mystery'],
        voteAverage: 8.0,
        releaseDate: '2020-12-10',
      ),
      ManifestItem(
        id: 103,
        mediaType: 'movie',
        title: 'Lost Vacation',
        originalLanguage: 'en',
        originCountry: const ['US'],
        genreIds: const [35],
        genres: const ['Comedy'],
        overview: 'An American tourist visits Seoul and Tokyo for a Korean wedding.',
        voteAverage: 6.4,
        rawTitle: 'Lost Vacation (2025) 1080p WEB-DL',
      ),
    ];

    test('Anime category matches Japanese Animation but excludes live-action Japanese TV', () {
      final filtered = FilterUtils.getFilteredItems(
        allItems: items,
        searchState: const SearchState(),
        enforceCategory: 'Anime',
      );

      expect(filtered.map((e) => e.id).toList(), equals([101]));
    });

    test('overview keywords do not pollute regional category matching', () {
      final korean = FilterUtils.getFilteredItems(
        allItems: items,
        searchState: const SearchState(),
        enforceCategory: 'Korean',
      );

      expect(korean, isEmpty);
    });

    test('applies sortBy to active search results and filters by displayYear fallback', () {
      final searchState = SearchState(
        query: 'a',
        results: items,
        filters: const SearchFilters(sortBy: 'Top Rated'),
      );

      final sortedSearch = FilterUtils.getFilteredItems(
        allItems: items,
        searchState: searchState,
      );
      expect(sortedSearch.map((e) => e.id).toList(), equals([101, 102, 103]));

      // Item 103 has releaseYear == null, but rawTitle contains (2025)
      final yearFiltered = FilterUtils.getFilteredItems(
        allItems: items,
        searchState: const SearchState(
          filters: SearchFilters(years: {'2025'}),
        ),
      );
      expect(yearFiltered.map((e) => e.id).toList(), equals([103]));
    });

    test('localSearchOnly filters passed list without reading remote results', () {
      final watchlistFiltered = FilterUtils.getFilteredItems(
        allItems: items,
        searchState: const SearchState(
          query: 'borderland',
          results: [], // Empty remote search results
        ),
        localSearchOnly: true,
      );

      expect(watchlistFiltered.map((e) => e.id).toList(), equals([102]));
    });
  });
}
