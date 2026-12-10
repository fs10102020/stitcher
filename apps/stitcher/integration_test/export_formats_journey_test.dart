import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher/bridge/stitch_engine_gateway.dart';
import 'package:stitcher/features/export/export_screen.dart';
import 'package:stitcher/main.dart';
import 'package:stitcher_desktop/stitcher_desktop.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

const _sourceWidth = 64;
const _sourceHeight = 5000;
const _sliceHeight = 2048;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initializeRustBridge);

  testWidgets(
    'PNG export journey writes a decodable full-height image',
    (tester) async {
      final result = await _runFormatJourney(tester, ExportFormat.png);
      final output = result.fileForExtension('png');

      expect(_readPrefix(output, 8), _pngSignature);
      expect(_pngDimensions(output), (_sourceWidth, _sourceHeight));
      expect(await _decodeImageDimensions(output), (
        _sourceWidth,
        _sourceHeight,
      ));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'JPEG export journey writes a decodable complete image',
    (tester) async {
      final result = await _runFormatJourney(tester, ExportFormat.jpeg);
      final output = result.fileForExtension('jpg');
      final bytes = output.readAsBytesSync();

      expect(bytes.take(2), [0xff, 0xd8], reason: 'JPEG must start with SOI');
      expect(bytes.skip(bytes.length - 2), [
        0xff,
        0xd9,
      ], reason: 'JPEG must end with EOI');
      expect(_jpegDimensions(bytes), (_sourceWidth, _sourceHeight));
      expect(await _decodeImageDimensions(output), (
        _sourceWidth,
        _sourceHeight,
      ));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'WebP export journey writes a decodable full-height lossless WebP image',
    (tester) async {
      final result = await _runFormatJourney(tester, ExportFormat.webp);
      final output = result.fileForExtension('webp');
      final bytes = output.readAsBytesSync();

      expect(bytes.length, greaterThan(12));
      expect(
        ascii.decode(bytes.sublist(0, 4)),
        'RIFF',
        reason: 'WebP must start with RIFF container signature',
      );
      expect(
        ascii.decode(bytes.sublist(8, 12)),
        'WEBP',
        reason: 'WebP must declare the WEBP FourCC',
      );
      expect(await _decodeImageDimensions(output), (
        _sourceWidth,
        _sourceHeight,
      ));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'PDF export journey honors the selected page height',
    (tester) async {
      final result = await _runFormatJourney(
        tester,
        ExportFormat.pdf,
        sliceHeight: _sliceHeight,
      );
      final output = result.fileForExtension('pdf');
      final bytes = output.readAsBytesSync();
      final document = latin1.decode(bytes, allowInvalid: true);

      expect(ascii.decode(bytes.take(5).toList()), '%PDF-');
      expect(document.trimRight().endsWith('%%EOF'), isTrue);
      expect(
        RegExp(r'/Type\s*/Page\b').allMatches(document),
        hasLength(3),
        reason: '5,000 rows at 2,048 rows per page must produce three pages',
      );
      expect(
        RegExp(r'/Subtype\s*/Image\b').allMatches(document),
        hasLength(3),
        reason: 'each PDF page must own one rendered image stripe',
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'sliced PNG export journey writes ordered bounded slices',
    (tester) async {
      final result = await _runFormatJourney(
        tester,
        ExportFormat.slicedPng,
        sliceHeight: _sliceHeight,
      );
      final directories = result.outputRoot
          .listSync(followLinks: false)
          .whereType<Directory>()
          .toList();
      expect(directories, hasLength(1));
      final slices =
          directories.single
              .listSync(followLinks: false)
              .whereType<File>()
              .toList()
            ..sort((left, right) => left.path.compareTo(right.path));

      expect(slices.map((file) => p.basename(file.path)), [
        'slice_0000.png',
        'slice_0001.png',
        'slice_0002.png',
      ]);
      final dimensions = <(int, int)>[];
      for (final slice in slices) {
        expect(_readPrefix(slice, 8), _pngSignature);
        dimensions.add(_pngDimensions(slice));
        expect(await _decodeImageDimensions(slice), _pngDimensions(slice));
      }
      expect(dimensions, [
        (_sourceWidth, _sliceHeight),
        (_sourceWidth, _sliceHeight),
        (_sourceWidth, _sourceHeight - 2 * _sliceHeight),
      ]);
      expect(
        dimensions.fold<int>(0, (sum, value) => sum + value.$2),
        _sourceHeight,
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'real engine device mockup preview and export produce decodable PNG files',
    (tester) async {
      final temp = await Directory.systemTemp.createTemp(
        'stitcher-mockup-journey-',
      );
      addTearDown(() async {
        try {
          await temp.delete(recursive: true);
        } catch (_) {
          // Best-effort cleanup; the OS reaps abandoned test trees.
        }
      });
      final documents = Directory(p.join(temp.path, 'documents'));
      final sourceDirectory = Directory(p.join(temp.path, 'sources'))
        ..createSync();
      final outputRoot = Directory(p.join(temp.path, 'outputs'))..createSync();
      final sourcePath = p.join(sourceDirectory.path, 'tall-rgba.png');
      File(_locateTallFixture()).copySync(sourcePath);

      final platform = Platform.isWindows
          ? StitchPlatform.windows
          : StitchPlatform.linux;
      final services = createDesktopPlatformServices(
        platform,
        documentsDirectory: () async => documents,
      );
      final engine = FrbStitchEngineGateway(services.projectStorageService!);
      final project = await engine.createProject(
        ProjectCreationRequest(
          displayName: 'Mockup journey',
          sources: [
            ProjectSourceDraft(
              id: 'mockup-source',
              displayName: 'tall-rgba.png',
              localPath: sourcePath,
              originalReference: sourcePath,
              width: _sourceWidth,
              height: _sourceHeight,
              mimeType: 'image/png',
              sourcePlatform: platform.name,
            ),
          ],
        ),
      );
      try {
        final analysisUpdates = await engine
            .analyzeProject(project.id)
            .toList();
        expect(
          analysisUpdates.any(
            (status) => status.phase == OperationPhase.succeeded,
          ),
          isTrue,
          reason: 'project analysis must succeed before rendering mockups',
        );

        final preview = await engine.requestMockupPreview(
          project.id,
          presetId: 'phone-portrait',
          fitMode: MockupFitMode.coverTop,
          includeAnnotations: true,
        );
        final previewFile = File(preview.outputPath);
        expect(previewFile.existsSync(), isTrue);
        expect(_readPrefix(previewFile, 8), _pngSignature);
        expect(preview.width, lessThanOrEqualTo(mockupPreviewMaxDimension));
        expect(preview.height, lessThanOrEqualTo(mockupPreviewMaxDimension));
        expect(await _decodeImageDimensions(previewFile), (
          preview.width,
          preview.height,
        ));

        final mockupOutputPath = p.join(outputRoot.path, 'phone-mockup.png');
        final updates = await engine
            .exportProjectMockup(
              project.id,
              mockupId: 'phone-portrait',
              outputPath: mockupOutputPath,
              fitMode: MockupFitMode.coverTop,
              includeAnnotations: true,
            )
            .toList();
        expect(
          updates.where((u) => u.status.phase == OperationPhase.failed),
          isEmpty,
          reason: 'mockup export must not fail',
        );
        final terminal = updates.lastWhere(
          (u) => u.status.phase == OperationPhase.succeeded,
        );
        final receipt = terminal.receipt;
        expect(receipt, isNotNull);
        expect(receipt!.mockupId, 'phone-portrait');
        final exportedFile = File(receipt.outputPath);
        expect(exportedFile.existsSync(), isTrue);
        expect(_readPrefix(exportedFile, 8), _pngSignature);
        expect(_pngDimensions(exportedFile), (receipt.width, receipt.height));
        expect(await _decodeImageDimensions(exportedFile), (
          receipt.width,
          receipt.height,
        ));
      } finally {
        await engine.deleteProject(project.id);
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

class _FormatJourneyResult {
  final Directory outputRoot;
  final _ExtensionDestination destination;

  const _FormatJourneyResult(this.outputRoot, this.destination);

  File fileForExtension(String extension) {
    final path = destination.pathsByExtension[extension];
    expect(
      path,
      isNotNull,
      reason: 'the .$extension destination must be selected',
    );
    final file = File(path!);
    expect(
      file.existsSync(),
      isTrue,
      reason: 'the .$extension export must exist',
    );
    expect(file.lengthSync(), greaterThan(8));
    return file;
  }
}

Future<_FormatJourneyResult> _runFormatJourney(
  WidgetTester tester,
  ExportFormat format, {
  int? sliceHeight,
}) async {
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final temp = await Directory.systemTemp.createTemp(
    'stitcher-${format.name}-journey-',
  );
  addTearDown(() async {
    try {
      await temp.delete(recursive: true);
    } catch (_) {
      // Best-effort cleanup; the OS reaps abandoned test trees.
    }
  });
  final documents = Directory(p.join(temp.path, 'documents'));
  final sourceDirectory = Directory(p.join(temp.path, 'sources'))..createSync();
  final outputRoot = Directory(p.join(temp.path, 'outputs'))..createSync();
  final sourcePath = p.join(sourceDirectory.path, 'tall-rgba.png');
  File(_locateTallFixture()).copySync(sourcePath);

  final destination = _ExtensionDestination(outputRoot);
  final slicedDestination = DesktopSlicedExportDestinationService(
    pickDirectory: () async => outputRoot.path,
  );
  final platform = Platform.isWindows
      ? StitchPlatform.windows
      : StitchPlatform.linux;
  final services = createDesktopPlatformServices(
    platform,
    documentsDirectory: () async => documents,
    exportDestinationService: destination,
    slicedExportDestinationService: slicedDestination,
  );
  final asset = PlatformAsset(
    id: 'format-${format.name}-source',
    displayName: 'tall-rgba.png',
    localPath: sourcePath,
    originalReference: sourcePath,
    byteLength: File(sourcePath).lengthSync(),
    mimeType: 'image/png',
    sourcePlatform: platform,
  );

  await runStitcherApp(
    platformServices: services,
    startupAssets: [asset],
    stitchEngine: FrbStitchEngineGateway(services.projectStorageService!),
  );
  await _waitFor(tester, find.byKey(const Key('onboarding-skip')));
  await tester.tap(find.byKey(const Key('onboarding-skip')));
  await _waitFor(tester, find.byKey(const Key('manual-import-create-project')));
  await tester.tap(find.byKey(const Key('manual-import-create-project')));
  await _waitFor(
    tester,
    find.byKey(const Key('composer-toolbar-export')),
    timeout: const Duration(minutes: 2),
  );
  await tester.tap(find.byKey(const Key('composer-toolbar-export')));
  await _waitFor(tester, find.byKey(const Key('export-scroll')));
  final formatSelector = find.byKey(const Key('export-format-selector'));
  await tester.dragUntilVisible(
    formatSelector,
    find.byKey(const Key('export-scroll')),
    const Offset(0, -250),
  );
  await tester.ensureVisible(formatSelector);
  await tester.pump(const Duration(milliseconds: 100));

  await _selectFormat(tester, format);
  if (sliceHeight != null) {
    await _selectSliceHeight(tester, sliceHeight);
  }

  final exportButton = find.byKey(const Key('export-button'));
  await tester.dragUntilVisible(
    exportButton,
    find.byKey(const Key('export-scroll')),
    const Offset(0, -300),
  );
  await tester.ensureVisible(exportButton);
  await tester.pump(const Duration(milliseconds: 100));
  expect(tester.widget<FilledButton>(exportButton).onPressed, isNotNull);
  await tester.tap(exportButton);
  await _waitForExportTerminal(tester);

  return _FormatJourneyResult(outputRoot, destination);
}

Future<void> _selectFormat(WidgetTester tester, ExportFormat format) async {
  final selector = find.byKey(const Key('export-format-selector'));
  await _waitFor(tester, selector);
  final container = ProviderScope.containerOf(tester.element(selector));
  if (container.read(exportFormatProvider) == format) return;

  await tester.tap(selector);
  await tester.pumpAndSettle();
  final option = find.byKey(Key('export-format-option:${format.name}'));
  await _waitFor(tester, option);
  await tester.ensureVisible(option.last);
  await tester.tap(option.last);
  await tester.pumpAndSettle();
  expect(container.read(exportFormatProvider), format);
}

Future<void> _selectSliceHeight(WidgetTester tester, int height) async {
  final selector = find.byKey(const Key('export-slice-height'));
  await tester.ensureVisible(selector);
  await tester.pump();
  await tester.tap(selector);
  await tester.pumpAndSettle();
  final option = find.byKey(Key('export-slice-height-option:$height'));
  await _waitFor(tester, option);
  await tester.ensureVisible(option.last);
  await tester.tap(option.last);
  await tester.pumpAndSettle();
  final container = ProviderScope.containerOf(tester.element(selector));
  expect(container.read(exportSliceHeightProvider), height);
}

Future<void> _waitForExportTerminal(
  WidgetTester tester, {
  Duration timeout = const Duration(seconds: 90),
}) async {
  final scroll = find.byKey(const Key('export-scroll'));
  final container = ProviderScope.containerOf(tester.element(scroll));
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
    final state = container.read(exportControllerProvider);
    if (state.completed) return;
    if (state.operation.phase == OperationPhase.failed) {
      final visibleMessages = [
        for (final text in tester.widgetList<Text>(find.byType(Text)))
          if (text.data case final String value when value.isNotEmpty) value,
      ];
      fail(
        'Export failed: code=${state.errorCode}, message=${state.errorMessage}, '
        'visible=$visibleMessages',
      );
    }
  }
  final state = container.read(exportControllerProvider);
  fail(
    'Timed out after $timeout: phase=${state.operation.phase}, '
    'progress=${state.operation.progress}, message=${state.operation.message}',
  );
}

class _ExtensionDestination implements ExportDestinationService {
  final Directory root;
  final Map<String, String> pathsByExtension = {};

  _ExtensionDestination(this.root);

  @override
  Future<String?> selectExportPath({
    required String suggestedName,
    required String extension,
  }) async {
    final path = p.join(root.path, 'export.$extension');
    pathsByExtension[extension] = path;
    return path;
  }

  @override
  Future<String> finalizeEngineOutput(String sourcePath) =>
      Future<String>.error(
        const PlatformServiceException(
          code: 'format_journey_finalization_unsupported',
          message: 'Desktop exports are already durable.',
        ),
      );
}

String _locateTallFixture() {
  var directory = Directory.current;
  while (true) {
    final candidate = p.join(
      directory.path,
      'fixtures',
      'export-formats',
      'tall-rgba.png',
    );
    if (File(candidate).existsSync()) return candidate;
    final parent = directory.parent;
    if (parent.path == directory.path) {
      throw StateError(
        'Could not locate fixtures/export-formats/tall-rgba.png',
      );
    }
    directory = parent;
  }
}

const _pngSignature = [137, 80, 78, 71, 13, 10, 26, 10];

List<int> _readPrefix(File file, int length) {
  final input = file.openSync();
  try {
    return input.readSync(length);
  } finally {
    input.closeSync();
  }
}

(int, int) _pngDimensions(File file) {
  final bytes = file.readAsBytesSync();
  expect(bytes.length, greaterThanOrEqualTo(24));
  expect(bytes.take(8), _pngSignature);
  final data = ByteData.sublistView(bytes);
  return (data.getUint32(16), data.getUint32(20));
}

Future<(int, int)> _decodeImageDimensions(File file) async {
  final codec = await ui.instantiateImageCodec(file.readAsBytesSync());
  try {
    final frame = await codec.getNextFrame();
    try {
      return (frame.image.width, frame.image.height);
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

(int, int) _jpegDimensions(Uint8List bytes) {
  const startOfFrameMarkers = {
    0xc0,
    0xc1,
    0xc2,
    0xc3,
    0xc5,
    0xc6,
    0xc7,
    0xc9,
    0xca,
    0xcb,
    0xcd,
    0xce,
    0xcf,
  };
  var offset = 2;
  while (offset + 3 < bytes.length) {
    while (offset < bytes.length && bytes[offset] != 0xff) {
      offset += 1;
    }
    while (offset < bytes.length && bytes[offset] == 0xff) {
      offset += 1;
    }
    if (offset >= bytes.length) break;
    final marker = bytes[offset++];
    if (marker == 0xd9) break;
    if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd8)) continue;
    if (offset + 1 >= bytes.length) break;
    final length = (bytes[offset] << 8) | bytes[offset + 1];
    if (length < 2 || offset + length > bytes.length) break;
    if (startOfFrameMarkers.contains(marker)) {
      expect(length, greaterThanOrEqualTo(7));
      final height = (bytes[offset + 3] << 8) | bytes[offset + 4];
      final width = (bytes[offset + 5] << 8) | bytes[offset + 6];
      return (width, height);
    }
    offset += length;
  }
  fail('JPEG has no supported start-of-frame marker');
}

Future<void> _waitFor(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (finder.evaluate().isNotEmpty) return;
  }
  fail('Timed out after $timeout waiting for $finder');
}
