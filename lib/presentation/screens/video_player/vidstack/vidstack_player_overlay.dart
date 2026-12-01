import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import '../player_controller.dart';
import 'vidstack_icons.dart';
import 'vidstack_theme.dart';
import 'vidstack_button.dart';
import 'vidstack_slider.dart';
import 'vidstack_volume_slider.dart';
import 'vidstack_settings_popover.dart';

/// Complete Pro Vidstack Player Overlay Layout.
/// Features tactile transport controls, timeline scrubber, speed/quality pills,
/// nested settings popover, screen lock mode, and non-blocking HUD toast pills.
class VidstackPlayerOverlay extends StatefulWidget {
  final PlayerController controller;
  final VoidCallback? onBack;
  final VoidCallback? onPipTap;
  final VoidCallback? onSourceTap;
  final VoidCallback? onSettingsTap;
  final VoidCallback? onAudioTap;
  final VoidCallback? onSubtitleTap;
  final VoidCallback? onSpeedTap;

  const VidstackPlayerOverlay({
    super.key,
    required this.controller,
    this.onBack,
    this.onPipTap,
    this.onSourceTap,
    this.onSettingsTap,
    this.onAudioTap,
    this.onSubtitleTap,
    this.onSpeedTap,
  });

  @override
  State<VidstackPlayerOverlay> createState() => _VidstackPlayerOverlayState();
}

class _VidstackPlayerOverlayState extends State<VidstackPlayerOverlay>
    with TickerProviderStateMixin {
  bool _showSettingsPopover = false;
  bool _isClosingPopover = false;
  VidstackSettingsSubmenu _popoverSubmenu = VidstackSettingsSubmenu.root;
  bool _showCountdownTime = false;

  late final AnimationController _popoverAnimController;
  late final Animation<double> _popoverScaleAnim;
  late final Animation<double> _popoverFadeAnim;

  // ─── Rewind & Forward Rotation + Cumulative Seek Timer ──────────────────
  late final AnimationController _rewindRotateController;
  late final Animation<double> _rewindRotationAnim;
  int _rewindSecondsAccumulated = 0;
  Timer? _rewindTimer;
  bool _showRewindBadge = false;

  late final AnimationController _forwardRotateController;
  late final Animation<double> _forwardRotationAnim;
  int _forwardSecondsAccumulated = 0;
  Timer? _forwardTimer;
  bool _showForwardBadge = false;

  // ─── Locked State Auto-Vanish ──────────────────────────────────────────
  bool _showUnlockButton = true;
  Timer? _unlockVanishTimer;

  @override
  void initState() {
    super.initState();
    _startUnlockVanishTimer();
    _popoverAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 160),
    );
    _popoverScaleAnim = Tween<double>(begin: 0.94, end: 1.0).animate(
      CurvedAnimation(
        parent: _popoverAnimController,
        curve: const Cubic(0.16, 1.0, 0.3, 1.0),
        reverseCurve: Curves.easeInCubic,
      ),
    );
    _popoverFadeAnim = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _popoverAnimController,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      ),
    );

    _rewindRotateController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    );
    _rewindRotationAnim = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(begin: 0.0, end: -0.065)
            .chain(CurveTween(curve: Curves.easeOutCubic)),
        weight: 40,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: -0.065, end: 0.0)
            .chain(CurveTween(curve: const Cubic(0.2, 0.0, 0.0, 1.0))),
        weight: 60,
      ),
    ]).animate(_rewindRotateController);

    _forwardRotateController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    );
    _forwardRotationAnim = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(begin: 0.0, end: 0.065)
            .chain(CurveTween(curve: Curves.easeOutCubic)),
        weight: 40,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: 0.065, end: 0.0)
            .chain(CurveTween(curve: const Cubic(0.2, 0.0, 0.0, 1.0))),
        weight: 60,
      ),
    ]).animate(_forwardRotateController);
  }

  void _handleSkipBackward() {
    widget.controller.markControlInteraction();
    HapticFeedback.lightImpact();
    widget.controller.skipBackward();
    _rewindRotateController.forward(from: 0.0);

    _forwardTimer?.cancel();
    _showForwardBadge = false;
    _forwardSecondsAccumulated = 0;

    _rewindSecondsAccumulated += 10;
    _showRewindBadge = true;
    setState(() {});

    _rewindTimer?.cancel();
    _rewindTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) {
        setState(() {
          _showRewindBadge = false;
          _rewindSecondsAccumulated = 0;
        });
      }
    });
  }

  void _handleSkipForward() {
    widget.controller.markControlInteraction();
    HapticFeedback.lightImpact();
    widget.controller.skipForward();
    _forwardRotateController.forward(from: 0.0);

    _rewindTimer?.cancel();
    _showRewindBadge = false;
    _rewindSecondsAccumulated = 0;

    _forwardSecondsAccumulated += 10;
    _showForwardBadge = true;
    setState(() {});

    _forwardTimer?.cancel();
    _forwardTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) {
        setState(() {
          _showForwardBadge = false;
          _forwardSecondsAccumulated = 0;
        });
      }
    });
  }

  @override
  void dispose() {
    _unlockVanishTimer?.cancel();
    _rewindTimer?.cancel();
    _forwardTimer?.cancel();
    _rewindRotateController.dispose();
    _forwardRotateController.dispose();
    _popoverAnimController.dispose();
    super.dispose();
  }

  void _startUnlockVanishTimer() {
    _unlockVanishTimer?.cancel();
    _unlockVanishTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted) {
        setState(() => _showUnlockButton = false);
      }
    });
  }

  void _revealUnlockButton() {
    setState(() => _showUnlockButton = true);
    _startUnlockVanishTimer();
  }

  void _toggleSettingsPopover(
      [VidstackSettingsSubmenu menu = VidstackSettingsSubmenu.root]) {
    if (_showSettingsPopover && !_isClosingPopover && _popoverSubmenu == menu) {
      _closeSettingsPopover();
    } else {
      _isClosingPopover = false;
      widget.controller.setModalOpen(true);
      setState(() {
        _popoverSubmenu = menu;
        _showSettingsPopover = true;
      });
      _popoverAnimController.forward(from: 0.0);
    }
  }

  void _closeSettingsPopover() {
    if (_showSettingsPopover && !_isClosingPopover) {
      _isClosingPopover = true;
      widget.controller.setModalOpen(false);
      _popoverAnimController.reverse().then((_) {
        if (mounted) {
          setState(() {
            _showSettingsPopover = false;
            _isClosingPopover = false;
            _popoverSubmenu = VidstackSettingsSubmenu.root;
          });
        }
      });
    }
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

  String _getCleanTitle() {
    var t = widget.controller.title.trim();
    if (widget.controller.isTvShow) {
      t = t.replaceAll(
        RegExp(
          r'[\s\-–—:]+(?:Season\s*\d+\s*)?(?:Episode|Ep\.?)\s*\d+.*$',
          caseSensitive: false,
        ),
        '',
      );
      t = t.replaceAll(
        RegExp(r'[\s\-–—:]+S\d+\s*E\d+.*$', caseSensitive: false),
        '',
      );
      t = t.replaceAll(
        RegExp(r'[\s\-–—:]+Season\s*\d+.*$', caseSensitive: false),
        '',
      );
      t = t.replaceAll(
        RegExp(
          r'^(?:Season\s*\d+\s*)?(?:Episode|Ep\.?)\s*\d+[\s\-–—:]*',
          caseSensitive: false,
        ),
        '',
      );
    }
    t = t.trim();
    return t.isEmpty ? widget.controller.title : t;
  }

  double _getPopoverRightOffset(BuildContext context) {
    final safeRight = MediaQuery.of(context).padding.right;

    switch (_popoverSubmenu) {
      case VidstackSettingsSubmenu.subtitles:
        return safeRight + 56.0;
      case VidstackSettingsSubmenu.audio:
        return safeRight + 20.0;
      case VidstackSettingsSubmenu.root:
      case VidstackSettingsSubmenu.speed:
      case VidstackSettingsSubmenu.quality:
      case VidstackSettingsSubmenu.servers:
      case VidstackSettingsSubmenu.aspect:
        return safeRight + 12.0;
    }
  }

  Alignment _getPopoverAlignment() {
    switch (_popoverSubmenu) {
      case VidstackSettingsSubmenu.subtitles:
      case VidstackSettingsSubmenu.audio:
        return Alignment.bottomCenter;
      case VidstackSettingsSubmenu.root:
      case VidstackSettingsSubmenu.speed:
      case VidstackSettingsSubmenu.quality:
      case VidstackSettingsSubmenu.servers:
      case VidstackSettingsSubmenu.aspect:
        return const Alignment(0.40, 1.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        if (widget.controller.isInPip) {
          return const SizedBox.shrink();
        }

        if (widget.controller.isLocked) {
          return _buildLockedOverlay();
        }

        final bool isAlwaysVisibleState =
            widget.controller.state == PlaybackState.extracting ||
                widget.controller.state == PlaybackState.error;

        final bool visible = isAlwaysVisibleState ||
            (widget.controller.controlsVisible &&
                !widget.controller.isAmbientPauseVisible);

        if (!visible && _showSettingsPopover && !_isClosingPopover) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _showSettingsPopover && !_isClosingPopover) {
              _closeSettingsPopover();
            }
          });
        }

        return Stack(
          fit: StackFit.expand,
          children: [
            AnimatedOpacity(
              opacity: visible ? 1.0 : 0.0,
              duration: VidstackTheme.normalAnim,
              curve: Curves.easeOutCubic,
              child: IgnorePointer(
                ignoring: !visible,
                child: _buildFullOverlay(context),
              ),
            ),

            // Floating HUD Toast Pill (Quality Fallback, Aspect Fit, Speed, Audio/Subtitles)
            _buildFloatingToastOverlay(),
          ],
        );
      },
    );
  }

  Widget _buildFloatingToastOverlay() {
    return Positioned(
      top: 58,
      left: 24,
      right: 24,
      child: SafeArea(
        bottom: false,
        child: IgnorePointer(
          child: Center(
            child: ValueListenableBuilder<PlayerToastMessage?>(
              valueListenable: widget.controller.toastNotifier,
              builder: (context, toast, _) {
                return AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  switchInCurve: const Cubic(0.16, 1.0, 0.3, 1.0),
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, anim) => FadeTransition(
                    opacity: anim,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0, -0.18),
                        end: Offset.zero,
                      ).animate(anim),
                      child: child,
                    ),
                  ),
                  child: toast == null
                      ? const SizedBox.shrink()
                      : Container(
                          key: ValueKey(toast.id),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 7.5,
                          ),
                          decoration: BoxDecoration(
                            color: VidstackTheme.surfaceElevate,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: toast.isWarning
                                  ? VidstackTheme.brandBright
                                      .withValues(alpha: 0.48)
                                  : VidstackTheme.borderMedium,
                              width: 1,
                            ),
                            boxShadow: const [
                              BoxShadow(
                                color: Colors.black87,
                                blurRadius: 18,
                                offset: Offset(0, 5),
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                toast.icon,
                                size: 15,
                                color: VidstackTheme.brandBright,
                              ),
                              const SizedBox(width: 7),
                              Flexible(
                                child: Text(
                                  toast.message,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.inter(
                                    color: VidstackTheme.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: -0.1,
                                    fontFeatures: VidstackTheme.tabularNums,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  String _getActiveQualityBadge() {
    if (widget.controller.selectedResolution.isNotEmpty) {
      return widget.controller.selectedResolution.toUpperCase();
    }
    final cur = widget.controller.currentSource;
    if (cur != null) {
      if (cur.quality > 0) return '${cur.quality}P';
      final match = RegExp(r'(\d{3,4}p|4k)', caseSensitive: false)
          .firstMatch(cur.displayName);
      if (match != null) return match.group(1)!.toUpperCase();
    }
    return '';
  }

  // ─── LOCKED OVERLAY ──────────────────────────────────────────────────────

  Widget _buildLockedOverlay() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _revealUnlockButton,
      child: SizedBox.expand(
        child: Stack(
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  child: Row(
                    children: [
                      AnimatedOpacity(
                        opacity: _showUnlockButton ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: VidstackTheme.surfaceGlass,
                            borderRadius: BorderRadius.circular(999),
                            border:
                                Border.all(color: VidstackTheme.borderSubtle),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              VidstackIcon.lock(
                                size: 13,
                                color: VidstackTheme.textMuted,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'Controls Locked',
                                style: GoogleFonts.inter(
                                  color: VidstackTheme.textSecondary,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const Spacer(),
                      AnimatedOpacity(
                        opacity: _showUnlockButton ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        child: IgnorePointer(
                          ignoring: !_showUnlockButton,
                          child: VidstackButton(
                            size: 38,
                            width: 102,
                            backgroundColor: VidstackTheme.surfaceElevate,
                            border: Border.all(
                              color: VidstackTheme.brandBright
                                  .withValues(alpha: 0.65),
                              width: 1.2,
                            ),
                            boxShadow: const [
                              BoxShadow(
                                color: Colors.black54,
                                blurRadius: 14,
                                offset: Offset(0, 4),
                              ),
                            ],
                            tooltip: 'Unlock Controls',
                            onTap: () {
                              HapticFeedback.lightImpact();
                              widget.controller.toggleLock();
                            },
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                VidstackIcon.unlock(
                                  size: 16,
                                  color: VidstackTheme.brandBright,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'Unlock',
                                  style: GoogleFonts.inter(
                                    color: VidstackTheme.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: -0.1,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            _buildFloatingToastOverlay(),
          ],
        ),
      ),
    );
  }

  // ─── FULL CONTROLS OVERLAY ───────────────────────────────────────────────

  Widget _buildFullOverlay(BuildContext context) {
    final safeBottom = MediaQuery.of(context).padding.bottom;
    final popoverBottom = (safeBottom + 56.0).clamp(42.0, 78.0);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (_showSettingsPopover) {
          _closeSettingsPopover();
        } else {
          widget.controller.toggleControls();
        }
      },
      onDoubleTapDown: (details) {
        if (widget.controller.isActivelyTappingControls) return;
        final screenWidth = MediaQuery.of(context).size.width;
        if (details.localPosition.dx < screenWidth * 0.35) {
          _handleSkipBackward();
        } else if (details.localPosition.dx > screenWidth * 0.65) {
          _handleSkipForward();
        }
      },
      onDoubleTap: () {},
      child: Container(
        color: Colors.transparent,
        child: Stack(
          children: [
            // Top Scrim
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 120,
              child: IgnorePointer(
                child: Container(
                  decoration:
                      const BoxDecoration(gradient: VidstackTheme.topScrim),
                ),
              ),
            ),

            // Bottom Scrim
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              height: 144,
              child: IgnorePointer(
                child: Container(
                  decoration:
                      const BoxDecoration(gradient: VidstackTheme.bottomScrim),
                ),
              ),
            ),

            // 1. Top Bar
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: _buildTopBar(context),
            ),

            // 2. Center Playback Controls
            Center(
              child: _buildCenterControls(),
            ),

            // 3. Bottom Controls Deck
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: _buildBottomDeck(context),
            ),

            // 4. Floating Vidstack Settings Popover
            if (_showSettingsPopover)
              AnimatedPositioned(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                right: _getPopoverRightOffset(context),
                bottom: popoverBottom,
                child: FadeTransition(
                  opacity: _popoverFadeAnim,
                  child: ScaleTransition(
                    scale: _popoverScaleAnim,
                    alignment: _getPopoverAlignment(),
                    child: VidstackSettingsPopover(
                      controller: widget.controller,
                      onClose: _closeSettingsPopover,
                      initialMenu: _popoverSubmenu,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ─── TOP BAR ────────────────────────────────────────────────────────────

  Widget _buildTopBar(BuildContext context) {
    final qualityBadge = _getActiveQualityBadge();
    final speed = widget.controller.playbackSpeed;
    final showSpeedChip = (speed - 1.0).abs() > 0.01;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        child: Row(
          children: [
            // Back Button
            VidstackButton(
              isCircle: true,
              size: 40,
              backgroundColor: VidstackTheme.surfaceGlass,
              border: Border.all(color: VidstackTheme.borderSubtle),
              tooltip: 'Back',
              onTap: widget.onBack ?? () => Navigator.of(context).pop(),
              child: VidstackIcon.chevronLeft(
                size: 20,
                color: VidstackTheme.textPrimary,
              ),
            ),

            // Center Title + Episode Pill
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.controller.isTvShow &&
                          widget.controller.season != null &&
                          widget.controller.episode != null) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: VidstackTheme.brandSubtle,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: VidstackTheme.brandBright
                                  .withValues(alpha: 0.45),
                              width: 1,
                            ),
                          ),
                          child: Text(
                            'S${widget.controller.season.toString().padLeft(2, '0')} · E${widget.controller.episode.toString().padLeft(2, '0')}',
                            style: GoogleFonts.inter(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.3,
                              fontFeatures: VidstackTheme.tabularNums,
                            ),
                          ),
                        ),
                        const SizedBox(width: 9),
                      ],
                      Flexible(
                        child: Text(
                          _getCleanTitle(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.plusJakartaSans(
                            color: VidstackTheme.textPrimary,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                            shadows: const [
                              Shadow(color: Colors.black87, blurRadius: 10),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Active Speed Pill (when speed != 1.0x)
            if (showSpeedChip) ...[
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  HapticFeedback.selectionClick();
                  _toggleSettingsPopover(VidstackSettingsSubmenu.speed);
                },
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: VidstackTheme.brandSubtle,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: VidstackTheme.brandBright.withValues(alpha: 0.40),
                    ),
                  ),
                  child: Text(
                    '$speed×',
                    style: GoogleFonts.inter(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      fontFeatures: VidstackTheme.tabularNums,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
            ],

            // Quick Quality Pill (opens Quality menu directly)
            if (qualityBadge.isNotEmpty) ...[
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  HapticFeedback.selectionClick();
                  _toggleSettingsPopover(VidstackSettingsSubmenu.quality);
                },
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: VidstackTheme.surfaceGlass,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: VidstackTheme.borderSubtle),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 5.5,
                        height: 5.5,
                        decoration: const BoxDecoration(
                          color: VidstackTheme.brandBright,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        qualityBadge,
                        style: GoogleFonts.inter(
                          color: VidstackTheme.textPrimary,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.4,
                          fontFeatures: VidstackTheme.tabularNums,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
            ],

            // Lock Screen Button
            VidstackButton(
              isCircle: true,
              size: 40,
              backgroundColor: VidstackTheme.surfaceGlass,
              border: Border.all(color: VidstackTheme.borderSubtle),
              tooltip: 'Lock Controls',
              onTap: () {
                HapticFeedback.lightImpact();
                _revealUnlockButton();
                widget.controller.toggleLock();
              },
              child: VidstackIcon.lock(
                size: 17,
                color: VidstackTheme.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ─── CENTER PLAYBACK CONTROLS ──────────────────────────────────────────

  Widget _buildCenterControls() {
    switch (widget.controller.state) {
      case PlaybackState.extracting:
        return const SizedBox.shrink();
      case PlaybackState.buffering:
        return _buildPlaybackButtons(showLoading: true);
      case PlaybackState.error:
        return _buildErrorView();
      case PlaybackState.playing:
      case PlaybackState.paused:
        return _buildPlaybackButtons();
      case PlaybackState.completed:
        return _buildPlaybackButtons(isCompleted: true);
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildSeekDeltaPill({
    required String label,
    required bool isForward,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: VidstackTheme.surfaceElevate,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: VidstackTheme.borderMedium, width: 1),
        boxShadow: const [
          BoxShadow(
            color: Colors.black87,
            blurRadius: 12,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!isForward) ...[
            const Icon(
              Icons.fast_rewind_rounded,
              color: Colors.white,
              size: 13,
            ),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: GoogleFonts.inter(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              fontFeatures: VidstackTheme.tabularNums,
            ),
          ),
          if (isForward) ...[
            const SizedBox(width: 4),
            const Icon(
              Icons.fast_forward_rounded,
              color: Colors.white,
              size: 13,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPlaybackButtons({
    bool showLoading = false,
    bool isCompleted = false,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        widget.controller.markControlInteraction();
      },
      child: Container(
        color: Colors.transparent,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // Optional Previous Episode Button
            if (widget.controller.hasPreviousEpisode &&
                widget.controller.onPreviousEpisode != null) ...[
              VidstackButton(
                isCircle: true,
                size: 42,
                backgroundColor: VidstackTheme.surfaceGlass,
                border: Border.all(color: VidstackTheme.borderSubtle),
                tooltip: 'Previous Episode',
                onTap: () {
                  HapticFeedback.lightImpact();
                  widget.controller.previousEpisode();
                },
                child: const Icon(
                  Icons.skip_previous_rounded,
                  color: VidstackTheme.textPrimary,
                  size: 22,
                ),
              ),
              const SizedBox(width: 22),
            ],

            // Skip Backward 10s
            Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                RotationTransition(
                  turns: _rewindRotationAnim,
                  child: VidstackButton(
                    isCircle: true,
                    size: 52,
                    triggerOnTapDown: true,
                    backgroundColor: VidstackTheme.surfaceGlass,
                    border:
                        Border.all(color: VidstackTheme.borderMedium, width: 1),
                    boxShadow: const [
                      BoxShadow(
                        color: Colors.black45,
                        blurRadius: 12,
                        offset: Offset(0, 4),
                      ),
                    ],
                    tooltip: 'Rewind 10 seconds',
                    onTap: _handleSkipBackward,
                    child: VidstackIcon.seekBackward10(
                      size: 25,
                      color: VidstackTheme.textPrimary,
                    ),
                  ),
                ),
                if (_showRewindBadge)
                  Positioned(
                    bottom: 60,
                    child: TweenAnimationBuilder<double>(
                      key: ValueKey(_rewindSecondsAccumulated),
                      tween: Tween<double>(begin: 0.90, end: 1.0),
                      duration: const Duration(milliseconds: 150),
                      curve: Curves.easeOutCubic,
                      builder: (context, scale, child) => Transform.scale(
                        scale: scale,
                        child: child,
                      ),
                      child: _buildSeekDeltaPill(
                        label: '-${_rewindSecondsAccumulated}s',
                        isForward: false,
                      ),
                    ),
                  ),
              ],
            ),

            const SizedBox(width: 34),

            // Center Primary Transport Disc (Cinema Crimson Gradient + Specular Rim)
            VidstackButton(
              isCircle: true,
              size: 68,
              triggerOnTapDown: true,
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  VidstackTheme.brandBright,
                  VidstackTheme.brand,
                ],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.30),
                width: 1.2,
              ),
              boxShadow: const [
                BoxShadow(
                  color: VidstackTheme.brandGlow,
                  blurRadius: 22,
                  spreadRadius: 1,
                ),
                BoxShadow(
                  color: Colors.black54,
                  blurRadius: 14,
                  offset: Offset(0, 5),
                ),
              ],
              tooltip: isCompleted
                  ? 'Replay'
                  : (widget.controller.isPlaying ? 'Pause' : 'Play'),
              onTap: () {
                widget.controller.markControlInteraction();
                HapticFeedback.lightImpact();
                if (isCompleted) {
                  widget.controller.seekTo(Duration.zero);
                  widget.controller.play();
                } else {
                  widget.controller.togglePlayPause();
                }
              },
              child: showLoading
                  ? const SizedBox(
                      width: 28,
                      height: 28,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.6,
                        valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                      ),
                    )
                  : AnimatedSwitcher(
                      duration: const Duration(milliseconds: 130),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, animation) => FadeTransition(
                        opacity: animation,
                        child: ScaleTransition(
                          scale: Tween<double>(begin: 0.85, end: 1.0)
                              .animate(animation),
                          child: child,
                        ),
                      ),
                      child: isCompleted
                          ? VidstackIcon.replay(
                              key: const ValueKey('replay'),
                              size: 32,
                              color: Colors.white,
                            )
                          : (widget.controller.isPlaying
                              ? VidstackIcon.pause(
                                  key: const ValueKey('pause'),
                                  size: 32,
                                  color: Colors.white,
                                )
                              : Padding(
                                  key: const ValueKey('play'),
                                  padding: const EdgeInsets.only(left: 2),
                                  child: VidstackIcon.play(
                                    size: 32,
                                    color: Colors.white,
                                  ),
                                )),
                    ),
            ),

            const SizedBox(width: 34),

            // Skip Forward 10s
            Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                RotationTransition(
                  turns: _forwardRotationAnim,
                  child: VidstackButton(
                    isCircle: true,
                    size: 52,
                    triggerOnTapDown: true,
                    backgroundColor: VidstackTheme.surfaceGlass,
                    border:
                        Border.all(color: VidstackTheme.borderMedium, width: 1),
                    boxShadow: const [
                      BoxShadow(
                        color: Colors.black45,
                        blurRadius: 12,
                        offset: Offset(0, 4),
                      ),
                    ],
                    tooltip: 'Forward 10 seconds',
                    onTap: _handleSkipForward,
                    child: VidstackIcon.seekForward10(
                      size: 25,
                      color: VidstackTheme.textPrimary,
                    ),
                  ),
                ),
                if (_showForwardBadge)
                  Positioned(
                    bottom: 60,
                    child: TweenAnimationBuilder<double>(
                      key: ValueKey(_forwardSecondsAccumulated),
                      tween: Tween<double>(begin: 0.90, end: 1.0),
                      duration: const Duration(milliseconds: 150),
                      curve: Curves.easeOutCubic,
                      builder: (context, scale, child) => Transform.scale(
                        scale: scale,
                        child: child,
                      ),
                      child: _buildSeekDeltaPill(
                        label: '+${_forwardSecondsAccumulated}s',
                        isForward: true,
                      ),
                    ),
                  ),
              ],
            ),

            // Optional Next Episode Button
            if (widget.controller.hasNextEpisode &&
                widget.controller.onNextEpisode != null) ...[
              const SizedBox(width: 22),
              VidstackButton(
                isCircle: true,
                size: 42,
                backgroundColor: VidstackTheme.surfaceGlass,
                border: Border.all(color: VidstackTheme.borderSubtle),
                tooltip: 'Next Episode',
                onTap: () {
                  HapticFeedback.lightImpact();
                  widget.controller.nextEpisode();
                },
                child: const Icon(
                  Icons.skip_next_rounded,
                  color: VidstackTheme.textPrimary,
                  size: 22,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildErrorView() {
    return Container(
      constraints: const BoxConstraints(maxWidth: 340),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      decoration: BoxDecoration(
        color: VidstackTheme.surfaceElevate,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: VidstackTheme.borderMedium),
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
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: VidstackTheme.brandSubtle,
              shape: BoxShape.circle,
              border: Border.all(
                color: VidstackTheme.brandBright.withValues(alpha: 0.4),
              ),
            ),
            child: const Icon(
              Icons.error_outline_rounded,
              color: VidstackTheme.brandBright,
              size: 24,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            widget.controller.errorMessage ?? 'Playback error occurred',
            style: GoogleFonts.inter(
              color: VidstackTheme.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.4,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            onPressed: widget.controller.retry,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('Retry Stream'),
            style: ElevatedButton.styleFrom(
              backgroundColor: VidstackTheme.brand,
              foregroundColor: Colors.white,
              elevation: 0,
              padding:
                  const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─── BOTTOM CONTROLS DECK ───────────────────────────────────────────────

  Widget _buildBottomDeck(BuildContext context) {
    final isSubtitlesOpen = _showSettingsPopover &&
        _popoverSubmenu == VidstackSettingsSubmenu.subtitles;
    final isAudioOpen = _showSettingsPopover &&
        _popoverSubmenu == VidstackSettingsSubmenu.audio;
    final isSettingsOpen = _showSettingsPopover &&
        (_popoverSubmenu == VidstackSettingsSubmenu.root ||
            _popoverSubmenu == VidstackSettingsSubmenu.speed ||
            _popoverSubmenu == VidstackSettingsSubmenu.quality ||
            _popoverSubmenu == VidstackSettingsSubmenu.servers ||
            _popoverSubmenu == VidstackSettingsSubmenu.aspect);
    final hasActiveSubtitles = widget.controller.isSubtitleActive;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
        child: ValueListenableBuilder<
            ({Duration position, Duration duration, Duration buffered})>(
          valueListenable: widget.controller.timelineNotifier,
          builder: (context, timeline, _) {
            final position = timeline.position;
            final duration = timeline.duration;
            final buffered = timeline.buffered;

            final progress = duration.inMilliseconds > 0
                ? position.inMilliseconds / duration.inMilliseconds
                : 0.0;
            final bufferProgress = duration.inMilliseconds > 0
                ? buffered.inMilliseconds / duration.inMilliseconds
                : 0.0;

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 1. Cinema Timeline Scrubber
                VidstackSlider(
                  progress: progress,
                  bufferProgress: bufferProgress,
                  position: position,
                  duration: duration,
                  onSeek: (pos) => widget.controller.seekTo(pos),
                  onSeekStart: () => widget.controller.setScrubbing(true),
                  onSeekEnd: () => widget.controller.setScrubbing(false),
                ),

                // 2. Adaptive Bottom Control Row
                LayoutBuilder(
                  builder: (context, constraints) {
                    final isCompact = constraints.maxWidth < 540;
                    final isUltraCompact = constraints.maxWidth < 430;
                    final buttonSize = isCompact ? 35.0 : 38.0;
                    final iconSize = isCompact ? 18.0 : 20.0;
                    final btnSpacing = isCompact ? 3.0 : 5.0;

                    final remaining = duration - position > Duration.zero
                        ? duration - position
                        : Duration.zero;

                    return Row(
                      children: [
                        // ─── LEFT CLUSTER ───────────────────────────────
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            VidstackButton(
                              size: buttonSize,
                              tooltip: widget.controller.isPlaying
                                  ? 'Pause'
                                  : 'Play',
                              onTap: () {
                                HapticFeedback.lightImpact();
                                widget.controller.togglePlayPause();
                              },
                              child: widget.controller.isPlaying
                                  ? VidstackIcon.pause(size: iconSize)
                                  : VidstackIcon.play(size: iconSize),
                            ),

                            SizedBox(width: btnSpacing),

                            VidstackVolumeControl(
                              controller: widget.controller,
                            ),

                            SizedBox(width: isCompact ? 4.0 : 8.0),

                            // Tabular Time Pill (tap to toggle remaining time)
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                widget.controller.markControlInteraction();
                                setState(
                                  () =>
                                      _showCountdownTime = !_showCountdownTime,
                                );
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 4.5,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.07),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.10),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      _formatDuration(position),
                                      style: GoogleFonts.inter(
                                        color: VidstackTheme.textPrimary,
                                        fontSize: isUltraCompact ? 10.5 : 12,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: -0.1,
                                        fontFeatures: VidstackTheme.tabularNums,
                                      ),
                                    ),
                                    if (!isUltraCompact)
                                      Text(
                                        _showCountdownTime
                                            ? '  ·  -${_formatDuration(remaining)}'
                                            : '  /  ${_formatDuration(duration)}',
                                        style: GoogleFonts.inter(
                                          color: VidstackTheme.textMuted,
                                          fontSize: isCompact ? 10.5 : 12,
                                          fontWeight: FontWeight.w500,
                                          letterSpacing: -0.1,
                                          fontFeatures:
                                              VidstackTheme.tabularNums,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),

                        const Spacer(),

                        // ─── RIGHT CLUSTER ──────────────────────────────
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // Subtitles
                            VidstackButton(
                              size: buttonSize,
                              tooltip: hasActiveSubtitles
                                  ? 'Subtitles (Active)'
                                  : 'Subtitles',
                              isActive: isSubtitlesOpen || hasActiveSubtitles,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                if (widget.onSubtitleTap != null) {
                                  widget.onSubtitleTap!();
                                } else {
                                  _toggleSettingsPopover(
                                    VidstackSettingsSubmenu.subtitles,
                                  );
                                }
                              },
                              child: VidstackIcon.captions(
                                size: iconSize,
                                color: (isSubtitlesOpen || hasActiveSubtitles)
                                    ? VidstackTheme.brandBright
                                    : VidstackTheme.textPrimary,
                                isActive: hasActiveSubtitles,
                              ),
                            ),

                            SizedBox(width: btnSpacing),

                            // Audio Track
                            VidstackButton(
                              size: buttonSize,
                              tooltip: 'Audio Track',
                              isActive: isAudioOpen,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                _toggleSettingsPopover(
                                  VidstackSettingsSubmenu.audio,
                                );
                              },
                              child: VidstackIcon.audio(
                                size: iconSize,
                                color: isAudioOpen
                                    ? VidstackTheme.brandBright
                                    : VidstackTheme.textPrimary,
                              ),
                            ),

                            SizedBox(width: btnSpacing),

                            // Settings
                            VidstackButton(
                              size: buttonSize,
                              tooltip: 'Settings',
                              isActive: isSettingsOpen,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                _toggleSettingsPopover(
                                  VidstackSettingsSubmenu.root,
                                );
                              },
                              child: AnimatedRotation(
                                turns: isSettingsOpen ? 0.16 : 0.0,
                                duration: const Duration(milliseconds: 240),
                                curve: Curves.easeOutCubic,
                                child: VidstackIcon.settings(
                                  size: iconSize,
                                  color: isSettingsOpen
                                      ? VidstackTheme.brandBright
                                      : VidstackTheme.textPrimary,
                                ),
                              ),
                            ),

                            SizedBox(width: btnSpacing),

                            // Picture in Picture
                            VidstackButton(
                              size: buttonSize,
                              tooltip: 'Picture in Picture',
                              onTap: widget.onPipTap,
                              child: VidstackIcon.pip(size: iconSize),
                            ),

                            SizedBox(width: btnSpacing),

                            // Resize / Aspect Ratio
                            VidstackButton(
                              size: buttonSize,
                              isActive: widget.controller.resizeMode !=
                                  VideoResizeMode.fit,
                              tooltip:
                                  'Aspect: ${widget.controller.resizeModeLabel}',
                              onTap: () {
                                HapticFeedback.selectionClick();
                                widget.controller.cycleResizeMode();
                              },
                              child: VidstackIcon.aspect(
                                size: iconSize,
                                color: widget.controller.resizeMode !=
                                        VideoResizeMode.fit
                                    ? VidstackTheme.brandBright
                                    : VidstackTheme.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
