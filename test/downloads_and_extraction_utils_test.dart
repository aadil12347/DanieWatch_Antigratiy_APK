import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:daniewatch_app/core/utils/error_sanitizer.dart';
import 'package:daniewatch_app/data/local/download_manager.dart';
import 'package:daniewatch_app/presentation/providers/download_modal_provider.dart';
import 'package:daniewatch_app/services/extraction/extraction_utils.dart';
import 'package:daniewatch_app/services/extraction/quality_tags.dart';
import 'package:daniewatch_app/services/extraction/site_post_extractor.dart';

void main() {
  group('DownloadItem & DownloadModalState', () {
    test('DownloadItem normalizes fileExtension dot and strips duplicate SxxExx tags', () {
      final ep = DownloadItem(
        id: 'tv_1396_1_2',
        url: 'https://cdn.example.com/master.m3u8',
        title: 'Breaking Bad S01E02',
        season: 1,
        episode: 2,
        fileExtension: 'mp4', // no leading dot
        tmdbId: 1396,
        mediaType: 'tv',
      );

      expect(ep.displayName, equals('S01 E02 Breaking Bad'));
      expect(ep.fileName, equals('Breaking Bad S01 E02.mp4'));
      expect(ep.isHls, isTrue);

      final roundTrip = DownloadItem.fromJson(ep.toJson());
      expect(roundTrip.id, equals(ep.id));
      expect(roundTrip.tmdbId, equals(1396));
      expect(roundTrip.mediaType, equals('tv'));
      expect(roundTrip.fileName, equals('Breaking Bad S01 E02.mp4'));
    });

    test('DownloadItem sanitizes filename suffixes and persists offline artwork metadata', () {
      expect(
        DownloadItem.sanitizeDisplayTitle('Lenin Pandiyan 480p DanieWatch'),
        equals('Lenin Pandiyan'),
      );
      expect(
        DownloadItem.sanitizeDisplayTitle('Dark Complete S01 1080p DanieWatch'),
        equals('Dark'),
      );

      final item = DownloadItem(
        id: 'movie_999',
        url: 'https://cdn.example.com/movie.mkv',
        title: 'Lenin Pandiyan 480p DanieWatch',
        season: 0,
        episode: 0,
        posterUrl: 'https://image.tmdb.org/t/p/w500/poster.jpg',
        localPosterPath: '/tmp/poster_movie_999.jpg',
        logoUrl: 'https://image.tmdb.org/t/p/w500/logo.png',
        localLogoPath: '/tmp/logo_movie_999.png',
        backdropUrl: 'https://image.tmdb.org/t/p/w1280/backdrop.jpg',
        description: 'A heartfelt drama.',
        genres: const ['Drama', 'Crime'],
        year: 2026,
        qualityLabel: '480p',
        tmdbId: 999,
        mediaType: 'movie',
      );

      expect(item.cleanTitle, equals('Lenin Pandiyan'));
      expect(item.displayName, equals('Lenin Pandiyan'));

      final roundTrip = DownloadItem.fromJson(item.toJson());
      expect(roundTrip.localPosterPath, equals('/tmp/poster_movie_999.jpg'));
      expect(roundTrip.logoUrl, equals('https://image.tmdb.org/t/p/w500/logo.png'));
      expect(roundTrip.localLogoPath, equals('/tmp/logo_movie_999.png'));
      expect(roundTrip.description, equals('A heartfelt drama.'));
      expect(roundTrip.genres, equals(['Drama', 'Crime']));
      expect(roundTrip.year, equals(2026));
    });

    test('DownloadModalState.copyWith(clearExtractingResolution: true) resets spinner lock', () {
      const initial = DownloadModalState(
        isOpen: true,
        extractingResolution: '1080p',
      );

      final preserved = initial.copyWith(isLoading: false);
      expect(preserved.extractingResolution, equals('1080p'));

      final cleared = initial.copyWith(clearExtractingResolution: true);
      expect(cleared.extractingResolution, isNull);
    });
  });

  group('Quality tags, SHA-256, HTML helpers, and ErrorSanitizer', () {
    test('getQualityTags matches BluRay REMUX before plain BluRay', () {
      const title =
          'Interstellar.2014.2160p.BluRay.REMUX.HEVC.10bit.TrueHD.Atmos.HDR10.Dual-Audio.52.4GB.mkv';
      final tags = getQualityTags(title);

      expect(tags, contains('BluRay REMUX 💾'));
      expect(tags, isNot(contains('BluRay 💿')));
      expect(tags, contains('HEVC ⚡'));
      expect(tags, contains('52.4GB 💾'));
    });

    test('sha256Hash matches NIST FIPS 180-4 test vectors', () {
      expect(
        sha256Hash(''),
        equals('e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'),
      );
      expect(
        sha256Hash('abc'),
        equals('ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'),
      );
    });

    test('extractDoubleAtob and extractAnchorTags handle nested quotes safely', () {
      const targetUrl = 'https://cdn.vcloud.example/dl/file.mkv?token=123';
      final encodedOnce = base64.encode(utf8.encode(targetUrl));
      final encodedTwice = base64.encode(utf8.encode(encodedOnce));

      final html = '''
        <script>var url = atob(atob("$encodedTwice"));</script>
        <a id="download" class="btn" href="https://dl.example.com/a|b">Download '1080p' | Fast</a>
      ''';

      expect(extractDoubleAtob(html), equals(targetUrl));
      final anchors = extractAnchorTags(html);
      expect(anchors.length, equals(1));
      expect(anchors.single.id, equals('download'));
      expect(anchors.single.href, equals('https://dl.example.com/a|b'));
      expect(anchors.single.innerHtml, contains('|'));
    });

    test('SitePostExtractor parses sizes and selects best non-batch episode button', () {
      expect(
        SitePostExtractor.parseExactSizeFromHtml('<td>Size</td><i id="size">412.5 MB</i>'),
        equals('412.5 MB'),
      );
      expect(
        SitePostExtractor.parseBytesFromSizeString('1.5 GB'),
        equals((1.5 * 1024 * 1024 * 1024).round()),
      );

      final buttons = [
        SitePostButton(
          text: 'Batch/Zip [4.2GB]',
          href: 'https://nextdrive.example/batch-s1',
          quality: '720p',
          seasonNumber: 1,
          isBatchZip: true,
        ),
        SitePostButton(
          text: 'V-Cloud [Resumable]',
          href: 'https://nextdrive.example/ep-s1-720p',
          quality: '720p',
          seasonNumber: 1,
          isBatchZip: false,
          isEpisodeList: true,
        ),
      ];

      final best = SitePostExtractor.instance.getBestEpisodeButton(buttons, 1);
      expect(best?.href, equals('https://nextdrive.example/ep-s1-720p'));
    });

    test('ErrorSanitizer maps technical errors to clean user-facing messages', () {
      expect(
        ErrorSanitizer.sanitize('SocketException: Failed host lookup'),
        contains('No internet connection'),
      );
      expect(
        ErrorSanitizer.sanitize('DioException: HandshakeException: CERTIFICATE_VERIFY_FAILED'),
        contains('Secure connection failed'),
      );
      expect(
        ErrorSanitizer.sanitize('HTTP status code: 429 Too Many Requests'),
        contains('Too many requests'),
      );
    });
  });
}
