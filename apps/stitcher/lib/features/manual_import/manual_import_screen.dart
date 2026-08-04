import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

import '../../application/providers.dart';
import '../../application/persistence/app_index_repository.dart';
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
        memoryBudgetMiB: ref.read(memoryBudgetMiBProvider),
        enableFloatingDetection: ref.read(floatingUiRemovalEnabledProvider),
        retainOperation: () {
          final link = ref.keepAlive();
          return link.close;
        },
      );
    });

class ManualImportState {
  final List<PlatformAsset> selectedAssets;
  final String displayName;
  final OperationPhase phase;
  final double? progress;
  final String statusMessage;
  final String? errorMessage;
  final String? infoMessage;

  const ManualImportState({
    this.selectedAssets = const [],
    this.displayName = 'Untitled stitch',
    this.phase = OperationPhase.idle,
    this.progress,
    this.statusMessage = '',
    this.errorMessage,
    this.infoMessage,
  });

  bool get isBusy =>
      phase == OperationPhase.queued || phase == OperationPhase.running;

  ManualImportState copyWith({
    List<PlatformAsset>? selectedAssets,
    String? displayName,
    OperationPhase? phase,
    double? progress,
    String? statusMessage,
    String? errorMessage,
    String? infoMessage,
    bool clearError = false,
    bool clearInfo = false,
  }) {
    return ManualImportState(
      selectedAssets: selectedAssets ?? this.selectedAssets,
      displayName: displayName ?? this.displayName,
      phase: phase ?? this.phase,
      progress: progress ?? this.progress,
      statusMessage: statusMessage ?? this.statusMessage,
      errorMessage: clearError ? null : errorMessage ?? this.errorMessage,
      infoMessage: clearInfo ? null : infoMessage ?? this.infoMessage,
    );
  }
}

class ManualImportController extends StateNotifier<ManualImportState> {
  VideoImportCancellationToken? _videoImportToken;

  /// Whether the controller is currently staging recording frames.
  bool get isVideoStaging => _videoImportToken != null;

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
  final int memoryBudgetMiB;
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
    this.memoryBudgetMiB = 256,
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
    final temporaryPaths = [
      for (final asset in state.selectedAssets)
        if (asset.isTemporary) asset.localPath,
    ];
    final temporaryAssetService = _temporaryAssetService;
    if (temporaryPaths.isNotEmpty && temporaryAssetService != null) {
      unawaited(temporaryAssetService.releaseTemporaryAssets(temporaryPaths));
    }
    super.dispose();
  }

  void _updateOperation(OperationStatus status) {
    _operations.update(status);
    state = state.copyWith(
      phase: status.phase,
      progress: status.progress,
      statusMessage: status.message,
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
      );
      state = state.copyWith(
        errorMessage: 'Image import is not available on this platform.',
      );
      return;
    }
    _updateOperation(
      const OperationStatus(
        phase: OperationPhase.running,
        message: 'Selecting images…',
      ),
    );
    state = state.copyWith(clearError: true);
    try {
      final picked = await _importService.pickImages();
      _addAssets(picked);
      _operations.reset();
      state = state.copyWith(
        phase: OperationPhase.idle,
        progress: null,
        statusMessage: '',
      );
    } on PlatformServiceException catch (error) {
      _updateOperation(
        OperationStatus(
          phase: OperationPhase.failed,
          message: 'Image selection failed',
          failureCode: error.code,
        ),
      );
      state = state.copyWith(errorMessage: error.message);
    } catch (_) {
      _updateOperation(
        const OperationStatus(
          phase: OperationPhase.failed,
          message: 'Images could not be selected. Try again.',
          failureCode: 'image_selection_failed',
        ),
      );
      state = state.copyWith(
        errorMessage: 'Images could not be selected. Try again.',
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
    );
    state = state.copyWith(clearError: true);
    try {
      final asset = await service.importImage();
      if (asset == null) {
        _updateOperation(
          const OperationStatus(
            phase: OperationPhase.failed,
            message: 'No image found on the clipboard',
            failureCode: 'clipboard_image_missing',
          ),
        );
        state = state.copyWith(
          errorMessage: 'Copy a PNG or JPEG image, then try again.',
        );
        return;
      }
      _addAssets([asset]);
      _operations.reset();
      state = state.copyWith(
        phase: OperationPhase.idle,
        progress: null,
        statusMessage: '',
      );
    } on PlatformServiceException catch (error) {
      _updateOperation(
        OperationStatus(
          phase: OperationPhase.failed,
          message: 'Clipboard import failed',
          failureCode: error.code,
        ),
      );
      state = state.copyWith(errorMessage: error.message);
    }
  }

  Future<void> importExternalPaths(List<String> paths) async {
    final service = _externalFileImportService;
    if (service == null || paths.isEmpty) return;
    try {
      final assets = await service.importPaths(paths);
      if (assets.isEmpty) {
        state = state.copyWith(
          errorMessage: 'Drop PNG or JPEG image files to import them.',
        );
        return;
      }
      _addAssets(assets);
    } on PlatformServiceException catch (error) {
      state = state.copyWith(errorMessage: error.message);
    }
  }

  Future<void> importVideo(StitchEngineGateway engine) async {
    final importer = _videoImportService;
    if (importer == null || _operations.isBusy) return;
    final releaseRetention = _retainOperation?.call();
    _updateOperation(
      const OperationStatus(
        phase: OperationPhase.running,
        message: 'Selecting a screen recording…',
      ),
    );
    state = state.copyWith(clearError: true, clearInfo: true);
    VideoImportBatch? batch;
    final token = VideoImportCancellationToken();
    _videoImportToken = token;
    try {
      batch = await importer.pickVideo(
        cancellationToken: token,
        onProgress: (progress) {
          _updateOperation(
            OperationStatus(
              phase: OperationPhase.running,
              progress: progress.totalFrames == 0
                  ? null
                  : (progress.extractedFrames / progress.totalFrames).clamp(0.0, 1.0),
              message: 'Extracting recording frames…',
            ),
          );
        },
      );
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
        );
        return;
      }
      if (batch.frames.length < 2) {
        throw const PlatformServiceException(
          code: 'video_frames_insufficient',
          message: 'The recording did not contain enough readable frames.',
        );
      }

      VideoKeyframeSelectionResult? selection;
      await for (final update in engine.selectVideoKeyframes([
        for (final frame in batch.frames)
          VideoFrameDraft(
            id: frame.asset.id,
            localPath: frame.asset.localPath,
            timestampMs: frame.timestampMs,
          ),
      ])) {
        _updateOperation(update.status);
        selection = update.result ?? selection;
        if (update.status.phase == OperationPhase.failed ||
            update.status.phase == OperationPhase.cancelled) {
          throw StitchEngineException(
            code: update.status.failureCode ?? 'video_selection_failed',
            message: update.status.message.isEmpty
                ? 'Recording analysis did not complete.'
                : update.status.message,
            recoverable: true,
          );
        }
      }
      if (selection == null) {
        throw const StitchEngineException(
          code: 'video_selection_result_missing',
          message: 'Recording analysis returned no selected frames.',
          recoverable: true,
        );
      }

      final usableSegments = selection.segments
          .where((segment) => segment.frameIds.length >= 2)
          .toList(growable: false);
      final selectedIds = usableSegments.isEmpty
          ? selection.selectedFrameIds.toSet()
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
      _addAssets(selectedAssets);
      _operations.reset();
      final runCount = usableSegments.length;
      state = state.copyWith(
        displayName: state.displayName == 'Untitled stitch'
            ? batch.displayName
            : state.displayName,
        phase: OperationPhase.idle,
        progress: null,
        statusMessage: '',
        infoMessage: runCount > 1
            ? 'Detected $runCount scroll runs. Added the longest run '
                  '(${selectedAssets.length} keyframes); direction changes '
                  'remain separate so unrelated frames are not stitched.'
            : 'Added ${selectedAssets.length} stitchable keyframes from the recording.',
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
      final message = switch (error) {
        PlatformServiceException(:final message) => message,
        StitchEngineException(:final message) => message,
        _ => 'The screen recording could not be imported.',
      };
      _updateOperation(
        const OperationStatus(
          phase: OperationPhase.failed,
          message: 'Recording import failed',
          failureCode: 'video_import_failed',
        ),
      );
      state = state.copyWith(errorMessage: message, clearInfo: true);
    } finally {
      _videoImportToken = null;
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
      unawaited(temporaryAssetService.releaseTemporaryAssets(temporaryPaths));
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
  }) async {
    if (state.selectedAssets.isEmpty || _operations.isBusy) return null;
    final releaseRetention = _retainOperation?.call();
    _updateOperation(
      const OperationStatus(
        phase: OperationPhase.running,
        message: 'Creating project…',
      ),
    );
    state = state.copyWith(clearError: true);
    ProjectSummary? createdProject;
    try {
      final temporaryPaths = [
        for (final asset in state.selectedAssets)
          if (asset.isTemporary) asset.localPath,
      ];
      final project = await engine.createProject(
        ProjectCreationRequest(
          displayName: state.displayName.trim().isEmpty
              ? 'Untitled stitch'
              : state.displayName.trim(),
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
      var analysisSucceeded = false;
      await for (final status in engine.analyzeProject(
        project.id,
        options: AnalyzeOptions(
          memoryBudgetMiB: memoryBudgetMiB,
          enableFloatingDetection: enableFloatingDetection,
        ),
      )) {
        _updateOperation(
          status.message.isEmpty
              ? OperationStatus(
                  operationId: status.operationId,
                  phase: status.phase,
                  progress: status.progress,
                  message: 'Analyzing project…',
                  failureCode: status.failureCode,
                )
              : status,
        );
        if (status.phase == OperationPhase.succeeded) {
          analysisSucceeded = true;
        }
        if (status.phase == OperationPhase.failed ||
            status.phase == OperationPhase.cancelled) {
          throw StitchEngineException(
            code: status.failureCode ?? 'analysis_failed',
            message: status.message.isEmpty
                ? 'Project analysis did not complete.'
                : status.message,
            recoverable: true,
          );
        }
      }
      if (!analysisSucceeded) {
        throw const StitchEngineException(
          code: 'analysis_incomplete',
          message: 'Project analysis ended without a result.',
          recoverable: true,
        );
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
      );
      state = state.copyWith(errorMessage: error.message);
      return null;
    } catch (_) {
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
      );
      state = state.copyWith(
        errorMessage: project == null
            ? 'The project could not be created. No source files were changed.'
            : 'The project was created, but analysis did not complete. It remains available for recovery.',
      );
      return null;
    } finally {
      releaseRetention?.call();
    }
  }
}

class ManualImportScreen extends ConsumerWidget {
  final List<PlatformAsset> initialAssets;

  const ManualImportScreen({super.key, this.initialAssets = const []});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
    if (initialAssets.isNotEmpty && state.selectedAssets.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          controller.initializeAssets(initialAssets);
        }
      });
    }

    return PopScope(
      canPop: !operation.canCancel,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && operation.canCancel) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(strings.importWaitOrCancel)));
        }
      },
      child: AppScaffold(
        title: strings.importImages,
        body: DesktopImageDropRegion(
          enabled: services.supports(PlatformCapability.canImportDroppedFiles),
          dropTargetService: services.fileDropTargetService,
          onPaths: controller.importExternalPaths,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact =
                  constraints.maxWidth < StitcherBreakpoints.compact;
              return ConstrainedContent(
                padding: EdgeInsets.all(compact ? 16 : 24),
                maxWidth: 900,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      strings.importChooseTitle,
                      style: Theme.of(context).textTheme.headlineSmall,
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
                        message: engine.availabilityMessage,
                        icon: Icons.build_circle_outlined,
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (state.errorMessage case final String message) ...[
                      StatusBanner(
                        title: strings.importProblemTitle,
                        message: _localizedImportMessage(
                          strings,
                          _toImportErrorCode(message),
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
                        message: message,
                        icon: Icons.video_file_outlined,
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (operation.canCancel) ...[
                      LinearProgressIndicator(value: operation.progress),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              liveRegion: true,
                              child: Text(
                                operation.message.isEmpty
                                    ? strings.importWorking
                                    : _localizedImportMessage(
                                        strings,
                                        _toImportErrorCode(operation.message),
                                        operation.message,
                                      ),
                              ),
                            ),
                          ),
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
                                        processingOperationProvider.notifier,
                                      )
                                      .cancel(engine);
                                } catch (_) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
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
                      const SizedBox(height: 16),
                    ],
                    if (state.selectedAssets.isEmpty)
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
                      )
                    else ...[
                      TextFormField(
                        enabled: !operation.canCancel,
                        initialValue: state.displayName == 'Untitled stitch'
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
                            return TweenAnimationBuilder<double>(
                              key: ValueKey(asset.id),
                              tween: Tween<double>(begin: 0, end: 1),
                              duration: Duration(
                                milliseconds: 260 + index * 45,
                              ),
                              curve: Curves.easeOutCubic,
                              builder: (context, value, child) => Opacity(
                                opacity: value,
                                child: Transform.translate(
                                  offset: Offset(0, (1 - value) * 16),
                                  child: child,
                                ),
                              ),
                              child: Card(
                                margin: const EdgeInsets.only(bottom: 8),
                                child: ListTile(
                                  leading: CircleAvatar(
                                    child: Text('${index + 1}'),
                                  ),
                                  title: Text(
                                    asset.displayName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(_assetSummary(asset, strings)),
                                  trailing: IconButton(
                                    tooltip: strings.importRemoveTooltip(
                                      asset.displayName,
                                    ),
                                    onPressed: operation.canCancel
                                        ? null
                                        : () => controller.remove(asset.id),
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
                            engine.availability == EngineAvailability.ready,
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
                          final project = await controller.createProject(
                            engine,
                            copySourcesIntoProject: copySourcesIntoProject,
                          );
                          if (project == null || !context.mounted) return;
                          ProjectDescriptor? descriptor;
                          try {
                            descriptor = await engine.loadProject(project.id);
                          } catch (_) {
                            // The project was analyzed successfully; a descriptor
                            // refresh is best effort and the editor can still open.
                          }
                          if (!context.mounted) return;
                          ref.read(currentProjectProvider.notifier).state =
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
                  ],
                ),
              );
            },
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
    return Semantics(
      button: true,
      label: strings.importSelectImagesLabel,
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 200),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (busy)
                    const CircularProgressIndicator()
                  else
                    Icon(
                      Icons.add_photo_alternate_outlined,
                      size: 52,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  const SizedBox(height: 12),
                  Text(
                    busy
                        ? strings.importOpeningPicker
                        : strings.importSelectImages,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(strings.importPickerHint),
                  if (onPaste != null) ...[
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: onPaste,
                      icon: const Icon(Icons.content_paste),
                      label: Text(strings.importPasteImage),
                    ),
                  ],
                  if (onVideo != null) ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: onVideo,
                      icon: const Icon(Icons.video_file_outlined),
                      label: Text(strings.importScreenRecording),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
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
            : strings.importRequiresRustBridge,
        child: FilledButton.icon(
          key: const Key('manual-import-create-project'),
          onPressed: busy || !canCreate ? null : onCreate,
          icon: busy
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.auto_fix_high),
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

String _assetSummary(PlatformAsset asset, AppLocalizations strings) {
  final dimensions = asset.width != null && asset.height != null
      ? '${asset.width} × ${asset.height}'
      : strings.importDimensionsPending;
  if (asset.byteLength == null) return dimensions;
  final mebibytes = asset.byteLength! / (1024 * 1024);
  return strings.importAssetMeta(dimensions, mebibytes.toStringAsFixed(1));
}

String _localizedImportMessage(
  AppLocalizations strings,
  ImportErrorCode code,
  String fallback,
) {
  return switch (code) {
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
    ImportErrorCode.unknown => fallback,
  };
}

ImportErrorCode _toImportErrorCode(String message) {
  return switch (message) {
    'Image import is not available on this platform.' =>
      ImportErrorCode.importUnavailable,
    'Selecting images…' => ImportErrorCode.selecting,
    'Image selection failed' => ImportErrorCode.selectionFailed,
    'Images could not be selected. Try again.' =>
      ImportErrorCode.selectionRetry,
    'Reading clipboard image…' => ImportErrorCode.clipboardReading,
    'No image found on the clipboard' => ImportErrorCode.clipboardMissing,
    'Copy a PNG or JPEG image, then try again.' =>
      ImportErrorCode.clipboardHint,
    'Clipboard import failed' => ImportErrorCode.clipboardFailed,
    'Creating project…' => ImportErrorCode.creatingProject,
    'Analyzing project…' => ImportErrorCode.analyzingProject,
    'Analysis complete' => ImportErrorCode.analysisComplete,
    'Project creation unavailable' => ImportErrorCode.projectUnavailable,
    'Project creation failed' => ImportErrorCode.creationFailed,
    'The project could not be created. No source files were changed.' =>
      ImportErrorCode.creationNoFilesChanged,
    'Project analysis did not complete.' => ImportErrorCode.analysisFailed,
    'Drop PNG or JPEG image files to import them.' => ImportErrorCode.dropHint,
    _ => ImportErrorCode.unknown,
  };
}
