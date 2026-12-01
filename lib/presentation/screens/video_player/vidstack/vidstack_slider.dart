import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'vidstack_theme.dart';

/// Pro Vidstack Interactive Timeline Scrubber.
/// Features:
/// - Smooth track expansion animation (4.0px → 7.5px on touch)
/// - Crisp thumb scale animation with specular crimson halo
/// - Floating timestamp + relative delta preview pill (`01:14:20  +0:45`)
/// - Subtle interval tick marks while scrubbing
/// - RepaintBoundary isolation for zero outer tree jank
class VidstackSlider extends StatefulWidget {
  final double progress; // 0.0 to 1.0
  final double bufferProgress; // 0.0 to 1.0
  final Duration position;
  final Duration duration;
  final ValueChanged<Duration> onSeek;
  final VoidCallback? onSeekStart;
  final VoidCallback? onSeekEnd;

  const VidstackSlider({
    super.key,
    required this.progress,
    required this.bufferProgress,
    required this.position,
    required this.duration,
    required this.onSeek,
    this.onSeekStart,
    this.onSeekEnd,
  });

  @override
  State<VidstackSlider> createState() => _VidstackSliderState();
}

class _VidstackSliderState extends State<VidstackSlider>
    with SingleTickerProviderStateMixin {
  double? _dragProgress;
  bool _atBoundary = false;
  late final AnimationController _expandAnim;
  late final Animation<double> _trackHeight;
  late final Animation<double> _thumbScale;

  @override
  void initState() {
    super.initState();
    _expandAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 170),
      reverseDuration: const Duration(milliseconds: 210),
    );

    _trackHeight = Tween<double>(begin: 4.0, end: 7.5).animate(
      CurvedAnimation(parent: _expandAnim, curve: Curves.easeOutCubic),
    );

    _thumbScale = Tween<double>(begin: 0.86, end: 1.28).animate(
      CurvedAnimation(
        parent: _expandAnim,
        curve: const Cubic(0.2, 0.0, 0.0, 1.0),
      ),
    );
  }

  @override
  void dispose() {
    _expandAnim.dispose();
    super.dispose();
  }

  void _onDragStart(DragStartDetails details, double totalWidth) {
    if (totalWidth <= 0) return;
    HapticFeedback.selectionClick();
    _atBoundary = false;
    _expandAnim.forward();
    widget.onSeekStart?.call();
    _updateProgress(details.localPosition.dx, totalWidth);
  }

  void _onDragUpdate(DragUpdateDetails details, double totalWidth) {
    if (totalWidth <= 0) return;
    _updateProgress(details.localPosition.dx, totalWidth);
  }

  void _onDragEnd(DragEndDetails _, double totalWidth) {
    _expandAnim.reverse();
    if (_dragProgress != null && widget.duration.inMilliseconds > 0) {
      final seekMillis =
          (_dragProgress! * widget.duration.inMilliseconds).round();
      widget.onSeek(Duration(milliseconds: seekMillis));
    }
    setState(() => _dragProgress = null);
    widget.onSeekEnd?.call();
  }

  void _onDragCancel() {
    _expandAnim.reverse();
    if (_dragProgress != null) {
      setState(() => _dragProgress = null);
    }
    widget.onSeekEnd?.call();
  }

  void _onTapDown(TapDownDetails details, double totalWidth) {
    if (totalWidth <= 0) return;
    HapticFeedback.selectionClick();
    final p = (details.localPosition.dx / totalWidth).clamp(0.0, 1.0);
    if (widget.duration.inMilliseconds > 0) {
      final seekMillis = (p * widget.duration.inMilliseconds).round();
      widget.onSeek(Duration(milliseconds: seekMillis));
    }
  }

  void _updateProgress(double localX, double totalWidth) {
    final next = (localX / totalWidth).clamp(0.0, 1.0);
    final hitEdge = next <= 0.001 || next >= 0.999;
    if (hitEdge && !_atBoundary) {
      HapticFeedback.lightImpact();
    }
    _atBoundary = hitEdge;
    setState(() {
      _dragProgress = next;
    });
  }

  String _formatDuration(Duration d) {
    final hours = d.inHours;
    final minutes = d.inMinutes.remainder(60);
    final seconds = d.inSeconds.remainder(60);
    if (hours > 0) {
      return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }

  String _formatDelta(Duration delta) {
    final totalSec = (delta.inMilliseconds / 1000).round();
    if (totalSec == 0) return '';
    final sign = totalSec > 0 ? '+' : '-';
    final absSec = totalSec.abs();
    if (absSec >= 60) {
      final mins = absSec ~/ 60;
      final secs = absSec % 60;
      return '$sign$mins:${secs.toString().padLeft(2, '0')}';
    }
    return '$sign${absSec}s';
  }

  @override
  Widget build(BuildContext context) {
    final effectiveProgress =
        (_dragProgress ?? widget.progress).clamp(0.0, 1.0);
    final effectiveBuffer = widget.bufferProgress.clamp(0.0, 1.0);
    final isDragging = _dragProgress != null;

    final seekPosition = isDragging
        ? Duration(
            milliseconds:
                (effectiveProgress * widget.duration.inMilliseconds).round(),
          )
        : widget.position;
    final deltaText =
        isDragging ? _formatDelta(seekPosition - widget.position) : '';

    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final totalWidth = constraints.maxWidth;

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: (d) => _onDragStart(d, totalWidth),
            onHorizontalDragUpdate: (d) => _onDragUpdate(d, totalWidth),
            onHorizontalDragEnd: (d) => _onDragEnd(d, totalWidth),
            onHorizontalDragCancel: _onDragCancel,
            onTapDown: (d) => _onTapDown(d, totalWidth),
            child: AnimatedBuilder(
              animation: _expandAnim,
              builder: (context, _) {
                final th = _trackHeight.value;
                final ts = _thumbScale.value;

                return SizedBox(
                  height: 36,
                  child: Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.centerLeft,
                    children: [
                      // 1. Background Track
                      Container(
                        width: totalWidth,
                        height: th,
                        decoration: BoxDecoration(
                          color: VidstackTheme.trackBackground,
                          borderRadius: BorderRadius.circular(th / 2),
                        ),
                      ),

                      // 2. Buffered Range Track
                      Container(
                        width: totalWidth * effectiveBuffer,
                        height: th,
                        decoration: BoxDecoration(
                          color: VidstackTheme.trackBuffer,
                          borderRadius: BorderRadius.circular(th / 2),
                        ),
                      ),

                      // 3. Subtle Chapter / Quarter Markers during active scrub
                      if (isDragging && totalWidth >= 200)
                        for (final frac in const [0.25, 0.50, 0.75])
                          Positioned(
                            left: totalWidth * frac - 1,
                            child: Container(
                              width: 2,
                              height: th,
                              color: Colors.white.withValues(alpha: 0.32),
                            ),
                          ),

                      // 4. Played Progress Track (Luminous Cinema Crimson Gradient)
                      Container(
                        width: totalWidth * effectiveProgress,
                        height: th,
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: [
                              VidstackTheme.brand,
                              VidstackTheme.brandBright,
                            ],
                          ),
                          borderRadius: BorderRadius.circular(th / 2),
                          boxShadow: [
                            BoxShadow(
                              color: VidstackTheme.brand.withValues(
                                alpha: isDragging ? 0.60 : 0.35,
                              ),
                              blurRadius: isDragging ? 11 : 5,
                            ),
                          ],
                        ),
                      ),

                      // 5. Precision Scrubber Thumb
                      Positioned(
                        left: (totalWidth * effectiveProgress - (7 * ts))
                            .clamp(0.0, math.max(0.0, totalWidth - (14 * ts))),
                        child: Transform.scale(
                          scale: ts,
                          child: Container(
                            width: 14,
                            height: 14,
                            decoration: BoxDecoration(
                              color: Colors.white,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: VidstackTheme.brandBright,
                                width: isDragging ? 2.8 : 2.2,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.55),
                                  blurRadius: 6,
                                  offset: const Offset(0, 1),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),

                      // 6. Floating Cinema Timestamp + Delta Capsule Tooltip
                      if (isDragging && totalWidth >= 100)
                        Positioned(
                          left: (totalWidth * effectiveProgress -
                                  (deltaText.isNotEmpty ? 54 : 36))
                              .clamp(
                            6.0,
                            math.max(
                              6.0,
                              totalWidth -
                                  (deltaText.isNotEmpty ? 114.0 : 76.0),
                            ),
                          ),
                          top: -40,
                          child: _VidstackScrubTooltip(
                            timeText: _formatDuration(seekPosition),
                            deltaText: deltaText,
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

/// Floating scrub tooltip capsule with caret pointing down.
class _VidstackScrubTooltip extends StatelessWidget {
  final String timeText;
  final String deltaText;

  const _VidstackScrubTooltip({
    required this.timeText,
    required this.deltaText,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
          decoration: BoxDecoration(
            color: VidstackTheme.surfaceElevate,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: VidstackTheme.borderMedium, width: 1),
            boxShadow: const [
              BoxShadow(
                color: Colors.black87,
                blurRadius: 14,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                timeText,
                style: GoogleFonts.inter(
                  color: VidstackTheme.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.1,
                  fontFeatures: VidstackTheme.tabularNums,
                ),
              ),
              if (deltaText.isNotEmpty) ...[
                const SizedBox(width: 6),
                Text(
                  deltaText,
                  style: GoogleFonts.inter(
                    color: VidstackTheme.brandBright,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    fontFeatures: VidstackTheme.tabularNums,
                  ),
                ),
              ],
            ],
          ),
        ),
        CustomPaint(
          size: const Size(8, 4),
          painter: _CaretPainter(),
        ),
      ],
    );
  }
}

class _CaretPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = VidstackTheme.surfaceElevate
      ..style = PaintingStyle.fill;

    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width / 2, size.height)
      ..close();

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_CaretPainter oldDelegate) => false;
}
