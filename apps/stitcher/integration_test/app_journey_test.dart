import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher/main.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_desktop/stitcher_desktop.dart';

const _fixtureDirectoryName = 'ordinary-scrolls';
const _fixturePair = ['01.png', '02.png'];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'real engine journey: import, analyze, seam edit, export, reopen',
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
            sourcePlatform: StitchPlatform.linux,
          ),
      ];
      final exportPath = p.join(exports.path, 'stitch.png');
      final services = createDesktopPlatformServices(
        StitchPlatform.linux,
        documentsDirectory: () async => documents,
        exportDestinationService: _FixedDestination(exportPath),
      );

      await runStitcherApp(platformServices: services, startupAssets: assets);

      await _waitFor(tester, find.byKey(const Key('onboarding-skip')));
      await tester.tap(find.byKey(const Key('onboarding-skip')));

      // The startup file-open import opens the import screen with both
      // fixture images preselected.
      await _waitFor(
        tester,
        find.byKey(const Key('manual-import-create-project')),
      );
      expect(find.text('01.png'), findsOneWidget);
      expect(find.text('02.png'), findsOneWidget);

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

      // Open the seam editor against the analyzed pair.
      await tester.tap(find.byKey(const Key('composer-toolbar-seams')));
      await _waitFor(tester, find.byKey(const Key('seam-preview-canvas')));
      await _waitFor(tester, find.byKey(const Key('accept-join')));
      await tester.pageBack();
      await _waitUntilGone(
        tester,
        find.byKey(const Key('seam-preview-canvas')),
      );
      await _waitFor(tester, find.byKey(const Key('composer-toolbar-export')));

      // Export to the deterministic destination and wait for durability.
      await tester.tap(find.byKey(const Key('composer-toolbar-export')));
      await _waitFor(tester, find.byKey(const Key('export-scroll')));
      await tester.dragUntilVisible(
        find.byKey(const Key('export-button')),
        find.byKey(const Key('export-scroll')),
        const Offset(0, -300),
      );
      await tester.tap(find.byKey(const Key('export-button')));
      await _waitFor(tester, find.byKey(const Key('export-completed')));
      expect(
        File(exportPath).existsSync(),
        isTrue,
        reason: 'the exported PNG must exist on disk',
      );

      // Close the project and reopen it from the recent-projects browser.
      await tester.pageBack();
      await _waitUntilGone(tester, find.byKey(const Key('export-scroll')));
      await _waitFor(tester, find.byKey(const Key('composer-toolbar-export')));
      await tester.pageBack();
      await _waitUntilGone(
        tester,
        find.byKey(const Key('composer-toolbar-export')),
      );
      final projectTile = find.byKey(Key('project-browser-project:$projectId'));
      await _waitFor(tester, projectTile);
      await tester.tap(projectTile);
      await _waitFor(tester, find.byKey(const Key('composer-toolbar-seams')));
      expect(find.byKey(const Key('composer-toolbar-export')), findsOneWidget);
    },
    timeout: const Timeout(Duration(minutes: 5)),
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
  Future<String> saveExport(String sourcePath, String destination) async {
    await File(sourcePath).copy(destination);
    return destination;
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
    if (finder.evaluate().isEmpty) return;
  }
  fail('Timed out after $timeout waiting for $finder to disappear');
}
