import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show Uint64List;
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/platform_storage_helpers.dart'
    show normalizeManagedProjectPath;
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

import 'generated/api.dart' as api;
import 'generated/frb_generated.dart' show RustLib;
import 'generated/operation.dart' as operation;
import 'generated/watch.dart' as watch;

/// Initializes the generated Rust runtime without exposing generated bindings
/// to application bootstrap or feature code.
Future<void> initializeRustBridge() async {
  if (!RustLib.instance.initialized) {
    await RustLib.init();
  }
}

class FrbStitchEngineGateway implements StitchEngineGateway {
  static const _pollInterval = Duration(milliseconds: 100);

  final ProjectStorageService _projectStorage;

  FrbStitchEngineGateway(this._projectStorage);

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  String get availabilityMessage => 'Shared Rust image engine ready.';

  @override
  Future<ProjectSummary> createProject(ProjectCreationRequest request) async {
    try {
      final projectDirectory = await _projectStorage.allocateProjectDirectory();
      final descriptor = await api.createProject(
        projectDir: projectDirectory,
        request: api.CreateProjectRequest(
          sources: [
            for (final source in request.sources)
              api.CreateProjectSource(
                localPath: source.localPath,
                originalReference: source.originalReference,
                capturedAtUtc: source.capturedAtUtc?.toUtc().toIso8601String(),
                sourcePlatform: source.sourcePlatform,
              ),
          ],
          compositionMode: _compositionMode(request.compositionMode),
          copySourcesIntoProject: request.copySourcesIntoProject,
        ),
      );
      final thumbnailPath = descriptor.sources
          .map((source) => source.thumbnailPath)
          .where((path) => path.isNotEmpty)
          .firstOrNull;
      final project = ProjectSummary(
        id: descriptor.projectId,
        displayName: request.displayName,
        projectPath: descriptor.projectPath,
        thumbnailPath: thumbnailPath,
        lastOpenedAtUtc: DateTime.now().toUtc(),
        sourceCount: descriptor.sourceCount.toInt(),
      );
      return project;
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<ProjectDescriptor> addProjectSources(
    String projectId,
    List<ProjectSourceDraft> sources, {
    bool copySourcesIntoProject = true,
  }) async {
    if (sources.isEmpty) {
      throw const StitchEngineException(
        code: 'sources_empty',
        message: 'Choose at least one image.',
        recoverable: true,
      );
    }
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      return _mapDescriptor(
        await api.addProjectSources(
          projectDir: projectDirectory,
          sources: [
            for (final source in sources)
              api.CreateProjectSource(
                localPath: source.localPath,
                originalReference: source.originalReference,
                capturedAtUtc: source.capturedAtUtc?.toUtc().toIso8601String(),
                sourcePlatform: source.sourcePlatform,
              ),
          ],
          copySourcesIntoProject: copySourcesIntoProject,
        ),
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Stream<OperationStatus> analyzeProject(
    String projectId, {
    AnalyzeOptions? options,
  }) {
    return _streamBridgeOperation<OperationStatus>(
      start: () async {
        final projectDirectory = await _resolveProjectPath(projectId);
        return api.analyzeProject(
          projectDir: projectDirectory,
          options: options == null
              ? null
              : api.AlignmentOptionsDto(
                  maxHorizontalShift: options.maxHorizontalShift,
                  minOverlapRatio: options.minOverlapRatio,
                  confidenceThreshold: options.confidenceThreshold,
                  pyramidLevels: options.pyramidLevels,
                  enableFloatingDetection: options.enableFloatingDetection,
                ),
        );
      },
      queuedMessage: 'Analysis queued…',
      wrapStatus: (status) => status,
      onSucceeded: (_, status) async => status,
      wrapFailure: (operationId, code, message, recoverable, details) =>
          OperationStatus(
            operationId: operationId,
            phase: OperationPhase.failed,
            message: message,
            failureCode: code,
            recoverable: recoverable,
            failureDetails: details,
          ),
    );
  }

  @override
  Stream<GroupingOperationUpdate> groupAssets(List<ProjectSourceDraft> assets) {
    return _streamBridgeOperation<GroupingOperationUpdate>(
      start: () => api.groupAssets(
        assets: [
          for (final asset in assets)
            api.GroupingAssetInput(
              sourceId: asset.id,
              localPath: asset.localPath,
              capturedAtUtc: asset.capturedAtUtc?.toUtc().toIso8601String(),
              sourcePlatform: asset.sourcePlatform,
            ),
        ],
      ),
      queuedMessage: 'Screenshot grouping queued…',
      invalidResultCode: 'grouping_result_invalid',
      invalidResultPrefix: 'Screenshot grouping returned an invalid result',
      wrapStatus: (status) => GroupingOperationUpdate(status: status),
      onSucceeded: (operationId, status) async {
        final encoded = await operation.takeOperationResult(
          operationId: operationId,
        );
        if (encoded == null) {
          return GroupingOperationUpdate(
            status: OperationStatus(
              operationId: operationId,
              phase: OperationPhase.failed,
              progress: 1,
              message: 'Screenshot grouping returned no result.',
              failureCode: 'grouping_result_missing',
              recoverable: false,
            ),
          );
        }
        final result = ScreenshotGroupingResult.fromJson(jsonDecode(encoded));
        _validateGroupingResult(result, assets);
        return GroupingOperationUpdate(status: status, result: result);
      },
      wrapFailure: (operationId, code, message, recoverable, details) =>
          GroupingOperationUpdate(
            status: OperationStatus(
              operationId: operationId,
              phase: OperationPhase.failed,
              message: message,
              failureCode: code,
              recoverable: recoverable,
              failureDetails: details,
            ),
          ),
    );
  }

  @override
  Stream<VideoSelectionOperationUpdate> selectVideoKeyframes(
    List<VideoFrameDraft> frames,
  ) {
    final ids = <String>{};
    var previousTimestamp = -1;
    final invalid =
        frames.length < 2 ||
        frames.any((frame) {
          final invalidFrame =
              frame.id.trim().isEmpty ||
              frame.localPath.trim().isEmpty ||
              frame.timestampMs < 0 ||
              frame.timestampMs <= previousTimestamp ||
              !ids.add(frame.id);
          previousTimestamp = frame.timestampMs;
          return invalidFrame;
        });
    if (invalid) {
      return Stream<VideoSelectionOperationUpdate>.value(
        const VideoSelectionOperationUpdate(
          status: OperationStatus(
            phase: OperationPhase.failed,
            message:
                'Recording frames must have unique IDs, valid paths, and increasing timestamps.',
            failureCode: 'invalid_video_frames',
            recoverable: true,
          ),
        ),
      );
    }
    return _streamBridgeOperation<VideoSelectionOperationUpdate>(
      start: () => api.selectVideoKeyframes(
        frames: [
          for (final frame in frames)
            api.VideoFrameInput(
              frameId: frame.id,
              localPath: frame.localPath,
              timestampMs: BigInt.from(frame.timestampMs),
            ),
        ],
      ),
      queuedMessage: 'Recording analysis queued…',
      invalidResultCode: 'video_selection_result_invalid',
      invalidResultPrefix: 'Recording analysis returned an invalid result',
      wrapStatus: (status) => VideoSelectionOperationUpdate(status: status),
      onSucceeded: (operationId, status) async {
        final encoded = await operation.takeOperationResult(
          operationId: operationId,
        );
        if (encoded == null) {
          return VideoSelectionOperationUpdate(
            status: OperationStatus(
              operationId: operationId,
              phase: OperationPhase.failed,
              progress: 1,
              message: 'Recording analysis returned no result.',
              failureCode: 'video_selection_result_missing',
              recoverable: false,
            ),
          );
        }
        final result = VideoKeyframeSelectionResult.fromJson(
          jsonDecode(encoded),
          inputFrameIds: [for (final frame in frames) frame.id],
        );
        return VideoSelectionOperationUpdate(status: status, result: result);
      },
      wrapFailure: (operationId, code, message, recoverable, details) =>
          VideoSelectionOperationUpdate(
            status: OperationStatus(
              operationId: operationId,
              phase: OperationPhase.failed,
              message: message,
              failureCode: code,
              recoverable: recoverable,
              failureDetails: details,
            ),
          ),
    );
  }

  @override
  Future<ProjectDescriptor> loadProject(String projectId) async {
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      return _mapDescriptor(
        await api.loadProject(projectDir: projectDirectory),
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<ProjectDescriptor> recoverProject(String projectId) async {
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      return _mapDescriptor(
        await api.recoverProject(projectDir: projectDirectory),
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<void> deleteProject(String projectId) async {
    try {
      final paths = await _resolveManagedProjectPaths(projectId);
      await api.deleteProject(
        projectDir: paths.projectDirectory,
        managedProjectsRoot: paths.managedProjectsRoot,
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<String> importAnnotationAsset(
    String projectId,
    String sourcePath,
  ) async {
    try {
      final paths = await _resolveManagedProjectPaths(projectId);
      return await api.importAnnotationAsset(
        projectDir: paths.projectDirectory,
        managedProjectsRoot: paths.managedProjectsRoot,
        sourcePath: sourcePath,
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<void> deleteAnnotationAsset(
    String projectId,
    String relativePath,
  ) async {
    try {
      final paths = await _resolveManagedProjectPaths(projectId);
      await api.deleteAnnotationAsset(
        projectDir: paths.projectDirectory,
        managedProjectsRoot: paths.managedProjectsRoot,
        relativePath: relativePath,
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<String> requestPreviewPath(
    String projectId, {
    int maxDimension = 4096,
    bool includeAnnotations = true,
    int? memoryBudgetMiB,
  }) async {
    if (maxDimension <= 0) {
      throw const StitchEngineException(
        code: 'invalid_preview_dimension',
        message: 'Preview dimensions must be greater than zero.',
        recoverable: true,
      );
    }
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      final preview = await api.requestPreview(
        projectDir: projectDirectory,
        maxDimension: maxDimension.clamp(1, 4096).toInt(),
        includeAnnotations: includeAnnotations,
        memoryBudgetMb: memoryBudgetMiB == null
            ? null
            : BigInt.from(memoryBudgetMiB),
      );
      return preview.path;
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<String> requestDiscoveryThumbnail(
    String sourcePath, {
    int maxDimension = discoveryThumbnailMaxDimension,
  }) async {
    if (maxDimension <= 0) {
      throw const StitchEngineException(
        code: 'discovery_thumbnail_invalid_dimension',
        message: 'Thumbnail dimensions must be greater than zero.',
        recoverable: true,
      );
    }
    try {
      return await api.requestDiscoveryThumbnail(
        sourcePath: sourcePath,
        maxDimension: maxDimension,
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<SeamPreviewDescriptor> requestSelectedSeamPreview(
    String projectId,
    String seamId,
  ) async {
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      final preview = await api.requestSelectedSeamPreview(
        projectDir: projectDirectory,
        seamId: seamId,
      );
      return SeamPreviewDescriptor(
        path: preview.path,
        cacheIdentity: preview.cacheIdentity,
        cachePath: preview.cachePath,
        width: preview.width,
        height: preview.height,
        viewport: PreviewViewport(
          x: preview.viewport.x,
          y: preview.viewport.y,
          width: preview.viewport.width,
          height: preview.viewport.height,
        ),
        overlap: PreviewViewport(
          x: preview.overlap.x,
          y: preview.overlap.y,
          width: preview.overlap.width,
          height: preview.overlap.height,
        ),
        seamPath: List<(double, double)>.unmodifiable(preview.seamPath),
        floatingMasks: [
          for (final mask in preview.floatingMasks)
            MaskRegion(
              x: mask.x,
              y: mask.y,
              width: mask.width,
              height: mask.height,
              maskType: _mapMaskType(mask.maskType),
            ),
        ],
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<ProjectDescriptor> updateCrop(String projectId, CropRect? crop) async {
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      return _mapDescriptor(
        await api.updateCrop(
          projectDir: projectDirectory,
          crop: crop == null
              ? null
              : api.BridgeCropRect(
                  x: crop.x,
                  y: crop.y,
                  width: crop.width,
                  height: crop.height,
                ),
        ),
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<ProjectDescriptor> reorderProjectSources(
    String projectId,
    List<String> orderedSourceIds,
  ) async {
    if (orderedSourceIds.isEmpty) {
      throw const StitchEngineException(
        code: 'invalid_source_order',
        message: 'A project source order cannot be empty.',
        recoverable: true,
      );
    }
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      return _mapDescriptor(
        await api.reorderProjectSources(
          projectDir: projectDirectory,
          orderedSourceIds: orderedSourceIds,
        ),
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<ProjectDescriptor> updateSeam(
    String projectId,
    String seamId,
    SeamAdjustment adjustment,
  ) async {
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      return _mapDescriptor(
        await api.updateSeamConfirmed(
          projectDir: projectDirectory,
          seamId: seamId,
          adjustment: api.ConfirmedSeamUpdate(
            offsetX: adjustment.offsetX,
            offsetY: adjustment.offsetY,
            enabled: adjustment.enabled,
            seamPath: adjustment.seamPath,
            floatingMasks: adjustment.floatingMasks == null
                ? null
                : [
                    for (final mask in adjustment.floatingMasks!)
                      api.BridgeMaskRegion(
                        x: mask.x,
                        y: mask.y,
                        width: mask.width,
                        height: mask.height,
                        maskType: _maskType(mask.maskType),
                      ),
                  ],
            manualOverride: adjustment.manualOverride,
          ),
        ),
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<ProjectDescriptor> reanalyzeJoin(
    String projectId,
    String joinId, {
    AnalyzeOptions? options,
  }) async {
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      return _mapDescriptor(
        await api.reanalyzeJoin(
          projectDir: projectDirectory,
          seamId: joinId,
          options: options == null
              ? null
              : api.AlignmentOptionsDto(
                  maxHorizontalShift: options.maxHorizontalShift,
                  minOverlapRatio: options.minOverlapRatio,
                  confidenceThreshold: options.confidenceThreshold,
                  pyramidLevels: options.pyramidLevels,
                  enableFloatingDetection: options.enableFloatingDetection,
                ),
        ),
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<ProjectDescriptor> updateAnnotations(
    String projectId,
    String annotationsJson,
  ) async {
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      return _mapDescriptor(
        await api.updateAnnotations(
          projectDir: projectDirectory,
          annotationsJson: annotationsJson,
        ),
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<ProjectDescriptor> setExportSettings(
    String projectId,
    ExportFormat format,
    ExportOptions options,
  ) async {
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      return _mapDescriptor(
        await api.setExportSettings(
          projectDir: projectDirectory,
          options: api.BridgeExportOptions(
            format: _exportFormat(format),
            quality: options.quality,
            maxDimension: options.maxDimension,
            sliceHeight: options.sliceHeight,
            includeBorders: options.includeBorders,
            flattenAnnotations: options.flattenAnnotations,
            memoryBudgetMb: options.memoryBudgetMiB == null
                ? null
                : BigInt.from(options.memoryBudgetMiB!),
          ),
        ),
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<ProjectDescriptor> setCompositionMode(
    String projectId,
    CompositionMode mode,
  ) async {
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      return _mapDescriptor(
        await api.setCompositionMode(
          projectDir: projectDirectory,
          mode: _compositionMode(mode),
        ),
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<ProjectDescriptor> setFloatingControlMode(
    String projectId,
    FloatingControlMode mode,
  ) async {
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      return _mapDescriptor(
        await api.setFloatingControlMode(
          projectDir: projectDirectory,
          mode: _floatingControlMode(mode),
        ),
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<ProjectDescriptor> resetSeamToAutomatic(
    String projectId,
    String joinId,
  ) async {
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      return _mapDescriptor(
        await api.resetSeamToAutomatic(
          projectDir: projectDirectory,
          seamId: joinId,
        ),
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<ProjectDescriptor> deleteMasksAt(
    String projectId,
    String seamId,
    List<int> maskIndices,
  ) async {
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      return _mapDescriptor(
        await api.deleteMasksAt(
          projectDir: projectDirectory,
          seamId: seamId,
          maskIndices: Uint64List.fromList(
            maskIndices.map((i) => i.toInt()).toList(),
          ),
        ),
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<ProjectDescriptor> clearMasks(String projectId, String seamId) async {
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      return _mapDescriptor(
        await api.clearMasks(projectDir: projectDirectory, seamId: seamId),
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Stream<OperationStatus> exportProject(
    String projectId, {
    required String destination,
    required ExportFormat format,
    ExportOptions? options,
  }) {
    final resolvedOptions = options ?? const ExportOptions();
    return _streamBridgeOperation<OperationStatus>(
      start: () async {
        final projectDirectory = await _resolveProjectPath(projectId);
        return api.exportProject(
          projectDir: projectDirectory,
          destination: destination,
          options: api.BridgeExportOptions(
            format: _exportFormat(format),
            quality: resolvedOptions.quality,
            maxDimension: resolvedOptions.maxDimension,
            sliceHeight: resolvedOptions.sliceHeight,
            includeBorders: resolvedOptions.includeBorders,
            flattenAnnotations: resolvedOptions.flattenAnnotations,
            memoryBudgetMb: resolvedOptions.memoryBudgetMiB == null
                ? null
                : BigInt.from(resolvedOptions.memoryBudgetMiB!),
          ),
        );
      },
      queuedMessage: 'Export queued…',
      wrapStatus: (status) => status,
      onSucceeded: (_, status) async => status,
      wrapFailure: (operationId, code, message, recoverable, details) =>
          OperationStatus(
            operationId: operationId,
            phase: OperationPhase.failed,
            message: message,
            failureCode: code,
            recoverable: recoverable,
            failureDetails: details,
          ),
    );
  }

  @override
  Future<MockupExportReceipt> requestMockupPreview(
    String projectId, {
    required String presetId,
    MockupFitMode fitMode = MockupFitMode.coverTop,
    bool includeAnnotations = true,
    int maxDimension = mockupPreviewMaxDimension,
    int? memoryBudgetMiB,
  }) async {
    if (maxDimension <= 0) {
      throw const StitchEngineException(
        code: 'invalid_preview_dimension',
        message: 'Mockup preview dimensions must be greater than zero.',
        recoverable: true,
      );
    }
    try {
      final projectDirectory = await _resolveProjectPath(projectId);
      final result = await api.requestMockupPreview(
        projectDir: projectDirectory,
        presetId: presetId,
        fitMode: _mockupFitMode(fitMode),
        includeAnnotations: includeAnnotations,
        maxDimension: maxDimension.clamp(1, mockupPreviewMaxDimension).toInt(),
        memoryBudgetMb: memoryBudgetMiB,
      );
      return MockupExportReceipt(
        outputPath: result.outputPath,
        width: result.width,
        height: result.height,
        mockupId: result.mockupId,
      );
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Stream<MockupOperationUpdate> exportProjectMockup(
    String projectId, {
    required String mockupId,
    required String outputPath,
    MockupFitMode fitMode = MockupFitMode.coverTop,
    bool includeAnnotations = true,
    int? memoryBudgetMiB,
  }) {
    return _streamBridgeOperation<MockupOperationUpdate>(
      start: () async {
        final projectDirectory = await _resolveProjectPath(projectId);
        return api.exportProjectMockup(
          projectDir: projectDirectory,
          mockupId: mockupId,
          outputPath: outputPath,
          fitMode: _mockupFitMode(fitMode),
          includeAnnotations: includeAnnotations,
          memoryBudgetMb: memoryBudgetMiB,
        );
      },
      queuedMessage: 'Device mockup export queued…',
      invalidResultCode: 'mockup_export_result_invalid',
      invalidResultPrefix: 'Device mockup export returned an invalid result',
      wrapStatus: (status) => MockupOperationUpdate(status: status),
      onSucceeded: (operationId, status) async {
        final encoded = await operation.takeOperationResult(
          operationId: operationId,
        );
        if (encoded == null) {
          return MockupOperationUpdate(
            status: OperationStatus(
              operationId: operationId,
              phase: OperationPhase.failed,
              progress: 1,
              message: 'Device mockup export returned no receipt.',
              failureCode: 'mockup_export_result_missing',
              recoverable: false,
            ),
          );
        }
        final receipt = MockupExportReceipt.fromJson(jsonDecode(encoded));
        return MockupOperationUpdate(status: status, receipt: receipt);
      },
      wrapFailure: (operationId, code, message, recoverable, details) =>
          MockupOperationUpdate(
            status: OperationStatus(
              operationId: operationId,
              phase: OperationPhase.failed,
              message: message,
              failureCode: code,
              recoverable: recoverable,
              failureDetails: details,
            ),
          ),
    );
  }

  @override
  Future<FolderWatchHandle> startFolderWatch(List<String> paths) async {
    try {
      final result = await watch.startFolderWatch(paths: paths);
      return FolderWatchHandle(result.watchId);
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<List<EngineFolderChange>> pollFolderWatch(String watchId) async {
    try {
      final events = await watch.pollFolderWatch(watchId: watchId);
      return [
        for (final event in events)
          EngineFolderChange(
            paths: event.paths,
            kind: event.kind,
            error: event.error,
            createdAtUtc: event.createdAtUtc,
          ),
      ];
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<void> stopFolderWatch(String watchId) async {
    try {
      await watch.stopFolderWatch(watchId: watchId);
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  @override
  Future<void> cancelOperation(String operationId) async {
    try {
      await operation.cancelOperation(operationId: operationId);
    } on operation.BridgeError catch (error) {
      throw _engineFailure(error);
    }
  }

  Stream<T> _streamBridgeOperation<T>({
    required Future<operation.OperationHandle> Function() start,
    required String queuedMessage,
    required T Function(OperationStatus status) wrapStatus,
    required Future<T> Function(String operationId, OperationStatus status)
    onSucceeded,
    required T Function(
      String? operationId,
      String code,
      String message,
      bool recoverable,
      String? details,
    )
    wrapFailure,
    String invalidResultCode = 'operation_result_invalid',
    String invalidResultPrefix = 'Operation returned an invalid result',
  }) {
    late final StreamController<T> controller;
    String? operationId;
    var cancelled = false;
    var observedTerminal = false;
    Timer? pollTimer;
    Completer<void>? sleepCompleter;
    Future<void>? cleanupFuture;

    void cancelSleep() {
      pollTimer?.cancel();
      pollTimer = null;
      final pending = sleepCompleter;
      sleepCompleter = null;
      if (pending != null && !pending.isCompleted) {
        pending.complete();
      }
    }

    Future<void> runCleanup() {
      final id = operationId;
      if (id == null) return Future<void>.value();
      return cleanupFuture ??= cleanupBridgeOperation(
        operationId: id,
        observedTerminal: observedTerminal,
        cancel: (id) => operation.cancelOperation(operationId: id),
        forget: (id) => operation.forgetOperation(operationId: id),
      );
    }

    Future<void> pump() async {
      try {
        final handle = await start();
        final id = handle.operationId;
        operationId = id;
        if (cancelled) return;
        if (!controller.isClosed) {
          controller.add(
            wrapStatus(
              OperationStatus(
                operationId: id,
                phase: OperationPhase.queued,
                progress: 0,
                message: queuedMessage,
              ),
            ),
          );
        }

        while (!cancelled && !observedTerminal) {
          final events = await operation.pollOperation(operationId: id);
          if (cancelled) return;
          if (events.isEmpty) {
            final delay = Completer<void>();
            sleepCompleter = delay;
            pollTimer = Timer(_pollInterval, () {
              if (identical(sleepCompleter, delay)) {
                sleepCompleter = null;
              }
              pollTimer = null;
              if (!delay.isCompleted) delay.complete();
            });
            await delay.future;
            continue;
          }
          for (final event in events) {
            if (cancelled) return;
            final status = _mapProgress(event);
            if (status.phase == OperationPhase.succeeded) {
              observedTerminal = true;
              final terminal = await onSucceeded(id, status);
              if (!cancelled && !controller.isClosed) {
                controller.add(terminal);
              }
              break;
            }
            if (_isTerminal(status.phase)) {
              observedTerminal = true;
            }
            if (!controller.isClosed) {
              controller.add(wrapStatus(status));
            }
            if (observedTerminal) {
              break;
            }
          }
        }
      } on operation.BridgeError catch (error) {
        if (!cancelled && !controller.isClosed) {
          controller.add(
            wrapFailure(
              operationId,
              error.code,
              error.message,
              error.recoverable,
              error.details,
            ),
          );
        }
      } on StitchEngineException catch (error) {
        if (!cancelled && !controller.isClosed) {
          controller.add(
            wrapFailure(
              operationId,
              error.code,
              error.message,
              error.recoverable,
              error.details,
            ),
          );
        }
      } on FormatException catch (error) {
        if (!cancelled && !controller.isClosed) {
          controller.add(
            wrapFailure(
              operationId,
              invalidResultCode,
              '$invalidResultPrefix: ${error.message}',
              false,
              error.message,
            ),
          );
        }
      } finally {
        cancelSleep();
        await runCleanup();
        if (!controller.isClosed) {
          await controller.close();
        }
      }
    }

    controller = StreamController<T>(
      onListen: () {
        unawaited(pump());
      },
      onCancel: () {
        cancelled = true;
        cancelSleep();
        return runCleanup();
      },
    );
    return controller.stream;
  }

  Future<String> _resolveProjectPath(String projectId) async {
    try {
      return await _projectStorage.projectDirectoryForId(projectId);
    } on PlatformServiceException catch (error) {
      throw StitchEngineException(
        code: error.code,
        message: error.message,
        recoverable: true,
      );
    }
  }

  @visibleForTesting
  Future<String> resolveProjectPathForTesting(String projectId) =>
      _resolveProjectPath(projectId);

  @visibleForTesting
  Future<String> resolveManagedProjectPathForTesting(String projectId) =>
      _resolveManagedProjectPaths(
        projectId,
      ).then((paths) => paths.projectDirectory);

  Future<({String projectDirectory, String managedProjectsRoot})>
  _resolveManagedProjectPaths(String projectId) async {
    final projectDirectory = await _resolveProjectPath(projectId);
    final List<ManagedProjectDirectory> managedDirectories;
    try {
      managedDirectories = await _projectStorage
          .listManagedProjectDirectories();
    } on PlatformServiceException catch (error) {
      throw StitchEngineException(
        code: error.code,
        message: error.message,
        recoverable: true,
      );
    }
    ManagedProjectDirectory? managed;
    for (final directory in managedDirectories) {
      if (directory.projectId == projectId) {
        managed = directory;
        break;
      }
    }
    if (managed == null) {
      throw const StitchEngineException(
        code: 'project_not_found',
        message: 'Managed project directory was not found.',
        recoverable: true,
      );
    }
    if (normalizeManagedProjectPath(projectDirectory) !=
        normalizeManagedProjectPath(managed.path)) {
      throw const StitchEngineException(
        code: 'project_path_escape',
        message: 'The project path is outside authoritative managed storage.',
        recoverable: true,
      );
    }
    return (
      projectDirectory: projectDirectory,
      managedProjectsRoot: Directory(
        normalizeManagedProjectPath(managed.path),
      ).parent.path,
    );
  }
}

/// Polls one Rust operation via a [StreamController] so subscription
/// cancellation immediately aborts the poll timer and triggers cleanup even
/// while sleeping between polls.
@visibleForTesting
Stream<OperationStatus> pollBridgeOperation({
  required String operationId,
  required String queuedMessage,
  required Future<List<OperationStatus>> Function() poll,
  required Future<void> Function(String operationId) cancel,
  required Future<void> Function(String operationId) forget,
  Duration pollInterval = const Duration(milliseconds: 100),
}) {
  late final StreamController<OperationStatus> controller;
  var cancelled = false;
  var observedTerminal = false;
  Timer? pollTimer;
  Completer<void>? sleepCompleter;
  Future<void>? cleanupFuture;

  void cancelSleep() {
    pollTimer?.cancel();
    pollTimer = null;
    final pending = sleepCompleter;
    sleepCompleter = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete();
    }
  }

  Future<void> runCleanup() {
    return cleanupFuture ??= cleanupBridgeOperation(
      operationId: operationId,
      observedTerminal: observedTerminal,
      cancel: cancel,
      forget: forget,
    );
  }

  Future<void> pump() async {
    try {
      while (!cancelled && !observedTerminal) {
        final statuses = await poll();
        if (cancelled) return;
        if (statuses.isEmpty) {
          final delay = Completer<void>();
          sleepCompleter = delay;
          pollTimer = Timer(pollInterval, () {
            if (identical(sleepCompleter, delay)) {
              sleepCompleter = null;
            }
            pollTimer = null;
            if (!delay.isCompleted) delay.complete();
          });
          await delay.future;
          continue;
        }
        for (final status in statuses) {
          if (cancelled) return;
          final isTerminal = _isTerminal(status.phase);
          if (isTerminal) observedTerminal = true;
          if (!controller.isClosed) {
            controller.add(status);
          }
          if (isTerminal) {
            break;
          }
        }
      }
    } catch (error, stackTrace) {
      if (!cancelled && !controller.isClosed) {
        controller.addError(error, stackTrace);
      }
    } finally {
      cancelSleep();
      await runCleanup();
      if (!controller.isClosed) {
        await controller.close();
      }
    }
  }

  controller = StreamController<OperationStatus>(
    onListen: () {
      if (!controller.isClosed) {
        controller.add(
          OperationStatus(
            operationId: operationId,
            phase: OperationPhase.queued,
            progress: 0,
            message: queuedMessage,
          ),
        );
      }
      unawaited(pump());
    },
    onCancel: () {
      cancelled = true;
      cancelSleep();
      return runCleanup();
    },
  );
  return controller.stream;
}

/// Cancels unfinished work before requesting registry cleanup. Rust keeps the
/// entry addressable until the worker exits, even if cleanup is requested.
@visibleForTesting
Future<void> cleanupBridgeOperation({
  required String operationId,
  required bool observedTerminal,
  required Future<void> Function(String operationId) cancel,
  required Future<void> Function(String operationId) forget,
}) async {
  if (!observedTerminal) {
    try {
      await cancel(operationId);
    } on Object {
      // The worker may have completed, the bridge may be shutting down, or
      // another lifecycle path may already have cancelled/forgotten it.
      // Cleanup must remain idempotent.
    }
  }
  try {
    await forget(operationId);
  } on Object {
    // Completion is already delivered. A concurrently removed registry entry
    // or teardown failure is equivalent to successful cleanup.
  }
}

@visibleForTesting
void validateGroupingResultForTesting(
  ScreenshotGroupingResult result,
  List<ProjectSourceDraft> assets,
) => _validateGroupingResult(result, assets);

@visibleForTesting
ProjectDescriptor mapDescriptorForTesting(api.ProjectDescriptor descriptor) =>
    _mapDescriptor(descriptor);

@visibleForTesting
List<Map<String, dynamic>> decodeAnnotationsForTesting(String json) =>
    _decodeAnnotations(json);

@visibleForTesting
OperationStatus mapProgressForTesting(operation.BridgeProgressEvent event) =>
    _mapProgress(event);

OperationStatus _mapProgress(operation.BridgeProgressEvent event) {
  return OperationStatus(
    operationId: event.operationId,
    phase: switch (event.state) {
      operation.BridgeOperationState.pending => OperationPhase.queued,
      operation.BridgeOperationState.inProgress => OperationPhase.running,
      operation.BridgeOperationState.completed => OperationPhase.succeeded,
      operation.BridgeOperationState.failed => OperationPhase.failed,
      operation.BridgeOperationState.cancelled => OperationPhase.cancelled,
    },
    progress: event.progress.clamp(0, 1).toDouble(),
    message: event.message,
    failureCode: event.error?.code,
    recoverable: event.error?.recoverable ?? true,
    failureDetails: event.error?.details,
  );
}

StitchEngineException _engineFailure(operation.BridgeError error) {
  return StitchEngineException(
    code: error.code,
    message: error.message,
    recoverable: error.recoverable,
    details: error.details,
  );
}

bool _isTerminal(OperationPhase phase) {
  return phase == OperationPhase.succeeded ||
      phase == OperationPhase.failed ||
      phase == OperationPhase.cancelled;
}

void _validateGroupingResult(
  ScreenshotGroupingResult result,
  List<ProjectSourceDraft> assets,
) {
  final expected = {for (final asset in assets) asset.id};
  if (expected.length != assets.length) {
    throw const FormatException('grouping input IDs must be unique');
  }

  final returned = <String>{};
  for (final group in result.groups) {
    if (group.sourceIds.length < 2) {
      throw const FormatException(
        'grouped sequences must contain at least two sources',
      );
    }
    for (final sourceId in group.sourceIds) {
      if (!expected.contains(sourceId) || !returned.add(sourceId)) {
        throw const FormatException(
          'grouping result contains an unknown or repeated source ID',
        );
      }
    }
  }
  for (final sourceId in result.ungroupedSourceIds) {
    if (!expected.contains(sourceId) || !returned.add(sourceId)) {
      throw const FormatException(
        'grouping result contains an unknown or repeated source ID',
      );
    }
  }
  if (returned.length != expected.length) {
    throw const FormatException('grouping result omitted one or more sources');
  }

  for (final evidence in [
    ...result.pairEvidence,
    ...result.rejectedAlternatives,
  ]) {
    if (!expected.contains(evidence.aboveSourceId) ||
        !expected.contains(evidence.belowSourceId)) {
      throw const FormatException(
        'grouping evidence refers to an unknown source ID',
      );
    }
  }
}

ProjectDescriptor _mapDescriptor(api.ProjectDescriptor descriptor) {
  return ProjectDescriptor(
    projectId: descriptor.projectId,
    projectPath: descriptor.projectPath,
    sourceCount: descriptor.sourceCount.toInt(),
    stitchCount: descriptor.stitchCount.toInt(),
    annotationCount: descriptor.annotationCount.toInt(),
    documentWidth: descriptor.documentWidth,
    documentHeight: descriptor.documentHeight,
    canvasWidth: descriptor.canvasWidth,
    canvasHeight: descriptor.canvasHeight,
    schemaVersion: descriptor.schemaVersion,
    engineVersion: descriptor.engineVersion,
    compositionMode: _mapCompositionMode(descriptor.compositionMode),
    floatingControlMode: _mapFloatingControlMode(
      descriptor.floatingControlMode,
    ),
    crop: descriptor.crop == null
        ? null
        : CropRect(
            x: descriptor.crop!.x,
            y: descriptor.crop!.y,
            width: descriptor.crop!.width,
            height: descriptor.crop!.height,
          ),
    sources: [
      for (final source in descriptor.sources)
        ProjectSourceDescriptor(
          sourceId: source.sourceId,
          thumbnailPath: source.thumbnailPath,
          width: source.width,
          height: source.height,
          originalReference: source.originalReference,
          sourcePlatform: source.sourcePlatform,
        ),
    ],
    joins: [
      for (final join in descriptor.joins)
        JoinDescriptor(
          joinId: join.joinId,
          aboveSourceId: join.aboveSourceId,
          belowSourceId: join.belowSourceId,
          status: _mapJoinStatus(join.status),
          enabled: join.enabled,
          manualOverride: join.manualOverride,
          confidence: join.confidence,
          offsetX: join.offsetX,
          offsetY: join.offsetY,
          manualOffsetX: join.manualOffsetX,
          manualOffsetY: join.manualOffsetY,
          floatingMasks: [
            for (final mask in join.floatingMasks)
              MaskRegion(
                x: mask.x,
                y: mask.y,
                width: mask.width,
                height: mask.height,
                maskType: _mapMaskType(mask.maskType),
              ),
          ],
          seamOrigin: join.seamOrigin,
        ),
    ],
    annotations: _decodeAnnotations(descriptor.annotationsJson),
    savedExportFormat: _mapExportFormatForDescriptor(
      descriptor.exportSettings?.format,
    ),
    savedExportQuality:
        descriptor.exportSettings?.quality ?? defaultJpegQuality,
    savedIncludeBorders: descriptor.exportSettings?.includeBorders ?? false,
    savedMaxDimension: descriptor.exportSettings?.maxDimension,
    savedSliceHeight: descriptor.exportSettings?.sliceHeight,
    savedFlattenAnnotations:
        descriptor.exportSettings?.flattenAnnotations ?? true,
  );
}

List<Map<String, dynamic>> _decodeAnnotations(String json) {
  final Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException catch (error) {
    throw StitchEngineException(
      code: 'annotations_decode_failed',
      message: 'Project annotations could not be decoded.',
      recoverable: false,
      details: error.message,
    );
  }
  if (decoded is! List) {
    throw const StitchEngineException(
      code: 'annotations_decode_failed',
      message: 'Project annotations payload must be a JSON array.',
      recoverable: false,
    );
  }
  final result = <Map<String, dynamic>>[];
  for (final item in decoded) {
    if (item is! Map) {
      throw const StitchEngineException(
        code: 'annotations_decode_failed',
        message: 'Project annotation entry must be a JSON object.',
        recoverable: false,
      );
    }
    final mapped = <String, dynamic>{};
    for (final MapEntry(:key, :value) in item.entries) {
      if (key is! String) {
        throw const StitchEngineException(
          code: 'annotations_decode_failed',
          message: 'Project annotation keys must be strings.',
          recoverable: false,
        );
      }
      mapped[key] = value;
    }
    result.add(mapped);
  }
  return List<Map<String, dynamic>>.unmodifiable(result);
}

CompositionMode _mapCompositionMode(api.BridgeCompositionMode mode) =>
    switch (mode) {
      api.BridgeCompositionMode.smartVertical => CompositionMode.smartVertical,
      api.BridgeCompositionMode.vertical => CompositionMode.vertical,
      api.BridgeCompositionMode.horizontal => CompositionMode.horizontal,
    };

FloatingControlMode _mapFloatingControlMode(
  api.BridgeFloatingControlMode mode,
) => switch (mode) {
  api.BridgeFloatingControlMode.removeRepeated =>
    FloatingControlMode.removeRepeated,
  api.BridgeFloatingControlMode.keepOneRepresentative =>
    FloatingControlMode.keepOneRepresentative,
  api.BridgeFloatingControlMode.preserveEverything =>
    FloatingControlMode.preserveEverything,
  api.BridgeFloatingControlMode.manual => FloatingControlMode.manual,
};

JoinStatus _mapJoinStatus(api.BridgeJoinStatus status) => switch (status) {
  api.BridgeJoinStatus.accepted => JoinStatus.accepted,
  api.BridgeJoinStatus.reviewRecommended => JoinStatus.reviewRecommended,
  api.BridgeJoinStatus.rejectedInsufficientOverlap =>
    JoinStatus.rejectedInsufficientOverlap,
  api.BridgeJoinStatus.rejectedAmbiguous => JoinStatus.rejectedAmbiguous,
  api.BridgeJoinStatus.rejectedUnrelated => JoinStatus.rejectedUnrelated,
  api.BridgeJoinStatus.rejectedUnsupportedGeometry =>
    JoinStatus.rejectedUnsupportedGeometry,
};

api.BridgeMaskType _maskType(MaskType type) => switch (type) {
  MaskType.floatingControl => api.BridgeMaskType.floatingControl,
  MaskType.ignore => api.BridgeMaskType.ignore,
  MaskType.keep => api.BridgeMaskType.keep,
};

MaskType _mapMaskType(api.BridgeMaskType type) => switch (type) {
  api.BridgeMaskType.floatingControl => MaskType.floatingControl,
  api.BridgeMaskType.ignore => MaskType.ignore,
  api.BridgeMaskType.keep => MaskType.keep,
};

api.BridgeCompositionMode _compositionMode(CompositionMode mode) =>
    switch (mode) {
      CompositionMode.smartVertical => api.BridgeCompositionMode.smartVertical,
      CompositionMode.vertical => api.BridgeCompositionMode.vertical,
      CompositionMode.horizontal => api.BridgeCompositionMode.horizontal,
    };

api.BridgeFloatingControlMode _floatingControlMode(FloatingControlMode mode) =>
    switch (mode) {
      FloatingControlMode.removeRepeated =>
        api.BridgeFloatingControlMode.removeRepeated,
      FloatingControlMode.keepOneRepresentative =>
        api.BridgeFloatingControlMode.keepOneRepresentative,
      FloatingControlMode.preserveEverything =>
        api.BridgeFloatingControlMode.preserveEverything,
      FloatingControlMode.manual => api.BridgeFloatingControlMode.manual,
    };

api.BridgeExportFormat _exportFormat(ExportFormat format) => switch (format) {
  ExportFormat.png => api.BridgeExportFormat.png,
  ExportFormat.jpeg => api.BridgeExportFormat.jpeg,
  ExportFormat.webp => api.BridgeExportFormat.webp,
  ExportFormat.pdf => api.BridgeExportFormat.pdf,
  ExportFormat.slicedPng => api.BridgeExportFormat.slicedPng,
};

api.BridgeMockupFitMode _mockupFitMode(MockupFitMode mode) => switch (mode) {
  MockupFitMode.contain => api.BridgeMockupFitMode.contain,
  MockupFitMode.cover => api.BridgeMockupFitMode.cover,
  MockupFitMode.coverTop => api.BridgeMockupFitMode.coverTop,
};

ExportFormat _mapExportFormatForDescriptor(api.BridgeExportFormat? format) =>
    switch (format) {
      null || api.BridgeExportFormat.png => ExportFormat.png,
      api.BridgeExportFormat.jpeg => ExportFormat.jpeg,
      api.BridgeExportFormat.webp => ExportFormat.webp,
      api.BridgeExportFormat.pdf => ExportFormat.pdf,
      api.BridgeExportFormat.slicedPng => ExportFormat.slicedPng,
    };
