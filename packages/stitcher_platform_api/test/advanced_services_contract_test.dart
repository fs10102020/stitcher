import 'package:flutter_test/flutter_test.dart';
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
    'PlatformServiceBundle.supports keeps compatibility for static overrides',
    () {
      final staticCloud = _StaticCloudSyncService(configured: false);
      final staticPlugins = _StaticPluginCatalogService(configured: true);
      final bundle = PlatformServiceBundle(
        platform: StitchPlatform.linux,
        platformLabel: 'Linux',
        capabilities: const {PlatformCapability.canCloudSync},
        cloudSyncService: staticCloud,
        pluginCatalogService: staticPlugins,
      );

      expect(bundle.supports(PlatformCapability.canCloudSync), isTrue);
      expect(bundle.supports(PlatformCapability.canInstallPlugins), isTrue);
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
}
