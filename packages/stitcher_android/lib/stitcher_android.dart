library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show QueryExecutor;
import 'package:drift_flutter/drift_flutter.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:stitcher_platform_api/platform_storage_helpers.dart'
    as storage_helpers;
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:uuid/uuid.dart';

Future<PlatformServiceBundle> createAndroidPlatformServices({
  AndroidMediaChannel? mediaChannel,
}) async {
  final media = mediaChannel ?? AndroidMediaChannel();
  Map<String, Object?> nativeCapabilities = const {};
  var nativeContractValid = false;
  try {
    final capabilities = _objectMap(
      await media.invoke<Object?>('getCapabilities'),
    );
    if (capabilities['contractVersion'] ==
        AndroidMediaChannel.contractVersion) {
      nativeCapabilities = capabilities;
      nativeContractValid = true;
    }
  } on PlatformServiceException {
    // No native service is installed until the host contract is confirmed.
  }
  return PlatformServiceBundle(
    platform: StitchPlatform.android,
    platformLabel: 'Android',
    capabilities: {
      PlatformCapability.hasConstrainedMemory,
      PlatformCapability.canUseDeviceMockups,
      if (nativeContractValid) PlatformCapability.canImportPhotos,
      if (nativeContractValid && nativeCapabilities['canLiveCapture'] == true)
        PlatformCapability.canLiveCapture,
      if (nativeContractValid &&
          nativeCapabilities['canSaveToMediaStore'] == true)
        PlatformCapability.requiresExportFinalization,
      if (nativeContractValid &&
          nativeCapabilities['canDiscoverScreenshots'] == true)
        PlatformCapability.canDiscoverScreenshots,
      if (nativeContractValid &&
          nativeCapabilities['canReceiveSharedImages'] == true)
        PlatformCapability.canReceiveSharedImages,
      if (nativeContractValid && nativeCapabilities['canShareFiles'] == true)
        PlatformCapability.canShareFiles,
      if (nativeContractValid &&
          nativeCapabilities['canDeleteOriginalAssets'] == true)
        PlatformCapability.canDeleteOriginalAssets,
      if (nativeContractValid &&
          nativeCapabilities['canExportSlicedImages'] == true)
        PlatformCapability.canExportSlicedImages,
      if (nativeContractValid && nativeCapabilities['canImportVideo'] == true)
        PlatformCapability.canImportVideo,
    },
    importService: nativeContractValid ? AndroidImportService(media) : null,
    exportDestinationService:
        nativeContractValid && nativeCapabilities['canSaveToMediaStore'] == true
        ? AndroidExportDestinationService(
            media,
            requiresLegacyExportPermission:
                nativeCapabilities['requiresLegacyExportPermission'] == true,
          )
        : null,
    slicedExportDestinationService:
        nativeContractValid &&
            nativeCapabilities['canExportSlicedImages'] == true
        ? AndroidSlicedExportDestinationService(media)
        : null,
    mediaDiscoveryService: nativeContractValid
        ? AndroidMediaDiscoveryService(media)
        : null,
    shareService: nativeContractValid ? AndroidShareService(media) : null,
    deleteOriginalAssetsService: nativeContractValid
        ? AndroidDeleteOriginalAssetsService(media)
        : null,
    temporaryAssetService: nativeContractValid
        ? AndroidTemporaryAssetService(media)
        : null,
    sharedImageQueueService: nativeContractValid
        ? AndroidSharedImageQueueService(media)
        : null,
    videoImportService:
        nativeContractValid && nativeCapabilities['canImportVideo'] == true
        ? AndroidVideoImportService(media)
        : null,
    liveCaptureService:
        nativeContractValid && nativeCapabilities['canLiveCapture'] == true
        ? AndroidLiveCaptureService(media)
        : null,
    deviceMockupCatalogService: const BuiltInDeviceMockupCatalogService(),
    platformEventService: nativeContractValid ? media : null,
    applicationIndexStorageService:
        const AndroidApplicationIndexStorageService(),
    projectStorageService: const AndroidProjectStorageService(),
    onDispose: media.dispose,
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
  imageDecoderUnavailable('image_decoder_unavailable'),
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
  videoImportCancelled('video_import_cancelled'),
  videoStagingQuotaExceeded('video_staging_quota_exceeded'),
  liveCaptureInProgress('live_capture_in_progress'),
  liveCaptureNotFound('live_capture_not_found'),
  liveCaptureAudioUnsupported('live_capture_audio_unsupported'),
  liveCaptureStartFailed('live_capture_start_failed'),
  liveCaptureFailed('live_capture_failed'),
  liveCaptureCancelled('live_capture_cancelled'),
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

class AndroidMediaChannel
    implements PlatformEventService, DisposablePlatformService {
  static const contractVersion = 2;

  final MethodChannel _channel;
  final StreamController<PlatformEvent> _events = StreamController.broadcast();
  bool _disposed = false;

  AndroidMediaChannel({
    MethodChannel channel = const MethodChannel(
      'com.crossplatformstitch/media',
    ),
  }) : _channel = channel {
    _channel.setMethodCallHandler(_handleHostCall);
  }

  @override
  Stream<PlatformEvent> get events => _events.stream;

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _channel.setMethodCallHandler(null);
    await _events.close();
  }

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

  /// Read-only native evidence used by the external API-34 emulator journey.
  /// The host rejects this method outside debuggable builds and validates the
  /// build-scoped token before returning metadata.
  @visibleForTesting
  Future<Map<String, Object?>> integrationTestState(
    String operation, {
    String? uri,
    String? workload,
    String? phase,
    int? sampleIndex,
  }) async {
    return _objectMap(
      await invoke<Object?>('getIntegrationTestState', {
        'token': 'stitcher-android-e2e-v1',
        'operation': operation,
        if (uri != null) 'uri': uri,
        if (workload != null) 'workload': workload,
        if (phase != null) 'phase': phase,
        if (sampleIndex != null) 'sampleIndex': sampleIndex,
      }),
    );
  }

  Future<void> _handleHostCall(MethodCall call) async {
    if (_disposed || _events.isClosed || call.method != 'hostEvent') return;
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
      storage_helpers.quarantineApplicationIndex(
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
    return storage_helpers.listManagedProjectDirectories(await _projectsRoot());
  }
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
        allowedExtensions: storage_helpers.supportedImageExtensions,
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
              mimeType: storage_helpers.mimeTypeFor(result.files[index].name),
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

class AndroidLiveCaptureService implements LiveCaptureService {
  final AndroidMediaChannel _media;

  const AndroidLiveCaptureService(this._media);

  @override
  bool get isAvailable => true;

  @override
  LiveCaptureBackend get backend => LiveCaptureBackend.androidMediaProjection;

  @override
  Future<LiveCaptureHandle> start({
    LiveCaptureOptions options = const LiveCaptureOptions(),
  }) async {
    if (!options.isValid) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.invalidArguments.wireName,
        message: 'Live capture options exceed bounded Android limits.',
      );
    }
    final raw = _objectMap(
      await _media.invoke<Object?>('startScreenCapture', {
        'maxDurationMs': options.maxDuration.inMilliseconds,
        'framesPerSecond': options.framesPerSecond,
        'maxWidth': options.maxWidth,
        'maxHeight': options.maxHeight,
        'includeAudio': options.includeAudio,
      }),
    );
    final captureId = raw['captureId'];
    if (captureId is! String || captureId.isEmpty) {
      throw const PlatformServiceException(
        code: 'live_capture_contract_mismatch',
        message: 'Android did not return a screen-capture identifier.',
      );
    }
    return _AndroidLiveCaptureHandle(_media, captureId, backend);
  }
}

class _AndroidLiveCaptureHandle implements LiveCaptureHandle {
  final AndroidMediaChannel _media;
  final String _captureId;
  @override
  final LiveCaptureBackend backend;
  bool _cancelled = false;
  Future<CapturedMedia?>? _finishing;

  _AndroidLiveCaptureHandle(this._media, this._captureId, this.backend);

  @override
  String get id => _captureId;

  @override
  Future<CapturedMedia> stop() async {
    final future = _finishing ??= _stop();
    final media = await future;
    if (media == null || _cancelled) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.liveCaptureCancelled.wireName,
        message: 'Live capture was cancelled.',
      );
    }
    return media;
  }

  @override
  Future<void> cancel() async {
    if (_finishing != null) {
      try {
        await _finishing;
      } catch (_) {}
      _cancelled = true;
      return;
    }
    _cancelled = true;
    _finishing = _cancel();
    await _finishing;
  }

  Future<CapturedMedia?> _stop() async {
    final raw = _objectMap(
      await _media.invoke<Object?>('stopScreenCapture', {
        'captureId': _captureId,
      }),
    );
    return _mediaFromCaptureResult(raw);
  }

  Future<CapturedMedia?> _cancel() async {
    await _media.invoke<Object?>('cancelScreenCapture', {
      'captureId': _captureId,
    });
    return null;
  }
}

CapturedMedia _mediaFromCaptureResult(Map<String, Object?> raw) {
  final localPath = raw['localPath'];
  if (localPath is! String || !p.isAbsolute(localPath)) {
    throw const PlatformServiceException(
      code: 'live_capture_contract_mismatch',
      message: 'Android returned a non-local screen-capture path.',
    );
  }
  final mimeType = raw['mimeType'];
  return CapturedMedia(
    localPath: localPath,
    displayName: raw['displayName'] as String? ?? p.basename(localPath),
    mimeType: mimeType is String && mimeType.isNotEmpty
        ? mimeType
        : 'video/mp4',
    capturedAtUtc: DateTime.now().toUtc(),
  );
}

class AndroidVideoImportService implements LocalVideoStagingService {
  final AndroidMediaChannel _media;
  final AndroidVideoFilePicker _pickVideoFile;

  AndroidVideoImportService(
    this._media, {
    AndroidVideoFilePicker? pickVideoFile,
  }) : _pickVideoFile = pickVideoFile ?? _defaultPickVideoFile;

  void _validateStagingRequest({
    required int maximumFrames,
    required int byteQuota,
  }) {
    if (maximumFrames < 2) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.invalidArguments.wireName,
        message: 'maximumFrames must be at least two.',
      );
    }
    if (byteQuota <= 0) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.invalidArguments.wireName,
        message: 'byteQuota must be positive.',
      );
    }
  }

  @override
  Future<VideoImportBatch?> pickVideo({
    int maximumFrames = 120,
    int byteQuota = defaultVideoImportByteQuota,
    VideoImportCancellationToken? cancellationToken,
    void Function(VideoImportProgress progress)? onProgress,
  }) async {
    _validateStagingRequest(maximumFrames: maximumFrames, byteQuota: byteQuota);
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
    return _stageReference(
      reference: reference,
      displayName: selected.name,
      maximumFrames: maximumFrames,
      byteQuota: byteQuota,
      cancellationToken: cancellationToken,
      onProgress: onProgress,
    );
  }

  @override
  Future<VideoImportBatch> stageVideoFile(
    String localPath, {
    int maximumFrames = 120,
    int byteQuota = defaultVideoImportByteQuota,
    VideoImportCancellationToken? cancellationToken,
    void Function(VideoImportProgress progress)? onProgress,
  }) async {
    _validateStagingRequest(maximumFrames: maximumFrames, byteQuota: byteQuota);
    final trimmed = localPath.trim();
    if (trimmed.isEmpty || !p.isAbsolute(trimmed)) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.invalidMediaReference.wireName,
        message: 'The screen recording path is not a local file path.',
      );
    }
    return _stageReference(
      reference: trimmed,
      displayName: p.basename(trimmed),
      maximumFrames: maximumFrames,
      byteQuota: byteQuota,
      cancellationToken: cancellationToken,
      onProgress: onProgress,
    );
  }

  Future<VideoImportBatch> _stageReference({
    required String reference,
    required String displayName,
    required int maximumFrames,
    required int byteQuota,
    VideoImportCancellationToken? cancellationToken,
    void Function(VideoImportProgress progress)? onProgress,
  }) async {
    final effectiveMaximum = maximumFrames > 120 ? 120 : maximumFrames;
    if (cancellationToken?.isCancelled ?? false) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.videoImportCancelled.wireName,
        message: 'Video frame extraction was cancelled.',
      );
    }

    final operationId = const Uuid().v4();
    final progress = VideoImportProgressReporter(
      totalFrameLimit: effectiveMaximum,
      byteQuota: byteQuota,
      onProgress: onProgress,
    );
    final progressSubscription = onProgress == null
        ? null
        : _media.events.listen((event) {
            if (event.type != 'videoImportProgress' ||
                event.payload['operationId'] != operationId) {
              return;
            }
            final extractedFrames = _asInt(event.payload['extractedFrames']);
            final totalFrames = _asInt(event.payload['totalFrames']);
            final stagedBytes = _asInt(event.payload['stagedBytes']);
            if (extractedFrames == null ||
                totalFrames == null ||
                stagedBytes == null) {
              return;
            }
            progress.report(
              extractedFrames: extractedFrames,
              totalFrames: totalFrames,
              stagedBytes: stagedBytes,
            );
          }, onError: (_, __) {});

    final token = cancellationToken;
    var cancelRequested = false;
    Object? result;
    try {
      final extraction = _media.invoke<Object?>('extractVideoFrames', {
        'operationId': operationId,
        'reference': reference,
        'displayName': displayName,
        'maximumFrames': effectiveMaximum,
        'byteQuota': byteQuota,
      });
      // Poll the cooperative token while the host decodes; a cancellation
      // asks the native loop to abort between frames.
      while (token != null && !token.isCancelled) {
        final finished = await Future.any<bool>([
          extraction.then((_) => true),
          Future<void>.delayed(
            const Duration(milliseconds: 200),
          ).then((_) => false),
        ]);
        if (finished) break;
      }
      if (token?.isCancelled ?? false) {
        cancelRequested = true;
        try {
          await _media.invoke<Object?>('cancelVideoFrameExtraction', {
            'operationId': operationId,
          });
        } catch (_) {
          // Still await the extraction result so native cleanup can finish.
        }
      }
      result = await extraction;
      if (cancelRequested || (token?.isCancelled ?? false)) {
        throw PlatformServiceException(
          code: AndroidMediaErrorCode.videoImportCancelled.wireName,
          message: 'Video frame extraction was cancelled.',
        );
      }
      final batch = _videoImportBatchFromResult(
        result,
        effectiveMaximum,
        byteQuota,
      );
      var stagedBytes = 0;
      for (final frame in batch.frames) {
        stagedBytes += frame.asset.byteLength ?? 0;
      }
      progress.report(
        extractedFrames: batch.frames.length,
        totalFrames: batch.frames.length,
        stagedBytes: stagedBytes,
      );
      if (token?.isCancelled ?? false) {
        throw PlatformServiceException(
          code: AndroidMediaErrorCode.videoImportCancelled.wireName,
          message: 'Video frame extraction was cancelled.',
        );
      }
      return batch;
    } catch (error) {
      if (result != null) await _releaseVideoResult(result);
      if (cancelRequested || (token?.isCancelled ?? false)) {
        if (error is PlatformServiceException &&
            error.code == AndroidMediaErrorCode.videoImportCancelled.wireName) {
          rethrow;
        }
        throw PlatformServiceException(
          code: AndroidMediaErrorCode.videoImportCancelled.wireName,
          message: 'Video frame extraction was cancelled.',
          cause: error,
        );
      }
      rethrow;
    } finally {
      try {
        await progressSubscription?.cancel();
      } catch (_) {
        // A detached event channel must not mask the extraction result.
      }
    }
  }

  Future<void> _releaseVideoResult(Object? result) async {
    final raw = _objectMap(result);
    final rawFrames = raw['frames'];
    if (rawFrames is! List) return;
    final paths = <String>[];
    for (final rawFrame in rawFrames) {
      final localPath = _objectMap(_objectMap(rawFrame)['asset'])['localPath'];
      if (localPath is String && localPath.isNotEmpty) paths.add(localPath);
    }
    if (paths.isEmpty) return;
    try {
      await _media.invoke<Object?>('releaseTemporaryAssets', {
        'localPaths': paths,
      });
    } catch (_) {
      // Native cache retention remains the fallback if the host detached.
    }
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

int? _asInt(Object? value) {
  if (value is int) return value;
  if (value is num && value.isFinite) return value.toInt();
  return null;
}

class AndroidMediaDiscoveryService implements MediaDiscoveryService {
  final AndroidMediaChannel _media;

  const AndroidMediaDiscoveryService(this._media);

  @override
  Future<ScreenshotDiscoveryResult> discoverRecentScreenshots({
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
    final raw = _objectMap(
      await _media.invoke<Object?>('queryRecentScreenshots', {
        'limit': limit.clamp(1, 100),
      }),
    );
    final skipped = <DiscoverySkippedItem>[
      for (final item in (raw['skipped'] as List?) ?? const []) ...[
        if (item is Map)
          DiscoverySkippedItem(
            reference: _objectMap(item)['reference'] as String? ?? '',
            displayName: _objectMap(item)['displayName'] as String?,
            code: _objectMap(item)['code'] as String? ?? 'unknown',
            message: _objectMap(item)['message'] as String? ?? '',
          ),
      ],
    ];
    return ScreenshotDiscoveryResult(
      assets: _assetsFromResult(raw['assets']),
      skipped: skipped,
    );
  }
}

class AndroidExportDestinationService implements ExportDestinationService {
  final AndroidMediaChannel _media;
  final bool requiresLegacyExportPermission;
  final Future<Directory> Function() _temporaryDirectory;

  AndroidExportDestinationService(
    this._media, {
    this.requiresLegacyExportPermission = false,
    Future<Directory> Function()? temporaryDirectory,
  }) : _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory;

  @override
  Future<String> selectExportPath({
    required String suggestedName,
    required String extension,
  }) async {
    // Destination-time legacy permission: API <= 28 devices need
    // WRITE_EXTERNAL_STORAGE for MediaStore writes; the prompt appears only
    // when the user first exports, never at startup.
    final state = await _ensureLegacyExportPermission();
    if (state != 'notRequired' && state != 'granted') {
      throw PlatformServiceException(
        code: 'permission_denied',
        message:
            'Storage permission is required to save exports on this device.',
      );
    }
    final temporary = await _temporaryDirectory();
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

  /// Returns the legacy export permission state, requesting the permission
  /// when the platform requires it and the user has not decided yet.
  Future<String> _ensureLegacyExportPermission() async {
    if (!requiresLegacyExportPermission) {
      return 'notRequired';
    }
    final result = _objectMap(
      await _media.invoke<Object?>('ensureLegacyExportPermission'),
    );
    final state = result['state'];
    if (state is! String) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.androidMediaContractMismatch.wireName,
        message:
            'The native export permission response did not include a state.',
      );
    }
    return state;
  }

  @override
  Future<String> finalizeEngineOutput(String sourcePath) {
    return _saveToMediaStore(
      sourcePath,
      displayName: p.basename(sourcePath),
      mimeType: storage_helpers.mimeTypeFor(sourcePath),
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
    final uri = result['uri'];
    if (uri is! String || uri.isEmpty) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.androidMediaContractMismatch.wireName,
        message: 'The native export did not return a valid durable reference.',
      );
    }
    try {
      await File(sourcePath).delete();
    } on FileSystemException {
      // MediaStore already owns the durable copy; cache cleanup is best-effort.
    }
    return uri;
  }
}

class AndroidSlicedExportDestinationService
    implements SlicedExportDestinationService {
  final AndroidMediaChannel _media;
  final Future<Directory> Function() _temporaryDirectory;
  final Map<String, _AndroidSlicedExportTarget> _targets = {};

  AndroidSlicedExportDestinationService(
    this._media, {
    Future<Directory> Function()? temporaryDirectory,
  }) : _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory;

  @override
  Future<String?> selectSlicedExportDirectory({
    required String suggestedName,
  }) async {
    final selection = await _media.invoke<Object?>('selectSlicedExportTree');
    if (selection == null) return null;
    final treeUri = _objectMap(selection)['treeUri'];
    if (treeUri is! String || !treeUri.startsWith('content://')) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.androidMediaContractMismatch.wireName,
        message: 'Android returned an invalid sliced export destination.',
      );
    }
    final temporary = await _temporaryDirectory();
    final jobDirectory = Directory(
      p.join(temporary.path, 'stitcher_sliced_exports', const Uuid().v4()),
    );
    await jobDirectory.create(recursive: true);
    final destination = p.join(jobDirectory.path, 'output');
    _targets[destination] = _AndroidSlicedExportTarget(
      treeUri: treeUri,
      collectionName: '$suggestedName slices',
    );
    return destination;
  }

  @override
  Future<SlicedExportReceipt> finalizeSlicedEngineOutput(
    String sourceDirectory,
  ) async {
    final target = _targets[sourceDirectory];
    if (target == null) {
      throw const PlatformServiceException(
        code: 'android_sliced_export_destination_missing',
        message: 'The selected Android export destination is no longer active.',
      );
    }
    final result = _objectMap(
      await _media.invoke<Object?>('publishSlicedExport', {
        'sourceDirectory': sourceDirectory,
        'treeUri': target.treeUri,
        'collectionName': target.collectionName,
      }),
    );
    final collectionReference = result['collectionReference'];
    final rawSlices = result['sliceReferences'];
    if (collectionReference is! String ||
        collectionReference.isEmpty ||
        rawSlices is! List ||
        rawSlices.isEmpty ||
        rawSlices.any((slice) => slice is! String || slice.isEmpty)) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.androidMediaContractMismatch.wireName,
        message: 'Android returned an invalid sliced export receipt.',
      );
    }
    _targets.remove(sourceDirectory);
    return SlicedExportReceipt(
      collectionReference: collectionReference,
      sliceReferences: rawSlices.cast<String>(),
    );
  }

  @override
  Future<void> discardSlicedEngineOutput(String sourceDirectory) async {
    await _media.invoke<Object?>('discardSlicedExport', {
      'sourceDirectory': sourceDirectory,
    });
    _targets.remove(sourceDirectory);
  }
}

class _AndroidSlicedExportTarget {
  final String treeUri;
  final String collectionName;

  const _AndroidSlicedExportTarget({
    required this.treeUri,
    required this.collectionName,
  });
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
  bool canDeleteReference(String originalReference) {
    final uri = Uri.tryParse(originalReference);
    return uri?.scheme == 'content' &&
        uri?.host == 'media' &&
        uri!.pathSegments.isNotEmpty &&
        int.tryParse(uri.pathSegments.last) != null;
  }

  @override
  Future<bool> requestDeletion(List<String> originalReferences) async {
    final references = originalReferences
        .where(canDeleteReference)
        .toSet()
        .toList(growable: false);
    if (references.isEmpty) return false;
    final result = _objectMap(
      await _media.invoke<Object?>('requestDeleteOriginals', {
        'originalReferences': references,
        'permanent': false,
      }),
    );
    if (result['approved'] is! bool ||
        result['action'] != 'trash' ||
        result['count'] != references.length) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.androidMediaContractMismatch.wireName,
        message: 'Android returned an invalid original-deletion result.',
      );
    }
    return result['approved'] as bool;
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
  int byteQuota,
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
  var stagedBytes = 0;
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
    final frameBytes = rawAsset['byteLength'] as int;
    if (frameBytes > byteQuota - stagedBytes) {
      throw PlatformServiceException(
        code: AndroidMediaErrorCode.videoStagingQuotaExceeded.wireName,
        message:
            'Decoded frames exceed the video staging quota; choose a shorter recording.',
      );
    }
    stagedBytes += frameBytes;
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
