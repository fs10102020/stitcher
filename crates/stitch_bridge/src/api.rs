use std::collections::HashSet;
use std::path::{Path, PathBuf};

use chrono::Utc;
use image::GenericImageView;
use serde::{Deserialize, Serialize};
use stitch_core::types::{
    above_source_overlap, fit_seam_path_to_overlap, validate_manual_seam_path, AlignmentOptions,
    AlignmentStatus, Annotation, CompositionMode, CropRect, ExportFormat, ExportSettings,
    FloatingControlMode, IngestRequest, IngestSource, MaskRegion, MaskType, ProjectDocument,
    SeamOrigin, Stitch,
};
use stitch_core::video::{
    select_video_keyframes_cancellable, DecodedVideoFrame, VideoKeyframeOptions,
};
use uuid::Uuid;

use crate::operation::{
    spawn_operation, BridgeError, BridgeOperationState, OperationHandle, OperationReporter,
};

const MAX_PREVIEW_DIMENSION: u32 = 4096;
const MAX_SEAM_PREVIEW_DIMENSION: u32 = 4096;
/// Unified limit across Android (MediaCodec) and desktop (FFmpeg) import paths.
const MAX_VIDEO_FRAME_CANDIDATES: usize = 120;
const VIDEO_ANALYSIS_MAX_DIMENSION: u32 = 512;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateProjectRequest {
    pub sources: Vec<CreateProjectSource>,
    pub composition_mode: BridgeCompositionMode,
    pub copy_sources_into_project: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateProjectSource {
    pub local_path: String,
    pub original_reference: Option<String>,
    pub captured_at_utc: Option<String>,
    pub source_platform: String,
}

/// A normalized platform asset submitted to Rust's shared screenshot grouper.
/// The ID is opaque and returned unchanged; only filesystem paths and portable
/// metadata cross this boundary.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GroupingAssetInput {
    pub source_id: String,
    pub local_path: String,
    pub captured_at_utc: Option<String>,
    pub source_platform: String,
}

/// One platform-decoded, SDR-normalized video frame submitted for keyframe
/// selection. The platform adapter owns extraction and temporary-file
/// lifecycle; Rust owns every decoded pixel buffer used by analysis.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoFrameInput {
    pub frame_id: String,
    pub local_path: String,
    pub timestamp_ms: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BridgePairDecision {
    Selected,
    RejectedDimensions,
    RejectedDecode,
    RejectedVisualPrefilter,
    RejectedAlignment,
    RejectedDirection,
    RejectedLowConfidence,
    RejectedAmbiguous,
    RejectedCompetingAlternative,
    RejectedCycle,
}

impl From<stitch_core::grouping::PairDecision> for BridgePairDecision {
    fn from(value: stitch_core::grouping::PairDecision) -> Self {
        use stitch_core::grouping::PairDecision;
        match value {
            PairDecision::Selected => Self::Selected,
            PairDecision::RejectedDimensions => Self::RejectedDimensions,
            PairDecision::RejectedDecode => Self::RejectedDecode,
            PairDecision::RejectedVisualPrefilter => Self::RejectedVisualPrefilter,
            PairDecision::RejectedAlignment => Self::RejectedAlignment,
            PairDecision::RejectedDirection => Self::RejectedDirection,
            PairDecision::RejectedLowConfidence => Self::RejectedLowConfidence,
            PairDecision::RejectedAmbiguous => Self::RejectedAmbiguous,
            PairDecision::RejectedCompetingAlternative => Self::RejectedCompetingAlternative,
            PairDecision::RejectedCycle => Self::RejectedCycle,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GroupingAlignmentDescriptor {
    pub offset_x: i32,
    pub offset_y: i32,
    pub confidence: f64,
    pub ambiguity: f64,
    pub overlap_height: u32,
    pub status: BridgeJoinStatus,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GroupingPairEvidenceDescriptor {
    pub above_source_id: String,
    pub below_source_id: String,
    pub time_score: f64,
    pub dimension_score: f64,
    pub screenshot_prior: f64,
    pub color_similarity: f64,
    pub edge_overlap_score: f64,
    pub visual_score: f64,
    pub combined_score: f64,
    pub alignment: Option<GroupingAlignmentDescriptor>,
    pub decision: BridgePairDecision,
    pub detail: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ScreenshotGroupDescriptor {
    pub source_ids: Vec<String>,
    pub confidence: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GroupingResultDescriptor {
    pub groups: Vec<ScreenshotGroupDescriptor>,
    pub ungrouped_source_ids: Vec<String>,
    pub pair_evidence: Vec<GroupingPairEvidenceDescriptor>,
    pub rejected_alternatives: Vec<GroupingPairEvidenceDescriptor>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BridgeCompositionMode {
    SmartVertical,
    Vertical,
    Horizontal,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BridgeFloatingControlMode {
    RemoveRepeated,
    KeepOneRepresentative,
    PreserveEverything,
    Manual,
}

impl From<BridgeFloatingControlMode> for FloatingControlMode {
    fn from(value: BridgeFloatingControlMode) -> Self {
        match value {
            BridgeFloatingControlMode::RemoveRepeated => Self::RemoveRepeated,
            BridgeFloatingControlMode::KeepOneRepresentative => Self::KeepOneRepresentative,
            BridgeFloatingControlMode::PreserveEverything => Self::PreserveEverything,
            BridgeFloatingControlMode::Manual => Self::Manual,
        }
    }
}

impl From<FloatingControlMode> for BridgeFloatingControlMode {
    fn from(value: FloatingControlMode) -> Self {
        match value {
            FloatingControlMode::RemoveRepeated => Self::RemoveRepeated,
            FloatingControlMode::KeepOneRepresentative => Self::KeepOneRepresentative,
            FloatingControlMode::PreserveEverything => Self::PreserveEverything,
            FloatingControlMode::Manual => Self::Manual,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BridgeJoinStatus {
    Accepted,
    ReviewRecommended,
    RejectedInsufficientOverlap,
    RejectedAmbiguous,
    RejectedUnrelated,
    RejectedUnsupportedGeometry,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BridgeMaskRegion {
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
    pub mask_type: BridgeMaskType,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BridgeMaskType {
    FloatingControl,
    Ignore,
    Keep,
}

impl From<MaskType> for BridgeMaskType {
    fn from(value: MaskType) -> Self {
        match value {
            MaskType::FloatingControl => Self::FloatingControl,
            MaskType::Ignore => Self::Ignore,
            MaskType::Keep => Self::Keep,
        }
    }
}

impl From<BridgeMaskType> for MaskType {
    fn from(value: BridgeMaskType) -> Self {
        match value {
            BridgeMaskType::FloatingControl => Self::FloatingControl,
            BridgeMaskType::Ignore => Self::Ignore,
            BridgeMaskType::Keep => Self::Keep,
        }
    }
}

impl From<MaskRegion> for BridgeMaskRegion {
    fn from(value: MaskRegion) -> Self {
        Self {
            x: value.x,
            y: value.y,
            width: value.width,
            height: value.height,
            mask_type: value.mask_type.into(),
        }
    }
}

impl From<BridgeMaskRegion> for MaskRegion {
    fn from(value: BridgeMaskRegion) -> Self {
        Self {
            x: value.x,
            y: value.y,
            width: value.width,
            height: value.height,
            mask_type: value.mask_type.into(),
        }
    }
}

impl From<AlignmentStatus> for BridgeJoinStatus {
    fn from(value: AlignmentStatus) -> Self {
        match value {
            AlignmentStatus::Accepted => Self::Accepted,
            AlignmentStatus::ReviewRecommended => Self::ReviewRecommended,
            AlignmentStatus::RejectedInsufficientOverlap => Self::RejectedInsufficientOverlap,
            AlignmentStatus::RejectedAmbiguous => Self::RejectedAmbiguous,
            AlignmentStatus::RejectedUnrelated => Self::RejectedUnrelated,
            AlignmentStatus::RejectedUnsupportedGeometry => Self::RejectedUnsupportedGeometry,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JoinDescriptor {
    pub join_id: String,
    pub above_source_id: String,
    pub below_source_id: String,
    pub status: BridgeJoinStatus,
    pub enabled: bool,
    pub confidence: f64,
    pub offset_x: i32,
    pub offset_y: i32,
    pub manual_offset_x: i32,
    pub manual_offset_y: i32,
    pub floating_masks: Vec<BridgeMaskRegion>,
    pub seam_origin: String,
}

/// Bounded, presentation-safe metadata for one ordered project source.
///
/// The full-resolution source path deliberately stays inside the Rust project
/// document. Flutter receives the stable ID, dimensions, thumbnail, and opaque
/// source provenance needed for capability-gated platform actions.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceDescriptor {
    pub source_id: String,
    pub thumbnail_path: String,
    pub width: u32,
    pub height: u32,
    pub original_reference: Option<String>,
    pub source_platform: String,
}

impl From<BridgeCompositionMode> for CompositionMode {
    fn from(value: BridgeCompositionMode) -> Self {
        match value {
            BridgeCompositionMode::SmartVertical => Self::SmartVertical,
            BridgeCompositionMode::Vertical => Self::Vertical,
            BridgeCompositionMode::Horizontal => Self::Horizontal,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProjectDescriptor {
    pub project_id: String,
    pub project_path: String,
    pub source_count: usize,
    pub stitch_count: usize,
    pub annotation_count: usize,
    pub canvas_width: u32,
    pub canvas_height: u32,
    pub schema_version: String,
    pub engine_version: String,
    pub composition_mode: BridgeCompositionMode,
    pub floating_control_mode: BridgeFloatingControlMode,
    pub crop: Option<BridgeCropRect>,
    pub sources: Vec<SourceDescriptor>,
    pub joins: Vec<JoinDescriptor>,
    pub annotations_json: String,
    pub export_settings: Option<BridgeExportSettingsDescriptor>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BridgeExportSettingsDescriptor {
    pub format: BridgeExportFormat,
    pub quality: Option<u8>,
    pub include_borders: bool,
    pub max_dimension: Option<u32>,
    pub slice_height: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PreviewDescriptor {
    pub path: String,
    pub width: u32,
    pub height: u32,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BridgeCropRect {
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
}

impl From<CropRect> for BridgeCropRect {
    fn from(value: CropRect) -> Self {
        Self {
            x: value.x,
            y: value.y,
            width: value.width,
            height: value.height,
        }
    }
}

impl From<BridgeCropRect> for CropRect {
    fn from(value: BridgeCropRect) -> Self {
        Self {
            x: value.x,
            y: value.y,
            width: value.width,
            height: value.height,
        }
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PreviewViewport {
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
}

/// Pair-focused, full-resolution seam crop metadata. All geometry fields are
/// expressed in above-source-local coordinates; the path and masks use the
/// same contract as `Stitch` in schema v3.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SeamPreviewDescriptor {
    pub path: String,
    pub cache_identity: String,
    pub cache_path: String,
    pub width: u32,
    pub height: u32,
    pub viewport: PreviewViewport,
    pub overlap: PreviewViewport,
    pub seam_path: Vec<(f64, f64)>,
    pub floating_masks: Vec<BridgeMaskRegion>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SeamAdjustment {
    pub offset_x: i32,
    pub offset_y: i32,
    pub enabled: bool,
    pub seam_path: Option<Vec<(f64, f64)>>,
    pub floating_masks: Option<Vec<BridgeMaskRegion>>,
}

/// Additive v2 seam update request. The existing generated bridge request is
/// retained for compatibility; callers that need to explicitly confirm an
/// enabled rejected join use `update_seam_confirmed` below.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ConfirmedSeamUpdate {
    pub offset_x: i32,
    pub offset_y: i32,
    pub enabled: bool,
    pub seam_path: Option<Vec<(f64, f64)>>,
    pub floating_masks: Option<Vec<BridgeMaskRegion>>,
    pub manual_override: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ConfirmedSeamUpdateResult {
    pub seam_id: String,
    pub enabled: bool,
    pub manual_override: bool,
    pub offset_x: i32,
    pub offset_y: i32,
    pub revision: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SeamUpdateResult {
    pub seam_id: String,
    pub enabled: bool,
    pub offset_x: i32,
    pub offset_y: i32,
    pub revision: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AlignmentOptionsDto {
    pub max_horizontal_shift: Option<i32>,
    pub min_overlap_ratio: Option<f64>,
    pub confidence_threshold: Option<f64>,
    pub pyramid_levels: Option<u32>,
    pub enable_floating_detection: Option<bool>,
}

impl AlignmentOptionsDto {
    fn resolve(self) -> Result<AlignmentOptions, BridgeError> {
        let defaults = AlignmentOptions::default();
        let options = AlignmentOptions {
            max_horizontal_shift: self
                .max_horizontal_shift
                .unwrap_or(defaults.max_horizontal_shift),
            min_overlap_ratio: self.min_overlap_ratio.unwrap_or(defaults.min_overlap_ratio),
            confidence_threshold: self
                .confidence_threshold
                .unwrap_or(defaults.confidence_threshold),
            pyramid_levels: self.pyramid_levels.unwrap_or(defaults.pyramid_levels),
            enable_floating_detection: self
                .enable_floating_detection
                .unwrap_or(defaults.enable_floating_detection),
        };
        if options.max_horizontal_shift < 0
            || !(0.0..1.0).contains(&options.min_overlap_ratio)
            || !(0.0..=1.0).contains(&options.confidence_threshold)
            || options.pyramid_levels == 0
            || options.pyramid_levels > 8
        {
            return Err(BridgeError::recoverable(
                "invalidAlignmentOptions",
                "alignment options are outside supported ranges",
            ));
        }
        Ok(options)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BridgeExportFormat {
    Png,
    Jpeg,
    Pdf,
    SlicedPng,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BridgeExportOptions {
    pub format: BridgeExportFormat,
    pub quality: Option<u8>,
    pub max_dimension: Option<u32>,
    pub slice_height: Option<u32>,
    pub include_borders: bool,
    pub flatten_annotations: bool,
    pub memory_budget_mb: Option<usize>,
}

impl BridgeExportOptions {
    fn resolve(&self) -> Result<(ExportSettings, usize), BridgeError> {
        let quality = self.quality.unwrap_or(92);
        if !(1..=100).contains(&quality) {
            return Err(BridgeError::recoverable(
                "invalidExportQuality",
                "JPEG quality must be between 1 and 100",
            ));
        }
        if self.slice_height == Some(0) || self.max_dimension == Some(0) {
            return Err(BridgeError::recoverable(
                "invalidExportDimensions",
                "export dimensions must be greater than zero",
            ));
        }
        let memory_budget_mb = self.memory_budget_mb.unwrap_or(256);
        if !(32..=8192).contains(&memory_budget_mb) {
            return Err(BridgeError::recoverable(
                "invalidMemoryBudget",
                "memory budget must be between 32MB and 8192MB",
            ));
        }
        let format = match self.format {
            BridgeExportFormat::Png => ExportFormat::Png,
            BridgeExportFormat::Jpeg => ExportFormat::Jpeg(quality),
            BridgeExportFormat::Pdf => ExportFormat::Pdf,
            BridgeExportFormat::SlicedPng => ExportFormat::SlicedPng,
        };
        Ok((
            ExportSettings {
                format,
                quality: Some(quality),
                max_dimension: self.max_dimension,
                slice_height: self.slice_height,
                include_borders: self.include_borders,
            },
            memory_budget_mb,
        ))
    }
}

pub fn create_project(
    project_dir: String,
    request: CreateProjectRequest,
) -> Result<ProjectDescriptor, BridgeError> {
    if request.sources.is_empty() {
        return Err(BridgeError::recoverable(
            "sourcesEmpty",
            "choose at least one image",
        ));
    }
    if !request.copy_sources_into_project
        && request
            .sources
            .iter()
            .any(|source| source.source_platform.eq_ignore_ascii_case("android"))
    {
        return Err(BridgeError::recoverable(
            "androidManagedCopiesRequired",
            "Android sources must be copied into the managed project workspace",
        ));
    }
    let captured_at_utc = request
        .sources
        .iter()
        .map(|source| {
            source
                .captured_at_utc
                .as_deref()
                .map(chrono::DateTime::parse_from_rfc3339)
                .transpose()
                .map(|timestamp| timestamp.map(|value| value.with_timezone(&Utc)))
                .map_err(|error| {
                    BridgeError::recoverable("invalidCaptureTime", "capture timestamp is invalid")
                        .with_details(error.to_string())
                })
        })
        .collect::<Result<Vec<_>, _>>()?;
    let source_platform = request
        .sources
        .first()
        .map(|source| source.source_platform.clone())
        .unwrap_or_default();
    let source_paths = request
        .sources
        .iter()
        .map(|source| source.local_path.clone())
        .collect();
    let original_references = Some(
        request
            .sources
            .iter()
            .map(|source| source.original_reference.clone().unwrap_or_default())
            .collect(),
    );
    let project_dir = PathBuf::from(project_dir);
    let ingest = IngestRequest {
        source_paths,
        source_platform,
        original_references,
    };
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let mut document = stitch_core::project::create_project_with_copy_mode(
        &ingest,
        &project_dir,
        request.copy_sources_into_project,
    )
    .map_err(|error| core_error("projectCreateFailed", error))?;
    document.composition_mode = request.composition_mode.into();
    for ((asset, input), captured_at_utc) in document
        .sources
        .iter_mut()
        .zip(request.sources)
        .zip(captured_at_utc)
    {
        asset.original_reference = input.original_reference;
        asset.source_platform = input.source_platform;
        asset.captured_at_utc = captured_at_utc;
    }
    document.rebuild_source_placements();
    stitch_core::project::save_project(&document, &project_dir)
        .map_err(|error| core_error("projectSaveFailed", error))?;
    descriptor(&project_dir, &document)
}

/// Append sources to an existing project without replacing its document state.
///
/// The operation is path-only and delegates hashing, metadata extraction,
/// thumbnail generation, and atomic project persistence to `stitch_core`.
pub fn add_project_sources(
    project_dir: String,
    sources: Vec<CreateProjectSource>,
    copy_sources_into_project: bool,
) -> Result<ProjectDescriptor, BridgeError> {
    if sources.is_empty() {
        return Err(BridgeError::recoverable(
            "sourcesEmpty",
            "choose at least one image",
        ));
    }
    if !copy_sources_into_project
        && sources
            .iter()
            .any(|source| source.source_platform.eq_ignore_ascii_case("android"))
    {
        return Err(BridgeError::recoverable(
            "androidManagedCopiesRequired",
            "Android sources must be copied into the managed project workspace",
        ));
    }

    let ingest_sources = sources
        .into_iter()
        .map(|source| {
            let captured_at_utc = source
                .captured_at_utc
                .as_deref()
                .map(chrono::DateTime::parse_from_rfc3339)
                .transpose()
                .map(|timestamp| timestamp.map(|value| value.with_timezone(&Utc)))
                .map_err(|error| {
                    BridgeError::recoverable("invalidCaptureTime", "capture timestamp is invalid")
                        .with_details(error.to_string())
                })?;
            Ok(IngestSource {
                source_path: source.local_path,
                source_platform: source.source_platform,
                original_reference: source.original_reference,
                captured_at_utc,
            })
        })
        .collect::<Result<Vec<_>, BridgeError>>()?;

    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let mut document = load_document(&project_dir)?;
    stitch_core::project::append_sources(
        &mut document,
        &ingest_sources,
        &project_dir,
        copy_sources_into_project,
    )
    .map_err(|error| core_error("projectAppendSourcesFailed", error))?;
    descriptor(&project_dir, &document)
}

pub fn load_project(project_dir: String) -> Result<ProjectDescriptor, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_read = project_access
        .read()
        .map_err(|_| crate::project_access::read_failed())?;
    let document = load_document(&project_dir)?;
    descriptor(&project_dir, &document)
}

pub fn recover_project(project_dir: String) -> Result<ProjectDescriptor, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let document =
        stitch_core::project::recover_project(&project_dir).map_err(project_recovery_error)?;
    descriptor(&project_dir, &document)
}

pub fn set_composition_mode(
    project_dir: String,
    mode: BridgeCompositionMode,
) -> Result<ProjectDescriptor, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let mut document = load_document(&project_dir)?;
    document.composition_mode = mode.into();
    document.rebuild_source_placements();
    stitch_core::project::save_project(&document, &project_dir)
        .map_err(|error| core_error("projectSaveFailed", error))?;
    descriptor(&project_dir, &document)
}

/// Persists the user-visible crop in the portable project document. Rendering
/// reads this field from the Rust document, so previews and exports share the
/// same authoritative crop bounds.
pub fn update_crop(
    project_dir: String,
    crop: Option<BridgeCropRect>,
) -> Result<ProjectDescriptor, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let mut document = load_document(&project_dir)?;
    document.crop = crop.map(Into::into);
    stitch_core::project::validate_project(&document)
        .map_err(|error| core_error("invalidCrop", error))?;
    stitch_core::project::save_project(&document, &project_dir)
        .map_err(|error| core_error("projectSaveFailed", error))?;
    descriptor(&project_dir, &document)
}

/// Applies a complete source-ID permutation to an existing project.
///
/// IDs make the API robust against a stale UI index. The core reorder policy
/// disables joins that are no longer adjacent and rebuilds persisted source
/// placements; the caller can then run normal analysis to establish the new
/// adjacent joins.
pub fn reorder_project_sources(
    project_dir: String,
    ordered_source_ids: Vec<String>,
) -> Result<ProjectDescriptor, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let mut document = load_document(&project_dir)?;
    if ordered_source_ids.len() != document.sources.len() {
        return Err(BridgeError::recoverable(
            "invalidSourceOrder",
            "source order must contain every project source exactly once",
        ));
    }

    let mut order = Vec::with_capacity(ordered_source_ids.len());
    for source_id in ordered_source_ids {
        let source_id = parse_uuid(&source_id, "invalidSourceId")?;
        let index = document
            .sources
            .iter()
            .position(|source| source.id == source_id)
            .ok_or_else(|| {
                BridgeError::recoverable(
                    "sourceNotFound",
                    "source order contains an unknown project source",
                )
            })?;
        order.push(index);
    }

    stitch_core::project::reorder_sources(&mut document, &order)
        .map_err(|error| core_error("invalidSourceOrder", error))?;
    stitch_core::project::save_project(&document, &project_dir)
        .map_err(|error| core_error("projectSaveFailed", error))?;
    descriptor(&project_dir, &document)
}

pub fn set_floating_control_mode(
    project_dir: String,
    mode: BridgeFloatingControlMode,
) -> Result<ProjectDescriptor, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let mut document = load_document(&project_dir)?;
    document.floating_control_mode = mode.into();
    stitch_core::project::save_project(&document, &project_dir)
        .map_err(|error| core_error("projectSaveFailed", error))?;
    descriptor(&project_dir, &document)
}

/// Starts Rust-owned visual grouping for normalized platform assets. The
/// detailed result is stored as the operation's one-shot JSON result and can
/// be retrieved with `take_operation_result` after completion.
pub fn group_assets(assets: Vec<GroupingAssetInput>) -> Result<OperationHandle, BridgeError> {
    if assets.is_empty() {
        return Err(BridgeError::recoverable(
            "groupingAssetsEmpty",
            "choose at least one screenshot to group",
        ));
    }
    if assets.len() > 100 {
        return Err(BridgeError::recoverable(
            "groupingAssetsLimitExceeded",
            "at most 100 recent screenshots can be grouped at once",
        ));
    }
    let mut source_ids = HashSet::with_capacity(assets.len());
    let mut captured_at_utc = Vec::with_capacity(assets.len());
    for asset in &assets {
        if asset.source_id.trim().is_empty()
            || asset.local_path.trim().is_empty()
            || !source_ids.insert(asset.source_id.clone())
        {
            return Err(BridgeError::recoverable(
                "invalidGroupingAsset",
                "grouping assets require unique IDs and non-empty local paths",
            ));
        }
        captured_at_utc.push(
            asset
                .captured_at_utc
                .as_deref()
                .map(chrono::DateTime::parse_from_rfc3339)
                .transpose()
                .map(|timestamp| timestamp.map(|value| value.with_timezone(&Utc)))
                .map_err(|error| {
                    BridgeError::recoverable(
                        "invalidGroupingCaptureTime",
                        "grouping capture timestamp is invalid",
                    )
                    .with_details(error.to_string())
                })?,
        );
    }

    spawn_operation("grouping", move |reporter| {
        reporter.check_cancelled()?;
        let mut sources = Vec::with_capacity(assets.len());
        let mut image_paths = Vec::with_capacity(assets.len());
        let mut asset_ids: Vec<String> = Vec::with_capacity(assets.len());
        for (index, (asset, captured_at_utc)) in assets.into_iter().zip(captured_at_utc).enumerate()
        {
            reporter.check_cancelled()?;
            let path = PathBuf::from(&asset.local_path);
            let (width, height) = match image::image_dimensions(&path) {
                Ok(dims) => dims,
                Err(_) => {
                    reporter.emit(
                        BridgeOperationState::InProgress,
                        0.05 + 0.10 * (index + 1) as f64 / asset_ids.len().max(1) as f64,
                        format!("skipped unreadable screenshot {}", index + 1),
                        None,
                    );
                    continue;
                }
            };
            let mime_type = grouping_mime_type(&path)?;
            asset_ids.push(asset.source_id.clone());
            sources.push(stitch_core::types::SourceAsset {
                id: Uuid::new_v4(),
                content_hash: format!("grouping:{}", asset.source_id),
                local_path: asset.local_path,
                original_reference: None,
                captured_at_utc,
                width,
                height,
                orientation: 1,
                mime_type: mime_type.into(),
                source_platform: asset.source_platform,
            });
            image_paths.push(path);
            reporter.emit(
                BridgeOperationState::InProgress,
                0.05 + 0.10 * (index + 1) as f64 / asset_ids.len() as f64,
                format!("inspected {} of {} screenshots", index + 1, asset_ids.len()),
                None,
            );
        }
        reporter.emit(
            BridgeOperationState::InProgress,
            0.2,
            "matching visual overlaps",
            None,
        );
        let grouped = stitch_core::grouping::group_screenshots_detailed_cancellable(
            &sources,
            &image_paths,
            || reporter.is_cancelled(),
        )
        .map_err(|error| {
            if error == "operationCancelled" {
                BridgeError::recoverable("operationCancelled", "operation cancelled")
            } else {
                BridgeError::new("groupingFailed", error)
            }
        })?;
        reporter.check_cancelled()?;
        let result = grouping_descriptor(grouped, &asset_ids)?;
        reporter.set_result(&result)?;
        reporter.emit(
            BridgeOperationState::InProgress,
            0.98,
            format!(
                "found {} groups; {} screenshots need review",
                result.groups.len(),
                result.ungrouped_source_ids.len()
            ),
            None,
        );
        Ok(())
    })
}

/// Selects stitchable keyframes from platform-decoded recording frames.
///
/// Platform adapters normalize a recording to timestamped PNG/JPEG files.
/// This operation decodes only bounded analysis images in Rust, runs the
/// shared motion/alignment selector, and returns opaque selected frame IDs as
/// a one-shot JSON result. Full-resolution pixels never enter Dart.
pub fn select_video_keyframes(
    frames: Vec<VideoFrameInput>,
) -> Result<OperationHandle, BridgeError> {
    if frames.len() < 2 {
        return Err(BridgeError::recoverable(
            "videoFramesInsufficient",
            "a recording needs at least two decoded frames",
        ));
    }
    if frames.len() > MAX_VIDEO_FRAME_CANDIDATES {
        return Err(BridgeError::recoverable(
            "videoFramesLimitExceeded",
            format!(
                "at most {MAX_VIDEO_FRAME_CANDIDATES} recording frames can be analyzed at once"
            ),
        ));
    }

    let mut frame_ids = HashSet::with_capacity(frames.len());
    let mut previous_timestamp = None;
    for frame in &frames {
        if frame.frame_id.trim().is_empty()
            || frame.local_path.trim().is_empty()
            || !frame_ids.insert(frame.frame_id.clone())
        {
            return Err(BridgeError::recoverable(
                "invalidVideoFrame",
                "video frames require unique IDs and non-empty local paths",
            ));
        }
        if previous_timestamp.is_some_and(|previous| frame.timestamp_ms <= previous) {
            return Err(BridgeError::recoverable(
                "invalidVideoTimestamp",
                "video frame timestamps must be strictly increasing",
            ));
        }
        previous_timestamp = Some(frame.timestamp_ms);
    }

    spawn_operation("video keyframe selection", move |reporter| {
        reporter.check_cancelled()?;
        let mut analysis_images = Vec::with_capacity(frames.len());
        for (index, frame) in frames.iter().enumerate() {
            reporter.check_cancelled()?;
            let decoded =
                stitch_formats::decode_image(Path::new(&frame.local_path)).map_err(|error| {
                    BridgeError::recoverable(
                        "videoFrameDecodeFailed",
                        "a decoded recording frame could not be read",
                    )
                    .with_details(error)
                })?;
            let (width, height) = decoded.dimensions();
            let bounded = if width.max(height) > VIDEO_ANALYSIS_MAX_DIMENSION {
                decoded.thumbnail(VIDEO_ANALYSIS_MAX_DIMENSION, VIDEO_ANALYSIS_MAX_DIMENSION)
            } else {
                decoded
            };
            analysis_images.push(bounded);
            reporter.emit(
                BridgeOperationState::InProgress,
                0.05 + 0.25 * (index + 1) as f64 / frames.len() as f64,
                format!("decoded {} of {} recording frames", index + 1, frames.len()),
                None,
            );
        }

        reporter.check_cancelled()?;
        reporter.emit(
            BridgeOperationState::InProgress,
            0.32,
            "estimating scroll motion and selecting keyframes",
            None,
        );
        let decoded_frames: Vec<DecodedVideoFrame<'_>> = frames
            .iter()
            .zip(&analysis_images)
            .map(|(frame, image)| DecodedVideoFrame {
                timestamp_ms: frame.timestamp_ms,
                image,
            })
            .collect();
        let selection = select_video_keyframes_cancellable(
            &decoded_frames,
            &VideoKeyframeOptions::default(),
            || reporter.is_cancelled(),
        )
        .map_err(|error| match error {
            stitch_core::StitchError::Cancelled => {
                BridgeError::recoverable("operationCancelled", "operation cancelled")
            }
            other => BridgeError::recoverable(
                "videoKeyframeSelectionFailed",
                "recording keyframes could not be selected",
            )
            .with_details(other.to_string()),
        })?;
        reporter.check_cancelled()?;

        let selected_frame_ids = selection
            .selected_frame_indices
            .iter()
            .map(|index| {
                frames
                    .get(*index)
                    .map(|frame| frame.frame_id.clone())
                    .ok_or_else(|| {
                        BridgeError::new(
                            "videoSelectionInvalid",
                            "video selector returned an invalid frame index",
                        )
                    })
            })
            .collect::<Result<Vec<_>, _>>()?;
        let selected_count = selected_frame_ids.len();
        let segment_count = selection.segments.len();
        reporter.set_result(&serde_json::json!({
            "inputFrameCount": frames.len(),
            "removedDuplicateCount": selection.removed_duplicate_count,
            "selectedFrameIds": selected_frame_ids,
            "selection": selection,
        }))?;
        reporter.emit(
            BridgeOperationState::InProgress,
            0.98,
            format!(
                "selected {} keyframes across {} scroll runs",
                selected_count, segment_count
            ),
            None,
        );
        Ok(())
    })
}

pub fn analyze_project(
    project_dir: String,
    options: Option<AlignmentOptionsDto>,
) -> Result<OperationHandle, BridgeError> {
    let options = options.unwrap_or(AlignmentOptionsDto {
        max_horizontal_shift: None,
        min_overlap_ratio: None,
        confidence_threshold: None,
        pyramid_levels: None,
        enable_floating_detection: None,
    });
    let options = options.resolve()?;
    let project_dir = PathBuf::from(project_dir);
    {
        let project_access = crate::project_access::for_project(&project_dir)?;
        let _project_read = project_access
            .read()
            .map_err(|_| crate::project_access::read_failed())?;
        load_document(&project_dir)?;
    }

    spawn_operation("analysis", move |reporter| {
        analyze_project_worker(&project_dir, &options, &reporter)
    })
}

pub fn request_preview(
    project_dir: String,
    max_dimension: u32,
    include_annotations: Option<bool>,
) -> Result<PreviewDescriptor, BridgeError> {
    let max_dimension = max_dimension.clamp(1, MAX_PREVIEW_DIMENSION);
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_read = project_access
        .read()
        .map_err(|_| crate::project_access::read_failed())?;
    let (path, width, height) = stitch_render::preview::render_preview_with_options(
        &project_dir,
        max_dimension,
        include_annotations.unwrap_or(true),
    )
    .map_err(|error| BridgeError::new("previewRenderFailed", error))?;
    Ok(PreviewDescriptor {
        path: path.to_string_lossy().into_owned(),
        width,
        height,
    })
}

pub fn request_seam_preview(
    project_dir: String,
    seam_id: String,
    viewport: PreviewViewport,
) -> Result<String, BridgeError> {
    if viewport.width == 0 || viewport.height == 0 {
        return Err(BridgeError::recoverable(
            "invalidViewport",
            "seam viewport must have non-zero dimensions",
        ));
    }
    if viewport.width > MAX_SEAM_PREVIEW_DIMENSION
        || viewport.height > MAX_SEAM_PREVIEW_DIMENSION
        || viewport.x.checked_add(viewport.width).is_none()
        || viewport.y.checked_add(viewport.height).is_none()
    {
        return Err(BridgeError::recoverable(
            "invalidViewport",
            "seam preview bounds exceed the supported 4096 pixel viewport",
        ));
    }
    let seam_id = parse_uuid(&seam_id, "invalidSeamId")?;
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_read = project_access
        .read()
        .map_err(|_| crate::project_access::read_failed())?;
    let path = stitch_render::preview::render_seam_preview(
        &project_dir,
        seam_id,
        (viewport.x, viewport.y, viewport.width, viewport.height),
    )
    .map_err(|error| BridgeError::new("seamPreviewFailed", error))?;
    Ok(path.to_string_lossy().into_owned())
}

/// Returns pair-focused seam metadata without changing the legacy path-only
/// request above. `viewport` is above-source-local and may be bounded to the
/// selected overlap by the renderer.
pub fn request_seam_preview_metadata(
    project_dir: String,
    seam_id: String,
    viewport: PreviewViewport,
) -> Result<SeamPreviewDescriptor, BridgeError> {
    if viewport.width == 0 || viewport.height == 0 {
        return Err(BridgeError::recoverable(
            "invalidViewport",
            "seam viewport must have non-zero dimensions",
        ));
    }
    if viewport.width > MAX_SEAM_PREVIEW_DIMENSION
        || viewport.height > MAX_SEAM_PREVIEW_DIMENSION
        || viewport.x.checked_add(viewport.width).is_none()
        || viewport.y.checked_add(viewport.height).is_none()
    {
        return Err(BridgeError::recoverable(
            "invalidViewport",
            "seam preview bounds exceed the supported 4096 pixel viewport",
        ));
    }
    let seam_id = parse_uuid(&seam_id, "invalidSeamId")?;
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_read = project_access
        .read()
        .map_err(|_| crate::project_access::read_failed())?;
    let rendered = stitch_render::preview::render_seam_preview_crop(
        &project_dir,
        seam_id,
        Some((viewport.x, viewport.y, viewport.width, viewport.height)),
    )
    .map_err(|error| BridgeError::new("seamPreviewFailed", error))?;
    Ok(SeamPreviewDescriptor {
        path: rendered.path.to_string_lossy().into_owned(),
        cache_identity: rendered.cache_identity,
        cache_path: rendered.path.to_string_lossy().into_owned(),
        width: rendered.width,
        height: rendered.height,
        viewport: PreviewViewport {
            x: rendered.viewport.0,
            y: rendered.viewport.1,
            width: rendered.viewport.2,
            height: rendered.viewport.3,
        },
        overlap: PreviewViewport {
            x: rendered.overlap.0,
            y: rendered.overlap.1,
            width: rendered.overlap.2,
            height: rendered.overlap.3,
        },
        seam_path: rendered.seam_path,
        floating_masks: rendered
            .floating_masks
            .into_iter()
            .map(Into::into)
            .collect(),
    })
}

/// Derives a bounded overlap crop for a selected join. This is useful when a
/// caller has only the join ID and wants the full-resolution pair viewport.
pub fn request_selected_seam_preview(
    project_dir: String,
    seam_id: String,
) -> Result<SeamPreviewDescriptor, BridgeError> {
    let seam_id = parse_uuid(&seam_id, "invalidSeamId")?;
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_read = project_access
        .read()
        .map_err(|_| crate::project_access::read_failed())?;
    let rendered = stitch_render::preview::render_seam_preview_crop(&project_dir, seam_id, None)
        .map_err(|error| BridgeError::new("seamPreviewFailed", error))?;
    Ok(SeamPreviewDescriptor {
        path: rendered.path.to_string_lossy().into_owned(),
        cache_identity: rendered.cache_identity,
        cache_path: rendered.path.to_string_lossy().into_owned(),
        width: rendered.width,
        height: rendered.height,
        viewport: PreviewViewport {
            x: rendered.viewport.0,
            y: rendered.viewport.1,
            width: rendered.viewport.2,
            height: rendered.viewport.3,
        },
        overlap: PreviewViewport {
            x: rendered.overlap.0,
            y: rendered.overlap.1,
            width: rendered.overlap.2,
            height: rendered.overlap.3,
        },
        seam_path: rendered.seam_path,
        floating_masks: rendered
            .floating_masks
            .into_iter()
            .map(Into::into)
            .collect(),
    })
}

pub fn update_seam(
    project_dir: String,
    seam_id: String,
    adjustment: SeamAdjustment,
) -> Result<SeamUpdateResult, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let seam_id = parse_uuid(&seam_id, "invalidSeamId")?;
    let mut document = load_document(&project_dir)?;
    let existing_override = document
        .stitches
        .iter()
        .find(|stitch| stitch.id == seam_id)
        .is_some_and(|stitch| stitch.manual_override);
    apply_seam_update(
        &mut document,
        seam_id,
        SeamEdit {
            offset_x: adjustment.offset_x,
            offset_y: adjustment.offset_y,
            enabled: adjustment.enabled,
            seam_path: adjustment.seam_path,
            floating_masks: adjustment.floating_masks,
            manual_override: existing_override,
        },
    )?;
    let stitch = document
        .stitches
        .iter()
        .find(|stitch| stitch.id == seam_id)
        .expect("seam update located its stitch");
    let result = SeamUpdateResult {
        seam_id: stitch.id.to_string(),
        enabled: stitch.enabled,
        offset_x: stitch.manual_offset_adjustment.0,
        offset_y: stitch.manual_offset_adjustment.1,
        revision: Uuid::new_v4().to_string(),
    };
    stitch_core::project::save_project(&document, &project_dir)
        .map_err(|error| core_error("projectSaveFailed", error))?;
    Ok(result)
}

/// Applies a seam edit with an explicit rejected-alignment confirmation. This
/// additive API avoids changing the generated FRB signature while making the
/// confirmation durable and auditable in `Stitch.manual_override`.
pub fn update_seam_confirmed(
    project_dir: String,
    seam_id: String,
    adjustment: ConfirmedSeamUpdate,
) -> Result<ConfirmedSeamUpdateResult, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let mut document = load_document(&project_dir)?;
    let seam_id = parse_uuid(&seam_id, "invalidSeamId")?;
    apply_seam_update(
        &mut document,
        seam_id,
        SeamEdit {
            offset_x: adjustment.offset_x,
            offset_y: adjustment.offset_y,
            enabled: adjustment.enabled,
            seam_path: adjustment.seam_path,
            floating_masks: adjustment.floating_masks,
            manual_override: adjustment.manual_override,
        },
    )?;
    let stitch = document
        .stitches
        .iter()
        .find(|stitch| stitch.id == seam_id)
        .expect("seam update located its stitch");
    let result = ConfirmedSeamUpdateResult {
        seam_id: stitch.id.to_string(),
        enabled: stitch.enabled,
        manual_override: stitch.manual_override,
        offset_x: stitch.manual_offset_adjustment.0,
        offset_y: stitch.manual_offset_adjustment.1,
        revision: Uuid::new_v4().to_string(),
    };
    stitch_core::project::save_project(&document, &project_dir)
        .map_err(|error| core_error("projectSaveFailed", error))?;
    Ok(result)
}

struct SeamEdit {
    offset_x: i32,
    offset_y: i32,
    enabled: bool,
    seam_path: Option<Vec<(f64, f64)>>,
    floating_masks: Option<Vec<BridgeMaskRegion>>,
    manual_override: bool,
}

fn apply_seam_update(
    document: &mut ProjectDocument,
    seam_id: Uuid,
    edit: SeamEdit,
) -> Result<(), BridgeError> {
    let SeamEdit {
        offset_x,
        offset_y,
        enabled,
        seam_path,
        floating_masks,
        manual_override,
    } = edit;
    let stitch_index = document
        .stitches
        .iter()
        .position(|stitch| stitch.id == seam_id)
        .ok_or_else(|| BridgeError::recoverable("seamNotFound", "seam not found"))?;
    let (above_source_id, below_source_id, alignment, existing_seam_path) = {
        let stitch = &document.stitches[stitch_index];
        (
            stitch.above_source_id,
            stitch.below_source_id,
            stitch.alignment.clone(),
            stitch.seam_path.clone(),
        )
    };
    let above = document
        .sources
        .iter()
        .find(|source| source.id == above_source_id)
        .ok_or_else(|| BridgeError::recoverable("sourceNotFound", "above source not found"))?;
    let below = document
        .sources
        .iter()
        .find(|source| source.id == below_source_id)
        .ok_or_else(|| BridgeError::recoverable("sourceNotFound", "below source not found"))?;
    let effective_x = alignment.offset_x.saturating_add(offset_x);
    let effective_y = alignment.offset_y.saturating_add(offset_y);
    let effective_overlap = above_source_overlap(
        above.width,
        above.height,
        below.width,
        below.height,
        effective_x,
        effective_y,
    );
    if enabled && alignment.status.is_rejected() && !manual_override {
        return Err(BridgeError::recoverable(
            "rejectedSeamRequiresManualOverride",
            "enabling a rejected alignment requires explicit manualOverride confirmation",
        ));
    }
    if enabled && effective_overlap.is_none() {
        return Err(BridgeError::recoverable(
            "invalidSeamAdjustment",
            "the adjusted join no longer has a source overlap",
        ));
    }
    let next_seam_path = match seam_path {
        Some(path) => {
            validate_manual_seam_path(&path, effective_overlap)
                .map_err(|message| BridgeError::recoverable("invalidSeamPath", message))?;
            Some(path)
        }
        None if !existing_seam_path.is_empty() => Some(
            fit_seam_path_to_overlap(&existing_seam_path, effective_overlap)
                .map_err(|message| BridgeError::recoverable("invalidSeamAdjustment", message))?,
        ),
        None => None,
    };
    let stitch = &mut document.stitches[stitch_index];
    if let Some(path) = next_seam_path {
        stitch.seam_path = path;
    }
    if let Some(masks) = floating_masks {
        let converted: Vec<MaskRegion> = masks.into_iter().map(Into::into).collect();
        if converted.iter().any(|mask| {
            mask.width == 0
                || mask.height == 0
                || mask.x.saturating_add(mask.width) > above.width
                || mask.y.saturating_add(mask.height) > above.height
        }) {
            return Err(BridgeError::recoverable(
                "invalidSeamMasks",
                "manual masks must be inside the above source",
            ));
        }
        stitch.floating_masks = converted;
    }
    // Any valid user seam edit, including a nudge or enable/disable change,
    // opts this join into manual-preservation mode for future analysis.
    stitch.seam_origin = SeamOrigin::Manual;
    stitch.manual_offset_adjustment = (offset_x, offset_y);
    stitch.enabled = enabled;
    stitch.manual_override = enabled && stitch.alignment.status.is_rejected() && manual_override;
    Ok(())
}

/// Re-runs alignment for one adjacent join while retaining any manual seam
/// edits and nudge/mask state through the core merge policy.
pub fn reanalyze_join(
    project_dir: String,
    seam_id: String,
    options: Option<AlignmentOptionsDto>,
) -> Result<ProjectDescriptor, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let mut document = load_document(&project_dir)?;
    let seam_id = parse_uuid(&seam_id, "invalidSeamId")?;
    reanalyze_join_inner(&mut document, &project_dir, seam_id, options, false)
}

/// Discards every user edit on a selected join and regenerates the automatic
/// seam with fresh alignment. The join reverts to [`SeamOrigin::Auto`] and
/// floating-control masks follow the document's current policy.
pub fn reset_seam_to_automatic(
    project_dir: String,
    seam_id: String,
) -> Result<ProjectDescriptor, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let mut document = load_document(&project_dir)?;
    let seam_id = parse_uuid(&seam_id, "invalidSeamId")?;
    reanalyze_join_inner(&mut document, &project_dir, seam_id, None, true)
}

fn reanalyze_join_inner(
    document: &mut ProjectDocument,
    project_dir: &Path,
    seam_id: Uuid,
    options: Option<AlignmentOptionsDto>,
    reset_to_auto: bool,
) -> Result<ProjectDescriptor, BridgeError> {
    let stitch_index = document
        .stitches
        .iter()
        .position(|stitch| stitch.id == seam_id)
        .ok_or_else(|| BridgeError::recoverable("seamNotFound", "seam not found"))?;
    let previous = document.stitches[stitch_index].clone();
    let above_source = document
        .sources
        .iter()
        .find(|source| source.id == previous.above_source_id)
        .ok_or_else(|| BridgeError::recoverable("sourceNotFound", "above source not found"))?;
    let below_source = document
        .sources
        .iter()
        .find(|source| source.id == previous.below_source_id)
        .ok_or_else(|| BridgeError::recoverable("sourceNotFound", "below source not found"))?;
    let above = stitch_formats::decode_image(&project_dir.join(&above_source.local_path))
        .map_err(|error| BridgeError::new("sourceDecodeFailed", error))?;
    let below = stitch_formats::decode_image(&project_dir.join(&below_source.local_path))
        .map_err(|error| BridgeError::new("sourceDecodeFailed", error))?;
    let options = options
        .unwrap_or(AlignmentOptionsDto {
            max_horizontal_shift: None,
            min_overlap_ratio: None,
            confidence_threshold: None,
            pyramid_levels: None,
            enable_floating_detection: None,
        })
        .resolve()?;
    let alignment = stitch_core::alignment::align_pair(&above, &below, &options)
        .map_err(|error| core_error("alignmentFailed", error))?;
    let enabled = alignment.status == AlignmentStatus::Accepted;
    let above_luma = above.to_luma8();
    let below_luma = below.to_luma8();
    let automatic_seam = if enabled {
        stitch_core::seam::compute_auto_seam_path(
            &above_luma,
            &below_luma,
            alignment.offset_y,
            alignment.offset_x,
        )
    } else {
        Vec::new()
    };
    let detected_masks = match document.floating_control_mode {
        FloatingControlMode::PreserveEverything | FloatingControlMode::Manual => Vec::new(),
        _ if enabled && options.enable_floating_detection => {
            let masks = stitch_core::floating::classify_tiles(
                &above_luma,
                &below_luma,
                alignment.offset_y,
                alignment.offset_x,
                32,
            );
            stitch_core::floating::expand_masks_edge_aware(&masks, &above_luma, 32)
        }
        _ => Vec::new(),
    };
    let preserved_previous = if reset_to_auto {
        // Strip manual state so merge_analyzed_stitch regenerates the
        // automatic seam and masks instead of preserving user edits.
        Some(Stitch {
            seam_origin: SeamOrigin::Auto,
            seam_path: Vec::new(),
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            floating_masks: Vec::new(),
            ..previous.clone()
        })
    } else {
        Some(previous.clone())
    };
    let mut replacement = stitch_core::analysis::merge_analyzed_stitch(
        preserved_previous.as_ref(),
        previous.above_source_id,
        previous.below_source_id,
        alignment,
        automatic_seam,
        detected_masks,
    );
    if !reset_to_auto && document.floating_control_mode == FloatingControlMode::Manual {
        replacement.floating_masks = previous.floating_masks.clone();
    }
    stitch_core::analysis::reconcile_manual_stitch_geometry(
        &mut replacement,
        above_source.width,
        above_source.height,
        below_source.width,
        below_source.height,
    );
    document.stitches[stitch_index] = replacement;
    document.rebuild_source_placements();
    stitch_core::project::save_project(document, project_dir)
        .map_err(|error| core_error("projectSaveFailed", error))?;
    descriptor(project_dir, document)
}

pub fn delete_masks_at(
    project_dir: String,
    seam_id: String,
    mask_indices: Vec<usize>,
) -> Result<ProjectDescriptor, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let mut document = load_document(&project_dir)?;
    let seam_id = parse_uuid(&seam_id, "invalidSeamId")?;
    let stitch = document
        .stitches
        .iter_mut()
        .find(|stitch| stitch.id == seam_id)
        .ok_or_else(|| BridgeError::recoverable("seamNotFound", "seam not found"))?;
    let mut sorted = mask_indices;
    sorted.sort_unstable();
    sorted.dedup();
    for &index in sorted.iter().rev() {
        if index >= stitch.floating_masks.len() {
            return Err(BridgeError::recoverable(
                "invalidMaskIndex",
                format!(
                    "mask index {index} is out of bounds ({} masks present)",
                    stitch.floating_masks.len()
                ),
            ));
        }
        stitch.floating_masks.remove(index);
    }
    stitch.seam_origin = stitch_core::types::SeamOrigin::Manual;
    document.rebuild_source_placements();
    stitch_core::project::save_project(&document, &project_dir)
        .map_err(|error| core_error("projectSaveFailed", error))?;
    descriptor(&project_dir, &document)
}

pub fn clear_masks(project_dir: String, seam_id: String) -> Result<ProjectDescriptor, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let mut document = load_document(&project_dir)?;
    let seam_id = parse_uuid(&seam_id, "invalidSeamId")?;
    let stitch = document
        .stitches
        .iter_mut()
        .find(|stitch| stitch.id == seam_id)
        .ok_or_else(|| BridgeError::recoverable("seamNotFound", "seam not found"))?;
    stitch.floating_masks.clear();
    stitch.seam_origin = stitch_core::types::SeamOrigin::Manual;
    document.rebuild_source_placements();
    stitch_core::project::save_project(&document, &project_dir)
        .map_err(|error| core_error("projectSaveFailed", error))?;
    descriptor(&project_dir, &document)
}

pub fn update_annotations(
    project_dir: String,
    annotations_json: String,
) -> Result<ProjectDescriptor, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let mut document = load_document(&project_dir)?;
    let mut annotations: Vec<Annotation> =
        serde_json::from_str(&annotations_json).map_err(|error| {
            BridgeError::recoverable("invalidAnnotations", "annotations JSON is invalid")
                .with_details(error.to_string())
        })?;
    annotations.sort_by_key(|annotation| annotation.z_order);
    document.annotations = annotations;
    stitch_core::project::save_project(&document, &project_dir)
        .map_err(|error| core_error("projectSaveFailed", error))?;
    descriptor(&project_dir, &document)
}

pub fn set_export_settings(
    project_dir: String,
    options: BridgeExportOptions,
) -> Result<ProjectDescriptor, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let (settings, _) = options.resolve()?;
    let project_access = crate::project_access::for_project(&project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let mut document = load_document(&project_dir)?;
    document.export_settings = settings;
    stitch_core::project::save_project(&document, &project_dir)
        .map_err(|error| core_error("projectSaveFailed", error))?;
    descriptor(&project_dir, &document)
}

pub fn export_project(
    project_dir: String,
    destination: String,
    options: BridgeExportOptions,
) -> Result<OperationHandle, BridgeError> {
    let project_dir = PathBuf::from(project_dir);
    let destination = PathBuf::from(destination);
    let (settings, memory_budget_mb) = options.resolve()?;
    {
        let project_access = crate::project_access::for_project(&project_dir)?;
        let _project_read = project_access
            .read()
            .map_err(|_| crate::project_access::read_failed())?;
        load_document(&project_dir)?;
    }
    if destination.as_os_str().is_empty() {
        return Err(BridgeError::recoverable(
            "exportDestinationEmpty",
            "choose an export destination",
        ));
    }

    spawn_operation("export", move |reporter| {
        reporter.check_cancelled()?;
        let project_access = crate::project_access::for_project(&project_dir)?;
        let _project_write = project_access
            .write()
            .map_err(|_| crate::project_access::write_failed())?;
        let mut document = load_document(&project_dir)?;
        document.export_settings = settings;
        stitch_core::project::save_project(&document, &project_dir)
            .map_err(|error| core_error("projectSaveFailed", error))?;
        reporter.emit(
            BridgeOperationState::InProgress,
            0.0,
            "project validated",
            None,
        );
        let render_options = stitch_render::CompositeOptions {
            memory_budget_mb,
            enable_annotations: options.flatten_annotations,
            enable_seams: true,
            enable_floating_removal: document.floating_control_mode
                != FloatingControlMode::PreserveEverything,
            border_width: u32::from(document.export_settings.include_borders),
            ..stitch_render::CompositeOptions::default()
        };
        reporter.check_cancelled()?;
        let render_result = stitch_render::tiled_canvas::render_to_file_with_progress(
            &project_dir,
            &document,
            &destination,
            &render_options,
            |completed_rows, total_rows| {
                if reporter.is_cancelled() {
                    return false;
                }
                let fraction = if total_rows == 0 {
                    0.0
                } else {
                    f64::from(completed_rows) / f64::from(total_rows)
                };
                reporter.emit(
                    BridgeOperationState::InProgress,
                    fraction.clamp(0.0, 1.0),
                    format!("rendered {completed_rows} of {total_rows} rows"),
                    None,
                );
                true
            },
        );
        if let Err(error) = render_result {
            if error == "operationCancelled" {
                return Err(BridgeError::recoverable(
                    "operationCancelled",
                    "operation cancelled",
                ));
            }
            return Err(BridgeError::new("exportRenderFailed", error));
        }
        reporter.emit(
            BridgeOperationState::InProgress,
            1.0,
            "export finalized",
            None,
        );
        // `render_to_file_with_progress` commits the destination atomically
        // before returning. A cancellation racing with that final commit is
        // therefore a successful export, never a cancelled operation after
        // the destination has become visible.
        Ok(())
    })
}

fn analyze_project_worker(
    project_dir: &Path,
    options: &AlignmentOptions,
    reporter: &OperationReporter,
) -> Result<(), BridgeError> {
    let project_access = crate::project_access::for_project(project_dir)?;
    let _project_write = project_access
        .write()
        .map_err(|_| crate::project_access::write_failed())?;
    let mut document = load_document(project_dir)?;
    if document.sources.len() < 2 {
        document.stitches.clear();
        stitch_core::project::save_project(&document, project_dir)
            .map_err(|error| core_error("projectSaveFailed", error))?;
        return Ok(());
    }

    let pair_count = document.sources.len() - 1;
    let previous_stitches = document.stitches.clone();
    let mut stitches = Vec::with_capacity(pair_count);
    for index in 0..pair_count {
        reporter.check_cancelled()?;
        let above_source = &document.sources[index];
        let below_source = &document.sources[index + 1];
        let above = stitch_formats::decode_image(&project_dir.join(&above_source.local_path))
            .map_err(|error| BridgeError::new("sourceDecodeFailed", error))?;
        let below = stitch_formats::decode_image(&project_dir.join(&below_source.local_path))
            .map_err(|error| BridgeError::new("sourceDecodeFailed", error))?;
        let alignment = stitch_core::alignment::align_pair(&above, &below, options)
            .map_err(|error| core_error("alignmentFailed", error))?;
        let enabled = alignment.status == AlignmentStatus::Accepted;
        let above_luma = above.to_luma8();
        let below_luma = below.to_luma8();
        let automatic_seam = if enabled {
            let seam = stitch_core::seam::compute_auto_seam_path(
                &above_luma,
                &below_luma,
                alignment.offset_y,
                alignment.offset_x,
            );
            // The seam solver returns coordinates local to the above source;
            // this is the persisted schema-v3 contract.
            seam
        } else {
            Vec::new()
        };
        let previous = previous_stitches.iter().find(|stitch| {
            stitch.above_source_id == above_source.id && stitch.below_source_id == below_source.id
        });
        let detected_masks = match document.floating_control_mode {
            FloatingControlMode::PreserveEverything | FloatingControlMode::Manual => Vec::new(),
            _ if enabled && options.enable_floating_detection => {
                let masks = stitch_core::floating::classify_tiles(
                    &above_luma,
                    &below_luma,
                    alignment.offset_y,
                    alignment.offset_x,
                    32,
                );
                stitch_core::floating::expand_masks_edge_aware(&masks, &above_luma, 32)
            }
            _ => Vec::new(),
        };
        let mut stitch = stitch_core::analysis::merge_analyzed_stitch(
            previous,
            above_source.id,
            below_source.id,
            alignment,
            automatic_seam,
            detected_masks,
        );
        // Detected masks stay FloatingControl in the stored document; the
        // render-time FloatingMaskPolicy applies KeepOneRepresentative and
        // friends non-destructively, so mode switches need no reanalysis.
        match document.floating_control_mode {
            FloatingControlMode::Manual => {
                if let Some(previous) = previous {
                    stitch.floating_masks = previous.floating_masks.clone();
                }
            }
            FloatingControlMode::KeepOneRepresentative
            | FloatingControlMode::RemoveRepeated
            | FloatingControlMode::PreserveEverything => {}
        }
        stitch_core::analysis::reconcile_manual_stitch_geometry(
            &mut stitch,
            above_source.width,
            above_source.height,
            below_source.width,
            below_source.height,
        );
        stitches.push(stitch);
        reporter.emit(
            BridgeOperationState::InProgress,
            (index + 1) as f64 / pair_count as f64 * 0.9,
            format!("analyzed join {} of {pair_count}", index + 1),
            None,
        );
    }
    document.stitches = stitches;
    document.rebuild_source_placements();
    reporter.check_cancelled()?;
    stitch_core::project::save_project(&document, project_dir)
        .map_err(|error| core_error("projectSaveFailed", error))?;
    let joins_json = serde_json::to_vec_pretty(&document.stitches)
        .map_err(|e| BridgeError::new("serializationFailed", e.to_string()))?;
    stitch_core::project::atomic_write(
        &project_dir.join("analysis").join("joins.json"),
        &joins_json,
    )
    .map_err(|error| core_error("joinsWriteFailed", error))?;
    reporter.emit(
        BridgeOperationState::InProgress,
        0.98,
        format!("analysis saved at {}", Utc::now().to_rfc3339()),
        None,
    );
    Ok(())
}

fn load_document(project_dir: &Path) -> Result<ProjectDocument, BridgeError> {
    stitch_core::project::load_project(project_dir).map_err(project_load_error)
}

fn descriptor(
    project_dir: &Path,
    document: &ProjectDocument,
) -> Result<ProjectDescriptor, BridgeError> {
    let canonical = project_dir
        .canonicalize()
        .unwrap_or_else(|_| project_dir.into());
    let project_id = project_dir
        .file_name()
        .and_then(|name| name.to_str())
        .filter(|name| !name.is_empty())
        .unwrap_or("project")
        .to_owned();
    Ok(ProjectDescriptor {
        project_id,
        project_path: canonical.to_string_lossy().into_owned(),
        source_count: document.sources.len(),
        stitch_count: document.stitches.len(),
        annotation_count: document.annotations.len(),
        canvas_width: document
            .crop
            .map_or_else(|| document.total_canvas_width(), |crop| crop.width),
        canvas_height: document
            .crop
            .map_or_else(|| document.total_canvas_height(), |crop| crop.height),
        schema_version: document.version.clone(),
        engine_version: document.engine_version.clone(),
        composition_mode: match document.composition_mode {
            CompositionMode::SmartVertical => BridgeCompositionMode::SmartVertical,
            CompositionMode::Vertical => BridgeCompositionMode::Vertical,
            CompositionMode::Horizontal => BridgeCompositionMode::Horizontal,
        },
        floating_control_mode: document.floating_control_mode.into(),
        crop: document.crop.map(Into::into),
        sources: document
            .sources
            .iter()
            .map(|source| {
                let thumbnail_path =
                    stitch_core::project::source_thumbnail_path(project_dir, source);
                SourceDescriptor {
                    source_id: source.id.to_string(),
                    thumbnail_path: thumbnail_path
                        .canonicalize()
                        .unwrap_or(thumbnail_path)
                        .to_string_lossy()
                        .into_owned(),
                    width: source.width,
                    height: source.height,
                    original_reference: source.original_reference.clone(),
                    source_platform: source.source_platform.clone(),
                }
            })
            .collect(),
        joins: document
            .stitches
            .iter()
            .map(|stitch| JoinDescriptor {
                join_id: stitch.id.to_string(),
                above_source_id: stitch.above_source_id.to_string(),
                below_source_id: stitch.below_source_id.to_string(),
                status: stitch.alignment.status.into(),
                enabled: stitch.enabled,
                confidence: stitch.alignment.confidence,
                offset_x: stitch.alignment.offset_x,
                offset_y: stitch.alignment.offset_y,
                manual_offset_x: stitch.manual_offset_adjustment.0,
                manual_offset_y: stitch.manual_offset_adjustment.1,
                floating_masks: stitch
                    .floating_masks
                    .clone()
                    .into_iter()
                    .map(Into::into)
                    .collect(),
                seam_origin: match stitch.seam_origin {
                    stitch_core::types::SeamOrigin::Auto => "auto".into(),
                    stitch_core::types::SeamOrigin::Manual => "manual".into(),
                },
            })
            .collect(),
        annotations_json: serde_json::to_string(&document.annotations)
            .unwrap_or_else(|_| "[]".to_owned()),
        export_settings: Some(BridgeExportSettingsDescriptor {
            format: match document.export_settings.format {
                ExportFormat::Png => BridgeExportFormat::Png,
                ExportFormat::Jpeg(_) => BridgeExportFormat::Jpeg,
                ExportFormat::Pdf => BridgeExportFormat::Pdf,
                ExportFormat::SlicedPng => BridgeExportFormat::SlicedPng,
            },
            quality: Some(document.export_settings.quality.unwrap_or(92)),
            include_borders: document.export_settings.include_borders,
            max_dimension: document.export_settings.max_dimension,
            slice_height: document.export_settings.slice_height,
        }),
    })
}

fn parse_uuid(value: &str, code: &str) -> Result<Uuid, BridgeError> {
    Uuid::parse_str(value).map_err(|_| BridgeError::recoverable(code, "identifier is not a UUID"))
}

fn core_error(code: &str, error: impl std::fmt::Display) -> BridgeError {
    BridgeError::new(code, error.to_string())
}

fn project_load_error(error: stitch_core::StitchError) -> BridgeError {
    match error {
        error @ stitch_core::StitchError::UnsupportedProjectVersion { .. } => {
            BridgeError::new("projectSchemaTooNew", error.to_string())
        }
        error @ stitch_core::StitchError::ProjectFileMissing(_) => {
            BridgeError::recoverable("projectPrimaryMissing", error.to_string())
        }
        error @ (stitch_core::StitchError::Serialization(_)
        | stitch_core::StitchError::InvalidProject(_)) => {
            BridgeError::recoverable("projectPrimaryCorrupt", error.to_string())
        }
        error => core_error("projectLoadFailed", error),
    }
}

fn project_recovery_error(error: stitch_core::StitchError) -> BridgeError {
    match error {
        error @ stitch_core::StitchError::UnsupportedProjectVersion { .. } => {
            BridgeError::new("projectSchemaTooNew", error.to_string())
        }
        error => core_error("projectRecoveryFailed", error),
    }
}

fn grouping_mime_type(path: &Path) -> Result<&'static str, BridgeError> {
    match path
        .extension()
        .and_then(|extension| extension.to_str())
        .map(str::to_ascii_lowercase)
        .as_deref()
    {
        Some("png") => Ok("image/png"),
        Some("jpg" | "jpeg") => Ok("image/jpeg"),
        _ => Err(BridgeError::recoverable(
            "unsupportedGroupingImage",
            "screenshot grouping supports PNG and JPEG sources",
        )),
    }
}

fn grouping_descriptor(
    grouped: stitch_core::grouping::GroupingResult,
    source_ids: &[String],
) -> Result<GroupingResultDescriptor, BridgeError> {
    let source_id = |index: usize| {
        source_ids.get(index).cloned().ok_or_else(|| {
            BridgeError::new(
                "groupingResultInvalid",
                "the grouping engine returned an invalid source index",
            )
        })
    };
    let evidence = |item: stitch_core::grouping::PairEvidence| {
        Ok(GroupingPairEvidenceDescriptor {
            above_source_id: source_id(item.above_index)?,
            below_source_id: source_id(item.below_index)?,
            time_score: item.time_score,
            dimension_score: item.dimension_score,
            screenshot_prior: item.screenshot_prior,
            color_similarity: item.color_similarity,
            edge_overlap_score: item.edge_overlap_score,
            visual_score: item.visual_score,
            combined_score: item.combined_score,
            alignment: item.alignment.map(|alignment| GroupingAlignmentDescriptor {
                offset_x: alignment.offset_x,
                offset_y: alignment.offset_y,
                confidence: alignment.confidence,
                ambiguity: alignment.ambiguity,
                overlap_height: alignment.overlap_height,
                status: alignment.status.into(),
            }),
            decision: item.decision.into(),
            detail: item.detail,
        })
    };

    Ok(GroupingResultDescriptor {
        groups: grouped
            .groups
            .into_iter()
            .map(|group| {
                Ok(ScreenshotGroupDescriptor {
                    source_ids: group
                        .source_indices
                        .into_iter()
                        .map(&source_id)
                        .collect::<Result<Vec<_>, BridgeError>>()?,
                    confidence: group.confidence,
                })
            })
            .collect::<Result<Vec<_>, BridgeError>>()?,
        ungrouped_source_ids: grouped
            .ungrouped
            .into_iter()
            .map(&source_id)
            .collect::<Result<Vec<_>, BridgeError>>()?,
        pair_evidence: grouped
            .pair_evidence
            .into_iter()
            .map(&evidence)
            .collect::<Result<Vec<_>, BridgeError>>()?,
        rejected_alternatives: grouped
            .rejected_alternatives
            .into_iter()
            .map(evidence)
            .collect::<Result<Vec<_>, BridgeError>>()?,
    })
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;
    use std::time::{Duration, Instant};

    use super::*;
    use crate::operation::{
        cancel_operation, forget_operation, poll_operation, take_operation_result,
        BridgeProgressEvent,
    };
    use stitch_core::types::{AlignmentResult, AlignmentStatus, SourceAsset, Stitch};

    fn source(platform: &str) -> CreateProjectSource {
        CreateProjectSource {
            local_path: "missing.png".into(),
            original_reference: None,
            captured_at_utc: None,
            source_platform: platform.into(),
        }
    }

    fn synthetic_project(source_count: usize, width: u32, height: u32) -> tempfile::TempDir {
        let directory = tempfile::tempdir().expect("temporary directory");
        let sources_dir = directory.path().join("sources");
        fs::create_dir_all(&sources_dir).expect("sources directory");
        let mut document = ProjectDocument::empty();
        document.composition_mode = CompositionMode::Vertical;
        for index in 0..source_count {
            let file_name = format!("source-{index:02}.png");
            let path = sources_dir.join(&file_name);
            let image = image::RgbaImage::from_fn(width, height, |x, y| {
                let value = x
                    .wrapping_mul(31)
                    .wrapping_add(y.wrapping_mul(17))
                    .wrapping_add((index as u32).wrapping_mul(53));
                image::Rgba([
                    (value & 0xff) as u8,
                    ((value >> 3) & 0xff) as u8,
                    ((value >> 7) & 0xff) as u8,
                    255,
                ])
            });
            image.save(&path).expect("synthetic source should save");
            document.sources.push(SourceAsset {
                id: Uuid::from_u128((index + 1) as u128),
                content_hash: format!("sha256:{:064x}", index + 1),
                local_path: format!("sources/{file_name}"),
                original_reference: None,
                captured_at_utc: None,
                width,
                height,
                orientation: 1,
                mime_type: "image/png".into(),
                source_platform: "test".into(),
            });
        }
        document.rebuild_source_placements();
        stitch_core::project::save_project(&document, directory.path())
            .expect("synthetic project should save");
        directory
    }

    fn replace_primary_with_incompatible_future_schema(
        project_dir: &Path,
    ) -> (String, Vec<u8>, Vec<u8>) {
        let primary_path = project_dir.join("project.json");
        let recovery_path = project_dir.join("project.json.recovery");
        let mut value: serde_json::Value =
            serde_json::from_slice(&fs::read(&primary_path).expect("current project bytes"))
                .expect("current project JSON");
        let future_version =
            (stitch_core::PROJECT_SCHEMA_VERSION.parse::<u32>().unwrap() + 1).to_string();
        value["version"] = future_version.clone().into();
        value["sources"] = serde_json::json!({"futureShape": []});
        let primary_bytes = serde_json::to_vec_pretty(&value).expect("future project JSON");
        let recovery_bytes = fs::read(&recovery_path).expect("recovery bytes");
        fs::write(primary_path, &primary_bytes).expect("future primary");
        (future_version, primary_bytes, recovery_bytes)
    }

    fn assert_no_temporary_outputs(root: &Path) {
        fn visit(path: &Path) {
            for entry in fs::read_dir(path).expect("read temporary project") {
                let entry = entry.expect("temporary project entry");
                let path = entry.path();
                let name = path
                    .file_name()
                    .and_then(|name| name.to_str())
                    .unwrap_or("");
                assert!(
                    !name.contains(".tmp")
                        && !name.contains(".tmpdir")
                        && !name.starts_with(".project-write-"),
                    "temporary output left behind: {}",
                    path.display()
                );
                if path.is_dir() {
                    visit(&path);
                }
            }
        }
        visit(root);
    }

    fn poll_until_cancelled<F>(operation_id: &str, mut cancel_when: F) -> Vec<BridgeProgressEvent>
    where
        F: FnMut(&BridgeProgressEvent) -> bool,
    {
        let started = Instant::now();
        let mut events_seen = Vec::new();
        let mut cancel_sent = false;
        loop {
            let events = poll_operation(operation_id.to_owned()).expect("operation events");
            for event in events {
                if !cancel_sent && cancel_when(&event) {
                    cancel_operation(operation_id.to_owned()).expect("operation cancellation");
                    cancel_sent = true;
                }
                let terminal = matches!(
                    event.state,
                    BridgeOperationState::Completed
                        | BridgeOperationState::Failed
                        | BridgeOperationState::Cancelled
                );
                events_seen.push(event);
                if terminal {
                    assert!(
                        cancel_sent,
                        "operation reached terminal state before cancellation"
                    );
                    return events_seen;
                }
            }
            assert!(
                started.elapsed() < Duration::from_secs(90),
                "operation did not reach a terminal state"
            );
            std::thread::sleep(Duration::from_millis(5));
        }
    }

    fn wait_until_completed(operation_id: &str) {
        let started = Instant::now();
        loop {
            let events = poll_operation(operation_id.to_owned()).expect("operation events");
            for event in events {
                match event.state {
                    BridgeOperationState::Completed => return,
                    BridgeOperationState::Failed | BridgeOperationState::Cancelled => {
                        panic!("operation ended unexpectedly: {:?}", event.error)
                    }
                    BridgeOperationState::Pending | BridgeOperationState::InProgress => {}
                }
            }
            assert!(
                started.elapsed() < Duration::from_secs(90),
                "operation did not complete"
            );
            std::thread::sleep(Duration::from_millis(5));
        }
    }

    #[test]
    fn android_referenced_projects_are_rejected_before_ingestion() {
        let error = create_project(
            "unused".into(),
            CreateProjectRequest {
                sources: vec![source("android")],
                composition_mode: BridgeCompositionMode::SmartVertical,
                copy_sources_into_project: false,
            },
        )
        .unwrap_err();
        assert_eq!(error.code, "androidManagedCopiesRequired");
        assert!(error.recoverable);
    }

    #[test]
    fn invalid_capture_time_is_rejected_before_ingestion() {
        let mut input = source("linux");
        input.captured_at_utc = Some("not-a-timestamp".into());
        let error = create_project(
            "unused".into(),
            CreateProjectRequest {
                sources: vec![input],
                composition_mode: BridgeCompositionMode::Vertical,
                copy_sources_into_project: true,
            },
        )
        .unwrap_err();
        assert_eq!(error.code, "invalidCaptureTime");
    }

    #[test]
    fn load_maps_future_schema_to_a_distinct_nonrecoverable_error() {
        let directory = synthetic_project(1, 16, 16);
        let (future_version, _, _) =
            replace_primary_with_incompatible_future_schema(directory.path());

        let error = load_project(directory.path().to_string_lossy().into_owned()).unwrap_err();

        assert_eq!(error.code, "projectSchemaTooNew");
        assert!(!error.recoverable);
        assert!(error.message.contains(&future_version));
    }

    #[test]
    fn load_maps_missing_primary_to_an_explicit_recoverable_error() {
        let directory = tempfile::tempdir().expect("temporary directory");

        let error = load_project(directory.path().to_string_lossy().into_owned()).unwrap_err();

        assert_eq!(
            (error.code.as_str(), error.recoverable),
            ("projectPrimaryMissing", true)
        );
    }

    #[test]
    fn load_maps_corrupt_primary_to_an_explicit_recoverable_error() {
        let directory = synthetic_project(1, 16, 16);
        fs::write(directory.path().join("project.json"), b"not project JSON")
            .expect("corrupt primary");

        let error = load_project(directory.path().to_string_lossy().into_owned()).unwrap_err();

        assert_eq!(
            (error.code.as_str(), error.recoverable),
            ("projectPrimaryCorrupt", true)
        );
    }

    #[test]
    fn recover_preserves_future_primary_and_recovery_bytes() {
        let directory = synthetic_project(1, 16, 16);
        let (_, primary_bytes, recovery_bytes) =
            replace_primary_with_incompatible_future_schema(directory.path());
        let primary_path = directory.path().join("project.json");
        let recovery_path = directory.path().join("project.json.recovery");

        let error = recover_project(directory.path().to_string_lossy().into_owned()).unwrap_err();

        assert_eq!(
            (error.code.as_str(), error.recoverable),
            ("projectSchemaTooNew", false)
        );
        assert_eq!(
            (
                fs::read(primary_path).unwrap(),
                fs::read(recovery_path).unwrap()
            ),
            (primary_bytes, recovery_bytes)
        );
    }

    #[test]
    fn grouping_rejects_duplicate_opaque_source_ids_before_spawning() {
        let asset = GroupingAssetInput {
            source_id: "duplicate".into(),
            local_path: "missing.png".into(),
            captured_at_utc: None,
            source_platform: "test".into(),
        };
        let error =
            group_assets(vec![asset.clone(), asset]).expect_err("duplicate IDs must be rejected");

        assert_eq!(error.code, "invalidGroupingAsset");
    }

    #[test]
    fn grouping_operation_returns_source_id_based_json_result() {
        let directory = tempfile::tempdir().expect("grouping directory");
        let first = directory.path().join("first.png");
        let second = directory.path().join("second.png");
        image::GrayImage::from_fn(64, 96, |x, y| {
            image::Luma([((x * 17 + y * 31) % 251) as u8])
        })
        .save(&first)
        .expect("first screenshot");
        image::GrayImage::from_fn(64, 96, |x, y| {
            image::Luma([((x * 7 + y * 13 + 19) % 251) as u8])
        })
        .save(&second)
        .expect("second screenshot");

        let handle = group_assets(vec![
            GroupingAssetInput {
                source_id: "asset-a".into(),
                local_path: first.to_string_lossy().into_owned(),
                captured_at_utc: Some("2026-07-27T12:00:00Z".into()),
                source_platform: "test".into(),
            },
            GroupingAssetInput {
                source_id: "asset-b".into(),
                local_path: second.to_string_lossy().into_owned(),
                captured_at_utc: Some("2026-07-27T12:00:02Z".into()),
                source_platform: "test".into(),
            },
        ])
        .expect("grouping operation");
        wait_until_completed(&handle.operation_id);
        let encoded = take_operation_result(handle.operation_id.clone())
            .expect("grouping result read")
            .expect("grouping result");
        let result: GroupingResultDescriptor =
            serde_json::from_str(&encoded).expect("grouping result JSON");
        forget_operation(handle.operation_id).expect("operation cleanup");

        let returned: HashSet<String> = result
            .groups
            .iter()
            .flat_map(|group| group.source_ids.iter().cloned())
            .chain(result.ungrouped_source_ids.iter().cloned())
            .collect();
        assert_eq!(
            returned,
            HashSet::from(["asset-a".into(), "asset-b".into()])
        );
        assert!(result.pair_evidence.iter().all(|evidence| {
            returned.contains(&evidence.above_source_id)
                && returned.contains(&evidence.below_source_id)
        }));
    }

    #[test]
    fn video_selection_returns_opaque_frame_ids_without_pixel_payloads() {
        let directory = tempfile::tempdir().expect("video frame directory");
        let document = image::GrayImage::from_fn(64, 256, |x, y| {
            image::Luma([((x * 17 + y * 31 + (y / 11) * 47) % 251) as u8])
        });
        let mut frames = Vec::new();
        for (index, top) in [0_u32, 40, 80].into_iter().enumerate() {
            let path = directory.path().join(format!("frame-{index}.png"));
            image::imageops::crop_imm(&document, 0, top, 64, 128)
                .to_image()
                .save(&path)
                .expect("video frame");
            frames.push(VideoFrameInput {
                frame_id: format!("opaque-{index}"),
                local_path: path.to_string_lossy().into_owned(),
                timestamp_ms: index as u64 * 400,
            });
        }

        let handle = select_video_keyframes(frames).expect("video selection operation");
        wait_until_completed(&handle.operation_id);
        let encoded = take_operation_result(handle.operation_id.clone())
            .expect("video result read")
            .expect("video result");
        let result: serde_json::Value = serde_json::from_str(&encoded).expect("video result JSON");
        forget_operation(handle.operation_id).expect("operation cleanup");

        assert_eq!(result["inputFrameCount"], 3);
        let selected = result["selectedFrameIds"]
            .as_array()
            .expect("selected frame IDs");
        assert!(!selected.is_empty());
        assert!(selected
            .iter()
            .all(|id| id.as_str().is_some_and(|id| id.starts_with("opaque-"))));
        assert!(!encoded.contains(directory.path().to_string_lossy().as_ref()));
    }

    #[test]
    fn video_selection_rejects_duplicate_frame_ids_before_spawning() {
        let frames = vec![
            VideoFrameInput {
                frame_id: "duplicate".into(),
                local_path: "first.png".into(),
                timestamp_ms: 0,
            },
            VideoFrameInput {
                frame_id: "duplicate".into(),
                local_path: "second.png".into(),
                timestamp_ms: 100,
            },
        ];
        let error = select_video_keyframes(frames).expect_err("duplicate IDs must fail");
        assert_eq!(error.code, "invalidVideoFrame");
    }

    #[test]
    fn video_selection_rejects_non_increasing_timestamps_before_spawning() {
        let frames = vec![
            VideoFrameInput {
                frame_id: "first".into(),
                local_path: "first.png".into(),
                timestamp_ms: 100,
            },
            VideoFrameInput {
                frame_id: "second".into(),
                local_path: "second.png".into(),
                timestamp_ms: 100,
            },
        ];
        let error = select_video_keyframes(frames).expect_err("timestamps must increase");
        assert_eq!(error.code, "invalidVideoTimestamp");
    }

    #[test]
    fn append_sources_rejects_android_references_before_loading_project() {
        let error =
            add_project_sources("unused".into(), vec![source("android")], false).unwrap_err();
        assert_eq!(error.code, "androidManagedCopiesRequired");
        assert!(error.recoverable);
    }

    #[test]
    fn append_sources_updates_descriptor_without_dropping_existing_project() {
        let directory = tempfile::tempdir().expect("temporary directory");
        let first_path = directory.path().join("first.png");
        let second_path = directory.path().join("second.png");
        image::RgbaImage::from_pixel(24, 24, image::Rgba([1, 2, 3, 255]))
            .save(&first_path)
            .unwrap();
        image::RgbaImage::from_pixel(24, 16, image::Rgba([4, 5, 6, 255]))
            .save(&second_path)
            .unwrap();
        let project_dir = directory.path().join("project");
        let project_path = project_dir.to_string_lossy().into_owned();
        let created = create_project(
            project_path.clone(),
            CreateProjectRequest {
                sources: vec![CreateProjectSource {
                    local_path: first_path.to_string_lossy().into_owned(),
                    original_reference: None,
                    captured_at_utc: None,
                    source_platform: "linux".into(),
                }],
                composition_mode: BridgeCompositionMode::Horizontal,
                copy_sources_into_project: true,
            },
        )
        .unwrap();
        let appended = add_project_sources(
            project_path,
            vec![CreateProjectSource {
                local_path: second_path.to_string_lossy().into_owned(),
                original_reference: Some("drop://second".into()),
                captured_at_utc: None,
                source_platform: "linux".into(),
            }],
            true,
        )
        .unwrap();

        assert_eq!(created.source_count, 1);
        assert_eq!(appended.source_count, 2);
        assert_eq!(appended.composition_mode, BridgeCompositionMode::Horizontal);
        assert_eq!(
            appended.sources[1].original_reference.as_deref(),
            Some("drop://second")
        );
        assert_eq!(appended.sources[1].source_platform, "linux");
        let loaded = stitch_core::project::load_project(&project_dir).unwrap();
        assert_eq!(loaded.sources.len(), 2);
        assert_eq!(
            loaded.sources[1].original_reference.as_deref(),
            Some("drop://second")
        );
    }

    #[test]
    fn saved_project_reorder_uses_stable_ids_and_round_trips_in_descriptor() {
        let directory = synthetic_project(3, 24, 32);
        let project_path = directory.path().to_string_lossy().into_owned();
        let ordered_ids = vec![
            Uuid::from_u128(3).to_string(),
            Uuid::from_u128(1).to_string(),
            Uuid::from_u128(2).to_string(),
        ];

        let descriptor = reorder_project_sources(project_path.clone(), ordered_ids.clone())
            .expect("stable source-ID permutation should save");
        assert_eq!(
            descriptor
                .sources
                .iter()
                .map(|source| source.source_id.clone())
                .collect::<Vec<_>>(),
            ordered_ids
        );
        assert!(descriptor
            .sources
            .iter()
            .all(|source| source.width == 24 && source.height == 32));

        let loaded = load_project(project_path).expect("reordered project should reload");
        assert_eq!(
            loaded
                .sources
                .iter()
                .map(|source| source.source_id.clone())
                .collect::<Vec<_>>(),
            ordered_ids
        );
    }

    #[test]
    fn saved_project_reorder_rejects_duplicate_or_unknown_ids_without_mutation() {
        let directory = synthetic_project(3, 24, 32);
        let project_path = directory.path().to_string_lossy().into_owned();
        let original = stitch_core::project::load_project(directory.path()).unwrap();

        let duplicate = Uuid::from_u128(1).to_string();
        let error = reorder_project_sources(
            project_path.clone(),
            vec![duplicate.clone(), duplicate, Uuid::from_u128(3).to_string()],
        )
        .unwrap_err();
        assert_eq!(error.code, "invalidSourceOrder");

        let error = reorder_project_sources(
            project_path,
            vec![
                Uuid::from_u128(1).to_string(),
                Uuid::new_v4().to_string(),
                Uuid::from_u128(3).to_string(),
            ],
        )
        .unwrap_err();
        assert_eq!(error.code, "sourceNotFound");

        let loaded = stitch_core::project::load_project(directory.path()).unwrap();
        assert_eq!(
            loaded
                .sources
                .iter()
                .map(|source| source.id)
                .collect::<Vec<_>>(),
            original
                .sources
                .iter()
                .map(|source| source.id)
                .collect::<Vec<_>>()
        );
    }

    #[test]
    fn oversized_seam_preview_is_rejected_without_rendering() {
        let error = request_seam_preview(
            "unused".into(),
            Uuid::new_v4().to_string(),
            PreviewViewport {
                x: 0,
                y: 0,
                width: MAX_SEAM_PREVIEW_DIMENSION + 1,
                height: 1,
            },
        )
        .unwrap_err();
        assert_eq!(error.code, "invalidViewport");
    }

    #[test]
    fn floating_control_mode_round_trips_through_project_json() {
        let directory = tempfile::tempdir().expect("temporary directory");
        let mut document = ProjectDocument::empty();
        document.sources.push(SourceAsset {
            id: Uuid::new_v4(),
            content_hash: format!("sha256:{}", "a".repeat(64)),
            local_path: "sources/source.png".into(),
            original_reference: None,
            captured_at_utc: None,
            width: 1,
            height: 1,
            orientation: 1,
            mime_type: "image/png".into(),
            source_platform: "test".into(),
        });
        stitch_core::project::save_project(&document, directory.path())
            .expect("empty project should save");

        let descriptor = set_floating_control_mode(
            directory.path().to_string_lossy().into_owned(),
            BridgeFloatingControlMode::KeepOneRepresentative,
        )
        .expect("mode update should save");
        assert_eq!(
            descriptor.project_path,
            directory.path().canonicalize().unwrap().to_string_lossy()
        );
        let loaded = stitch_core::project::load_project(directory.path()).expect("project loads");
        assert_eq!(
            loaded.floating_control_mode,
            FloatingControlMode::KeepOneRepresentative
        );
    }

    #[test]
    fn keep_one_representative_reanalysis_does_not_rewrite_stored_masks() {
        let directory = synthetic_project(2, 64, 128);
        let project_path = directory.path().to_string_lossy().into_owned();
        let mut document =
            stitch_core::project::load_project(directory.path()).expect("project loads");
        document.floating_control_mode = FloatingControlMode::KeepOneRepresentative;
        let stitch_id = Uuid::new_v4();
        document.stitches.push(Stitch {
            id: stitch_id,
            above_source_id: document.sources[0].id,
            below_source_id: document.sources[1].id,
            alignment: AlignmentResult {
                offset_y: 96,
                offset_x: 0,
                confidence: 0.9,
                ambiguity: 0.1,
                overlap_height: 32,
                content_coverage: 0.8,
                fixed_overlay_coverage: 0.0,
                status: AlignmentStatus::Accepted,
            },
            seam_path: vec![(0.0, 100.0), (63.0, 100.0)],
            seam_origin: SeamOrigin::Manual,
            floating_masks: vec![MaskRegion {
                x: 4,
                y: 80,
                width: 8,
                height: 8,
                mask_type: MaskType::FloatingControl,
            }],
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: true,
        });
        stitch_core::project::save_project(&document, directory.path())
            .expect("project should save");

        reanalyze_join(project_path, stitch_id.to_string(), None).expect("reanalysis succeeds");

        let reanalyzed =
            stitch_core::project::load_project(directory.path()).expect("project reloads");
        let masks = &reanalyzed.stitches[0].floating_masks;
        assert_eq!(masks.len(), 1);
        assert_eq!(masks[0].mask_type, MaskType::FloatingControl);
    }

    #[test]
    fn reset_seam_reverts_a_manual_join_to_the_fresh_automatic_seam() {
        let directory = synthetic_project(2, 4, 4);
        let project_path = directory.path().to_string_lossy().into_owned();
        let mut document =
            stitch_core::project::load_project(directory.path()).expect("project loads");
        let stitch_id = Uuid::new_v4();
        document.stitches.push(Stitch {
            id: stitch_id,
            above_source_id: document.sources[0].id,
            below_source_id: document.sources[1].id,
            alignment: AlignmentResult {
                offset_y: 2,
                offset_x: 0,
                confidence: 0.6,
                ambiguity: 0.2,
                overlap_height: 2,
                content_coverage: 0.5,
                fixed_overlay_coverage: 0.0,
                status: AlignmentStatus::Accepted,
            },
            seam_path: vec![(0.0, 2.5), (3.0, 2.5)],
            seam_origin: SeamOrigin::Manual,
            floating_masks: vec![MaskRegion {
                x: 0,
                y: 2,
                width: 1,
                height: 1,
                mask_type: MaskType::FloatingControl,
            }],
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: true,
        });
        stitch_core::project::save_project(&document, directory.path())
            .expect("project should save");

        reset_seam_to_automatic(project_path, stitch_id.to_string()).expect("reset succeeds");

        let reset = stitch_core::project::load_project(directory.path()).expect("project reloads");
        let stitch = &reset.stitches[0];
        assert_eq!(stitch.seam_origin, SeamOrigin::Auto);
        assert_eq!(stitch.manual_offset_adjustment, (0, 0));
        assert!(!stitch.manual_override);
    }

    #[test]
    fn crop_round_trips_and_invalid_bounds_are_rejected() {
        let directory = tempfile::tempdir().expect("temporary directory");
        let mut document = ProjectDocument::empty();
        document.sources.push(SourceAsset {
            id: Uuid::new_v4(),
            content_hash: format!("sha256:{}", "a".repeat(64)),
            local_path: "sources/source.png".into(),
            original_reference: None,
            captured_at_utc: None,
            width: 100,
            height: 80,
            orientation: 1,
            mime_type: "image/png".into(),
            source_platform: "test".into(),
        });
        document.rebuild_source_placements();
        stitch_core::project::save_project(&document, directory.path())
            .expect("project should save");

        let descriptor = update_crop(
            directory.path().to_string_lossy().into_owned(),
            Some(BridgeCropRect {
                x: 10,
                y: 8,
                width: 60,
                height: 40,
            }),
        )
        .expect("crop should save");
        let crop = descriptor.crop.expect("descriptor should expose crop");
        assert_eq!((crop.x, crop.y, crop.width, crop.height), (10, 8, 60, 40));

        let error = update_crop(
            directory.path().to_string_lossy().into_owned(),
            Some(BridgeCropRect {
                x: 90,
                y: 0,
                width: 20,
                height: 20,
            }),
        )
        .unwrap_err();
        assert_eq!(error.code, "invalidCrop");
    }

    #[test]
    fn seam_nudge_marks_join_manual_for_reanalysis() {
        let directory = tempfile::tempdir().expect("temporary directory");
        let above_id = Uuid::new_v4();
        let below_id = Uuid::new_v4();
        let mut document = ProjectDocument::empty();
        document.sources = vec![
            SourceAsset {
                id: above_id,
                content_hash: format!("sha256:{}", "b".repeat(64)),
                local_path: "sources/above.png".into(),
                original_reference: None,
                captured_at_utc: None,
                width: 10,
                height: 10,
                orientation: 1,
                mime_type: "image/png".into(),
                source_platform: "test".into(),
            },
            SourceAsset {
                id: below_id,
                content_hash: format!("sha256:{}", "c".repeat(64)),
                local_path: "sources/below.png".into(),
                original_reference: None,
                captured_at_utc: None,
                width: 10,
                height: 10,
                orientation: 1,
                mime_type: "image/png".into(),
                source_platform: "test".into(),
            },
        ];
        let stitch_id = Uuid::new_v4();
        document.stitches.push(Stitch {
            id: stitch_id,
            above_source_id: above_id,
            below_source_id: below_id,
            alignment: AlignmentResult {
                offset_y: 5,
                offset_x: 0,
                confidence: 0.9,
                ambiguity: 0.1,
                overlap_height: 5,
                content_coverage: 0.8,
                fixed_overlay_coverage: 0.0,
                status: AlignmentStatus::Accepted,
            },
            seam_path: vec![(0.0, 6.0), (9.0, 6.0)],
            seam_origin: SeamOrigin::Auto,
            floating_masks: Vec::new(),
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: true,
        });
        stitch_core::project::save_project(&document, directory.path())
            .expect("project should save");

        update_seam(
            directory.path().to_string_lossy().into_owned(),
            stitch_id.to_string(),
            SeamAdjustment {
                offset_x: 2,
                offset_y: -1,
                enabled: true,
                seam_path: None,
                floating_masks: None,
            },
        )
        .expect("seam nudge should save");

        let loaded = stitch_core::project::load_project(directory.path()).expect("project loads");
        assert_eq!(loaded.stitches[0].seam_origin, SeamOrigin::Manual);
        assert_eq!(loaded.stitches[0].manual_offset_adjustment, (2, -1));
        assert_eq!(loaded.stitches[0].seam_path, vec![(2.0, 6.0), (9.0, 6.0)]);
    }

    #[test]
    fn rejected_join_requires_explicit_override_and_round_trips() {
        let directory = tempfile::tempdir().expect("temporary directory");
        let above_id = Uuid::new_v4();
        let below_id = Uuid::new_v4();
        let mut document = ProjectDocument::empty();
        document.sources = vec![
            SourceAsset {
                id: above_id,
                content_hash: format!("sha256:{}", "d".repeat(64)),
                local_path: "sources/above.png".into(),
                original_reference: None,
                captured_at_utc: None,
                width: 10,
                height: 10,
                orientation: 1,
                mime_type: "image/png".into(),
                source_platform: "test".into(),
            },
            SourceAsset {
                id: below_id,
                content_hash: format!("sha256:{}", "e".repeat(64)),
                local_path: "sources/below.png".into(),
                original_reference: None,
                captured_at_utc: None,
                width: 10,
                height: 10,
                orientation: 1,
                mime_type: "image/png".into(),
                source_platform: "test".into(),
            },
        ];
        let stitch_id = Uuid::new_v4();
        document.stitches.push(Stitch {
            id: stitch_id,
            above_source_id: above_id,
            below_source_id: below_id,
            alignment: AlignmentResult {
                offset_y: 2,
                offset_x: 0,
                confidence: 0.1,
                ambiguity: 0.9,
                overlap_height: 8,
                content_coverage: 0.2,
                fixed_overlay_coverage: 0.0,
                status: AlignmentStatus::RejectedAmbiguous,
            },
            seam_path: Vec::new(),
            seam_origin: SeamOrigin::Auto,
            floating_masks: Vec::new(),
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: false,
        });
        stitch_core::project::save_project(&document, directory.path())
            .expect("rejected project should save while disabled");
        let path = directory.path().to_string_lossy().into_owned();
        let error = update_seam(
            path.clone(),
            stitch_id.to_string(),
            SeamAdjustment {
                offset_x: 0,
                offset_y: 0,
                enabled: true,
                seam_path: Some(vec![(0.0, 4.0), (9.0, 4.0)]),
                floating_masks: None,
            },
        )
        .unwrap_err();
        assert_eq!(error.code, "rejectedSeamRequiresManualOverride");

        update_seam_confirmed(
            path,
            stitch_id.to_string(),
            ConfirmedSeamUpdate {
                offset_x: 0,
                offset_y: 0,
                enabled: true,
                seam_path: Some(vec![(0.0, 4.0), (9.0, 4.0)]),
                floating_masks: None,
                manual_override: true,
            },
        )
        .expect("explicit rejected override should save");
        let loaded = stitch_core::project::load_project(directory.path()).unwrap();
        assert!(loaded.stitches[0].enabled);
        assert!(loaded.stitches[0].manual_override);
    }

    #[test]
    fn selected_seam_preview_is_pair_focused_and_revisioned() {
        let directory = synthetic_project(2, 32, 100);
        let mut document = stitch_core::project::load_project(directory.path()).unwrap();
        let above = document.sources[0].id;
        let below = document.sources[1].id;
        let stitch_id = Uuid::new_v4();
        document.stitches.push(Stitch {
            id: stitch_id,
            above_source_id: above,
            below_source_id: below,
            alignment: AlignmentResult {
                offset_y: 50,
                offset_x: 0,
                confidence: 0.9,
                ambiguity: 0.1,
                overlap_height: 50,
                content_coverage: 0.8,
                fixed_overlay_coverage: 0.0,
                status: AlignmentStatus::Accepted,
            },
            seam_path: vec![(0.0, 74.0), (31.0, 74.0)],
            seam_origin: SeamOrigin::Manual,
            floating_masks: Vec::new(),
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: true,
        });
        stitch_core::project::save_project(&document, directory.path()).unwrap();
        let project_path = directory.path().to_string_lossy().into_owned();
        let first = request_selected_seam_preview(project_path.clone(), stitch_id.to_string())
            .expect("first selected preview");
        let second = request_selected_seam_preview(project_path, stitch_id.to_string())
            .expect("second selected preview");
        assert_ne!(first.cache_identity, second.cache_identity);
        assert_ne!(first.path, second.path);
        assert_eq!(first.overlap.height, 50);
        assert_eq!(first.viewport.height, 50);
        assert!(Path::new(&first.path).exists());
        assert!(Path::new(&second.path).exists());
    }

    #[test]
    fn disjoint_selected_pair_preview_is_explicitly_read_only() {
        let directory = synthetic_project(2, 16, 16);
        let mut document = stitch_core::project::load_project(directory.path()).unwrap();
        let stitch_id = Uuid::new_v4();
        let above_id = document.sources[0].id;
        let below_id = document.sources[1].id;
        document.stitches.push(Stitch {
            id: stitch_id,
            above_source_id: above_id,
            below_source_id: below_id,
            alignment: AlignmentResult {
                offset_y: 32,
                offset_x: 0,
                confidence: 0.1,
                ambiguity: 0.9,
                overlap_height: 0,
                content_coverage: 0.0,
                fixed_overlay_coverage: 0.0,
                status: AlignmentStatus::RejectedInsufficientOverlap,
            },
            seam_path: Vec::new(),
            seam_origin: SeamOrigin::Auto,
            floating_masks: Vec::new(),
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: false,
        });
        stitch_core::project::save_project(&document, directory.path()).unwrap();

        let preview = request_selected_seam_preview(
            directory.path().to_string_lossy().into_owned(),
            stitch_id.to_string(),
        )
        .expect("fallback pair preview");

        assert_eq!((preview.overlap.width, preview.overlap.height), (0, 0));
        assert_eq!((preview.viewport.width, preview.viewport.height), (16, 16));
    }

    #[test]
    fn selected_seam_preview_downscales_but_covers_wide_overlap_edges() {
        let directory = synthetic_project(2, 5_000, 20);
        let mut document = stitch_core::project::load_project(directory.path()).unwrap();
        let stitch_id = Uuid::new_v4();
        let above_id = document.sources[0].id;
        let below_id = document.sources[1].id;
        document.stitches.push(Stitch {
            id: stitch_id,
            above_source_id: above_id,
            below_source_id: below_id,
            alignment: AlignmentResult {
                offset_y: 10,
                offset_x: 0,
                confidence: 0.9,
                ambiguity: 0.1,
                overlap_height: 10,
                content_coverage: 0.8,
                fixed_overlay_coverage: 0.0,
                status: AlignmentStatus::Accepted,
            },
            seam_path: vec![(0.0, 15.0), (4_999.0, 15.0)],
            seam_origin: SeamOrigin::Manual,
            floating_masks: Vec::new(),
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: true,
        });
        stitch_core::project::save_project(&document, directory.path()).unwrap();

        let preview = request_selected_seam_preview(
            directory.path().to_string_lossy().into_owned(),
            stitch_id.to_string(),
        )
        .expect("wide selected preview");

        assert_eq!(preview.overlap.width, 5_000);
        assert_eq!(preview.viewport.width, 5_000);
        assert_eq!(preview.width, MAX_SEAM_PREVIEW_DIMENSION);
        assert!(preview.height < preview.viewport.height);
    }

    #[test]
    fn selected_seam_preview_honors_preserve_everything_mode() {
        let directory = tempfile::tempdir().expect("temporary directory");
        let sources_dir = directory.path().join("sources");
        fs::create_dir_all(&sources_dir).unwrap();
        image::RgbaImage::from_pixel(4, 4, image::Rgba([255, 0, 0, 255]))
            .save(sources_dir.join("above.png"))
            .unwrap();
        image::RgbaImage::from_pixel(4, 4, image::Rgba([0, 0, 255, 255]))
            .save(sources_dir.join("below.png"))
            .unwrap();
        let above_id = Uuid::new_v4();
        let below_id = Uuid::new_v4();
        let stitch_id = Uuid::new_v4();
        let mut document = ProjectDocument::empty();
        document.sources = vec![
            SourceAsset {
                id: above_id,
                content_hash: format!("sha256:{}", "a".repeat(64)),
                local_path: "sources/above.png".into(),
                original_reference: None,
                captured_at_utc: None,
                width: 4,
                height: 4,
                orientation: 1,
                mime_type: "image/png".into(),
                source_platform: "test".into(),
            },
            SourceAsset {
                id: below_id,
                content_hash: format!("sha256:{}", "b".repeat(64)),
                local_path: "sources/below.png".into(),
                original_reference: None,
                captured_at_utc: None,
                width: 4,
                height: 4,
                orientation: 1,
                mime_type: "image/png".into(),
                source_platform: "test".into(),
            },
        ];
        document.stitches.push(Stitch {
            id: stitch_id,
            above_source_id: above_id,
            below_source_id: below_id,
            alignment: AlignmentResult {
                offset_y: 2,
                offset_x: 0,
                confidence: 0.9,
                ambiguity: 0.1,
                overlap_height: 2,
                content_coverage: 0.8,
                fixed_overlay_coverage: 0.0,
                status: AlignmentStatus::Accepted,
            },
            seam_path: vec![(0.0, 3.0), (3.0, 3.0)],
            seam_origin: SeamOrigin::Manual,
            floating_masks: vec![MaskRegion {
                x: 0,
                y: 2,
                width: 4,
                height: 2,
                mask_type: MaskType::FloatingControl,
            }],
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: true,
        });
        stitch_core::project::save_project(&document, directory.path()).unwrap();
        let project_path = directory.path().to_string_lossy().into_owned();
        let removed = request_selected_seam_preview(project_path.clone(), stitch_id.to_string())
            .expect("masked preview");
        let removed_image = image::open(&removed.path).unwrap().into_rgba8();

        document.floating_control_mode = FloatingControlMode::PreserveEverything;
        stitch_core::project::save_project(&document, directory.path()).unwrap();
        let preserved = request_selected_seam_preview(project_path, stitch_id.to_string())
            .expect("preserved preview");
        let preserved_image = image::open(&preserved.path).unwrap().into_rgba8();

        assert_eq!(removed_image.get_pixel(0, 0).0, [0, 0, 255, 255]);
        assert_eq!(preserved_image.get_pixel(0, 0).0, [255, 0, 0, 255]);
    }

    #[test]
    fn analyze_cancellation_is_terminal_and_leaves_project_clean() {
        let directory = synthetic_project(12, 256, 768);
        let project_path = directory.path().to_string_lossy().into_owned();
        let handle = analyze_project(project_path, None).expect("analysis should start");
        let operation_id = handle.operation_id.clone();
        let events = poll_until_cancelled(&operation_id, |event| {
            event.state == BridgeOperationState::InProgress
                && event.message.starts_with("analyzed join 1")
        });
        let terminal = events.last().expect("terminal event");
        assert_eq!(terminal.state, BridgeOperationState::Cancelled);
        assert_eq!(
            terminal.error.as_ref().map(|error| error.code.as_str()),
            Some("operationCancelled")
        );
        forget_operation(operation_id).expect("operation cleanup");
        stitch_core::project::load_project(directory.path()).expect("project remains valid");
        assert_no_temporary_outputs(directory.path());
    }

    #[test]
    fn full_reanalysis_reframes_a_retained_manual_seam_before_saving() {
        let directory = tempfile::tempdir().expect("temporary directory");
        let sources_dir = directory.path().join("sources");
        fs::create_dir_all(&sources_dir).expect("sources directory");
        let base = image::GrayImage::from_fn(96, 208, |x, y| {
            let mut value = x
                .wrapping_mul(747_796_405)
                .wrapping_add(y.wrapping_mul(2_891_336_453))
                .wrapping_add(17);
            value ^= value >> 16;
            value = value.wrapping_mul(2_246_822_519);
            image::Luma([(value ^ (value >> 13)) as u8])
        });
        let above_path = sources_dir.join("above.png");
        let below_path = sources_dir.join("below.png");
        image::imageops::crop_imm(&base, 0, 0, 96, 160)
            .to_image()
            .save(&above_path)
            .expect("above source");
        image::imageops::crop_imm(&base, 0, 40, 96, 160)
            .to_image()
            .save(&below_path)
            .expect("below source");

        let above_id = Uuid::new_v4();
        let below_id = Uuid::new_v4();
        let mut document = ProjectDocument::empty();
        document.sources = vec![
            SourceAsset {
                id: above_id,
                content_hash: format!("sha256:{}", "1".repeat(64)),
                local_path: "sources/above.png".into(),
                original_reference: None,
                captured_at_utc: None,
                width: 96,
                height: 160,
                orientation: 1,
                mime_type: "image/png".into(),
                source_platform: "test".into(),
            },
            SourceAsset {
                id: below_id,
                content_hash: format!("sha256:{}", "2".repeat(64)),
                local_path: "sources/below.png".into(),
                original_reference: None,
                captured_at_utc: None,
                width: 96,
                height: 160,
                orientation: 1,
                mime_type: "image/png".into(),
                source_platform: "test".into(),
            },
        ];
        document.stitches.push(Stitch {
            id: Uuid::new_v4(),
            above_source_id: above_id,
            below_source_id: below_id,
            alignment: AlignmentResult {
                offset_y: 20,
                offset_x: 0,
                confidence: 0.9,
                ambiguity: 0.1,
                overlap_height: 140,
                content_coverage: 0.8,
                fixed_overlay_coverage: 0.0,
                status: AlignmentStatus::Accepted,
            },
            seam_path: vec![(0.0, 130.0), (95.0, 130.0)],
            seam_origin: SeamOrigin::Manual,
            floating_masks: Vec::new(),
            manual_offset_adjustment: (0, 100),
            manual_override: false,
            enabled: true,
        });
        stitch_core::project::save_project(&document, directory.path())
            .expect("manual project should save");

        let handle = analyze_project(
            directory.path().to_string_lossy().into_owned(),
            Some(AlignmentOptionsDto {
                max_horizontal_shift: Some(8),
                min_overlap_ratio: Some(0.1),
                confidence_threshold: Some(0.7),
                pyramid_levels: Some(3),
                enable_floating_detection: Some(false),
            }),
        )
        .expect("analysis should start");
        wait_until_completed(&handle.operation_id);
        forget_operation(handle.operation_id).expect("operation cleanup");

        let loaded = stitch_core::project::load_project(directory.path())
            .expect("reanalyzed project should remain valid");
        let stitch = &loaded.stitches[0];
        assert_eq!(stitch.manual_offset_adjustment, (0, 100));
        assert!(stitch.seam_path.iter().all(|(_, y)| *y >= 140.0));
    }

    #[test]
    fn export_cancellation_removes_pending_output_without_commit() {
        let directory = synthetic_project(12, 384, 768);
        let destination = directory.path().join("exports/cancelled");
        let project_path = directory.path().to_string_lossy().into_owned();
        let handle = export_project(
            project_path,
            destination.to_string_lossy().into_owned(),
            BridgeExportOptions {
                format: BridgeExportFormat::SlicedPng,
                quality: None,
                max_dimension: None,
                slice_height: Some(256),
                include_borders: false,
                flatten_annotations: false,
                memory_budget_mb: Some(32),
            },
        )
        .expect("export should start");
        let operation_id = handle.operation_id.clone();
        let events = poll_until_cancelled(&operation_id, |event| {
            event.state == BridgeOperationState::InProgress
                && event.message.starts_with("rendered ")
        });
        let terminal = events.last().expect("terminal event");
        assert_eq!(terminal.state, BridgeOperationState::Cancelled);
        assert_eq!(
            terminal.error.as_ref().map(|error| error.code.as_str()),
            Some("operationCancelled")
        );
        forget_operation(operation_id).expect("operation cleanup");
        assert!(
            !destination.exists(),
            "cancelled export must not commit output"
        );
        assert_no_temporary_outputs(directory.path());
    }

    #[test]
    fn delete_masks_at_removes_a_single_mask_and_preserves_the_rest() {
        let directory = synthetic_project(2, 16, 32);
        let mut document = stitch_core::project::load_project(directory.path()).unwrap();
        let above_id = document.sources[0].id;
        let below_id = document.sources[1].id;
        let stitch_id = Uuid::new_v4();
        let masks = vec![
            MaskRegion {
                x: 0,
                y: 0,
                width: 8,
                height: 8,
                mask_type: MaskType::Keep,
            },
            MaskRegion {
                x: 8,
                y: 8,
                width: 4,
                height: 4,
                mask_type: MaskType::Ignore,
            },
            MaskRegion {
                x: 0,
                y: 16,
                width: 4,
                height: 4,
                mask_type: MaskType::FloatingControl,
            },
        ];
        document.stitches.push(Stitch {
            id: stitch_id,
            above_source_id: above_id,
            below_source_id: below_id,
            alignment: AlignmentResult {
                offset_y: 16,
                offset_x: 0,
                confidence: 0.9,
                ambiguity: 0.1,
                overlap_height: 16,
                content_coverage: 0.8,
                fixed_overlay_coverage: 0.0,
                status: AlignmentStatus::Accepted,
            },
            seam_path: vec![(0.0, 23.0), (15.0, 23.0)],
            seam_origin: SeamOrigin::Manual,
            floating_masks: masks.clone(),
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: true,
        });
        stitch_core::project::save_project(&document, directory.path()).unwrap();

        let descriptor = delete_masks_at(
            directory.path().to_string_lossy().into_owned(),
            stitch_id.to_string(),
            vec![1],
        )
        .expect("delete masks at should succeed");
        let loaded = stitch_core::project::load_project(directory.path()).unwrap();
        let remaining = &loaded.stitches[0].floating_masks;
        assert_eq!(remaining.len(), 2);
        assert_eq!(remaining[0].mask_type, MaskType::Keep);
        assert_eq!(remaining[1].mask_type, MaskType::FloatingControl);

        let join = descriptor
            .joins
            .iter()
            .find(|j| j.join_id == stitch_id.to_string())
            .unwrap();
        assert_eq!(join.floating_masks.len(), 2);
    }

    #[test]
    fn clear_masks_removes_all_masks_from_a_stitch() {
        let directory = synthetic_project(2, 16, 32);
        let mut document = stitch_core::project::load_project(directory.path()).unwrap();
        let above_id = document.sources[0].id;
        let below_id = document.sources[1].id;
        let stitch_id = Uuid::new_v4();
        document.stitches.push(Stitch {
            id: stitch_id,
            above_source_id: above_id,
            below_source_id: below_id,
            alignment: AlignmentResult {
                offset_y: 16,
                offset_x: 0,
                confidence: 0.9,
                ambiguity: 0.1,
                overlap_height: 16,
                content_coverage: 0.8,
                fixed_overlay_coverage: 0.0,
                status: AlignmentStatus::Accepted,
            },
            seam_path: vec![(0.0, 23.0), (15.0, 23.0)],
            seam_origin: SeamOrigin::Manual,
            floating_masks: vec![MaskRegion {
                x: 0,
                y: 0,
                width: 4,
                height: 4,
                mask_type: MaskType::Keep,
            }],
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: true,
        });
        stitch_core::project::save_project(&document, directory.path()).unwrap();

        let descriptor = clear_masks(
            directory.path().to_string_lossy().into_owned(),
            stitch_id.to_string(),
        )
        .expect("clear masks should succeed");
        let loaded = stitch_core::project::load_project(directory.path()).unwrap();
        assert!(loaded.stitches[0].floating_masks.is_empty());

        let join = descriptor
            .joins
            .iter()
            .find(|j| j.join_id == stitch_id.to_string())
            .unwrap();
        assert!(join.floating_masks.is_empty());
    }

    #[test]
    fn delete_masks_at_rejects_out_of_bounds_index() {
        let directory = synthetic_project(2, 16, 32);
        let mut document = stitch_core::project::load_project(directory.path()).unwrap();
        let stitch_id = Uuid::new_v4();
        document.stitches.push(Stitch {
            id: stitch_id,
            above_source_id: document.sources[0].id,
            below_source_id: document.sources[1].id,
            alignment: AlignmentResult {
                offset_y: 16,
                offset_x: 0,
                confidence: 0.9,
                ambiguity: 0.1,
                overlap_height: 16,
                content_coverage: 0.8,
                fixed_overlay_coverage: 0.0,
                status: AlignmentStatus::Accepted,
            },
            seam_path: vec![(0.0, 23.0), (15.0, 23.0)],
            seam_origin: SeamOrigin::Auto,
            floating_masks: Vec::new(),
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: true,
        });
        stitch_core::project::save_project(&document, directory.path()).unwrap();

        let error = delete_masks_at(
            directory.path().to_string_lossy().into_owned(),
            stitch_id.to_string(),
            vec![0],
        )
        .unwrap_err();
        assert_eq!(error.code, "invalidMaskIndex");
    }

    #[test]
    fn load_migrates_v2_project_through_bridge() {
        let directory = tempfile::tempdir().expect("temporary directory");
        let sources_dir = directory.path().join("sources");
        fs::create_dir_all(&sources_dir).expect("sources directory");
        let image = image::RgbaImage::from_pixel(20, 40, image::Rgba([30, 60, 90, 255]));
        image.save(sources_dir.join("above.png")).unwrap();
        image.save(sources_dir.join("below.png")).unwrap();

        let above_id = Uuid::new_v4();
        let below_id = Uuid::new_v4();
        let mut document = ProjectDocument::empty();
        document.sources = vec![
            SourceAsset {
                id: above_id,
                content_hash: format!("sha256:{}", "a".repeat(64)),
                local_path: "sources/above.png".into(),
                original_reference: None,
                captured_at_utc: None,
                width: 20,
                height: 40,
                orientation: 1,
                mime_type: "image/png".into(),
                source_platform: "test".into(),
            },
            SourceAsset {
                id: below_id,
                content_hash: format!("sha256:{}", "b".repeat(64)),
                local_path: "sources/below.png".into(),
                original_reference: None,
                captured_at_utc: None,
                width: 20,
                height: 40,
                orientation: 1,
                mime_type: "image/png".into(),
                source_platform: "test".into(),
            },
        ];
        document.stitches.push(Stitch {
            id: Uuid::new_v4(),
            above_source_id: above_id,
            below_source_id: below_id,
            alignment: AlignmentResult {
                offset_y: 10,
                offset_x: -5,
                confidence: 0.95,
                ambiguity: 0.01,
                overlap_height: 30,
                content_coverage: 0.8,
                fixed_overlay_coverage: 0.05,
                status: AlignmentStatus::Accepted,
            },
            seam_path: vec![(5.0, 10.0), (19.0, 10.0)],
            seam_origin: SeamOrigin::Manual,
            floating_masks: Vec::new(),
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: true,
        });
        document.rebuild_source_placements();
        let mut value = serde_json::to_value(&document).unwrap();
        value["version"] = "2".into();
        value["stitches"][0]
            .as_object_mut()
            .unwrap()
            .remove("manualOverride");
        let v2_json = serde_json::to_vec_pretty(&value).unwrap();
        fs::write(directory.path().join("project.json"), &v2_json).unwrap();
        fs::write(directory.path().join("project.json.recovery"), &v2_json).unwrap();

        let descriptor = load_project(directory.path().to_string_lossy().into_owned())
            .expect("v2 project should load and migrate through bridge");

        assert_eq!(descriptor.source_count, 2);
        assert_eq!(descriptor.stitch_count, 1);
        assert_eq!(
            descriptor.schema_version,
            stitch_core::PROJECT_SCHEMA_VERSION
        );

        let reloaded =
            stitch_core::project::load_project(directory.path()).expect("migrated reload");
        assert_eq!(reloaded.version, stitch_core::PROJECT_SCHEMA_VERSION);
        // v2 doc coords → above-local: x-5 (min_x=-5, above.x=0)
        assert_eq!(
            reloaded.stitches[0].seam_path,
            vec![(0.0, 10.0), (14.0, 10.0)]
        );
    }
}
