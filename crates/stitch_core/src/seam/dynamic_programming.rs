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
    // Store step delta (`-1`, `0`, `+1`) as i8 (8x smaller than Vec<usize>).
    let mut predecessor = vec![0i8; width.saturating_mul(height)];

    for (x, pred_col) in predecessor.chunks_exact_mut(height).enumerate().skip(1) {
        for (y, (cur, pred)) in current_cost.iter_mut().zip(pred_col.iter_mut()).enumerate() {
            let mut best_delta = 0i8;
            let mut best_cost = previous_cost[y];
            if y > 0 && previous_cost[y - 1] < best_cost {
                best_delta = -1;
                best_cost = previous_cost[y - 1];
            }
            if y + 1 < height && previous_cost[y + 1] < best_cost {
                best_delta = 1;
                best_cost = previous_cost[y + 1];
            }

            *cur = diff_map[y][x] + best_cost;
            *pred = best_delta;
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
    for (x, slot) in seam.iter_mut().enumerate().rev() {
        *slot = (x as f64, row as f64);
        if x > 0 {
            let delta = predecessor[x * height + row];
            row = (row as isize + isize::from(delta)) as usize;
        }
    }
    seam
}

/// Find a low-cost horizontal seam through a flat row-major `f32` cost buffer
/// (`costs[y * width + x]`) with an optional `diagonal_penalty` discouraging
/// unnecessary stair-stepping across flat or noisy regions.
///
/// Uses `Vec<i8>` predecessor deltas (`-1`, `0`, `+1`) so peak DP memory is
/// bounded to ~1 byte per overlap pixel beyond the caller's cost buffer.
pub fn find_seam_flat_f32(
    costs: &[f32],
    width: usize,
    height: usize,
    diagonal_penalty: f32,
) -> Vec<(f64, f64)> {
    let Some(total) = width.checked_mul(height) else {
        return Vec::new();
    };
    if width == 0
        || height == 0
        || costs.len() != total
        || !diagonal_penalty.is_finite()
        || diagonal_penalty < 0.0
        || costs.iter().any(|value| !value.is_finite())
    {
        return Vec::new();
    }

    let mut previous_cost: Vec<f32> = (0..height).map(|y| costs[y * width]).collect();
    let mut current_cost = vec![0.0_f32; height];
    let mut predecessor = vec![0i8; total];

    for (x, pred_col) in predecessor.chunks_exact_mut(height).enumerate().skip(1) {
        for (y, (cur, pred)) in current_cost.iter_mut().zip(pred_col.iter_mut()).enumerate() {
            let mut best_delta = 0i8;
            let mut best_cost = previous_cost[y];
            if y > 0 {
                let up_cost = previous_cost[y - 1] + diagonal_penalty;
                if up_cost < best_cost {
                    best_delta = -1;
                    best_cost = up_cost;
                }
            }
            if y + 1 < height {
                let down_cost = previous_cost[y + 1] + diagonal_penalty;
                if down_cost < best_cost {
                    best_delta = 1;
                    best_cost = down_cost;
                }
            }

            *cur = costs[y * width + x] + best_cost;
            *pred = best_delta;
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
    for (x, slot) in seam.iter_mut().enumerate().rev() {
        *slot = (x as f64, row as f64);
        if x > 0 {
            let delta = predecessor[x * height + row];
            row = (row as isize + isize::from(delta)) as usize;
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

    #[test]
    fn flat_f32_seam_diagonal_penalty_discourages_unnecessary_wiggle() {
        let width = 16;
        let height = 6;
        let mut costs = vec![1.0_f32; width * height];
        // Tiny 0.2 dips alternating between row 2 and row 3 should be ignored
        // when diagonal_penalty is 0.75, yielding a straight horizontal seam.
        for x in 0..width {
            let row = if (x & 1) == 0 { 2 } else { 3 };
            costs[row * width + x] = 0.8;
        }
        let seam = find_seam_flat_f32(&costs, width, height, 0.75);
        assert_eq!(seam.len(), width);
        let first_y = seam[0].1;
        assert!(
            seam.iter()
                .all(|&(_, y)| (y - first_y).abs() < f64::EPSILON),
            "diagonal penalty must suppress micro-zigzags: {seam:?}"
        );
    }
}
