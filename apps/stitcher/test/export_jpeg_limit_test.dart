import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/export/export_screen.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';

void main() {
  testWidgets('JPEG dimension preflight offers explicit recommendations', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          stitchEngineProvider.overrideWithValue(_OversizedEngine()),
          exportFormatProvider.overrideWith((ref) => ExportFormat.jpeg),
        ],
        child: _LocalizedApp(project: _project),
      ),
    );
    await tester.pumpAndSettle();

    // The preflight banner appears before any export attempt.
    expect(find.text('Too wide for JPEG'), findsOneWidget);
    expect(find.text('Export as sliced PNGs'), findsOneWidget);
    expect(find.text('Export as PDF pages'), findsOneWidget);
    expect(find.text('Scale to a smaller size'), findsOneWidget);

    // Switching format clears the warning (JPEG-specific).
    await tester.tap(find.text('Export as PDF pages'));
    await tester.pumpAndSettle();
    expect(find.text('Too wide for JPEG'), findsNothing);
    expect(find.text('PDF'), findsWidgets);
  });

  testWidgets('JPEG recommendations survive a failed export attempt', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          stitchEngineProvider.overrideWithValue(_OversizedEngine()),
          exportFormatProvider.overrideWith((ref) => ExportFormat.jpeg),
        ],
        child: _LocalizedApp(project: _project),
      ),
    );
    await tester.pumpAndSettle();

    // The controller surfaces the terminal failure code as a typed error,
    // which keeps the recommendation visible even without a descriptor.
    final controller = ProviderScope.containerOf(
      tester.element(find.byType(ExportScreen)),
    ).read(exportControllerProvider.notifier);
    unawaited(
      controller.start(
        project: _project,
        format: ExportFormat.jpeg,
        engine: _OversizedEngine(),
        destinationService: null,
        strings: AppLocalizations.of(
          tester.element(find.byType(ExportScreen)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Too wide for JPEG'), findsOneWidget);
  });
}

final _project = ProjectSummary(
  id: 'oversized-project',
  displayName: 'tall stitch',
  projectPath: '/projects/tall',
  lastOpenedAtUtc: DateTime.utc(2026, 7, 21),
  sourceCount: 2,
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

/// Engine whose project descriptor reports an 80 000 px tall canvas, far
/// beyond the JPEG 65 535-pixel axis cap.
class _OversizedEngine extends UnavailableStitchEngineGateway {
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
      documentHeight: 80000,
      canvasWidth: 1080,
      canvasHeight: 80000,
      schemaVersion: '4',
      engineVersion: 'test',
      compositionMode: CompositionMode.smartVertical,
      floatingControlMode: FloatingControlMode.removeRepeated,
      joins: const [],
      savedExportFormat: ExportFormat.jpeg,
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
