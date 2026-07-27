use image::GrayImage;

use crate::alignment::fine_match::overlap_geometry;

pub mod dynamic_programming;

pub use dynamic_programming::{find_seam, smooth_seam};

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
    let mut difference = compute_difference_map(above, below, offset_y, offset_x);
    if difference.is_empty() {
        return Vec::new();
    }

    // Equal-cost overlaps otherwise select the first row. A small central
    // prior keeps automatic joins away from overlap edges without masking
    // meaningful intensity and gradient evidence.
    let center = (difference.len().saturating_sub(1)) as f64 / 2.0;
    let scale = center.max(1.0);
    for (row, costs) in difference.iter_mut().enumerate() {
        let position_penalty = ((row as f64 - center).abs() / scale) * 2.0;
        for cost in costs {
            *cost += position_penalty;
        }
    }

    smooth_seam(&find_seam(&difference), 9)
        .into_iter()
        .map(|(x, y)| {
            (
                x + f64::from(overlap.above_x),
                y + f64::from(overlap.above_y),
            )
        })
        .collect()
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
}
