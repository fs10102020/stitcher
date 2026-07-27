import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_desktop/stitcher_desktop.dart';

void main() {
  test(
    'quarantines only index files and enumerates portable projects',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'stitcher-desktop-storage-',
      );
      addTearDown(() => root.delete(recursive: true));
      for (final suffix in const ['', '-wal', '-shm']) {
        await File(
          p.join(root.path, 'stitcher_index.sqlite$suffix'),
        ).writeAsString('index$suffix');
      }
      final project = Directory(
        p.join(root.path, 'projects', 'portable-project'),
      );
      await project.create(recursive: true);
      await File(
        p.join(project.path, 'project.json.recovery'),
      ).writeAsString('{}');
      final unrelated = File(p.join(root.path, 'projects', 'keep-me.txt'));
      await unrelated.writeAsString('portable data');

      final indexStorage = DesktopApplicationIndexStorageService.forTesting(
        () async => root,
      );
      final quarantine = await indexStorage.quarantineApplicationIndex();

      expect(quarantine.quarantinedPaths, hasLength(3));
      for (final suffix in const ['', '-wal', '-shm']) {
        expect(
          await File(
            p.join(root.path, 'stitcher_index.sqlite$suffix'),
          ).exists(),
          isFalse,
        );
      }
      expect(
        quarantine.quarantinedPaths.every(
          (path) => path.contains('.quarantine-'),
        ),
        isTrue,
      );
      expect(
        await File(p.join(project.path, 'project.json.recovery')).exists(),
        isTrue,
      );
      expect(await unrelated.readAsString(), 'portable data');

      final projectStorage = DesktopProjectStorageService.forTesting(
        () async => root,
      );
      final managed = await projectStorage.listManagedProjectDirectories();
      expect(managed, hasLength(1));
      expect(managed.single.projectId, 'portable-project');
      expect(managed.single.hasPrimaryDocument, isFalse);
      expect(managed.single.hasRecoveryDocument, isTrue);
    },
  );
}
