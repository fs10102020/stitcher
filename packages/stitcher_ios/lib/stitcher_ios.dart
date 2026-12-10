library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show QueryExecutor;
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:stitcher_platform_api/platform_storage_helpers.dart'
    as storage_helpers;
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:uuid/uuid.dart';

/// Installs the iOS Photos intake, sharing, temporary cache cleanup,
/// built-in device mockups, disposable index storage, and portable project
/// storage boundary.
///
/// The native PHPicker copies (or transcodes HEIF/HEIC to PNG) selected
/// provider files into an app-managed cache directory. Provider identifiers
/// never enter Rust; the opaque reference is retained only in the returned
/// [PlatformAsset].
Future<PlatformServiceBundle> createIosPlatformServices({
  IOSMediaChannel? mediaChannel,
}) async {
  final media = mediaChannel ?? IOSMediaChannel();
  final capabilities = <PlatformCapability>{
    PlatformCapability.hasConstrainedMemory,
    PlatformCapability.canUseDeviceMockups,
    PlatformCapability.canShareFiles,
  };
  var nativeAvailable = false;
  try {
    final raw = _objectMap(await media.invoke<Object?>('getCapabilities'));
    nativeAvailable = raw['contractVersion'] == IOSMediaChannel.contractVersion;
  } on PlatformServiceException {
    // The package remains usable for project storage even when the native
    // plugin was omitted by an integration host.
  }
  if (nativeAvailable) {
    capabilities.add(PlatformCapability.canImportPhotos);
  }
  return PlatformServiceBundle(
    platform: StitchPlatform.ios,
    platformLabel: 'iOS',
    capabilities: capabilities,
    importService: nativeAvailable ? IOSImportService(media) : null,
    shareService: const IOSShareService(),
    temporaryAssetService: IOSTemporaryAssetService(),
    deviceMockupCatalogService: const BuiltInDeviceMockupCatalogService(),
    applicationIndexStorageService: const IOSApplicationIndexStorageService(),
    projectStorageService: IOSProjectStorageService(),
  );
}

class IOSMediaChannel {
  static const contractVersion = 1;
  final MethodChannel _channel;

  IOSMediaChannel({
    MethodChannel channel = const MethodChannel(
      'com.crossplatformstitch/ios_media',
    ),
  }) : _channel = channel;

  Future<T?> invoke<T>(String method, [Map<String, Object?>? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (error) {
      throw PlatformServiceException(
        code: error.code,
        message: error.message ?? 'The iOS media operation failed.',
        cause: error.details,
      );
    } on MissingPluginException catch (error) {
      throw PlatformServiceException(
        code: 'ios_media_plugin_missing',
        message: 'The iOS Photos integration is not installed in this build.',
        cause: error,
      );
    }
  }
}

/// Structured diagnostic for an individual Photos item that failed to copy
/// or transcode during an iOS multi-selection import.
class IOSImportSkippedItem {
  final int index;
  final String originalReference;
  final String code;
  final String message;

  const IOSImportSkippedItem({
    required this.index,
    required this.originalReference,
    required this.code,
    required this.message,
  });
}

/// Combined Photos import result preserving both accepted local assets and
/// per-item failure diagnostics from the native picker.
class IOSPhotoPickResult {
  final List<PlatformAsset> assets;
  final List<IOSImportSkippedItem> skipped;

  const IOSPhotoPickResult({required this.assets, this.skipped = const []});
}

class IOSImportService implements ImportService {
  final IOSMediaChannel _media;
  List<IOSImportSkippedItem> _lastSkippedItems = const [];

  IOSImportService(this._media);

  /// Diagnostics for items skipped during the most recent [pickImages] call.
  List<IOSImportSkippedItem> get lastSkippedItems => _lastSkippedItems;

  Future<IOSPhotoPickResult> pickImagesWithDiagnostics({
    bool allowMultiple = true,
  }) async {
    final raw = await _media.invoke<Object?>('pickPhotos', {
      'allowMultiple': allowMultiple,
      'maximum': allowMultiple ? 128 : 1,
    });
    final List<Object?> rawAssets;
    final List<IOSImportSkippedItem> skipped;
    if (raw is Map) {
      final map = _objectMap(raw);
      rawAssets = map['assets'] is List
          ? (map['assets'] as List).cast<Object?>()
          : const [];
      skipped = [
        for (final entry in (map['skipped'] as List?) ?? const [])
          if (entry is Map) _skippedFromNative(_objectMap(entry)),
      ];
    } else if (raw is List) {
      rawAssets = raw.cast<Object?>();
      skipped = const [];
    } else {
      rawAssets = const [];
      skipped = const [];
    }
    _lastSkippedItems = List.unmodifiable(skipped);
    final assets = [
      for (final value in rawAssets)
        if (value is Map) _assetFromNative(value),
    ];
    return IOSPhotoPickResult(
      assets: List.unmodifiable(assets),
      skipped: _lastSkippedItems,
    );
  }

  @override
  Future<List<PlatformAsset>> pickImages({bool allowMultiple = true}) async {
    final result = await pickImagesWithDiagnostics(
      allowMultiple: allowMultiple,
    );
    return result.assets;
  }

  @override
  Future<List<PlatformAsset>> receiveSharedImages() async => const [];
}

IOSImportSkippedItem _skippedFromNative(Map<String, Object?> raw) {
  return IOSImportSkippedItem(
    index: (raw['index'] as num?)?.toInt() ?? -1,
    originalReference: raw['originalReference'] as String? ?? '',
    code: raw['code'] as String? ?? 'ios_photo_copy_failed',
    message: raw['message'] as String? ?? 'The selected photo could not be read.',
  );
}

PlatformAsset _assetFromNative(Map value) {
  final path = value['localPath'];
  if (path is! String || !p.isAbsolute(path)) {
    throw const PlatformServiceException(
      code: 'ios_media_contract_mismatch',
      message: 'iOS returned a non-local Photos asset path.',
    );
  }
  final displayName = value['displayName'] as String? ?? p.basename(path);
  return PlatformAsset(
    id: value['id'] as String? ?? 'ios-${const Uuid().v4()}',
    displayName: displayName,
    localPath: path,
    originalReference: value['originalReference'] as String? ?? displayName,
    byteLength: (value['byteLength'] as num?)?.toInt(),
    mimeType:
        value['mimeType'] as String? ??
        storage_helpers.mimeTypeFor(displayName) ??
        'image/jpeg',
    sourcePlatform: StitchPlatform.ios,
    isTemporary: true,
  );
}

class IOSApplicationIndexStorageService
    implements ApplicationIndexStorageService {
  static const _databaseName = 'stitcher_index';

  final Future<Directory> Function()? _documentsDirectoryOverride;

  const IOSApplicationIndexStorageService()
    : _documentsDirectoryOverride = null;

  IOSApplicationIndexStorageService.forTesting(
    Future<Directory> Function() documentsDirectory,
  ) : _documentsDirectoryOverride = documentsDirectory;

  Future<Directory> _documentsDirectory() =>
      (_documentsDirectoryOverride ?? getApplicationDocumentsDirectory)();

  @override
  QueryExecutor openApplicationIndex() => driftDatabase(
    name: _databaseName,
    native: _documentsDirectoryOverride == null
        ? null
        : DriftNativeOptions(databaseDirectory: _documentsDirectory),
  );

  @override
  Future<ApplicationIndexQuarantine> quarantineApplicationIndex() =>
      storage_helpers.quarantineApplicationIndex(
        documentsDirectory: _documentsDirectory,
        databaseName: _databaseName,
      );
}

class IOSTemporaryAssetService implements TemporaryAssetService {
  final Future<Directory> Function() _cacheDirectoryProvider;

  IOSTemporaryAssetService({
    Future<Directory> Function()? cacheDirectoryProvider,
  }) : _cacheDirectoryProvider =
           cacheDirectoryProvider ?? getApplicationCacheDirectory;

  @override
  Future<int> releaseTemporaryAssets(List<String> localPaths) async {
    if (localPaths.isEmpty) return 0;
    final cacheRoot = await _cacheDirectoryProvider();
    final photosRoot = Directory(p.join(cacheRoot.path, 'stitcher', 'photos'));
    if (!await photosRoot.exists()) return 0;
    final canonicalRoot = p.normalize(await photosRoot.resolveSymbolicLinks());
    var deleted = 0;
    for (final rawPath in localPaths) {
      if (rawPath.isEmpty) continue;
      try {
        final type = await FileSystemEntity.type(rawPath, followLinks: false);
        if (type != FileSystemEntityType.file) continue;
        final file = File(rawPath);
        final canonicalParent = p.normalize(
          await file.parent.resolveSymbolicLinks(),
        );
        final candidatePath = p.normalize(
          p.join(canonicalParent, p.basename(rawPath)),
        );
        if (!p.isWithin(canonicalRoot, candidatePath)) continue;
        await file.delete();
        deleted += 1;
      } on FileSystemException {
        // One cleanup failure must not prevent cleaning remaining staged photos.
      }
    }
    return deleted;
  }
}

class IOSShareService implements ShareService {
  const IOSShareService();

  @override
  Future<void> shareFile(String path, {String? text}) async {
    try {
      await Share.shareXFiles([XFile(path)], text: text);
    } catch (error) {
      throw PlatformServiceException(
        code: 'ios_share_failed',
        message: 'iOS could not open the share sheet.',
        cause: error,
      );
    }
  }
}

class IOSProjectStorageService implements ProjectStorageService {
  IOSProjectStorageService({Future<Directory> Function()? rootOverride})
    : _rootOverride = rootOverride;

  final Future<Directory> Function()? _rootOverride;

  Future<Directory> _root() async {
    final root = _rootOverride == null
        ? Directory(
            p.join(
              (await getApplicationDocumentsDirectory()).path,
              'StitcherProjects',
            ),
          )
        : await _rootOverride();
    await root.create(recursive: true);
    return root;
  }

  @override
  Future<String> allocateProjectDirectory() async {
    final root = await _root();
    return p.join(root.path, const Uuid().v4());
  }

  @override
  Future<String> projectDirectoryForId(String projectId) async {
    if (!Uuid.isValidUUID(fromString: projectId)) {
      throw const PlatformServiceException(
        code: 'invalid_project_id',
        message: 'The iOS project identifier is not a managed UUID.',
      );
    }
    final root = await _root();
    final canonicalRoot = p.normalize(root.absolute.path);
    final candidate = p.normalize(p.join(canonicalRoot, projectId));
    if (!p.isWithin(canonicalRoot, candidate)) {
      throw const PlatformServiceException(
        code: 'invalid_project_id',
        message: 'The iOS project path escaped managed storage.',
      );
    }
    return candidate;
  }

  @override
  Future<List<ManagedProjectDirectory>> listManagedProjectDirectories() async {
    return storage_helpers.listManagedProjectDirectories(await _root());
  }
}

Map<String, Object?> _objectMap(Object? value) => value is Map
    ? <String, Object?>{
        for (final entry in value.entries) '${entry.key}': entry.value,
      }
    : const {};
