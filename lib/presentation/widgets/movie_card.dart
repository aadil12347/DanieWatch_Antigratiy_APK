import 'package:cached_network_image/cached_network_image.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../core/utils/responsive.dart';
import '../../core/utils/toast_utils.dart';
import '../../domain/models/manifest_item.dart';
import '../providers/active_card_provider.dart';
import '../providers/manifest_provider.dart';
import '../providers/watchlist_provider.dart';
import 'poster_touch_handler.dart';

/// Movie/TV poster card — used in grids and horizontal rows.
/// Zero idle [AnimationController]s or [Ticker]s are allocated during scrolling;
/// double-tap and bookmark controllers initialize lazily only on user interaction.
class MovieCard extends ConsumerStatefulWidget {
  final ManifestItem item;
  final double? width;
  final double? height;
  final VoidCallback? onTap;
  final int? rank;

  const MovieCard({
    super.key,
    required this.item,
    this.width,
    this.height,
    this.onTap,
    this.rank,
  });

  @override
  ConsumerState<MovieCard> createState() => _MovieCardState();
}

class _MovieCardState extends ConsumerState<MovieCard>
    with SingleTickerProviderStateMixin {
  AnimationController? _doubleTapController;
  Animation<double>? _doubleTapScaleAnim;
  Animation<double>? _doubleTapFadeAnim;
  bool _showDoubleTapAnim = false;
  bool _doubleTapWasAdded = false;

  String get _cardKey => '${widget.item.mediaType}_${widget.item.id}';

  void _ensureDoubleTapAnimations() {
    if (_doubleTapController != null) return;
    final ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    );
    _doubleTapController = ctrl;

    _doubleTapScaleAnim = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(begin: 0.0, end: 1.25)
            .chain(CurveTween(curve: Curves.easeOutBack)),
        weight: 35,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: 1.25, end: 1.0)
            .chain(CurveTween(curve: Curves.easeOutQuad)),
        weight: 30,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: 1.0, end: 0.85)
            .chain(CurveTween(curve: Curves.easeInQuad)),
        weight: 35,
      ),
    ]).animate(ctrl);

    _doubleTapFadeAnim = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(begin: 0.0, end: 1.0)
            .chain(CurveTween(curve: Curves.easeOut)),
        weight: 20,
      ),
      TweenSequenceItem(
        tween: ConstantTween<double>(1.0),
        weight: 50,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: 1.0, end: 0.0)
            .chain(CurveTween(curve: Curves.easeIn)),
        weight: 30,
      ),
    ]).animate(ctrl);

    ctrl.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        setState(() => _showDoubleTapAnim = false);
      }
    });
  }

  @override
  void dispose() {
    _doubleTapController?.dispose();
    super.dispose();
  }

  void _navigate() {
    if (widget.onTap != null) {
      widget.onTap!();
    } else {
      context.push('/details/${widget.item.mediaType}/${widget.item.id}');
    }
  }

  void _onDoubleTap() {
    HapticFeedback.mediumImpact();

    final watchlist = ref.read(watchlistProvider);
    final wasInWatchlist = watchlist.maybeWhen(
      data: (items) => items.any((w) =>
          w.tmdbId == widget.item.id && w.mediaType == widget.item.mediaType),
      orElse: () => false,
    );

    final effectiveDate = widget.item.releaseDate ??
        (widget.item.displayYear ?? widget.item.releaseYear)?.toString();

    ref.read(watchlistProvider.notifier).toggle(
          tmdbId: widget.item.id,
          mediaType: widget.item.mediaType,
          title: widget.item.title,
          posterPath: widget.item.posterUrl,
          releaseDate: effectiveDate,
          voteAverage: widget.item.voteAverage,
        );

    final isNowAdded = !wasInWatchlist;

    _ensureDoubleTapAnimations();
    setState(() {
      _showDoubleTapAnim = true;
      _doubleTapWasAdded = isNowAdded;
    });
    _doubleTapController!.forward(from: 0.0);

    CustomToast.show(
      context,
      isNowAdded ? 'Added to watchlist' : 'Removed from watchlist',
      type: isNowAdded ? ToastType.success : ToastType.info,
      icon: isNowAdded
          ? Icons.bookmark_added_rounded
          : Icons.bookmark_remove_rounded,
    );
  }

  void _onLongHoldChanged(bool active) {
    ref.read(activeCardProvider.notifier).state = active ? _cardKey : null;
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final cleanTitle = item.cleanTitle;

    return Semantics(
      button: true,
      label: cleanTitle,
      child: RepaintBoundary(
        child: SizedBox(
          width: widget.width,
          height: widget.height,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(
                      child: PosterTouchHandler(
                        onTap: _navigate,
                        onDoubleTap: _onDoubleTap,
                        onLongHold: _onLongHoldChanged,
                        child: _buildPosterArea(item),
                      ),
                    ),
                    // Sibling of PosterTouchHandler so tapping the watchlist
                    // button never triggers PosterTouchHandler's raw Listener.
                    Positioned(
                      right: 4,
                      bottom: 4,
                      child: _SaveButton(item: item),
                    ),
                    if (_showDoubleTapAnim &&
                        _doubleTapFadeAnim != null &&
                        _doubleTapScaleAnim != null)
                      Positioned.fill(
                        child: Center(
                          child: IgnorePointer(
                            child: RepaintBoundary(
                              child: FadeTransition(
                                opacity: _doubleTapFadeAnim!,
                                child: ScaleTransition(
                                  scale: _doubleTapScaleAnim!,
                                  child: Container(
                                    padding: const EdgeInsets.all(14),
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.black.withValues(alpha: 0.70),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: (_doubleTapWasAdded
                                                ? AppColors.primary
                                                : Colors.white)
                                            .withValues(alpha: 0.5),
                                        width: 1.5,
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: (_doubleTapWasAdded
                                                  ? AppColors.primary
                                                  : Colors.black)
                                              .withValues(alpha: 0.55),
                                          blurRadius: 20,
                                          spreadRadius: 2,
                                        ),
                                      ],
                                    ),
                                    child: Icon(
                                      _doubleTapWasAdded
                                          ? Icons.bookmark_added_rounded
                                          : Icons.bookmark_remove_rounded,
                                      color: _doubleTapWasAdded
                                          ? AppColors.primary
                                          : Colors.white70,
                                      size: 36,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 9),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _navigate,
                child: _buildMetaArea(item: item, cleanTitle: cleanTitle),
              ),
              const SizedBox(height: 4),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPosterArea(ManifestItem item) {
    final displayLanguage = item.displayLanguage;
    final seasonDetail = item.seasonDetail;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (widget.rank != null)
          Positioned(
            left: -32,
            bottom: -15,
            child: _RankNumber(rank: widget.rank!),
          ),
        Positioned.fill(
          child: RepaintBoundary(
            child: Container(
              decoration: BoxDecoration(
                color: AppColors.surfaceElevated,
                borderRadius: BorderRadius.circular(16),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x47000000),
                    blurRadius: 8,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: AppColors.rimSubtle,
                  width: 1.0,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _PosterImage(
                    itemId: item.id.toString(),
                    mediaType: item.mediaType,
                    initialPosterUrl: item.effectivePosterUrl ?? item.posterUrl,
                  ),
                  const Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 56,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: [
                              Color(0xA6000000),
                              Color(0x00000000),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (displayLanguage.isNotEmpty)
                    Positioned(
                      top: 7,
                      left: 7,
                      child: _CardLanguageBadge(text: displayLanguage),
                    ),
                  if (seasonDetail != null && seasonDetail.isNotEmpty)
                    Positioned(
                      bottom: 7,
                      left: 7,
                      right: 42,
                      child: Align(
                        alignment: Alignment.bottomLeft,
                        child: _CardSeasonBadge(text: seasonDetail),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMetaArea({
    required ManifestItem item,
    required String cleanTitle,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            cleanTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.plusJakartaSans(
              color: AppColors.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.25,
              height: 1.2,
            ),
          ),
          const SizedBox(height: 3),
          Row(
            children: [
              _MovieYearWidget(item: item, cleanTitle: cleanTitle),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 5),
                child: Text(
                  '·',
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Flexible(
                child: Text(
                  item.mediaType == 'tv' ? 'Series' : 'Movie',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(
                    color: AppColors.textSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MovieYearWidget extends ConsumerWidget {
  final ManifestItem item;
  final String cleanTitle;
  const _MovieYearWidget({required this.item, required this.cleanTitle});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final direct = item.displayYear ?? item.releaseYear;
    if (direct != null && direct > 0) {
      return Text(
        '$direct',
        style: GoogleFonts.inter(
          color: AppColors.textSecondary,
          fontSize: 11.5,
          fontWeight: FontWeight.w500,
          fontFeatures: AppTheme.tabularNums,
        ),
      );
    }

    final key = '${item.id}___${item.mediaType}___$cleanTitle';
    final yearAsync = ref.watch(releaseYearProvider(key));

    return yearAsync.maybeWhen(
      data: (yr) {
        if (yr != null && yr > 0) {
          return Text(
            '$yr',
            style: GoogleFonts.inter(
              color: AppColors.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              fontFeatures: AppTheme.tabularNums,
            ),
          );
        }
        return const SizedBox.shrink();
      },
      orElse: () => const SizedBox.shrink(),
    );
  }
}

class _SaveButton extends ConsumerStatefulWidget {
  final ManifestItem item;
  const _SaveButton({required this.item});

  @override
  ConsumerState<_SaveButton> createState() => _SaveButtonState();
}

class _SaveButtonState extends ConsumerState<_SaveButton>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  Animation<double>? _scaleAnimation;

  void _ensureController() {
    if (_controller != null) return;
    final ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    );
    _controller = ctrl;
    _scaleAnimation = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.8), weight: 20),
      TweenSequenceItem(tween: Tween(begin: 0.8, end: 1.25), weight: 30),
      TweenSequenceItem(tween: Tween(begin: 1.25, end: 0.95), weight: 25),
      TweenSequenceItem(tween: Tween(begin: 0.95, end: 1.0), weight: 25),
    ]).animate(CurvedAnimation(parent: ctrl, curve: Curves.easeOut));
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  void _handleTap(bool isInWatchlist) {
    final hadController = _controller != null;
    _ensureController();
    if (!hadController && mounted) {
      setState(() {});
    }
    _controller!.forward(from: 0.0);
    HapticFeedback.lightImpact();

    final effectiveDate = widget.item.releaseDate ??
        (widget.item.displayYear ?? widget.item.releaseYear)?.toString();
    ref.read(watchlistProvider.notifier).toggle(
          tmdbId: widget.item.id,
          mediaType: widget.item.mediaType,
          title: widget.item.title,
          posterPath: widget.item.posterUrl,
          releaseDate: effectiveDate,
          voteAverage: widget.item.voteAverage,
        );

    CustomToast.show(
      context,
      isInWatchlist ? 'Removed from watchlist' : 'Added to watchlist',
      type: isInWatchlist ? ToastType.info : ToastType.success,
      icon: isInWatchlist
          ? Icons.bookmark_remove_rounded
          : Icons.bookmark_added_rounded,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isInWatchlist = ref.watch(
      watchlistProvider.select(
        (asyncVal) =>
            asyncVal.valueOrNull?.any(
              (w) =>
                  w.tmdbId == widget.item.id &&
                  w.mediaType == widget.item.mediaType,
            ) ??
            false,
      ),
    );

    final buttonCore = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _handleTap(isInWatchlist),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: isInWatchlist
                ? const Color(0xCC1E0A0D)
                : const Color(0xBF0B0B0E),
            shape: BoxShape.circle,
            border: Border.all(
              color: isInWatchlist
                  ? AppColors.primaryOnGlass.withValues(alpha: 0.75)
                  : Colors.white.withValues(alpha: 0.24),
              width: 1,
            ),
          ),
          child: SizedBox(
            width: 30,
            height: 30,
            child: Icon(
              isInWatchlist
                  ? Icons.bookmark_rounded
                  : Icons.bookmark_border_rounded,
              size: 16,
              color: isInWatchlist ? AppColors.primaryOnGlass : Colors.white,
            ),
          ),
        ),
      ),
    );

    final anim = _scaleAnimation;
    return Semantics(
      button: true,
      label: isInWatchlist ? 'Remove from watchlist' : 'Add to watchlist',
      child: anim == null
          ? buttonCore
          : AnimatedBuilder(
              animation: anim,
              builder: (context, child) => Transform.scale(
                scale: anim.value,
                child: child,
              ),
              child: buttonCore,
            ),
    );
  }
}

class LanguageBadge extends StatelessWidget {
  final String text;
  const LanguageBadge({super.key, required this.text});

  @override
  Widget build(BuildContext context) {
    if (text.isEmpty) return const SizedBox.shrink();
    return Container(
      constraints: const BoxConstraints(maxWidth: 85),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            AppColors.primary,
            AppColors.primary.withValues(alpha: 0.85),
          ],
        ),
        borderRadius: BorderRadius.circular(4),
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withValues(alpha: 0.4),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Text(
        text.toUpperCase(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 8.5,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.4,
          height: 1.2,
        ),
      ),
    );
  }
}

class SeasonBadge extends StatelessWidget {
  final String text;
  const SeasonBadge({super.key, required this.text});

  @override
  Widget build(BuildContext context) {
    if (text.isEmpty) return const SizedBox.shrink();
    return Container(
      constraints: const BoxConstraints(maxWidth: 110),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [
            Color(0xFFFF6D00),
            Color(0xFFE65100),
          ],
        ),
        borderRadius: BorderRadius.circular(4),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66FF6D00),
            blurRadius: 6,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 8.5,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.4,
          height: 1.2,
        ),
      ),
    );
  }
}

class _CardLanguageBadge extends StatelessWidget {
  final String text;
  const _CardLanguageBadge({required this.text});

  @override
  Widget build(BuildContext context) {
    if (text.isEmpty) return const SizedBox.shrink();
    return Container(
      constraints: const BoxConstraints(maxWidth: 88),
      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2.5),
      decoration: BoxDecoration(
        color: const Color(0xD90D0E14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: AppColors.primaryOnGlass.withValues(alpha: 0.45),
          width: 0.8,
        ),
      ),
      child: Text(
        text.toUpperCase(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: GoogleFonts.inter(
          color: Colors.white,
          fontSize: 8.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.4,
          height: 1.15,
        ),
      ),
    );
  }
}

class _CardSeasonBadge extends StatelessWidget {
  final String text;
  const _CardSeasonBadge({required this.text});

  @override
  Widget build(BuildContext context) {
    if (text.isEmpty) return const SizedBox.shrink();
    return Container(
      constraints: const BoxConstraints(maxWidth: 108),
      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2.5),
      decoration: BoxDecoration(
        color: AppColors.primary.withValues(alpha: 0.90),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.22),
          width: 0.6,
        ),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: GoogleFonts.inter(
          color: Colors.white,
          fontSize: 8.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.3,
          height: 1.15,
          fontFeatures: AppTheme.tabularNums,
        ),
      ),
    );
  }
}

/// Poster image with automatic TMDB/OMDb fallback and downscaled memory caching.
class _PosterImage extends ConsumerWidget {
  final String itemId;
  final String mediaType;
  final String? initialPosterUrl;

  const _PosterImage({
    required this.itemId,
    required this.mediaType,
    this.initialPosterUrl,
  });

  static const Widget _placeholder = ColoredBox(
    color: AppColors.surfaceElevated,
    child: Center(
      child: Icon(Icons.movie_outlined, color: AppColors.textMuted, size: 24),
    ),
  );

  static const Widget _brokenPlaceholder = ColoredBox(
    color: AppColors.surfaceElevated,
    child: Center(
      child: Icon(
        Icons.broken_image_outlined,
        color: AppColors.textMuted,
        size: 24,
      ),
    ),
  );

  Widget _buildCachedPoster(String url) {
    return CachedNetworkImage(
      imageUrl: url,
      fit: BoxFit.cover,
      memCacheWidth: 240,
      memCacheHeight: 360,
      maxWidthDiskCache: 420,
      maxHeightDiskCache: 630,
      placeholder: (_, __) => _placeholder,
      errorWidget: (_, __, ___) => _placeholder,
      fadeOutDuration: Duration.zero,
      fadeInDuration: const Duration(milliseconds: 120),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (initialPosterUrl != null && initialPosterUrl!.isNotEmpty) {
      return _buildCachedPoster(initialPosterUrl!);
    }

    final posterAsync = ref.watch(posterUrlProvider('${itemId}_$mediaType'));

    return posterAsync.when(
      data: (url) {
        if (url == null || url.isEmpty) return _placeholder;
        return _buildCachedPoster(url);
      },
      loading: () => _placeholder,
      error: (_, __) => _brokenPlaceholder,
    );
  }
}

class _RankNumber extends StatelessWidget {
  final int rank;
  const _RankNumber({required this.rank});

  @override
  Widget build(BuildContext context) {
    final r = Responsive(context);
    final textStyle = GoogleFonts.inter(
      fontSize: r.f(90).clamp(60.0, 120.0),
      fontWeight: FontWeight.w900,
      letterSpacing: -4,
      height: 1,
    );

    return RepaintBoundary(
      child: Stack(
        children: [
          Text(
            rank.toString(),
            style: textStyle.copyWith(
              foreground: Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 3.0
                ..color = AppColors.primary.withValues(alpha: 0.9),
            ),
          ),
          Text(
            rank.toString(),
            style: textStyle.copyWith(
              color: Colors.black.withValues(alpha: 0.15),
            ),
          ),
        ],
      ),
    );
  }
}
