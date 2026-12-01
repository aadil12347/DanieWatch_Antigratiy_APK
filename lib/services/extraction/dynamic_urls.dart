/// Dynamic URL management for sites that change domains frequently.
///
/// Fetches live domain configs primarily from Supabase `app_config` (key: 'provider_domains')
/// with automatic SharedPreferences local caching, domain health verification,
/// retired-domain migration, and fallback to GitHub / verified defaults.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class DynamicUrls {
  static final DynamicUrls _instance = DynamicUrls._internal();
  factory DynamicUrls() => _instance;
  DynamicUrls._internal();

  static DynamicUrls get instance => _instance;

  /// GitHub raw URL fallback if Supabase is unavailable.
  static const String _fallbackConfigUrl =
      'https://raw.githubusercontent.com/SaurabhKaperwan/Utils/refs/heads/main/urls.json';

  static const String _cacheKey = 'dynamic_urls_cache';
  static const String _cacheTimeKey = 'dynamic_urls_cache_time';
  static const String _cacheSchemaKey = 'dynamic_urls_schema_version';
  static const int _currentSchemaVersion = 3;
  static const Duration _cacheDuration = Duration(hours: 1);

  /// Cached URL map: source key -> latest verified base URL
  Map<String, String> _urlMap = {};
  bool _isLoaded = false;
  RealtimeChannel? _realtimeChannel;

  /// Default baseline URLs (verified live domains).
  static const Map<String, String> _defaultUrls = {
    'vcloud': 'https://vcloud.my',
    'hubcloud': 'https://hubcloud.mov',
    'gdflix': 'https://new10.gdflix.io',
    'vegamovies': 'https://vegamovies.latino',
    'rogmovies': 'https://rogmovies.beauty',
    'driveleech': 'https://driveleech.org',
    'driveseed': 'https://driveseed.org',
    'moviesmod': 'https://moviesmod.free',
    'moviesdrive': 'https://new5.moviesdrive.cyou',
  };

  /// Known retired, parked, or dead domains that must never override live defaults.
  /// Several retired Vegamovies/Rogmovies domains serve a 19KB HTTP-200 parked page
  /// ("Vegamovies Orignal Website") without any WordPress posts or TypeSense search.
  static const Set<String> _retiredHosts = {
    'vegamovies.gallery',
    'vegamovies.pages.dev',
    'vegamovies.im',
    'vegamovies.rs',
    'vegamovies.nl',
    'vegamovies.wtf',
    'vegamovies.mx',
    'vegamovies.tw',
    'vegamovies.is',
    '1vegamovies.shop',
    'rogmovies.wtf',
    'rogmovies.best',
    'rogmovies.online',
    'rogmovies.world',
    'rogmovies.fun',
    'vcloud.lol',
    'me.lol',
  };

  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/133.0.0.0 Safari/537.36';

  /// Clean URL helper: trims whitespace and trailing slashes so URL interpolations never get double slashes.
  static String cleanUrl(String url) {
    return url.trim().replaceAll(RegExp(r'/+$'), '');
  }

  /// Checks whether a host or URL belongs to a known retired/parked domain.
  static bool isRetiredDomain(String urlOrHost) {
    if (urlOrHost.trim().isEmpty) return true;
    String host = urlOrHost.trim().toLowerCase();
    if (host.contains('://')) {
      host = Uri.tryParse(host)?.host.toLowerCase() ?? host;
    }
    host = host.replaceFirst(RegExp(r'^www\.'), '');
    if (_retiredHosts.contains(host)) return true;
    if (host.contains('put-it-on-a-free-shirt') || host.endsWith('me.lol')) {
      return true;
    }
    return false;
  }

  /// Checks whether HTML body is a fake HTTP-200 parked landing page rather than
  /// an actual WordPress movie/series catalog or post page.
  static bool isParkedOrDeadHtml(String html) {
    if (html.trim().isEmpty) return true;
    final lower = html.toLowerCase();
    if (lower.contains('vegamovies orignal website') &&
        !lower.contains('poster-card') &&
        !lower.contains('entry-content') &&
        !lower.contains('page-body')) {
      return true;
    }
    if (lower.contains('put-it-on-a-free-shirt') ||
        lower.contains('domain is for sale') ||
        lower.contains('sedoparking') ||
        lower.contains('hugedomains')) {
      return true;
    }
    return false;
  }

  /// Rewrites any Vegamovies, Rogmovies, or VCloud URL on a stale/mirror host
  /// to use the active verified base domain while preserving path & query.
  static String rewriteSiteUrl(String url) {
    if (url.trim().isEmpty) return url;
    final trimmed = url.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return trimmed;

    final lowerHost = uri.host.toLowerCase();
    String? targetBase;
    if (lowerHost.contains('vegamovies.') || lowerHost.contains('1vegamovies.')) {
      targetBase = vegaBase;
    } else if (lowerHost.contains('rogmovies.')) {
      targetBase = rogBase;
    } else if (lowerHost == 'vcloud.lol' || lowerHost == 'vcloud.fit') {
      targetBase = getBase('vcloud');
    }

    if (targetBase == null || targetBase.isEmpty) return trimmed;
    final targetUri = Uri.tryParse(targetBase);
    if (targetUri == null || targetUri.host.isEmpty) return trimmed;
    if (targetUri.host.toLowerCase() == lowerHost &&
        targetUri.scheme.toLowerCase() == uri.scheme.toLowerCase()) {
      return trimmed;
    }

    return uri
        .replace(
          scheme: targetUri.scheme,
          host: targetUri.host,
          port: targetUri.hasPort ? targetUri.port : null,
        )
        .toString();
  }

  /// Instant synchronous getters for Vegamovies and Rogmovies base URLs.
  static String get vegaBase {
    final candidate = _instance._urlMap['vegamovies'];
    if (candidate != null &&
        candidate.isNotEmpty &&
        !isRetiredDomain(candidate)) {
      return cleanUrl(candidate);
    }
    return _defaultUrls['vegamovies']!;
  }

  static String get rogBase {
    final candidate = _instance._urlMap['rogmovies'];
    if (candidate != null &&
        candidate.isNotEmpty &&
        !isRetiredDomain(candidate)) {
      return cleanUrl(candidate);
    }
    return _defaultUrls['rogmovies']!;
  }

  /// Generic synchronous getter for any source.
  static String getBase(String source) {
    final key = source.toLowerCase().trim();
    final candidate = _instance._urlMap[key];
    if (candidate != null &&
        candidate.isNotEmpty &&
        !isRetiredDomain(candidate)) {
      return cleanUrl(candidate);
    }
    return cleanUrl(_defaultUrls[key] ?? '');
  }

  /// Fast synchronous initialization from SharedPreferences (<1ms).
  /// Call this in Phase 1 of app startup.
  void initFromPrefs(SharedPreferences prefs) {
    if (_isLoaded) return;
    final savedSchema = prefs.getInt(_cacheSchemaKey) ?? 0;
    if (savedSchema < _currentSchemaVersion) {
      // Schema bump: purge stale cached domains (e.g. vegamovies.gallery / rogmovies.wtf)
      // so defaults (vegamovies.latino / rogmovies.beauty) take effect immediately.
      unawaited(prefs.remove(_cacheKey));
      unawaited(prefs.remove(_cacheTimeKey));
      unawaited(prefs.setInt(_cacheSchemaKey, _currentSchemaVersion));
      _urlMap = Map<String, String>.from(_defaultUrls);
      _isLoaded = true;
      return;
    }

    final cacheStr = prefs.getString(_cacheKey);
    if (cacheStr != null && cacheStr.isNotEmpty) {
      _parseCache(cacheStr);
      _isLoaded = true;
    }
  }

  /// Initialize: load from cache, then sync & health-check fresh config from Supabase.
  Future<void> init() async {
    if (!_isLoaded) {
      try {
        final prefs = await SharedPreferences.getInstance();
        initFromPrefs(prefs);
      } catch (e) {
        debugPrint('[DynamicUrls] Init prefs error: $e');
      }
    }
    await syncFromSupabase();
  }

  void _parseCache(String cacheStr) {
    try {
      final dynamic decoded = jsonDecode(cacheStr);
      if (decoded is Map) {
        final newMap = <String, String>{..._defaultUrls};
        decoded.forEach((k, v) {
          if (v != null && v.toString().isNotEmpty) {
            final key = k.toString().toLowerCase().trim();
            final cleaned = cleanUrl(v.toString());
            if (cleaned.startsWith('http') && !isRetiredDomain(cleaned)) {
              newMap[key] = cleaned;
            }
          }
        });
        _urlMap = newMap;
        debugPrint(
          '[DynamicUrls] Loaded ${_urlMap.length} URLs (Vega: $vegaBase, Rog: $rogBase)',
        );
      }
    } catch (e) {
      debugPrint('[DynamicUrls] Cache parse error: $e');
    }
  }

  /// Verifies that a Vegamovies or Rogmovies base URL is reachable, follows any
  /// 301/302 domain redirects to the canonical live host, and confirms the site
  /// actually serves real catalog HTML (not a parked page).
  Future<String> verifyCatalogDomain(
    String candidateUrl, {
    required String defaultUrl,
  }) async {
    final cleanCandidate = cleanUrl(candidateUrl);
    final cleanDefault = cleanUrl(defaultUrl);

    if (cleanCandidate.isEmpty || isRetiredDomain(cleanCandidate)) {
      return cleanDefault;
    }

    final resolvedCandidate = await _probeLiveCatalogBaseUrl(cleanCandidate);
    if (resolvedCandidate != null && resolvedCandidate.isNotEmpty) {
      return resolvedCandidate;
    }

    if (cleanCandidate != cleanDefault) {
      final resolvedDefault = await _probeLiveCatalogBaseUrl(cleanDefault);
      if (resolvedDefault != null && resolvedDefault.isNotEmpty) {
        return resolvedDefault;
      }
    }

    return cleanDefault;
  }

  Future<String?> _probeLiveCatalogBaseUrl(String baseUrl) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 6)
      ..badCertificateCallback = (_, __, ___) => true;
    try {
      var currentUrl = baseUrl;
      HttpClientResponse? finalResp;
      Uri? finalUri;

      for (int hop = 0; hop < 6; hop++) {
        final uri = Uri.tryParse(currentUrl);
        if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;
        if (isRetiredDomain(uri.host)) {
          // Still allow following a redirect if a retired domain 301s to a new live domain,
          // unless it's a parked domain tracker like me.lol
          if (uri.host.toLowerCase().endsWith('me.lol')) return null;
        }

        final req = await client
            .getUrl(uri)
            .timeout(const Duration(seconds: 6));
        req.followRedirects = false;
        req.headers.set(HttpHeaders.userAgentHeader, _userAgent);
        req.headers.set(
          HttpHeaders.acceptHeader,
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        );

        final resp = await req.close().timeout(const Duration(seconds: 6));
        if (resp.statusCode >= 300 && resp.statusCode < 400) {
          final loc = resp.headers.value(HttpHeaders.locationHeader);
          await resp.drain<void>();
          if (loc == null || loc.isEmpty) return null;
          currentUrl = uri.resolve(loc).toString();
          continue;
        }

        finalResp = resp;
        finalUri = uri;
        break;
      }

      if (finalResp == null || finalUri == null || finalResp.statusCode != 200) {
        return null;
      }
      if (isRetiredDomain(finalUri.host)) {
        await finalResp.drain<void>();
        return null;
      }

      final buffer = StringBuffer();
      await for (final chunk in finalResp.transform(
        const Utf8Decoder(allowMalformed: true),
      )) {
        buffer.write(chunk);
        if (buffer.length >= 48000) {
          try {
            final socket = await finalResp.detachSocket();
            socket.destroy();
          } catch (_) {}
          break;
        }
      }

      final html = buffer.toString();
      if (isParkedOrDeadHtml(html)) return null;

      final lower = html.toLowerCase();
      final looksLikeCatalog = lower.contains('poster-card') ||
          lower.contains('wp-content/themes') ||
          lower.contains('ts-search.php') ||
          lower.contains('<article');
      if (!looksLikeCatalog) return null;

      return cleanUrl('${finalUri.scheme}://${finalUri.host}');
    } catch (e) {
      debugPrint('[DynamicUrls] Health probe failed for $baseUrl: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Sanitizes and health-checks an incoming remote config map before applying or caching.
  Future<Map<String, String>> _sanitizeAndVerifyRemoteMap(
    Map<String, dynamic> rawMap,
  ) async {
    final sanitized = <String, String>{..._defaultUrls, ..._urlMap};

    rawMap.forEach((k, v) {
      if (v == null) return;
      final key = k.toString().toLowerCase().trim();
      final val = cleanUrl(v.toString());
      if (val.startsWith('http') && !isRetiredDomain(val)) {
        sanitized[key] = val;
      }
    });

    // Health-verify Vegamovies & Rogmovies concurrently so parked/dead domains
    // from Supabase or GitHub fallback never overwrite working domains.
    final results = await Future.wait<String>([
      verifyCatalogDomain(
        sanitized['vegamovies'] ?? _defaultUrls['vegamovies']!,
        defaultUrl: _defaultUrls['vegamovies']!,
      ),
      verifyCatalogDomain(
        sanitized['rogmovies'] ?? _defaultUrls['rogmovies']!,
        defaultUrl: _defaultUrls['rogmovies']!,
      ),
    ]);

    sanitized['vegamovies'] = results[0];
    sanitized['rogmovies'] = results[1];

    // Ensure vcloud never points to expired vcloud.lol
    final vcloudCandidate = sanitized['vcloud'] ?? '';
    if (vcloudCandidate.isEmpty || isRetiredDomain(vcloudCandidate)) {
      sanitized['vcloud'] = _defaultUrls['vcloud']!;
    }

    return sanitized;
  }

  Future<void> _persistVerifiedMap(
    SharedPreferences prefs,
    Map<String, String> verifiedMap,
  ) async {
    final jsonStr = jsonEncode(verifiedMap);
    await prefs.setInt(_cacheSchemaKey, _currentSchemaVersion);
    await prefs.setString(_cacheKey, jsonStr);
    await prefs.setInt(_cacheTimeKey, DateTime.now().millisecondsSinceEpoch);
    _urlMap = verifiedMap;
    _isLoaded = true;
  }

  /// Sync live provider domains from Supabase `app_config` table (key: 'provider_domains').
  Future<void> syncFromSupabase() async {
    try {
      final supabase = Supabase.instance.client;
      final response = await supabase
          .from('app_config')
          .select('value')
          .eq('key', 'provider_domains')
          .maybeSingle();

      if (response != null && response['value'] is Map) {
        final rawMap = Map<String, dynamic>.from(response['value'] as Map);
        final verifiedMap = await _sanitizeAndVerifyRemoteMap(rawMap);
        final prefs = await SharedPreferences.getInstance();
        await _persistVerifiedMap(prefs, verifiedMap);
        debugPrint(
          '[DynamicUrls] Synced & verified domains: Vega=$vegaBase, Rog=$rogBase, VCloud=${getBase('vcloud')}',
        );

        _subscribeToRealtimeChanges();
        return;
      }
    } catch (e) {
      debugPrint(
        '[DynamicUrls] Supabase sync failed: $e (Falling back to cache/GitHub)',
      );
    }

    // Fallback: If cache is empty or stale, try GitHub fallback (with health check)
    try {
      final prefs = await SharedPreferences.getInstance();
      final cacheStr = prefs.getString(_cacheKey);
      final cacheTime = prefs.getInt(_cacheTimeKey) ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;

      if (cacheStr == null ||
          (now - cacheTime) > _cacheDuration.inMilliseconds) {
        await _fetchFallbackGitHub(prefs);
      }
    } catch (_) {}
  }

  /// Listen for live updates on `app_config` table via Supabase Realtime.
  void _subscribeToRealtimeChanges() {
    if (_realtimeChannel != null) return;
    try {
      final supabase = Supabase.instance.client;
      _realtimeChannel = supabase
          .channel('provider_domains_realtime')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'app_config',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'key',
              value: 'provider_domains',
            ),
            callback: (payload) async {
              debugPrint('[DynamicUrls] Realtime domain update received!');
              final newRecord = payload.newRecord;
              if (newRecord.containsKey('value') && newRecord['value'] is Map) {
                final rawMap =
                    Map<String, dynamic>.from(newRecord['value'] as Map);
                final verifiedMap = await _sanitizeAndVerifyRemoteMap(rawMap);
                final prefs = await SharedPreferences.getInstance();
                await _persistVerifiedMap(prefs, verifiedMap);
                debugPrint(
                  '[DynamicUrls] Updated verified live domains: Vega=$vegaBase, Rog=$rogBase',
                );
              }
            },
          )
          ..subscribe();
      debugPrint(
        '[DynamicUrls] Subscribed to Supabase Realtime for provider_domains',
      );
    } catch (e) {
      debugPrint('[DynamicUrls] Realtime subscription error: $e');
    }
  }

  Future<void> _fetchFallbackGitHub(SharedPreferences prefs) async {
    try {
      final response = await http
          .get(Uri.parse(_fallbackConfigUrl))
          .timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) {
          final rawMap = Map<String, dynamic>.from(decoded);
          final verifiedMap = await _sanitizeAndVerifyRemoteMap(rawMap);
          await _persistVerifiedMap(prefs, verifiedMap);
        }
      }
    } catch (e) {
      debugPrint('[DynamicUrls] GitHub fallback error: $e');
    }
  }

  /// Get the latest base URL for a source.
  Future<String> getLatestBaseUrl(String source, {String? fallback}) async {
    final key = source.toLowerCase().trim();
    final url = _urlMap[key];
    if (url != null && url.isNotEmpty && !isRetiredDomain(url)) {
      return cleanUrl(url);
    }
    if (!_isLoaded) {
      await init();
      final refreshed = _urlMap[key];
      if (refreshed != null &&
          refreshed.isNotEmpty &&
          !isRetiredDomain(refreshed)) {
        return cleanUrl(refreshed);
      }
    }
    final cleanFallback = fallback != null ? cleanUrl(fallback) : null;
    if (cleanFallback != null &&
        cleanFallback.isNotEmpty &&
        !isRetiredDomain(cleanFallback)) {
      return cleanFallback;
    }
    return _defaultUrls[key] ?? '';
  }

  /// Get latest URL and replace the base in an existing URL.
  Future<String> resolveUrl(String url, String source) async {
    final currentBase = _getBaseFromUrl(url);
    final latestBase = await getLatestBaseUrl(source, fallback: currentBase);
    if (latestBase.isEmpty || currentBase == latestBase) return url;
    return url.replaceFirst(currentBase, latestBase);
  }

  String _getBaseFromUrl(String url) {
    try {
      final uri = Uri.parse(url);
      return '${uri.scheme}://${uri.host}';
    } catch (_) {
      return url;
    }
  }

  /// Force refresh the URL cache from Supabase.
  Future<void> forceRefresh() async {
    await syncFromSupabase();
  }
}
