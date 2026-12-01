import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';

/// Pre-resolved typography and surface helpers for the Detail Screen.
/// Avoids repeated [GoogleFonts] allocations inside scroll list builders.
class DetailsStyles {
  DetailsStyles._();

  static final TextStyle displayTitle = GoogleFonts.plusJakartaSans(
    color: AppColors.textPrimary,
    fontSize: 30,
    fontWeight: FontWeight.w800,
    letterSpacing: -0.9,
    height: 1.12,
  );

  static final TextStyle sectionTitle = GoogleFonts.plusJakartaSans(
    color: AppColors.textPrimary,
    fontSize: 19,
    fontWeight: FontWeight.w800,
    letterSpacing: -0.45,
    height: 1.2,
  );

  static final TextStyle sectionCount = GoogleFonts.inter(
    color: AppColors.textMuted,
    fontSize: 12,
    fontWeight: FontWeight.w600,
    fontFeatures: AppTheme.tabularNums,
  );

  static final TextStyle eyebrowBadge = GoogleFonts.inter(
    color: AppColors.primaryOnGlass,
    fontSize: 10.5,
    fontWeight: FontWeight.w800,
    letterSpacing: 0.7,
  );

  static final TextStyle ratingText = GoogleFonts.inter(
    color: AppColors.textPrimary,
    fontSize: 12.5,
    fontWeight: FontWeight.w700,
    fontFeatures: AppTheme.tabularNums,
  );

  static final TextStyle metaText = GoogleFonts.inter(
    color: AppColors.textSecondary,
    fontSize: 13,
    fontWeight: FontWeight.w600,
    fontFeatures: AppTheme.tabularNums,
  );

  static final TextStyle techBadgePrimary = GoogleFonts.inter(
    color: AppColors.textPrimary,
    fontSize: 11,
    fontWeight: FontWeight.w700,
    letterSpacing: 0.25,
    fontFeatures: AppTheme.tabularNums,
  );

  static final TextStyle techBadgeAccent = GoogleFonts.inter(
    color: const Color(0xFFE2E2EC),
    fontSize: 11,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.15,
  );

  static final TextStyle genreChip = GoogleFonts.inter(
    color: AppColors.textSecondary,
    fontSize: 12,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.1,
  );

  static final TextStyle primaryCtaTitle = GoogleFonts.plusJakartaSans(
    color: Colors.white,
    fontSize: 16,
    fontWeight: FontWeight.w800,
    letterSpacing: -0.25,
  );

  static final TextStyle primaryCtaSub = GoogleFonts.inter(
    color: const Color(0xEBFFFFFF),
    fontSize: 12,
    fontWeight: FontWeight.w600,
    fontFeatures: AppTheme.tabularNums,
  );

  static final TextStyle secondaryCtaTitle = GoogleFonts.plusJakartaSans(
    color: AppColors.textPrimary,
    fontSize: 14,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.2,
  );

  static final TextStyle quickActionLabel = GoogleFonts.inter(
    color: AppColors.textSecondary,
    fontSize: 11,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.1,
  );

  static final TextStyle quickActionLabelActive = GoogleFonts.inter(
    color: AppColors.primaryOnGlass,
    fontSize: 11,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.1,
  );

  static final TextStyle tagline = GoogleFonts.inter(
    color: const Color(0xFFD0D0DC),
    fontSize: 13.5,
    fontWeight: FontWeight.w500,
    fontStyle: FontStyle.italic,
    height: 1.4,
  );

  static final TextStyle synopsis = GoogleFonts.inter(
    color: AppColors.textSecondary,
    fontSize: 14,
    fontWeight: FontWeight.w400,
    height: 1.58,
  );

  static final TextStyle castName = GoogleFonts.inter(
    color: AppColors.textPrimary,
    fontSize: 11.5,
    fontWeight: FontWeight.w600,
    height: 1.2,
  );

  static final TextStyle castCharacter = GoogleFonts.inter(
    color: AppColors.textMuted,
    fontSize: 10,
    fontWeight: FontWeight.w500,
    height: 1.2,
  );

  static final TextStyle episodeBadge = GoogleFonts.inter(
    color: Colors.white,
    fontSize: 10.5,
    fontWeight: FontWeight.w700,
    fontFeatures: AppTheme.tabularNums,
  );

  static final TextStyle episodeRuntime = GoogleFonts.inter(
    color: const Color(0xFFE8E8F0),
    fontSize: 10,
    fontWeight: FontWeight.w600,
    fontFeatures: AppTheme.tabularNums,
  );

  static final TextStyle episodeTitle = GoogleFonts.plusJakartaSans(
    color: AppColors.textPrimary,
    fontSize: 14,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.2,
    height: 1.28,
  );

  static final TextStyle episodeSubMeta = GoogleFonts.inter(
    color: AppColors.textMuted,
    fontSize: 11.5,
    fontWeight: FontWeight.w500,
    fontFeatures: AppTheme.tabularNums,
  );

  static final TextStyle episodeQualityPill = GoogleFonts.inter(
    color: AppColors.textSecondary,
    fontSize: 10,
    fontWeight: FontWeight.w700,
    fontFeatures: AppTheme.tabularNums,
  );

  static final TextStyle posterCardTitle = GoogleFonts.inter(
    color: AppColors.textPrimary,
    fontSize: 12,
    fontWeight: FontWeight.w600,
    height: 1.25,
    letterSpacing: -0.1,
  );

  static final TextStyle posterCardSub = GoogleFonts.inter(
    color: AppColors.textMuted,
    fontSize: 10.5,
    fontWeight: FontWeight.w500,
    fontFeatures: AppTheme.tabularNums,
  );

  /// Formats remaining seconds into a concise cinema badge like "32m left" or "1h 12m left".
  static String formatRemainingTime(double currentTimeSec, double durationSec) {
    if (durationSec > currentTimeSec + 30) {
      final remSec = (durationSec - currentTimeSec).round();
      final mins = remSec ~/ 60;
      if (mins >= 60) {
        final hrs = mins ~/ 60;
        final remMins = mins % 60;
        return remMins > 0 ? '${hrs}h ${remMins}m left' : '${hrs}h left';
      }
      if (mins > 0) return '${mins}m left';
      return '${remSec}s left';
    }
    return 'At ${formatTimestamp(currentTimeSec)}';
  }

  /// Formats seconds into M:SS or H:MM:SS.
  static String formatTimestamp(double seconds) {
    final total = seconds.clamp(0, 86400).round();
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  /// Formats runtime in minutes into "1h 48m" or "48m".
  static String formatRuntime(int minutes) {
    if (minutes <= 0) return '';
    if (minutes >= 60) {
      final h = minutes ~/ 60;
      final m = minutes % 60;
      return m > 0 ? '${h}h ${m}m' : '${h}h';
    }
    return '${minutes}m';
  }

  /// Extracts up to 2 uppercase initials from a person's name.
  static String initialsFor(String name) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) {
      return parts.first.substring(0, 1).toUpperCase();
    }
    return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
  }
}

/// Lightweight tactile press wrapper with zero-blur GPU-friendly scale feedback.
class DetailPressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double scaleDown;
  final HitTestBehavior behavior;

  const DetailPressable({
    super.key,
    required this.child,
    this.onTap,
    this.scaleDown = 0.96,
    this.behavior = HitTestBehavior.opaque,
  });

  @override
  State<DetailPressable> createState() => _DetailPressableState();
}

class _DetailPressableState extends State<DetailPressable> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return GestureDetector(
      behavior: widget.behavior,
      onTapDown: widget.onTap != null
          ? (_) => setState(() => _pressed = true)
          : null,
      onTapUp: widget.onTap != null
          ? (_) => setState(() => _pressed = false)
          : null,
      onTapCancel: widget.onTap != null
          ? () => setState(() => _pressed = false)
          : null,
      onTap: widget.onTap == null
          ? null
          : () {
              HapticFeedback.lightImpact();
              widget.onTap!();
            },
      child: AnimatedScale(
        scale: (_pressed && !reduceMotion) ? widget.scaleDown : 1.0,
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 105),
        curve: AppMotion.easeOut,
        child: widget.child,
      ),
    );
  }
}
