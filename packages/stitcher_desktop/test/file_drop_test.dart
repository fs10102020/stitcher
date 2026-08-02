import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher_desktop/stitcher_desktop.dart';

void main() {
  testWidgets('desktop drop adapter emits active state and local paths', (
    tester,
  ) async {
    final active = <bool>[];
    List<String>? paths;
    final widget = const DesktopFileDropTargetService().buildDropTarget(
      child: const SizedBox(),
      onDragActiveChanged: active.add,
      onPathsDropped: (value) => paths = value,
    );
    await tester.pumpWidget(widget);
    final target = tester.widget<DropTarget>(find.byType(DropTarget));

    target.onDragEntered!(
      DropEventDetails(localPosition: Offset.zero, globalPosition: Offset.zero),
    );
    target.onDragDone!(
      DropDoneDetails(
        files: [DropItemFile('/tmp/one.png'), DropItemFile('/tmp/two.jpg')],
        localPosition: Offset.zero,
        globalPosition: Offset.zero,
      ),
    );

    expect(active, [true, false]);
    expect(paths, ['/tmp/one.png', '/tmp/two.jpg']);
  });
}
