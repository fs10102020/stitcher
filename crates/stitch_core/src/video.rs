//! Keyframe selection for already-decoded screen recordings.
//!
//! The decoder stays behind a platform/media adapter. This module only borrows
//! decoded frames and feeds one pair at a time through the screenshot alignment
//! pipeline, so its image-memory use does not grow with the recording length.

use std::collections::HashMap;

use image::{DynamicImage, GenericImageView, Pixel};
use serde::{Deserialize, Serialize};

use crate::alignment::align_pair;
use crate::{AlignmentOptions, AlignmentResult, AlignmentStatus, StitchError};

/// An already-decoded video frame borrowed from the media adapter.
#[derive(Debug, Clone, Copy)]
pub struct DecodedVideoFrame<'a> {
    /// Presentation timestamp relative to the beginning of the recording.
    pub timestamp_ms: u64,
    /// Normalized SDR frame pixels. The selector never takes ownership of them.
    pub image: &'a DynamicImage,
}

/// Tunable thresholds for recording keyframe selection.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoKeyframeOptions {
    /// Maximum sampled luma difference considered a near-duplicate.
    pub duplicate_difference_threshold: f64,
    /// Smallest acceptable overlap between two selected keyframes.
    pub minimum_overlap_ratio: f64,
    /// Largest preferred overlap. Frames above it are normally deferred.
    pub maximum_overlap_ratio: f64,
    /// Minimum vertical displacement that establishes a scroll direction.
    pub minimum_motion_pixels: u32,
    /// Duration without measurable scrolling that is reported as a pause.
    pub pause_duration_ms: u64,
    /// Maximum number of deterministic luma samples used by duplicate probes.
    pub duplicate_sample_budget: usize,
    /// Whether review-quality alignments may drive keyframe decisions.
    pub accept_review_recommended: bool,
    /// Options forwarded to the ordinary screenshot alignment pipeline.
    pub alignment_options: AlignmentOptions,
}

impl Default for VideoKeyframeOptions {
    fn default() -> Self {
        Self {
            duplicate_difference_threshold: 0.008,
            minimum_overlap_ratio: 0.35,
            maximum_overlap_ratio: 0.90,
            minimum_motion_pixels: 3,
            pause_duration_ms: 500,
            duplicate_sample_budget: 4_096,
            accept_review_recommended: false,
            alignment_options: AlignmentOptions::default(),
        }
    }
}

/// Direction of document motion inferred from aligned frames.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VideoScrollDirection {
    /// No direction has been established yet.
    Unknown,
    /// Later frames expose content farther down the document.
    Forward,
    /// Later frames expose content farther up the document.
    Reverse,
}

/// Why two frames were compared.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VideoPairComparison {
    /// Establish duplicate, pause, direction, and continuity evidence.
    MotionProbe,
    /// Decide whether a frame should become a stitchable keyframe.
    KeyframeCandidate,
}

/// Explainable outcome of a frame-pair comparison.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VideoPairDecisionKind {
    /// The later frame is visually indistinguishable at the sampling threshold.
    RemovedNearDuplicate,
    /// Visual content changed, but the viewport did not measurably scroll.
    DeferredStationary,
    /// The pair contributes a reliable motion estimate to the current run.
    AcceptedMotion,
    /// The pair reverses the established scroll direction.
    MarkedDirectionChange,
    /// The matcher cannot establish a continuous scrolling transition.
    SplitDiscontinuity,
    /// The candidate overlaps too much with the current keyframe to retain yet.
    DeferredExcessiveOverlap,
    /// The candidate falls inside the configured healthy-overlap window.
    SelectedHealthyOverlap,
    /// The final usable frame is retained even though its overlap is redundant.
    SelectedTerminal,
    /// The latest usable candidate is retained before a larger transition.
    SelectedFallback,
}

/// Metrics and disposition for one evaluated frame pair.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoPairDecision {
    pub comparison: VideoPairComparison,
    pub from_frame_index: usize,
    pub to_frame_index: usize,
    pub from_timestamp_ms: u64,
    pub to_timestamp_ms: u64,
    /// Mean sampled luma difference in the inclusive range `0.0..=1.0`.
    pub sampled_difference: Option<f64>,
    /// Ordinary screenshot alignment evidence, when alignment was attempted.
    pub alignment: Option<AlignmentResult>,
    /// Signed vertical displacement represented by the comparison.
    pub offset_y: Option<i32>,
    /// Overlap height divided by the smaller frame height.
    pub overlap_ratio: Option<f64>,
    pub direction: VideoScrollDirection,
    pub decision: VideoPairDecisionKind,
}

/// A semantic boundary found in the recording.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VideoBoundaryKind {
    Pause,
    DirectionChange,
    Discontinuity,
}

/// Marker for a pause or a split between independent scroll runs.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoBoundary {
    pub kind: VideoBoundaryKind,
    pub from_frame_index: usize,
    pub to_frame_index: usize,
    pub timestamp_ms: u64,
    /// Present only for pauses.
    pub duration_ms: Option<u64>,
    pub from_direction: VideoScrollDirection,
    pub to_direction: VideoScrollDirection,
}

/// A directionally coherent list of keyframes suitable for screenshot stitching.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoSegment {
    pub direction: VideoScrollDirection,
    pub keyframe_indices: Vec<usize>,
    pub start_timestamp_ms: u64,
    pub end_timestamp_ms: u64,
}

/// Complete keyframe selection result for one decoded recording.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoKeyframeSelection {
    pub input_frame_count: usize,
    pub removed_duplicate_count: usize,
    /// Unique selected indices in source timestamp order.
    pub selected_frame_indices: Vec<usize>,
    /// Directionally coherent stitch inputs. A turning frame may join two segments.
    pub segments: Vec<VideoSegment>,
    pub boundaries: Vec<VideoBoundary>,
    pub pair_decisions: Vec<VideoPairDecision>,
}

/// Selects stitchable video keyframes without cancellation.
///
/// # Errors
///
/// Returns [`StitchError::AlignmentFailed`] for invalid timestamps or options,
/// and propagates errors from the ordinary alignment pipeline.
pub fn select_video_keyframes(
    frames: &[DecodedVideoFrame<'_>],
    options: &VideoKeyframeOptions,
) -> Result<VideoKeyframeSelection, StitchError> {
    select_video_keyframes_cancellable(frames, options, || false)
}

/// Selects stitchable video keyframes with cooperative cancellation.
///
/// Cancellation is checked around every duplicate probe and alignment. An
/// alignment already in progress is allowed to finish before cancellation is
/// observed, keeping the existing alignment implementation single-threaded.
///
/// # Errors
///
/// Returns [`StitchError::Cancelled`] when `is_cancelled` requests a stop,
/// [`StitchError::AlignmentFailed`] for invalid input, or an alignment error.
pub fn select_video_keyframes_cancellable(
    frames: &[DecodedVideoFrame<'_>],
    options: &VideoKeyframeOptions,
    is_cancelled: impl Fn() -> bool,
) -> Result<VideoKeyframeSelection, StitchError> {
    validate_inputs(frames, options)?;
    check_cancelled(&is_cancelled)?;
    if frames.is_empty() {
        return Ok(VideoKeyframeSelection::default());
    }

    let motion = analyze_motion(frames, options, &is_cancelled)?;
    check_cancelled(&is_cancelled)?;

    let mut selected_flags = vec![false; frames.len()];
    let mut segments = Vec::new();
    let mut boundaries = motion.boundaries;
    let mut pair_decisions = motion.pair_decisions;
    for raw_segment in &motion.segments {
        select_segment_keyframes(
            raw_segment,
            frames,
            options,
            &motion.cached_alignments,
            &is_cancelled,
            &mut selected_flags,
            &mut segments,
            &mut boundaries,
            &mut pair_decisions,
        )?;
    }
    check_cancelled(&is_cancelled)?;

    let selected_frame_indices = selected_flags
        .iter()
        .enumerate()
        .filter_map(|(index, selected)| selected.then_some(index))
        .collect();
    boundaries.sort_by_key(|boundary| {
        (
            boundary.from_frame_index,
            boundary.to_frame_index,
            boundary_kind_order(boundary.kind),
        )
    });

    Ok(VideoKeyframeSelection {
        input_frame_count: frames.len(),
        removed_duplicate_count: motion.removed_duplicate_count,
        selected_frame_indices,
        segments,
        boundaries,
        pair_decisions,
    })
}

#[derive(Debug)]
struct MotionAnalysis {
    segments: Vec<RawSegment>,
    boundaries: Vec<VideoBoundary>,
    pair_decisions: Vec<VideoPairDecision>,
    cached_alignments: HashMap<(usize, usize), AlignmentResult>,
    removed_duplicate_count: usize,
}

#[derive(Debug)]
struct RawSegment {
    direction: VideoScrollDirection,
    frame_indices: Vec<usize>,
}

#[derive(Debug, Clone)]
struct DeferredCandidate {
    position: usize,
    alignment: AlignmentResult,
    overlap_ratio: f64,
    direction: VideoScrollDirection,
}

#[derive(Debug)]
struct CandidateAssessment {
    alignment: AlignmentResult,
    overlap_ratio: f64,
    direction: VideoScrollDirection,
    usable: bool,
}

#[derive(Debug, Clone, Copy)]
struct PendingPause {
    from_frame_index: usize,
    to_frame_index: usize,
}

fn analyze_motion(
    frames: &[DecodedVideoFrame<'_>],
    options: &VideoKeyframeOptions,
    is_cancelled: &impl Fn() -> bool,
) -> Result<MotionAnalysis, StitchError> {
    let mut segments = Vec::new();
    let mut boundaries = Vec::new();
    let mut pair_decisions = Vec::with_capacity(frames.len().saturating_sub(1));
    let mut cached_alignments = HashMap::with_capacity(frames.len().saturating_sub(1));
    let mut removed_duplicate_count = 0;
    let mut current_segment = RawSegment {
        direction: VideoScrollDirection::Unknown,
        frame_indices: vec![0],
    };
    let mut motion_anchor = 0;
    let mut active_direction = VideoScrollDirection::Unknown;
    let mut pending_pause = None;

    for current in 1..frames.len() {
        check_cancelled(is_cancelled)?;
        let from = motion_anchor;
        if !matching_geometry(frames[from].image, frames[current].image) {
            finish_pause(
                frames,
                options,
                active_direction,
                &mut pending_pause,
                &mut boundaries,
            );
            pair_decisions.push(pair_decision(
                VideoPairComparison::MotionProbe,
                from,
                current,
                frames,
                None,
                None,
                None,
                VideoScrollDirection::Unknown,
                VideoPairDecisionKind::SplitDiscontinuity,
            ));
            boundaries.push(discontinuity_boundary(
                from,
                current,
                frames,
                active_direction,
            ));
            segments.push(current_segment);
            current_segment = RawSegment {
                direction: VideoScrollDirection::Unknown,
                frame_indices: vec![current],
            };
            active_direction = VideoScrollDirection::Unknown;
            motion_anchor = current;
            continue;
        }

        let sampled_difference = sampled_luma_difference(
            frames[from].image,
            frames[current].image,
            options.duplicate_sample_budget,
        );
        check_cancelled(is_cancelled)?;
        if sampled_difference <= options.duplicate_difference_threshold {
            removed_duplicate_count += 1;
            extend_pause(&mut pending_pause, from, current);
            pair_decisions.push(pair_decision(
                VideoPairComparison::MotionProbe,
                from,
                current,
                frames,
                Some(sampled_difference),
                None,
                None,
                VideoScrollDirection::Unknown,
                VideoPairDecisionKind::RemovedNearDuplicate,
            ));
            continue;
        }

        check_cancelled(is_cancelled)?;
        let alignment = align_pair(
            frames[from].image,
            frames[current].image,
            &options.alignment_options,
        )?;
        cached_alignments.insert((from, current), alignment.clone());
        check_cancelled(is_cancelled)?;
        let overlap_ratio =
            frame_overlap_ratio(&alignment, frames[from].image, frames[current].image);
        let direction = direction_for_offset(alignment.offset_y, options.minimum_motion_pixels);

        if !alignment_is_usable(&alignment, options) {
            finish_pause(
                frames,
                options,
                active_direction,
                &mut pending_pause,
                &mut boundaries,
            );
            pair_decisions.push(pair_decision(
                VideoPairComparison::MotionProbe,
                from,
                current,
                frames,
                Some(sampled_difference),
                Some(alignment),
                Some(overlap_ratio),
                direction,
                VideoPairDecisionKind::SplitDiscontinuity,
            ));
            boundaries.push(discontinuity_boundary(
                from,
                current,
                frames,
                active_direction,
            ));
            segments.push(current_segment);
            current_segment = RawSegment {
                direction: VideoScrollDirection::Unknown,
                frame_indices: vec![current],
            };
            active_direction = VideoScrollDirection::Unknown;
            motion_anchor = current;
            continue;
        }

        if direction == VideoScrollDirection::Unknown {
            extend_pause(&mut pending_pause, from, current);
            pair_decisions.push(pair_decision(
                VideoPairComparison::MotionProbe,
                from,
                current,
                frames,
                Some(sampled_difference),
                Some(alignment),
                Some(overlap_ratio),
                direction,
                VideoPairDecisionKind::DeferredStationary,
            ));
            continue;
        }

        finish_pause(
            frames,
            options,
            active_direction,
            &mut pending_pause,
            &mut boundaries,
        );
        let changed_direction =
            active_direction != VideoScrollDirection::Unknown && active_direction != direction;
        let decision = if changed_direction {
            VideoPairDecisionKind::MarkedDirectionChange
        } else {
            VideoPairDecisionKind::AcceptedMotion
        };
        pair_decisions.push(pair_decision(
            VideoPairComparison::MotionProbe,
            from,
            current,
            frames,
            Some(sampled_difference),
            Some(alignment),
            Some(overlap_ratio),
            direction,
            decision,
        ));

        if changed_direction {
            boundaries.push(VideoBoundary {
                kind: VideoBoundaryKind::DirectionChange,
                from_frame_index: from,
                to_frame_index: current,
                timestamp_ms: frames[from].timestamp_ms,
                duration_ms: None,
                from_direction: active_direction,
                to_direction: direction,
            });
            segments.push(current_segment);
            current_segment = RawSegment {
                direction,
                frame_indices: vec![from, current],
            };
        } else {
            if active_direction == VideoScrollDirection::Unknown {
                current_segment.direction = direction;
            }
            push_unique(&mut current_segment.frame_indices, current);
        }
        active_direction = direction;
        motion_anchor = current;
    }

    finish_pause(
        frames,
        options,
        active_direction,
        &mut pending_pause,
        &mut boundaries,
    );
    segments.push(current_segment);
    Ok(MotionAnalysis {
        segments,
        boundaries,
        pair_decisions,
        cached_alignments,
        removed_duplicate_count,
    })
}

#[expect(
    clippy::too_many_arguments,
    reason = "selection accumulates several caller-owned result collections"
)]
fn select_segment_keyframes(
    raw_segment: &RawSegment,
    frames: &[DecodedVideoFrame<'_>],
    options: &VideoKeyframeOptions,
    cached_alignments: &HashMap<(usize, usize), AlignmentResult>,
    is_cancelled: &impl Fn() -> bool,
    selected_flags: &mut [bool],
    segments: &mut Vec<VideoSegment>,
    boundaries: &mut Vec<VideoBoundary>,
    pair_decisions: &mut Vec<VideoPairDecision>,
) -> Result<(), StitchError> {
    if raw_segment.frame_indices.is_empty() {
        return Ok(());
    }
    let mut current_keyframes = vec![raw_segment.frame_indices[0]];
    selected_flags[raw_segment.frame_indices[0]] = true;
    let mut anchor_position = 0;
    let mut last_deferred: Option<DeferredCandidate> = None;
    let mut position = 1;

    while position < raw_segment.frame_indices.len() {
        check_cancelled(is_cancelled)?;
        let from = raw_segment.frame_indices[anchor_position];
        let to = raw_segment.frame_indices[position];
        let assessment =
            assess_keyframe_candidate(from, to, frames, options, cached_alignments, is_cancelled)?;
        let terminal = position + 1 == raw_segment.frame_indices.len();

        if let Some(ref assessment) = assessment {
            let alignment = &assessment.alignment;
            let overlap_ratio = assessment.overlap_ratio;
            let direction = assessment.direction;
            let direction_matches = raw_segment.direction == VideoScrollDirection::Unknown
                || direction == VideoScrollDirection::Unknown
                || direction == raw_segment.direction;
            if assessment.usable
                && direction_matches
                && overlap_ratio >= options.minimum_overlap_ratio
            {
                if overlap_ratio <= options.maximum_overlap_ratio {
                    pair_decisions.push(pair_decision(
                        VideoPairComparison::KeyframeCandidate,
                        from,
                        to,
                        frames,
                        None,
                        Some(alignment.clone()),
                        Some(overlap_ratio),
                        direction,
                        VideoPairDecisionKind::SelectedHealthyOverlap,
                    ));
                    select_keyframe(to, selected_flags, &mut current_keyframes);
                    anchor_position = position;
                    last_deferred = None;
                    position += 1;
                    continue;
                }
                if terminal {
                    pair_decisions.push(pair_decision(
                        VideoPairComparison::KeyframeCandidate,
                        from,
                        to,
                        frames,
                        None,
                        Some(alignment.clone()),
                        Some(overlap_ratio),
                        direction,
                        VideoPairDecisionKind::SelectedTerminal,
                    ));
                    select_keyframe(to, selected_flags, &mut current_keyframes);
                    anchor_position = position;
                    last_deferred = None;
                    position += 1;
                    continue;
                }

                pair_decisions.push(pair_decision(
                    VideoPairComparison::KeyframeCandidate,
                    from,
                    to,
                    frames,
                    None,
                    Some(alignment.clone()),
                    Some(overlap_ratio),
                    direction,
                    VideoPairDecisionKind::DeferredExcessiveOverlap,
                ));
                last_deferred = Some(DeferredCandidate {
                    position,
                    alignment: alignment.clone(),
                    overlap_ratio,
                    direction,
                });
                position += 1;
                continue;
            }
        }

        if let Some(fallback) = last_deferred.take() {
            let fallback_index = raw_segment.frame_indices[fallback.position];
            pair_decisions.push(pair_decision(
                VideoPairComparison::KeyframeCandidate,
                from,
                fallback_index,
                frames,
                None,
                Some(fallback.alignment),
                Some(fallback.overlap_ratio),
                fallback.direction,
                VideoPairDecisionKind::SelectedFallback,
            ));
            select_keyframe(fallback_index, selected_flags, &mut current_keyframes);
            anchor_position = fallback.position;
            continue;
        }

        let (alignment, overlap_ratio, direction) = assessment
            .map(|assessment| {
                (
                    Some(assessment.alignment),
                    Some(assessment.overlap_ratio),
                    assessment.direction,
                )
            })
            .unwrap_or((None, None, VideoScrollDirection::Unknown));
        pair_decisions.push(pair_decision(
            VideoPairComparison::KeyframeCandidate,
            from,
            to,
            frames,
            None,
            alignment,
            overlap_ratio,
            direction,
            VideoPairDecisionKind::SplitDiscontinuity,
        ));
        finish_keyframe_segment(
            raw_segment.direction,
            &mut current_keyframes,
            frames,
            segments,
        );
        boundaries.push(discontinuity_boundary(
            from,
            to,
            frames,
            raw_segment.direction,
        ));
        current_keyframes.push(to);
        selected_flags[to] = true;
        anchor_position = position;
        last_deferred = None;
        position += 1;
    }

    finish_keyframe_segment(
        raw_segment.direction,
        &mut current_keyframes,
        frames,
        segments,
    );
    Ok(())
}

fn assess_keyframe_candidate(
    from: usize,
    to: usize,
    frames: &[DecodedVideoFrame<'_>],
    options: &VideoKeyframeOptions,
    cached_alignments: &HashMap<(usize, usize), AlignmentResult>,
    is_cancelled: &impl Fn() -> bool,
) -> Result<Option<CandidateAssessment>, StitchError> {
    if !matching_geometry(frames[from].image, frames[to].image) {
        return Ok(None);
    }
    check_cancelled(is_cancelled)?;
    let alignment = if let Some(cached) = cached_alignments.get(&(from, to)) {
        cached.clone()
    } else {
        align_pair(
            frames[from].image,
            frames[to].image,
            &options.alignment_options,
        )?
    };
    check_cancelled(is_cancelled)?;
    let overlap_ratio = frame_overlap_ratio(&alignment, frames[from].image, frames[to].image);
    let direction = direction_for_offset(alignment.offset_y, options.minimum_motion_pixels);
    let usable = alignment_is_usable(&alignment, options);
    Ok(Some(CandidateAssessment {
        alignment,
        overlap_ratio,
        direction,
        usable,
    }))
}

fn validate_inputs(
    frames: &[DecodedVideoFrame<'_>],
    options: &VideoKeyframeOptions,
) -> Result<(), StitchError> {
    if !options.duplicate_difference_threshold.is_finite()
        || !(0.0..=1.0).contains(&options.duplicate_difference_threshold)
        || !options.minimum_overlap_ratio.is_finite()
        || !options.maximum_overlap_ratio.is_finite()
        || options.minimum_overlap_ratio <= 0.0
        || options.minimum_overlap_ratio > options.maximum_overlap_ratio
        || options.maximum_overlap_ratio > 1.0
        || options.minimum_motion_pixels == 0
        || options.duplicate_sample_budget == 0
        || !options.alignment_options.min_overlap_ratio.is_finite()
        || !(0.0..=1.0).contains(&options.alignment_options.min_overlap_ratio)
        || !options.alignment_options.confidence_threshold.is_finite()
        || !(0.0..=1.0).contains(&options.alignment_options.confidence_threshold)
    {
        return Err(StitchError::AlignmentFailed(
            "invalid video keyframe selection options".into(),
        ));
    }
    if frames
        .windows(2)
        .any(|pair| pair[0].timestamp_ms > pair[1].timestamp_ms)
    {
        return Err(StitchError::AlignmentFailed(
            "video frame timestamps must be nondecreasing".into(),
        ));
    }
    if frames
        .iter()
        .any(|frame| frame.image.width() == 0 || frame.image.height() == 0)
    {
        return Err(StitchError::AlignmentFailed(
            "video frames must have nonzero dimensions".into(),
        ));
    }
    Ok(())
}

fn check_cancelled(is_cancelled: &impl Fn() -> bool) -> Result<(), StitchError> {
    if is_cancelled() {
        Err(StitchError::Cancelled)
    } else {
        Ok(())
    }
}

fn matching_geometry(first: &DynamicImage, second: &DynamicImage) -> bool {
    first.width() == second.width() && first.height() == second.height()
}

fn sampled_luma_difference(
    first: &DynamicImage,
    second: &DynamicImage,
    sample_budget: usize,
) -> f64 {
    let width = first.width();
    let height = first.height();
    let area = u64::from(width) * u64::from(height);
    let samples = sample_budget.max(1) as u64;
    let stride = ((area.div_ceil(samples) as f64).sqrt().ceil() as u32).max(1);
    let mut total_difference = 0u64;
    let mut sample_count = 0u64;
    for y in (stride / 2..height).step_by(stride as usize) {
        for x in (stride / 2..width).step_by(stride as usize) {
            let first_luma = first.get_pixel(x, y).to_luma()[0];
            let second_luma = second.get_pixel(x, y).to_luma()[0];
            total_difference += u64::from(first_luma.abs_diff(second_luma));
            sample_count += 1;
        }
    }
    if sample_count == 0 {
        0.0
    } else {
        total_difference as f64 / (sample_count as f64 * 255.0)
    }
}

fn alignment_is_usable(alignment: &AlignmentResult, options: &VideoKeyframeOptions) -> bool {
    alignment.status == AlignmentStatus::Accepted
        || (options.accept_review_recommended
            && alignment.status == AlignmentStatus::ReviewRecommended)
}

fn direction_for_offset(offset_y: i32, minimum_motion_pixels: u32) -> VideoScrollDirection {
    if offset_y.unsigned_abs() < minimum_motion_pixels {
        VideoScrollDirection::Unknown
    } else if offset_y > 0 {
        VideoScrollDirection::Forward
    } else {
        VideoScrollDirection::Reverse
    }
}

fn frame_overlap_ratio(
    alignment: &AlignmentResult,
    first: &DynamicImage,
    second: &DynamicImage,
) -> f64 {
    let reference_height = first.height().min(second.height());
    if reference_height == 0 {
        0.0
    } else {
        f64::from(alignment.overlap_height) / f64::from(reference_height)
    }
}

fn extend_pause(pending: &mut Option<PendingPause>, from: usize, to: usize) {
    match pending {
        Some(pause) => pause.to_frame_index = to,
        None => {
            *pending = Some(PendingPause {
                from_frame_index: from,
                to_frame_index: to,
            });
        }
    }
}

fn finish_pause(
    frames: &[DecodedVideoFrame<'_>],
    options: &VideoKeyframeOptions,
    direction: VideoScrollDirection,
    pending: &mut Option<PendingPause>,
    boundaries: &mut Vec<VideoBoundary>,
) {
    let Some(pause) = pending.take() else {
        return;
    };
    let duration_ms = frames[pause.to_frame_index]
        .timestamp_ms
        .saturating_sub(frames[pause.from_frame_index].timestamp_ms);
    if duration_ms < options.pause_duration_ms {
        return;
    }
    boundaries.push(VideoBoundary {
        kind: VideoBoundaryKind::Pause,
        from_frame_index: pause.from_frame_index,
        to_frame_index: pause.to_frame_index,
        timestamp_ms: frames[pause.from_frame_index].timestamp_ms,
        duration_ms: Some(duration_ms),
        from_direction: direction,
        to_direction: direction,
    });
}

fn discontinuity_boundary(
    from: usize,
    to: usize,
    frames: &[DecodedVideoFrame<'_>],
    from_direction: VideoScrollDirection,
) -> VideoBoundary {
    VideoBoundary {
        kind: VideoBoundaryKind::Discontinuity,
        from_frame_index: from,
        to_frame_index: to,
        timestamp_ms: frames[to].timestamp_ms,
        duration_ms: None,
        from_direction,
        to_direction: VideoScrollDirection::Unknown,
    }
}

#[expect(
    clippy::too_many_arguments,
    reason = "decision construction mirrors the public evidence fields"
)]
fn pair_decision(
    comparison: VideoPairComparison,
    from: usize,
    to: usize,
    frames: &[DecodedVideoFrame<'_>],
    sampled_difference: Option<f64>,
    alignment: Option<AlignmentResult>,
    overlap_ratio: Option<f64>,
    direction: VideoScrollDirection,
    decision: VideoPairDecisionKind,
) -> VideoPairDecision {
    let offset_y = alignment.as_ref().map(|result| result.offset_y);
    VideoPairDecision {
        comparison,
        from_frame_index: from,
        to_frame_index: to,
        from_timestamp_ms: frames[from].timestamp_ms,
        to_timestamp_ms: frames[to].timestamp_ms,
        sampled_difference,
        alignment,
        offset_y,
        overlap_ratio,
        direction,
        decision,
    }
}

fn select_keyframe(index: usize, selected_flags: &mut [bool], keyframes: &mut Vec<usize>) {
    selected_flags[index] = true;
    push_unique(keyframes, index);
}

fn push_unique(indices: &mut Vec<usize>, index: usize) {
    if indices.last().copied() != Some(index) {
        indices.push(index);
    }
}

fn finish_keyframe_segment(
    direction: VideoScrollDirection,
    keyframes: &mut Vec<usize>,
    frames: &[DecodedVideoFrame<'_>],
    segments: &mut Vec<VideoSegment>,
) {
    if keyframes.is_empty() {
        return;
    }
    let start = keyframes[0];
    let end = keyframes[keyframes.len() - 1];
    segments.push(VideoSegment {
        direction,
        keyframe_indices: std::mem::take(keyframes),
        start_timestamp_ms: frames[start].timestamp_ms,
        end_timestamp_ms: frames[end].timestamp_ms,
    });
}

fn boundary_kind_order(kind: VideoBoundaryKind) -> u8 {
    match kind {
        VideoBoundaryKind::Pause => 0,
        VideoBoundaryKind::DirectionChange => 1,
        VideoBoundaryKind::Discontinuity => 2,
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use image::{GrayImage, Luma};

    use super::*;

    fn document(width: u32, height: u32) -> GrayImage {
        GrayImage::from_fn(width, height, |x, y| {
            let mut value = x
                .wrapping_mul(747_796_405)
                .wrapping_add(y.wrapping_mul(2_891_336_453));
            value ^= value >> 16;
            value = value.wrapping_mul(2_246_822_519);
            Luma([(value ^ (value >> 13)) as u8])
        })
    }

    fn crop(document: &GrayImage, y: u32) -> DynamicImage {
        DynamicImage::ImageLuma8(image::imageops::crop_imm(document, 0, y, 96, 128).to_image())
    }

    fn test_options() -> VideoKeyframeOptions {
        VideoKeyframeOptions {
            duplicate_difference_threshold: 0.0,
            minimum_overlap_ratio: 0.30,
            maximum_overlap_ratio: 0.85,
            minimum_motion_pixels: 3,
            pause_duration_ms: 500,
            duplicate_sample_budget: 1_024,
            accept_review_recommended: false,
            alignment_options: AlignmentOptions {
                max_horizontal_shift: 4,
                min_overlap_ratio: 0.1,
                confidence_threshold: 0.6,
                pyramid_levels: 2,
                enable_floating_detection: false,
            },
        }
    }

    #[test]
    fn select_video_keyframes_removes_near_duplicate_without_cloning_input() {
        let image = DynamicImage::ImageLuma8(document(96, 128));
        let frames = [
            DecodedVideoFrame {
                timestamp_ms: 0,
                image: &image,
            },
            DecodedVideoFrame {
                timestamp_ms: 100,
                image: &image,
            },
        ];

        let result = select_video_keyframes(&frames, &test_options()).expect("selection");

        assert_eq!(result.selected_frame_indices, vec![0]);
        assert_eq!(result.removed_duplicate_count, 1);
        assert_eq!(
            result.pair_decisions[0].decision,
            VideoPairDecisionKind::RemovedNearDuplicate
        );
    }

    #[test]
    fn select_video_keyframes_defers_redundant_frames_until_overlap_is_healthy() {
        let source = document(96, 176);
        let images = [
            crop(&source, 0),
            crop(&source, 8),
            crop(&source, 24),
            crop(&source, 40),
        ];
        let frames: Vec<_> = images
            .iter()
            .enumerate()
            .map(|(index, image)| DecodedVideoFrame {
                timestamp_ms: index as u64 * 100,
                image,
            })
            .collect();

        let result = select_video_keyframes(&frames, &test_options()).expect("selection");

        assert_eq!(result.selected_frame_indices, vec![0, 2, 3]);
        assert!(result.pair_decisions.iter().any(|decision| {
            decision.decision == VideoPairDecisionKind::DeferredExcessiveOverlap
        }));
    }

    #[test]
    fn select_video_keyframes_splits_forward_and_reverse_scrolls_at_turning_frame() {
        let source = document(96, 176);
        let images = [
            crop(&source, 0),
            crop(&source, 24),
            crop(&source, 48),
            crop(&source, 24),
            crop(&source, 0),
        ];
        let frames: Vec<_> = images
            .iter()
            .enumerate()
            .map(|(index, image)| DecodedVideoFrame {
                timestamp_ms: index as u64 * 100,
                image,
            })
            .collect();

        let result = select_video_keyframes(&frames, &test_options()).expect("selection");

        assert_eq!(result.segments.len(), 2);
        assert_eq!(result.segments[0].direction, VideoScrollDirection::Forward);
        assert_eq!(result.segments[1].direction, VideoScrollDirection::Reverse);
        assert_eq!(result.segments[0].keyframe_indices.last(), Some(&2));
        assert_eq!(result.segments[1].keyframe_indices.first(), Some(&2));
        assert!(result
            .boundaries
            .iter()
            .any(|boundary| boundary.kind == VideoBoundaryKind::DirectionChange));
    }

    #[test]
    fn select_video_keyframes_marks_long_duplicate_run_as_pause() {
        let source = document(96, 176);
        let first = crop(&source, 0);
        let second = crop(&source, 24);
        let duplicate = crop(&source, 24);
        let fourth = crop(&source, 48);
        let frames = [
            DecodedVideoFrame {
                timestamp_ms: 0,
                image: &first,
            },
            DecodedVideoFrame {
                timestamp_ms: 100,
                image: &second,
            },
            DecodedVideoFrame {
                timestamp_ms: 800,
                image: &duplicate,
            },
            DecodedVideoFrame {
                timestamp_ms: 900,
                image: &fourth,
            },
        ];

        let result = select_video_keyframes(&frames, &test_options()).expect("selection");
        let pause = result
            .boundaries
            .iter()
            .find(|boundary| boundary.kind == VideoBoundaryKind::Pause)
            .expect("pause marker");

        assert_eq!(pause.duration_ms, Some(700));
        assert!(!result.selected_frame_indices.contains(&2));
    }

    #[test]
    fn select_video_keyframes_cancellable_stops_before_alignment() {
        let source = document(96, 152);
        let images = [crop(&source, 0), crop(&source, 24)];
        let frames = [
            DecodedVideoFrame {
                timestamp_ms: 0,
                image: &images[0],
            },
            DecodedVideoFrame {
                timestamp_ms: 100,
                image: &images[1],
            },
        ];
        let calls = AtomicUsize::new(0);

        let result = select_video_keyframes_cancellable(&frames, &test_options(), || {
            calls.fetch_add(1, Ordering::Relaxed) > 0
        });

        assert!(matches!(result, Err(StitchError::Cancelled)));
    }

    #[test]
    fn select_video_keyframes_rejects_descending_timestamps() {
        let image = DynamicImage::ImageLuma8(document(96, 128));
        let frames = [
            DecodedVideoFrame {
                timestamp_ms: 100,
                image: &image,
            },
            DecodedVideoFrame {
                timestamp_ms: 99,
                image: &image,
            },
        ];

        let error = select_video_keyframes(&frames, &test_options()).expect_err("invalid input");

        assert!(matches!(error, StitchError::AlignmentFailed(_)));
    }

    #[test]
    fn analyze_motion_caches_consecutive_alignments_for_keyframe_selection() {
        let source = document(96, 200);
        let images = [crop(&source, 0), crop(&source, 32), crop(&source, 64)];
        let frames: Vec<_> = images
            .iter()
            .enumerate()
            .map(|(index, image)| DecodedVideoFrame {
                timestamp_ms: index as u64 * 100,
                image,
            })
            .collect();
        let options = test_options();
        let motion = analyze_motion(&frames, &options, &|| false).expect("motion analysis");

        assert!(motion.cached_alignments.contains_key(&(0, 1)));
        assert!(motion.cached_alignments.contains_key(&(1, 2)));
        let cached = motion.cached_alignments[&(0, 1)].clone();
        let assessed =
            assess_keyframe_candidate(0, 1, &frames, &options, &motion.cached_alignments, &|| {
                false
            })
            .expect("assess cached pair")
            .expect("matching geometry");
        assert_eq!(assessed.alignment.offset_y, cached.offset_y);
        assert_eq!(assessed.alignment.status, cached.status);

        // Exercise cache miss and geometry mismatch paths in assess_keyframe_candidate.
        let empty_cache = HashMap::new();
        let uncached = assess_keyframe_candidate(0, 1, &frames, &options, &empty_cache, &|| false)
            .expect("assess uncached pair")
            .expect("matching geometry");
        assert_eq!(uncached.alignment.offset_y, cached.offset_y);

        let smaller = DynamicImage::ImageLuma8(document(64, 128));
        let mismatched = [
            DecodedVideoFrame {
                timestamp_ms: 0,
                image: &images[0],
            },
            DecodedVideoFrame {
                timestamp_ms: 100,
                image: &smaller,
            },
        ];
        assert!(
            assess_keyframe_candidate(0, 1, &mismatched, &options, &empty_cache, &|| false)
                .expect("mismatched geometry should return Ok(None)")
                .is_none()
        );
    }

    #[test]
    fn select_video_keyframes_handles_empty_input_default_options_and_validation_errors() {
        let defaults = VideoKeyframeOptions::default();
        assert_eq!(defaults.minimum_motion_pixels, 3);
        assert_eq!(defaults.pause_duration_ms, 500);
        assert!(!defaults.accept_review_recommended);

        let empty = select_video_keyframes(&[], &defaults).expect("empty frame list");
        assert_eq!(empty.input_frame_count, 0);
        assert!(empty.selected_frame_indices.is_empty());
        assert!(empty.segments.is_empty());

        let image = DynamicImage::ImageLuma8(document(96, 128));
        let single = [DecodedVideoFrame {
            timestamp_ms: 0,
            image: &image,
        }];
        let single_result = select_video_keyframes(&single, &test_options()).expect("single frame");
        assert_eq!(single_result.selected_frame_indices, vec![0]);
        assert_eq!(single_result.segments.len(), 1);

        let zero_dim = DynamicImage::ImageLuma8(GrayImage::new(0, 0));
        let zero_frames = [DecodedVideoFrame {
            timestamp_ms: 0,
            image: &zero_dim,
        }];
        assert!(matches!(
            select_video_keyframes(&zero_frames, &test_options()),
            Err(StitchError::AlignmentFailed(_))
        ));

        let mut bad_dup = test_options();
        bad_dup.duplicate_difference_threshold = 1.5;
        assert!(matches!(
            select_video_keyframes(&single, &bad_dup),
            Err(StitchError::AlignmentFailed(_))
        ));

        let mut bad_overlap = test_options();
        bad_overlap.minimum_overlap_ratio = 0.9;
        bad_overlap.maximum_overlap_ratio = 0.4;
        assert!(matches!(
            select_video_keyframes(&single, &bad_overlap),
            Err(StitchError::AlignmentFailed(_))
        ));

        let mut bad_motion = test_options();
        bad_motion.minimum_motion_pixels = 0;
        assert!(matches!(
            select_video_keyframes(&single, &bad_motion),
            Err(StitchError::AlignmentFailed(_))
        ));

        let mut bad_budget = test_options();
        bad_budget.duplicate_sample_budget = 0;
        assert!(matches!(
            select_video_keyframes(&single, &bad_budget),
            Err(StitchError::AlignmentFailed(_))
        ));

        let review_alignment = AlignmentResult {
            offset_y: 24,
            offset_x: 0,
            confidence: 0.65,
            ambiguity: 0.2,
            overlap_height: 104,
            content_coverage: 0.8,
            fixed_overlay_coverage: 0.0,
            status: AlignmentStatus::ReviewRecommended,
        };
        assert!(!alignment_is_usable(&review_alignment, &test_options()));
        let mut accept_review = test_options();
        accept_review.accept_review_recommended = true;
        assert!(alignment_is_usable(&review_alignment, &accept_review));
        assert_eq!(
            frame_overlap_ratio(&review_alignment, &zero_dim, &image).to_bits(),
            0.0_f64.to_bits()
        );
        assert_eq!(
            sampled_luma_difference(&zero_dim, &zero_dim, 64).to_bits(),
            0.0_f64.to_bits()
        );
    }

    #[test]
    fn select_video_keyframes_splits_on_geometry_mismatch_and_unusable_discontinuity() {
        let source = document(96, 200);
        let f0 = crop(&source, 0);
        let f1 = crop(&source, 32);
        let different_size = DynamicImage::ImageLuma8(document(80, 128));
        let constant_frame = DynamicImage::ImageLuma8(GrayImage::from_pixel(96, 128, Luma([128])));
        let f4 = crop(&source, 64);

        let frames = [
            DecodedVideoFrame {
                timestamp_ms: 0,
                image: &f0,
            },
            DecodedVideoFrame {
                timestamp_ms: 100,
                image: &f1,
            },
            // Geometry mismatch discontinuity.
            DecodedVideoFrame {
                timestamp_ms: 200,
                image: &different_size,
            },
            // Back to 96x128 -> another geometry discontinuity, followed by constant unusable frame.
            DecodedVideoFrame {
                timestamp_ms: 300,
                image: &f0,
            },
            DecodedVideoFrame {
                timestamp_ms: 400,
                image: &constant_frame,
            },
            DecodedVideoFrame {
                timestamp_ms: 500,
                image: &f4,
            },
        ];

        let result = select_video_keyframes(&frames, &test_options()).expect("selection");

        assert!(result.segments.len() >= 3);
        assert!(
            result
                .boundaries
                .iter()
                .filter(|b| b.kind == VideoBoundaryKind::Discontinuity)
                .count()
                >= 3
        );
        assert!(result
            .pair_decisions
            .iter()
            .any(|d| d.decision == VideoPairDecisionKind::SplitDiscontinuity));
    }

    #[test]
    fn select_video_keyframes_handles_stationary_jitter_terminal_fallback_and_overlap_split() {
        let source = document(96, 260);
        // 1) Stationary sub-threshold jitter (offset 1px & 2px < minimum_motion_pixels=3)
        //    extending a pause across two frames before scrolling forward and reversing.
        let jitter_frames_imgs = [
            crop(&source, 0),
            crop(&source, 1),
            crop(&source, 2),
            crop(&source, 32),
            crop(&source, 64),
            crop(&source, 32),
        ];
        let jitter_timestamps = [0u64, 300, 700, 800, 900, 1_000];
        let jitter_frames: Vec<_> = jitter_frames_imgs
            .iter()
            .zip(jitter_timestamps)
            .map(|(image, timestamp_ms)| DecodedVideoFrame {
                timestamp_ms,
                image,
            })
            .collect();
        let jitter_result =
            select_video_keyframes(&jitter_frames, &test_options()).expect("jitter selection");
        assert!(jitter_result
            .pair_decisions
            .iter()
            .any(|d| d.decision == VideoPairDecisionKind::DeferredStationary));
        assert!(jitter_result
            .boundaries
            .iter()
            .any(|b| b.kind == VideoBoundaryKind::Pause));
        assert!(jitter_result
            .boundaries
            .iter()
            .any(|b| b.kind == VideoBoundaryKind::DirectionChange));

        // 2) Terminal frame with excessive overlap (> maximum_overlap_ratio) -> SelectedTerminal.
        let terminal_imgs = [crop(&source, 0), crop(&source, 8)];
        let terminal_frames = [
            DecodedVideoFrame {
                timestamp_ms: 0,
                image: &terminal_imgs[0],
            },
            DecodedVideoFrame {
                timestamp_ms: 100,
                image: &terminal_imgs[1],
            },
        ];
        let terminal_result =
            select_video_keyframes(&terminal_frames, &test_options()).expect("terminal selection");
        assert_eq!(terminal_result.selected_frame_indices, vec![0, 1]);
        assert!(terminal_result
            .pair_decisions
            .iter()
            .any(|d| d.decision == VideoPairDecisionKind::SelectedTerminal));

        // 3) Deferred frame promoted via SelectedFallback when the following jump
        //    falls below minimum_overlap_ratio from the current anchor.
        let mut fallback_opts = test_options();
        fallback_opts.minimum_overlap_ratio = 0.45;
        fallback_opts.maximum_overlap_ratio = 0.85;
        let fallback_imgs = [crop(&source, 0), crop(&source, 12), crop(&source, 80)];
        let fallback_frames: Vec<_> = fallback_imgs
            .iter()
            .enumerate()
            .map(|(i, image)| DecodedVideoFrame {
                timestamp_ms: i as u64 * 100,
                image,
            })
            .collect();
        let fallback_result =
            select_video_keyframes(&fallback_frames, &fallback_opts).expect("fallback selection");
        assert_eq!(fallback_result.selected_frame_indices, vec![0, 1, 2]);
        assert!(fallback_result
            .pair_decisions
            .iter()
            .any(|d| d.decision == VideoPairDecisionKind::SelectedFallback));

        // 4) Large valid scroll step below keyframe minimum_overlap_ratio with no deferred
        //    candidate triggers SplitDiscontinuity inside select_segment_keyframes.
        let split_imgs = [crop(&source, 0), crop(&source, 80)];
        let split_frames = [
            DecodedVideoFrame {
                timestamp_ms: 0,
                image: &split_imgs[0],
            },
            DecodedVideoFrame {
                timestamp_ms: 100,
                image: &split_imgs[1],
            },
        ];
        let split_result =
            select_video_keyframes(&split_frames, &fallback_opts).expect("overlap split");
        assert_eq!(split_result.segments.len(), 2);
        assert!(split_result.pair_decisions.iter().any(|d| {
            d.comparison == VideoPairComparison::KeyframeCandidate
                && d.decision == VideoPairDecisionKind::SplitDiscontinuity
        }));

        // Exercise empty-segment early returns and boundary ordering helper.
        let mut selected_flags = [false; 2];
        let mut segs = Vec::new();
        let mut bounds = Vec::new();
        let mut decisions = Vec::new();
        let empty_raw = RawSegment {
            direction: VideoScrollDirection::Unknown,
            frame_indices: Vec::new(),
        };
        select_segment_keyframes(
            &empty_raw,
            &split_frames,
            &fallback_opts,
            &HashMap::new(),
            &|| false,
            &mut selected_flags,
            &mut segs,
            &mut bounds,
            &mut decisions,
        )
        .expect("empty raw segment");
        let mut empty_kf = Vec::new();
        finish_keyframe_segment(
            VideoScrollDirection::Unknown,
            &mut empty_kf,
            &split_frames,
            &mut segs,
        );
        assert!(segs.is_empty());
        assert!(
            boundary_kind_order(VideoBoundaryKind::Pause)
                < boundary_kind_order(VideoBoundaryKind::DirectionChange)
        );
        assert!(
            boundary_kind_order(VideoBoundaryKind::DirectionChange)
                < boundary_kind_order(VideoBoundaryKind::Discontinuity)
        );
    }
}
