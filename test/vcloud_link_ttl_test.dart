import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:daniewatch_app/data/local/database.dart';
import 'package:daniewatch_app/data/local/download_manager.dart';
import 'package:daniewatch_app/presentation/providers/playback_settings_provider.dart';
import 'package:daniewatch_app/presentation/providers/watch_history_provider.dart';
import 'package:daniewatch_app/presentation/widgets/continue_watching_row.dart';
import 'package:daniewatch_app/services/hls_downloader_service.dart';

/// Lightweight in-memory `Database` fake so `AppDatabase` SQLite methods
/// (`_ensureContinueWatchingSchema`, `upsertContinueWatching`,
/// `clearContinueWatchingPlayUrl`, `updateContinueWatchingPlayUrl`,
/// `purgeExpiredContinueWatchingPlayUrls`) execute deterministically on Windows
/// desktop `flutter test` without native Android SQLite binaries.
class _InMemoryContinueWatchingDb implements Database {
  bool _open = true;
  final Set<String> schemaColumns = {
    'tmdb_id',
    'media_type',
    'title',
    'poster_path',
    'backdrop_path',
    'thumbnail_path',
    'season',
    'episode',
    'episode_title',
    'play_url',
    'progress_seconds',
    'total_seconds',
    'updated_at',
  };

  final Map<String, Map<String, Object?>> rows = {};
  final List<String> executedStatements = [];

  String _key(Object? tmdbId, Object? mediaType) => '$tmdbId|$mediaType';

  @override
  bool get isOpen => _open;

  @override
  Future<void> close() async {
    _open = false;
  }

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) async {
    executedStatements.add(sql);
    final alterMatch = RegExp(
      r'ALTER\s+TABLE\s+continue_watching\s+ADD\s+COLUMN\s+(\w+)',
      caseSensitive: false,
    ).firstMatch(sql);
    if (alterMatch != null) {
      schemaColumns.add(alterMatch.group(1)!.toLowerCase());
    }
  }

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async {
    if (sql.toLowerCase().contains('pragma table_info(continue_watching)')) {
      return [
        for (final col in schemaColumns) {'name': col}
      ];
    }
    return const [];
  }

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    if (table == 'continue_watching') {
      rows[_key(values['tmdb_id'], values['media_type'])] =
          Map<String, Object?>.from(values);
    }
    return 1;
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async {
    if (table != 'continue_watching') return const [];
    var list = rows.values.map((e) => Map<String, Object?>.from(e)).toList();
    if (where != null &&
        where.contains('tmdb_id = ? AND media_type = ?') &&
        whereArgs != null &&
        whereArgs.length >= 2) {
      list = list
          .where((r) =>
              r['tmdb_id'] == whereArgs[0] && r['media_type'] == whereArgs[1])
          .toList();
    }
    list.sort((a, b) =>
        ((b['updated_at'] as int?) ?? 0).compareTo((a['updated_at'] as int?) ?? 0));
    if (limit != null && list.length > limit) {
      list = list.take(limit).toList();
    }
    return list;
  }

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    if (table != 'continue_watching' ||
        whereArgs == null ||
        whereArgs.length < 3) {
      return 0;
    }
    final tmdbId = whereArgs[0];
    final type1 = whereArgs[1];
    final type2 = whereArgs[2];
    int count = 0;
    for (final row in rows.values) {
      if (row['tmdb_id'] == tmdbId &&
          (row['media_type'] == type1 || row['media_type'] == type2)) {
        row.addAll(values);
        count++;
      }
    }
    return count;
  }

  @override
  Future<int> rawUpdate(String sql, [List<Object?>? arguments]) async {
    final sqlLower = sql.toLowerCase();
    if (sqlLower.contains('update continue_watching') &&
        arguments != null &&
        arguments.length >= 2) {
      final nowMs = (arguments[0] as num).toInt();
      final ttlMs = (arguments[1] as num).toInt();
      int count = 0;
      for (final row in rows.values) {
        final mType = row['media_type']?.toString() ?? '';
        final pUrl = row['play_url']?.toString();
        final savedAt = (row['play_url_saved_at'] as num?)?.toInt() ?? 0;
        if (mType != 'offline' &&
            pUrl != null &&
            (pUrl.startsWith('http://') || pUrl.startsWith('https://')) &&
            (nowMs - savedAt) >= ttlMs) {
          row['play_url'] = null;
          row['play_url_saved_at'] = null;
          count++;
        }
      }
      return count;
    }
    return 0;
  }

  @override
  Future<int> delete(
    String table, {
    String? where,
    List<Object?>? whereArgs,
  }) async {
    if (table == 'continue_watching') {
      if (where == null) {
        final c = rows.length;
        rows.clear();
        return c;
      }
      rows.removeWhere((_, r) => r['tmdb_id'] == whereArgs?.first);
      return 1;
    }
    return 0;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Continue Watching 1-Hour Direct Link TTL & VCloud Re-Extraction', () {
    late _InMemoryContinueWatchingDb mockDb;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      mockDb = _InMemoryContinueWatchingDb();
      AppDatabase.instance.setDatabaseForTesting(mockDb);
      // Verify idempotent v6 migration adds vcloud_url, play_url_saved_at, preferred_quality
      await AppDatabase.instance.ensureSchemaForTesting(mockDb);
    });

    tearDown(() async {
      AppDatabase.instance.setDatabaseForTesting(null);
    });

    test(
        'migrates v6 columns, reuses direct playUrl within < 1 hour, and purges + re-extracts via VCloud at >= 1 hour',
        () async {
      expect(mockDb.schemaColumns, contains('vcloud_url'));
      expect(mockDb.schemaColumns, contains('play_url_saved_at'));
      expect(mockDb.schemaColumns, contains('preferred_quality'));

      int fakeNowMs = 1700000000000;
      int vcloudExtractCalls = 0;

      final notifier = WatchHistoryNotifier(
        clock: () => fakeNowMs,
        enablePeriodicExpiryCheck: false,
        vcloudExtractorOverride: (vcloudUrl) async {
          vcloudExtractCalls++;
          expect(vcloudUrl, equals('https://vcloud.fit/abc123'));
          return {
            'Server 1': 'https://fsl.cdn.example/refreshed_720p.mkv?token=s1',
            'Server 2': 'https://fslv2.cdn.example/refreshed_720p.mkv?token=s2',
            'Server 3': 'https://gpdl.hubcloud.example/10gbps_blocked.mkv',
          };
        },
        resolutionMapFetcherOverride: ({
          required int tmdbId,
          required String mediaType,
          required String title,
          int? season,
          int? episode,
        }) async =>
            const {'720p': 'https://vcloud.fit/abc123'},
      );
      addTearDown(notifier.dispose);
      await notifier.ensureLoaded();

      // 1. Save watch progress with BOTH permanent vcloudUrl and extracted direct playUrl
      await notifier.saveProgress(
        WatchHistoryItem(
          tmdbId: 550,
          mediaType: 'movie',
          title: 'Fight Club',
          currentTime: 125.0,
          duration: 8340.0,
          vcloudUrl: 'https://vcloud.fit/abc123',
          playUrl: 'https://fslv2.cdn.example/initial_720p.mkv?token=init',
          playUrlSavedAt: fakeNowMs,
          preferredQuality: '720p',
          timestamp: fakeNowMs,
        ),
      );

      expect(notifier.state, hasLength(1));
      expect(
        notifier.state.single.playUrl,
        equals('https://fslv2.cdn.example/initial_720p.mkv?token=init'),
      );
      expect(
        notifier.state.single.vcloudUrl,
        equals('https://vcloud.fit/abc123'),
      );
      expect(
        mockDb.rows['550|movie']?['vcloud_url'],
        equals('https://vcloud.fit/abc123'),
      );
      expect(
        mockDb.rows['550|movie']?['play_url'],
        equals('https://fslv2.cdn.example/initial_720p.mkv?token=init'),
      );

      // 2. Advance 59m 59.999s (3,599,999 ms < 1 hour): direct link MUST be reused!
      fakeNowMs += 3599999;
      final purgedBefore1h = await notifier.purgeExpiredDirectLinks();
      expect(purgedBefore1h, equals(0));
      expect(
        notifier.state.single.hasValidDirectPlayUrl(nowMs: fakeNowMs),
        isTrue,
      );

      final reusedUrl = await notifier.resolveOrExtractPlayUrl(
        notifier.state.single,
        preferredQuality: DefaultWatchQuality.p720,
      );
      expect(
        reusedUrl,
        equals('https://fslv2.cdn.example/initial_720p.mkv?token=init'),
      );
      expect(vcloudExtractCalls, equals(0));

      // 3. Advance +1 ms to exact 1-hour boundary (3,600,000 ms >= 1 hour):
      //    play_url MUST be actively cleared in memory AND SQLite while vcloud_url stays intact!
      fakeNowMs += 1;
      final purgedAt1h = await notifier.purgeExpiredDirectLinks();
      expect(purgedAt1h, equals(1));
      expect(notifier.state.single.playUrl, isNull);
      expect(notifier.state.single.playUrlSavedAt, isNull);
      expect(
        notifier.state.single.vcloudUrl,
        equals('https://vcloud.fit/abc123'),
      );
      expect(mockDb.rows['550|movie']?['play_url'], isNull);
      expect(
        mockDb.rows['550|movie']?['vcloud_url'],
        equals('https://vcloud.fit/abc123'),
      );

      // 4. Playing from Continue Watching triggers VCloudExtractor on saved vcloudUrl,
      //    prefers FSLv2 (Server 2) > FSL (Server 1), persists fresh play_url + timestamp,
      //    and computes 3s reverse resume!
      final refreshedUrl = await notifier.resolveOrExtractPlayUrl(
        notifier.state.single,
        preferredQuality: DefaultWatchQuality.p720,
      );
      expect(vcloudExtractCalls, equals(1));
      expect(
        refreshedUrl,
        equals('https://fslv2.cdn.example/refreshed_720p.mkv?token=s2'),
      );
      expect(
        notifier.state.single.playUrl,
        equals('https://fslv2.cdn.example/refreshed_720p.mkv?token=s2'),
      );
      expect(notifier.state.single.playUrlSavedAt, equals(fakeNowMs));
      expect(
        mockDb.rows['550|movie']?['play_url'],
        equals('https://fslv2.cdn.example/refreshed_720p.mkv?token=s2'),
      );
      expect(
        mockDb.rows['550|movie']?['play_url_saved_at'],
        equals(fakeNowMs),
      );
      expect(notifier.state.single.resumeStartSeconds, closeTo(122.0, 0.001));
    });

    test('offline local file entries never expire after 1 hour', () async {
      int fakeNowMs = 1700000000000;
      final notifier = WatchHistoryNotifier(
        clock: () => fakeNowMs,
        enablePeriodicExpiryCheck: false,
      );
      addTearDown(notifier.dispose);
      await notifier.ensureLoaded();

      await notifier.saveProgress(
        WatchHistoryItem(
          tmdbId: 999,
          mediaType: 'offline',
          title: 'Local Movie',
          currentTime: 60.0,
          duration: 3600.0,
          playUrl: '/storage/emulated/0/Download/Local_Movie.mp4',
          playUrlSavedAt: fakeNowMs,
          timestamp: fakeNowMs,
        ),
      );

      // Advance 24 hours
      fakeNowMs += 24 * 3600 * 1000;
      final purged = await notifier.purgeExpiredDirectLinks();
      expect(purged, equals(0));
      expect(
        notifier.state.single.playUrl,
        equals('/storage/emulated/0/Download/Local_Movie.mp4'),
      );
    });

    testWidgets(
        'ContinueWatchingRow renders unobstructed thumbnail WITHOUT centered play icon',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      final notifier = WatchHistoryNotifier(enablePeriodicExpiryCheck: false);
      await notifier.ensureLoaded();
      await notifier.saveProgress(
        WatchHistoryItem(
          tmdbId: 1396,
          mediaType: 'tv',
          title: 'Breaking Bad',
          season: 1,
          episode: 2,
          currentTime: 600.0,
          duration: 2700.0,
          vcloudUrl: 'https://vcloud.fit/bb_s01e02',
          playUrl: 'https://fslv2.cdn.example/bb_s01e02.mkv',
          playUrlSavedAt: DateTime.now().millisecondsSinceEpoch,
          timestamp: DateTime.now().millisecondsSinceEpoch,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            watchHistoryProvider.overrideWith((_) => notifier),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: ContinueWatchingRow(),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Continue Watching'), findsOneWidget);
      expect(find.text('Breaking Bad'), findsOneWidget);
      expect(find.text('S01 · E02'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      // Centered play icon / disc must be completely absent so frame is 100% unobstructed!
      expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
      expect(find.byIcon(Icons.play_circle_fill_rounded), findsNothing);
    });
  });

  group('Downloads 1-Hour Direct Link TTL, VCloud Refresh & Byte-Offset Resume',
      () {
    tearDown(() {
      DownloadManager.instance.resetTestingOverrides();
    });

    test(
        'DownloadItem persists vcloudUrl + directUrlSavedAt, reuses < 1h link, and purges + re-extracts at >= 1h',
        () async {
      SharedPreferences.setMockInitialValues({});
      int fakeNowMs = 1700000000000;
      int vcloudCalls = 0;
      final launchedUrls = <String>[];
      final launchedReplaceFlags = <bool>[];

      final dlItem = DownloadItem(
        id: 'dl_101',
        url: 'https://fslv2.cdn.example/movie_initial.mkv?token=old',
        vcloudUrl: 'https://vcloud.fit/movie_1080p',
        directUrlSavedAt: fakeNowMs,
        urlObtainedAt: DateTime.fromMillisecondsSinceEpoch(fakeNowMs),
        title: 'Inception 1080p DanieWatch',
        season: 0,
        episode: 0,
        fileExtension: '.mkv',
        status: DownloadStatus.paused,
        progress: 0.45,
        totalBytes: 1000000000,
        downloadedBytes: 450000000,
        qualityLabel: '1080p',
        tmdbId: 27205,
        mediaType: 'movie',
      );

      // Verify JSON round-trip preserves vcloudUrl & directUrlSavedAt
      final roundTrip = DownloadItem.fromJson(dlItem.toJson());
      expect(roundTrip.vcloudUrl, equals('https://vcloud.fit/movie_1080p'));
      expect(roundTrip.directUrlSavedAt, equals(fakeNowMs));
      expect(roundTrip.downloadedBytes, equals(450000000));

      await DownloadManager.instance.seedForTesting(
        [dlItem],
        testClock: () => fakeNowMs,
        testVcloudExtractor: (rawVcloud) async {
          vcloudCalls++;
          expect(rawVcloud, equals('https://vcloud.fit/movie_1080p'));
          return {
            'Server 1': 'https://fsl.cdn.example/movie_fresh_s1.mkv?token=new1',
            'Server 2':
                'https://fslv2.cdn.example/movie_fresh_s2.mkv?token=new2',
          };
        },
        testLauncher: (item, {bool replaceExisting = false}) async {
          launchedUrls.add(item.url);
          launchedReplaceFlags.add(replaceExisting);
        },
      );

      // 1. At +30 min (< 1 hour): direct URL is reused without VCloud re-extraction
      fakeNowMs += 30 * 60 * 1000;
      expect(await DownloadManager.instance.purgeExpiredDirectLinks(), equals(0));
      await DownloadManager.instance.resumeDownload('dl_101');
      expect(vcloudCalls, equals(0));
      expect(
        launchedUrls.last,
        equals('https://fslv2.cdn.example/movie_initial.mkv?token=old'),
      );
      expect(dlItem.downloadedBytes, equals(450000000));

      // Pause again and advance past 1 hour total (>= 3,600,000 ms from initial save)
      dlItem.status = DownloadStatus.paused;
      fakeNowMs += 30 * 60 * 1000; // Now exactly +3,600,000 ms (1 hour)

      // 2. 1-hour purge clears direct URL while preserving vcloudUrl & downloadedBytes!
      final purged = await DownloadManager.instance.purgeExpiredDirectLinks();
      expect(purged, equals(1));
      expect(dlItem.url, isEmpty);
      expect(dlItem.directUrlSavedAt, isNull);
      expect(dlItem.vcloudUrl, equals('https://vcloud.fit/movie_1080p'));
      expect(dlItem.downloadedBytes, equals(450000000));
      expect(dlItem.progress, closeTo(0.45, 0.001));

      // 3. Resuming triggers VCloudExtractor, prefers FSLv2 > FSL, sets fresh 1h timestamp,
      //    and launches with replaceExisting=true while keeping 450MB progress intact!
      await DownloadManager.instance.resumeDownload('dl_101');
      expect(vcloudCalls, equals(1));
      expect(
        dlItem.url,
        equals('https://fslv2.cdn.example/movie_fresh_s2.mkv?token=new2'),
      );
      expect(dlItem.directUrlSavedAt, equals(fakeNowMs));
      expect(dlItem.downloadedBytes, equals(450000000));
      expect(
        launchedUrls.last,
        equals('https://fslv2.cdn.example/movie_fresh_s2.mkv?token=new2'),
      );
      expect(launchedReplaceFlags.last, isTrue);
    });

    test(
        'HlsDownloaderService signals onLinkExpired on HTTP 401/403/404/410 and resumes from partial .part byte offset via Range header',
        () async {
      // Allow real loopback 127.0.0.1 HTTP socket inside TestWidgetsFlutterBinding
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() {
        HttpOverrides.global = prevOverrides;
      });

      expect(HlsDownloaderService.isExpiredStatusCode(401), isTrue);
      expect(HlsDownloaderService.isExpiredStatusCode(403), isTrue);
      expect(HlsDownloaderService.isExpiredStatusCode(404), isTrue);
      expect(HlsDownloaderService.isExpiredStatusCode(410), isTrue);
      expect(HlsDownloaderService.isExpiredStatusCode(200), isFalse);

      final fullPayload = Uint8List.fromList(
        List<int>.generate(4096, (i) => i % 251),
      );
      String? observedRangeHeader;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        if (req.uri.path == '/expired.mkv') {
          req.response.statusCode = HttpStatus.gone; // HTTP 410 Gone
          await req.response.close();
          return;
        }
        if (req.uri.path == '/fresh_fslv2.mkv') {
          final range = req.headers.value(HttpHeaders.rangeHeader);
          observedRangeHeader = range;
          if (range != null && range.startsWith('bytes=')) {
            final start = int.parse(
              range.substring('bytes='.length).split('-').first,
            );
            final slice = fullPayload.sublist(start);
            req.response.statusCode = HttpStatus.partialContent; // 206
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-${fullPayload.length - 1}/${fullPayload.length}',
            );
            req.response.headers.contentLength = slice.length;
            req.response.add(slice);
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentLength = fullPayload.length;
          req.response.add(fullPayload);
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final tempDir = await Directory.systemTemp.createTemp('cw_dl_range_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final outputPath = '${tempDir.path}/sample_video.mkv';
      final partFile = File('$outputPath.part');
      // Seed existing 2,048-byte partial download
      await partFile.writeAsBytes(fullPayload.sublist(0, 2048), flush: true);

      final baseUrl = 'http://127.0.0.1:${server.port}';

      // Step 1: Attempt resume against expired link (HTTP 410) -> must fire onLinkExpired
      // and leave the 2,048-byte .part file intact!
      String? expiredSignal;
      final dl1 = HlsDownloaderService()
        ..onLinkExpired = (err) {
          expiredSignal = err;
        };
      await dl1.startDownload(
        videoM3u8Url: '$baseUrl/expired.mkv',
        saveDirectory: '${tempDir.path}/.direct_sample',
        outputMp4Path: outputPath,
      );

      expect(expiredSignal, isNotNull);
      expect(expiredSignal, contains('410'));
      expect(await partFile.exists(), isTrue);
      expect(await partFile.length(), equals(2048));

      // Step 2: Resume with freshly re-extracted FSLv2 URL -> must send `Range: bytes=2048-`
      // and assemble the exact 4,096-byte output file!
      String? completedPath;
      final dl2 = HlsDownloaderService()
        ..onComplete = (p) {
          completedPath = p;
        };
      await dl2.startDownload(
        videoM3u8Url: '$baseUrl/fresh_fslv2.mkv',
        saveDirectory: '${tempDir.path}/.direct_sample',
        outputMp4Path: outputPath,
      );

      expect(observedRangeHeader, equals('bytes=2048-'));
      expect(completedPath, equals(outputPath));
      final finalBytes = await File(outputPath).readAsBytes();
      expect(finalBytes.length, equals(4096));
      expect(finalBytes, equals(fullPayload));
    });
  });
}
