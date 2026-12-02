import 'package:daniewatch_app/core/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/utils/responsive.dart';
import '../../../core/utils/search_utils.dart';
import '../../../domain/models/manifest_item.dart';
import '../../../services/extraction/movie_site_scraper_service.dart';
import '../../providers/manifest_provider.dart';
import '../../providers/scroll_provider.dart';
import '../../providers/search_provider.dart';
import '../../widgets/category_header.dart';
import '../../widgets/empty_results_view.dart';
import '../../widgets/movie_card.dart';
import '../../widgets/page_drawer_scrubber.dart';
import '../../widgets/shimmer_loading.dart';
import '../../widgets/top_navbar.dart';

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen>
    with TickerProviderStateMixin {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _outerScrollController = ScrollController();
  late final ScrollControllerManager _scrollManager;
  late final StateController<bool> _searchFocusNotifier;

  late TabController _tabController;

  bool _isProgrammatic = false;
  int _lastSyncedTabIndex = 0;
  bool _hasSearchText = false;

  List<String> _recentSearches = [];

  @override
  void initState() {
    super.initState();
    _scrollManager = ref.read(scrollProvider);
    _searchFocusNotifier = ref.read(searchFocusProvider.notifier);

    _loadRecentSearches();

    _tabController = TabController(
      length: TopNavbar.items.length,
      vsync: this,
      initialIndex: 0,
      animationDuration: const Duration(milliseconds: 300),
    );

    _tabController.addListener(_onTabChanged);

    final currentQuery = ref.read(searchProvider('explore')).query;
    if (currentQuery.isNotEmpty) {
      _searchController.text = currentQuery;
      _hasSearchText = currentQuery.trim().isNotEmpty;
    }
    _searchFocus.addListener(_onFocusChange);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollManager.register(1, _outerScrollController);
      _syncTabToFiltersOnce();
    });
  }

  Future<void> _loadRecentSearches() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList('recent_searches_list') ?? [];
      if (mounted) {
        setState(() {
          _recentSearches = list;
        });
      }
    } catch (_) {}
  }

  Future<void> _saveRecentSearch(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList('recent_searches_list') ?? [];
      list.remove(q);
      list.insert(0, q);
      final capped = list.take(6).toList();
      await prefs.setStringList('recent_searches_list', capped);
      if (mounted) {
        setState(() {
          _recentSearches = capped;
        });
      }
    } catch (_) {}
  }

  Future<void> _removeRecentSearch(String query) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList('recent_searches_list') ?? [];
      list.remove(query);
      await prefs.setStringList('recent_searches_list', list);
      if (mounted) {
        setState(() {
          _recentSearches = list;
        });
      }
    } catch (_) {}
  }

  Future<void> _clearAllRecentSearches() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('recent_searches_list');
      if (mounted) {
        setState(() {
          _recentSearches = [];
        });
      }
    } catch (_) {}
  }

  void _syncTabToFiltersOnce() {
    final searchState = ref.read(searchProvider('explore'));
    final cats = searchState.filters.categories;
    int targetIndex = 0;

    if (cats.isNotEmpty) {
      var cat = cats.first;
      if (cat == 'K-Drama') cat = 'Korean';
      final idx = TopNavbar.items.indexOf(cat);
      if (idx >= 0) targetIndex = idx;
    } else if (searchState.filters.genres.isNotEmpty) {
      final g = searchState.filters.genres.first;
      final idx = TopNavbar.items.indexOf(g);
      if (idx >= 0) targetIndex = idx;
    }

    if (_tabController.index != targetIndex) {
      _isProgrammatic = true;
      _tabController.animateTo(targetIndex);
      _lastSyncedTabIndex = targetIndex;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _isProgrammatic = false;
      });
    }
  }

  void _onTabChanged() {
    if (_isProgrammatic) return;

    final newIndex = _tabController.index;
    if (!_tabController.indexIsChanging) {
      if (newIndex != _lastSyncedTabIndex) {
        _lastSyncedTabIndex = newIndex;
        if (mounted) setState(() {});
        _syncFiltersToTab(newIndex);
      }
    } else {
      if ((newIndex == 0 && _lastSyncedTabIndex != 0) ||
          (newIndex != 0 && _lastSyncedTabIndex == 0)) {
        if (mounted) setState(() {});
      }
    }
  }

  void _syncFiltersToTab(int index) {
    final label = TopNavbar.items[index];
    ref.read(searchProvider('explore').notifier).setNavCategory(label);
  }

  void _onFocusChange() {
    if (mounted) {
      setState(() {});
      _searchFocusNotifier.state = _searchFocus.hasFocus;
    }
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    _searchController.dispose();
    _searchFocus.removeListener(_onFocusChange);
    _searchFocus.dispose();
    _scrollManager.unregister(1, _outerScrollController);
    _outerScrollController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String query, {bool immediate = false}) {
    final nextHasText = query.trim().isNotEmpty;
    if (nextHasText && _tabController.index != 0) {
      _isProgrammatic = true;
      _tabController.animateTo(0);
      _lastSyncedTabIndex = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _isProgrammatic = false;
      });
    }
    if (nextHasText != _hasSearchText && mounted) {
      setState(() {
        _hasSearchText = nextHasText;
      });
    }
    ref
        .read(searchProvider('explore').notifier)
        .search(query, immediate: immediate);
  }

  Widget _buildDedicatedSearchBar(Responsive r) {
    final isActive = _searchFocus.hasFocus;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 10),
      child: RepaintBoundary(
        child: AnimatedContainer(
          duration: AppMotion.normal,
          curve: AppMotion.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          decoration: BoxDecoration(
            color: isActive ? AppColors.surfaceElevated : AppColors.surface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: isActive ? AppColors.primary : AppColors.rimSubtle,
              width: isActive ? 1.4 : 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.32),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
              if (isActive)
                BoxShadow(
                  color: AppColors.primary.withValues(alpha: 0.22),
                  blurRadius: 16,
                  spreadRadius: -2,
                ),
            ],
          ),
          child: Row(
            children: [
              const SizedBox(width: 12),
              Icon(
                Icons.search_rounded,
                color: isActive
                    ? AppColors.primaryOnGlass
                    : AppColors.textSecondary,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _searchController,
                  focusNode: _searchFocus,
                  textAlignVertical: TextAlignVertical.center,
                  style: GoogleFonts.inter(
                    color: AppColors.textPrimary,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Search movies & series…',
                    hintStyle: GoogleFonts.inter(
                      color: AppColors.textMuted,
                      fontSize: 14,
                      fontWeight: FontWeight.w400,
                    ),
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 11),
                  ),
                  textInputAction: TextInputAction.search,
                  onSubmitted: (val) {
                    _saveRecentSearch(val);
                    _onSearchChanged(val, immediate: true);
                    _searchFocus.unfocus();
                  },
                  onChanged: _onSearchChanged,
                ),
              ),
              // Scoped trailing icon listener so typing never rebuilds TabBarView
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _searchController,
                builder: (context, value, _) {
                  if (value.text.isNotEmpty) {
                    return GestureDetector(
                      onTap: () {
                        _searchController.clear();
                        _onSearchChanged('', immediate: true);
                      },
                      behavior: HitTestBehavior.opaque,
                      child: Container(
                        margin: const EdgeInsets.only(right: 2),
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.08),
                          shape: BoxShape.circle,
                          border: Border.all(color: AppColors.rimSubtle),
                        ),
                        child: const Icon(
                          Icons.close_rounded,
                          color: AppColors.textPrimary,
                          size: 16,
                        ),
                      ),
                    );
                  }
                  return GestureDetector(
                    onTap: () {
                      final q = _searchController.text.trim();
                      if (q.isNotEmpty) {
                        _saveRecentSearch(q);
                        _onSearchChanged(q, immediate: true);
                        _searchFocus.unfocus();
                      }
                    },
                    behavior: HitTestBehavior.opaque,
                    child: Container(
                      margin: const EdgeInsets.only(right: 2),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 15,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xFFFF3846), AppColors.primary],
                        ),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.22),
                        ),
                      ),
                      child: const Icon(
                        Icons.search_rounded,
                        color: Colors.white,
                        size: 18,
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = Responsive(context);

    ref.listen(
      searchProvider('explore').select((s) => s.filters),
      (previous, next) {
        if (previous != next) {
          _syncTabToFiltersOnce();
        }
      },
    );

    final isSearchTab = _tabController.index == 0;
    final bool isSearchActive =
        isSearchTab && (_searchFocus.hasFocus || _hasSearchText);

    return PopScope(
      canPop: !isSearchActive,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && isSearchActive) {
          _searchController.clear();
          _onSearchChanged('');
          _searchFocus.unfocus();
        }
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          child: GestureDetector(
            onTap: () => _searchFocus.unfocus(),
            child: Stack(
              children: [
                Column(
                  children: [
                    TopNavbar(
                      tabController: _tabController,
                      onTabReselected: (index) {
                        final label = TopNavbar.items[index];
                        if (label == 'Search') {
                          final query = _searchController.text.trim();
                          if (query.isNotEmpty) {
                            ref
                                .read(searchProvider('explore').notifier)
                                .refreshSearch();
                          } else {
                            ref
                                .read(paginatedCategoryProvider('explore').notifier)
                                .refresh(forceRefresh: true);
                          }
                        } else {
                          final slug = categoryLabelToSlug(label);
                          ref
                              .read(paginatedCategoryProvider(slug).notifier)
                              .refresh(forceRefresh: true);
                        }
                      },
                    ),
                    Expanded(
                      child: NestedScrollView(
                        controller: _outerScrollController,
                        headerSliverBuilder: (context, innerBoxIsScrolled) => [
                          if (isSearchTab)
                            SliverToBoxAdapter(
                              child: _buildDedicatedSearchBar(r),
                            ),
                          if (!isSearchTab || _hasSearchText)
                            const SliverToBoxAdapter(
                              child: CategoryFilterChips(),
                            ),
                          const SliverToBoxAdapter(
                            child: SizedBox(height: 6),
                          ),
                        ],
                        body: TabBarView(
                          controller: _tabController,
                          physics: const BouncingScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(),
                          ),
                          children: TopNavbar.items.map((label) {
                            return _CategoryPage(
                              key: PageStorageKey('cat_$label'),
                              categoryLabel: label,
                              searchController: _searchController,
                              searchFocus: _searchFocus,
                              onSearchChanged: _onSearchChanged,
                              recentSearches: _recentSearches,
                              onSaveRecentSearch: _saveRecentSearch,
                              onRemoveRecentSearch: _removeRecentSearch,
                              onClearAllRecentSearches: _clearAllRecentSearches,
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                  ],
                ),

                // Fast page scrubber watching ONLY currentPage via .select
                // Only visible on Explore's non-Search category tabs while this branch is active.
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  width: 48,
                  child: ListenableBuilder(
                    listenable: _tabController,
                    builder: (context, _) {
                      final isBranchActive =
                          TickerMode.valuesOf(context).enabled;
                      if (!isBranchActive || _tabController.index == 0) {
                        return const SizedBox.shrink();
                      }

                      final activeLabel = TopNavbar.items[_tabController.index];
                      final slug = categoryLabelToSlug(activeLabel);
                      final totalPages =
                          MovieSiteScraperService.instance.getTotalPages(slug);

                      if (totalPages <= 1) {
                        return const SizedBox.shrink();
                      }

                      return Consumer(
                        builder: (context, ref, _) {
                          final currentPage = ref.watch(
                            paginatedCategoryProvider(slug).select(
                              (asyncVal) =>
                                  asyncVal.valueOrNull?.currentPage ?? 1,
                            ),
                          );

                          return RepaintBoundary(
                            child: PageDrawerScrubber(
                              key: ValueKey('scrubber_$slug'),
                              isVisible: isBranchActive &&
                                  _tabController.index != 0,
                              totalPages: totalPages,
                              currentPage: currentPage,
                              onPageSelected: (selectedPage) {
                                ref
                                    .read(paginatedCategoryProvider(slug)
                                        .notifier)
                                    .jumpToPage(selectedPage);
                              },
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CategoryPage extends ConsumerStatefulWidget {
  final String categoryLabel;
  final TextEditingController searchController;
  final FocusNode searchFocus;
  final void Function(String query, {bool immediate}) onSearchChanged;
  final List<String> recentSearches;
  final Function(String) onSaveRecentSearch;
  final Function(String) onRemoveRecentSearch;
  final VoidCallback onClearAllRecentSearches;

  const _CategoryPage({
    super.key,
    required this.categoryLabel,
    required this.searchController,
    required this.searchFocus,
    required this.onSearchChanged,
    required this.recentSearches,
    required this.onSaveRecentSearch,
    required this.onRemoveRecentSearch,
    required this.onClearAllRecentSearches,
  });

  @override
  ConsumerState<_CategoryPage> createState() => _CategoryPageState();
}

class _CategoryPageState extends ConsumerState<_CategoryPage> {
  late final ScrollController _scrollController;
  late final ScrollControllerManager _scrollManager;

  // Memoized filter cache to avoid re-running FilterUtils on every scroll frame
  List<ManifestItem>? _lastRawItemsRef;
  SearchFilters? _lastFilters;
  String? _lastNavCat;
  List<ManifestItem> _cachedFilteredItems = const [];

  String get _slug => categoryLabelToSlug(widget.categoryLabel);

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _scrollManager = ref.read(scrollProvider);
    if (widget.categoryLabel != 'Search') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _scrollManager.register(1, _scrollController);
          ref
              .read(paginatedCategoryProvider(_slug).notifier)
              .ensureInitialized();
        }
      });
    }
  }

  @override
  void dispose() {
    _scrollManager.unregister(1, _scrollController);
    _scrollController.dispose();
    super.dispose();
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification) {
      final metrics = notification.metrics;
      if (metrics.pixels >= metrics.maxScrollExtent - 600 &&
          notification.scrollDelta != null &&
          notification.scrollDelta! > 0) {
        ref.read(paginatedCategoryProvider(_slug).notifier).loadNextPage();
      }
      if (metrics.pixels <= 180 &&
          notification.scrollDelta != null &&
          notification.scrollDelta! < 0) {
        ref.read(paginatedCategoryProvider(_slug).notifier).loadPreviousPage();
      }
    } else if (notification is OverscrollNotification &&
        notification.overscroll < 0) {
      ref.read(paginatedCategoryProvider(_slug).notifier).loadPreviousPage();
    }
    return false;
  }

  List<ManifestItem> _resolveFilteredItems(
    List<ManifestItem> effectiveItems,
    SearchState searchState,
  ) {
    if (identical(effectiveItems, _lastRawItemsRef) &&
        _lastFilters == searchState.filters &&
        _lastNavCat == searchState.navCategory) {
      return _cachedFilteredItems;
    }

    String? enforceCategory;
    const categoryPages = {
      'Action',
      'Korean',
      'K-Drama',
      'Chinese',
      'Anime',
      'Comedy',
      'Thriller',
      'Horror',
      'Sci-Fi',
      'Romance',
      'Indian',
      'Bollywood',
      'Hollywood',
      'Punjabi',
      'Pakistani',
      'Dual Audio',
      'Adventure',
      'Crime',
      'Drama',
      'Mystery',
      'Fantasy',
      'Animation',
    };
    final filterCat = searchState.filters.categories;
    if (filterCat.isNotEmpty && categoryPages.contains(filterCat.first)) {
      enforceCategory = filterCat.first;
    }

    final filtered = FilterUtils.getFilteredItems(
      allItems: effectiveItems,
      searchState: searchState,
      enforceCategory: enforceCategory,
    );
    _lastRawItemsRef = effectiveItems;
    _lastFilters = searchState.filters;
    _lastNavCat = searchState.navCategory;
    _cachedFilteredItems = filtered;
    return filtered;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.categoryLabel == 'Search') {
      final searchState = ref.watch(searchProvider('explore'));
      final hasSearch = searchState.query.trim().isNotEmpty;

      if (searchState.isSearching && searchState.results.isEmpty) {
        return CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          cacheExtent: 250,
          slivers: [_buildShimmerGrid()],
        );
      }

      if (!hasSearch) {
        return RefreshIndicator(
          color: AppColors.primary,
          backgroundColor: AppColors.surface,
          displacement: 20,
          onRefresh: () async {
            await ref
                .read(paginatedCategoryProvider('explore').notifier)
                .refresh(forceRefresh: true);
          },
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverFillRemaining(
                hasScrollBody: false,
                child: _SearchLandingView(
                  recentSearches: widget.recentSearches,
                  onTagSelected: (tag) {
                    widget.searchController.text = tag;
                    widget.onSearchChanged(tag, immediate: true);
                    widget.onSaveRecentSearch(tag);
                  },
                  onRemoveRecent: widget.onRemoveRecentSearch,
                  onClearAll: widget.onClearAllRecentSearches,
                ),
              ),
            ],
          ),
        );
      }

      if (searchState.results.isEmpty) {
        return RefreshIndicator(
          color: AppColors.primary,
          backgroundColor: AppColors.surface,
          displacement: 20,
          onRefresh: () =>
              ref.read(searchProvider('explore').notifier).refreshSearch(),
          child: const CustomScrollView(
            physics: AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyResultsView(),
              ),
            ],
          ),
        );
      }

      return RefreshIndicator(
        color: AppColors.primary,
        backgroundColor: AppColors.surface,
        displacement: 20,
        onRefresh: () =>
            ref.read(searchProvider('explore').notifier).refreshSearch(),
        child: CustomScrollView(
          key: const PageStorageKey('scroll_search_results'),
          physics: const AlwaysScrollableScrollPhysics(),
          cacheExtent: 300,
          slivers: [
            _buildResultsGrid(searchState.results),
          ],
        ),
      );
    }

    final paginatedState = ref.watch(paginatedCategoryProvider(_slug));

    ref.listen<AsyncValue<PaginatedCategoryState>>(
      paginatedCategoryProvider(_slug),
      (previous, next) {
        final prevVal = previous?.valueOrNull;
        final nextVal = next.valueOrNull;

        if (nextVal != null && nextVal.items.isNotEmpty) {
          final justFinishedJump =
              prevVal != null && prevVal.isJumping && !nextVal.isJumping;

          if (justFinishedJump) {
            if (nextVal.scrollToBottomOnLoad) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (_scrollController.hasClients) {
                  _scrollController
                      .jumpTo(_scrollController.position.maxScrollExtent);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (_scrollController.hasClients) {
                      _scrollController
                          .jumpTo(_scrollController.position.maxScrollExtent);
                    }
                  });
                }
              });
            } else {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (_scrollController.hasClients) {
                  _scrollController.jumpTo(0.0);
                }
              });
            }
          }
        }
      },
    );

    final isSearching =
        ref.watch(searchProvider('explore').select((s) => s.isSearching));
    final hasUserFilters = ref.watch(searchProvider('explore').select((s) {
      final f = s.filters;
      return f.regions.isNotEmpty ||
          f.originalLanguages.isNotEmpty ||
          f.genres.isNotEmpty ||
          f.years.isNotEmpty ||
          f.sortBy != 'Popularity' ||
          f.categories
              .any((c) => c != s.navCategory && c != widget.categoryLabel);
    }));

    return paginatedState.when(
      loading: () {
        return CustomScrollView(
          key: PageStorageKey('scroll_${widget.categoryLabel}'),
          physics: const AlwaysScrollableScrollPhysics(),
          cacheExtent: 250,
          slivers: [_buildShimmerGrid()],
        );
      },
      error: (err, _) {
        return RefreshIndicator(
          color: AppColors.primary,
          backgroundColor: AppColors.surface,
          displacement: 20,
          onRefresh: () async {
            await ref
                .read(paginatedCategoryProvider(_slug).notifier)
                .refresh(forceRefresh: true);
          },
          child: CustomScrollView(
            key: PageStorageKey('scroll_${widget.categoryLabel}'),
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Center(
                    child: Text(
                      'Unable to load items: $err\nPull down to retry',
                      textAlign: TextAlign.center,
                      style:
                          TextStyle(color: Colors.white.withValues(alpha: 0.5)),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
      data: (pagState) {
        final effectiveItems = pagState.items;

        final List<ManifestItem> itemsToDisplay;
        if (hasUserFilters) {
          final searchState = ref.watch(searchProvider('explore'));
          itemsToDisplay = _resolveFilteredItems(effectiveItems, searchState);
        } else {
          itemsToDisplay = effectiveItems;
        }

        return RefreshIndicator(
          color: AppColors.primary,
          backgroundColor: AppColors.surface,
          displacement: 20,
          onRefresh: () async {
            await ref
                .read(paginatedCategoryProvider(_slug).notifier)
                .refresh(forceRefresh: true);
          },
          child: NotificationListener<ScrollNotification>(
            onNotification: _onScrollNotification,
            child: CustomScrollView(
              key: PageStorageKey('scroll_${widget.categoryLabel}'),
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              cacheExtent: 300,
              slivers: _buildContentSlivers(
                isSearching,
                hasUserFilters,
                itemsToDisplay,
                pagState,
              ),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _buildContentSlivers(
    bool isSearching,
    bool showResults,
    List<ManifestItem> itemsToDisplay,
    PaginatedCategoryState pagState,
  ) {
    if (isSearching && itemsToDisplay.isEmpty) {
      return [_buildShimmerGrid()];
    }

    if (showResults && itemsToDisplay.isEmpty) {
      return [
        const SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyResultsView(),
        ),
      ];
    }

    if (showResults && itemsToDisplay.isNotEmpty) {
      return [_buildResultsGrid(itemsToDisplay)];
    }

    if (itemsToDisplay.isEmpty) {
      if (pagState.isLoadingMore) {
        return [_buildShimmerGrid()];
      }
      return [
        const SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyResultsView(),
        ),
      ];
    }

    return [
      if (pagState.isLoadingPrevious)
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: AppColors.primary,
                ),
              ),
            ),
          ),
        ),
      if (pagState.isJumping)
        SliverToBoxAdapter(
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(20),
              border:
                  Border.all(color: AppColors.primary.withValues(alpha: 0.35)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  'Loading Page ${pagState.targetPage ?? pagState.currentPage}',
                  style: GoogleFonts.inter(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      _buildResultsGrid(itemsToDisplay),
      if (pagState.isLoadingMore && !pagState.isJumping)
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(
              child: SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: AppColors.primary,
                ),
              ),
            ),
          ),
        ),
      if (!pagState.hasMore &&
          itemsToDisplay.isNotEmpty &&
          !pagState.isLoadingMore &&
          !pagState.isJumping)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 24),
            child: Center(
              child: Text(
                'You\'ve reached the end',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.3),
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
    ];
  }

  Widget _buildResultsGrid(List<ManifestItem> items) {
    final r = Responsive(context);
    final gridPad = r.w(28).clamp(16.0, 40.0);
    final gridSpacing = r.w(28).clamp(16.0, 36.0);
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        gridPad,
        r.h(4),
        gridPad,
        MediaQuery.paddingOf(context).bottom + r.h(100),
      ),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: r.gridColumns,
          childAspectRatio: 0.55,
          crossAxisSpacing: gridSpacing,
          mainAxisSpacing: gridSpacing,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, idx) {
            return MovieCard(
              key: ValueKey('result_${items[idx].mediaType}_${items[idx].id}'),
              item: items[idx],
              onTap: () {
                widget.onSaveRecentSearch(widget.searchController.text);
                context.push('/details/${items[idx].mediaType}/${items[idx].id}');
              },
            );
          },
          childCount: items.length,
          addAutomaticKeepAlives: false,
        ),
      ),
    );
  }

  Widget _buildShimmerGrid() {
    final r = Responsive(context);
    final gridPad = r.w(28).clamp(16.0, 40.0);
    final gridSpacing = r.w(28).clamp(16.0, 36.0);
    // Single shared ShimmerGroup controller instead of 9 per-card controllers!
    return SliverToBoxAdapter(
      child: RepaintBoundary(
        child: Padding(
          padding: EdgeInsets.fromLTRB(gridPad, r.h(4), gridPad, r.h(24)),
          child: ShimmerGroup(
            child: GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: r.gridColumns,
                childAspectRatio: 0.55,
                crossAxisSpacing: gridSpacing,
                mainAxisSpacing: gridSpacing,
              ),
              itemCount: 9,
              itemBuilder: (_, __) => const ShimmerBox(
                width: double.infinity,
                height: double.infinity,
                borderRadius: 16,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchLandingView extends StatelessWidget {
  final List<String> recentSearches;
  final ValueChanged<String> onTagSelected;
  final ValueChanged<String> onRemoveRecent;
  final VoidCallback onClearAll;

  const _SearchLandingView({
    required this.recentSearches,
    required this.onTagSelected,
    required this.onRemoveRecent,
    required this.onClearAll,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 84,
                height: 84,
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.rimSubtle, width: 1),
                ),
                alignment: Alignment.center,
                child: Container(
                  width: 58,
                  height: 58,
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.10),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: AppColors.primary.withValues(alpha: 0.22),
                      width: 1,
                    ),
                  ),
                  child: Icon(
                    Icons.search_rounded,
                    size: 28,
                    color: AppColors.primaryOnGlass.withValues(alpha: 0.85),
                  ),
                ),
              ),
              const SizedBox(height: 24),
              Text(
                'Search Movies & Series',
                textAlign: TextAlign.center,
                style: GoogleFonts.plusJakartaSans(
                  color: AppColors.textPrimary,
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4,
                ),
              ),
              if (recentSearches.isNotEmpty) ...[
                const SizedBox(height: 32),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'RECENT SEARCHES',
                        style: GoogleFonts.inter(
                          color: AppColors.textMuted,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.9,
                        ),
                      ),
                      GestureDetector(
                        onTap: onClearAll,
                        behavior: HitTestBehavior.opaque,
                        child: Text(
                          'Clear all',
                          style: GoogleFonts.inter(
                            color: AppColors.textSecondary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: recentSearches.take(6).map((term) {
                      return Container(
                        decoration: BoxDecoration(
                          color: AppColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: AppColors.rimSubtle),
                        ),
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: () => onTagSelected(term),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 13,
                                vertical: 7,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.history_rounded,
                                    size: 14,
                                    color: AppColors.textMuted,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    term,
                                    style: GoogleFonts.inter(
                                      color: AppColors.textPrimary,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  GestureDetector(
                                    onTap: () => onRemoveRecent(term),
                                    behavior: HitTestBehavior.opaque,
                                    child: const Icon(
                                      Icons.close_rounded,
                                      size: 14,
                                      color: AppColors.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
