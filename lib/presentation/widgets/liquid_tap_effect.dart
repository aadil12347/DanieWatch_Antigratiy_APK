import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_theme.dart';

/// Tactile, GPU-cheap physical press response (`0.96` press-in, smooth release).
/// Respects OS reduced-motion preferences and avoids rubbery multi-cycle wobble.
class LiquidTapEffect extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool enableHaptic;
  final double intensity; // 0.0 - 1.0, scales press depth

  const LiquidTapEffect({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.enableHaptic = true,
    this.intensity = 1.0,
  });

  @override
  State<LiquidTapEffect> createState() => _LiquidTapEffectState();
}

class _LiquidTapEffectState extends State<LiquidTapEffect>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final CurvedAnimation _curved;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: AppMotion.instant,
      reverseDuration: AppMotion.fast,
    );
    _curved = CurvedAnimation(
      parent: _ctrl,
      curve: Curves.easeOutCubic,
      reverseCurve: AppMotion.easeOut,
    );
  }

  @override
  void dispose() {
    _curved.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  void _handleTapDown(TapDownDetails _) {
    if (widget.onTap == null && widget.onLongPress == null) return;
    if (!MediaQuery.disableAnimationsOf(context)) {
      _ctrl.forward();
    }
  }

  void _handleTapUp(TapUpDetails _) {
    if (_ctrl.value > 0) {
      _ctrl.reverse();
    }
  }

  void _handleTapCancel() {
    if (_ctrl.value > 0) {
      _ctrl.reverse();
    }
  }

  void _handleTap() {
    if (widget.enableHaptic) {
      HapticFeedback.lightImpact();
    }
    // If quick tap didn't reach full press, give a brief crisp pulse and release
    if (!MediaQuery.disableAnimationsOf(context) && _ctrl.value < 0.35) {
      _ctrl.forward().then((_) {
        if (mounted) _ctrl.reverse();
      });
    } else if (_ctrl.value > 0) {
      _ctrl.reverse();
    }
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    final maxCompression = (0.045 * widget.intensity).clamp(0.015, 0.07);

    return GestureDetector(
      onTapDown: enabled ? _handleTapDown : null,
      onTapUp: enabled ? _handleTapUp : null,
      onTapCancel: enabled ? _handleTapCancel : null,
      onTap: widget.onTap != null ? _handleTap : null,
      onLongPress: widget.onLongPress,
      behavior: HitTestBehavior.opaque,
      child: AnimatedBuilder(
        animation: _curved,
        builder: (context, child) {
          final scale = 1.0 - (_curved.value * maxCompression);
          if (scale == 1.0) return child!;
          return Transform.scale(
            scale: scale,
            child: child,
          );
        },
        child: widget.child,
      ),
    );
  }
}
