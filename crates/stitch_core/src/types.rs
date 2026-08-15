use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

/// Portable project-document schema version. This is independent from the
/// engine/package release version and is persisted in `ProjectDocument.version`.
/// Loading accepts exactly this version; there are no migrations.
pub const PROJECT_SCHEMA_VERSION: &str = "6";

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct SourceAsset {
    pub id: Uuid,
    pub content_hash: String,
    pub local_path: String,
    pub original_reference: Option<String>,
    pub captured_at_utc: Option<DateTime<Utc>>,
    pub width: u32,
    pub height: u32,
    pub orientation: u8,
    pub mime_type: String,
    pub source_platform: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AlignmentStatus {
    Accepted,
    ReviewRecommended,
    RejectedInsufficientOverlap,
    RejectedAmbiguous,
    RejectedUnrelated,
    RejectedUnsupportedGeometry,
}

impl AlignmentStatus {
    pub fn is_rejected(self) -> bool {
        !matches!(self, Self::Accepted | Self::ReviewRecommended)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct AlignmentResult {
    pub offset_y: i32,
    pub offset_x: i32,
    pub confidence: f64,
    pub ambiguity: f64,
    pub overlap_height: u32,
    pub content_coverage: f64,
    pub fixed_overlay_coverage: f64,
    pub status: AlignmentStatus,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Stitch {
    pub id: Uuid,
    pub above_source_id: Uuid,
    pub below_source_id: Uuid,
    pub alignment: AlignmentResult,
    pub seam_path: Vec<(f64, f64)>,
    pub seam_origin: SeamOrigin,
    pub floating_masks: Vec<MaskRegion>,
    pub manual_offset_adjustment: (i32, i32),
    /// Explicit confirmation that a rejected alignment may still be enabled.
    /// This is deliberately separate from `seam_origin`: a hand-edited seam
    /// does not implicitly opt into rendering an unrelated/rejected pair.
    pub manual_override: bool,
    pub enabled: bool,
}

/// The overlap rectangle expressed in the above source's local coordinate
/// system. Bounds are half-open (`x..x+width`, `y..y+height`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AboveSourceOverlap {
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
}

/// Computes the signed intersection of `above` and `below` when below's
/// origin is translated by `(offset_x, offset_y)` in above-local space.
pub fn above_source_overlap(
    above_width: u32,
    above_height: u32,
    below_width: u32,
    below_height: u32,
    offset_x: i32,
    offset_y: i32,
) -> Option<AboveSourceOverlap> {
    let offset_x = i64::from(offset_x);
    let offset_y = i64::from(offset_y);
    let left = offset_x.max(0);
    let top = offset_y.max(0);
    let right = i64::from(above_width).min(offset_x + i64::from(below_width));
    let bottom = i64::from(above_height).min(offset_y + i64::from(below_height));
    if right <= left || bottom <= top {
        return None;
    }
    Some(AboveSourceOverlap {
        x: left as u32,
        y: top as u32,
        width: (right - left) as u32,
        height: (bottom - top) as u32,
    })
}

/// Validates a user-authored seam polyline in above-source-local coordinates.
/// A seam is a y=f(x) path: x must be strictly ordered, every point must be
/// inside the real overlap, and the path must touch both horizontal overlap
/// edges so it cannot leave an unstitched gap.
pub fn validate_manual_seam_path(
    path: &[(f64, f64)],
    overlap: Option<AboveSourceOverlap>,
) -> Result<(), String> {
    if path.is_empty() {
        return Ok(());
    }
    let Some(overlap) = overlap else {
        return Err("seam path has no legal source overlap".into());
    };
    if path.len() < 2 {
        return Err("seam path must contain at least two points".into());
    }
    if overlap.width < 2 || overlap.height == 0 {
        return Err("seam overlap is too small for an edge-spanning path".into());
    }
    let left = f64::from(overlap.x);
    let right = f64::from(overlap.x + overlap.width - 1);
    let top = f64::from(overlap.y);
    let bottom = f64::from(overlap.y + overlap.height - 1);
    for (index, &(x, y)) in path.iter().enumerate() {
        if !x.is_finite() || !y.is_finite() {
            return Err("seam path contains non-finite coordinates".into());
        }
        if x < left - f64::EPSILON
            || x > right + f64::EPSILON
            || y < top - f64::EPSILON
            || y > bottom + f64::EPSILON
        {
            return Err("seam path leaves the source overlap".into());
        }
        if let Some(&(previous_x, _)) = index.checked_sub(1).and_then(|i| path.get(i)) {
            if x <= previous_x + f64::EPSILON {
                return Err("seam path points must be strictly ordered by x".into());
            }
        }
    }
    if (path[0].0 - left).abs() > f64::EPSILON
        || (path[path.len() - 1].0 - right).abs() > f64::EPSILON
    {
        return Err("seam path must span both overlap edges".into());
    }
    Ok(())
}

/// Reframes an existing seam for a changed overlap while preserving its
/// above-source-local shape wherever possible. Horizontal overlap changes
/// trim or extend the polyline at the new edges; vertical changes clamp only
/// the portions that would otherwise leave the real source intersection.
///
/// This is intended for engine-driven geometry changes such as nudging or
/// reanalysis. Newly authored paths should still be validated directly so a
/// malformed editor payload is never silently repaired.
pub fn fit_seam_path_to_overlap(
    path: &[(f64, f64)],
    overlap: Option<AboveSourceOverlap>,
) -> Result<Vec<(f64, f64)>, String> {
    if path.is_empty() {
        return Ok(Vec::new());
    }
    if path.len() < 2 {
        return Err("seam path must contain at least two points".into());
    }
    for (index, &(x, y)) in path.iter().enumerate() {
        if !x.is_finite() || !y.is_finite() {
            return Err("seam path contains non-finite coordinates".into());
        }
        if let Some(&(previous_x, _)) = index.checked_sub(1).and_then(|i| path.get(i)) {
            if x <= previous_x + f64::EPSILON {
                return Err("seam path points must be strictly ordered by x".into());
            }
        }
    }

    let Some(overlap) = overlap else {
        return Err("seam path has no legal source overlap".into());
    };
    if overlap.width < 2 || overlap.height == 0 {
        return Err("seam overlap is too small for an edge-spanning path".into());
    }
    let left = f64::from(overlap.x);
    let right = f64::from(overlap.x + overlap.width - 1);
    let top = f64::from(overlap.y);
    let bottom = f64::from(overlap.y + overlap.height - 1);

    let sample_y = |x: f64| {
        if x <= path[0].0 {
            return path[0].1;
        }
        if x >= path[path.len() - 1].0 {
            return path[path.len() - 1].1;
        }
        let segment = path
            .windows(2)
            .find(|segment| x >= segment[0].0 && x <= segment[1].0)
            .expect("ordered seam points bracket an interior sample");
        let span = segment[1].0 - segment[0].0;
        let amount = (x - segment[0].0) / span;
        segment[0].1 + (segment[1].1 - segment[0].1) * amount
    };

    let mut fitted = Vec::with_capacity(path.len() + 2);
    fitted.push((left, sample_y(left).clamp(top, bottom)));
    fitted.extend(
        path.iter()
            .copied()
            .filter(|(x, _)| *x > left && *x < right)
            .map(|(x, y)| (x, y.clamp(top, bottom))),
    );
    fitted.push((right, sample_y(right).clamp(top, bottom)));
    validate_manual_seam_path(&fitted, Some(overlap))?;
    Ok(fitted)
}

/// Records whether analysis may replace a seam or whether it is a user edit.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SeamOrigin {
    #[default]
    Auto,
    Manual,
}

/// Controls how viewport-fixed controls participate in analysis and render.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum FloatingControlMode {
    #[default]
    RemoveRepeated,
    KeepOneRepresentative,
    PreserveEverything,
    Manual,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct MaskRegion {
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
    pub mask_type: MaskType,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum MaskType {
    FloatingControl,
    Ignore,
    Keep,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CompositionMode {
    #[default]
    SmartVertical,
    Vertical,
    Horizontal,
}

/// The global, signed canvas-space origin of a source image.
///
/// Positions are persisted in the project document so non-Rust clients can
/// inspect the same geometry as the engine. The engine rebuilds this snapshot
/// from the ordered sources, composition mode, and enabled stitches whenever a
/// document is loaded or saved.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct SourcePlacement {
    pub source_id: Uuid,
    pub x: i64,
    pub y: i64,
}

/// Signed global canvas bounds. `max_x` and `max_y` are exclusive.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CanvasBounds {
    pub min_x: i64,
    pub min_y: i64,
    pub max_x: i64,
    pub max_y: i64,
    pub width: u64,
    pub height: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ExportFormat {
    Png,
    Jpeg(u8),
    Pdf,
    SlicedPng,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ExportSettings {
    pub format: ExportFormat,
    pub max_dimension: Option<u32>,
    pub slice_height: Option<u32>,
    pub include_borders: bool,
    /// Whether export burns annotations into the output pixels.
    pub flatten_annotations: bool,
}

impl Default for ExportSettings {
    fn default() -> Self {
        Self {
            format: ExportFormat::Png,
            max_dimension: None,
            slice_height: None,
            include_borders: false,
            flatten_annotations: true,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Annotation {
    pub id: Uuid,
    pub annotation_type: AnnotationType,
    pub geometry: AnnotationGeometry,
    pub style: AnnotationStyle,
    pub text: Option<String>,
    pub z_order: i32,
    pub visible: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AnnotationType {
    Text,
    Line,
    Arrow,
    Rectangle,
    Ellipse,
    FreehandPath,
    Highlight,
    BlurRegion,
    PixelateRegion,
    SolidRedaction,
    ImageOverlay,
    Watermark,
    /// Deterministic offline content-aware fill for a protected rectangle.
    /// The renderer samples the surrounding pixels; no network or model is
    /// involved, so exports remain reproducible and bounded.
    GenerativeRemoval,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct AnnotationGeometry {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub points: Option<Vec<(f64, f64)>>,
    pub rotation: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct AnnotationStyle {
    pub color: String,
    pub stroke_width: f64,
    pub fill_color: Option<String>,
    pub font_size: Option<f64>,
    pub opacity: f64,
    /// Blur kernel radius in document pixels for `BlurRegion` annotations.
    pub blur_radius: f64,
    /// Pixelate block size in document pixels for `PixelateRegion` annotations.
    pub pixelate_block_size: f64,
}

impl PartialEq for AnnotationStyle {
    fn eq(&self, other: &Self) -> bool {
        // Exact canonicalized equality: the loader validates every float as
        // finite and in range, and serde_json round-trips f64 exactly, so
        // approximate epsilon comparison is both unnecessary and unsound for
        // Eq (NaN would break reflexivity).
        self.color == other.color
            && self.stroke_width == other.stroke_width
            && self.fill_color == other.fill_color
            && self.font_size == other.font_size
            && self.opacity == other.opacity
            && self.blur_radius == other.blur_radius
            && self.pixelate_block_size == other.pixelate_block_size
    }
}

impl Eq for AnnotationStyle {}

impl Default for AnnotationGeometry {
    fn default() -> Self {
        Self {
            x: 0.0,
            y: 0.0,
            width: 100.0,
            height: 100.0,
            points: None,
            rotation: 0.0,
        }
    }
}

impl PartialEq for AnnotationGeometry {
    fn eq(&self, other: &Self) -> bool {
        // Exact canonicalized equality; see AnnotationStyle::eq.
        self.x == other.x
            && self.y == other.y
            && self.width == other.width
            && self.height == other.height
            && self.points == other.points
            && self.rotation == other.rotation
    }
}

impl Eq for AnnotationGeometry {}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ProjectDocument {
    pub version: String,
    pub engine_version: String,
    pub composition_mode: CompositionMode,
    pub floating_control_mode: FloatingControlMode,
    pub sources: Vec<SourceAsset>,
    pub source_placements: Vec<SourcePlacement>,
    pub stitches: Vec<Stitch>,
    pub annotations: Vec<Annotation>,
    pub export_settings: ExportSettings,
    pub crop: Option<CropRect>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CropRect {
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
}

impl ProjectDocument {
    pub fn empty() -> Self {
        Self {
            version: PROJECT_SCHEMA_VERSION.into(),
            engine_version: env!("CARGO_PKG_VERSION").into(),
            composition_mode: CompositionMode::default(),
            floating_control_mode: FloatingControlMode::default(),
            sources: Vec::new(),
            source_placements: Vec::new(),
            stitches: Vec::new(),
            annotations: Vec::new(),
            export_settings: ExportSettings::default(),
            crop: None,
        }
    }

    pub fn total_canvas_height(&self) -> u32 {
        self.canvas_bounds().height.min(u32::MAX as u64) as u32
    }

    pub fn total_canvas_width(&self) -> u32 {
        self.canvas_bounds().width.min(u32::MAX as u64) as u32
    }

    /// Recompute the portable placement snapshot using the canonical geometry
    /// contract: `below = above + alignment.offset + manual_adjustment`.
    /// `overlap_height` is descriptive and is never added to the placement.
    pub fn rebuild_source_placements(&mut self) {
        self.source_placements = self.resolved_source_placements();
    }

    /// Resolve placements from the current ordered sources and composition
    /// mode. This deliberately does not trust a potentially stale serialized
    /// snapshot.
    pub fn resolved_source_placements(&self) -> Vec<SourcePlacement> {
        let mut placements = Vec::with_capacity(self.sources.len());
        let Some(first) = self.sources.first() else {
            return placements;
        };

        placements.push(SourcePlacement {
            source_id: first.id,
            x: 0,
            y: 0,
        });

        for pair in self.sources.windows(2) {
            let above = &pair[0];
            let below = &pair[1];
            let previous = *placements
                .last()
                .expect("the first source placement is initialized");

            let (x, y) = match self.composition_mode {
                CompositionMode::Horizontal => (
                    previous.x.saturating_add(i64::from(above.width)),
                    previous.y,
                ),
                CompositionMode::Vertical => (
                    previous.x,
                    previous.y.saturating_add(i64::from(above.height)),
                ),
                CompositionMode::SmartVertical => {
                    if let Some(stitch) = self.stitches.iter().find(|stitch| {
                        stitch.enabled
                            && stitch.above_source_id == above.id
                            && stitch.below_source_id == below.id
                    }) {
                        (
                            previous
                                .x
                                .saturating_add(i64::from(stitch.alignment.offset_x))
                                .saturating_add(i64::from(stitch.manual_offset_adjustment.0)),
                            previous
                                .y
                                .saturating_add(i64::from(stitch.alignment.offset_y))
                                .saturating_add(i64::from(stitch.manual_offset_adjustment.1)),
                        )
                    } else {
                        (
                            previous.x,
                            previous.y.saturating_add(i64::from(above.height)),
                        )
                    }
                }
            };

            placements.push(SourcePlacement {
                source_id: below.id,
                x,
                y,
            });
        }

        placements
    }

    /// Compute bounds in signed global space, including negative offsets.
    pub fn canvas_bounds(&self) -> CanvasBounds {
        let placements = self.resolved_source_placements();
        let mut placed_sources = placements.iter().filter_map(|placement| {
            self.sources
                .iter()
                .find(|source| source.id == placement.source_id)
                .map(|source| (placement, source))
        });

        let Some((first_placement, first_source)) = placed_sources.next() else {
            return CanvasBounds::default();
        };

        let mut min_x = first_placement.x;
        let mut min_y = first_placement.y;
        let mut max_x = first_placement
            .x
            .saturating_add(i64::from(first_source.width));
        let mut max_y = first_placement
            .y
            .saturating_add(i64::from(first_source.height));

        for (placement, source) in placed_sources {
            min_x = min_x.min(placement.x);
            min_y = min_y.min(placement.y);
            max_x = max_x.max(placement.x.saturating_add(i64::from(source.width)));
            max_y = max_y.max(placement.y.saturating_add(i64::from(source.height)));
        }

        CanvasBounds {
            min_x,
            min_y,
            max_x,
            max_y,
            width: max_x.saturating_sub(min_x) as u64,
            height: max_y.saturating_sub(min_y) as u64,
        }
    }
}

#[cfg(test)]
mod seam_contract_tests {
    use super::*;

    #[test]
    fn manual_path_requires_ordered_connected_edge_spanning_overlap() {
        let overlap = above_source_overlap(100, 80, 100, 80, 0, 20).unwrap();
        assert!(validate_manual_seam_path(&[(0.0, 25.0), (99.0, 30.0)], Some(overlap)).is_ok());
        assert!(validate_manual_seam_path(&[(1.0, 25.0), (99.0, 30.0)], Some(overlap)).is_err());
        assert!(validate_manual_seam_path(&[(0.0, 25.0), (10.0, 90.0)], Some(overlap)).is_err());
        assert!(validate_manual_seam_path(
            &[(0.0, 25.0), (0.0, 30.0), (99.0, 30.0)],
            Some(overlap)
        )
        .is_err());
    }

    #[test]
    fn existing_path_is_trimmed_extended_and_clamped_to_a_changed_overlap() {
        let original = [(0.0, 25.0), (40.0, 35.0), (99.0, 55.0)];
        let overlap = above_source_overlap(100, 80, 70, 20, 15, 40).unwrap();

        let fitted = fit_seam_path_to_overlap(&original, Some(overlap)).unwrap();

        assert_eq!(fitted.first().unwrap().0, 15.0);
        assert_eq!(fitted.last().unwrap().0, 84.0);
        assert!(fitted.iter().all(|(_, y)| (40.0..=59.0).contains(y)));
        assert!(validate_manual_seam_path(&fitted, Some(overlap)).is_ok());
    }

    #[test]
    fn existing_path_cannot_be_fitted_without_a_real_overlap() {
        assert!(fit_seam_path_to_overlap(&[(0.0, 1.0), (9.0, 1.0)], None).is_err());
    }
}

/// One source accepted by the project ingestion pipeline.
///
/// This is deliberately path-based: callers may provide a managed copy or a
/// canonical reference, but full-resolution pixels remain owned by Rust.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IngestSource {
    pub source_path: String,
    pub source_platform: String,
    pub original_reference: Option<String>,
    pub captured_at_utc: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AlignmentOptions {
    pub max_horizontal_shift: i32,
    pub min_overlap_ratio: f64,
    pub confidence_threshold: f64,
    pub pyramid_levels: u32,
    pub enable_floating_detection: bool,
}

impl Default for AlignmentOptions {
    fn default() -> Self {
        Self {
            max_horizontal_shift: 16,
            min_overlap_ratio: 0.1,
            confidence_threshold: 0.7,
            pyramid_levels: 3,
            enable_floating_detection: true,
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum StitchError {
    #[error("image decode failed: {0}")]
    ImageDecode(String),
    #[error("insufficient overlap between images")]
    InsufficientOverlap,
    #[error("alignment failed: {0}")]
    AlignmentFailed(String),
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
    #[error("serialization error: {0}")]
    Serialization(String),
    #[error("project file not found: {0}")]
    ProjectFileMissing(String),
    #[error("project schema version {found} is incompatible with supported version {supported}")]
    ProjectSchemaIncompatible { found: String, supported: String },
    #[error("invalid project: {0}")]
    InvalidProject(String),
    #[error("operation cancelled")]
    Cancelled,
    #[error("unsupported format: {0}")]
    UnsupportedFormat(String),
}
