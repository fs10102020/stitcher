import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

import '../../application/operation_consumer.dart';
import '../../application/persistence/app_index_repository.dart';
import '../../application/providers.dart';
import '../../design/tokens.dart';
import '../../design/widgets/app_scaffold.dart';
import '../composer/composer_screen.dart';
import '../shared/desktop_image_drop_region.dart';

final manualImportProvider =
    StateNotifierProvider.autoDispose<
      ManualImportController,
      ManualImportState
    >((ref) {
      final services = ref.watch(platformServicesProvider);
      return ManualImportController(
        services.importService,
        videoImportService: services.videoImportService,
        clipboardImageImportService: services.clipboardImageImportService,
        externalFileImportService: services.externalFileImportService,
        temporaryAssetService: services.temporaryAssetService,
        sharedImageQueueService: services.sharedImageQueueService,
        projectListController: ref.read(projectListProvider.notifier),
        operations: ref.read(processingOperationProvider.notifier),
        enableFloatingDetection: ref.read(floatingUiRemovalEnabledProvider),
        retainOperation: () {
          final link = ref.keepAlive();
          return link.close;
        },
      );
    });

enum VideoImportPhase { idle, staging, selecting, completed }

class ManualImportState {
  final List<PlatformAsset> selectedAssets;
  final String displayName;
  final OperationPhase phase;
  final double? progress;
  final String statusMessage;
  final ImportErrorCode? statusCode;
  final String? errorMessage;
  final String? errorCode;
  final String? infoMessage;
  final String? infoCode;
  final int? infoCount;
  final int? infoFrameCount;
  final VideoImportPhase videoPhase;

  const ManualImportState({
    this.selectedAssets = const [],
    this.displayName = '',
    this.phase = OperationPhase.idle,
    this.progress,
    this.statusMessage = '',
    this.statusCode,
    this.errorMessage,
    this.errorCode,
    this.infoMessage,
    this.infoCode,
    this.infoCount,
    this.infoFrameCount,
    this.videoPhase = VideoImportPhase.idle,
  });

  bool get isBusy =>
      phase == OperationPhase.queued || phase == OperationPhase.running;

  ManualImportState copyWith({
    List<PlatformAsset>? selectedAssets,
    String? displayName,
    OperationPhase? phase,
    double? progress,
    String? statusMessage,
    ImportErrorCode? statusCode,
    String? errorMessage,
    String? errorCode,
    String? infoMessage,
    String? infoCode,
    int? infoCount,
    int? infoFrameCount,
    VideoImportPhase? videoPhase,
    bool clearError = false,
    bool clearInfo = false,
    bool clearStatusCode = false,
  }) {
    return ManualImportState(
      selectedAssets: selectedAssets ?? this.selectedAssets,
      displayName: displayName ?? this.displayName,
      phase: phase ?? this.phase,
      progress: progress ?? this.progress,
      statusMessage: statusMessage ?? this.statusMessage,
      statusCode: clearStatusCode ? null : statusCode ?? this.statusCode,
      errorMessage: clearError ? null : errorMessage ?? this.errorMessage,
      errorCode: clearError ? null : errorCode ?? this.errorCode,
      infoMessage: clearInfo ? null : infoMessage ?? this.infoMessage,
      infoCode: clearInfo ? null : infoCode ?? this.infoCode,
      infoCount: clearInfo ? null : infoCount ?? this.infoCount,
      infoFrameCount: clearInfo ? null : infoFrameCount ?? this.infoFrameCount,
      videoPhase: videoPhase ?? this.videoPhase,
    );
  }
}

class ManualImportController extends StateNotifier<ManualImportState> {
  VideoImportCancellationToken? _videoImportToken;
  OperationConsumer<VideoSelectionOperationUpdate>? _videoConsumer;
  OperationConsumer<OperationStatus>? _analysisConsumer;
  final Set<String> _pendingTemporarySourceVideos = {};

  /// Whether the controller is currently staging recording frames.
  bool get isVideoStaging => state.videoPhase == VideoImportPhase.staging;

  void cancelVideoImport() => _videoImportToken?.cancel();

  final ImportService? _importService;
  final VideoImportService? _videoImportService;
  final ClipboardImageImportService? _clipboardImageImportService;
  final ExternalFileImportService? _externalFileImportService;
  final TemporaryAssetService? _temporaryAssetService;
  final SharedImageQueueService? _sharedImageQueueService;
  final ProjectListController? _projectListController;
  final ProcessingOperationController _operations;
  final VoidCallback Function()? _retainOperation;
  final bool enableFloatingDetection;

  ManualImportController(
    this._importService, {
    VideoImportService? videoImportService,
    ClipboardImageImportService? clipboardImageImportService,
    ExternalFileImportService? externalFileImportService,
    TemporaryAssetService? temporaryAssetService,
    SharedImageQueueService? sharedImageQueueService,
    ProjectListController? projectListController,
    ProcessingOperationController? operations,
    VoidCallback Function()? retainOperation,
    this.enableFloatingDetection = true,
  }) : _videoImportService = videoImportService,
       _clipboardImageImportService = clipboardImageImportService,
       _externalFileImportService = externalFileImportService,
       _temporaryAssetService = temporaryAssetService,
       _sharedImageQueueService = sharedImageQueueService,
       _projectListController = projectListController,
       _operations = operations ?? ProcessingOperationController(),
       _retainOperation = retainOperation,
       super(const ManualImportState());

  @override
  void dispose() {
    _videoImportToken?.cancel();
    unawaited(_videoConsumer?.cancel().catchError((Object _) {}));
    unawaited(_analysisConsumer?.cancel().catchError((Object _) {}));
    final temporaryPaths = [
      for (final asset in state.selectedAssets)
        if (asset.isTemporary) asset.localPath,
      ..._pendingTemporarySourceVideos,
    ];
    _pendingTemporarySourceVideos.clear();
    final temporaryAssetService = _temporaryAssetService;
    if (temporaryPaths.isNotEmpty && temporaryAssetService != null) {
      unawaited(
        temporaryAssetService
            .releaseTemporaryAssets(temporaryPaths)
            .catchError((Object _) => 0),
      );
    }
    super.dispose();
  }

  void _updateOperation(
    OperationStatus status, {
    ImportErrorCode? statusCode,
    bool clearStatusCode = false,
  }) {
    if (!mounted) return;
    _operations.update(status);
    state = state.copyWith(
      phase: status.phase,
      progress: status.progress,
      statusMessage: status.message,
      statusCode: statusCode,
      clearStatusCode: clearStatusCode,
    );
  }

  Future<void> pickFiles() async {
    if (_importService == null) {
      _updateOperation(
        const OperationStatus(
          phase: OperationPhase.failed,
          message: 'Image import is not available on this platform.',
          failureCode: 'import_unavailable',
        ),
        statusCode: ImportErrorCode.importUnavailable,
      );
      state = state.copyWith(
        errorMessage: 'Image import is not available on this platform.',
        errorCode: 'import_unavailable',
      );
      return;
    }
    _updateOperation(
      const OperationStatus(
        phase: OperationPhase.running,
        message: 'Selecting images…',
      ),
      statusCode: ImportErrorCode.selecting,
    );
    state = state.copyWith(clearError: true, clearStatusCode: false);
    try {
      final picked = await _importService.pickImages();
      if (!mounted) {
        await _releaseTemporaryAssets(picked);
        return;
      }
      _addAssets(picked);
      _operations.reset();
      state = state.copyWith(
        phase: OperationPhase.idle,
        progress: null,
        statusMessage: '',
        clearStatusCode: true,
      );
    } on PlatformServiceException catch (error) {
      if (!mounted) return;
      _updateOperation(
        OperationStatus(
          phase: OperationPhase.failed,
          message: 'Image selection failed',
          failureCode: error.code,
        ),
        statusCode: ImportErrorCode.selectionFailed,
      );
      state = state.copyWith(
        errorMessage: error.message,
        errorCode: error.code,
      );
    } catch (_) {
      if (!mounted) return;
      _updateOperation(
        const OperationStatus(
          phase: OperationPhase.failed,
          message: 'Images could not be selected. Try again.',
          failureCode: 'image_selection_failed',
        ),
        statusCode: ImportErrorCode.selectionRetry,
      );
      state = state.copyWith(
        errorMessage: 'Images could not be selected. Try again.',
        errorCode: 'image_selection_failed',
      );
    }
  }

  Future<void> importClipboardImage() async {
    final service = _clipboardImageImportService;
    if (service == null) return;
    _updateOperation(
      const OperationStatus(
        phase: OperationPhase.running,
        message: 'Reading clipboard image…',
      ),
      statusCode: ImportErrorCode.clipboardReading,
    );
    state = state.copyWith(clearError: true);
    try {
      final asset = await service.importImage();
      if (!mounted) {
        if (asset != null) await _releaseTemporaryAssets([asset]);
        return;
      }
      if (asset == null) {
        _updateOperation(
          const OperationStatus(
            phase: OperationPhase.failed,
            message: 'No image found on the clipboard',
            failureCode: 'clipboard_image_missing',
          ),
          statusCode: ImportErrorCode.clipboardMissing,
        );
        state = state.copyWith(
          errorMessage: 'Copy a PNG, JPEG, or WebP image, then try again.',
          errorCode: 'clipboard_image_missing',
        );
        return;
      }
      _addAssets([asset]);
      _operations.reset();
      state = state.copyWith(
        phase: OperationPhase.idle,
        progress: null,
        statusMessage: '',
        clearStatusCode: true,
      );
    } on PlatformServiceException catch (error) {
      if (!mounted) return;
      _updateOperation(
        OperationStatus(
          phase: OperationPhase.failed,
          message: 'Clipboard import failed',
          failureCode: error.code,
        ),
        statusCode: ImportErrorCode.clipboardFailed,
      );
      state = state.copyWith(
        errorMessage: error.message,
        errorCode: error.code,
      );
    }
  }

  Future<void> importExternalPaths(List<String> paths) async {
    final service = _externalFileImportService;
    if (service == null || paths.isEmpty) return;
    try {
      final assets = await service.importPaths(paths);
      if (!mounted) {
        await _releaseTemporaryAssets(assets);
        return;
      }
      if (assets.isEmpty) {
        state = state.copyWith(
          errorMessage: 'Drop PNG, JPEG, or WebP image files to import them.',
          errorCode: 'dropped_images_missing',
        );
        return;
      }
      _addAssets(assets);
    } on PlatformServiceException catch (error) {
      if (!mounted) return;
      state = state.copyWith(
        errorMessage: error.message,
        errorCode: error.code,
      );
    }
  }

  Future<void> importVideo(StitchEngineGateway engine) async {
    final importer = _videoImportService;
    if (importer == null || _operations.isBusy) return;
    await _runVideoImport(
      engine,
      initialStatusMessage: 'Selecting a screen recording…',
      initialStatusCode: ImportErrorCode.selectingVideo,
      acquireBatch: (token, onProgress) =>
          importer.pickVideo(cancellationToken: token, onProgress: onProgress),
    );
  }

  Future<void> importVideoFile(
    StitchEngineGateway engine,
    String localPath, {
    bool isTemporarySource = false,
  }) async {
    if (_operations.isBusy) return;
    if (isTemporarySource) {
      _pendingTemporarySourceVideos.add(localPath);
    }
    try {
      final importer = _videoImportService;
      if (importer == null) {
        state = state.copyWith(
          errorMessage:
              'Recording staging is unavailable on this platform. Install the media tools or select screenshots manually.',
          errorCode: 'video_staging_unavailable',
          statusCode: ImportErrorCode.videoStagingUnavailable,
          clearInfo: true,
          videoPhase: VideoImportPhase.idle,
        );
        return;
      }
      if (importer is! LocalVideoStagingService) {
        state = state.copyWith(
          errorMessage:
              'Direct import of captured recordings is unavailable on this platform. Use "Import screen recording" or choose images manually.',
          errorCode: 'video_direct_staging_unsupported',
          statusCode: ImportErrorCode.videoDirectStagingUnsupported,
          clearInfo: true,
          videoPhase: VideoImportPhase.idle,
        );
        return;
      }
      await _runVideoImport(
        engine,
        initialStatusMessage: 'Extracting recording frames…',
        initialStatusCode: ImportErrorCode.extractingVideoFrames,
        acquireBatch: (token, onProgress) => importer.stageVideoFile(
          localPath,
          cancellationToken: token,
          onProgress: onProgress,
        ),
      );
    } finally {
      if (isTemporarySource &&
          _pendingTemporarySourceVideos.remove(localPath)) {
        final service = _temporaryAssetService;
        if (service != null) {
          try {
            await service.releaseTemporaryAssets([localPath]);
          } catch (_) {
            // The staged keyframes are independent; source video cleanup is
            // best effort.
          }
        }
      }
    }
  }

  Future<void> _runVideoImport(
    StitchEngineGateway engine, {
    required String initialStatusMessage,
    required ImportErrorCode initialStatusCode,
    required Future<VideoImportBatch?> Function(
      VideoImportCancellationToken token,
      void Function(VideoImportProgress progress) onProgress,
    )
    acquireBatch,
  }) async {
    if (_operations.isBusy) return;
    final releaseRetention = _retainOperation?.call();
    _updateOperation(
      OperationStatus(
        phase: OperationPhase.running,
        message: initialStatusMessage,
      ),
      statusCode: initialStatusCode,
    );
    state = state.copyWith(
      clearError: true,
      clearInfo: true,
      videoPhase: VideoImportPhase.staging,
    );
    VideoImportBatch? batch;
    final token = VideoImportCancellationToken();
    _videoImportToken = token;
    try {
      batch = await acquireBatch(token, (progress) {
        _updateOperation(
          OperationStatus(
            phase: OperationPhase.running,
            progress: progress.totalFrames == 0
                ? null
                : (progress.extractedFrames / progress.totalFrames)
                      .clamp(0.0, 1.0)
                      .toDouble(),
            message: 'Extracting recording frames…',
          ),
          statusCode: ImportErrorCode.extractingVideoFrames,
        );
      });
      if (!mounted) {
        if (batch != null) {
          await _releaseTemporaryAssets([
            for (final frame in batch.frames) frame.asset,
          ]);
        }
        return;
      }
      if (token.isCancelled) {
        throw const PlatformServiceException(
          code: 'video_import_cancelled',
          message: 'Video frame extraction was cancelled.',
        );
      }
      if (batch == null) {
        _operations.reset();
        state = state.copyWith(
          phase: OperationPhase.idle,
          progress: null,
          statusMessage: '',
          clearStatusCode: true,
          videoPhase: VideoImportPhase.idle,
        );
        return;
      }
      if (batch.frames.length < 2) {
        throw const PlatformServiceException(
          code: 'video_frames_insufficient',
          message: 'The recording did not contain enough readable frames.',
        );
      }

      _videoImportToken = null;
      state = state.copyWith(videoPhase: VideoImportPhase.selecting);
      VideoKeyframeSelectionResult? selection;
      final consumer = OperationConsumer<VideoSelectionOperationUpdate>(
        stream: engine.selectVideoKeyframes([
          for (final frame in batch.frames)
            VideoFrameDraft(
              id: frame.asset.id,
              localPath: frame.asset.localPath,
              timestampMs: frame.timestampMs,
            ),
        ]),
        cancelOperation: engine.cancelOperation,
        statusOf: (update) => update.status,
        onValue: (update) {
          selection = update.result ?? selection;
        },
        onStatus: _updateOperation,
        incompleteCode: 'video_selection_result_missing',
        incompleteMessage: 'Recording analysis returned no selected frames.',
      );
      _videoConsumer = consumer;
      try {
        await consumer.future;
      } finally {
        if (identical(_videoConsumer, consumer)) _videoConsumer = null;
      }
      if (!mounted) return;
      final selectedResult = selection;
      if (selectedResult == null) {
        throw const StitchEngineException(
          code: 'video_selection_result_missing',
          message: 'Recording analysis returned no selected frames.',
          recoverable: true,
        );
      }

      final usableSegments = selectedResult.segments
          .where((segment) => segment.frameIds.length >= 2)
          .toList(growable: false);
      final selectedIds = usableSegments.isEmpty
          ? selectedResult.selectedFrameIds.toSet()
          : (usableSegments.toList()..sort(
                  (left, right) =>
                      right.frameIds.length.compareTo(left.frameIds.length),
                ))
                .first
                .frameIds
                .toSet();
      if (selectedIds.length < 2) {
        throw const StitchEngineException(
          code: 'video_selection_insufficient',
          message: 'No stitchable scrolling sequence was found.',
          recoverable: true,
        );
      }
      final selectedAssets = [
        for (final frame in batch.frames)
          if (selectedIds.contains(frame.asset.id)) frame.asset,
      ];
      final unselectedPaths = [
        for (final frame in batch.frames)
          if (!selectedIds.contains(frame.asset.id)) frame.asset.localPath,
      ];
      if (unselectedPaths.isNotEmpty && _temporaryAssetService != null) {
        try {
          await _temporaryAssetService.releaseTemporaryAssets(unselectedPaths);
        } catch (_) {
          // Selected project inputs remain valid; stale unselected cache files
          // can be reclaimed by normal cache retention later.
        }
      }
      if (!mounted) return;
      _addAssets(selectedAssets);
      _operations.reset();
      final runCount = usableSegments.length;
      state = state.copyWith(
        displayName: state.displayName.trim().isEmpty
            ? batch.displayName
            : state.displayName,
        phase: OperationPhase.idle,
        progress: null,
        statusMessage: '',
        infoMessage: runCount > 1
            ? 'Detected $runCount scroll runs.'
            : 'Added ${selectedAssets.length} stitchable keyframes.',
        infoCode: runCount > 1
            ? 'video_runs_detected'
            : 'video_keyframes_added',
        infoCount: runCount > 1 ? runCount : selectedAssets.length,
        infoFrameCount: selectedAssets.length,
        clearStatusCode: true,
        videoPhase: VideoImportPhase.completed,
      );
    } catch (error) {
      final framePaths = [
        for (final frame in batch?.frames ?? const <VideoFrameAsset>[])
          frame.asset.localPath,
      ];
      if (framePaths.isNotEmpty && _temporaryAssetService != null) {
        try {
          await _temporaryAssetService.releaseTemporaryAssets(framePaths);
        } catch (_) {
          // Import has already failed; cleanup remains best effort.
        }
      }
      if (!mounted) return;
      final message = switch (error) {
        PlatformServiceException(:final message) => message,
        StitchEngineException(:final message) => message,
        EngineUnavailableException(:final message) => message,
        _ => 'The screen recording could not be imported.',
      };
      final code = switch (error) {
        PlatformServiceException(:final code) => code,
        StitchEngineException(:final code) => code,
        EngineUnavailableException() => 'engine_unavailable',
        _ => 'video_import_failed',
      };
      _updateOperation(
        const OperationStatus(
          phase: OperationPhase.failed,
          message: 'Recording import failed',
          failureCode: 'video_import_failed',
        ),
        statusCode: _importErrorCodeForWire(code),
      );
      state = state.copyWith(
        errorMessage: message,
        errorCode: code,
        clearInfo: true,
        videoPhase: VideoImportPhase.idle,
      );
    } finally {
      _videoImportToken = null;
      _operations.reset();
      releaseRetention?.call();
    }
  }

  void _addAssets(List<PlatformAsset> assets) {
    final combined = <String, PlatformAsset>{
      for (final asset in state.selectedAssets) asset.localPath: asset,
      for (final asset in assets) asset.localPath: asset,
    }.values.toList(growable: false);
    state = state.copyWith(selectedAssets: combined, clearError: true);
  }

  Future<void> _releaseTemporaryAssets(Iterable<PlatformAsset> assets) async {
    final service = _temporaryAssetService;
    if (service == null) return;
    final paths = [
      for (final asset in assets)
        if (asset.isTemporary) asset.localPath,
    ];
    if (paths.isEmpty) return;
    try {
      await service.releaseTemporaryAssets(paths);
    } catch (_) {
      // Temporary-cache cleanup is best effort after the controller closes.
    }
  }

  void setDisplayName(String value) {
    state = state.copyWith(displayName: value, clearError: true);
  }

  void initializeAssets(List<PlatformAsset> assets) {
    if (assets.isEmpty || state.selectedAssets.isNotEmpty) return;
    state = state.copyWith(
      selectedAssets: List.unmodifiable(assets),
      clearError: true,
    );
  }

  void remove(String id) {
    final removed = state.selectedAssets.where((asset) => asset.id == id);
    state = state.copyWith(
      selectedAssets: [
        for (final asset in state.selectedAssets)
          if (asset.id != id) asset,
      ],
      clearError: true,
    );
    final temporaryPaths = [
      for (final asset in removed)
        if (asset.isTemporary) asset.localPath,
    ];
    final temporaryAssetService = _temporaryAssetService;
    if (temporaryPaths.isNotEmpty && temporaryAssetService != null) {
      unawaited(_releaseTemporaryAssets(removed));
    }
  }

  void reorder(int oldIndex, int newIndex) {
    final reordered = [...state.selectedAssets];
    final asset = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, asset);
    state = state.copyWith(
      selectedAssets: List.unmodifiable(reordered),
      clearError: true,
    );
  }

  Future<ProjectSummary?> createProject(
    StitchEngineGateway engine, {
    required bool copySourcesIntoProject,
    String defaultDisplayName = 'Untitled stitch',
  }) async {
    if (state.selectedAssets.isEmpty || _operations.isBusy) return null;
    final releaseRetention = _retainOperation?.call();
    _updateOperation(
      const OperationStatus(
        phase: OperationPhase.running,
        message: 'Creating project…',
      ),
      statusCode: ImportErrorCode.creatingProject,
    );
    state = state.copyWith(clearError: true);
    ProjectSummary? createdProject;
    try {
      final temporaryPaths = [
        for (final asset in state.selectedAssets)
          if (asset.isTemporary) asset.localPath,
      ];
      final trimmedName = state.displayName.trim();
      final project = await engine.createProject(
        ProjectCreationRequest(
          displayName: trimmedName.isEmpty ? defaultDisplayName : trimmedName,
          sources: [
            for (final asset in state.selectedAssets)
              ProjectSourceDraft(
                id: asset.id,
                displayName: asset.displayName,
                localPath: asset.localPath,
                originalReference: asset.originalReference,
                capturedAtUtc: asset.capturedAtUtc,
                width: asset.width,
                height: asset.height,
                mimeType: asset.mimeType,
                sourcePlatform: asset.sourcePlatform.name,
              ),
          ],
          copySourcesIntoProject:
              copySourcesIntoProject || temporaryPaths.isNotEmpty,
        ),
      );
      createdProject = project;
      await _projectListController?.addOrReplace(
        project,
        processingState: ProjectProcessingState.analyzing,
      );

      final consumer = OperationConsumer<OperationStatus>(
        stream: engine.analyzeProject(
          project.id,
          options: AnalyzeOptions(
            enableFloatingDetection: enableFloatingDetection,
          ),
        ),
        cancelOperation: engine.cancelOperation,
        statusOf: (status) => status,
        onValue: (_) {},
        onStatus: (status) {
          _updateOperation(
            status.message.isEmpty
                ? OperationStatus(
                    operationId: status.operationId,
                    phase: status.phase,
                    progress: status.progress,
                    message: 'Analyzing project…',
                    failureCode: status.failureCode,
                    recoverable: status.recoverable,
                    failureDetails: status.failureDetails,
                  )
                : status,
            statusCode: ImportErrorCode.analyzingProject,
          );
        },
        incompleteCode: 'analysis_incomplete',
        incompleteMessage: 'Project analysis ended without a result.',
      );
      _analysisConsumer = consumer;
      try {
        await consumer.future;
      } finally {
        if (identical(_analysisConsumer, consumer)) _analysisConsumer = null;
      }

      // Commit the ready index state before acknowledging a native share. A
      // process death after acknowledgement must never leave a durable Rust
      // project undiscoverable from the app index.
      await _projectListController?.addOrReplace(
        project,
        processingState: ProjectProcessingState.ready,
      );
      // The project and its analysis are now durable. Acknowledge the native
      // share queue before cleanup; failures deliberately leave the queue and
      // files intact so a process restart can offer the share again.
      if (temporaryPaths.isNotEmpty) {
        var acknowledged = true;
        final sharedImageQueueService = _sharedImageQueueService;
        if (sharedImageQueueService != null) {
          try {
            await sharedImageQueueService.acknowledgeSharedImages(
              temporaryPaths,
            );
          } catch (_) {
            acknowledged = false;
          }
        }
        final temporaryAssetService = _temporaryAssetService;
        if (acknowledged && temporaryAssetService != null) {
          try {
            await temporaryAssetService.releaseTemporaryAssets(temporaryPaths);
          } catch (_) {
            // The project owns durable copies now. Cleanup is best effort.
          }
        }
      }
      _updateOperation(
        const OperationStatus(
          phase: OperationPhase.succeeded,
          progress: 1,
          message: 'Analysis complete',
        ),
        statusCode: ImportErrorCode.analysisComplete,
        clearStatusCode: false,
      );
      state = state.copyWith(clearError: true);
      return project;
    } on EngineUnavailableException catch (error) {
      final project = createdProject;
      if (project != null) {
        try {
          await _projectListController?.addOrReplace(
            project,
            processingState: ProjectProcessingState.failed,
          );
        } catch (_) {
          // Preserve the original engine failure in the UI.
        }
      }
      _updateOperation(
        const OperationStatus(
          phase: OperationPhase.failed,
          message: 'Project creation unavailable',
          failureCode: 'engine_unavailable',
        ),
        statusCode: ImportErrorCode.projectUnavailable,
      );
      state = state.copyWith(
        errorMessage: error.message,
        errorCode: 'engine_unavailable',
      );
      return null;
    } catch (error) {
      final project = createdProject;
      if (project != null) {
        try {
          await _projectListController?.addOrReplace(
            project,
            processingState: ProjectProcessingState.failed,
          );
        } catch (_) {
          // The native share remains unacknowledged for a later retry.
        }
      }
      _updateOperation(
        const OperationStatus(
          phase: OperationPhase.failed,
          message: 'Project creation failed',
          failureCode: 'project_creation_failed',
        ),
        statusCode: error is StitchEngineException
            ? _importErrorCodeForWire(error.code) ?? ImportErrorCode.unknown
            : project == null
            ? ImportErrorCode.creationFailed
            : ImportErrorCode.analysisFailed,
      );
      final errorCode = error is StitchEngineException
          ? error.code
          : project == null
          ? 'project_creation_failed'
          : 'analysis_failed';
      state = state.copyWith(
        errorMessage: error is StitchEngineException
            ? error.message
            : project == null
            ? 'The project could not be created. No source files were changed.'
            : 'The project was created, but analysis did not complete. It remains available for recovery.',
        errorCode: errorCode,
      );
      return null;
    } finally {
      releaseRetention?.call();
    }
  }
}

class ManualImportScreen extends ConsumerStatefulWidget {
  final List<PlatformAsset> initialAssets;
  final String? initialVideoPath;
  final bool initialVideoIsTemporary;

  const ManualImportScreen({
    super.key,
    this.initialAssets = const [],
    this.initialVideoPath,
    this.initialVideoIsTemporary = true,
  });

  @override
  ConsumerState<ManualImportScreen> createState() => _ManualImportScreenState();
}

class _ManualImportScreenState extends ConsumerState<ManualImportScreen> {
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _initialized) return;
      _initialized = true;
      final controller = ref.read(manualImportProvider.notifier);
      if (widget.initialAssets.isNotEmpty) {
        controller.initializeAssets(widget.initialAssets);
      }
      if (widget.initialVideoPath case final String videoPath) {
        unawaited(
          controller.importVideoFile(
            ref.read(stitchEngineProvider),
            videoPath,
            isTemporarySource: widget.initialVideoIsTemporary,
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final state = ref.watch(manualImportProvider);
    final operation = ref.watch(processingOperationProvider);
    final controller = ref.read(manualImportProvider.notifier);
    final engine = ref.watch(stitchEngineProvider);
    final services = ref.watch(platformServicesProvider);
    final copySourcesIntoProject = ref.watch(copySourcesIntoProjectProvider);
    final canPaste = services.supports(
      PlatformCapability.canImportClipboardImage,
    );
    final canImportVideo = services.supports(PlatformCapability.canImportVideo);

    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.keyV, control: true):
            _PasteImageIntent(),
      },
      child: Actions(
        actions: {
          _PasteImageIntent: CallbackAction<_PasteImageIntent>(
            onInvoke: (_) {
              final focused = FocusManager.instance.primaryFocus?.context;
              final inTextField =
                  focused?.findAncestorWidgetOfExactType<EditableText>() !=
                  null;
              if (!inTextField && canPaste && !operation.canCancel) {
                unawaited(controller.importClipboardImage());
              }
              return null;
            },
          ),
        },
        child: PopScope(
          canPop: !operation.canCancel,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && operation.canCancel) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(strings.importWaitOrCancel)),
              );
            }
          },
          child: AppScaffold(
            title: strings.importImages,
            body: DesktopImageDropRegion(
              enabled: services.supports(
                PlatformCapability.canImportDroppedFiles,
              ),
              dropTargetService: services.fileDropTargetService,
              onPaths: controller.importExternalPaths,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compact =
                      constraints.maxWidth < StitcherBreakpoints.compact;
                  final statusLabel = _localizedImportMessage(
                    strings,
                    state.statusCode ??
                        _importErrorCodeForWire(operation.failureCode),
                    operation.message,
                  );
                  final headerAndBanners = <Widget>[
                    Semantics(
                      header: true,
                      child: Text(
                        strings.importChooseTitle,
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      strings.importChooseDescription,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 20),
                    if (engine.availability != EngineAvailability.ready) ...[
                      StatusBanner(
                        title: strings.importProjectUnavailableTitle,
                        message: EngineStatusLabel.localized(
                          engine.availability,
                          () => strings.composerEngineReady,
                          () => strings.composerEngineUnavailable,
                        ),
                        icon: Icons.build_circle_outlined,
                        liveRegion: false,
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (state.errorMessage case final String message) ...[
                      StatusBanner(
                        title: strings.importProblemTitle,
                        message: _localizedImportMessage(
                          strings,
                          _importErrorCodeForWire(state.errorCode) ??
                              state.statusCode ??
                              ImportErrorCode.unknown,
                          message,
                        ),
                        icon: Icons.error_outline,
                        isError: true,
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (state.infoMessage case final String message) ...[
                      StatusBanner(
                        title: strings.importVideoReadyTitle,
                        message: _localizedImportInfo(strings, state, message),
                        icon: Icons.video_file_outlined,
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (operation.canCancel) ...[
                      Semantics(
                        container: true,
                        liveRegion: true,
                        value: operation.progress == null
                            ? null
                            : strings.commonPercentSemantics(
                                (operation.progress! * 100).round(),
                              ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            LinearProgressIndicator(value: operation.progress),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(child: Text(statusLabel)),
                                if (operation.operationId != null ||
                                    controller.isVideoStaging)
                                  TextButton.icon(
                                    onPressed: () async {
                                      if (controller.isVideoStaging) {
                                        controller.cancelVideoImport();
                                        return;
                                      }
                                      try {
                                        await ref
                                            .read(
                                              processingOperationProvider
                                                  .notifier,
                                            )
                                            .cancel(engine);
                                      } catch (_) {
                                        if (context.mounted) {
                                          ScaffoldMessenger.of(
                                            context,
                                          ).showSnackBar(
                                            SnackBar(
                                              content: Text(
                                                strings.importCancelFailed,
                                              ),
                                            ),
                                          );
                                        }
                                      }
                                    },
                                    icon: const Icon(Icons.cancel_outlined),
                                    label: Text(strings.importCancel),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                  ];
                  return ConstrainedContent(
                    padding: EdgeInsets.all(compact ? 16 : 24),
                    maxWidth: 900,
                    child: state.selectedAssets.isEmpty
                        ? SingleChildScrollView(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                ...headerAndBanners,
                                _PickImagesCard(
                                  busy: operation.canCancel,
                                  onPressed: operation.canCancel
                                      ? null
                                      : controller.pickFiles,
                                  onPaste: canPaste && !operation.canCancel
                                      ? controller.importClipboardImage
                                      : null,
                                  onVideo:
                                      canImportVideo &&
                                          engine.availability ==
                                              EngineAvailability.ready &&
                                          !operation.canCancel
                                      ? () => controller.importVideo(engine)
                                      : null,
                                ),
                              ],
                            ),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              ...headerAndBanners,
                              TextFormField(
                                enabled: !operation.canCancel,
                                initialValue: state.displayName.isEmpty
                                    ? strings.importUntitledProject
                                    : state.displayName,
                                onChanged: controller.setDisplayName,
                                decoration: InputDecoration(
                                  labelText: strings.importProjectNameLabel,
                                  helperText: strings.importProjectNameHelper,
                                ),
                              ),
                              const SizedBox(height: 16),
                              Expanded(
                                child: ReorderableListView.builder(
                                  buildDefaultDragHandles: true,
                                  itemCount: state.selectedAssets.length,
                                  onReorderItem: controller.reorder,
                                  itemBuilder: (context, index) {
                                    final asset = state.selectedAssets[index];
                                    final itemDuration =
                                        StitcherMotion.duration(
                                          context,
                                          Duration(
                                            milliseconds:
                                                220 + (index.clamp(0, 6) * 35),
                                          ),
                                        );
                                    return TweenAnimationBuilder<double>(
                                      key: ValueKey(asset.id),
                                      tween: Tween<double>(begin: 0, end: 1),
                                      duration: itemDuration,
                                      curve: Curves.easeOutCubic,
                                      builder: (context, value, child) =>
                                          Opacity(
                                            opacity: value,
                                            child: Transform.translate(
                                              offset: Offset(
                                                0,
                                                (1 - value) * 12,
                                              ),
                                              child: child,
                                            ),
                                          ),
                                      child: Card(
                                        margin: const EdgeInsets.only(
                                          bottom: 8,
                                        ),
                                        child: ListTile(
                                          leading: CircleAvatar(
                                            child: Text(
                                              strings.commonNumber(index + 1),
                                            ),
                                          ),
                                          title: Text(
                                            asset.displayName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          subtitle: Text(
                                            _assetSummary(asset, strings),
                                          ),
                                          trailing: IconButton(
                                            tooltip: strings
                                                .importRemoveTooltip(
                                                  asset.displayName,
                                                ),
                                            onPressed: operation.canCancel
                                                ? null
                                                : () => controller.remove(
                                                    asset.id,
                                                  ),
                                            icon: const Icon(Icons.close),
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                              const SizedBox(height: 12),
                              _ImportActions(
                                compact: compact,
                                busy: operation.canCancel,
                                canCreate:
                                    engine.availability ==
                                    EngineAvailability.ready,
                                onAdd: controller.pickFiles,
                                onPaste: canPaste
                                    ? controller.importClipboardImage
                                    : null,
                                onVideo: canImportVideo
                                    ? () => controller.importVideo(engine)
                                    : null,
                                onReview: () async {
                                  await Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => ComposerScreen(
                                        draftSources: state.selectedAssets,
                                      ),
                                    ),
                                  );
                                },
                                onCreate: () async {
                                  final project = await controller
                                      .createProject(
                                        engine,
                                        copySourcesIntoProject:
                                            copySourcesIntoProject,
                                        defaultDisplayName:
                                            strings.importUntitledProject,
                                      );
                                  if (project == null || !context.mounted) {
                                    return;
                                  }
                                  ProjectDescriptor? descriptor;
                                  try {
                                    descriptor = await engine.loadProject(
                                      project.id,
                                    );
                                  } catch (_) {
                                    // The project was analyzed successfully; a
                                    // descriptor refresh is best effort and the
                                    // editor can still open.
                                  }
                                  if (!context.mounted) return;
                                  ref
                                          .read(currentProjectProvider.notifier)
                                          .state =
                                      project;
                                  await Navigator.of(context).pushReplacement(
                                    MaterialPageRoute<void>(
                                      builder: (_) => ComposerScreen(
                                        project: project,
                                        descriptor: descriptor,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ],
                          ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PickImagesCard extends StatelessWidget {
  final bool busy;
  final VoidCallback? onPressed;
  final VoidCallback? onPaste;
  final VoidCallback? onVideo;

  const _PickImagesCard({
    required this.busy,
    required this.onPressed,
    required this.onPaste,
    required this.onVideo,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final hasSecondaryActions = onPaste != null || onVideo != null;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            enabled: onPressed != null,
            label: strings.importSelectImagesLabel,
            excludeSemantics: true,
            child: InkWell(
              onTap: onPressed,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 176),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (busy)
                        const CircularProgressIndicator()
                      else
                        ExcludeSemantics(
                          child: Icon(
                            Icons.add_photo_alternate_outlined,
                            size: 48,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      const SizedBox(height: 12),
                      Text(
                        busy
                            ? strings.importOpeningPicker
                            : strings.importSelectImages,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        strings.importPickerHint,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (hasSecondaryActions) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  if (onPaste != null)
                    OutlinedButton.icon(
                      onPressed: onPaste,
                      icon: const Icon(Icons.content_paste),
                      label: Text(strings.importPasteImage),
                    ),
                  if (onVideo != null)
                    OutlinedButton.icon(
                      onPressed: onVideo,
                      icon: const Icon(Icons.video_file_outlined),
                      label: Text(strings.importScreenRecording),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ImportActions extends StatelessWidget {
  final bool compact;
  final bool busy;
  final bool canCreate;
  final VoidCallback onAdd;
  final VoidCallback? onPaste;
  final VoidCallback? onVideo;
  final VoidCallback onReview;
  final VoidCallback onCreate;

  const _ImportActions({
    required this.compact,
    required this.busy,
    required this.canCreate,
    required this.onAdd,
    required this.onPaste,
    required this.onVideo,
    required this.onReview,
    required this.onCreate,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final buttons = <Widget>[
      OutlinedButton.icon(
        onPressed: busy ? null : onAdd,
        icon: const Icon(Icons.add),
        label: Text(strings.importAddImages),
      ),
      if (onPaste != null)
        OutlinedButton.icon(
          onPressed: busy ? null : onPaste,
          icon: const Icon(Icons.content_paste),
          label: Text(strings.importPasteImage),
        ),
      if (onVideo != null)
        OutlinedButton.icon(
          onPressed: busy ? null : onVideo,
          icon: const Icon(Icons.video_file_outlined),
          label: Text(strings.importScreenRecording),
        ),
      OutlinedButton.icon(
        onPressed: busy ? null : onReview,
        icon: const Icon(Icons.preview_outlined),
        label: Text(strings.importReviewSelection),
      ),
      Tooltip(
        message: canCreate
            ? strings.importCreateProject
            : strings.importRequiresEngine,
        child: FilledButton.icon(
          key: const Key('manual-import-create-project'),
          onPressed: busy || !canCreate ? null : onCreate,
          icon: busy
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.layers_outlined),
          label: Text(strings.importCreateProject),
        ),
      ),
    ];
    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final button in buttons)
            Padding(padding: const EdgeInsets.only(bottom: 8), child: button),
        ],
      );
    }
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 12,
      runSpacing: 8,
      children: buttons,
    );
  }
}

class _PasteImageIntent extends Intent {
  const _PasteImageIntent();
}

String _assetSummary(PlatformAsset asset, AppLocalizations strings) {
  final dimensions = asset.width != null && asset.height != null
      ? strings.composerSourceDimensions(asset.width!, asset.height!)
      : strings.importDimensionsPending;
  if (asset.byteLength == null) return dimensions;
  final mebibytes = asset.byteLength! / (1024 * 1024);
  final formattedSize =
      (NumberFormat.decimalPattern(strings.localeName)
            ..minimumFractionDigits = 1
            ..maximumFractionDigits = 1)
          .format(mebibytes);
  return strings.importAssetMeta(dimensions, formattedSize);
}

String _localizedImportMessage(
  AppLocalizations strings,
  ImportErrorCode? code,
  String fallback,
) {
  return switch (code) {
    null => strings.importWorking,
    ImportErrorCode.importUnavailable => strings.importUnavailableMessage,
    ImportErrorCode.selecting => strings.importSelecting,
    ImportErrorCode.selectionFailed => strings.importSelectionFailed,
    ImportErrorCode.selectionRetry => strings.importSelectionRetry,
    ImportErrorCode.clipboardReading => strings.importClipboardReading,
    ImportErrorCode.clipboardMissing => strings.importClipboardMissing,
    ImportErrorCode.clipboardHint => strings.importClipboardHint,
    ImportErrorCode.clipboardFailed => strings.importClipboardFailed,
    ImportErrorCode.creatingProject => strings.importCreating,
    ImportErrorCode.analyzingProject => strings.importAnalyzing,
    ImportErrorCode.analysisComplete => strings.importAnalysisComplete,
    ImportErrorCode.projectUnavailable => strings.importProjectUnavailableTitle,
    ImportErrorCode.creationFailed => strings.importCreationFailed,
    ImportErrorCode.creationNoFilesChanged =>
      strings.importCreationNoFilesChanged,
    ImportErrorCode.analysisFailed => strings.importAnalysisFailed,
    ImportErrorCode.dropHint => strings.importDropHint,
    ImportErrorCode.selectingVideo => strings.importSelectingVideo,
    ImportErrorCode.extractingVideoFrames =>
      strings.importExtractingVideoFrames,
    ImportErrorCode.videoCancelled => strings.importVideoCancelled,
    ImportErrorCode.videoFramesInsufficient =>
      strings.importVideoFramesInsufficient,
    ImportErrorCode.videoSelectionFailed => strings.importVideoSelectionFailed,
    ImportErrorCode.videoSelectionResultMissing =>
      strings.importVideoSelectionResultMissing,
    ImportErrorCode.videoSelectionInsufficient =>
      strings.importVideoSelectionInsufficient,
    ImportErrorCode.videoImportFailed => strings.importVideoImportFailed,
    ImportErrorCode.videoStagingUnavailable =>
      strings.importVideoStagingUnavailable,
    ImportErrorCode.videoDirectStagingUnsupported =>
      strings.importVideoDirectStagingUnsupported,
    ImportErrorCode.videoBackendUnavailable =>
      strings.importVideoBackendUnavailable,
    ImportErrorCode.videoSourceMissing => strings.importVideoSourceMissing,
    ImportErrorCode.videoRunsDetected ||
    ImportErrorCode.videoKeyframesAdded => fallback,
    ImportErrorCode.unknown => strings.importOperationFailed,
  };
}

ImportErrorCode? _importErrorCodeForWire(String? code) => switch (code) {
  'import_unavailable' => ImportErrorCode.importUnavailable,
  'image_selection_failed' => ImportErrorCode.selectionRetry,
  'clipboard_image_missing' => ImportErrorCode.clipboardMissing,
  'dropped_images_missing' => ImportErrorCode.dropHint,
  'video_import_cancelled' => ImportErrorCode.videoCancelled,
  'operationCancelled' ||
  'operation_cancelled' => ImportErrorCode.videoCancelled,
  'video_frames_insufficient' => ImportErrorCode.videoFramesInsufficient,
  'video_selection_failed' => ImportErrorCode.videoSelectionFailed,
  'video_selection_result_missing' =>
    ImportErrorCode.videoSelectionResultMissing,
  'video_selection_insufficient' => ImportErrorCode.videoSelectionInsufficient,
  'video_import_failed' => ImportErrorCode.videoImportFailed,
  'video_staging_unavailable' => ImportErrorCode.videoStagingUnavailable,
  'video_direct_staging_unsupported' =>
    ImportErrorCode.videoDirectStagingUnsupported,
  'desktop_video_backend_unavailable' =>
    ImportErrorCode.videoBackendUnavailable,
  'video_source_missing' => ImportErrorCode.videoSourceMissing,
  'invalid_video_frames' => ImportErrorCode.videoSelectionFailed,
  'engine_unavailable' => ImportErrorCode.projectUnavailable,
  'project_creation_failed' => ImportErrorCode.creationFailed,
  'analysis_failed' || 'analysis_incomplete' => ImportErrorCode.analysisFailed,
  _ => null,
};

String _localizedImportInfo(
  AppLocalizations strings,
  ManualImportState state,
  String fallback,
) {
  return switch (state.infoCode) {
    'video_runs_detected' => strings.importVideoRunsDetected(
      state.infoCount ?? 0,
      state.infoFrameCount ?? 0,
    ),
    'video_keyframes_added' => strings.importVideoKeyframesAdded(
      state.infoCount ?? 0,
    ),
    _ => fallback,
  };
}
