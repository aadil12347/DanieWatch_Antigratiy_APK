import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';
import 'player_controller.dart';

class PlayerGestures extends StatefulWidget {
  final PlayerController controller;
  final Widget child;

  const PlayerGestures({
    super.key,
    required this.controller,
    required this.child,
  });

  @override
  State<PlayerGestures> createState() => _PlayerGesturesState();
}

class _PlayerGesturesState extends State<PlayerGestures>
    with TickerProviderStateMixin {
  // ─── Gesture state ──────────────────────────────────────────────────────
  bool _isHorizontalDrag = false;
  bool _isVerticalDrag = false;
  bool _isLeftSide = false;

  // ─── Double-tap seek ────────────────────────────────────────────────────
  bool _showLeftSeek = false;
  bool _showRightSeek = false;
  int _seekSeconds = 0;
  Timer? _seekResetTimer;

  // ─── Long-press 2x speed ───────────────────────────────────────────────
  bool _isLongPressing = false;
  double _savedSpeed = 1.0;

  // ─── Swipe seek ────────────────────────────────────────────────────────
  Duration _seekPreviewPosition = Duration.zero;
  Duration _seekStartPosition = Duration.zero;

  // ─── Volume/Brightness with ValueNotifiers for lag-free localized indicator updates ───
  double _currentVolume = 0.5;
  double _currentBrightness = 0.5;
  final ValueNotifier<double> _volumeNotifier = ValueNotifier<double>(0.5);
  final ValueNotifier<double> _brightnessNotifier = ValueNotifier<double>(0.5);
  final ValueNotifier<bool> _showVolumeNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _showBrightnessNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _showSeekPreviewNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<Duration> _seekPreviewPosNotifier = ValueNotifier<Duration>(Duration.zero);

  // Platform channel throttlers (independent for brightness vs volume)
  int _lastBrightnessCallMs = 0;
  int _lastVolumeCallMs = 0;
  double? _pendingBrightness;
  double? _pendingVolume;
  Timer? _brightnessThrottleTimer;
  Timer? _volumeThrottleTimer;
  Timer? _volumeIndicatorTimer;
  Timer? _brightnessIndicatorTimer;
  bool _brightnessModified = false;

  // ─── Pinch-to-zoom (YouTube style: Zoomed to fill vs Original) ───────────
  final Map<int, Offset> _pointerPositions = {};
  double? _initialPinchDistance;
  bool _pinchTriggered = false;
  bool _showPinchToast = false;
  bool _pinchToastIsFill = false;
  Timer? _pinchToastTimer;

  // ─── Animations ────────────────────────────────────────────────────────
  late AnimationController _leftSeekAnim;
  late AnimationController _rightSeekAnim;
  late AnimationController _speedPillAnim;

  @override
  void initState() {
    super.initState();
    _leftSeekAnim = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 400));
    _rightSeekAnim = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 400));
    _speedPillAnim = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 200));
    widget.controller.volumeNotifier.addListener(_onSharedVolumeChanged);
    _initVolumeAndBrightness();
  }

  void _onSharedVolumeChanged() {
    if (!mounted) return;
    final v = widget.controller.volumeNotifier.value;
    _currentVolume = v;
    _volumeNotifier.value = v;
  }

  Future<void> _initVolumeAndBrightness() async {
    try {
      VolumeController.instance.showSystemUI = false;
      _currentVolume = await VolumeController.instance.getVolume();
      _currentBrightness = await ScreenBrightness().current;
    } catch (_) {
      _currentVolume = 0.5;
      _currentBrightness = 0.5;
    }
    if (!mounted) return;
    _volumeNotifier.value = _currentVolume;
    widget.controller.volumeNotifier.value = _currentVolume;
    _brightnessNotifier.value = _currentBrightness;
  }

  void _throttledSetBrightness(double val) {
    _brightnessModified = true;
    _pendingBrightness = val;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastBrightnessCallMs >= 24) {
      _lastBrightnessCallMs = now;
      final target = _pendingBrightness!;
      _pendingBrightness = null;
      try {
        ScreenBrightness().setScreenBrightness(target);
      } catch (_) {}
    } else {
      _brightnessThrottleTimer?.cancel();
      _brightnessThrottleTimer = Timer(const Duration(milliseconds: 24), () {
        if (!mounted || _pendingBrightness == null) return;
        _lastBrightnessCallMs = DateTime.now().millisecondsSinceEpoch;
        final target = _pendingBrightness!;
        _pendingBrightness = null;
        try {
          ScreenBrightness().setScreenBrightness(target);
        } catch (_) {}
      });
    }
  }

  void _throttledSetVolume(double val) {
    _pendingVolume = val;
    widget.controller.volumeNotifier.value = val;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastVolumeCallMs >= 24) {
      _lastVolumeCallMs = now;
      final target = _pendingVolume!;
      _pendingVolume = null;
      try {
        VolumeController.instance.showSystemUI = false;
        VolumeController.instance.setVolume(target);
      } catch (_) {}
    } else {
      _volumeThrottleTimer?.cancel();
      _volumeThrottleTimer = Timer(const Duration(milliseconds: 24), () {
        if (!mounted || _pendingVolume == null) return;
        _lastVolumeCallMs = DateTime.now().millisecondsSinceEpoch;
        final target = _pendingVolume!;
        _pendingVolume = null;
        try {
          VolumeController.instance.showSystemUI = false;
          VolumeController.instance.setVolume(target);
        } catch (_) {}
      });
    }
  }

  @override
  void dispose() {
    widget.controller.volumeNotifier.removeListener(_onSharedVolumeChanged);
    _brightnessThrottleTimer?.cancel();
    _volumeThrottleTimer?.cancel();
    _volumeIndicatorTimer?.cancel();
    _brightnessIndicatorTimer?.cancel();
    if (_isLongPressing) {
      widget.controller.setPlaybackSpeed(_savedSpeed);
    }
    if (_brightnessModified) {
      try {
        ScreenBrightness().resetScreenBrightness();
      } catch (_) {}
    }
    try {
      VolumeController.instance.showSystemUI = true;
    } catch (_) {}
    _volumeNotifier.dispose();
    _brightnessNotifier.dispose();
    _showVolumeNotifier.dispose();
    _showBrightnessNotifier.dispose();
    _showSeekPreviewNotifier.dispose();
    _seekPreviewPosNotifier.dispose();
    _pinchToastTimer?.cancel();
    _seekResetTimer?.cancel();
    _leftSeekAnim.dispose();
    _rightSeekAnim.dispose();
    _speedPillAnim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;

    return Stack(
      children: [
        // Video layer + gesture detector wrapped with raw multi-touch listener for pinch
        Listener(
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerUp,
          onPointerCancel: _onPointerCancel,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _onTap,
            onDoubleTapDown: (details) => _onDoubleTapDown(details, context),
            onDoubleTap: () {},
            onLongPressStart: _onLongPressStart,
            onLongPressEnd: _onLongPressEnd,
            onLongPressCancel: _onLongPressCancel,
            onVerticalDragStart: _onVerticalDragStart,
            onVerticalDragUpdate: _onVerticalDragUpdate,
            onVerticalDragEnd: _onVerticalDragEnd,
            onVerticalDragCancel: _onVerticalDragCancel,
            onHorizontalDragStart: _onHorizontalDragStart,
            onHorizontalDragUpdate: _onHorizontalDragUpdate,
            onHorizontalDragEnd: _onHorizontalDragEnd,
            onHorizontalDragCancel: _onHorizontalDragCancel,
            child: RepaintBoundary(child: widget.child),
          ),
        ),

        // YouTube-style Pinch-to-Zoom Toast Pill (Top Center)
        if (_showPinchToast)
          Positioned(
            top: 40,
            left: 0,
            right: 0,
            child: Center(
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0.0, end: 1.0),
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                builder: (context, val, child) {
                  return Opacity(
                    opacity: val,
                    child: Transform.scale(
                      scale: 0.90 + (0.10 * val),
                      child: child,
                    ),
                  );
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xE614151F),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.20),
                      width: 1.0,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Colors.black87,
                        blurRadius: 18,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _pinchToastIsFill ? Icons.fullscreen_rounded : Icons.fit_screen_rounded,
                        color: _pinchToastIsFill ? const Color(0xFFE50914) : Colors.white,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _pinchToastIsFill ? 'Zoomed to fill' : 'Original',
                        style: GoogleFonts.inter(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.1,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

        // Left double-tap seek ripple
        if (_showLeftSeek)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: screenWidth * 0.4,
            child: _SeekRipple(
              isForward: false,
              seconds: _seekSeconds,
              animation: _leftSeekAnim,
            ),
          ),

        // Right double-tap seek ripple
        if (_showRightSeek)
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: screenWidth * 0.4,
            child: _SeekRipple(
              isForward: true,
              seconds: _seekSeconds,
              animation: _rightSeekAnim,
            ),
          ),

        // 2X Speed Cinema Capsule (top center)
        if (_isLongPressing)
          Positioned(
            top: 18,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Center(
                child: FadeTransition(
                  opacity: _speedPillAnim,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xF012141E),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.20),
                        width: 1,
                      ),
                      boxShadow: const [
                        BoxShadow(
                          color: Colors.black54,
                          blurRadius: 14,
                          offset: Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.fast_forward_rounded,
                          color: AppColors.primaryOnGlass,
                          size: 15,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          '2.0× Speed',
                          style: GoogleFonts.inter(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.1,
                            fontFeatures: AppTheme.tabularNums,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),

        // Horizontal swipe seek preview overlay
        ValueListenableBuilder<bool>(
          valueListenable: _showSeekPreviewNotifier,
          builder: (context, show, _) {
            if (!show) return const SizedBox.shrink();
            return ValueListenableBuilder<Duration>(
              valueListenable: _seekPreviewPosNotifier,
              builder: (context, pos, _) {
                return Center(
                  child: _buildSwipeSeekOverlay(pos),
                );
              },
            );
          },
        ),

        // Volume indicator (LEFT side — opposite to right-side drag gesture so hand never blocks it)
        ValueListenableBuilder<bool>(
          valueListenable: _showVolumeNotifier,
          builder: (context, show, _) {
            if (!show) return const SizedBox.shrink();
            return Positioned(
              left: 28,
              top: 0,
              bottom: 0,
              child: Center(
                child: ValueListenableBuilder<double>(
                  valueListenable: _volumeNotifier,
                  builder: (context, vol, _) {
                    return _VerticalIndicator(
                      value: vol,
                      icon: vol > 0.5
                          ? Icons.volume_up_rounded
                          : (vol > 0 ? Icons.volume_down_rounded : Icons.volume_mute_rounded),
                      label: '${(vol * 100).toInt()}%',
                      title: 'Volume',
                    );
                  },
                ),
              ),
            );
          },
        ),

        // Brightness indicator (RIGHT side — opposite to left-side drag gesture so hand never blocks it)
        ValueListenableBuilder<bool>(
          valueListenable: _showBrightnessNotifier,
          builder: (context, show, _) {
            if (!show) return const SizedBox.shrink();
            return Positioned(
              right: 28,
              top: 0,
              bottom: 0,
              child: Center(
                child: ValueListenableBuilder<double>(
                  valueListenable: _brightnessNotifier,
                  builder: (context, bri, _) {
                    return _VerticalIndicator(
                      value: bri,
                      icon: bri > 0.6
                          ? Icons.brightness_7_rounded
                          : (bri > 0.3 ? Icons.brightness_6_rounded : Icons.brightness_5_rounded),
                      label: '${(bri * 100).toInt()}%',
                      title: 'Brightness',
                    );
                  },
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildSwipeSeekOverlay(Duration previewPos) {
    final diff = previewPos - _seekStartPosition;
    final isForward = diff.inMilliseconds >= 0;
    final diffSeconds = (diff.inMilliseconds.abs() / 1000).round();
    final diffText = isForward ? '+${diffSeconds}s' : '-${diffSeconds}s';
    final totalMs = widget.controller.duration.inMilliseconds;
    final previewProgress = totalMs > 0
        ? (previewPos.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;

    return Container(
      constraints: const BoxConstraints(minWidth: 176),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      decoration: BoxDecoration(
        color: const Color(0xF212141E),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.16), width: 1),
        boxShadow: const [
          BoxShadow(
            color: Colors.black87,
            blurRadius: 24,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.20),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: AppColors.primaryOnGlass.withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isForward
                      ? Icons.fast_forward_rounded
                      : Icons.fast_rewind_rounded,
                  color: AppColors.primaryOnGlass,
                  size: 15,
                ),
                const SizedBox(width: 4),
                Text(
                  diffText,
                  style: GoogleFonts.inter(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    fontFeatures: AppTheme.tabularNums,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                _formatDuration(previewPos),
                style: GoogleFonts.plusJakartaSans(
                  color: Colors.white,
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.3,
                  fontFeatures: AppTheme.tabularNums,
                ),
              ),
              Text(
                '  /  ${_formatDuration(widget.controller.duration)}',
                style: GoogleFonts.inter(
                  color: Colors.white.withValues(alpha: 0.55),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  fontFeatures: AppTheme.tabularNums,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: 148,
            height: 3.5,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: previewProgress,
                backgroundColor: Colors.white.withValues(alpha: 0.16),
                valueColor: const AlwaysStoppedAnimation<Color>(
                  AppColors.primary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─── Single tap ─────────────────────────────────────────────────────────

  void _onTap() {
    if (widget.controller.isLocked) {
      widget.controller.showControls();
      return;
    }
    widget.controller.toggleControls();
  }

  // ─── Pinch-to-zoom Pointer Handlers (YouTube style) ──────────────────────

  void _onPointerDown(PointerDownEvent event) {
    _pointerPositions[event.pointer] = event.position;
    if (_pointerPositions.length == 2) {
      final pts = _pointerPositions.values.toList();
      _initialPinchDistance = (pts[0] - pts[1]).distance;
      _pinchTriggered = false;
      // Abort any ongoing vertical / horizontal drag so it doesn't conflict with pinch
      if (_isVerticalDrag) {
        _isVerticalDrag = false;
        _showVolumeNotifier.value = false;
        _showBrightnessNotifier.value = false;
      }
      if (_isHorizontalDrag) {
        _isHorizontalDrag = false;
        _showSeekPreviewNotifier.value = false;
      }
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    _pointerPositions[event.pointer] = event.position;
    if (_pointerPositions.length >= 2 &&
        _initialPinchDistance != null &&
        _initialPinchDistance! > 20) {
      final pts = _pointerPositions.values.toList();
      final currentDistance = (pts[0] - pts[1]).distance;
      final scale = currentDistance / _initialPinchDistance!;

      if (!_pinchTriggered) {
        if (scale >= 1.15) {
          // Pinch Zoom Out / Spread fingers -> Zoomed to fill (BoxFit.cover)
          _pinchTriggered = true;
          _triggerPinch(fill: true);
        } else if (scale <= 0.85) {
          // Pinch Zoom In / Contract fingers -> Original / Fit screen (BoxFit.contain)
          _pinchTriggered = true;
          _triggerPinch(fill: false);
        }
      }
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    _pointerPositions.remove(event.pointer);
    if (_pointerPositions.length < 2) {
      _initialPinchDistance = null;
      _pinchTriggered = false;
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _pointerPositions.remove(event.pointer);
    if (_pointerPositions.length < 2) {
      _initialPinchDistance = null;
      _pinchTriggered = false;
    }
  }

  void _triggerPinch({required bool fill}) {
    if (widget.controller.isLocked) return;

    // Subtle crisp tactile vibration on pinch zoom in and out
    HapticFeedback.lightImpact();

    final targetMode = fill ? VideoResizeMode.fill : VideoResizeMode.fit;
    widget.controller.setResizeMode(targetMode);
    widget.controller.hideControls();

    _pinchToastTimer?.cancel();
    setState(() {
      _pinchToastIsFill = fill;
      _showPinchToast = true;
    });

    _pinchToastTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) {
        setState(() => _showPinchToast = false);
      }
    });
  }

  // ─── Double-tap seek ────────────────────────────────────────────────────

  void _onDoubleTapDown(TapDownDetails details, BuildContext context) {
    if (widget.controller.isLocked || _pointerPositions.length >= 2) return;

    // Suppress double-tap seek if user is actively tapping control buttons (within 700ms)
    if (widget.controller.isActivelyTappingControls) return;

    final screenWidth = MediaQuery.of(context).size.width;
    final tapX = details.globalPosition.dx;

    // Center Deadzone: Never activate double-tap seek in the center 35% to 65% of the screen.
    // This protects the center controls (Skip Backward, Play/Pause, Skip Forward) and the space between them.
    if (tapX >= screenWidth * 0.35 && tapX <= screenWidth * 0.65) {
      return;
    }

    final isLeft = tapX < screenWidth * 0.35;
    final isRight = tapX > screenWidth * 0.65;
    if (!isLeft && !isRight) return;

    HapticFeedback.lightImpact();

    // YouTube-style cumulative timer: adds 10s on each consecutive tap
    if (_seekResetTimer != null &&
        _seekResetTimer!.isActive &&
        ((isLeft && _showLeftSeek) || (!isLeft && _showRightSeek))) {
      _seekSeconds += 10;
    } else {
      _seekSeconds = 10;
    }

    if (isLeft) {
      widget.controller.skipBackward();
      setState(() {
        _showLeftSeek = true;
        _showRightSeek = false;
      });
      _leftSeekAnim.forward(from: 0);
    } else {
      widget.controller.skipForward();
      setState(() {
        _showRightSeek = true;
        _showLeftSeek = false;
      });
      _rightSeekAnim.forward(from: 0);
    }

    _seekResetTimer?.cancel();
    _seekResetTimer = Timer(const Duration(milliseconds: 750), () {
      if (mounted) {
        setState(() {
          _showLeftSeek = false;
          _showRightSeek = false;
          _seekSeconds = 0;
        });
      }
    });
  }

  // ─── Long-press 2x speed ───────────────────────────────────────────────

  void _onLongPressStart(LongPressStartDetails details) {
    if (widget.controller.isLocked || _pointerPositions.length >= 2) return;
    _savedSpeed = widget.controller.playbackSpeed;
    widget.controller.setPlaybackSpeed(2.0);
    setState(() => _isLongPressing = true);
    _speedPillAnim.forward();
  }

  void _onLongPressEnd(LongPressEndDetails details) {
    _restoreLongPressSpeed();
  }

  void _onLongPressCancel() {
    _restoreLongPressSpeed();
  }

  void _restoreLongPressSpeed() {
    if (!_isLongPressing) return;
    widget.controller.setPlaybackSpeed(_savedSpeed);
    if (mounted) {
      setState(() => _isLongPressing = false);
      _speedPillAnim.reverse();
    } else {
      _isLongPressing = false;
    }
  }

  // ─── Vertical drag (volume/brightness) ──────────────────────────────────

  void _onVerticalDragStart(DragStartDetails details) {
    if (widget.controller.isLocked || _pointerPositions.length >= 2) return;
    final screenWidth = MediaQuery.of(context).size.width;
    final dx = details.globalPosition.dx;

    if (dx < screenWidth * 0.30) {
      _isLeftSide = true;
      _isVerticalDrag = true;
      _brightnessIndicatorTimer?.cancel();
      _showBrightnessNotifier.value = true;
    } else if (dx > screenWidth * 0.70) {
      _isLeftSide = false;
      _isVerticalDrag = true;
      _volumeIndicatorTimer?.cancel();
      _showVolumeNotifier.value = true;
    } else {
      // Middle 40% of the screen (30% to 70% width) is a dead zone:
      // Vertical swipes here do nothing so the user can easily pull down notification shade
      // or swipe up for system home/PiP gestures without accidental adjustments.
      _isVerticalDrag = false;
    }
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (!_isVerticalDrag || widget.controller.isLocked || _pointerPositions.length >= 2) return;

    final screenHeight = MediaQuery.of(context).size.height;
    final delta = -details.delta.dy / (screenHeight * 0.55);

    if (_isLeftSide) {
      _currentBrightness = (_currentBrightness + delta).clamp(0.0, 1.0);
      _brightnessNotifier.value = _currentBrightness;
      _throttledSetBrightness(_currentBrightness);
    } else {
      _currentVolume = (_currentVolume + delta).clamp(0.0, 1.0);
      _volumeNotifier.value = _currentVolume;
      _throttledSetVolume(_currentVolume);
    }
    // Zero setState here! ValueNotifier updates indicators smoothly without outer overlay rebuilds
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    _finishVerticalDrag();
  }

  void _onVerticalDragCancel() {
    _finishVerticalDrag();
  }

  void _finishVerticalDrag() {
    if (!_isVerticalDrag) return;
    _isVerticalDrag = false;
    _volumeIndicatorTimer?.cancel();
    _brightnessIndicatorTimer?.cancel();
    _volumeIndicatorTimer = Timer(const Duration(milliseconds: 600), () {
      if (mounted) _showVolumeNotifier.value = false;
    });
    _brightnessIndicatorTimer = Timer(const Duration(milliseconds: 600), () {
      if (mounted) _showBrightnessNotifier.value = false;
    });
  }

  // ─── Horizontal drag (swipe seek) ───────────────────────────────────────

  void _onHorizontalDragStart(DragStartDetails details) {
    if (widget.controller.isLocked || _pointerPositions.length >= 2) return;
    _isHorizontalDrag = true;
    _seekStartPosition = widget.controller.position;
    _seekPreviewPosition = widget.controller.position;
    _seekPreviewPosNotifier.value = _seekPreviewPosition;
    _showSeekPreviewNotifier.value = true;
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details) {
    if (!_isHorizontalDrag || widget.controller.isLocked || _pointerPositions.length >= 2) return;

    final screenWidth = MediaQuery.of(context).size.width;
    final delta = details.delta.dx / screenWidth;
    final totalMs = widget.controller.duration.inMilliseconds;
    // Scrub factor
    final seekDeltaMs = (delta * (totalMs > 0 ? totalMs : 60000) * 0.20).toInt();

    _seekPreviewPosition = (_seekPreviewPosition + Duration(milliseconds: seekDeltaMs));
    if (_seekPreviewPosition < Duration.zero) _seekPreviewPosition = Duration.zero;
    if (_seekPreviewPosition > widget.controller.duration && widget.controller.duration > Duration.zero) {
      _seekPreviewPosition = widget.controller.duration;
    }
    _seekPreviewPosNotifier.value = _seekPreviewPosition;
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    if (_isHorizontalDrag && !widget.controller.isLocked) {
      widget.controller.seekTo(_seekPreviewPosition);
    }
    _isHorizontalDrag = false;
    _showSeekPreviewNotifier.value = false;
  }

  void _onHorizontalDragCancel() {
    _isHorizontalDrag = false;
    _showSeekPreviewNotifier.value = false;
  }

  String _formatDuration(Duration d) {
    final hours = d.inHours;
    final minutes = d.inMinutes.remainder(60);
    final seconds = d.inSeconds.remainder(60);
    if (hours > 0) {
      return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
}

// ─── Seek Ripple Widget ────────────────────────────────────────────────────

class _SeekRipple extends StatelessWidget {
  final bool isForward;
  final int seconds;
  final AnimationController animation;

  const _SeekRipple({
    required this.isForward,
    required this.seconds,
    required this.animation,
  });

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: Tween<double>(begin: 0.90, end: 0.0).animate(
        CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
      ),
      child: Container(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: isForward
                ? const Alignment(0.65, 0.0)
                : const Alignment(-0.65, 0.0),
            radius: 0.95,
            colors: [
              Colors.white.withValues(alpha: 0.16),
              AppColors.primary.withValues(alpha: 0.10),
              Colors.transparent,
            ],
            stops: const [0.0, 0.45, 1.0],
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: const Color(0xCC12141E),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
              ),
              child: Icon(
                isForward
                    ? Icons.fast_forward_rounded
                    : Icons.fast_rewind_rounded,
                color: Colors.white,
                size: 28,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                color: const Color(0xCC12141E),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
              ),
              child: Text(
                '${isForward ? '+' : '-'}${seconds}s',
                style: GoogleFonts.inter(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  fontFeatures: AppTheme.tabularNums,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Vertical Volume/Brightness Indicator ──────────────────────────────────

class _VerticalIndicator extends StatelessWidget {
  final double value;
  final IconData icon;
  final String label;
  final String title;

  const _VerticalIndicator({
    required this.value,
    required this.icon,
    required this.label,
    required this.title,
  });

  @override
  Widget build(BuildContext context) {
    final clampedValue = value.clamp(0.0, 1.0);

    return Container(
      width: 44,
      height: 176,
      padding: const EdgeInsets.symmetric(vertical: 13),
      decoration: BoxDecoration(
        color: const Color(0xF012141E),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.16), width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.55),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Icon(icon, color: Colors.white, size: 19),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Container(
                width: 5,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(999),
                ),
                alignment: Alignment.bottomCenter,
                child: FractionallySizedBox(
                  heightFactor: clampedValue,
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: [
                          AppColors.primary,
                          Color(0xFFFF4D5A),
                        ],
                      ),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Text(
            label,
            style: GoogleFonts.inter(
              color: Colors.white,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              fontFeatures: AppTheme.tabularNums,
            ),
          ),
        ],
      ),
    );
  }
}
