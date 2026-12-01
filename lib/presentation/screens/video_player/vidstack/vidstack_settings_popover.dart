import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:better_player_plus/better_player_plus.dart';
import '../../../providers/playback_settings_provider.dart';
import '../player_controller.dart';
import 'vidstack_icons.dart';
import 'vidstack_theme.dart';

enum VidstackSettingsSubmenu {
  root,
  speed,
  quality,
  servers,
  audio,
  subtitles,
  aspect,
}

/// Pro Vidstack Nested Popover Settings Menu.
/// Supports Quality (multi-link + HLS variants + Auto), Playback Speed,
/// Audio Tracks, Subtitles/CC, Server Mirrors, and Video Fit.
class VidstackSettingsPopover extends StatefulWidget {
  final PlayerController controller;
  final VoidCallback onClose;
  final VidstackSettingsSubmenu initialMenu;

  const VidstackSettingsPopover({
    super.key,
    required this.controller,
    required this.onClose,
    this.initialMenu = VidstackSettingsSubmenu.root,
  });

  @override
  State<VidstackSettingsPopover> createState() =>
      _VidstackSettingsPopoverState();
}

class _VidstackSettingsPopoverState extends State<VidstackSettingsPopover> {
  late VidstackSettingsSubmenu _currentMenu;
  bool _isForward = true;

  @override
  void initState() {
    super.initState();
    _currentMenu = widget.initialMenu;
  }

  @override
  void didUpdateWidget(VidstackSettingsPopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialMenu != oldWidget.initialMenu) {
      setState(() {
        _currentMenu = widget.initialMenu;
        _isForward = true;
      });
    }
  }

  void _navigateTo(VidstackSettingsSubmenu menu) {
    widget.controller.markControlInteraction();
    setState(() {
      _isForward = true;
      _currentMenu = menu;
    });
  }

  void _navigateBack() {
    widget.controller.markControlInteraction();
    if (widget.initialMenu != VidstackSettingsSubmenu.root &&
        _currentMenu == widget.initialMenu) {
      widget.onClose();
      return;
    }
    setState(() {
      _isForward = false;
      _currentMenu = VidstackSettingsSubmenu.root;
    });
  }

  String _getSpeedLabel(double speed) {
    if ((speed - 1.0).abs() < 0.01) return 'Normal (1.0×)';
    return '$speed×';
  }

  String _getQualityLabel() {
    if (widget.controller.selectedResolution.isNotEmpty) {
      final sel = widget.controller.selectedResolution;
      return sel.toLowerCase() == 'auto' ? 'Auto' : sel.toUpperCase();
    }
    final cur = widget.controller.currentSource;
    if (cur != null) {
      if (cur.quality > 0) return '${cur.quality}P';
      final h = PlaybackQualityHelper.parseHeight(cur.displayName);
      if (h != null) {
        return PlaybackQualityHelper.normalizeQualityLabel(null, height: h)
            .toUpperCase();
      }
    }
    return '720P';
  }

  String _getAudioLabel() {
    final cur = widget.controller.currentAudioTrack;
    if (cur != null) {
      return cur.label ?? cur.language ?? 'Default';
    }
    return widget.controller.audioTracks.isNotEmpty
        ? (widget.controller.audioTracks.first.label ?? 'Default')
        : 'Default';
  }

  String _getSubtitleLabel() {
    if (!widget.controller.isSubtitleActive) return 'Off';
    return widget.controller.currentSubtitleSource?.name ?? 'On';
  }

  String _getServerLabel() {
    if (widget.controller.selectedServer.isNotEmpty) {
      return widget.controller.selectedServer;
    }
    return widget.controller.currentSource?.displayName ?? 'Auto';
  }

  double _getCaretRightPadding() {
    switch (_currentMenu) {
      case VidstackSettingsSubmenu.subtitles:
        return 124.0;
      case VidstackSettingsSubmenu.audio:
        return 88.0;
      case VidstackSettingsSubmenu.root:
      case VidstackSettingsSubmenu.speed:
      case VidstackSettingsSubmenu.quality:
      case VidstackSettingsSubmenu.servers:
      case VidstackSettingsSubmenu.aspect:
        return 52.0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final popoverWidth = (media.size.width * 0.65).clamp(220.0, 274.0);
    final popoverMaxHeight = (media.size.height * 0.74).clamp(170.0, 290.0);

    return RepaintBoundary(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: popoverWidth,
              maxHeight: popoverMaxHeight,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: Container(
                width: popoverWidth,
                decoration: BoxDecoration(
                  color: VidstackTheme.surfaceElevate,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: VidstackTheme.borderMedium,
                    width: 1.0,
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black87,
                      blurRadius: 32,
                      spreadRadius: 1,
                      offset: Offset(0, 10),
                    ),
                  ],
                ),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, animation) {
                    final inOffset = _isForward
                        ? const Offset(0.08, 0.0)
                        : const Offset(-0.08, 0.0);
                    return SlideTransition(
                      position: Tween<Offset>(begin: inOffset, end: Offset.zero)
                          .animate(animation),
                      child: FadeTransition(opacity: animation, child: child),
                    );
                  },
                  child: _buildSubmenuView(popoverMaxHeight),
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.only(right: _getCaretRightPadding()),
            child: const CustomPaint(
              size: Size(14, 7),
              painter: _CaretPainter(
                color: VidstackTheme.surfaceElevate,
                borderColor: VidstackTheme.borderMedium,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSubmenuView(double maxHeight) {
    switch (_currentMenu) {
      case VidstackSettingsSubmenu.root:
        return _buildRootMenu(maxHeight);
      case VidstackSettingsSubmenu.speed:
        return _buildSpeedMenu(maxHeight);
      case VidstackSettingsSubmenu.quality:
        return _buildQualityMenu(maxHeight);
      case VidstackSettingsSubmenu.servers:
        return _buildServersMenu(maxHeight);
      case VidstackSettingsSubmenu.audio:
        return _buildAudioMenu(maxHeight);
      case VidstackSettingsSubmenu.subtitles:
        return _buildSubtitleMenu(maxHeight);
      case VidstackSettingsSubmenu.aspect:
        return _buildAspectMenu(maxHeight);
    }
  }

  // ─── ROOT MENU ─────────────────────────────────────────────────────────

  Widget _buildRootMenu(double maxHeight) {
    return SingleChildScrollView(
      key: const ValueKey('root'),
      physics: const BouncingScrollPhysics(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 12, 8),
            child: Row(
              children: [
                VidstackIcon.settings(size: 15, color: VidstackTheme.textMuted),
                const SizedBox(width: 8),
                Text(
                  'Playback Settings',
                  style: GoogleFonts.inter(
                    color: VidstackTheme.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                  ),
                ),
                const Spacer(),
                GestureDetector(
                  onTap: widget.onClose,
                  behavior: HitTestBehavior.opaque,
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.08),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.close_rounded,
                      size: 14,
                      color: VidstackTheme.textMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Divider(color: VidstackTheme.borderSubtle, height: 1),

          // 1. Quality
          _buildRootRow(
            icon: VidstackIcon.quality(size: 17),
            title: 'Quality',
            value: _getQualityLabel(),
            onTap: () => _navigateTo(VidstackSettingsSubmenu.quality),
          ),

          // 2. Playback Speed
          _buildRootRow(
            icon: VidstackIcon.speed(size: 17),
            title: 'Speed',
            value: _getSpeedLabel(widget.controller.playbackSpeed),
            onTap: () => _navigateTo(VidstackSettingsSubmenu.speed),
          ),

          // 3. Audio Track
          _buildRootRow(
            icon: VidstackIcon.audio(size: 17),
            title: 'Audio',
            value: _getAudioLabel(),
            onTap: () => _navigateTo(VidstackSettingsSubmenu.audio),
          ),

          // 4. Subtitles / CC
          _buildRootRow(
            icon: VidstackIcon.captions(
              size: 17,
              isActive: widget.controller.isSubtitleActive,
            ),
            title: 'Subtitles',
            value: _getSubtitleLabel(),
            onTap: () => _navigateTo(VidstackSettingsSubmenu.subtitles),
          ),

          // 5. Server / Source (when multiple mirrors/sources exist)
          if (widget.controller.currentServers.length > 1 ||
              widget.controller.sources.length > 1)
            _buildRootRow(
              icon: const Icon(
                Icons.dns_rounded,
                size: 17,
                color: Colors.white,
              ),
              title: 'Server',
              value: _getServerLabel(),
              onTap: () => _navigateTo(VidstackSettingsSubmenu.servers),
            ),

          // 6. Video Fit / Aspect Ratio
          _buildRootRow(
            icon: VidstackIcon.aspect(size: 17),
            title: 'Video Fit',
            value: widget.controller.resizeModeLabel,
            onTap: () => _navigateTo(VidstackSettingsSubmenu.aspect),
          ),

          const SizedBox(height: 6),
        ],
      ),
    );
  }

  Widget _buildRootRow({
    required Widget icon,
    required String title,
    required String value,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      splashColor: Colors.white10,
      highlightColor: Colors.white.withValues(alpha: 0.05),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8.5),
        child: Row(
          children: [
            SizedBox(width: 22, height: 22, child: Center(child: icon)),
            const SizedBox(width: 10),
            Text(
              title,
              style: GoogleFonts.inter(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 104),
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: GoogleFonts.inter(
                  color: VidstackTheme.textMuted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  fontFeatures: VidstackTheme.tabularNums,
                ),
              ),
            ),
            const SizedBox(width: 6),
            VidstackIcon.chevronRight(
              size: 13,
              color: VidstackTheme.textMuted,
            ),
          ],
        ),
      ),
    );
  }

  // ─── SUBMENU HEADER ────────────────────────────────────────────────────

  Widget _buildSubmenuHeader(String title, {Widget? icon}) {
    final bool isDirectModal =
        widget.initialMenu != VidstackSettingsSubmenu.root &&
            _currentMenu == widget.initialMenu;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 8),
      child: Row(
        children: [
          if (isDirectModal) ...[
            if (icon != null) ...[
              icon,
              const SizedBox(width: 8),
            ],
            Text(
              title,
              style: GoogleFonts.inter(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ] else ...[
            GestureDetector(
              onTap: _navigateBack,
              behavior: HitTestBehavior.opaque,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  VidstackIcon.chevronLeft(size: 15, color: Colors.white),
                  const SizedBox(width: 6),
                  Text(
                    title,
                    style: GoogleFonts.inter(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const Spacer(),
          GestureDetector(
            onTap: widget.onClose,
            behavior: HitTestBehavior.opaque,
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.08),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.close_rounded,
                size: 14,
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─── SPEED SUBMENU ─────────────────────────────────────────────────────

  Widget _buildSpeedMenu(double maxHeight) {
    const speeds = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
    final currentSpeed = widget.controller.playbackSpeed;

    return Column(
      key: const ValueKey('speed'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSubmenuHeader('Playback Speed'),
        const Divider(color: VidstackTheme.borderSubtle, height: 1),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight - 48),
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: speeds.map((s) {
                final isSelected = (currentSpeed - s).abs() < 0.01;
                return _buildOptionRow(
                  title: s == 1.0 ? 'Normal (1.0×)' : '$s×',
                  isSelected: isSelected,
                  onTap: () {
                    widget.controller.setPlaybackSpeed(s, showHudToast: true);
                    _navigateBack();
                  },
                );
              }).toList(),
            ),
          ),
        ),
        const SizedBox(height: 4),
      ],
    );
  }

  // ─── QUALITY SUBMENU (Multi-Link + HLS Variant Tracks) ─────────────────

  Widget _buildQualityMenu(double maxHeight) {
    final hlsTracks = widget.controller.hlsTracks;
    final curHls = widget.controller.currentHlsTrack;
    final bool isDirect =
        widget.initialMenu == VidstackSettingsSubmenu.quality;

    // If HLS master playlist variant tracks are active, render Adaptive Auto + variants
    if (hlsTracks.isNotEmpty && widget.controller.availableResolutions.isEmpty) {
      return Column(
        key: const ValueKey('quality-hls'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildSubmenuHeader(
            'Video Quality',
            icon: VidstackIcon.quality(size: 15, color: Colors.white),
          ),
          const Divider(color: VidstackTheme.borderSubtle, height: 1),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight - 48),
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildOptionRow(
                    title: 'Auto',
                    subtitle: 'Adapts dynamically to network speed',
                    isSelected: curHls == null,
                    onTap: () {
                      widget.controller.selectHlsTrack(null);
                      if (isDirect) {
                        widget.onClose();
                      } else {
                        _navigateBack();
                      }
                    },
                  ),
                  ...hlsTracks.map((t) {
                    final label = PlaybackQualityHelper.normalizeQualityLabel(
                      null,
                      height: t.height,
                    );
                    final mbps = (t.bitrate != null && t.bitrate! > 0)
                        ? '${(t.bitrate! / 1000000).toStringAsFixed(1)} Mbps'
                        : null;
                    final isSel = curHls != null && curHls.height == t.height;
                    return _buildOptionRow(
                      title: label.toUpperCase(),
                      subtitle: mbps != null
                          ? '${_subtitleForQuality(label)} · $mbps'
                          : _subtitleForQuality(label),
                      isSelected: isSel,
                      onTap: () {
                        widget.controller.selectHlsTrack(t);
                        if (isDirect) {
                          widget.onClose();
                        } else {
                          _navigateBack();
                        }
                      },
                    );
                  }),
                ],
              ),
            ),
          ),
          const SizedBox(height: 4),
        ],
      );
    }

    final Map<String, String> allResolutions = {};
    for (final e in widget.controller.availableResolutions.entries) {
      final norm = PlaybackQualityHelper.normalizeQualityLabel(e.key);
      allResolutions.putIfAbsent(norm, () => e.value);
    }
    for (final s in widget.controller.sources) {
      final h = s.quality > 0
          ? s.quality
          : PlaybackQualityHelper.parseHeight(s.displayName);
      if (h != null && h > 0) {
        final norm = PlaybackQualityHelper.normalizeQualityLabel(
          null,
          height: h,
        );
        allResolutions.putIfAbsent(norm, () => s.url);
      }
    }

    final selectedNorm = PlaybackQualityHelper.normalizeQualityLabel(
      widget.controller.selectedResolution,
    ).toLowerCase();

    final sortedResKeys = allResolutions.keys.toList()
      ..sort((a, b) {
        final ha = PlaybackQualityHelper.parseHeight(a) ?? 0;
        final hb = PlaybackQualityHelper.parseHeight(b) ?? 0;
        return hb.compareTo(ha);
      });

    return Column(
      key: const ValueKey('quality'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSubmenuHeader(
          'Video Quality',
          icon: VidstackIcon.quality(size: 15, color: Colors.white),
        ),
        const Divider(color: VidstackTheme.borderSubtle, height: 1),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight - 48),
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (sortedResKeys.isNotEmpty)
                  ...sortedResKeys.map((resKey) {
                    final lowerKey = resKey.toLowerCase();
                    final isCur = selectedNorm == lowerKey;
                    return _buildOptionRow(
                      title: resKey.toUpperCase(),
                      subtitle: _subtitleForQuality(resKey),
                      isSelected: isCur,
                      onTap: () {
                        widget.controller.switchResolution(resKey);
                        if (isDirect) {
                          widget.onClose();
                        } else {
                          _navigateBack();
                        }
                      },
                    );
                  })
                else
                  _buildOptionRow(
                    title: 'Auto (${_getQualityLabel()})',
                    subtitle: 'Optimized cinema stream',
                    isSelected: true,
                    onTap: isDirect ? widget.onClose : _navigateBack,
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
      ],
    );
  }

  String _subtitleForQuality(String label) {
    final h = PlaybackQualityHelper.parseHeight(label) ?? 720;
    if (h >= 2000) return 'Ultra HD · 4K';
    if (h >= 1350) return 'Quad HD · 1440p';
    if (h >= 1000) return 'Full HD · Crisp detail';
    if (h >= 680) return 'HD · Balanced & fast';
    if (h >= 440) return 'SD · Smooth streaming';
    return 'Data Saver · Low bandwidth';
  }

  // ─── ASPECT RATIO / FIT SUBMENU ────────────────────────────────────────

  Widget _buildAspectMenu(double maxHeight) {
    final cur = widget.controller.resizeMode;
    const modes = [
      (VideoResizeMode.fit, 'Fit to Screen', 'Original cinema aspect ratio'),
      (VideoResizeMode.fill, 'Zoom to Fill', 'Edge-to-edge full display'),
      (VideoResizeMode.zoom, 'Stretch', 'Fills entire frame'),
    ];

    return Column(
      key: const ValueKey('aspect'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSubmenuHeader('Video Fit'),
        const Divider(color: VidstackTheme.borderSubtle, height: 1),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight - 48),
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: modes.map((m) {
                return _buildOptionRow(
                  title: m.$2,
                  subtitle: m.$3,
                  isSelected: cur == m.$1,
                  onTap: () {
                    widget.controller.setResizeMode(m.$1, showHudToast: true);
                    _navigateBack();
                  },
                );
              }).toList(),
            ),
          ),
        ),
        const SizedBox(height: 4),
      ],
    );
  }

  // ─── SERVERS SUBMENU ───────────────────────────────────────────────────

  Widget _buildServersMenu(double maxHeight) {
    final servers = widget.controller.currentServers;
    final sources = widget.controller.sources;
    final selectedServer = widget.controller.selectedServer;
    final currentSource = widget.controller.currentSource;

    return Column(
      key: const ValueKey('servers'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSubmenuHeader('Server / Mirror'),
        const Divider(color: VidstackTheme.borderSubtle, height: 1),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight - 48),
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (servers.length > 1)
                  ...servers.entries.map((e) {
                    final isSel = e.key == selectedServer;
                    return _buildOptionRow(
                      title: e.key,
                      isSelected: isSel,
                      onTap: () {
                        widget.controller.switchServer(e.key, e.value);
                        widget.onClose();
                      },
                    );
                  })
                else
                  ...sources.map((src) {
                    final isSel = currentSource?.url == src.url;
                    return _buildOptionRow(
                      title: src.displayName,
                      subtitle: src.sourceName,
                      isSelected: isSel,
                      onTap: () {
                        widget.controller.switchSource(src);
                        widget.onClose();
                      },
                    );
                  }),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
      ],
    );
  }

  // ─── AUDIO SUBMENU ─────────────────────────────────────────────────────

  Widget _buildAudioMenu(double maxHeight) {
    final tracks = widget.controller.audioTracks;
    final current = widget.controller.currentAudioTrack;
    final bool isDirect = widget.initialMenu == VidstackSettingsSubmenu.audio;

    return Column(
      key: const ValueKey('audio'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSubmenuHeader(
          'Audio Track',
          icon: VidstackIcon.audio(size: 15, color: Colors.white),
        ),
        const Divider(color: VidstackTheme.borderSubtle, height: 1),
        if (tracks.isEmpty)
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Text(
              'Default audio track active',
              style: GoogleFonts.inter(
                color: VidstackTheme.textMuted,
                fontSize: 12,
              ),
            ),
          )
        else
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight - 48),
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: tracks.map((t) {
                  final isSelected = current != null && current.id == t.id;
                  final label = t.label ?? t.language ?? 'Audio Track';
                  return _buildOptionRow(
                    title: label,
                    isSelected: isSelected,
                    onTap: () {
                      widget.controller.setAudioTrack(t);
                      if (isDirect) {
                        widget.onClose();
                      } else {
                        _navigateBack();
                      }
                    },
                  );
                }).toList(),
              ),
            ),
          ),
        const SizedBox(height: 4),
      ],
    );
  }

  // ─── SUBTITLES SUBMENU ──────────────────────────────────────────────────

  Widget _buildSubtitleMenu(double maxHeight) {
    final subs = widget.controller.subtitleSources;
    final current = widget.controller.currentSubtitleSource;
    final isOff = widget.controller.subtitlesExplicitlyDisabled ||
        current == null ||
        current.type == BetterPlayerSubtitlesSourceType.none ||
        current.name == 'Off';
    final availableSubs = subs
        .where(
          (s) =>
              s.type != BetterPlayerSubtitlesSourceType.none && s.name != 'Off',
        )
        .toList();
    final bool isDirect =
        widget.initialMenu == VidstackSettingsSubmenu.subtitles;

    return Column(
      key: const ValueKey('subtitles'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSubmenuHeader(
          'Subtitles',
          icon: VidstackIcon.captions(size: 15, color: Colors.white),
        ),
        const Divider(color: VidstackTheme.borderSubtle, height: 1),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight - 48),
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildOptionRow(
                  title: 'Off',
                  subtitle: 'Disable captions',
                  isSelected: isOff,
                  onTap: () {
                    widget.controller.disableSubtitles();
                    if (isDirect) {
                      widget.onClose();
                    } else {
                      _navigateBack();
                    }
                  },
                ),
                if (availableSubs.isEmpty && isOff)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Text(
                      'No embedded subtitle tracks in this stream',
                      style: GoogleFonts.inter(
                        color: VidstackTheme.textMuted,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ...availableSubs.map((s) {
                  final isSelected = !isOff && (current.name == s.name);
                  final label = s.name ?? 'Subtitle Track';
                  return _buildOptionRow(
                    title: label,
                    isSelected: isSelected,
                    onTap: () {
                      widget.controller.setSubtitleSource(s);
                      if (isDirect) {
                        widget.onClose();
                      } else {
                        _navigateBack();
                      }
                    },
                  );
                }),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
      ],
    );
  }

  Widget _buildOptionRow({
    required String title,
    String? subtitle,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      child: Material(
        color: isSelected ? VidstackTheme.brandSubtle : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          splashColor: Colors.white10,
          highlightColor: Colors.white.withValues(alpha: 0.05),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: isSelected
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: VidstackTheme.brandBright.withValues(alpha: 0.35),
                      width: 1,
                    ),
                  )
                : null,
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: GoogleFonts.inter(
                          color: isSelected
                              ? Colors.white
                              : VidstackTheme.textSecondary,
                          fontSize: 13,
                          fontWeight:
                              isSelected ? FontWeight.w700 : FontWeight.w500,
                          fontFeatures: VidstackTheme.tabularNums,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 1.5),
                        Text(
                          subtitle,
                          style: GoogleFonts.inter(
                            color: VidstackTheme.textMuted,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (isSelected)
                  VidstackIcon.check(
                    size: 15,
                    color: VidstackTheme.brandBright,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CaretPainter extends CustomPainter {
  final Color color;
  final Color borderColor;

  const _CaretPainter({
    required this.color,
    required this.borderColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final fillPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width / 2, size.height)
      ..close();

    canvas.drawPath(path, fillPaint);

    final borderPaint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    final edgePath = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width / 2, size.height)
      ..lineTo(size.width, 0);

    canvas.drawPath(edgePath, borderPaint);
  }

  @override
  bool shouldRepaint(_CaretPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.borderColor != borderColor;
}
