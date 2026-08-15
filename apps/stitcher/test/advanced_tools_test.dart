import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/features/tools/advanced_tools_screen.dart';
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
    final ocrButton = find.widgetWithText(
      FilledButton,
      'Choose an image and read text',
    );
    await tester.scrollUntilVisible(
      ocrButton,
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(ocrButton);
    await tester.pumpAndSettle();

    expect(ocr.callCount, 1);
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
        'Captura de pantalla en directo no está disponible o no está configurado en esta plataforma.',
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
    expect(
      find.text('web_capture_timeout: The loopback browser timed out.'),
      findsOneWidget,
    );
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

    final pushButton = find.widgetWithText(OutlinedButton, 'Push');
    await tester.pumpAndSettle();
    await tester.ensureVisible(pushButton);
    await tester.pump();
    await tester.tap(pushButton);
    await tester.pumpAndSettle();
    expect(cloud.pushCount, 1);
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
}

Widget _toolsApp(PlatformServiceBundle services, {Locale? locale}) {
  return ProviderScope(
    overrides: [platformServicesProvider.overrideWithValue(services)],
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

  @override
  bool get isAvailable => true;

  @override
  Future<OcrResult> recognize(String localPath, {String language = 'eng'}) {
    callCount++;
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
  int callCount = 0;
  PlatformServiceException? error;

  @override
  bool get isAvailable => true;

  @override
  Future<CapturedMedia> capture(
    Uri uri, {
    WebPageCaptureOptions options = const WebPageCaptureOptions(),
  }) async {
    callCount++;
    final failure = error;
    if (failure != null) throw failure;
    return CapturedMedia(
      localPath: '/tmp/web-capture.png',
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
      assetPath: 'assets/mockups/phone-portrait.png',
      screenLeft: 1,
      screenTop: 1,
      screenWidth: 100,
      screenHeight: 200,
      cornerRadius: 8,
    ),
  ];
}

class _FakePluginService implements PluginCatalogService {
  int installCount = 0;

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
    return InstalledPlugin(
      manifest: manifest,
      localPath: '/tmp/plugin.artifact',
    );
  }
}

class _FakeLiveCaptureService implements LiveCaptureService {
  final _FakeLiveCaptureHandle handle = _FakeLiveCaptureHandle();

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
  bool cancelled = false;
  bool stopped = false;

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
    );
  }
}
