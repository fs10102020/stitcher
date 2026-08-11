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

/// Reconstructs floating-control masks from the clearest aligned frame that
/// fully covers the same document region without an ignore/floating mask.
///
/// Candidate pixels are requested one region at a time through
/// `load_region`, so callers can keep full-resolution decoding bounded instead
/// of retaining whole frames. `Keep` masks always win: removable masks are
/// subtracted from them at the rectangle level before reconstruction.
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
    }

    Ok(regions
        .into_iter()
        .filter_map(|region| {
            region.pixels.map(|pixels| ReconstructedRegion {
                document_x: region.document_x,
                document_y: region.document_y,
                pixels,
            })
        })
        .collect())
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

    if !expected_is_motion {
        return regions;
    }
    for (grid_y, row) in field.displacements.iter().enumerate() {
        for (grid_x, &(displacement_y, displacement_x, score)) in row.iter().enumerate() {
            if score >= 0.5 && displacement_y.abs() <= 2.0 && displacement_x.abs() <= 2.0 {
                let x = grid_x as u32 * tile_size;
                let y = grid_y as u32 * tile_size;
                regions.push(MaskRegion {
                    x,
                    y,
                    width: tile_size.min(above.width().saturating_sub(x)),
                    height: tile_size.min(above.height().saturating_sub(y)),
                    mask_type: MaskType::FloatingControl,
                });
            }
        }
    }

    debug!("Detected {} floating control tiles", regions.len());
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

            let original_left = mask.x.min(image.width());
            let original_top = mask.y.min(image.height());
            let original_right = mask.x.saturating_add(mask.width).min(image.width());
            let original_bottom = mask.y.saturating_add(mask.height).min(image.height());
            let expanded_left = original_left.saturating_sub(left);
            let expanded_top = original_top.saturating_sub(top);
            let expanded_right = original_right.saturating_add(right).min(image.width());
            let expanded_bottom = original_bottom.saturating_add(bottom).min(image.height());

            MaskRegion {
                x: expanded_left,
                y: expanded_top,
                width: expanded_right.saturating_sub(expanded_left),
                height: expanded_bottom.saturating_sub(expanded_top),
                mask_type: mask.mask_type,
            }
        })
        .collect()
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
    for distance in 2..=limit {
        let contrast = ring_contrast(image, mask, edge, distance);
        if contrast >= 3.0 {
            extent = distance;
        }
    }
    extent.min(limit)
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
}
