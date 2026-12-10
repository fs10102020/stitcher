import 'package:flutter/material.dart';

/// Registration Slate & Optical Teal design tokens for Cross-Platform Stitch.
///
/// Every foreground/background text pair clears WCAG 2.2 AA (>= 4.5:1; primary
/// ink >= 14.4:1, semantic status >= 5.3:1) and every interactive boundary
/// clears WCAG 1.4.11 (>= 3.64:1 Light, >= 4.12:1 Dark).
abstract final class StitcherTokens {
  // Tokenized corner radii (strictly three tiers).
  static const double radiusIndicator = 4;
  static const double radiusControl = 8;
  static const double radiusPanel = 12;

  // Light theme: neutral drafting paper + optical registration teal-blue.
  static const Color lightCanvas = Color(0xFFECEEF0);
  static const Color lightScaffold = Color(0xFFF6F7F8);
  static const Color lightSurface = Color(0xFFFFFFFF);
  static const Color lightSurfaceSubtle = Color(0xFFEFF1F3);
  static const Color lightSurfaceHigh = Color(0xFFE6E9EC);
  static const Color lightSurfaceHighest = Color(0xFFDDE2E6);
  static const Color lightInk = Color(0xFF14171A);
  static const Color lightInkMuted = Color(0xFF4A525A);
  static const Color lightAccent = Color(0xFF0F5E78);
  static const Color lightOnAccent = Color(0xFFFFFFFF);
  static const Color lightAccentContainer = Color(0xFFD6EEF5);
  static const Color lightOnAccentContainer = Color(0xFF093848);
  static const Color lightSecondary = Color(0xFF3E5363);
  static const Color lightOnSecondary = Color(0xFFFFFFFF);
  static const Color lightSecondaryContainer = Color(0xFFE2E9EF);
  static const Color lightOnSecondaryContainer = Color(0xFF1D2C38);
  static const Color lightTertiary = Color(0xFF0D6B68);
  static const Color lightOnTertiary = Color(0xFFFFFFFF);
  static const Color lightTertiaryContainer = Color(0xFFD3F1EE);
  static const Color lightOnTertiaryContainer = Color(0xFF083E3C);
  static const Color lightBorder = Color(0xFF757E87);
  static const Color lightHairline = Color(0xFFD0D5DA);
  static const Color lightAccepted = Color(0xFF1B7A43);
  static const Color lightAcceptedContainer = Color(0xFFDCF5E7);
  static const Color lightOnAcceptedContainer = Color(0xFF0D4425);
  static const Color lightReview = Color(0xFF9A5700);
  static const Color lightReviewContainer = Color(0xFFFEF0D6);
  static const Color lightOnReviewContainer = Color(0xFF5C3300);
  static const Color lightRejected = Color(0xFFB42318);
  static const Color lightRejectedContainer = Color(0xFFFEE4E2);
  static const Color lightOnRejectedContainer = Color(0xFF7A160E);

  // Dark theme: neutral darkroom graphite + luminous optical cyan-teal.
  static const Color darkCanvas = Color(0xFF0E1012);
  static const Color darkScaffold = Color(0xFF14171A);
  static const Color darkSurface = Color(0xFF1B1F23);
  static const Color darkSurfaceSubtle = Color(0xFF22272C);
  static const Color darkSurfaceHigh = Color(0xFF2B3137);
  static const Color darkSurfaceHighest = Color(0xFF353C43);
  static const Color darkInk = Color(0xFFEDF0F2);
  static const Color darkInkMuted = Color(0xFFA4AEB8);
  static const Color darkAccent = Color(0xFF56B8D6);
  static const Color darkOnAccent = Color(0xFF062631);
  static const Color darkAccentContainer = Color(0xFF0F4355);
  static const Color darkOnAccentContainer = Color(0xFFD6EEF5);
  static const Color darkSecondary = Color(0xFFB0C4D4);
  static const Color darkOnSecondary = Color(0xFF1A2A36);
  static const Color darkSecondaryContainer = Color(0xFF263542);
  static const Color darkOnSecondaryContainer = Color(0xFFDCE7F0);
  static const Color darkTertiary = Color(0xFF5AC7C0);
  static const Color darkOnTertiary = Color(0xFF052E2B);
  static const Color darkTertiaryContainer = Color(0xFF124643);
  static const Color darkOnTertiaryContainer = Color(0xFFD3F1EE);
  static const Color darkBorder = Color(0xFF7D8790);
  static const Color darkHairline = Color(0xFF31373E);
  static const Color darkAccepted = Color(0xFF4CC97E);
  static const Color darkAcceptedContainer = Color(0xFF123823);
  static const Color darkOnAcceptedContainer = Color(0xFFC8F3D9);
  static const Color darkReview = Color(0xFFF0A83C);
  static const Color darkReviewContainer = Color(0xFF3F2807);
  static const Color darkOnReviewContainer = Color(0xFFFFE5B8);
  static const Color darkRejected = Color(0xFFF97066);
  static const Color darkRejectedContainer = Color(0xFF4A1512);
  static const Color darkOnRejectedContainer = Color(0xFFFFDAD6);
}

/// Reduced-motion-safe animation timings.
abstract final class StitcherMotion {
  static const Duration fast = Duration(milliseconds: 160);
  static const Duration medium = Duration(milliseconds: 220);
  static const Duration standard = Duration(milliseconds: 260);

  static Duration duration(BuildContext context, Duration base) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : base;
}

/// Shared typography helpers backed by the bundled NotoSans + NotoSansCJK chain.
abstract final class StitcherTypography {
  static const String primaryFamily = 'NotoSans';
  static const List<String> fallbackFamilies = ['NotoSansCJK'];
  static const List<FontFeature> tabularFigures = [
    FontFeature.tabularFigures(),
  ];

  static TextStyle tabular(TextStyle? base) =>
      (base ?? const TextStyle()).copyWith(fontFeatures: tabularFigures);
}

/// Semantic status, drafting-mat, and dual-stroke overlay colors attached to
/// [ThemeData.extensions].
@immutable
class StitcherSemanticColors extends ThemeExtension<StitcherSemanticColors> {
  final Color accepted;
  final Color acceptedContainer;
  final Color onAcceptedContainer;
  final Color review;
  final Color reviewContainer;
  final Color onReviewContainer;
  final Color rejected;
  final Color rejectedContainer;
  final Color onRejectedContainer;
  final Color canvasMat;
  final Color controlBorder;
  final Color hairline;
  final Color overlayOuterStroke;
  final Color overlayInnerStroke;

  const StitcherSemanticColors({
    required this.accepted,
    required this.acceptedContainer,
    required this.onAcceptedContainer,
    required this.review,
    required this.reviewContainer,
    required this.onReviewContainer,
    required this.rejected,
    required this.rejectedContainer,
    required this.onRejectedContainer,
    required this.canvasMat,
    required this.controlBorder,
    required this.hairline,
    required this.overlayOuterStroke,
    required this.overlayInnerStroke,
  });

  static const light = StitcherSemanticColors(
    accepted: StitcherTokens.lightAccepted,
    acceptedContainer: StitcherTokens.lightAcceptedContainer,
    onAcceptedContainer: StitcherTokens.lightOnAcceptedContainer,
    review: StitcherTokens.lightReview,
    reviewContainer: StitcherTokens.lightReviewContainer,
    onReviewContainer: StitcherTokens.lightOnReviewContainer,
    rejected: StitcherTokens.lightRejected,
    rejectedContainer: StitcherTokens.lightRejectedContainer,
    onRejectedContainer: StitcherTokens.lightOnRejectedContainer,
    canvasMat: StitcherTokens.lightCanvas,
    controlBorder: StitcherTokens.lightBorder,
    hairline: StitcherTokens.lightHairline,
    overlayOuterStroke: Color(0xFF0E1012),
    overlayInnerStroke: Color(0xFFFFFFFF),
  );

  static const dark = StitcherSemanticColors(
    accepted: StitcherTokens.darkAccepted,
    acceptedContainer: StitcherTokens.darkAcceptedContainer,
    onAcceptedContainer: StitcherTokens.darkOnAcceptedContainer,
    review: StitcherTokens.darkReview,
    reviewContainer: StitcherTokens.darkReviewContainer,
    onReviewContainer: StitcherTokens.darkOnReviewContainer,
    rejected: StitcherTokens.darkRejected,
    rejectedContainer: StitcherTokens.darkRejectedContainer,
    onRejectedContainer: StitcherTokens.darkOnRejectedContainer,
    canvasMat: StitcherTokens.darkCanvas,
    controlBorder: StitcherTokens.darkBorder,
    hairline: StitcherTokens.darkHairline,
    overlayOuterStroke: Color(0xFF0E1012),
    overlayInnerStroke: Color(0xFFFFFFFF),
  );

  /// Resolves semantic colors from [context], falling back cleanly by
  /// brightness in isolated widget tests that omit [AppTheme].
  static StitcherSemanticColors of(BuildContext context) {
    final extension = Theme.of(context).extension<StitcherSemanticColors>();
    if (extension != null) return extension;
    return Theme.of(context).brightness == Brightness.dark ? dark : light;
  }

  @override
  StitcherSemanticColors copyWith({
    Color? accepted,
    Color? acceptedContainer,
    Color? onAcceptedContainer,
    Color? review,
    Color? reviewContainer,
    Color? onReviewContainer,
    Color? rejected,
    Color? rejectedContainer,
    Color? onRejectedContainer,
    Color? canvasMat,
    Color? controlBorder,
    Color? hairline,
    Color? overlayOuterStroke,
    Color? overlayInnerStroke,
  }) {
    return StitcherSemanticColors(
      accepted: accepted ?? this.accepted,
      acceptedContainer: acceptedContainer ?? this.acceptedContainer,
      onAcceptedContainer: onAcceptedContainer ?? this.onAcceptedContainer,
      review: review ?? this.review,
      reviewContainer: reviewContainer ?? this.reviewContainer,
      onReviewContainer: onReviewContainer ?? this.onReviewContainer,
      rejected: rejected ?? this.rejected,
      rejectedContainer: rejectedContainer ?? this.rejectedContainer,
      onRejectedContainer: onRejectedContainer ?? this.onRejectedContainer,
      canvasMat: canvasMat ?? this.canvasMat,
      controlBorder: controlBorder ?? this.controlBorder,
      hairline: hairline ?? this.hairline,
      overlayOuterStroke: overlayOuterStroke ?? this.overlayOuterStroke,
      overlayInnerStroke: overlayInnerStroke ?? this.overlayInnerStroke,
    );
  }

  @override
  StitcherSemanticColors lerp(
    covariant ThemeExtension<StitcherSemanticColors>? other,
    double t,
  ) {
    if (other is! StitcherSemanticColors) return this;
    return StitcherSemanticColors(
      accepted: Color.lerp(accepted, other.accepted, t) ?? accepted,
      acceptedContainer:
          Color.lerp(acceptedContainer, other.acceptedContainer, t) ??
          acceptedContainer,
      onAcceptedContainer:
          Color.lerp(onAcceptedContainer, other.onAcceptedContainer, t) ??
          onAcceptedContainer,
      review: Color.lerp(review, other.review, t) ?? review,
      reviewContainer:
          Color.lerp(reviewContainer, other.reviewContainer, t) ??
          reviewContainer,
      onReviewContainer:
          Color.lerp(onReviewContainer, other.onReviewContainer, t) ??
          onReviewContainer,
      rejected: Color.lerp(rejected, other.rejected, t) ?? rejected,
      rejectedContainer:
          Color.lerp(rejectedContainer, other.rejectedContainer, t) ??
          rejectedContainer,
      onRejectedContainer:
          Color.lerp(onRejectedContainer, other.onRejectedContainer, t) ??
          onRejectedContainer,
      canvasMat: Color.lerp(canvasMat, other.canvasMat, t) ?? canvasMat,
      controlBorder:
          Color.lerp(controlBorder, other.controlBorder, t) ?? controlBorder,
      hairline: Color.lerp(hairline, other.hairline, t) ?? hairline,
      overlayOuterStroke:
          Color.lerp(overlayOuterStroke, other.overlayOuterStroke, t) ??
          overlayOuterStroke,
      overlayInnerStroke:
          Color.lerp(overlayInnerStroke, other.overlayInnerStroke, t) ??
          overlayInnerStroke,
    );
  }
}
