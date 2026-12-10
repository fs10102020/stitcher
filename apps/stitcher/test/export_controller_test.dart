import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/export/export_screen.dart';
import 'package:stitcher/l10n/app_localizations_en.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test(
    'export controller forwards settings and finalizes platform output',
    () async {
      final engine = _ExportGateway();
      final destination = _ExportDestination();
      final controller = ExportController();
      addTearDown(controller.dispose);

      await controller.start(
        project: _project,
        format: ExportFormat.jpeg,
        engine: engine,
        destinationService: destination,
        strings: AppLocalizationsEn(),
        options: const ExportOptions(
          quality: 81,
          includeBorders: true,
          flattenAnnotations: false,
          memoryBudgetMiB: 128,
          maxDimension: 4096,
          sliceHeight: 2048,
        ),
        finalizeToPlatform: true,
      );

      expect(engine.options?.quality, 81);
      expect(engine.options?.includeBorders, isTrue);
      expect(engine.options?.flattenAnnotations, isFalse);
      expect(engine.options?.memoryBudgetMiB, 128);
      expect(engine.options?.maxDimension, 4096);
      expect(engine.options?.sliceHeight, 2048);
      expect(destination.finalizedSource, '/tmp/stitch.png');
      expect(controller.state.destination, 'content://media/stitch.png');
      expect(controller.state.operation.phase, OperationPhase.succeeded);
      expect(controller.state.completed, isTrue);
    },
  );

  test('desktop-style export does not invoke platform finalization', () async {
    final destination = _ExportDestination();
    final controller = ExportController();
    addTearDown(controller.dispose);

    await controller.start(
      project: _project,
      format: ExportFormat.png,
      engine: _ExportGateway(),
      destinationService: destination,
      strings: AppLocalizationsEn(),
    );

    expect(destination.finalizedSource, isNull);
    expect(controller.state.destination, '/tmp/stitch.png');
  });

  test('sliced export uses directory workflow and keeps its receipt', () async {
    final fileDestination = _ExportDestination();
    final slicedDestination = _SlicedDestination();
    final controller = ExportController();
    addTearDown(controller.dispose);

    await controller.start(
      project: _project,
      format: ExportFormat.slicedPng,
      engine: _ExportGateway(),
      destinationService: null,
      slicedDestinationService: slicedDestination,
      strings: AppLocalizationsEn(),
    );

    expect(fileDestination.selected, isFalse);
    expect(slicedDestination.finalized, '/tmp/stitch-slices');
    expect(slicedDestination.discarded, isNull);
    expect(controller.state.slicedReceipt?.sliceReferences, [
      '/tmp/stitch-slices/slice_0000.png',
      '/tmp/stitch-slices/slice_0001.png',
    ]);
    expect(controller.state.completed, isTrue);

    controller.prepareForProject('another-project');
    expect(controller.state.projectId, 'another-project');
    expect(controller.state.completed, isFalse);
  });

  test('failed sliced export discards staging exactly once', () async {
    final slicedDestination = _SlicedDestination();
    final controller = ExportController();
    addTearDown(controller.dispose);

    await controller.start(
      project: _project,
      format: ExportFormat.slicedPng,
      engine: _ExportGateway(OperationPhase.failed),
      destinationService: _ExportDestination(),
      slicedDestinationService: slicedDestination,
      strings: AppLocalizationsEn(),
    );

    expect(slicedDestination.finalized, isNull);
    expect(slicedDestination.discarded, '/tmp/stitch-slices');
    expect(slicedDestination.discardCount, 1);
    expect(controller.state.completed, isFalse);
  });

  test(
    'cancellation during destination selection prevents rendering',
    () async {
      final destination = _DelayedDestination();
      final engine = _ExportGateway();
      final controller = ExportController();
      addTearDown(controller.dispose);

      final export = controller.start(
        project: _project,
        format: ExportFormat.png,
        engine: engine,
        destinationService: destination,
        strings: AppLocalizationsEn(),
      );
      await Future<void>.delayed(Duration.zero);
      await controller.cancel(engine);
      destination.selection.complete('/tmp/stitch.png');
      await export;

      expect(engine.exportCalls, 0);
      expect(controller.state.operation.phase, OperationPhase.cancelled);
    },
  );

  test(
    'terminal engine failure surfaces its wire code for recommendations',
    () async {
      final destination = _ExportDestination();
      final controller = ExportController();
      addTearDown(controller.dispose);

      await controller.start(
        project: _project,
        format: ExportFormat.jpeg,
        engine: _ExportGateway(
          OperationPhase.failed,
          'jpegDimensionLimit',
          'JPEG export is limited to 65535 pixels per axis',
        ),
        destinationService: destination,
        strings: AppLocalizationsEn(),
      );

      expect(controller.state.operation.phase, OperationPhase.failed);
      expect(controller.state.errorCode, 'jpegDimensionLimit');
      expect(
        controller.state.errorMessage,
        'JPEG export is limited to 65535 pixels per axis',
      );
      expect(controller.state.busy, isFalse);
    },
  );

  test(
    'engine failure without a terminal failure code falls back to unknown',
    () async {
      final destination = _ExportDestination();
      final controller = ExportController();
      addTearDown(controller.dispose);

      await controller.start(
        project: _project,
        format: ExportFormat.png,
        engine: _ExportGateway(OperationPhase.failed),
        destinationService: destination,
        strings: AppLocalizationsEn(),
      );

      expect(controller.state.operation.phase, OperationPhase.failed);
      expect(controller.state.errorCode, isNull);
      expect(controller.state.busy, isFalse);
    },
  );

  test(
    'WebP export requests .webp extension and forwards ExportFormat.webp',
    () async {
      final engine = _ExportGateway();
      final destination = _ExportDestination();
      final controller = ExportController();
      addTearDown(controller.dispose);

      await controller.start(
        project: _project,
        format: ExportFormat.webp,
        engine: engine,
        destinationService: destination,
        strings: AppLocalizationsEn(),
      );

      expect(destination.lastExtension, 'webp');
      expect(engine.format, ExportFormat.webp);
      expect(controller.state.completed, isTrue);
    },
  );
}

final _project = ProjectSummary(
  id: 'project-id',
  displayName: 'stitch',
  projectPath: '/projects/stitch',
  lastOpenedAtUtc: DateTime.utc(2026, 7, 21),
  sourceCount: 2,
);

class _ExportGateway extends UnavailableStitchEngineGateway {
  ExportOptions? options;
  ExportFormat? format;
  final OperationPhase terminalPhase;
  final String? failureCode;
  final String? message;
  int exportCalls = 0;

  _ExportGateway([
    this.terminalPhase = OperationPhase.succeeded,
    this.failureCode,
    this.message,
  ]);

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  String get availabilityMessage => 'Test engine ready.';

  @override
  Stream<OperationStatus> exportProject(
    String projectId, {
    required String destination,
    required ExportFormat format,
    ExportOptions? options,
  }) async* {
    exportCalls += 1;
    this.format = format;
    this.options = options;
    yield const OperationStatus(
      operationId: 'export-1',
      phase: OperationPhase.queued,
      message: 'queued',
    );
    yield OperationStatus(
      operationId: 'export-1',
      phase: terminalPhase,
      progress: 1,
      message: message ?? 'done',
      failureCode: failureCode,
    );
  }
}

class _DelayedDestination extends _ExportDestination {
  final Completer<String?> selection = Completer<String?>();

  @override
  Future<String?> selectExportPath({
    required String suggestedName,
    required String extension,
  }) => selection.future;
}

class _ExportDestination implements ExportDestinationService {
  String? finalizedSource;
  String? lastExtension;
  bool selected = false;

  @override
  Future<String?> selectExportPath({
    required String suggestedName,
    required String extension,
  }) async {
    selected = true;
    lastExtension = extension;
    return '/tmp/stitch.png';
  }

  @override
  Future<String> finalizeEngineOutput(String sourcePath) async {
    finalizedSource = sourcePath;
    return 'content://media/stitch.png';
  }
}

class _SlicedDestination implements SlicedExportDestinationService {
  String? finalized;
  String? discarded;
  int discardCount = 0;

  @override
  Future<String?> selectSlicedExportDirectory({
    required String suggestedName,
  }) async => '/tmp/stitch-slices';

  @override
  Future<SlicedExportReceipt> finalizeSlicedEngineOutput(
    String sourceDirectory,
  ) async {
    finalized = sourceDirectory;
    return SlicedExportReceipt(
      collectionReference: sourceDirectory,
      sliceReferences: [
        '$sourceDirectory/slice_0000.png',
        '$sourceDirectory/slice_0001.png',
      ],
    );
  }

  @override
  Future<void> discardSlicedEngineOutput(String sourceDirectory) async {
    discarded = sourceDirectory;
    discardCount += 1;
  }
}
