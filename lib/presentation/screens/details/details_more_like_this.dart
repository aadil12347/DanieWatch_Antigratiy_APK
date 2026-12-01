import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../../services/extraction/movie_site_scraper_service.dart';
import '../../providers/detail_provider.dart';
import '../../providers/manifest_provider.dart';
import 'details_styles.dart';

/// Builds a virtualized 3-column SliverGrid of "More Like This" recommendations.
List<Widget> buildMoreLikeThisSlivers({
  required BuildContext context,
  required WidgetRef ref,
  required DetailParams params,
  required double horizontalPadding,
  required Widget Function(IconData icon, String message, {VoidCallback? onRetry})
      emptyBuilder,
}) {
  final asyncItems = ref.watch(moreLikeThisProvider(params));

  return asyncItems.when(
    loading: () => const [
      SliverToBoxAdapter(
        child: Center(
          child: Padding(
            padding: EdgeInsets.all(32),
            child: CircularProgressIndicator(
              color: AppColors.primary,
              strokeWidth: 2,
            ),
          ),
        ),
      ),
    ],
    error: (_, __) => [
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
        sliver: SliverToBoxAdapter(
          child: emptyBuilder(
            Icons.movie_filter_outlined,
            'Could not load recommendations',
            onRetry: () => ref.invalidate(moreLikeThisProvider(params)),
          ),
        ),
      ),
    ],
    data: (items) {
      if (items.isEmpty) {
        return [
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
            sliver: SliverToBoxAdapter(
              child: emptyBuilder(
                Icons.movie_filter_outlined,
                'No similar titles found yet',
              ),
            ),
          ),
        ];
      }

      final screenWidth = MediaQuery.sizeOf(context).width;
      final crossAxisCount = screenWidth >= 700 ? 5 : (screenWidth >= 500 ? 4 : 3);

      return [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: crossAxisCount,
              crossAxisSpacing: 10,
              mainAxisSpacing: 14,
              childAspectRatio: 0.55,
            ),
            itemCount: items.length,
            itemBuilder: (context, index) {
              return _MoreLikeThisPosterCard(item: items[index]);
            },
          ),
        ),
      ];
    },
  );
}

/// Horizontal "More Like This" rail displayed beneath TV Episodes so users
/// browsing a series see recommendations without switching tabs.
class DetailsMoreLikeThisRail extends ConsumerWidget {
  final DetailParams params;
  final double horizontalPadding;

  const DetailsMoreLikeThisRail({
    super.key,
    required this.params,
    required this.horizontalPadding,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asyncItems = ref.watch(moreLikeThisProvider(params));
    final items = asyncItems.valueOrNull;
    if (items == null || items.isEmpty) {
      return const SizedBox.shrink();
    }

    return RepaintBoundary(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 20),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
            child: Text('More Like This', style: DetailsStyles.sectionTitle),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 208,
            child: ListView.builder(
              physics: const ClampingScrollPhysics(),
              scrollDirection: Axis.horizontal,
              cacheExtent: 320,
              addAutomaticKeepAlives: false,
              padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
              itemCount: items.length,
              itemBuilder: (context, index) {
                return Padding(
                  padding: EdgeInsets.only(
                    right: index < items.length - 1 ? 11 : 0,
                  ),
                  child: SizedBox(
                    width: 112,
                    child: _MoreLikeThisPosterCard(item: items[index]),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _MoreLikeThisPosterCard extends ConsumerWidget {
  final MoreLikeThisCardData item;

  const _MoreLikeThisPosterCard({required this.item});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final directPoster = item.posterUrl;
    final resolvedPoster = (directPoster != null && directPoster.isNotEmpty)
        ? directPoster
        : ref
            .watch(posterUrlProvider('${item.id}_${item.mediaType}'))
            .valueOrNull;

    return RepaintBoundary(
      child: DetailPressable(
        scaleDown: 0.96,
        onTap: () {
          if (item.postUrl != null && item.postUrl!.isNotEmpty) {
            MovieSiteScraperService.instance.setPostUrl(item.id, item.postUrl!);
          }
          context.push('/details/${item.mediaType}/${item.id}');
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(13),
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: AppColors.rimSubtle, width: 1),
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (resolvedPoster != null && resolvedPoster.isNotEmpty)
                      CachedNetworkImage(
                        imageUrl: resolvedPoster,
                        fit: BoxFit.cover,
                        memCacheWidth: 260,
                        fadeInDuration: const Duration(milliseconds: 160),
                        placeholder: (_, __) => const ColoredBox(
                          color: AppColors.surfaceElevated,
                        ),
                        errorWidget: (_, __, ___) => _buildFallbackPoster(),
                      )
                    else
                      _buildFallbackPoster(),

                    // Top-left rating badge
                    if (item.voteAverage > 0)
                      Positioned(
                        top: 6,
                        left: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5.5,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xD90B0B0E),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.14),
                              width: 0.8,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.star_rounded,
                                size: 11,
                                color: AppColors.ratingMid,
                              ),
                              const SizedBox(width: 2.5),
                              Text(
                                item.voteAverage.toStringAsFixed(1),
                                style: DetailsStyles.episodeBadge.copyWith(
                                  fontSize: 10,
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
            const SizedBox(height: 6),
            Text(
              item.title,
              style: DetailsStyles.posterCardTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 1.5),
            Text(
              item.year != null
                  ? '${item.year} · ${item.mediaType == 'tv' ? 'Series' : 'Movie'}'
                  : (item.mediaType == 'tv' ? 'Series' : 'Movie'),
              style: DetailsStyles.posterCardSub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFallbackPoster() {
    return const ColoredBox(
      color: AppColors.surfaceElevated,
      child: Center(
        child: Icon(
          Icons.movie_outlined,
          color: AppColors.textMuted,
          size: 26,
        ),
      ),
    );
  }
}
