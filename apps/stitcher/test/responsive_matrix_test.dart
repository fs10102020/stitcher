import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/home_shell.dart';
import 'package:stitcher/application/persistence/app_index_repository.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/composer/composer_screen.dart';
import 'package:stitcher/features/project_browser/project_browser_screen.dart';
import 'package:stitcher/features/seam_editor/seam_editor_screen.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

/// Responsive, accessibility, and pointer-kind matrix for the product layouts.
void main() {
  group('responsive layout matrix', () {
    testWidgets(
      'home shell uses bottom navigation below expanded width and rail at expanded width',
      (tester) async {
        addTearDown(tester.view.reset);
        final engine = _MatrixGateway();
        final services = _matrixServices();
        await _pumpHomeShell(tester, engine: engine, services: services);
        await tester.pumpAndSettle();

        for (final (width, expectsRail) in [
          (390.0, false),
          (800.0, false),
          (1280.0, true),
        ]) {
          _setLogicalSize(tester, Size(width, 800));
          await tester.pumpAndSettle();
          expect(
            find.byType(NavigationRail),
            expectsRail ? findsOneWidget : findsNothing,
            reason:
                'at $width the shell must ${expectsRail ? 'use' : 'hide'} the rail',
          );
          expect(
            find.byType(NavigationBar),
            expectsRail ? findsNothing : findsOneWidget,
            reason:
                'at $width the bottom bar must ${expectsRail ? 'hide' : 'show'}',
          );
          expect(
            find.byType(FloatingActionButton),
            expectsRail ? findsNothing : findsOneWidget,
            reason:
                'at $width desktop hides the redundant FAB while compact keeps it',
          );
          expect(
            find.byKey(const Key('home-new-project-action')),
            expectsRail ? findsOneWidget : findsNothing,
            reason:
                'at $width desktop exposes the single AppBar new-project action',
          );
        }
      },
    );

    testWidgets('composer keeps every primary action visible in both layouts', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      final engine = _MatrixGateway();
      final services = _matrixServices();
      final project = _project();

      for (final (width, expanded) in [
        (390.0, false),
        (800.0, false),
        (1280.0, true),
      ]) {
        _setLogicalSize(tester, Size(width, 800));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              platformServicesProvider.overrideWithValue(services),
              stitchEngineProvider.overrideWithValue(engine),
            ],
            child: MaterialApp(
              localizationsDelegates: _delegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ComposerScreen(project: project),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('composer-toolbar-seams')),
          findsOneWidget,
          reason: 'Seams must be visible at $width',
        );
        expect(
          find.byKey(const Key('composer-toolbar-annotate')),
          findsOneWidget,
          reason: 'Annotate must be visible at $width',
        );
        expect(
          find.byKey(const Key('composer-toolbar-crop')),
          findsOneWidget,
          reason: 'Crop must be visible at $width',
        );
        expect(
          find.byKey(const Key('composer-toolbar-export')),
          findsOneWidget,
          reason: 'Export must be visible at $width',
        );
        expect(
          find.byKey(const Key('composer-mode-menu')),
          expanded ? findsNothing : findsOneWidget,
          reason:
              'at $width compact uses the mode menu while expanded uses the inspector',
        );
      }
    });

    testWidgets('project browser switches to a grid on expanded widths', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      final engine = _MatrixGateway();
      final services = _matrixServices();
      final repository = AppIndexRepository.disabled();
      await repository.upsertRecentProject(
        ProjectSummary(
          id: 'browser-project',
          displayName: 'Browser test',
          projectPath: '/projects/browser-project',
          lastOpenedAtUtc: DateTime.utc(2026, 7, 21),
          sourceCount: 1,
        ),
      );

      for (final (width, expectsGrid) in [
        (390.0, false),
        (800.0, false),
        (1280.0, true),
      ]) {
        _setLogicalSize(tester, Size(width, 800));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              platformServicesProvider.overrideWithValue(services),
              stitchEngineProvider.overrideWithValue(engine),
              appIndexRepositoryProvider.overrideWithValue(repository),
            ],
            child: const MaterialApp(
              localizationsDelegates: _delegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ProjectBrowserScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byType(GridView),
          expectsGrid ? findsOneWidget : findsNothing,
          reason:
              'at $width the browser must ${expectsGrid ? 'use' : 'avoid'} a grid',
        );
      }
    });
  });

  group('accessibility matrix', () {
    testWidgets('composer toolbar actions are reachable by semantics label', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      final handle = tester.ensureSemantics();
      try {
        _setLogicalSize(tester, const Size(1280, 800));
        final engine = _MatrixGateway();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              platformServicesProvider.overrideWithValue(_matrixServices()),
              stitchEngineProvider.overrideWithValue(engine),
            ],
            child: MaterialApp(
              localizationsDelegates: _delegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ComposerScreen(project: _project()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        for (final label in ['Seams', 'Annotate', 'Crop', 'Export']) {
          expect(
            find.bySemanticsLabel(label),
            findsWidgets,
            reason: 'toolbar action $label must expose semantics',
          );
        }
      } finally {
        handle.dispose();
      }
    });
  });

  group('pointer-kind matrix', () {
    testWidgets('seam canvas edits with a mouse pointer kind', (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final engine = _MatrixGateway();
      await tester.binding.setSurfaceSize(const Size(1200, 800));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            platformServicesProvider.overrideWithValue(_matrixServices()),
            stitchEngineProvider.overrideWithValue(engine),
          ],
          child: MaterialApp(
            localizationsDelegates: _delegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SeamEditorScreen(project: _project()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final canvas = find.byKey(const Key('seam-preview-canvas'));
      expect(canvas, findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('edit-seam-path')));
      await tester.tap(find.byKey(const Key('edit-seam-path')));
      await tester.pump();
      final rect = tester.getRect(canvas);
      final gesture = await tester.startGesture(
        Offset(rect.left + 8, rect.top + rect.height * 0.3),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveTo(
        Offset(rect.left + rect.width * 0.4, rect.top + rect.height * 0.6),
      );
      await gesture.moveTo(
        Offset(rect.right - 8, rect.top + rect.height * 0.4),
      );
      await gesture.up();
      await tester.pumpAndSettle();

      expect(engine.drawnSeamPoints, isNotEmpty);
    });

    testWidgets('seam canvas edits with a touch pointer kind', (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final engine = _MatrixGateway();
      await tester.binding.setSurfaceSize(const Size(1200, 800));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            platformServicesProvider.overrideWithValue(_matrixServices()),
            stitchEngineProvider.overrideWithValue(engine),
          ],
          child: MaterialApp(
            localizationsDelegates: _delegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SeamEditorScreen(project: _project()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final canvas = find.byKey(const Key('seam-preview-canvas'));
      await tester.ensureVisible(find.byKey(const Key('edit-seam-path')));
      await tester.tap(find.byKey(const Key('edit-seam-path')));
      await tester.pump();
      final rect = tester.getRect(canvas);
      final gesture = await tester.startGesture(
        Offset(rect.left + 8, rect.top + rect.height * 0.3),
        kind: PointerDeviceKind.touch,
      );
      await gesture.moveTo(
        Offset(rect.left + rect.width * 0.4, rect.top + rect.height * 0.6),
      );
      await gesture.moveTo(
        Offset(rect.right - 8, rect.top + rect.height * 0.4),
      );
      await gesture.up();
      await tester.pumpAndSettle();

      expect(engine.drawnSeamPoints, isNotEmpty);
    });
  });
}

const _delegates = [
  AppLocalizations.delegate,
  GlobalMaterialLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
  GlobalCupertinoLocalizations.delegate,
];

void _setLogicalSize(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
}

ProjectSummary _project() => ProjectSummary(
  id: 'matrix-project',
  displayName: 'Matrix',
  projectPath: '/projects/matrix-project',
  lastOpenedAtUtc: DateTime.utc(2026, 7, 21),
  sourceCount: 1,
);

PlatformServiceBundle _matrixServices() => PlatformServiceBundle(
  platform: StitchPlatform.linux,
  platformLabel: 'Test Linux',
  capabilities: const {},
);

Future<void> _pumpHomeShell(
  WidgetTester tester, {
  required StitchEngineGateway engine,
  required PlatformServiceBundle services,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        platformServicesProvider.overrideWithValue(services),
        stitchEngineProvider.overrideWithValue(engine),
        appIndexRepositoryProvider.overrideWithValue(
          AppIndexRepository.disabled(),
        ),
      ],
      child: const MaterialApp(
        localizationsDelegates: _delegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeShell(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

class _MatrixGateway extends UnavailableStitchEngineGateway {
  _MatrixGateway() : super('test');

  final List<Offset> drawnSeamPoints = [];

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  String get availabilityMessage => 'Ready';

  @override
  Future<String> requestPreviewPath(
    String projectId, {
    int maxDimension = 4096,
    bool includeAnnotations = true,
    int? memoryBudgetMiB,
  }) => Future<String>.error(StateError('No fixture preview'));

  @override
  Future<ProjectDescriptor> loadProject(String projectId) async =>
      ProjectDescriptor(
        projectId: projectId,
        projectPath: '/projects/matrix-project',
        sourceCount: 1,
        stitchCount: 1,
        annotationCount: 0,
        documentWidth: 500,
        canvasWidth: 500,
        documentHeight: 900,
        canvasHeight: 900,
        schemaVersion: '5',
        engineVersion: 'test',
        compositionMode: CompositionMode.smartVertical,
        floatingControlMode: FloatingControlMode.removeRepeated,
        joins: [
          const JoinDescriptor(
            joinId: 'join-a',
            aboveSourceId: 'source-a',
            belowSourceId: 'source-b',
            status: JoinStatus.accepted,
            enabled: true,
            confidence: 0.94,
            offsetX: 0,
            offsetY: 300,
            manualOffsetX: 0,
            manualOffsetY: 0,
            floatingMasks: [],
            seamOrigin: 'auto',
          ),
        ],
        annotations: const [],
      );

  @override
  Future<SeamPreviewDescriptor> requestSelectedSeamPreview(
    String projectId,
    String seamId,
  ) async => const SeamPreviewDescriptor(
    path: '/tmp/matrix-seam-preview.png',
    cacheIdentity: 'matrix-seam',
    cachePath: '/tmp/matrix-seam-preview.png',
    width: 600,
    height: 400,
    viewport: PreviewViewport(x: 0, y: 0, width: 600, height: 400),
    overlap: PreviewViewport(x: 0, y: 0, width: 600, height: 400),
    seamPath: [],
    floatingMasks: [],
  );

  @override
  Future<ProjectDescriptor> updateSeam(
    String projectId,
    String seamId,
    SeamAdjustment adjustment,
  ) async {
    for (final point in adjustment.seamPath ?? const []) {
      drawnSeamPoints.add(Offset(point.$1, point.$2));
    }
    return ProjectDescriptor(
      projectId: projectId,
      projectPath: '/projects/matrix-project',
      sourceCount: 1,
      stitchCount: 1,
      annotationCount: 0,
      documentWidth: 500,
      canvasWidth: 500,
      documentHeight: 900,
      canvasHeight: 900,
      schemaVersion: '5',
      engineVersion: 'test',
      compositionMode: CompositionMode.smartVertical,
      floatingControlMode: FloatingControlMode.removeRepeated,
      joins: [
        JoinDescriptor(
          joinId: seamId,
          aboveSourceId: 'source-a',
          belowSourceId: 'source-b',
          status: JoinStatus.accepted,
          enabled: adjustment.enabled,
          confidence: 0.94,
          offsetX: 0,
          offsetY: 300,
          manualOffsetX: adjustment.offsetX,
          manualOffsetY: adjustment.offsetY,
          floatingMasks: adjustment.floatingMasks ?? const [],
          seamOrigin: 'manual',
          manualOverride: adjustment.manualOverride,
        ),
      ],
      annotations: const [],
    );
  }
}
