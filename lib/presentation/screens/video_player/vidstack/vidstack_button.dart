import 'package:flutter/material.dart';
import 'vidstack_theme.dart';

/// Tactile Cinema Player Control Button.
/// Uses crisp inward press physics (`0.93` scale) with zero delayed timers
/// and respects OS reduced-motion preferences.
class VidstackButton extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final String? tooltip;
  final bool isActive;
  final bool isCircle;
  final double size;
  final double? width;
  final Color? backgroundColor;
  final Color? activeBackgroundColor;
  final Border? border;
  final List<BoxShadow>? boxShadow;
  final Gradient? gradient;
  final EdgeInsetsGeometry padding;
  final bool triggerOnTapDown;

  const VidstackButton({
    super.key,
    required this.child,
    required this.onTap,
    this.tooltip,
    this.isActive = false,
    this.isCircle = false,
    this.size = 38.0,
    this.width,
    this.backgroundColor,
    this.activeBackgroundColor,
    this.border,
    this.boxShadow,
    this.gradient,
    this.padding = EdgeInsets.zero,
    this.triggerOnTapDown = false,
  });

  @override
  State<VidstackButton> createState() => _VidstackButtonState();
}

class _VidstackButtonState extends State<VidstackButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 85),
      reverseDuration: const Duration(milliseconds: 150),
    );
    _scale = Tween<double>(begin: 1.0, end: 0.92).animate(
      CurvedAnimation(
        parent: _controller,
        curve: Curves.easeOutCubic,
        reverseCurve: const Cubic(0.2, 0.0, 0.0, 1.0),
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _pressIn() {
    if (!MediaQuery.disableAnimationsOf(context)) {
      _controller.forward();
    }
  }

  void _releaseOut() {
    if (!mounted) return;
    if (!MediaQuery.disableAnimationsOf(context) && _controller.value < 0.35) {
      _controller.forward().then((_) {
        if (mounted) _controller.reverse();
      });
    } else if (_controller.value > 0) {
      _controller.reverse();
    }
  }

  void _handleTapDown(TapDownDetails _) {
    if (widget.onTap == null) return;
    _pressIn();
    if (widget.triggerOnTapDown) {
      widget.onTap?.call();
    }
  }

  void _handleTapUp(TapUpDetails _) {
    if (widget.onTap == null) return;
    _releaseOut();
    if (!widget.triggerOnTapDown) {
      widget.onTap?.call();
    }
  }

  void _handleTapCancel() {
    if (_controller.value > 0) {
      _controller.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    final effectiveBg = widget.gradient != null
        ? null
        : (widget.isActive
            ? (widget.activeBackgroundColor ?? VidstackTheme.brandSubtle)
            : (widget.backgroundColor ?? Colors.transparent));

    final effectiveBorder = widget.border ??
        (widget.isActive
            ? Border.all(
                color: VidstackTheme.brandBright.withValues(alpha: 0.50),
                width: 1.0,
              )
            : null);

    Widget content = AnimatedContainer(
      duration: VidstackTheme.fastAnim,
      curve: Curves.easeOutCubic,
      width: widget.width ?? widget.size,
      height: widget.size,
      padding: widget.padding,
      decoration: BoxDecoration(
        color: effectiveBg,
        gradient: widget.gradient,
        shape: widget.isCircle ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: widget.isCircle
            ? null
            : BorderRadius.circular(
                widget.width != null
                    ? VidstackTheme.pillRadius
                    : VidstackTheme.buttonRadius,
              ),
        border: effectiveBorder,
        boxShadow: widget.boxShadow,
      ),
      alignment: Alignment.center,
      child: widget.child,
    );

    if (widget.tooltip != null) {
      content = Tooltip(
        message: widget.tooltip!,
        preferBelow: false,
        decoration: BoxDecoration(
          color: VidstackTheme.surfaceElevate,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: VidstackTheme.borderMedium),
          boxShadow: const [
            BoxShadow(color: Colors.black54, blurRadius: 10, offset: Offset(0, 3)),
          ],
        ),
        textStyle: const TextStyle(
          color: VidstackTheme.textPrimary,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
        child: content,
      );
    }

    final scaledContent = ScaleTransition(
      scale: _scale,
      child: content,
    );

    if (widget.triggerOnTapDown) {
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) {
          if (widget.onTap == null) return;
          _pressIn();
          widget.onTap?.call();
        },
        onPointerUp: (_) => _releaseOut(),
        onPointerCancel: (_) => _handleTapCancel(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {},
          child: scaledContent,
        ),
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: _handleTapDown,
      onTapUp: _handleTapUp,
      onTapCancel: _handleTapCancel,
      child: scaledContent,
    );
  }
}
