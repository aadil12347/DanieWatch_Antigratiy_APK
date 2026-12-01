import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html_parser;
import 'movie_site_scraper_service.dart';
import 'dynamic_urls.dart';
import '../vcloud_extractor.dart';

/// Represents a download or episode landing button extracted from a post page.
class SitePostButton {
  final String text;
  final String href;
  final String quality; // '480p', '720p', '1080p', '2160p'
  final int seasonNumber;
  final bool isBatchZip;
  final bool isEpisodeList;
  final String? sizeLabel;
  final String? episodeLabel;

  SitePostButton({
    required this.text,
    required this.href,
    required this.quality,
    required this.seasonNumber,
    required this.isBatchZip,
    this.isEpisodeList = false,
    this.sizeLabel,
    this.episodeLabel,
  });

  @override
  String toString() =>
      'SitePostButton(S$seasonNumber, $quality, isBatch=$isBatchZip, isEpList=$isEpisodeList, size=$sizeLabel, epLabel=$episodeLabel, text="$text", href="$href")';
}

/// Represents an episode extracted directly from the Nextdrive episode selector page.
class NextdriveEpisode {
  final String title;
  final String vcloudUrl;
  final List<String> alternativeUrls;
  final int index;
  final int? episodeNumber;
  final int? rangeStart;
  final int? rangeEnd;
  final bool isComplete;
  String? thumbnailUrl; // Set from TMDB still or poster fallback
  String? exactSize; // Cached exact file size e.g. "477.72 MB"
  VcloudStreamResult? preResolvedStream; // Pre-resolved direct stream result
  Map<String, String>? otherResolutions; // Map of quality -> vcloudUrl
  Map<String, String>? otherResolutionSizes; // Map of quality -> exactSize

  NextdriveEpisode({
    required this.title,
    required this.vcloudUrl,
    List<String>? alternativeUrls,
    required this.index,
    this.episodeNumber,
    this.rangeStart,
    this.rangeEnd,
    this.isComplete = false,
    this.thumbnailUrl,
    this.exactSize,
    this.preResolvedStream,
    this.otherResolutions,
    this.otherResolutionSizes,
  }) : alternativeUrls = alternativeUrls ?? [];

  /// Canonical numeric key for sorting and deduplicating single & range episodes.
  int get canonicalEpisodeKey => episodeNumber ?? rangeStart ?? index;

  NextdriveEpisode copyWith({
    String? title,
    String? vcloudUrl,
    List<String>? alternativeUrls,
    int? index,
    int? episodeNumber,
    int? rangeStart,
    int? rangeEnd,
    bool? isComplete,
    String? thumbnailUrl,
    String? exactSize,
    VcloudStreamResult? preResolvedStream,
    Map<String, String>? otherResolutions,
    Map<String, String>? otherResolutionSizes,
  }) {
    return NextdriveEpisode(
      title: title ?? this.title,
      vcloudUrl: vcloudUrl ?? this.vcloudUrl,
      alternativeUrls:
          alternativeUrls ?? List<String>.from(this.alternativeUrls),
      index: index ?? this.index,
      episodeNumber: episodeNumber ?? this.episodeNumber,
      rangeStart: rangeStart ?? this.rangeStart,
      rangeEnd: rangeEnd ?? this.rangeEnd,
      isComplete: isComplete ?? this.isComplete,
      thumbnailUrl: thumbnailUrl ?? this.thumbnailUrl,
      exactSize: exactSize ?? this.exactSize,
      preResolvedStream: preResolvedStream ?? this.preResolvedStream,
      otherResolutions: otherResolutions ??
          (this.otherResolutions != null
              ? Map<String, String>.from(this.otherResolutions!)
              : null),
      otherResolutionSizes: otherResolutionSizes ??
          (this.otherResolutionSizes != null
              ? Map<String, String>.from(this.otherResolutionSizes!)
              : null),
    );
  }

  @override
  String toString() =>
      'NextdriveEpisode(index: $index, title: "$title", epNum: $episodeNumber, range: $rangeStart-$rangeEnd, isComplete: $isComplete, url: "$vcloudUrl", size: $exactSize, preResolved: ${preResolvedStream != null})';
}

/// Resolved stream URLs from VCloud.
class VcloudStreamResult {
  final String? fslv2Url;
  final String? fslUrl;
  final String? tenGbpsUrl;
  final String? pixeldrainUrl;
  final String? fastDlUrl;
  final String? fileSize;

  VcloudStreamResult({
    this.fslv2Url,
    this.fslUrl,
    this.tenGbpsUrl,
    this.pixeldrainUrl,
    this.fastDlUrl,
    this.fileSize,
  });

  /// Online playback policy:
  /// Strictly FSLv2 > FSL > FastDL (GoogleUserContent) > Pixeldrain direct API.
  /// NO 10Gbps link for online play.
  String? get onlineStreamUrl {
    if (fslv2Url != null && fslv2Url!.isNotEmpty) return fslv2Url;
    if (fslUrl != null && fslUrl!.isNotEmpty) return fslUrl;
    if (fastDlUrl != null &&
        fastDlUrl!.isNotEmpty &&
        (fastDlUrl!.contains('googleusercontent.com') ||
            fastDlUrl!.contains('fsl') ||
            fastDlUrl!.contains('r2.') ||
            fastDlUrl!.contains('.mp4') ||
            fastDlUrl!.contains('.mkv'))) {
      return fastDlUrl;
    }
    if (pixeldrainUrl != null &&
        pixeldrainUrl!.isNotEmpty &&
        !pixeldrainUrl!.endsWith('/negn6f')) {
      if (pixeldrainUrl!.contains('/u/')) {
        final id = pixeldrainUrl!.split('/u/').last.split('?').first.trim();
        if (id == 'negn6f') return null;
        return 'https://pixeldrain.com/api/file/$id';
      }
      return pixeldrainUrl;
    }
    return null;
  }

  bool get canStreamOnline => onlineStreamUrl != null;

  /// Download fallback:
  /// FSLv2 > FSL > FastDL > Pixeldrain > 10Gbps
  String? get bestDownloadUrl =>
      fslv2Url ??
      fslUrl ??
      fastDlUrl ??
      (pixeldrainUrl != null && !pixeldrainUrl!.endsWith('/negn6f')
          ? pixeldrainUrl
          : null) ??
      tenGbpsUrl;

  @override
  String toString() =>
      'VcloudStreamResult(FSLv2: $fslv2Url, FSL: $fslUrl, FastDL: $fastDlUrl, 10Gbps: $tenGbpsUrl, PXL: $pixeldrainUrl, Size: $fileSize)';
}

/// Unified extractor for Vegamovies & Rogmovies detail posts, Nextdrive episode pages,
/// and V-Cloud stream/download link resolution.
class SitePostExtractor {
  static final SitePostExtractor instance = SitePostExtractor._internal();
  SitePostExtractor._internal();

  static const Map<String, String> _headers = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/133.0.0.0 Safari/537.36',
    'Accept':
        'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
    'Accept-Language': 'en-US,en;q=0.9',
  };

  static const List<String> _landingDomainKeywords = [
    'nexdrive',
    'nextdrive',
    'mdrive',
    'vgmlink',
    'unilinks',
    'fxlinks',
    'gdflix',
    'gdlink',
    'fastdl',
    'filebee',
    'vegadrive',
    'hubcloud',
    'vcloud',
    'v-cloud',
    'pixeldrain',
    'driveleech',
    'driveseed',
  ];

  static const List<String> _intermediaryKeywords = [
    'nexdrive',
    'nextdrive',
    'mdrive',
    'vgmlink',
    'unilinks',
    'fxlinks',
    'gdflix',
    'gdlink',
    'fastdl',
    'filebee',
    'vegadrive',
  ];

  /// Cache of exact file sizes parsed from VCloud pages (vcloudUrl -> "394.05 MB")
  final Map<String, String> _vcloudSizeCache = {};

  /// Cache of linked companion season post URLs discovered inside post HTML
  /// (postUrl -> {seasonNumber: linkedPostUrl}).
  final Map<String, Map<int, String>> _linkedSeasonPostsCache = {};

  static bool isIntermediaryWrapperUrl(String url) {
    final l = url.toLowerCase();
    if (l.contains('vcloud') || l.contains('v-cloud') || l.contains('hubcloud')) {
      return false;
    }
    return _intermediaryKeywords.any((d) => l.contains(d));
  }

  /// Applies inline JS string replacements like `url = url.replace('a', 'b')` to a decoded URL.
  static String applyJsUrlReplacements(String decodedUrl, String html) {
    var out = decodedUrl;
    final replaceRegex = RegExp(
      r"""url\s*=\s*url\.replace\(\s*['"]([^'"]+)['"]\s*,\s*['"]([^'"]+)['"]\s*\)""",
    );
    for (final rep in replaceRegex.allMatches(html)) {
      final fromStr = rep.group(1);
      final toStr = rep.group(2);
      if (fromStr != null && toStr != null && fromStr.isNotEmpty) {
        out = out.replaceAll(fromStr, toStr);
      }
    }
    return out;
  }

  /// Parses the exact file size string from VCloud/HubCloud page HTML
  static String? parseExactSizeFromHtml(String html) {
    if (html.isEmpty) return null;
    final idMatch = RegExp(r'''id=["\']size["\'][^>]*>([^<]+)<''',
            caseSensitive: false)
        .firstMatch(html);
    if (idMatch != null) {
      final s = idMatch.group(1)?.trim();
      if (s != null &&
          s.isNotEmpty &&
          s.toUpperCase() != 'NAN' &&
          !s.startsWith('{')) {
        return s;
      }
    }

    final sizeMatch = RegExp(
      r'''Size\s*(?:<[^>]+>|\s|:)*\s*([0-9]+(?:\.[0-9]+)?\s*(?:GB|MB|KB|GiB|MiB|KiB|Bytes|B))\b''',
      caseSensitive: false,
    ).firstMatch(html);
    if (sizeMatch != null) {
      final s = sizeMatch.group(1)?.trim();
      if (s != null && s.isNotEmpty && s.toUpperCase() != 'NAN') {
        return s;
      }
    }

    final fsMatch = RegExp(
      r'''(?:File\s*Size|FileSize)\s*[:\-]?\s*([0-9]+(?:\.[0-9]+)?\s*(?:GB|MB|KB|GiB|MiB|KiB))\b''',
      caseSensitive: false,
    ).firstMatch(html);
    if (fsMatch != null) {
      final s = fsMatch.group(1)?.trim();
      if (s != null && s.isNotEmpty) {
        return s;
      }
    }
    return null;
  }

  /// Parses exact bytes integer from a size string like "394.05 MB" or "1.45 GB"
  static int? parseBytesFromSizeString(String? sizeStr) {
    if (sizeStr == null || sizeStr.isEmpty) return null;
    final match = RegExp(r'([0-9]+(?:\.[0-9]+)?)\s*(GB|MB|KB|Bytes|B)',
            caseSensitive: false)
        .firstMatch(sizeStr);
    if (match == null) return null;
    final val = double.tryParse(match.group(1)!);
    if (val == null) return null;
    final unit = match.group(2)!.toUpperCase();
    if (unit.contains('GB')) {
      return (val * 1024 * 1024 * 1024).round();
    } else if (unit.contains('MB')) {
      return (val * 1024 * 1024).round();
    } else if (unit.contains('KB')) {
      return (val * 1024).round();
    } else {
      return val.round();
    }
  }

  /// Fast, code-only stream fetcher with early socket termination.
  Future<String> fastFetchStream(
    String url, {
    String? referer,
    bool Function(String text)? stopCondition,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final uri = Uri.parse(DynamicUrls.rewriteSiteUrl(url));
      final req = await client.getUrl(uri).timeout(timeout);
      req.headers.set(HttpHeaders.userAgentHeader,
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/133.0.0.0 Safari/537.36');
      req.headers.set(HttpHeaders.acceptHeader,
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8');
      if (referer != null && referer.isNotEmpty) {
        req.headers.set(HttpHeaders.refererHeader, referer);
      } else {
        req.headers.set(
            HttpHeaders.refererHeader, '${uri.scheme}://${uri.host}/');
      }

      final resp = await req.close().timeout(timeout);
      final buffer = StringBuffer();

      await for (final chunk in resp.transform(utf8.decoder)) {
        buffer.write(chunk);
        if (stopCondition != null && stopCondition(buffer.toString())) {
          resp.detachSocket().then((s) => s.destroy()).catchError((_) {});
          break;
        }
      }

      return buffer.toString();
    } catch (e) {
      debugPrint('[SitePostExtractor] fastFetchStream error for $url: $e');
      return '';
    } finally {
      client.close();
    }
  }

  /// Extracts the exact file size from a VCloud page or landing URL.
  Future<String?> extractExactFileSizeFromVcloud(String vcloudUrl) async {
    if (vcloudUrl.isEmpty) return null;
    if (_vcloudSizeCache.containsKey(vcloudUrl)) {
      return _vcloudSizeCache[vcloudUrl];
    }

    try {
      String targetUrl = vcloudUrl;
      if (isIntermediaryWrapperUrl(targetUrl)) {
        final resolved = await extractVcloudFromLandingPublic(targetUrl);
        if (resolved != null && resolved.isNotEmpty) {
          targetUrl = resolved;
        }
      }

      final html = await fetchHtml(targetUrl);
      String? size = parseExactSizeFromHtml(html);

      if (size == null) {
        String? tokenUrl;
        final doubleAtobMatch = RegExp(
                r'atob\(\s*atob\(\s*[\x22\x27]([^\x22\x27]+)[\x22\x27]\s*\)\s*\)')
            .firstMatch(html);
        if (doubleAtobMatch != null) {
          try {
            final s1 = utf8.decode(base64.decode(doubleAtobMatch.group(1)!),
                allowMalformed: true);
            final rawDecoded = utf8.decode(base64.decode(s1.trim()),
                allowMalformed: true);
            tokenUrl = applyJsUrlReplacements(rawDecoded, html);
          } catch (_) {}
        }
        if (tokenUrl == null) {
          final varUrlMatch = RegExp(
                  r'''(?:location\.href|window\.location|var\s+url)\s*=\s*['"]([^'"]+)['"]''',
                  caseSensitive: false)
              .firstMatch(html);
          if (varUrlMatch != null) {
            tokenUrl = applyJsUrlReplacements(varUrlMatch.group(1)!, html);
          }
        }
        if (tokenUrl != null) {
          if (!tokenUrl.startsWith('http')) {
            final p = Uri.parse(targetUrl);
            tokenUrl =
                '${p.scheme}://${p.host}${tokenUrl.startsWith('/') ? '' : '/'}$tokenUrl';
          }
          final dlHtml = await fetchHtml(tokenUrl, referer: targetUrl);
          size = parseExactSizeFromHtml(dlHtml);
        }
      }

      if (size != null && size.isNotEmpty) {
        _vcloudSizeCache[vcloudUrl] = size;
        return size;
      }
    } catch (e) {
      debugPrint('[SitePostExtractor] Error extracting file size from vcloud: $e');
    }
    return null;
  }

  /// Fetch HTML with appropriate Referer, prioritizing active verified live domains
  /// first and rejecting HTTP-200 parked/dead domain landing pages.
  Future<String> fetchHtml(String url, {String? referer}) async {
    final normalizedInput = DynamicUrls.rewriteSiteUrl(url);
    final uri = Uri.parse(normalizedInput);
    final lowerHost = uri.host.toLowerCase();

    final urlsToTry = <String>[];
    void addCandidate(String candidate) {
      if (candidate.isNotEmpty && !urlsToTry.contains(candidate)) {
        urlsToTry.add(candidate);
      }
    }

    if (lowerHost.contains('vegamovies.') || lowerHost.contains('1vegamovies.')) {
      final activeVegaHost = Uri.tryParse(DynamicUrls.vegaBase)?.host;
      final vegaMirrors = <String>[
        if (activeVegaHost != null && activeVegaHost.isNotEmpty) activeVegaHost,
        'vegamovies.latino',
        'vegamovies.lease',
        if (!DynamicUrls.isRetiredDomain(uri.host)) uri.host,
      ];
      for (final mirror in vegaMirrors) {
        addCandidate(uri.replace(host: mirror).toString());
      }
    } else if (lowerHost.contains('rogmovies.')) {
      final activeRogHost = Uri.tryParse(DynamicUrls.rogBase)?.host;
      final rogMirrors = <String>[
        if (activeRogHost != null && activeRogHost.isNotEmpty) activeRogHost,
        'rogmovies.beauty',
        'rogmovies.cyou',
        if (!DynamicUrls.isRetiredDomain(uri.host)) uri.host,
      ];
      for (final mirror in rogMirrors) {
        addCandidate(uri.replace(host: mirror).toString());
      }
    } else if (lowerHost == 'vcloud.lol' ||
        lowerHost == 'vcloud.fit' ||
        lowerHost == 'vcloud.beer' ||
        lowerHost == 'vcloud.my') {
      final activeVcloudHost = Uri.tryParse(DynamicUrls.getBase('vcloud'))?.host;
      final vcloudMirrors = <String>[
        if (activeVcloudHost != null && activeVcloudHost.isNotEmpty)
          activeVcloudHost,
        'vcloud.my',
        'vcloud.beer',
        if (lowerHost != 'vcloud.lol') uri.host,
      ];
      for (final mirror in vcloudMirrors) {
        addCandidate(uri.replace(host: mirror).toString());
      }
    } else {
      addCandidate(normalizedInput);
    }

    Object? lastError;
    for (final tryUrl in urlsToTry) {
      try {
        final tryUri = Uri.parse(tryUrl);
        final tryRef = referer ?? '${tryUri.scheme}://${tryUri.host}/';
        final res = await http.get(tryUri, headers: {
          ..._headers,
          'Referer': tryRef,
        }).timeout(const Duration(seconds: 12));
        if (res.statusCode == 200 &&
            res.body.isNotEmpty &&
            !DynamicUrls.isParkedOrDeadHtml(res.body)) {
          return res.body;
        }
      } catch (e) {
        lastError = e;
      }
    }
    throw lastError ?? Exception('Failed to fetch $url');
  }

  /// Checks whether a title/slug covers a target season (either exact season or season range).
  static bool titleCoversSeason(String text, int targetSeason) {
    final lower = text.toLowerCase();
    // Range e.g. "Season 1 - 4", "Season 1 to 3", "Season 2 & 3", "S01-S04", "S01-04"
    final rangeRegex = RegExp(
      r'(?:season|s)\s*0*(\d+)\s*(?:[-–—]|to|&|and)\s*(?:season|s)?\s*0*(\d+)',
      caseSensitive: false,
    );
    for (final m in rangeRegex.allMatches(lower)) {
      final start = int.tryParse(m.group(1) ?? '');
      final end = int.tryParse(m.group(2) ?? '');
      if (start != null &&
          end != null &&
          targetSeason >= start &&
          targetSeason <= end) {
        return true;
      }
    }

    // Exact season e.g. "Season 2", "S02", "S2"
    final exactRegex = RegExp(
      '(?:season\\s*0*$targetSeason\\b|\\bs0*$targetSeason(?:\\b|e\\d))',
      caseSensitive: false,
    );
    return exactRegex.hasMatch(lower);
  }

  static bool _titleHasOnlyOtherSeason(String text, int targetSeason) {
    if (titleCoversSeason(text, targetSeason)) return false;
    final anySeason = RegExp(
      r'(?:season\s*0*(\d+)\b|\bs0*(\d+)(?:\b|e\d))',
      caseSensitive: false,
    ).allMatches(text);
    if (anySeason.isEmpty) return false;
    for (final m in anySeason) {
      final s = int.tryParse(m.group(1) ?? m.group(2) ?? '');
      if (s != null && s > 0 && s < 100 && s != targetSeason) {
        return true;
      }
    }
    return false;
  }

  /// Scores candidate titles/slugs against a query for intelligent disambiguation.
  /// Prevents false matches like "Vikings: Valhalla" when searching for "Vikings",
  /// and prioritizes matching season / mediaType when requested.
  static int scoreCandidate({
    required String cleanQuery,
    required String candidateTitle,
    required String permalink,
    int? year,
    int? season,
    String? mediaType,
  }) {
    final lowQuery = cleanQuery.toLowerCase().trim();
    final lowTitle = candidateTitle.toLowerCase();
    final lowSlug = Uri.decodeFull(permalink).toLowerCase();

    int score = 0;

    final slugQuery = lowQuery.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
    if (lowTitle.contains(lowQuery) ||
        (slugQuery.isNotEmpty && lowSlug.contains(slugQuery))) {
      score += 40;
      // Bonus if clean title starts directly with query after "download "
      final stripped =
          lowTitle.replaceFirst(RegExp(r'^download\s+'), '').trim();
      if (stripped.startsWith('$lowQuery ') ||
          stripped.startsWith('$lowQuery(') ||
          stripped == lowQuery) {
        score += 20;
      }
    } else {
      final words =
          lowQuery.split(RegExp(r'\s+')).where((w) => w.length > 2).toList();
      int matchedWords = 0;
      for (final w in words) {
        if (lowTitle.contains(w) || lowSlug.contains(w)) matchedWords++;
      }
      if (matchedWords == words.length && words.isNotEmpty) {
        score += 30;
      } else {
        score += matchedWords * 10;
      }
    }

    // Penalize spin-offs if query doesn't mention them
    const spinOffKeywords = [
      'valhalla',
      'blood origin',
      'better call saul',
      'house of the dragon',
      'the last watch',
      'el camino',
      'in conversation',
      'the challenge',
      'recap',
      'bonus',
      'special',
    ];
    for (final kw in spinOffKeywords) {
      if (!lowQuery.contains(kw) &&
          (lowTitle.contains(kw) || lowSlug.contains(kw))) {
        score -= 60;
      }
    }

    final isTvTarget = mediaType == 'tv' || mediaType == 'series' || season != null;
    if (isTvTarget) {
      if (lowTitle.contains('full movie') || lowSlug.contains('full-movie')) {
        score -= 65;
      }
      if (lowTitle.contains('series') ||
          lowTitle.contains('season') ||
          lowSlug.contains('season') ||
          lowSlug.contains('series')) {
        score += 20;
      }
    } else if (mediaType == 'movie') {
      if (lowTitle.contains('season') && !lowTitle.contains('movie')) {
        score -= 40;
      }
    }

    if (season != null) {
      final combined = '$lowTitle $lowSlug';
      if (titleCoversSeason(combined, season)) {
        score += 45;
      } else if (_titleHasOnlyOtherSeason(combined, season)) {
        score -= 55;
      }
    } else {
      // Bonus for complete series / multi-season indicators
      if (lowTitle.contains('complete') ||
          lowTitle.contains('season 1 -') ||
          lowTitle.contains('season 1 –') ||
          lowTitle.contains('all seasons') ||
          lowTitle.contains('series')) {
        score += 25;
      }
    }

    if (year != null &&
        (lowTitle.contains(year.toString()) ||
            lowSlug.contains(year.toString()))) {
      score += 15;
    }

    return score;
  }

  /// Find the site post URL for a title or TMDB ID (optionally targeting a specific season).
  Future<String?> findPostUrl({
    required String title,
    int? tmdbId,
    int? year,
    String? imdbId,
    int? season,
    String? mediaType,
    bool ignoreCachedTmdb = false,
    Set<String>? excludeUrls,
  }) async {
    // 1. Check in-memory post URL map from MovieSiteScraperService (unless searching for another season)
    if (!ignoreCachedTmdb && season == null && tmdbId != null) {
      final cached = MovieSiteScraperService.instance.getPostUrl(tmdbId);
      if (cached != null &&
          cached.isNotEmpty &&
          (excludeUrls == null || !excludeUrls.contains(cached))) {
        return DynamicUrls.rewriteSiteUrl(cached);
      }
    }

    // 2. Clean query (strip quality/platform noise so titles like "Final Table Amazon Prime" match cleanly)
    var cleanQuery = title
        .replaceAll(RegExp(r'\(.*?\)|\[.*?\]|\{.*?\}'), ' ')
        .replaceAll(
          RegExp(
            r'\b(?:Amazon\s+Prime|Prime\s*Video|NetFlix|JioHotstar|K-Drama\s+Series|K-Drama|Korean\s+with\s+E(?:-Substitle)?|Season\s*\d+)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll('|', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleanQuery.isEmpty) {
      cleanQuery = title.trim();
    }

    final queries = <String>[
      if (season != null) '$cleanQuery Season $season',
      cleanQuery,
    ];

    final vegaBase = await DynamicUrls()
        .getLatestBaseUrl('vegamovies', fallback: DynamicUrls.vegaBase);
    final rogBase = await DynamicUrls()
        .getLatestBaseUrl('rogmovies', fallback: DynamicUrls.rogBase);

    String? bestUrl;
    int highestScore = -999;

    void evaluateHit({
      required String fullUrl,
      required String candidateTitle,
      String? candidateImdb,
    }) {
      final normalized = DynamicUrls.rewriteSiteUrl(fullUrl);
      if (excludeUrls != null && excludeUrls.contains(normalized)) return;
      if (normalized.contains('/category/') ||
          normalized.contains('/tag/') ||
          normalized.contains('/page/')) {
        return;
      }

      var s = scoreCandidate(
        cleanQuery: cleanQuery,
        candidateTitle: candidateTitle,
        permalink: normalized,
        year: year,
        season: season,
        mediaType: mediaType,
      );

      if (imdbId != null &&
          imdbId.isNotEmpty &&
          candidateImdb != null &&
          candidateImdb.toLowerCase() == imdbId.toLowerCase()) {
        s += 50;
      }

      if (s > highestScore) {
        highestScore = s;
        bestUrl = normalized;
      }
    }

    // 3. Search TypeSense across both Vegamovies and Rogmovies
    for (final q in queries) {
      try {
        final tsFutures = [
          http
              .get(
                Uri.parse(
                    '$vegaBase/ts-search.php?q=${Uri.encodeComponent(q)}&page=1'),
                headers: _headers,
              )
              .timeout(const Duration(seconds: 10))
              .catchError((_) => http.Response('', 500)),
          http
              .get(
                Uri.parse(
                    '$rogBase/ts-search.php?q=${Uri.encodeComponent(q)}&page=1'),
                headers: _headers,
              )
              .timeout(const Duration(seconds: 10))
              .catchError((_) => http.Response('', 500)),
        ];
        final responses = await Future.wait(tsFutures);
        final bases = [vegaBase, rogBase];

        for (int idx = 0; idx < responses.length; idx++) {
          final res = responses[idx];
          if (res.statusCode != 200 || res.body.isEmpty) continue;
          try {
            final data = jsonDecode(res.body) as Map<String, dynamic>;
            final hits = data['hits'] as List? ?? const [];
            for (final hit in hits) {
              final doc = (hit as Map?)?['document'] as Map<String, dynamic>?;
              if (doc == null) continue;
              final permalink = doc['permalink']?.toString() ?? '';
              final postTitle = doc['post_title']?.toString() ?? '';
              final docImdb = doc['imdb_id']?.toString();
              if (permalink.isEmpty) continue;
              final fullUrl = permalink.startsWith('http')
                  ? permalink
                  : '${bases[idx]}$permalink';
              evaluateHit(
                fullUrl: fullUrl,
                candidateTitle: postTitle,
                candidateImdb: docImdb,
              );
            }
          } catch (_) {}
        }
      } catch (e) {
        debugPrint('[SitePostExtractor] TypeSense search error ($q): $e');
      }

      // If we already found a strong season/title match, no need to run broader queries
      if (bestUrl != null && highestScore >= 65) {
        break;
      }
    }

    if (bestUrl != null && highestScore >= 10) {
      debugPrint(
          '[SitePostExtractor] Found post via TypeSense ($highestScore pts): $bestUrl');
      if (tmdbId != null && season == null && !ignoreCachedTmdb) {
        MovieSiteScraperService.instance.setPostUrl(tmdbId, bestUrl!);
      }
      return bestUrl;
    }

    // 4. Fallback: HTML ?s= search on Vegamovies & Rogmovies
    for (final searchBase in [vegaBase, rogBase]) {
      try {
        final searchQ = season != null ? '$cleanQuery Season $season' : cleanQuery;
        final html = await fetchHtml(
          '$searchBase/?s=${Uri.encodeComponent(searchQ)}',
        );
        final doc = html_parser.parse(html);
        final anchors = doc.querySelectorAll(
          'article a[href], .poster-card a[href], .entry-title a[href], h2 a[href]',
        );
        for (final a in anchors) {
          final href = a.attributes['href'] ?? '';
          final imgAlt = a.querySelector('img')?.attributes['alt'] ?? '';
          final text = a.text.trim().isNotEmpty ? a.text.trim() : imgAlt.trim();
          if (href.isNotEmpty &&
              (href.contains('/download-') ||
                  href.contains('vegamovies.') ||
                  href.contains('rogmovies.'))) {
            final resolved = href.startsWith('http') ? href : '$searchBase$href';
            evaluateHit(fullUrl: resolved, candidateTitle: text);
          }
        }
      } catch (e) {
        debugPrint('[SitePostExtractor] HTML search fallback error: $e');
      }
    }

    if (bestUrl != null && highestScore >= 0) {
      debugPrint(
          '[SitePostExtractor] Found post via HTML search ($highestScore pts): $bestUrl');
      if (tmdbId != null && season == null && !ignoreCachedTmdb) {
        MovieSiteScraperService.instance.setPostUrl(tmdbId, bestUrl!);
      }
      return bestUrl;
    }
    return null;
  }

  /// Extracts linked companion season post URLs inside a post's HTML
  /// (e.g., Rings of Power Season 3 linking to Season 1 and Season 2 posts).
  static Map<int, String> parseLinkedSeasonPostsFromHtml(
    String html, {
    required String postUrl,
  }) {
    final linked = <int, String>{};
    if (html.isEmpty) return linked;

    final doc = html_parser.parse(html);
    final contentEl = doc.querySelector(
            'main.page-body, .page-body, .entry-content, #main-content, div.content-kuss, div.content-area, article') ??
        doc.body;
    if (contentEl == null) return linked;

    final normalizedSelf = DynamicUrls.rewriteSiteUrl(postUrl);

    for (final a in contentEl.querySelectorAll('a[href]')) {
      var href = a.attributes['href']?.trim() ?? '';
      if (href.isEmpty || href.startsWith('#')) continue;
      try {
        href = Uri.parse(normalizedSelf).resolve(href).toString();
      } catch (_) {}
      href = DynamicUrls.rewriteSiteUrl(href);
      if (href == normalizedSelf) continue;

      final lowerHref = href.toLowerCase();
      if (!lowerHref.contains('/download-') ||
          lowerHref.contains('/category/') ||
          lowerHref.contains('/tag/') ||
          lowerHref.contains('#respond')) {
        continue;
      }

      final text = a.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text.isEmpty || text.length > 52) continue;
      final sMatch = RegExp(
        r'\b(?:Season|S)\s*0*(\d+)\b',
        caseSensitive: false,
      ).firstMatch(text);
      if (sMatch != null) {
        final sNum = int.tryParse(sMatch.group(1)!);
        if (sNum != null && sNum > 0 && sNum < 100) {
          linked.putIfAbsent(sNum, () => href);
        }
      }
    }
    return linked;
  }

  /// Returns cached linked season URLs for a post (populated during [extractPostButtons]).
  Map<int, String> getLinkedSeasonPosts(String postUrl) {
    final normalized = DynamicUrls.rewriteSiteUrl(postUrl);
    return _linkedSeasonPostsCache[normalized] ??
        _linkedSeasonPostsCache[postUrl] ??
        const {};
  }

  static int _inferDefaultPostSeason(dynamic doc, String postUrl) {
    final titleText = doc
            .querySelector('h1.post-title, h1.entry-title, h1, title')
            ?.text
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim() ??
        '';
    final combined = '$titleText ${Uri.decodeFull(postUrl)}';

    // If post is a multi-season range like "Season 1 - 4" or "Season 2 & 3", take start season
    final rangeMatch = RegExp(
      r'(?:season|s)\s*0*(\d+)\s*(?:[-–—]|to|&|and)\s*(?:season|s)?\s*0*(\d+)',
      caseSensitive: false,
    ).firstMatch(combined);
    if (rangeMatch != null) {
      final start = int.tryParse(rangeMatch.group(1) ?? '');
      if (start != null && start > 0 && start < 100) return start;
    }

    final singleMatch = RegExp(
      r'(?:season[\s\-]*0*(\d+)|\bs0*(\d+)\b)',
      caseSensitive: false,
    ).firstMatch(combined);
    if (singleMatch != null) {
      final s = int.tryParse(singleMatch.group(1) ?? singleMatch.group(2) ?? '');
      if (s != null && s > 0 && s < 100) return s;
    }
    return 1;
  }

  static bool _textMentionsBatchZip(String lowerText) {
    // Guard against headings like "2160p : (No-Zip File)"
    final sanitized = lowerText
        .replaceAll('no-zip', '')
        .replaceAll('no zip', '')
        .replaceAll('without zip', '');
    return sanitized.contains('batch') ||
        RegExp(r'\bzip\b').hasMatch(sanitized) ||
        RegExp(r'\bpack\b').hasMatch(sanitized);
  }

  static String? _extractEpisodeContextLabel(String headingText) {
    if (headingText.isEmpty) return null;
    final lower = headingText.toLowerCase();
    if (lower.contains('episode') ||
        RegExp(r'\bs\d+\s*e\d+|\be0*\d+\b', caseSensitive: false)
            .hasMatch(headingText) ||
        lower.contains('part')) {
      return headingText;
    }
    return null;
  }

  /// Pure HTML parser for download and episode buttons on a Vegamovies/Rogmovies post page.
  static List<SitePostButton> parsePostButtonsFromHtml(
    String html, {
    required String postUrl,
  }) {
    if (html.isEmpty || DynamicUrls.isParkedOrDeadHtml(html)) return [];

    final doc = html_parser.parse(html);
    final contentEl = doc.querySelector(
            'main.page-body, .page-body, .entry-content, #main-content, div.content-kuss, div.content-area, article') ??
        doc.body;
    if (contentEl == null) return [];

    final defaultSeason = _inferDefaultPostSeason(doc, postUrl);
    final buttons = <SitePostButton>[];
    final anchors = contentEl.querySelectorAll('a[href]');

    for (final a in anchors) {
      var href = a.attributes['href'] ?? '';
      if (href.isEmpty || href.startsWith('#')) continue;

      try {
        href = Uri.parse(postUrl).resolve(href).toString();
      } catch (_) {}

      final lh = href.toLowerCase();
      final isLanding = _landingDomainKeywords.any((d) => lh.contains(d));
      if (!isLanding) continue;

      if (lh.contains('telegram') ||
          lh.contains('t.me') ||
          lh.contains('facebook') ||
          lh.contains('twitter') ||
          lh.contains('category/') ||
          lh.contains('/tag/') ||
          lh.contains('signup.php')) {
        continue;
      }

      final aText = a.text.trim().replaceAll(RegExp(r'\s+'), ' ');
      final lowerText = aText.toLowerCase();

      final anchorExplicitNonBatch = lowerText.contains('v-cloud') ||
          lowerText.contains('vcloud') ||
          lowerText.contains('g-direct') ||
          lowerText.contains('instant') ||
          lowerText.contains('episode') ||
          lowerText.contains('single');

      // Only check the immediate section heading above a generic button (e.g. "Download Now")
      // so post-level intros like "Download X All Episodes" never misclassify episode buttons!
      bool headingHasBatch = false;
      if (!anchorExplicitNonBatch) {
        final immediatePrev = a.parent?.previousElementSibling;
        if (immediatePrev != null) {
          final prevTag = (immediatePrev.localName ?? '').toLowerCase();
          final prevLower = immediatePrev.text.toLowerCase();
          if (RegExp(r'^h[2-6]$').hasMatch(prevTag) &&
              _textMentionsBatchZip(prevLower)) {
            headingHasBatch = true;
          }
        }
      }

      final isBatchZip = _textMentionsBatchZip(lowerText) ||
          lowerText.contains('full season') ||
          lowerText.contains('complete season') ||
          headingHasBatch;

      final isEpisodeList = lowerText.contains('episode') ||
          lowerText.contains('v-cloud') ||
          lowerText.contains('vcloud') ||
          lowerText.contains('g-direct') ||
          lowerText.contains('instant') ||
          lowerText.contains('direct') ||
          lowerText.contains('download now') ||
          (!isBatchZip && lowerText.contains('resumable'));

      String? sizeLabel;
      final sizeMatch = RegExp(
        r'\[\s*(\d+(?:\.\d+)?\s*(?:MB|GB)(?:/E)?)\s*\]',
        caseSensitive: false,
      ).firstMatch(aText);
      if (sizeMatch != null) {
        sizeLabel = sizeMatch.group(1);
      }

      // Walk upward/backward in DOM to find nearest Quality, Season, and Episode-Range headings
      String quality = '720p';
      int seasonNumber = defaultSeason;
      String? episodeLabel;

      var curr = a.parent;
      bool foundQuality = false;
      bool foundSeason = false;

      while (curr != null &&
          curr != contentEl &&
          (!foundQuality || !foundSeason || episodeLabel == null)) {
        var sib = curr.previousElementSibling;
        while (sib != null &&
            (!foundQuality || !foundSeason || episodeLabel == null)) {
          final st = sib.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          final lowerSt = st.toLowerCase();
          final tag = (sib.localName ?? '').toLowerCase();

          // Stop walking backward if we hit screenshots or synopsis headers above all download blocks
          if (lowerSt.contains('screenshots') ||
              lowerSt.contains('synopsis/plot') ||
              lowerSt.contains('series info:')) {
            curr = contentEl;
            break;
          }

          if (RegExp(r'^h[1-6]$').hasMatch(tag)) {
            episodeLabel ??= _extractEpisodeContextLabel(st);
            if (sizeLabel == null) {
              final hSize = RegExp(
                r'\[\s*(\d+(?:\.\d+)?\s*(?:MB|GB)(?:/E)?)\s*\]',
                caseSensitive: false,
              ).firstMatch(st);
              if (hSize != null) {
                sizeLabel = hSize.group(1);
              }
            }
          }

          // Quality heading
          if (!foundQuality &&
              (RegExp(r'^h[1-6]$').hasMatch(tag) ||
                  lowerSt.contains('web-dl') ||
                  lowerSt.contains('bluray') ||
                  lowerSt.contains('hevc') ||
                  lowerSt.contains('480p') ||
                  lowerSt.contains('720p') ||
                  lowerSt.contains('1080p') ||
                  lowerSt.contains('2160p'))) {
            if (lowerSt.contains('2160p') || lowerSt.contains('4k')) {
              quality = '2160p';
              foundQuality = true;
            } else if (lowerSt.contains('1080p')) {
              quality = '1080p';
              foundQuality = true;
            } else if (lowerSt.contains('720p')) {
              quality = '720p';
              foundQuality = true;
            } else if (lowerSt.contains('480p')) {
              quality = '480p';
              foundQuality = true;
            }
          }

          // Season heading (e.g. "Season 1", "S03", "SEASON 3 | Episode 69 To 72")
          if (!foundSeason && RegExp(r'^h[1-6]$').hasMatch(tag)) {
            final sMatch = RegExp(
              r'(?:\bSeason\s*0*(\d+)\b|\bS0*(\d+)(?:\b|E\d))',
              caseSensitive: false,
            ).firstMatch(st);
            if (sMatch != null) {
              final s = int.tryParse(sMatch.group(1) ?? sMatch.group(2) ?? '');
              if (s != null && s > 0 && s < 100) {
                seasonNumber = s;
                foundSeason = true;
              }
            }
          }

          sib = sib.previousElementSibling;
        }
        if (curr != contentEl) {
          curr = curr?.parent;
        }
      }

      if (!buttons.any((b) => b.href == href)) {
        buttons.add(SitePostButton(
          text: aText.isNotEmpty ? aText : 'Download',
          href: href,
          quality: quality,
          seasonNumber: seasonNumber,
          isBatchZip: isBatchZip,
          isEpisodeList: isEpisodeList,
          sizeLabel: sizeLabel,
          episodeLabel: episodeLabel,
        ));
      }
    }

    return buttons;
  }

  /// Parse all download and episode buttons from a Vegamovies/Rogmovies detail post page.
  Future<List<SitePostButton>> extractPostButtons(String postUrl) async {
    try {
      final normalizedUrl = DynamicUrls.rewriteSiteUrl(postUrl);
      final html = await fetchHtml(normalizedUrl);
      final linked = parseLinkedSeasonPostsFromHtml(html, postUrl: normalizedUrl);
      if (linked.isNotEmpty) {
        _linkedSeasonPostsCache[normalizedUrl] = linked;
      }
      return parsePostButtonsFromHtml(html, postUrl: normalizedUrl);
    } catch (e) {
      debugPrint('[SitePostExtractor] Error extracting post buttons: $e');
      return [];
    }
  }

  static bool _isPreferredVcloudButton(SitePostButton b) {
    final t = b.text.toLowerCase();
    final h = b.href.toLowerCase();
    return t.contains('v-cloud') ||
        t.contains('vcloud') ||
        t.contains('resumable') ||
        h.contains('vcloud') ||
        h.contains('hubcloud');
  }

  /// Get the best Nextdrive episode landing URL for a given season.
  SitePostButton? getBestEpisodeButton(
      List<SitePostButton> buttons, int seasonNumber) {
    var seasonButtons = buttons
        .where((b) => b.seasonNumber == seasonNumber && !b.isBatchZip)
        .toList();

    // Fallback ONLY when the post has a single unnumbered season
    final distinctSeasons = getAvailableSeasons(buttons);
    if (seasonButtons.isEmpty && distinctSeasons.length == 1 && seasonNumber == 1) {
      seasonButtons = buttons.where((b) => !b.isBatchZip).toList();
    }

    if (seasonButtons.isEmpty) return null;

    SitePostButton? pickForQuality(String q) {
      final matches = seasonButtons
          .where((b) => b.quality.toLowerCase() == q.toLowerCase())
          .toList();
      if (matches.isEmpty) return null;
      return matches.firstWhere(
        _isPreferredVcloudButton,
        orElse: () => matches.first,
      );
    }

    return pickForQuality('720p') ??
        pickForQuality('480p') ??
        pickForQuality('1080p') ??
        pickForQuality('2160p') ??
        seasonButtons.first;
  }

  /// Get the best single button per quality (480p, 720p, 1080p, 2160p) for a given season.
  Map<String, SitePostButton> getSeasonQualityButtons(
      List<SitePostButton> buttons, int seasonNumber) {
    final groups = getSeasonQualityButtonGroups(buttons, seasonNumber);
    return {
      for (final entry in groups.entries)
        if (entry.value.isNotEmpty) entry.key: entry.value.first,
    };
  }

  /// Returns ordered non-batch buttons per quality for [seasonNumber].
  /// - When a quality has a single episode block with companion buttons (e.g., G-Direct + V-Cloud
  ///   under the same heading on Vegamovies), selects the V-Cloud button for that block.
  /// - When a quality has MULTIPLE distinct episode blocks (e.g., Rogmovies ongoing series with
  ///   separate Download Now buttons for Ep 01-12, Ep 13-16, ..., Ep 69-72), returns ALL block
  ///   buttons so every episode range in the season is extracted!
  Map<String, List<SitePostButton>> getSeasonQualityButtonGroups(
    List<SitePostButton> buttons,
    int seasonNumber,
  ) {
    final seasonButtons = buttons
        .where((b) => b.seasonNumber == seasonNumber && !b.isBatchZip)
        .toList();

    final result = <String, List<SitePostButton>>{};
    if (seasonButtons.isEmpty) return result;

    for (final q in ['480p', '720p', '1080p', '2160p']) {
      final matches = seasonButtons
          .where((b) => b.quality.toLowerCase() == q)
          .toList();
      if (matches.isEmpty) continue;

      // Check if buttons represent multiple distinct episode blocks (e.g. "Download Now" x 15)
      final allGenericDownloadNow = matches.length > 1 &&
          matches.every((b) =>
              b.text.toLowerCase() == 'download now' ||
              b.text.toLowerCase() == 'download' ||
              (b.episodeLabel != null && b.episodeLabel!.isNotEmpty));

      if (allGenericDownloadNow) {
        // Group by episodeLabel when present; if episodeLabel is identical/absent across
        // multiple "Download Now" blocks (e.g. Part Timers S01), keep all unique hrefs!
        final byBlock = <String, List<SitePostButton>>{};
        for (int i = 0; i < matches.length; i++) {
          final b = matches[i];
          final hasDistinctBlockText = b.text.toLowerCase() == 'download now' ||
              b.text.toLowerCase() == 'download';
          final blockKey = hasDistinctBlockText
              ? 'block_${i}_${b.href}'
              : (b.episodeLabel ?? 'default');
          byBlock.putIfAbsent(blockKey, () => []).add(b);
        }

        final chosenList = <SitePostButton>[];
        for (final blockBtns in byBlock.values) {
          final chosen = blockBtns.firstWhere(
            _isPreferredVcloudButton,
            orElse: () => blockBtns.first,
          );
          chosenList.add(chosen);
        }
        result[q] = chosenList;
      } else {
        // Single full-season episode list per quality: prefer V-Cloud button
        final chosen = matches.firstWhere(
          _isPreferredVcloudButton,
          orElse: () => matches.first,
        );
        result[q] = [chosen];
      }
    }

    return result;
  }

  /// Extracts and merges episodes across one or more [SitePostButton]s of the same quality,
  /// automatically falling back to companion non-batch buttons if the primary button yields 0 episodes.
  Future<List<NextdriveEpisode>> extractEpisodesForQualityButtons(
    List<SitePostButton> selectedButtons, {
    List<SitePostButton>? allSeasonButtonsForQuality,
  }) async {
    if (selectedButtons.isEmpty) return [];

    final merged = <NextdriveEpisode>[];

    // Process in bounded batches of 5 to keep multi-block Rogmovies posts fast without socket spikes
    const batchSize = 5;
    for (int i = 0; i < selectedButtons.length; i += batchSize) {
      final slice = selectedButtons.skip(i).take(batchSize).toList();
      final batchResults = await Future.wait(slice.map((btn) async {
        if (_isDirectVcloud(btn.href)) {
          final parsed = parseEpisodeMetadataFromTitle(
            btn.episodeLabel ?? btn.text,
            defaultIndex: 1,
          );
          return <NextdriveEpisode>[
            NextdriveEpisode(
              title: parsed.formattedTitle,
              vcloudUrl: btn.href,
              index: 1,
              episodeNumber: parsed.episodeNumber ?? 1,
              rangeStart: parsed.rangeStart,
              rangeEnd: parsed.rangeEnd,
              isComplete: parsed.isComplete,
            ),
          ];
        }
        return extractNextdriveEpisodes(
          btn.href,
          fallbackLabel: btn.episodeLabel,
        );
      }));

      for (final list in batchResults) {
        for (final ep in list) {
          _mergeEpisodeIntoList(merged, ep);
        }
      }
    }

    // Companion fallback: if selected V-Cloud button returned empty, try G-Direct companion button!
    if (merged.isEmpty &&
        allSeasonButtonsForQuality != null &&
        allSeasonButtonsForQuality.length > selectedButtons.length) {
      final triedHrefs = selectedButtons.map((b) => b.href).toSet();
      for (final altBtn in allSeasonButtonsForQuality) {
        if (triedHrefs.contains(altBtn.href)) continue;
        final altEps = await extractNextdriveEpisodes(
          altBtn.href,
          fallbackLabel: altBtn.episodeLabel,
        );
        if (altEps.isNotEmpty) {
          for (final ep in altEps) {
            _mergeEpisodeIntoList(merged, ep);
          }
          break;
        }
      }
    }

    // Sort chronologically (Ep 1, Ep 2, ... or Ep 1-12, Ep 13-16, ..., Ep 69-72)
    merged.sort((a, b) {
      if (a.isComplete != b.isComplete) return a.isComplete ? 1 : -1;
      final aKey = a.episodeNumber ?? a.rangeStart ?? (10000 + a.index);
      final bKey = b.episodeNumber ?? b.rangeStart ?? (10000 + b.index);
      return aKey.compareTo(bKey);
    });

    for (int i = 0; i < merged.length; i++) {
      merged[i] = merged[i].copyWith(index: i + 1);
    }

    return merged;
  }

  static bool _isDirectVcloud(String url) {
    final l = url.toLowerCase();
    return (l.contains('vcloud') ||
            l.contains('v-cloud') ||
            l.contains('hubcloud')) &&
        !l.contains('nexdrive') &&
        !l.contains('nextdrive');
  }

  static void _mergeEpisodeIntoList(
    List<NextdriveEpisode> target,
    NextdriveEpisode incoming,
  ) {
    final existingIdx = target.indexWhere((e) {
      if (incoming.episodeNumber != null && e.episodeNumber != null) {
        return e.episodeNumber == incoming.episodeNumber;
      }
      if (incoming.rangeStart != null &&
          incoming.rangeEnd != null &&
          e.rangeStart != null &&
          e.rangeEnd != null) {
        return e.rangeStart == incoming.rangeStart &&
            e.rangeEnd == incoming.rangeEnd;
      }
      return e.title.toLowerCase() == incoming.title.toLowerCase();
    });

    if (existingIdx < 0) {
      target.add(incoming);
      return;
    }

    final existing = target[existingIdx];
    final isNewVcloud = incoming.vcloudUrl.toLowerCase().contains('vcloud') ||
        incoming.vcloudUrl.toLowerCase().contains('hubcloud');
    final isOldVcloud = existing.vcloudUrl.toLowerCase().contains('vcloud') ||
        existing.vcloudUrl.toLowerCase().contains('hubcloud');

    final mergedAlts = <String>[...existing.alternativeUrls];
    if (isNewVcloud && !isOldVcloud) {
      if (existing.vcloudUrl.isNotEmpty &&
          !mergedAlts.contains(existing.vcloudUrl)) {
        mergedAlts.add(existing.vcloudUrl);
      }
      for (final a in incoming.alternativeUrls) {
        if (a.isNotEmpty && a != incoming.vcloudUrl && !mergedAlts.contains(a)) {
          mergedAlts.add(a);
        }
      }
      target[existingIdx] = existing.copyWith(
        vcloudUrl: incoming.vcloudUrl,
        alternativeUrls: mergedAlts,
      );
    } else {
      if (incoming.vcloudUrl.isNotEmpty &&
          incoming.vcloudUrl != existing.vcloudUrl &&
          !mergedAlts.contains(incoming.vcloudUrl)) {
        mergedAlts.add(incoming.vcloudUrl);
      }
      for (final a in incoming.alternativeUrls) {
        if (a.isNotEmpty && a != existing.vcloudUrl && !mergedAlts.contains(a)) {
          mergedAlts.add(a);
        }
      }
      target[existingIdx] = existing.copyWith(alternativeUrls: mergedAlts);
    }
  }

  /// Get all unique season numbers found in post buttons.
  List<int> getAvailableSeasons(List<SitePostButton> buttons) {
    final seasons = <int>{};
    for (final b in buttons) {
      if (b.seasonNumber > 0) {
        seasons.add(b.seasonNumber);
      }
    }
    final sorted = seasons.toList()..sort();
    return sorted.isEmpty ? [1] : sorted;
  }

  /// Get all available Batch/Zip options for a given season.
  List<SitePostButton> getBatchZipOptions(
      List<SitePostButton> buttons, int seasonNumber) {
    return buttons
        .where((b) => b.seasonNumber == seasonNumber && b.isBatchZip)
        .toList();
  }

  /// Extract available resolutions map (e.g. {'480p': 'vcloud...', '720p': 'vcloud...', '1080p': 'vcloud...'})
  /// for both Movies and TV Series (any season, any episode) on Vegamovies and Rogmovies.
  Future<Map<String, String>> getAvailableResolutionsForContent({
    required String postUrl,
    required bool isMovie,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    final Map<String, String> resMap = {};
    try {
      final buttons = await extractPostButtons(postUrl);
      if (buttons.isEmpty) return resMap;

      if (isMovie) {
        final nonBatch = buttons.where((b) => !b.isBatchZip).toList();
        for (final b in nonBatch) {
          final q = b.quality.toLowerCase();
          if (resMap.containsKey(q)) continue;

          final lh = b.href.toLowerCase();
          if (lh.contains('vcloud') || lh.contains('hubcloud')) {
            resMap[q] = b.href;
          } else {
            try {
              final vcloud = await _extractVcloudFromLanding(b.href);
              if (vcloud != null && vcloud.isNotEmpty) {
                resMap[q] = vcloud;
              } else {
                resMap[q] = b.href;
              }
            } catch (e) {
              debugPrint('[SitePostExtractor] Error resolving landing for $q: $e');
              resMap[q] = b.href;
            }
          }
        }
      } else {
        final sNum = seasonNumber ?? 1;
        final targetEpNum = episodeNumber ?? 1;
        final groups = getSeasonQualityButtonGroups(buttons, sNum);

        for (final entry in groups.entries) {
          final q = entry.key;
          final episodes = await extractEpisodesForQualityButtons(entry.value);
          if (episodes.isNotEmpty) {
            final match = episodes.firstWhere(
              (e) =>
                  e.canonicalEpisodeKey == targetEpNum ||
                  (e.rangeStart != null &&
                      e.rangeEnd != null &&
                      targetEpNum >= e.rangeStart! &&
                      targetEpNum <= e.rangeEnd!),
              orElse: () => (targetEpNum <= episodes.length
                  ? episodes[targetEpNum - 1]
                  : episodes.first),
            );
            if (match.vcloudUrl.isNotEmpty) {
              resMap[q] = match.vcloudUrl;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[SitePostExtractor] Error getting resolutions: $e');
    }
    return resMap;
  }

  /// Pre-resolves 720p direct stream and exact size for all episodes of the given season.
  Future<void> preResolveSeasonEpisodes(
    List<NextdriveEpisode> episodes, {
    int? priorityIndex,
  }) async {
    if (episodes.isEmpty) return;

    debugPrint(
        '[SitePostExtractor] Starting background pre-resolution for ${episodes.length} episodes...');

    final pIdx = (priorityIndex != null &&
            priorityIndex >= 0 &&
            priorityIndex < episodes.length)
        ? priorityIndex
        : 0;

    final orderedIndices = <int>[pIdx];
    for (int i = 0; i < episodes.length; i++) {
      if (i != pIdx) orderedIndices.add(i);
    }

    const batchSize = 2;
    for (int i = 0; i < orderedIndices.length; i += batchSize) {
      final chunk = orderedIndices.skip(i).take(batchSize).toList();
      await Future.wait(chunk.map((idx) async {
        final ep = episodes[idx];
        if (ep.preResolvedStream != null && ep.exactSize != null) return;

        try {
          final res = await resolveVcloudStream(
            ep.vcloudUrl,
            alternativeUrls: ep.alternativeUrls,
          );
          ep.preResolvedStream = res;
          if (res.fileSize != null && res.fileSize!.isNotEmpty) {
            ep.exactSize = res.fileSize;
            _vcloudSizeCache[ep.vcloudUrl] = res.fileSize!;
          }
          debugPrint(
              '[SitePostExtractor] Pre-resolved Ep ${ep.canonicalEpisodeKey} (720p): '
              'stream=${res.onlineStreamUrl != null}, size=${res.fileSize}');
        } catch (e) {
          debugPrint(
              '[SitePostExtractor] Failed pre-resolving Ep ${ep.canonicalEpisodeKey}: $e');
        }
      }));
    }
  }

  /// Fetches other resolutions (e.g. 480p, 1080p) for a specific episode in a season.
  Future<Map<String, String>> fetchOtherResolutionsForEpisode({
    required String postUrl,
    required int seasonNumber,
    required int episodeNumber,
    required String currentQuality,
    NextdriveEpisode? targetEpisode,
  }) async {
    final Map<String, String> resMap = {};

    if (targetEpisode?.otherResolutions != null &&
        targetEpisode!.otherResolutions!.isNotEmpty) {
      return Map<String, String>.from(targetEpisode.otherResolutions!);
    }

    try {
      final buttons = await extractPostButtons(postUrl);
      if (buttons.isEmpty) return resMap;

      final groups = getSeasonQualityButtonGroups(buttons, seasonNumber);
      groups.remove(currentQuality.toLowerCase());
      if (groups.isEmpty) return resMap;

      await Future.wait(groups.entries.map((entry) async {
        final q = entry.key;
        try {
          final episodes = await extractEpisodesForQualityButtons(entry.value);
          if (episodes.isNotEmpty) {
            final match = episodes.firstWhere(
              (e) =>
                  e.canonicalEpisodeKey == episodeNumber ||
                  (e.rangeStart != null &&
                      e.rangeEnd != null &&
                      episodeNumber >= e.rangeStart! &&
                      episodeNumber <= e.rangeEnd!),
              orElse: () => (episodeNumber <= episodes.length
                  ? episodes[episodeNumber - 1]
                  : episodes.first),
            );
            if (match.vcloudUrl.isNotEmpty) {
              resMap[q] = match.vcloudUrl;
              extractExactFileSizeFromVcloud(match.vcloudUrl).then((size) {
                if (size != null && size.isNotEmpty && targetEpisode != null) {
                  targetEpisode.otherResolutionSizes ??= {};
                  targetEpisode.otherResolutionSizes![q] = size;
                }
              });
            }
          }
        } catch (e) {
          debugPrint(
              '[SitePostExtractor] Error fetching $q for Ep $episodeNumber: $e');
        }
      }));

      if (targetEpisode != null && resMap.isNotEmpty) {
        targetEpisode.otherResolutions ??= {};
        targetEpisode.otherResolutions!.addAll(resMap);
      }
    } catch (e) {
      debugPrint(
          '[SitePostExtractor] Error in fetchOtherResolutionsForEpisode: $e');
    }

    return resMap;
  }

  /// Helper to extract first VCloud anchor from a movie Nexdrive/G-Direct landing page
  Future<String?> _extractVcloudFromLanding(String landingUrl) async {
    try {
      final lhUrl = landingUrl.toLowerCase();
      if (lhUrl.contains('vcloud') || lhUrl.contains('hubcloud')) {
        return landingUrl;
      }
      final html = await fetchHtml(landingUrl);
      final doc = html_parser.parse(html);
      String? fallbackUrl;

      for (final a in doc.querySelectorAll('a[href]')) {
        var href = a.attributes['href'] ?? '';
        if (href.isEmpty) continue;
        try {
          href = Uri.parse(landingUrl).resolve(href).toString();
        } catch (_) {}
        final lh = href.toLowerCase();
        if (lh.contains('telegram') ||
            lh.contains('facebook') ||
            lh.contains('twitter') ||
            lh.contains('t.me') ||
            lh.contains('.fans') ||
            lh.contains('vglist') ||
            lh.contains('whatsapp')) {
          continue;
        }
        if (lh.contains('vcloud') || lh.contains('hubcloud')) {
          return href;
        }
        if (fallbackUrl == null &&
            (lh.contains('fastdl') ||
                lh.contains('vegadrive') ||
                lh.contains('filebee') ||
                lh.contains('gdflix') ||
                lh.contains('pixeldrain'))) {
          fallbackUrl = href;
        }
      }
      return fallbackUrl;
    } catch (e) {
      debugPrint('[SitePostExtractor] _extractVcloudFromLanding error: $e');
    }
    return null;
  }

  /// Public wrapper for _extractVcloudFromLanding — resolves a nexdrive/landing page to a VCloud URL
  Future<String?> extractVcloudFromLandingPublic(String landingUrl) =>
      _extractVcloudFromLanding(landingUrl);

  static bool _isBoilerplateHeading(String text) {
    final l = text.toLowerCase().trim();
    if (l.isEmpty) return true;
    return l.startsWith('note') ||
        l.contains('download manager') ||
        l.contains('like idm') ||
        l.contains('keep sharing') ||
        l.contains('winding up') ||
        l.contains('how to download') ||
        l.contains('watch tutorial') ||
        l.contains('leave a comment') ||
        l.contains('leave a reply') ||
        l.contains('search movies') ||
        l.contains('recent updates') ||
        l.contains('screenshots') ||
        l.contains('telegram') ||
        l.contains('official group');
  }

  /// Parses structured episode/range/complete info from a raw heading or page `<h1>` title.
  /// Crucially preserves hyphens/dashes during range matching so "Episode 1-5",
  /// "-:Episodes: 17 – 20:-", "S03E69-72", and "E01 To E12" parse accurately!
  static ({
    String formattedTitle,
    int? episodeNumber,
    int? rangeStart,
    int? rangeEnd,
    bool isComplete,
  }) parseEpisodeMetadataFromTitle(
    String rawTitle, {
    required int defaultIndex,
  }) {
    // Strip decorative wrappers like "-:Episodes: 17 – 20:-" ONLY at boundaries/colons,
    // keeping internal range dashes ("17 - 20", "1-4", "69-72") intact!
    final trimmed = rawTitle
        .replaceAll(RegExp(r'^[\s\-:~_*#•]+|[\s\-:~_*#•]+$'), '')
        .replaceAll(RegExp(r':[\-]+|[\-]+:'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    // 1. Explicit Episode / Ep / E / Part range:
    //    e.g. "Episode 1-5", "Episodes 17 – 20", "S03E69-72", "E01 To E12", "Part- 1 & 2"
    final rangePatterns = <RegExp>[
      RegExp(
        r'(?:episode[s]?|ep\.?|part[s]?)\s*[:\.\-]?\s*0*(\d+)\s*(?:[\-–—\+&]|\bto\b|\band\b)\s*(?:e|ep\.?|episode\s*)?0*(\d+)',
        caseSensitive: false,
      ),
      RegExp(
        r'\b(?:s\d+\s*)?e0*(\d+)\s*(?:[\-–—\+]|\bto\b)\s*(?:e)?0*(\d+)\b',
        caseSensitive: false,
      ),
    ];

    for (final rp in rangePatterns) {
      final m = rp.firstMatch(trimmed);
      if (m != null) {
        final rStart = int.tryParse(m.group(1) ?? '');
        final rEnd = int.tryParse(m.group(2) ?? '');
        if (rStart != null && rEnd != null && rEnd >= rStart && rEnd < 2000) {
          return (
            formattedTitle: 'Episode $rStart-$rEnd',
            episodeNumber: null,
            rangeStart: rStart,
            rangeEnd: rEnd,
            isComplete: false,
          );
        }
      }
    }

    // 2. Explicit single Episode / Ep / S01E05 / E05 match:
    final singlePatterns = <RegExp>[
      RegExp(
        r'(?:episode[s]?|ep\.?)\s*[:\.\-]?\s*0*(\d+)\b',
        caseSensitive: false,
      ),
      RegExp(
        r'\bs\d+\s*e0*(\d+)\b',
        caseSensitive: false,
      ),
      RegExp(
        r'(?:^|\s|=)e0*(\d+)\b',
        caseSensitive: false,
      ),
    ];

    for (final sp in singlePatterns) {
      final m = sp.firstMatch(trimmed);
      if (m != null) {
        final epNum = int.tryParse(m.group(1) ?? '');
        if (epNum != null && epNum > 0 && epNum < 2000) {
          return (
            formattedTitle: 'Episode $epNum',
            episodeNumber: epNum,
            rangeStart: null,
            rangeEnd: null,
            isComplete: false,
          );
        }
      }
    }

    // 3. Complete season / All episodes pack
    final lower = trimmed.toLowerCase();
    final isComplete =
        lower.contains('complete') || lower.contains('all episode');
    if (isComplete) {
      if (lower.contains('all season')) {
        return (
          formattedTitle: 'All Seasons Complete',
          episodeNumber: null,
          rangeStart: null,
          rangeEnd: null,
          isComplete: true,
        );
      }
      if (lower.contains('all episode')) {
        return (
          formattedTitle: 'All Episodes Complete',
          episodeNumber: null,
          rangeStart: null,
          rangeEnd: null,
          isComplete: true,
        );
      }
      final sNumMatch = RegExp(
        r'(?:season|s)\s*0*(\d+)',
        caseSensitive: false,
      ).firstMatch(trimmed);
      if (sNumMatch != null) {
        final s = int.tryParse(sNumMatch.group(1)!) ?? 1;
        return (
          formattedTitle: 'Season ${s.toString().padLeft(2, '0')} Complete',
          episodeNumber: null,
          rangeStart: null,
          rangeEnd: null,
          isComplete: true,
        );
      }
      return (
        formattedTitle: 'Season Complete',
        episodeNumber: null,
        rangeStart: null,
        rangeEnd: null,
        isComplete: true,
      );
    }

    // 4. Fallback
    return (
      formattedTitle: 'Episode $defaultIndex',
      episodeNumber: defaultIndex,
      rangeStart: null,
      rangeEnd: null,
      isComplete: false,
    );
  }

  /// Pure HTML parser for Nextdrive / wrapper episode selector pages.
  /// Handles:
  /// - Standard per-episode headings (`<h4>-:Episodes: 1:-</h4>`, `<h4>Episode 02</h4>`)
  /// - Episode range headings (`<h4>-:Episodes: 17 – 20:-</h4>`)
  /// - Single-block / range / complete NexDrive pages without `<h4>` episode headings
  ///   (e.g. Rogmovies `Melbourne Mates S01 – Complete`, `Dhai Chaal S01 (Episode 1-4 Added)`,
  ///   `Heart Beat S03E69-72`, `Heart Beat S03 = E01 To E12`)!
  static List<NextdriveEpisode> parseNextdriveEpisodesFromHtml(
    String html, {
    required String nextdriveUrl,
    String? fallbackLabel,
  }) {
    if (html.isEmpty || DynamicUrls.isParkedOrDeadHtml(html)) return [];

    final doc = html_parser.parse(html);
    final episodes = <NextdriveEpisode>[];
    final seenUrls = <String>{};

    // Page-level title from <h1> or <title> for single-block NexDrive pages
    final pageHeadingEl = doc.querySelector(
      'h1.post-title, h1.entry-title, article h1, h1, title',
    );
    final pageTitleText = pageHeadingEl?.text
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim() ??
        '';

    final contentScope = doc.querySelector(
          '.entry.themeform, .entry-inner, .entry-content, main, article',
        ) ??
        doc.body;
    if (contentScope == null) return [];

    final anchors = contentScope.querySelectorAll('a[href]');
    for (final a in anchors) {
      var href = a.attributes['href'] ?? '';
      if (href.isEmpty) continue;
      try {
        href = Uri.parse(nextdriveUrl).resolve(href).toString();
      } catch (_) {}
      href = DynamicUrls.rewriteSiteUrl(href);

      final lhref = href.toLowerCase();
      final isSupported = lhref.contains('vcloud') ||
          lhref.contains('v-cloud') ||
          lhref.contains('hubcloud') ||
          lhref.contains('fastdl') ||
          lhref.contains('vegadrive') ||
          lhref.contains('filebee') ||
          lhref.contains('gdflix') ||
          lhref.contains('gdlink');
      if (!isSupported) continue;

      if (lhref.contains('telegram') ||
          lhref.contains('t.me') ||
          lhref.contains('facebook') ||
          lhref.contains('twitter') ||
          lhref.contains('vglist') ||
          lhref.contains('signup.php') ||
          lhref.contains('.fans')) {
        continue;
      }
      if (seenUrls.contains(href)) continue;
      seenUrls.add(href);

      // Find nearest non-boilerplate episode heading preceding this link
      String rawTitle = '';

      bool isCandidateEpisodeHeading(String st, String tag) {
        if (st.isEmpty || _isBoilerplateHeading(st)) return false;
        // Skip the top-level post <h1> during per-anchor sibling walk so we know
        // whether individual per-episode <h4>/<h3> headings exist!
        if (tag == 'h1') return false;
        final lower = st.toLowerCase();
        return RegExp(r'^h[2-6]$').hasMatch(tag) ||
            lower.contains('episode') ||
            RegExp(r'\be0*\d+\b', caseSensitive: false).hasMatch(st) ||
            lower.contains('season') ||
            lower.contains('complete');
      }

      // 1. Direct preceding siblings of `a`
      var aSib = a.previousElementSibling;
      while (aSib != null) {
        final st = aSib.text.replaceAll(RegExp(r'\s+'), ' ').trim();
        final tag = (aSib.localName ?? '').toLowerCase();
        if (isCandidateEpisodeHeading(st, tag)) {
          rawTitle = st;
          break;
        }
        aSib = aSib.previousElementSibling;
      }

      // 2. Preceding siblings of parents (e.g. <h4>-:Episodes: 1:-</h4> above <p><a>)
      var parent = a.parent;
      while (parent != null && parent != contentScope && rawTitle.isEmpty) {
        var sib = parent.previousElementSibling;
        while (sib != null) {
          final st = sib.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          final tag = (sib.localName ?? '').toLowerCase();
          if (isCandidateEpisodeHeading(st, tag)) {
            rawTitle = st;
            break;
          }
          sib = sib.previousElementSibling;
        }
        parent = parent.parent;
      }

      // 3. Anchor text itself if it explicitly specifies an episode/season/complete label
      //    (ignoring generic host labels like "V-Cloud [Resumable]", "G-Direct [Instant]", "V-Drive [Multi]")
      if (rawTitle.isEmpty) {
        final aText = a.text.replaceAll(RegExp(r'\s+'), ' ').trim();
        final lowerA = aText.toLowerCase();
        if (lowerA.contains('episode') ||
            RegExp(r'\bs\d+\s*e\d+|\be0*\d+\b', caseSensitive: false)
                .hasMatch(aText) ||
            lowerA.contains('complete')) {
          rawTitle = aText;
        }
      }

      // 4. Single-block NexDrive page fallback: use page <h1> / <title> or post button's episodeLabel!
      //    All mirror links (G-Direct, V-Cloud, V-Drive, Filepress) share this same page title
      //    and therefore merge cleanly into a SINGLE NextdriveEpisode!
      if (rawTitle.isEmpty) {
        if (pageTitleText.isNotEmpty) {
          rawTitle = pageTitleText;
        } else if (fallbackLabel != null && fallbackLabel.isNotEmpty) {
          rawTitle = fallbackLabel;
        }
      }

      final parsed = parseEpisodeMetadataFromTitle(
        rawTitle,
        defaultIndex: episodes.length + 1,
      );

      _mergeEpisodeIntoList(
        episodes,
        NextdriveEpisode(
          title: parsed.formattedTitle,
          vcloudUrl: href,
          alternativeUrls: [],
          index: episodes.length + 1,
          episodeNumber: parsed.episodeNumber,
          rangeStart: parsed.rangeStart,
          rangeEnd: parsed.rangeEnd,
          isComplete: parsed.isComplete,
        ),
      );
    }

    // Final pass: ensure vcloudUrl is strictly a V-Cloud / HubCloud link if one is available in alternativeUrls
    for (int i = 0; i < episodes.length; i++) {
      final ep = episodes[i];
      final isPrimaryVcloud = ep.vcloudUrl.toLowerCase().contains('vcloud') ||
          ep.vcloudUrl.toLowerCase().contains('hubcloud');
      if (!isPrimaryVcloud) {
        final vcloudAltIdx = ep.alternativeUrls.indexWhere((u) =>
            u.toLowerCase().contains('vcloud') ||
            u.toLowerCase().contains('hubcloud'));
        if (vcloudAltIdx >= 0) {
          final vcloudLink = ep.alternativeUrls.removeAt(vcloudAltIdx);
          final updatedAlts = [ep.vcloudUrl, ...ep.alternativeUrls];
          episodes[i] = ep.copyWith(
            vcloudUrl: vcloudLink,
            alternativeUrls: updatedAlts,
          );
        }
      }
    }

    return episodes;
  }

  /// Extract episodes directly from a Nextdrive episode selector page.
  Future<List<NextdriveEpisode>> extractNextdriveEpisodes(
    String nextdriveUrl, {
    String? fallbackLabel,
  }) async {
    try {
      final html = await fetchHtml(nextdriveUrl);
      final episodes = parseNextdriveEpisodesFromHtml(
        html,
        nextdriveUrl: nextdriveUrl,
        fallbackLabel: fallbackLabel,
      );
      debugPrint(
          '[SitePostExtractor] Extracted ${episodes.length} Nextdrive episodes from $nextdriveUrl');
      return episodes;
    } catch (e) {
      debugPrint('[SitePostExtractor] Error extracting Nextdrive episodes: $e');
      return [];
    }
  }

  /// Resolve a VCloud landing URL or FastDL / GoogleUserContent / Pixeldrain direct stream link.
  /// Strictly prioritizes V-Cloud / HubCloud servers (FSLv2, FSL, 10Gbps, Pixeldrain) over FastDL.
  Future<VcloudStreamResult> resolveVcloudStream(
    String vcloudUrl, {
    String? referer,
    List<String>? alternativeUrls,
  }) async {
    final candidates = <String>[];
    if (vcloudUrl.isNotEmpty) candidates.add(vcloudUrl);
    if (alternativeUrls != null) {
      for (final alt in alternativeUrls) {
        if (alt.isNotEmpty && !candidates.contains(alt)) {
          candidates.add(alt);
        }
      }
    }

    candidates.sort((a, b) {
      final aIsVcloud =
          a.toLowerCase().contains('vcloud') || a.toLowerCase().contains('hubcloud');
      final bIsVcloud =
          b.toLowerCase().contains('vcloud') || b.toLowerCase().contains('hubcloud');
      if (aIsVcloud && !bIsVcloud) return -1;
      if (!aIsVcloud && bIsVcloud) return 1;
      return 0;
    });

    VcloudStreamResult? fallbackRes;
    for (final candidate in candidates) {
      try {
        final res = await _resolveSingleStreamLink(candidate, referer: referer);
        if (res.canStreamOnline ||
            (res.tenGbpsUrl != null && res.tenGbpsUrl!.isNotEmpty) ||
            (res.pixeldrainUrl != null &&
                res.pixeldrainUrl!.isNotEmpty &&
                !res.pixeldrainUrl!.endsWith('/negn6f'))) {
          return res;
        }
        fallbackRes ??= res;
      } catch (e) {
        debugPrint(
            '[SitePostExtractor] Error resolving stream candidate $candidate: $e');
      }
    }

    return fallbackRes ?? VcloudStreamResult();
  }

  Future<VcloudStreamResult> _resolveSingleStreamLink(
    String url, {
    String? referer,
    int depth = 0,
    Set<String>? visited,
  }) async {
    if (depth > 4 || url.trim().isEmpty) return VcloudStreamResult();
    final seen = visited ?? <String>{};
    if (!seen.add(url.trim())) return VcloudStreamResult();

    try {
      final lurl = url.toLowerCase();

      // Case 0: Direct playable media URL or already resolved stream link
      if (lurl.contains('.mp4') ||
          lurl.contains('.mkv') ||
          lurl.contains('.m3u8') ||
          lurl.contains('googleusercontent.com') ||
          lurl.contains('pixeldrain.dev/api/file') ||
          lurl.contains('pixeldrain.com/api/file') ||
          (lurl.contains('download.php') && lurl.contains('token='))) {
        if (lurl.contains('s3.') || lurl.contains('fslv2')) {
          return VcloudStreamResult(fslv2Url: url);
        } else if (lurl.contains('googleusercontent.com') ||
            lurl.contains('fastdl')) {
          return VcloudStreamResult(fastDlUrl: url);
        } else if (lurl.contains('pixeldrain')) {
          if (lurl.endsWith('/negn6f')) return VcloudStreamResult();
          return VcloudStreamResult(pixeldrainUrl: url);
        } else {
          return VcloudStreamResult(fslUrl: url);
        }
      }

      // Case A: FastDL embed link (supports fastdl.beer, fastdl.zip, fastdl.*, etc.)
      if (lurl.contains('fastdl.')) {
        final uri = Uri.tryParse(url);
        final defaultRef = uri != null && uri.host.isNotEmpty
            ? '${uri.scheme}://${uri.host}/'
            : 'https://fastdl.beer/';
        final fHtml = await fetchHtml(url, referer: referer ?? defaultRef);
        final gMatch = RegExp(
                r'link=(https://video-downloads\.googleusercontent\.com/[^"\x27\s&]+)')
            .firstMatch(fHtml);
        if (gMatch != null) {
          return VcloudStreamResult(fastDlUrl: gMatch.group(1));
        }
        final reMatch =
            RegExp(r'''var\s+reurl\s*=\s*['"]([^'"]+)['"]''').firstMatch(fHtml);
        if (reMatch != null) {
          final reurl = reMatch.group(1)!;
          if (reurl.contains('googleusercontent.com')) {
            final inner = RegExp(
                    r'link=(https://video-downloads\.googleusercontent\.com/[^"\x27\s&]+)')
                .firstMatch(reurl);
            if (inner != null) {
              return VcloudStreamResult(fastDlUrl: inner.group(1));
            }
          }
          return VcloudStreamResult(fastDlUrl: reurl);
        }
      }

      // Case B: Direct Pixeldrain link
      if (lurl.contains('pixeldrain.com/u/') ||
          lurl.contains('pixeldrain.dev/u/')) {
        final id = url.split('/u/').last.split('?').first.trim();
        if (id == 'negn6f') return VcloudStreamResult();
        return VcloudStreamResult(
            pixeldrainUrl: 'https://pixeldrain.dev/api/file/$id');
      }

      // Case C: Vegadrive landing (supports vegadrive.app, one.vegadrive.app, vegadrive.me, etc.)
      if (lurl.contains('vegadrive.')) {
        final vdHtml =
            await fetchHtml(url, referer: referer ?? 'https://nexdrive.beer/');
        final vdDoc = html_parser.parse(vdHtml);
        for (final a in vdDoc.querySelectorAll('a[href]')) {
          final h = a.attributes['href'] ?? '';
          final lh = h.toLowerCase();
          if (lh.contains('vcloud') || lh.contains('hubcloud')) {
            return _resolveSingleStreamLink(h,
                referer: url, depth: depth + 1, visited: seen);
          }
        }
      }

      // Case C.2: Nexdrive / MDrive / VGMLink / Unilinks / FXLinks / GDFlix / FileBee landing page
      if (isIntermediaryWrapperUrl(lurl)) {
        try {
          final extractedVcloud = await _extractVcloudFromLanding(url);
          if (extractedVcloud != null && extractedVcloud.isNotEmpty) {
            return _resolveSingleStreamLink(extractedVcloud,
                referer: url, depth: depth + 1, visited: seen);
          }
          final episodes = await extractNextdriveEpisodes(url);
          if (episodes.isNotEmpty && episodes.first.vcloudUrl.isNotEmpty) {
            return _resolveSingleStreamLink(episodes.first.vcloudUrl,
                referer: url, depth: depth + 1, visited: seen);
          }
        } catch (e) {
          debugPrint('[SitePostExtractor] Error resolving landing page $url: $e');
        }
      }

      // Case D: Standard V-Cloud / HubCloud
      final vHtml = await fetchHtml(url, referer: referer);
      String? exactFileSize = parseExactSizeFromHtml(vHtml);

      // 1. Look for double atob (+ any inline url.replace)
      String? tokenUrl;
      final doubleAtobMatch = RegExp(
              r'atob\(\s*atob\(\s*[\x22\x27]([^\x22\x27]+)[\x22\x27]\s*\)\s*\)')
          .firstMatch(vHtml);
      if (doubleAtobMatch != null) {
        try {
          final s1 = utf8.decode(base64.decode(doubleAtobMatch.group(1)!),
              allowMalformed: true);
          final rawDecoded =
              utf8.decode(base64.decode(s1.trim()), allowMalformed: true);
          tokenUrl = applyJsUrlReplacements(rawDecoded, vHtml);
        } catch (_) {}
      }
      if (tokenUrl == null) {
        // 2. Single atob
        final singleAtobMatch =
            RegExp(r'atob\(\s*[\x22\x27]([^\x22\x27]+)[\x22\x27]\s*\)')
                .firstMatch(vHtml);
        if (singleAtobMatch != null) {
          try {
            final s1 = utf8.decode(base64.decode(singleAtobMatch.group(1)!),
                allowMalformed: true);
            if (s1.contains('/') || s1.startsWith('http')) {
              tokenUrl = applyJsUrlReplacements(s1, vHtml);
            }
          } catch (_) {}
        }
      }

      // 3. var url = '...' / location.href = '...'
      if (tokenUrl == null) {
        final varUrlMatch = RegExp(
                r'''(?:location\.href|window\.location|var\s+url)\s*=\s*['"]([^'"]+)['"]''',
                caseSensitive: false)
            .firstMatch(vHtml);
        if (varUrlMatch != null) {
          final candidate = varUrlMatch.group(1)!;
          if (!candidate.startsWith('url')) {
            tokenUrl = applyJsUrlReplacements(candidate, vHtml);
          }
        }
      }

      // 4. Download button with token=
      if (tokenUrl == null) {
        final btnMatch = RegExp(
          r'''<a[^>]+href=['"]([^'"]*token=[^'"]*)['"][^>]*>''',
          caseSensitive: false,
        ).firstMatch(vHtml);
        tokenUrl = btnMatch?.group(1);
      }

      // 5. Check for intermediate VCloud / HubCloud landing page
      String effectiveReferer = url;
      if (tokenUrl == null) {
        String? intermediateUrl;
        final vDoc = html_parser.parse(vHtml);
        for (final a in vDoc.querySelectorAll('a[href]')) {
          final href = a.attributes['href']?.trim() ?? '';
          final text = a.text.trim().toLowerCase();
          final lh = href.toLowerCase();
          if (href.isEmpty || href == '#' || lh.startsWith('javascript:')) {
            continue;
          }
          if (lh.contains('telegram') ||
              lh.contains('t.me') ||
              lh.contains('facebook') ||
              lh.contains('signup') ||
              lh.contains('login') ||
              lh.contains('register') ||
              lh.contains('terms') ||
              lh.contains('privacy')) {
            continue;
          }

          if (text.contains('direct download') ||
              text.contains('resume') ||
              text.contains('download [resume]') ||
              lh.contains('vcloud.zip') ||
              (lh.contains('vcloud') && !lh.contains('index.php')) ||
              (lh.contains('hubcloud') &&
                  !lh.contains('index.php') &&
                  !lh.contains('video/'))) {
            intermediateUrl = href;
            break;
          }
        }

        if (intermediateUrl != null && intermediateUrl.isNotEmpty) {
          if (!intermediateUrl.startsWith('http')) {
            final p = Uri.parse(url);
            intermediateUrl =
                '${p.scheme}://${p.host}${intermediateUrl.startsWith('/') ? '' : '/'}$intermediateUrl';
          }
          debugPrint(
              '[SitePostExtractor] Following intermediate VCloud link: $intermediateUrl');
          try {
            final intermediateHtml =
                await fetchHtml(intermediateUrl, referer: url);
            exactFileSize ??= parseExactSizeFromHtml(intermediateHtml);

            final m2 = RegExp(
                    r'atob\(\s*atob\(\s*[\x22\x27]([^\x22\x27]+)[\x22\x27]\s*\)\s*\)')
                .firstMatch(intermediateHtml);
            if (m2 != null) {
              try {
                final s1 = utf8.decode(base64.decode(m2.group(1)!),
                    allowMalformed: true);
                final rawDecoded = utf8.decode(base64.decode(s1.trim()),
                    allowMalformed: true);
                tokenUrl =
                    applyJsUrlReplacements(rawDecoded, intermediateHtml);
              } catch (_) {}
            }

            if (tokenUrl == null) {
              final m1 = RegExp(
                      r'atob\(\s*[\x22\x27]([^\x22\x27]+)[\x22\x27]\s*\)')
                  .firstMatch(intermediateHtml);
              if (m1 != null) {
                try {
                  final s1 = utf8.decode(base64.decode(m1.group(1)!),
                      allowMalformed: true);
                  if (s1.contains('/') || s1.startsWith('http')) {
                    tokenUrl = applyJsUrlReplacements(s1, intermediateHtml);
                  }
                } catch (_) {}
              }
            }

            if (tokenUrl == null) {
              final varUrlMatch = RegExp(
                      r'''(?:location\.href|window\.location|var\s+url)\s*=\s*['"]([^'"]+)['"]''',
                      caseSensitive: false)
                  .firstMatch(intermediateHtml);
              if (varUrlMatch != null) {
                tokenUrl = applyJsUrlReplacements(
                    varUrlMatch.group(1)!, intermediateHtml);
              }
            }

            effectiveReferer = intermediateUrl;
          } catch (e) {
            debugPrint('[SitePostExtractor] Error fetching intermediate link: $e');
          }
        }
      }

      if (tokenUrl == null) {
        return VcloudStreamResult(fileSize: exactFileSize);
      }

      if (!tokenUrl.startsWith('http')) {
        final p = Uri.parse(effectiveReferer);
        tokenUrl =
            '${p.scheme}://${p.host}${tokenUrl.startsWith('/') ? '' : '/'}$tokenUrl';
      }

      final dlHtml = await fetchHtml(tokenUrl, referer: effectiveReferer);
      exactFileSize ??= parseExactSizeFromHtml(dlHtml);
      if (exactFileSize != null && exactFileSize.isNotEmpty) {
        _vcloudSizeCache[url] = exactFileSize;
      }
      final dlDoc = html_parser.parse(dlHtml);

      String? fslv2Url;
      String? fslUrl;
      String? tenGbpsUrl;
      String? pixeldrainUrl;
      String? fastDlUrl;

      for (final el in dlDoc.querySelectorAll('a[href]')) {
        final href = el.attributes['href'] ?? '';
        if (href.isEmpty || href == '#') continue;
        final text = el.text.trim().replaceAll(RegExp(r'\s+'), ' ');
        final lt = text.toLowerCase();
        final lh = href.toLowerCase();

        if (lh.contains('telegram') ||
            lh.contains('t.me') ||
            lh.contains('admin') ||
            lh.contains('signup') ||
            lh.contains('.fans')) {
          continue;
        }

        if (lt.contains('[fslv2 server]') ||
            el.attributes['id'] == 's3' ||
            lh.contains('r2.cloudflarestorage.com') ||
            lh.contains('fslv2')) {
          fslv2Url ??= href;
        } else if (lt.contains('[fsl server]') ||
            el.attributes['id'] == 'fsl' ||
            (lh.contains('fsl') && !lh.contains('fslv2')) ||
            lh.contains('r2.dev')) {
          fslUrl ??= href;
        } else if (lt.contains('10gbps') ||
            lt.contains('g-direct') ||
            lh.contains('gpdl') ||
            lh.contains('pixel.hubcloud')) {
          tenGbpsUrl ??= href;
        } else if ((lt.contains('pixel') ||
                lh.contains('pixeldrain') ||
                lh.contains('sriflix')) &&
            !lh.endsWith('/negn6f')) {
          pixeldrainUrl ??= href;
        }
      }

      final pxlMatch = RegExp(r'''var\s+pxl\s*=\s*['"]([^'"]+)['"]''',
              caseSensitive: false)
          .firstMatch(dlHtml);
      if (pxlMatch != null && pxlMatch.group(1) != null) {
        final pxlCandidate = pxlMatch.group(1)!;
        if (!pxlCandidate.endsWith('/negn6f')) {
          pixeldrainUrl ??= pxlCandidate;
        }
      }

      if (pixeldrainUrl != null && pixeldrainUrl.contains('/u/')) {
        final id = pixeldrainUrl.split('/u/').last.split('?').first.trim();
        pixeldrainUrl =
            id == 'negn6f' ? null : 'https://pixeldrain.com/api/file/$id';
      }

      // If 10Gbps is a HubCloud redirect, resolve it ONLY if we don't already have FSL/FSLv2
      // (keeps online stream fast while still resolving 10Gbps when needed for downloads)
      if (tenGbpsUrl != null &&
          fslv2Url == null &&
          fslUrl == null &&
          (tenGbpsUrl.contains('hubcloud') || tenGbpsUrl.contains('gpdl'))) {
        try {
          final resolved10g =
              await VcloudExtractorService().resolveHubCloudRedirect(tenGbpsUrl);
          if (resolved10g != null && resolved10g.isNotEmpty) {
            tenGbpsUrl = resolved10g;
          }
        } catch (_) {}
      }

      return VcloudStreamResult(
        fslv2Url: fslv2Url,
        fslUrl: fslUrl,
        tenGbpsUrl: tenGbpsUrl,
        pixeldrainUrl: pixeldrainUrl,
        fastDlUrl: fastDlUrl,
        fileSize: exactFileSize,
      );
    } catch (e) {
      debugPrint('[SitePostExtractor] Error resolving stream link: $e');
      return VcloudStreamResult();
    }
  }

  /// Resolve a Batch/Zip landing button to a direct `.zip` file download link.
  Future<String?> resolveBatchZipDirectLink(String batchZipLandingUrl) async {
    try {
      final lUrl = batchZipLandingUrl.toLowerCase();

      if (lUrl.contains('vcloud') || lUrl.contains('hubcloud')) {
        final result = await resolveVcloudStream(batchZipLandingUrl);
        final dl = result.bestDownloadUrl;
        if (dl != null && dl.isNotEmpty) return dl;
      }

      if (isIntermediaryWrapperUrl(lUrl)) {
        final vcloud = await _extractVcloudFromLanding(batchZipLandingUrl);
        if (vcloud != null && vcloud.isNotEmpty) {
          final result =
              await resolveVcloudStream(vcloud, referer: batchZipLandingUrl);
          final dl = result.bestDownloadUrl;
          if (dl != null && dl.isNotEmpty) return dl;
        }
        final hubcloud = await _extractHubcloudFromLanding(batchZipLandingUrl);
        if (hubcloud != null && hubcloud.isNotEmpty) {
          final result =
              await resolveVcloudStream(hubcloud, referer: batchZipLandingUrl);
          final dl = result.bestDownloadUrl;
          if (dl != null && dl.isNotEmpty) return dl;
        }
      }

      final html = await fetchHtml(batchZipLandingUrl);
      final doc = html_parser.parse(html);

      String? vcloudUrl;
      String? intermediaryUrl;

      for (final a in doc.querySelectorAll('a[href]')) {
        final href = a.attributes['href'] ?? '';
        if (href.isEmpty || href.startsWith('#')) continue;
        final text = a.text.toLowerCase();
        final lh = href.toLowerCase();

        if (lh.contains('telegram') ||
            lh.contains('t.me') ||
            lh.contains('facebook') ||
            lh.contains('vglist') ||
            lh.contains('twitter')) {
          continue;
        }

        if (lh.contains('vcloud') ||
            lh.contains('hubcloud') ||
            text.contains('v-cloud') ||
            text.contains('hubcloud')) {
          vcloudUrl ??= href;
        } else if (isIntermediaryWrapperUrl(lh)) {
          intermediaryUrl ??= href;
        }
      }

      if (vcloudUrl != null && vcloudUrl.isNotEmpty) {
        final result =
            await resolveVcloudStream(vcloudUrl, referer: batchZipLandingUrl);
        final dl = result.bestDownloadUrl;
        if (dl != null && dl.isNotEmpty) return dl;
      }

      if (intermediaryUrl != null && intermediaryUrl.isNotEmpty) {
        final vcloud = await _extractVcloudFromLanding(intermediaryUrl);
        if (vcloud != null && vcloud.isNotEmpty) {
          final result =
              await resolveVcloudStream(vcloud, referer: intermediaryUrl);
          final dl = result.bestDownloadUrl;
          if (dl != null && dl.isNotEmpty) return dl;
        }
      }
    } catch (e) {
      debugPrint('[SitePostExtractor] Error resolving Batch/Zip link: $e');
    }
    return null;
  }

  /// Helper to extract first hubcloud anchor from a landing page
  Future<String?> _extractHubcloudFromLanding(String landingUrl) async {
    try {
      final html = await fetchHtml(landingUrl);
      final doc = html_parser.parse(html);
      for (final a in doc.querySelectorAll('a[href]')) {
        final href = a.attributes['href'] ?? '';
        if (href.toLowerCase().contains('hubcloud') &&
            !href.toLowerCase().contains('signup')) {
          return href;
        }
      }
    } catch (e) {
      debugPrint('[SitePostExtractor] _extractHubcloudFromLanding error: $e');
    }
    return null;
  }
}
