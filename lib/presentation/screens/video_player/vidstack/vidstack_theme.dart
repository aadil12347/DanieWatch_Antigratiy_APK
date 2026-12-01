import 'package:flutter/material.dart';

/// Cinema OLED Design System Tokens for the Video Player.
/// Engineered for flagship visual clarity with zero `BackdropFilter` GPU overhead.
class VidstackTheme {
  VidstackTheme._();

  // ─── Surfaces (Zero-Blur High-Contrast Cinema Obsidian) ────────────────
  static const Color surface = Color(0xF20D0E14);
  static const Color surfaceElevate = Color(0xF7141620);
  static const Color surfaceGlass = Color(0xB30D0E15);
  static const Color surfaceOverlay = Color(0xD9090A0F);

  // ─── Optical 1px Rims ──────────────────────────────────────────────────
  static const Color borderSubtle = Color(0x1FFFFFFF);
  static const Color borderMedium = Color(0x2EFFFFFF);
  static const Color borderHighlight = Color(0x47FFFFFF);

  // ─── Typography & Icons ────────────────────────────────────────────────
  static const Color textPrimary = Color(0xFFF8F8FA);
  static const Color textSecondary = Color(0xC7FFFFFF);
  static const Color textMuted = Color(0x80FFFFFF);
  static const Color textDisabled = Color(0x42FFFFFF);

  static const List<FontFeature> tabularNums = [FontFeature.tabularFigures()];

  // ─── Brand & Playback Accents ──────────────────────────────────────────
  static const Color brand = Color(0xFFDC1A28);
  static const Color brandBright = Color(0xFFFF3846);
  static const Color brandGlow = Color(0x47DC1A28);
  static const Color brandSubtle = Color(0x29DC1A28);

  // ─── Sliders & Progress Tracks ─────────────────────────────────────────
  static const Color trackBackground = Color(0x30FFFFFF);
  static const Color trackBuffer = Color(0x66FFFFFF);
  static const Color trackProgress = Color(0xFFDC1A28);
  static const Color trackThumb = Color(0xFFFFFFFF);

  // ─── Radii ─────────────────────────────────────────────────────────────
  static const double blurRadius = 20.0;
  static const double cardRadius = 16.0;
  static const double pillRadius = 999.0;
  static const double buttonRadius = 10.0;

  // ─── Calibrated Motion Timings ─────────────────────────────────────────
  static const Duration fastAnim = Duration(milliseconds: 140);
  static const Duration normalAnim = Duration(milliseconds: 220);
  static const Duration springAnim = Duration(milliseconds: 280);

  // ─── Multi-Stop Banding-Free Cinema Vignette Scrims ────────────────────
  static const LinearGradient topScrim = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      Color(0xDE000000),
      Color(0x99000000),
      Color(0x3D000000),
      Color(0x00000000),
    ],
    stops: [0.0, 0.38, 0.72, 1.0],
  );

  static const LinearGradient bottomScrim = LinearGradient(
    begin: Alignment.bottomCenter,
    end: Alignment.topCenter,
    colors: [
      Color(0xEB000000),
      Color(0xAD000000),
      Color(0x47000000),
      Color(0x00000000),
    ],
    stops: [0.0, 0.42, 0.76, 1.0],
  );
}
