import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/widgets.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

class DesktopFileDropTargetService implements FileDropTargetService {
  const DesktopFileDropTargetService();

  @override
  Widget buildDropTarget({
    required Widget child,
    required void Function(bool active) onDragActiveChanged,
    required void Function(List<String> paths) onPathsDropped,
  }) {
    return DropTarget(
      onDragEntered: (_) => onDragActiveChanged(true),
      onDragExited: (_) => onDragActiveChanged(false),
      onDragDone: (details) {
        onDragActiveChanged(false);
        onPathsDropped([for (final file in details.files) file.path]);
      },
      child: child,
    );
  }
}
