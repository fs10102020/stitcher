import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_ios/stitcher_ios.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:uuid/uuid.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('stitcher_ios.test.media');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test(
    'installs Photos, mockups, sharing, and maps legacy and structured picker payloads',
    () async {
      final root = await Directory.systemTemp.createTemp('stitcher-ios-test-');
      addTearDown(() => root.delete(recursive: true));
      final photo1 = File(p.join(root.path, 'selected-1.png'));
      final photo2 = File(p.join(root.path, 'selected-2.jpg'));
      await photo1.writeAsBytes(const [1, 2, 3]);
      await photo2.writeAsBytes(const [4, 5, 6, 7]);
      final calls = <MethodCall>[];
      var pickCallCount = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            switch (call.method) {
              case 'getCapabilities':
                return <String, Object?>{
                  'contractVersion': IOSMediaChannel.contractVersion,
                  'canPickPhotos': true,
                };
              case 'pickPhotos':
                pickCallCount += 1;
                if (pickCallCount == 1) {
                  // Legacy list payload.
                  return <Object?>[
                    <String, Object?>{
                      'id': 'photo-1',
                      'displayName': 'selected-1.png',
                      'localPath': photo1.path,
                      'originalReference': 'photos-picker://0',
                      'mimeType': 'image/png',
                      'byteLength': 3,
                    },
                  ];
                }
                // Structured {assets, skipped} payload.
                return <String, Object?>{
                  'assets': <Object?>[
                    <String, Object?>{
                      'id': 'photo-2',
                      'displayName': 'selected-2.jpg',
                      'localPath': photo2.path,
                      'originalReference': 'photos-picker://1',
                      'byteLength': 4,
                    },
                  ],
                  'skipped': <Object?>[
                    <String, Object?>{
                      'index': 2,
                      'originalReference': 'photos-picker://2',
                      'code': 'ios_photo_copy_failed',
                      'message': 'iCloud asset unavailable offline.',
                    },
                  ],
                };
              default:
                throw PlatformException(code: 'unexpected_method');
            }
          });

      final services = await createIosPlatformServices(
        mediaChannel: IOSMediaChannel(channel: channel),
      );

      expect(services.platform, StitchPlatform.ios);
      expect(services.platformLabel, 'iOS');
      expect(services.supports(PlatformCapability.canImportPhotos), isTrue);
      expect(
        services.supports(PlatformCapability.hasConstrainedMemory),
        isTrue,
      );
      expect(services.supports(PlatformCapability.canUseDeviceMockups), isTrue);
      expect(services.supports(PlatformCapability.canShareFiles), isTrue);
      expect(services.shareService, isA<IOSShareService>());
      expect(services.temporaryAssetService, isA<IOSTemporaryAssetService>());
      expect(
        services.applicationIndexStorageService,
        isA<IOSApplicationIndexStorageService>(),
      );
      expect(
        services.deviceMockupCatalogService,
        isA<BuiltInDeviceMockupCatalogService>(),
      );
      expect(services.deviceMockupCatalogService!.definitions, hasLength(4));

      final importService = services.importService! as IOSImportService;
      final singleAssets = await importService.pickImages(allowMultiple: false);
      expect(singleAssets, hasLength(1));
      expect(singleAssets.single.sourcePlatform, StitchPlatform.ios);
      expect(singleAssets.single.localPath, photo1.path);
      expect(singleAssets.single.isTemporary, isTrue);
      expect(singleAssets.single.byteLength, 3);
      expect(importService.lastSkippedItems, isEmpty);

      final structured = await importService.pickImagesWithDiagnostics(
        allowMultiple: true,
      );
      expect(structured.assets, hasLength(1));
      expect(structured.assets.single.localPath, photo2.path);
      expect(structured.assets.single.mimeType, 'image/jpeg');
      expect(structured.skipped, hasLength(1));
      expect(structured.skipped.single.index, 2);
      expect(structured.skipped.single.originalReference, 'photos-picker://2');
      expect(structured.skipped.single.code, 'ios_photo_copy_failed');
      expect(importService.lastSkippedItems, hasLength(1));
      expect(await importService.receiveSharedImages(), isEmpty);

      final pickCalls = calls
          .where((call) => call.method == 'pickPhotos')
          .toList();
      expect(pickCalls, hasLength(2));
      expect(pickCalls[0].arguments, {'allowMultiple': false, 'maximum': 1});
      expect(pickCalls[1].arguments, {'allowMultiple': true, 'maximum': 128});
    },
  );

  test(
    'rejects relative localPath with ios_media_contract_mismatch and maps MissingPluginException',
    () async {
      final media = IOSMediaChannel(channel: channel);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'pickPhotos') {
              return <String, Object?>{
                'assets': <Object?>[
                  <String, Object?>{
                    'id': 'bad-photo',
                    'displayName': 'relative.png',
                    'localPath': 'relative/path/photo.png',
                  },
                ],
                'skipped': const <Object?>[],
              };
            }
            throw MissingPluginException('not registered');
          });

      final importService = IOSImportService(media);
      await expectLater(
        importService.pickImages(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'ios_media_contract_mismatch',
          ),
        ),
      );
      await expectLater(
        media.invoke<Object?>('getCapabilities'),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'ios_media_plugin_missing',
          ),
        ),
      );
    },
  );

  test(
    'fails closed on MissingPluginException and contractVersion mismatch',
    () async {
      // MissingPluginException (no handler registered on channel).
      final missingServices = await createIosPlatformServices(
        mediaChannel: IOSMediaChannel(channel: channel),
      );
      expect(missingServices.platform, StitchPlatform.ios);
      expect(
        missingServices.supports(PlatformCapability.canImportPhotos),
        isFalse,
      );
      expect(missingServices.importService, isNull);
      expect(missingServices.projectStorageService, isNotNull);
      expect(
        missingServices.supports(PlatformCapability.hasConstrainedMemory),
        isTrue,
      );
      expect(
        missingServices.supports(PlatformCapability.canUseDeviceMockups),
        isTrue,
      );

      // Mismatched contractVersion.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            return <String, Object?>{
              'contractVersion': IOSMediaChannel.contractVersion + 1,
              'canPickPhotos': true,
            };
          });
      final mismatchServices = await createIosPlatformServices(
        mediaChannel: IOSMediaChannel(channel: channel),
      );
      expect(
        mismatchServices.supports(PlatformCapability.canImportPhotos),
        isFalse,
      );
      expect(mismatchServices.importService, isNull);

      // PlatformException from native host.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async {
            throw PlatformException(code: 'missing');
          });
      final errorServices = await createIosPlatformServices(
        mediaChannel: IOSMediaChannel(channel: channel),
      );
      expect(
        errorServices.supports(PlatformCapability.canImportPhotos),
        isFalse,
      );
      expect(errorServices.importService, isNull);
    },
  );

  test(
    'IOSProjectStorageService allocates lazily, enforces strict UUIDs, and sorts managed projects',
    () async {
      final root = await Directory.systemTemp.createTemp('stitcher-ios-root-');
      addTearDown(() => root.delete(recursive: true));
      final storage = IOSProjectStorageService(rootOverride: () async => root);

      final olderPath = await storage.allocateProjectDirectory();
      final olderId = p.basename(olderPath);
      expect(Uuid.isValidUUID(fromString: olderId), isTrue);
      // allocateProjectDirectory must not eagerly create the project directory.
      expect(await Directory(olderPath).exists(), isFalse);

      await Directory(olderPath).create(recursive: true);
      final olderDoc = File(p.join(olderPath, 'project.json.recovery'));
      await olderDoc.writeAsString('{}');
      await olderDoc.setLastModified(DateTime.utc(2026, 1, 1));

      final newerPath = await storage.allocateProjectDirectory();
      final newerId = p.basename(newerPath);
      await Directory(newerPath).create(recursive: true);
      final newerDoc = File(p.join(newerPath, 'project.json'));
      await newerDoc.writeAsString('{}');
      await newerDoc.setLastModified(DateTime.utc(2026, 2, 1));

      // Empty directory without project.json or project.json.recovery is ignored.
      await Directory(p.join(root.path, const Uuid().v4())).create();

      final managed = await storage.listManagedProjectDirectories();
      expect(managed, hasLength(2));
      expect(managed[0].projectId, newerId);
      expect(managed[0].hasPrimaryDocument, isTrue);
      expect(managed[0].hasRecoveryDocument, isFalse);
      expect(managed[1].projectId, olderId);
      expect(managed[1].hasPrimaryDocument, isFalse);
      expect(managed[1].hasRecoveryDocument, isTrue);

      expect(await storage.projectDirectoryForId(olderId), olderPath);

      for (final invalidId in const [
        '',
        '../escape',
        'project-123',
        'not-a-valid-uuid',
        '12345678-1234-1234-1234-1234567890ab/sub',
      ]) {
        await expectLater(
          storage.projectDirectoryForId(invalidId),
          throwsA(
            isA<PlatformServiceException>().having(
              (e) => e.code,
              'code',
              'invalid_project_id',
            ),
          ),
        );
      }
    },
  );

  test(
    'IOSApplicationIndexStorageService quarantines index files and IOSTemporaryAssetService stays confined to photos cache',
    () async {
      final root = await Directory.systemTemp.createTemp('stitcher-ios-cache-');
      addTearDown(() => root.delete(recursive: true));

      final indexDb = File(p.join(root.path, 'stitcher_index.sqlite'));
      final indexWal = File(p.join(root.path, 'stitcher_index.sqlite-wal'));
      final keepFile = File(p.join(root.path, 'keep.txt'));
      await indexDb.writeAsString('db');
      await indexWal.writeAsString('wal');
      await keepFile.writeAsString('keep');

      final indexStorage = IOSApplicationIndexStorageService.forTesting(
        () async => root,
      );
      final quarantine = await indexStorage.quarantineApplicationIndex();
      expect(quarantine.quarantinedPaths, hasLength(2));
      expect(await indexDb.exists(), isFalse);
      expect(await indexWal.exists(), isFalse);
      expect(await keepFile.readAsString(), 'keep');

      final photosDir = Directory(p.join(root.path, 'stitcher', 'photos'));
      await photosDir.create(recursive: true);
      final stagedPhoto = File(p.join(photosDir.path, 'staged.png'));
      final outsidePhoto = File(p.join(root.path, 'outside.png'));
      await stagedPhoto.writeAsBytes(const [1, 2, 3]);
      await outsidePhoto.writeAsBytes(const [4, 5, 6]);
      final symlinkPath = p.join(photosDir.path, 'link.png');
      if (!Platform.isWindows) {
        await Link(symlinkPath).create(outsidePhoto.path);
      }

      final tempAssets = IOSTemporaryAssetService(
        cacheDirectoryProvider: () async => root,
      );
      final deleted = await tempAssets.releaseTemporaryAssets([
        stagedPhoto.path,
        outsidePhoto.path,
        if (!Platform.isWindows) symlinkPath,
        '',
      ]);
      expect(deleted, 1);
      expect(await stagedPhoto.exists(), isFalse);
      expect(await outsidePhoto.exists(), isTrue);
    },
  );
}
