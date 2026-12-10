import 'package:flutter/material.dart';

import 'tokens.dart';

/// Subject-grounded "Registration Slate & Optical Teal" light and dark themes.
class AppTheme {
  static ThemeData get light => _buildTheme(Brightness.light);

  static ThemeData get dark => _buildTheme(Brightness.dark);

  static ColorScheme _colorScheme(Brightness brightness) {
    if (brightness == Brightness.dark) {
      return const ColorScheme(
        brightness: Brightness.dark,
        primary: StitcherTokens.darkAccent,
        onPrimary: StitcherTokens.darkOnAccent,
        primaryContainer: StitcherTokens.darkAccentContainer,
        onPrimaryContainer: StitcherTokens.darkOnAccentContainer,
        secondary: StitcherTokens.darkSecondary,
        onSecondary: StitcherTokens.darkOnSecondary,
        secondaryContainer: StitcherTokens.darkSecondaryContainer,
        onSecondaryContainer: StitcherTokens.darkOnSecondaryContainer,
        tertiary: StitcherTokens.darkTertiary,
        onTertiary: StitcherTokens.darkOnTertiary,
        tertiaryContainer: StitcherTokens.darkTertiaryContainer,
        onTertiaryContainer: StitcherTokens.darkOnTertiaryContainer,
        error: StitcherTokens.darkRejected,
        onError: Color(0xFF3E0B08),
        errorContainer: StitcherTokens.darkRejectedContainer,
        onErrorContainer: StitcherTokens.darkOnRejectedContainer,
        surface: StitcherTokens.darkSurface,
        onSurface: StitcherTokens.darkInk,
        onSurfaceVariant: StitcherTokens.darkInkMuted,
        surfaceContainerLowest: StitcherTokens.darkCanvas,
        surfaceContainerLow: StitcherTokens.darkSurface,
        surfaceContainer: StitcherTokens.darkSurfaceSubtle,
        surfaceContainerHigh: StitcherTokens.darkSurfaceHigh,
        surfaceContainerHighest: StitcherTokens.darkSurfaceHighest,
        outline: StitcherTokens.darkBorder,
        outlineVariant: StitcherTokens.darkHairline,
        shadow: Colors.black,
        scrim: Colors.black,
        inverseSurface: StitcherTokens.lightSurface,
        onInverseSurface: StitcherTokens.lightInk,
        inversePrimary: StitcherTokens.lightAccent,
      );
    }
    return const ColorScheme(
      brightness: Brightness.light,
      primary: StitcherTokens.lightAccent,
      onPrimary: StitcherTokens.lightOnAccent,
      primaryContainer: StitcherTokens.lightAccentContainer,
      onPrimaryContainer: StitcherTokens.lightOnAccentContainer,
      secondary: StitcherTokens.lightSecondary,
      onSecondary: StitcherTokens.lightOnSecondary,
      secondaryContainer: StitcherTokens.lightSecondaryContainer,
      onSecondaryContainer: StitcherTokens.lightOnSecondaryContainer,
      tertiary: StitcherTokens.lightTertiary,
      onTertiary: StitcherTokens.lightOnTertiary,
      tertiaryContainer: StitcherTokens.lightTertiaryContainer,
      onTertiaryContainer: StitcherTokens.lightOnTertiaryContainer,
      error: StitcherTokens.lightRejected,
      onError: Colors.white,
      errorContainer: StitcherTokens.lightRejectedContainer,
      onErrorContainer: StitcherTokens.lightOnRejectedContainer,
      surface: StitcherTokens.lightSurface,
      onSurface: StitcherTokens.lightInk,
      onSurfaceVariant: StitcherTokens.lightInkMuted,
      surfaceContainerLowest: StitcherTokens.lightCanvas,
      surfaceContainerLow: StitcherTokens.lightSurface,
      surfaceContainer: StitcherTokens.lightSurfaceSubtle,
      surfaceContainerHigh: StitcherTokens.lightSurfaceHigh,
      surfaceContainerHighest: StitcherTokens.lightSurfaceHighest,
      outline: StitcherTokens.lightBorder,
      outlineVariant: StitcherTokens.lightHairline,
      shadow: Colors.black,
      scrim: Colors.black,
      inverseSurface: StitcherTokens.darkSurface,
      onInverseSurface: StitcherTokens.darkInk,
      inversePrimary: StitcherTokens.darkAccent,
    );
  }

  static TextTheme _textTheme(ColorScheme colors) {
    final base = Typography.material2021().black.apply(
      fontFamily: StitcherTypography.primaryFamily,
      fontFamilyFallback: StitcherTypography.fallbackFamilies,
      bodyColor: colors.onSurface,
      displayColor: colors.onSurface,
    );
    return base.copyWith(
      headlineMedium: base.headlineMedium?.copyWith(
        fontSize: 26,
        height: 1.3,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
      ),
      headlineSmall: base.headlineSmall?.copyWith(
        fontSize: 21,
        height: 1.35,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.1,
      ),
      titleLarge: base.titleLarge?.copyWith(
        fontSize: 18,
        height: 1.4,
        fontWeight: FontWeight.w600,
      ),
      titleMedium: base.titleMedium?.copyWith(
        fontSize: 15,
        height: 1.45,
        fontWeight: FontWeight.w600,
      ),
      titleSmall: base.titleSmall?.copyWith(
        fontSize: 13.5,
        height: 1.45,
        fontWeight: FontWeight.w600,
      ),
      bodyLarge: base.bodyLarge?.copyWith(fontSize: 15, height: 1.5),
      bodyMedium: base.bodyMedium?.copyWith(fontSize: 14, height: 1.5),
      bodySmall: base.bodySmall?.copyWith(fontSize: 12.5, height: 1.45),
      labelLarge: base.labelLarge?.copyWith(
        fontSize: 14,
        height: 1.35,
        fontWeight: FontWeight.w600,
      ),
      labelMedium: base.labelMedium?.copyWith(
        fontSize: 12.5,
        height: 1.35,
        fontWeight: FontWeight.w500,
      ),
      labelSmall: base.labelSmall?.copyWith(
        fontSize: 11.5,
        height: 1.35,
        fontWeight: FontWeight.w500,
      ),
    );
  }

  static ThemeData _buildTheme(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final colors = _colorScheme(brightness);
    final semantic = isDark
        ? StitcherSemanticColors.dark
        : StitcherSemanticColors.light;
    final scaffoldBackground = isDark
        ? StitcherTokens.darkScaffold
        : StitcherTokens.lightScaffold;
    final controlRadius = BorderRadius.circular(StitcherTokens.radiusControl);
    final panelRadius = BorderRadius.circular(StitcherTokens.radiusPanel);
    final textTheme = _textTheme(colors);

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colors,
      fontFamily: StitcherTypography.primaryFamily,
      fontFamilyFallback: StitcherTypography.fallbackFamilies,
      textTheme: textTheme,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
      scaffoldBackgroundColor: scaffoldBackground,
      extensions: [semantic],
      dividerTheme: DividerThemeData(
        color: colors.outlineVariant,
        thickness: 1,
        space: 1,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: colors.surface,
        foregroundColor: colors.onSurface,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: colors.surface,
        indicatorColor: colors.primaryContainer,
        selectedIconTheme: IconThemeData(color: colors.onPrimaryContainer),
        selectedLabelTextStyle: textTheme.labelMedium?.copyWith(
          color: colors.onSurface,
          fontWeight: FontWeight.w600,
        ),
        unselectedIconTheme: IconThemeData(color: colors.onSurfaceVariant),
        unselectedLabelTextStyle: textTheme.labelMedium?.copyWith(
          color: colors.onSurfaceVariant,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: colors.primaryContainer,
      ),
      cardTheme: CardThemeData(
        color: colors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: panelRadius,
          side: BorderSide(color: colors.outline, width: 1),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: panelRadius,
          side: BorderSide(color: colors.outline, width: 1),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceContainer,
        border: OutlineInputBorder(
          borderRadius: controlRadius,
          borderSide: BorderSide(color: colors.outline, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: controlRadius,
          borderSide: BorderSide(color: colors.outline, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: controlRadius,
          borderSide: BorderSide(color: colors.primary, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: controlRadius,
          borderSide: BorderSide(color: colors.error, width: 1.5),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: controlRadius,
          borderSide: BorderSide(color: colors.error, width: 2),
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: controlRadius,
          borderSide: BorderSide(color: colors.outlineVariant, width: 1),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 44),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: controlRadius),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 44),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          side: BorderSide(color: colors.outline),
          shape: RoundedRectangleBorder(borderRadius: controlRadius),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          elevation: 0,
          minimumSize: const Size(48, 44),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: controlRadius),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 44),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          shape: RoundedRectangleBorder(borderRadius: controlRadius),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          side: BorderSide(color: colors.outline),
          shape: RoundedRectangleBorder(borderRadius: controlRadius),
          selectedBackgroundColor: colors.primaryContainer,
          selectedForegroundColor: colors.onPrimaryContainer,
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: colors.surfaceContainer,
        side: BorderSide(color: colors.outline),
        shape: RoundedRectangleBorder(borderRadius: controlRadius),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(minimumSize: const Size.square(48)),
      ),
      menuBarTheme: MenuBarThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(colors.surfaceContainer),
          elevation: const WidgetStatePropertyAll(0),
          shape: WidgetStatePropertyAll(
            LinearBorder.bottom(side: BorderSide(color: colors.outlineVariant)),
          ),
        ),
      ),
    );
  }
}
