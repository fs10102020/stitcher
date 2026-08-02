import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_desktop/stitcher_desktop.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test('selects an absent child and returns slices in numeric order', () async {
    final root = await Directory.systemTemp.createTemp('stitch-slices-');
    addTearDown(() => root.delete(recursive: true));
    final service = DesktopSlicedExportDestinationService(
      pickDirectory: () async => root.path,
    );

    final destination = await service.selectSlicedExportDirectory(
      suggestedName: 'Conversation',
    );

    expect(destination, p.join(root.path, 'Conversation slices'));
    expect(
      await FileSystemEntity.type(destination!),
      FileSystemEntityType.notFound,
    );
    await Directory(destination).create();
    await _png(File(p.join(destination, 'slice_0001.png')));
    await _png(File(p.join(destination, 'slice_0000.png')));

    final receipt = await service.finalizeSlicedEngineOutput(destination);
    expect(receipt.collectionReference, destination);
    expect(receipt.sliceReferences.map(p.basename), [
      'slice_0000.png',
      'slice_0001.png',
    ]);
  });

  test('rejects a sliced export with a missing index', () async {
    final root = await Directory.systemTemp.createTemp('stitch-slice-gap-');
    addTearDown(() => root.delete(recursive: true));
    await _png(File(p.join(root.path, 'slice_0001.png')));
    final service = DesktopSlicedExportDestinationService(
      pickDirectory: () async => null,
    );

    await expectLater(
      service.finalizeSlicedEngineOutput(root.path),
      throwsA(isA<PlatformServiceException>()),
    );
  });
}

Future<void> _png(File file) =>
    file.writeAsBytes(const [137, 80, 78, 71, 13, 10, 26, 10], flush: true);
