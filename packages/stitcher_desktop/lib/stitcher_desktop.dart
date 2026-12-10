library;

export 'clipboard_import.dart';
export 'file_drop.dart';
export 'media_discovery.dart';
export 'video_import.dart';
export 'advanced_services.dart';

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show QueryExecutor;
import 'package:drift_flutter/drift_flutter.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:stitcher_platform_api/platform_storage_helpers.dart'
    as storage_helpers;
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:uuid/uuid.dart';

import 'clipboard_import.dart';
import 'advanced_services.dart';
import 'file_drop.dart';
import 'media_discovery.dart';
import 'portal_file_dialogs.dart';
import 'windows_known_folders.dart';
import 'video_import.dart';

PlatformServiceBundle createDesktopPlatformServices(
  StitchPlatform platform, {
  Future<Directory> Function()? documentsDirectory,
  ExportDestinationService? exportDestinationService,
  SlicedExportDestinationService? slicedExportDestinationService,
  LiveCaptureService? liveCaptureService,
  WebPageCaptureService? webPageCaptureService,
  OcrService? ocrService,
  ProjectCloudSyncService? cloudSyncService,
  PluginCatalogService? pluginCatalogService,
  DeviceMockupCatalogService? deviceMockupCatalogService,
}) {
  assert(
    platform == StitchPlatform.linux || platform == StitchPlatform.windows,
  );
  final mediaDiscoveryService = switch (platform) {
    StitchPlatform.linux => DesktopMediaDiscoveryService(
      LinuxScreenshotPathAdapter(),
    ),
    StitchPlatform.windows => DesktopMediaDiscoveryService(
      WindowsScreenshotPathAdapter(
        knownFolders: WindowsShellKnownFolderResolver(),
      ),
    ),
    _ => throw StateError('Unsupported desktop platform: $platform'),
  };
  // Linux operations detect the xdg-desktop-portal per call and fall back to
  // the classic GTK picker when the portal is unavailable.
  final portalDialogs = platform == StitchPlatform.linux
      ? PortalFileDialogService()
      : null;
  final folderWatchService = DesktopFolderWatchService(
    portalDialogs: portalDialogs,
  );
  final clipboardImageImportService = DesktopClipboardImageImportService(
    platform,
  );
  final externalFileImportService = DesktopExternalFileImportService(
    platform,
    temporaryRoot: defaultDesktopTemporaryAssetRoot,
  );
  final ffmpeg = findDesktopMediaExecutable('ffmpeg');
  final ffprobe = findDesktopMediaExecutable('ffprobe');
  final gstLaunch = platform == StitchPlatform.linux
      ? findDesktopGstLaunchExecutable(ffmpegExecutable: ffmpeg)
      : null;
  final gstInspect = platform == StitchPlatform.linux
      ? findDesktopGstInspectExecutable(
          gstLaunchExecutable: gstLaunch,
          ffmpegExecutable: ffmpeg,
        )
      : null;
  final videoImportService = DesktopVideoImportService(
    platform: platform,
    ffmpegExecutable: ffmpeg,
    ffprobeExecutable: ffprobe,
    portalDialogs: portalDialogs,
  );
  final defaultLiveCaptureService = DesktopLiveCaptureService(
    platform: platform,
    ffmpegExecutable: ffmpeg,
    gstLaunchExecutable: gstLaunch,
    gstInspectExecutable: gstInspect,
    windowsCaptureInput: platform == StitchPlatform.windows
        ? WindowsCaptureInput.ddagrab
        : WindowsCaptureInput.gdigrab,
    temporaryDirectory: defaultDesktopTemporaryAssetRoot,
  );
  final defaultWebPageCaptureService = DesktopWebPageCaptureService(
    chromiumExecutable: findDesktopChromiumExecutable(),
    firefoxExecutable: findDesktopFirefoxExecutable(),
    temporaryDirectory: defaultDesktopTemporaryAssetRoot,
  );
  final defaultOcrService = DesktopOcrService(
    tesseractExecutable: findDesktopMediaExecutable('tesseract'),
  );
  const defaultDeviceMockupCatalogService = BuiltInDeviceMockupCatalogService();
  final liveCapture = liveCaptureService ?? defaultLiveCaptureService;
  final webCapture = webPageCaptureService ?? defaultWebPageCaptureService;
  final ocr = ocrService ?? defaultOcrService;
  final cloudSync = cloudSyncService ?? ConfigurableDesktopCloudSyncService();
  final pluginCatalog =
      pluginCatalogService ??
      ConfigurableDesktopPluginCatalogService(
        installDirectoryProvider: documentsDirectory == null
            ? null
            : () async {
                final documents = await documentsDirectory();
                return Directory(p.join(documents.path, 'plugins'));
              },
      );
  final mockups =
      deviceMockupCatalogService ?? defaultDeviceMockupCatalogService;
  final supportsFileSharing = platform == StitchPlatform.windows;
  return PlatformServiceBundle(
    platform: platform,
    platformLabel: platform == StitchPlatform.windows ? 'Windows' : 'Linux',
    capabilities: {
      PlatformCapability.canImportPhotos,
      PlatformCapability.canDiscoverScreenshots,
      PlatformCapability.canWatchFolders,
      PlatformCapability.canOpenContainingFolder,
      PlatformCapability.canImportClipboardImage,
      PlatformCapability.canImportDroppedFiles,
      PlatformCapability.canExportSlicedImages,
      if (videoImportService.isAvailable) PlatformCapability.canImportVideo,
      PlatformCapability.canReferenceExternalSources,
      if (supportsFileSharing) PlatformCapability.canShareFiles,
      if (liveCapture.isAvailable) PlatformCapability.canLiveCapture,
      if (webCapture.isAvailable) PlatformCapability.canCaptureWebPages,
      if (ocr.isAvailable) PlatformCapability.canOcr,
      if (cloudSync.isConfigured) PlatformCapability.canCloudSync,
      if (pluginCatalog.isConfigured) PlatformCapability.canInstallPlugins,
      PlatformCapability.canUseDeviceMockups,
    },
    importService: DesktopImportService(platform, portalDialogs: portalDialogs),
    mediaDiscoveryService: mediaDiscoveryService,
    exportDestinationService:
        exportDestinationService ??
        DesktopExportDestinationService(portalDialogs: portalDialogs),
    slicedExportDestinationService:
        slicedExportDestinationService ??
        DesktopSlicedExportDestinationService(portalDialogs: portalDialogs),
    shareService: supportsFileSharing ? DesktopShareService() : null,
    folderWatchService: folderWatchService,
    openLocationService: DesktopOpenLocationService(platform),
    applicationIndexStorageService: documentsDirectory == null
        ? const DesktopApplicationIndexStorageService()
        : DesktopApplicationIndexStorageService.forTesting(documentsDirectory),
    projectStorageService: documentsDirectory == null
        ? const DesktopProjectStorageService()
        : DesktopProjectStorageService.forTesting(documentsDirectory),
    temporaryAssetService: const DesktopTemporaryAssetService(),
    clipboardImageImportService: clipboardImageImportService,
    externalFileImportService: externalFileImportService,
    fileDropTargetService: const DesktopFileDropTargetService(),
    videoImportService: videoImportService,
    liveCaptureService: liveCapture,
    webPageCaptureService: webCapture,
    ocrService: ocr,
    cloudSyncService: cloudSync,
    pluginCatalogService: pluginCatalog,
    deviceMockupCatalogService: mockups,
  );
}

class DesktopApplicationIndexStorageService
    implements ApplicationIndexStorageService {
  static const _databaseName = 'stitcher_index';

  final Future<Directory> Function()? _documentsDirectoryOverride;

  const DesktopApplicationIndexStorageService()
    : _documentsDirectoryOverride = null;

  DesktopApplicationIndexStorageService.forTesting(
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

class DesktopProjectStorageService implements ProjectStorageService {
  final Future<Directory> Function()? _documentsDirectoryOverride;

  const DesktopProjectStorageService() : _documentsDirectoryOverride = null;

  DesktopProjectStorageService.forTesting(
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
      throw const PlatformServiceException(
        code: 'invalid_project_id',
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

class DesktopImportService implements ImportService {
  final StitchPlatform platform;
  final PortalFileDialogService? portalDialogs;

  const DesktopImportService(this.platform, {this.portalDialogs});

  @override
  Future<List<PlatformAsset>> pickImages({bool allowMultiple = true}) async {
    try {
      final picked = await _portalOrPickerImagePaths(allowMultiple);
      return [
        for (var index = 0; index < picked.length; index++)
          PlatformAsset(
            id: 'desktop-picker-$index-${picked[index]}',
            displayName: p.basename(picked[index]),
            localPath: picked[index],
            originalReference: picked[index],
            byteLength: await _fileSize(picked[index]),
            mimeType: storage_helpers.mimeTypeFor(picked[index]),
            sourcePlatform: platform,
          ),
      ];
    } catch (error) {
      throw PlatformServiceException(
        code: 'desktop_image_picker_failed',
        message: 'The system image picker could not be opened.',
        cause: error,
      );
    }
  }

  static Future<int> _fileSize(String path) async {
    try {
      return (await File(path).stat()).size;
    } catch (_) {
      return 0;
    }
  }

  /// Opens the image picker through the portal when available, falling back
  /// to the classic GTK/Windows picker per operation.
  Future<List<String>> _portalOrPickerImagePaths(bool allowMultiple) async {
    final portalService = portalDialogs;
    if (portalService != null) {
      try {
        if (await portalService.isAvailable) {
          final paths = await portalService.open(
            title: 'Choose images',
            multiple: allowMultiple,
            filters: const [
              (
                'Images',
                [
                  (0, '*.png'),
                  (0, '*.jpg'),
                  (0, '*.jpeg'),
                  (0, '*.webp'),
                  (0, '*.avif'),
                  (0, '*.heic'),
                  (0, '*.heif'),
                  (1, 'image/*'),
                ],
              ),
            ],
          );
          if (paths != null) return paths;
          return const []; // User cancelled through the portal.
        }
      } catch (_) {
        // Portal failed; fall back to the classic picker.
      }
    }
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: allowMultiple,
      type: FileType.custom,
      allowedExtensions: storage_helpers.supportedImageExtensions,
      withData: false,
    );
    if (result == null) return const [];
    return [
      for (final file in result.files)
        if (file.path case final String path) path,
    ];
  }

  @override
  Future<List<PlatformAsset>> receiveSharedImages() {
    throw const PlatformServiceException(
      code: 'desktop_shared_input_not_wired',
      message: 'Shared-file input is not configured for this desktop build.',
    );
  }
}

class DesktopExternalFileImportService implements ExternalFileImportService {
  final StitchPlatform platform;
  final DesktopTemporaryDirectoryProvider? temporaryRoot;

  const DesktopExternalFileImportService(this.platform, {this.temporaryRoot});

  @override
  Future<List<PlatformAsset>> importPaths(List<String> paths) async {
    final assets = <PlatformAsset>[];
    final seen = <String>{};
    String? normalizedTemporaryRoot;
    final temporaryRootProvider = temporaryRoot;
    if (temporaryRootProvider != null) {
      try {
        normalizedTemporaryRoot = p.normalize(
          p.absolute((await temporaryRootProvider()).path),
        );
      } catch (_) {
        // A temporary-root lookup must not make ordinary file import fail.
      }
    }
    for (final rawPath in paths) {
      final path = p.normalize(p.absolute(rawPath));
      final mimeType = storage_helpers.mimeTypeFor(path);
      if (!seen.add(path) || mimeType?.startsWith('image/') != true) continue;
      final file = File(path);
      if (!await file.exists()) continue;
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) continue;
      assets.add(
        PlatformAsset(
          id: 'desktop-file-${const Uuid().v4()}',
          displayName: p.basename(path),
          localPath: path,
          originalReference: path,
          capturedAtUtc: stat.modified.toUtc(),
          byteLength: stat.size,
          mimeType: mimeType,
          sourcePlatform: platform,
          isTemporary:
              normalizedTemporaryRoot != null &&
              p.isWithin(normalizedTemporaryRoot, path),
        ),
      );
    }
    return List.unmodifiable(assets);
  }
}

class DesktopExportDestinationService implements ExportDestinationService {
  final PortalFileDialogService? portalDialogs;

  DesktopExportDestinationService({this.portalDialogs});

  @override
  Future<String?> selectExportPath({
    required String suggestedName,
    required String extension,
  }) async {
    final portalService = portalDialogs;
    if (portalService != null) {
      try {
        if (await portalService.isAvailable) {
          return await portalService.save(
            title: 'Save stitched image',
            suggestedName: '$suggestedName.$extension',
          );
        }
      } catch (_) {
        // Portal failed; fall back to the classic save dialog.
      }
    }
    return FilePicker.platform.saveFile(
      dialogTitle: 'Save stitched image',
      fileName: '$suggestedName.$extension',
      type: FileType.custom,
      allowedExtensions: [extension],
    );
  }

  @override
  Future<String> finalizeEngineOutput(String sourcePath) =>
      Future<String>.error(
        const PlatformServiceException(
          code: 'desktop_export_finalization_unsupported',
          message: 'Desktop exports are written directly to the chosen path.',
        ),
      );
}

typedef DesktopDirectoryPicker = Future<String?> Function();

class DesktopSlicedExportDestinationService
    implements SlicedExportDestinationService {
  final DesktopDirectoryPicker _pickDirectory;

  DesktopSlicedExportDestinationService({
    DesktopDirectoryPicker? pickDirectory,
    PortalFileDialogService? portalDialogs,
  }) : _pickDirectory = pickDirectory ?? _portalDirectoryPicker(portalDialogs);

  static DesktopDirectoryPicker _portalDirectoryPicker(
    PortalFileDialogService? portalDialogs,
  ) {
    return () async {
      final portalService = portalDialogs;
      if (portalService != null) {
        try {
          if (await portalService.isAvailable) {
            final paths = await portalService.open(
              title: 'Choose a folder for PNG slices',
              directory: true,
            );
            if (paths == null || paths.isEmpty) return null;
            return paths.first;
          }
        } catch (_) {
          // Portal failed; fall back to the classic folder picker.
        }
      }
      return FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Choose a folder for PNG slices',
      );
    };
  }

  @override
  Future<String?> selectSlicedExportDirectory({
    required String suggestedName,
  }) async {
    try {
      final selected = await _pickDirectory();
      if (selected == null) return null;
      final parent = Directory(selected);
      if (!p.isAbsolute(selected) || !await parent.exists()) {
        throw const PlatformServiceException(
          code: 'desktop_export_directory_missing',
          message: 'The selected export folder is no longer available.',
        );
      }
      final stem = _safeDirectoryName(suggestedName);
      for (var index = 0; index <= 10_000; index++) {
        final name = index == 0 ? stem : '$stem ($index)';
        final candidate = p.join(parent.path, name);
        if (await FileSystemEntity.type(candidate, followLinks: false) ==
            FileSystemEntityType.notFound) {
          return candidate;
        }
      }
      throw const PlatformServiceException(
        code: 'desktop_export_name_exhausted',
        message: 'A unique sliced export folder could not be allocated.',
      );
    } on PlatformServiceException {
      rethrow;
    } catch (error) {
      throw PlatformServiceException(
        code: 'desktop_export_directory_picker_failed',
        message: 'The sliced export folder could not be selected.',
        cause: error,
      );
    }
  }

  @override
  Future<SlicedExportReceipt> finalizeSlicedEngineOutput(
    String sourceDirectory,
  ) async {
    try {
      if (await FileSystemEntity.type(sourceDirectory, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const PlatformServiceException(
          code: 'desktop_sliced_export_missing',
          message: 'The rendered sliced export directory does not exist.',
        );
      }
      final indexed = <(int, String)>[];
      await for (final entity in Directory(
        sourceDirectory,
      ).list(followLinks: false)) {
        if (await FileSystemEntity.type(entity.path, followLinks: false) !=
            FileSystemEntityType.file) {
          throw const PlatformServiceException(
            code: 'desktop_sliced_export_invalid',
            message: 'The sliced export contains an unexpected entry.',
          );
        }
        final match = RegExp(
          r'^slice_(\d+)\.png$',
        ).firstMatch(p.basename(entity.path));
        final index = match == null ? null : int.tryParse(match.group(1)!);
        if (index == null ||
            p.basename(entity.path) !=
                'slice_${index.toString().padLeft(4, '0')}.png' ||
            !await _hasPngSignature(entity.path)) {
          throw const PlatformServiceException(
            code: 'desktop_sliced_export_invalid',
            message: 'The sliced export contains an invalid PNG slice.',
          );
        }
        indexed.add((index, entity.path));
      }
      indexed.sort((left, right) => left.$1.compareTo(right.$1));
      if (indexed.isEmpty ||
          indexed.indexed.any((entry) => entry.$1 != entry.$2.$1)) {
        throw const PlatformServiceException(
          code: 'desktop_sliced_export_incomplete',
          message: 'The sliced export is empty or has a missing slice.',
        );
      }
      return SlicedExportReceipt(
        collectionReference: sourceDirectory,
        sliceReferences: [for (final entry in indexed) entry.$2],
      );
    } on PlatformServiceException {
      rethrow;
    } catch (error) {
      throw PlatformServiceException(
        code: 'desktop_sliced_export_validation_failed',
        message: 'The sliced export could not be validated.',
        cause: error,
      );
    }
  }

  @override
  Future<void> discardSlicedEngineOutput(String sourceDirectory) async {
    // Desktop output is user-owned. Rust removes its own temporary directory.
  }
}

String _safeDirectoryName(String suggestedName) {
  var safe = suggestedName
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
      .trim()
      .replaceAll(RegExp(r'[. ]+$'), '');
  if (safe.isEmpty ||
      RegExp(
        r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\..*)?$',
        caseSensitive: false,
      ).hasMatch(safe)) {
    safe = 'Stitch';
  }
  if (safe.length > 80) safe = safe.substring(0, 80).trimRight();
  return '$safe slices';
}

Future<bool> _hasPngSignature(String path) async {
  final file = await File(path).open();
  try {
    final bytes = await file.read(8);
    const signature = [137, 80, 78, 71, 13, 10, 26, 10];
    if (bytes.length != signature.length) return false;
    for (var index = 0; index < signature.length; index++) {
      if (bytes[index] != signature[index]) return false;
    }
    return true;
  } finally {
    await file.close();
  }
}

class DesktopShareService implements ShareService {
  @override
  Future<void> shareFile(String path, {String? text}) async {
    try {
      await Share.shareXFiles([XFile(path)], text: text);
    } catch (error) {
      throw PlatformServiceException(
        code: 'desktop_share_failed',
        message: 'No compatible desktop share target was available.',
        cause: error,
      );
    }
  }
}

class DesktopFolderWatchService
    implements FolderWatchService, DisposablePlatformService {
  final StreamController<FolderChange> _changes = StreamController.broadcast();
  final PortalFileDialogService? portalDialogs;
  DesktopFolderWatchBackend? _backend;
  Timer? _pollTimer;
  String? _watchId;
  final Set<String> _orphanedWatchIds = {};
  bool _polling = false;
  bool _disposed = false;

  DesktopFolderWatchService({this.portalDialogs});

  void bindBackend(DesktopFolderWatchBackend backend) {
    if (_watchId != null || _orphanedWatchIds.isNotEmpty) {
      throw StateError('Cannot replace the folder-watch backend while active.');
    }
    _backend = backend;
  }

  @override
  Stream<FolderChange> get changes => _changes.stream;

  @override
  Future<List<String>> chooseFolders() async {
    final portalService = portalDialogs;
    if (portalService != null) {
      try {
        if (await portalService.isAvailable) {
          final paths = await portalService.open(
            title: 'Choose a screenshot folder',
            directory: true,
          );
          if (paths != null) {
            return paths.isEmpty ? const [] : paths;
          }
          return const []; // User cancelled through the portal.
        }
      } catch (_) {
        // Portal failed; fall back to the classic folder picker.
      }
    }
    final selected = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'Choose a screenshot folder',
    );
    return selected == null ? const [] : [selected];
  }

  @override
  Future<void> startWatching(List<String> folders) async {
    final paths = folders.toSet().toList(growable: false);
    if (paths.isEmpty) {
      await stopWatching();
      return;
    }

    final backend = _backend;
    if (backend == null) {
      throw const PlatformServiceException(
        code: 'folder_watch_engine_unavailable',
        message: 'The Rust folder-watch engine is not available.',
      );
    }

    // Start the candidate before touching the current watch. A failure to
    // retire the current ID rolls the candidate back, leaving the existing
    // watch and polling timer intact and retryable.
    final nextWatchId = await _startBackendWatch(backend, paths);
    final previousWatchId = _watchId;
    final previousPollTimer = _pollTimer;
    if (previousWatchId != null) {
      try {
        await backend.stop(previousWatchId);
      } catch (error) {
        try {
          await backend.stop(nextWatchId);
        } catch (_) {
          // Retain the candidate ID so a later start/stop can retry cleanup.
          _orphanedWatchIds.add(nextWatchId);
        }
        throw PlatformServiceException(
          code: 'folder_watch_replace_failed',
          message: 'The existing folder watch could not be replaced safely.',
          cause: error,
        );
      }
    }

    _watchId = nextWatchId;
    _pollTimer = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => unawaited(_poll()),
    );
    previousPollTimer?.cancel();

    if (await _retryOrphanedStops(backend) case final Object cleanupError) {
      _changes.addError(
        PlatformServiceException(
          code: 'folder_watch_cleanup_failed',
          message: 'A previous folder watch could not be stopped.',
          cause: cleanupError,
        ),
      );
    }
  }

  Future<String> _startBackendWatch(
    DesktopFolderWatchBackend backend,
    List<String> paths,
  ) async {
    try {
      return await backend.start(paths);
    } on PlatformServiceException {
      rethrow;
    } catch (error) {
      final code = _extractWatchErrorCode(error);
      throw PlatformServiceException(
        code: code ?? 'folder_watch_start_failed',
        message: code == 'watchInotifyLimit'
            ? 'The system inotify watch limit was reached while watching folders.'
            : 'One or more screenshot folders could not be watched.',
        cause: error,
      );
    }
  }

  static String? _extractWatchErrorCode(Object error) {
    try {
      final dynamic dynamicError = error;
      final Object? rawCode = dynamicError.code;
      if (rawCode == 'watchInotifyLimit') return 'watchInotifyLimit';
    } catch (_) {}
    final text = error.toString();
    if (text.contains('watchInotifyLimit')) return 'watchInotifyLimit';
    return null;
  }

  @override
  Future<void> stopWatching() async {
    final backend = _backend;
    final watchId = _watchId;
    Object? stopError;
    if (watchId != null && backend != null) {
      try {
        await backend.stop(watchId);
        if (_watchId == watchId) {
          _pollTimer?.cancel();
          _pollTimer = null;
          _watchId = null;
        }
      } catch (error) {
        // Keep the active ID and timer so stopWatching can safely retry.
        stopError = error;
      }
    }

    final cleanupError = backend == null
        ? null
        : await _retryOrphanedStops(backend);
    final failure = stopError ?? cleanupError;
    if (failure != null) {
      throw PlatformServiceException(
        code: 'folder_watch_stop_failed',
        message: 'One or more folder watches could not be stopped.',
        cause: failure,
      );
    }
  }

  Future<Object?> _retryOrphanedStops(DesktopFolderWatchBackend backend) async {
    Object? firstError;
    for (final watchId in _orphanedWatchIds.toList(growable: false)) {
      try {
        await backend.stop(watchId);
        _orphanedWatchIds.remove(watchId);
      } catch (error) {
        firstError ??= error;
      }
    }
    return firstError;
  }

  Future<void> _poll() async {
    final backend = _backend;
    final watchId = _watchId;
    if (_polling || backend == null || watchId == null) return;
    _polling = true;
    try {
      final events = await backend.poll(watchId);
      for (final event in events) {
        if (event.error case final String error) {
          _changes.addError(
            PlatformServiceException(
              code: 'folder_watch_failed',
              message: error,
            ),
          );
          continue;
        }
        for (final path in event.paths) {
          _changes.add(
            FolderChange(
              path: path,
              wasRemoved: event.kind == 'remove' || event.kind == 'removed',
            ),
          );
        }
      }
    } catch (error, stackTrace) {
      final isNotFound = _isWatchNotFound(error);
      if (isNotFound && _watchId == watchId) {
        _pollTimer?.cancel();
        _pollTimer = null;
        _watchId = null;
      }
      if (!_changes.isClosed) {
        _changes.addError(
          PlatformServiceException(
            code: isNotFound ? 'watchNotFound' : 'folder_watch_failed',
            message: 'A watched folder became unavailable.',
            cause: error,
          ),
          stackTrace,
        );
      }
    } finally {
      _polling = false;
    }
  }

  static bool _isWatchNotFound(Object error) {
    try {
      final dynamic dynamicError = error;
      if (dynamicError.code == 'watchNotFound') return true;
    } catch (_) {}
    return error.toString().contains('watchNotFound');
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _pollTimer?.cancel();
    _pollTimer = null;
    try {
      await stopWatching();
    } catch (_) {}
    await _changes.close();
  }
}

abstract interface class DesktopFolderWatchBackend {
  Future<String> start(List<String> paths);
  Future<List<DesktopFolderWatchEvent>> poll(String watchId);
  Future<void> stop(String watchId);
}

class DesktopFolderWatchEvent {
  final List<String> paths;
  final String kind;
  final String? error;

  const DesktopFolderWatchEvent({
    required this.paths,
    required this.kind,
    this.error,
  });
}

class DesktopOpenLocationService implements OpenLocationService {
  final StitchPlatform platform;
  final Future<ProcessResult> Function(String executable, List<String> args)
  _processRunner;

  const DesktopOpenLocationService(
    this.platform, {
    Future<ProcessResult> Function(String executable, List<String> args)?
    processRunner,
  }) : _processRunner = processRunner ?? Process.run;

  @override
  Future<void> openContainingFolder(String path) async {
    final normalized = p.normalize(p.absolute(path));
    final isDirectory =
        await FileSystemEntity.type(normalized, followLinks: false) ==
        FileSystemEntityType.directory;
    final ProcessResult result;
    try {
      if (platform == StitchPlatform.windows) {
        final args = isDirectory
            ? <String>[normalized]
            : <String>['/select,$normalized'];
        result = await _processRunner('explorer.exe', args);
      } else {
        final target = isDirectory ? normalized : File(normalized).parent.path;
        result = await _processRunner('xdg-open', [target]);
      }
    } on ProcessException catch (error) {
      throw PlatformServiceException(
        code: 'open_location_failed',
        message: 'The file manager could not reveal the exported file.',
        cause: error,
      );
    }
    // Windows explorer.exe routinely returns exit code 1 even on success.
    final succeeded = platform == StitchPlatform.windows
        ? (result.exitCode == 0 || result.exitCode == 1)
        : result.exitCode == 0;
    if (!succeeded) {
      throw PlatformServiceException(
        code: 'open_location_failed',
        message: 'The file manager could not reveal the exported file.',
        cause: result.stderr,
      );
    }
  }
}
