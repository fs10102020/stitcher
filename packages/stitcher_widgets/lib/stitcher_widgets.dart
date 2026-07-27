library;

import 'package:flutter/material.dart';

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

class StatusBanner extends StatelessWidget {
  final String title;
  final String message;
  final IconData icon;
  final bool isError;
  final Widget? action;

  const StatusBanner({
    super.key,
    required this.title,
    required this.message,
    this.icon = Icons.info_outline,
    this.isError = false,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final background = isError ? colors.errorContainer : colors.secondaryContainer;
    final foreground = isError ? colors.onErrorContainer : colors.onSecondaryContainer;
    return Semantics(
      container: true,
      liveRegion: true,
      label: '$title. $message',
      child: Material(
        color: background,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: foreground),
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
              if (action != null) ...[
                const SizedBox(width: 12),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}
