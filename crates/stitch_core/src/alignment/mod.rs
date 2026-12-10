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

    // Convert to pure Rec.709 luminance without painting over pixels, then
    // detect static or uniform top/bottom chrome rows adaptively so small
    // real-content overlaps (10%) keep 100% of their signal while viewport bars
    // are excluded from gradient peaks and NCC scoring without step-edge seams.
    let above_gray = to_rec709_gray(above);
    let below_gray = to_rec709_gray(below);
    let chrome_mask = detect_chrome_band_rows(&above_gray, &below_gray);
    let above_gradient = gradient_domain_masked(&above_gray, chrome_mask);
    let below_gradient = gradient_domain_masked(&below_gray, chrome_mask);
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

    let mut refined_candidates: Vec<(fine_match::NccRefinement, f64)> =
        Vec::with_capacity(legal_candidates.len());
    let refine_candidates =
        |candidates: &[(i32, i32)], out: &mut Vec<(fine_match::NccRefinement, f64)>| {
            for &(candidate_y, candidate_x) in candidates {
                let Some(candidate) = fine_match::ncc_refine_detailed_with_support_masked(
                    &above_gray,
                    &below_gray,
                    fine_match::NccSearchOptions {
                        initial_y: candidate_y,
                        initial_x: candidate_x,
                        search_radius: 8,
                        sub_step: 2,
                        horizontal_bounds: Some((
                            -maximum_horizontal_shift,
                            maximum_horizontal_shift,
                        )),
                    },
                    (minimum_overlap, MINIMUM_SHARED_WIDTH, minimum_overlap_area),
                    chrome_mask,
                ) else {
                    continue;
                };
                let candidate_rank = fine_match::support_aware_refinement_score(
                    &above_gray,
                    &below_gray,
                    &candidate,
                )
                .unwrap_or(f64::NEG_INFINITY);
                out.push((candidate, candidate_rank));
            }
        };
    refine_candidates(&legal_candidates, &mut refined_candidates);

    let mut effective_phase_peak_ratio = coarse.phase_peak_ratio;
    let mut current_best_score = refined_candidates
        .iter()
        .map(|(candidate, _)| candidate.best_score)
        .fold(0.0_f64, f64::max);

    // When a small 10-15% overlap is shrunk to only a handful of rows at the
    // coarsest pyramid level, fall back to finer pyramid levels (while bounded
    // to <= 512x512 pixels) before giving up.
    if current_best_score < 0.45 && pyramid_above.len().min(pyramid_below.len()) > 1 {
        let max_level = pyramid_above.len().min(pyramid_below.len());
        for sub_levels in (1..max_level).rev() {
            let level_img = &pyramid_above[sub_levels - 1];
            if u64::from(level_img.width()) * u64::from(level_img.height()) > 512 * 512 {
                break;
            }
            let Ok(finer_coarse) = matching::coarse_vertical_match_with_support(
                &pyramid_above[..sub_levels],
                &pyramid_below[..sub_levels],
                maximum_horizontal_shift,
                above_height,
                below_height,
                Some((minimum_overlap, MINIMUM_SHARED_WIDTH, minimum_overlap_area)),
            ) else {
                continue;
            };
            let finer_legal: Vec<(i32, i32)> = finer_coarse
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
            let before = refined_candidates.len();
            refine_candidates(&finer_legal, &mut refined_candidates);
            let finer_best = refined_candidates[before..]
                .iter()
                .map(|(candidate, _)| candidate.best_score)
                .fold(0.0_f64, f64::max);
            if finer_best > current_best_score + 0.05 {
                current_best_score = finer_best;
                effective_phase_peak_ratio = finer_coarse.phase_peak_ratio;
                if current_best_score >= 0.45 {
                    break;
                }
            }
        }
    }

    let Some((mut best_refinement, _)) = refined_candidates
        .iter()
        .copied()
        .max_by(|left, right| left.1.total_cmp(&right.1))
    else {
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

    // If a dominant fixed overlay initially pulled the pass-1 winner near
    // (0, 0) (within the 2px fixed-tile radius), inspect distinct non-zero
    // scroll candidates: if local motion cleanly separates fixed overlay tiles
    // from high-correlation scrolling content, switch to the strongest masked
    // scrolling offset.
    if options.enable_floating_detection
        && best_refinement.offset_y.abs() <= 2
        && best_refinement.offset_x.abs() <= 2
        && best_refinement.best_score < 0.85
    {
        let tile_size = choose_tile_size(above_width, above_height);
        let mut best_escaped: Option<(fine_match::NccRefinement, f64)> = None;
        for &(scroll_candidate, _) in &refined_candidates {
            if scroll_candidate.offset_y.abs() < 4 || scroll_candidate.best_score < 0.15 {
                continue;
            }
            let motion = compute_local_motion(
                &above_gray,
                &below_gray,
                scroll_candidate.offset_y,
                scroll_candidate.offset_x,
                tile_size,
            );
            let summary = crate::floating::summarize_motion(
                &motion,
                scroll_candidate.offset_y,
                scroll_candidate.offset_x,
            );
            if summary.content_tiles == 0 || summary.fixed_tiles == 0 {
                continue;
            }
            let (grid_width, excluded) = build_fixed_tile_exclusion_grid(
                &motion,
                scroll_candidate.offset_y,
                scroll_candidate.offset_x,
            );
            let grid = fine_match::ExcludedTileGrid {
                tile_size: motion.tile_size,
                grid_width,
                excluded: &excluded,
            };
            let masked_ncc = fine_match::ncc_at_offset_masked(
                &above_gray,
                &below_gray,
                scroll_candidate.offset_y,
                scroll_candidate.offset_x,
                chrome_mask,
                Some(&grid),
            );
            if masked_ncc >= 0.75
                && masked_ncc > best_refinement.best_score + 0.15
                && best_escaped.is_none_or(|(_, score)| masked_ncc > score)
            {
                best_escaped = Some((scroll_candidate, masked_ncc));
            }
        }
        if let Some((escaped, _)) = best_escaped {
            best_refinement = escaped;
        }
    }

    // Deduplicate refined coarse candidates that converged to the same peak
    // (within 2 pixels) so identical peaks never self-collide into false
    // `RejectedAmbiguous` verdicts.
    let second_candidate_score = refined_candidates
        .iter()
        .filter(|(candidate, _)| {
            (candidate.offset_y - best_refinement.offset_y).abs() > 2
                || (candidate.offset_x - best_refinement.offset_x).abs() > 2
        })
        .map(|(candidate, _)| candidate.best_score)
        .fold(0.0_f64, f64::max);

    // Measure competing non-zero scroll ambiguity separately from (0, 0)
    // fixed overlays so periodic/repeated rows calibrate confidence cleanly.
    let mut competing_scroll_score = refined_candidates
        .iter()
        .filter(|(candidate, _)| {
            candidate.offset_y.abs() >= 4
                && ((candidate.offset_y - best_refinement.offset_y).abs() > 2
                    || (candidate.offset_x - best_refinement.offset_x).abs() > 2)
        })
        .map(|(candidate, _)| candidate.best_score)
        .fold(0.0_f64, f64::max);
    if best_refinement.offset_y.abs() >= 12 {
        competing_scroll_score = competing_scroll_score.max(best_refinement.second_best_score);
    }
    let competing_scroll_ratio = if best_refinement.best_score > 1e-9 {
        (competing_scroll_score / best_refinement.best_score).clamp(0.0, 1.0)
    } else {
        0.0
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
    let gradient_score = fine_match::gradient_similarity_masked(
        &above_gray,
        &below_gray,
        offset_y,
        offset_x,
        chrome_mask,
        None,
    );
    let gradient_strip_score = fine_match::gradient_overlap_strip_similarity_masked(
        &above_gray,
        &below_gray,
        offset_y,
        offset_x,
        chrome_mask,
    );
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
        let effective_global_confidence = if summary.fixed_tiles > 0 && summary.content_tiles > 0 {
            // Second-pass masked global NCC & gradient score excluding fixed
            // overlay tiles so floating widgets do not depress true confidence.
            let (grid_width, excluded) =
                build_fixed_tile_exclusion_grid(&motion, offset_y, offset_x);
            let grid = fine_match::ExcludedTileGrid {
                tile_size: motion.tile_size,
                grid_width,
                excluded: &excluded,
            };
            let masked_ncc = fine_match::ncc_at_offset_masked(
                &above_gray,
                &below_gray,
                offset_y,
                offset_x,
                chrome_mask,
                Some(&grid),
            );
            let masked_grad = fine_match::gradient_similarity_masked(
                &above_gray,
                &below_gray,
                offset_y,
                offset_x,
                chrome_mask,
                Some(&grid),
            );
            let combined = (0.7 * refinement.best_score.max(masked_ncc).max(0.0)
                + 0.15 * gradient_score.max(masked_grad).max(0.0)
                + 0.15 * gradient_strip_score.max(0.0))
            .clamp(0.0, 1.0);
            global_confidence.max(combined)
        } else {
            global_confidence
        };
        if summary.content_tiles > 0 {
            confidence = (0.65 * effective_global_confidence + 0.35 * summary.mean_content_score)
                * (0.75 + 0.25 * motion_consensus);
            confidence = confidence.clamp(0.0, 1.0);
        }
    }

    // Attenuate confidence when a distinct non-zero scroll offset achieves a
    // substantial fraction of the winning correlation (periodic/repeated UI) so
    // repeated rows recommend human review instead of overconfident acceptance.
    if competing_scroll_ratio > 0.45 {
        let repeat_penalty = 1.0 - 0.35 * ((competing_scroll_ratio - 0.45) / 0.55).clamp(0.0, 1.0);
        confidence = (confidence * repeat_penalty).clamp(0.0, 1.0);
    }

    let local_peak_ratio = if refinement.best_score > 1e-9 {
        (refinement.second_best_score / refinement.best_score).clamp(0.0, 1.0)
    } else {
        1.0
    };
    let locally_ambiguous =
        refinement.best_score > 0.7 && refinement.margin < 0.01 && local_peak_ratio > 0.98;
    let ambiguity = if locally_ambiguous {
        effective_phase_peak_ratio.max(local_peak_ratio)
    } else {
        effective_phase_peak_ratio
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

/// Converts an image to Rec.709 (sRGB) luminance without altering any rows:
/// `R*0.2126 + G*0.7152 + B*0.0722`.
fn to_rec709_gray(image: &DynamicImage) -> GrayImage {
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
    gray
}

/// Adaptively detects uniform or frame-static status/navigation chrome rows at
/// the outer 4% top and 6% bottom edges. Textured scrolling content near the
/// border is left unmasked so minimal (10%) overlaps keep full signal.
fn detect_chrome_band_rows(above: &GrayImage, below: &GrayImage) -> fine_match::RowMask {
    let min_height = above.height().min(below.height());
    let min_width = above.width().min(below.width());
    if min_height < 32 || min_width < 8 {
        return fine_match::RowMask::default();
    }
    let max_top =
        ((f64::from(min_height) * STATUS_BAR_FRACTION).round() as u32).min(min_height / 8);
    let max_bottom =
        ((f64::from(min_height) * NAVIGATION_BAR_FRACTION).round() as u32).min(min_height / 8);

    let mut top = 0u32;
    for y in 0..max_top {
        if row_is_chrome(above, y, below, y, min_width) {
            top = y + 1;
        } else {
            break;
        }
    }

    let mut bottom = 0u32;
    for offset in 0..max_bottom {
        let above_y = above.height() - 1 - offset;
        let below_y = below.height() - 1 - offset;
        if row_is_chrome(above, above_y, below, below_y, min_width) {
            bottom = offset + 1;
        } else {
            break;
        }
    }

    fine_match::RowMask { top, bottom }
}

fn row_is_chrome(
    above: &GrayImage,
    above_y: u32,
    below: &GrayImage,
    below_y: u32,
    width: u32,
) -> bool {
    if width < 2 {
        return false;
    }
    let mut grad_above = 0u64;
    let mut grad_below = 0u64;
    let mut diff_sum = 0u64;
    let mut prev_a = above.get_pixel(0, above_y)[0];
    let mut prev_b = below.get_pixel(0, below_y)[0];
    diff_sum += u64::from(prev_a.abs_diff(prev_b));
    for x in 1..width {
        let a = above.get_pixel(x, above_y)[0];
        let b = below.get_pixel(x, below_y)[0];
        grad_above += u64::from(a.abs_diff(prev_a));
        grad_below += u64::from(b.abs_diff(prev_b));
        diff_sum += u64::from(a.abs_diff(b));
        prev_a = a;
        prev_b = b;
    }
    let samples = u64::from(width - 1);
    let both_uniform = grad_above < samples * 4 && grad_below < samples * 4;
    let static_across_frames = diff_sum <= u64::from(width) * 6;
    both_uniform || static_across_frames
}

fn build_fixed_tile_exclusion_grid(
    motion: &MotionField,
    expected_y: i32,
    expected_x: i32,
) -> (usize, Vec<bool>) {
    let grid_height = motion.displacements.len();
    let grid_width = motion.displacements.first().map_or(0, Vec::len);
    let expected_is_motion = expected_y.abs().max(expected_x.abs()) >= 4;
    let mut excluded = vec![false; grid_height * grid_width];
    if !expected_is_motion {
        return (grid_width, excluded);
    }
    for (gy, row) in motion.displacements.iter().enumerate() {
        for (gx, &(dy, dx, score)) in row.iter().enumerate() {
            if score >= 0.5 && dy.abs() <= 2.0 && dx.abs() <= 2.0 {
                excluded[gy * grid_width + gx] = true;
            }
        }
    }
    (grid_width, excluded)
}

/// Build a compact Sobel-like magnitude image for coarse phase correlation,
/// zeroing detected chrome bands (and their 1-pixel border row) in gradient
/// space so no artificial step edge is introduced.
fn gradient_domain_masked(image: &GrayImage, row_mask: fine_match::RowMask) -> GrayImage {
    let width = image.width();
    let height = image.height();
    let mut output = GrayImage::new(width, height);
    if width == 0 || height == 0 {
        return output;
    }
    for y in 0..height {
        for x in 0..width {
            let left = i16::from(image.get_pixel(x.saturating_sub(1), y)[0]);
            let right = i16::from(image.get_pixel((x + 1).min(width - 1), y)[0]);
            let above = i16::from(image.get_pixel(x, y.saturating_sub(1))[0]);
            let below = i16::from(image.get_pixel(x, (y + 1).min(height - 1))[0]);
            let magnitude = (right - left).abs().saturating_add((below - above).abs());
            output.put_pixel(x, y, image::Luma([magnitude.min(255) as u8]));
        }
    }
    let clear_top = if row_mask.top > 0 {
        row_mask.top.saturating_add(1).min(height)
    } else {
        0
    };
    let clear_bottom = if row_mask.bottom > 0 {
        row_mask.bottom.saturating_add(1).min(height)
    } else {
        0
    };
    if clear_top.saturating_add(clear_bottom) < height {
        for y in 0..clear_top {
            for x in 0..width {
                output.put_pixel(x, y, image::Luma([0]));
            }
        }
        for y in height.saturating_sub(clear_bottom)..height {
            for x in 0..width {
                output.put_pixel(x, y, image::Luma([0]));
            }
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

    #[test]
    fn align_pair_succeeds_at_minimal_ten_percent_overlap() {
        let source = document(128, 480, 42);
        // 240px frames scrolled by 212px -> 28px overlap (11.7%, near the 10% floor).
        // Unconditional 4% top + 6% bottom gray masking used to wipe 24 of the 28
        // shared rows on clean screenshots.
        let above = crop(&source, 0, 0, 128, 240);
        let below = crop(&source, 0, 212, 128, 240);

        let result = align_pair(&above, &below, &test_options()).expect("alignment");

        assert!((result.offset_y - 212).abs() <= 1, "result={result:?}");
        assert_eq!(result.status, AlignmentStatus::Accepted);
    }

    #[test]
    fn align_pair_recovers_small_overlap_scroll_under_fixed_overlay() {
        let source = document(128, 320, 77);
        // 160px frames with 36px overlap (22.5%) plus a fixed 32x32 overlay at (16, 48).
        // Soft support saturation prevents the weaker (0, 0) fixed-overlay correlation
        // from outranking the genuine 22.5% scroll match.
        let mut above = image::imageops::crop_imm(&source, 0, 0, 128, 160).to_image();
        let mut below = image::imageops::crop_imm(&source, 0, 124, 128, 160).to_image();
        for y in 48..80 {
            for x in 16..48 {
                let value = ((x * 29 + y * 53) % 251) as u8;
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

        assert!((result.offset_y - 124).abs() <= 2, "result={result:?}");
        assert_eq!(result.status, AlignmentStatus::Accepted);
    }

    #[test]
    fn second_pass_masked_ncc_preserves_confidence_under_large_floating_overlay() {
        let source = document(128, 240, 99);
        let mut above = image::imageops::crop_imm(&source, 0, 0, 128, 176).to_image();
        let mut below = image::imageops::crop_imm(&source, 0, 40, 128, 176).to_image();
        // Large 64x64 fixed overlay covering ~25% of the overlap.
        for y in 64..128 {
            for x in 64..128 {
                let value = if (x + y) & 1 == 0 { 240 } else { 15 };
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
        assert!(result.fixed_overlay_coverage > 0.1, "result={result:?}");
        assert!(result.confidence >= 0.75, "result={result:?}");
        assert_eq!(result.status, AlignmentStatus::Accepted);
    }
}
