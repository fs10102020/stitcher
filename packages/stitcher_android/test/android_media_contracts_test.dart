import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher_android/stitcher_android.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('debug integration evidence sends a scoped read-only request', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('test.android.integration.evidence');
    Map<Object?, Object?>? arguments;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getIntegrationTestState');
      arguments = (call.arguments as Map).cast<Object?, Object?>();
      return <String, Object?>{'contractVersion': 2, 'sdkInt': 34};
    });

    final result = await AndroidMediaChannel(channel: channel)
        .integrationTestState(
          'mediaStore',
          uri: 'content://media/external/images/media/1',
        );

    expect(result, {'contractVersion': 2, 'sdkInt': 34});
    expect(arguments, {
      'token': 'stitcher-android-e2e-v1',
      'operation': 'mediaStore',
      'uri': 'content://media/external/images/media/1',
    });
  });

  test('memory evidence sends bounded workload sampling fields', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('test.android.memory.evidence');
    Map<Object?, Object?>? arguments;
    messenger.setMockMethodCallHandler(channel, (call) async {
      arguments = (call.arguments as Map).cast<Object?, Object?>();
      return <String, Object?>{
        'schemaVersion': 1,
        'kind': 'android_memory_sample',
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final result = await AndroidMediaChannel(channel: channel)
        .integrationTestState(
          'memory',
          workload: 'long-output-png',
          phase: 'running',
          sampleIndex: 7,
        );

    expect(result['schemaVersion'], 1);
    expect(arguments, {
      'token': 'stitcher-android-e2e-v1',
      'operation': 'memory',
      'workload': 'long-output-png',
      'phase': 'running',
      'sampleIndex': 7,
    });
  });

  test('maps all 43 known and unknown native errors to typed wire codes', () {
    final wireNames = <String>{};
    for (final code in AndroidMediaErrorCode.values) {
      expect(
        code.wireName,
        matches(RegExp(r'^[a-z0-9_]+$')),
        reason: '${code.name} wireName must be snake_case',
      );
      expect(
        wireNames.add(code.wireName),
        isTrue,
        reason: 'duplicate wireName ${code.wireName}',
      );
      expect(AndroidMediaErrorCode.fromWire(code.wireName), code);
    }
    expect(AndroidMediaErrorCode.values, hasLength(43));
    expect(
      AndroidMediaErrorCode.fromWire('permission_required'),
      AndroidMediaErrorCode.permissionRequired,
    );
    expect(
      AndroidMediaErrorCode.fromWire('live_capture_in_progress'),
      AndroidMediaErrorCode.liveCaptureInProgress,
    );
    expect(
      AndroidMediaErrorCode.fromWire('live_capture_not_found'),
      AndroidMediaErrorCode.liveCaptureNotFound,
    );
    expect(
      AndroidMediaErrorCode.fromWire('live_capture_audio_unsupported'),
      AndroidMediaErrorCode.liveCaptureAudioUnsupported,
    );
    expect(
      AndroidMediaErrorCode.fromWire('live_capture_start_failed'),
      AndroidMediaErrorCode.liveCaptureStartFailed,
    );
    expect(
      AndroidMediaErrorCode.fromWire('live_capture_failed'),
      AndroidMediaErrorCode.liveCaptureFailed,
    );
    expect(
      AndroidMediaErrorCode.fromWire('live_capture_cancelled'),
      AndroidMediaErrorCode.liveCaptureCancelled,
    );
    expect(
      AndroidMediaErrorCode.fromWire('media_permission_denied'),
      AndroidMediaErrorCode.mediaPermissionDenied,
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
              return <String, Object?>{
                'contractVersion': AndroidMediaChannel.contractVersion,
                'canImportVideo': supported,
              };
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
        containsAll(const [
          PlatformCapability.canImportPhotos,
          PlatformCapability.canImportVideo,
          PlatformCapability.canUseDeviceMockups,
          PlatformCapability.hasConstrainedMemory,
        ]),
      );
      expect(supported.videoImportService, isA<AndroidVideoImportService>());
      expect(
        supported.deviceMockupCatalogService,
        isA<BuiltInDeviceMockupCatalogService>(),
      );
      expect(supported.deviceMockupCatalogService!.definitions, hasLength(4));

      final unsupported = await createBundle(false);
      expect(
        unsupported.capabilities,
        isNot(contains(PlatformCapability.canImportVideo)),
      );
      expect(
        unsupported.capabilities,
        contains(PlatformCapability.canImportPhotos),
      );
      expect(unsupported.videoImportService, isNull);
    },
  );

  test(
    'does not install native services for an unknown host contract and disposes cleanly',
    () async {
      const channel = MethodChannel('test.invalid-capability-contract');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            return <String, Object?>{
              'contractVersion': AndroidMediaChannel.contractVersion + 1,
              'canImportVideo': true,
            };
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final media = AndroidMediaChannel(channel: channel);
      final bundle = await createAndroidPlatformServices(mediaChannel: media);

      expect(bundle.importService, isNull);
      expect(bundle.videoImportService, isNull);
      expect(bundle.platformEventService, isNull);
      expect(
        bundle.capabilities,
        isNot(contains(PlatformCapability.canImportPhotos)),
      );
      expect(
        bundle.capabilities,
        contains(PlatformCapability.canUseDeviceMockups),
      );
      expect(
        bundle.deviceMockupCatalogService,
        isA<BuiltInDeviceMockupCatalogService>(),
      );

      final done = Completer<void>();
      media.events.listen(null, onDone: done.complete);
      await bundle.dispose();
      await done.future.timeout(const Duration(seconds: 2));
      // Subsequent dispose calls are idempotent.
      await bundle.dispose();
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
    final progress = <VideoImportProgress>[];

    final batch = await service.pickVideo(
      maximumFrames: 999,
      onProgress: progress.add,
    );

    expect(received?.method, 'extractVideoFrames');
    final arguments = received?.arguments as Map<Object?, Object?>;
    expect(arguments['operationId'], isA<String>());
    expect(arguments['reference'], 'content://provider/video/42');
    expect(arguments['displayName'], 'scroll.mp4');
    expect(arguments['maximumFrames'], 120);
    expect(arguments['byteQuota'], defaultVideoImportByteQuota);
    expect(batch?.displayName, 'scroll.mp4');
    expect(batch?.originalReference, root);
    expect(batch?.frames.map((frame) => frame.timestampMs), [0, 999]);
    expect(batch?.frames.every((frame) => frame.asset.isTemporary), isTrue);
    expect(
      batch?.frames.every((frame) => frame.asset.mimeType == 'image/png'),
      isTrue,
    );
    expect(progress, hasLength(1));
    expect(progress.single.extractedFrames, 2);
    expect(progress.single.totalFrames, 2);
    expect(progress.single.stagedBytes, 2048);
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

  test(
    'rejects an over-quota native batch and releases its staged frames',
    () async {
      const root = '/cache/normalized/video-import/over-quota';
      final channel = const MethodChannel('test.video.quota');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return switch (call.method) {
              'extractVideoFrames' => <String, Object?>{
                'displayName': 'scroll.mp4',
                'originalReference': root,
                'durationMs': 1000,
                'frames': [
                  _videoFrame(root, index: 0, timestampMs: 0, byteLength: 2),
                  _videoFrame(root, index: 1, timestampMs: 999, byteLength: 2),
                ],
              },
              'releaseTemporaryAssets' => <String, Object?>{'deletedCount': 2},
              _ => throw StateError('Unexpected call ${call.method}'),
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
        service.pickVideo(byteQuota: 3),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            AndroidMediaErrorCode.videoStagingQuotaExceeded.wireName,
          ),
        ),
      );
      expect(calls.map((call) => call.method), [
        'extractVideoFrames',
        'releaseTemporaryAssets',
      ]);
      expect((calls.last.arguments as Map<Object?, Object?>)['localPaths'], [
        '$root/frame-0.png',
        '$root/frame-1.png',
      ]);
    },
  );

  test(
    'late cancellation releases a native batch instead of returning it',
    () async {
      const root = '/cache/normalized/video-import/late-cancel';
      final channel = const MethodChannel('test.video.late-cancel');
      final extraction = Completer<Object?>();
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) {
            calls.add(call);
            if (call.method == 'extractVideoFrames') return extraction.future;
            if (call.method == 'cancelVideoFrameExtraction') {
              return Future.value(
                _completeExtraction(extraction, _videoBatch(root)),
              );
            }
            if (call.method == 'releaseTemporaryAssets') {
              return Future.value(<String, Object?>{'deletedCount': 2});
            }
            return Future<Object?>.error(
              StateError('Unexpected call ${call.method}'),
            );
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
      final token = VideoImportCancellationToken();
      final result = service.pickVideo(cancellationToken: token);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      token.cancel();

      await expectLater(
        result,
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            AndroidMediaErrorCode.videoImportCancelled.wireName,
          ),
        ),
      );
      expect(calls.map((call) => call.method), [
        'extractVideoFrames',
        'cancelVideoFrameExtraction',
        'releaseTemporaryAssets',
      ]);
      final extractionArguments =
          calls.first.arguments as Map<Object?, Object?>;
      final cancellationArguments = calls[1].arguments as Map<Object?, Object?>;
      expect(
        cancellationArguments['operationId'],
        extractionArguments['operationId'],
      );
    },
  );

  test(
    'sliced export stages locally and preserves SAF receipt order',
    () async {
      final root = await Directory.systemTemp.createTemp('android-slices-');
      addTearDown(() => root.delete(recursive: true));
      final channel = const MethodChannel('test.sliced.export');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return switch (call.method) {
              'selectSlicedExportTree' => <String, Object?>{
                'treeUri': 'content://provider/tree/root',
              },
              'publishSlicedExport' => <String, Object?>{
                'collectionReference': 'content://provider/document/folder',
                'sliceReferences': <String>[
                  'content://provider/document/slice-0',
                  'content://provider/document/slice-1',
                ],
              },
              _ => throw StateError('Unexpected call ${call.method}'),
            };
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final service = AndroidSlicedExportDestinationService(
        AndroidMediaChannel(channel: channel),
        temporaryDirectory: () async => root,
      );

      final destination = await service.selectSlicedExportDirectory(
        suggestedName: 'Conversation',
      );
      final receipt = await service.finalizeSlicedEngineOutput(destination!);

      expect(await Directory(destination).exists(), isFalse);
      expect(receipt.collectionReference, 'content://provider/document/folder');
      expect(receipt.sliceReferences, [
        'content://provider/document/slice-0',
        'content://provider/document/slice-1',
      ]);
      expect(calls.map((call) => call.method), [
        'selectSlicedExportTree',
        'publishSlicedExport',
      ]);
      expect(
        (calls.last.arguments as Map<Object?, Object?>)['sourceDirectory'],
        destination,
      );
    },
  );

  test(
    'original deletion filters references and preserves cancellation',
    () async {
      final channel = const MethodChannel('test.original.deletion');
      MethodCall? received;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            received = call;
            return <String, Object?>{
              'approved': false,
              'action': 'trash',
              'count': 1,
            };
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final service = AndroidDeleteOriginalAssetsService(
        AndroidMediaChannel(channel: channel),
      );

      expect(
        service.canDeleteReference('content://media/external/images/media/42'),
        isTrue,
      );
      expect(
        service.canDeleteReference('content://documents/image/42'),
        isFalse,
      );
      final approved = await service.requestDeletion([
        'content://media/external/images/media/42',
        'content://media/external/images/media/42',
        '/cache/frame.png',
      ]);

      expect(approved, isFalse);
      expect(received?.method, 'requestDeleteOriginals');
      expect(received?.arguments, {
        'originalReferences': ['content://media/external/images/media/42'],
        'permanent': false,
      });
    },
  );

  test(
    'legacy export requests WRITE_EXTERNAL_STORAGE at destination time',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'android-legacy-export-',
      );
      addTearDown(() => root.delete(recursive: true));
      final channel = const MethodChannel('test.legacy.export');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return switch (call.method) {
              'ensureLegacyExportPermission' => <String, Object?>{
                'state': 'granted',
                'sdkInt': 28,
                'requiredPermission':
                    'android.permission.WRITE_EXTERNAL_STORAGE',
              },
              'saveExport' => <String, Object?>{
                'uri': 'content://media/external/images/1',
                'displayName': 'stitch.png',
                'mimeType': 'image/png',
                'relativePath': 'Pictures/Stitcher',
                'byteLength': 42,
              },
              _ => throw StateError('Unexpected call ${call.method}'),
            };
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final service = AndroidExportDestinationService(
        AndroidMediaChannel(channel: channel),
        requiresLegacyExportPermission: true,
        temporaryDirectory: () async => root,
      );

      final destination = await service.selectExportPath(
        suggestedName: 'Conversation',
        extension: 'png',
      );
      final uri = await service.finalizeEngineOutput(destination);

      expect(uri, 'content://media/external/images/1');
      expect(calls.map((call) => call.method), [
        'ensureLegacyExportPermission',
        'saveExport',
      ]);
      expect(
        calls.first.arguments,
        isNull,
        reason: 'the permission request takes no arguments',
      );
    },
  );

  test(
    'legacy export skips the permission request when not required',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'android-modern-export-',
      );
      addTearDown(() => root.delete(recursive: true));
      final channel = const MethodChannel('test.modern.export');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return switch (call.method) {
              'saveExport' => <String, Object?>{
                'uri': 'content://media/external/images/2',
                'displayName': 'stitch.png',
                'mimeType': 'image/png',
                'relativePath': 'Pictures/Stitcher',
                'byteLength': 42,
              },
              _ => throw StateError('Unexpected call ${call.method}'),
            };
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final service = AndroidExportDestinationService(
        AndroidMediaChannel(channel: channel),
        requiresLegacyExportPermission: false,
        temporaryDirectory: () async => root,
      );

      final destination = await service.selectExportPath(
        suggestedName: 'Conversation',
        extension: 'png',
      );
      await service.finalizeEngineOutput(destination);

      expect(calls.map((call) => call.method), ['saveExport']);
    },
  );

  test('legacy export surfaces permission denial as a typed error', () async {
    final root = await Directory.systemTemp.createTemp(
      'android-denied-export-',
    );
    addTearDown(() => root.delete(recursive: true));
    final channel = const MethodChannel('test.denied.export');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          return <String, Object?>{
            'state': 'denied',
            'sdkInt': 28,
            'requiredPermission': 'android.permission.WRITE_EXTERNAL_STORAGE',
          };
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final service = AndroidExportDestinationService(
      AndroidMediaChannel(channel: channel),
      requiresLegacyExportPermission: true,
    );

    await expectLater(
      service.selectExportPath(suggestedName: 'x', extension: 'png'),
      throwsA(
        isA<PlatformServiceException>().having(
          (error) => error.code,
          'code',
          'permission_denied',
        ),
      ),
    );
  });

  test(
    'stageVideoFile extracts frames from a local recording path without picker',
    () async {
      const root = '/cache/normalized/video-import/staged-live';
      final channel = const MethodChannel('test.video.stage-local');
      MethodCall? received;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            received = call;
            return <String, Object?>{
              'displayName': 'live-capture.mp4',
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
      var pickerCalled = false;
      final service = AndroidVideoImportService(
        AndroidMediaChannel(channel: channel),
        pickVideoFile: () async {
          pickerCalled = true;
          return null;
        },
      );

      final batch = await service.stageVideoFile('/cache/live-capture.mp4');
      expect(pickerCalled, isFalse);
      expect(received?.method, 'extractVideoFrames');
      final arguments = received?.arguments as Map<Object?, Object?>;
      expect(arguments['reference'], '/cache/live-capture.mp4');
      expect(arguments['displayName'], 'live-capture.mp4');
      expect(batch.frames, hasLength(2));
    },
  );

  test('stageVideoFile rejects relative paths and invalid bounds', () async {
    final service = AndroidVideoImportService(
      AndroidMediaChannel(channel: const MethodChannel('test.video.invalid')),
    );
    await expectLater(
      service.stageVideoFile('relative/capture.mp4'),
      throwsA(
        isA<PlatformServiceException>().having(
          (e) => e.code,
          'code',
          'invalid_media_reference',
        ),
      ),
    );
    await expectLater(
      service.stageVideoFile('/cache/capture.mp4', maximumFrames: 1),
      throwsA(
        isA<PlatformServiceException>().having(
          (e) => e.code,
          'code',
          'invalid_arguments',
        ),
      ),
    );
    await expectLater(
      service.stageVideoFile('/cache/capture.mp4', byteQuota: 0),
      throwsA(
        isA<PlatformServiceException>().having(
          (e) => e.code,
          'code',
          'invalid_arguments',
        ),
      ),
    );
  });

  test(
    'AndroidLiveCaptureService handles start, stop, cancel, and contract mismatch',
    () async {
      final channel = const MethodChannel('test.live.capture');
      final calls = <MethodCall>[];
      var mode = 'stop_ok';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return switch (call.method) {
              'startScreenCapture' =>
                mode == 'missing_id'
                    ? <String, Object?>{}
                    : <String, Object?>{'captureId': 'cap-1'},
              'stopScreenCapture' =>
                mode == 'bad_path'
                    ? <String, Object?>{'localPath': 'relative.mp4'}
                    : <String, Object?>{
                        'localPath': '/cache/live-captures/cap-1.mp4',
                        'displayName': 'cap-1.mp4',
                        'mimeType': 'video/mp4',
                      },
              'cancelScreenCapture' => null,
              _ => null,
            };
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final service = AndroidLiveCaptureService(
        AndroidMediaChannel(channel: channel),
      );
      expect(service.isAvailable, isTrue);
      expect(service.backend, LiveCaptureBackend.androidMediaProjection);

      final handle = await service.start();
      expect(handle.id, 'cap-1');
      expect(handle.backend, LiveCaptureBackend.androidMediaProjection);
      final media = await handle.stop();
      expect(media.localPath, '/cache/live-captures/cap-1.mp4');
      expect(media.mimeType, 'video/mp4');

      final cancelHandle = await service.start();
      await cancelHandle.cancel();
      // Repeated cancel is idempotent and does not call native cancel twice.
      await cancelHandle.cancel();
      expect(
        calls.where((call) => call.method == 'cancelScreenCapture'),
        hasLength(1),
      );
      final stopCallsBefore = calls
          .where((call) => call.method == 'stopScreenCapture')
          .length;
      await expectLater(
        cancelHandle.stop(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_cancelled',
          ),
        ),
      );
      expect(
        calls.where((call) => call.method == 'stopScreenCapture'),
        hasLength(stopCallsBefore),
      );

      mode = 'bad_path';
      final badHandle = await service.start();
      await expectLater(
        badHandle.stop(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_contract_mismatch',
          ),
        ),
      );

      mode = 'missing_id';
      await expectLater(
        service.start(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_contract_mismatch',
          ),
        ),
      );
    },
  );

  test(
    'Android share, temporary asset, and shared queue services forward calls',
    () async {
      final channel = const MethodChannel('test.android.helpers');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return switch (call.method) {
              'releaseTemporaryAssets' => <String, Object?>{'deletedCount': 2},
              'acknowledgeSharedImages' => <String, Object?>{
                'acknowledgedCount': 1,
              },
              _ => null,
            };
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final media = AndroidMediaChannel(channel: channel);
      await AndroidShareService(media).shareFile('/cache/out.png', text: 'hi');
      expect(
        await AndroidTemporaryAssetService(
          media,
        ).releaseTemporaryAssets(const []),
        0,
      );
      expect(
        await AndroidTemporaryAssetService(
          media,
        ).releaseTemporaryAssets(const ['/cache/a.png', '/cache/b.png']),
        2,
      );
      expect(
        await AndroidSharedImageQueueService(
          media,
        ).acknowledgeSharedImages(const []),
        0,
      );
      expect(
        await AndroidSharedImageQueueService(
          media,
        ).acknowledgeSharedImages(const ['/cache/s.png']),
        1,
      );
      expect(calls.map((c) => c.method), [
        'shareFiles',
        'releaseTemporaryAssets',
        'acknowledgeSharedImages',
      ]);
    },
  );
}

Map<String, Object?> _videoFrame(
  String root, {
  required int index,
  required int timestampMs,
  int byteLength = 1024,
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
      'byteLength': byteLength,
      'mimeType': 'image/png',
      'sourcePlatform': 'android',
      'isTemporary': true,
    },
  };
}

Map<String, Object?> _videoBatch(String root) => {
  'displayName': 'scroll.mp4',
  'originalReference': root,
  'durationMs': 1000,
  'frames': [
    _videoFrame(root, index: 0, timestampMs: 0),
    _videoFrame(root, index: 1, timestampMs: 999),
  ],
};

Map<String, Object?> _completeExtraction(
  Completer<Object?> extraction,
  Map<String, Object?> batch,
) {
  if (!extraction.isCompleted) extraction.complete(batch);
  return {'accepted': false};
}
