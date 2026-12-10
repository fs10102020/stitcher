/// Product-facing models that do not depend on Flutter or a host platform.
library;

enum CompositionMode { smartVertical, vertical, horizontal }

enum FloatingControlMode {
  removeRepeated,
  keepOneRepresentative,
  preserveEverything,
  manual,
}

enum JoinStatus {
  accepted,
  reviewRecommended,
  rejectedInsufficientOverlap,
  rejectedAmbiguous,
  rejectedUnrelated,
  rejectedUnsupportedGeometry,
}

enum MaskType { floatingControl, ignore, keep }

class MaskRegion {
  final int x;
  final int y;
  final int width;
  final int height;
  final MaskType maskType;

  const MaskRegion({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.maskType,
  });
}

const defaultJpegQuality = 92;

enum ExportFormat {
  png,
  jpeg,
  webp,
  pdf,
  slicedPng;

  String toJson() => name;

  static ExportFormat fromJson(Object? value) {
    final parsed = tryFromJson(value);
    if (parsed != null) return parsed;
    throw FormatException('Unknown ExportFormat: $value');
  }

  static ExportFormat? tryFromJson(Object? value) {
    if (value is! String) return null;
    for (final format in ExportFormat.values) {
      if (format.name == value) return format;
    }
    return null;
  }
}

enum AppThemePreference {
  system,
  light,
  dark;

  String toJson() => name;

  static AppThemePreference fromJson(Object? value) =>
      tryFromJson(value) ?? AppThemePreference.system;

  static AppThemePreference? tryFromJson(Object? value) {
    if (value is! String) return null;
    for (final preference in AppThemePreference.values) {
      if (preference.name == value) return preference;
    }
    return null;
  }
}

enum MockupFitMode { contain, cover, coverTop }

class MockupExportReceipt {
  final String outputPath;
  final int width;
  final int height;
  final String mockupId;

  const MockupExportReceipt({
    required this.outputPath,
    required this.width,
    required this.height,
    required this.mockupId,
  });

  factory MockupExportReceipt.fromJson(Object? value) {
    final json = _jsonObject(value, 'mockupExportReceipt');
    final width = _jsonInt(json, 'width');
    final height = _jsonInt(json, 'height');
    if (width <= 0 || height <= 0) {
      throw const FormatException(
        'mockupExportReceipt dimensions must be positive',
      );
    }
    return MockupExportReceipt(
      outputPath: _jsonString(json, 'outputPath'),
      width: width,
      height: height,
      mockupId: _jsonString(json, 'mockupId'),
    );
  }
}

/// A named, persisted set of export options applied from the export screen.
class ExportPreset {
  final String id;
  final String name;
  final ExportFormat format;
  final int? quality;
  final int? maxDimension;
  final int? sliceHeight;
  final bool includeBorders;
  final bool flattenAnnotations;

  const ExportPreset({
    required this.id,
    required this.name,
    required this.format,
    this.quality,
    this.maxDimension,
    this.sliceHeight,
    this.includeBorders = false,
    this.flattenAnnotations = true,
  });
}

enum AnnotationTool {
  none,
  text,
  line,
  arrow,
  rectangle,
  ellipse,
  freehand,
  highlight,
  blur,
  pixelate,
  solidRedaction,
  imageOverlay,
  watermark,
  generativeRemoval,
}

enum EngineAvailability { unavailable, ready }

enum ImportErrorCode {
  importUnavailable,
  selecting,
  selectionFailed,
  selectionRetry,
  clipboardReading,
  clipboardMissing,
  clipboardHint,
  clipboardFailed,
  creatingProject,
  analyzingProject,
  analysisComplete,
  projectUnavailable,
  creationFailed,
  creationNoFilesChanged,
  analysisFailed,
  dropHint,
  selectingVideo,
  extractingVideoFrames,
  videoCancelled,
  videoFramesInsufficient,
  videoSelectionFailed,
  videoSelectionResultMissing,
  videoSelectionInsufficient,
  videoImportFailed,
  videoStagingUnavailable,
  videoDirectStagingUnsupported,
  videoBackendUnavailable,
  videoSourceMissing,
  videoRunsDetected,
  videoKeyframesAdded,
  unknown,
}

enum WatchedFolderErrorCode {
  restoreFailed,
  folderSelectionFailed,
  listUpdateFailed,
  listRollbackFailed,
  saveFailed,
  watchUnavailable,
  unknown,
}

enum OperationPhase { idle, queued, running, succeeded, failed, cancelled }

enum GroupingPairDecision {
  selected,
  rejectedDimensions,
  rejectedDecode,
  rejectedVisualPrefilter,
  rejectedAlignment,
  rejectedDirection,
  rejectedLowConfidence,
  rejectedAmbiguous,
  rejectedCompetingAlternative,
  rejectedCycle,
}

enum VideoScrollDirection { unknown, forward, reverse }

enum VideoBoundaryKind { pause, directionChange, discontinuity }

enum VideoPairDecisionKind {
  removedNearDuplicate,
  deferredStationary,
  acceptedMotion,
  markedDirectionChange,
  splitDiscontinuity,
  deferredExcessiveOverlap,
  selectedHealthyOverlap,
  selectedTerminal,
  selectedFallback,
}

/// Optional controls for the Rust alignment pass. Values are document
/// metadata, not image buffers, and are safe to send across the bridge.
class AnalyzeOptions {
  final int? maxHorizontalShift;
  final double? minOverlapRatio;
  final double? confidenceThreshold;
  final int? pyramidLevels;
  final bool? enableFloatingDetection;

  const AnalyzeOptions({
    this.maxHorizontalShift,
    this.minOverlapRatio,
    this.confidenceThreshold,
    this.pyramidLevels,
    this.enableFloatingDetection,
  });
}

class ExportOptions {
  final int? quality;
  final bool includeBorders;
  final bool flattenAnnotations;
  final int? memoryBudgetMiB;
  final int? maxDimension;
  final int? sliceHeight;

  const ExportOptions({
    this.quality,
    this.includeBorders = false,
    this.flattenAnnotations = true,
    this.memoryBudgetMiB,
    this.maxDimension,
    this.sliceHeight,
  });
}

class PreviewViewport {
  final int x;
  final int y;
  final int width;
  final int height;

  const PreviewViewport({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });
}

/// Bounded, selected-pair seam preview produced by the Rust engine.
///
/// [viewport], [overlap], [seamPath], and [floatingMasks] all use the above
/// source's local coordinate system. [cachePath] is revisioned so Flutter
/// never reuses pixels from an earlier seam edit.
class SeamPreviewDescriptor {
  final String path;
  final String cacheIdentity;
  final String cachePath;
  final int width;
  final int height;
  final PreviewViewport viewport;
  final PreviewViewport overlap;
  final List<(double, double)> seamPath;
  final List<MaskRegion> floatingMasks;

  const SeamPreviewDescriptor({
    required this.path,
    required this.cacheIdentity,
    required this.cachePath,
    required this.width,
    required this.height,
    required this.viewport,
    required this.overlap,
    required this.seamPath,
    required this.floatingMasks,
  });
}

class CropRect {
  final int x;
  final int y;
  final int width;
  final int height;

  const CropRect({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });
}

class SeamAdjustment {
  final int offsetX;
  final int offsetY;
  final bool enabled;
  final List<(double, double)>? seamPath;
  final List<MaskRegion>? floatingMasks;
  final bool manualOverride;

  const SeamAdjustment({
    required this.offsetX,
    required this.offsetY,
    required this.enabled,
    this.seamPath,
    this.floatingMasks,
    this.manualOverride = false,
  });
}

class ProjectDescriptor {
  final String projectId;
  final String projectPath;
  final int sourceCount;
  final int stitchCount;
  final int annotationCount;

  /// The full uncropped document canvas dimensions.
  final int documentWidth;
  final int documentHeight;

  /// The visible viewport after applying `crop` (equal to the document
  /// dimensions when there is no crop).
  final int canvasWidth;
  final int canvasHeight;
  final String schemaVersion;
  final String engineVersion;
  final CompositionMode compositionMode;
  final FloatingControlMode floatingControlMode;
  final CropRect? crop;
  final List<ProjectSourceDescriptor> sources;
  final List<JoinDescriptor> joins;
  final List<Map<String, dynamic>>? annotations;
  final ExportFormat savedExportFormat;
  final int savedExportQuality;
  final bool savedIncludeBorders;
  final int? savedMaxDimension;
  final int? savedSliceHeight;
  final bool savedFlattenAnnotations;

  const ProjectDescriptor({
    required this.projectId,
    required this.projectPath,
    required this.sourceCount,
    required this.stitchCount,
    required this.annotationCount,
    required this.documentWidth,
    required this.documentHeight,
    required this.canvasWidth,
    required this.canvasHeight,
    required this.schemaVersion,
    required this.engineVersion,
    required this.compositionMode,
    required this.floatingControlMode,
    this.crop,
    this.sources = const [],
    required this.joins,
    this.annotations,
    this.savedExportFormat = ExportFormat.png,
    this.savedExportQuality = defaultJpegQuality,
    this.savedIncludeBorders = false,
    this.savedMaxDimension,
    this.savedSliceHeight,
    this.savedFlattenAnnotations = true,
  });

  ProjectDescriptor copyWith({
    String? projectId,
    String? projectPath,
    int? sourceCount,
    int? stitchCount,
    int? annotationCount,
    int? documentWidth,
    int? documentHeight,
    int? canvasWidth,
    int? canvasHeight,
    String? schemaVersion,
    String? engineVersion,
    CompositionMode? compositionMode,
    FloatingControlMode? floatingControlMode,
    CropRect? crop,
    bool clearCrop = false,
    List<ProjectSourceDescriptor>? sources,
    List<JoinDescriptor>? joins,
    List<Map<String, dynamic>>? annotations,
    bool clearAnnotations = false,
    ExportFormat? savedExportFormat,
    int? savedExportQuality,
    bool? savedIncludeBorders,
    int? savedMaxDimension,
    bool clearSavedMaxDimension = false,
    int? savedSliceHeight,
    bool clearSavedSliceHeight = false,
    bool? savedFlattenAnnotations,
  }) {
    return ProjectDescriptor(
      projectId: projectId ?? this.projectId,
      projectPath: projectPath ?? this.projectPath,
      sourceCount: sourceCount ?? this.sourceCount,
      stitchCount: stitchCount ?? this.stitchCount,
      annotationCount: annotationCount ?? this.annotationCount,
      documentWidth: documentWidth ?? this.documentWidth,
      documentHeight: documentHeight ?? this.documentHeight,
      canvasWidth: canvasWidth ?? this.canvasWidth,
      canvasHeight: canvasHeight ?? this.canvasHeight,
      schemaVersion: schemaVersion ?? this.schemaVersion,
      engineVersion: engineVersion ?? this.engineVersion,
      compositionMode: compositionMode ?? this.compositionMode,
      floatingControlMode: floatingControlMode ?? this.floatingControlMode,
      crop: clearCrop ? null : crop ?? this.crop,
      sources: sources ?? this.sources,
      joins: joins ?? this.joins,
      annotations: clearAnnotations ? null : annotations ?? this.annotations,
      savedExportFormat: savedExportFormat ?? this.savedExportFormat,
      savedExportQuality: savedExportQuality ?? this.savedExportQuality,
      savedIncludeBorders: savedIncludeBorders ?? this.savedIncludeBorders,
      savedMaxDimension: clearSavedMaxDimension
          ? null
          : savedMaxDimension ?? this.savedMaxDimension,
      savedSliceHeight: clearSavedSliceHeight
          ? null
          : savedSliceHeight ?? this.savedSliceHeight,
      savedFlattenAnnotations:
          savedFlattenAnnotations ?? this.savedFlattenAnnotations,
    );
  }
}

/// Bounded metadata used to present the Rust-owned ordered source list.
class ProjectSourceDescriptor {
  final String sourceId;
  final String thumbnailPath;
  final int width;
  final int height;
  final String? originalReference;
  final String sourcePlatform;

  const ProjectSourceDescriptor({
    required this.sourceId,
    required this.thumbnailPath,
    required this.width,
    required this.height,
    this.originalReference,
    required this.sourcePlatform,
  });
}

class JoinDescriptor {
  final String joinId;
  final String aboveSourceId;
  final String belowSourceId;
  final JoinStatus status;
  final bool enabled;
  final bool manualOverride;
  final double confidence;
  final int offsetX;
  final int offsetY;
  final int manualOffsetX;
  final int manualOffsetY;
  final List<MaskRegion> floatingMasks;
  final String seamOrigin;

  const JoinDescriptor({
    required this.joinId,
    required this.aboveSourceId,
    required this.belowSourceId,
    required this.status,
    required this.enabled,
    this.manualOverride = false,
    required this.confidence,
    required this.offsetX,
    required this.offsetY,
    required this.manualOffsetX,
    required this.manualOffsetY,
    required this.floatingMasks,
    this.seamOrigin = 'auto',
  });

  bool get isRejected =>
      status != JoinStatus.accepted && status != JoinStatus.reviewRecommended;

  JoinDescriptor copyWith({
    String? joinId,
    String? aboveSourceId,
    String? belowSourceId,
    JoinStatus? status,
    bool? enabled,
    bool? manualOverride,
    double? confidence,
    int? offsetX,
    int? offsetY,
    int? manualOffsetX,
    int? manualOffsetY,
    List<MaskRegion>? floatingMasks,
    String? seamOrigin,
  }) {
    return JoinDescriptor(
      joinId: joinId ?? this.joinId,
      aboveSourceId: aboveSourceId ?? this.aboveSourceId,
      belowSourceId: belowSourceId ?? this.belowSourceId,
      status: status ?? this.status,
      enabled: enabled ?? this.enabled,
      manualOverride: manualOverride ?? this.manualOverride,
      confidence: confidence ?? this.confidence,
      offsetX: offsetX ?? this.offsetX,
      offsetY: offsetY ?? this.offsetY,
      manualOffsetX: manualOffsetX ?? this.manualOffsetX,
      manualOffsetY: manualOffsetY ?? this.manualOffsetY,
      floatingMasks: floatingMasks ?? this.floatingMasks,
      seamOrigin: seamOrigin ?? this.seamOrigin,
    );
  }
}

class FolderWatchHandle {
  final String watchId;

  const FolderWatchHandle(this.watchId);
}

class EngineFolderChange {
  final List<String> paths;
  final String kind;
  final String? error;
  final DateTime createdAtUtc;

  const EngineFolderChange({
    required this.paths,
    required this.kind,
    required this.createdAtUtc,
    this.error,
  });
}

class ProjectSourceDraft {
  final String id;
  final String displayName;
  final String localPath;
  final String? originalReference;
  final DateTime? capturedAtUtc;
  final int? width;
  final int? height;
  final String? mimeType;
  final String sourcePlatform;

  const ProjectSourceDraft({
    required this.id,
    required this.displayName,
    required this.localPath,
    required this.sourcePlatform,
    this.originalReference,
    this.capturedAtUtc,
    this.width,
    this.height,
    this.mimeType,
  });
}

/// Path-only input to Rust video keyframe selection.
class VideoFrameDraft {
  final String id;
  final String localPath;
  final int timestampMs;

  const VideoFrameDraft({
    required this.id,
    required this.localPath,
    required this.timestampMs,
  });
}

class VideoSelectionSegment {
  final VideoScrollDirection direction;
  final List<String> frameIds;
  final int startTimestampMs;
  final int endTimestampMs;

  const VideoSelectionSegment({
    required this.direction,
    required this.frameIds,
    required this.startTimestampMs,
    required this.endTimestampMs,
  });
}

class VideoSelectionBoundary {
  final VideoBoundaryKind kind;
  final String fromFrameId;
  final String toFrameId;
  final int timestampMs;
  final int? durationMs;
  final VideoScrollDirection fromDirection;
  final VideoScrollDirection toDirection;

  const VideoSelectionBoundary({
    required this.kind,
    required this.fromFrameId,
    required this.toFrameId,
    required this.timestampMs,
    required this.fromDirection,
    required this.toDirection,
    this.durationMs,
  });
}

/// Explainable, compact evidence for one Rust video-frame comparison.
class VideoPairEvidence {
  final String fromFrameId;
  final String toFrameId;
  final int fromTimestampMs;
  final int toTimestampMs;
  final double? sampledDifference;
  final int? offsetY;
  final double? overlapRatio;
  final VideoScrollDirection direction;
  final VideoPairDecisionKind decision;

  const VideoPairEvidence({
    required this.fromFrameId,
    required this.toFrameId,
    required this.fromTimestampMs,
    required this.toTimestampMs,
    required this.direction,
    required this.decision,
    this.sampledDifference,
    this.offsetY,
    this.overlapRatio,
  });
}

class VideoKeyframeSelectionResult {
  final int inputFrameCount;
  final int removedDuplicateCount;
  final List<String> selectedFrameIds;
  final List<VideoSelectionSegment> segments;
  final List<VideoSelectionBoundary> boundaries;
  final List<VideoPairEvidence> pairEvidence;

  const VideoKeyframeSelectionResult({
    required this.inputFrameCount,
    required this.removedDuplicateCount,
    required this.selectedFrameIds,
    required this.segments,
    required this.boundaries,
    required this.pairEvidence,
  });

  factory VideoKeyframeSelectionResult.fromJson(
    Object? value, {
    required List<String> inputFrameIds,
  }) {
    final json = _jsonObject(value, 'videoSelectionResult');
    final inputFrameCount = _jsonInt(json, 'inputFrameCount');
    if (inputFrameCount != inputFrameIds.length) {
      throw const FormatException('video input frame count does not match');
    }
    String frameIdAt(Object? value, String field) {
      if (value is! int || value < 0 || value >= inputFrameIds.length) {
        throw FormatException('$field contains an invalid frame index');
      }
      return inputFrameIds[value];
    }

    final selection = _jsonObject(json['selection'], 'selection');
    final selectedFrameIds = _jsonStringList(json, 'selectedFrameIds');
    final selectedIndices = _jsonList(selection, 'selectedFrameIndices');
    final expectedSelectedIds = [
      for (final index in selectedIndices)
        frameIdAt(index, 'selectedFrameIndices'),
    ];
    if (!_sameStrings(selectedFrameIds, expectedSelectedIds)) {
      throw const FormatException('selected video frame IDs do not match');
    }

    return VideoKeyframeSelectionResult(
      inputFrameCount: inputFrameCount,
      removedDuplicateCount: _jsonInt(json, 'removedDuplicateCount'),
      selectedFrameIds: List.unmodifiable(selectedFrameIds),
      segments: List.unmodifiable(
        _jsonList(selection, 'segments').map((value) {
          final segment = _jsonObject(value, 'videoSegment');
          return VideoSelectionSegment(
            direction: _jsonEnum(
              VideoScrollDirection.values,
              segment,
              'direction',
            ),
            frameIds: List.unmodifiable([
              for (final index in _jsonList(segment, 'keyframeIndices'))
                frameIdAt(index, 'keyframeIndices'),
            ]),
            startTimestampMs: _jsonInt(segment, 'startTimestampMs'),
            endTimestampMs: _jsonInt(segment, 'endTimestampMs'),
          );
        }),
      ),
      boundaries: List.unmodifiable(
        _jsonList(selection, 'boundaries').map((value) {
          final boundary = _jsonObject(value, 'videoBoundary');
          return VideoSelectionBoundary(
            kind: _jsonEnum(VideoBoundaryKind.values, boundary, 'kind'),
            fromFrameId: frameIdAt(
              boundary['fromFrameIndex'],
              'fromFrameIndex',
            ),
            toFrameId: frameIdAt(boundary['toFrameIndex'], 'toFrameIndex'),
            timestampMs: _jsonInt(boundary, 'timestampMs'),
            durationMs: _jsonOptionalInt(boundary, 'durationMs'),
            fromDirection: _jsonEnum(
              VideoScrollDirection.values,
              boundary,
              'fromDirection',
            ),
            toDirection: _jsonEnum(
              VideoScrollDirection.values,
              boundary,
              'toDirection',
            ),
          );
        }),
      ),
      pairEvidence: List.unmodifiable(
        _jsonList(selection, 'pairDecisions').map((value) {
          final evidence = _jsonObject(value, 'videoPairDecision');
          return VideoPairEvidence(
            fromFrameId: frameIdAt(
              evidence['fromFrameIndex'],
              'fromFrameIndex',
            ),
            toFrameId: frameIdAt(evidence['toFrameIndex'], 'toFrameIndex'),
            fromTimestampMs: _jsonInt(evidence, 'fromTimestampMs'),
            toTimestampMs: _jsonInt(evidence, 'toTimestampMs'),
            sampledDifference: _jsonOptionalDouble(
              evidence,
              'sampledDifference',
            ),
            offsetY: _jsonOptionalInt(evidence, 'offsetY'),
            overlapRatio: _jsonOptionalDouble(evidence, 'overlapRatio'),
            direction: _jsonEnum(
              VideoScrollDirection.values,
              evidence,
              'direction',
            ),
            decision: _jsonEnum(
              VideoPairDecisionKind.values,
              evidence,
              'decision',
            ),
          );
        }),
      ),
    );
  }
}

/// Rust-provided alignment evidence for one possible screenshot pair.
class GroupingAlignment {
  final int offsetX;
  final int offsetY;
  final double confidence;
  final double ambiguity;
  final int overlapHeight;
  final JoinStatus status;

  const GroupingAlignment({
    required this.offsetX,
    required this.offsetY,
    required this.confidence,
    required this.ambiguity,
    required this.overlapHeight,
    required this.status,
  });

  factory GroupingAlignment.fromJson(Object? value) {
    final json = _jsonObject(value, 'alignment');
    return GroupingAlignment(
      offsetX: _jsonInt(json, 'offsetX'),
      offsetY: _jsonInt(json, 'offsetY'),
      confidence: _jsonDouble(json, 'confidence'),
      ambiguity: _jsonDouble(json, 'ambiguity'),
      overlapHeight: _jsonInt(json, 'overlapHeight'),
      status: _jsonEnum(JoinStatus.values, json, 'status'),
    );
  }
}

/// Explainable evidence retained for selected and rejected pair candidates.
class GroupingPairEvidence {
  final String aboveSourceId;
  final String belowSourceId;
  final double timeScore;
  final double dimensionScore;
  final double screenshotPrior;
  final double colorSimilarity;
  final double edgeOverlapScore;
  final double visualScore;
  final double combinedScore;
  final GroupingAlignment? alignment;
  final GroupingPairDecision decision;
  final String? detail;

  const GroupingPairEvidence({
    required this.aboveSourceId,
    required this.belowSourceId,
    required this.timeScore,
    required this.dimensionScore,
    required this.screenshotPrior,
    required this.colorSimilarity,
    required this.edgeOverlapScore,
    required this.visualScore,
    required this.combinedScore,
    required this.decision,
    this.alignment,
    this.detail,
  });

  factory GroupingPairEvidence.fromJson(Object? value) {
    final json = _jsonObject(value, 'pairEvidence');
    final alignment = json['alignment'];
    final detail = json['detail'];
    if (detail != null && detail is! String) {
      throw const FormatException('pairEvidence.detail must be a string');
    }
    return GroupingPairEvidence(
      aboveSourceId: _jsonString(json, 'aboveSourceId'),
      belowSourceId: _jsonString(json, 'belowSourceId'),
      timeScore: _jsonDouble(json, 'timeScore'),
      dimensionScore: _jsonDouble(json, 'dimensionScore'),
      screenshotPrior: _jsonDouble(json, 'screenshotPrior'),
      colorSimilarity: _jsonDouble(json, 'colorSimilarity'),
      edgeOverlapScore: _jsonDouble(json, 'edgeOverlapScore'),
      visualScore: _jsonDouble(json, 'visualScore'),
      combinedScore: _jsonDouble(json, 'combinedScore'),
      alignment: alignment == null
          ? null
          : GroupingAlignment.fromJson(alignment),
      decision: _jsonEnum(GroupingPairDecision.values, json, 'decision'),
      detail: detail as String?,
    );
  }
}

/// One visually ordered screenshot sequence selected by the Rust grouper.
class ScreenshotGroup {
  final List<String> sourceIds;
  final double confidence;

  const ScreenshotGroup({required this.sourceIds, required this.confidence});

  factory ScreenshotGroup.fromJson(Object? value) {
    final json = _jsonObject(value, 'group');
    final confidence = _jsonDouble(json, 'confidence');
    if (confidence < 0 || confidence > 1) {
      throw const FormatException('group confidence must be between 0 and 1');
    }
    return ScreenshotGroup(
      sourceIds: List.unmodifiable(_jsonStringList(json, 'sourceIds')),
      confidence: confidence,
    );
  }
}

/// Complete, explainable output from Rust-owned screenshot grouping.
class ScreenshotGroupingResult {
  final List<ScreenshotGroup> groups;
  final List<String> ungroupedSourceIds;
  final List<GroupingPairEvidence> pairEvidence;
  final List<GroupingPairEvidence> rejectedAlternatives;

  const ScreenshotGroupingResult({
    required this.groups,
    required this.ungroupedSourceIds,
    this.pairEvidence = const [],
    this.rejectedAlternatives = const [],
  });

  const ScreenshotGroupingResult.empty()
    : groups = const [],
      ungroupedSourceIds = const [],
      pairEvidence = const [],
      rejectedAlternatives = const [];

  factory ScreenshotGroupingResult.fromJson(Object? value) {
    final json = _jsonObject(value, 'groupingResult');
    return ScreenshotGroupingResult(
      groups: List.unmodifiable(
        _jsonList(json, 'groups').map(ScreenshotGroup.fromJson),
      ),
      ungroupedSourceIds: List.unmodifiable(
        _jsonStringList(json, 'ungroupedSourceIds'),
      ),
      pairEvidence: List.unmodifiable(
        _jsonList(json, 'pairEvidence').map(GroupingPairEvidence.fromJson),
      ),
      rejectedAlternatives: List.unmodifiable(
        _jsonList(
          json,
          'rejectedAlternatives',
        ).map(GroupingPairEvidence.fromJson),
      ),
    );
  }
}

class ProjectCreationRequest {
  final String displayName;
  final List<ProjectSourceDraft> sources;
  final CompositionMode compositionMode;
  final bool copySourcesIntoProject;

  const ProjectCreationRequest({
    required this.displayName,
    required this.sources,
    this.compositionMode = CompositionMode.smartVertical,
    this.copySourcesIntoProject = true,
  });
}

class ProjectSummary {
  final String id;
  final String displayName;
  final String projectPath;
  final String? thumbnailPath;
  final DateTime lastOpenedAtUtc;
  final int sourceCount;

  const ProjectSummary({
    required this.id,
    required this.displayName,
    required this.projectPath,
    required this.lastOpenedAtUtc,
    required this.sourceCount,
    this.thumbnailPath,
  });
}

class OperationStatus {
  final String? operationId;
  final OperationPhase phase;
  final double? progress;
  final String message;
  final String? failureCode;
  final bool recoverable;
  final String? failureDetails;

  const OperationStatus({
    this.operationId,
    this.phase = OperationPhase.idle,
    this.progress,
    this.message = '',
    this.failureCode,
    this.recoverable = true,
    this.failureDetails,
  }) : assert(progress == null || (progress >= 0 && progress <= 1));

  bool get canCancel =>
      phase == OperationPhase.queued || phase == OperationPhase.running;
}

/// Progress plus the typed terminal result of Rust screenshot grouping.
class GroupingOperationUpdate {
  final OperationStatus status;
  final ScreenshotGroupingResult? result;

  const GroupingOperationUpdate({required this.status, this.result});
}

/// Progress plus the typed terminal result of Rust video keyframe selection.
class VideoSelectionOperationUpdate {
  final OperationStatus status;
  final VideoKeyframeSelectionResult? result;

  const VideoSelectionOperationUpdate({required this.status, this.result});
}

/// Progress plus the typed terminal receipt of Rust device mockup export.
class MockupOperationUpdate {
  final OperationStatus status;
  final MockupExportReceipt? receipt;

  const MockupOperationUpdate({required this.status, this.receipt});
}

class EngineUnavailableException implements Exception {
  final String message;

  const EngineUnavailableException(this.message);

  @override
  String toString() => 'EngineUnavailableException: $message';
}

class StitchEngineException implements Exception {
  final String code;
  final String message;
  final bool recoverable;
  final String? details;

  const StitchEngineException({
    required this.code,
    required this.message,
    this.recoverable = false,
    this.details,
  });

  @override
  String toString() => details == null
      ? 'StitchEngineException($code): $message'
      : 'StitchEngineException($code): $message ($details)';
}

const discoveryThumbnailMaxDimension = 256;
const mockupPreviewMaxDimension = 800;

/// Narrow application-facing boundary for the generated Rust bridge. No
/// implementation may return full-resolution image bytes; previews and seam
/// crops are returned as bounded file paths.
abstract interface class StitchEngineGateway {
  EngineAvailability get availability;
  String get availabilityMessage;

  Future<ProjectSummary> createProject(ProjectCreationRequest request);

  Future<void> deleteProject(String projectId) => Future<void>.error(
    const EngineUnavailableException('Project deletion is unavailable.'),
  );

  Future<String> importAnnotationAsset(String projectId, String sourcePath) =>
      Future<String>.error(
        const EngineUnavailableException(
          'Annotation image import is unavailable.',
        ),
      );

  Future<void> deleteAnnotationAsset(String projectId, String relativePath) =>
      Future<void>.error(
        const EngineUnavailableException(
          'Annotation image cleanup is unavailable.',
        ),
      );

  /// Append imported sources to an existing project while preserving its
  /// current joins, annotations, and export settings.
  Future<ProjectDescriptor> addProjectSources(
    String projectId,
    List<ProjectSourceDraft> sources, {
    bool copySourcesIntoProject = true,
  }) => Future<ProjectDescriptor>.error(
    const EngineUnavailableException(
      'Appending project sources is unavailable.',
    ),
  );

  Future<String> requestPreviewPath(
    String projectId, {
    int maxDimension = 4096,
    bool includeAnnotations = true,
    int? memoryBudgetMiB,
  });

  Future<String> requestDiscoveryThumbnail(
    String sourcePath, {
    int maxDimension = discoveryThumbnailMaxDimension,
  }) => Future<String>.error(
    const EngineUnavailableException('Discovery thumbnails are unavailable.'),
  );

  Stream<OperationStatus> analyzeProject(
    String projectId, {
    AnalyzeOptions? options,
  });

  Future<ProjectDescriptor> loadProject(String projectId) =>
      Future<ProjectDescriptor>.error(
        const EngineUnavailableException('Project loading is unavailable.'),
      );

  Future<ProjectDescriptor> recoverProject(String projectId) =>
      Future<ProjectDescriptor>.error(
        const EngineUnavailableException('Project recovery is unavailable.'),
      );

  /// Groups portable image paths in Rust. The terminal successful update owns
  /// the detailed result; queued/running updates expose an operation ID that
  /// can be passed to [cancelOperation].
  Stream<GroupingOperationUpdate> groupAssets(
    List<ProjectSourceDraft> assets,
  ) => Stream<GroupingOperationUpdate>.error(
    const EngineUnavailableException('Screenshot grouping is unavailable.'),
  );

  /// Selects stitchable frames from platform-decoded recording files. The
  /// generated bridge receives paths and timestamps only.
  Stream<VideoSelectionOperationUpdate> selectVideoKeyframes(
    List<VideoFrameDraft> frames,
  ) => Stream<VideoSelectionOperationUpdate>.error(
    const EngineUnavailableException(
      'Video keyframe selection is unavailable.',
    ),
  );

  /// Requests the bounded overlap crop and source-local editing geometry for
  /// one selected pair. This is the preferred seam-editor API.
  Future<SeamPreviewDescriptor> requestSelectedSeamPreview(
    String projectId,
    String seamId,
  ) => Future<SeamPreviewDescriptor>.error(
    const EngineUnavailableException('Seam previews are unavailable.'),
  );

  Future<ProjectDescriptor> updateCrop(String projectId, CropRect? crop) =>
      Future<ProjectDescriptor>.error(
        const EngineUnavailableException('Crop updates are unavailable.'),
      );

  /// Persists a complete permutation of the stable project source IDs.
  Future<ProjectDescriptor> reorderProjectSources(
    String projectId,
    List<String> orderedSourceIds,
  ) => Future<ProjectDescriptor>.error(
    const EngineUnavailableException('Source reordering is unavailable.'),
  );

  Future<ProjectDescriptor> updateSeam(
    String projectId,
    String seamId,
    SeamAdjustment adjustment,
  ) => Future<ProjectDescriptor>.error(
    const EngineUnavailableException('Seam updates are unavailable.'),
  );

  Future<ProjectDescriptor> reanalyzeJoin(
    String projectId,
    String joinId, {
    AnalyzeOptions? options,
  }) => Future<ProjectDescriptor>.error(
    const EngineUnavailableException('Join re-analysis is unavailable.'),
  );

  /// Clears every user edit on a selected join and replaces it with a fresh
  /// automatic seam backed by re-alignment. The join reverts to
  /// [SeamOrigin.auto] and the document's floating-control policy applies
  /// without reanalysis.
  Future<ProjectDescriptor> resetSeamToAutomatic(
    String projectId,
    String joinId,
  ) => Future<ProjectDescriptor>.error(
    const EngineUnavailableException('Seam reset is unavailable.'),
  );

  Future<ProjectDescriptor> deleteMasksAt(
    String projectId,
    String seamId,
    List<int> maskIndices,
  ) => Future<ProjectDescriptor>.error(
    const EngineUnavailableException('Mask deletion is unavailable.'),
  );

  Future<ProjectDescriptor> clearMasks(String projectId, String seamId) =>
      Future<ProjectDescriptor>.error(
        const EngineUnavailableException('Mask clearing is unavailable.'),
      );

  Future<ProjectDescriptor> updateAnnotations(
    String projectId,
    String annotationsJson,
  ) => Future<ProjectDescriptor>.error(
    const EngineUnavailableException('Annotation updates are unavailable.'),
  );

  Future<ProjectDescriptor> setCompositionMode(
    String projectId,
    CompositionMode mode,
  ) => Future<ProjectDescriptor>.error(
    const EngineUnavailableException('Composition updates are unavailable.'),
  );

  Future<ProjectDescriptor> setFloatingControlMode(
    String projectId,
    FloatingControlMode mode,
  ) => Future<ProjectDescriptor>.error(
    const EngineUnavailableException(
      'Floating-control mode updates are unavailable.',
    ),
  );

  Future<ProjectDescriptor> setExportSettings(
    String projectId,
    ExportFormat format,
    ExportOptions options,
  ) => Future<ProjectDescriptor>.error(
    const EngineUnavailableException(
      'Export settings persistence is unavailable.',
    ),
  );

  Stream<OperationStatus> exportProject(
    String projectId, {
    required String destination,
    required ExportFormat format,
    ExportOptions? options,
  });

  /// Renders a bounded interactive device mockup preview PNG (longest edge
  /// clamped to [mockupPreviewMaxDimension], 800 px) inside the managed
  /// project's preview cache.
  Future<MockupExportReceipt> requestMockupPreview(
    String projectId, {
    required String presetId,
    MockupFitMode fitMode = MockupFitMode.coverTop,
    bool includeAnnotations = true,
    int maxDimension = mockupPreviewMaxDimension,
    int? memoryBudgetMiB,
  }) => Future<MockupExportReceipt>.error(
    const EngineUnavailableException('Device mockup previews are unavailable.'),
  );

  /// Exports a stitched project inside a procedural high-DPI device mockup PNG
  /// as an asynchronous, cancellable operation. The terminal successful update
  /// owns the typed [MockupExportReceipt].
  Stream<MockupOperationUpdate> exportProjectMockup(
    String projectId, {
    required String mockupId,
    required String outputPath,
    MockupFitMode fitMode = MockupFitMode.coverTop,
    bool includeAnnotations = true,
    int? memoryBudgetMiB,
  }) => Stream<MockupOperationUpdate>.error(
    const EngineUnavailableException('Device mockup export is unavailable.'),
  );

  Future<FolderWatchHandle> startFolderWatch(List<String> paths) =>
      Future<FolderWatchHandle>.error(
        const EngineUnavailableException('Folder watching is unavailable.'),
      );

  Future<List<EngineFolderChange>> pollFolderWatch(String watchId) =>
      Future<List<EngineFolderChange>>.error(
        const EngineUnavailableException('Folder watching is unavailable.'),
      );

  Future<void> stopFolderWatch(String watchId) => Future<void>.error(
    const EngineUnavailableException('Folder watching is unavailable.'),
  );

  Future<void> cancelOperation(String operationId);
}

Map<String, Object?> _jsonObject(Object? value, String name) {
  if (value is! Map) {
    throw FormatException('$name must be an object');
  }
  final result = <String, Object?>{};
  for (final MapEntry(:key, :value) in value.entries) {
    if (key is! String) throw FormatException('$name keys must be strings');
    result[key] = value;
  }
  return result;
}

List<Object?> _jsonList(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! List) throw FormatException('$key must be a list');
  return value.cast<Object?>();
}

String _jsonString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! String || value.isEmpty) {
    throw FormatException('$key must be a non-empty string');
  }
  return value;
}

List<String> _jsonStringList(Map<String, Object?> json, String key) {
  return [
    for (final value in _jsonList(json, key))
      if (value is String && value.isNotEmpty)
        value
      else
        throw FormatException('$key must contain non-empty strings'),
  ];
}

int _jsonInt(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! int) throw FormatException('$key must be an integer');
  return value;
}

double _jsonDouble(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! num || !value.isFinite) {
    throw FormatException('$key must be a finite number');
  }
  return value.toDouble();
}

int? _jsonOptionalInt(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is! int) throw FormatException('$key must be an integer or null');
  return value;
}

double? _jsonOptionalDouble(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is! num || !value.isFinite) {
    throw FormatException('$key must be a finite number or null');
  }
  return value.toDouble();
}

bool _sameStrings(List<String> left, List<String> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}

T _jsonEnum<T extends Enum>(
  List<T> values,
  Map<String, Object?> json,
  String key,
) {
  final encoded = _jsonString(json, key);
  for (final value in values) {
    if (value.name == encoded) return value;
  }
  throw FormatException('$key has an unknown value: $encoded');
}
