import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../../domain/models/entry.dart';
import '../../providers/actor_modal_provider.dart';
import 'details_styles.dart';

/// Smooth expandable synopsis with optional tagline and exact [TextPainter]
/// overflow detection so short descriptions never show an unnecessary toggle
/// and long descriptions expand/collapse cleanly without clipped text.
class DetailsSynopsisSection extends StatefulWidget {
  final String? tagline;
  final String? overview;

  const DetailsSynopsisSection({
    super.key,
    this.tagline,
    this.overview,
  });

  @override
  State<DetailsSynopsisSection> createState() => _DetailsSynopsisSectionState();
}

class _DetailsSynopsisSectionState extends State<DetailsSynopsisSection> {
  static const int _collapsedLines = 3;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final cleanOverview = widget.overview?.trim() ?? '';
    final cleanTagline = widget.tagline?.trim() ?? '';
    final showTagline = cleanTagline.isNotEmpty &&
        cleanTagline.toLowerCase() != cleanOverview.toLowerCase();

    if (cleanOverview.isEmpty && !showTagline) {
      return const SizedBox.shrink();
    }

    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);

    return RepaintBoundary(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showTagline) ...[
            Text(
              '“$cleanTagline”',
              style: DetailsStyles.tagline,
            ),
            if (cleanOverview.isNotEmpty) const SizedBox(height: 8),
          ],
          if (cleanOverview.isNotEmpty)
            LayoutBuilder(
              builder: (context, constraints) {
                final painter = TextPainter(
                  text: TextSpan(
                    text: cleanOverview,
                    style: DetailsStyles.synopsis,
                  ),
                  maxLines: _collapsedLines,
                  textDirection: direction,
                  textScaler: textScaler,
                )..layout(maxWidth: constraints.maxWidth);

                final exceeds = painter.didExceedMaxLines;
                painter.dispose();

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnimatedSize(
                      duration:
                          reduceMotion ? Duration.zero : AppMotion.normal,
                      curve: AppMotion.easeOut,
                      alignment: Alignment.topLeft,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: exceeds
                            ? () => setState(() => _expanded = !_expanded)
                            : null,
                        child: Text(
                          cleanOverview,
                          style: DetailsStyles.synopsis,
                          maxLines: (_expanded || !exceeds)
                              ? null
                              : _collapsedLines,
                          overflow: (_expanded || !exceeds)
                              ? TextOverflow.visible
                              : TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    if (exceeds) ...[
                      const SizedBox(height: 6),
                      DetailPressable(
                        scaleDown: 0.95,
                        onTap: () => setState(() => _expanded = !_expanded),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _expanded ? 'Show less' : 'Read more',
                                style: DetailsStyles.techBadgePrimary.copyWith(
                                  color: AppColors.primaryOnGlass,
                                  fontSize: 12.5,
                                ),
                              ),
                              const SizedBox(width: 3),
                              Icon(
                                _expanded
                                    ? Icons.keyboard_arrow_up_rounded
                                    : Icons.keyboard_arrow_down_rounded,
                                size: 16,
                                color: AppColors.primaryOnGlass,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
        ],
      ),
    );
  }
}

/// Virtualized Horizontal Cast Rail with subtle 1px optical rims,
/// `memCacheWidth` portrait decoding, and clean monogram fallback avatars.
class DetailsCastSection extends ConsumerWidget {
  final List<CastMember> cast;
  final double horizontalPadding;

  const DetailsCastSection({
    super.key,
    required this.cast,
    required this.horizontalPadding,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (cast.isEmpty) return const SizedBox.shrink();

    return RepaintBoundary(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
            child: Row(
              children: [
                Text('Cast', style: DetailsStyles.sectionTitle),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: AppColors.rimSubtle),
                  ),
                  child: Text(
                    '${cast.length}',
                    style: DetailsStyles.sectionCount,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 146,
            child: ListView.builder(
              physics: const ClampingScrollPhysics(),
              scrollDirection: Axis.horizontal,
              cacheExtent: 300,
              addAutomaticKeepAlives: false,
              padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
              itemCount: cast.length,
              itemBuilder: (context, index) {
                final actor = cast[index];
                return Padding(
                  padding: EdgeInsets.only(
                    right: index < cast.length - 1 ? 11 : 0,
                  ),
                  child: _CastMemberCard(
                    actor: actor,
                    onTap: () {
                      ref.read(actorModalProvider.notifier).state =
                          ActorModalState(
                        isOpen: true,
                        actorId: actor.id,
                        actorName: actor.name,
                        characterName: actor.character,
                        profilePath: actor.profilePath,
                      );
                    },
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

class _CastMemberCard extends StatelessWidget {
  final CastMember actor;
  final VoidCallback onTap;

  const _CastMemberCard({
    required this.actor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final profilePath = actor.profilePath;
    final String? imageUrl = (profilePath != null && profilePath.isNotEmpty)
        ? (profilePath.startsWith('http')
            ? profilePath
            : 'https://image.tmdb.org/t/p/w185$profilePath')
        : null;

    return DetailPressable(
      scaleDown: 0.95,
      onTap: onTap,
      child: SizedBox(
        width: 80,
        child: Column(
          children: [
            Container(
              width: 80,
              height: 98,
              decoration: BoxDecoration(
                color: AppColors.surfaceElevated,
                borderRadius: BorderRadius.circular(14),
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.rimSubtle, width: 1),
              ),
              clipBehavior: Clip.antiAlias,
              child: imageUrl != null
                  ? CachedNetworkImage(
                      imageUrl: imageUrl,
                      fit: BoxFit.cover,
                      memCacheWidth: 180,
                      fadeInDuration: const Duration(milliseconds: 150),
                      placeholder: (_, __) => _FallbackActorAvatar(
                        name: actor.name,
                      ),
                      errorWidget: (_, __, ___) => _FallbackActorAvatar(
                        name: actor.name,
                      ),
                    )
                  : _FallbackActorAvatar(name: actor.name),
            ),
            const SizedBox(height: 6),
            Text(
              actor.name,
              style: DetailsStyles.castName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
            ),
            if (actor.character != null &&
                actor.character!.trim().isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                actor.character!,
                style: DetailsStyles.castCharacter,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _FallbackActorAvatar extends StatelessWidget {
  final String name;

  const _FallbackActorAvatar({required this.name});

  @override
  Widget build(BuildContext context) {
    final initials = DetailsStyles.initialsFor(name);
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF22222C),
            Color(0xFF15151C),
          ],
        ),
      ),
      child: Center(
        child: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.05),
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.rimSubtle),
          ),
          alignment: Alignment.center,
          child: Text(
            initials,
            style: DetailsStyles.techBadgePrimary.copyWith(
              color: AppColors.textSecondary,
              fontSize: 13,
            ),
          ),
        ),
      ),
    );
  }
}
