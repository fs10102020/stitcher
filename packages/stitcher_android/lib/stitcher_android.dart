library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show QueryExecutor;
import 'package:drift_flutter/drift_flutter.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:uuid/uuid.dart';

Future<PlatformServiceBundle> createAndroidPlatformServices({
  AndroidMediaChannel? mediaChannel,
}) async {
  final media = mediaChannel ?? AndroidMediaChannel();
  Map<String, Object?> nativeCapabilities = const {};
  try {
    nativeCapabilities = _objectMap(
      await media.invoke<Object?>('getCapabilities'),
    );
  } on PlatformServiceException {
    // Keep manual picker/project storage available while advertising no media
    // capability that the host failed to confirm.
  }
  return PlatformServiceBundle(
    platform: StitchPlatform.android,
    platformLabel: 'Android',
    capabilities: {
      PlatformCapability.hasConstrainedMemory,
      PlatformCapability.requiresExportFinalization,
      if (nativeCapabilities['canDiscoverScreenshots'] == true)
        PlatformCapability.canDiscoverScreenshots,
      if (nativeCapabilities['canReceiveSharedImages'] == true)
        PlatformCapability.canReceiveSharedImages,
      if (nativeCapabilities['canShareFiles'] == true)
        PlatformCapability.canShareFiles,
      if (nativeCapabilities['canDeleteOriginalAssets'] == true)
        PlatformCapability.canDeleteOriginalAssets,
      if (nativeCapabilities['canImportVideo'] == true)
        PlatformCapability.canImportVideo,
    },
    importService: AndroidImportService(media),
    exportDestinationService: AndroidExportDestinationService(media),
    mediaDiscoveryService: AndroidMediaDiscoveryService(media),
    shareService: AndroidShareService(media),
    deleteOriginalAssetsService: AndroidDeleteOriginalAssetsService(media),
    temporaryAssetService: AndroidTemporaryAssetService(media),
    sharedImageQueueService: AndroidSharedImageQueueService(media),
    videoImportService: nativeCapabilities['canImportVideo'] == true
        ? AndroidVideoImportService(media)
        : null,
    platformEventService: media,
    applicationIndexStorageService:
        const AndroidApplicationIndexStorageService(),
    projectStorageService: const AndroidProjectStorageService(),
  );
}

/// Typed, wire-stable Android media errors. Unknown native codes are mapped to
/// [androidMediaOperationFailed] so callers never need to branch on a
/// transient implementation detail.
enum AndroidMediaErrorCode {
  invalidArguments('invalid_arguments'),
  invalidMediaReference('invalid_media_reference'),
  permissionRequired('permission_required'),
  permissionDenied('permission_denied'),
  permissionRequestInProgress('permission_request_in_progress'),
  hostDetached('host_detached'),
  unsupportedApi('unsupported_api'),
  unsupportedMediaType('unsupported_media_type'),
  unsupportedImageData('unsupported_image_data'),
  mediaTooLarge('media_too_large'),
  mediaOpenFailed('media_open_failed'),
  emptyMedia('empty_media'),
  cacheUnavailable('cache_unavailable'),
  sharedImagesLimitExceeded('shared_images_limit_exceeded'),
  persistUriPermissionFailed('persist_uri_permission_failed'),
  shareCacheUnavailable('share_cache_unavailable'),
  shareSourceMissing('share_source_missing'),
  deletionRequestInProgress('deletion_request_in_progress'),
  exportSourceMissing('export_source_missing'),
  exportInsertFailed('export_insert_failed'),
  exportOpenFailed('export_open_failed'),
  exportPublishFailed('export_publish_failed'),
  exportDirectoryFailed('export_directory_failed'),
  exportNameExhausted('export_name_exhausted'),
  invalidRelativePath('invalid_relative_path'),
  androidMediaPluginMissing('android_media_plugin_missing'),
  androidMediaContractMismatch('android_media_contract_mismatch'),
  invalidProjectId('invalid_project_id'),
  androidImagePickerFailed('android_image_picker_failed'),
  androidVideoPickerFailed('android_video_picker_failed'),
  videoDecodeFailed('video_decode_failed'),
  videoFrameEncodeFailed('video_frame_encode_failed'),
  mediaPermissionDenied('media_permission_denied'),
  androidMediaOperationFailed('android_media_operation_failed');

  const AndroidMediaErrorCode(this.wireName);

  final String wireName;

  static AndroidMediaErrorCode fromWire(String code) => values.firstWhere(
    (candidate) => candidate.wireName == code,
    orElse: () => androidMediaOperationFailed,
  );
}

const androidMediaOperationFailed =
    AndroidMediaErrorCode.androidMediaOperationFailed;

class AndroidMediaChannel implements PlatformEventService {
  static const contractVersion = 1;

  final MethodChannel _channel;
  final StreamController<PlatformEvent> _events = StreamController.broadcast();

  AndroidMediaChannel({
    MethodChannel channel = const MethodChannel(
      'com.crossplatformstitch/media',
    ),
  }) : _channel = channel {
    _channel.setMethodCallHandler(_handleHostCall);
  }

  @override
  Stream<PlatformEvent> get events => _events.stream;

  Future<T?> invoke<T>(String method, [Map<String, Object?>? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (error) {
      final code = AndroidMediaErrorCode.fromWire(error.code);
      throw PlatformServiceException(
        code: code.wireName,
        message: error.message ?? 'Android media operation failed.',
        cause: error.details,
      );
    } on MissingPluginException catch (error) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.androidMediaPluginMissing.wireName,
        message:
            'The Android media integration is not available in this build.',
        cause: error,
      );
    }
  }

  Future<void> _handleHostCall(MethodCall call) async {
    if (call.method != 'hostEvent') return;
    final arguments = _objectMap(call.arguments);
    if (arguments['contractVersion'] != contractVersion) {
      _events.addError(
        PlatformServiceException(
          code: AndroidMediaErrorCode.androidMediaContractMismatch.wireName,
          message: 'Android media events use an unsupported contract version.',
        ),
      );
      return;
    }
    final type = arguments['type'];
    if (type is! String) return;
    _events.add(
      PlatformEvent(type: type, payload: _objectMap(arguments['payload'])),
    );
  }
}

class AndroidApplicationIndexStorageService
    implements ApplicationIndexStorageService {
  static const _databaseName = 'stitcher_index';

  final Future<Directory> Function()? _documentsDirectoryOverride;

  const AndroidApplicationIndexStorageService()
    : _documentsDirectoryOverride = null;

  AndroidApplicationIndexStorageService.forTesting(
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
      _quarantineApplicationIndex(
        documentsDirectory: _documentsDirectory,
        databaseName: _databaseName,
      );
}

class AndroidProjectStorageService implements ProjectStorageService {
  final Future<Directory> Function()? _documentsDirectoryOverride;

  const AndroidProjectStorageService() : _documentsDirectoryOverride = null;

  AndroidProjectStorageService.forTesting(
    Future<Directory> Function() documentsDirectory,
  ) : _documentsDirectoryOverride = documentsDirectory;

  Future<Directory> _projectsRoot() async {
    final documents =
        await (_documentsDirectoryOverride ??
            getApplicationDocumentsDirectory)();
    final root = Directory(p.join(documents.path, 'projects'));
    await root.create(recursive: true);
    return root;
  }

  @override
  Future<String> allocateProjectDirectory() async {
    final root = await _projectsRoot();
    return p.join(root.path, const Uuid().v4());
  }

  @override
  Future<String> projectDirectoryForId(String projectId) async {
    if (!Uuid.isValidUUID(fromString: projectId)) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.invalidProjectId.wireName,
        message: 'The project identifier is not a managed UUID.',
      );
    }
    final root = await _projectsRoot();
    return p.join(root.path, projectId);
  }

  @override
  Future<List<ManagedProjectDirectory>> listManagedProjectDirectories() async {
    return _listManagedProjectDirectories(await _projectsRoot());
  }
}

Future<ApplicationIndexQuarantine> _quarantineApplicationIndex({
  required Future<Directory> Function() documentsDirectory,
  required String databaseName,
}) async {
  final createdAt = DateTime.now().toUtc();
  final root = await documentsDirectory();
  final paths = <String>[];
  final moved = <(File, File)>[];
  final sources = <File>[];
  for (final suffix in const ['', '-wal', '-shm']) {
    final source = File(p.join(root.path, '$databaseName.sqlite$suffix'));
    if (await source.exists()) sources.add(source);
  }
  final tokenBase = createdAt.microsecondsSinceEpoch.toString();
  var token = tokenBase;
  var collision = 0;
  while (await _hasQuarantineCollision(sources, token)) {
    collision += 1;
    token = '$tokenBase-$collision';
  }

  try {
    for (final source in sources) {
      final quarantine = File('${source.path}.quarantine-$token');
      await source.rename(quarantine.path);
      moved.add((source, quarantine));
      paths.add(quarantine.path);
    }
  } catch (error) {
    for (final (source, quarantine) in moved.reversed) {
      try {
        if (await quarantine.exists() && !await source.exists()) {
          await quarantine.rename(source.path);
        }
      } catch (_) {
        // Keep the original error. A timestamped file remains recoverable if
        // the best-effort rollback itself cannot complete.
      }
    }
    throw PlatformServiceException(
      code: 'application_index_quarantine_failed',
      message: 'The damaged application index could not be quarantined.',
      cause: error,
    );
  }

  return ApplicationIndexQuarantine(
    createdAtUtc: createdAt,
    quarantinedPaths: paths,
  );
}

Future<bool> _hasQuarantineCollision(List<File> sources, String token) async {
  for (final source in sources) {
    if (await File('${source.path}.quarantine-$token').exists()) return true;
  }
  return false;
}

Future<List<ManagedProjectDirectory>> _listManagedProjectDirectories(
  Directory root,
) async {
  final projects = <ManagedProjectDirectory>[];
  await for (final entity in root.list(followLinks: false)) {
    if (entity is! Directory) continue;
    try {
      final primary = File(p.join(entity.path, 'project.json'));
      final recovery = File(p.join(entity.path, 'project.json.recovery'));
      final hasPrimary = await primary.exists();
      final hasRecovery = await recovery.exists();
      if (!hasPrimary && !hasRecovery) continue;

      final modified = <DateTime>[];
      if (hasPrimary) modified.add((await primary.stat()).modified.toUtc());
      if (hasRecovery) modified.add((await recovery.stat()).modified.toUtc());
      modified.sort();
      projects.add(
        ManagedProjectDirectory(
          projectId: p.basename(entity.path),
          path: entity.absolute.path,
          lastModifiedAtUtc: modified.last,
          hasPrimaryDocument: hasPrimary,
          hasRecoveryDocument: hasRecovery,
        ),
      );
    } on FileSystemException {
      // A project can be moved between enumeration and stat. Keep scanning
      // other portable projects; a later retry can discover it again.
    }
  }
  projects.sort((left, right) {
    final byModified = right.lastModifiedAtUtc.compareTo(
      left.lastModifiedAtUtc,
    );
    return byModified != 0
        ? byModified
        : left.projectId.compareTo(right.projectId);
  });
  return List.unmodifiable(projects);
}

class AndroidImportService implements ImportService {
  final AndroidMediaChannel _media;

  const AndroidImportService(this._media);

  @override
  Future<List<PlatformAsset>> pickImages({bool allowMultiple = true}) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: allowMultiple,
        type: FileType.custom,
        allowedExtensions: const ['png', 'jpg', 'jpeg'],
        withData: false,
      );
      if (result == null) return const [];

      final pickerUris = [
        for (final file in result.files)
          if (file.identifier is String &&
              file.identifier!.startsWith('content://'))
            file.identifier!,
      ];
      if (pickerUris.isNotEmpty) {
        // FilePicker exposes the provider URI as `identifier` on Android.
        // Persist the grant before returning assets so a later project import
        // can still reopen the opaque original reference.
        await _media.invoke<Object?>('persistUriPermissions', {
          'uris': pickerUris,
        });
      }

      return [
        for (var index = 0; index < result.files.length; index++)
          if (result.files[index].path case final String path)
            PlatformAsset(
              id:
                  result.files[index].identifier ??
                  'android-picker-$index-$path',
              displayName: result.files[index].name,
              localPath: path,
              originalReference:
                  result.files[index].identifier?.startsWith('content://') ==
                      true
                  ? result.files[index].identifier!
                  : path,
              byteLength: result.files[index].size,
              mimeType: _mimeTypeFor(result.files[index].name),
              sourcePlatform: StitchPlatform.android,
              isTemporary: true,
            ),
      ];
    } on PlatformServiceException {
      rethrow;
    } catch (error) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.androidImagePickerFailed.wireName,
        message: 'Android could not open the image picker.',
        cause: error,
      );
    }
  }

  @override
  Future<List<PlatformAsset>> receiveSharedImages() async {
    final raw = await _media.invoke<Object?>('getPendingSharedImages', {
      'consume': false,
    });
    return _assetsFromResult(raw);
  }
}

typedef AndroidVideoFilePicker = Future<PlatformFile?> Function();

class AndroidVideoImportService implements VideoImportService {
  final AndroidMediaChannel _media;
  final AndroidVideoFilePicker _pickVideoFile;

  AndroidVideoImportService(
    this._media, {
    AndroidVideoFilePicker? pickVideoFile,
  }) : _pickVideoFile = pickVideoFile ?? _defaultPickVideoFile;

  @override
  Future<VideoImportBatch?> pickVideo({int maximumFrames = 240}) async {
    if (maximumFrames < 2) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.invalidArguments.wireName,
        message: 'maximumFrames must be at least two.',
      );
    }
    final effectiveMaximum = maximumFrames > 120 ? 120 : maximumFrames;
    final PlatformFile? selected;
    try {
      selected = await _pickVideoFile();
    } catch (error) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.androidVideoPickerFailed.wireName,
        message: 'Android could not open the video picker.',
        cause: error,
      );
    }
    if (selected == null) return null;

    final contentReference = selected.identifier;
    final reference = contentReference?.startsWith('content://') == true
        ? contentReference
        : selected.path;
    if (reference == null || reference.trim().isEmpty) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.invalidMediaReference.wireName,
        message: 'The selected recording has no readable Android reference.',
      );
    }

    final result = await _media.invoke<Object?>('extractVideoFrames', {
      'reference': reference,
      'displayName': selected.name,
      'maximumFrames': effectiveMaximum,
    });
    return _videoImportBatchFromResult(result, effectiveMaximum);
  }

  static Future<PlatformFile?> _defaultPickVideoFile() async {
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: false,
      type: FileType.video,
      withData: false,
    );
    if (result == null || result.files.isEmpty) return null;
    return result.files.single;
  }
}

class AndroidMediaDiscoveryService implements MediaDiscoveryService {
  final AndroidMediaChannel _media;

  const AndroidMediaDiscoveryService(this._media);

  @override
  Future<List<PlatformAsset>> discoverRecentScreenshots({
    int limit = 20,
    List<String> additionalFolders = const [],
  }) async {
    final access = _objectMap(
      await _media.invoke<Object?>('requestPhotoAccess'),
    );
    final state = access['state'];
    if (state == 'denied' || state == 'restricted') {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.mediaPermissionDenied.wireName,
        message: 'Photo access is required to discover recent screenshots.',
      );
    }
    final raw = await _media.invoke<Object?>('queryRecentScreenshots', {
      'limit': limit.clamp(1, 100),
    });
    return _assetsFromResult(raw);
  }
}

class AndroidExportDestinationService implements ExportDestinationService {
  final AndroidMediaChannel _media;

  const AndroidExportDestinationService(this._media);

  @override
  Future<String> selectExportPath({
    required String suggestedName,
    required String extension,
  }) async {
    final temporary = await getTemporaryDirectory();
    final safeName = suggestedName
        .replaceAll(RegExp(r'[^A-Za-z0-9._ -]+'), '_')
        .trim();
    final fileName = '${safeName.isEmpty ? 'stitch' : safeName}.$extension';
    return p.join(
      temporary.path,
      'stitcher_exports',
      const Uuid().v4(),
      fileName,
    );
  }

  @override
  Future<String> saveExport(String sourcePath, String destination) async {
    return _saveToMediaStore(
      sourcePath,
      displayName: p.basename(destination),
      mimeType: _mimeTypeFor(destination),
    );
  }

  @override
  Future<String> finalizeEngineOutput(String sourcePath) {
    return _saveToMediaStore(
      sourcePath,
      displayName: p.basename(sourcePath),
      mimeType: _mimeTypeFor(sourcePath),
    );
  }

  Future<String> _saveToMediaStore(
    String sourcePath, {
    required String displayName,
    required String? mimeType,
  }) async {
    final result = _objectMap(
      await _media.invoke<Object?>('saveExport', {
        'sourcePath': sourcePath,
        'displayName': displayName,
        'mimeType': mimeType,
        'relativePath': mimeType?.startsWith('image/') == true
            ? 'Pictures/Stitcher'
            : 'Download/Stitcher',
      }),
    );
    final durableReference = result['uri'] as String? ?? sourcePath;
    try {
      await File(sourcePath).delete();
    } on FileSystemException {
      // MediaStore already owns the durable copy; cache cleanup is best-effort.
    }
    return durableReference;
  }
}

class AndroidShareService implements ShareService {
  final AndroidMediaChannel _media;

  const AndroidShareService(this._media);

  @override
  Future<void> shareFile(String path, {String? text}) async {
    await _media.invoke<Object?>('shareFiles', {
      'references': [path],
      if (text != null) 'text': text,
    });
  }
}

class AndroidDeleteOriginalAssetsService
    implements DeleteOriginalAssetsService {
  final AndroidMediaChannel _media;

  const AndroidDeleteOriginalAssetsService(this._media);

  @override
  Future<void> requestDeletion(List<String> originalReferences) async {
    if (originalReferences.isEmpty) return;
    await _media.invoke<Object?>('requestDeleteOriginals', {
      'originalReferences': originalReferences,
      'permanent': false,
    });
  }
}

class AndroidTemporaryAssetService implements TemporaryAssetService {
  final AndroidMediaChannel _media;

  const AndroidTemporaryAssetService(this._media);

  @override
  Future<int> releaseTemporaryAssets(List<String> localPaths) async {
    if (localPaths.isEmpty) return 0;
    final result = _objectMap(
      await _media.invoke<Object?>('releaseTemporaryAssets', {
        'localPaths': localPaths,
      }),
    );
    return (result['deletedCount'] as num?)?.toInt() ?? 0;
  }
}

class AndroidSharedImageQueueService implements SharedImageQueueService {
  final AndroidMediaChannel _media;

  const AndroidSharedImageQueueService(this._media);

  @override
  Future<int> acknowledgeSharedImages(List<String> localPaths) async {
    if (localPaths.isEmpty) return 0;
    final result = _objectMap(
      await _media.invoke<Object?>('acknowledgeSharedImages', {
        'localPaths': localPaths,
      }),
    );
    return (result['acknowledgedCount'] as num?)?.toInt() ?? 0;
  }
}

List<PlatformAsset> _assetsFromResult(Object? result) {
  if (result is! List) return const [];
  return [
    for (final item in result)
      if (item is Map) _assetFromMap(_objectMap(item)),
  ];
}

PlatformAsset _assetFromMap(Map<String, Object?> raw) {
  final localPath = raw['localPath'] as String? ?? '';
  final capturedMillis = (raw['capturedAtEpochMillis'] as num?)?.toInt();
  final capturedIso = raw['capturedAtUtc'] as String?;
  return PlatformAsset(
    id: raw['id'] as String? ?? raw['contentHash'] as String? ?? localPath,
    displayName: raw['displayName'] as String? ?? p.basename(localPath),
    localPath: localPath,
    originalReference: raw['originalReference'] as String? ?? localPath,
    capturedAtUtc: capturedMillis != null
        ? DateTime.fromMillisecondsSinceEpoch(capturedMillis, isUtc: true)
        : DateTime.tryParse(capturedIso ?? '')?.toUtc(),
    width: (raw['width'] as num?)?.toInt(),
    height: (raw['height'] as num?)?.toInt(),
    byteLength: (raw['byteLength'] as num?)?.toInt(),
    mimeType: raw['mimeType'] as String?,
    sourcePlatform: StitchPlatform.android,
    isTemporary: raw['isTemporary'] as bool? ?? true,
  );
}

VideoImportBatch _videoImportBatchFromResult(
  Object? result,
  int maximumFrames,
) {
  final raw = _objectMap(result);
  final displayName = raw['displayName'];
  final originalReference = raw['originalReference'];
  final duration = raw['durationMs'];
  final rawFrames = raw['frames'];
  if (displayName is! String || displayName.trim().isEmpty) {
    _throwVideoContractMismatch('Video import displayName is missing.');
  }
  if (originalReference is! String ||
      !p.isAbsolute(originalReference) ||
      originalReference.startsWith('content://')) {
    _throwVideoContractMismatch(
      'Video import must expose a managed directory, not a provider URI.',
    );
  }
  if (duration is! int || duration <= 0) {
    _throwVideoContractMismatch('Video import durationMs must be positive.');
  }
  if (rawFrames is! List ||
      rawFrames.length < 2 ||
      rawFrames.length > maximumFrames) {
    _throwVideoContractMismatch(
      'Video import returned an invalid number of frames.',
    );
  }

  final durationMs = duration;
  final frames = <VideoFrameAsset>[];
  var previousTimestamp = -1;
  for (final rawFrame in rawFrames) {
    final frame = _objectMap(rawFrame);
    final timestamp = frame['timestampMs'];
    final rawAsset = _objectMap(frame['asset']);
    final timestampMs = timestamp is int ? timestamp : -1;
    final localPath = rawAsset['localPath'];
    if (timestampMs <= previousTimestamp || timestampMs >= durationMs) {
      _throwVideoContractMismatch(
        'Video frame timestamps must be strictly increasing and in range.',
      );
    }
    if (localPath is! String ||
        !p.isAbsolute(localPath) ||
        !p.isWithin(originalReference, localPath) ||
        localPath.startsWith('content://')) {
      _throwVideoContractMismatch(
        'Video frame paths must stay inside the managed import directory.',
      );
    }
    if (rawAsset['id'] is! String ||
        (rawAsset['id'] as String).isEmpty ||
        rawAsset['displayName'] is! String ||
        rawAsset['originalReference'] != localPath ||
        rawAsset['sourcePlatform'] != 'android' ||
        rawAsset['isTemporary'] != true ||
        rawAsset['mimeType'] != 'image/png' ||
        !_isPositiveNumber(rawAsset['width']) ||
        !_isPositiveNumber(rawAsset['height']) ||
        !_isPositiveNumber(rawAsset['byteLength'])) {
      _throwVideoContractMismatch(
        'Video frame metadata violates the Android adapter contract.',
      );
    }
    frames.add(
      VideoFrameAsset(asset: _assetFromMap(rawAsset), timestampMs: timestampMs),
    );
    previousTimestamp = timestampMs;
  }
  return VideoImportBatch(
    displayName: displayName,
    originalReference: originalReference,
    durationMs: durationMs,
    frames: List.unmodifiable(frames),
  );
}

bool _isPositiveNumber(Object? value) => value is int && value > 0;

Never _throwVideoContractMismatch(String message) {
  throw PlatformServiceException(
    code: AndroidMediaErrorCode.androidMediaContractMismatch.wireName,
    message: message,
  );
}

Map<String, Object?> _objectMap(Object? value) {
  if (value is! Map) return const {};
  return {
    for (final entry in value.entries)
      if (entry.key is String) entry.key as String: entry.value,
  };
}

String? _mimeTypeFor(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.pdf')) return 'application/pdf';
  return null;
}
