library;

export 'clipboard_import.dart';
export 'media_discovery.dart';
export 'video_import.dart';

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show QueryExecutor;
import 'package:drift_flutter/drift_flutter.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:uuid/uuid.dart';

import 'clipboard_import.dart';
import 'media_discovery.dart';
import 'video_import.dart';

PlatformServiceBundle createDesktopPlatformServices(StitchPlatform platform) {
  assert(
    platform == StitchPlatform.linux || platform == StitchPlatform.windows,
  );
  final mediaDiscoveryService = switch (platform) {
    StitchPlatform.linux => DesktopMediaDiscoveryService(
      LinuxScreenshotPathAdapter(),
    ),
    StitchPlatform.windows => DesktopMediaDiscoveryService(
      WindowsScreenshotPathAdapter(),
    ),
    _ => throw StateError('Unsupported desktop platform: $platform'),
  };
  final folderWatchService = DesktopFolderWatchService();
  final clipboardImageImportService = DesktopClipboardImageImportService(
    platform,
  );
  final externalFileImportService = DesktopExternalFileImportService(platform);
  final ffmpeg = findDesktopMediaExecutable('ffmpeg');
  final ffprobe = findDesktopMediaExecutable('ffprobe');
  final videoImportService = ffmpeg == null || ffprobe == null
      ? null
      : DesktopVideoImportService(
          platform: platform,
          ffmpegExecutable: ffmpeg,
          ffprobeExecutable: ffprobe,
        );
  final supportsFileSharing = platform == StitchPlatform.windows;
  return PlatformServiceBundle(
    platform: platform,
    platformLabel: platform == StitchPlatform.windows ? 'Windows' : 'Linux',
    capabilities: {
      PlatformCapability.canDiscoverScreenshots,
      PlatformCapability.canWatchFolders,
      PlatformCapability.canOpenContainingFolder,
      PlatformCapability.canImportClipboardImage,
      PlatformCapability.canImportDroppedFiles,
      if (videoImportService != null) PlatformCapability.canImportVideo,
      PlatformCapability.canReferenceExternalSources,
      if (supportsFileSharing) PlatformCapability.canShareFiles,
    },
    importService: DesktopImportService(platform),
    mediaDiscoveryService: mediaDiscoveryService,
    exportDestinationService: DesktopExportDestinationService(),
    shareService: supportsFileSharing ? DesktopShareService() : null,
    folderWatchService: folderWatchService,
    openLocationService: DesktopOpenLocationService(platform),
    applicationIndexStorageService:
        const DesktopApplicationIndexStorageService(),
    projectStorageService: const DesktopProjectStorageService(),
    temporaryAssetService: const DesktopTemporaryAssetService(),
    clipboardImageImportService: clipboardImageImportService,
    externalFileImportService: externalFileImportService,
    videoImportService: videoImportService,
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
      _quarantineApplicationIndex(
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
    // Best-effort rollback keeps a partial rename from making the exact index
    // file set harder to diagnose. Portable project directories are never in
    // this target list.
    for (final (source, quarantine) in moved.reversed) {
      try {
        if (await quarantine.exists() && !await source.exists()) {
          await quarantine.rename(source.path);
        }
      } catch (_) {
        // Preserve the original failure; any successfully quarantined file is
        // still recoverable at its timestamped path.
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
      // An individual project may be moved while the app starts. Other
      // portable projects remain discoverable and the next retry rescans it.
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

class DesktopImportService implements ImportService {
  final StitchPlatform platform;

  const DesktopImportService(this.platform);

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

      return [
        for (var index = 0; index < result.files.length; index++)
          if (result.files[index].path case final String path)
            PlatformAsset(
              id:
                  result.files[index].identifier ??
                  'desktop-picker-$index-$path',
              displayName: result.files[index].name,
              localPath: path,
              originalReference: path,
              byteLength: result.files[index].size,
              mimeType: _mimeTypeFor(result.files[index].name),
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

  const DesktopExternalFileImportService(this.platform);

  @override
  Future<List<PlatformAsset>> importPaths(List<String> paths) async {
    final assets = <PlatformAsset>[];
    final seen = <String>{};
    for (final rawPath in paths) {
      final path = p.normalize(p.absolute(rawPath));
      if (!seen.add(path) || _mimeTypeFor(path) == null) continue;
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
          mimeType: _mimeTypeFor(path),
          sourcePlatform: platform,
        ),
      );
    }
    return List.unmodifiable(assets);
  }
}

class DesktopExportDestinationService implements ExportDestinationService {
  @override
  Future<String?> selectExportPath({
    required String suggestedName,
    required String extension,
  }) {
    return FilePicker.platform.saveFile(
      dialogTitle: 'Save stitched image',
      fileName: '$suggestedName.$extension',
      type: FileType.custom,
      allowedExtensions: [extension],
    );
  }

  @override
  Future<String> saveExport(String sourcePath, String destination) async {
    try {
      if (sourcePath != destination) {
        await File(sourcePath).copy(destination);
      }
      return destination;
    } catch (error) {
      throw PlatformServiceException(
        code: 'desktop_export_save_failed',
        message: 'The exported file could not be copied to its destination.',
        cause: error,
      );
    }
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

class DesktopFolderWatchService implements FolderWatchService {
  final StreamController<FolderChange> _changes = StreamController.broadcast();
  DesktopFolderWatchBackend? _backend;
  Timer? _pollTimer;
  String? _watchId;
  final Set<String> _orphanedWatchIds = {};
  bool _polling = false;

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
    } catch (error) {
      throw PlatformServiceException(
        code: 'folder_watch_start_failed',
        message: 'One or more screenshot folders could not be watched.',
        cause: error,
      );
    }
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
      _changes.addError(
        PlatformServiceException(
          code: 'folder_watch_failed',
          message: 'A watched folder became unavailable.',
          cause: error,
        ),
        stackTrace,
      );
    } finally {
      _polling = false;
    }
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

  const DesktopOpenLocationService(this.platform);

  @override
  Future<void> openContainingFolder(String path) async {
    final ProcessResult result;
    if (platform == StitchPlatform.windows) {
      result = await Process.run('explorer.exe', ['/select,$path']);
    } else {
      result = await Process.run('xdg-open', [File(path).parent.path]);
    }
    if (result.exitCode != 0) {
      throw PlatformServiceException(
        code: 'open_location_failed',
        message: 'The file manager could not reveal the exported file.',
        cause: result.stderr,
      );
    }
  }
}

String? _mimeTypeFor(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  return null;
}
