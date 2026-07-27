import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/project_browser/project_browser_screen.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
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
}

final _project = ProjectSummary(
  id: 'project-id',
  displayName: 'Conversation',
  projectPath: '/projects/project-id',
  lastOpenedAtUtc: DateTime.utc(2026, 7, 27),
  sourceCount: 2,
);

Future<void> _pumpProjectBrowser(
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
}

class _ProjectLoadGateway implements StitchEngineGateway {
  final StitchEngineException loadError;
  int loadCalls = 0;
  int recoveryCalls = 0;

  _ProjectLoadGateway({required this.loadError});

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  String get availabilityMessage => 'Test engine ready.';

  @override
  void registerProject(ProjectSummary project) {}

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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
