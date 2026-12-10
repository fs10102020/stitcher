import 'dart:async';

import 'package:flutter/material.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

import '../../design/tokens.dart';

/// Capability-gated desktop drop surface that forwards only local paths.
class DesktopImageDropRegion extends StatefulWidget {
  final bool enabled;
  final FileDropTargetService? dropTargetService;
  final Widget child;
  final Future<void> Function(List<String> paths) onPaths;

  const DesktopImageDropRegion({
    super.key,
    required this.enabled,
    required this.dropTargetService,
    required this.child,
    required this.onPaths,
  });

  @override
  State<DesktopImageDropRegion> createState() => _DesktopImageDropRegionState();
}

class _DesktopImageDropRegionState extends State<DesktopImageDropRegion> {
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final dropTargetService = widget.dropTargetService;
    if (!widget.enabled || dropTargetService == null) return widget.child;
    final colors = Theme.of(context).colorScheme;
    return dropTargetService.buildDropTarget(
      onDragActiveChanged: (active) {
        if (mounted && _dragging != active) setState(() => _dragging = active);
      },
      onPathsDropped: (paths) => unawaited(widget.onPaths(paths)),
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (_dragging)
            IgnorePointer(
              child: ColoredBox(
                color: colors.primaryContainer.withValues(alpha: 0.92),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(
                        StitcherTokens.radiusPanel,
                      ),
                      border: Border.all(color: colors.primary, width: 2),
                    ),
                    child: Center(
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          AppLocalizations.of(context).dropImagesToImport,
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(color: colors.onPrimaryContainer),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
