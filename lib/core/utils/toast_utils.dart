import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../theme/app_theme.dart';

enum ToastType { success, error, info, warning }

class CustomToast {
  static OverlayEntry? _currentEntry;

  static void show(
    BuildContext context,
    String message, {
    ToastType type = ToastType.info,
    IconData? icon,
    Duration duration = const Duration(milliseconds: 2600),
  }) {
    dismiss();

    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;

    IconData getIcon() {
      if (icon != null) return icon;
      switch (type) {
        case ToastType.success:
          return Icons.check_rounded;
        case ToastType.error:
          return Icons.priority_high_rounded;
        case ToastType.warning:
          return Icons.warning_amber_rounded;
        case ToastType.info:
          return Icons.info_outline_rounded;
      }
    }

    Color getColor() {
      switch (type) {
        case ToastType.success:
          return AppColors.success;
        case ToastType.error:
          return AppColors.error;
        case ToastType.warning:
          return AppColors.warning;
        case ToastType.info:
          return AppColors.primaryOnGlass;
      }
    }

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (context) {
        return _ToastWidget(
          message: message,
          icon: getIcon(),
          color: getColor(),
          duration: duration,
          onDismiss: () {
            if (_currentEntry == entry) {
              entry.remove();
              _currentEntry = null;
            }
          },
        );
      },
    );
    _currentEntry = entry;
    overlay.insert(entry);
  }

  static void dismiss() {
    if (_currentEntry != null) {
      _currentEntry!.remove();
      _currentEntry = null;
    }
  }
}

class _ToastWidget extends StatefulWidget {
  final String message;
  final IconData icon;
  final Color color;
  final Duration duration;
  final VoidCallback onDismiss;

  const _ToastWidget({
    required this.message,
    required this.icon,
    required this.color,
    required this.duration,
    required this.onDismiss,
  });

  @override
  State<_ToastWidget> createState() => _ToastWidgetState();
}

class _ToastWidgetState extends State<_ToastWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _slideAnimation;
  late final Animation<double> _fadeAnimation;
  Timer? _timer;

  Offset _dragOffset = Offset.zero;
  bool _isDragging = false;
  double _dragOpacity = 1.0;
  double _dragScale = 1.0;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: AppMotion.medium,
      reverseDuration: const Duration(milliseconds: 170),
    );

    final curved = CurvedAnimation(
      parent: _controller,
      curve: AppMotion.springOut,
      reverseCurve: AppMotion.easeIn,
    );

    _slideAnimation = Tween<double>(begin: -48, end: 12).animate(curved);
    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(curved);

    _controller.forward();
    _timer = Timer(widget.duration, () => _dismiss());
  }

  void _dismiss({bool fast = false}) {
    if (!mounted) {
      widget.onDismiss();
      return;
    }
    if (_isDragging) return;

    if (fast) {
      _controller.reverseDuration = const Duration(milliseconds: 120);
    }
    _controller.reverse().then((_) {
      widget.onDismiss();
    });
  }

  void _onPanUpdate(DragUpdateDetails details) {
    setState(() {
      _isDragging = true;
      _dragOffset += details.delta;
      if (_dragOffset.dy > 0) {
        _dragOffset = Offset(_dragOffset.dx, 0);
      }
      final distance = _dragOffset.distance;
      _dragOpacity = (1.0 - (distance / 180)).clamp(0.0, 1.0);
      _dragScale = (1.0 - (distance / 900)).clamp(0.88, 1.0);
    });
  }

  void _onPanEnd(DragEndDetails details) {
    final speed = details.velocity.pixelsPerSecond.distance;
    final distance = _dragOffset.distance;
    final isDismissGesture =
        (speed > 450 || distance > 80) && _dragOffset.dy < 40;

    if (isDismissGesture) {
      widget.onDismiss();
    } else {
      setState(() {
        _dragOffset = Offset.zero;
        _isDragging = false;
        _dragOpacity = 1.0;
        _dragScale = 1.0;
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final topOffset = reduceMotion ? 12.0 : _slideAnimation.value;
        final animOpacity = reduceMotion ? 1.0 : _fadeAnimation.value;
        return Positioned(
          top: topOffset + _dragOffset.dy,
          left: 16 + _dragOffset.dx,
          right: 16 - _dragOffset.dx,
          child: SafeArea(
            child: Opacity(
              opacity: (animOpacity * _dragOpacity).clamp(0.0, 1.0),
              child: Transform.scale(
                scale: _dragScale,
                child: Center(child: child),
              ),
            ),
          ),
        );
      },
      child: GestureDetector(
        onPanUpdate: _onPanUpdate,
        onPanEnd: _onPanEnd,
        child: IntrinsicWidth(
          child: Material(
            color: Colors.transparent,
            child: Container(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * 0.88,
                minHeight: 46,
              ),
              padding: const EdgeInsets.fromLTRB(10, 8, 18, 8),
              decoration: BoxDecoration(
                // Zero-BackdropFilter high-contrast capsule — 60fps on low-end GPUs
                color: AppColors.surfaceOverlay,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: AppColors.rimMedium,
                  width: 1,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.45),
                    blurRadius: 18,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: widget.color.withValues(alpha: 0.16),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: widget.color.withValues(alpha: 0.30),
                        width: 1,
                      ),
                    ),
                    child: Icon(widget.icon, color: widget.color, size: 16),
                  ),
                  const SizedBox(width: 11),
                  Flexible(
                    child: Text(
                      widget.message,
                      style: GoogleFonts.inter(
                        color: AppColors.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.1,
                        height: 1.3,
                        decoration: TextDecoration.none,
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
