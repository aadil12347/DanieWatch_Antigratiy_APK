import 'dart:async';
import 'package:flutter/material.dart';

/// Gesture states for the premium poster interaction system.
enum PosterTouchState {
  /// No interaction — card at rest.
  idle,
  /// Finger is down, waiting to determine intent (< 200ms, < 8px movement).
  pressing,
  /// User moved finger > 8px — scrolling/swiping, cancel all effects.
  dragging,
  /// User held finger stationary > 200ms — "lift" the card.
  longHolding,
}

/// Premium touch interaction handler modeled after Netflix/Apple TV+/Spotify.
///
/// Wraps a child widget and provides:
/// - Scale-down (0.97) on press
/// - Single smooth glow that fades in on touch and fades out on release
/// - NO haptic feedback (visual-only subtle effects)
/// - Clean tap navigation (only fires on stationary taps < 200ms OR on long-hold release)
/// - Scroll-aware cancellation
class PosterTouchHandler extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final ValueChanged<bool>? onLongHold;
  final Color? glowColor;
  final BorderRadius borderRadius;

  const PosterTouchHandler({
    super.key,
    required this.child,
    this.onTap,
    this.onDoubleTap,
    this.onLongHold,
    this.glowColor,
    this.borderRadius = const BorderRadius.all(Radius.circular(20)),
  });

  @override
  State<PosterTouchHandler> createState() => PosterTouchHandlerState();
}

class PosterTouchHandlerState extends State<PosterTouchHandler>
    with SingleTickerProviderStateMixin {
  PosterTouchState _state = PosterTouchState.idle;

  Offset? _startPosition;
  Timer? _longPressTimer;
  DateTime? _pointerDownTime;

  // Double-tap tracking
  Timer? _singleTapTimer;
  DateTime? _lastTapTime;
  Offset? _lastTapPosition;

  // Scale animation
  late AnimationController _scaleController;
  late Animation<double> _scaleAnimation;

  // The scale values for each state
  static const double _pressScale = 0.965;
  static const double _normalScale = 1.0;

  // Movement threshold
  static const double _touchSlop = 8.0;

  // Time before transitioning to long-hold
  static const Duration _longPressDelay = Duration(milliseconds: 200);
  static const Duration _tapThreshold = Duration(seconds: 1);

  double _targetScale = _normalScale;
  bool _isScrolling = false;

  @override
  void initState() {
    super.initState();
    _scaleController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 130),
    );
    _scaleAnimation = Tween<double>(begin: _normalScale, end: _normalScale)
        .animate(CurvedAnimation(
      parent: _scaleController,
      curve: Curves.easeOutCubic,
    ));
  }

  @override
  void dispose() {
    _longPressTimer?.cancel();
    _singleTapTimer?.cancel();
    _scaleController.dispose();
    super.dispose();
  }

  void _animateScale(double target, {Duration? duration}) {
    if (_targetScale == target) return;
    _targetScale = target;
    if (mounted && MediaQuery.disableAnimationsOf(context)) {
      _scaleAnimation = AlwaysStoppedAnimation<double>(target);
      return;
    }

    _scaleAnimation = Tween<double>(
      begin: _scaleAnimation.value,
      end: target,
    ).animate(CurvedAnimation(
      parent: _scaleController
        ..duration = duration ?? const Duration(milliseconds: 135),
      curve: const Cubic(0.2, 0.0, 0.0, 1.0),
    ));
    _scaleController.forward(from: 0.0);
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_isScrolling) return;

    _startPosition = event.position;
    _pointerDownTime = DateTime.now();
    setState(() => _state = PosterTouchState.pressing);

    // Subtle press-down — NO haptic
    _animateScale(_pressScale);

    // Start long-press timer
    _longPressTimer?.cancel();
    _longPressTimer = Timer(_longPressDelay, () {
      if (_state == PosterTouchState.pressing && mounted) {
        setState(() => _state = PosterTouchState.longHolding);
        widget.onLongHold?.call(true);
      }
    });
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_state == PosterTouchState.idle || _state == PosterTouchState.dragging) return;

    final distance = (event.position - (_startPosition ?? event.position)).distance;
    if (distance > _touchSlop) {
      _longPressTimer?.cancel();
      _singleTapTimer?.cancel();
      _lastTapTime = null;
      _lastTapPosition = null;
      if (_state == PosterTouchState.longHolding) {
        widget.onLongHold?.call(false);
      }
      setState(() => _state = PosterTouchState.dragging);
      // Keep card pinched — only release on pointer up
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    _longPressTimer?.cancel();

    final previousState = _state;
    final holdDuration = _pointerDownTime != null
        ? DateTime.now().difference(_pointerDownTime!)
        : Duration.zero;
    _pointerDownTime = null;
    final pos = event.position;

    setState(() => _state = PosterTouchState.idle);
    _animateScale(_normalScale);

    switch (previousState) {
      case PosterTouchState.pressing:
        _handleTap(pos);
        break;
      case PosterTouchState.longHolding:
        widget.onLongHold?.call(false);
        if (holdDuration < _tapThreshold) {
          _handleTap(pos);
        }
        break;
      case PosterTouchState.dragging:
        break;
      case PosterTouchState.idle:
        break;
    }
  }

  void _handleTap(Offset pos) {
    if (widget.onDoubleTap == null) {
      widget.onTap?.call();
      return;
    }

    final now = DateTime.now();
    if (_lastTapTime != null &&
        now.difference(_lastTapTime!) < const Duration(milliseconds: 210) &&
        _lastTapPosition != null &&
        (pos - _lastTapPosition!).distance < 40.0) {
      // Double-tap detected: cancel pending single-tap and trigger double-tap
      _singleTapTimer?.cancel();
      _lastTapTime = null;
      _lastTapPosition = null;
      widget.onDoubleTap?.call();
    } else {
      // First tap: snappier 210ms debounce window before navigation
      _lastTapTime = now;
      _lastTapPosition = pos;
      _singleTapTimer?.cancel();
      _singleTapTimer = Timer(const Duration(milliseconds: 210), () {
        _lastTapTime = null;
        _lastTapPosition = null;
        if (!mounted || _isScrolling) return;
        widget.onTap?.call();
      });
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _longPressTimer?.cancel();
    _singleTapTimer?.cancel();
    _lastTapTime = null;
    _lastTapPosition = null;
    if (_state == PosterTouchState.longHolding) {
      widget.onLongHold?.call(false);
    }
    setState(() => _state = PosterTouchState.idle);
    _animateScale(_normalScale);
  }

  /// Called by parent scroll containers to cancel active touch states.
  void cancelTouch() {
    _longPressTimer?.cancel();
    _singleTapTimer?.cancel();
    _lastTapTime = null;
    _lastTapPosition = null;
    if (_state == PosterTouchState.longHolding) {
      widget.onLongHold?.call(false);
    }
    if (_state != PosterTouchState.idle) {
      setState(() => _state = PosterTouchState.idle);
      _animateScale(_normalScale);
    }
  }

  /// Track parent scroll state to avoid activating press during scroll.
  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification is ScrollStartNotification) {
      _isScrolling = true;
      cancelTouch();
    } else if (notification is ScrollEndNotification) {
      _isScrolling = false;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: _handleScrollNotification,
      child: Listener(
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: AnimatedBuilder(
          animation: _scaleAnimation,
          builder: (context, child) {
            return Transform.scale(
              scale: _scaleAnimation.value,
              child: RepaintBoundary(child: child),
            );
          },
          child: widget.child,
        ),
      ),
    );
  }
}
