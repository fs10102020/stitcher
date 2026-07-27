use image::GrayImage;
use tracing::debug;

const MAX_SEARCH_SAMPLES: u64 = 16_384;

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

/// Exact normalized cross-correlation for the overlapping pixels at a signed
/// translation. This performs no ROI allocation.
pub fn ncc_at_offset(above: &GrayImage, below: &GrayImage, offset_y: i32, offset_x: i32) -> f64 {
    let Some(geometry) = overlap_geometry(above, below, offset_y, offset_x) else {
        return 0.0;
    };
    ncc_for_geometry(above, below, geometry, 1)
}

fn ncc_at_offset_sampled(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
) -> f64 {
    let Some(geometry) = overlap_geometry(above, below, offset_y, offset_x) else {
        return 0.0;
    };
    let stride = sampling_stride(geometry.width, geometry.height, MAX_SEARCH_SAMPLES);
    ncc_for_geometry(above, below, geometry, stride)
}

fn ncc_for_geometry(
    above: &GrayImage,
    below: &GrayImage,
    geometry: OverlapGeometry,
    stride: u32,
) -> f64 {
    let mut accumulator = CorrelationAccumulator::default();
    let stride = stride.max(1) as usize;
    for row in (0..geometry.height).step_by(stride) {
        for column in (0..geometry.width).step_by(stride) {
            accumulator.add(
                above
                    .get_pixel(geometry.above_x + column, geometry.above_y + row)
                    .0[0],
                below
                    .get_pixel(geometry.below_x + column, geometry.below_y + row)
                    .0[0],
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
    let radius = search_radius.clamp(0, 512);
    let step = sub_step.clamp(1, 8);
    let (minimum_x, maximum_x) = horizontal_bounds.unwrap_or((i32::MIN, i32::MAX));
    let initial_x = initial_x.clamp(minimum_x, maximum_x);
    let mut candidates = Vec::new();

    let mut consider = |offset_y: i32, offset_x: i32| {
        if !(minimum_x..=maximum_x).contains(&offset_x) {
            return;
        }
        let score = ncc_at_offset_sampled(above, below, offset_y, offset_x);
        candidates.push((offset_y, offset_x, score));
    };

    for delta_y in stepped_offsets(radius, step) {
        for delta_x in stepped_offsets(radius, step) {
            consider(
                initial_y.saturating_add(delta_y),
                initial_x.saturating_add(delta_x),
            );
        }
    }
    consider(initial_y, initial_x);

    let mut best = candidates
        .iter()
        .copied()
        .max_by(|left, right| compare_candidates(*left, *right, initial_y, initial_x))
        .unwrap_or((initial_y, initial_x, 0.0));

    if step > 1 {
        for delta_y in -step..=step {
            for delta_x in -step..=step {
                let offset_y = best.0.saturating_add(delta_y);
                let offset_x = best.1.saturating_add(delta_x);
                if !(minimum_x..=maximum_x).contains(&offset_x) {
                    continue;
                }
                let score = ncc_at_offset_sampled(above, below, offset_y, offset_x);
                candidates.push((offset_y, offset_x, score));
                if compare_candidates((offset_y, offset_x, score), best, initial_y, initial_x)
                    .is_gt()
                {
                    best = (offset_y, offset_x, score);
                }
            }
        }
    }

    let exclusion_radius = step.max(2);
    let second_best_score = candidates
        .iter()
        .filter(|(offset_y, offset_x, _)| {
            (offset_y - best.0).abs() > exclusion_radius
                || (offset_x - best.1).abs() > exclusion_radius
        })
        .map(|(_, _, score)| *score)
        .fold(f64::NEG_INFINITY, f64::max)
        .max(0.0);
    let exact_best_score = ncc_at_offset(above, below, best.0, best.1);
    let margin = (best.2 - second_best_score).max(0.0);

    debug!(
        "NCC refined to ({}, {}) score={:.4} margin={:.4}",
        best.0, best.1, exact_best_score, margin
    );
    NccRefinement {
        offset_y: best.0,
        offset_x: best.1,
        best_score: exact_best_score,
        second_best_score,
        margin,
    }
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
    left: (i32, i32, f64),
    right: (i32, i32, f64),
    initial_y: i32,
    initial_x: i32,
) -> std::cmp::Ordering {
    left.2
        .partial_cmp(&right.2)
        .unwrap_or(std::cmp::Ordering::Less)
        .then_with(|| {
            let left_distance = (i64::from(left.0) - i64::from(initial_y)).pow(2)
                + (i64::from(left.1) - i64::from(initial_x)).pow(2);
            let right_distance = (i64::from(right.0) - i64::from(initial_y)).pow(2)
                + (i64::from(right.1) - i64::from(initial_x)).pow(2);
            right_distance.cmp(&left_distance)
        })
}

pub fn gradient_similarity(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
) -> f64 {
    let Some(geometry) = overlap_geometry(above, below, offset_y, offset_x) else {
        return 0.0;
    };
    if geometry.width < 3 || geometry.height < 3 {
        return 0.0;
    }

    let stride = sampling_stride(geometry.width, geometry.height, MAX_SEARCH_SAMPLES) as usize;
    let mut similarity = 0.0;
    let mut detailed_samples = 0u64;
    for row in (1..geometry.height - 1).step_by(stride.max(1)) {
        for column in (1..geometry.width - 1).step_by(stride.max(1)) {
            let above_x = geometry.above_x + column;
            let above_y = geometry.above_y + row;
            let below_x = geometry.below_x + column;
            let below_y = geometry.below_y + row;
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
    let Some(geometry) = overlap_geometry(above, below, offset_y, offset_x) else {
        return 0.0;
    };
    if geometry.width < 3 || geometry.height < 3 {
        return 0.0;
    }
    let strip_height = geometry.height.clamp(1, 24);
    let ranges = [
        1..=strip_height.min(geometry.height - 2),
        (geometry.height.saturating_sub(strip_height).max(1))..=(geometry.height - 2),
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
    fn gradient_overlap_strips_match_at_the_true_translation() {
        let document = pattern(64, 180);
        let above = image::imageops::crop_imm(&document, 0, 0, 64, 140).to_image();
        let below = image::imageops::crop_imm(&document, 0, 40, 64, 140).to_image();

        let score = gradient_overlap_strip_similarity(&above, &below, 40, 0);

        assert!(score > 0.95, "score={score}");
    }
}
