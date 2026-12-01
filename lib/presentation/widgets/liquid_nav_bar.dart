import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../core/theme/app_theme.dart';

/// High-craft Cinema Bottom Navigation Bar.
/// Uses a crisp optical pill indicator and tactile inward press response
/// with zero multi-pass blur shadows or idle tickers for 60fps low-end performance.
class LiquidNavBarContent extends StatefulWidget {
  final int currentIndex;
  final double navHeight;
  final double tabWidth;
  final double iconSize;
  final double labelSize;
  final double horizontalPad;
  final ValueChanged<int> onTap;

  const LiquidNavBarContent({
    super.key,
    required this.currentIndex,
    required this.navHeight,
    required this.tabWidth,
    required this.iconSize,
    required this.labelSize,
    required this.horizontalPad,
    required this.onTap,
  });

  @override
  State<LiquidNavBarContent> createState() => _LiquidNavBarContentState();
}

class _LiquidNavBarContentState extends State<LiquidNavBarContent> {
  int? _pressedIndex;

  static const _icons = [
    Icons.home_outlined,
    Icons.search_outlined,
    Icons.bookmark_outline_rounded,
    Icons.download_outlined,
  ];
  static const _activeIcons = [
    Icons.home_rounded,
    Icons.search_rounded,
    Icons.bookmark_rounded,
    Icons.download_rounded,
  ];
  static const _labels = ['Home', 'Explore', 'Favourite', 'Downloads'];

  void _handleTap(int index) {
    HapticFeedback.selectionClick();
    widget.onTap(index);
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox(
        height: widget.navHeight,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: widget.horizontalPad),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: List.generate(4, (i) => _buildTab(context, i)),
          ),
        ),
      ),
    );
  }

  Widget _buildTab(BuildContext context, int index) {
    final isSelected = widget.currentIndex == index;
    final isPressed = _pressedIndex == index;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final animDuration =
        reduceMotion ? Duration.zero : const Duration(milliseconds: 180);

    return Expanded(
      child: Semantics(
        button: true,
        selected: isSelected,
        label: _labels[index],
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressedIndex = index),
          onTapUp: (_) {
            if (_pressedIndex == index) {
              setState(() => _pressedIndex = null);
            }
          },
          onTapCancel: () {
            if (_pressedIndex == index) {
              setState(() => _pressedIndex = null);
            }
          },
          onTap: () => _handleTap(index),
          child: SizedBox(
            height: widget.navHeight,
            child: AnimatedScale(
              scale: (isPressed && !reduceMotion) ? 0.92 : 1.0,
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 110),
              curve: Curves.easeOutCubic,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedContainer(
                    duration: animDuration,
                    curve: AppMotion.easeOut,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 3.5,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? AppColors.primary.withValues(alpha: 0.18)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: isSelected
                            ? AppColors.primaryOnGlass.withValues(alpha: 0.36)
                            : Colors.transparent,
                        width: 1,
                      ),
                    ),
                    child: Icon(
                      isSelected ? _activeIcons[index] : _icons[index],
                      color: isSelected
                          ? Colors.white
                          : Colors.white.withValues(alpha: 0.50),
                      size: widget.iconSize - 1,
                    ),
                  ),
                  const SizedBox(height: 2.5),
                  ExcludeSemantics(
                    child: AnimatedDefaultTextStyle(
                      duration: animDuration,
                      curve: AppMotion.easeOut,
                      style: GoogleFonts.inter(
                        color: isSelected
                            ? AppColors.textPrimary
                            : Colors.white.withValues(alpha: 0.46),
                        fontSize: widget.labelSize,
                        fontWeight:
                            isSelected ? FontWeight.w700 : FontWeight.w500,
                        letterSpacing: -0.1,
                      ),
                      child: Text(
                        _labels[index],
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
