use image::GrayImage;
use tracing::debug;

const MAX_SEARCH_SAMPLES: u64 = 16_384;
const MINIMUM_NCC_SUPPORT: (u32, u32, u64) = (16, 16, 256);

/// Intersection of two images for a signed translation.
///
/// Offsets locate the `below` image's origin in the `above` image's
/// coordinate system. Corresponding pixels therefore satisfy
/// `above = below + offset`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct OverlapGeometry {
    pub above_x: u32,
    pub above_y: u32,
    pub below_x: u32,
    pub below_y: u32,
    pub width: u32,
    pub height: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TileRect {
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
}

#[derive(Debug, Clone, Copy)]
pub struct NccRefinement {
    pub offset_y: i32,
    pub offset_x: i32,
    pub best_score: f64,
    pub second_best_score: f64,
    pub margin: f64,
}

#[derive(Debug, Clone, Copy, Default)]
pub(crate) struct RowMask {
    pub top: u32,
    pub bottom: u32,
}

impl RowMask {
    pub(crate) fn is_empty(self) -> bool {
        self.top == 0 && self.bottom == 0
    }

    /// Clips the overlap row range `0..geometry.height` so detected top/bottom
    /// chrome rows in either frame are excluded from correlation. Falls back to
    /// the full overlap if masking would leave fewer than `min_rows` rows.
    pub(crate) fn active_row_range(
        self,
        above_height: u32,
        below_height: u32,
        geometry: OverlapGeometry,
        min_rows: u32,
    ) -> std::ops::Range<u32> {
        if self.is_empty() {
            return 0..geometry.height;
        }
        let above_min = self.top.saturating_sub(geometry.above_y);
        let below_min = self.top.saturating_sub(geometry.below_y);
        let start = above_min.max(below_min).min(geometry.height);

        let above_max = above_height
            .saturating_sub(self.bottom)
            .saturating_sub(geometry.above_y)
            .min(geometry.height);
        let below_max = below_height
            .saturating_sub(self.bottom)
            .saturating_sub(geometry.below_y)
            .min(geometry.height);
        let end = above_max.min(below_max);

        if end.saturating_sub(start) >= min_rows {
            start..end
        } else {
            0..geometry.height
        }
    }
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct ExcludedTileGrid<'a> {
    pub tile_size: u32,
    pub grid_width: usize,
    pub excluded: &'a [bool],
}

impl ExcludedTileGrid<'_> {
    #[inline]
    fn is_excluded(&self, above_x: u32, above_y: u32) -> bool {
        if self.tile_size == 0 || self.grid_width == 0 || self.excluded.is_empty() {
            return false;
        }
        let gx = (above_x / self.tile_size) as usize;
        let gy = (above_y / self.tile_size) as usize;
        self.excluded
            .get(gy.saturating_mul(self.grid_width).saturating_add(gx))
            .copied()
            .unwrap_or(false)
    }
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct NccSearchOptions {
    pub initial_y: i32,
    pub initial_x: i32,
    pub search_radius: i32,
    pub sub_step: i32,
    pub horizontal_bounds: Option<(i32, i32)>,
}

#[derive(Debug, Default)]
struct CorrelationAccumulator {
    count: u64,
    sum_a: f64,
    sum_b: f64,
    sum_aa: f64,
    sum_bb: f64,
    sum_ab: f64,
}

impl CorrelationAccumulator {
    fn add(&mut self, first: u8, second: u8) {
        let first = f64::from(first);
        let second = f64::from(second);
        self.count += 1;
        self.sum_a += first;
        self.sum_b += second;
        self.sum_aa += first * first;
        self.sum_bb += second * second;
        self.sum_ab += first * second;
    }

    fn score(&self) -> f64 {
        if self.count < 16 {
            return 0.0;
        }
        let count = self.count as f64;
        let covariance = self.sum_ab - self.sum_a * self.sum_b / count;
        let variance_a = (self.sum_aa - self.sum_a * self.sum_a / count).max(0.0);
        let variance_b = (self.sum_bb - self.sum_b * self.sum_b / count).max(0.0);
        let denominator = (variance_a * variance_b).sqrt();
        if denominator <= 1e-10 {
            0.0
        } else {
            (covariance / denominator).clamp(-1.0, 1.0)
        }
    }
}

pub fn overlap_geometry(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
) -> Option<OverlapGeometry> {
    let offset_x = i64::from(offset_x);
    let offset_y = i64::from(offset_y);
    let above_width = i64::from(above.width());
    let above_height = i64::from(above.height());
    let below_width = i64::from(below.width());
    let below_height = i64::from(below.height());

    let above_x = offset_x.max(0);
    let above_y = offset_y.max(0);
    let right = above_width.min(offset_x + below_width);
    let bottom = above_height.min(offset_y + below_height);
    if right <= above_x || bottom <= above_y {
        return None;
    }

    Some(OverlapGeometry {
        above_x: above_x as u32,
        above_y: above_y as u32,
        below_x: (above_x - offset_x) as u32,
        below_y: (above_y - offset_y) as u32,
        width: (right - above_x) as u32,
        height: (bottom - above_y) as u32,
    })
}

/// Returns the overlap only when it has enough vertical, horizontal, and
/// total-pixel support for a reliable correlation.
pub(crate) fn legal_overlap_geometry(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
    minimum_height: u32,
    minimum_width: u32,
    minimum_area: u64,
) -> Option<OverlapGeometry> {
    overlap_geometry(above, below, offset_y, offset_x).filter(|geometry| {
        geometry.height >= minimum_height
            && geometry.width >= minimum_width
            && u64::from(geometry.width) * u64::from(geometry.height) >= minimum_area
    })
}

/// Exact normalized cross-correlation for the overlapping pixels at a signed
/// translation. This performs no ROI allocation.
pub fn ncc_at_offset(above: &GrayImage, below: &GrayImage, offset_y: i32, offset_x: i32) -> f64 {
    ncc_at_offset_masked(above, below, offset_y, offset_x, RowMask::default(), None)
}

pub(crate) fn ncc_at_offset_masked(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
    row_mask: RowMask,
    excluded_tiles: Option<&ExcludedTileGrid<'_>>,
) -> f64 {
    let Some(geometry) = overlap_geometry(above, below, offset_y, offset_x) else {
        return 0.0;
    };
    ncc_for_geometry_masked(above, below, geometry, 1, row_mask, excluded_tiles)
}

fn ncc_at_offset_sampled_masked(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
    row_mask: RowMask,
) -> f64 {
    let Some(geometry) = overlap_geometry(above, below, offset_y, offset_x) else {
        return 0.0;
    };
    let stride = sampling_stride(geometry.width, geometry.height, MAX_SEARCH_SAMPLES);
    ncc_for_geometry_masked(above, below, geometry, stride, row_mask, None)
}

fn ncc_for_geometry_masked(
    above: &GrayImage,
    below: &GrayImage,
    geometry: OverlapGeometry,
    stride: u32,
    row_mask: RowMask,
    excluded_tiles: Option<&ExcludedTileGrid<'_>>,
) -> f64 {
    let row_range = row_mask.active_row_range(
        above.height(),
        below.height(),
        geometry,
        MINIMUM_NCC_SUPPORT.0,
    );
    let mut accumulator = CorrelationAccumulator::default();
    let stride = stride.max(1) as usize;
    for row in row_range.step_by(stride) {
        let above_y = geometry.above_y + row;
        let below_y = geometry.below_y + row;
        for column in (0..geometry.width).step_by(stride) {
            let above_x = geometry.above_x + column;
            let below_x = geometry.below_x + column;
            // Fixed overlays sit at identical screen coordinates in both frames,
            // so exclude fixed tiles in both `above` and `below` coordinates.
            if excluded_tiles.is_some_and(|grid| {
                grid.is_excluded(above_x, above_y) || grid.is_excluded(below_x, below_y)
            }) {
                continue;
            }
            accumulator.add(
                above.get_pixel(above_x, above_y).0[0],
                below.get_pixel(below_x, below_y).0[0],
            );
        }
    }
    accumulator.score()
}

fn sampling_stride(width: u32, height: u32, max_samples: u64) -> u32 {
    let area = u64::from(width) * u64::from(height);
    if area <= max_samples {
        return 1;
    }
    ((area as f64 / max_samples as f64).sqrt().ceil() as u32).max(1)
}

/// Correlates one tile in `above` against the corresponding location implied
/// by an image-level offset. Pixels outside `below` are skipped.
pub fn ncc_tile_at_offset(
    above: &GrayImage,
    below: &GrayImage,
    tile: TileRect,
    offset_y: i32,
    offset_x: i32,
) -> f64 {
    let right = tile.x.saturating_add(tile.width).min(above.width());
    let bottom = tile.y.saturating_add(tile.height).min(above.height());
    if right <= tile.x || bottom <= tile.y {
        return 0.0;
    }

    let mut accumulator = CorrelationAccumulator::default();
    for above_y in tile.y..bottom {
        let below_y = i64::from(above_y) - i64::from(offset_y);
        if !(0..i64::from(below.height())).contains(&below_y) {
            continue;
        }
        for above_x in tile.x..right {
            let below_x = i64::from(above_x) - i64::from(offset_x);
            if !(0..i64::from(below.width())).contains(&below_x) {
                continue;
            }
            accumulator.add(
                above.get_pixel(above_x, above_y).0[0],
                below.get_pixel(below_x as u32, below_y as u32).0[0],
            );
        }
    }
    accumulator.score()
}

/// Refines a displacement with sampled, allocation-free NCC candidate scans,
/// then evaluates the winner exactly. `sub_step` is a candidate-grid stride;
/// it never scales the displacement itself.
pub fn ncc_refine_detailed(
    above: &GrayImage,
    below: &GrayImage,
    initial_y: i32,
    initial_x: i32,
    search_radius: i32,
    sub_step: i32,
    horizontal_bounds: Option<(i32, i32)>,
) -> NccRefinement {
    ncc_refine_detailed_with_support(
        above,
        below,
        NccSearchOptions {
            initial_y,
            initial_x,
            search_radius,
            sub_step,
            horizontal_bounds,
        },
        MINIMUM_NCC_SUPPORT,
    )
    .unwrap_or(NccRefinement {
        offset_y: initial_y,
        offset_x: initial_x,
        best_score: 0.0,
        second_best_score: 0.0,
        margin: 0.0,
    })
}

/// Refines a displacement while rejecting candidate offsets that do not have
/// enough overlap support. The support-aware rank prevents a tiny, perfect
/// correlation from outranking a slightly weaker match backed by much more
/// shared image area.
pub(crate) fn ncc_refine_detailed_with_support(
    above: &GrayImage,
    below: &GrayImage,
    options: NccSearchOptions,
    overlap_requirements: (u32, u32, u64),
) -> Option<NccRefinement> {
    ncc_refine_detailed_with_support_masked(
        above,
        below,
        options,
        overlap_requirements,
        RowMask::default(),
    )
}

pub(crate) fn ncc_refine_detailed_with_support_masked(
    above: &GrayImage,
    below: &GrayImage,
    options: NccSearchOptions,
    overlap_requirements: (u32, u32, u64),
    row_mask: RowMask,
) -> Option<NccRefinement> {
    let radius = options.search_radius.clamp(0, 512);
    let step = options.sub_step.clamp(1, 8);
    let (minimum_x, maximum_x) = options.horizontal_bounds.unwrap_or((i32::MIN, i32::MAX));
    let initial_x = options.initial_x.clamp(minimum_x, maximum_x);
    let maximum_support = (u64::from(above.width()) * u64::from(above.height()))
        .min(u64::from(below.width()) * u64::from(below.height()))
        .max(1);
    let mut candidates: Vec<(i32, i32, f64, u64)> = Vec::new();

    for delta_y in stepped_offsets(radius, step) {
        for delta_x in stepped_offsets(radius, step) {
            push_candidate(
                &mut candidates,
                above,
                below,
                (
                    options.initial_y.saturating_add(delta_y),
                    initial_x.saturating_add(delta_x),
                ),
                (minimum_x, maximum_x),
                overlap_requirements,
                row_mask,
            );
        }
    }
    push_candidate(
        &mut candidates,
        above,
        below,
        (options.initial_y, initial_x),
        (minimum_x, maximum_x),
        overlap_requirements,
        row_mask,
    );

    let mut best = candidates.iter().copied().max_by(|left, right| {
        compare_candidates(*left, *right, options.initial_y, initial_x, maximum_support)
    })?;

    if step > 1 {
        for delta_y in -step..=step {
            for delta_x in -step..=step {
                let offset_y = best.0.saturating_add(delta_y);
                let offset_x = best.1.saturating_add(delta_x);
                if !(minimum_x..=maximum_x).contains(&offset_x) {
                    continue;
                }
                let before = candidates.len();
                push_candidate(
                    &mut candidates,
                    above,
                    below,
                    (offset_y, offset_x),
                    (minimum_x, maximum_x),
                    overlap_requirements,
                    row_mask,
                );
                if let Some(&candidate) = candidates.get(before) {
                    if compare_candidates(
                        candidate,
                        best,
                        options.initial_y,
                        initial_x,
                        maximum_support,
                    )
                    .is_gt()
                    {
                        best = candidate;
                    }
                }
            }
        }
    }

    let exclusion_radius = step.max(2);
    let second_best_score = candidates
        .iter()
        .filter(|(offset_y, offset_x, _, _)| {
            (offset_y - best.0).abs() > exclusion_radius
                || (offset_x - best.1).abs() > exclusion_radius
        })
        .map(|(_, _, score, _)| *score)
        .fold(f64::NEG_INFINITY, f64::max)
        .max(0.0);
    let exact_best_score = ncc_at_offset_masked(above, below, best.0, best.1, row_mask, None);
    let margin = (best.2 - second_best_score).max(0.0);

    debug!(
        "NCC refined to ({}, {}) score={:.4} margin={:.4}",
        best.0, best.1, exact_best_score, margin
    );
    Some(NccRefinement {
        offset_y: best.0,
        offset_x: best.1,
        best_score: exact_best_score,
        second_best_score,
        margin,
    })
}

fn push_candidate(
    candidates: &mut Vec<(i32, i32, f64, u64)>,
    above: &GrayImage,
    below: &GrayImage,
    offset: (i32, i32),
    horizontal_bounds: (i32, i32),
    overlap_requirements: (u32, u32, u64),
    row_mask: RowMask,
) {
    let (offset_y, offset_x) = offset;
    let (minimum_x, maximum_x) = horizontal_bounds;
    if !(minimum_x..=maximum_x).contains(&offset_x) {
        return;
    }
    let (minimum_height, minimum_width, minimum_area) = overlap_requirements;
    let geometry = legal_overlap_geometry(
        above,
        below,
        offset_y,
        offset_x,
        minimum_height,
        minimum_width,
        minimum_area,
    );
    let Some(geometry) = geometry else {
        return;
    };
    let score = ncc_at_offset_sampled_masked(above, below, offset_y, offset_x, row_mask);
    let support = u64::from(geometry.width) * u64::from(geometry.height);
    candidates.push((offset_y, offset_x, score, support));
}

fn stepped_offsets(radius: i32, step: i32) -> Vec<i32> {
    if radius == 0 {
        return vec![0];
    }
    let mut offsets: Vec<i32> = (-radius..=radius).step_by(step as usize).collect();
    if offsets.last().copied() != Some(radius) {
        offsets.push(radius);
    }
    if !offsets.contains(&0) {
        offsets.push(0);
    }
    offsets
}

fn compare_candidates(
    left: (i32, i32, f64, u64),
    right: (i32, i32, f64, u64),
    initial_y: i32,
    initial_x: i32,
    maximum_support: u64,
) -> std::cmp::Ordering {
    support_aware_score(left.2, left.3, maximum_support)
        .total_cmp(&support_aware_score(right.2, right.3, maximum_support))
        .then_with(|| left.2.total_cmp(&right.2))
        .then_with(|| left.3.cmp(&right.3))
        .then_with(|| {
            let left_distance = (i64::from(left.0) - i64::from(initial_y)).pow(2)
                + (i64::from(left.1) - i64::from(initial_x)).pow(2);
            let right_distance = (i64::from(right.0) - i64::from(initial_y)).pow(2)
                + (i64::from(right.1) - i64::from(initial_x)).pow(2);
            right_distance.cmp(&left_distance)
        })
        .then_with(|| (right.0, right.1).cmp(&(left.0, left.1)))
}

fn support_aware_score(score: f64, support: u64, maximum_support: u64) -> f64 {
    if score <= 0.0 {
        return score;
    }
    // Saturate the support preference once overlap reaches 25% of the smaller
    // frame so genuine 15-30% scrolls with strong NCC are not outranked by a
    // weaker fixed-chrome (0, 0) correlation, while tiny overlaps still receive
    // a soft penalty and equal-NCC ties prefer larger support.
    let ratio = (support as f64 / maximum_support.max(1) as f64).clamp(0.0, 1.0);
    let support_weight = (ratio / 0.25).min(1.0).powf(0.25);
    score * (0.85 + 0.15 * support_weight)
}

/// Scores a refined offset using both correlation and the amount of shared
/// source area. This is used when comparing independent coarse candidates.
pub(crate) fn support_aware_refinement_score(
    above: &GrayImage,
    below: &GrayImage,
    refinement: &NccRefinement,
) -> Option<f64> {
    let geometry = overlap_geometry(above, below, refinement.offset_y, refinement.offset_x)?;
    let maximum_support = (u64::from(above.width()) * u64::from(above.height()))
        .min(u64::from(below.width()) * u64::from(below.height()))
        .max(1);
    Some(support_aware_score(
        refinement.best_score,
        u64::from(geometry.width) * u64::from(geometry.height),
        maximum_support,
    ))
}

pub fn gradient_similarity(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
) -> f64 {
    gradient_similarity_masked(above, below, offset_y, offset_x, RowMask::default(), None)
}

pub(crate) fn gradient_similarity_masked(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
    row_mask: RowMask,
    excluded_tiles: Option<&ExcludedTileGrid<'_>>,
) -> f64 {
    let Some(geometry) = overlap_geometry(above, below, offset_y, offset_x) else {
        return 0.0;
    };
    if geometry.width < 3 || geometry.height < 3 {
        return 0.0;
    }

    let range = row_mask.active_row_range(above.height(), below.height(), geometry, 3);
    let grad_start = if range.start > 0 {
        range.start.saturating_add(1)
    } else {
        1
    };
    let grad_end = if range.end < geometry.height {
        range.end.saturating_sub(1)
    } else {
        geometry.height - 1
    };
    if grad_end <= grad_start {
        return 0.0;
    }

    let stride =
        sampling_stride(geometry.width, grad_end - grad_start, MAX_SEARCH_SAMPLES) as usize;
    let mut similarity = 0.0;
    let mut detailed_samples = 0u64;
    for row in (grad_start..grad_end).step_by(stride.max(1)) {
        for column in (1..geometry.width - 1).step_by(stride.max(1)) {
            let above_x = geometry.above_x + column;
            let above_y = geometry.above_y + row;
            let below_x = geometry.below_x + column;
            let below_y = geometry.below_y + row;
            if excluded_tiles.is_some_and(|grid| {
                grid.is_excluded(above_x, above_y) || grid.is_excluded(below_x, below_y)
            }) {
                continue;
            }
            let (above_dx, above_dy) = gradient(above, above_x, above_y);
            let (below_dx, below_dy) = gradient(below, below_x, below_y);
            let magnitude_above = (above_dx * above_dx + above_dy * above_dy).sqrt();
            let magnitude_below = (below_dx * below_dx + below_dy * below_dy).sqrt();
            if magnitude_above > 2.0 && magnitude_below > 2.0 {
                similarity += (above_dx * below_dx + above_dy * below_dy)
                    / (magnitude_above * magnitude_below);
                detailed_samples += 1;
            }
        }
    }

    if detailed_samples == 0 {
        0.0
    } else {
        (similarity / detailed_samples as f64).clamp(-1.0, 1.0)
    }
}

/// Compare gradients in thin strips at both ends of the overlap. This catches
/// a plausible raw-pixel NCC match whose shared boundary is actually flat or
/// unrelated, while avoiding another full-image allocation.
pub fn gradient_overlap_strip_similarity(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
) -> f64 {
    gradient_overlap_strip_similarity_masked(above, below, offset_y, offset_x, RowMask::default())
}

pub(crate) fn gradient_overlap_strip_similarity_masked(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
    row_mask: RowMask,
) -> f64 {
    let Some(geometry) = overlap_geometry(above, below, offset_y, offset_x) else {
        return 0.0;
    };
    if geometry.width < 3 || geometry.height < 3 {
        return 0.0;
    }
    let range = row_mask.active_row_range(above.height(), below.height(), geometry, 3);
    let grad_start = if range.start > 0 {
        range.start.saturating_add(1)
    } else {
        1
    };
    let grad_end_inclusive = if range.end < geometry.height {
        range.end.saturating_sub(2)
    } else {
        geometry.height - 2
    };
    if grad_end_inclusive < grad_start {
        return 0.0;
    }
    let active_height = grad_end_inclusive - grad_start + 1;
    let strip_height = active_height.clamp(1, 24);
    let ranges = [
        grad_start..=(grad_start + strip_height - 1).min(grad_end_inclusive),
        (grad_end_inclusive
            .saturating_sub(strip_height - 1)
            .max(grad_start))..=grad_end_inclusive,
    ];
    let mut score = 0.0;
    let mut strips = 0usize;
    for rows in ranges {
        let mut total = 0.0;
        let mut count = 0u64;
        for row in rows {
            for column in 1..geometry.width - 1 {
                let above_x = geometry.above_x + column;
                let above_y = geometry.above_y + row;
                let below_x = geometry.below_x + column;
                let below_y = geometry.below_y + row;
                let above_gradient = gradient_at(above, above_x, above_y);
                let below_gradient = gradient_at(below, below_x, below_y);
                total += 1.0 - (above_gradient - below_gradient).abs() / 510.0;
                count += 1;
            }
        }
        if count > 0 {
            score += (total / count as f64).clamp(0.0, 1.0);
            strips += 1;
        }
    }
    if strips == 0 {
        0.0
    } else {
        score / strips as f64
    }
}

fn gradient_at(image: &GrayImage, x: u32, y: u32) -> f64 {
    let horizontal =
        i16::from(image.get_pixel(x + 1, y)[0]) - i16::from(image.get_pixel(x - 1, y)[0]);
    let vertical =
        i16::from(image.get_pixel(x, y + 1)[0]) - i16::from(image.get_pixel(x, y - 1)[0]);
    f64::from(horizontal.abs() + vertical.abs())
}

fn gradient(image: &GrayImage, x: u32, y: u32) -> (f64, f64) {
    let left = f64::from(image.get_pixel(x - 1, y).0[0]);
    let right = f64::from(image.get_pixel(x + 1, y).0[0]);
    let up = f64::from(image.get_pixel(x, y - 1).0[0]);
    let down = f64::from(image.get_pixel(x, y + 1).0[0]);
    (right - left, down - up)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pattern(width: u32, height: u32) -> GrayImage {
        GrayImage::from_fn(width, height, |x, y| {
            image::Luma([((x * 19) ^ (y * 43) ^ (x * y * 3)) as u8])
        })
    }

    #[test]
    fn ncc_identity_is_one_for_non_uniform_image() {
        let image = pattern(32, 32);
        let score = ncc_at_offset(&image, &image, 0, 0);
        assert!((score - 1.0).abs() < 0.001, "score={score}");
    }

    #[test]
    fn ncc_negated_is_negative_one() {
        let first = pattern(32, 32);
        let second = GrayImage::from_fn(32, 32, |x, y| {
            image::Luma([255 - first.get_pixel(x, y).0[0]])
        });
        let score = ncc_at_offset(&first, &second, 0, 0);
        assert!((score + 1.0).abs() < 0.001, "score={score}");
    }

    #[test]
    fn signed_overlap_geometry_maps_positive_and_negative_offsets() {
        let above = GrayImage::new(100, 160);
        let below = GrayImage::new(100, 160);

        let positive = overlap_geometry(&above, &below, 40, 0).expect("positive overlap");
        let negative = overlap_geometry(&above, &below, -40, 0).expect("negative overlap");

        assert_eq!(
            (positive.above_y, positive.below_y, positive.height),
            (40, 0, 120)
        );
        assert_eq!(
            (negative.above_y, negative.below_y, negative.height),
            (0, 40, 120)
        );
    }

    #[test]
    fn legal_overlap_requires_height_width_and_area_support() {
        let above = GrayImage::new(64, 64);
        let below = GrayImage::new(64, 64);

        assert!(legal_overlap_geometry(&above, &below, 32, 0, 32, 16, 512).is_some());
        assert!(legal_overlap_geometry(&above, &below, 48, 0, 32, 16, 512).is_none());
        assert!(legal_overlap_geometry(&above, &below, 32, 56, 32, 16, 512).is_none());
        assert!(legal_overlap_geometry(&above, &below, 32, 0, 32, 16, 2_100).is_none());
    }

    #[test]
    fn support_constrained_refinement_skips_an_illegal_candidate() {
        let document = pattern(32, 100);
        let above = image::imageops::crop_imm(&document, 0, 0, 32, 64).to_image();
        let below = image::imageops::crop_imm(&document, 0, 24, 32, 64).to_image();

        let refinement = ncc_refine_detailed_with_support(
            &above,
            &below,
            NccSearchOptions {
                initial_y: 40,
                initial_x: 0,
                search_radius: 16,
                sub_step: 2,
                horizontal_bounds: Some((0, 0)),
            },
            (32, 16, 512),
        )
        .expect("a legal candidate should be found");

        assert!((refinement.offset_y - 24).abs() <= 1);
        assert!(
            legal_overlap_geometry(&above, &below, refinement.offset_y, 0, 32, 16, 512).is_some()
        );
    }

    #[test]
    fn gradient_overlap_strips_match_at_the_true_translation() {
        let document = pattern(64, 180);
        let above = image::imageops::crop_imm(&document, 0, 0, 64, 140).to_image();
        let below = image::imageops::crop_imm(&document, 0, 40, 64, 140).to_image();

        let score = gradient_overlap_strip_similarity(&above, &below, 40, 0);

        assert!(score > 0.95, "score={score}");
    }
}
