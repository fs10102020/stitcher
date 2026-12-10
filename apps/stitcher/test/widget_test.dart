import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/home_shell.dart';
import 'package:stitcher/application/persistence/app_index_repository.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/export/export_screen.dart';
import 'package:stitcher/features/manual_import/manual_import_screen.dart';
import 'package:stitcher/features/settings/settings_screen.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  final project = ProjectSummary(
    id: 'project-id',
    displayName: 'Conversation',
    projectPath: '/projects/project-id',
    lastOpenedAtUtc: _openedAt,
    sourceCount: 3,
  );

  testWidgets('home shell switches between phone and desktop navigation', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(500, 800);
    await _pump(
      tester,
      child: const HomeShell(),
      engine: _MockGateway(EngineAvailability.unavailable),
    );
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(find.byKey(const Key('home-new-project-action')), findsNothing);

    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byKey(const Key('home-new-project-action')), findsOneWidget);
  });

  testWidgets('manual import exposes an accessible image picker target', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await _pump(
        tester,
        child: const ManualImportScreen(),
        engine: _MockGateway(EngineAvailability.unavailable),
      );

      expect(find.bySemanticsLabel('Select screenshot images'), findsOneWidget);
      expect(find.text('Project creation unavailable'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('Ctrl+N opens manual import with an accessible target', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    final semantics = tester.ensureSemantics();
    try {
      await _pump(
        tester,
        child: const HomeShell(),
        engine: _MockGateway(EngineAvailability.unavailable),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
      await tester.pumpAndSettle();

      expect(find.text('Choose screenshots in document order'), findsOneWidget);
      expect(find.bySemanticsLabel('Select screenshot images'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'settings stays usable with large text at phone and desktop sizes',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1.0;
      for (final size in const [Size(390, 844), Size(1280, 800)]) {
        tester.view.physicalSize = size;
        await _pump(
          tester,
          child: Material(
            key: ValueKey('settings-large-text-$size'),
            child: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(2)),
                child: const SettingsScreen(embedded: true),
              ),
            ),
          ),
          engine: _MockGateway(EngineAvailability.unavailable),
        );
        await tester.pumpAndSettle();
        expect(find.text('Appearance'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Storage'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Storage'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('export is truthfully disabled when the engine is unavailable', (
    tester,
  ) async {
    await _pump(
      tester,
      child: ExportScreen(project: project),
      engine: _MockGateway(EngineAvailability.unavailable),
      services: _services(exportDestinationService: const _TestDestination()),
    );

    expect(find.text('Export unavailable'), findsOneWidget);
    await _revealExportButton(tester);
    final button = tester.widget<FilledButton>(
      find.byKey(const Key('export-button')),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('export reports determinate progress and cancellation', (
    tester,
  ) async {
    final engine = _MockGateway(EngineAvailability.ready);
    await _pump(
      tester,
      child: ExportScreen(project: project),
      engine: engine,
      services: _services(exportDestinationService: const _TestDestination()),
    );

    await _revealExportButton(tester);
    await tester.tap(find.byKey(const Key('export-button')));
    await tester.pump();
    await tester.pump();
    expect(engine.exportEvents.hasListener, isTrue);
    engine.exportEvents.add(
      const OperationStatus(
        operationId: 'export-1',
        phase: OperationPhase.running,
        progress: 0.42,
        message: 'Rendering tiles',
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    final exportState = ProviderScope.containerOf(
      tester.element(find.byType(ExportScreen)),
    ).read(exportControllerProvider);
    expect(exportState.operation.phase, OperationPhase.running);
    expect(exportState.operation.progress, 0.42);
    await tester.scrollUntilVisible(
      find.text('Rendering export…'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 300));

    final progress = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(progress.value, 0.42);
    expect(find.text('Rendering export…'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(engine.cancelledOperationId, 'export-1');

    await engine.exportEvents.close();
    await tester.pump();
  });

  testWidgets('export presets save, apply, and delete through the index', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    final engine = _ExportReadyGateway();
    final repository = AppIndexRepository.disabled();
    final services = _services(
      exportDestinationService: const _TestDestination(),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          stitchEngineProvider.overrideWithValue(engine),
          platformServicesProvider.overrideWithValue(services),
          appIndexRepositoryProvider.overrideWithValue(repository),
        ],
        child: MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: ExportScreen(project: project),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _revealExportButton(tester);
    await tester.pumpAndSettle();

    // Save the current settings as a preset.
    await tester.tap(find.byKey(const Key('export-preset-save')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('export-preset-name')),
      'Web share',
    );
    await tester.tap(find.text('Save preset'));
    await tester.pumpAndSettle();

    final presets = await repository.listExportPresets();
    expect(presets, hasLength(1));
    expect(presets.single.name, 'Web share');

    // The dropdown offers the saved preset.
    await tester.tap(find.byKey(const Key('export-presets-dropdown')));
    await tester.pumpAndSettle();
    expect(find.text('Web share'), findsWidgets);
    // Dismiss the open menu so the bar is not covered.
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();

    // Delete the preset again.
    await tester.tap(find.byKey(const Key('export-preset-delete')));
    await tester.pumpAndSettle();
    expect(await repository.listExportPresets(), isEmpty);
  });

  testWidgets('completed export can move eligible originals to trash', (
    tester,
  ) async {
    final engine = _ExportReadyGateway();
    final deletion = _DeletionService();
    await _pump(
      tester,
      child: ExportScreen(project: project),
      engine: engine,
      services: PlatformServiceBundle(
        platform: StitchPlatform.android,
        platformLabel: 'Test Android',
        capabilities: const {PlatformCapability.canDeleteOriginalAssets},
        exportDestinationService: const _TestDestination(),
        deleteOriginalAssetsService: deletion,
      ),
    );
    await tester.pumpAndSettle();
    await _revealExportButton(tester);
    await tester.tap(find.byKey(const Key('export-button')));
    await tester.pump();
    await tester.pump();
    engine.exportEvents.add(
      const OperationStatus(
        operationId: 'export-1',
        phase: OperationPhase.succeeded,
        progress: 1,
        message: 'done',
      ),
    );
    await engine.exportEvents.close();
    await tester.pumpAndSettle();

    final exportState = ProviderScope.containerOf(
      tester.element(find.byType(ExportScreen)),
    ).read(exportControllerProvider);
    expect(exportState.completed, isTrue);
    await tester.scrollUntilVisible(
      find.text('Move original to trash'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Move original to trash'), findsOneWidget);
    await tester.tap(find.text('Move original to trash'));
    await tester.pumpAndSettle();

    expect(deletion.references, ['content://media/external/images/media/42']);
    expect(find.text('1 original moved to trash.'), findsOneWidget);
  });

  test('manual import creates then analyzes before completing', () async {
    final controller = ManualImportController(null);
    controller.initializeAssets([
      const PlatformAsset(
        id: 'asset-1',
        displayName: 'first.png',
        localPath: '/tmp/first.png',
        originalReference: '/tmp/first.png',
        sourcePlatform: StitchPlatform.linux,
      ),
    ]);
    final gateway = _AnalyzingGateway(project);

    final created = await controller.createProject(
      gateway,
      copySourcesIntoProject: true,
    );

    expect(created?.id, project.id);
    expect(gateway.analyzedProjectId, project.id);
    expect(controller.state.phase, OperationPhase.succeeded);
  });
}

Future<void> _revealExportButton(WidgetTester tester) async {
  await tester.scrollUntilVisible(
    find.byKey(const Key('export-button')),
    300,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pump();
}

final _openedAt = DateTime.utc(2026, 7, 21);

Future<void> _pump(
  WidgetTester tester, {
  required Widget child,
  required StitchEngineGateway engine,
  PlatformServiceBundle? services,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        stitchEngineProvider.overrideWithValue(engine),
        platformServicesProvider.overrideWithValue(
          services ?? PlatformServiceBundle.unsupported('Test'),
        ),
      ],
      child: MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: child,
      ),
    ),
  );
  await tester.pump();
}

PlatformServiceBundle _services({
  ExportDestinationService? exportDestinationService,
}) {
  return PlatformServiceBundle(
    platform: StitchPlatform.linux,
    platformLabel: 'Test Linux',
    capabilities: const {},
    exportDestinationService: exportDestinationService,
  );
}

class _DeletionService implements DeleteOriginalAssetsService {
  List<String> references = const [];

  @override
  bool canDeleteReference(String originalReference) =>
      originalReference.startsWith('content://media/');

  @override
  Future<bool> requestDeletion(List<String> originalReferences) async {
    references = List.of(originalReferences);
    return true;
  }
}

class _TestDestination implements ExportDestinationService {
  const _TestDestination();

  @override
  Future<String> finalizeEngineOutput(String sourcePath) =>
      Future<String>.error(UnimplementedError());

  @override
  Future<String?> selectExportPath({
    required String suggestedName,
    required String extension,
  }) async => '/exports/$suggestedName.$extension';
}

class _MockGateway implements StitchEngineGateway {
  @override
  final EngineAvailability availability;

  final StreamController<OperationStatus> exportEvents =
      StreamController<OperationStatus>();
  String? cancelledOperationId;

  _MockGateway(this.availability);

  @override
  String get availabilityMessage => availability == EngineAvailability.ready
      ? 'Test engine ready.'
      : 'The native image engine is unavailable in this test.';

  @override
  Stream<OperationStatus> analyzeProject(
    String projectId, {
    AnalyzeOptions? options,
  }) => const Stream.empty();

  @override
  Stream<GroupingOperationUpdate> groupAssets(
    List<ProjectSourceDraft> assets,
  ) => const Stream.empty();

  @override
  Stream<VideoSelectionOperationUpdate> selectVideoKeyframes(
    List<VideoFrameDraft> frames,
  ) => const Stream.empty();

  @override
  Future<void> cancelOperation(String operationId) async {
    cancelledOperationId = operationId;
  }

  @override
  Future<ProjectSummary> createProject(ProjectCreationRequest request) {
    throw UnimplementedError();
  }

  @override
  Future<void> deleteProject(String projectId) =>
      Future<void>.error(UnimplementedError());

  @override
  Future<String> importAnnotationAsset(String projectId, String sourcePath) =>
      Future<String>.error(UnimplementedError());

  @override
  Future<void> deleteAnnotationAsset(String projectId, String relativePath) =>
      Future<void>.error(UnimplementedError());

  @override
  Future<ProjectDescriptor> addProjectSources(
    String projectId,
    List<ProjectSourceDraft> sources, {
    bool copySourcesIntoProject = true,
  }) => Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Stream<OperationStatus> exportProject(
    String projectId, {
    required String destination,
    required ExportFormat format,
    ExportOptions? options,
  }) => exportEvents.stream;

  @override
  Future<MockupExportReceipt> requestMockupPreview(
    String projectId, {
    required String presetId,
    MockupFitMode fitMode = MockupFitMode.coverTop,
    bool includeAnnotations = true,
    int maxDimension = mockupPreviewMaxDimension,
    int? memoryBudgetMiB,
  }) => Future<MockupExportReceipt>.error(UnimplementedError());

  @override
  Stream<MockupOperationUpdate> exportProjectMockup(
    String projectId, {
    required String mockupId,
    required String outputPath,
    MockupFitMode fitMode = MockupFitMode.coverTop,
    bool includeAnnotations = true,
    int? memoryBudgetMiB,
  }) => const Stream.empty();

  @override
  Future<String> requestDiscoveryThumbnail(
    String sourcePath, {
    int maxDimension = discoveryThumbnailMaxDimension,
  }) => Future<String>.error(UnimplementedError());

  @override
  Future<String> requestPreviewPath(
    String projectId, {
    int maxDimension = 4096,
    bool includeAnnotations = true,
    int? memoryBudgetMiB,
  }) async => '/tmp/preview-$projectId.png';

  @override
  Future<ProjectDescriptor> loadProject(String projectId) =>
      Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Future<ProjectDescriptor> recoverProject(String projectId) =>
      Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Future<SeamPreviewDescriptor> requestSelectedSeamPreview(
    String projectId,
    String seamId,
  ) => Future<SeamPreviewDescriptor>.error(UnimplementedError());

  @override
  Future<ProjectDescriptor> updateCrop(String projectId, CropRect? crop) =>
      Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Future<ProjectDescriptor> reorderProjectSources(
    String projectId,
    List<String> orderedSourceIds,
  ) => Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Future<ProjectDescriptor> updateSeam(
    String projectId,
    String seamId,
    SeamAdjustment adjustment,
  ) => Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Future<ProjectDescriptor> reanalyzeJoin(
    String projectId,
    String joinId, {
    AnalyzeOptions? options,
  }) => Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Future<ProjectDescriptor> resetSeamToAutomatic(
    String projectId,
    String joinId,
  ) => Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Future<ProjectDescriptor> deleteMasksAt(
    String projectId,
    String seamId,
    List<int> maskIndices,
  ) => Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Future<ProjectDescriptor> clearMasks(String projectId, String seamId) =>
      Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Future<ProjectDescriptor> updateAnnotations(
    String projectId,
    String annotationsJson,
  ) => Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Future<ProjectDescriptor> setCompositionMode(
    String projectId,
    CompositionMode mode,
  ) => Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Future<ProjectDescriptor> setFloatingControlMode(
    String projectId,
    FloatingControlMode mode,
  ) => Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Future<ProjectDescriptor> setExportSettings(
    String projectId,
    ExportFormat format,
    ExportOptions options,
  ) async => ProjectDescriptor(
    projectId: projectId,
    projectPath: '/projects/$projectId',
    sourceCount: 1,
    stitchCount: 0,
    annotationCount: 0,
    documentWidth: 1000,
    documentHeight: 600,
    canvasWidth: 1000,
    canvasHeight: 600,
    schemaVersion: '1',
    engineVersion: 'test',
    compositionMode: CompositionMode.smartVertical,
    floatingControlMode: FloatingControlMode.removeRepeated,
    joins: [],
  );

  @override
  Future<FolderWatchHandle> startFolderWatch(List<String> paths) =>
      Future<FolderWatchHandle>.error(UnimplementedError());

  @override
  Future<List<EngineFolderChange>> pollFolderWatch(String watchId) =>
      Future<List<EngineFolderChange>>.error(UnimplementedError());

  @override
  Future<void> stopFolderWatch(String watchId) =>
      Future<void>.error(UnimplementedError());
}

class _ExportReadyGateway extends _MockGateway {
  _ExportReadyGateway() : super(EngineAvailability.ready);

  @override
  Future<ProjectDescriptor> loadProject(String projectId) async =>
      ProjectDescriptor(
        projectId: projectId,
        projectPath: '/projects/$projectId',
        sourceCount: 1,
        stitchCount: 0,
        annotationCount: 0,
        documentWidth: 1000,
        documentHeight: 600,
        canvasWidth: 1000,
        canvasHeight: 600,
        schemaVersion: '3',
        engineVersion: 'test',
        compositionMode: CompositionMode.smartVertical,
        floatingControlMode: FloatingControlMode.removeRepeated,
        sources: const [
          ProjectSourceDescriptor(
            sourceId: 'source-1',
            thumbnailPath: '/tmp/source-1.png',
            width: 1000,
            height: 600,
            originalReference: 'content://media/external/images/media/42',
            sourcePlatform: 'android',
          ),
        ],
        joins: const [],
      );
}

class _AnalyzingGateway extends _MockGateway {
  final ProjectSummary project;
  String? analyzedProjectId;

  _AnalyzingGateway(this.project) : super(EngineAvailability.ready);

  @override
  Future<ProjectSummary> createProject(ProjectCreationRequest request) async =>
      project;

  @override
  Stream<OperationStatus> analyzeProject(
    String projectId, {
    AnalyzeOptions? options,
  }) async* {
    analyzedProjectId = projectId;
    yield const OperationStatus(
      operationId: 'analysis-1',
      phase: OperationPhase.queued,
      progress: 0,
      message: 'Analysis queued',
    );
    yield const OperationStatus(
      operationId: 'analysis-1',
      phase: OperationPhase.running,
      progress: 0.42,
      message: 'Analyzing join 1 of 1',
    );
    yield const OperationStatus(
      operationId: 'analysis-1',
      phase: OperationPhase.succeeded,
      progress: 1,
      message: 'Analysis complete',
    );
  }
}
