import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../core/router/app_router.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path/path.dart' as p;
import '../../services/m3u8_parser.dart';
import '../../services/download_notification_service.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:native_muxer/native_muxer.dart';

import '../../core/utils/toast_utils.dart';
import '../../services/background_download_service.dart';
import '../../services/video_extractor_service.dart';
import '../../services/vcloud_extractor.dart';
import '../../services/extraction/site_post_extractor.dart';

@pragma('vm:entry-point')
void notificationTapBackground(NotificationResponse response) {
  // This callback runs in a SEPARATE background isolate.
  // Route actions to the background service isolate via IPC.
  final actionId = response.actionId;
  final payload = response.payload;
  if (actionId == null || payload == null) return;

  debugPrint(
      '🔔 Notification action from UI callback: $actionId for $payload');

  FlutterBackgroundService().invoke('onNotifAction', {
    'action': actionId,
    'id': payload,
  });
}

enum DownloadStatus {
  pending,
  downloading,
  paused,
  completed,
  failed,
  canceled,
  converting
}

class DownloadItem {
  final String id;
  String url;
  final String title;
  final int season;
  final int episode;
  final String? posterUrl;
  final String fileExtension;
  DownloadStatus status;
  double progress;
  int totalBytes;
  int downloadedBytes;
  String? localPath;
  String? taskId;
  DateTime createdAt;
  DateTime? completedAt;
  String? error;

  // ── Unified extraction tracking ──
  final int? tmdbId;
  final String? mediaType;
  final String? providerName;
  Map<String, String>? headers;

  // ── Quality/audio/subtitle fields ──
  String? videoStreamUrl;
  String? audioStreamUrl;
  String? subtitleStreamUrl;
  final String? qualityLabel;
  final String? audioLabel;
  final String? subtitleLabel;

  // ── Segment download tracking ──
  int totalSegments;
  int completedSegments;
  String? segmentDirectory;
  int downloadSpeed; // bytes per second

  // ── Mux/saving progress tracking ──
  String muxPhase; // concat, muxing, complete
  double muxProgress; // 0-1
  String muxMethod; // direct_remux, transformer_fallback
  int muxElapsedMs; // elapsed time in ms
  int _lastShownRemainingSec = 999999; // smoothed ETA (only decreases)

  // ── Resilient resume: original embed URL for re-extraction ──
  String? originalEmbedUrl;

  // ── URL freshness tracking: when CDN URLs were obtained ──
  DateTime? urlObtainedAt;

  final int? runtime;
  final bool is10Gbps;

  DownloadItem({
    required this.id,
    required this.url,
    required this.title,
    required this.season,
    required this.episode,
    this.posterUrl,
    this.fileExtension = '.mp4',
    this.status = DownloadStatus.pending,
    this.progress = 0.0,
    this.totalBytes = 0,
    this.downloadedBytes = 0,
    this.localPath,
    this.taskId,
    DateTime? createdAt,
    this.completedAt,
    this.error,
    this.videoStreamUrl,
    this.audioStreamUrl,
    this.subtitleStreamUrl,
    this.qualityLabel,
    this.audioLabel,
    this.subtitleLabel,
    this.tmdbId,
    this.mediaType,
    this.providerName,
    this.headers,
    this.totalSegments = 0,
    this.completedSegments = 0,
    this.segmentDirectory,
    this.downloadSpeed = 0,
    this.originalEmbedUrl,
    this.urlObtainedAt,
    this.muxPhase = '',
    this.muxProgress = 0.0,
    this.muxMethod = '',
    this.muxElapsedMs = 0,
    this.runtime,
    this.is10Gbps = false,
  }) : createdAt = createdAt ?? DateTime.now();

  String get displayName {
    if (season > 0 && episode > 0) {
      final s = season.toString().padLeft(2, '0');
      final e = episode.toString().padLeft(2, '0');
      final cleanTitle = title
          .replaceAll(RegExp(r'\s*S0*' + season.toString() + r'[\s._-]*E0*' + episode.toString() + r'\b', caseSensitive: false), '')
          .replaceAll(RegExp(r'\bS0*' + season.toString() + r'[\s._-]*E0*' + episode.toString() + r'\s*', caseSensitive: false), '')
          .trim();
      return 'S$s E$e $cleanTitle';
    }
    return title;
  }

  /// Full filename with the original extension preserved
  String get fileName {
    final ext =
        fileExtension.startsWith('.') ? fileExtension : '.$fileExtension';
    if (season > 0 && episode > 0) {
      final cleanTitle = title
          .replaceAll(RegExp(r'\s*S0*' + season.toString() + r'[\s._-]*E0*' + episode.toString() + r'\b', caseSensitive: false), '')
          .replaceAll(RegExp(r'\bS0*' + season.toString() + r'[\s._-]*E0*' + episode.toString() + r'\s*', caseSensitive: false), '')
          .trim();
      return '$cleanTitle S${season.toString().padLeft(2, '0')} E${episode.toString().padLeft(2, '0')}$ext';
    }
    return '$title$ext';
  }

  bool get isHls => (videoStreamUrl?.contains('.m3u8') ?? false) || url.contains('.m3u8');

  /// Display tag for the download card (e.g. "720p · Hindi")
  String get qualityTag {
    final parts = <String>[];
    if (qualityLabel != null) parts.add(qualityLabel!);
    if (audioLabel != null) parts.add(audioLabel!);
    if (subtitleLabel != null) parts.add('Subtitles');
    return parts.join(' · ');
  }

  String get formattedSize {
    int bytesToFormat = totalBytes;
    bool isEstimate = false;
    if (bytesToFormat == 0 && (videoStreamUrl != null || qualityLabel != null)) {
      // Use bandwidth-based estimate (Assuming 45 min for now, as in parser)
      // We can improve this if we have a real duration later.
      // But for now, we'll use a standard estimate to satisfy the UI.
      // Note: We'll calculate it on the fly if not provided.
      bytesToFormat = _calculateEstimatedBytes();
      isEstimate = true;
    }

    if (bytesToFormat == 0) return 'Unknown';
    
    final String prefix = isEstimate ? '~' : '';
    if (bytesToFormat < 1024) return '$prefix$bytesToFormat B';
    if (bytesToFormat < 1024 * 1024) {
      return '$prefix${(bytesToFormat / 1024).toStringAsFixed(1)} KB';
    }
    if (bytesToFormat < 1024 * 1024 * 1024) {
      return '$prefix${(bytesToFormat / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '$prefix${(bytesToFormat / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  int _calculateEstimatedBytes() {
    // If we have a bandwidth (from qualityLabel or similar), use it.
    // However, DownloadItem doesn't store bandwidth directly.
    // Let's assume some defaults for common labels if not available.
    if (qualityLabel != null) {
      final q = qualityLabel!.toLowerCase();
      int? bandwidth; // bits per second
      if (q.contains('1080')) {
        bandwidth = 5000000;
      } else if (q.contains('720')) bandwidth = 2500000;
      else if (q.contains('480')) bandwidth = 1500000;
      else if (q.contains('360')) bandwidth = 800000;
      
      if (bandwidth != null) {
        return (bandwidth / 8 * (runtime ?? 45) * 60).toInt();
      }
    }
    return 0;
  }

  String get formattedProgress {
    // Show MB downloaded
    return formattedDownloadedBytes;
  }

  String get formattedDownloadedBytes {
    if (downloadedBytes == 0) return '0.0 MB';
    return '${(downloadedBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  String get segmentProgressLabel {
    if (totalSegments > 0) {
      final pct = (progress * 100).toInt().clamp(0, 100);
      return '$pct%';
    }
    return '';
  }

  String get formattedSpeed {
    if (downloadSpeed <= 0) return '';
    if (downloadSpeed < 1024) return '$downloadSpeed B/s';
    if (downloadSpeed < 1024 * 1024) {
      return '${(downloadSpeed / 1024).toStringAsFixed(1)} KB/s';
    }
    return '${(downloadSpeed / (1024 * 1024)).toStringAsFixed(1)} MB/s';
  }

  String get statusLabel {
    switch (status) {
      case DownloadStatus.pending:
        return 'Queued';
      case DownloadStatus.downloading:
        return '$formattedDownloadedBytes · $segmentProgressLabel';
      case DownloadStatus.completed:
        return 'Ready';
      case DownloadStatus.failed:
        return 'Failed';
      case DownloadStatus.canceled:
        return 'Cancelled';
      case DownloadStatus.paused:
        return 'Paused';
      case DownloadStatus.converting:
        final phaseTag = muxPhase == 'complete' ? 'Done' : 'Saving';
        final pct = (muxProgress * 100).toInt();
        // Calculate remaining time — smoothed to only decrease
        String timeStr;
        if (muxProgress > 0.01 && muxElapsedMs > 500) {
          final estimatedTotalMs = muxElapsedMs / muxProgress;
          final remainingMs = (estimatedTotalMs - muxElapsedMs).clamp(0, double.infinity);
          final rawRemainingSec = (remainingMs / 1000).round();
          // Only allow time to decrease (smooth out jitter)
          if (rawRemainingSec < _lastShownRemainingSec) {
            _lastShownRemainingSec = rawRemainingSec;
          }
          final display = _lastShownRemainingSec;
          if (display >= 60) {
            final min = display ~/ 60;
            final sec = display % 60;
            timeStr = '${min}m ${sec}s left';
          } else {
            timeStr = '${display}s left';
          }
        } else {
          timeStr = 'estimating…';
        }
        return '$phaseTag $pct% · $timeStr';
    }
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'url': url,
        'title': title,
        'season': season,
        'episode': episode,
        'posterUrl': posterUrl,
        'fileExtension': fileExtension,
        'status': status.index,
        'progress': progress,
        'totalBytes': totalBytes,
        'downloadedBytes': downloadedBytes,
        'localPath': localPath,
        'taskId': taskId,
        'createdAt': createdAt.toIso8601String(),
        'completedAt': completedAt?.toIso8601String(),
        'error': error,
        'videoStreamUrl': videoStreamUrl,
        'audioStreamUrl': audioStreamUrl,
        'subtitleStreamUrl': subtitleStreamUrl,
        'qualityLabel': qualityLabel,
        'audioLabel': audioLabel,
        'subtitleLabel': subtitleLabel,
        'totalSegments': totalSegments,
        'completedSegments': completedSegments,
        'segmentDirectory': segmentDirectory,
        'downloadSpeed': downloadSpeed,
        'originalEmbedUrl': originalEmbedUrl,
        'urlObtainedAt': urlObtainedAt?.toIso8601String(),
        'tmdbId': tmdbId,
        'mediaType': mediaType,
        'providerName': providerName,
        'headers': headers,
        'runtime': runtime,
        'is10Gbps': is10Gbps,
      };

  factory DownloadItem.fromJson(Map<String, dynamic> json) => DownloadItem(
        id: json['id'],
        url: json['url'],
        title: json['title'],
        season: json['season'],
        episode: json['episode'],
        posterUrl: json['posterUrl'],
        fileExtension: json['fileExtension'] ?? '.mp4',
        status: DownloadStatus
            .values[json['status'].clamp(0, DownloadStatus.values.length - 1)],
        progress: (json['progress'] as num).toDouble(),
        totalBytes: json['totalBytes'],
        downloadedBytes: json['downloadedBytes'],
        localPath: json['localPath'],
        taskId: json['taskId'],
        createdAt: DateTime.parse(json['createdAt']),
        completedAt: json['completedAt'] != null
            ? DateTime.parse(json['completedAt'])
            : null,
        error: json['error'],
        videoStreamUrl: json['videoStreamUrl'],
        audioStreamUrl: json['audioStreamUrl'],
        subtitleStreamUrl: json['subtitleStreamUrl'],
        qualityLabel: json['qualityLabel'],
        audioLabel: json['audioLabel'],
        subtitleLabel: json['subtitleLabel'],
        totalSegments: json['totalSegments'] ?? 0,
        completedSegments: json['completedSegments'] ?? 0,
        segmentDirectory: json['segmentDirectory'],
        downloadSpeed: json['downloadSpeed'] ?? 0,
        originalEmbedUrl: json['originalEmbedUrl'],
        urlObtainedAt: json['urlObtainedAt'] != null
            ? DateTime.tryParse(json['urlObtainedAt'])
            : null,
        tmdbId: json['tmdbId'],
        mediaType: json['mediaType'],
        providerName: json['providerName'],
        headers: json['headers'] != null ? Map<String, String>.from(json['headers']) : null,
        runtime: json['runtime'] as int?,
        is10Gbps: json['is10Gbps'] as bool? ?? false,
      );
}

class DownloadManager {
  DownloadManager._();
  static final DownloadManager instance = DownloadManager._();

  static const String _downloadsKey = 'download_items';
  static const int _maxConcurrentDownloads = 2;

  final List<DownloadItem> _downloads = [];
  final DownloadNotificationService _notifService =
      DownloadNotificationService();

  int get _activeRunningCount => _downloads
      .where((d) =>
          d.status == DownloadStatus.downloading ||
          d.status == DownloadStatus.converting)
      .length;


  List<DownloadItem> get downloads => List.unmodifiable(_downloads);

  List<DownloadItem> get downloadingItems => _downloads
      .where((d) =>
          d.status == DownloadStatus.downloading ||
          d.status == DownloadStatus.pending ||
          d.status == DownloadStatus.converting)
      .toList();

  List<DownloadItem> get completedItems =>
      _downloads.where((d) => d.status == DownloadStatus.completed).toList();

  List<DownloadItem> get failedItems =>
      _downloads.where((d) => d.status == DownloadStatus.failed).toList();

  final _updateController = StreamController<DownloadItem>.broadcast();
  Stream<DownloadItem> get updateStream => _updateController.stream;

  Timer? _saveDebounce;

  final _completeController = StreamController<DownloadItem>.broadcast();
  Stream<DownloadItem> get completeStream => _completeController.stream;

  @deprecated
  Function(DownloadItem)? onDownloadUpdate;
  @deprecated
  Function(DownloadItem)? onDownloadComplete;

  bool _isInitialized = false;
  Future<void>? _initFuture;

  Future<void> initialize() async {
    if (kIsWeb) return;
    if (_isInitialized) return;
    if (_initFuture != null) return _initFuture!;
    _initFuture = _doInitialize();
    await _initFuture;
  }

  Future<void> _doInitialize() async {
    try {
      await _notifService.init(
        onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
      );
    } catch (e) {
      debugPrint('⚠️ _notifService.init error (non-fatal): $e');
    }

    try {
      // Initialize background service
      await BackgroundDownloadService().initialize();
      _listenToBackgroundService();
    } catch (e) {
      debugPrint('⚠️ BackgroundDownloadService.initialize error: $e');
    }

    try {
      await _loadDownloads();

      // Query running background service so we don't mistakenly mark active
      // background downloads as paused when the UI isolate restarts!
      final activeIds = <String>{};
      try {
        final service = FlutterBackgroundService();
        if (await service.isRunning()) {
          final completer = Completer<void>();
          final sub = service.on('activeIds').listen((data) {
            final ids = data?['ids'];
            if (ids is List) {
              activeIds.addAll(ids.map((e) => e.toString()));
            }
            if (!completer.isCompleted) completer.complete();
          });
          service.invoke('getActiveIds');
          await completer.future.timeout(
            const Duration(milliseconds: 800),
            onTimeout: () {},
          );
          await sub.cancel();
        }
      } catch (_) {}

      // Reset interrupted downloads to paused (only if NOT actively running in background)
      var changed = false;
      for (var d in _downloads) {
        if ((d.status == DownloadStatus.downloading ||
                d.status == DownloadStatus.converting ||
                d.status == DownloadStatus.pending) &&
            !activeIds.contains(d.id)) {
          d.status = DownloadStatus.paused;
          d.error = null;
          changed = true;
        }
      }
      if (changed) {
        await _saveDownloads();
      }
      for (final d in _downloads) {
        _updateController.add(d);
      }
    } catch (e) {
      debugPrint('⚠️ _loadDownloads error: $e');
    }

    // Wire notification action buttons (Pause/Resume/Cancel from notification bar)
    _notifService.onNotificationAction = (actionId, notifId, payload) {
      DownloadItem? item;
      if (payload != null) {
        item = _findById(payload);
      }
      item ??= _downloads.cast<DownloadItem?>().firstWhere(
            (d) => _notificationId(d!.id) == notifId,
            orElse: () => null,
          );

      if (item == null) return;

      switch (actionId) {
        case 'pause':
          pauseDownload(item.id);
          break;
        case 'resume':
          resumeDownload(item.id);
          break;
        case 'cancel':
          cancelDownload(item.id);
          break;
      }
    };

    _isInitialized = true;
  }

  void _listenToBackgroundService() {
    final service = FlutterBackgroundService();
    
    // ── Progress updates (UI sync only, no notifications from here) ──
    service.on('progress').listen((data) {
      if (data == null) return;
      final id = data['id'];
      final item = _findById(id);
      if (item == null) return;

      // Don't override paused/cancelled status with progress from
      // segments that were already in-flight when the user tapped pause.
      if (item.status == DownloadStatus.paused ||
          item.status == DownloadStatus.canceled) {
        return;
      }

      final isHlsItem = item.isHls;
      final rawProgress = (data['progress'] as num?)?.toDouble() ?? 0.0;
      item.progress = isHlsItem ? (rawProgress * 0.96) : rawProgress;
      item.completedSegments = data['completed'];
      item.totalSegments = data['total'];
      item.downloadedBytes = data['bytes'];
      if (!isHlsItem && data['total'] != null && data['total'] > 0) {
        item.totalBytes = data['total'];
      }
      item.downloadSpeed = data['speed'];
      item.status = DownloadStatus.downloading;

      // Background isolate handles all notifications — no UI-side notifs here

      _updateController.add(item);
      onDownloadUpdate?.call(item);
      _saveDownloadsDebounced(); // Debounced: at most once per 5s
    });

    // ── Conversion started (silent — keep showing "downloading") ──
    service.on('conversionStarted').listen((data) {
      if (data == null) return;
      final item = _findById(data['id']);
      if (item == null) return;
      
      // Keep status as converting — show saving progress
      item.status = DownloadStatus.converting;
      item.progress = 0.96;

      _updateController.add(item);
      onDownloadUpdate?.call(item);
    });

    // ── Mux progress (saving details: method, time, phase) ──
    service.on('muxProgress').listen((data) {
      if (data == null) return;
      final item = _findById(data['id']);
      if (item == null) return;

      item.status = DownloadStatus.converting;
      item.muxPhase = data['phase'] as String? ?? '';
      item.muxProgress = (data['progress'] as num?)?.toDouble() ?? 0.0;
      item.muxMethod = data['method'] as String? ?? '';
      item.muxElapsedMs = (data['elapsedMs'] as num?)?.toInt() ?? 0;
      item.progress = 0.96 + (item.muxProgress * 0.04);

      _updateController.add(item);
      onDownloadUpdate?.call(item);
    });

    // ── Download complete ──
    service.on('complete').listen((data) async {
      if (data == null) return;
      final id = data['id'];
      final path = data['path'];
      final finalizedInBg = data['finalizedInBackground'] == true;
      final item = _findById(id);
      if (item == null) return;

      if (finalizedInBg) {
        // Background isolate already moved the file and updated prefs.
        // Just update in-memory state for the UI.
        item.status = DownloadStatus.completed;
        item.progress = 1.0;
        item.completedAt = DateTime.now();
        item.localPath = path;

        _updateController.add(item);
        onDownloadComplete?.call(item);
        _completeController.add(item);
        await _saveDownloads();
        await _processQueue();
        _stopBackgroundServiceIfIdle();
      } else {
        // Fallback: finalize from UI isolate (shouldn't happen normally)
        await _finalizeDownload(item, path);
        await _processQueue();
        _stopBackgroundServiceIfIdle();
      }
    });

    // ── Download error ──
    service.on('error').listen((data) async {
      if (data == null) return;
      final item = _findById(data['id']);
      if (item == null) return;

      item.status = DownloadStatus.failed;
      item.error = data['error'];

      _updateController.add(item);
      onDownloadUpdate?.call(item);
      await _saveDownloads();
      await _processQueue();
      _stopBackgroundServiceIfIdle();
    });

    // ── Link Expired: CDN token expired, trigger re-extraction ──
    service.on('linkExpired').listen((data) {
      if (data == null) return;
      final id = data['id'] as String?;
      if (id == null) return;
      final item = _findById(id);
      if (item == null) return;

      debugPrint('🔗 Link expired for ${item.title} — attempting re-extraction');
      item.status = DownloadStatus.downloading;
      item.error = null;
      _updateController.add(item);
      onDownloadUpdate?.call(item);
      _saveDownloads();

      // Trigger async re-extraction
      _reExtractAndResume(item);
    });

    // ── Notification action: Pause (from background notification button) ──
    service.on('notifPause').listen((data) async {
      if (data == null) return;
      final item = _findById(data['id']);
      if (item == null) return;

      item.status = DownloadStatus.paused;
      _updateController.add(item);
      onDownloadUpdate?.call(item);
      await _saveDownloads();
      await _processQueue();
      _stopBackgroundServiceIfIdle();
    });

    // ── Notification action: Resume (from background notification button) ──
    service.on('notifResume').listen((data) {
      if (data == null) return;
      final item = _findById(data['id']);
      if (item == null) return;

      item.status = DownloadStatus.downloading;
      item.error = null;
      _updateController.add(item);
      onDownloadUpdate?.call(item);
      _saveDownloads();
    });

    // ── Notification action: Cancel (from background notification button) ──
    service.on('notifCancel').listen((data) async {
      if (data == null) return;
      final item = _findById(data['id']);
      if (item == null) return;

      item.status = DownloadStatus.canceled;
      await _cleanupWorkingFiles(item);

      _updateController.add(item);
      onDownloadUpdate?.call(item);
      await _saveDownloads();
      await _processQueue();
      _stopBackgroundServiceIfIdle();
    });
  }

  Future<void> _finalizeDownload(DownloadItem item, String tempPath) async {
    try {
      final tempFile = File(tempPath);
      if (!await tempFile.exists()) {
        throw Exception('Muxed file not found at $tempPath');
      }

      final savedPath = await NativeMuxer.saveToPublicDownloads(
        sourcePath: tempPath,
        fileName: item.fileName,
      );
      if (savedPath == null || savedPath.isEmpty) {
        throw Exception('File copy to Downloads failed');
      }

      item.status = DownloadStatus.completed;
      item.progress = 1.0;
      item.completedAt = DateTime.now();
      item.localPath = savedPath;

      await _cleanupWorkingFiles(item);
    } catch (e) {
      debugPrint('Finalization error: $e');
      item.status = DownloadStatus.failed;
      item.error = 'Failed to save file. Please check your storage.';
    }

    _updateController.add(item);
    onDownloadComplete?.call(item);
    await _saveDownloads();
  }

  static String extractExtension(String url) {
    try {
      String path = url.split('?').first.split('#').first;
      final lastSegment = path.split('/').last;
      final dotIndex = lastSegment.lastIndexOf('.');
      if (dotIndex != -1 && dotIndex < lastSegment.length - 1) {
        final ext = lastSegment.substring(dotIndex).toLowerCase();
        const validExts = [
          '.mp4',
          '.mkv',
          '.avi',
          '.mov',
          '.wmv',
          '.flv',
          '.webm',
          '.m4v',
          '.ts',
          '.m3u8'
        ];
        if (validExts.contains(ext)) {
          return ext;
        }
      }
    } catch (_) {}
    return '.mp4';
  }

  Future<bool> requestPermissions([BuildContext? context]) async {
    if (kIsWeb) return true;
    if (Platform.isAndroid) {
      final deviceInfo = DeviceInfoPlugin();
      final androidInfo = await deviceInfo.androidInfo;
      final sdkInt = androidInfo.version.sdkInt;

      // 1. Notification Permission (All versions Android 13+)
      if (sdkInt >= 33) {
        try {
          await Permission.notification.request();
        } catch (_) {}
      }

      // 2. Storage Permission for Android 12 and below
      if (sdkInt < 33) {
        try {
          final status = await Permission.storage.request();
          if (!status.isGranted) {
            if (status.isPermanentlyDenied) {
              _showPermissionSettingsDialog(context);
            }
            return false;
          }
        } catch (_) {
          return false;
        }
      }

      // On Android 13+ (API 33-36), app-specific downloads & Scoped Storage do not require gallery/media permissions.
      return true;
    }
    return true;
  }

  void _showPermissionSettingsDialog(BuildContext? providedContext) {
    final context = providedContext ?? AppRouter.rootNavKey.currentContext;
    if (context == null) return;
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Permissions Required', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        content: const Text(
          'Storage and Notification permissions are required to download files. Please enable them in app settings.',
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel', style: TextStyle(color: Colors.white)),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              openAppSettings();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            child: const Text('Open Settings', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Future<Directory> getDownloadDirectory() async {
    if (kIsWeb) throw UnsupportedError('Downloads not supported on web');
    if (Platform.isAndroid) {
      // Use the device's public Download folder so files are visible in
      // file manager and persist even after app uninstall.
      // Path: /storage/emulated/0/Download
      final publicDownload = Directory('/storage/emulated/0/Download');
      try {
        if (!await publicDownload.exists()) {
          await publicDownload.create(recursive: true);
        }
        return publicDownload;
      } catch (_) {
        // Fallback: try getExternalStorageDirectory if public path fails
        final extDir = await getExternalStorageDirectory();
        if (extDir != null) {
          final dir = Directory(extDir.path);
          if (!await dir.exists()) {
            await dir.create(recursive: true);
          }
          return dir;
        }
      }
      // Final fallback to app documents directory
      return await getApplicationDocumentsDirectory();
    }
    return await getApplicationDocumentsDirectory();
  }

  Future<bool> _ensureEnoughFreeSpace(
    String dirPath, {
    required int estimatedBytes,
    required bool isHls,
    BuildContext? context,
  }) async {
    if (kIsWeb || !Platform.isAndroid) return true;
    final availBytes = await NativeMuxer.getAvailableBytes(dirPath);
    if (availBytes < 0) return true; // Unknown — do not block

    final int minFloor = isHls ? 200 * 1024 * 1024 : 100 * 1024 * 1024;
    final int estimatedRequired = estimatedBytes > 0
        ? (estimatedBytes * (isHls ? 1.5 : 1.1)).toInt()
        : (isHls ? 250 * 1024 * 1024 : 150 * 1024 * 1024);
    final int requiredBytes =
        estimatedRequired > minFloor ? estimatedRequired : minFloor;

    if (availBytes < requiredBytes) {
      final availMb = (availBytes / (1024 * 1024)).round();
      final reqMb = (requiredBytes / (1024 * 1024)).round();
      final ctx = context ?? AppRouter.rootNavKey.currentContext;
      if (ctx != null && ctx.mounted) {
        CustomToast.show(
          ctx,
          'Not enough free storage ($availMb MB free, ~$reqMb MB needed)',
          type: ToastType.error,
        );
      }
      return false;
    }
    return true;
  }

  Future<String> _deriveTempOutputPath(DownloadItem item) async {
    final normExt = item.fileExtension.startsWith('.')
        ? item.fileExtension
        : '.${item.fileExtension}';
    if (item.segmentDirectory != null && item.segmentDirectory!.isNotEmpty) {
      final segDirName = p.basename(item.segmentDirectory!);
      final parentDir = p.dirname(item.segmentDirectory!);
      if (segDirName.startsWith('.segments_')) {
        final baseName = segDirName.replaceFirst('.segments_', '');
        return p.join(parentDir, '$baseName.mp4');
      } else if (segDirName.startsWith('.direct_')) {
        final baseName = segDirName.replaceFirst('.direct_', '');
        return p.join(parentDir, '$baseName$normExt');
      }
      return p.join(parentDir, '$segDirName$normExt');
    }
    final supportDir = await getApplicationSupportDirectory();
    final safeTitle =
        _buildSafeTitle(item.title, item.season, item.episode, item.qualityLabel);
    return p.join(supportDir.path, '${safeTitle}_${item.id}$normExt');
  }

  Future<void> _cleanupWorkingFiles(DownloadItem item) async {
    if (kIsWeb) return;
    if (item.segmentDirectory != null) {
      try {
        final segDir = Directory(item.segmentDirectory!);
        if (await segDir.exists()) await segDir.delete(recursive: true);
      } catch (_) {}
    }
    try {
      final tempOut = await _deriveTempOutputPath(item);
      for (final suffix in ['', '.part', '.vtt', '.srt']) {
        final target = suffix == '.vtt' || suffix == '.srt'
            ? '${p.withoutExtension(tempOut)}$suffix'
            : '$tempOut$suffix';
        final f = File(target);
        if (await f.exists()) await f.delete();
      }
    } catch (_) {}
  }

  Future<void> _launchItem(DownloadItem item) async {
    final supportDir = await getApplicationSupportDirectory();
    final safeTitle =
        _buildSafeTitle(item.title, item.season, item.episode, item.qualityLabel);
    final saveDir = item.segmentDirectory ??
        p.join(
          supportDir.path,
          item.isHls
              ? '.segments_${safeTitle}_${item.id}'
              : '.direct_${safeTitle}_${item.id}',
        );
    item.segmentDirectory ??= saveDir;
    final tempOut = await _deriveTempOutputPath(item);

    await BackgroundDownloadService().startDownload(
      id: item.id,
      title: item.displayName,
      videoUrl: item.isHls ? (item.videoStreamUrl ?? item.url) : item.url,
      audioUrl: item.audioStreamUrl,
      subtitleUrl: item.subtitleStreamUrl,
      saveDir: saveDir,
      outputMp4Path: tempOut,
      fileName: item.fileName,
      headers: item.headers,
    );
  }

  Future<void> _processQueue() async {
    while (_activeRunningCount < _maxConcurrentDownloads) {
      // Oldest queued item first (items are inserted at index 0)
      final idx =
          _downloads.lastIndexWhere((d) => d.status == DownloadStatus.pending);
      if (idx == -1) break;

      final next = _downloads[idx];
      next.status = DownloadStatus.downloading;
      next.error = null;
      _updateController.add(next);
      onDownloadUpdate?.call(next);
      await _saveDownloads();

      try {
        await _launchItem(next);
      } catch (e) {
        debugPrint('⚠️ Error launching queued download ${next.id}: $e');
        next.status = DownloadStatus.failed;
        next.error = 'Download failed to start. Tap to retry.';
        _updateController.add(next);
        onDownloadUpdate?.call(next);
        await _saveDownloads();
      }
    }
  }

  // ═══════════════════════════════════════════════════════════
  //  SEGMENT-BASED HLS DOWNLOAD (PRIMARY METHOD)
  // ═══════════════════════════════════════════════════════════

  /// Start a segment-based HLS download with quality selection.
  /// Downloads .ts segments in parallel, then converts to .mp4.
  Future<DownloadItem?> startSegmentDownload({
    required String m3u8Url,
    required String title,
    required int season,
    required int episode,
    String? posterUrl,
    StreamVariant? variant,
    AudioTrack? audioTrack,
    SubtitleTrack? subtitleTrack,
    BuildContext? context,
    String? originalEmbedUrl,
    int? fileSizeBytes,
    int? tmdbId,
    String? mediaType,
    String? providerName,
    Map<String, String>? headers,
    int? runtime,
  }) async {
    await initialize();
    final hasPermission = await requestPermissions(context);
    if (!hasPermission) return null;

    final qualityLbl = variant?.badgeLabel;
    final audioLbl = audioTrack?.displayName;
    final subLbl = subtitleTrack?.name;
    final videoUrl = variant?.url ?? m3u8Url;
    final audioUrl = audioTrack?.url;
    final subtitleUrl = subtitleTrack?.url;

    // Use non-evictable application support dir so Android OS never purges paused segments
    final supportDir = await getApplicationSupportDirectory();
    final publicDir = await getDownloadDirectory();

    final estimatedBytes = fileSizeBytes ??
        (variant != null
            ? (variant.bandwidth / 8 * (runtime ?? 45) * 60).toInt()
            : 0);
    final hasSpace = await _ensureEnoughFreeSpace(
      supportDir.path,
      estimatedBytes: estimatedBytes,
      isHls: true,
      context: context,
    );
    if (!hasSpace) return null;

    final safeTitle = _buildSafeTitle(title, season, episode, qualityLbl);
    final ts = DateTime.now().millisecondsSinceEpoch;

    final segmentDir = p.join(supportDir.path, '.segments_${safeTitle}_$ts');
    final publicMp4Path = p.join(publicDir.path, '$safeTitle.mp4');
    final shouldQueue = _activeRunningCount >= _maxConcurrentDownloads;

    final item = DownloadItem(
      id: ts.toString(),
      url: m3u8Url,
      title: title,
      season: season,
      episode: episode,
      posterUrl: posterUrl,
      fileExtension: '.mp4',
      status: shouldQueue ? DownloadStatus.pending : DownloadStatus.downloading,
      videoStreamUrl: videoUrl,
      audioStreamUrl: audioUrl,
      subtitleStreamUrl: subtitleUrl,
      qualityLabel: qualityLbl,
      audioLabel: audioLbl,
      subtitleLabel: subLbl,
      localPath: publicMp4Path,
      segmentDirectory: segmentDir,
      totalBytes: estimatedBytes,
      originalEmbedUrl: originalEmbedUrl,
      urlObtainedAt: DateTime.now(),
      tmdbId: tmdbId,
      mediaType: mediaType,
      providerName: providerName,
      headers: headers,
      runtime: runtime,
    );

    _downloads.insert(0, item);
    await _saveDownloads();
    _updateController.add(item);
    onDownloadUpdate?.call(item);

    if (shouldQueue) {
      debugPrint('⏳ Queued download ${item.id} (${item.displayName})');
      return item;
    }

    try {
      await _launchItem(item);
    } catch (e) {
      debugPrint('⚠️ Error launching background service for download ${item.id}: $e');
      item.status = DownloadStatus.failed;
      item.error = 'Download failed to start. Tap to retry.';
      await _saveDownloads();
      _updateController.add(item);
      onDownloadUpdate?.call(item);
    }

    return item;
  }

  String _buildSafeTitle(
      String title, int season, int episode, String? quality) {
    var cleanTitle = title;
    if (season > 0 && episode > 0) {
      cleanTitle = cleanTitle
          .replaceAll(RegExp(r'\s*S0*' + season.toString() + r'[\s._-]*E0*' + episode.toString() + r'\b', caseSensitive: false), '')
          .replaceAll(RegExp(r'\bS0*' + season.toString() + r'[\s._-]*E0*' + episode.toString() + r'\s*', caseSensitive: false), '')
          .trim();
    }
    final parts = <String>[cleanTitle];
    if (season > 0 && episode > 0) {
      parts.add(
          'S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}');
    }
    if (quality != null) parts.add(quality.replaceAll(' ', ''));
    String result = parts.join('_').replaceAll(RegExp(r'[<>:"/\\|?* ]'), '_');
    if (result.length > 80) result = result.substring(0, 80);
    return result;
  }

  // ═══════════════════════════════════════════════════════════
  //  PAUSE / RESUME / CANCEL / DELETE
  // ═══════════════════════════════════════════════════════════

  /// Pause a running download
  Future<void> pauseDownload(String id) async {
    if (kIsWeb) return;
    final item = _findById(id);
    if (item == null) return;

    if (item.is10Gbps || item.status == DownloadStatus.converting) {
      debugPrint('[DownloadManager] Pause not supported for $id (status=${item.status})');
      return;
    }

    item.status = DownloadStatus.paused;
    BackgroundDownloadService().pauseDownload(id);

    await _saveDownloads();
    _updateController.add(item);
    onDownloadUpdate?.call(item);

    await _processQueue();
    _stopBackgroundServiceIfIdle();
  }

  /// Resume a paused or failed download
  Future<void> resumeDownload(String id) async {
    if (kIsWeb) return;
    await initialize();
    final item = _findById(id);
    if (item == null) return;

    if (item.is10Gbps) {
      debugPrint('[DownloadManager] Resume not supported for 10Gbps download $id');
      return;
    }

    if (_activeRunningCount >= _maxConcurrentDownloads) {
      item.status = DownloadStatus.pending;
      item.error = null;
      _updateController.add(item);
      onDownloadUpdate?.call(item);
      await _saveDownloads();
      return;
    }

    item.status = DownloadStatus.downloading;
    item.error = null;
    _updateController.add(item);
    await _saveDownloads();

    final urlAge = item.urlObtainedAt != null
        ? DateTime.now().difference(item.urlObtainedAt!)
        : const Duration(hours: 99);

    if (urlAge.inMinutes > 90 &&
        item.originalEmbedUrl != null &&
        item.originalEmbedUrl!.isNotEmpty) {
      debugPrint(
          '🔗 URLs are ${urlAge.inMinutes}min old (>90min) — triggering re-extraction for ${item.title}');
      await _reExtractAndResume(item);
      return;
    }

    final service = FlutterBackgroundService();
    final isRunning = await service.isRunning();

    if (isRunning) {
      final tempOut = await _deriveTempOutputPath(item);
      final supportDir = await getApplicationSupportDirectory();
      final safeTitle = _buildSafeTitle(
          item.title, item.season, item.episode, item.qualityLabel);
      final saveDir = item.segmentDirectory ??
          p.join(
            supportDir.path,
            item.isHls
                ? '.segments_${safeTitle}_${item.id}'
                : '.direct_${safeTitle}_${item.id}',
          );
      item.segmentDirectory ??= saveDir;

      // Pass fallback start payload so if `id` was evicted from `downloaders`, it restarts seamlessly
      BackgroundDownloadService().resumeDownload(
        id,
        title: item.displayName,
        videoUrl: item.isHls ? (item.videoStreamUrl ?? item.url) : item.url,
        audioUrl: item.audioStreamUrl,
        subtitleUrl: item.subtitleStreamUrl,
        saveDir: saveDir,
        outputMp4Path: tempOut,
        fileName: item.fileName,
        headers: item.headers,
      );
    } else {
      debugPrint('⚠ Service not running on resume — restarting download for $id');
      try {
        await _launchItem(item);
      } catch (e) {
        debugPrint('⚠️ Error restarting background service on resume for ${item.id}: $e');
        item.status = DownloadStatus.failed;
        item.error = 'Resume failed. Tap to retry.';
        await _saveDownloads();
      }
    }

    await _saveDownloads();
    _updateController.add(item);
    onDownloadUpdate?.call(item);
  }

  /// Cancel a running download
  Future<void> cancelDownload(String id) async {
    if (kIsWeb) return;
    final item = _findById(id);
    if (item == null) return;

    item.status = DownloadStatus.canceled;
    BackgroundDownloadService().cancelDownload(id);
    await _cleanupWorkingFiles(item);

    await _saveDownloads();
    _updateController.add(item);
    onDownloadUpdate?.call(item);

    await _processQueue();
    _stopBackgroundServiceIfIdle();
  }

  /// Delete a download item and optionally its file
  Future<void> deleteDownload(String id, {bool deleteFile = true}) async {
    await deleteDownloads([id], deleteFile: deleteFile);
  }

  /// Batch delete multiple download items cleanly with a single disk write
  Future<void> deleteDownloads(
    Iterable<String> ids, {
    bool deleteFile = true,
  }) async {
    final targetIds = ids.toSet();
    if (targetIds.isEmpty) return;

    DownloadItem? lastRemoved;
    for (final id in targetIds) {
      final item = _findById(id);
      if (item == null) continue;
      lastRemoved = item;

      if (item.status != DownloadStatus.completed &&
          item.status != DownloadStatus.canceled) {
        item.status = DownloadStatus.canceled;
        BackgroundDownloadService().cancelDownload(id);
      }
      await _cleanupWorkingFiles(item);
      _notifService.cancel(_notificationId(id));

      if (deleteFile && item.localPath != null && !kIsWeb) {
        try {
          final file = File(item.localPath!);
          if (await file.exists()) await file.delete();
          final base = p.withoutExtension(item.localPath!);
          for (final subExt in ['.vtt', '.srt']) {
            final subFile = File('$base$subExt');
            if (await subFile.exists()) await subFile.delete();
          }
        } catch (e) {
          debugPrint('Delete file warning: $e');
        }
      }
    }

    _downloads.removeWhere((d) => targetIds.contains(d.id));
    await _saveDownloads();
    if (lastRemoved != null) {
      _updateController.add(lastRemoved);
      onDownloadUpdate?.call(lastRemoved);
    }
    await _processQueue();
    _stopBackgroundServiceIfIdle();
  }

  // ═══════════════════════════════════════════════════════════
  //  LEGACY DOWNLOAD METHOD (direct MP4 URLs via flutter_downloader)
  // ═══════════════════════════════════════════════════════════

  Future<DownloadItem> startDownload({
    required String url,
    required String title,
    required int season,
    required int episode,
    String? posterUrl,
    BuildContext? context,
    String? fileExtension,
    int? runtime,
    String? qualityLabel,
    String? audioLabel,
    int? tmdbId,
    String? mediaType,
    String? providerName,
    int? fileSizeBytes,
    Map<String, String>? headers,
    String? originalEmbedUrl,
    bool is10Gbps = false,
  }) async {
    if (kIsWeb) throw UnsupportedError('Downloads are not supported on web.');
    await initialize();
    final hasPermission = await requestPermissions(context);
    if (!hasPermission) {
      throw Exception('Storage permission denied');
    }

    var downloadUrl = url;
    Map<String, String>? finalHeaders = headers;

    // Check if the URL is a landing page or V-Cloud page that needs direct link extraction
    final lowerUrl = downloadUrl.toLowerCase();
    final bool isLandingOrVcloud = lowerUrl.contains('vcloud') ||
        lowerUrl.contains('v-cloud') ||
        lowerUrl.contains('hubcloud') ||
        lowerUrl.contains('nexdrive') ||
        lowerUrl.contains('vgmlink') ||
        lowerUrl.contains('gdflix') ||
        lowerUrl.contains('vegadrive') ||
        lowerUrl.contains('fastdl.zip') ||
        lowerUrl.contains('filebee') ||
        (lowerUrl.contains('download.php') && !lowerUrl.contains('token=')) ||
        lowerUrl.contains('/drive/');

    if (isLandingOrVcloud) {
      debugPrint('[DownloadManager] URL requires direct link extraction: $downloadUrl');
      // 1. Try SitePostExtractor
      try {
        final streamRes = await SitePostExtractor.instance.resolveVcloudStream(downloadUrl);
        final extracted = streamRes.bestDownloadUrl;
        if (extracted != null &&
            extracted.isNotEmpty &&
            !extracted.toLowerCase().contains('vcloud') &&
            !(extracted.toLowerCase().contains('download.php') && !extracted.toLowerCase().contains('token='))) {
          downloadUrl = extracted;
          debugPrint('[DownloadManager] SitePostExtractor resolved direct download URL: $downloadUrl');
        }
      } catch (e) {
        debugPrint('[DownloadManager] SitePostExtractor error: $e');
      }

      // 2. Try VcloudExtractorService fallback if still a landing page
      final currentLower = downloadUrl.toLowerCase();
      if (currentLower.contains('vcloud') ||
          currentLower.contains('hubcloud') ||
          (currentLower.contains('download.php') && !currentLower.contains('token=')) ||
          currentLower.contains('/drive/')) {
        try {
          final servers = await VcloudExtractorService().extractVcloud(downloadUrl);
          if (servers.containsKey('Server 2') && servers['Server 2']!.isNotEmpty) {
            downloadUrl = servers['Server 2']!;
          } else if (servers.containsKey('Server 1') &&
              servers['Server 1']!.isNotEmpty &&
              !(servers['Server 1']!.contains('download.php') && !servers['Server 1']!.contains('token='))) {
            downloadUrl = servers['Server 1']!;
          } else if (servers.containsKey('PixelServer') && servers['PixelServer']!.isNotEmpty) {
            downloadUrl = servers['PixelServer']!;
          } else if (servers.containsKey('Server 3') && servers['Server 3']!.isNotEmpty) {
            downloadUrl = servers['Server 3']!;
          }
          debugPrint('[DownloadManager] VcloudExtractorService resolved direct download URL: $downloadUrl');
        } catch (e) {
          debugPrint('[DownloadManager] VcloudExtractorService error: $e');
        }
      }

      // 3. If Hubcloud redirect
      if (downloadUrl.contains('hubcloud') || downloadUrl.contains('gpdl')) {
        try {
          final resolvedUrl = await VcloudExtractorService().resolveHubCloudRedirect(downloadUrl);
          if (resolvedUrl != null && resolvedUrl.isNotEmpty) {
            downloadUrl = resolvedUrl;
            debugPrint('[DownloadManager] Resolved HubCloud redirect to: $downloadUrl');
          }
        } catch (e) {
          debugPrint('[DownloadManager] resolveHubCloudRedirect error: $e');
        }
      }
    }

    // STRICT GUARDRAIL: Never pass a raw HTML webpage to the background downloader!
    final checkLower = downloadUrl.toLowerCase();
    if (checkLower.contains('vcloud.fit') ||
        checkLower.contains('vcloud.zip') ||
        (checkLower.contains('hubcloud') && checkLower.contains('/drive/')) ||
        (checkLower.contains('download.php') && !checkLower.contains('token=')) ||
        checkLower.contains('nexdrive') ||
        checkLower.contains('vgmlink')) {
      throw Exception('Could not extract direct media download link from $url');
    }

    final bool isHubCloud = downloadUrl.contains('hubcloud') ||
        downloadUrl.contains('gpdl') ||
        url.contains('hubcloud') ||
        url.contains('gpdl');

    final bool finalIs10Gbps = is10Gbps ||
        isHubCloud ||
        (providerName?.toLowerCase().contains('10gbps') ?? false);

    final isStorageOrGoogle = downloadUrl.contains('googleusercontent.com') ||
        downloadUrl.contains('google.com') ||
        downloadUrl.contains('r2.dev') ||
        downloadUrl.contains('r2.cloudflarestorage.com') ||
        downloadUrl.contains('cloudflarestorage') ||
        downloadUrl.contains('gdrive') ||
        downloadUrl.contains('fsl') ||
        downloadUrl.contains('fslv2');
    if (isStorageOrGoogle) {
      finalHeaders = null;
    }

    final rawExt = (fileExtension ?? extractExtension(downloadUrl)).trim();
    final ext = rawExt.isEmpty
        ? '.mp4'
        : (rawExt.startsWith('.') ? rawExt : '.$rawExt');
    final safeTitle = _buildSafeTitle(title, season, episode, qualityLabel);
    final ts = DateTime.now().millisecondsSinceEpoch;

    final supportDir = await getApplicationSupportDirectory();
    final publicDir = await getDownloadDirectory();

    final hasSpace = await _ensureEnoughFreeSpace(
      supportDir.path,
      estimatedBytes: fileSizeBytes ?? 0,
      isHls: downloadUrl.toLowerCase().contains('.m3u8'),
      context: context,
    );
    if (!hasSpace) {
      throw Exception('Insufficient storage space');
    }

    final publicFilePath = p.join(publicDir.path, '$safeTitle$ext');
    final segmentDir = p.join(supportDir.path, '.direct_${safeTitle}_$ts');
    final shouldQueue = _activeRunningCount >= _maxConcurrentDownloads;

    final item = DownloadItem(
      id: ts.toString(),
      url: downloadUrl,
      title: title,
      season: season,
      episode: episode,
      posterUrl: posterUrl,
      fileExtension: ext,
      status: shouldQueue ? DownloadStatus.pending : DownloadStatus.downloading,
      runtime: runtime,
      qualityLabel: qualityLabel,
      audioLabel: audioLabel,
      tmdbId: tmdbId,
      mediaType: mediaType,
      providerName: providerName,
      totalBytes: fileSizeBytes ?? 0,
      localPath: publicFilePath,
      segmentDirectory: segmentDir,
      urlObtainedAt: DateTime.now(),
      headers: finalHeaders,
      originalEmbedUrl: originalEmbedUrl,
      is10Gbps: finalIs10Gbps,
    );

    _downloads.insert(0, item);
    _updateController.add(item);
    await _saveDownloads();

    if (shouldQueue) {
      debugPrint('⏳ Queued direct download ${item.id} (${item.displayName})');
      return item;
    }

    try {
      await _launchItem(item);
      _updateController.add(item);
      onDownloadUpdate?.call(item);
    } catch (e) {
      item.status = DownloadStatus.failed;
      item.error = 'Download failed. Please try again.';
      await _saveDownloads();
      _updateController.add(item);
      onDownloadUpdate?.call(item);
    }

    return item;
  }

  Future<void> clearCompleted({bool deleteFile = false}) async {
    final completedIds = _downloads
        .where((d) => d.status == DownloadStatus.completed)
        .map((d) => d.id)
        .toList();
    await deleteDownloads(completedIds, deleteFile: deleteFile);
  }

  DownloadItem? _findById(String id) {
    for (final d in _downloads) {
      if (d.id == id) return d;
    }
    return null;
  }

  /// Generate a collision-resistant notification ID from the download item ID.
  static int _notificationId(String itemId) {
    final ts = int.tryParse(itemId) ?? itemId.hashCode;
    return ts.abs() % 2147483647;
  }

  /// The foreground service notification ID used by flutter_background_service.
  /// Must match the value in BackgroundDownloadService.initialize().
  static const int _foregroundServiceNotifId = 888;

  /// Stop the background service and dismiss the foreground notification
  /// if there are no more active (downloading/pending/converting) downloads.
  void _stopBackgroundServiceIfIdle() {
    final hasActive = _downloads.any((d) =>
        d.status == DownloadStatus.downloading ||
        d.status == DownloadStatus.pending ||
        d.status == DownloadStatus.converting);

    if (!hasActive) {
      debugPrint('🛑 No active downloads — scheduling idle background service stop');
      // Cancel ONLY the foreground service notification (888); background isolate
      // stops itself via its guarded idle timer only if `downloaders` is still empty.
      _notifService.cancel(_foregroundServiceNotifId);
      Future.delayed(const Duration(seconds: 3), () {
        final stillIdle = !_downloads.any((d) =>
            d.status == DownloadStatus.downloading ||
            d.status == DownloadStatus.pending ||
            d.status == DownloadStatus.converting);
        if (stillIdle) {
          FlutterBackgroundService().invoke('stopService');
        }
      });
    }
  }

  Future<void> _loadDownloads() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final data = prefs.getString(_downloadsKey);
      if (data != null) {
        final List<dynamic> jsonList = jsonDecode(data);
        final parsed = <DownloadItem>[];
        for (final entry in jsonList) {
          if (entry is Map<String, dynamic>) {
            try {
              parsed.add(DownloadItem.fromJson(entry));
            } catch (e) {
              debugPrint('Skipping corrupt download entry: $e');
            }
          }
        }
        _downloads
          ..clear()
          ..addAll(parsed);
      }
    } catch (e) {
      debugPrint('Error loading downloads: $e');
    }
  }

  Future<void> _saveDownloads() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      // Merge completion state written by the background isolate while UI isolate
      // was busy, preventing cross-isolate clobbering of finished items.
      final existingRaw = prefs.getString(_downloadsKey);
      if (existingRaw != null) {
        try {
          final List<dynamic> diskList = jsonDecode(existingRaw);
          final diskById = <String, Map<String, dynamic>>{};
          for (final e in diskList) {
            if (e is Map<String, dynamic> && e['id'] != null) {
              diskById[e['id'].toString()] = e;
            }
          }
          for (final mem in _downloads) {
            final disk = diskById[mem.id];
            if (disk != null &&
                disk['status'] == DownloadStatus.completed.index &&
                mem.status != DownloadStatus.completed) {
              mem.status = DownloadStatus.completed;
              mem.progress = 1.0;
              if (disk['localPath'] is String) {
                mem.localPath = disk['localPath'] as String;
              }
              if (disk['completedAt'] is String) {
                mem.completedAt = DateTime.tryParse(disk['completedAt'] as String);
              }
            }
          }
        } catch (_) {}
      }
      final data = jsonEncode(_downloads.map((d) => d.toJson()).toList());
      await prefs.setString(_downloadsKey, data);
    } catch (e) {
      debugPrint('Error saving downloads: $e');
    }
  }

  /// Debounced save — at most once per 5 seconds during active downloads.
  /// Use for progress updates; use _saveDownloads() for critical events.
  void _saveDownloadsDebounced() {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(seconds: 5), () {
      _saveDownloads();
    });
  }

  DownloadItem? getDownloadByUrl(String url) {
    for (final d in _downloads) {
      if (d.url == url) return d;
    }
    return null;
  }

  // ═══════════════════════════════════════════════════════════
  //  RE-EXTRACTION & RESILIENT RESUME
  // ═══════════════════════════════════════════════════════════

  /// Triggered when CDN links expire during download.
  /// Re-extracts a fresh stream URL from the saved embed URL,
  /// cleans corrupted partial segments, and restarts the download.
  Future<void> _reExtractAndResume(DownloadItem item) async {
    debugPrint('🔄 Re-extracting for: ${item.title}');

    try {
      // Phase 0: Clear ALL cached URLs for this embed/ID if exists to force truly fresh extraction
      if (item.originalEmbedUrl != null && item.originalEmbedUrl!.isNotEmpty) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('extract_${item.originalEmbedUrl}');
        debugPrint('🧹 Cleared extraction cache for: ${item.originalEmbedUrl}');
      }

      String? freshM3u8;
      Map<String, String>? freshHeaders;

      final embedLower = (item.originalEmbedUrl ?? '').toLowerCase();
      final bool isDirectVcloudPage = embedLower.contains('vcloud') ||
          embedLower.contains('v-cloud') ||
          embedLower.contains('hubcloud') ||
          embedLower.contains('nexdrive') ||
          embedLower.contains('vgmlink');
      final bool isVcloud = item.originalEmbedUrl?.startsWith('mock_vcloud://') == true;

      if (isDirectVcloudPage && item.originalEmbedUrl != null) {
        debugPrint('🔄 Re-extracting VCloud page link: ${item.originalEmbedUrl}');
        try {
          final streamRes = await SitePostExtractor.instance
              .resolveVcloudStream(item.originalEmbedUrl!)
              .timeout(const Duration(seconds: 20));
          final candidate = streamRes.fslv2Url ??
              streamRes.fslUrl ??
              streamRes.fastDlUrl ??
              streamRes.pixeldrainUrl ??
              streamRes.tenGbpsUrl;
          if (candidate != null && candidate.isNotEmpty) {
            freshM3u8 = candidate;
            item.url = candidate;
          } else {
            final servers = await VcloudExtractorService()
                .extractVcloud(item.originalEmbedUrl!)
                .timeout(const Duration(seconds: 20));
            final srv = servers['Server 2'] ??
                servers['Server 1'] ??
                servers['PixelServer'];
            if (srv != null && srv.isNotEmpty) {
              freshM3u8 = srv;
              item.url = srv;
            }
          }
        } catch (e) {
          debugPrint('⚠️ Direct VCloud page re-extraction failed: $e');
        }
      }

      if ((freshM3u8 == null || freshM3u8.isEmpty) && isVcloud && item.tmdbId != null && item.mediaType != null) {
        debugPrint('🔄 Re-extracting Vcloud stream for TMDB ID: ${item.tmdbId}');
        try {
          final resolvedResMap = await VcloudExtractorService().fetchStreamLinks(
            tmdbId: item.tmdbId!,
            mediaType: item.mediaType!,
            title: item.title,
            season: item.season > 0 ? item.season : null,
            episode: item.episode > 0 ? item.episode : null,
          ).timeout(
            const Duration(seconds: 20),
            onTimeout: () => <String, Map<String, String>>{},
          );

          String serverKey = 'Server 1';
          if (item.providerName != null) {
            final prov = item.providerName!.toLowerCase();
            if (prov.contains(' 2') || prov.contains('server 2')) {
              serverKey = 'Server 2';
            } else if (prov.contains(' 3') || prov.contains('server 3')) {
              serverKey = 'Server 3';
            }
          }

          String? freshDirectUrl;
          if (item.qualityLabel != null) {
            final resKey = item.qualityLabel!.toLowerCase().trim();
            final matchedResKey = resolvedResMap.keys.cast<String?>().firstWhere(
              (k) => k!.toLowerCase().trim() == resKey,
              orElse: () => null,
            );
            if (matchedResKey != null) {
              freshDirectUrl = resolvedResMap[matchedResKey]?[serverKey];
            }
          }

          if (freshDirectUrl == null || freshDirectUrl.isEmpty) {
            for (final res in resolvedResMap.keys) {
              final url = resolvedResMap[res]?[serverKey];
              if (url != null && url.isNotEmpty) {
                freshDirectUrl = url;
                break;
              }
            }
          }

          if (freshDirectUrl != null && freshDirectUrl.isNotEmpty) {
            if (freshDirectUrl.contains('hubcloud') || freshDirectUrl.contains('gpdl')) {
              debugPrint('[DownloadManager] Resolving HubCloud redirect during resume: $freshDirectUrl');
              final resolvedUrl = await VcloudExtractorService().resolveHubCloudRedirect(freshDirectUrl);
              if (resolvedUrl != null && resolvedUrl.isNotEmpty) {
                freshDirectUrl = resolvedUrl;
              }
            }

            final Map<String, String> payloadMap = {};
            resolvedResMap.forEach((res, serversMap) {
              final url = serversMap[serverKey];
              if (url != null && url.isNotEmpty) {
                payloadMap[res] = url;
              }
            });
            if (payloadMap.isNotEmpty) {
              final base64Payload = base64Encode(utf8.encode(jsonEncode(payloadMap)));
              item.originalEmbedUrl = 'mock_vcloud://$base64Payload';
            }
            item.url = freshDirectUrl;
            freshM3u8 = freshDirectUrl;
            final isStorageOrGoogle = freshDirectUrl.contains('googleusercontent.com') ||
                freshDirectUrl.contains('google.com') ||
                freshDirectUrl.contains('r2.dev') ||
                freshDirectUrl.contains('r2.cloudflarestorage.com') ||
                freshDirectUrl.contains('cloudflarestorage') ||
                freshDirectUrl.contains('gdrive') ||
                freshDirectUrl.contains('fsl') ||
                freshDirectUrl.contains('fslv2');
            if (isStorageOrGoogle) {
              freshHeaders = null;
            } else {
              freshHeaders = const {
                'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
              };
            }
            item.headers = freshHeaders;
            debugPrint('✅ Resolved fresh Vcloud URL: $freshDirectUrl');
          }
        } catch (e) {
          debugPrint('⚠️ Vcloud re-extraction failed: $e');
        }
      }

      // VidNest/Peachify re-extraction REMOVED for downloads
      // Skipping directly to webview fallback if Vcloud failed

      // Fallback: Webview extraction if tmdbId/mediaType not present or failed to resolve
      if (freshM3u8 == null || freshM3u8.isEmpty) {
        if (item.originalEmbedUrl == null || item.originalEmbedUrl!.isEmpty) {
          debugPrint('⚠ No originalEmbedUrl saved — cannot fallback for ${item.title}');
          item.status = DownloadStatus.failed;
          item.error = 'Link expired. No embed URL saved for recovery.';
          _updateController.add(item);
          onDownloadUpdate?.call(item);
          _saveDownloads();
          return;
        }

        debugPrint('🔄 Falling back to webview re-extraction from: ${item.originalEmbedUrl}');
        final extractor = VideoExtractorService();
        freshM3u8 = await extractor.extractVideoUrl(
          item.originalEmbedUrl!,
          bypassCache: true,
        ).timeout(
          const Duration(seconds: 20),
          onTimeout: () => null,
        );

        // Retry once if first attempt fails
        if (freshM3u8 == null || freshM3u8.isEmpty) {
          debugPrint('🔄 First fallback re-extraction failed, retrying...');
          await Future.delayed(const Duration(seconds: 2));
          freshM3u8 = await extractor.extractVideoUrl(
            item.originalEmbedUrl!,
            bypassCache: true,
          ).timeout(
            const Duration(seconds: 20),
            onTimeout: () => null,
          );
        }
      }

      if (freshM3u8 == null || freshM3u8.isEmpty) {
        debugPrint('❌ Re-extraction failed for ${item.title}');
        item.status = DownloadStatus.failed;
        item.error = 'Re-extraction failed. Try again later.';
        _updateController.add(item);
        onDownloadUpdate?.call(item);
        _saveDownloads();
        return;
      }

      debugPrint('✅ Got fresh M3U8: $freshM3u8');

      // Phase 2: Parse fresh master playlist to find matching quality
      String? freshVideoUrl;
      String? freshAudioUrl;
      String? freshSubtitleUrl;

      try {
        final parser = M3u8Parser();
        final masterData = await parser.parse(freshM3u8, headers: freshHeaders);

        // Match by qualityLabel
        if (item.qualityLabel != null && masterData.variants.isNotEmpty) {
          final match = masterData.variants.cast<StreamVariant?>().firstWhere(
            (v) => v!.qualityLabel == item.qualityLabel,
            orElse: () => null,
          );
          if (match != null) {
            freshVideoUrl = match.url;
            debugPrint('✅ Matched quality: ${item.qualityLabel} → ${match.url}');
          } else {
            // Fallback: use first variant
            freshVideoUrl = masterData.variants.first.url;
            debugPrint('⚠ Quality label not found, using first: ${masterData.variants.first.qualityLabel}');
          }
        } else if (masterData.variants.isNotEmpty) {
          freshVideoUrl = masterData.variants.first.url;
        }

        // Match audio track by name
        if (item.audioLabel != null && masterData.audioTracks.isNotEmpty) {
          final audioMatch = masterData.audioTracks.cast<AudioTrack?>().firstWhere(
            (a) => a!.name == item.audioLabel || a.displayName == item.audioLabel,
            orElse: () => null,
          );
          if (audioMatch != null) {
            freshAudioUrl = audioMatch.url;
            debugPrint('✅ Matched audio: ${item.audioLabel}');
          } else if (masterData.audioTracks.isNotEmpty) {
            freshAudioUrl = masterData.audioTracks.first.url;
          }
        }

        // Match subtitle track by name
        if (item.subtitleLabel != null && masterData.subtitles.isNotEmpty) {
          final subMatch = masterData.subtitles.cast<SubtitleTrack?>().firstWhere(
            (s) => s!.name == item.subtitleLabel,
            orElse: () => null,
          );
          if (subMatch != null) {
            freshSubtitleUrl = subMatch.url;
          }
        }
      } catch (e) {
        debugPrint('⚠ Master playlist parsing failed, using raw M3U8 as video URL: $e');
        freshVideoUrl = freshM3u8;
      }

      freshVideoUrl ??= freshM3u8;

      final isStorageOrGoogle = freshVideoUrl.contains('googleusercontent.com') ||
          freshVideoUrl.contains('google.com') ||
          freshVideoUrl.contains('r2.dev') ||
          freshVideoUrl.contains('r2.cloudflarestorage.com') ||
          freshVideoUrl.contains('cloudflarestorage') ||
          freshVideoUrl.contains('gdrive') ||
          freshVideoUrl.contains('fsl') ||
          freshVideoUrl.contains('fslv2');
      if (isStorageOrGoogle) {
        freshHeaders = null;
        item.headers = null;
      }

      // Phase 3: Clean corrupted partial segments
      if (item.segmentDirectory != null) {
        await _cleanCorruptedSegments(item.segmentDirectory!);
      }

      // Phase 4: Restart download with fresh URLs
      debugPrint('🚀 Restarting download with fresh URLs for ${item.title}');
      item.url = freshVideoUrl;
      if (item.isHls) {
        item.videoStreamUrl = freshVideoUrl;
        if (freshAudioUrl != null) item.audioStreamUrl = freshAudioUrl;
        if (freshSubtitleUrl != null) item.subtitleStreamUrl = freshSubtitleUrl;
      }
      item.status = DownloadStatus.downloading;
      item.error = null;
      item.urlObtainedAt = DateTime.now();

      await _launchItem(item);

      _updateController.add(item);
      onDownloadUpdate?.call(item);
      await _saveDownloads();
    } catch (e) {
      debugPrint('❌ Re-extraction error: $e');
      item.status = DownloadStatus.failed;
      item.error = 'Download link expired. Tap \u25b6 to retry.';
      _updateController.add(item);
      onDownloadUpdate?.call(item);
      await _saveDownloads();
      await _processQueue();
      _stopBackgroundServiceIfIdle();
    }
  }

  /// Delete corrupted/partial segment files that may have been
  /// partially written when the download was interrupted.
  Future<void> _cleanCorruptedSegments(String segmentDir) async {
    try {
      final dir = Directory(segmentDir);
      if (!await dir.exists()) return;

      final files = await dir.list().toList();
      files.sort((a, b) => a.path.compareTo(b.path));

      int cleaned = 0;
      for (final entity in files) {
        if (entity is! File) continue;
        final file = entity;
        final size = await file.length();
        final isPart = file.path.endsWith('.part');

        if (isPart || (size > 0 && size < 1024)) {
          debugPrint('🧹 Deleting partial/corrupted segment: ${p.basename(file.path)} (${size}B)');
          await file.delete();
          cleaned++;
        }
      }

      if (cleaned > 0) {
        debugPrint('🧹 Cleaned $cleaned corrupted segments');
      }
    } catch (e) {
      debugPrint('⚠ Segment cleanup error: $e');
    }
  }
}
