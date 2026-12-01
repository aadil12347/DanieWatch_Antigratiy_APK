import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:daniewatch_app/domain/models/content_detail.dart';
import 'package:daniewatch_app/domain/models/manifest_item.dart';
import 'package:daniewatch_app/presentation/providers/detail_provider.dart';
import 'package:daniewatch_app/services/extraction/dynamic_urls.dart';
import 'package:daniewatch_app/services/extraction/extraction_utils.dart';
import 'package:daniewatch_app/services/extraction/series_vcloud_repository.dart';
import 'package:daniewatch_app/services/extraction/site_post_extractor.dart';

void main() {
  group('DynamicUrls live domains, migration & parked HTML guards', () {
    test('defaults use vegamovies.latino, rogmovies.beauty, and vcloud.my', () async {
      SharedPreferences.setMockInitialValues({
        'dynamic_urls_cache': jsonEncode({
          'vegamovies': 'https://vegamovies.gallery',
          'rogmovies': 'https://rogmovies.wtf',
          'vcloud': 'https://vcloud.lol',
        }),
        'dynamic_urls_schema_version': 1, // legacy schema triggers clean purge
      });

      final prefs = await SharedPreferences.getInstance();
      DynamicUrls().initFromPrefs(prefs);

      expect(DynamicUrls.vegaBase, 'https://vegamovies.latino');
      expect(DynamicUrls.rogBase, 'https://rogmovies.beauty');
      expect(DynamicUrls.getBase('vcloud'), 'https://vcloud.my');
    });

    test('identifies retired/parked domains and rewrites stale URLs cleanly', () {
      expect(DynamicUrls.isRetiredDomain('https://vegamovies.gallery'), isTrue);
      expect(DynamicUrls.isRetiredDomain('https://rogmovies.wtf'), isTrue);
      expect(DynamicUrls.isRetiredDomain('https://1vegamovies.shop'), isTrue);
      expect(DynamicUrls.isRetiredDomain('https://vcloud.lol'), isTrue);
      expect(DynamicUrls.isRetiredDomain('https://vegamovies.latino'), isFalse);
      expect(DynamicUrls.isRetiredDomain('https://rogmovies.beauty'), isFalse);

      expect(
        DynamicUrls.rewriteSiteUrl(
          'https://vegamovies.gallery/download-netflix-dark-season-1-hindi-dubbed/',
        ),
        'https://vegamovies.latino/download-netflix-dark-season-1-hindi-dubbed/',
      );
      expect(
        DynamicUrls.rewriteSiteUrl(
          'https://rogmovies.wtf/download-heart-beat-2026-season-2-3-hindi/',
        ),
        'https://rogmovies.beauty/download-heart-beat-2026-season-2-3-hindi/',
      );
      expect(
        DynamicUrls.rewriteSiteUrl('https://vcloud.lol/jmdfhn2mhk3v88v'),
        'https://vcloud.my/jmdfhn2mhk3v88v',
      );
    });

    test('detects HTTP-200 parked HTML vs live WordPress catalog HTML', () {
      const parkedHtml = '''
<!DOCTYPE html>
<!-- Vegamovies Orignal Website -->
<html><head><title>Vegamovies Official</title></head>
<body><h1>Official Bookmark Domain</h1></body></html>
''';
      expect(DynamicUrls.isParkedOrDeadHtml(parkedHtml), isTrue);

      const realCatalogHtml = '''
<!DOCTYPE html>
<html><head><link rel="stylesheet" href="/wp-content/themes/vega/style.css"></head>
<body><article class="poster-card"><a href="https://vegamovies.latino/post/">Dark</a></article></body></html>
''';
      expect(DynamicUrls.isParkedOrDeadHtml(realCatalogHtml), isFalse);
    });
  });

  group('SitePostExtractor post HTML & NexDrive episode parsing', () {
    test(
      'parses Vegamovies series buttons without misclassifying "All Episodes" or "No-Zip File" as batch ZIP',
      () {
        const html = '''
<html><body>
  <h1 class="entry-title">Download The Lord of the Rings: The Rings of Power (2026) Season 3 Dual Audio [Hindi-English] WEB-DL</h1>
  <div class="entry-content">
    <h3>Download Rings of Power (2026) Season 3 All Episodes</h3>
    <hr/>
    <h4 style="text-align: center;">• 720p 10Bit HEVC [450MB/E] •</h4>
    <p style="text-align: center;">
      <a href="https://nexdrive.beer/genxfm111111/"><button class="dwd-button">G-Direct [Instant]</button></a>
      <a href="https://nexdrive.beer/genxfm222222/"><button class="dwd-button">V-Cloud [Resumable]</button></a>
      <a href="https://nexdrive.beer/genxfm333333/"><button class="dwd-button">Batch/Zip [3.5GB]</button></a>
    </p>
    <h1 style="text-align: center;">• 2160p : (No-Zip File) •</h1>
    <p style="text-align: center;">
      <a href="https://nexdrive.beer/genxfm444444/"><button class="dwd-button">⚡ Episode Links</button></a>
    </p>
    <hr/>
    <p style="text-align: center;">
      <a href="https://vegamovies.gallery/download-rings-of-power-season-1/"><button>Watch / Download Season 1</button></a>
      <a href="https://vegamovies.latino/download-rings-of-power-season-2/"><button>Season 2</button></a>
    </p>
  </div>
</body></html>
''';

        final buttons = SitePostExtractor.parsePostButtonsFromHtml(
          html,
          postUrl: 'https://vegamovies.latino/download-rings-of-power-season-3/',
        );

        final nonBatch = buttons.where((b) => !b.isBatchZip).toList();
        final batch = buttons.where((b) => b.isBatchZip).toList();

        expect(nonBatch.length, 3);
        expect(batch.length, 1);
        expect(batch.first.href, 'https://nexdrive.beer/genxfm333333/');
        expect(nonBatch.every((b) => b.seasonNumber == 3), isTrue);

        final best720 =
            SitePostExtractor.instance.getBestEpisodeButton(buttons, 3);
        expect(best720, isNotNull);
        expect(best720!.href, 'https://nexdrive.beer/genxfm222222/');
        expect(best720.quality, '720p');

        final linkedSeasons = SitePostExtractor.parseLinkedSeasonPostsFromHtml(
          html,
          postUrl: 'https://vegamovies.latino/download-rings-of-power-season-3/',
        );
        expect(
          linkedSeasons[1],
          'https://vegamovies.latino/download-rings-of-power-season-1/',
        );
        expect(
          linkedSeasons[2],
          'https://vegamovies.latino/download-rings-of-power-season-2/',
        );
      },
    );

    test(
      'preserves all multi-block Rogmovies episode-range buttons per quality in getSeasonQualityButtonGroups',
      () {
        const rogHtml = '''
<html><body>
  <h1 class="entry-title">Download Heart Beat (2025-2026) Season 2 &amp; 3 Hindi Complete Series</h1>
  <div class="entry-content">
    <h3>Season 3 {Hindi-Tamil} [Episode 69 To 72 Added]</h3>
    <h4>Heart Beat S03 [Episode 69 To 72] 720p [950MB]</h4>
    <p><a class="maxbutton" href="https://nexdrive.beer/hb_s3_69_72/">Download Now</a></p>
    <h4>Heart Beat S03 [Episode 13 To 16] 720p [920MB]</h4>
    <p><a class="maxbutton" href="https://nexdrive.beer/hb_s3_13_16/">Download Now</a></p>
    <h4>Heart Beat S03 [Episode 01 To 12] 720p [2.4GB]</h4>
    <p><a class="maxbutton" href="https://nexdrive.beer/hb_s3_01_12/">Download Now</a></p>
    <hr/>
    <h3>Season 2 {Hindi-Tamil} Complete</h3>
    <h4>Season 2 Single Episode 720p [350MB/E]</h4>
    <p>
      <a class="maxbutton" href="https://nexdrive.beer/hb_s2_gdirect/">G-Direct [Instant]</a>
      <a class="maxbutton" href="https://nexdrive.beer/hb_s2_vcloud/">V-Cloud [Resumable]</a>
    </p>
  </div>
</body></html>
''';

        final buttons = SitePostExtractor.parsePostButtonsFromHtml(
          rogHtml,
          postUrl: 'https://rogmovies.beauty/download-heart-beat-season-2-3/',
        );

        final s3Groups =
            SitePostExtractor.instance.getSeasonQualityButtonGroups(buttons, 3);
        expect(s3Groups['720p'], isNotNull);
        expect(s3Groups['720p']!.length, 3);

        final s2Groups =
            SitePostExtractor.instance.getSeasonQualityButtonGroups(buttons, 2);
        expect(s2Groups['720p'], isNotNull);
        expect(s2Groups['720p']!.length, 1);
        expect(s2Groups['720p']!.first.href, 'https://nexdrive.beer/hb_s2_vcloud/');
      },
    );

    test(
      'parses per-episode & hyphenated range headings on NexDrive and prioritizes vcloud.my',
      () {
        const nexdriveHtml = '''
<html><body>
  <div class="entry-content">
    <h4>-:Episodes: 1:-</h4>
    <p>
      <a href="https://fastdl.beer/embed?download=ep1">G-Direct [Instant]</a>
      <a href="https://vcloud.my/ep1_vcloud_id">V-Cloud [Resumable]</a>
      <a href="https://one.vegadrive.app/s/ep1">DropGalaxy</a>
    </p>
    <h4>-:Episodes: 2:-</h4>
    <p>
      <a href="https://vcloud.lol/ep2_legacy_id">V-Cloud [Resumable]</a>
    </p>
    <h4>-:Episodes: 17 – 20:-</h4>
    <p>
      <a href="https://vcloud.my/ep17_20_vcloud">V-Cloud [Resumable]</a>
    </p>
  </div>
</body></html>
''';

        final episodes = SitePostExtractor.parseNextdriveEpisodesFromHtml(
          nexdriveHtml,
          nextdriveUrl: 'https://nexdrive.beer/genxfm_test_range/',
        );
        expect(episodes.length, 3);

        expect(episodes[0].title, 'Episode 1');
        expect(episodes[0].episodeNumber, 1);
        expect(episodes[0].vcloudUrl, 'https://vcloud.my/ep1_vcloud_id');
        expect(
          episodes[0].alternativeUrls,
          contains('https://fastdl.beer/embed?download=ep1'),
        );

        expect(episodes[1].title, 'Episode 2');
        expect(episodes[1].episodeNumber, 2);
        expect(episodes[1].vcloudUrl, 'https://vcloud.my/ep2_legacy_id');

        expect(episodes[2].title, 'Episode 17-20');
        expect(episodes[2].episodeNumber, isNull);
        expect(episodes[2].rangeStart, 17);
        expect(episodes[2].rangeEnd, 20);
        expect(episodes[2].canonicalEpisodeKey, 17);
        expect(episodes[2].vcloudUrl, 'https://vcloud.my/ep17_20_vcloud');
      },
    );

    test(
      'merges single-block Rogmovies NexDrive mirror links and ignores boilerplate Download Manager notes',
      () {
        const singleBlockHtml = '''
<html><head><title>Dhai Chaal S01 (Episode 1-4 Added) 720p WEB-DL</title></head>
<body>
  <div class="entry-content">
    <h1>Dhai Chaal S01 (Episode 1-4 Added) 720p WEB-DL</h1>
    <h4>Note : Use Download Manager For Smooth Downloading</h4>
    <p>
      <a href="https://fastdl.beer/embed?download=dc14">FastDL [Instant]</a>
      <a href="https://vcloud.my/3vz71q9dumrtlfw">V-Cloud [Resumable]</a>
      <a href="https://filebee.live/file/dc14">FileBee</a>
    </p>
    <h5>Keep Sharing &amp; Keep Supporting!</h5>
  </div>
</body></html>
''';

        final episodes = SitePostExtractor.parseNextdriveEpisodesFromHtml(
          singleBlockHtml,
          nextdriveUrl: 'https://nexdrive.beer/genxfm_single_block/',
        );
        expect(episodes.length, 1);
        expect(episodes.first.title, 'Episode 1-4');
        expect(episodes.first.rangeStart, 1);
        expect(episodes.first.rangeEnd, 4);
        expect(episodes.first.vcloudUrl, 'https://vcloud.my/3vz71q9dumrtlfw');
        expect(episodes.first.alternativeUrls.length, 2);
      },
    );

    test('applies inline JS host replacements in VCloud double-atob tokens', () {
      const rawDecodedUrl =
          'https://g2.technorozen.com/hubcloud.php?host=vcloud&id=abc123&token=xyz';
      final b64Once = base64Encode(utf8.encode(rawDecodedUrl));
      final b64Twice = base64Encode(utf8.encode(b64Once));
      final vcloudHtml = '''
<script>
  var url = atob(atob('$b64Twice'));
  url = url.replace('g2.technorozen.com', 'thewizitale.com');
  window.location.href = url;
</script>
''';

      final extracted = extractDoubleAtob(vcloudHtml);
      expect(
        extracted,
        'https://thewizitale.com/hubcloud.php?host=vcloud&id=abc123&token=xyz',
      );
    });
  });

  group('SeriesVcloudRepository range & domain-normalized caching', () {
    test('stores multiple episode ranges without colliding on Episode 1', () {
      final repo = SeriesVcloudRepository.instance;
      const stalePost = 'https://rogmovies.wtf/download-heart-beat-s3/';
      const livePost = 'https://rogmovies.beauty/download-heart-beat-s3/';

      repo.storeEpisodeLink(
        postKey: stalePost,
        seasonNumber: 3,
        episodeNumber: 1,
        rangeStart: 1,
        rangeEnd: 12,
        title: 'Episode 1-12',
        quality: '720p',
        vcloudUrl: 'https://vcloud.my/hb_1_12',
      );
      repo.storeEpisodeLink(
        postKey: livePost,
        seasonNumber: 3,
        episodeNumber: 13,
        rangeStart: 13,
        rangeEnd: 16,
        title: 'Episode 13-16',
        quality: '720p',
        vcloudUrl: 'https://vcloud.my/hb_13_16',
      );
      repo.storeEpisodeLink(
        postKey: livePost,
        seasonNumber: 3,
        episodeNumber: 69,
        rangeStart: 69,
        rangeEnd: 72,
        title: 'Episode 69-72',
        quality: '720p',
        vcloudUrl: 'https://vcloud.my/hb_69_72',
      );

      final s3Eps = repo.getEpisodesForSeason(livePost, 3);
      expect(s3Eps.length, 3);
      expect(
        repo.getEpisode(livePost, 3, 1)?.vcloudUrls['720p'],
        'https://vcloud.my/hb_1_12',
      );
      expect(
        repo.getEpisode(livePost, 3, 70)?.vcloudUrls['720p'],
        'https://vcloud.my/hb_69_72',
      );
    });
  });

  group('curatePlayableMoreLikeThis strict Vegamovies & Rogmovies filter', () {
    test(
      'returns ONLY verified playable Vegamovies/Rogmovies items and NEVER unplayable TMDB similar items',
      () {
        final tmdbSimilarList = <SimilarItem>[
          // 1. Playable match in local catalog (should boost & enrich poster!)
          SimilarItem(
            id: 66732,
            title: 'Stranger Things',
            posterPath: '/stranger_things.jpg',
            voteAverage: 8.6,
            mediaType: 'tv',
          ),
          // 2. Unplayable TMDB-only items (MUST NEVER appear in output!)
          SimilarItem(
            id: 999001,
            title: 'Unplayable Random TMDB Show 1',
            posterPath: '/unplayable1.jpg',
            voteAverage: 9.1,
            mediaType: 'tv',
          ),
          SimilarItem(
            id: 999002,
            title: 'Unplayable Random TMDB Show 2',
            posterPath: '/unplayable2.jpg',
            voteAverage: 8.9,
            mediaType: 'tv',
          ),
        ];

        final currentContent = ContentDetail(
          id: 70523,
          title: 'Dark',
          mediaType: 'tv',
          genreIds: const [18, 9648, 10765],
          genres: const ['Drama', 'Mystery', 'Sci-Fi & Fantasy'],
          language: 'Hindi-English',
          releaseYear: 2020,
          postUrl:
              'https://vegamovies.latino/download-netflix-dark-season-1-hindi-dubbed/',
          similarItems: tmdbSimilarList,
        );

        final syntheticRogId = ManifestItem.syntheticIdFromKey(
          'https://rogmovies.beauty/download-heart-beat-2026-season-2-3/',
        );

        final localCatalog = <ManifestItem>[
          // Current item itself (must be excluded)
          ManifestItem(
            id: 70523,
            mediaType: 'tv',
            title: 'Dark',
            posterUrl: null,
            postUrl:
                'https://vegamovies.gallery/download-netflix-dark-season-1-hindi-dubbed/',
          ),
          // ManifestItem.fromArray style item with null posterUrl (MUST NOT be dropped!)
          ManifestItem(
            id: 66732,
            mediaType: 'tv',
            title: 'Stranger Things',
            posterUrl: null, // lazy-resolved in UI via posterUrlProvider
            genreIds: const [18, 9648, 10765],
            genres: const ['Drama', 'Mystery', 'Sci-Fi & Fantasy'],
            releaseYear: 2022,
            postUrl:
                'https://vegamovies.gallery/download-stranger-things-season-4/',
          ),
          ManifestItem(
            id: 245927,
            mediaType: 'tv',
            title: 'Trinity',
            posterUrl: null,
            genreIds: const [18, 9648],
            genres: const ['Drama', 'Mystery'],
            releaseYear: 2026,
            postUrl:
                'https://vegamovies.latino/download-netflix-trinity-2026-season-1-hindi-dubbed-org/',
          ),
          // 3rd-party embed-only item (MUST be excluded)
          ManifestItem(
            id: 888777,
            mediaType: 'tv',
            title: 'Embed Only Show',
            is3rdPartyHosted: true,
            posterUrl: 'https://image.tmdb.org/t/p/w342/embed.jpg',
          ),
        ];

        final scrapedItems = <ManifestItem>[
          ManifestItem(
            id: syntheticRogId,
            mediaType: 'tv',
            title: 'Heart Beat',
            posterUrl: 'https://rogmovies.beauty/wp-content/uploads/hb.jpg',
            genreIds: const [18],
            genres: const ['Drama'],
            releaseYear: 2026,
            postUrl:
                'https://rogmovies.wtf/download-heart-beat-2026-season-2-3/',
          ),
        ];

        final curated = curatePlayableMoreLikeThis(
          routeTmdbId: 70523,
          routeMediaType: 'tv',
          detail: currentContent,
          localCatalogItems: localCatalog,
          scrapedItems: scrapedItems,
          tmdbSimilar: tmdbSimilarList,
          maxItems: 15,
        );

        final returnedIds = curated.map((e) => e.id).toSet();

        // Strictly contains ONLY the 3 playable Vegamovies/Rogmovies series
        expect(curated.length, 3);
        expect(returnedIds, containsAll(<int>[66732, 245927, syntheticRogId]));

        // NEVER contains current item, 3rd-party item, or unplayable TMDB items
        expect(returnedIds.contains(70523), isFalse);
        expect(returnedIds.contains(888777), isFalse);
        expect(returnedIds.contains(999001), isFalse);
        expect(returnedIds.contains(999002), isFalse);

        // TMDB similar match boosted Stranger Things to #1 AND enriched its poster + rewrote postUrl
        expect(curated.first.id, 66732);
        expect(
          curated.first.posterUrl,
          'https://image.tmdb.org/t/p/w342/stranger_things.jpg',
        );
        expect(
          curated.first.postUrl,
          'https://vegamovies.latino/download-stranger-things-season-4/',
        );

        // Rogmovies scraped item had its stale rogmovies.wtf postUrl rewritten to rogmovies.beauty
        final heartBeat = curated.firstWhere((i) => i.id == syntheticRogId);
        expect(
          heartBeat.postUrl,
          'https://rogmovies.beauty/download-heart-beat-2026-season-2-3/',
        );
      },
    );
  });
}
