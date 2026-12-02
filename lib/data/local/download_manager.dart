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
import '../../services/extraction/movie_site_scraper_service.dart';
import '../../services/extraction/series_vcloud_repository.dart';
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
  String? localPosterPath;
  final String? logoUrl;
  String? localLogoPath;
  final String? backdropUrl;
  final String? description;
  final List<String>? genres;
  final int? year;
  final String? episodeTitle;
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

  // ── Resilient resume: permanent raw VCloud URL & original embed URL ──
  String? vcloudUrl;
  String? originalEmbedUrl;

  // ── URL freshness tracking: strict 1-hour direct link TTL (3,600,000 ms) ──
  static const int directLinkTtlMs = 3600000;
  int? directUrlSavedAt;
  DateTime? urlObtainedAt;

  final int? runtime;
  bool is10Gbps;

  DownloadItem({
    required this.id,
    required this.url,
    required this.title,
    required this.season,
    required this.episode,
    this.posterUrl,
    this.localPosterPath,
    this.logoUrl,
    this.localLogoPath,
    this.backdropUrl,
    this.description,
    this.genres,
    this.year,
    this.episodeTitle,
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
    this.vcloudUrl,
    this.originalEmbedUrl,
    this.directUrlSavedAt,
    this.urlObtainedAt,
    this.muxPhase = '',
    this.muxProgress = 0.0,
    this.muxMethod = '',
    this.muxElapsedMs = 0,
    this.runtime,
    this.is10Gbps = false,
  }) : createdAt = createdAt ?? DateTime.now();

  static final RegExp _trailingBrandPattern = RegExp(
    r'[\s._-]+DanieWatch\s*$',
    caseSensitive: false,
  );
  static final RegExp _trailingQualityPattern = RegExp(
    r'[\s._-]+(?:360p|480p|720p|1080p|1440p|2160p|4K|2K|UHD|FHD|HD|SD)\s*$',
    caseSensitive: false,
  );
  static final RegExp _trailingCompleteSeasonPattern = RegExp(
    r'[\s._-]+Complete[\s._-]+S\d+\s*$',
    caseSensitive: false,
  );

  /// Strips filename/download tags (e.g. `480p DanieWatch`, `720p`, `DanieWatch`)
  /// so downloaded videos display clean titles matching online playback.
  static String sanitizeDisplayTitle(String raw) {
    var cleaned = raw.trim();
    if (cleaned.isEmpty) return cleaned;
    // Strip iteratively in case both quality and brand suffixes exist
    for (var i = 0; i < 3; i++) {
      final before = cleaned;
      cleaned = cleaned.replaceAll(_trailingBrandPattern, '').trim();
      cleaned = cleaned.replaceAll(_trailingQualityPattern, '').trim();
      cleaned = cleaned.replaceAll(_trailingCompleteSeasonPattern, '').trim();
      if (cleaned == before) break;
    }
    return cleaned.isEmpty ? raw.trim() : cleaned;
  }

  /// Clean title without quality / `DanieWatch` filename suffixes.
  String get cleanTitle {
    var t = sanitizeDisplayTitle(title);
    if (season > 0 && episode > 0) {
      t = t
          .replaceAll(
            RegExp(
              r'\s*S0*' + season.toString() + r'[\s._-]*E0*' + episode.toString() + r'\b',
              caseSensitive: false,
            ),
            '',
          )
          .replaceAll(
            RegExp(
              r'\bS0*' + season.toString() + r'[\s._-]*E0*' + episode.toString() + r'\s*',
              caseSensitive: false,
            ),
            '',
          )
          .trim();
    }
    return t.isEmpty ? sanitizeDisplayTitle(title) : t;
  }

  String get displayName {
    final cleaned = cleanTitle;
    if (season > 0 && episode > 0) {
      final s = season.toString().padLeft(2, '0');
      final e = episode.toString().padLeft(2, '0');
      return 'S$s E$e $cleaned';
    }
    return cleaned;
  }

  /// Effective local logo file path if downloaded and present on disk.
  String? get existingLocalLogoPath {
    final lp = localLogoPath;
    if (lp != null && lp.isNotEmpty) {
      try {
        final f = File(lp);
        if (f.existsSync() && f.lengthSync() > 64) return lp;
      } catch (_) {}
    }
    return null;
  }

  /// Effective local poster file path if downloaded and present on disk.
  String? get existingLocalPosterPath {
    final pp = localPosterPath;
    if (pp != null && pp.isNotEmpty) {
      try {
        final f = File(pp);
        if (f.existsSync() && f.lengthSync() > 64) return pp;
      } catch (_) {}
    }
    return null;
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

  bool get isHls =>
      (videoStreamUrl?.contains('.m3u8') ?? false) ||
      url.contains('.m3u8') ||
      (segmentDirectory != null &&
          p.basename(segmentDirectory!).startsWith('.segments_'));

  /// Returns true if [candidate] is a raw VCloud/HubCloud/NexDrive landing page
  /// rather than an extracted direct download URL.
  static bool isLandingOrRawVcloudUrl(String? candidate) {
    if (candidate == null || candidate.trim().isEmpty) return false;
    final lower = candidate.trim().toLowerCase();
    if (SeriesVcloudRepository.isVcloudLink(lower) &&
        !lower.contains('r2.dev') &&
        !lower.contains('r2.cloudflarestorage.com') &&
        !lower.contains('fsl') &&
        !lower.contains('gpdl') &&
        !(lower.contains('download.php') && lower.contains('token='))) {
      return true;
    }
    return lower.contains('nexdrive') ||
        lower.contains('nextdrive') ||
        lower.contains('vgmlink') ||
        lower.contains('gdflix') ||
        lower.contains('gdlink') ||
        lower.contains('vegadrive') ||
        lower.contains('fastdl.zip') ||
        lower.contains('filebee') ||
        (lower.contains('download.php') && !lower.contains('token=')) ||
        (lower.contains('hubcloud') && lower.contains('/drive/'));
  }

  /// True for any incomplete download (`queued`/`pending`, `downloading`, `paused`, `failed`).
  bool get isIncomplete =>
      status == DownloadStatus.pending ||
      status == DownloadStatus.downloading ||
      status == DownloadStatus.paused ||
      status == DownloadStatus.failed;

  /// True when a non-empty extracted direct download URL is currently present.
  bool get hasDirectUrl =>
      url.trim().isNotEmpty && !isLandingOrRawVcloudUrl(url);

  /// True when this incomplete item holds a direct URL whose age is `>= 1 hour`
  /// (`3,600,000 ms`) and should be actively cleared.
  bool shouldPurgeDirectLink({int? nowMs}) {
    if (!isIncomplete) return false;
    if (url.isEmpty && videoStreamUrl == null && directUrlSavedAt == null) {
      return false;
    }
    final savedAt =
        directUrlSavedAt ?? urlObtainedAt?.millisecondsSinceEpoch ?? 0;
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return (now - savedAt) >= directLinkTtlMs;
  }

  /// True when this incomplete item's direct link was cleared or is `>= 1 hour` old.
  bool isDirectLinkExpired({int? nowMs}) {
    if (!isIncomplete) return false;
    if (!hasDirectUrl) return true;
    final savedAt =
        directUrlSavedAt ?? urlObtainedAt?.millisecondsSinceEpoch ?? 0;
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return (now - savedAt) >= directLinkTtlMs;
  }

  /// Actively clears the expired direct download link while keeping permanent
  /// `vcloudUrl`, `downloadedBytes`, and partial `.part` progress intact.
  bool purgeExpiredDirectLink({int? nowMs}) {
    if (!shouldPurgeDirectLink(nowMs: nowMs)) return false;
    url = '';
    videoStreamUrl = null;
    audioStreamUrl = null;
    subtitleStreamUrl = null;
    directUrlSavedAt = null;
    urlObtainedAt = null;
    return true;
  }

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
      } else if (q.contains('720')) {
        bandwidth = 2500000;
      } else if (q.contains('480')) {
        bandwidth = 1500000;
      } else if (q.contains('360')) {
        bandwidth = 800000;
      }
      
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
        'localPosterPath': localPosterPath,
        'logoUrl': logoUrl,
        'localLogoPath': localLogoPath,
        'backdropUrl': backdropUrl,
        'description': description,
        'genres': genres,
        'year': year,
        'episodeTitle': episodeTitle,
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
        'vcloudUrl': vcloudUrl,
        'originalEmbedUrl': originalEmbedUrl,
        'directUrlSavedAt': directUrlSavedAt,
        'urlObtainedAt': urlObtainedAt?.toIso8601String(),
        'tmdbId': tmdbId,
        'mediaType': mediaType,
        'providerName': providerName,
        'headers': headers,
        'runtime': runtime,
        'is10Gbps': is10Gbps,
      };

  factory DownloadItem.fromJson(Map<String, dynamic> json) {
    final parsedOrig = json['originalEmbedUrl'] as String?;
    final parsedObtained = json['urlObtainedAt'] != null
        ? DateTime.tryParse(json['urlObtainedAt'])
        : null;
    final rawVcloud = json['vcloudUrl'] as String?;
    final effectiveVcloud = (rawVcloud != null && rawVcloud.trim().isNotEmpty)
        ? rawVcloud.trim()
        : ((parsedOrig != null &&
                SeriesVcloudRepository.isVcloudLink(parsedOrig))
            ? parsedOrig.trim()
            : null);
    final parsedSavedAt = (json['directUrlSavedAt'] as num?)?.toInt() ??
        parsedObtained?.millisecondsSinceEpoch;

    return DownloadItem(
      id: json['id'],
      url: json['url'] ?? '',
      title: json['title'],
      season: json['season'],
      episode: json['episode'],
      posterUrl: json['posterUrl'],
      localPosterPath: json['localPosterPath'] as String?,
      logoUrl: json['logoUrl'] as String?,
      localLogoPath: json['localLogoPath'] as String?,
      backdropUrl: json['backdropUrl'] as String?,
      description: json['description'] as String?,
      genres: json['genres'] != null
          ? List<String>.from(json['genres'] as List)
          : null,
      year: (json['year'] as num?)?.toInt(),
      episodeTitle: json['episodeTitle'] as String?,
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
      vcloudUrl: effectiveVcloud,
      originalEmbedUrl: parsedOrig,
      directUrlSavedAt: parsedSavedAt,
      urlObtainedAt: parsedObtained,
      tmdbId: json['tmdbId'],
      mediaType: json['mediaType'],
      providerName: json['providerName'],
      headers: json['headers'] != null
          ? Map<String, String>.from(json['headers'])
          : null,
      runtime: json['runtime'] as int?,
      is10Gbps: json['is10Gbps'] as bool? ?? false,
    );
  }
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
  Timer? _expiryCheckTimer;

  /// Injectable clock & extractor hooks (production defaults; overridden in unit tests).
  int Function() clock = () => DateTime.now().millisecondsSinceEpoch;
  Future<Map<String, String>> Function(String vcloudUrl)?
      vcloudExtractorOverride;
  Future<void> Function(DownloadItem item, {bool replaceExisting})?
      launchItemOverride;

  @visibleForTesting
  Future<void> seedForTesting(
    List<DownloadItem> items, {
    int Function()? testClock,
    Future<Map<String, String>> Function(String vcloudUrl)? testVcloudExtractor,
    Future<void> Function(DownloadItem item, {bool replaceExisting})?
        testLauncher,
  }) async {
    _expiryCheckTimer?.cancel();
    _saveDebounce?.cancel();
    if (testClock != null) clock = testClock;
    vcloudExtractorOverride = testVcloudExtractor;
    launchItemOverride = testLauncher;
    _isInitialized = true;
    _initFuture = Future.value();
    _downloads
      ..clear()
      ..addAll(items);
    await _saveDownloads();
  }

  @visibleForTesting
  void resetTestingOverrides() {
    _expiryCheckTimer?.cancel();
    _saveDebounce?.cancel();
    clock = () => DateTime.now().millisecondsSinceEpoch;
    vcloudExtractorOverride = null;
    launchItemOverride = null;
    _downloads.clear();
  }

  final _completeController = StreamController<DownloadItem>.broadcast();
  Stream<DownloadItem> get completeStream => _completeController.stream;

  @Deprecated('Use updateStream instead')
  Function(DownloadItem)? onDownloadUpdate;
  @Deprecated('Use completeStream instead')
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
      await purgeExpiredDirectLinks();
      for (final d in _downloads) {
        _updateController.add(d);
      }
    } catch (e) {
      debugPrint('⚠️ _loadDownloads error: $e');
    }

    _expiryCheckTimer?.cancel();
    _expiryCheckTimer = Timer.periodic(
      const Duration(seconds: 60),
      (_) => unawaited(purgeExpiredDirectLinks()),
    );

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

    // ── Link Expired: CDN token expired (401/403/404/410), trigger re-extraction ──
    service.on('linkExpired').listen((data) {
      if (data == null) return;
      final id = data['id'] as String?;
      if (id == null) return;
      final item = _findById(id);
      if (item == null) return;

      debugPrint('🔗 Link expired for ${item.title} — attempting re-extraction');
      item.url = '';
      item.videoStreamUrl = null;
      item.directUrlSavedAt = null;
      item.urlObtainedAt = null;
      item.status = DownloadStatus.downloading;
      item.error = null;
      _updateController.add(item);
      onDownloadUpdate?.call(item);
      _saveDownloads();

      // Trigger async re-extraction from saved permanent vcloudUrl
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

      if (!item.hasDirectUrl || item.isDirectLinkExpired(nowMs: clock())) {
        unawaited(resumeDownload(item.id));
        return;
      }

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
              if (context != null && context.mounted) {
                _showPermissionSettingsDialog(context);
              } else {
                _showPermissionSettingsDialog(null);
              }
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

  /// Purges expired direct download links (`>= 1 hour` / `3,600,000 ms`) across
  /// all incomplete downloads (`pending`/`queued`, `downloading`, `paused`, `failed`)
  /// while preserving permanent `vcloudUrl`, `downloadedBytes`, and `.part` progress.
  Future<int> purgeExpiredDirectLinks({int? nowMs}) async {
    final now = nowMs ?? clock();
    int purged = 0;
    final changedItems = <DownloadItem>[];
    for (final d in _downloads) {
      if (d.purgeExpiredDirectLink(nowMs: now)) {
        purged++;
        changedItems.add(d);
      }
    }
    if (purged > 0) {
      await _saveDownloads();
      for (final d in changedItems) {
        _updateController.add(d);
        onDownloadUpdate?.call(d);
      }
    }
    return purged;
  }

  /// Auto-resolves a permanent raw VCloud URL for [tmdbId] from `SeriesVcloudRepository`,
  /// `VcloudExtractorService`, or `SitePostExtractor` when omitted by callers.
  Future<String?> _autoResolveVcloudUrl({
    required int? tmdbId,
    String? mediaType,
    required String title,
    int season = 0,
    int episode = 0,
    String? qualityLabel,
  }) async {
    if (tmdbId == null || tmdbId <= 0) return null;
    final isTv = (mediaType == 'tv' || mediaType == 'series') || season > 0;
    final sNum = season > 0 ? season : 1;
    final eNum = episode > 0 ? episode : 1;
    final targetQ = (qualityLabel ?? '720p').toLowerCase().trim();

    // 1. Instant 0ms check in SeriesVcloudRepository
    final postUrl = MovieSiteScraperService.instance.getPostUrl(tmdbId);
    if (isTv && postUrl != null && postUrl.isNotEmpty) {
      final vEp =
          SeriesVcloudRepository.instance.getEpisode(postUrl, sNum, eNum);
      if (vEp != null && vEp.vcloudUrls.isNotEmpty) {
        final exact = vEp.getVcloudUrl(targetQ);
        if (exact != null && exact.isNotEmpty) return exact;
        final bestQ = vEp.bestQuality;
        if (bestQ != null && vEp.vcloudUrls[bestQ]?.isNotEmpty == true) {
          return vEp.vcloudUrls[bestQ];
        }
        return vEp.vcloudUrls.values.first;
      }
    }

    if (launchItemOverride != null) {
      // Avoid external HTTP requests when running isolated unit tests
      return null;
    }

    final cleanTitle = title
        .replaceAll(
            RegExp(r'\s+(?:480p|720p|1080p|2160p|4K).*$', caseSensitive: false),
            '')
        .replaceAll(RegExp(r'\s+DanieWatch$', caseSensitive: false), '')
        .trim();

    // 2. VCloud DB resolution map (same source as ProviderRegistry's VCloudDBProvider)
    try {
      final dbMap = await VcloudExtractorService()
          .fetchResolutionLinksMap(
            tmdbId: tmdbId,
            mediaType: isTv ? 'tv' : 'movie',
            title: cleanTitle.isNotEmpty ? cleanTitle : title,
            season: isTv ? sNum : null,
            episode: isTv ? eNum : null,
          )
          .timeout(const Duration(seconds: 4), onTimeout: () => const {});
      if (dbMap.isNotEmpty) {
        for (final entry in dbMap.entries) {
          if (entry.key.toLowerCase().contains(targetQ) &&
              SeriesVcloudRepository.isVcloudLink(entry.value)) {
            return entry.value.trim();
          }
        }
        for (final entry in dbMap.entries) {
          if (SeriesVcloudRepository.isVcloudLink(entry.value)) {
            return entry.value.trim();
          }
        }
      }
    } catch (_) {}

    // 3. SitePostExtractor fallback if postUrl is known
    if (postUrl != null && postUrl.isNotEmpty) {
      try {
        final siteMap = await SitePostExtractor.instance
            .getAvailableResolutionsForContent(
              postUrl: postUrl,
              isMovie: !isTv,
              seasonNumber: isTv ? sNum : null,
              episodeNumber: isTv ? eNum : null,
            )
            .timeout(const Duration(seconds: 4), onTimeout: () => const {});
        for (final entry in siteMap.entries) {
          if (entry.key.toLowerCase().contains(targetQ) &&
              SeriesVcloudRepository.isVcloudLink(entry.value)) {
            return entry.value.trim();
          }
        }
        for (final entry in siteMap.entries) {
          if (SeriesVcloudRepository.isVcloudLink(entry.value)) {
            return entry.value.trim();
          }
        }
      } catch (_) {}
    }

    return null;
  }

  Future<void> _launchItem(
    DownloadItem item, {
    bool replaceExisting = false,
  }) async {
    if (launchItemOverride != null) {
      await launchItemOverride!(item, replaceExisting: replaceExisting);
      return;
    }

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
      replaceExisting: replaceExisting,
    );
  }

  Future<void> _processQueue() async {
    while (_activeRunningCount < _maxConcurrentDownloads) {
      // Oldest queued item first (items are inserted at index 0)
      final idx =
          _downloads.lastIndexWhere((d) => d.status == DownloadStatus.pending);
      if (idx == -1) break;

      final next = _downloads[idx];
      final nowMs = clock();
      next.purgeExpiredDirectLink(nowMs: nowMs);
      next.status = DownloadStatus.downloading;
      next.error = null;
      _updateController.add(next);
      onDownloadUpdate?.call(next);
      await _saveDownloads();

      try {
        if (!next.hasDirectUrl || next.isDirectLinkExpired(nowMs: nowMs)) {
          await _reExtractAndResume(next);
        } else {
          await _launchItem(next);
        }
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
    String? logoUrl,
    String? backdropUrl,
    String? description,
    List<String>? genres,
    int? year,
    String? episodeTitle,
    StreamVariant? variant,
    AudioTrack? audioTrack,
    SubtitleTrack? subtitleTrack,
    BuildContext? context,
    String? vcloudUrl,
    String? originalEmbedUrl,
    int? fileSizeBytes,
    int? tmdbId,
    String? mediaType,
    String? providerName,
    Map<String, String>? headers,
    int? runtime,
  }) async {
    await initialize();
    // ignore: use_build_context_synchronously
    final hasPermission = await requestPermissions(
      (context != null && context.mounted) ? context : null,
    );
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
      // ignore: use_build_context_synchronously
      context: (context != null && context.mounted) ? context : null,
    );
    if (!hasSpace) return null;

    final safeTitle = _buildSafeTitle(title, season, episode, qualityLbl);
    final nowMs = clock();

    final segmentDir = p.join(supportDir.path, '.segments_${safeTitle}_$nowMs');
    final publicMp4Path = p.join(publicDir.path, '$safeTitle.mp4');
    final shouldQueue = _activeRunningCount >= _maxConcurrentDownloads;

    String? resolvedVcloudUrl =
        (vcloudUrl != null && vcloudUrl.trim().isNotEmpty)
            ? vcloudUrl.trim()
            : ((originalEmbedUrl != null &&
                    SeriesVcloudRepository.isVcloudLink(originalEmbedUrl))
                ? originalEmbedUrl.trim()
                : null);
    resolvedVcloudUrl ??= await _autoResolveVcloudUrl(
      tmdbId: tmdbId,
      mediaType: mediaType,
      title: title,
      season: season,
      episode: episode,
      qualityLabel: qualityLbl,
    );

    final item = DownloadItem(
      id: nowMs.toString(),
      url: m3u8Url,
      title: DownloadItem.sanitizeDisplayTitle(title),
      season: season,
      episode: episode,
      posterUrl: posterUrl,
      logoUrl: logoUrl,
      backdropUrl: backdropUrl,
      description: description,
      genres: genres,
      year: year,
      episodeTitle: episodeTitle,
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
      vcloudUrl: resolvedVcloudUrl,
      originalEmbedUrl: originalEmbedUrl ?? resolvedVcloudUrl,
      directUrlSavedAt: nowMs,
      urlObtainedAt: DateTime.fromMillisecondsSinceEpoch(nowMs),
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
    unawaited(_cacheArtworkAssets(item));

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

    final hasStoredVcloud =
        item.vcloudUrl != null && item.vcloudUrl!.trim().isNotEmpty;
    if (item.is10Gbps && !hasStoredVcloud) {
      debugPrint('[DownloadManager] Resume not supported for 10Gbps download $id');
      return;
    }

    final runningOthers = _downloads
        .where(
          (d) =>
              d.id != id &&
              (d.status == DownloadStatus.downloading ||
                  d.status == DownloadStatus.converting),
        )
        .length;
    if (runningOthers >= _maxConcurrentDownloads) {
      item.status = DownloadStatus.pending;
      item.error = null;
      _updateController.add(item);
      onDownloadUpdate?.call(item);
      await _saveDownloads();
      return;
    }

    final nowMs = clock();
    // Enforce strict 1-hour (3,600,000 ms) direct link TTL before resuming!
    item.purgeExpiredDirectLink(nowMs: nowMs);

    item.status = DownloadStatus.downloading;
    item.error = null;
    _updateController.add(item);
    await _saveDownloads();

    if (!item.hasDirectUrl || item.isDirectLinkExpired(nowMs: nowMs)) {
      debugPrint(
        '🔗 Direct download link expired (>=1h or cleared) — re-extracting via VCloud for ${item.title}',
      );
      await _reExtractAndResume(item);
      return;
    }

    if (launchItemOverride != null) {
      await launchItemOverride!(item, replaceExisting: false);
      await _saveDownloads();
      _updateController.add(item);
      onDownloadUpdate?.call(item);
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

    final removedArtworkPaths = <String>{};
    for (final d in _downloads) {
      if (targetIds.contains(d.id)) {
        if (d.localPosterPath != null && d.localPosterPath!.isNotEmpty) {
          removedArtworkPaths.add(d.localPosterPath!);
        }
        if (d.localLogoPath != null && d.localLogoPath!.isNotEmpty) {
          removedArtworkPaths.add(d.localLogoPath!);
        }
      }
    }

    _downloads.removeWhere((d) => targetIds.contains(d.id));

    if (!kIsWeb && removedArtworkPaths.isNotEmpty) {
      final stillReferenced = <String>{};
      for (final d in _downloads) {
        if (d.localPosterPath != null) stillReferenced.add(d.localPosterPath!);
        if (d.localLogoPath != null) stillReferenced.add(d.localLogoPath!);
      }
      for (final artPath in removedArtworkPaths) {
        if (!stillReferenced.contains(artPath)) {
          try {
            final f = File(artPath);
            if (await f.exists()) await f.delete();
          } catch (_) {}
        }
      }
    }

    await _saveDownloads();
    if (lastRemoved != null) {
      _updateController.add(lastRemoved);
      onDownloadUpdate?.call(lastRemoved);
    }
    await _processQueue();
    _stopBackgroundServiceIfIdle();
  }

  /// Finds a downloaded item by its local file path or by media identity
  /// (used by Continue Watching so offline playback inherits local artwork & metadata).
  DownloadItem? findByLocalPathOrMedia({
    String? localPath,
    int? tmdbId,
    String? mediaType,
    int? season,
    int? episode,
  }) {
    final normPath = localPath?.trim();
    if (normPath != null && normPath.isNotEmpty) {
      final cleanPath = normPath.startsWith('file://')
          ? Uri.parse(normPath).toFilePath()
          : normPath;
      for (final d in _downloads) {
        if (d.localPath != null && d.localPath!.trim() == cleanPath) {
          return d;
        }
      }
    }
    if (tmdbId != null && tmdbId > 0) {
      final normType =
          (mediaType == 'tv' || mediaType == 'series') ? 'tv' : 'movie';
      for (final d in _downloads) {
        if (d.tmdbId != tmdbId) continue;
        final dType =
            (d.mediaType == 'tv' || d.mediaType == 'series' || d.season > 0)
                ? 'tv'
                : 'movie';
        if (mediaType != null && mediaType != 'offline' && dType != normType) {
          continue;
        }
        if (dType == 'tv') {
          if (season != null && d.season != season) continue;
          if (episode != null && d.episode != episode) continue;
        }
        return d;
      }
    }
    return null;
  }

  /// Downloads and caches poster + official title logo locally alongside the
  /// video so Downloads, Continue Watching, and the Pause Overlay render
  /// crisply even when completely offline.
  Future<void> _cacheArtworkAssets(DownloadItem item) async {
    if (kIsWeb || launchItemOverride != null) return;
    try {
      final supportDir = await getApplicationSupportDirectory();
      final assetsDir = Directory(p.join(supportDir.path, 'download_assets'));
      if (!await assetsDir.exists()) {
        await assetsDir.create(recursive: true);
      }

      final assetKey = (item.tmdbId != null && item.tmdbId! > 0)
          ? '${item.mediaType ?? (item.season > 0 ? 'tv' : 'movie')}_${item.tmdbId}'
          : item.id;

      bool changed = false;

      final rawPoster = item.posterUrl?.trim();
      if (rawPoster != null && rawPoster.isNotEmpty) {
        final fullPoster = rawPoster.startsWith('/')
            ? 'https://image.tmdb.org/t/p/w500$rawPoster'
            : rawPoster;
        if (fullPoster.startsWith('http://') ||
            fullPoster.startsWith('https://')) {
          final targetPath = p.join(assetsDir.path, 'poster_$assetKey.jpg');
          final saved = await _downloadAssetFile(fullPoster, targetPath);
          if (saved != null && item.localPosterPath != saved) {
            item.localPosterPath = saved;
            changed = true;
          }
        }
      }

      final rawLogo = item.logoUrl?.trim();
      if (rawLogo != null && rawLogo.isNotEmpty) {
        final fullLogo = rawLogo.startsWith('/')
            ? 'https://image.tmdb.org/t/p/w500$rawLogo'
            : rawLogo;
        if (fullLogo.startsWith('http://') || fullLogo.startsWith('https://')) {
          final targetPath = p.join(assetsDir.path, 'logo_$assetKey.png');
          final saved = await _downloadAssetFile(fullLogo, targetPath);
          if (saved != null && item.localLogoPath != saved) {
            item.localLogoPath = saved;
            changed = true;
          }
        }
      }

      if (changed) {
        await _saveDownloads();
        _updateController.add(item);
      }
    } catch (e) {
      debugPrint('[DownloadManager] Artwork cache warning: $e');
    }
  }

  Future<String?> _downloadAssetFile(String url, String targetPath) async {
    try {
      final outFile = File(targetPath);
      if (await outFile.exists() && await outFile.length() > 64) {
        return targetPath;
      }
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      try {
        final req = await client.getUrl(Uri.parse(url));
        final resp = await req.close().timeout(const Duration(seconds: 12));
        if (resp.statusCode != 200) return null;
        final bytes = await consolidateHttpClientResponseBytes(resp);
        if (bytes.length <= 64) return null;
        final tmp = File('$targetPath.tmp');
        await tmp.writeAsBytes(bytes, flush: true);
        if (await outFile.exists()) await outFile.delete();
        await tmp.rename(targetPath);
        return targetPath;
      } finally {
        client.close();
      }
    } catch (_) {
      return null;
    }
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
    String? logoUrl,
    String? backdropUrl,
    String? description,
    List<String>? genres,
    int? year,
    String? episodeTitle,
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
    String? vcloudUrl,
    String? originalEmbedUrl,
    bool is10Gbps = false,
  }) async {
    if (kIsWeb) throw UnsupportedError('Downloads are not supported on web.');
    await initialize();
    // ignore: use_build_context_synchronously
    final hasPermission = await requestPermissions(
      (context != null && context.mounted) ? context : null,
    );
    if (!hasPermission) {
      throw Exception('Storage permission denied');
    }

    var downloadUrl = url;
    Map<String, String>? finalHeaders = headers;
    String? resolvedVcloudUrl =
        (vcloudUrl != null && vcloudUrl.trim().isNotEmpty)
            ? vcloudUrl.trim()
            : (SeriesVcloudRepository.isVcloudLink(url)
                ? url.trim()
                : ((originalEmbedUrl != null &&
                        SeriesVcloudRepository.isVcloudLink(originalEmbedUrl))
                    ? originalEmbedUrl.trim()
                    : null));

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

      // Capture underlying permanent VCloud URL if `url` is an intermediate landing page
      if (resolvedVcloudUrl == null &&
          (lowerUrl.contains('nexdrive') ||
              lowerUrl.contains('vgmlink') ||
              lowerUrl.contains('fastdl') ||
              lowerUrl.contains('gdflix') ||
              lowerUrl.contains('filebee'))) {
        try {
          final landingVcloud = await SitePostExtractor.instance
              .extractVcloudFromLandingPublic(downloadUrl);
          if (landingVcloud != null &&
              SeriesVcloudRepository.isVcloudLink(landingVcloud)) {
            resolvedVcloudUrl = landingVcloud.trim();
          }
        } catch (_) {}
      }

      // 1. Try VcloudExtractorService first when override is provided, else SitePostExtractor + VcloudExtractorService
      if (vcloudExtractorOverride != null && resolvedVcloudUrl != null) {
        final servers = await vcloudExtractorOverride!(resolvedVcloudUrl);
        downloadUrl = servers['Server 2'] ??
            servers['Server 1'] ??
            servers['PixelServer'] ??
            servers['Server 3'] ??
            downloadUrl;
      } else {
        try {
          final streamRes =
              await SitePostExtractor.instance.resolveVcloudStream(downloadUrl);
          final extracted = streamRes.bestDownloadUrl;
          if (extracted != null &&
              extracted.isNotEmpty &&
              !extracted.toLowerCase().contains('vcloud') &&
              !(extracted.toLowerCase().contains('download.php') &&
                  !extracted.toLowerCase().contains('token='))) {
            downloadUrl = extracted;
            debugPrint(
                '[DownloadManager] SitePostExtractor resolved direct download URL: $downloadUrl');
          }
        } catch (e) {
          debugPrint('[DownloadManager] SitePostExtractor error: $e');
        }

        // 2. Try VcloudExtractorService fallback if still a landing page
        final currentLower = downloadUrl.toLowerCase();
        if (currentLower.contains('vcloud') ||
            currentLower.contains('hubcloud') ||
            (currentLower.contains('download.php') &&
                !currentLower.contains('token=')) ||
            currentLower.contains('/drive/')) {
          try {
            final servers =
                await VcloudExtractorService().extractVcloud(downloadUrl);
            if (servers.containsKey('Server 2') &&
                servers['Server 2']!.isNotEmpty) {
              downloadUrl = servers['Server 2']!;
            } else if (servers.containsKey('Server 1') &&
                servers['Server 1']!.isNotEmpty &&
                !(servers['Server 1']!.contains('download.php') &&
                    !servers['Server 1']!.contains('token='))) {
              downloadUrl = servers['Server 1']!;
            } else if (servers.containsKey('PixelServer') &&
                servers['PixelServer']!.isNotEmpty) {
              downloadUrl = servers['PixelServer']!;
            } else if (servers.containsKey('Server 3') &&
                servers['Server 3']!.isNotEmpty) {
              downloadUrl = servers['Server 3']!;
            }
            debugPrint(
                '[DownloadManager] VcloudExtractorService resolved direct download URL: $downloadUrl');
          } catch (e) {
            debugPrint('[DownloadManager] VcloudExtractorService error: $e');
          }
        }

        // 3. If Hubcloud redirect
        if (downloadUrl.contains('hubcloud') || downloadUrl.contains('gpdl')) {
          try {
            final resolvedUrl = await VcloudExtractorService()
                .resolveHubCloudRedirect(downloadUrl);
            if (resolvedUrl != null && resolvedUrl.isNotEmpty) {
              downloadUrl = resolvedUrl;
              debugPrint(
                  '[DownloadManager] Resolved HubCloud redirect to: $downloadUrl');
            }
          } catch (e) {
            debugPrint('[DownloadManager] resolveHubCloudRedirect error: $e');
          }
        }
      }
    }

    // Auto-resolve permanent raw VCloud URL if omitted by caller
    resolvedVcloudUrl ??= await _autoResolveVcloudUrl(
      tmdbId: tmdbId,
      mediaType: mediaType,
      title: title,
      season: season,
      episode: episode,
      qualityLabel: qualityLabel,
    );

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

    // Only treat as non-resumable 10Gbps when the EXTRACTED direct URL itself is a 10Gbps/HubCloud redirect
    final bool isExtractedHubCloud =
        downloadUrl.contains('hubcloud') || downloadUrl.contains('gpdl');

    final bool finalIs10Gbps = is10Gbps ||
        isExtractedHubCloud ||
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
    final nowMs = clock();

    final supportDir = await getApplicationSupportDirectory();
    final publicDir = await getDownloadDirectory();

    final hasSpace = await _ensureEnoughFreeSpace(
      supportDir.path,
      estimatedBytes: fileSizeBytes ?? 0,
      isHls: downloadUrl.toLowerCase().contains('.m3u8'),
      // ignore: use_build_context_synchronously
      context: (context != null && context.mounted) ? context : null,
    );
    if (!hasSpace) {
      throw Exception('Insufficient storage space');
    }

    final publicFilePath = p.join(publicDir.path, '$safeTitle$ext');
    final segmentDir = p.join(supportDir.path, '.direct_${safeTitle}_$nowMs');
    final shouldQueue = _activeRunningCount >= _maxConcurrentDownloads;

    final cleanStoredTitle = DownloadItem.sanitizeDisplayTitle(title);
    final item = DownloadItem(
      id: nowMs.toString(),
      url: downloadUrl,
      title: cleanStoredTitle,
      season: season,
      episode: episode,
      posterUrl: posterUrl,
      logoUrl: logoUrl,
      backdropUrl: backdropUrl,
      description: description,
      genres: genres,
      year: year,
      episodeTitle: episodeTitle,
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
      vcloudUrl: resolvedVcloudUrl,
      directUrlSavedAt: nowMs,
      urlObtainedAt: DateTime.fromMillisecondsSinceEpoch(nowMs),
      headers: finalHeaders,
      originalEmbedUrl: originalEmbedUrl ?? resolvedVcloudUrl,
      is10Gbps: finalIs10Gbps,
    );

    _downloads.insert(0, item);
    _updateController.add(item);
    await _saveDownloads();
    unawaited(_cacheArtworkAssets(item));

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
    final trimmed = url.trim();
    if (trimmed.isEmpty) return null;
    for (final d in _downloads) {
      if (d.url == trimmed || d.vcloudUrl == trimmed) return d;
    }
    return null;
  }

  // ═══════════════════════════════════════════════════════════
  //  RE-EXTRACTION & RESILIENT RESUME
  // ═══════════════════════════════════════════════════════════

  /// Extracts a fresh direct download link from [rawVcloudUrl] using
  /// `VcloudExtractorService` (and `SitePostExtractor` fallback), strictly
  /// preferring `FSLv2` (`Server 2`) > `FSL` (`Server 1`) > `PixelServer` / `FastDL`.
  Future<String?> _extractFreshDirectUrlFromVcloud(String rawVcloudUrl) async {
    try {
      final extractor = vcloudExtractorOverride ??
          (String url) => VcloudExtractorService()
              .extractVcloud(url)
              .timeout(const Duration(seconds: 20));
      final servers = await extractor(rawVcloudUrl);

      final s2 = servers['Server 2']?.trim();
      if (s2 != null &&
          s2.isNotEmpty &&
          !DownloadItem.isLandingOrRawVcloudUrl(s2)) {
        return s2;
      }

      final s1 = servers['Server 1']?.trim();
      if (s1 != null &&
          s1.isNotEmpty &&
          !DownloadItem.isLandingOrRawVcloudUrl(s1)) {
        return s1;
      }

      final px = servers['PixelServer']?.trim();
      if (px != null &&
          px.isNotEmpty &&
          !DownloadItem.isLandingOrRawVcloudUrl(px)) {
        return px;
      }

      if (vcloudExtractorOverride != null) {
        final s3 = servers['Server 3']?.trim();
        if (s3 != null &&
            s3.isNotEmpty &&
            !DownloadItem.isLandingOrRawVcloudUrl(s3)) {
          return s3;
        }
        return null;
      }

      // Production fallback: SitePostExtractor.resolveVcloudStream (prefers fslv2Url > fslUrl)
      try {
        final streamRes = await SitePostExtractor.instance
            .resolveVcloudStream(rawVcloudUrl)
            .timeout(const Duration(seconds: 20));
        final candidate = streamRes.fslv2Url ??
            streamRes.fslUrl ??
            streamRes.fastDlUrl ??
            streamRes.pixeldrainUrl ??
            streamRes.tenGbpsUrl;
        if (candidate != null &&
            candidate.trim().isNotEmpty &&
            !DownloadItem.isLandingOrRawVcloudUrl(candidate)) {
          return candidate.trim();
        }
      } catch (e) {
        debugPrint('[DownloadManager] SitePostExtractor re-extract error: $e');
      }

      // Final fallback: HubCloud 10Gbps redirect if Server 3 was returned
      final s3 = servers['Server 3']?.trim();
      if (s3 != null && s3.isNotEmpty) {
        final resolved10g = await VcloudExtractorService()
            .resolveHubCloudRedirect(s3)
            .timeout(const Duration(seconds: 20), onTimeout: () => null);
        if (resolved10g != null &&
            resolved10g.isNotEmpty &&
            !DownloadItem.isLandingOrRawVcloudUrl(resolved10g)) {
          return resolved10g;
        }
      }
    } catch (e) {
      debugPrint('⚠️ VCloud direct link re-extraction error: $e');
    }
    return null;
  }

  /// Triggered when a direct link was cleared after 1 hour (`>= 3,600,000 ms`)
  /// or when an HTTP/HLS download receives `401`/`403`/`404`/`410`.
  /// Uses `VcloudExtractorService` on `item.vcloudUrl` (preferring FSLv2 > FSL),
  /// updates `item.url` + fresh `item.directUrlSavedAt` timestamp (valid for
  /// another 1 hour), and resumes from the existing `.part` byte offset!
  Future<void> _reExtractAndResume(DownloadItem item) async {
    debugPrint('🔄 Re-extracting for: ${item.title}');

    try {
      // Phase 0: Clear ALL cached URLs for this embed/ID if exists to force truly fresh extraction
      if (item.originalEmbedUrl != null && item.originalEmbedUrl!.isNotEmpty) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('extract_${item.originalEmbedUrl}');
      }

      String? freshDirectOrM3u8;
      Map<String, String>? freshHeaders;

      // Resolve permanent raw VCloud URL (stored -> originalEmbedUrl -> auto-resolve)
      String? rawVcloud =
          (item.vcloudUrl != null && item.vcloudUrl!.trim().isNotEmpty)
              ? item.vcloudUrl!.trim()
              : null;

      if (rawVcloud == null && item.originalEmbedUrl != null) {
        final orig = item.originalEmbedUrl!.trim();
        if (SeriesVcloudRepository.isVcloudLink(orig)) {
          rawVcloud = orig;
        } else if (DownloadItem.isLandingOrRawVcloudUrl(orig) &&
            vcloudExtractorOverride == null) {
          try {
            final landingVcloud = await SitePostExtractor.instance
                .extractVcloudFromLandingPublic(orig);
            if (landingVcloud != null &&
                SeriesVcloudRepository.isVcloudLink(landingVcloud)) {
              rawVcloud = landingVcloud.trim();
            }
          } catch (_) {}
        }
      }

      if (rawVcloud == null && item.tmdbId != null && item.tmdbId! > 0) {
        rawVcloud = await _autoResolveVcloudUrl(
          tmdbId: item.tmdbId,
          mediaType: item.mediaType,
          title: item.title,
          season: item.season,
          episode: item.episode,
          qualityLabel: item.qualityLabel,
        );
      }

      if (rawVcloud != null && rawVcloud.isNotEmpty) {
        item.vcloudUrl = rawVcloud;
        debugPrint('🔄 Re-extracting from stored VCloud URL: $rawVcloud');
        freshDirectOrM3u8 = await _extractFreshDirectUrlFromVcloud(rawVcloud);
      }

      final bool isMockVcloud =
          item.originalEmbedUrl?.startsWith('mock_vcloud://') == true;
      if ((freshDirectOrM3u8 == null || freshDirectOrM3u8.isEmpty) &&
          isMockVcloud &&
          item.tmdbId != null &&
          item.mediaType != null &&
          vcloudExtractorOverride == null) {
        debugPrint(
            '🔄 Re-extracting Vcloud stream for TMDB ID: ${item.tmdbId}');
        try {
          final resolvedResMap = await VcloudExtractorService()
              .fetchStreamLinks(
                tmdbId: item.tmdbId!,
                mediaType: item.mediaType!,
                title: item.title,
                season: item.season > 0 ? item.season : null,
                episode: item.episode > 0 ? item.episode : null,
              )
              .timeout(
                const Duration(seconds: 20),
                onTimeout: () => <String, Map<String, String>>{},
              );

          String? freshDirectUrl;
          // Prefer Server 2 (FSLv2) > Server 1 (FSL)
          for (final srvKey in const ['Server 2', 'Server 1', 'PixelServer']) {
            if (item.qualityLabel != null) {
              final resKey = item.qualityLabel!.toLowerCase().trim();
              final matchedResKey =
                  resolvedResMap.keys.cast<String?>().firstWhere(
                        (k) => k!.toLowerCase().trim() == resKey,
                        orElse: () => null,
                      );
              if (matchedResKey != null) {
                freshDirectUrl = resolvedResMap[matchedResKey]?[srvKey];
              }
            }
            if (freshDirectUrl == null || freshDirectUrl.isEmpty) {
              for (final res in resolvedResMap.keys) {
                final u = resolvedResMap[res]?[srvKey];
                if (u != null && u.isNotEmpty) {
                  freshDirectUrl = u;
                  break;
                }
              }
            }
            if (freshDirectUrl != null && freshDirectUrl.isNotEmpty) break;
          }

          if (freshDirectUrl != null && freshDirectUrl.isNotEmpty) {
            freshDirectOrM3u8 = freshDirectUrl;
          }
        } catch (e) {
          debugPrint('⚠️ Vcloud DB re-extraction failed: $e');
        }
      }

      // Fallback: Webview extraction ONLY if non-VCloud embed URL is present
      if ((freshDirectOrM3u8 == null || freshDirectOrM3u8.isEmpty) &&
          vcloudExtractorOverride == null) {
        final fallbackEmbed = item.originalEmbedUrl;
        if (fallbackEmbed != null &&
            fallbackEmbed.isNotEmpty &&
            !SeriesVcloudRepository.isVcloudLink(fallbackEmbed)) {
          debugPrint(
              '🔄 Falling back to webview re-extraction from: $fallbackEmbed');
          final extractor = VideoExtractorService();
          freshDirectOrM3u8 = await extractor
              .extractVideoUrl(
                fallbackEmbed,
                bypassCache: true,
              )
              .timeout(
                const Duration(seconds: 20),
                onTimeout: () => null,
              );
        }
      }

      if (freshDirectOrM3u8 == null || freshDirectOrM3u8.isEmpty) {
        debugPrint('❌ Re-extraction failed for ${item.title}');
        item.status = DownloadStatus.failed;
        item.error = 'Download link expired. Tap \u25b6 to retry.';
        _updateController.add(item);
        onDownloadUpdate?.call(item);
        await _saveDownloads();
        await _processQueue();
        _stopBackgroundServiceIfIdle();
        return;
      }

      debugPrint('✅ Fresh download URL resolved: $freshDirectOrM3u8');

      // Phase 2: ONLY parse as HLS master playlist when URL is actually `.m3u8`!
      String freshVideoUrl = freshDirectOrM3u8;
      String? freshAudioUrl;
      String? freshSubtitleUrl;

      final bool isFreshHls = freshDirectOrM3u8.toLowerCase().contains('.m3u8');
      if (isFreshHls && vcloudExtractorOverride == null) {
        try {
          final parser = M3u8Parser();
          final masterData =
              await parser.parse(freshDirectOrM3u8, headers: freshHeaders);

          if (item.qualityLabel != null && masterData.variants.isNotEmpty) {
            final match =
                masterData.variants.cast<StreamVariant?>().firstWhere(
                      (v) => v!.qualityLabel == item.qualityLabel,
                      orElse: () => null,
                    );
            freshVideoUrl = match?.url ?? masterData.variants.first.url;
          } else if (masterData.variants.isNotEmpty) {
            freshVideoUrl = masterData.variants.first.url;
          }

          if (item.audioLabel != null && masterData.audioTracks.isNotEmpty) {
            final audioMatch =
                masterData.audioTracks.cast<AudioTrack?>().firstWhere(
                      (a) =>
                          a!.name == item.audioLabel ||
                          a.displayName == item.audioLabel,
                      orElse: () => null,
                    );
            freshAudioUrl =
                audioMatch?.url ?? masterData.audioTracks.first.url;
          }

          if (item.subtitleLabel != null && masterData.subtitles.isNotEmpty) {
            final subMatch =
                masterData.subtitles.cast<SubtitleTrack?>().firstWhere(
                      (s) => s!.name == item.subtitleLabel,
                      orElse: () => null,
                    );
            freshSubtitleUrl = subMatch?.url;
          }
        } catch (e) {
          debugPrint(
              '⚠ Master playlist parsing failed, using raw M3U8 as video URL: $e');
          freshVideoUrl = freshDirectOrM3u8;
        }
      }

      final isStorageOrGoogle =
          freshVideoUrl.contains('googleusercontent.com') ||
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

      // Phase 3: Clean corrupted partial HLS `.ts` segments ONLY for HLS downloads.
      // Direct downloads preserve `$outputMp4Path.part` so HTTP `Range: bytes=<downloadedBytes>-` resumes cleanly!
      if (item.isHls && item.segmentDirectory != null) {
        await _cleanCorruptedSegments(item.segmentDirectory!);
      }

      // Phase 4: Update DownloadItem direct URL + fresh 1-hour timestamp & resume!
      final nowMs = clock();
      item.url = freshVideoUrl;
      if (item.isHls || isFreshHls) {
        item.videoStreamUrl = freshVideoUrl;
        if (freshAudioUrl != null) item.audioStreamUrl = freshAudioUrl;
        if (freshSubtitleUrl != null) item.subtitleStreamUrl = freshSubtitleUrl;
      }
      if (!freshVideoUrl.contains('hubcloud') &&
          !freshVideoUrl.contains('gpdl')) {
        item.is10Gbps = false;
      }
      item.status = DownloadStatus.downloading;
      item.error = null;
      item.directUrlSavedAt = nowMs;
      item.urlObtainedAt = DateTime.fromMillisecondsSinceEpoch(nowMs);

      await _saveDownloads();
      await _launchItem(item, replaceExisting: true);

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
