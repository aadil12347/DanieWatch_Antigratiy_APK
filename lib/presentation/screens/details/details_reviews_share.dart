import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../../core/services/deep_link_service.dart';
import '../../../core/utils/toast_utils.dart';
import '../../../domain/models/content_detail.dart';
import '../../providers/detail_provider.dart';
import 'details_styles.dart';

/// Builds virtualized `SliverList.builder` for TMDB/User Reviews.
List<Widget> buildReviewsSlivers({
  required WidgetRef ref,
  required DetailParams params,
  required double horizontalPadding,
  required Widget Function(IconData icon, String message, {VoidCallback? onRetry})
      emptyBuilder,
}) {
  final reviewsAsync = ref.watch(reviewsProvider(params));
  return reviewsAsync.when(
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
            Icons.error_outline_rounded,
            'Could not load reviews',
            onRetry: () => ref.invalidate(reviewsProvider(params)),
          ),
        ),
      ),
    ],
    data: (reviews) {
      if (reviews.isEmpty) {
        return [
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
            sliver: SliverToBoxAdapter(
              child: emptyBuilder(
                Icons.rate_review_outlined,
                'No reviews yet for this title',
              ),
            ),
          ),
        ];
      }

      return [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
          sliver: SliverList.builder(
            itemCount: reviews.length,
            itemBuilder: (context, index) {
              return RepaintBoundary(
                child: _ReviewItemCard(review: reviews[index]),
              );
            },
          ),
        ),
      ];
    },
  );
}

class _ReviewItemCard extends StatefulWidget {
  final ReviewItem review;

  const _ReviewItemCard({required this.review});

  @override
  State<_ReviewItemCard> createState() => _ReviewItemCardState();
}

class _ReviewItemCardState extends State<_ReviewItemCard> {
  bool _isExpanded = false;

  String? _resolveAvatarUrl(String? rawPath) {
    if (rawPath == null || rawPath.isEmpty) return null;
    if (rawPath.startsWith('/http')) return rawPath.substring(1);
    if (rawPath.startsWith('http')) return rawPath;
    if (rawPath.startsWith('/')) return 'https://image.tmdb.org/t/p/w185$rawPath';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final review = widget.review;
    final avatarUrl = _resolveAvatarUrl(review.authorAvatarPath);

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.rimSubtle, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.rimSubtle),
                ),
                clipBehavior: Clip.antiAlias,
                child: avatarUrl != null
                    ? CachedNetworkImage(
                        imageUrl: avatarUrl,
                        fit: BoxFit.cover,
                        memCacheWidth: 80,
                        errorWidget: (_, __, ___) =>
                            _buildAuthorInitials(review.author),
                      )
                    : _buildAuthorInitials(review.author),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      review.author,
                      style: DetailsStyles.secondaryCtaTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (review.createdAt != null &&
                        review.createdAt!.length >= 10) ...[
                      const SizedBox(height: 2),
                      Text(
                        review.createdAt!.substring(0, 10),
                        style: DetailsStyles.posterCardSub,
                      ),
                    ],
                  ],
                ),
              ),
              if (review.rating != null && review.rating! > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3.5,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.ratingMid.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: AppColors.ratingMid.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.star_rounded,
                        color: AppColors.ratingMid,
                        size: 13,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        '${review.rating!.toStringAsFixed(0)}/10',
                        style: DetailsStyles.techBadgePrimary,
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            review.content,
            maxLines: _isExpanded ? null : 4,
            overflow: _isExpanded ? TextOverflow.visible : TextOverflow.ellipsis,
            style: DetailsStyles.synopsis.copyWith(fontSize: 13.5),
          ),
          if (review.content.length > 200) ...[
            const SizedBox(height: 8),
            DetailPressable(
              scaleDown: 0.96,
              onTap: () => setState(() => _isExpanded = !_isExpanded),
              child: Text(
                _isExpanded ? 'Show less' : 'Read full review',
                style: DetailsStyles.techBadgePrimary.copyWith(
                  color: AppColors.primaryOnGlass,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAuthorInitials(String author) {
    return Center(
      child: Text(
        DetailsStyles.initialsFor(author),
        style: DetailsStyles.techBadgePrimary.copyWith(
          color: AppColors.primaryOnGlass,
          fontSize: 12,
        ),
      ),
    );
  }
}

/// Share card displayed inside the Share tab.
class DetailsShareTabCard extends StatelessWidget {
  final ContentDetail content;
  final String? shareYear;

  const DetailsShareTabCard({
    super.key,
    required this.content,
    this.shareYear,
  });

  @override
  Widget build(BuildContext context) {
    final mediaType = content.isTv ? 'tv' : 'movie';
    final deepLink = DeepLinkService.buildShareLink(mediaType, content.id);
    final typeLabel = content.isTv ? 'Series' : 'Movie';
    final yearSuffix = shareYear != null ? ' ($shareYear)' : '';
    final shareText = '${content.title}$yearSuffix\n$typeLabel\n$deepLink';

    final posterUrl = (content.posterUrl != null && content.posterUrl!.isNotEmpty)
        ? (content.posterUrl!.startsWith('http')
            ? content.posterUrl!
            : 'https://image.tmdb.org/t/p/w200${content.posterUrl}')
        : null;

    return RepaintBoundary(
      child: Container(
        margin: const EdgeInsets.only(top: 6),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppColors.rimSubtle, width: 1),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Container(
                    width: 56,
                    height: 82,
                    decoration: BoxDecoration(
                      color: AppColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(11),
                    ),
                    foregroundDecoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: AppColors.rimSubtle),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: posterUrl != null
                        ? CachedNetworkImage(
                            imageUrl: posterUrl,
                            fit: BoxFit.cover,
                            memCacheWidth: 140,
                            errorWidget: (_, __, ___) => const Icon(
                              Icons.movie_outlined,
                              color: AppColors.textMuted,
                              size: 24,
                            ),
                          )
                        : const Icon(
                            Icons.movie_outlined,
                            color: AppColors.textMuted,
                            size: 24,
                          ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          content.cleanTitle,
                          style: DetailsStyles.episodeTitle.copyWith(
                            fontSize: 15.5,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Share this ${content.isTv ? 'series' : 'movie'} with friends',
                          style: DetailsStyles.episodeSubMeta.copyWith(
                            fontSize: 12.5,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          deepLink,
                          style: DetailsStyles.posterCardSub.copyWith(
                            color: AppColors.secondary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Container(
              height: 1,
              margin: const EdgeInsets.symmetric(horizontal: 16),
              color: AppColors.divider,
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: DetailPressable(
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: deepLink));
                        CustomToast.show(
                          context,
                          'Link copied!',
                          type: ToastType.success,
                          icon: Icons.check_rounded,
                        );
                      },
                      child: Container(
                        height: 44,
                        decoration: BoxDecoration(
                          color: AppColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppColors.rimMedium),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(
                              Icons.link_rounded,
                              color: AppColors.textPrimary,
                              size: 18,
                            ),
                            const SizedBox(width: 7),
                            Text(
                              'Copy Link',
                              style: DetailsStyles.secondaryCtaTitle.copyWith(
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DetailPressable(
                      onTap: () => SharePlus.instance.share(
                        ShareParams(text: shareText),
                      ),
                      child: Container(
                        height: 44,
                        decoration: BoxDecoration(
                          color: AppColors.primary,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(
                              Icons.share_rounded,
                              color: Colors.white,
                              size: 17,
                            ),
                            const SizedBox(width: 7),
                            Text(
                              'Share Now',
                              style: DetailsStyles.secondaryCtaTitle.copyWith(
                                color: Colors.white,
                                fontSize: 13,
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
          ],
        ),
      ),
    );
  }
}
