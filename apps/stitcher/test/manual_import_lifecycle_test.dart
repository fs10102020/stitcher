import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/manual_import/manual_import_screen.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test(
    'project creation retains controller and inputs until Rust is terminal',
    () async {
      final events = <String>[];
      final engine = _BlockingCreateEngine(events);
      final temporaryAssets = _LifecycleTemporaryAssets(events);
      final operations = ProcessingOperationController();
      final controller = ManualImportController(
        null,
        temporaryAssetService: temporaryAssets,
        operations: operations,
        retainOperation: () {
          events.add('retained');
          return () => events.add('retention-released');
        },
      );
      addTearDown(() {
        controller.dispose();
        operations.dispose();
      });
      controller.initializeAssets([
        const PlatformAsset(
          id: 'temporary-source',
          displayName: 'source.png',
          localPath: '/managed/source.png',
          originalReference: 'content://source',
          sourcePlatform: StitchPlatform.android,
          mimeType: 'image/png',
          isTemporary: true,
        ),
      ]);

      final creation = controller.createProject(
        engine,
        copySourcesIntoProject: true,
      );
      await Future<void>.delayed(Duration.zero);

      expect(events, ['retained', 'create-started']);
      expect(controller.state.isBusy, isTrue);
      expect(temporaryAssets.released, isEmpty);

      engine.finishCreate();
      final project = await creation;

      expect(project, isNotNull);
      expect(events, [
        'retained',
        'create-started',
        'analysis-terminal',
        'temporary-released',
        'retention-released',
      ]);
    },
  );
}

class _BlockingCreateEngine extends UnavailableStitchEngineGateway {
  final List<String> events;
  final Completer<ProjectSummary> _created = Completer<ProjectSummary>();

  _BlockingCreateEngine(this.events);

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  Future<ProjectSummary> createProject(ProjectCreationRequest request) {
    events.add('create-started');
    return _created.future;
  }

  void finishCreate() {
    _created.complete(
      ProjectSummary(
        id: 'project-id',
        displayName: 'Project',
        projectPath: '/projects/project-id',
        lastOpenedAtUtc: DateTime.utc(2026, 7, 27),
        sourceCount: 1,
      ),
    );
  }

  @override
  Stream<OperationStatus> analyzeProject(
    String projectId, {
    AnalyzeOptions? options,
  }) async* {
    events.add('analysis-terminal');
    yield const OperationStatus(
      operationId: 'analysis',
      phase: OperationPhase.succeeded,
      progress: 1,
      message: 'Analysis complete',
    );
  }
}

class _LifecycleTemporaryAssets implements TemporaryAssetService {
  final List<String> events;
  final List<String> released = [];

  _LifecycleTemporaryAssets(this.events);

  @override
  Future<int> releaseTemporaryAssets(List<String> localPaths) async {
    released.addAll(localPaths);
    events.add('temporary-released');
    return localPaths.length;
  }
}
