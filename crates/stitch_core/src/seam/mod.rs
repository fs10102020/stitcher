use image::{DynamicImage, GrayImage, RgbaImage};

use crate::alignment::fine_match::overlap_geometry;
use crate::types::{MaskRegion, MaskType};

pub mod dynamic_programming;

pub use dynamic_programming::{find_seam, find_seam_flat_f32, smooth_seam};

const SEAM_DIAGONAL_PENALTY: f32 = 0.75;
const SEAM_MASK_AVOIDANCE_PENALTY: f32 = 10_000.0;

/// Builds an automatic seam in the above image's local coordinate system.
/// Persisted seam paths and floating masks share this above-source-local
/// contract; callers rendering a document translate only at the final pixel
/// lookup boundary.
pub fn compute_auto_seam_path(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
) -> Vec<(f64, f64)> {
    let Some(overlap) = overlap_geometry(above, below, offset_y, offset_x) else {
        return Vec::new();
    };
    let width = overlap.width as usize;
    let height = overlap.height as usize;
    let Some(total) = width.checked_mul(height) else {
        return Vec::new();
    };
    if total == 0 {
        return Vec::new();
    }

    // Build a flat f32 cost buffer directly so DP avoids Vec<Vec<f64>> and
    // Vec<usize> memory bloat while applying a gentle central prior and
    // diagonal transition smoothness penalty.
    let mut costs = vec![0.0_f32; total];
    let center = (height.saturating_sub(1)) as f32 * 0.5;
    let scale = center.max(1.0);
    for row in 0..height {
        let position_penalty = ((row as f32 - center).abs() / scale) * 2.0;
        let row_offset = row * width;
        let above_y = overlap.above_y + row as u32;
        let below_y = overlap.below_y + row as u32;
        for column in 0..width {
            let above_x = overlap.above_x + column as u32;
            let below_x = overlap.below_x + column as u32;
            let above_value = f32::from(above.get_pixel(above_x, above_y).0[0]);
            let below_value = f32::from(below.get_pixel(below_x, below_y).0[0]);
            let intensity_difference = (above_value - below_value).abs();
            let gradient_difference = (pixel_gradient_f32(above, above_x, above_y)
                - pixel_gradient_f32(below, below_x, below_y))
            .abs();
            costs[row_offset + column] =
                0.6 * intensity_difference + 0.4 * gradient_difference + position_penalty;
        }
    }

    smooth_seam(
        &find_seam_flat_f32(&costs, width, height, SEAM_DIAGONAL_PENALTY),
        9,
    )
    .into_iter()
    .map(|(x, y)| {
        (
            x + f64::from(overlap.above_x),
            y + f64::from(overlap.above_y),
        )
    })
    .collect()
}

/// Builds an automatic seam in the above image's local coordinate system using
/// full RGB chroma + gradient cost and explicit avoidance of `FloatingControl`
/// and `Ignore` masks.
pub fn compute_auto_seam_path_rgb(
    above: &DynamicImage,
    below: &DynamicImage,
    offset_y: i32,
    offset_x: i32,
    masks: &[MaskRegion],
) -> Vec<(f64, f64)> {
    let above_rgba = above.to_rgba8();
    let below_rgba = below.to_rgba8();
    let Some(overlap) = overlap_geometry_dims(
        above_rgba.width(),
        above_rgba.height(),
        below_rgba.width(),
        below_rgba.height(),
        offset_y,
        offset_x,
    ) else {
        return Vec::new();
    };
    let width = overlap.width as usize;
    let height = overlap.height as usize;
    let Some(total) = width.checked_mul(height) else {
        return Vec::new();
    };
    if total == 0 {
        return Vec::new();
    }

    let mut costs = vec![0.0_f32; total];
    let center = (height.saturating_sub(1)) as f32 * 0.5;
    let scale = center.max(1.0);
    for row in 0..height {
        let position_penalty = ((row as f32 - center).abs() / scale) * 2.0;
        let row_offset = row * width;
        let above_y = overlap.above_y + row as u32;
        let below_y = overlap.below_y + row as u32;
        for column in 0..width {
            let above_x = overlap.above_x + column as u32;
            let below_x = overlap.below_x + column as u32;
            let a = above_rgba.get_pixel(above_x, above_y).0;
            let b = below_rgba.get_pixel(below_x, below_y).0;
            let dr = f32::from(a[0].abs_diff(b[0]));
            let dg = f32::from(a[1].abs_diff(b[1]));
            let db = f32::from(a[2].abs_diff(b[2]));
            let chroma_diff = (0.30 * dr + 0.40 * dg + 0.30 * db).max(0.5 * dr.max(dg).max(db));
            let grad_diff = (rgba_luma_gradient_f32(&above_rgba, above_x, above_y)
                - rgba_luma_gradient_f32(&below_rgba, below_x, below_y))
            .abs();
            costs[row_offset + column] = 0.6 * chroma_diff + 0.4 * grad_diff + position_penalty;
        }
    }

    // Steer automatic seams away from detected floating controls / ignore masks
    // so joins do not bisect fixed overlays when a clean route exists.
    for mask in masks {
        if !matches!(mask.mask_type, MaskType::FloatingControl | MaskType::Ignore)
            || mask.width == 0
            || mask.height == 0
        {
            continue;
        }
        let m_left = mask.x.max(overlap.above_x);
        let m_top = mask.y.max(overlap.above_y);
        let m_right = mask
            .x
            .saturating_add(mask.width)
            .min(overlap.above_x.saturating_add(overlap.width));
        let m_bottom = mask
            .y
            .saturating_add(mask.height)
            .min(overlap.above_y.saturating_add(overlap.height));
        if m_right <= m_left || m_bottom <= m_top {
            continue;
        }
        for ay in m_top..m_bottom {
            let row_offset = (ay - overlap.above_y) as usize * width;
            for ax in m_left..m_right {
                let col = (ax - overlap.above_x) as usize;
                costs[row_offset + col] += SEAM_MASK_AVOIDANCE_PENALTY;
            }
        }
    }

    smooth_seam(
        &find_seam_flat_f32(&costs, width, height, SEAM_DIAGONAL_PENALTY),
        9,
    )
    .into_iter()
    .map(|(x, y)| {
        (
            x + f64::from(overlap.above_x),
            y + f64::from(overlap.above_y),
        )
    })
    .collect()
}

fn overlap_geometry_dims(
    above_width: u32,
    above_height: u32,
    below_width: u32,
    below_height: u32,
    offset_y: i32,
    offset_x: i32,
) -> Option<crate::alignment::fine_match::OverlapGeometry> {
    let offset_x = i64::from(offset_x);
    let offset_y = i64::from(offset_y);
    let above_x = offset_x.max(0);
    let above_y = offset_y.max(0);
    let right = i64::from(above_width).min(offset_x + i64::from(below_width));
    let bottom = i64::from(above_height).min(offset_y + i64::from(below_height));
    if right <= above_x || bottom <= above_y {
        return None;
    }
    Some(crate::alignment::fine_match::OverlapGeometry {
        above_x: above_x as u32,
        above_y: above_y as u32,
        below_x: (above_x - offset_x) as u32,
        below_y: (above_y - offset_y) as u32,
        width: (right - above_x) as u32,
        height: (bottom - above_y) as u32,
    })
}

/// Compute a weighted intensity/gradient difference over the true signed
/// intersection of two images. Offsets locate `below` in `above` coordinates.
pub fn compute_difference_map(
    above: &GrayImage,
    below: &GrayImage,
    offset_y: i32,
    offset_x: i32,
) -> Vec<Vec<f64>> {
    let Some(overlap) = overlap_geometry(above, below, offset_y, offset_x) else {
        return Vec::new();
    };

    let mut difference = vec![vec![0.0; overlap.width as usize]; overlap.height as usize];
    for (row, output_row) in difference.iter_mut().enumerate() {
        let row = row as u32;
        for (column, output) in output_row.iter_mut().enumerate() {
            let column = column as u32;
            let above_x = overlap.above_x + column;
            let above_y = overlap.above_y + row;
            let below_x = overlap.below_x + column;
            let below_y = overlap.below_y + row;
            let above_value = f64::from(above.get_pixel(above_x, above_y).0[0]);
            let below_value = f64::from(below.get_pixel(below_x, below_y).0[0]);
            let intensity_difference = (above_value - below_value).abs();
            let gradient_difference = (pixel_gradient(above, above_x, above_y)
                - pixel_gradient(below, below_x, below_y))
            .abs();
            *output = 0.6 * intensity_difference + 0.4 * gradient_difference;
        }
    }
    difference
}

fn pixel_gradient(image: &GrayImage, x: u32, y: u32) -> f64 {
    if image.width() == 0 || image.height() == 0 {
        return 0.0;
    }
    let x = x.min(image.width() - 1);
    let y = y.min(image.height() - 1);
    let center = f64::from(image.get_pixel(x, y).0[0]);
    let left = if x > 0 {
        f64::from(image.get_pixel(x - 1, y).0[0])
    } else {
        center
    };
    let right = if x + 1 < image.width() {
        f64::from(image.get_pixel(x + 1, y).0[0])
    } else {
        center
    };
    let up = if y > 0 {
        f64::from(image.get_pixel(x, y - 1).0[0])
    } else {
        center
    };
    let down = if y + 1 < image.height() {
        f64::from(image.get_pixel(x, y + 1).0[0])
    } else {
        center
    };

    let horizontal = right - left;
    let vertical = down - up;
    horizontal.hypot(vertical)
}

fn pixel_gradient_f32(image: &GrayImage, x: u32, y: u32) -> f32 {
    if image.width() == 0 || image.height() == 0 {
        return 0.0;
    }
    let x = x.min(image.width() - 1);
    let y = y.min(image.height() - 1);
    let center = f32::from(image.get_pixel(x, y).0[0]);
    let left = if x > 0 {
        f32::from(image.get_pixel(x - 1, y).0[0])
    } else {
        center
    };
    let right = if x + 1 < image.width() {
        f32::from(image.get_pixel(x + 1, y).0[0])
    } else {
        center
    };
    let up = if y > 0 {
        f32::from(image.get_pixel(x, y - 1).0[0])
    } else {
        center
    };
    let down = if y + 1 < image.height() {
        f32::from(image.get_pixel(x, y + 1).0[0])
    } else {
        center
    };
    (right - left).hypot(down - up)
}

#[inline]
fn rgba_luma_601(pixel: [u8; 4]) -> f32 {
    0.299 * f32::from(pixel[0]) + 0.587 * f32::from(pixel[1]) + 0.114 * f32::from(pixel[2])
}

fn rgba_luma_gradient_f32(image: &RgbaImage, x: u32, y: u32) -> f32 {
    if image.width() == 0 || image.height() == 0 {
        return 0.0;
    }
    let x = x.min(image.width() - 1);
    let y = y.min(image.height() - 1);
    let center = rgba_luma_601(image.get_pixel(x, y).0);
    let left = if x > 0 {
        rgba_luma_601(image.get_pixel(x - 1, y).0)
    } else {
        center
    };
    let right = if x + 1 < image.width() {
        rgba_luma_601(image.get_pixel(x + 1, y).0)
    } else {
        center
    };
    let up = if y > 0 {
        rgba_luma_601(image.get_pixel(x, y - 1).0)
    } else {
        center
    };
    let down = if y + 1 < image.height() {
        rgba_luma_601(image.get_pixel(x, y + 1).0)
    } else {
        center
    };
    (right - left).hypot(down - up)
}

#[cfg(test)]
mod tests {
    use image::Luma;

    use super::*;

    #[test]
    fn difference_map_uses_signed_overlap_geometry() {
        let above = GrayImage::from_fn(100, 200, |x, y| Luma([((x + y) % 251) as u8]));
        let below = GrayImage::from_fn(100, 200, |x, y| Luma([((x + y + 50) % 251) as u8]));

        let positive = compute_difference_map(&above, &below, 50, 0);
        assert_eq!(positive.len(), 150);
        assert_eq!(positive[0].len(), 100);
        assert!(positive[1..149].iter().flatten().all(|value| *value < 1e-9));

        let negative = compute_difference_map(&below, &above, -50, 0);
        assert_eq!(negative.len(), 150);
        assert_eq!(negative[0].len(), 100);
        assert!(negative[1..149].iter().flatten().all(|value| *value < 1e-9));
    }

    #[test]
    fn difference_map_returns_empty_for_disjoint_or_empty_images() {
        assert!(
            compute_difference_map(&GrayImage::new(10, 10), &GrayImage::new(10, 10), 20, 0)
                .is_empty()
        );
        assert!(
            compute_difference_map(&GrayImage::new(0, 0), &GrayImage::new(10, 10), 0, 0).is_empty()
        );
    }

    #[test]
    fn automatic_seam_is_translated_into_above_image_coordinates() {
        let above = GrayImage::from_fn(12, 18, |x, y| Luma([((x * 13 + y * 7) % 251) as u8]));
        let below = GrayImage::from_fn(12, 18, |x, y| Luma([((x * 13 + (y + 5) * 7) % 251) as u8]));

        let seam = compute_auto_seam_path(&above, &below, 5, 0);

        assert_eq!(seam.len(), 12);
        assert!(seam
            .iter()
            .all(|(x, y)| (0.0..12.0).contains(x) && (5.0..18.0).contains(y)));
    }

    #[test]
    fn automatic_seam_returns_empty_without_an_overlap() {
        let image = GrayImage::new(20, 20);
        assert!(compute_auto_seam_path(&image, &image, 20, 0).is_empty());
    }

    #[test]
    fn rgb_auto_seam_avoids_equiluminant_chroma_mismatch_and_floating_masks() {
        // Overlap is y in 10..40 of `above` (height 30, width 24).
        // Put an equiluminant red vs green chroma mismatch across the center
        // rows 20..30 (y=25 is the center prior minimum!), so an RGB seam must
        // detour outside rows 20..30 while grayscale luma would walk straight through.
        let mut above = RgbaImage::from_pixel(24, 40, image::Rgba([80, 80, 80, 255]));
        let mut below = RgbaImage::from_pixel(24, 40, image::Rgba([80, 80, 80, 255]));
        for y in 20..30 {
            for x in 0..24 {
                above.put_pixel(x, y, image::Rgba([255, 0, 0, 255]));
                below.put_pixel(x, y - 10, image::Rgba([0, 130, 0, 255]));
            }
        }
        // Also place a floating control mask across the upper band 10..20.
        let mask = MaskRegion {
            x: 0,
            y: 10,
            width: 24,
            height: 10,
            mask_type: MaskType::FloatingControl,
        };
        let seam = compute_auto_seam_path_rgb(
            &DynamicImage::ImageRgba8(above),
            &DynamicImage::ImageRgba8(below),
            10,
            0,
            &[mask],
        );
        assert_eq!(seam.len(), 24);
        // Only the clean bottom band (30..40) avoids both the mask (10..20)
        // and the chroma mismatch (20..30).
        assert!(
            seam.iter().all(|&(_, y)| y >= 29.5),
            "RGB seam must route around both floating mask and chroma mismatch: {seam:?}"
        );
    }
}
