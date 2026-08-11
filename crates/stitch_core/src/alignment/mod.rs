pub mod fine_match;
pub mod matching;
pub mod phase_correlation;
pub mod pyramid;

use image::{DynamicImage, GrayImage};
use tracing::debug;

use crate::types::*;

const MINIMUM_SHARED_WIDTH: u32 = 16;

/// Aligns `below` in the coordinate system of `above`.
///
/// `offset_x`/`offset_y` are the document-space coordinates of `below`'s
/// top-left corner relative to `above`'s top-left corner. Thus a normal
/// 40-pixel downward scroll has `offset_y = 40`, and two equal-height images
/// have `overlap_height = height - 40`. Corresponding pixels satisfy
/// `above(x, y) == below(x - offset_x, y - offset_y)`.
pub fn align_pair(
    above: &DynamicImage,
    below: &DynamicImage,
    options: &AlignmentOptions,
) -> Result<AlignmentResult, StitchError> {
    let above_width = above.width();
    let above_height = above.height();
    let below_width = below.width();
    let below_height = below.height();
    if above_width == 0 || above_height == 0 || below_width == 0 || below_height == 0 {
        return Err(StitchError::AlignmentFailed("zero-dimension image".into()));
    }
    if above_width > i32::MAX as u32
        || above_height > i32::MAX as u32
        || below_width > i32::MAX as u32
        || below_height > i32::MAX as u32
    {
        return Ok(rejected_alignment(
            AlignmentStatus::RejectedUnsupportedGeometry,
            0,
            0,
            0,
        ));
    }
    if !options.min_overlap_ratio.is_finite()
        || !(0.0..=1.0).contains(&options.min_overlap_ratio)
        || !options.confidence_threshold.is_finite()
        || !(0.0..=1.0).contains(&options.confidence_threshold)
    {
        return Err(StitchError::AlignmentFailed(
            "alignment ratios must be finite values between zero and one".into(),
        ));
    }

    let shortest_height = above_height.min(below_height);
    if shortest_height < MINIMUM_SHARED_WIDTH || above_width.min(below_width) < MINIMUM_SHARED_WIDTH
    {
        return Ok(rejected_alignment(
            AlignmentStatus::RejectedInsufficientOverlap,
            0,
            0,
            0,
        ));
    }
    let minimum_overlap = ((options.min_overlap_ratio * f64::from(shortest_height)).ceil() as u32)
        .max(MINIMUM_SHARED_WIDTH)
        .min(shortest_height);
    let minimum_overlap_area = u64::from(minimum_overlap) * u64::from(MINIMUM_SHARED_WIDTH);
    let maximum_horizontal_shift = options.max_horizontal_shift.max(0);

    // Alignment operates on copies with the fixed status/navigation bars
    // neutralized. The rendered pixels remain untouched; this only prevents
    // viewport chrome from becoming a false correspondence.
    let above_gray = preprocess_alignment_gray(above);
    let below_gray = preprocess_alignment_gray(below);
    let above_gradient = gradient_domain(&above_gray);
    let below_gradient = gradient_domain(&below_gray);
    let pyramid_levels = effective_pyramid_levels(
        above_width.min(below_width),
        above_height.min(below_height),
        options.pyramid_levels,
    );
    let pyramid_above = pyramid::build_pyramid(&above_gradient, pyramid_levels);
    let pyramid_below = pyramid::build_pyramid(&below_gradient, pyramid_levels);
    let coarse = matching::coarse_vertical_match_with_support(
        &pyramid_above,
        &pyramid_below,
        maximum_horizontal_shift,
        above_height,
        below_height,
        Some((minimum_overlap, MINIMUM_SHARED_WIDTH, minimum_overlap_area)),
    )?;

    // A strong, unique phase peak beyond the supported horizontal range is
    // evidence of unsupported geometry. Never clamp that evidence into a
    // plausible-looking vertical result.
    if coarse.raw_phase_x.unsigned_abs() > maximum_horizontal_shift as u32
        && coarse.phase_peak > 0.02
        && coarse.phase_peak_ratio < 0.85
    {
        let overlap = fine_match::overlap_geometry(
            &above_gray,
            &below_gray,
            coarse.offset_y,
            coarse.raw_phase_x,
        )
        .map_or(0, |geometry| geometry.height);
        return Ok(rejected_alignment(
            AlignmentStatus::RejectedUnsupportedGeometry,
            coarse.offset_y,
            coarse.raw_phase_x,
            overlap,
        ));
    }

    // Reject unsupported offsets before NCC sees them. A tiny overlap can
    // produce a perfect correlation by chance and must not win the ranking.
    let legal_candidates: Vec<(i32, i32)> = coarse
        .candidates
        .iter()
        .copied()
        .filter(|&(candidate_y, candidate_x)| {
            fine_match::legal_overlap_geometry(
                &above_gray,
                &below_gray,
                candidate_y,
                candidate_x,
                minimum_overlap,
                MINIMUM_SHARED_WIDTH,
                minimum_overlap_area,
            )
            .is_some()
        })
        .collect();

    let mut best_refinement = None;
    let mut best_refinement_rank = f64::NEG_INFINITY;
    let mut second_candidate_score: f64 = 0.0;
    for &(candidate_y, candidate_x) in &legal_candidates {
        let Some(candidate) = fine_match::ncc_refine_detailed_with_support(
            &above_gray,
            &below_gray,
            fine_match::NccSearchOptions {
                initial_y: candidate_y,
                initial_x: candidate_x,
                search_radius: 8,
                sub_step: 2,
                horizontal_bounds: Some((-maximum_horizontal_shift, maximum_horizontal_shift)),
            },
            (minimum_overlap, MINIMUM_SHARED_WIDTH, minimum_overlap_area),
        ) else {
            continue;
        };
        let candidate_rank =
            fine_match::support_aware_refinement_score(&above_gray, &below_gray, &candidate)
                .unwrap_or(f64::NEG_INFINITY);
        if best_refinement.is_none() || candidate_rank > best_refinement_rank {
            if let Some(best) = best_refinement.replace(candidate) {
                second_candidate_score = second_candidate_score.max(best.best_score);
            }
            best_refinement_rank = candidate_rank;
        } else {
            second_candidate_score = second_candidate_score.max(candidate.best_score);
        }
    }
    let Some(best_refinement) = best_refinement else {
        let overlap_height = fine_match::overlap_geometry(
            &above_gray,
            &below_gray,
            coarse.offset_y,
            coarse.offset_x,
        )
        .map_or(0, |geometry| geometry.height);
        return Ok(rejected_alignment(
            AlignmentStatus::RejectedInsufficientOverlap,
            coarse.offset_y,
            coarse.offset_x,
            overlap_height,
        ));
    };
    let refinement = fine_match::NccRefinement {
        offset_y: best_refinement.offset_y,
        offset_x: best_refinement.offset_x,
        best_score: best_refinement.best_score,
        second_best_score: best_refinement
            .second_best_score
            .max(second_candidate_score),
        margin: (best_refinement.best_score
            - best_refinement
                .second_best_score
                .max(second_candidate_score))
        .max(0.0),
    };
    let offset_y = refinement.offset_y;
    let offset_x = refinement.offset_x;
    let Some(overlap) = fine_match::legal_overlap_geometry(
        &above_gray,
        &below_gray,
        offset_y,
        offset_x,
        minimum_overlap,
        MINIMUM_SHARED_WIDTH,
        minimum_overlap_area,
    ) else {
        let overlap_height =
            fine_match::overlap_geometry(&above_gray, &below_gray, offset_y, offset_x)
                .map_or(0, |geometry| geometry.height);
        return Ok(rejected_alignment(
            AlignmentStatus::RejectedInsufficientOverlap,
            offset_y,
            offset_x,
            overlap_height,
        ));
    };
    let gradient_score =
        fine_match::gradient_similarity(&above_gray, &below_gray, offset_y, offset_x);
    let gradient_strip_score =
        fine_match::gradient_overlap_strip_similarity(&above_gray, &below_gray, offset_y, offset_x);
    let global_confidence = (0.7 * refinement.best_score.max(0.0)
        + 0.15 * gradient_score.max(0.0)
        + 0.15 * gradient_strip_score.max(0.0))
    .clamp(0.0, 1.0);

    let mut content_coverage =
        estimate_content_coverage(&above_gray, &below_gray, offset_y, offset_x);
    let mut fixed_overlay_coverage = 0.0;
    let mut motion_consensus = 1.0;
    let mut confidence = global_confidence;
    let mut reliable_motion_tiles = 0usize;

    if options.enable_floating_detection && global_confidence >= 0.15 {
        let tile_size = choose_tile_size(above_width, above_height);
        let motion = compute_local_motion(&above_gray, &below_gray, offset_y, offset_x, tile_size);
        let summary = crate::floating::summarize_motion(&motion, offset_y, offset_x);
        reliable_motion_tiles = summary.reliable_tiles;
        fixed_overlay_coverage = summary.fixed_overlay_coverage;
        if summary.total_tiles > 0 {
            content_coverage = summary.content_coverage;
        }
        if summary.reliable_tiles > 0 {
            motion_consensus = summary.content_consensus;
        }
        if summary.content_tiles > 0 {
            confidence = (0.65 * global_confidence + 0.35 * summary.mean_content_score)
                * (0.75 + 0.25 * motion_consensus);
            confidence = confidence.clamp(0.0, 1.0);
        }
    }

    let local_peak_ratio = if refinement.best_score > 1e-9 {
        (refinement.second_best_score / refinement.best_score).clamp(0.0, 1.0)
    } else {
        1.0
    };
    let locally_ambiguous =
        refinement.best_score > 0.7 && refinement.margin < 0.01 && local_peak_ratio > 0.98;
    let ambiguity = if locally_ambiguous {
        coarse.phase_peak_ratio.max(local_peak_ratio)
    } else {
        coarse.phase_peak_ratio
    }
    .clamp(0.0, 1.0);

    let status = if confidence < 0.2 {
        AlignmentStatus::RejectedUnrelated
    } else if (locally_ambiguous && ambiguity > 0.9)
        || (reliable_motion_tiles >= 4 && motion_consensus < 0.45)
    {
        AlignmentStatus::RejectedAmbiguous
    } else if confidence < options.confidence_threshold
        || (reliable_motion_tiles >= 4 && motion_consensus < 0.65)
        || fixed_overlay_coverage > 0.45
    {
        AlignmentStatus::ReviewRecommended
    } else {
        AlignmentStatus::Accepted
    };

    debug!(
        "Alignment ({offset_y}, {offset_x}), confidence={confidence:.4}, ambiguity={ambiguity:.4}, content={content_coverage:.3}, fixed={fixed_overlay_coverage:.3}"
    );
    Ok(AlignmentResult {
        offset_y,
        offset_x,
        confidence,
        ambiguity,
        overlap_height: overlap.height,
        content_coverage,
        fixed_overlay_coverage,
        status,
    })
}

fn rejected_alignment(
    status: AlignmentStatus,
    offset_y: i32,
    offset_x: i32,
    overlap_height: u32,
) -> AlignmentResult {
    AlignmentResult {
        offset_y,
        offset_x,
        confidence: 0.0,
        ambiguity: 1.0,
        overlap_height,
        content_coverage: 0.0,
        fixed_overlay_coverage: 0.0,
        status,
    }
}

fn choose_tile_size(width: u32, height: u32) -> u32 {
    if width.min(height) < 96 {
        16
    } else if width.min(height) < 512 {
        32
    } else {
        64
    }
}

const STATUS_BAR_FRACTION: f64 = 0.04;
const NAVIGATION_BAR_FRACTION: f64 = 0.06;

/// Neutralize viewport chrome in a matching copy while retaining image
/// dimensions and all pixels used by rendering/export.
/// Converts to Rec.709 (sRGB) luminance: R*0.2126 + G*0.7152 + B*0.0722.
fn preprocess_alignment_gray(image: &DynamicImage) -> GrayImage {
    let width = image.width();
    let height = image.height();
    if width == 0 || height == 0 {
        return GrayImage::new(width, height);
    }
    let rgba = image.to_rgba8();
    let mut gray = GrayImage::new(width, height);
    for y in 0..height {
        for x in 0..width {
            let p = rgba.get_pixel(x, y);
            let luma =
                (f64::from(p[0]) * 0.2126 + f64::from(p[1]) * 0.7152 + f64::from(p[2]) * 0.0722)
                    .round() as u8;
            gray.put_pixel(x, y, image::Luma([luma]));
        }
    }

    let top = ((f64::from(height) * STATUS_BAR_FRACTION).round() as u32)
        .max(1)
        .min(height / 4);
    let bottom = ((f64::from(height) * NAVIGATION_BAR_FRACTION).round() as u32)
        .max(1)
        .min(height / 4);
    let mask_end = height.saturating_sub(bottom);
    if top >= mask_end {
        return gray;
    }

    let mut sum = 0u64;
    let mut count = 0u64;
    for y in top..mask_end {
        for x in 0..width {
            sum += u64::from(gray.get_pixel(x, y)[0]);
            count += 1;
        }
    }
    let fill = (sum / count.max(1)) as u8;
    for y in 0..top {
        for x in 0..width {
            gray.put_pixel(x, y, image::Luma([fill]));
        }
    }
    for y in mask_end..height {
        for x in 0..width {
            gray.put_pixel(x, y, image::Luma([fill]));
        }
    }
    gray
}

/// Build a compact Sobel-like magnitude image for coarse phase correlation.
/// Flat status/navigation bars therefore contribute no high-energy peak.
fn gradient_domain(image: &GrayImage) -> GrayImage {
    let mut output = GrayImage::new(image.width(), image.height());
    if image.width() == 0 || image.height() == 0 {
        return output;
    }
    for y in 0..image.height() {
        for x in 0..image.width() {
            let left = i16::from(image.get_pixel(x.saturating_sub(1), y)[0]);
            let right = i16::from(image.get_pixel((x + 1).min(image.width() - 1), y)[0]);
            let above = i16::from(image.get_pixel(x, y.saturating_sub(1))[0]);
            let below = i16::from(image.get_pixel(x, (y + 1).min(image.height() - 1))[0]);
            let magnitude = (right - left).abs().saturating_add((below - above).abs());
            output.put_pixel(x, y, image::Luma([magnitude.min(255) as u8]));
        }
    }
    output
}

fn effective_pyramid_levels(width: u32, height: u32, requested: u32) -> u32 {
    let mut required = 1;
    let mut level_width = width;
    let mut level_height = height;
    while level_width.max(level_height) > 768 {
        let next_width = level_width / 2;
        let next_height = level_height / 2;
        if next_width < 16 || next_height < 16 {
            break;
        }
        level_width = next_width;
        level_height = next_height;
        required += 1;
    }
    requested.max(required).clamp(1, 32)
}

fn estimate_content_coverage(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
) -> f64 {
    let Some(overlap) = fine_match::overlap_geometry(above, below, offset_y, offset_x) else {
        return 0.0;
    };
    let area = u64::from(overlap.width) * u64::from(overlap.height);
    let stride = if area > 16_384 {
        ((area as f64 / 16_384.0).sqrt().ceil() as u32).max(1)
    } else {
        1
    } as usize;
    let mut detailed = 0u64;
    let mut total = 0u64;
    for row in (1..overlap.height.saturating_sub(1)).step_by(stride) {
        for column in (1..overlap.width.saturating_sub(1)).step_by(stride) {
            let x = overlap.above_x + column;
            let y = overlap.above_y + row;
            let horizontal = i16::from(above.get_pixel(x + 1, y).0[0])
                - i16::from(above.get_pixel(x - 1, y).0[0]);
            let vertical = i16::from(above.get_pixel(x, y + 1).0[0])
                - i16::from(above.get_pixel(x, y - 1).0[0]);
            if horizontal.abs() + vertical.abs() >= 8 {
                detailed += 1;
            }
            total += 1;
        }
    }
    if total == 0 {
        0.0
    } else {
        detailed as f64 / total as f64
    }
}

/// A tile's `(dy, dx, score)` is the selected image-level displacement for
/// that tile, not a residual and not a tile-grid coordinate.
#[derive(Debug, Clone)]
pub struct MotionField {
    pub tile_size: u32,
    pub displacements: Vec<Vec<(f32, f32, f32)>>,
}

pub fn compute_local_motion(
    above: &GrayImage,
    below: &GrayImage,
    global_y: i32,
    global_x: i32,
    tile_size: u32,
) -> MotionField {
    if tile_size == 0 || above.width() == 0 || above.height() == 0 {
        return MotionField {
            tile_size,
            displacements: Vec::new(),
        };
    }

    let grid_width = above.width().div_ceil(tile_size);
    let grid_height = above.height().div_ceil(tile_size);
    let mut field = MotionField {
        tile_size,
        displacements: vec![vec![(0.0, 0.0, 0.0); grid_width as usize]; grid_height as usize],
    };
    let global_overlap = fine_match::overlap_geometry(above, below, global_y, global_x);

    for grid_y in 0..grid_height {
        for grid_x in 0..grid_width {
            let tile_x = grid_x * tile_size;
            let tile_y = grid_y * tile_size;
            let tile_width = tile_size.min(above.width() - tile_x);
            let tile_height = tile_size.min(above.height() - tile_y);
            if tile_width < 8 || tile_height < 8 {
                continue;
            }
            let Some(overlap) = global_overlap else {
                continue;
            };
            let intersection_width = tile_x
                .saturating_add(tile_width)
                .min(overlap.above_x.saturating_add(overlap.width))
                .saturating_sub(tile_x.max(overlap.above_x));
            let intersection_height = tile_y
                .saturating_add(tile_height)
                .min(overlap.above_y.saturating_add(overlap.height))
                .saturating_sub(tile_y.max(overlap.above_y));
            let intersection_area = u64::from(intersection_width) * u64::from(intersection_height);
            let tile_area = u64::from(tile_width) * u64::from(tile_height);
            // A fixed-position comparison is not evidence of an overlay when
            // the tile has no corresponding document content in the global
            // overlap. Exclude such edge tiles from both classifications.
            if intersection_area * 2 < tile_area {
                continue;
            }
            let tile = fine_match::TileRect {
                x: tile_x,
                y: tile_y,
                width: tile_width,
                height: tile_height,
            };

            let mut content_match = (global_y, global_x, f64::NEG_INFINITY);
            for residual_y in -1..=1 {
                for residual_x in -1..=1 {
                    let candidate_y = global_y.saturating_add(residual_y);
                    let candidate_x = global_x.saturating_add(residual_x);
                    let score = fine_match::ncc_tile_at_offset(
                        above,
                        below,
                        tile,
                        candidate_y,
                        candidate_x,
                    );
                    if score > content_match.2 {
                        content_match = (candidate_y, candidate_x, score);
                    }
                }
            }

            let fixed_score = fine_match::ncc_tile_at_offset(above, below, tile, 0, 0);
            let displacement_magnitude = global_y.abs().max(global_x.abs());
            let selected = if displacement_magnitude >= 4
                && fixed_score > content_match.2 + 0.08
                && fixed_score > 0.5
            {
                (0.0, 0.0, fixed_score as f32)
            } else {
                (
                    content_match.0 as f32,
                    content_match.1 as f32,
                    content_match.2.max(0.0) as f32,
                )
            };
            field.displacements[grid_y as usize][grid_x as usize] = selected;
        }
    }

    field
}

#[cfg(test)]
mod tests {
    use super::*;

    fn document(width: u32, height: u32, seed: u32) -> GrayImage {
        GrayImage::from_fn(width, height, |x, y| {
            let mut value = x
                .wrapping_mul(747_796_405)
                .wrapping_add(y.wrapping_mul(2_891_336_453))
                .wrapping_add(seed);
            value ^= value >> 16;
            value = value.wrapping_mul(2_246_822_519);
            image::Luma([(value ^ (value >> 13)) as u8])
        })
    }

    fn crop(image: &GrayImage, x: u32, y: u32, width: u32, height: u32) -> DynamicImage {
        DynamicImage::ImageLuma8(image::imageops::crop_imm(image, x, y, width, height).to_image())
    }

    fn test_options() -> AlignmentOptions {
        AlignmentOptions {
            max_horizontal_shift: 8,
            min_overlap_ratio: 0.1,
            confidence_threshold: 0.7,
            pyramid_levels: 3,
            enable_floating_detection: true,
        }
    }

    #[test]
    fn align_pair_reports_positive_scroll_and_true_overlap() {
        let source = document(96, 208, 1);
        let above = crop(&source, 0, 0, 96, 160);
        let below = crop(&source, 0, 40, 96, 160);

        let result = align_pair(&above, &below, &test_options()).expect("alignment");

        assert!((result.offset_y - 40).abs() <= 1, "result={result:?}");
        assert_eq!(result.overlap_height, 120);
        assert_eq!(result.offset_x, 0);
        assert_eq!(result.status, AlignmentStatus::Accepted);
    }

    #[test]
    fn align_pair_masks_status_and_navigation_bars_before_matching() {
        let source = document(96, 220, 11);
        let mut above = image::imageops::crop_imm(&source, 0, 0, 96, 160).to_image();
        let mut below = image::imageops::crop_imm(&source, 0, 40, 96, 160).to_image();
        for y in 0..6 {
            for x in 0..96 {
                above.put_pixel(x, y, image::Luma([250]));
                below.put_pixel(x, y, image::Luma([15]));
            }
        }
        for y in 151..160 {
            for x in 0..96 {
                above.put_pixel(x, y, image::Luma([20]));
                below.put_pixel(x, y, image::Luma([245]));
            }
        }

        let result = align_pair(
            &DynamicImage::ImageLuma8(above),
            &DynamicImage::ImageLuma8(below),
            &test_options(),
        )
        .expect("alignment");

        assert!((result.offset_y - 40).abs() <= 2, "result={result:?}");
        assert_eq!(result.status, AlignmentStatus::Accepted);
    }

    #[test]
    fn align_pair_reports_negative_scroll_when_order_is_reversed() {
        let source = document(96, 208, 2);
        let above = crop(&source, 0, 0, 96, 160);
        let below = crop(&source, 0, 40, 96, 160);

        let result = align_pair(&below, &above, &test_options()).expect("alignment");

        assert!((result.offset_y + 40).abs() <= 1, "result={result:?}");
        assert_eq!(result.overlap_height, 120);
        assert_eq!(result.offset_x, 0);
        assert_eq!(result.status, AlignmentStatus::Accepted);
    }

    #[test]
    fn align_pair_rejects_horizontal_shift_beyond_tolerance() {
        let source = document(128, 208, 3);
        let above = crop(&source, 0, 0, 96, 160);
        let below = crop(&source, 16, 40, 96, 160);

        let result = align_pair(&above, &below, &test_options()).expect("alignment");

        assert_eq!(result.status, AlignmentStatus::RejectedUnsupportedGeometry);
    }

    #[test]
    fn align_pair_rejects_unrelated_images() {
        let above = DynamicImage::ImageLuma8(document(96, 160, 4));
        let below = DynamicImage::ImageLuma8(document(96, 160, 5));

        let result = align_pair(&above, &below, &test_options()).expect("alignment");

        assert_ne!(result.status, AlignmentStatus::Accepted);
    }

    #[test]
    fn align_pair_rejects_constant_images() {
        let above = DynamicImage::ImageLuma8(GrayImage::from_pixel(96, 160, image::Luma([128])));
        let below = above.clone();

        let result = align_pair(&above, &below, &test_options()).expect("alignment");

        assert_eq!(result.status, AlignmentStatus::RejectedUnrelated);
    }

    #[test]
    fn align_pair_does_not_accept_repeated_content_without_unique_evidence() {
        let repeated = GrayImage::from_fn(96, 200, |x, y| {
            image::Luma([(((y % 8) * 31 + (x % 4) * 17) % 256) as u8])
        });
        let above = crop(&repeated, 0, 0, 96, 160);
        let below = crop(&repeated, 0, 24, 96, 160);

        let result = align_pair(&above, &below, &test_options()).expect("alignment");

        assert_ne!(
            result.status,
            AlignmentStatus::Accepted,
            "result={result:?}"
        );
    }

    #[test]
    fn fixed_overlay_is_excluded_without_losing_scroll_alignment() {
        let source = document(128, 224, 6);
        let mut above = image::imageops::crop_imm(&source, 0, 0, 128, 176).to_image();
        let mut below = image::imageops::crop_imm(&source, 0, 40, 128, 176).to_image();
        for y in 72..112 {
            for x in 72..112 {
                let value = if (x + y) % 2 == 0 { 245 } else { 12 };
                above.put_pixel(x, y, image::Luma([value]));
                below.put_pixel(x, y, image::Luma([value]));
            }
        }

        let result = align_pair(
            &DynamicImage::ImageLuma8(above),
            &DynamicImage::ImageLuma8(below),
            &test_options(),
        )
        .expect("alignment");

        assert!((result.offset_y - 40).abs() <= 2, "result={result:?}");
        assert_eq!(result.status, AlignmentStatus::Accepted);
        assert!(result.fixed_overlay_coverage > 0.0, "result={result:?}");
    }
}
