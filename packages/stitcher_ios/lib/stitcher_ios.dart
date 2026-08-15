library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:uuid/uuid.dart';

/// Installs the iOS Photos intake and portable project storage boundary.
///
/// The native PHPicker copies selected provider files into an app-managed
/// cache directory. Provider identifiers never enter Rust; the opaque
/// reference is retained only in the returned [PlatformAsset].
Future<PlatformServiceBundle> createIosPlatformServices({
  IOSMediaChannel? mediaChannel,
}) async {
  final media = mediaChannel ?? IOSMediaChannel();
  final capabilities = <PlatformCapability>{};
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

class IOSImportService implements ImportService {
  final IOSMediaChannel _media;

  const IOSImportService(this._media);

  @override
  Future<List<PlatformAsset>> pickImages({bool allowMultiple = true}) async {
    final raw = await _media.invoke<Object?>('pickPhotos', {
      'allowMultiple': allowMultiple,
      'maximum': allowMultiple ? 128 : 1,
    });
    final values = raw is List ? raw : const [];
    return [
      for (final value in values)
        if (value is Map) _assetFromNative(value),
    ];
  }

  @override
  Future<List<PlatformAsset>> receiveSharedImages() async => const [];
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
    mimeType: value['mimeType'] as String? ?? 'image/jpeg',
    sourcePlatform: StitchPlatform.ios,
    isTemporary: true,
  );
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
        : await _rootOverride!();
    await root.create(recursive: true);
    return root;
  }

  @override
  Future<String> allocateProjectDirectory() async {
    final root = await _root();
    final id = const Uuid().v4();
    final directory = Directory(p.join(root.path, id));
    await directory.create(recursive: true);
    return directory.path;
  }

  @override
  Future<String> projectDirectoryForId(String projectId) async {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(projectId)) {
      throw const PlatformServiceException(
        code: 'invalid_project_id',
        message: 'The iOS project ID is invalid.',
      );
    }
    final root = await _root();
    final directory = Directory(p.join(root.path, projectId));
    final canonicalRoot = root.absolute.path;
    final canonicalDirectory = directory.absolute.path;
    if (!canonicalDirectory.startsWith('$canonicalRoot${p.separator}')) {
      throw const PlatformServiceException(
        code: 'invalid_project_id',
        message: 'The iOS project path escaped managed storage.',
      );
    }
    return directory.path;
  }

  @override
  Future<List<ManagedProjectDirectory>> listManagedProjectDirectories() async {
    final root = await _root();
    final results = <ManagedProjectDirectory>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory ||
          !RegExp(
            r'^[A-Za-z0-9_-]{1,128}$',
          ).hasMatch(p.basename(entity.path))) {
        continue;
      }
      final primary = File(p.join(entity.path, 'project.json'));
      final recovery = File(p.join(entity.path, 'project.json.recovery'));
      final hasPrimary = await primary.exists();
      final hasRecovery = await recovery.exists();
      if (!hasPrimary && !hasRecovery) continue;
      final stat = await entity.stat();
      results.add(
        ManagedProjectDirectory(
          projectId: p.basename(entity.path),
          path: entity.path,
          lastModifiedAtUtc: stat.modified.toUtc(),
          hasPrimaryDocument: hasPrimary,
          hasRecoveryDocument: hasRecovery,
        ),
      );
    }
    results.sort(
      (left, right) =>
          right.lastModifiedAtUtc.compareTo(left.lastModifiedAtUtc),
    );
    return results;
  }
}

Map<String, Object?> _objectMap(Object? value) => value is Map
    ? <String, Object?>{
        for (final entry in value.entries) '${entry.key}': entry.value,
      }
    : const {};
