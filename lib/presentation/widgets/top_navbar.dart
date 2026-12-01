import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'underline_glow_indicator.dart';

/// Horizontally-scrollable top navbar synced with a PageView via a
/// shared [TabController]. Only category items are shown (no genres).
///
/// Uses the passed TabController directly so the red indicator smoothly
/// tracks swipes and taps. Text sizes animate via AnimatedDefaultTextStyle.
class TopNavbar extends StatefulWidget {
  const TopNavbar({
    super.key,
    required this.tabController,
    this.onTabReselected,
  });

  final TabController tabController;
  final void Function(int index)? onTabReselected;

  static const List<String> items = [
    'Search',
    'Indian',
    'Dual Audio',
    'Korean',
    'Chinese',
    'Anime',
    'Action',
    'Sci-Fi',
    'Comedy',
    'Thriller',
    'Horror',
    'Romance',
    'Adventure',
    'Crime',
    'Drama',
    'Mystery',
    'Fantasy',
    'Animation',
  ];

  @override
  State<TopNavbar> createState() => _TopNavbarState();
}

class _TopNavbarState extends State<TopNavbar> {
  int _currentIndex = 0;

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.tabController.index;
    widget.tabController.addListener(_onTabChanged);
  }

  @override
  void didUpdateWidget(covariant TopNavbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tabController != widget.tabController) {
      oldWidget.tabController.removeListener(_onTabChanged);
      widget.tabController.addListener(_onTabChanged);
      if (_currentIndex != widget.tabController.index) {
        setState(() {
          _currentIndex = widget.tabController.index;
        });
      }
    }
  }

  void _onTabChanged() {
    // Update text style when tab settles (not during animation)
    if (!widget.tabController.indexIsChanging) {
      final newIndex = widget.tabController.index;
      if (_currentIndex != newIndex) {
        setState(() {
          _currentIndex = newIndex;
        });
      }
    }
  }

  @override
  void dispose() {
    widget.tabController.removeListener(_onTabChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 60,
      width: double.infinity,
      color: Colors.transparent,
      child: TabBar(
        controller: widget.tabController,
        isScrollable: true,
        onTap: (index) {
          if (_currentIndex == index) {
            widget.onTabReselected?.call(index);
          }
        },
        dividerColor: Colors.transparent,
        splashFactory: NoSplash.splashFactory,
        overlayColor: WidgetStateProperty.all(Colors.transparent),
        indicator: const UnderlineGlowIndicator(),
        indicatorSize: TabBarIndicatorSize.label,
        labelColor: Colors.white,
        unselectedLabelColor: Colors.white.withValues(alpha: 0.52),
        labelStyle: GoogleFonts.plusJakartaSans(
          fontSize: 15.5,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.25,
        ),
        unselectedLabelStyle: GoogleFonts.plusJakartaSans(
          fontSize: 15.0,
          fontWeight: FontWeight.w500,
          letterSpacing: -0.2,
        ),
        tabs: List.generate(TopNavbar.items.length, (index) {
          final isSelected = _currentIndex == index;
          final label = TopNavbar.items[index];
          final isSearch = label == 'Search';
          return Tab(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isSearch) ...[
                  Icon(
                    Icons.search_rounded,
                    size: 17,
                    color: isSelected
                        ? Colors.white
                        : Colors.white.withValues(alpha: 0.52),
                  ),
                  const SizedBox(width: 5),
                ],
                AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  style: isSelected
                      ? GoogleFonts.plusJakartaSans(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.25,
                          color: Colors.white,
                        )
                      : GoogleFonts.plusJakartaSans(
                          fontSize: 15.0,
                          fontWeight: FontWeight.w500,
                          letterSpacing: -0.2,
                          color: Colors.white.withValues(alpha: 0.52),
                        ),
                  child: Text(label),
                ),
              ],
            ),
          );
        }),
      ),
    );
  }
}
