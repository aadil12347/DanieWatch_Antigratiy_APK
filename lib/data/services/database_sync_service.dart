import 'dart:convert';
import 'dart:developer' as dev;
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/models/manifest_item.dart';

/// Service responsible for syncing, caching, and parsing the positional index.json
/// database files from the GitHub repository (Rogmovies + Vegamovies).
class DatabaseSyncService {
  DatabaseSyncService._();
  static final DatabaseSyncService instance = DatabaseSyncService._();

  /// Active sync future — prevents duplicate concurrent downloads.
  Future<bool>? _activeSyncFuture;

  /// In-memory cache of parsed ManifestItems, O(1) lookup maps, and site
  /// membership sets so callers never re-read/re-parse 1.7MB JSON files or
  /// iterate 20,000 items on the UI isolate.
  List<ManifestItem>? _cachedItems;
  Map<int, ManifestItem>? _cachedById;
  Map<String, ManifestItem>? _cachedByStringId;
  Map<String, ManifestItem>? _cachedTitleIndex;
  Set<int>? _rogIds;
  Set<int>? _vegaIds;
  Future<List<ManifestItem>>? _loadingIndexFuture;
  final Map<String, Map<int, int>> _topPicksCache = {};
  String? _docsDirPath;

  /// Pre-built O(1) string-ID map populated inside the background isolate.
  Map<String, ManifestItem>? get cachedByStringId => _cachedByStringId;

  /// Pre-built O(1) cleaned-title map populated inside the background isolate.
  Map<String, ManifestItem>? get cachedTitleIndex => _cachedTitleIndex;

  void _invalidateInMemoryIndex() {
    _cachedItems = null;
    _cachedById = null;
    _cachedByStringId = null;
    _cachedTitleIndex = null;
    _rogIds = null;
    _vegaIds = null;
    _loadingIndexFuture = null;
  }

  // ─── Remote URLs for site-specific indices ────────────────────────────────
  static const String _remoteRogIndexUrl =
      'https://raw.githubusercontent.com/aadil12347/DanieWatch_Apk_Database/main/streaming_links_sites/Rogmovies_Index/index.json';
  static const String _remoteVegaIndexUrl =
      'https://raw.githubusercontent.com/aadil12347/DanieWatch_Apk_Database/main/streaming_links_sites/Vegamovies_Index/index.json';

  // Local cache filenames
  static const String _rogFileName = 'rog_index.json';
  static const String _vegaFileName = 'vega_index.json';
  static const String _rogTempFileName = 'rog_index_temp.json';
  static const String _vegaTempFileName = 'vega_index_temp.json';

  // ─── 3rd Party Hosted Index (DEACTIVATED) ─────────────────────────────────
  static const String _thirdPartyFileName = '3rd_party_hosted_index.json';

  Future<String> _resolveDocsDirPath() async {
    final existing = _docsDirPath;
    if (existing != null) return existing;
    final dir = await getApplicationDocumentsDirectory();
    _docsDirPath = dir.path;
    return dir.path;
  }

  /// Returns the file path for a named file in the app documents directory.
  Future<File> _localFile(String name) async {
    final dirPath = await _resolveDocsDirPath();
    return File('$dirPath/$name');
  }

  /// Check if both local database files already exist in cache.
  Future<bool> hasLocalIndex() async {
    final rogFile = await _localFile(_rogFileName);
    final vegaFile = await _localFile(_vegaFileName);
    return await rogFile.exists() || await vegaFile.exists();
  }

  /// Sync the index database from GitHub.
  /// Downloads both Rogmovies and Vegamovies indices in parallel.
  /// Returns true if sync succeeded (at least one index downloaded).
  /// Deduplicates: if a sync is already in progress, returns the same Future.
  Future<bool> syncIndex() {
    if (_activeSyncFuture != null) {
      dev.log('[DatabaseSync] Sync already in progress — joining existing future.');
      return _activeSyncFuture!;
    }
    _activeSyncFuture = _doSync().whenComplete(() => _activeSyncFuture = null);
    return _activeSyncFuture!;
  }

  Future<bool> _doSync() async {
    try {
      dev.log('[DatabaseSync] Starting dual-index sync (Rogmovies + Vegamovies)');

      final results = await Future.wait([
        _syncSingleIndex(
          remoteUrl: _remoteRogIndexUrl,
          localFileName: _rogFileName,
          tempFileName: _rogTempFileName,
          etagKey: 'rog_index_etag',
          lastModifiedKey: 'rog_index_last_modified',
          label: 'Rogmovies',
        ),
        _syncSingleIndex(
          remoteUrl: _remoteVegaIndexUrl,
          localFileName: _vegaFileName,
          tempFileName: _vegaTempFileName,
          etagKey: 'vega_index_etag',
          lastModifiedKey: 'vega_index_last_modified',
          label: 'Vegamovies',
        ),
      ]);

      final rogSuccess = results[0];
      final vegaSuccess = results[1];

      dev.log('[DatabaseSync] Sync results — Rog: $rogSuccess, Vega: $vegaSuccess');

      // ignore: unawaited_futures
      syncTopPicks();

      return rogSuccess || vegaSuccess;
    } catch (e, stack) {
      dev.log('[DatabaseSync] Sync failed with error: $e', stackTrace: stack);

      // ignore: unawaited_futures
      syncTopPicks();

      return false;
    }
  }

  /// Download, validate, and cache a single index file off the UI isolate.
  Future<bool> _syncSingleIndex({
    required String remoteUrl,
    required String localFileName,
    required String tempFileName,
    required String etagKey,
    required String lastModifiedKey,
    required String label,
  }) async {
    try {
      dev.log('[DatabaseSync] Syncing $label from $remoteUrl');

      final localFile = await _localFile(localFileName);
      final tempFile = await _localFile(tempFileName);
      final fileExists = await localFile.exists();
      final prefs = await SharedPreferences.getInstance();

      final headers = <String, String>{};
      if (fileExists) {
        final savedEtag = prefs.getString(etagKey);
        final savedLastModified = prefs.getString(lastModifiedKey);
        if (savedEtag != null) {
          headers['If-None-Match'] = savedEtag;
        }
        if (savedLastModified != null) {
          headers['If-Modified-Since'] = savedLastModified;
        }
      }

      final response = await http
          .get(Uri.parse(remoteUrl), headers: headers)
          .timeout(const Duration(seconds: 30));

      if (response.statusCode == 304) {
        dev.log('[DatabaseSync] $label: 304 Not Modified. Using cached local index.');
        return true;
      }

      if (response.statusCode != 200) {
        dev.log('[DatabaseSync] $label HTTP Error: ${response.statusCode}');
        return false;
      }

      final rawBytes = response.bodyBytes;
      if (rawBytes.isEmpty) {
        dev.log('[DatabaseSync] $label: Downloaded data is empty.');
        return false;
      }

      final localPath = localFile.path;
      final tempPath = tempFile.path;

      // Validate UTF-8 + JSON schema and atomically write on a background isolate
      final savedOk = await Isolate.run(() => _validateAndWriteIndexIsolate(
            rawBytes: rawBytes,
            tempPath: tempPath,
            localPath: localPath,
          ));

      if (!savedOk) {
        dev.log('[DatabaseSync] $label: Validation or write failed.');
        return false;
      }

      _invalidateInMemoryIndex();

      // Save ETag / Last-Modified headers for conditional requests
      final etag = response.headers['etag'];
      final lastModified = response.headers['last-modified'];
      if (etag != null) {
        await prefs.setString(etagKey, etag);
      } else {
        await prefs.remove(etagKey);
      }
      if (lastModified != null) {
        await prefs.setString(lastModifiedKey, lastModified);
      } else {
        await prefs.remove(lastModifiedKey);
      }

      dev.log('[DatabaseSync] $label: Database successfully synchronized & cached.');
      return true;
    } catch (e, stack) {
      dev.log('[DatabaseSync] $label sync failed: $e', stackTrace: stack);
      try {
        final tempFile = await _localFile(tempFileName);
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
      } catch (_) {}
      return false;
    }
  }

  /// Load and parse both site indices from local files, merge and deduplicate.
  /// Returns the combined list of ManifestItems (cached in memory after first load).
  /// On first launch (no cached files), falls back to bundled asset seed files.
  Future<List<ManifestItem>> loadLocalIndex() {
    if (_cachedItems != null) {
      return Future.value(_cachedItems!);
    }
    if (_loadingIndexFuture != null) {
      return _loadingIndexFuture!;
    }
    _loadingIndexFuture = _doLoadLocalIndex().whenComplete(() {
      _loadingIndexFuture = null;
    });
    return _loadingIndexFuture!;
  }

  /// Fast O(1) lookup by TMDB ID using the in-memory parsed index.
  Future<ManifestItem?> getItemById(int tmdbId) async {
    if (_cachedById == null) {
      await loadLocalIndex();
    }
    return _cachedById?[tmdbId];
  }

  /// Fast O(1) lookup of source site subfolder ('streaming_links_sites/Rogmovies' or
  /// 'streaming_links_sites/Vegamovies') without reading 1.7MB JSON on the UI isolate.
  Future<String> getSubFolderForId(int tmdbId) async {
    if (_rogIds == null || _vegaIds == null) {
      await loadLocalIndex();
    }
    if (_rogIds?.contains(tmdbId) == true) {
      return 'streaming_links_sites/Rogmovies';
    }
    if (_vegaIds?.contains(tmdbId) == true) {
      return 'streaming_links_sites/Vegamovies';
    }
    return 'streaming_links_sites/Vegamovies';
  }

  Future<List<ManifestItem>> _doLoadLocalIndex() async {
    try {
      final rogFile = await _localFile(_rogFileName);
      final vegaFile = await _localFile(_vegaFileName);

      final existsResults = await Future.wait([
        rogFile.exists(),
        vegaFile.exists(),
      ]);
      final rogExists = existsResults[0];
      final vegaExists = existsResults[1];

      String? rogSeedJson;
      String? vegaSeedJson;

      // Only touch rootBundle if local file doesn't exist; existing local files
      // are read directly inside Isolate.run so multi-MB strings never allocate
      // on the UI isolate heap.
      if (!rogExists) {
        dev.log('[DatabaseSync] Rog local index not found — loading bundled seed.');
        try {
          rogSeedJson = await rootBundle.loadString('assets/rog_index.json');
        } catch (e) {
          dev.log('[DatabaseSync] Failed to load rog seed: $e');
        }
      }

      if (!vegaExists) {
        dev.log('[DatabaseSync] Vega local index not found — loading bundled seed.');
        try {
          vegaSeedJson = await rootBundle.loadString('assets/vega_index.json');
        } catch (e) {
          dev.log('[DatabaseSync] Failed to load vega seed: $e');
        }
      }

      if (!rogExists && rogSeedJson == null && !vegaExists && vegaSeedJson == null) {
        dev.log('[DatabaseSync] No index data available at all.');
        return [];
      }

      final payload = _DualIndexPayload(
        rogFilePath: rogExists ? rogFile.path : null,
        vegaFilePath: vegaExists ? vegaFile.path : null,
        rogJson: rogSeedJson,
        vegaJson: vegaSeedJson,
      );

      // Parse, merge, deduplicate, and pre-build O(1) lookup maps in background isolate
      final parsed = await Isolate.run(() => _parseMergeIndicesIsolate(payload));

      _cachedItems = parsed.items;
      _rogIds = parsed.rogIds;
      _vegaIds = parsed.vegaIds;
      _cachedById = parsed.byId;
      _cachedByStringId = parsed.byStringId;
      _cachedTitleIndex = parsed.titleIndex;

      dev.log('[DatabaseSync] Loaded ${parsed.items.length} items (merged & indexed off-thread).');
      return parsed.items;
    } catch (e, stack) {
      dev.log('[DatabaseSync] Failed to load local database: $e', stackTrace: stack);
      return [];
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 3rd Party Hosted Index — Download, Cache, Load (DEACTIVATED)
  // ═══════════════════════════════════════════════════════════════════════════

  Future<File> get _thirdPartyFile async {
    final dirPath = await _resolveDocsDirPath();
    return File('$dirPath/$_thirdPartyFileName');
  }

  Future<bool> hasLocal3rdPartyIndex() async {
    final file = await _thirdPartyFile;
    return await file.exists();
  }

  /// Sync the 3rd party hosted index from GitHub.
  /// DEACTIVATED — 3rd party index is no longer used. Kept for future reactivation.
  Future<bool> sync3rdPartyIndex() {
    dev.log('[DatabaseSync] 3rd party sync DEACTIVATED — skipping.');
    return Future.value(true);
  }

  /// Load and parse the 3rd party index from local cache.
  /// DEACTIVATED — 3rd party index is no longer used. Kept for future reactivation.
  Future<List<ManifestItem>> load3rdPartyIndex() async {
    dev.log('[DatabaseSync] 3rd party load DEACTIVATED — returning empty list.');
    return [];
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // Top 5 / Top 10 Curated Picks — Fetch from GitHub, Cache Locally
  // ═══════════════════════════════════════════════════════════════════════════

  static const String _githubApiBase =
      'https://api.github.com/repos/aadil12347/DanieWatch_Apk_Database/contents';
  static const String _top5CacheFile = 'top_picks_5.json';
  static const String _top10CacheFile = 'top_picks_10.json';

  Future<File> _topPicksFile(String folder) async {
    final dirPath = await _resolveDocsDirPath();
    final fileName = folder == 'Top 5' ? _top5CacheFile : _top10CacheFile;
    return File('$dirPath/$fileName');
  }

  /// Sync both Top 5 and Top 10 curated picks from GitHub.
  /// Returns true if at least one succeeded.
  Future<bool> syncTopPicks() async {
    final results = await Future.wait([
      _syncTopPicksFolder('Top 5'),
      _syncTopPicksFolder('Top 10'),
    ]);
    return results[0] || results[1];
  }

  /// Fetch a Top N folder from GitHub API, download each numbered JSON file,
  /// extract tmdb_id, and cache as {position: tmdb_id} map.
  Future<bool> _syncTopPicksFolder(String folder) async {
    try {
      dev.log('[DatabaseSync] Syncing $folder curated picks...');

      final encodedFolder = Uri.encodeComponent(folder);
      final dirUrl = '$_githubApiBase/$encodedFolder';
      final dirResponse = await http.get(
        Uri.parse(dirUrl),
        headers: {'Accept': 'application/vnd.github.v3+json'},
      ).timeout(const Duration(seconds: 15));

      if (dirResponse.statusCode != 200) {
        dev.log('[DatabaseSync] $folder directory listing failed: ${dirResponse.statusCode}');
        return false;
      }

      final bodyStr = dirResponse.body;
      final fileEntries = await Isolate.run(() => _parseTopPicksDirIsolate(bodyStr));

      final cacheFile = await _topPicksFile(folder);
      if (fileEntries.isEmpty) {
        dev.log('[DatabaseSync] $folder folder is empty.');
        _topPicksCache[folder] = const {};
        await Isolate.run(() => File(cacheFile.path).writeAsStringSync('{}', flush: true));
        return true;
      }

      final Map<String, int> positionMap = {};
      final downloadFutures = <Future<void>>[
        for (final entry in fileEntries)
          _fetchTopPickFile(entry.$2, entry.$1, positionMap),
      ];

      await Future.wait(downloadFutures);

      final cachePath = cacheFile.path;
      final snapshotMap = Map<String, int>.from(positionMap);
      _topPicksCache[folder] = {
        for (final e in snapshotMap.entries) int.parse(e.key): e.value,
      };
      await Isolate.run(() {
        File(cachePath).writeAsStringSync(jsonEncode(snapshotMap), flush: true);
      });

      dev.log('[DatabaseSync] $folder synced: ${positionMap.length} curated picks cached.');
      return true;
    } catch (e, stack) {
      dev.log('[DatabaseSync] $folder sync failed: $e', stackTrace: stack);
      return false;
    }
  }

  /// Download a single top pick JSON file and extract its tmdb_id.
  Future<void> _fetchTopPickFile(
      String downloadUrl, int position, Map<String, int> positionMap) async {
    try {
      final response = await http
          .get(Uri.parse(downloadUrl))
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 200 && response.body.isNotEmpty) {
        final rawBody = response.body;
        final tmdbId = await Isolate.run(() {
          final data = jsonDecode(rawBody);
          if (data is Map) {
            final v = data['tmdb_id'];
            if (v is int && v > 0) return v;
          }
          return null;
        });
        if (tmdbId != null) {
          positionMap[position.toString()] = tmdbId;
        }
      }
    } catch (e) {
      dev.log('[DatabaseSync] Failed to fetch top pick at position $position: $e');
    }
  }

  /// Load cached Top N picks. Returns {position: tmdb_id} map.
  /// Position is 1-indexed (1 = first slot).
  Future<Map<int, int>> loadTopPicks(String folder) async {
    final memCached = _topPicksCache[folder];
    if (memCached != null) return memCached;

    try {
      final file = await _topPicksFile(folder);
      final filePath = file.path;
      final loaded = await Isolate.run(() {
        final f = File(filePath);
        if (!f.existsSync()) return <int, int>{};
        final raw = f.readAsStringSync();
        if (raw.isEmpty) return <int, int>{};
        final Map<String, dynamic> parsed = jsonDecode(raw) as Map<String, dynamic>;
        return parsed.map((key, value) => MapEntry(int.parse(key), (value as num).toInt()));
      });
      _topPicksCache[folder] = loaded;
      return loaded;
    } catch (e) {
      dev.log('[DatabaseSync] Failed to load $folder picks: $e');
      return {};
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// Isolate helpers — run in background threads to avoid blocking UI
// ═══════════════════════════════════════════════════════════════════════════════

class _DualIndexPayload {
  final String? rogFilePath;
  final String? vegaFilePath;
  final String? rogJson;
  final String? vegaJson;

  const _DualIndexPayload({
    this.rogFilePath,
    this.vegaFilePath,
    this.rogJson,
    this.vegaJson,
  });
}

List<(int, String)> _parseTopPicksDirIsolate(String body) {
  final decoded = jsonDecode(body);
  if (decoded is! List) return const [];
  final out = <(int, String)>[];
  for (final fileEntry in decoded) {
    if (fileEntry is! Map) continue;
    final name = fileEntry['name']?.toString() ?? '';
    final downloadUrl = fileEntry['download_url']?.toString();
    if (!name.endsWith('.json') || downloadUrl == null) continue;
    final pos = int.tryParse(name.substring(0, name.length - 5));
    if (pos != null) {
      out.add((pos, downloadUrl));
    }
  }
  return out;
}

bool _validateAndWriteIndexIsolate({
  required List<int> rawBytes,
  required String tempPath,
  required String localPath,
}) {
  final tempFile = File(tempPath);
  try {
    final rawJson = utf8.decode(rawBytes);
    if (!_validateIndexIsolate(rawJson)) {
      return false;
    }
    tempFile.writeAsBytesSync(rawBytes, flush: true);
    try {
      tempFile.renameSync(localPath);
    } catch (_) {
      tempFile.copySync(localPath);
      if (tempFile.existsSync()) {
        tempFile.deleteSync();
      }
    }
    return true;
  } catch (_) {
    try {
      if (tempFile.existsSync()) tempFile.deleteSync();
    } catch (_) {}
    return false;
  }
}

bool _validateIndexIsolate(String rawJson) {
  try {
    final parsed = jsonDecode(rawJson);
    if (parsed is! List) return false;
    if (parsed.isEmpty) return true;
    final first = parsed.first;
    if (first is! List) return false;
    if (first.length < 2) return false;
    return true;
  } catch (_) {
    return false;
  }
}

List<ManifestItem> _parseIndexIsolate(String rawJson) {
  try {
    final List<dynamic> parsedList = jsonDecode(rawJson) as List<dynamic>;
    return parsedList.map((e) {
      if (e is List) {
        return ManifestItem.fromArray(e);
      }
      if (e is Map<String, dynamic>) {
        return ManifestItem.fromJson(e);
      }
      throw FormatException('Unknown item format in database: $e');
    }).toList();
  } catch (e) {
    dev.log('[DatabaseSync Isolate] Parsing error: $e');
    return [];
  }
}

class _ParsedDualIndexResult {
  final List<ManifestItem> items;
  final Set<int> rogIds;
  final Set<int> vegaIds;
  final Map<int, ManifestItem> byId;
  final Map<String, ManifestItem> byStringId;
  final Map<String, ManifestItem> titleIndex;

  const _ParsedDualIndexResult({
    required this.items,
    required this.rogIds,
    required this.vegaIds,
    required this.byId,
    required this.byStringId,
    required this.titleIndex,
  });
}

_ParsedDualIndexResult _parseMergeIndicesIsolate(_DualIndexPayload payload) {
  try {
    String? rogJson = payload.rogJson;
    if (rogJson == null && payload.rogFilePath != null) {
      final f = File(payload.rogFilePath!);
      if (f.existsSync()) {
        rogJson = f.readAsStringSync();
      }
    }

    String? vegaJson = payload.vegaJson;
    if (vegaJson == null && payload.vegaFilePath != null) {
      final f = File(payload.vegaFilePath!);
      if (f.existsSync()) {
        vegaJson = f.readAsStringSync();
      }
    }

    final List<ManifestItem> rogItems =
        rogJson != null && rogJson.isNotEmpty ? _parseIndexIsolate(rogJson) : [];
    final List<ManifestItem> vegaItems =
        vegaJson != null && vegaJson.isNotEmpty ? _parseIndexIsolate(vegaJson) : [];

    final rogIds = <int>{for (final it in rogItems) it.id};
    final vegaIds = <int>{for (final it in vegaItems) it.id};

    final Map<String, ManifestItem> merged = {};

    for (final item in rogItems) {
      merged[item.deduplicationKey] = item;
    }

    for (final item in vegaItems) {
      final key = item.deduplicationKey;
      final existing = merged[key];
      if (existing != null) {
        final mergedLanguages = {...existing.language, ...item.language}.toList();
        final mergedGenres = {...existing.genres, ...item.genres}.toList();
        merged[key] = existing.copyWith(
          language: mergedLanguages,
          genres: mergedGenres,
        );
      } else {
        merged[key] = item;
      }
    }

    final result = List<ManifestItem>.unmodifiable(merged.values);
    final byId = <int, ManifestItem>{};
    final byStringId = <String, ManifestItem>{};
    final titleIndex = <String, ManifestItem>{};

    for (final item in result) {
      byId[item.id] = item;
      byStringId[item.id.toString()] = item;
      final clean = item.cleanTitle.toLowerCase().trim();
      if (clean.isNotEmpty) {
        titleIndex[clean] = item;
      }
    }

    return _ParsedDualIndexResult(
      items: result,
      rogIds: rogIds,
      vegaIds: vegaIds,
      byId: byId,
      byStringId: Map<String, ManifestItem>.unmodifiable(byStringId),
      titleIndex: Map<String, ManifestItem>.unmodifiable(titleIndex),
    );
  } catch (e) {
    dev.log('[DatabaseSync Isolate] Merge error: $e');
    return const _ParsedDualIndexResult(
      items: [],
      rogIds: {},
      vegaIds: {},
      byId: {},
      byStringId: {},
      titleIndex: {},
    );
  }
}
