import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../../data/local/download_manager.dart';
import 'player_controller.dart';
import 'vidstack/vidstack_icons.dart';
import 'vidstack/vidstack_theme.dart';

/// Cinematic Ambient Movie/Series Info Overlay shown when playback is paused
/// and the user has not interacted for ~3.3 seconds.
///
/// Uses a single [AnimationController] with staggered [Interval] curves so
/// the vignette, top bar, title/logo, chips, synopsis, and resume CTA glide
/// in with layered cinema choreography and exit snappily on any interaction.
class AmbientPauseOverlay extends StatefulWidget {
  final PlayerController controller;
  final bool visible;
  final String title;
  final String? logoUrl;
  final String? episodeTitle;
  final int? year;
  final double? rating;
  final List<String> genres;
  final String? description;
  final VoidCallback onBack;

  const AmbientPauseOverlay({
    super.key,
    required this.controller,
    required this.visible,
    required this.title,
    this.logoUrl,
    this.episodeTitle,
    this.year,
    this.rating,
    this.genres = const [],
    this.description,
    required this.onBack,
  });

  @override
  State<AmbientPauseOverlay> createState() => _AmbientPauseOverlayState();
}

class _AmbientPauseOverlayState extends State<AmbientPauseOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animController;

  // Staggered cinema-grade intervals driven by the single controller
  late final Animation<double> _scrimOpacity;
  late final Animation<double> _topBarOpacity;
  late final Animation<Offset> _topBarSlide;
  late final Animation<double> _titleOpacity;
  late final Animation<Offset> _titleSlide;
  late final Animation<double> _titleScale;
  late final Animation<double> _metaOpacity;
  late final Animation<Offset> _metaSlide;
  late final Animation<double> _descOpacity;
  late final Animation<Offset> _descSlide;
  late final Animation<double> _footerOpacity;
  late final Animation<Offset> _footerSlide;
  late final Animation<double> _resumeCtaScale;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
      reverseDuration: const Duration(milliseconds: 220),
      value: widget.visible ? 1.0 : 0.0,
    );

    const springOut = AppMotion.springOut;

    _scrimOpacity = CurvedAnimation(
      parent: _animController,
      curve: const Interval(0.0, 0.55, curve: Curves.easeOutCubic),
      reverseCurve: Curves.easeIn,
    );

    final topCurve = CurvedAnimation(
      parent: _animController,
      curve: const Interval(0.08, 0.58, curve: springOut),
      reverseCurve: Curves.easeIn,
    );
    _topBarOpacity = topCurve;
    _topBarSlide = Tween<Offset>(
      begin: const Offset(0, -0.18),
      end: Offset.zero,
    ).animate(topCurve);

    final titleCurve = CurvedAnimation(
      parent: _animController,
      curve: const Interval(0.14, 0.72, curve: springOut),
      reverseCurve: Curves.easeIn,
    );
    _titleOpacity = titleCurve;
    _titleSlide = Tween<Offset>(
      begin: const Offset(0, 0.22),
      end: Offset.zero,
    ).animate(titleCurve);
    _titleScale = Tween<double>(begin: 0.96, end: 1.0).animate(titleCurve);

    final metaCurve = CurvedAnimation(
      parent: _animController,
      curve: const Interval(0.24, 0.80, curve: springOut),
      reverseCurve: Curves.easeIn,
    );
    _metaOpacity = metaCurve;
    _metaSlide = Tween<Offset>(
      begin: const Offset(0, 0.26),
      end: Offset.zero,
    ).animate(metaCurve);

    final descCurve = CurvedAnimation(
      parent: _animController,
      curve: const Interval(0.32, 0.88, curve: springOut),
      reverseCurve: Curves.easeIn,
    );
    _descOpacity = descCurve;
    _descSlide = Tween<Offset>(
      begin: const Offset(0, 0.18),
      end: Offset.zero,
    ).animate(descCurve);

    final footerCurve = CurvedAnimation(
      parent: _animController,
      curve: const Interval(0.40, 1.0, curve: springOut),
      reverseCurve: Curves.easeIn,
    );
    _footerOpacity = footerCurve;
    _footerSlide = Tween<Offset>(
      begin: const Offset(0, 0.28),
      end: Offset.zero,
    ).animate(footerCurve);
    _resumeCtaScale = Tween<double>(begin: 0.93, end: 1.0).animate(footerCurve);
  }

  @override
  void didUpdateWidget(covariant AmbientPauseOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible) {
      final reduceMotion = MediaQuery.disableAnimationsOf(context);
      if (reduceMotion) {
        _animController.value = widget.visible ? 1.0 : 0.0;
      } else if (widget.visible) {
        _animController.forward();
      } else {
        _animController.reverse();
      }
    }
  }

  @override
  void dispose() {
    _animController.dispose();
    super.dispose();
  }

  String _cleanDisplayTitle() {
    var t = DownloadItem.sanitizeDisplayTitle(widget.title);
    t = t.replaceAll(RegExp(r'\(\d{4}\)'), '');
    t = t.replaceAll(
      RegExp(
        r'\(S\d+(?:-S?\d+)?\)|\(Season\s*\d+(?:\s*-\s*\d+)?\)',
        caseSensitive: false,
      ),
      '',
    );
    if (widget.controller.isTvShow) {
      t = t.replaceAll(
        RegExp(
          r'[\s\-–—:]+(?:Season\s*\d+\s*)?(?:Episode|Ep\.?)\s*\d+.*$',
          caseSensitive: false,
        ),
        '',
      );
      t = t.replaceAll(
        RegExp(r'[\s\-–—:]+S\d+\s*E\d+.*$', caseSensitive: false),
        '',
      );
    }
    t = DownloadItem.sanitizeDisplayTitle(t);
    final trimmed = t.trim();
    return trimmed.isEmpty
        ? DownloadItem.sanitizeDisplayTitle(widget.title)
        : trimmed;
  }

  String? _resolvedEpisodeBadgeLabel() {
    if (!widget.controller.isTvShow) return null;
    final s = widget.controller.season ?? 1;
    final e = widget.controller.episode;
    if (e == null) return null;
    return 'S${s.toString().padLeft(2, '0')} · E${e.toString().padLeft(2, '0')}';
  }

  String? _resolvedEpisodeTitle() {
    if (!widget.controller.isTvShow) return null;
    if (widget.episodeTitle != null && widget.episodeTitle!.trim().isNotEmpty) {
      return widget.episodeTitle!.trim();
    }
    final match = RegExp(
      r'[\-–—:]\s*(.+)$',
      caseSensitive: false,
    ).firstMatch(widget.title);
    if (match != null) {
      final candidate = match.group(1)!.trim();
      if (candidate.isNotEmpty &&
          !RegExp(r'^S\d+\s*E\d+$', caseSensitive: false).hasMatch(candidate)) {
        return candidate;
      }
    }
    if (widget.controller.episode != null) {
      return 'Episode ${widget.controller.episode}';
    }
    return null;
  }

  String _formatPausedProgress(Duration position, Duration duration) {
    if (duration > Duration.zero && duration > position) {
      final rem = duration - position;
      final totalMins = rem.inMinutes;
      final secs = rem.inSeconds.remainder(60);
      if (totalMins >= 60) {
        final h = totalMins ~/ 60;
        final m = totalMins % 60;
        return 'Paused • ${h}h ${m}m left';
      }
      if (totalMins > 0) {
        return 'Paused • ${totalMins}m left';
      }
      return 'Paused • ${secs}s left';
    }
    final mins = position.inMinutes.remainder(60).toString().padLeft(2, '0');
    final secs = position.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (position.inHours > 0) {
      return 'Paused • ${position.inHours}:$mins:$secs';
    }
    return 'Paused • $mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animController,
      builder: (context, child) {
        if (!widget.visible && _animController.isDismissed) {
          return const SizedBox.shrink();
        }
        return IgnorePointer(
          ignoring: !widget.visible,
          child: child,
        );
      },
      child: RepaintBoundary(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            HapticFeedback.selectionClick();
            widget.controller.dismissAmbientPauseToControls();
          },
          onPanDown: (_) {
            // Any drag/touch start exits ambient view immediately
          },
          onVerticalDragStart: (_) =>
              widget.controller.dismissAmbientPauseToControls(),
          onHorizontalDragStart: (_) =>
              widget.controller.dismissAmbientPauseToControls(),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1. Asymmetric Cinema Vignette (soft bloom in)
              Positioned.fill(
                child: FadeTransition(
                  opacity: _scrimOpacity,
                  child: const Stack(
                    fit: StackFit.expand,
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.centerLeft,
                            end: Alignment.centerRight,
                            colors: [
                              Color(0xD906070C),
                              Color(0x9E06070C),
                              Color(0x4206070C),
                              Color(0x1F06070C),
                            ],
                            stops: [0.0, 0.44, 0.76, 1.0],
                          ),
                        ),
                      ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: [
                              Color(0xE006070C),
                              Color(0x7306070C),
                              Color(0x1A06070C),
                              Color(0x4D06070C),
                            ],
                            stops: [0.0, 0.42, 0.76, 1.0],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // 2. Top Row: Subtle Back Button + Hint Pill (glides down softly)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: FadeTransition(
                    opacity: _topBarOpacity,
                    child: SlideTransition(
                      position: _topBarSlide,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 22,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                HapticFeedback.lightImpact();
                                widget.onBack();
                              },
                              child: Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                  color: const Color(0xA60D0E15),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.16),
                                  ),
                                ),
                                child: Center(
                                  child: VidstackIcon.chevronLeft(
                                    size: 19,
                                    color: Colors.white.withValues(alpha: 0.90),
                                  ),
                                ),
                              ),
                            ),
                            const Spacer(),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4.5,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0x990D0E15),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.14),
                                ),
                              ),
                              child: Text(
                                'Tap anywhere for controls',
                                style: GoogleFonts.inter(
                                  color: Colors.white.withValues(alpha: 0.68),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              // 3. Editorial Movie / Series Info Content (Bottom-Left staggered cascade)
              Positioned(
                left: 30,
                right: 30,
                bottom: 24,
                child: SafeArea(
                  top: false,
                  child: _buildEditorialContent(context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEditorialContent(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final maxTextWidth = (screenWidth * 0.58).clamp(280.0, 540.0);
    final epBadge = _resolvedEpisodeBadgeLabel();
    final epName = _resolvedEpisodeTitle();
    final activeQuality = widget.controller.selectedResolution.isNotEmpty
        ? widget.controller.selectedResolution.toUpperCase()
        : null;
    final cleanPlot = widget.description?.trim() ?? '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Stage 1: Official TMDB Logo or Bold Cinema Display Title
        FadeTransition(
          opacity: _titleOpacity,
          child: SlideTransition(
            position: _titleSlide,
            child: ScaleTransition(
              scale: _titleScale,
              alignment: Alignment.centerLeft,
              child: (widget.logoUrl != null && widget.logoUrl!.isNotEmpty)
                  ? ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxHeight: 60,
                        maxWidth: 270,
                      ),
                      child: _buildLogoImage(widget.logoUrl!, maxTextWidth),
                    )
                  : _buildDisplayTitle(maxTextWidth),
            ),
          ),
        ),

        const SizedBox(height: 10),

        // Stage 2: Metadata Pills Row (Episode Badge/Title, Active Quality, Genres)
        FadeTransition(
          opacity: _metaOpacity,
          child: SlideTransition(
            position: _metaSlide,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxTextWidth + 60),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (epBadge != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3.5,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.24),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color:
                              AppColors.primaryOnGlass.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Text(
                        epName != null ? '$epBadge  ·  $epName' : epBadge,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          fontFeatures: AppTheme.tabularNums,
                        ),
                      ),
                    ),
                  if (activeQuality != null && activeQuality.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3.5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.16),
                        ),
                      ),
                      child: Text(
                        activeQuality,
                        style: GoogleFonts.inter(
                          color: Colors.white.withValues(alpha: 0.88),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.4,
                          fontFeatures: AppTheme.tabularNums,
                        ),
                      ),
                    ),
                  for (final genre in widget.genres.take(3))
                    if (genre.trim().isNotEmpty) _buildMetaPill(genre.trim()),
                ],
              ),
            ),
          ),
        ),

        // Stage 3: Concise 2–3 Line Plot Description
        if (cleanPlot.isNotEmpty) ...[
          const SizedBox(height: 10),
          FadeTransition(
            opacity: _descOpacity,
            child: SlideTransition(
              position: _descSlide,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxTextWidth),
                child: Text(
                  cleanPlot,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(
                    color: Colors.white.withValues(alpha: 0.78),
                    fontSize: 12.8,
                    fontWeight: FontWeight.w400,
                    height: 1.44,
                  ),
                ),
              ),
            ),
          ),
        ],

        const SizedBox(height: 16),

        // Stage 4: Progress Indicator + Resume Pill CTA
        FadeTransition(
          opacity: _footerOpacity,
          child: SlideTransition(
            position: _footerSlide,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: ValueListenableBuilder<
                      ({
                        Duration position,
                        Duration duration,
                        Duration buffered
                      })>(
                    valueListenable: widget.controller.timelineNotifier,
                    builder: (context, tl, _) {
                      final prog = tl.duration.inMilliseconds > 0
                          ? (tl.position.inMilliseconds /
                                  tl.duration.inMilliseconds)
                              .clamp(0.0, 1.0)
                          : 0.0;
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 160),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(999),
                              child: SizedBox(
                                height: 4,
                                child: LinearProgressIndicator(
                                  value: prog,
                                  backgroundColor:
                                      Colors.white.withValues(alpha: 0.18),
                                  valueColor:
                                      const AlwaysStoppedAnimation<Color>(
                                    VidstackTheme.brandBright,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Flexible(
                            child: Text(
                              _formatPausedProgress(tl.position, tl.duration),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.inter(
                                color: Colors.white.withValues(alpha: 0.86),
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                fontFeatures: AppTheme.tabularNums,
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(width: 16),

                // Clean Resume Pill right on the Ambient Overlay
                ScaleTransition(
                  scale: _resumeCtaScale,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      HapticFeedback.lightImpact();
                      widget.controller.resumeFromAmbientPause();
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 9.5,
                      ),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [
                            VidstackTheme.brandBright,
                            VidstackTheme.brand,
                          ],
                        ),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.28),
                          width: 1,
                        ),
                        boxShadow: const [
                          BoxShadow(
                            color: VidstackTheme.brandGlow,
                            blurRadius: 16,
                            offset: Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.play_arrow_rounded,
                            color: Colors.white,
                            size: 19,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            'Resume',
                            style: GoogleFonts.plusJakartaSans(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.1,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLogoImage(String logoSource, double maxTextWidth) {
    final isNetwork =
        logoSource.startsWith('http://') || logoSource.startsWith('https://');
    if (!isNetwork) {
      final file = File(logoSource);
      if (file.existsSync()) {
        return Image.file(
          file,
          cacheWidth: 540,
          fit: BoxFit.contain,
          alignment: Alignment.centerLeft,
          errorBuilder: (_, __, ___) => _buildDisplayTitle(maxTextWidth),
        );
      }
      return _buildDisplayTitle(maxTextWidth);
    }
    return CachedNetworkImage(
      imageUrl: logoSource,
      memCacheWidth: 540,
      fit: BoxFit.contain,
      alignment: Alignment.centerLeft,
      fadeInDuration: const Duration(milliseconds: 140),
      errorWidget: (_, __, ___) => _buildDisplayTitle(maxTextWidth),
    );
  }

  Widget _buildDisplayTitle(double maxWidth) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Text(
        _cleanDisplayTitle(),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: GoogleFonts.plusJakartaSans(
          color: Colors.white,
          fontSize: 26,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.6,
          height: 1.14,
          shadows: const [
            Shadow(color: Colors.black87, blurRadius: 16, offset: Offset(0, 2)),
          ],
        ),
      ),
    );
  }

  Widget _buildMetaPill(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.15),
        ),
      ),
      child: Text(
        text,
        style: GoogleFonts.inter(
          color: Colors.white.withValues(alpha: 0.88),
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          fontFeatures: AppTheme.tabularNums,
        ),
      ),
    );
  }
}
