import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../providers/search_provider.dart';
import '../providers/filter_modal_provider.dart';

class MainFilterPanelContent extends ConsumerStatefulWidget {
  const MainFilterPanelContent({super.key});

  @override
  ConsumerState<MainFilterPanelContent> createState() =>
      _MainFilterPanelContentState();
}

class _MainFilterPanelContentState
    extends ConsumerState<MainFilterPanelContent> {
  // Temporary filter state so changes only apply on "Apply"
  late SearchFilters _pendingFilters;

  @override
  void initState() {
    super.initState();
    final contextId = ref.read(filterModalProvider).contextId;
    _pendingFilters = ref.read(searchProvider(contextId)).filters;
  }

  // ── Categories ──
  static const _categories = ['Movie', 'TV Shows', 'Anime', 'K-Drama', 'Indian'];

  // ── Genres ──
  static const _genres = [
    'Action',
    'Comedy',
    'Romance',
    'Thriller',
    'Drama',
    'Horror',
    'Sci-Fi',
    'Fantasy',
    'Animation',
    'Documentary'
  ];

  // ── Years ──
  static const _years = [
    '2026',
    '2025',
    '2024',
    '2023',
    '2022',
    '2021',
    '2020',
    '2019',
    '2018'
  ];

  // ── Sort ──
  static const _sorts = ['Popularity', 'Latest Release', 'Top Rated'];

  // ── Countries ──
  static const _countries = [
    'US',
    'UK',
    'India',
    'South Korea',
    'Japan',
    'China',
    'Turkey'
  ];

  // ── Original Languages ──
  static const _originalLanguages = [
    'English',
    'Hindi',
    'Punjabi',
    'Korean',
    'Japanese',
    'Chinese',
    'Turkish'
  ];

  Widget _buildHorizontalSelectSection(String title, List<String> options,
      Set<String> selectedValues, void Function(String) onToggle) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(
            title,
            style: GoogleFonts.plusJakartaSans(
              color: AppColors.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.2,
            ),
          ),
        ),
        SizedBox(
          height: 38,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            itemCount: options.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (context, idx) {
              final option = options[idx];
              final isSelected = selectedValues.contains(option);
              return GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  onToggle(option);
                },
                child: AnimatedContainer(
                  duration: AppMotion.fast,
                  curve: AppMotion.easeOut,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: isSelected
                        ? AppColors.primary.withValues(alpha: 0.20)
                        : AppColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: isSelected
                          ? AppColors.primaryOnGlass.withValues(alpha: 0.55)
                          : AppColors.rimSubtle,
                      width: 1.0,
                    ),
                  ),
                  child: Text(
                    option,
                    style: GoogleFonts.inter(
                      color: isSelected
                          ? Colors.white
                          : AppColors.textSecondary,
                      fontSize: 13,
                      fontWeight:
                          isSelected ? FontWeight.w700 : FontWeight.w500,
                      fontFeatures: AppTheme.tabularNums,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 18),
      ],
    );
  }

  Widget _buildHorizontalSingleSelectSection(String title, List<String> options,
      String selectedValue, void Function(String) onTap) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(
            title,
            style: GoogleFonts.plusJakartaSans(
              color: AppColors.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.2,
            ),
          ),
        ),
        SizedBox(
          height: 38,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            itemCount: options.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (context, idx) {
              final option = options[idx];
              final isSelected = option == selectedValue;
              return GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  onTap(option);
                },
                child: AnimatedContainer(
                  duration: AppMotion.fast,
                  curve: AppMotion.easeOut,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: isSelected
                        ? AppColors.primary.withValues(alpha: 0.20)
                        : AppColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: isSelected
                          ? AppColors.primaryOnGlass.withValues(alpha: 0.55)
                          : AppColors.rimSubtle,
                      width: 1.0,
                    ),
                  ),
                  child: Text(
                    option,
                    style: GoogleFonts.inter(
                      color: isSelected
                          ? Colors.white
                          : AppColors.textSecondary,
                      fontSize: 13,
                      fontWeight:
                          isSelected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 18),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final contextId = ref.watch(filterModalProvider).contextId;
    final filters = ref.watch(searchProvider(contextId)).filters;
    final activeCategory = filters.categories.isNotEmpty ? filters.categories.first : null;
    final isRegionalPage = activeCategory == 'Korean' || 
                          activeCategory == 'Anime' || 
                          activeCategory == 'Indian';

    return Container(
      constraints:
          BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.8),
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // ── Drag handle ──
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 8),
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),

          // ── Title ──
          Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: Text(
              'Sort & Filter',
              style: GoogleFonts.plusJakartaSans(
                color: AppColors.textPrimary,
                fontSize: 19,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.4,
              ),
            ),
          ),

          // ── Scrollable filter options ──
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Categories/Type
                  _buildHorizontalSelectSection(
                    isRegionalPage ? 'Type' : 'Categories',
                    isRegionalPage ? ['Movie', 'TV Shows'] : _categories,
                    _pendingFilters.categories,
                    (val) => setState(() {
                      final newSet =
                          Set<String>.from(_pendingFilters.categories);
                      if (newSet.contains(val)) {
                        newSet.remove(val);
                      } else {
                        newSet.add(val);
                      }
                      _pendingFilters =
                          _pendingFilters.copyWith(categories: newSet);
                    }),
                  ),

                  // Genre
                  _buildHorizontalSelectSection(
                    'Genre',
                    _genres,
                    _pendingFilters.genres,
                    (val) => setState(() {
                      final newSet = Set<String>.from(_pendingFilters.genres);
                      if (newSet.contains(val)) {
                        newSet.remove(val);
                      } else {
                        newSet.add(val);
                      }
                      _pendingFilters =
                          _pendingFilters.copyWith(genres: newSet);
                    }),
                  ),

                  // Time/Periods
                  _buildHorizontalSelectSection(
                    'Time/Periods',
                    _years,
                    _pendingFilters.years,
                    (val) => setState(() {
                      final newSet = Set<String>.from(_pendingFilters.years);
                      if (newSet.contains(val)) {
                        newSet.remove(val);
                      } else {
                        newSet.add(val);
                      }
                      _pendingFilters = _pendingFilters.copyWith(years: newSet);
                    }),
                  ),

                  // Sort
                  _buildHorizontalSingleSelectSection(
                    'Sort',
                    _sorts,
                    _pendingFilters.sortBy,
                    (val) => setState(() {
                      _pendingFilters = _pendingFilters.copyWith(sortBy: val);
                    }),
                  ),

                  // Country (Only on Explore)
                  if (!isRegionalPage)
                    _buildHorizontalSelectSection(
                      'Country',
                      _countries,
                      _pendingFilters.regions,
                      (val) => setState(() {
                        final newSet = Set<String>.from(_pendingFilters.regions);
                        if (newSet.contains(val)) {
                          newSet.remove(val);
                        } else {
                          newSet.add(val);
                        }
                        _pendingFilters =
                            _pendingFilters.copyWith(regions: newSet);
                      }),
                    ),

                  // Original Language (Only on Explore)
                  if (!isRegionalPage)
                    _buildHorizontalSelectSection(
                      'Original Language',
                      _originalLanguages,
                      _pendingFilters.originalLanguages,
                      (val) => setState(() {
                        final newSet =
                            Set<String>.from(_pendingFilters.originalLanguages);
                        if (newSet.contains(val)) {
                          newSet.remove(val);
                        } else {
                          newSet.add(val);
                        }
                        _pendingFilters =
                            _pendingFilters.copyWith(originalLanguages: newSet);
                      }),
                    ),

                  const SizedBox(height: 8),
                ],
              ),
            ),
          ),

          // ── Reset + Apply buttons ──
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
            child: Row(
              children: [
                // Reset
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: OutlinedButton(
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        setState(() {
                          _pendingFilters = const SearchFilters();
                        });
                      },
                      style: OutlinedButton.styleFrom(
                        backgroundColor: AppColors.surfaceElevated,
                        foregroundColor: AppColors.textPrimary,
                        side: const BorderSide(color: AppColors.rimSubtle),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: Text(
                        'Reset',
                        style: GoogleFonts.inter(
                          fontWeight: FontWeight.w600,
                          fontSize: 14.5,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                // Apply
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: ElevatedButton(
                      onPressed: () {
                        HapticFeedback.mediumImpact();
                        final contextId =
                            ref.read(filterModalProvider).contextId;
                        ref
                            .read(searchProvider(contextId).notifier)
                            .updateFilters(_pendingFilters);
                        ref.read(filterModalProvider.notifier).state =
                            const FilterModalState(view: FilterView.none);
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        elevation: 0,
                      ),
                      child: Text(
                        'Apply Filters',
                        style: GoogleFonts.plusJakartaSans(
                          fontWeight: FontWeight.w700,
                          fontSize: 14.5,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
