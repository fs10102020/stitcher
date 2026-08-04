use std::cmp::Ordering;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

use image::DynamicImage;
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use tracing::debug;

use crate::alignment::align_pair;
use crate::types::{AlignmentOptions, AlignmentResult, AlignmentStatus, SourceAsset};

const PREVIEW_MAX_DIMENSION: u32 = 512;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ScreenshotGroup {
    pub source_indices: Vec<usize>,
    pub confidence: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PairDecision {
    Selected,
    RejectedDimensions,
    RejectedDecode,
    RejectedVisualPrefilter,
    RejectedAlignment,
    RejectedDirection,
    RejectedLowConfidence,
    RejectedAmbiguous,
    RejectedCompetingAlternative,
    RejectedCycle,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PairEvidence {
    pub above_index: usize,
    pub below_index: usize,
    pub time_score: f64,
    pub dimension_score: f64,
    pub screenshot_prior: f64,
    pub color_similarity: f64,
    pub edge_overlap_score: f64,
    pub visual_score: f64,
    pub combined_score: f64,
    pub alignment: Option<AlignmentResult>,
    pub decision: PairDecision,
    pub detail: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GroupingResult {
    pub groups: Vec<ScreenshotGroup>,
    pub ungrouped: Vec<usize>,
    pub pair_evidence: Vec<PairEvidence>,
    pub rejected_alternatives: Vec<PairEvidence>,
}

#[derive(Debug, Clone)]
pub struct GroupingOptions {
    /// Only compare screenshots close to one another in the capture-time
    /// ordering. Both directions are still evaluated so slightly out-of-order
    /// captures can be repaired by visual evidence.
    pub max_neighbor_distance: usize,
    pub minimum_dimension_score: f64,
    pub minimum_pair_score: f64,
    /// Cheap edge-strip and color-profile gate run before phase correlation.
    pub minimum_edge_overlap_score: f64,
    pub minimum_color_similarity: f64,
    pub ambiguity_margin: f64,
    pub alignment_options: AlignmentOptions,
}

impl Default for GroupingOptions {
    fn default() -> Self {
        Self {
            max_neighbor_distance: 4,
            minimum_dimension_score: 0.68,
            minimum_pair_score: 0.64,
            minimum_edge_overlap_score: 0.12,
            minimum_color_similarity: 0.18,
            ambiguity_margin: 0.045,
            alignment_options: AlignmentOptions {
                max_horizontal_shift: 12,
                min_overlap_ratio: 0.1,
                confidence_threshold: 0.58,
                pyramid_levels: 3,
                enable_floating_detection: true,
            },
        }
    }
}

pub fn group_screenshots_detailed(
    sources: &[SourceAsset],
    image_paths: &[PathBuf],
) -> GroupingResult {
    group_screenshots_with_options(sources, image_paths, &GroupingOptions::default())
}

/// Cancellable grouping entry point used by interactive bridge operations.
/// Cancellation is checked before decode/alignment work items and before the
/// graph is committed. An alignment already executing is allowed to finish so
/// worker threads never observe partially mutated shared state.
pub fn group_screenshots_detailed_cancellable(
    sources: &[SourceAsset],
    image_paths: &[PathBuf],
    is_cancelled: impl Fn() -> bool + Sync,
) -> Result<GroupingResult, String> {
    group_screenshots_with_options_cancellable(
        sources,
        image_paths,
        &GroupingOptions::default(),
        &is_cancelled,
    )
}

pub fn group_screenshots_with_options(
    sources: &[SourceAsset],
    image_paths: &[PathBuf],
    options: &GroupingOptions,
) -> GroupingResult {
    group_screenshots_with_options_cancellable(sources, image_paths, options, &|| false)
        .expect("non-cancellable grouping cannot be cancelled")
}

fn group_screenshots_with_options_cancellable(
    sources: &[SourceAsset],
    image_paths: &[PathBuf],
    options: &GroupingOptions,
    is_cancelled: &(impl Fn() -> bool + Sync),
) -> Result<GroupingResult, String> {
    if is_cancelled() {
        return Err("operationCancelled".into());
    }
    if sources.is_empty() {
        return Ok(GroupingResult::default());
    }

    let previews: Vec<Result<DynamicImage, String>> = (0..sources.len())
        .into_par_iter()
        .map(|index| {
            if is_cancelled() {
                return Err("operationCancelled".into());
            }
            image_paths
                .get(index)
                .ok_or_else(|| "image path is missing".to_owned())
                .and_then(|path| load_preview(path))
        })
        .collect();
    if is_cancelled() {
        return Err("operationCancelled".into());
    }

    let ordered = time_based_sort(sources);
    let ranks: HashMap<usize, usize> = ordered
        .iter()
        .copied()
        .enumerate()
        .map(|(rank, index)| (index, rank))
        .collect();

    let candidate_pairs: Vec<(usize, usize)> = (0..sources.len())
        .flat_map(|above| {
            let ranks = &ranks;
            (0..sources.len()).filter_map(move |below| {
                if above == below {
                    return None;
                }
                let distance = ranks[&above].abs_diff(ranks[&below]);
                (distance <= options.max_neighbor_distance.max(1)).then_some((above, below))
            })
        })
        .collect();

    let evaluated: Vec<Option<PairEvidence>> = candidate_pairs
        .par_iter()
        .map(|&(above, below)| {
            (!is_cancelled()).then(|| evaluate_pair(above, below, sources, &previews, options))
        })
        .collect();
    if is_cancelled() {
        return Err("operationCancelled".into());
    }
    let mut pair_evidence: Vec<PairEvidence> = evaluated.into_iter().flatten().collect();

    Ok(select_pair_graph(
        sources.len(),
        &mut pair_evidence,
        options,
    ))
}

fn load_preview(path: &Path) -> Result<DynamicImage, String> {
    let image = crate::decode::decode_image_with_metadata(path)?.image;
    if image.width().max(image.height()) <= PREVIEW_MAX_DIMENSION {
        Ok(image)
    } else {
        Ok(image.thumbnail(PREVIEW_MAX_DIMENSION, PREVIEW_MAX_DIMENSION))
    }
}

fn evaluate_pair(
    above_index: usize,
    below_index: usize,
    sources: &[SourceAsset],
    previews: &[Result<DynamicImage, String>],
    options: &GroupingOptions,
) -> PairEvidence {
    let above_source = &sources[above_index];
    let below_source = &sources[below_index];
    let time_score = directional_time_score(above_source, below_source);
    let dimension_score = dimension_prior(above_source, below_source);
    let screenshot_prior = screenshot_dimension_prior(above_source, below_source);

    let mut evidence = PairEvidence {
        above_index,
        below_index,
        time_score,
        dimension_score,
        screenshot_prior,
        color_similarity: 0.0,
        edge_overlap_score: 0.0,
        visual_score: 0.0,
        combined_score: 0.15 * time_score + 0.15 * dimension_score,
        alignment: None,
        decision: PairDecision::RejectedLowConfidence,
        detail: None,
    };

    if dimension_score < options.minimum_dimension_score {
        evidence.decision = PairDecision::RejectedDimensions;
        evidence.detail = Some("source dimensions or orientation are implausible".into());
        return evidence;
    }

    let (above, below) = match (&previews[above_index], &previews[below_index]) {
        (Ok(above), Ok(below)) => (above, below),
        (Err(error), _) | (_, Err(error)) => {
            evidence.decision = PairDecision::RejectedDecode;
            evidence.detail = Some(error.clone());
            return evidence;
        }
    };

    // Histogram descriptors are inexpensive on bounded previews and give the
    // alignment stage a useful color/profile prior. The edge-strip descriptor
    // specifically compares the trailing strip of the upper capture with the
    // leading strip of the lower capture before invoking phase correlation.
    evidence.color_similarity = color_profile_similarity(above, below);
    evidence.edge_overlap_score = edge_strip_overlap_score(above, below);
    if evidence.edge_overlap_score < options.minimum_edge_overlap_score
        && evidence.color_similarity < options.minimum_color_similarity
    {
        evidence.decision = PairDecision::RejectedVisualPrefilter;
        evidence.detail = Some(format!(
            "edge-strip overlap {:.2} and color profile {:.2} are below prefilter thresholds",
            evidence.edge_overlap_score, evidence.color_similarity
        ));
        return evidence;
    }

    let alignment = match align_pair(above, below, &options.alignment_options) {
        Ok(alignment) => alignment,
        Err(error) => {
            evidence.decision = PairDecision::RejectedAlignment;
            evidence.detail = Some(error.to_string());
            return evidence;
        }
    };

    let alignment_score =
        (alignment.confidence * (1.0 - 0.5 * alignment.ambiguity)).clamp(0.0, 1.0);
    evidence.visual_score =
        (0.80 * alignment_score + 0.20 * evidence.color_similarity).clamp(0.0, 1.0);
    evidence.combined_score = (0.15 * time_score
        + 0.15 * dimension_score
        + 0.10 * screenshot_prior
        + 0.10 * evidence.color_similarity
        + 0.50 * alignment_score)
        .clamp(0.0, 1.0);

    let alignment_status = alignment.status;
    let alignment_offset_y = alignment.offset_y;
    let alignment_ambiguity = alignment.ambiguity;
    evidence.alignment = Some(alignment);

    if alignment_status != AlignmentStatus::Accepted {
        evidence.decision = if matches!(
            alignment_status,
            AlignmentStatus::RejectedAmbiguous | AlignmentStatus::ReviewRecommended
        ) || alignment_ambiguity > 0.9
        {
            PairDecision::RejectedAmbiguous
        } else {
            PairDecision::RejectedAlignment
        };
        evidence.detail = Some(format!("visual matcher returned {alignment_status:?}"));
    } else if alignment_offset_y <= 0 {
        evidence.decision = PairDecision::RejectedDirection;
        evidence.detail = Some("candidate does not advance down the document".into());
    } else if evidence.combined_score < options.minimum_pair_score {
        evidence.decision = PairDecision::RejectedLowConfidence;
        evidence.detail = Some("combined visual and metadata evidence is too weak".into());
    } else {
        // A selectable edge is represented as low-confidence until graph
        // solving either selects it or assigns a more specific rejection.
        evidence.decision = PairDecision::RejectedLowConfidence;
        evidence.detail = None;
    }

    evidence
}

fn select_pair_graph(
    source_count: usize,
    pair_evidence: &mut [PairEvidence],
    options: &GroupingOptions,
) -> GroupingResult {
    let eligible = |evidence: &PairEvidence| {
        evidence.detail.is_none()
            && evidence.combined_score >= options.minimum_pair_score
            && evidence.alignment.as_ref().is_some_and(|alignment| {
                alignment.status == AlignmentStatus::Accepted && alignment.offset_y > 0
            })
    };

    // If two similarly strong transitions compete for either side of a node,
    // leave that node ungrouped rather than silently choosing one.
    let mut ambiguous_nodes = HashSet::new();
    for node in 0..source_count {
        for outgoing in [true, false] {
            let mut competing: Vec<(usize, f64)> = pair_evidence
                .iter()
                .enumerate()
                .filter(|(_, evidence)| {
                    eligible(evidence)
                        && if outgoing {
                            evidence.above_index == node
                        } else {
                            evidence.below_index == node
                        }
                })
                .map(|(index, evidence)| (index, evidence.combined_score))
                .collect();
            competing.sort_by(|left, right| total_cmp_desc(left.1, right.1));
            if competing.len() >= 2 && competing[0].1 - competing[1].1 <= options.ambiguity_margin {
                ambiguous_nodes.insert(node);
                ambiguous_nodes.insert(if outgoing {
                    pair_evidence[competing[0].0].below_index
                } else {
                    pair_evidence[competing[0].0].above_index
                });
                ambiguous_nodes.insert(if outgoing {
                    pair_evidence[competing[1].0].below_index
                } else {
                    pair_evidence[competing[1].0].above_index
                });
            }
        }
    }

    for evidence in pair_evidence.iter_mut() {
        if eligible(evidence)
            && (ambiguous_nodes.contains(&evidence.above_index)
                || ambiguous_nodes.contains(&evidence.below_index))
        {
            evidence.decision = PairDecision::RejectedAmbiguous;
            evidence.detail = Some("multiple similarly plausible transitions".into());
        }
    }

    let mut edge_indices: Vec<usize> = pair_evidence
        .iter()
        .enumerate()
        .filter(|(_, evidence)| eligible(evidence))
        .map(|(index, _)| index)
        .collect();
    edge_indices.sort_by(|&left, &right| {
        total_cmp_desc(
            pair_evidence[left].combined_score,
            pair_evidence[right].combined_score,
        )
    });

    let mut outgoing = vec![None; source_count];
    let mut incoming = vec![None; source_count];
    for evidence_index in edge_indices {
        let evidence = &pair_evidence[evidence_index];
        let above = evidence.above_index;
        let below = evidence.below_index;

        if outgoing[above].is_some() || incoming[below].is_some() {
            pair_evidence[evidence_index].decision = PairDecision::RejectedCompetingAlternative;
            pair_evidence[evidence_index].detail =
                Some("a stronger transition already occupies this endpoint".into());
            continue;
        }
        if would_create_cycle(above, below, &outgoing) {
            pair_evidence[evidence_index].decision = PairDecision::RejectedCycle;
            pair_evidence[evidence_index].detail = Some("transition would create a cycle".into());
            continue;
        }

        outgoing[above] = Some((below, evidence_index));
        incoming[below] = Some(above);
        pair_evidence[evidence_index].decision = PairDecision::Selected;
    }

    let mut groups = Vec::new();
    let mut grouped = vec![false; source_count];
    for start in 0..source_count {
        if incoming[start].is_some() || outgoing[start].is_none() || grouped[start] {
            continue;
        }

        let mut indices = vec![start];
        let mut edge_scores = Vec::new();
        let mut current = start;
        grouped[current] = true;
        while let Some((next, evidence_index)) = outgoing[current] {
            if grouped[next] {
                break;
            }
            edge_scores.push(pair_evidence[evidence_index].combined_score);
            indices.push(next);
            grouped[next] = true;
            current = next;
        }

        if indices.len() >= 2 {
            let confidence = edge_scores.iter().sum::<f64>() / edge_scores.len() as f64;
            groups.push(ScreenshotGroup {
                source_indices: indices,
                confidence,
            });
        }
    }

    let ungrouped: Vec<usize> = (0..source_count).filter(|&index| !grouped[index]).collect();
    let rejected_alternatives = pair_evidence
        .iter()
        .filter(|evidence| evidence.decision != PairDecision::Selected)
        .cloned()
        .collect();

    debug!(
        "Grouped {} screenshots into {} visual sequences; {} remain ungrouped",
        source_count,
        groups.len(),
        ungrouped.len()
    );
    GroupingResult {
        groups,
        ungrouped,
        pair_evidence: pair_evidence.to_vec(),
        rejected_alternatives,
    }
}

fn would_create_cycle(above: usize, below: usize, outgoing: &[Option<(usize, usize)>]) -> bool {
    let mut current = below;
    let mut visited = HashSet::new();
    while visited.insert(current) {
        if current == above {
            return true;
        }
        let Some((next, _)) = outgoing[current] else {
            return false;
        };
        current = next;
    }
    true
}

fn total_cmp_desc(left: f64, right: f64) -> Ordering {
    right.total_cmp(&left)
}

fn directional_time_score(above: &SourceAsset, below: &SourceAsset) -> f64 {
    match (above.captured_at_utc, below.captured_at_utc) {
        (Some(above_time), Some(below_time)) => {
            let seconds = (below_time - above_time).num_seconds();
            let proximity = match seconds.unsigned_abs() {
                0..=30 => 1.0,
                31..=120 => 0.9,
                121..=600 => 0.7,
                601..=1_800 => 0.4,
                _ => 0.1,
            };
            if seconds >= 0 {
                proximity
            } else {
                proximity * 0.7
            }
        }
        _ => 0.5,
    }
}

fn dimension_prior(first: &SourceAsset, second: &SourceAsset) -> f64 {
    let width_similarity = ratio_similarity(first.width, second.width);
    let height_similarity = ratio_similarity(first.height, second.height);
    let orientation_similarity = if first.orientation == second.orientation {
        1.0
    } else {
        0.0
    };
    let mime_similarity = if first.mime_type == second.mime_type {
        1.0
    } else {
        0.75
    };
    let screenshot_prior = screenshot_dimension_prior(first, second);
    (0.55 * width_similarity
        + 0.25 * height_similarity
        + 0.15 * orientation_similarity
        + 0.03 * mime_similarity
        + 0.02 * screenshot_prior)
        .clamp(0.0, 1.0)
}

/// Returns a soft prior for common screenshot viewport widths and aspect
/// ratios. It is intentionally a heuristic: unusual emulator and desktop
/// windows retain a non-zero prior when their pixels support a match.
fn screenshot_dimension_prior(first: &SourceAsset, second: &SourceAsset) -> f64 {
    const COMMON_WIDTHS: &[u32] = &[
        320, 360, 375, 390, 393, 400, 414, 430, 540, 600, 667, 720, 768, 800, 834, 900, 1024, 1080,
        1280, 1366, 1440, 1536, 1600, 1920, 2048, 2560, 2880, 3840,
    ];
    let nearest = |width: u32| {
        COMMON_WIDTHS
            .iter()
            .map(|candidate| {
                let distance = f64::from(width.abs_diff(*candidate));
                let scale = f64::from(width.max(*candidate)).max(1.0);
                distance / scale
            })
            .fold(1.0, f64::min)
    };
    let width_distance = (nearest(first.width) + nearest(second.width)) * 0.5;
    let width_prior = (1.0 - width_distance * 2.5).clamp(0.5, 1.0);
    let aspect_prior = (screenshot_aspect_prior(first) + screenshot_aspect_prior(second)) * 0.5;
    // A width within 4% of a common viewport is a strong prior; the 0.5 floor
    // prevents this heuristic from dominating pixel evidence.
    (0.7 * width_prior + 0.3 * aspect_prior).clamp(0.5, 1.0)
}

fn screenshot_aspect_prior(source: &SourceAsset) -> f64 {
    let aspect_ratio = f64::from(source.width) / f64::from(source.height.max(1));
    if aspect_ratio >= 1.5 || aspect_ratio <= 0.66 {
        1.0
    } else {
        0.5
    }
}

fn ratio_similarity(first: u32, second: u32) -> f64 {
    let maximum = first.max(second);
    if maximum == 0 {
        0.0
    } else {
        f64::from(first.min(second)) / f64::from(maximum)
    }
}

const HISTOGRAM_BINS: usize = 16;

fn color_profile_similarity(first: &DynamicImage, second: &DynamicImage) -> f64 {
    let first = first.thumbnail(96, 96).to_rgb8();
    let second = second.thumbnail(96, 96).to_rgb8();
    let first_histogram = color_histogram(&first);
    let second_histogram = color_histogram(&second);
    first_histogram
        .iter()
        .zip(second_histogram.iter())
        .map(|(left, right)| histogram_similarity(left, right))
        .sum::<f64>()
        / first_histogram.len() as f64
}

fn color_histogram(image: &image::RgbImage) -> [[f64; HISTOGRAM_BINS]; 4] {
    let mut histogram = [[0.0; HISTOGRAM_BINS]; 4];
    let pixel_count = image.width().saturating_mul(image.height()).max(1) as f64;
    for pixel in image.pixels() {
        let channels = [pixel[0], pixel[1], pixel[2]];
        for (index, channel) in channels.into_iter().enumerate() {
            histogram[index][usize::from(channel) * HISTOGRAM_BINS / 256] += 1.0;
        }
        let luma =
            (u16::from(pixel[0]) * 54 + u16::from(pixel[1]) * 183 + u16::from(pixel[2]) * 19) / 256;
        histogram[3][usize::from(luma) * HISTOGRAM_BINS / 256] += 1.0;
    }
    for channel in &mut histogram {
        for value in channel {
            *value /= pixel_count;
        }
    }
    histogram
}

fn histogram_similarity(first: &[f64; HISTOGRAM_BINS], second: &[f64; HISTOGRAM_BINS]) -> f64 {
    // Total variation distance is bounded in [0, 1], making this score easy to
    // explain in PairEvidence and robust to different preview dimensions.
    (1.0 - first
        .iter()
        .zip(second.iter())
        .map(|(left, right)| (left - right).abs())
        .sum::<f64>()
        * 0.5)
        .clamp(0.0, 1.0)
}

fn edge_strip_overlap_score(first: &DynamicImage, second: &DynamicImage) -> f64 {
    let first = first.thumbnail(96, 96).to_luma8();
    let second = second.thumbnail(96, 96).to_luma8();
    // The true overlap offset is unknown before alignment, so compare the
    // bottom strip of the upper capture against strips at several plausible
    // starting rows of the lower capture and keep the best match. Comparing
    // only row zero rejects valid pairs whose scroll offset is large.
    let strip_height = first.height().clamp(8, 48);
    let first_strip = image::imageops::crop_imm(
        &first,
        0,
        first.height().saturating_sub(strip_height),
        first.width(),
        strip_height,
    )
    .to_image();
    let first_histogram = grayscale_histogram(&first_strip);
    let mut best = 0.0f64;
    for offset in [0u32, 8, 16, 24, 32] {
        let Some(second_strip) = (second.height() >= offset + strip_height).then(|| {
            image::imageops::crop_imm(&second, 0, offset, second.width(), strip_height).to_image()
        }) else {
            continue;
        };
        let second_histogram = grayscale_histogram(&second_strip);
        let histogram_score = histogram_similarity(&first_histogram, &second_histogram);
        let correlation_score = edge_strip_correlation(&first_strip, &second_strip);
        best = best.max(0.6 * histogram_score + 0.4 * correlation_score);
    }
    best.clamp(0.0, 1.0)
}

/// Pearson correlation of a compact edge map. The strips are resized to a
/// fixed grid so this remains cheap and independent of source dimensions.
fn edge_strip_correlation(first: &image::GrayImage, second: &image::GrayImage) -> f64 {
    let width = 32;
    let height = 16;
    let first =
        image::imageops::resize(first, width, height, image::imageops::FilterType::Triangle);
    let second =
        image::imageops::resize(second, width, height, image::imageops::FilterType::Triangle);
    let first_edges = edge_map(&first);
    let second_edges = edge_map(&second);
    let first_mean = first_edges.iter().sum::<f64>() / first_edges.len() as f64;
    let second_mean = second_edges.iter().sum::<f64>() / second_edges.len() as f64;
    let mut numerator = 0.0;
    let mut first_variance = 0.0;
    let mut second_variance = 0.0;
    for (left, right) in first_edges.iter().zip(second_edges.iter()) {
        let left_delta = *left - first_mean;
        let right_delta = *right - second_mean;
        numerator += left_delta * right_delta;
        first_variance += left_delta * left_delta;
        second_variance += right_delta * right_delta;
    }
    if first_variance <= f64::EPSILON || second_variance <= f64::EPSILON {
        let first_level = first.pixels().map(|pixel| f64::from(pixel[0])).sum::<f64>()
            / f64::from(first.width() * first.height());
        let second_level = second
            .pixels()
            .map(|pixel| f64::from(pixel[0]))
            .sum::<f64>()
            / f64::from(second.width() * second.height());
        return (1.0 - (first_level - second_level).abs() / 255.0).clamp(0.0, 1.0);
    }
    let correlation = numerator / (first_variance * second_variance).sqrt();
    ((correlation + 1.0) * 0.5).clamp(0.0, 1.0)
}

fn edge_map(image: &image::GrayImage) -> Vec<f64> {
    let mut output = Vec::with_capacity((image.width() * image.height()) as usize);
    for y in 0..image.height() {
        for x in 0..image.width() {
            let left = image.get_pixel(x.saturating_sub(1), y)[0] as f64;
            let right = image.get_pixel((x + 1).min(image.width() - 1), y)[0] as f64;
            let above = image.get_pixel(x, y.saturating_sub(1))[0] as f64;
            let below = image.get_pixel(x, (y + 1).min(image.height() - 1))[0] as f64;
            output.push(((right - left).powi(2) + (below - above).powi(2)).sqrt());
        }
    }
    output
}

fn grayscale_histogram(image: &image::GrayImage) -> [f64; HISTOGRAM_BINS] {
    let mut histogram = [0.0; HISTOGRAM_BINS];
    let pixel_count = image.width().saturating_mul(image.height()).max(1) as f64;
    for pixel in image.pixels() {
        histogram[usize::from(pixel[0]) * HISTOGRAM_BINS / 256] += 1.0;
    }
    for value in &mut histogram {
        *value /= pixel_count;
    }
    histogram
}

pub fn time_based_sort(sources: &[SourceAsset]) -> Vec<usize> {
    let mut indices: Vec<usize> = (0..sources.len()).collect();
    indices.sort_by(|&left, &right| {
        match (
            sources[left].captured_at_utc,
            sources[right].captured_at_utc,
        ) {
            (Some(left_time), Some(right_time)) => {
                left_time.cmp(&right_time).then_with(|| left.cmp(&right))
            }
            (Some(_), None) => Ordering::Less,
            (None, Some(_)) => Ordering::Greater,
            (None, None) => left.cmp(&right),
        }
    });
    indices
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use chrono::{TimeZone, Utc};
    use image::{GrayImage, Luma};
    use tempfile::tempdir;
    use uuid::Uuid;

    use super::*;

    fn source(width: u32, height: u32, seconds: i64) -> SourceAsset {
        SourceAsset {
            id: Uuid::new_v4(),
            content_hash: format!("sha256:{:064x}", seconds.unsigned_abs() + 1),
            local_path: "sources/test.png".into(),
            original_reference: None,
            captured_at_utc: Some(Utc.timestamp_opt(seconds, 0).unwrap()),
            width,
            height,
            orientation: 1,
            mime_type: "image/png".into(),
            source_platform: "test".into(),
        }
    }

    fn patterned_document(width: u32, height: u32) -> GrayImage {
        GrayImage::from_fn(width, height, |x, y| {
            let value = ((x * 17 + y * 31 + (x / 7) * (y / 11)) % 251) as u8;
            Luma([value])
        })
    }

    #[test]
    fn visual_graph_groups_a_clear_scroll_sequence() {
        let directory = tempdir().unwrap();
        let document = patterned_document(96, 300);
        let starts = [0, 60, 120];
        let mut paths = Vec::new();
        for (index, start) in starts.into_iter().enumerate() {
            let path = directory.path().join(format!("shot-{index}.png"));
            image::imageops::crop_imm(&document, 0, start, 96, 180)
                .to_image()
                .save(&path)
                .unwrap();
            paths.push(path);
        }
        let sources = vec![
            source(96, 180, 1_000),
            source(96, 180, 1_010),
            source(96, 180, 1_020),
        ];

        let result = group_screenshots_detailed(&sources, &paths);

        assert_eq!(result.groups.len(), 1);
        assert_eq!(result.groups[0].source_indices, vec![0, 1, 2]);
        assert!(result.ungrouped.is_empty());
        assert_eq!(
            result
                .pair_evidence
                .iter()
                .filter(|evidence| evidence.decision == PairDecision::Selected)
                .count(),
            2
        );
    }

    #[test]
    fn unrelated_same_size_assets_are_left_ungrouped() {
        let directory = tempdir().unwrap();
        let first_path = directory.path().join("first.png");
        let second_path = directory.path().join("second.png");
        patterned_document(96, 180).save(&first_path).unwrap();
        GrayImage::from_fn(96, 180, |x, y| Luma([((x * 3 + y * 5) % 97) as u8]))
            .save(&second_path)
            .unwrap();
        let sources = vec![source(96, 180, 1_000), source(96, 180, 1_010)];

        let result = group_screenshots_detailed(&sources, &[first_path, second_path]);

        assert!(result.groups.is_empty());
        assert_eq!(result.ungrouped, vec![0, 1]);
        assert!(!result.rejected_alternatives.is_empty());
    }

    #[test]
    fn cancellable_grouping_stops_before_decode() {
        let sources = vec![source(100, 200, 1_000), source(100, 200, 1_010)];
        let error = group_screenshots_detailed_cancellable(&sources, &[], || true)
            .expect_err("cancelled grouping should stop");

        assert_eq!(error, "operationCancelled");
    }

    #[test]
    fn color_profile_and_edge_strip_scores_distinguish_obvious_mismatches() {
        let first =
            DynamicImage::ImageRgb8(image::RgbImage::from_pixel(96, 180, image::Rgb([0, 0, 0])));
        let second = DynamicImage::ImageRgb8(image::RgbImage::from_pixel(
            96,
            180,
            image::Rgb([255, 255, 255]),
        ));
        assert!(color_profile_similarity(&first, &first) > 0.99);
        assert!(color_profile_similarity(&first, &second) < 0.01);
        assert!(edge_strip_overlap_score(&first, &first) > 0.99);
        assert!(edge_strip_overlap_score(&first, &second) < 0.01);
    }

    #[test]
    fn edge_strip_score_accepts_a_valid_pair_scrolled_beyond_the_first_rows() {
        // The upper frame is the lower frame shifted down by 32 rows, so the
        // corresponding overlap starts 32 rows into the lower capture. The
        // prefilter must not reject this valid pair by comparing only row zero.
        let lower = DynamicImage::ImageRgb8(image::RgbImage::from_fn(96, 180, |x, y| {
            let value = (x * 3 + y * 7) % 251;
            image::Rgb([value as u8, value as u8, value as u8])
        }));
        let upper = DynamicImage::ImageRgb8(
            image::imageops::crop_imm(&lower.to_rgb8(), 0, 32, 96, 148).to_image(),
        );

        let score = edge_strip_overlap_score(&upper, &lower);
        assert!(
            score >= 0.12,
            "valid scrolled pair must pass the edge-strip prefilter, got {score}"
        );
    }

    #[test]
    fn screenshot_dimension_prior_prefers_common_viewport_widths() {
        let common = source(390, 844, 1_000);
        let unusual = source(517, 844, 1_010);
        assert!(
            screenshot_dimension_prior(&common, &common)
                > screenshot_dimension_prior(&unusual, &unusual)
        );
    }

    #[test]
    fn cheap_visual_prefilter_rejects_obvious_color_mismatch() {
        let directory = tempdir().unwrap();
        let first_path = directory.path().join("black.png");
        let second_path = directory.path().join("white.png");
        image::RgbImage::from_pixel(96, 180, image::Rgb([0, 0, 0]))
            .save(&first_path)
            .unwrap();
        image::RgbImage::from_pixel(96, 180, image::Rgb([255, 255, 255]))
            .save(&second_path)
            .unwrap();
        let sources = vec![source(96, 180, 1_000), source(96, 180, 1_010)];

        let result = group_screenshots_detailed(&sources, &[first_path, second_path]);

        assert!(result.groups.is_empty());
        assert!(result.pair_evidence.iter().any(|evidence| {
            evidence.decision == PairDecision::RejectedVisualPrefilter
                && evidence
                    .detail
                    .as_deref()
                    .is_some_and(|detail| detail.contains("edge-strip"))
        }));
    }

    #[test]
    fn grouping_runtime_is_bounded_for_small_previews() {
        let directory = tempdir().unwrap();
        let image_path = directory.path().join("image.png");
        patterned_document(64, 96).save(&image_path).unwrap();
        let sources = vec![source(64, 96, 1_000), source(64, 96, 1_010)];
        let started = std::time::Instant::now();
        let _ = group_screenshots_detailed(&sources, &[image_path.clone(), image_path]);
        assert!(started.elapsed() < Duration::from_secs(10));
    }
}
