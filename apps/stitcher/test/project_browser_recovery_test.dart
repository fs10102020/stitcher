import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/bridge/stitch_engine_gateway.dart';
import 'package:stitcher/features/project_browser/project_browser_screen.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test('deletion rejects a path that differs from managed storage', () async {
    const projectId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    final gateway = FrbStitchEngineGateway(
      _ManagedProjectStorage(
        resolvedPath: '/managed/projects/../outside/$projectId',
        managedPath: '/managed/projects/$projectId',
      ),
    );

    await expectLater(
      gateway.resolveManagedProjectPathForTesting(projectId),
      throwsA(
        isA<StitchEngineException>()
            .having((error) => error.code, 'code', 'project_path_escape')
            .having((error) => error.recoverable, 'recoverable', isTrue),
      ),
    );
  });

  test(
    'deletion rejects a missing managed project before Rust is called',
    () async {
      const projectId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
      final gateway = FrbStitchEngineGateway(
        _ManagedProjectStorage(
          resolvedPath: '/managed/projects/$projectId',
          managedPath: null,
        ),
      );

      await expectLater(
        gateway.resolveManagedProjectPathForTesting(projectId),
        throwsA(
          isA<StitchEngineException>()
              .having((error) => error.code, 'code', 'project_not_found')
              .having((error) => error.recoverable, 'recoverable', isTrue),
        ),
      );
    },
  );

  testWidgets('newer project schema never invokes automatic recovery', (
    tester,
  ) async {
    final gateway = _ProjectLoadGateway(
      loadError: const StitchEngineException(
        code: 'projectSchemaTooNew',
        message: 'This project was created by a newer Stitcher version.',
        // The browser must gate by the explicit corruption/missing codes even
        // if a faulty bridge were to mark this error recoverable.
        recoverable: true,
      ),
    );
    await _pumpProjectBrowser(tester, gateway);

    await tester.tap(find.text(_project.displayName));
    await tester.pumpAndSettle();

    expect(gateway.loadCalls, 1);
    expect(gateway.recoveryCalls, 0);
    expect(
      find.text('This project was created by a newer Stitcher version.'),
      findsOneWidget,
    );
  });

  testWidgets('corrupt primary invokes explicitly recoverable backup policy', (
    tester,
  ) async {
    final gateway = _ProjectLoadGateway(
      loadError: const StitchEngineException(
        code: 'projectPrimaryCorrupt',
        message: 'The primary project document is corrupt.',
        recoverable: true,
      ),
    );
    await _pumpProjectBrowser(tester, gateway);

    await tester.tap(find.text(_project.displayName));
    await tester.pumpAndSettle();

    expect(gateway.loadCalls, 1);
    expect(gateway.recoveryCalls, 1);
  });

  testWidgets(
    'project deletion requires confirmation and removes its index row',
    (tester) async {
      final gateway = _ProjectLoadGateway(
        loadError: const StitchEngineException(
          code: 'projectPrimaryMissing',
          message: 'The primary project document is missing.',
          recoverable: true,
        ),
      );
      final container = await _pumpProjectBrowser(tester, gateway);

      await tester.tap(
        find.byKey(Key('project-browser-delete:${_project.id}')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Delete project?'), findsOneWidget);
      expect(gateway.deleteCalls, 0);

      await tester.tap(find.byKey(const Key('project-browser-delete-cancel')));
      await tester.pumpAndSettle();
      expect(gateway.deleteCalls, 0);
      expect(container.read(projectListProvider), hasLength(1));

      await tester.tap(
        find.byKey(Key('project-browser-delete:${_project.id}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('project-browser-delete-confirm')));
      await tester.pumpAndSettle();

      expect(gateway.deleteCalls, 1);
      expect(container.read(projectListProvider), isEmpty);
      expect(find.text(_project.displayName), findsNothing);
    },
  );

  testWidgets('project deletion failure remains visible in the browser', (
    tester,
  ) async {
    final gateway = _ProjectLoadGateway(
      loadError: const StitchEngineException(
        code: 'projectPrimaryMissing',
        message: 'The primary project document is missing.',
        recoverable: true,
      ),
      deleteError: const StitchEngineException(
        code: 'projectDeleteFailed',
        message: 'The managed project could not be removed.',
      ),
    );
    final container = await _pumpProjectBrowser(tester, gateway);

    await tester.tap(find.byKey(Key('project-browser-delete:${_project.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('project-browser-delete-confirm')));
    await tester.pumpAndSettle();

    expect(gateway.deleteCalls, 1);
    expect(find.text('Project deletion failed'), findsOneWidget);
    expect(
      find.text('The managed project could not be removed.'),
      findsOneWidget,
    );
    expect(container.read(projectListProvider), hasLength(1));
  });
}

final _project = ProjectSummary(
  id: 'project-id',
  displayName: 'Conversation',
  projectPath: '/projects/project-id',
  lastOpenedAtUtc: DateTime.utc(2026, 7, 27),
  sourceCount: 2,
);

Future<ProviderContainer> _pumpProjectBrowser(
  WidgetTester tester,
  _ProjectLoadGateway gateway,
) async {
  final container = ProviderContainer(
    overrides: [
      stitchEngineProvider.overrideWithValue(gateway),
      platformServicesProvider.overrideWithValue(
        PlatformServiceBundle.unsupported('Test'),
      ),
    ],
  );
  addTearDown(container.dispose);
  await container.read(projectListProvider.notifier).addOrReplace(_project);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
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
  await tester.pump();
  return container;
}

class _ProjectLoadGateway
    implements StitchEngineGateway {
  final StitchEngineException loadError;
  final Object? deleteError;
  int loadCalls = 0;
  int recoveryCalls = 0;
  int deleteCalls = 0;

  _ProjectLoadGateway({required this.loadError, this.deleteError});

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  String get availabilityMessage => 'Test engine ready.';

  @override
  Future<ProjectDescriptor> loadProject(String projectId) async {
    loadCalls += 1;
    throw loadError;
  }

  @override
  Future<ProjectDescriptor> recoverProject(String projectId) async {
    recoveryCalls += 1;
    throw const StitchEngineException(
      code: 'projectRecoveryFailed',
      message: 'No valid recovery document was found.',
    );
  }

  @override
  Future<void> deleteProject(String projectId) async {
    deleteCalls += 1;
    final error = deleteError;
    if (error != null) throw error;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ManagedProjectStorage implements ProjectStorageService {
  final String resolvedPath;
  final String? managedPath;

  _ManagedProjectStorage({
    required this.resolvedPath,
    required this.managedPath,
  });

  @override
  Future<String> allocateProjectDirectory() async => '/managed/projects/new';

  @override
  Future<String> projectDirectoryForId(String projectId) async => resolvedPath;

  @override
  Future<List<ManagedProjectDirectory>> listManagedProjectDirectories() async {
    final path = managedPath;
    if (path == null) return const [];
    return [
      ManagedProjectDirectory(
        projectId: path.split('/').last,
        path: path,
        lastModifiedAtUtc: DateTime.utc(2026, 7, 27),
        hasPrimaryDocument: true,
        hasRecoveryDocument: false,
      ),
    ];
  }
}
