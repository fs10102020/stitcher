use std::sync::{Arc, Mutex, OnceLock};

use image::GrayImage;
use rayon::prelude::*;
use rustfft::{num_complex::Complex, Fft, FftPlanner};

/// Result of a two-dimensional phase-correlation pass.
///
/// `peak_x` and `peak_y` locate the second image's origin in the first
/// image's coordinate system. A positive `peak_y`, for example, means that
/// the second screenshot begins lower in the document than the first one.
#[derive(Debug, Clone)]
pub struct PhaseCorrelationResult {
    pub peak_y: i32,
    pub peak_x: i32,
    pub peak_value: f64,
    pub second_peak_value: f64,
    /// Ratio of the strongest spatially distinct peak to the winning peak.
    /// Values near one indicate an ambiguous/repeated pattern.
    pub peak_ratio: f64,
    pub correlation_map: Vec<Vec<f64>>,
    /// Strong spatially distinct local maxima. The alignment stage refines
    /// several of these with exact NCC instead of trusting one FFT bin.
    pub peaks: Vec<PhasePeak>,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PhasePeak {
    pub peak_y: i32,
    pub peak_x: i32,
    pub value: f64,
}

impl PhaseCorrelationResult {
    fn empty() -> Self {
        Self {
            peak_y: 0,
            peak_x: 0,
            peak_value: 0.0,
            second_peak_value: 0.0,
            peak_ratio: 1.0,
            correlation_map: Vec::new(),
            peaks: Vec::new(),
        }
    }
}

/// Computes a genuine separable 2-D FFT phase correlation.
///
/// The earlier implementation transformed the row-major image as one long
/// one-dimensional signal and then interpreted that result as `(x, y)`. That
/// couples row boundaries and cannot represent 2-D translation correctly.
pub fn phase_correlate(img1: &GrayImage, img2: &GrayImage) -> PhaseCorrelationResult {
    phase_correlate_impl(img1, img2, true)
}

/// Computes only the phase-correlation peak, avoiding a second full-size map
/// allocation in the alignment hot path.
pub fn phase_correlate_peak(img1: &GrayImage, img2: &GrayImage) -> PhaseCorrelationResult {
    phase_correlate_impl(img1, img2, false)
}

fn phase_correlate_impl(
    img1: &GrayImage,
    img2: &GrayImage,
    collect_map: bool,
) -> PhaseCorrelationResult {
    let w1 = img1.width() as usize;
    let h1 = img1.height() as usize;
    let w2 = img2.width() as usize;
    let h2 = img2.height() as usize;
    if w1 == 0 || h1 == 0 || w2 == 0 || h2 == 0 {
        return PhaseCorrelationResult::empty();
    }

    let width = w1.max(w2);
    let Some(fft_width) = width.checked_next_power_of_two() else {
        return PhaseCorrelationResult::empty();
    };
    // Pad vertically to at least `h1 + h2` without truncating either frame so
    // mixed-height screenshots preserve the taller frame's full content and
    // linear vertical displacements never wrap around.
    let Some(sum_height) = h1.checked_add(h2) else {
        return PhaseCorrelationResult::empty();
    };
    let Some(fft_height) = sum_height.checked_next_power_of_two() else {
        return PhaseCorrelationResult::empty();
    };
    let Some(sample_count) = fft_width.checked_mul(fft_height) else {
        return PhaseCorrelationResult::empty();
    };

    let mean1 = image_mean(img1, w1, h1);
    let mean2 = image_mean(img2, w2, h2);
    let mut spectrum1 = windowed_input(img1, w1, h1, fft_width, fft_height, mean1);
    let mut spectrum2 = windowed_input(img2, w2, h2, fft_width, fft_height, mean2);

    fft_2d(&mut spectrum1, fft_width, fft_height, false);
    fft_2d(&mut spectrum2, fft_width, fft_height, false);

    for (value1, value2) in spectrum1.iter_mut().zip(&spectrum2) {
        let product = *value1 * value2.conj();
        let magnitude = product.norm();
        *value1 = if magnitude > 1e-12 {
            product / magnitude
        } else {
            Complex::new(0.0, 0.0)
        };
    }
    drop(spectrum2);

    fft_2d(&mut spectrum1, fft_width, fft_height, true);
    let normalization = 1.0 / sample_count as f64;

    let peaks = local_peaks(&spectrum1, fft_width, fft_height, normalization, 8);
    let peak = peaks.first().copied().unwrap_or(PhasePeak {
        peak_y: 0,
        peak_x: 0,
        value: 0.0,
    });
    let second_peak = peaks.get(1).map_or(0.0, |peak| peak.value);
    let peak_value = peak.value;
    let peak_ratio = if peak_value > 1e-12 {
        (second_peak / peak_value).clamp(0.0, 1.0)
    } else {
        1.0
    };

    let correlation_map = if collect_map {
        spectrum1
            .chunks(fft_width)
            .map(|row| row.iter().map(|value| value.re * normalization).collect())
            .collect()
    } else {
        Vec::new()
    };

    PhaseCorrelationResult {
        peak_y: peak.peak_y,
        peak_x: peak.peak_x,
        peak_value,
        second_peak_value: second_peak,
        peak_ratio,
        correlation_map,
        peaks,
    }
}

fn local_peaks(
    spectrum: &[Complex<f64>],
    width: usize,
    height: usize,
    normalization: f64,
    limit: usize,
) -> Vec<PhasePeak> {
    if width == 0 || height == 0 || limit == 0 {
        return Vec::new();
    }
    // Extract positive 3x3 wrapped local maxima before sorting instead of
    // sorting the entire FFT plane. This avoids O(N log N) sorting overhead
    // and suppresses shoulder artifacts next to sharp peaks.
    let mut maxima: Vec<(usize, f64)> = Vec::new();
    for row in 0..height {
        let prev_row = if row == 0 { height - 1 } else { row - 1 };
        let next_row = if row + 1 == height { 0 } else { row + 1 };
        let row_offset = row * width;
        let prev_offset = prev_row * width;
        let next_offset = next_row * width;
        for column in 0..width {
            let value = spectrum[row_offset + column].re * normalization;
            if value <= 0.0 {
                continue;
            }
            let prev_col = if column == 0 { width - 1 } else { column - 1 };
            let next_col = if column + 1 == width { 0 } else { column + 1 };

            let n0 = spectrum[prev_offset + prev_col].re * normalization;
            let n1 = spectrum[prev_offset + column].re * normalization;
            let n2 = spectrum[prev_offset + next_col].re * normalization;
            let n3 = spectrum[row_offset + prev_col].re * normalization;
            let n4 = spectrum[row_offset + next_col].re * normalization;
            let n5 = spectrum[next_offset + prev_col].re * normalization;
            let n6 = spectrum[next_offset + column].re * normalization;
            let n7 = spectrum[next_offset + next_col].re * normalization;

            // Break flat-plateau ties deterministically by keeping only the
            // first cell in scan order (strictly greater than earlier
            // neighbors, greater-or-equal than later neighbors).
            if value > n0
                && value > n1
                && value > n2
                && value > n3
                && value >= n4
                && value >= n5
                && value >= n6
                && value >= n7
            {
                maxima.push((row_offset + column, value));
            }
        }
    }
    maxima.sort_by(|left, right| {
        right
            .1
            .total_cmp(&left.1)
            .then_with(|| left.0.cmp(&right.0))
    });

    let mut selected = Vec::with_capacity(limit);
    for (index, value) in maxima {
        let row = index / width;
        let column = index % width;
        if selected.iter().any(|peak: &PhasePeak| {
            wrapped_signed_distance(row as i32, peak.peak_y, height) <= 3
                && wrapped_signed_distance(column as i32, peak.peak_x, width) <= 3
        }) {
            continue;
        }
        selected.push(PhasePeak {
            peak_y: wrapped_coordinate(row, height),
            peak_x: wrapped_coordinate(column, width),
            value,
        });
        if selected.len() == limit {
            break;
        }
    }
    selected
}

fn wrapped_signed_distance(first: i32, second: i32, length: usize) -> usize {
    let length = i32::try_from(length).unwrap_or(i32::MAX).max(1);
    let first = first.rem_euclid(length) as usize;
    let second = second.rem_euclid(length) as usize;
    wrapped_distance(first, second, length as usize)
}

fn image_mean(image: &GrayImage, width: usize, height: usize) -> f64 {
    let sum: u64 = image
        .rows()
        .take(height)
        .flat_map(|row| row.take(width))
        .map(|pixel| u64::from(pixel.0[0]))
        .sum();
    sum as f64 / (width * height) as f64
}

fn windowed_input(
    image: &GrayImage,
    width: usize,
    height: usize,
    fft_width: usize,
    fft_height: usize,
    mean: f64,
) -> Vec<Complex<f64>> {
    let mut output = vec![Complex::new(0.0, 0.0); fft_width * fft_height];
    let window_x: Vec<f64> = (0..width).map(|x| tukey_window(x, width)).collect();
    for y in 0..height {
        let window_y = tukey_window(y, height);
        let row_offset = y * fft_width;
        for (x, &wx) in window_x.iter().enumerate() {
            let value = f64::from(image.get_pixel(x as u32, y as u32).0[0]) - mean;
            output[row_offset + x] = Complex::new(value * wx * window_y, 0.0);
        }
    }
    output
}

/// Tapered cosine window (Tukey-Hamming blend) that suppresses FFT boundary
/// discontinuities while retaining unit gain across the inner 84% of the frame
/// so small 10-20% overlaps near the top/bottom edges preserve strong signal.
fn tukey_window(index: usize, length: usize) -> f64 {
    if length <= 1 {
        return 1.0;
    }
    const TAPER_FRACTION: f64 = 0.16;
    let position = index as f64 / (length - 1) as f64;
    let half_taper = TAPER_FRACTION * 0.5;
    if position < half_taper {
        0.54 - 0.46 * (std::f64::consts::PI * position / half_taper).cos()
    } else if position > 1.0 - half_taper {
        0.54 - 0.46 * (std::f64::consts::PI * (1.0 - position) / half_taper).cos()
    } else {
        1.0
    }
}

fn fft_plan(length: usize, inverse: bool) -> Arc<dyn Fft<f64>> {
    static PLANNER: OnceLock<Mutex<FftPlanner<f64>>> = OnceLock::new();
    let planner = PLANNER.get_or_init(|| Mutex::new(FftPlanner::new()));
    let mut planner = planner
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if inverse {
        planner.plan_fft_inverse(length)
    } else {
        planner.plan_fft_forward(length)
    }
}

fn fft_2d(values: &mut [Complex<f64>], width: usize, height: usize, inverse: bool) {
    let row_fft = fft_plan(width, inverse);
    values
        .par_chunks_mut(width)
        .for_each(|row| row_fft.process(row));

    let column_fft = fft_plan(height, inverse);
    let mut transposed = vec![Complex::new(0.0, 0.0); width * height];
    const TILE: usize = 32;
    for tile_y in (0..height).step_by(TILE) {
        let max_y = (tile_y + TILE).min(height);
        for tile_x in (0..width).step_by(TILE) {
            let max_x = (tile_x + TILE).min(width);
            for y in tile_y..max_y {
                let src_row = y * width;
                for x in tile_x..max_x {
                    transposed[x * height + y] = values[src_row + x];
                }
            }
        }
    }

    transposed
        .par_chunks_mut(height)
        .for_each(|column| column_fft.process(column));

    for tile_x in (0..width).step_by(TILE) {
        let max_x = (tile_x + TILE).min(width);
        for tile_y in (0..height).step_by(TILE) {
            let max_y = (tile_y + TILE).min(height);
            for x in tile_x..max_x {
                let src_col = x * height;
                for y in tile_y..max_y {
                    values[y * width + x] = transposed[src_col + y];
                }
            }
        }
    }
}

fn wrapped_distance(first: usize, second: usize, length: usize) -> usize {
    let direct = first.abs_diff(second);
    direct.min(length - direct)
}

fn wrapped_coordinate(index: usize, length: usize) -> i32 {
    let signed = if index > length / 2 {
        index as i64 - length as i64
    } else {
        index as i64
    };
    signed.clamp(i64::from(i32::MIN), i64::from(i32::MAX)) as i32
}

#[cfg(test)]
mod tests {
    use super::*;

    fn patterned_image(width: u32, height: u32) -> GrayImage {
        GrayImage::from_fn(width, height, |x, y| {
            let value = (x.wrapping_mul(37)
                ^ y.wrapping_mul(73)
                ^ x.wrapping_mul(y).wrapping_mul(11)) as u8;
            image::Luma([value])
        })
    }

    fn crop(image: &GrayImage, x: u32, y: u32, width: u32, height: u32) -> GrayImage {
        image::imageops::crop_imm(image, x, y, width, height).to_image()
    }

    #[test]
    fn phase_correlation_identity_has_zero_offset() {
        let image = patterned_image(64, 64);
        let result = phase_correlate(&image, &image);
        assert_eq!((result.peak_y, result.peak_x), (0, 0));
    }

    #[test]
    fn phase_correlation_finds_vertical_crop_displacement() {
        let document = patterned_image(96, 220);
        let above = crop(&document, 0, 0, 96, 160);
        let below = crop(&document, 0, 40, 96, 160);

        let result = phase_correlate(&above, &below);

        assert!((result.peak_y - 40).abs() <= 1, "result={result:?}");
    }

    #[test]
    fn phase_correlation_preserves_horizontal_displacement() {
        let document = patterned_image(140, 220);
        let above = crop(&document, 0, 0, 112, 160);
        let below = crop(&document, 12, 40, 112, 160);

        let result = phase_correlate(&above, &below);

        assert!((result.peak_x - 12).abs() <= 1, "result={result:?}");
    }

    #[test]
    fn phase_correlation_constant_images_are_ambiguous() {
        let image = GrayImage::from_pixel(64, 64, image::Luma([128]));
        let result = phase_correlate(&image, &image);
        assert_eq!(result.peak_ratio, 1.0);
    }

    #[test]
    fn phase_correlation_keeps_spatially_distinct_local_maxima() {
        let document = patterned_image(96, 220);
        let above = crop(&document, 0, 0, 96, 160);
        let below = crop(&document, 0, 40, 96, 160);

        let result = phase_correlate_peak(&above, &below);

        assert!(!result.peaks.is_empty());
        assert_eq!((result.peaks[0].peak_y, result.peaks[0].peak_x), (40, 0));
        assert!(result.peaks.windows(2).all(|peaks| {
            peaks[0].peak_y != peaks[1].peak_y || peaks[0].peak_x != peaks[1].peak_x
        }));
    }

    #[test]
    fn phase_correlation_handles_mixed_height_without_truncating_bottom_overlap() {
        let document = patterned_image(96, 260);
        // `above` is 200px tall; `below` is only 100px tall and overlaps the
        // bottom 60 rows of `above` (y = 140..200). Truncating `above` to
        // `min(200, 100) = 100` would completely erase the overlap.
        let above = crop(&document, 0, 0, 96, 200);
        let below = crop(&document, 0, 140, 96, 100);

        let result = phase_correlate_peak(&above, &below);

        assert!((result.peak_y - 140).abs() <= 1, "result={result:?}");
        assert_eq!(result.peak_x, 0);
    }
}
