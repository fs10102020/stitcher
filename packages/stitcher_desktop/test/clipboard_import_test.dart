import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_desktop/stitcher_desktop.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  late Directory sandbox;
  late Directory managedRoot;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('stitcher-clipboard-test-');
    managedRoot = Directory(p.join(sandbox.path, 'managed'));
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  test('clipboard import returns an app-managed temporary path', () async {
    final source = _FakeClipboardSource();
    final service = DesktopClipboardImageImportService(
      StitchPlatform.linux,
      source: source,
      temporaryRoot: () async => managedRoot,
      maximumBytes: 1024,
    );

    final asset = await service.importImage();

    expect(source.maximumBytes, 1024);
    expect(asset, isNotNull);
    expect(asset!.isTemporary, isTrue);
    expect(asset.mimeType, 'image/png');
    expect(asset.originalReference, 'clipboard://image');
    expect(p.isWithin(managedRoot.path, asset.localPath), isTrue);
    expect(await File(asset.localPath).readAsBytes(), [1, 2, 3, 4]);
  });

  test(
    'temporary cleanup cannot delete files outside its managed root',
    () async {
      await managedRoot.create(recursive: true);
      final managed = File(p.join(managedRoot.path, 'clipboard.png'));
      final outside = File(p.join(sandbox.path, 'keep.png'));
      await managed.writeAsBytes([1]);
      await outside.writeAsBytes([2]);
      final service = DesktopTemporaryAssetService(
        temporaryRoot: () async => managedRoot,
      );

      final released = await service.releaseTemporaryAssets([
        managed.path,
        managed.path,
        outside.path,
      ]);

      expect(released, 1);
      expect(await managed.exists(), isFalse);
      expect(await outside.exists(), isTrue);
    },
  );

  test(
    'external path import accepts supported files and ignores the rest',
    () async {
      final png = File(p.join(sandbox.path, 'shot.png'));
      final text = File(p.join(sandbox.path, 'notes.txt'));
      await png.writeAsBytes([0x89, 0x50, 0x4e, 0x47]);
      await text.writeAsString('not an image');
      final service = DesktopExternalFileImportService(StitchPlatform.windows);

      final assets = await service.importPaths([
        png.path,
        png.path,
        text.path,
        p.join(sandbox.path, 'missing.jpg'),
      ]);

      expect(assets, hasLength(1));
      expect(assets.single.displayName, 'shot.png');
      expect(assets.single.mimeType, 'image/png');
      expect(assets.single.sourcePlatform, StitchPlatform.windows);
      expect(assets.single.isTemporary, isFalse);

      final temporary = File(p.join(managedRoot.path, 'capture.png'));
      await temporary.parent.create(recursive: true);
      await temporary.writeAsBytes([0x89, 0x50, 0x4e, 0x47]);
      final temporaryAware = DesktopExternalFileImportService(
        StitchPlatform.windows,
        temporaryRoot: () async => managedRoot,
      );
      final temporaryAssets = await temporaryAware.importPaths([
        temporary.path,
      ]);
      expect(temporaryAssets.single.isTemporary, isTrue);
    },
  );

  test(
    'clipboard import handles WebP, empty clipboard, typed failures, and wraps unexpected errors',
    () async {
      final webpService = DesktopClipboardImageImportService(
        StitchPlatform.linux,
        source: _FakeClipboardSource(extension: 'webp', mimeType: 'image/webp'),
        temporaryRoot: () async => managedRoot,
      );
      final webpAsset = await webpService.importImage();
      expect(webpAsset, isNotNull);
      expect(webpAsset!.mimeType, 'image/webp');
      expect(webpAsset.displayName, 'Clipboard image.webp');
      expect(webpAsset.isTemporary, isTrue);

      final emptyService = DesktopClipboardImageImportService(
        StitchPlatform.linux,
        source: _FakeClipboardSource(returnNull: true),
        temporaryRoot: () async => managedRoot,
      );
      expect(await emptyService.importImage(), isNull);

      for (final code in const [
        'clipboard_unavailable',
        'clipboard_image_too_large',
        'clipboard_image_timeout',
      ]) {
        final typedFailure = DesktopClipboardImageImportService(
          StitchPlatform.linux,
          source: _FakeClipboardSource(
            error: PlatformServiceException(code: code, message: 'failed'),
          ),
          temporaryRoot: () async => managedRoot,
        );
        await expectLater(
          typedFailure.importImage(),
          throwsA(
            isA<PlatformServiceException>().having((e) => e.code, 'code', code),
          ),
        );
      }

      final unexpectedFailure = DesktopClipboardImageImportService(
        StitchPlatform.linux,
        source: _FakeClipboardSource(error: StateError('native crash')),
        temporaryRoot: () async => managedRoot,
      );
      await expectLater(
        unexpectedFailure.importImage(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'clipboard_image_import_failed',
          ),
        ),
      );
    },
  );

  test(
    'temporary cleanup prunes empty nested parents while keeping managed root and non-empty siblings',
    () async {
      final nestedEmpty = Directory(
        p.join(managedRoot.path, 'video-import', 'batch-a'),
      )..createSync(recursive: true);
      final nestedShared = Directory(
        p.join(managedRoot.path, 'video-import', 'batch-b'),
      )..createSync(recursive: true);
      final fileA = File(p.join(nestedEmpty.path, 'frame-1.png'))
        ..writeAsBytesSync(const [1]);
      final fileB1 = File(p.join(nestedShared.path, 'frame-1.png'))
        ..writeAsBytesSync(const [2]);
      final fileB2 = File(p.join(nestedShared.path, 'frame-2.png'))
        ..writeAsBytesSync(const [3]);

      final service = DesktopTemporaryAssetService(
        temporaryRoot: () async => managedRoot,
      );

      expect(
        await service.releaseTemporaryAssets([fileA.path, fileB1.path]),
        2,
      );
      expect(await nestedEmpty.exists(), isFalse);
      expect(await nestedShared.exists(), isTrue);
      expect(await fileB2.exists(), isTrue);
      expect(await managedRoot.exists(), isTrue);

      expect(await service.releaseTemporaryAssets([fileB2.path]), 1);
      expect(await nestedShared.exists(), isFalse);
      expect(
        await Directory(p.join(managedRoot.path, 'video-import')).exists(),
        isFalse,
      );
      // Managed root itself must never be deleted.
      expect(await managedRoot.exists(), isTrue);
    },
  );
}

class _FakeClipboardSource implements DesktopClipboardImageSource {
  final String extension;
  final String mimeType;
  final bool returnNull;
  final Object? error;
  int? maximumBytes;

  _FakeClipboardSource({
    this.extension = 'png',
    this.mimeType = 'image/png',
    this.returnNull = false,
    this.error,
  });

  @override
  Future<DesktopClipboardStagedFile?> stageImage(
    Directory destination, {
    required int maximumBytes,
  }) async {
    this.maximumBytes = maximumBytes;
    if (error != null) throw error!;
    if (returnNull) return null;
    final file = File(p.join(destination.path, 'clipboard-test.$extension'));
    await file.writeAsBytes(const [1, 2, 3, 4]);
    return DesktopClipboardStagedFile(
      path: file.path,
      displayName: 'Clipboard image.$extension',
      mimeType: mimeType,
      byteLength: 4,
    );
  }
}
