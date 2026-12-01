import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';
import 'player_controller.dart';
import 'vidstack/vidstack_icons.dart';
import 'vidstack/vidstack_theme.dart';

/// Cinematic Ambient Movie/Series Info Overlay shown when playback is paused
/// and the user has not interacted for ~3.3 seconds.
///
/// Any tap or drag immediately exits back to interactive player controls
/// (or resumes playback directly when tapping the primary Resume pill).
class AmbientPauseOverlay extends StatelessWidget {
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

  String _cleanDisplayTitle() {
    var t = title.trim();
    t = t.replaceAll(RegExp(r'\(\d{4}\)'), '');
    t = t.replaceAll(
      RegExp(
        r'\(S\d+(?:-S?\d+)?\)|\(Season\s*\d+(?:\s*-\s*\d+)?\)',
        caseSensitive: false,
      ),
      '',
    );
    if (controller.isTvShow) {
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
    final trimmed = t.trim();
    return trimmed.isEmpty ? title : trimmed;
  }

  String? _resolvedEpisodeBadgeLabel() {
    if (!controller.isTvShow) return null;
    final s = controller.season ?? 1;
    final e = controller.episode;
    if (e == null) return null;
    return 'S${s.toString().padLeft(2, '0')} · E${e.toString().padLeft(2, '0')}';
  }

  String? _resolvedEpisodeTitle() {
    if (!controller.isTvShow) return null;
    if (episodeTitle != null && episodeTitle!.trim().isNotEmpty) {
      return episodeTitle!.trim();
    }
    final match = RegExp(
      r'[\-–—:]\s*(.+)$',
      caseSensitive: false,
    ).firstMatch(title);
    if (match != null) {
      final candidate = match.group(1)!.trim();
      if (candidate.isNotEmpty &&
          !RegExp(r'^S\d+\s*E\d+$', caseSensitive: false).hasMatch(candidate)) {
        return candidate;
      }
    }
    if (controller.episode != null) {
      return 'Episode ${controller.episode}';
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
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final animDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 320);

    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1.0 : 0.0,
        duration: animDuration,
        curve: const Cubic(0.16, 1.0, 0.3, 1.0),
        child: RepaintBoundary(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              HapticFeedback.selectionClick();
              controller.dismissAmbientPauseToControls();
            },
            onPanDown: (_) {
              // Any drag/touch start exits ambient view immediately
            },
            onVerticalDragStart: (_) =>
                controller.dismissAmbientPauseToControls(),
            onHorizontalDragStart: (_) =>
                controller.dismissAmbientPauseToControls(),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 1. Asymmetric Cinema Vignette (keeps right/upper live frame clearly visible)
                const Positioned.fill(
                  child: DecoratedBox(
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
                ),
                const Positioned.fill(
                  child: DecoratedBox(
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
                ),

                // 2. Top Row: Subtle Back Button + Quality Tag
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    bottom: false,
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
                              onBack();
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

                // 3. Editorial Movie / Series Info Content (Bottom-Left)
                Positioned(
                  left: 30,
                  right: 30,
                  bottom: 24,
                  child: SafeArea(
                    top: false,
                    child: AnimatedSlide(
                      offset: visible || reduceMotion
                          ? Offset.zero
                          : const Offset(0, 0.05),
                      duration: animDuration,
                      curve: const Cubic(0.16, 1.0, 0.3, 1.0),
                      child: _buildEditorialContent(context),
                    ),
                  ),
                ),
              ],
            ),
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
    final activeQuality = controller.selectedResolution.isNotEmpty
        ? controller.selectedResolution.toUpperCase()
        : null;
    final cleanPlot = description?.trim() ?? '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Eyebrow: "PAUSED" Capsule + Active Resolution
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: VidstackTheme.brand.withValues(alpha: 0.24),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: VidstackTheme.brandBright.withValues(alpha: 0.50),
                  width: 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: const BoxDecoration(
                      color: VidstackTheme.brandBright,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: VidstackTheme.brandBright,
                          blurRadius: 6,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'PAUSED',
                    style: GoogleFonts.inter(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.3,
                    ),
                  ),
                ],
              ),
            ),
            if (activeQuality != null && activeQuality.isNotEmpty) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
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
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                    fontFeatures: AppTheme.tabularNums,
                  ),
                ),
              ),
            ],
          ],
        ),

        const SizedBox(height: 12),

        // Official TMDB Logo or Bold Cinema Display Title
        if (logoUrl != null && logoUrl!.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxHeight: 60,
              maxWidth: 270,
            ),
            child: CachedNetworkImage(
              imageUrl: logoUrl!,
              memCacheWidth: 540,
              fit: BoxFit.contain,
              alignment: Alignment.centerLeft,
              fadeInDuration: const Duration(milliseconds: 140),
              errorWidget: (_, __, ___) => _buildDisplayTitle(maxTextWidth),
            ),
          )
        else
          _buildDisplayTitle(maxTextWidth),

        const SizedBox(height: 10),

        // Metadata Pills Row (Episode Badge/Title, Year, Rating, Genres)
        ConstrainedBox(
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
                      color: AppColors.primaryOnGlass.withValues(alpha: 0.45),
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
              if (year != null && year! > 1900)
                _buildMetaPill('${year!}'),
              if (rating != null && rating! > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8.5,
                    vertical: 3.5,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0x26FBBF24),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: const Color(0x66FBBF24),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.star_rounded,
                        color: Color(0xFFFBBF24),
                        size: 13,
                      ),
                      const SizedBox(width: 3.5),
                      Text(
                        rating!.toStringAsFixed(1),
                        style: GoogleFonts.inter(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          fontFeatures: AppTheme.tabularNums,
                        ),
                      ),
                    ],
                  ),
                ),
              for (final genre in genres.take(3))
                if (genre.trim().isNotEmpty) _buildMetaPill(genre.trim()),
            ],
          ),
        ),

        // Concise 2–3 Line Plot Description
        if (cleanPlot.isNotEmpty) ...[
          const SizedBox(height: 10),
          ConstrainedBox(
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
        ],

        const SizedBox(height: 16),

        // Bottom Bar: Progress Indicator ("Paused • Xm left") + Resume Pill CTA
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: ValueListenableBuilder<
                  ({Duration position, Duration duration, Duration buffered})>(
                valueListenable: controller.timelineNotifier,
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
                              valueColor: const AlwaysStoppedAnimation<Color>(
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
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                HapticFeedback.lightImpact();
                controller.resumeFromAmbientPause();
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
          ],
        ),
      ],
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
