//! Policies for merging fresh engine analysis with durable user edits.

use uuid::Uuid;

use crate::types::{
    above_source_overlap, fit_seam_path_to_overlap, AlignmentResult, AlignmentStatus, MaskRegion,
    SeamOrigin, Stitch,
};

/// Builds a stitch from fresh analysis without replacing a manual seam.
///
/// A matching prior stitch keeps its stable identifier. When it is manual,
/// its seam, nudge, masks, and accepted state survive; the newly measured
/// alignment evidence is still recorded. Rejected evidence always disables
/// the transition and clears the explicit manual override so reanalysis is
/// fail-closed.
pub fn merge_analyzed_stitch(
    previous: Option<&Stitch>,
    above_source_id: Uuid,
    below_source_id: Uuid,
    alignment: AlignmentResult,
    automatic_seam: Vec<(f64, f64)>,
    detected_masks: Vec<MaskRegion>,
) -> Stitch {
    let rejected = alignment.status.is_rejected();
    let enabled = !rejected && alignment.status == AlignmentStatus::Accepted;
    let matching_previous = previous.filter(|stitch| {
        stitch.above_source_id == above_source_id && stitch.below_source_id == below_source_id
    });

    if let Some(previous) =
        matching_previous.filter(|stitch| stitch.seam_origin == SeamOrigin::Manual)
    {
        return Stitch {
            id: previous.id,
            above_source_id,
            below_source_id,
            alignment,
            seam_path: previous.seam_path.clone(),
            seam_origin: SeamOrigin::Manual,
            floating_masks: previous.floating_masks.clone(),
            manual_offset_adjustment: previous.manual_offset_adjustment,
            manual_override: false,
            enabled: previous.enabled && !rejected,
        };
    }

    Stitch {
        id: matching_previous.map_or_else(Uuid::new_v4, |stitch| stitch.id),
        above_source_id,
        below_source_id,
        alignment,
        seam_path: automatic_seam,
        seam_origin: SeamOrigin::Auto,
        floating_masks: detected_masks,
        manual_offset_adjustment: (0, 0),
        manual_override: false,
        enabled,
    }
}

/// Makes a retained manual seam valid for newly measured alignment geometry.
/// A still-overlapping nudge is preserved and its path is reframed. If the
/// retained nudge moves the pair completely apart, the nudge is reset before
/// falling back to disabling an impossible join. This keeps reanalysis from
/// turning a valid project into an unsaveable one.
pub fn reconcile_manual_stitch_geometry(
    stitch: &mut Stitch,
    above_width: u32,
    above_height: u32,
    below_width: u32,
    below_height: u32,
) {
    if stitch.seam_origin != SeamOrigin::Manual {
        return;
    }

    let overlap = |adjustment: (i32, i32)| {
        above_source_overlap(
            above_width,
            above_height,
            below_width,
            below_height,
            stitch.alignment.offset_x.saturating_add(adjustment.0),
            stitch.alignment.offset_y.saturating_add(adjustment.1),
        )
    };
    let current_overlap = overlap(stitch.manual_offset_adjustment);

    if stitch.seam_path.is_empty() {
        if stitch.enabled && current_overlap.is_none() {
            stitch.manual_offset_adjustment = (0, 0);
            if overlap((0, 0)).is_none() {
                stitch.enabled = false;
                stitch.manual_override = false;
            }
        }
        return;
    }

    if let Ok(fitted) = fit_seam_path_to_overlap(&stitch.seam_path, current_overlap) {
        stitch.seam_path = fitted;
        return;
    }

    // A fresh alignment can invalidate a previously reasonable nudge. Retry
    // the retained path against the engine alignment before discarding it.
    stitch.manual_offset_adjustment = (0, 0);
    let base_overlap = overlap((0, 0));
    match fit_seam_path_to_overlap(&stitch.seam_path, base_overlap) {
        Ok(fitted) => stitch.seam_path = fitted,
        Err(_) => {
            // An empty manual path has defined midpoint rendering semantics
            // and is safer than persisting stale coordinates.
            stitch.seam_path.clear();
            if stitch.enabled && base_overlap.is_none() {
                stitch.enabled = false;
                stitch.manual_override = false;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::{MaskType, SeamOrigin};

    fn alignment(status: AlignmentStatus, offset_y: i32) -> AlignmentResult {
        AlignmentResult {
            offset_y,
            offset_x: 0,
            confidence: 0.9,
            ambiguity: 0.1,
            overlap_height: 80,
            content_coverage: 0.8,
            fixed_overlay_coverage: 0.1,
            status,
        }
    }

    fn prior(origin: SeamOrigin) -> Stitch {
        Stitch {
            id: Uuid::new_v4(),
            above_source_id: Uuid::new_v4(),
            below_source_id: Uuid::new_v4(),
            alignment: alignment(AlignmentStatus::Accepted, 40),
            seam_path: vec![(1.0, 42.0)],
            seam_origin: origin,
            floating_masks: vec![MaskRegion {
                x: 2,
                y: 3,
                width: 4,
                height: 5,
                mask_type: MaskType::Keep,
            }],
            manual_offset_adjustment: (3, -2),
            manual_override: false,
            enabled: true,
        }
    }

    #[test]
    fn manual_join_survives_reanalysis() {
        let prior = prior(SeamOrigin::Manual);
        let merged = merge_analyzed_stitch(
            Some(&prior),
            prior.above_source_id,
            prior.below_source_id,
            alignment(AlignmentStatus::Accepted, 44),
            vec![(9.0, 99.0)],
            Vec::new(),
        );

        assert_eq!(merged.id, prior.id);
        assert_eq!(merged.seam_path, prior.seam_path);
        assert_eq!(merged.seam_origin, SeamOrigin::Manual);
        assert_eq!(merged.floating_masks, prior.floating_masks);
        assert_eq!(merged.manual_offset_adjustment, (3, -2));
        assert_eq!(merged.alignment.offset_y, 44);
        assert!(merged.enabled);
    }

    #[test]
    fn automatic_join_is_replaced_but_keeps_stable_id() {
        let prior = prior(SeamOrigin::Auto);
        let automatic_seam = vec![(4.0, 55.0)];
        let merged = merge_analyzed_stitch(
            Some(&prior),
            prior.above_source_id,
            prior.below_source_id,
            alignment(AlignmentStatus::Accepted, 45),
            automatic_seam.clone(),
            Vec::new(),
        );

        assert_eq!(merged.id, prior.id);
        assert_eq!(merged.seam_path, automatic_seam);
        assert_eq!(merged.seam_origin, SeamOrigin::Auto);
        assert_eq!(merged.manual_offset_adjustment, (0, 0));
    }

    #[test]
    fn rejected_reanalysis_disables_a_manual_join() {
        let prior = prior(SeamOrigin::Manual);
        let mut prior = prior;
        prior.manual_override = true;
        let merged = merge_analyzed_stitch(
            Some(&prior),
            prior.above_source_id,
            prior.below_source_id,
            alignment(AlignmentStatus::RejectedAmbiguous, 45),
            Vec::new(),
            Vec::new(),
        );

        assert!(!merged.enabled);
        assert!(!merged.manual_override);
    }

    #[test]
    fn retained_manual_path_is_reframed_for_fresh_alignment() {
        let mut stitch = prior(SeamOrigin::Manual);
        stitch.seam_path = vec![(0.0, 50.0), (50.0, 55.0), (99.0, 60.0)];
        stitch.manual_offset_adjustment = (0, 0);
        stitch.alignment.offset_x = 20;
        stitch.alignment.offset_y = 40;

        reconcile_manual_stitch_geometry(&mut stitch, 100, 100, 100, 100);

        assert_eq!(stitch.seam_path.first().unwrap().0, 20.0);
        assert_eq!(stitch.seam_path.last().unwrap().0, 99.0);
        assert!(stitch.seam_path.iter().all(|(_, y)| *y >= 40.0));
    }

    #[test]
    fn disjoint_retained_nudge_is_reset_before_project_save() {
        let mut stitch = prior(SeamOrigin::Manual);
        stitch.seam_path = vec![(0.0, 50.0), (99.0, 50.0)];
        stitch.manual_offset_adjustment = (500, 500);
        stitch.alignment.offset_y = 40;

        reconcile_manual_stitch_geometry(&mut stitch, 100, 100, 100, 100);

        assert_eq!(stitch.manual_offset_adjustment, (0, 0));
        assert!(stitch.enabled);
        assert_eq!(stitch.seam_path.first().unwrap().0, 0.0);
        assert_eq!(stitch.seam_path.last().unwrap().0, 99.0);
    }
}
