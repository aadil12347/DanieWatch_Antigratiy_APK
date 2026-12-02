library;

/// Player controller — manages BetterPlayer lifecycle, default watch quality,
/// resilient multi-tier quality/server fallback, and ambient pause state.

import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:better_player_plus/better_player_plus.dart';
import 'package:path/path.dart' as p;
import 'package:volume_controller/volume_controller.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../../../pip/pip_controller.dart';
import '../../../services/extraction/models.dart';
import '../../../services/extraction/movie_site_scraper_service.dart';
import '../../../services/extraction/provider_registry.dart';
import '../../../services/extraction/series_vcloud_repository.dart';
import '../../../services/peachify_extractor.dart';
import '../../../services/vcloud_extractor.dart';
import '../../../services/extraction/site_post_extractor.dart';
import '../../providers/playback_settings_provider.dart';

/// Playback state for the UI to observe.
enum PlaybackState {
  idle,
  extracting,
  buffering,
  playing,
  paused,
  completed,
  error,
}

/// Resize mode for video display.
enum VideoResizeMode {
  fit,
  fill,
  zoom,
}

/// Lightweight toast message surfaced inside the video player HUD.
@immutable
class PlayerToastMessage {
  final int id;
  final String message;
  final IconData icon;
  final bool isWarning;

  const PlayerToastMessage({
    required this.id,
    required this.message,
    required this.icon,
    this.isWarning = false,
  });
}

class PlayerController extends ChangeNotifier {
  /// Inactivity timeout while paused before transitioning into Ambient Pause Info View.
  static const Duration ambientPauseInactivityDelay =
      Duration(milliseconds: 3300);

  /// Startup stall timeout before first frame on network streams before triggering fallback.
  static const Duration _startupStallTimeout = Duration(seconds: 12);

  // ─── Lifecycle Guard ───────────────────────────────────────────────────
  bool _isDisposed = false;

  void _safeNotify() {
    if (!_isDisposed) notifyListeners();
  }

  // ─── BetterPlayer ──────────────────────────────────────────────────────
  BetterPlayerController? _betterPlayerController;
  BetterPlayerController? get betterPlayerController => _betterPlayerController;

  // ─── State ─────────────────────────────────────────────────────────────
  PlaybackState _state = PlaybackState.idle;
  PlaybackState get state => _state;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  String? _statusDetailMessage;
  String? get statusDetailMessage => _statusDetailMessage;

  bool _hasFirstFrameInitialized = false;
  bool get hasFirstFrameInitialized => _hasFirstFrameInitialized;

  // ─── HUD Toast Notifier ────────────────────────────────────────────────
  final ValueNotifier<PlayerToastMessage?> toastNotifier =
      ValueNotifier<PlayerToastMessage?>(null);
  Timer? _toastTimer;
  int _toastCounter = 0;

  void showToast(
    String message, {
    IconData icon = Icons.high_quality_rounded,
    bool isWarning = false,
    Duration duration = const Duration(milliseconds: 2600),
  }) {
    if (_isDisposed) return;
    _toastTimer?.cancel();
    final id = ++_toastCounter;
    toastNotifier.value = PlayerToastMessage(
      id: id,
      message: message,
      icon: icon,
      isWarning: isWarning,
    );
    _toastTimer = Timer(duration, () {
      if (!_isDisposed && toastNotifier.value?.id == id) {
        toastNotifier.value = null;
      }
    });
  }

  // ─── Sources & Fallback Tracking ───────────────────────────────────────
  final List<ExtractorLink> _sources = [];
  List<ExtractorLink> get sources => List.unmodifiable(_sources);

  ExtractorLink? _currentSource;
  ExtractorLink? get currentSource => _currentSource;

  final Map<String, ProviderStatus> _providerStatuses = {};
  Map<String, ProviderStatus> get providerStatuses =>
      Map.unmodifiable(_providerStatuses);

  final Set<String> _failedCandidateUrls = {};
  final Set<String> _failedResolutionTiers = {};
  bool _isHandlingFallback = false;
  bool _hlsAutoFallbackTried = false;
  bool _streamResolverFallbackTried = false;
  bool _vcloudLookupInFlight = false;
  bool _extractionRunning = false;
  bool _extractionCompleted = false;
  Completer<void>? _extractionCompleter;

  String? _activeVcloudUrl;

  /// Permanent raw VCloud/HubCloud URL for the active movie/episode/resolution.
  String? get activeVcloudUrl => _activeVcloudUrl;

  /// Active extracted direct stream URL (FSLv2, FSL, Pixeldrain, R2, m3u8, or local file).
  /// Never returns a raw VCloud/NexDrive HTML landing page.
  String? get activePlayUrl {
    final url = _currentSource?.url.trim();
    if (url == null || url.isEmpty) return null;
    final parsedUri = Uri.tryParse(url);
    final isLocal = parsedUri?.scheme == 'file' ||
        url.startsWith('/') ||
        (parsedUri?.scheme != 'http' && parsedUri?.scheme != 'https');
    if (isLocal) return url;
    final lower = url.toLowerCase();
    if (SeriesVcloudRepository.isVcloudLink(lower) &&
        !lower.contains('r2.dev') &&
        !lower.contains('r2.cloudflarestorage.com') &&
        !lower.contains('fsl') &&
        !(lower.contains('download.php') && lower.contains('token='))) {
      return null;
    }
    if (lower.contains('nexdrive') ||
        lower.contains('nextdrive') ||
        lower.contains('vgmlink') ||
        lower.contains('gdflix') ||
        lower.contains('gdlink') ||
        lower.contains('driveleech') ||
        lower.contains('driveseed') ||
        lower.contains('vegadrive') ||
        lower.contains('filebee') ||
        (lower.contains('download.php') && !lower.contains('token='))) {
      return null;
    }
    return url;
  }

  // ─── Playback Info ─────────────────────────────────────────────────────
  Duration _position = Duration.zero;
  Duration get position => _position;
  Duration? _targetSeekPosition;
  Duration? _targetRelativeSeekPosition;
  DateTime? _lastRelativeSeekTime;

  bool _hasUserManuallySeeked = false;
  bool get hasUserManuallySeeked => _hasUserManuallySeeked;

  Duration _duration = Duration.zero;
  Duration get duration => _duration;

  Duration _buffered = Duration.zero;
  Duration get buffered => _buffered;

  /// Granular timeline notifier so 500ms ticks don't rebuild the entire video tree.
  final ValueNotifier<({Duration position, Duration duration, Duration buffered})>
      timelineNotifier = ValueNotifier(
    (
      position: Duration.zero,
      duration: Duration.zero,
      buffered: Duration.zero,
    ),
  );

  /// Granular subtitle cues notifier so cues advance smoothly even when controls are hidden.
  final ValueNotifier<List<String>> subtitleCuesNotifier =
      ValueNotifier<List<String>>(const []);

  /// Shared system volume state synced across hardware buttons, swipe gestures, and bottom bar.
  final ValueNotifier<double> volumeNotifier = ValueNotifier<double>(0.5);

  bool _isScrubbing = false;
  bool get isScrubbing => _isScrubbing;

  bool _isPlaying = false;
  bool get isPlaying => _isPlaying;

  void _syncWakelockAndPip() {
    try {
      if (_isPlaying) {
        WakelockPlus.enable();
      } else {
        WakelockPlus.disable();
      }
    } catch (_) {}
    PipController.instance.updatePipPlayState(_isPlaying);
  }

  double _playbackSpeed = 1.0;
  double get playbackSpeed => _playbackSpeed;

  VideoResizeMode _resizeMode = VideoResizeMode.fit;
  VideoResizeMode get resizeMode => _resizeMode;

  bool _controlsVisible = true;
  bool get controlsVisible => _controlsVisible;

  bool _isAmbientPauseVisible = false;
  bool get isAmbientPauseVisible => _isAmbientPauseVisible;

  bool _isLocked = false;
  bool get isLocked => _isLocked;

  bool _isInPip = false;
  bool get isInPip => _isInPip;

  // ─── Audio / Subtitle / HLS Variant Tracks ─────────────────────────────
  List<BetterPlayerAsmsAudioTrack> _audioTracks = [];
  List<BetterPlayerAsmsAudioTrack> get audioTracks => _audioTracks;
  BetterPlayerAsmsAudioTrack? _currentAudioTrack;
  BetterPlayerAsmsAudioTrack? get currentAudioTrack => _currentAudioTrack;

  List<BetterPlayerSubtitlesSource> _subtitleSources = [];
  List<BetterPlayerSubtitlesSource> get subtitleSources => _subtitleSources;
  BetterPlayerSubtitlesSource? _currentSubtitleSource;
  BetterPlayerSubtitlesSource? get currentSubtitleSource =>
      _currentSubtitleSource;

  List<BetterPlayerAsmsTrack> _hlsTracks = [];
  List<BetterPlayerAsmsTrack> get hlsTracks => List.unmodifiable(_hlsTracks);
  BetterPlayerAsmsTrack? _currentHlsTrack;
  BetterPlayerAsmsTrack? get currentHlsTrack => _currentHlsTrack;
  bool _userManuallyPickedQuality = false;
  bool _appliedPreferredHlsTrackForSource = false;

  List<String> _currentCues = [];
  List<String> get currentCues => _currentCues;

  bool _subtitlesExplicitlyDisabled = true;
  bool get subtitlesExplicitlyDisabled => _subtitlesExplicitlyDisabled;

  // ─── Preferred & Available Resolutions / Servers ────────────────────────
  DefaultWatchQuality _preferredWatchQuality = DefaultWatchQuality.p720;
  DefaultWatchQuality get preferredWatchQuality => _preferredWatchQuality;

  final Map<String, String> _availableResolutions = {};
  Map<String, String> get availableResolutions => _availableResolutions;

  String _selectedResolution = '720p';
  String get selectedResolution => _selectedResolution;

  Map<String, String> _currentServers = {};
  Map<String, String> get currentServers => _currentServers;

  String _selectedServer = '';
  String get selectedServer => _selectedServer;

  final Map<String, int> _subtitleNativeIndices = {};

  // ─── Content & Launch Info ──────────────────────────────────────────────
  String _title = '';
  String get title => _title;

  int _tmdbId = 0;
  String _mediaType = 'movie';
  String? _imdbId;
  int? _year;
  int? _season;
  int? _episode;
  String? _initialDirectUrl;
  Future<String?> Function()? _streamResolver;
  Map<String, String>? _initialResolutionMap;
  Future<Map<String, String>> Function()? _resolutionMapResolver;
  Future<Map<String, String>>? _inFlightResolutionMapFuture;
  Map<String, PeachifyStream>? _extractedStreams;

  // ─── Timers ────────────────────────────────────────────────────────────
  Timer? _controlsTimer;
  Timer? _ambientPauseTimer;
  Timer? _positionTimer;
  Timer? _startupStallTimer;
  Timer? _hlsTrackSyncTimer;
  Timer? _resumePlayVerifyTimer;
  DateTime? _lastAutoPlayHealAt;

  // ─── Episode Navigation ────────────────────────────────────────────────
  int? get season => _season;
  int? get episode => _episode;
  String get mediaType => _mediaType;
  int get tmdbId => _tmdbId;
  bool get isTvShow => _mediaType == 'tv' || _mediaType == 'series';
  List<int> _seasonNumbers = [];
  List<int> get seasonNumbers => _seasonNumbers;
  int _totalEpisodes = 0;
  int get totalEpisodes => _totalEpisodes;
  bool get hasNextEpisode =>
      isTvShow && _episode != null && _episode! < _totalEpisodes;
  bool get hasPreviousEpisode =>
      isTvShow && _episode != null && _episode! > 1;

  // ─── Callbacks ─────────────────────────────────────────────────────────
  Function(Duration position, Duration duration)? onProgressUpdate;
  VoidCallback? onPlaybackComplete;
  VoidCallback? onPlayerPaused;
  void Function(int season, int episode)? onNextEpisode;
  void Function(int season, int episode)? onPreviousEpisode;

  // ─── Initialize ────────────────────────────────────────────────────────

  Future<void> initialize({
    required String title,
    required int tmdbId,
    required String mediaType,
    int? year,
    String? imdbId,
    int? season,
    int? episode,
    String? directUrl,
    String? originalUrl,
    double? startPosition,
    List<int>? seasonNumbers,
    int? totalEpisodes,
    Future<String?> Function()? streamResolver,
    Map<String, String>? initialResolutionMap,
    Future<Map<String, String>> Function()? resolutionMapResolver,
    Map<String, PeachifyStream>? extractedStreams,
    DefaultWatchQuality? preferredWatchQuality,
    String? initialQualityLabel,
  }) async {
    _title = title;
    _tmdbId = tmdbId;
    _mediaType = mediaType;
    _imdbId = imdbId;
    _year = year;
    _season = season;
    _episode = episode;
    _seasonNumbers = seasonNumbers ?? [];
    _totalEpisodes = totalEpisodes ?? 0;
    _initialDirectUrl = directUrl;
    _streamResolverFallbackTried = false;
    if (originalUrl != null && SeriesVcloudRepository.isVcloudLink(originalUrl)) {
      _activeVcloudUrl = originalUrl.trim();
    }
    _streamResolver = streamResolver;
    _initialResolutionMap = initialResolutionMap;
    _resolutionMapResolver = resolutionMapResolver;
    _extractedStreams = extractedStreams;
    _subtitlesExplicitlyDisabled = true;

    try {
      VolumeController.instance.showSystemUI = false;
      VolumeController.instance.addListener((vol) {
        if (!_isDisposed) {
          volumeNotifier.value = vol.clamp(0.0, 1.0);
        }
      });
    } catch (_) {}

    // Hydrate user's DefaultWatchQuality from SharedPreferences if not explicitly passed
    try {
      _preferredWatchQuality = preferredWatchQuality ??
          await PlaybackSettingsNotifier.loadSavedWatchQuality();
    } catch (_) {
      _preferredWatchQuality =
          preferredWatchQuality ?? DefaultWatchQuality.defaultValue;
    }
    if (initialQualityLabel != null && initialQualityLabel.trim().isNotEmpty) {
      _selectedResolution =
          PlaybackQualityHelper.normalizeQualityLabel(initialQualityLabel);
    } else {
      _selectedResolution = _preferredWatchQuality.isAuto
          ? 'Auto'
          : _preferredWatchQuality.shortLabel;
    }

    await _launchInitialFlow(startPosition: startPosition);
  }

  void _ingestExtractedStreams(Map<String, PeachifyStream>? streams) {
    if (streams == null || streams.isEmpty) return;
    for (final entry in streams.entries) {
      final ps = entry.value;
      final url = ps.url.trim();
      if (url.isEmpty || _isBlocked10GbpsLink(url, entry.key)) continue;
      if (SeriesVcloudRepository.isVcloudLink(url) &&
          (_activeVcloudUrl == null || _activeVcloudUrl!.isEmpty)) {
        _activeVcloudUrl = url;
      }
      if (_sources.any((s) => s.url == url)) continue;

      final q = ps.quality ??
          PlaybackQualityHelper.parseHeight(entry.key) ??
          PlaybackQualityHelper.parseHeight(ps.type) ??
          0;
      final isM3u8 = ps.type.toLowerCase().contains('hls') ||
          ps.type.toLowerCase().contains('m3u8') ||
          url.toLowerCase().contains('.m3u8');

      _sources.add(
        ExtractorLink(
          sourceName: ps.providerName.isNotEmpty ? ps.providerName : entry.key,
          displayName: q > 0
              ? '${ps.providerName} (${q}p)'
              : (entry.key.isNotEmpty ? entry.key : ps.providerName),
          url: url,
          quality: q,
          type: isM3u8 ? LinkType.m3u8 : LinkType.infer,
          headers: ps.headers,
        ),
      );
    }
  }

  bool _isBlocked10GbpsLink(String url, String name) {
    final lowerUrl = url.toLowerCase();
    final lowerName = name.toLowerCase();
    return lowerName.contains('server 3') ||
        lowerName.contains('10gbps') ||
        lowerUrl.contains('hubcloud') ||
        lowerUrl.contains('gpdl');
  }

  Future<Map<String, String>> _ensureResolutionMapLoaded({
    Duration timeout = const Duration(milliseconds: 4200),
  }) async {
    if (_resolutionMapResolver == null) return _availableResolutions;
    _inFlightResolutionMapFuture ??= _resolveBackgroundResolutions(
      _resolutionMapResolver!,
    );
    try {
      await _inFlightResolutionMapFuture!.timeout(timeout);
    } catch (_) {}
    return _availableResolutions;
  }

  Future<void> _launchInitialFlow({double? startPosition}) async {
    final directUrl = _initialDirectUrl;
    final streamResolver = _streamResolver;
    final initialResolutionMap = _initialResolutionMap;
    final resolutionMapResolver = _resolutionMapResolver;
    final prefValue = _preferredWatchQuality.value; // 'auto', '1080p', '720p', '480p', '360p'

    _ingestExtractedStreams(_extractedStreams);

    if (initialResolutionMap != null && initialResolutionMap.isNotEmpty) {
      _populateResolutionMap(initialResolutionMap);
    }
    if (resolutionMapResolver != null) {
      _inFlightResolutionMapFuture =
          _resolveBackgroundResolutions(resolutionMapResolver);
    }

    // 1. Offline file or direct explicit media URL
    if (directUrl != null && directUrl.isNotEmpty) {
      final link = ExtractorLink(
        sourceName: 'Direct',
        displayName: 'Direct Link',
        url: directUrl,
      );
      if (!_sources.any((s) => s.url == directUrl)) {
        _sources.insert(0, link);
      }
      await _playSource(
        link,
        startPosition: startPosition,
        skipServerExtraction: true,
      );
      return;
    }

    _state = PlaybackState.extracting;
    _statusDetailMessage = null;
    _safeNotify();

    // 2. If user chose a non-720p fixed Watch Quality (e.g. 1080p, 480p, 360p),
    // resolve available resolutions first so we honor their exact preference!
    final wantsNonDefaultFixedTier = !_preferredWatchQuality.isAuto &&
        _preferredWatchQuality != DefaultWatchQuality.p720;

    if (wantsNonDefaultFixedTier &&
        (_availableResolutions.isNotEmpty || resolutionMapResolver != null)) {
      if (!_hasMatchingTierInMap(_availableResolutions, prefValue) &&
          resolutionMapResolver != null) {
        await _ensureResolutionMapLoaded();
      }
      if (_isDisposed) return;

      final rankedEntries = PlaybackQualityHelper.rankResolutionMap(
        _availableResolutions,
        preferredQuality: prefValue,
      );
      if (rankedEntries.isNotEmpty) {
        final chosen = rankedEntries.first;
        final chosenNorm =
            PlaybackQualityHelper.normalizeQualityLabel(chosen.key);
        final prefNorm = _preferredWatchQuality.shortLabel;
        _selectedResolution = chosenNorm;
        if (chosenNorm.toLowerCase() != prefNorm.toLowerCase()) {
          _statusDetailMessage =
              '$prefNorm unavailable • Playing $chosenNorm';
          showToast(
            '$prefNorm unavailable • Switched to $chosenNorm',
            icon: Icons.swap_vert_circle_rounded,
            isWarning: true,
          );
        }
        // Kick off background extraction for additional backup sources
        unawaited(
          _startExtraction(startPosition: startPosition, isBackground: true),
        );
        await _playResolutionEntry(
          chosen.key,
          chosen.value,
          startPosition: startPosition,
        );
        return;
      }
    }

    // 3. Fast-path streamResolver (pre-resolved 720p / primary stream)
    if (streamResolver != null) {
      try {
        final resolvedUrl = await streamResolver();
        if (_isDisposed) return;
        if (resolvedUrl != null && resolvedUrl.trim().isNotEmpty) {
          final normLabel = _preferredWatchQuality.isAuto
              ? 'Auto'
              : _preferredWatchQuality.shortLabel;
          _selectedResolution = normLabel;
          final initialLink = ExtractorLink(
            sourceName: 'Direct Server',
            displayName: normLabel.toUpperCase(),
            url: resolvedUrl,
            quality: _preferredWatchQuality.targetHeight ?? 720,
          );
          if (!_sources.any((s) => s.url == resolvedUrl)) {
            _sources.insert(0, initialLink);
          }

          unawaited(
            _startExtraction(startPosition: startPosition, isBackground: true),
          );

          await _playSource(
            initialLink,
            startPosition: startPosition,
            skipServerExtraction: _isDirectMediaUrl(resolvedUrl),
          );
          return;
        }
      } catch (e) {
        debugPrint('[PlayerController] streamResolver error: $e');
      }
    }

    if (_isDisposed) return;

    // 4. Try ranked resolutions from initialResolutionMap / resolutionMapResolver
    if (_availableResolutions.isEmpty && resolutionMapResolver != null) {
      await _ensureResolutionMapLoaded();
    }
    if (_isDisposed) return;

    if (_availableResolutions.isNotEmpty) {
      final ranked = PlaybackQualityHelper.rankResolutionMap(
        _availableResolutions,
        preferredQuality: prefValue,
      );
      if (ranked.isNotEmpty) {
        final best = ranked.first;
        _selectedResolution =
            PlaybackQualityHelper.normalizeQualityLabel(best.key);
        unawaited(
          _startExtraction(startPosition: startPosition, isBackground: true),
        );
        await _playResolutionEntry(
          best.key,
          best.value,
          startPosition: startPosition,
        );
        return;
      }
    }

    // 5. Try pre-supplied extractedStreams ranked by preferred quality
    if (_sources.isNotEmpty) {
      final rankedSources = _rankExtractorLinks(_sources, prefValue);
      final first = rankedSources.first;
      _selectedResolution = _labelForSource(first);
      unawaited(
        _startExtraction(startPosition: startPosition, isBackground: true),
      );
      await _playSource(first, startPosition: startPosition);
      return;
    }

    // 6. Full provider extraction fallback
    await _startExtraction(startPosition: startPosition);
  }

  bool _hasMatchingTierInMap(Map<String, String> map, String preferredQuality) {
    final targetH = DefaultWatchQuality.fromValue(preferredQuality).targetHeight;
    if (targetH == null) return map.isNotEmpty;
    for (final entry in map.entries) {
      if (entry.value.trim().isEmpty) continue;
      final h = PlaybackQualityHelper.parseHeight(entry.key);
      if (h != null && (h - targetH).abs() <= 120) return true;
    }
    return false;
  }

  List<ExtractorLink> _rankExtractorLinks(
    Iterable<ExtractorLink> links,
    String preferredQuality,
  ) {
    return PlaybackQualityHelper.rankCandidates<ExtractorLink>(
      links,
      preferredQuality: preferredQuality,
      heightOf: (s) => s.quality > 0
          ? s.quality
          : PlaybackQualityHelper.parseHeight(s.displayName),
      labelOf: (s) => s.displayName,
      isAutoOf: (s) =>
          s.quality <= 0 &&
          (PlaybackQualityHelper.isAutoLabel(s.displayName) ||
              s.url.toLowerCase().contains('.m3u8')),
    );
  }

  String _labelForSource(ExtractorLink s) {
    if (s.quality > 0) {
      return PlaybackQualityHelper.normalizeQualityLabel(
        null,
        height: s.quality,
      );
    }
    final parsed = PlaybackQualityHelper.parseHeight(s.displayName);
    if (parsed != null) {
      return PlaybackQualityHelper.normalizeQualityLabel(null, height: parsed);
    }
    if (s.url.toLowerCase().contains('.m3u8') && _preferredWatchQuality.isAuto) {
      return 'Auto';
    }
    return _selectedResolution.isNotEmpty ? _selectedResolution : 'Auto';
  }

  void _syncActiveVcloudFromResolutions([String? preferredKey]) {
    if (_availableResolutions.isEmpty) return;
    final targetNorm = PlaybackQualityHelper.normalizeQualityLabel(
      preferredKey ?? _selectedResolution,
    ).toLowerCase();

    for (final entry in _availableResolutions.entries) {
      final norm =
          PlaybackQualityHelper.normalizeQualityLabel(entry.key).toLowerCase();
      if (norm == targetNorm && SeriesVcloudRepository.isVcloudLink(entry.value)) {
        _activeVcloudUrl = entry.value.trim();
        return;
      }
    }
    if (_activeVcloudUrl == null || _activeVcloudUrl!.isEmpty) {
      final p720 = _availableResolutions['720p'];
      if (p720 != null && SeriesVcloudRepository.isVcloudLink(p720)) {
        _activeVcloudUrl = p720.trim();
        return;
      }
      for (final entry in _availableResolutions.entries) {
        if (SeriesVcloudRepository.isVcloudLink(entry.value)) {
          _activeVcloudUrl = entry.value.trim();
          return;
        }
      }
    }
  }

  Future<void> _ensureRawVcloudUrlResolved() async {
    if (_isDisposed ||
        _vcloudLookupInFlight ||
        _tmdbId <= 0 ||
        (_activeVcloudUrl != null && _activeVcloudUrl!.isNotEmpty)) {
      return;
    }
    _vcloudLookupInFlight = true;
    try {
      // 1. Check SeriesVcloudRepository in-memory cache first (0ms)
      final postUrl = MovieSiteScraperService.instance.getPostUrl(_tmdbId);
      if (isTvShow && postUrl != null && postUrl.isNotEmpty) {
        final vEp = SeriesVcloudRepository.instance.getEpisode(
          postUrl,
          _season ?? 1,
          _episode ?? 1,
        );
        if (vEp != null && vEp.vcloudUrls.isNotEmpty) {
          _populateResolutionMap(Map<String, String>.from(vEp.vcloudUrls));
          if (_activeVcloudUrl != null && _activeVcloudUrl!.isNotEmpty) return;
        }
      }

      // 2. Query VcloudExtractorService resolution map
      final cleanLookupTitle = _title
          .replaceAll(RegExp(r'\s*[—\-–]\s*.*$'), '')
          .trim();
      final dbMap = await VcloudExtractorService()
          .fetchResolutionLinksMap(
            tmdbId: _tmdbId,
            mediaType: isTvShow ? 'tv' : 'movie',
            title: cleanLookupTitle.isNotEmpty ? cleanLookupTitle : _title,
            season: _season,
            episode: _episode,
          )
          .timeout(const Duration(seconds: 6), onTimeout: () => const {});
      if (_isDisposed) return;
      if (dbMap.isNotEmpty) {
        _populateResolutionMap(dbMap);
        if (_activeVcloudUrl != null && _activeVcloudUrl!.isNotEmpty) return;
      }

      // 3. Fallback: SitePostExtractor resolution links
      var resolvedPost = postUrl ?? '';
      if (resolvedPost.isEmpty) {
        resolvedPost = await SitePostExtractor.instance
                .findPostUrl(
                  title: cleanLookupTitle.isNotEmpty ? cleanLookupTitle : _title,
                  tmdbId: _tmdbId,
                  year: _year,
                  imdbId: _imdbId,
                )
                .timeout(const Duration(seconds: 6), onTimeout: () => null) ??
            '';
      }
      if (_isDisposed || resolvedPost.isEmpty) return;
      final siteMap = await SitePostExtractor.instance
          .getAvailableResolutionsForContent(
            postUrl: resolvedPost,
            isMovie: !isTvShow,
            seasonNumber: _season,
            episodeNumber: _episode,
          )
          .timeout(const Duration(seconds: 6), onTimeout: () => const {});
      if (!_isDisposed && siteMap.isNotEmpty) {
        _populateResolutionMap(siteMap);
      }
    } catch (_) {
    } finally {
      _vcloudLookupInFlight = false;
    }
  }

  void _populateResolutionMap(Map<String, String> resMap) {
    for (final entry in resMap.entries) {
      final k = entry.key.trim();
      final v = entry.value.trim();
      if (k.isEmpty || v.isEmpty) continue;
      _availableResolutions[k] = v;
    }
    _syncActiveVcloudFromResolutions();

    for (final entry in _availableResolutions.entries) {
      final res = entry.key;
      final url = entry.value;
      if (url.isEmpty || _isBlocked10GbpsLink(url, res)) continue;

      final qVal = PlaybackQualityHelper.parseHeight(res) ?? 720;
      final alreadyExists = _sources.any(
        (s) =>
            s.url == url ||
            (s.quality == qVal && s.sourceName == 'Direct Server'),
      );

      if (!alreadyExists) {
        _sources.add(
          ExtractorLink(
            sourceName: 'Direct Server',
            displayName: PlaybackQualityHelper.normalizeQualityLabel(
              res,
              height: qVal,
            ),
            url: url,
            quality: qVal,
          ),
        );
      }
    }
    _safeNotify();
  }

  Future<Map<String, String>> _resolveBackgroundResolutions(
    Future<Map<String, String>> Function() resolver,
  ) async {
    try {
      final resMap = await resolver();
      if (!_isDisposed && resMap.isNotEmpty) {
        _populateResolutionMap(resMap);
      }
      return resMap;
    } catch (e) {
      debugPrint('[PlayerController] Error resolving background resolutions: $e');
      return const {};
    }
  }

  Future<void> _playResolutionEntry(
    String resKey,
    String rawUrl, {
    double? startPosition,
  }) async {
    final qVal = PlaybackQualityHelper.parseHeight(resKey) ?? 720;
    final link = ExtractorLink(
      sourceName: 'Direct Server',
      displayName:
          PlaybackQualityHelper.normalizeQualityLabel(resKey, height: qVal),
      url: rawUrl,
      quality: qVal,
    );
    await _playSource(
      link,
      startPosition: startPosition,
      skipServerExtraction: _isDirectMediaUrl(rawUrl),
    );
  }

  // ─── Extraction ────────────────────────────────────────────────────────

  Future<void> _startExtraction({
    double? startPosition,
    bool isBackground = false,
  }) async {
    if (_extractionRunning) {
      if (!isBackground && _extractionCompleter != null) {
        await _extractionCompleter!.future;
      }
      return;
    }
    _extractionRunning = true;
    final completer = Completer<void>();
    _extractionCompleter = completer;

    bool firstLinkDispatched = isBackground;
    Timer? selectionGraceTimer;
    final newlyDiscovered = <ExtractorLink>[];

    void dispatchBestDiscovered() {
      if (firstLinkDispatched || _isDisposed || newlyDiscovered.isEmpty) return;
      firstLinkDispatched = true;
      selectionGraceTimer?.cancel();
      final ranked =
          _rankExtractorLinks(newlyDiscovered, _preferredWatchQuality.value);
      final chosen = ranked.first;
      _selectedResolution = _labelForSource(chosen);
      unawaited(_playSource(chosen, startPosition: startPosition));
    }

    try {
      await ProviderRegistry().extractAll(
        tmdbId: _tmdbId.toString(),
        imdbId: _imdbId,
        title: _title,
        mediaType: _mediaType,
        year: _year,
        season: _season,
        episode: _episode,
        onLinkFound: (link) {
          if (_isDisposed) return;
          if (_isBlocked10GbpsLink(link.url, link.displayName)) {
            return;
          }

          if (!_sources.any((s) => s.url == link.url)) {
            _sources.add(link);
            _safeNotify();
          }

          if (!firstLinkDispatched && !isBackground) {
            newlyDiscovered.add(link);
            final linkH = link.quality > 0
                ? link.quality
                : PlaybackQualityHelper.parseHeight(link.displayName);
            final targetH = _preferredWatchQuality.targetHeight;
            final exactPreferredMatch = _preferredWatchQuality.isAuto ||
                (targetH != null &&
                    linkH != null &&
                    (linkH - targetH).abs() <= 100);

            if (exactPreferredMatch) {
              dispatchBestDiscovered();
            } else {
              // Brief 350ms window to let user's preferred resolution arrive
              selectionGraceTimer ??= Timer(
                const Duration(milliseconds: 350),
                dispatchBestDiscovered,
              );
            }
          }
        },
        onProviderStatus: (providerName, status) {
          if (_isDisposed) return;
          _providerStatuses[providerName] = status;
          _safeNotify();
        },
      );

      selectionGraceTimer?.cancel();
      if (!firstLinkDispatched && !isBackground && newlyDiscovered.isNotEmpty) {
        dispatchBestDiscovered();
      }

      _extractionCompleted = true;
      if (_isDisposed) return;
      if (_sources.isEmpty && !isBackground && _currentSource == null) {
        _state = PlaybackState.error;
        _errorMessage = 'No streaming sources found for this title.';
        _safeNotify();
      }
    } catch (e) {
      selectionGraceTimer?.cancel();
      debugPrint('[PlayerController] Extraction error: $e');
      _extractionCompleted = true;
      if (_isDisposed) return;
      if (_sources.isEmpty && !isBackground && _currentSource == null) {
        _state = PlaybackState.error;
        _errorMessage = 'Unable to extract video stream. Tap Retry to try again.';
        _safeNotify();
      }
    } finally {
      _extractionRunning = false;
      if (!completer.isCompleted) completer.complete();
    }
  }

  // ─── Playback ──────────────────────────────────────────────────────────

  bool _isDirectMediaUrl(String url) {
    final lower = url.toLowerCase();
    return lower.contains('.mp4') ||
        lower.contains('.mkv') ||
        lower.contains('.m3u8') ||
        lower.contains('googleusercontent.com') ||
        lower.contains('pixeldrain.dev/api/file') ||
        lower.contains('pixeldrain.com/api/file') ||
        lower.contains('r2.cloudflarestorage.com') ||
        lower.contains('r2.dev') ||
        (lower.contains('download.php') && lower.contains('token='));
  }

  int _playGeneration = 0;

  Future<void> _playSource(
    ExtractorLink source, {
    double? startPosition,
    bool skipServerExtraction = false,
  }) async {
    if (_isDisposed) return;
    final int gen = ++_playGeneration;
    _startupStallTimer?.cancel();
    _hlsTrackSyncTimer?.cancel();
    _resumePlayVerifyTimer?.cancel();
    _ambientPauseTimer?.cancel();
    _isAmbientPauseVisible = false;
    _appliedPreferredHlsTrackForSource = false;

    _state = PlaybackState.buffering;
    _currentSource = source;
    _errorMessage = null;
    if (startPosition != null && startPosition > 0) {
      _targetSeekPosition =
          Duration(milliseconds: (startPosition * 1000).round());
    } else {
      _targetSeekPosition = null;
    }
    _safeNotify();

    String playableUrl = source.url.trim();
    if (SeriesVcloudRepository.isVcloudLink(playableUrl)) {
      _activeVcloudUrl = playableUrl;
    }
    final lower = playableUrl.toLowerCase();
    if (!skipServerExtraction &&
        !_isDirectMediaUrl(playableUrl) &&
        (lower.contains('vcloud') ||
            lower.contains('v-cloud') ||
            lower.contains('hubcloud') ||
            lower.contains('nexdrive') ||
            lower.contains('vgmlink') ||
            lower.contains('fastdl') ||
            lower.contains('vegadrive') ||
            lower.contains('gdflix') ||
            lower.contains('filebee') ||
            lower.contains('download.php') ||
            lower.contains('/drive/'))) {
      try {
        String targetVcloud = playableUrl;
        List<String> altUrls = const [];
        if (lower.contains('nexdrive') ||
            lower.contains('vgmlink') ||
            lower.contains('fastdl') ||
            lower.contains('gdflix') ||
            lower.contains('filebee')) {
          try {
            final landingVcloud = await SitePostExtractor.instance
                .extractVcloudFromLandingPublic(playableUrl);
            if (landingVcloud != null && landingVcloud.isNotEmpty) {
              targetVcloud = landingVcloud;
            } else {
              final eps = await SitePostExtractor.instance
                  .extractNextdriveEpisodes(playableUrl);
              if (eps.isNotEmpty) {
                final epMatch = (_episode != null && _episode! > 0)
                    ? eps.firstWhere(
                        (e) => (e.episodeNumber ?? e.index) == _episode,
                        orElse: () => eps.first,
                      )
                    : eps.first;
                targetVcloud = epMatch.vcloudUrl;
                altUrls = epMatch.alternativeUrls;
              }
            }
          } catch (_) {}
        }

        if (SeriesVcloudRepository.isVcloudLink(targetVcloud)) {
          _activeVcloudUrl = targetVcloud.trim();
        }

        final streamRes = await SitePostExtractor.instance.resolveVcloudStream(
          targetVcloud,
          alternativeUrls: altUrls,
        );

        final newServers = <String, String>{};
        if (streamRes.fslv2Url != null && streamRes.fslv2Url!.isNotEmpty) {
          newServers['Server 2 (FSLv2)'] = streamRes.fslv2Url!;
        }
        if (streamRes.fslUrl != null && streamRes.fslUrl!.isNotEmpty) {
          newServers['Server 1 (FSL)'] = streamRes.fslUrl!;
        }
        if (streamRes.fastDlUrl != null && streamRes.fastDlUrl!.isNotEmpty) {
          newServers['FastDL [Google]'] = streamRes.fastDlUrl!;
        }
        if (streamRes.pixeldrainUrl != null &&
            streamRes.pixeldrainUrl!.isNotEmpty) {
          final px = streamRes.pixeldrainUrl!;
          final cleanPx = px.contains('/u/')
              ? 'https://pixeldrain.dev/api/file/${px.split('/u/').last.split('?').first.trim()}'
              : px;
          newServers['Pixeldrain'] = cleanPx;
        }

        if (newServers.isNotEmpty) {
          _currentServers = newServers;
        }

        if (streamRes.canStreamOnline && streamRes.onlineStreamUrl != null) {
          playableUrl = streamRes.onlineStreamUrl!;
          if (playableUrl == streamRes.fslv2Url) {
            _selectedServer = 'Server 2 (FSLv2)';
          } else if (playableUrl == streamRes.fslUrl) {
            _selectedServer = 'Server 1 (FSL)';
          } else if (playableUrl == streamRes.fastDlUrl) {
            _selectedServer = 'FastDL [Google]';
          } else {
            _selectedServer = 'Pixeldrain';
          }
        } else {
          final servers =
              await VcloudExtractorService().extractVcloud(targetVcloud);
          final vcloudServers = <String, String>{};
          if (servers.containsKey('Server 2') &&
              servers['Server 2']!.isNotEmpty) {
            vcloudServers['Server 2 (FSLv2)'] = servers['Server 2']!;
          }
          if (servers.containsKey('Server 1') &&
              servers['Server 1']!.isNotEmpty) {
            vcloudServers['Server 1 (FSL)'] = servers['Server 1']!;
          }
          if (servers.containsKey('PixelServer') &&
              servers['PixelServer']!.isNotEmpty) {
            vcloudServers['Pixeldrain'] = servers['PixelServer']!;
          }

          if (vcloudServers.isNotEmpty) {
            _currentServers = vcloudServers;
          }

          if (vcloudServers.isNotEmpty) {
            final firstServer = vcloudServers.entries.first;
            _selectedServer = firstServer.key;
            playableUrl = firstServer.value;
          } else {
            playableUrl = '';
          }
        }
      } catch (e) {
        debugPrint(
          '[PlayerController] Error resolving target resolution stream: $e',
        );
        playableUrl = '';
      }
    } else {
      if (_selectedServer.isEmpty) {
        if (playableUrl.contains('fslv2') || playableUrl.contains('s3.')) {
          _selectedServer = 'Server 2 (FSLv2)';
        } else if (playableUrl.contains('fsl') || playableUrl.contains('s1.')) {
          _selectedServer = 'Server 1 (FSL)';
        } else if (playableUrl.contains('fastdl') ||
            playableUrl.contains('googleusercontent')) {
          _selectedServer = 'FastDL [Google]';
        } else if (playableUrl.contains('pixeldrain')) {
          _selectedServer = 'Pixeldrain';
        } else {
          _selectedServer =
              source.displayName.isNotEmpty ? source.displayName : 'Server 1';
        }
      }
      if (_currentServers.isEmpty && playableUrl.isNotEmpty) {
        _currentServers[_selectedServer] = playableUrl;
      }
    }

    if (_isDisposed || gen != _playGeneration) return;
    if (playableUrl.trim().isEmpty) {
      _failedCandidateUrls.add(source.url);
      await _handlePlaybackFailureAndFallback(
        failedSource: source,
        resumeSeconds: startPosition,
        reason: 'Empty stream URL',
      );
      return;
    }

    final targetSource = ExtractorLink(
      sourceName: source.sourceName,
      displayName: source.displayName,
      url: playableUrl,
      referer: source.referer,
      quality: source.quality,
      type: source.type,
      headers: source.headers,
      qualityTags: source.qualityTags,
      fileSize: source.fileSize,
    );

    final srcIdx =
        _sources.indexWhere((s) => s.displayName == source.displayName);
    if (srcIdx >= 0) {
      _sources[srcIdx] = targetSource;
    }
    _currentSource = targetSource;

    try {
      _betterPlayerController?.removeEventsListener(_onPlayerEvent);
      _betterPlayerController?.dispose();
      _betterPlayerController = null;
      _hlsTracks = [];
      _currentHlsTrack = null;

      final parsedUri = Uri.tryParse(targetSource.url);
      final isFileScheme = parsedUri?.scheme == 'file';
      final isHttpScheme =
          parsedUri?.scheme == 'http' || parsedUri?.scheme == 'https';
      final isLocalFile =
          isFileScheme || targetSource.url.startsWith('/') || !isHttpScheme;
      final localFilePath =
          isFileScheme ? parsedUri!.toFilePath() : targetSource.url;

      final lowerPath = (parsedUri?.path ?? targetSource.url).toLowerCase();
      final isHls = !isLocalFile &&
          (targetSource.resolvedType == LinkType.m3u8 ||
              lowerPath.endsWith('.m3u8') ||
              lowerPath.endsWith('.m3u') ||
              targetSource.url.toLowerCase().contains('.m3u8'));

      final isStorageUrl = targetSource.url.contains('google') ||
          targetSource.url.contains('storage') ||
          targetSource.url.contains('r2.dev');
      final mergedHeaders = <String, String>{
        if (!isStorageUrl) ...{
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
          'Accept': '*/*',
        },
        if (targetSource.referer != null &&
            targetSource.referer!.isNotEmpty &&
            !isStorageUrl)
          'Referer': targetSource.referer!,
        ...targetSource.headers,
      };

      List<BetterPlayerSubtitlesSource>? localSidecarSubs;
      if (isLocalFile) {
        final baseNoExt = p.withoutExtension(localFilePath);
        for (final subExt in ['.vtt', '.srt']) {
          final candidate = File('$baseNoExt$subExt');
          if (await candidate.exists()) {
            localSidecarSubs = [
              BetterPlayerSubtitlesSource(
                type: BetterPlayerSubtitlesSourceType.none,
                name: 'Off',
              ),
              BetterPlayerSubtitlesSource(
                type: BetterPlayerSubtitlesSourceType.file,
                name: 'Downloaded Subtitles',
                urls: [candidate.path],
              ),
            ];
            break;
          }
        }
      }

      final dataSource = isLocalFile
          ? BetterPlayerDataSource(
              BetterPlayerDataSourceType.file,
              localFilePath,
              subtitles: localSidecarSubs,
            )
          : BetterPlayerDataSource(
              BetterPlayerDataSourceType.network,
              targetSource.url,
              headers: mergedHeaders.isNotEmpty ? mergedHeaders : null,
              videoFormat: isHls
                  ? BetterPlayerVideoFormat.hls
                  : BetterPlayerVideoFormat.other,
              useAsmsTracks: isHls,
              useAsmsAudioTracks: isHls,
              useAsmsSubtitles: isHls,
              bufferingConfiguration: const BetterPlayerBufferingConfiguration(
                minBufferMs: 20000,
                maxBufferMs: 50000,
                bufferForPlaybackMs: 1500,
                bufferForPlaybackAfterRebufferMs: 3000,
              ),
            );

      final playerConfig = BetterPlayerConfiguration(
        autoPlay: true,
        looping: false,
        fit: _getBetterPlayerFit(),
        controlsConfiguration: const BetterPlayerControlsConfiguration(
          showControls: false,
        ),
        subtitlesConfiguration: const BetterPlayerSubtitlesConfiguration(
          fontSize: 16,
          fontColor: Colors.white,
          outlineColor: Colors.black,
          outlineSize: 2.0,
          backgroundColor: Colors.transparent,
          alignment: Alignment.bottomCenter,
        ),
        allowedScreenSleep: false,
        // Lifecycle is handled by VideoPlayerScreen. BetterPlayer's built-in
        // handling pauses on PiP entry and ignores play() while the activity
        // is not `resumed`, which breaks all PiP window actions.
        handleLifecycle: false,
        startAt: startPosition != null && startPosition > 0
            ? Duration(milliseconds: (startPosition * 1000).round())
            : null,
      );

      _betterPlayerController = BetterPlayerController(
        playerConfig,
        betterPlayerDataSource: dataSource,
      );

      try {
        _betterPlayerController!.setVolume(1.0);
      } catch (_) {}

      if (startPosition != null && startPosition > 0) {
        _targetSeekPosition =
            Duration(milliseconds: (startPosition * 1000).round());
      }

      _betterPlayerController!.addEventsListener(_onPlayerEvent);
      _startPositionTracking();

      // Startup stall watchdog: if network stream hangs before first frame, auto-fallback!
      if (!isLocalFile) {
        if (_activeVcloudUrl == null || _activeVcloudUrl!.isEmpty) {
          unawaited(_ensureRawVcloudUrlResolved());
        }
        _startupStallTimer = Timer(_startupStallTimeout, () {
          if (_isDisposed || gen != _playGeneration) return;
          final vp = _betterPlayerController?.videoPlayerController;
          final isInit = vp?.value.initialized ?? false;
          if (!isInit) {
            debugPrint(
              '[PlayerController] Startup stall timeout (${_startupStallTimeout.inSeconds}s) on ${targetSource.displayName}',
            );
            final resumeSec = (_targetSeekPosition ?? _position).inMilliseconds /
                1000.0;
            unawaited(
              _handlePlaybackFailureAndFallback(
                failedSource: targetSource,
                resumeSeconds: resumeSec > 0 ? resumeSec : startPosition,
                reason: 'Connection timed out',
              ),
            );
          }
        });
      }

      debugPrint(
        '[PlayerController] Playing: ${targetSource.displayName} (${targetSource.url})',
      );
      _safeNotify();
    } catch (e) {
      debugPrint('[PlayerController] Play setup error: $e');
      await _handlePlaybackFailureAndFallback(
        failedSource: targetSource,
        resumeSeconds: startPosition,
        reason: e.toString(),
      );
    }
  }

  /// Resilient multi-tier automatic quality & mirror fallback engine.
  Future<void> _handlePlaybackFailureAndFallback({
    ExtractorLink? failedSource,
    double? resumeSeconds,
    String? reason,
  }) async {
    if (_isDisposed || _isHandlingFallback) return;
    _isHandlingFallback = true;
    _startupStallTimer?.cancel();

    try {
      final failedUrl = failedSource?.url ?? _currentSource?.url ?? '';
      if (failedUrl.isNotEmpty) {
        _failedCandidateUrls.add(failedUrl);
      }
      final failedLabel = _selectedResolution.isNotEmpty
          ? _selectedResolution
          : (failedSource != null ? _labelForSource(failedSource) : 'Stream');

      final effectiveResume = resumeSeconds ??
          ((_targetSeekPosition != null && _targetSeekPosition! > Duration.zero)
              ? _targetSeekPosition!.inMilliseconds / 1000.0
              : (_position > Duration.zero
                  ? _position.inMilliseconds / 1000.0
                  : null));

      // Tier 1: If a specific HLS variant track failed on an HLS master playlist,
      // fall back to HLS Adaptive Auto (`BetterPlayerAsmsTrack.defaultTrack()`).
      if (_currentHlsTrack != null &&
          !_hlsAutoFallbackTried &&
          _betterPlayerController != null) {
        _hlsAutoFallbackTried = true;
        final prevHlsLabel = PlaybackQualityHelper.normalizeQualityLabel(
          null,
          height: _currentHlsTrack!.height,
        );
        _currentHlsTrack = null;
        _selectedResolution = 'Auto';
        _statusDetailMessage = '$prevHlsLabel unavailable • Switched to Auto';
        showToast(
          '$prevHlsLabel unavailable • Switched to Auto',
          icon: Icons.swap_vert_circle_rounded,
          isWarning: true,
        );
        try {
          _betterPlayerController!
              .setTrack(BetterPlayerAsmsTrack.defaultTrack());
          await _betterPlayerController!.retryDataSource();
          _safeNotify();
          return;
        } catch (_) {}
      }

      // Tier 2: Try remaining direct mirror servers for the SAME resolution first
      // (e.g. FSLv2 -> FSL -> FastDL -> Pixeldrain)
      if (_currentServers.isNotEmpty) {
        for (final serverEntry in _currentServers.entries) {
          final srvUrl = serverEntry.value.trim();
          if (srvUrl.isEmpty ||
              _failedCandidateUrls.contains(srvUrl) ||
              _isBlocked10GbpsLink(srvUrl, serverEntry.key)) {
            continue;
          }
          debugPrint(
            '[PlayerController] Failing over to alternate mirror server: ${serverEntry.key}',
          );
          _selectedServer = serverEntry.key;
          _statusDetailMessage = 'Switching mirror • ${serverEntry.key}';
          showToast(
            'Switched mirror • ${serverEntry.key}',
            icon: Icons.dns_rounded,
          );
          _isHandlingFallback = false;
          await _playSource(
            ExtractorLink(
              sourceName: serverEntry.key,
              displayName: serverEntry.key,
              url: srvUrl,
              quality: _currentSource?.quality ??
                  PlaybackQualityHelper.parseHeight(_selectedResolution) ??
                  720,
            ),
            startPosition: effectiveResume,
            skipServerExtraction: true,
          );
          return;
        }
      }

      // Tier 2.5: If an initial direct URL (e.g. < 1h cached Continue Watching
      // link) died early, re-extract immediately via `streamResolver` / `_activeVcloudUrl`!
      if (_initialDirectUrl != null &&
          !_streamResolverFallbackTried &&
          _streamResolver != null) {
        _streamResolverFallbackTried = true;
        _statusDetailMessage = 'Refreshing stream link…';
        _safeNotify();
        try {
          final refreshedUrl = await _streamResolver!();
          if (!_isDisposed &&
              refreshedUrl != null &&
              refreshedUrl.trim().isNotEmpty &&
              !_failedCandidateUrls.contains(refreshedUrl.trim())) {
            final resLbl =
                _selectedResolution.isNotEmpty ? _selectedResolution : '720p';
            showToast(
              'Refreshed stream • $resLbl',
              icon: Icons.refresh_rounded,
            );
            _isHandlingFallback = false;
            await _playSource(
              ExtractorLink(
                sourceName: 'Direct Server',
                displayName: resLbl,
                url: refreshedUrl.trim(),
                quality: PlaybackQualityHelper.parseHeight(resLbl) ?? 720,
              ),
              startPosition: effectiveResume,
              skipServerExtraction: _isDirectMediaUrl(refreshedUrl),
            );
            return;
          }
        } catch (e) {
          debugPrint('[PlayerController] Early direct-link refresh error: $e');
        }
      }

      if (_initialDirectUrl != null &&
          _activeVcloudUrl != null &&
          _activeVcloudUrl!.isNotEmpty &&
          !_failedCandidateUrls.contains(_activeVcloudUrl!)) {
        final vUrl = _activeVcloudUrl!;
        _failedCandidateUrls.add(vUrl);
        final resLbl =
            _selectedResolution.isNotEmpty ? _selectedResolution : '720p';
        _statusDetailMessage = 'Refreshing stream link…';
        _safeNotify();
        _isHandlingFallback = false;
        await _playSource(
          ExtractorLink(
            sourceName: 'Direct Server',
            displayName: resLbl,
            url: vUrl,
            quality: PlaybackQualityHelper.parseHeight(resLbl) ?? 720,
          ),
          startPosition: effectiveResume,
          skipServerExtraction: false,
        );
        return;
      }

      // Mark this resolution tier as exhausted for VCloud resolution map
      final normFailedTier =
          PlaybackQualityHelper.normalizeQualityLabel(failedLabel).toLowerCase();
      _failedResolutionTiers.add(normFailedTier);
      _currentServers = {};
      _selectedServer = '';

      // Tier 3: Cascade through remaining qualities in `_availableResolutions`
      // (awaiting `_inFlightResolutionMapFuture` if still loading!)
      if (_availableResolutions.length <= 1 && _resolutionMapResolver != null) {
        await _ensureResolutionMapLoaded(
          timeout: const Duration(milliseconds: 3500),
        );
      }
      if (_isDisposed) return;

      final remainingResMap = <String, String>{};
      for (final entry in _availableResolutions.entries) {
        final normKey =
            PlaybackQualityHelper.normalizeQualityLabel(entry.key).toLowerCase();
        final url = entry.value.trim();
        if (url.isEmpty ||
            _failedCandidateUrls.contains(url) ||
            _failedResolutionTiers.contains(normKey) ||
            _isBlocked10GbpsLink(url, entry.key)) {
          continue;
        }
        remainingResMap[entry.key] = url;
      }

      if (remainingResMap.isNotEmpty) {
        final rankedNext = PlaybackQualityHelper.rankResolutionMap(
          remainingResMap,
          preferredQuality: _preferredWatchQuality.value,
        );
        if (rankedNext.isNotEmpty) {
          final nextEntry = rankedNext.first;
          final nextLabel =
              PlaybackQualityHelper.normalizeQualityLabel(nextEntry.key);
          debugPrint(
            '[PlayerController] Quality fallback: $failedLabel -> $nextLabel',
          );
          _selectedResolution = nextLabel;
          _statusDetailMessage =
              '$failedLabel unavailable • Switched to $nextLabel';
          showToast(
            '$failedLabel unavailable • Switched to $nextLabel',
            icon: Icons.swap_vert_circle_rounded,
            isWarning: true,
          );
          _isHandlingFallback = false;
          await _playResolutionEntry(
            nextEntry.key,
            nextEntry.value,
            startPosition: effectiveResume,
          );
          return;
        }
      }

      // Tier 4: Try any untried `_sources` (including `extractedStreams` & `ProviderRegistry`)
      var untriedSources = _sources
          .where(
            (s) =>
                s.url.trim().isNotEmpty &&
                !_failedCandidateUrls.contains(s.url.trim()) &&
                !_isBlocked10GbpsLink(s.url, s.displayName),
          )
          .toList();

      // Tier 5: If background extraction is still running or hasn't run yet, wait for it
      if (untriedSources.isEmpty && !_extractionCompleted) {
        _statusDetailMessage =
            '$failedLabel unavailable • Finding backup stream…';
        _safeNotify();
        await _startExtraction(
          startPosition: effectiveResume,
          isBackground: true,
        );
        if (_isDisposed) return;
        untriedSources = _sources
            .where(
              (s) =>
                  s.url.trim().isNotEmpty &&
                  !_failedCandidateUrls.contains(s.url.trim()) &&
                  !_isBlocked10GbpsLink(s.url, s.displayName),
            )
            .toList();
      }

      if (untriedSources.isNotEmpty) {
        final rankedSources = _rankExtractorLinks(
          untriedSources,
          _preferredWatchQuality.value,
        );
        final nextSource = rankedSources.first;
        final nextLabel = _labelForSource(nextSource);
        _selectedResolution = nextLabel;
        final toastText = nextLabel.toLowerCase() != failedLabel.toLowerCase()
            ? '$failedLabel unavailable • Switched to $nextLabel'
            : 'Switched to backup server • ${nextSource.sourceName}';
        _statusDetailMessage = toastText;
        showToast(
          toastText,
          icon: Icons.swap_vert_circle_rounded,
          isWarning: true,
        );
        _isHandlingFallback = false;
        await _playSource(
          nextSource,
          startPosition: effectiveResume,
          skipServerExtraction: _isDirectMediaUrl(nextSource.url),
        );
        return;
      }

      // All resolutions, mirrors, and providers exhausted -> show fatal error screen
      _state = PlaybackState.error;
      _isPlaying = false;
      _syncWakelockAndPip();
      _errorMessage =
          'Playback unavailable across all qualities${reason != null ? " ($reason)" : ""}. Tap Retry to try again.';
      _safeNotify();
    } finally {
      _isHandlingFallback = false;
    }
  }

  /// Switch resolution manually (e.g. "480p", "720p", "1080p", "4K") with timestamp preservation.
  Future<void> switchResolution(String resKey) async {
    onUserInteraction();
    _userManuallyPickedQuality = true;

    // Check if switching to "Auto" on an HLS stream
    if (PlaybackQualityHelper.isAutoLabel(resKey) && _hlsTracks.isNotEmpty) {
      selectHlsTrack(null);
      return;
    }

    final targetUrl = _availableResolutions[resKey] ??
        _availableResolutions.entries
            .firstWhere(
              (e) =>
                  PlaybackQualityHelper.normalizeQualityLabel(e.key)
                      .toLowerCase() ==
                  PlaybackQualityHelper.normalizeQualityLabel(resKey)
                      .toLowerCase(),
              orElse: () => _availableResolutions.entries.firstWhere(
                (e) => e.key.toLowerCase().contains(resKey.toLowerCase()),
                orElse: () => const MapEntry('', ''),
              ),
            )
            .value;

    // If no separate URL map entry, check if an HLS variant track matches `resKey`
    if (targetUrl.isEmpty && _hlsTracks.isNotEmpty) {
      final targetH = PlaybackQualityHelper.parseHeight(resKey);
      if (targetH != null) {
        final matchTrack = PlaybackQualityHelper.pickBestCandidate(
          _hlsTracks,
          preferredQuality: resKey,
          heightOf: (t) => t.height,
          bandwidthOf: (t) => t.bitrate,
        );
        if (matchTrack != null) {
          selectHlsTrack(matchTrack);
          return;
        }
      }
    }

    if (targetUrl.isEmpty) {
      debugPrint('[PlayerController] switchResolution: No link found for $resKey');
      return;
    }

    // Clear failure blacklists for manual user selection
    _failedCandidateUrls.remove(targetUrl);
    if (SeriesVcloudRepository.isVcloudLink(targetUrl)) {
      _activeVcloudUrl = targetUrl.trim();
    }
    final cleanLabel = PlaybackQualityHelper.normalizeQualityLabel(resKey);
    _failedResolutionTiers.remove(cleanLabel.toLowerCase());
    _selectedResolution = cleanLabel;
    _currentServers = {};
    _selectedServer = '';

    final startSeconds = _position.inMilliseconds / 1000.0;
    showToast('Switching quality • $cleanLabel');

    await _playResolutionEntry(
      resKey,
      targetUrl,
      startPosition: startSeconds > 0 ? startSeconds : null,
    );
  }

  /// Select a specific HLS variant track (or `null` for Adaptive Auto).
  void selectHlsTrack(BetterPlayerAsmsTrack? track) {
    onUserInteraction();
    _userManuallyPickedQuality = true;
    final bp = _betterPlayerController;
    if (bp == null) return;

    try {
      if (track == null) {
        bp.setTrack(BetterPlayerAsmsTrack.defaultTrack());
        _currentHlsTrack = null;
        _selectedResolution = 'Auto';
        showToast('Quality • Auto (Adaptive)');
      } else {
        bp.setTrack(track);
        _currentHlsTrack = track;
        final label = PlaybackQualityHelper.normalizeQualityLabel(
          null,
          height: track.height,
        );
        _selectedResolution = label;
        showToast('Quality • $label');
      }
      _safeNotify();
    } catch (e) {
      debugPrint('[PlayerController] Error setting HLS track: $e');
    }
  }

  /// Switch to a different direct server (e.g. "Server 2 (FSLv2)", "Server 1 (FSL)", "FastDL", "Pixeldrain")
  Future<void> switchServer(String serverName, String streamUrl) async {
    if (streamUrl.isEmpty) return;
    onUserInteraction();
    _failedCandidateUrls.remove(streamUrl);
    _selectedServer = serverName;
    final startSeconds = _position.inMilliseconds / 1000.0;
    showToast('Server • $serverName', icon: Icons.dns_rounded);

    final targetSource = ExtractorLink(
      sourceName: serverName,
      displayName: serverName,
      url: streamUrl,
      quality: _currentSource?.quality ?? 720,
    );

    await _playSource(
      targetSource,
      startPosition: startSeconds > 0 ? startSeconds : null,
      skipServerExtraction: true,
    );
  }

  /// Switch to a different source / resolution with timestamp preservation.
  Future<void> switchSource(ExtractorLink source) async {
    onUserInteraction();
    _failedCandidateUrls.remove(source.url);
    _selectedResolution = _labelForSource(source);
    final startSeconds = _position.inMilliseconds / 1000.0;
    showToast('Source • ${source.displayName}', icon: Icons.dns_rounded);
    await _playSource(
      source,
      startPosition: startSeconds > 0 ? startSeconds : null,
    );
  }

  void _onPlayerEvent(BetterPlayerEvent event) {
    if (_isDisposed) return;
    switch (event.betterPlayerEventType) {
      case BetterPlayerEventType.initialized:
        _startupStallTimer?.cancel();
        _hasFirstFrameInitialized = true;
        _statusDetailMessage = null;
        _state = PlaybackState.playing;
        _isPlaying = true;
        _isAmbientPauseVisible = false;
        _ambientPauseTimer?.cancel();
        _syncWakelockAndPip();
        _betterPlayerController?.setVolume(1.0);
        if (_playbackSpeed != 1.0) {
          _betterPlayerController?.setSpeed(_playbackSpeed);
        }
        if (_betterPlayerController?.videoPlayerController?.value.duration !=
            null) {
          _duration = _betterPlayerController!
              .videoPlayerController!.value.duration!;
        }
        if (_targetSeekPosition != null &&
            _targetSeekPosition! > Duration.zero) {
          // Reflect the resumed timestamp immediately in the UI scrubber, while
          // letting BetterPlayerConfiguration.startAt execute `seekTo` BEFORE
          // `autoPlay` calls `play()` (never issuing a competing unawaited seekTo
          // here while `videoPlayerController.value.isPlaying` is still false).
          _position = _targetSeekPosition!;
        }
        timelineNotifier.value = (
          position: _position,
          duration: _duration,
          buffered: _buffered,
        );
        _updateTracksAndSubtitles();
        _scheduleDelayedHlsTrackCheck();
        _scheduleResumePlaybackVerification();
        _resetControlsTimer();
        _safeNotify();
        break;
      case BetterPlayerEventType.play:
        _startupStallTimer?.cancel();
        _state = PlaybackState.playing;
        _isPlaying = true;
        _isAmbientPauseVisible = false;
        _ambientPauseTimer?.cancel();
        _syncWakelockAndPip();
        _betterPlayerController?.setVolume(1.0);
        if (_targetSeekPosition != null &&
            _targetSeekPosition! > Duration.zero) {
          final target = _targetSeekPosition!;
          _targetSeekPosition = null;
          final currentPos =
              _betterPlayerController?.videoPlayerController?.value.position ??
                  Duration.zero;
          if ((currentPos - target).abs() > const Duration(seconds: 3)) {
            unawaited(_seekAndEnsurePlaying(target));
          }
        }
        _scheduleResumePlaybackVerification();
        if (_audioTracks.isEmpty || _hlsTracks.isEmpty) {
          _updateTracksAndSubtitles();
        }
        _resetControlsTimer();
        _safeNotify();
        break;
      case BetterPlayerEventType.pause:
        _resumePlayVerifyTimer?.cancel();
        _state = PlaybackState.paused;
        _isPlaying = false;
        _syncWakelockAndPip();
        onPlayerPaused?.call();
        _scheduleOrCancelAmbientPause();
        _safeNotify();
        break;
      case BetterPlayerEventType.bufferingStart:
        _state = PlaybackState.buffering;
        _isAmbientPauseVisible = false;
        _ambientPauseTimer?.cancel();
        _safeNotify();
        break;
      case BetterPlayerEventType.bufferingEnd:
        _state = _isPlaying ? PlaybackState.playing : PlaybackState.paused;
        if (_isPlaying) {
          _scheduleResumePlaybackVerification();
        }
        if (_audioTracks.isEmpty || _hlsTracks.isEmpty) {
          _updateTracksAndSubtitles();
        }
        _scheduleOrCancelAmbientPause();
        _safeNotify();
        break;
      case BetterPlayerEventType.changedSubtitles:
      case BetterPlayerEventType.tracksChanged:
        _updateTracksAndSubtitles();
        _safeNotify();
        break;
      case BetterPlayerEventType.cues:
        final cues = event.parameters?['cues'] as List<dynamic>?;
        if (cues != null) {
          _currentCues = cues.map((e) => e.toString()).toList();
          _syncActiveSubtitleNotifier();
        }
        break;
      case BetterPlayerEventType.finished:
        _state = PlaybackState.completed;
        _isPlaying = false;
        _isAmbientPauseVisible = false;
        _ambientPauseTimer?.cancel();
        _controlsVisible = true;
        _syncWakelockAndPip();
        onPlaybackComplete?.call();
        _safeNotify();
        break;
      case BetterPlayerEventType.exception:
        final exDesc = event.parameters?['exception']?.toString();
        debugPrint('[PlayerController] Playback exception: $exDesc');
        final resumeSec =
            (_targetSeekPosition ?? _position).inMilliseconds / 1000.0;
        unawaited(
          _handlePlaybackFailureAndFallback(
            failedSource: _currentSource,
            resumeSeconds: resumeSec > 0 ? resumeSec : null,
            reason: exDesc,
          ),
        );
        break;
      default:
        break;
    }
  }

  void _scheduleDelayedHlsTrackCheck() {
    _hlsTrackSyncTimer?.cancel();
    _hlsTrackSyncTimer = Timer(const Duration(milliseconds: 650), () {
      if (_isDisposed || _betterPlayerController == null) return;
      _syncHlsTracksAndApplyDefault();
    });
  }

  void _syncHlsTracksAndApplyDefault() {
    final bp = _betterPlayerController;
    if (bp == null) return;
    final rawAsms = bp.betterPlayerAsmsTracks;
    if (rawAsms.isEmpty) return;

    // Filter meaningful video variant tracks and deduplicate by height
    final byHeight = <int, BetterPlayerAsmsTrack>{};
    for (final t in rawAsms) {
      final h = t.height ?? 0;
      if (h <= 0) continue;
      final existing = byHeight[h];
      if (existing == null || (t.bitrate ?? 0) > (existing.bitrate ?? 0)) {
        byHeight[h] = t;
      }
    }
    if (byHeight.isEmpty) return;

    final sorted = byHeight.values.toList()
      ..sort((a, b) => (b.height ?? 0).compareTo(a.height ?? 0));
    _hlsTracks = sorted;

    if (!_appliedPreferredHlsTrackForSource && !_userManuallyPickedQuality) {
      _appliedPreferredHlsTrackForSource = true;
      if (_preferredWatchQuality.isAuto) {
        _currentHlsTrack = null;
        _selectedResolution = 'Auto';
      } else {
        final chosen = PlaybackQualityHelper.pickBestCandidate<BetterPlayerAsmsTrack>(
          _hlsTracks,
          preferredQuality: _preferredWatchQuality.value,
          heightOf: (t) => t.height,
          bandwidthOf: (t) => t.bitrate,
        );
        if (chosen != null) {
          try {
            bp.setTrack(chosen);
            _currentHlsTrack = chosen;
            _selectedResolution = PlaybackQualityHelper.normalizeQualityLabel(
              null,
              height: chosen.height,
            );
          } catch (_) {}
        }
      }
    }
    _safeNotify();
  }

  void _updateTracksAndSubtitles() {
    if (_betterPlayerController == null) return;
    _syncHlsTracksAndApplyDefault();

    final vController = _betterPlayerController!.videoPlayerController;
    final nativeAudio = vController?.value.audioTracks ?? [];
    final nativeText = vController?.value.textTracks ?? [];

    // 1. Audio tracks
    if (nativeAudio.isNotEmpty) {
      _audioTracks = [
        for (int i = 0; i < nativeAudio.length; i++)
          BetterPlayerAsmsAudioTrack(
            id: nativeAudio[i]['index'] as int?,
            label: _cleanLanguageName(
              nativeAudio[i]['language'] as String?,
              nativeAudio[i]['label'] as String?,
              channels: nativeAudio[i]['channels'] as int?,
              trackIndex: i,
              totalTracks: nativeAudio.length,
            ),
            language: nativeAudio[i]['language'] as String?,
          ),
      ];

      final selectedMap = nativeAudio.firstWhere(
        (a) => a['selected'] == true,
        orElse: () => nativeAudio.first,
      );
      final selId = selectedMap['index'] as int?;
      _currentAudioTrack = _audioTracks.firstWhere(
        (t) => t.id == selId,
        orElse: () => _audioTracks.first,
      );
    } else {
      final asmsAudios = _betterPlayerController!.betterPlayerAsmsAudioTracks;
      if (asmsAudios != null && asmsAudios.isNotEmpty) {
        _audioTracks = asmsAudios;
        _currentAudioTrack =
            _betterPlayerController!.betterPlayerAsmsAudioTrack ??
                _audioTracks.first;
      } else {
        _audioTracks = [];
        _currentAudioTrack = null;
      }
    }

    // 2. Subtitles
    _subtitleNativeIndices.clear();
    if (nativeText.isNotEmpty) {
      final langCounts = <String, int>{};
      for (final t in nativeText) {
        final code = (t['language'] as String? ?? '').toLowerCase();
        final rawLang = _mapCodeToLanguageName(code);
        final lang = rawLang.isNotEmpty ? rawLang : 'Subtitle';
        langCounts[lang] = (langCounts[lang] ?? 0) + 1;
      }

      final langCurrentIndex = <String, int>{};
      final generatedSources = <BetterPlayerSubtitlesSource>[];

      for (int i = 0; i < nativeText.length; i++) {
        final t = nativeText[i];
        final code = (t['language'] as String? ?? '').toLowerCase();
        final rawLang = _mapCodeToLanguageName(code);
        final lang = rawLang.isNotEmpty ? rawLang : 'Subtitle';
        final occ = (langCurrentIndex[lang] ?? 0) + 1;
        langCurrentIndex[lang] = occ;

        final subName = _cleanSubtitleName(
          t['language'] as String?,
          t['label'] as String?,
          trackIndex: i,
          occurrence: occ,
          totalSameLanguage: langCounts[lang] ?? 1,
        );

        final nativeIdx = t['index'] as int? ?? i;
        _subtitleNativeIndices[subName] = nativeIdx;

        generatedSources.add(
          BetterPlayerSubtitlesSource(
            type: BetterPlayerSubtitlesSourceType.network,
            name: subName,
            selectedByDefault: t['selected'] as bool? ?? false,
          ),
        );
      }

      _subtitleSources = [
        BetterPlayerSubtitlesSource(
          type: BetterPlayerSubtitlesSourceType.none,
          name: 'Off',
        ),
        ...generatedSources,
      ];

      if (!_subtitlesExplicitlyDisabled) {
        final selIdx = nativeText.indexWhere((t) => t['selected'] == true);
        if (selIdx >= 0 && selIdx < generatedSources.length) {
          _currentSubtitleSource = generatedSources[selIdx];
          final nativeIdx =
              _subtitleNativeIndices[_currentSubtitleSource!.name!] ?? selIdx;
          _betterPlayerController?.setTextTrack(
            _currentSubtitleSource!.name,
            nativeIdx,
          );
        } else {
          final engTracks = generatedSources
              .where((s) => (s.name ?? '').toLowerCase().contains('english'))
              .toList();
          final pick = engTracks.firstWhere(
            (s) => !(s.name ?? '').toLowerCase().contains('forced'),
            orElse: () => engTracks.isNotEmpty
                ? engTracks.first
                : (generatedSources.isNotEmpty
                    ? generatedSources.first
                    : _subtitleSources.first),
          );
          if (pick.type != BetterPlayerSubtitlesSourceType.none &&
              pick.name != 'Off') {
            _currentSubtitleSource = pick;
            final nativeIdx = _subtitleNativeIndices[pick.name!] ?? 0;
            _betterPlayerController?.setTextTrack(pick.name, nativeIdx);
          }
        }
      } else {
        _currentSubtitleSource = _subtitleSources.first;
        _betterPlayerController?.setTextTrack(null, -1);
        _currentCues = [];
      }
    } else {
      final subs = _betterPlayerController!.betterPlayerSubtitlesSourceList;
      if (subs.isNotEmpty) {
        final hasNone =
            subs.any((s) => s.type == BetterPlayerSubtitlesSourceType.none);
        _subtitleSources = [
          if (!hasNone)
            BetterPlayerSubtitlesSource(
              type: BetterPlayerSubtitlesSourceType.none,
              name: 'Off',
            ),
          ...subs.map(
            (s) => s.type == BetterPlayerSubtitlesSourceType.none &&
                    (s.name == null || s.name!.isEmpty)
                ? BetterPlayerSubtitlesSource(
                    type: BetterPlayerSubtitlesSourceType.none,
                    name: 'Off',
                  )
                : s,
          ),
        ];
        if (!_subtitlesExplicitlyDisabled) {
          _currentSubtitleSource =
              _betterPlayerController!.betterPlayerSubtitlesSource ??
                  _subtitleSources.firstWhere(
                    (s) =>
                        s.type != BetterPlayerSubtitlesSourceType.none &&
                        s.name != 'Off',
                    orElse: () => _subtitleSources.first,
                  );
        } else {
          _currentSubtitleSource = _subtitleSources.firstWhere(
            (s) =>
                s.type == BetterPlayerSubtitlesSourceType.none ||
                s.name == 'Off',
            orElse: () => _subtitleSources.first,
          );
          _betterPlayerController?.setTextTrack(null, -1);
          _currentCues = [];
        }
      } else {
        _subtitleSources = [
          BetterPlayerSubtitlesSource(
            type: BetterPlayerSubtitlesSourceType.none,
            name: 'Off',
          ),
        ];
        _currentSubtitleSource = _subtitleSources.first;
        _currentCues = [];
      }
    }
    _syncActiveSubtitleNotifier();
  }

  String _mapCodeToLanguageName(String code) {
    final c = code.toLowerCase().trim();
    switch (c) {
      case 'hin':
      case 'hi':
        return 'Hindi';
      case 'eng':
      case 'en':
        return 'English';
      case 'tam':
      case 'ta':
        return 'Tamil';
      case 'tel':
      case 'te':
        return 'Telugu';
      case 'ben':
      case 'bn':
        return 'Bengali';
      case 'mal':
      case 'ml':
        return 'Malayalam';
      case 'kan':
      case 'kn':
        return 'Kannada';
      case 'mar':
      case 'mr':
        return 'Marathi';
      case 'guj':
      case 'gu':
        return 'Gujarati';
      case 'pan':
      case 'pa':
        return 'Punjabi';
      case 'spa':
      case 'es':
        return 'Spanish';
      case 'fre':
      case 'fra':
      case 'fr':
        return 'French';
      case 'ger':
      case 'deu':
      case 'de':
        return 'German';
      case 'ita':
      case 'it':
        return 'Italian';
      case 'por':
      case 'pt':
        return 'Portuguese';
      case 'rus':
      case 'ru':
        return 'Russian';
      case 'jpn':
      case 'ja':
        return 'Japanese';
      case 'kor':
      case 'ko':
        return 'Korean';
      case 'chi':
      case 'zho':
      case 'zh':
        return 'Chinese';
      case 'ara':
      case 'ar':
        return 'Arabic';
      case 'tur':
      case 'tr':
        return 'Turkish';
      case 'twi':
        return 'Twi';
      case 'tha':
        return 'Thai';
      case 'vie':
        return 'Vietnamese';
      case 'ind':
        return 'Indonesian';
      case 'urd':
      case 'ur':
        return 'Urdu';
      default:
        return '';
    }
  }

  List<String> _extractLanguagesFromText(String text) {
    final lower = text.toLowerCase();
    final List<MapEntry<int, String>> found = [];

    void check(String pattern, String name) {
      final idx = lower.indexOf(pattern);
      if (idx != -1) {
        found.add(MapEntry(idx, name));
      }
    }

    check('hindi', 'Hindi');
    check('english', 'English');
    check('tamil', 'Tamil');
    check('telugu', 'Telugu');
    check('spanish', 'Spanish');
    check('french', 'French');
    check('german', 'German');
    check('italian', 'Italian');
    check('japanese', 'Japanese');
    check('korean', 'Korean');
    check('chinese', 'Chinese');
    check('bengali', 'Bengali');
    check('malayalam', 'Malayalam');
    check('kannada', 'Kannada');
    check('marathi', 'Marathi');
    check('punjabi', 'Punjabi');
    check('russian', 'Russian');
    check('portuguese', 'Portuguese');
    check('arabic', 'Arabic');
    check('turkish', 'Turkish');

    found.sort((a, b) => a.key.compareTo(b.key));
    final result = <String>[];
    for (final e in found) {
      if (!result.contains(e.value)) {
        result.add(e.value);
      }
    }
    return result;
  }

  String _cleanLanguageName(
    String? code,
    String? label, {
    int? channels,
    int trackIndex = 0,
    int totalTracks = 1,
  }) {
    final c = (code ?? '').toLowerCase().trim();
    String l = (label ?? '').trim();

    l = l
        .replaceAll(
            RegExp(r'(?:1)?vegamovies(?:\.tw|\.com)?', caseSensitive: false),
            '')
        .replaceAll(
            RegExp(r'hubcloud(?:\.ninja|\.club)?', caseSensitive: false), '')
        .replaceAll(RegExp(r'https?://\S+', caseSensitive: false), '')
        .replaceAll(RegExp(r'www\.\S+', caseSensitive: false), '')
        .replaceAll(RegExp(r'[\-_\[\]\(\)]+'), ' ')
        .trim();

    String langName = '';

    if (c.isNotEmpty && c != 'und' && c != 'unk' && c != 'mis' && c != 'mul') {
      langName = _mapCodeToLanguageName(c);
      if (langName.isEmpty && (c.length == 2 || c.length == 3)) {
        langName = c.toUpperCase();
      }
    }

    if (langName.isEmpty && l.isNotEmpty) {
      final langsInLabel = _extractLanguagesFromText(l);
      if (langsInLabel.isNotEmpty) {
        langName = langsInLabel.first;
      } else if (l.length > 2 && !l.toLowerCase().contains('audio')) {
        langName = l;
      }
    }

    if (langName.isEmpty) {
      final lastLangs = VcloudExtractorService().lastLanguages;
      if (lastLangs.isNotEmpty && trackIndex < lastLangs.length) {
        langName = lastLangs[trackIndex];
      }
    }

    if (langName.isEmpty) {
      final scanText = '$_title ${_currentSource?.displayName ?? ''}';
      final langsInTitle = _extractLanguagesFromText(scanText);
      if (langsInTitle.isNotEmpty && trackIndex < langsInTitle.length) {
        langName = langsInTitle[trackIndex];
      } else if (scanText.toLowerCase().contains('dual audio') ||
          scanText.toLowerCase().contains('dual')) {
        if (trackIndex == 0) {
          langName = 'Hindi';
        } else if (trackIndex == 1) {
          langName = 'English';
        }
      }
    }

    if (langName.isEmpty || langName.toLowerCase() == 'und') {
      if (totalTracks == 1) {
        if (_title.toLowerCase().contains('hindi')) {
          langName = 'Hindi';
        } else if (_title.toLowerCase().contains('english')) {
          langName = 'English';
        } else {
          langName = 'Default Audio';
        }
      } else {
        if (trackIndex == 0 &&
            (_title.toLowerCase().contains('hindi') ||
                _title.toLowerCase().contains('dual'))) {
          langName = 'Hindi';
        } else if (trackIndex == 1 &&
            (_title.toLowerCase().contains('english') ||
                _title.toLowerCase().contains('dual'))) {
          langName = 'English';
        } else {
          langName = 'Audio Track ${trackIndex + 1}';
        }
      }
    }

    if (channels != null && channels > 0) {
      if (channels == 6 && !langName.contains('5.1')) {
        langName = '$langName (5.1)';
      } else if (channels == 8 && !langName.contains('7.1')) {
        langName = '$langName (7.1)';
      }
    }

    return langName;
  }

  String _cleanSubtitleName(
    String? code,
    String? label, {
    int trackIndex = 0,
    int occurrence = 1,
    int totalSameLanguage = 1,
  }) {
    final c = (code ?? '').toLowerCase().trim();
    String l = (label ?? '').trim();

    final isWatermarkOnly = l.toLowerCase() == '1vegamovies.tw' ||
        l.toLowerCase() == 'vegamovies' ||
        l.toLowerCase() == 'hubcloud' ||
        l.toLowerCase() == 'vegamovies.tw';
    if (isWatermarkOnly) l = '';

    String baseName = '';
    if (c.isNotEmpty && c != 'und' && c != 'unk') {
      baseName = _mapCodeToLanguageName(c);
    }
    if (baseName.isEmpty && l.isNotEmpty) {
      final langsInLabel = _extractLanguagesFromText(l);
      if (langsInLabel.isNotEmpty) {
        baseName = langsInLabel.first;
      }
    }
    if (baseName.isEmpty) {
      baseName = 'Subtitle';
    }

    final lowerLabel = l.toLowerCase();
    String tag = '';
    if (lowerLabel.contains('forced')) {
      tag = 'Forced';
    } else if (lowerLabel.contains('sdh')) {
      tag = 'SDH';
    } else if (lowerLabel.contains('full')) {
      tag = 'Full';
    }

    if (tag.isNotEmpty) {
      return totalSameLanguage > 1
          ? '$baseName ($tag $occurrence)'
          : '$baseName ($tag)';
    }

    if (totalSameLanguage > 1) {
      return '$baseName $occurrence';
    }

    return baseName;
  }

  void _syncActiveSubtitleNotifier() {
    if (_isDisposed) return;
    final next = activeSubtitleTexts;
    if (!listEquals(subtitleCuesNotifier.value, next)) {
      subtitleCuesNotifier.value = List<String>.unmodifiable(next);
    }
  }

  Future<void> _seekAndEnsurePlaying(Duration target) async {
    final bp = _betterPlayerController;
    if (_isDisposed || bp == null) return;
    try {
      await bp.seekTo(target);
      if (!_isDisposed && _isPlaying && bp == _betterPlayerController) {
        await bp.play();
      }
    } catch (e) {
      debugPrint('[PlayerController] _seekAndEnsurePlaying error: $e');
    }
  }

  /// Safety net after resume/play: ensures native ExoPlayer `playWhenReady` is
  /// truly active whenever our controller state is playing.
  void _scheduleResumePlaybackVerification() {
    _resumePlayVerifyTimer?.cancel();
    _resumePlayVerifyTimer = Timer(const Duration(milliseconds: 350), () {
      if (_isDisposed || !_isPlaying || _isScrubbing) return;
      final bp = _betterPlayerController;
      final vp = bp?.videoPlayerController;
      if (bp == null || vp == null || !vp.value.initialized) return;
      if (!vp.value.isPlaying && _state == PlaybackState.playing) {
        debugPrint(
          '[PlayerController] Resyncing native play() after resume seek',
        );
        bp.play();
      }
    });
  }

  void _startPositionTracking() {
    _positionTimer?.cancel();
    _positionTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (_isDisposed) return;
      if (!_isPlaying && _state != PlaybackState.buffering) return;
      final controller = _betterPlayerController?.videoPlayerController;
      if (controller != null && controller.value.initialized) {
        if (_lastRelativeSeekTime != null &&
            DateTime.now().difference(_lastRelativeSeekTime!).inMilliseconds <
                1000) {
          return;
        }
        final newPosition = controller.value.position;
        final newDuration = controller.value.duration ?? Duration.zero;
        final bufferedRanges = controller.value.buffered;
        Duration newBuffered = Duration.zero;
        if (bufferedRanges.isNotEmpty) {
          newBuffered = bufferedRanges.last.end;
        }

        // Self-healing guard: if UI state is playing (not completed, not
        // scrubbing, not buffering) yet native ExoPlayer is paused, nudge play().
        final notAtEnd = newDuration == Duration.zero ||
            newPosition < newDuration - const Duration(seconds: 1);
        if (_isPlaying &&
            _state == PlaybackState.playing &&
            !_isScrubbing &&
            !controller.value.isPlaying &&
            !controller.value.isBuffering &&
            notAtEnd) {
          final now = DateTime.now();
          if (_lastAutoPlayHealAt == null ||
              now.difference(_lastAutoPlayHealAt!).inMilliseconds >= 900) {
            _lastAutoPlayHealAt = now;
            _betterPlayerController?.play();
          }
        }
        if (newPosition != _position ||
            newDuration != _duration ||
            newBuffered != _buffered) {
          _position = newPosition;
          _duration = newDuration;
          _buffered = newBuffered;
          timelineNotifier.value = (
            position: _position,
            duration: _duration,
            buffered: _buffered,
          );
          onProgressUpdate?.call(_position, _duration);
        }
        if (isSubtitleActive) {
          _syncActiveSubtitleNotifier();
        }
      }
    });
  }

  // ─── Controls & Ambient Pause ──────────────────────────────────────────

  void togglePlayPause() {
    if (_isPlaying) {
      pause();
    } else {
      play();
    }
  }

  void play() {
    _isPlaying = true;
    _state = PlaybackState.playing;
    _isAmbientPauseVisible = false;
    _ambientPauseTimer?.cancel();
    _syncWakelockAndPip();
    _resetControlsTimer();
    _safeNotify();
    _betterPlayerController?.play();
  }

  void pause() {
    _resumePlayVerifyTimer?.cancel();
    _isPlaying = false;
    _state = PlaybackState.paused;
    _syncWakelockAndPip();
    _controlsTimer?.cancel();
    onPlayerPaused?.call();
    _scheduleOrCancelAmbientPause();
    _safeNotify();
    _betterPlayerController?.pause();
  }

  /// Exits Ambient Pause Info View and immediately resumes playback.
  void resumeFromAmbientPause() {
    _isAmbientPauseVisible = false;
    _ambientPauseTimer?.cancel();
    _controlsVisible = false;
    play();
  }

  /// Exits Ambient Pause Info View back to interactive player controls and resets inactivity timer.
  void dismissAmbientPauseToControls() {
    if (!_isAmbientPauseVisible) return;
    _isAmbientPauseVisible = false;
    _controlsVisible = true;
    _safeNotify();
    _scheduleOrCancelAmbientPause();
  }

  /// Called on any user touch/drag/button interaction to reset auto-hide and ambient pause timers.
  void onUserInteraction() {
    _lastControlInteractionTime = DateTime.now();
    if (_isAmbientPauseVisible) {
      _isAmbientPauseVisible = false;
      _controlsVisible = true;
      _safeNotify();
    }
    _resetControlsTimer();
    _scheduleOrCancelAmbientPause();
  }

  void _scheduleOrCancelAmbientPause() {
    _ambientPauseTimer?.cancel();
    final canShowAmbient = _hasFirstFrameInitialized &&
        !_isPlaying &&
        _state == PlaybackState.paused &&
        !_isScrubbing &&
        !_isModalOpen &&
        !_isInPip &&
        !_isLocked;

    if (!canShowAmbient) {
      if (_isAmbientPauseVisible) {
        _isAmbientPauseVisible = false;
      }
      return;
    }

    if (_isAmbientPauseVisible) return;

    _ambientPauseTimer = Timer(ambientPauseInactivityDelay, () {
      if (_isDisposed) return;
      if (_hasFirstFrameInitialized &&
          !_isPlaying &&
          _state == PlaybackState.paused &&
          !_isScrubbing &&
          !_isModalOpen &&
          !_isInPip &&
          !_isLocked) {
        _isAmbientPauseVisible = true;
        _controlsVisible = false;
        _safeNotify();
      }
    });
  }

  void seekTo(Duration position) {
    final vp = _betterPlayerController?.videoPlayerController;
    if (vp == null || !vp.value.initialized) return;
    _hasUserManuallySeeked = true;
    final clamped = position < Duration.zero
        ? Duration.zero
        : (_duration > Duration.zero && position > _duration
            ? _duration
            : position);
    _position = clamped;
    _targetRelativeSeekPosition = null;
    timelineNotifier.value = (
      position: _position,
      duration: _duration,
      buffered: _buffered,
    );
    _betterPlayerController?.seekTo(clamped);
    _syncActiveSubtitleNotifier();
    _scheduleOrCancelAmbientPause();
  }

  void seekRelative(Duration offset) {
    final vp = _betterPlayerController?.videoPlayerController;
    if (vp == null || !vp.value.initialized) return;
    _hasUserManuallySeeked = true;

    final now = DateTime.now();
    Duration basePosition;
    if (_targetRelativeSeekPosition != null &&
        _lastRelativeSeekTime != null &&
        now.difference(_lastRelativeSeekTime!).inMilliseconds < 1200) {
      basePosition = _targetRelativeSeekPosition!;
    } else {
      basePosition = _position;
    }

    final newPos = basePosition + offset;
    final clamped = newPos < Duration.zero
        ? Duration.zero
        : (_duration > Duration.zero && newPos > _duration
            ? _duration
            : newPos);

    _targetRelativeSeekPosition = clamped;
    _lastRelativeSeekTime = now;
    _position = clamped;
    timelineNotifier.value = (
      position: _position,
      duration: _duration,
      buffered: _buffered,
    );
    onProgressUpdate?.call(_position, _duration);
    _betterPlayerController?.seekTo(clamped);
    _syncActiveSubtitleNotifier();
    _scheduleOrCancelAmbientPause();
  }

  void skipForward() {
    seekRelative(const Duration(seconds: 10));
  }

  void skipBackward() {
    seekRelative(const Duration(seconds: -10));
  }

  void nextEpisode() {
    if (!hasNextEpisode || _season == null || _episode == null) return;
    onNextEpisode?.call(_season!, _episode! + 1);
  }

  void previousEpisode() {
    if (!hasPreviousEpisode || _season == null || _episode == null) return;
    onPreviousEpisode?.call(_season!, _episode! - 1);
  }

  void setPlaybackSpeed(double speed, {bool showHudToast = false}) {
    final clamped = speed.clamp(0.25, 2.0);
    _playbackSpeed = clamped;
    _betterPlayerController?.setSpeed(clamped);
    if (showHudToast) {
      showToast(
        clamped == 1.0 ? 'Speed • Normal (1.0×)' : 'Speed • $clamped×',
        icon: Icons.speed_rounded,
      );
    }
    _safeNotify();
  }

  void setResizeMode(VideoResizeMode mode, {bool showHudToast = false}) {
    _resizeMode = mode;
    _betterPlayerController?.setOverriddenFit(_getBetterPlayerFit());
    if (showHudToast) {
      final desc = switch (mode) {
        VideoResizeMode.fit => 'Fit to Screen (Original)',
        VideoResizeMode.fill => 'Zoomed to Fill',
        VideoResizeMode.zoom => 'Stretched to Screen',
      };
      showToast(
        desc,
        icon: mode == VideoResizeMode.fit
            ? Icons.fit_screen_rounded
            : Icons.fullscreen_rounded,
      );
    }
    _safeNotify();
  }

  void cycleResizeMode() {
    onUserInteraction();
    switch (_resizeMode) {
      case VideoResizeMode.fit:
        setResizeMode(VideoResizeMode.fill, showHudToast: true);
        break;
      case VideoResizeMode.fill:
        setResizeMode(VideoResizeMode.zoom, showHudToast: true);
        break;
      case VideoResizeMode.zoom:
        setResizeMode(VideoResizeMode.fit, showHudToast: true);
        break;
    }
  }

  String get resizeModeLabel {
    switch (_resizeMode) {
      case VideoResizeMode.fit:
        return 'Fit';
      case VideoResizeMode.fill:
        return 'Fill';
      case VideoResizeMode.zoom:
        return 'Stretch';
    }
  }

  BoxFit _getBetterPlayerFit() {
    switch (_resizeMode) {
      case VideoResizeMode.fit:
        return BoxFit.contain;
      case VideoResizeMode.fill:
        return BoxFit.cover;
      case VideoResizeMode.zoom:
        return BoxFit.fill;
    }
  }

  // ─── Audio Track Switching ─────────────────────────────────────────────

  void setAudioTrack(BetterPlayerAsmsAudioTrack track) {
    onUserInteraction();
    if (_betterPlayerController == null) return;
    _currentAudioTrack = track;
    try {
      final trackToSet = BetterPlayerAsmsAudioTrack(
        id: track.id,
        label: track.label,
        language: track.language ?? track.label ?? 'und',
        url: track.url,
      );
      _betterPlayerController!.setAudioTrack(trackToSet);
      showToast(
        'Audio • ${track.label ?? track.language ?? "Default"}',
        icon: Icons.graphic_eq_rounded,
      );
    } catch (e) {
      debugPrint('[PlayerController] Error switching audio: $e');
    }
    _safeNotify();
  }

  // ─── Subtitle Track Switching ──────────────────────────────────────────

  void setSubtitleSource(BetterPlayerSubtitlesSource source) {
    onUserInteraction();
    if (_betterPlayerController == null) return;
    if (source.type == BetterPlayerSubtitlesSourceType.none ||
        source.name == 'Off') {
      disableSubtitles();
      return;
    }

    _subtitlesExplicitlyDisabled = false;
    _currentSubtitleSource = source;
    final nonNone = _subtitleSources
        .where((s) =>
            s.type != BetterPlayerSubtitlesSourceType.none && s.name != 'Off')
        .toList();
    final idx = nonNone.indexOf(source);
    final nativeIdx = _subtitleNativeIndices[source.name] ?? idx;

    _betterPlayerController!.setTextTrack(
      source.name,
      nativeIdx >= 0 ? nativeIdx : 0,
    );

    if (source.urls != null && source.urls!.isNotEmpty) {
      _betterPlayerController!.setupSubtitleSource(source);
    }
    showToast(
      'Subtitles • ${source.name ?? "Enabled"}',
      icon: Icons.subtitles_rounded,
    );
    _syncActiveSubtitleNotifier();
    _safeNotify();
  }

  List<String> get activeSubtitleTexts {
    if (!isSubtitleActive) return const [];
    final validExoCues =
        _currentCues.where((c) => c.trim().isNotEmpty).toList();
    if (validExoCues.isNotEmpty) {
      return validExoCues;
    }
    final bp = _betterPlayerController;
    if (bp != null) {
      final rendered = bp.renderedSubtitle;
      if (rendered != null && rendered.texts != null) {
        final validTexts =
            rendered.texts!.where((c) => c.trim().isNotEmpty).toList();
        if (validTexts.isNotEmpty) return validTexts;
      }
      if (bp.subtitlesLines.isNotEmpty) {
        final pos = _position;
        for (final sub in bp.subtitlesLines) {
          if (sub.start != null &&
              sub.end != null &&
              sub.start! <= pos &&
              sub.end! >= pos) {
            if (sub.texts != null) {
              final validTexts =
                  sub.texts!.where((c) => c.trim().isNotEmpty).toList();
              if (validTexts.isNotEmpty) return validTexts;
            }
          }
        }
      }
    }
    return const [];
  }

  void disableSubtitles() {
    onUserInteraction();
    _subtitlesExplicitlyDisabled = true;
    if (_betterPlayerController == null) return;
    _betterPlayerController!.setTextTrack(null, -1);

    final noneSource = _subtitleSources.firstWhere(
      (s) => s.type == BetterPlayerSubtitlesSourceType.none,
      orElse: () => BetterPlayerSubtitlesSource(
        type: BetterPlayerSubtitlesSourceType.none,
        name: 'Off',
      ),
    );
    _betterPlayerController!.setupSubtitleSource(noneSource);
    _currentSubtitleSource = noneSource;
    _currentCues = [];
    showToast('Subtitles • Off', icon: Icons.subtitles_off_rounded);
    _syncActiveSubtitleNotifier();
    _safeNotify();
  }

  bool get hasAudioTracks => _audioTracks.length > 1;

  bool get hasSubtitles =>
      _subtitleSources.any((s) => s.type != BetterPlayerSubtitlesSourceType.none);

  bool get isSubtitleActive =>
      !_subtitlesExplicitlyDisabled &&
      _currentSubtitleSource != null &&
      _currentSubtitleSource!.type != BetterPlayerSubtitlesSourceType.none &&
      _currentSubtitleSource!.name != 'Off';

  // ─── Controls Visibility ───────────────────────────────────────────────

  bool _isModalOpen = false;
  bool get isModalOpen => _isModalOpen;

  void setScrubbing(bool scrubbing) {
    _isScrubbing = scrubbing;
    if (scrubbing) {
      _controlsTimer?.cancel();
      _ambientPauseTimer?.cancel();
      _isAmbientPauseVisible = false;
      _controlsVisible = true;
    } else {
      _resetControlsTimer();
      _scheduleOrCancelAmbientPause();
    }
  }

  DateTime? _lastControlInteractionTime;
  DateTime? get lastControlInteractionTime => _lastControlInteractionTime;

  bool get isActivelyTappingControls {
    if (_lastControlInteractionTime == null) return false;
    return DateTime.now().difference(_lastControlInteractionTime!) <
        const Duration(milliseconds: 1000);
  }

  void markControlInteraction() {
    onUserInteraction();
  }

  void setPipMode(bool inPip) {
    _isInPip = inPip;
    if (inPip) {
      _isModalOpen = false;
      _controlsVisible = false;
      _isAmbientPauseVisible = false;
      _controlsTimer?.cancel();
      _ambientPauseTimer?.cancel();
    } else {
      _scheduleOrCancelAmbientPause();
    }
    _safeNotify();
  }

  void setModalOpen(bool open) {
    if (_isInPip) return;
    _isModalOpen = open;
    if (open) {
      _controlsTimer?.cancel();
      _ambientPauseTimer?.cancel();
      _isAmbientPauseVisible = false;
      _controlsVisible = true;
    } else {
      _resetControlsTimer();
      _scheduleOrCancelAmbientPause();
    }
    _safeNotify();
  }

  void showControls() {
    if (_isLocked || _isInPip) return;
    _isAmbientPauseVisible = false;
    _controlsVisible = true;
    _safeNotify();
    _resetControlsTimer();
    _scheduleOrCancelAmbientPause();
  }

  void hideControls({bool force = false}) {
    if (_isModalOpen && !force && !_isInPip) return;
    _controlsVisible = false;
    _controlsTimer?.cancel();
    _safeNotify();
    _scheduleOrCancelAmbientPause();
  }

  void toggleControls() {
    if (_isInPip) return;
    if (_isAmbientPauseVisible) {
      dismissAmbientPauseToControls();
      return;
    }
    if (_controlsVisible) {
      hideControls();
    } else {
      showControls();
    }
  }

  void _resetControlsTimer() {
    _controlsTimer?.cancel();
    if (_isModalOpen || _isScrubbing || _isInPip) return;
    _controlsTimer = Timer(const Duration(milliseconds: 3200), () {
      if (_isPlaying &&
          _controlsVisible &&
          !_isModalOpen &&
          !_isScrubbing &&
          !_isInPip) {
        hideControls();
      }
    });
  }

  void toggleLock() {
    _isLocked = !_isLocked;
    if (_isLocked) {
      _controlsVisible = false;
      _isAmbientPauseVisible = false;
      _ambientPauseTimer?.cancel();
    } else {
      _controlsVisible = true;
      _resetControlsTimer();
      _scheduleOrCancelAmbientPause();
    }
    _safeNotify();
  }

  // ─── Retry ─────────────────────────────────────────────────────────────

  Future<void> retry() async {
    if (_isDisposed) return;
    final resumeSec = _position > Duration.zero
        ? _position.inMilliseconds / 1000.0
        : null;
    _failedCandidateUrls.clear();
    _failedResolutionTiers.clear();
    _hlsAutoFallbackTried = false;
    _streamResolverFallbackTried = false;
    _extractionCompleted = false;
    _state = PlaybackState.extracting;
    _errorMessage = null;
    _statusDetailMessage = null;
    _sources.clear();
    _providerStatuses.clear();
    _safeNotify();
    await _launchInitialFlow(startPosition: resumeSec);
  }

  // ─── Cleanup ───────────────────────────────────────────────────────────

  @override
  void dispose() {
    _isDisposed = true;
    _controlsTimer?.cancel();
    _ambientPauseTimer?.cancel();
    _positionTimer?.cancel();
    _startupStallTimer?.cancel();
    _hlsTrackSyncTimer?.cancel();
    _resumePlayVerifyTimer?.cancel();
    _toastTimer?.cancel();
    try {
      WakelockPlus.disable();
    } catch (_) {}
    try {
      VolumeController.instance.removeListener();
      VolumeController.instance.showSystemUI = true;
    } catch (_) {}
    _betterPlayerController?.removeEventsListener(_onPlayerEvent);
    _betterPlayerController?.dispose();
    _betterPlayerController = null;
    timelineNotifier.dispose();
    subtitleCuesNotifier.dispose();
    volumeNotifier.dispose();
    toastNotifier.dispose();
    super.dispose();
  }
}
