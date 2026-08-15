import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/persistence/app_index_database.dart';
import 'package:stitcher/application/persistence/app_index_repository.dart';
import 'package:stitcher/application/project_index_bootstrap.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/project_browser/project_browser_screen.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  setUpAll(() {
    // Several tests intentionally use independent in-memory indexes. Drift's
    // warning is a process-wide count by database class, not an executor
    // liveness check; keep this intentional multi-instance suite quiet without
    // changing the production diagnostic.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  tearDownAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = false;
  });

  test(
    'async index open failure is quarantined before project rebuild',
    () async {
      final indexStorage = _FailingThenMemoryIndexStorage();
      final repository = AppIndexRepository.fromStorage(indexStorage);
      addTearDown(repository.close);
      final storage = _ProjectStorage([
        _managed('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', hasPrimary: true),
      ]);
      final controller = ProjectIndexBootstrapController(
        repository,
        storage,
        _BootstrapGateway(),
      );
      addTearDown(controller.dispose);

      await controller.ready;

      expect(controller.state.phase, ProjectIndexBootstrapPhase.ready);
      expect(controller.state.rebuiltProjectCount, 1);
      expect(indexStorage.openCalls, 2);
      expect(indexStorage.quarantineCalls, 1);
      expect(await repository.listRecentProjects(), hasLength(1));
      expect(await repository.readSetting('onboardingCompleted'), isTrue);
    },
  );

  test(
    'rebuilds recent rows from primary and recovery project folders',
    () async {
      final repository = AppIndexRepository(
        AppIndexDatabase(NativeDatabase.memory()),
      );
      addTearDown(repository.close);
      final storage = _ProjectStorage([
        _managed('11111111-1111-4111-8111-111111111111', hasPrimary: true),
        _managed(
          '22222222-2222-4222-8222-222222222222',
          hasPrimary: false,
          hasRecovery: true,
        ),
      ]);
      final engine = _BootstrapGateway(
        recoveryOnlyIds: const {'22222222-2222-4222-8222-222222222222'},
      );
      final controller = ProjectIndexBootstrapController(
        repository,
        storage,
        engine,
      );
      addTearDown(controller.dispose);

      await controller.ready;

      expect(controller.state.phase, ProjectIndexBootstrapPhase.ready);
      expect(controller.state.projects, hasLength(2));
      expect(engine.loadCalls, hasLength(2));
      expect(engine.recoverCalls, const [
        '22222222-2222-4222-8222-222222222222',
      ]);
      final rebuiltRows = await repository.listRecentProjects();
      expect(rebuiltRows, hasLength(2));
      expect(
        rebuiltRows.map((entry) => entry.project.sourceCount),
        everyElement(2),
      );
      expect(
        rebuiltRows.map((entry) => entry.processingState),
        everyElement(ProjectProcessingState.ready),
      );
    },
  );

  test(
    'revalidates an indexed project whose path is outside managed storage',
    () async {
      const projectId = '44444444-4444-4444-8444-444444444444';
      final repository = AppIndexRepository(
        AppIndexDatabase(NativeDatabase.memory()),
      );
      addTearDown(repository.close);
      await repository.upsertRecentProject(
        ProjectSummary(
          id: projectId,
          displayName: 'Stale project',
          projectPath: '/unmanaged/$projectId',
          lastOpenedAtUtc: DateTime.utc(2026, 7, 27),
          sourceCount: 1,
        ),
        processingState: ProjectProcessingState.ready,
      );
      final engine = _BootstrapGateway();
      final controller = ProjectIndexBootstrapController(
        repository,
        _ProjectStorage([_managed(projectId, hasPrimary: true)]),
        engine,
      );
      addTearDown(controller.dispose);

      await controller.ready;

      expect(engine.loadCalls, [projectId]);
      final projects = await repository.listRecentProjects();
      expect(
        projects.single.project.projectPath,
        '/managed/projects/$projectId',
      );
    },
  );

  testWidgets('Project Browser exposes bootstrap failure and retry', (
    tester,
  ) async {
    final repository = AppIndexRepository.disabled();
    final storage = _ProjectStorage([
      _managed('33333333-3333-4333-8333-333333333333', hasPrimary: true),
    ], failFirstList: true);
    final engine = _BootstrapGateway();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appIndexRepositoryProvider.overrideWithValue(repository),
          platformServicesProvider.overrideWithValue(
            PlatformServiceBundle(
              platform: StitchPlatform.linux,
              platformLabel: 'Test Linux',
              capabilities: const {},
              projectStorageService: storage,
            ),
          ),
          stitchEngineProvider.overrideWithValue(engine),
        ],
        child: const MaterialApp(
          localizationsDelegates: [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: ProjectBrowserScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Recent projects need attention'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(storage.listCalls, 1);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(storage.listCalls, 2);
    expect(find.text('Recent projects need attention'), findsNothing);
    expect(find.text('Recovered project 33333333'), findsOneWidget);
  });
}

ManagedProjectDirectory _managed(
  String id, {
  required bool hasPrimary,
  bool hasRecovery = false,
}) {
  return ManagedProjectDirectory(
    projectId: id,
    path: '/managed/projects/$id',
    lastModifiedAtUtc: DateTime.utc(2026, 7, 27, id.startsWith('1') ? 1 : 2),
    hasPrimaryDocument: hasPrimary,
    hasRecoveryDocument: hasRecovery,
  );
}

class _ProjectStorage implements ProjectStorageService {
  final List<ManagedProjectDirectory> projects;
  final bool failFirstList;
  int listCalls = 0;

  _ProjectStorage(this.projects, {this.failFirstList = false});

  @override
  Future<String> allocateProjectDirectory() async => '/managed/projects/new';

  @override
  Future<List<ManagedProjectDirectory>> listManagedProjectDirectories() async {
    listCalls += 1;
    if (failFirstList && listCalls == 1) {
      throw StateError('simulated project-directory enumeration failure');
    }
    return projects;
  }

  @override
  Future<String> projectDirectoryForId(String projectId) async =>
      '/managed/projects/$projectId';
}

class _FailingThenMemoryIndexStorage implements ApplicationIndexStorageService {
  int openCalls = 0;
  int quarantineCalls = 0;

  @override
  QueryExecutor openApplicationIndex() {
    openCalls += 1;
    if (openCalls == 1) {
      return LazyDatabase(() async {
        await Future<void>.delayed(Duration.zero);
        throw StateError('simulated delayed open failure');
      });
    }
    return NativeDatabase.memory();
  }

  @override
  Future<ApplicationIndexQuarantine> quarantineApplicationIndex() async {
    quarantineCalls += 1;
    return ApplicationIndexQuarantine(
      createdAtUtc: DateTime.utc(2026, 7, 27),
      quarantinedPaths: const ['/index.sqlite.quarantine'],
    );
  }
}

class _BootstrapGateway implements StitchEngineGateway {
  final Set<String> recoveryOnlyIds;
  final List<String> loadCalls = [];
  final List<String> recoverCalls = [];

  _BootstrapGateway({this.recoveryOnlyIds = const {}});

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  String get availabilityMessage => 'Test engine ready.';

  @override
  Future<ProjectDescriptor> loadProject(String projectId) async {
    loadCalls.add(projectId);
    if (recoveryOnlyIds.contains(projectId)) {
      throw const StitchEngineException(
        code: 'projectPrimaryMissing',
        message: 'The primary project document is missing.',
        recoverable: true,
      );
    }
    return _descriptor(projectId);
  }

  @override
  Future<ProjectDescriptor> recoverProject(String projectId) async {
    recoverCalls.add(projectId);
    return _descriptor(projectId);
  }

  ProjectDescriptor _descriptor(String projectId) {
    return ProjectDescriptor(
      projectId: projectId,
      projectPath: '/managed/projects/$projectId',
      sourceCount: 2,
      stitchCount: 1,
      annotationCount: 0,
      documentWidth: 100,
      documentHeight: 100,
      canvasWidth: 100,
      canvasHeight: 180,
      schemaVersion: '3',
      engineVersion: '1.0.0',
      compositionMode: CompositionMode.smartVertical,
      floatingControlMode: FloatingControlMode.removeRepeated,
      sources: [
        ProjectSourceDescriptor(
          sourceId: 'source-$projectId',
          thumbnailPath: '/managed/projects/$projectId/thumbnails/first.png',
          width: 100,
          height: 100,
          sourcePlatform: 'linux',
        ),
      ],
      joins: const [],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
