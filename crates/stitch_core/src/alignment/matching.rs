use image::GrayImage;
use tracing::debug;

use crate::alignment::{fine_match, phase_correlation};

#[derive(Debug, Clone)]
pub struct CoarseMatch {
    pub offset_y: i32,
    pub offset_x: i32,
    pub raw_phase_x: i32,
    pub phase_peak: f64,
    pub phase_peak_ratio: f64,
    /// Distinct coarse candidates retained for full-resolution NCC scoring.
    pub candidates: Vec<(i32, i32)>,
}

pub fn coarse_vertical_match(
    pyramid_a: &[GrayImage],
    pyramid_b: &[GrayImage],
    max_horizontal_shift: i32,
    above_height: u32,
    below_height: u32,
) -> Result<CoarseMatch, crate::types::StitchError> {
    coarse_vertical_match_with_support(
        pyramid_a,
        pyramid_b,
        max_horizontal_shift,
        above_height,
        below_height,
        None,
    )
}

pub(crate) fn coarse_vertical_match_with_support(
    pyramid_a: &[GrayImage],
    pyramid_b: &[GrayImage],
    max_horizontal_shift: i32,
    above_height: u32,
    below_height: u32,
    overlap_requirements: Option<(u32, u32, u64)>,
) -> Result<CoarseMatch, crate::types::StitchError> {
    let level_count = pyramid_a.len().min(pyramid_b.len());
    if level_count == 0 {
        return Err(crate::types::StitchError::AlignmentFailed(
            "empty pyramid".into(),
        ));
    }

    let coarsest_index = level_count - 1;
    let coarsest_a = &pyramid_a[coarsest_index];
    let coarsest_b = &pyramid_b[coarsest_index];
    let phase = phase_correlation::phase_correlate_peak(coarsest_a, coarsest_b);
    let full_scale = 1_i32.checked_shl(coarsest_index as u32).unwrap_or(i32::MAX);
    let raw_phase_x = phase.peak_x.saturating_mul(full_scale);

    let max_horizontal_shift = max_horizontal_shift.max(0);
    let coarsest_horizontal_limit = scaled_limit(max_horizontal_shift, full_scale);
    let minimum_height = overlap_requirements.map_or(1, |requirements| requirements.0);
    let minimum_width = overlap_requirements.map_or(1, |requirements| requirements.1);
    let minimum_y = signed_lower_bound(below_height, minimum_height);
    let maximum_y = signed_upper_bound(above_height, minimum_height);
    let minimum_x = overlap_requirements.map_or(-max_horizontal_shift, |_| {
        (i64::from(minimum_width) - i64::from(pyramid_b[0].width()))
            .clamp(i64::from(i32::MIN), i64::from(i32::MAX)) as i32
    });
    let minimum_x = minimum_x.max(-max_horizontal_shift);
    let maximum_x = overlap_requirements
        .map_or(max_horizontal_shift, |requirements| {
            i32::try_from(pyramid_a[0].width()).unwrap_or(i32::MAX)
                - i32::try_from(requirements.1).unwrap_or(i32::MAX)
        })
        .min(max_horizontal_shift);
    let mut candidates = Vec::new();
    let phase_candidates = if phase.peaks.is_empty() {
        vec![(phase.peak_y, phase.peak_x)]
    } else {
        phase
            .peaks
            .iter()
            .take(6)
            .map(|peak| (peak.peak_y, peak.peak_x))
            .collect()
    };
    'phase_candidate: for (peak_y, peak_x) in phase_candidates {
        let mut estimate_y = peak_y;
        let mut estimate_x = peak_x.clamp(-coarsest_horizontal_limit, coarsest_horizontal_limit);

        // Walk from the coarsest image to full resolution. Moving to the next
        // level doubles a displacement; it must never multiply an already
        // full-resolution estimate a second time.
        for level_index in (0..coarsest_index).rev() {
            estimate_y = estimate_y.saturating_mul(2);
            estimate_x = estimate_x.saturating_mul(2);
            let level_scale = 1_i32.checked_shl(level_index as u32).unwrap_or(i32::MAX);
            let horizontal_limit = scaled_limit(max_horizontal_shift, level_scale);
            let refinement = if let Some(requirements) = overlap_requirements {
                fine_match::ncc_refine_detailed_with_support(
                    &pyramid_a[level_index],
                    &pyramid_b[level_index],
                    fine_match::NccSearchOptions {
                        initial_y: estimate_y,
                        initial_x: estimate_x,
                        search_radius: 3,
                        sub_step: 1,
                        horizontal_bounds: Some((-horizontal_limit, horizontal_limit)),
                    },
                    scaled_requirements(requirements, level_scale),
                )
            } else {
                Some(fine_match::ncc_refine_detailed(
                    &pyramid_a[level_index],
                    &pyramid_b[level_index],
                    estimate_y,
                    estimate_x,
                    3,
                    1,
                    Some((-horizontal_limit, horizontal_limit)),
                ))
            };
            let Some(refinement) = refinement else {
                continue 'phase_candidate;
            };
            estimate_y = refinement.offset_y;
            estimate_x = refinement.offset_x;
        }

        let estimate = (
            estimate_y.clamp(minimum_y, maximum_y),
            estimate_x.clamp(minimum_x, maximum_x),
        );
        let is_legal =
            overlap_requirements.is_none_or(|(minimum_height, minimum_width, minimum_area)| {
                fine_match::legal_overlap_geometry(
                    &pyramid_a[0],
                    &pyramid_b[0],
                    estimate.0,
                    estimate.1,
                    minimum_height,
                    minimum_width,
                    minimum_area,
                )
                .is_some()
            });
        if is_legal && !candidates.contains(&estimate) {
            candidates.push(estimate);
        }
    }
    if candidates.is_empty() && overlap_requirements.is_none() {
        candidates.push((0, 0));
    }
    let (estimate_y, estimate_x) = candidates.first().copied().unwrap_or((0, 0));

    debug!("Coarse match: ({estimate_y}, {estimate_x}), raw phase x={raw_phase_x}");
    Ok(CoarseMatch {
        offset_y: estimate_y,
        offset_x: estimate_x,
        raw_phase_x,
        phase_peak: phase.peak_value,
        phase_peak_ratio: phase.peak_ratio,
        candidates,
    })
}

fn signed_lower_bound(height: u32, minimum_overlap: u32) -> i32 {
    (-i64::from(height) + i64::from(minimum_overlap))
        .clamp(i64::from(i32::MIN), i64::from(i32::MAX)) as i32
}

fn signed_upper_bound(height: u32, minimum_overlap: u32) -> i32 {
    (i64::from(height) - i64::from(minimum_overlap)).clamp(i64::from(i32::MIN), i64::from(i32::MAX))
        as i32
}

fn scaled_requirements(requirements: (u32, u32, u64), scale: i32) -> (u32, u32, u64) {
    let scale = u32::try_from(scale).unwrap_or(u32::MAX).max(1);
    let area_scale = u64::from(scale).saturating_mul(u64::from(scale));
    (
        requirements.0.div_ceil(scale).max(1),
        requirements.1.div_ceil(scale).max(1),
        requirements.2.div_ceil(area_scale).max(1),
    )
}

fn scaled_limit(full_resolution_limit: i32, scale: i32) -> i32 {
    if full_resolution_limit == 0 {
        0
    } else {
        full_resolution_limit.saturating_add(scale - 1) / scale
    }
}
