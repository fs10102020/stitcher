/// Find a low-cost horizontal seam through an overlap map.
///
/// The difference map is row-major (`diff_map[y][x]`). For vertical stitching
/// the seam must span left-to-right, so the result contains one `(x, y)` point
/// per column and permits at most one row of vertical movement per column.
/// Invalid (empty, ragged, or non-finite) maps return an empty seam.
pub fn find_seam(diff_map: &[Vec<f64>]) -> Vec<(f64, f64)> {
    let height = diff_map.len();
    let Some(width) = diff_map.first().map(Vec::len) else {
        return Vec::new();
    };
    if width == 0
        || diff_map
            .iter()
            .any(|row| row.len() != width || row.iter().any(|value| !value.is_finite()))
    {
        return Vec::new();
    }

    let mut previous_cost: Vec<f64> = diff_map.iter().map(|row| row[0]).collect();
    let mut current_cost = vec![0.0; height];
    // For each column and destination row, retain the previous-column row.
    let mut predecessor = vec![0usize; width.saturating_mul(height)];

    for x in 1..width {
        for y in 0..height {
            let mut best_row = y;
            let mut best_cost = previous_cost[y];
            if y > 0 && previous_cost[y - 1] < best_cost {
                best_row = y - 1;
                best_cost = previous_cost[y - 1];
            }
            if y + 1 < height && previous_cost[y + 1] < best_cost {
                best_row = y + 1;
                best_cost = previous_cost[y + 1];
            }

            current_cost[y] = diff_map[y][x] + best_cost;
            predecessor[x * height + y] = best_row;
        }
        std::mem::swap(&mut previous_cost, &mut current_cost);
    }

    let Some((best_final_row, _)) = previous_cost
        .iter()
        .enumerate()
        .min_by(|left, right| left.1.total_cmp(right.1))
    else {
        return Vec::new();
    };

    let mut seam = vec![(0.0, 0.0); width];
    let mut row = best_final_row;
    for x in (0..width).rev() {
        seam[x] = (x as f64, row as f64);
        if x > 0 {
            row = predecessor[x * height + row];
        }
    }
    seam
}

/// Smooth the vertical coordinate while retaining a left-to-right seam.
pub fn smooth_seam(seam: &[(f64, f64)], window: usize) -> Vec<(f64, f64)> {
    if seam.is_empty() {
        return Vec::new();
    }
    let half = window.max(1) / 2;
    seam.iter()
        .enumerate()
        .map(|(index, &(x, _))| {
            let start = index.saturating_sub(half);
            let end = (index + half + 1).min(seam.len());
            let average_y =
                seam[start..end].iter().map(|point| point.1).sum::<f64>() / (end - start) as f64;
            (x, average_y)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn seam_follows_a_low_cost_horizontal_path() {
        let mut difference = vec![vec![4.0; 12]; 8];
        difference[3].fill(0.0);

        let seam = find_seam(&difference);

        assert_eq!(seam.len(), 12);
        assert!(seam
            .iter()
            .enumerate()
            .all(|(x, point)| point == &(x as f64, 3.0)));
    }

    #[test]
    fn seam_is_bounded_connected_and_deterministic_for_many_maps() {
        for height in 1..12 {
            for width in 1..18 {
                let difference: Vec<Vec<f64>> = (0..height)
                    .map(|y| {
                        (0..width)
                            .map(|x| ((x * 37 + y * 19 + x * y * 3) % 101) as f64)
                            .collect()
                    })
                    .collect();
                let first = find_seam(&difference);
                let second = find_seam(&difference);
                assert_eq!(first, second);
                assert_eq!(first.len(), width);
                for (x, point) in first.iter().enumerate() {
                    assert_eq!(point.0, x as f64);
                    assert!((0.0..height as f64).contains(&point.1));
                }
                assert!(first
                    .windows(2)
                    .all(|points| (points[1].1 - points[0].1).abs() <= 1.0));
            }
        }
    }

    #[test]
    fn invalid_maps_do_not_panic_or_create_fake_seams() {
        assert!(find_seam(&[]).is_empty());
        assert!(find_seam(&[Vec::new()]).is_empty());
        assert!(find_seam(&[vec![1.0], vec![1.0, 2.0]]).is_empty());
        assert!(find_seam(&[vec![f64::NAN]]).is_empty());
    }

    #[test]
    fn smoothing_preserves_x_and_averages_y() {
        let seam = vec![(0.0, 0.0), (1.0, 6.0), (2.0, 0.0)];
        let smoothed = smooth_seam(&seam, 3);
        assert_eq!(smoothed[1], (1.0, 2.0));
        assert_eq!(smooth_seam(&seam, 0), seam);
    }
}
