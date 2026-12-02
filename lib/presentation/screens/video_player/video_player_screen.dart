library;

import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:better_player_plus/better_player_plus.dart';

import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../../data/local/download_manager.dart';
import '../../../domain/models/content_detail.dart';
import '../../providers/watch_history_provider.dart';
import '../../providers/detail_provider.dart';
import '../../providers/playback_settings_provider.dart';
import '../../../pip/pip_controller.dart';
import '../../../services/extraction/series_vcloud_repository.dart';
import '../../../services/peachify_extractor.dart';
import 'ambient_pause_overlay.dart';
import 'frame_capture_helper.dart';
import 'player_controller.dart';
import 'player_gestures.dart';
import 'vidstack/vidstack_player_overlay.dart';

class VideoPlayerScreen extends ConsumerStatefulWidget {
  final String url;
  final String? originalUrl;
  final String title;
  final int tmdbId;
  final String mediaType;
  final List<int>? seasons;

  final int? season;
  final int? episode;
  final bool isOffline;
  final bool isDirectLink;
  final String? posterUrl;
  final String? backdropUrl;
  final String? logoUrl;
  final String? description;
  final List<String>? genres;
  final String? episodeTitle;
  final String? qualityLabel;
  final double? startPosition;
  final int? year;
  final String? imdbId;
  final Map<String, PeachifyStream>? extractedStreams;
  final bool is3rdPartyHosted;
  final Future<String?> Function()? streamResolver;
  final Map<String, String>? initialResolutionMap;
  final Future<Map<String, String>> Function()? resolutionMapResolver;

  const VideoPlayerScreen({
    super.key,
    required this.url,
    this.originalUrl,
    required this.title,
    required this.tmdbId,
    required this.mediaType,
    this.seasons,
    this.season,
    this.episode,
    this.year,
    this.imdbId,
    this.isOffline = false,
    this.isDirectLink = false,
    this.posterUrl,
    this.backdropUrl,
    this.logoUrl,
    this.description,
    this.genres,
    this.episodeTitle,
    this.qualityLabel,
    this.startPosition,
    this.extractedStreams,
    this.is3rdPartyHosted = false,
    this.streamResolver,
    this.initialResolutionMap,
    this.resolutionMapResolver,
  });

  @override
  ConsumerState<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends ConsumerState<VideoPlayerScreen>
    with WidgetsBindingObserver {
  /// Wraps ONLY the live `BetterPlayer` `Texture` surface (below all HUD overlays).
  final GlobalKey _videoSurfaceBoundaryKey = GlobalKey();

  late final PlayerController _controller;
  String? _resolvedLogoUrl;
  Timer? _progressSaveTimer;
  Timer? _bgPauseTimer;
  Timer? _pipExitCheckTimer;
  bool _pausedByBackground = false;
  Timer? _initialFrameCaptureTimer;

  bool _hasStartedPlaying = false;
  bool _loadingOverlayDismissed = false;
  bool _isInPipMode = false;
  bool _isExiting = false;
  bool _isCapturingFrame = false;

  // 3-second rewind tracking (prevents repeated -3s creep if closed before reaching saved mark)
  double? _initialSavedSeconds;
  double? _rewoundStartSeconds;

  // Latest captured frame path + timestamp for Continue Watching
  String? _latestCapturedThumbnailPath;
  int? _latestThumbnailUpdatedAt;
  String? _initialHistoryVcloudUrl;
  String? _lastSavedVcloudUrl;

  static final TextStyle _subtitleTextStyle = GoogleFonts.inter(
    color: const Color(0xFFF8F8FA),
    fontSize: 15.0,
    fontWeight: FontWeight.w600,
    height: 1.35,
    letterSpacing: 0.05,
    shadows: const [
      Shadow(
        color: Colors.black,
        blurRadius: 4,
        offset: Offset(0, 1),
      ),
      Shadow(
        color: Colors.black87,
        blurRadius: 8,
      ),
    ],
  );

  String get _cleanTitle => DownloadItem.sanitizeDisplayTitle(widget.title);

  String? _resolveInitialQualityLabel() {
    if (widget.qualityLabel != null && widget.qualityLabel!.trim().isNotEmpty) {
      return widget.qualityLabel!.trim();
    }
    if (widget.isOffline) {
      final candidate = '${widget.title} ${widget.url}';
      final m = RegExp(
        r'\b(2160p|4k|1440p|1080p|720p|480p|360p)\b',
        caseSensitive: false,
      ).firstMatch(candidate);
      if (m != null) return m.group(1);
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final incomingLogo = widget.logoUrl?.trim();
    if (incomingLogo != null && incomingLogo.isNotEmpty) {
      final isHttp = incomingLogo.startsWith('http://') ||
          incomingLogo.startsWith('https://');
      if (isHttp || File(incomingLogo).existsSync()) {
        _resolvedLogoUrl = incomingLogo;
      }
    }

    _lockLandscape();
    _resolveLogoIfNeeded();

    _controller = PlayerController();
    _controller.addListener(_onControllerUpdate);
    _controller.onPlayerPaused = _onPlayerPausedCaptureFrame;

    _setupPipListeners();

    _progressSaveTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      _saveWatchProgress();
    });

    // Resolve saved position and apply 3-second reverse resume ONCE
    double? rawResumeSeconds = widget.startPosition;
    if (widget.tmdbId > 0 && ref.read(continueWatchingSettingsProvider)) {
      final history = ref.read(watchHistoryProvider);
      for (final h in history) {
        final sameMedia = h.tmdbId == widget.tmdbId &&
            (widget.season == null || h.season == widget.season) &&
            (widget.episode == null || h.episode == widget.episode);
        if (sameMedia) {
          _latestCapturedThumbnailPath = h.thumbnailPath;
          _latestThumbnailUpdatedAt = h.thumbnailUpdatedAt;
          _initialHistoryVcloudUrl = h.vcloudUrl;
          if (rawResumeSeconds == null &&
              h.currentTime > 2 &&
              !h.isFinished) {
            rawResumeSeconds = h.currentTime;
          }
          break;
        }
      }
    }

    double? effectiveStartPosition;
    if (rawResumeSeconds != null && rawResumeSeconds > 0) {
      _initialSavedSeconds = rawResumeSeconds;
      effectiveStartPosition =
          WatchHistoryItem.computeResumePosition(rawResumeSeconds);
      _rewoundStartSeconds = effectiveStartPosition;
    }

    final settingsState = ref.read(playbackSettingsProvider);
    final preferredQuality =
        settingsState.isLoaded ? settingsState.watchQuality : null;

    _controller.initialize(
      title: _cleanTitle,
      tmdbId: widget.tmdbId,
      mediaType: widget.mediaType,
      year: widget.year,
      imdbId: widget.imdbId,
      season: widget.season,
      episode: widget.episode,
      directUrl: (widget.isDirectLink || widget.isOffline) &&
              widget.url.isNotEmpty
          ? widget.url
          : null,
      originalUrl: widget.originalUrl ?? _initialHistoryVcloudUrl,
      startPosition: effectiveStartPosition,
      seasonNumbers: widget.seasons,
      streamResolver: widget.streamResolver,
      initialResolutionMap: widget.initialResolutionMap,
      resolutionMapResolver: widget.resolutionMapResolver,
      extractedStreams: widget.extractedStreams,
      preferredWatchQuality: preferredQuality,
      initialQualityLabel: _resolveInitialQualityLabel(),
    );
  }

  void _onControllerUpdate() {
    if (_controller.state == PlaybackState.playing && !_hasStartedPlaying) {
      if (mounted) {
        setState(() {
          _hasStartedPlaying = true;
        });
      }
      // Capture an initial clean frame shortly after first playback begins
      _initialFrameCaptureTimer?.cancel();
      _initialFrameCaptureTimer =
          Timer(const Duration(milliseconds: 1600), () {
        if (mounted && _hasStartedPlaying && !_isExiting) {
          unawaited(_captureCurrentVideoFrame());
        }
      });
    } else if (_hasStartedPlaying &&
        !_isExiting &&
        !widget.isOffline &&
        _controller.activeVcloudUrl != null &&
        _controller.activeVcloudUrl != _lastSavedVcloudUrl &&
        _controller.position.inSeconds >= 3) {
      _saveWatchProgress();
    }
  }

  void _onPlayerPausedCaptureFrame() {
    if (!mounted || !_hasStartedPlaying || _isInPipMode) return;
    // Capture the crisp paused frame immediately while texture is steady on screen
    Future<void>.delayed(const Duration(milliseconds: 60), () {
      if (!mounted || !_hasStartedPlaying) return;
      unawaited(
        _captureCurrentVideoFrame().then((res) {
          if (res != null && mounted) {
            _saveWatchProgress();
          }
        }),
      );
    });
  }

  Future<CapturedFrameResult?> _captureCurrentVideoFrame() async {
    if (!_hasStartedPlaying || widget.tmdbId <= 0 || _isCapturingFrame) {
      return null;
    }
    final bp = _controller.betterPlayerController;
    if (bp == null || bp.videoPlayerController?.value.initialized != true) {
      return null;
    }

    _isCapturingFrame = true;
    try {
      final captured = await VideoFrameCaptureHelper.captureFromBoundary(
        boundaryKey: _videoSurfaceBoundaryKey,
        tmdbId: widget.tmdbId,
        season: widget.season,
        episode: widget.episode,
        hasExistingValidCapture: _latestCapturedThumbnailPath != null &&
            _latestCapturedThumbnailPath!.isNotEmpty,
      );
      if (captured != null) {
        _latestCapturedThumbnailPath = captured.filePath;
        _latestThumbnailUpdatedAt = captured.updatedAt;
      }
      return captured;
    } finally {
      _isCapturingFrame = false;
    }
  }

  Future<void> _lockLandscape() async {
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    await SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.immersiveSticky,
      overlays: [],
    );
  }

  Future<void> _restoreOrientations() async {
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    await SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.immersiveSticky,
      overlays: [],
    );
    // Re-assert immersiveSticky after Android finishes rotating back to
    // portrait, since orientation transitions can transiently restore bars.
    Future<void>.delayed(const Duration(milliseconds: 300), () {
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.immersiveSticky,
        overlays: [],
      );
    });
  }

  void _resolveLogoIfNeeded() {
    if (_resolvedLogoUrl == null || _resolvedLogoUrl!.isEmpty) {
      final normType =
          (widget.mediaType == 'tv' || widget.mediaType == 'series')
              ? 'tv'
              : 'movie';
      ref
          .read(
            tmdbLogoProvider(
              TmdbLogoParams(tmdbId: widget.tmdbId, mediaType: normType),
            ).future,
          )
          .then((logo) {
        if (mounted && logo != null && logo.isNotEmpty) {
          setState(() {
            _resolvedLogoUrl = logo;
          });
        }
      }).catchError((_) {});
    }
  }

  void _setupPipListeners() {
    PipController.instance.onPipModeChanged = (inPip) {
      if (!mounted) return;
      setState(() {
        _isInPipMode = inPip;
      });
      _controller.setPipMode(inPip);
      _pipExitCheckTimer?.cancel();
      if (!inPip) {
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.immersiveSticky,
          overlays: [],
        );
        // If the PiP window was dismissed (not expanded), the app stays in the
        // background: stop playback instead of leaving audio running.
        _pipExitCheckTimer = Timer(const Duration(milliseconds: 700), () {
          if (!mounted || _isInPipMode) return;
          if (WidgetsBinding.instance.lifecycleState !=
                  AppLifecycleState.resumed &&
              _controller.isPlaying) {
            _pausedByBackground = true;
            _controller.pause();
          }
        });
      }
    };

    PipController.instance.onUserLeaveHint = () {
      if (!mounted) return;
      if (_controller.isPlaying && !_controller.isLocked) {
        _handlePip();
      }
    };

    PipController.instance.onPipAction = (action) {
      if (!mounted) return;
      switch (action) {
        case 'play':
          _controller.play();
          break;
        case 'pause':
          _controller.pause();
          break;
        case 'seekForward':
          _controller.skipForward();
          break;
        case 'seekBackward':
          _controller.skipBackward();
          break;
      }
    };
  }

  void _saveWatchProgress() {
    if (!_hasStartedPlaying || widget.tmdbId <= 0 || !mounted) return;
    if (_controller.position <= Duration.zero) return;

    try {
      if (!ref.read(continueWatchingSettingsProvider)) return;

      double saveSeconds = _controller.position.inMilliseconds / 1000.0;
      // Guard: if we resumed 3s behind `_initialSavedSeconds` and the user closed
      // before advancing past `_initialSavedSeconds` (without manually seeking),
      // preserve `_initialSavedSeconds` so repeated open/close never creeps backward!
      if (_initialSavedSeconds != null &&
          _rewoundStartSeconds != null &&
          !_controller.hasUserManuallySeeked &&
          saveSeconds >= _rewoundStartSeconds! - 0.5 &&
          saveSeconds < _initialSavedSeconds!) {
        saveSeconds = _initialSavedSeconds!;
      }

      final now = DateTime.now().millisecondsSinceEpoch;
      final rawOrig = widget.originalUrl;
      final resolvedVcloudUrl = widget.isOffline
          ? null
          : (_controller.activeVcloudUrl ??
              ((rawOrig != null && SeriesVcloudRepository.isVcloudLink(rawOrig))
                  ? rawOrig.trim()
                  : _initialHistoryVcloudUrl));
      final resolvedPlayUrl = widget.isOffline
          ? (widget.originalUrl ?? widget.url)
          : _controller.activePlayUrl;
      if (resolvedVcloudUrl != null && resolvedVcloudUrl.isNotEmpty) {
        _lastSavedVcloudUrl = resolvedVcloudUrl;
      }

      unawaited(
        ref.read(watchHistoryProvider.notifier).saveProgress(
              WatchHistoryItem(
                tmdbId: widget.tmdbId,
                mediaType: widget.mediaType,
                title: _cleanTitle,
                posterUrl: widget.posterUrl,
                backdropUrl: widget.backdropUrl,
                thumbnailPath: _latestCapturedThumbnailPath,
                thumbnailUpdatedAt: _latestThumbnailUpdatedAt ??
                    (_latestCapturedThumbnailPath != null ? now : null),
                vcloudUrl: resolvedVcloudUrl,
                playUrl: resolvedPlayUrl,
                playUrlSavedAt:
                    (resolvedPlayUrl != null && resolvedPlayUrl.isNotEmpty)
                        ? now
                        : null,
                preferredQuality: _controller.selectedResolution.isNotEmpty
                    ? _controller.selectedResolution
                    : _resolveInitialQualityLabel(),
                season: widget.season,
                episode: widget.episode,
                episodeTitle: widget.episodeTitle,
                currentTime: saveSeconds,
                duration: _controller.duration.inMilliseconds / 1000.0,
                timestamp: now,
              ),
            ),
      );
    } catch (e) {
      debugPrint('[VideoPlayer] Error saving watch progress: $e');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) {
      if (_hasStartedPlaying &&
          !_isInPipMode &&
          !PipController.instance.isInPipMode) {
        unawaited(
          _captureCurrentVideoFrame().then((_) {
            if (mounted) _saveWatchProgress();
          }),
        );
      }
    } else if (state == AppLifecycleState.paused) {
      _saveWatchProgress();
      _bgPauseTimer?.cancel();
      _bgPauseTimer = Timer(const Duration(milliseconds: 350), () {
        if (!mounted) return;
        if (!_isInPipMode &&
            !PipController.instance.isInPipMode &&
            _controller.isPlaying) {
          _pausedByBackground = true;
          _controller.pause();
        }
      });
    } else if (state == AppLifecycleState.resumed) {
      _bgPauseTimer?.cancel();
      _pipExitCheckTimer?.cancel();
      if (!_isInPipMode) {
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.immersiveSticky,
          overlays: [],
        );
      }
      // Keep the previous behaviour: resume if we auto-paused on background.
      if (_pausedByBackground) {
        _pausedByBackground = false;
        if (mounted && !_controller.isPlaying) _controller.play();
      }
    }
  }

  @override
  void dispose() {
    _bgPauseTimer?.cancel();
    _pipExitCheckTimer?.cancel();
    _progressSaveTimer?.cancel();
    _initialFrameCaptureTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    PipController.instance.onPipModeChanged = null;
    PipController.instance.onUserLeaveHint = null;
    PipController.instance.onPipAction = null;
    _controller.onPlayerPaused = null;
    _controller.removeListener(_onControllerUpdate);
    _controller.dispose();
    _restoreOrientations();
    super.dispose();
  }

  String? _resolveEpisodeTitleFromDetail(ContentDetail? detail) {
    if (detail == null || widget.episode == null) return null;
    final sNum = widget.season ?? 1;
    if (detail.tmdbSeasons != null) {
      for (final ts in detail.tmdbSeasons!) {
        if (ts.seasonNumber == sNum && ts.episodes != null) {
          for (final ep in ts.episodes!) {
            if (ep.episodeNumber == widget.episode &&
                ep.name != null &&
                ep.name!.trim().isNotEmpty) {
              return ep.name!.trim();
            }
          }
        }
      }
    }
    if (detail.episodesData != null) {
      for (final ep in detail.episodesData!) {
        if (ep.episodeNumber == widget.episode &&
            ep.title != null &&
            ep.title!.trim().isNotEmpty) {
          return ep.title!.trim();
        }
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final screenAspect = screenSize.height > 0
        ? screenSize.width / screenSize.height
        : 16.0 / 9.0;

    final hasPassedLogo =
        _resolvedLogoUrl != null && _resolvedLogoUrl!.isNotEmpty;
    final hasPassedDesc =
        widget.description != null && widget.description!.trim().isNotEmpty;
    final hasPassedGenres =
        widget.genres != null && widget.genres!.isNotEmpty;
    final needsDetailFallback = !widget.isOffline ||
        !hasPassedLogo ||
        !hasPassedDesc ||
        !hasPassedGenres;

    ContentDetail? detail;
    if (widget.tmdbId > 0 && needsDetailFallback) {
      final normType =
          (widget.mediaType == 'tv' || widget.mediaType == 'series')
              ? 'tv'
              : 'movie';
      detail = ref
          .watch(
            detailProvider(
              DetailParams(tmdbId: widget.tmdbId, mediaType: normType),
            ),
          )
          .valueOrNull;
    }

    final effectiveLogo = hasPassedLogo
        ? _resolvedLogoUrl
        : detail?.displayLogoUrl;
    final effectiveYear = widget.year ?? detail?.releaseYear;
    final effectiveRating =
        (detail != null && detail.voteAverage > 0) ? detail.voteAverage : null;
    final effectiveGenres = hasPassedGenres
        ? widget.genres!
        : (detail?.genres ?? const <String>[]);
    final effectiveDescription = hasPassedDesc
        ? widget.description
        : (detail?.overview ?? detail?.description);
    final effectiveEpisodeTitle =
        (widget.episodeTitle != null && widget.episodeTitle!.trim().isNotEmpty)
            ? widget.episodeTitle!.trim()
            : _resolveEpisodeTitleFromDetail(detail);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_controller.isLocked) {
          return;
        }
        if (_controller.isModalOpen) {
          _controller.setModalOpen(false);
          return;
        }
        _handleBack();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) {
            final bp = _controller.betterPlayerController;
            if (bp != null) {
              final targetAspect = _controller.resizeMode == VideoResizeMode.fit
                  ? null
                  : screenAspect;
              if (bp.getAspectRatio() != targetAspect) {
                bp.setOverriddenAspectRatio(targetAspect);
              }
            }

            final reduceMotion = MediaQuery.disableAnimationsOf(context);
            final isReady = _hasStartedPlaying &&
                bp != null &&
                _controller.state != PlaybackState.extracting &&
                _controller.state != PlaybackState.idle;

            if (!isReady && _loadingOverlayDismissed) {
              _loadingOverlayDismissed = false;
            }
            if (isReady && reduceMotion && !_loadingOverlayDismissed) {
              _loadingOverlayDismissed = true;
            }

            final revealDuration = reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 460);
            final targetVideoScale = !isReady && !reduceMotion
                ? 1.028
                : (_controller.resizeMode == VideoResizeMode.fill
                    ? 1.02
                    : 1.0);

            return Stack(
              fit: StackFit.expand,
              children: [
                // 1. Native ExoPlayer Video Surface ONLY (RepaintBoundary for live frame capture)
                if (bp != null)
                  Positioned.fill(
                    child: RepaintBoundary(
                      key: _videoSurfaceBoundaryKey,
                      child: ColoredBox(
                        color: Colors.black,
                        child: Center(
                          child: AnimatedOpacity(
                            opacity: isReady ? 1.0 : 0.0,
                            duration: revealDuration,
                            curve: AppMotion.easeOut,
                            child: AnimatedScale(
                              scale: targetVideoScale,
                              duration: revealDuration,
                              curve: AppMotion.springOut,
                              child: BetterPlayer(
                                controller: bp,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                // 2. Gesture Controls + Pro Vidstack Player Overlay
                if (isReady && !_isInPipMode)
                  Positioned.fill(
                    child: TweenAnimationBuilder<double>(
                      tween: Tween<double>(
                        begin: reduceMotion ? 1.0 : 0.0,
                        end: 1.0,
                      ),
                      duration: reduceMotion
                          ? Duration.zero
                          : const Duration(milliseconds: 360),
                      curve: AppMotion.springOut,
                      builder: (context, t, child) => Opacity(
                        opacity: t,
                        child: Transform.translate(
                          offset: Offset(0, (1.0 - t) * 10.0),
                          child: child,
                        ),
                      ),
                      child: RepaintBoundary(
                        child: PlayerGestures(
                          controller: _controller,
                          child: VidstackPlayerOverlay(
                            controller: _controller,
                            onBack: _handleBack,
                            onPipTap: _handlePip,
                          ),
                        ),
                      ),
                    ),
                  ),

                // 3. Paused Inactivity Ambient Movie Info Overlay (~3.3s idle while paused)
                if (isReady && !_isInPipMode)
                  Positioned.fill(
                    child: AmbientPauseOverlay(
                      controller: _controller,
                      visible: _controller.isAmbientPauseVisible,
                      title: _cleanTitle,
                      logoUrl: effectiveLogo,
                      episodeTitle: effectiveEpisodeTitle,
                      year: effectiveYear,
                      rating: effectiveRating,
                      genres: effectiveGenres,
                      description: effectiveDescription,
                      onBack: _handleBack,
                    ),
                  ),

                // 4. Subtitle Layer
                if (isReady &&
                    !_isInPipMode &&
                    !_controller.isAmbientPauseVisible)
                  _buildSubtitleOverlay(context),

                // 5. Cinematic Landscape Loading / Pre-play Error Screen (cross-dissolves out smoothly)
                if ((!isReady || !_loadingOverlayDismissed) && !_isInPipMode)
                  Positioned.fill(
                    child: IgnorePointer(
                      ignoring: isReady,
                      child: AnimatedOpacity(
                        opacity: isReady ? 0.0 : 1.0,
                        duration: revealDuration,
                        curve: AppMotion.easeOut,
                        onEnd: () {
                          if (isReady && mounted && !_loadingOverlayDismissed) {
                            setState(() => _loadingOverlayDismissed = true);
                          }
                        },
                        child: AnimatedScale(
                          scale: (isReady && !reduceMotion) ? 1.04 : 1.0,
                          duration: revealDuration,
                          curve: AppMotion.easeOut,
                          child: _buildCinematicLoadingScreen(
                            logoUrl: effectiveLogo,
                            year: effectiveYear,
                            description: effectiveDescription,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  // ─── Cinematic Landscape Loading Screen ──────────────────────────────────

  Widget _buildCinematicLoadingScreen({
    String? logoUrl,
    int? year,
    String? description,
  }) {
    final backdrop = widget.backdropUrl ?? widget.posterUrl;
    final statusDetail = _controller.statusDetailMessage;
    final statusText = statusDetail ??
        (_controller.state == PlaybackState.extracting
            ? 'Preparing ${_controller.selectedResolution} stream…'
            : 'Connecting to ${_controller.selectedResolution} video…');

    return Container(
      color: Colors.black,
      child: Stack(
          fit: StackFit.expand,
          children: [
            // 1. Fullscreen Backdrop (local cached file or network URL)
            if (backdrop != null && backdrop.isNotEmpty)
              Positioned.fill(
                child: Opacity(
                  opacity: 0.38,
                  child: (backdrop.startsWith('http://') ||
                          backdrop.startsWith('https://'))
                      ? CachedNetworkImage(
                          imageUrl: backdrop,
                          memCacheWidth: 960,
                          fit: BoxFit.cover,
                          errorWidget: (_, __, ___) => const SizedBox.expand(),
                        )
                      : (File(backdrop).existsSync()
                          ? Image.file(
                              File(backdrop),
                              cacheWidth: 960,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) =>
                                  const SizedBox.expand(),
                            )
                          : const SizedBox.expand()),
                ),
              ),

            // 2. Cinematic Gradient Scrim
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.35),
                      Colors.black.withValues(alpha: 0.70),
                      Colors.black.withValues(alpha: 0.95),
                    ],
                    stops: const [0.0, 0.5, 1.0],
                  ),
                ),
              ),
            ),

            // 3. Back Button (Top Left)
            Positioned(
              top: 14,
              left: 18,
              child: SafeArea(
                child: Material(
                  color: const Color(0xB30D0E15),
                  shape: CircleBorder(
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.16),
                      width: 1,
                    ),
                  ),
                  child: InkWell(
                    onTap: _handleBack,
                    customBorder: const CircleBorder(),
                    child: const SizedBox(
                      width: 42,
                      height: 42,
                      child: Icon(
                        Icons.arrow_back_ios_new_rounded,
                        color: Colors.white,
                        size: 18,
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // 4. Content Area (Logo, Metadata Pills, Description, Status Capsule)
            Positioned(
              left: 36,
              right: 36,
              bottom: 30,
              child: SafeArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (logoUrl != null && logoUrl.isNotEmpty)
                      ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxHeight: 68,
                          maxWidth: 280,
                        ),
                        child: (logoUrl.startsWith('http://') ||
                                logoUrl.startsWith('https://'))
                            ? CachedNetworkImage(
                                imageUrl: logoUrl,
                                memCacheWidth: 560,
                                fit: BoxFit.contain,
                                alignment: Alignment.centerLeft,
                                errorWidget: (_, __, ___) =>
                                    _buildTitleFallback(),
                              )
                            : (File(logoUrl).existsSync()
                                ? Image.file(
                                    File(logoUrl),
                                    cacheWidth: 560,
                                    fit: BoxFit.contain,
                                    alignment: Alignment.centerLeft,
                                    errorBuilder: (_, __, ___) =>
                                        _buildTitleFallback(),
                                  )
                                : _buildTitleFallback()),
                      )
                    else
                      _buildTitleFallback(),

                    // Metadata Pills Row (Episode / Year)
                    if (((widget.mediaType == 'tv' ||
                                widget.mediaType == 'series') &&
                            widget.episode != null) ||
                        year != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if ((widget.mediaType == 'tv' ||
                                    widget.mediaType == 'series') &&
                                widget.episode != null)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 3.5,
                                ),
                                decoration: BoxDecoration(
                                  color:
                                      AppColors.primary.withValues(alpha: 0.22),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: AppColors.primaryOnGlass
                                        .withValues(alpha: 0.45),
                                  ),
                                ),
                                child: Text(
                                  'S${(widget.season ?? 1).toString().padLeft(2, '0')} · E${widget.episode!.toString().padLeft(2, '0')}',
                                  style: GoogleFonts.inter(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.3,
                                    fontFeatures: AppTheme.tabularNums,
                                  ),
                                ),
                              ),
                            if (year != null)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 3.5,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.14),
                                  ),
                                ),
                                child: Text(
                                  '$year',
                                  style: GoogleFonts.inter(
                                    color: Colors.white.withValues(alpha: 0.85),
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    fontFeatures: AppTheme.tabularNums,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),

                    // Description
                    if (description != null && description.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: MediaQuery.sizeOf(context).width * 0.62,
                          ),
                          child: Text(
                            description,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.inter(
                              color: Colors.white.withValues(alpha: 0.72),
                              fontSize: 13,
                              height: 1.45,
                            ),
                          ),
                        ),
                      ),

                    // Status Capsule or Retryable Error Card
                    Padding(
                      padding: const EdgeInsets.only(top: 18),
                      child: _controller.errorMessage != null
                          ? Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xE616141C),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color:
                                      AppColors.error.withValues(alpha: 0.35),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.error_outline_rounded,
                                    color: AppColors.error,
                                    size: 20,
                                  ),
                                  const SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      _controller.errorMessage!,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: GoogleFonts.inter(
                                        color: AppColors.textPrimary,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  ElevatedButton.icon(
                                    onPressed: _controller.retry,
                                    icon: const Icon(
                                      Icons.refresh_rounded,
                                      size: 15,
                                    ),
                                    label: const Text('Retry'),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: AppColors.primary,
                                      foregroundColor: Colors.white,
                                      elevation: 0,
                                      minimumSize: const Size(0, 36),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 8,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(999),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xCC12141E),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.14),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const SizedBox(
                                    width: 15,
                                    height: 15,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.0,
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        AppColors.primary,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Flexible(
                                    child: AnimatedSwitcher(
                                      duration: AppMotion.normal,
                                      switchInCurve: AppMotion.easeOut,
                                      switchOutCurve: AppMotion.easeIn,
                                      child: Text(
                                        statusText,
                                        key: ValueKey(statusText),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: GoogleFonts.inter(
                                          color: Colors.white
                                              .withValues(alpha: 0.92),
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                          letterSpacing: -0.1,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
  }

  Widget _buildTitleFallback() {
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.of(context).size.width * 0.70,
      ),
      child: Text(
        _cleanTitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: GoogleFonts.plusJakartaSans(
          color: Colors.white,
          fontSize: 24,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.5,
        ),
      ),
    );
  }

  // ─── Actions ────────────────────────────────────────────────────────────

  Future<void> _handleBack() async {
    if (_isExiting) return;
    _isExiting = true;

    if (_hasStartedPlaying) {
      // Capture live video frame BEFORE pausing/disposing so Continue Watching
      // always displays the exact live frame without stalling navigation (<160ms cap).
      try {
        await _captureCurrentVideoFrame().timeout(
          const Duration(milliseconds: 160),
          onTimeout: () => null,
        );
      } catch (_) {}
      _saveWatchProgress();
    }

    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _handlePip() async {
    try {
      await PipController.instance.enterPipMode(
        isPlaying: _controller.isPlaying,
      );
    } catch (e) {
      debugPrint('[VideoPlayer] PiP error: $e');
    }
  }

  Widget _buildSubtitleOverlay(BuildContext context) {
    if (!_controller.isSubtitleActive) {
      return const SizedBox.shrink();
    }

    final safeBottom = MediaQuery.of(context).padding.bottom;
    final bottomPadding = _controller.controlsVisible
        ? safeBottom + 82.0
        : safeBottom + 20.0;

    return ValueListenableBuilder<List<String>>(
      valueListenable: _controller.subtitleCuesNotifier,
      builder: (context, cues, _) {
        if (cues.isEmpty) return const SizedBox.shrink();

        final cleanCues = <String>[];
        for (final rawCue in cues) {
          final clean = rawCue.replaceAll(RegExp(r'<[^>]*>'), '').trim();
          if (clean.isNotEmpty) {
            cleanCues.add(clean);
          }
        }
        if (cleanCues.isEmpty) return const SizedBox.shrink();

        return AnimatedPositioned(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          left: 24,
          right: 24,
          bottom: bottomPadding,
          child: RepaintBoundary(
            child: IgnorePointer(
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xB80B0C12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.08),
                      width: 0.8,
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: cleanCues.map((cleanCue) {
                      return Text(
                        cleanCue,
                        textAlign: TextAlign.center,
                        style: _subtitleTextStyle,
                      );
                    }).toList(),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
