import 'package:flutter/material.dart';

/// SignalGrid Design System — inspired by clean daylight operations maps (rovr).
class AppColors {
  static const Color canvas = Color(0xFFF8FAFC);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color surfaceMuted = Color(0xFFF1F5F9);
  static const Color border = Color(0xFFE2E8F0);

  static const Color ink = Color(0xFF0F172A);
  static const Color inkMuted = Color(0xFF64748B);
  static const Color inkSubtle = Color(0xFF94A3B8);

  // Single deliberate primary accent (brand + live location + primary CTA)
  static const Color accent = Color(0xFFF97316);
  static const Color accentSoft = Color(0xFFFFF7ED);

  // Semantic signal quality states
  static const Color good = Color(0xFF10B981);
  static const Color goodSoft = Color(0xFFECFDF5);
  static const Color moderate = Color(0xFFF59E0B);
  static const Color moderateSoft = Color(0xFFFFFBEB);
  static const Color poor = Color(0xFFEF4444);
  static const Color poorSoft = Color(0xFFFEF2F2);

  static Color qualityColor(double score) {
    if (score >= 75) return good;
    if (score >= 40) return moderate;
    return poor;
  }

  static Color qualitySoftColor(double score) {
    if (score >= 75) return goodSoft;
    if (score >= 40) return moderateSoft;
    return poorSoft;
  }

  static String qualityLabel(double score, {bool isOutage = false}) {
    if (isOutage) return 'Outage';
    if (score >= 75) return 'Fast';
    if (score >= 40) return 'Moderate';
    return 'Slow';
  }
}

class AppShadows {
  static const List<BoxShadow> floatingCard = [
    BoxShadow(
      color: Color(0x140F172A),
      blurRadius: 20,
      offset: Offset(0, 6),
    ),
    BoxShadow(
      color: Color(0x0A0F172A),
      blurRadius: 4,
      offset: Offset(0, 1),
    ),
  ];

  static const List<BoxShadow> pill = [
    BoxShadow(
      color: Color(0x120F172A),
      blurRadius: 12,
      offset: Offset(0, 3),
    ),
  ];
}

ThemeData buildAppTheme() {
  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    scaffoldBackgroundColor: AppColors.canvas,
    colorScheme: const ColorScheme.light(
      primary: AppColors.accent,
      secondary: AppColors.ink,
      surface: AppColors.surface,
      onSurface: AppColors.ink,
    ),
    cardTheme: const CardThemeData(
      color: AppColors.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(18)),
        side: BorderSide(color: AppColors.border),
      ),
    ),
  );
}
