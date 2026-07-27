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
    let minimum_y = -i32::try_from(below_height).unwrap_or(i32::MAX) + 1;
    let maximum_y = i32::try_from(above_height).unwrap_or(i32::MAX) - 1;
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
    for (peak_y, peak_x) in phase_candidates {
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
            let refinement = fine_match::ncc_refine_detailed(
                &pyramid_a[level_index],
                &pyramid_b[level_index],
                estimate_y,
                estimate_x,
                5,
                2,
                Some((-horizontal_limit, horizontal_limit)),
            );
            estimate_y = refinement.offset_y;
            estimate_x = refinement.offset_x;
        }

        let estimate = (
            estimate_y.clamp(minimum_y, maximum_y),
            estimate_x.clamp(-max_horizontal_shift, max_horizontal_shift),
        );
        if !candidates.contains(&estimate) {
            candidates.push(estimate);
        }
    }
    if candidates.is_empty() {
        candidates.push((0, 0));
    }
    let (estimate_y, estimate_x) = candidates[0];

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

fn scaled_limit(full_resolution_limit: i32, scale: i32) -> i32 {
    if full_resolution_limit == 0 {
        0
    } else {
        full_resolution_limit.saturating_add(scale - 1) / scale
    }
}
