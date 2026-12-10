import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/composer/composer_screen.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  testWidgets('dropping an image on a project appends and analyzes it', (
    tester,
  ) async {
    final engine = _DropGateway();
    final importer = _DropImporter();
    final dropTarget = _DropTarget();
    final project = ProjectSummary(
      id: 'project-id',
      displayName: 'Drop test',
      projectPath: '/projects/project-id',
      lastOpenedAtUtc: DateTime.utc(2026, 7, 21),
      sourceCount: 1,
    );
    final services = PlatformServiceBundle(
      platform: StitchPlatform.linux,
      platformLabel: 'Test Linux',
      capabilities: const {PlatformCapability.canImportDroppedFiles},
      externalFileImportService: importer,
      fileDropTargetService: dropTarget,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          platformServicesProvider.overrideWithValue(services),
          stitchEngineProvider.overrideWithValue(engine),
        ],
        child: MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: ComposerScreen(project: project),
        ),
      ),
    );
    await tester.pump();

    dropTarget.drop(['/incoming/new-shot.png']);
    await tester.pumpAndSettle();

    expect(importer.paths, ['/incoming/new-shot.png']);
    expect(engine.addedSources.single.localPath, '/incoming/new-shot.png');
    expect(engine.analyzedProjectId, project.id);
    expect(find.text('2 sources'), findsOneWidget);
  });

  testWidgets('composer crop dialog persists bounds through the gateway', (
    tester,
  ) async {
    final engine = _DropGateway();
    final project = ProjectSummary(
      id: 'project-id',
      displayName: 'Crop test',
      projectPath: '/projects/project-id',
      lastOpenedAtUtc: DateTime.utc(2026, 7, 21),
      sourceCount: 1,
    );
    final services = PlatformServiceBundle.unsupported('Test');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          platformServicesProvider.overrideWithValue(services),
          stitchEngineProvider.overrideWithValue(engine),
        ],
        child: MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: ComposerScreen(project: project, descriptor: _descriptor),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Crop'));
    await tester.pump();
    await tester.tap(find.text('Apply crop'));
    await tester.pumpAndSettle();

    expect(engine.updatedCrop, isNotNull);
    expect(engine.updatedCrop!.width, _descriptor.canvasWidth);
    expect(engine.updatedCrop!.height, _descriptor.canvasHeight);
  });

  testWidgets('compact composer persists saved-project source reorder', (
    tester,
  ) async {
    final engine = _DropGateway();
    final project = ProjectSummary(
      id: 'project-id',
      displayName: 'Reorder test',
      projectPath: '/projects/project-id',
      lastOpenedAtUtc: DateTime.utc(2026, 7, 21),
      sourceCount: 2,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          platformServicesProvider.overrideWithValue(
            PlatformServiceBundle.unsupported('Test'),
          ),
          stitchEngineProvider.overrideWithValue(engine),
        ],
        child: MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: ComposerScreen(project: project, descriptor: _descriptor),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('2 sources'));
    await tester.pumpAndSettle();
    final list = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView),
    );
    list.onReorderItem!(0, 1);
    await tester.pump();
    await tester.tap(find.text('Save order'));
    await tester.pumpAndSettle();

    expect(engine.reorderedSourceIds, ['source-b', 'source-a']);
    expect(engine.analyzedProjectId, project.id);
  });
}

class _DropTarget implements FileDropTargetService {
  void Function(List<String> paths)? _onPathsDropped;

  @override
  Widget buildDropTarget({
    required Widget child,
    required void Function(bool active) onDragActiveChanged,
    required void Function(List<String> paths) onPathsDropped,
  }) {
    _onPathsDropped = onPathsDropped;
    return child;
  }

  void drop(List<String> paths) => _onPathsDropped!(paths);
}

class _DropImporter implements ExternalFileImportService {
  List<String> paths = const [];

  @override
  Future<List<PlatformAsset>> importPaths(List<String> paths) async {
    this.paths = List.of(paths);
    return const [
      PlatformAsset(
        id: 'dropped-source',
        displayName: 'new-shot.png',
        localPath: '/incoming/new-shot.png',
        originalReference: '/incoming/new-shot.png',
        sourcePlatform: StitchPlatform.linux,
        mimeType: 'image/png',
      ),
    ];
  }
}

class _DropGateway extends UnavailableStitchEngineGateway {
  _DropGateway() : super('test');

  List<ProjectSourceDraft> addedSources = const [];
  String? analyzedProjectId;
  CropRect? updatedCrop;
  List<String>? reorderedSourceIds;

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  String get availabilityMessage => 'Ready';

  @override
  Future<ProjectDescriptor> addProjectSources(
    String projectId,
    List<ProjectSourceDraft> sources, {
    bool copySourcesIntoProject = true,
  }) async {
    addedSources = List.of(sources);
    return _descriptor;
  }

  @override
  Stream<OperationStatus> analyzeProject(
    String projectId, {
    AnalyzeOptions? options,
  }) async* {
    analyzedProjectId = projectId;
    yield const OperationStatus(
      phase: OperationPhase.succeeded,
      progress: 1,
      message: 'Analysis complete',
    );
  }

  @override
  Future<ProjectDescriptor> loadProject(String projectId) async => _descriptor;

  @override
  Future<String> requestPreviewPath(
    String projectId, {
    int maxDimension = 4096,
    bool includeAnnotations = true,
    int? memoryBudgetMiB,
  }) => Future<String>.error(StateError('No fixture preview'));

  @override
  Future<ProjectDescriptor> updateCrop(String projectId, CropRect? crop) async {
    updatedCrop = crop;
    return ProjectDescriptor(
      projectId: _descriptor.projectId,
      projectPath: _descriptor.projectPath,
      sourceCount: _descriptor.sourceCount,
      stitchCount: _descriptor.stitchCount,
      annotationCount: _descriptor.annotationCount,
      documentWidth: _descriptor.documentWidth,
      canvasWidth: _descriptor.canvasWidth,
      documentHeight: _descriptor.documentHeight,
      canvasHeight: _descriptor.canvasHeight,
      schemaVersion: _descriptor.schemaVersion,
      engineVersion: _descriptor.engineVersion,
      compositionMode: _descriptor.compositionMode,
      floatingControlMode: _descriptor.floatingControlMode,
      crop: crop,
      sources: _descriptor.sources,
      joins: _descriptor.joins,
    );
  }

  @override
  Future<ProjectDescriptor> reorderProjectSources(
    String projectId,
    List<String> orderedSourceIds,
  ) async {
    reorderedSourceIds = List.of(orderedSourceIds);
    return ProjectDescriptor(
      projectId: _descriptor.projectId,
      projectPath: _descriptor.projectPath,
      sourceCount: _descriptor.sourceCount,
      stitchCount: _descriptor.stitchCount,
      annotationCount: _descriptor.annotationCount,
      documentWidth: _descriptor.documentWidth,
      canvasWidth: _descriptor.canvasWidth,
      documentHeight: _descriptor.documentHeight,
      canvasHeight: _descriptor.canvasHeight,
      schemaVersion: _descriptor.schemaVersion,
      engineVersion: _descriptor.engineVersion,
      compositionMode: _descriptor.compositionMode,
      floatingControlMode: _descriptor.floatingControlMode,
      crop: _descriptor.crop,
      sources: [
        for (final id in orderedSourceIds)
          _descriptor.sources.firstWhere((source) => source.sourceId == id),
      ],
      joins: _descriptor.joins,
    );
  }
}

const _descriptor = ProjectDescriptor(
  projectId: 'project-id',
  projectPath: '/projects/project-id',
  sourceCount: 2,
  stitchCount: 1,
  annotationCount: 0,
  documentWidth: 100,
  documentHeight: 200,
  canvasWidth: 100,
  canvasHeight: 200,
  schemaVersion: '1',
  engineVersion: 'test',
  compositionMode: CompositionMode.smartVertical,
  floatingControlMode: FloatingControlMode.removeRepeated,
  sources: [
    ProjectSourceDescriptor(
      sourceId: 'source-a',
      thumbnailPath: '',
      width: 100,
      height: 100,
      sourcePlatform: 'linux',
    ),
    ProjectSourceDescriptor(
      sourceId: 'source-b',
      thumbnailPath: '',
      width: 100,
      height: 100,
      sourcePlatform: 'linux',
    ),
  ],
  joins: [],
);
