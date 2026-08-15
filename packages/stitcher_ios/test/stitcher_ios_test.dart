import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher_ios/stitcher_ios.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('stitcher_ios.test.media');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test(
    'installs the Photos capability and maps bounded local assets',
    () async {
      final root = await Directory.systemTemp.createTemp('stitcher-ios-test-');
      addTearDown(() => root.delete(recursive: true));
      final photo = File('${root.path}/selected.png');
      await photo.writeAsBytes(const [1, 2, 3]);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            switch (call.method) {
              case 'getCapabilities':
                return <String, Object?>{
                  'contractVersion': IOSMediaChannel.contractVersion,
                  'canPickPhotos': true,
                };
              case 'pickPhotos':
                return <Object?>[
                  <String, Object?>{
                    'id': 'photo-1',
                    'displayName': 'selected.png',
                    'localPath': photo.path,
                    'originalReference': 'photos-picker://0',
                    'mimeType': 'image/png',
                    'byteLength': 3,
                  },
                ];
              default:
                throw PlatformException(code: 'unexpected_method');
            }
          });

      final services = await createIosPlatformServices(
        mediaChannel: IOSMediaChannel(channel: channel),
      );

      expect(services.platform, StitchPlatform.ios);
      expect(services.supports(PlatformCapability.canImportPhotos), isTrue);
      final assets = await services.importService!.pickImages(
        allowMultiple: false,
      );
      expect(assets, hasLength(1));
      expect(assets.single.sourcePlatform, StitchPlatform.ios);
      expect(assets.single.localPath, photo.path);
      expect(assets.single.isTemporary, isTrue);
      expect(assets.single.byteLength, 3);
    },
  );

  test(
    'keeps project paths under the managed root and indexes documents',
    () async {
      final root = await Directory.systemTemp.createTemp('stitcher-ios-root-');
      addTearDown(() => root.delete(recursive: true));
      final storage = IOSProjectStorageService(rootOverride: () async => root);

      final projectPath = await storage.allocateProjectDirectory();
      final projectId = projectPath.split(Platform.pathSeparator).last;
      await File('$projectPath/project.json.recovery').writeAsString('{}');

      final managed = await storage.listManagedProjectDirectories();
      expect(managed, hasLength(1));
      expect(managed.single.projectId, projectId);
      expect(managed.single.hasRecoveryDocument, isTrue);
      expect(await storage.projectDirectoryForId(projectId), projectPath);
      expect(
        () => storage.projectDirectoryForId('../escape'),
        throwsA(isA<PlatformServiceException>()),
      );
    },
  );

  test('fails closed when the native plugin is missing', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async {
          throw PlatformException(code: 'missing');
        });

    final services = await createIosPlatformServices(
      mediaChannel: IOSMediaChannel(channel: channel),
    );

    expect(services.platform, StitchPlatform.ios);
    expect(services.supports(PlatformCapability.canImportPhotos), isFalse);
    expect(services.importService, isNull);
    expect(services.projectStorageService, isNotNull);
  });
}
