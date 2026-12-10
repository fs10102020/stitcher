/// Cross-platform contracts for capabilities that sit beside the core stitch
/// workflow. Implementations belong in platform adapter packages; the
/// Flutter feature layer only sees these bounded, serializable values.

export 'mockup_catalog.dart';

enum LiveCaptureBackend {
  androidMediaProjection,
  windowsGraphicsCapture,
  linuxPipeWire,
  ffmpegFallback,
}

class LiveCaptureOptions {
  static const Duration maxAllowedDuration = Duration(minutes: 5);
  static const int maxAllowedFramesPerSecond = 60;
  static const int maxAllowedDimension = 2560;

  final Duration maxDuration;
  final int framesPerSecond;
  final int maxWidth;
  final int maxHeight;
  final bool includeAudio;

  const LiveCaptureOptions({
    this.maxDuration = maxAllowedDuration,
    this.framesPerSecond = 30,
    this.maxWidth = 1920,
    this.maxHeight = 1080,
    this.includeAudio = false,
  }) : assert(
         framesPerSecond > 0 && framesPerSecond <= maxAllowedFramesPerSecond,
       ),
       assert(maxWidth > 0 && maxWidth <= maxAllowedDimension),
       assert(maxHeight > 0 && maxHeight <= maxAllowedDimension);

  bool get isValid =>
      maxDuration > Duration.zero &&
      maxDuration <= maxAllowedDuration &&
      framesPerSecond > 0 &&
      framesPerSecond <= maxAllowedFramesPerSecond &&
      maxWidth > 0 &&
      maxWidth <= maxAllowedDimension &&
      maxHeight > 0 &&
      maxHeight <= maxAllowedDimension;

  /// Validates runtime bounds, including [maxDuration] which Dart cannot
  /// compare inside a `const` constructor initializer.
  void validate() {
    if (maxDuration <= Duration.zero || maxDuration > maxAllowedDuration) {
      throw RangeError.value(
        maxDuration.inMilliseconds,
        'maxDuration',
        'Must be greater than 0 and at most ${maxAllowedDuration.inMinutes} minutes.',
      );
    }
    if (framesPerSecond <= 0 || framesPerSecond > maxAllowedFramesPerSecond) {
      throw RangeError.range(
        framesPerSecond,
        1,
        maxAllowedFramesPerSecond,
        'framesPerSecond',
      );
    }
    if (maxWidth <= 0 || maxWidth > maxAllowedDimension) {
      throw RangeError.range(maxWidth, 1, maxAllowedDimension, 'maxWidth');
    }
    if (maxHeight <= 0 || maxHeight > maxAllowedDimension) {
      throw RangeError.range(maxHeight, 1, maxAllowedDimension, 'maxHeight');
    }
  }
}

class CapturedMedia {
  final String localPath;
  final String displayName;
  final String mimeType;
  final DateTime capturedAtUtc;
  final bool isTemporary;

  const CapturedMedia({
    required this.localPath,
    required this.displayName,
    required this.mimeType,
    required this.capturedAtUtc,
    this.isTemporary = true,
  });
}

abstract interface class LiveCaptureHandle {
  String get id;
  LiveCaptureBackend get backend;

  Future<CapturedMedia> stop();

  Future<void> cancel();
}

abstract interface class LiveCaptureService {
  bool get isAvailable;

  LiveCaptureBackend get backend;

  Future<LiveCaptureHandle> start({
    LiveCaptureOptions options = const LiveCaptureOptions(),
  });
}

class WebPageCaptureOptions {
  final int viewportWidth;
  final int viewportHeight;
  final bool fullPage;
  final int maxFullPageHeight;
  final int maxFullPageTiles;
  final int maxOutputPixels;
  final Duration timeout;
  final String? userAgent;

  const WebPageCaptureOptions({
    this.viewportWidth = 1280,
    this.viewportHeight = 900,
    this.fullPage = true,
    this.maxFullPageHeight = 8192,
    this.maxFullPageTiles = 16,
    this.maxOutputPixels = 16 * 1024 * 1024,
    this.timeout = const Duration(seconds: 30),
    this.userAgent,
  }) : assert(viewportWidth > 0 && viewportWidth <= 8192),
       assert(viewportHeight > 0 && viewportHeight <= 8192),
       assert(maxFullPageHeight >= viewportHeight && maxFullPageHeight <= 8192),
       assert(maxFullPageTiles > 0 && maxFullPageTiles <= 64),
       assert(maxOutputPixels > 0 && maxOutputPixels <= 64 * 1024 * 1024);
}

abstract interface class WebPageCaptureService {
  bool get isAvailable;

  Future<CapturedMedia> capture(
    Uri uri, {
    WebPageCaptureOptions options = const WebPageCaptureOptions(),
    ServiceCancellationToken? cancellationToken,
  });
}

class OcrTextBlock {
  final String text;
  final double left;
  final double top;
  final double width;
  final double height;
  final double confidence;

  const OcrTextBlock({
    required this.text,
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    required this.confidence,
  });
}

class OcrResult {
  final String language;
  final String text;
  final List<OcrTextBlock> blocks;

  OcrResult({
    required this.language,
    required this.text,
    required List<OcrTextBlock> blocks,
  }) : blocks = List.unmodifiable(blocks);
}

abstract interface class OcrService {
  bool get isAvailable;

  Future<List<String>> listAvailableLanguages();

  Future<OcrResult> recognize(
    String localPath, {
    String language = 'eng',
    ServiceCancellationToken? cancellationToken,
  });
}

/// Cooperative cancellation for streamed cloud and plugin operations.
/// Implementations check it between bounded chunks; no full-resolution bytes
/// are retained merely to make cancellation observable.
class ServiceCancellationToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;
}

class CloudSyncReceipt {
  final String projectId;
  final String revision;
  final DateTime completedAtUtc;
  final bool uploaded;

  const CloudSyncReceipt({
    required this.projectId,
    required this.revision,
    required this.completedAtUtc,
    required this.uploaded,
  });
}

abstract interface class ProjectCloudSyncService {
  bool get isConfigured;

  Future<CloudSyncReceipt> pushProject({
    required String projectId,
    required String projectDirectory,
    ServiceCancellationToken? cancellationToken,
  });

  Future<CloudSyncReceipt> pullProject({
    required String projectId,
    required String projectDirectory,
    ServiceCancellationToken? cancellationToken,
  });
}

String _redactUriCredentials(Uri uri) {
  if (uri.userInfo.isEmpty) return uri.toString();
  try {
    return uri.replace(userInfo: 'REDACTED').toString();
  } catch (_) {
    return '${uri.scheme}://[REDACTED]';
  }
}

/// Non-persisted endpoint and bearer-token configuration for project cloud sync.
///
/// [toString] redacts [bearerToken] and any URI user info so credentials cannot
/// leak into logs or diagnostics.
class CloudSyncEndpointConfig {
  final Uri endpoint;
  final String bearerToken;

  const CloudSyncEndpointConfig({
    required this.endpoint,
    required this.bearerToken,
  });

  @override
  String toString() =>
      'CloudSyncEndpointConfig(endpoint: ${_redactUriCredentials(endpoint)}, bearerToken: [REDACTED])';
}

/// Runtime-configurable project cloud sync service.
///
/// Implementations retain credentials in memory only, enforce HTTPS and a
/// non-empty bearer token in production, and never expose the raw token back
/// out through getters or [toString].
abstract interface class ConfigurableProjectCloudSyncService
    implements ProjectCloudSyncService {
  Uri? get configuredEndpoint;

  bool get hasBearerToken;

  void configure({required Uri endpoint, required String bearerToken});

  void clearConfiguration();
}

class PluginManifest {
  final String id;
  final String name;
  final String version;
  final Uri artifactUri;
  final String artifactSha256;
  final List<String> permissions;

  const PluginManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.artifactUri,
    required this.artifactSha256,
    this.permissions = const [],
  });
}

class InstalledPlugin {
  final PluginManifest manifest;
  final String localPath;

  const InstalledPlugin({required this.manifest, required this.localPath});
}

abstract interface class PluginCatalogService {
  bool get isConfigured;

  Future<List<PluginManifest>> discover({
    ServiceCancellationToken? cancellationToken,
  });

  Future<InstalledPlugin> install(
    PluginManifest manifest, {
    ServiceCancellationToken? cancellationToken,
  });

  Future<List<InstalledPlugin>> listInstalled();

  Future<void> uninstall(String pluginId);
}

/// Non-persisted endpoint and bearer-token configuration for a plugin catalog.
///
/// [toString] redacts [bearerToken] and any URI user info so credentials cannot
/// leak into logs or diagnostics.
class PluginCatalogEndpointConfig {
  final Uri catalogUri;
  final String bearerToken;

  const PluginCatalogEndpointConfig({
    required this.catalogUri,
    required this.bearerToken,
  });

  @override
  String toString() =>
      'PluginCatalogEndpointConfig(catalogUri: ${_redactUriCredentials(catalogUri)}, bearerToken: [REDACTED])';
}

/// Runtime-configurable plugin catalog service.
///
/// Implementations retain credentials in memory only, enforce HTTPS and a
/// non-empty bearer token in production, and never expose the raw token back
/// out through getters or [toString].
abstract interface class ConfigurablePluginCatalogService
    implements PluginCatalogService {
  Uri? get configuredCatalogUri;

  bool get hasBearerToken;

  void configure({required Uri catalogUri, required String bearerToken});

  void clearConfiguration();
}

class DeviceMockupDefinition {
  final String id;
  final String label;
  final String? assetPath;
  final int frameWidth;
  final int frameHeight;
  final double screenLeft;
  final double screenTop;
  final double screenWidth;
  final double screenHeight;
  final double cornerRadius;

  const DeviceMockupDefinition({
    required this.id,
    required this.label,
    this.assetPath,
    this.frameWidth = 0,
    this.frameHeight = 0,
    required this.screenLeft,
    required this.screenTop,
    required this.screenWidth,
    required this.screenHeight,
    required this.cornerRadius,
  });
}

abstract interface class DeviceMockupCatalogService {
  List<DeviceMockupDefinition> get definitions;
}
