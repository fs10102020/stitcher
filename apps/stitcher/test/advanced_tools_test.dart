import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher/application/persistence/app_index_repository.dart';
import 'package:stitcher/features/manual_import/manual_import_screen.dart';
import 'package:stitcher/features/tools/advanced_tools_screen.dart';
import 'package:stitcher/features/tools/tools_runtime_config_dialog.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  testWidgets('Tools journey makes OCR text actionable and copyable', (
    tester,
  ) async {
    var clipboardText = '';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboardText = (call.arguments as Map)['text'] as String;
      }
      if (call.method == 'Clipboard.getData') return {'text': clipboardText};
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final ocr = _FakeOcrService();
    await tester.pumpWidget(
      _toolsApp(
        PlatformServiceBundle(
          platform: StitchPlatform.linux,
          platformLabel: 'Linux',
          capabilities: const {PlatformCapability.canOcr},
          importService: _FakeImportService(),
          ocrService: ocr,
        ),
      ),
    );

    expect(find.text('Capture and tools'), findsOneWidget);
    await tester.pumpAndSettle();

    // Select a non-default OCR language from the discovered language list.
    final languageSelector = find.byKey(const Key('ocr-language-selector'));
    await tester.scrollUntilVisible(
      languageSelector,
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(languageSelector);
    await tester.tap(languageSelector);
    await tester.pumpAndSettle();
    await tester.tap(find.text('spa').last);
    await tester.pumpAndSettle();

    final ocrButton = find.widgetWithText(
      FilledButton,
      'Choose image and read text',
    );
    await tester.scrollUntilVisible(
      ocrButton,
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(ocrButton);
    await tester.tap(ocrButton);
    await tester.pumpAndSettle();

    expect(ocr.callCount, 1);
    expect(ocr.lastLanguage, 'spa');
    expect(ocr.lastToken, isNotNull);
    expect(find.text('Hello from OCR'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Copy text'), findsOneWidget);
    expect(find.bySemanticsLabel('Copy text'), findsOneWidget);
    await tester.tap(find.text('Copy text'));
    await tester.pumpAndSettle();
    expect(clipboardText, 'Hello from OCR');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Tools journey exposes Spanish labels and unavailable copy', (
    tester,
  ) async {
    await tester.pumpWidget(
      _toolsApp(
        PlatformServiceBundle.unsupported('Linux'),
        locale: const Locale('es'),
      ),
    );
    expect(find.text('Captura y herramientas'), findsOneWidget);
    expect(
      find.text(
        'Captura de pantalla en directo no está disponible o no está configurado en este dispositivo.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('Tools journey exposes bounded capture and web capture results', (
    tester,
  ) async {
    final capture = _FakeLiveCaptureService();
    final web = _FakeWebPageCaptureService();
    await tester.pumpWidget(
      _toolsApp(
        PlatformServiceBundle(
          platform: StitchPlatform.linux,
          platformLabel: 'Linux',
          capabilities: const {
            PlatformCapability.canLiveCapture,
            PlatformCapability.canCaptureWebPages,
          },
          liveCaptureService: capture,
          webPageCaptureService: web,
        ),
      ),
    );

    await tester.tap(find.text('Start capture'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stop and keep recording'));
    await tester.pumpAndSettle();
    expect(capture.handle.stopped, isTrue);
    expect(find.text('Recording saved: capture.mp4'), findsNWidgets(2));
    await tester.pump(const Duration(seconds: 5));

    final capturePageButton = find.widgetWithText(FilledButton, 'Capture page');
    await tester.scrollUntilVisible(
      capturePageButton,
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(capturePageButton);
    await tester.pump();
    await tester.tap(capturePageButton);
    await tester.pumpAndSettle();
    expect(web.callCount, 1);
    expect(find.text('/tmp/web-capture.png'), findsOneWidget);
    web.error = const PlatformServiceException(
      code: 'web_capture_timeout',
      message: 'The loopback browser timed out.',
    );
    await tester.tap(capturePageButton);
    await tester.pumpAndSettle();
    expect(web.lastToken, isNotNull);
    expect(find.byKey(const Key('tools-error-banner')), findsOneWidget);
    expect(find.text('Tool action failed'), findsOneWidget);
    expect(find.text('The loopback browser timed out.'), findsOneWidget);
    expect(find.textContaining('web_capture_timeout:'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Tools journey exposes mockups and typed unavailable states', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _toolsApp(
        PlatformServiceBundle(
          platform: StitchPlatform.linux,
          platformLabel: 'Linux',
          capabilities: const {PlatformCapability.canUseDeviceMockups},
          deviceMockupCatalogService: const _FakeMockupService(),
        ),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.textContaining('Phone portrait'), findsOneWidget);
    expect(
      find.textContaining('is unavailable or not configured'),
      findsWidgets,
    );
  });

  testWidgets('Tools journey sends a project through the cloud capability', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final cloud = _FakeCloudSyncService();
    final project = ProjectSummary(
      id: 'project-1',
      displayName: 'Example project',
      projectPath: '/tmp/project-1',
      lastOpenedAtUtc: DateTime.utc(2026),
      sourceCount: 2,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          platformServicesProvider.overrideWithValue(
            PlatformServiceBundle(
              platform: StitchPlatform.linux,
              platformLabel: 'Linux',
              capabilities: const {PlatformCapability.canCloudSync},
              cloudSyncService: cloud,
            ),
          ),
          currentProjectProvider.overrideWith((_) => project),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: AdvancedToolsScreen(),
        ),
      ),
    );

    final pushButton = find.widgetWithText(OutlinedButton, 'Upload');
    await tester.pumpAndSettle();
    await tester.ensureVisible(pushButton);
    await tester.pump();
    await tester.tap(pushButton);
    await tester.pumpAndSettle();
    expect(cloud.pushCount, 1);
    expect(
      find.text('Project uploaded (revision revision-1).'),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('plugin installation requires an explicit permission review', (
    tester,
  ) async {
    final plugins = _FakePluginService();
    await tester.pumpWidget(
      _toolsApp(
        PlatformServiceBundle(
          platform: StitchPlatform.linux,
          platformLabel: 'Linux',
          capabilities: const {PlatformCapability.canInstallPlugins},
          pluginCatalogService: plugins,
        ),
      ),
    );

    final discoverButton = find.widgetWithText(OutlinedButton, 'Discover');
    await tester.scrollUntilVisible(
      discoverButton,
      500,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(discoverButton);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.download_outlined));
    await tester.pumpAndSettle();

    expect(find.text('Review plugin permissions'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text && widget.data?.contains('project.read') == true,
      ),
      findsOneWidget,
    );
    expect(plugins.installCount, 0);
    await tester.tap(find.text('Install').last);
    await tester.pumpAndSettle();
    expect(plugins.installCount, 1);
    expect(find.text('Installed SamplePlugin.'), findsOneWidget);
    expect(find.text('Installed plugins'), findsOneWidget);

    final uninstallButton = find.byKey(
      const Key('plugin-uninstall-sample.plugin'),
    );
    expect(uninstallButton, findsOneWidget);
    await tester.ensureVisible(uninstallButton);
    await tester.tap(uninstallButton);
    await tester.pumpAndSettle();
    expect(plugins.uninstalledIds, ['sample.plugin']);
    expect(uninstallButton, findsNothing);
    expect(find.text('Uninstalled SamplePlugin.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Tools disposal cancels an active live capture', (tester) async {
    final capture = _FakeLiveCaptureService();
    await tester.pumpWidget(
      _toolsApp(
        PlatformServiceBundle(
          platform: StitchPlatform.linux,
          platformLabel: 'Linux',
          capabilities: const {PlatformCapability.canLiveCapture},
          liveCaptureService: capture,
        ),
      ),
    );

    await tester.tap(find.text('Start capture'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(capture.handle.cancelled, isTrue);
  });

  testWidgets(
    'Web capture handoff opens ManualImportScreen and transfers temporary ownership',
    (tester) async {
      final tempDir = Directory.systemTemp.createTempSync(
        'stitcher-web-handoff-',
      );
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final captureFile = File(p.join(tempDir.path, 'web-capture.png'))
        ..writeAsBytesSync(List<int>.filled(1024 * 128, 7));
      final temporary = _RecordingTemporaryAssetService();
      final web = _FakeWebPageCaptureService(localPath: captureFile.path);

      await tester.pumpWidget(
        _toolsApp(
          PlatformServiceBundle(
            platform: StitchPlatform.linux,
            platformLabel: 'Linux',
            capabilities: const {PlatformCapability.canCaptureWebPages},
            webPageCaptureService: web,
            temporaryAssetService: temporary,
          ),
        ),
      );

      final capturePageButton = find.widgetWithText(
        FilledButton,
        'Capture page',
      );
      await tester.scrollUntilVisible(
        capturePageButton,
        400,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(capturePageButton);
      await tester.pumpAndSettle();

      final toolsElement = tester.element(find.byType(AdvancedToolsScreen));
      final toolsRoute = ModalRoute.of(toolsElement)!;

      final importButton = find.byKey(
        const Key('tools-import-web-capture-button'),
      );
      await tester.ensureVisible(importButton);
      await tester.tap(importButton);
      await tester.pumpAndSettle();

      expect(find.byType(ManualImportScreen), findsOneWidget);
      final importScreen = tester.widget<ManualImportScreen>(
        find.byType(ManualImportScreen),
      );
      expect(importScreen.initialAssets, hasLength(1));
      final asset = importScreen.initialAssets.single;
      expect(asset.localPath, captureFile.path);
      expect(asset.displayName, 'web-capture.png');
      expect(asset.mimeType, 'image/png');
      expect(asset.byteLength, 1024 * 128);
      expect(asset.isTemporary, isTrue);
      expect(asset.sourcePlatform, StitchPlatform.linux);
      expect(find.text('web-capture.png'), findsOneWidget);

      // Disposing AdvancedToolsScreen must NOT delete the handed-off file.
      final navigator = Navigator.of(
        tester.element(find.byType(ManualImportScreen)),
      );
      navigator.removeRoute(toolsRoute);
      await tester.pumpAndSettle();
      expect(find.byType(AdvancedToolsScreen), findsNothing);
      expect(temporary.releasedPaths, isEmpty);
      expect(captureFile.existsSync(), isTrue);

      // Disposing ManualImportScreen (discard) releases the temporary asset.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(temporary.releasedPaths, [captureFile.path]);
    },
  );

  testWidgets(
    'Temporary live capture handoff transfers ownership to ManualImportScreen and releases MP4 after staging',
    (tester) async {
      final capture = _FakeLiveCaptureService();
      final stager = _FakeLocalVideoStagingService();
      final temporary = _RecordingTemporaryAssetService();
      final engine = _FakeVideoAndMockupEngine();

      await tester.pumpWidget(
        _toolsApp(
          PlatformServiceBundle(
            platform: StitchPlatform.linux,
            platformLabel: 'Linux',
            capabilities: const {
              PlatformCapability.canLiveCapture,
              PlatformCapability.canImportVideo,
            },
            liveCaptureService: capture,
            videoImportService: stager,
            temporaryAssetService: temporary,
          ),
          engine: engine,
        ),
      );

      await tester.tap(find.text('Start capture'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stop and keep recording'));
      await tester.pumpAndSettle();

      final toolsRoute = ModalRoute.of(
        tester.element(find.byType(AdvancedToolsScreen)),
      )!;
      final importRecordingButton = find.byKey(
        const Key('tools-import-capture-button'),
      );
      await tester.ensureVisible(importRecordingButton);
      await tester.tap(importRecordingButton);
      await tester.pumpAndSettle();

      expect(find.byType(ManualImportScreen), findsOneWidget);
      final importScreen = tester.widget<ManualImportScreen>(
        find.byType(ManualImportScreen),
      );
      expect(importScreen.initialVideoPath, '/tmp/capture.mp4');
      expect(importScreen.initialVideoIsTemporary, isTrue);
      expect(stager.stagedPaths, ['/tmp/capture.mp4']);
      expect(
        find.text('Added 2 stitchable keyframes from the recording.'),
        findsOneWidget,
      );
      expect(find.text('Frame 1'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Frame 3'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Frame 3'), findsOneWidget);
      // Unselected frame-2 and the temporary source MP4 are both released once
      // staging succeeds.
      expect(temporary.releasedPaths, [
        '/tmp/staged-frame-1.png',
        '/tmp/capture.mp4',
      ]);

      // Disposing AdvancedToolsScreen does not double-release the recording.
      Navigator.of(
        tester.element(find.byType(ManualImportScreen)),
      ).removeRoute(toolsRoute);
      await tester.pumpAndSettle();
      expect(
        temporary.releasedPaths.where((path) => path == '/tmp/capture.mp4'),
        hasLength(1),
      );
    },
  );

  testWidgets(
    'Non-temporary live capture handoff preserves the source MP4 after staging and dispose',
    (tester) async {
      final capture = _FakeLiveCaptureService(isTemporary: false);
      final stager = _FakeLocalVideoStagingService();
      final temporary = _RecordingTemporaryAssetService();
      final engine = _FakeVideoAndMockupEngine();

      await tester.pumpWidget(
        _toolsApp(
          PlatformServiceBundle(
            platform: StitchPlatform.linux,
            platformLabel: 'Linux',
            capabilities: const {
              PlatformCapability.canLiveCapture,
              PlatformCapability.canImportVideo,
            },
            liveCaptureService: capture,
            videoImportService: stager,
            temporaryAssetService: temporary,
          ),
          engine: engine,
        ),
      );

      await tester.tap(find.text('Start capture'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stop and keep recording'));
      await tester.pumpAndSettle();

      final toolsRoute = ModalRoute.of(
        tester.element(find.byType(AdvancedToolsScreen)),
      )!;
      final importRecordingButton = find.byKey(
        const Key('tools-import-capture-button'),
      );
      await tester.ensureVisible(importRecordingButton);
      await tester.tap(importRecordingButton);
      await tester.pumpAndSettle();

      final importScreen = tester.widget<ManualImportScreen>(
        find.byType(ManualImportScreen),
      );
      expect(importScreen.initialVideoPath, '/tmp/capture.mp4');
      expect(importScreen.initialVideoIsTemporary, isFalse);
      expect(temporary.releasedPaths, ['/tmp/staged-frame-1.png']);

      Navigator.of(
        tester.element(find.byType(ManualImportScreen)),
      ).removeRoute(toolsRoute);
      await tester.pumpAndSettle();
      expect(temporary.releasedPaths, isNot(contains('/tmp/capture.mp4')));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(temporary.releasedPaths, isNot(contains('/tmp/capture.mp4')));
    },
  );

  testWidgets(
    'Live capture handoff guides the user when direct video staging is unavailable',
    (tester) async {
      final capture = _FakeLiveCaptureService();
      await tester.pumpWidget(
        _toolsApp(
          PlatformServiceBundle(
            platform: StitchPlatform.linux,
            platformLabel: 'Linux',
            capabilities: const {PlatformCapability.canLiveCapture},
            liveCaptureService: capture,
          ),
        ),
      );

      await tester.tap(find.text('Start capture'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stop and keep recording'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('tools-import-capture-button')));
      await tester.pumpAndSettle();

      expect(find.byType(ManualImportScreen), findsOneWidget);
      expect(
        find.text(
          'Recording import is unavailable on this platform. Install the required media tools or select screenshots manually.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Mockup export requires an open project, honors fit mode, displays receipt, and opens folder',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final engine = _FakeVideoAndMockupEngine();
      final destinationService = _FakeExportDestinationService(
        selectedPath: '/tmp/Example project-phone.png',
      );
      final openLocation = _FakeOpenLocationService();
      final bundle = PlatformServiceBundle(
        platform: StitchPlatform.linux,
        platformLabel: 'Linux',
        capabilities: const {
          PlatformCapability.canUseDeviceMockups,
          PlatformCapability.canOpenContainingFolder,
        },
        deviceMockupCatalogService: const _FakeMockupService(),
        exportDestinationService: destinationService,
        openLocationService: openLocation,
      );

      // Without an open project, show hint and disable Export button.
      await tester.pumpWidget(_toolsApp(bundle, engine: engine));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Open or create a project to preview and export a device mockup.',
        ),
        findsOneWidget,
      );
      final disabledExportButton = tester.widget<OutlinedButton>(
        find.byKey(const Key('mockup-export-phone')),
      );
      expect(disabledExportButton.onPressed, isNull);

      // With an open project, select fit mode, export, confirm receipt, and open folder.
      final project = ProjectSummary(
        id: 'project-1',
        displayName: 'Example project',
        projectPath: '/tmp/project-1',
        lastOpenedAtUtc: DateTime.utc(2026),
        sourceCount: 2,
      );
      ProviderScope.containerOf(
        tester.element(find.byType(AdvancedToolsScreen)),
      ).read(currentProjectProvider.notifier).state = project;
      await tester.pumpAndSettle();
      expect(engine.mockupPreviewRequests, isNotEmpty);

      await tester.tap(find.text('Contain'));
      await tester.pumpAndSettle();

      final exportButton = find.byKey(const Key('mockup-export-phone'));
      await tester.ensureVisible(exportButton);
      await tester.pumpAndSettle();
      await tester.tap(exportButton);
      await tester.pumpAndSettle();

      expect(destinationService.lastSuggestedName, 'Example project-phone');
      expect(destinationService.lastExtension, 'png');
      expect(engine.mockupCalls, hasLength(1));
      final call = engine.mockupCalls.single;
      expect(call.projectId, 'project-1');
      expect(call.mockupId, 'phone');
      expect(call.outputPath, '/tmp/Example project-phone.png');
      expect(call.fitMode, MockupFitMode.contain);
      expect(call.includeAnnotations, isTrue);

      expect(
        find.text(
          'Exported mockup (400 × 800) to /tmp/Example project-phone.png',
        ),
        findsWidgets,
      );
      final openFolderButton = find.byKey(
        const Key('mockup-open-folder-button'),
      );
      await tester.ensureVisible(openFolderButton);
      await tester.pumpAndSettle();
      await tester.tap(openFolderButton);
      await tester.pumpAndSettle();
      expect(openLocation.openedPaths, ['/tmp/Example project-phone.png']);
      await tester.pump(const Duration(seconds: 5));
    },
  );

  testWidgets(
    'Mockup export exposes streaming progress and cancels the active Rust operation',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 1200);

      final streamController =
          StreamController<MockupOperationUpdate>.broadcast();
      try {
        final engine = _FakeVideoAndMockupEngine(
          mockupStreamController: streamController,
        );
        final destinationService = _FakeExportDestinationService(
          selectedPath: '/tmp/Example project-phone.png',
        );
        final project = ProjectSummary(
          id: 'project-1',
          displayName: 'Example project',
          projectPath: '/tmp/project-1',
          lastOpenedAtUtc: DateTime.utc(2026),
          sourceCount: 2,
        );
        final bundle = PlatformServiceBundle(
          platform: StitchPlatform.linux,
          platformLabel: 'Linux',
          capabilities: const {PlatformCapability.canUseDeviceMockups},
          deviceMockupCatalogService: const _FakeMockupService(),
          exportDestinationService: destinationService,
        );

        await tester.pumpWidget(
          _toolsApp(bundle, engine: engine, currentProject: project),
        );
        await tester.pumpAndSettle();

        final exportButton = find.byKey(const Key('mockup-export-phone'));
        await tester.ensureVisible(exportButton);
        await tester.pumpAndSettle();
        await tester.tap(exportButton);
        await tester.pump();
        await tester.pump();
        expect(streamController.hasListener, isTrue);

        streamController.add(
          const MockupOperationUpdate(
            status: OperationStatus(
              operationId: 'mockup-op-42',
              phase: OperationPhase.running,
              progress: 0.45,
              message: 'Compositing device frame…',
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Compositing device frame…'), findsOneWidget);
        final cancelButton = find.byKey(
          const Key('mockup-export-cancel-button'),
        );
        expect(cancelButton, findsOneWidget);
        await tester.ensureVisible(cancelButton);
        await tester.pump();
        await tester.tap(cancelButton);
        await tester.pump();

        expect(engine.cancelledOperationIds, ['mockup-op-42']);
        streamController.add(
          const MockupOperationUpdate(
            status: OperationStatus(
              operationId: 'mockup-op-42',
              phase: OperationPhase.cancelled,
              progress: 1,
              message: 'Cancelled',
            ),
          ),
        );
        await tester.pump();
        await streamController.close();
        await tester.pumpAndSettle();

        expect(find.text('Mockup export cancelled.'), findsOneWidget);
        expect(cancelButton, findsNothing);
        await tester.pump(const Duration(seconds: 5));
      } finally {
        if (!streamController.isClosed) {
          await streamController.close();
        }
      }
    },
  );

  testWidgets(
    'Cloud sync runtime configure validates HTTPS + token, persists only endpoint URL, activates Push/Pull, and resets on Clear',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final cloud = _FakeConfigurableCloudSyncService();
      final repo = _RecordingAppIndexRepository();
      final project = ProjectSummary(
        id: 'project-1',
        displayName: 'Example project',
        projectPath: '/tmp/project-1',
        lastOpenedAtUtc: DateTime.utc(2026),
        sourceCount: 2,
      );

      await tester.pumpWidget(
        _toolsApp(
          PlatformServiceBundle(
            platform: StitchPlatform.linux,
            platformLabel: 'Linux',
            capabilities: const {},
            cloudSyncService: cloud,
          ),
          currentProject: project,
          repository: repo,
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Configure an HTTPS sync endpoint and session token.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Upload'),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Download'),
            )
            .onPressed,
        isNull,
      );
      expect(find.byKey(const Key('cloud-sync-clear-button')), findsNothing);

      final configureButton = find.byKey(
        const Key('cloud-sync-configure-button'),
      );
      await tester.scrollUntilVisible(
        configureButton,
        400,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(configureButton);
      await tester.pumpAndSettle();
      await tester.tap(configureButton);
      await tester.pumpAndSettle();

      // Verify bearer token starts empty and obscured.
      final tokenField = tester.widget<TextField>(
        find.byKey(const Key('tools-config-token-field')),
      );
      expect(tokenField.obscureText, isTrue);
      expect(tokenField.controller?.text, isEmpty);

      // Invalid HTTP endpoint is rejected.
      await tester.enterText(
        find.byKey(const Key('tools-config-endpoint-field')),
        'http://sync.example.test/api',
      );
      await tester.enterText(
        find.byKey(const Key('tools-config-token-field')),
        'secret-sync-token',
      );
      await tester.tap(find.byKey(const Key('tools-config-save')));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter a valid HTTPS URL without embedded credentials.'),
        findsOneWidget,
      );
      expect(cloud.isConfigured, isFalse);

      // Empty token is rejected.
      await tester.enterText(
        find.byKey(const Key('tools-config-endpoint-field')),
        'https://sync.example.test/api',
      );
      await tester.enterText(
        find.byKey(const Key('tools-config-token-field')),
        '   ',
      );
      await tester.tap(find.byKey(const Key('tools-config-save')));
      await tester.pumpAndSettle();
      expect(find.text('Enter a non-empty bearer token.'), findsOneWidget);
      expect(cloud.isConfigured, isFalse);

      // Valid HTTPS + token configures service, persists ONLY endpoint URL, and enables Push/Pull.
      await tester.enterText(
        find.byKey(const Key('tools-config-token-field')),
        'secret-sync-token',
      );
      await tester.tap(find.byKey(const Key('tools-config-save')));
      await tester.pumpAndSettle();

      expect(find.byType(ToolsEndpointConfigDialog), findsNothing);
      expect(cloud.isConfigured, isTrue);
      expect(
        find.text('Endpoint: https://sync.example.test/api'),
        findsOneWidget,
      );
      expect(
        await repo.readSetting('cloudSyncEndpoint'),
        'https://sync.example.test/api',
      );
      expect(
        repo.writes.any(
          (entry) =>
              entry.$1.contains('token') ||
              '${entry.$2}'.contains('secret-sync-token'),
        ),
        isFalse,
      );

      final pushButton = find.widgetWithText(OutlinedButton, 'Upload');
      expect(tester.widget<OutlinedButton>(pushButton).onPressed, isNotNull);
      await tester.tap(pushButton);
      await tester.pumpAndSettle();
      expect(cloud.pushCount, 1);

      // Clear resets configuration, disables Push/Pull, and clears saved endpoint.
      await tester.tap(find.byKey(const Key('cloud-sync-clear-button')));
      await tester.pumpAndSettle();
      expect(cloud.isConfigured, isFalse);
      expect(await repo.readSetting('cloudSyncEndpoint'), isNull);
      expect(tester.widget<OutlinedButton>(pushButton).onPressed, isNull);
      await tester.pump(const Duration(seconds: 5));
    },
  );

  testWidgets(
    'Plugin catalog runtime configure validates HTTPS + token, persists only catalog URI, activates Discover/Install, and resets on Clear',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final plugins = _FakeConfigurablePluginCatalogService();
      final repo = _RecordingAppIndexRepository()
        ..seedSetting(
          'pluginCatalogEndpoint',
          'https://plugins.example.test/catalog.json',
        );

      await tester.pumpWidget(
        _toolsApp(
          PlatformServiceBundle(
            platform: StitchPlatform.linux,
            platformLabel: 'Linux',
            capabilities: const {},
            pluginCatalogService: plugins,
          ),
          repository: repo,
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Configure an HTTPS plugin catalog URL and session token.'),
        findsOneWidget,
      );
      final discoverButton = find.widgetWithText(OutlinedButton, 'Discover');
      expect(tester.widget<OutlinedButton>(discoverButton).onPressed, isNull);

      final configureButton = find.byKey(
        const Key('plugin-catalog-configure-button'),
      );
      await tester.scrollUntilVisible(
        configureButton,
        400,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(configureButton);
      await tester.pumpAndSettle();
      await tester.tap(configureButton);
      await tester.pumpAndSettle();

      // Prefilled from non-secret repository setting; bearer token starts empty.
      expect(
        tester
            .widget<TextField>(
              find.byKey(const Key('tools-config-endpoint-field')),
            )
            .controller
            ?.text,
        'https://plugins.example.test/catalog.json',
      );
      expect(
        tester
            .widget<TextField>(
              find.byKey(const Key('tools-config-token-field')),
            )
            .controller
            ?.text,
        isEmpty,
      );

      // Reject HTTP override.
      await tester.enterText(
        find.byKey(const Key('tools-config-endpoint-field')),
        'http://plugins.example.test/catalog.json',
      );
      await tester.enterText(
        find.byKey(const Key('tools-config-token-field')),
        'secret-plugin-token',
      );
      await tester.tap(find.byKey(const Key('tools-config-save')));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter a valid HTTPS URL without embedded credentials.'),
        findsOneWidget,
      );
      expect(plugins.isConfigured, isFalse);

      // Save valid HTTPS + token.
      await tester.enterText(
        find.byKey(const Key('tools-config-endpoint-field')),
        'https://plugins.example.test/v2/catalog.json',
      );
      await tester.tap(find.byKey(const Key('tools-config-save')));
      await tester.pumpAndSettle();

      expect(plugins.isConfigured, isTrue);
      expect(
        await repo.readSetting('pluginCatalogEndpoint'),
        'https://plugins.example.test/v2/catalog.json',
      );
      expect(
        repo.writes.any(
          (entry) =>
              entry.$1.contains('token') ||
              '${entry.$2}'.contains('secret-plugin-token'),
        ),
        isFalse,
      );

      // Discover and install now work.
      expect(
        tester.widget<OutlinedButton>(discoverButton).onPressed,
        isNotNull,
      );
      await tester.ensureVisible(discoverButton);
      await tester.pumpAndSettle();
      await tester.tap(discoverButton);
      await tester.pumpAndSettle();
      expect(find.text('SamplePlugin 1.0.0'), findsOneWidget);

      final installIcon = find.byIcon(Icons.download_outlined);
      await tester.ensureVisible(installIcon);
      await tester.pumpAndSettle();
      await tester.tap(installIcon);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Install').last);
      await tester.pumpAndSettle();
      expect(plugins.installCount, 1);

      // Clear disables Discover, clears catalog URI, and resets discovered list.
      final clearPluginsButton = find.byKey(
        const Key('plugin-catalog-clear-button'),
      );
      await tester.ensureVisible(clearPluginsButton);
      await tester.pumpAndSettle();
      await tester.tap(clearPluginsButton);
      await tester.pumpAndSettle();
      expect(plugins.isConfigured, isFalse);
      expect(await repo.readSetting('pluginCatalogEndpoint'), isNull);
      expect(find.byIcon(Icons.download_outlined), findsNothing);
      expect(tester.widget<OutlinedButton>(discoverButton).onPressed, isNull);
      await tester.pump(const Duration(seconds: 5));
    },
  );
}

Widget _toolsApp(
  PlatformServiceBundle services, {
  Locale? locale,
  StitchEngineGateway? engine,
  ProjectSummary? currentProject,
  AppIndexRepository? repository,
}) {
  return ProviderScope(
    overrides: [
      platformServicesProvider.overrideWithValue(services),
      if (engine != null) stitchEngineProvider.overrideWithValue(engine),
      if (currentProject != null)
        currentProjectProvider.overrideWith((_) => currentProject),
      if (repository != null)
        appIndexRepositoryProvider.overrideWithValue(repository),
    ],
    child: MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const AdvancedToolsScreen(),
    ),
  );
}

class _FakeImportService implements ImportService {
  @override
  Future<List<PlatformAsset>> pickImages({bool allowMultiple = true}) async => [
    const PlatformAsset(
      id: 'ocr-image',
      displayName: 'ocr.png',
      localPath: '/tmp/ocr.png',
      originalReference: '/tmp/ocr.png',
      sourcePlatform: StitchPlatform.linux,
    ),
  ];

  @override
  Future<List<PlatformAsset>> receiveSharedImages() async => const [];
}

class _FakeOcrService implements OcrService {
  int callCount = 0;
  String? lastLanguage;
  ServiceCancellationToken? lastToken;

  @override
  bool get isAvailable => true;

  @override
  Future<List<String>> listAvailableLanguages() async => const ['eng', 'spa'];

  @override
  Future<OcrResult> recognize(
    String localPath, {
    String language = 'eng',
    ServiceCancellationToken? cancellationToken,
  }) {
    callCount++;
    lastLanguage = language;
    lastToken = cancellationToken;
    return Future.value(
      OcrResult(
        language: language,
        text: 'Hello from OCR',
        blocks: const [
          OcrTextBlock(
            text: 'Hello',
            left: 0,
            top: 0,
            width: 40,
            height: 20,
            confidence: 0.99,
          ),
        ],
      ),
    );
  }
}

class _FakeWebPageCaptureService implements WebPageCaptureService {
  final String localPath;
  int callCount = 0;
  ServiceCancellationToken? lastToken;
  PlatformServiceException? error;

  _FakeWebPageCaptureService({this.localPath = '/tmp/web-capture.png'});

  @override
  bool get isAvailable => true;

  @override
  Future<CapturedMedia> capture(
    Uri uri, {
    WebPageCaptureOptions options = const WebPageCaptureOptions(),
    ServiceCancellationToken? cancellationToken,
  }) async {
    callCount++;
    lastToken = cancellationToken;
    final failure = error;
    if (failure != null) throw failure;
    return CapturedMedia(
      localPath: localPath,
      displayName: 'web-capture.png',
      mimeType: 'image/png',
      capturedAtUtc: DateTime.utc(2026),
    );
  }
}

class _FakeCloudSyncService implements ProjectCloudSyncService {
  int pushCount = 0;

  @override
  bool get isConfigured => true;

  @override
  Future<CloudSyncReceipt> pushProject({
    required String projectId,
    required String projectDirectory,
    ServiceCancellationToken? cancellationToken,
  }) async {
    pushCount++;
    return CloudSyncReceipt(
      projectId: projectId,
      revision: 'revision-1',
      completedAtUtc: DateTime.utc(2026),
      uploaded: true,
    );
  }

  @override
  Future<CloudSyncReceipt> pullProject({
    required String projectId,
    required String projectDirectory,
    ServiceCancellationToken? cancellationToken,
  }) async => CloudSyncReceipt(
    projectId: projectId,
    revision: 'revision-1',
    completedAtUtc: DateTime.utc(2026),
    uploaded: false,
  );
}

class _FakeMockupService implements DeviceMockupCatalogService {
  const _FakeMockupService();

  @override
  List<DeviceMockupDefinition> get definitions => const [
    DeviceMockupDefinition(
      id: 'phone',
      label: 'Phone portrait',
      frameWidth: 1170,
      frameHeight: 2430,
      screenLeft: 60,
      screenTop: 120,
      screenWidth: 1050,
      screenHeight: 2190,
      cornerRadius: 64,
    ),
  ];
}

class _FakePluginService implements PluginCatalogService {
  int installCount = 0;
  final List<InstalledPlugin> installed = [];
  final List<String> uninstalledIds = [];

  @override
  bool get isConfigured => true;

  @override
  Future<List<PluginManifest>> discover({
    ServiceCancellationToken? cancellationToken,
  }) async => [
    PluginManifest(
      id: 'sample.plugin',
      name: 'SamplePlugin',
      version: '1.0.0',
      artifactUri: Uri.parse('https://plugins.example.test/sample.plugin'),
      artifactSha256: '0' * 64,
      permissions: const ['project.read', 'project.write'],
    ),
  ];

  @override
  Future<InstalledPlugin> install(
    PluginManifest manifest, {
    ServiceCancellationToken? cancellationToken,
  }) async {
    installCount++;
    final entry = InstalledPlugin(
      manifest: manifest,
      localPath: '/tmp/plugin.artifact',
    );
    installed.removeWhere((item) => item.manifest.id == manifest.id);
    installed.add(entry);
    return entry;
  }

  @override
  Future<List<InstalledPlugin>> listInstalled() async =>
      List.unmodifiable(installed);

  @override
  Future<void> uninstall(String pluginId) async {
    uninstalledIds.add(pluginId);
    installed.removeWhere((item) => item.manifest.id == pluginId);
  }
}

class _FakeLiveCaptureService implements LiveCaptureService {
  final _FakeLiveCaptureHandle handle;

  _FakeLiveCaptureService({bool isTemporary = true})
    : handle = _FakeLiveCaptureHandle(isTemporary: isTemporary);

  @override
  LiveCaptureBackend get backend => LiveCaptureBackend.ffmpegFallback;

  @override
  bool get isAvailable => true;

  @override
  Future<LiveCaptureHandle> start({
    LiveCaptureOptions options = const LiveCaptureOptions(),
  }) async => handle;
}

class _FakeLiveCaptureHandle implements LiveCaptureHandle {
  final bool isTemporary;
  bool cancelled = false;
  bool stopped = false;

  _FakeLiveCaptureHandle({this.isTemporary = true});

  @override
  LiveCaptureBackend get backend => LiveCaptureBackend.ffmpegFallback;

  @override
  Future<void> cancel() async {
    cancelled = true;
  }

  @override
  String get id => 'fake-capture';

  @override
  Future<CapturedMedia> stop() async {
    stopped = true;
    return CapturedMedia(
      localPath: '/tmp/capture.mp4',
      displayName: 'capture.mp4',
      mimeType: 'video/mp4',
      capturedAtUtc: DateTime.utc(2026),
      isTemporary: isTemporary,
    );
  }
}

class _RecordingTemporaryAssetService implements TemporaryAssetService {
  final List<String> releasedPaths = [];

  @override
  Future<int> releaseTemporaryAssets(List<String> localPaths) async {
    releasedPaths.addAll(localPaths);
    return localPaths.length;
  }
}

class _FakeLocalVideoStagingService implements LocalVideoStagingService {
  final List<String> stagedPaths = [];

  List<VideoFrameAsset> _framesFor(String source) => [
    for (var index = 0; index < 3; index++)
      VideoFrameAsset(
        timestampMs: index * 250,
        asset: PlatformAsset(
          id: 'staged-frame-$index',
          displayName: 'Frame ${index + 1}',
          localPath: '/tmp/staged-frame-$index.png',
          originalReference: source,
          sourcePlatform: StitchPlatform.linux,
          mimeType: 'image/png',
          isTemporary: true,
        ),
      ),
  ];

  @override
  Future<VideoImportBatch?> pickVideo({
    int maximumFrames = 120,
    int byteQuota = defaultVideoImportByteQuota,
    VideoImportCancellationToken? cancellationToken,
    void Function(VideoImportProgress progress)? onProgress,
  }) async => stageVideoFile('/tmp/picked.mp4');

  @override
  Future<VideoImportBatch> stageVideoFile(
    String localPath, {
    int maximumFrames = 120,
    int byteQuota = defaultVideoImportByteQuota,
    VideoImportCancellationToken? cancellationToken,
    void Function(VideoImportProgress progress)? onProgress,
  }) async {
    stagedPaths.add(localPath);
    return VideoImportBatch(
      displayName: 'Capture',
      originalReference: localPath,
      durationMs: 750,
      frames: _framesFor(localPath),
    );
  }
}

class _RecordedMockupCall {
  final String projectId;
  final String mockupId;
  final String outputPath;
  final MockupFitMode fitMode;
  final bool includeAnnotations;
  final int? memoryBudgetMiB;

  const _RecordedMockupCall({
    required this.projectId,
    required this.mockupId,
    required this.outputPath,
    required this.fitMode,
    required this.includeAnnotations,
    required this.memoryBudgetMiB,
  });
}

class _FakeVideoAndMockupEngine extends UnavailableStitchEngineGateway {
  final List<_RecordedMockupCall> mockupCalls = [];
  final List<String> mockupPreviewRequests = [];
  final List<String> cancelledOperationIds = [];
  final StreamController<MockupOperationUpdate>? mockupStreamController;

  _FakeVideoAndMockupEngine({this.mockupStreamController});

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  Future<void> cancelOperation(String operationId) async {
    cancelledOperationIds.add(operationId);
  }

  @override
  Stream<VideoSelectionOperationUpdate> selectVideoKeyframes(
    List<VideoFrameDraft> frames,
  ) async* {
    yield const VideoSelectionOperationUpdate(
      status: OperationStatus(
        operationId: 'video-op',
        phase: OperationPhase.succeeded,
        progress: 1,
        message: 'Selected keyframes',
      ),
      result: VideoKeyframeSelectionResult(
        inputFrameCount: 3,
        removedDuplicateCount: 1,
        selectedFrameIds: ['staged-frame-0', 'staged-frame-2'],
        segments: [
          VideoSelectionSegment(
            direction: VideoScrollDirection.forward,
            frameIds: ['staged-frame-0', 'staged-frame-2'],
            startTimestampMs: 0,
            endTimestampMs: 500,
          ),
        ],
        boundaries: [],
        pairEvidence: [],
      ),
    );
  }

  @override
  Future<MockupExportReceipt> requestMockupPreview(
    String projectId, {
    required String presetId,
    MockupFitMode fitMode = MockupFitMode.coverTop,
    bool includeAnnotations = true,
    int maxDimension = mockupPreviewMaxDimension,
    int? memoryBudgetMiB,
  }) async {
    mockupPreviewRequests.add('$projectId:$presetId:${fitMode.name}');
    return MockupExportReceipt(
      outputPath: '/tmp/mockup-preview-$presetId.png',
      width: 400,
      height: 800,
      mockupId: presetId,
    );
  }

  @override
  Stream<MockupOperationUpdate> exportProjectMockup(
    String projectId, {
    required String mockupId,
    required String outputPath,
    MockupFitMode fitMode = MockupFitMode.coverTop,
    bool includeAnnotations = true,
    int? memoryBudgetMiB,
  }) {
    mockupCalls.add(
      _RecordedMockupCall(
        projectId: projectId,
        mockupId: mockupId,
        outputPath: outputPath,
        fitMode: fitMode,
        includeAnnotations: includeAnnotations,
        memoryBudgetMiB: memoryBudgetMiB,
      ),
    );
    final controller = mockupStreamController;
    if (controller != null) return controller.stream;
    return Stream<MockupOperationUpdate>.fromIterable([
      const MockupOperationUpdate(
        status: OperationStatus(
          operationId: 'mockup-op',
          phase: OperationPhase.queued,
          progress: 0,
          message: 'Queued',
        ),
      ),
      MockupOperationUpdate(
        status: const OperationStatus(
          operationId: 'mockup-op',
          phase: OperationPhase.succeeded,
          progress: 1,
          message: 'Done',
        ),
        receipt: MockupExportReceipt(
          outputPath: outputPath,
          width: 400,
          height: 800,
          mockupId: mockupId,
        ),
      ),
    ]);
  }
}

class _FakeExportDestinationService implements ExportDestinationService {
  final String? selectedPath;
  String? lastSuggestedName;
  String? lastExtension;

  _FakeExportDestinationService({this.selectedPath});

  @override
  Future<String?> selectExportPath({
    required String suggestedName,
    required String extension,
  }) async {
    lastSuggestedName = suggestedName;
    lastExtension = extension;
    return selectedPath;
  }

  @override
  Future<String> finalizeEngineOutput(String sourcePath) async => sourcePath;
}

class _FakeOpenLocationService implements OpenLocationService {
  final List<String> openedPaths = [];

  @override
  Future<void> openContainingFolder(String path) async {
    openedPaths.add(path);
  }
}

class _RecordingAppIndexRepository extends AppIndexRepository {
  final List<(String, Object?)> writes = [];
  final Map<String, Object?> _seeded = {};

  _RecordingAppIndexRepository() : super.disabled();

  void seedSetting(String key, Object? value) {
    _seeded[key] = value;
  }

  @override
  Future<Object?> readSetting(String key) async {
    if (_seeded.containsKey(key)) return _seeded[key];
    return super.readSetting(key);
  }

  @override
  Future<void> writeSetting(String key, Object? value) async {
    _seeded.remove(key);
    writes.add((key, value));
    await super.writeSetting(key, value);
  }
}

class _FakeConfigurableCloudSyncService
    implements ConfigurableProjectCloudSyncService {
  Uri? _endpoint;
  bool _hasToken = false;
  int pushCount = 0;

  @override
  bool get isConfigured => _endpoint != null && _hasToken;

  @override
  Uri? get configuredEndpoint => _endpoint;

  @override
  bool get hasBearerToken => _hasToken;

  @override
  void configure({required Uri endpoint, required String bearerToken}) {
    _endpoint = endpoint;
    _hasToken = bearerToken.trim().isNotEmpty;
  }

  @override
  void clearConfiguration() {
    _endpoint = null;
    _hasToken = false;
  }

  @override
  Future<CloudSyncReceipt> pushProject({
    required String projectId,
    required String projectDirectory,
    ServiceCancellationToken? cancellationToken,
  }) async {
    pushCount++;
    return CloudSyncReceipt(
      projectId: projectId,
      revision: 'revision-1',
      completedAtUtc: DateTime.utc(2026),
      uploaded: true,
    );
  }

  @override
  Future<CloudSyncReceipt> pullProject({
    required String projectId,
    required String projectDirectory,
    ServiceCancellationToken? cancellationToken,
  }) async => CloudSyncReceipt(
    projectId: projectId,
    revision: 'revision-1',
    completedAtUtc: DateTime.utc(2026),
    uploaded: false,
  );
}

class _FakeConfigurablePluginCatalogService
    implements ConfigurablePluginCatalogService {
  Uri? _catalogUri;
  bool _hasToken = false;
  int installCount = 0;
  final List<InstalledPlugin> _installed = [];

  @override
  bool get isConfigured => _catalogUri != null && _hasToken;

  @override
  Uri? get configuredCatalogUri => _catalogUri;

  @override
  bool get hasBearerToken => _hasToken;

  @override
  void configure({required Uri catalogUri, required String bearerToken}) {
    _catalogUri = catalogUri;
    _hasToken = bearerToken.trim().isNotEmpty;
  }

  @override
  void clearConfiguration() {
    _catalogUri = null;
    _hasToken = false;
  }

  @override
  Future<List<PluginManifest>> discover({
    ServiceCancellationToken? cancellationToken,
  }) async => [
    PluginManifest(
      id: 'sample.plugin',
      name: 'SamplePlugin',
      version: '1.0.0',
      artifactUri: Uri.parse('https://plugins.example.test/sample.plugin'),
      artifactSha256: '0' * 64,
      permissions: const ['project.read', 'project.write'],
    ),
  ];

  @override
  Future<InstalledPlugin> install(
    PluginManifest manifest, {
    ServiceCancellationToken? cancellationToken,
  }) async {
    installCount++;
    final entry = InstalledPlugin(
      manifest: manifest,
      localPath: '/tmp/plugin.artifact',
    );
    _installed.removeWhere((item) => item.manifest.id == manifest.id);
    _installed.add(entry);
    return entry;
  }

  @override
  Future<List<InstalledPlugin>> listInstalled() async =>
      List.unmodifiable(_installed);

  @override
  Future<void> uninstall(String pluginId) async {
    _installed.removeWhere((item) => item.manifest.id == pluginId);
  }
}
