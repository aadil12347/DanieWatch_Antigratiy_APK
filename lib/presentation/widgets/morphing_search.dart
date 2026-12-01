import 'dart:math';
import 'dart:ui' show lerpDouble;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../core/utils/responsive.dart';
import '../providers/search_provider.dart';
import '../providers/filter_modal_provider.dart';

/// Magnifying glass icon with animated handle line.
class _MagnifyingGlassPainter extends CustomPainter {
  final double handleProgress; // 1 = handle visible, 0 = hidden
  final Color color;
  final double strokeWidth;

  _MagnifyingGlassPainter({
    required this.handleProgress,
    required this.color,
    this.strokeWidth = 2.2,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    final cx = size.width * 0.40;
    final cy = size.height * 0.40;
    final radius = size.width * 0.28;

    // Draw circle
    canvas.drawCircle(Offset(cx, cy), radius, paint);

    // Draw handle
    if (handleProgress > 0.01) {
      const angle = pi / 4; // 45 degrees
      final hx = cx + radius * cos(angle);
      final hy = cy + radius * sin(angle);
      final endX = hx + size.width * 0.22 * handleProgress;
      final endY = hy + size.height * 0.22 * handleProgress;
      canvas.drawLine(Offset(hx, hy), Offset(endX, endY), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _MagnifyingGlassPainter old) =>
      handleProgress != old.handleProgress || color != old.color;
}

/// Animated close (X) button painter.
class _CloseXPainter extends CustomPainter {
  final double progress; // 0 = hidden, 1 = fully visible
  final Color color;

  _CloseXPainter({required this.progress, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    if (progress < 0.01) return;
    final paint = Paint()
      ..color = color.withValues(alpha: progress.clamp(0.0, 1.0))
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    final c = Offset(size.width / 2, size.height / 2);
    final half = size.width * 0.3;

    // Line 1 (appears first half)
    final t1 = Curves.easeOutBack.transform((progress * 2).clamp(0.0, 1.0));
    if (t1 > 0) {
      final dx1 = half * t1;
      canvas.drawLine(Offset(c.dx - dx1, c.dy - dx1), Offset(c.dx + dx1, c.dy + dx1), paint);
    }

    // Line 2 (appears second half)
    final t2 = Curves.easeOutBack.transform(((progress - 0.3) / 0.7).clamp(0.0, 1.0));
    if (t2 > 0) {
      final dx2 = half * t2;
      canvas.drawLine(Offset(c.dx + dx2, c.dy - dx2), Offset(c.dx - dx2, c.dy + dx2), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _CloseXPainter old) =>
      progress != old.progress || color != old.color;
}

/// Pinned header row with morphing search animation.
/// Search icon morphs from magnifying glass circle → expanded search bar.
class MorphingSearchHeaderRow extends ConsumerStatefulWidget {
  final String title;
  final TextEditingController searchController;
  final FocusNode searchFocus;
  final Function(String) onSearchChanged;
  final String contextId;
  final bool showFilterButton;

  const MorphingSearchHeaderRow({
    super.key,
    required this.title,
    required this.searchController,
    required this.searchFocus,
    required this.onSearchChanged,
    this.contextId = 'explore',
    this.showFilterButton = true,
  });

  @override
  ConsumerState<MorphingSearchHeaderRow> createState() =>
      _MorphingSearchHeaderRowState();
}

class _MorphingSearchHeaderRowState
    extends ConsumerState<MorphingSearchHeaderRow>
    with TickerProviderStateMixin {
  // Phase 1: handle morph (200ms)
  late AnimationController _morphCtrl;
  // Phase 2: expand circle → bar (400ms)
  late AnimationController _expandCtrl;
  // Close X lines
  late AnimationController _closeCtrl;
  // Glow pulse
  late AnimationController _glowCtrl;
  late Animation<double> _glowAnim;

  bool _isOpen = false;
  bool _animating = false;

  @override
  void initState() {
    super.initState();
    _morphCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 120));
    _expandCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 240));
    _closeCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 200));
    // Static focus transition (no infinite repeat loop -> 0% idle GPU drain while typing)
    _glowCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 180));
    _glowAnim = Tween<double>(begin: 0.0, end: 0.24)
        .animate(CurvedAnimation(parent: _glowCtrl, curve: Curves.easeOutCubic));

    // If title is 'Search' or already has text, open immediately
    if (widget.title == 'Search' || widget.searchController.text.isNotEmpty) {
      _isOpen = true;
      _morphCtrl.value = 1.0;
      _expandCtrl.value = 1.0;
      _closeCtrl.value = 1.0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(searchBarOpenProvider.notifier).state = true;
      });
    }
    widget.searchFocus.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(covariant MorphingSearchHeaderRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.title == 'Search' && !_isOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_isOpen) _openSearch();
      });
    }
  }

  @override
  void dispose() {
    widget.searchFocus.removeListener(_onFocusChange);
    _morphCtrl.dispose();
    _expandCtrl.dispose();
    _closeCtrl.dispose();
    _glowCtrl.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (!mounted) return;
    ref.read(searchFocusProvider.notifier).state = widget.searchFocus.hasFocus;
    if (widget.searchFocus.hasFocus) {
      _glowCtrl.forward();
    } else {
      _glowCtrl.reverse();
    }
    // Auto-close when unfocused and empty (unless title is 'Search')
    if (!widget.searchFocus.hasFocus && _isOpen && widget.title != 'Search') {
      if (widget.searchController.text.isEmpty) {
        _closeSearch();
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _openSearch() async {
    if (_animating || !mounted) return;
    _animating = true;
    setState(() => _isOpen = true);
    ref.read(searchBarOpenProvider.notifier).state = true;

    await _morphCtrl.animateTo(1.0, curve: Curves.easeOutCubic);
    if (!mounted) return;
    await _expandCtrl.animateTo(1.0, curve: AppMotion.springOut);
    if (!mounted) return;
    _closeCtrl.forward();

    _animating = false;
    setState(() {});
  }

  Future<void> _closeSearch() async {
    if (_animating || !mounted) return;
    _animating = true;

    widget.searchFocus.unfocus();
    _glowCtrl.reverse();

    await _closeCtrl.reverse();
    if (!mounted) return;
    await _expandCtrl.animateTo(0.0, curve: AppMotion.easeOut);
    if (!mounted) return;
    await _morphCtrl.animateTo(0.0, curve: Curves.easeOutCubic);

    if (mounted) {
      setState(() => _isOpen = false);
      ref.read(searchBarOpenProvider.notifier).state = false;
    }
    _animating = false;
  }

  void _onCloseTapped() {
    widget.searchController.clear();
    widget.onSearchChanged('');
    _closeSearch();
  }

  @override
  Widget build(BuildContext context) {
    final r = Responsive(context);
    final filterSize = r.d(38).clamp(34.0, 44.0);
    final circleSize = filterSize; // Match filter button exactly
    final barH = filterSize; // Same height as filter button
    final hPad = r.w(16);

    return TapRegion(
      onTapOutside: (_) {
        // Close search if open, empty, and not animating
        if (_isOpen && !_animating && widget.searchController.text.isEmpty) {
          _closeSearch();
        }
      },
      child: Container(
        color: AppColors.background,
        padding: EdgeInsets.fromLTRB(hPad, r.h(5), hPad, r.h(12)),
        child: LayoutBuilder(
          builder: (context, box) {
            final filterW =
                widget.showFilterButton ? filterSize + r.w(10) : 0.0;
            final mainW = box.maxWidth - filterW;

            return Row(
              children: [
                SizedBox(
                  width: mainW,
                  height: barH,
                  child: AnimatedBuilder(
                    animation:
                        Listenable.merge([_morphCtrl, _expandCtrl, _glowAnim]),
                    builder: (context, _) {
                      final morphT = _morphCtrl.value;
                      final expandT = _expandCtrl.value;
                      final searchW =
                          circleSize + (mainW - circleSize) * expandT;
                      final titleOp = (1.0 - expandT * 3.0).clamp(0.0, 1.0);

                      return Stack(
                        alignment: Alignment.centerLeft,
                        children: [
                          // Title
                          if (titleOp > 0)
                            Opacity(
                              opacity: titleOp,
                              child: Transform.translate(
                                offset: Offset(-expandT * 30, 0),
                                child: Text(
                                  widget.title,
                                  style: GoogleFonts.plusJakartaSans(
                                    color: AppColors.textPrimary,
                                    fontSize: r.f(26).clamp(20.0, 32.0),
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.8,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          // Morphing search
                          Positioned(
                            right: 0,
                            child: _buildMorphContainer(
                                r, searchW, barH, circleSize, morphT, expandT),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                if (widget.showFilterButton) ...[
                  SizedBox(width: r.w(10)),
                  _buildFilterBtn(r, filterSize),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildMorphContainer(Responsive r, double w, double h,
      double circleSize, double morphT, double expandT) {
    final focused = widget.searchFocus.hasFocus;
    final expanded = expandT > 0.95;
    final radius = r.w(13);

    final borderCol = focused && expanded
        ? AppColors.primary.withValues(alpha: 0.70)
        : Colors.white
            .withValues(alpha: lerpDouble(0.11, 0.08, expandT) ?? 0.09);
    final bw = focused && expanded ? 1.2 : 1.0;

    return GestureDetector(
      onTap: !_isOpen ? _openSearch : null,
      child: Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
          color: Color.lerp(
            AppColors.surfaceElevated,
            AppColors.input,
            expandT,
          ),
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: borderCol, width: bw),
          boxShadow: focused && expanded && _glowAnim.value > 0.01
              ? [
                  BoxShadow(
                    color: AppColors.primary.withValues(alpha: _glowAnim.value),
                    blurRadius: 14,
                    spreadRadius: -2,
                  ),
                ]
              : [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.25),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          alignment: Alignment.center,
          children: [
            // Magnifying glass icon (fades out when expanded)
            if (expandT < 0.9)
              Opacity(
                opacity: (1.0 - expandT * 1.5).clamp(0.0, 1.0),
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CustomPaint(
                    painter: _MagnifyingGlassPainter(
                      handleProgress: 1.0 - morphT,
                      color: Colors.white.withValues(alpha: 0.6),
                      strokeWidth: 2.2,
                    ),
                  ),
                ),
              ),
            // Search field (fades in when expanding)
            if (_isOpen && expandT > 0.5)
              Opacity(
                opacity: ((expandT - 0.5) * 2.0).clamp(0.0, 1.0),
                child: Row(
                  children: [
                    SizedBox(width: r.w(16)),
                    Icon(
                      Icons.search_rounded,
                      color: focused
                          ? AppColors.primary.withValues(alpha: 0.9)
                          : Colors.white.withValues(alpha: 0.3),
                      size: r.d(20).clamp(18.0, 24.0),
                    ),
                    SizedBox(width: r.w(8)),
                    Expanded(
                      child: TextField(
                        controller: widget.searchController,
                        focusNode: widget.searchFocus,
                        maxLines: 1,
                        textAlignVertical: TextAlignVertical.center,
                        textInputAction: TextInputAction.done,
                        cursorColor: AppColors.primary,
                        style: GoogleFonts.inter(
                          color: Colors.white,
                          fontSize: r.f(14).clamp(13.0, 17.0),
                          fontWeight: FontWeight.w400,
                          letterSpacing: 0.1,
                        ),
                        decoration: InputDecoration(
                          hintText: 'Search movies, shows...',
                          hintStyle: GoogleFonts.inter(
                            color: Colors.white.withValues(alpha: 0.28),
                            fontSize: r.f(14).clamp(12.0, 16.0),
                            fontWeight: FontWeight.w400,
                          ),
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          contentPadding: EdgeInsets.zero,
                          isDense: true,
                        ),
                        onChanged: widget.onSearchChanged,
                        onSubmitted: (_) => widget.searchFocus.unfocus(),
                        onTapOutside: (_) => widget.searchFocus.unfocus(),
                      ),
                    ),
                    // Clear text button removed per design
                    // Animated close X — smaller but with easy touch target
                    AnimatedBuilder(
                      animation: _closeCtrl,
                      builder: (ctx, _) => GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _onCloseTapped,
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CustomPaint(
                              painter: _CloseXPainter(
                                progress: _closeCtrl.value,
                                color: Colors.white.withValues(alpha: 0.6),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(width: r.w(4)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterBtn(Responsive r, double size) {
    final hasActiveFilters = ref.watch(
      searchProvider(widget.contextId).select((s) => s.filters.hasActiveFilters),
    );

    return GestureDetector(
      onTap: () {
        widget.searchFocus.unfocus();
        final cur = ref.read(filterModalProvider);
        if (cur.isOpen) {
          ref.read(filterModalProvider.notifier).state =
              const FilterModalState(view: FilterView.none);
        } else {
          ref.read(filterModalProvider.notifier).state = FilterModalState(
            view: FilterView.mainPanel,
            contextId: widget.contextId,
          );
        }
      },
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            height: size,
            width: size,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFFFF3846), AppColors.primary],
              ),
              borderRadius: BorderRadius.circular(r.w(13)),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.22),
                width: 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: AppColors.primary.withValues(alpha: 0.28),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Icon(
              Icons.tune_rounded,
              color: Colors.white,
              size: r.d(19).clamp(17.0, 22.0),
            ),
          ),
          if (hasActiveFilters)
            Positioned(
              top: -2,
              right: -2,
              child: Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.background, width: 1.5),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
