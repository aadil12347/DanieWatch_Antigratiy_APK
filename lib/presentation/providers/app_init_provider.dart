import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/config/env.dart';
import '../../data/local/database.dart';
import '../../services/extraction/movie_site_scraper_service.dart';

/// Describes the current phase of app initialization.
enum InitPhase {
  pending,
  cacheClear,
  database,
  cache,
  supabase,
  ready,
}

/// State object for the initialization progress.
class AppInitState {
  final InitPhase phase;
  final String message;
  final double progress; // 0.0 to 1.0
  final bool isComplete;

  const AppInitState({
    this.phase = InitPhase.pending,
    this.message = 'Starting up…',
    this.progress = 0.0,
    this.isComplete = false,
  });

  AppInitState copyWith({
    InitPhase? phase,
    String? message,
    double? progress,
    bool? isComplete,
  }) =>
      AppInitState(
        phase: phase ?? this.phase,
        message: message ?? this.message,
        progress: progress ?? this.progress,
        isComplete: isComplete ?? this.isComplete,
      );
}

/// Key used to track the last app version that ran — for cache invalidation.
const _lastVersionKey = 'daniewatch_last_app_version';

Future<void>? _cachePrepFuture;
bool _cachePrepDone = false;

/// Deduplicated version-check + disk-cache warm-up shared between [appInitProvider]
/// and [homeSectionsProvider] so version invalidation never races disk-cache reads
/// and startup only warms disk cache once.
Future<void> ensureAppCachesPrepared() {
  if (_cachePrepDone) return Future.value();
  if (_cachePrepFuture != null) return _cachePrepFuture!;
  _cachePrepFuture = _doEnsureAppCachesPrepared().whenComplete(() {
    _cachePrepFuture = null;
  });
  return _cachePrepFuture!;
}

Future<void> _doEnsureAppCachesPrepared() async {
  final sw = Stopwatch()..start();

  bool cacheCleared = false;
  try {
    final prefs = await SharedPreferences.getInstance();
    final lastVersion = prefs.getString(_lastVersionKey);
    final currentVersion = Env.appVersion;

    if (lastVersion == null || lastVersion != currentVersion) {
      debugPrint('[AppInit] 🔄 Version changed ($lastVersion → $currentVersion) — clearing old caches');
      await MovieSiteScraperService.instance.clearDiskCache();
      MovieSiteScraperService.instance.clearCache();
      cacheCleared = true;
      await prefs.setString(_lastVersionKey, currentVersion);
    }
  } catch (e) {
    debugPrint('[AppInit] ⚠️ Version check error: $e');
  }

  try {
    await AppDatabase.instance.initialize();
    if (cacheCleared) {
      try {
        await AppDatabase.instance.db.delete('tmdb_cache');
      } catch (e) {
        debugPrint('[AppInit] ⚠️ TMDB cache clear error: $e');
      }
    }
  } catch (e) {
    debugPrint('[AppInit] ⚠️ Database init error: $e');
  }

  try {
    await MovieSiteScraperService.instance.loadDiskCache();
  } catch (e) {
    debugPrint('[AppInit] ⚠️ Disk cache load error: $e');
  }

  _cachePrepDone = true;
  sw.stop();
  debugPrint('[AppInit] 🚀 Cache & DB preparation complete in ${sw.elapsedMilliseconds}ms');
}

/// StreamProvider that performs app initialization.
///
/// SHELL-FIRST: Yields `isComplete = true` IMMEDIATELY so the UI renders
/// without waiting. Background preparation is deduplicated via [ensureAppCachesPrepared].
final appInitProvider = StreamProvider<AppInitState>((ref) async* {
  yield const AppInitState(
    phase: InitPhase.ready,
    message: 'Ready!',
    progress: 1.0,
    isComplete: true,
  );

  unawaited(ensureAppCachesPrepared());
});

/// Simple boolean shortcut: true when initialization is fully complete.
final appInitCompleteProvider = Provider<bool>((ref) {
  final state = ref.watch(appInitProvider);
  return state.valueOrNull?.isComplete ?? false;
});
