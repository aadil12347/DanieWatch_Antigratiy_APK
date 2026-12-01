import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../../core/utils/responsive.dart';
import '../../../domain/models/manifest_item.dart';
import '../../providers/watchlist_provider.dart';
import '../../providers/search_provider.dart';
import '../../widgets/movie_card.dart';
import '../../widgets/empty_results_view.dart';
import '../../widgets/category_header.dart';
import '../../../core/utils/search_utils.dart';
import '../../providers/scroll_provider.dart';
import '../../widgets/morphing_search.dart';
import '../../../services/extraction/movie_site_scraper_service.dart';

class WatchlistScreen extends ConsumerStatefulWidget {
  const WatchlistScreen({super.key});

  @override
  ConsumerState<WatchlistScreen> createState() => _WatchlistScreenState();
}

class _WatchlistScreenState extends ConsumerState<WatchlistScreen> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _scrollController = ScrollController();
  late final ScrollControllerManager _scrollManager;
  late final StateController<bool> _searchFocusNotifier;

  @override
  void initState() {
    super.initState();
    _scrollManager = ref.read(scrollProvider);
    _searchFocusNotifier = ref.read(searchFocusProvider.notifier);
    final currentQuery = ref.read(searchProvider('watchlist')).query;
    if (currentQuery.isNotEmpty) {
      _searchController.text = currentQuery;
    }
    _searchFocus.addListener(_onFocusChange);

    // Auto-dismiss keyboard on scroll
    _scrollController.addListener(_onScroll);

    // Register the controller for Favorites tab (index 2)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _scrollManager.register(2, _scrollController);
      }
    });
  }

  void _onScroll() {
    if (_searchFocus.hasFocus) {
      _searchFocus.unfocus();
    }
  }

  void _onFocusChange() {
    if (mounted) {
      setState(() {});
      // Sync focus state to global provider
      _searchFocusNotifier.state = _searchFocus.hasFocus;
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollManager.unregister(2, _scrollController);
    _scrollController.dispose();
    _searchController.dispose();
    _searchFocus.removeListener(_onFocusChange);
    _searchFocus.dispose();
    super.dispose();
  }

  void _onSearchChanged(String query) {
    ref.read(searchProvider('watchlist').notifier).setLocalQuery(query);
  }

  @override
  Widget build(BuildContext context) {
    final watchlistAsync = ref.watch(watchlistProvider);
    final searchState = ref.watch(searchProvider('watchlist'));

    return Scaffold(
      backgroundColor: AppColors.background,
      resizeToAvoidBottomInset: false,
      body: SafeArea(
        child: GestureDetector(
          onTap: () => _searchFocus.unfocus(),
          child: Column(
            children: [
              // Fixed header — outside CustomScrollView to avoid
              // semantics.parentDataDirty assertion crash
              MorphingSearchHeaderRow(
                title: 'Favourites',
                searchController: _searchController,
                searchFocus: _searchFocus,
                onSearchChanged: _onSearchChanged,
                contextId: 'watchlist',
                showFilterButton: true,
              ),
              // Scrollable content
              Expanded(
                child: RefreshIndicator(
                  color: AppColors.primary,
                  backgroundColor: AppColors.surface,
                  onRefresh: () async {
                    ref.invalidate(watchlistProvider);
                    await ref.read(watchlistProvider.future);
                  },
                  child: CustomScrollView(
                    controller: _scrollController,
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      // Filter chips — scroll normally
                      const SliverToBoxAdapter(
                        child: CategoryFilterChips(contextId: 'watchlist'),
                      ),
                      // Content
                      ...watchlistAsync.when(
                        loading: () => [
                          const SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(
                              child: CircularProgressIndicator(color: AppColors.primary),
                            ),
                          ),
                        ],
                        error: (e, _) => [
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 32.0),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    const Icon(Icons.error_outline_rounded,
                                        color: AppColors.error, size: 48),
                                    const SizedBox(height: 16),
                                    const Text(
                                      'Unable to load favourites',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      '$e',
                                      style: const TextStyle(
                                        color: AppColors.textMuted,
                                        fontSize: 13,
                                      ),
                                      textAlign: TextAlign.center,
                                    ),
                                    const SizedBox(height: 16),
                                    TextButton.icon(
                                      onPressed: () => ref.invalidate(watchlistProvider),
                                      icon: const Icon(Icons.refresh_rounded, color: AppColors.primary),
                                      label: const Text(
                                        'Retry',
                                        style: TextStyle(color: AppColors.primary),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      data: (items) {
                        if (items.isEmpty) {
                          return [
                            const SliverFillRemaining(
                              hasScrollBody: false,
                              child: EmptyResultsView(
                                title: 'Your List is Empty',
                                message: "It seems that you haven't added any movies or shows to your list yet.",
                                icon: Icons.bookmark_border_rounded,
                              ),
                            ),
                          ];
                        }

                        // Map watchlist items to ManifestItems
                        final manifestItems = items.map((item) {
                          int? yr;
                          if (item.releaseDate != null && item.releaseDate!.isNotEmpty) {
                            final m = RegExp(r'\b(19\d\d|20\d\d)\b').firstMatch(item.releaseDate!);
                            if (m != null) yr = int.tryParse(m.group(1)!);
                          }
                          if (yr == null) {
                            final m = RegExp(r'\b(19\d\d|20\d\d)\b').firstMatch(item.title);
                            if (m != null) yr = int.tryParse(m.group(1)!);
                          }
                          if (yr == null) {
                            final cached = MovieSiteScraperService.instance.itemMap[item.tmdbId.toString()];
                            yr = cached?.displayYear ?? cached?.releaseYear;
                          }

                          return ManifestItem(
                            id: item.tmdbId,
                            mediaType: item.mediaType,
                            title: item.title,
                            posterUrl: item.posterPath,
                            releaseYear: yr,
                            releaseDate: item.releaseDate ?? (yr != null ? '$yr' : null),
                            voteAverage: item.voteAverage,
                          );
                        }).toList();

                        // Apply filters
                        final filteredItems = FilterUtils.getFilteredItems(
                          allItems: manifestItems,
                          searchState: searchState,
                          localSearchOnly: true,
                        );

                        if (filteredItems.isEmpty && (searchState.query.isNotEmpty || searchState.filters.hasActiveFilters)) {
                          return [
                            const SliverFillRemaining(
                              hasScrollBody: false,
                              child: EmptyResultsView(),
                            ),
                          ];
                        }

                        if (filteredItems.isEmpty) {
                          return [
                            const SliverFillRemaining(
                              hasScrollBody: false,
                              child: EmptyResultsView(
                                title: 'Your List is Empty',
                                message: "It seems that you haven't added any movies or shows to your list yet.",
                                icon: Icons.bookmark_border_rounded,
                              ),
                            ),
                          ];
                        }

                        return [
                          Builder(builder: (context) {
                            final r = Responsive(context);
                            final gridPad = r.w(28).clamp(16.0, 40.0);
                            final gridSpacing = r.w(28).clamp(16.0, 36.0);
                            return SliverPadding(
                              padding: EdgeInsets.fromLTRB(
                                  gridPad, r.h(12), gridPad, MediaQuery.paddingOf(context).bottom + r.h(100)),
                              sliver: SliverGrid(
                                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: r.gridColumns,
                                  childAspectRatio: 0.55,
                                  crossAxisSpacing: gridSpacing,
                                  mainAxisSpacing: gridSpacing,
                                ),
                                delegate: SliverChildBuilderDelegate(
                                  (context, index) {
                                    return MovieCard(
                                      key: ValueKey('fav_${filteredItems[index].mediaType}_${filteredItems[index].id}'),
                                      item: filteredItems[index],
                                    );
                                  },
                                  childCount: filteredItems.length,
                                ),
                              ),
                            );
                          }),
                        ];
                      },
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
}
