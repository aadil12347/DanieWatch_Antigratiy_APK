import 'package:flutter_test/flutter_test.dart';
import 'package:daniewatch_app/domain/models/app_update_info.dart';
import 'package:daniewatch_app/domain/models/content_detail.dart';
import 'package:daniewatch_app/domain/models/manifest_item.dart';

void main() {
  group('ManifestItem synthetic ID & TMDB ID separation', () {
    test('syntheticIdFromKey is deterministic and >= 100_000_000', () {
      const key = 'https://vegamovies.example/download-dune-part-two-2024/';
      final id1 = ManifestItem.syntheticIdFromKey(key);
      final id2 = ManifestItem.syntheticIdFromKey(key);

      expect(id1, equals(id2));
      expect(id1, greaterThanOrEqualTo(ManifestItem.syntheticIdThreshold));
      expect(id1, lessThan(1000000000));
      expect(ManifestItem.isRealTmdbId(id1), isFalse);
    });

    test('7-digit TMDB IDs (1_000_000+) are recognized as real TMDB IDs', () {
      expect(ManifestItem.isRealTmdbId(693134), isTrue);
      expect(ManifestItem.isRealTmdbId(1284591), isTrue);
      expect(ManifestItem.isRealTmdbId(99999999), isTrue);
      expect(ManifestItem.isRealTmdbId(0), isFalse);
      expect(ManifestItem.isRealTmdbId(-5), isFalse);
      expect(ManifestItem.isRealTmdbId(100000000), isFalse);
    });

    test('fromJson maps non-numeric ULIDs to deterministic synthetic IDs', () {
      final item = ManifestItem.fromJson({
        'id': '0HHVROFDOD9M80V12IHZQ345F2',
        'title': 'Sample Scraped Movie',
        'media_type': 'movie',
        'vote_average': '7.8',
        'release_year': '2025',
      });

      expect(
        item.id,
        equals(ManifestItem.syntheticIdFromKey('0HHVROFDOD9M80V12IHZQ345F2')),
      );
      expect(ManifestItem.isRealTmdbId(item.id), isFalse);
      expect(item.voteAverage, closeTo(7.8, 0.001));
      expect(item.releaseYear, equals(2025));
    });

    test('fromArray safely deserializes compact manifest tuples', () {
      final item = ManifestItem.fromArray([
        1184918,
        'The Wild Robot',
        'movie',
        'en',
        ['US'],
        ['English', 'Hindi'],
        ['Animation', 'Science Fiction'],
        'tt29623480',
        '2024-09-12',
      ]);

      expect(item.id, equals(1184918));
      expect(ManifestItem.isRealTmdbId(item.id), isTrue);
      expect(item.title, equals('The Wild Robot'));
      expect(item.mediaType, equals('movie'));
      expect(item.originCountry, equals(['US']));
      expect(item.genreIds, containsAll([16, 878]));
      expect(item.releaseYear, equals(2024));
    });
  });

  group('ManifestItem post title cleaning & metadata parsing', () {
    test('cleanPostTitle strips Download prefix, audio parentheses, and brackets', () {
      const raw =
          'Download Severance (Season 2) {S02E08 Added} (Hindi-English) [480p / 720p / 1080p WEB-DL]';
      final parsed = ManifestItem.parsePostTitle(raw);

      expect(parsed.cleanTitle, equals('Severance'));
      expect(parsed.mediaType, equals('tv'));
    });

    test('parsePostTitle extracts release year and movie mediaType', () {
      const raw =
          'Download Oppenheimer (2023) Dual Audio (Hindi-English) 1080p IMAX BluRay [3.2GB]';
      final parsed = ManifestItem.parsePostTitle(raw);

      expect(parsed.cleanTitle, contains('Oppenheimer'));
      expect(parsed.year, equals(2023));
      expect(parsed.mediaType, equals('movie'));
    });
  });

  group('ContentDetail & AppUpdateInfo safety', () {
    test('ContentDetail.displayYear handles short or malformed releaseDate safely', () {
      final shortDate = ContentDetail(
        id: 1,
        title: 'Upcoming Title',
        mediaType: 'movie',
        releaseDate: 'TBA',
      );
      expect(shortDate.displayYear, equals('TBA'));

      final emptyDate = ContentDetail(
        id: 2,
        title: 'Unknown Date',
        mediaType: 'movie',
        releaseDate: '',
      );
      expect(emptyDate.displayYear, isEmpty);

      final validDate = ContentDetail(
        id: 3,
        title: 'Released Movie',
        mediaType: 'movie',
        releaseDate: '2025-11-20',
      );
      expect(validDate.displayYear, equals('2025'));
    });

    test('AppUpdateInfo resolves per-ABI URLs and falls back to arm64-v8a', () {
      final info = AppUpdateInfo.fromJson({
        'version': '1.4.0',
        'title': 'New Update',
        'description': 'Bug fixes',
        'download_urls': {
          'arm64-v8a': 'https://example.com/app-arm64-v8a.apk',
          'armeabi-v7a': 'https://example.com/app-armeabi-v7a.apk',
        },
        'file_size_mb': 24.5,
      });

      expect(
        info.getDownloadUrlForAbi('armeabi-v7a'),
        equals('https://example.com/app-armeabi-v7a.apk'),
      );
      expect(
        info.getDownloadUrlForAbi('x86_64'),
        equals('https://example.com/app-arm64-v8a.apk'),
      );
      expect(info.fileSizeMb, equals(24.5));
    });
  });
}
