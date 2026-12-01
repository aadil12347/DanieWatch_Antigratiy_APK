import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/services/poster_color_service.dart';
import '../../core/utils/responsive.dart';
import '../../domain/models/manifest_item.dart';
import '../../services/extraction/movie_site_scraper_service.dart';
import '../providers/detail_provider.dart';
import '../providers/manifest_provider.dart';
import '../providers/poster_color_provider.dart';
import 'movie_card.dart';

class StackedCarousel extends ConsumerStatefulWidget {
  final List<ManifestItem> items;
  const StackedCarousel({super.key, required this.items});

  @override
  ConsumerState<StackedCarousel> createState() => _StackedCarouselState();
}

class _StackedCarouselState extends ConsumerState<StackedCarousel>
    with WidgetsBindingObserver {
  late List<int> _positions;
  late List<ManifestItem> _displayItems;
  int _activeIndex = 0;
  Timer? _autoPlayTimer;
  Timer? _preWarmTimer;
  bool _isAppForeground = true;

  List<int> _buildInitialPositions(int count) {
    if (count == 0) return [];
    final minPos = -(count ~/ 2);
    return List.generate(count, (index) => minPos + index);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _displayItems = widget.items.take(5).toList();
    _positions = _buildInitialPositions(_displayItems.length);
    _updateActiveIndex();
    _startAutoPlay();
    _scheduleIdlePreWarm();
  }

  void _scheduleIdlePreWarm() {
    _preWarmTimer?.cancel();
    _preWarmTimer = Timer(const Duration(milliseconds: 2000), () {
      if (mounted && _isAppForeground) {
        _preWarmColors();
        _preWarmLogos();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (active != _isAppForeground) {
      _isAppForeground = active;
      if (active) {
        _resetAutoPlay();
      } else {
        _stopAutoPlay();
      }
    }
  }

  @override
  void didUpdateWidget(StackedCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.items != oldWidget.items) {
      final newItems = widget.items.take(5).toList();
      final oldIds = _displayItems.map((e) => e.id).join(',');
      final newIds = newItems.map((e) => e.id).join(',');

      if (oldIds != newIds) {
        setState(() {
          _displayItems = newItems;
          _positions = _buildInitialPositions(_displayItems.length);
          _updateActiveIndex();
        });
        _scheduleIdlePreWarm();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopAutoPlay();
    _preWarmTimer?.cancel();
    super.dispose();
  }

  void _startAutoPlay() {
    _autoPlayTimer?.cancel();
    if (_displayItems.length <= 1 || !_isAppForeground) return;
    _autoPlayTimer = Timer.periodic(const Duration(seconds: 3), (timer) {
      if (!mounted ||
          !_isAppForeground ||
          !TickerMode.valuesOf(context).enabled) {
        return;
      }
      _step(-1);
    });
  }

  void _stopAutoPlay() {
    _autoPlayTimer?.cancel();
  }

  void _resetAutoPlay() {
    _stopAutoPlay();
    _startAutoPlay();
  }

  void _updateActiveIndex() {
    _activeIndex = _positions.indexOf(0);
    if (_activeIndex == -1 && _displayItems.isNotEmpty) {
      _activeIndex = 0;
    }
    _updateGradientForActiveItem();
  }

  /// Pre-warm color extraction for carousel items sequentially during idle time.
  Future<void> _preWarmColors() async {
    try {
      final validUrls = <String>[];
      for (final item in _displayItems) {
        final direct = item.effectivePosterUrl ?? item.posterUrl;
        if (direct != null && direct.isNotEmpty) {
          validUrls.add(direct);
        } else {
          final resolved = await ref
              .read(posterUrlProvider('${item.id}_${item.mediaType}').future);
          if (!mounted) return;
          if (resolved != null && resolved.isNotEmpty) {
            validUrls.add(resolved);
          }
        }
      }
      if (mounted && validUrls.isNotEmpty) {
        await PosterColorService.instance.preWarm(validUrls);
      }
    } catch (_) {}
  }

  void _preWarmLogos() {
    for (final item in _displayItems) {
      ref.read(heroItemLogoProvider(item).future).catchError((_) => null);
    }
  }

  /// Debounced gradient update — coalesces rapid swipes and skips async URL
  /// lookup when [item.posterUrl] is already present.
  void _updateGradientForActiveItem() {
    if (_activeIndex < 0 || _activeIndex >= _displayItems.length) return;
    final item = _displayItems[_activeIndex];
    final directUrl = item.effectivePosterUrl ?? item.posterUrl;

    ref.read(posterGradientDebouncerProvider).scheduleUpdate(
          directPosterUrl: directUrl,
          resolvePosterUrl: () =>
              ref.read(posterUrlProvider('${item.id}_${item.mediaType}').future),
        );
  }

  void _step(int direction) {
    final count = _positions.length;
    if (count <= 1) return;
    final minPos = -(count ~/ 2);
    final maxPos = minPos + count - 1;

    setState(() {
      for (int i = 0; i < count; i++) {
        int nextPos = _positions[i] + direction;
        if (nextPos > maxPos) nextPos = minPos;
        if (nextPos < minPos) nextPos = maxPos;
        _positions[i] = nextPos;
      }
      _updateActiveIndex();
    });
  }

  void _handleTap(int index) {
    _resetAutoPlay();
    final clickedPos = _positions[index];
    if (clickedPos == 0) {
      final item = _displayItems[index];
      final targetId =
          MovieSiteScraperService.instance.getResolvedTmdbId(item.id);
      final targetMediaType = MovieSiteScraperService.instance
          .getResolvedMediaType(item.id, item.mediaType);
      context.push('/details/$targetMediaType/$targetId');
    } else if (clickedPos > 0) {
      _step(-1);
    } else if (clickedPos < 0) {
      _step(1);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_displayItems.isEmpty) return const SizedBox.shrink();

    final r = Responsive(context);
    final carouselHeight = r.h(320).clamp(240.0, 420.0);

    final activeIndex =
        _activeIndex >= 0 && _activeIndex < _displayItems.length
            ? _activeIndex
            : 0;
    final activeItem = _displayItems[activeIndex];

    return Column(
      children: [
        GestureDetector(
          onHorizontalDragEnd: (details) {
            _resetAutoPlay();
            if (details.primaryVelocity == null) return;
            if (details.primaryVelocity! < 0) {
              _step(-1);
            } else if (details.primaryVelocity! > 0) {
              _step(1);
            }
          },
          child: SizedBox(
            height: carouselHeight,
            width: double.infinity,
            child: Stack(
              alignment: Alignment.center,
              children: List.generate(_displayItems.length, (index) {
                final pos = _positions[index];
                return _buildCarouselItem(index, pos);
              }).toList()
                ..sort((a, b) {
                  final idxA = (a.key as ValueKey<int>).value;
                  final idxB = (b.key as ValueKey<int>).value;
                  final zA = _getZIndex(_positions[idxA]);
                  final zB = _getZIndex(_positions[idxB]);
                  return zA.compareTo(zB);
                }),
            ),
          ),
        ),
        SizedBox(height: r.h(12)),
        Container(
          height: r.h(64).clamp(52.0, 78.0),
          padding: EdgeInsets.symmetric(horizontal: r.w(32)),
          child: RepaintBoundary(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              transitionBuilder: (child, animation) {
                return FadeTransition(
                  opacity: animation,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0, 0.2),
                      end: Offset.zero,
                    ).animate(animation),
                    child: child,
                  ),
                );
              },
              child: _TmdbLogoInfo(
                key: ValueKey('active_info_${activeItem.id}'),
                item: activeItem,
              ),
            ),
          ),
        ),
      ],
    );
  }

  int _getZIndex(int pos) {
    switch (pos) {
      case 0:
        return 5;
      case -1:
      case 1:
        return 4;
      case -2:
      case 2:
        return 3;
      default:
        return 0;
    }
  }

  Widget _buildCarouselItem(int index, int pos) {
    final item = _displayItems[index];
    final r = Responsive(context);

    double scale = 1.0;
    double translateX = 0.0;
    double opacity = 1.0;

    final double cardWidth = r.w(170).clamp(120.0, 220.0);
    final double cardHeight = r.h(280).clamp(210.0, 360.0);
    final double offset1 = r.w(75).clamp(55.0, 100.0);
    final double offset2 = r.w(130).clamp(95.0, 170.0);

    if (pos == 0) {
      scale = 1.0;
      translateX = 0.0;
      opacity = 1.0;
    } else if (pos == -1) {
      scale = 0.85;
      translateX = -offset1;
      opacity = 0.7;
    } else if (pos == 1) {
      scale = 0.85;
      translateX = offset1;
      opacity = 0.7;
    } else if (pos == -2) {
      scale = 0.75;
      translateX = -offset2;
      opacity = 0.4;
    } else if (pos == 2) {
      scale = 0.75;
      translateX = offset2;
      opacity = 0.4;
    }

    final displayLang = item.displayLanguage;
    final seasonDetail = item.seasonDetail;

    return AnimatedPositioned(
      key: ValueKey<int>(index),
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
      left: 0,
      right: 0,
      child: Center(
        child: AnimatedTransform(
          transform: Matrix4.diagonal3Values(scale, scale, 1.0)
            ..setTranslationRaw(translateX, 0.0, 0.0),
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOutCubic,
          child: GestureDetector(
            onTap: () => _handleTap(index),
            behavior: HitTestBehavior.opaque,
            child: AnimatedOpacity(
              opacity: opacity,
              duration: const Duration(milliseconds: 250),
              // RepaintBoundary caches each card texture so swipe transforms run on GPU
              child: RepaintBoundary(
                child: Container(
                  width: cardWidth,
                  height: cardHeight,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x8C000000),
                        blurRadius: 10,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _CarouselPosterImage(item: item),
                      if (displayLang.isNotEmpty)
                        Positioned(
                          top: 8,
                          left: 8,
                          child: LanguageBadge(text: displayLang),
                        ),
                      if (seasonDetail != null && seasonDetail.isNotEmpty)
                        Positioned(
                          bottom: 8,
                          left: 8,
                          child: SeasonBadge(text: seasonDetail),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CarouselPosterImage extends ConsumerWidget {
  final ManifestItem item;
  const _CarouselPosterImage({required this.item});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final directPoster = item.effectivePosterUrl ?? item.posterUrl;
    final resolvedPoster = (directPoster != null && directPoster.isNotEmpty)
        ? directPoster
        : ref
            .watch(posterUrlProvider('${item.id}_${item.mediaType}'))
            .valueOrNull;

    if (resolvedPoster != null && resolvedPoster.isNotEmpty) {
      return CachedNetworkImage(
        imageUrl: resolvedPoster,
        fit: BoxFit.cover,
        memCacheWidth: 360,
        memCacheHeight: 540,
        maxWidthDiskCache: 540,
        maxHeightDiskCache: 810,
        fadeOutDuration: Duration.zero,
        fadeInDuration: const Duration(milliseconds: 120),
        placeholder: (_, __) => const ColoredBox(color: AppColors.surfaceElevated),
        errorWidget: (_, __, ___) => const ColoredBox(
          color: AppColors.surfaceElevated,
          child: Center(
            child: Icon(
              Icons.broken_image_outlined,
              color: AppColors.textMuted,
            ),
          ),
        ),
      );
    }

    return const ColoredBox(
      color: AppColors.surfaceElevated,
      child: Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            valueColor: AlwaysStoppedAnimation<Color>(Colors.white30),
          ),
        ),
      ),
    );
  }
}

/// Fetches and displays TMDB logo for the active carousel item with downscaled memory cache.
class _TmdbLogoInfo extends ConsumerWidget {
  final ManifestItem item;

  const _TmdbLogoInfo({super.key, required this.item});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final r = Responsive(context);
    final logoAsync = ref.watch(heroItemLogoProvider(item));
    final displayTitle =
        item.cleanTitle.isNotEmpty ? item.cleanTitle : item.title;

    return Container(
      width: r.w(280).clamp(180.0, 360.0),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          logoAsync.when(
            data: (logoUrl) {
              if (logoUrl != null && logoUrl.isNotEmpty) {
                return CachedNetworkImage(
                  imageUrl: logoUrl,
                  height: r.h(38).clamp(26.0, 48.0),
                  fit: BoxFit.contain,
                  // Downscale logo bitmap proportionally while preserving aspect ratio
                  memCacheHeight: 110,
                  maxWidthDiskCache: 500,
                  maxHeightDiskCache: 160,
                  fadeOutDuration: Duration.zero,
                  fadeInDuration: const Duration(milliseconds: 120),
                  errorWidget: (_, __, ___) =>
                      _buildActiveTitle(context, displayTitle),
                );
              }
              return _buildActiveTitle(context, displayTitle);
            },
            loading: () => _buildActiveTitle(context, displayTitle),
            error: (_, __) => _buildActiveTitle(context, displayTitle),
          ),
          const SizedBox(height: 3),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if ((item.displayYear ?? item.releaseYear) != null) ...[
                Text(
                  '${item.displayYear ?? item.releaseYear}',
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                    '•',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 10),
                  ),
                ),
              ],
              Text(
                item.mediaType == 'tv' ? 'Series' : 'Movie',
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildActiveTitle(BuildContext context, String title) {
    final r = Responsive(context);
    return Text(
      title,
      textAlign: TextAlign.center,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      softWrap: false,
      style: TextStyle(
        color: Colors.white,
        fontSize: r.f(19).clamp(15.0, 24.0),
        fontWeight: FontWeight.w900,
        height: 1.2,
      ),
    );
  }
}

class AnimatedTransform extends ImplicitlyAnimatedWidget {
  final Widget child;
  final Matrix4 transform;

  const AnimatedTransform({
    super.key,
    required this.child,
    required this.transform,
    super.duration = const Duration(milliseconds: 300),
    super.curve = Curves.linear,
  });

  @override
  AnimatedWidgetBaseState<AnimatedTransform> createState() =>
      _AnimatedTransformState();
}

class _AnimatedTransformState
    extends AnimatedWidgetBaseState<AnimatedTransform> {
  Matrix4Tween? _transformTween;

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    _transformTween = visitor(
      _transformTween,
      widget.transform,
      (dynamic value) => Matrix4Tween(begin: value as Matrix4),
    ) as Matrix4Tween?;
  }

  @override
  Widget build(BuildContext context) {
    return Transform(
      transform: _transformTween?.evaluate(animation) ?? widget.transform,
      alignment: Alignment.center,
      child: widget.child,
    );
  }
}
