//! Deterministic, bounded-memory pure-Rust inpainting for `GenerativeRemoval`.
//!
//! Combines a Structure-Guided Telea Fast Marching Method (FMM) initialization
//! with Criminisi 7x7 exemplar patch synthesis in linear-light premultiplied
//! RGBA space. Large removal rectangles automatically drop to a 2x pyramid so
//! runtime and scratch memory remain bounded under `ByteBudgetReservation`.

use std::cmp::Ordering;
use std::collections::BinaryHeap;

use tiny_skia::{ColorU8, Pixmap, PremultipliedColorU8, Rect};

use crate::annotations::ByteBudgetReservation;
use crate::error::RenderError;

/// Context ring radius (in scaled canvas pixels) sampled around a
/// `GenerativeRemoval` rectangle.
pub(crate) const INPAINT_CONTEXT_RADIUS: u32 = 32;

const TELEA_RADIUS: i32 = 3;
const PATCH_HALF: i32 = 3;
const PYRAMID_MAX_HOLE_AXIS: usize = 160;
const MAX_SOURCE_CANDIDATES: usize = 768;
const CANCEL_CHECK_INTERVAL: usize = 256;

const STATE_KNOWN: u8 = 0;
const STATE_BAND: u8 = 1;
const STATE_INSIDE: u8 = 2;

#[derive(Debug, Clone, Copy)]
struct HeapEntry {
    dist: f32,
    index: usize,
}

impl PartialEq for HeapEntry {
    fn eq(&self, other: &Self) -> bool {
        self.index == other.index && self.dist.to_bits() == other.dist.to_bits()
    }
}

impl Eq for HeapEntry {}

impl Ord for HeapEntry {
    fn cmp(&self, other: &Self) -> Ordering {
        // Min-heap: smaller distance first, deterministic tie-break on index.
        other
            .dist
            .total_cmp(&self.dist)
            .then_with(|| other.index.cmp(&self.index))
    }
}

impl PartialOrd for HeapEntry {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

/// Fills `rect` inside `pixmap` using deterministic structure-guided Telea FMM
/// plus Criminisi 7x7 exemplar patch synthesis, honoring `opacity` in linear
/// light and strictly leaving all pixels outside `rect` unmodified.
pub(crate) fn inpaint_pixmap_region<R>(
    pixmap: &mut Pixmap,
    rect: Rect,
    opacity: f64,
    reserve_scratch: &mut R,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(), RenderError>
where
    R: FnMut(usize) -> Result<Option<ByteBudgetReservation>, RenderError>,
{
    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }
    let opacity = opacity.clamp(0.0, 1.0);
    if opacity <= 0.0 {
        return Ok(());
    }
    let width = pixmap.width();
    let height = pixmap.height();
    if width == 0 || height == 0 {
        return Ok(());
    }
    let left = (rect.left().floor() as i64).clamp(0, i64::from(width)) as u32;
    let top = (rect.top().floor() as i64).clamp(0, i64::from(height)) as u32;
    let right = (rect.right().ceil() as i64).clamp(0, i64::from(width)) as u32;
    let bottom = (rect.bottom().ceil() as i64).clamp(0, i64::from(height)) as u32;
    if left >= right || top >= bottom {
        return Ok(());
    }

    let work_left = left.saturating_sub(INPAINT_CONTEXT_RADIUS);
    let work_top = top.saturating_sub(INPAINT_CONTEXT_RADIUS);
    let work_right = right.saturating_add(INPAINT_CONTEXT_RADIUS).min(width);
    let work_bottom = bottom.saturating_add(INPAINT_CONTEXT_RADIUS).min(height);
    let cw = (work_right - work_left) as usize;
    let ch = (work_bottom - work_top) as usize;
    let hx0 = (left - work_left) as usize;
    let hx1 = (right - work_left) as usize;
    let hy0 = (top - work_top) as usize;
    let hy1 = (bottom - work_top) as usize;

    // Nothing known outside the removal box; fail open as a no-op instead of
    // synthesizing arbitrary colors from nothing.
    if hx0 == 0 && hy0 == 0 && hx1 == cw && hy1 == ch {
        return Ok(());
    }

    let pixel_count = cw
        .checked_mul(ch)
        .ok_or_else(|| RenderError::Overflow("inpaint working area overflows".into()))?;
    let bytes_per_pixel = if (hx1 - hx0).max(hy1 - hy0) > PYRAMID_MAX_HOLE_AXIS {
        44usize
    } else {
        32usize
    };
    let scratch_bytes = pixel_count
        .checked_mul(bytes_per_pixel)
        .ok_or_else(|| RenderError::Overflow("inpaint scratch estimate overflows".into()))?;
    let _reservation = reserve_scratch(scratch_bytes)?;

    let mut linear_pixels = vec![[0.0f32; 4]; pixel_count];
    let mut orig_known = vec![true; pixel_count];
    {
        let pixels = pixmap.pixels();
        for wy in 0..ch {
            let py = work_top as usize + wy;
            for wx in 0..cw {
                let px = work_left as usize + wx;
                let idx = wy * cw + wx;
                let inside_hole = wx >= hx0 && wx < hx1 && wy >= hy0 && wy < hy1;
                orig_known[idx] = !inside_hole;
                linear_pixels[idx] = premultiplied_srgb_to_linear(pixels[py * width as usize + px]);
            }
        }
    }

    let mut solution = solve_multiscale(linear_pixels, &orig_known, cw, ch, is_cancelled)?;

    apply_adaptive_boundary_feathering(
        &mut solution.pixels,
        &orig_known,
        &solution.dist,
        &solution.patch_errors,
        cw,
        ch,
    );

    let alpha_weight = opacity as f32;
    let inv_weight = 1.0 - alpha_weight;
    let dst_pixels = pixmap.pixels_mut();
    for wy in hy0..hy1 {
        let py = work_top as usize + wy;
        for wx in hx0..hx1 {
            let px = work_left as usize + wx;
            let idx = wy * cw + wx;
            let dst_idx = py * width as usize + px;
            let result = if alpha_weight >= 1.0 - f32::EPSILON {
                solution.pixels[idx]
            } else {
                let original = premultiplied_srgb_to_linear(dst_pixels[dst_idx]);
                let synthesized = solution.pixels[idx];
                let a = (original[3] * inv_weight + synthesized[3] * alpha_weight).clamp(0.0, 1.0);
                [
                    (original[0] * inv_weight + synthesized[0] * alpha_weight).clamp(0.0, a),
                    (original[1] * inv_weight + synthesized[1] * alpha_weight).clamp(0.0, a),
                    (original[2] * inv_weight + synthesized[2] * alpha_weight).clamp(0.0, a),
                    a,
                ]
            };
            dst_pixels[dst_idx] = linear_to_premultiplied_srgb(result);
        }
    }

    Ok(())
}

struct MultiscaleSolution {
    pixels: Vec<[f32; 4]>,
    dist: Vec<f32>,
    patch_errors: Vec<f32>,
}

fn solve_multiscale(
    pixels: Vec<[f32; 4]>,
    orig_known: &[bool],
    width: usize,
    height: usize,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<MultiscaleSolution, RenderError> {
    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }

    let (hx0, hy0, hx1, hy1) = hole_bounding_box(orig_known, width, height);
    let hole_w = hx1.saturating_sub(hx0);
    let hole_h = hy1.saturating_sub(hy0);
    if hole_w == 0 || hole_h == 0 {
        let len = pixels.len();
        return Ok(MultiscaleSolution {
            pixels,
            dist: vec![0.0; len],
            patch_errors: vec![0.0; len],
        });
    }

    let coarse_guide = if hole_w.max(hole_h) > PYRAMID_MAX_HOLE_AXIS && width >= 16 && height >= 16
    {
        let (cw, ch, coarse_pixels, coarse_known) =
            downsample_known_2x(&pixels, orig_known, width, height);
        let coarse = solve_multiscale(coarse_pixels, &coarse_known, cw, ch, is_cancelled)?;
        Some(upsample_bilinear(&coarse.pixels, cw, ch, width, height))
    } else {
        None
    };

    let (mut telea_buf, dist) = telea_fmm(pixels, orig_known, width, height, is_cancelled)?;

    if let Some(guide) = coarse_guide {
        // Blend coarse structural guidance into the deeper interior of large
        // holes while preserving crisp fine-scale Telea boundary continuity.
        for (((dst, &known), &d), &g) in telea_buf.iter_mut().zip(orig_known).zip(&dist).zip(&guide)
        {
            if !known {
                let blend = ((d - 2.0) / 8.0).clamp(0.0, 0.75);
                if blend > 0.0 {
                    let a = (dst[3] * (1.0 - blend) + g[3] * blend).clamp(0.0, 1.0);
                    *dst = [
                        (dst[0] * (1.0 - blend) + g[0] * blend).clamp(0.0, a),
                        (dst[1] * (1.0 - blend) + g[1] * blend).clamp(0.0, a),
                        (dst[2] * (1.0 - blend) + g[2] * blend).clamp(0.0, a),
                        a,
                    ];
                }
            }
        }
    }

    let (synthesized, patch_errors) = criminisi_exemplar_synthesis(
        telea_buf,
        orig_known,
        width,
        height,
        (hx0, hy0, hx1, hy1),
        is_cancelled,
    )?;

    Ok(MultiscaleSolution {
        pixels: synthesized,
        dist,
        patch_errors,
    })
}

fn hole_bounding_box(
    orig_known: &[bool],
    width: usize,
    height: usize,
) -> (usize, usize, usize, usize) {
    let mut min_x = width;
    let mut min_y = height;
    let mut max_x = 0usize;
    let mut max_y = 0usize;
    let mut found = false;
    for y in 0..height {
        let row = y * width;
        for x in 0..width {
            if !orig_known[row + x] {
                found = true;
                min_x = min_x.min(x);
                min_y = min_y.min(y);
                max_x = max_x.max(x + 1);
                max_y = max_y.max(y + 1);
            }
        }
    }
    if !found {
        (0, 0, 0, 0)
    } else {
        (min_x, min_y, max_x, max_y)
    }
}

fn downsample_known_2x(
    pixels: &[[f32; 4]],
    orig_known: &[bool],
    width: usize,
    height: usize,
) -> (usize, usize, Vec<[f32; 4]>, Vec<bool>) {
    let cw = width.div_ceil(2);
    let ch = height.div_ceil(2);
    let mut out_pixels = vec![[0.0f32; 4]; cw * ch];
    let mut out_known = vec![false; cw * ch];

    for cy in 0..ch {
        for cx in 0..cw {
            let mut sum = [0.0f32; 4];
            let mut known_count = 0usize;
            for dy in 0..2 {
                let sy = cy * 2 + dy;
                if sy >= height {
                    continue;
                }
                for dx in 0..2 {
                    let sx = cx * 2 + dx;
                    if sx >= width {
                        continue;
                    }
                    let idx = sy * width + sx;
                    if orig_known[idx] {
                        for (dst, &src) in sum.iter_mut().zip(&pixels[idx]) {
                            *dst += src;
                        }
                        known_count += 1;
                    }
                }
            }
            let out_idx = cy * cw + cx;
            if known_count > 0 {
                let inv = 1.0 / known_count as f32;
                let a = (sum[3] * inv).clamp(0.0, 1.0);
                out_pixels[out_idx] = [
                    (sum[0] * inv).clamp(0.0, a),
                    (sum[1] * inv).clamp(0.0, a),
                    (sum[2] * inv).clamp(0.0, a),
                    a,
                ];
                out_known[out_idx] = true;
            }
        }
    }
    (cw, ch, out_pixels, out_known)
}

fn upsample_bilinear(
    coarse: &[[f32; 4]],
    cw: usize,
    ch: usize,
    width: usize,
    height: usize,
) -> Vec<[f32; 4]> {
    let mut out = vec![[0.0f32; 4]; width * height];
    let scale_x = cw as f32 / width.max(1) as f32;
    let scale_y = ch as f32 / height.max(1) as f32;

    for y in 0..height {
        let fy = ((y as f32 + 0.5) * scale_y - 0.5).clamp(0.0, (ch - 1) as f32);
        let y0 = fy.floor() as usize;
        let y1 = (y0 + 1).min(ch - 1);
        let wy = fy - y0 as f32;

        for x in 0..width {
            let fx = ((x as f32 + 0.5) * scale_x - 0.5).clamp(0.0, (cw - 1) as f32);
            let x0 = fx.floor() as usize;
            let x1 = (x0 + 1).min(cw - 1);
            let wx = fx - x0 as f32;

            let c00 = coarse[y0 * cw + x0];
            let c10 = coarse[y0 * cw + x1];
            let c01 = coarse[y1 * cw + x0];
            let c11 = coarse[y1 * cw + x1];

            let mut pixel = [0.0f32; 4];
            for channel in 0..4 {
                let top = c00[channel] * (1.0 - wx) + c10[channel] * wx;
                let bottom = c01[channel] * (1.0 - wx) + c11[channel] * wx;
                pixel[channel] = top * (1.0 - wy) + bottom * wy;
            }
            let a = pixel[3].clamp(0.0, 1.0);
            out[y * width + x] = [
                pixel[0].clamp(0.0, a),
                pixel[1].clamp(0.0, a),
                pixel[2].clamp(0.0, a),
                a,
            ];
        }
    }
    out
}

/// Structure-guided Telea Fast Marching Method (Telea 2004).
fn telea_fmm(
    mut out: Vec<[f32; 4]>,
    orig_known: &[bool],
    width: usize,
    height: usize,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(Vec<[f32; 4]>, Vec<f32>), RenderError> {
    let len = width * height;
    let mut state = vec![STATE_INSIDE; len];
    let mut dist = vec![f32::INFINITY; len];
    let mut heap = BinaryHeap::new();

    for ((&known, pixel_state), pixel_dist) in orig_known.iter().zip(&mut state).zip(&mut dist) {
        if known {
            *pixel_state = STATE_KNOWN;
            *pixel_dist = 0.0;
        }
    }

    // Seed narrow band with hole pixels 4-adjacent to known pixels.
    for y in 0..height {
        for x in 0..width {
            let idx = y * width + x;
            if state[idx] != STATE_INSIDE {
                continue;
            }
            let touches_known = (x > 0 && state[idx - 1] == STATE_KNOWN)
                || (x + 1 < width && state[idx + 1] == STATE_KNOWN)
                || (y > 0 && state[idx - width] == STATE_KNOWN)
                || (y + 1 < height && state[idx + width] == STATE_KNOWN);
            if touches_known {
                let d = solve_eikonal(x, y, width, height, &state, &dist);
                dist[idx] = d;
                state[idx] = STATE_BAND;
                heap.push(HeapEntry {
                    dist: d,
                    index: idx,
                });
            }
        }
    }

    let mut processed = 0usize;
    while let Some(entry) = heap.pop() {
        let idx = entry.index;
        if state[idx] == STATE_KNOWN || entry.dist > dist[idx] + 1e-5 {
            continue;
        }
        processed += 1;
        if processed.is_multiple_of(CANCEL_CHECK_INTERVAL) && is_cancelled() {
            return Err(RenderError::Cancelled);
        }

        let x = idx % width;
        let y = idx / width;
        out[idx] = telea_inpaint_pixel(x, y, width, height, &state, &dist, &out);
        state[idx] = STATE_KNOWN;

        let neighbors = [
            x.checked_sub(1).map(|nx| (nx, y)),
            (x + 1 < width).then_some((x + 1, y)),
            y.checked_sub(1).map(|ny| (x, ny)),
            (y + 1 < height).then_some((x, y + 1)),
        ];
        for neighbor in neighbors.into_iter().flatten() {
            let (nx, ny) = neighbor;
            let nidx = ny * width + nx;
            if state[nidx] == STATE_KNOWN {
                continue;
            }
            let new_d = solve_eikonal(nx, ny, width, height, &state, &dist);
            if new_d < dist[nidx] {
                dist[nidx] = new_d;
                state[nidx] = STATE_BAND;
                heap.push(HeapEntry {
                    dist: new_d,
                    index: nidx,
                });
            }
        }
    }

    Ok((out, dist))
}

fn solve_eikonal(
    x: usize,
    y: usize,
    width: usize,
    height: usize,
    state: &[u8],
    dist: &[f32],
) -> f32 {
    let idx = y * width + x;
    let tx_left = if x > 0 && state[idx - 1] == STATE_KNOWN {
        dist[idx - 1]
    } else {
        f32::INFINITY
    };
    let tx_right = if x + 1 < width && state[idx + 1] == STATE_KNOWN {
        dist[idx + 1]
    } else {
        f32::INFINITY
    };
    let ty_up = if y > 0 && state[idx - width] == STATE_KNOWN {
        dist[idx - width]
    } else {
        f32::INFINITY
    };
    let ty_down = if y + 1 < height && state[idx + width] == STATE_KNOWN {
        dist[idx + width]
    } else {
        f32::INFINITY
    };

    let tx = tx_left.min(tx_right);
    let ty = ty_up.min(ty_down);

    if tx.is_infinite() && ty.is_infinite() {
        return f32::INFINITY;
    }
    if tx.is_infinite() {
        return ty + 1.0;
    }
    if ty.is_infinite() {
        return tx + 1.0;
    }
    if (tx - ty).abs() >= 1.0 {
        return tx.min(ty) + 1.0;
    }
    0.5 * (tx + ty + (2.0 - (tx - ty) * (tx - ty)).max(0.0).sqrt())
}

fn telea_inpaint_pixel(
    px: usize,
    py: usize,
    width: usize,
    height: usize,
    state: &[u8],
    dist: &[f32],
    img: &[[f32; 4]],
) -> [f32; 4] {
    let pidx = py * width + px;
    let t_p = dist[pidx];
    let (grad_tx, grad_ty) = distance_gradient(px, py, width, height, state, dist);

    let y_start = (py as i32 - TELEA_RADIUS).max(0) as usize;
    let y_end = (py as i32 + TELEA_RADIUS + 1).min(height as i32) as usize;
    let x_start = (px as i32 - TELEA_RADIUS).max(0) as usize;
    let x_end = (px as i32 + TELEA_RADIUS + 1).min(width as i32) as usize;

    let mut weighted_sum = [0.0f32; 4];
    let mut weight_total = 0.0f32;

    for qy in y_start..y_end {
        for qx in x_start..x_end {
            if qx == px && qy == py {
                continue;
            }
            let qidx = qy * width + qx;
            if state[qidx] != STATE_KNOWN {
                continue;
            }
            let rx = px as f32 - qx as f32;
            let ry = py as f32 - qy as f32;
            let dist_sq = rx * rx + ry * ry;
            let len = dist_sq.sqrt();
            let dir = ((rx * grad_tx + ry * grad_ty).abs() / len).max(1e-3);
            let dst = 1.0 / dist_sq;
            let lev = 1.0 / (1.0 + (t_p - dist[qidx]).abs());
            let weight = dir * dst * lev;

            let q_pixel = img[qidx];
            let (gx, gy) = known_image_gradient(qx, qy, width, height, state, img);
            for channel in 0..4 {
                let delta = (gx[channel] * rx + gy[channel] * ry).clamp(-0.25, 0.25);
                let estimate = (q_pixel[channel] + delta).clamp(0.0, 1.0);
                weighted_sum[channel] += weight * estimate;
            }
            weight_total += weight;
        }
    }

    if weight_total <= 1e-12 {
        return img[pidx];
    }
    let inv = 1.0 / weight_total;
    let a = (weighted_sum[3] * inv).clamp(0.0, 1.0);
    [
        (weighted_sum[0] * inv).clamp(0.0, a),
        (weighted_sum[1] * inv).clamp(0.0, a),
        (weighted_sum[2] * inv).clamp(0.0, a),
        a,
    ]
}

fn distance_gradient(
    x: usize,
    y: usize,
    width: usize,
    height: usize,
    state: &[u8],
    dist: &[f32],
) -> (f32, f32) {
    let idx = y * width + x;
    let center = dist[idx];
    let left_known = x > 0 && state[idx - 1] == STATE_KNOWN;
    let right_known = x + 1 < width && state[idx + 1] == STATE_KNOWN;
    let gx = match (left_known, right_known) {
        (true, true) => 0.5 * (dist[idx + 1] - dist[idx - 1]),
        (true, false) => center - dist[idx - 1],
        (false, true) => dist[idx + 1] - center,
        (false, false) => 0.0,
    };

    let up_known = y > 0 && state[idx - width] == STATE_KNOWN;
    let down_known = y + 1 < height && state[idx + width] == STATE_KNOWN;
    let gy = match (up_known, down_known) {
        (true, true) => 0.5 * (dist[idx + width] - dist[idx - width]),
        (true, false) => center - dist[idx - width],
        (false, true) => dist[idx + width] - center,
        (false, false) => 0.0,
    };
    (gx, gy)
}

fn known_image_gradient(
    x: usize,
    y: usize,
    width: usize,
    height: usize,
    state: &[u8],
    img: &[[f32; 4]],
) -> ([f32; 4], [f32; 4]) {
    let idx = y * width + x;
    let left_known = x > 0 && state[idx - 1] == STATE_KNOWN;
    let right_known = x + 1 < width && state[idx + 1] == STATE_KNOWN;
    let up_known = y > 0 && state[idx - width] == STATE_KNOWN;
    let down_known = y + 1 < height && state[idx + width] == STATE_KNOWN;

    let mut gx = [0.0f32; 4];
    let mut gy = [0.0f32; 4];
    if left_known && right_known {
        for channel in 0..4 {
            let dl = img[idx][channel] - img[idx - 1][channel];
            let dr = img[idx + 1][channel] - img[idx][channel];
            // Minmod limiter avoids ringing across sharp edges while remaining
            // exact on smooth linear gradients.
            gx[channel] = minmod(dl, dr);
        }
    }
    if up_known && down_known {
        for channel in 0..4 {
            let du = img[idx][channel] - img[idx - width][channel];
            let dd = img[idx + width][channel] - img[idx][channel];
            gy[channel] = minmod(du, dd);
        }
    }
    (gx, gy)
}

fn minmod(a: f32, b: f32) -> f32 {
    if a * b <= 0.0 {
        0.0
    } else if a.abs() < b.abs() {
        a
    } else {
        b
    }
}

/// Criminisi structure-guided 7x7 exemplar patch synthesis, with Telea FMM
/// guidance and smooth fallback when no closely matching exemplar exists in
/// the surrounding ring.
///
/// `buf` enters holding the original known pixels on `orig_known` and the
/// Telea FMM guidance inside `!orig_known`; since known pixels are never
/// overwritten and unknown pixels are read as guidance only while `!filled`,
/// synthesis operates in-place without duplicating the working buffer.
fn criminisi_exemplar_synthesis(
    mut buf: Vec<[f32; 4]>,
    orig_known: &[bool],
    width: usize,
    height: usize,
    hole_box: (usize, usize, usize, usize),
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<(Vec<[f32; 4]>, Vec<f32>), RenderError> {
    let len = width * height;
    if width < (PATCH_HALF as usize * 2 + 1) || height < (PATCH_HALF as usize * 2 + 1) {
        return Ok((buf, vec![0.0; len]));
    }

    // Fast path for flat/solid context rings where Telea is already exact.
    if known_context_is_uniform(&buf, orig_known) {
        return Ok((buf, vec![0.0; len]));
    }

    let source_candidates = collect_source_patch_centers(orig_known, width, height, hole_box);
    if source_candidates.is_empty() {
        return Ok((buf, vec![0.0; len]));
    }

    let mut filled = orig_known.to_vec();
    let mut confidence: Vec<f32> = orig_known
        .iter()
        .map(|&known| if known { 1.0 } else { 0.0 })
        .collect();
    let mut patch_errors = vec![0.0f32; len];
    let mut remaining_hole = filled.iter().filter(|&&is_filled| !is_filled).count();

    while remaining_hole > 0 {
        if is_cancelled() {
            return Err(RenderError::Cancelled);
        }

        let Some((best_px, best_py, best_conf)) = select_highest_priority_front_pixel(
            &filled,
            &confidence,
            &buf,
            width,
            height,
            hole_box,
        ) else {
            break;
        };

        let (best_qx, best_qy, best_known_rms) = find_best_exemplar_patch(
            best_px,
            best_py,
            &source_candidates,
            orig_known,
            &buf,
            &filled,
            width,
            height,
        );

        // Smoothly transition to Telea FMM when no exemplar in the context ring
        // matches the local boundary (e.g., steep monotonic gradients).
        let patch_weight = if best_known_rms <= 0.03 {
            1.0f32
        } else if best_known_rms >= 0.14 {
            0.0f32
        } else {
            let t = (0.14 - best_known_rms) / 0.11;
            t * t * (3.0 - 2.0 * t)
        };

        for dy in -PATCH_HALF..=PATCH_HALF {
            let ty = best_py as i32 + dy;
            if ty < 0 || ty >= height as i32 {
                continue;
            }
            let sy = (best_qy as i32 + dy) as usize;
            for dx in -PATCH_HALF..=PATCH_HALF {
                let tx = best_px as i32 + dx;
                if tx < 0 || tx >= width as i32 {
                    continue;
                }
                let tidx = ty as usize * width + tx as usize;
                if filled[tidx] {
                    continue;
                }
                let sx = (best_qx as i32 + dx) as usize;
                let src = buf[sy * width + sx];
                let guide = buf[tidx];
                let a = (patch_weight * src[3] + (1.0 - patch_weight) * guide[3]).clamp(0.0, 1.0);
                buf[tidx] = [
                    (patch_weight * src[0] + (1.0 - patch_weight) * guide[0]).clamp(0.0, a),
                    (patch_weight * src[1] + (1.0 - patch_weight) * guide[1]).clamp(0.0, a),
                    (patch_weight * src[2] + (1.0 - patch_weight) * guide[2]).clamp(0.0, a),
                    a,
                ];
                filled[tidx] = true;
                confidence[tidx] = best_conf;
                patch_errors[tidx] = best_known_rms;
                remaining_hole = remaining_hole.saturating_sub(1);
            }
        }
    }

    Ok((buf, patch_errors))
}

fn known_context_is_uniform(pixels: &[[f32; 4]], orig_known: &[bool]) -> bool {
    let mut min_c = [f32::INFINITY; 4];
    let mut max_c = [f32::NEG_INFINITY; 4];
    let mut any = false;
    for (&pixel, &known) in pixels.iter().zip(orig_known) {
        if !known {
            continue;
        }
        any = true;
        for channel in 0..4 {
            min_c[channel] = min_c[channel].min(pixel[channel]);
            max_c[channel] = max_c[channel].max(pixel[channel]);
        }
    }
    if !any {
        return true;
    }
    (0..4).all(|channel| (max_c[channel] - min_c[channel]) <= 1e-4)
}

fn collect_source_patch_centers(
    orig_known: &[bool],
    width: usize,
    height: usize,
    hole_box: (usize, usize, usize, usize),
) -> Vec<(usize, usize)> {
    let half = PATCH_HALF as usize;
    let (hx0, hy0, hx1, hy1) = hole_box;
    // Build summed-area table of unknown pixels so each 7x7 patch validity
    // check runs in O(1).
    let sat_w = width + 1;
    let mut unknown_sat = vec![0u32; sat_w * (height + 1)];
    for y in 0..height {
        let mut row_sum = 0u32;
        for x in 0..width {
            if !orig_known[y * width + x] {
                row_sum += 1;
            }
            unknown_sat[(y + 1) * sat_w + (x + 1)] = unknown_sat[y * sat_w + (x + 1)] + row_sum;
        }
    }

    // Keep dense (stride-1) candidates in an inner band near the hole so
    // periodic textures and edges never lose phase alignment under subsampling.
    const INNER_BAND: usize = 12;
    let inner_x0 = hx0.saturating_sub(INNER_BAND + half);
    let inner_y0 = hy0.saturating_sub(INNER_BAND + half);
    let inner_x1 = hx1.saturating_add(INNER_BAND + half);
    let inner_y1 = hy1.saturating_add(INNER_BAND + half);

    let mut near_valid = Vec::new();
    let mut far_valid = Vec::new();
    for y in half..(height - half) {
        for x in half..(width - half) {
            let x0 = x - half;
            let y0 = y - half;
            let x1 = x + half + 1;
            let y1 = y + half + 1;
            let unknowns = unknown_sat[y1 * sat_w + x1] + unknown_sat[y0 * sat_w + x0]
                - unknown_sat[y0 * sat_w + x1]
                - unknown_sat[y1 * sat_w + x0];
            if unknowns == 0 {
                if x >= inner_x0 && x < inner_x1 && y >= inner_y0 && y < inner_y1 {
                    near_valid.push((x, y));
                } else {
                    far_valid.push((x, y));
                }
            }
        }
    }

    if near_valid.len() + far_valid.len() <= MAX_SOURCE_CANDIDATES {
        near_valid.extend(far_valid);
        return near_valid;
    }

    let near_budget = MAX_SOURCE_CANDIDATES * 3 / 4;
    let mut selected = if near_valid.len() <= near_budget {
        near_valid
    } else {
        let stride = near_valid.len().div_ceil(near_budget);
        near_valid.into_iter().step_by(stride).collect()
    };
    let remaining = MAX_SOURCE_CANDIDATES.saturating_sub(selected.len());
    if remaining > 0 && !far_valid.is_empty() {
        let stride = far_valid.len().div_ceil(remaining);
        selected.extend(far_valid.into_iter().step_by(stride).take(remaining));
    }
    selected
}

fn select_highest_priority_front_pixel(
    filled: &[bool],
    confidence: &[f32],
    buf: &[[f32; 4]],
    width: usize,
    height: usize,
    hole_box: (usize, usize, usize, usize),
) -> Option<(usize, usize, f32)> {
    let (hx0, hy0, hx1, hy1) = hole_box;
    let mut best: Option<(usize, usize, f32, f32)> = None;

    for y in hy0..hy1 {
        let row = y * width;
        for x in hx0..hx1 {
            let idx = row + x;
            if filled[idx] {
                continue;
            }
            let on_front = (x > 0 && filled[idx - 1])
                || (x + 1 < width && filled[idx + 1])
                || (y > 0 && filled[idx - width])
                || (y + 1 < height && filled[idx + width]);
            if !on_front {
                continue;
            }

            let c_p = patch_confidence(x, y, confidence, width, height);
            let (nx, ny) = front_normal(x, y, filled, width, height);
            let (iso_x, iso_y) = strongest_isophote(x, y, filled, buf, width, height);
            let data = (iso_x * nx + iso_y * ny).abs() + 0.001;
            let priority = c_p * data;

            let replace = match best {
                None => true,
                Some((_, _, _, best_priority)) => priority > best_priority,
            };
            if replace {
                best = Some((x, y, c_p, priority));
            }
        }
    }

    best.map(|(x, y, c_p, _)| (x, y, c_p))
}

fn patch_confidence(px: usize, py: usize, confidence: &[f32], width: usize, height: usize) -> f32 {
    let y0 = (py as i32 - PATCH_HALF).max(0) as usize;
    let y1 = (py as i32 + PATCH_HALF + 1).min(height as i32) as usize;
    let x0 = (px as i32 - PATCH_HALF).max(0) as usize;
    let x1 = (px as i32 + PATCH_HALF + 1).min(width as i32) as usize;
    let mut sum = 0.0f32;
    let mut count = 0usize;
    for y in y0..y1 {
        let row = y * width;
        for x in x0..x1 {
            sum += confidence[row + x];
            count += 1;
        }
    }
    if count == 0 {
        0.0
    } else {
        sum / count as f32
    }
}

fn front_normal(x: usize, y: usize, filled: &[bool], width: usize, height: usize) -> (f32, f32) {
    let sample = |sx: i32, sy: i32| -> f32 {
        let cx = sx.clamp(0, (width - 1) as i32) as usize;
        let cy = sy.clamp(0, (height - 1) as i32) as usize;
        if filled[cy * width + cx] {
            1.0
        } else {
            0.0
        }
    };
    let ix = x as i32;
    let iy = y as i32;
    let gx = -sample(ix - 1, iy - 1) + sample(ix + 1, iy - 1) - 2.0 * sample(ix - 1, iy)
        + 2.0 * sample(ix + 1, iy)
        - sample(ix - 1, iy + 1)
        + sample(ix + 1, iy + 1);
    let gy = -sample(ix - 1, iy - 1) - 2.0 * sample(ix, iy - 1) - sample(ix + 1, iy - 1)
        + sample(ix - 1, iy + 1)
        + 2.0 * sample(ix, iy + 1)
        + sample(ix + 1, iy + 1);
    let mag = (gx * gx + gy * gy).sqrt();
    if mag <= 1e-6 {
        (0.0, 0.0)
    } else {
        (gx / mag, gy / mag)
    }
}

fn strongest_isophote(
    px: usize,
    py: usize,
    filled: &[bool],
    buf: &[[f32; 4]],
    width: usize,
    height: usize,
) -> (f32, f32) {
    let y0 = py.saturating_sub(1);
    let y1 = (py + 2).min(height);
    let x0 = px.saturating_sub(1);
    let x1 = (px + 2).min(width);
    let mut best_mag_sq = -1.0f32;
    let mut best_iso = (0.0f32, 0.0f32);

    let luma = |sx: i32, sy: i32| -> f32 {
        let cx = sx.clamp(0, (width - 1) as i32) as usize;
        let cy = sy.clamp(0, (height - 1) as i32) as usize;
        let p = buf[cy * width + cx];
        0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2]
    };

    for y in y0..y1 {
        for x in x0..x1 {
            if !filled[y * width + x] {
                continue;
            }
            let ix = x as i32;
            let iy = y as i32;
            let gx = luma(ix + 1, iy) - luma(ix - 1, iy);
            let gy = luma(ix, iy + 1) - luma(ix, iy - 1);
            let mag_sq = gx * gx + gy * gy;
            if mag_sq > best_mag_sq {
                best_mag_sq = mag_sq;
                best_iso = (-gy, gx);
            }
        }
    }
    best_iso
}

#[expect(
    clippy::too_many_arguments,
    reason = "patch matching keeps source, guide, and mask arrays explicit without extra allocations"
)]
fn find_best_exemplar_patch(
    px: usize,
    py: usize,
    candidates: &[(usize, usize)],
    orig_known: &[bool],
    buf: &[[f32; 4]],
    filled: &[bool],
    width: usize,
    height: usize,
) -> (usize, usize, f32) {
    let mut best_q = candidates[0];
    let mut best_cost = f32::INFINITY;
    let mut best_known_mse = f32::INFINITY;

    for &(qx, qy) in candidates {
        let mut known_ssd = 0.0f32;
        let mut known_w = 0.0f32;
        let mut prior_ssd = 0.0f32;
        let mut prior_w = 0.0f32;

        for dy in -PATCH_HALF..=PATCH_HALF {
            let ty = py as i32 + dy;
            if ty < 0 || ty >= height as i32 {
                continue;
            }
            let sy = (qy as i32 + dy) as usize;
            let t_row = ty as usize * width;
            let s_row = sy * width;
            for dx in -PATCH_HALF..=PATCH_HALF {
                let tx = px as i32 + dx;
                if tx < 0 || tx >= width as i32 {
                    continue;
                }
                let tidx = t_row + tx as usize;
                let sidx = s_row + (qx as i32 + dx) as usize;
                let sp = buf[sidx];
                let tp = buf[tidx];
                if filled[tidx] {
                    let w = if orig_known[tidx] { 1.5f32 } else { 1.0f32 };
                    known_ssd += w * rgba_dist_sq(sp, tp);
                    known_w += w;
                } else {
                    prior_ssd += 0.12 * rgba_dist_sq(sp, tp);
                    prior_w += 0.12;
                }
            }
        }

        let total_w = (known_w + prior_w).max(1e-6);
        let cost = (known_ssd + prior_ssd) / total_w;
        if cost < best_cost {
            best_cost = cost;
            best_q = (qx, qy);
            best_known_mse = known_ssd / known_w.max(1e-6);
        }
    }

    (best_q.0, best_q.1, (best_known_mse / 4.0).max(0.0).sqrt())
}

fn rgba_dist_sq(a: [f32; 4], b: [f32; 4]) -> f32 {
    let d0 = a[0] - b[0];
    let d1 = a[1] - b[1];
    let d2 = a[2] - b[2];
    let d3 = a[3] - b[3];
    d0 * d0 + d1 * d1 + d2 * d2 + d3 * d3
}

/// Applies subtle 2-pixel linear-light boundary feathering strictly inside the
/// hole when exemplar synthesis left a non-zero boundary mismatch. Exact
/// matches (solid, sharp edge, periodic texture) retain zero blur.
fn apply_adaptive_boundary_feathering(
    buf: &mut [[f32; 4]],
    orig_known: &[bool],
    dist: &[f32],
    patch_errors: &[f32],
    width: usize,
    height: usize,
) {
    let mut updates = Vec::new();
    for y in 0..height {
        for x in 0..width {
            let idx = y * width + x;
            if orig_known[idx] || dist[idx] > 2.1 || patch_errors[idx] <= 0.008 {
                continue;
            }
            let mut sum = [0.0f32; 4];
            let mut count = 0.0f32;
            for (nx, ny) in [
                x.checked_sub(1).map(|nx| (nx, y)),
                (x + 1 < width).then_some((x + 1, y)),
                y.checked_sub(1).map(|ny| (x, ny)),
                (y + 1 < height).then_some((x, y + 1)),
            ]
            .into_iter()
            .flatten()
            {
                let nidx = ny * width + nx;
                let w = if orig_known[nidx] { 2.0f32 } else { 1.0f32 };
                for (dst, &src) in sum.iter_mut().zip(&buf[nidx]) {
                    *dst += src * w;
                }
                count += w;
            }
            if count <= 0.0 {
                continue;
            }
            let falloff = (1.0 - (dist[idx] - 1.0).max(0.0) / 2.0).clamp(0.0, 1.0);
            let strength = (patch_errors[idx] * 2.5).min(0.35) * falloff;
            let inv_count = 1.0 / count;
            let a =
                (buf[idx][3] * (1.0 - strength) + (sum[3] * inv_count) * strength).clamp(0.0, 1.0);
            let blended = [
                (buf[idx][0] * (1.0 - strength) + (sum[0] * inv_count) * strength).clamp(0.0, a),
                (buf[idx][1] * (1.0 - strength) + (sum[1] * inv_count) * strength).clamp(0.0, a),
                (buf[idx][2] * (1.0 - strength) + (sum[2] * inv_count) * strength).clamp(0.0, a),
                a,
            ];
            updates.push((idx, blended));
        }
    }
    for (idx, pixel) in updates {
        buf[idx] = pixel;
    }
}

fn premultiplied_srgb_to_linear(pixel: PremultipliedColorU8) -> [f32; 4] {
    let straight = pixel.demultiply();
    let alpha = f64::from(straight.alpha()) / 255.0;
    [
        (stitch_formats::srgb_to_linear(straight.red()) * alpha) as f32,
        (stitch_formats::srgb_to_linear(straight.green()) * alpha) as f32,
        (stitch_formats::srgb_to_linear(straight.blue()) * alpha) as f32,
        alpha as f32,
    ]
}

fn linear_to_premultiplied_srgb(pixel: [f32; 4]) -> PremultipliedColorU8 {
    let alpha = f64::from(pixel[3].clamp(0.0, 1.0));
    let alpha_u8 = (alpha * 255.0).round().clamp(0.0, 255.0) as u8;
    if alpha_u8 == 0 {
        return PremultipliedColorU8::TRANSPARENT;
    }
    let inv_alpha = 1.0 / alpha;
    let r = stitch_formats::linear_to_srgb((f64::from(pixel[0]) * inv_alpha).clamp(0.0, 1.0));
    let g = stitch_formats::linear_to_srgb((f64::from(pixel[1]) * inv_alpha).clamp(0.0, 1.0));
    let b = stitch_formats::linear_to_srgb((f64::from(pixel[2]) * inv_alpha).clamp(0.0, 1.0));
    ColorU8::from_rgba(r, g, b, alpha_u8).premultiply()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::annotations::AnnotationAssetCache;

    fn make_pixmap(width: u32, height: u32, mut f: impl FnMut(u32, u32) -> [u8; 4]) -> Pixmap {
        let mut pixmap = Pixmap::new(width, height).expect("pixmap");
        for y in 0..height {
            for x in 0..width {
                let c = f(x, y);
                pixmap.pixels_mut()[(y * width + x) as usize] =
                    ColorU8::from_rgba(c[0], c[1], c[2], c[3]).premultiply();
            }
        }
        pixmap
    }

    fn pixel_rgba(pixmap: &Pixmap, x: u32, y: u32) -> [u8; 4] {
        let c = pixmap.pixels()[(y * pixmap.width() + x) as usize].demultiply();
        [c.red(), c.green(), c.blue(), c.alpha()]
    }

    #[test]
    fn inpaint_recovers_solid_and_linear_gradient_cleanly() {
        let mut solid = make_pixmap(48, 48, |x, y| {
            if (16..32).contains(&x) && (16..32).contains(&y) {
                [255, 0, 255, 255]
            } else {
                [42, 110, 184, 255]
            }
        });
        let rect = Rect::from_xywh(16.0, 16.0, 16.0, 16.0).unwrap();
        let mut cache = AnnotationAssetCache::default();
        inpaint_pixmap_region(
            &mut solid,
            rect,
            1.0,
            &mut |bytes| cache.reserve_scratch(bytes),
            &mut || false,
        )
        .expect("solid inpaint");

        for y in 16..32 {
            for x in 16..32 {
                assert_eq!(pixel_rgba(&solid, x, y), [42, 110, 184, 255]);
            }
        }

        // Smooth vertical linear gradient with corrupt magenta block inside.
        let mut gradient = make_pixmap(48, 48, |x, y| {
            if (16..32).contains(&x) && (16..32).contains(&y) {
                [255, 0, 255, 255]
            } else {
                let v = ((y * 200) / 47 + 20) as u8;
                [v, v, v, 255]
            }
        });
        inpaint_pixmap_region(
            &mut gradient,
            rect,
            1.0,
            &mut |bytes| cache.reserve_scratch(bytes),
            &mut || false,
        )
        .expect("gradient inpaint");

        let mut max_err = 0u8;
        for y in 16..32 {
            let expected = ((y * 200) / 47 + 20) as u8;
            for x in 16..32 {
                max_err = max_err.max(pixel_rgba(&gradient, x, y)[0].abs_diff(expected));
            }
        }
        assert!(
            max_err <= 8,
            "gradient recovery drifted by {max_err} levels"
        );
    }

    #[test]
    fn inpaint_continues_sharp_vertical_edge_and_preserves_outside_pixels() {
        let original = make_pixmap(64, 64, |x, y| {
            if (22..42).contains(&x) && (22..42).contains(&y) {
                [20, 220, 40, 255]
            } else if x < 32 {
                [24, 30, 40, 255]
            } else {
                [235, 240, 248, 255]
            }
        });
        let mut result = original.clone();
        let rect = Rect::from_xywh(22.0, 22.0, 20.0, 20.0).unwrap();
        let mut cache = AnnotationAssetCache::default();
        inpaint_pixmap_region(
            &mut result,
            rect,
            1.0,
            &mut |bytes| cache.reserve_scratch(bytes),
            &mut || false,
        )
        .expect("edge inpaint");

        // Outside pixels must remain bit-for-bit identical.
        for y in 0..64 {
            for x in 0..64 {
                if !((22..42).contains(&x) && (22..42).contains(&y)) {
                    assert_eq!(pixel_rgba(&result, x, y), pixel_rgba(&original, x, y));
                }
            }
        }
        // Left side of hole stays dark, right side stays bright.
        assert!(pixel_rgba(&result, 26, 32)[0] < 50);
        assert!(pixel_rgba(&result, 37, 32)[0] > 210);
    }

    #[test]
    fn inpaint_recovers_checkerboard_texture_and_respects_cancellation_and_budget() {
        let mut checker = make_pixmap(64, 64, |x, y| {
            if (24..40).contains(&x) && (24..40).contains(&y) {
                [255, 0, 0, 255]
            } else if ((x / 4) + (y / 4)).is_multiple_of(2) {
                [30, 30, 30, 255]
            } else {
                [225, 225, 225, 255]
            }
        });
        let rect = Rect::from_xywh(24.0, 24.0, 16.0, 16.0).unwrap();
        let mut cache = AnnotationAssetCache::default();
        inpaint_pixmap_region(
            &mut checker,
            rect,
            1.0,
            &mut |bytes| cache.reserve_scratch(bytes),
            &mut || false,
        )
        .expect("checker inpaint");

        // Verify red corrupt object is completely gone and checker contrast exists.
        let mut dark = 0usize;
        let mut light = 0usize;
        for y in 24..40 {
            for x in 24..40 {
                let p = pixel_rgba(&checker, x, y);
                assert!(
                    p[0].abs_diff(p[1]) <= 10,
                    "red corruption leaked at ({x},{y}): {p:?}"
                );
                if p[0] < 80 {
                    dark += 1;
                } else if p[0] > 180 {
                    light += 1;
                }
            }
        }
        assert!(
            dark >= 80 && light >= 80,
            "expected balanced checkerboard recovery, got dark={dark} light={light}"
        );

        let err = inpaint_pixmap_region(
            &mut checker,
            rect,
            1.0,
            &mut |bytes| cache.reserve_scratch(bytes),
            &mut || true,
        )
        .unwrap_err();
        assert_eq!(err, RenderError::Cancelled);

        let mut tiny = AnnotationAssetCache::with_limit(64);
        let budget_err = inpaint_pixmap_region(
            &mut checker,
            rect,
            1.0,
            &mut |bytes| tiny.reserve_scratch(bytes),
            &mut || false,
        )
        .unwrap_err();
        assert!(matches!(budget_err, RenderError::MemoryBudgetExceeded(_)));
    }
}
