import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_native_splash/flutter_native_splash.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'core/config/env.dart';
import 'data/local/database.dart';
import 'data/local/download_manager.dart';
import 'core/utils/restart_widget.dart';
import 'pip/pip_controller.dart';
import 'core/services/notification_service.dart';
import 'core/services/deep_link_service.dart';
import 'core/services/app_update_service.dart';
import 'services/extraction/movie_site_scraper_service.dart';
import 'services/extraction/dynamic_urls.dart';

/// Global completer so splash/router can await Supabase readiness.
final Completer<void> supabaseReady = Completer<void>();

/// Synchronous session heuristic read during startup (before Supabase init).
/// Set to true after first successful login, cleared on logout.
bool hasPersistedSession = false;

Future<void> main() async {
  WidgetsBinding widgetsBinding = WidgetsFlutterBinding.ensureInitialized();
  FlutterNativeSplash.preserve(widgetsBinding: widgetsBinding);

  // PERF: Image cache sized to 120MB (350 entries) to balance smooth 120 FPS scrolling with OOM protection
  PaintingBinding.instance.imageCache.maximumSizeBytes = 120 << 20; // 120 MB
  PaintingBinding.instance.imageCache.maximumSize = 350;

  try {
    // Validate environment variables (warns if missing without terminating)
    Env.validate();

    // Override the default release-mode blank screen error behavior.
    // Raw exception text is only shown in debug builds; release users get a
    // friendly, overflow-safe message (no network fonts inside an error widget).
    ErrorWidget.builder = (FlutterErrorDetails details) {
      debugPrint('----------------------------------------');
      debugPrint('CRITICAL UI BUILD ERROR DETECTED');
      debugPrint('Exception: ${details.exception}');
      debugPrint('Stack Trace: \n${details.stack}');
      debugPrint('----------------------------------------');

      return Material(
        color: const Color(0xFF0F0F0F),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16.0),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline_rounded, color: Color(0xFFFF3B30), size: 40),
                  const SizedBox(height: 12),
                  const Text(
                    'Something went wrong',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white),
                  ),
                  if (kDebugMode) ...[
                    const SizedBox(height: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 320),
                      child: Text(
                        details.exception.toString(),
                        style: const TextStyle(fontSize: 13, color: Colors.white60),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    };

    // System styling (synchronous / non-blocking)
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);

    SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.immersiveSticky,
      overlays: [],
    );

    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: Color(0xFF0A0A0A),
        systemNavigationBarIconBrightness: Brightness.light,
      ),
    );

    // ── PHASE 1: ONLY instant local work before UI (<100ms) ──────────────
    // Read session flag synchronously so we know whether to skip splash.
    // PERF: Database init and disk cache are NO LONGER blocking here.
    // They are deferred to appInitProvider which runs post-UI with progress.
    final prefs = await SharedPreferences.getInstance();
    hasPersistedSession = prefs.getBool('has_session') ?? false;

    // Fast local dynamic URLs init (<1ms)
    DynamicUrls.instance.initFromPrefs(prefs);

    await Env.loadAppVersion();

    // Fast local database init (<15ms) — guarantees all local SQLite tables (watchlist, continue watching)
    // are immediately available when providers build without race conditions
    try {
      await AppDatabase.instance.initialize();
      debugPrint('[Startup] ✅ SQLite Database initialized');
    } catch (e) {
      debugPrint('[Startup] ⚠️ SQLite Database init error: $e');
    }

    // Supabase MUST be initialized before runApp: many providers (admin, support,
    // auth, watchlist) touch `Supabase.instance.client` as soon as the shell builds.
    // Initialization only restores the persisted session from local storage, so it
    // is fast and works offline. A timeout guards against pathological hangs; if it
    // fires, initialization keeps running and `supabaseReady` completes later.
    await _initSupabase(prefs);

    runApp(
      const RestartWidget(
        child: ProviderScope(
          child: DanieWatchApp(),
        ),
      ),
    );

    // ── PHASE 2: 4-Tier Staggered Boot Ladder ───────────────────────────
    // Stagger services into execution tiers so the UI renders at 120 FPS
    // before any background network, IPC, or heavy engine setup begins.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Remove native splash smoothly once the first Flutter frame is painted
      FlutterNativeSplash.remove();

      // ── Tier 2 (right after first frame): services that must catch cold-start
      // intents (deep links, notification taps) and PiP wiring. These are cheap
      // channel registrations, so they no longer wait 5 seconds.
      try {
        PipController.instance.init();
      } catch (e) {
        debugPrint('[Startup:Tier2] PipController init error: $e');
      }
      try {
        DeepLinkService.instance.initialize();
      } catch (e) {
        debugPrint('[Startup:Tier2] DeepLinkService init error: $e');
      }
      try {
        NotificationService.instance.initialize();
      } catch (e) {
        debugPrint('[Startup:Tier2] NotificationService init error: $e');
      }
      supabaseReady.future.then((_) {
        try {
          DynamicUrls.instance.syncFromSupabase();
        } catch (e) {
          debugPrint('[Startup:Tier2] DynamicUrls sync error: $e');
        }
      });

      // ── Tier 3 (2.0s delay): Non-Critical Background Services Idle Queue ─
      Future.delayed(const Duration(milliseconds: 2000), () async {
        debugPrint('[Startup:Tier3] 🚀 Starting background services idle queue...');
        try {
          DownloadManager.instance.initialize();
        } catch (e) {
          debugPrint('[Startup:Tier3] DownloadManager init error: $e');
        }
        try {
          AppUpdateService.instance.cleanupIfNeeded();
        } catch (e) {
          debugPrint('[Startup:Tier3] AppUpdateService init error: $e');
        }
        try {
          MovieSiteScraperService.instance.fetchLiveTotalPages();
        } catch (e) {
          debugPrint('[Startup:Tier3] Scraper init error: $e');
        }
      });
    });
  } catch (e, stackTrace) {
    // Ensure splash is removed even on failure to show error UI
    FlutterNativeSplash.remove();

    runApp(
      MaterialApp(
        home: Scaffold(
          backgroundColor: Colors.red[900],
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Failed to Initialize App',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 24,
                          fontWeight: FontWeight.bold)),
                  const SizedBox(height: 16),
                  Text(kDebugMode ? e.toString() : 'Please restart the app. If the problem continues, reinstall the latest version.',
                      style:
                          const TextStyle(color: Colors.white, fontSize: 16)),
                  if (kDebugMode) ...[
                    const SizedBox(height: 16),
                    Text(stackTrace.toString(),
                        style:
                            const TextStyle(color: Colors.white70, fontSize: 12)),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Initializes Supabase before the first frame.
///
/// Session restore is local-only, so this normally completes in a few ms.
/// `supabaseReady` is completed whenever initialization finishes (success or
/// failure) so code that awaits it never hangs. `hasPersistedSession` is then
/// corrected from the *real* restored session instead of the cached pref flag.
Future<void> _initSupabase(SharedPreferences prefs) async {
  final init = Supabase.initialize(
    url: Env.supabaseUrl,
    anonKey: Env.supabaseAnonKey,
  ).then((_) {
    final user = Supabase.instance.client.auth.currentUser;
    hasPersistedSession = user != null;
    prefs.setBool('has_session', user != null);
    debugPrint('[Startup] ✅ Supabase ready (session: ${user != null})');
  }).catchError((Object e) {
    debugPrint('[Startup] ⚠️ Supabase init error: $e');
  }).whenComplete(() {
    if (!supabaseReady.isCompleted) supabaseReady.complete();
  });

  try {
    await init.timeout(const Duration(seconds: 4));
  } on TimeoutException {
    debugPrint('[Startup] ⚠️ Supabase init still running after 4s — continuing with cached session flag');
  }
}
