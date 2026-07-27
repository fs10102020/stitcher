import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';

/// Capability-gated desktop drop surface that forwards only local paths.
class DesktopImageDropRegion extends StatefulWidget {
  final bool enabled;
  final Widget child;
  final Future<void> Function(List<String> paths) onPaths;

  const DesktopImageDropRegion({
    super.key,
    required this.enabled,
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
    if (!widget.enabled) return widget.child;
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (details) {
        setState(() => _dragging = false);
        unawaited(
          widget.onPaths([for (final file in details.files) file.path]),
        );
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (_dragging)
            IgnorePointer(
              child: ColoredBox(
                color: Theme.of(
                  context,
                ).colorScheme.primaryContainer.withValues(alpha: 0.86),
                child: Center(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      'Drop images to import',
                      style: Theme.of(context).textTheme.headlineSmall,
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
