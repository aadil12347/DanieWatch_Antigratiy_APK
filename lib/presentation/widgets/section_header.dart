import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../core/utils/responsive.dart';

/// Section header with title, used before content rows.
class SectionHeader extends StatelessWidget {
  final String title;
  final VoidCallback? onSeeAll;
  final Color? titleColor;
  final TextStyle? titleStyle;
  final Widget? titleWidget;
  final bool showSeeAll;

  const SectionHeader({
    super.key,
    required this.title,
    this.onSeeAll,
    this.titleColor,
    this.titleStyle,
    this.titleWidget,
    this.showSeeAll = true,
  });

  @override
  Widget build(BuildContext context) {
    final r = Responsive(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(r.w(16), r.h(22), r.w(16), r.h(12)),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Flexible(
            child: titleWidget ??
                Text(
                  title,
                  style: titleStyle ??
                      GoogleFonts.plusJakartaSans(
                        color: titleColor ?? AppColors.textPrimary,
                        fontSize: r.f(20).clamp(17.5, 25.0),
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.6,
                      ),
                ),
          ),
          SizedBox(width: r.w(8)),
          if (showSeeAll && onSeeAll != null)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onSeeAll,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'See all',
                      style: GoogleFonts.inter(
                        color: AppColors.textSecondary,
                        fontSize: r.f(13).clamp(11.5, 15.0),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 2),
                    const Icon(
                      Icons.chevron_right_rounded,
                      size: 17,
                      color: AppColors.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class TopTenTitle extends StatelessWidget {
  final String topText;
  final String bottomText;

  const TopTenTitle({
    super.key,
    this.topText = 'CONTENT',
    this.bottomText = 'TODAY',
  });

  @override
  Widget build(BuildContext context) {
    const double fontSize = 72;
    // Premium font for Top 10
    final baseStyle = GoogleFonts.inter(
      fontSize: fontSize,
      fontWeight: FontWeight.w900,
    );

    // Gradient outline paint with rounded joins to fix the 'P' artifact
    final outlinePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..shader = const LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          Color(0xFFE50914), // Netflix-style red
          Color(0x33B81D24), // Dimmer red
        ],
      ).createShader(const Rect.fromLTWH(0, 0, 300, 100));

    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Outlined TOP 10 with manual overlapping
          SizedBox(
            height: fontSize + 15,
            width: 245,
            child: Stack(
              children: [
                _buildLetter('T', 0, baseStyle, outlinePaint),
                _buildLetter('O', 40, baseStyle, outlinePaint),
                _buildLetter('P', 96, baseStyle, outlinePaint),
                _buildLetter('1', 145, baseStyle, outlinePaint),
                _buildLetter('0', 182, baseStyle, outlinePaint),
              ],
            ),
          ),
          const SizedBox(width: 8),
          // SubText Stack (e.g. INDIAN TODAY or HINDI DUB TODAY)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildSubText(topText),
              _buildSubText(bottomText),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLetter(
    String char,
    double left,
    TextStyle style,
    Paint foreground,
  ) {
    return Positioned(
      left: left,
      top: 0,
      child: Text(
        char,
        style: style.copyWith(foreground: foreground),
      ),
    );
  }

  Widget _buildSubText(String text) {
    final double spacing = text.length > 7 ? 2.5 : 8.0;
    return Text(
      text,
      style: GoogleFonts.inter(
        fontSize: 14,
        fontWeight: FontWeight.w800,
        letterSpacing: spacing,
        height: 1.2,
        color: Colors.white,
      ),
    );
  }
}

