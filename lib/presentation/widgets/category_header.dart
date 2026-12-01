import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../providers/search_provider.dart';

/// Active filter chips row — scrolls with content.
class CategoryFilterChips extends ConsumerWidget {
  final String contextId;
  const CategoryFilterChips({
    super.key,
    this.contextId = 'explore',
  });

  List<String> _getActiveFilterLabels(SearchState s) {
    final labels = <String>[];
    final f = s.filters;

    // Exclude the navbar-navigated category from chip display
    final navCat = s.navCategory;
    for (final cat in f.categories) {
      if (cat != navCat) labels.add(cat);
    }
    labels.addAll(f.regions);
    labels.addAll(f.originalLanguages);
    labels.addAll(f.genres);
    labels.addAll(f.years);
    if (f.sortBy != 'Popularity') labels.add(f.sortBy);
    return labels;
  }

  void _removeFilter(String label, SearchState state, WidgetRef ref) {
    final f = state.filters;
    if (f.categories.contains(label)) {
      final newSet = Set<String>.from(f.categories)..remove(label);
      ref.read(searchProvider(contextId).notifier).updateFilters(f.copyWith(categories: newSet));
    } else if (f.regions.contains(label)) {
      final newSet = Set<String>.from(f.regions)..remove(label);
      ref.read(searchProvider(contextId).notifier).updateFilters(f.copyWith(regions: newSet));
    } else if (f.originalLanguages.contains(label)) {
      final newSet = Set<String>.from(f.originalLanguages)..remove(label);
      ref.read(searchProvider(contextId).notifier).updateFilters(f.copyWith(originalLanguages: newSet));
    } else if (f.genres.contains(label)) {
      final newSet = Set<String>.from(f.genres)..remove(label);
      ref.read(searchProvider(contextId).notifier).updateFilters(f.copyWith(genres: newSet));
    } else if (f.years.contains(label)) {
      final newSet = Set<String>.from(f.years)..remove(label);
      ref.read(searchProvider(contextId).notifier).updateFilters(f.copyWith(years: newSet));
    } else if (f.sortBy == label) {
      ref.read(searchProvider(contextId).notifier).updateFilters(f.copyWith(sortBy: 'Popularity'));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final searchState = ref.watch(searchProvider(contextId));
    final activeFilterLabels = _getActiveFilterLabels(searchState);

    if (activeFilterLabels.isEmpty) return const SizedBox.shrink();

    return Container(
      height: 48,
      margin: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              itemCount: activeFilterLabels.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, idx) {
                return GestureDetector(
                  onTap: () => _removeFilter(
                      activeFilterLabels[idx], searchState, ref),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: AppColors.primaryOnGlass.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          activeFilterLabels[idx],
                          style: GoogleFonts.inter(
                            color: AppColors.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Icon(
                          Icons.close_rounded,
                          color: AppColors.textPrimary.withValues(alpha: 0.72),
                          size: 14,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          if (activeFilterLabels.length >= 2) ...[
            Padding(
              padding: const EdgeInsets.only(right: 16.0),
              child: GestureDetector(
                onTap: () {
                  ref.read(searchProvider(contextId).notifier).clearFilters();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: AppColors.rimSubtle),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.delete_outline_rounded,
                          color: AppColors.textSecondary, size: 14),
                      const SizedBox(width: 4),
                      Text(
                        'Clear',
                        style: GoogleFonts.inter(
                          color: AppColors.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
