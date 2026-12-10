import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/export/export_screen.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  testWidgets(
    'JPEG dimension preflight offers explicit recommendations when slicing is supported',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(1280, 800));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            stitchEngineProvider.overrideWithValue(
              const _OversizedEngine(
                height: 80000,
                savedFormat: ExportFormat.jpeg,
              ),
            ),
            platformServicesProvider.overrideWithValue(
              _services(canSlice: true),
            ),
            exportFormatProvider.overrideWith((ref) => ExportFormat.jpeg),
          ],
          child: _LocalizedApp(project: _project),
        ),
      );
      await tester.pumpAndSettle();

      // The preflight card appears before any export attempt.
      expect(find.byKey(const Key('export-jpeg-limit-card')), findsOneWidget);
      expect(find.text('Too large for JPEG'), findsOneWidget);
      expect(find.text('Export as sliced PNGs'), findsOneWidget);
      expect(find.text('Export as PDF pages'), findsOneWidget);
      expect(find.text('Scale to a smaller size'), findsOneWidget);

      // Switching format clears the JPEG warning.
      await tester.tap(find.text('Export as PDF pages'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('export-jpeg-limit-card')), findsNothing);
      expect(find.text('Too large for JPEG'), findsNothing);
      expect(find.text('PDF'), findsWidgets);
    },
  );

  testWidgets(
    'sliced PNG recommendation is hidden when platform lacks slicing',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(1280, 800));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            stitchEngineProvider.overrideWithValue(
              const _OversizedEngine(
                height: 80000,
                savedFormat: ExportFormat.jpeg,
              ),
            ),
            platformServicesProvider.overrideWithValue(
              _services(canSlice: false),
            ),
            exportFormatProvider.overrideWith((ref) => ExportFormat.jpeg),
          ],
          child: _LocalizedApp(project: _project),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('export-jpeg-limit-card')), findsOneWidget);
      expect(find.text('Export as sliced PNGs'), findsNothing);
      expect(find.text('Export as PDF pages'), findsOneWidget);
      expect(find.text('Scale to a smaller size'), findsOneWidget);
    },
  );

  testWidgets(
    'JPEG recommendations surface from typed errorCode even without a descriptor',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      const engine = _DescriptorlessLimitEngine(
        failureCode: 'jpegDimensionLimit',
        failureMessage: 'JPEG export is limited to 65535 pixels per axis.',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            stitchEngineProvider.overrideWithValue(engine),
            platformServicesProvider.overrideWithValue(
              _services(canSlice: true),
            ),
            exportFormatProvider.overrideWith((ref) => ExportFormat.jpeg),
          ],
          child: _LocalizedApp(project: _project),
        ),
      );
      await tester.pumpAndSettle();

      // Without a descriptor, preflight cannot predict the cap yet.
      expect(find.byKey(const Key('export-jpeg-limit-card')), findsNothing);

      final controller = ProviderScope.containerOf(
        tester.element(find.byType(ExportScreen)),
      ).read(exportControllerProvider.notifier);
      unawaited(
        controller.start(
          project: _project,
          format: ExportFormat.jpeg,
          engine: engine,
          destinationService: const _StubDestination(),
          strings: AppLocalizations.of(
            tester.element(find.byType(ExportScreen)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('export-jpeg-limit-card')), findsOneWidget);
      expect(find.text('Too large for JPEG'), findsOneWidget);
    },
  );

  testWidgets(
    'WebP dimension preflight triggers above 16383 px and scales down to 8192 px',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(1280, 800));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            stitchEngineProvider.overrideWithValue(
              const _OversizedEngine(
                height: 20000,
                savedFormat: ExportFormat.webp,
              ),
            ),
            platformServicesProvider.overrideWithValue(
              _services(canSlice: true),
            ),
            exportFormatProvider.overrideWith((ref) => ExportFormat.webp),
          ],
          child: _LocalizedApp(project: _project),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('export-webp-limit-card')), findsOneWidget);
      expect(find.byKey(const Key('export-jpeg-limit-card')), findsNothing);
      expect(find.text('Too large for WebP'), findsOneWidget);
      expect(find.text('Export as sliced PNGs'), findsOneWidget);
      expect(find.text('Export as PDF pages'), findsOneWidget);

      await tester.tap(find.text('Scale to a smaller size'));
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ExportScreen)),
      );
      expect(container.read(exportMaxDimensionProvider), 8192);
      expect(find.byKey(const Key('export-webp-limit-card')), findsNothing);
      expect(
        find.text('Export dimension set to 8192 px to fit WebP limits.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'WebP recommendations surface from typed webpDimensionLimit errorCode without a descriptor',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      const engine = _DescriptorlessLimitEngine(
        failureCode: 'webpDimensionLimit',
        failureMessage: 'WebP export is limited to 16383 pixels per axis.',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            stitchEngineProvider.overrideWithValue(engine),
            platformServicesProvider.overrideWithValue(
              _services(canSlice: true),
            ),
            exportFormatProvider.overrideWith((ref) => ExportFormat.webp),
          ],
          child: _LocalizedApp(project: _project),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('export-webp-limit-card')), findsNothing);

      final controller = ProviderScope.containerOf(
        tester.element(find.byType(ExportScreen)),
      ).read(exportControllerProvider.notifier);
      unawaited(
        controller.start(
          project: _project,
          format: ExportFormat.webp,
          engine: engine,
          destinationService: const _StubDestination(),
          strings: AppLocalizations.of(
            tester.element(find.byType(ExportScreen)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('export-webp-limit-card')), findsOneWidget);
      expect(find.text('Too large for WebP'), findsOneWidget);
    },
  );
}

final _project = ProjectSummary(
  id: 'oversized-project',
  displayName: 'tall stitch',
  projectPath: '/projects/tall',
  lastOpenedAtUtc: DateTime.utc(2026, 7, 21),
  sourceCount: 2,
);

PlatformServiceBundle _services({required bool canSlice}) =>
    PlatformServiceBundle(
      platform: StitchPlatform.linux,
      platformLabel: 'Test Linux',
      capabilities: {if (canSlice) PlatformCapability.canExportSlicedImages},
      exportDestinationService: const _StubDestination(),
      slicedExportDestinationService: canSlice
          ? const _StubSlicedDestination()
          : null,
    );

class _LocalizedApp extends StatelessWidget {
  final ProjectSummary project;

  const _LocalizedApp({required this.project});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: ExportScreen(project: project)),
    );
  }
}

/// Engine whose project descriptor reports a tall canvas beyond JPEG/WebP caps.
class _OversizedEngine extends UnavailableStitchEngineGateway {
  final int height;
  final ExportFormat savedFormat;

  const _OversizedEngine({required this.height, required this.savedFormat});

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  String get availabilityMessage => 'Test engine ready.';

  @override
  Future<ProjectDescriptor> loadProject(String projectId) async {
    return ProjectDescriptor(
      projectId: projectId,
      projectPath: '/projects/tall',
      sourceCount: 2,
      stitchCount: 1,
      annotationCount: 0,
      documentWidth: 1080,
      documentHeight: height,
      canvasWidth: 1080,
      canvasHeight: height,
      schemaVersion: '5',
      engineVersion: 'test',
      compositionMode: CompositionMode.smartVertical,
      floatingControlMode: FloatingControlMode.removeRepeated,
      joins: const [],
      savedExportFormat: savedFormat,
    );
  }

  @override
  Future<String> requestPreviewPath(
    String projectId, {
    int maxDimension = 4096,
    bool includeAnnotations = true,
    int? memoryBudgetMiB,
  }) async {
    return '/tmp/preview.png';
  }
}

/// Engine that cannot load a project descriptor up front and fails export with
/// a typed dimension-limit wire code.
class _DescriptorlessLimitEngine extends UnavailableStitchEngineGateway {
  final String failureCode;
  final String failureMessage;

  const _DescriptorlessLimitEngine({
    required this.failureCode,
    required this.failureMessage,
  });

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  String get availabilityMessage => 'Test engine ready.';

  @override
  Future<ProjectDescriptor> loadProject(String projectId) =>
      Future<ProjectDescriptor>.error(
        const StitchEngineException(
          code: 'descriptor_unavailable',
          message: 'Descriptor unavailable in test.',
        ),
      );

  @override
  Future<String> requestPreviewPath(
    String projectId, {
    int maxDimension = 4096,
    bool includeAnnotations = true,
    int? memoryBudgetMiB,
  }) async => '/tmp/preview.png';

  @override
  Stream<OperationStatus> exportProject(
    String projectId, {
    required String destination,
    required ExportFormat format,
    ExportOptions? options,
  }) async* {
    yield OperationStatus(
      operationId: 'export-limit-1',
      phase: OperationPhase.failed,
      progress: 1,
      message: failureMessage,
      failureCode: failureCode,
    );
  }
}

class _StubDestination implements ExportDestinationService {
  const _StubDestination();

  @override
  Future<String?> selectExportPath({
    required String suggestedName,
    required String extension,
  }) async => '/tmp/$suggestedName.$extension';

  @override
  Future<String> finalizeEngineOutput(String sourcePath) async => sourcePath;
}

class _StubSlicedDestination implements SlicedExportDestinationService {
  const _StubSlicedDestination();

  @override
  Future<String?> selectSlicedExportDirectory({
    required String suggestedName,
  }) async => '/tmp/$suggestedName-slices';

  @override
  Future<SlicedExportReceipt> finalizeSlicedEngineOutput(
    String sourceDirectory,
  ) async => SlicedExportReceipt(
    collectionReference: sourceDirectory,
    sliceReferences: ['$sourceDirectory/slice_0000.png'],
  );

  @override
  Future<void> discardSlicedEngineOutput(String sourceDirectory) async {}
}
