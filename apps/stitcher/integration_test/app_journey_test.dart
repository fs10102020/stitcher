import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart' show kPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/export/export_screen.dart';
import 'package:stitcher/main.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_desktop/stitcher_desktop.dart';

const _fixtureDirectoryName = 'ordinary-scrolls';
const _fixturePair = ['01.png', '02.png', '03.png'];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'real engine journey: import, analyze, seam nudge, redact, crop, reorder, export, reopen',
    (tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final temp = await Directory.systemTemp.createTemp('stitcher-e2e-');
      addTearDown(() async {
        try {
          await temp.delete(recursive: true);
        } catch (_) {
          // Best-effort cleanup; the OS reaps abandoned temp trees.
        }
      });
      final documents = Directory(p.join(temp.path, 'documents'));
      final exports = Directory(p.join(temp.path, 'exports'))..createSync();
      final sources = Directory(p.join(temp.path, 'sources'))..createSync();
      final platform = Platform.isWindows
          ? StitchPlatform.windows
          : StitchPlatform.linux;
      for (final name in _fixturePair) {
        final fixture = _locateFixture(name);
        File(fixture).copySync(p.join(sources.path, name));
      }

      final assets = [
        for (final (index, name) in _fixturePair.indexed)
          PlatformAsset(
            id: 'e2e-source-${index + 1}',
            displayName: name,
            localPath: p.join(sources.path, name),
            originalReference: p.join(sources.path, name),
            byteLength: File(p.join(sources.path, name)).lengthSync(),
            mimeType: 'image/png',
            sourcePlatform: platform,
          ),
      ];
      final exportPath = p.join(exports.path, 'stitch.png');
      final services = createDesktopPlatformServices(
        platform,
        documentsDirectory: () async => documents,
        exportDestinationService: _FixedDestination(exportPath),
      );

      await runStitcherApp(platformServices: services, startupAssets: assets);

      await _waitFor(tester, find.byKey(const Key('onboarding-skip')));
      await tester.tap(find.byKey(const Key('onboarding-skip')));

      // The startup file-open import opens the import screen with all
      // fixture images preselected.
      await _waitFor(
        tester,
        find.byKey(const Key('manual-import-create-project')),
      );
      expect(find.text('01.png'), findsOneWidget);
      expect(find.text('03.png'), findsOneWidget);

      // Creating the project runs real Rust analysis; the composer appears
      // only after the succeeded terminal event.
      await tester.tap(find.byKey(const Key('manual-import-create-project')));
      await _waitFor(
        tester,
        find.byKey(const Key('composer-toolbar-seams')),
        timeout: const Duration(minutes: 3),
      );
      final projectDirectories = Directory(
        p.join(documents.path, 'projects'),
      ).listSync().whereType<Directory>().toList();
      expect(projectDirectories, hasLength(1));
      final projectId = p.basename(projectDirectories.single.path);
      final projectJsonPath = p.join(
        projectDirectories.single.path,
        'project.json',
      );

      Map<String, dynamic> readProjectJson() =>
          jsonDecode(File(projectJsonPath).readAsStringSync())
              as Map<String, dynamic>;

      // --- Seam nudge and persistence --------------------------------
      await tester.tap(find.byKey(const Key('composer-toolbar-seams')));
      await _waitFor(tester, find.byKey(const Key('seam-preview-canvas')));
      await _waitFor(tester, find.byKey(const Key('accept-join')));
      await _waitForJson(
        tester,
        readProjectJson,
        (json) => (json['stitches'] as List<dynamic>).isNotEmpty,
        reason: 'analyzed joins must be persisted before nudging',
      );
      final analyzed = readProjectJson();
      final sourceIdsByName = <String, String>{
        for (final source
            in (analyzed['sources'] as List<dynamic>)
                .cast<Map<String, dynamic>>())
          p.basename(source['originalReference'] as String):
              source['id'] as String,
      };
      final nudgedStitch = (analyzed['stitches'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .singleWhere(
            (stitch) =>
                stitch['aboveSourceId'] == sourceIdsByName['01.png'] &&
                stitch['belowSourceId'] == sourceIdsByName['02.png'],
          );
      final nudgedJoinId = nudgedStitch['id'] as String;

      // Nudge the selected join down one pixel through the visible UI and the
      // real Rust updateSeamConfirmed path.
      final downButton = find.byKey(const Key('seam-nudge:0:1:1'));
      await _scrollTo(tester, downButton, scrollDelta: 120);
      await tester.tap(downButton);

      // The authoritative proof is the persisted document. Stitch offsets are
      // stored as the `manualOffsetAdjustment` tuple in project.json; the
      // bridge's `manualOffsetY` field is descriptor-only metadata.
      await _waitForJson(
        tester,
        readProjectJson,
        (json) => _manualOffsetFor(json, nudgedJoinId).$2 == 1,
        reason: 'the UI nudge must persist the selected join through Rust',
      );
      // Saving rebuilds the controls while retaining the lower scroll offset,
      // so move upward to remount the label above the nudge pad.
      final offsetLabel = find.byKey(const Key('seam-offset-label'));
      await _scrollTo(tester, offsetLabel, scrollDelta: -120);
      expect(tester.widget<Text>(offsetLabel).data, 'Offset: +0, +1 px');

      // Leave and re-enter the seam editor; the manual offset must have
      // been persisted into the project document.
      await tester.pageBack();
      await _waitUntilGone(
        tester,
        find.byKey(const Key('seam-preview-canvas')),
      );
      await tester.tap(find.byKey(const Key('composer-toolbar-seams')));
      await _waitFor(tester, find.byKey(const Key('seam-preview-canvas')));
      await _scrollTo(tester, offsetLabel, scrollDelta: 120);
      expect(tester.widget<Text>(offsetLabel).data, 'Offset: +0, +1 px');
      expect(_manualOffsetFor(readProjectJson(), nudgedJoinId), (0, 1));
      await tester.pageBack();
      await _waitUntilGone(
        tester,
        find.byKey(const Key('seam-preview-canvas')),
      );

      // --- Annotation and redaction ---------------------------------
      await tester.tap(find.byKey(const Key('composer-toolbar-annotate')));
      await _waitFor(tester, find.byKey(const Key('annotation-canvas')));
      final redactionTool = find.byKey(
        const Key('annotation-tool:solidRedaction'),
      );
      await tester.ensureVisible(redactionTool);
      await tester.pump();
      await tester.tap(redactionTool);
      await tester.pump();
      final toolSemantics = find.ancestor(
        of: redactionTool,
        matching: find.byType(Semantics),
      );
      expect(
        tester
            .widgetList<Semantics>(toolSemantics)
            .any((widget) => widget.properties.selected == true),
        isTrue,
        reason: 'the redaction tool must be selected before drawing',
      );

      // Draw wholly inside the actual fitted canvas. Long screenshots can
      // produce a very narrow canvas, so fixed pixel deltas are unreliable.
      final annotationCanvas = find.byKey(const Key('annotation-canvas'));
      final canvasRect = tester.getRect(annotationCanvas);
      final origin = Offset(
        canvasRect.left + canvasRect.width * 0.25,
        canvasRect.top + canvasRect.height * 0.25,
      );
      await tester.dragFrom(
        origin,
        Offset(canvasRect.width * 0.5, canvasRect.height * 0.25),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('annotation-properties-toggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('annotation-delete')),
        findsOneWidget,
        reason: 'drawing must create and select one editable redaction',
      );
      await tester.tap(find.byKey(const Key('annotation-save')));
      await _waitForJson(
        tester,
        readProjectJson,
        (json) => (json['annotations'] as List<dynamic>).length == 1,
        reason: 'the redaction must be saved to project.json',
      );
      final annotated = readProjectJson();
      expect(
        (annotated['annotations'] as List<dynamic>).length,
        1,
        reason: 'the redaction must be persisted by Rust',
      );
      final annotation =
          (annotated['annotations'] as List<dynamic>).first
              as Map<String, dynamic>;
      expect(annotation['annotationType'], 'solidRedaction');
      expect(annotation['style']['opacity'], 1.0);
      // The save-success SnackBar follows the route through the shared
      // ScaffoldMessenger and otherwise intercepts the composer's bottom
      // toolbar immediately after navigation.
      await _waitFor(
        tester,
        find.byType(SnackBar),
        timeout: const Duration(seconds: 10),
      );
      await _waitUntilGone(
        tester,
        find.byType(SnackBar),
        timeout: const Duration(seconds: 10),
      );
      await tester.pageBack();
      await _waitUntilGone(tester, find.byKey(const Key('annotation-canvas')));

      // --- Crop -----------------------------------------------------
      await tester.tap(find.byKey(const Key('composer-toolbar-crop')));
      await _waitFor(tester, find.byKey(const Key('crop-apply')));
      int cropFieldValue(Key key) =>
          int.parse(tester.widget<TextField>(find.byKey(key)).controller!.text);
      final canvasWidth = cropFieldValue(const Key('crop-width'));
      final canvasHeight = cropFieldValue(const Key('crop-height'));
      expect(canvasWidth, greaterThan(1));
      expect(canvasHeight, greaterThan(1));
      final sourceDocuments = (analyzed['sources'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      final smallestSourceWidth = sourceDocuments
          .map((source) => source['width'] as int)
          .reduce((left, right) => left < right ? left : right);
      final smallestSourceHeight = sourceDocuments
          .map((source) => source['height'] as int)
          .reduce((left, right) => left < right ? left : right);
      final expectedCrop = (
        x: 1,
        y: 1,
        width: smallestSourceWidth ~/ 2,
        height: smallestSourceHeight ~/ 2,
      );
      await tester.enterText(
        find.byKey(const Key('crop-x')),
        '${expectedCrop.x}',
      );
      await tester.enterText(
        find.byKey(const Key('crop-y')),
        '${expectedCrop.y}',
      );
      await tester.enterText(
        find.byKey(const Key('crop-width')),
        '${expectedCrop.width}',
      );
      await tester.enterText(
        find.byKey(const Key('crop-height')),
        '${expectedCrop.height}',
      );
      await tester.tap(find.byKey(const Key('crop-apply')));
      await _waitUntilGone(tester, find.byKey(const Key('crop-apply')));
      await _waitFor(tester, find.byKey(const Key('composer-toolbar-seams')));
      final cropped = readProjectJson();
      final crop = cropped['crop'] as Map<String, dynamic>;
      expect(crop['x'], expectedCrop.x);
      expect(crop['y'], expectedCrop.y);
      expect(crop['width'], expectedCrop.width);
      expect(crop['height'], expectedCrop.height);

      // --- Reorder --------------------------------------------------
      await tester.tap(find.byKey(const Key('composer-source-order')));
      await _waitFor(tester, find.byKey(const Key('source-order-save')));
      final firstSourceTile = find.byKey(ValueKey(sourceIdsByName['01.png']!));
      final lastSourceTile = find.byKey(ValueKey(sourceIdsByName['03.png']!));
      final lastSourceHandle = find.byWidgetPredicate(
        (widget) => widget is ReorderableDragStartListener && widget.index == 2,
        description: 'desktop reorder handle for source index 2',
      );
      await _dragTo(
        tester,
        lastSourceHandle,
        tester.getCenter(firstSourceTile),
      );
      expect(
        tester.getTopLeft(lastSourceTile).dy,
        lessThan(tester.getTopLeft(firstSourceTile).dy),
        reason: 'the reorder dialog must visibly move source 03 to the top',
      );
      await tester.tap(find.byKey(const Key('source-order-save')));
      await _waitUntilGone(tester, find.byKey(const Key('source-order-save')));
      await _waitForJson(
        tester,
        readProjectJson,
        (json) => _sourceNames(json).join(',') == '03.png,01.png,02.png',
        reason: 'the reordered source list must be saved before reanalysis',
        timeout: const Duration(minutes: 3),
      );
      await _waitForSourceOrderReady(tester);
      final reordered = readProjectJson();
      final orderedSources = _sourceNames(reordered);
      expect(orderedSources, [
        '03.png',
        '01.png',
        '02.png',
      ], reason: 'the reordered document order must persist');
      expect(
        _manualOffsetFor(reordered, nudgedJoinId),
        (0, 1),
        reason: 'reanalysis must preserve the manually nudged surviving join',
      );
      expect(
        reordered['crop'],
        isNull,
        reason: 'reordering must not silently apply old document coordinates',
      );
      await _waitFor(
        tester,
        find.byType(SnackBar),
        timeout: const Duration(seconds: 10),
      );
      await _waitUntilGone(
        tester,
        find.byType(SnackBar),
        timeout: const Duration(seconds: 10),
      );

      // An arbitrary source order can legitimately invalidate smart joins.
      // Select explicit plain stacking rather than overriding an unrelated
      // seam merely to force export through.
      await tester.tap(find.byKey(const Key('composer-mode-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('composer-mode-vertical')));
      await _waitForJson(
        tester,
        readProjectJson,
        (json) => json['compositionMode'] == 'vertical',
        reason: 'plain vertical composition must persist after reordering',
      );
      await tester.pump(const Duration(milliseconds: 400));

      // Reapply a bounded crop against the new document ordering; this crop,
      // unlike the stale pre-reorder coordinates, must survive reopen.
      await _applyCrop(tester, expectedCrop);
      await _waitForJson(
        tester,
        readProjectJson,
        (json) => _cropMatches(json, expectedCrop),
        reason: 'the post-reorder crop must persist',
      );

      // --- Final export, close, and reopen ---------------------------
      await tester.tap(find.byKey(const Key('composer-toolbar-export')));
      await _waitFor(tester, find.byKey(const Key('export-scroll')));
      final exportButton = find.byKey(const Key('export-button'));
      await tester.dragUntilVisible(
        exportButton,
        find.byKey(const Key('export-scroll')),
        const Offset(0, -300),
      );
      // dragUntilVisible stops as soon as a lazy child is mounted, which can
      // still leave its center under the bottom edge of the route.
      await tester.ensureVisible(exportButton);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<FilledButton>(exportButton).onPressed, isNotNull);
      final exportContainer = ProviderScope.containerOf(
        tester.element(exportButton),
      );
      await tester.tap(exportButton);
      await tester.pump(const Duration(seconds: 1));
      final exportState = exportContainer.read(exportControllerProvider);
      final globalOperation = exportContainer.read(processingOperationProvider);
      expect(
        exportState.operation.phase,
        isNot(OperationPhase.idle),
        reason:
            'export tap must start an operation; export busy=${exportState.busy}, '
            'global phase=${globalOperation.phase}, '
            'global operationId=${globalOperation.operationId}',
      );
      await _waitForExportTerminal(tester);
      final exported = File(exportPath);
      expect(
        exported.existsSync(),
        isTrue,
        reason: 'the exported PNG must exist on disk',
      );
      expect(exported.lengthSync(), greaterThan(8));
      expect(
        _readPrefix(exported, 8),
        [137, 80, 78, 71, 13, 10, 26, 10],
        reason: 'the durable export must be a real PNG, not an empty artifact',
      );

      // Close the project and reopen it from the recent-projects browser;
      // every mutation must survive the reload.
      await tester.pageBack();
      await _waitUntilGone(tester, find.byKey(const Key('export-scroll')));
      await tester.pageBack();
      await _waitUntilGone(
        tester,
        find.byKey(const Key('composer-toolbar-export')),
      );
      // At compact sizes (< 1024 px), HomeShell may auto-switch to Recent if
      // the host's Screenshots folder contains confident screenshot groups.
      // Explicitly select Projects so ProjectBrowserScreen is active before
      // reopening the project.
      await _waitFor(
        tester,
        find.byWidgetPredicate(
          (widget) => widget is NavigationBar || widget is NavigationRail,
        ),
      );
      final projectsNav = find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Projects'),
      );
      final projectsRail = find.descendant(
        of: find.byType(NavigationRail),
        matching: find.text('Projects'),
      );
      if (projectsNav.evaluate().isNotEmpty) {
        await tester.tap(projectsNav);
      } else if (projectsRail.evaluate().isNotEmpty) {
        await tester.tap(projectsRail);
      }
      await tester.pump(const Duration(milliseconds: 200));
      await _waitFor(tester, find.byKey(const ValueKey('Projects')));
      final projectTile = find.byKey(Key('project-browser-project:$projectId'));
      await _waitFor(tester, projectTile);
      await tester.tap(projectTile);
      await _waitFor(tester, find.byKey(const Key('composer-toolbar-seams')));
      expect(find.byKey(const Key('composer-toolbar-export')), findsOneWidget);
      expect(find.text('3 sources'), findsOneWidget);

      // Reopen the seam editor on the reloaded project: the nudged offset
      // and the accepted join must still be there.
      await tester.tap(find.byKey(const Key('composer-toolbar-seams')));
      await _waitFor(tester, find.byKey(const Key('seam-preview-canvas')));
      await _selectSeamJoin(tester, nudgedJoinId);
      await _scrollTo(tester, offsetLabel, scrollDelta: 120);
      expect(tester.widget<Text>(offsetLabel).data, 'Offset: +0, +1 px');
      final reloaded = readProjectJson();
      expect((reloaded['annotations'] as List<dynamic>).length, 1);
      expect(reloaded['crop'], {
        'x': expectedCrop.x,
        'y': expectedCrop.y,
        'width': expectedCrop.width,
        'height': expectedCrop.height,
      });
      expect(_manualOffsetFor(reloaded, nudgedJoinId), (0, 1));
      expect(reloaded['compositionMode'], 'vertical');
      expect(_sourceNames(reloaded), ['03.png', '01.png', '02.png']);
    },
    timeout: const Timeout(Duration(minutes: 8)),
  );
}

class _FixedDestination implements ExportDestinationService {
  final String path;

  const _FixedDestination(this.path);

  @override
  Future<String?> selectExportPath({
    required String suggestedName,
    required String extension,
  }) async {
    return path;
  }

  @override
  Future<String> finalizeEngineOutput(String sourcePath) {
    return Future<String>.error(
      const PlatformServiceException(
        code: 'e2e_finalization_unsupported',
        message: 'Desktop exports do not use platform finalization.',
      ),
    );
  }
}

/// Resolves a fixture image from the repository root regardless of the test
/// working directory.
String _locateFixture(String name) {
  var directory = Directory.current;
  while (true) {
    final candidate = p.join(
      directory.path,
      'fixtures',
      _fixtureDirectoryName,
      'light',
      name,
    );
    if (File(candidate).existsSync()) return candidate;
    final parent = directory.parent;
    if (parent.path == directory.path) {
      throw StateError('Could not locate fixture fixtures/$name');
    }
    directory = parent;
  }
}

Future<void> _applyCrop(
  WidgetTester tester,
  ({int x, int y, int width, int height}) crop,
) async {
  await tester.tap(find.byKey(const Key('composer-toolbar-crop')));
  await _waitFor(tester, find.byKey(const Key('crop-apply')));
  await tester.enterText(find.byKey(const Key('crop-x')), '${crop.x}');
  await tester.enterText(find.byKey(const Key('crop-y')), '${crop.y}');
  await tester.enterText(find.byKey(const Key('crop-width')), '${crop.width}');
  await tester.enterText(
    find.byKey(const Key('crop-height')),
    '${crop.height}',
  );
  await tester.tap(find.byKey(const Key('crop-apply')));
  await _waitUntilGone(tester, find.byKey(const Key('crop-apply')));
}

bool _cropMatches(
  Map<String, dynamic> project,
  ({int x, int y, int width, int height}) expected,
) {
  final crop = project['crop'];
  return crop is Map<String, dynamic> &&
      crop['x'] == expected.x &&
      crop['y'] == expected.y &&
      crop['width'] == expected.width &&
      crop['height'] == expected.height;
}

(int, int) _manualOffsetFor(Map<String, dynamic> project, String joinId) {
  final stitch = (project['stitches'] as List<dynamic>)
      .cast<Map<String, dynamic>>()
      .singleWhere((candidate) => candidate['id'] == joinId);
  final adjustment = stitch['manualOffsetAdjustment'] as List<dynamic>;
  return ((adjustment[0] as num).toInt(), (adjustment[1] as num).toInt());
}

List<String> _sourceNames(Map<String, dynamic> project) => [
  for (final source
      in (project['sources'] as List<dynamic>).cast<Map<String, dynamic>>())
    p.basename(source['originalReference'] as String),
];

List<int> _readPrefix(File file, int length) {
  final input = file.openSync();
  try {
    return input.readSync(length);
  } finally {
    input.closeSync();
  }
}

/// Scrolls the keyed seam-editor controls toward [finder] until the lazily
/// built target is fully on screen.
Future<void> _scrollTo(
  WidgetTester tester,
  Finder finder, {
  required double scrollDelta,
}) async {
  final controls = find.descendant(
    of: find.byKey(const Key('seam-controls-scroll')),
    matching: find.byType(Scrollable),
  );
  await tester.scrollUntilVisible(
    finder,
    scrollDelta,
    scrollable: controls.first,
    maxScrolls: 120,
  );
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _selectSeamJoin(WidgetTester tester, String joinId) async {
  final selector = find.byKey(const Key('seam-join-selector'));
  await _scrollTo(tester, selector, scrollDelta: -120);
  await tester.tap(selector);
  await tester.pumpAndSettle();
  final option = find.byKey(Key('seam-join-option:$joinId'));
  await _waitFor(tester, option);
  await tester.ensureVisible(option.last);
  await tester.pump();
  await tester.tap(option.last);
  await tester.pumpAndSettle();
}

Future<void> _dragTo(WidgetTester tester, Finder finder, Offset target) async {
  final start = tester.getCenter(finder);
  final gesture = await tester.startGesture(start);
  // Match Flutter's own ReorderableListView tests: allow the immediate
  // multi-drag recognizer to win the gesture arena before moving.
  await tester.pump(kPressTimeout);
  for (var step = 1; step <= 8; step++) {
    await gesture.moveTo(Offset.lerp(start, target, step / 8)!);
    await tester.pump(const Duration(milliseconds: 80));
  }
  await gesture.up();
  await tester.pumpAndSettle();
}

Future<void> _waitForExportTerminal(
  WidgetTester tester, {
  Duration timeout = const Duration(seconds: 90),
}) async {
  final completed = find.byKey(const Key('export-completed'));
  final failed = find.byKey(const Key('export-operation:failed'));
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (completed.evaluate().isNotEmpty) return;
    final container = ProviderScope.containerOf(
      tester.element(find.byKey(const Key('export-scroll'))),
    );
    final state = container.read(exportControllerProvider);
    if (failed.evaluate().isNotEmpty ||
        state.operation.phase == OperationPhase.failed) {
      final messages = [
        for (final text in tester.widgetList<Text>(find.byType(Text)))
          if (text.data case final String value when value.isNotEmpty) value,
      ];
      fail(
        'Export failed before completion: code=${state.errorCode}, '
        'message=${state.errorMessage}, visible messages: $messages',
      );
    }
  }
  final container = ProviderScope.containerOf(
    tester.element(find.byKey(const Key('export-scroll'))),
  );
  final state = container.read(exportControllerProvider);
  final global = container.read(processingOperationProvider);
  fail(
    'Timed out after $timeout waiting for export completion: '
    'phase=${state.operation.phase}, progress=${state.operation.progress}, '
    'message=${state.operation.message}, busy=${state.busy}, '
    'errorCode=${state.errorCode}, error=${state.errorMessage}, '
    'globalPhase=${global.phase}, globalId=${global.operationId}',
  );
}

Future<void> _waitForSourceOrderReady(
  WidgetTester tester, {
  Duration timeout = const Duration(minutes: 3),
}) async {
  final sourceOrder = find.byKey(const Key('composer-source-order'));
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (sourceOrder.evaluate().isNotEmpty &&
        tester.widget<ListTile>(sourceOrder).enabled) {
      return;
    }
  }
  fail('Timed out after $timeout waiting for reorder analysis to complete');
}

/// Polls [read] until [matches] returns true, bounding the wait so Rust
/// persistence failures fail with a useful reason instead of a raw timeout.
Future<void> _waitForJson(
  WidgetTester tester,
  Map<String, dynamic> Function() read,
  bool Function(Map<String, dynamic>) matches, {
  required String reason,
  Duration timeout = const Duration(seconds: 90),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (matches(read())) return;
  }
  fail('Timed out after $timeout: $reason');
}

Future<void> _waitFor(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 90),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (finder.evaluate().isNotEmpty) return;
  }
  fail('Timed out after $timeout waiting for $finder');
}

Future<void> _waitUntilGone(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (finder.evaluate().isEmpty) {
      // A route's lazy body can disappear before the outgoing transition
      // stops absorbing pointers over the underlying screen.
      await tester.pump(const Duration(milliseconds: 400));
      return;
    }
  }
  fail('Timed out after $timeout waiting for $finder to disappear');
}
