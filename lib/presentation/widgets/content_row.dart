import 'package:daniewatch_app/core/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/responsive.dart';
import '../../domain/models/manifest_item.dart';
import '../providers/manifest_provider.dart';
import 'movie_card.dart';

/// Horizontal scrolling content row used on home screen.
/// Supports infinite horizontal pagination as user swipes towards the end.
class ContentRow extends ConsumerStatefulWidget {
  final List<ManifestItem> items;
  final bool isRanked;
  final String? categorySlug;

  const ContentRow({
    super.key,
    required this.items,
    this.isRanked = false,
    this.categorySlug,
  });

  @override
  ConsumerState<ContentRow> createState() => _ContentRowState();
}

class _ContentRowState extends ConsumerState<ContentRow> {
  final ScrollController _scrollController = ScrollController();

  List<ManifestItem>? _lastRawRef;
  List<ManifestItem> _cachedDisplayItems = const [];

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  List<ManifestItem> _dedupItems(List<ManifestItem> rawItems) {
    if (identical(rawItems, _lastRawRef)) {
      return _cachedDisplayItems;
    }
    final List<ManifestItem> displayItems = [];
    final seenIds = <int>{};
    final seenTitles = <String>{};
    for (final item in rawItems) {
      final cleanTitle =
          ManifestItem.cleanPostTitle(item.title).toLowerCase().trim();
      if (seenIds.contains(item.id) ||
          (cleanTitle.isNotEmpty && seenTitles.contains(cleanTitle))) {
        continue;
      }
      seenIds.add(item.id);
      if (cleanTitle.isNotEmpty) seenTitles.add(cleanTitle);
      displayItems.add(item);
    }
    _lastRawRef = rawItems;
    _cachedDisplayItems = displayItems;
    return displayItems;
  }

  void _onScroll() {
    final slug = widget.categorySlug;
    if (slug == null || !_scrollController.hasClients) return;

    final maxScroll = _scrollController.position.maxScrollExtent;
    final currentScroll = _scrollController.position.pixels;

    if (currentScroll >= maxScroll - 350) {
      final pag = ref.read(paginatedCategoryProvider(slug)).valueOrNull;
      if (pag != null && (pag.isLoadingMore || !pag.hasMore)) return;
      ref.read(paginatedCategoryProvider(slug).notifier).loadNextPage();
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = Responsive(context);
    final rowHeight = r.h(265).clamp(200.0, 340.0);
    final cardWidth = r.w(145).clamp(110.0, 190.0);
    final leftPad =
        widget.isRanked ? r.w(48).clamp(36.0, 64.0) : r.w(16).clamp(12.0, 24.0);
    final rightPad = r.w(16).clamp(12.0, 24.0);
    final spacing =
        widget.isRanked ? r.w(42).clamp(30.0, 56.0) : r.w(12).clamp(8.0, 18.0);

    List<ManifestItem> rawItems = widget.items;
    bool isLoadingMore = false;

    if (widget.categorySlug != null) {
      final pagState = ref.watch(
        paginatedCategoryProvider(widget.categorySlug!).select(
          (asyncVal) => asyncVal.valueOrNull,
        ),
      );
      if (pagState != null && pagState.items.isNotEmpty) {
        rawItems = pagState.items;
        isLoadingMore = pagState.isLoadingMore;
      }
    }

    final displayItems = _dedupItems(rawItems);

    final bool showPlaceholders = displayItems.isEmpty;
    const int placeholderCount = 5;
    final totalCount = showPlaceholders
        ? placeholderCount
        : displayItems.length + (isLoadingMore ? 1 : 0);

    return SizedBox(
      height: rowHeight,
      child: ListView.separated(
        controller: _scrollController,
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        // PERF: Conservative horizontal pre-decode window to keep decoded bitmap
        // footprint low across 11 home rows on low-RAM Android devices.
        cacheExtent: 250,
        addRepaintBoundaries: true,
        addAutomaticKeepAlives: false,
        padding: EdgeInsets.only(
          left: leftPad,
          right: rightPad,
        ),
        itemCount: totalCount,
        separatorBuilder: (_, __) => SizedBox(width: spacing),
        itemBuilder: (context, index) {
          if (showPlaceholders) {
            return SizedBox(
              width: cardWidth,
              height: rowHeight - 44,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.rimSubtle, width: 1),
                ),
              ),
            );
          }

          if (index >= displayItems.length) {
            return const RepaintBoundary(
              child: Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: AppColors.primary,
                    ),
                  ),
                ),
              ),
            );
          }

          return MovieCard(
            key: ValueKey(displayItems[index].id),
            item: displayItems[index],
            width: cardWidth,
            height: rowHeight,
            rank: widget.isRanked ? index + 1 : null,
          );
        },
      ),
    );
  }
}
