import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test('endpoint config toString redacts bearer token and URI userInfo', () {
    const cloudToken = 'super-secret-cloud-token-123';
    const pluginToken = 'super-secret-plugin-token-456';

    final cloudConfig = CloudSyncEndpointConfig(
      endpoint: Uri.parse('https://alice:url-secret@sync.example.test/api'),
      bearerToken: cloudToken,
    );
    final pluginConfig = PluginCatalogEndpointConfig(
      catalogUri: Uri.parse(
        'https://bob:catalog-secret@plugins.example.test/catalog.json',
      ),
      bearerToken: pluginToken,
    );

    final cloudText = cloudConfig.toString();
    final pluginText = pluginConfig.toString();
    expect(cloudText, contains('sync.example.test'));
    expect(cloudText, isNot(contains(cloudToken)));
    expect(cloudText, isNot(contains('url-secret')));
    expect(cloudText, contains('[REDACTED]'));

    expect(pluginText, contains('plugins.example.test'));
    expect(pluginText, isNot(contains(pluginToken)));
    expect(pluginText, isNot(contains('catalog-secret')));
    expect(pluginText, contains('[REDACTED]'));
  });

  test(
    'PlatformServiceBundle.supports reflects runtime cloud and plugin config',
    () {
      final cloud = _FakeConfigurableCloudSyncService();
      final plugins = _FakeConfigurablePluginCatalogService();
      final bundle = PlatformServiceBundle(
        platform: StitchPlatform.linux,
        platformLabel: 'Linux',
        capabilities: const {},
        cloudSyncService: cloud,
        pluginCatalogService: plugins,
      );

      expect(bundle.supports(PlatformCapability.canCloudSync), isFalse);
      expect(bundle.supports(PlatformCapability.canInstallPlugins), isFalse);

      cloud.configure(
        endpoint: Uri.parse('https://sync.example.test/api'),
        bearerToken: 'token-1',
      );
      plugins.configure(
        catalogUri: Uri.parse('https://plugins.example.test/catalog.json'),
        bearerToken: 'token-2',
      );

      expect(bundle.supports(PlatformCapability.canCloudSync), isTrue);
      expect(bundle.supports(PlatformCapability.canInstallPlugins), isTrue);

      cloud.clearConfiguration();
      plugins.clearConfiguration();

      expect(bundle.supports(PlatformCapability.canCloudSync), isFalse);
      expect(bundle.supports(PlatformCapability.canInstallPlugins), isFalse);
    },
  );

  test(
    'PlatformServiceBundle.supports defers cloud/plugin support strictly to isConfigured',
    () {
      const staticCloudUnconfigured = _StaticCloudSyncService(
        configured: false,
      );
      const staticCloudConfigured = _StaticCloudSyncService(configured: true);
      const staticPluginsConfigured = _StaticPluginCatalogService(
        configured: true,
      );
      final unconfiguredBundle = PlatformServiceBundle(
        platform: StitchPlatform.linux,
        platformLabel: 'Linux',
        capabilities: const {PlatformCapability.canCloudSync},
        cloudSyncService: staticCloudUnconfigured,
        pluginCatalogService: staticPluginsConfigured,
      );

      expect(
        unconfiguredBundle.supports(PlatformCapability.canCloudSync),
        isFalse,
      );
      expect(
        unconfiguredBundle.supports(PlatformCapability.canInstallPlugins),
        isTrue,
      );

      final configuredBundle = PlatformServiceBundle(
        platform: StitchPlatform.linux,
        platformLabel: 'Linux',
        capabilities: const {},
        cloudSyncService: staticCloudConfigured,
        pluginCatalogService: const _StaticPluginCatalogService(
          configured: false,
        ),
      );
      expect(
        configuredBundle.supports(PlatformCapability.canCloudSync),
        isTrue,
      );
      expect(
        configuredBundle.supports(PlatformCapability.canInstallPlugins),
        isFalse,
      );
      expect(
        PlatformServiceBundle.unsupported().supports(
          PlatformCapability.canCloudSync,
        ),
        isFalse,
      );
      expect(
        PlatformServiceBundle.unsupported().supports(
          PlatformCapability.canInstallPlugins,
        ),
        isFalse,
      );
    },
  );

  test(
    'PlatformServiceBundle enforces capability invariants and runtime availability',
    () {
      expect(
        () => PlatformServiceBundle(
          platform: StitchPlatform.android,
          platformLabel: 'Android',
          capabilities: const {PlatformCapability.canReceiveSharedImages},
        ),
        throwsAssertionError,
      );
      expect(
        () => PlatformServiceBundle(
          platform: StitchPlatform.linux,
          platformLabel: 'Linux',
          capabilities: const {PlatformCapability.canUseDeviceMockups},
        ),
        throwsAssertionError,
      );
      expect(
        () => PlatformServiceBundle(
          platform: StitchPlatform.linux,
          platformLabel: 'Linux',
          capabilities: const {PlatformCapability.canLiveCapture},
          liveCaptureService: _MutableLiveCaptureService(available: false),
        ),
        throwsAssertionError,
      );
      expect(
        () => PlatformServiceBundle(
          platform: StitchPlatform.linux,
          platformLabel: 'Linux',
          capabilities: const {PlatformCapability.canCaptureWebPages},
          webPageCaptureService: _MutableWebCaptureService(available: false),
        ),
        throwsAssertionError,
      );
      expect(
        () => PlatformServiceBundle(
          platform: StitchPlatform.linux,
          platformLabel: 'Linux',
          capabilities: const {PlatformCapability.canOcr},
          ocrService: _MutableOcrService(available: false),
        ),
        throwsAssertionError,
      );

      final live = _MutableLiveCaptureService(available: true);
      final web = _MutableWebCaptureService(available: true);
      final ocr = _MutableOcrService(available: true);
      final bundle = PlatformServiceBundle(
        platform: StitchPlatform.linux,
        platformLabel: 'Linux',
        capabilities: const {
          PlatformCapability.canLiveCapture,
          PlatformCapability.canCaptureWebPages,
          PlatformCapability.canOcr,
        },
        liveCaptureService: live,
        webPageCaptureService: web,
        ocrService: ocr,
      );

      expect(bundle.supports(PlatformCapability.canLiveCapture), isTrue);
      expect(bundle.supports(PlatformCapability.canCaptureWebPages), isTrue);
      expect(bundle.supports(PlatformCapability.canOcr), isTrue);

      live.available = false;
      web.available = false;
      ocr.available = false;
      expect(bundle.supports(PlatformCapability.canLiveCapture), isFalse);
      expect(bundle.supports(PlatformCapability.canCaptureWebPages), isFalse);
      expect(bundle.supports(PlatformCapability.canOcr), isFalse);
    },
  );

  test(
    'PlatformServiceBundle.dispose releases all disposable services even on error',
    () async {
      final disposed = <String>[];
      final bundle = PlatformServiceBundle(
        platform: StitchPlatform.linux,
        platformLabel: 'Linux',
        capabilities: const {},
        cloudSyncService: _DisposableCloudSyncService(
          onDispose: () async {
            disposed.add('cloud');
            throw StateError('cloud close failed');
          },
        ),
        pluginCatalogService: _DisposablePluginCatalogService(
          onDispose: () async => disposed.add('plugins'),
        ),
        ocrService: _DisposableOcrService(
          onDispose: () async => disposed.add('ocr'),
        ),
        onDispose: () async => disposed.add('callback'),
      );

      await bundle.dispose();

      expect(disposed, ['ocr', 'cloud', 'plugins', 'callback']);
    },
  );

  test('LiveCaptureOptions enforces duration, fps, and resolution bounds', () {
    LiveCaptureOptions buildOptions({
      Duration maxDuration = const Duration(minutes: 5),
      int framesPerSecond = 30,
      int maxWidth = 1920,
      int maxHeight = 1080,
    }) => LiveCaptureOptions(
      maxDuration: maxDuration,
      framesPerSecond: framesPerSecond,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );

    const valid = LiveCaptureOptions(
      maxDuration: Duration(minutes: 5),
      framesPerSecond: 60,
      maxWidth: 2560,
      maxHeight: 2560,
    );
    expect(valid.maxWidth, 2560);
    expect(valid.isValid, isTrue);
    expect(valid.validate, returnsNormally);

    const zeroDuration = LiveCaptureOptions(maxDuration: Duration.zero);
    expect(zeroDuration.isValid, isFalse);
    expect(zeroDuration.validate, throwsRangeError);

    const overDuration = LiveCaptureOptions(
      maxDuration: Duration(minutes: 5, seconds: 1),
    );
    expect(overDuration.isValid, isFalse);
    expect(overDuration.validate, throwsRangeError);

    expect(() => buildOptions(framesPerSecond: 0), throwsAssertionError);
    expect(() => buildOptions(framesPerSecond: 61), throwsAssertionError);
    expect(() => buildOptions(maxWidth: 0), throwsAssertionError);
    expect(() => buildOptions(maxWidth: 2561), throwsAssertionError);
    expect(() => buildOptions(maxHeight: 0), throwsAssertionError);
    expect(() => buildOptions(maxHeight: 2561), throwsAssertionError);
  });

  test(
    'BuiltInDeviceMockupCatalogService matches Rust stitch_render::mockup geometry',
    () {
      const catalog = BuiltInDeviceMockupCatalogService();
      final definitions = catalog.definitions;

      expect(definitions.map((d) => d.id).toList(), const [
        'phone-portrait',
        'tablet-landscape',
        'browser-window',
        'desktop-laptop',
      ]);
      for (final definition in definitions) {
        expect(definition.assetPath, isNull);
        expect(definition.frameWidth, greaterThan(0));
        expect(definition.frameHeight, greaterThan(0));
        expect(definition.screenLeft, greaterThanOrEqualTo(0));
        expect(definition.screenTop, greaterThanOrEqualTo(0));
        expect(definition.screenWidth, greaterThan(0));
        expect(definition.screenHeight, greaterThan(0));
        expect(
          definition.screenLeft + definition.screenWidth,
          lessThanOrEqualTo(definition.frameWidth),
        );
        expect(
          definition.screenTop + definition.screenHeight,
          lessThanOrEqualTo(definition.frameHeight),
        );
        expect(definition.cornerRadius, greaterThanOrEqualTo(0));
      }

      final rustMockup = _findRepoFile('crates/stitch_render/src/mockup.rs');
      expect(
        rustMockup,
        isNotNull,
        reason: 'crates/stitch_render/src/mockup.rs must be present in repo',
      );
      final source = rustMockup!.readAsStringSync();

      final idMatches = RegExp(
        r'Self::(\w+)\s*=>\s*"([a-z-]+)"',
      ).allMatches(source);
      final variantToId = <String, String>{
        for (final match in idMatches) match.group(1)!: match.group(2)!,
      };
      expect(variantToId, hasLength(4));

      final dimMatches = RegExp(
        r'Self::(\w+)\s*=>\s*\((\d+),\s*(\d+)\)',
      ).allMatches(source);
      final rustDims = <String, (int, int)>{
        for (final match in dimMatches)
          variantToId[match.group(1)!]!: (
            int.parse(match.group(2)!),
            int.parse(match.group(3)!),
          ),
      };

      final specMatches = RegExp(
        r'Self::(\w+)\s*=>\s*DeviceMockupSpec\s*\{'
        r'[^}]*screen_left:\s*(\d+),'
        r'[^}]*screen_top:\s*(\d+),'
        r'[^}]*screen_width:\s*(\d+),'
        r'[^}]*screen_height:\s*(\d+),'
        r'[^}]*corner_radius:\s*(\d+),',
        dotAll: true,
      ).allMatches(source);
      final rustSpecs = <String, List<int>>{
        for (final match in specMatches)
          variantToId[match.group(1)!]!: [
            int.parse(match.group(2)!),
            int.parse(match.group(3)!),
            int.parse(match.group(4)!),
            int.parse(match.group(5)!),
            int.parse(match.group(6)!),
          ],
      };

      expect(rustDims.keys.toSet(), definitions.map((d) => d.id).toSet());
      expect(rustSpecs.keys.toSet(), definitions.map((d) => d.id).toSet());

      for (final def in definitions) {
        final dims = rustDims[def.id]!;
        final spec = rustSpecs[def.id]!;
        expect(def.frameWidth, dims.$1, reason: '${def.id} frameWidth');
        expect(def.frameHeight, dims.$2, reason: '${def.id} frameHeight');
        expect(def.screenLeft, spec[0].toDouble(), reason: '${def.id} left');
        expect(def.screenTop, spec[1].toDouble(), reason: '${def.id} top');
        expect(def.screenWidth, spec[2].toDouble(), reason: '${def.id} width');
        expect(
          def.screenHeight,
          spec[3].toDouble(),
          reason: '${def.id} height',
        );
        expect(
          def.cornerRadius,
          spec[4].toDouble(),
          reason: '${def.id} cornerRadius',
        );
      }
    },
  );
}

File? _findRepoFile(String relativePath) {
  var current = Directory.current.absolute;
  for (var depth = 0; depth < 6; depth++) {
    final candidate = File(p.join(current.path, relativePath));
    if (candidate.existsSync()) return candidate;
    final parent = current.parent;
    if (parent.path == current.path) break;
    current = parent;
  }
  return null;
}

class _FakeConfigurableCloudSyncService
    implements ConfigurableProjectCloudSyncService {
  Uri? _endpoint;
  bool _hasToken = false;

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
  }) => throw UnimplementedError();

  @override
  Future<CloudSyncReceipt> pullProject({
    required String projectId,
    required String projectDirectory,
    ServiceCancellationToken? cancellationToken,
  }) => throw UnimplementedError();
}

class _FakeConfigurablePluginCatalogService
    implements ConfigurablePluginCatalogService {
  Uri? _catalogUri;
  bool _hasToken = false;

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
  }) => throw UnimplementedError();

  @override
  Future<InstalledPlugin> install(
    PluginManifest manifest, {
    ServiceCancellationToken? cancellationToken,
  }) => throw UnimplementedError();

  @override
  Future<List<InstalledPlugin>> listInstalled() async => const [];

  @override
  Future<void> uninstall(String pluginId) async {}
}

class _StaticCloudSyncService implements ProjectCloudSyncService {
  final bool configured;

  const _StaticCloudSyncService({required this.configured});

  @override
  bool get isConfigured => configured;

  @override
  Future<CloudSyncReceipt> pushProject({
    required String projectId,
    required String projectDirectory,
    ServiceCancellationToken? cancellationToken,
  }) => throw UnimplementedError();

  @override
  Future<CloudSyncReceipt> pullProject({
    required String projectId,
    required String projectDirectory,
    ServiceCancellationToken? cancellationToken,
  }) => throw UnimplementedError();
}

class _StaticPluginCatalogService implements PluginCatalogService {
  final bool configured;

  const _StaticPluginCatalogService({required this.configured});

  @override
  bool get isConfigured => configured;

  @override
  Future<List<PluginManifest>> discover({
    ServiceCancellationToken? cancellationToken,
  }) => throw UnimplementedError();

  @override
  Future<InstalledPlugin> install(
    PluginManifest manifest, {
    ServiceCancellationToken? cancellationToken,
  }) => throw UnimplementedError();

  @override
  Future<List<InstalledPlugin>> listInstalled() async => const [];

  @override
  Future<void> uninstall(String pluginId) async {}
}

class _MutableLiveCaptureService implements LiveCaptureService {
  bool available;

  _MutableLiveCaptureService({required this.available});

  @override
  bool get isAvailable => available;

  @override
  LiveCaptureBackend get backend => LiveCaptureBackend.ffmpegFallback;

  @override
  Future<LiveCaptureHandle> start({
    LiveCaptureOptions options = const LiveCaptureOptions(),
  }) => throw UnimplementedError();
}

class _MutableWebCaptureService implements WebPageCaptureService {
  bool available;

  _MutableWebCaptureService({required this.available});

  @override
  bool get isAvailable => available;

  @override
  Future<CapturedMedia> capture(
    Uri uri, {
    WebPageCaptureOptions options = const WebPageCaptureOptions(),
    ServiceCancellationToken? cancellationToken,
  }) => throw UnimplementedError();
}

class _MutableOcrService implements OcrService {
  bool available;

  _MutableOcrService({required this.available});

  @override
  bool get isAvailable => available;

  @override
  Future<List<String>> listAvailableLanguages() async => const ['eng'];

  @override
  Future<OcrResult> recognize(
    String localPath, {
    String language = 'eng',
    ServiceCancellationToken? cancellationToken,
  }) => throw UnimplementedError();
}

class _DisposableCloudSyncService extends _StaticCloudSyncService
    implements DisposablePlatformService {
  final Future<void> Function() onDispose;

  const _DisposableCloudSyncService({required this.onDispose})
    : super(configured: false);

  @override
  Future<void> dispose() => onDispose();
}

class _DisposablePluginCatalogService extends _StaticPluginCatalogService
    implements DisposablePlatformService {
  final Future<void> Function() onDispose;

  const _DisposablePluginCatalogService({required this.onDispose})
    : super(configured: false);

  @override
  Future<void> dispose() => onDispose();
}

class _DisposableOcrService extends _MutableOcrService
    implements DisposablePlatformService {
  final Future<void> Function() onDispose;

  _DisposableOcrService({required this.onDispose}) : super(available: false);

  @override
  Future<void> dispose() => onDispose();
}
