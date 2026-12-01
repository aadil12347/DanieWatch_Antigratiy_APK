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
  bool _volumeBoundaryTicked = false;
  bool _brightnessBoundaryTicked = false;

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

  // ─── Volume/Brightness with ValueNotifiers for zero-jank localized updates ───
  double _currentVolume = 0.5;
  double _currentBrightness = 0.5;
  final ValueNotifier<double> _volumeNotifier = ValueNotifier<double>(0.5);
  final ValueNotifier<double> _brightnessNotifier = ValueNotifier<double>(0.5);
  final ValueNotifier<bool> _showVolumeNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _showBrightnessNotifier =
      ValueNotifier<bool>(false);
  final ValueNotifier<bool> _showSeekPreviewNotifier =
      ValueNotifier<bool>(false);
  final ValueNotifier<Duration> _seekPreviewPosNotifier =
      ValueNotifier<Duration>(Duration.zero);

  int _lastBrightnessCallMs = 0;
  int _lastVolumeCallMs = 0;
  double? _pendingBrightness;
  double? _pendingVolume;
  Timer? _brightnessThrottleTimer;
  Timer? _volumeThrottleTimer;
  Timer? _volumeIndicatorTimer;
  Timer? _brightnessIndicatorTimer;
  bool _brightnessModified = false;

  // ─── Pinch-to-zoom (Zoomed to fill vs Original) ─────────────────────────
  final Map<int, Offset> _pointerPositions = {};
  double? _initialPinchDistance;
  bool _pinchTriggered = false;

  // ─── Animations ────────────────────────────────────────────────────────
  late AnimationController _leftSeekAnim;
  late AnimationController _rightSeekAnim;
  late AnimationController _speedPillAnim;

  @override
  void initState() {
    super.initState();
    _leftSeekAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 460),
    );
    _rightSeekAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 460),
    );
    _speedPillAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    );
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

        // Left double-tap curved seek ripple
        if (_showLeftSeek)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: screenWidth * 0.42,
            child: IgnorePointer(
              child: RepaintBoundary(
                child: _SeekRipple(
                  isForward: false,
                  seconds: _seekSeconds,
                  animation: _leftSeekAnim,
                ),
              ),
            ),
          ),

        // Right double-tap curved seek ripple
        if (_showRightSeek)
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: screenWidth * 0.42,
            child: IgnorePointer(
              child: RepaintBoundary(
                child: _SeekRipple(
                  isForward: true,
                  seconds: _seekSeconds,
                  animation: _rightSeekAnim,
                ),
              ),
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
                        color: Colors.white.withValues(alpha: 0.22),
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
                  child: IgnorePointer(
                    child: RepaintBoundary(
                      child: _buildSwipeSeekOverlay(pos),
                    ),
                  ),
                );
              },
            );
          },
        ),

        // Volume HUD Pill (LEFT side — opposite to right-hand swipe)
        Positioned(
          left: 28,
          top: 0,
          bottom: 0,
          child: Center(
            child: IgnorePointer(
              child: ValueListenableBuilder<bool>(
                valueListenable: _showVolumeNotifier,
                builder: (context, show, _) {
                  return AnimatedSwitcher(
                    duration: const Duration(milliseconds: 170),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (child, anim) => FadeTransition(
                      opacity: anim,
                      child: ScaleTransition(
                        scale: Tween<double>(begin: 0.92, end: 1.0)
                            .animate(anim),
                        child: child,
                      ),
                    ),
                    child: !show
                        ? const SizedBox.shrink()
                        : ValueListenableBuilder<double>(
                            key: const ValueKey('vol-hud'),
                            valueListenable: _volumeNotifier,
                            builder: (context, vol, _) {
                              return _VerticalIndicator(
                                value: vol,
                                icon: vol > 0.5
                                    ? Icons.volume_up_rounded
                                    : (vol > 0.01
                                        ? Icons.volume_down_rounded
                                        : Icons.volume_off_rounded),
                                label: '${(vol * 100).round()}%',
                                caption: 'VOL',
                              );
                            },
                          ),
                  );
                },
              ),
            ),
          ),
        ),

        // Brightness HUD Pill (RIGHT side — opposite to left-hand swipe)
        Positioned(
          right: 28,
          top: 0,
          bottom: 0,
          child: Center(
            child: IgnorePointer(
              child: ValueListenableBuilder<bool>(
                valueListenable: _showBrightnessNotifier,
                builder: (context, show, _) {
                  return AnimatedSwitcher(
                    duration: const Duration(milliseconds: 170),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (child, anim) => FadeTransition(
                      opacity: anim,
                      child: ScaleTransition(
                        scale: Tween<double>(begin: 0.92, end: 1.0)
                            .animate(anim),
                        child: child,
                      ),
                    ),
                    child: !show
                        ? const SizedBox.shrink()
                        : ValueListenableBuilder<double>(
                            key: const ValueKey('bri-hud'),
                            valueListenable: _brightnessNotifier,
                            builder: (context, bri, _) {
                              return _VerticalIndicator(
                                value: bri,
                                icon: bri > 0.65
                                    ? Icons.brightness_high_rounded
                                    : (bri > 0.3
                                        ? Icons.brightness_medium_rounded
                                        : Icons.brightness_low_rounded),
                                label: '${(bri * 100).round()}%',
                                caption: 'BRI',
                              );
                            },
                          ),
                  );
                },
              ),
            ),
          ),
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
      constraints: const BoxConstraints(minWidth: 184),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      decoration: BoxDecoration(
        color: const Color(0xF212141E),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.16),
          width: 1,
        ),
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
              color: AppColors.primary.withValues(alpha: 0.22),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: AppColors.primaryOnGlass.withValues(alpha: 0.38),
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
            width: 152,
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
    if (widget.controller.isAmbientPauseVisible) {
      widget.controller.dismissAmbientPauseToControls();
      return;
    }
    widget.controller.toggleControls();
  }

  // ─── Pinch-to-zoom Pointer Handlers ─────────────────────────────────────

  void _onPointerDown(PointerDownEvent event) {
    _pointerPositions[event.pointer] = event.position;
    if (_pointerPositions.length == 2) {
      final pts = _pointerPositions.values.toList();
      _initialPinchDistance = (pts[0] - pts[1]).distance;
      _pinchTriggered = false;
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
          _pinchTriggered = true;
          _triggerPinch(fill: true);
        } else if (scale <= 0.85) {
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
    HapticFeedback.lightImpact();
    widget.controller.onUserInteraction();
    final targetMode = fill ? VideoResizeMode.fill : VideoResizeMode.fit;
    widget.controller.setResizeMode(targetMode, showHudToast: true);
    widget.controller.hideControls();
  }

  // ─── Double-tap seek ────────────────────────────────────────────────────

  void _onDoubleTapDown(TapDownDetails details, BuildContext context) {
    if (widget.controller.isLocked || _pointerPositions.length >= 2) return;
    if (widget.controller.isActivelyTappingControls) return;

    final screenWidth = MediaQuery.of(context).size.width;
    final tapX = details.globalPosition.dx;

    // Center Deadzone (35%–65%) protects transport buttons
    if (tapX >= screenWidth * 0.35 && tapX <= screenWidth * 0.65) {
      return;
    }

    final isLeft = tapX < screenWidth * 0.35;
    final isRight = tapX > screenWidth * 0.65;
    if (!isLeft && !isRight) return;

    widget.controller.onUserInteraction();
    HapticFeedback.lightImpact();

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
    _seekResetTimer = Timer(const Duration(milliseconds: 780), () {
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
    widget.controller.onUserInteraction();
    HapticFeedback.selectionClick();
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
      widget.controller.onUserInteraction();
      _isLeftSide = true;
      _isVerticalDrag = true;
      _brightnessBoundaryTicked = false;
      _brightnessIndicatorTimer?.cancel();
      _showBrightnessNotifier.value = true;
    } else if (dx > screenWidth * 0.70) {
      widget.controller.onUserInteraction();
      _isLeftSide = false;
      _isVerticalDrag = true;
      _volumeBoundaryTicked = false;
      _volumeIndicatorTimer?.cancel();
      _showVolumeNotifier.value = true;
    } else {
      _isVerticalDrag = false;
    }
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (!_isVerticalDrag ||
        widget.controller.isLocked ||
        _pointerPositions.length >= 2) {
      return;
    }

    final screenHeight = MediaQuery.of(context).size.height;
    final delta = -details.delta.dy / (screenHeight * 0.55);

    if (_isLeftSide) {
      _currentBrightness = (_currentBrightness + delta).clamp(0.0, 1.0);
      final atEdge = _currentBrightness <= 0.001 || _currentBrightness >= 0.999;
      if (atEdge && !_brightnessBoundaryTicked) {
        HapticFeedback.selectionClick();
      }
      _brightnessBoundaryTicked = atEdge;
      _brightnessNotifier.value = _currentBrightness;
      _throttledSetBrightness(_currentBrightness);
    } else {
      _currentVolume = (_currentVolume + delta).clamp(0.0, 1.0);
      final atEdge = _currentVolume <= 0.001 || _currentVolume >= 0.999;
      if (atEdge && !_volumeBoundaryTicked) {
        HapticFeedback.selectionClick();
      }
      _volumeBoundaryTicked = atEdge;
      _volumeNotifier.value = _currentVolume;
      _throttledSetVolume(_currentVolume);
    }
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
    _volumeIndicatorTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) _showVolumeNotifier.value = false;
    });
    _brightnessIndicatorTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) _showBrightnessNotifier.value = false;
    });
  }

  // ─── Horizontal drag (swipe seek) ───────────────────────────────────────

  void _onHorizontalDragStart(DragStartDetails details) {
    if (widget.controller.isLocked || _pointerPositions.length >= 2) return;
    widget.controller.onUserInteraction();
    _isHorizontalDrag = true;
    _seekStartPosition = widget.controller.position;
    _seekPreviewPosition = widget.controller.position;
    _seekPreviewPosNotifier.value = _seekPreviewPosition;
    _showSeekPreviewNotifier.value = true;
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details) {
    if (!_isHorizontalDrag ||
        widget.controller.isLocked ||
        _pointerPositions.length >= 2) {
      return;
    }

    final screenWidth = MediaQuery.of(context).size.width;
    final delta = details.delta.dx / screenWidth;
    final totalMs = widget.controller.duration.inMilliseconds;
    final seekDeltaMs =
        (delta * (totalMs > 0 ? totalMs : 60000) * 0.20).toInt();

    _seekPreviewPosition =
        _seekPreviewPosition + Duration(milliseconds: seekDeltaMs);
    if (_seekPreviewPosition < Duration.zero) {
      _seekPreviewPosition = Duration.zero;
    }
    if (_seekPreviewPosition > widget.controller.duration &&
        widget.controller.duration > Duration.zero) {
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

// ─── Curved Cinema Seek Ripple Widget ──────────────────────────────────────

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
    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) {
        final t = animation.value;
        final fade = (1.0 - Curves.easeInCubic.transform(t)).clamp(0.0, 1.0);
        final chevronSlide = (isForward ? 1.0 : -1.0) * (t * 14.0);

        return Opacity(
          opacity: fade,
          child: ClipPath(
            clipper: _EdgeArcClipper(isRight: isForward),
            child: Container(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: isForward
                      ? const Alignment(0.75, 0.0)
                      : const Alignment(-0.75, 0.0),
                  radius: 0.92,
                  colors: [
                    Colors.white.withValues(alpha: 0.20),
                    AppColors.primary.withValues(alpha: 0.14),
                    Colors.black.withValues(alpha: 0.06),
                  ],
                  stops: const [0.0, 0.55, 1.0],
                ),
              ),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Transform.translate(
                      offset: Offset(chevronSlide, 0),
                      child: Container(
                        width: 54,
                        height: 54,
                        decoration: BoxDecoration(
                          color: const Color(0xD912141E),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.24),
                          ),
                          boxShadow: const [
                            BoxShadow(
                              color: Colors.black54,
                              blurRadius: 12,
                              offset: Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Icon(
                          isForward
                              ? Icons.double_arrow_rounded
                              : Icons.keyboard_double_arrow_left_rounded,
                          color: Colors.white,
                          size: 28,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xE612141E),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: AppColors.primaryOnGlass
                              .withValues(alpha: 0.40),
                        ),
                      ),
                      child: Text(
                        '${isForward ? '+' : '-'}${seconds}s',
                        style: GoogleFonts.inter(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          fontFeatures: AppTheme.tabularNums,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _EdgeArcClipper extends CustomClipper<Path> {
  final bool isRight;

  const _EdgeArcClipper({required this.isRight});

  @override
  Path getClip(Size size) {
    final path = Path();
    if (isRight) {
      path.moveTo(size.width, 0);
      path.lineTo(size.width * 0.28, 0);
      path.quadraticBezierTo(
        -size.width * 0.16,
        size.height * 0.5,
        size.width * 0.28,
        size.height,
      );
      path.lineTo(size.width, size.height);
      path.close();
    } else {
      path.moveTo(0, 0);
      path.lineTo(size.width * 0.72, 0);
      path.quadraticBezierTo(
        size.width * 1.16,
        size.height * 0.5,
        size.width * 0.72,
        size.height,
      );
      path.lineTo(0, size.height);
      path.close();
    }
    return path;
  }

  @override
  bool shouldReclip(_EdgeArcClipper oldClipper) =>
      oldClipper.isRight != isRight;
}

// ─── Vertical Volume/Brightness HUD Pill ───────────────────────────────────

class _VerticalIndicator extends StatelessWidget {
  final double value;
  final IconData icon;
  final String label;
  final String caption;

  const _VerticalIndicator({
    required this.value,
    required this.icon,
    required this.label,
    required this.caption,
  });

  @override
  Widget build(BuildContext context) {
    final clampedValue = value.clamp(0.0, 1.0);

    return RepaintBoundary(
      child: Container(
        width: 48,
        height: 184,
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xF212141E),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.18),
            width: 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.60),
              blurRadius: 20,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Icon(
              icon,
              color: clampedValue <= 0.01
                  ? Colors.white.withValues(alpha: 0.55)
                  : Colors.white,
              size: 19,
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Container(
                  width: 6,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.14),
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
                        boxShadow: [
                          BoxShadow(
                            color: AppColors.primary.withValues(alpha: 0.45),
                            blurRadius: 6,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: GoogleFonts.inter(
                    color: Colors.white,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    fontFeatures: AppTheme.tabularNums,
                  ),
                ),
                Text(
                  caption,
                  style: GoogleFonts.inter(
                    color: Colors.white.withValues(alpha: 0.45),
                    fontSize: 8,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
