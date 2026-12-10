import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/annotation_editor/annotation_editor_screen.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

Widget _wrapApp(Widget child) {
  return MaterialApp(
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: child,
  );
}

void main() {
  final project = ProjectSummary(
    id: 'annotation-project',
    displayName: 'Annotations',
    projectPath: '/projects/annotations',
    lastOpenedAtUtc: DateTime.utc(2026, 7, 21),
    sourceCount: 1,
  );

  testWidgets('rectangle gesture maps to document pixels and saves', (
    tester,
  ) async {
    final gateway = _AnnotationGateway();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [stitchEngineProvider.overrideWithValue(gateway)],
        child: _wrapApp(AnnotationEditorScreen(project: project)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.byTooltip('Rectangle'));
    await _drawAnnotation(tester, const Offset(80, 80), const Offset(180, 120));
    await tester.tap(find.byTooltip('Save annotations (Ctrl+S)'));
    await tester.pump();

    expect(gateway.savedJson, isNotNull);
    final saved = jsonDecode(gateway.savedJson!) as List<dynamic>;
    expect(saved, hasLength(1));
    final geometry = saved.single['geometry'] as Map<String, dynamic>;
    expect(geometry['x'], greaterThan(0));
    expect(geometry['width'], greaterThan(100));
    expect(saved.single['annotationType'], 'rectangle');
  });

  testWidgets('undo removes a newly created annotation before save', (
    tester,
  ) async {
    final gateway = _AnnotationGateway();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [stitchEngineProvider.overrideWithValue(gateway)],
        child: _wrapApp(AnnotationEditorScreen(project: project)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.byTooltip('Line'));
    final canvas = find.byKey(const Key('annotation-canvas'));
    final origin = tester.getTopLeft(canvas) + const Offset(80, 80);
    await tester.dragFrom(origin, origin + const Offset(160, 20));
    await tester.tap(find.byTooltip('Undo (Ctrl+Z)'));
    await tester.tap(find.byTooltip('Save annotations (Ctrl+S)'));
    await tester.pump();

    expect(jsonDecode(gateway.savedJson!), isEmpty);
  });

  testWidgets('text and watermark use editable content and schema styles', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    final gateway = _AnnotationGateway();
    await _pumpEditor(tester, project: project, gateway: gateway);

    await tester.tap(find.byTooltip('Text'));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('annotation-text-default-text')),
      'Release notes',
    );
    final fontSize = tester.widget<Slider>(
      find.byKey(const Key('annotation-font-size')),
    );
    fontSize.onChanged!(36);
    final opacity = tester.widget<Slider>(
      find.byKey(const Key('annotation-opacity')),
    );
    opacity.onChanged!(0.5);
    await tester.pump();
    await _drawAnnotation(tester, const Offset(80, 80), const Offset(220, 90));

    await tester.tap(find.byTooltip('Watermark'));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('annotation-text-default-watermark')),
      'Private draft',
    );
    await _drawAnnotation(
      tester,
      const Offset(100, 210),
      const Offset(260, 130),
    );
    await _save(tester);

    final saved = jsonDecode(gateway.savedJson!) as List<dynamic>;
    expect(saved, hasLength(2));
    expect(saved[0]['annotationType'], 'text');
    expect(saved[0]['text'], 'Release notes');
    expect(saved[0]['style']['fontSize'], 36);
    expect(saved[0]['style']['opacity'], 0.5);
    expect(saved[1]['annotationType'], 'watermark');
    expect(saved[1]['text'], 'Private draft');
  });

  testWidgets('rectangle exposes independent fill and stroke controls', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    final gateway = _AnnotationGateway();
    await _pumpEditor(tester, project: project, gateway: gateway);

    await tester.tap(find.byTooltip('Rectangle'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('annotation-fill-enabled')));
    // Two Blue tooltips exist: stroke color in toolbar and fill color in properties.
    // Use last to match the fill color button (built after the toolbar).
    await tester.tap(find.byTooltip('Blue').last);
    final stroke = tester.widget<Slider>(
      find.byKey(const Key('annotation-stroke-width')),
    );
    stroke.onChanged!(12);
    await tester.pump();
    await _drawAnnotation(tester, const Offset(70, 70), const Offset(200, 130));
    await _save(tester);

    final saved = jsonDecode(gateway.savedJson!) as List<dynamic>;
    expect(saved.single['style']['color'], '#f44336');
    expect(saved.single['style']['fillColor'], '#2196f3');
    expect(saved.single['style']['strokeWidth'], 12);
  });

  testWidgets('image overlay is copied into a project-relative asset path', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    // dart:io futures never complete inside the widget-test FakeAsync zone,
    // so every real file operation runs through tester.runAsync.
    late final Directory directory;
    final sourcePath =
        await tester.runAsync(() async {
              directory = await Directory.systemTemp.createTemp(
                'stitch-annotation-test-',
              );
              final source = File('${directory.path}/picked.png');
              await source.writeAsBytes(const [0x89, 0x50, 0x4e, 0x47]);
              return source.path;
            })
            as String;
    addTearDown(() => directory.delete(recursive: true));
    final importer = _ImageImportService(sourcePath);
    final temporaryAssets = _TemporaryAssets();
    final services = PlatformServiceBundle(
      platform: StitchPlatform.android,
      platformLabel: 'Test Android',
      capabilities: const {},
      importService: importer,
      temporaryAssetService: temporaryAssets,
    );
    final imageProject = ProjectSummary(
      id: project.id,
      displayName: project.displayName,
      projectPath: directory.path,
      lastOpenedAtUtc: project.lastOpenedAtUtc,
      sourceCount: project.sourceCount,
    );
    final gateway = _AnnotationGateway(projectPath: directory.path);
    await _pumpEditor(
      tester,
      project: imageProject,
      gateway: gateway,
      services: services,
    );

    // The pick handler copies the image with real file I/O, so drive the
    // interaction on the real event loop until the copy lands.
    await tester.runAsync(() async {
      await tester.tap(find.byTooltip('Image'));
      for (var attempt = 0; attempt < 200; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
        if (find
            .textContaining('Overlay asset: annotations/assets/')
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
    });
    expect(importer.pickCount, 1);
    expect(
      find.textContaining('Overlay asset: annotations/assets/'),
      findsOneWidget,
    );
    await _drawAnnotation(tester, const Offset(80, 80), const Offset(180, 140));
    await _save(tester);

    final saved = jsonDecode(gateway.savedJson!) as List<dynamic>;
    expect(saved.single['annotationType'], 'imageOverlay');
    final value = saved.single['text'] as String;
    expect(value, startsWith('image:annotations/assets/'));
    expect(value, isNot(contains(directory.path)));
    final relativePath = value.substring('image:'.length);
    final copiedExists =
        await tester.runAsync(
          () => File('${directory.path}/$relativePath').exists(),
        ) ??
        false;
    expect(copiedExists, isTrue);
    expect(temporaryAssets.released, [sourcePath]);
  });

  testWidgets('solid redaction emits the complete Rust style contract', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    final gateway = _AnnotationGateway();
    await _pumpEditor(tester, project: project, gateway: gateway);

    await tester.tap(find.byKey(const Key('annotation-tool:solidRedaction')));
    await tester.pump();
    final opacitySlider = tester.widget<Slider>(
      find.byKey(const Key('annotation-opacity')),
    );
    expect(
      opacitySlider.onChanged,
      isNull,
      reason: 'SolidRedaction must disable the shared opacity slider',
    );
    await _drawAnnotation(tester, const Offset(80, 80), const Offset(180, 120));
    await _save(tester);

    final saved = jsonDecode(gateway.savedJson!) as List<dynamic>;
    final redaction = saved.single as Map<String, dynamic>;
    expect(redaction['annotationType'], 'solidRedaction');
    final style = redaction['style'] as Map<String, dynamic>;
    expect(style['opacity'], 1.0);
    expect(style['blurRadius'], isA<num>());
    expect(style['pixelateBlockSize'], isA<num>());
  });

  testWidgets(
    'keyboard shortcuts drive undo, redo, delete, escape, save, and delete tooltip',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      final gateway = _AnnotationGateway();
      await _pumpEditor(tester, project: project, gateway: gateway);

      await tester.tap(find.byTooltip('Rectangle'));
      await _drawAnnotation(
        tester,
        const Offset(80, 80),
        const Offset(180, 120),
      );
      final deleteButton = tester.widget<IconButton>(
        find.byKey(const Key('annotation-delete')),
      );
      expect(deleteButton.tooltip, 'Delete selected annotation');

      // Move focus into AppScaffold so AnnotationEditorScreen Shortcuts receive keys.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      // Ctrl+S saves the drawn rectangle.
      await _sendControlKey(tester, LogicalKeyboardKey.keyS);
      expect(jsonDecode(gateway.savedJson!) as List<dynamic>, hasLength(1));

      // Ctrl+Z undoes creation.
      await _sendControlKey(tester, LogicalKeyboardKey.keyZ);
      await _sendControlKey(tester, LogicalKeyboardKey.keyS);
      expect(jsonDecode(gateway.savedJson!) as List<dynamic>, isEmpty);

      // Ctrl+Shift+Z redoes creation.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await _sendControlKey(tester, LogicalKeyboardKey.keyS);
      expect(jsonDecode(gateway.savedJson!) as List<dynamic>, hasLength(1));

      // Ctrl+Z then Ctrl+Y also redoes creation.
      await _sendControlKey(tester, LogicalKeyboardKey.keyZ);
      await _sendControlKey(tester, LogicalKeyboardKey.keyY);
      await _sendControlKey(tester, LogicalKeyboardKey.keyS);
      expect(jsonDecode(gateway.savedJson!) as List<dynamic>, hasLength(1));

      // Escape resets active tool to Select and clears selection.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AnnotationEditorScreen)),
      );
      expect(container.read(annotationToolProvider), AnnotationTool.none);
      expect(find.byKey(const Key('annotation-delete')), findsNothing);

      // Draw a second rectangle (auto-selected), then Delete removes only it.
      await tester.tap(find.byTooltip('Rectangle'));
      await _drawAnnotation(
        tester,
        const Offset(120, 220),
        const Offset(140, 90),
      );
      expect(find.byKey(const Key('annotation-delete')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pump();
      expect(find.byKey(const Key('annotation-delete')), findsNothing);
      await _sendControlKey(tester, LogicalKeyboardKey.keyS);
      expect(jsonDecode(gateway.savedJson!) as List<dynamic>, hasLength(1));
    },
  );

  testWidgets('blur and pixelate expose style-driven radius and block size', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    final gateway = _AnnotationGateway();
    await _pumpEditor(tester, project: project, gateway: gateway);

    await tester.tap(find.byTooltip('Blur'));
    await tester.pump();
    expect(find.byKey(const Key('annotation-blur-radius')), findsOneWidget);
    expect(find.byKey(const Key('annotation-block-size')), findsNothing);
    final blur = tester.widget<Slider>(
      find.byKey(const Key('annotation-blur-radius')),
    );
    blur.onChanged!(12);
    await tester.pump();
    await _drawAnnotation(tester, const Offset(80, 80), const Offset(180, 120));
    await _save(tester);

    final saved = jsonDecode(gateway.savedJson!) as List<dynamic>;
    expect(saved.single['annotationType'], 'blurRegion');
    expect(saved.single['style']['blurRadius'], 12);
    expect(saved.single['style']['pixelateBlockSize'], isA<num>());

    await tester.tap(find.byTooltip('Pixelate'));
    await tester.pump();
    final block = tester.widget<Slider>(
      find.byKey(const Key('annotation-block-size')),
    );
    block.onChanged!(24);
    await tester.pump();
    await _drawAnnotation(
      tester,
      const Offset(100, 160),
      const Offset(200, 220),
    );
    await _save(tester);

    final updated = jsonDecode(gateway.savedJson!) as List<dynamic>;
    final pixelate = updated.firstWhere(
      (entry) => entry['annotationType'] == 'pixelateRegion',
    );
    expect(pixelate['style']['pixelateBlockSize'], 24);
    final blurEntry = updated.firstWhere(
      (entry) => entry['annotationType'] == 'blurRegion',
    );
    expect(blurEntry['style']['blurRadius'], 12);
  });

  testWidgets('canvas is editable before the preview file is ready', (
    tester,
  ) async {
    final preview = Completer<String>();
    final gateway = _AnnotationGateway(preview: preview);
    await _pumpEditor(tester, project: project, gateway: gateway);

    expect(find.byKey(const Key('annotation-canvas')), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.byTooltip('Rectangle'));
    await _drawAnnotation(tester, const Offset(70, 70), const Offset(160, 100));
    await _save(tester);
    expect(jsonDecode(gateway.savedJson!), hasLength(1));

    preview.complete('/tmp/annotation-preview-does-not-exist.png');
    await tester.pump();
  });

  testWidgets(
    'annotation canvas golden uses the shared document fixture',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(240, 368));
      final fixtureRoot = Directory.current.path == '/'
          ? Directory.current.path
          : p.normalize(p.join(Directory.current.path, '..', '..', 'fixtures'));
      final manifest =
          jsonDecode(
                File(
                  p.join(fixtureRoot, 'annotations', 'manifest.json'),
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      final annotations = (manifest['annotations'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      final previewPath = p.join(
        fixtureRoot,
        'annotations',
        manifest['source'] as String,
      );
      late final Directory goldenProjectDirectory;
      await tester.runAsync(() async {
        goldenProjectDirectory = await Directory.systemTemp.createTemp(
          'stitch-annotation-golden-',
        );
        final overlay = File(
          p.join(fixtureRoot, 'annotations', manifest['overlay'] as String),
        );
        final managedOverlay = File(
          p.join(
            goldenProjectDirectory.path,
            'annotations',
            'assets',
            'overlay.png',
          ),
        );
        await managedOverlay.parent.create(recursive: true);
        await overlay.copy(managedOverlay.path);
      });
      addTearDown(() => goldenProjectDirectory.delete(recursive: true));
      final goldenProject = ProjectSummary(
        id: project.id,
        displayName: project.displayName,
        projectPath: goldenProjectDirectory.path,
        lastOpenedAtUtc: project.lastOpenedAtUtc,
        sourceCount: project.sourceCount,
      );
      final descriptor = ProjectDescriptor(
        projectId: project.id,
        projectPath: goldenProjectDirectory.path,
        sourceCount: 1,
        stitchCount: 0,
        annotationCount: annotations.length,
        documentWidth: 96,
        documentHeight: 160,
        canvasWidth: 96,
        canvasHeight: 160,
        schemaVersion: '1',
        engineVersion: 'annotation-golden',
        compositionMode: CompositionMode.vertical,
        floatingControlMode: FloatingControlMode.removeRepeated,
        joins: const [],
        annotations: annotations,
      );
      final gateway = _AnnotationGateway(
        descriptor: descriptor,
        previewPath: previewPath,
      );
      await _pumpEditor(
        tester,
        project: goldenProject,
        gateway: gateway,
        previewImageProvider: MemoryImage(File(previewPath).readAsBytesSync()),
      );
      await _waitForRenderedCanvasImages(tester);
      expect(File(previewPath).existsSync(), isTrue);
      expect(find.byType(Image), findsAtLeastNWidgets(1));

      await expectLater(
        find.byKey(const Key('annotation-canvas-render')),
        matchesGoldenFile('goldens/annotation_editor_fixture.png'),
      );
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      await tester.pumpAndSettle();
      await _waitForRenderedCanvasImages(tester);
      await expectLater(
        find.byKey(const Key('annotation-canvas-render')),
        matchesGoldenFile('goldens/annotation_editor_fixture_expanded.png'),
      );

      final croppedDescriptor = ProjectDescriptor(
        projectId: project.id,
        projectPath: goldenProjectDirectory.path,
        sourceCount: 1,
        stitchCount: 0,
        annotationCount: annotations.length,
        documentWidth: 96,
        documentHeight: 160,
        canvasWidth: 72,
        canvasHeight: 120,
        schemaVersion: '1',
        engineVersion: 'annotation-golden-crop',
        compositionMode: CompositionMode.vertical,
        floatingControlMode: FloatingControlMode.removeRepeated,
        crop: const CropRect(x: 12, y: 20, width: 72, height: 120),
        joins: const [],
        annotations: annotations,
      );
      await tester.binding.setSurfaceSize(const Size(240, 368));
      await _pumpEditor(
        tester,
        project: goldenProject,
        gateway: _AnnotationGateway(
          descriptor: croppedDescriptor,
          previewPath: previewPath,
        ),
        previewImageProvider: MemoryImage(File(previewPath).readAsBytesSync()),
      );
      await _waitForRenderedCanvasImages(tester);
      await expectLater(
        find.byKey(const Key('annotation-canvas-render')),
        matchesGoldenFile('goldens/annotation_editor_fixture_crop.png'),
      );
    },
    skip: !Platform.isLinux,
  );
}

Future<void> _sendControlKey(
  WidgetTester tester,
  LogicalKeyboardKey key,
) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

Future<void> _waitForRenderedCanvasImages(WidgetTester tester) async {
  final renderFinder = find.byKey(const Key('annotation-canvas-render'));
  final imageWidgetFinder = find.descendant(
    of: renderFinder,
    matching: find.byType(Image),
  );
  final rawImageFinder = find.descendant(
    of: renderFinder,
    matching: find.byType(RawImage),
  );
  var allDecoded = false;
  for (var attempt = 0; attempt < 300; attempt++) {
    await tester.pump();
    final imageCount = tester.widgetList<Image>(imageWidgetFinder).length;
    final rawImages = tester
        .widgetList<RawImage>(rawImageFinder)
        .toList(growable: false);
    if (imageCount > 0 &&
        rawImages.length >= imageCount &&
        rawImages.every((widget) => widget.image != null)) {
      allDecoded = true;
      break;
    }
    await tester.runAsync<void>(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pumpAndSettle();
  expect(
    allDecoded,
    isTrue,
    reason:
        'all annotation canvas images must finish decoding before golden capture',
  );
}

Future<void> _pumpEditor(
  WidgetTester tester, {
  required ProjectSummary project,
  required _AnnotationGateway gateway,
  PlatformServiceBundle? services,
  ImageProvider<Object>? previewImageProvider,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        stitchEngineProvider.overrideWithValue(gateway),
        if (services != null)
          platformServicesProvider.overrideWithValue(services),
      ],
      child: _wrapApp(
        AnnotationEditorScreen(
          project: project,
          previewImageProvider: previewImageProvider,
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

Future<void> _drawAnnotation(
  WidgetTester tester,
  Offset offset,
  Offset delta,
) async {
  // Tool and text-property callbacks rebuild the canvas configuration. Pump
  // before starting the next pointer gesture, just as a real frame separates
  // two user interactions.
  await tester.pump();
  final canvas = find.byKey(const Key('annotation-canvas'));
  final origin = tester.getTopLeft(canvas) + offset;
  await tester.dragFrom(origin, delta);
  await tester.pump();
}

Future<void> _save(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Save annotations (Ctrl+S)'));
  await tester.pump();
}

class _AnnotationGateway extends UnavailableStitchEngineGateway {
  final String projectPath;
  final Completer<String>? preview;
  final String? previewPath;
  final ProjectDescriptor? descriptor;
  String? savedJson;

  _AnnotationGateway({
    this.projectPath = '/projects/annotations',
    this.preview,
    this.previewPath,
    this.descriptor,
  });

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  String get availabilityMessage => 'Annotation test engine ready.';

  @override
  Future<ProjectSummary> createProject(ProjectCreationRequest request) =>
      throw UnimplementedError();

  @override
  Future<ProjectDescriptor> addProjectSources(
    String projectId,
    List<ProjectSourceDraft> sources, {
    bool copySourcesIntoProject = true,
  }) => Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Future<String> importAnnotationAsset(
    String projectId,
    String sourcePath,
  ) async {
    const relativePath = 'annotations/assets/imported.png';
    final destination = File('$projectPath/$relativePath');
    await destination.parent.create(recursive: true);
    await destination.writeAsBytes(await File(sourcePath).readAsBytes());
    return relativePath;
  }

  @override
  Future<void> deleteAnnotationAsset(
    String projectId,
    String relativePath,
  ) async {}

  @override
  Future<String> requestPreviewPath(
    String projectId, {
    int maxDimension = 4096,
    bool includeAnnotations = true,
    int? memoryBudgetMiB,
  }) =>
      preview?.future ??
      Future.value(previewPath ?? '/tmp/annotation-preview-does-not-exist.png');

  @override
  Future<ProjectDescriptor> updateCrop(String projectId, CropRect? crop) =>
      Future<ProjectDescriptor>.error(UnimplementedError());

  @override
  Stream<OperationStatus> analyzeProject(
    String projectId, {
    AnalyzeOptions? options,
  }) => const Stream.empty();

  @override
  Future<ProjectDescriptor> loadProject(String projectId) async =>
      descriptor ??
      ProjectDescriptor(
        projectId: 'annotation-project',
        projectPath: projectPath,
        sourceCount: 1,
        stitchCount: 0,
        annotationCount: 0,
        documentWidth: 1000,
        documentHeight: 600,
        canvasWidth: 1000,
        canvasHeight: 600,
        schemaVersion: '1',
        engineVersion: 'test',
        compositionMode: CompositionMode.vertical,
        floatingControlMode: FloatingControlMode.removeRepeated,
        joins: [],
      );

  @override
  Future<ProjectDescriptor> updateAnnotations(
    String projectId,
    String annotationsJson,
  ) async {
    savedJson = annotationsJson;
    return const ProjectDescriptor(
      projectId: '',
      projectPath: '',
      sourceCount: 0,
      stitchCount: 0,
      annotationCount: 0,
      documentWidth: 100,
      canvasWidth: 0,
      documentHeight: 100,
      canvasHeight: 0,
      schemaVersion: '',
      engineVersion: '',
      compositionMode: CompositionMode.smartVertical,
      floatingControlMode: FloatingControlMode.keepOneRepresentative,
      joins: [],
    );
  }

  @override
  Stream<OperationStatus> exportProject(
    String projectId, {
    required String destination,
    required ExportFormat format,
    ExportOptions? options,
  }) => const Stream.empty();

  @override
  Future<void> cancelOperation(String operationId) async {}

  @override
  Future<ProjectDescriptor> setCompositionMode(
    String projectId,
    CompositionMode mode,
  ) => throw UnimplementedError();

  @override
  Future<ProjectDescriptor> setFloatingControlMode(
    String projectId,
    FloatingControlMode mode,
  ) => throw UnimplementedError();

  @override
  Future<ProjectDescriptor> setExportSettings(
    String projectId,
    ExportFormat format,
    ExportOptions options,
  ) => throw UnimplementedError();

  @override
  Future<FolderWatchHandle> startFolderWatch(List<String> paths) =>
      throw UnimplementedError();

  @override
  Future<List<EngineFolderChange>> pollFolderWatch(String watchId) =>
      throw UnimplementedError();

  @override
  Future<void> stopFolderWatch(String watchId) => throw UnimplementedError();
}

class _ImageImportService implements ImportService {
  final String path;
  int pickCount = 0;

  _ImageImportService(this.path);

  @override
  Future<List<PlatformAsset>> pickImages({bool allowMultiple = true}) async {
    pickCount += 1;
    expect(allowMultiple, isFalse);
    return [
      PlatformAsset(
        id: 'overlay-image',
        displayName: 'picked.png',
        localPath: path,
        originalReference: 'content://overlay-image',
        sourcePlatform: StitchPlatform.android,
        mimeType: 'image/png',
        isTemporary: true,
      ),
    ];
  }

  @override
  Future<List<PlatformAsset>> receiveSharedImages() async => const [];
}

class _TemporaryAssets implements TemporaryAssetService {
  final List<String> released = [];

  @override
  Future<int> releaseTemporaryAssets(List<String> localPaths) async {
    released.addAll(localPaths);
    return localPaths.length;
  }
}
