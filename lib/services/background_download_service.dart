import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:native_muxer/native_muxer.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'hls_downloader_service.dart';
import '../core/utils/error_sanitizer.dart';
// WakeLock removed — the foreground service already keeps the CPU alive.
// WakelockPlus was redundantly keeping the SCREEN on during background downloads.
import 'package:echo_wifi_lock/echo_wifi_lock.dart';

// ── Event/command constants (top-level so both isolates can use them) ──
const String _commandStart = 'startDownload';
const String _commandPause = 'pauseDownload';
const String _commandResume = 'resumeDownload';
const String _commandCancel = 'cancelDownload';
const String _eventProgress = 'progress';
const String _eventComplete = 'complete';
const String _eventError = 'error';
const String _eventConversionStarted = 'conversionStarted';
const String _eventMuxProgress = 'muxProgress';
const String _eventLinkExpired = 'linkExpired';

// ── Notification action routing ──
const String _notifActionEvent = 'onNotifAction';

// ── SharedPreferences key (must match download_manager.dart) ──
const String _downloadsKey = 'download_items';

// ── Foreground service notification ID ──
const int _foregroundNotifId = 888;

// ── Download notification channel ──
const String _downloadChannelId = 'download_progress_channel';
const String _downloadChannelName = 'Download Progress';
const String _downloadChannelDesc = 'Shows per-download progress with action buttons';

// ══════════════════════════════════════════════════════════════
//  TOP-LEVEL ENTRY POINTS  (required for background isolate)
// ══════════════════════════════════════════════════════════════

/// Called when a notification action button is tapped.
/// This runs in a SEPARATE background isolate — NOT the service isolate.
/// We bridge the gap by using FlutterBackgroundService().invoke() which
/// sends an IPC message to the running service isolate.
@pragma('vm:entry-point')
void notificationTapBackground(NotificationResponse response) {
  final actionId = response.actionId;
  final payload = response.payload; // This is the download item ID
  if (actionId == null || payload == null) return;

  debugPrint('🔔 Notification action: $actionId for download $payload');

  // Forward the action to the background service isolate via IPC
  FlutterBackgroundService().invoke(_notifActionEvent, {
    'action': actionId,
    'id': payload,
  });
}

@pragma('vm:entry-point')
Future<bool> _onIosBackground(ServiceInstance service) async {
  return true;
}

@pragma('vm:entry-point')
void _onStart(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();

  debugPrint('🟢 BackgroundService onStart() executing');

  if (service is AndroidServiceInstance) {
    // CRITICAL for Android 14+: Set as foreground service IMMEDIATELY
    // to avoid the 5-second crash window.
    service.setAsForegroundService();

    service.on('setAsForeground').listen((event) {
      service.setAsForegroundService();
    });

    service.on('setAsBackground').listen((event) {
      service.setAsBackgroundService();
    });
  }

  // ── Initialize flutter_local_notifications in the background isolate ──
  final notifPlugin = FlutterLocalNotificationsPlugin();
  const androidInit = AndroidInitializationSettings('@mipmap/launcher_icon');
  const initSettings = InitializationSettings(android: androidInit);

  await notifPlugin.initialize(
    initSettings,
    onDidReceiveNotificationResponse: (response) {
      // Foreground action tap inside this isolate — route the same way
      final actionId = response.actionId;
      final payload = response.payload;
      if (actionId != null && payload != null) {
        service.invoke(_notifActionEvent, {
          'action': actionId,
          'id': payload,
        });
      }
    },
    onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
  );

  // Create the download progress notification channel
  const channel = AndroidNotificationChannel(
    _downloadChannelId,
    _downloadChannelName,
    description: _downloadChannelDesc,
    importance: Importance.low,
    showBadge: false,
  );

  await notifPlugin
      .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(channel);

  debugPrint('🔔 Notification plugin initialized in background isolate');

  // ── State tracking ──
  final Map<String, HlsDownloaderService> downloaders = {};
  final Map<String, String> downloadUrls = {}; // id → active videoUrl
  final Map<String, String> downloadTitles = {}; // id → display title
  final Map<String, bool> downloadPausedState = {}; // id → isPaused
  final Map<String, int> downloadProgressPct = {}; // id → last 0..100 pct
  Timer? idleShutdownTimer;

  // Shared locks for background stability
  EchoWifiLock? wifiLock;
  try {
    wifiLock = EchoWifiLock();
  } catch (e) {
    debugPrint('⚠ WiFi lock init failed (non-fatal): $e');
  }

  // ── Helper: Generate unique notification ID from download item ID ──
  int notifIdForDownload(String itemId) {
    final ts = int.tryParse(itemId) ?? itemId.hashCode;
    return ts.abs() % 2147483647;
  }

  // ── Helper: Show/update per-download notification ──
  Future<void> showDownloadNotification({
    required String itemId,
    required String title,
    required int progressPct,
    required bool isPaused,
    String? speedText,
  }) async {
    final notifId = notifIdForDownload(itemId);

    // Build action buttons based on state
    final List<AndroidNotificationAction> actions = [];
    if (isPaused) {
      actions.add(const AndroidNotificationAction(
        'resume',
        '▶ Resume',
        showsUserInterface: false,
        cancelNotification: false,
      ));
    } else {
      actions.add(const AndroidNotificationAction(
        'pause',
        '⏸ Pause',
        showsUserInterface: false,
        cancelNotification: false,
      ));
    }
    actions.add(const AndroidNotificationAction(
      'cancel',
      '✕ Cancel',
      showsUserInterface: false,
      cancelNotification: false,
    ));

    final body = isPaused
        ? 'Paused — $progressPct%'
        : speedText != null && speedText.isNotEmpty
            ? '$progressPct% · $speedText'
            : '$progressPct%';

    final androidDetails = AndroidNotificationDetails(
      _downloadChannelId,
      _downloadChannelName,
      channelDescription: _downloadChannelDesc,
      importance: Importance.low,
      priority: Priority.low,
      ongoing: true,
      autoCancel: false,
      showProgress: true,
      maxProgress: 100,
      progress: progressPct,
      onlyAlertOnce: true,
      icon: '@mipmap/launcher_icon',
      subText: '$progressPct%',
      actions: actions,
    );

    await notifPlugin.show(
      notifId,
      title,
      body,
      NotificationDetails(android: androidDetails),
      payload: itemId, // CRITICAL: payload = download ID for action routing
    );
  }

  // ── Helper: Show completion notification ──
  Future<void> showCompleteNotification(String itemId, String title) async {
    final notifId = notifIdForDownload(itemId);
    const androidDetails = AndroidNotificationDetails(
      _downloadChannelId,
      _downloadChannelName,
      channelDescription: _downloadChannelDesc,
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
      ongoing: false,
      autoCancel: true,
      icon: '@mipmap/launcher_icon',
    );

    await notifPlugin.show(
      notifId,
      'Download complete',
      title,
      const NotificationDetails(android: androidDetails),
      payload: itemId,
    );
  }

  // ── Helper: Show failure notification ──
  Future<void> showFailedNotification(
      String itemId, String title, String error) async {
    final notifId = notifIdForDownload(itemId);
    const androidDetails = AndroidNotificationDetails(
      _downloadChannelId,
      _downloadChannelName,
      channelDescription: _downloadChannelDesc,
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
      ongoing: false,
      autoCancel: true,
      icon: '@mipmap/launcher_icon',
    );

    await notifPlugin.show(
      notifId,
      '❌ Download Failed',
      '$title — $error',
      const NotificationDetails(android: androidDetails),
      payload: itemId,
    );
  }

  // ── Helper: Cancel per-download notification ──
  Future<void> cancelDownloadNotification(String itemId) async {
    await notifPlugin.cancel(notifIdForDownload(itemId));
  }

  // ── Helper: Update the foreground service summary notification ──
  void updateSummaryNotification() {
    if (service is AndroidServiceInstance) {
      final activeCount = downloaders.length;
      if (activeCount == 0) {
        service.setForegroundNotificationInfo(
          title: 'DanieWatch',
          content: 'All downloads complete',
        );
      } else if (activeCount == 1) {
        final title = downloadTitles.values.first;
        service.setForegroundNotificationInfo(
          title: 'DanieWatch Downloading . . .',
          content: title,
        );
      } else {
        service.setForegroundNotificationInfo(
          title: 'DanieWatch Downloading . . .',
          content: '$activeCount downloads in progress',
        );
      }
    }
  }

  // ── Helper: Format speed for notification ──
  String formatSpeed(int bytesPerSec) {
    if (bytesPerSec <= 0) return '';
    if (bytesPerSec < 1024) return '$bytesPerSec B/s';
    if (bytesPerSec < 1024 * 1024) {
      return '${(bytesPerSec / 1024).toStringAsFixed(1)} KB/s';
    }
    return '${(bytesPerSec / (1024 * 1024)).toStringAsFixed(1)} MB/s';
  }

  // ── Helper: Update SharedPreferences from background isolate ──
  Future<void> updateDownloadStatusInPrefs(
    String id, {
    required int statusIndex,
    double? progress,
    String? localPath,
    String? error,
    String? completedAt,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final data = prefs.getString(_downloadsKey);
      if (data == null) return;

      final List<dynamic> jsonList = jsonDecode(data);
      for (int i = 0; i < jsonList.length; i++) {
        if (jsonList[i]['id'] == id) {
          jsonList[i]['status'] = statusIndex;
          if (progress != null) jsonList[i]['progress'] = progress;
          if (localPath != null) jsonList[i]['localPath'] = localPath;
          if (error != null) jsonList[i]['error'] = error;
          if (completedAt != null) jsonList[i]['completedAt'] = completedAt;
          break;
        }
      }

      await prefs.setString(_downloadsKey, jsonEncode(jsonList));
      debugPrint('💾 Background isolate updated prefs for $id → status=$statusIndex');
    } catch (e) {
      debugPrint('⚠ Failed to update prefs from background: $e');
    }
  }

  // ── Helper: Move temp file to public Downloads (MediaStore + Scoped Storage safe) ──
  Future<String?> moveToPublicDownloads(
      String tempPath, String fileName) async {
    try {
      final tempFile = File(tempPath);
      if (!await tempFile.exists()) {
        debugPrint('⚠ Temp file not found: $tempPath');
        return null;
      }

      // Primary path: Native MediaStore / verified File copy with collision avoidance
      final mediaStoreSaved = await NativeMuxer.saveToPublicDownloads(
        sourcePath: tempPath,
        fileName: fileName,
      );
      if (mediaStoreSaved != null && mediaStoreSaved.isNotEmpty) {
        debugPrint('📂 Saved to Downloads: $mediaStoreSaved');
        return mediaStoreSaved;
      }

      // Fallback: app-specific external storage with byte-length verification
      final cleaned = fileName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_').trim();
      final dot = cleaned.lastIndexOf('.');
      final rawBase = dot > 0 ? cleaned.substring(0, dot) : cleaned;
      final ext = dot > 0 ? cleaned.substring(dot) : '';
      final safeBase = rawBase.length > 120 ? rawBase.substring(0, 120) : rawBase;
      final safeFileName = '${safeBase.isEmpty ? 'download' : safeBase}$ext';
      final expectedLen = await tempFile.length();

      try {
        final appExtDir = Directory(
            '/storage/emulated/0/Android/data/com.daniewatch.app/files/Download');
        if (!await appExtDir.exists()) await appExtDir.create(recursive: true);
        var appExtPath = '${appExtDir.path}/$safeFileName';
        var counter = 1;
        while (await File(appExtPath).exists() && counter < 1000) {
          appExtPath = '${appExtDir.path}/$safeBase ($counter)$ext';
          counter++;
        }
        await tempFile.copy(appExtPath);
        final destFile = File(appExtPath);
        if (await destFile.exists() && await destFile.length() == expectedLen) {
          try {
            await tempFile.delete();
          } catch (_) {}
          debugPrint('📂 Moved to app external Download: $appExtPath');
          return appExtPath;
        }
      } catch (e) {
        debugPrint('⚠ App external download copy failed: $e');
      }

      return tempPath;
    } catch (e) {
      debugPrint('❌ File move error: $e');
      return tempPath;
    }
  }

  // Update notification to show service is ready (neutral text — NOT "Downloading")
  if (service is AndroidServiceInstance) {
    service.setForegroundNotificationInfo(
      title: 'DanieWatch',
      content: 'Starting...',
    );
  }

  void scheduleIdleShutdown({int delaySeconds = 4}) {
    idleShutdownTimer?.cancel();
    if (downloaders.isEmpty) {
      wifiLock?.release();
      idleShutdownTimer = Timer(Duration(seconds: delaySeconds), () {
        if (downloaders.isEmpty) {
          debugPrint('🛑 Background service idle — stopping service');
          service.stopSelf();
        }
      });
    }
  }

  Future<void> startDownloadInternal(Map<String, dynamic> data) async {
    idleShutdownTimer?.cancel();
    idleShutdownTimer = null;

    final String id = data['id'];
    final String videoUrl = data['videoUrl'];
    final String? audioUrl = data['audioUrl'];
    final String? subtitleUrl = data['subtitleUrl'];
    final String saveDir = data['saveDir'];
    final String outputMp4Path = data['outputMp4Path'];
    final String title = data['title'];
    final String? fileName = data['fileName'];
    final bool replaceExisting = data['replaceExisting'] == true;
    final Map<String, String>? headers = data['headers'] != null
        ? Map<String, String>.from(data['headers'])
        : null;

    debugPrint('🟢 Starting download for "$title" (id=$id)');

    if (downloaders.containsKey(id)) {
      final sameUrl = downloadUrls[id] == videoUrl;
      final isCurrentlyPaused = downloadPausedState[id] == true;
      if (!replaceExisting && sameUrl && !isCurrentlyPaused) {
        debugPrint('⚠ Download $id already in progress, skipping');
        return;
      }
      debugPrint(
        '🔄 Replacing existing downloader for $id with refreshed URL (preserving .part progress)',
      );
      downloaders[id]?.cancel();
      downloaders.remove(id);
      downloadUrls.remove(id);
    }

    try {
      await wifiLock?.acquire(EchoWifiMode.wifiModeFull);
    } catch (e) {
      debugPrint('⚠ WiFi lock acquire failed (non-fatal): $e');
    }

    final downloader = HlsDownloaderService();
    downloaders[id] = downloader;
    downloadUrls[id] = videoUrl;
    downloadTitles[id] = title;
    downloadPausedState[id] = false;
    final initialPct = downloadProgressPct[id] ?? 0;

    await showDownloadNotification(
      itemId: id,
      title: title,
      progressPct: initialPct,
      isPaused: false,
    );
    updateSummaryNotification();

    int lastNotifUpdate = 0;
    int lastMuxNotifUpdate = 0;

    downloader.onProgress = (progress, completed, total, bytes, speed) {
      final pct = (progress * 100).toInt().clamp(0, 100);
      downloadProgressPct[id] = pct;

      service.invoke(_eventProgress, {
        'id': id,
        'progress': progress,
        'completed': completed,
        'total': total,
        'bytes': bytes,
        'speed': speed,
      });

      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - lastNotifUpdate >= 1000) {
        lastNotifUpdate = now;
        final isPaused = downloadPausedState[id] ?? false;
        showDownloadNotification(
          itemId: id,
          title: title,
          progressPct: pct,
          isPaused: isPaused,
          speedText: formatSpeed(speed),
        );
        updateSummaryNotification();
      }
    };

    downloader.onConversionStarted = () {
      downloadProgressPct[id] = 96;
      service.invoke(_eventConversionStarted, {'id': id});
      final notifId = notifIdForDownload(id);
      const androidDetails = AndroidNotificationDetails(
        _downloadChannelId,
        _downloadChannelName,
        channelDescription: _downloadChannelDesc,
        importance: Importance.low,
        priority: Priority.low,
        ongoing: true,
        autoCancel: false,
        showProgress: true,
        maxProgress: 100,
        progress: 96,
        onlyAlertOnce: true,
        icon: '@mipmap/launcher_icon',
        subText: '96%',
      );
      notifPlugin.show(
        notifId,
        title,
        'Saving…',
        const NotificationDetails(android: androidDetails),
        payload: id,
      );
    };

    int notifLastShownRemaining = 999999;
    downloader.onMuxProgress = (phase, progress, method, elapsedMs) {
      service.invoke(_eventMuxProgress, {
        'id': id,
        'phase': phase,
        'progress': progress,
        'method': method,
        'elapsedMs': elapsedMs,
      });

      final now = DateTime.now().millisecondsSinceEpoch;
      if (phase != 'complete' && now - lastMuxNotifUpdate < 800) {
        return;
      }
      lastMuxNotifUpdate = now;

      final pct = (96 + (progress * 4)).toInt().clamp(96, 100);
      downloadProgressPct[id] = pct;

      String timeStr;
      if (progress > 0.01 && elapsedMs > 500) {
        final estimatedTotalMs = elapsedMs / progress;
        final remainingMs =
            (estimatedTotalMs - elapsedMs).clamp(0, double.infinity);
        final rawSec = (remainingMs / 1000).round();
        if (rawSec < notifLastShownRemaining) {
          notifLastShownRemaining = rawSec;
        }
        final d = notifLastShownRemaining;
        if (d >= 60) {
          timeStr = 'Saving · ${d ~/ 60}m ${d % 60}s left';
        } else {
          timeStr = 'Saving · ${d}s left';
        }
      } else {
        timeStr = 'Saving…';
      }

      final notifId = notifIdForDownload(id);
      final androidDetails = AndroidNotificationDetails(
        _downloadChannelId,
        _downloadChannelName,
        channelDescription: _downloadChannelDesc,
        importance: Importance.low,
        priority: Priority.low,
        ongoing: true,
        autoCancel: false,
        showProgress: true,
        maxProgress: 100,
        progress: pct,
        onlyAlertOnce: true,
        icon: '@mipmap/launcher_icon',
        subText: '$pct%',
      );
      notifPlugin.show(
        notifId,
        title,
        timeStr,
        NotificationDetails(android: androidDetails),
        payload: id,
      );
    };

    downloader.onComplete = (path) async {
      debugPrint('✅ Download complete for $id: $path');

      final resolvedFileName = fileName ?? '$title.mp4';
      final publicPath = await moveToPublicDownloads(path, resolvedFileName);

      try {
        final segDir = Directory(saveDir);
        if (await segDir.exists()) await segDir.delete(recursive: true);
      } catch (e) {
        debugPrint('⚠ Segment cleanup: $e');
      }

      await updateDownloadStatusInPrefs(
        id,
        statusIndex: 3, // DownloadStatus.completed
        progress: 1.0,
        localPath: publicPath ?? path,
        completedAt: DateTime.now().toIso8601String(),
      );

      await showCompleteNotification(id, title);

      service.invoke(_eventComplete, {
        'id': id,
        'path': publicPath ?? path,
        'finalizedInBackground': true,
      });

      downloaders.remove(id);
      downloadUrls.remove(id);
      downloadTitles.remove(id);
      downloadPausedState.remove(id);
      downloadProgressPct.remove(id);
      updateSummaryNotification();
      scheduleIdleShutdown(delaySeconds: 2);
    };

    downloader.onError = (error) async {
      debugPrint('❌ Download error for $id: $error');
      final cleanError = ErrorSanitizer.sanitize(error);

      await updateDownloadStatusInPrefs(
        id,
        statusIndex: 4, // DownloadStatus.failed
        error: cleanError,
      );

      await showFailedNotification(id, title, cleanError);
      service.invoke(_eventError, {'id': id, 'error': cleanError});

      downloaders.remove(id);
      downloadUrls.remove(id);
      downloadTitles.remove(id);
      downloadPausedState.remove(id);
      downloadProgressPct.remove(id);
      updateSummaryNotification();
      scheduleIdleShutdown(delaySeconds: 2);
    };

    downloader.onLinkExpired = (error) async {
      debugPrint('🔗 Link expired for $id: $error');

      await updateDownloadStatusInPrefs(
        id,
        statusIndex: 2, // DownloadStatus.paused (recoverable if UI is dead)
        error: 'Refreshing download link...',
      );

      service.invoke(_eventLinkExpired, {'id': id, 'error': error});

      downloaders.remove(id);
      downloadUrls.remove(id);
      downloadTitles.remove(id);
      downloadPausedState.remove(id);
      updateSummaryNotification();
      scheduleIdleShutdown(delaySeconds: 15);
    };

    try {
      await downloader.startDownload(
        videoM3u8Url: videoUrl,
        audioM3u8Url: audioUrl,
        subtitleM3u8Url: subtitleUrl,
        saveDirectory: saveDir,
        outputMp4Path: outputMp4Path,
        headers: headers,
      );
    } catch (e) {
      debugPrint('❌ Download threw exception for $id: $e');
      final cleanError = ErrorSanitizer.sanitize(e);
      await updateDownloadStatusInPrefs(
        id,
        statusIndex: 4,
        error: cleanError,
      );
      service.invoke(_eventError, {'id': id, 'error': cleanError});
      await showFailedNotification(id, title, cleanError);
      downloaders.remove(id);
      downloadUrls.remove(id);
      downloadTitles.remove(id);
      downloadPausedState.remove(id);
      downloadProgressPct.remove(id);
      updateSummaryNotification();
      scheduleIdleShutdown(delaySeconds: 2);
    }
  }

  // ── Handle notification action events (from the notification callback isolate) ──
  service.on(_notifActionEvent).listen((data) {
    if (data == null) return;
    final action = data['action'] as String?;
    final id = data['id'] as String?;
    if (action == null || id == null) return;

    debugPrint('🔔 Processing notification action: $action for $id');

    switch (action) {
      case 'pause':
        downloaders[id]?.pause();
        downloadPausedState[id] = true;
        updateDownloadStatusInPrefs(id, statusIndex: 2);
        final title = downloadTitles[id] ?? 'Download';
        showDownloadNotification(
          itemId: id,
          title: title,
          progressPct: downloadProgressPct[id] ?? 0,
          isPaused: true,
        );
        service.invoke('notifPause', {'id': id});
        break;

      case 'resume':
        downloaders[id]?.resume();
        downloadPausedState[id] = false;
        updateDownloadStatusInPrefs(id, statusIndex: 1);
        final title = downloadTitles[id] ?? 'Download';
        showDownloadNotification(
          itemId: id,
          title: title,
          progressPct: downloadProgressPct[id] ?? 0,
          isPaused: false,
        );
        service.invoke('notifResume', {'id': id});
        break;

      case 'cancel':
        downloaders[id]?.cancel();
        downloaders.remove(id);
        downloadTitles.remove(id);
        downloadPausedState.remove(id);
        downloadProgressPct.remove(id);
        updateDownloadStatusInPrefs(id, statusIndex: 5);
        cancelDownloadNotification(id);
        updateSummaryNotification();
        service.invoke('notifCancel', {'id': id});
        scheduleIdleShutdown(delaySeconds: 2);
        break;
    }
  });

  // ── Listen for download commands ───────────────────────────
  service.on(_commandStart).listen((data) async {
    if (data == null) return;
    await startDownloadInternal(Map<String, dynamic>.from(data));
  });

  service.on(_commandPause).listen((data) {
    final id = data?['id']?.toString();
    if (id == null) return;
    downloaders[id]?.pause();
    downloadPausedState[id] = true;

    final title = downloadTitles[id] ?? 'Download';
    showDownloadNotification(
      itemId: id,
      title: title,
      progressPct: downloadProgressPct[id] ?? 0,
      isPaused: true,
    );

    if (service is AndroidServiceInstance) {
      final pausedCount = downloadPausedState.values.where((v) => v).length;
      final activeCount = downloaders.length;
      if (pausedCount == activeCount) {
        service.setForegroundNotificationInfo(
          title: 'DanieWatch',
          content: 'All downloads paused',
        );
      } else {
        service.setForegroundNotificationInfo(
          title: 'DanieWatch Downloading . . .',
          content:
              '${activeCount - pausedCount} downloading, $pausedCount paused',
        );
      }
    }
  });

  service.on(_commandResume).listen((data) async {
    final id = data?['id']?.toString();
    if (id == null) return;
    final incomingUrl = data?['videoUrl']?.toString();
    final canReuseInMemory = downloaders.containsKey(id) &&
        (incomingUrl == null ||
            incomingUrl.isEmpty ||
            downloadUrls[id] == incomingUrl);
    if (canReuseInMemory) {
      downloaders[id]?.resume();
      downloadPausedState[id] = false;

      final title = downloadTitles[id] ?? 'Download';
      showDownloadNotification(
        itemId: id,
        title: title,
        progressPct: downloadProgressPct[id] ?? 0,
        isPaused: false,
      );
      updateSummaryNotification();
    } else if (data != null && incomingUrl != null && incomingUrl.isNotEmpty) {
      downloaders[id]?.cancel();
      downloaders.remove(id);
      downloadUrls.remove(id);
      await startDownloadInternal(Map<String, dynamic>.from(data));
    }
  });

  service.on(_commandCancel).listen((data) {
    final id = data?['id']?.toString();
    if (id == null) return;
    downloaders[id]?.cancel();
    downloaders.remove(id);
    downloadTitles.remove(id);
    downloadPausedState.remove(id);
    downloadProgressPct.remove(id);
    cancelDownloadNotification(id);
    updateSummaryNotification();
    scheduleIdleShutdown(delaySeconds: 2);
  });

  // Allow UI isolate to query currently active download IDs on app reopen
  service.on('getActiveIds').listen((_) {
    service.invoke('activeIds', {'ids': downloaders.keys.toList()});
  });

  // Allow UI isolate to request service stop when completely idle
  service.on('stopService').listen((_) {
    if (downloaders.isNotEmpty) {
      debugPrint('⚠ Ignoring stopService — ${downloaders.length} download(s) active');
      return;
    }
    idleShutdownTimer?.cancel();
    idleShutdownTimer = null;
    downloadUrls.clear();
    downloadTitles.clear();
    downloadPausedState.clear();
    downloadProgressPct.clear();
    wifiLock?.release();
    service.stopSelf();
  });

  debugPrint('🟢 BackgroundService setup complete, sending serviceReady');
  service.invoke('serviceReady', {});

  // Auto-shutdown if no downloads start within 10 seconds
  Timer(const Duration(seconds: 10), () {
    if (downloaders.isEmpty) {
      debugPrint('🛑 No downloads started within 10s — auto-stopping service');
      wifiLock?.release();
      service.stopSelf();
    }
  });
}

// ══════════════════════════════════════════════════════════════
//  BackgroundDownloadService  (UI isolate API)
// ══════════════════════════════════════════════════════════════

class BackgroundDownloadService {
  static final BackgroundDownloadService _instance =
      BackgroundDownloadService._internal();
  factory BackgroundDownloadService() => _instance;
  BackgroundDownloadService._internal();

  Future<void>? _startingFuture;

  Future<void> initialize() async {
    final service = FlutterBackgroundService();

    const AndroidNotificationChannel channel = AndroidNotificationChannel(
      'download_service_channel',
      'Download Service',
      description: 'Keeps downloads running in the background',
      importance: Importance.min,
    );

    final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
        FlutterLocalNotificationsPlugin();

    await flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);

    await service.configure(
      androidConfiguration: AndroidConfiguration(
        onStart: _onStart,
        autoStart: false,
        isForegroundMode: true,
        notificationChannelId: 'download_service_channel',
        initialNotificationTitle: 'DanieWatch',
        initialNotificationContent: 'Starting...',
        foregroundServiceNotificationId: _foregroundNotifId,
      ),
      iosConfiguration: IosConfiguration(
        autoStart: false,
        onForeground: _onStart,
        onBackground: _onIosBackground,
      ),
    );
  }

  Future<void> _ensureServiceRunning() async {
    final service = FlutterBackgroundService();
    if (await service.isRunning()) return;
    if (_startingFuture != null) {
      await _startingFuture;
      return;
    }

    final completer = Completer<void>();
    _startingFuture = completer.future;

    StreamSubscription? readySub;
    try {
      final readyCompleter = Completer<void>();
      // Subscribe BEFORE startService() so a fast serviceReady signal is never missed
      readySub = service.on('serviceReady').listen((_) {
        if (!readyCompleter.isCompleted) {
          readyCompleter.complete();
        }
      });

      await service.startService();
      debugPrint('⏳ Waiting for background service to be ready...');
      await readyCompleter.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () {
          debugPrint('⚠ serviceReady timeout — sending command anyway');
        },
      );
      debugPrint('✅ Background service is ready');
    } catch (e) {
      debugPrint('⚠️ Error starting background service: $e');
    } finally {
      await readySub?.cancel();
      if (!completer.isCompleted) completer.complete();
      _startingFuture = null;
    }
  }

  // ── UI Isolate Methods ─────────────────────────────────

  Future<void> startDownload({
    required String id,
    required String title,
    required String videoUrl,
    String? audioUrl,
    String? subtitleUrl,
    required String saveDir,
    required String outputMp4Path,
    String? fileName,
    Map<String, String>? headers,
    bool replaceExisting = false,
  }) async {
    await _ensureServiceRunning();

    debugPrint('📤 Invoking startDownload command for $id');
    FlutterBackgroundService().invoke(_commandStart, {
      'id': id,
      'title': title,
      'videoUrl': videoUrl,
      'audioUrl': audioUrl,
      'subtitleUrl': subtitleUrl,
      'saveDir': saveDir,
      'outputMp4Path': outputMp4Path,
      'fileName': fileName,
      'headers': headers,
      'replaceExisting': replaceExisting,
    });
  }

  void pauseDownload(String id) {
    FlutterBackgroundService().invoke(_commandPause, {'id': id});
  }

  void resumeDownload(
    String id, {
    String? title,
    String? videoUrl,
    String? audioUrl,
    String? subtitleUrl,
    String? saveDir,
    String? outputMp4Path,
    String? fileName,
    Map<String, String>? headers,
  }) {
    FlutterBackgroundService().invoke(_commandResume, {
      'id': id,
      if (title != null) 'title': title,
      if (videoUrl != null) 'videoUrl': videoUrl,
      if (audioUrl != null) 'audioUrl': audioUrl,
      if (subtitleUrl != null) 'subtitleUrl': subtitleUrl,
      if (saveDir != null) 'saveDir': saveDir,
      if (outputMp4Path != null) 'outputMp4Path': outputMp4Path,
      if (fileName != null) 'fileName': fileName,
      if (headers != null) 'headers': headers,
    });
  }

  void cancelDownload(String id) {
    FlutterBackgroundService().invoke(_commandCancel, {'id': id});
  }
}
