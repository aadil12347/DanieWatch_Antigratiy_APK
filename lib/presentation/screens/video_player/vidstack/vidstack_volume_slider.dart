import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:volume_controller/volume_controller.dart';
import '../player_controller.dart';
import 'vidstack_icons.dart';
import 'vidstack_theme.dart';
import 'vidstack_button.dart';

/// Vidstack Volume Control with dynamic icon and touch/hover expandable mini slider.
class VidstackVolumeControl extends StatefulWidget {
  final PlayerController controller;

  const VidstackVolumeControl({
    super.key,
    required this.controller,
  });

  @override
  State<VidstackVolumeControl> createState() => _VidstackVolumeControlState();
}

class _VidstackVolumeControlState extends State<VidstackVolumeControl> {
  double _volume = 0.5;
  double _lastNonZeroVolume = 0.5;
  bool _isMuted = false;
  bool _isExpanded = false;
  Timer? _collapseTimer;

  @override
  void initState() {
    super.initState();
    _volume = widget.controller.volumeNotifier.value;
    _isMuted = _volume <= 0.01;
    if (_volume > 0.01) _lastNonZeroVolume = _volume;
    widget.controller.volumeNotifier.addListener(_onVolumeNotifierChanged);
    _initVolume();
  }

  void _onVolumeNotifierChanged() {
    if (!mounted) return;
    final vol = widget.controller.volumeNotifier.value;
    if ((vol - _volume).abs() < 0.005) return;
    setState(() {
      _volume = vol;
      _isMuted = vol <= 0.01;
      if (vol > 0.01) _lastNonZeroVolume = vol;
    });
  }

  Future<void> _initVolume() async {
    try {
      final vol = await VolumeController.instance.getVolume();
      if (mounted) {
        setState(() {
          _volume = vol;
          _isMuted = vol <= 0.01;
          if (vol > 0.01) _lastNonZeroVolume = vol;
        });
        widget.controller.volumeNotifier.value = vol;
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _collapseTimer?.cancel();
    widget.controller.volumeNotifier.removeListener(_onVolumeNotifierChanged);
    super.dispose();
  }

  void _expandTemporarily() {
    _collapseTimer?.cancel();
    if (!_isExpanded) {
      setState(() => _isExpanded = true);
    }
    _collapseTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) {
        setState(() => _isExpanded = false);
      }
    });
  }

  void _toggleMute() {
    widget.controller.markControlInteraction();
    _expandTemporarily();
    if (_isMuted) {
      final target = _lastNonZeroVolume > 0.05 ? _lastNonZeroVolume : 0.5;
      _applyVolume(target);
    } else {
      _lastNonZeroVolume = _volume;
      _applyVolume(0.0);
    }
  }

  void _applyVolume(double newVol) {
    final clamped = newVol.clamp(0.0, 1.0);
    try {
      VolumeController.instance.showSystemUI = false;
      VolumeController.instance.setVolume(clamped);
    } catch (_) {}
    widget.controller.volumeNotifier.value = clamped;
    setState(() {
      _volume = clamped;
      _isMuted = clamped <= 0.01;
      if (clamped > 0.01) _lastNonZeroVolume = clamped;
    });
  }

  @override
  Widget build(BuildContext context) {
    Widget volumeIcon;
    if (_isMuted || _volume <= 0.01) {
      volumeIcon = VidstackIcon.volumeMute(size: 20);
    } else if (_volume < 0.5) {
      volumeIcon = VidstackIcon.volumeLow(size: 20);
    } else {
      volumeIcon = VidstackIcon.volumeHigh(size: 20);
    }

    return MouseRegion(
      onEnter: (_) => setState(() => _isExpanded = true),
      onExit: (_) => setState(() => _isExpanded = false),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          VidstackButton(
            tooltip: _isMuted ? 'Unmute' : 'Mute',
            onTap: _toggleMute,
            child: volumeIcon,
          ),
          AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            width: _isExpanded ? 72.0 : 0.0,
            height: 28,
            clipBehavior: Clip.hardEdge,
            decoration: const BoxDecoration(),
            child: Padding(
              padding: const EdgeInsets.only(right: 8.0, left: 2.0),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final totalWidth = constraints.maxWidth;
                  if (totalWidth <= 10) return const SizedBox.shrink();

                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragStart: (details) {
                      widget.controller.markControlInteraction();
                      _expandTemporarily();
                      final p =
                          (details.localPosition.dx / totalWidth).clamp(0.0, 1.0);
                      _applyVolume(p);
                    },
                    onHorizontalDragUpdate: (details) {
                      widget.controller.markControlInteraction();
                      _expandTemporarily();
                      final p =
                          (details.localPosition.dx / totalWidth).clamp(0.0, 1.0);
                      _applyVolume(p);
                    },
                    onTapDown: (details) {
                      widget.controller.markControlInteraction();
                      _expandTemporarily();
                      final p =
                          (details.localPosition.dx / totalWidth).clamp(0.0, 1.0);
                      _applyVolume(p);
                    },
                    child: Center(
                      child: Stack(
                        alignment: Alignment.centerLeft,
                        children: [
                          Container(
                            height: 4.0,
                            width: totalWidth,
                            decoration: BoxDecoration(
                              color: VidstackTheme.trackBackground,
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                          Container(
                            height: 4.0,
                            width: totalWidth * _volume,
                            decoration: BoxDecoration(
                              color: VidstackTheme.textPrimary,
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                          Positioned(
                            left: (totalWidth * _volume - 5.5)
                                .clamp(0.0, math.max(0.0, totalWidth - 11)),
                            child: Container(
                              width: 11,
                              height: 11,
                              decoration: const BoxDecoration(
                                color: Colors.white,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black54,
                                    blurRadius: 4,
                                  ),
                                ],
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
        ],
      ),
    );
  }
}
