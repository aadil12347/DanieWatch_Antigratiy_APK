import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../../core/utils/responsive.dart';
import '../../../domain/models/content_detail.dart';
import '../../providers/detail_provider.dart';
import '../../widgets/liquid_tap_effect.dart';
import 'details_styles.dart';

/// Full-screen edge-to-edge Hero Backdrop + Lazy Trailer WebView.
/// Delays Chromium WebView creation until route transition settles and
/// automatically pauses offscreen playback when scrolled out of view.
class DetailsHeroBackdrop extends StatefulWidget {
  final ContentDetail content;
  final ValueListenable<bool>? isOffscreenListenable;

  const DetailsHeroBackdrop({
    super.key,
    required this.content,
    this.isOffscreenListenable,
  });

  @override
  State<DetailsHeroBackdrop> createState() => DetailsHeroBackdropState();
}

class DetailsHeroBackdropState extends State<DetailsHeroBackdrop> {
  InAppWebViewController? _webViewController;
  bool _isMuted = true;
  bool _hasTrailer = false;
  bool _trailerReady = false;
  bool _isPageLoaded = false;
  bool _shouldLoadTrailer = false;
  bool _pausedForOffscreen = false;
  Timer? _trailerInitTimer;
  String? _videoId;

  @override
  void initState() {
    super.initState();
    _extractVideoId(notify: false);
    widget.isOffscreenListenable?.addListener(_handleOffscreenChanged);

    // Lazy post-transition initialization: ONLY allocate Chromium InAppWebView
    // if a valid trailer video ID exists, and wait 950ms so route entrance +
    // initial hero/episode render hit locked 60/120 FPS on low-end devices.
    if (_hasTrailer) {
      _trailerInitTimer = Timer(const Duration(milliseconds: 950), () {
        if (!mounted) return;
        final offscreen = widget.isOffscreenListenable?.value ?? false;
        if (!offscreen) {
          setState(() => _shouldLoadTrailer = true);
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant DetailsHeroBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isOffscreenListenable != widget.isOffscreenListenable) {
      oldWidget.isOffscreenListenable?.removeListener(_handleOffscreenChanged);
      widget.isOffscreenListenable?.addListener(_handleOffscreenChanged);
    }
    if (oldWidget.content.trailerUrl != widget.content.trailerUrl) {
      final prevId = _videoId;
      _extractVideoId(notify: true);
      if (_hasTrailer && !_shouldLoadTrailer) {
        _trailerInitTimer?.cancel();
        _trailerInitTimer = Timer(const Duration(milliseconds: 950), () {
          if (mounted) setState(() => _shouldLoadTrailer = true);
        });
      } else if (_videoId != prevId &&
          _videoId != null &&
          _webViewController != null) {
        _webViewController!.loadUrl(
          urlRequest: URLRequest(
            url: WebUri('https://m.youtube.com/watch?v=$_videoId'),
          ),
        );
      }
    }
  }

  void _handleOffscreenChanged() {
    final isOffscreen = widget.isOffscreenListenable?.value ?? false;
    if (isOffscreen) {
      if (!_pausedForOffscreen && _webViewController != null) {
        _pausedForOffscreen = true;
        _setWebViewPlayback(playing: false);
      }
    } else {
      if (!_shouldLoadTrailer && _hasTrailer && mounted) {
        setState(() => _shouldLoadTrailer = true);
      } else if (_pausedForOffscreen && _webViewController != null) {
        _pausedForOffscreen = false;
        _setWebViewPlayback(playing: true);
      }
    }
  }

  void _setWebViewPlayback({required bool playing}) {
    final ctrl = _webViewController;
    if (ctrl == null) return;
    try {
      if (playing) {
        ctrl.evaluateJavascript(source: '''
          (function() {
            var videos = document.querySelectorAll('video');
            videos.forEach(function(v) { v.play().catch(function(){}); });
            var player = document.getElementById('movie_player');
            if (player && typeof player.playVideo === 'function') {
              player.playVideo();
            }
          })();
        ''');
      } else {
        ctrl.evaluateJavascript(source: '''
          (function() {
            var videos = document.querySelectorAll('video');
            videos.forEach(function(v) { v.pause(); });
            var player = document.getElementById('movie_player');
            if (player && typeof player.pauseVideo === 'function') {
              player.pauseVideo();
            }
          })();
        ''');
      }
    } catch (_) {}
  }

  /// Pause and mute the trailer WebView before opening the full-screen video player.
  void pauseTrailer() {
    if (_webViewController == null) return;
    try {
      if (!_isMuted && mounted) {
        setState(() => _isMuted = true);
      }
      _webViewController!.evaluateJavascript(source: '''
        (function() {
          var videos = document.querySelectorAll('video');
          videos.forEach(function(v) {
            v.muted = true;
            v.volume = 0;
            v.pause();
          });
          var player = document.getElementById('movie_player');
          if (player && typeof player.pauseVideo === 'function') {
            player.pauseVideo();
          }
        })();
      ''');
    } catch (_) {}
  }

  /// Unmutes (or activates) trailer if loaded, returning true if handled inline.
  bool unmuteOrActivateTrailer() {
    if (!_hasTrailer) return false;
    if (_webViewController != null && _trailerReady) {
      if (_isMuted) _toggleMute();
      return true;
    }
    return false;
  }

  @override
  void dispose() {
    widget.isOffscreenListenable?.removeListener(_handleOffscreenChanged);
    _trailerInitTimer?.cancel();
    try {
      _webViewController?.stopLoading();
      _webViewController?.loadUrl(
        urlRequest: URLRequest(url: WebUri('about:blank')),
      );
      _webViewController = null;
    } catch (_) {}
    super.dispose();
  }

  void _extractVideoId({bool notify = true}) {
    final url = widget.content.trailerUrl;
    String? id;
    if (url != null && url.isNotEmpty) {
      final uri = Uri.tryParse(url);
      if (uri != null) {
        if (uri.host.contains('youtu.be')) {
          id = uri.pathSegments.isNotEmpty ? uri.pathSegments.first : null;
        } else if (uri.queryParameters.containsKey('v')) {
          id = uri.queryParameters['v'];
        } else if (uri.pathSegments.contains('embed') &&
            uri.pathSegments.length > 1) {
          id = uri.pathSegments[uri.pathSegments.indexOf('embed') + 1];
        }
      }
      if (id == null || id.isEmpty) {
        final regex =
            RegExp(r'(?:v=|\/embed\/|youtu\.be\/)([a-zA-Z0-9_-]{11})');
        final match = regex.firstMatch(url);
        id = match?.group(1);
      }
    }
    void apply() {
      _videoId = id;
      _hasTrailer = id != null && id.isNotEmpty;
      _trailerReady = false;
    }

    if (notify && mounted) {
      setState(apply);
    } else {
      apply();
    }
  }

  static const String _ytPureCss = r'''
    (function() {
      var style = document.getElementById('daniewatch-styles');
      if (!style) {
        style = document.createElement('style');
        style.id = 'daniewatch-styles';
        document.head.appendChild(style);
      }
      style.textContent = `
        ytm-mobile-topbar-renderer,
        ytm-pivot-bar-renderer,
        .player-controls-top,
        .player-controls-bottom,
        ytm-item-section-renderer,
        ytm-comments-entry-point-header-renderer,
        ytm-engagement-panel-section-list-renderer,
        ytm-related-chip-cloud-renderer,
        ytm-compact-video-renderer,
        ytm-compact-autoplay-renderer,
        .slim-video-information-renderer,
        .slim-owner-renderer,
        .menu-renderer,
        ytm-section-list-renderer,
        .single-column-watch-next-results,
        #secondary, #below, #related, #comments, #chat,
        .ytp-chrome-top, .ytp-chrome-bottom,
        .ytp-gradient-top, .ytp-gradient-bottom,
        .ytp-pause-overlay, .ytp-watermark,
        .ytp-show-cards-title, .ytp-ce-element,
        .ytp-endscreen-content, .branding-img-container,
        ytm-watch-metadata-app-promo-renderer,
        .player-controls-middle, #player-control-overlay,
        .ytp-overflow-menu-button, .ytp-settings-button,
        .related-chips-slot-wrapper, .watch-below-the-player,
        ytm-single-column-watch-next-results-renderer > *:not(.player-container) {
          display: none !important;
          visibility: hidden !important;
          height: 0 !important;
          overflow: hidden !important;
        }
        html, body {
          margin: 0 !important; padding: 0 !important;
          overflow: hidden !important; background: #000000 !important;
        }
        .player-container, #player, #movie_player,
        .html5-video-container {
          position: fixed !important;
          top: 0 !important; left: 0 !important;
          width: 100vw !important; height: 100vh !important;
          max-height: 100vh !important; min-height: 100vh !important;
          z-index: 99999 !important; object-fit: cover !important;
          background: #000000 !important;
        }
        video {
          position: fixed !important;
          top: 50% !important; left: 50% !important;
          min-width: 100vw !important; min-height: 100vh !important;
          width: auto !important; height: auto !important;
          z-index: 99999 !important; object-fit: cover !important;
          transform: translate(-50%, -50%) scale(1.5) !important;
          background: #000000 !important;
        }
        ytm-app, ytm-watch { overflow: hidden !important; }
      `;
    })();
  ''';

  static const String _ytInitialPlaybackJs = r'''
    (function() {
      function tryAutoplay() {
        var video = document.querySelector('video');
        if (video) {
          video.muted = true;
          video.volume = 0;
          video.loop = true;
          video.setAttribute('playsinline', '');
          video.play().catch(function(){});
          if (window.flutter_inappwebview) {
            window.flutter_inappwebview.callHandler('onTrailerReady');
          }
          return true;
        }
        return false;
      }

      if (!tryAutoplay()) {
        var attempts = 0;
        var initInterval = setInterval(function() {
          attempts++;
          if (tryAutoplay() || attempts > 24) clearInterval(initInterval);
        }, 500);
      }
    })();
  ''';

  void _toggleMute() {
    if (_webViewController == null || !_hasTrailer) return;
    setState(() => _isMuted = !_isMuted);

    _webViewController!.evaluateJavascript(source: '''
      (function() {
        var videos = document.querySelectorAll('video');
        videos.forEach(function(v) {
          v.muted = $_isMuted;
          v.volume = ${_isMuted ? 0 : 1};
          if (!$_isMuted) v.play().catch(function(){});
        });
        var player = document.getElementById('movie_player');
        if (player) {
          if ($_isMuted) {
            if (typeof player.mute === 'function') player.mute();
            if (typeof player.setVolume === 'function') player.setVolume(0);
          } else {
            if (typeof player.unMute === 'function') player.unMute();
            if (typeof player.setVolume === 'function') player.setVolume(100);
          }
        }
      })();
    ''');
    HapticFeedback.selectionClick();
  }

  String? _resolveHeroImageUrl() {
    final backdrop = widget.content.backdropUrl;
    if (backdrop != null && backdrop.isNotEmpty) {
      return backdrop.startsWith('/')
          ? 'https://image.tmdb.org/t/p/w1280$backdrop'
          : backdrop;
    }
    final poster = widget.content.posterUrl;
    if (poster != null && poster.isNotEmpty) {
      return poster.startsWith('/')
          ? 'https://image.tmdb.org/t/p/w780$poster'
          : poster;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final heroHeight = Responsive(context).h(440).clamp(340.0, 520.0);
    final heroImageUrl = _resolveHeroImageUrl();

    return SizedBox(
      height: heroHeight,
      width: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Crisp Backdrop / Poster base layer (aspect-ratio preserved via memCacheWidth)
          if (heroImageUrl != null)
            CachedNetworkImage(
              imageUrl: heroImageUrl,
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              memCacheWidth: 960,
              maxWidthDiskCache: 1280,
              fadeInDuration: const Duration(milliseconds: 220),
              placeholder: (_, __) => const ColoredBox(color: AppColors.surface),
              errorWidget: (_, __, ___) => _buildFallbackBackdrop(),
            )
          else
            _buildFallbackBackdrop(),

          // 2. Lazy post-transition Trailer WebView layer
          if (_hasTrailer && _videoId != null && _shouldLoadTrailer)
            Positioned.fill(
              child: AbsorbPointer(
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 550),
                  opacity: _trailerReady ? 1.0 : 0.0,
                  child: ClipRect(
                    child: InAppWebView(
                      initialUrlRequest: URLRequest(
                        url: WebUri('https://m.youtube.com/watch?v=$_videoId'),
                      ),
                      initialSettings: InAppWebViewSettings(
                        mediaPlaybackRequiresUserGesture: false,
                        allowsInlineMediaPlayback: true,
                        transparentBackground: true,
                        javaScriptEnabled: true,
                        useHybridComposition: false,
                        cacheEnabled: true,
                        disableVerticalScroll: true,
                        disableHorizontalScroll: true,
                        supportZoom: false,
                        builtInZoomControls: false,
                        displayZoomControls: false,
                        verticalScrollBarEnabled: false,
                        horizontalScrollBarEnabled: false,
                        userAgent:
                            'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
                      ),
                      onWebViewCreated: (controller) {
                        _webViewController = controller;
                        controller.addJavaScriptHandler(
                          handlerName: 'onTrailerReady',
                          callback: (_) {
                            Future<void>.delayed(
                              const Duration(milliseconds: 700),
                              () {
                                if (mounted) {
                                  setState(() => _trailerReady = true);
                                }
                              },
                            );
                          },
                        );
                      },
                      onLoadStop: (controller, _) async {
                        if (mounted) {
                          setState(() => _isPageLoaded = true);
                        }
                        await controller.evaluateJavascript(source: _ytPureCss);
                        await controller.evaluateJavascript(
                          source: _ytInitialPlaybackJs,
                        );
                        Future<void>.delayed(
                          const Duration(milliseconds: 1800),
                          () {
                            if (mounted) {
                              controller.evaluateJavascript(source: _ytPureCss);
                            }
                          },
                        );
                      },
                      shouldOverrideUrlLoading: (_, navigationAction) async {
                        final navUrl =
                            navigationAction.request.url?.toString() ?? '';
                        if (navUrl.contains('youtube.com') ||
                            navUrl.contains('consent.google') ||
                            navUrl.contains('accounts.google')) {
                          return NavigationActionPolicy.ALLOW;
                        }
                        return NavigationActionPolicy.CANCEL;
                      },
                    ),
                  ),
                ),
              ),
            ),

          // 3. Multi-stop Dark-Cinema Vignette into AppColors.background (#0B0B0E)
          const Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0x88000000),
                      Color(0x24000000),
                      Color(0x00000000),
                      Color(0x520B0B0E),
                      Color(0xB80B0B0E),
                      Color(0xF00B0B0E),
                      AppColors.background,
                    ],
                    stops: [0.0, 0.14, 0.36, 0.62, 0.78, 0.91, 1.0],
                  ),
                ),
              ),
            ),
          ),

          // 4. Subtle left-bottom cinema depth scrim for crisp logo/title contrast
          const Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment(0.0, -0.25),
                    radius: 1.05,
                    colors: [
                      Color(0x00000000),
                      Color(0x400B0B0E),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // 5. Top-Right Mute/Unmute Toggle (aligned with CustomAppBar Back Button)
          if (_hasTrailer && _trailerReady && _isPageLoaded)
            Positioned(
              top: MediaQuery.paddingOf(context).top + 8,
              right: 12,
              child: Semantics(
                button: true,
                label: _isMuted ? 'Unmute trailer' : 'Mute trailer',
                child: LiquidTapEffect(
                  onTap: _toggleMute,
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: const Color(0x990B0B0E),
                      shape: BoxShape.circle,
                      border: Border.all(color: AppColors.rimMedium),
                    ),
                    child: Icon(
                      _isMuted
                          ? Icons.volume_off_rounded
                          : Icons.volume_up_rounded,
                      color: Colors.white,
                      size: 19,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildFallbackBackdrop() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF1C1822),
            Color(0xFF121218),
            AppColors.background,
          ],
        ),
      ),
      child: Center(
        child: Icon(
          Icons.movie_creation_outlined,
          color: AppColors.textMuted.withValues(alpha: 0.25),
          size: 72,
        ),
      ),
    );
  }
}

/// Title / Logo, Rating Pill, IMDb Badge, Year, Runtime/Seasons,
/// Quality/Audio Badges, and Genre Chips.
class DetailsHeaderMetadata extends StatelessWidget {
  final ContentDetail content;
  final ContentTechSpecs techSpecs;

  const DetailsHeaderMetadata({
    super.key,
    required this.content,
    required this.techSpecs,
  });

  @override
  Widget build(BuildContext context) {
    final r = Responsive(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Eyebrow Pill (Series / Movie + Optional New Episode indicator)
        _buildEyebrowRow(),
        const SizedBox(height: 10),

        // Movie / Series Logo or Crisp Display Title
        if (content.hasLogo && content.displayLogoUrl != null)
          _buildLogoWithFallback(r, content.displayLogoUrl!)
        else
          Text(
            content.cleanTitle,
            style: DetailsStyles.displayTitle,
          ),
        const SizedBox(height: 14),

        // Primary Metadata & Tech Badges Row
        _buildMetadataBadgesWrap(),

        // Genre Chips
        if (content.genres != null && content.genres!.isNotEmpty) ...[
          const SizedBox(height: 12),
          _buildGenreChips(content.genres!),
        ],
      ],
    );
  }

  Widget _buildEyebrowRow() {
    final typeText = content.isTv ? 'SERIES' : 'FILM';
    final newEp = techSpecs.newEpisodeBadge;

    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: AppColors.glassTintRed,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: AppColors.glassBorderRed, width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 5,
                height: 5,
                decoration: const BoxDecoration(
                  color: AppColors.primary,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 5),
              Text(typeText, style: DetailsStyles.eyebrowBadge),
            ],
          ),
        ),
        if (newEp != null && newEp.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: AppColors.surfaceElevated,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.rimMedium, width: 1),
            ),
            child: Text(
              newEp,
              style: DetailsStyles.techBadgeAccent.copyWith(fontSize: 10.5),
            ),
          ),
      ],
    );
  }

  Widget _buildLogoWithFallback(Responsive r, String logoUrl) {
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: r.w(240).clamp(170.0, 300.0),
        maxHeight: r.h(78).clamp(56.0, 92.0),
      ),
      child: CachedNetworkImage(
        imageUrl: logoUrl,
        fit: BoxFit.contain,
        alignment: Alignment.bottomLeft,
        memCacheWidth: 600,
        fadeInDuration: const Duration(milliseconds: 180),
        placeholder: (_, __) => Align(
          alignment: Alignment.bottomLeft,
          child: Text(
            content.cleanTitle,
            style: DetailsStyles.displayTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        errorWidget: (_, __, ___) => Text(
          content.cleanTitle,
          style: DetailsStyles.displayTitle,
        ),
      ),
    );
  }

  Widget _buildMetadataBadgesWrap() {
    final pills = <Widget>[];

    // 1. TMDB Rating Pill
    if (content.voteAverage > 0) {
      pills.add(
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 4),
          decoration: BoxDecoration(
            color: AppColors.ratingMid.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: AppColors.ratingMid.withValues(alpha: 0.34),
              width: 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.star_rounded,
                size: 14,
                color: AppColors.ratingMid,
              ),
              const SizedBox(width: 3.5),
              Text(
                content.voteAverage.toStringAsFixed(1),
                style: DetailsStyles.ratingText,
              ),
            ],
          ),
        ),
      );
    }

    // 2. IMDb External Link Pill
    final imdbId = content.imdbId;
    if (imdbId != null && imdbId.isNotEmpty) {
      pills.add(
        DetailPressable(
          scaleDown: 0.94,
          onTap: () async {
            final uri = Uri.parse('https://www.imdb.com/title/$imdbId');
            if (await canLaunchUrl(uri)) {
              await launchUrl(uri, mode: LaunchMode.externalApplication);
            }
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0x1FF5C518),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: const Color(0x4DF5C518),
                width: 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'IMDb',
                  style: DetailsStyles.techBadgePrimary.copyWith(
                    color: const Color(0xFFF5C518),
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(width: 3),
                const Icon(
                  Icons.arrow_outward_rounded,
                  size: 11.5,
                  color: Color(0xFFF5C518),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // 3. Release Year
    if (content.releaseYear != null && content.releaseYear! > 0) {
      pills.add(_buildPlainMetaItem('${content.releaseYear}'));
    }

    // 4. Runtime (Movie) or Seasons Count (Series)
    if (content.isMovie && content.runtime != null && content.runtime! > 0) {
      pills.add(
        _buildPlainMetaItem(DetailsStyles.formatRuntime(content.runtime!)),
      );
    } else if (content.isTv) {
      final sCount = content.numberOfSeasons ?? content.seasonNumbers.length;
      if (sCount > 0) {
        pills.add(
          _buildPlainMetaItem('$sCount Season${sCount > 1 ? 's' : ''}'),
        );
      }
    }

    // 5. Quality Badge (e.g. 4K UHD, 1080p, 720p HD)
    if (techSpecs.qualityBadge != null && techSpecs.qualityBadge!.isNotEmpty) {
      pills.add(
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 3.5),
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: AppColors.rimMedium, width: 1),
          ),
          child: Text(
            techSpecs.qualityBadge!,
            style: DetailsStyles.techBadgePrimary,
          ),
        ),
      );
    }

    // 6. Audio Badge (e.g. Dual Audio, Multi Audio, Hindi)
    if (techSpecs.audioBadge != null && techSpecs.audioBadge!.isNotEmpty) {
      pills.add(
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: AppColors.rimSubtle, width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.graphic_eq_rounded,
                size: 12,
                color: AppColors.secondary,
              ),
              const SizedBox(width: 4),
              Text(
                techSpecs.audioBadge!,
                style: DetailsStyles.techBadgeAccent,
              ),
            ],
          ),
        ),
      );
    }

    // 7. Codec / Source Badge (e.g. BluRay, IMAX, HEVC, WEB-DL)
    if (techSpecs.sourceBadge != null && techSpecs.sourceBadge!.isNotEmpty) {
      pills.add(
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: AppColors.rimSubtle, width: 1),
          ),
          child: Text(
            techSpecs.sourceBadge!,
            style: DetailsStyles.techBadgeAccent.copyWith(
              color: AppColors.textSecondary,
              fontSize: 10.5,
            ),
          ),
        ),
      );
    }

    return Wrap(
      spacing: 7,
      runSpacing: 7,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: pills,
    );
  }

  Widget _buildPlainMetaItem(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: AppColors.rimSubtle, width: 1),
      ),
      child: Text(text, style: DetailsStyles.metaText),
    );
  }

  Widget _buildGenreChips(List<String> genres) {
    return Wrap(
      spacing: 7,
      runSpacing: 6,
      children: genres
          .where((g) => g.trim().isNotEmpty)
          .take(5)
          .map(
            (genre) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: AppColors.rimSubtle, width: 1),
              ),
              child: Text(genre, style: DetailsStyles.genreChip),
            ),
          )
          .toList(),
    );
  }
}
