use image::{GrayImage, RgbaImage};
use tracing::debug;
use uuid::Uuid;

use crate::alignment::MotionField;
use crate::types::{FloatingControlMode, MaskRegion, MaskType, ProjectDocument};

/// Metadata for one aligned frame that may supply pixels hidden by a floating
/// control in another frame. Coordinates are in document pixels while masks
/// remain local to the candidate image.
#[derive(Debug, Clone, Copy)]
pub struct ReconstructionCandidate<'a> {
    pub document_x: i64,
    pub document_y: i64,
    pub width: u32,
    pub height: u32,
    pub excluded_regions: &'a [MaskRegion],
}

/// An owned replacement region in document coordinates.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReconstructedRegion {
    pub document_x: i64,
    pub document_y: i64,
    pub pixels: RgbaImage,
}

/// Reconstructs floating-control masks from aligned frames that cover the same
/// document region without an ignore/floating mask.
///
/// Prefers the clearest single candidate that fully covers a target rectangle;
/// when no single candidate covers 100% of the mask (e.g. a wide bar split
/// across adjacent scroll overlaps), subdivides the target rectangle cleanly
/// across multiple non-overlapping candidates.
///
/// Candidate pixels are requested one region at a time through `load_region`,
/// so callers can keep full-resolution decoding bounded instead of retaining
/// whole frames. `Keep` masks always win: removable masks are subtracted from
/// them at the rectangle level before reconstruction.
pub fn reconstruct_obscured_regions<E, F>(
    owner_document_origin: (i64, i64),
    masks: &[MaskRegion],
    candidates: &[ReconstructionCandidate<'_>],
    mut load_region: F,
) -> Result<Vec<ReconstructedRegion>, E>
where
    F: FnMut(usize, u32, u32, u32, u32) -> Result<RgbaImage, E>,
{
    #[derive(Debug)]
    struct BestRegion {
        document_x: i64,
        document_y: i64,
        width: u32,
        height: u32,
        score: Option<f64>,
        pixels: Option<RgbaImage>,
    }

    let keep_masks: Vec<(u32, u32, u32, u32)> = masks
        .iter()
        .filter(|mask| mask.mask_type == MaskType::Keep)
        .map(|mask| (mask.x, mask.y, mask.width, mask.height))
        .collect();
    let mut regions: Vec<BestRegion> = masks
        .iter()
        .filter(|mask| {
            matches!(mask.mask_type, MaskType::FloatingControl | MaskType::Ignore)
                && mask.width > 0
                && mask.height > 0
        })
        .flat_map(|mask| {
            subtract_rects((mask.x, mask.y, mask.width, mask.height), &keep_masks)
                .into_iter()
                .map(|(x, y, width, height)| BestRegion {
                    document_x: owner_document_origin.0.saturating_add(i64::from(x)),
                    document_y: owner_document_origin.1.saturating_add(i64::from(y)),
                    width,
                    height,
                    score: None,
                    pixels: None,
                })
        })
        .collect();

    let mut output = Vec::with_capacity(regions.len());
    for region in &mut regions {
        for (candidate_index, candidate) in candidates.iter().enumerate() {
            if !candidate_can_reconstruct(
                candidate,
                (
                    region.document_x,
                    region.document_y,
                    region.width,
                    region.height,
                ),
            ) {
                continue;
            }
            let source_x = (region.document_x - candidate.document_x) as u32;
            let source_y = (region.document_y - candidate.document_y) as u32;
            let image = load_region(
                candidate_index,
                source_x,
                source_y,
                region.width,
                region.height,
            )?;
            if image.width() != region.width || image.height() != region.height {
                continue;
            }
            let score = local_detail_score(&image, 0, 0, region.width, region.height);
            if region.score.is_some_and(|current| current >= score) {
                continue;
            }
            region.score = Some(score);
            region.pixels = Some(image);
        }

        if let Some(pixels) = region.pixels.take() {
            output.push(ReconstructedRegion {
                document_x: region.document_x,
                document_y: region.document_y,
                pixels,
            });
        } else {
            // Fallback: reconstruct from multiple partial candidates without
            // overlapping emitted sub-rectangles.
            let partial = reconstruct_partial_region(
                (
                    region.document_x,
                    region.document_y,
                    region.width,
                    region.height,
                ),
                candidates,
                &mut load_region,
            )?;
            output.extend(partial);
        }
    }

    Ok(output)
}

type RectU32 = (u32, u32, u32, u32);

fn reconstruct_partial_region<E, F>(
    region: (i64, i64, u32, u32),
    candidates: &[ReconstructionCandidate<'_>],
    load_region: &mut F,
) -> Result<Vec<ReconstructedRegion>, E>
where
    F: FnMut(usize, u32, u32, u32, u32) -> Result<RgbaImage, E>,
{
    const MAX_PARTIAL_PIECES: usize = 64;
    let (region_x, region_y, region_w, region_h) = region;
    if region_w == 0 || region_h == 0 || candidates.is_empty() {
        return Ok(Vec::new());
    }

    // Precompute each candidate's clean region-local rectangles.
    let mut candidate_clean: Vec<(usize, Vec<RectU32>)> = Vec::new();
    for (candidate_index, candidate) in candidates.iter().enumerate() {
        let Some(local_intersection) = intersect_doc_rect_to_region_local(
            region,
            (
                candidate.document_x,
                candidate.document_y,
                candidate.width,
                candidate.height,
            ),
        ) else {
            continue;
        };

        let cand_keeps: Vec<RectU32> = candidate
            .excluded_regions
            .iter()
            .filter(|mask| mask.mask_type == MaskType::Keep && mask.width > 0 && mask.height > 0)
            .map(|mask| (mask.x, mask.y, mask.width, mask.height))
            .collect();
        let mut exclusions_in_region: Vec<RectU32> = Vec::new();
        for mask in candidate.excluded_regions {
            if !matches!(mask.mask_type, MaskType::FloatingControl | MaskType::Ignore)
                || mask.width == 0
                || mask.height == 0
            {
                continue;
            }
            for (ex, ey, ew, eh) in
                subtract_rects((mask.x, mask.y, mask.width, mask.height), &cand_keeps)
            {
                let mask_doc = (
                    candidate.document_x.saturating_add(i64::from(ex)),
                    candidate.document_y.saturating_add(i64::from(ey)),
                    ew,
                    eh,
                );
                if let Some(clipped) = intersect_doc_rect_to_region_local(region, mask_doc) {
                    exclusions_in_region.push(clipped);
                }
            }
        }
        let clean = subtract_rects(local_intersection, &exclusions_in_region);
        if !clean.is_empty() {
            candidate_clean.push((candidate_index, clean));
        }
    }

    if candidate_clean.is_empty() {
        return Ok(Vec::new());
    }

    let mut uncovered = vec![(0u32, 0u32, region_w, region_h)];
    let mut pieces = Vec::new();

    while let Some(target) = uncovered.first().copied() {
        if pieces.len() >= MAX_PARTIAL_PIECES {
            break;
        }
        let mut best_area = 0u64;
        let mut best_matches: Vec<(usize, RectU32)> = Vec::new();
        for (candidate_index, clean_rects) in &candidate_clean {
            for &clean in clean_rects {
                let Some(overlap) = intersect_u32_rects(target, clean) else {
                    continue;
                };
                let area = u64::from(overlap.2) * u64::from(overlap.3);
                if area > best_area {
                    best_area = area;
                    best_matches.clear();
                    best_matches.push((*candidate_index, overlap));
                } else if area == best_area && area > 0 {
                    best_matches.push((*candidate_index, overlap));
                }
            }
        }
        if best_matches.is_empty() {
            uncovered.remove(0);
            continue;
        }

        let mut chosen: Option<(RectU32, f64, RgbaImage)> = None;
        for (candidate_index, piece) in best_matches {
            let candidate = &candidates[candidate_index];
            let doc_x = region_x.saturating_add(i64::from(piece.0));
            let doc_y = region_y.saturating_add(i64::from(piece.1));
            let source_x = (doc_x - candidate.document_x) as u32;
            let source_y = (doc_y - candidate.document_y) as u32;
            let image = load_region(candidate_index, source_x, source_y, piece.2, piece.3)?;
            if image.width() != piece.2 || image.height() != piece.3 {
                continue;
            }
            let score = local_detail_score(&image, 0, 0, piece.2, piece.3);
            if chosen
                .as_ref()
                .is_none_or(|(_, current_score, _)| score > *current_score)
            {
                chosen = Some((piece, score, image));
            }
        }

        let Some((piece, _, pixels)) = chosen else {
            uncovered.remove(0);
            continue;
        };
        pieces.push(ReconstructedRegion {
            document_x: region_x.saturating_add(i64::from(piece.0)),
            document_y: region_y.saturating_add(i64::from(piece.1)),
            pixels,
        });
        let mut next_uncovered = Vec::new();
        for rect in uncovered {
            next_uncovered.extend(subtract_rects(rect, &[piece]));
        }
        uncovered = next_uncovered;
    }

    Ok(pieces)
}

fn intersect_doc_rect_to_region_local(
    region: (i64, i64, u32, u32),
    other: (i64, i64, u32, u32),
) -> Option<(u32, u32, u32, u32)> {
    let left = region.0.max(other.0);
    let top = region.1.max(other.1);
    let right = region
        .0
        .saturating_add(i64::from(region.2))
        .min(other.0.saturating_add(i64::from(other.2)));
    let bottom = region
        .1
        .saturating_add(i64::from(region.3))
        .min(other.1.saturating_add(i64::from(other.3)));
    if right <= left || bottom <= top {
        return None;
    }
    Some((
        (left - region.0) as u32,
        (top - region.1) as u32,
        (right - left) as u32,
        (bottom - top) as u32,
    ))
}

fn intersect_u32_rects(
    a: (u32, u32, u32, u32),
    b: (u32, u32, u32, u32),
) -> Option<(u32, u32, u32, u32)> {
    let left = a.0.max(b.0);
    let top = a.1.max(b.1);
    let right = a.0.saturating_add(a.2).min(b.0.saturating_add(b.2));
    let bottom = a.1.saturating_add(a.3).min(b.1.saturating_add(b.3));
    if right <= left || bottom <= top {
        return None;
    }
    Some((left, top, right - left, bottom - top))
}

/// Composites a reconstructed patch onto `canvas` in linear light with a smooth
/// cosine feather across the inner `feather_px` border of the patch.
/// `canvas_origin` is the document-space coordinate of `canvas`'s `(0, 0)` pixel.
pub fn blend_reconstructed_region_feathered(
    canvas: &mut RgbaImage,
    canvas_origin: (i64, i64),
    region: &ReconstructedRegion,
    feather_px: u32,
) {
    let rw = region.pixels.width();
    let rh = region.pixels.height();
    let cw = canvas.width();
    let ch = canvas.height();
    if rw == 0 || rh == 0 || cw == 0 || ch == 0 {
        return;
    }
    let feather = feather_px.min(rw / 2).min(rh / 2);
    for py in 0..rh {
        let cy = region.document_y.saturating_add(i64::from(py)) - canvas_origin.1;
        if !(0..i64::from(ch)).contains(&cy) {
            continue;
        }
        let dy_edge = py.min(rh - 1 - py);
        for px in 0..rw {
            let cx = region.document_x.saturating_add(i64::from(px)) - canvas_origin.0;
            if !(0..i64::from(cw)).contains(&cx) {
                continue;
            }
            let src = region.pixels.get_pixel(px, py).0;
            let dist = dy_edge.min(px).min(rw - 1 - px);
            if feather == 0 || dist >= feather {
                canvas.put_pixel(cx as u32, cy as u32, image::Rgba(src));
                continue;
            }
            let t = f64::from(dist + 1) / f64::from(feather + 1);
            let w = 0.5 - 0.5 * (std::f64::consts::PI * t).cos();
            let inv = 1.0 - w;
            let dst = canvas.get_pixel(cx as u32, cy as u32).0;
            let blended = [
                stitch_formats::linear_to_srgb(
                    stitch_formats::srgb_to_linear(src[0]) * w
                        + stitch_formats::srgb_to_linear(dst[0]) * inv,
                ),
                stitch_formats::linear_to_srgb(
                    stitch_formats::srgb_to_linear(src[1]) * w
                        + stitch_formats::srgb_to_linear(dst[1]) * inv,
                ),
                stitch_formats::linear_to_srgb(
                    stitch_formats::srgb_to_linear(src[2]) * w
                        + stitch_formats::srgb_to_linear(dst[2]) * inv,
                ),
                (f64::from(src[3]) * w + f64::from(dst[3]) * inv)
                    .round()
                    .clamp(0.0, 255.0) as u8,
            ];
            canvas.put_pixel(cx as u32, cy as u32, image::Rgba(blended));
        }
    }
}

/// Subtracts every `removals` rectangle from `subject`, returning the
/// remainder as a minimal set of non-overlapping rectangles. A subject fully
/// covered by removals yields nothing.
fn subtract_rects(
    (subject_x, subject_y, subject_width, subject_height): (u32, u32, u32, u32),
    removals: &[(u32, u32, u32, u32)],
) -> Vec<(u32, u32, u32, u32)> {
    let mut remainder = vec![(subject_x, subject_y, subject_width, subject_height)];
    for &(removal_x, removal_y, removal_width, removal_height) in removals {
        let mut next = Vec::new();
        for &(x, y, width, height) in &remainder {
            let right = x.saturating_add(width);
            let bottom = y.saturating_add(height);
            let removal_right = removal_x.saturating_add(removal_width);
            let removal_bottom = removal_y.saturating_add(removal_height);
            if removal_x >= right
                || x >= removal_right
                || removal_y >= bottom
                || y >= removal_bottom
            {
                next.push((x, y, width, height));
                continue;
            }
            let clipped_top = y.max(removal_y);
            let clipped_bottom = bottom.min(removal_bottom);
            let clipped_left = x.max(removal_x);
            let clipped_right = right.min(removal_right);

            // Split the remaining middle band into left and right pieces.
            // Emitting full-height side strips together with full-width top
            // and bottom strips would double-cover their corner regions.
            if clipped_top > y {
                next.push((x, y, width, clipped_top - y));
            }
            if clipped_bottom < bottom {
                next.push((x, clipped_bottom, width, bottom - clipped_bottom));
            }
            if clipped_left > x && clipped_top < clipped_bottom {
                next.push((
                    x,
                    clipped_top,
                    clipped_left - x,
                    clipped_bottom - clipped_top,
                ));
            }
            if clipped_right < right && clipped_top < clipped_bottom {
                next.push((
                    clipped_right,
                    clipped_top,
                    right - clipped_right,
                    clipped_bottom - clipped_top,
                ));
            }
        }
        remainder = next;
    }
    remainder
}

fn candidate_can_reconstruct(
    candidate: &ReconstructionCandidate<'_>,
    region: (i64, i64, u32, u32),
) -> bool {
    let region_right = region.0.saturating_add(i64::from(region.2));
    let region_bottom = region.1.saturating_add(i64::from(region.3));
    let candidate_right = candidate
        .document_x
        .saturating_add(i64::from(candidate.width));
    let candidate_bottom = candidate
        .document_y
        .saturating_add(i64::from(candidate.height));
    if region.0 < candidate.document_x
        || region.1 < candidate.document_y
        || region_right > candidate_right
        || region_bottom > candidate_bottom
    {
        return false;
    }

    let local_left = (region.0 - candidate.document_x) as u32;
    let local_top = (region.1 - candidate.document_y) as u32;
    let local_region = (local_left, local_top, region.2, region.3);
    if candidate.excluded_regions.iter().any(|mask| {
        mask.mask_type == MaskType::Keep
            && rectangle_contains((mask.x, mask.y, mask.width, mask.height), local_region)
    }) {
        return true;
    }
    candidate.excluded_regions.iter().all(|mask| {
        if !matches!(mask.mask_type, MaskType::FloatingControl | MaskType::Ignore) {
            return true;
        }
        !rectangles_overlap(local_region, (mask.x, mask.y, mask.width, mask.height))
    })
}

fn rectangle_contains(
    (outer_x, outer_y, outer_width, outer_height): (u32, u32, u32, u32),
    (inner_x, inner_y, inner_width, inner_height): (u32, u32, u32, u32),
) -> bool {
    inner_x >= outer_x
        && inner_y >= outer_y
        && inner_x.saturating_add(inner_width) <= outer_x.saturating_add(outer_width)
        && inner_y.saturating_add(inner_height) <= outer_y.saturating_add(outer_height)
}

fn rectangles_overlap(
    (left_a, top_a, width_a, height_a): (u32, u32, u32, u32),
    (left_b, top_b, width_b, height_b): (u32, u32, u32, u32),
) -> bool {
    left_a < left_b.saturating_add(width_b)
        && left_b < left_a.saturating_add(width_a)
        && top_a < top_b.saturating_add(height_b)
        && top_b < top_a.saturating_add(height_a)
}

fn local_detail_score(image: &RgbaImage, x: u32, y: u32, width: u32, height: u32) -> f64 {
    let step_x = width.div_ceil(32).max(1);
    let step_y = height.div_ceil(32).max(1);
    let right = x.saturating_add(width).min(image.width());
    let bottom = y.saturating_add(height).min(image.height());
    let mut total = 0u64;
    let mut samples = 0u64;

    for sample_y in (y..bottom).step_by(step_y as usize) {
        for sample_x in (x..right).step_by(step_x as usize) {
            let center = luminance(image.get_pixel(sample_x, sample_y).0);
            let right_x = sample_x.saturating_add(1).min(image.width() - 1);
            let bottom_y = sample_y.saturating_add(1).min(image.height() - 1);
            total = total
                .saturating_add(u64::from(
                    center.abs_diff(luminance(image.get_pixel(right_x, sample_y).0)),
                ))
                .saturating_add(u64::from(
                    center.abs_diff(luminance(image.get_pixel(sample_x, bottom_y).0)),
                ));
            samples += 2;
        }
    }

    if samples == 0 {
        0.0
    } else {
        total as f64 / samples as f64
    }
}

fn luminance(pixel: [u8; 4]) -> u8 {
    ((u32::from(pixel[0]) * 54 + u32::from(pixel[1]) * 183 + u32::from(pixel[2]) * 19) / 256) as u8
}

#[derive(Debug, Clone, Copy, Default)]
pub struct MotionSummary {
    pub total_tiles: usize,
    pub reliable_tiles: usize,
    pub content_tiles: usize,
    pub fixed_tiles: usize,
    pub content_coverage: f64,
    pub fixed_overlay_coverage: f64,
    pub content_consensus: f64,
    pub mean_content_score: f64,
}

pub fn summarize_motion(field: &MotionField, expected_y: i32, expected_x: i32) -> MotionSummary {
    let total_tiles = field.displacements.iter().map(Vec::len).sum::<usize>();
    let mut summary = MotionSummary {
        total_tiles,
        ..MotionSummary::default()
    };
    let mut content_score = 0.0;
    let expected_y = expected_y as f32;
    let expected_x = expected_x as f32;
    let expected_is_motion = expected_y.abs().max(expected_x.abs()) >= 4.0;

    for &(displacement_y, displacement_x, score) in field.displacements.iter().flatten() {
        if score < 0.5 {
            continue;
        }
        summary.reliable_tiles += 1;
        let is_content = (displacement_y - expected_y).abs() <= 3.0
            && (displacement_x - expected_x).abs() <= 3.0;
        let is_fixed =
            expected_is_motion && displacement_y.abs() <= 2.0 && displacement_x.abs() <= 2.0;
        if is_content {
            summary.content_tiles += 1;
            content_score += f64::from(score);
        } else if is_fixed {
            summary.fixed_tiles += 1;
        }
    }

    if total_tiles > 0 {
        summary.content_coverage = summary.content_tiles as f64 / total_tiles as f64;
        summary.fixed_overlay_coverage = summary.fixed_tiles as f64 / total_tiles as f64;
    }
    if summary.reliable_tiles > 0 {
        summary.content_consensus = summary.content_tiles as f64 / summary.reliable_tiles as f64;
    }
    if summary.content_tiles > 0 {
        summary.mean_content_score = content_score / summary.content_tiles as f64;
    }
    summary
}

pub fn classify_tiles(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
    tile_size: u32,
) -> Vec<MaskRegion> {
    let field = crate::alignment::compute_local_motion(above, below, offset_y, offset_x, tile_size);
    let expected_is_motion = offset_y.abs().max(offset_x.abs()) >= 4;
    let mut regions = Vec::new();

    if !expected_is_motion || field.displacements.is_empty() {
        return regions;
    }
    let grid_height = field.displacements.len();
    let grid_width = field.displacements[0].len();
    if grid_width == 0 {
        return regions;
    }

    let mut fixed = vec![false; grid_height * grid_width];
    for (grid_y, row) in field.displacements.iter().enumerate() {
        for (grid_x, &(displacement_y, displacement_x, score)) in row.iter().enumerate() {
            if score >= 0.5 && displacement_y.abs() <= 2.0 && displacement_x.abs() <= 2.0 {
                fixed[grid_y * grid_width + grid_x] = true;
            }
        }
    }

    // Group 4-connected fixed tiles into unified control bounding boxes so
    // multi-tile bars/FABs behave as a single logical control under
    // `KeepOneRepresentative` and edge expansion.
    let mut visited = vec![false; grid_height * grid_width];
    let mut stack = Vec::new();
    for start_y in 0..grid_height {
        for start_x in 0..grid_width {
            let start_idx = start_y * grid_width + start_x;
            if !fixed[start_idx] || visited[start_idx] {
                continue;
            }
            visited[start_idx] = true;
            stack.push((start_x, start_y));
            let (mut min_x, mut max_x) = (start_x, start_x);
            let (mut min_y, mut max_y) = (start_y, start_y);

            while let Some((gx, gy)) = stack.pop() {
                min_x = min_x.min(gx);
                max_x = max_x.max(gx);
                min_y = min_y.min(gy);
                max_y = max_y.max(gy);

                let neighbors = [
                    (gx.checked_sub(1), Some(gy)),
                    ((gx + 1 < grid_width).then_some(gx + 1), Some(gy)),
                    (Some(gx), gy.checked_sub(1)),
                    (Some(gx), (gy + 1 < grid_height).then_some(gy + 1)),
                ];
                for (nx, ny) in neighbors {
                    let (Some(nx), Some(ny)) = (nx, ny) else {
                        continue;
                    };
                    let idx = ny * grid_width + nx;
                    if fixed[idx] && !visited[idx] {
                        visited[idx] = true;
                        stack.push((nx, ny));
                    }
                }
            }

            let x = (min_x as u32).saturating_mul(tile_size).min(above.width());
            let y = (min_y as u32).saturating_mul(tile_size).min(above.height());
            let right = ((max_x as u32 + 1).saturating_mul(tile_size)).min(above.width());
            let bottom = ((max_y as u32 + 1).saturating_mul(tile_size)).min(above.height());
            if right > x && bottom > y {
                regions.push(MaskRegion {
                    x,
                    y,
                    width: right - x,
                    height: bottom - y,
                    mask_type: MaskType::FloatingControl,
                });
            }
        }
    }

    debug!("Detected {} floating control regions", regions.len());
    regions
}

/// Expands masks over nearby edge/shadow falloff while bounding every side by
/// `max_expand` pixels. Two pixels of safety padding are retained even when
/// the surrounding region is flat.
pub fn expand_masks_edge_aware(
    masks: &[MaskRegion],
    image: &GrayImage,
    max_expand: u32,
) -> Vec<MaskRegion> {
    let max_expand = max_expand.min(32);
    masks
        .iter()
        .map(|mask| {
            let left = outward_extent(image, mask, Edge::Left, max_expand);
            let right = outward_extent(image, mask, Edge::Right, max_expand);
            let top = outward_extent(image, mask, Edge::Top, max_expand);
            let bottom = outward_extent(image, mask, Edge::Bottom, max_expand);

            expand_mask_rect(
                mask,
                image.width(),
                image.height(),
                left,
                right,
                top,
                bottom,
            )
        })
        .collect()
}

/// Expands floating-control masks outward using aligned inter-frame residuals
/// `|above(x, y) - below(x - offset_x, y - offset_y)|`.
///
/// Unlike single-frame contrast expansion, inter-frame residuals capture soft
/// drop shadows and translucent glass blur around floating controls while
/// stopping cleanly at matching scrolled background content. `Keep` masks are
/// returned unchanged.
pub fn expand_masks_residual_aware(
    masks: &[MaskRegion],
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
    max_expand: u32,
) -> Vec<MaskRegion> {
    let max_expand = max_expand.min(32);
    masks
        .iter()
        .map(|mask| {
            if mask.mask_type == MaskType::Keep {
                return mask.clone();
            }
            let left = outward_residual_extent(
                above,
                below,
                offset_y,
                offset_x,
                mask,
                Edge::Left,
                max_expand,
            );
            let right = outward_residual_extent(
                above,
                below,
                offset_y,
                offset_x,
                mask,
                Edge::Right,
                max_expand,
            );
            let top = outward_residual_extent(
                above,
                below,
                offset_y,
                offset_x,
                mask,
                Edge::Top,
                max_expand,
            );
            let bottom = outward_residual_extent(
                above,
                below,
                offset_y,
                offset_x,
                mask,
                Edge::Bottom,
                max_expand,
            );
            expand_mask_rect(
                mask,
                above.width(),
                above.height(),
                left,
                right,
                top,
                bottom,
            )
        })
        .collect()
}

fn expand_mask_rect(
    mask: &MaskRegion,
    image_width: u32,
    image_height: u32,
    left: u32,
    right: u32,
    top: u32,
    bottom: u32,
) -> MaskRegion {
    let original_left = mask.x.min(image_width);
    let original_top = mask.y.min(image_height);
    let original_right = mask.x.saturating_add(mask.width).min(image_width);
    let original_bottom = mask.y.saturating_add(mask.height).min(image_height);
    let expanded_left = original_left.saturating_sub(left);
    let expanded_top = original_top.saturating_sub(top);
    let expanded_right = original_right.saturating_add(right).min(image_width);
    let expanded_bottom = original_bottom.saturating_add(bottom).min(image_height);

    MaskRegion {
        x: expanded_left,
        y: expanded_top,
        width: expanded_right.saturating_sub(expanded_left),
        height: expanded_bottom.saturating_sub(expanded_top),
        mask_type: mask.mask_type,
    }
}

/// Render-time view of a document's floating-control policy.
///
/// Analysis stores detected masks non-destructively as
/// [`MaskType::FloatingControl`]; this policy decides which of them remove
/// content during a render, so changing [`FloatingControlMode`] takes effect
/// immediately without reanalysis. User-authored masks are never rewritten:
/// [`MaskType::Keep`] regions always stay visible and [`MaskType::Ignore`]
/// regions always remove content.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FloatingMaskPolicy {
    mode: FloatingControlMode,
    representative: Option<(Uuid, usize)>,
}

impl FloatingMaskPolicy {
    /// Resolves the policy for a project document. The representative is the
    /// first automatically detected floating-control mask on an enabled
    /// stitch connecting consecutive sources in document order, and only
    /// exists under [`FloatingControlMode::KeepOneRepresentative`].
    pub fn for_document(doc: &ProjectDocument) -> Self {
        let representative =
            if doc.floating_control_mode == FloatingControlMode::KeepOneRepresentative {
                doc.sources.windows(2).find_map(|pair| {
                    let stitch = doc.stitches.iter().find(|stitch| {
                        stitch.enabled
                            && stitch.above_source_id == pair[0].id
                            && stitch.below_source_id == pair[1].id
                    })?;
                    stitch
                        .floating_masks
                        .iter()
                        .position(|mask| mask.mask_type == MaskType::FloatingControl)
                        .map(|mask_index| (stitch.id, mask_index))
                })
            } else {
                None
            };
        Self {
            mode: doc.floating_control_mode,
            representative,
        }
    }

    /// Whether the automatically detected floating-control mask at
    /// `mask_index` of the stitch identified by `stitch_id` removes content
    /// under this policy.
    pub fn removes_floating_control(&self, stitch_id: Uuid, mask_index: usize) -> bool {
        match self.mode {
            FloatingControlMode::PreserveEverything => false,
            FloatingControlMode::KeepOneRepresentative => {
                self.representative != Some((stitch_id, mask_index))
            }
            FloatingControlMode::RemoveRepeated | FloatingControlMode::Manual => true,
        }
    }

    /// Whether the mask at `mask_index` of `stitch_id` is the single
    /// representative kept visible under
    /// [`FloatingControlMode::KeepOneRepresentative`].
    pub fn kept_representative(&self, stitch_id: Uuid, mask_index: usize) -> bool {
        self.representative == Some((stitch_id, mask_index))
    }

    /// Whether `mask` removes content, honoring user-authored mask types
    /// before consulting the floating-control policy.
    pub fn removes_mask(&self, stitch_id: Uuid, mask_index: usize, mask: &MaskRegion) -> bool {
        match mask.mask_type {
            MaskType::Keep => false,
            MaskType::Ignore => true,
            MaskType::FloatingControl => self.removes_floating_control(stitch_id, mask_index),
        }
    }
}

#[derive(Clone, Copy)]
enum Edge {
    Left,
    Right,
    Top,
    Bottom,
}

fn outward_extent(image: &GrayImage, mask: &MaskRegion, edge: Edge, maximum: u32) -> u32 {
    let available = match edge {
        Edge::Left => mask.x.min(image.width()),
        Edge::Right => image
            .width()
            .saturating_sub(mask.x.saturating_add(mask.width).min(image.width())),
        Edge::Top => mask.y.min(image.height()),
        Edge::Bottom => image
            .height()
            .saturating_sub(mask.y.saturating_add(mask.height).min(image.height())),
    };
    let limit = maximum.min(available);
    let mut extent = limit.min(2);
    let mut low_contrast_streak = 0u32;
    for distance in 2..=limit {
        let contrast = ring_contrast(image, mask, edge, distance);
        if contrast >= 3.0 {
            extent = distance;
            low_contrast_streak = 0;
        } else {
            low_contrast_streak += 1;
            if low_contrast_streak >= 3 {
                break;
            }
        }
    }
    extent.min(limit)
}

fn outward_residual_extent(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
    mask: &MaskRegion,
    edge: Edge,
    maximum: u32,
) -> u32 {
    let available = match edge {
        Edge::Left => mask.x.min(above.width()),
        Edge::Right => above
            .width()
            .saturating_sub(mask.x.saturating_add(mask.width).min(above.width())),
        Edge::Top => mask.y.min(above.height()),
        Edge::Bottom => above
            .height()
            .saturating_sub(mask.y.saturating_add(mask.height).min(above.height())),
    };
    let limit = maximum.min(available);
    if limit == 0 {
        return 0;
    }

    let mut extent = limit.min(2);
    let mut low_residual_streak = 0u32;
    let mut saw_overlap = false;
    for distance in 1..=limit {
        let Some((mean_residual, changed_fraction)) =
            ring_interframe_residual(above, below, offset_y, offset_x, mask, edge, distance)
        else {
            continue;
        };
        saw_overlap = true;
        if mean_residual >= 6.0 || changed_fraction >= 0.20 {
            extent = extent.max(distance);
            low_residual_streak = 0;
        } else {
            low_residual_streak += 1;
            if low_residual_streak >= 3 {
                break;
            }
        }
    }
    if !saw_overlap {
        return outward_extent(above, mask, edge, maximum);
    }
    extent.min(limit)
}

fn ring_interframe_residual(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
    mask: &MaskRegion,
    edge: Edge,
    distance: u32,
) -> Option<(f64, f64)> {
    if above.width() == 0 || above.height() == 0 || below.width() == 0 || below.height() == 0 {
        return None;
    }
    let left = mask.x.min(above.width());
    let right = mask.x.saturating_add(mask.width).min(above.width());
    let top = mask.y.min(above.height());
    let bottom = mask.y.saturating_add(mask.height).min(above.height());
    let mut total_diff = 0u64;
    let mut changed = 0u64;
    let mut samples = 0u64;

    let mut sample = |ax: u32, ay: u32| {
        let bx = i64::from(ax) - i64::from(offset_x);
        let by = i64::from(ay) - i64::from(offset_y);
        if !(0..i64::from(below.width())).contains(&bx)
            || !(0..i64::from(below.height())).contains(&by)
        {
            return;
        }
        let diff =
            above.get_pixel(ax, ay).0[0].abs_diff(below.get_pixel(bx as u32, by as u32).0[0]);
        total_diff += u64::from(diff);
        if diff >= 8 {
            changed += 1;
        }
        samples += 1;
    };

    match edge {
        Edge::Left if left >= distance => {
            let x = left - distance;
            for y in top..bottom {
                sample(x, y);
            }
        }
        Edge::Right if right.saturating_add(distance) <= above.width() => {
            let x = right + distance - 1;
            for y in top..bottom {
                sample(x, y);
            }
        }
        Edge::Top if top >= distance => {
            let y = top - distance;
            for x in left..right {
                sample(x, y);
            }
        }
        Edge::Bottom if bottom.saturating_add(distance) <= above.height() => {
            let y = bottom + distance - 1;
            for x in left..right {
                sample(x, y);
            }
        }
        _ => {}
    }

    if samples == 0 {
        None
    } else {
        Some((
            total_diff as f64 / samples as f64,
            changed as f64 / samples as f64,
        ))
    }
}

fn ring_contrast(image: &GrayImage, mask: &MaskRegion, edge: Edge, distance: u32) -> f64 {
    if image.width() == 0 || image.height() == 0 {
        return 0.0;
    }
    let left = mask.x.min(image.width());
    let right = mask.x.saturating_add(mask.width).min(image.width());
    let top = mask.y.min(image.height());
    let bottom = mask.y.saturating_add(mask.height).min(image.height());
    let mut total = 0u64;
    let mut samples = 0u64;

    match edge {
        Edge::Left if left >= distance => {
            let outer_x = left - distance;
            let inner_x = outer_x.saturating_add(1).min(image.width() - 1);
            for y in top..bottom {
                total += u64::from(
                    image.get_pixel(outer_x, y).0[0].abs_diff(image.get_pixel(inner_x, y).0[0]),
                );
                samples += 1;
            }
        }
        Edge::Right if right.saturating_add(distance) <= image.width() => {
            let outer_x = right + distance - 1;
            let inner_x = outer_x.saturating_sub(1);
            for y in top..bottom {
                total += u64::from(
                    image.get_pixel(outer_x, y).0[0].abs_diff(image.get_pixel(inner_x, y).0[0]),
                );
                samples += 1;
            }
        }
        Edge::Top if top >= distance => {
            let outer_y = top - distance;
            let inner_y = outer_y.saturating_add(1).min(image.height() - 1);
            for x in left..right {
                total += u64::from(
                    image.get_pixel(x, outer_y).0[0].abs_diff(image.get_pixel(x, inner_y).0[0]),
                );
                samples += 1;
            }
        }
        Edge::Bottom if bottom.saturating_add(distance) <= image.height() => {
            let outer_y = bottom + distance - 1;
            let inner_y = outer_y.saturating_sub(1);
            for x in left..right {
                total += u64::from(
                    image.get_pixel(x, outer_y).0[0].abs_diff(image.get_pixel(x, inner_y).0[0]),
                );
                samples += 1;
            }
        }
        _ => {}
    }

    if samples == 0 {
        0.0
    } else {
        total as f64 / samples as f64
    }
}

#[cfg(test)]
mod tests {
    use image::Rgba;

    use super::*;
    use crate::types::{
        AlignmentResult, AlignmentStatus, CompositionMode, ExportSettings, SourceAsset, Stitch,
    };

    #[test]
    fn edge_aware_expansion_includes_a_high_contrast_halo() {
        let mut image = GrayImage::from_pixel(64, 64, image::Luma([20]));
        for y in 17..47 {
            for x in 17..47 {
                image.put_pixel(x, y, image::Luma([90]));
            }
        }
        for y in 20..44 {
            for x in 20..44 {
                image.put_pixel(x, y, image::Luma([230]));
            }
        }
        let mask = MaskRegion {
            x: 20,
            y: 20,
            width: 24,
            height: 24,
            mask_type: MaskType::FloatingControl,
        };

        let expanded = expand_masks_edge_aware(&[mask], &image, 32);

        assert_eq!((expanded[0].x, expanded[0].y), (16, 16));
        assert_eq!((expanded[0].width, expanded[0].height), (32, 32));
    }

    #[test]
    fn edge_aware_expansion_is_bounded_to_thirty_two_pixels() {
        let image = GrayImage::from_fn(128, 128, |x, y| {
            image::Luma([if (x + y) % 2 == 0 { 0 } else { 255 }])
        });
        let mask = MaskRegion {
            x: 48,
            y: 48,
            width: 32,
            height: 32,
            mask_type: MaskType::FloatingControl,
        };

        let expanded = expand_masks_edge_aware(&[mask], &image, 100);

        assert_eq!((expanded[0].x, expanded[0].y), (16, 16));
        assert_eq!((expanded[0].width, expanded[0].height), (96, 96));
    }

    #[test]
    fn reconstruction_uses_the_clearest_unmasked_aligned_frame() {
        let owner_mask = MaskRegion {
            x: 2,
            y: 2,
            width: 4,
            height: 4,
            mask_type: MaskType::FloatingControl,
        };
        let flat = RgbaImage::from_pixel(8, 8, Rgba([40, 40, 40, 255]));
        let detailed = RgbaImage::from_fn(8, 8, |x, y| {
            if (x + y) % 2 == 0 {
                Rgba([10, 20, 30, 255])
            } else {
                Rgba([220, 230, 240, 255])
            }
        });
        let candidates = [
            ReconstructionCandidate {
                document_x: 0,
                document_y: 0,
                width: 8,
                height: 8,
                excluded_regions: &[],
            },
            ReconstructionCandidate {
                document_x: 0,
                document_y: 0,
                width: 8,
                height: 8,
                excluded_regions: &[],
            },
        ];

        let regions = reconstruct_obscured_regions(
            (0, 0),
            &[owner_mask],
            &candidates,
            |index, x, y, width, height| -> Result<RgbaImage, ()> {
                Ok(if index == 0 {
                    crop(&flat, x, y, width, height)
                } else {
                    crop(&detailed, x, y, width, height)
                })
            },
        )
        .expect("reconstruction should succeed");

        assert_eq!(regions.len(), 1);
        assert_eq!((regions[0].document_x, regions[0].document_y), (2, 2));
        assert_eq!(
            regions[0].pixels,
            image::imageops::crop_imm(&detailed, 2, 2, 4, 4).to_image()
        );
    }

    fn crop(image: &RgbaImage, x: u32, y: u32, width: u32, height: u32) -> RgbaImage {
        image::imageops::crop_imm(image, x, y, width, height).to_image()
    }

    #[test]
    fn reconstruction_skips_masked_candidates_and_keep_masks() {
        let floating = MaskRegion {
            x: 1,
            y: 1,
            width: 2,
            height: 2,
            mask_type: MaskType::FloatingControl,
        };
        let keep = MaskRegion {
            mask_type: MaskType::Keep,
            ..floating.clone()
        };
        let image = RgbaImage::from_pixel(4, 4, Rgba([80, 90, 100, 255]));
        let candidates = [ReconstructionCandidate {
            document_x: 0,
            document_y: 0,
            width: 4,
            height: 4,
            excluded_regions: std::slice::from_ref(&floating),
        }];

        let masked = reconstruct_obscured_regions(
            (0, 0),
            std::slice::from_ref(&floating),
            &candidates,
            |_, x, y, width, height| -> Result<RgbaImage, ()> {
                Ok(crop(&image, x, y, width, height))
            },
        )
        .expect("reconstruction should succeed");
        let kept = reconstruct_obscured_regions(
            (0, 0),
            &[keep],
            &candidates,
            |_, x, y, width, height| -> Result<RgbaImage, ()> {
                Ok(crop(&image, x, y, width, height))
            },
        )
        .expect("reconstruction should succeed");

        assert!(masked.is_empty());
        assert!(kept.is_empty());
    }

    #[test]
    fn partial_keep_mask_leaves_only_the_unkept_part_reconstructed() {
        let floating = MaskRegion {
            x: 0,
            y: 0,
            width: 8,
            height: 8,
            mask_type: MaskType::FloatingControl,
        };
        let keep = MaskRegion {
            x: 2,
            y: 2,
            width: 4,
            height: 8,
            mask_type: MaskType::Keep,
        };
        let detailed = RgbaImage::from_fn(10, 10, |x, y| {
            if (x + y) % 2 == 0 {
                Rgba([10, 20, 30, 255])
            } else {
                Rgba([220, 230, 240, 255])
            }
        });
        let candidates = [ReconstructionCandidate {
            document_x: 0,
            document_y: 0,
            width: 10,
            height: 10,
            excluded_regions: &[],
        }];

        let regions = reconstruct_obscured_regions(
            (0, 0),
            &[floating, keep],
            &candidates,
            |_, x, y, width, height| -> Result<RgbaImage, ()> {
                Ok(crop(&detailed, x, y, width, height))
            },
        )
        .expect("reconstruction should succeed");

        assert!(!regions.is_empty());
        let mut covered = [[false; 8]; 8];
        for region in &regions {
            let right = region.document_x + i64::from(region.pixels.width());
            let bottom = region.document_y + i64::from(region.pixels.height());
            let overlaps_keep =
                region.document_x < 6 && 2 < right && region.document_y < 10 && 2 < bottom;
            assert!(!overlaps_keep, "no region may overlap the keep rectangle");
            let y_start = region.document_y.max(0) as usize;
            let y_end = bottom.min(8) as usize;
            let x_start = region.document_x.max(0) as usize;
            let x_end = right.min(8) as usize;
            for row in covered.iter_mut().take(y_end).skip(y_start) {
                row[x_start..x_end].fill(true);
            }
        }
        for (y, row) in covered.iter().enumerate() {
            for (x, covered) in row.iter().enumerate() {
                let inside_keep = (2..6).contains(&x) && (2..8).contains(&y);
                assert_eq!(*covered, !inside_keep, "coverage at ({x}, {y})");
            }
        }
    }

    #[test]
    fn rectangle_subtraction_returns_pairwise_non_overlapping_partitions() {
        let remainder = subtract_rects((0, 0, 10, 10), &[(3, 3, 4, 4)]);

        assert_eq!(
            remainder
                .iter()
                .map(|(_, _, width, height)| u64::from(*width) * u64::from(*height))
                .sum::<u64>(),
            84
        );
        assert!(remainder
            .iter()
            .all(|(_, _, width, height)| *width > 0 && *height > 0));
        for (index, left) in remainder.iter().enumerate() {
            for right in remainder.iter().skip(index + 1) {
                assert!(
                    !rectangles_overlap(*left, *right),
                    "{left:?} overlaps {right:?}"
                );
            }
        }
    }

    fn stitch_with_masks(masks: Vec<MaskRegion>) -> Stitch {
        Stitch {
            id: Uuid::new_v4(),
            above_source_id: Uuid::new_v4(),
            below_source_id: Uuid::new_v4(),
            alignment: AlignmentResult {
                offset_y: 0,
                offset_x: 0,
                confidence: 0.9,
                ambiguity: 0.0,
                overlap_height: 1,
                content_coverage: 0.5,
                fixed_overlay_coverage: 0.0,
                status: AlignmentStatus::Accepted,
            },
            seam_path: Vec::new(),
            seam_origin: crate::types::SeamOrigin::Auto,
            floating_masks: masks,
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: true,
        }
    }

    fn policy_document(mode: FloatingControlMode, stitches: Vec<Stitch>) -> ProjectDocument {
        let mut sources = Vec::new();
        for stitch in &stitches {
            if !sources
                .iter()
                .any(|s: &SourceAsset| s.id == stitch.above_source_id)
            {
                sources.push(SourceAsset {
                    id: stitch.above_source_id,
                    content_hash: "sha256:placeholder".into(),
                    local_path: "sources/a.png".into(),
                    original_reference: None,
                    captured_at_utc: None,
                    width: 8,
                    height: 8,
                    orientation: 1,
                    mime_type: "image/png".into(),
                    source_platform: "test".into(),
                });
            }
            if !sources
                .iter()
                .any(|s: &SourceAsset| s.id == stitch.below_source_id)
            {
                sources.push(SourceAsset {
                    id: stitch.below_source_id,
                    content_hash: "sha256:placeholder".into(),
                    local_path: "sources/b.png".into(),
                    original_reference: None,
                    captured_at_utc: None,
                    width: 8,
                    height: 8,
                    orientation: 1,
                    mime_type: "image/png".into(),
                    source_platform: "test".into(),
                });
            }
        }
        ProjectDocument {
            version: crate::types::PROJECT_SCHEMA_VERSION.into(),
            engine_version: "1".into(),
            composition_mode: CompositionMode::SmartVertical,
            floating_control_mode: mode,
            sources,
            source_placements: Vec::new(),
            stitches,
            annotations: Vec::new(),
            export_settings: ExportSettings::default(),
            crop: None,
        }
    }

    fn floating_mask() -> MaskRegion {
        MaskRegion {
            x: 1,
            y: 1,
            width: 2,
            height: 2,
            mask_type: MaskType::FloatingControl,
        }
    }

    #[test]
    fn remove_repeated_removes_every_automatic_mask() {
        let stitch = stitch_with_masks(vec![
            floating_mask(),
            MaskRegion {
                mask_type: MaskType::Keep,
                ..floating_mask()
            },
            MaskRegion {
                mask_type: MaskType::Ignore,
                ..floating_mask()
            },
        ]);
        let document = policy_document(FloatingControlMode::RemoveRepeated, vec![stitch]);
        let policy = FloatingMaskPolicy::for_document(&document);
        let stitch = &document.stitches[0];

        assert!(policy.removes_mask(stitch.id, 0, &stitch.floating_masks[0]));
        assert!(!policy.removes_mask(stitch.id, 1, &stitch.floating_masks[1]));
        assert!(policy.removes_mask(stitch.id, 2, &stitch.floating_masks[2]));
    }

    #[test]
    fn keep_one_representative_keeps_only_the_first_automatic_mask() {
        let first = stitch_with_masks(vec![floating_mask(), floating_mask()]);
        let second = stitch_with_masks(vec![floating_mask()]);
        let document = policy_document(
            FloatingControlMode::KeepOneRepresentative,
            vec![first, second],
        );
        let policy = FloatingMaskPolicy::for_document(&document);
        let first = &document.stitches[0];
        let second = &document.stitches[1];

        assert!(!policy.removes_floating_control(first.id, 0));
        assert!(policy.removes_floating_control(first.id, 1));
        assert!(policy.removes_floating_control(second.id, 0));
    }

    #[test]
    fn keep_one_representative_uses_source_order_not_stitch_storage_order() {
        let first = stitch_with_masks(vec![floating_mask()]);
        let second = stitch_with_masks(vec![floating_mask()]);
        let mut document = policy_document(
            FloatingControlMode::KeepOneRepresentative,
            vec![first.clone(), second.clone()],
        );
        document.stitches.reverse();

        let policy = FloatingMaskPolicy::for_document(&document);

        assert!(!policy.removes_floating_control(first.id, 0));
        assert!(policy.removes_floating_control(second.id, 0));
    }

    #[test]
    fn keep_one_representative_skips_stitches_without_automatic_masks() {
        let kept_only = stitch_with_masks(vec![MaskRegion {
            mask_type: MaskType::Keep,
            ..floating_mask()
        }]);
        let detected = stitch_with_masks(vec![floating_mask()]);
        let document = policy_document(
            FloatingControlMode::KeepOneRepresentative,
            vec![kept_only, detected],
        );
        let policy = FloatingMaskPolicy::for_document(&document);
        let detected = &document.stitches[1];

        assert!(!policy.removes_floating_control(detected.id, 0));
    }

    #[test]
    fn preserve_everything_keeps_all_automatic_masks() {
        let stitch = stitch_with_masks(vec![floating_mask()]);
        let document = policy_document(FloatingControlMode::PreserveEverything, vec![stitch]);
        let policy = FloatingMaskPolicy::for_document(&document);
        let stitch = &document.stitches[0];

        assert!(!policy.removes_floating_control(stitch.id, 0));
    }

    #[test]
    fn manual_mode_removes_stored_automatic_masks() {
        let stitch = stitch_with_masks(vec![floating_mask()]);
        let document = policy_document(FloatingControlMode::Manual, vec![stitch]);
        let policy = FloatingMaskPolicy::for_document(&document);
        let stitch = &document.stitches[0];

        assert!(policy.removes_floating_control(stitch.id, 0));
    }

    #[test]
    fn classify_tiles_merges_adjacent_fixed_tiles_into_one_control_region() {
        let background = GrayImage::from_fn(128, 224, |x, y| {
            let mut v = x
                .wrapping_mul(747_796_405)
                .wrapping_add(y.wrapping_mul(2_891_336_453));
            v ^= v >> 16;
            v = v.wrapping_mul(2_246_822_519);
            image::Luma([(v ^ (v >> 13)) as u8])
        });
        let mut above = image::imageops::crop_imm(&background, 0, 0, 128, 176).to_image();
        let mut below = image::imageops::crop_imm(&background, 0, 40, 128, 176).to_image();
        // 64x32 floating bar spanning two adjacent 32x32 tiles at (32..96, 64..96).
        for y in 64..96 {
            for x in 32..96 {
                let value = if (x + y) & 1 == 0 { 245 } else { 15 };
                above.put_pixel(x, y, image::Luma([value]));
                below.put_pixel(x, y, image::Luma([value]));
            }
        }

        let masks = classify_tiles(&above, &below, 40, 0, 32);
        assert_eq!(masks.len(), 1, "adjacent fixed tiles must merge: {masks:?}");
        assert_eq!((masks[0].x, masks[0].y), (32, 64));
        assert_eq!((masks[0].width, masks[0].height), (64, 32));
    }

    #[test]
    fn edge_aware_expansion_stops_at_flat_background_instead_of_leaping_to_distant_text() {
        let mut image = GrayImage::from_pixel(128, 128, image::Luma([240]));
        // Draw distant high-contrast UI content 20px outside the mask across flat white.
        for y in 0..128 {
            for x in 0..24 {
                image.put_pixel(x, y, image::Luma([if (x + y) & 1 == 0 { 10 } else { 230 }]));
            }
        }
        let mask = MaskRegion {
            x: 48,
            y: 48,
            width: 32,
            height: 32,
            mask_type: MaskType::FloatingControl,
        };

        let expanded = expand_masks_edge_aware(&[mask], &image, 32);
        // Should keep only the 2px safety margin instead of jumping 24px across white space.
        assert_eq!((expanded[0].x, expanded[0].y), (46, 46));
        assert_eq!((expanded[0].width, expanded[0].height), (36, 36));
    }

    #[test]
    fn residual_aware_expansion_tracks_soft_shadow_without_eating_matching_texture() {
        let doc = GrayImage::from_fn(96, 160, |x, y| {
            image::Luma([((x * 29 + y * 53 + (x ^ y) * 11) % 220 + 20) as u8])
        });
        let mut above = image::imageops::crop_imm(&doc, 0, 0, 96, 120).to_image();
        let below = image::imageops::crop_imm(&doc, 0, 20, 96, 120).to_image();

        // Add a soft 5px shadow halo around (32..64, 40..72) in `above` only.
        for y in 35..77 {
            for x in 27..69 {
                let inside = (32..64).contains(&x) && (40..72).contains(&y);
                let px = above.get_pixel(x, y).0[0];
                let darkened = if inside { 240 } else { px.saturating_sub(24) };
                above.put_pixel(x, y, image::Luma([darkened]));
            }
        }

        let mask = MaskRegion {
            x: 32,
            y: 40,
            width: 32,
            height: 32,
            mask_type: MaskType::FloatingControl,
        };
        let expanded = expand_masks_residual_aware(&[mask], &above, &below, 20, 0, 24);
        assert_eq!((expanded[0].x, expanded[0].y), (27, 35));
        assert_eq!((expanded[0].width, expanded[0].height), (42, 42));
    }

    #[test]
    fn partial_multi_frame_reconstruction_covers_mask_split_across_two_candidates() {
        let mask = MaskRegion {
            x: 0,
            y: 0,
            width: 8,
            height: 8,
            mask_type: MaskType::FloatingControl,
        };
        let top_img = RgbaImage::from_pixel(8, 4, Rgba([10, 200, 30, 255]));
        let bot_img = RgbaImage::from_pixel(8, 4, Rgba([200, 30, 10, 255]));
        let candidates = [
            ReconstructionCandidate {
                document_x: 0,
                document_y: 0,
                width: 8,
                height: 4,
                excluded_regions: &[],
            },
            ReconstructionCandidate {
                document_x: 0,
                document_y: 4,
                width: 8,
                height: 4,
                excluded_regions: &[],
            },
        ];

        let regions = reconstruct_obscured_regions(
            (0, 0),
            &[mask],
            &candidates,
            |index, x, y, w, h| -> Result<RgbaImage, ()> {
                Ok(if index == 0 {
                    crop(&top_img, x, y, w, h)
                } else {
                    crop(&bot_img, x, y, w, h)
                })
            },
        )
        .expect("partial reconstruction");

        assert_eq!(regions.len(), 2);
        let mut canvas = RgbaImage::from_pixel(8, 8, Rgba([0, 0, 0, 255]));
        for region in &regions {
            blend_reconstructed_region_feathered(&mut canvas, (0, 0), region, 0);
        }
        assert_eq!(canvas.get_pixel(2, 1).0, [10, 200, 30, 255]);
        assert_eq!(canvas.get_pixel(2, 6).0, [200, 30, 10, 255]);
    }

    #[test]
    fn feathered_blend_smoothly_transitions_border_in_linear_light() {
        let mut canvas = RgbaImage::from_pixel(10, 10, Rgba([0, 0, 0, 255]));
        let region = ReconstructedRegion {
            document_x: 1,
            document_y: 1,
            pixels: RgbaImage::from_pixel(8, 8, Rgba([255, 255, 255, 255])),
        };
        blend_reconstructed_region_feathered(&mut canvas, (0, 0), &region, 2);

        // Outside stays black, interior is pure white, 1px border is smoothly blended.
        assert_eq!(canvas.get_pixel(0, 0).0, [0, 0, 0, 255]);
        assert_eq!(canvas.get_pixel(4, 4).0, [255, 255, 255, 255]);
        let border = canvas.get_pixel(1, 4).0[0];
        assert!(
            (100..220).contains(&border),
            "feathered border pixel should smoothly ramp in linear light, got {border}"
        );
    }
}
