library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:stitcher_domain/stitcher_domain.dart';

abstract final class StitcherBreakpoints {
  static const double compact = 600;
  static const double expanded = 1024;
  static const double maxContentWidth = 1200;
}

class ConstrainedContent extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double maxWidth;

  const ConstrainedContent({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(24),
    this.maxWidth = StitcherBreakpoints.maxContentWidth,
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// Accessible section heading that marks a semantic heading landmark.
class SectionHeading extends StatelessWidget {
  final String title;
  final EdgeInsetsGeometry padding;
  final TextStyle? style;

  const SectionHeading({
    super.key,
    required this.title,
    this.padding = const EdgeInsetsDirectional.fromSTEB(0, 20, 0, 8),
    this.style,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      header: true,
      child: Padding(
        padding: padding,
        child: Text(
          title,
          style:
              style ??
              theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
        ),
      ),
    );
  }
}

/// Geometric stitch-and-registration brand emblem (replaces generic wand icons).
class StitcherMark extends StatelessWidget {
  final double size;
  final Color? color;
  final String? semanticLabel;

  const StitcherMark({
    super.key,
    this.size = 28,
    this.color,
    this.semanticLabel,
  });

  @override
  Widget build(BuildContext context) {
    final resolvedColor = color ?? Theme.of(context).colorScheme.primary;
    final mark = CustomPaint(
      size: Size.square(size),
      painter: _StitcherMarkPainter(color: resolvedColor),
    );
    if (semanticLabel == null || semanticLabel!.isEmpty) {
      return ExcludeSemantics(child: mark);
    }
    return Semantics(image: true, label: semanticLabel, child: mark);
  }
}

class _StitcherMarkPainter extends CustomPainter {
  final Color color;

  const _StitcherMarkPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final strokeWidth = math.max(1.8, size.width * 0.085);
    final framePaint =
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round;

    final inset = size.width * 0.14;
    final radius = Radius.circular(size.width * 0.12);
    final topRect = RRect.fromRectAndRadius(
      Rect.fromLTRB(
        inset,
        size.height * 0.1,
        size.width - inset,
        size.height * 0.44,
      ),
      radius,
    );
    final bottomRect = RRect.fromRectAndRadius(
      Rect.fromLTRB(
        inset,
        size.height * 0.56,
        size.width - inset,
        size.height * 0.9,
      ),
      radius,
    );
    canvas.drawRRect(topRect, framePaint);
    canvas.drawRRect(bottomRect, framePaint);

    // Registration seam dashes across the join plane.
    final seamY = size.height * 0.5;
    final dashPaint =
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(size.width * 0.06, seamY),
      Offset(size.width * 0.24, seamY),
      dashPaint,
    );
    canvas.drawLine(
      Offset(size.width * 0.38, seamY),
      Offset(size.width * 0.62, seamY),
      dashPaint,
    );
    canvas.drawLine(
      Offset(size.width * 0.76, seamY),
      Offset(size.width * 0.94, seamY),
      dashPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _StitcherMarkPainter oldDelegate) =>
      oldDelegate.color != color;
}

class StatusBanner extends StatelessWidget {
  final String title;
  final String message;
  final IconData icon;
  final bool isError;
  final bool liveRegion;
  final Widget? action;

  const StatusBanner({
    super.key,
    required this.title,
    required this.message,
    this.icon = Icons.info_outline,
    this.isError = false,
    this.liveRegion = true,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final background =
        isError ? colors.errorContainer : colors.secondaryContainer;
    final foreground =
        isError ? colors.onErrorContainer : colors.onSecondaryContainer;
    final border = isError ? colors.error : colors.outline;
    return Semantics(
      container: true,
      liveRegion: liveRegion,
      child: Material(
        color: background,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: border.withValues(alpha: 0.55)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExcludeSemantics(child: Icon(icon, color: foreground)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: foreground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(message, style: TextStyle(color: foreground)),
                  ],
                ),
              ),
              if (action != null) ...[const SizedBox(width: 12), action!],
            ],
          ),
        ),
      ),
    );
  }
}

abstract final class EngineStatusLabel {
  static String localized(
    EngineAvailability availability,
    String Function() ready,
    String Function() unavailable,
  ) => switch (availability) {
    EngineAvailability.ready => ready(),
    EngineAvailability.unavailable => unavailable(),
  };
}

class PreviewMessage extends StatelessWidget {
  final String title;
  final String message;
  final bool loading;
  final bool? liveRegion;
  final VoidCallback? onRefresh;
  final VoidCallback? onRetry;
  final String? retryLabel;
  final String? refreshLabel;

  const PreviewMessage({
    super.key,
    required this.title,
    required this.message,
    this.loading = false,
    this.liveRegion,
    this.onRefresh,
    this.onRetry,
    this.retryLabel,
    this.refreshLabel,
  }) : assert(onRefresh == null || refreshLabel != null),
       assert(onRetry == null || retryLabel != null);

  factory PreviewMessage.withRefresh({
    Key? key,
    required String title,
    required String message,
    required String refreshLabel,
    VoidCallback? onRefresh,
  }) {
    return PreviewMessage(
      key: key,
      title: title,
      message: message,
      onRefresh: onRefresh,
      refreshLabel: refreshLabel,
    );
  }

  factory PreviewMessage.withRetry({
    Key? key,
    required String message,
    bool loading = false,
    required String retryLabel,
    VoidCallback? onRetry,
  }) {
    return PreviewMessage(
      key: key,
      title: '',
      message: message,
      loading: loading,
      onRetry: onRetry,
      retryLabel: retryLabel,
    );
  }

  @override
  Widget build(BuildContext context) {
    final announce = liveRegion ?? loading;
    return Semantics(
      container: true,
      liveRegion: announce,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (loading)
                const SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                ExcludeSemantics(
                  child: Icon(
                    Icons.image_not_supported_outlined,
                    size: 48,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              if (title.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium,
                  textAlign: TextAlign.center,
                ),
              ],
              if (message.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(message, textAlign: TextAlign.center),
              ],
              if (onRefresh != null && refreshLabel != null) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: onRefresh,
                  icon: const Icon(Icons.refresh),
                  label: Text(refreshLabel!),
                ),
              ],
              if (onRetry != null && retryLabel != null) ...[
                const SizedBox(height: 8),
                TextButton(onPressed: onRetry, child: Text(retryLabel!)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Shared procedural vector thumbnail for the 4 built-in device mockup presets
/// (`phone-portrait`, `tablet-landscape`, `browser-window`, `desktop-laptop`),
/// keeping mockup rendering independent of platform-specific asset packages.
class MockupThumbnailFrame extends StatelessWidget {
  final String presetId;
  final int frameWidth;
  final int frameHeight;
  final double screenLeft;
  final double screenTop;
  final double screenWidth;
  final double screenHeight;
  final double cornerRadius;

  const MockupThumbnailFrame({
    super.key,
    required this.presetId,
    required this.frameWidth,
    required this.frameHeight,
    required this.screenLeft,
    required this.screenTop,
    required this.screenWidth,
    required this.screenHeight,
    required this.cornerRadius,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: CustomPaint(
        painter: _MockupThumbnailPainter(
          presetId: presetId,
          frameWidth: frameWidth > 0 ? frameWidth.toDouble() : 1600,
          frameHeight: frameHeight > 0 ? frameHeight.toDouble() : 1120,
          screenLeft: screenLeft,
          screenTop: screenTop,
          screenWidth: screenWidth,
          screenHeight: screenHeight,
          cornerRadius: cornerRadius,
          chassisColor: colors.surfaceContainerHighest,
          bezelStroke: colors.outline,
          screenFill: colors.surface,
          accentColor: colors.primary,
          mutedInk: colors.onSurfaceVariant,
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _MockupThumbnailPainter extends CustomPainter {
  final String presetId;
  final double frameWidth;
  final double frameHeight;
  final double screenLeft;
  final double screenTop;
  final double screenWidth;
  final double screenHeight;
  final double cornerRadius;
  final Color chassisColor;
  final Color bezelStroke;
  final Color screenFill;
  final Color accentColor;
  final Color mutedInk;

  const _MockupThumbnailPainter({
    required this.presetId,
    required this.frameWidth,
    required this.frameHeight,
    required this.screenLeft,
    required this.screenTop,
    required this.screenWidth,
    required this.screenHeight,
    required this.cornerRadius,
    required this.chassisColor,
    required this.bezelStroke,
    required this.screenFill,
    required this.accentColor,
    required this.mutedInk,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final padding = 8.0;
    final availW = math.max(1.0, size.width - padding * 2);
    final availH = math.max(1.0, size.height - padding * 2);
    final scale = math.min(availW / frameWidth, availH / frameHeight);
    final drawW = frameWidth * scale;
    final drawH = frameHeight * scale;
    final dx = (size.width - drawW) / 2;
    final dy = (size.height - drawH) / 2;

    final chassisRect = Rect.fromLTWH(dx, dy, drawW, drawH);
    final outerRadius = (cornerRadius * scale * 1.15).clamp(4.0, 18.0);
    final chassisRRect = RRect.fromRectAndRadius(
      chassisRect,
      Radius.circular(outerRadius),
    );

    if (presetId == 'desktop-laptop') {
      // Laptop lid + metallic base deck matching `crates/stitch_render/src/mockup.rs`.
      final lidBottom = dy + (screenTop + screenHeight + 36) * scale;
      final lidRect = Rect.fromLTRB(
        dx + drawW * 0.08,
        dy,
        dx + drawW * 0.92,
        math.min(dy + drawH * 0.88, lidBottom),
      );
      final lidRRect = RRect.fromRectAndRadius(
        lidRect,
        Radius.circular(outerRadius),
      );
      canvas.drawRRect(lidRRect, Paint()..color = chassisColor);
      canvas.drawRRect(
        lidRRect,
        Paint()
          ..color = bezelStroke
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
      final baseRect = RRect.fromRectAndCorners(
        Rect.fromLTRB(dx, lidRect.bottom, dx + drawW, dy + drawH),
        bottomLeft: const Radius.circular(6),
        bottomRight: const Radius.circular(6),
      );
      canvas.drawRRect(baseRect, Paint()..color = chassisColor);
      canvas.drawRRect(
        baseRect,
        Paint()
          ..color = bezelStroke
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    } else {
      canvas.drawRRect(chassisRRect, Paint()..color = chassisColor);
      canvas.drawRRect(
        chassisRRect,
        Paint()
          ..color = bezelStroke
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }

    // Screen aperture.
    final screenRect = Rect.fromLTWH(
      dx + screenLeft * scale,
      dy + screenTop * scale,
      screenWidth * scale,
      screenHeight * scale,
    );
    final screenRRect = RRect.fromRectAndRadius(
      screenRect,
      Radius.circular((cornerRadius * scale).clamp(2.0, 12.0)),
    );
    canvas.drawRRect(screenRRect, Paint()..color = screenFill);
    canvas.drawRRect(
      screenRRect,
      Paint()
        ..color = bezelStroke.withValues(alpha: 0.7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );

    // Subtle geometric content guide lines inside the screen aperture.
    final guidePaint =
        Paint()
          ..color = accentColor.withValues(alpha: 0.35)
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round;
    final innerInset = math.max(4.0, screenRect.width * 0.14);
    if (screenRect.width > innerInset * 2 + 4 && screenRect.height > 20) {
      canvas.drawLine(
        Offset(
          screenRect.left + innerInset,
          screenRect.top + screenRect.height * 0.32,
        ),
        Offset(
          screenRect.right - innerInset,
          screenRect.top + screenRect.height * 0.32,
        ),
        guidePaint,
      );
      canvas.drawLine(
        Offset(
          screenRect.left + innerInset,
          screenRect.top + screenRect.height * 0.52,
        ),
        Offset(
          screenRect.left +
              innerInset +
              (screenRect.width - innerInset * 2) * 0.7,
          screenRect.top + screenRect.height * 0.52,
        ),
        guidePaint,
      );
    }

    // Preset-specific chrome details.
    if (presetId == 'browser-window') {
      final dotY = dy + (screenTop * scale) * 0.5;
      final dotRadius = math.max(2.0, 10 * scale);
      for (var i = 0; i < 3; i++) {
        canvas.drawCircle(
          Offset(screenRect.left + dotRadius * (1.5 + i * 3), dotY),
          dotRadius,
          Paint()..color = mutedInk.withValues(alpha: 0.65),
        );
      }
    } else if (presetId == 'phone-portrait') {
      final speakerW = drawW * 0.28;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(chassisRect.center.dx, screenRect.top + 4),
            width: speakerW,
            height: 3,
          ),
          const Radius.circular(1.5),
        ),
        Paint()..color = bezelStroke,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MockupThumbnailPainter oldDelegate) =>
      oldDelegate.presetId != presetId ||
      oldDelegate.frameWidth != frameWidth ||
      oldDelegate.frameHeight != frameHeight ||
      oldDelegate.screenLeft != screenLeft ||
      oldDelegate.screenTop != screenTop ||
      oldDelegate.screenWidth != screenWidth ||
      oldDelegate.screenHeight != screenHeight ||
      oldDelegate.cornerRadius != cornerRadius ||
      oldDelegate.chassisColor != chassisColor ||
      oldDelegate.bezelStroke != bezelStroke ||
      oldDelegate.screenFill != screenFill ||
      oldDelegate.accentColor != accentColor;
}
