import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher_platform_api/platform_storage_helpers.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test(
    'quarantines only index files and enumerates portable projects',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'stitcher-platform-storage-',
      );
      addTearDown(() => root.delete(recursive: true));
      for (final suffix in const ['', '-wal', '-shm']) {
        await File(
          p.join(root.path, 'test_db.sqlite$suffix'),
        ).writeAsString('index$suffix');
      }
      final project = Directory(
        p.join(root.path, 'projects', 'portable-project'),
      );
      await project.create(recursive: true);
      await File(p.join(project.path, 'project.json')).writeAsString('{}');
      final unrelated = File(p.join(root.path, 'projects', 'keep-me.txt'));
      await unrelated.writeAsString('portable data');

      final quarantine = await quarantineApplicationIndex(
        documentsDirectory: () async => root,
        databaseName: 'test_db',
      );

      expect(quarantine.quarantinedPaths, hasLength(3));
      for (final suffix in const ['', '-wal', '-shm']) {
        expect(
          await File(p.join(root.path, 'test_db.sqlite$suffix')).exists(),
          isFalse,
        );
      }
      expect(
        quarantine.quarantinedPaths.every(
          (path) => path.contains('.quarantine-'),
        ),
        isTrue,
      );
      expect(await File(p.join(project.path, 'project.json')).exists(), isTrue);
      expect(await unrelated.readAsString(), 'portable data');

      final managed = await listManagedProjectDirectories(
        Directory(p.join(root.path, 'projects')),
      );
      expect(managed, hasLength(1));
      expect(managed.single.projectId, 'portable-project');
      expect(managed.single.hasPrimaryDocument, isTrue);
      expect(managed.single.hasRecoveryDocument, isFalse);
    },
  );

  test('hasQuarantineCollision detects existing quarantine files', () async {
    final root = await Directory.systemTemp.createTemp(
      'stitcher-platform-collision-',
    );
    addTearDown(() => root.delete(recursive: true));
    final source = File(p.join(root.path, 'test.db'));
    await source.writeAsString('data');
    await File('${source.path}.quarantine-123').writeAsString('old');

    final sources = <File>[source];
    expect(await hasQuarantineCollision(sources, '123'), isTrue);
    expect(await hasQuarantineCollision(sources, '999'), isFalse);
  });

  test('mimeTypeFor maps extensions correctly', () {
    expect(mimeTypeFor('image.png'), 'image/png');
    expect(mimeTypeFor('photo.JPG'), 'image/jpeg');
    expect(mimeTypeFor('scan.jpeg'), 'image/jpeg');
    expect(mimeTypeFor('lossless.webp'), 'image/webp');
    expect(mimeTypeFor('photo.avif'), 'image/avif');
    expect(mimeTypeFor('photo.heic'), 'image/heic');
    expect(mimeTypeFor('photo.heif'), 'image/heif');
    expect(mimeTypeFor('doc.pdf'), 'application/pdf');
    expect(mimeTypeFor('text.txt'), isNull);
    expect(mimeTypeFor(''), isNull);
  });
}
