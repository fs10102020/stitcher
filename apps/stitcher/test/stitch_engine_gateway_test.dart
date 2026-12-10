import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show LazyDatabase, QueryExecutor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/operation_consumer.dart';
import 'package:stitcher/application/persistence/app_index_repository.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/bridge/generated/api.dart' as api;
import 'package:stitcher/bridge/generated/operation.dart' as operation;
import 'package:stitcher/bridge/stitch_engine_gateway.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test(
    'project path resolution never falls back to a cached indexed path',
    () async {
      final storage = _FailingProjectStorage();
      final gateway = FrbStitchEngineGateway(storage);

      await expectLater(
        gateway.resolveProjectPathForTesting('project-id'),
        throwsA(
          isA<StitchEngineException>()
              .having((error) => error.code, 'code', 'project_not_found')
              .having((error) => error.recoverable, 'recoverable', isTrue),
        ),
      );
      expect(storage.resolveCalls, 1);
    },
  );

  test(
    'managed project path resolution rejects missing and escaped directories',
    () async {
      final missingGateway = FrbStitchEngineGateway(
        const _StaticProjectStorage(
          resolvedPath: '/managed/projects/p-1',
          managedDirectories: [],
        ),
      );
      await expectLater(
        missingGateway.resolveManagedProjectPathForTesting('p-1'),
        throwsA(
          isA<StitchEngineException>().having(
            (e) => e.code,
            'code',
            'project_not_found',
          ),
        ),
      );

      final escapedGateway = FrbStitchEngineGateway(
        _StaticProjectStorage(
          resolvedPath: '/outside/p-1',
          managedDirectories: [
            ManagedProjectDirectory(
              projectId: 'p-1',
              path: '/managed/projects/p-1',
              lastModifiedAtUtc: DateTime.utc(2026, 1, 1),
              hasPrimaryDocument: true,
              hasRecoveryDocument: false,
            ),
          ],
        ),
      );
      await expectLater(
        escapedGateway.resolveManagedProjectPathForTesting('p-1'),
        throwsA(
          isA<StitchEngineException>().having(
            (e) => e.code,
            'code',
            'project_path_escape',
          ),
        ),
      );

      final validGateway = FrbStitchEngineGateway(
        _StaticProjectStorage(
          resolvedPath: '/managed/projects/p-1',
          managedDirectories: [
            ManagedProjectDirectory(
              projectId: 'p-1',
              path: '/managed/projects/p-1',
              lastModifiedAtUtc: DateTime.utc(2026, 1, 1),
              hasPrimaryDocument: true,
              hasRecoveryDocument: false,
            ),
          ],
        ),
      );
      expect(
        await validGateway.resolveManagedProjectPathForTesting('p-1'),
        '/managed/projects/p-1',
      );
    },
  );

  group('validateGroupingResultForTesting', () {
    const assets = [
      ProjectSourceDraft(
        id: 's1',
        displayName: '1.png',
        localPath: '/tmp/1.png',
        sourcePlatform: 'linux',
      ),
      ProjectSourceDraft(
        id: 's2',
        displayName: '2.png',
        localPath: '/tmp/2.png',
        sourcePlatform: 'linux',
      ),
      ProjectSourceDraft(
        id: 's3',
        displayName: '3.png',
        localPath: '/tmp/3.png',
        sourcePlatform: 'linux',
      ),
    ];

    GroupingPairEvidence evidence(String above, String below) =>
        GroupingPairEvidence(
          aboveSourceId: above,
          belowSourceId: below,
          timeScore: 0.9,
          dimensionScore: 1.0,
          screenshotPrior: 0.8,
          colorSimilarity: 0.85,
          edgeOverlapScore: 0.7,
          visualScore: 0.8,
          combinedScore: 0.85,
          decision: GroupingPairDecision.selected,
        );

    test('accepts complete partition with valid pair evidence', () {
      final result = ScreenshotGroupingResult(
        groups: const [
          ScreenshotGroup(sourceIds: ['s1', 's2'], confidence: 0.92),
        ],
        ungroupedSourceIds: const ['s3'],
        pairEvidence: [evidence('s1', 's2')],
        rejectedAlternatives: [evidence('s2', 's3')],
      );

      expect(
        () => validateGroupingResultForTesting(result, assets),
        returnsNormally,
      );
    });

    test('rejects duplicate input IDs', () {
      const duplicateInputs = [
        ProjectSourceDraft(
          id: 'dup',
          displayName: 'a.png',
          localPath: '/tmp/a.png',
          sourcePlatform: 'linux',
        ),
        ProjectSourceDraft(
          id: 'dup',
          displayName: 'b.png',
          localPath: '/tmp/b.png',
          sourcePlatform: 'linux',
        ),
      ];
      expect(
        () => validateGroupingResultForTesting(
          const ScreenshotGroupingResult(
            groups: [],
            ungroupedSourceIds: ['dup'],
          ),
          duplicateInputs,
        ),
        throwsFormatException,
      );
    });

    test('rejects singleton groups, unknown, repeated, and omitted IDs', () {
      // Singleton group (< 2 sources).
      expect(
        () => validateGroupingResultForTesting(
          const ScreenshotGroupingResult(
            groups: [
              ScreenshotGroup(sourceIds: ['s1'], confidence: 0.8),
            ],
            ungroupedSourceIds: ['s2', 's3'],
          ),
          assets,
        ),
        throwsFormatException,
      );

      // Unknown source ID in group.
      expect(
        () => validateGroupingResultForTesting(
          const ScreenshotGroupingResult(
            groups: [
              ScreenshotGroup(sourceIds: ['s1', 'unknown'], confidence: 0.8),
            ],
            ungroupedSourceIds: ['s2', 's3'],
          ),
          assets,
        ),
        throwsFormatException,
      );

      // Repeated source ID across group and ungrouped.
      expect(
        () => validateGroupingResultForTesting(
          const ScreenshotGroupingResult(
            groups: [
              ScreenshotGroup(sourceIds: ['s1', 's2'], confidence: 0.8),
            ],
            ungroupedSourceIds: ['s2', 's3'],
          ),
          assets,
        ),
        throwsFormatException,
      );

      // Unknown source ID in ungrouped list.
      expect(
        () => validateGroupingResultForTesting(
          const ScreenshotGroupingResult(
            groups: [
              ScreenshotGroup(sourceIds: ['s1', 's2'], confidence: 0.8),
            ],
            ungroupedSourceIds: ['s3', 'ghost'],
          ),
          assets,
        ),
        throwsFormatException,
      );

      // Omitted input source ID.
      expect(
        () => validateGroupingResultForTesting(
          const ScreenshotGroupingResult(
            groups: [
              ScreenshotGroup(sourceIds: ['s1', 's2'], confidence: 0.8),
            ],
            ungroupedSourceIds: [],
          ),
          assets,
        ),
        throwsFormatException,
      );
    });

    test(
      'rejects pair evidence or rejected alternatives referencing unknown IDs',
      () {
        expect(
          () => validateGroupingResultForTesting(
            ScreenshotGroupingResult(
              groups: const [
                ScreenshotGroup(sourceIds: ['s1', 's2'], confidence: 0.9),
              ],
              ungroupedSourceIds: const ['s3'],
              pairEvidence: [evidence('s1', 'ghost')],
            ),
            assets,
          ),
          throwsFormatException,
        );

        expect(
          () => validateGroupingResultForTesting(
            ScreenshotGroupingResult(
              groups: const [
                ScreenshotGroup(sourceIds: ['s1', 's2'], confidence: 0.9),
              ],
              ungroupedSourceIds: const ['s3'],
              rejectedAlternatives: [evidence('ghost', 's3')],
            ),
            assets,
          ),
          throwsFormatException,
        );
      },
    );
  });

  group('mapDescriptorForTesting and domain serialization', () {
    api.ProjectDescriptor buildBridgeDescriptor({
      api.BridgeExportSettingsDescriptor? exportSettings,
      String annotationsJson = '[]',
      api.BridgeJoinStatus joinStatus = api.BridgeJoinStatus.reviewRecommended,
      bool manualOverride = true,
      String seamOrigin = 'manual_offset',
    }) {
      return api.ProjectDescriptor(
        projectId: 'proj-42',
        projectPath: '/managed/projects/proj-42',
        sourceCount: BigInt.from(2),
        stitchCount: BigInt.from(1),
        annotationCount: BigInt.from(1),
        documentWidth: 1080,
        documentHeight: 3200,
        canvasWidth: 1000,
        canvasHeight: 3000,
        schemaVersion: '3',
        engineVersion: '0.1.0',
        compositionMode: api.BridgeCompositionMode.smartVertical,
        floatingControlMode: api.BridgeFloatingControlMode.manual,
        crop: const api.BridgeCropRect(
          x: 40,
          y: 100,
          width: 1000,
          height: 3000,
        ),
        sources: const [
          api.SourceDescriptor(
            sourceId: 'src-1',
            thumbnailPath: '/managed/projects/proj-42/thumbnails/src-1.png',
            width: 1080,
            height: 1920,
            originalReference: 'content://media/external/images/media/1',
            sourcePlatform: 'android',
          ),
          api.SourceDescriptor(
            sourceId: 'src-2',
            thumbnailPath: '/managed/projects/proj-42/thumbnails/src-2.png',
            width: 1080,
            height: 1920,
            originalReference: null,
            sourcePlatform: 'android',
          ),
        ],
        joins: [
          api.JoinDescriptor(
            joinId: 'join-1',
            aboveSourceId: 'src-1',
            belowSourceId: 'src-2',
            status: joinStatus,
            enabled: true,
            manualOverride: manualOverride,
            confidence: 0.78,
            offsetX: 2,
            offsetY: 1280,
            manualOffsetX: 4,
            manualOffsetY: 1290,
            floatingMasks: const [
              api.BridgeMaskRegion(
                x: 10,
                y: 20,
                width: 100,
                height: 50,
                maskType: api.BridgeMaskType.floatingControl,
              ),
              api.BridgeMaskRegion(
                x: 30,
                y: 40,
                width: 60,
                height: 40,
                maskType: api.BridgeMaskType.ignore,
              ),
              api.BridgeMaskRegion(
                x: 50,
                y: 60,
                width: 80,
                height: 30,
                maskType: api.BridgeMaskType.keep,
              ),
            ],
            seamOrigin: seamOrigin,
          ),
        ],
        annotationsJson: annotationsJson,
        exportSettings: exportSettings,
      );
    }

    test(
      'maps ExportFormat.webp, JoinDescriptor.manualOverride, seamOrigin, masks, and all saved export fields',
      () {
        final mapped = mapDescriptorForTesting(
          buildBridgeDescriptor(
            exportSettings: const api.BridgeExportSettingsDescriptor(
              format: api.BridgeExportFormat.webp,
              quality: 84,
              includeBorders: true,
              maxDimension: 2048,
              sliceHeight: 4000,
              flattenAnnotations: false,
            ),
            annotationsJson: '[{"id":"a1","type":"blur"}]',
          ),
        );

        expect(mapped.projectId, 'proj-42');
        expect(mapped.sourceCount, 2);
        expect(mapped.stitchCount, 1);
        expect(mapped.annotationCount, 1);
        expect(mapped.documentWidth, 1080);
        expect(mapped.documentHeight, 3200);
        expect(mapped.canvasWidth, 1000);
        expect(mapped.canvasHeight, 3000);
        expect(mapped.compositionMode, CompositionMode.smartVertical);
        expect(mapped.floatingControlMode, FloatingControlMode.manual);
        expect(mapped.crop?.x, 40);
        expect(mapped.crop?.y, 100);
        expect(mapped.crop?.width, 1000);
        expect(mapped.crop?.height, 3000);
        expect(mapped.sources, hasLength(2));
        expect(
          mapped.sources.first.originalReference,
          'content://media/external/images/media/1',
        );

        final join = mapped.joins.single;
        expect(join.joinId, 'join-1');
        expect(join.status, JoinStatus.reviewRecommended);
        expect(join.isRejected, isFalse);
        expect(join.enabled, isTrue);
        expect(join.manualOverride, isTrue);
        expect(join.seamOrigin, 'manual_offset');
        expect(join.manualOffsetX, 4);
        expect(join.manualOffsetY, 1290);
        expect(join.floatingMasks.map((m) => m.maskType), const [
          MaskType.floatingControl,
          MaskType.ignore,
          MaskType.keep,
        ]);

        expect(mapped.savedExportFormat, ExportFormat.webp);
        expect(mapped.savedExportQuality, 84);
        expect(mapped.savedIncludeBorders, isTrue);
        expect(mapped.savedMaxDimension, 2048);
        expect(mapped.savedSliceHeight, 4000);
        expect(mapped.savedFlattenAnnotations, isFalse);
        expect(mapped.annotations, hasLength(1));

        // copyWith preserves manualOverride, seamOrigin, and saved export settings.
        final copiedJoin = join.copyWith(enabled: false);
        expect(copiedJoin.manualOverride, isTrue);
        expect(copiedJoin.seamOrigin, 'manual_offset');
        expect(copiedJoin.enabled, isFalse);

        final copiedProject = mapped.copyWith(
          clearCrop: true,
          clearSavedMaxDimension: true,
        );
        expect(copiedProject.crop, isNull);
        expect(copiedProject.savedMaxDimension, isNull);
        expect(copiedProject.savedExportFormat, ExportFormat.webp);
        expect(copiedProject.savedExportQuality, 84);
        expect(copiedProject.savedSliceHeight, 4000);
        expect(copiedProject.savedFlattenAnnotations, isFalse);
      },
    );

    test(
      'defaults missing exportSettings to PNG and defaultJpegQuality (92) and maps all export/join enums',
      () {
        final defaulted = mapDescriptorForTesting(
          buildBridgeDescriptor(
            exportSettings: null,
            joinStatus: api.BridgeJoinStatus.rejectedAmbiguous,
            manualOverride: false,
            seamOrigin: 'auto',
          ),
        );
        expect(defaulted.savedExportFormat, ExportFormat.png);
        expect(defaulted.savedExportQuality, defaultJpegQuality);
        expect(defaultJpegQuality, 92);
        expect(defaulted.savedIncludeBorders, isFalse);
        expect(defaulted.savedMaxDimension, isNull);
        expect(defaulted.savedSliceHeight, isNull);
        expect(defaulted.savedFlattenAnnotations, isTrue);
        expect(defaulted.joins.single.isRejected, isTrue);
        expect(defaulted.joins.single.manualOverride, isFalse);

        for (final pair in const [
          (api.BridgeExportFormat.png, ExportFormat.png),
          (api.BridgeExportFormat.jpeg, ExportFormat.jpeg),
          (api.BridgeExportFormat.webp, ExportFormat.webp),
          (api.BridgeExportFormat.pdf, ExportFormat.pdf),
          (api.BridgeExportFormat.slicedPng, ExportFormat.slicedPng),
        ]) {
          final mapped = mapDescriptorForTesting(
            buildBridgeDescriptor(
              exportSettings: api.BridgeExportSettingsDescriptor(
                format: pair.$1,
                quality: null,
                includeBorders: false,
                maxDimension: null,
                sliceHeight: null,
                flattenAnnotations: true,
              ),
            ),
          );
          expect(mapped.savedExportFormat, pair.$2);
          expect(mapped.savedExportQuality, 92);
        }

        // ExportFormat, AppThemePreference, and MockupExportReceipt JSON helpers.
        for (final format in ExportFormat.values) {
          expect(ExportFormat.fromJson(format.toJson()), format);
        }
        expect(ExportFormat.tryFromJson('unknown'), isNull);
        expect(() => ExportFormat.fromJson('unknown'), throwsFormatException);

        for (final pref in AppThemePreference.values) {
          expect(AppThemePreference.fromJson(pref.toJson()), pref);
        }
        expect(
          AppThemePreference.fromJson('invalid'),
          AppThemePreference.system,
        );

        final receipt = MockupExportReceipt.fromJson(const {
          'outputPath': '/tmp/mockup.png',
          'width': 800,
          'height': 1600,
          'mockupId': 'phone-portrait',
        });
        expect(receipt.mockupId, 'phone-portrait');
        expect(
          () => MockupExportReceipt.fromJson(const {
            'outputPath': '/tmp/mockup.png',
            'width': 0,
            'height': 1600,
            'mockupId': 'phone-portrait',
          }),
          throwsFormatException,
        );
      },
    );
  });

  group('decodeAnnotationsForTesting', () {
    test(
      'decodes all 13 annotation types including generativeRemoval and blur/pixelate style fields',
      () {
        final payload = <Map<String, Object?>>[
          {
            'id': 'a-text',
            'type': 'text',
            'text': 'Hello',
            'geometry': {'x': 10.0, 'y': 20.0, 'width': 120.0, 'height': 32.0},
            'style': {'color': '#FFFFFFFF', 'opacity': 1.0, 'fontSize': 18.0},
          },
          {'id': 'a-line', 'type': 'line'},
          {'id': 'a-arrow', 'type': 'arrow'},
          {'id': 'a-rect', 'type': 'rectangle'},
          {'id': 'a-ellipse', 'type': 'ellipse'},
          {'id': 'a-freehand', 'type': 'freehand'},
          {'id': 'a-highlight', 'type': 'highlight'},
          {
            'id': 'a-blur',
            'type': 'blur',
            'style': {'blurRadius': 14.5, 'opacity': 0.9},
          },
          {
            'id': 'a-pixelate',
            'type': 'pixelate',
            'style': {'pixelateBlockSize': 16.0, 'opacity': 1.0},
          },
          {'id': 'a-redaction', 'type': 'solidRedaction'},
          {
            'id': 'a-overlay',
            'type': 'imageOverlay',
            'assetPath': 'annotations/logo.png',
          },
          {'id': 'a-watermark', 'type': 'watermark', 'text': 'DRAFT'},
          {
            'id': 'a-gen',
            'type': 'generativeRemoval',
            'geometry': {'x': 40.0, 'y': 80.0, 'width': 120.0, 'height': 60.0},
          },
        ];

        final decoded = decodeAnnotationsForTesting(jsonEncode(payload));
        expect(decoded, hasLength(13));
        expect(decoded.map((item) => item['type']).toList(), const [
          'text',
          'line',
          'arrow',
          'rectangle',
          'ellipse',
          'freehand',
          'highlight',
          'blur',
          'pixelate',
          'solidRedaction',
          'imageOverlay',
          'watermark',
          'generativeRemoval',
        ]);
        final blurStyle = decoded[7]['style'] as Map<String, dynamic>;
        expect(blurStyle['blurRadius'], 14.5);
        final pixelateStyle = decoded[8]['style'] as Map<String, dynamic>;
        expect(pixelateStyle['pixelateBlockSize'], 16.0);
        expect(decoded[12]['type'], 'generativeRemoval');
        expect(decodeAnnotationsForTesting('[]'), isEmpty);
      },
    );

    test(
      'rejects malformed, non-array, and non-object annotation JSON with typed non-recoverable annotations_decode_failed',
      () {
        for (final invalidJson in const [
          '',
          '{malformed',
          '{}',
          'null',
          '42',
          '"not-an-array"',
          '[123]',
          '["string-entry"]',
          '[null]',
        ]) {
          expect(
            () => decodeAnnotationsForTesting(invalidJson),
            throwsA(
              isA<StitchEngineException>()
                  .having((e) => e.code, 'code', 'annotations_decode_failed')
                  .having((e) => e.recoverable, 'recoverable', isFalse),
            ),
            reason:
                'payload $invalidJson must fail with annotations_decode_failed',
          );
        }
      },
    );
  });

  group('FrbStitchEngineGateway pre-bridge input validation', () {
    late FrbStitchEngineGateway gateway;

    setUp(() {
      gateway = FrbStitchEngineGateway(_FailingProjectStorage());
    });

    test(
      'addProjectSources and reorderProjectSources reject empty lists',
      () async {
        await expectLater(
          gateway.addProjectSources('proj-1', const []),
          throwsA(
            isA<StitchEngineException>()
                .having((e) => e.code, 'code', 'sources_empty')
                .having((e) => e.recoverable, 'recoverable', isTrue),
          ),
        );
        await expectLater(
          gateway.reorderProjectSources('proj-1', const []),
          throwsA(
            isA<StitchEngineException>()
                .having((e) => e.code, 'code', 'invalid_source_order')
                .having((e) => e.recoverable, 'recoverable', isTrue),
          ),
        );
      },
    );

    test(
      'preview and mockup preview methods reject non-positive maxDimension',
      () async {
        await expectLater(
          gateway.requestPreviewPath('proj-1', maxDimension: 0),
          throwsA(
            isA<StitchEngineException>().having(
              (e) => e.code,
              'code',
              'invalid_preview_dimension',
            ),
          ),
        );
        await expectLater(
          gateway.requestDiscoveryThumbnail('/tmp/a.png', maxDimension: -1),
          throwsA(
            isA<StitchEngineException>().having(
              (e) => e.code,
              'code',
              'discovery_thumbnail_invalid_dimension',
            ),
          ),
        );
        await expectLater(
          gateway.requestMockupPreview(
            'proj-1',
            presetId: 'phone-portrait',
            maxDimension: 0,
          ),
          throwsA(
            isA<StitchEngineException>().having(
              (e) => e.code,
              'code',
              'invalid_preview_dimension',
            ),
          ),
        );
      },
    );

    test(
      'selectVideoKeyframes rejects empty, singleton, blank, negative, non-increasing, and duplicate frames',
      () async {
        final invalidInputs = <String, List<VideoFrameDraft>>{
          'empty': const [],
          'single': const [
            VideoFrameDraft(id: 'f1', localPath: '/tmp/1.png', timestampMs: 0),
          ],
          'blank-id': const [
            VideoFrameDraft(id: '  ', localPath: '/tmp/1.png', timestampMs: 0),
            VideoFrameDraft(
              id: 'f2',
              localPath: '/tmp/2.png',
              timestampMs: 100,
            ),
          ],
          'blank-path': const [
            VideoFrameDraft(id: 'f1', localPath: '/tmp/1.png', timestampMs: 0),
            VideoFrameDraft(id: 'f2', localPath: '   ', timestampMs: 100),
          ],
          'negative-ts': const [
            VideoFrameDraft(id: 'f1', localPath: '/tmp/1.png', timestampMs: -1),
            VideoFrameDraft(
              id: 'f2',
              localPath: '/tmp/2.png',
              timestampMs: 100,
            ),
          ],
          'equal-ts': const [
            VideoFrameDraft(
              id: 'f1',
              localPath: '/tmp/1.png',
              timestampMs: 100,
            ),
            VideoFrameDraft(
              id: 'f2',
              localPath: '/tmp/2.png',
              timestampMs: 100,
            ),
          ],
          'decreasing-ts': const [
            VideoFrameDraft(
              id: 'f1',
              localPath: '/tmp/1.png',
              timestampMs: 200,
            ),
            VideoFrameDraft(
              id: 'f2',
              localPath: '/tmp/2.png',
              timestampMs: 100,
            ),
          ],
          'duplicate-id': const [
            VideoFrameDraft(id: 'f1', localPath: '/tmp/1.png', timestampMs: 0),
            VideoFrameDraft(
              id: 'f1',
              localPath: '/tmp/2.png',
              timestampMs: 100,
            ),
          ],
        };

        for (final entry in invalidInputs.entries) {
          final updates = await gateway
              .selectVideoKeyframes(entry.value)
              .toList();
          expect(updates, hasLength(1), reason: entry.key);
          expect(
            updates.single.status.phase,
            OperationPhase.failed,
            reason: entry.key,
          );
          expect(
            updates.single.status.failureCode,
            'invalid_video_frames',
            reason: entry.key,
          );
          expect(updates.single.status.recoverable, isTrue, reason: entry.key);
          expect(updates.single.result, isNull, reason: entry.key);
        }
      },
    );
  });

  group('bridge polling, progress mapping, and OperationConsumer contracts', () {
    test(
      'mapProgressForTesting maps all states, clamps progress, and preserves error details',
      () {
        final failed = mapProgressForTesting(
          operation.BridgeProgressEvent(
            operationId: 'op-1',
            state: operation.BridgeOperationState.failed,
            progress: 1.5,
            message: 'Export failed',
            error: const operation.BridgeError(
              code: 'jpeg_dimension_limit',
              message: 'Too tall',
              details: 'height=70000',
              recoverable: false,
            ),
            createdAtUtc: DateTime.utc(2026, 1, 1),
          ),
        );
        expect(failed.operationId, 'op-1');
        expect(failed.phase, OperationPhase.failed);
        expect(failed.progress, 1.0);
        expect(failed.failureCode, 'jpeg_dimension_limit');
        expect(failed.recoverable, isFalse);
        expect(failed.failureDetails, 'height=70000');

        final pending = mapProgressForTesting(
          operation.BridgeProgressEvent(
            operationId: 'op-2',
            state: operation.BridgeOperationState.pending,
            progress: -0.5,
            message: 'Queued',
            createdAtUtc: DateTime.utc(2026, 1, 1),
          ),
        );
        expect(pending.phase, OperationPhase.queued);
        expect(pending.progress, 0.0);
        expect(pending.recoverable, isTrue);
      },
    );

    test(
      'pollBridgeOperation aborts sleep immediately on cancel and deduplicates cleanup',
      () async {
        var cancelCalls = 0;
        var forgetCalls = 0;
        final stream = pollBridgeOperation(
          operationId: 'op-sleep',
          queuedMessage: 'Queued',
          poll: () async => const [],
          cancel: (_) async => cancelCalls += 1,
          forget: (_) async => forgetCalls += 1,
          pollInterval: const Duration(seconds: 30),
        );

        final statuses = <OperationStatus>[];
        final sub = stream.listen(statuses.add);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(statuses.single.phase, OperationPhase.queued);

        final stopwatch = Stopwatch()..start();
        await sub.cancel();
        stopwatch.stop();

        expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
        expect(cancelCalls, 1);
        expect(forgetCalls, 1);
      },
    );

    test(
      'OperationConsumer pre-ID cancel respects cancelOperationIdTimeout and deduplicates concurrent cancel',
      () async {
        final controller = StreamController<OperationStatus>();
        addTearDown(controller.close);
        var cancelCalls = 0;
        final consumer = OperationConsumer<OperationStatus>(
          stream: controller.stream,
          cancelOperation: (_) async => cancelCalls += 1,
          statusOf: (s) => s,
          onValue: (_) {},
          onStatus: (_) {},
          incompleteCode: 'incomplete',
          incompleteMessage: 'Ended unexpectedly.',
          cancelOperationIdTimeout: const Duration(milliseconds: 40),
        );

        // Attach error handler before triggering cancellation.
        final expectation = expectLater(
          consumer.future,
          throwsA(
            isA<StitchEngineException>().having(
              (e) => e.code,
              'code',
              'operation_cancelled',
            ),
          ),
        );
        await Future.wait([consumer.cancel(), consumer.cancel()]);
        await expectation;
        expect(cancelCalls, 0);
      },
    );

    test(
      'OperationConsumer commitWins: true lets Rust succeeded beat late cancellation',
      () async {
        final controller = StreamController<OperationStatus>();
        addTearDown(controller.close);
        final cancelledIds = <String>[];
        final seenPhases = <OperationPhase>[];
        final consumer = OperationConsumer<OperationStatus>(
          stream: controller.stream,
          cancelOperation: (id) async {
            cancelledIds.add(id);
            // Simulate Rust committing durable output just before cancel arrives.
            controller.add(
              OperationStatus(
                operationId: id,
                phase: OperationPhase.succeeded,
                progress: 1.0,
                message: 'Export saved',
              ),
            );
          },
          statusOf: (s) => s,
          onValue: (_) {},
          onStatus: (status) => seenPhases.add(status.phase),
          incompleteCode: 'export_incomplete',
          incompleteMessage: 'Export ended.',
          commitWins: true,
        );

        controller.add(
          const OperationStatus(
            operationId: 'export-1',
            phase: OperationPhase.running,
            progress: 0.9,
          ),
        );
        await Future<void>.delayed(Duration.zero);

        await consumer.cancel();
        await consumer.future;
        expect(cancelledIds, const ['export-1']);
        expect(seenPhases, contains(OperationPhase.succeeded));
      },
    );

    test(
      'OperationConsumer commitWins: true propagates cancelled when Rust honors cancel',
      () async {
        final controller = StreamController<OperationStatus>();
        addTearDown(controller.close);
        final consumer = OperationConsumer<OperationStatus>(
          stream: controller.stream,
          cancelOperation: (id) async {
            controller.add(
              OperationStatus(
                operationId: id,
                phase: OperationPhase.cancelled,
                message: 'Export cancelled by engine.',
              ),
            );
          },
          statusOf: (s) => s,
          onValue: (_) {},
          onStatus: (_) {},
          incompleteCode: 'export_incomplete',
          incompleteMessage: 'Export ended.',
          commitWins: true,
        );

        controller.add(
          const OperationStatus(
            operationId: 'export-2',
            phase: OperationPhase.running,
            progress: 0.4,
          ),
        );
        await Future<void>.delayed(Duration.zero);

        final expectation = expectLater(
          consumer.future,
          throwsA(
            isA<StitchEngineException>().having(
              (e) => e.code,
              'code',
              'operation_cancelled',
            ),
          ),
        );
        await consumer.cancel();
        await expectation;
      },
    );

    test(
      'OperationConsumer preserves OperationStatus.recoverable and failureDetails',
      () async {
        final controller = StreamController<OperationStatus>();
        addTearDown(controller.close);
        final consumer = OperationConsumer<OperationStatus>(
          stream: controller.stream,
          cancelOperation: (_) async {},
          statusOf: (s) => s,
          onValue: (_) {},
          onStatus: (_) {},
          incompleteCode: 'analysis_incomplete',
          incompleteMessage: 'Analysis ended.',
        );

        controller.add(
          const OperationStatus(
            operationId: 'op-fail',
            phase: OperationPhase.failed,
            message: 'JPEG height cap exceeded',
            failureCode: 'jpeg_dimension_limit',
            recoverable: false,
            failureDetails: 'height=70000,max=65535',
          ),
        );

        await expectLater(
          consumer.future,
          throwsA(
            isA<StitchEngineException>()
                .having((e) => e.code, 'code', 'jpeg_dimension_limit')
                .having((e) => e.recoverable, 'recoverable', isFalse)
                .having((e) => e.details, 'details', 'height=70000,max=65535'),
          ),
        );
      },
    );
  });

  test(
    'AppIndexRepository clears failed _readiness so ensureReady() retry succeeds without quarantine',
    () async {
      final storage = _TransientFailIndexStorage();
      final repository = AppIndexRepository.fromStorage(storage);
      addTearDown(repository.close);

      await expectLater(repository.ensureReady(), throwsA(isA<StateError>()));
      expect(storage.openCalls, 1);

      // Because _readiness was cleared on failure, a direct retry reopens cleanly.
      await repository.ensureReady();
      expect(storage.openCalls, 2);

      await repository.writeSetting('themeMode', 'dark');
      expect(await repository.readSetting('themeMode'), 'dark');

      await repository.close();
      await expectLater(repository.ensureReady(), throwsA(isA<StateError>()));
    },
  );

  test(
    'UnavailableStitchEngineGateway returns async errors uniformly without synchronous throws',
    () async {
      const gateway = UnavailableStitchEngineGateway();
      expect(gateway.availability, EngineAvailability.unavailable);

      for (final call in <Future<Object?> Function()>[
        () => gateway.requestPreviewPath('p1'),
        () => gateway.loadProject('p1'),
        () => gateway.requestMockupPreview('p1', presetId: 'phone-portrait'),
        () => gateway.setCompositionMode('p1', CompositionMode.vertical),
        () => gateway.setFloatingControlMode('p1', FloatingControlMode.manual),
        () => gateway.updateSeam(
          'p1',
          's1',
          const SeamAdjustment(offsetX: 0, offsetY: 0, enabled: true),
        ),
      ]) {
        await expectLater(call(), throwsA(isA<EngineUnavailableException>()));
      }

      await expectLater(
        gateway
            .exportProjectMockup(
              'p1',
              mockupId: 'phone-portrait',
              outputPath: '/tmp/out.png',
            )
            .toList(),
        throwsA(isA<EngineUnavailableException>()),
      );
    },
  );
}

class _FailingProjectStorage implements ProjectStorageService {
  int resolveCalls = 0;

  @override
  Future<String> allocateProjectDirectory() async => '/managed/new';

  @override
  Future<List<ManagedProjectDirectory>> listManagedProjectDirectories() async =>
      const [];

  @override
  Future<String> projectDirectoryForId(String projectId) async {
    resolveCalls += 1;
    throw const PlatformServiceException(
      code: 'project_not_found',
      message: 'Managed project directory was not found.',
    );
  }
}

class _StaticProjectStorage implements ProjectStorageService {
  final String resolvedPath;
  final List<ManagedProjectDirectory> managedDirectories;

  const _StaticProjectStorage({
    required this.resolvedPath,
    required this.managedDirectories,
  });

  @override
  Future<String> allocateProjectDirectory() async => resolvedPath;

  @override
  Future<List<ManagedProjectDirectory>> listManagedProjectDirectories() async =>
      managedDirectories;

  @override
  Future<String> projectDirectoryForId(String projectId) async => resolvedPath;
}

class _TransientFailIndexStorage implements ApplicationIndexStorageService {
  int openCalls = 0;

  @override
  QueryExecutor openApplicationIndex() {
    openCalls += 1;
    if (openCalls == 1) {
      return LazyDatabase(() async {
        await Future<void>.delayed(Duration.zero);
        throw StateError('transient open failure');
      });
    }
    return NativeDatabase.memory();
  }

  @override
  Future<ApplicationIndexQuarantine> quarantineApplicationIndex() async {
    return ApplicationIndexQuarantine(
      createdAtUtc: DateTime.utc(2026, 1, 1),
      quarantinedPaths: const [],
    );
  }
}
