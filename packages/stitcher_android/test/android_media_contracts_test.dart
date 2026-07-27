import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher_android/stitcher_android.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('maps known and unknown native errors to typed wire codes', () {
    expect(
      AndroidMediaErrorCode.fromWire('permission_required'),
      AndroidMediaErrorCode.permissionRequired,
    );
    expect(
      AndroidMediaErrorCode.fromWire('future_native_code'),
      AndroidMediaErrorCode.androidMediaOperationFailed,
    );
    expect(
      AndroidMediaErrorCode.sharedImagesLimitExceeded.wireName,
      'shared_images_limit_exceeded',
    );
  });

  test(
    'advertises video import only when the native host confirms it',
    () async {
      Future<PlatformServiceBundle> createBundle(bool supported) async {
        final channel = MethodChannel('test.video.capability.$supported');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              expect(call.method, 'getCapabilities');
              return <String, Object?>{'canImportVideo': supported};
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null),
        );
        return createAndroidPlatformServices(
          mediaChannel: AndroidMediaChannel(channel: channel),
        );
      }

      final supported = await createBundle(true);
      expect(
        supported.capabilities,
        contains(PlatformCapability.canImportVideo),
      );
      expect(supported.videoImportService, isA<AndroidVideoImportService>());

      final unsupported = await createBundle(false);
      expect(
        unsupported.capabilities,
        isNot(contains(PlatformCapability.canImportVideo)),
      );
      expect(unsupported.videoImportService, isNull);
    },
  );

  test('picks a content video and maps bounded normalized frames', () async {
    const root = '/cache/normalized/video-import/batch-id';
    final channel = const MethodChannel('test.video.extract');
    MethodCall? received;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          received = call;
          return <String, Object?>{
            'displayName': 'scroll.mp4',
            'originalReference': root,
            'durationMs': 1000,
            'frames': [
              _videoFrame(root, index: 0, timestampMs: 0),
              _videoFrame(root, index: 1, timestampMs: 999),
            ],
          };
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final service = AndroidVideoImportService(
      AndroidMediaChannel(channel: channel),
      pickVideoFile: () async => PlatformFile(
        name: 'scroll.mp4',
        size: 42,
        path: '/picker/cache/scroll.mp4',
        identifier: 'content://provider/video/42',
      ),
    );

    final batch = await service.pickVideo(maximumFrames: 999);

    expect(received?.method, 'extractVideoFrames');
    expect(received?.arguments, {
      'reference': 'content://provider/video/42',
      'displayName': 'scroll.mp4',
      'maximumFrames': 120,
    });
    expect(batch?.displayName, 'scroll.mp4');
    expect(batch?.originalReference, root);
    expect(batch?.frames.map((frame) => frame.timestampMs), [0, 999]);
    expect(batch?.frames.every((frame) => frame.asset.isTemporary), isTrue);
    expect(
      batch?.frames.every((frame) => frame.asset.mimeType == 'image/png'),
      isTrue,
    );
  });

  test('rejects native video results that leak a provider URI', () async {
    final channel = const MethodChannel('test.video.invalid-contract');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          return <String, Object?>{
            'displayName': 'scroll.mp4',
            'originalReference': 'content://provider/video/42',
            'durationMs': 1000,
            'frames': const [],
          };
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final service = AndroidVideoImportService(
      AndroidMediaChannel(channel: channel),
      pickVideoFile: () async => PlatformFile(
        name: 'scroll.mp4',
        size: 42,
        path: '/picker/cache/scroll.mp4',
      ),
    );

    await expectLater(
      service.pickVideo(),
      throwsA(
        isA<PlatformServiceException>().having(
          (error) => error.code,
          'code',
          AndroidMediaErrorCode.androidMediaContractMismatch.wireName,
        ),
      ),
    );
  });

  test('uses a local picker path when no content URI is available', () async {
    const root = '/cache/normalized/video-import/local-batch';
    final channel = const MethodChannel('test.video.local-path');
    MethodCall? received;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          received = call;
          return <String, Object?>{
            'displayName': 'local.mp4',
            'originalReference': root,
            'durationMs': 500,
            'frames': [
              _videoFrame(root, index: 0, timestampMs: 0),
              _videoFrame(root, index: 1, timestampMs: 499),
            ],
          };
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final service = AndroidVideoImportService(
      AndroidMediaChannel(channel: channel),
      pickVideoFile: () async => PlatformFile(
        name: 'local.mp4',
        size: 42,
        path: '/picker/cache/local.mp4',
      ),
    );

    await service.pickVideo(maximumFrames: 10);

    expect(
      (received?.arguments as Map<Object?, Object?>)['reference'],
      '/picker/cache/local.mp4',
    );
  });
}

Map<String, Object?> _videoFrame(
  String root, {
  required int index,
  required int timestampMs,
}) {
  final path = '$root/frame-$index.png';
  return {
    'timestampMs': timestampMs,
    'asset': <String, Object?>{
      'id': 'frame-$index',
      'displayName': 'frame-$index.png',
      'localPath': path,
      'originalReference': path,
      'width': 1080,
      'height': 2400,
      'byteLength': 1024,
      'mimeType': 'image/png',
      'sourcePlatform': 'android',
      'isTemporary': true,
    },
  };
}
