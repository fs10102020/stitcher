library;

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
  final VoidCallback? onRefresh;
  final VoidCallback? onRetry;
  final String? retryLabel;
  final String? refreshLabel;

  const PreviewMessage({
    super.key,
    required this.title,
    required this.message,
    this.loading = false,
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
    return Semantics(
      container: true,
      liveRegion: true,
      label: [title, message].where((value) => value.isNotEmpty).join('. '),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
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
                const Icon(Icons.image_not_supported_outlined, size: 52),
              if (title.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(title, style: Theme.of(context).textTheme.titleMedium),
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
