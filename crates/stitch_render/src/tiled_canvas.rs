use std::cell::RefCell;
use std::collections::HashMap;
use std::ffi::OsString;
use std::fs::{self, File, OpenOptions};
use std::io::{BufRead, BufReader, BufWriter, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

use image::{ExtendedColorType, GenericImageView, Rgb, Rgba, RgbaImage};
use stitch_core::floating::{
    reconstruct_obscured_regions, FloatingMaskPolicy, ReconstructedRegion, ReconstructionCandidate,
};
use stitch_core::types::{
    Annotation, CompositionMode, ExportFormat, FloatingControlMode, MaskRegion, MaskType,
    ProjectDocument, SourceAsset, Stitch,
};
use tracing::info;
use uuid::Uuid;

use crate::annotations::{
    annotation_stripe_padding, authoritative_annotation_bounds,
    render_annotations_with_assets_at_cancellable, reserve_shared_budget, shared_byte_budget,
    validate_annotations_for_render, AnnotationAssetCache, ByteBudgetReservation, SharedByteBudget,
};
use crate::compositing::CompositeOptions;
use crate::error::{IoContext, RenderError};

const DEFAULT_TILE_HEIGHT: u32 = 1024;
const CODEC_FIXED_OVERHEAD: usize = 256 * 1024;
/// Maximum axis length supported by the WebP container specification (14-bit width/height - 1).
pub const MAX_WEBP_DIMENSION: u32 = 16_383;
const STREAM_CANCEL_CHECK_ROWS: u32 = 64;
pub(crate) const STREAMING_PNG_DECODER_LIMIT_BYTES: usize = 64 * 1024 * 1024;

#[derive(Debug, Clone, Copy)]
pub(crate) struct ViewRect {
    pub x: i64,
    pub y: i64,
    pub width: u32,
    pub height: u32,
}

#[derive(Debug, Clone)]
pub(crate) struct PlacedSource {
    pub source_index: usize,
    pub x: i64,
    pub y: i64,
    pub incoming_stitch: Option<usize>,
    pub outgoing_stitch: Option<usize>,
}

#[derive(Debug, Clone)]
pub(crate) struct CanvasLayout {
    pub width: u32,
    pub height: u32,
    pub placements: Vec<PlacedSource>,
}

#[derive(Debug, Clone, Copy)]
struct StripePlan {
    height: u32,
    cache_bytes: usize,
}

#[derive(Debug)]
struct CacheEntry {
    image: RgbaImage,
    bytes: usize,
    last_used: u64,
}

#[derive(Debug, Default)]
struct SourceCache {
    entries: HashMap<usize, CacheEntry>,
    annotation_assets: AnnotationAssetCache,
    bytes: usize,
    cache_limit: usize,
    budget: SharedByteBudget,
    clock: u64,
}

impl SourceCache {
    fn new(cache_limit: usize, budget_limit: usize) -> Self {
        let budget = shared_byte_budget(budget_limit);
        Self {
            annotation_assets: AnnotationAssetCache::with_shared_budget(budget.clone()),
            cache_limit,
            budget,
            ..Self::default()
        }
    }

    fn cache_has_room(&self, additional: usize) -> bool {
        self.bytes.saturating_add(additional) <= self.cache_limit
    }

    fn budget_has_room(&self, additional: usize) -> bool {
        let budget = self.budget.borrow();
        budget
            .limit
            .is_none_or(|limit| budget.used.saturating_add(additional) <= limit)
    }

    fn reserve_budget(&self, bytes: usize) -> bool {
        let mut budget = self.budget.borrow_mut();
        if budget
            .limit
            .is_some_and(|limit| budget.used.saturating_add(bytes) > limit)
        {
            return false;
        }
        budget.used = budget.used.saturating_add(bytes);
        true
    }

    fn release_budget(&self, bytes: usize) {
        let mut budget = self.budget.borrow_mut();
        budget.used = budget.used.saturating_sub(bytes);
    }

    fn evict_one_source(&mut self) -> bool {
        let Some(oldest) = self
            .entries
            .iter()
            .min_by_key(|(_, entry)| entry.last_used)
            .map(|(key, _)| *key)
        else {
            return false;
        };
        if let Some(entry) = self.entries.remove(&oldest) {
            self.bytes = self.bytes.saturating_sub(entry.bytes);
            self.release_budget(entry.bytes);
            return true;
        }
        false
    }

    fn evict_sources_until(&mut self, additional: usize) {
        while !self.cache_has_room(additional) {
            if !self.evict_one_source() {
                break;
            }
        }
        while !self.budget_has_room(additional) {
            if self.evict_one_source() {
                continue;
            }
            if !self.annotation_assets.evict_oldest() {
                break;
            }
        }
    }

    fn budget_limit(&self) -> usize {
        self.budget
            .borrow()
            .limit
            .unwrap_or(STREAMING_PNG_DECODER_LIMIT_BYTES)
    }

    fn contains_or_load(
        &mut self,
        source_index: usize,
        source: &SourceAsset,
        path: &Path,
    ) -> Result<bool, RenderError> {
        if self.entries.contains_key(&source_index) {
            return Ok(true);
        }

        let bytes = rgba_bytes(source.width, source.height)?;
        let decode_peak = bytes
            .checked_mul(2)
            .ok_or_else(|| RenderError::SourceDecodeFailed {
                path: path.display().to_string(),
                detail: "source is too large to decode".into(),
            })?;
        let probed = stitch_formats::probe_image_metadata(path)
            .map_err(|error| RenderError::io(path, format!("failed to probe source: {error}")))?;
        validate_source_dimensions(source, path, probed.width, probed.height)?;
        self.evict_sources_until(decode_peak);
        if !self.reserve_budget(decode_peak) {
            return Ok(false);
        }

        let decoded = match stitch_formats::decode_image(path) {
            Ok(decoded) => decoded.into_rgba8(),
            Err(error) => {
                self.release_budget(decode_peak);
                return Err(RenderError::SourceDecodeFailed {
                    path: path.display().to_string(),
                    detail: error.to_string(),
                });
            }
        };
        if let Err(error) =
            validate_source_dimensions(source, path, decoded.width(), decoded.height())
        {
            self.release_budget(decode_peak);
            return Err(error);
        }
        self.release_budget(decode_peak);
        self.evict_sources_until(bytes);
        if !self.cache_has_room(bytes) {
            return Ok(false);
        }
        if !self.reserve_budget(bytes) {
            return Ok(false);
        }

        self.clock = self.clock.wrapping_add(1);
        self.bytes = self.bytes.saturating_add(bytes);
        self.entries.insert(
            source_index,
            CacheEntry {
                image: decoded,
                bytes,
                last_used: self.clock,
            },
        );
        Ok(true)
    }

    fn get(&mut self, source_index: usize) -> Option<&RgbaImage> {
        self.clock = self.clock.wrapping_add(1);
        let entry = self.entries.get_mut(&source_index)?;
        entry.last_used = self.clock;
        Some(&entry.image)
    }

    fn reserve_temporary(&mut self, bytes: usize) -> Result<ByteBudgetReservation, RenderError> {
        self.evict_sources_until(bytes);
        reserve_shared_budget(&self.budget, bytes).ok_or_else(|| {
            RenderError::invalid(format!("temporary render storage requires {bytes} bytes"))
        })
    }
}

impl SourceCache {
    fn reserve_reconstruction_bytes(
        &mut self,
        bytes: usize,
    ) -> Result<ByteBudgetReservation, RenderError> {
        self.evict_sources_until(bytes);
        reserve_shared_budget(&self.budget, bytes).ok_or_else(|| {
            RenderError::MemoryBudgetExceeded(format!(
                "reconstruction requires {bytes} bytes in the shared render budget"
            ))
        })
    }

    fn reserve_reconstruction(
        &mut self,
        regions: &[ReconstructedRegion],
    ) -> Result<ByteBudgetReservation, RenderError> {
        let bytes = regions.iter().try_fold(0usize, |total, region| {
            rgba_bytes(region.pixels.width(), region.pixels.height()).and_then(|bytes| {
                total.checked_add(bytes).ok_or_else(|| {
                    RenderError::Overflow(
                        "reconstruction memory estimate overflows this platform".into(),
                    )
                })
            })
        })?;
        self.reserve_reconstruction_bytes(bytes)
    }
}

pub(crate) fn validate_render_request(
    doc: &ProjectDocument,
    _options: &CompositeOptions,
) -> Result<(), RenderError> {
    for stitch in doc.stitches.iter().filter(|stitch| stitch.enabled) {
        if stitch.alignment.status.is_rejected() && !stitch.manual_override {
            return Err(RenderError::invalid(format!(
                "enabled stitch {} has rejected alignment status {:?} without manual override",
                stitch.id, stitch.alignment.status
            )));
        }
        if stitch
            .seam_path
            .iter()
            .any(|(x, y)| !x.is_finite() || !y.is_finite())
        {
            return Err(RenderError::invalid(format!(
                "stitch {} has a non-finite seam path",
                stitch.id
            )));
        }
    }

    Ok(())
}

pub(crate) fn build_layout(
    doc: &ProjectDocument,
    _options: &CompositeOptions,
) -> Result<CanvasLayout, RenderError> {
    compute_layout(&doc.sources, &doc.stitches, doc.composition_mode)
}

fn compute_layout(
    sources: &[SourceAsset],
    stitches: &[Stitch],
    composition_mode: CompositionMode,
) -> Result<CanvasLayout, RenderError> {
    if sources.is_empty() {
        return Err(RenderError::invalid(
            "cannot render a project without sources",
        ));
    }

    let mut raw_positions = Vec::<(i64, i64)>::with_capacity(sources.len());
    let mut positions_by_id = HashMap::<Uuid, (i64, i64)>::with_capacity(sources.len());

    for (index, source) in sources.iter().enumerate() {
        let position = if index == 0 {
            (0, 0)
        } else {
            let previous = &sources[index - 1];
            let previous_position = raw_positions[index - 1];
            match composition_mode {
                CompositionMode::Horizontal => (
                    checked_add_coordinate(
                        previous_position.0,
                        i64::from(previous.width),
                        "horizontal placement",
                    )?,
                    previous_position.1,
                ),
                CompositionMode::Vertical => (
                    previous_position.0,
                    checked_add_coordinate(
                        previous_position.1,
                        i64::from(previous.height),
                        "vertical placement",
                    )?,
                ),
                CompositionMode::SmartVertical => {
                    if let Some(stitch) = stitches.iter().find(|stitch| {
                        stitch.enabled
                            && stitch.above_source_id == previous.id
                            && stitch.below_source_id == source.id
                    }) {
                        let above_position = positions_by_id
                            .get(&stitch.above_source_id)
                            .copied()
                            .ok_or_else(|| {
                                RenderError::invalid(format!(
                                    "enabled stitch {} references an above source that is not earlier in document order",
                                    stitch.id
                                ))
                            })?;
                        (
                            checked_add_coordinate(
                                above_position.0,
                                i64::from(stitch.alignment.offset_x)
                                    + i64::from(stitch.manual_offset_adjustment.0),
                                "aligned x placement",
                            )?,
                            checked_add_coordinate(
                                above_position.1,
                                i64::from(stitch.alignment.offset_y)
                                    + i64::from(stitch.manual_offset_adjustment.1),
                                "aligned y placement",
                            )?,
                        )
                    } else {
                        // Smart vertical must never silently degrade to plain
                        // stacking: an unresolved adjacency means the user has
                        // not accepted or overridden the alignment for this
                        // pair. Reviewing the join or switching to a plain
                        // composition mode are the only valid paths forward.
                        return Err(RenderError::JoinRequiresReview {
                            above_source: previous.id.to_string(),
                            below_source: source.id.to_string(),
                        });
                    }
                }
            }
        };
        raw_positions.push(position);
        positions_by_id.insert(source.id, position);
    }

    let min_x = raw_positions.iter().map(|(x, _)| *x).min().unwrap_or(0);
    let min_y = raw_positions.iter().map(|(_, y)| *y).min().unwrap_or(0);
    let mut max_x = min_x;
    let mut max_y = min_y;
    for (source, (x, y)) in sources.iter().zip(&raw_positions) {
        max_x = max_x.max(checked_add_coordinate(
            *x,
            i64::from(source.width),
            "source right edge",
        )?);
        max_y = max_y.max(checked_add_coordinate(
            *y,
            i64::from(source.height),
            "source bottom edge",
        )?);
    }

    let width = u32::try_from(max_x - min_x).map_err(|_| {
        RenderError::Overflow("computed canvas width exceeds the supported range".into())
    })?;
    let height = u32::try_from(max_y - min_y).map_err(|_| {
        RenderError::Overflow("computed canvas height exceeds the supported range".into())
    })?;
    if width == 0 || height == 0 {
        return Err(RenderError::invalid("computed canvas has zero dimensions"));
    }

    let placements = sources
        .iter()
        .enumerate()
        .map(|(source_index, source)| {
            let (raw_x, raw_y) = raw_positions[source_index];
            let incoming_stitch = (composition_mode == CompositionMode::SmartVertical)
                .then(|| {
                    let above = source_index
                        .checked_sub(1)
                        .and_then(|index| sources.get(index))?;
                    stitches.iter().position(|stitch| {
                        stitch.enabled
                            && stitch.above_source_id == above.id
                            && stitch.below_source_id == source.id
                    })
                })
                .flatten();
            let outgoing_stitch = (composition_mode == CompositionMode::SmartVertical)
                .then(|| {
                    let below = sources.get(source_index + 1)?;
                    stitches.iter().position(|stitch| {
                        stitch.enabled
                            && stitch.above_source_id == source.id
                            && stitch.below_source_id == below.id
                    })
                })
                .flatten();
            PlacedSource {
                source_index,
                x: raw_x - min_x,
                y: raw_y - min_y,
                incoming_stitch,
                outgoing_stitch,
            }
        })
        .collect();

    Ok(CanvasLayout {
        width,
        height,
        placements,
    })
}

pub(crate) fn document_view(
    doc: &ProjectDocument,
    layout: &CanvasLayout,
    options: &CompositeOptions,
) -> Result<ViewRect, RenderError> {
    let (x, y, default_width, default_height) = doc
        .crop
        .map_or((0, 0, layout.width, layout.height), |crop| {
            (crop.x, crop.y, crop.width, crop.height)
        });
    let width = options.canvas_width.unwrap_or(default_width);
    let height = options.canvas_height.unwrap_or(default_height);
    if width == 0 || height == 0 {
        return Err(RenderError::invalid(
            "output canvas must have non-zero dimensions",
        ));
    }
    Ok(ViewRect {
        x: i64::from(x),
        y: i64::from(y),
        width,
        height,
    })
}

pub(crate) fn project_sources(
    project_dir: &Path,
    doc: &ProjectDocument,
) -> Vec<(SourceAsset, PathBuf)> {
    doc.sources
        .iter()
        .map(|source| (source.clone(), project_dir.join(&source.local_path)))
        .collect()
}

/// Conservatively estimates the RGBA byte footprint of removable floating
/// masks intersecting `view` that have at least one overlapping candidate
/// source, so callers can reserve budget before decoding reconstruction pixels.
pub(crate) fn estimate_reconstruction_bytes_for_view(
    sources: &[(SourceAsset, PathBuf)],
    doc: &ProjectDocument,
    layout: &CanvasLayout,
    options: &CompositeOptions,
    view: Option<ViewRect>,
) -> Result<usize, RenderError> {
    if !options.enable_floating_removal
        || doc.floating_control_mode == FloatingControlMode::PreserveEverything
    {
        return Ok(0);
    }
    let floating_policy = FloatingMaskPolicy::for_document(doc);
    let mut total_bytes = 0usize;

    for (owner_index, placement) in layout.placements.iter().enumerate() {
        let Some(stitch) = placement
            .outgoing_stitch
            .and_then(|index| doc.stitches.get(index))
        else {
            continue;
        };
        if !stitch.enabled {
            continue;
        }
        for (mask_index, mask) in stitch.floating_masks.iter().enumerate() {
            if !floating_policy.removes_mask(stitch.id, mask_index, mask) {
                continue;
            }
            let Some(clipped) = view.map_or_else(
                || Some(mask.clone()),
                |rect| clip_mask_to_view(mask, placement, rect),
            ) else {
                continue;
            };
            if clipped.width == 0 || clipped.height == 0 {
                continue;
            }
            let mask_x = placement.x.saturating_add(i64::from(clipped.x));
            let mask_y = placement.y.saturating_add(i64::from(clipped.y));
            let mask_rect = ViewRect {
                x: mask_x,
                y: mask_y,
                width: clipped.width,
                height: clipped.height,
            };
            let has_candidate =
                layout
                    .placements
                    .iter()
                    .enumerate()
                    .any(|(candidate_index, candidate)| {
                        if candidate_index == owner_index {
                            return false;
                        }
                        let Some((source, _)) = sources.get(candidate.source_index) else {
                            return false;
                        };
                        rectangles_intersect(
                            candidate.x,
                            candidate.y,
                            source.width,
                            source.height,
                            mask_rect,
                        )
                    });
            if !has_candidate {
                continue;
            }
            let mask_bytes = rgba_bytes(clipped.width, clipped.height)?;
            total_bytes = total_bytes.checked_add(mask_bytes).ok_or_else(|| {
                RenderError::Overflow(
                    "reconstruction memory estimate overflows this platform".into(),
                )
            })?;
        }
    }

    Ok(total_bytes)
}

pub(crate) fn build_reconstruction_regions_for_view(
    sources: &[(SourceAsset, PathBuf)],
    doc: &ProjectDocument,
    layout: &CanvasLayout,
    options: &CompositeOptions,
    view: Option<ViewRect>,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<Vec<ReconstructedRegion>, RenderError> {
    if !options.enable_floating_removal
        || doc.floating_control_mode == FloatingControlMode::PreserveEverything
    {
        return Ok(Vec::new());
    }
    let floating_policy = FloatingMaskPolicy::for_document(doc);

    let candidates: Vec<ReconstructionCandidate<'_>> = layout
        .placements
        .iter()
        .map(|placement| {
            let source = &sources[placement.source_index].0;
            let excluded_regions = placement
                .outgoing_stitch
                .and_then(|index| doc.stitches.get(index))
                .map_or(&[][..], |stitch| stitch.floating_masks.as_slice());
            ReconstructionCandidate {
                document_x: placement.x,
                document_y: placement.y,
                width: source.width,
                height: source.height,
                excluded_regions,
            }
        })
        .collect();

    let mut reconstructed = Vec::new();
    for placement in &layout.placements {
        if is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        let Some(stitch) = placement
            .outgoing_stitch
            .and_then(|index| doc.stitches.get(index))
        else {
            continue;
        };
        // Keep masks stay in the list so they continue to shield overlapping
        // floating regions from reconstruction; only policy-kept automatic
        // masks (the KeepOneRepresentative pick) drop out entirely.
        let mut has_removable = false;
        let active_masks: Vec<MaskRegion> = stitch
            .floating_masks
            .iter()
            .enumerate()
            .filter(|(mask_index, mask)| {
                let removes = floating_policy.removes_mask(stitch.id, *mask_index, mask);
                has_removable |= removes;
                removes || mask.mask_type == MaskType::Keep
            })
            .filter_map(|(_, mask)| {
                view.map_or_else(
                    || Some(mask.clone()),
                    |view| clip_mask_to_view(mask, placement, view),
                )
            })
            .collect();
        if !stitch.enabled || !has_removable || active_masks.is_empty() {
            continue;
        }

        let mut regions = reconstruct_obscured_regions(
            (placement.x, placement.y),
            &active_masks,
            &candidates,
            |candidate_index, x, y, width, height| -> Result<RgbaImage, RenderError> {
                if is_cancelled() {
                    return Err(RenderError::Cancelled);
                }
                let candidate_placement = &layout.placements[candidate_index];
                let (_, path) = &sources[candidate_placement.source_index];
                stitch_formats::decode_image_region(path, x, y, width, height)
                    .map_err(|error| RenderError::Invalid(error.to_string()))
            },
        )?;
        reconstructed.append(&mut regions);
    }
    Ok(reconstructed)
}

fn clip_mask_to_view(
    mask: &MaskRegion,
    placement: &PlacedSource,
    view: ViewRect,
) -> Option<MaskRegion> {
    let mask_left = placement.x.saturating_add(i64::from(mask.x));
    let mask_top = placement.y.saturating_add(i64::from(mask.y));
    let mask_right = mask_left.saturating_add(i64::from(mask.width));
    let mask_bottom = mask_top.saturating_add(i64::from(mask.height));
    let left = mask_left.max(view.x);
    let top = mask_top.max(view.y);
    let right = mask_right.min(view.x.saturating_add(i64::from(view.width)));
    let bottom = mask_bottom.min(view.y.saturating_add(i64::from(view.height)));
    if left >= right || top >= bottom {
        return None;
    }
    Some(MaskRegion {
        x: u32::try_from(left.saturating_sub(placement.x)).ok()?,
        y: u32::try_from(top.saturating_sub(placement.y)).ok()?,
        width: u32::try_from(right - left).ok()?,
        height: u32::try_from(bottom - top).ok()?,
        mask_type: mask.mask_type,
    })
}

pub(crate) fn apply_reconstruction_regions(
    destination: &mut RgbaImage,
    regions: &[ReconstructedRegion],
    view: ViewRect,
) {
    let view_right = view.x.saturating_add(i64::from(view.width));
    let view_bottom = view.y.saturating_add(i64::from(view.height));
    for region in regions {
        let region_right = region
            .document_x
            .saturating_add(i64::from(region.pixels.width()));
        let region_bottom = region
            .document_y
            .saturating_add(i64::from(region.pixels.height()));
        let left = view.x.max(region.document_x);
        let top = view.y.max(region.document_y);
        let right = view_right.min(region_right);
        let bottom = view_bottom.min(region_bottom);
        if left >= right || top >= bottom {
            continue;
        }

        for document_y in top..bottom {
            for document_x in left..right {
                let source_x = (document_x - region.document_x) as u32;
                let source_y = (document_y - region.document_y) as u32;
                let destination_x = (document_x - view.x) as u32;
                let destination_y = (document_y - view.y) as u32;
                *destination.get_pixel_mut(destination_x, destination_y) =
                    *region.pixels.get_pixel(source_x, source_y);
            }
        }
    }
}

pub(crate) fn apply_scaled_reconstruction_regions(
    destination: &mut RgbaImage,
    regions: &[ReconstructedRegion],
    view: ViewRect,
    scale: f64,
) {
    if !scale.is_finite() || scale <= 0.0 {
        return;
    }
    for region in regions {
        let width = ((f64::from(region.pixels.width()) * scale).round() as u32).max(1);
        let height = ((f64::from(region.pixels.height()) * scale).round() as u32).max(1);
        let resized = image::imageops::resize(
            &region.pixels,
            width,
            height,
            image::imageops::FilterType::Lanczos3,
        );
        let x = ((region.document_x - view.x) as f64 * scale).round() as i64;
        let y = ((region.document_y - view.y) as f64 * scale).round() as i64;
        image::imageops::overlay(destination, &resized, x, y);
    }
}

struct RegionRenderRequest<'a> {
    asset_root: &'a Path,
    sources: &'a [(SourceAsset, PathBuf)],
    stitches: &'a [Stitch],
    annotations: &'a [Annotation],
    reconstruction: &'a [ReconstructedRegion],
    layout: &'a CanvasLayout,
    view: ViewRect,
    output_y_start: i64,
    output_width: u32,
    output_height: u32,
    options: &'a CompositeOptions,
    floating_policy: &'a FloatingMaskPolicy,
    include_document_border: bool,
}

fn reconstruction_for_render(
    sources: &[(SourceAsset, PathBuf)],
    doc: &ProjectDocument,
    layout: &CanvasLayout,
    options: &CompositeOptions,
    view: ViewRect,
    cache: &mut SourceCache,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(Vec<ReconstructedRegion>, ByteBudgetReservation), RenderError> {
    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }
    // Reserve the upper-bound reconstruction footprint before decoding any
    // candidate regions so peak memory never overshoots the shared budget.
    let estimated_bytes =
        estimate_reconstruction_bytes_for_view(sources, doc, layout, options, Some(view))?;
    let pre_reservation = cache.reserve_reconstruction_bytes(estimated_bytes)?;
    let regions = build_reconstruction_regions_for_view(
        sources,
        doc,
        layout,
        options,
        Some(view),
        is_cancelled,
    )?;
    drop(pre_reservation);
    let reservation = cache.reserve_reconstruction(&regions)?;
    Ok((regions, reservation))
}

fn render_region(
    request: RegionRenderRequest<'_>,
    cache: &mut SourceCache,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<RgbaImage, RenderError> {
    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }
    let RegionRenderRequest {
        asset_root,
        sources,
        stitches,
        annotations,
        reconstruction,
        layout,
        view,
        output_y_start,
        output_width,
        output_height,
        options,
        floating_policy,
        include_document_border,
    } = request;
    let stripe_bytes = rgba_bytes(view.width, view.height)?;
    let _stripe_reservation = cache.reserve_temporary(stripe_bytes)?;
    let mut stripe = RgbaImage::from_pixel(view.width, view.height, Rgba(options.background_color));
    let decoder_limit = cache.budget_limit();

    for placement in &layout.placements {
        if is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        let (source, path) = sources.get(placement.source_index).ok_or_else(|| {
            RenderError::invalid(format!(
                "missing source path for index {}",
                placement.source_index
            ))
        })?;
        if !rectangles_intersect(placement.x, placement.y, source.width, source.height, view) {
            continue;
        }

        if cache.contains_or_load(placement.source_index, source, path)? {
            let decoded = cache
                .get(placement.source_index)
                .ok_or_else(|| RenderError::invalid("source cache lost a decoded image"))?;
            composite_decoded_source(
                &mut stripe,
                decoded,
                source,
                placement,
                stitches,
                view,
                options,
                floating_policy,
            );
        } else if has_png_signature(path)? {
            composite_streaming_png(
                &mut stripe,
                source,
                path,
                placement,
                stitches,
                view,
                options,
                floating_policy,
                decoder_limit,
                is_cancelled,
            )?;
        } else {
            let required = rgba_bytes(source.width, source.height)?;
            return Err(RenderError::SourceDecodeFailed {
                path: path.display().to_string(),
                detail: format!(
                    "requires at least {} bytes to decode and cannot be region-decoded; increase the memory budget or use PNG input",
                    required.saturating_mul(2)
                ),
            });
        }
    }

    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }
    apply_reconstruction_regions(&mut stripe, reconstruction, view);

    if options.enable_annotations && !annotations.is_empty() {
        cache.evict_sources_until(stripe_bytes);
        let visible: Vec<Annotation> = annotations
            .iter()
            .filter(|annotation| annotation.visible && annotation_intersects_view(annotation, view))
            .cloned()
            .collect();
        let shifted = shifted_annotations(&visible, view.x, view.y);
        let SourceCache {
            entries,
            annotation_assets,
            bytes,
            budget,
            ..
        } = cache;
        let mut evict_sources = || -> bool {
            let Some(oldest) = entries
                .iter()
                .min_by_key(|(_, entry)| entry.last_used)
                .map(|(key, _)| *key)
            else {
                return false;
            };
            if let Some(entry) = entries.remove(&oldest) {
                *bytes = bytes.saturating_sub(entry.bytes);
                let mut state = budget.borrow_mut();
                state.used = state.used.saturating_sub(entry.bytes);
                return true;
            }
            false
        };
        render_annotations_with_assets_at_cancellable(
            &mut stripe,
            &shifted,
            1.0,
            Some(asset_root),
            annotation_assets,
            (view.x as f64, view.y as f64),
            &mut evict_sources,
            is_cancelled,
        )?;
    }
    apply_border(
        &mut stripe,
        output_y_start,
        output_width,
        output_height,
        effective_border_width(options, include_document_border),
        options.border_color,
    );
    Ok(stripe)
}

#[expect(
    clippy::too_many_arguments,
    reason = "compositing keeps geometry, source, and render policy explicit"
)]
fn composite_decoded_source(
    destination: &mut RgbaImage,
    decoded: &RgbaImage,
    source: &SourceAsset,
    placement: &PlacedSource,
    stitches: &[Stitch],
    view: ViewRect,
    options: &CompositeOptions,
    floating_policy: &FloatingMaskPolicy,
) {
    let left = placement.x.max(view.x);
    let top = placement.y.max(view.y);
    let right = (placement.x + i64::from(source.width)).min(view.x + i64::from(view.width));
    let bottom = (placement.y + i64::from(source.height)).min(view.y + i64::from(view.height));
    let visibility =
        PlacementVisibility::new(source.width, placement, stitches, options, floating_policy);

    for doc_y in top..bottom {
        let source_y = (doc_y - placement.y) as u32;
        let destination_y = (doc_y - view.y) as u32;
        for doc_x in left..right {
            let source_x = (doc_x - placement.x) as u32;
            if !visibility.allows(source_x, source_y, doc_y) {
                continue;
            }
            let destination_x = (doc_x - view.x) as u32;
            blend_pixel(
                destination.get_pixel_mut(destination_x, destination_y),
                *decoded.get_pixel(source_x, source_y),
            );
        }
    }
}

pub(crate) fn configure_streaming_png_decoder<R: BufRead + Seek>(
    reader: R,
    hdr: bool,
    max_bytes: usize,
) -> png::Decoder<R> {
    let limits = png::Limits {
        bytes: max_bytes.clamp(1024 * 1024, STREAMING_PNG_DECODER_LIMIT_BYTES),
    };
    let mut decoder = png::Decoder::new_with_limits(reader, limits);
    let mut transformations = png::Transformations::ALPHA | png::Transformations::EXPAND;
    if !hdr {
        transformations |= png::Transformations::STRIP_16;
    }
    decoder.set_transformations(transformations);
    decoder
}

pub(crate) fn validate_streaming_png_dimensions(
    path: &Path,
    width: u32,
    height: u32,
) -> Result<(), RenderError> {
    if width == 0
        || height == 0
        || width > stitch_formats::decode::MAX_IMAGE_DIMENSION
        || height > stitch_formats::decode::MAX_IMAGE_DIMENSION
        || u64::from(width).saturating_mul(u64::from(height))
            > stitch_formats::decode::MAX_IMAGE_PIXELS
    {
        return Err(RenderError::SourceDecodeFailed {
            path: path.display().to_string(),
            detail: format!("PNG dimensions {width}x{height} exceed supported limits"),
        });
    }
    Ok(())
}

#[expect(
    clippy::too_many_arguments,
    reason = "streaming compositing keeps geometry, source, budget, cancellation, and render policy explicit"
)]
fn composite_streaming_png(
    destination: &mut RgbaImage,
    source: &SourceAsset,
    path: &Path,
    placement: &PlacedSource,
    stitches: &[Stitch],
    view: ViewRect,
    options: &CompositeOptions,
    floating_policy: &FloatingMaskPolicy,
    decoder_limit_bytes: usize,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(), RenderError> {
    let file = File::open(path)
        .map_err(|error| RenderError::io(path, format!("open PNG source: {error}")))?;
    let color_source = stitch_formats::color_source_for_path(path)
        .map_err(|error| RenderError::invalid(format!("read color metadata: {error}")))?
        .unwrap_or(stitch_formats::ColorSource::Srgb);
    let hdr = matches!(color_source, stitch_formats::ColorSource::Hdr(_));
    let decoder = configure_streaming_png_decoder(BufReader::new(file), hdr, decoder_limit_bytes);
    let mut reader = decoder
        .read_info()
        .map_err(|error| RenderError::io(path, format!("decode PNG header: {error}")))?;
    validate_streaming_png_dimensions(path, reader.info().width, reader.info().height)?;
    validate_source_dimensions(source, path, reader.info().width, reader.info().height)?;
    if reader.info().interlaced {
        return Err(RenderError::invalid(format!(
            "interlaced PNG {} cannot be region-decoded within this memory budget",
            path.display()
        )));
    }
    let (color_type, bit_depth) = reader.output_color_type();
    let sixteen_bit = bit_depth == png::BitDepth::Sixteen;
    if !sixteen_bit && bit_depth != png::BitDepth::Eight {
        return Err(RenderError::invalid(format!(
            "PNG {} is not 8/16-bit color",
            path.display()
        )));
    }
    if hdr && !sixteen_bit {
        return Err(RenderError::invalid(format!(
            "PNG {} declares an HDR transfer but is not 16-bit",
            path.display()
        )));
    }
    let normalizer = color_source.build();
    let visibility =
        PlacementVisibility::new(source.width, placement, stitches, options, floating_policy);

    let source_top = (view.y - placement.y).max(0) as u32;
    let source_bottom =
        (view.y + i64::from(view.height) - placement.y).clamp(0, i64::from(source.height)) as u32;
    let source_left = (view.x - placement.x).max(0) as u32;
    let source_right =
        (view.x + i64::from(view.width) - placement.x).clamp(0, i64::from(source.width)) as u32;
    let span = source_right.saturating_sub(source_left) as usize;
    let mut row_rgba = Vec::<u8>::with_capacity(span.saturating_mul(4));
    let mut row16 = Vec::<u16>::with_capacity(if hdr { span.saturating_mul(4) } else { 0 });

    for source_y in 0..source_bottom {
        if source_y.is_multiple_of(STREAM_CANCEL_CHECK_ROWS) && is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        let row = reader
            .next_row()
            .map_err(|error| RenderError::io(path, format!("decode PNG row: {error}")))?
            .ok_or_else(|| {
                RenderError::invalid(format!(
                    "PNG {} ended before row {source_y}",
                    path.display()
                ))
            })?;
        if source_y < source_top || span == 0 {
            continue;
        }
        let doc_y = placement.y + i64::from(source_y);
        let destination_y = (doc_y - view.y) as u32;
        if hdr {
            tone_mapped_row16_into(
                row.data(),
                color_type,
                source_left,
                source_right,
                &normalizer,
                &mut row16,
                &mut row_rgba,
            )?;
        } else {
            normalize_png_row_rgba(
                row.data(),
                color_type,
                source_left,
                source_right,
                &normalizer,
                &mut row_rgba,
            )?;
        }
        for (offset, pixel_bytes) in row_rgba.chunks_exact(4).enumerate() {
            let source_x = source_left + offset as u32;
            if !visibility.allows(source_x, source_y, doc_y) {
                continue;
            }
            let doc_x = placement.x + i64::from(source_x);
            let destination_x = (doc_x - view.x) as u32;
            blend_pixel(
                destination.get_pixel_mut(destination_x, destination_y),
                Rgba([
                    pixel_bytes[0],
                    pixel_bytes[1],
                    pixel_bytes[2],
                    pixel_bytes[3],
                ]),
            );
        }
    }
    Ok(())
}

/// Decodes `[start_x, end_x)` of an 8-bit PNG row into RGBA8 and runs
/// color-space normalization once per row instead of once per pixel.
pub(crate) fn normalize_png_row_rgba(
    samples: &[u8],
    color_type: png::ColorType,
    start_x: u32,
    end_x: u32,
    normalizer: &stitch_formats::ColorNormalizer,
    row_rgba: &mut Vec<u8>,
) -> Result<(), RenderError> {
    let span = end_x.saturating_sub(start_x) as usize;
    row_rgba.clear();
    row_rgba.reserve(span.saturating_mul(4));
    match color_type {
        png::ColorType::Rgba => {
            let start = (start_x as usize)
                .checked_mul(4)
                .ok_or_else(|| RenderError::invalid("PNG row offset overflow"))?;
            let end = (end_x as usize)
                .checked_mul(4)
                .ok_or_else(|| RenderError::invalid("PNG row offset overflow"))?;
            let slice = samples
                .get(start..end)
                .ok_or_else(|| RenderError::invalid("truncated RGBA PNG row"))?;
            row_rgba.extend_from_slice(slice);
        }
        _ => {
            for x in start_x..end_x {
                let pixel = png_row_pixel(samples, color_type, x as usize)?;
                row_rgba.extend_from_slice(&pixel.0);
            }
        }
    }
    normalizer.apply_rgba8(row_rgba);
    Ok(())
}

/// Converts `[start_x, end_x)` of one 16-bit PNG row into tone-mapped sRGB
/// working-space pixels, reusing caller scratch buffers across rows.
pub(crate) fn tone_mapped_row16_into(
    samples: &[u8],
    color_type: png::ColorType,
    start_x: u32,
    end_x: u32,
    normalizer: &stitch_formats::ColorNormalizer,
    row16: &mut Vec<u16>,
    row_rgba: &mut Vec<u8>,
) -> Result<(), RenderError> {
    let span = end_x.saturating_sub(start_x) as usize;
    row16.clear();
    row16.reserve(span.saturating_mul(4));
    for x in start_x..end_x {
        let rgba = png_row_pixel16(samples, color_type, x as usize)?;
        row16.extend_from_slice(&rgba);
    }
    row_rgba.resize(span.saturating_mul(4), 0);
    match normalizer {
        stitch_formats::ColorNormalizer::Hdr(transfer) => {
            normalizer.apply_rgba16_to_rgba8(row16, row_rgba, *transfer);
        }
        _ => {
            for (pixel16, pixel8) in row16.chunks_exact(4).zip(row_rgba.chunks_exact_mut(4)) {
                for channel in 0..4 {
                    pixel8[channel] = (pixel16[channel] / 257) as u8;
                }
            }
        }
    }
    Ok(())
}

fn png_row_pixel16(
    samples: &[u8],
    color_type: png::ColorType,
    index: usize,
) -> Result<[u16; 4], RenderError> {
    let sample = |offset: usize| -> Result<u16, RenderError> {
        let pair = samples
            .get(offset..offset + 2)
            .ok_or_else(|| RenderError::invalid("PNG row buffer exhausted"))?;
        Ok(u16::from_be_bytes([pair[0], pair[1]]))
    };
    match color_type {
        png::ColorType::Rgba => {
            let offset = index
                .checked_mul(8)
                .ok_or_else(|| RenderError::invalid("PNG pixel index overflow"))?;
            Ok([
                sample(offset)?,
                sample(offset + 2)?,
                sample(offset + 4)?,
                sample(offset + 6)?,
            ])
        }
        png::ColorType::Rgb => {
            let offset = index
                .checked_mul(6)
                .ok_or_else(|| RenderError::invalid("PNG pixel index overflow"))?;
            Ok([
                sample(offset)?,
                sample(offset + 2)?,
                sample(offset + 4)?,
                65_535,
            ])
        }
        png::ColorType::Grayscale => {
            let offset = index
                .checked_mul(2)
                .ok_or_else(|| RenderError::invalid("PNG pixel index overflow"))?;
            let value = sample(offset)?;
            Ok([value, value, value, 65_535])
        }
        png::ColorType::GrayscaleAlpha => {
            let offset = index
                .checked_mul(4)
                .ok_or_else(|| RenderError::invalid("PNG pixel index overflow"))?;
            let value = sample(offset)?;
            Ok([value, value, value, sample(offset + 2)?])
        }
        png::ColorType::Indexed => Err(RenderError::invalid(
            "palette PNG was not expanded to RGBA; refusing to misread pixels",
        )),
    }
}

/// Precomputed per-column seam threshold and floating-mask lookup for a placed
/// source so pixel visibility executes in `O(1)` per pixel (`O(W*H)` per
/// placement) instead of scanning the seam polyline on every pixel.
pub(crate) struct PlacementVisibility<'a> {
    seam_min_doc_y: Option<Vec<f64>>,
    outgoing_masks: Option<(Uuid, &'a [MaskRegion])>,
    remove_floating: bool,
    floating_policy: &'a FloatingMaskPolicy,
}

impl<'a> PlacementVisibility<'a> {
    pub(crate) fn new(
        source_width: u32,
        placement: &PlacedSource,
        stitches: &'a [Stitch],
        options: &CompositeOptions,
        floating_policy: &'a FloatingMaskPolicy,
    ) -> Self {
        let seam_min_doc_y = if options.enable_seams {
            placement.incoming_stitch.and_then(|stitch_index| {
                let stitch = &stitches[stitch_index];
                let effective_offset_x = stitch
                    .alignment
                    .offset_x
                    .saturating_add(stitch.manual_offset_adjustment.0);
                let effective_offset_y = stitch
                    .alignment
                    .offset_y
                    .saturating_add(stitch.manual_offset_adjustment.1);
                let above_origin_y = placement.y - i64::from(effective_offset_y);
                build_seam_y_lut(
                    &stitch.seam_path,
                    source_width,
                    effective_offset_x,
                    above_origin_y,
                )
            })
        } else {
            None
        };

        let outgoing_masks = placement
            .outgoing_stitch
            .map(|stitch_index| &stitches[stitch_index])
            .filter(|stitch| !stitch.floating_masks.is_empty())
            .map(|stitch| (stitch.id, stitch.floating_masks.as_slice()));

        Self {
            seam_min_doc_y,
            outgoing_masks,
            remove_floating: options.enable_floating_removal,
            floating_policy,
        }
    }

    #[inline]
    pub(crate) fn allows(&self, source_x: u32, source_y: u32, document_y: i64) -> bool {
        if let Some(lut) = &self.seam_min_doc_y {
            if let Some(&min_y) = lut.get(source_x as usize) {
                if (document_y as f64) < min_y {
                    return false;
                }
            }
        }
        let Some((stitch_id, masks)) = self.outgoing_masks else {
            return true;
        };
        mask_allows_pixel(
            masks,
            stitch_id,
            source_x,
            source_y,
            self.remove_floating,
            self.floating_policy,
        )
    }
}

/// Precomputes `above_origin_y + seam_y(source_x + effective_offset_x)` for
/// every column `0..source_width` in `O(W + P)` for monotonic seam paths.
pub(crate) fn build_seam_y_lut(
    path: &[(f64, f64)],
    source_width: u32,
    effective_offset_x: i32,
    above_origin_y: i64,
) -> Option<Vec<f64>> {
    if path.is_empty() || source_width == 0 {
        return None;
    }
    let width = source_width as usize;
    let mut lut = Vec::with_capacity(width);
    if path.len() == 1 {
        lut.resize(width, above_origin_y as f64 + path[0].1);
        return Some(lut);
    }
    let monotonic = path.windows(2).all(|pair| pair[0].0 <= pair[1].0);
    if monotonic {
        let mut segment = 0usize;
        let last_segment = path.len() - 2;
        let first = path[0];
        let last = path[path.len() - 1];
        for source_x in 0..source_width {
            let x = f64::from(source_x) + f64::from(effective_offset_x);
            while segment < last_segment && x > path[segment + 1].0 {
                segment += 1;
            }
            let seam_y = if x < first.0 {
                first.1
            } else if x > last.0 {
                last.1
            } else {
                let (x0, y0) = path[segment];
                let (x1, y1) = path[segment + 1];
                if (x1 - x0).abs() <= f64::EPSILON {
                    (y0 + y1) * 0.5
                } else {
                    let t = (x - x0) / (x1 - x0);
                    y0 + (y1 - y0) * t
                }
            };
            lut.push(above_origin_y as f64 + seam_y);
        }
        return Some(lut);
    }
    for source_x in 0..source_width {
        let x = f64::from(source_x) + f64::from(effective_offset_x);
        let seam_y = seam_y_at(path, x)?;
        lut.push(above_origin_y as f64 + seam_y);
    }
    Some(lut)
}

fn mask_allows_pixel(
    masks: &[MaskRegion],
    stitch_id: Uuid,
    source_x: u32,
    source_y: u32,
    remove_floating: bool,
    floating_policy: &FloatingMaskPolicy,
) -> bool {
    let mut ignored = false;
    for (mask_index, mask) in masks.iter().enumerate() {
        let contains = source_x >= mask.x
            && source_y >= mask.y
            && source_x < mask.x.saturating_add(mask.width)
            && source_y < mask.y.saturating_add(mask.height);
        if !contains {
            continue;
        }
        match mask.mask_type {
            MaskType::Keep => return true,
            MaskType::Ignore => ignored = true,
            // The KeepOneRepresentative pick behaves exactly like a
            // user-authored Keep mask for its pixels. All other policy-kept
            // masks (PreserveEverything) fall through as no-ops, preserving
            // the historic Ignore ordering semantics.
            MaskType::FloatingControl
                if floating_policy.kept_representative(stitch_id, mask_index) =>
            {
                return true;
            }
            MaskType::FloatingControl if remove_floating => ignored = true,
            MaskType::FloatingControl => {}
        }
    }
    !ignored
}

pub(crate) fn seam_y_at(path: &[(f64, f64)], x: f64) -> Option<f64> {
    let first = *path.first()?;
    if path.len() == 1 {
        return Some(first.1);
    }
    for pair in path.windows(2) {
        let (x0, y0) = pair[0];
        let (x1, y1) = pair[1];
        if x >= x0.min(x1) && x <= x0.max(x1) {
            if (x1 - x0).abs() <= f64::EPSILON {
                return Some((y0 + y1) / 2.0);
            }
            let t = (x - x0) / (x1 - x0);
            return Some(y0 + (y1 - y0) * t);
        }
    }
    path.iter()
        .min_by(|left, right| (left.0 - x).abs().total_cmp(&(right.0 - x).abs()))
        .map(|(_, y)| *y)
}

pub(crate) fn png_row_pixel(
    row: &[u8],
    color_type: png::ColorType,
    x: usize,
) -> Result<Rgba<u8>, RenderError> {
    let pixel = match color_type {
        png::ColorType::Rgba => {
            let offset = x.saturating_mul(4);
            Rgba([
                *row.get(offset)
                    .ok_or(RenderError::invalid("truncated RGBA PNG row"))?,
                *row.get(offset + 1)
                    .ok_or(RenderError::invalid("truncated RGBA PNG row"))?,
                *row.get(offset + 2)
                    .ok_or(RenderError::invalid("truncated RGBA PNG row"))?,
                *row.get(offset + 3)
                    .ok_or(RenderError::invalid("truncated RGBA PNG row"))?,
            ])
        }
        png::ColorType::Rgb => {
            let offset = x.saturating_mul(3);
            Rgba([
                *row.get(offset)
                    .ok_or(RenderError::invalid("truncated RGB PNG row"))?,
                *row.get(offset + 1)
                    .ok_or(RenderError::invalid("truncated RGB PNG row"))?,
                *row.get(offset + 2)
                    .ok_or(RenderError::invalid("truncated RGB PNG row"))?,
                255,
            ])
        }
        png::ColorType::GrayscaleAlpha => {
            let offset = x.saturating_mul(2);
            let value = *row
                .get(offset)
                .ok_or(RenderError::invalid("truncated grayscale-alpha PNG row"))?;
            Rgba([
                value,
                value,
                value,
                *row.get(offset + 1)
                    .ok_or(RenderError::invalid("truncated grayscale-alpha PNG row"))?,
            ])
        }
        png::ColorType::Grayscale => {
            let value = *row
                .get(x)
                .ok_or(RenderError::invalid("truncated grayscale PNG row"))?;
            Rgba([value, value, value, 255])
        }
        png::ColorType::Indexed => {
            return Err(RenderError::invalid(
                "palette PNG was not expanded to RGBA; refusing to misread pixels",
            ));
        }
    };
    Ok(pixel)
}

pub(crate) fn blend_pixel(destination: &mut Rgba<u8>, source: Rgba<u8>) {
    let source_alpha = u32::from(source[3]);
    if source_alpha == 255 {
        *destination = source;
        return;
    }
    if source_alpha == 0 {
        return;
    }
    let destination_alpha = u32::from(destination[3]);
    let inverse_source = 255 - source_alpha;
    let output_alpha = source_alpha + (destination_alpha * inverse_source + 127) / 255;
    if output_alpha == 0 {
        *destination = Rgba([0, 0, 0, 0]);
        return;
    }
    // Blend in linear light so semi-transparent seams and borders mix
    // physically; the sRGB working space is re-applied per channel.
    let out_alpha = f64::from(output_alpha) / 255.0;
    let source_alpha = f64::from(source_alpha) / 255.0;
    let destination_alpha = f64::from(destination_alpha) / 255.0;
    for channel in 0..3 {
        let source_linear = stitch_formats::srgb_to_linear(source[channel]);
        let destination_linear = stitch_formats::srgb_to_linear(destination[channel]);
        let premultiplied = source_linear * source_alpha
            + destination_linear * destination_alpha * (1.0 - source_alpha);
        destination[channel] = stitch_formats::linear_to_srgb(premultiplied / out_alpha);
    }
    destination[3] = output_alpha as u8;
}

pub(crate) fn shifted_annotations(
    annotations: &[Annotation],
    x_offset: i64,
    y_offset: i64,
) -> Vec<Annotation> {
    annotations
        .iter()
        .map(|annotation| {
            let mut shifted = annotation.clone();
            shifted.geometry.x -= x_offset as f64;
            shifted.geometry.y -= y_offset as f64;
            if let Some(points) = shifted.geometry.points.as_mut() {
                for (x, y) in points {
                    *x -= x_offset as f64;
                    *y -= y_offset as f64;
                }
            }
            shifted
        })
        .collect()
}

pub(crate) fn effective_border_width(
    options: &CompositeOptions,
    include_document_border: bool,
) -> u32 {
    if options.border_width > 0 {
        options.border_width
    } else {
        u32::from(include_document_border)
    }
}

/// Paint the export border onto a cropped, already-resized stripe. The border
/// occupies output rows `[0, width)` and `[height - width, height)` plus the
/// side columns, matching `apply_border` semantics but in output pixels.
fn paint_scaled_border(
    crop: &mut [u8],
    output_width: u32,
    output_y_start: u32,
    output_height: u32,
    border_width: u32,
    color: [u8; 4],
) {
    let border_width = border_width
        .min(output_width.div_ceil(2))
        .min(output_height.div_ceil(2));
    if border_width == 0 {
        return;
    }
    let row_bytes = output_width as usize * 4;
    for (local_y, row) in crop.chunks_exact_mut(row_bytes).enumerate() {
        let output_y = output_y_start.saturating_add(local_y as u32);
        let top_or_bottom =
            output_y < border_width || output_y >= output_height.saturating_sub(border_width);
        if top_or_bottom {
            for pixel in row.chunks_exact_mut(4) {
                pixel.copy_from_slice(&color);
            }
        } else {
            let side = border_width as usize;
            for (index, pixel) in row.chunks_exact_mut(4).enumerate() {
                if index < side || index >= output_width.saturating_sub(border_width) as usize {
                    pixel.copy_from_slice(&color);
                }
            }
        }
    }
}

pub(crate) fn apply_border(
    stripe: &mut RgbaImage,
    output_y_start: i64,
    output_width: u32,
    output_height: u32,
    border_width: u32,
    color: [u8; 4],
) {
    let border_width = border_width
        .min(output_width.div_ceil(2))
        .min(output_height.div_ceil(2));
    if border_width == 0 {
        return;
    }
    let color = Rgba(color);
    for local_y in 0..stripe.height() {
        let output_y = output_y_start.saturating_add(i64::from(local_y));
        let top_or_bottom = output_y < i64::from(border_width)
            || output_y >= i64::from(output_height.saturating_sub(border_width));
        for x in 0..stripe.width() {
            if top_or_bottom || x < border_width || x >= output_width.saturating_sub(border_width) {
                stripe.put_pixel(x, local_y, color);
            }
        }
    }
}

pub fn render_to_file(
    project_dir: &Path,
    doc: &ProjectDocument,
    output_path: &Path,
    options: &CompositeOptions,
) -> Result<(), RenderError> {
    render_to_file_with_progress(project_dir, doc, output_path, options, |_, _| true)
}

/// Renders an export while reporting rows completed after each rendered stripe.
/// The callback returns `false` to cancel before the next stripe is committed.
pub fn render_to_file_with_progress<F>(
    project_dir: &Path,
    doc: &ProjectDocument,
    output_path: &Path,
    options: &CompositeOptions,
    progress: F,
) -> Result<(), RenderError>
where
    F: FnMut(u32, u32) -> bool,
{
    render_to_file_cancellable(project_dir, doc, output_path, options, progress, || false)
}

/// Renders an export while reporting rows completed after each rendered stripe
/// and polling `is_cancelled` during reconstruction, streaming decode,
/// annotations/inpainting, and spool encoding for responsive cancellation.
pub fn render_to_file_cancellable<F, C>(
    project_dir: &Path,
    doc: &ProjectDocument,
    output_path: &Path,
    options: &CompositeOptions,
    mut progress: F,
    mut is_cancelled: C,
) -> Result<(), RenderError>
where
    F: FnMut(u32, u32) -> bool,
    C: FnMut() -> bool,
{
    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }
    let mut effective_options = options.clone();
    if doc.floating_control_mode == FloatingControlMode::PreserveEverything {
        effective_options.enable_floating_removal = false;
    }
    let options = &effective_options;
    validate_render_request(doc, options)?;
    if options.enable_annotations {
        validate_annotations_for_render(&doc.annotations)?;
    }
    let layout = build_layout(doc, options)?;
    let view = document_view(doc, &layout, options)?;
    let budget = options
        .memory_budget_mb
        .checked_mul(1024 * 1024)
        .ok_or_else(|| RenderError::Overflow("memory budget overflows this platform".into()))?;
    if budget == 0 {
        return Err(RenderError::MemoryBudgetExceeded(
            "memory budget must be greater than zero".into(),
        ));
    }
    let sources = project_sources(project_dir, doc);
    if is_cancelled() || !progress(0, view.height) {
        return Err(RenderError::Cancelled);
    }

    if let Some(maximum) = doc.export_settings.max_dimension {
        if maximum == 0 {
            return Err(RenderError::invalid(
                "maximum export dimension must be greater than zero",
            ));
        }
        if view.width.max(view.height) > maximum {
            return render_scaled_export(
                project_dir,
                &sources,
                doc,
                &layout,
                view,
                output_path,
                options,
                budget,
                &mut progress,
                &mut is_cancelled,
            );
        }
    }

    match doc.export_settings.format {
        ExportFormat::Png => render_streaming_png(
            project_dir,
            &sources,
            doc,
            &layout,
            view,
            output_path,
            options,
            budget,
            &mut progress,
            &mut is_cancelled,
        )?,
        ExportFormat::SlicedPng => render_streaming_slices(
            project_dir,
            &sources,
            doc,
            &layout,
            view,
            output_path,
            options,
            budget,
            &mut progress,
            &mut is_cancelled,
        )?,
        ExportFormat::Jpeg(quality) => render_streaming_jpeg(
            project_dir,
            &sources,
            doc,
            &layout,
            view,
            output_path,
            options,
            budget,
            quality,
            &mut progress,
            &mut is_cancelled,
        )?,
        ExportFormat::Webp => render_streaming_webp(
            project_dir,
            &sources,
            doc,
            &layout,
            view,
            output_path,
            options,
            budget,
            &mut progress,
            &mut is_cancelled,
        )?,
        ExportFormat::Pdf => render_multipage_pdf(
            project_dir,
            &sources,
            doc,
            &layout,
            view,
            output_path,
            options,
            budget,
            &mut progress,
            &mut is_cancelled,
        )?,
    }

    info!(
        "Rendered {}x{} canvas within {} MiB budget",
        view.width,
        options.canvas_height.unwrap_or(view.height),
        options.memory_budget_mb
    );
    Ok(())
}

/// Computes the padded stripe `ViewRect` clamped to `[0, document_view.height]`
/// along with the top padding row count so top/bottom document edges never
/// introduce synthetic out-of-bounds white padding.
fn clamped_stripe_window(
    document_view: ViewRect,
    global_y: u32,
    height: u32,
    padding: u32,
) -> (ViewRect, u32) {
    let stripe_top = global_y.saturating_sub(padding);
    let stripe_bottom = global_y
        .saturating_add(height)
        .saturating_add(padding)
        .min(document_view.height);
    let top_pad = global_y.saturating_sub(stripe_top);
    let view = ViewRect {
        x: document_view.x,
        y: document_view.y + i64::from(stripe_top),
        width: document_view.width,
        height: stripe_bottom.saturating_sub(stripe_top),
    };
    (view, top_pad)
}

#[expect(
    clippy::too_many_arguments,
    reason = "PNG streaming keeps render geometry, policy, progress, and cancellation explicit"
)]
fn render_streaming_png(
    project_dir: &Path,
    sources: &[(SourceAsset, PathBuf)],
    doc: &ProjectDocument,
    layout: &CanvasLayout,
    view: ViewRect,
    output_path: &Path,
    options: &CompositeOptions,
    budget: usize,
    progress: &mut dyn FnMut(u32, u32) -> bool,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(), RenderError> {
    let annotation_padding = if options.enable_annotations {
        maximum_annotation_padding(&doc.annotations, 1.0)
    } else {
        0
    };
    let plan = stripe_plan(
        view.width,
        view.height,
        maximum_source_width(sources),
        budget,
        options.enable_annotations && !doc.annotations.is_empty(),
        annotation_padding,
        0,
    )?;
    let mut cache = SourceCache::new(plan.cache_bytes, budget);

    let pending = PendingPath::file(output_path)?;
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(pending.path())
        .io_context(pending.path())?;
    write_png_rows(
        BufWriter::new(file),
        project_dir,
        sources,
        doc,
        layout,
        view,
        0,
        view.height,
        options,
        plan.height,
        &mut cache,
        annotation_padding,
        progress,
        is_cancelled,
    )?;
    sync_file(pending.path())?;
    pending.commit(output_path)
}

#[expect(
    clippy::too_many_arguments,
    reason = "streaming encoder state is explicit to preserve bounded-memory and atomic-output invariants"
)]
fn write_png_rows(
    writer: BufWriter<File>,
    asset_root: &Path,
    sources: &[(SourceAsset, PathBuf)],
    doc: &ProjectDocument,
    layout: &CanvasLayout,
    document_view: ViewRect,
    output_y_start: u32,
    image_height: u32,
    options: &CompositeOptions,
    stripe_height: u32,
    cache: &mut SourceCache,
    annotation_padding: u32,
    progress: &mut dyn FnMut(u32, u32) -> bool,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(), RenderError> {
    let mut encoder = png::Encoder::new(writer, document_view.width, image_height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    let writer = encoder
        .write_header()
        .map_err(|error| RenderError::invalid(format!("write PNG header: {error}")))?;
    let mut stream = writer
        .into_stream_writer_with_size(16 * 1024)
        .map_err(|error| RenderError::invalid(format!("start PNG stream: {error}")))?;

    let mut local_y = 0u32;
    let floating_policy = FloatingMaskPolicy::for_document(doc);
    let row_bytes = rgba_bytes(document_view.width, 1)?;
    while local_y < image_height {
        if is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        let height = stripe_height.min(image_height - local_y);
        let global_y = output_y_start.saturating_add(local_y);
        let (stripe_view, top_pad) =
            clamped_stripe_window(document_view, global_y, height, annotation_padding);
        let (reconstruction, _reconstruction_budget) = reconstruction_for_render(
            sources,
            doc,
            layout,
            options,
            stripe_view,
            cache,
            is_cancelled,
        )?;
        let stripe = render_region(
            RegionRenderRequest {
                asset_root,
                sources,
                stitches: &doc.stitches,
                annotations: &doc.annotations,
                reconstruction: &reconstruction,
                layout,
                view: stripe_view,
                output_y_start: i64::from(global_y) - i64::from(top_pad),
                output_width: document_view.width,
                output_height: document_view.height,
                options,
                floating_policy: &floating_policy,
                include_document_border: doc.export_settings.include_borders,
            },
            cache,
            is_cancelled,
        )?;
        let start = usize::try_from(top_pad)
            .ok()
            .and_then(|padding| padding.checked_mul(row_bytes))
            .ok_or_else(|| {
                RenderError::invalid("annotation stripe row offset overflows this platform")
            })?;
        let end = start
            .checked_add(
                usize::try_from(height)
                    .ok()
                    .and_then(|height| height.checked_mul(row_bytes))
                    .ok_or_else(|| {
                        RenderError::Overflow(
                            "annotation stripe byte count overflows this platform".into(),
                        )
                    })?,
            )
            .ok_or_else(|| {
                RenderError::invalid("annotation stripe byte range overflows this platform")
            })?;
        stream
            .write_all(&stripe.as_raw()[start..end])
            .map_err(|error| RenderError::invalid(format!("write PNG rows: {error}")))?;
        local_y += height;
        let completed_y = output_y_start.saturating_add(local_y);
        if is_cancelled() || !progress(completed_y, document_view.height) {
            return Err(RenderError::Cancelled);
        }
    }
    stream
        .finish()
        .map_err(|error| RenderError::invalid(format!("finish PNG stream: {error}")))
}

#[expect(
    clippy::too_many_arguments,
    reason = "sliced streaming keeps render geometry, policy, progress, and cancellation explicit"
)]
fn render_streaming_slices(
    project_dir: &Path,
    sources: &[(SourceAsset, PathBuf)],
    doc: &ProjectDocument,
    layout: &CanvasLayout,
    view: ViewRect,
    output_path: &Path,
    options: &CompositeOptions,
    budget: usize,
    progress: &mut dyn FnMut(u32, u32) -> bool,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(), RenderError> {
    let slice_height = doc.export_settings.slice_height.unwrap_or(4096);
    if slice_height == 0 {
        return Err(RenderError::invalid(
            "slice height must be greater than zero",
        ));
    }
    let annotation_padding = if options.enable_annotations {
        maximum_annotation_padding(&doc.annotations, 1.0)
    } else {
        0
    };
    let plan = stripe_plan(
        view.width,
        slice_height.min(view.height),
        maximum_source_width(sources),
        budget,
        options.enable_annotations && !doc.annotations.is_empty(),
        annotation_padding,
        0,
    )?;
    let pending = PendingPath::directory(output_path)?;
    let mut cache = SourceCache::new(plan.cache_bytes, budget);
    let mut y = 0u32;
    let mut index = 0u32;
    while y < view.height {
        if is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        let height = slice_height.min(view.height - y);
        let path = pending.path().join(format!("slice_{index:04}.png"));
        let file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&path)
            .map_err(|error| RenderError::io(&path, format!("create slice: {error}")))?;
        write_png_rows(
            BufWriter::new(file),
            project_dir,
            sources,
            doc,
            layout,
            view,
            y,
            height,
            options,
            plan.height,
            &mut cache,
            annotation_padding,
            progress,
            is_cancelled,
        )?;
        sync_file(&path)?;
        y += height;
        index += 1;
    }
    pending.commit(output_path)
}

#[expect(
    clippy::too_many_arguments,
    reason = "scaled export keeps render geometry, policy, progress, and cancellation explicit"
)]
fn render_scaled_export(
    project_dir: &Path,
    sources: &[(SourceAsset, PathBuf)],
    doc: &ProjectDocument,
    layout: &CanvasLayout,
    view: ViewRect,
    output_path: &Path,
    options: &CompositeOptions,
    budget: usize,
    progress: &mut dyn FnMut(u32, u32) -> bool,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(), RenderError> {
    let maximum = doc
        .export_settings
        .max_dimension
        .ok_or_else(|| RenderError::invalid("scaled export requires a maximum dimension"))?;
    let scale = f64::from(maximum) / f64::from(view.width.max(view.height));
    let output_width = ((f64::from(view.width) * scale).round() as u32).max(1);
    let output_height = ((f64::from(view.height) * scale).round() as u32).max(1);
    match doc.export_settings.format {
        ExportFormat::Jpeg(_) => validate_jpeg_output_dimensions(output_width, output_height)?,
        ExportFormat::Webp => {
            validate_webp_output_dimensions(output_width, output_height)?;
            let webp_required = rgba_bytes(output_width, output_height)?
                .checked_add(CODEC_FIXED_OVERHEAD)
                .ok_or_else(|| {
                    RenderError::Overflow("WebP memory estimate overflows this platform".into())
                })?;
            if webp_required > budget {
                return Err(RenderError::MemoryBudgetExceeded(format!(
                    "WebP export requires an estimated {webp_required} bytes, exceeding the configured {budget}-byte memory budget"
                )));
            }
        }
        _ => {}
    }
    // Lanczos3's support is three output rows, so each source stripe is
    // rendered with `pad` extra rows above and below to give the filter
    // cross-stripe context. The resized rows are then cropped back to the
    // exact output-row range, which makes scaled exports invariant to the
    // stripe plan: every boundary sees the same neighborhood as a
    // whole-canvas resize.
    let lanczos_support = 3.0f64;
    let lanczos_pad = (lanczos_support / scale).ceil().max(1.0) as u32;
    let annotation_pad = if options.enable_annotations {
        maximum_annotation_padding(&doc.annotations, 1.0)
    } else {
        0
    };
    let pad = lanczos_pad.saturating_add(annotation_pad);
    let plan = scaled_stripe_plan(
        view.width,
        view.height,
        maximum_source_width(sources),
        output_width,
        scale,
        budget,
        options.enable_annotations && !doc.annotations.is_empty(),
        pad,
    )?;
    let mut cache = SourceCache::new(plan.cache_bytes, budget);
    let spool_path = temporary_sibling(output_path, "scaled-spool")?;
    let result = (|| -> Result<(), RenderError> {
        let spool_file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&spool_path)
            .map_err(|error| {
                RenderError::invalid(format!("create scaled export spool: {error}"))
            })?;
        let mut spool = BufWriter::new(spool_file);
        let mut y = 0u32;
        let floating_policy = FloatingMaskPolicy::for_document(doc);
        let border_width = effective_border_width(options, doc.export_settings.include_borders);
        let scaled_border = if border_width == 0 {
            0
        } else {
            (f64::from(border_width) * scale).round().max(1.0) as u32
        };
        let output_row_bytes = rgba_bytes(output_width, 1)?;
        while y < view.height {
            if is_cancelled() {
                return Err(RenderError::Cancelled);
            }
            let height = plan.height.min(view.height - y);
            // The border is painted after resizing so it stays crisp and is
            // positioned in output pixels instead of bleeding through the
            // padded filter context.
            let mut border_options = options.clone();
            border_options.border_width = 0;
            let padded_top = y.saturating_sub(pad);
            let padded_bottom = (y.saturating_add(height).saturating_add(pad)).min(view.height);
            let render_view = ViewRect {
                x: view.x,
                y: view.y + i64::from(padded_top),
                width: view.width,
                height: padded_bottom - padded_top,
            };
            let (reconstruction, _reconstruction_budget) = reconstruction_for_render(
                sources,
                doc,
                layout,
                &border_options,
                render_view,
                &mut cache,
                is_cancelled,
            )?;
            let stripe = render_region(
                RegionRenderRequest {
                    asset_root: project_dir,
                    sources,
                    stitches: &doc.stitches,
                    annotations: &doc.annotations,
                    reconstruction: &reconstruction,
                    layout,
                    view: render_view,
                    output_y_start: i64::from(padded_top),
                    output_width: view.width,
                    output_height: view.height,
                    options: &border_options,
                    floating_policy: &floating_policy,
                    include_document_border: false,
                },
                &mut cache,
                is_cancelled,
            )?;
            if is_cancelled() {
                return Err(RenderError::Cancelled);
            }
            let target_top_padded =
                ((f64::from(padded_top) * scale).round() as u32).min(output_height);
            let target_bottom_padded = ((f64::from(padded_bottom) * scale).round() as u32)
                .min(output_height)
                .max(target_top_padded.saturating_add(1));
            let resized = image::imageops::resize(
                &stripe,
                output_width,
                target_bottom_padded - target_top_padded,
                image::imageops::FilterType::Lanczos3,
            );
            let crop_top =
                ((f64::from(y) * scale).round() as u32).saturating_sub(target_top_padded);
            let crop_bottom = if y + height == view.height {
                output_height - target_top_padded
            } else {
                ((f64::from(y + height) * scale).round() as u32)
                    .min(output_height)
                    .saturating_sub(target_top_padded)
            };
            if crop_bottom > crop_top {
                let mut raw = resized.into_raw();
                let byte_start = (crop_top as usize)
                    .checked_mul(output_row_bytes)
                    .ok_or_else(|| {
                        RenderError::Overflow("scaled stripe start offset overflows".into())
                    })?;
                let byte_end = (crop_bottom as usize)
                    .checked_mul(output_row_bytes)
                    .ok_or_else(|| {
                        RenderError::Overflow("scaled stripe end offset overflows".into())
                    })?;
                let crop = &mut raw[byte_start..byte_end];
                paint_scaled_border(
                    crop,
                    output_width,
                    (f64::from(y) * scale).round() as u32,
                    output_height,
                    scaled_border,
                    options.border_color,
                );
                spool.write_all(crop).map_err(|error| {
                    RenderError::invalid(format!("write scaled export spool: {error}"))
                })?;
            }
            y += height;
            if is_cancelled() || !progress(y, view.height) {
                return Err(RenderError::Cancelled);
            }
        }
        spool
            .flush()
            .map_err(|error| RenderError::invalid(format!("flush scaled export spool: {error}")))?;
        drop(spool);
        drop(cache);

        let result = match doc.export_settings.format {
            ExportFormat::Png => {
                let pending = PendingPath::file(output_path)?;
                write_png_from_rgba_spool(
                    &spool_path,
                    output_width,
                    output_height,
                    pending.path(),
                    is_cancelled,
                )?;
                sync_file(pending.path())?;
                pending.commit(output_path)
            }
            ExportFormat::SlicedPng => {
                let slice_height = doc.export_settings.slice_height.unwrap_or(4096);
                write_slices_from_rgba_spool(
                    &spool_path,
                    output_width,
                    output_height,
                    slice_height,
                    output_path,
                    is_cancelled,
                )
            }
            ExportFormat::Jpeg(quality) => {
                let pending = PendingPath::file(output_path)?;
                let rgb_spool = temporary_sibling(output_path, "scaled-rgb-spool")?;
                let _rgb_spool_guard = SpoolGuard(&rgb_spool);
                convert_rgba_spool_to_rgb(
                    &spool_path,
                    &rgb_spool,
                    output_width,
                    output_height,
                    is_cancelled,
                )?;
                encode_jpeg_spool(
                    &rgb_spool,
                    output_width,
                    output_height,
                    quality,
                    pending.path(),
                    is_cancelled,
                )?;
                drop(_rgb_spool_guard);
                sync_file(pending.path())?;
                pending.commit(output_path)
            }
            ExportFormat::Webp => {
                let pending = PendingPath::file(output_path)?;
                encode_webp_from_rgba_spool(
                    &spool_path,
                    output_width,
                    output_height,
                    pending.path(),
                    is_cancelled,
                )?;
                sync_file(pending.path())?;
                pending.commit(output_path)
            }
            ExportFormat::Pdf => {
                let requested_height = doc
                    .export_settings
                    .slice_height
                    .unwrap_or(stitch_formats::pdf::MAX_PDF_PAGE_POINTS as u32);
                if requested_height == 0 {
                    return Err(RenderError::invalid(
                        "PDF page slice height must be greater than zero",
                    ));
                }
                let page_height = requested_height
                    .min(stitch_formats::pdf::MAX_PDF_PAGE_POINTS as u32)
                    .min(output_height);
                let page_count = usize::try_from(
                    output_height.saturating_add(page_height.saturating_sub(1)) / page_height,
                )
                .map_err(|_| {
                    RenderError::Overflow("PDF page count overflows this platform".into())
                })?;
                let row_bytes = u64::try_from(rgba_bytes(output_width, 1)?).map_err(|_| {
                    RenderError::Overflow("PDF row size overflows this platform".into())
                })?;
                let pending = PendingPath::file(output_path)?;
                let mut cancelled = false;
                let pdf_result = stitch_formats::pdf::multipage_pdf_stream(
                    page_count,
                    pending.path(),
                    "Stitch export",
                    |index| {
                        if is_cancelled() {
                            cancelled = true;
                            return Err(stitch_formats::FormatError::invalid_input(
                                "PDF export cancelled",
                            ));
                        }
                        let page_y = u32::try_from(index)
                            .ok()
                            .and_then(|index| index.checked_mul(page_height))
                            .ok_or_else(|| {
                                stitch_formats::FormatError::invalid_input(
                                    "PDF page offset overflows this platform",
                                )
                            })?;
                        let current_height = page_height.min(output_height - page_y);
                        let mut reader =
                            BufReader::new(File::open(&spool_path).map_err(|error| {
                                stitch_formats::FormatError::io("open scaled PDF spool", error)
                            })?);
                        reader
                            .seek(SeekFrom::Start(u64::from(page_y) * row_bytes))
                            .map_err(|error| {
                                stitch_formats::FormatError::io("seek scaled PDF spool page", error)
                            })?;
                        let page_bytes = row_bytes
                            .checked_mul(u64::from(current_height))
                            .ok_or_else(|| {
                                stitch_formats::FormatError::invalid_input(
                                    "PDF page byte count overflows this platform",
                                )
                            })?;
                        Ok(stitch_formats::pdf::PdfPageSource::from_reader(
                            output_width,
                            current_height,
                            reader.take(page_bytes),
                        ))
                    },
                );
                if cancelled {
                    return Err(RenderError::Cancelled);
                }
                pdf_result.map_err(|error| RenderError::Invalid(error.to_string()))?;
                sync_file(pending.path())?;
                pending.commit(output_path)
            }
        };
        result
    })();
    let _ = fs::remove_file(&spool_path);
    result
}

/// Composites an sRGB straight-alpha RGBA pixel over opaque white in linear
/// light, producing an sRGB RGB triplet suitable for opaque formats like JPEG.
fn composite_rgba_over_white_linear(pixel: [u8; 4]) -> [u8; 3] {
    let alpha_u8 = pixel[3];
    if alpha_u8 == 255 {
        return [pixel[0], pixel[1], pixel[2]];
    }
    if alpha_u8 == 0 {
        return [255, 255, 255];
    }
    let alpha = f64::from(alpha_u8) / 255.0;
    let inv_alpha = 1.0 - alpha;
    [
        stitch_formats::linear_to_srgb(
            stitch_formats::srgb_to_linear(pixel[0]) * alpha + inv_alpha,
        ),
        stitch_formats::linear_to_srgb(
            stitch_formats::srgb_to_linear(pixel[1]) * alpha + inv_alpha,
        ),
        stitch_formats::linear_to_srgb(
            stitch_formats::srgb_to_linear(pixel[2]) * alpha + inv_alpha,
        ),
    ]
}

#[expect(
    clippy::too_many_arguments,
    reason = "JPEG streaming keeps render geometry, policy, progress, and cancellation explicit"
)]
fn render_streaming_jpeg(
    project_dir: &Path,
    sources: &[(SourceAsset, PathBuf)],
    doc: &ProjectDocument,
    layout: &CanvasLayout,
    view: ViewRect,
    output_path: &Path,
    options: &CompositeOptions,
    budget: usize,
    quality: u8,
    progress: &mut dyn FnMut(u32, u32) -> bool,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(), RenderError> {
    // JPEG cannot address axes beyond 65535. Fail before rendering so the
    // caller can recommend scaled export, sliced PNG, or PDF instead of
    // discovering the limit after a full render.
    validate_jpeg_output_dimensions(view.width, view.height)?;
    let annotation_padding = if options.enable_annotations {
        maximum_annotation_padding(&doc.annotations, 1.0)
    } else {
        0
    };
    let plan = stripe_plan(
        view.width,
        view.height,
        maximum_source_width(sources),
        budget,
        options.enable_annotations && !doc.annotations.is_empty(),
        annotation_padding,
        rgba_bytes(view.width, 1)?,
    )?;
    let mut cache = SourceCache::new(plan.cache_bytes, budget);
    let spool_path = temporary_sibling(output_path, "jpeg-spool")?;
    let spool_file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&spool_path)
        .map_err(|error| RenderError::invalid(format!("create temporary JPEG spool: {error}")))?;
    let _spool_guard = SpoolGuard(&spool_path);
    let mut spool = BufWriter::new(spool_file);
    let row_bytes = usize::try_from(view.width)
        .ok()
        .and_then(|width| width.checked_mul(3))
        .ok_or_else(|| RenderError::invalid("JPEG dimensions overflow this platform"))?;
    let mut rgb_row = Vec::<u8>::with_capacity(row_bytes);
    let mut y = 0u32;
    let render_result = (|| -> Result<(), RenderError> {
        let floating_policy = FloatingMaskPolicy::for_document(doc);
        while y < view.height {
            if is_cancelled() {
                return Err(RenderError::Cancelled);
            }
            let height = plan.height.min(view.height - y);
            let (render_view, top_pad) = clamped_stripe_window(view, y, height, annotation_padding);
            let (reconstruction, _reconstruction_budget) = reconstruction_for_render(
                sources,
                doc,
                layout,
                options,
                render_view,
                &mut cache,
                is_cancelled,
            )?;
            let stripe = render_region(
                RegionRenderRequest {
                    asset_root: project_dir,
                    sources,
                    stitches: &doc.stitches,
                    annotations: &doc.annotations,
                    reconstruction: &reconstruction,
                    layout,
                    view: render_view,
                    output_y_start: i64::from(y) - i64::from(top_pad),
                    output_width: view.width,
                    output_height: view.height,
                    options,
                    floating_policy: &floating_policy,
                    include_document_border: doc.export_settings.include_borders,
                },
                &mut cache,
                is_cancelled,
            )?;
            for row in stripe.rows().skip(top_pad as usize).take(height as usize) {
                rgb_row.clear();
                for pixel in row {
                    rgb_row.extend_from_slice(&composite_rgba_over_white_linear(pixel.0));
                }
                spool
                    .write_all(&rgb_row)
                    .map_err(|error| RenderError::invalid(format!("write JPEG spool: {error}")))?;
            }
            y += height;
            if is_cancelled() || !progress(y, view.height) {
                return Err(RenderError::Cancelled);
            }
        }
        spool
            .flush()
            .map_err(|error| RenderError::invalid(format!("flush JPEG spool: {error}")))?;
        drop(cache);
        if fs::metadata(&spool_path)
            .map_err(|error| RenderError::invalid(format!("stat JPEG spool: {error}")))?
            .len()
            != u64::try_from(row_bytes)
                .ok()
                .and_then(|row| row.checked_mul(u64::from(view.height)))
                .ok_or_else(|| RenderError::invalid("JPEG dimensions overflow this platform"))?
        {
            return Err(RenderError::invalid(
                "JPEG spool row count did not match output dimensions",
            ));
        }
        Ok(())
    })();
    drop(spool);
    render_result?;

    let pending = PendingPath::file(output_path)?;
    encode_jpeg_spool(
        &spool_path,
        view.width,
        view.height,
        quality,
        pending.path(),
        is_cancelled,
    )?;
    drop(_spool_guard);
    sync_file(pending.path())?;
    pending.commit(output_path)
}

#[expect(
    clippy::too_many_arguments,
    reason = "WebP streaming keeps render geometry, policy, progress, and cancellation explicit"
)]
fn render_streaming_webp(
    project_dir: &Path,
    sources: &[(SourceAsset, PathBuf)],
    doc: &ProjectDocument,
    layout: &CanvasLayout,
    view: ViewRect,
    output_path: &Path,
    options: &CompositeOptions,
    budget: usize,
    progress: &mut dyn FnMut(u32, u32) -> bool,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(), RenderError> {
    validate_webp_output_dimensions(view.width, view.height)?;
    let webp_required = rgba_bytes(view.width, view.height)?
        .checked_add(CODEC_FIXED_OVERHEAD)
        .ok_or_else(|| {
            RenderError::Overflow("WebP memory estimate overflows this platform".into())
        })?;
    if webp_required > budget {
        return Err(RenderError::MemoryBudgetExceeded(format!(
            "WebP export requires an estimated {webp_required} bytes, exceeding the configured {budget}-byte memory budget"
        )));
    }
    let annotation_padding = if options.enable_annotations {
        maximum_annotation_padding(&doc.annotations, 1.0)
    } else {
        0
    };
    let plan = stripe_plan(
        view.width,
        view.height,
        maximum_source_width(sources),
        budget,
        options.enable_annotations && !doc.annotations.is_empty(),
        annotation_padding,
        0,
    )?;
    let mut cache = SourceCache::new(plan.cache_bytes, budget);
    let spool_path = temporary_sibling(output_path, "webp-spool")?;
    let spool_file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&spool_path)
        .map_err(|error| RenderError::invalid(format!("create temporary WebP spool: {error}")))?;
    let _spool_guard = SpoolGuard(&spool_path);
    let mut spool = BufWriter::new(spool_file);
    let row_bytes = rgba_bytes(view.width, 1)?;
    let mut y = 0u32;
    let render_result = (|| -> Result<(), RenderError> {
        let floating_policy = FloatingMaskPolicy::for_document(doc);
        while y < view.height {
            if is_cancelled() {
                return Err(RenderError::Cancelled);
            }
            let height = plan.height.min(view.height - y);
            let (render_view, top_pad) = clamped_stripe_window(view, y, height, annotation_padding);
            let (reconstruction, _reconstruction_budget) = reconstruction_for_render(
                sources,
                doc,
                layout,
                options,
                render_view,
                &mut cache,
                is_cancelled,
            )?;
            let stripe = render_region(
                RegionRenderRequest {
                    asset_root: project_dir,
                    sources,
                    stitches: &doc.stitches,
                    annotations: &doc.annotations,
                    reconstruction: &reconstruction,
                    layout,
                    view: render_view,
                    output_y_start: i64::from(y) - i64::from(top_pad),
                    output_width: view.width,
                    output_height: view.height,
                    options,
                    floating_policy: &floating_policy,
                    include_document_border: doc.export_settings.include_borders,
                },
                &mut cache,
                is_cancelled,
            )?;
            let start = usize::try_from(top_pad)
                .ok()
                .and_then(|padding| padding.checked_mul(row_bytes))
                .ok_or_else(|| {
                    RenderError::Overflow("WebP stripe row offset overflows this platform".into())
                })?;
            let end = start
                .checked_add(
                    usize::try_from(height)
                        .ok()
                        .and_then(|height| height.checked_mul(row_bytes))
                        .ok_or_else(|| {
                            RenderError::Overflow(
                                "WebP stripe byte count overflows this platform".into(),
                            )
                        })?,
                )
                .ok_or_else(|| {
                    RenderError::Overflow("WebP stripe byte range overflows this platform".into())
                })?;
            spool
                .write_all(&stripe.as_raw()[start..end])
                .map_err(|error| RenderError::invalid(format!("write WebP spool: {error}")))?;
            y += height;
            if is_cancelled() || !progress(y, view.height) {
                return Err(RenderError::Cancelled);
            }
        }
        spool
            .flush()
            .map_err(|error| RenderError::invalid(format!("flush WebP spool: {error}")))?;
        drop(cache);
        Ok(())
    })();
    drop(spool);
    render_result?;

    let pending = PendingPath::file(output_path)?;
    encode_webp_from_rgba_spool(
        &spool_path,
        view.width,
        view.height,
        pending.path(),
        is_cancelled,
    )?;
    drop(_spool_guard);
    sync_file(pending.path())?;
    pending.commit(output_path)
}

pub fn validate_jpeg_output_dimensions(width: u32, height: u32) -> Result<(), RenderError> {
    if width > 65_535 || height > 65_535 {
        return Err(RenderError::JpegDimensionLimit { width, height });
    }
    Ok(())
}

pub fn validate_webp_output_dimensions(width: u32, height: u32) -> Result<(), RenderError> {
    if width > MAX_WEBP_DIMENSION || height > MAX_WEBP_DIMENSION {
        return Err(RenderError::WebpDimensionLimit { width, height });
    }
    Ok(())
}

fn encode_webp_from_rgba_spool(
    spool_path: &Path,
    width: u32,
    height: u32,
    output_path: &Path,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(), RenderError> {
    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }
    let row_bytes = rgba_bytes(width, 1)?;
    let total_bytes = rgba_bytes(width, height)?;
    let actual_size = fs::metadata(spool_path)
        .map_err(|error| RenderError::invalid(format!("stat WebP spool: {error}")))?
        .len();
    if actual_size != total_bytes as u64 {
        return Err(RenderError::invalid(format!(
            "WebP spool size {actual_size} does not match expected {total_bytes} bytes"
        )));
    }

    let mut input = BufReader::new(
        File::open(spool_path)
            .map_err(|error| RenderError::invalid(format!("open WebP spool: {error}")))?,
    );
    let mut rgba = vec![0u8; total_bytes];
    for row_index in 0..height {
        if row_index.is_multiple_of(STREAM_CANCEL_CHECK_ROWS) && is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        let start = row_index as usize * row_bytes;
        input
            .read_exact(&mut rgba[start..start + row_bytes])
            .map_err(|error| RenderError::invalid(format!("read WebP spool row: {error}")))?;
    }
    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }

    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(output_path)
        .map_err(|error| RenderError::invalid(format!("create temporary WebP: {error}")))?;
    let mut writer = BufWriter::new(file);
    image::codecs::webp::WebPEncoder::new_lossless(&mut writer)
        .encode(&rgba, width, height, ExtendedColorType::Rgba8)
        .map_err(|error| RenderError::invalid(format!("WebP encode failed: {error}")))?;
    writer
        .flush()
        .map_err(|error| RenderError::invalid(format!("flush temporary WebP: {error}")))?;
    Ok(())
}

fn encode_jpeg_spool(
    spool_path: &Path,
    width: u32,
    height: u32,
    quality: u8,
    output_path: &Path,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(), RenderError> {
    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }
    let file = File::create(output_path)
        .map_err(|error| RenderError::invalid(format!("create temporary JPEG: {error}")))?;
    let mut writer = BufWriter::new(file);
    let image = SpoolRgbImage::open(spool_path, width, height, is_cancelled)?;
    let encode_result = image::codecs::jpeg::JpegEncoder::new_with_quality(&mut writer, quality)
        .encode_image(&image);
    if image.was_cancelled() {
        return Err(RenderError::Cancelled);
    }
    if let Some(error) = image.take_error() {
        return Err(RenderError::invalid(error));
    }
    encode_result.map_err(|error| RenderError::invalid(format!("JPEG encode failed: {error}")))?;
    writer
        .flush()
        .map_err(|error| RenderError::invalid(format!("flush temporary JPEG: {error}")))?;
    Ok(())
}

#[expect(
    clippy::too_many_arguments,
    reason = "PDF paging keeps render geometry, policy, progress, and cancellation explicit"
)]
fn render_multipage_pdf(
    project_dir: &Path,
    sources: &[(SourceAsset, PathBuf)],
    doc: &ProjectDocument,
    layout: &CanvasLayout,
    view: ViewRect,
    output_path: &Path,
    options: &CompositeOptions,
    budget: usize,
    progress: &mut dyn FnMut(u32, u32) -> bool,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(), RenderError> {
    let requested_height = doc
        .export_settings
        .slice_height
        .unwrap_or(stitch_formats::pdf::MAX_PDF_PAGE_POINTS as u32);
    if requested_height == 0 {
        return Err(RenderError::invalid(
            "PDF page slice height must be greater than zero",
        ));
    }
    let page_height = requested_height.min(stitch_formats::pdf::MAX_PDF_PAGE_POINTS as u32);
    // PDF pages are spooled to disk and encoded while one render stripe is
    // alive, so the page's full pixel count is deliberately not part of the
    // resident-memory estimate.
    let required = CODEC_FIXED_OVERHEAD;
    if required > budget {
        return Err(RenderError::MemoryBudgetExceeded(format!(
            "PDF export requires an estimated {required} bytes, exceeding the configured {budget}-byte memory budget"
        )));
    }
    let annotation_padding = if options.enable_annotations {
        maximum_annotation_padding(&doc.annotations, 1.0)
    } else {
        0
    };
    let plan = stripe_plan(
        view.width,
        page_height.min(view.height),
        maximum_source_width(sources),
        budget,
        options.enable_annotations && !doc.annotations.is_empty(),
        annotation_padding,
        0,
    )?;
    let mut cache = SourceCache::new(plan.cache_bytes, budget);
    let mut page_spools = TemporaryPaths::default();
    let mut page_y = 0u32;
    let floating_policy = FloatingMaskPolicy::for_document(doc);
    let row_bytes = rgba_bytes(view.width, 1)?;
    while page_y < view.height {
        if is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        let current_page_height = page_height.min(view.height - page_y);
        let page_path = temporary_sibling(output_path, &format!("pdf-page-{page_y}"))?;
        page_spools.paths.push((page_path.clone(), 0));
        let page_file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&page_path)
            .map_err(|error| RenderError::invalid(format!("create PDF page spool: {error}")))?;
        let mut page_writer = BufWriter::new(page_file);
        let mut local_y = 0u32;
        while local_y < current_page_height {
            if is_cancelled() {
                return Err(RenderError::Cancelled);
            }
            let height = plan.height.min(current_page_height - local_y);
            let global_y = page_y + local_y;
            let (render_view, top_pad) =
                clamped_stripe_window(view, global_y, height, annotation_padding);
            let (reconstruction, _reconstruction_budget) = reconstruction_for_render(
                sources,
                doc,
                layout,
                options,
                render_view,
                &mut cache,
                is_cancelled,
            )?;
            let stripe = render_region(
                RegionRenderRequest {
                    asset_root: project_dir,
                    sources,
                    stitches: &doc.stitches,
                    annotations: &doc.annotations,
                    reconstruction: &reconstruction,
                    layout,
                    view: render_view,
                    output_y_start: i64::from(global_y) - i64::from(top_pad),
                    output_width: view.width,
                    output_height: view.height,
                    options,
                    floating_policy: &floating_policy,
                    include_document_border: doc.export_settings.include_borders,
                },
                &mut cache,
                is_cancelled,
            )?;
            let start = usize::try_from(top_pad)
                .ok()
                .and_then(|padding| padding.checked_mul(row_bytes))
                .ok_or_else(|| {
                    RenderError::Overflow(
                        "annotation stripe row offset overflows this platform".into(),
                    )
                })?;
            let end = start
                .checked_add(
                    usize::try_from(height)
                        .ok()
                        .and_then(|height| height.checked_mul(row_bytes))
                        .ok_or_else(|| {
                            RenderError::Overflow(
                                "annotation stripe byte count overflows this platform".into(),
                            )
                        })?,
                )
                .ok_or_else(|| {
                    RenderError::Overflow(
                        "annotation stripe byte range overflows this platform".into(),
                    )
                })?;
            page_writer
                .write_all(&stripe.as_raw()[start..end])
                .map_err(|error| RenderError::invalid(format!("write PDF page spool: {error}")))?;
            local_y += height;
            if is_cancelled() || !progress(global_y + height, view.height) {
                return Err(RenderError::Cancelled);
            }
        }
        page_writer
            .flush()
            .map_err(|error| RenderError::invalid(format!("flush PDF page spool: {error}")))?;
        if let Some(entry) = page_spools.paths.last_mut() {
            entry.1 = current_page_height;
        }
        page_y += current_page_height;
    }
    drop(cache);

    let pending = PendingPath::file(output_path)?;
    let page_count = page_spools.paths.len();
    let mut cancelled = false;
    let pdf_result = stitch_formats::pdf::multipage_pdf_stream(
        page_count,
        pending.path(),
        "Stitch export",
        |index| {
            if is_cancelled() {
                cancelled = true;
                return Err(stitch_formats::FormatError::invalid_input(
                    "PDF export cancelled",
                ));
            }
            let (path, height) = page_spools.paths.get(index).ok_or_else(|| {
                stitch_formats::FormatError::invalid_input(format!(
                    "missing PDF page spool {index}"
                ))
            })?;
            let reader = File::open(path).map_err(|error| {
                stitch_formats::FormatError::io(
                    format!("open PDF page spool {}", path.display()),
                    error,
                )
            })?;
            Ok(stitch_formats::pdf::PdfPageSource::from_reader(
                view.width, *height, reader,
            ))
        },
    );
    drop(page_spools);
    if cancelled {
        return Err(RenderError::Cancelled);
    }
    pdf_result.map_err(|error| RenderError::Invalid(error.to_string()))?;
    sync_file(pending.path())?;
    pending.commit(output_path)
}

fn stripe_plan(
    width: u32,
    height: u32,
    codec_width: u32,
    budget: usize,
    annotations: bool,
    padding: u32,
    persistent_bytes: usize,
) -> Result<StripePlan, RenderError> {
    if width == 0 || height == 0 {
        return Err(RenderError::invalid("render dimensions must be non-zero"));
    }
    let row_bytes = rgba_bytes(width, 1)?;
    let codec_row_bytes = rgba_bytes(width.max(codec_width), 1)?;
    let codec_overhead = codec_row_bytes
        .checked_mul(6)
        .and_then(|value| value.checked_add(CODEC_FIXED_OVERHEAD))
        .ok_or_else(|| {
            RenderError::Overflow("codec memory estimate overflows this platform".into())
        })?;
    let surface_factor = if annotations { 3usize } else { 1usize };
    let fixed = persistent_bytes
        .checked_add(codec_overhead)
        .ok_or_else(|| {
            RenderError::Overflow("render memory estimate overflows this platform".into())
        })?;
    if fixed >= budget {
        return Err(RenderError::MemoryBudgetExceeded(format!(
            "configured {budget}-byte memory budget cannot hold one encoded row"
        )));
    }
    let bytes_per_rendered_row = row_bytes.checked_mul(surface_factor).ok_or_else(|| {
        RenderError::Overflow("stripe memory estimate overflows this platform".into())
    })?;
    let mut stripe_height = ((budget - fixed) / bytes_per_rendered_row)
        .min(height as usize)
        .min(DEFAULT_TILE_HEIGHT as usize) as u32;
    while stripe_height > 0 {
        let padded_height = stripe_height
            .checked_add(padding.saturating_mul(2))
            .ok_or_else(|| {
                RenderError::invalid("annotation stripe padding overflows this platform")
            })?;
        let stripe_bytes = rgba_bytes(width, padded_height)?
            .checked_mul(surface_factor)
            .ok_or_else(|| {
                RenderError::Overflow("stripe memory estimate overflows this platform".into())
            })?;
        if fixed.saturating_add(stripe_bytes) < budget {
            let reserved = fixed.checked_add(stripe_bytes).ok_or_else(|| {
                RenderError::Overflow("render memory estimate overflows this platform".into())
            })?;
            return Ok(StripePlan {
                height: stripe_height,
                cache_bytes: budget.saturating_sub(reserved),
            });
        }
        stripe_height = stripe_height.saturating_sub(1);
    }
    Err(RenderError::MemoryBudgetExceeded(format!(
        "configured {budget}-byte memory budget cannot hold one render row with annotation padding"
    )))
}

#[expect(
    clippy::too_many_arguments,
    reason = "scaled stripe planning keeps the budget model explicit"
)]
fn scaled_stripe_plan(
    source_width: u32,
    source_height: u32,
    codec_width: u32,
    output_width: u32,
    scale: f64,
    budget: usize,
    annotations: bool,
    pad: u32,
) -> Result<StripePlan, RenderError> {
    let baseline = stripe_plan(
        source_width,
        source_height,
        codec_width,
        budget,
        annotations,
        pad,
        0,
    )?;
    let source_row = rgba_bytes(source_width, 1)?;
    let output_row = rgba_bytes(output_width, 1)?;
    let surface_factor = if annotations { 3usize } else { 1usize };
    let codec_overhead = rgba_bytes(source_width.max(codec_width), 1)?
        .checked_mul(6)
        .and_then(|value| value.checked_add(CODEC_FIXED_OVERHEAD))
        .ok_or_else(|| {
            RenderError::Overflow("scaled render memory estimate overflows this platform".into())
        })?;
    let mut height = baseline.height;
    while height > 0 {
        let padded_height = height
            .checked_add(pad.checked_mul(2).ok_or_else(|| {
                RenderError::invalid("scaled stripe padding overflows this platform")
            })?)
            .ok_or_else(|| RenderError::invalid("scaled stripe padding overflows this platform"))?;
        let padded_target_height = ((f64::from(padded_height) * scale).ceil() as u32)
            .saturating_add(1)
            .max(1);
        let source_bytes = source_row
            .checked_mul(padded_height as usize)
            .and_then(|value| value.checked_mul(surface_factor))
            .ok_or_else(|| {
                RenderError::Overflow(
                    "scaled stripe memory estimate overflows this platform".into(),
                )
            })?;
        let target_bytes = output_row
            .checked_mul(padded_target_height as usize)
            .ok_or_else(|| {
                RenderError::Overflow(
                    "scaled stripe memory estimate overflows this platform".into(),
                )
            })?;
        let reserved = codec_overhead
            .checked_add(source_bytes)
            .and_then(|value| value.checked_add(target_bytes))
            .ok_or_else(|| {
                RenderError::Overflow(
                    "scaled stripe memory estimate overflows this platform".into(),
                )
            })?;
        if reserved < budget {
            return Ok(StripePlan {
                height,
                cache_bytes: budget - reserved,
            });
        }
        height = height.saturating_sub(1);
    }
    Err(RenderError::MemoryBudgetExceeded(format!(
        "configured {budget}-byte memory budget cannot hold one scaled render stripe"
    )))
}

fn write_png_from_rgba_spool(
    spool_path: &Path,
    width: u32,
    height: u32,
    output_path: &Path,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(), RenderError> {
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(output_path)
        .map_err(|error| RenderError::invalid(format!("create scaled PNG: {error}")))?;
    let mut encoder = png::Encoder::new(BufWriter::new(file), width, height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    let writer = encoder
        .write_header()
        .map_err(|error| RenderError::invalid(format!("write scaled PNG header: {error}")))?;
    let mut stream = writer
        .into_stream_writer_with_size(16 * 1024)
        .map_err(|error| RenderError::invalid(format!("start scaled PNG stream: {error}")))?;
    let mut input = BufReader::new(
        File::open(spool_path)
            .map_err(|error| RenderError::invalid(format!("open scaled PNG spool: {error}")))?,
    );
    let row_bytes = rgba_bytes(width, 1)?;
    let mut row = vec![0u8; row_bytes];
    for row_index in 0..height {
        if row_index.is_multiple_of(STREAM_CANCEL_CHECK_ROWS) && is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        input
            .read_exact(&mut row)
            .map_err(|error| RenderError::invalid(format!("read scaled PNG row: {error}")))?;
        stream
            .write_all(&row)
            .map_err(|error| RenderError::invalid(format!("write scaled PNG row: {error}")))?;
    }
    stream
        .finish()
        .map_err(|error| RenderError::invalid(format!("finish scaled PNG: {error}")))
}

fn write_slices_from_rgba_spool(
    spool_path: &Path,
    width: u32,
    height: u32,
    slice_height: u32,
    output_path: &Path,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(), RenderError> {
    if slice_height == 0 {
        return Err(RenderError::invalid(
            "slice height must be greater than zero",
        ));
    }
    let pending = PendingPath::directory(output_path)?;
    let mut input = BufReader::new(
        File::open(spool_path)
            .map_err(|error| RenderError::invalid(format!("open scaled slice spool: {error}")))?,
    );
    let row_bytes = rgba_bytes(width, 1)?;
    let mut row = vec![0u8; row_bytes];
    let mut y = 0u32;
    let mut index = 0u32;
    while y < height {
        if is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        let current_height = slice_height.min(height - y);
        let path = pending.path().join(format!("slice_{index:04}.png"));
        let file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&path)
            .map_err(|error| RenderError::io(&path, format!("create scaled slice: {error}")))?;
        let mut encoder = png::Encoder::new(BufWriter::new(file), width, current_height);
        encoder.set_color(png::ColorType::Rgba);
        encoder.set_depth(png::BitDepth::Eight);
        let writer = encoder
            .write_header()
            .map_err(|error| RenderError::invalid(format!("write scaled slice header: {error}")))?;
        let mut stream = writer
            .into_stream_writer_with_size(16 * 1024)
            .map_err(|error| RenderError::invalid(format!("start scaled slice stream: {error}")))?;
        for row_index in 0..current_height {
            if row_index.is_multiple_of(STREAM_CANCEL_CHECK_ROWS) && is_cancelled() {
                return Err(RenderError::Cancelled);
            }
            input
                .read_exact(&mut row)
                .map_err(|error| RenderError::invalid(format!("read scaled slice row: {error}")))?;
            stream.write_all(&row).map_err(|error| {
                RenderError::invalid(format!("write scaled slice row: {error}"))
            })?;
        }
        stream
            .finish()
            .map_err(|error| RenderError::invalid(format!("finish scaled slice: {error}")))?;
        sync_file(&path)?;
        y += current_height;
        index += 1;
    }
    pending.commit(output_path)
}

fn convert_rgba_spool_to_rgb(
    rgba_path: &Path,
    rgb_path: &Path,
    width: u32,
    height: u32,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(), RenderError> {
    let mut input = BufReader::new(
        File::open(rgba_path)
            .map_err(|error| RenderError::invalid(format!("open RGBA spool: {error}")))?,
    );
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(rgb_path)
        .map_err(|error| RenderError::invalid(format!("create RGB spool: {error}")))?;
    let mut output = BufWriter::new(file);
    let mut row = vec![0u8; rgba_bytes(width, 1)?];
    let rgb_row_bytes = usize::try_from(width)
        .ok()
        .and_then(|width| width.checked_mul(3))
        .ok_or_else(|| RenderError::Overflow("RGB row byte count overflows".into()))?;
    let mut rgb_row = Vec::<u8>::with_capacity(rgb_row_bytes);
    for row_index in 0..height {
        if row_index.is_multiple_of(STREAM_CANCEL_CHECK_ROWS) && is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        input
            .read_exact(&mut row)
            .map_err(|error| RenderError::invalid(format!("read RGBA spool row: {error}")))?;
        rgb_row.clear();
        for pixel in row.chunks_exact(4) {
            rgb_row.extend_from_slice(&composite_rgba_over_white_linear([
                pixel[0], pixel[1], pixel[2], pixel[3],
            ]));
        }
        output
            .write_all(&rgb_row)
            .map_err(|error| RenderError::invalid(format!("write RGB spool row: {error}")))?;
    }
    output
        .flush()
        .map_err(|error| RenderError::invalid(format!("flush RGB spool: {error}")))
}

struct SpoolRgbImage<'a> {
    width: u32,
    height: u32,
    row_bytes: usize,
    reader: RefCell<BufReader<File>>,
    /// JPEG encoding traverses 8x8 blocks, so rows are revisited roughly
    /// `width / 8` times. Cache a whole 8-row band to avoid a disk read per
    /// block row; a single-row cache causes `ceil(width / 8)` rereads per row.
    cached_band: RefCell<Option<(u32, Vec<u8>)>>,
    io_error: RefCell<Option<String>>,
    cancelled: RefCell<bool>,
    is_cancelled: RefCell<&'a mut dyn FnMut() -> bool>,
}

impl<'a> SpoolRgbImage<'a> {
    fn open(
        path: &Path,
        width: u32,
        height: u32,
        is_cancelled: &'a mut dyn FnMut() -> bool,
    ) -> Result<Self, RenderError> {
        let row_bytes = usize::try_from(width)
            .ok()
            .and_then(|width| width.checked_mul(3))
            .ok_or_else(|| RenderError::invalid("JPEG dimensions overflow this platform"))?;
        let expected = u64::try_from(row_bytes)
            .ok()
            .and_then(|row| row.checked_mul(u64::from(height)))
            .ok_or_else(|| RenderError::invalid("JPEG dimensions overflow this platform"))?;
        let actual = fs::metadata(path)
            .map_err(|error| RenderError::invalid(format!("stat JPEG spool: {error}")))?
            .len();
        if actual != expected {
            return Err(RenderError::invalid(format!(
                "JPEG spool size {actual} does not match the expected {expected} bytes"
            )));
        }
        Ok(Self {
            width,
            height,
            row_bytes,
            reader: RefCell::new(BufReader::new(File::open(path).map_err(|error| {
                RenderError::invalid(format!("open JPEG spool: {error}"))
            })?)),
            cached_band: RefCell::new(None),
            io_error: RefCell::new(None),
            cancelled: RefCell::new(false),
            is_cancelled: RefCell::new(is_cancelled),
        })
    }

    fn record_error(&self, error: impl Into<String>) {
        let mut slot = self.io_error.borrow_mut();
        if slot.is_none() {
            *slot = Some(error.into());
        }
    }

    fn take_error(&self) -> Option<String> {
        self.io_error.borrow_mut().take()
    }

    fn was_cancelled(&self) -> bool {
        *self.cancelled.borrow()
    }
}

impl GenericImageView for SpoolRgbImage<'_> {
    type Pixel = Rgb<u8>;

    fn dimensions(&self) -> (u32, u32) {
        (self.width, self.height)
    }

    fn get_pixel(&self, x: u32, y: u32) -> Self::Pixel {
        if *self.cancelled.borrow() {
            return Rgb([0, 0, 0]);
        }
        if x >= self.width || y >= self.height {
            self.record_error("JPEG spool pixel out of bounds");
            return Rgb([0, 0, 0]);
        }
        const BAND_ROWS: u32 = 8;
        let band_start = y / BAND_ROWS * BAND_ROWS;
        let mut cached = self.cached_band.borrow_mut();
        if cached.as_ref().map(|(start, _)| *start) != Some(band_start) {
            if (self.is_cancelled.borrow_mut())() {
                *self.cancelled.borrow_mut() = true;
                self.record_error("JPEG encoding cancelled");
                return Rgb([0, 0, 0]);
            }
            let mut reader = self.reader.borrow_mut();
            let Some(offset) = u64::from(band_start).checked_mul(self.row_bytes as u64) else {
                self.record_error("JPEG spool offset overflow");
                return Rgb([0, 0, 0]);
            };
            if let Err(error) = reader.seek(SeekFrom::Start(offset)) {
                self.record_error(format!("seek JPEG spool band: {error}"));
                return Rgb([0, 0, 0]);
            }
            let band_height = BAND_ROWS.min(self.height - band_start);
            let Some(band_bytes) = self.row_bytes.checked_mul(band_height as usize) else {
                self.record_error("JPEG spool band size overflow");
                return Rgb([0, 0, 0]);
            };
            let mut band = vec![0u8; band_bytes];
            if let Err(error) = reader.read_exact(&mut band) {
                self.record_error(format!("read JPEG spool band: {error}"));
                return Rgb([0, 0, 0]);
            }
            *cached = Some((band_start, band));
        }
        let Some((band_start, band)) = cached.as_ref() else {
            self.record_error("JPEG spool band cache was not loaded");
            return Rgb([0, 0, 0]);
        };
        let Some(row_offset) = (y - *band_start)
            .checked_mul(self.row_bytes as u32)
            .and_then(|offset| usize::try_from(offset).ok())
        else {
            self.record_error("JPEG spool row offset overflow");
            return Rgb([0, 0, 0]);
        };
        let Some(start) = row_offset.checked_add(x as usize * 3) else {
            self.record_error("JPEG spool pixel offset overflow");
            return Rgb([0, 0, 0]);
        };
        let Some(pixel) = band.get(start..start.saturating_add(3)) else {
            self.record_error("JPEG spool band ended before requested pixel");
            return Rgb([0, 0, 0]);
        };
        Rgb([pixel[0], pixel[1], pixel[2]])
    }
}

fn maximum_source_width(sources: &[(SourceAsset, PathBuf)]) -> u32 {
    sources
        .iter()
        .map(|(source, _)| source.width)
        .max()
        .unwrap_or(0)
}

fn maximum_annotation_padding(annotations: &[Annotation], scale: f64) -> u32 {
    annotations
        .iter()
        .filter(|annotation| annotation.visible)
        .map(|annotation| annotation_stripe_padding(annotation, scale))
        .max()
        .unwrap_or(0)
}

pub(crate) fn rgba_bytes(width: u32, height: u32) -> Result<usize, RenderError> {
    let pixels = usize::try_from(width)
        .ok()
        .and_then(|width| {
            usize::try_from(height)
                .ok()
                .and_then(|height| width.checked_mul(height))
        })
        .ok_or_else(|| RenderError::invalid("image dimensions overflow this platform"))?;
    pixels
        .checked_mul(4)
        .ok_or_else(|| RenderError::invalid("RGBA byte count overflows this platform"))
}

pub(crate) fn rectangles_intersect(
    left: i64,
    top: i64,
    width: u32,
    height: u32,
    view: ViewRect,
) -> bool {
    left < view.x + i64::from(view.width)
        && left + i64::from(width) > view.x
        && top < view.y + i64::from(view.height)
        && top + i64::from(height) > view.y
}

pub(crate) fn annotation_intersects_view(annotation: &Annotation, view: ViewRect) -> bool {
    let Some((left, top, right, bottom)) = authoritative_annotation_bounds(annotation, 1.0) else {
        return false;
    };
    left < view.x.saturating_add(i64::from(view.width)) as f64
        && right > view.x as f64
        && top < view.y.saturating_add(i64::from(view.height)) as f64
        && bottom > view.y as f64
}

pub(crate) fn validate_source_dimensions(
    source: &SourceAsset,
    path: &Path,
    actual_width: u32,
    actual_height: u32,
) -> Result<(), RenderError> {
    if source.width == actual_width && source.height == actual_height {
        Ok(())
    } else {
        Err(RenderError::SourceDecodeFailed {
            path: path.display().to_string(),
            detail: format!(
                "source metadata mismatch: project says {}x{}, decoded image is {}x{}",
                source.width, source.height, actual_width, actual_height
            ),
        })
    }
}

fn checked_add_coordinate(value: i64, adjustment: i64, context: &str) -> Result<i64, RenderError> {
    value
        .checked_add(adjustment)
        .ok_or_else(|| RenderError::Overflow(format!("coordinate overflow during {context}")))
}

pub(crate) fn has_png_signature(path: &Path) -> Result<bool, RenderError> {
    let mut file =
        File::open(path).map_err(|error| RenderError::io(path, format!("open source: {error}")))?;
    let mut signature = [0u8; 8];
    file.read_exact(&mut signature)
        .map_err(|error| RenderError::io(path, format!("read source signature: {error}")))?;
    Ok(signature == [137, 80, 78, 71, 13, 10, 26, 10])
}

fn sync_file(path: &Path) -> Result<(), RenderError> {
    // Windows FlushFileBuffers requires GENERIC_WRITE, so the handle must be
    // opened writable even though we never write through it here.
    std::fs::OpenOptions::new()
        .write(true)
        .open(path)
        .and_then(|file| file.sync_all())
        .map_err(|error| RenderError::io(path, format!("flush temporary output: {error}")))
}

#[cfg(unix)]
fn sync_directory(path: &Path) -> Result<(), RenderError> {
    std::fs::File::open(path)
        .and_then(|directory| directory.sync_all())
        .map_err(|error| RenderError::io(path, format!("flush output directory: {error}")))
}

#[cfg(not(unix))]
fn sync_directory(_path: &Path) -> Result<(), RenderError> {
    Ok(())
}

#[cfg(not(windows))]
fn replace_path(source: &Path, destination: &Path) -> std::io::Result<()> {
    fs::rename(source, destination)
}

#[cfg(windows)]
fn replace_path(source: &Path, destination: &Path) -> std::io::Result<()> {
    use std::os::windows::ffi::OsStrExt;

    const MOVEFILE_REPLACE_EXISTING: u32 = 0x0000_0001;
    const MOVEFILE_WRITE_THROUGH: u32 = 0x0000_0008;

    #[link(name = "kernel32")]
    unsafe extern "system" {
        #[link_name = "MoveFileExW"]
        fn move_file_ex_w(existing: *const u16, replacement: *const u16, flags: u32) -> i32;
    }

    let source: Vec<u16> = source
        .as_os_str()
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    let destination: Vec<u16> = destination
        .as_os_str()
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    // MoveFileExW is the Windows local equivalent of POSIX rename: the
    // replacement happens in one filesystem operation and WRITE_THROUGH keeps
    // the successful commit durable before the caller reports success.
    if unsafe {
        move_file_ex_w(
            source.as_ptr(),
            destination.as_ptr(),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH,
        )
    } == 0
    {
        Err(std::io::Error::last_os_error())
    } else {
        Ok(())
    }
}

pub fn atomic_save_png(image: &RgbaImage, destination: &Path) -> Result<(), RenderError> {
    let pending = PendingPath::file(destination)?;
    image
        .save_with_format(pending.path(), image::ImageFormat::Png)
        .io_context(pending.path())?;
    sync_file(pending.path())?;
    pending.commit(destination)
}

struct PendingPath {
    path: PathBuf,
    directory: bool,
    committed: bool,
}

#[derive(Default)]
struct TemporaryPaths {
    paths: Vec<(PathBuf, u32)>,
}

impl Drop for TemporaryPaths {
    fn drop(&mut self) {
        for (path, _) in &self.paths {
            let _ = fs::remove_file(path);
        }
    }
}

/// RAII cleanup for a temporary spool file that must be removed on every
/// error path, including after the point where `PendingPath` is created.
struct SpoolGuard<'a>(&'a Path);

impl Drop for SpoolGuard<'_> {
    fn drop(&mut self) {
        let _ = fs::remove_file(self.0);
    }
}

impl PendingPath {
    fn file(destination: &Path) -> Result<Self, RenderError> {
        let path = temporary_sibling(destination, "tmp")?;
        Ok(Self {
            path,
            directory: false,
            committed: false,
        })
    }

    fn directory(destination: &Path) -> Result<Self, RenderError> {
        let path = temporary_sibling(destination, "tmpdir")?;
        fs::create_dir(&path).map_err(|error| {
            RenderError::io(&path, format!("create temporary directory: {error}"))
        })?;
        Ok(Self {
            path,
            directory: true,
            committed: false,
        })
    }

    fn path(&self) -> &Path {
        &self.path
    }

    fn commit(mut self, destination: &Path) -> Result<(), RenderError> {
        replace_path(&self.path, destination).map_err(|error| {
            RenderError::io(
                &self.path,
                format!("atomically move to {}: {error}", destination.display()),
            )
        })?;
        // Mark the path committed before directory syncing. If syncing the
        // parent fails, the replacement has still won and Drop must not try to
        // remove the already-moved path or report a rollback that did not
        // happen.
        self.committed = true;
        // The rename itself is not durable until the parent directory entry
        // has been flushed; otherwise a crash can resurrect the old file.
        let parent = destination
            .parent()
            .filter(|parent| !parent.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new("."));
        sync_directory(parent)
    }
}

impl Drop for PendingPath {
    fn drop(&mut self) {
        if self.committed {
            return;
        }
        if self.directory {
            let _ = fs::remove_dir_all(&self.path);
        } else {
            let _ = fs::remove_file(&self.path);
        }
    }
}

fn temporary_sibling(destination: &Path, suffix: &str) -> Result<PathBuf, RenderError> {
    let parent = destination
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    fs::create_dir_all(parent)
        .map_err(|error| RenderError::io(parent, format!("create output directory: {error}")))?;
    let file_name = destination.file_name().ok_or_else(|| {
        RenderError::invalid(format!(
            "output path {} has no file name",
            destination.display()
        ))
    })?;
    for _ in 0..8 {
        let mut temporary_name = OsString::from(".");
        temporary_name.push(file_name);
        temporary_name.push(format!(".{}.{}", Uuid::new_v4(), suffix));
        let candidate = parent.join(temporary_name);
        if !candidate.exists() {
            return Ok(candidate);
        }
    }
    Err(RenderError::io(
        destination,
        "could not reserve a temporary path",
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blend_pixel_mixes_in_linear_light() {
        let mut destination = Rgba([0, 0, 0, 255]);
        blend_pixel(&mut destination, Rgba([255, 255, 255, 128]));
        // 50% white over black blended in linear light encodes to sRGB 0.5
        // (~187), not the gamma-space 127.
        assert_eq!(destination.0, [188, 188, 188, 255]);
    }

    #[test]
    fn blend_pixel_preserves_straight_alpha_composition() {
        let mut destination = Rgba([0, 0, 0, 128]);
        blend_pixel(&mut destination, Rgba([255, 255, 255, 128]));
        assert_eq!(destination[3], 192);
    }

    #[test]
    fn build_seam_y_lut_matches_seam_y_at_for_monotonic_and_non_monotonic_paths() {
        let monotonic = vec![(5.0, 100.0), (15.0, 120.0), (15.0, 140.0), (30.0, 110.0)];
        let lut = build_seam_y_lut(&monotonic, 40, -2, 50).expect("monotonic lut");
        assert_eq!(lut.len(), 40);
        for x in 0..40u32 {
            let expected = 50.0 + seam_y_at(&monotonic, f64::from(x) - 2.0).unwrap();
            assert!(
                (lut[x as usize] - expected).abs() < 1e-9,
                "column {x} mismatch: lut={} expected={expected}",
                lut[x as usize]
            );
        }

        let non_monotonic = vec![(20.0, 50.0), (5.0, 80.0), (25.0, 60.0)];
        let lut_nm = build_seam_y_lut(&non_monotonic, 32, 0, 10).expect("non-monotonic lut");
        for x in 0..32u32 {
            let expected = 10.0 + seam_y_at(&non_monotonic, f64::from(x)).unwrap();
            assert!((lut_nm[x as usize] - expected).abs() < 1e-9);
        }
    }

    #[test]
    fn composite_rgba_over_white_linear_handles_opaque_transparent_and_translucent() {
        assert_eq!(
            composite_rgba_over_white_linear([12, 34, 56, 255]),
            [12, 34, 56]
        );
        assert_eq!(
            composite_rgba_over_white_linear([0, 0, 0, 0]),
            [255, 255, 255]
        );
        // 128/255 opaque black over white in linear light -> linear 127/255 (~0.4980) -> sRGB 187.
        assert_eq!(
            composite_rgba_over_white_linear([0, 0, 0, 128]),
            [187, 187, 187]
        );
    }

    #[test]
    fn validate_webp_output_dimensions_enforces_16383_axis_cap() {
        assert!(validate_webp_output_dimensions(16_383, 16_383).is_ok());
        assert_eq!(
            validate_webp_output_dimensions(16_384, 100),
            Err(RenderError::WebpDimensionLimit {
                width: 16_384,
                height: 100
            })
        );
        assert_eq!(
            validate_webp_output_dimensions(100, 16_384),
            Err(RenderError::WebpDimensionLimit {
                width: 100,
                height: 16_384
            })
        );
    }

    #[test]
    fn png_row_pixel_returns_typed_error_instead_of_panicking_on_indexed() {
        let err = png_row_pixel(&[0, 1, 2, 3], png::ColorType::Indexed, 0)
            .expect_err("indexed PNG without EXPAND must return Err");
        assert!(matches!(err, RenderError::Invalid(_)));
    }

    #[test]
    fn png_row_pixel_normalize_and_16bit_tone_mapping_cover_all_color_types() {
        // 8-bit png_row_pixel for every color type + truncated errors.
        assert_eq!(
            png_row_pixel(&[10, 20, 30, 40], png::ColorType::Rgba, 0).unwrap(),
            Rgba([10, 20, 30, 40])
        );
        assert!(png_row_pixel(&[10, 20], png::ColorType::Rgba, 0).is_err());
        assert_eq!(
            png_row_pixel(&[11, 22, 33], png::ColorType::Rgb, 0).unwrap(),
            Rgba([11, 22, 33, 255])
        );
        assert!(png_row_pixel(&[11, 22], png::ColorType::Rgb, 0).is_err());
        assert_eq!(
            png_row_pixel(&[90, 128], png::ColorType::GrayscaleAlpha, 0).unwrap(),
            Rgba([90, 90, 90, 128])
        );
        assert!(png_row_pixel(&[90], png::ColorType::GrayscaleAlpha, 0).is_err());
        assert_eq!(
            png_row_pixel(&[77], png::ColorType::Grayscale, 0).unwrap(),
            Rgba([77, 77, 77, 255])
        );
        assert!(png_row_pixel(&[], png::ColorType::Grayscale, 0).is_err());

        // Row-batched 8-bit normalization across RGBA and non-RGBA layouts.
        let mut row_rgba = Vec::new();
        normalize_png_row_rgba(
            &[1, 2, 3, 4, 5, 6, 7, 8],
            png::ColorType::Rgba,
            1,
            2,
            &stitch_formats::ColorNormalizer::Identity,
            &mut row_rgba,
        )
        .unwrap();
        assert_eq!(row_rgba, vec![5, 6, 7, 8]);
        assert!(normalize_png_row_rgba(
            &[1, 2],
            png::ColorType::Rgba,
            0,
            2,
            &stitch_formats::ColorNormalizer::Identity,
            &mut row_rgba,
        )
        .is_err());
        normalize_png_row_rgba(
            &[10, 20, 30, 40, 50, 60],
            png::ColorType::Rgb,
            0,
            2,
            &stitch_formats::ColorNormalizer::Identity,
            &mut row_rgba,
        )
        .unwrap();
        assert_eq!(row_rgba, vec![10, 20, 30, 255, 40, 50, 60, 255]);

        // 16-bit tone mapping (HDR PQ + Identity fallback) across all color types.
        let mut row16 = Vec::new();
        let rgba16_bytes: Vec<u8> = [0x8000u16, 0x4000, 0x2000, 0xffff]
            .into_iter()
            .flat_map(u16::to_be_bytes)
            .collect();
        tone_mapped_row16_into(
            &rgba16_bytes,
            png::ColorType::Rgba,
            0,
            1,
            &stitch_formats::ColorNormalizer::Hdr(stitch_formats::HdrTransfer::Pq),
            &mut row16,
            &mut row_rgba,
        )
        .unwrap();
        assert_eq!(row_rgba.len(), 4);
        assert_eq!(row_rgba[3], 255);

        tone_mapped_row16_into(
            &rgba16_bytes,
            png::ColorType::Rgba,
            0,
            1,
            &stitch_formats::ColorNormalizer::Identity,
            &mut row16,
            &mut row_rgba,
        )
        .unwrap();
        assert_eq!(row_rgba, vec![127, 63, 31, 255]);

        let rgb16_bytes: Vec<u8> = [0xffffu16, 0x0000, 0x8000]
            .into_iter()
            .flat_map(u16::to_be_bytes)
            .collect();
        tone_mapped_row16_into(
            &rgb16_bytes,
            png::ColorType::Rgb,
            0,
            1,
            &stitch_formats::ColorNormalizer::Identity,
            &mut row16,
            &mut row_rgba,
        )
        .unwrap();
        assert_eq!(row_rgba, vec![255, 0, 127, 255]);

        let gray16_bytes: Vec<u8> = 0x8000u16.to_be_bytes().to_vec();
        tone_mapped_row16_into(
            &gray16_bytes,
            png::ColorType::Grayscale,
            0,
            1,
            &stitch_formats::ColorNormalizer::Identity,
            &mut row16,
            &mut row_rgba,
        )
        .unwrap();
        assert_eq!(row_rgba, vec![127, 127, 127, 255]);

        let ga16_bytes: Vec<u8> = [0x8000u16, 0x4000]
            .into_iter()
            .flat_map(u16::to_be_bytes)
            .collect();
        tone_mapped_row16_into(
            &ga16_bytes,
            png::ColorType::GrayscaleAlpha,
            0,
            1,
            &stitch_formats::ColorNormalizer::Identity,
            &mut row16,
            &mut row_rgba,
        )
        .unwrap();
        assert_eq!(row_rgba, vec![127, 127, 127, 63]);

        assert!(tone_mapped_row16_into(
            &[0, 1],
            png::ColorType::Indexed,
            0,
            1,
            &stitch_formats::ColorNormalizer::Identity,
            &mut row16,
            &mut row_rgba,
        )
        .is_err());
        assert!(tone_mapped_row16_into(
            &[0],
            png::ColorType::Grayscale,
            0,
            1,
            &stitch_formats::ColorNormalizer::Identity,
            &mut row16,
            &mut row_rgba,
        )
        .is_err());
    }

    #[test]
    fn source_cache_eviction_cross_evicts_and_render_region_evicts_sources_for_annotations() {
        let dir = tempfile::tempdir().expect("temp dir");
        let p0 = dir.path().join("s0.png");
        let p1 = dir.path().join("s1.png");
        let p_overlay = dir.path().join("overlay.png");
        let p_jpg = dir.path().join("big.jpg");
        RgbaImage::from_pixel(8, 8, Rgba([10, 20, 30, 255]))
            .save(&p0)
            .expect("save s0");
        RgbaImage::from_pixel(8, 8, Rgba([40, 50, 60, 255]))
            .save(&p1)
            .expect("save s1");
        RgbaImage::from_pixel(8, 8, Rgba([200, 10, 10, 255]))
            .save(&p_overlay)
            .expect("save overlay");
        image::DynamicImage::ImageRgba8(RgbaImage::from_pixel(16, 16, Rgba([5, 5, 5, 255])))
            .to_rgb8()
            .save_with_format(&p_jpg, image::ImageFormat::Jpeg)
            .expect("save jpg");

        let make_source = |name: &str, w: u32, h: u32| SourceAsset {
            id: Uuid::new_v4(),
            content_hash: format!("sha256:{}", "a".repeat(64)),
            local_path: name.into(),
            original_reference: None,
            captured_at_utc: None,
            width: w,
            height: h,
            orientation: 1,
            mime_type: "image/png".into(),
            source_platform: "test".into(),
        };
        let s0 = make_source("s0.png", 8, 8);
        let s1 = make_source("s1.png", 8, 8);

        // Cache limit holds one 8x8 source (256 B); loading s1 evicts s0.
        let mut cache = SourceCache::new(384, 1024);
        assert_eq!(cache.budget_limit(), 1024);
        assert!(cache.contains_or_load(0, &s0, &p0).unwrap());
        assert!(cache.contains_or_load(0, &s0, &p0).unwrap());
        assert!(cache.get(0).is_some());
        assert!(cache.contains_or_load(1, &s1, &p1).unwrap());
        assert!(!cache.entries.contains_key(&0));
        assert!(cache.entries.contains_key(&1));

        // Dimension mismatch returns SourceDecodeFailed.
        let wrong_meta = make_source("s0.png", 4, 4);
        assert!(matches!(
            cache.contains_or_load(2, &wrong_meta, &p0),
            Err(RenderError::SourceDecodeFailed { .. })
        ));

        // Corrupt PNG triggers decode failure & releases decode_peak budget.
        let corrupt = dir.path().join("corrupt.png");
        fs::write(&corrupt, b"not-an-image").expect("write corrupt");
        assert!(cache.contains_or_load(3, &s0, &corrupt).is_err());

        // Reconstruction reservation rejects oversized estimates cleanly.
        assert!(matches!(
            cache.reserve_reconstruction_bytes(4096),
            Err(RenderError::MemoryBudgetExceeded(_))
        ));
        assert!(cache.reserve_temporary(4096).is_err());

        // Exercise `render_region` cross-cache eviction: cached source `s0` (256 B)
        // must be evicted by `evict_sources` when annotation overlay + pixmap need room.
        let mut tight = SourceCache::new(512, 1100);
        assert!(tight.contains_or_load(0, &s0, &p0).unwrap());
        let overlay_ann = Annotation {
            id: Uuid::new_v4(),
            annotation_type: stitch_core::types::AnnotationType::ImageOverlay,
            geometry: stitch_core::types::AnnotationGeometry {
                x: 0.0,
                y: 0.0,
                width: 4.0,
                height: 4.0,
                points: None,
                rotation: 0.0,
            },
            style: stitch_core::types::AnnotationStyle {
                color: "#000000".into(),
                stroke_width: 1.0,
                fill_color: None,
                font_size: None,
                opacity: 1.0,
                blur_radius: 0.0,
                pixelate_block_size: 1.0,
            },
            text: Some("overlay.png".into()),
            z_order: 0,
            visible: true,
        };
        let layout = CanvasLayout {
            width: 8,
            height: 8,
            placements: vec![PlacedSource {
                source_index: 0,
                x: 0,
                y: 0,
                incoming_stitch: None,
                outgoing_stitch: None,
            }],
        };
        let doc = ProjectDocument::empty();
        let floating_policy = FloatingMaskPolicy::for_document(&doc);
        let sources = vec![(s0.clone(), p0.clone())];
        let view = ViewRect {
            x: 0,
            y: 0,
            width: 8,
            height: 8,
        };
        let rendered = render_region(
            RegionRenderRequest {
                asset_root: dir.path(),
                sources: &sources,
                stitches: &[],
                annotations: &[overlay_ann],
                reconstruction: &[],
                layout: &layout,
                view,
                output_y_start: 0,
                output_width: 8,
                output_height: 8,
                options: &CompositeOptions::default(),
                floating_policy: &floating_policy,
                include_document_border: false,
            },
            &mut tight,
            &mut || false,
        )
        .expect("render_region should cross-evict cached source for annotation overlay");
        assert_eq!(rendered.get_pixel(1, 1).0, [200, 10, 10, 255]);
        assert!(
            !tight.entries.contains_key(&0),
            "annotation overlay scratch should have evicted cached source 0"
        );
        // Now calling evict_sources_until with 1024 B evicts the cached annotation asset too.
        tight.evict_sources_until(1024);

        // Oversized non-PNG source that cannot fit in budget fails with SourceDecodeFailed.
        let big_jpg = make_source("big.jpg", 16, 16);
        let jpg_sources = vec![(big_jpg, p_jpg)];
        let mut tiny_jpg_cache = SourceCache::new(256, 512);
        let jpg_layout = CanvasLayout {
            width: 16,
            height: 16,
            placements: vec![PlacedSource {
                source_index: 0,
                x: 0,
                y: 0,
                incoming_stitch: None,
                outgoing_stitch: None,
            }],
        };
        let jpg_err = render_region(
            RegionRenderRequest {
                asset_root: dir.path(),
                sources: &jpg_sources,
                stitches: &[],
                annotations: &[],
                reconstruction: &[],
                layout: &jpg_layout,
                view: ViewRect {
                    x: 0,
                    y: 0,
                    width: 4,
                    height: 4,
                },
                output_y_start: 0,
                output_width: 16,
                output_height: 16,
                options: &CompositeOptions::default(),
                floating_policy: &floating_policy,
                include_document_border: false,
            },
            &mut tiny_jpg_cache,
            &mut || false,
        )
        .expect_err("oversized non-PNG must fail closed");
        assert!(matches!(jpg_err, RenderError::SourceDecodeFailed { .. }));
    }

    #[test]
    fn scaled_exports_cover_sliced_png_pdf_jpeg_webp_and_spool_cancellation() {
        let dir = tempfile::tempdir().expect("temp dir");
        let img = RgbaImage::from_fn(32, 64, |x, y| {
            Rgba([
                (x * 7) as u8,
                (y * 3) as u8,
                180,
                if y < 8 { 128 } else { 255 },
            ])
        });
        img.save(dir.path().join("src.png")).expect("save src");

        let mut base_doc = ProjectDocument::empty();
        base_doc.composition_mode = CompositionMode::Vertical;
        base_doc.sources.push(SourceAsset {
            id: Uuid::new_v4(),
            content_hash: format!("sha256:{}", "b".repeat(64)),
            local_path: "src.png".into(),
            original_reference: None,
            captured_at_utc: None,
            width: 32,
            height: 64,
            orientation: 1,
            mime_type: "image/png".into(),
            source_platform: "test".into(),
        });
        base_doc.export_settings.max_dimension = Some(16);

        // Scaled SlicedPng (success + slice_height == 0 rejection).
        let mut sliced_doc = base_doc.clone();
        sliced_doc.export_settings.format = ExportFormat::SlicedPng;
        sliced_doc.export_settings.slice_height = Some(8);
        let slices_dir = dir.path().join("scaled-slices");
        render_to_file(
            dir.path(),
            &sliced_doc,
            &slices_dir,
            &CompositeOptions::default(),
        )
        .expect("scaled sliced PNG should succeed");
        assert!(slices_dir.join("slice_0000.png").exists());
        assert!(slices_dir.join("slice_0001.png").exists());

        sliced_doc.export_settings.slice_height = Some(0);
        assert!(matches!(
            render_to_file(
                dir.path(),
                &sliced_doc,
                &dir.path().join("bad-slices"),
                &CompositeOptions::default(),
            ),
            Err(RenderError::Invalid(_))
        ));

        // Scaled PDF (success + slice_height == 0 rejection).
        let mut pdf_doc = base_doc.clone();
        pdf_doc.export_settings.format = ExportFormat::Pdf;
        pdf_doc.export_settings.slice_height = Some(8);
        let pdf_out = dir.path().join("scaled.pdf");
        render_to_file(dir.path(), &pdf_doc, &pdf_out, &CompositeOptions::default())
            .expect("scaled PDF should succeed");
        assert!(pdf_out.exists());

        pdf_doc.export_settings.slice_height = Some(0);
        assert!(matches!(
            render_to_file(
                dir.path(),
                &pdf_doc,
                &dir.path().join("bad-scaled.pdf"),
                &CompositeOptions::default(),
            ),
            Err(RenderError::Invalid(_))
        ));

        // Spool encoder cancellation paths across PNG, SlicedPng, RGB/JPEG, WebP, and PDF.
        let rgba_spool = dir.path().join("test.rgba");
        fs::write(&rgba_spool, vec![100u8; 8 * 8 * 4]).expect("write rgba spool");
        assert_eq!(
            write_png_from_rgba_spool(&rgba_spool, 8, 8, &dir.path().join("c.png"), &mut || true),
            Err(RenderError::Cancelled)
        );
        assert_eq!(
            write_slices_from_rgba_spool(
                &rgba_spool,
                8,
                8,
                4,
                &dir.path().join("c-slices"),
                &mut || true,
            ),
            Err(RenderError::Cancelled)
        );
        assert_eq!(
            convert_rgba_spool_to_rgb(&rgba_spool, &dir.path().join("c.rgb"), 8, 8, &mut || true),
            Err(RenderError::Cancelled)
        );
        assert_eq!(
            encode_webp_from_rgba_spool(&rgba_spool, 8, 8, &dir.path().join("c.webp"), &mut || {
                true
            },),
            Err(RenderError::Cancelled)
        );

        let rgb_spool = dir.path().join("test.rgb");
        fs::write(&rgb_spool, vec![120u8; 8 * 8 * 3]).expect("write rgb spool");
        let mut jpeg_cancel_calls = 0usize;
        assert_eq!(
            encode_jpeg_spool(&rgb_spool, 8, 8, 85, &dir.path().join("c.jpg"), &mut || {
                jpeg_cancel_calls += 1;
                jpeg_cancel_calls >= 2
            },),
            Err(RenderError::Cancelled)
        );

        // Scaled PDF cancellation during multipage_pdf_stream callback.
        let mut pdf_cancel_doc = base_doc.clone();
        pdf_cancel_doc.export_settings.format = ExportFormat::Pdf;
        pdf_cancel_doc.export_settings.slice_height = Some(8);
        let progress_done = std::cell::Cell::new(false);
        let pdf_cancel_err = render_to_file_cancellable(
            dir.path(),
            &pdf_cancel_doc,
            &dir.path().join("cancel-scaled.pdf"),
            &CompositeOptions::default(),
            |completed, total| {
                if completed == total {
                    progress_done.set(true);
                }
                true
            },
            || progress_done.get(),
        );
        assert_eq!(pdf_cancel_err, Err(RenderError::Cancelled));

        // Validation guards on budget=0, max_dimension=0, and unscaled WebP over budget.
        let zero_budget = CompositeOptions {
            memory_budget_mb: 0,
            ..CompositeOptions::default()
        };
        assert!(matches!(
            render_to_file(
                dir.path(),
                &base_doc,
                &dir.path().join("z.png"),
                &zero_budget
            ),
            Err(RenderError::MemoryBudgetExceeded(_))
        ));
        let mut zero_max = base_doc.clone();
        zero_max.export_settings.max_dimension = Some(0);
        assert!(matches!(
            render_to_file(
                dir.path(),
                &zero_max,
                &dir.path().join("zm.png"),
                &CompositeOptions::default(),
            ),
            Err(RenderError::Invalid(_))
        ));

        // Unscaled WebP exceeding 1 MiB budget fails fast before reading files.
        let mut huge_webp = ProjectDocument::empty();
        huge_webp.composition_mode = CompositionMode::Vertical;
        huge_webp.export_settings.format = ExportFormat::Webp;
        huge_webp.sources.push(SourceAsset {
            id: Uuid::new_v4(),
            content_hash: format!("sha256:{}", "c".repeat(64)),
            local_path: "missing.png".into(),
            original_reference: None,
            captured_at_utc: None,
            width: 1024,
            height: 1024,
            orientation: 1,
            mime_type: "image/png".into(),
            source_platform: "test".into(),
        });
        assert!(matches!(
            render_to_file(
                dir.path(),
                &huge_webp,
                &dir.path().join("oom.webp"),
                &CompositeOptions {
                    memory_budget_mb: 1,
                    ..CompositeOptions::default()
                },
            ),
            Err(RenderError::MemoryBudgetExceeded(_))
        ));
    }

    #[test]
    fn visibility_masks_scaled_reconstruction_and_dimension_guards_behave_cleanly() {
        let mut doc = ProjectDocument::empty();
        doc.composition_mode = CompositionMode::Horizontal;
        let id_a = Uuid::new_v4();
        let id_b = Uuid::new_v4();
        let src_a = SourceAsset {
            id: id_a,
            content_hash: format!("sha256:{}", "d".repeat(64)),
            local_path: "a.png".into(),
            original_reference: None,
            captured_at_utc: None,
            width: 16,
            height: 16,
            orientation: 1,
            mime_type: "image/png".into(),
            source_platform: "test".into(),
        };
        let src_b = SourceAsset {
            id: id_b,
            ..src_a.clone()
        };
        let stitch = Stitch {
            id: Uuid::new_v4(),
            above_source_id: id_a,
            below_source_id: id_b,
            alignment: stitch_core::types::AlignmentResult {
                offset_y: 8,
                offset_x: 0,
                confidence: 0.99,
                ambiguity: 0.01,
                overlap_height: 8,
                content_coverage: 0.9,
                fixed_overlay_coverage: 0.0,
                status: stitch_core::types::AlignmentStatus::Accepted,
            },
            seam_path: vec![(4.0, 10.0)],
            seam_origin: stitch_core::types::SeamOrigin::Auto,
            floating_masks: vec![
                MaskRegion {
                    x: 2,
                    y: 6,
                    width: 6,
                    height: 6,
                    mask_type: MaskType::FloatingControl,
                },
                MaskRegion {
                    x: 4,
                    y: 8,
                    width: 2,
                    height: 2,
                    mask_type: MaskType::Keep,
                },
                MaskRegion {
                    x: 10,
                    y: 2,
                    width: 4,
                    height: 4,
                    mask_type: MaskType::Ignore,
                },
            ],
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: true,
        };
        doc.sources = vec![src_a.clone(), src_b.clone()];
        doc.stitches = vec![stitch.clone()];

        // Horizontal layout and PlacementVisibility with single-point seam + masks.
        let horiz_layout = compute_layout(&doc.sources, &doc.stitches, CompositionMode::Horizontal)
            .expect("horizontal layout");
        assert_eq!((horiz_layout.width, horiz_layout.height), (32, 16));

        let smart_layout =
            compute_layout(&doc.sources, &doc.stitches, CompositionMode::SmartVertical)
                .expect("smart layout");
        let policy = FloatingMaskPolicy::for_document(&doc);
        let vis_above = PlacementVisibility::new(
            16,
            &smart_layout.placements[0],
            &doc.stitches,
            &CompositeOptions::default(),
            &policy,
        );
        assert!(!vis_above.allows(2, 6, 6)); // FloatingControl removed
        assert!(vis_above.allows(4, 8, 8)); // Keep overrides FloatingControl
        assert!(!vis_above.allows(10, 2, 2)); // Ignore removed
        assert!(vis_above.allows(0, 0, 0)); // Outside masks

        let vis_below = PlacementVisibility::new(
            16,
            &smart_layout.placements[1],
            &doc.stitches,
            &CompositeOptions::default(),
            &policy,
        );
        assert!(!vis_below.allows(4, 1, 9)); // Above single-point seam y=10
        assert!(vis_below.allows(4, 3, 11)); // Below single-point seam y=10

        // Reconstruction byte estimation across overlapping sources.
        let sources = vec![
            (src_a, PathBuf::from("a.png")),
            (src_b, PathBuf::from("b.png")),
        ];
        let est = estimate_reconstruction_bytes_for_view(
            &sources,
            &doc,
            &smart_layout,
            &CompositeOptions::default(),
            Some(ViewRect {
                x: 0,
                y: 0,
                width: 16,
                height: 24,
            }),
        )
        .expect("estimate bytes");
        assert!(est > 0);
        doc.floating_control_mode = FloatingControlMode::PreserveEverything;
        assert_eq!(
            estimate_reconstruction_bytes_for_view(
                &sources,
                &doc,
                &smart_layout,
                &CompositeOptions::default(),
                None,
            )
            .unwrap(),
            0
        );

        // Scaled reconstruction overlay (valid scale + invalid scale no-ops).
        let mut canvas = RgbaImage::from_pixel(16, 16, Rgba([0, 0, 0, 255]));
        let region = ReconstructedRegion {
            document_x: 4,
            document_y: 4,
            pixels: RgbaImage::from_pixel(8, 8, Rgba([10, 200, 30, 255])),
        };
        let view = ViewRect {
            x: 0,
            y: 0,
            width: 32,
            height: 32,
        };
        apply_scaled_reconstruction_regions(&mut canvas, std::slice::from_ref(&region), view, 0.0);
        assert_eq!(canvas.get_pixel(3, 3).0, [0, 0, 0, 255]);
        apply_scaled_reconstruction_regions(&mut canvas, &[region], view, 0.5);
        assert_eq!(canvas.get_pixel(3, 3).0, [10, 200, 30, 255]);

        // Dimension validation guards.
        assert!(validate_jpeg_output_dimensions(65_535, 65_535).is_ok());
        assert_eq!(
            validate_jpeg_output_dimensions(65_536, 10),
            Err(RenderError::JpegDimensionLimit {
                width: 65_536,
                height: 10
            })
        );
        assert!(validate_streaming_png_dimensions(Path::new("ok.png"), 100, 100).is_ok());
        assert!(validate_streaming_png_dimensions(Path::new("zero.png"), 0, 10).is_err());
        assert!(validate_streaming_png_dimensions(
            Path::new("wide.png"),
            stitch_formats::decode::MAX_IMAGE_DIMENSION + 1,
            10,
        )
        .is_err());
    }
}
