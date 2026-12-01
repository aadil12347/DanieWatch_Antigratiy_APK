import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Calibrated motion tokens (inspired by Apple HIG & Material 3 Standard/Emphasized curves).
/// Tuned to feel crisp and responsive while remaining lightweight on low-end GPUs.
class AppMotion {
  AppMotion._();

  static const Duration instant = Duration(milliseconds: 90);
  static const Duration fast = Duration(milliseconds: 140);
  static const Duration normal = Duration(milliseconds: 220);
  static const Duration medium = Duration(milliseconds: 260);
  static const Duration modal = Duration(milliseconds: 300);

  /// Standard press scale for buttons and interactive cards.
  static const double pressScale = 0.96;
  static const double pressScaleSubtle = 0.98;

  /// Smooth, high-craft deceleration curve without cartoonish bounce.
  static const Curve easeOut = Cubic(0.2, 0.0, 0.0, 1.0);
  static const Curve springOut = Cubic(0.16, 1.0, 0.3, 1.0);
  static const Curve easeIn = Cubic(0.4, 0.0, 1.0, 1.0);
}

class AppColors {
  AppColors._();

  // OLED Cinema Backgrounds — deep cool-neutral obsidian hierarchy
  static const background = Color(0xFF0B0B0E);
  static const surface = Color(0xFF121217);
  static const surfaceElevated = Color(0xFF191920);
  static const surfaceOverlay = Color(0xF215151C); // 95% opaque zero-blur surface
  static const card = Color(0xFF1E1E26);
  static const input = Color(0xFF14141A);

  // Brand / Accent — Cinema Crimson (4.9:1 WCAG AA contrast with white text)
  static const primary = Color(0xFFDC1A28);
  static const primaryHover = Color(0xFFB81420);
  static const primaryGlow = Color(0x38DC1A28);
  static const primaryOnGlass = Color(0xFFFF6B74);
  static const secondary = Color(0xFF6A9BCC);

  // Typography Hierarchy (High-legibility cool zinc-slate scale)
  static const textPrimary = Color(0xFFF4F4F6);
  static const textSecondary = Color(0xFFA1A1AC);
  static const textMuted = Color(0xFF71717E);
  static const textHint = Color(0xFF52525E);

  // Status Colors
  static const success = Color(0xFF34D399);
  static const warning = Color(0xFFFBBF24);
  static const error = Color(0xFFF87171);
  static const errorBg = Color(0x337F1D1D);

  // Rating colors
  static const ratingHigh = Color(0xFF34D399);
  static const ratingMid = Color(0xFFFBBF24);
  static const ratingLow = Color(0xFFF87171);

  // Structural dividers & optical 1px rims (zero-GPU-cost glass outlines)
  static const border = Color(0xFF2B2B35);
  static const divider = Color(0xFF1F1F27);
  static const rimSubtle = Color(0x14FFFFFF);  // 8% white hairline card/poster rim
  static const rimMedium = Color(0x22FFFFFF);  // 13% white elevated control rim
  static const rimBright = Color(0x36FFFFFF);  // 21% white specular highlight rim

  // Gradients
  static const gradientStart = Color(0x00000000);
  static const gradientEnd = Color(0xFF0B0B0E);
  static const heroDimGradient = Color(0x99000000);

  // Liquid Glass tokens — calibrated optical translucency
  static const glassLight = Color(0x12FFFFFF);
  static const glassMedium = Color(0x1AFFFFFF);
  static const glassHeavy = Color(0x26FFFFFF);
  static const glassBorder = Color(0x28FFFFFF);
  static const glassHighlight = Color(0x3BFFFFFF);
  static const glassShadow = Color(0x28000000);
  static const glassSpecular = Color(0x48FFFFFF);

  // Cinema-Crimson Glass accent tokens
  static const glassTintRed = Color(0x0ADC1A28);
  static const glassBorderRed = Color(0x26FF3B47);
  static const glassHighlightRed = Color(0x14FFB4B8);
  static const glassPillGlow = Color(0x24DC1A28);
  static const glassRedCaustic = Color(0x10FFC0C4);
}

class AppTheme {
  AppTheme._();

  static const List<FontFeature> tabularNums = [FontFeature.tabularFigures()];

  static ThemeData get dark {
    final baseTextTheme =
        GoogleFonts.interTextTheme(ThemeData.dark().textTheme);

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: const ColorScheme.dark(
        surface: AppColors.background,
        surfaceContainerHighest: AppColors.surfaceElevated,
        primary: AppColors.primary,
        secondary: AppColors.secondary,
        onSurface: AppColors.textPrimary,
        onPrimary: Colors.white,
        error: AppColors.error,
      ),
      scaffoldBackgroundColor: AppColors.background,
      cardColor: AppColors.card,
      dividerColor: AppColors.divider,
      splashFactory: InkSparkle.splashFactory,

      // AppBar
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.background.withValues(alpha: 0.96),
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: GoogleFonts.plusJakartaSans(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          color: AppColors.textPrimary,
          letterSpacing: -0.5,
        ),
        iconTheme: const IconThemeData(color: AppColors.textPrimary),
      ),

      // Card Theme (Concentric 18px with 1px optical rim)
      cardTheme: CardThemeData(
        color: AppColors.card,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: AppColors.rimSubtle, width: 1),
        ),
        margin: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      ),

      // Dialogs & Bottom Sheets
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surfaceElevated,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: AppColors.rimMedium, width: 1),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.surface,
        modalBackgroundColor: AppColors.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),

      // Bottom Nav
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: AppColors.background,
        selectedItemColor: AppColors.primary,
        unselectedItemColor: AppColors.textSecondary,
        selectedLabelStyle: GoogleFonts.inter(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.1,
        ),
        unselectedLabelStyle: GoogleFonts.inter(
          fontSize: 11,
          fontWeight: FontWeight.w500,
          letterSpacing: 0.1,
        ),
        type: BottomNavigationBarType.fixed,
        elevation: 0,
      ),

      // Typography Scale (Plus Jakarta Sans Display + Inter UI)
      textTheme: baseTextTheme.copyWith(
        displayLarge: GoogleFonts.plusJakartaSans(
          fontSize: 34,
          fontWeight: FontWeight.w800,
          color: AppColors.textPrimary,
          letterSpacing: -1.0,
          height: 1.12,
        ),
        headlineMedium: GoogleFonts.plusJakartaSans(
          fontSize: 26,
          fontWeight: FontWeight.w800,
          color: AppColors.textPrimary,
          letterSpacing: -0.7,
          height: 1.18,
        ),
        titleLarge: GoogleFonts.plusJakartaSans(
          fontSize: 19,
          fontWeight: FontWeight.w700,
          color: AppColors.textPrimary,
          letterSpacing: -0.45,
          height: 1.24,
        ),
        titleMedium: GoogleFonts.inter(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
          letterSpacing: -0.15,
        ),
        bodyLarge: GoogleFonts.inter(
          fontSize: 15,
          fontWeight: FontWeight.w400,
          color: AppColors.textPrimary,
          height: 1.5,
        ),
        bodyMedium: GoogleFonts.inter(
          fontSize: 14,
          fontWeight: FontWeight.w400,
          color: AppColors.textSecondary,
          height: 1.5,
        ),
        labelSmall: GoogleFonts.inter(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: AppColors.textMuted,
          letterSpacing: 0.4,
        ),
      ),

      // Input
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.input,
        hintStyle: GoogleFonts.inter(color: AppColors.textHint, fontSize: 14),
        labelStyle: GoogleFonts.inter(color: AppColors.textSecondary, fontSize: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.primary, width: 1.5),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      ),

      // Buttons
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.primary,
          foregroundColor: Colors.white,
          minimumSize: const Size(64, 48),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          textStyle: GoogleFonts.plusJakartaSans(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.2,
          ),
          elevation: 0,
        ),
      ),

      // Progress Indicators
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.primary,
        linearTrackColor: AppColors.border,
      ),

      // Scrollbar
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered)) return const Color(0xFF52525E);
          return const Color(0xFF3A3A46);
        }),
        trackColor: const WidgetStatePropertyAll(Color(0xFF14141A)),
        radius: const Radius.circular(4),
        thickness: const WidgetStatePropertyAll(6),
      ),

      // Icon
      iconTheme: const IconThemeData(color: AppColors.textSecondary, size: 22),
    );
  }
}
