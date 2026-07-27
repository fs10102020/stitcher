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
    this.options = options;
    yield const OperationStatus(
      operationId: 'export-1',
      phase: OperationPhase.queued,
      message: 'queued',
    );
    yield const OperationStatus(
      operationId: 'export-1',
      phase: OperationPhase.succeeded,
      progress: 1,
      message: 'done',
    );
  }
}

class _ExportDestination implements ExportDestinationService {
  String? finalizedSource;

  @override
  Future<String?> selectExportPath({
    required String suggestedName,
    required String extension,
  }) async => '/tmp/stitch.png';

  @override
  Future<String> saveExport(String sourcePath, String destination) async =>
      destination;

  @override
  Future<String> finalizeEngineOutput(String sourcePath) async {
    finalizedSource = sourcePath;
    return 'content://media/stitch.png';
  }
}
