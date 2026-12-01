import 'package:daniewatch_app/core/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Provides a shared, lifecycle- and viewport-aware shimmer animation to
/// descendant [ShimmerBox] widgets so an entire section or grid shares ONE
/// [AnimationController] and ZERO `ShaderMask` (`saveLayer`) GPU buffers.
class _InheritedShimmerAnimation extends InheritedWidget {
  final Animation<double> animation;

  const _InheritedShimmerAnimation({
    required this.animation,
    required super.child,
  });

  static Animation<double>? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_InheritedShimmerAnimation>()
        ?.animation;
  }

  @override
  bool updateShouldNotify(covariant _InheritedShimmerAnimation oldWidget) =>
      animation != oldWidget.animation;
}

/// A single shimmer placeholder box.
/// Uses a zero-`saveLayer` [DecoratedBox] driven by an ancestor [ShimmerGroup]
/// (or its own controller if [animate] is true), wrapped in a [RepaintBoundary].
class ShimmerBox extends StatelessWidget {
  final double width;
  final double height;
  final double borderRadius;
  final bool animate;

  const ShimmerBox({
    super.key,
    required this.width,
    required this.height,
    this.borderRadius = 10,
    this.animate = false,
  });

  @override
  Widget build(BuildContext context) {
    final groupAnimation = _InheritedShimmerAnimation.maybeOf(context);

    if (groupAnimation != null) {
      return RepaintBoundary(
        child: _AnimatedPulseBox(
          width: width,
          height: height,
          borderRadius: borderRadius,
          animation: groupAnimation,
        ),
      );
    }

    if (!animate) {
      return SizedBox(
        width: width,
        height: height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(borderRadius),
          ),
        ),
      );
    }

    return ShimmerGroup(
      child: Builder(
        builder: (innerContext) {
          final anim = _InheritedShimmerAnimation.maybeOf(innerContext);
          if (anim == null) {
            return SizedBox(
              width: width,
              height: height,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(borderRadius),
                ),
              ),
            );
          }
          return _AnimatedPulseBox(
            width: width,
            height: height,
            borderRadius: borderRadius,
            animation: anim,
          );
        },
      ),
    );
  }
}

class _AnimatedPulseBox extends StatelessWidget {
  final double width;
  final double height;
  final double borderRadius;
  final Animation<double> animation;

  const _AnimatedPulseBox({
    required this.width,
    required this.height,
    required this.borderRadius,
    required this.animation,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(borderRadius);
    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) {
        final t = animation.value;
        final color = Color.lerp(
          AppColors.surface,
          AppColors.surfaceElevated,
          t,
        )!;
        return SizedBox(
          width: width,
          height: height,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color,
              borderRadius: radius,
            ),
          ),
        );
      },
    );
  }
}

/// Wraps multiple shimmer placeholders in a single [AnimationController] and
/// [RepaintBoundary], automatically stopping the controller when hidden
/// ([TickerMode]), backgrounded, reduced-motion is enabled, or scrolled offscreen.
class ShimmerGroup extends StatefulWidget {
  final Widget child;
  const ShimmerGroup({super.key, required this.child});

  @override
  State<ShimmerGroup> createState() => _ShimmerGroupState();
}

class _ShimmerGroupState extends State<ShimmerGroup>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  late final Animation<double> _curvedAnimation;
  ScrollPosition? _scrollPosition;
  bool _isInViewport = true;
  bool _isAppResumed = true;
  bool _tickerEnabled = true;
  bool _disableAnimations = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
    _curvedAnimation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeInOut,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _checkViewportVisibility();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _disableAnimations = MediaQuery.disableAnimationsOf(context);

    final newPos = Scrollable.maybeOf(context)?.position;
    if (newPos != _scrollPosition) {
      _scrollPosition?.removeListener(_checkViewportVisibility);
      _scrollPosition = newPos;
      _scrollPosition?.addListener(_checkViewportVisibility);
    }

    _syncControllerState();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed != _isAppResumed) {
      _isAppResumed = resumed;
      _syncControllerState();
    }
  }

  void _checkViewportVisibility() {
    if (!mounted) return;
    final pos = _scrollPosition;
    if (pos == null || !pos.hasPixels || !pos.hasContentDimensions) {
      if (!_isInViewport) {
        _isInViewport = true;
        _syncControllerState();
      }
      return;
    }

    final ro = context.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return;

    final viewport = RenderAbstractViewport.maybeOf(ro);
    if (viewport == null) return;

    final revealOffset = viewport.getOffsetToReveal(ro, 0.0).offset;
    final extent = pos.axis == Axis.vertical ? ro.size.height : ro.size.width;
    final visible = revealOffset + extent >= pos.pixels - 80 &&
        revealOffset <= pos.pixels + pos.viewportDimension + 80;

    if (visible != _isInViewport) {
      _isInViewport = visible;
      _syncControllerState();
    }
  }

  void _syncControllerState() {
    final shouldAnimate = _tickerEnabled &&
        !_disableAnimations &&
        _isAppResumed &&
        _isInViewport;
    if (shouldAnimate) {
      if (!_controller.isAnimating) {
        _controller.repeat(reverse: true);
      }
    } else {
      if (_controller.isAnimating) {
        _controller.stop();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollPosition?.removeListener(_checkViewportVisibility);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: _InheritedShimmerAnimation(
        animation: _curvedAnimation,
        child: widget.child,
      ),
    );
  }
}

/// A grid of shimmer placeholders (for loading states).
class ShimmerGrid extends StatelessWidget {
  const ShimmerGrid({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: ShimmerGroup(
        child: GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            childAspectRatio: 0.55,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
          ),
          itemCount: 9,
          itemBuilder: (_, __) => const ShimmerBox(
            width: double.infinity,
            height: double.infinity,
            borderRadius: 10,
          ),
        ),
      ),
    );
  }
}
