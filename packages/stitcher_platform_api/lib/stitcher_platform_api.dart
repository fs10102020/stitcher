/// Portable contracts implemented by host-platform adapter packages.
library;

import 'advanced_services.dart';
import 'package:drift/drift.dart' show QueryExecutor;
import 'package:flutter/widgets.dart' show Widget;

export 'advanced_services.dart';
export 'mockup_catalog.dart';

/// Optional lifecycle hook for platform services holding open streams, timers,
/// or HTTP clients that should be released when a [PlatformServiceBundle] is
/// disposed.
abstract interface class DisposablePlatformService {
  Future<void> dispose();
}

enum StitchPlatform { android, ios, windows, linux, unsupported }

enum PlatformCapability {
  canImportPhotos,
  canDiscoverScreenshots,
  canWatchFolders,
  canReceiveSharedImages,
  canShareFiles,
  canOpenContainingFolder,
  canDeleteOriginalAssets,
  canImportClipboardImage,
  canImportDroppedFiles,
  canImportVideo,
  canReferenceExternalSources,
  canExportSlicedImages,
  hasConstrainedMemory,
  requiresExportFinalization,
  canLiveCapture,
  canCaptureWebPages,
  canOcr,
  canCloudSync,
  canInstallPlugins,
  canUseDeviceMockups,
}

class PlatformAsset {
  final String id;
  final String displayName;
  final String localPath;
  final String originalReference;
  final DateTime? capturedAtUtc;
  final int? width;
  final int? height;
  final int? byteLength;
  final String? mimeType;
  final StitchPlatform sourcePlatform;
  final bool isTemporary;

  const PlatformAsset({
    required this.id,
    required this.displayName,
    required this.localPath,
    required this.originalReference,
    required this.sourcePlatform,
    this.capturedAtUtc,
    this.width,
    this.height,
    this.byteLength,
    this.mimeType,
    this.isTemporary = false,
  });
}

/// One timestamped, platform-decoded SDR frame from a screen recording.
/// Only the managed file path crosses into Flutter; decoded pixels remain in
/// the platform decoder and Rust engine.
class VideoFrameAsset {
  final PlatformAsset asset;
  final int timestampMs;

  const VideoFrameAsset({required this.asset, required this.timestampMs});
}

/// A temporary set of normalized recording frames ready for Rust keyframe
/// selection. Adapters must return frames in strictly increasing timestamp
/// order and mark their assets temporary.
class VideoImportBatch {
  final String displayName;
  final String originalReference;
  final int durationMs;
  final List<VideoFrameAsset> frames;

  const VideoImportBatch({
    required this.displayName,
    required this.originalReference,
    required this.durationMs,
    required this.frames,
  });
}

class FolderChange {
  final String path;
  final bool wasRemoved;

  const FolderChange({required this.path, this.wasRemoved = false});
}

class PlatformEvent {
  final String type;
  final Map<String, Object?> payload;

  const PlatformEvent({required this.type, this.payload = const {}});
}

class PlatformServiceException implements Exception {
  final String code;
  final String message;
  final Object? cause;

  const PlatformServiceException({
    required this.code,
    required this.message,
    this.cause,
  });

  @override
  String toString() => 'PlatformServiceException($code): $message';
}

abstract interface class MediaDiscoveryService {
  Future<ScreenshotDiscoveryResult> discoverRecentScreenshots({
    int limit = 20,
    List<String> additionalFolders = const [],
  });
}

/// A discovery batch: the assets that normalized successfully plus the
/// structured per-item failures. Platforms surface partial results instead of
/// failing the whole batch when one screenshot is unreadable.
class ScreenshotDiscoveryResult {
  final List<PlatformAsset> assets;
  final List<DiscoverySkippedItem> skipped;

  const ScreenshotDiscoveryResult({
    required this.assets,
    this.skipped = const [],
  });
}

/// One asset that could not be normalized into the managed workspace.
class DiscoverySkippedItem {
  final String reference;
  final String? displayName;
  final String code;
  final String message;

  const DiscoverySkippedItem({
    required this.reference,
    this.displayName,
    required this.code,
    required this.message,
  });
}

abstract interface class ImportService {
  Future<List<PlatformAsset>> pickImages({bool allowMultiple = true});

  Future<List<PlatformAsset>> receiveSharedImages();
}

/// Cooperative cancellation for a staging operation. Implementations poll the
/// flag between units of work; cancellation is prompt but not preemptive.
class VideoImportCancellationToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;
}

/// Progress of a video staging operation. [extractedFrames] counts frames
/// already written to the staging directory and [stagedBytes] their total
/// size; [totalFrames] is the extraction plan.
class VideoImportProgress {
  final int extractedFrames;
  final int totalFrames;
  final int stagedBytes;

  const VideoImportProgress({
    required this.extractedFrames,
    required this.totalFrames,
    required this.stagedBytes,
  });
}

/// Shared monotonic progress policy for platform-owned video staging.
///
/// Android learns the native extractor's frame count while it runs, whereas
/// desktop computes the target count before launching FFmpeg. Both adapters
/// still need the same bounded, monotonic counters and must never let a
/// progress callback failure interrupt staging or cleanup. Keeping that
/// policy here prevents the two adapters from silently diverging.
class VideoImportProgressReporter {
  final int totalFrameLimit;
  final int byteQuota;
  final void Function(VideoImportProgress progress)? onProgress;
  int? _totalFrames;
  var _extractedFrames = 0;
  var _stagedBytes = 0;

  VideoImportProgressReporter({
    required this.totalFrameLimit,
    required this.byteQuota,
    required this.onProgress,
  }) : assert(totalFrameLimit > 0),
       assert(byteQuota >= 0);

  void report({
    required int extractedFrames,
    required int totalFrames,
    required int stagedBytes,
  }) {
    final callback = onProgress;
    if (callback == null || totalFrames <= 0) return;
    final boundedTotal = totalFrames.clamp(1, totalFrameLimit).toInt();
    _totalFrames ??= boundedTotal;
    final total = _totalFrames!;
    final boundedFrames = extractedFrames.clamp(0, total).toInt();
    final boundedBytes = stagedBytes.clamp(0, byteQuota).toInt();
    _extractedFrames = boundedFrames < _extractedFrames
        ? _extractedFrames
        : boundedFrames;
    _stagedBytes = boundedBytes < _stagedBytes ? _stagedBytes : boundedBytes;
    try {
      callback(
        VideoImportProgress(
          extractedFrames: _extractedFrames,
          totalFrames: total,
          stagedBytes: _stagedBytes,
        ),
      );
    } catch (_) {
      // Progress reporting must not interrupt native cleanup or extraction.
    }
  }
}

/// Default byte cap for staged recording frames (512 MiB).
const int defaultVideoImportByteQuota = 512 * 1024 * 1024;

/// Selects a recording and decodes an adaptively sampled, bounded set of SDR
/// frames into app-managed temporary PNG/JPEG files. Keyframe decisions remain
/// a Rust responsibility. Staging obeys [byteQuota], polls
/// [cancellationToken], and reports [onProgress] whenever a unit of staging
/// completes.
abstract interface class VideoImportService {
  Future<VideoImportBatch?> pickVideo({
    int maximumFrames = 120,
    int byteQuota = defaultVideoImportByteQuota,
    VideoImportCancellationToken? cancellationToken,
    void Function(VideoImportProgress progress)? onProgress,
  });
}

/// Stages an already-recorded local video file into bounded, ordered SDR
/// temporary frames ready for Rust keyframe selection.
abstract interface class LocalVideoStagingService
    implements VideoImportService {
  Future<VideoImportBatch> stageVideoFile(
    String localPath, {
    int maximumFrames = 120,
    int byteQuota = defaultVideoImportByteQuota,
    VideoImportCancellationToken? cancellationToken,
    void Function(VideoImportProgress progress)? onProgress,
  });
}

abstract interface class ExportDestinationService {
  Future<String?> selectExportPath({
    required String suggestedName,
    required String extension,
  });

  /// Finalizes an engine-rendered file when the destination picker returned a
  /// cache path that must be handed off to a platform media store. Desktop
  /// adapters normally do not need this extra handoff.
  Future<String> finalizeEngineOutput(String sourcePath) =>
      Future<String>.error(
        const PlatformServiceException(
          code: 'export_finalization_unsupported',
          message: 'This platform does not provide export finalization.',
        ),
      );
}

/// The durable result of a sliced PNG export.
///
/// [collectionReference] identifies the containing folder/MediaStore
/// collection for display purposes. [sliceReferences] contains every durable
/// slice in render order. Callers must treat this as a multi-file result and
/// must not pass [collectionReference] to a single-file share API.
class SlicedExportReceipt {
  final String collectionReference;
  final List<String> sliceReferences;

  SlicedExportReceipt({
    required this.collectionReference,
    required List<String> sliceReferences,
  }) : assert(collectionReference.isNotEmpty),
       assert(sliceReferences.isNotEmpty),
       sliceReferences = List.unmodifiable(sliceReferences);
}

/// Destination workflow for the directory-shaped sliced PNG format.
///
/// The selected engine output directory must not exist yet: the Rust renderer
/// creates it atomically. Implementations validate the completed directory and
/// return every durable slice. Media-store platforms may publish the files
/// during finalization; desktop platforms normally validate the directory in
/// place.
abstract interface class SlicedExportDestinationService {
  Future<String?> selectSlicedExportDirectory({required String suggestedName});

  Future<SlicedExportReceipt> finalizeSlicedEngineOutput(
    String sourceDirectory,
  );

  /// Releases a failed/cancelled platform-managed staging directory. Desktop
  /// implementations should leave user-selected output locations untouched.
  Future<void> discardSlicedEngineOutput(String sourceDirectory);
}

abstract interface class ShareService {
  Future<void> shareFile(String path, {String? text});
}

abstract interface class FolderWatchService {
  Future<List<String>> chooseFolders();
  Future<void> startWatching(List<String> folders);
  Future<void> stopWatching();
  Stream<FolderChange> get changes;
}

abstract interface class OpenLocationService {
  Future<void> openContainingFolder(String path);
}

abstract interface class DeleteOriginalAssetsService {
  bool canDeleteReference(String originalReference);

  /// Returns whether the user approved the platform deletion request.
  Future<bool> requestDeletion(List<String> originalReferences);
}

abstract interface class TemporaryAssetService {
  Future<int> releaseTemporaryAssets(List<String> localPaths);
}

/// Acknowledges native shared-image queue entries only after the Rust project
/// owns durable copies. This is separate from temporary-file cleanup so
/// cancelling an import cannot destructively consume the native share.
abstract interface class SharedImageQueueService {
  Future<int> acknowledgeSharedImages(List<String> localPaths);
}

/// Stages an image from the system clipboard into an app-managed temporary
/// file. The UI receives only the path; decoded full-resolution pixels remain
/// outside Flutter.
abstract interface class ClipboardImageImportService {
  Future<PlatformAsset?> importImage();
}

/// Validates externally supplied file paths (for example desktop drop events
/// or Windows file-open arguments) before they enter an import flow.
abstract interface class ExternalFileImportService {
  Future<List<PlatformAsset>> importPaths(List<String> paths);
}

/// Hosts the platform drag target without leaking plugin types into features.
abstract interface class FileDropTargetService {
  Widget buildDropTarget({
    required Widget child,
    required void Function(bool active) onDragActiveChanged,
    required void Function(List<String> paths) onPathsDropped,
  });
}

abstract interface class PlatformEventService {
  Stream<PlatformEvent> get events;
}

/// Opens the device-local Drift database used only as the application index.
///
/// Project documents and full-resolution image data must never be written to
/// this store. Platform adapters own the physical database location while the
/// application layer owns its portable schema.
abstract interface class ApplicationIndexStorageService {
  QueryExecutor openApplicationIndex();

  /// Moves the auxiliary SQLite database and any WAL/SHM sidecars out of the
  /// active location so [openApplicationIndex] can create a clean index.
  ///
  /// Implementations must only move the exact application-index files. In
  /// particular, portable project directories must never be deleted or moved
  /// by this recovery operation.
  Future<ApplicationIndexQuarantine> quarantineApplicationIndex();
}

class ApplicationIndexQuarantine {
  final DateTime createdAtUtc;
  final List<String> quarantinedPaths;

  ApplicationIndexQuarantine({
    required this.createdAtUtc,
    required List<String> quarantinedPaths,
  }) : quarantinedPaths = List.unmodifiable(quarantinedPaths);
}

/// Allocates and resolves app-managed portable project directories.
abstract interface class ProjectStorageService {
  Future<String> allocateProjectDirectory();

  Future<String> projectDirectoryForId(String projectId);

  /// Lists immediate app-managed project directories that contain either an
  /// authoritative `project.json` or its `project.json.recovery` copy.
  ///
  /// Full project documents stay opaque to Dart. The returned metadata exists
  /// only to let the application rebuild its disposable recent-project index.
  Future<List<ManagedProjectDirectory>> listManagedProjectDirectories();
}

class ManagedProjectDirectory {
  final String projectId;
  final String path;
  final DateTime lastModifiedAtUtc;
  final bool hasPrimaryDocument;
  final bool hasRecoveryDocument;

  const ManagedProjectDirectory({
    required this.projectId,
    required this.path,
    required this.lastModifiedAtUtc,
    required this.hasPrimaryDocument,
    required this.hasRecoveryDocument,
  }) : assert(hasPrimaryDocument || hasRecoveryDocument);
}

class PlatformServiceBundle {
  final StitchPlatform platform;
  final String platformLabel;
  final Set<PlatformCapability> capabilities;
  final ImportService? importService;
  final ExportDestinationService? exportDestinationService;
  final SlicedExportDestinationService? slicedExportDestinationService;
  final MediaDiscoveryService? mediaDiscoveryService;
  final ShareService? shareService;
  final FolderWatchService? folderWatchService;
  final OpenLocationService? openLocationService;
  final DeleteOriginalAssetsService? deleteOriginalAssetsService;
  final ApplicationIndexStorageService? applicationIndexStorageService;
  final ProjectStorageService? projectStorageService;
  final TemporaryAssetService? temporaryAssetService;
  final SharedImageQueueService? sharedImageQueueService;
  final ClipboardImageImportService? clipboardImageImportService;
  final ExternalFileImportService? externalFileImportService;
  final FileDropTargetService? fileDropTargetService;
  final VideoImportService? videoImportService;
  final PlatformEventService? platformEventService;
  final LiveCaptureService? liveCaptureService;
  final WebPageCaptureService? webPageCaptureService;
  final OcrService? ocrService;
  final ProjectCloudSyncService? cloudSyncService;
  final PluginCatalogService? pluginCatalogService;
  final DeviceMockupCatalogService? deviceMockupCatalogService;
  final Future<void> Function()? _onDispose;

  PlatformServiceBundle({
    required this.platform,
    required this.platformLabel,
    required Set<PlatformCapability> capabilities,
    this.importService,
    this.exportDestinationService,
    this.slicedExportDestinationService,
    this.mediaDiscoveryService,
    this.shareService,
    this.folderWatchService,
    this.openLocationService,
    this.deleteOriginalAssetsService,
    this.applicationIndexStorageService,
    this.projectStorageService,
    this.temporaryAssetService,
    this.sharedImageQueueService,
    this.clipboardImageImportService,
    this.externalFileImportService,
    this.fileDropTargetService,
    this.videoImportService,
    this.platformEventService,
    this.liveCaptureService,
    this.webPageCaptureService,
    this.ocrService,
    this.cloudSyncService,
    this.pluginCatalogService,
    this.deviceMockupCatalogService,
    Future<void> Function()? onDispose,
  }) : _onDispose = onDispose,
       capabilities = Set.unmodifiable(capabilities) {
    assert(
      !this.capabilities.contains(PlatformCapability.canImportPhotos) ||
          importService != null,
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canDiscoverScreenshots) ||
          mediaDiscoveryService != null,
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canWatchFolders) ||
          folderWatchService != null,
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canReceiveSharedImages) ||
          importService != null,
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canShareFiles) ||
          shareService != null,
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canOpenContainingFolder) ||
          openLocationService != null,
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canDeleteOriginalAssets) ||
          deleteOriginalAssetsService != null,
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canImportClipboardImage) ||
          clipboardImageImportService != null,
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canImportDroppedFiles) ||
          (externalFileImportService != null && fileDropTargetService != null),
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canImportVideo) ||
          videoImportService != null,
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canExportSlicedImages) ||
          slicedExportDestinationService != null,
    );
    assert(
      !this.capabilities.contains(
            PlatformCapability.requiresExportFinalization,
          ) ||
          exportDestinationService != null,
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canLiveCapture) ||
          (liveCaptureService != null && liveCaptureService!.isAvailable),
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canCaptureWebPages) ||
          (webPageCaptureService != null && webPageCaptureService!.isAvailable),
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canOcr) ||
          (ocrService != null && ocrService!.isAvailable),
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canCloudSync) ||
          cloudSyncService != null,
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canInstallPlugins) ||
          pluginCatalogService != null,
    );
    assert(
      !this.capabilities.contains(PlatformCapability.canUseDeviceMockups) ||
          deviceMockupCatalogService != null,
    );
  }

  factory PlatformServiceBundle.unsupported([
    String label = 'Unsupported platform',
  ]) {
    return PlatformServiceBundle(
      platform: StitchPlatform.unsupported,
      platformLabel: label,
      capabilities: const {},
    );
  }

  bool supports(PlatformCapability capability) => switch (capability) {
    PlatformCapability.canCloudSync => cloudSyncService?.isConfigured ?? false,
    PlatformCapability.canInstallPlugins =>
      pluginCatalogService?.isConfigured ?? false,
    PlatformCapability.canLiveCapture =>
      capabilities.contains(capability) &&
          (liveCaptureService?.isAvailable ?? false),
    PlatformCapability.canCaptureWebPages =>
      capabilities.contains(capability) &&
          (webPageCaptureService?.isAvailable ?? false),
    PlatformCapability.canOcr =>
      capabilities.contains(capability) && (ocrService?.isAvailable ?? false),
    _ => capabilities.contains(capability),
  };

  /// Releases owned platform resources (HTTP clients, watchers, event streams).
  Future<void> dispose() async {
    final services = <Object?>[
      folderWatchService,
      platformEventService,
      liveCaptureService,
      webPageCaptureService,
      ocrService,
      cloudSyncService,
      pluginCatalogService,
    ];
    for (final service in services) {
      if (service is DisposablePlatformService) {
        try {
          await service.dispose();
        } catch (_) {
          // Disposal is best-effort so remaining resources are still released.
        }
      }
    }
    final onDispose = _onDispose;
    if (onDispose != null) {
      try {
        await onDispose();
      } catch (_) {}
    }
  }
}
